import AppKit
import PDFKit
import WebKit

public enum ExportFormat: String, Sendable, CaseIterable {
    /// The originals. Pages bring along the local images, styles and scripts they use.
    case files
    case pdf
}

public struct ExportReport: Sendable {
    public let folder: URL
    public let exported: Int
    public let failed: [String]
}

extension Library {
    /// Exports go into a folder with this prefix, which scans skip so copies never reappear on the wall.
    static let exportPrefix = "Paperwall Export"

    /// Copies items into a new folder inside `destination`. The originals are only read.
    @MainActor
    public func export(
        _ ids: [Int64], as format: ExportFormat, to destination: URL, progress: @MainActor (Int, Int) -> Void = { _, _ in }
    ) async throws -> ExportReport {
        let byID = Dictionary(uniqueKeysWithValues: try items(includeHidden: true).flatMap { item in
            [(item.id, item)] + item.versions.map { ($0.id, item) }
        })
        var seen: Set<Int64> = []
        let chosen = ids.compactMap { byID[$0] }.filter { seen.insert($0.id).inserted }
        guard !chosen.isEmpty else { throw DatabaseError(message: String(localized: "There is nothing to export.")) }

        let stamp = Date().formatted(.verbatim(
            "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits)",
            timeZone: .current, calendar: .current))
        let folder = Self.unused(destination.appending(path: "\(Self.exportPrefix) \(stamp)", directoryHint: .isDirectory))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        let renderer = format == .pdf && chosen.contains { $0.kind == .page } ? PageRenderer(blocker: await PageRenderer.requestBlocker()) : nil
        defer { renderer?.close() }
        var failed: [String] = []
        for (done, item) in chosen.enumerated() {
            progress(done, chosen.count)
            do {
                switch format {
                case .files: try await Self.copyFiles(of: item, into: folder)
                case .pdf:
                    let target = Self.unused(folder.appending(path: Self.safeName(item.title) + ".pdf"))
                    let data = item.kind == .page ? await renderer?.pdf(item.url) : await Self.imagePDF(item)
                    guard let data else { throw DatabaseError(message: String(localized: "It couldn't be turned into a PDF.")) }
                    try data.write(to: target)
                }
            } catch { failed.append("\(item.title): \(error.localizedDescription)") }
        }
        progress(chosen.count, chosen.count)
        return ExportReport(folder: folder, exported: chosen.count - failed.count, failed: failed)
    }

    @concurrent
    private static func copyFiles(of item: Item, into folder: URL) async throws {
        let files = FileManager.default
        switch item.kind {
        case .image, .gif, .video:
            try files.copyItem(at: item.url, to: unused(folder.appending(path: item.url.lastPathComponent)))
        case .set:
            let target = unused(folder.appending(path: safeName(item.title), directoryHint: .isDirectory))
            try files.createDirectory(at: target, withIntermediateDirectories: true)
            for image in images(in: item.path) {
                try files.copyItem(at: image, to: unused(target.appending(path: image.lastPathComponent)))
            }
        case .page:
            try copyPage(item.url, named: item.title, into: folder)
        }
    }

