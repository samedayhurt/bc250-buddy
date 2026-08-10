#!/usr/bin/env bash
# Hardware watchdog + crash forensics.
#
# The BC-250 can hard-lock with no shutdown sequence and no lockup message —
# the journal simply stops mid-second. When that happens the box stays dead
# until somebody physically power-cycles it, which is useless for a machine you
# stream to from out of town. The SoC has an SP5100 TCO timer; arming it turns
# a hard lock into a ~60 s automatic reboot.
#
# Env overrides:
#   BC250_WD_RUNTIME=60        # seconds systemd must ping the watchdog within
#   BC250_WD_REBOOT=10min      # how long a *clean* reboot may take before forcing
#   BC250_WD_HEARTBEAT=ask     # yes|no|ask — install the forensics heartbeat

set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$HERE/lib/common.sh"

require_not_root

: "${BC250_WD_RUNTIME:=60}"
: "${BC250_WD_REBOOT:=10min}"
: "${BC250_WD_HEARTBEAT:=ask}"

WD_CONF=/etc/systemd/system.conf.d/10-watchdog.conf
HB_BIN=/usr/local/bin/bc250-hb
HB_UNIT=/etc/systemd/system/bc250-hb.service
HB_DIR=/var/log/bc250-diag

header "8. Hardware watchdog + crash forensics"
cat <<EOF
Actions:
  • confirm /dev/watchdog0 exists and identify the timer
  • $WD_CONF — RuntimeWatchdogSec=$BC250_WD_RUNTIME, RebootWatchdogSec=$BC250_WD_REBOOT
  • optional: bc250-hb.service, an fsync'd heartbeat that records the exact
    moment the box stopped executing

Caveat up front: a watchdog only recovers a *kernel* wedge. If the failure is a
VRM or PSU trip the board is simply off and no software can bring it back.
EOF

require_confirm "Proceed?"

# ---------------------------------------------------------------------------
# 1. Is there a watchdog device?
# ---------------------------------------------------------------------------
if [[ ! -e /dev/watchdog0 ]]; then
    err "/dev/watchdog0 does not exist — nothing to arm."
    warn "Check that the sp5100_tco module loaded: 'lsmod | grep sp5100' / 'dmesg | grep -i tco'."
    exit 1
fi

if command -v wdctl >/dev/null 2>&1; then
    log "Watchdog device:"
    sudo wdctl /dev/watchdog0 2>/dev/null | sed 's/^/   /' | head -6 || true
fi
ok "Watchdog device present."

# ---------------------------------------------------------------------------
# 2. Arm it via systemd
# ---------------------------------------------------------------------------
log "Writing $WD_CONF…"
sudo mkdir -p "$(dirname "$WD_CONF")"
sudo tee "$WD_CONF" >/dev/null <<EOF
[Manager]
RuntimeWatchdogSec=$BC250_WD_RUNTIME
RebootWatchdogSec=$BC250_WD_REBOOT
EOF

# daemon-reexec re-executes PID 1 and picks up system.conf without a reboot.
log "Re-executing systemd to apply…"
sudo systemctl daemon-reexec

live="$(systemctl show -p RuntimeWatchdogUSec --value 2>/dev/null || echo '?')"
if [[ "$live" == "0" || "$live" == "?" ]]; then
    warn "RuntimeWatchdogUSec reads '$live' — not armed. A reboot may be required."
else
    ok "Watchdog armed: RuntimeWatchdogUSec=$live"
fi

# ---------------------------------------------------------------------------
# 3. Crash forensics heartbeat (optional)
# ---------------------------------------------------------------------------
install_hb=0
case "$BC250_WD_HEARTBEAT" in
    yes) install_hb=1 ;;
    no)  install_hb=0 ;;
    *)
        cat <<'EOF'

The heartbeat exists to answer one question that is otherwise unanswerable:
from outside, "the box died" and "the Wi-Fi died" look identical. Comparing the
last on-disk timestamp against the last moment the box answered a ping tells
them apart definitively.

It fsyncs every write, because a plain write loses up to 30 s of dirty page
cache on a hard lock and journald's own sync interval is 5 minutes — without
fsync the last moments before a crash are simply gone.

Cost: one wakeup every 2 s, a heavier sample every 10 s. Negligible.
EOF
        confirm "Install bc250-hb.service?" && install_hb=1
        ;;
