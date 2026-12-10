import AppKit
import Combine
import Darwin
import Foundation

private struct TitleDBArtwork: Codable {
    var bannerURL: String?
    var iconURL: String?
}

@MainActor
final class AppModel: ObservableObject {
    @Published var games: [Game] = []
    @Published var selectedSection: AppSection? = .library
    @Published var selectedGameID: String?
    @Published var keysPath: String { didSet { defaults.set(keysPath, forKey: "keysPath") } }
    @Published var enginePath: String { didSet { defaults.set(enginePath, forKey: "enginePath") } }
    @Published var outputPath: String { didSet { defaults.set(outputPath, forKey: "outputPath") } }
    @Published var engineMessage = "Engine not configured"
    @Published var engineBusy = false
    @Published var buildGameID: String?
    @Published var buildHasStarted = false
    @Published var buildMessage = ""
    @Published var buildLog: [String] = []
    @Published var buildFraction: Double?
    @Published var alertMessage: String?
    @Published var appearance: String { didSet { defaults.set(appearance, forKey: "appearance") } }
    @Published var setupBusy = false
    @Published var setupMessage = "Ready to check requirements"
    @Published var setupStartedAt: Date?
    @Published var xcodeMessage = "Not checked"
    @Published var pythonMessage = "Not checked"
    @Published var pythonReady = false
    @Published var artworkLoadingGameIDs: Set<String> = []
    @Published var transferProgress: Double?
    @Published var transferProgressMessage = ""
    @Published var transferBusy = false
    @Published var pendingAppCleanup: [URL] = []
    @Published var pendingSaveCleanup: [URL] = []
    private var artworkLookupCompletions: [String: [(Bool) -> Void]] = [:]
    private var sourceIconFallbackPending: Set<String> = []
    private var buildProducedGameIcon = false
    private var launchingGameBundleIdentifiers: Set<String> = []

    private let defaults = UserDefaults.standard
    private let support = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/NXManager", isDirectory: true)
    private var process: Process?
    private var outputBuffer = ""
    private var cancelRequested = false

