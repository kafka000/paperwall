import AppKit
import PaperwallCore
import SwiftUI

@main
struct PaperwallApp: App {
    @State private var model: WallModel
    @State private var access = AIAccess()
    @State private var connections = AIConnections()
    @State private var nearby: Nearby

    init() {
        let model = WallModel()
        _model = State(initialValue: model)
        _nearby = State(initialValue: Nearby(model: model))
    }

    var body: some Scene {
        Window("Paperwall", id: "wall") {
            RootView(model: model, connections: connections, access: access, nearby: nearby)
                .frame(minWidth: 820, minHeight: 540)
                .task {
                    access.resume()
                    nearby.listen()
                }
        }
        .handlesExternalEvents(matching: ["*"])
        .defaultSize(width: 1440, height: 920)
        .commands {
            SidebarCommands()
            InspectorCommands()
            TabCommands(model: model)
            WallCommands(model: model)
        }
        Settings { SettingsView(model: model, access: access, connections: connections, nearby: nearby) }
    }
}

/// What the menus show about the wall. The menu bar only follows focused values, not the model itself,
/// and reading the model where the menus are declared would redraw every window with each click.
struct MenuState: Equatable {
    struct Mark: Equatable { let favorite: Bool, tags: [String] }
    struct Tab: Equatable, Identifiable { let id: Item.ID, title: String }
    let picked: [Item.ID]
    let marks: [Mark]
    let tags: [PaperwallCore.Tag]
    let isBusy: Bool
    let tabs: [Tab]
    let current: Item.ID?
    let canReopenTab: Bool

    @MainActor
    init(_ model: WallModel) {
        picked = model.picked
        let items = picked.compactMap(model.item)
        marks = items.map { Mark(favorite: $0.favorite, tags: $0.tags) }
        tags = model.tags
        isBusy = model.activity != nil
        tabs = model.tabs.map { Tab(id: $0, title: model.item($0)?.title ?? "") }
        current = model.current
        canReopenTab = model.canReopenTab
    }

    var allFavorite: Bool { !marks.isEmpty && marks.allSatisfy(\.favorite) }
}

extension FocusedValues {
    @Entry var wallMenu: MenuState?
}

/// Tells the menu bar what the wall is showing, without anything else in the window having to update.
struct MenuBridge: View {
    let model: WallModel
    var body: some View { Color.clear.focusedSceneValue(\.wallMenu, MenuState(model)) }
}

private struct WallCommands: Commands {
    let model: WallModel

    var body: some Commands {
        CommandGroup(after: .newItem) { AddItems(model: model) }
        CommandGroup(after: .importExport) { CardItems(model: model) }
        CommandGroup(after: .textEditing) {
            Button("Find") { model.find() }.keyboardShortcut("f")
        }
        CommandGroup(replacing: .help) {
            Button("Welcome to Paperwall") { model.guide = .welcome }
            Button("Keyboard Shortcuts") { model.guide = .shortcuts }
        }
    }
}

private struct AddItems: View {
    let model: WallModel
    @FocusedValue(\.wallMenu) private var state

    var body: some View {
        Button("Import Files…") { model.chooseImports() }
            .keyboardShortcut("i")
        Button("Import from Clipboard") { model.paste() }
            .keyboardShortcut("v", modifiers: [.command, .shift])
        Divider()
        Button("Add Folder…") { model.chooseFolder() }
            .keyboardShortcut("o")
        Button("Scan Now") { model.scan() }
            .keyboardShortcut("r")
            .disabled(state?.isBusy == true)
    }
}

private struct CardItems: View {
    let model: WallModel
    @FocusedValue(\.wallMenu) private var state

    var body: some View {
        let isEmpty = state?.picked.isEmpty != false
        Button(state?.allFavorite == true ? "Remove from Favorites" : "Add to Favorites") { model.toggleFavorite(model.picked) }
            .keyboardShortcut("d")
            .disabled(isEmpty)
        Menu("Tags") { TagButtons(model: model, ids: state?.picked ?? []) }
            .disabled(isEmpty)
        Menu("Export") { ExportButtons(model: model, ids: state?.picked ?? []) }
            .disabled(isEmpty || state?.isBusy == true)
        Divider()
        Button("Send to Nearby Mac…") { model.sendNearby() }
            .keyboardShortcut("d", modifiers: [.command, .shift])
        Button("Receive from Nearby Mac…") { model.nearbyRequest = NearbyRequest(pane: .receive, items: model.nearbyDefault) }
    }
}

extension Locale {
    /// Dates and sizes follow the language the interface is showing, not the region of the Mac.
    static let interface = Locale(identifier: Bundle.main.preferredLocalizations.first?.hasPrefix("zh") == true ? "zh_CN" : "en_US")
}

enum Theme {
    /// Warm paper in light mode, warm charcoal in dark mode, so covers carry the color.
    static let wall = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.092, green: 0.089, blue: 0.085, alpha: 1)
            : NSColor(srgbRed: 0.965, green: 0.961, blue: 0.953, alpha: 1)
    })
    static let placeholder = Color.primary.opacity(0.05)
    static let radius = 14.0
    static let gap = 18.0
}
