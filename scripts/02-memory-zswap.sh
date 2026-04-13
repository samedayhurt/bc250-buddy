#!/usr/bin/env bash
# Replace zRAM with zswap + 32GB Btrfs swapfile.
# Prevents OOM crashes during shader compilation on the 16GB unified GDDR6.

set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$HERE/lib/common.sh"

require_not_root
require_bazzite

SWAP_DIR="/var/swap"
SWAP_FILE="$SWAP_DIR/swapfile"
SWAP_SIZE="${BC250_SWAP_SIZE:-32G}"
SWAPPINESS="${BC250_SWAPPINESS:-120}"

header "2. Memory — zswap + ${SWAP_SIZE} Btrfs swapfile"
cat <<EOF
The BC-250 shares 16GB GDDR6 between CPU and GPU. DXVK/VKD3D shader
compilation routinely blows past that. zswap + disk-backed swap is
more resilient than zRAM alone.

Actions:
  • Append kernel args: zswap.enabled=1 zswap.compressor=lz4
                       zswap.max_pool_percent=25 systemd.zram=0
  • Create Btrfs subvolume at ${SWAP_DIR}
  • Create ${SWAP_SIZE} swapfile at ${SWAP_FILE}
  • Add swapfile to /etc/fstab
  • Set vm.swappiness=${SWAPPINESS}
  • Fix SELinux contexts
  • Reboot required.
EOF

require_confirm "Proceed with zswap setup?"

log "Appending kernel arguments (idempotent)…"
sudo rpm-ostree kargs \
    --append-if-missing=zswap.enabled=1 \
    --append-if-missing=zswap.compressor=lz4 \
    --append-if-missing=zswap.max_pool_percent=25 \
    --append-if-missing=systemd.zram=0

if sudo btrfs subvolume show "$SWAP_DIR" >/dev/null 2>&1; then
    ok "Btrfs subvolume $SWAP_DIR already exists."
else
    log "Creating Btrfs subvolume $SWAP_DIR…"
    sudo btrfs subvolume create "$SWAP_DIR"
fi

if [[ -f "$SWAP_FILE" ]]; then
    ok "$SWAP_FILE already exists — skipping creation."
else
    log "Creating ${SWAP_SIZE} swapfile at $SWAP_FILE (this takes a moment)…"
    sudo btrfs filesystem mkswapfile --size "$SWAP_SIZE" "$SWAP_FILE"
fi

log "Enabling swap (if not already active)…"
if ! swapon --show | awk '{print $1}' | grep -qx "$SWAP_FILE"; then
    sudo swapon "$SWAP_FILE"
fi

FSTAB_LINE="$SWAP_FILE none swap defaults 0 0"
if ! file_contains /etc/fstab "$SWAP_FILE"; then
    log "Adding swapfile to /etc/fstab…"
    echo "$FSTAB_LINE" | sudo tee -a /etc/fstab >/dev/null
else
    ok "/etc/fstab already has the swapfile entry."
fi

log "Setting vm.swappiness=${SWAPPINESS}…"
echo "vm.swappiness = ${SWAPPINESS}" \
    | sudo tee /etc/sysctl.d/99-swappiness.conf >/dev/null
sudo sysctl -p /etc/sysctl.d/99-swappiness.conf >/dev/null

log "Restoring SELinux contexts on $SWAP_DIR…"
sudo restorecon -RF "$SWAP_DIR" || warn "restorecon returned non-zero (often harmless)."

ok "zswap + swapfile step complete."
cat <<EOF

After reboot, verify with:
  swapon --show
  cat /sys/module/zswap/parameters/enabled    # Y
  cat /sys/module/zswap/parameters/compressor # lz4
  sysctl vm.swappiness                        # ${SWAPPINESS}
EOF

reboot_notice
