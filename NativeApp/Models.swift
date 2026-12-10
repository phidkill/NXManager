import Foundation

enum NXTitleID {
    static func normalize(_ value: String?) -> String? {
        guard let value, value.range(of: #"^[0-9A-Fa-f]{16}$"#, options: .regularExpression) != nil else {
            return nil
        }
        return value.uppercased()
    }
}

struct GamePackage: Identifiable, Codable, Hashable {
    var id = UUID()
    var path: String
    var role: String
    var version: String?

    var fileURL: URL { URL(fileURLWithPath: path) }
}

struct CompiledApp: Identifiable, Codable, Hashable {
    var id = UUID()
    var path: String
    var version: String?

    var fileURL: URL { URL(fileURLWithPath: path) }
    var name: String { fileURL.deletingPathExtension().lastPathComponent }
}

enum CompiledAppSelection {
    static func firstExisting(in apps: [CompiledApp],
                              fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> CompiledApp? {
        apps.first { fileExists($0.fileURL.path) }
    }
}

struct Game: Identifiable, Codable, Hashable {
    var id: String
    var titleID: String?
    var name: String
    var packages: [GamePackage]
    var coverPath: String?
    var blurCustomCover: Bool
    var apiCoverPath: String?
    var buildIconPath: String?
    var bannerPath: String?
    var builtAppPath: String?
    var managedBuildAppPath: String?
    var lastBuildStatus: String?
    var lastBuildMessage: String?
    var lastBuildLog: [String]?
    var compiledApps: [CompiledApp]
    var portableSavePath: String?
    var playbackSettings: [String: String]

    init(id: String, titleID: String?, name: String, packages: [GamePackage], coverPath: String? = nil, blurCustomCover: Bool = true, apiCoverPath: String? = nil, buildIconPath: String? = nil, bannerPath: String? = nil,
         builtAppPath: String? = nil, managedBuildAppPath: String? = nil, lastBuildStatus: String? = nil, lastBuildMessage: String? = nil,
         lastBuildLog: [String]? = nil, compiledApps: [CompiledApp] = [], portableSavePath: String? = nil, playbackSettings: [String: String] = [:]) {
        self.id = id
        self.titleID = titleID
        self.name = name
        self.packages = packages
        self.coverPath = coverPath
        self.blurCustomCover = blurCustomCover
        self.apiCoverPath = apiCoverPath
        self.buildIconPath = buildIconPath
        self.bannerPath = bannerPath
        self.builtAppPath = builtAppPath
        self.managedBuildAppPath = managedBuildAppPath
        self.lastBuildStatus = lastBuildStatus
        self.lastBuildMessage = lastBuildMessage
        self.lastBuildLog = lastBuildLog
        self.compiledApps = compiledApps
        self.portableSavePath = portableSavePath
        self.playbackSettings = playbackSettings
        if compiledApps.isEmpty, let builtAppPath {
            self.compiledApps = [CompiledApp(path: builtAppPath)]
        }
    }

    var hasBasePackage: Bool { packages.contains { $0.role == "base" } }
    var isCustomLibraryCover: Bool {
        guard let coverPath else { return false }
        return URL(fileURLWithPath: coverPath).lastPathComponent.contains("-poster.")
    }
    var displayCoverPath: String? {
        let localCover = coverPath.flatMap { FileManager.default.isReadableFile(atPath: $0) ? $0 : nil }
        if let localCover, !Self.isApplicationIcon(at: localCover) { return localCover }
        if let apiCoverPath, FileManager.default.isReadableFile(atPath: apiCoverPath) { return apiCoverPath }
        return localCover
    }

    static func isApplicationIcon(at path: String) -> Bool {
        let name = URL(fileURLWithPath: path).lastPathComponent
        return name.hasSuffix("-icon.png") && !name.hasSuffix("-build-icon.png")
    }
    /// NXNative reads Switch 2 games from a single NUP container and does not need prod.keys.
    var usesNUPContainer: Bool { packages.contains { $0.fileURL.pathExtension.lowercased() == "nup" } }
    var allCompiledApps: [CompiledApp] {
        if !compiledApps.isEmpty { return compiledApps }
        if let builtAppPath { return [CompiledApp(path: builtAppPath)] }
        return []
    }

