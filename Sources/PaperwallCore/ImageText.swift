import Foundation
import Vision

extension Library {
    struct PendingText: Sendable {
        let id: Int64
        let kind: ItemKind
        let path: String
    }

    func pendingText() throws -> [PendingText] {
        try db.query("SELECT id, kind, path FROM items WHERE missing=0 AND kind<>'page' AND text_read=0 ORDER BY kind, date DESC") {
            PendingText(id: $0.int64(0), kind: ItemKind(rawValue: $0.text(1)) ?? .image, path: $0.text(2))
        }
    }

    /// Reads the words inside images and videos so they can be searched. Runs on this Mac; nothing is uploaded.
    public func readImageText(progress: @escaping @Sendable (Int, Int) async -> Void = { _, _ in }) async throws {
        let pending = try pendingText()
        for (done, next) in pending.enumerated() {
            if Task.isCancelled { return }
            await progress(done, pending.count)
            let url = URL(filePath: next.path)
            let lines = switch next.kind {
            case .set: await Self.recognize(Self.images(in: next.path), labelled: true)
            case .video: await Self.words(inVideo: url)
            default: await Self.recognize([url], labelled: false)
            }
            try db.run("UPDATE items SET body=?, text_read=1 WHERE id=?", [.text(lines), .int(next.id)])
        }
    }

    /// Four images at a time. In a set each line starts with the file name, so a match says which image it is in.
    private static func recognize(_ files: [URL], labelled: Bool) async -> String {
        await withTaskGroup(of: (Int, String).self) { group in
            var results: [Int: String] = [:]
            var next = 0
            func add() {
                guard next < files.count else { return }
                let (index, file) = (next, files[next])
                next += 1
                group.addTask(priority: .utility) { (index, await words(in: file)) }
            }
            for _ in 0..<4 { add() }
            for await (index, text) in group {
                if !text.isEmpty { results[index] = labelled ? "\(files[index].lastPathComponent): \(text)" : text }
                add()
            }
            return results.sorted { $0.key < $1.key }.map(\.value).joined(separator: "\n")
        }
    }

    static func words(in file: URL) async -> String {
        guard let image = await thumbnail(file, maxPixels: 1800) else { return "" }
        return await words(in: image)
    }

    /// The words on screen at a few points in a video, each phrase once.
    private static func words(inVideo file: URL) async -> String {
        var lines: [String] = []
        for frame in await frames(of: file, at: [0.04, 0.2, 0.4, 0.6, 0.8, 0.95], maxPixels: 1600) {
            let line = await words(in: frame)
            if !line.isEmpty, !lines.contains(line) { lines.append(line) }
        }
        return lines.joined(separator: "\n")
    }

    private static func words(in image: CGImage) async -> String {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = [Locale.Language(identifier: "zh-Hans"), Locale.Language(identifier: "en-US")]
        let found = (try? await request.perform(on: image)) ?? []
        return found.compactMap { $0.topCandidates(1).first }.filter { $0.confidence > 0.3 }.map(\.string).joined(separator: " ")
    }
}
