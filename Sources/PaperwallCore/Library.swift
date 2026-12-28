import Foundation

/// The library index. Reads the user's files in place and never moves, edits or deletes them.
public final class Library: Sendable {
    public let folder: URL
    let db: Database

    public static var defaultFolder: URL {
        if let custom = ProcessInfo.processInfo.environment["PAPERWALL_HOME"] { return URL(filePath: custom) }
        return URL.applicationSupportDirectory.appending(path: "Paperwall")
    }

    public init(folder: URL = Library.defaultFolder) throws {
        self.folder = folder
        try FileManager.default.createDirectory(at: folder.appending(path: "covers"), withIntermediateDirectories: true)
        db = try Database(path: folder.appending(path: "library.sqlite").path(percentEncoded: false))
    }

    public func coverURL(_ item: Item) -> URL? {
        item.cover.isEmpty ? nil : folder.appending(path: "covers").appending(path: item.cover)
    }

    // MARK: Reading

    private static let columns = """
        id, kind, path, group_key, title, summary, category, category_source, favorite, hidden,
        size, count, date, cover, cover_width, cover_height, tags, duration
        """

    private static func item(_ r: Row) -> Item {
        let date = Date(timeIntervalSince1970: r.real(12))
        return Item(
            id: r.int64(0), kind: ItemKind(rawValue: r.text(1)) ?? .page, path: r.text(2), groupKey: r.text(3),
            title: r.text(4), summary: r.text(5), category: r.text(6),
            categorySource: Editor(rawValue: r.text(7)) ?? .auto, favorite: r.bool(8), hidden: r.bool(9),
            size: r.int(10), count: r.int(11), date: date,
            cover: r.text(13), coverWidth: r.int(14), coverHeight: r.int(15),
            tags: names(r.text(16)), duration: r.real(17), month: Month(date))
    }

    /// Every card on the wall, newest first. Documents with the same title are folded into one card.
    public func items(includeHidden: Bool = false) throws -> [Item] {
        let all = try db.query(
            "SELECT \(Self.columns) FROM items WHERE missing=0 \(includeHidden ? "" : "AND hidden=0") ORDER BY date DESC, id DESC",
            [], Self.item)
        return Dictionary(grouping: all, by: \.groupKey).values.map { group in
            guard group.count > 1 else { return group[0] }
            let ranked = group.map { (Self.draftScore($0.path), $0) }.sorted { a, b in
                a.0 != b.0 ? a.0 < b.0 : (a.1.date, a.1.id) > (b.1.date, b.1.id)
            }.map(\.1)
            var lead = ranked[0]
            lead.versions = ranked.dropFirst().map { .init(id: $0.id, path: $0.path, date: $0.date) }
            return lead
        }
        .sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }

    /// Higher means more likely to be a leftover rather than the finished document.
    static func draftScore(_ path: String) -> Int {
        let p = path.lowercased()
        let name = p[(p.lastIndex(of: "/").map(p.index(after:)) ?? p.startIndex)...]
        return (name.contains("template") || name.hasPrefix("tpl") || name.contains("backup") ? 2 : 0)
            + (p.contains("旧版") || p.contains("/work/") || name.contains("历史") ? 1 : 0)
    }

