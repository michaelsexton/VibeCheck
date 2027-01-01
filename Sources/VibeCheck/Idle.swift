import CoreGraphics
import Foundation
import IOKit.ps

/// Whether the Mac is free for long work: nobody is using it, and it isn't on battery or running hot.
enum Idle {
    static let quietTime: TimeInterval = 5 * 60

    static var isIdle: Bool {
        (sinceInput >= quietTime || CGDisplayIsAsleep(CGMainDisplayID()) != 0) && hasPower
            && ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue
    }

    static var hasPower: Bool { isPluggedIn && !ProcessInfo.processInfo.isLowPowerModeEnabled }

    /// Seconds since the keyboard, mouse or trackpad was last used in any app.
    static var sinceInput: TimeInterval {
        // kCGAnyInputEventType, which Swift doesn't import.
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    static var isPluggedIn: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return true }
        return source as String == kIOPSACPowerValue
    }
}

/// Runs one job at a time, folding requests made while it runs into a single further run.
@MainActor
final class Refresher {
    private let job: () async -> Void
    private var isWanted = false
    private var isRunning = false
    private var restUntil = ContinuousClock.now

    init(_ job: @escaping () async -> Void) { self.job = job }

    func now() {
        isWanted = true
        guard !isRunning else { return }
        isRunning = true
        Task {
            while isWanted {
                isWanted = false
                let start = ContinuousClock.now
                await job()
                // Refreshes during long work should take up only a small part of it.
                restUntil = .now + max(.seconds(1), (.now - start) * 10)
            }
            isRunning = false
        }
    }

    /// For progress updates: skipped if the last run was recent, so follow the final one with `now`.
    func occasionally() { if !isRunning, ContinuousClock.now >= restUntil { now() } }
}

/// Lets a few through at a time, in order.
@MainActor
final class Gate {
    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(_ count: Int) { free = count }

    func enter() async {
        if free > 0 { free -= 1 } else { await withCheckedContinuation { waiting.append($0) } }
    }

    func leave() { if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() } }
}
