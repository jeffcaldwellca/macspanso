// macspanso/MenuBar/MenuBarController.swift
import AppKit
import Combine
import ServiceManagement

@MainActor
final class MenuBarController: NSObject, NSMenuDelegate {
    private var statusItem: NSStatusItem
    private let menu = NSMenu()
    private let store: EspansoConfigStore
    private let processManager: EspansoProcessManager
    private var cancellables = Set<AnyCancellable>()
    private var windowController: MatchManagerWindowController?
    private let backupManager: BackupManager
    private let updateChecker: UpdateChecker
    private let secretAccess: SecretAccess?
    private let secretStore: SecretStore?
    private var didCreateSessionSnapshot = false
    private let hotKeys = GlobalHotKeys()
    private static let hotKeysDefaultsKey = "macspanso.globalHotKeysEnabled"

    private static let espansoURL = URL(string: "https://espanso.org")!
    private static let releasesURL = URL(string: "https://github.com/jeffcaldwellca/macspanso/releases/latest")!

    init(store: EspansoConfigStore, processManager: EspansoProcessManager, updateChecker: UpdateChecker,
         secretAccess: SecretAccess? = nil, secretStore: SecretStore? = nil) {
        self.store = store
        self.processManager = processManager
        self.backupManager = BackupManager(matchDirectory: store.matchDirectory, store: store)
        self.updateChecker = updateChecker
        self.secretAccess = secretAccess
        self.secretStore = secretStore
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        configureIcon()
        menu.delegate = self
        statusItem.menu = menu
        buildMenu()

        // Rebuild menu only when the daemon state actually changes.
        processManager.$state
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.buildMenu() }
            .store(in: &cancellables)

