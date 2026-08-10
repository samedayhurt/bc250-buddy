# Streaming from a BC-250 — Sunshine, Moonlight, Tailscale

How to turn a BC-250 into a headless game-streaming host you can play from a TV
downstairs or a laptop in another state.

This is the written-up version of a long debugging session, so it leads with the
things that actually went wrong rather than with the happy path. If you only read
one section, read [The 65-second stutter](#the-65-second-stutter) — it explains a
symptom that almost everyone misattributes to Sunshine.

Scripted equivalent:

```bash
./install.sh stream      # wifi + sunshine + tailscale + watchdog
./install.sh verify      # check all of it afterwards
```

---

## Contents

1. [What you're building](#1-what-youre-building)
2. [Before you start](#2-before-you-start)
3. [Host: Sunshine](#3-host-sunshine)
4. [Host: Tailscale](#4-host-tailscale)
5. [Host: survive being unattended](#5-host-survive-being-unattended)
6. [Clients](#6-clients)
7. [Tuning by link type](#7-tuning-by-link-type)
8. [Lessons learned](#8-lessons-learned)
9. [Triage runbook](#9-triage-runbook)

---

## 1. What you're building

```
   ┌──────────────────────────┐          ┌────────────────────────┐
   │  BC-250 (Bazzite)        │          │  Client                │
   │                          │          │                        │
   │  Steam / gamescope       │          │  Moonlight             │
   │        │ KMS capture     │  H.264   │      ▲                 │
   │        ▼                 │  over    │      │                 │
   │  Sunshine ── x264 (CPU) ─┼──────────┼──────┘                 │
   │        │                 │  UDP     │                        │
   │  tailscale0 / wlan0 ─────┼──────────┼── tailscale0 / LAN     │
   └──────────────────────────┘          └────────────────────────┘
```

Two facts about this hardware shape everything below:

**The GPU has no video encoder.** The BC-250 is Xbox Series S silicon (Cyan
Skillfish) with no VCN block — there are no VA-API encode entrypoints at all.
Every frame is encoded by x264 on the CPU. That is fine at 1080p60 on 6 Zen 2
cores, but it means encoder settings matter and 4K is not realistic.

**Bazzite's Steam session is not a Wayland session.** `XDG_SESSION_TYPE` is
`tty`; gamescope owns the DRM device directly. So Sunshine captures via KMS, not
via a desktop portal, and it needs `CAP_SYS_ADMIN` to do it.

---

## 2. Before you start

Do the performance work first — `./install.sh perf`, or the
[main README](README.md). Streaming on top of a box that OOMs during shader
compilation just gives you two problems to debug at once.

Then check three things:

**Is a display connected?**

```bash
for s in /sys/class/drm/card*-*/status; do echo "$s: $(cat "$s")"; done
```

KMS capture grabs a real CRTC. No monitor and no dummy plug means no active mode,
no framebuffer, and nothing to stream. Options:

- An HDMI/DP **EDID emulator** ("dummy plug"), about $8. Most reliable — the
  desktop sees a real monitor with real modes and the resolution list works.
- Force a mode with a kernel arg, no hardware needed:
  ```bash
  sudo rpm-ostree kargs --append-if-missing=video=DP-1:1920x1080@60e
  ```
  Substitute your connector name. The `e` suffix means *force enable*.

**Is the box on Ethernet?** Use it if you possibly can. Everything in
[Lessons learned](#8-lessons-learned) about Wi-Fi is a workaround for not having
a cable.

**Does the box autologin?** Sunshine's unit is `WantedBy=graphical-session.target`,
so it only runs when a session exists. `bazzite-deck` autologins into the Steam
session by default, which is what makes unattended operation work:

```bash
grep -ri autologin /etc/sddm.conf /etc/sddm.conf.d/
```

---

## 3. Host: Sunshine

`./install.sh sunshine`, or by hand:

### 3.1 It's already installed

Bazzite ships Sunshine in the base image. Don't layer it, and **don't install the
Flatpak alongside it** — `sunshine.service` and
`app-dev.lizardbyte.app.Sunshine.service` declare `Conflicts=` on each other and
will fight over the capture device.

```bash
ujust setup-sunshine enable     # == systemctl enable --now --user sunshine.service
```

### 3.2 Force software encoding

This is the single most important host setting. Write `~/.config/sunshine/sunshine.conf`:

```ini
encoder = software
sw_preset = superfast
sw_tune = zerolatency
min_threads = 4
```

| Setting | Why |
|---|---|
| `encoder = software` | There is no hardware encoder. Left on auto, Sunshine probes VA-API, fails, and you get a black stream or a client that connects and immediately drops. |
| `sw_preset = superfast` | `veryfast` looks better and drops frames at 1080p60. `ultrafast` is only worth it if the CPU is also pinned by the game. |
| `sw_tune = zerolatency` | Removes lookahead and B-frames. You are optimizing for latency, not for file size. |
| `min_threads = 4` | Encoder threads. Leaves headroom for the game on a 6c/12t part. |

Confirm it took:

```bash
grep -aE 'Trying encoder|Found H.264|Screencasting' ~/.config/sunshine/sunshine.log | tail -5
```

You want `Trying encoder [software]`, `Screencasting with KMS`, and
`Found H.264 encoder: libx264 [software]`.

You will also see this, and it is **harmless**:

```
Error: [wayland] Environment variable WAYLAND_DISPLAY has not been defined
```

Sunshine probes for a Wayland compositor, doesn't find one because the session is
a tty, and falls back to KMS — which is the correct path here. It logs at `Error`
level anyway. Ignore it.

### 3.3 The capability that makes capture work

```bash
getcap "$(readlink -f "$(command -v sunshine)")"
# want: cap_sys_admin=p
```

Bazzite sets this on the shipped binary. Without it Sunshine starts cleanly,
accepts a connection, and streams a **black frame** — which reads as a Sunshine
bug rather than a permissions problem.

```bash
sudo setcap cap_sys_admin+p "$(readlink -f "$(command -v sunshine)")"
```

An OS update that replaces the binary drops this. Re-check after every rebase.

### 3.4 Stop gamescope from defeating the capture

This one is worth reading before you hit it.

**Symptom:** the client connects, the stream shows a **frozen or black frame**,
and Sunshine is clearly still working — CPU pegged, session connected, no errors
about the encoder. The log instead fills with, tens of times a second:

```
Error: GL: .../graphics.cpp:558: [00000501]
```

`0x0501` is `GL_INVALID_VALUE` — the per-frame dmabuf/GL import failing.

**Cause:** when a game's buffer resolution exactly matches the current display
mode, gamescope hands that buffer straight to the display plane (**direct
scanout**) and Sunshine cannot import it. Composite the same frame and capture
works fine.

The correlation is sharp. A 1080p display mode with a 720p game composites and
captures. The moment the *mode itself* changes to 720p, capture dies within a few
seconds of this log line:

```
gamescope … wlserver: Updating mode for xwayland server #1: 1280x720@60
```

**Fix, host side** — force compositing. `~/.config/environment.d/50-sunshine-capture.conf`:

```
GAMESCOPE_COMPOSITE_FORCE=1
```

This variable is **not in `gamescope --help`**; it's discoverable with
`strings /usr/bin/gamescope | grep GAMESCOPE_.*COMPOSITE`. Apply it with:

```bash
systemctl --user restart gamescope-session-plus@steam.service   # ~12 s
systemctl --user restart sunshine
```

Verifying it landed is fiddly — plain `/proc/<pid>/environ` is EPERM even as the
owning user here, so you need sudo:

```bash
sudo tr '\0' '\n' < /proc/"$(pgrep -f '/usr/bin/gamescope ')"/environ | grep COMPOSITE
```

Note `pgrep -x gamescope` gives a **false negative** — the comm is
`gamescope-wl`. Match `pgrep -f "bin/gamescope "`.

**Fix, client side** — set `gameopts=false` in `Moonlight.conf` ("optimize game
settings"). With it on, Moonlight asks the host to match the *client's*
resolution, which is itself one of the things that triggers the fatal mode
switch. Turning it off stops Moonlight causing the problem, but a game that asks
for 720p on its own still switches the mode — which is why the host-side
composite force is the actual fix and this is only a contributing factor.

**And a standing rule:** after *any* gamescope session restart, restart Sunshine.
It caches DRM/KMS handles and the old ones go stale.

### 3.5 Firewall

Sunshine needs:

| Port | Protocol | Purpose |
|---|---|---|
| 47984–47990 | TCP | HTTPS, web UI (47990), pairing |
| 48010 | TCP | RTSP |
| 47998–48000 | UDP | video, audio, control |
| 48002 | UDP | mic / extra control |

Bazzite defaults to firewalld's `FedoraWorkstation` zone, which already opens
`1025-65535` on both protocols — so on a stock install there is **nothing to do**.
Check before you go adding rules:

```bash
sudo firewall-cmd --list-ports
```

If you've hardened the zone, open them explicitly:

```bash
sudo firewall-cmd --permanent --add-port=47984-47990/tcp
sudo firewall-cmd --permanent --add-port=48010/tcp
sudo firewall-cmd --permanent --add-port=47998-48000/udp
sudo firewall-cmd --permanent --add-port=48002/udp
sudo firewall-cmd --reload
```

### 3.6 Create the admin user and pair

First visit to the web UI sets the credentials:

- On the box: <https://localhost:47990>
- From the LAN: `https://<host-lan-ip>:47990`
- Over Tailscale: `https://<host-tailnet-ip>:47990`

Self-signed cert, so accept the warning. Then in Moonlight, add the host, and
enter the PIN it shows in the web UI under **PIN**. Pairing is per-client and
persists across reboots in `~/.config/sunshine/sunshine_state.json`.

**Pair on the LAN first if you can.** Pairing over a relayed Tailscale path
frequently times out even though streaming would have worked.

---

## 4. Host: Tailscale

`./install.sh tailscale`, or by hand.

### 4.1 Also already installed

Bazzite ships the `tailscale` package. `ujust enable-tailscale` is literally just
`systemctl enable --now tailscaled.service`. Don't `rpm-ostree install tailscale`
— you'd be layering a package that already exists in the image, and paying for it
on every update.

```bash
sudo systemctl enable --now tailscaled
sudo tailscale up --hostname=bc250 --accept-routes=false
tailscale ip -4
```

**Why `--accept-routes=false`:** if any other node on your tailnet advertises a
subnet route covering your own LAN, accepting it can push the BC-250's local
traffic out through the tunnel. A stream that should be 1 ms across the room then
goes out to a relay and back. Check `ip route` if local latency ever regresses
after a Tailscale change.

### 4.2 Trust the tunnel interface in firewalld

`tailscale0` is not in any firewalld zone by default. Depending on the zone's
target, Sunshine can be reachable on `wlan0` and refuse connections on the
tailnet — which looks like a Tailscale problem and isn't.

```bash
sudo firewall-cmd --permanent --zone=trusted --add-interface=tailscale0
sudo firewall-cmd --reload
```

### 4.3 Direct vs relayed — the thing that decides playability

Tailscale prefers a direct UDP path between peers and falls back to a **DERP
relay** when NAT traversal fails. Both connect. Only one is streamable.

| Path | Latency | Verdict |
|---|---|---|
| direct | ~1–30 ms | plays fine |
| DERP relay | +30–150 ms, throughput capped | connects, then stutters constantly |

Check it **from the client**, not the host:

```bash
tailscale ping bc250
# "pong from bc250 ... via DERP(sea)"        → relayed. Fix this.
# "pong from bc250 ... via 203.0.113.9:41641" → direct. Good.
```

`tailscale status` shows the same thing in the trailing column
(`active; direct 203.0.113.9:41641, tx … rx …`).

If you're relayed:

1. `tailscale netcheck` on both ends — look at the NAT mapping it reports.
2. Enable UPnP / NAT-PMP / PCP on both routers. This fixes most cases.
3. Or forward UDP **41641** to the BC-250 on your router.
4. On CGNAT mobile networks you may simply be stuck with the relay. Drop the
   bitrate to ~10 Mbit and accept it.

### 4.4 The MTU trap: "poor connection" at a trivial bitrate

If Moonlight warns about a poor connection over Tailscale even at 5 Mbit, this is
almost certainly why, and no amount of lowering the bitrate will fix it.

**Tailscale's MTU is 1280.** Moonlight picks its packet size from whether it
thinks the stream is *local* or *remote* — and it decides that from the address
you gave it. Point it at the host's **LAN** IP (reachable because some other node
subnet-routes your LAN) and it classifies the stream as local and sends
**1392-byte** packets. Every single video packet then fragments inside the
1280-byte tunnel, and losing one fragment discards the whole packet.

Confirm the path MTU rather than guessing:

```bash
ping -M do -s 1252 <host>   # passes
ping -M do -s 1300 <host>   # fails
```

Two fixes, and you want both:

1. **Target the `100.x` tailnet address**, not the LAN IP. Moonlight then
   auto-selects 1024-byte packets. Blank the `localaddress` field for that host
   too, so the LAN path can't win the race back.
2. **Set `packetsize=1024` in `Moonlight.conf`.** There is **no GUI for this
   setting** on any client — you have to edit the config file.

### 4.5 Prefer joining the tailnet over relying on a subnet route

If another node already subnet-routes your LAN, the BC-250 is reachable without
joining the tailnet at all. It's tempting to leave it that way. Don't — the extra
hop is measurably where loss and jitter come from. Measured with near-MTU burst
pings (`ping -c 300 -i 0.01 -s 1200`):

| Path | Loss | Jitter (mdev) | Max | Throughput |
|---|---|---|---|---|
| Direct to the subnet router itself | 0% | 2.6 ms | 77 ms | 153 Mbit/s |
| To the host *through* its subnet route | **0.67%** | **12 ms** | **173 ms** | **31 Mbit/s** |
| To the host on its own tailnet address | 0% | — | — | **98 Mbit/s** |

Joining the tailnet took throughput 31 → 98 Mbit/s and near-MTU loss 0.67% → 0%.
The MTU is still 1280 either way, so `packetsize=1024` remains correct.

To prove which path a live stream actually took, check the client's source
address host-side: a `100.x` source is the direct tailnet path; seeing the subnet
router's own LAN address means you're still going through it (it SNATs).

**One measurement gotcha:** the *first* `tailscale ping` after login takes ~3.5 s
and reports significant loss while hole-punching. That's transient. Measure again
before concluding anything.

### 4.6 Adding the host in Moonlight over a tailnet

Moonlight discovers hosts by mDNS, and **mDNS does not cross a tailnet**. The
box will never appear on its own. Add it manually by address.

Use the raw `100.x.y.z` address rather than the MagicDNS name. Several Moonlight
builds — the Android/Fire TV one especially — resolve the hostname before the
Tailscale VPN service is up and then cache the failure, so the host shows as
offline until you force-quit the app.

---

## 5. Host: survive being unattended

The BC-250 can hard-lock with no shutdown sequence, no soft-lockup message, and
no kernel panic — the journal simply stops mid-second. Until someone
power-cycles it, the box is gone. That's tolerable when you're in the same
building and useless when you're not.

`./install.sh watchdog` arms the SoC's SP5100 TCO timer through systemd:

```ini
# /etc/systemd/system.conf.d/10-watchdog.conf
[Manager]
RuntimeWatchdogSec=60
RebootWatchdogSec=10min
```

```bash
sudo systemctl daemon-reexec          # applies without a reboot
systemctl show -p RuntimeWatchdogUSec --value    # want 1min
sudo wdctl /dev/watchdog0             # want: SP5100 TCO timer
```

A hard lock now becomes a ~60 s automatic reboot, and with autologin the Steam
session and Sunshine come back on their own.

**The limit:** this only recovers a *kernel* wedge. If the failure is a VRM or
PSU trip the board is simply off, and nothing software-side can help. Given how
easy it is to underfeed a BC-250, budget for that possibility — see the PSU
warnings in the [README](README.md#hardware-prerequisites).

That limit is worth weighing against the optional
[CU unlock](README.md#9-gpu-compute-unit-wgp-unlock): it was measured pushing PPT
to **91 W**, and the one failure class the watchdog cannot save you from is the
one that extra power draw makes more likely. If you're chasing unattended
reliability rather than frames, leave it off.

### The heartbeat

The same module optionally installs `bc250-hb.service`, which writes an
**fsync'd** timestamp to `/var/log/bc250-diag/hb.stamp` every 2 s and a detail
sample (load, Wi-Fi link, station error counters, temps, encoder CPU, corrected
machine-check count) every 10 s.

Two reasons it earns its keep:

- From outside, *"the box died"* and *"the Wi-Fi died"* look **identical**.
  Comparing the last on-disk heartbeat against the last moment the box answered
  a ping separates them definitively.
- fsync is not optional here. A plain write loses up to 30 s of dirty page cache
  on a hard lock, and journald's own sync interval is 5 minutes. Without fsync
  the last moments before a crash are simply gone.

---

## 6. Clients

Install Moonlight, add the host **by IP**, enter the PIN, approve it in the
Sunshine web UI. That's the whole flow on every platform. The differences are in
the details below.

**Settings every client should have:**

| Setting | Value | Why |
|---|---|---|
| Resolution / FPS | 1080p **60** | 30 fps is most of the "doesn't feel snappy" complaint on its own. |
| Bitrate | see [§7](#7-tuning-by-link-type) | Start conservative and raise it. |
| V-Sync | off | Costs up to a full frame of latency. |
| HDR | off | Wasted encode headroom on a CPU encoder. |
| "Optimize game settings" (`gameopts`) | **off** | It asks the host to match your resolution, which can trigger the [gamescope capture failure](#34-stop-gamescope-from-defeating-the-capture). |
| `packetsize` | **1024** over Tailscale | Config file only, no GUI. See [§4.4](#44-the-mtu-trap-poor-connection-at-a-trivial-bitrate). |

Some of those live only in `Moonlight.conf` — there is no GUI for `packetsize`
on any platform. On Linux the file is under
`~/.config/Moonlight Game Streaming Project/`, and inside a Flatpak install under
`~/.var/app/com.moonlight_stream.Moonlight/config/`.

### 6.1 Android / Fire TV / Google TV

The most common target for a BC-250, and the fussiest.

- **Android/Google TV:** Moonlight is in the Play Store.
- **Fire TV:** Amazon's store doesn't carry it. Sideload the APK from
  <https://github.com/moonlight-stream/moonlight-android/releases> with
  `Downloader` or `adb install`. There is a dedicated `-tv` variant — use it, the
  phone build's UI is not remote-navigable.

Notes:

- **Install and sign into the Tailscale app first**, then open Moonlight. In the
  other order, Moonlight caches the failed lookup and shows the host offline
  until you force-quit it.
- On Fire TV in particular, the Tailscale VPN service gets killed aggressively
  in the background. If a stream that worked yesterday can't find the host,
  open Tailscale, confirm it's connected, then reopen Moonlight.
- Wire the streaming device with Ethernet if it has a port (Fire TV Cube,
  Shield, most Google TV boxes with an adapter). Wi-Fi on both ends doubles your
  exposure to exactly the problems in [§8](#8-lessons-learned).
- Bluetooth controllers pair to the *client*, not the BC-250 — Moonlight
  forwards the input. Xbox and DualSense pads both work without setup.
- Android has no accessible config file without root, so `packetsize` isn't
  editable here. Targeting the `100.x` address instead is what makes Moonlight
  pick 1024 on its own — which is the real reason [§4.6](#46-adding-the-host-in-moonlight-over-a-tailnet)
  insists on the raw tailnet IP.

### 6.2 Desktop — Linux, Windows, macOS

Moonlight Qt: <https://moonlight-stream.org>

```bash
# Linux
flatpak install flathub com.moonlight_stream.Moonlight
# or: sudo dnf install moonlight-qt
```

Windows and macOS get installers from the same page; on macOS `brew install --cask moonlight` also works.

Notes:

- Set the streaming resolution to a mode the host actually has. Ask for a
  resolution the BC-250's connector doesn't advertise and you get a stretched or
  letterboxed stream. With a dummy plug the advertised list is usually generous;
  with a forced `video=` karg it's exactly the one mode you specified.
- Frame pacing on, V-Sync off, is the lowest-latency combination.
- Full-screen exclusive on Windows if you see tearing.
- This is the easiest platform on which to edit `Moonlight.conf` directly, which
  you need for `packetsize`.

### 6.3 iOS / iPadOS / Apple TV

Moonlight is on the App Store for all three. Install the Tailscale app and
connect it before launching Moonlight, same as Android.

Notes:

- **Apple TV controllers:** tvOS routes a connected controller to the focused
  app, so pair the pad in tvOS Settings first. If input doesn't reach the game,
  background Moonlight and reopen it — that re-grabs the controller.
- On iOS the Tailscale VPN profile and any other always-on VPN are mutually
  exclusive. Only one VPN profile can be active at a time.
- Touch controls exist on iPhone/iPad and are unusable for anything real. Bring
  a controller.
- Apple TV over Wi-Fi is fine on 5 GHz at 1080p; wire it if you can.

---

## 7. Tuning by link type

Starting points, 1080p60, H.264 software encode:

| Path | Bitrate | Notes |
|---|---|---|
| Both ends wired, same LAN | 20–30 Mbit | The good case. Latency is a few ms. |
| Host wired, client 5 GHz Wi-Fi | 15–20 Mbit | Usually indistinguishable from wired. |
| Host on Wi-Fi | 10–15 Mbit | Only after the [§8](#8-lessons-learned) fixes. |
| Remote, direct Tailscale path | 10–15 Mbit | Add a little buffer for jitter. |
| Remote, DERP relay | ~10 Mbit | Playable for slow games, not for shooters. |

If you have to choose, **drop the bitrate before dropping the resolution** —
1080p at 10 Mbit reads as cleaner than 720p upscaled by the TV.

Frame drops with the CPU pinned at 100% mean the encoder is out of headroom:
lower the bitrate, or move `sw_preset` to `ultrafast`, before you blame the
network.

---

## 8. Lessons learned

Everything in this section cost real debugging time.

### The 65-second stutter

**Symptom:** the stream hitches every minute or two. Signal strength is fine.
Sunshine looks healthy. It's easy to conclude the encoder can't keep up.

**Cause:** `iwd` issues a Wi-Fi **roam-scan roughly every 65 seconds**, forever,
even on a stationary box that can see exactly one access point. Each scan takes
the radio off-channel for a few hundred milliseconds. A live video stream cannot
hide that.

```bash
journalctl -b 0 -g 'roam-scan' | tail
# Aug 09 12:41:33 host iwd[1944]: event: roam-scan,
# Aug 09 12:42:37 host iwd[1944]: event: roam-scan,
# Aug 09 12:43:42 host iwd[1944]: event: roam-scan,
```

There was no reason to scan — signal was −51 dBm against iwd's ~−76 dBm 5 GHz
roam threshold. It scans because that's the default, not because it needs to.

**Fix** — `/etc/iwd/main.conf`:

```ini
[Scan]
DisableRoamingScan=true
DisablePeriodicScan=false
```

Verify with `journalctl -b 0 -g roam-scan | grep -c roam` → `0`.

On `wpa_supplicant` there is no clean equivalent. Switching NetworkManager to
the iwd backend is the practical fix:

```bash
printf '[device]\nwifi.backend=iwd\n' | sudo tee /etc/NetworkManager/conf.d/wifi-backend.conf
```

### The same scans were killing the machine

On a **USB** Wi-Fi dongle, the radio sometimes fails to come back from one of
those scans. From that moment on it logs, once per scan, forever:

```
iwd: Received error during CMD_TRIGGER_SCAN: Connection timed out (110)
kernel: rtw89_8852bu 6-1:1.0: Update probe request failed
```

It never recovers on its own, and it preceded **every** hard lockup observed —
by 8 to 41 minutes.

| Boot | First probe failure | Death | Gap | Failures |
|---|---|---|---|---|
| 1 | 15:24:58 | 15:33:15 | 8m 17s | 18 |
| 2 | 16:22:59 | 17:04:10 | 41m 11s | 42 |
| 3 | 09:25:28 | 09:47:53 | 22m 25s | 46 |
| 4 (healthy, 2h34m) | — | — | — | **0** |

Treat the first `Update probe request failed` as an early-warning signal, not as
noise. Disabling roam scanning removes the trigger.

### Power-save has three layers, and turning off one isn't enough

- `iw dev wlan0 set power_save off` — the **mac80211** layer.
- `options rtw89_core disable_ps_mode=1` in `/etc/modprobe.d/` — the **driver's
  own internal PS state machine**, which stays enabled otherwise and is a known
  source of rtw89 latency spikes. Verify:
  `cat /sys/module/rtw89_core/parameters/disable_ps_mode` → `Y`.
- USB autosuspend on the dongle. **Read this one carefully:**
  `/sys/bus/usb/devices/*/power/control` = `on` means runtime PM is *disabled*,
  which is what you want. `auto` means autosuspend is *enabled*.

Cost of getting it wrong: power-save on took idle ping from 63 ms avg / 1.8 ms
jitter to 124 ms avg / 70 ms jitter / **364 ms max**.

### `nmcli … powersave 2` does not stick under iwd

Power-save was disabled and persisted with:

```bash
nmcli connection modify <ssid> 802-11-wireless.powersave 2
```

It came back as `on` after the next reboot anyway. The nmcli setting is not
reliably honoured under the **iwd** backend. Enforce it at the nl80211 layer on
every link-up instead —
`/etc/NetworkManager/dispatcher.d/99-wifi-powersave-off`, mode 0755:

```sh
#!/bin/sh
IFACE="$1"; ACTION="$2"
case "$IFACE" in wl*) ;; *) exit 0 ;; esac
case "$ACTION" in
    up|dhcp4-change|dhcp6-change)
        iw dev "$IFACE" set power_save off 2>/dev/null ;;
esac
exit 0
```

Re-check `iw dev wlan0 get power_save` after **every** reboot. This has regressed
before.

### Sunshine is almost never the thing that broke

Reported as "Sunshine keeps crashing". Actual findings:

| Assumption | Reality |
|---|---|
| Sunshine is crashing | `coredumpctl` showed **zero** Sunshine coredumps, ever. The service never died. |
| The Wi-Fi signal is bad | −49 to −52 dBm, 5 GHz Wi-Fi 6, 720 Mbit/s link, **0** tx retries, **0** failures, **0** beacon loss. |
| Streaming load kills it | Two of three crashes had **no client connected at all**. The box died idle. |

The whole machine was hard-locking. Check that first, and check it with the one
discriminator that can't lie:

```bash
journalctl -b -1 | tail -20
```

A crash ends with **no shutdown sequence**. A clean reboot logs
`System is rebooting` → `Reached target shutdown.target` → orderly unmounts.

### Corrected machine-check errors on one core

If you've undervolted (`bc250_smu_oc` with a negative `scale`), check for this:

```bash
journalctl -b 0 -k -g 'Hardware Error' | grep -o 'CPU:[0-9]*' | sort | uniq -c
```

Errors clustering on **one physical core** (both SMT threads, never any other) is
the classic weakest-silicon signature under an all-core undervolt. Bank `MC3` is
the Decode Unit; `INSN`/`IRD` means instruction-fetch reads.

Don't disable the overclock as a first move — **soften** it. Change `scale` from
`-30` to `-15` in `/etc/bc250-smu-oc.conf`, keep the clock, and re-check the
count.

**Timing gotcha:** these appear in the log every ~5m28s, which looks
suspiciously periodic and load-independent. It isn't — that's the kernel MCE
poller (`/sys/devices/system/machinecheck/machinecheck0/check_interval` = 300).
The underlying errors are continuous; the poll harvests them in batches.

### Operational gotchas around Sunshine itself

- **Sunshine reads `sunshine.conf` at process start.** Config edits need
  `systemctl --user restart sunshine`, which kills any live session. Check whether
  someone is actually streaming first: `top -p "$(pgrep -x sunshine)"` showing
  ~80% CPU means it's encoding, 0% means idle.
- **`ps -o pcpu` is a lifetime average, not an instantaneous reading.** Use
  `top -b -n2 -d1` before concluding a process is busy or idle.
- **Pick the right app entry.** Bazzite pre-provisions three:
  - `Desktop` — mirrors whatever is already on screen. This is the one for
    watching or taking over an existing session.
  - `Steam Big Picture` — launches a *new* Big Picture session. Not what you want
    if you only meant to spectate.
  - `Low Res Desktop` — its prep command is `xrandr --output HDMI-1`, which is the
    wrong connector on a BC-250, and gamescope ignores xrandr anyway. It does
    nothing useful here.
- **Pairing can be scripted**, which is much easier than PIN entry on a TV remote:
  ```bash
  moonlight pair <host> --pin 1234
  curl -k -u <user>:<pass> -X POST https://<host>:47990/api/pin \
       -d '{"pin":"1234","name":"<client-name>"}'
  ```

### Two more that wasted time

- **Don't health-check with a gateway ping.** A guard script used
  `ping <gateway>` to decide whether the network had recovered. The gateway
  didn't answer ICMP reliably over that path, so the script concluded the network
  was dead and **rebooted the box unnecessarily** while SSH was working fine.
  Check `ip route` and link state, or ping something known-responsive.
- **`sensors` reporting 0 RPM is not a dead fan.** The BC-250 wires its single
  fan to the **Pump Fan** header. `CPU Fan` and `System Fan #1–4` all read 0 by
  design.

---

## 9. Triage runbook

In order. Stop when something is wrong.

**1. Did the box crash, or did something else break?**

```bash
journalctl -b -1 | tail -20
```

No shutdown sequence → hard lock or power loss. Go to step 3.

**2. Is Sunshine even involved?** (it usually isn't)

```bash
systemctl --user status sunshine
coredumpctl list | grep -i sunshine
```

**3. Is the Wi-Fi dongle wedged?** (the early-warning signal)

```bash
journalctl -b 0 -g 'Update probe request failed' | grep -c rtw89   # want 0
journalctl -b 0 -g 'roam-scan' | grep -c roam                     # want 0
```

**4. Did power-save regress?** (it has before)

```bash
iw dev wlan0 get power_save                            # want off
cat /sys/module/rtw89_core/parameters/disable_ps_mode  # want Y
```

**5. Is the radio actually healthy?**

```bash
iw dev wlan0 station dump | grep -E 'signal|tx retries|tx failed|beacon loss'
```

Expect a strong signal and zeros. Bad numbers here mean a genuinely different
problem.

**6. Black or frozen picture, but the client connects?**

Three independent causes, cheapest check first:

```bash
# a) capability / encoder / anything to capture
getcap "$(readlink -f "$(command -v sunshine)")"     # want cap_sys_admin
grep -a 'Screencasting' ~/.config/sunshine/sunshine.log | tail -2
for s in /sys/class/drm/card*-*/status; do echo "$s: $(cat "$s")"; done

# b) gamescope direct scanout — the frozen-frame case
grep -ac 'GL: .*\[00000501\]' ~/.config/sunshine/sunshine.log   # nonzero = this
sudo tr '\0' '\n' < /proc/"$(pgrep -f '/usr/bin/gamescope ')"/environ | grep COMPOSITE
```

A nonzero `0x0501` count means [§3.4](#34-stop-gamescope-from-defeating-the-capture).
Killing the game does *not* fix this — capture and the game fail independently.

**7. "Poor connection" warning at a low bitrate?**

Packet fragmentation inside the tunnel, not bandwidth. See
[§4.4](#44-the-mtu-trap-poor-connection-at-a-trivial-bitrate).

```bash
ping -M do -s 1300 <host>     # fails over Tailscale — that's the point
grep -E 'packetsize|manualaddress' ~/.config/Moonlight\ Game\ Streaming*/Moonlight.conf
```

**8. Connects but stutters constantly from outside the house?**

```bash
tailscale ping <host>      # run this on the CLIENT
```

`via DERP(...)` means you're relayed. See [§4.3](#43-direct-vs-relayed--the-thing-that-decides-playability).

**9. Reconstruct a crash after the fact:**

```bash
cat /var/log/bc250-diag/hb.stamp          # last moment the box was executing
tail -40 /var/log/bc250-diag/detail.log   # conditions leading up to it
```

Compare the heartbeat against when the box stopped answering pings: same moment
means the machine died, heartbeat continuing past it means only the network did.

---

## Gotchas for anyone administering this over SSH

- **Explicit password auth**, or a loaded agent offers too many keys and the box
  replies `Too many authentication failures`:
  ```bash
  ssh -o PubkeyAuthentication=no -o PreferredAuthentications=password \
      -o IdentitiesOnly=yes user@host
  ```
- **Backgrounding inside an SSH command string** (`… & disown`) makes ssh exit
  255. Use `systemd-run --unit=<name>` for anything long-running.
- `systemctl --user` needs a session. Over SSH, either run it from the graphical
  session or export `XDG_RUNTIME_DIR=/run/user/$(id -u)` first.

---

## Credit

The base BC-250 work this builds on comes from the
[OldLamer YouTube series](https://www.youtube.com/@OldLamer) and the
[bc250-collective](https://github.com/bc250-collective) org. Sunshine and
Moonlight are [LizardByte](https://github.com/LizardByte/Sunshine) and
[moonlight-stream](https://moonlight-stream.org).

PRs welcome, especially results from other Wi-Fi chipsets and other Moonlight
client platforms.
