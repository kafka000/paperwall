import AppKit
import PaperwallCore
import SwiftUI

struct WallView: View {
    @Bindable var model: WallModel
    /// Off while a tab covers the wall.
    let isActive: Bool
    @AppStorage("cardWidth") private var cardWidth = 250.0
    @AppStorage("groupsByMonth") private var groupsByMonth = true
    @State private var store = WallLayoutStore()
    @State private var width = 0.0
    /// The stretch of wall that has cards in it, a little more than fits on screen.
    @State private var band = 0...0
    @State private var position = ScrollPosition()
    @State private var isDropping = false
    @FocusState private var focused: Bool

    private static let bandStep = 160.0

    /// Names and search results aren't in date order, so months only apply to the dated sorts.
    private var splitsByMonth: Bool {
        groupsByMonth && model.sort != .name && model.passages.isEmpty && !(model.filter ?? .all).isShortSpan
    }

    var body: some View {
        let layout = store.layout(model.visible, version: model.visibleVersion, width: width, cardWidth: cardWidth, byMonth: splitsByMonth, passages: model.passages)
        let range = Double(band.lowerBound) * Self.bandStep...Double(band.upperBound) * Self.bandStep
        VStack(spacing: 0) {
            if case .tag(let name) = model.filter { TagBar(model: model, name: name) }
            ScrollView {
                WallCards(model: model, layout: layout, range: range)
            }
            .scrollPosition($position)
            .onScrollGeometryChange(for: ClosedRange<Double>.self, of: { $0.visibleRect.minY...max($0.visibleRect.minY, $0.visibleRect.maxY) }) { _, visible in
                store.viewport = visible
                let next = Int((visible.lowerBound / Self.bandStep).rounded(.down)) - 3...Int((visible.upperBound / Self.bandStep).rounded(.up)) + 3
                if next != band { band = next }
            }
            .focusable(isActive)
            .focused($focused)
            .focusEffectDisabled()
            .onKeyPress(phases: [.down, .repeat]) { press in
                guard isActive, handle(press, layout) else { return .ignored }
                if let id = model.selected?.id { show(id, in: layout) }
                return .handled
            }
            .onChange(of: model.revealed) {
                if let id = model.revealed, let frame = layout.frame(of: id) {
                    position.scrollTo(y: max(0, frame.midY - (store.viewport.upperBound - store.viewport.lowerBound) / 2))
                }
            }
            .onChange(of: model.filter) { position.scrollTo(y: 0) }
            .onChange(of: model.query) { position.scrollTo(y: 0) }
            .onGeometryChange(for: Double.self, of: { Double($0.size.width) }) { width = $0 }
            .overlay { SteadyPointer() }
            .overlay { if model.visible.isEmpty { EmptyWall(model: model) } }
        }
        .background(Theme.wall)
        .overlay(alignment: .bottom) {
            if model.selecting || model.selection.count > 1 { SelectionBar(model: model) }
        }
        .animation(.snappy(duration: 0.2), value: model.selecting || model.selection.count > 1)
        .overlay { if isDropping { DropHint() } }
        .dropDestination(for: URL.self) { urls, _ in
            // Cards dragged off the wall and back are already here.
            let new = urls.filter { model.cards(at: [$0]).isEmpty }
            model.importFiles(new)
            return !new.isEmpty
        } isTargeted: { isOver in
            // A card on its way to a tag in the sidebar starts out over the wall.
            let dragged = NSPasteboard(name: .drag).readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
            isDropping = isOver && model.cards(at: dragged).isEmpty
        }
        .onPasteCommand(of: [.fileURL, .png, .tiff]) { _ in model.paste() }
        .onExitCommand { model.clearSelection() }
        .onCommand(#selector(NSResponder.selectAll(_:))) { model.selectAll() }
        .onAppear { focused = isActive }
        .onChange(of: isActive) { focused = isActive }
        .onChange(of: model.selected?.id) { if isActive, model.selected != nil { focused = true } }
    }

    /// Scrolls just far enough to bring a card fully into view.
    private func show(_ id: Item.ID, in layout: WallLayout) {
        guard let frame = layout.frame(of: id) else { return }
        let view = store.viewport, tall = view.upperBound - view.lowerBound
        if frame.minY - Theme.gap < view.lowerBound {
            position.scrollTo(y: max(0, frame.minY - Theme.gap))
        } else if frame.maxY + Theme.gap > view.upperBound {
            position.scrollTo(y: min(frame.minY - Theme.gap, frame.maxY + Theme.gap - tall))
        }
    }

    /// Returns whether the key was used. Moves the selection or opens the selected card.
    private func handle(_ press: KeyPress, _ layout: WallLayout) -> Bool {
        let direction: WallLayout.Direction? = switch press.key {
        case .leftArrow: .left
        case .rightArrow: .right
        case .upArrow: .up
        case .downArrow: .down
        default: nil
        }
        if let direction {
            model.select(layout.neighbor(of: model.selected?.id, direction))
            return true
        }
        guard press.key == .space || press.key == .return, let id = model.selected?.id else { return false }
        model.open(id)
        return true
    }
}

/// The cards and month headings near the screen, each at its own spot.
private struct WallCards: View {
    let model: WallModel
    let layout: WallLayout
    let range: ClosedRange<Double>

