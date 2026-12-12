# MevoCore — Native macOS Studio & CLI for Logitech Mevo Core

A zero-dependency native Swift 6 toolkit for managing all USB-exposed features of the **Logitech Mevo Core** (`0x046d:0xd11a`) on macOS—including full **Firmware `1.4+` M4/3 lens, autofocus, click-to-focus ROI, exposure, optical power zoom, and hardware anti-flicker controls**:

- **`MevoCoreKit`** — Pure native Swift library using **IOKit** (non-exclusive USB Endpoint 0 UVC + Extension Unit transfers that work live alongside OBS, Zoom, FaceTime, and preview), **CoreAudio**, and **AVFoundation**.
- **`MevoCoreControl.app`** — Native SwiftUI macOS control studio with custom Mevo Core app icon, monochrome menu bar quick-control icon (with hide toggle & background mode with no Dock icon when the window is closed), live viewfinder, click-to-focus ROI box, Auto/Manual Focus, Optical Power Zoom, Aperture/Iris, Shutter Speed, Hardware Anti-Flicker (`50/60 Hz`), 2D Pan/Tilt pad, color/WB controls, live audio dBFS VU meter, snapshots, USB hot-plug reconnect, presets, and built-in GitHub Releases updater.
- **`mevoctl`** — Fast command-line utility sharing the exact same engine and preset store (`~/Library/Application Support/MevoCoreControl/presets.json`), with `--json` output for scripts, Shortcuts, and Stream Deck.

## Supported Hardware Features (Firmware 1.4.26+)

