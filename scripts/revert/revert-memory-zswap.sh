#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "$HERE/../lib/common.sh"

require_not_root
require_bazzite

SWAP_FILE="/var/swap/swapfile"
SWAP_DIR="/var/swap"

header "Revert: zswap + swapfile"
warn "This disables swap, deletes the 32GB swapfile, and clears kernel args."
require_confirm "Proceed?"

sudo swapoff "$SWAP_FILE" 2>/dev/null || true

if [[ -f /etc/fstab ]] && grep -qF "$SWAP_FILE" /etc/fstab; then
    log "Removing swapfile line from /etc/fstab…"
    sudo sed -i.bak "\|$SWAP_FILE|d" /etc/fstab
fi

if sudo btrfs subvolume show "$SWAP_DIR" >/dev/null 2>&1; then
    log "Deleting Btrfs subvolume $SWAP_DIR…"
    sudo btrfs subvolume delete "$SWAP_DIR" || true
fi

sudo rm -f /etc/sysctl.d/99-swappiness.conf

log "Removing zswap kernel args…"
sudo rpm-ostree kargs \
    --delete-if-present=zswap.enabled=1 \
    --delete-if-present=zswap.compressor=lz4 \
    --delete-if-present=zswap.max_pool_percent=25 \
    --delete-if-present=systemd.zram=0 || true

ok "Revert staged."
reboot_notice
