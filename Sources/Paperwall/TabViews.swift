import PaperwallCore
import SwiftUI

/// The wall and the open tabs. Tabs stay loaded behind the one on screen, so switching is instant and pages keep their place.
struct DetailView: View {
    @Bindable var model: WallModel
    @AppStorage("cardWidth") private var cardWidth = 250.0
    @AppStorage("groupsByMonth") private var groupsByMonth = true
    @FocusState private var searching: Bool

    private var item: Item? { model.current.flatMap(model.item) }

    var body: some View {
        VStack(spacing: 0) {
            if !model.tabs.isEmpty { TabStrip(model: model) }
            ZStack {
                WallView(model: model, isActive: model.current == nil)
                    .shown(model.current == nil)
                // In tab order, so using a tab never moves the others' views around.
                ForEach(model.tabs.filter(model.awake.contains), id: \.self) { id in
                    PreviewView(model: model, id: id, isActive: model.current == id)
                        .shown(model.current == id)
                }
            }
        }
        .background(Theme.wall)
        .navigationTitle(model.current == nil ? (model.filter ?? .all).title : item?.title ?? "")
        .navigationSubtitle(model.current == nil ? wallSubtitle : itemSubtitle)
        .searchable(text: $model.query, prompt: "Titles, page text, words in images")
        .searchFocused($searching)
        .onChange(of: model.findRequests) { searching = true }
        .toolbar {
            if let item { PreviewToolbar(model: model, item: item) } else { wallToolbar }
        }
    }

    @ToolbarContentBuilder
    private var wallToolbar: some ToolbarContent {
        ToolbarItem {
            Menu("Add", systemImage: "plus") {
                Button("Import Files…") { model.chooseImports() }
                Button("Import from Clipboard") { model.paste() }
                Divider()
                Button("Add Folder…") { model.chooseFolder() }
            }
            .menuIndicator(.hidden)
            .help("Import files or add a folder")
        }
        ToolbarItem {
            Slider(value: $cardWidth, in: 170...440) { Text("Card size") }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 110)
                .padding(.horizontal, 8)
                .help("Card size")
        }
        ToolbarItem {
            Menu {
                Picker("Sort", selection: $model.sort) {
                    ForEach(WallSort.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                Toggle("Group by Month", isOn: $groupsByMonth)
                    .disabled(model.sort == .name)
            } label: {
                Text(model.sort.title)
            }
            .help("Sort")
        }
        ToolbarItem {
            Toggle("Select", systemImage: "checkmark.circle", isOn: $model.selecting)
                .help("Pick several cards to tag, move or export")
        }
        ToolbarItem {
            Button("Scan Now", systemImage: "arrow.clockwise") { model.scan() }
                .disabled(model.activity != nil)
                .help("Look for new and changed files")
        }
    }

    private var wallSubtitle: String {
        if let activity = model.activity { return activity }
        let items = String(localized: "\(model.visible.count) items")
        if let quiet = model.backgroundActivity, !quiet.isEmpty { return String(localized: "\(items), \(quiet)") }
        guard let scan = model.lastScan else { return items }
        let time = scan.formatted(.relative(presentation: .named).locale(.interface))
        return String(localized: "\(items), updated \(time)")
    }

    private var itemSubtitle: String {
        guard let item else { return "" }
        guard let version = model.versions[item.id] else { return item.category }
        return String(localized: "Older version, \(version.date.formatted(.dateTime.year().month(.abbreviated).day().locale(.interface)))")
    }
}

private extension View {
    /// Hides a layer without unloading it.
    func shown(_ isShown: Bool) -> some View {
        opacity(isShown ? 1 : 0)
            .allowsHitTesting(isShown)
            .accessibilityHidden(!isShown)
    }
}

/// Like a browser's tab bar, with the wall always first.
private struct TabStrip: View {
    let model: WallModel
    @State private var width = 0.0

    var body: some View {
        let tabWidth = min(200, max(96, (width - 150) / Double(max(1, model.tabs.count)) - 4))
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    TabButton(title: (model.filter ?? .all).title, icon: "square.grid.2x2", isActive: model.current == nil) { model.showWall() }
                        .frame(maxWidth: 140)
                        .fixedSize(horizontal: true, vertical: false)
                        .help("Back to the wall")
                    ForEach(model.tabs, id: \.self) { id in
                        if let item = model.item(id) {
                            TabButton(title: item.title, icon: item.kind.icon, isActive: model.current == id, close: { model.close(id) }) { model.open(id) }
                                .frame(width: tabWidth)
                                .help(item.title)
                                .contextMenu {
                                    Button("Close Tab") { model.close(id) }
                                    Button("Close Other Tabs") { model.closeTabs(except: id) }
                                        .disabled(model.tabs.count < 2)
                                    Button("Close All Tabs") { model.closeTabs() }
                                }
                                .draggable("paperwall-tab:\(id)")
                                .dropDestination(for: String.self) { dropped, _ in
                                    guard let moved = dropped.first?.split(separator: ":"), moved.first == "paperwall-tab", let other = moved.last.flatMap({ Item.ID($0) }) else { return false }
                                    model.moveTab(other, to: id)
                                    return true
                                }
                                .id(id)
                        }
                    }
                }
                .padding(.horizontal, 10)
            }
            .scrollIndicators(.never)
            .onChange(of: model.current) { if let id = model.current { reader.scrollTo(id) } }
        }
        .frame(height: 38)
        .onGeometryChange(for: Double.self, of: { Double($0.size.width) }) { width = $0 }
        .overlay(alignment: .bottom) { Divider() }
    }
}

