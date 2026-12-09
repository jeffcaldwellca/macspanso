import XCTest
@testable import macspanso

final class HelperInstallerTests: XCTestCase {
    private var appSupport: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        appSupport = fm.temporaryDirectory.appendingPathComponent("ms-inst-\(UUID().uuidString.prefix(8))")
        try fm.createDirectory(at: appSupport, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? fm.removeItem(at: appSupport)
    }

    private func target(_ name: String) throws -> URL {
        let url = appSupport.appendingPathComponent(name)
        try Data("x".utf8).write(to: url)
        return url
    }

    private var stable: URL { HelperInstaller.stableURL(appSupport: appSupport) }

    func testStableURL() {
        XCTAssertEqual(stable.path, appSupport.appendingPathComponent("macspanso/bin/macspanso-secret").path)
    }

    func testFreshInstallCreatesLink() throws {
        let t = try target("a")
        try HelperInstaller.install(bundledHelper: t, appSupport: appSupport)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: stable.path), t.path)
    }

    func testReinstallRepoints() throws {
        let a = try target("a"), b = try target("b")
        try HelperInstaller.install(bundledHelper: a, appSupport: appSupport)
        try HelperInstaller.install(bundledHelper: b, appSupport: appSupport)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: stable.path), b.path)
    }

    func testRegularFileSquatterIsReplaced() throws {
        let t = try target("a")
        try fm.createDirectory(at: stable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("squat".utf8).write(to: stable)
        try HelperInstaller.install(bundledHelper: t, appSupport: appSupport)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: stable.path), t.path)
    }

    // A translocated app (run from Downloads/a DMG without moving it) lives at a random,
    // temporary path: don't replace a working link with one that will dangle.

    func testTranslocatedAppKeepsWorkingLink() throws {
        let installed = try target("installed")
        try HelperInstaller.install(bundledHelper: installed, appSupport: appSupport)
        let translocated = URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/ABC/d/macspanso.app/Contents/MacOS/macspanso-secret")
        try HelperInstaller.installUnlessTranslocated(bundledHelper: translocated, appSupport: appSupport)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: stable.path), installed.path)
    }

    func testTranslocatedAppInstallsWhenNoWorkingLink() throws {
        let translocated = URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/ABC/d/macspanso.app/Contents/MacOS/macspanso-secret")
        try HelperInstaller.installUnlessTranslocated(bundledHelper: translocated, appSupport: appSupport)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: stable.path), translocated.path)
    }

    func testTranslocatedAppReplacesDanglingLink() throws {
        try HelperInstaller.install(bundledHelper: appSupport.appendingPathComponent("gone"), appSupport: appSupport)
        let translocated = URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/ABC/d/macspanso.app/Contents/MacOS/macspanso-secret")
        try HelperInstaller.installUnlessTranslocated(bundledHelper: translocated, appSupport: appSupport)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: stable.path), translocated.path)
    }

    func testTranslocatedAppReplacesRegularFileSquatter() throws {
        try fm.createDirectory(at: stable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("squat".utf8).write(to: stable)
        let translocated = URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/ABC/d/macspanso.app/Contents/MacOS/macspanso-secret")
        try HelperInstaller.installUnlessTranslocated(bundledHelper: translocated, appSupport: appSupport)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: stable.path), translocated.path)
    }

    func testNormalAppAlwaysRepoints() throws {
        let a = try target("a"), b = try target("b")
        try HelperInstaller.install(bundledHelper: a, appSupport: appSupport)
        try HelperInstaller.installUnlessTranslocated(bundledHelper: b, appSupport: appSupport)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: stable.path), b.path)
    }

    func testMissingTargetStillInstallsDanglingLink() throws {
        let t = appSupport.appendingPathComponent("nope")
        try HelperInstaller.install(bundledHelper: t, appSupport: appSupport)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: stable.path), t.path)
    }
}
