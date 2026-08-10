#!/usr/bin/env bash
# Sunshine host setup for game streaming to Moonlight.
#
# The BC-250's GPU has NO video-encode block (no VCN / no VA-API encode
# entrypoints), so Sunshine must encode in software on the CPU. Getting that
# one setting right is the difference between "works" and "black screen".
#
# Env overrides:
#   BC250_SW_PRESET=superfast   # x264 preset: ultrafast|superfast|veryfast
#   BC250_SW_TUNE=zerolatency   # x264 tune
#   BC250_MIN_THREADS=4         # encoder threads (of 12 available)
#   BC250_FORCE_MODE=1          # also add a video= karg so KMS capture has a
#                               # framebuffer with no monitor plugged in

set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$HERE/lib/common.sh"

require_not_root

: "${BC250_SW_PRESET:=superfast}"
: "${BC250_SW_TUNE:=zerolatency}"
: "${BC250_MIN_THREADS:=4}"
: "${BC250_FORCE_MODE:=0}"

CONF_DIR="$HOME/.config/sunshine"
CONF="$CONF_DIR/sunshine.conf"

header "6. Sunshine (game streaming host)"
cat <<EOF
Configures Sunshine for software H.264 encoding — mandatory on the BC-250,
which has no hardware encoder — then enables the service.

Actions:
  • verify /usr/bin/sunshine and its cap_sys_admin capability (KMS capture)
  • check that a display connector is actually connected
  • write ~/.config/sunshine/sunshine.conf (existing file is backed up)
  • systemctl enable --now --user sunshine.service
  • check that the Sunshine ports are reachable through firewalld
EOF

require_confirm "Proceed?"

# ---------------------------------------------------------------------------
# 1. Is Sunshine present?
# ---------------------------------------------------------------------------
if ! command -v sunshine >/dev/null 2>&1; then
    err "sunshine not found in PATH."
    cat <<'EOF'

On Bazzite, Sunshine ships in the base image — you should not need to layer it.
If it is genuinely missing, either rebase to a current bazzite-deck image or
install upstream from https://github.com/LizardByte/Sunshine/releases.

Do NOT install the Sunshine flatpak alongside the system package: the two
units (sunshine.service and app-dev.lizardbyte.app.Sunshine.service) declare
Conflicts= on each other and will fight over the capture device.
EOF
    exit 1
fi

SUNSHINE_BIN="$(readlink -f "$(command -v sunshine)")"
ok "Found $SUNSHINE_BIN"

# ---------------------------------------------------------------------------
# 2. cap_sys_admin — required for KMS screen capture
# ---------------------------------------------------------------------------
# Bazzite's Steam session runs as XDG_SESSION_TYPE=tty (gamescope owns the
# DRM device directly), so Sunshine captures via KMS rather than a Wayland
# portal. KMS capture needs CAP_SYS_ADMIN on the binary. Without it Sunshine
# starts fine and streams a black frame — a genuinely confusing failure.
if ! command -v getcap >/dev/null 2>&1; then
    warn "getcap not available — cannot verify cap_sys_admin."
    warn "If the stream is a black screen, this is the first thing to check:"
    warn "  sudo setcap cap_sys_admin+p $SUNSHINE_BIN"
elif getcap "$SUNSHINE_BIN" 2>/dev/null | grep -q cap_sys_admin; then
    ok "cap_sys_admin is set (KMS capture will work)."
else
    warn "cap_sys_admin missing on $SUNSHINE_BIN — KMS capture would stream a black screen."
    if confirm "Set it now?"; then
        sudo setcap cap_sys_admin+p "$SUNSHINE_BIN"
        ok "Capability set."
        warn "An OS update that replaces the binary drops this again. Re-run this module after a rebase."
    fi
fi

# ---------------------------------------------------------------------------
# 3. Is there anything to capture?
# ---------------------------------------------------------------------------
# KMS capture grabs a real CRTC. With no monitor and no dummy plug there is no
# active mode, so there is no framebuffer and nothing to stream.
CONNECTED=()
for s in /sys/class/drm/card*-*/status; do
    [[ -r "$s" ]] || continue
    if [[ "$(cat "$s")" == "connected" ]]; then
        conn="${s%/status}"
        CONNECTED+=("$(basename "$conn" | sed 's/^card[0-9]*-//')")
    fi
