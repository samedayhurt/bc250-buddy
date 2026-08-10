#!/usr/bin/env bash
# bc250-buddy — interactive installer / menu.
#
# Usage:
#   ./install.sh                 # interactive menu
#   ./install.sh all             # run every module in order
#   ./install.sh perf            # performance modules only
#   ./install.sh stream          # streaming modules only (wifi, sunshine, tailscale, watchdog)
#   ./install.sh gpu             # run a single module
#   ./install.sh verify          # print status report
#   BC250_ASSUME_YES=1 ./install.sh all   # unattended (dangerous — read the scripts)

set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS="$HERE/scripts"
# shellcheck source=scripts/lib/common.sh
source "$SCRIPTS/lib/common.sh"

banner() {
    cat <<'EOF'

   ██████╗  ██████╗██████╗ ███████╗ ██████╗     ██████╗ ██╗   ██╗██████╗ ██████╗ ██╗   ██╗
   ██╔══██╗██╔════╝╚════██╗██╔════╝██╔═████╗    ██╔══██╗██║   ██║██╔══██╗██╔══██╗╚██╗ ██╔╝
   ██████╔╝██║      █████╔╝███████╗██║██╔██║    ██████╔╝██║   ██║██║  ██║██║  ██║ ╚████╔╝
   ██╔══██╗██║     ██╔═══╝ ╚════██║████╔╝██║    ██╔══██╗██║   ██║██║  ██║██║  ██║  ╚██╔╝
   ██████╔╝╚██████╗███████╗███████║╚██████╔╝    ██████╔╝╚██████╔╝██████╔╝██████╔╝   ██║
   ╚═════╝  ╚═════╝╚══════╝╚══════╝ ╚═════╝     ╚═════╝  ╚═════╝ ╚═════╝ ╚═════╝    ╚═╝

   BC-250 → Bazzite Steam Machine setup helper
EOF
}

MENU_ITEMS=(
    "gpu:GPU governor (cyan-skillfish-governor-smu)"
    "mem:Memory — zswap + 32GB Btrfs swapfile"
    "cpu:CPU overclock (~3.85 GHz)"
    "mit:Disable CPU mitigations (+3-5% FPS)"
    "wifi:WiFi optimization (if not on Ethernet)"
    "sunshine:Sunshine host — software encode + KMS capture"
    "tailscale:Tailscale — stream from outside the LAN"
    "watchdog:Hardware watchdog + crash forensics"
    "cu:GPU compute-unit (WGP) unlock — experimental, opt-in"
    "verify:Verify current system state"
    "perf:Performance set (mem, gpu, cpu, mit)"
    "stream:Streaming set (wifi, sunshine, tailscale, watchdog)"
    "all:Everything, in order"
    "revert:Revert menu"
    "quit:Quit"
)

run_module() {
    case "$1" in
        gpu)       bash "$SCRIPTS/01-gpu-governor.sh" ;;
        mem)       bash "$SCRIPTS/02-memory-zswap.sh" ;;
        cpu)       bash "$SCRIPTS/03-cpu-overclock.sh" ;;
        mit)       bash "$SCRIPTS/04-mitigations-off.sh" ;;
        wifi)      bash "$SCRIPTS/05-wifi-optimize.sh" ;;
        sunshine)  bash "$SCRIPTS/06-sunshine.sh" ;;
        tailscale) bash "$SCRIPTS/07-tailscale.sh" ;;
        watchdog)  bash "$SCRIPTS/08-watchdog.sh" ;;
        cu)        bash "$SCRIPTS/09-cu-unlock.sh" ;;
        verify)    bash "$SCRIPTS/99-verify.sh" ;;
        perf)
            # Memory first (reduces OOM risk while layering other packages),
            # then GPU governor, then CPU overclock, then mitigations.
            # Each module offers its own reboot prompt.
            bash "$SCRIPTS/02-memory-zswap.sh"
            bash "$SCRIPTS/01-gpu-governor.sh"
            bash "$SCRIPTS/03-cpu-overclock.sh"
            bash "$SCRIPTS/04-mitigations-off.sh"
            ;;
        stream)
            # Network first: fixing the roam-scan stutter before you start
            # streaming saves you from blaming Sunshine for a radio problem.
            bash "$SCRIPTS/05-wifi-optimize.sh"
            bash "$SCRIPTS/06-sunshine.sh"
            bash "$SCRIPTS/07-tailscale.sh"
            bash "$SCRIPTS/08-watchdog.sh"
            ;;
        all)
            # 'cu' is deliberately NOT here. It writes low-level GPU registers,
            # raises power draw on a board that is easy to underfeed, and has no
            # benchmark behind it. Opt in with './install.sh cu'.
            run_module perf
            run_module stream
            ;;
        *)         err "Unknown module: $1"; return 2 ;;
    esac
}

revert_menu() {
    header "Revert menu"
    local opts=(
        "gpu:GPU governor"
        "mem:zswap + swapfile"
        "cpu:CPU overclock"
        "mit:CPU mitigations"
        "wifi:WiFi tweaks"
        "sunshine:Sunshine host config"
        "tailscale:Tailscale"
        "watchdog:Watchdog + heartbeat"
        "cu:GPU compute-unit unlock"
        "back:Back to main menu"
    )
    PS3=$'\nChoose revert action: '
    local labels=() keys=()
    for item in "${opts[@]}"; do
        keys+=("${item%%:*}")
        labels+=("${item#*:}")
    done
    select choice in "${labels[@]}"; do
        [[ -z "$choice" ]] && continue
        local key="${keys[$((REPLY-1))]}"
        case "$key" in
            gpu)       bash "$SCRIPTS/revert/revert-gpu-governor.sh" ;;
            mem)       bash "$SCRIPTS/revert/revert-memory-zswap.sh" ;;
            cpu)       bash "$SCRIPTS/revert/revert-cpu-overclock.sh" ;;
            mit)       bash "$SCRIPTS/revert/revert-mitigations.sh" ;;
            wifi)      bash "$SCRIPTS/revert/revert-wifi.sh" ;;
            sunshine)  bash "$SCRIPTS/revert/revert-sunshine.sh" ;;
            tailscale) bash "$SCRIPTS/revert/revert-tailscale.sh" ;;
            watchdog)  bash "$SCRIPTS/revert/revert-watchdog.sh" ;;
            cu)        bash "$SCRIPTS/revert/revert-cu-unlock.sh" ;;
            back) return 0 ;;
        esac
    done
}

interactive_menu() {
    banner
    while true; do
        header "Main menu"
        local labels=() keys=()
        for item in "${MENU_ITEMS[@]}"; do
            keys+=("${item%%:*}")
            labels+=("${item#*:}")
        done
        PS3=$'\nChoose an option: '
        select choice in "${labels[@]}"; do
            [[ -z "$choice" ]] && continue
            local key="${keys[$((REPLY-1))]}"
            case "$key" in
                quit)   ok "Bye."; exit 0 ;;
                revert) revert_menu ;;
                *)      run_module "$key" || true ;;
            esac
            break
        done
    done
}

main() {
    require_not_root
    if [[ $# -eq 0 ]]; then
        interactive_menu
    else
        for arg in "$@"; do
            run_module "$arg"
        done
    fi
}

main "$@"
