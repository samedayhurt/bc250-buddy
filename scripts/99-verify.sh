#!/usr/bin/env bash
# Non-destructive health check. Prints a summary of which tweaks are live.

set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$HERE/lib/common.sh"

# common.sh sets -e and pipefail, which is right for the installers and wrong
# here: a report must never abort halfway through. Notably 'grep -c' exits 1 when
# the count is zero, so every "want 0" check below would have killed the report
# on a *healthy* system. Turn them back off for this script only.
set +e
set +o pipefail

WIFI_DEV="${BC250_WIFI_DEV:-$(find /sys/class/net -maxdepth 1 -name 'wl*' -printf '%f\n' 2>/dev/null | head -n1)}"
WIFI_DEV="${WIFI_DEV:-wlan0}"

header "BC-250 Buddy — Verification Report"

# --- GPU governor ---
printf '\n[GPU governor]\n'
if systemctl is-active --quiet cyan-skillfish-governor-smu; then
    ok "cyan-skillfish-governor-smu is ACTIVE."
    for f in /sys/class/drm/card*/device/pp_dpm_sclk; do
        [[ -r "$f" ]] && { printf '   sclk states:\n'; sed 's/^/     /' "$f"; break; }
    done
else
    warn "cyan-skillfish-governor-smu not active."
fi