    private enum CodingKeys: String, CodingKey {
        case id, titleID, name, packages, coverPath, blurCustomCover, apiCoverPath, buildIconPath, bannerPath, builtAppPath, managedBuildAppPath, lastBuildStatus, lastBuildMessage, lastBuildLog, compiledApps, portableSavePath, playbackSettings
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        titleID = try values.decodeIfPresent(String.self, forKey: .titleID)
        name = try values.decode(String.self, forKey: .name)
        packages = try values.decodeIfPresent([GamePackage].self, forKey: .packages) ?? []
        coverPath = try values.decodeIfPresent(String.self, forKey: .coverPath)
        blurCustomCover = try values.decodeIfPresent(Bool.self, forKey: .blurCustomCover) ?? true
        apiCoverPath = try values.decodeIfPresent(String.self, forKey: .apiCoverPath)
        buildIconPath = try values.decodeIfPresent(String.self, forKey: .buildIconPath)
        bannerPath = try values.decodeIfPresent(String.self, forKey: .bannerPath)
        builtAppPath = try values.decodeIfPresent(String.self, forKey: .builtAppPath)
        managedBuildAppPath = try values.decodeIfPresent(String.self, forKey: .managedBuildAppPath)
        lastBuildStatus = try values.decodeIfPresent(String.self, forKey: .lastBuildStatus)
        lastBuildMessage = try values.decodeIfPresent(String.self, forKey: .lastBuildMessage)
        lastBuildLog = try values.decodeIfPresent([String].self, forKey: .lastBuildLog)
        compiledApps = try values.decodeIfPresent([CompiledApp].self, forKey: .compiledApps) ?? []
        portableSavePath = try values.decodeIfPresent(String.self, forKey: .portableSavePath)
        playbackSettings = try values.decodeIfPresent([String: String].self, forKey: .playbackSettings) ?? [:]
        if compiledApps.isEmpty, let builtAppPath {
            compiledApps = [CompiledApp(path: builtAppPath)]
        }
    }
}

struct LibraryData: Codable {
    var games: [Game] = []
}

enum AppSection: Hashable {
    case library
    case importing
    case controller
    case settings
    case transfers
}

struct NXManagerTransfer: Codable {
    var formatVersion = 1
    var game: Game
}

struct GamePlaybackSettings: Decodable {
    let schema: Int
    let settings: [Setting]

    struct Setting: Decodable, Identifiable {
        let env: String
        let kind: String
        let section: String?
        let label: String
        let note: String?
        let defaultValue: String
        let options: [[String]]?
        let on: String?
        let off: String?
        let min: Double?
        let max: Double?
        let step: Double?
        let needs: String?

        var id: String { env }

        enum CodingKeys: String, CodingKey {
            case env, kind, section, label, note, defaultValue = "default", options, on, off, min, max, step, needs
        }

        var choices: [(value: String, label: String)] {
            if kind == "toggle" { return [(off ?? "0", "Off"), (on ?? "1", "On")] }
            return (options ?? []).compactMap { $0.count >= 2 ? ($0[0], $0[1]) : nil }
        }

        var bounds: ClosedRange<Double>? {
            guard kind == "range", let min, let max, min.isFinite, max.isFinite, min < max else { return nil }
            return min...max
        }

        func accepts(_ value: String) -> Bool {
            switch kind {
            case "toggle", "choice": return choices.contains { $0.value == value }
            case "range": return Double(value).map { bounds?.contains($0) == true } ?? false
            default: return false
            }
        }

        var isSupported: Bool {
            env.range(of: #"^DM_[A-Z0-9_]+$"#, options: .regularExpression) != nil
                && !["DM_LAUNCHER", "DM_ROOT", "DM_SAVE", "DM_TEMP", "DM_PSO_USER", "DM_ROMFS"].contains(env)
                && accepts(defaultValue)
        }

        func isVisible(with values: [String: String]) -> Bool {
            guard let needs else { return true }
            let parts = needs.split(separator: "=", maxSplits: 1)
            guard parts.count == 2 else { return true }
            return values[String(parts[0])].map { $0 == String(parts[1]) } ?? true
        }
    }

    static func load(from app: CompiledApp) -> GamePlaybackSettings? {
        let url = app.fileURL.appendingPathComponent("Contents/Resources/dm/launcher.json")
        guard let data = try? Data(contentsOf: url),
              let manifest = try? JSONDecoder().decode(Self.self, from: data),
              manifest.schema == 1 else { return nil }
        var seen: Set<String> = []
        let settings = manifest.settings.filter { $0.isSupported && seen.insert($0.id).inserted }
        return Self(schema: manifest.schema, settings: settings)
    }

    func overrides(from saved: [String: String]) -> [String: String] {
        settings.reduce(into: [:]) { result, setting in
            if let value = saved[setting.id], setting.accepts(value) { result[setting.id] = value }
        }
    }

    func effectiveValues(from saved: [String: String]) -> [String: String] {
        var values = settings.reduce(into: [String: String]()) { $0[$1.id] = $1.defaultValue }
        values.merge(overrides(from: saved)) { _, chosen in chosen }
        return values
    }
}
