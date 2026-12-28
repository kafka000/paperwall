import CryptoKit
import Foundation
import ImageIO

extension Library {
    static let pageTypes: Set = ["html", "htm"]
    static let skippedFolders: Set = [
        "node_modules", "dist", "build", "pods", "deriveddata", "__pycache__", "venv", "site-packages",
        "coverage", "vendor", "cache", "caches", "library",
    ]
    static let skippedSuffixes = [
        ".app", ".xcassets", "_files", ".framework", ".xcodeproj", ".bundle", ".lproj", ".photoslibrary",
    ]
    /// A folder holding one of these is a code project or a skill, not reading material.
    static let projectMarkers: Set = [".git", "package.json", "Package.swift", "SKILL.md", "pyproject.toml", "Podfile"]
    /// This many images side by side become one set card.
    static let setThreshold = 8

    struct Found {
        var path: String
        var kind: ItemKind
        var size: Int
        var modified: Double
        var count = 1
        var signature = ""
    }

    /// Walks one source folder. Throws only when the folder itself can't be read.
    /// Skips `others`: a folder inside this one that was added by itself follows its own settings.
    static func walk(_ source: Source, skipping others: Set<String> = []) throws -> [Found] {
        var pages: [Found] = []
        /// GIFs and videos always get their own card, never a place in a set.
        var moving: [String: [Found]] = [:]
        var images: [String: [Found]] = [:]
        var pageFolders: Set<String> = []
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]

        func visit(_ folder: String, isRoot: Bool) throws {
            let entries = try FileManager.default.contentsOfDirectory(
                at: URL(filePath: folder, directoryHint: .isDirectory), includingPropertiesForKeys: Array(keys), options: [])
            if !isRoot, entries.contains(where: { projectMarkers.contains($0.lastPathComponent) }) { return }
            for entry in entries {
                let name = entry.lastPathComponent
                guard !name.hasPrefix("."), let values = try? entry.resourceValues(forKeys: keys), values.isSymbolicLink != true else { continue }
                let path = folder + "/" + name
                if values.isDirectory == true {
                    let lower = name.lowercased()
                    if skippedFolders.contains(lower) || skippedSuffixes.contains(where: lower.hasSuffix) || name.hasPrefix(exportPrefix) { continue }
                    if others.contains(path) { continue }
                    try? visit(path, isRoot: false)
                    continue
                }
                guard let kind = kind(ofType: entry.pathExtension), kind == .page || source.includeImages else { continue }
                let found = Found(
                    path: path, kind: kind, size: values.fileSize ?? 0,
                    modified: values.contentModificationDate?.timeIntervalSince1970 ?? 0)
                switch kind {
                case .page:
                    pages.append(found)
                    pageFolders.insert(folder)
                case .gif, .video: moving[folder, default: []].append(found)
                default: images[folder, default: []].append(found)
                }
            }
        }
        try visit(source.path, isRoot: true)