    /// Finds items by words in the title, summary, category, tags, path, page text or text inside images.
    /// Returns each match with the passage around the first hit, or "" when only the title or path matched.
    public func search(_ text: String, matchingAny: Bool = false) throws -> [Int64: String] {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [:] }
        let clause = words.map { _ in
            "(title LIKE ? ESCAPE '\\' OR summary LIKE ? ESCAPE '\\' OR category LIKE ? ESCAPE '\\' OR path LIKE ? ESCAPE '\\' OR tags LIKE ? ESCAPE '\\' OR body LIKE ? ESCAPE '\\')"
        }.joined(separator: matchingAny ? " OR " : " AND ")
        let values = words.flatMap { word -> [SQLValue] in
            let escaped = word.replacing("\\", with: "\\\\").replacing("%", with: "\\%").replacing("_", with: "\\_")
            return Array(repeating: .text("%\(escaped)%"), count: 6)
        }
        let rows = try db.query("SELECT id, body FROM items WHERE missing=0 AND (\(clause))", values) { ($0.int64(0), $0.text(1)) }
        return Dictionary(uniqueKeysWithValues: rows.map { ($0.0, Self.passage(in: $0.1, around: words)) })
    }

    static func passage(in body: String, around words: [String]) -> String {
        for word in words {
            guard let hit = body.range(of: word, options: .caseInsensitive) else { continue }
            let start = body.index(hit.lowerBound, offsetBy: -30, limitedBy: body.startIndex) ?? body.startIndex
            let end = body.index(hit.upperBound, offsetBy: 70, limitedBy: body.endIndex) ?? body.endIndex
            return (start > body.startIndex ? "…" : "") + body[start..<end].replacing("\n", with: " ") + (end < body.endIndex ? "…" : "")
        }
        return ""
    }

    /// Puts title matches ahead of folder and category matches, and those ahead of mentions in the text.
    public static func ranked(_ items: [Item], for text: String) -> [Item] {
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
        func score(_ item: Item) -> Int {
            words.reduce(0) { total, word in
                if item.title.localizedCaseInsensitiveContains(word) { return total + 3 }
                let nearby = [item.summary, item.category, item.path] + item.tags
                return total + (nearby.contains { $0.localizedCaseInsensitiveContains(word) } ? 2 : 0)
            }
        }
        return items.enumerated().map { (score($0.element), $0.offset, $0.element) }
            .sorted { ($1.0, $0.1) < ($0.0, $1.1) }.map(\.2)
    }

    public func body(of id: Int64) throws -> String {
        try db.query("SELECT body FROM items WHERE id=?", [.int(id)]) { $0.text(0) }.first ?? ""
    }

    /// Every place the same file exists, byte for byte.
    public func copies(of id: Int64) throws -> [String] {
        try db.query("SELECT path FROM copies WHERE item_id=? ORDER BY path", [.int(id)]) { $0.text(0) }
    }

    public func categories() throws -> [CategoryCount] {
        Self.count(try items())
    }

    public static func count(_ items: [Item]) -> [CategoryCount] {
        Dictionary(grouping: items.filter { !$0.category.isEmpty }, by: \.category)
            .map { CategoryCount(name: $0.key, count: $0.value.count) }
            .sorted { ($1.count, $0.name) < ($0.count, $1.name) }
    }

    /// Changes whenever another process writes to the library.
    public func changeToken() -> Int {
        (try? db.query("PRAGMA data_version") { $0.int(0) }.first) ?? 0
    }

    // MARK: Editing

    public struct Change: Sendable {
        public var title: String?
        public var summary: String?
        public var category: String?
        public var favorite: Bool?
        public var hidden: Bool?
        public var addTags: [String]
        public var removeTags: [String]
        public init(title: String? = nil, summary: String? = nil, category: String? = nil, favorite: Bool? = nil, hidden: Bool? = nil,
                    addTags: [String] = [], removeTags: [String] = []) {
            self.title = title; self.summary = summary; self.category = category
            self.favorite = favorite; self.hidden = hidden
            self.addTags = addTags; self.removeTags = removeTags
        }
    }

    /// Applies a change to a card and all its versions.
    /// Returns the fields that were kept because a person had already set them.
    @discardableResult
    public func update(_ id: Int64, _ change: Change, by editor: Editor) throws -> [String] {
        try db.transaction {
            guard let current = try db.query("SELECT group_key, title_source, category_source, tags FROM items WHERE id=?", [.int(id)], {
                (key: $0.text(0), title: $0.text(1), category: $0.text(2), tags: Self.names($0.text(3)))
            }).first else { throw DatabaseError(message: String(localized: "There is no item with id \(String(id)).")) }
            var kept: [String] = []
            func set(_ sql: String, _ values: [SQLValue]) throws {
                try db.run("UPDATE items SET \(sql) WHERE group_key=?", values + [.text(current.key)])
            }
            if let title = change.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                if editor != .user, current.title == Editor.user.rawValue { kept.append("title") }
                else { try set("title=?, title_source=?", [.text(title), .text(editor.rawValue)]) }
            }
            if let category = change.category?.trimmingCharacters(in: .whitespacesAndNewlines) {
                if editor != .user, current.category == Editor.user.rawValue { kept.append("category") }
                else { try set("category=?, category_source=?", [.text(category), .text(editor.rawValue)]) }
            }
            if let summary = change.summary { try set("summary=?", [.text(summary)]) }
            if let favorite = change.favorite { try set("favorite=?", [.bool(favorite)]) }
            if let hidden = change.hidden { try set("hidden=?", [.bool(hidden)]) }
            if !change.addTags.isEmpty || !change.removeTags.isEmpty {
                var tags = current.tags.filter { tag in !change.removeTags.contains { Self.same($0, tag) } }
                for name in change.addTags {
                    guard let tag = try tag(named: name) else { continue }
                    if !tags.contains(tag) { tags.append(tag) }
                }
                try set("tags=?", [.text(tags.joined(separator: "\n"))])
            }
            return kept
        }
    }

    public func renameCategory(_ old: String, to new: String) throws -> Int {
        try db.run("UPDATE items SET category=? WHERE category=?", [.text(new), .text(old)])
    }

    // MARK: Tags

    private static func names(_ text: String) -> [String] { text.split(separator: "\n").map(String.init) }
    private static func same(_ a: String, _ b: String) -> Bool { clean(a).caseInsensitiveCompare(b) == .orderedSame }
    private static func clean(_ name: String) -> String {
        name.split(separator: "/").map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }.filter { !$0.isEmpty }.joined(separator: "/")
    }

    /// Every tag, oldest first, including ones not in use.
    public func tags() throws -> [Tag] {
        try db.query("SELECT name, color FROM tags ORDER BY id") { Tag(name: $0.text(0), color: TagColor(rawValue: $0.text(1)) ?? .gray) }
    }

    /// The color fewest tags use, so new tags are easy to tell apart.
    public func nextTagColor() throws -> TagColor {
        let used = Dictionary(grouping: try tags(), by: \.color).mapValues(\.count)
        return TagColor.allCases.min { used[$0, default: 0] < used[$1, default: 0] } ?? .red
    }

    /// Finds a tag whatever its capitalization, or makes it along with the tags it sits in. Returns nil for a blank name.
    @discardableResult
    public func tag(named name: String, color: TagColor? = nil) throws -> String? {
        var name = Self.clean(name)
        guard !name.isEmpty else { return nil }
        let tags = try tags()
        if let existing = tags.first(where: { Self.same($0.name, name) }) { return existing.name }
        var color = color
        if let above = Tag.parent(of: name), let parent = try tag(named: above) {
            name = parent + name.dropFirst(above.count)
            color = try color ?? self.tags().first { $0.name == parent }?.color
        }
        try db.run("INSERT INTO tags(name, color) VALUES(?,?)", [.text(name), .text((color ?? nextTagColor()).rawValue)])
        return name
    }

    /// Renames, recolors or moves a tag, together with everything inside it. Using another tag's name merges the two.
    public func editTag(_ old: String, name: String, color: TagColor) throws {
        var name = Self.clean(name)
        guard !name.isEmpty else { return }
        if !Self.same(old, name), name.lowercased().hasPrefix(old.lowercased() + "/") {
            throw DatabaseError(message: String(localized: "A tag can't be moved inside itself."))
        }
        var typed = name
        try db.transaction {
            // The tag itself goes first, so everything inside follows the name it ends up with.
            let moving = try tags().filter { Tag.contains(old, $0.name) }.sorted { $0.name.count < $1.name.count }
            if let above = Tag.parent(of: name), let parent = try tag(named: above) { name = parent + name.dropFirst(above.count) }
            let wanted = name
            defer { typed = wanted }
            var names: [String: String?] = [:]
            for tag in moving {
                var new = name + tag.name.dropFirst(old.count)
                if let other = try tags().first(where: { Self.same($0.name, new) && $0.name != tag.name }) {
                    try db.run("DELETE FROM tags WHERE name=?", [.text(tag.name)])
                    new = other.name
                } else {
                    try db.run("UPDATE tags SET name=? WHERE name=?", [.text(new), .text(tag.name)])
                }
                if tag.name == old {
                    try db.run("UPDATE tags SET color=? WHERE name=?", [.text(color.rawValue), .text(new)])
                    name = new
                }
                names[tag.name] = new
            }
            try replaceTags(names)
        }
        // After a merge, the tag that was already there still has its own capitalization.
        if name != typed { try editTag(name, name: typed, color: color) }
    }

    /// Deletes a tag and everything inside it, and takes them off every item. The items stay.
    public func deleteTag(_ name: String) throws {
        try db.transaction {
            let gone = try tags().map(\.name).filter { Tag.contains(name, $0) }
            for tag in gone { try db.run("DELETE FROM tags WHERE name=?", [.text(tag)]) }
            try replaceTags(Dictionary(uniqueKeysWithValues: gone.map { ($0, String?.none) }))
        }
    }

    /// Swaps tag names on every item. nil takes the tag off.
    private func replaceTags(_ names: [String: String?]) throws {
        for (id, old) in try db.query("SELECT id, tags FROM items WHERE tags<>''", [], { ($0.int64(0), Self.names($0.text(1))) }) {
            var tags: [String] = []
            for tag in old.compactMap({ names[$0] ?? $0 }) where !tags.contains(tag) { tags.append(tag) }
            if tags != old { try db.run("UPDATE items SET tags=? WHERE id=?", [.text(tags.joined(separator: "\n")), .int(id)]) }
        }
    }

    // MARK: Sources

    public func sources() throws -> [Source] {
        try db.query("SELECT path, include_images FROM sources ORDER BY rowid") { Source(path: $0.text(0), includeImages: $0.bool(1)) }
    }

    public func setSource(_ path: String, includeImages: Bool) throws {
        let clean = URL(filePath: (path as NSString).expandingTildeInPath).standardizedFileURL.path(percentEncoded: false)
        let trimmed = clean.count > 1 && clean.hasSuffix("/") ? String(clean.dropLast()) : clean
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: trimmed, isDirectory: &isFolder), isFolder.boolValue else {
            throw DatabaseError(message: String(localized: "There is no folder at \(trimmed)."))
        }
        try db.run(
            "INSERT INTO sources(path, include_images) VALUES(?,?) ON CONFLICT(path) DO UPDATE SET include_images=excluded.include_images",
            [.text(trimmed), .bool(includeImages)])
    }

    public func removeSource(_ path: String) throws {
        try db.run("DELETE FROM sources WHERE path=?", [.text(path)])
    }

    public func lastScan() -> Date? {
        (try? db.query("SELECT value FROM meta WHERE key='last_scan'") { $0.text(0) }.first)
            .flatMap(Double.init).map(Date.init(timeIntervalSince1970:))
    }

    // MARK: Access key

    /// The key AI tools send when they connect by address. Only this user account can read the file.
    public func accessKey(renew: Bool = false) throws -> String {
        let file = folder.appending(path: "access-key")
        if !renew, let key = try? String(contentsOf: file, encoding: .utf8), key.count >= 32 { return key }
        var random = SystemRandomNumberGenerator()
        let key = (0..<4).map { _ in String(format: "%016llx", random.next() as UInt64) }.joined()
        guard FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: Data(key.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw DatabaseError(message: String(localized: "The access key couldn't be saved."))
        }
        return key
    }

    // MARK: Rules

    /// Keyword rules used to file new documents, stored in rules.json next to the library.
    public struct Rule: Codable, Hashable, Sendable {
        public var category: String
        public var keywords: [String]
        public init(category: String, keywords: [String]) {
            self.category = category
            self.keywords = keywords
        }
    }

    public func setRules(_ rules: [Rule]) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        try encoder.encode(rules).write(to: rulesURL, options: .atomic)
    }

    public var rulesURL: URL { folder.appending(path: "rules.json") }

    public func rules() -> [Rule] {
        (try? JSONDecoder().decode([Rule].self, from: Data(contentsOf: rulesURL))) ?? []
    }

    /// The title counts most, then the closest folders. No match means the document waits for review.
    static func category(title: String, path: String, rules: [Rule]) -> String {
        let places = [title] + Array(path.split(separator: "/").suffix(4).reversed().map(String.init))
        for place in places {
            let text = place.lowercased()
            if let rule = rules.first(where: { $0.keywords.contains { text.contains($0.lowercased()) } }) { return rule.category }
        }
        return ""
    }
}
