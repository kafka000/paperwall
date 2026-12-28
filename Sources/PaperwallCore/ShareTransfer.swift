import CryptoKit
import Foundation
import Network

enum ShareMessage: Codable, Sendable {
    case hello(key: Data, signature: Data, name: String)
    /// Before approval the receiver only learns how much is on offer, not what it is.
    case offer(count: Int, bytes: Int64)
    case answer(ShareAnswer)
    case manifest([ShareEntry])
    case wanted([Int])
    /// Followed by exactly `size` bytes in data frames.
    case file(entry: Int, file: Int, size: Int64)
    case entryDone(Int)
    case finished
    case received
}

public enum ShareAnswer: String, Codable, Sendable { case accepted, declined, busy, noSpace }

/// One card, as it travels between Macs.
struct ShareEntry: Codable, Sendable {
    struct File: Codable, Sendable {
        /// Folders and name inside the entry.
        var path: [String]
        var size: Int64
    }
    struct Label: Codable, Sendable { var name: String; var color: String }

    var kind: ItemKind
    var title: String
    var summary: String
    var category: String
    var tags: [Label]
    var date: Date
    var fingerprint: String
    /// For a page, the page itself comes first.
    var files: [File]
}

/// What the person is asked to approve.
public struct ShareRequest: Sendable {
    public let session: ShareSession
    public let count: Int
    public let bytes: Int64
}

public struct ShareResult: Sendable, Equatable {
    public var sent = 0
    /// Cards the other Mac already had.
    public var skipped = 0
    /// Cards whose files have gone since the last scan.
    public var unavailable = 0
}

/// A card that arrived, with what the sender had written about it.
public struct ReceivedItem: Sendable {
    public let path: String
    let entry: ShareEntry
}

public typealias ShareProgress = @Sendable (_ done: Int64, _ total: Int64) async -> Void

// MARK: Sending

extension Library {
    /// Sends cards to another Mac. Files are only read.
    /// `confirm` shows the code and returns once the person has compared it, or returns false when its task is cancelled.
    public func send(
        _ ids: [Int64], to device: ShareDevice, as identity: ShareIdentity,
        confirm: @escaping @Sendable (ShareSession) async -> Bool, progress: @escaping ShareProgress
    ) async throws -> ShareResult {
        try await send(ids, over: NWConnection(to: device.endpoint, using: device.parameters), as: identity, confirm: confirm, progress: progress)
    }

    func send(
        _ ids: [Int64], over connection: NWConnection, as identity: ShareIdentity,
        confirm: @escaping @Sendable (ShareSession) async -> Bool, progress: @escaping ShareProgress
    ) async throws -> ShareResult {
        defer { connection.cancel() }
        let packed = try await pack(ids)
        guard !packed.isEmpty else { throw DatabaseError(message: String(localized: "There is nothing to send.")) }
        let session = try await ShareSession.start(connection, as: identity)
        let channel = session.channel
        return try await channel.wire.limited {
            try await channel.send(.offer(count: packed.count, bytes: packed.reduce(0) { $0 + $1.entry.bytes }))

            // Listen while the person compares codes, so a refusal shows up right away.
            let reply = Task { try await channel.message() }
            let confirmation = Task { await confirm(session) }
            let watcher = Task { if case .answer(.accepted)? = try? await reply.value {} else { confirmation.cancel() } }
            defer { watcher.cancel() }
            let confirmed = await withTaskCancellationHandler { await confirmation.value } onCancel: { confirmation.cancel() }
            if !confirmed, !confirmation.isCancelled { throw CancellationError() }
            guard case .answer(let answer) = try await reply.value else { throw ShareError.mismatch }
            switch answer {
            case .accepted: guard confirmed else { throw CancellationError() }
            case .declined: throw ShareError.declined
            case .busy: throw ShareError.busy
            case .noSpace: throw ShareError.noSpace
            }

            try await channel.send(.manifest(packed.map(\.entry)))
            guard case .wanted(let wanted) = try await channel.message(limit: 8 << 20), wanted.allSatisfy(packed.indices.contains) else { throw ShareError.mismatch }
            let total = wanted.reduce(Int64(0)) { $0 + packed[$1].entry.bytes }
            var done: Int64 = 0
            await progress(0, total)
            for index in wanted {
                for (number, url) in packed[index].files.enumerated() {
                    let name = url.lastPathComponent, size = packed[index].entry.files[number].size
                    guard let file = try? FileHandle(forReadingFrom: url) else { throw ShareError.changed(name) }
                    defer { try? file.close() }
                    try await channel.send(.file(entry: index, file: number, size: size))
                    var left = size
                    while left > 0 {
                        try Task.checkCancellation()
                        guard let data = try file.read(upToCount: Int(min(left, Int64(ShareChannel.chunk)))), !data.isEmpty else { throw ShareError.changed(name) }
                        try await channel.send(data)
                        left -= Int64(data.count)
                        done += Int64(data.count)
                        await progress(done, total)
                    }
                }
                try await channel.send(.entryDone(index))
            }
            try await channel.send(.finished)
            guard case .received = try await channel.message() else { throw ShareError.mismatch }
            return ShareResult(sent: wanted.count, skipped: packed.count - wanted.count, unavailable: Set(ids).count - packed.count)
        }
    }

