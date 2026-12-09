import Foundation

/// Which app the helper launches when the socket isn't there: the app bundle it lives in (so a
/// debug build's helper starts that debug build), else whatever app has the bundle id.
enum HelperLaunch {
    static let appBundleID = "com.macspanso.macspanso"

    /// `<X>.app` when `executable` is directly inside `<X>.app/Contents/MacOS/`, else nil.
    static func appBundle(forHelperAt executable: URL) -> URL? {
        let macOS = executable.deletingLastPathComponent()
        let contents = macOS.deletingLastPathComponent()
        let app = contents.deletingLastPathComponent()
        guard macOS.lastPathComponent == "MacOS", contents.lastPathComponent == "Contents",
              app.pathExtension == "app", app.lastPathComponent.count > ".app".count
        else { return nil }
        return app
    }

    /// Arguments for `/usr/bin/open`.
    static func openArguments(forHelperAt executable: URL) -> [String] {
        if let app = appBundle(forHelperAt: executable) { return ["-g", app.path] }
        return ["-g", "-b", appBundleID]
    }

    /// `CommandLine.arguments[0]` is the stable symlink espanso runs; resolve it to the real
    /// helper first.
    static func openArguments(argumentZero: String) -> [String] {
        guard !argumentZero.isEmpty else { return ["-g", "-b", appBundleID] }
        return openArguments(forHelperAt: URL(fileURLWithPath: argumentZero).resolvingSymlinksInPath())
    }
}

/// Client logic of the `macspanso-secret` helper: forwards a secret id to the running app over
/// the Unix socket. Lives in Shared/ so the app, the helper and the tests all compile it.
/// Never logs or prints.
struct HelperClient {
    var socketURL: URL
    /// Called at most once per `fetch`, when the first connect attempt fails.
    var launchApp: () -> Void
    var connectRetry: TimeInterval = 10
    var replyTimeout: TimeInterval = 30
    var retryInterval: TimeInterval = 0.25

    func fetch(_ id: UUID) -> String? {
        guard let fd = connect() else { return nil }
        defer { UnixSocket.close(fd) }
        do {
            try UnixSocket.writeAll(fd, SecretWire.encodeRequest(id))
            let line = try UnixSocket.readLine(fd, max: 1 << 20, timeout: replyTimeout)
            if case .value(let v)? = SecretWire.parseResponse(line) { return v }
        } catch {}
        return nil
    }

    private func connect() -> Int32? {
        if let fd = try? UnixSocket.connect(to: socketURL, timeout: 5) { return fd }
        launchApp()
        let deadline = Date().addingTimeInterval(connectRetry)
        while Date() < deadline {
            Thread.sleep(forTimeInterval: retryInterval)
            if let fd = try? UnixSocket.connect(to: socketURL, timeout: 5) { return fd }
        }
        return nil
    }
}
