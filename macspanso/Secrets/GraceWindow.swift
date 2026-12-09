import Foundation
import AppKit

/// Time since the last successful authentication, shared by every secret.
/// Cleared when the user walks away (screen sleep/lock, system sleep, fast user switch).
/// Thread-safe (all state behind `lock`): system notifications and the secret gate may touch it
/// from different threads.
final class GraceWindow: @unchecked Sendable {
    private let now: () -> Date
    private let lock = NSLock()
    private var lastAuthentication: Date?
    /// Retype mode: one expansion per secret allowed shortly after its prompt, so grace 0
    /// doesn't loop retype → prompt → retype forever.
    private var retypePasses: [UUID: Date] = [:]
    static let retypePassSeconds: TimeInterval = 60
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    init(now: @escaping () -> Date = Date.init) {
        self.now = now
    }

    deinit {
        for (center, token) in observers { center.removeObserver(token) }
    }

    /// True when an authentication was recorded less than `minutes` ago. Zero minutes is never
    /// open; a clock that moved backwards closes the window (fail closed).
    func isOpen(minutes: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard minutes > 0, let last = lastAuthentication else { return false }
        let elapsed = now().timeIntervalSince(last)
        return elapsed >= 0 && elapsed < TimeInterval(minutes) * 60
    }

    func record() {
        lock.lock(); defer { lock.unlock() }
        lastAuthentication = now()
    }

    func clear() {
        lock.lock(); defer { lock.unlock() }
        lastAuthentication = nil
        retypePasses = [:]
    }

    /// Allows exactly one later `consumeRetypePass(for:)` for `id` within 60 s. Cleared by `clear()`.
    func grantRetypePass(for id: UUID) {
        lock.lock(); defer { lock.unlock() }
        retypePasses[id] = now()
    }

    /// True (and used up) if `id` holds an unexpired retype pass.
    func consumeRetypePass(for id: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let granted = retypePasses.removeValue(forKey: id) else { return false }
        let elapsed = now().timeIntervalSince(granted)
        return elapsed >= 0 && elapsed < Self.retypePassSeconds
    }

    /// Starts clearing the window on lock/sleep/user-switch events. Idempotent.
    /// The centers are injectable so tests never post system-wide distributed notifications.
    func observeSystemEvents(workspaceCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
                             distributedCenter: NotificationCenter = DistributedNotificationCenter.default()) {
        lock.lock()
        let alreadyObserving = !observers.isEmpty
        lock.unlock()
        guard !alreadyObserving else { return }

        var added: [(NotificationCenter, NSObjectProtocol)] = []
        let workspaceEvents: [Notification.Name] = [
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.willSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification,
        ]
        for name in workspaceEvents {
            let token = workspaceCenter.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.clear()
            }
            added.append((workspaceCenter, token))
        }
        let lockToken = distributedCenter.addObserver(forName: Notification.Name("com.apple.screenIsLocked"),
                                                      object: nil, queue: nil) { [weak self] _ in
            self?.clear()
        }
        added.append((distributedCenter, lockToken))

        lock.lock()
        observers = added
        lock.unlock()
    }
}
