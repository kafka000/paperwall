import AppKit
import ImageIO
import UniformTypeIdentifiers
import WebKit

extension Library {
    public struct PendingCover: Sendable {
        let id: Int64
        let kind: ItemKind
        let path: String
        let hash: String
    }

    public func pendingCovers() throws -> [PendingCover] {
        try db.query("SELECT id, kind, path, hash FROM items WHERE missing=0 AND hidden=0 AND cover='' AND cover_failed=0 ORDER BY date DESC") {
            PendingCover(id: $0.int64(0), kind: ItemKind(rawValue: $0.text(1)) ?? .page, path: $0.text(2), hash: $0.text(3))
        }
    }

    /// Draws the covers that are missing. Returns how many were made and which paths failed.
    @MainActor
    public func makeCovers(progress: @escaping @MainActor (Int, Int) -> Void = { _, _ in }) async throws -> (made: Int, failed: [String]) {
        let pending = try pendingCovers()
        guard !pending.isEmpty else { return (0, []) }
        let work = CoverWork(pending)
        let blocker = await PageRenderer.requestBlocker()
        async let a: Void = drain(work, blocker: blocker, progress: progress)
        async let b: Void = drain(work, blocker: blocker, progress: progress)
        async let c: Void = drain(work, blocker: blocker, progress: progress)
        _ = await (a, b, c)
        return (work.done - work.failed.count, work.failed)
    }

    @MainActor
    private func drain(_ work: CoverWork, blocker: WKContentRuleList?, progress: @MainActor (Int, Int) -> Void) async {
        let renderer = PageRenderer(blocker: blocker)
        defer { renderer.close() }
        while !Task.isCancelled, let next = work.queue.popFirst() {
            let image: CGImage? = switch next.kind {
            case .page: await renderer.render(URL(filePath: next.path))
            case .image, .gif: await Self.thumbnail(URL(filePath: next.path), maxPixels: 1000)
            case .video: await Self.poster(of: URL(filePath: next.path))
            case .set: await Self.collage(next.path)
            }
            if next.kind == .video {
                _ = try? db.run("UPDATE items SET duration=? WHERE id=?", [.real(await Self.duration(of: URL(filePath: next.path))), .int(next.id)])
            }
            if let image, let saved = await Self.save(image, in: folder.appending(path: "covers"), name: "\(next.id)-\(next.hash.suffix(8))") {
                _ = try? db.run(
                    "UPDATE items SET cover=?, cover_width=?, cover_height=? WHERE id=?",
                    [.text(saved), .int(image.width), .int(image.height), .int(next.id)])
            } else {
                _ = try? db.run("UPDATE items SET cover_failed=1 WHERE id=?", [.int(next.id)])
                work.failed.append(next.path)
            }
            work.done += 1
            progress(work.done, work.total)
        }
    }

    public func retryFailedCovers() throws { try db.run("UPDATE items SET cover_failed=0") }

    @concurrent
    public static func thumbnail(_ url: URL, maxPixels: Int) async -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ] as CFDictionary)
    }

    /// Four images spread across the folder, in a two by two grid.
    @concurrent
    static func collage(_ folder: String) async -> CGImage? {
        let files = images(in: folder)
        guard !files.isEmpty else { return nil }
        let side = 900.0, gap = 10.0, cell = (side - gap) / 2
        guard let context = CGContext(
            data: nil, width: Int(side), height: Int(side), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        for slot in 0..<4 {
            guard let image = await thumbnail(files[slot * files.count / 4], maxPixels: 700) else { continue }
            let frame = CGRect(x: Double(slot % 2) * (cell + gap), y: Double(1 - slot / 2) * (cell + gap), width: cell, height: cell)
            let scale = max(cell / Double(image.width), cell / Double(image.height))
            let size = CGSize(width: Double(image.width) * scale, height: Double(image.height) * scale)
            context.saveGState()
            context.clip(to: frame)
            context.setFillColor(gray: 0.5, alpha: 0.12)
            context.fill(frame)
            context.draw(image, in: CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height))
            context.restoreGState()
        }
        return context.makeImage()
    }

    @concurrent
    static func save(_ image: CGImage, in folder: URL, name: String) async -> String? {
        let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let file = name + (opaque ? ".jpg" : ".png")
        let type = opaque ? UTType.jpeg : .png
        guard let out = CGImageDestinationCreateWithURL(folder.appending(path: file) as CFURL, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.84] as CFDictionary)
        return CGImageDestinationFinalize(out) ? file : nil
    }
}

