import AppKit
import PaperwallCore

extension Month {
    var title: String { start.formatted(.dateTime.year().month(.wide).locale(.interface)) }
    /// "December" in English and "12月" in Chinese, whose wide form spells the number out.
    var name: String { start.formatted(.dateTime.month(Locale.interface.identifier.hasPrefix("zh") ? .abbreviated : .wide).locale(.interface)) }
}

/// One card and where it goes on the wall.
struct WallCell: Identifiable {
    let item: Item
    let frame: CGRect
    let coverHeight: Double
    var id: Item.ID { item.id }
}

struct WallHeading: Identifiable {
    static let height = 44.0
    let id: String
    let title: String
    let count: Int
    let y: Double
}

/// Places every card up front, so the wall only has to draw the ones near the screen.
struct WallLayout {
    private(set) var cells: [WallCell] = []
    private(set) var headings: [WallHeading] = []
    private(set) var height = Theme.gap
    /// Positions in `cells`, by month and then by column.
    private var sections: [[[Int]]] = []
    private var positions: [Item.ID: (section: Int, column: Int, row: Int)] = [:]

    init() {}

    init(_ items: [Item], width: Double, cardWidth: Double, byMonth: Bool, passages: [Item.ID: String]) {
        let gap = Theme.gap
        let count = max(1, Int((width - gap) / (cardWidth + gap)))
        let columnWidth = max(60, (width - gap * Double(count + 1)) / Double(count))
        // Items arrive sorted by date, so each month is one unbroken run.
        var runs: [ArraySlice<Item>] = []
        if byMonth {
            var start = 0
            for index in items.indices where items[index].month != items[start].month {
                runs.append(items[start..<index])
                start = index
            }
            if !items.isEmpty { runs.append(items[start...]) }
        } else { runs = [items[...]] }

        cells.reserveCapacity(items.count)
        var top = gap
        for run in runs {
            if runs.count > 1, let month = run.first?.month {
                headings.append(WallHeading(id: month.description, title: month.title, count: run.count, y: top))
                top += WallHeading.height
            } else if runs.count > 1 {
                headings.append(WallHeading(id: "undated", title: String(localized: "No Date"), count: run.count, y: top))
                top += WallHeading.height
            }
            var bottoms = Array(repeating: top, count: count)
            var columns = Array(repeating: [Int](), count: count)
            for item in run {
                // The shortest column gets the next card, so reading order stays roughly newest to oldest.
                let x = bottoms.indices.min { bottoms[$0] < bottoms[$1] } ?? 0
                let cover = (columnWidth / max(item.aspectRatio, 0.45)).rounded()
                let total = cover + CardText.height(item, width: columnWidth, hasPassage: !(passages[item.id] ?? "").isEmpty)
                positions[item.id] = (sections.count, x, columns[x].count)
                columns[x].append(cells.count)
                cells.append(WallCell(
                    item: item, frame: CGRect(x: gap + Double(x) * (columnWidth + gap), y: bottoms[x], width: columnWidth, height: total), coverHeight: cover))
                bottoms[x] += total + gap
            }
            sections.append(columns)
            top = bottoms.max() ?? top
        }
        height = top
    }

    /// Cards and headings that reach into a stretch of the wall.
    func cells(in range: ClosedRange<Double>) -> [WallCell] { cells.filter { $0.frame.maxY >= range.lowerBound && $0.frame.minY <= range.upperBound } }
    func headings(in range: ClosedRange<Double>) -> [WallHeading] { headings.filter { $0.y + WallHeading.height >= range.lowerBound && $0.y <= range.upperBound } }

    func frame(of id: Item.ID) -> CGRect? {
        positions[id].map { cells[sections[$0.section][$0.column][$0.row]].frame }
    }

    enum Direction { case left, right, up, down }

    /// The card next to `id`. Moving past the top or bottom of a month continues in the next one.
    func neighbor(of id: Item.ID?, _ direction: Direction) -> Item.ID? {
        guard let id, let (s, x, y) = positions[id] else { return cells.first?.id }
        let columns = sections[s]
        switch direction {
        case .left, .right:
            let next = x + (direction == .left ? -1 : 1)
            guard columns.indices.contains(next), !columns[next].isEmpty else { return id }
            return cells[columns[next][min(y, columns[next].count - 1)]].id
        case .up:
            if y > 0 { return cells[columns[x][y - 1]].id }
            return s > 0 ? Self.column(sections[s - 1], near: x)?.last.map { cells[$0].id } ?? id : id
        case .down:
            if y + 1 < columns[x].count { return cells[columns[x][y + 1]].id }
            return s + 1 < sections.count ? Self.column(sections[s + 1], near: x)?.first.map { cells[$0].id } ?? id : id
        }
    }

    /// Short months don't fill every column, so this falls back to the closest one to the left.
    private static func column(_ columns: [[Int]], near x: Int) -> [Int]? { columns.prefix(x + 1).last { !$0.isEmpty } }
}

/// How much room the words under a cover need. Worked out before drawing, so cards never move once they're on screen.
enum CardText {
    static let titleLine = 17.0, tagRow = 23.0, dayRow = 16.0, passageRow = 46.0

    static func height(_ item: Item, width: Double, hasPassage: Bool) -> Double {
        var height = 0.0
        if item.hasCaption { height = 9 + titleLine * lines(item.title, width: width - 8) + 3 + dayRow + (item.tags.isEmpty ? 0 : tagRow) + 4 }
        if hasPassage { height += passageRow }
        return height
    }

    static func lines(_ title: String, width: Double) -> Double { titleWidth(title) > width ? 2 : 1 }

    private nonisolated(unsafe) static let widths: NSCache<NSString, NSNumber> = {
        let cache = NSCache<NSString, NSNumber>()
        cache.countLimit = 20_000
        return cache
    }()
    private nonisolated(unsafe) static let font = NSFont.systemFont(ofSize: 13, weight: .medium)

    private static func titleWidth(_ title: String) -> Double {
        if let known = widths.object(forKey: title as NSString) { return known.doubleValue }
        let width = Double((title as NSString).size(withAttributes: [.font: font]).width.rounded(.up)) + 1
        widths.setObject(width as NSNumber, forKey: title as NSString)
        return width
    }
}

/// Keeps the last layout, so clicking a card or typing doesn't place the whole wall again.
@MainActor
final class WallLayoutStore {
    private struct Key: Equatable { let version: Int, width: Double, cardWidth: Double, byMonth: Bool }
    private var key: Key?
    private var layout = WallLayout()
    /// Where the wall is scrolled to.
    var viewport: ClosedRange<Double> = 0...0

    func layout(_ items: [Item], version: Int, width: Double, cardWidth: Double, byMonth: Bool, passages: [Item.ID: String]) -> WallLayout {
        let new = Key(version: version, width: width, cardWidth: cardWidth, byMonth: byMonth)
        if new != key {
            key = new
            layout = width > 0 ? WallLayout(items, width: width, cardWidth: cardWidth, byMonth: byMonth, passages: passages) : WallLayout()
        }
        return layout
    }
}