        // Rebuild when the snooze window starts/ends so the header reflects it.
        processManager.$snoozeUntil
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.buildMenu() }
            .store(in: &cancellables)

        // Opt-in: a menu bar utility shouldn't claim system-wide shortcuts unasked.
        hotKeys.onAction = { [weak self] action in
            // Same rule as the menu, which hides these when espanso is missing.
            guard let self, self.processManager.state != .notInstalled else { return }
            switch action {
            case .openMatchManager: self.showMatchManager(focus: .none)
            case .newMatch:         self.showMatchManager(focus: .newMatch)
            }
        }
        if UserDefaults.standard.bool(forKey: Self.hotKeysDefaultsKey) {
            hotKeys.enable()
        }

        updateChecker.onStateChange = { [weak self] in
            self?.configureIcon()
            self?.buildMenu()
        }
    }

    /// Rebuild just before the menu opens so the snapshot list and
    /// launch-at-login state are always current; also a natural moment to
    /// refresh a stale update check (timers don't fire across system sleep).
    func menuNeedsUpdate(_ menu: NSMenu) {
        updateChecker.checkIfStale()
        // Background polling is deliberately slow; make the state current
        // whenever the user is actually looking at it.
        Task { await processManager.refresh() }
        buildMenu()
    }

    private func configureIcon() {
        guard let button = statusItem.button else { return }
        let icon = NSImage(named: "logo-sm") ?? NSImage(systemSymbolName: "text.cursor", accessibilityDescription: "macspanso")!
        icon.isTemplate = true
        icon.size = NSSize(width: 16, height: 16)
        button.image = icon
        // Show a dot badge when an update is available.
        if updateChecker.updateAvailable {
            let dot = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)!
            dot.size = NSSize(width: 6, height: 6)
            button.imagePosition = .imageLeft
            let attributed = NSMutableAttributedString(string: " ")
            let attach = NSTextAttachment()
            attach.image = dot
            attributed.append(NSAttributedString(attachment: attach))
            button.attributedTitle = attributed
        } else {
            button.attributedTitle = NSAttributedString(string: "")
        }
    }

    private func buildMenu() {
        menu.removeAllItems()

        // Header item — shows espanso's status, not macspanso's running state
        let headerTitle: String
        if let until = processManager.snoozeUntil {
            headerTitle = "💤 Snoozed until \(formatSnoozeEnd(until))"
        } else {
            switch processManager.state {
            case .running:      headerTitle = "● Espanso enabled"
            case .disabled:     headerTitle = "○ Espanso disabled"
            case .stopped:      headerTitle = "✕ Espanso stopped"
            case .notInstalled: headerTitle = "⚠ Espanso not installed"
            case .unknown:      headerTitle = "Espanso"
            }
        }
        let headerItem = NSMenuItem(title: headerTitle, action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        menu.addItem(headerItem)
        menu.addItem(.separator())

        if processManager.state == .notInstalled {
            let item = NSMenuItem(title: "Espanso not found — see espanso.org",
                                  action: #selector(openEspansoSite), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        } else {
            let openItem = NSMenuItem(title: "Open Match Manager…",
                                      action: #selector(openMatchManager), keyEquivalent: "m")
            openItem.keyEquivalentModifierMask = [.command]
            openItem.target = self
            menu.addItem(openItem)

            let newItem = NSMenuItem(title: "New Match…",
                                     action: #selector(newMatch), keyEquivalent: "n")
            newItem.keyEquivalentModifierMask = [.command]
            newItem.target = self
            menu.addItem(newItem)

            menu.addItem(.separator())

            let exportItem = NSMenuItem(title: "Export Backup…",
                                        action: #selector(exportBackup), keyEquivalent: "")
            exportItem.target = self
            menu.addItem(exportItem)

            let importItem = NSMenuItem(title: "Import Backup…",
                                        action: #selector(importBackup), keyEquivalent: "")
            importItem.target = self
            menu.addItem(importItem)

            menu.addItem(buildSnapshotsMenuItem())
            if let secretsItem = buildSecretMatchesMenuItem() { menu.addItem(secretsItem) }

            menu.addItem(.separator())

            let enableItem = NSMenuItem(title: "Espanso Enabled",
                                        action: #selector(toggleEnabled), keyEquivalent: "")
            enableItem.target = self
            enableItem.state = (processManager.state == .running) ? .on : .off
            enableItem.isEnabled = (processManager.state == .running || processManager.state == .disabled)
            menu.addItem(enableItem)

            let restartItem = NSMenuItem(title: "Restart Espanso",
                                         action: #selector(restartEspanso), keyEquivalent: "")
            restartItem.target = self
            menu.addItem(restartItem)

            menu.addItem(buildSnoozeMenuItem())
        }

        menu.addItem(.separator())
        let launchAtLoginItem = NSMenuItem(title: "Launch at Login",
                                           action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        launchAtLoginItem.target = self
        launchAtLoginItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        menu.addItem(launchAtLoginItem)

        let open = GlobalHotKeys.Action.openMatchManager.displayString
        let new = GlobalHotKeys.Action.newMatch.displayString
        let hotKeysItem = NSMenuItem(title: "Global Shortcuts (\(open) Open, \(new) New Match)",
                                     action: #selector(toggleGlobalHotKeys), keyEquivalent: "")
        hotKeysItem.target = self
        hotKeysItem.state = hotKeys.isEnabled ? .on : .off
        menu.addItem(hotKeysItem)

        menu.addItem(.separator())
        let aboutItem = NSMenuItem(title: "About macspanso",
                                   action: #selector(openAbout), keyEquivalent: "")
        aboutItem.target = self
        menu.addItem(aboutItem)

        // Update items
        if updateChecker.updateAvailable, let latest = updateChecker.latestVersion {
            let updateItem = NSMenuItem(
                title: "Update Available — v\(latest) →",
                action: #selector(openReleasePage),
                keyEquivalent: ""
            )
            updateItem.target = self
            menu.addItem(updateItem)
        } else {
            let checkItem = NSMenuItem(
                title: "Check for Updates…",
                action: #selector(checkForUpdates),
                keyEquivalent: ""
            )
            checkItem.target = self
            menu.addItem(checkItem)
        }

        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)),
                                  keyEquivalent: "q")
        menu.addItem(quitItem)
    }

    // MARK: - Secret matches

    private func buildSecretMatchesMenuItem() -> NSMenuItem? {
        guard let secretAccess else { return nil }
        let settings = secretAccess.settings
        let submenu = NSMenu()

        func menuItem(_ model: SecretMenuModel.Item) -> NSMenuItem {
            let item = NSMenuItem(title: model.title, action: #selector(applySecretSettings(_:)), keyEquivalent: "")
            item.target = self
            item.state = model.isChecked ? .on : .off
            item.representedObject = model.applying
            return item
        }

        submenu.addItem(menuItem(SecretMenuModel.requireAuthItem(for: settings)))

        let graceMenu = NSMenu()
        SecretMenuModel.graceItems(for: settings).forEach { graceMenu.addItem(menuItem($0)) }
        let graceItem = NSMenuItem(title: "Grace Period", action: nil, keyEquivalent: "")
        graceItem.submenu = graceMenu
        submenu.addItem(graceItem)

        let parent = NSMenuItem(title: "Secret Matches", action: nil, keyEquivalent: "")
        parent.submenu = submenu
        return parent
    }

    /// A refused downgrade (or any failure) changes nothing; the menu is rebuilt from the
    /// effective settings the next time it opens.
    @objc private func applySecretSettings(_ sender: NSMenuItem) {
        guard let secretAccess, let new = sender.representedObject as? ProtectionSettings else { return }
        Task { @MainActor in
            try? await secretAccess.updateSettings(new)
        }
    }

    // MARK: - Actions

    @objc private func openMatchManager() {
        showMatchManager(focus: .none)
    }

    @objc private func newMatch() {
        showMatchManager(focus: .newMatch)
    }

    @objc private func openAbout() {
        showMatchManager(focus: .about)
    }

    private enum Focus { case none, newMatch, about }

    private func showMatchManager(focus: Focus) {
        // Safety net: capture pre-edit state once per session before the user
        // can make any changes through the editor.
        if !didCreateSessionSnapshot && !store.matchFiles.isEmpty {
            didCreateSessionSnapshot = true
            Task { try? await backupManager.createSnapshot() }
        }
        if windowController == nil {
            let wc = MatchManagerWindowController(store: store, processManager: processManager,
                                                  secretAccess: secretAccess, secretStore: secretStore)
            // window is guaranteed non-nil: MatchManagerWindowController calls
            // super.init(window: panel) so window is always set after init.
            let window = wc.window!
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(windowDidClose(_:)),
                name: NSWindow.willCloseNotification,
                object: window
            )
            windowController = wc
        }
        // Deliberately the deprecated explicit form, not the no-argument
        // NSApp.activate() added in macOS 14: for an accessory (LSUIElement) app
        // the cooperative no-arg variant can silently no-op when another app
        // won't yield activation — which is common right after a display change,
        // leaving the window ordered front but never brought forward.
        NSApp.activate(ignoringOtherApps: true)
        if let window = windowController?.window {
            // Display changes (undocking, disconnected monitors) can leave the
            // window straddling a screen edge or fully off-screen. Recenter
            // unless a real fraction of it is reachable on a current display —
            // a bare `intersects` check passes on a 1px sliver and the window
            // looks like it never opened.
            let visibleFrames = NSScreen.screens.map { $0.visibleFrame }
            if MatchManagerWindowController.placement(forFrame: window.frame,
                                                      visibleFrames: visibleFrames) == .recenter {
                window.center()
            }
            window.makeKeyAndOrderFront(nil)
        }
        switch focus {
        case .newMatch: windowController?.focusNewMatch()
        case .about:    windowController?.focusAbout()
        case .none:     break
        }
    }

    /// Asked on Quit: false if the user chose to keep editing an unsaved match.
    func confirmDiscardingUnsavedChanges() -> Bool {
        windowController?.confirmDiscardingUnsavedChanges() ?? true
    }

    @objc private func windowDidClose(_ note: Notification) {
        windowController = nil
    }

    private func buildSnapshotsMenuItem() -> NSMenuItem {
        let topItem = NSMenuItem(title: "Restore from Snapshot", action: nil, keyEquivalent: "")
        let submenu = NSMenu()

        let snapshots = BackupManager.listSnapshots()
        if snapshots.isEmpty {
            let empty = NSMenuItem(title: "No snapshots yet", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            submenu.addItem(empty)
        } else {
            for (index, snapshot) in snapshots.enumerated() {
                let item = NSMenuItem(
                    title: snapshot.displayName,
                    action: #selector(restoreSnapshot(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.tag = index
                item.representedObject = snapshot.url
                submenu.addItem(item)
            }
            submenu.addItem(.separator())
            let revealItem = NSMenuItem(
                title: "Reveal in Finder",
                action: #selector(revealSnapshots),
                keyEquivalent: ""
            )
            revealItem.target = self
            submenu.addItem(revealItem)
        }
        topItem.submenu = submenu
        return topItem
    }

    private func buildSnoozeMenuItem() -> NSMenuItem {
        let topItem = NSMenuItem(title: "Snooze", action: nil, keyEquivalent: "")
        let submenu = NSMenu()

        if processManager.snoozeUntil != nil {
            let cancel = NSMenuItem(title: "End Snooze",
                                    action: #selector(cancelSnooze), keyEquivalent: "")
            cancel.target = self
            submenu.addItem(cancel)
        } else {
            for (title, sel) in [
                ("15 minutes", #selector(snooze15)),
                ("1 hour",     #selector(snooze1h)),
                ("4 hours",    #selector(snooze4h)),
                ("Until tomorrow", #selector(snoozeUntilTomorrow)),
            ] {
                let item = NSMenuItem(title: title, action: sel, keyEquivalent: "")
                item.target = self
                submenu.addItem(item)
            }
        }
        topItem.submenu = submenu
        return topItem
    }

    private func formatSnoozeEnd(_ date: Date) -> String {
        let f = DateFormatter()
        // Show date too if the snooze is past today (e.g. "until tomorrow").
        if Calendar.current.isDateInToday(date) {
            f.timeStyle = .short
            f.dateStyle = .none
        } else {
            f.timeStyle = .short
            f.dateStyle = .short
        }
        return f.string(from: date)
    }

    @objc private func snooze15() { processManager.snooze(for: .minutes(15)) }
    @objc private func snooze1h() { processManager.snooze(for: .hours(1)) }
    @objc private func snooze4h() { processManager.snooze(for: .hours(4)) }
    @objc private func snoozeUntilTomorrow() { processManager.snooze(for: .untilTomorrow) }
    @objc private func cancelSnooze() { processManager.cancelSnooze() }

    @objc private func toggleEnabled() {
        processManager.toggleEnabled()
    }

    @objc private func restartEspanso() {
        processManager.restart()
    }

    @objc private func openEspansoSite() {
        NSWorkspace.shared.open(Self.espansoURL)
    }

    @objc private func exportBackup() {
        Task { await backupManager.exportBackup() }
    }

    @objc private func importBackup() {
        Task { await backupManager.importBackup() }
    }

    @objc private func restoreSnapshot(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        let alert = NSAlert()
        alert.messageText = "Restore this snapshot?"
        alert.informativeText = "Your current matches will be replaced. A snapshot of the current state will be created first so this is reversible."
        alert.addButton(withTitle: "Restore")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let snapshot = BackupManager.Snapshot(url: url, date: Date())
        Task { await backupManager.restoreSnapshot(snapshot) }
    }

    @objc private func revealSnapshots() {
        let dir = BackupManager.snapshotsDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    @objc private func openReleasePage() {
        NSWorkspace.shared.open(Self.releasesURL)
    }

    @objc private func checkForUpdates() {
        updateChecker.checkNow { [weak self] outcome in
            guard let self else { return }
            let alert = NSAlert()
            switch outcome {
            case .updateAvailable(let version):
                alert.messageText = "Update Available"
                alert.informativeText = "macspanso v\(version) is available."
                alert.addButton(withTitle: "View Release")
                alert.addButton(withTitle: "Later")
                if alert.runModal() == .alertFirstButtonReturn {
                    NSWorkspace.shared.open(Self.releasesURL)
                }
            case .upToDate(let version):
                alert.messageText = "You're Up to Date"
                alert.informativeText = "macspanso v\(version) is the latest version."
                alert.runModal()
            case .failed:
                alert.messageText = "Couldn't Check for Updates"
                alert.informativeText = "GitHub could not be reached. Check your connection and try again."
                alert.runModal()
            }
        }
    }

    @objc private func toggleGlobalHotKeys() {
        if hotKeys.isEnabled {
            hotKeys.disable()
        } else if !hotKeys.enable() {
            let alert = NSAlert()
            alert.messageText = "Couldn't Turn On Global Shortcuts"
            alert.informativeText = "Another app is already using one of these key combinations."
            alert.runModal()
        }
        UserDefaults.standard.set(hotKeys.isEnabled, forKey: Self.hotKeysDefaultsKey)
        buildMenu()
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSLog("Launch at login toggle failed: %@", error.localizedDescription)
        }
        buildMenu()
    }
}
