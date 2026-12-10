import SwiftUI

struct GamePlaybackView: View {
    @EnvironmentObject private var model: AppModel
    let game: Game
    @Binding var draft: [String: String]
    let onDone: () -> Void
    @State private var selectedAppID: UUID?
    @State private var manifest: GamePlaybackSettings?
    @State private var inherited: [String: String] = [:]
    @State private var saved = false

    private var availableApps: [CompiledApp] {
        game.allCompiledApps.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    private var selectedApp: CompiledApp? {
        availableApps.first(where: { $0.id == selectedAppID }) ?? availableApps.first
    }

    private var visibleSettings: [GamePlaybackSettings.Setting] {
        guard let manifest else { return [] }
        let values = inherited.merging(manifest.overrides(from: draft)) { _, selected in selected }
        return manifest.settings.filter { $0.isVisible(with: values) }
    }

    private var sections: [String] {
        visibleSettings.reduce(into: []) { sections, setting in
            let name = setting.section ?? "Game"
            if !sections.contains(name) { sections.append(name) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if availableApps.count > 1 {
                Picker("Build", selection: Binding(
                    get: { selectedApp?.id },
                    set: { selectedAppID = $0 }
                )) {
                    ForEach(availableApps) { app in
                        Text(app.version.map { "\(app.name) · \($0)" } ?? app.name).tag(Optional(app.id))
                    }
                }
            }

            if let manifest, !manifest.settings.isEmpty {
                Form {
                    ForEach(sections, id: \.self) { section in
                        Section(section) {
                            ForEach(visibleSettings.filter { ($0.section ?? "Game") == section }) { setting in
                                settingRow(setting)
                            }
                        }
                    }
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
            } else {
                ContentUnavailableView(
                    selectedApp == nil ? "No Available Build" : "No Playback Settings",
                    systemImage: "slider.horizontal.3",
                    description: Text(selectedApp == nil
                        ? "Build this game or locate its existing app in Details."
                        : "This build does not provide a compatible NXNative settings manifest.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            HStack {
                Button("Use NXNative Settings") { draft.removeAll(); saved = false }
                    .disabled(draft.isEmpty)
                    .help("Remove NXManager overrides and use the game’s existing NXNative settings.")
                Spacer()
                if saved { Label("Saved", systemImage: "checkmark").foregroundStyle(.secondary) }
                Button("Done", action: onDone).keyboardShortcut(.cancelAction)
                Button("Save Settings") { save() }.disabled(draft == game.playbackSettings)
                Button(draft == game.playbackSettings ? "Play" : "Save & Play") {
                    guard let selectedApp, save() else { return }
                    model.launch(selectedApp)
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedApp == nil)
            }
        }
        .task(id: selectedApp) {
            manifest = selectedApp.flatMap(GamePlaybackSettings.load)
            if let selectedApp, let manifest {
                inherited = model.inheritedPlaybackSettings(for: selectedApp, game: game, manifest: manifest)
            } else {
                inherited = [:]
            }
        }
    }

    @discardableResult private func save() -> Bool {
        guard model.savePlaybackSettings(draft, for: game.id) else { return false }
        saved = true
        return true
    }

    private func set(_ value: String?, for setting: GamePlaybackSettings.Setting) {
        draft[setting.id] = value
        saved = false
    }

    @ViewBuilder private func settingRow(_ setting: GamePlaybackSettings.Setting) -> some View {
        let inheritedValue = inherited[setting.id] ?? setting.defaultValue
        let override = draft[setting.id].flatMap { setting.accepts($0) ? $0 : nil }
        VStack(alignment: .leading, spacing: 5) {
            if let bounds = setting.bounds {
                let value = Binding(
                    get: { Double(override ?? inheritedValue) ?? bounds.lowerBound },
                    set: { set(String($0), for: setting) }
                )
                LabeledContent(setting.label) {
                    HStack(spacing: 12) {
                        Slider(value: value, in: bounds, step: max(setting.step ?? 0.01, 0.0001)) {
                            Text(setting.label)
                        }
                        .frame(maxWidth: 200)
                        Text(value.wrappedValue.formatted(.percent.precision(.fractionLength(0...1))))
                            .monospacedDigit().frame(minWidth: 54, alignment: .trailing)
                        Button { set(nil, for: setting) } label: { Image(systemName: "arrow.uturn.backward") }
                            .disabled(override == nil)
                            .help("Use NXNative setting")
                    }
                }
            } else {
                Picker(setting.label, selection: Binding(
                    get: { override },
                    set: { set($0, for: setting) }
                )) {
                    let currentLabel = setting.choices.first(where: { $0.value == inheritedValue })?.label ?? inheritedValue
                    Text("Use NXNative setting (\(currentLabel))").tag(nil as String?)
                    ForEach(setting.choices, id: \.value) { choice in
                        Text(choice.label).tag(Optional(choice.value))
                    }
                }
            }
            if let note = setting.note, !note.isEmpty {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
