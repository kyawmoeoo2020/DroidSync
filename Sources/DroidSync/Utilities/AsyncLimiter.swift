import Foundation

/// A small async semaphore used to cap concurrent ADB work (for example,
/// thumbnail downloads). It intentionally has no timeout: callers are expected
/// to check `Task.isCancelled` after acquiring.
public actor AsyncLimiter {
    public static let thumbnails = AsyncLimiter(limit: 3)

    private let limit: Int
    private var active = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init(limit: Int) {
        self.limit = max(1, limit)
    }

    public func acquire() async {
        if active < limit {
            active += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
        active += 1
    }

    public func release() {
        active = max(0, active - 1)
        guard let next = waiters.first else { return }
        waiters.removeFirst()
        next.resume()
    }
}
