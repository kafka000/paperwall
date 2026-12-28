import CoreServices
import Foundation

/// Reports when anything changes inside the given folders. Bursts arrive as one call.
@MainActor
final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private let onChange: () -> Void
    private var waiting: Task<Void, Never>?
    private var lastCall = ContinuousClock.now - .seconds(60)

    init(_ paths: [String], onChange: @escaping () -> Void) {
        self.onChange = onChange
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        stream = FSEventStreamCreate(nil, { _, info, _, _, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            MainActor.assumeIsolated { watcher.changed() }
        }, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2, FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone))
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    /// Must be called before letting go of the watcher.
    func stop() {
        waiting?.cancel()
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    /// Long downloads change a folder constantly, so calls are at least 15 seconds apart.
    private func changed() {
        guard waiting == nil else { return }
        let wait = max(.zero, .seconds(15) - (ContinuousClock.now - lastCall))
        waiting = Task {
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            waiting = nil
            lastCall = .now
            onChange()
        }
    }
}
