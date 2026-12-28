import AppKit
import AVFoundation
import Foundation
import Network
import Testing
@testable import PaperwallCore

/// Two libraries on this Mac, connected over the loopback address.
@MainActor @Suite(.serialized) struct ShareTests {
    struct Side {
        let library: Library, identity: ShareIdentity, docs: URL, inbox: URL
    }
    actor Log {
        var codes: [String] = [], items: [ReceivedItem] = [], outcome: Result<ShareResult, Error>?, requests = 0
        func code(_ code: String) { codes.append(code) }
        func add(_ item: ReceivedItem) { items.append(item) }
        func asked() { requests += 1 }
        func finish(_ result: Result<ShareResult, Error>) { outcome = result }
    }

    let root = FileManager.default.temporaryDirectory.appending(path: "paperwall-share-\(UUID().uuidString)")

    func side(_ name: String) throws -> Side {
        let home = root.appending(path: name), docs = home.appending(path: "docs")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        let library = try Library(folder: home.appending(path: "library"))
        try library.setSource(docs.path(percentEncoded: false), includeImages: true)
        return Side(library: library, identity: try ShareIdentity(name: name, library: library), docs: docs, inbox: home.appending(path: "inbox"))
    }

    func png(_ shade: Double, at url: URL) throws {
        let image = NSImage(size: NSSize(width: 200, height: 200), flipped: false) { NSColor(white: shade, alpha: 1).setFill(); $0.fill(); return true }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #require(image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }).write(to: url)
    }

