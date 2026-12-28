import Foundation

public enum ItemKind: String, Sendable, Codable, CaseIterable {
    case page, image, gif, video
    /// A folder with many images, shown as one card.
    case set
}

/// Who last set a title or category. A person's choice is never replaced by an agent or a scan.
public enum Editor: String, Sendable { case auto, agent, user }

public struct Item: Identifiable, Equatable, Sendable {
    public let id: Int64
    public let kind: ItemKind
    public let path: String
    public let groupKey: String
    public let title: String
    public let summary: String
    public let category: String
    public let categorySource: Editor
    public let favorite: Bool
    public let hidden: Bool
    public let size: Int
    /// Number of images in a set; 1 for everything else.
    public let count: Int
    public let date: Date
    public let cover: String
    public let coverWidth: Int
    public let coverHeight: Int
    public let tags: [String]
    /// Length of a video in seconds; 0 for everything else.
    public let duration: Double
    /// nil when the file has no real date.
    public let month: Month?
    /// Other documents with the same title: older drafts, templates, backups. Newest first.
    public var versions: [Version] = []

    public struct Version: Identifiable, Hashable, Sendable {
        public let id: Int64
        public let path: String
        public let date: Date
    }

    public var url: URL { URL(filePath: path) }
    public var aspectRatio: Double {
        coverWidth > 0 && coverHeight > 0 ? Double(coverWidth) / Double(coverHeight) : 1.25
    }
    public var needsReview: Bool { kind == .page && category.isEmpty }
    /// Pictures speak for themselves on the wall; everything else shows its title.
    public var hasCaption: Bool { kind != .image && kind != .gif }
    /// Something that moves when the pointer is over it.
    public var plays: Bool { kind == .gif || kind == .video }
}

/// A calendar month, for grouping items by time.
public struct Month: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let year: Int
    public let number: Int

    public init(year: Int, number: Int) {
        self.year = year
        self.number = number
    }

    /// nil when the file has no real date: archives without one unpack as 1980.
    public init?(_ date: Date) {
        let parts = Self.calendar.dateComponents([.year, .month], from: date)
        guard let year = parts.year, let number = parts.month, year >= 1990 else { return nil }
        self.init(year: year, number: number)
    }

    public static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        return calendar
    }()

    public var start: Date { Self.calendar.date(from: DateComponents(year: year, month: number)) ?? .distantPast }
    public var description: String { String(format: "%04d-%02d", year, number) }
    public static func < (a: Month, b: Month) -> Bool { (a.year, a.number) < (b.year, b.number) }
}

public enum TagColor: String, CaseIterable, Sendable { case red, orange, yellow, green, blue, purple, gray }

/// Tags can sit inside other tags, like folders. The name spells out the whole path: "Clients/Acme".
public struct Tag: Identifiable, Hashable, Sendable {
    public let name: String
    public let color: TagColor
    public var id: String { name }

    public init(name: String, color: TagColor) {
        self.name = name
        self.color = color
    }

    /// The last part of the name.
    public var leaf: String { name.split(separator: "/").last.map(String.init) ?? name }
    public var parent: String? { Self.parent(of: name) }
    /// The whole path, for places that show a tag on its own.
    public var path: String { Self.path(name) }

    public static func path(_ name: String) -> String { name.replacing("/", with: " › ") }
    public static func parent(of name: String) -> String? { name.lastIndex(of: "/").map { String(name[..<$0]) } }
    /// "a/b/c", "a/b" and "a" for "a/b/c".
    public static func lineage(of name: String) -> [String] { Array(sequence(first: name, next: parent)) }
    /// Whether `name` is `tag` or sits somewhere inside it.
    public static func contains(_ tag: String, _ name: String) -> Bool { name == tag || name.hasPrefix(tag + "/") }
}

/// A tag with everything inside it.
public struct TagNode: Identifiable, Hashable, Sendable {
    public let tag: Tag
    public let children: [TagNode]
    public var id: String { tag.name }

    /// Keeps the order tags came in, with each one's children right under it.
    public static func tree(_ tags: [Tag]) -> [TagNode] {
        let inside = Dictionary(grouping: tags, by: { $0.parent ?? "" })
        func nodes(_ parent: String) -> [TagNode] { (inside[parent] ?? []).map { TagNode(tag: $0, children: nodes($0.name)) } }
        return nodes("")
    }

    public var flat: [Tag] { [tag] + children.flatMap(\.flat) }
}

public struct Source: Identifiable, Equatable, Sendable {
    public let path: String
    public let includeImages: Bool
    public var id: String { path }
    public var name: String { URL(filePath: path).lastPathComponent }
}

public struct CategoryCount: Identifiable, Equatable, Sendable {
    public let name: String
    public let count: Int
    public var id: String { name }
}

public struct ScanReport: Sendable, Equatable {
    public var added = 0
    public var updated = 0
    public var removed = 0
    public var duplicates = 0
    public var unreadable: [String] = []
}