| Category | Controls |
| --- | --- |
| **M4/3 Lens & Focus (UVC CT #1 & XU #10)** | **Auto Focus** (`On/Off`), **Manual Focus** (`0–100`), **Click-to-Focus ROI** (`XU 11/12` → `CT 0x14` in `3840×2160`), **Optical Power Zoom** (`XU 2`, e.g. `14.0–42.0 mm` on PZ lenses) |
| **Exposure & Anti-Flicker (UVC CT #1, PU #5 & XU #10)** | **Hardware Anti-Flicker** (`Off / 50 Hz / 60 Hz / Auto`), **Exposure Mode** (`Auto Aperture Priority / Manual`), **Shutter Speed** (`1/10000s–1/30s`, including `1/50s` & `1/100s`), **Aperture / Iris** (dynamic lens f-stop range, e.g. `f/5.9–f/23.8`), **Gain / ISO** (`0–7`), **Exposure Comp** (`-3.0 to +3.0 EV`) |
| **Digital Framing (UVC CT #1)** | **Digital Zoom** (`1.00×–4.00×`), **Pan & Tilt** (centered `-50…+50` / `0–100%`) |
| **Image & Color (UVC PU #5 & XU #10)** | **Brightness** (`-10…+10`), **Contrast** (`0–40`), **Saturation** (`0–40`), **Sharpness** (`0–20`), **White Balance Auto / Kelvin** (`2500K–7500K`), **WB Tint** (`-20…+20`) |
| **USB Audio (CoreAudio / UAC #9)** | **Input Mute**, **Input Volume / Gain** (`0–100%`), **Live dBFS Level & Peak-Hold Meter** (`48 kHz` 32-bit mono) |
| **Video & Capture (AVFoundation)** | Live preview (persists resolution & FPS across launches) & PNG/JPEG snapshots across `4K UHD (3840×2160)` up to 30 fps and `1080p / 720p / 480p` up to 60 fps |

## Quick Install (Single Command)

Download the latest signed `.dmg` from GitHub Releases, install to `/Applications`, and clear macOS quarantine attributes automatically:

```bash
curl -fsSL https://raw.githubusercontent.com/pyjamacafe/MevoCore/main/scripts/install.sh | bash
```

To also install the `mevoctl` CLI binary into `/usr/local/bin/mevoctl`:

```bash
curl -fsSL https://raw.githubusercontent.com/pyjamacafe/MevoCore/main/scripts/install.sh | bash -s -- --with-cli
```

## Manual Install (GitHub Releases `.dmg`)

1. Download **`MevoCoreControl-<version>-macos.dmg`** from [GitHub Releases](https://github.com/pyjamacafe/MevoCore/releases), open it, and drag **MevoCoreControl.app** into **Applications**.
2. Clear the macOS download quarantine attribute (required for ad-hoc signed builds) before opening:
   ```bash
   xattr -cr /Applications/MevoCoreControl.app
   ```
3. Grant **Camera** and **Microphone** access in **System Settings → Privacy & Security** when prompted to enable live video preview, snapshots, and the audio VU meter (USB UVC and CoreAudio controls work even without preview permissions).

## Build & Run from Source

```bash
./scripts/build-app.sh
open dist/MevoCoreControl.app
./dist/mevoctl status
```

## CLI Quick Reference (`mevoctl`)

```bash
mevoctl list                                          # Connected devices & firmware version
mevoctl status [--json]                               # Full live camera, lens, exposure & audio state
mevoctl focus --auto on                               # Enable continuous M4/3 autofocus
mevoctl focus --auto on --point 50 40                 # Move focus ROI target (x% y%)
mevoctl focus --manual 45                             # Pull manual focus (0..100)
mevoctl exposure --flicker 50hz --shutter 1/50        # Lock flicker-free 50 Hz / 1/50s shutter
mevoctl exposure --mode auto --iris f/5.9 --ev +0.5   # Aperture priority with f-stop & EV comp
mevoctl ptz --optical 24mm --zoom 1.5x --center       # Optical power zoom + digital punch-in
mevoctl audio --volume 85 --mute toggle               # Mic volume & mute toggle
mevoctl preset apply "Flicker-Free 50Hz Studio"       # Apply shared preset
mevoctl snapshot -r 4k --fps 25 -o ~/Desktop/mevo.png # Capture 4K still at 25 fps
mevoctl reset --all                                   # Restore hardware defaults
mevoctl watch                                         # Live terminal telemetry monitor
```

## App Keyboard Shortcuts

- `⌘S` — Capture still snapshot to `~/Pictures/MevoCore`
- `⇧⌘P` — Pause / Resume live video preview (USB controls stay active while paused)
- `⌘F` — Toggle Auto Focus / Manual Focus
- `⇧⌘F` — Center Click-to-Focus ROI target
- `⌘M` — Mute / Unmute USB microphone
- `⌘R` — Sync controls from camera hardware
- `⇧⌘R` — Reset all controls to hardware defaults

## Menu Bar & Background Mode

- **Menu Bar Quick Controls:** Access Auto Focus, Mic Mute, Anti-Flicker (`50/60 Hz`), Digital Zoom, Presets, and Snapshots directly from the monochrome camera icon in the macOS menu bar.
- **No Dock Icon in Background:** When the menu bar icon is enabled, closing the main window hides the Dock icon automatically and pauses live video preview to minimize CPU usage while keeping USB controls active.
- **Hide Menu Bar Icon:** Toggle **Show Menu Bar Icon** off/on anytime from the toolbar Preferences gear menu, **Settings (`⌘,`)**, the app menu, or the menu bar popover itself.

## App Updates & Tag-Based Releases

- **In-App Updater:** `MevoCoreControl.app` checks [GitHub Releases](https://github.com/pyjamacafe/MevoCore/releases) on launch (configurable in `⌘,` Settings) and via **Check for Updates…**, then downloads, verifies (`codesign --verify`), replaces, and relaunches the app automatically.
- **CLI Update Check:** Run `mevoctl update` (or `mevoctl --json update`).
- **Publishing a New Release (Tag-Based):** Pushing or updating any `v*` tag triggers [`.github/workflows/release.yml`](.github/workflows/release.yml) on `macos-26` to test, build, sign, package an installable drag-to-Applications **`.dmg`** (`MevoCoreControl-<version>-macos.dmg`), `.zip`, `mevoctl-<version>-macos.tar.gz`, and `SHA256SUMS.txt`, and publish/update the GitHub Release automatically:

```bash
# Bump version, run tests, commit, tag, and push to trigger GitHub Release
./scripts/release.sh 1.4.0 --push
```

## Tests

```bash
swift test
```
