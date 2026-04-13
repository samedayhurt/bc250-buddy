#!/usr/bin/env bash
# One-line installer.
#
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/samedayhurt/bc250-buddy/main/bootstrap.sh | bash
#
# Clones the repo to ~/bc250-buddy (or updates if present) and launches
# the interactive installer.

set -euo pipefail

REPO_URL="${BC250_REPO:-https://github.com/samedayhurt/bc250-buddy.git}"
DEST="${BC250_DEST:-$HOME/bc250-buddy}"

if [[ $EUID -eq 0 ]]; then
    echo "Run as your regular user, not root. The scripts will sudo when needed." >&2
    exit 1
fi

command -v git >/dev/null 2>&1 || {
    echo "git is required. Install it first (sudo rpm-ostree install git && sudo reboot)." >&2
    exit 1
}

if [[ -d "$DEST/.git" ]]; then
    echo "==> Updating existing checkout at $DEST"
    git -C "$DEST" pull --ff-only
else
    echo "==> Cloning bc250-buddy to $DEST"
    git clone "$REPO_URL" "$DEST"
fi

cd "$DEST"
exec ./install.sh "$@"
