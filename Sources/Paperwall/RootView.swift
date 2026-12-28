import PaperwallCore
import SwiftUI

struct RootView: View {
    @Bindable var model: WallModel
    let connections: AIConnections
    let access: AIAccess
    let nearby: Nearby
    @AppStorage("showsInspector") private var showsInspector = false
    @AppStorage("welcomeVersion") private var welcomeVersion = 0
    @State private var newCategory = ""
    #if DEBUG
    @Environment(\.openSettings) private var openSettings
    #endif

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                SidebarView(model: model)
                SidebarFooter(model: model, isConnected: connections.isConnected)
            }
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
        } detail: {
            DetailView(model: model)
                .inspector(isPresented: $showsInspector) {
                    // Kept empty while it's closed, so it costs nothing to click around.
                    Group { if showsInspector { InspectorView(model: model) } }
                        .inspectorColumnWidth(min: 250, ideal: 290, max: 380)
                        .toolbar {
                            ToolbarSpacer(.flexible)
                            ToolbarItem {
                                Button("Details", systemImage: "sidebar.trailing") { showsInspector.toggle() }
                                    .help("Show or hide details")
                            }
                        }
                }
        }
        .background {
            MenuBridge(model: model)
            WallShortcuts(model: model)
        }
        .overlay(alignment: .topTrailing) { IncomingCard(nearby: nearby, model: model) }
        .animation(.snappy(duration: 0.25), value: nearby.receiving == nil)
        .sheet(item: $model.nearbyRequest) { NearbySheet(nearby: nearby, request: $0) }
        .task { await model.watch() }
        .onOpenURL { model.open($0) }
        #if DEBUG
        .task { await stageForScreenshot() }
        #endif
        .task {
            connections.refresh()
            if welcomeVersion < 1 { model.guide = .welcome }
        }
        .sheet(item: $model.guide, onDismiss: { welcomeVersion = 1 }) { guide in
            switch guide {
            case .welcome: WelcomeView(model: model, connections: connections, access: access)
            case .shortcuts: ShortcutsView()
            }
        }
        .alert("New category", isPresented: Binding(get: { model.newCategoryItems != nil }, set: { if !$0 { model.newCategoryItems = nil } }), presenting: model.newCategoryItems) { ids in
            TextField("Name", text: $newCategory)
            Button("Add") {
                if !newCategory.trimmingCharacters(in: .whitespaces).isEmpty { model.update(ids, .init(category: newCategory)) }
                newCategory = ""
            }
            Button("Cancel", role: .cancel) { newCategory = "" }
        }
        .sheet(item: $model.tagDraft) { TagEditor(model: model, draft: $0) }
        .alert("Something went wrong", isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.problem ?? "")
        }
    }
}

