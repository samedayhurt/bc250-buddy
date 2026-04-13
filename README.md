# bc250-buddy

Scripted setup for turning an **ASRock BC-250** (Xbox Series S APU board) into a working, overclocked Steam Machine on **Bazzite**. Built from the excellent [OldLamer YouTube series](https://www.youtube.com/@OldLamer) (Parts I–XV) and tested on bazzite-deck running kernel 6.17.x.

Everything here is idempotent, per-step confirmable, and comes with revert scripts.

---

## Quick start

```bash
git clone https://github.com/samedayhurt/bc250-buddy.git
cd bc250-buddy
./install.sh
```

Or pick a single module:

```bash
./install.sh gpu       # GPU governor
./install.sh mem       # zswap + swapfile
./install.sh cpu       # CPU overclock
./install.sh mit       # mitigations=off
./install.sh wifi      # WiFi tuning
./install.sh verify    # status report
./install.sh all       # everything, in order
```

Unattended (review the scripts first):

```bash
BC250_ASSUME_YES=1 ./install.sh all
```

---

## What this does

| # | Module | Effect |
|---|---|---|
| 1 | GPU governor (`cyan-skillfish-governor-smu`) | GPU now scales 350–2230 MHz instead of being stuck at ~1000 MHz |
| 2 | zswap + 32 GB Btrfs swapfile | Stops OOM crashes during shader compilation on the shared 16 GB GDDR6 |
| 3 | CPU overclock (`bc250_smu_oc`) | 3493 MHz → **3842 MHz** (+10%) at 1150 mV, thermally safe |
| 4 | `mitigations=off` kernel arg | +3–5% FPS in CPU-bound games |
| 5 | WiFi tuning | rtw89 power-save off, NetworkManager powersave off, `fq_codel` + anti-bufferbloat sysctls |

### Measured before/after (BC-250 #1, bazzite-deck)

| Metric | Before | After |
|---|---|---|
| CPU clock | 3,493 MHz | **3,842 MHz** |
| GPU clock range | 350–1000 MHz (stuck) | **350–2230 MHz** (dynamic) |
| Swap backing | zRAM only (~1.8 GB) | **zswap + 32 GB disk** |
| CPU mitigations | On | **Off** |
| WiFi latency (rtw89 USB) | 1,500–9,500 ms | **6–200 ms** |

---

## Hardware prerequisites

**Reference**: OldLamer Part VII — PSU and Cooling

- **PSU**: 300 W minimum 12 V supply. Best compact option is the **Mean Well LOP-300-12**. Budget option: a used server PSU with a 12 V breakout board.
- **Wiring**: 16 AWG minimum. **22 AWG will melt** — this is the single most common way to brick a BC-250.
- **Cooling**: add a 120 mm fan in blow-through config. Replace the thermal pads (pad sizes vary by revision). Target under 70 °C in AAA games at stock before you try to overclock.
- **Storage**: NVMe M.2 (there's only one slot and it holds the OS).
- **Networking**: **wired Ethernet strongly preferred.** If you must use WiFi, a USB 3.0 adapter with a **MediaTek MT7921AU** is the best-supported on Linux. Cheap Realtek rtw89 USB dongles will work but are flaky — module 5 helps them.

## BIOS

**Reference**: OldLamer Part V — BIOS Update

Stock BIOS (P3.00) hard-splits 12 GB GPU / 4 GB CPU. A custom BIOS from the community unlocks dynamic VRAM allocation up to 8 GB CPU-side — you want this.

1. Grab a custom BIOS from the [BC-250 Discord (EN)](https://discord.com/invite/8eZfFWhczz) or [Telegram (UA/RU)](https://t.me/BC250public).
2. Copy it to a FAT32 USB stick.
3. Boot to BIOS (press `DEL` during POST).
4. Flash via the built-in updater.
5. **After flashing, CMOS reset** — jumper for 5 s or pull the BIOS battery for 30 s. If you skip this you'll get the fixed VRAM split back.
6. Re-enter BIOS and configure.

## Installing Bazzite

**Reference**: OldLamer Part IV

- Official image: <https://bazzite.gg> — pick `bazzite-deck` for the Steam Deck-style game mode.
- If the official image refuses to boot on your revision, the Discord/Telegram keeps a known-working mirror.

```bash
# After first boot, update to current:
sudo rpm-ostree upgrade
sudo systemctl reboot
```

Then clone this repo and run `./install.sh`.

---

## Module details

### 1. GPU governor

Replaces the older `oberon-governor` with [`cyan-skillfish-governor-smu`](https://github.com/filippor/cyan-skillfish-governor/tree/smu), which matches how the Xbox Series S actually drives this silicon.

Layered package: `cyan-skillfish-governor-smu` (via COPR `filippor/bazzite`).

Tune the frequency/voltage curve in `/etc/cyan-skillfish-governor-smu/config.toml`. A safe starting curve:

```toml
safe_points = [
    [1000, 800], [1200, 850], [1400, 900], [1600, 950],
    [1800, 1000], [2000, 1050], [2200, 1100], [2400, 1150],
]
temp_throttle = 85
temp_recovery = 80
load_target_low = 65
load_target_high = 80
```

### 2. Memory — zswap + swapfile

**Reference**: OldLamer Part XIV

The 16 GB is shared with the GPU, so any heavy DXVK/VKD3D shader build eats the box. zswap with a 32 GB disk-backed swapfile absorbs it cleanly. Expect ~2 GB swap in use at idle — that's healthy on this hardware, not a leak.

Configurable env vars:

```bash
BC250_SWAP_SIZE=32G    # swapfile size
BC250_SWAPPINESS=120   # vm.swappiness
```

### 3. CPU overclock

**Reference**: OldLamer Part VIII

Applies via [`bc250_smu_oc`](https://github.com/bc250-collective/bc250_smu_oc). Defaults are the verified-stable point on an average chip:

| Variable | Default | Meaning |
|---|---|---|
| `BC250_OC_FREQ` | 3850 | MHz |
| `BC250_OC_VID`  | 1150 | mV (hard cap: **never exceed 1300**) |
| `BC250_OC_SCALE` | -35 | scale factor |
| `BC250_OC_TMAX` | 90 | °C emergency cap |

The script runs `bc250-detect` as a built-in stress test before applying. If it crashes: raise `BC250_OC_VID` by 25 mV or lower `BC250_OC_FREQ` by 100 MHz and re-run.

Config written to `/etc/bc250-smu-oc.conf`:

```ini
[overclock]
frequency = 3850
scale = -35
max_temperature = 90
```

### 4. Disable CPU mitigations

Adds `mitigations=off` to kernel args. Worth a few percent FPS in CPU-bound games. **Only do this on a dedicated gaming box** — don't ship a workstation this way.

### 5. WiFi optimization

Only useful if you can't run Ethernet. The three config files are:

- `/etc/modprobe.d/rtw89-fix.conf` — disables rtw89 driver power save
- `/etc/NetworkManager/conf.d/wifi-fix.conf` — disables NM WiFi power save
- `/etc/sysctl.d/90-wifi-tune.conf` — `fq_codel`, ECN, TCP Fast Open

> Note: USB WiFi adapters frequently work better on the **2.4 GHz band** than 5 GHz due to the short integrated antennas. YMMV.

---

## Verification

```bash
./install.sh verify
```

Reports which modules are live and prints GPU clock states, CPU average MHz, swap usage, kargs, and WiFi config.

## Reverting

Every module has a revert script. Use the interactive menu or:

```bash
bash scripts/revert/revert-gpu-governor.sh
bash scripts/revert/revert-memory-zswap.sh
bash scripts/revert/revert-cpu-overclock.sh
bash scripts/revert/revert-mitigations.sh
bash scripts/revert/revert-wifi.sh
```

If the system refuses to boot after an overclock, pick the previous `rpm-ostree` deployment from the GRUB menu.

---

## Frame generation (manual, after scripted setup)

**Reference**: OldLamer — "Breaking news - Multi Frame Generation via Decky Loader"

1. Switch to Desktop Mode.
2. Install Decky Loader: <https://decky.xyz>.
3. Back in Game Mode, open the Quick Access Menu → Decky → Plugin Store.
4. Install **DLSS Enabler** and enable per-game from the Decky sidebar.

## Game-specific device-ID spoofing

Some games don't recognize the BC-250 GPU. In Steam launch options:

```
DXVK_CONFIG="dxgi.customDeviceId=731F dxgi.customVendorId=1002" %command%
```

Known-affected: Crimson Desert (may already be fixed in Proton Experimental Bleeding Edge).

---

## Troubleshooting

- **Game crashing (OOM)** — confirm zswap is active: `cat /sys/module/zswap/parameters/enabled` (should be `Y`) and `swapon --show`.
- **GPU stuck at low clocks** — `systemctl restart cyan-skillfish-governor-smu`, then re-check `cat /sys/class/drm/card*/device/pp_dpm_sclk`.
- **Boot failure after overclock** — GRUB → previous deployment, then `sudo systemctl disable bc250-smu-oc`.
- **WiFi dropouts** — check `journalctl -u NetworkManager` for reconnect loops; try the 2.4 GHz band; ultimately, plug in Ethernet.

---

## Community & credit

- **OldLamer** — YouTube series that all of this is based on: <https://www.youtube.com/@OldLamer>
- **BC-250 Telegram (UA/RU)**: <https://t.me/BC250public>
- **BC-250 Discord (EN)**: <https://discord.com/invite/8eZfFWhczz>
- **bc250-collective** GitHub org: <https://github.com/bc250-collective>
- **filippor/cyan-skillfish-governor**: <https://github.com/filippor/cyan-skillfish-governor/tree/smu>

PRs welcome — especially chip-tier overclock tables and notes from revisions I haven't tested.

## License

MIT. See [LICENSE](LICENSE).

The scripts modify kernel args, layer packages, and overclock hardware. Use at your own risk. I've run every module on at least one BC-250 without incident, but your board, PSU, and cooling are not mine.
