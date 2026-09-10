#!/usr/bin/env bash
# WiFi optimization. Targets Realtek rtw89 USB adapters (common and cheap),
# but the iwd, NM and sysctl tweaks are generic and help any WiFi card.
#
# The roam-scan fix below is the single most important item in this repo for
# anyone streaming over WiFi. See STREAMING.md §"The 65-second stutter".
#
# Env overrides:
#   BC250_WIFI_DEV=wlan0     # override interface autodetection

set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$HERE/lib/common.sh"

require_not_root

WIFI_DEV="${BC250_WIFI_DEV:-$(find /sys/class/net -maxdepth 1 -name 'wl*' -printf '%f\n' 2>/dev/null | head -n1)}"
WIFI_DEV="${WIFI_DEV:-wlan0}"

header "5. WiFi Optimization"
cat <<EOF
Ethernet is STRONGLY preferred on the BC-250. These tweaks help if you
really must use WiFi — especially Realtek rtw89 USB dongles, which park
aggressively, balloon ping under load, and can wedge outright.

Interface: $WIFI_DEV

Actions:
  • /etc/iwd/main.conf                       — stop periodic roam scanning
  • /etc/modprobe.d/rtw89-fix.conf           — disable rtw89 internal power save
  • /etc/NetworkManager/conf.d/wifi-fix.conf — disable NM WiFi powersave
  • /etc/NetworkManager/dispatcher.d/99-wifi-powersave-off
                                             — enforce power-save off per link-up
  • /etc/sysctl.d/90-wifi-tune.conf          — fq_codel, anti-bufferbloat
EOF

require_confirm "Proceed?"

# ---------------------------------------------------------------------------
# 1. iwd roam scanning — the stutter fix
# ---------------------------------------------------------------------------
# On a stationary box that can see exactly one AP, iwd still issues a roam-scan
# roughly every 65 seconds, forever. Each scan pulls the radio off-channel for a
# few hundred milliseconds, which a live video stream cannot hide — it shows up
# as a hitch "every minute or two".
#
# Worse, on USB dongles the radio sometimes fails to come back from a scan and
# then logs 'Update probe request failed' once per scan, forever, until the
# machine locks up. Treat the first occurrence of that message as an early
# warning, not as noise.
if [[ -d /etc/iwd ]] || service_active iwd || [[ -x /usr/libexec/iwd ]]; then
    if service_active iwd; then
        ok "iwd is the WiFi backend — the roam-scan fix applies."
    else
        log "iwd is present but not active; writing the config anyway (harmless)."
    fi

    log "Writing /etc/iwd/main.conf…"
    sudo mkdir -p /etc/iwd
    if [[ -f /etc/iwd/main.conf ]] && ! file_contains /etc/iwd/main.conf 'DisableRoamingScan'; then
        # Don't clobber someone's existing iwd tuning.
        warn "/etc/iwd/main.conf exists without DisableRoamingScan."
        warn "Add this stanza by hand rather than letting the script overwrite your file:"
        printf '\n    [Scan]\n    DisableRoamingScan=true\n    DisablePeriodicScan=false\n\n'
    else
        sudo tee /etc/iwd/main.conf >/dev/null <<'EOF'
[Scan]
# A stationary box with a single AP has nothing to roam to. Each roam scan
# takes the radio off-channel and shows up as a stutter in a live stream.
DisableRoamingScan=true
# Left enabled: this is the scan that populates the network list in the UI.
DisablePeriodicScan=false
EOF
        sudo systemctl restart iwd 2>/dev/null || true
        ok "Roam scanning disabled."
    fi
else
    warn "iwd not found — you are probably on wpa_supplicant."
    warn "There is no clean equivalent knob there. If you get periodic stutter,"
    warn "switching NetworkManager to the iwd backend is the fix:"
    printf '\n    printf "[device]\\nwifi.backend=iwd\\n" | sudo tee /etc/NetworkManager/conf.d/wifi-backend.conf\n\n'
fi

# ---------------------------------------------------------------------------
# 2. Driver-level power save
# ---------------------------------------------------------------------------
# This is a SEPARATE layer from 'iw dev <dev> set power_save off'. That one
# covers mac80211; this covers the rtw89 driver's own internal PS state machine,
# which stays enabled otherwise and is a known source of latency spikes.
log "Writing /etc/modprobe.d/rtw89-fix.conf…"
echo 'options rtw89_core disable_ps_mode=1' \
    | sudo tee /etc/modprobe.d/rtw89-fix.conf >/dev/null

# ---------------------------------------------------------------------------
# 3. NetworkManager power save
# ---------------------------------------------------------------------------
log "Writing /etc/NetworkManager/conf.d/wifi-fix.conf…"
sudo tee /etc/NetworkManager/conf.d/wifi-fix.conf >/dev/null <<'EOF'
[connection]
wifi.powersave=2

