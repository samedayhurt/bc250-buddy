#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "$HERE/../lib/common.sh"

require_not_root

header "Revert: WiFi tweaks"
require_confirm "Remove bc250-buddy WiFi config files?"

sudo rm -f /etc/modprobe.d/rtw89-fix.conf
sudo rm -f /etc/NetworkManager/conf.d/wifi-fix.conf
sudo rm -f /etc/sysctl.d/90-wifi-tune.conf
sudo rm -f /etc/NetworkManager/dispatcher.d/99-wifi-powersave-off

# Only remove main.conf if it is the one we wrote — someone may have their own.
if [[ -f /etc/iwd/main.conf ]]; then
    if grep -q 'A stationary box with a single AP' /etc/iwd/main.conf 2>/dev/null; then
        sudo rm -f /etc/iwd/main.conf
        sudo systemctl restart iwd 2>/dev/null || true
        ok "Removed /etc/iwd/main.conf (roam scanning is enabled again)."
    else
        warn "/etc/iwd/main.conf was not written by bc250-buddy — left in place."
        warn "Remove the [Scan] DisableRoamingScan line by hand if you want roaming back."
    fi
fi

sudo systemctl reload NetworkManager || sudo systemctl restart NetworkManager || true

ok "WiFi config removed."
warn "Reboot recommended so the rtw89 module reloads with defaults."
warn "Note: re-enabling roam scanning restores the ~65 s stutter if you stream over WiFi."