    /// Copies a page and the local files it uses. Returns where the page ended up.
    @discardableResult
    static func copyPage(_ page: URL, named name: String, into folder: URL) throws -> URL {
        let files = FileManager.default
        let page = page.standardizedFileURL
        let (all, depth) = bundle(page)
        guard all.count > 1 else {
            let target = unused(folder.appending(path: safeName(name) + "." + page.pathExtension))
            try files.copyItem(at: page, to: target)
            return target
        }
        let folder = unused(folder.appending(path: folderName(name), directoryHint: .isDirectory))
        func place(_ file: URL) -> URL { file.pathComponents.dropFirst(depth).reduce(folder) { $0.appending(path: $1) } }
        for file in all {
            try files.createDirectory(at: place(file).deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.copyItem(at: file, to: place(file))
        }
        return place(page)
    }

    /// A page followed by the local files it uses. Dropping `depth` path components from each keeps the layout
    /// below their closest shared folder, so relative links still work.
    static func bundle(_ page: URL) -> (files: [URL], depth: Int) {
        let page = page.standardizedFileURL
        let assets = localAssets(of: page)
        var base = page.deletingLastPathComponent().pathComponents
        for asset in assets {
            base = Array(zip(base, asset.deletingLastPathComponent().pathComponents).prefix { $0 == $1 }.map(\.0))
        }
        return ([page] + assets, base.count)
    }

    static let assetTypes: Set = [
        "png", "jpg", "jpeg", "webp", "gif", "svg", "avif", "ico", "css", "js", "mjs", "json", "woff", "woff2", "ttf", "otf",
        "mp4", "webm", "mov", "mp3", "m4a", "wav", "pdf",
    ]

    /// Local files a page refers to, including those named in its scripts and stylesheets.
    /// Only files in the page's folder, the folder above it, or below either are taken.
    static func localAssets(of page: URL) -> [URL] {
        let page = page.standardizedFileURL
        let limit = page.deletingLastPathComponent().deletingLastPathComponent().path(percentEncoded: false)
        var found: [String: URL] = [:]
        var queue = [page]
        while let file = queue.popLast() {
            guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { continue }
            let folder = file.deletingLastPathComponent()
            for reference in references(in: data) {
                let clean = reference.split(whereSeparator: { "?#".contains($0) }).first.map(String.init) ?? ""
                for name in Set([clean, clean.removingPercentEncoding ?? clean]) {
                    let url = folder.appending(path: name).standardizedFileURL
                    let path = url.path(percentEncoded: false)
                    guard path.hasPrefix(limit), path != page.path(percentEncoded: false), found[path] == nil,
                          (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
                    else { continue }
                    found[path] = url
                    if ["css", "js", "mjs", "json"].contains(url.pathExtension.lowercased()) { queue.append(url) }
                }
            }
        }
        return found.values.sorted { $0.path() < $1.path() }
    }

    /// Short quoted or bracketed strings that end in a known file type. Skips over embedded base64 quickly.
    private static func references(in data: Data) -> Set<String> {
        var result: Set<String> = []
        data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var start = 0
            func take(_ end: Int) {
                guard end - start > 4, end - start <= 1200 else { return }
                let text = String(decoding: bytes[start..<end], as: UTF8.self)
                for part in [text] + text.split(whereSeparator: { ", \n".contains($0) }).map(String.init) {
                    let path = part.split(whereSeparator: { "?#".contains($0) }).first.map(String.init) ?? ""
                    let type = path.split(separator: ".").last.map { $0.lowercased() } ?? ""
                    if assetTypes.contains(type), !path.contains("://"), !path.hasPrefix("data:"), !path.hasPrefix("/") { result.insert(part) }
                }
            }
            for i in 0..<bytes.count {
                switch bytes[i] {
                case 0x22, 0x27, 0x28, 0x29, 0x60:  // " ' ( ) `
                    take(i)
                    start = i + 1
                default: break
                }
            }
            take(bytes.count)
        }
        return result
    }

    @concurrent
    private static func imagePDF(_ item: Item) async -> Data? {
        guard item.kind != .video else { return nil }
        let document = PDFDocument()
        for file in item.kind == .set ? images(in: item.path) : [item.url] {
            guard let image = await thumbnail(file, maxPixels: 2400),
                  let page = PDFPage(image: NSImage(cgImage: image, size: NSSize(width: image.width / 2, height: image.height / 2)))
            else { continue }
            document.insert(page, at: document.pageCount)
        }
        return document.pageCount > 0 ? document.dataRepresentation() : nil
    }

    static func safeName(_ title: String) -> String {
        let cleaned = String(title.map { "/:\\?*\"<>|\n".contains($0) ? "-" : $0 }).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return cleaned.isEmpty ? "Untitled" : String(cleaned.prefix(80))
    }

    /// A folder name that a scan won't skip, even for a page called "Library" or "Build".
    static func folderName(_ title: String) -> String {
        let name = safeName(title), lower = name.lowercased()
        let skipped = skippedFolders.contains(lower) || skippedSuffixes.contains(where: lower.hasSuffix) || name.hasPrefix(exportPrefix)
        return skipped ? name + " page" : name
    }

    /// Adds a number when the name is taken, so nothing is ever overwritten.
    static func unused(_ url: URL) -> URL {
        var candidate = url
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path(percentEncoded: false)) {
            let name = url.deletingPathExtension().lastPathComponent
            let isFolder = url.hasDirectoryPath
            let type = url.pathExtension
            candidate = url.deletingLastPathComponent().appending(
                path: isFolder || type.isEmpty ? "\(url.lastPathComponent) \(number)" : "\(name) \(number).\(type)",
                directoryHint: isFolder ? .isDirectory : .notDirectory)
            number += 1
        }
        return candidate
    }
}
