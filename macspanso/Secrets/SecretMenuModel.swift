// macspanso/Secrets/SecretMenuModel.swift
import Foundation

/// Pure description of the "Secret Matches" menu, so it is testable without AppKit.
enum SecretMenuModel {
    struct Item: Equatable {
        let title: String
        let isChecked: Bool
        /// The settings to apply when the user picks this item.
        let applying: ProtectionSettings
    }

    static func requireAuthItem(for settings: ProtectionSettings) -> Item {
        var toggled = settings
        toggled.requireAuth.toggle()
        return Item(title: "Require Touch ID for Secrets", isChecked: settings.requireAuth, applying: toggled)
    }

    static func graceItems(for settings: ProtectionSettings) -> [Item] {
        ProtectionSettings.graceChoices.map { minutes in
            var chosen = settings
            chosen.graceMinutes = minutes
            return Item(title: graceTitle(minutes), isChecked: settings.graceMinutes == minutes, applying: chosen)
        }
    }

    private static func graceTitle(_ minutes: Int) -> String {
        switch minutes {
        case 0: return "None"
        case 1: return "1 minute"
        default: return "\(minutes) minutes"
        }
    }
}

/// Pure helpers for the Diagnostics secret section. The report only ever gets counts.
enum SecretDiagnostics {
    struct OrphanRow: Equatable, Identifiable {
        let id: UUID
        let trigger: String
        let orphanedSince: Date
    }

    static func summary(_ items: [SecretItemInfo]) -> String {
        "Secrets: \(items.count) stored, \(items.filter { $0.orphanedSince != nil }.count) orphaned"
    }

    /// The secret ids the given matches still reference.
    static func referencedIDs(in matches: [EspansoMatch]) -> Set<UUID> {
        Set(matches.compactMap(\.secretID))
    }

    /// Orphaned items, oldest first, with the "macspanso: " label prefix stripped. Items still
    /// `referenced` by a match are left out: their mark is stale (reconciliation was skipped).
    static func orphanRows(_ items: [SecretItemInfo], referenced: Set<UUID>) -> [OrphanRow] {
        let prefix = "macspanso: "
        return items.compactMap { item in
            guard let date = item.orphanedSince, !referenced.contains(item.id) else { return nil }
            let trigger = item.label.hasPrefix(prefix) ? String(item.label.dropFirst(prefix.count)) : item.label
            return OrphanRow(id: item.id, trigger: trigger, orphanedSince: date)
        }
        .sorted { $0.orphanedSince < $1.orphanedSince }
    }
}
