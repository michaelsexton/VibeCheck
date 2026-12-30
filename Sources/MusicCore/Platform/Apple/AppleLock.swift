#if canImport(Darwin)
import os

struct AppleLock<State: Sendable>: Locking {
    private let lock: OSAllocatedUnfairLock<State>

    init(initialState: State) { lock = OSAllocatedUnfairLock(initialState: initialState) }

    func withLock<R: Sendable>(_ body: @Sendable (inout State) throws -> R) rethrows -> R { try lock.withLock(body) }
}
#endif