private struct TabButton: View {
    let title: String
    let icon: String
    let isActive: Bool
    var close: (() -> Void)?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon).imageScale(.small).foregroundStyle(.secondary)
                Text(title).lineLimit(1)
                if close != nil { Spacer(minLength: 16) }
            }
            .font(.system(size: 12))
            .foregroundStyle(isActive ? .primary : .secondary)
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(.primary.opacity(isActive ? 0.1 : hovering ? 0.05 : 0), in: .rect(cornerRadius: 7))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) {
            if let close, hovering || isActive {
                Button("Close Tab", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(.rect)
                    .padding(.trailing, 4)
            }
        }
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

private extension ItemKind {
    var icon: String {
        switch self {
        case .page: "doc.richtext"
        case .image: "photo"
        case .set: "square.stack"
        case .gif: "photo.stack"
        case .video: "film"
        }
    }
}

/// The same shortcuts as in the menus. A menu only catches up with the wall when it's opened, so a shortcut for an item
/// that was dimmed the last time would do nothing.
struct WallShortcuts: View {
    let model: WallModel

    var body: some View {
        Group {
            Button("Add to Favorites") { model.toggleFavorite(model.picked) }
                .keyboardShortcut("d")
                .disabled(model.selection.isEmpty)
            Button("Reopen Closed Tab") { model.reopenTab() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
            ForEach(1..<9) { position in
                Button("Tabs") { model.showTab(position) }
                    .keyboardShortcut(KeyEquivalent(Character("\(position + 1)")))
            }
        }
        .hidden()
        .accessibilityHidden(true)
        .task {
            // Control-Tab usually moves between text fields and links, so the page on screen would take it first.
            let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard event.keyCode == 48, event.modifierFlags.contains(.control), !event.modifierFlags.contains(.command), !model.tabs.isEmpty,
                      let window = event.window, window.isWall else { return event }
                model.stepTab(event.modifierFlags.contains(.shift) ? -1 : 1)
                return nil
            }
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
            monitor.map(NSEvent.removeMonitor)
        }
    }
}

private extension NSWindow {
    /// The main window, with nothing in front of it.
    var isWall: Bool { identifier?.rawValue == "wall" && attachedSheet == nil }
}

/// Menu commands for tabs, with the shortcuts people know from their browser.
struct TabCommands: Commands {
    let model: WallModel

    var body: some Commands {
        CommandGroup(replacing: .saveItem) { CloseItem(model: model) }
        CommandMenu("Tabs") { TabItems(model: model) }
    }
}

private struct CloseItem: View {
    let model: WallModel
    @FocusedValue(\.wallMenu) private var state

    var body: some View {
        Button(state?.current == nil ? "Close Window" : "Close Tab") {
            // Settings has its own window, and tabs only belong to the wall.
            if let id = model.current, NSApp.keyWindow?.isWall == true {
                model.close(id)
            } else { NSApp.keyWindow?.performClose(nil) }
        }
        .keyboardShortcut("w")
    }
}

private struct TabItems: View {
    let model: WallModel
    @FocusedValue(\.wallMenu) private var state

    var body: some View {
        Button("Show Next Tab") { model.stepTab(1) }
            .keyboardShortcut(.tab, modifiers: .control)
            .disabled(state?.tabs.isEmpty != false)
        Button("Show Previous Tab") { model.stepTab(-1) }
            .keyboardShortcut(.tab, modifiers: [.control, .shift])
            .disabled(state?.tabs.isEmpty != false)
        Divider()
        Button("Reopen Closed Tab") { model.reopenTab() }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .disabled(state?.canReopenTab != true)
        Button("Close Other Tabs") { model.closeTabs(except: model.current) }
            .disabled(state?.current == nil || (state?.tabs.count ?? 0) < 2)
        Button("Close All Tabs") { model.closeTabs() }
            .disabled(state?.tabs.isEmpty != false)
        Divider()
        Button("Wall") { model.showWall() }
            .keyboardShortcut("1")
        ForEach(Array((state?.tabs ?? []).prefix(8).enumerated()), id: \.element.id) { index, tab in
            Button(tab.title) { model.open(tab.id) }
                .keyboardShortcut(KeyEquivalent(Character("\(index + 2)")))
        }
    }
}
