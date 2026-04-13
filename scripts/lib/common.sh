#!/usr/bin/env bash
# Shared helpers for bc250-buddy scripts. Source this file — don't run directly.

set -euo pipefail

# ---- Colors / formatting --------------------------------------------------
if [[ -t 1 ]]; then
    C_RED=$'\033[0;31m'
    C_GREEN=$'\033[0;32m'
    C_YELLOW=$'\033[0;33m'
    C_BLUE=$'\033[0;34m'
    C_BOLD=$'\033[1m'
    C_DIM=$'\033[2m'
    C_RESET=$'\033[0m'
else
    C_RED='' C_GREEN='' C_YELLOW='' C_BLUE='' C_BOLD='' C_DIM='' C_RESET=''
fi

log()     { printf '%s==>%s %s\n' "$C_BLUE$C_BOLD" "$C_RESET" "$*"; }
ok()      { printf '%s✓%s %s\n' "$C_GREEN" "$C_RESET" "$*"; }
warn()    { printf '%s!%s %s\n' "$C_YELLOW" "$C_RESET" "$*" >&2; }
err()     { printf '%s✗%s %s\n' "$C_RED" "$C_RESET" "$*" >&2; }
header()  {
    printf '\n%s%s%s\n' "$C_BOLD" "$1" "$C_RESET"
    printf '%s%s%s\n' "$C_DIM" "$(printf '%*s' "${#1}" '' | tr ' ' '-')" "$C_RESET"
}

# ---- Confirmation ---------------------------------------------------------
# Honor BC250_ASSUME_YES=1 for unattended runs.
: "${BC250_ASSUME_YES:=0}"

confirm() {
    local prompt="${1:-Proceed?}"
    if [[ "$BC250_ASSUME_YES" == "1" ]]; then
        return 0
    fi
    local reply
    read -r -p "$prompt [y/N] " reply
    [[ "$reply" =~ ^[Yy]([Ee][Ss])?$ ]]
}

require_confirm() {
    if ! confirm "$@"; then
        warn "Skipped by user."
        return 1
    fi
    return 0
}

# ---- Environment sanity ---------------------------------------------------
require_not_root() {
    if [[ $EUID -eq 0 ]]; then
        err "Run this script as your regular user — it will sudo when it needs to."
        exit 1
    fi
}

require_sudo() {
    if ! sudo -v; then
        err "sudo is required. Aborting."
        exit 1
    fi
}

require_bazzite() {
    if ! command -v rpm-ostree >/dev/null 2>&1; then
        err "rpm-ostree not found. This script targets Bazzite / Fedora Atomic."
        exit 1
    fi
}

# ---- Small helpers --------------------------------------------------------
file_contains() { [[ -f "$1" ]] && grep -qF -- "$2" "$1"; }

kargs_has() {
    rpm-ostree kargs 2>/dev/null | tr ' ' '\n' | grep -qE "^${1}(=.*)?$"
}

pkg_layered() {
    rpm-ostree status 2>/dev/null | grep -q "LayeredPackages:.*\b${1}\b" ||
        rpm-ostree status --json 2>/dev/null | grep -q "\"${1}\""
}

service_enabled() { systemctl is-enabled --quiet "$1" 2>/dev/null; }
service_active()  { systemctl is-active  --quiet "$1" 2>/dev/null; }

reboot_notice() {
    warn "A reboot is required for these changes to take effect."
    if confirm "Reboot now?"; then
        sudo systemctl reboot
    else
        warn "Remember to reboot before running dependent steps."
    fi
}
