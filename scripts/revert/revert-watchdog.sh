#!/usr/bin/env bash
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "$HERE/../lib/common.sh"

require_not_root

header "Revert: watchdog + heartbeat"
require_confirm "Disarm the hardware watchdog and remove the heartbeat?"

if [[ -f /etc/systemd/system.conf.d/10-watchdog.conf ]]; then
    sudo rm -f /etc/systemd/system.conf.d/10-watchdog.conf
    # Re-exec so the watchdog is actually released rather than waiting for a boot.
    sudo systemctl daemon-reexec
    ok "Watchdog config removed and systemd re-executed."
else
    log "No watchdog config to remove."
fi

live="$(systemctl show -p RuntimeWatchdogUSec --value 2>/dev/null || echo '?')"
log "RuntimeWatchdogUSec is now: $live (want 0 / off)"

if [[ -f /etc/systemd/system/bc250-hb.service ]]; then
    sudo systemctl disable --now bc250-hb.service 2>/dev/null || true
    sudo rm -f /etc/systemd/system/bc250-hb.service
    sudo rm -f /usr/local/bin/bc250-hb
    sudo rm -f /etc/logrotate.d/bc250-diag
    sudo systemctl daemon-reload
    ok "bc250-hb.service removed."
    warn "Collected data was left in /var/log/bc250-diag/ — delete it by hand if you want it gone."
fi

ok "Watchdog reverted."