[device]
wifi.scan-rand-mac-address=no
EOF

# ---------------------------------------------------------------------------
# 4. Dispatcher script — because the above does not reliably stick
# ---------------------------------------------------------------------------
# Regression trap, learned the hard way: power-save was turned off and made
# persistent with 'nmcli connection modify <ssid> 802-11-wireless.powersave 2',
# and it came back as 'on' after the next reboot regardless. The nmcli setting
# is not reliably honoured under the iwd backend, so enforce it at the nl80211
# layer on every link-up instead.
#
# The stakes: power-save ON took idle ping from 63 ms avg / 1.8 ms jitter to
# 124 ms avg / 70 ms jitter / 364 ms max.
DISPATCH=/etc/NetworkManager/dispatcher.d/99-wifi-powersave-off
log "Writing $DISPATCH…"
sudo tee "$DISPATCH" >/dev/null <<EOF
#!/bin/sh
# Installed by bc250-buddy. Force WiFi power-save off whenever the link comes
# up — the nmcli/NM settings do not reliably survive a reboot under iwd.
IFACE="\$1"
ACTION="\$2"

case "\$IFACE" in
    wl*) ;;
    *) exit 0 ;;
esac

case "\$ACTION" in
    up|dhcp4-change|dhcp6-change)
        /usr/sbin/iw dev "\$IFACE" set power_save off 2>/dev/null \\
            || /sbin/iw dev "\$IFACE" set power_save off 2>/dev/null \\
            || iw dev "\$IFACE" set power_save off 2>/dev/null
        ;;
esac
exit 0
EOF
sudo chmod 0755 "$DISPATCH"
sudo chown root:root "$DISPATCH"
ok "Dispatcher installed (runs on every WiFi link-up)."

# Apply immediately to the current link too.
if command -v iw >/dev/null 2>&1 && [[ -d "/sys/class/net/$WIFI_DEV" ]]; then
    sudo iw dev "$WIFI_DEV" set power_save off 2>/dev/null || true
fi

# ---------------------------------------------------------------------------
# 5. USB autosuspend
# ---------------------------------------------------------------------------
# Reading this is counter-intuitive: 'on' means runtime PM is DISABLED, which is
# what you want. 'auto' means autosuspend is ENABLED, which can drop a dongle
# mid-stream.
for pc in /sys/bus/usb/devices/*/power/control; do
    [[ -r "$pc" ]] || continue
    if [[ "$(cat "$pc" 2>/dev/null)" == "auto" ]]; then
        dev="${pc%/power/control}"
        # Only touch devices that actually look like a wireless adapter.
        if grep -qi 'rtw\|mt79\|8852\|wireless\|802.11' "$dev/product" 2>/dev/null; then
            log "Disabling USB autosuspend on $(basename "$dev") ($(cat "$dev/product" 2>/dev/null))…"
            echo on | sudo tee "$pc" >/dev/null || true
        fi
    fi
done

# ---------------------------------------------------------------------------
# 6. Network stack tuning
# ---------------------------------------------------------------------------
log "Writing /etc/sysctl.d/90-wifi-tune.conf…"
sudo tee /etc/sysctl.d/90-wifi-tune.conf >/dev/null <<'EOF'
net.core.default_qdisc = fq_codel
net.ipv4.tcp_ecn = 1
net.ipv4.tcp_low_latency = 1
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_mtu_probing = 1
net.ipv4.tcp_fastopen = 3
EOF

log "Applying sysctl settings now…"
sudo sysctl -p /etc/sysctl.d/90-wifi-tune.conf >/dev/null

log "Reloading NetworkManager…"
sudo systemctl reload NetworkManager || sudo systemctl restart NetworkManager

if command -v nmcli >/dev/null 2>&1; then
    active_ssid="$(nmcli -t -f active,ssid dev wifi 2>/dev/null | awk -F: '$1=="yes"{print $2; exit}' || true)"
    if [[ -n "${active_ssid:-}" ]]; then
        if confirm "Also disable powersave on the active SSID '$active_ssid'?"; then
            # Belt and braces. The dispatcher above is what actually holds.
            nmcli con mod "$active_ssid" 802-11-wireless.powersave 2 || true
        fi
    fi
fi

ok "WiFi step complete."
cat <<EOF

Verify:
  iw dev $WIFI_DEV get power_save                        # off
  cat /sys/module/rtw89_core/parameters/disable_ps_mode  # Y (after reload/reboot)
  sysctl net.core.default_qdisc                          # fq_codel
  journalctl -b 0 -g roam-scan | grep -c roam            # 0
  journalctl -b 0 -g 'Update probe request failed' | wc -l   # 0

Re-check 'get power_save' after every reboot — it has regressed before.

Tip: for the rtw89 modprobe option to take effect, either reboot or
     unplug/replug the USB adapter after running this.
EOF
