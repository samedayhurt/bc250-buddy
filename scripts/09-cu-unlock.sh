#!/usr/bin/env bash
# GPU compute-unit (WGP) dispatch unlock.
#
# The BC-250's amdgpu driver enumerates 24 of the die's 40 CUs. The community
# 'bc250-cu-live-manager' script uses umr to rewrite the gfx1013 registers that
# control CU enumeration and WGP dispatch, routing all 20 WGPs (40 CUs).
#
# The manager script is vendored at third-party/bc250-cu-live-manager.sh. It has
# no author, license or upstream URL, so it is kept out of this repo's MIT scope
# and documented in third-party/NOTICE.md. Delete that directory and this module
# falls back to asking for a path.
#
# NOTE: deliberately excluded from './install.sh perf' and './install.sh all'.
# It writes low-level GPU registers and raises power draw on a board that is
# easy to underfeed. Opt in explicitly.
#
# Env overrides:
#   BC250_CU_MANAGER=/path/to/bc250-cu-live-manager.sh   # override the vendored copy
#   BC250_CU_PROFILE=all                                 # 'all' or 'stock'

set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$HERE/lib/common.sh"

require_not_root

: "${BC250_CU_PROFILE:=all}"

DEST=/usr/local/bin/bc250-cu-live-manager
CONF=/etc/bc250-cu-live-manager.conf
UNIT=bc250-cu-live-manager.service

header "9. GPU compute-unit (WGP) dispatch unlock"
cat <<'EOF'
The die has 40 CUs in 20 WGP pairs across 4 shader arrays. amdgpu enumerates 24.
This routes dispatch to all of them.

Read this before proceeding:

  • It writes low-level AMDGPU registers via umr. Wrong values can freeze the
    GPU or hard-reset the box.
  • It raises power draw. PPT was measured peaking at 91 W afterwards. On a
    board whose most common failure is an underfed 12 V rail, that is real
    headroom you are spending — see the PSU notes in the README.
  • The gain is NOT proven here. Even with all 20 WGPs routed at the SPI level,
    the driver still reports active_cu_number=24 and the dashboard says
    "Driver lock: 24/40 CUs active". The extra WGPs are marked SPI-only. No
    A/B benchmark accompanies this module — treat it as experimental.

Nothing in this repo depends on it, and the revert is clean.
EOF

require_confirm "Proceed?"

# ---------------------------------------------------------------------------
# 1. Locate the manager script (we don't ship it)
# ---------------------------------------------------------------------------
VENDORED="$HERE/../third-party/bc250-cu-live-manager.sh"
# Pinned checksum of the vendored copy — see third-party/NOTICE.md. Warn rather
# than refuse on a mismatch: you may have swapped in a newer community build on
# purpose, but you should know it isn't the version this repo was tested with.
VENDORED_SHA=9443d292f7c06378354119eb77a6661f90ec10749bf4c5d5d95291c44150101c

SRC="${BC250_CU_MANAGER:-}"
if [[ -z "$SRC" ]]; then
    for cand in "$VENDORED" ./bc250-cu-live-manager.sh "$HOME/bc250-cu-live-manager.sh" "$DEST"; do
        [[ -r "$cand" ]] && { SRC="$cand"; break; }
    done
fi

if [[ -z "$SRC" || ! -r "$SRC" ]]; then
    err "Could not find bc250-cu-live-manager.sh."
    cat <<'EOF'

It normally ships at third-party/bc250-cu-live-manager.sh. If you removed that
directory deliberately, point this module at your own copy:

    BC250_CU_MANAGER=~/Downloads/bc250-cu-live-manager.sh ./install.sh cu

Sanity-check whatever you supply first — it writes GPU registers as root:

    grep -n 'umr\|mmCC_GC\|mmSPI_PG\|mmRLC_PG' bc250-cu-live-manager.sh | head
EOF
    exit 1
fi

ok "Using manager script: $SRC"

