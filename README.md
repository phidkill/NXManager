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

The setup wizard checks for Xcode and Python, helps select `prod.keys`, and can prepare an isolated Python environment for NXNative. Switch 1 builds require readable `prod.keys`. Switch 2 NUP builds can proceed without that file.

The optional **Controller** step sets up menu navigation before you import any games. Connect a controller, then use the macOS mapping or calibrate a raw HID controller. Choose **Later** to skip this step and finish setup. To return to it, open **Controller → Set Up Console Controls**.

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

## Per-game playback settings

In **Games**, open **Game Details → Playback**. NXManager reads the compiled app’s NXNative settings manifest, so available options depend on the title and build. For example, a compatible Ocarina of Time build offers **Frame rate**, **Console mode**, **Dynamic resolution**, and **Game’s upscaler**. If several builds are available, select one to see the settings it supports. A saved override applies to any build of that game that accepts the value.

Click **Save Settings** to keep your choices or **Save & Play** to apply them and start the game. **Play** in the library, details sheet, or Console Mode starts NXNative directly without its initial settings window. These changes apply on the next launch and require no rebuild. **Use NXNative Settings** clears NXManager’s overrides when saved. Settings left unset still follow NXNative’s existing configuration, including its per-title `env.txt` and saved launcher choices.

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

NXManager copies every compiled app whose current path exists. The first exported app is named after the game title shown in the library; additional compiled versions get a suffix such as ` (2)`. The app does not need its original build folder to launch. Runtime settings are supplied by the adjacent launcher and `Controller.env`, so NXManager does not edit the app to apply controller mappings. Before keeping a copy, NXManager removes AppleDouble sidecars (such as `._CodeSignature`) from that copy and verifies its code signature. A valid signature is preserved. If the only signature error is the known ad-hoc `Contents/Resources/dm/env.txt` addition from older builds, NXManager re-signs the copied app and verifies it again. Other signature failures stop the transfer/import with an error; the source app is left untouched.

Available game packages are copied into `Packages/`. If a source package such as an NUP is missing but a compiled app is available, NXManager still exports the app and omits the missing package. The library then uses the copied app and forgets the unavailable package path. If neither an app nor a source package is available, export stops with an error.

### Saves and controller settings

When **Include saves and game data** is enabled, NXManager copies NXNative's per-title data into `SaveData/<title ID>/`. This contains the `save/`, `temp/`, `pso_user.tsv`, and any per-title `env.txt` present at the source. The launcher checks the destination volume: on APFS, the game writes directly to this exported folder. On volumes such as exFAT that cannot clone save directories, it seeds the local APFS folder at `~/Library/Application Support/nxnative/<title ID>/` without overwriting existing saves, then runs the game against that writable folder. After the game exits, the launcher syncs those local saves back to `SaveData/<title ID>/` and keeps the original exported save in the hidden `SaveData/.nxmanager-save-backup/<title ID>/` folder before its first sync. **Open Save Folder** opens the active save location.

`Controller.env` is a transfer-local set of `KEY=VALUE` environment settings. NXManager builds it from the game's transferred `env.txt`, the local per-title NXNative `env.txt`, and, when there is no button map in those files, the latest saved NXManager raw-HID profile. It includes valid `DM_*` settings and omits save-path variables, which the launcher sets for the destination. This keeps transfer-specific controller settings outside the app bundle and avoids changing its signature merely to apply a mapping, including when exporting to external drives.

Each transfer includes **Launch Game.app**, a small background launcher that runs without opening Terminal. It reads `Controller.env`, points NXNative at the adjacent `SaveData/<title ID>/` when saves were included, and asks macOS LaunchServices to open the game bundle in the background. This passes the controller and save environment to the actual game app while letting macOS perform its first-launch verification without leaving the launcher marked as open. It writes the launch request and any LaunchServices output to `Launch Game.log`. Use this launcher to apply the transferred controller settings and use the save folder inside the transfer. Opening the game `.app` directly uses its original embedded settings and NXNative's normal per-title save location.

### Library paths, cleanup, and import

After a successful transfer, NXManager updates the library's app, package, build, and save paths to the copies, refreshes package links, and saves the library. It no longer references the previous paths unless another game still uses them. **Game Details → Locate…** can reconnect an app that you later move manually; **Locate Save Folder…** reconnects moved save data.

NXManager then offers separate choices to move the original app(s), original save folder(s), or both to the Trash. Keeping an original does not make NXManager launch from it again; the library already points to the transfer. If no saves are included, the game continues using NXNative's normal per-title save location.

