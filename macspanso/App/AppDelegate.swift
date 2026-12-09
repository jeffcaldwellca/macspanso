// macspanso/App/AppDelegate.swift
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    var menuBarController: MenuBarController?
    var configStore: EspansoConfigStore?
    var processManager: EspansoProcessManager?
    var updateChecker: UpdateChecker?
    /// The secret gate (nil under unit tests or if secrets couldn't be set up).
    var secretAccess: SecretAccess?
    private var secretServer: SecretSocketServer?
    private var secretStore: SecretStore?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        // Resolve the match directory off the main thread (spawns `espanso path`),
        // then finish setup back on main.
        Task { @MainActor in
            // Secrets first: the helper may already be waiting for the socket after launching us.
            let secretStore = self.startSecretServices()
            self.secretStore = secretStore
            let matchDir = await EspansoProcessManager.resolveMatchDirectory()
            let store = EspansoConfigStore(matchDirectory: matchDir, secretStore: secretStore)
            let procMgr = EspansoProcessManager()
            let checker = UpdateChecker()

            store.load()
            procMgr.startPolling()
            checker.startChecking()

            self.secretAccess?.triggerLookup = { [weak store] id in
                store?.allMatches.first { $0.secretID == id }?.primaryTrigger
            }
            self.configStore = store
            self.processManager = procMgr
            self.updateChecker = checker
            self.menuBarController = MenuBarController(store: store, processManager: procMgr, updateChecker: checker,
                                                       secretAccess: self.secretAccess,
                                                       secretStore: secretStore)
        }
    }

    /// Installs the helper symlink, builds the Keychain-backed secret gate and starts the socket
    /// server. Skipped when hosting unit tests (no real Keychain, ~/Library or socket from tests).
    /// Every failure is swallowed: secrets just won't expand, the app keeps working.
    @MainActor
    private func startSecretServices() -> SecretStore? {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return nil }

        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        try? HelperInstaller.installUnlessTranslocated(
            bundledHelper: Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/macspanso-secret"),
            appSupport: appSupport)

        let secretStore = KeychainSecretStore()
        let grace = GraceWindow()
        grace.observeSystemEvents()
        let access = SecretAccess(store: secretStore, settings: KeychainProtectionSettingsStore(),
                                  authenticator: LAAuthenticator(), grace: grace, notifier: SecretNotifier())
        let server = SecretSocketServer(socketURL: SecretWire.socketURL(appSupport: appSupport)) { [weak access] id in
            guard let access else { return .failure(.error) }
            return await access.value(for: id, purpose: .expand)
        }
        if (try? server.start()) != nil { secretServer = server }
        secretAccess = access
        return secretStore
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Quitting destroys the editor like closing its window does.
        MainActor.assumeIsolated {
            menuBarController?.confirmDiscardingUnsavedChanges() == false ? .terminateCancel : .terminateNow
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        processManager?.stopPolling()
        secretServer?.stop()
    }
}