if command -v sha256sum >/dev/null 2>&1; then
    got="$(sha256sum "$SRC" | awk '{print $1}')"
    if [[ "$got" == "$VENDORED_SHA" ]]; then
        ok "Checksum matches the version this repo was tested against."
    else
        warn "Checksum differs from the pinned version — this is not the build we tested."
        warn "  got:      $got"
        warn "  expected: $VENDORED_SHA"
        warn "Read third-party/NOTICE.md. Continue only if you know what changed."
        require_confirm "Continue with this script anyway?" || exit 1
    fi
fi

if [[ -r "$HERE/../third-party/NOTICE.md" ]]; then
    log "Provenance: this script has no author, license, or upstream URL."
    log "See third-party/NOTICE.md for what was audited before vendoring it."
fi

# ---------------------------------------------------------------------------
# 2. umr — the register-access tool it drives
# ---------------------------------------------------------------------------
if command -v umr >/dev/null 2>&1; then
    ok "umr present: $(command -v umr)"
else
    warn "umr not installed — the manager cannot read or write registers without it."
    if confirm "Layer the 'umr' package now (requires a reboot)?"; then
        sudo rpm-ostree install umr
        reboot_notice
        exit 0
    else
        warn "Skipping. The manager also has its own 'install-umr' subcommand."
        exit 1
    fi
fi

# ---------------------------------------------------------------------------
# 3. Install it
# ---------------------------------------------------------------------------
# /usr/local is a symlink to /var/usrlocal on Fedora Atomic, so this survives
# rpm-ostree updates — unlike anything dropped directly in /usr.
if [[ "$(readlink -f "$SRC")" != "$(readlink -f "$DEST" 2>/dev/null)" ]]; then
    log "Installing to $DEST…"
    sudo install -m 0755 -o root -g root "$SRC" "$DEST"
    ok "Installed."
else
    ok "Already installed at $DEST."
fi

# ---------------------------------------------------------------------------
# 4. Apply the profile and persist it
# ---------------------------------------------------------------------------
case "$BC250_CU_PROFILE" in
    all)
        log "Routing all WGPs…"
        sudo "$DEST" --yes enable all
        ;;
    stock)
        log "Restoring stock dispatch…"
        sudo "$DEST" --yes stock-dispatch
        ;;
    *)
        err "Unknown BC250_CU_PROFILE '$BC250_CU_PROFILE' (want 'all' or 'stock')."
        exit 2
        ;;
esac

log "Installing the boot service…"
sudo "$DEST" --yes install-service

# Saves the *current* register table as the boot profile, into $CONF as
# BC250_WGP_MASKS=... (0x1f per shader array == all 5 WGPs routed).
log "Saving the current table as the boot profile…"
sudo "$DEST" --yes write-service-table

sudo systemctl enable "$UNIT" >/dev/null 2>&1 || true

# The unit is Type=oneshot + RemainAfterExit, ordered after udev settles, and
# waits for /dev/dri/renderD* to exist before touching anything — the GPU has to
# be up before registers can be written.
if service_enabled "$UNIT"; then
    ok "$UNIT enabled (re-applies on every boot)."
else
    warn "$UNIT is not enabled — the unlock will not survive a reboot."
fi

# ---------------------------------------------------------------------------
# 5. Report
# ---------------------------------------------------------------------------
printf '\n'
log "Current state:"
sudo "$DEST" status 2>&1 | sed 's/^/   /' || warn "status failed."

cat <<EOF

Read the dashboard honestly:

  'SPI total : 40/40 CUs'   all 20 WGP pairs are routed
  'D+'                      driver-known AND routed
  'S+'                      routed at the SPI level only — the driver does not
                            enumerate these, and 'active_cu_number' stays 24
  'Driver lock: 24/40'      amdgpu's own topology is unchanged

Making the driver enumerate all 40 needs the amdgpu module parameter
'bc250_cc_write_mode', which this kernel reports as "not exposed". Without it,
this is a dispatch-routing change, not a full unlock.

Watch power after enabling — this is the number that matters on a BC-250:

  sensors | grep -iE 'PPT|Tctl'

Config:  $CONF
Verify:  sudo $DEST status
Revert:  bash scripts/revert/revert-cu-unlock.sh

EOF
ok "CU unlock step complete."
