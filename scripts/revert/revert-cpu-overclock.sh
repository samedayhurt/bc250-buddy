#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "$HERE/../lib/common.sh"

require_not_root

header "Revert: CPU overclock"
require_confirm "Disable bc250-smu-oc.service and return CPU to stock?"

sudo systemctl disable --now bc250-smu-oc.service 2>/dev/null || true

ok "CPU will return to stock (~3493 MHz) on next boot."
warn "pipx-installed tools (~/.local/bin/bc250-detect, bc250-apply) are left in place."
warn "Remove them with: pipx uninstall bc250_smu_oc"
