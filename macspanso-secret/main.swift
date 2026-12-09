import Foundation

// espanso types an error string into the user's field on non-zero exit and logs stderr,
// so this helper writes nothing but the secret and always exits 0.

func launchApp() {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    p.arguments = HelperLaunch.openArguments(argumentZero: CommandLine.arguments.first ?? "")
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    p.standardInput = FileHandle.nullDevice
    try? p.run()
    p.waitUntilExit()
}

let args = Array(CommandLine.arguments.dropFirst())
if args.count == 2, args[0] == "get", let id = UUID(uuidString: args[1]),
   let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
    let client = HelperClient(socketURL: SecretWire.socketURL(appSupport: support), launchApp: launchApp)
    if let value = client.fetch(id) {
        FileHandle.standardOutput.write(Data(value.utf8))
    }
}
exit(0)
