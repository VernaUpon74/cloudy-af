# cloudy-af
[![License: GPL v3](https://img.shields.io/badge/License-GPL%20v3-blue.svg)](http://www.gnu.org/licenses/gpl-3.0)

Desktop configuration utility for vape battery mods running the ArcticFox firmware — a community fork of hobbyquaker's decade-old Electron [arcticfox-config](https://github.com/hobbyquaker/arcticfox-config/), rebuilt as a Tauri 2.x app packaged as a Flatpak.

Over the original it adds: a built-in live Device Monitor (press-and-hold fire, autofire, device screenshots), system light/dark theme detection, window scaling, working Fahrenheit selection with correct temperature scaling, richer tooltips, device auto-reconnect, a "Lite" appearance mode with all five ArcticFox skins, STM32-line device support, a TFR curve calculator driven by measured coil resistances, and a Firmware Editor (inspect, patch, save and flash firmware images, capture the device screen, with emergency recovery).

![demo](demo.png)
![Screenshot](Screenshot.png)
![Screenshot_](Screenshot_.png)

# Download / Install

### Flatpak (recommended, best tested)

Pre-built bundles are on the [releases page](https://github.com/VernaUpon74/cloudy-af/releases/) and in `builds/` after building from source.

```bash
flatpak install --user builds/cloudy-af-<version>.flatpak
flatpak run org.cloudy.af
```

Or from the local Flatpak repository:

```bash
flatpak remote-add --user --no-gpg-verify cloudy-af-repo flatpak/repo
flatpak install --user cloudy-af-repo org.cloudy.af
```

### AppImage / .deb / .rpm (experimental, less testing)

Also produced by `scripts/build-appimage.sh` into `builds/` and attached to releases:

- `Cloudy_AF-<version>-x86_64.AppImage` — portable, FUSE3-only systems OK
- `Cloudy AF_<version>_amd64.deb` — Debian/Ubuntu
- `Cloudy AF-<version>-1.x86_64.rpm` — Fedora/openSUSE

These get less testing than the Flatpak and may misbehave (known: WebKit GPU crashes on some NVIDIA systems — see Debug below).

```bash
chmod +x builds/Cloudy_AF-<version>-x86_64.AppImage
./builds/Cloudy_AF-<version>-x86_64.AppImage

# or
sudo apt install ./builds/Cloudy\ AF_<version>_amd64.deb
sudo dnf install ./builds/Cloudy\ AF-<version>-1.x86_64.rpm
```

### macOS (experimental, less testing)

```bash
brew install node rust
npm ci                        # installs sidecar deps too (postinstall)
scripts/prepare-macos-sidecar.sh   # fetches the darwin Node runtime, rebuilds node-hid with the mutex patch
npm run tauri:build -- --bundles app
scripts/package-macos-dmg.sh      # injects Node, ad-hoc signs, wraps the .dmg
```

The `.dmg` lands in `src-tauri/target/release/bundle/dmg/` (`cloudy-af_<version>_<arch>.dmg`). On first launch: right-click → **Open** to pass Gatekeeper, then grant **Input Monitoring** in System Settings → Privacy & Security.

### USB permissions (all Linux builds)

Your user needs host permission to open the device — this applies to the Flatpak, AppImage and deb/rpm builds alike. The Flatpak sandbox already requests `--device=all` and runs the app as your user, but Flatpak does *not* install udev rules on the host, so that part is always manual. No repository checkout is required — paste this, then replug the device if it was already connected:

```bash
sudo tee /etc/udev/rules.d/50-cloudy-af.rules > /dev/null <<'EOF'
# Cloudy AF — ALL known ArcticFox devices (two shared HID interface pairs:
# Nuvoton line 0416:5020, STM32 line 0483:5750)
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="0416", ATTRS{idProduct}=="5020", TAG+="uaccess", MODE="0660"
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="0483", ATTRS{idProduct}=="5750", TAG+="uaccess", MODE="0660"
SUBSYSTEM=="usb", ATTR{idVendor}=="0416", ATTR{idProduct}=="5020", TAG+="uaccess", MODE="0660"
SUBSYSTEM=="usb", ATTR{idVendor}=="0483", ATTR{idProduct}=="5750", TAG+="uaccess", MODE="0660"
EOF
sudo udevadm control --reload-rules
sudo udevadm trigger
```

`TAG+="uaccess"` grants the active seat user access via systemd-logind ACLs — it works on distros without a `plugdev` group (Fedora, Arch, openSUSE) and inside Flatpak. Building from source? The identical rule ships as [`flatpak/50-cloudy-af.rules`](flatpak/50-cloudy-af.rules) — `sudo cp` it to `/etc/udev/rules.d/` and reload as above instead of pasting.

# Building from source

Full instructions, including the mandatory `tauri/custom-protocol` feature flag and the gotchas, are in [BUILDING.md](BUILDING.md). Short version:

```bash
npm install
npm run tauri:dev        # development

npm run build            # rebuild dist/
# then cargo build --release --features tauri/custom-protocol in src-tauri/
# then flatpak-builder per BUILDING.md
```

# Usage

Keyboard shortcuts (mouse-free navigation, shared across windows): see [docs/keyboard-shortcuts.md](docs/keyboard-shortcuts.md).

Start the app and connect your ArcticFox device — it is detected automatically and its configuration downloaded. Edit profiles, power curves, TFR tables, and settings in the tabs, then **Upload** to write back.

The TFR Curve Editor has a resistance calculator: type the seven measured coil resistances (68–1112 °F) into the middle column and the temperature factors are computed automatically (optionally extrapolating 800 °F from the top two points), with one click to apply them to the chart. Hover the Controls sub-tabs (Settings, Multi Clicks, Shortcuts VW, Shortcuts TC) for tooltips. Puff counts and times are shown in seconds (or HH:MM:SS) and written back as the firmware's raw tenths of a second.

All ArcticFox-compatible devices are supported (Joyetech eVic/Cuboid/eGrip/Primo/Espion, Eleaf iStick/Aster/iKonn/Invoke/Lexicon, Wismec Presa/Reuleaux/Predator/Sinuous/Luxotic, Vaporflask, Beyondvape, Vaponaute, Vapor Shark, Twisp, and friends). They all share one of two USB HID interface pairs — Nuvoton line `0416:5020`, STM32 line `0483:5750` (iStick Pico X, Rim, Rim C, Sinuous V80/V200 STM32 revisions, Wismec R80) — and are told apart by the Product ID string in the device dataflash, so the udev rules above cover every known mod. A device not on either pair is not ArcticFox-compatible.

# Firmware encryption (VandalProof)

ArcticFox update packages (`af_*.bin`, 2018+) are AES-128-CBC encrypted ("VandalProof"): the first 16 bytes are the IV, PKCS7 padding, key = the ASCII bytes of `FA89412D87B0EFD9`. Recovered from NFirmwareEditor's obfuscated loader; full write-up in [docs/vandalproof-encryption.md](docs/vandalproof-encryption.md). The app decrypts in-app; packages can also be flashed as-is (the on-device LDROM updater decrypts them).

# Debug

If no device is detected, see USB permissions above.

### Native binary fails with `libwebkit2gtk-4.1.so.0: cannot open shared object file`

```bash
sudo dnf install webkit2gtk4.1      # Fedora / RPM
sudo apt install libwebkit2gtk-4.1-0 # Debian / Ubuntu
```

### WebKit crashes on NVIDIA (`WebKitWebProcess` abort in `libnvidia-gpucomp`)

Try software rendering first (keeps the WebKit sandbox):

```bash
./builds/cloudy-af --software-rendering
flatpak run --env=WEBKIT_FORCE_SOFTWARE_RENDERING=1 org.cloudy.af
WEBKIT_FORCE_SOFTWARE_RENDERING=1 ./builds/Cloudy_AF-<version>-x86_64.AppImage
```

Last resort — disable the WebKit sandbox entirely:

```bash
./builds/cloudy-af --disable-webkit-sandbox
flatpak run --env=WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS=1 org.cloudy.af
```

# Project structure

- `src/` – Frontend (HTML/CSS/JS, Vite, jQuery, Photon-style CSS)
- `src-tauri/` – Tauri Rust host
- `sidecar/` – Node.js HID bridge (node-hid + arcticfox npm module)
- `flatpak/` – manifest, desktop entry, appdata, udev rules
- `public/` – static assets (i18n for 17 locales, default config)

# Fork differences

Key deviations from the original are marked with `DEVIATION` comments in `index.html`, `src/renderer.js`, `src-tauri/src/lib.rs`, `sidecar/hid-bridge.js`, `sidecar/afcfile.js`, and `sidecar/patches/arcticfox+11.0.3.patch`. Highlights:

- Tauri 2.x shell replacing Electron; Flatpak packaging with bundled Node sidecar
- Adaptive light/dark UI, window scaling, Fahrenheit by default with correct unit scaling
- Live Device Monitor with pause and hover/click point values (NToolbox-style)
- Device auto-reconnect; autofire in multi-click/shortcut actions
- Lite appearance mode; all five ArcticFox skins; NToolbox-style active-mode Layout page
- Rich hover tooltips with real vape-function descriptions, in 17 locales
- TFR curve calculator: resistance column computes the 7-point temperature factor table with optional 800 °F extrapolation and one-click apply (forked from [SkrunksModEXT / Web TFR Calc](https://github.com/alopez5301/Skrunks-Web-Calc) by Aiden Lopez, CC BY-NC-SA 4.0)
- Firmware Editor: open/edit/save/flash ArcticFox images (all encryption schemes incl. VandalProof) with emergency recovery, "Repair Product ID", status-page device screenshot capture, image/resource-pack tools and a patch browser
- Full ArcticFox Product-ID catalog (all 69 Nuvoton-line IDs — Joyetech, Eleaf, Wismec, Vaporflask, and co-brands — plus the STM32 line: iStick Pico X, Rim, Rim C, Sinuous V80/V200 STM32 revisions, Wismec R80)
- Puff count/time fields edit seconds (or HH:MM:SS) while the stored value stays raw tenths of a second, matching firmware/NToolbox conventions

Planned: unique device timeout/charge animations (in progress — proven difficult).

# Contributing

Clone, `npm install`, `npm run tauri:dev`. Issues and PRs welcome.

# Related

- https://github.com/hobbyquaker/arcticfox-config – original Electron app
- https://github.com/hobbyquaker/arcticfox – HID communication module
- https://github.com/hobbyquaker/arcticfox-monitor – device monitoring tool
- https://github.com/TBXin/NFirmwareEditor – NFE Team editor this work is based on

# Credits

Based on the work of [NFE Team](https://nfeteam.org/) and [hobbyquaker](https://github.com/hobbyquaker/):

- https://github.com/maelstrom2001/ArcticFox
- https://github.com/TBXin/NFirmwareEditor
- https://github.com/hobbyquaker/

TFR resistance calculator inspired by and forked from [SkrunksModEXT / Web TFR Calc](https://github.com/alopez5301/Skrunks-Web-Calc) by Aiden Lopez, licensed CC BY-NC-SA 4.0.

This software uses [Highcharts](http://www.highcharts.com/), free __only for non-commercial use__.

Renewable energy sourced non-US models and local models assisted in the rewrite. Images made by hand with OSS tools save a few conversions.

# Donations

~~Accepting donations, not expecting; I've used WinRAR.~~
- Crypto wallets closed

# License

GPLv3 — Copyright (c) Sebastian Raff. Flatpak packaging and rework by OneButtFarting.

![TuxAndFox](Tux&Fox.png)