esac

if (( install_hb )); then
    log "Installing $HB_BIN…"
    sudo mkdir -p "$HB_DIR"
    sudo tee "$HB_BIN" >/dev/null <<'HBEOF'
#!/usr/bin/env bash
# BC-250 crash forensics heartbeat. Installed by bc250-buddy.
# Writes an fsync'd timestamp every 2s so we know exactly when the BOX stopped
# executing, independent of when the NETWORK stopped answering.
D=${BC250_HB_DIR:-/var/log/bc250-diag}
WIFI_DEV=$(ls /sys/class/net | grep -m1 '^wl' || true)
mkdir -p "$D"
i=0
while true; do
    date '+%F %T' | dd of="$D/hb.stamp" conv=fsync status=none 2>/dev/null

    i=$((i + 1))
    if [ $((i % 5)) -eq 0 ]; then
        sun_pid=$(pgrep -x sunshine | head -1)
        gs_pid=$(pgrep -f 'bin/gamescope ' | head -1)
        sun_cpu=$(top -bn1 -p "${sun_pid:-1}" 2>/dev/null | tail -1 | awk '{print $9}')
        gs_cpu=$(top -bn1 -p "${gs_pid:-1}" 2>/dev/null | tail -1 | awk '{print $9}')
        # Corrected machine-check errors: a rising count under load points at
        # the CPU overclock/undervolt rather than at the network.
        mce=$(journalctl -b 0 --no-pager -g 'Machine check events logged' 2>/dev/null | grep -ac 'Machine check')
        {
            echo "T=$(date '+%F %T')  load=$(cut -d' ' -f1-3 /proc/loadavg)  mce=$mce"
            if [ -n "$WIFI_DEV" ]; then
                echo "  wifi: $(iw dev "$WIFI_DEV" link 2>&1 | grep -aE 'signal:|tx bitrate|Connected to|Not connected' | tr '\n' ' ')"
                echo "  sta : $(iw dev "$WIFI_DEV" station dump 2>&1 | grep -aE 'tx retries|tx failed|beacon loss' | tr '\n' ' ')"
            fi
            echo "  temp: $(sensors 2>/dev/null | grep -aE 'Tctl|edge:|PPT' | tr '\n' ' ')"
            echo "  cpu : sunshine=${sun_cpu:-na} gamescope=${gs_cpu:-na}"
        } >> "$D/detail.log"
        # Force the append to disk so a hard lockup can't swallow it.
        dd if=/dev/null of="$D/detail.log" oflag=append conv=notrunc,fsync status=none 2>/dev/null
    fi

    sleep 2
done
HBEOF
    sudo chmod 0755 "$HB_BIN"

    log "Installing $HB_UNIT…"
    sudo tee "$HB_UNIT" >/dev/null <<EOF
[Unit]
Description=BC-250 crash forensics heartbeat
After=network.target

[Service]
Type=simple
ExecStart=$HB_BIN
Restart=always
RestartSec=5s
Nice=10

[Install]
WantedBy=multi-user.target
EOF

    # A *system* unit on purpose: a user unit would need loginctl enable-linger
    # to survive, and linger has side effects on the Steam session's units.
    sudo systemctl daemon-reload
    sudo systemctl enable --now bc250-hb.service
    ok "bc250-hb.service running. Data in $HB_DIR/"

    # Keep detail.log from growing without bound.
    sudo tee /etc/logrotate.d/bc250-diag >/dev/null <<EOF
$HB_DIR/detail.log {
    weekly
    rotate 4
    missingok
    notifempty
    copytruncate
}
EOF
fi

cat <<EOF

$(printf '%s' "${C_BOLD}")Reading the aftermath$(printf '%s' "${C_RESET}")

Did the box crash, or did something reboot it cleanly?

    journalctl -b -1 | tail -20

A crash ends with NO shutdown sequence — the log just stops. A clean reboot
logs 'System is rebooting' → 'Reached target shutdown.target' → unmounts.
That single discriminator is worth more than any amount of guessing.
EOF

if (( install_hb )); then
cat <<EOF

    cat $HB_DIR/hb.stamp        # last moment the box was executing
    tail -40 $HB_DIR/detail.log # conditions leading up to it
EOF
fi

printf '\n'
ok "Watchdog step complete."
