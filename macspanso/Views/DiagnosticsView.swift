// macspanso/Views/DiagnosticsView.swift
import SwiftUI

struct DiagnosticsView: View {
    let store: EspansoConfigStore
    let processManager: EspansoProcessManager
    var secretStore: SecretStore? = nil

    @State private var report: String = "Collecting diagnostics…"
    @State private var copied = false
    @State private var orphans: [SecretDiagnostics.OrphanRow] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            // Title bar
            HStack {
                Text("Diagnostics")
                    .font(.headline)
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            // Report
            ScrollView {
                Text(report)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .textSelection(.enabled)
            }

            if secretStore != nil && !orphans.isEmpty {
                Divider()
                orphanList
            }

            Divider()

            // Copy button
            HStack {
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(report, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                } label: {
                    Label(copied ? "Copied!" : "Copy to Clipboard",
                          systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.callout)
                }
                .buttonStyle(.bordered)
                .padding(12)
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(width: 560, height: 480)
        .task { await refresh() }
    }

    // MARK: - Orphaned secrets

    private var orphanList: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Orphaned Secrets")
                .font(.subheadline)
                .fontWeight(.semibold)
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(orphans) { row in
                        HStack {
                            Text(row.trigger)
                                .font(.system(.caption, design: .monospaced))
                                .lineLimit(1)
                            Spacer()
                            Text(row.orphanedSince.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted)))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button("Delete") { deleteOrphan(row) }
                                .controlSize(.small)
                        }
                    }
                }
            }
            .frame(maxHeight: 110)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func deleteOrphan(_ row: SecretDiagnostics.OrphanRow) {
        guard let secretStore else { return }
        try? secretStore.delete(id: row.id)
        Task { await refresh() }
    }

    private func refresh() async {
        // Attributes only (no secret data), so this neither prompts nor blocks noticeably.
        let items = secretStore.flatMap { try? $0.allItems() }
        let referenced = await MainActor.run { SecretDiagnostics.referencedIDs(in: store.allMatches) }
        orphans = items.map { SecretDiagnostics.orphanRows($0, referenced: referenced) } ?? []
        report = await buildReport(secretItems: items)
    }

    // MARK: - Report builder

    private func buildReport(secretItems: [SecretItemInfo]?) async -> String {
        var lines: [String] = []

        let fm = FileManager.default
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let build   = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"

        lines += section("macspanso", [
            "Version: \(version) (\(build))",
            "macOS:   \(ProcessInfo.processInfo.operatingSystemVersionString)",
        ])

        // espanso binary
        let espansoPath = processManager.espansoPath
        let binaryExists = !espansoPath.isEmpty && fm.fileExists(atPath: espansoPath)
        lines += section("espanso Binary", [
            "Path:   \(espansoPath.isEmpty ? "(not found)" : espansoPath)",
            "Exists: \(binaryExists ? "✓ yes" : "✗ no")",
        ])

        // espanso path raw output
        let pathOutput = await processManager.run("path")
        lines += section("espanso path (raw output)", [
            pathOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "(no output)"
                : pathOutput.trimmingCharacters(in: .whitespacesAndNewlines),
        ])

        // espanso status
        let statusOutput = await processManager.run("status")
        lines += section("espanso status", [
            statusOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "(no output)"
                : statusOutput.trimmingCharacters(in: .whitespacesAndNewlines),
        ])

        // Match directory
        let matchDir = store.matchDirectory
        let dirExists   = fm.fileExists(atPath: matchDir.path)
        var dirReadable = false
        if dirExists {
            dirReadable = fm.isReadableFile(atPath: matchDir.path)
        }
        lines += section("Match Directory", [
            "Path:     \(matchDir.path)",
            "Exists:   \(dirExists  ? "✓ yes" : "✗ no")",
            "Readable: \(dirReadable ? "✓ yes" : "✗ no")",
        ])

        // Raw directory listing
        var dirListLines: [String] = []
        if dirExists, let enumerator = fm.enumerator(at: matchDir, includingPropertiesForKeys: [.isRegularFileKey]) {
            let allFiles = enumerator.compactMap { $0 as? URL }.sorted { $0.path < $1.path }
            if allFiles.isEmpty {
                dirListLines.append("(directory is empty)")
            } else {
                for url in allFiles {
                    let rel = url.path.replacingOccurrences(of: matchDir.path + "/", with: "")
                    let isYML = EspansoConfigStore.matchExtensions.contains(url.pathExtension)
                    let readable = fm.isReadableFile(atPath: url.path)
                    dirListLines.append("\(isYML ? "●" : "○") \(rel)\(readable ? "" : "  [not readable]")")
                }
            }
        } else {
            dirListLines.append("(could not enumerate directory)")
        }
        lines += section("Directory Contents  (● = .yml/.yaml, ○ = other)", dirListLines)

        // Cross-file trigger conflicts
        let conflicts = await MainActor.run { store.triggerConflicts() }
        if conflicts.isEmpty {
            lines += section("Trigger Conflicts", ["(none)"])
        } else {
            var conflictLines: [String] = []
            for c in conflicts {
                conflictLines.append("⚠ \(c.trigger)")
                for occ in c.occurrences {
                    let rel = occ.fileURL.path.replacingOccurrences(of: store.matchDirectory.path + "/", with: "")
                    conflictLines.append("    \(rel)")
                }
            }
            lines += section("Trigger Conflicts (\(conflicts.count))", conflictLines)
        }

        // Loaded files
        let matchFiles = await MainActor.run { store.matchFiles }
        if matchFiles.isEmpty {
            lines += section("Loaded Files", ["(none loaded)"])
        } else {
            var fileLines: [String] = []
            for file in matchFiles {
                let rel = file.url.path.replacingOccurrences(of: matchDir.path + "/", with: "")
                if let err = file.parseError {
                    fileLines.append("✗ \(rel)  — parse error: \(err)")
                } else {
                    fileLines.append("✓ \(rel)  — \(file.matches.count) match(es)\(file.isPackage ? "  [package]" : "")")
                }
            }
            lines += section("Loaded Files (\(matchFiles.count) total)", fileLines)
        }

        // Secrets (counts only; labels and values never enter the report)
        lines += section("Secrets", [secretItems.map(SecretDiagnostics.summary) ?? "Secrets: unavailable"])

        return lines.joined(separator: "\n")
    }

    // MARK: - Helpers

    private func section(_ title: String, _ body: [String]) -> [String] {
        let bar = String(repeating: "─", count: 52)
        return ["", "┌ \(title)", "│ \(bar)"] + body.map { "│ \($0)" } + ["└ \(bar)", ""]
    }
}
