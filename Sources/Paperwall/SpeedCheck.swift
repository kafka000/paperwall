#if DEBUG
import AppKit
import PaperwallCore
import QuartzCore

/// Times the things people do most on the real wall. Run with PAPERWALL_STAGE=speed.
@MainActor
enum SpeedCheck {
    static func run(_ model: WallModel) async {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        sysctl(&name, 4, &info, &size, nil, 0)
        let start = info.kp_proc.p_starttime
        // The stage waits a second before it runs.
        report("launch", [(Date().timeIntervalSince1970 - Double(start.tv_sec) - Double(start.tv_usec) / 1e6 - 1) * 1000])
        guard let window = NSApp.windows.first(where: { $0.isVisible && $0.frame.width > 500 }), let content = window.contentView else { return }
        window.setFrame(NSRect(x: 40, y: 40, width: 1440, height: 920), display: true)
        if ProcessInfo.processInfo.environment["PAPERWALL_NOCURSOR"] == "1" { window.disableCursorRects() }
        try? await Task.sleep(for: .seconds(1.5))
        func settle() {
            content.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            CATransaction.flush()
        }
        func timed(_ work: () -> Void) -> Double {
            let begin = CACurrentMediaTime()
            work()
            settle()
            return (CACurrentMediaTime() - begin) * 1000
        }
        func pause() async { try? await Task.sleep(for: .milliseconds(60)) }

        // For a profiler: the same thing over and over.
        if let loop = ProcessInfo.processInfo.environment["PAPERWALL_LOOP"] {
            let end = Date().addingTimeInterval(12), ids = model.visible.prefix(12).map(\.id)
            var turn = 0
            let wall = scrollViews(in: content).max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
            while Date() < end {
                turn += 1
                switch loop {
                case "click": _ = timed { model.click(ids[turn % 12], []) }
                case "scroll":
                    guard let wall, let height = wall.documentView?.frame.height else { exit(1) }
                    _ = timed {
                        wall.contentView.scroll(to: NSPoint(x: 0, y: Double(turn * 700).truncatingRemainder(dividingBy: height - 900)))
                        wall.reflectScrolledClipView(wall.contentView)
                    }
                case "favorite": _ = timed { model.update(ids[0], .init(favorite: turn % 2 == 0)) }
                default: _ = timed { model.filter = turn % 2 == 0 ? .images : .all }
                }
                try? await Task.sleep(for: .milliseconds(5))
            }
            exit(0)
        }
        print("pointer over the window:", window.frame.contains(NSEvent.mouseLocation), NSScreen.screens.map(\.frame))
        var responder: NSResponder? = content.superview?.hitTest(window.convertPoint(fromScreen: NSEvent.mouseLocation))
        while let r = responder { print("  chain", type(of: r)); responder = r.nextResponder }
        report("cards", [Double(model.visible.count)], unit: "")
        var times: [Double] = []
        for _ in 0..<8 { times.append(timed { model.reload() }); await pause() }
        report("reload", times)
        times = []
        for id in model.visible.prefix(12).map(\.id) { times.append(timed { model.click(id, []) }); await pause() }
        report("click a card", times)
        times = []
        let first = model.visible[0].id
        for turn in 0..<8 { times.append(timed { model.update(first, .init(favorite: turn % 2 == 0)) }); await pause() }
        report("favorite", times)
        times = []
        for word in ["report", "笔记", "a", "design", "zzzz"] {
            let begin = CACurrentMediaTime()
            _ = try? model.library?.search(word)
            times.append((CACurrentMediaTime() - begin) * 1000)
        }
        report("search", times)
        times = []
        for filter in [WallFilter.images, .pages, .all, .images, .all] { times.append(timed { model.filter = filter }); await pause() }
        report("switch filter", times)

        guard let scroll = scrollViews(in: content).max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }), let document = scroll.documentView else { return }
        try? await Task.sleep(for: .seconds(1))
        for (label, step) in [("scroll down", 60.0), ("scroll up", -60.0), ("fast scroll", 700.0)] {
            times = []
            var gaps: [Double] = [], y = step > 0 ? 0 : document.frame.height - scroll.contentView.bounds.height
            var last = CACurrentMediaTime()
            while y >= 0, y < document.frame.height - scroll.contentView.bounds.height + 1, times.count < 500 {
                times.append(timed {
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
                    scroll.reflectScrolledClipView(scroll.contentView)
                })
                y += step
                try? await Task.sleep(for: .milliseconds(4))
                gaps.append((CACurrentMediaTime() - last) * 1000)
                last = CACurrentMediaTime()
            }
            report(label, times)
            print("   steps over 8 ms:", times.count { $0 > 8.3 }, " over 16 ms:", times.count { $0 > 16.7 }, " of", times.count, " longest gap", gaps.max().map { String(format: "%.0f ms", $0) } ?? "")
        }
        var usage = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
        _ = withUnsafeMutablePointer(to: &usage) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
        report("memory", [Double(usage.phys_footprint) / 1_048_576], unit: "MB")
        fflush(nil)
        exit(0)
    }

    private static func scrollViews(in view: NSView) -> [NSScrollView] {
        view.subviews.flatMap { ($0 as? NSScrollView).map { [$0] } ?? scrollViews(in: $0) }
    }

    private static func report(_ label: String, _ values: [Double], unit: String = "ms") {
        let sorted = values.sorted()
        guard let top = sorted.last else { return }
        let text = values.count == 1 ? String(format: "%.0f %@", top, unit)
            : String(format: "median %.1f  p95 %.1f  max %.1f %@", sorted[sorted.count / 2], sorted[min(sorted.count - 1, sorted.count * 95 / 100)], top, unit)
        print(label.padding(toLength: 14, withPad: " ", startingAt: 0), text)
        fflush(nil)
    }
}
#endif
