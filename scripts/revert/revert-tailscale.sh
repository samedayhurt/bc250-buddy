#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "$HERE/../lib/common.sh"

require_not_root

header "Revert: Tailscale"
cat <<'EOF'
This brings the interface down and stops the daemon. It does NOT remove the
device from your tailnet — do that in the Tailscale admin console, or the node
will sit there as a stale offline entry.
EOF

require_confirm "Stop and disable tailscaled?"

sudo tailscale down 2>/dev/null || true
sudo systemctl disable --now tailscaled.service 2>/dev/null || true
ok "tailscaled stopped and disabled."

if confirm "Also log out (forget the node key)?"; then
    sudo systemctl start tailscaled.service 2>/dev/null || true
    sudo tailscale logout 2>/dev/null || warn "logout failed — do it from the admin console."
    sudo systemctl stop tailscaled.service 2>/dev/null || true
    ok "Logged out."
fi

if systemctl is-active --quiet firewalld 2>/dev/null; then
    if sudo firewall-cmd --zone=trusted --list-interfaces 2>/dev/null | grep -qw tailscale0; then
        if confirm "Remove tailscale0 from the firewalld trusted zone?"; then
            sudo firewall-cmd --permanent --zone=trusted --remove-interface=tailscale0 || true
            sudo firewall-cmd --reload
            ok "Interface removed from trusted zone."
        fi
    fi
fi

warn "The tailscale package itself was left installed (it ships in the Bazzite image)."
ok "Tailscale reverted."