    var body: some View {
        let showsPicks = model.selecting || model.selection.count > 1
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(layout.headings(in: range)) { heading in
                SectionHeading(title: heading.title, count: heading.count)
                    .frame(height: WallHeading.height - 6, alignment: .bottomLeading)
                    .offset(x: Theme.gap, y: heading.y)
            }
            ForEach(layout.cells(in: range)) { cell in
                let isSelected = model.selection.contains(cell.id)
                CardView(
                    model: model, item: cell.item, size: cell.frame.size, coverHeight: cell.coverHeight, isSelected: isSelected,
                    showsPick: model.selecting || (isSelected && showsPicks), tags: model.tags(of: cell.item),
                    passage: model.passages[cell.id] ?? "", query: model.query)
                    .equatable()
                    .offset(x: cell.frame.minX, y: cell.frame.minY)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: layout.height)
    }
}

private struct SectionHeading: View {
    let title: String
    let count: Int

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).font(.system(size: 17, weight: .semibold))
            Text(count, format: .number).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        }
        .padding(.leading, 4)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct DropHint: View {
    var body: some View {
        RoundedRectangle(cornerRadius: Theme.radius)
            .strokeBorder(.tint, style: StrokeStyle(lineWidth: 2.5, dash: [9, 7]))
            .overlay {
                Label("Drop to add to your wall", systemImage: "plus.rectangle.on.folder")
                    .font(.title3.weight(.medium))
                    .padding(.horizontal, 22)
                    .padding(.vertical, 14)
                    .glassEffect(.regular, in: .capsule)
            }
            .padding(12)
            .allowsHitTesting(false)
    }
}

private struct EmptyWall: View {
    let model: WallModel

    var body: some View {
        if model.sources.isEmpty {
            ContentUnavailableView {
                Label("Your wall is empty", systemImage: "square.grid.2x2")
            } description: {
                Text("Add a folder of web pages, images or videos, or drop files here.")
            } actions: {
                Button("Add Folder…") { model.chooseFolder() }.buttonStyle(.borderedProminent)
                Button("Import Files…") { model.chooseImports() }
            }
        } else if !model.query.isEmpty {
            ContentUnavailableView.search(text: model.query)
        } else if model.activity == nil {
            ContentUnavailableView("Nothing here yet", systemImage: "square.grid.2x2")
        }
    }
}

