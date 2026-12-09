import Foundation
import Darwin

/// Keeps `Application Support/macspanso/bin/macspanso-secret` (the path espanso invokes)
/// pointing at the helper inside the current app bundle.
enum HelperInstaller {
    static func stableURL(appSupport: URL) -> URL {
        appSupport.appendingPathComponent("macspanso/bin/macspanso-secret")
    }

    /// Like `install`, except that a translocated app (macOS runs an app opened from Downloads or
    /// a disk image from a random temporary path that vanishes on quit) leaves an existing,
    /// working link alone instead of pointing it somewhere that will dangle.
    static func installUnlessTranslocated(bundledHelper: URL, appSupport: URL) throws {
        let stable = stableURL(appSupport: appSupport).path
        if bundledHelper.path.contains("/AppTranslocation/"),
           (try? FileManager.default.destinationOfSymbolicLink(atPath: stable)) != nil,  // a link, not a squatter
           FileManager.default.fileExists(atPath: stable) {                              // that isn't dangling
            return
        }
        try install(bundledHelper: bundledHelper, appSupport: appSupport)
    }

    static func install(bundledHelper: URL, appSupport: URL) throws {
        let final = stableURL(appSupport: appSupport)
        let dir = final.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let temp = dir.appendingPathComponent(".macspanso-secret.\(UUID().uuidString.prefix(8))")
        try FileManager.default.createSymbolicLink(atPath: temp.path, withDestinationPath: bundledHelper.path)
        // rename(2) atomically replaces an existing symlink or a regular file at the final path.
        if rename(temp.path, final.path) != 0 {
            let code = errno
            unlink(temp.path)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
    }
}
