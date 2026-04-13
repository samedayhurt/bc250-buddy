#!/usr/bin/env bash
# Install cyan-skillfish-governor-smu for BC-250 GPU clock/voltage management.
# Replaces the older oberon-governor.

set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$HERE/lib/common.sh"

require_not_root
require_bazzite

header "1. GPU Governor — cyan-skillfish-governor-smu"
cat <<EOF
The BC-250 GPU doesn't work with stock AMD power management. This installs
cyan-skillfish-governor-smu, which dynamically clocks the GPU between
roughly 350 MHz (idle) and 2230 MHz (load).

Actions:
  • Stop and disable oberon-governor (if present)
  • Enable COPR repo: filippor/bazzite
  • Layer package: cyan-skillfish-governor-smu (rpm-ostree)
  • Enable service: cyan-skillfish-governor-smu.service
  • Reboot required to pick up the layered package.
EOF

require_confirm "Proceed with GPU governor install?"

if systemctl list-unit-files | grep -q '^oberon-governor\.service'; then
    log "Disabling oberon-governor (kept on disk as a fallback)…"
    sudo systemctl stop oberon-governor  2>/dev/null || true
    sudo systemctl disable oberon-governor 2>/dev/null || true
fi

if [[ ! -f /etc/yum.repos.d/_copr:copr.fedorainfracloud.org:filippor:bazzite.repo ]]; then
    log "Enabling COPR filippor/bazzite…"
    sudo dnf5 copr enable -y filippor/bazzite 2>/dev/null \
        || sudo dnf copr enable -y filippor/bazzite
else
    ok "COPR filippor/bazzite already enabled."
fi

if pkg_layered cyan-skillfish-governor-smu; then
    ok "cyan-skillfish-governor-smu already layered."
else
    log "Layering cyan-skillfish-governor-smu…"
    sudo rpm-ostree install -y cyan-skillfish-governor-smu
fi

log "Enabling cyan-skillfish-governor-smu.service on next boot…"
sudo systemctl enable cyan-skillfish-governor-smu.service || true

ok "GPU governor step complete."
cat <<EOF

After reboot, verify with:
  systemctl status cyan-skillfish-governor-smu
  cat /sys/class/drm/card*/device/pp_dpm_sclk

Tune the voltage/frequency curve in:
  /etc/cyan-skillfish-governor-smu/config.toml
EOF

reboot_notice
