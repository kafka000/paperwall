import AppKit
import Observation
import PaperwallCore
import UniformTypeIdentifiers

enum WallFilter: Hashable {
    case all, pages, images, gifs, videos, favorites, review, hidden
    case category(String)
    case folder(String)
    case tag(String)
    case today, week, undated
    case year(Int)
    case month(Month)

    var title: String {
        switch self {
        case .all: String(localized: "All")
        case .pages: String(localized: "Web Pages")
        case .images: String(localized: "Images")
        case .gifs: String(localized: "GIFs")
        case .videos: String(localized: "Videos")
        case .favorites: String(localized: "Favorites")
        case .review: String(localized: "Uncategorized")
        case .hidden: String(localized: "Hidden")
        case .category(let name): name
        case .folder(let path): URL(filePath: path).lastPathComponent
        case .tag(let name): Tag.path(name)
        case .today: String(localized: "Today")
        case .week: String(localized: "Last 7 Days")
        case .undated: String(localized: "No Date")
        case .year(let year): String(year)
        case .month(let month): month.title
        }
    }

    /// Already a single stretch of time, so splitting it by month adds nothing.
    var isShortSpan: Bool {
        switch self {
        case .today, .week, .month, .undated: true
        default: false
        }
    }

    func includes(_ item: Item) -> Bool {
        if self == .hidden { return item.hidden }
        guard !item.hidden else { return false }
        return switch self {
        case .all, .hidden: true
        case .pages: item.kind == .page
        case .images: item.kind == .image || item.kind == .set
        case .gifs: item.kind == .gif
        case .videos: item.kind == .video
        case .favorites: item.favorite
        case .review: item.needsReview
        case .category(let name): item.category == name
        case .folder(let path): item.path.hasPrefix(path + "/")
        case .tag(let name): item.tags.contains { Tag.contains(name, $0) }
        case .today: Month.calendar.isDateInToday(item.date)
        case .week: item.date >= Self.weekStart
        case .undated: item.month == nil
        case .year(let year): item.month?.year == year
        case .month(let month): item.month == month
        }
    }
}

extension WallFilter {
    static var weekStart: Date {
        let today = Month.calendar.startOfDay(for: .now)
        return Month.calendar.date(byAdding: .day, value: -6, to: today) ?? today
    }
}

/// One year in the sidebar, with the months that have something in them.
struct YearGroup: Identifiable, Equatable {
    let year: Int
    let months: [Month]
    var id: Int { year }
}

/// Help shown over the wall.
enum Guide: String, Identifiable {
    case welcome, shortcuts
    var id: Self { self }
}

enum WallSort: String, CaseIterable, Identifiable {
    case newest, oldest, name
    var id: Self { self }
    var title: LocalizedStringResource {
        switch self {
        case .newest: "Newest First"
        case .oldest: "Oldest First"
        case .name: "Name"
        }
    }
}

@MainActor
@Observable
final class WallModel {
    private(set) var visible: [Item] = [] { didSet { visibleVersion += 1 } }
    /// Goes up whenever the cards in view may have changed, which is quicker to compare than the cards.
    @ObservationIgnored private(set) var visibleVersion = 0
    private(set) var categories: [CategoryCount] = []
    /// Every tag, each followed by the ones inside it.
    private(set) var tags: [Tag] = []
    private(set) var tagTree: [TagNode] = []
    private(set) var years: [YearGroup] = []
    private(set) var sources: [Source] = []
    private(set) var counts: [WallFilter: Int] = [:]
    /// The card shown in the details panel.
    private(set) var selected: Item?
    private(set) var selection: Set<Item.ID> = []
    /// Click-to-pick mode, for choosing several cards without holding a key.
    var selecting = false { didSet { if !selecting, oldValue { select(selected?.id) } } }
    /// The words around each search match.
    private(set) var passages: [Item.ID: String] = [:]
    private(set) var lastScan: Date?
    /// What is happening right now, or nil when idle.
    private(set) var activity: String?
    /// Quiet work that doesn't get in the way of scanning.
    private(set) var backgroundActivity: String?
    var problem: String?
    /// The tag being made or edited, which opens the tag sheet.
    var tagDraft: TagDraft?
    var guide: Guide?
    var nearbyRequest: NearbyRequest?
    /// Cards waiting for the name of a new category.
    var newCategoryItems: [Item.ID]?
    /// A card the wall should scroll to.
    private(set) var revealed: Item.ID?
    /// Goes up each time Find is chosen, which moves focus to the search field.
    private(set) var findRequests = 0

