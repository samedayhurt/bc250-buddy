#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "$HERE/../lib/common.sh"

require_not_root

DEST=/usr/local/bin/bc250-cu-live-manager
UNIT=bc250-cu-live-manager.service

header "Revert: GPU compute-unit (WGP) unlock"

if [[ ! -x "$DEST" ]]; then
    warn "$DEST not present — nothing to revert."
    exit 0
fi

require_confirm "Restore stock dispatch and remove the boot service?"

# Order matters: restore the registers while the tool is still installed, then
# tear down the service.
log "Restoring stock dispatch topology…"
sudo "$DEST" --yes stock-dispatch || warn "stock-dispatch failed — a reboot also restores the driver default."

log "Removing the boot service…"
sudo "$DEST" --yes uninstall-service || {
    warn "uninstall-service failed; removing the unit directly."
    sudo systemctl disable --now "$UNIT" 2>/dev/null || true
    sudo rm -f "/etc/systemd/system/$UNIT"
    sudo systemctl daemon-reload
}

# An older version of the manager used a udev rule instead of a unit.
sudo rm -f /etc/udev/rules.d/99-bc250-cu-live-manager.rules

if confirm "Also remove $DEST and /etc/bc250-cu-live-manager.conf?"; then
    sudo rm -f "$DEST" /etc/bc250-cu-live-manager.conf
    ok "Manager and config removed."
else
    warn "Left in place. The registers are stock but the tool is still installed."
fi

ok "CU unlock reverted. Reboot to confirm the driver comes up with stock topology."