        /// Images and videos stored beside or below a document belong to that document.
        func belongsToPage(_ folder: String) -> Bool {
            var current = folder
            while current.count > source.path.count {
                if pageFolders.contains(current) { return true }
                current = (current as NSString).deletingLastPathComponent
            }
            return false
        }
        var folders = images.filter { !belongsToPage($0.key) }
        // A run of small sibling folders (texture packs, exports) reads better as one set.
        let small = folders.filter { $0.key != source.path && $0.value.count < setThreshold }.keys
        for (parent, children) in Dictionary(grouping: small, by: { ($0 as NSString).deletingLastPathComponent })
        where children.count >= 3 && parent.count > source.path.count {
            let merged = children.flatMap { folders[$0] ?? [] }
            guard merged.count >= setThreshold else { continue }
            children.forEach { folders[$0] = nil }
            folders[parent, default: []] += merged
        }
        var result = pages + moving.filter { !belongsToPage($0.key) }.values.flatMap(\.self)
        for (folder, files) in folders {
            if files.count >= setThreshold, folder != source.path {
                let listing = files.map { "\($0.path)|\($0.size)|\($0.modified)" }.sorted().joined(separator: "\n")
                result.append(Found(
                    path: folder, kind: .set, size: files.reduce(0) { $0 + $1.size },
                    modified: files.map(\.modified).max() ?? 0, count: files.count,
                    signature: "set:" + hex(SHA256.hash(data: Data(listing.utf8)))))
            } else {
                result += files
            }
        }
        return result
    }

    /// The images of a set: the folder's own, plus those in small folders directly inside it.
    public static func images(in folder: String) -> [URL] {
        func list(_ url: URL) -> (images: [URL], folders: [URL]) {
            let entries = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? []
            return (entries.filter { imageTypes.contains($0.pathExtension.lowercased()) }, entries.filter(\.hasDirectoryPath))
        }
        let top = list(URL(filePath: folder, directoryHint: .isDirectory))
        let nested = top.folders.map { list($0).images }.filter { $0.count < setThreshold }
        return (top.images + (nested.count >= 3 ? nested.flatMap(\.self) : []))
            .sorted { $0.path().localizedStandardCompare($1.path()) == .orderedAscending }
    }

    static func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }

    /// Prefers a date written in the file or folder name, because copying a file resets its modified date.
    static func date(path: String, modified: Double) -> Double {
        for part in path.split(separator: "/").suffix(3).reversed() {
            guard let match = part.firstMatch(of: /(20\d\d)-(\d\d)-(\d\d)/),
                  let year = Int(match.1), let month = Int(match.2), let day = Int(match.3), (1...12).contains(month), (1...31).contains(day),
                  let date = Calendar.current.date(from: DateComponents(year: year, month: month, day: day, hour: 12))
            else { continue }
            return min(date.timeIntervalSince1970, Date().timeIntervalSince1970)
        }
        return modified
    }

    static func fallbackTitle(_ path: String) -> String {
        let url = URL(filePath: path)
        let name = url.deletingPathExtension().lastPathComponent
        let generic = ["index", "standalone", "artifact", "template", "deck", "prototype"].contains(name.lowercased())
        return generic ? url.deletingLastPathComponent().lastPathComponent : name
    }

    static func groupKey(title: String, path: String) -> String {
        let key = title.lowercased().filter { $0.isLetter || $0.isNumber }
        let generic: Set = ["index", "document", "untitled", "mock", "prototype", "template", "home"]
        return key.count < 3 || generic.contains(key) ? "path:" + path : "title:" + key
    }

    private struct Copy { var item: Int64; var size: Int; var mtime: Double; var hash: String }

    /// Brings the index in line with the files on disk. Safe to call from any thread.
    public func scan(progress: @Sendable (String) -> Void = { _ in }) throws -> ScanReport {
        // The app and the MCP server may both be asked to scan; let one finish first.
        let lock = open(folder.appending(path: "scan.lock").path(percentEncoded: false), O_CREAT | O_RDWR, 0o644)
        defer { if lock >= 0 { flock(lock, LOCK_UN); close(lock) } }
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw DatabaseError(message: String(localized: "A scan is already running.")) }

        let rules = rules()
        var report = ScanReport()
        var copies: [String: Copy] = [:]
        for (path, copy) in try db.query("SELECT path, item_id, size, mtime, hash FROM copies", [], {
            ($0.text(0), Copy(item: $0.int64(1), size: $0.int(2), mtime: $0.real(3), hash: $0.text(4)))
        }) { copies[path] = copy }
        var byHash = Dictionary(
            try db.query("SELECT hash, id FROM items") { ($0.text(0), $0.int64(1)) }, uniquingKeysWith: { a, _ in a })
        var copyCount = Dictionary(grouping: copies.values, by: \.item).mapValues(\.count)

        var seen: Set<String> = []
        var protected: [String] = []
        let sources = try sources()
        let sourcePaths = Set(sources.map(\.path))
        for source in sources {
            progress("Looking through \(source.name)")
            let found: [Found]
            do { found = try Self.walk(source, skipping: sourcePaths) } catch {
                // Not reachable right now (unplugged drive, no permission): keep what we know.
                report.unreadable.append(source.path)
                protected.append(source.path + "/")
                continue
            }
            for file in found where seen.insert(file.path).inserted {
                let known = copies[file.path]
                if let known, file.kind != .set, known.size == file.size, abs(known.mtime - file.modified) < 0.001 { continue }
                if let known, file.kind == .set, known.hash == file.signature { continue }

                var title = Self.fallbackTitle(file.path)
                var body = ""
                var hash = file.signature
                if file.kind != .set {
                    let url = URL(filePath: file.path)
                    guard file.size > 0, let content = try? Self.fingerprint(url, kind: file.kind) else { continue }
                    hash = content
                    if file.kind == .page {
                        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { continue }
                        let text = HTMLText(data)
                        if text.title.isEmpty, data.count < 1024 { seen.remove(file.path); continue }
                        if !text.title.isEmpty, !text.title.contains("{{") { title = text.title }
                        body = text.body
                    } else if file.kind != .video, let size = Self.pixelSize(file.path), max(size.width, size.height) < 160 {
                        seen.remove(file.path)
                        continue
                    }
                }

                func record(_ item: Int64) throws {
                    try db.run(
                        "INSERT INTO copies(path,item_id,size,mtime,hash) VALUES(?,?,?,?,?) ON CONFLICT(path) DO UPDATE SET item_id=excluded.item_id,size=excluded.size,mtime=excluded.mtime,hash=excluded.hash",
                        [.text(file.path), .int(item), .int(file.size), .real(file.modified), .text(hash)])
                    if let old = known?.item { copyCount[old, default: 1] -= 1 }
                    copyCount[item, default: 0] += 1
                    copies[file.path] = Copy(item: item, size: file.size, mtime: file.modified, hash: hash)
                }

                let key = file.kind == .page ? Self.groupKey(title: title, path: file.path) : "path:" + file.path
                let date = Self.date(path: file.path, modified: file.modified)
                if known?.hash == hash, let item = known?.item {
                    try record(item)
                    if file.kind == .page { try db.run("UPDATE items SET body=? WHERE id=?", [.text(body), .int(item)]) }
                } else if let existing = byHash[hash] {
                    try record(existing)
                    try db.run("UPDATE items SET missing=0 WHERE id=?", [.int(existing)])
                    report.duplicates += 1
                } else if let known, copyCount[known.item] == 1 {
                    try db.run(
                        "UPDATE items SET hash=?, group_key=?, title=CASE title_source WHEN 'auto' THEN ? ELSE title END, size=?, count=?, date=?, body=?, text_read=0, cover_failed=0, cover='', missing=0 WHERE id=?",
                        [.text(hash), .text(key), .text(title), .int(file.size), .int(file.count), .real(date), .text(body), .int(known.item)])
                    try record(known.item)
                    byHash[hash] = known.item
                    report.updated += 1
                } else {
                    let category = Self.category(title: title, path: file.path, rules: rules)
                    let id = try db.insert(
                        "INSERT INTO items(kind,path,hash,group_key,title,category,size,count,date,added,body) VALUES(?,?,?,?,?,?,?,?,?,?,?)",
                        [.text(file.kind.rawValue), .text(file.path), .text(hash), .text(key), .text(title), .text(category),
                         .int(file.size), .int(file.count), .real(date), .real(Date().timeIntervalSince1970), .text(body)])
                    // A new version of a known document keeps the title, category, tags and star it already had.
                    try db.run("""
                        UPDATE items SET (title,title_source,summary,category,category_source,favorite,hidden,tags) =
                            (SELECT title,title_source,summary,category,category_source,favorite,hidden,tags FROM items
                             WHERE group_key=? AND id<>? ORDER BY category_source='user' DESC, category_source='agent' DESC, id LIMIT 1)
                        WHERE id=? AND EXISTS(SELECT 1 FROM items WHERE group_key=? AND id<>?)
                        """, [.text(key), .int(id), .int(id), .text(key), .int(id)])
                    try record(id)
                    byHash[hash] = id
                    report.added += 1
                }
            }
        }

        for path in copies.keys where !seen.contains(path) && !protected.contains(where: path.hasPrefix) {
            try db.run("DELETE FROM copies WHERE path=?", [.text(path)])
        }
        report.removed = try db.run("UPDATE items SET missing=1 WHERE missing=0 AND id NOT IN (SELECT item_id FROM copies)")
        try db.run("""
            UPDATE items SET path=(SELECT path FROM copies WHERE item_id=items.id ORDER BY path LIMIT 1)
            WHERE missing=0 AND path NOT IN (SELECT path FROM copies WHERE item_id=items.id)
            """)
        try applyRules(rules)
        try db.run(
            "INSERT INTO meta(key,value) VALUES('last_scan',?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
            [.text(String(Date().timeIntervalSince1970))])
        return report
    }

    /// Files anything still uncategorized, so editing rules.json takes effect on the next scan.
    private func applyRules(_ rules: [Rule]) throws {
        let open = try db.query("SELECT id, title, path FROM items WHERE category='' AND category_source='auto'") { ($0.int64(0), $0.text(1), $0.text(2)) }
        for (id, title, path) in open {
            let category = Self.category(title: title, path: path, rules: rules)
            if !category.isEmpty { try db.run("UPDATE items SET category=? WHERE id=?", [.text(category), .int(id)]) }
        }
    }

    static func pixelSize(_ path: String) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(URL(filePath: path) as CFURL, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Double, let height = info[kCGImagePropertyPixelHeight] as? Double
        else { return nil }
        return CGSize(width: width, height: height)
    }
}