    var filter: WallFilter? = .all { didSet { if filter != oldValue { refresh() } } }
    var sort: WallSort = .newest { didSet { refresh() } }
    var query = "" { didSet { if query != oldValue { scheduleSearch() } } }
    /// Items open in tabs, and the one on screen. nil means the wall.
    private(set) var tabs: [Item.ID] = [] { didSet { if tabs != oldValue { UserDefaults.standard.set(tabs.map(Int.init), forKey: "tabs") } } }
    private(set) var current: Item.ID?
    /// Tabs that are kept ready, most recent first. Older ones load again when they're picked.
    private(set) var awake: [Item.ID] = []
    /// The older version a tab is showing.
    var versions: [Item.ID: Item.Version] = [:]
    private var closedTabs: [Item.ID] = []
    var canReopenTab: Bool { !closedTabs.isEmpty }

    @ObservationIgnored private var items: [Item] = [] { didSet { byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) }) } }
    @ObservationIgnored private var byID: [Item.ID: Item] = [:]
    @ObservationIgnored private var tagsByName: [String: Tag] = [:]
    @ObservationIgnored private var matches: Set<Int64>?
    @ObservationIgnored private var anchor: Item.ID?
    @ObservationIgnored private var searching: Task<Void, Never>?
    @ObservationIgnored private var changeToken = 0
    @ObservationIgnored private var loadedDay = Date.distantPast
    @ObservationIgnored private var isScanning = false
    @ObservationIgnored private var scanAgain = false
    @ObservationIgnored private var imported: [String] = []
    @ObservationIgnored private var arrivals: [ReceivedItem] = []
    @ObservationIgnored private var lastArrivals: [String] = []
    @ObservationIgnored private var watcher: FolderWatcher?
    /// Off means the wall only changes when Scan Now is chosen.
    var updatesItself = UserDefaults.standard.object(forKey: "updatesItself") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(updatesItself, forKey: "updatesItself")
            watchFolders()
            if updatesItself { scan(quietly: true) }
        }
    }
    @ObservationIgnored let library: Library?

    init() {
        do { library = try Library() } catch {
            library = nil
            problem = error.localizedDescription
        }
        reload()
        tabs = (UserDefaults.standard.array(forKey: "tabs") as? [Int] ?? []).map(Item.ID.init).filter { byID[$0] != nil }
    }

    // MARK: Loading

    func reload() {
        guard let library else { return }
        do {
            items = try library.items(includeHidden: true)
            set(\.sources, try library.sources())
            set(\.tagTree, TagNode.tree(try library.tags()))
            set(\.tags, tagTree.flatMap(\.flat))
            tagsByName = Dictionary(uniqueKeysWithValues: tags.map { ($0.name, $0) })
            loadedDay = Month.calendar.startOfDay(for: .now)
            set(\.lastScan, library.lastScan())
            recount()
            if !query.isEmpty { apply(try library.search(query)) }
            refresh()
        } catch { problem = error.localizedDescription }
    }

    /// One pass over the cards, however many tags and folders there are.
    private func recount() {
        let shown = items.filter { !$0.hidden }
        set(\.categories, Library.count(shown))
        var counts: [WallFilter: Int] = [.all: shown.count, .hidden: items.count - shown.count]
        let folders = sources.map { (WallFilter.folder($0.path), $0.path + "/") }
        let today = Month.calendar.startOfDay(for: .now), tomorrow = Month.calendar.date(byAdding: .day, value: 1, to: today) ?? .distantFuture
        let week = WallFilter.weekStart
        var months: [Month: Int] = [:]
        for item in shown {
            func add(_ filter: WallFilter) { counts[filter, default: 0] += 1 }
            switch item.kind {
            case .page: add(.pages)
            case .image, .set: add(.images)
            case .gif: add(.gifs)
            case .video: add(.videos)
            }
            if item.favorite { add(.favorites) }
            if item.needsReview { add(.review) }
            if item.date >= today, item.date < tomorrow { add(.today) }
            if item.date >= week { add(.week) }
            if let month = item.month { months[month, default: 0] += 1 } else { add(.undated) }
            for (filter, prefix) in folders where item.path.hasPrefix(prefix) { add(filter) }
            for tag in Set(item.tags.flatMap(Tag.lineage)) { add(.tag(tag)) }
        }
        for (month, count) in months {
            counts[.month(month)] = count
            counts[.year(month.year), default: 0] += count
        }
        set(\.years, Dictionary(grouping: months.keys, by: \.year)
            .map { YearGroup(year: $0.key, months: $0.value.sorted(by: >)) }
            .sorted { $0.year > $1.year })
        set(\.counts, counts)
    }

    /// Setting a property redraws everything that shows it, even when the value is the same.
    private func set<Value: Equatable>(_ property: ReferenceWritableKeyPath<WallModel, Value>, _ value: Value) {
        if self[keyPath: property] != value { self[keyPath: property] = value }
    }

    private func refresh() {
        let filter = filter ?? .all
        var result = items.filter { item in
            filter.includes(item) && (matches.map { hits in hits.contains(item.id) || item.versions.contains { hits.contains($0.id) } } ?? true)
        }
        switch sort {
        case .newest: break
        case .oldest: result.reverse()
        case .name: result.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
        if matches != nil, sort == .newest { result = Library.ranked(result, for: query) }
        if result != visible { visible = result }
        if let id = selected?.id { selected = byID[id] }
        // Only cards on screen stay picked, so an export never includes something out of sight.
        selection.formIntersection(visible.map(\.id))
    }

    private func apply(_ hits: [Int64: String]?) {
        matches = hits.map { Set($0.keys) }
        passages = hits ?? [:]
        visibleVersion += 1
    }

    private func scheduleSearch() {
        searching?.cancel()
        current = nil
        searching = Task {
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            let text = query, library = library
            let hits = text.trimmingCharacters(in: .whitespaces).isEmpty ? nil : try? await Task.detached { try library?.search(text) }.value
            guard !Task.isCancelled else { return }
            apply(hits)
            refresh()
        }
    }

    /// Picks up changes an AI tool made through the MCP server while the app is open.
    func watch() async {
        guard let library else { return }
        changeToken = library.changeToken()
        watchFolders()
        if !sources.isEmpty, updatesItself || lastScan == nil { scan(quietly: lastScan != nil) } else { makeCovers() }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            let token = library.changeToken()
            // "Today" moves on at midnight even when nothing else changes.
            if token != changeToken || !Month.calendar.isDateInToday(loadedDay) {
                changeToken = token
                reload()
            }
        }
    }

    func item(_ id: Item.ID) -> Item? { byID[id] }

    func find() {
        showWall()
        findRequests += 1
    }

    // MARK: Tabs

    private static let awakeLimit = 8

    /// Opens a card in its own tab, or goes to the tab it's already in.
    func open(_ id: Item.ID, inBackground: Bool = false) {
        guard let item = byID[id] else { return }
        if !tabs.contains(id) { tabs.append(id) }
        guard !inBackground else { return }
        awake = Array(([id] + awake.filter { $0 != id && tabs.contains($0) }).prefix(Self.awakeLimit))
        current = id
        if selection.contains(id) { selected = item } else { select(id) }
    }

    /// Opens several cards and shows the first.
    func open(_ ids: [Item.ID]) {
        for id in ids.dropFirst() { open(id, inBackground: true) }
        if let first = ids.first { open(first) }
    }

    /// Opens a file a page links to, if it's on the wall.
    func openTab(at path: String) -> Bool {
        guard let card = cards(at: [URL(filePath: path)]).first else { return false }
        open(card)
        return true
    }

    func showWall() { current = nil }

    /// Picking a place in the sidebar goes back to the wall, even if it's the place already showing.
    func show(_ filter: WallFilter) {
        current = nil
        self.filter = filter
    }

    func close(_ id: Item.ID) {
        guard let index = tabs.firstIndex(of: id) else { return }
        tabs.remove(at: index)
        closedTabs.append(id)
        versions[id] = nil
        awake.removeAll { $0 == id }
        guard current == id else { return }
        if tabs.isEmpty { current = nil } else { open(tabs[min(index, tabs.count - 1)]) }
    }

    func closeTabs(except kept: Item.ID? = nil) {
        if let kept { open(kept) }
        for id in tabs where id != kept { close(id) }
    }

    func reopenTab() {
        while let id = closedTabs.popLast() {
            if byID[id] != nil, !tabs.contains(id) { return open(id) }
        }
    }

    /// Goes to the next or previous tab, with the wall as the first one.
    func stepTab(_ step: Int) {
        guard !tabs.isEmpty else { return }
        let position = current.flatMap(tabs.firstIndex).map { $0 + 1 } ?? 0
        showTab((position + step + tabs.count + 1) % (tabs.count + 1))
    }

    /// 0 is the wall.
    func showTab(_ position: Int) {
        if position == 0 { showWall() } else if tabs.indices.contains(position - 1) { open(tabs[position - 1]) }
    }

    func moveTab(_ id: Item.ID, to other: Item.ID) {
        guard id != other, let from = tabs.firstIndex(of: id), let to = tabs.firstIndex(of: other) else { return }
        var moved = tabs
        moved.insert(moved.remove(at: from), at: to)
        tabs = moved
    }

    /// The cards some files belong to, counting older versions.
    func cards(at urls: [URL]) -> [Item.ID] {
        let paths = Set(urls.map { $0.standardizedFileURL.path(percentEncoded: false) }.map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 })
        return items.filter { paths.contains($0.path) || $0.versions.contains { paths.contains($0.path) } }.map(\.id)
    }

    // MARK: Selecting

    func select(_ id: Item.ID?) {
        selected = id.flatMap(item)
        selection = id.map { [$0] } ?? []
        anchor = id
    }

    /// Command adds or removes a card, Shift extends from the last one, a plain click picks just this one.
    func click(_ id: Item.ID, _ keys: NSEvent.ModifierFlags) {
        if keys.contains(.shift), let anchor, let a = visible.firstIndex(where: { $0.id == anchor }), let b = visible.firstIndex(where: { $0.id == id }) {
            selection.formUnion(visible[min(a, b)...max(a, b)].map(\.id))
            selected = item(id)
        } else if keys.contains(.command) || selecting {
            if selection.remove(id) == nil { selection.insert(id) }
            anchor = id
            selected = selection.contains(id) ? item(id) : visible.first { selection.contains($0.id) }
        } else {
            select(id)
        }
    }

    func selectAll() {
        selection = Set(visible.map(\.id))
        selected = selected ?? visible.first
    }

    func clearSelection() {
        selecting = false
        select(nil)
    }

    /// Acting on a picked card acts on everything picked; acting on another card touches only that one.
    func targets(for id: Item.ID) -> [Item.ID] {
        selection.contains(id) ? visible.map(\.id).filter(selection.contains) : [id]
    }

    var picked: [Item.ID] { visible.map(\.id).filter(selection.contains) }

    // MARK: Exporting

    func export(_ ids: [Item.ID], as format: ExportFormat) {
        guard activity == nil, let library, !ids.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Export")
        panel.message = ids.count == 1 ? String(localized: "Choose where to export this item.") : String(localized: "Choose where to export \(ids.count) items.")
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        activity = String(localized: "Exporting…")
        Task {
            do {
                let report = try await library.export(ids, as: format, to: destination) { done, total in
                    self.activity = String(localized: "Exporting, \(done) of \(total)")
                }
                if !report.failed.isEmpty { problem = String(localized: "These couldn't be exported:") + "\n" + report.failed.prefix(6).joined(separator: "\n") }
                if report.exported > 0 { NSWorkspace.shared.open(report.folder) }
            } catch { problem = error.localizedDescription }
            activity = nil
        }
    }

    /// Handles paperwall://item/42 and paperwall://search?q=words, which the MCP server uses to show results.
    func open(_ url: URL) {
        reload()
        switch url.host() {
        case "item":
            guard let id = Int64(url.lastPathComponent),
                  let card = items.first(where: { $0.id == id || $0.versions.contains { $0.id == id } }) else { return }
            open(card.id)
        case "search":
            showWall()
            filter = .all
            query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value ?? ""
        default: break
        }
    }

    // MARK: Scanning

    /// A quiet scan runs behind the scenes and only speaks up when there is something new.
    func scan(quietly: Bool = false) {
        guard let library else { return }
        guard !isScanning, quietly || activity == nil else { return scanAgain = true }
        isScanning = true
        scanAgain = false
        if !quietly { activity = String(localized: "Scanning folders…") }
        Task {
            do {
                let report = try await Task.detached { try library.scan() }.value
                if !quietly, let folder = report.unreadable.first {
                    problem = String(localized: "Paperwall can't read \(URL(filePath: folder).lastPathComponent). Check that the folder is available and allowed in System Settings › Privacy & Security › Files & Folders.")
                }
            } catch { if !quietly { problem = error.localizedDescription } }
            isScanning = false
            if !quietly { activity = nil }
            if !arrivals.isEmpty, !scanAgain {
                let new = arrivals
                arrivals = []
                attempt { try $0.adopt(new) }
            }
            reload()
            if !imported.isEmpty, !scanAgain { showImported() }
            if scanAgain { scan(quietly: true) } else { makeCovers() }
        }
    }

    private func watchFolders() {
        watcher?.stop()
        watcher = nil
        guard updatesItself, !sources.isEmpty else { return }
        watcher = FolderWatcher(sources.map(\.path)) { [weak self] in self?.scan(quietly: true) }
    }

    // MARK: Importing

    var importFolder: URL {
        get { UserDefaults.standard.string(forKey: "importFolder").map { URL(filePath: $0, directoryHint: .isDirectory) } ?? Library.defaultImportFolder }
        set { UserDefaults.standard.set(newValue.path(percentEncoded: false), forKey: "importFolder") }
    }

    func chooseImports() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.html, .image, .mpeg4Movie, .quickTimeMovie, .appleProtectedMPEG4Video, .folder]
        panel.prompt = String(localized: "Import")
        panel.message = String(localized: "Choose web pages, images, videos or folders. Files are copied and folders stay where they are.")
        guard panel.runModal() == .OK else { return }
        importFiles(panel.urls)
    }

    func importFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        finishImport { try $0.importFiles(urls, into: importFolder) }
    }

    /// Takes files or a picture from the clipboard.
    func paste() {
        let board = NSPasteboard.general
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty { return importFiles(urls) }
        guard let picture = NSImage(pasteboard: board)?.tiffRepresentation, let png = NSBitmapImageRep(data: picture)?.representation(using: .png, properties: [:])
        else { return problem = String(localized: "There is nothing on the clipboard that Paperwall can show.") }
        let time = Date().formatted(.verbatim(
            "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)",
            timeZone: .current, calendar: .current))
        finishImport { try $0.importImage(png, named: String(localized: "Pasted image \(time)"), into: importFolder) }
    }

    private func finishImport(_ work: (Library) throws -> ImportReport) {
        guard let library else { return }
        do {
            let report = try work(library)
            if !report.skipped.isEmpty {
                problem = String(localized: "Paperwall shows web pages, images, GIFs and videos, so these were skipped:") + "\n" + report.skipped.prefix(6).joined(separator: "\n")
            }
            guard !report.paths.isEmpty || !report.folders.isEmpty else { return }
            imported = report.paths
        } catch { return problem = error.localizedDescription }
        reload()
        watchFolders()
        scan()
    }

    // MARK: Nearby Macs

    /// What the send window starts with when nothing else was asked for: the picked cards, or everything in view.
    var nearbyDefault: [Item.ID] { selection.isEmpty ? visible.map(\.id) : picked }

    func sendNearby() { sendNearby(nearbyDefault) }
    func sendNearby(_ filter: WallFilter) { sendNearby(items.filter(filter.includes).map(\.id)) }
    func sendNearby(_ ids: [Item.ID]) {
        nearbyRequest = NearbyRequest(pane: .send, items: ids, title: ids.count == 1 ? item(ids[0])?.title ?? "" : "")
    }

    /// Puts cards from another Mac on the wall, then fills in what the sender wrote about them.
    func receive(_ new: [ReceivedItem]) {
        arrivals += new
        lastArrivals = new.map(\.path)
        reload()
        watchFolders()
        scan(quietly: true)
    }

    func showReceived() {
        imported = lastArrivals
        showImported()
    }

    /// Picks the new cards, so they can be tagged or moved right away.
    private func showImported() {
        let ids = Set((try? library?.ids(at: imported)) ?? [])
        imported = []
        let cards = items.filter { item in ids.contains(item.id) || item.versions.contains { ids.contains($0.id) } }
        guard let first = cards.first else { return }
        showWall()
        query = ""
        apply(nil)
        filter = .all
        refresh()
        select(first.id)
        selection = Set(cards.map(\.id))
        revealed = first.id
    }

    private func makeCovers() {
        guard activity == nil, let library else { return }
        guard let pending = try? library.pendingCovers(), !pending.isEmpty else { return readImageText() }
        activity = String(localized: "Making covers…")
        Task {
            _ = try? await library.makeCovers { done, total in
                self.activity = String(localized: "Making covers, \(done) of \(total)")
                if done % 15 == 0 { self.reload() }
            }
            activity = nil
            reload()
            readImageText()
        }
    }

    private func readImageText() {
        guard backgroundActivity == nil, let library else { return }
        backgroundActivity = ""
        Task {
            try? await library.readImageText { done, total in
                await MainActor.run { self.backgroundActivity = String(localized: "reading image \(done + 1) of \(total)") }
            }
            backgroundActivity = nil
        }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = String(localized: "Add")
        panel.message = String(localized: "Choose a folder to show on the wall. Your files stay where they are.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setFolders(adding: [url.path(percentEncoded: false)])
    }

    func setFolders(adding added: [String], removing removed: [String] = []) {
        guard !added.isEmpty || !removed.isEmpty else { return }
        attempt { library in
            for path in removed { try library.removeSource(path) }
            for path in added { try library.setSource(path, includeImages: true) }
        }
        if case .folder(let path) = filter, removed.contains(path) { filter = .all }
        reload()
        watchFolders()
        scan()
    }

    func setImages(_ included: Bool, in source: Source) {
        attempt { try $0.setSource(source.path, includeImages: included) }
        reload()
        scan()
    }

    func removeSource(_ source: Source) {
        setFolders(adding: [], removing: [source.path])
    }

    // MARK: Editing

    func update(_ id: Item.ID, _ change: Library.Change) { update([id], change) }

    func update(_ ids: [Item.ID], _ change: Library.Change) {
        attempt { library in for id in ids { try library.update(id, change, by: .user) } }
        reload()
    }

    // MARK: Tags

    func allTagged(_ ids: [Item.ID], _ tag: String) -> Bool {
        let ids = Set(ids)
        return !ids.isEmpty && items.allSatisfy { !ids.contains($0.id) || $0.tags.contains(tag) }
    }

    func setTag(_ tag: String, _ isOn: Bool, on ids: [Item.ID]) {
        update(ids, isOn ? .init(addTags: [tag]) : .init(removeTags: [tag]))
    }

    func tags(of item: Item) -> [Tag] { item.tags.compactMap { tagsByName[$0] } }

    /// Dropping cards on a tag adds it, along with everything else that's picked if one of them is.
    @discardableResult
    func drop(_ urls: [URL], _ change: Library.Change) -> Bool {
        let dropped = cards(at: urls)
        guard let first = dropped.first else { return false }
        update(dropped.count == 1 ? targets(for: first) : dropped, change)
        return true
    }

    func allFavorite(_ ids: [Item.ID]) -> Bool { !ids.isEmpty && ids.allSatisfy { byID[$0]?.favorite == true } }

    func toggleFavorite(_ ids: [Item.ID]) {
        update(ids, .init(favorite: !allFavorite(ids)))
    }

    func draftTag(for ids: [Item.ID] = [], inside parent: String? = nil) {
        tagDraft = TagDraft(parent: parent, color: parent.flatMap { tagsByName[$0]?.color } ?? (try? library?.nextTagColor()) ?? .red, items: ids)
    }

    func editTag(_ tag: Tag) {
        tagDraft = TagDraft(original: tag.name, name: tag.leaf, parent: tag.parent, color: tag.color)
    }

    func save(_ draft: TagDraft) {
        attempt { library in
            if let original = draft.original {
                try library.editTag(original, name: draft.fullName, color: draft.color)
            } else if let tag = try library.tag(named: draft.fullName, color: draft.color) {
                for id in draft.items { try library.update(id, .init(addTags: [tag]), by: .user) }
            }
        }
        reload()
        if let original = draft.original, case .tag(let shown) = filter, tagsByName[shown] == nil {
            let name = draft.fullName + shown.dropFirst(original.count)
            filter = tags.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }.map { .tag($0.name) } ?? .all
        }
    }

    func deleteTag(_ name: String) {
        attempt { try $0.deleteTag(name) }
        reload()
        if case .tag(let shown) = filter, tagsByName[shown] == nil { filter = Tag.parent(of: name).map { .tag($0) } ?? .all }
    }

    // MARK: Categories

    var rules: [Library.Rule] {
        get { library?.rules() ?? [] }
        set { attempt { try $0.setRules(newValue) } }
    }

    func renameCategory(_ old: String, to new: String) {
        let name = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != old else { return }
        attempt { _ = try $0.renameCategory(old, to: name) }
        reload()
        if filter == .category(old) { filter = .category(name) }
    }

    private func attempt(_ work: (Library) throws -> Void) {
        guard let library else { return }
        do { try work(library) } catch { problem = error.localizedDescription }
    }

    // MARK: Files

    func copies(of id: Item.ID) -> [String] { (try? library?.copies(of: id)) ?? [] }
    func coverURL(_ item: Item) -> URL? { library?.coverURL(item) }
    func openOutside(_ path: String) { NSWorkspace.shared.open(URL(filePath: path)) }
    func reveal(_ path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)]) }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
