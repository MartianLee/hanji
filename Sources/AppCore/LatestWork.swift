import Foundation

/// Runs whole passes on a serial queue, at most one waiting: a request made while
/// one waits takes its place, and one made while a pass runs waits for it. So a
/// burst costs the running pass and one more, and the last pass starts after the
/// last request. Safe from any thread.
final class LatestWork {
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var waiting: (() -> Void)?

    init(queue: DispatchQueue) { self.queue = queue }

    func request(_ work: @escaping () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        let alreadyQueued = waiting != nil
        waiting = work
        if !alreadyQueued { queue.async { [self] in take()?() } }
    }

    private func take() -> (() -> Void)? {
        lock.lock()
        defer { lock.unlock() }
        defer { waiting = nil }
        return waiting
    }
}