extension WKWebViewConfiguration {
    /// Reads pages that don't declare an encoding as UTF-8. Without this, WebKit follows the system language
    /// and garbles Chinese pages. There is no public setting for it, so check that it exists first.
    public func assumeUTF8() {
        if preferences.responds(to: NSSelectorFromString("_setDefaultTextEncodingName:")) {
            preferences.setValue("UTF-8", forKey: "defaultTextEncodingName")
        }
    }
}

/// Progress shared by the renderers that work through the queue side by side.
@MainActor
private final class CoverWork {
    var queue: ArraySlice<Library.PendingCover>
    let total: Int
    var done = 0
    var failed: [String] = []
    init(_ pending: [Library.PendingCover]) {
        queue = pending[...]
        total = pending.count
    }
}

/// Renders a local page off screen. Pages can load styles, fonts and images,
/// but can't send requests of their own while a cover is being made.
@MainActor
final class PageRenderer: NSObject, WKNavigationDelegate {
    private static let width = 1120.0
    private let web: WKWebView
    private let window: NSWindow
    private var finished: CheckedContinuation<Bool, Never>?

    static func requestBlocker() async -> WKContentRuleList? {
        let rules = """
            [{"trigger":{"url-filter":"^https?://","resource-type":["raw","fetch","websocket","ping","popup","media","other"]},"action":{"type":"block"}}]
            """
        return try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "paperwall-covers", encodedContentRuleList: rules)
    }

    init(blocker: WKContentRuleList?) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.assumeUTF8()
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        // Skip entrance animations so content is visible when the picture is taken.
        let still = """
            const s=document.createElement('style');
            s.textContent='*,*::before,*::after{animation-duration:.001s!important;animation-delay:0s!important;transition:none!important;scroll-behavior:auto!important}::-webkit-scrollbar{display:none}';
            document.documentElement.appendChild(s);
            """
        configuration.userContentController.addUserScript(WKUserScript(source: still, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        if let blocker { configuration.userContentController.add(blocker) }
        let frame = NSRect(x: 0, y: 0, width: Self.width, height: 1500)
        web = WKWebView(frame: frame, configuration: configuration)
        window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = web
        web.navigationDelegate = self
    }

    func close() {
        web.stopLoading()
        window.close()
    }

    private func load(_ url: URL) async -> Bool {
        web.setFrameSize(NSSize(width: Self.width, height: 1500))
        let loaded = await withCheckedContinuation { continuation in
            finished = continuation
            web.loadFileURL(url, allowingReadAccessTo: Library.readableFolder(for: url))
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(25))
                guard self?.web.url == url else { return }
                self?.finish(true)
            }
        }
        guard loaded else { return false }
        try? await Task.sleep(for: .milliseconds(900))
        return true
    }

    /// The whole page as a PDF, with backgrounds and selectable text.
    func pdf(_ url: URL) async -> Data? {
        guard await load(url) else { return nil }
        _ = try? await web.evaluateJavaScript("document.querySelectorAll('img[loading=lazy]').forEach(i => i.loading = 'eager'); true")
        try? await Task.sleep(for: .milliseconds(500))
        return try? await web.pdf(configuration: WKPDFConfiguration())
    }

    func render(_ url: URL) async -> CGImage? {
        guard await load(url) else { return nil }
        // Crop just above a heading so covers end at a natural break, not mid-paragraph.
        let measured = try? await web.evaluateJavaScript("""
            (() => {
              const full = Math.max(document.body?.scrollHeight ?? 0, document.body?.getBoundingClientRect().height ?? 0);
              if (full < 1500) return Math.max(full, 640);
              const tops = [...document.querySelectorAll('h2,h3,section,article')]
                .map(e => e.getBoundingClientRect().top - 28).filter(t => t > 800 && t < 1500).sort((a, b) => a - b);
              return tops[0] ?? 1300;
            })()
            """) as? Double
        let height = min(max(measured ?? 1100, 640), 1500).rounded()
        let configuration = WKSnapshotConfiguration()
        configuration.rect = CGRect(x: 0, y: 0, width: Self.width, height: height)
        configuration.snapshotWidth = 480
        guard let picture = try? await web.takeSnapshot(configuration: configuration) else { return nil }
        return picture.cgImage(forProposedRect: nil, context: nil, hints: nil).flatMap(Self.flatten)
    }

    /// Transparent pages get a white backing, like in a browser.
    private static func flatten(_ image: CGImage) -> CGImage? {
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        let frame = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(frame)
        context.draw(image, in: frame)
        return context.makeImage()
    }

    private func finish(_ ok: Bool) {
        finished?.resume(returning: ok)
        finished = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finish(true) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(false) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { finish(false) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { finish(false) }
}
