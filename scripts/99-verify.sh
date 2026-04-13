#!/usr/bin/env bash
# Non-destructive health check. Prints a summary of which tweaks are live.

set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$HERE/lib/common.sh"

header "BC-250 Buddy — Verification Report"

# --- GPU governor ---
printf '\n[GPU governor]\n'
if systemctl is-active --quiet cyan-skillfish-governor-smu; then
    ok "cyan-skillfish-governor-smu is ACTIVE."
    for f in /sys/class/drm/card*/device/pp_dpm_sclk; do
        [[ -r "$f" ]] && { printf '   sclk states:\n'; sed 's/^/     /' "$f"; break; }
    done
else
    warn "cyan-skillfish-governor-smu not active."
fi

# --- CPU overclock ---
printf '\n[CPU overclock]\n'
if systemctl is-active --quiet bc250-smu-oc; then
    ok "bc250-smu-oc is ACTIVE."
    avg=$(awk '/cpu MHz/ {s+=$4; n++} END {if(n) printf "%.0f", s/n}' /proc/cpuinfo)
    printf '   average cpu MHz: %s\n' "$avg"
else
    warn "bc250-smu-oc not active (running at stock)."
fi

# --- Memory ---
printf '\n[Memory / swap]\n'
zs_on=$(cat /sys/module/zswap/parameters/enabled 2>/dev/null || echo '?')
zs_compressor=$(cat /sys/module/zswap/parameters/compressor 2>/dev/null || echo '?')
printf '   zswap.enabled:    %s\n' "$zs_on"
printf '   zswap.compressor: %s\n' "$zs_compressor"
printf '   swappiness:       %s\n' "$(sysctl -n vm.swappiness)"
swapon --show || true

# --- Mitigations ---
printf '\n[CPU mitigations]\n'
if grep -q 'mitigations=off' /proc/cmdline; then
    ok "mitigations=off is live."
else
    warn "mitigations are ON."
fi

# --- WiFi ---
printf '\n[WiFi]\n'
if [[ -f /etc/modprobe.d/rtw89-fix.conf ]]; then
    ok "rtw89 power-save disabled."
fi
if [[ -f /etc/NetworkManager/conf.d/wifi-fix.conf ]]; then
    ok "NetworkManager powersave config installed."
fi
qdisc=$(sysctl -n net.core.default_qdisc 2>/dev/null || echo '?')
printf '   default qdisc: %s\n' "$qdisc"

printf '\n'
ok "Report complete."
