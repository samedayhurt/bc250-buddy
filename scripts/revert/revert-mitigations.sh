#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "$HERE/../lib/common.sh"

require_not_root
require_bazzite

header "Revert: mitigations=off"
require_confirm "Re-enable CPU mitigations?"

sudo rpm-ostree kargs --delete-if-present=mitigations=off || true
ok "Kernel arg removed."
reboot_notice
