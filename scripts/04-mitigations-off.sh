#!/usr/bin/env bash
# Disable CPU mitigations via kernel arg. +3–5% FPS. Gaming machine only.

set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$HERE/lib/common.sh"

require_not_root
require_bazzite

header "4. Disable CPU mitigations"
cat <<EOF
Appends kernel arg: mitigations=off

This disables Spectre / Meltdown / MDS / etc. mitigations. Worth roughly
3-5% FPS in CPU-bound games. Safe ONLY on a dedicated gaming machine
that doesn't run untrusted code. Do not enable on a shared workstation
or anything handling secrets.
EOF

require_confirm "Proceed?"

if kargs_has mitigations; then
    ok "mitigations kernel arg already set."
else
    log "Appending mitigations=off…"
    sudo rpm-ostree kargs --append-if-missing=mitigations=off
fi

ok "Mitigations step complete."
cat <<EOF

Verify after reboot:
  cat /proc/cmdline | grep mitigations
EOF

reboot_notice
