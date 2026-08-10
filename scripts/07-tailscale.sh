#!/usr/bin/env bash
# Tailscale setup for streaming to the BC-250 from outside the house.
#
# Env overrides:
#   BC250_TS_HOSTNAME=bc250      # name the box takes on the tailnet
#   BC250_TS_SSH=0               # 1 = also enable Tailscale SSH on the host
#   BC250_TS_ACCEPT_ROUTES=0     # 1 = accept subnet routes advertised by peers

set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$HERE/lib/common.sh"

require_not_root

: "${BC250_TS_HOSTNAME:=bc250}"
: "${BC250_TS_SSH:=0}"
: "${BC250_TS_ACCEPT_ROUTES:=0}"

header "7. Tailscale (stream from outside the LAN)"
cat <<EOF
Puts the BC-250 on your tailnet so Moonlight works from anywhere without
port-forwarding anything.

Actions:
  • enable tailscaled (already shipped in the Bazzite image — do not layer it)
  • tailscale up, with an interactive browser login
  • mark tailscale0 trusted in firewalld so Sunshine is reachable over the tunnel
  • report whether peers get a DIRECT connection or a DERP relay
EOF

require_confirm "Proceed?"

# ---------------------------------------------------------------------------
# 1. Binary present?
# ---------------------------------------------------------------------------
if ! command -v tailscaled >/dev/null 2>&1; then
    warn "tailscaled not found."
    cat <<'EOF'

Bazzite ships Tailscale in the base image — 'ujust enable-tailscale' just turns
the service on. If it is genuinely absent you can layer it, at the cost of a
reboot and a package that now needs to resolve on every image update:

    sudo rpm-ostree install tailscale && sudo systemctl reboot
EOF
    require_confirm "Layer the tailscale package now?" || exit 1
    sudo rpm-ostree install tailscale
    reboot_notice
    exit 0
fi
ok "tailscaled present: $(tailscale version 2>/dev/null | head -1 || true)"

# ---------------------------------------------------------------------------
# 2. Service
# ---------------------------------------------------------------------------
if service_active tailscaled; then
    ok "tailscaled is already running."
else
    log "Enabling tailscaled…"
    sudo systemctl enable --now tailscaled.service
    ok "tailscaled started."
fi

# ---------------------------------------------------------------------------
# 3. Join the tailnet
# ---------------------------------------------------------------------------
backend_state="$(tailscale status --json 2>/dev/null | grep -o '"BackendState":[[:space:]]*"[^"]*"' | cut -d'"' -f4 || true)"

if [[ "$backend_state" == "Running" ]]; then
    ok "Already logged in to a tailnet as: $(tailscale status --json 2>/dev/null | grep -m1 -o '"DNSName":[[:space:]]*"[^"]*"' | cut -d'"' -f4 || true)"
else
    log "Bringing the interface up (a login URL will be printed)…"
    up_args=(--hostname="$BC250_TS_HOSTNAME")

    # Deliberately NOT accepting routes by default. If another node on your
    # tailnet advertises 192.168.0.0/16 as a subnet router, accepting it here
    # can send the BC-250's own LAN traffic through the tunnel — which turns a
    # 1 ms local stream into a round trip through a relay.
    if [[ "$BC250_TS_ACCEPT_ROUTES" == "1" ]]; then
        up_args+=(--accept-routes)
        warn "Accepting subnet routes — check 'ip route' afterwards if local latency regresses."
    else
        up_args+=(--accept-routes=false)
    fi

    [[ "$BC250_TS_SSH" == "1" ]] && up_args+=(--ssh)

    sudo tailscale up "${up_args[@]}"
    ok "Logged in."
fi

TS_IP="$(tailscale ip -4 2>/dev/null | head -1 || true)"
[[ -n "$TS_IP" ]] && ok "Tailnet IPv4: $TS_IP"

# ---------------------------------------------------------------------------
# 4. firewalld and the tunnel interface
# ---------------------------------------------------------------------------
# The tunnel arrives on tailscale0, which is not in any firewalld zone by
# default. Depending on the zone's target, Sunshine's ports can be open on
# wlan0/eth0 and still refuse tailnet connections.
if systemctl is-active --quiet firewalld 2>/dev/null; then
    if sudo firewall-cmd --zone=trusted --list-interfaces 2>/dev/null | grep -qw tailscale0; then
        ok "tailscale0 is already in the trusted zone."
    else
        log "Adding tailscale0 to the firewalld trusted zone…"
        if confirm "Trust all traffic arriving on tailscale0?"; then
            sudo firewall-cmd --permanent --zone=trusted --add-interface=tailscale0
            sudo firewall-cmd --reload
            ok "tailscale0 trusted."
        else
            warn "Skipped. If Moonlight can ping the tailnet IP but cannot pair, this is why."
        fi
    fi
fi

# ---------------------------------------------------------------------------
# 5. Direct vs relayed — the thing that decides whether this is playable
# ---------------------------------------------------------------------------
header "Connection quality"
cat <<'EOF'
Tailscale prefers a DIRECT UDP path between peers and falls back to a DERP
relay when NAT traversal fails. Both "work"; only one is streamable.

  direct  → typically 1-30 ms, full bandwidth
  relay   → your traffic goes out to a Tailscale DERP server and back, adding
            30-150 ms and capping throughput. Moonlight will connect and then
            stutter constantly, which reads as "Sunshine is broken".

Check it, per peer, from the client side:

    tailscale ping <bc250-hostname>
    # "pong ... via DERP(xxx)"  → relayed, needs fixing
    # "pong ... via 1.2.3.4:41641" → direct, good

If you are relayed:
  1. tailscale netcheck            — look at the reported NAT mapping
  2. Enable UPnP/NAT-PMP/PCP on both routers, or
  3. Forward UDP 41641 to the BC-250 on your router, or
  4. On CGNAT mobile networks, accept the relay and drop the bitrate to ~10 Mbit.
EOF

printf '\n'
log "netcheck (this box):"
tailscale netcheck 2>/dev/null | sed 's/^/   /' | head -25 || warn "netcheck unavailable."

cat <<EOF

$(printf '%s' "${C_BOLD}")Adding this host in Moonlight over Tailscale$(printf '%s' "${C_RESET}")

Moonlight discovers hosts with mDNS, and mDNS does not cross a tailnet.
You must add the host manually:

  Moonlight → "Add Host" (+) → enter ${TS_IP:-<tailnet-ip>}

Use the raw 100.x address rather than the MagicDNS name — several Moonlight
clients (notably the Android/Fire TV build) resolve names before the Tailscale
VPN service is up and cache the failure.

Pair once on the LAN first if you can; pairing over a relay often times out.

EOF
ok "Tailscale step complete."
