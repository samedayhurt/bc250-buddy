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

sudo systemctl reload NetworkManager || sudo systemctl restart NetworkManager || true

ok "WiFi config removed."
warn "Reboot recommended so the rtw89 module reloads with defaults."