    private struct Packed: Sendable { var entry: ShareEntry; var files: [URL] }

    @concurrent
    private func pack(_ ids: [Int64]) async throws -> [Packed] {
        let colors = Dictionary(uniqueKeysWithValues: try tags().map { ($0.name, $0.color.rawValue) })
        let hashes = Dictionary(uniqueKeysWithValues: try db.query("SELECT id, hash FROM items WHERE missing=0") { ($0.int64(0), $0.text(1)) })
        let chosen = Set(ids)
        return try items(includeHidden: true).filter { chosen.contains($0.id) }.compactMap { item in
            try Task.checkCancellation()
            let files: [(URL, [String])]
            var fingerprint = hashes[item.id] ?? ""
            switch item.kind {
            case .page:
                let bundle = Self.bundle(item.url)
                files = bundle.files.enumerated().map { number, url in
                    let path = Array(url.pathComponents.dropFirst(bundle.depth))
                    return (url, number == 0 ? path.dropLast() + [Self.sendable(url)] : path)
                }
            case .set:
                var taken: Set<String> = []
                files = Self.images(in: item.path).map { url in
                    // Images from small folders inside the set end up side by side.
                    var name = Self.sendable(url), number = 2
                    while !taken.insert(name.lowercased()).inserted {
                        name = "\((Self.sendable(url) as NSString).deletingPathExtension) \(number).\(url.pathExtension)"
                        number += 1
                    }
                    return (url, [name])
                }
                fingerprint = Self.setFingerprint(files.map(\.0))
            case .image, .gif, .video: files = [(item.url, [Self.sendable(item.url)])]
            }
            // Skip files that were moved since the last scan, and names the other Mac wouldn't take.
            let present = files.compactMap { url, path -> (URL, ShareEntry.File)? in
                guard Self.isSafe(path), let size = Self.size(of: url) else { return nil }
                return (url, .init(path: path, size: size))
            }
            guard let first = files.first, present.first?.0 == first.0 else { return nil }
            return Packed(
                entry: ShareEntry(
                    kind: item.kind, title: item.title, summary: item.summary, category: item.category,
                    tags: item.tags.map { .init(name: $0, color: colors[$0] ?? TagColor.gray.rawValue) },
                    date: item.date, fingerprint: fingerprint, files: present.map(\.1)),
                files: present.map(\.0))
        }
    }

    /// Finder allows a slash in names and stores it as a colon, which other places don't accept.
    private static func sendable(_ url: URL) -> String { url.lastPathComponent.replacing(":", with: "-") }

    private static func size(of url: URL) -> Int64? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), values.isRegularFile == true else { return nil }
        return values.fileSize.map(Int64.init)
    }

    /// Recognizes the same set on another Mac, where paths and dates differ.
    static func setFingerprint(_ files: [URL]) -> String {
        let sizes = files.compactMap(size).sorted().map(String.init).joined(separator: ",")
        return "set:" + hex(SHA256.hash(data: Data(sizes.utf8)))
    }
}

extension ShareEntry {
    var bytes: Int64 { files.reduce(0) { $0 + $1.size } }
}

// MARK: Receiving

