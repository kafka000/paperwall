import AppKit
import Foundation
import Testing
@testable import PaperwallCore

@Suite struct LibraryTests {
    let root: URL
    let docs: URL
    let library: Library

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "paperwall-\(UUID().uuidString)")
        docs = root.appending(path: "docs")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        library = try Library(folder: root.appending(path: "library"))
        try library.setSource(docs.path(percentEncoded: false), includeImages: true)
    }

    func write(_ path: String, title: String, text: String = "body") throws {
        let url = docs.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("<html><head><title>\(title)</title><script>var hidden='<b>secret'</script></head><body><p>\(text)</p></body></html>".utf8).write(to: url)
    }

    @Test func readsTitleAndTextButNotScripts() {
        let html = HTMLText(Data("<title>A &amp; B</title><style>x{}</style><p>春天 <b>花园</b></p><script>nope</script><p>end</p>".utf8))
        #expect(html.title == "A & B")
        #expect(html.body == "春天 花园 end")
    }

    @Test func identicalFilesShareOneCard() throws {
        try write("a/index.html", title: "旅行计划")
        try write("b/index.html", title: "旅行计划")
        _ = try library.scan()
        let items = try library.items()
        #expect(items.count == 1)
        #expect(try library.copies(of: items[0].id).count == 2)
    }

    @Test func sameTitleBecomesVersionsAndFinishedFileLeads() throws {
        try write("x/template.html", title: "读书笔记", text: "draft")
        try write("x/index.html", title: "读书笔记", text: "final")
        _ = try library.scan()
        let items = try library.items()
        #expect(items.count == 1)
        #expect(items[0].path.hasSuffix("index.html"))
        #expect(items[0].versions.count == 1)
    }

    @Test func personalChoiceSurvivesAgentsMovesAndEdits() throws {
        try write("one.html", title: "花园平面图")
        _ = try library.scan()
        let id = try library.items()[0].id
        try library.update(id, .init(category: "Mine"), by: .user)
        #expect(try library.update(id, .init(category: "Theirs"), by: .agent) == ["category"])

        try FileManager.default.createDirectory(at: docs.appending(path: "moved"), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: docs.appending(path: "one.html"), to: docs.appending(path: "moved/two.html"))
        _ = try library.scan()
        try write("moved/two.html", title: "花园平面图", text: "a longer edited body")
        let report = try library.scan()
        let items = try library.items()
        #expect(report.updated == 1)
        #expect(items.map(\.category) == ["Mine"])
        #expect(items[0].path.hasSuffix("moved/two.html"))
    }

    @Test func removedFilesLeaveTheWallButUnreachableFoldersDoNot() throws {
        try write("one.html", title: "One page")
        try write("two.html", title: "Two page")
        _ = try library.scan()
        try FileManager.default.removeItem(at: docs.appending(path: "one.html"))
        #expect(try library.scan().removed == 1)
        try FileManager.default.moveItem(at: docs, to: root.appending(path: "unplugged"))
        #expect(try library.scan().unreadable.count == 1)
        #expect(try library.items().count == 1)
    }

    @Test func rulesAndSearch() throws {
        try Data(#"[{"category":"旅行","keywords":["travel","机票"]}]"#.utf8).write(to: library.rulesURL)
        try write("p.html", title: "Travel Plan", text: "海边 100% 晴天")
        try write("q.html", title: "Something else")
        _ = try library.scan()
        #expect(try library.categories().map(\.name) == ["旅行"])
        #expect(try library.search("海边 travel").count == 1)
        #expect(try library.search("100%").count == 1)
        #expect(try library.search("50%").isEmpty)
        #expect(try library.search("晴天").values.first?.contains("海边 100% 晴天") == true)
        #expect(try library.search("晴天 nowhere").isEmpty)
        #expect(try library.search("晴天 nowhere", matchingAny: true).count == 1)
        try write("r.html", title: "Weekly notes", text: "mentions the paywall once")
        _ = try library.scan()
        #expect(Library.ranked(try library.items(), for: "travel").first?.title == "Travel Plan")
    }

    @Test func tagsFollowVersionsRenamesAndMerges() throws {
        try write("a.html", title: "Plan A", text: "one")
        try write("b.html", title: "Plan B", text: "two")
        _ = try library.scan()
        let ids = Dictionary(uniqueKeysWithValues: try library.items().map { ($0.title, $0.id) })
        let (a, b) = (try #require(ids["Plan A"]), try #require(ids["Plan B"]))
        func tags(_ title: String) throws -> [String]? { try library.items().first { $0.title == title }?.tags }

        try library.update(a, .init(addTags: ["To Do", " to  do ", "", "Good"]), by: .user)
        try library.update(b, .init(addTags: ["good"]), by: .agent)
        #expect(try library.tags().map(\.name) == ["To Do", "Good"])
        #expect(Set(try library.tags().map(\.color)).count == 2)
        #expect(try tags("Plan A") == ["To Do", "Good"])
        #expect(try tags("Plan B") == ["Good"])
        #expect(try library.search("to do").count == 1)

        // Edits and newer versions keep their tags.
        try write("a.html", title: "Plan A", text: "one, edited at length")
        try write("later/a.html", title: "Plan A", text: "one, second version")
        _ = try library.scan()
        #expect(try tags("Plan A") == ["To Do", "Good"])

        try library.editTag("Good", name: "good", color: .blue)
        #expect(try tags("Plan B") == ["good"])
        try library.editTag("To Do", name: "Good", color: .green)
        #expect(try library.tags() == [Tag(name: "Good", color: .green)])
        #expect(try tags("Plan A") == ["Good"])
        #expect(try tags("Plan B") == ["Good"])

        try library.update(b, .init(removeTags: ["GOOD"]), by: .user)
        #expect(try tags("Plan B") == [])
        try library.deleteTag("Good")
        #expect(try library.tags().isEmpty)
        #expect(try tags("Plan A") == [])
        #expect(try library.items().count == 2)
    }

    @Test func monthsComeFromNamesAndMissingDatesHaveNone() throws {
        try write("2026-03-31 report.html", title: "March")
        _ = try library.scan()
        #expect(try library.items().first?.month == Month(year: 2026, number: 3))
        #expect(Month(Date(timeIntervalSince1970: 315_460_800)) == nil)
        #expect(Month(year: 2025, number: 12) < Month(year: 2026, number: 1))
        #expect(Month(Month(year: 2026, number: 12).start) == Month(year: 2026, number: 12))
    }

    @Test func importsCopyPagesWithPicturesAndAddFoldersInPlace() throws {
        let outside = root.appending(path: "outside"), inbox = root.appending(path: "Paperwall")
        try FileManager.default.createDirectory(at: outside.appending(path: "media"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside.appending(path: "folder"), withIntermediateDirectories: true)
        let page = outside.appending(path: "trip.html"), picture = outside.appending(path: "media/a.png")
        try Data("<title>Trip</title><p>hello</p><img src=\"media/a.png\">".utf8).write(to: page)
        try picturePNG(400).write(to: picture)
        try Data("x".utf8).write(to: outside.appending(path: "notes.docx"))

        let report = try library.importFiles(
            [page, picture, outside.appending(path: "notes.docx"), outside.appending(path: "folder", directoryHint: .isDirectory)], into: inbox)
        #expect(report.skipped == ["notes.docx"])
        #expect(report.folders.count == 1)
        #expect(FileManager.default.fileExists(atPath: inbox.appending(path: "trip/media/a.png").path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: page.path(percentEncoded: false)))
        _ = try library.scan()
        #expect(try Set(library.ids(at: report.paths)).count == 2)
        #expect(Set(try library.items().map(\.kind)) == [.page, .image])

        // Dropping something that is already on the wall finds it instead of copying it.
        let again = try library.importFiles([URL(filePath: report.paths[0])], into: inbox)
        #expect(again.paths == [report.paths[0]])
    }

    @Test func importsWorkThroughAliasedPaths() throws {
        // /private/tmp is another name for /tmp.
        let base = URL(filePath: "/private/tmp/paperwall-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base.appending(path: "in/media"), withIntermediateDirectories: true)
        try Data("<title>Aliased</title><img src='media/a.png'>".utf8).write(to: base.appending(path: "in/p.html"))
        try picturePNG(300).write(to: base.appending(path: "in/media/a.png"))
        let report = try library.importFiles([base.appending(path: "in/p.html")], into: base.appending(path: "inbox"))
        #expect(FileManager.default.fileExists(atPath: base.appending(path: "inbox/p/media/a.png").path(percentEncoded: false)))
        _ = try library.scan()
        #expect(try library.ids(at: report.paths).count == 1)
    }

    func picturePNG(_ side: Int) throws -> Data {
        let image = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try #require(image.representation(using: .png, properties: [:]))
    }

    @Test func aiSettingsKeepEverythingElse() throws {
        let home = root.appending(path: "home")
        let connector = AIConnector(home: home, server: "/Apps/Paper \"wall\"/mcp")
        for app in AIApp.allCases {
            let file = app.settings(in: home)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let before = app == .codex
                ? "model = \"x\"\n\n[mcp_servers.other]\ncommand = \"o\"\n\n[tools]\nweb = true\n"
                : #"{"theme":"dark","n":1.5,"mcpServers":{"other":{"command":"o"}}}"#
            try Data(before.utf8).write(to: file)
            #expect(connector.permission(app) == .off)
            for permission in [AIPermission.read, .full, .read] {
                try connector.set(permission, for: app)
                #expect(connector.permission(app) == permission)
            }
            try connector.set(.off, for: app)
            #expect(connector.permission(app) == .off)
            let after = try String(contentsOf: file, encoding: .utf8)
            if app == .codex {
                #expect(after.trimmingCharacters(in: .newlines) == before.trimmingCharacters(in: .newlines))
            } else {
                let (a, b) = (try JSONSerialization.jsonObject(with: Data(after.utf8)), try JSONSerialization.jsonObject(with: Data(before.utf8)))
                #expect((a as? NSDictionary) == (b as? NSDictionary))
            }
        }
        // A file that can't be read is left exactly as it was.
        let file = AIApp.cursor.settings(in: home)
        try Data("{ // my notes\n}".utf8).write(to: file)
        #expect(throws: (any Error).self) { try connector.set(.read, for: .cursor) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "{ // my notes\n}")
    }

    @Test func imagesGroupIntoSetsAndPageAssetsStayOut() throws {
        func image(_ path: String) throws {
            let url = docs.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(path.utf8).write(to: url)
        }
        for i in 0..<9 { try image("shots/\(i).png") }
        for i in 0..<12 { try image("textures/pack\(i / 3)/\(i).png") }
        try image("single/logo.png")
        try write("report/index.html", title: "Report page")
        try image("report/media/chart.png")
        _ = try library.scan()
        let items = try library.items()
        #expect(items.filter { $0.kind == .set }.map(\.count).sorted() == [9, 12])
        #expect(items.filter { $0.kind == .image }.map(\.title) == ["logo"])
        #expect(Library.images(in: docs.appending(path: "textures").path(percentEncoded: false)).count == 12)
    }

    @Test func exportBringsAssetsAndNeverOverwrites() async throws {
        let page = docs.appending(path: "report/page/index.html")
        for folder in ["report/page", "report/media"] {
            try FileManager.default.createDirectory(at: docs.appending(path: folder), withIntermediateDirectories: true)
        }
        try Data(#"<title>A/B: report</title><link href="style.css?v=2"><img src="../media/one%20two.png"><img src="https://x.test/no.png"><script>const list=["../media/three.png"]</script>"#.utf8).write(to: page)
        try Data("body{background:url(../media/bg.png)}".utf8).write(to: docs.appending(path: "report/page/style.css"))
        for name in ["one two", "three", "bg", "unused"] { try Data(name.utf8).write(to: docs.appending(path: "report/media/\(name).png")) }
        try write("plain.html", title: "Plain")
        _ = try library.scan()
        let ids = try library.items().filter { $0.kind == .page }.map(\.id)
        let out = root.appending(path: "out")
        let first = try await library.export(ids, as: .files, to: out)
        let second = try await library.export(ids, as: .files, to: out)
        #expect(first.exported == 2 && first.failed.isEmpty && first.folder != second.folder)
        let made = try FileManager.default.subpathsOfDirectory(atPath: first.folder.path(percentEncoded: false)).filter { $0.contains(".") }.sorted()
        #expect(made == ["A-B- report/media/bg.png", "A-B- report/media/one two.png", "A-B- report/media/three.png", "A-B- report/page/index.html", "A-B- report/page/style.css", "Plain.html"])
    }

    @Test func exportsAreNotScanned() async throws {
        try write("one.html", title: "One page")
        _ = try library.scan()
        _ = try await library.export(try library.items().map(\.id), as: .files, to: docs)
        #expect(try library.scan().duplicates == 0)
    }

    @Test func readsWordsInsideImages() async throws {
        let context = CGContext(data: nil, width: 900, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 900, height: 300))
        let text = NSAttributedString(string: "周末花园 Lavender", attributes: [.font: NSFont.systemFont(ofSize: 72), .foregroundColor: NSColor.black])
        context.textPosition = CGPoint(x: 60, y: 120)
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
        _ = await Library.save(context.makeImage()!, in: docs, name: "shot")
        _ = try library.scan()
        try await library.readImageText()
        #expect(try library.search("花园 lavender").count == 1)
        #expect(try library.pendingText().isEmpty)
    }

    @Test func tagsSitInsideOtherTags() throws {
        try write("a.html", title: "A"); try write("b.html", title: "B")
        _ = try library.scan()
        let items = try library.items()
        let (a, b) = (try #require(items.first { $0.title == "A" }), try #require(items.first { $0.title == "B" }))
        try library.tag(named: "Clients", color: .purple)
        // The tags above are found or made, and lend their color.
        try library.update(a.id, .init(addTags: [" clients / Acme /  2026 "]), by: .user)
        #expect(try library.tags().map(\.name) == ["Clients", "Clients/Acme", "Clients/Acme/2026"])
        #expect(try library.tags().allSatisfy { $0.color == .purple })
        try library.update(b.id, .init(addTags: ["Clients/Beta"]), by: .user)
        let tree = TagNode.tree(try library.tags())
        #expect(tree.count == 1 && tree[0].children.map(\.tag.leaf) == ["Acme", "Beta"])
        #expect(Tag.lineage(of: "a/b/c") == ["a/b/c", "a/b", "a"])
        #expect(Tag.contains("Clients", "Clients/Beta") && !Tag.contains("Client", "Clients/Beta"))

        // Renaming or moving takes everything inside along.
        try library.editTag("Clients/Acme", name: "Archive/Acme Inc", color: .gray)
        #expect(Set(try library.tags().map(\.name)) == ["Clients", "Clients/Beta", "Archive", "Archive/Acme Inc", "Archive/Acme Inc/2026"])
        #expect(try library.items().first { $0.title == "A" }?.tags == ["Archive/Acme Inc/2026"])
        #expect(throws: (any Error).self) { try library.editTag("Archive", name: "archive/Acme Inc/x", color: .gray) }

        // Merging keeps one of each.
        try library.update(b.id, .init(addTags: ["Archive/Beta"]), by: .user)
        try library.editTag("Clients", name: "archive", color: .red)
        #expect(Set(try library.tags().map(\.name)) == ["archive", "archive/Beta", "archive/Acme Inc", "archive/Acme Inc/2026"])
        #expect(try library.items().first { $0.title == "B" }?.tags == ["archive/Beta"])
        try library.deleteTag("archive/Acme Inc")
        #expect(Set(try library.tags().map(\.name)) == ["archive", "archive/Beta"])
        #expect(try library.items().first { $0.title == "A" }?.tags == [])
    }
}
