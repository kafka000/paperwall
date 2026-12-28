import Foundation

public struct ImportReport: Sendable {
    /// Where the new files are now, or already were.
    public var paths: [String] = []
    /// Folders that will be shown in place, without copying.
    public var folders: [String] = []
    /// Names of files that can't be shown on the wall.
    public var skipped: [String] = []
}

extension Library {
    public static var defaultImportFolder: URL { URL.documentsDirectory.appending(path: "Paperwall", directoryHint: .isDirectory) }

    public static func canImport(_ url: URL) -> Bool {
        url.hasDirectoryPath || kind(ofType: url.pathExtension) != nil
    }

    /// Copies loose files into the import folder and adds folders where they are. The originals stay put.
    /// Files already inside a scanned folder aren't copied again.
    public func importFiles(_ urls: [URL], into folder: URL = Library.defaultImportFolder) throws -> ImportReport {
        var report = ImportReport()
        let files = FileManager.default
        // One spelling for every path: /private/tmp and /tmp are the same place.
        let folder = try Self.made(folder, unless: urls.allSatisfy(\.hasDirectoryPath))
        for url in urls.map(\.standardizedFileURL) {
            var isFolder: ObjCBool = false
            let path = url.path(percentEncoded: false)
            guard files.fileExists(atPath: path, isDirectory: &isFolder) else { report.skipped.append(url.lastPathComponent); continue }
            if isFolder.boolValue {
                let clean = path.hasSuffix("/") ? String(path.dropLast()) : path
                if try !sources().contains(where: { clean == $0.path || clean.hasPrefix($0.path + "/") }) { try setSource(clean, includeImages: true) }
                report.folders.append(clean)
                continue
            }
            guard let kind = Self.kind(ofType: url.pathExtension) else { report.skipped.append(url.lastPathComponent); continue }
            if try db.query("SELECT 1 FROM copies WHERE path=?", [.text(path)], { $0.int(0) }).first != nil {
                report.paths.append(path)
                continue
            }
            try prepare(folder)
            if kind == .page {
                report.paths.append(try Self.copyPage(url, named: Self.fallbackTitle(path), into: folder).path(percentEncoded: false))
            } else {
                // Images right inside a source always get their own card, never a set or a page's picture.
                let target = Self.unused(folder.appending(path: url.lastPathComponent))
                try files.copyItem(at: url, to: target)
                report.paths.append(target.path(percentEncoded: false))
            }
        }
        return report
    }

    /// Saves a picture that came from the clipboard.
    public func importImage(_ png: Data, named name: String, into folder: URL = Library.defaultImportFolder) throws -> ImportReport {
        let folder = try Self.made(folder)
        try prepare(folder)
        let target = Self.unused(folder.appending(path: Self.safeName(name) + ".png"))
        try png.write(to: target)
        return ImportReport(paths: [target.path(percentEncoded: false)])
    }

    /// Paths can only be normalized once the folder exists.
    static func made(_ folder: URL, unless isUnneeded: Bool = false) throws -> URL {
        if !isUnneeded { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        return folder.standardizedFileURL
    }

    func prepare(_ folder: URL) throws {
        let path = folder.standardizedFileURL.path(percentEncoded: false)
        let clean = path.hasSuffix("/") ? String(path.dropLast()) : path
        guard try !sources().contains(where: { $0.path == clean && $0.includeImages }) else { return }
        try setSource(clean, includeImages: true)
    }

    /// The items at these paths, newest scan included. Images that joined a set return the set.
    public func ids(at paths: [String]) throws -> [Int64] {
        try paths.compactMap { path in
            try db.query("SELECT item_id FROM copies WHERE path=? OR path=? LIMIT 1", [.text(path), .text((path as NSString).deletingLastPathComponent)]) { $0.int64(0) }.first
        }
    }
}
