#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "$HERE/../lib/common.sh"

require_not_root
require_bazzite

header "Revert: GPU governor"
require_confirm "Switch back to oberon-governor and remove cyan-skillfish-governor-smu?"

sudo systemctl disable --now cyan-skillfish-governor-smu.service || true
if systemctl list-unit-files | grep -q '^oberon-governor\.service'; then
    sudo systemctl enable --now oberon-governor.service || true
fi
if pkg_layered cyan-skillfish-governor-smu; then
    sudo rpm-ostree uninstall -y cyan-skillfish-governor-smu || true
fi

ok "Revert staged — reboot to finish."
reboot_notice
