import AppKit
import Combine
import GameController
import IOKit.hid
import SwiftUI
import UniformTypeIdentifiers

private enum NXPalette {
    static let ember = Color(red: 0.83, green: 0.34, blue: 0.20)
    static let midnight = Color(red: 0.11, green: 0.16, blue: 0.22)
    static let plum = Color(red: 0.31, green: 0.20, blue: 0.31)
    static let leaf = Color(red: 0.19, green: 0.32, blue: 0.28)
}

@MainActor private final class ContentViewModel: ObservableObject {
    @Published var search = ""
    @Published var showGame: Game?
    @Published var carouselIndex = 0
    @Published var showSetupWizard = false
    @Published var consoleMode = false
    @Published var gamePendingFullDeletion: Game?
}

@MainActor private final class ImportFormState: ObservableObject {
    @Published var baseURL: URL?
    @Published var updateURL: URL?
    @Published var name = ""
    @Published var folderURL: URL?
}

@MainActor private final class DropZoneState: ObservableObject {
    @Published var isTargeted = false
}

@MainActor private final class ControllerNavigationState: ObservableObject {
    private struct Item {
        let id: String
        let order: Int
        let row: Int
        let column: Int
        let action: () -> Void

        var navigationEntry: ControllerNavigationEntry {
            ControllerNavigationEntry(id: id, order: order, row: row, column: column)
        }
    }

    @Published private(set) var focusedID: String?
    @Published var enabled = false
    private var items: [String: Item] = [:]

    func register(id: String, order: Int, row: Int, column: Int, action: @escaping () -> Void) {
        items[id] = Item(id: id, order: order, row: row, column: column, action: action)
        if focusedID == nil { focusedID = orderedItems.first?.id }
    }

    func unregister(id: String) {
        guard items[id] != nil else { return }
        items[id] = nil
        if focusedID == id { focusedID = orderedItems.first?.id }
    }

    func focus(_ id: String) { focusedID = id }

    func isFocused(_ id: String) -> Bool { enabled && focusedID == id && items[id] != nil }

    func move(_ delta: Int) {
        focusedID = ControllerNavigationGrid.destination(currentID: focusedID, direction: delta,
                                                         entries: orderedItems.map(\.navigationEntry))
    }

    func activate() {
        let entries = orderedItems
        guard let id = ControllerNavigationGrid.focusedID(currentID: focusedID,
                                                           entries: entries.map(\.navigationEntry)) else { return }
        focusedID = id
        items[id]?.action()
    }

    private var orderedItems: [Item] {
        items.values.sorted {
            if $0.row != $1.row { return $0.row < $1.row }
            if $0.column != $1.column { return $0.column < $1.column }
            return $0.order < $1.order
        }
    }
}

private struct ControllerNavigableModifier: ViewModifier {
    @EnvironmentObject private var navigation: ControllerNavigationState
    let id: String
    let order: Int
    let revision: String
    let row: Int
    let column: Int
    let cornerRadius: CGFloat
    let enabled: Bool
    let action: () -> Void

    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(navigation.isFocused(id) ? Color.orange : Color.clear, lineWidth: 2.5)
                    .allowsHitTesting(false)
            }
            .simultaneousGesture(TapGesture().onEnded { if enabled { navigation.focus(id) } })
            .onAppear(perform: updateRegistration)
            .onChange(of: revision) { _, _ in updateRegistration() }
            .onChange(of: row) { _, _ in updateRegistration() }
            .onChange(of: column) { _, _ in updateRegistration() }
            .onChange(of: enabled) { _, _ in updateRegistration() }
            .onDisappear { navigation.unregister(id: id) }
    }

    private func updateRegistration() {
        if enabled { navigation.register(id: id, order: order, row: row, column: column, action: action) }
        else { navigation.unregister(id: id) }
    }
}