done

if (( ${#CONNECTED[@]} > 0 )); then
    ok "Connected display output(s): ${CONNECTED[*]}"
else
    warn "No display output reports 'connected'."
    cat <<'EOF'

   KMS capture needs an active mode. Two ways to get one headless:

     a) An HDMI/DP EDID emulator ("dummy plug"), ~$8. Most reliable — the
        desktop sees a real monitor with real modes.
     b) Force a mode with a kernel arg (no hardware needed, but some
        compositors still dislike a disconnected output):

          sudo rpm-ostree kargs --append-if-missing=video=DP-1:1920x1080@60e

        Replace DP-1 with your connector name from /sys/class/drm/.
EOF
fi

if [[ "$BC250_FORCE_MODE" == "1" ]]; then
    target="${CONNECTED[0]:-DP-1}"
    karg="video=${target}:1920x1080@60e"
    if kargs_has "video"; then
        warn "A video= karg already exists; leaving it alone."
    elif confirm "Append kernel arg '$karg'?"; then
        sudo rpm-ostree kargs --append-if-missing="$karg"
        ok "Karg staged (applies on next boot)."
    fi
fi

# ---------------------------------------------------------------------------
# 4. Hardware encode sanity check
# ---------------------------------------------------------------------------
# Confirm the "no hardware encoder" claim on this board rather than asserting
# it, so the script stays honest on revisions we haven't seen.
if command -v vainfo >/dev/null 2>&1; then
    if vainfo 2>/dev/null | grep -q 'VAEntrypointEncSlice'; then
        warn "This GPU reports VA-API encode entrypoints — unusual for a BC-250."
        warn "Hardware encode would be much cheaper than x264. Consider 'encoder = vaapi' instead."
        confirm "Still force software encoding?" || { warn "Skipping config write."; exit 0; }
    else
        ok "No VA-API encode entrypoints — software encoding confirmed as the only option."
    fi
else
    log "vainfo not installed; assuming no hardware encoder (correct for every BC-250 seen so far)."
fi

# ---------------------------------------------------------------------------
# 5. Write the config
# ---------------------------------------------------------------------------
mkdir -p "$CONF_DIR"

if [[ -f "$CONF" ]]; then
    backup="$CONF.bak-$(date +%Y%m%d%H%M%S)"
    cp -a "$CONF" "$backup"
    ok "Backed up existing config to $(basename "$backup")"
fi

log "Writing $CONF…"
cat > "$CONF" <<EOF
encoder = software
sw_preset = $BC250_SW_PRESET
sw_tune = $BC250_SW_TUNE
min_threads = $BC250_MIN_THREADS
EOF

cat <<EOF

   encoder     = software        no VCN on this silicon; anything else fails
   sw_preset   = $BC250_SW_PRESET       'veryfast' looks better but drops frames at 1080p60
   sw_tune     = $BC250_SW_TUNE     removes lookahead/B-frames — latency, not filesize
   min_threads = $BC250_MIN_THREADS               leaves headroom for the game itself
EOF

# ---------------------------------------------------------------------------
# 6. Force gamescope to composite instead of direct-scanning-out
# ---------------------------------------------------------------------------
# When a game's buffer exactly matches the current display mode, gamescope hands
# the buffer straight to the display plane (direct scanout) and Sunshine cannot
# import it. The stream then shows a frozen or black frame while Sunshine happily
# keeps encoding — and the log fills with GL_INVALID_VALUE (0x0501) from the
# per-frame dmabuf import, tens of times a second.
#
# The trigger is a mode change: a 1080p desktop with a 720p game composites and
# captures fine; the moment the mode itself drops to 720p, capture dies.
ENV_DIR="$HOME/.config/environment.d"
ENV_FILE="$ENV_DIR/50-sunshine-capture.conf"

if [[ -f "$ENV_FILE" ]] && grep -q 'GAMESCOPE_COMPOSITE_FORCE=1' "$ENV_FILE" 2>/dev/null; then
    ok "GAMESCOPE_COMPOSITE_FORCE already set."
else
    log "Writing $ENV_FILE…"
    mkdir -p "$ENV_DIR"
    cat > "$ENV_FILE" <<'EOF'
# Force gamescope to composite rather than direct-scanout, so Sunshine's KMS
# capture can import the frame. Without this, a game whose resolution matches
# the display mode produces a frozen/black stream. Installed by bc250-buddy.
GAMESCOPE_COMPOSITE_FORCE=1
EOF
    # Also set it on the running manager so a session restart is enough.
    systemctl --user set-environment GAMESCOPE_COMPOSITE_FORCE=1 2>/dev/null || true
    ok "Composite force configured."
    warn "Takes effect after: systemctl --user restart gamescope-session-plus@steam.service"
    warn "(~12 s, returns to Big Picture). Then restart Sunshine — it caches DRM/KMS"
    warn "handles and the old ones go stale after any gamescope restart."
fi

# ---------------------------------------------------------------------------
# 7. Enable the service
# ---------------------------------------------------------------------------
log "Enabling sunshine.service (user unit)…"
systemctl --user enable --now sunshine.service || {
    err "Failed to enable sunshine.service."
    err "If you are on SSH, run this from a graphical session or export XDG_RUNTIME_DIR first."
    exit 1
}
ok "sunshine.service enabled and started."

# The unit is WantedBy=graphical-session.target, so it only runs when a session
# exists. bazzite-deck autologins into the Steam session, which is what makes
# this work unattended (and after a watchdog reboot).
if grep -rqi 'autologin' /etc/sddm.conf.d/ /etc/sddm.conf 2>/dev/null; then
    ok "SDDM autologin is configured — Sunshine will come back on its own after a reboot."
else
    warn "No SDDM autologin found. Sunshine is bound to graphical-session.target, so"
    warn "after an unattended reboot nothing will start until someone logs in."
    warn "Do NOT 'loginctl enable-linger' to work around this — a lingering session has"
    warn "no graphical-session.target, so Sunshine would start with nothing to capture."
fi

# ---------------------------------------------------------------------------
# 8. Firewall
# ---------------------------------------------------------------------------
# Sunshine: 47984-47990/tcp (HTTPS+web UI), 48010/tcp (RTSP),
#           47998-48000/udp + 48002/udp (video/audio/control), 47999 unused.
printf '\n'
if systemctl is-active --quiet firewalld 2>/dev/null; then
    zone="$(sudo firewall-cmd --get-default-zone 2>/dev/null || echo unknown)"
    log "firewalld is active (default zone: $zone)."
    if sudo firewall-cmd --list-ports 2>/dev/null | grep -q '1025-65535/tcp'; then
        ok "Zone already permits high ports (Fedora Workstation default) — nothing to do."
    else
        warn "High ports are not blanket-open in this zone; Sunshine needs explicit rules."
        if confirm "Open the Sunshine ports permanently?"; then
            sudo firewall-cmd --permanent --add-port=47984-47990/tcp
            sudo firewall-cmd --permanent --add-port=48010/tcp
            sudo firewall-cmd --permanent --add-port=47998-48000/udp
            sudo firewall-cmd --permanent --add-port=48002/udp
            sudo firewall-cmd --reload
            ok "Ports opened."
        fi
    fi
else
    log "firewalld not active — no host firewall to configure."
fi

# ---------------------------------------------------------------------------
# 9. Pairing instructions
# ---------------------------------------------------------------------------
# '|| true': pipefail plus 'head' closing the pipe early is enough to abort the
# script here, which would be a silly way to lose the instructions below.
lan_ip="$(ip -4 -o addr show scope global 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -1 || true)"

cat <<EOF

$(printf '%s' "${C_BOLD}")Next: create the admin user and pair a client$(printf '%s' "${C_RESET}")

  1. Open the web UI and set a username/password (first visit only):

       On the box:      https://localhost:47990
       From your LAN:   https://${lan_ip:-<host-ip>}:47990
       Over Tailscale:  https://<tailnet-ip>:47990

     The TLS cert is self-signed — accept the browser warning.

  2. In Moonlight on the client, add the host by IP address and enter the
     4-digit PIN it shows. Then approve the PIN in the Sunshine web UI under
     "PIN". Pairing is per-client and survives reboots.

Verify:
  systemctl --user status sunshine
  grep -iE 'encoder|Screencasting' ~/.config/sunshine/sunshine.log | tail -5
    # want: 'Trying encoder [software]' + 'Screencasting with KMS'

EOF
ok "Sunshine step complete."