struct CardView: View, Equatable {
    let model: WallModel
    let item: Item
    let size: CGSize
    let coverHeight: Double
    let isSelected: Bool
    let showsPick: Bool
    let tags: [PaperwallCore.Tag]
    let passage: String
    let query: String
    @State private var hovering = false
    @State private var isPlaying = false

    /// Clicking one card leaves the others as they are.
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.isSelected == b.isSelected && a.showsPick == b.showsPick && a.size == b.size && a.coverHeight == b.coverHeight
            && a.item == b.item && a.tags == b.tags && a.passage == b.passage && (a.passage.isEmpty || a.query == b.query)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CardCover(url: model.coverURL(item), title: item.title, pixels: size.width > 340 ? 1000 : 720)
                .frame(width: size.width, height: coverHeight)
                .overlay { if isPlaying { MovingCover(url: item.url, kind: item.kind) } }
                .overlay(alignment: .bottomLeading) {
                    if !item.hasCaption, hovering { ImageName(name: item.title) }
                }
                .overlay(alignment: .topTrailing) {
                    if item.kind != .page, item.kind != .image { KindBadge(item: item) }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !item.hasCaption, !tags.isEmpty { ImageTags(tags: tags) }
                }
                .overlay(alignment: .topLeading) {
                    if showsPick || hovering || item.favorite { CardMarks(model: model, item: item, isPicked: showsPick ? isSelected : nil, showsActions: hovering && !showsPick) }
                }
                .clipShape(.rect(cornerRadius: Theme.radius))
                .overlay {
                    RoundedRectangle(cornerRadius: Theme.radius)
                        .strokeBorder(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary.opacity(0.08)), lineWidth: isSelected ? 3 : 1)
                }
                .background {
                    if hovering { RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.wall).shadow(color: .black.opacity(0.16), radius: 14, y: 6) }
                }
            if item.hasCaption {
                CardCaption(title: item.title, lines: Int(CardText.lines(item.title, width: size.width - 8)), category: item.category, date: item.date, tags: tags)
                    .padding(.top, 9)
            }
            if !passage.isEmpty { PassageText(passage: passage, query: query) }
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .contentShape(.rect)
        .scaleEffect(hovering ? 1.012 : 1)
        .animation(.snappy(duration: 0.18), value: hovering)
        .onHover { hovering = $0 }
        .task(id: hovering) {
            // Waits for the pointer to settle, so scrolling past a video doesn't start it.
            if hovering, item.plays { try? await Task.sleep(for: .milliseconds(180)) }
            isPlaying = hovering && item.plays && !Task.isCancelled
        }
        #if DEBUG
        .onAppear { if ProcessInfo.processInfo.environment["PAPERWALL_HOVER"] == "1" { hovering = true } }
        #endif
        .onTapGesture(count: 2) { model.open(item.id) }
        .simultaneousGesture(TapGesture().onEnded { model.click(item.id, NSEvent.modifierFlags) })
        .draggable(item.url) { DragPreview(url: model.coverURL(item), title: item.title) }
        .contextMenu { ItemMenu(model: model, item: item) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.title)
        .accessibilityValue(([item.favorite ? String(localized: "Favorite") : "", item.category] + tags.map(\.path)).filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.open(item.id) }
        .accessibilityAction(named: item.favorite ? "Remove from Favorites" : "Add to Favorites") { model.toggleFavorite([item.id]) }
    }
}

/// The check mark while picking, the star of a favorite, and quick actions under the pointer.
private struct CardMarks: View {
    let model: WallModel
    let item: Item
    /// nil when cards aren't being picked.
    let isPicked: Bool?
    let showsActions: Bool

    var body: some View {
        HStack(spacing: 6) {
            if let isPicked { PickMark(isPicked: isPicked) }
            if showsActions {
                Button { model.toggleFavorite([item.id]) } label: { FavoriteMark(isOn: item.favorite) }
                    .buttonStyle(.plain)
                    .help(item.favorite ? "Remove from Favorites" : "Add to Favorites")
                Menu { TagButtons(model: model, ids: [item.id]) } label: { RoundMark(icon: item.tags.isEmpty ? "tag" : "tag.fill", color: .white) }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Tags")
            } else if item.favorite {
                FavoriteMark(isOn: true)
            }
        }
        .padding(9)
    }
}