To receive a transfer, choose the game's folder itself under **Load games from a transfer folder**—the folder containing `nxmanager-transfer.json`, not its parent—and choose whether to include its saves. Import runs in the background with progress, so the window remains responsive. NXManager copies the transfer into a uniquely named folder under `~/Library/Application Support/NXManager/Data/ImportedTransfers/`: compiled apps, source packages, launcher, `Controller.env`, and, when selected, `SaveData/`. It localizes the library artwork and build icon when their source files are available, updates package links, and records only the new local paths. On APFS, the imported `SaveData/<title ID>/` is used directly for writes. The original transfer is never moved or deleted, so the source drive can be disconnected after import completes. If a game with the same title ID is already in the library, its app, package, build, and save references are replaced with the imported local paths; its previous files remain where they were.

During import, NXManager checks each copied app bundle's signature after removing AppleDouble sidecars from the copy. It can repair only the known case where an ad-hoc signature is invalid because `Contents/Resources/dm/env.txt` was added after signing; it then verifies the repaired copy. If another file is missing or changed, or the app has a non-ad-hoc signature that would need replacement, import stops and leaves the original transfer untouched. NXManager does not automatically remove macOS quarantine attributes. If macOS blocks an otherwise verified app as untrusted, use Finder's **Open** flow only when you trust that transfer; quarantine is separate from code-signature validation.

## Artwork and package identification

In Game Details, **Choose Custom Library Poster** selects the image used as the sharp poster in the library and as the source image behind the game header. The header enlarges and blurs that image by default; for a custom poster, use **Blur custom cover in the game header** to turn the blur on or off. The library grid, Console Mode, and the details sheet use the same square crop for custom posters and extracted game icons. Portrait or landscape artwork can be cropped at the edges. The library uses existing cached artwork in place of a rounded macOS app icon when available. If only the app icon is available, the poster crops inside its rounded frame. Browsing the library does not trigger an artwork download. **Choose Icon for Next Build** selects a separate icon embedded in the next built app, and **Rebuild from Source** clears a custom build icon and rebuilds with the source game's icon. For NUP packages only, NXManager can query TitleDB by Title ID for a fallback app icon if the package and built app do not provide one; this lookup does not change the library poster. If a NUP's Title ID is only learned during the first successful build, NXManager can retry the source-icon build with that app-icon fallback.

For Switch 1 packages, NXManager reads Title ID and version from common filename markers such as `[0100...][v0]`; NXNative performs the authoritative package analysis during its build. For Switch 2, select a `.nup` file directly or import a folder containing exactly one `.nup` file. NXNative reads the title metadata from the NUP container. After a successful build, NXManager also reads the Title ID from the generated app's `Info.plist` to enable save-folder shortcuts and, when needed, the NUP app-icon fallback lookup.

## Controllers

Open **Games → Controller** to browse the library in Console Mode. Use the left stick or D-pad to move the highlight, **A** to activate the focused game or menu action, and **B** to close the game settings sheet or leave Console Mode. Above the game grid are **Game Settings**, **Controller Setup**, and **Exit Mode**.

Under **Controller → Set Up Console Controls**, macOS GameController devices use the system mapping. For raw HID, choose the controller and press the buttons you want to use for Confirm and Back, then each D-pad direction. You can keep the standard directions after mapping the two buttons. **Save Console Mapping** stores and selects the profile. Raw HID access may require enabling **Input Monitoring** for NXManager in macOS Privacy & Security settings.

Console profiles work independently of mappings inside games. The **Create a Controller Profile** section calibrates game inputs and writes the supported face-button mapping to the selected game’s NXNative `env.txt` as `DM_HID_MAP`. This interface also exposes `DM_HID_LOG` for diagnosing raw HID input. NXNative uses its own stick-axis layout inside games.

## Build flow

NXManager runs NXNative's `scripts/build_ipa_from_nsp.py` with `--platform mac-app`, JSON progress reporting, a per-game work directory, and the selected output path. The app bundle filename and home-screen name follow the title set in NXManager. Before rebuilding, NXManager removes the previous app it built for that game and reuses the same title-based filename; separately imported apps are kept. It passes `-k` for Switch 1 packages and omits it for NUP containers. The app verifies the process exit status and the generated `.app`. If cancellation does not stop the process within five seconds, NXManager force-stops it.

When NXNative has no countable progress fraction, the progress bar remains indeterminate. NXManager retains the latest build log for each game; NXNative also maintains its own build logs.

## Tests

Run the native unit checks with:

```bash
./tests/run_native_unit_tests.sh
```

These checks cover per-game settings persistence and validation, Title ID validation, library status, artwork sizing, controller navigation, and HID configuration. The macOS UI, physical controller behavior, engine installation, and real game builds still need on-device integration testing.

## Upstream references

- [NXNative](https://github.com/seedds/nxnative)
- [Frontend integration](https://github.com/seedds/nxnative/blob/main/docs/frontends.md)
- [Build script](https://github.com/seedds/nxnative/blob/main/scripts/build_ipa_from_nsp.py)

NXManager is an independent front end and is not affiliated with Nintendo or the NXNative maintainers.