#if DEBUG
extension RootView {
    /// Puts the window in a state named by PAPERWALL_STAGE, for checking the interface without clicking.
    private func stageForScreenshot() async {
        let stage = ProcessInfo.processInfo.environment["PAPERWALL_STAGE"]?.split(separator: ":").map(String.init) ?? []
        guard let name = stage.first else { return }
        try? await Task.sleep(for: .seconds(1))
        switch name {
        case "select":
            model.selecting = true
            model.visible.prefix(4).forEach { model.click($0.id, []) }
        case "search": model.query = stage[1]
        case "settings": openSettings()
        case "tags":
            let ids = model.visible.map(\.id)
            for (name, picked) in [("To Do", ids[0..<3]), ("Reference", ids[2..<9]), ("Clients/Acme", ids[1..<4]), ("Clients/Acme/2026", ids[4..<6]), ("Clients/Beta", ids[6..<8])] {
                model.draftTag(for: Array(picked))
                model.tagDraft?.name = name
                model.save(model.tagDraft!)
            }
            model.tagDraft = nil
            print(model.tags.map { "\($0.name) \($0.color.rawValue) \(model.counts[.tag($0.name)] ?? 0)" })
            if let image = model.visible.first(where: { $0.kind == .image }) { model.setTag("Reference", true, on: [image.id]) }
            model.toggleFavorite(Array(ids[1..<3]))
            if stage.count > 1 { model.filter = .tag(stage[1]) }
        case "show": model.filter = .tag(stage[1])
        case "month": model.filter = .month(Month(year: Int(stage[1])!, number: Int(stage[2])!))
        case "year": model.filter = .year(Int(stage[1])!)
        case "newtag":
            if stage.count > 1 {
                for name in ["Clients/Acme/2026", "Reference"] { model.draftTag(); model.tagDraft?.name = name; model.save(model.tagDraft!) }
                model.tagDraft = nil
                try? await Task.sleep(for: .milliseconds(500))
            }
            model.draftTag(inside: stage.count > 1 ? stage[1] : nil)
        case "welcome": model.guide = .welcome
        case "connect":
            for (app, permission) in [(AIApp.cursor, AIPermission.read), (.codex, .full), (.claudeDesktop, .read), (.claudeCode, .full), (.gemini, .read)] { connections.set(permission, for: app) }
            try? await Task.sleep(for: .seconds(2))
            print(connections.entries.map { "\($0.app.rawValue)=\($0.permission.rawValue) restart=\($0.needsRestart)" }, connections.problem ?? "ok")
            fflush(nil)
            openSettings()
        case "empty": break
        case "speed": await SpeedCheck.run(model)
        case "behave": await BehaviorCheck.run(model)
        case "sheets":
            for round in 0..<8 {
                print(stage[1], round); fflush(nil)
                switch stage[1] {
                case "guide": model.guide = .welcome
                case "tag": model.draftTag()
                case "category": model.newCategoryItems = [1]
                default: model.problem = "Test"
                }
                try? await Task.sleep(for: .milliseconds(1200))
                switch stage[1] {
                case "guide": model.guide = nil
                case "tag": model.tagDraft = nil
                case "category": model.newCategoryItems = nil
                case "click":
                    // The way a person closes it: Return presses OK.
                    if let sheet = NSApp.windows.compactMap(\.attachedSheet).first,
                       let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: sheet.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) {
                        sheet.sendEvent(key)
                    }
                default: model.problem = nil
                }
                try? await Task.sleep(for: .milliseconds(900))
                if stage[1] == "click" { print(" closed", model.problem == nil) }
            }
            print("survived"); fflush(nil)
        case "watch":
            model.setFolders(adding: [stage[1]])
            for _ in 0..<14 {
                try? await Task.sleep(for: .seconds(2))
                print(model.visible.map(\.title), "picked", model.picked.count, model.problem ?? "")
                fflush(nil)
            }
        case "shortcuts": model.guide = .shortcuts
        case "kind": model.filter = stage[1] == "gifs" ? .gifs : .videos
        case "receive": model.nearbyRequest = NearbyRequest(pane: .receive, items: model.nearbyDefault)
            for _ in 0..<6 {
                try? await Task.sleep(for: .seconds(1))
                print("receiving", nearby.isReceiving, "cannot", nearby.cannotReceive, "by address", nearby.isReceivingByAddress, "cannot", nearby.cannotReceiveByAddress); fflush(nil)
            }
        case "send":
            // send:<cards>:<seconds to stay on each step>
            if stage.count > 3 { model.filter = .videos }
            model.sendNearby(Array(model.visible.map(\.id).prefix(Int(stage[1])!)))
            let pause = Double(stage[2])!
            for _ in 0..<40 where nearby.devices.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }
            print("found", nearby.devices.map(\.name), "blocked", nearby.isBlocked); fflush(nil)
            // PAPERWALL_ADDRESS sends by address instead.
            guard let device = ProcessInfo.processInfo.environment["PAPERWALL_ADDRESS"].flatMap(ShareDevice.init(address:)) ?? nearby.devices.first else { return }
            try? await Task.sleep(for: .seconds(pause))
            let started = ContinuousClock.now
            nearby.send(model.nearbyRequest!.items, to: device)
            while nearby.sending?.isActive == true {
                if case .comparing(let name, let code) = nearby.sending {
                    print("compare", name, code); fflush(nil)
                    try? await Task.sleep(for: .seconds(pause))
                    nearby.codesMatch()
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
            print("ended", String(describing: nearby.sending), started.duration(to: .now)); fflush(nil)
        case "accept":
            let pause = Double(stage[1])!
            while !Task.isCancelled {
                if case .asking(let request, let isKnown) = nearby.receiving {
                    print("asked", request.session.peer.name, request.count, request.bytes, request.session.code, "known", isKnown); fflush(nil)
                    try? await Task.sleep(for: .seconds(pause + 1))
                    nearby.accept(always: true)
                }
                if case .finished(let name, let count) = nearby.receiving {
                    print("got", count, "from", name); fflush(nil)
                    try? await Task.sleep(for: .seconds(3))
                    if stage.count > 2 { model.showReceived(); nearby.dismissReceiving() }
                    print("wall", model.visible.map { "\($0.kind) \($0.title) [\($0.category)] \($0.tags) cover \($0.cover.isEmpty ? "no" : "yes")" }, "picked", model.picked.count); fflush(nil)
                    return
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        case "import":
            model.importFiles(stage.dropFirst().map { URL(filePath: $0) })
            try? await Task.sleep(for: .seconds(3))
            print("picked", model.picked.compactMap(model.item).map { "\($0.kind) \($0.title)" }, "problem", model.problem ?? "none")
            fflush(nil)
            model.problem = nil
        case "arrows":
            func press(_ key: Int, _ code: UInt16, _ times: Int) async {
                let text = String(UnicodeScalar(key)!), started = ContinuousClock.now
                for _ in 0..<times {
                    guard let window = NSApp.windows.first(where: \.isVisible),
                          let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.function, .numericPad], timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) else { return }
                    window.sendEvent(event)
                    try? await Task.sleep(for: .milliseconds(15))
                }
                print(started.duration(to: .now), times, "presses:", model.selected.map { "\($0.month?.description ?? "none") #\(model.visible.firstIndex(of: $0) ?? -1)" } ?? "nothing")
                fflush(nil)
            }
            await press(NSDownArrowFunctionKey, 125, 1)
            await press(NSRightArrowFunctionKey, 124, 2)
            await press(NSDownArrowFunctionKey, 125, 25)
            await press(NSDownArrowFunctionKey, 125, 120)
            await press(NSUpArrowFunctionKey, 126, 14)
        case "page":
            model.query = stage[1]
            try? await Task.sleep(for: .seconds(1))
            model.open(Int64(stage[2])!)
        case "tabs":
            // tabs:<how many>:<which one to show, 0 is the wall>
            let pages = model.visible.filter { $0.kind == .page }.prefix(Int(stage[1])! - 2), others = model.visible.filter { $0.kind != .page }.prefix(2)
            for item in Array(pages) + others { model.open(item.id); try? await Task.sleep(for: .milliseconds(400)) }
            model.showTab(Int(stage[2])!)
        case "keys":
            let ids = model.visible.map(\.id)
            func log(_ step: String) { print(step, model.picked.compactMap(ids.firstIndex), "details", model.selected.flatMap { ids.firstIndex(of: $0.id) } ?? -1) }
            model.click(ids[2], []); log("click 2:")
            model.click(ids[5], .shift); log("shift 5:")
            model.click(ids[3], .command); log("command 3:")
            model.click(ids[9], .command); log("command 9:")
            print("targets inside", model.targets(for: ids[9]).count, "outside", model.targets(for: ids[20]).count)
            model.query = "paywall"
            try? await Task.sleep(for: .seconds(1))
            print("after search", model.picked.count, "of", model.visible.count)
            model.query = ""
            try? await Task.sleep(for: .seconds(1))
            model.selectAll(); print("all", model.picked.count)
            model.clearSelection(); print("cleared", model.picked.count, model.selected == nil)
            exit(0)
        default: break
        }
        if ProcessInfo.processInfo.environment["PAPERWALL_DARK"] == "1" { NSApp.appearance = NSAppearance(named: .darkAqua) }
    }
}
#endif