    init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let base = home.appendingPathComponent("Library/Application Support/NXManager", isDirectory: true)
        self.keysPath = defaults.string(forKey: "keysPath") ?? home.appendingPathComponent(".switch/prod.keys").path
        self.enginePath = defaults.string(forKey: "enginePath") ?? base.appendingPathComponent("Engine/nxnative").path
        self.outputPath = defaults.string(forKey: "outputPath") ?? home.appendingPathComponent("Games/NXManager Builds").path
        self.appearance = defaults.string(forKey: "appearance") ?? "system"
        loadLibrary()
        refreshEngineStatus()
    }

    var selectedGame: Game? { games.first { $0.id == selectedGameID } }
    var validKeys: Bool { FileManager.default.isReadableFile(atPath: (keysPath as NSString).expandingTildeInPath) }
    var engineReady: Bool { FileManager.default.fileExists(atPath: URL(fileURLWithPath: (enginePath as NSString).expandingTildeInPath).appendingPathComponent("scripts/build_ipa_from_nsp.py").path) }

    func ensureNUPFallbackIcon(for gameID: String, completion: ((Bool) -> Void)? = nil) {
        guard let game = games.first(where: { $0.id == gameID }),
              let titleID = NXTitleID.normalize(game.titleID) else {
            completion?(false)
            return
        }
        let hasCover = game.apiCoverPath.map { FileManager.default.fileExists(atPath: $0) } == true
        guard !hasCover else {
            completion?(true)
            return
        }
        if let completion { artworkLookupCompletions[gameID, default: []].append(completion) }
        guard !artworkLoadingGameIDs.contains(gameID) else { return }
        artworkLoadingGameIDs.insert(gameID)
        Task {
            defer { finishArtworkLookup(for: gameID) }
            do {
                let artworkDirectory = support.appendingPathComponent("Data/Artwork", isDirectory: true)
                try FileManager.default.createDirectory(at: artworkDirectory, withIntermediateDirectories: true)
                let fallbackIconFile = artworkDirectory.appendingPathComponent("\(titleID)-nup-fallback.jpg")
                if FileManager.default.fileExists(atPath: fallbackIconFile.path) {
                    updateNUPFallbackIcon(gameID: gameID, path: fallbackIconFile.path)
                    return
                }

                let indexURL = artworkDirectory.appendingPathComponent("artwork-index.json")
                var index = (try? Data(contentsOf: indexURL))
                    .flatMap { try? JSONDecoder().decode([String: TitleDBArtwork].self, from: $0) } ?? [:]
                let key = titleID
                if index[key] == nil {
                    let databaseURL = URL(string: "https://raw.githubusercontent.com/blawar/titledb/master/US.en.json")!
                    let (data, response) = try await URLSession.shared.data(from: databaseURL)
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                        throw NSError(domain: "NXManager", code: 2,
                                      userInfo: [NSLocalizedDescriptionKey: "The game artwork catalogue could not be downloaded."])
                    }
                    for (id, artwork) in Self.artworkIndex(from: data) {
                        let previous = index[id]
                        index[id] = TitleDBArtwork(bannerURL: artwork.bannerURL ?? previous?.bannerURL,
                                                   iconURL: artwork.iconURL ?? previous?.iconURL)
                    }
                    try JSONEncoder().encode(index).write(to: indexURL, options: .atomic)
                }
                guard let artwork = index[key] else { return }
                for address in [artwork.iconURL, artwork.bannerURL].compactMap({ $0 }) {
                    if try await Self.downloadArtwork(address, to: fallbackIconFile, landscapeOnly: false) {
                        updateNUPFallbackIcon(gameID: gameID, path: fallbackIconFile.path)
                        return
                    }
                }
            } catch {
                // Artwork is optional. NXNative can still build without this fallback.
            }
        }
    }

    private func finishArtworkLookup(for gameID: String) {
        artworkLoadingGameIDs.remove(gameID)
        let game = games.first { $0.id == gameID }
        let hasCover = game?.apiCoverPath.map { FileManager.default.fileExists(atPath: $0) } == true
        let completions = artworkLookupCompletions.removeValue(forKey: gameID) ?? []
        completions.forEach { $0(hasCover) }
    }

    private func updateNUPFallbackIcon(gameID: String, path: String) {
        guard let index = games.firstIndex(where: { $0.id == gameID }) else { return }
        games[index].apiCoverPath = path
        saveLibrary()
    }

    private static func artworkIndex(from data: Data) -> [String: TitleDBArtwork] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { return [:] }
        var result: [String: TitleDBArtwork] = [:]
        func visit(_ value: Any, titleID: String? = nil) {
            if let array = value as? [Any] { array.forEach { visit($0, titleID: titleID) }; return }
            guard let object = value as? [String: Any] else { return }
            let banner = (object["bannerUrl"] as? String) ?? (object["bannerURL"] as? String)
            let icon = (object["iconUrl"] as? String) ?? (object["iconURL"] as? String)
                ?? (object["coverUrl"] as? String) ?? (object["coverURL"] as? String)
            let embeddedIDs = ["id", "titleID", "titleId"].compactMap { object[$0] as? String }
            let identifiers = Set(([titleID].compactMap { $0 } + embeddedIDs).compactMap(NXTitleID.normalize))
            if banner != nil || icon != nil {
                for id in identifiers {
                    let current = result[id]
                    result[id] = TitleDBArtwork(bannerURL: banner ?? current?.bannerURL,
                                                iconURL: icon ?? current?.iconURL)
                }
            }
            for (key, child) in object {
                visit(child, titleID: NXTitleID.normalize(key) ?? titleID)
            }
        }
        visit(root)
        return result
    }

    private static func downloadArtwork(_ address: String, to destination: URL, landscapeOnly: Bool) async throws -> Bool {
        guard let url = URL(string: address) else { return false }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let image = NSImage(data: data), image.isValid else { return false }
        if landscapeOnly && image.size.width <= image.size.height { return false }
        guard let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.92]) else { return false }
        try jpeg.write(to: destination, options: .atomic)
        return true
    }

    func checkSetupRequirements() {
        let result = runCommand("/usr/bin/xcode-select", arguments: ["-p"])
        if result.status == 0, FileManager.default.fileExists(atPath: result.output.trimmingCharacters(in: .whitespacesAndNewlines)) {
            xcodeMessage = "Xcode command line tools detected"
        } else {
            xcodeMessage = "Xcode is required"
        }
        let paths = ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"] + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { String($0) + "/python3" }
        for path in paths where FileManager.default.isExecutableFile(atPath: path) {
            let result = runCommand(path, arguments: ["--version"])
            if result.status == 0, let match = result.output.range(of: #"Python (\d+)\.(\d+)"#, options: .regularExpression) {
                let version = String(result.output[match])
                let parts = version.dropFirst("Python ".count).split(separator: ".").compactMap { Int($0) }
                if parts.count == 2, (parts[0] > 3 || (parts[0] == 3 && parts[1] >= 12)) {
                    pythonMessage = "\(version) detected"
                    pythonReady = true
                    return
                }
            }
        }
        pythonMessage = "Python 3.12 or later is required"
        pythonReady = false
    }

    func prepareSetupPython() {
        guard !setupBusy else { return }
        checkSetupRequirements()
        guard pythonReady else {
            setupMessage = "Install Python 3.12 or later, then check again."
            return
        }
        let paths = ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"] + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { String($0) + "/python3" }
        guard let python = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) && runCommand($0, arguments: ["--version"]).status == 0 }) else { return }
        setupBusy = true
        setupStartedAt = Date()
        setupMessage = "Preparing isolated Python environment…"
        Task {
            do {
                _ = try await prepareBuildPython(basePython: python)
                setupMessage = "Python dependencies are ready"
            } catch {
                setupMessage = "Setup failed: \(error.localizedDescription)"
            }
            setupBusy = false
            setupStartedAt = nil
        }
    }

    private var libraryURL: URL { support.appendingPathComponent("library.json") }
    private var nxNativeSupport: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/nxnative", isDirectory: true)
    }

    private func loadLibrary() {
        do {
            let data = try Data(contentsOf: libraryURL)
            games = try JSONDecoder().decode(LibraryData.self, from: data).games
        } catch {
            games = []
        }
    }

    @discardableResult
    private func saveLibrary() -> Bool {
        do {
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            let data = try JSONEncoder.pretty.encode(LibraryData(games: games))
            try data.write(to: libraryURL, options: .atomic)
            return true
        } catch {
            alertMessage = "The library could not be saved: \(error.localizedDescription)"
            return false
        }
    }

    @discardableResult
    func importPackages(_ urls: [URL], roles: [URL: String], gameName: String) -> Bool {
        do {
            for url in urls {
                guard ["xci", "nsp", "nsz", "xcz", "nup"].contains(url.pathExtension.lowercased()),
                      FileManager.default.isReadableFile(atPath: url.path) else {
                    throw NSError(domain: "NXManager", code: 1, userInfo: [NSLocalizedDescriptionKey: "This package format is not supported."])
                }
                let info = packageInfo(url)
                let role = url.pathExtension.lowercased() == "nup" ? "base" : (roles[url] ?? info.role)
                let titleID = role == "update" ? baseTitleID(info.titleID) : info.titleID
                let gameID = titleID?.lowercased() ?? stablePackageID(url)
                let displayName = gameName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? info.name : gameName
                let gameFolder = support.appendingPathComponent("Data/PackageLinks/\(gameID)", isDirectory: true)
                try FileManager.default.createDirectory(at: gameFolder, withIntermediateDirectories: true)
                let link = gameFolder.appendingPathComponent(url.lastPathComponent)
                if FileManager.default.fileExists(atPath: link.path) { try FileManager.default.removeItem(at: link) }
                try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)

                if let index = games.firstIndex(where: { $0.id == gameID }) {
                    if !games[index].packages.contains(where: { $0.path == url.path }) {
                        games[index].packages.append(GamePackage(path: url.path, role: role, version: info.version))
                    }
                } else {
                    games.append(Game(id: gameID, titleID: titleID, name: displayName, packages: [GamePackage(path: url.path, role: role, version: info.version)]))
                }
            }
            games.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            saveLibrary()
            selectedSection = .library
            if let first = urls.first, let title = packageInfo(first).titleID {
                let baseID = roles[first] == "update" ? baseTitleID(title) : title
                selectedGameID = games.first(where: { $0.titleID == baseID })?.id
            }
            return true
        } catch {
            alertMessage = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func importGameFolder(_ folder: URL) -> Bool {
        let supported = Set(["xci", "nsp", "nsz", "xcz", "nup"])
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            alertMessage = "Choose a folder containing the game files."
            return false
        }
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
            alertMessage = "The selected game folder could not be read."
            return false
        }
        let files = enumerator.compactMap { $0 as? URL }
            .filter { supported.contains($0.pathExtension.lowercased()) && FileManager.default.isReadableFile(atPath: $0.path) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard !files.isEmpty else {
            alertMessage = "No supported game packages were found. NXNative accepts XCI, NSP, NSZ, XCZ, and NUP files."
            return false
        }
        let nupFiles = files.filter { $0.pathExtension.lowercased() == "nup" }
        if !nupFiles.isEmpty {
            guard nupFiles.count == 1, files.count == 1 else {
                alertMessage = "A Switch 2 NUP folder must contain exactly one .nup file and no NSP/XCI packages."
                return false
            }
            let nup = nupFiles[0]
            let gameID = stablePackageID(nup)
            let gameName = nup.deletingPathExtension().lastPathComponent
            let gameFolder = support.appendingPathComponent("Data/PackageLinks/\(gameID)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: gameFolder, withIntermediateDirectories: true)
                let link = gameFolder.appendingPathComponent(nup.lastPathComponent)
                if FileManager.default.fileExists(atPath: link.path) { try FileManager.default.removeItem(at: link) }
                try FileManager.default.createSymbolicLink(at: link, withDestinationURL: nup)
                let package = GamePackage(path: nup.path, role: "base", version: nil)
                if let index = games.firstIndex(where: { $0.id == gameID }) {
                    if !games[index].packages.contains(where: { $0.path == nup.path }) { games[index].packages.append(package) }
                } else {
                    games.append(Game(id: gameID, titleID: nil, name: gameName, packages: [package]))
                }
                games.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                saveLibrary()
                selectedGameID = gameID
                selectedSection = .library
                return true
            } catch {
                alertMessage = "The NUP file could not be added: \(error.localizedDescription)"
                return false
            }
        }
        let infos = files.map(packageInfo)
        let baseIndex = infos.firstIndex(where: { $0.role == "base" })
            ?? infos.firstIndex(where: { $0.role != "update" && !$0.name.localizedCaseInsensitiveContains("dlc") })
        guard let baseIndex, let baseTitleID = infos[baseIndex].titleID else {
            alertMessage = "Could not identify the base game. Make sure its package filename includes its 16-character title ID (and [v0] when available)."
            return false
        }
        let gameID = baseTitleID.lowercased()
        let gameName = folder.lastPathComponent
        let gameFolder = support.appendingPathComponent("Data/PackageLinks/\(gameID)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: gameFolder, withIntermediateDirectories: true)
            var packages: [GamePackage] = []
            for (index, file) in files.enumerated() {
                let info = infos[index]
                let role: String
                if index == baseIndex || info.role == "base" { role = "base" }
                else if info.role == "update" { role = "update" }
                else { role = "dlc" }
                let link = gameFolder.appendingPathComponent(file.lastPathComponent)
                if FileManager.default.fileExists(atPath: link.path) { try FileManager.default.removeItem(at: link) }
                try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
                packages.append(GamePackage(path: file.path, role: role, version: info.version))
            }
            if let existing = games.firstIndex(where: { $0.id == gameID }) {
                for package in packages where !games[existing].packages.contains(where: { $0.path == package.path }) {
                    games[existing].packages.append(package)
                }
            } else {
                games.append(Game(id: gameID, titleID: baseTitleID, name: gameName, packages: packages))
            }
            games.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            saveLibrary()
            selectedGameID = gameID
            selectedSection = .library
            return true
        } catch {
            alertMessage = "The packages could not be added: \(error.localizedDescription)"
            return false
        }
    }

    func importCompiledApp(_ appURL: URL) {
        guard appURL.pathExtension.lowercased() == "app",
              let bundle = Bundle(url: appURL) else {
            alertMessage = "Choose a valid macOS app bundle."
            return
        }
        guard let titleID = NXTitleID.normalize(bundle.object(forInfoDictionaryKey: "DMTitleID") as? String) else {
            alertMessage = "This app is not recognized as an NXNative Switch game. Its Info.plist must contain a valid 16-character DMTitleID."
            return
        }
        guard let executable = bundle.object(forInfoDictionaryKey: "CFBundleExecutable") as? String,
              FileManager.default.isExecutableFile(atPath: appURL.appendingPathComponent("Contents/MacOS/\(executable)").path) else {
            alertMessage = "This NXNative game app is incomplete: its main executable could not be found."
            return
        }
        let displayName = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? appURL.deletingPathExtension().lastPathComponent
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let compiled = CompiledApp(path: appURL.path, version: version)
        let gameID = titleID.lowercased()
        let match = games.firstIndex(where: { $0.id == gameID || ($0.titleID != nil && $0.titleID == titleID) })

        if let index = match {
            if games[index].allCompiledApps.contains(where: { $0.path == appURL.path }) {
                alertMessage = "This compiled game app is already in your library."
            } else {
                games[index].compiledApps.append(compiled)
            }
            if games[index].coverPath == nil {
                games[index].coverPath = saveAppIcon(at: appURL, identifier: games[index].id)?.path
            }
        } else {
            let cover = saveAppIcon(at: appURL, identifier: gameID)
            games.append(Game(id: gameID, titleID: titleID, name: displayName, packages: [],
                              coverPath: cover?.path, lastBuildStatus: "success", compiledApps: [compiled]))
        }
        games.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        saveLibrary()
        selectedGameID = games.first { $0.id == gameID || $0.titleID?.uppercased() == titleID }?.id
        selectedSection = .library
    }

    func relinkCompiledApp(_ app: CompiledApp, for gameID: String, to appURL: URL) {
        guard let gameIndex = games.firstIndex(where: { $0.id == gameID }) else { return }
        guard let expectedTitleID = NXTitleID.normalize(games[gameIndex].titleID),
              let appTitleID = NXTitleID.normalize(Bundle(url: appURL)?.object(forInfoDictionaryKey: "DMTitleID") as? String),
              expectedTitleID == appTitleID,
              appURL.pathExtension.lowercased() == "app",
              let bundle = Bundle(url: appURL),
              let executable = bundle.object(forInfoDictionaryKey: "CFBundleExecutable") as? String,
              FileManager.default.isExecutableFile(atPath: appURL.appendingPathComponent("Contents/MacOS/\(executable)").path) else {
            alertMessage = "Choose the matching NXNative game app. Its DMTitleID must match this game and its executable must be present."
            return
        }

        let oldPath = app.path
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        if let appIndex = games[gameIndex].compiledApps.firstIndex(where: { $0.id == app.id || $0.path == oldPath }) {
            games[gameIndex].compiledApps[appIndex].path = appURL.path
            games[gameIndex].compiledApps[appIndex].version = version
        } else {
            games[gameIndex].compiledApps.append(CompiledApp(path: appURL.path, version: version))
        }
        if games[gameIndex].builtAppPath == oldPath { games[gameIndex].builtAppPath = appURL.path }
        if games[gameIndex].managedBuildAppPath == oldPath { games[gameIndex].managedBuildAppPath = appURL.path }
        _ = saveLibrary()
        alertMessage = "Updated the app location for \(games[gameIndex].name)."
    }

    func importCompiledApp(_ appURL: URL, saveFolderURL: URL?) {
        let saveAccess = saveFolderURL?.startAccessingSecurityScopedResource() ?? false
        defer { if saveAccess { saveFolderURL?.stopAccessingSecurityScopedResource() } }
        guard appURL.pathExtension.lowercased() == "app",
              let bundle = Bundle(url: appURL),
              let titleID = NXTitleID.normalize(bundle.object(forInfoDictionaryKey: "DMTitleID") as? String) else {
            alertMessage = "Choose a valid NXNative game app with a 16-character DMTitleID."
            return
        }
        if let saveFolderURL,
           (try? saveFolderURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true {
            alertMessage = "Choose a folder for the game's save data."
            return
        }
        importCompiledApp(appURL)
        if let saveFolderURL,
           let index = games.firstIndex(where: { $0.titleID?.uppercased() == titleID }) {
            games[index].portableSavePath = saveFolderURL.path
            saveLibrary()
        }
    }

    func openSaveFolder(for game: Game) {
        guard let titleID = game.titleID,
              titleID.range(of: "^[0-9A-Fa-f]{16}$", options: .regularExpression) != nil else {
            alertMessage = "This game has no valid Title ID, so NXNative's save folder cannot be located."
            return
        }
        do {
            let root = try effectiveSaveRoot(for: game, titleID: titleID.uppercased())
            let folder = root.appendingPathComponent("save", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(folder)
            if let configured = game.portableSavePath,
               URL(fileURLWithPath: configured, isDirectory: true).standardizedFileURL.path != root.standardizedFileURL.path {
                alertMessage = "This game's configured save folder is on a volume that cannot make APFS save transactions. NXNative is using the writable local folder at \(root.path). The existing external save folders were left untouched."
            }
        } catch {
            alertMessage = "The save folder could not be opened: \(error.localizedDescription)"
        }
    }

    func relinkSaveFolder(for gameID: String, to selectedFolder: URL) {
        guard let index = games.firstIndex(where: { $0.id == gameID }),
              let titleID = NXTitleID.normalize(games[index].titleID),
              (try? selectedFolder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            alertMessage = "Choose an existing folder for this game's NXNative data."
            return
        }
        let selectedRoot = Self.normalizedSaveRoot(selectedFolder, titleID: titleID)
        let root: URL
        do {
            root = try Self.writableSaveRoot(selectedRoot, titleID: titleID, localSupport: nxNativeSupport)
        } catch {
            alertMessage = "The selected save folder could not be prepared: \(error.localizedDescription)"
            return
        }
        games[index].portableSavePath = root.path
        guard saveLibrary() else { return }
        if root.standardizedFileURL.path != selectedRoot.standardizedFileURL.path {
            alertMessage = "The selected folder is on a volume that cannot make APFS save transactions. NXManager will use the writable local folder at \(root.path). The original external save folders were left untouched."
        } else {
            alertMessage = "Updated the save folder for \(games[index].name). NXManager will use \(root.path) when launching it."
        }
    }

    private func effectiveSaveRoot(for game: Game, titleID: String) throws -> URL {
        guard let configuredPath = game.portableSavePath else {
            return nxNativeSupport.appendingPathComponent(titleID, isDirectory: true)
        }
        let configured = URL(fileURLWithPath: configuredPath, isDirectory: true)
        let root = try Self.writableSaveRoot(Self.normalizedSaveRoot(configured, titleID: titleID),
                                             titleID: titleID, localSupport: nxNativeSupport)
        if let index = games.firstIndex(where: { $0.id == game.id }),
           games[index].portableSavePath != root.path {
            games[index].portableSavePath = root.path
            _ = saveLibrary()
        }
        return root
    }

    nonisolated private static func normalizedSaveRoot(_ selected: URL, titleID: String) -> URL {
        var root = selected.standardizedFileURL
        if root.lastPathComponent.caseInsensitiveCompare("save") == .orderedSame {
            root.deleteLastPathComponent()
        }
        if root.lastPathComponent.caseInsensitiveCompare("SaveData") == .orderedSame {
            let perTitleRoot = root.appendingPathComponent(titleID, isDirectory: true)
            if (try? perTitleRoot.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                root = perTitleRoot
            }
        }
        return root
    }

    nonisolated private static func writableSaveRoot(_ selected: URL, titleID: String,
                                                       localSupport: URL) throws -> URL {
        guard (try? selected.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: selected.path])
        }
        let supportsCloning = try selected.resourceValues(forKeys: [.volumeSupportsFileCloningKey]).volumeSupportsFileCloning == true
        guard !supportsCloning else { return selected.standardizedFileURL }

        let localRoot = localSupport.appendingPathComponent(titleID, isDirectory: true)
        try seedSaveDataIfNeeded(from: selected, to: localRoot)
        return localRoot
    }

    nonisolated private static func seedSaveDataIfNeeded(from sourceRoot: URL, to destinationRoot: URL) throws {
        let fileManager = FileManager.default
        let sourceSave = sourceRoot.appendingPathComponent("save", isDirectory: true)
        let destinationSave = destinationRoot.appendingPathComponent("save", isDirectory: true)
        guard (try? sourceSave.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
              !containsSaveFiles(in: destinationSave) else { return }
        try copyMissingDirectoryContents(from: sourceSave, to: destinationSave)

        for name in ["env.txt", "pso_user.tsv"] {
            let source = sourceRoot.appendingPathComponent(name)
            let destination = destinationRoot.appendingPathComponent(name)
            if fileManager.fileExists(atPath: source.path), !fileManager.fileExists(atPath: destination.path) {
                try fileManager.createDirectory(at: destinationRoot, withIntermediateDirectories: true)
                try fileManager.copyItem(at: source, to: destination)
            }
        }
    }

    nonisolated private static func containsSaveFiles(in directory: URL) -> Bool {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return false
        }
        while let item = enumerator.nextObject() as? URL {
            guard let values = try? item.resourceValues(forKeys: [.isRegularFileKey]),
                  values.isRegularFile == true else { continue }
            let name = item.lastPathComponent
            if !name.hasPrefix("._") && name != ".DS_Store" { return true }
        }
        return false
    }

    nonisolated private static func copyMissingDirectoryContents(from source: URL, to destination: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        for item in try fileManager.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isDirectoryKey]) {
            let name = item.lastPathComponent
            if name.hasPrefix("._") || name == ".DS_Store" { continue }
            let target = destination.appendingPathComponent(name)
            let isDirectory = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            if isDirectory {
                let targetIsDirectory = (try? target.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                if targetIsDirectory {
                    try copyMissingDirectoryContents(from: item, to: target)
                } else if !fileManager.fileExists(atPath: target.path) {
                    try fileManager.copyItem(at: item, to: target)
                }
            } else if !fileManager.fileExists(atPath: target.path) {
                try fileManager.copyItem(at: item, to: target)
            }
        }
    }

    func exportGames(_ selectedGames: [Game], to destination: URL, includeSaves: Bool) {
        guard !transferBusy else { return }
        transferBusy = true
        transferProgress = 0
        transferProgressMessage = "Preparing transfer…"
        pendingAppCleanup = []
        pendingSaveCleanup = []
        let nxNativeRoot = nxNativeSupport
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let result = try Self.prepareTransfers(selectedGames, to: destination, includeSaves: includeSaves,
                                                       nxNativeSupport: nxNativeRoot) { fraction, message in
                    Task { @MainActor [weak self] in
                        self?.transferProgress = fraction
                        self?.transferProgressMessage = message
                    }
                }
                await MainActor.run {
                    guard let self else { return }
                    do {
                        for item in result {
                            if let index = self.games.firstIndex(where: { $0.id == item.game.id }) {
                                self.games[index] = item.game
                                try self.refreshPackageLinks(for: item.game)
                            }
                        }
                        guard self.saveLibrary() else {
                            self.transferBusy = false
                            self.transferProgress = nil
                            self.transferProgressMessage = ""
                            return
                        }
                        let newPaths = Set(result.flatMap { $0.game.allCompiledApps.map { $0.fileURL.standardizedFileURL.path } })
                        let referencedByOtherGames = Set(self.games.filter { game in !selectedGames.contains(where: { $0.id == game.id }) }
                            .flatMap { $0.allCompiledApps.map { $0.fileURL.standardizedFileURL.path } })
                        let oldApps = selectedGames.flatMap { $0.allCompiledApps.map(\.fileURL) }
                            .filter { FileManager.default.fileExists(atPath: $0.path)
                                && !newPaths.contains($0.standardizedFileURL.path)
                                && !referencedByOtherGames.contains($0.standardizedFileURL.path) }
                        self.pendingSaveCleanup = result.compactMap(\.oldSaveFolder)
                        self.pendingAppCleanup = oldApps.reduce(into: [URL]()) { folders, item in
                                if !folders.contains(where: { $0.standardizedFileURL == item.standardizedFileURL }) { folders.append(item) }
                            }
                        if self.pendingAppCleanup.isEmpty && self.pendingSaveCleanup.isEmpty {
                            self.alertMessage = "Transferred \(selectedGames.count) game(s) to \(destination.path). NXManager now uses the transferred files."
                        }
                    } catch {
                        self.alertMessage = "The games were transferred, but NXManager could not update its library: \(error.localizedDescription)"
                    }
                    self.transferBusy = false
                    self.transferProgress = nil
                    self.transferProgressMessage = ""
                }
            } catch {
                await MainActor.run {
                    self?.alertMessage = "The games could not be transferred: \(error.localizedDescription)"
                    self?.transferBusy = false
                    self?.transferProgress = nil
                    self?.transferProgressMessage = ""
                }
            }
        }
    }

    private struct PreparedTransfer {
        var game: Game
        var oldSaveFolder: URL?
    }

    nonisolated private static func prepareTransfers(_ selectedGames: [Game], to destination: URL, includeSaves: Bool,
                                          nxNativeSupport: URL,
                                          progress: @escaping @Sendable (Double, String) -> Void) throws -> [PreparedTransfer] {
        let access = destination.startAccessingSecurityScopedResource()
        defer { if access { destination.stopAccessingSecurityScopedResource() } }
        let fileManager = FileManager.default
        var updates: [PreparedTransfer] = []
        var createdFolders: [URL] = []
        do {
            try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
            for (gameIndex, game) in selectedGames.enumerated() {
                progress(Double(gameIndex) / Double(max(selectedGames.count, 1)), "Transferring \(game.name)…")
                let folderName = Self.transferFolderName(for: game)
                let finalFolder = destination.appendingPathComponent(folderName, isDirectory: true)
                guard !fileManager.fileExists(atPath: finalFolder.path) else {
                    throw Self.transferError("A transfer folder already exists for \(game.name): \(finalFolder.lastPathComponent). Choose another destination or remove that folder first.")
                }
                let staging = destination.appendingPathComponent(".\(folderName)-\(UUID().uuidString).tmp", isDirectory: true)
                do {
                    try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
                    var portable = game
                    portable.packages = []
                    portable.compiledApps = []
                    var appRelativePaths: [String: String] = [:]
                    let availableApps = game.allCompiledApps.filter { fileManager.fileExists(atPath: $0.fileURL.path) }
                    let hasAvailableCompiledApp = !availableApps.isEmpty
                    guard hasAvailableCompiledApp || game.packages.contains(where: { fileManager.fileExists(atPath: $0.path) }) else {
                        throw Self.transferError("No game app or source package is available for \(game.name).")
                    }
                    for (index, package) in game.packages.enumerated() {
                        guard fileManager.fileExists(atPath: package.path) else {
                            if hasAvailableCompiledApp { continue }
                            throw Self.transferError("The game file is unavailable: \(package.path)")
                        }
                        let relative = "Packages/\(index + 1)-\(package.fileURL.lastPathComponent)"
                        let copy = staging.appendingPathComponent(relative)
                        try fileManager.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try fileManager.copyItem(at: package.fileURL, to: copy)
                        var portablePackage = package
                        portablePackage.path = relative
                        portable.packages.append(portablePackage)
                    }
                    let exportedAppBaseName = game.name.replacingOccurrences(of: "/", with: "-")
                    for (appIndex, app) in availableApps.enumerated() {
                        let requestedName = appIndex == 0 ? exportedAppBaseName : "\(exportedAppBaseName) (\(appIndex + 1))"
                        var relative = "Apps/\(requestedName).app"
                        var copy = staging.appendingPathComponent(relative, isDirectory: true)
                        var duplicateIndex = appIndex + 2
                        while fileManager.fileExists(atPath: copy.path) {
                            relative = "Apps/\(exportedAppBaseName) (\(duplicateIndex)).app"
                            copy = staging.appendingPathComponent(relative, isDirectory: true)
                            duplicateIndex += 1
                        }
                        try fileManager.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try fileManager.copyItem(at: app.fileURL, to: copy)
                        try Self.prepareTransferredApp(in: copy)
                        var portableApp = app
                        portableApp.path = relative
                        portable.compiledApps.append(portableApp)
                        appRelativePaths[app.path] = relative
                    }
                    portable.builtAppPath = game.builtAppPath.flatMap { appRelativePaths[$0] }
                    portable.managedBuildAppPath = game.managedBuildAppPath.flatMap { appRelativePaths[$0] }

                    var oldSaveFolder: URL?
                    if includeSaves, let titleID = NXTitleID.normalize(game.titleID) {
                        let savedFolder = staging.appendingPathComponent("SaveData/\(titleID)", isDirectory: true)
                        try fileManager.createDirectory(at: savedFolder, withIntermediateDirectories: true)
                        let source = game.portableSavePath.map { URL(fileURLWithPath: $0, isDirectory: true) }
                            ?? nxNativeSupport.appendingPathComponent(titleID, isDirectory: true)
                        if game.portableSavePath != nil && !fileManager.fileExists(atPath: source.path) {
                            throw Self.transferError("The transferred save folder is unavailable: \(source.path)")
                        }
                        if fileManager.fileExists(atPath: source.path) {
                            try Self.copyDirectoryContents(from: source, to: savedFolder)
                            oldSaveFolder = source
                        }
                        portable.portableSavePath = "SaveData/\(titleID)"
                    } else {
                        portable.portableSavePath = nil
                    }

                    if let titleID = NXTitleID.normalize(game.titleID) {
                        let settings = Self.controllerSettings(titleID: titleID,
                                                               saveRoot: game.portableSavePath.map { URL(fileURLWithPath: $0, isDirectory: true) })
                        try Self.writeTransferLauncher(in: staging, titleID: titleID,
                                                       includesSaves: includeSaves, appName: game.name.replacingOccurrences(of: "/", with: "-"),
                                                       settings: settings)
                    }

                    let manifest = NXManagerTransfer(game: portable)
                    let encoder = JSONEncoder.pretty
                    try encoder.encode(manifest).write(to: staging.appendingPathComponent("nxmanager-transfer.json"), options: .atomic)
                    try fileManager.moveItem(at: staging, to: finalFolder)
                    createdFolders.append(finalFolder)

                    var updated = game
                    updated.packages = portable.packages.map { item in
                        var resolved = item
                        resolved.path = finalFolder.appendingPathComponent(item.path).path
                        return resolved
                    }
                    updated.compiledApps = portable.compiledApps.map { item in
                        var resolved = item
                        resolved.path = finalFolder.appendingPathComponent(item.path, isDirectory: true).path
                        return resolved
                    }
                    updated.builtAppPath = portable.builtAppPath.map { finalFolder.appendingPathComponent($0, isDirectory: true).path }
                    updated.managedBuildAppPath = portable.managedBuildAppPath.map { finalFolder.appendingPathComponent($0, isDirectory: true).path }
                    if let relativeSaves = portable.portableSavePath {
                        updated.portableSavePath = finalFolder.appendingPathComponent(relativeSaves, isDirectory: true).path
                    }
                    updates.append(PreparedTransfer(game: updated, oldSaveFolder: oldSaveFolder))
                } catch {
                    try? fileManager.removeItem(at: staging)
                    throw error
                }
            }
            progress(1, "Transfer complete")
            return updates
        } catch {
            for folder in createdFolders { try? fileManager.removeItem(at: folder) }
            throw error
        }
    }

    func importGames(from source: URL, includeSaves: Bool) {
        guard !transferBusy else { return }
        transferBusy = true
        transferProgress = 0
        transferProgressMessage = "Checking the selected transfer folder…"
        let access = source.startAccessingSecurityScopedResource()
        let localTransferRoot = support.appendingPathComponent("Data/ImportedTransfers", isDirectory: true)
        Task.detached(priority: .userInitiated) { [weak self] in
            defer { if access { source.stopAccessingSecurityScopedResource() } }
            do {
                let game = try Self.prepareLocalTransferImport(from: source, to: localTransferRoot,
                                                               includeSaves: includeSaves) { fraction, message in
                    Task { @MainActor [weak self] in
                        self?.transferProgress = fraction
                        self?.transferProgressMessage = message
                    }
                }
                await MainActor.run {
                    guard let self else { return }
                    do {
                        if let index = self.games.firstIndex(where: { $0.id == game.id }) {
                            // Replace old drive references with the complete local copy from this transfer.
                            self.games[index] = game
                        } else {
                            self.games.append(game)
                        }
                        try self.refreshPackageLinks(for: game)
                        self.games.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                        if self.saveLibrary() {
                            self.selectedSection = .library
                            self.selectedGameID = game.id
                            self.alertMessage = "Imported \(game.name) into local storage. Its apps, packages, and selected saves no longer depend on the transfer drive. The original transfer was left untouched."
                        }
                    } catch {
                        self.alertMessage = "The transfer was copied locally, but NXManager could not update its library: \(error.localizedDescription)"
                    }
                    self.transferBusy = false
                    self.transferProgress = nil
                    self.transferProgressMessage = ""
                }
            } catch {
                await MainActor.run {
                    self?.alertMessage = "The game could not be imported: \(error.localizedDescription)"
                    self?.transferBusy = false
                    self?.transferProgress = nil
                    self?.transferProgressMessage = ""
                }
            }
        }
    }

    nonisolated private static func prepareLocalTransferImport(from source: URL, to localRoot: URL,
                                                               includeSaves: Bool,
                                                               progress: @escaping @Sendable (Double, String) -> Void) throws -> Game {
        let fileManager = FileManager.default
        guard (try? source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw transferError("Choose the game's transfer folder itself, not its parent folder.")
        }
        let sourceManifest = source.appendingPathComponent("nxmanager-transfer.json")
        guard fileManager.fileExists(atPath: sourceManifest.path) else {
            throw transferError("This folder is not a game transfer. Select the folder containing nxmanager-transfer.json, not the folder above it.")
        }
        let manifest = try JSONDecoder().decode(NXManagerTransfer.self, from: Data(contentsOf: sourceManifest))
        guard manifest.formatVersion == 1 else {
            throw transferError("This NXManager transfer uses an unsupported format version.")
        }

        let safeName = manifest.game.name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        let importID = UUID().uuidString
        let staging = localRoot.appendingPathComponent(".\(safeName)-\(importID).tmp", isDirectory: true)
        let destination = localRoot.appendingPathComponent("\(safeName)-\(importID)", isDirectory: true)
        do {
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
            let entries = try fileManager.contentsOfDirectory(at: source, includingPropertiesForKeys: [.isDirectoryKey])
                .filter { includeSaves || $0.lastPathComponent.caseInsensitiveCompare("SaveData") != .orderedSame }
            guard !entries.isEmpty else { throw transferError("The selected transfer folder is empty.") }
            for (index, item) in entries.enumerated() {
                progress(Double(index) / Double(entries.count), "Copying \(item.lastPathComponent) into local storage…")
                try fileManager.copyItem(at: item, to: staging.appendingPathComponent(item.lastPathComponent))
            }

            var game = manifest.game
            game.packages = try game.packages.map { item in
                var local = item
                local.path = try transferURL(item.path, inside: staging).path
                guard fileManager.fileExists(atPath: local.path) else {
                    throw transferError("The transferred package is missing: \(local.path)")
                }
                return local
            }
            game.compiledApps = try game.compiledApps.map { item in
                var local = item
                local.path = try transferURL(item.path, inside: staging).path
                guard fileManager.fileExists(atPath: local.path) else {
                    throw transferError("The transferred game app is missing: \(local.path)")
                }
                try prepareTransferredApp(in: URL(fileURLWithPath: local.path, isDirectory: true))
                return local
            }
            if let path = game.builtAppPath {
                let local = try transferURL(path, inside: staging)
                game.builtAppPath = fileManager.fileExists(atPath: local.path) ? local.path : nil
            }
            if let path = game.managedBuildAppPath {
                let local = try transferURL(path, inside: staging)
                game.managedBuildAppPath = fileManager.fileExists(atPath: local.path) ? local.path : nil
            }
            if includeSaves, let relativeSavePath = manifest.game.portableSavePath {
                let savedFolder = try transferURL(relativeSavePath, inside: staging)
                guard (try? savedFolder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                    throw transferError("The save folder is missing from the selected transfer.")
                }
                game.portableSavePath = savedFolder.path
            } else {
                game.portableSavePath = nil
            }

            let assetFolder = staging.appendingPathComponent("LibraryAssets", isDirectory: true)
            var assetIndex = 0
            func localizeAsset(_ path: String?) -> String? {
                guard let path, fileManager.fileExists(atPath: path) else { return nil }
                let sourceAsset = URL(fileURLWithPath: path)
                let target = assetFolder.appendingPathComponent("\(assetIndex)-\(sourceAsset.lastPathComponent)")
                assetIndex += 1
                do {
                    try fileManager.createDirectory(at: assetFolder, withIntermediateDirectories: true)
                    try fileManager.copyItem(at: sourceAsset, to: target)
                    return target.path
                } catch {
                    return nil
                }
            }
            game.coverPath = localizeAsset(game.coverPath)
            game.apiCoverPath = localizeAsset(game.apiCoverPath)
            game.buildIconPath = localizeAsset(game.buildIconPath)
            game.bannerPath = localizeAsset(game.bannerPath)

            guard !game.compiledApps.isEmpty || !game.packages.isEmpty else {
                throw transferError("This transfer contains neither a compiled app nor a game package.")
            }
            progress(0.95, "Finalizing the local game copy…")
            try fileManager.moveItem(at: staging, to: destination)
            // Paths resolved against staging become valid under the finalized directory.
            func finalizedPath(_ path: String?) -> String? {
                guard let path else { return nil }
                return destination.appendingPathComponent(String(path.dropFirst(staging.path.count + 1))).path
            }
            for index in game.packages.indices { game.packages[index].path = finalizedPath(game.packages[index].path) ?? game.packages[index].path }
            for index in game.compiledApps.indices { game.compiledApps[index].path = finalizedPath(game.compiledApps[index].path) ?? game.compiledApps[index].path }
            game.builtAppPath = finalizedPath(game.builtAppPath)
            game.managedBuildAppPath = finalizedPath(game.managedBuildAppPath)
            game.portableSavePath = finalizedPath(game.portableSavePath)
            game.coverPath = finalizedPath(game.coverPath)
            game.apiCoverPath = finalizedPath(game.apiCoverPath)
            game.buildIconPath = finalizedPath(game.buildIconPath)
            game.bannerPath = finalizedPath(game.bannerPath)
            progress(1, "Local copy complete")
            return game
        } catch {
            try? fileManager.removeItem(at: staging)
            throw error
        }
    }

    nonisolated private static func copyDirectoryContents(from source: URL, to destination: URL) throws {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(at: source, includingPropertiesForKeys: [.isDirectoryKey]) else {
            throw transferError("The save folder could not be read: \(source.path)")
        }
        for case let item as URL in enumerator {
            if item.lastPathComponent.hasSuffix(".work") || item.lastPathComponent.hasSuffix(".new") {
                enumerator.skipDescendants()
                continue
            }
            let relative = String(item.path.dropFirst(source.path.count + 1))
            let target = destination.appendingPathComponent(relative)
            if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                try fileManager.createDirectory(at: target, withIntermediateDirectories: true)
            } else {
                try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fileManager.copyItem(at: item, to: target)
            }
        }
    }

    func discardPreviousTransferFiles(deleteApps: Bool, deleteSaves: Bool) {
        let currentSavePaths = Set(games.compactMap { $0.portableSavePath.map { URL(fileURLWithPath: $0).standardizedFileURL.path } })
        let currentAppPaths = Set(games.flatMap { $0.allCompiledApps.map { $0.fileURL.standardizedFileURL.path } })
        let folders = (deleteApps ? pendingAppCleanup : []) + (deleteSaves ? pendingSaveCleanup : [])
        let safeFolders = folders.filter {
            !currentSavePaths.contains($0.standardizedFileURL.path) && !currentAppPaths.contains($0.standardizedFileURL.path)
        }
        var removed = 0
        var failures: [String] = []
        for folder in safeFolders where FileManager.default.fileExists(atPath: folder.path) {
            do {
                var trashedURL: NSURL?
                try FileManager.default.trashItem(at: folder, resultingItemURL: &trashedURL)
                removed += 1
            } catch {
                failures.append("\(folder.path): \(error.localizedDescription)")
            }
        }
        if deleteApps { pendingAppCleanup = [] }
        if deleteSaves { pendingSaveCleanup = [] }
        alertMessage = failures.isEmpty
            ? "Moved \(removed) previous app/save item(s) to the Trash."
            : "Moved \(removed) item(s) to the Trash. Some could not be moved: \(failures.joined(separator: "; "))"
    }

    func keepPreviousTransferItems() {
        pendingAppCleanup = []
        pendingSaveCleanup = []
    }

    private func refreshPackageLinks(for game: Game) throws {
        let fileManager = FileManager.default
        let linkFolder = support.appendingPathComponent("Data/PackageLinks/\(game.id)", isDirectory: true)
        guard fileManager.fileExists(atPath: linkFolder.path) || !game.packages.isEmpty else { return }
        try fileManager.createDirectory(at: linkFolder, withIntermediateDirectories: true)
        let existing = try fileManager.contentsOfDirectory(at: linkFolder, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [.skipsHiddenFiles])
        for item in existing {
            let isLink = (try? item.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
            guard isLink else { throw Self.transferError("NXManager found an unexpected file in its package-link folder: \(item.path)") }
            try fileManager.removeItem(at: item)
        }
        if game.packages.isEmpty {
            try fileManager.removeItem(at: linkFolder)
            return
        }
        for package in game.packages {
            let target = URL(fileURLWithPath: package.path)
            let link = linkFolder.appendingPathComponent(target.lastPathComponent)
            guard !fileManager.fileExists(atPath: link.path) else {
                throw Self.transferError("Two game packages have the same filename: \(target.lastPathComponent)")
            }
            try fileManager.createSymbolicLink(at: link, withDestinationURL: target)
        }
    }

    nonisolated private static func transferFolderName(for game: Game) -> String {
        let safeName = game.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        let suffix = NXTitleID.normalize(game.titleID)?.lowercased() ?? game.id
        return "\(safeName)-\(suffix)"
    }

    nonisolated private static func controllerSettings(titleID: String, saveRoot: URL?, transferRoot: URL? = nil) -> [String: String] {
        var values: [String: String] = [:]
        if let saveRoot {
            values.merge(NXNativeHIDConfiguration.read(saveRoot.appendingPathComponent("env.txt"))) { _, newer in newer }
        }
        if let transferRoot {
            values.merge(NXNativeHIDConfiguration.read(transferRoot.appendingPathComponent("Controller.env"))) { _, newer in newer }
        }
        if let systemEnv = try? NXNativeHIDConfiguration.envFile(titleID: titleID) {
            values.merge(NXNativeHIDConfiguration.read(systemEnv)) { _, newer in newer }
        }
        var normalizedMap: String?
        if let rawMap = values["DM_HID_MAP"] {
            normalizedMap = try? NXNativeHIDConfiguration.serializedMap(NXNativeHIDConfiguration.parseMap(rawMap))
        }
        if let normalizedMap { values["DM_HID_MAP"] = normalizedMap }
        else { values.removeValue(forKey: "DM_HID_MAP") }
        if values["DM_HID_MAP"] == nil {
            let profile = ControllerProfileStore.load(from: ControllerProfileStore.fileURL())
                .filter { $0.gameTitleID.caseInsensitiveCompare(titleID) == .orderedSame }
                .max { $0.createdAt < $1.createdAt }
            if let profile, let map = try? NXNativeHIDConfiguration.serializedMap(profile.buttonUsages) {
                values["DM_HID_MAP"] = map
            }
        }
        if let log = values["DM_HID_LOG"], log != "0" && log != "1" { values.removeValue(forKey: "DM_HID_LOG") }
        return values.filter { key, value in
            key.range(of: #"^DM_[A-Z0-9_]+$"#, options: .regularExpression) != nil
                && !["DM_ROOT", "DM_SAVE", "DM_TEMP", "DM_PSO_USER"].contains(key)
                && !value.contains("\n") && !value.contains("\r")
        }
    }

    nonisolated private static func writeTransferLauncher(in root: URL, titleID: String, includesSaves: Bool,
                                                            appName: String,
                                                            settings: [String: String]) throws {
        let envURL = root.appendingPathComponent("Controller.env")
        let lines = settings.keys.sorted().compactMap { key in settings[key].map { "\(key)=\($0)" } }
        if lines.isEmpty {
            try? FileManager.default.removeItem(at: envURL)
        } else {
            try (lines.joined(separator: "\n") + "\n").write(to: envURL, atomically: true, encoding: .utf8)
        }
        let saveSetup = includesSaves ? """
        PORTABLE_SAVE_ROOT="$SCRIPT_DIR/SaveData/\(titleID)"
        SAVE_DEVICE=$(/bin/df -P "$PORTABLE_SAVE_ROOT" 2>/dev/null | /usr/bin/awk 'END {print $1}' || true)
        SAVE_FILESYSTEM=$(/usr/sbin/diskutil info "$SAVE_DEVICE" 2>/dev/null | /usr/bin/awk -F': *' '/Type \\(Bundle\\)/ {print $2; exit}' || true)
        if [ "$SAVE_FILESYSTEM" = "apfs" ]; then
          SAVE_ROOT="$PORTABLE_SAVE_ROOT"
        else
          SAVE_ROOT="$HOME/Library/Application Support/nxnative/\(titleID)"
        fi
        if [ "$SAVE_ROOT" != "$PORTABLE_SAVE_ROOT" ] && [ -d "$PORTABLE_SAVE_ROOT/save" ]; then
          if [ ! -d "$SAVE_ROOT/save" ]; then
            /bin/mkdir -p "$SAVE_ROOT"
            /usr/bin/ditto "$PORTABLE_SAVE_ROOT/save" "$SAVE_ROOT/save"
          elif ! /usr/bin/find "$SAVE_ROOT/save" -type f ! -name '._*' ! -name '.DS_Store' -print -quit | /usr/bin/grep -q .; then
            /usr/bin/ditto "$PORTABLE_SAVE_ROOT/save/." "$SAVE_ROOT/save"
          fi
          for name in env.txt pso_user.tsv; do
            if [ ! -e "$SAVE_ROOT/$name" ] && [ -f "$PORTABLE_SAVE_ROOT/$name" ]; then
              /bin/mkdir -p "$SAVE_ROOT"
              /bin/cp -p "$PORTABLE_SAVE_ROOT/$name" "$SAVE_ROOT/$name"
            fi
          done
        fi
        /bin/mkdir -p "$SAVE_ROOT/save" "$SAVE_ROOT/temp"
        export DM_ROOT="$SAVE_ROOT"
        export DM_SAVE="$SAVE_ROOT/save"
        export DM_TEMP="$SAVE_ROOT/temp"
        export DM_PSO_USER="$SAVE_ROOT/pso_user.tsv"
        export DMTitleID="\(titleID)"
        """ : ""
        let backgroundLaunch = includesSaves ? """
        nohup /bin/bash -c '
          set -e
          APP_PATH="$1"
          LOG_FILE="$2"
          PORTABLE_SAVE_ROOT="$3"
          SAVE_ROOT="$4"
          SCRIPT_DIR="$5"
          if /usr/bin/open -W -a "$APP_PATH" >> "$LOG_FILE" 2>&1; then
            :
          else
            status=$?
            printf "LaunchServices failed with status %s; save sync was skipped.\\n" "$status" >> "$LOG_FILE"
            exit "$status"
          fi
          if [ "$SAVE_ROOT" = "$PORTABLE_SAVE_ROOT" ]; then
            printf "Using the exported APFS save folder directly.\\n" >> "$LOG_FILE"
          elif [ -d "$SAVE_ROOT/save" ]; then
            BACKUP_ROOT="$SCRIPT_DIR/SaveData/.nxmanager-save-backup/\(titleID)"
            if [ -d "$PORTABLE_SAVE_ROOT/save" ] && [ ! -d "$BACKUP_ROOT/save" ]; then
              /bin/mkdir -p "$BACKUP_ROOT"
              /usr/bin/ditto "$PORTABLE_SAVE_ROOT/save" "$BACKUP_ROOT/save"
              for name in env.txt pso_user.tsv; do
                if [ -f "$PORTABLE_SAVE_ROOT/$name" ] && [ ! -e "$BACKUP_ROOT/$name" ]; then
                  /bin/cp -p "$PORTABLE_SAVE_ROOT/$name" "$BACKUP_ROOT/$name"
                fi
              done
            fi
            /bin/mkdir -p "$PORTABLE_SAVE_ROOT/save"
            /usr/bin/ditto "$SAVE_ROOT/save/." "$PORTABLE_SAVE_ROOT/save"
            for name in env.txt pso_user.tsv; do
              if [ -f "$SAVE_ROOT/$name" ]; then
                /bin/cp -p "$SAVE_ROOT/$name" "$PORTABLE_SAVE_ROOT/$name"
              fi
            done
            printf "Saved APFS data back to the export folder.\\n" >> "$LOG_FILE"
          fi
        ' _ "$APP_PATH" "$LOG_FILE" "$PORTABLE_SAVE_ROOT" "$SAVE_ROOT" "$SCRIPT_DIR" >> "$LOG_FILE" 2>&1 </dev/null &
        OPEN_PID=$!
        printf 'LaunchServices request started in background (PID %s). Active saves use %s.\\n' "$OPEN_PID" "$SAVE_ROOT" >> "$LOG_FILE"
        """ : """
        nohup /usr/bin/open -a "$APP_PATH" >> "$LOG_FILE" 2>&1 </dev/null &
        OPEN_PID=$!
        printf 'LaunchServices request started in background (PID %s). macOS may still be verifying the app.\\n' "$OPEN_PID" >> "$LOG_FILE"
        """
        let quotedAppName = "'" + appName.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let script = """
        #!/bin/bash
        set -e
        SCRIPT_DIR="$(cd -- "$(dirname -- "$0")/../../.." && pwd)"
        APP_BASENAME=\(quotedAppName)
        APP_PATH="$SCRIPT_DIR/Apps/$APP_BASENAME.app"
        if [ ! -d "$APP_PATH" ]; then
          APP_PATH=""
          for candidate in "$SCRIPT_DIR"/Apps/*.app; do
            if [ -d "$candidate" ]; then APP_PATH="$candidate"; break; fi
          done
        fi
        if [ -z "$APP_PATH" ]; then echo "No game app found under $SCRIPT_DIR/Apps"; exit 1; fi
        GAME_EXECUTABLE="$APP_PATH/Contents/MacOS/nxnative"
        LOG_FILE="$SCRIPT_DIR/Launch Game.log"
        if [ ! -x "$GAME_EXECUTABLE" ]; then
          printf 'Game executable is missing or not executable: %s\\n' "$GAME_EXECUTABLE" >> "$LOG_FILE"
          /usr/bin/osascript -e 'display alert "NXManager could not start this game" message "See Launch Game.log in the transfer folder."' >/dev/null 2>&1 || true
          exit 1
        fi
        \(saveSetup)
        CONFIG_FILE="$SCRIPT_DIR/Controller.env"
        if [ -f "$CONFIG_FILE" ]; then
          while IFS='=' read -r key value; do
            case "$key" in
              DM_ROOT|DM_SAVE|DM_TEMP|DM_PSO_USER|DMTitleID) continue ;;
              DM_[A-Z0-9_]*) export "$key=$value" ;;
            esac
          done < "$CONFIG_FILE"
        fi
        printf 'Requesting LaunchServices to open %s\\n' "$APP_PATH" >> "$LOG_FILE"
        \(backgroundLaunch)
        /usr/bin/osascript -e 'display notification "The game is starting. See Launch Game.log if it fails." with title "NXManager"' >/dev/null 2>&1 || true
        """
        let finalApp = root.appendingPathComponent("Launch Game.app", isDirectory: true)
        let temporaryApp = root.appendingPathComponent(".Launch Game-\(UUID().uuidString).app", isDirectory: true)
        do {
            let contents = temporaryApp.appendingPathComponent("Contents", isDirectory: true)
            let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
            let resources = temporaryApp.appendingPathComponent("Contents/Resources", isDirectory: true)
            try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
            let scriptURL = resources.appendingPathComponent("launch.sh")
            try (script + "\n").write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

            let appExecutable = macOS.appendingPathComponent("Launch Game")
            let appScript = """
            #!/bin/bash
            SCRIPT_DIR="$(cd -- "$(dirname -- "$0")/../Resources" && pwd)"
            exec "$SCRIPT_DIR/launch.sh" >/dev/null 2>&1
            """
            try (appScript + "\n").write(to: appExecutable, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: appExecutable.path)

            let info: [String: Any] = [
                "CFBundleExecutable": "Launch Game",
                "CFBundleIdentifier": "app.nxmanager.transfer-launcher.\(titleID.lowercased())",
                "CFBundleName": "Launch Game",
                "CFBundleDisplayName": "Launch Game",
                "CFBundlePackageType": "APPL",
                "LSUIElement": true
            ]
            let infoURL = contents.appendingPathComponent("Info.plist")
            let infoData = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            try infoData.write(to: infoURL, options: .atomic)

            if FileManager.default.fileExists(atPath: finalApp.path) { try FileManager.default.removeItem(at: finalApp) }
            try FileManager.default.moveItem(at: temporaryApp, to: finalApp)
            try? FileManager.default.removeItem(at: root.appendingPathComponent("Launch Game.command"))
        } catch {
            try? FileManager.default.removeItem(at: temporaryApp)
            throw transferError("The background game launcher could not be created: \(error.localizedDescription)")
        }
    }

    nonisolated private static func prepareTransferredApp(in appURL: URL) throws {
        // Keep the copied app's existing signature intact. Export settings are
        // supplied by the adjacent Controller.env through Launch Game.app.
        try removeAppleDoubleMetadata(in: appURL)
        let (verifyStatus, verifyOutput) = try runCodeSign(["--verify", "--strict", "--verbose=4", appURL.path])
        guard verifyStatus != 0 else { return }

        // A previous NXManager build could add env.txt after the app was signed.
        // Repair only that known, narrowly scoped ad-hoc signature mismatch.
        let expectedAddedFile = "file added: \(appURL.path)/Contents/Resources/dm/env.txt"
        let reportedIssues = verifyOutput.components(separatedBy: .newlines).filter {
            $0.hasPrefix("file added:") || $0.hasPrefix("file modified:") || $0.hasPrefix("file missing:")
        }
        guard reportedIssues == [expectedAddedFile] else {
            throw transferError("The game app's signature does not match its contents, and NXManager could not safely repair it: \(verifyOutput.trimmingCharacters(in: .whitespacesAndNewlines))")
        }

        let (detailStatus, detailOutput) = try runCodeSign(["-dv", "--verbose=2", appURL.path])
        guard detailStatus == 0, detailOutput.contains("Signature=adhoc") else {
            throw transferError("The game app's signature is not ad-hoc, so NXManager left it unchanged.")
        }
        let (signStatus, signOutput) = try runCodeSign(["--force", "--sign", "-", appURL.path])
        guard signStatus == 0 else {
            throw transferError("The copied game app could not be re-signed: \(signOutput.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        let (finalStatus, finalOutput) = try runCodeSign(["--verify", "--strict", "--verbose=2", appURL.path])
        guard finalStatus == 0 else {
            throw transferError("The copied game app still fails signature verification: \(finalOutput.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    nonisolated private static func runCodeSign(_ arguments: [String]) throws -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    nonisolated private static func removeAppleDoubleMetadata(in appURL: URL) throws {
        let fileManager = FileManager.default
        let bundleRootMetadata = try fileManager.contentsOfDirectory(at: appURL, includingPropertiesForKeys: nil)
            .filter { item in
                let name = item.lastPathComponent
                return name.hasPrefix("._") || [".DS_Store", ".localized", "Icon\r"].contains(name)
            }
        for item in bundleRootMetadata { try fileManager.removeItem(at: item) }

        let enumerator = fileManager.enumerator(at: appURL, includingPropertiesForKeys: nil, options: [])
        var sidecars: [URL] = []
        while let item = enumerator?.nextObject() as? URL {
            if item.lastPathComponent.hasPrefix("._") { sidecars.append(item) }
        }
        for item in sidecars.sorted(by: { $0.path.count > $1.path.count }) {
            if fileManager.fileExists(atPath: item.path) { try fileManager.removeItem(at: item) }
        }
    }

    nonisolated private static func prepareExportedApp(in appURL: URL, displayName: String,
                                                       settings: [String: String]) throws {
        var requiresSignature = false
        let infoURL = appURL.appendingPathComponent("Contents/Info.plist")
        if let data = try? Data(contentsOf: infoURL),
           let plistObject = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
           var info = plistObject as? [String: Any] {
            if info["CFBundleName"] as? String != displayName || info["CFBundleDisplayName"] as? String != displayName {
                info["CFBundleName"] = displayName
                info["CFBundleDisplayName"] = displayName
                let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                try plist.write(to: infoURL, options: .atomic)
                requiresSignature = true
            }
        }
        let envURL = appURL.appendingPathComponent("Contents/Resources/dm/env.txt")
        let current = NXNativeHIDConfiguration.read(envURL)
        if !settings.isEmpty && !settings.allSatisfy({ current[$0.key] == $0.value }) {
            try FileManager.default.createDirectory(at: envURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let oldLines = (try? String(contentsOf: envURL, encoding: .utf8))?.components(separatedBy: .newlines) ?? []
            var output: [String] = []
            var written = Set<String>()
            for line in oldLines {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                let key = trimmed.hasPrefix("#") ? nil : trimmed.split(separator: "=", maxSplits: 1).first.map(String.init)?.trimmingCharacters(in: .whitespaces)
                guard let key, let value = settings[key] else { output.append(line); continue }
                guard written.insert(key).inserted else { continue }
                output.append("\(key)=\(value)")
            }
            for key in settings.keys.sorted() where !written.contains(key) {
                if let value = settings[key] { output.append("\(key)=\(value)") }
            }
            let text = output.joined(separator: "\n").trimmingCharacters(in: .newlines)
            try (text.isEmpty ? "" : text + "\n").write(to: envURL, atomically: true, encoding: .utf8)
            requiresSignature = true
        }
        guard requiresSignature else { return }

        // Filesystems such as exFAT represent macOS metadata as AppleDouble
        // sidecars (for example, `Contents/.__CodeSignature`). Remove these
        // before signing, while retaining signatures on embedded code.
        try removeAppleDoubleMetadata(in: appURL)

        let signer = Process()
        signer.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        // Only the outer app bundle changed (Info.plist and dm/env.txt). Keep
        // signatures on embedded code intact; --deep can try to sign unrelated
        // files in third-party app bundles and fail with errSecCSUnsealedAppRoot.
        signer.arguments = ["--force", "--sign", "-", appURL.path]
        let outputPipe = Pipe()
        signer.standardOutput = outputPipe
        signer.standardError = outputPipe
        try signer.run()
        signer.waitUntilExit()
        guard signer.terminationStatus == 0 else {
            let message = String(decoding: outputPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            throw transferError("The exported app's bundled settings could not be signed: \(message.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    nonisolated private static func transferRoot(containing appURL: URL) -> URL? {
        var folder = appURL.deletingLastPathComponent()
        while folder.pathComponents.count > 1 {
            if FileManager.default.fileExists(atPath: folder.appendingPathComponent("nxmanager-transfer.json").path) {
                return folder
            }
            folder = folder.deletingLastPathComponent()
        }
        return nil
    }

    nonisolated private static func transferURL(_ relativePath: String, inside folder: URL) throws -> URL {
        guard !relativePath.hasPrefix("/"), !relativePath.split(separator: "/").contains("..") else {
            throw transferError("The transfer manifest contains an invalid relative path.")
        }
        let url = folder.appendingPathComponent(relativePath).standardizedFileURL
        guard url.path.hasPrefix(folder.standardizedFileURL.path + "/") else {
            throw transferError("The transfer manifest contains an invalid relative path.")
        }
        return url
    }

    nonisolated private static func transferError(_ message: String) -> NSError {
        NSError(domain: "NXManager.Transfer", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    func setCover(for gameID: String, from sourceURL: URL) {
        guard buildGameID != gameID else {
            alertMessage = "The cover cannot be changed while this game is building."
            return
        }
        do {
            let folder = support.appendingPathComponent("Data/Covers", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let destination = folder.appendingPathComponent("\(gameID)-poster.\(sourceURL.pathExtension.lowercased())")
            if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
            try FileManager.default.copyItem(at: sourceURL, to: destination)
            if let index = games.firstIndex(where: { $0.id == gameID }) {
                games[index].coverPath = destination.path
                games[index].blurCustomCover = true
                saveLibrary()
            }
        } catch {
            alertMessage = "The cover image could not be saved: \(error.localizedDescription)"
        }
    }

    func setCustomCoverBlur(for gameID: String, enabled: Bool) {
        guard buildGameID != gameID,
              let index = games.firstIndex(where: { $0.id == gameID }),
              games[index].isCustomLibraryCover else {
            return
        }
        games[index].blurCustomCover = enabled
        saveLibrary()
    }

    func resetBuildIcon(for gameID: String) {
        guard let index = games.firstIndex(where: { $0.id == gameID }) else { return }
        games[index].buildIconPath = nil
        saveLibrary()
    }

    func rebuildFromSourceIcon(_ game: Game) {
        guard let index = games.firstIndex(where: { $0.id == game.id }) else { return }
        games[index].buildIconPath = nil
        saveLibrary()
        let refreshedGame = games[index]
        guard refreshedGame.usesNUPContainer else {
            build(refreshedGame)
            return
        }
        sourceIconFallbackPending.insert(game.id)
        guard NXTitleID.normalize(refreshedGame.titleID) != nil else {
            build(refreshedGame)
            return
        }
        ensureNUPFallbackIcon(for: game.id) { [weak self] artworkFound in
            guard let self, let latestGame = self.games.first(where: { $0.id == game.id }) else { return }
            if !artworkFound {
                self.sourceIconFallbackPending.remove(game.id)
                self.alertMessage = "This NUP has no built-in icon and no online artwork was found. The rebuild will use NXNative’s blank icon; choose a custom app icon if you want one."
            }
            self.build(latestGame)
        }
    }

    func setBuildIcon(for gameID: String, from sourceURL: URL) {
        guard ["png", "jpg", "jpeg"].contains(sourceURL.pathExtension.lowercased()),
              let image = NSImage(contentsOf: sourceURL), image.isValid else {
            alertMessage = "Choose a valid PNG or JPEG image for the game app icon."
            return
        }
        do {
            let folder = support.appendingPathComponent("Data/Covers", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let destination = folder.appendingPathComponent("\(gameID)-custom-build-icon.\(sourceURL.pathExtension.lowercased())")
            if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
            try FileManager.default.copyItem(at: sourceURL, to: destination)
            guard let index = games.firstIndex(where: { $0.id == gameID }) else { return }
            games[index].buildIconPath = destination.path
            saveLibrary()
        } catch {
            alertMessage = "The app icon could not be saved: \(error.localizedDescription)"
        }
    }

    func renameGame(_ gameID: String, to name: String) {
        let cleanedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard buildGameID != gameID,
              !cleanedName.isEmpty,
              let index = games.firstIndex(where: { $0.id == gameID }) else { return }
        games[index].name = cleanedName
        games.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        saveLibrary()
    }

    func removeGame(_ game: Game) {
        games.removeAll { $0.id == game.id }
        if selectedGameID == game.id { selectedGameID = nil }
        let folder = support.appendingPathComponent("Data/PackageLinks/\(game.id)")
        try? FileManager.default.removeItem(at: folder)
        saveLibrary()
    }

    func fullDeletionSummary(for game: Game) -> String {
        "This permanently deletes this game’s save and settings, imported package files, compiled Mac apps, and its NXManager build, package-link, cover, and artwork data. Files shared with another game in your library are kept. Any locations NXManager cannot access will be reported after deletion."
    }

    func deleteGameCompletely(_ game: Game) {
        guard buildGameID != game.id else {
            alertMessage = "Wait for this game’s build to finish before deleting it."
            return
        }
        guard games.contains(where: { $0.id == game.id }) else { return }

        let otherGames = games.filter { $0.id != game.id }
        let sharedPackagePaths = Set(otherGames.flatMap(\.packages).map { Self.normalizedPath($0.path) })
        let sharedAppPaths = Set(otherGames.flatMap(\.allCompiledApps).map { Self.normalizedPath($0.path) })
        let sharedArtworkPaths = Set(otherGames.flatMap { [$0.coverPath, $0.apiCoverPath, $0.bannerPath].compactMap { $0 } }
            .map { Self.normalizedPath($0) })
        var targets: [String: URL] = [:]
        var sharedResourceCount = 0

        func add(_ url: URL) {
            targets[Self.normalizedPath(url.path)] = url
        }

        func addArtwork(_ url: URL) {
            if sharedArtworkPaths.contains(Self.normalizedPath(url.path)) { sharedResourceCount += 1 }
            else { add(url) }
        }

        for package in game.packages {
            let key = Self.normalizedPath(package.path)
            if sharedPackagePaths.contains(key) { sharedResourceCount += 1 }
            else { add(URL(fileURLWithPath: package.path)) }
        }
        for app in game.allCompiledApps {
            let key = Self.normalizedPath(app.path)
            if sharedAppPaths.contains(key) { sharedResourceCount += 1 }
            else { add(app.fileURL) }
        }

        if let links = managedGameFolder("PackageLinks", gameID: game.id) { add(links) }
        if let builds = managedGameFolder("Builds", gameID: game.id) { add(builds) }

        let coverDirectory = support.appendingPathComponent("Data/Covers", isDirectory: true)
        if let coverPath = game.coverPath, Self.isDirectChild(coverPath, of: coverDirectory) {
            addArtwork(URL(fileURLWithPath: coverPath))
        }
        let artworkDirectory = support.appendingPathComponent("Data/Artwork", isDirectory: true)
        if let apiCoverPath = game.apiCoverPath, Self.isDirectChild(apiCoverPath, of: artworkDirectory) {
            addArtwork(URL(fileURLWithPath: apiCoverPath))
        }
        if let bannerPath = game.bannerPath, Self.isDirectChild(bannerPath, of: artworkDirectory) {
            addArtwork(URL(fileURLWithPath: bannerPath))
        }
        if Self.isSafePathComponent(game.id),
           let files = try? FileManager.default.contentsOfDirectory(at: coverDirectory, includingPropertiesForKeys: nil) {
            for file in files where ["-poster.", "-icon.", "-build-icon."].contains(where: { file.lastPathComponent.hasPrefix(game.id + $0) }) {
                addArtwork(file)
            }
        }

        if let titleID = game.titleID?.uppercased(), Self.isValidTitleID(titleID),
           !otherGames.contains(where: { $0.titleID?.uppercased() == titleID }) {
            let home = FileManager.default.homeDirectoryForCurrentUser
            add(home.appendingPathComponent("Library/Application Support/nxnative/\(titleID)", isDirectory: true))
            add(home.appendingPathComponent("Library/Logs/nxnative/\(titleID).log"))
            add(artworkDirectory.appendingPathComponent("\(titleID)-banner.jpg"))
        }

        let manager = FileManager.default
        var removedCount = 0
        var failures: [String] = []
        for url in targets.values {
            guard manager.fileExists(atPath: url.path) else { continue }
            do {
                try manager.removeItem(at: url)
                removedCount += 1
            } catch {
                failures.append("\(url.path): \(error.localizedDescription)")
            }
        }

        games.removeAll { $0.id == game.id }
        if selectedGameID == game.id { selectedGameID = nil }
        let librarySaved = saveLibrary()

        var report = librarySaved
            ? "\(game.name) was removed from the library. \(removedCount) file or folder location(s) deleted."
            : "Game data cleanup ran, but NXManager could not save the updated library. The game may still appear after a restart."
        if sharedResourceCount > 0 {
            report += " \(sharedResourceCount) shared package or app reference(s) were kept."
        }
        if !failures.isEmpty {
            report += " Some locations could not be deleted:\n" + failures.joined(separator: "\n")
        }
        alertMessage = report
    }

    private func managedGameFolder(_ category: String, gameID: String) -> URL? {
        guard Self.isSafePathComponent(gameID), ["PackageLinks", "Builds"].contains(category) else { return nil }
        return support.appendingPathComponent("Data/\(category)/\(gameID)", isDirectory: true)
    }

    private static func normalizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    private static func isDirectChild(_ path: String?, of directory: URL) -> Bool {
        guard let path else { return false }
        return URL(fileURLWithPath: path).standardizedFileURL.deletingLastPathComponent().path
            == directory.standardizedFileURL.path
    }

    private static func isSafePathComponent(_ value: String) -> Bool {
        value.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil
    }

    private static func isValidTitleID(_ value: String) -> Bool {
        value.range(of: #"^[0-9A-F]{16}$"#, options: .regularExpression) != nil
    }

    func refreshEngineStatus() {
        let script = URL(fileURLWithPath: enginePath).appendingPathComponent("scripts/build_ipa_from_nsp.py")
        engineMessage = FileManager.default.fileExists(atPath: script.path) ? "NXNative engine detected" : "NXNative engine not found"
    }

    func installOrUpdateEngine() {
        guard !engineBusy else { return }
        engineBusy = true
        engineMessage = "Preparing NXNative…"
        let directory = URL(fileURLWithPath: (enginePath as NSString).expandingTildeInPath)
        Task {
            do {
                try FileManager.default.createDirectory(at: directory.deletingLastPathComponent(), withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: directory.appendingPathComponent(".git").path) {
                    _ = try await Self.run("/usr/bin/git", ["-C", directory.path, "pull", "--ff-only"])
                } else {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    _ = try await Self.run("/usr/bin/git", ["clone", "--depth", "1", "https://github.com/seedds/nxnative.git", directory.path])
                }
                engineMessage = "NXNative engine detected"
            } catch {
                engineMessage = "Installation stopped"
                alertMessage = error.localizedDescription
            }
            engineBusy = false
            refreshEngineStatus()
        }
    }

    func build(_ game: Game) {
        guard buildGameID == nil else { sourceIconFallbackPending.remove(game.id); return }
        guard game.hasBasePackage else { sourceIconFallbackPending.remove(game.id); alertMessage = "Add the base game package before starting a build."; return }
        guard game.usesNUPContainer || validKeys else { sourceIconFallbackPending.remove(game.id); alertMessage = "Choose a readable prod.keys file in Settings."; selectedSection = .settings; return }
        let script = URL(fileURLWithPath: (enginePath as NSString).expandingTildeInPath).appendingPathComponent("scripts/build_ipa_from_nsp.py")
        guard FileManager.default.fileExists(atPath: script.path) else { sourceIconFallbackPending.remove(game.id); alertMessage = "Install NXNative in Settings before building."; selectedSection = .settings; return }

        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (environment["PATH"] ?? "")
        guard let python = (["/opt/homebrew/bin/python3", "/usr/local/bin/python3"]
            + (environment["PATH"] ?? "").split(separator: ":").map { String($0) + "/python3" })
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            markBuildUnavailable(game, reason: "Python 3.12 or later was not found. Install Python 3.12+ and try again.")
            return
        }
        let versionResult = runCommand(python, arguments: ["--version"])
        let versionRegex = try? NSRegularExpression(pattern: "Python (\\d+)\\.(\\d+)")
        let versionRange = NSRange(versionResult.output.startIndex..., in: versionResult.output)
        let versionMatch = versionRegex?.firstMatch(in: versionResult.output, range: versionRange)
        let versionNumbers = versionMatch.flatMap { match -> (Int, Int)? in
            guard let majorRange = Range(match.range(at: 1), in: versionResult.output),
                  let minorRange = Range(match.range(at: 2), in: versionResult.output),
                  let major = Int(versionResult.output[majorRange]),
                  let minor = Int(versionResult.output[minorRange]) else { return nil }
            return (major, minor)
        }
        guard versionResult.status == 0, let versionNumbers,
              versionNumbers.0 > 3 || (versionNumbers.0 == 3 && versionNumbers.1 >= 12) else {
            let detected = versionResult.output.isEmpty ? "No usable Python 3 installation was found." : "Detected: \(versionResult.output.trimmingCharacters(in: .whitespacesAndNewlines))."
            markBuildUnavailable(game, reason: "NXNative requires Python 3.12 or later. \(detected)")
            return
        }

        // Older libraries did not distinguish apps built by NXManager from
        // apps imported by the user. A successful build log identifies the
        // previous managed output without claiming imported apps as ours.
        if let index = games.firstIndex(where: { $0.id == game.id }),
           games[index].managedBuildAppPath == nil,
           games[index].lastBuildStatus == "success",
           games[index].lastBuildLog != nil,
           let previousBuild = games[index].builtAppPath {
            games[index].managedBuildAppPath = previousBuild
        }

        buildGameID = game.id
        buildHasStarted = false
        buildMessage = "Checking NXNative Python dependencies…"
        buildLog = [buildMessage]
        buildFraction = nil
        cancelRequested = false
        if let index = games.firstIndex(where: { $0.id == game.id }) {
            games[index].lastBuildStatus = nil
            games[index].lastBuildMessage = nil
            games[index].lastBuildLog = nil
            saveLibrary()
        }

        Task {
            do {
                let managedPython = try await prepareBuildPython(basePython: python)
                guard buildGameID == game.id else { return }
                if cancelRequested {
                    let message = "Build cancelled before NXNative started."
                    buildGameID = nil
                    buildHasStarted = false
                    buildMessage = message
                    buildLog.append(message)
                    sourceIconFallbackPending.remove(game.id)
                    if let index = games.firstIndex(where: { $0.id == game.id }) {
                        games[index].lastBuildStatus = "cancelled"
                        games[index].lastBuildMessage = message
                        games[index].lastBuildLog = buildLog
                        saveLibrary()
                    }
                    return
                }
                startBuild(self.games.first(where: { $0.id == game.id }) ?? game, python: managedPython)
            } catch {
                buildGameID = nil
                buildHasStarted = false
                markBuildUnavailable(game, reason: "Could not prepare NXNative's Python dependencies: \(error.localizedDescription)")
            }
        }
    }

    private func removePreviousManagedBuild(for game: Game, occupying output: URL) throws {
        guard let index = games.firstIndex(where: { $0.id == game.id }) else {
            throw NSError(domain: "NXManager", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "The game is no longer in the library."])
        }
        let fileManager = FileManager.default
        let outputPath = output.standardizedFileURL.path
        let previousPath = games[index].managedBuildAppPath.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        let outputExists = fileManager.fileExists(atPath: outputPath)
        if outputExists && previousPath != outputPath {
            throw NSError(domain: "NXManager", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "An app already exists at \(outputPath) and is not recorded as this game’s previous NXManager build. Move it or choose another output folder."])
        }
        if let previousPath, fileManager.fileExists(atPath: previousPath) {
            let shared = games.enumerated().contains { otherIndex, otherGame in
                otherIndex != index && otherGame.allCompiledApps.contains {
                    URL(fileURLWithPath: $0.path).standardizedFileURL.path == previousPath
                }
            }
            guard !shared else {
                throw NSError(domain: "NXManager", code: 5,
                              userInfo: [NSLocalizedDescriptionKey: "The previous build is also linked to another game in the library and cannot be replaced safely."])
            }
            try fileManager.removeItem(atPath: previousPath)
        }
        if let previousPath {
            games[index].compiledApps.removeAll {
                URL(fileURLWithPath: $0.path).standardizedFileURL.path == previousPath
            }
            if games[index].builtAppPath.map({ URL(fileURLWithPath: $0).standardizedFileURL.path }) == previousPath {
                games[index].builtAppPath = nil
            }
        }
        games[index].managedBuildAppPath = nil
        guard saveLibrary() else {
            throw NSError(domain: "NXManager", code: 6,
                          userInfo: [NSLocalizedDescriptionKey: "NXManager could not save the library after removing the previous build."])
        }
    }

    private func prepareBuildPython(basePython: String) async throws -> String {
        let environment = support.appendingPathComponent("Engine/PythonEnvironment", isDirectory: true)
        let managedPython = environment.appendingPathComponent("bin/python3").path
        try FileManager.default.createDirectory(at: environment.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.isExecutableFile(atPath: managedPython) {
            buildMessage = "Creating an isolated Python environment…"
            _ = try await Self.run(basePython, ["-m", "venv", environment.path])
        }

        let importCheck = "import lz4.block, capstone, fontTools, nsz, zbic; import sys; sys.version_info < (3, 14) and __import__('backports.zstd')"
        let check = try await Self.runResult(managedPython, ["-c", importCheck])
        guard check.status != 0 else { return managedPython }

        buildMessage = "Installing NXNative Python dependencies…"
        let packages = ["lz4", "capstone>=5,<6", "fonttools", "nsz", "zbic",
                        "backports.zstd; python_version < '3.14'"]
        _ = try await Self.run(managedPython,
                               ["-m", "pip", "install", "--disable-pip-version-check"] + packages)
        return managedPython
    }

    private func startBuild(_ game: Game, python: String) {
        let script = URL(fileURLWithPath: (enginePath as NSString).expandingTildeInPath)
            .appendingPathComponent("scripts/build_ipa_from_nsp.py")
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (environment["PATH"] ?? "")
        let packageDirectory = support.appendingPathComponent("Data/PackageLinks/\(game.id)")
        let workDirectory = support.appendingPathComponent("Data/Builds/\(game.id)")
        let outputDirectory = URL(fileURLWithPath: (outputPath as NSString).expandingTildeInPath, isDirectory: true)
        let appName = game.name.replacingOccurrences(of: "/", with: "-")
        let output = outputDirectory.appendingPathComponent("\(appName).app", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
            try removePreviousManagedBuild(for: game, occupying: output)
        } catch {
            buildGameID = nil
            buildHasStarted = false
            markBuildUnavailable(game, reason: "Could not replace the previous NXManager build: \(error.localizedDescription)")
            return
        }
        buildMessage = "Starting build…"
        buildLog = []
        buildProducedGameIcon = false
        var args = [script.path, packageDirectory.path]
        if !game.usesNUPContainer { args += ["-k", (keysPath as NSString).expandingTildeInPath] }
        if let iconPath = game.buildIconPath,
           FileManager.default.isReadableFile(atPath: iconPath) {
            args += ["--icon", iconPath]
        }
        if game.usesNUPContainer,
           let fallbackIcon = game.apiCoverPath,
           FileManager.default.isReadableFile(atPath: fallbackIcon) {
            args += ["--fallback-icon", fallbackIcon]
        }
        args += ["--app-name", game.name, "--platform", "mac-app", "--progress", "json", "--work-dir", workDirectory.path, "-o", output.path]
        do {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: python)
            process.arguments = args
            process.currentDirectoryURL = URL(fileURLWithPath: (enginePath as NSString).expandingTildeInPath)
            environment["PYTHONUNBUFFERED"] = "1"
            process.environment = environment
            let outputPipe = Pipe()
            process.standardOutput = outputPipe
            process.standardError = outputPipe
            outputBuffer = ""
            outputPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
                Task { @MainActor in self?.consumeBuildOutput(text) }
            }
            process.terminationHandler = { [weak self] task in
                outputPipe.fileHandleForReading.readabilityHandler = nil
                let remaining = outputPipe.fileHandleForReading.readDataToEndOfFile()
                Task { @MainActor in
                    guard let self else { return }
                    if let text = String(data: remaining, encoding: .utf8), !text.isEmpty {
                        self.consumeBuildOutput(text)
                    }
                    self.flushBuildOutput()

                    let result = self.buildResult(exitCode: task.terminationStatus, output: output)
                    if let index = self.games.firstIndex(where: { $0.id == game.id }) {
                        if result.status == "success" {
                            if let bundle = Bundle(url: output),
                               let titleID = NXTitleID.normalize(bundle.object(forInfoDictionaryKey: "DMTitleID") as? String) {
                                self.games[index].titleID = titleID
                            }
                            let otherApps = self.games[index].allCompiledApps.filter { $0.fileURL.standardizedFileURL != output.standardizedFileURL }
                            self.games[index].builtAppPath = output.path
                            self.games[index].managedBuildAppPath = output.path
                            self.games[index].compiledApps = [CompiledApp(path: output.path)] + otherApps
                            let cover = workDirectory.appendingPathComponent("icon.jpg")
                            if self.games[index].coverPath == nil, FileManager.default.fileExists(atPath: cover.path) {
                                self.saveBuildIcon(at: cover, for: game.id)
                            }
                        }
                        self.games[index].lastBuildStatus = result.status
                        self.games[index].lastBuildMessage = result.message
                        self.games[index].lastBuildLog = Array(self.buildLog.suffix(160))
                    }
                    let shouldRetryNUPWithArtwork = result.status == "success"
                        && game.usesNUPContainer
                        && self.sourceIconFallbackPending.contains(game.id)
                        && !self.buildProducedGameIcon
                    self.buildMessage = result.message
                    self.buildLog.append(result.message)
                    if let index = self.games.firstIndex(where: { $0.id == game.id }) {
                        self.games[index].lastBuildLog = Array(self.buildLog.suffix(160))
                    }
                    self.buildGameID = nil
                    self.buildHasStarted = false
                    self.process = nil
                    self.saveLibrary()
                    if result.status == "success" {
                        if shouldRetryNUPWithArtwork {
                            self.ensureNUPFallbackIcon(for: game.id) { [weak self] artworkFound in
                                guard let self else { return }
                                self.sourceIconFallbackPending.remove(game.id)
                                guard artworkFound, let latestGame = self.games.first(where: { $0.id == game.id }) else {
                                    self.alertMessage = "The NUP contains no icon and no matching online artwork was found. Use a custom icon if you do not want a blank app icon."
                                    return
                                }
                                self.build(latestGame)
                            }
                        } else {
                            self.sourceIconFallbackPending.remove(game.id)
                            if game.usesNUPContainer {
                                self.ensureNUPFallbackIcon(for: game.id)
                            }
                        }
                    } else {
                        self.sourceIconFallbackPending.remove(game.id)
                    }
                }
            }
            try process.run()
            self.process = process
            self.buildHasStarted = true
            if let index = games.firstIndex(where: { $0.id == game.id }) {
                games[index].lastBuildStatus = "building"
                games[index].lastBuildMessage = "NXNative build started."
                games[index].lastBuildLog = []
                saveLibrary()
            }
        } catch {
            buildGameID = nil
            buildHasStarted = false
            sourceIconFallbackPending.remove(game.id)
            markBuildUnavailable(game, reason: "Could not start NXNative: \(error.localizedDescription)")
        }
    }

    func cancelBuild() {
        cancelRequested = true
        buildMessage = "Stopping build…"
        guard let process, process.isRunning else { return }
        process.terminate()
        Task { @MainActor [weak self, weak process] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard let self, let process, self.process === process,
                  self.cancelRequested, process.isRunning else { return }
            _ = Darwin.kill(process.processIdentifier, SIGKILL)
        }
    }

    func savePlaybackSettings(_ settings: [String: String], for gameID: String) -> Bool {
        guard let index = games.firstIndex(where: { $0.id == gameID }) else { return false }
        let previous = games[index].playbackSettings
        guard settings != previous else { return true }
        games[index].playbackSettings = settings
        guard saveLibrary() else {
            games[index].playbackSettings = previous
            return false
        }
        return true
    }

    func inheritedPlaybackSettings(for app: CompiledApp, game: Game, manifest: GamePlaybackSettings) -> [String: String] {
        let preferences = Bundle(url: app.fileURL)?.bundleIdentifier.flatMap(UserDefaults.init(suiteName:))
        var values = manifest.settings.reduce(into: [String: String]()) { result, setting in
            result[setting.id] = preferences?.object(forKey: "launcher.\(setting.id)") as? String
        }
        let bundled = app.fileURL.appendingPathComponent("Contents/Resources/dm/env.txt")
        values.merge(NXNativeHIDConfiguration.read(bundled)) { _, newer in newer }
        if let titleID = NXTitleID.normalize(game.titleID) {
            let transferRoot = Self.transferRoot(containing: app.fileURL)
            let saveRoot = game.portableSavePath.map {
                Self.normalizedSaveRoot(URL(fileURLWithPath: $0, isDirectory: true), titleID: titleID)
            }
            values.merge(Self.controllerSettings(titleID: titleID, saveRoot: saveRoot, transferRoot: transferRoot)) { _, newer in newer }
        }
        return manifest.effectiveValues(from: values)
    }

    private func playbackEnvironment(for app: CompiledApp, game: Game? = nil) -> [String: String] {
        var environment = GamePlaybackSettings.load(from: app)?.overrides(from: game?.playbackSettings ?? [:]) ?? [:]
        environment["DM_LAUNCHER"] = "0"
        return environment
    }

    func launch(_ game: Game) {
        guard let app = CompiledAppSelection.firstExisting(in: game.allCompiledApps) else {
            alertMessage = "No built game app could be found for \(game.name). Rebuild the game or add its compiled app again."
            return
        }
        launch(app)
    }

    func launch(_ app: CompiledApp) {
        guard FileManager.default.fileExists(atPath: app.fileURL.path) else {
            alertMessage = "The built game app no longer exists at \(app.fileURL.path). Rebuild the game or add its compiled app again."
            return
        }
        guard let game = games.first(where: { $0.allCompiledApps.contains(where: { $0.id == app.id || $0.path == app.path }) }) else {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.environment = playbackEnvironment(for: app)
            openGameApp(at: app.fileURL, configuration: configuration, gameName: app.name)
            return
        }
        guard let titleID = NXTitleID.normalize(game.titleID) else {
            alertMessage = "This game has no valid Title ID for its controller settings and save folder."
            return
        }
        let bundleIdentifier = Bundle(url: app.fileURL)?.bundleIdentifier
            ?? "org.nxnative.\(titleID.lowercased())"
        guard beginGameLaunch(bundleIdentifier: bundleIdentifier, gameName: game.name) else { return }
        let playback = playbackEnvironment(for: app, game: game)
        guard game.portableSavePath != nil else {
            if let transferRoot = Self.transferRoot(containing: app.fileURL) {
                let settings = Self.controllerSettings(titleID: titleID, saveRoot: nil, transferRoot: transferRoot)
                try? Self.writeTransferLauncher(in: transferRoot, titleID: titleID, includesSaves: false,
                                                appName: game.name.replacingOccurrences(of: "/", with: "-"), settings: settings)
                try? Self.prepareExportedApp(in: app.fileURL, displayName: game.name, settings: settings)
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.environment = settings.merging(playback) { _, selected in selected }
                openGameApp(at: app.fileURL, configuration: configuration, gameName: game.name,
                            reservedBundleIdentifier: bundleIdentifier)
            } else {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.environment = playback
                openGameApp(at: app.fileURL, configuration: configuration, gameName: game.name,
                            reservedBundleIdentifier: bundleIdentifier)
            }
            return
        }
        do {
            let saveRoot = try effectiveSaveRoot(for: game, titleID: titleID)
            try FileManager.default.createDirectory(at: saveRoot, withIntermediateDirectories: true)
            let configuration = NSWorkspace.OpenConfiguration()
            let transferRoot = Self.transferRoot(containing: app.fileURL)
            let controllerSettings = Self.controllerSettings(titleID: titleID, saveRoot: saveRoot, transferRoot: transferRoot)
            if let transferRoot {
                try? Self.writeTransferLauncher(in: transferRoot, titleID: titleID, includesSaves: true,
                                                appName: game.name.replacingOccurrences(of: "/", with: "-"),
                                                settings: controllerSettings)
            }
            try? Self.prepareExportedApp(in: app.fileURL, displayName: game.name, settings: controllerSettings)
            configuration.environment = [
                "DM_ROOT": saveRoot.path,
                "DM_SAVE": saveRoot.appendingPathComponent("save", isDirectory: true).path,
                "DM_TEMP": saveRoot.appendingPathComponent("temp", isDirectory: true).path,
                "DM_PSO_USER": saveRoot.appendingPathComponent("pso_user.tsv").path,
                "DMTitleID": titleID
            ].merging(controllerSettings) { _, controllerValue in controllerValue }
                .merging(playback) { _, selected in selected }
            openGameApp(at: app.fileURL, configuration: configuration, gameName: game.name,
                        reservedBundleIdentifier: bundleIdentifier)
        } catch {
            launchingGameBundleIdentifiers.remove(bundleIdentifier)
            alertMessage = "The transferred save folder could not be opened: \(error.localizedDescription)"
        }
    }

    private func beginGameLaunch(bundleIdentifier: String, gameName: String) -> Bool {
        if NSWorkspace.shared.runningApplications.contains(where: {
            $0.bundleIdentifier == bundleIdentifier && !$0.isTerminated
        }) {
            alertMessage = "\(gameName) is already running. Quit the game before launching it again."
            return false
        }
        guard launchingGameBundleIdentifiers.insert(bundleIdentifier).inserted else {
            alertMessage = "\(gameName) is already starting. Wait for it to open before trying again."
            return false
        }
        return true
    }

    private func openGameApp(at url: URL, configuration: NSWorkspace.OpenConfiguration, gameName: String,
                             reservedBundleIdentifier: String? = nil) {
        let bundleIdentifier = reservedBundleIdentifier ?? Bundle(url: url)?.bundleIdentifier
        if let bundleIdentifier,
           !launchingGameBundleIdentifiers.contains(bundleIdentifier),
           !beginGameLaunch(bundleIdentifier: bundleIdentifier, gameName: gameName) {
            return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { [weak self] _, error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let bundleIdentifier { self.launchingGameBundleIdentifiers.remove(bundleIdentifier) }
                if let error {
                    self.alertMessage = "macOS could not open \(url.lastPathComponent): \(error.localizedDescription)"
                }
            }
        }
    }

    func openOutputFolder() {
        let url = URL(fileURLWithPath: (outputPath as NSString).expandingTildeInPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        NSWorkspace.shared.open(url)
    }

    private func consumeBuildOutput(_ text: String) {
        outputBuffer += text
        while let newline = outputBuffer.firstIndex(of: "\n") {
            let line = String(outputBuffer[..<newline])
            outputBuffer.removeSubrange(...newline)
            guard let data = line.data(using: .utf8), let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                if !line.isEmpty { buildLog.append(line) }
                continue
            }
            switch event["ev"] as? String {
            case "stage": buildMessage = event["name"] as? String ?? "Building…"
            case "progress":
                buildMessage = event["name"] as? String ?? "Building…"
                buildFraction = event["frac"] as? Double
            case "say": if let message = event["msg"] as? String { buildLog.append(message) }
            case "game":
                if let name = event["name"] as? String { buildMessage = "Preparing \(name)…" }
                if let iconPath = event["icon"] as? String {
                    let iconURL = URL(fileURLWithPath: (iconPath as NSString).expandingTildeInPath)
                    if FileManager.default.isReadableFile(atPath: iconURL.path) { buildProducedGameIcon = true }
                    saveBuildIcon(at: iconURL, for: buildGameID)
                }
            default: break
            }
        }
    }

    private func flushBuildOutput() {
        let finalLine = outputBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        outputBuffer = ""
        guard !finalLine.isEmpty else { return }
        if let data = finalLine.data(using: .utf8),
           let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let message = event["msg"] as? String {
            buildLog.append(message)
        } else {
            buildLog.append(finalLine)
        }
    }

    private func saveBuildIcon(at sourceURL: URL, for gameID: String?) {
        guard let gameID, FileManager.default.fileExists(atPath: sourceURL.path),
              let image = NSImage(contentsOf: sourceURL),
              let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]),
              let index = games.firstIndex(where: { $0.id == gameID }),
              games[index].coverPath == nil else { return }
        let folder = support.appendingPathComponent("Data/Covers", isDirectory: true)
        let destination = folder.appendingPathComponent("\(gameID)-build-icon.png")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try png.write(to: destination, options: .atomic)
            games[index].coverPath = destination.path
            saveLibrary()
        } catch {
            buildLog.append("Could not save the game icon: \(error.localizedDescription)")
        }
    }

    private func buildResult(exitCode: Int32, output: URL) -> (status: String, message: String) {
        if cancelRequested { return ("cancelled", "Build cancelled. No app was created.") }
        if exitCode == 0, FileManager.default.fileExists(atPath: output.path) {
            return ("success", "Build complete. The Mac app is ready to play.")
        }
        if exitCode == 0 {
            return ("failed", "NXNative exited successfully, but the expected app was not found at \(output.path).")
        }
        if let errorLine = buildLog.reversed().first(where: { $0.contains("[RED]") }) {
            return ("failed", errorLine.replacingOccurrences(of: "[RED]", with: "Build failed:").trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return ("failed", "Build failed with exit code \(exitCode). Review the build log below for details.")
    }

    private func markBuildUnavailable(_ game: Game, reason: String) {
        sourceIconFallbackPending.remove(game.id)
        buildMessage = reason
        buildLog = [reason]
        if let index = games.firstIndex(where: { $0.id == game.id }) {
            games[index].lastBuildStatus = "failed"
            games[index].lastBuildMessage = reason
            games[index].lastBuildLog = [reason]
            saveLibrary()
        }
    }

    private func runCommand(_ executable: String, arguments: [String]) -> (status: Int32, output: String) {
        let command = Process()
        command.executableURL = URL(fileURLWithPath: executable)
        command.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (environment["PATH"] ?? "")
        command.environment = environment
        let pipe = Pipe()
        command.standardOutput = pipe
        command.standardError = pipe
        do {
            try command.run()
            command.waitUntilExit()
            let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (command.terminationStatus, output)
        } catch {
            return (127, error.localizedDescription)
        }
    }

    private func packageInfo(_ url: URL) -> (titleID: String?, version: String?, role: String, name: String) {
        let name = url.deletingPathExtension().lastPathComponent
        let idRegex = try? NSRegularExpression(pattern: "\\[([0-9A-Fa-f]{16})\\]")
        let range = NSRange(name.startIndex..., in: name)
        let idMatch = idRegex?.firstMatch(in: name, range: range)
        let titleID = idMatch.flatMap { Range($0.range(at: 1), in: name).map { String(name[$0]).uppercased() } }
        let versionRegex = try? NSRegularExpression(pattern: "\\[v(\\d+)\\]", options: [.caseInsensitive])
        let versionMatch = versionRegex?.firstMatch(in: name, range: range)
        let version = versionMatch.flatMap { Range($0.range(at: 1), in: name).map { "v\(name[$0])" } }
        let role = versionMatch == nil ? "unknown" : (version?.lowercased() == "v0" ? "base" : "update")
        let cleaned = name.replacingOccurrences(of: "\\s*\\[[^]]+\\]", with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " _-"))
        return (titleID, version, role, cleaned.isEmpty ? name : cleaned)
    }

    private func stablePackageID(_ url: URL) -> String {
        // Stable, filesystem-safe ID for formats whose title ID is stored inside the container.
        let source = url.standardizedFileURL.path.utf8
        var hash: UInt64 = 14695981039346656037
        for byte in source { hash = (hash ^ UInt64(byte)) &* 1099511628211 }
        return "nup-\(String(hash, radix: 16))"
    }

    private func baseTitleID(_ id: String?) -> String? {
        guard let id, let value = UInt64(id, radix: 16) else { return id }
        return String(format: "%016llX", value >= 0x800 ? value - 0x800 : value)
    }

    private func saveAppIcon(at appURL: URL, identifier: String) -> URL? {
        let image = NSWorkspace.shared.icon(forFile: appURL.path)
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { return nil }
        let folder = support.appendingPathComponent("Data/Covers", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let destination = folder.appendingPathComponent("\(identifier)-icon.png")
            try png.write(to: destination, options: .atomic)
            return destination
        } catch { return nil }
    }

    private static func run(_ executable: String, _ arguments: [String]) async throws -> String {
        let result = try await runResult(executable, arguments)
        guard result.status == 0 else {
            throw NSError(domain: "NXManager", code: Int(result.status),
                          userInfo: [NSLocalizedDescriptionKey: result.output.isEmpty ? "The command failed." : result.output])
        }
        return result.output
    }

    private static func runResult(_ executable: String, _ arguments: [String]) async throws -> (status: Int32, output: String) {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            let logURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("nxmanager-command-\(UUID().uuidString).log")
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
            let logHandle = try? FileHandle(forWritingTo: logURL)
            process.standardOutput = logHandle ?? FileHandle.nullDevice
            process.standardError = logHandle ?? FileHandle.nullDevice
            process.terminationHandler = { task in
                try? logHandle?.close()
                let output = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
                try? FileManager.default.removeItem(at: logURL)
                continuation.resume(returning: (task.terminationStatus, output))
            }
            do { try process.run() } catch {
                try? logHandle?.close()
                try? FileManager.default.removeItem(at: logURL)
                continuation.resume(throwing: error)
            }
        }
    }
}

private extension JSONEncoder {
    static var pretty: JSONEncoder { let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; return encoder }
}
