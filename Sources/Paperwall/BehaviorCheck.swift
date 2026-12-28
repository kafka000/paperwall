#if DEBUG
import AppKit
import PaperwallCore

/// Walks through tabs, favorites and nested tags the way a person would. Run with PAPERWALL_STAGE=behave on a copy of a library.
@MainActor
enum BehaviorCheck {
    private static var failures = 0

    static func run(_ model: WallModel) async {
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 500 }), let content = window.contentView, let menu = NSApp.mainMenu else { return }
        // Menus only follow the app while it's in front.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .milliseconds(500))
        func pause(_ ms: Int = 350) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func key(_ characters: String, _ flags: NSEvent.ModifierFlags, _ code: UInt16 = 0) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                             characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        }
        func shortcut(_ characters: String, _ flags: NSEvent.ModifierFlags, _ code: UInt16 = 0) async -> Bool {
            NSApp.postEvent(key(characters, flags, code), atStart: false)
            await pause()
            return true
        }
        let ids = model.visible.map(\.id)
        print("window", window.identifier?.rawValue ?? "none", "key", NSApp.keyWindow === window)

        // Favorites
        model.select(ids[0]); await pause()
        let used = await shortcut("d", .command)
        check("⌘D favorites the picked card", used && model.item(ids[0])?.favorite == true, model.problem ?? "")
        check("Favorites counts it", model.counts[.favorites] == 1)
        _ = await shortcut("d", .command)
        check("⌘D again takes it off", model.item(ids[0])?.favorite == false)

        // Tabs
        for id in ids.prefix(10) { model.open(id); await pause(120) }
        check("Ten tabs open", model.tabs == Array(ids.prefix(10)) && model.current == ids[9])
        check("Eight stay loaded", model.awake.count == 8, "\(model.awake.count)")
        model.open(ids[4])
        check("Opening a card again goes to its tab", model.tabs.count == 10 && model.current == ids[4])
        _ = await shortcut("\t", .control, 48)
        check("⌃Tab goes to the next tab", model.current == ids[5])
        _ = await shortcut("\u{19}", [.control, .shift], 48)
        check("⌃⇧Tab goes back", model.current == ids[4])
        _ = await shortcut("1", .command)
        check("⌘1 shows the wall", model.current == nil && model.tabs.count == 10)
        _ = await shortcut("3", .command)
        check("⌘3 shows the second tab", model.current == ids[1])
        _ = await shortcut("w", .command)
        check("⌘W closes the tab", !model.tabs.contains(ids[1]) && window.isVisible && model.current == ids[2], "\(model.tabs.count)")
        _ = await shortcut("t", [.command, .shift])
        check("⇧⌘T reopens it", model.tabs.contains(ids[1]) && model.current == ids[1])
        window.sendEvent(key("\u{1B}", [], 53)); await pause()
        check("Escape goes back to the wall and keeps the tabs", model.current == nil && model.tabs.count == 10)
        model.open(ids[2])
        model.show(.all)
        check("The sidebar goes back to the wall", model.current == nil)
        model.closeTabs(except: ids[3])
        check("Close other tabs", model.tabs == [ids[3]] && model.current == ids[3])
        model.closeTabs()
        check("Close all tabs", model.tabs.isEmpty && model.current == nil)

        // Nested tags
        for (parent, name) in [(String?.none, "Clients"), ("Clients", "Acme"), ("Clients/Acme", "2026"), (nil, "Ideas/Later")] {
            model.draftTag(inside: parent)
            model.tagDraft?.name = name
            model.save(model.tagDraft!)
            model.tagDraft = nil
        }
        check("Tags sit inside tags", model.tags.map(\.name) == ["Clients", "Clients/Acme", "Clients/Acme/2026", "Ideas", "Ideas/Later"], "\(model.tags.map(\.name))")
        model.setTag("Clients/Acme/2026", true, on: Array(ids[0..<2]))
        model.setTag("Clients/Acme", true, on: Array(ids[1..<4]))
        check("A tag counts what's inside, once", model.counts[.tag("Clients")] == 4 && model.counts[.tag("Clients/Acme")] == 4 && model.counts[.tag("Clients/Acme/2026")] == 2)
        model.show(.tag("Clients")); await pause()
        check("A tag shows what's inside", Set(model.visible.map(\.id)) == Set(ids[0..<4]))
        model.show(.all); await pause(600)

        // Dropping a card on a sidebar row
        func drop(_ item: Item, onRowTitled title: String) async -> Bool {
            guard let outline = views(in: content).compactMap({ $0 as? NSOutlineView }).first else { print("  no sidebar"); return false }
            for row in 0..<outline.numberOfRows {
                guard let view = outline.rowView(atRow: row, makeIfNecessary: false), texts(in: view).contains(title) else { continue }
                let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
                let board = NSPasteboard(name: .init("paperwall-check-\(row)"))
                board.clearContents()
                board.writeObjects([item.url as NSURL])
                let info = FakeDrag(window, board, point)
                for place in views(in: view).reversed() + [outline] where !place.registeredDraggedTypes.isEmpty && place.convert(place.bounds, to: nil).contains(point) {
                    guard place.draggingEntered(info) != [] else { print("  ", type(of: place), "says no"); continue }
                    _ = place.draggingUpdated(info)
                    guard place.prepareForDragOperation(info), place.performDragOperation(info) else { print("  refused by", type(of: place)); return false }
                    place.concludeDragOperation(info)
                    await pause(800)
                    return true
                }
                print("  nothing takes a drop at", title)
                return false
            }
            print("  no row", title, (0..<outline.numberOfRows).compactMap { outline.rowView(atRow: $0, makeIfNecessary: false).map(texts) })
            return false
        }
        if let item = model.item(ids[8]) {
            var dropped = await drop(item, onRowTitled: "Acme")
            check("Dropping a card on a tag adds it", dropped && model.item(ids[8])?.tags == ["Clients/Acme"], "\(model.item(ids[8])?.tags ?? [])")
            dropped = await drop(item, onRowTitled: "Favorites")
            check("Dropping a card on Favorites adds it", dropped && model.item(ids[8])?.favorite == true)
        }

        // Moving and deleting
        model.editTag(model.tags.first { $0.name == "Clients/Acme" }!)
        model.tagDraft?.parent = "Ideas"
        model.save(model.tagDraft!); model.tagDraft = nil
        check("Moving a tag brings the ones inside", model.item(ids[0])?.tags == ["Ideas/Acme/2026"], "\(model.item(ids[0])?.tags ?? [])")
        model.show(.tag("Ideas/Acme/2026"))
        model.deleteTag("Ideas/Acme")
        check("Deleting a tag deletes the ones inside, and the wall steps out", model.tags.map(\.name) == ["Clients", "Ideas", "Ideas/Later"] && model.filter == .tag("Ideas") && model.item(ids[0])?.tags == [], "\(model.tags.map(\.name)) \(String(describing: model.filter))")
        print(failures == 0 ? "all passed" : "\(failures) failed", model.problem ?? "")
        fflush(nil)
        exit(0)
    }

    private static func check(_ name: String, _ passed: Bool, _ detail: String = "") {
        if !passed { failures += 1 }
        print(passed ? "ok  " : "FAIL", name, passed ? "" : detail)
        fflush(nil)
    }

    private static func views(in view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
    /// The words a row shows, as VoiceOver would read them.
    private static func texts(in view: NSView) -> [String] {
        func words(_ element: Any, _ depth: Int) -> [String] {
            guard depth < 8, let node = element as? NSObject else { return [] }
            let own = ["accessibilityLabel", "accessibilityValue", "accessibilityTitle"].compactMap { node.responds(to: Selector($0)) ? node.value(forKey: $0) as? String : nil }
            let children = node.responds(to: Selector(("accessibilityChildren"))) ? node.value(forKey: "accessibilityChildren") as? [Any] ?? [] : []
            return own + children.flatMap { words($0, depth + 1) }
        }
        return words(view, 0)
    }

    @MainActor private final class FakeDrag: NSObject, @MainActor NSDraggingInfo {
        let draggingDestinationWindow: NSWindow?
        let draggingPasteboard: NSPasteboard
        let draggingLocation: NSPoint
        @MainActor init(_ window: NSWindow, _ board: NSPasteboard, _ point: NSPoint) { draggingDestinationWindow = window; draggingPasteboard = board; draggingLocation = point }
        var draggingSourceOperationMask: NSDragOperation { [.copy, .move, .generic, .link] }
        var draggedImageLocation: NSPoint { draggingLocation }
        var draggedImage: NSImage? { nil }
        var draggingSource: Any? { nil }
        var draggingSequenceNumber: Int { 1 }
        var draggingFormation: NSDraggingFormation = .default
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 1
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }
        func slideDraggedImage(to screenPoint: NSPoint) {}
        func resetSpringLoading() {}
        func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    }
}
#endif
