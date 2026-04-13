#!/usr/bin/env bash
# CPU overclock via bc250_smu_oc.
# Verified-good starting point: 3850 MHz @ 1150 mV, scale=-35, max_temperature=90.

set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$HERE/lib/common.sh"

require_not_root
require_bazzite

FREQ="${BC250_OC_FREQ:-3850}"
VID="${BC250_OC_VID:-1150}"
SCALE="${BC250_OC_SCALE:--35}"
TMAX="${BC250_OC_TMAX:-90}"
SRC_DIR="${BC250_OC_SRC:-$HOME/bc250_smu_oc}"

header "3. CPU Overclock — bc250_smu_oc"
cat <<EOF
Target:   ${FREQ} MHz @ ${VID} mV (scale=${SCALE}, max_temperature=${TMAX})
Stock is ~3493 MHz. Verified stable on a silicon-average chip with good
cooling (<70 C at stock under stress).

SAFETY: never exceed 1300 mV. Work up in 100 MHz / 25 mV steps if you want
to push further than the defaults above.

Actions:
  • Layer packages: stress, pipx
  • Clone/update bc250_smu_oc → ${SRC_DIR}
  • pipx install .
  • bc250-detect stress-test at target frequency
  • bc250-apply --install overclock.conf
  • Enable bc250-smu-oc.service
EOF

require_confirm "Proceed with CPU overclock?"

need_reboot_for_pkgs=0
for pkg in stress pipx; do
    if pkg_layered "$pkg"; then
        ok "$pkg already layered."
    else
        log "Layering $pkg…"
        sudo rpm-ostree install -y "$pkg"
        need_reboot_for_pkgs=1
    fi
done

if [[ "$need_reboot_for_pkgs" == "1" ]]; then
    warn "stress/pipx were just layered. You MUST reboot before continuing"
    warn "with this script (bc250-detect depends on the stress binary)."
    if confirm "Reboot now and re-run this script afterward?"; then
        sudo systemctl reboot
        exit 0
    else
        err "Cannot continue without reboot. Exiting."
        exit 1
    fi
fi

if [[ -d "$SRC_DIR/.git" ]]; then
    log "Updating $SRC_DIR…"
    git -C "$SRC_DIR" pull --ff-only
else
    log "Cloning bc250_smu_oc → $SRC_DIR…"
    git clone https://github.com/bc250-collective/bc250_smu_oc.git "$SRC_DIR"
fi

log "Installing with pipx…"
( cd "$SRC_DIR" && pipx install --force . )

# Make sure ~/.local/bin is on PATH for this shell.
export PATH="$HOME/.local/bin:$PATH"

log "Stress-testing at ${FREQ} MHz / ${VID} mV (takes ~1 minute)…"
warn "If your fans spin up hard, that's expected."
bc250-detect --frequency "$FREQ" --vid "$VID"

log "Writing overclock.conf and applying…"
cat >/tmp/overclock.conf <<EOF
[overclock]
frequency = ${FREQ}
scale = ${SCALE}
max_temperature = ${TMAX}
EOF

( cd /tmp && bc250-apply --install overclock.conf )

log "Enabling bc250-smu-oc.service…"
sudo systemctl enable --now bc250-smu-oc.service

ok "CPU overclock applied."
cat <<EOF

Verify:
  systemctl status bc250-smu-oc
  grep 'cpu MHz' /proc/cpuinfo | head -6   # should read ~${FREQ}

If the system becomes unstable:
  sudo systemctl disable --now bc250-smu-oc
  # Or from GRUB, boot the previous rpm-ostree deployment.
EOF
