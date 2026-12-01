# NXManager

NXManager is a native SwiftUI game library and builder for NXNative on Apple Silicon Macs. It imports XCI, NSP, NSZ, XCZ, and NUP packages without moving the originals; builds Mac game apps; and organizes compiled apps, artwork, controller profiles, and game data.

## Build NXManager

Build the app on an Apple Silicon Mac with Xcode and its command-line tools selected:

```bash
./build_macos.sh
```

The script builds the native SwiftUI app (macOS 14 deployment target) and creates `dist/NXManager.app`. Open it with:

```bash
open dist/NXManager.app
```

## First-launch setup and NXNative tools

NXNative is a separate project and must be downloaded independently of NXManager. You can clone it yourself:

```bash
git clone https://github.com/seedds/nxnative.git ~/Games/nxnative
```

Then open NXManager → **Settings** → **NXNative Engine**, choose the engine folder, and select the cloned `nxnative` repository root—the folder containing `scripts/build_ipa_from_nsp.py`. Alternatively, choose **Install NXNative** in that section to have NXManager clone the separate project into its managed `Application Support/NXManager/Engine/nxnative` folder.

The current setup wizard checks for Xcode and Python, helps select `prod.keys`, and can prepare the isolated Python environment and modules needed by the engine. Switch 1 builds require a readable `prod.keys`; Switch 2 NUP builds do not.

A complete, guided initializer for the full NXNative toolchain is planned. It will cover the required Python runtime, Xcode and Metal toolchain, and supporting tools such as Homebrew, Git, XcodeGen, zstd, glslang, and .NET. The current app does not install Xcode, Metal, Homebrew, or those system tools automatically; install them using the upstream instructions before building games. The exact requirements can change, so check [NXNative's README](https://github.com/seedds/nxnative) before setting up a machine.

For current NXNative builds, the upstream project requires macOS 26.6 or later, Xcode 27.2, and Python 3.12 or later for the game-building toolchain. These game-build requirements are separate from running the NXManager interface.

## Library data

NXManager stores its library and preferences under:

```text
~/Library/Application Support/NXManager/
├── library.json
├── Data/
│   ├── PackageLinks/<game-id>/
│   ├── Builds/<game-id>/
│   ├── Covers/
│   └── Artwork/
└── Engine/
    ├── nxnative/
    └── PythonEnvironment/
```

Package files stay at their original paths; NXManager keeps links to them. NXNative's own saves, settings, screenshots, and logs remain in the locations documented by NXNative. Built apps are stored in the selected output folder and can be opened from Finder.

## Transfer games

The **Transfer Games** sidebar section copies selected package files and compiled Mac apps into a folder chosen in Finder. The exported app's filename and displayed name follow the game name in the NXManager library; additional app versions get a number only when needed. When enabled, the transfer also copies the game's per-title NXNative data and environment settings. Those settings are written into the app's `Contents/Resources/dm/env.txt` and the copied app is ad-hoc signed again, so it applies them when opened directly. Each transfer also includes **Launch Game.command**, which reads `Controller.env`, sets the transferred save paths, and starts the NXNative executable. NXManager updates the library and package links to the new paths after a successful transfer. It then offers separate Trash choices for the original app and save folders. The receiving NXManager can load one or more transfer folders, with or without their saves. If the transfer folder or external drive is unavailable, the game is marked unavailable and its Play button is disabled until the files return.

## Artwork and package identification

In Game Details, **Choose Custom Library Poster** selects the image used as the sharp poster in the library and as the source image behind the game header. The header enlarges and blurs that image by default; for a custom poster, use **Blur custom cover in the game header** to turn the blur on or off. NXManager does not query an artwork API for library posters. **Choose Icon for Next Build** selects a separate icon embedded in the next built app, and **Rebuild from Source** clears a custom build icon and rebuilds with the source game's icon. For NUP packages only, NXManager can query TitleDB by Title ID for a fallback app icon if the package and built app do not provide one; this lookup does not change the library poster. If a NUP's Title ID is only learned during the first successful build, NXManager can retry the source-icon build with that app-icon fallback.

For Switch 1 packages, NXManager reads Title ID and version from common filename markers such as `[0100...][v0]`; NXNative performs the authoritative package analysis during its build. For Switch 2, select a `.nup` file directly or import a folder containing exactly one `.nup` file. NXNative reads the title metadata from the NUP container. After a successful build, NXManager also reads the Title ID from the generated app's `Info.plist` to enable save-folder shortcuts and, when needed, the NUP app-icon fallback lookup.

## Controllers

The native controller setup can calibrate buttons, D-pad directions, and stick axes. Profiles are stored in NXManager. For raw HID controllers, the app can read and write the documented `DM_HID_MAP` and `DM_HID_LOG` settings in NXNative's per-game `env.txt`. The documented remapping covers the four face buttons; NXNative does not currently document stick-axis remapping through this interface.

## Build flow

NXManager runs NXNative's `scripts/build_ipa_from_nsp.py` with `--platform mac-app`, JSON progress reporting, a per-game work directory, and the selected output path. The app bundle filename and home-screen name follow the title set in NXManager. Before rebuilding, NXManager removes the previous app it built for that game and reuses the same title-based filename; separately imported apps are kept. It passes `-k` for Switch 1 packages and omits it for NUP containers. The app verifies the process exit status and the generated `.app`. If cancellation does not stop the process within five seconds, NXManager force-stops it.

When NXNative has no countable progress fraction, the progress bar remains indeterminate. NXManager retains the latest build log for each game; NXNative also maintains its own build logs.

## Tests

Run the native unit checks with:

```bash
./tests/run_native_unit_tests.sh
```

These checks cover Title ID validation, library status, HID configuration, and controller profile helpers. The macOS UI, physical controller behavior, engine installation, and real game builds still need on-device integration testing.

## Upstream references

- [NXNative](https://github.com/seedds/nxnative)
- [Frontend integration](https://github.com/seedds/nxnative/blob/main/docs/frontends.md)
- [Build script](https://github.com/seedds/nxnative/blob/main/scripts/build_ipa_from_nsp.py)

NXManager is an independent front end and is not affiliated with Nintendo or the NXNative maintainers.
