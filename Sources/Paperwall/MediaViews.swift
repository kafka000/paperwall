import AVKit
import PaperwallCore
import SwiftUI

/// Plays a GIF or a silent, looping video in place of a card's cover.
struct MovingCover: NSViewRepresentable {
    let url: URL
    let kind: ItemKind

    func makeNSView(context: Context) -> NSView { kind == .gif ? GIFView(url, fills: true) : LoopView(url) }
    func updateNSView(_ view: NSView, context: Context) {}
    static func dismantleNSView(_ view: NSView, coordinator: ()) { (view as? LoopView)?.stop() }
}

private final class LoopView: NSView {
    private let player = AVQueuePlayer()
    private var looper: AVPlayerLooper?
    private let picture = AVPlayerLayer()

    init(_ url: URL) {
        super.init(frame: .zero)
        wantsLayer = true
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        picture.player = player
        picture.videoGravity = .resizeAspectFill
        layer?.addSublayer(picture)
        player.play()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = bounds
        CATransaction.commit()
    }

    func stop() {
        player.pause()
        looper?.disableLooping()
        player.removeAllItems()
    }
}

private final class GIFView: NSImageView {
    private let fills: Bool

    init(_ url: URL, fills: Bool) {
        self.fills = fills
        super.init(frame: .zero)
        image = NSImage(contentsOf: url)
        animates = true
        imageScaling = fills ? .scaleAxesIndependently : .scaleProportionallyDown
        setContentCompressionResistancePriority(.init(1), for: .horizontal)
        setContentCompressionResistancePriority(.init(1), for: .vertical)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// Clicks on a card belong to the card.
    override func hitTest(_ point: NSPoint) -> NSView? { fills ? nil : super.hitTest(point) }
}

/// A GIF at its own size, or smaller when the window is.
struct GIFPreview: NSViewRepresentable {
    let url: URL
    let isPlaying: Bool
    func makeNSView(context: Context) -> NSImageView { GIFView(url, fills: false) }
    func updateNSView(_ view: NSImageView, context: Context) { view.animates = isPlaying }
}

struct VideoPreview: NSViewRepresentable {
    let url: URL
    let isActive: Bool

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = true
        view.player = AVPlayer(url: url)
        view.player?.play()
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) { if !isActive { view.player?.pause() } }
    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
        view.player = nil
    }
}

/// Says what a card is when its picture alone doesn't: a set, a GIF or a video.
struct KindBadge: View {
    let item: Item

    var body: some View {
        Group {
            switch item.kind {
            case .set: Label("\(item.count)", systemImage: "square.stack")
            case .gif: Text(verbatim: "GIF")
            case .video: Label(item.duration > 0 ? item.duration.clock : "", systemImage: "play.fill")
            case .page, .image: EmptyView()
            }
        }
        .font(.system(size: 11, weight: .medium).monospacedDigit())
        .foregroundStyle(.white)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(.black.opacity(0.55), in: .capsule)
        .padding(9)
    }
}

extension Double {
    /// Seconds as 0:42 or 1:03:20.
    var clock: String {
        let time = Duration.seconds(self.rounded())
        return time.formatted(.time(pattern: self >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}
