#!/usr/bin/env bash
# WiFi optimization. Targets Realtek rtw89 USB adapters (common and cheap),
# but the NM + sysctl tweaks are generic and help any WiFi card.

set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$HERE/lib/common.sh"

require_not_root

header "5. WiFi Optimization"
cat <<EOF
Ethernet is STRONGLY preferred on the BC-250. These tweaks help if you
really must use WiFi — especially Realtek rtw89 USB dongles, which park
aggressively and balloon ping under load.

Actions:
  • /etc/modprobe.d/rtw89-fix.conf         — disable rtw89 power save
  • /etc/NetworkManager/conf.d/wifi-fix.conf — disable NM WiFi powersave
  • /etc/sysctl.d/90-wifi-tune.conf        — fq_codel, BBR-friendly tuning
EOF

require_confirm "Proceed?"

log "Writing /etc/modprobe.d/rtw89-fix.conf…"
echo 'options rtw89_core disable_ps_mode=Y' \
    | sudo tee /etc/modprobe.d/rtw89-fix.conf >/dev/null

log "Writing /etc/NetworkManager/conf.d/wifi-fix.conf…"
sudo tee /etc/NetworkManager/conf.d/wifi-fix.conf >/dev/null <<'EOF'
[connection]
wifi.powersave=2

[device]
wifi.scan-rand-mac-address=no
EOF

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
    active_ssid="$(nmcli -t -f active,ssid dev wifi 2>/dev/null | awk -F: '$1=="yes"{print $2; exit}')"
    if [[ -n "${active_ssid:-}" ]]; then
        if confirm "Also disable powersave on the active SSID '$active_ssid'?"; then
            nmcli con mod "$active_ssid" 802-11-wireless.powersave 2 || true
        fi
    fi
fi

ok "WiFi step complete."
cat <<EOF

Verify:
  iw dev wlan0 get power_save                         # off
  cat /sys/module/rtw89_core/parameters/disable_ps_mode # Y (after reload)
  sysctl net.core.default_qdisc                        # fq_codel

Tip: for the rtw89 modprobe option to take effect, either reboot or
     unplug/replug the USB adapter after running this.
EOF
