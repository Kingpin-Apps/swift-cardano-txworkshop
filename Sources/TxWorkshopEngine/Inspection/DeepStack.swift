import Foundation

/// Runs deeply recursive work on a thread with a large stack.
///
/// Swift concurrency's threads have small stacks, and a recursive walk of
/// deeply nested data can overflow them. This gives such work room.
enum DeepStack {
    static let stackSize = 256 * 1024 * 1024

    static func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            let thread = Thread {
                continuation.resume(returning: work())
            }
            thread.stackSize = stackSize
            thread.start()
        }
    }

    /// Runs `work` now, for callers that cannot wait asynchronously: on this
    /// thread when its stack has room, else on one of its own.
    static func runNow<T>(_ work: @escaping () throws -> T) throws -> T {
        if pthread_get_stacksize_np(pthread_self()) >= ampleStackSize { return try work() }
        // Only one thread at a time touches either: this one waits meanwhile.
        nonisolated(unsafe) let work = work
        nonisolated(unsafe) var result: Result<T, any Error>?
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            result = Result { try work() }
            done.signal()
        }
        thread.stackSize = stackSize
        thread.qualityOfService = .userInitiated
        thread.start()
        done.wait()
        return try result!.get()
    }

    /// Enough for ``BlueprintBudget/maxDepth`` levels in a debug build.
    private static let ampleStackSize = 4 * 1024 * 1024
}
