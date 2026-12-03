# NXManager

NXManager is a native SwiftUI game library and builder for NXNative on Apple Silicon Macs. It imports XCI, NSP, NSZ, XCZ, and NUP packages without moving the originals; builds Mac game apps; and organizes compiled apps, artwork, controller profiles, and game data.

## Build NXManager

Build the app on an Apple Silicon Mac with Xcode and its command-line tools selected:

```bash
./build_macos.sh
```

The script keeps Xcode's intermediate files under `build/native` and creates the packaged app only at `dist/NXManager.app`. Open it with:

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

The **Transfer Games** sidebar section copies games to a folder chosen in Finder. A transfer folder is named after the library game and its title ID:

```text
<Destination>/<Game>-<title ID>/
├── Apps/<Game>.app
├── Packages/                 # only source packages that still exist
├── SaveData/<title ID>/      # only when saves are included
├── Controller.env
├── Launch Game.app
└── nxmanager-transfer.json
```

### Apps and packages

NXManager copies every compiled app whose current path exists. The first exported app is named after the game title shown in the library; additional compiled versions get a suffix such as ` (2)`. The app bundle keeps its original signature and does not need its original build folder to launch. Runtime settings are supplied by the adjacent launcher, so the exported app does not need to be modified or re-signed on the destination drive.

Available game packages are copied into `Packages/`. If a source package such as an NUP is missing but a compiled app is available, NXManager still exports the app and omits the missing package. The library then uses the copied app and forgets the unavailable package path. If neither an app nor a source package is available, export stops with an error.

### Saves and controller settings

When **Include saves and game data** is enabled, NXManager copies NXNative's per-title data into `SaveData/<title ID>/`. This contains the `save/`, `temp/`, `pso_user.tsv`, and any per-title `env.txt` present at the source. The launcher checks the destination volume: on APFS, the game writes directly to this exported folder. On volumes such as exFAT that cannot clone save directories, it seeds the local APFS folder at `~/Library/Application Support/nxnative/<title ID>/` without overwriting existing saves, then runs the game against that writable folder. After the game exits, the launcher syncs those local saves back to `SaveData/<title ID>/` and keeps the original exported save in the hidden `SaveData/.nxmanager-save-backup/<title ID>/` folder before its first sync. **Open Save Folder** opens the active save location.

`Controller.env` is a transfer-local set of `KEY=VALUE` environment settings. NXManager builds it from the game's transferred `env.txt`, the local per-title NXNative `env.txt`, and, when there is no button map in those files, the latest saved NXManager raw-HID profile. It includes valid `DM_*` settings and omits save-path variables, which the launcher sets for the destination. NXManager leaves the copied app bundle untouched so its original signature remains valid, including on external drives.

Each transfer includes **Launch Game.app**, a small background launcher that runs without opening Terminal. It reads `Controller.env`, points NXNative at the adjacent `SaveData/<title ID>/` when saves were included, and asks macOS LaunchServices to open the game bundle in the background. This passes the controller and save environment to the actual game app while letting macOS perform its first-launch verification without leaving the launcher marked as open. It writes the launch request and any LaunchServices output to `Launch Game.log`. Use this launcher to apply the transferred controller settings and use the save folder inside the transfer. Opening the game `.app` directly uses its original embedded settings and NXNative's normal per-title save location.

### Library paths, cleanup, and import

After a successful transfer, NXManager updates the library's app, package, build, and save paths to the copies, refreshes package links, and saves the library. It no longer references the previous paths unless another game still uses them. **Game Details → Locate…** can reconnect an app that you later move manually; **Locate Save Folder…** reconnects moved save data.

NXManager then offers separate choices to move the original app(s), original save folder(s), or both to the Trash. Keeping an original does not make NXManager launch from it again; the library already points to the transfer. If no saves are included, the game continues using NXNative's normal per-title save location.

To receive a transfer, choose the game's folder itself under **Load games from a transfer folder**—the folder containing `nxmanager-transfer.json`—and choose whether to include its saves. NXManager copies the transfer into `~/Library/Application Support/NXManager/Data/ImportedTransfers/`, including its compiled apps, packages, launcher, controller settings, and selected save data. It updates the library and package links to those local copies, so the source drive can be disconnected or removed after import. The source transfer is left untouched. If a game with the same title ID is already in the library, its old app, package, and save references are replaced with the local imported paths.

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