extension Library {
    /// Takes what another Mac sends and puts it in `folder`. Nothing is written before `decide` approves.
    /// Cards that are already here are skipped, so sending again only brings what's new.
    /// Each card is moved into place once it's complete; `arrived` is called for each, even if the rest never comes.
    public func receive(
        _ connection: NWConnection, as identity: ShareIdentity, into folder: URL,
        decide: @escaping @Sendable (ShareRequest) async -> ShareAnswer, progress: @escaping ShareProgress,
        arrived: @escaping @Sendable (ReceivedItem) async -> Void
    ) async throws -> ShareResult {
        defer { connection.cancel() }
        let session = try await ShareSession.answer(connection, as: identity)
        let channel = session.channel
        let staging = self.folder.appending(path: "incoming/\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: staging) }
        return try await channel.wire.limited {
            guard case .offer(let count, let bytes) = try await channel.wire.limited(to: .seconds(15), { try await channel.message() }),
                  count > 0, bytes >= 0 else { throw ShareError.mismatch }
            let space = try? self.folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
            if let space, bytes > space - 500_000_000 {
                try await channel.send(.answer(.noSpace))
                throw ShareError.noSpace
            }

            // Listen while the person decides, so the question goes away if the other Mac gives up.
            let next = Task { try await channel.message(limit: 64 << 20) }
            let decision = Task { await decide(ShareRequest(session: session, count: count, bytes: bytes)) }
            let watcher = Task { do { _ = try await next.value } catch { decision.cancel() } }
            defer { watcher.cancel() }
            let answer = await withTaskCancellationHandler { await decision.value } onCancel: { decision.cancel() }
            if decision.isCancelled { _ = try await next.value }
            try await channel.send(.answer(answer))
            guard answer == .accepted else { throw ShareError.declined }

            guard case .manifest(let entries) = try await next.value, entries.count == count, entries.allSatisfy(Self.isSafe) else { throw ShareError.mismatch }
            let wanted = try self.missing(entries)
            try await channel.send(.wanted(wanted))
            let total = wanted.reduce(Int64(0)) { $0 + entries[$1].bytes }
            guard entries.reduce(Int64(0), { $0 + $1.bytes }) <= bytes else { throw ShareError.tooMuch }
            await progress(0, total)

            var done: Int64 = 0
            var waiting = wanted[...]
            var complete: Set<Int> = []
            while true {
                switch try await channel.message() {
                case .file(let index, let number, let size):
                    guard index == waiting.first, entries[index].files.indices.contains(number), entries[index].files[number].size == size,
                          complete.insert(number).inserted else { throw ShareError.mismatch }
                    let target = entries[index].files[number].path.reduce(staging.appending(path: String(index))) { $0.appending(path: $1) }
                    try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    guard FileManager.default.createFile(atPath: target.path(percentEncoded: false), contents: nil) else { throw CocoaError(.fileWriteUnknown) }
                    let file = try FileHandle(forWritingTo: target)
                    defer { try? file.close() }
                    var left = size
                    while left > 0 {
                        guard case .data(let data) = try await channel.receive(limit: ShareChannel.chunk) else { throw ShareError.mismatch }
                        guard !data.isEmpty, data.count <= left else { throw ShareError.tooMuch }
                        try file.write(contentsOf: data)
                        left -= Int64(data.count)
                        done += Int64(data.count)
                        await progress(done, total)
                    }
                case .entryDone(let index):
                    guard index == waiting.first, complete.count == entries[index].files.count else { throw ShareError.mismatch }
                    waiting.removeFirst()
                    complete = []
                    await arrived(try self.place(entries[index], from: staging.appending(path: String(index)), into: folder, sender: session.peer.name))
                case .finished:
                    guard waiting.isEmpty else { throw ShareError.mismatch }
                    try await channel.send(.received)
                    return ShareResult(sent: wanted.count, skipped: count - wanted.count)
                default: throw ShareError.mismatch
                }
            }
        }
    }

    /// The entries that aren't in this library yet.
    private func missing(_ entries: [ShareEntry]) throws -> [Int] {
        var known = Set(try db.query("SELECT copies.hash FROM copies JOIN items ON items.id=copies.item_id WHERE items.missing=0") { $0.text(0) })
        if entries.contains(where: { $0.kind == .set }) {
            for path in try db.query("SELECT path FROM items WHERE missing=0 AND kind='set'", [], { $0.text(0) }) {
                known.insert(Self.setFingerprint(Self.images(in: path)))
            }
        }
        return entries.indices.filter { known.insert(entries[$0].fingerprint).inserted }
    }

    private func place(_ entry: ShareEntry, from staged: URL, into folder: URL, sender: String) throws -> ReceivedItem {
        let files = FileManager.default
        let folder = try Self.made(folder)
        try prepare(folder)
        // The date a card is filed under comes from its file.
        for file in entry.files {
            let url = file.path.reduce(staged) { $0.appending(path: $1) }
            try files.setAttributes([.modificationDate: entry.date], ofItemAtPath: url.path(percentEncoded: false))
        }
        let main: URL
        switch entry.kind {
        case .page, .set:
            // Pages always get a folder of their own, which is also all they may read. See `readableFolder`.
            let target = Self.unused(folder.appending(path: Self.folderName(entry.title), directoryHint: .isDirectory))
            try files.moveItem(at: staged, to: target)
            main = entry.kind == .set ? target : entry.files[0].path.reduce(target) { $0.appending(path: $1) }
        case .image, .gif, .video:
            let name = entry.files[0].path[0]
            main = Self.unused(folder.appending(path: name))
            try files.moveItem(at: staged.appending(path: name), to: main)
        }
        Origin(sender: sender, depth: entry.kind == .page ? entry.files[0].path.count - 1 : 0).save(to: main)
        let path = main.path(percentEncoded: false)
        return ReceivedItem(path: path.hasSuffix("/") ? String(path.dropLast()) : path, entry: entry)
    }

    /// Gives new cards the sender's title, note, category and tags, once a scan has found them.
    /// Anything this library already decided, by hand or by its own rules, stays.
    public func adopt(_ received: [ReceivedItem]) throws {
        for item in received {
            guard let id = try ids(at: [item.path]).first,
                  let card = try db.query("SELECT category, summary, (SELECT COUNT(*) FROM items other WHERE other.group_key=items.group_key AND other.missing=0) FROM items WHERE id=?",
                                          [.int(id)], { (category: $0.text(0), summary: $0.text(1), versions: $0.int(2)) }).first,
                  card.versions == 1 else { continue }
            var names: [String] = []
            for tag in item.entry.tags.prefix(30) {
                if let name = try self.tag(named: Self.plainText(tag.name, limit: 60), color: TagColor(rawValue: tag.color)) { names.append(name) }
            }
            try update(id, Change(
                title: Self.plainText(item.entry.title, limit: 300),
                summary: card.summary.isEmpty ? Self.plainText(item.entry.summary, limit: 1000) : nil,
                category: card.category.isEmpty ? Self.plainText(item.entry.category, limit: 60) : nil, addTags: names), by: .agent)
        }
    }
}

// MARK: Safety

extension Library {
    /// One line of ordinary text: no control or invisible direction characters.
    static func plainText(_ text: String, limit: Int) -> String {
        let kept = text.unicodeScalars.map { scalar -> Character in
            switch scalar.properties.generalCategory {
            case .control, .lineSeparator, .paragraphSeparator: " "
            case .format where scalar != "\u{200D}": " "
            default: Character(scalar)
            }
        }
        return String(String(kept).split(separator: " ").joined(separator: " ").prefix(limit))
    }

