#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "$HERE/../lib/common.sh"

require_not_root

CONF="$HOME/.config/sunshine/sunshine.conf"

header "Revert: Sunshine"
require_confirm "Disable sunshine.service and restore the previous config?"

systemctl --user disable --now sunshine.service 2>/dev/null || true
ok "sunshine.service disabled."

# Restore the newest backup this repo made, if there is one.
latest_backup="$(ls -1t "$CONF".bak-* 2>/dev/null | head -1 || true)"
if [[ -n "$latest_backup" ]]; then
    if confirm "Restore $latest_backup over the current config?"; then
        cp -a "$latest_backup" "$CONF"
        ok "Config restored from $(basename "$latest_backup")."
    fi
else
    warn "No bc250-buddy config backup found."
    warn "Leaving $CONF in place — delete it by hand to reset Sunshine to defaults."
fi

# Pairing state and credentials are deliberately left alone: wiping them means
# re-pairing every client, which is rarely what "revert" is meant to do.
warn "Paired clients and the admin login were NOT removed."
warn "To reset those too: rm -rf ~/.config/sunshine/credentials ~/.config/sunshine/sunshine_state.json"

if systemctl is-active --quiet firewalld 2>/dev/null; then
    if sudo firewall-cmd --list-ports 2>/dev/null | grep -q '47984-47990/tcp'; then
        if confirm "Also close the Sunshine firewall ports this repo opened?"; then
            sudo firewall-cmd --permanent --remove-port=47984-47990/tcp || true
            sudo firewall-cmd --permanent --remove-port=48010/tcp || true
            sudo firewall-cmd --permanent --remove-port=47998-48000/udp || true
            sudo firewall-cmd --permanent --remove-port=48002/udp || true
            sudo firewall-cmd --reload
            ok "Ports closed."
        fi
    fi
fi

ok "Sunshine reverted."