    /// Sends everything from `a` to `b` and waits for both sides to finish.
    func transfer(_ a: Side, _ b: Side, answer: ShareAnswer = .accepted, confirm: Bool = true) async throws -> (sent: Result<ShareResult, Error>, log: Log) {
        let log = Log()
        let listener = try ShareListener(as: b.identity, advertised: false) { connection in
            Task {
                do {
                    let result = try await b.library.receive(connection, as: b.identity, into: b.inbox, decide: { request in
                        await log.asked(); await log.code(request.session.code)
                        if !confirm { try? await Task.sleep(for: .seconds(20)) }
                        return answer
                    }, progress: { _, _ in }, arrived: { await log.add($0) })
                    await log.finish(.success(result))
                } catch { await log.finish(.failure(error)) }
            }
        }
        defer { listener.stop() }
        while (listener.port ?? 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        let connection = NWConnection(host: "127.0.0.1", port: .init(rawValue: listener.port!)!, using: Wire.parameters)
        let ids = try a.library.items().map(\.id)
        let sent: Result<ShareResult, Error>
        do {
            sent = .success(try await a.library.send(ids, over: connection, as: a.identity, confirm: { session in
                await log.code(session.code); return confirm
            }, progress: { _, _ in }))
        } catch { sent = .failure(error) }
        let deadline = Date().addingTimeInterval(8)
        while await log.outcome == nil, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        return (sent, log)
    }

    @Test func cardsArriveWithPicturesTitlesAndTagsAndOnlyOnce() async throws {
        let a = try side("Studio"), b = try side("Laptop")
        try png(0.2, at: a.docs.appending(path: "trip/media/pic.png"))
        try Data("<title>Library</title><img src='media/pic.png'>hello".utf8).write(to: a.docs.appending(path: "trip/index.html"))
        try png(0.4, at: a.docs.appending(path: "shot.png"))
        for i in 0..<9 { try png(0.5 + Double(i) / 20, at: a.docs.appending(path: "pack/\(i).png")) }
        let big = Data((0..<3_300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try big.write(to: a.docs.appending(path: "clip.mp4"))
        _ = try a.library.scan()
        let page = try #require(try a.library.items().first { $0.kind == .page })
        try a.library.tag(named: "Client", color: .purple)
        try a.library.update(page.id, .init(title: "Trip plan", summary: "For May", category: "Travel", addTags: ["Client"]), by: .user)

        let first = try await transfer(a, b)
        #expect(try first.sent.get() == ShareResult(sent: 4, skipped: 0))
        let codes = await first.log.codes
        #expect(codes.count == 2 && codes[0] == codes[1] && codes[0].count == 6)
        _ = try b.library.scan()
        try b.library.adopt(await first.log.items)
        let items = try b.library.items()
        #expect(Set(items.map(\.kind)) == [.page, .image, .set, .video])
        let arrived = try #require(items.first { $0.kind == .page })
        #expect(arrived.title == "Trip plan" && arrived.summary == "For May" && arrived.category == "Travel" && arrived.tags == ["Client"])
        #expect(try b.library.tags().first?.color == .purple)
        #expect(FileManager.default.fileExists(atPath: arrived.url.deletingLastPathComponent().appending(path: "media/pic.png").path(percentEncoded: false)))
        #expect(items.first { $0.kind == .set }?.count == 9)
        #expect(try Data(contentsOf: #require(items.first { $0.kind == .video }).url) == big)
        #expect(Library.sender(of: arrived.path) == "Studio")
        // A page someone sent reads its own folder and nothing above it.
        #expect(Library.readableFolder(for: arrived.url).path() == arrived.url.deletingLastPathComponent().path())
        #expect(Library.readableFolder(for: page.url).path() == page.url.deletingLastPathComponent().deletingLastPathComponent().path())
        #expect(try FileManager.default.contentsOfDirectory(atPath: b.library.folder.appending(path: "incoming").path(percentEncoded: false)).isEmpty)

        try png(0.95, at: a.docs.appending(path: "new.png"))
        _ = try a.library.scan()
        #expect(try await transfer(a, b).sent.get() == ShareResult(sent: 1, skipped: 4))
    }

    @Test func nothingIsWrittenWithoutApproval() async throws {
        let a = try side("A"), b = try side("B")
        try png(0.3, at: a.docs.appending(path: "x.png"))
        _ = try a.library.scan()
        let declined = try await transfer(a, b, answer: .declined)
        #expect(throws: ShareError.declined) { try declined.sent.get() }
        #expect(!FileManager.default.fileExists(atPath: b.inbox.path(percentEncoded: false)))

        // The sender sees a different code and backs out: the question on the other Mac goes away by itself.
        let backedOut = try await transfer(a, b, confirm: false)
        #expect(throws: CancellationError.self) { try backedOut.sent.get() }
        let outcome = try #require(await backedOut.log.outcome)
        #expect(throws: ShareError.disconnected) { try outcome.get() }
        #expect(!FileManager.default.fileExists(atPath: b.inbox.path(percentEncoded: false)))
    }

    @Test func unsafeNamesAreRefused() {
        for path in [["..", "x.png"], [".zshrc"], ["a/../../x.png"], ["x.command"], ["Tool.app", "run.sh"], ["x"], [], ["a", ".hidden", "x.png"], ["x:y.png"], ["", "x.png"], ["x\u{0}.png"]] {
            #expect(!Library.isSafe(path), "\(path)")
        }
        #expect(Library.isSafe(["media", "图 1.png"]))
        func entry(_ kind: ItemKind, _ files: [[String]]) -> ShareEntry {
            ShareEntry(kind: kind, title: "", summary: "", category: "", tags: [], date: .now, fingerprint: "", files: files.map { .init(path: $0, size: 1) })
        }
        #expect(!Library.isSafe(entry(.page, [["a.js"]])))
        #expect(!Library.isSafe(entry(.image, [["a.png"], ["b.png"]])))
        #expect(!Library.isSafe(entry(.set, [["a.png"], ["A.png"]])))
        #expect(Library.isSafe(entry(.page, [["p.html"], ["a.js"]])))
        #expect(Library.plainText("a\n\u{202E}b\u{7}  c", limit: 4) == "a b ")
        #expect(Library.folderName("Library") == "Library page")
    }

    @Test func identityIsKeptPrivatelyAndStaysTheSame() throws {
        let a = try side("A")
        #expect(try ShareIdentity(name: "New name", library: a.library).id == a.identity.id)
        let mode = try FileManager.default.attributesOfItem(atPath: a.library.folder.appending(path: "device-key").path(percentEncoded: false))[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    @Test func gifsAndVideosGetTheirOwnCards() async throws {
        let a = try side("A")
        for i in 0..<9 { try png(Double(i) / 10, at: a.docs.appending(path: "pack/\(i).png")) }
        let frames = try #require(CGImageDestinationCreateWithURL(a.docs.appending(path: "pack/move.gif") as CFURL, "com.compuserve.gif" as CFString, 2, nil))
        for i in 0..<2 {
            let source = try #require(CGImageSourceCreateWithURL(a.docs.appending(path: "pack/\(i * 5).png") as CFURL, nil))
            CGImageDestinationAddImageFromSource(frames, source, 0, nil)
        }
        #expect(CGImageDestinationFinalize(frames))
        try await film(a.docs.appending(path: "clip.mov"), seconds: 3)
        _ = try a.library.scan()
        _ = try await a.library.makeCovers()
        let items = try a.library.items()
        #expect(items.first { $0.kind == .set }?.count == 9)
        #expect(items.count { $0.kind == .gif } == 1)
        let clip = try #require(items.first { $0.kind == .video })
        #expect(abs(clip.duration - 3) < 0.2 && !clip.cover.isEmpty && clip.coverWidth == 320)
    }

    /// A short clip that starts black and then turns half white.
    func film(_ url: URL, seconds: Int) async throws {
        let writer = try AVAssetWriter(url: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 320, AVVideoHeightKey: 240])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 240])
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        for frame in 0..<(seconds * 10) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, try #require(adaptor.pixelBufferPool), &buffer)
            let pixels = try #require(buffer)
            CVPixelBufferLockBaseAddress(pixels, [])
            let size = CVPixelBufferGetBytesPerRow(pixels) * 240
            memset(CVPixelBufferGetBaseAddress(pixels), 0, size)
            if frame > 4 { memset(CVPixelBufferGetBaseAddress(pixels), 255, size / 2) }
            CVPixelBufferUnlockBaseAddress(pixels, [])
            adaptor.append(pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(seconds * 10), timescale: 10))
        await writer.finishWriting()
    }

    @Test func addressesReadTheWayPeopleTypeThem() throws {
        func parts(_ text: String) -> String? { ShareDevice(address: text).map { "\($0.endpoint)" } }
        #expect(parts(" 100.64.1.2 ") == "100.64.1.2:8378")
        #expect(parts("100.64.1.2:9000") == "100.64.1.2:9000")
        #expect(parts("studio.tail1234.ts.net") == "studio.tail1234.ts.net:8378")
        #expect(parts("fd7a:115c::1") == parts("[fd7a:115c::1]:8378"))
        for bad in ["", "  ", "100.64.1.2:", "100.64.1.2:0", "a:99999", "http://x", "two words", "[::1]9"] { #expect(parts(bad) == nil, "\(bad)") }
        #expect(ShareAddress("100.101.102.103", on: "utun4")?.kind == .tailscale)
        #expect(ShareAddress("10.8.0.2", on: "utun5")?.kind == .vpn)
        #expect(ShareAddress("192.168.1.4", on: "en0")?.kind == .local)
        for (address, interface) in [("127.0.0.1", "lo0"), ("169.254.3.4", "en0"), ("198.18.0.1", "utun3"), ("192.168.64.1", "bridge100")] {
            #expect(ShareAddress(address, on: interface) == nil)
        }
    }

    @Test func cardsArriveByAddress() async throws {
        let a = try side("Home"), b = try side("Office")
        try png(0.3, at: a.docs.appending(path: "x.png"))
        _ = try a.library.scan()
        let log = Log()
        let port = UInt16.random(in: 50000...60000)
        let listener = try ShareListener(as: b.identity, port: port) { connection in
            Task {
                do {
                    await log.finish(.success(try await b.library.receive(
                        connection, as: b.identity, into: b.inbox, decide: { _ in .accepted }, progress: { _, _ in }, arrived: { await log.add($0) })))
                } catch { await log.finish(.failure(error)) }
            }
        }
        defer { listener.stop() }
        while (listener.port ?? 0) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(listener.port == port)
        let device = try #require(ShareDevice(address: "127.0.0.1:\(port)"))
        let result = try await a.library.send(try a.library.items().map(\.id), to: device, as: a.identity, confirm: { _ in true }, progress: { _, _ in })
        #expect(result == ShareResult(sent: 1, skipped: 0))
    }
}