    /// Whether a path from another Mac stays inside its own folder and is a kind of file pages and walls use.
    static func isSafe(_ path: [String]) -> Bool {
        guard (1...12).contains(path.count), let name = path.last else { return false }
        let type = (name as NSString).pathExtension.lowercased()
        return (kind(ofType: type) != nil || assetTypes.contains(type)) && path.allSatisfy { part in
            !part.isEmpty && !part.hasPrefix(".") && part.utf8.count <= 255
                && !part.contains { "/:\\".contains($0) } && !part.unicodeScalars.contains { $0.properties.generalCategory == .control }
        }
    }

    static func isSafe(_ entry: ShareEntry) -> Bool {
        guard let first = entry.files.first, entry.files.allSatisfy({ $0.size >= 0 && isSafe($0.path) }),
              Set(entry.files.map { $0.path.joined(separator: "/").lowercased() }).count == entry.files.count,
              entry.files.reduce(Int64(0), { $0.addingReportingOverflow($1.size).overflow ? .max / 2 : $0 + $1.size }) < .max / 4 else { return false }
        let kinds = entry.files.map { $0.path.last.map { ($0 as NSString).pathExtension }.flatMap(kind(ofType:)) }
        switch entry.kind {
        case .page: return kinds[0] == .page
        case .set: return kinds.allSatisfy { $0 == .image } && entry.files.allSatisfy { $0.path.count == 1 }
        case .image, .gif, .video: return entry.files.count == 1 && first.path.count == 1 && kinds[0] == entry.kind
        }
    }

    /// Kept on a received file itself, so it holds even when the file is moved or the library is rebuilt.
    struct Origin: Codable {
        var sender: String
        /// How many folders above the page it came with.
        var depth: Int
        private static let attribute = "local.paperwall.origin"

        func save(to url: URL) {
            guard let data = try? JSONEncoder().encode(self) else { return }
            _ = data.withUnsafeBytes { setxattr(url.path(percentEncoded: false), Self.attribute, $0.baseAddress, $0.count, 0, 0) }
        }

        init(sender: String, depth: Int) { self.sender = sender; self.depth = depth }

        init?(of url: URL) {
            var bytes = [UInt8](repeating: 0, count: 1024)
            let size = getxattr(url.path(percentEncoded: false), Self.attribute, &bytes, bytes.count, 0, 0)
            guard size > 0, let origin = try? JSONDecoder().decode(Self.self, from: Data(bytes.prefix(size))) else { return nil }
            self = origin
        }
    }

    /// The Mac a file was received from.
    public static func sender(of path: String) -> String? { Origin(of: URL(filePath: path))?.sender }

    /// What an open page may read. Your own pages often use files one folder up; a page someone sent
    /// only sees the folder it arrived in.
    public static func readableFolder(for page: URL) -> URL {
        let folder = page.deletingLastPathComponent()
        return (0..<min(max(Origin(of: page)?.depth ?? 1, 0), 12)).reduce(folder) { url, _ in url.deletingLastPathComponent() }
    }
}
