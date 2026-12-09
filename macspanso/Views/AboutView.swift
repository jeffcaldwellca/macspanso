// macspanso/Views/AboutView.swift
import SwiftUI

struct AboutView: View {
    var matchDirectory: URL? = nil
    var store: EspansoConfigStore? = nil
    var processManager: EspansoProcessManager? = nil
    var secretStore: SecretStore? = nil

    @State private var showDiagnostics = false
    @State private var showLogViewer = false

    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
    }
    private var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
    }
    private var year: Int {
        Calendar.current.component(.year, from: Date())
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                identity
                Divider().padding(.horizontal, 40)
                description
                Divider().padding(.horizontal, 40)
                if matchDirectory != nil {
                    matchDirectorySection
                    Divider().padding(.horizontal, 40)
                }
                licenseSection
                Divider().padding(.horizontal, 40)
                linksSection
            }
            .padding(.vertical, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $showDiagnostics) {
            if let s = store, let p = processManager {
                DiagnosticsView(store: s, processManager: p, secretStore: secretStore)
            }
        }
        .sheet(isPresented: $showLogViewer) {
            if let p = processManager {
                LogViewer(processManager: p)
            }
        }
    }

    // MARK: - Sections

    private var identity: some View {
        VStack(spacing: 10) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 64, height: 64)
            Text("macspanso")
                .font(.system(size: 28, weight: .bold))
            HStack(spacing: 6) {
                Text("Version \(version)")
                    .foregroundStyle(.secondary)
                Text("(\(build))")
                    .foregroundStyle(.tertiary)
            }
            .font(.subheadline)
        }
        .padding(.bottom, 28)
    }

    private var description: some View {
        Text("A friendly macOS interface for the espanso text expander.\nCreate, edit, and organise your text shortcuts without touching YAML.")
            .font(.body)
            .multilineTextAlignment(.center)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 60)
            .padding(.vertical, 24)
    }

    private var matchDirectorySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Match Directory", systemImage: "folder")
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let url = matchDirectory {
                HStack(spacing: 8) {
                    Text(url.path)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Button {
                        NSWorkspace.shared.open(url)
                    } label: {
                        Label("Reveal", systemImage: "arrow.up.right.square")
                            .font(.caption)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 40)
        .padding(.vertical, 24)
    }

    private var licenseSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("License", systemImage: "doc.text")
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text(mitLicense)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 40)
        .padding(.vertical, 24)
    }

    private var linksSection: some View {
        VStack(spacing: 16) {
            HStack(spacing: 16) {
                LinkButton(
                    label: "Website",
                    systemImage: "globe",
                    url: URL(string: "https://jeffcaldwellca.github.io/macspanso/")!
                )
                LinkButton(
                    label: "GitHub",
                    systemImage: "arrow.up.right.square",
                    url: URL(string: "https://github.com/jeffcaldwellca/macspanso")!
                )
                LinkButton(
                    label: "espanso.org",
                    systemImage: "arrow.up.right.square",
                    url: URL(string: "https://espanso.org")!
                )
            }

            if store != nil && processManager != nil {
                HStack(spacing: 16) {
                    Button {
                        showDiagnostics = true
                    } label: {
                        Label("Diagnostics", systemImage: "stethoscope")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)

                    Button {
                        showLogViewer = true
                    } label: {
                        Label("View Logs", systemImage: "doc.text.magnifyingglass")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.top, 24)
    }

    // MARK: - License text

    private var mitLicense: String {
        """
        MIT License

        Copyright (c) \(year) macspanso contributors

        Permission is hereby granted, free of charge, to any person obtaining a copy
        of this software and associated documentation files (the "Software"), to deal
        in the Software without restriction, including without limitation the rights
        to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
        copies of the Software, and to permit persons to whom the Software is
        furnished to do so, subject to the following conditions:

        The above copyright notice and this permission notice shall be included in all
        copies or substantial portions of the Software.

        THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
        IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
        FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
        AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
        LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
        OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
        SOFTWARE.
        """
    }
}

// MARK: - LinkButton

private struct LinkButton: View {
    let label: String
    let systemImage: String
    let url: URL

    var body: some View {
        Button {
            NSWorkspace.shared.open(url)
        } label: {
            Label(label, systemImage: systemImage)
                .font(.callout)
        }
        .buttonStyle(.bordered)
    }
}