private extension View {
    func controllerNavigable(id: String, order: Int,
                             revision: String = "",
                             row: Int = 0, column: Int = 0,
                             cornerRadius: CGFloat = 8, enabled: Bool = true,
                             action: @escaping () -> Void) -> some View {
        modifier(ControllerNavigableModifier(id: id, order: order, revision: revision,
                                             row: row, column: column, cornerRadius: cornerRadius, enabled: enabled, action: action))
    }
}

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var local = ContentViewModel()
    @StateObject private var console = ConsoleInputState()
    @StateObject private var controllerNavigation = ControllerNavigationState()
    @AppStorage("sidebarVisible") private var sidebarVisible = true
    @AppStorage("didCompleteSetup") private var didCompleteSetup = false
    @FocusState private var librarySearchFocused: Bool

    private var canHandleControllerInput: Bool {
        local.consoleMode && scenePhase == .active && NSApp.isActive
    }

    private var filteredGames: [Game] {
        let query = local.search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return model.games }
        return model.games.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || ($0.titleID?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    private var preferredColorScheme: ColorScheme? {
        switch model.appearance {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                HStack(alignment: .top, spacing: 0) {
                    if !local.consoleMode {
                        Color.clear.frame(width: sidebarVisible ? 220 : 0, height: geometry.size.height)
                    }
                    Group {
                        if local.consoleMode {
                            consoleLibraryView
                        } else {
                            switch model.selectedSection ?? .library {
                            case .library: libraryView
                            case .importing: ImportView()
                            case .transfers: TransfersView()
                            case .controller: ControllerView()
                            case .settings: SettingsView()
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)

                if !local.consoleMode {
                    sidebarContent(height: geometry.size.height)
                        .frame(width: sidebarVisible ? 220 : 0, height: geometry.size.height, alignment: .topLeading)
                        .clipped()
                        .allowsHitTesting(sidebarVisible)
                        .zIndex(1)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
        }
        // Animate the sidebar's width inside the fixed window. NavigationSplitView
        // can resize the native split view itself while restoring its sidebar.
        .toolbar {
            if !local.consoleMode {
                ToolbarItem(placement: .navigation) {
                    Button {
                        sidebarVisible.toggle()
                    } label: {
                        Image(systemName: "sidebar.left")
                    }
                    .help(sidebarVisible ? "Hide Sidebar" : "Show Sidebar")
                }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: sidebarVisible)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environmentObject(controllerNavigation)
        .sheet(item: $local.showGame) { game in
            GameDetailView(game: game, showPlayback: local.consoleMode)
                .environmentObject(model)
        }
        .confirmationDialog(
            "Delete \(local.gamePendingFullDeletion?.name ?? "game") and all its data?",
            isPresented: Binding(
                get: { local.gamePendingFullDeletion != nil },
                set: { if !$0 { local.gamePendingFullDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Game and Data", role: .destructive) {
                if let game = local.gamePendingFullDeletion { model.deleteGameCompletely(game) }
                local.gamePendingFullDeletion = nil
            }
            Button("Cancel", role: .cancel) { local.gamePendingFullDeletion = nil }
        } message: {
            Text(local.gamePendingFullDeletion.map { model.fullDeletionSummary(for: $0) } ?? "")
        }
        .sheet(isPresented: Binding(
            get: { local.showSetupWizard && !local.consoleMode },
            set: { if !$0 { local.showSetupWizard = false } }
        )) {
            FirstLaunchSetupView {
                didCompleteSetup = true
                local.showSetupWizard = false
            } onLater: {
                local.showSetupWizard = false
            }
            .environmentObject(model)
        }
        .alert("NXManager", isPresented: Binding(get: { model.alertMessage != nil }, set: { if !$0 { model.alertMessage = nil } })) {
            Button("OK", role: .cancel) { model.alertMessage = nil }
        } message: { Text(model.alertMessage ?? "") }
        .preferredColorScheme(preferredColorScheme)
        .tint(NXPalette.ember)
        .onAppear {
            model.checkSetupRequirements()
            if !didCompleteSetup { local.showSetupWizard = true }
            console.refresh()
        }
        .onChange(of: console.hasController) { _, connected in
            if connected, !local.consoleMode, !local.showSetupWizard, local.showGame == nil,
               didCompleteSetup, (model.selectedSection ?? .library) == .library {
                setConsoleMode(true)
            } else if !connected, local.consoleMode {
                setConsoleMode(false)
            }
        }
        .onChange(of: local.consoleMode) { _, enabled in
            updateControllerInputAvailability()
            if enabled, let game = selectedConsolePlayableGame {
                controllerNavigation.focus("games.card.\(game.id)")
                synchronizeFocusedGame()
            }
        }
        .onChange(of: scenePhase) { _, _ in
            updateControllerInputAvailability()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            updateControllerInputAvailability()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            updateControllerInputAvailability()
        }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            if NSApp.isActive { console.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .GCControllerDidConnect)) { _ in console.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .GCControllerDidDisconnect)) { _ in console.refresh() }
        .onAppear {
            controllerNavigation.enabled = canHandleControllerInput
            console.onMove = { direction in
                guard local.consoleMode, local.showGame == nil else { return }
                controllerNavigation.move(direction)
                synchronizeFocusedGame()
            }
            console.onAccept = {
                guard local.consoleMode, local.showGame == nil else { return }
                controllerNavigation.activate()
            }
            console.onBack = {
                guard local.consoleMode else { return }
                if local.showGame != nil { local.showGame = nil }
                else { setConsoleMode(false) }
            }
            console.setActive(canHandleControllerInput)
        }
    }

    @MainActor private func updateControllerInputAvailability() {
        let canHandleInput = canHandleControllerInput
        console.setActive(canHandleInput)
        controllerNavigation.enabled = canHandleInput
    }

    private var selectedLibraryGame: Game? {
        if let selectedGameID = model.selectedGameID, let game = filteredGames.first(where: { $0.id == selectedGameID }) { return game }
        guard !filteredGames.isEmpty else { return nil }
        return filteredGames[min(local.carouselIndex, filteredGames.count - 1)]
    }

    private var consolePlayableGames: [Game] {
        model.games.filter { game in
            CompiledAppSelection.firstExisting(in: game.allCompiledApps) != nil
        }
    }

    private var selectedConsolePlayableGame: Game? {
        guard !consolePlayableGames.isEmpty else { return nil }
        return consolePlayableGames.first(where: { $0.id == model.selectedGameID }) ?? consolePlayableGames.first
    }

    private func synchronizeFocusedGame() {
        guard let focusedID = controllerNavigation.focusedID,
              focusedID.hasPrefix("games.card.") else { return }
        let gameID = String(focusedID.dropFirst("games.card.".count))
        guard let index = model.games.firstIndex(where: { $0.id == gameID }) else { return }
        model.selectedGameID = gameID
        local.carouselIndex = index
    }

    private func sidebarRow(_ title: String, icon: String, section: AppSection) -> some View {
        let selected = model.selectedSection == section
        return Button { model.selectedSection = section } label: {
            HStack(spacing: 13) {
                Image(systemName: icon).font(.system(size: 15, weight: .semibold)).frame(width: 22)
                Text(title).font(.system(size: 14, weight: .medium))
                Spacer()
            }
            .foregroundStyle(selected ? NXPalette.ember : Color.primary.opacity(0.76))
            .padding(.leading, 15).padding(.trailing, 12).frame(height: 50)
            .background(selected ? NXPalette.ember.opacity(0.11) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain).padding(.horizontal, 10)
    }

    private func sidebarContent(height: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("NXManager")
                .font(.title3.weight(.semibold))
                .padding(.horizontal, 26).padding(.top, 24).padding(.bottom, 22)
            VStack(spacing: 6) {
                sidebarRow("Games", icon: "square.grid.2x2.fill", section: .library)
                sidebarRow("Import", icon: "square.and.arrow.down.fill", section: .importing)
                sidebarRow("Transfer Games", icon: "externaldrive.fill", section: .transfers)
                sidebarRow("Controller", icon: "gamecontroller.fill", section: .controller)
                sidebarRow("Settings", icon: "gearshape.fill", section: .settings)
            }
            Spacer(minLength: 0)
            HStack(spacing: 9) {
                Circle().fill(model.engineReady ? .green : .orange).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.engineReady ? "Engine ready" : "Setup needed").font(.caption.weight(.semibold))
                    Text("NXNative").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 26).padding(.vertical, 18)
        }
        .frame(width: 224, height: height, alignment: .topLeading)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.7))
    }

    private var consoleLibraryView: some View {
        GeometryReader { geometry in
            let playableGames = consolePlayableGames
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("Controller Mode", systemImage: "gamecontroller.fill")
                                .font(.title2.bold())
                            Text("Choose a game to play or adjust its settings.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        HStack(spacing: 8) {
                            Circle().fill(console.hasController ? Color.green : Color.orange)
                                .frame(width: 8, height: 8)
                            Text(console.hasController ? "Controller connected" : "Connect a controller")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .background(Color(nsColor: .windowBackgroundColor), in: Capsule())
                    }
                    HStack(spacing: 12) {
                        controllerModeHint("Move", detail: "Left stick or D-pad", symbol: "dpad")
                        controllerModeHint("Confirm", detail: "A", symbol: "a.circle")
                        controllerModeHint("Back", detail: "B", symbol: "b.circle")
                    }
                    HStack {
                        Button { consoleDetails() } label: { Label("Game Settings", systemImage: "slider.horizontal.3") }
                            .buttonStyle(.bordered)
                            .disabled(playableGames.isEmpty)
                            .controllerNavigable(id: "console.settings", order: 0, row: 0, column: 0,
                                                 enabled: !playableGames.isEmpty, action: consoleDetails)
                        Button { openControllerSettings() } label: { Label("Controller Setup", systemImage: "gamecontroller") }
                            .buttonStyle(.bordered)
                            .controllerNavigable(id: "console.controller", order: 1, row: 0, column: 1,
                                                 action: openControllerSettings)
                        Button { setConsoleMode(false) } label: { Label("Exit Mode", systemImage: "xmark.circle") }
                            .buttonStyle(.bordered)
                            .controllerNavigable(id: "console.exit", order: 2, row: 0, column: 2) { setConsoleMode(false) }
                    }
                    if let issue = console.rawCaptureIssue {
                        Label(issue, systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(20)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.75),
                            in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(.horizontal, 28)
                .padding(.top, 22)
                .padding(.bottom, 8)

                if playableGames.isEmpty {
                    ContentUnavailableView("No built games yet",
                                           systemImage: "gamecontroller",
                                           description: Text("Build a game first. It will appear here when its app is available."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let columns = max(1, Int((geometry.size.width - 80 + 24) / (282 + 24)))
                    let rowCount = (playableGames.count + columns - 1) / columns
                    ScrollViewReader { proxy in
                        ScrollView(.vertical) {
                            VStack(spacing: 24) {
                                ForEach(0..<rowCount, id: \.self) { row in
                                    let start = row * columns
                                    let end = min(start + columns, playableGames.count)
                                    HStack(spacing: 24) {
                                        ForEach(start..<end, id: \.self) { index in
                                            let game = playableGames[index]
                                            GameLibraryTile(game: game, selected: model.selectedGameID == game.id,
                                                            consoleMode: true, navigationOrder: index,
                                                            navigationRow: row + 1, navigationColumn: index - start) {
                                                model.selectedGameID = game.id
                                                local.carouselIndex = model.games.firstIndex(where: { $0.id == game.id }) ?? index
                                                model.launch(game)
                                            }
                                            .id(game.id)
                                        }
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                            }
                            .padding(.horizontal, 40)
                            .padding(.vertical, 24)
                        }
                        .scrollIndicators(.hidden)
                        .onChange(of: controllerNavigation.focusedID) { _, id in
                            guard let id, id.hasPrefix("games.card.") else { return }
                            let gameID = String(id.dropFirst("games.card.".count))
                            withAnimation(.easeInOut(duration: 0.2)) {
                                proxy.scrollTo(gameID, anchor: .center)
                            }
                        }
                        .onAppear {
                            let selected = playableGames.first(where: { $0.id == model.selectedGameID }) ?? playableGames.first
                            if let selected {
                                controllerNavigation.focus("games.card.\(selected.id)")
                                synchronizeFocusedGame()
                                proxy.scrollTo(selected.id, anchor: .center)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func consoleDetails() {
        local.showGame = selectedConsolePlayableGame
    }

    private func openControllerSettings() {
        setConsoleMode(false)
        model.selectedSection = .controller
    }

    private func controllerModeHint(_ title: String, detail: String, symbol: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.accentColor).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 9, weight: .bold)).tracking(0.8).foregroundStyle(.secondary)
                Text(detail).font(.caption.weight(.semibold))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 11).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 11))
    }

    private var libraryView: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Games").font(.largeTitle.weight(.bold))
                    Text("\(model.games.count) games · \(model.games.reduce(0) { $0 + $1.allCompiledApps.count }) built apps")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                Menu {
                    Button("Import Game Files…", systemImage: "folder.badge.plus", action: chooseNewGameFolder)
                    Button("Add Compiled App…", systemImage: "app.badge.plus", action: chooseCompiledApp)
                } label: {
                    Label("Add Game", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .help("Import game files or add an existing Mac app")

                Button { setConsoleMode(!local.consoleMode) } label: {
                    Label("Controller", systemImage: "gamecontroller")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .help(local.consoleMode ? "Exit controller mode" : "Browse with a controller")

                Button { model.openOutputFolder() } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .help("Open Builds Folder")
            }
            .contentShape(Rectangle())
            .allowsHitTesting(true)
            .zIndex(10)

            TextField("Search games", text: $local.search)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 340)
                .focused($librarySearchFocused)

            if model.games.isEmpty {
                ContentUnavailableView {
                    Label("Your library is empty", systemImage: "gamecontroller")
                } description: {
                    Text("Import game files or add a compiled Mac app to get started.")
                } actions: {
                    Menu {
                        Button("Import Game Files…", systemImage: "folder.badge.plus", action: chooseNewGameFolder)
                        Button("Add Compiled App…", systemImage: "app.badge.plus", action: chooseCompiledApp)
                    } label: {
                        Label("Add Game", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if filteredGames.isEmpty {
                ContentUnavailableView.search(text: local.search).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let selected = selectedLibraryGame {
                gameHero(selected)

                HStack(alignment: .firstTextBaseline) {
                    Text("Library").font(.title3.weight(.semibold))
                    Text("\(filteredGames.count)").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    Spacer()
                }

                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 16) {
                            ForEach(Array(filteredGames.enumerated()), id: \.element.id) { index, game in
                                GameLibraryTile(game: game, selected: game.id == selected.id, consoleMode: local.consoleMode,
                                                navigationOrder: 300 + index, navigationRow: 0, navigationColumn: index) {
                                    model.selectedGameID = game.id
                                    local.carouselIndex = index
                                }
                                .id(game.id)
                                .contextMenu {
                                    if !game.allCompiledApps.isEmpty { Button("Play") { model.launch(game) }.disabled(CompiledAppSelection.firstExisting(in: game.allCompiledApps) == nil) }
                                    Button("Game Details…") { local.showGame = game }
                                    Button("Open Save Folder") { model.openSaveFolder(for: game) }.disabled(game.titleID == nil)
                                    Button("Remove from Library", role: .destructive) { model.removeGame(game) }
                                    Button("Delete Game and Data…", role: .destructive) { local.gamePendingFullDeletion = game }
                                        .disabled(model.buildGameID == game.id)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .scrollIndicators(.hidden)
                    .onChange(of: selected.id) { _, id in
                        withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) }
                    }
                    .onChange(of: filteredGames.map(\.id)) { _, ids in
                        local.carouselIndex = min(local.carouselIndex, max(ids.count - 1, 0))
                        if let targetID = selectedLibraryGame?.id ?? ids.first {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                proxy.scrollTo(targetID, anchor: .center)
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
        // Keep the Games header and action buttons at a fixed position while
        // Console Mode changes input handling. Resizing this full-height view
        // made SwiftUI center its content under the title bar on macOS.
        .padding(30)
        .onChange(of: selectedLibraryGame?.id) { _, id in
            model.selectedGameID = id
        }
    }

    private func gameHero(_ game: Game) -> some View {
        let status = GameLibraryStatus(lastBuildStatus: game.lastBuildStatus,
                                       hasCompiledApp: !game.allCompiledApps.isEmpty,
                                       hasBasePackage: game.hasBasePackage)
        let statusTitle: String
        let statusColor: Color
        switch status {
        case .building:
            statusTitle = "Building"
            statusColor = .orange
        case .failed:
            statusTitle = "Build failed"
            statusColor = .red
        case .readyToPlay:
            if CompiledAppSelection.firstExisting(in: game.allCompiledApps) == nil {
                statusTitle = "Game unavailable"
                statusColor = .red
            } else {
                statusTitle = "Ready to play"
                statusColor = .green
            }
        case .readyToBuild:
            statusTitle = "Ready to build"
            statusColor = .secondary
        case .notBuilt:
            statusTitle = "Not built yet"
            statusColor = .secondary
        }

        let appCount = game.allCompiledApps.count
        let detail = appCount > 0
            ? (CompiledAppSelection.firstExisting(in: game.allCompiledApps) == nil
               ? "The game folder is unavailable. Reconnect its drive or import the game again."
               : "\(appCount) Mac app\(appCount == 1 ? "" : "s") in your library.")
            : (game.hasBasePackage ? "Game files are ready to build for Mac." : "Add game files to start a build.")

        let bannerPath = game.bannerPath ?? game.displayCoverPath
        return ZStack(alignment: .leading) {
            GeometryReader { geometry in
                if let bannerPath {
                    AsyncArtwork(path: bannerPath, maxPixelSize: 1400, contentMode: .fill)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                        .overlay(Color(red: 0.08, green: 0.10, blue: 0.14).opacity(0.72))
                } else {
                    LinearGradient(colors: [NXPalette.midnight, NXPalette.plum, NXPalette.leaf],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
            LinearGradient(colors: [.black.opacity(0.22), .black.opacity(0.38), .black.opacity(0.72)],
                           startPoint: .leading, endPoint: .trailing)
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 8) {
                    Circle().fill(statusColor).frame(width: 8, height: 8)
                    Text(statusTitle.uppercased()).font(.caption.weight(.bold)).tracking(1.2)
                }
                Text(game.name).font(.system(size: 30, weight: .bold)).lineLimit(2)
                Text(detail).font(.callout).foregroundStyle(.white.opacity(0.82))
                HStack(spacing: 10) {
                    if !game.allCompiledApps.isEmpty {
                        Button { model.launch(game) } label: { Label("Play", systemImage: "play.fill") }
                            .buttonStyle(.borderedProminent).controlSize(.large).tint(NXPalette.ember)
                            .disabled(CompiledAppSelection.firstExisting(in: game.allCompiledApps) == nil)
                    } else if game.hasBasePackage {
                        Button { local.showGame = game } label: { Label("Build for Mac", systemImage: "hammer") }
                            .buttonStyle(.borderedProminent).controlSize(.large)
                    }
                    Button("Details") { local.showGame = game }
                        .buttonStyle(.bordered).controlSize(.large).tint(.white)
                }
                .padding(.top, 2)
            }
            .padding(24)
            .foregroundStyle(.white)
        }
        .frame(maxWidth: .infinity, minHeight: 236, maxHeight: 236, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white.opacity(0.12)))
        .animation(.easeInOut(duration: 0.2), value: game.id)
    }

    private func chooseCompiledApp() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.applicationBundle]
        if panel.runModal() == .OK, let url = panel.url { model.importCompiledApp(url) }
    }

    private func chooseNewGameFolder() {
        let panel = NSOpenPanel()
        panel.title = "Add a Game Folder"
        panel.message = "Choose a folder containing the game package files."
        panel.prompt = "Add Game"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            model.importGameFolder(url)
        }
    }

    private func setConsoleMode(_ enabled: Bool) {
        guard local.consoleMode != enabled else { return }
        let selectedGame = selectedConsolePlayableGame
        local.consoleMode = enabled
        controllerNavigation.enabled = enabled
        if enabled {
            local.search = ""
            local.showGame = nil
            local.gamePendingFullDeletion = nil
            if let selectedGame {
                model.selectedGameID = selectedGame.id
                controllerNavigation.focus("games.card.\(selectedGame.id)")
            }
        }
        if enabled { console.refresh() }
    }
}

private struct GamePoster: View {
    let game: Game
    let isFocused: Bool
    var posterSize: CGFloat = 238

    private var palette: [Color] {
        let colors: [[Color]] = [
            [Color(red: 0.08, green: 0.20, blue: 0.34), Color(red: 0.20, green: 0.49, blue: 0.65)],
            [Color(red: 0.20, green: 0.17, blue: 0.35), Color(red: 0.49, green: 0.34, blue: 0.61)],
            [Color(red: 0.08, green: 0.29, blue: 0.25), Color(red: 0.23, green: 0.55, blue: 0.39)],
            [Color(red: 0.41, green: 0.20, blue: 0.19), Color(red: 0.70, green: 0.43, blue: 0.25)]
        ]
        return colors[Int(UInt(bitPattern: game.id.hashValue) % UInt(colors.count))]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ZStack(alignment: .bottomLeading) {
                if let path = game.displayCoverPath {
                    CoverArtwork(path: path, size: posterSize)
                } else {
                    LinearGradient(colors: palette, startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "gamecontroller.fill")
                        .font(.system(size: posterSize * 0.22, weight: .light)).foregroundStyle(.white.opacity(0.68))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .center, endPoint: .bottom)
                    Text(game.name).font(.headline.weight(.semibold)).foregroundStyle(.white).lineLimit(3).padding(14)
                }
                if let badge {
                    Label(badge.title, systemImage: badge.symbol)
                        .font(.system(size: max(10, posterSize * 0.043), weight: .bold)).padding(.horizontal, 11).padding(.vertical, 7)
                        .background(.black.opacity(0.68), in: Capsule()).foregroundStyle(.white)
                        .padding(10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            .frame(width: posterSize, height: posterSize)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(isFocused ? Color.accentColor : .clear, lineWidth: 2))
            Text(game.name).font(.system(size: max(17, posterSize * 0.072), weight: .semibold)).lineLimit(1).frame(width: posterSize, alignment: .leading)
            Text(statusDescription)
                .font(.system(size: max(13, posterSize * 0.052))).foregroundStyle(.secondary).lineLimit(1).frame(width: posterSize, alignment: .leading)
        }
        .contentShape(Rectangle())
    }

    private var badge: (title: String, symbol: String)? {
        switch game.lastBuildStatus {
        case "building": return ("BUILDING", "hammer")
        case "failed": return ("BUILD FAILED", "exclamationmark.triangle.fill")
        case "cancelled": return ("CANCELLED", "xmark.circle.fill")
        default:
            if !game.allCompiledApps.isEmpty && CompiledAppSelection.firstExisting(in: game.allCompiledApps) == nil {
                return ("GAME UNAVAILABLE", "exclamationmark.triangle.fill")
            }
            return game.allCompiledApps.isEmpty ? nil : ("READY TO PLAY", "play.fill")
        }
    }

    private var statusDescription: String {
        if game.lastBuildStatus == "building" { return game.lastBuildMessage ?? "Build in progress…" }
        if game.lastBuildStatus == "failed" { return "Build failed · Open Game Details for the log" }
        if game.lastBuildStatus == "cancelled" { return "Build cancelled · Ready to try again" }
        if !game.allCompiledApps.isEmpty && CompiledAppSelection.firstExisting(in: game.allCompiledApps) == nil {
            return "Game unavailable · Its folder or external drive could not be found"
        }
        if !game.allCompiledApps.isEmpty { return "\(game.allCompiledApps.count) compiled Mac app\(game.allCompiledApps.count == 1 ? "" : "s") · Ready to play" }
        if game.hasBasePackage { return "Game files imported · Ready to build" }
        return "No game files imported"
    }
}

@MainActor private final class SetupWizardState: ObservableObject {
    @Published var step = 0
}

struct FirstLaunchSetupView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var state = SetupWizardState()
    let onComplete: () -> Void
    let onLater: () -> Void
    private let stepNames = ["Welcome", "Xcode", "Python", "prod.keys", "NXNative", "Controller", "Ready"]

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack {
                Label("NXManager Setup", systemImage: "gamecontroller.fill").font(.headline)
                Spacer()
                Text("STEP \(state.step + 1) OF \(stepNames.count)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            ProgressView(value: Double(state.step + 1), total: Double(stepNames.count))
            Group {
                switch state.step {
                case 0: welcome
                case 1: xcodeStep
                case 2: pythonStep
                case 3: keysStep
                case 4: engineStep
                case 5: ConsoleControllerSetup { state.step += 1 }
                default: summary
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            HStack {
                Button("Set Up Later", action: onLater).buttonStyle(.plain).foregroundStyle(.secondary)
                    
                Spacer()
                if state.step > 0 {
                    Button("Back") { state.step -= 1 }
                        
                }
                if state.step < stepNames.count - 1 {
                    Button(state.step == 0 ? "Get Started" : state.step == 5 ? "Later" : "Continue") {
                        state.step += 1
                    }.buttonStyle(.borderedProminent)
                        
                } else {
                    Button("Open NXManager", action: onComplete).buttonStyle(.borderedProminent)
                        
                }
            }
        }
        .padding(32).frame(width: 660, height: 540)
        .onAppear {
            model.checkSetupRequirements()
            model.refreshEngineStatus()
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Let’s get your Mac ready.").font(.system(size: 30, weight: .bold))
            Text("This guided setup checks the tools NXNative needs, prepares an isolated Python environment, and helps you choose your prod.keys file.")
                .font(.title3).foregroundStyle(.secondary)
            Label("Your keys and game files stay on this Mac.", systemImage: "lock.shield").padding(.top, 8)
        }
    }

    private var xcodeStep: some View {
        requirementStep(title: "Xcode", detail: "NXNative needs Apple's command line tools and SDK to build native Mac apps.", status: model.xcodeMessage, ready: model.xcodeMessage.contains("detected"), symbol: "hammer") {
            Button("Open Apple Developer Downloads") { NSWorkspace.shared.open(URL(string: "https://developer.apple.com/download/all/")!) }
                
            Button("Check Again") { model.checkSetupRequirements() }
                
        }
    }

    private var pythonStep: some View {
        requirementStep(title: "Python and build modules", detail: "NXManager needs Python 3.12 or later. It installs NXNative modules into its own isolated environment.", status: model.setupBusy ? model.setupMessage : model.pythonMessage, ready: model.pythonReady, symbol: "chevron.left.forwardslash.chevron.right") {
            if model.setupBusy {
                ProgressView().controlSize(.small)
                if let start = model.setupStartedAt {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text("Elapsed \(elapsed(context.date.timeIntervalSince(start)))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            } else {
                Button("Install / Check Python Modules") { model.prepareSetupPython() }.buttonStyle(.borderedProminent).disabled(!model.pythonReady)
                    
                if !model.pythonReady {
                    Button("Get Python 3.12+") { NSWorkspace.shared.open(URL(string: "https://www.python.org/downloads/macos/")!) }
                        
                }
            }
        }
    }

    private var keysStep: some View {
        requirementStep(title: "Your prod.keys", detail: "Choose the keys file dumped from your own Switch. NXManager checks that it is readable.", status: model.validKeys ? "Readable keys file selected" : "Not configured", ready: model.validKeys, symbol: "key") {
            Button("Choose prod.keys…") {
                let panel = NSOpenPanel(); panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
                if panel.runModal() == .OK, let url = panel.url { model.keysPath = url.path }
            }
            
        }
    }

    private var engineStep: some View {
        requirementStep(title: "NXNative", detail: "Download or update the open-source engine used to prepare your game builds.", status: model.engineReady ? "NXNative engine detected" : model.engineMessage, ready: model.engineReady, symbol: "cpu") {
            Button(model.engineReady ? "Update NXNative" : "Download NXNative") { model.installOrUpdateEngine() }.buttonStyle(.borderedProminent).disabled(model.engineBusy)
                
            if model.engineBusy { ProgressView("Downloading engine…") }
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Setup check").font(.system(size: 27, weight: .bold))
            statusRow("Xcode", ready: model.xcodeMessage.contains("detected"), detail: model.xcodeMessage)
            statusRow("Python 3.12+", ready: model.pythonReady, detail: model.pythonMessage)
            statusRow("Python modules", ready: model.setupMessage == "Python dependencies are ready", detail: model.setupMessage)
            statusRow("prod.keys", ready: model.validKeys, detail: model.validKeys ? "Ready" : "Choose it in Settings")
            statusRow("NXNative", ready: model.engineReady, detail: model.engineMessage)
            Text("Missing items can be configured later in Settings.").font(.callout).foregroundStyle(.secondary)
        }
    }

    private func requirementStep<Actions: View>(title: String, detail: String, status: String, ready: Bool, symbol: String, @ViewBuilder actions: () -> Actions) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: symbol).font(.system(size: 32)).foregroundStyle(Color.accentColor)
            Text(title).font(.system(size: 27, weight: .bold))
            Text(detail).font(.body).foregroundStyle(.secondary)
            Label(status, systemImage: ready ? "checkmark.circle.fill" : "exclamationmark.circle")
                .foregroundStyle(ready ? Color.green : Color.orange).padding(.top, 5)
            HStack(spacing: 12, content: actions)
        }
    }

    private func statusRow(_ title: String, ready: Bool, detail: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: ready ? "checkmark.circle.fill" : "minus.circle").foregroundStyle(ready ? Color.green : Color.secondary)
            VStack(alignment: .leading) { Text(title).font(.headline); Text(detail).font(.caption).foregroundStyle(.secondary) }
            Spacer()
        }
    }

    private func elapsed(_ seconds: TimeInterval) -> String {
        let value = max(0, Int(seconds)); return String(format: "%02d:%02d", value / 60, value % 60)
    }
}

private struct NXPageHeader: View {
    let title: String
    let detail: String
    let symbol: String

    var body: some View {
        HStack(spacing: 15) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(NXPalette.ember)
                .frame(width: 46, height: 46)
                .background(NXPalette.ember.opacity(0.12), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.largeTitle.weight(.bold))
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 10)
    }
}

struct ImportView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var form = ImportFormState()

    var body: some View {
        Form {
            Section {
                NXPageHeader(title: "Import", detail: "Bring games into your library", symbol: "square.and.arrow.down")
            }

            Section {
                HStack(spacing: 8) {
                    Text("Build a Game").font(.title3.weight(.semibold))
                    Button { showFolderInfo() } label: { Image(systemName: "info.circle") }
                        .buttonStyle(.plain).help("What to put in the game folder")
                        
                }
                FolderDropZone(folder: form.folderURL, onChoose: chooseGameFolder) { url in
                    importFolder(url)
                }
                Text("Choose a folder with XCI/NSP packages, or a folder containing one Switch 2 NUP file. NUP builds do not need prod.keys.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Label("prod.keys · Switch 1", systemImage: model.validKeys ? "key.fill" : "key")
                    Spacer()
                    Text(model.validKeys ? "Configured" : "Optional for NUP").foregroundStyle(model.validKeys ? .green : .secondary)
                    Button("Settings…") { model.selectedSection = .settings }
                        
                }
            }

            Section("Add a Compiled Mac App") {
                Button { chooseCompiledApp() } label: {
                    Label("Choose an NXNative Game App…", systemImage: "app.dashed")
                }
                
                Text("Only NXNative game apps with a valid 16-character DMTitleID are added. The app is added as soon as you choose it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(Color(nsColor: .windowBackgroundColor))
        .padding(28)
    }

    private func showFolderInfo() {
        let alert = NSAlert()
        alert.messageText = "Prepare a game folder"
        alert.informativeText = "For Switch games, put the base package and optional update/DLC files in one folder. For Switch 2, use a folder containing one .nup file. NXNative reads the NUP metadata and does not need prod.keys for it."
        alert.alertStyle = .informational
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func importFolder(_ url: URL) {
        form.folderURL = url
        if model.importGameFolder(url) { form.folderURL = nil }
    }

    private func chooseGameFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { importFolder(url) }
    }

    private func chooseCompiledApp() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.applicationBundle]
        if panel.runModal() == .OK, let url = panel.url { model.importCompiledApp(url) }
    }

    private func choosePackage(asUpdate: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = ["xci", "nsp", "nsz", "xcz", "nup"].compactMap {
            UTType(filenameExtension: $0, conformingTo: .data)
        }
        if panel.runModal() == .OK, let url = panel.url { receivePackage(url, asUpdate: asUpdate) }
    }

    private func receivePackage(_ url: URL, asUpdate: Bool) {
        guard ["xci", "nsp", "nsz", "xcz", "nup"].contains(url.pathExtension.lowercased()) else {
            model.alertMessage = "Choose an XCI, NSP, NSZ, XCZ, or NUP game package."
            return
        }
        if asUpdate {
            form.updateURL = url
        } else {
            form.baseURL = url
            if form.name.isEmpty { form.name = inferredName(url) }
        }
    }

    private func inferredName(_ url: URL) -> String {
        url.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "\\s*\\[[^]]+\\]", with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " _-"))
    }
}

private struct TransfersView: View {
    @EnvironmentObject private var model: AppModel
    @State private var selectedGameIDs: Set<String> = []
    @State private var exportFolder: URL?
    @State private var importFolder: URL?
    @State private var importApp: URL?
    @State private var importSaveFolder: URL?
    @State private var exportSaves = true
    @State private var importSaves = true

    private var selectedGames: [Game] { model.games.filter { selectedGameIDs.contains($0.id) } }

    var body: some View {
        Form {
            Section {
                NXPageHeader(title: "Transfer Games", detail: "Move games and their saves between folders or drives", symbol: "externaldrive")
            }

            Section("Send games to a folder") {
                if model.games.isEmpty {
                    ContentUnavailableView("No Games", systemImage: "gamecontroller", description: Text("Import games into NXManager first."))
                } else {
                    HStack {
                        Text("Choose games")
                        Spacer()
                        Button("Select All") { selectedGameIDs = Set(model.games.map(\.id)) }
                            .buttonStyle(.borderless)
                        Button("Clear") { selectedGameIDs.removeAll() }
                            .buttonStyle(.borderless)
                    }
                    ForEach(model.games) { game in
                        Toggle(isOn: Binding(
                            get: { selectedGameIDs.contains(game.id) },
                            set: { chosen in
                                if chosen { selectedGameIDs.insert(game.id) }
                                else { selectedGameIDs.remove(game.id) }
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(game.name)
                                Text(game.allCompiledApps.isEmpty ? "Game files only" : "\(game.allCompiledApps.count) compiled app(s)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Toggle("Include saves and game data", isOn: $exportSaves)
                    Text("Each game gets its own folder with the game files, compiled Mac app, and (when selected) its NXNative save data. After transfer, NXManager launches the game using the save folder beside it.")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button(exportFolder.map { "Destination: \($0.path)" } ?? "Choose Destination Folder…", systemImage: "folder") {
                            chooseFolder(title: "Choose where to transfer the games") { exportFolder = $0 }
                        }
                        Spacer()
                        Button("Transfer \(selectedGames.count) Game(s)", systemImage: "arrow.right.doc.on.clipboard") {
                            guard let exportFolder else { return }
                            model.exportGames(selectedGames, to: exportFolder, includeSaves: exportSaves)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(selectedGames.isEmpty || exportFolder == nil || model.transferBusy)
                    }
                    if model.transferBusy {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(model.transferProgressMessage).font(.caption)
                            ProgressView().progressViewStyle(.linear)
                        }
                    }
                }
            }

            Section("Load games from a transfer folder") {
                Text("Choose the game's transfer folder itself (the folder containing nxmanager-transfer.json). NXManager copies its apps, packages, and selected saves into local storage, so the source drive can be disconnected afterward.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Load saves with the games", isOn: $importSaves)
                HStack {
                    Button(importFolder.map { "Transfer: \($0.path)" } ?? "Choose Game Transfer Folder…", systemImage: "folder.badge.plus") {
                        chooseFolder(title: "Choose the game transfer folder itself") { importFolder = $0 }
                    }
                    Spacer()
                    Button("Load Games", systemImage: "square.and.arrow.down") {
                        guard let importFolder else { return }
                        model.importGames(from: importFolder, includeSaves: importSaves)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(importFolder == nil || model.transferBusy)
                }
                if model.transferBusy {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(model.transferProgressMessage).font(.caption)
                        ProgressView().progressViewStyle(.linear)
                    }
                }
            }

            Section("Import a compiled game app") {
                Text("Add an NXNative .app directly to your library. Choose its save folder separately if you want NXManager to launch it with those saves.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button(importApp.map { "App: \($0.lastPathComponent)" } ?? "Choose Game App…", systemImage: "app.badge.checkmark") {
                        let panel = NSOpenPanel()
                        panel.title = "Choose an NXNative game app"
                        panel.allowedContentTypes = [.application]
                        panel.allowsOtherFileTypes = false
                        if panel.runModal() == .OK { importApp = panel.url }
                    }
                    Button(importSaveFolder.map { "Save: \($0.lastPathComponent)" } ?? "Choose Save Folder (Optional)…", systemImage: "folder") {
                        chooseFolder(title: "Choose the game's save folder") { importSaveFolder = $0 }
                    }
                    Spacer()
                    Button("Import App", systemImage: "square.and.arrow.down") {
                        guard let importApp else { return }
                        model.importCompiledApp(importApp, saveFolderURL: importSaveFolder)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(importApp == nil)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(Color(nsColor: .windowBackgroundColor))
        .padding(28)
        .onAppear {
            if selectedGameIDs.isEmpty { selectedGameIDs = Set(model.games.map(\.id)) }
        }
        .confirmationDialog("Remove the original apps and save folders?", isPresented: Binding(
            get: { !model.pendingAppCleanup.isEmpty || !model.pendingSaveCleanup.isEmpty },
            set: { _ in }
        ), titleVisibility: .visible) {
            if !model.pendingAppCleanup.isEmpty && !model.pendingSaveCleanup.isEmpty {
                Button("Move Old Apps and Saves to Trash", role: .destructive) {
                    model.discardPreviousTransferFiles(deleteApps: true, deleteSaves: true)
                }
            }
            if !model.pendingAppCleanup.isEmpty {
                Button("Move Old Apps to Trash", role: .destructive) {
                    model.discardPreviousTransferFiles(deleteApps: true, deleteSaves: false)
                }
            }
            if !model.pendingSaveCleanup.isEmpty {
                Button("Move Old Saves to Trash", role: .destructive) {
                    model.discardPreviousTransferFiles(deleteApps: false, deleteSaves: true)
                }
            }
            Button("Keep Originals", role: .cancel) {
                model.keepPreviousTransferItems()
            }
        } message: {
            Text("The transfer succeeded. NXManager now uses the copied locations.\n\nOriginal apps:\n\(model.pendingAppCleanup.map { $0.path }.joined(separator: "\n"))\n\nOriginal saves:\n\(model.pendingSaveCleanup.map { $0.path }.joined(separator: "\n"))")
        }
    }

    private func chooseFolder(title: String, onChoose: (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = "Choose Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { onChoose(url) }
    }
}

private struct FolderDropZone: View {
    let folder: URL?
    let onChoose: () -> Void
    let onDropFolder: (URL) -> Void
    @StateObject private var state = DropZoneState()

    var body: some View {
        Button(action: onChoose) {
            VStack(spacing: 10) {
                Image(systemName: folder == nil ? "folder.badge.plus" : "checkmark.circle.fill")
                    .font(.system(size: 30)).foregroundStyle(folder == nil ? Color.secondary : Color.green)
                Text(folder?.lastPathComponent ?? "Choose or drop a game folder")
                    .font(.headline).lineLimit(1).truncationMode(.middle)
                Text(state.isTargeted ? "Drop folder to import" : "Game files · optional update · optional DLC")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 146)
            .contentShape(RoundedRectangle(cornerRadius: 12))
            .background(folder == nil ? Color.clear : Color.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(state.isTargeted ? Color.accentColor : Color.secondary.opacity(0.45), style: StrokeStyle(lineWidth: state.isTargeted ? 2 : 1, dash: folder == nil ? [6, 5] : [])))
        }
        .buttonStyle(.plain)
        
        .onDrop(of: [UTType.fileURL], isTargeted: $state.isTargeted) { providers in
            guard let provider = providers.first else { return false }
            provider.loadObject(ofClass: NSURL.self) { item, _ in
                guard let url = item as? URL else { return }
                Task { @MainActor in
                    var isDirectory: ObjCBool = false
                    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { return }
                    onDropFolder(url)
                }
            }
            return true
        }
    }
}

struct ControllerView: View {
    @EnvironmentObject private var model: AppModel
    @StateObject private var state = ControllerListState()
    @State private var selectedGameID = ""
    @State private var selectedHIDControllerID = ""
    @State private var profilePendingDeletion: ControllerMappingProfile?
    @State private var showConsoleSetup = false
    @FocusState private var profileNameFocused: Bool

    private var gamesForMapping: [Game] { model.games.filter { $0.titleID != nil || $0.hasBasePackage } }
    private var selectedGame: Game? { gamesForMapping.first { $0.id == selectedGameID } }
    private var selectedGameTitleID: String? { NXTitleID.normalize(selectedGame?.titleID) }
    private var rawControllers: [ControllerListState.DetectedController] { state.devices.filter { !$0.isGameController } }
    private var selectedHIDControllerName: String? { rawControllers.first { $0.id == selectedHIDControllerID }?.name }

    private func loadSelection() {
        state.loadProfiles()
        guard let game = selectedGame, let titleID = NXTitleID.normalize(game.titleID) else {
            state.selectedTitleID = nil
            state.mapping = [:]
            state.loggingEnabled = false
            state.recentUsages = []
            state.mappingStatus = selectedGame?.usesNUPContainer == true
                ? "Build this Switch 2 game once so NXNative can identify its Title ID. Then you can configure and apply controller profiles for it."
                : "This game does not have a valid Title ID yet."
            return
        }
        state.selectedTitleID = titleID
        state.loadMapping(titleID: titleID)
        state.refreshLog(titleID: titleID, controllerName: selectedHIDControllerName)
    }

    private func profileSourceGameName(_ profile: ControllerMappingProfile) -> String {
        if profile.isConsoleOnly { return "Console Mode" }
        return model.games.first { $0.titleID?.caseInsensitiveCompare(profile.gameTitleID) == .orderedSame }?.name
            ?? profile.gameTitleID
    }

    private func profileLabel(_ profile: ControllerMappingProfile) -> String {
        "\(profile.name) · \(profile.controllerName) · \(profileSourceGameName(profile))"
    }

    var body: some View {
        Form {
            Section {
                NXPageHeader(title: "Controller", detail: "Connected devices and game profiles", symbol: "gamecontroller")
            }
            Section("Connected Controllers") {
                if state.devices.isEmpty {
                    Label("No controllers detected", systemImage: "gamecontroller")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(state.devices) { controller in
                        HStack {
                            Image(systemName: "gamecontroller.fill").foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(controller.name)
                                Text(controller.transport).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(controller.isGameController ? "GameController" : "HID detected")
                                .font(.caption.weight(.semibold)).foregroundStyle(.orange)
                        }
                    }
                }
                HStack {
                    Button("Refresh Controllers") { state.refresh() }
                        
                    Text(state.refreshMessage).font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Console Menu Mapping") {
                Button("Set Up Console Controls…") { showConsoleSetup = true }
                Picker("Profile for Console Mode", selection: $state.consoleMenuProfileID) {
                    Text("Default controller mapping").tag("")
                    ForEach(state.profiles) { profile in
                        Text(profileLabel(profile)).tag(profile.id)
                    }
                }
                .disabled(state.profiles.isEmpty)
                
                Text("Choose the raw HID profile for menu navigation. Controllers recognized by macOS use their native mapping.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(state.profiles.filter(\.isConsoleOnly)) { profile in
                    HStack {
                        Text(profile.name)
                        Spacer()
                        Button(role: .destructive) { profilePendingDeletion = profile } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Delete \(profile.name)")
                    }
                }
            }
            Section("Apply a Saved Profile") {
                Text("Choose the game to configure, then apply any saved raw-HID profile. Applying copies its button map to that game’s NXNative env.txt.")
                    .font(.callout).foregroundStyle(.secondary)
                if gamesForMapping.isEmpty {
                    Label("Import a game before configuring a controller mapping.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                } else {
                    Picker("Game to configure", selection: $selectedGameID) {
                        ForEach(gamesForMapping) { game in
                            Text(game.usesNUPContainer ? "\(game.name) · Switch 2" : game.name).tag(game.id)
                        }
                    }
                    .onChange(of: selectedGameID) { _, _ in loadSelection() }

                    if selectedGameTitleID == nil {
                        Label("Build this Switch 2 game once to let NXNative reveal its Title ID. Then its per-game mapping file can be written.", systemImage: "info.circle")
                            .font(.caption).foregroundStyle(.secondary)
                    }

                    let gameProfiles = state.profiles.filter { !$0.isConsoleOnly }
                    if gameProfiles.isEmpty {
                        ContentUnavailableView("No Saved Profiles", systemImage: "gamecontroller", description: Text("Create one below by calibrating a connected raw-HID controller."))
                    } else {
                        ForEach(gameProfiles) { profile in
                            HStack(spacing: 12) {
                                Image(systemName: "gamecontroller.fill").foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(profile.name).font(.headline)
                                    Text("\(profile.controllerName) · Source: \(profileSourceGameName(profile))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                Button("Apply to Game") {
                                    _ = state.applySavedProfile(id: profile.id, titleID: selectedGameTitleID)
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(selectedGameTitleID == nil)
                                Button(role: .destructive) { profilePendingDeletion = profile } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                                .help("Delete this saved profile")
                            }
                        }
                    }
                    Text(state.mappingStatus).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            Section("Create a Controller Profile") {
                Text("A profile stores this controller’s button map. Saving also applies it to the selected game; you can reuse it on other games above.")
                    .font(.callout).foregroundStyle(.secondary)
                if rawControllers.isEmpty {
                    Label("Connect a raw HID controller to create a profile. macOS GameController devices use Apple’s native mapping and cannot be remapped here.", systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Picker("Controller to calibrate", selection: $selectedHIDControllerID) {
                        ForEach(rawControllers) { controller in Text(controller.name).tag(controller.id) }
                    }
                    .onChange(of: selectedHIDControllerID) { _, _ in loadSelection() }
                    TextField("Profile name", text: $state.profileName).textFieldStyle(.roundedBorder)
                        .focused($profileNameFocused)
                    if selectedGameTitleID == nil {
                        Label("Select a game with a known Title ID. For Switch 2 NUP games, build once first.", systemImage: "info.circle")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if state.calibrationRunning, let step = state.currentCalibrationStep {
                        VStack(alignment: .leading, spacing: 12) {
                            ProgressView(value: Double(state.calibrationStepIndex), total: Double(ControllerCalibrationStep.all.count))
                            HStack(alignment: .center, spacing: 14) {
                                Text(step.title).font(.system(size: 26, weight: .bold)).frame(minWidth: 130, alignment: .leading)
                                Text(step.instruction).font(.title3).foregroundStyle(.secondary)
                            }
                            Text(state.calibrationMessage).font(.callout).foregroundStyle(state.currentStepSupported == false ? .orange : .secondary)
                            HStack {
                                Text("Step \(state.calibrationStepIndex + 1) of \(ControllerCalibrationStep.all.count)")
                                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                Spacer()
                                Button("Cancel Calibration", role: .cancel) { state.cancelCalibration() }
                            }
                        }
                        .padding(14)
                        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
                    } else if state.calibrationComplete {
                        Label("Calibration complete · \(state.supportedInputCount) inputs match NXNative", systemImage: state.unsupportedInputCount == 0 ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(state.unsupportedInputCount == 0 ? .green : .orange)
                        if state.unsupportedInputCount > 0 {
                            Text("\(state.unsupportedInputCount) axis or hat inputs do not match NXNative’s supported HID layout. They are marked Mapping impossible in the profile; button remaps remain usable.")
                                .font(.caption).foregroundStyle(.orange)
                        }
                        HStack {
                            Button("Start Again") { state.resetCalibration() }
                            Button("Save & Apply to Selected Game") {
                                _ = state.saveCalibrationProfile(titleID: selectedGameTitleID,
                                    controllerName: selectedHIDControllerName ?? "Raw HID Controller",
                                    controllerID: selectedHIDControllerID)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(state.profileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || selectedGameTitleID == nil)
                        }
                    } else {
                        Button("Start Calibration") {
                            guard let controller = rawControllers.first(where: { $0.id == selectedHIDControllerID }) else { return }
                            state.startCalibration(controller: controller)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(selectedHIDControllerID.isEmpty || selectedGameTitleID == nil)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(Color(nsColor: .windowBackgroundColor))
        .padding(28)
        .onAppear {
            state.refresh()
            state.loadProfiles()
            if selectedGameID.isEmpty || !gamesForMapping.contains(where: { $0.id == selectedGameID }) {
                selectedGameID = gamesForMapping.first?.id ?? ""
            }
            if selectedHIDControllerID.isEmpty { selectedHIDControllerID = rawControllers.first?.id ?? "" }
            loadSelection()
        }
        .onChange(of: state.devices) { _, devices in
            if !devices.contains(where: { $0.id == selectedHIDControllerID }) {
                selectedHIDControllerID = devices.first(where: { !$0.isGameController })?.id ?? ""
            }
            loadSelection()
        }
        .onChange(of: model.games) { _, _ in loadSelection() }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            state.refresh(discoverWireless: false)
            state.refreshLog(titleID: selectedGame?.titleID, controllerName: selectedHIDControllerName)
        }
        .onReceive(NotificationCenter.default.publisher(for: .GCControllerDidConnect)) { _ in state.refresh(discoverWireless: false) }
        .onReceive(NotificationCenter.default.publisher(for: .GCControllerDidDisconnect)) { _ in state.refresh(discoverWireless: false) }
        .onDisappear { state.cancelCalibration() }
        .sheet(isPresented: $showConsoleSetup, onDismiss: { state.loadProfiles() }) {
            VStack(alignment: .leading, spacing: 18) {
                ConsoleControllerSetup { showConsoleSetup = false }
                HStack { Spacer(); Button("Done") { showConsoleSetup = false }.keyboardShortcut(.cancelAction) }
            }
            .padding(28)
            .frame(width: 520, height: 360)
        }
        .confirmationDialog("Delete saved controller profile?", isPresented: Binding(
            get: { profilePendingDeletion != nil },
            set: { if !$0 { profilePendingDeletion = nil } }
        ), titleVisibility: .visible) {
            Button("Delete Profile", role: .destructive) {
                if let profilePendingDeletion { state.deleteProfile(id: profilePendingDeletion.id) }
                profilePendingDeletion = nil
            }
            Button("Cancel", role: .cancel) { profilePendingDeletion = nil }
        } message: {
            Text("This removes the saved profile. Existing game mappings already written to NXNative will not change.")
        }
    }

    private static func nextValue(in values: [String], after current: String) -> String {
        guard !values.isEmpty else { return current }
        let index = values.firstIndex(of: current) ?? -1
        return values[(index + 1) % values.count]
    }
}

@MainActor private final class ConsoleMenuSetupState: ObservableObject {
    @Published private(set) var device: ControllerListState.DetectedController?
    @Published private(set) var inputs: [String: CapturedHIDInput] = [:]
    @Published private(set) var complete = false
    @Published private(set) var message: String?
    private let capture = RawHIDControllerCapture()
    private let steps = ["A", "B"] + ControllerNavigationInput.directions.map(\.name)

    var nextStep: String? { complete ? nil : steps.first { inputs[$0] == nil } }
    var canUseStandardDirections: Bool { inputs["A"] != nil && inputs["B"] != nil }

    func start(_ device: ControllerListState.DetectedController) {
        cancel()
        do {
            try capture.start(vendorID: device.vendorID, productID: device.productID,
                              locationID: device.locationID) { [weak self] input in
                self?.record(input)
            }
            self.device = device
        } catch {
            message = error.localizedDescription
        }
    }

    private func record(_ input: CapturedHIDInput) {
        guard let step = nextStep, let digital = ControllerNavigationInput.DigitalInput(input) else { return }
        if !canUseStandardDirections && input.kind != .button { return }
        if inputs.values.contains(where: { ControllerNavigationInput.DigitalInput($0) == digital }) {
            message = "That input is already assigned. Press the requested control."
            return
        }
        // Ignore diagonal positions while calibrating a standard eight-way D-pad.
        if case .hat(let position) = digital, input.logicalMax - input.logicalMin >= 7,
           !position.isMultiple(of: 2) { return }
        inputs[step] = input
        message = nil
        if nextStep == nil { finish() }
    }

    func useStandardDirections() {
        guard canUseStandardDirections else { return }
        inputs = inputs.filter { $0.key == "A" || $0.key == "B" }
        finish()
    }

    private func finish() {
        capture.stop()
        complete = true
    }

    func cancel() {
        capture.stop()
        device = nil
        inputs = [:]
        complete = false
        message = nil
    }

    func save() -> Bool {
        guard complete, let device, let accept = inputs["A"], let back = inputs["B"] else { return false }
        let profile = ControllerMappingProfile(id: UUID().uuidString, name: "\(device.name) · Console",
            gameTitleID: "", controllerName: device.name, controllerID: device.id, createdAt: Date(),
            buttonUsages: ["A": String(accept.usage), "B": String(back.usage)],
            capturedInputs: inputs.reduce(into: [:]) { $0["button.\($1.key)"] = $1.value },
            compatibility: [:])
        do {
            _ = try ControllerProfileStore.save(profile, to: ControllerProfileStore.fileURL())
            UserDefaults.standard.set(profile.id, forKey: "consoleMenuProfileID")
            return true
        } catch {
            message = error.localizedDescription
            return false
        }
    }
}

private struct ConsoleControllerSetup: View {
    @StateObject private var setup = ConsoleMenuSetupState()
    @State private var devices: [ControllerListState.DetectedController] = []
    @State private var selectedID = ""
    let onComplete: () -> Void

    private var selectedDevice: ControllerListState.DetectedController? {
        devices.first { $0.id == selectedID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Set Up Console Controls").font(.title2.bold())
            if let device = setup.device {
                Label(device.name, systemImage: "gamecontroller")
                if let step = setup.nextStep {
                    ProgressView(value: Double(setup.inputs.count), total: 6)
                    Text(instruction(for: step)).font(.headline)
                    HStack {
                        Button("Cancel Calibration") { setup.cancel() }
                        if setup.canUseStandardDirections {
                            Button("Use Standard Directions") { setup.useStandardDirections() }
                        }
                    }
                } else {
                    Label("Controller mapping ready", systemImage: "checkmark.circle.fill")
                    HStack {
                        Button("Start Again") { setup.start(device) }
                        Button("Save Console Mapping") { if setup.save() { onComplete() } }
                            .buttonStyle(.borderedProminent)
                    }
                }
            } else if devices.isEmpty {
                Label("No controller detected", systemImage: "gamecontroller").foregroundStyle(.secondary)
                Text("Connect a USB controller or pair one in macOS Bluetooth settings.")
                    .foregroundStyle(.secondary)
            } else {
                Picker("Controller", selection: $selectedID) {
                    ForEach(devices) { device in
                        Text("\(device.name) · \(device.isGameController ? "macOS mapping" : device.transport)").tag(device.id)
                    }
                }
                if selectedDevice?.isGameController == true {
                    Text("macOS provides the mapping. Use the left stick or D-pad to move, A to confirm, and B to go back.")
                        .foregroundStyle(.secondary)
                    Button("Use This Controller", action: onComplete).buttonStyle(.borderedProminent)
                } else if let selectedDevice {
                    Text("Assign Confirm, Back, and the D-pad for NXManager’s Console Mode.")
                        .foregroundStyle(.secondary)
                    Button("Calibrate Controller") { setup.start(selectedDevice) }.buttonStyle(.borderedProminent)
                }
            }
            if let message = setup.message {
                Text(message).foregroundStyle(.orange).font(.callout)
            }
            Spacer(minLength: 0)
        }
        .onAppear(perform: refresh)
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in refresh() }
        .onDisappear { setup.cancel() }
    }

    private func refresh() {
        let detected = ControllerListState.detectedControllers().sorted { $0.id < $1.id }
        guard devices != detected else { return }
        devices = detected
        if let device = setup.device, !setup.complete, !detected.contains(where: { $0.id == device.id }) {
            setup.cancel()
        }
        if !detected.contains(where: { $0.id == selectedID }) { selectedID = detected.first?.id ?? "" }
    }

    private func instruction(for step: String) -> String {
        switch step {
        case "A": return "Press the button you want to use for Confirm."
        case "B": return "Press the button you want to use for Back."
        default: return "Press D-pad \(step.lowercased())."
        }
    }
}

@MainActor private final class ControllerListState: ObservableObject {
    fileprivate struct DetectedController: Identifiable, Equatable {
        let id: String
        let name: String
        let transport: String
        let isGameController: Bool
        let vendorID: Int
        let productID: Int
        let locationID: Int?
        let axisUsages: Set<String>
    }

    @Published var devices: [DetectedController] = []
    @Published var refreshMessage = "Not checked yet"
    @Published var mapping: [String: String] = [:]
    @Published var loggingEnabled = false
    @Published var mappingStatus = "Choose a game to configure its controller mapping."
    @Published var recentUsages: [Int] = []
    @Published var profiles: [ControllerMappingProfile] = []
    @Published var selectedProfileID = ""
    @Published var consoleMenuProfileID = UserDefaults.standard.string(forKey: "consoleMenuProfileID") ?? "" {
        didSet { UserDefaults.standard.set(consoleMenuProfileID, forKey: "consoleMenuProfileID") }
    }
    @Published var profileName = "New Controller Profile"
    @Published private(set) var calibrationRunning = false
    @Published private(set) var calibrationComplete = false
    @Published private(set) var calibrationStepIndex = 0
    @Published private(set) var calibrationMessage = "Start setup to begin listening for controller input."
    @Published private(set) var capturedInputs: [String: CapturedHIDInput] = [:]
    @Published private(set) var compatibility: [String: Bool] = [:]
    @Published private(set) var buttonUsages: [String: String] = [:]
    private var discoveryTask: Task<Void, Never>?
    private let rawCapture = RawHIDControllerCapture()
    private let profileURL = ControllerProfileStore.fileURL()
    private var stickAxisValues: [String: Double] = [:]
    private var pendingNeutralAxes: Set<String> = []
    private var awaitingStickNeutral = false

    var currentCalibrationStep: ControllerCalibrationStep? {
        guard calibrationRunning, ControllerCalibrationStep.all.indices.contains(calibrationStepIndex) else { return nil }
        return ControllerCalibrationStep.all[calibrationStepIndex]
    }
    var currentStepSupported: Bool? { currentCalibrationStep.flatMap { compatibility[$0.id] } }
    var selectedTitleID: String?
    var supportedInputCount: Int { compatibility.values.filter { $0 }.count }
    var unsupportedInputCount: Int { compatibility.values.filter { !$0 }.count }

    func refresh(discoverWireless: Bool = true) {
        devices = Self.detectedControllers()
        refreshMessage = "Checked just now · \(devices.count) found"
        guard discoverWireless else { return }
        GCController.startWirelessControllerDiscovery { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.devices = Self.detectedControllers()
                self.refreshMessage = "Checked just now · \(self.devices.count) found"
            }
        }
        discoveryTask?.cancel()
        discoveryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            GCController.stopWirelessControllerDiscovery()
            self?.devices = Self.detectedControllers()
            if let self { self.refreshMessage = "Checked just now · \(self.devices.count) found" }
        }
    }

    func loadMapping(titleID: String) {
        do {
            let url = try NXNativeHIDConfiguration.envFile(titleID: titleID)
            let values = NXNativeHIDConfiguration.read(url)
            mapping = NXNativeHIDConfiguration.parseMap(values["DM_HID_MAP"])
            loggingEnabled = values["DM_HID_LOG"] == "1"
            mappingStatus = "Profile: \(url.path) · \(mapping.count) custom button mapping(s)"
            refreshLog(titleID: titleID, controllerName: nil)
        } catch {
            mappingStatus = error.localizedDescription
        }
    }

    @discardableResult
    func saveMapping(titleID: String?) -> Bool {
        guard let titleID else {
            mappingStatus = "Select a game with a valid title ID first."
            return false
        }
        do {
            let map = try NXNativeHIDConfiguration.serializedMap(mapping)
            let url = try NXNativeHIDConfiguration.envFile(titleID: titleID)
            try NXNativeHIDConfiguration.update(url, mapping: map, logEnabled: loggingEnabled)
            mappingStatus = "Saved to \(url.path) · \(map ?? "using NXNative defaults")"
            return true
        } catch {
            mappingStatus = error.localizedDescription
            return false
        }
    }

    func refreshLog(titleID: String?, controllerName: String?) {
        guard let titleID, let url = try? NXNativeHIDConfiguration.logFile(titleID: titleID),
              let log = NXNativeHIDConfiguration.readLogTail(url) else {
            recentUsages = []
            return
        }
        recentUsages = NXNativeHIDConfiguration.recentButtonUsages(in: log, controllerName: controllerName)
    }

    func assign(usage: Int, to button: String) {
        mapping[button] = String(usage)
        mappingStatus = "Usage \(usage) assigned to \(button). Save Mapping to apply it to the selected game."
    }

    func openLog(titleID: String?) {
        guard let titleID, let url = try? NXNativeHIDConfiguration.logFile(titleID: titleID) else {
            mappingStatus = "Select a game with a valid title ID first."
            return
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            mappingStatus = "No game log yet. Save with HID logging enabled, launch the game, then press controller buttons."
            return
        }
        NSWorkspace.shared.open(url)
    }

    fileprivate static func detectedControllers(includeGameControllerMatches: Bool = false) -> [DetectedController] {
        let gameControllers = GCController.controllers().map { controller in
            DetectedController(id: "gc-\(ObjectIdentifier(controller))",
                               name: controller.vendorName ?? "Game Controller",
                               transport: controller.productCategory,
                               isGameController: true, vendorID: 0, productID: 0,
                               locationID: nil, axisUsages: [])
        }
        let gameControllerNames = Set(gameControllers.map { $0.name.localizedLowercase })
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, nil)
        // CopyDevices can enumerate matching devices without opening the HID
        // interfaces. Opening often fails for sandboxed apps and is not needed
        // just to show a connected controller in the list.
        guard let matched = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else {
            return gameControllers
        }
        let hidControllers = matched.compactMap { device -> DetectedController? in
            guard let page = integerProperty(device, kIOHIDPrimaryUsagePageKey),
                  let usage = integerProperty(device, kIOHIDPrimaryUsageKey),
                  page == 0x01, [0x04, 0x05, 0x08].contains(usage) else { return nil }
            let name = (IOHIDDeviceGetProperty(device, kIOHIDProductKey as CFString) as? String)
                ?? "USB/Bluetooth HID Controller"
            guard includeGameControllerMatches || !gameControllerNames.contains(name.localizedLowercase) else { return nil }
            let vendor = integerProperty(device, kIOHIDVendorIDKey) ?? 0
            let product = integerProperty(device, kIOHIDProductIDKey) ?? 0
            let location = integerProperty(device, kIOHIDLocationIDKey)
            let transport = (IOHIDDeviceGetProperty(device, kIOHIDTransportKey as CFString) as? String)
                ?? "HID"
            let axisUsages = axisUsageSet(device)
            return DetectedController(id: "hid-\(vendor)-\(product)-\(location ?? 0)-\(name)", name: name,
                                      transport: "Raw HID · \(transport)", isGameController: false,
                                      vendorID: vendor, productID: product, locationID: location,
                                      axisUsages: axisUsages)
        }
        return gameControllers + hidControllers
    }

    private static func axisUsageSet(_ device: IOHIDDevice) -> Set<String> {
        guard let elements = IOHIDDeviceCopyMatchingElements(device, nil, IOOptionBits(kIOHIDOptionsTypeNone)) as? [IOHIDElement] else { return [] }
        return Set(elements.compactMap { element in
            let page = IOHIDElementGetUsagePage(element)
            let usage = IOHIDElementGetUsage(element)
            guard (page == 0x01 && (0x30...0x35).contains(usage)) || (page == 0x02 && [0xC4, 0xC5].contains(usage)) else { return nil }
            return "\(page):\(usage)"
        })
    }

    private static func integerProperty(_ device: IOHIDDevice, _ key: String) -> Int? {
        guard let value = IOHIDDeviceGetProperty(device, key as CFString) else { return nil }
        if let number = value as? NSNumber { return number.intValue }
        return nil
    }

    func loadProfiles() {
        profiles = ControllerProfileStore.load(from: profileURL)
        let storedMenuProfileID = UserDefaults.standard.string(forKey: "consoleMenuProfileID") ?? ""
        if storedMenuProfileID != consoleMenuProfileID { consoleMenuProfileID = storedMenuProfileID }
        if !consoleMenuProfileID.isEmpty && !profiles.contains(where: { $0.id == consoleMenuProfileID }) {
            consoleMenuProfileID = ""
        }
        if !profiles.contains(where: { $0.id == selectedProfileID }) {
            selectedProfileID = profiles.first?.id ?? ""
        }
    }

    func deleteProfile(id: String) {
        do {
            profiles = try ControllerProfileStore.delete(id: id, from: profileURL)
            if selectedProfileID == id { selectedProfileID = profiles.first?.id ?? "" }
            if consoleMenuProfileID == id { consoleMenuProfileID = "" }
            mappingStatus = "Saved controller profile deleted. Existing per-game mappings were left unchanged."
        } catch {
            mappingStatus = "The controller profile could not be deleted: \(error.localizedDescription)"
        }
    }

    func applyProfileToConsoleMenu(id: String) {
        guard let profile = profiles.first(where: { $0.id == id }) else {
            mappingStatus = "Choose a saved controller profile first."
            return
        }
        guard Int(profile.buttonUsages["A"] ?? "") != nil,
              Int(profile.buttonUsages["B"] ?? "") != nil else {
            mappingStatus = "This profile has no calibrated A and B buttons, so it cannot control Console Mode."
            return
        }
        consoleMenuProfileID = profile.id
        mappingStatus = "Profile ‘\(profile.name)’ is now used for Console Mode. A confirms and B goes back."
    }

    func startCalibration(controller: DetectedController) {
        guard !controller.isGameController else {
            mappingStatus = "Mapping impossible: this controller uses macOS GameController. NXNative’s DM_HID_MAP applies only to raw HID controllers."
            return
        }
        do {
            capturedInputs = [:]
            compatibility = [:]
            buttonUsages = [:]
            stickAxisValues = [:]
            pendingNeutralAxes = []
            awaitingStickNeutral = false
            calibrationStepIndex = 0
            calibrationComplete = false
            calibrationMessage = "Opening the controller for calibration…"
            profileName = "\(controller.name) Layout"
            try rawCapture.start(vendorID: controller.vendorID, productID: controller.productID,
                                 locationID: controller.locationID) { [weak self] input in
                self?.consume(input, axisUsages: controller.axisUsages)
            }
            calibrationRunning = true
            calibrationMessage = "Listening to \(controller.name). Press or move only the highlighted control."
        } catch {
            calibrationRunning = false
            calibrationMessage = error.localizedDescription
            mappingStatus = error.localizedDescription
        }
    }

    func cancelCalibration() {
        rawCapture.stop()
        calibrationRunning = false
    }

    func resetCalibration() {
        cancelCalibration()
        calibrationComplete = false
        calibrationStepIndex = 0
        capturedInputs = [:]
        compatibility = [:]
        buttonUsages = [:]
        stickAxisValues = [:]
        pendingNeutralAxes = []
        awaitingStickNeutral = false
        calibrationMessage = "Start setup to begin listening for controller input."
    }

    private func consume(_ input: CapturedHIDInput, axisUsages: Set<String>) {
        guard calibrationRunning, let step = currentCalibrationStep else { return }
        let axisKey = "\(input.page):\(input.usage)"
        if input.kind == .axis, input.page == 0x01, (0x30...0x35).contains(input.usage) {
            stickAxisValues[axisKey] = normalized(input)
        }
        if awaitingStickNeutral {
            guard input.kind == .axis, pendingNeutralAxes.contains(axisKey) else { return }
            let stillMoving = pendingNeutralAxes.contains { abs(stickAxisValues[$0] ?? 0) > 0.20 }
            guard !stillMoving else { return }
            awaitingStickNeutral = false
            pendingNeutralAxes.removeAll()
            calibrationMessage = "Stick returned to center."
            advanceCalibration()
            return
        }
        let target = step.id.replacingOccurrences(of: "button.", with: "")
            .replacingOccurrences(of: "axis.", with: "")
        if step.kind == .stickAxis {
            guard input.kind == .axis else { return }
            let value = normalized(input)
            guard abs(value) >= 0.65 else { return }
            let expected = expectedAxis(for: target, axisUsages: axisUsages)
            let matches = input.page == expected.page && input.usage == expected.usage && (value * Double(expected.sign)) > 0.65
            capturedInputs[step.id] = input
            compatibility[step.id] = matches
            let resultMessage = matches
                ? "Detected HID axis \(input.page):\(input.usage). NXNative maps this stick direction automatically."
                : "Detected HID axis \(input.page):\(input.usage), but NXNative expects \(expected.page):\(expected.usage) in this direction. Mapping impossible for this axis."
            pendingNeutralAxes = stickAxes(for: target, axisUsages: axisUsages)
            pendingNeutralAxes.insert(axisKey)
            if pendingNeutralAxes.contains(where: { abs(stickAxisValues[$0] ?? 0) > 0.20 }) {
                awaitingStickNeutral = true
                calibrationMessage = resultMessage + " Return the stick to center to continue."
            } else {
                calibrationMessage = resultMessage
                pendingNeutralAxes.removeAll()
                advanceCalibration()
            }
            return
        }

        if input.kind == .button, input.value > 0 {
            guard (1...32).contains(input.usage) else { return }
            if let duplicate = buttonUsages.first(where: { $0.value == String(input.usage) && $0.key != target }) {
                calibrationMessage = "Usage \(input.usage) is already assigned to \(duplicate.key). Release it, then press the requested control."
                return
            }
            buttonUsages[target] = String(input.usage)
            capturedInputs[step.id] = input
            compatibility[step.id] = true
            calibrationMessage = "HID button usage \(input.usage) assigned to \(target)."
            advanceCalibration()
            return
        }

        if input.kind == .hat, let direction = hatDirection(input) {
            guard ["UP", "DOWN", "LEFT", "RIGHT"].contains(target) else { return }
            let expected: [String: Int] = ["UP": 0, "RIGHT": 2, "DOWN": 4, "LEFT": 6]
            let matches = direction == expected[target]
            capturedInputs[step.id] = input
            compatibility[step.id] = matches
            calibrationMessage = matches
                ? "D-pad \(target) detected on the standard HID hat. NXNative maps it automatically."
                : "This hat reports direction \(direction), not \(target). NXNative does not rotate HID hats. Mapping impossible for this direction."
            advanceCalibration()
            return
        }

        if input.kind == .axis, (target == "ZL" || target == "ZR") {
            let value = normalized(input)
            guard value >= 0.65 else { return }
            let expectedUsage = target == "ZL" ? 0xC5 : 0xC4
            let matches = input.page == 0x02 && input.usage == expectedUsage
            capturedInputs[step.id] = input
            compatibility[step.id] = matches
            calibrationMessage = matches
                ? "Analog trigger axis detected. NXNative maps this trigger automatically."
                : "Detected HID axis \(input.page):\(input.usage); NXNative expects \(target == "ZL" ? "2:197" : "2:196"). Mapping impossible for this trigger axis."
            advanceCalibration()
        }
    }

    private func advanceCalibration() {
        if calibrationStepIndex + 1 < ControllerCalibrationStep.all.count {
            calibrationStepIndex += 1
            if let step = currentCalibrationStep { calibrationMessage += " Next: \(step.instruction)" }
        } else {
            rawCapture.stop()
            calibrationRunning = false
            calibrationComplete = true
            calibrationStepIndex = ControllerCalibrationStep.all.count
            calibrationMessage = "All \(ControllerCalibrationStep.all.count) inputs have been checked. Review any Mapping impossible results, then save the profile."
        }
    }

    private func normalized(_ input: CapturedHIDInput) -> Double {
        guard input.logicalMax > input.logicalMin else { return 0 }
        return 2 * (input.value - Double(input.logicalMin)) / Double(input.logicalMax - input.logicalMin) - 1
    }

    private func hatDirection(_ input: CapturedHIDInput) -> Int? {
        let direction = Int(input.value) - input.logicalMin
        guard (0..<8).contains(direction) else { return nil }
        return direction
    }

    private func expectedAxis(for target: String, axisUsages: Set<String>) -> (page: Int, usage: Int, sign: Int) {
        switch target {
        case "LS_UP": return (0x01, 0x31, -1)
        case "LS_DOWN": return (0x01, 0x31, 1)
        case "LS_LEFT": return (0x01, 0x30, -1)
        case "LS_RIGHT": return (0x01, 0x30, 1)
        case "RS_UP": return (0x01, axisUsages.contains("1:50") ? 0x35 : 0x34, -1)
        case "RS_DOWN": return (0x01, axisUsages.contains("1:50") ? 0x35 : 0x34, 1)
        case "RS_LEFT": return (0x01, axisUsages.contains("1:50") ? 0x32 : 0x33, -1)
        default: return (0x01, axisUsages.contains("1:50") ? 0x32 : 0x33, 1)
        }
    }

    private func stickAxes(for target: String, axisUsages: Set<String>) -> Set<String> {
        if target.hasPrefix("LS_") { return Set(["1:48", "1:49"].filter { axisUsages.contains($0) }) }
        let right = axisUsages.contains("1:50") ? ["1:50", "1:53"] : ["1:51", "1:52"]
        return Set(right.filter { axisUsages.contains($0) })
    }

    @discardableResult
    func saveCalibrationProfile(titleID: String?, controllerName: String, controllerID: String) -> Bool {
        guard calibrationComplete, let titleID else {
            mappingStatus = "Finish calibration and select a game with a valid title ID first."
            return false
        }
        do {
            let profile = ControllerMappingProfile(id: UUID().uuidString, name: profileName.trimmingCharacters(in: .whitespacesAndNewlines),
                gameTitleID: titleID.uppercased(), controllerName: controllerName, controllerID: controllerID,
                createdAt: Date(), buttonUsages: buttonUsages, capturedInputs: capturedInputs,
                compatibility: compatibility)
            profiles = try ControllerProfileStore.save(profile, to: profileURL)
            selectedProfileID = profile.id
            let map = try NXNativeHIDConfiguration.serializedMap(buttonUsages)
            let env = try NXNativeHIDConfiguration.envFile(titleID: titleID)
            try NXNativeHIDConfiguration.update(env, mapping: map, logEnabled: false)
            mappingStatus = "Profile ‘\(profile.name)’ saved and applied to \(titleID.uppercased()). Button mappings were written to \(env.path)."
            return true
        } catch {
            mappingStatus = error.localizedDescription
            return false
        }
    }

    @discardableResult
    func applySavedProfile(id: String, titleID: String?) -> Bool {
        guard let titleID, let profile = profiles.first(where: { $0.id == id }) else {
            mappingStatus = "Select a saved profile for the current game."
            return false
        }
        do {
            let map = try NXNativeHIDConfiguration.serializedMap(profile.buttonUsages)
            let env = try NXNativeHIDConfiguration.envFile(titleID: titleID)
            try NXNativeHIDConfiguration.update(env, mapping: map, logEnabled: false)
            mappingStatus = "Profile ‘\(profile.name)’ applied to \(titleID.uppercased())."
            return true
        } catch {
            mappingStatus = error.localizedDescription
            return false
        }
    }
}

@MainActor private final class ConsoleInputState: ObservableObject {
    @Published private(set) var controllers: [GCController] = []
    @Published private(set) var rawHIDControllerDetected = false
    @Published private(set) var rawCaptureIssue: String?
    var hasController: Bool { !controllers.isEmpty || rawHIDControllerDetected }
    var onMove: ((Int) -> Void)?
    var onAccept: (() -> Void)?
    var onBack: (() -> Void)?
    private var configuredControllers: Set<ObjectIdentifier> = []
    private var directionPads: [ObjectIdentifier: Int] = [:]
    private var rawCapture: RawHIDControllerCapture?
    private var rawControllerID: String?
    private var rawAxisDirections: [Int: Int] = [:]
    private var rawButtonStates: [Int: Bool] = [:]
    private var menuProfileID: String?
    private var selectedMenuProfile: ControllerMappingProfile?
    private var rawMenuProfile: ControllerMappingProfile?
    private var rawHatDirection = -1
    private var active = false
    private var lastNavigationMove: (direction: Int, uptime: TimeInterval)?
    private var lastMenuAction: (action: ControllerNavigationInput.ButtonAction, uptime: TimeInterval)?

    func setActive(_ active: Bool) {
        guard self.active != active else { return }
        self.active = active
        guard active else {
            rawCapture?.stop()
            rawCapture = nil
            rawControllerID = nil
            rawCaptureIssue = nil
            rawAxisDirections.removeAll()
            rawButtonStates.removeAll()
            rawHatDirection = -1
            directionPads.removeAll()
            lastNavigationMove = nil
            lastMenuAction = nil
            return
        }
        refresh()
    }

    func refresh() {
        controllers = GCController.controllers()
        refreshMenuProfile()
        let connectedIDs = Set(controllers.map(ObjectIdentifier.init))
        configuredControllers.formIntersection(connectedIDs)
        for controller in controllers {
            configureNavigation(for: controller)
        }
        refreshRawCapture()
    }

    private func configureNavigation(for controller: GCController) {
        let controllerID = ObjectIdentifier(controller)
        guard configuredControllers.insert(controllerID).inserted else { return }

        if let gamepad = controller.extendedGamepad {
            configureDirectionPad(gamepad.dpad)
            configureDirectionPad(gamepad.leftThumbstick)
            configureButton(gamepad.buttonA, accepts: true)
            configureButton(gamepad.buttonB, accepts: false)
        } else if let gamepad = controller.gamepad {
            configureDirectionPad(gamepad.dpad)
            configureButton(gamepad.buttonA, accepts: true)
            configureButton(gamepad.buttonB, accepts: false)
        } else if let gamepad = controller.microGamepad {
            configureDirectionPad(gamepad.dpad)
            configureButton(gamepad.buttonA, accepts: true)
            configureButton(gamepad.buttonX, accepts: false)
        }
    }

    private func configureDirectionPad(_ pad: GCControllerDirectionPad) {
        let id = ObjectIdentifier(pad)
        pad.valueChangedHandler = { [weak self] _, x, y in
            let direction = ControllerNavigationInput.direction(x: Double(x), y: Double(y))
            Task { @MainActor [weak self] in
                guard let self else { return }
                let previous = self.directionPads[id, default: 0]
                self.directionPads[id] = direction
                if direction != 0 && direction != previous { self.emitMove(direction) }
            }
        }
    }

    private func configureButton(_ button: GCControllerButtonInput, accepts: Bool) {
        button.pressedChangedHandler = { [weak self] _, _, pressed in
            guard pressed else { return }
            Task { @MainActor [weak self] in
                self?.emitMenuAction(accepts ? .accept : .back)
            }
        }
    }

    private func emitMove(_ direction: Int) {
        guard active, NSApp.isActive else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if lastNavigationMove?.direction == direction,
           now - (lastNavigationMove?.uptime ?? 0) < 0.18 { return }
        lastNavigationMove = (direction, now)
        onMove?(direction)
    }

    private func emitMenuAction(_ action: ControllerNavigationInput.ButtonAction) {
        guard active, NSApp.isActive else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if lastMenuAction?.action == action,
           now - (lastMenuAction?.uptime ?? 0) < 0.25 { return }
        lastMenuAction = (action, now)
        if action == .accept { onAccept?() } else { onBack?() }
    }

    private func refreshRawCapture() {
        let devices = ControllerListState.detectedControllers()
            .filter { !$0.isGameController }.sorted { $0.id < $1.id }
        let preferred = selectedMenuProfile.flatMap { profile in
            devices.first(where: { $0.id == profile.controllerID })
                ?? devices.first(where: { $0.name == profile.controllerName })
        }
        rawHIDControllerDetected = !devices.isEmpty
        guard active else { return }
        guard let device = preferred ?? devices.first else {
            rawCapture?.stop()
            rawCapture = nil
            rawControllerID = nil
            rawMenuProfile = nil
            rawCaptureIssue = nil
            return
        }
        rawMenuProfile = device.id == preferred?.id ? selectedMenuProfile : nil
        guard device.id != rawControllerID else { return }
        rawCapture?.stop()
        let capture = RawHIDControllerCapture()
        do {
            try capture.start(vendorID: device.vendorID, productID: device.productID, locationID: device.locationID) { [weak self] input in
                self?.handleRawInput(input)
            }
            rawCapture = capture
            rawControllerID = device.id
            rawCaptureIssue = nil
            rawAxisDirections.removeAll()
            rawButtonStates.removeAll()
            rawHatDirection = -1
        } catch {
            rawCapture = nil
            rawControllerID = nil
            rawCaptureIssue = error.localizedDescription
        }
    }

    private func handleRawInput(_ input: CapturedHIDInput) {
        if input.kind == .button {
            let pressed = input.value > 0
            let wasPressed = rawButtonStates[input.usage, default: false]
            rawButtonStates[input.usage] = pressed
            guard pressed, !wasPressed else { return }
            if let direction = ControllerNavigationInput.mappedDirection(for: .button(input.usage), in: rawMenuProfile) {
                emitMove(direction)
            } else {
                let accept = Int(rawMenuProfile?.buttonUsages["A"] ?? "") ?? 2
                let back = Int(rawMenuProfile?.buttonUsages["B"] ?? "") ?? 1
                if let action = ControllerNavigationInput.buttonAction(usage: input.usage, acceptUsage: accept, backUsage: back) {
                    emitMenuAction(action)
                }
            }
            return
        }
        if input.kind == .hat {
            let offset = Int(input.value) - input.logicalMin
            guard offset != rawHatDirection else { return }
            rawHatDirection = offset
            if let direction = ControllerNavigationInput.mappedDirection(for: .hat(offset), in: rawMenuProfile) {
                emitMove(direction)
                return
            }
            let hasMappedHat = ControllerNavigationInput.directions.contains {
                rawMenuProfile?.capturedInputs["button.\($0.name)"]?.kind == .hat
            }
            // With a calibrated hat, unmapped offsets are intermediate directions or neutral.
            guard !hasMappedHat, case .hat = ControllerNavigationInput.DigitalInput(input) else { return }
            let directions = input.logicalMax - input.logicalMin < 7
                ? [-1, 2, 1, -2] : [-1, 2, 2, 1, 1, -2, -2, -1]
            if directions.indices.contains(offset) { emitMove(directions[offset]) }
            return
        }
        guard input.kind == .axis, input.page == 0x01, (0x30...0x31).contains(input.usage),
              let direction = ControllerNavigationInput.direction(value: input.value,
                                                                  logicalMin: input.logicalMin,
                                                                  logicalMax: input.logicalMax,
                                                                  horizontal: input.usage == 0x30) else { return }
        let previous = rawAxisDirections[input.usage, default: 0]
        rawAxisDirections[input.usage] = direction
        if direction != 0 && direction != previous { emitMove(direction) }
    }

    private func refreshMenuProfile() {
        let selectedID = UserDefaults.standard.string(forKey: "consoleMenuProfileID") ?? ""
        guard selectedID != menuProfileID else { return }
        menuProfileID = selectedID
        selectedMenuProfile = selectedID.isEmpty ? nil : ControllerProfileStore.load(from: ControllerProfileStore.fileURL())
            .first(where: { $0.id == selectedID })
    }
}

private struct PackageDropZone: View {
    @StateObject private var state = DropZoneState()
    let title: String
    let subtitle: String?
    let emptyHint: String
    let footnote: String
    let symbol: String
    let onClear: () -> Void
    let onChoose: () -> Void
    let onDrop: (URL) -> Void

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: onChoose) {
                VStack(spacing: 8) {
                    Image(systemName: subtitle == nil ? symbol : "checkmark.circle.fill")
                        .font(.system(size: 25, weight: .regular))
                        .foregroundStyle(state.isTargeted ? Color.accentColor : subtitle == nil ? Color.secondary : Color.green)
                    Text(title).font(.headline)
                    if let subtitle {
                        Text("File selected").font(.caption.weight(.semibold)).foregroundStyle(.green)
                        Text(subtitle).font(.caption).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
                    } else {
                        Text(emptyHint).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Text(state.isTargeted ? "Release to add" : footnote)
                        .font(.caption2).foregroundStyle(subtitle == nil ? Color.secondary.opacity(0.75) : Color.green.opacity(0.85))
                }
                .frame(maxWidth: .infinity, minHeight: 132)
                .contentShape(RoundedRectangle(cornerRadius: 10))
                .background(subtitle == nil ? Color.clear : Color.green.opacity(0.09),
                            in: RoundedRectangle(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(state.isTargeted ? Color.accentColor : subtitle == nil ? Color.secondary.opacity(0.42) : Color.green.opacity(0.8),
                                      style: StrokeStyle(lineWidth: state.isTargeted || subtitle != nil ? 2 : 1.2,
                                                         dash: subtitle == nil && !state.isTargeted ? [6, 5] : []))
                }
            }
            .buttonStyle(.plain)
            if subtitle != nil {
                Button(action: onClear) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .background(.regularMaterial, in: Circle())
                }
                .buttonStyle(.plain)
                .help("Remove selected file")
                .padding(7)
            }
        }
        .onDrop(of: [UTType.fileURL], isTargeted: $state.isTargeted) { providers in
            guard let provider = providers.first else { return false }
            provider.loadObject(ofClass: NSURL.self) { item, _ in
                guard let url = item as? URL else { return }
                Task { @MainActor in onDrop(url) }
            }
            return true
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Form {
            Section {
                NXPageHeader(title: "Settings", detail: "Appearance, engine and build locations", symbol: "slider.horizontal.3")
            }
            Section("Appearance") {
                Picker("Theme", selection: $model.appearance) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }
                .pickerStyle(.segmented)
                
                Text("Dark mode follows macOS automatically when System is selected.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Keys") {
                PathSettingRow(title: "prod.keys", detail: model.keysPath,
                               icon: model.validKeys ? "checkmark.circle.fill" : "key") {
                    chooseFile { model.keysPath = $0.path }
                }
                Text("The file stays on this Mac. NXManager checks that it is readable, but does not inspect its contents.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("NXNative Engine") {
                PathSettingRow(title: model.engineMessage, detail: model.enginePath, icon: "cpu") {
                    chooseDirectory { model.enginePath = $0.path; model.refreshEngineStatus() }
                }
                HStack {
                    Link("NXNative Documentation", destination: URL(string: "https://github.com/seedds/nxnative")!)
                        
                    Spacer()
                    Button(model.engineMessage.contains("not found") ? "Install NXNative" : "Update Engine") {
                        model.installOrUpdateEngine()
                    }
                    .disabled(model.engineBusy)
                    
                }
                if model.engineBusy { ProgressView("Downloading engine…") }
            }
            Section("Compiled Apps") {
                PathSettingRow(title: "Build Output Folder", detail: model.outputPath, icon: "folder") {
                    chooseDirectory { model.outputPath = $0.path }
                }
                Text("Apps built here remain separate from NXManager and can be opened from Finder.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("About") {
                LabeledContent("App", value: "NXManager for macOS")
                LabeledContent("Interface", value: "SwiftUI")
                LabeledContent("Architecture", value: "Apple Silicon")
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(Color(nsColor: .windowBackgroundColor))
        .padding(28)
    }

    private static func nextAppearance(after value: String) -> String {
        let choices = ["system", "light", "dark"]
        let index = choices.firstIndex(of: value) ?? 0
        return choices[(index + 1) % choices.count]
    }

    private func chooseFile(_ onSelect: (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { onSelect(url) }
    }

    private func chooseDirectory(_ onSelect: (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url { onSelect(url) }
    }
}

private struct CoverArtwork: View {
    let path: String
    let size: CGFloat
    var body: some View {
        ZStack {
            Color.black.opacity(0.08)
            AsyncArtwork(path: path, maxPixelSize: Int(size * 2), cropTransparentMargins: true,
                         cropApplicationIcon: Game.isApplicationIcon(at: path), contentMode: .fill)
                .frame(width: size, height: size)
        }
        .frame(width: size, height: size)
        .clipped()
    }
}

private struct GameLibraryTile: View {
    let game: Game
    let selected: Bool
    let consoleMode: Bool
    let navigationOrder: Int
    let navigationRow: Int
    let navigationColumn: Int
    let action: () -> Void
    private var size: CGFloat { consoleMode ? 260 : 172 }
    private var status: GameLibraryStatus {
        GameLibraryStatus(lastBuildStatus: game.lastBuildStatus,
                          hasCompiledApp: !game.allCompiledApps.isEmpty,
                          hasBasePackage: game.hasBasePackage)
    }
    private var statusColor: Color {
        if status == .readyToPlay && CompiledAppSelection.firstExisting(in: game.allCompiledApps) == nil { return Color.red }
        switch status {
        case .failed: return Color.red
        case .readyToPlay: return Color.green
        case .notBuilt: return Color.secondary
        case .building, .readyToBuild: return Color.orange
        }
    }
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                Group {
                    if let path = game.displayCoverPath {
                        CoverArtwork(path: path, size: size)
                    } else {
                        ZStack {
                            Color(nsColor: .underPageBackgroundColor)
                            Image(systemName: "gamecontroller")
                                .font(.system(size: 36, weight: .regular))
                                .foregroundStyle(.tertiary)
                        }
                        .frame(width: size, height: size)
                    }
                }
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(selected ? Color.accentColor.opacity(0.8) : Color.primary.opacity(0.08),
                                      lineWidth: selected ? 2 : 1)
                }

                Text(game.name)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(2, reservesSpace: true)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.primary)
                    .frame(width: size, alignment: .leading)

                HStack(spacing: 6) {
                    Circle().fill(statusColor).frame(width: 6, height: 6)
                    Text(statusLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(width: size, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .controllerNavigable(id: "games.card.\(game.id)", order: navigationOrder,
                             revision: "\(game.name)|\(game.allCompiledApps.count)|\(game.lastBuildStatus ?? "none")",
                             row: navigationRow, column: navigationColumn,
                             cornerRadius: 10, enabled: consoleMode, action: action)
    }

    private var statusLabel: String {
        switch status {
        case .building: "Building"
        case .failed: "Build failed"
        case .readyToPlay:
            CompiledAppSelection.firstExisting(in: game.allCompiledApps) == nil ? "Game unavailable" : "Ready to play"
        case .readyToBuild: "Ready to build"
        case .notBuilt: "Not built yet"
        }
    }
}

private struct PathSettingRow: View {
    let title: String
    let detail: String
    let icon: String
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(.secondary).frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.body.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(2)
            }
            Spacer(minLength: 18)
            Button("Choose…", action: action)
                
        }
    }
}

struct GameDetailView: View {
    @EnvironmentObject private var model: AppModel
    let game: Game
    @Environment(\.dismiss) private var dismiss
    @State private var confirmFullDeletion = false
    @State private var titleDraft = ""
    @State private var showPlayback: Bool
    @State private var playbackDraft: [String: String]

    init(game: Game, showPlayback: Bool = false) {
        self.game = game
        _showPlayback = State(initialValue: showPlayback)
        _playbackDraft = State(initialValue: game.playbackSettings)
    }

    private var current: Game { model.games.first(where: { $0.id == game.id }) ?? game }
    private var isBuildingCurrentGame: Bool { model.buildGameID == current.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Text(current.name).font(.headline).lineLimit(1)
                Spacer()
                Picker("Game details tab", selection: $showPlayback) {
                    Label("Details", systemImage: "info.circle").tag(false)
                    Label("Playback", systemImage: "slider.horizontal.3").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 260)
            }

            if showPlayback {
                GamePlaybackView(game: current, draft: $playbackDraft) { dismiss() }
            } else {
                details
            }
        }
        .padding(28)
        .frame(minWidth: 900, idealWidth: 1040, maxWidth: 1200, minHeight: 560, idealHeight: 620)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 20) {
                GamePoster(game: current, isFocused: true, posterSize: 230).frame(width: 230)
                VStack(alignment: .leading, spacing: 13) {
                    HStack(spacing: 8) {
                        TextField("Library and app name", text: $titleDraft)
                            .font(.system(size: 27, weight: .bold))
                            .textFieldStyle(.plain)
                            .disabled(isBuildingCurrentGame)
                            .onSubmit {
                                guard !isBuildingCurrentGame else { return }
                                model.renameGame(current.id, to: titleDraft)
                            }
                        Button("Save") { model.renameGame(current.id, to: titleDraft) }
                            .buttonStyle(.bordered)
                            .disabled(isBuildingCurrentGame || titleDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || titleDraft == current.name)
                    }
                    Text("Used in your library and as the name of the next built app.")
                        .font(.caption).foregroundStyle(.secondary)
                    if isBuildingCurrentGame {
                        Label("Name and cover editing are locked while this game is building.", systemImage: "lock.fill")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    if let titleID = current.titleID {
                        Label(titleID, systemImage: "number").font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    buildStatusLabel
                    if let message = current.lastBuildMessage, current.lastBuildStatus != "building" {
                        Text(message).font(.callout).foregroundStyle(current.lastBuildStatus == "failed" ? Color.red : Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button { choosePoster() } label: { Label("Choose Custom Library Poster…", systemImage: "photo") }
                        .buttonStyle(.borderless)
                        .disabled(isBuildingCurrentGame)
                    Text("Changes the sharp library poster and the image used behind the game header. It does not change the built app’s icon.")
                        .font(.caption).foregroundStyle(.secondary)
                    if current.isCustomLibraryCover {
                        Toggle("Blur custom cover in the game header", isOn: Binding(
                            get: { current.blurCustomCover },
                            set: { model.setCustomCoverBlur(for: current.id, enabled: $0) }
                        ))
                        .toggleStyle(.switch)
                        .disabled(isBuildingCurrentGame)
                    }
                    Button { chooseBuildIcon() } label: {
                        Label(current.buildIconPath == nil ? "Choose Icon for Next Build…" : "Change Icon for Next Build…", systemImage: "app.dashed")
                    }
                    .buttonStyle(.borderless)
                    .disabled(isBuildingCurrentGame)
                    if current.buildIconPath != nil {
                        HStack(spacing: 8) {
                            Label("Custom icon is set for the next build.", systemImage: "checkmark.circle.fill")
                                .font(.caption).foregroundStyle(.green)
                            Button("Reset to Source Icon") { model.resetBuildIcon(for: current.id) }
                                .buttonStyle(.borderless)
                                .disabled(isBuildingCurrentGame)
                                .help("Clear the custom icon so the next build uses the icon from the game files.")
                        }
                    } else {
                        Text("The next build uses the icon provided by the source game files.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                        
                    Divider()
                    ForEach(current.allCompiledApps) { app in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(app.name).font(.subheadline.weight(.medium)).lineLimit(1)
                                Text(app.version.map { "Version \($0)" } ?? app.fileURL.path)
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Button("Play") { model.launch(app) }
                                .buttonStyle(.borderedProminent)
                                .disabled(!FileManager.default.fileExists(atPath: app.fileURL.path))
                                .help(FileManager.default.fileExists(atPath: app.fileURL.path) ? "Launch this game" : "Game unavailable: its folder or external drive could not be found")

                            Button("Locate…") { locateCompiledApp(app) }
                                .buttonStyle(.bordered)
                                .help("Update NXManager with this app's new location")
                                
                            Button { NSWorkspace.shared.activateFileViewerSelecting([app.fileURL]) } label: {
                                Image(systemName: "folder")
                            }
                            .buttonStyle(.borderless).help("Show in Finder")
                            
                        }
                    }
                    if !current.packages.isEmpty {
                        Divider()
                        ForEach(current.packages) { item in
                            HStack(spacing: 8) {
                                Image(systemName: "shippingbox").foregroundStyle(.secondary)
                                Text(item.role == "base" ? "Base Game" : item.role == "update" ? "Update" : "Package")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                            Text(item.fileURL.lastPathComponent).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                }
            }
            if model.buildGameID == current.id {
                ProgressView(value: model.buildFraction).progressViewStyle(.linear)
                HStack { Text(model.buildMessage).foregroundStyle(.secondary); Spacer();
                    Button("Cancel") { model.cancelBuild() }
                        
                }
                ScrollView {
                    Text(model.buildLog.suffix(12).joined(separator: "\n"))
                        .font(.system(.caption, design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 90)
            } else if let lines = current.lastBuildLog, !lines.isEmpty,
                      current.lastBuildStatus == "failed" || current.lastBuildStatus == "cancelled" {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Build Log").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ScrollView {
                        Text(lines.suffix(14).joined(separator: "\n"))
                            .font(.system(.caption2, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(height: 88)
                    .padding(8)
                    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                }
            }
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                if current.hasBasePackage {
                    buildActions
                } else if current.buildIconPath != nil {
                    Text("Import the original game files to rebuild with this icon.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                ViewThatFits(in: .horizontal) {
                    HStack {
                        saveFolderButton
                        locateSaveFolderButton
                        Spacer(minLength: 8)
                        removeGameButton
                        deleteGameButton
                        Button("Done") { dismiss() }
                    }
                    VStack(alignment: .trailing, spacing: 8) {
                        HStack { saveFolderButton; locateSaveFolderButton; Spacer(); Button("Done") { dismiss() } }
                        HStack { Spacer(); removeGameButton; deleteGameButton }
                    }
                }
            }
        }
        .confirmationDialog("Delete \(current.name) and all its data?", isPresented: $confirmFullDeletion, titleVisibility: .visible) {
            Button("Delete Game and Data", role: .destructive) {
                model.deleteGameCompletely(current)
                dismiss()
            }
            
            Button("Cancel", role: .cancel) {}
                
        } message: {
            Text(model.fullDeletionSummary(for: current))
        }
        .onAppear { titleDraft = current.name }
    }

    @ViewBuilder private var buildActions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                sourceBuildButton
                if current.buildIconPath != nil { customIconBuildButton }
            }
            VStack(alignment: .leading, spacing: 8) {
                sourceBuildButton.frame(maxWidth: .infinity)
                if current.buildIconPath != nil { customIconBuildButton.frame(maxWidth: .infinity) }
            }
        }
    }

    private var sourceBuildButton: some View {
        Button { model.rebuildFromSourceIcon(current) } label: {
            Label(model.buildGameID == current.id
                  ? (model.buildHasStarted ? "Building…" : "Preparing…")
                  : (current.allCompiledApps.isEmpty ? "Build from Source" : "Rebuild from Source"),
                  systemImage: current.allCompiledApps.isEmpty ? "hammer" : "arrow.uturn.backward")
        }
        .buttonStyle(.borderedProminent)
        .disabled(model.buildGameID != nil)
        .help("Build using the game’s built-in icon, with online artwork only as a NUP app-icon fallback when needed.")
    }

    private var customIconBuildButton: some View {
        Button { model.build(current) } label: {
            Label(model.buildGameID == current.id
                  ? (model.buildHasStarted ? "Building…" : "Preparing…")
                  : "Rebuild with Custom Icon", systemImage: "app.dashed")
        }
        .buttonStyle(.bordered)
        .disabled(model.buildGameID != nil)
    }

    private var saveFolderButton: some View {
        Button { model.openSaveFolder(for: current) } label: { Label("Open Save Folder", systemImage: "folder") }
            .disabled(current.titleID == nil)
    }

    private var locateSaveFolderButton: some View {
        Button { locateSaveFolder() } label: { Label("Locate Save Folder…", systemImage: "folder.badge.questionmark") }
            .disabled(current.titleID == nil || isBuildingCurrentGame)
            .help("Select the NXNative game data folder, or its save subfolder, after moving it manually")
    }

    private func locateSaveFolder() {
        let panel = NSOpenPanel()
        panel.title = "Locate Save Data for \(current.name)"
        panel.prompt = "Use This Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            model.relinkSaveFolder(for: current.id, to: url)
        }
    }

    private var removeGameButton: some View {
        Button("Remove from Library", role: .destructive) { model.removeGame(current); dismiss() }
            .disabled(model.buildGameID == current.id)
    }

    private var deleteGameButton: some View {
        Button("Delete Game and Data…", role: .destructive) { confirmFullDeletion = true }
            .disabled(model.buildGameID == current.id)
    }

    @ViewBuilder private var buildStatusLabel: some View {
        switch current.lastBuildStatus {
        case "building":
            Label("Building…", systemImage: "hammer").foregroundStyle(.orange)
        case "failed":
            Label("Build Failed", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
        case "cancelled":
            Label("Build Cancelled", systemImage: "xmark.circle").foregroundStyle(.secondary)
        default:
            if !current.allCompiledApps.isEmpty {
                Label("Ready to Play", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else if current.hasBasePackage {
                Label("Game Files Imported · Ready to Build", systemImage: "shippingbox").foregroundStyle(.secondary)
            } else {
                Label("No Game Files Imported", systemImage: "exclamationmark.circle").foregroundStyle(.orange)
            }
        }
    }

    private func choosePoster() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .jpeg]
        if panel.runModal() == .OK, let url = panel.url { model.setCover(for: current.id, from: url) }
    }

    private func chooseBuildIcon() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .jpeg]
        if panel.runModal() == .OK, let url = panel.url { model.setBuildIcon(for: current.id, from: url) }
    }

    private func locateCompiledApp(_ app: CompiledApp) {
        let panel = NSOpenPanel()
        panel.title = "Locate \(app.name)"
        panel.prompt = "Use This App"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.application]
        panel.treatsFilePackagesAsDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            model.relinkCompiledApp(app, for: current.id, to: url)
        }
    }
}

private func inferredName(_ url: URL) -> String {
    url.deletingPathExtension().lastPathComponent
        .replacingOccurrences(of: "\\s*\\[[^]]+\\]", with: "", options: .regularExpression)
        .trimmingCharacters(in: CharacterSet(charactersIn: " _-"))
}
