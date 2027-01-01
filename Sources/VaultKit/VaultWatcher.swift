import Foundation
import CoreServices

/// Watches a vault folder recursively (FSEvents) and fires `onChange` on the
/// main queue, debounced, when anything inside changes — so external edits
/// (Finder, git, sync) show up in the file tree without reopening the vault.
public final class VaultWatcher {
    private var stream: FSEventStreamRef?
    private let onChange: (Set<String>?) -> Void
    private var changed: Set<String>? = []
    private var stopped = false
    private let debounce: TimeInterval
    private var pending: DispatchWorkItem?
    private let queue = DispatchQueue(label: "io.hanji.vaultwatcher")

    public convenience init(root: URL, debounce: TimeInterval = 0.2, onChange: @escaping () -> Void) {
        self.init(root: root, debounce: debounce, onPaths: { _ in onChange() })
    }

    /// nil means FSEvents dropped detail and the client needs a full check.
    public init(root: URL, debounce: TimeInterval = 0.2, onPaths: @escaping (Set<String>?) -> Void) {
        self.onChange = onPaths
        self.debounce = debounce

        // FSEvents calls back on `queue` with this context pointer. It points at a
        // relay the stream owns (released with the stream), which holds the
        // watcher weakly — not at the watcher itself: a callback racing the
        // watcher's deinit would take a strong reference to an object mid-
        // deallocation, which the runtime traps. The work hops to main, where
        // `pending` lives.
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passRetained(Relay(self)).toOpaque(), retain: nil,
            release: { info in if let info { Unmanaged<Relay>.fromOpaque(info).release() } },
            copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, rawPaths, flags, _ in
            guard let info else { return }
            let relay = Unmanaged<Relay>.fromOpaque(info).takeUnretainedValue()
            // Without UseCFTypes the stream supplies a transient char **.
            let paths = rawPaths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
            var batch: Set<String>? = []
            for i in 0..<count {
                guard flags[i] & UInt32(kFSEventStreamEventFlagMustScanSubDirs) == 0,
                      let path = String(validatingUTF8: paths[i]) else { batch = nil; break }
                batch?.insert(path)
            }
            let snapshot = batch
            DispatchQueue.main.async { relay.watcher?.scheduleNotify(snapshot) }
        }
        stream = FSEventStreamCreate(nil, callback, &context,
                                     [root.path] as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                                     0.1,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, queue)
            FSEventStreamStart(stream)
        }
    }

    private func scheduleNotify(_ paths: Set<String>?) {
        guard !stopped else { return }
        if let paths { changed?.formUnion(paths) } else { changed = nil }
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.stopped else { return }
            let paths = self.changed
            self.changed = []
            self.onChange(paths)
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + debounce, execute: work)
    }

    public func stop() {
        stopped = true
        pending?.cancel()
        pending = nil
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        stream = nil
    }

    deinit { stop() }

    private final class Relay {
        weak var watcher: VaultWatcher?
        init(_ watcher: VaultWatcher) { self.watcher = watcher }
    }
}