# --- GPU compute units ---
printf '\n[GPU compute units]\n'
# active_cu_number lives in debugfs (amdgpu_gpu_info), which is root-only — this
# report stays password-free, so treat an empty result as "not readable here"
# rather than printing a misleading value.
cu_active=$(grep -h 'active_cu_number' /sys/kernel/debug/dri/*/amdgpu_gpu_info 2>/dev/null | head -1 | tr -d ' ')
if [[ -x /usr/local/bin/bc250-cu-live-manager ]]; then
    if service_enabled bc250-cu-live-manager.service; then
        ok "bc250-cu-live-manager is installed and enabled at boot."
    else
        warn "bc250-cu-live-manager installed but NOT enabled — the unlock won't survive a reboot."
    fi
    if [[ -r /etc/bc250-cu-live-manager.conf ]]; then
        printf '   boot profile: %s\n' "$(grep -m1 'BC250_WGP_MASKS' /etc/bc250-cu-live-manager.conf 2>/dev/null || echo 'not saved')"
        printf '     (0x1f per shader array = all 5 WGP pairs routed)\n'
    fi
    # Don't shell out to the manager: 'status' needs root and this report must
    # stay non-destructive and password-free.
    if [[ -n "$cu_active" ]]; then
        printf '   driver topology: %s   (stays 24 unless bc250_cc_write_mode is exposed)\n' "$cu_active"
    fi
    printf '   routed-vs-enumerated CU counts: sudo bc250-cu-live-manager status\n'
else
    log "bc250-cu-live-manager not installed (stock CU topology)."
    [[ -n "$cu_active" ]] && printf '   driver topology: %s\n' "$cu_active"
fi
command -v umr >/dev/null 2>&1 && printf '   umr: present\n' || printf '   umr: absent (required by the CU manager)\n'

# --- CPU overclock ---
printf '\n[CPU overclock]\n'
if systemctl is-active --quiet bc250-smu-oc; then
    ok "bc250-smu-oc is ACTIVE."
    avg=$(awk '/cpu MHz/ {s+=$4; n++} END {if(n) printf "%.0f", s/n}' /proc/cpuinfo)
    printf '   average cpu MHz: %s\n' "$avg"
else
    warn "bc250-smu-oc not active (running at stock)."
fi

# Corrected machine-check errors. On an undervolted BC-250 these tend to come
# from one weak physical core and are the leading suspect for random lockups.
# NB: no '|| echo 0' on any grep -c below. grep -c prints its count and exits 1
# when the count is zero, so the fallback would append a *second* zero and every
# comparison against "0" would fail.
mce_count=$(journalctl -b 0 --no-pager -g 'Machine check events logged' 2>/dev/null | grep -ac 'Machine check')
if [[ "$mce_count" == "0" ]]; then
    ok "No corrected machine-check errors this boot."
else
    warn "$mce_count machine-check batches logged this boot."
    printf '   %s\n' "$(journalctl -b 0 --no-pager -k -g 'Hardware Error' 2>/dev/null | grep -o 'CPU:[0-9]*' | sort | uniq -c | tr '\n' ' ')"
    printf '   If these cluster on one CPU, soften the undervolt (scale -30 → -15) before disabling the OC.\n'
    printf '   The ~5m28s spacing is the kernel MCE poller, not the error rate.\n'
fi

# --- Memory ---
printf '\n[Memory / swap]\n'
zs_on=$(cat /sys/module/zswap/parameters/enabled 2>/dev/null || echo '?')
zs_compressor=$(cat /sys/module/zswap/parameters/compressor 2>/dev/null || echo '?')
printf '   zswap.enabled:    %s\n' "$zs_on"
printf '   zswap.compressor: %s\n' "$zs_compressor"
printf '   swappiness:       %s\n' "$(sysctl -n vm.swappiness)"
swapon --show || true

# --- Mitigations ---
printf '\n[CPU mitigations]\n'
if grep -q 'mitigations=off' /proc/cmdline; then
    ok "mitigations=off is live."
else
    warn "mitigations are ON."
fi

# --- WiFi ---
printf '\n[WiFi]\n'
if [[ -f /etc/iwd/main.conf ]] && grep -q 'DisableRoamingScan=true' /etc/iwd/main.conf 2>/dev/null; then
    ok "iwd roam scanning disabled."
else
    warn "iwd roam scanning NOT disabled — expect a stutter every ~65 s while streaming."
fi
# Match by content, not by filename: this option gets dropped into
# /etc/modprobe.d/ under several names in the wild (rtw89.conf, rtw89-fix.conf,
# 99-wifi.conf), and checking one name reports a working box as unconfigured.
if grep -rqs 'disable_ps_mode' /etc/modprobe.d/ 2>/dev/null; then
    ok "rtw89 modprobe config installed ($(grep -rls 'disable_ps_mode' /etc/modprobe.d/ 2>/dev/null | tr '\n' ' '))."
else
    warn "No disable_ps_mode option found in /etc/modprobe.d/."
fi
[[ -f /etc/NetworkManager/conf.d/wifi-fix.conf ]] && ok "NetworkManager powersave config installed."
if [[ -x /etc/NetworkManager/dispatcher.d/99-wifi-powersave-off ]]; then
    ok "Power-save dispatcher installed."
else
    warn "No power-save dispatcher — NM's own setting does not reliably survive a reboot under iwd."
fi

ps_mode=$(cat /sys/module/rtw89_core/parameters/disable_ps_mode 2>/dev/null || echo 'n/a')
printf '   rtw89 disable_ps_mode: %s   (want Y)\n' "$ps_mode"

if command -v iw >/dev/null 2>&1 && [[ -d "/sys/class/net/$WIFI_DEV" ]]; then
    # This is the value that has regressed after a reboot before. Treat it as a
    # pass/fail check, not as trivia.
    ps_now=$(iw dev "$WIFI_DEV" get power_save 2>/dev/null | awk -F': ' '{print $2}')
    if [[ "$ps_now" == "off" ]]; then
        ok "$WIFI_DEV power_save is off."
    else
        warn "$WIFI_DEV power_save is '$ps_now' — REGRESSED. Expect latency spikes and stutter."
        warn "  Fix now:  sudo iw dev $WIFI_DEV set power_save off"
        warn "  Then find out why the dispatcher didn't fire:"
        warn "    journalctl -u NetworkManager -g dispatcher | tail"
        warn "  A link brought up by iwd/systemd-networkd rather than NetworkManager"
        warn "  never triggers NM's dispatcher scripts."
    fi
    printf '   link: %s\n' "$(iw dev "$WIFI_DEV" link 2>/dev/null | grep -E 'signal|tx bitrate' | tr '\n' ' ' | sed 's/\t//g')"
    printf '   errors: %s\n' "$(iw dev "$WIFI_DEV" station dump 2>/dev/null | grep -E 'tx retries|tx failed|beacon loss' | tr '\n' ' ' | sed 's/\t//g')"
fi
printf '   default qdisc: %s\n' "$(sysctl -n net.core.default_qdisc 2>/dev/null || echo '?')"

roam=$(journalctl -b 0 --no-pager -g 'roam-scan' 2>/dev/null | grep -ac roam)
probe=$(journalctl -b 0 --no-pager -g 'Update probe request failed' 2>/dev/null | grep -ac rtw89)
printf '   roam-scans this boot:  %s   (want 0)\n' "$roam"
printf '   probe failures:        %s   (want 0 — a nonzero count means the dongle is wedged)\n' "$probe"

# --- Sunshine ---
printf '\n[Sunshine]\n'
if command -v sunshine >/dev/null 2>&1; then
    sun_bin="$(readlink -f "$(command -v sunshine)")"
    if systemctl --user is-active --quiet sunshine 2>/dev/null; then
        ok "sunshine.service is ACTIVE."
    else
        warn "sunshine.service not active (needs a graphical session)."
    fi
    if getcap "$sun_bin" 2>/dev/null | grep -q cap_sys_admin; then
        ok "cap_sys_admin present (KMS capture OK)."
    else
        warn "cap_sys_admin MISSING on $sun_bin — capture will be a black screen."
    fi
    enc=$(grep -E '^\s*encoder' "$HOME/.config/sunshine/sunshine.conf" 2>/dev/null | awk -F'= *' '{print $2}')
    printf '   configured encoder: %s   (must be "software" on a BC-250)\n' "${enc:-<unset — defaults to hardware>}"
    if [[ -r "$HOME/.config/sunshine/sunshine.log" ]]; then
        printf '   last encoder init: %s\n' "$(grep -a 'Found H.264 encoder' "$HOME/.config/sunshine/sunshine.log" 2>/dev/null | tail -1 | sed 's/.*: //')"
    fi
    if coredumpctl list 2>/dev/null | grep -qi sunshine; then
        warn "Sunshine coredumps exist — for once it really did crash."
    else
        ok "No Sunshine coredumps (the usual case: the box died, not Sunshine)."
    fi
else
    warn "sunshine not installed."
fi

printf '   connected outputs: '
found=0
for s in /sys/class/drm/card*-*/status; do
    [[ -r "$s" ]] || continue
    if [[ "$(cat "$s")" == "connected" ]]; then
        printf '%s ' "$(basename "$(dirname "$s")" | sed 's/^card[0-9]*-//')"
        found=1
    fi
done
(( found )) || printf 'NONE — KMS capture has no framebuffer without a dummy plug or video= karg'
printf '\n'

# --- Tailscale ---
printf '\n[Tailscale]\n'
if command -v tailscale >/dev/null 2>&1; then
    if systemctl is-active --quiet tailscaled; then
        ok "tailscaled is ACTIVE."
        printf '   tailnet IPv4: %s\n' "$(tailscale ip -4 2>/dev/null | head -1)"
        if systemctl is-active --quiet firewalld 2>/dev/null; then
            if sudo -n firewall-cmd --zone=trusted --list-interfaces 2>/dev/null | grep -qw tailscale0; then
                ok "tailscale0 is in the firewalld trusted zone."
            else
                warn "tailscale0 not confirmed trusted in firewalld (or sudo needs a password)."
            fi
        fi
        printf '   peers listed: %s (excluding offline)\n' "$(tailscale status 2>/dev/null | grep -vc 'offline')"
        printf '   check playability from the CLIENT with: tailscale ping <this-host>\n'
        printf '     "via DERP(...)" = relayed and will stutter; "via <ip>:41641" = direct.\n'
    else
        warn "tailscaled installed but not running."
    fi
else
    warn "tailscale not installed."
fi

# --- Watchdog ---
printf '\n[Watchdog / forensics]\n'
wd="$(systemctl show -p RuntimeWatchdogUSec --value 2>/dev/null || echo '?')"
if [[ "$wd" == "0" || "$wd" == "" || "$wd" == "?" ]]; then
    warn "Hardware watchdog NOT armed — a hard lock stays dead until someone power-cycles it."
else
    ok "Watchdog armed (RuntimeWatchdogUSec=$wd)."
fi
[[ -e /dev/watchdog0 ]] && printf '   device: /dev/watchdog0 present\n' || warn "/dev/watchdog0 missing."

if systemctl is-active --quiet bc250-hb 2>/dev/null; then
    ok "bc250-hb heartbeat is running."
    [[ -r /var/log/bc250-diag/hb.stamp ]] && printf '   last heartbeat: %s\n' "$(cat /var/log/bc250-diag/hb.stamp)"
fi

# Did the previous boot end cleanly? A crash leaves no shutdown sequence at all.
printf '\n[Previous boot]\n'
if journalctl -b -1 --no-pager -g 'Reached target.*[Ss]hutdown|systemd-shutdown' >/dev/null 2>&1; then
    ok "Previous boot ended with a clean shutdown sequence."
else
    if journalctl -b -1 --no-pager -n1 >/dev/null 2>&1; then
        warn "Previous boot has NO shutdown sequence — that boot ended in a hard lock or power loss."
        printf '   last lines of that boot:\n'
        journalctl -b -1 --no-pager -n 5 2>/dev/null | sed 's/^/     /'
    else
        log "No previous boot in the journal to compare."
    fi
fi

printf '\n'
ok "Report complete."
