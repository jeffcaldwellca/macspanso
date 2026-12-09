// macspanso/Secrets/OrphanReconciler.swift
import Foundation

/// Keeps Keychain secret items in step with the matches that reference them.
/// An item no match references is an "orphan": kept for `retention` (so a snapshot
/// restore can bring the secret back), then deleted.
enum OrphanReconciler {
    static let retention: TimeInterval = 30 * 24 * 3600

    static func reconcile(referenced: Set<UUID>, store: SecretStore, now: Date) throws {
        for item in try store.allItems() {
            if referenced.contains(item.id) {
                if item.orphanedSince != nil { try store.setOrphanedSince(nil, for: item.id) }
            } else if let since = item.orphanedSince {
                if now.timeIntervalSince(since) >= retention { try store.delete(id: item.id) }
            } else {
                try store.setOrphanedSince(now, for: item.id)
            }
        }
    }
}
