<p align="center">
  <img src="assets/icon_mac.png" width="160" height="160" alt="SH2-macOS Icon" />
</p>

<h1 align="center">SH2-macOS</h1>

<p align="center">
  Native Apple Silicon macOS port of the GOG release of <em>SILENT HILL 2</em> (2024) running directly on Metal with no Wine or Rosetta.
</p>

<p align="center">
  <a href="https://github.com/passs0/sh2-macos/releases/latest"><img src="https://img.shields.io/github/v/release/passs0/sh2-macos?label=Latest%20Release&color=007AFF" alt="Latest Release" /></a>
  <img src="https://img.shields.io/badge/macOS-15.0%2B%20%7C%20Apple%20Silicon-black?logo=apple" alt="macOS 15.0+ | Apple Silicon" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-green" alt="MIT License" /></a>
</p>

<p align="center">
  <img src="assets/preview.png" width="680" alt="SILENT HILL 2 running natively on Apple Silicon" />
</p>

---

## What it does

- **GOG `1.0.10` ready:** Remapped for the GOG Windows build (`79785`) with Steam checks removed, launching straight into an offline account.
- **Native Apple Silicon & Metal:** Runs game and engine code natively on arm64 and Metal with the game's original lighting, shadows, and true HDR10/EDR output.
- **MetalFX & bundled FSR 4.1.1 + ANR 2× frame generation:** Uses Apple's MetalFX upscaler in place of DLSS, with bundled FSR 4.1.1 + ANR frame generation activating automatically on macOS 26+ and falling back cleanly to MetalFX on macOS 15+.
- **Clean HDR & edge rendering:** Shader math guards prevent invalid values, eliminating bright white dark-edge outlines, cutscene HDR blowouts, and muzzle-flash streaks.
- **Fast warm-up & lean caches:** Parallel shader compilation, versioned auto-pruning caches in `~/Library/Caches/sh2-recomp`, stripped symbols, and memory/thermal tuning.
- **Controller, audio, pacing & display fixes:** DualSense and DualShock touchpad clicks open the inventory, off-thread controller haptics prevent audio and rumble stalls, streaming optimizations smooth frame pacing, an audio startup crash is fixed, and the display stays awake during cutscenes.
- **Built-in cheats:** Toggle via the **Cheats** menu bar item or press `F5` (God Mode), `F6` (Unlimited Ammo), or `F7` (Low Mesh Detail / High FPS).

## Performance (16 GB M2 Pro)

Measured at 1080p with **FSR 4.1.1 Balanced** (`1130x636` → `1920x1080`) and **ANR 2× Frame Generation** across a full playthrough (420,000+ rendered / 840,000+ displayed frames, High/Epic settings):

| Scene | Render rate | Displayed output | Median GPU time |
| :--- | :--- | :--- | :--- |
| Full playthrough gameplay (interiors, fog, combat, boss fights) | ~25 FPS avg / median | **~50 FPS** (47–56 FPS typical) | ~52 ms (~0.15 ms FSR 4 CPU) |
| Lighter indoor rooms (apartment) | ~29 FPS | **~57 FPS** | ~35 ms |
| Frame generation off (apartment) | ~37 FPS | ~37 FPS | ~27 ms |

- **Smooth pacing:** Zero gameplay freezes ≥ 500 ms across hours of DualSense play (~6.5 GB avg / 6.9 GB peak Metal memory); rare spikes under ~400 ms or brief level-streaming delays can still occur when entering new areas or compiling first-run shaders.

## Install

Requires an Apple Silicon Mac (16 GB unified memory recommended), macOS 15.0+ (macOS 26.0+ for FSR 4 / frame generation), your own GOG Windows copy of *SILENT HILL 2* (`1.0.10`, build `79785` — extracted folder or `setup_silent_hill_2_*.exe`), Xcode Command Line Tools (`xcode-select --install`), Python 3, and [Metal Shader Converter](https://developer.apple.com/metal/shader-converter/) *(Homebrew `innoextract` and DirectX Shader Compiler are fetched automatically if needed)*.

```zsh
git clone --recursive https://github.com/passs0/sh2-macos.git && cd sh2-macos
./MakeSH2App.command
```

Or pass your extracted folder or `setup_silent_hill_2_*.exe` path directly (`./MakeSH2App.command "/path/to/SILENT HILL 2"`). The builder verifies your copy, translates the binaries (~3 min), compiles the self-contained `SILENT HILL 2.app` (~15 min on a 10-core Mac), bundles FSR 4 + game data, and installs into `/Applications`.

- **Update an existing build:** `cd sh2-macos && git pull && ./MakeSH2App.command` (automatically applies framework fixes and only recompiles changed files).
- **Paths & image tip:** Saves live in `~/Library/Application Support/sh2-recomp`; logs go to `~/Library/Logs/SH2-recomp.log`. For the cleanest 1080p image, set **MetalFX Preset** to **Quality**.

*No game assets or binaries are included. Generated C files and converted Metal shaders are derived from your own copy of SILENT HILL 2 and must not be redistributed.*

## Credits

- Upstream [NightSightProductions/SH2-Recomp](https://github.com/NightSightProductions/SH2-Recomp) (`718fc0f`) and [Recomp-Framework](https://github.com/NightSightProductions/Recomp-Framework).
- [pikandchute/fsr4-native-macos](https://github.com/pikandchute/fsr4-native-macos) — native macOS FSR 4 upscaling and ANR frame generation runtime.
- Built with [Google Antigravity](https://antigravity.google) — GOG adaptation, MetalFX/FSR 4 + ANR integration, shader/cache/performance optimizations, controller/audio fixes, and built-in cheats on top of upstream SH2-Recomp, steered and playtested by hand.

## License

[MIT](LICENSE)