struct SidebarView: View {
    @Bindable var model: WallModel
    @State private var renaming: String?
    @State private var newName = ""
    @State private var deletingTag: String?
    @AppStorage("showsTags") private var showsTags = true
    @AppStorage("showsDates") private var showsDates = true
    @AppStorage("showsCategories") private var showsCategories = true
    @AppStorage("showsFolders") private var showsFolders = true

    var body: some View {
        List(selection: Binding(get: { model.current == nil ? model.filter : nil }, set: { if let filter = $0 { model.show(filter) } })) {
            Section("Library") {
                row(.all, "square.grid.2x2")
                row(.pages, "doc.richtext")
                row(.images, "photo.on.rectangle")
                row(.gifs, "photo.stack")
                row(.videos, "film")
                row(.favorites, "star")
                    .dropDestination(for: URL.self) { urls, _ in model.drop(urls, .init(favorite: true)) }
                if model.counts[.review, default: 0] > 0 { row(.review, "tray") }
                if model.counts[.hidden, default: 0] > 0 { row(.hidden, "eye.slash") }
            }
            Section("Tags", isExpanded: $showsTags) {
                ForEach(model.tagTree) { TagBranch(model: model, node: $0, deleting: $deletingTag) }
                Button("New Tag…", systemImage: "plus") { model.draftTag() }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
            Section("Dates", isExpanded: $showsDates) {
                row(.today, "sun.max")
                row(.week, "calendar.badge.clock")
                ForEach(model.years) { group in
                    YearRows(group: group, counts: model.counts, startsOpen: group == model.years.first)
                }
                if model.counts[.undated, default: 0] > 0 { row(.undated, "calendar.badge.exclamationmark") }
            }
            Section("Categories", isExpanded: $showsCategories) {
                ForEach(model.categories) { category in
                    SidebarRow(title: category.name, icon: "folder", count: category.count)
                        .tag(WallFilter.category(category.name))
                        .contextMenu {
                            Button("Send to Nearby Mac…") { model.sendNearby(.category(category.name)) }
                            Divider()
                            Button("Rename…") {
                                newName = category.name
                                renaming = category.name
                            }
                        }
                }
            }
            Section("Folders", isExpanded: $showsFolders) {
                ForEach(model.sources) { source in
                    SidebarRow(title: source.name, icon: "externaldrive", count: model.counts[.folder(source.path), default: 0])
                        .tag(WallFilter.folder(source.path))
                        .help(source.path)
                        .contextMenu {
                            Button("Send to Nearby Mac…") { model.sendNearby(.folder(source.path)) }
                            Divider()
                            Button("Show in Finder") { model.reveal(source.path) }
                            Toggle("Include Images and Videos", isOn: Binding(get: { source.includeImages }, set: { model.setImages($0, in: source) }))
                            Divider()
                            Button("Stop Scanning") { model.removeSource(source) }
                        }
                }
                Button("Add Folder…", systemImage: "plus") { model.chooseFolder() }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .alert("Rename category", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") { if let renaming { model.renameCategory(renaming, to: newName) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Use an existing name to merge the two.")
        }
        .confirmationDialog("Delete the tag “\(deletingTag.map(PaperwallCore.Tag.path) ?? "")”?", isPresented: Binding(get: { deletingTag != nil }, set: { if !$0 { deletingTag = nil } }), presenting: deletingTag) { name in
            Button("Delete Tag", role: .destructive) { model.deleteTag(name) }
        } message: { name in
            if model.tags.contains(where: { $0.parent == name }) {
                Text("The tags inside it are deleted too. They will be removed from \(model.counts[.tag(name), default: 0]) items. The items stay on your wall.")
            } else {
                Text("It will be removed from \(model.counts[.tag(name), default: 0]) items. The items stay on your wall.")
            }
        }
    }

    private func row(_ filter: WallFilter, _ icon: String) -> some View {
        SidebarRow(title: filter.title, icon: icon, count: model.counts[filter, default: 0]).tag(filter)
    }
}

private struct SidebarFooter: View {
    let model: WallModel
    let isConnected: Bool
    @AppStorage("settingsTab") private var tab = SettingsTab.general
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        HStack {
            Button(isConnected ? "AI Connected" : "Connect AI", systemImage: "sparkles") { show(.ai) }
            Spacer()
            Button("Nearby Macs", systemImage: "laptopcomputer.and.arrow.down") { model.sendNearby() }
                .labelStyle(.iconOnly)
                .help("Send cards to a nearby Mac, or receive them")
                .padding(.trailing, 6)
            Button("Settings", systemImage: "gearshape") { show(.general) }
                .labelStyle(.iconOnly)
                .help("Settings")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private func show(_ tab: SettingsTab) {
        self.tab = tab
        openSettings()
    }
}

private struct YearRows: View {
    let group: YearGroup
    let counts: [WallFilter: Int]
    @State private var isOpen: Bool

    init(group: YearGroup, counts: [WallFilter: Int], startsOpen: Bool) {
        self.group = group
        self.counts = counts
        _isOpen = State(initialValue: startsOpen)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $isOpen) {
            ForEach(group.months, id: \.self) { month in
                Text(month.name)
                    .badge(Text(counts[.month(month), default: 0], format: .number).monospacedDigit())
                    .tag(WallFilter.month(month))
            }
        } label: {
            SidebarRow(title: String(group.year), icon: "calendar", count: counts[.year(group.year), default: 0])
                .tag(WallFilter.year(group.year))
        }
    }
}

/// A tag with the ones inside it, like a folder.
private struct TagBranch: View {
    let model: WallModel
    let node: TagNode
    @Binding var deleting: String?
    @State private var isOpen = true

    var body: some View {
        if node.children.isEmpty { row } else {
            DisclosureGroup(isExpanded: $isOpen) {
                ForEach(node.children) { TagBranch(model: model, node: $0, deleting: $deleting) }
            } label: { row }
        }
    }

    private var row: some View {
        let tag = node.tag
        return TagRow(tag: tag, count: model.counts[.tag(tag.name), default: 0])
            .tag(WallFilter.tag(tag.name))
            .dropDestination(for: URL.self) { urls, _ in model.drop(urls, .init(addTags: [tag.name])) }
            .contextMenu {
                Button("New Tag Inside…") { model.draftTag(inside: tag.name) }
                Button("Send to Nearby Mac…") { model.sendNearby(.tag(tag.name)) }
                Divider()
                Button("Edit Tag…") { model.editTag(tag) }
                Button("Delete Tag…") { deleting = tag.name }
            }
    }
}

private struct TagRow: View {
    let tag: PaperwallCore.Tag
    let count: Int

    var body: some View {
        Label {
            Text(tag.leaf)
        } icon: {
            Circle().fill(Color(nsColor: tag.color.nsColor)).frame(width: 11, height: 11)
        }
        .badge(Text(count, format: .number).monospacedDigit())
    }
}

private struct SidebarRow: View {
    let title: String
    let icon: String
    let count: Int

    var body: some View {
        Label(title, systemImage: icon)
            .badge(Text(count, format: .number).monospacedDigit())
    }
}