private struct FavoriteMark: View {
    let isOn: Bool
    var body: some View { RoundMark(icon: isOn ? "star.fill" : "star", color: isOn ? .yellow : .white) }
}

private struct RoundMark: View {
    let icon: String
    let color: Color

    var body: some View {
        Image(systemName: icon)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 26, height: 26)
            .background(.black.opacity(0.55), in: .circle)
            .contentShape(.circle)
    }
}

private struct DragPreview: View {
    let url: URL?
    let title: String

    var body: some View {
        if let url, let image = CoverCache.cached(url, 1000) ?? CoverCache.cached(url, 720) {
            Image(decorative: image, scale: 2)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 160, maxHeight: 160)
                .clipShape(.rect(cornerRadius: 8))
        } else {
            Text(title).padding(8)
        }
    }
}

private struct CardCaption: View {
    let title: String
    let lines: Int
    let category: String
    let date: Date
    let tags: [PaperwallCore.Tag]

    private var day: String {
        let style = Date.FormatStyle.dateTime.month(.abbreviated).day().locale(.interface)
        return date.formatted(Month.calendar.isDate(date, equalTo: .now, toGranularity: .year) ? style : style.year())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(lines)
                .frame(height: CardText.titleLine * Double(lines), alignment: .topLeading)
                .padding(.bottom, 3)
            Text("\(category.isEmpty ? "" : category + " · ")\(day)")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(height: CardText.dayRow)
            if !tags.isEmpty {
                TagChips(tags: tags, limit: 3)
                    .frame(height: CardText.tagRow, alignment: .bottomLeading)
            }
        }
        .padding(.horizontal, 4)
    }
}

/// Images have no caption, so their tags sit on the picture.
private struct ImageTags: View {
    let tags: [PaperwallCore.Tag]

    var body: some View {
        TagChips(tags: tags, limit: 2)
            .padding(3)
            .background(Theme.wall, in: .capsule)
            .padding(8)
    }
}

private struct ImageName: View {
    let name: String

    var body: some View {
        Text(name)
            .font(.system(size: 11, weight: .medium))
            .lineLimit(1)
            .truncationMode(.middle)
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.top, 28)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.linearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom))
    }
}

private struct PassageText: View {
    let passage: String
    let query: String

    var body: some View {
        Text(highlighted)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .lineLimit(3)
            .padding(.horizontal, 4)
            .padding(.bottom, 4)
    }

    private var highlighted: AttributedString {
        var text = AttributedString(passage)
        for word in query.split(whereSeparator: \.isWhitespace) {
            guard let range = text.range(of: String(word), options: .caseInsensitive) else { continue }
            text[range].foregroundColor = .primary
            text[range].font = .system(size: 11, weight: .semibold)
        }
        return text
    }
}

private struct PickMark: View {
    let isPicked: Bool

    var body: some View {
        Image(systemName: isPicked ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 20, weight: .medium))
            .foregroundStyle(.white, isPicked ? AnyShapeStyle(.tint) : AnyShapeStyle(.white))
            .shadow(color: .black.opacity(0.45), radius: 3)
            .frame(width: 26, height: 26)
    }
}

private struct SelectionBar: View {
    let model: WallModel

