import AppKit
import PaperwallCore
import SwiftUI

/// Decoded covers, shared by every card. NSCache is thread safe and trims itself under memory pressure.
enum CoverCache {
    private nonisolated(unsafe) static let cache: NSCache<NSString, CGImageBox> = {
        let cache = NSCache<NSString, CGImageBox>()
        cache.totalCostLimit = 150_000_000
        return cache
    }()

    private final class CGImageBox: Sendable {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    static func cached(_ url: URL, _ pixels: Int) -> CGImage? {
        cache.object(forKey: "\(pixels)|\(url.path())" as NSString)?.image
    }

    static func load(_ url: URL, _ pixels: Int) async -> CGImage? {
        if let hit = cached(url, pixels) { return hit }
        guard let decoded = await Library.thumbnail(url, maxPixels: pixels) else { return nil }
        let image = await matchedToDisplay(decoded)
        cache.setObject(CGImageBox(image), forKey: "\(pixels)|\(url.path())" as NSString, cost: image.width * image.height * 4)
        return image
    }

    /// Redraws a cover the way the screen stores it. Otherwise the colors are converted on the main thread as each card scrolls in.
    @concurrent
    private static func matchedToDisplay(_ image: CGImage) async -> CGImage {
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGDisplayCopyColorSpace(CGMainDisplayID()),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return image }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage() ?? image
    }
}

/// A card's picture, or its title until there is one.
struct CardCover: View {
    let url: URL?
    let title: String
    let pixels: Int

    var body: some View {
        if let url {
            CoverImage(url: url, pixels: pixels).background(Theme.placeholder)
        } else {
            Text(title)
                .font(.system(.title3, design: .serif))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(4)
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.placeholder)
        }
    }
}

struct CoverView: View {
    let url: URL?
    let title: String
    let aspectRatio: Double
    var pixels = 1000

    var body: some View {
        Rectangle()
            .fill(Theme.placeholder)
            .aspectRatio(aspectRatio, contentMode: .fit)
            .overlay {
                if let url {
                    CoverImage(url: url, pixels: pixels)
                } else {
                    Text(title)
                        .font(.system(.title3, design: .serif))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(4)
                        .padding(20)
                }
            }
            .clipped()
    }
}

/// Draws a cover straight into a layer. SwiftUI keeps cards it has scrolled past, along with any image in them,
/// so a long wall would hold every cover at once. This view drops its picture when it leaves the window.
private struct CoverImage: NSViewRepresentable {
    let url: URL
    let pixels: Int

    func makeNSView(context: Context) -> CoverLayerView { CoverLayerView() }
    func updateNSView(_ view: CoverLayerView, context: Context) { view.show(url, pixels) }
}

private final class CoverLayerView: NSView {
    private var url: URL?
    private var pixels = 0
    private var loading: Task<Void, Never>?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.contentsGravity = .resizeAspectFill
        layer?.minificationFilter = .trilinear
        layer?.masksToBounds = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// Clicks, hovering and dragging belong to the card.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ url: URL, _ pixels: Int) {
        guard url != self.url || pixels != self.pixels else { return }
        self.url = url
        self.pixels = pixels
        refresh()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refresh()
    }

    private func refresh() {
        loading?.cancel()
        guard window != nil, let url else { layer?.contents = nil; return }
        if let image = CoverCache.cached(url, pixels) { layer?.contents = image; return }
        layer?.contents = nil
        loading = Task { [weak self, pixels] in
            let image = await CoverCache.load(url, pixels)
            guard !Task.isCancelled, let self, self.window != nil else { return }
            self.layer?.contents = image
        }
    }
}
