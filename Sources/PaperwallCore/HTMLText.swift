import Foundation

/// Pulls the title and visible text out of an HTML file without running it.
/// Works on raw bytes because some documents embed tens of megabytes of base64 images.
struct HTMLText {
    var title = ""
    var body = ""

    init(_ data: Data, limit: Int = 400_000) {
        var text: [UInt8] = []
        var titleBytes: [UInt8] = []
        text.reserveCapacity(limit)
        data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            guard let base = buffer.baseAddress else { return }
            let count = buffer.count
            func find(_ byte: UInt8, from i: Int) -> Int? {
                guard i < count, let hit = memchr(base + i, Int32(byte), count - i) else { return nil }
                return base.distance(to: UnsafeRawPointer(hit))
            }
            func matches(_ word: String, at i: Int) -> Bool {
                let bytes = Array(word.utf8)
                guard i + bytes.count <= count else { return false }
                for (k, b) in bytes.enumerated() where (buffer[i + k] | 0x20) != (b | 0x20) { return false }
                return true
            }
            func closing(_ tag: String, from i: Int) -> Int? {
                var at = i
                while let open = find(0x3C, from: at) {
                    if matches("</" + tag, at: open) { return open }
                    at = open + 1
                }
                return nil
            }
            var i = 0
            while i < count, text.count < limit {
                guard let open = find(0x3C, from: i) else {
                    text.append(contentsOf: buffer[i..<min(count, i + limit - text.count)])
                    break
                }
                if open > i { text.append(contentsOf: buffer[i..<min(open, i + limit - text.count)]) }
                if matches("<!--", at: open) {
                    var end = open + 4
                    while let dash = find(0x3E, from: end), !(buffer[dash - 1] == 0x2D && buffer[dash - 2] == 0x2D) { end = dash + 1 }
                    guard let close = find(0x3E, from: end) else { break }
                    i = close + 1
                    continue
                }
                guard let close = find(0x3E, from: open) else { break }
                i = close + 1
                for tag in ["script", "style", "svg", "noscript", "template"] where matches("<" + tag, at: open) {
                    if buffer[close - 1] != 0x2F { i = closing(tag, from: close) ?? count }
                }
                if matches("<title", at: open), titleBytes.isEmpty, let end = closing("title", from: close) {
                    titleBytes.append(contentsOf: buffer[(close + 1)..<min(end, close + 600)])
                    i = end
                }
                text.append(0x20)
            }
        }
        title = Self.clean(String(decoding: titleBytes, as: UTF8.self))
        body = Self.clean(String(decoding: text, as: UTF8.self))
    }

    private static func clean(_ raw: String) -> String {
        var s = raw
        for (entity, value) in [("&nbsp;", " "), ("&middot;", "·"), ("&mdash;", "—"), ("&ndash;", "–"), ("&lt;", "<"),
                                ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&rarr;", "→"), ("&amp;", "&")] {
            s = s.replacingOccurrences(of: entity, with: value)
        }
        return s.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }
}