    var body: some View {
        HStack(spacing: 14) {
            Text(model.selection.isEmpty ? "Click cards to pick them" : "\(model.selection.count) selected")
                .font(.callout.weight(.medium))
                .monospacedDigit()
            Divider().frame(height: 18)
            Button("Select All") { model.selectAll() }
            Group {
                Menu("Tag") { TagButtons(model: model, ids: model.picked) }
                Menu("Move") { CategoryButtons(model: model, ids: model.picked, current: nil) }
                Menu("Export") { ExportButtons(model: model, ids: model.picked) }
                Button("Send…") { model.sendNearby(model.picked) }
            }
            .menuStyle(.button)
            .fixedSize()
            .disabled(model.selection.isEmpty)
            Button("Done") { model.clearSelection() }
                .buttonStyle(.borderedProminent)
        }
        .padding(.leading, 18)
        .padding(.trailing, 12)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .capsule)
        .padding(.bottom, 22)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

struct ExportButtons: View {
    let model: WallModel
    let ids: [Item.ID]

    var body: some View {
        Button("Original Files…") { model.export(ids, as: .files) }
        Button("PDF…") { model.export(ids, as: .pdf) }
    }
}

private struct CategoryButtons: View {
    let model: WallModel
    let ids: [Item.ID]
    let current: String?

    var body: some View {
        ForEach(model.categories) { category in
            Button(category.name) { model.update(ids, .init(category: category.name)) }
                .disabled(category.name == current)
        }
        if !model.categories.isEmpty { Divider() }
        Button("New Category…") { model.newCategoryItems = ids }
    }
}

struct ItemMenu: View {
    let model: WallModel
    let item: Item

    var body: some View {
        let targets = model.targets(for: item.id)
        if targets.count > 1 {
            Button("Open \(targets.count) Tabs") { model.open(targets) }
                .disabled(targets.count > 20)
            Divider()
        } else {
            Button("Open") { model.open(item.id) }
            Button("Open in Background Tab") { model.open(item.id, inBackground: true) }
            if item.kind == .page { Button("Open in Browser") { model.openOutside(item.path) } }
            Button("Show in Finder") { model.reveal(item.path) }
            Button("Copy Path") { model.copy(item.path) }
            Divider()
        }
        Menu(targets.count == 1 ? "Export" : "Export \(targets.count) Items") { ExportButtons(model: model, ids: targets) }
        Button("Send to Nearby Mac…") { model.sendNearby(targets) }
        Menu("Tags") { TagButtons(model: model, ids: targets) }
        Menu("Move to Category") { CategoryButtons(model: model, ids: targets, current: targets.count == 1 ? item.category : nil) }
        Button(item.favorite ? "Remove from Favorites" : "Add to Favorites") {
            model.update(targets, .init(favorite: !item.favorite))
        }
        Button(item.hidden ? "Show on Wall" : "Hide from Wall") { model.update(targets, .init(hidden: !item.hidden)) }
    }
}

/// The wall only ever shows an arrow, but AppKit sets it again on every step of a scroll. With a pointer color or size
/// chosen in Accessibility settings, macOS redraws the pointer each time, which took over a third of every frame.
/// This sits above the window's main pane in the responder chain and drops requests that wouldn't change anything.
private struct SteadyPointer: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Finder() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Finder: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else { return }
            Task { PointerFilter.shared.install(near: self) }
        }
    }

    /// Never released, because a view doesn't keep its next responder alive.
    private final class PointerFilter: NSResponder {
        static let shared = PointerFilter()

        private weak var pane: NSView?

        func install(near view: NSView) {
            var place: NSView? = view
            while let candidate = place, !(candidate.nextResponder is NSViewController) { place = candidate.superview }
            guard let place, let controller = place.nextResponder, controller.nextResponder !== self else { return }
            pane = place
            nextResponder = controller.nextResponder
            controller.nextResponder = self
        }

        override func cursorUpdate(with event: NSEvent) {
            // Near the edges, the pointer may need to turn into a resize arrow.
            guard let pane, pane.bounds.insetBy(dx: 12, dy: 12).contains(pane.convert(event.locationInWindow, from: nil)) else { return super.cursorUpdate(with: event) }
            if NSCursor.current != .arrow { NSCursor.arrow.set() }
        }
    }
}
