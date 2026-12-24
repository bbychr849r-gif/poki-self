import CryptoKit
import PokiCore
import SwiftUI
import UIKit
import XCTest
@testable import Poki

/// Regression check using only pre-fix public types/initializers so it compiles verbatim and fails
/// on the unpatched baseline (`77254611`), while passing after moving launch heavy work off main.
@MainActor
final class LaunchWatchdogBaselineTests: XCTestCase {
    private var ddiBackup: URL?
    private var seededDDI: URL?

    override func tearDown() async throws {
        try restoreDiskImageFixture()
    }

    private func restoreDiskImageFixture() throws {
        if let ddi = seededDDI {
            if FileManager.default.fileExists(atPath: ddi.path) {
                try FileManager.default.removeItem(at: ddi)
            }
            if let ddiBackup {
                try FileManager.default.moveItem(at: ddiBackup, to: ddi)
                self.ddiBackup = nil
            }
            seededDDI = nil
        }
    }

    func testDiskImageFixtureRestoresBothAbsentAndExistingDirectories() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let ddi = root.appendingPathComponent("ddi")
        defer { try? restoreDiskImageFixture() }

        try seedDiskImageFixture(imageBytesCount: 16, at: ddi)
        try restoreDiskImageFixture()
        XCTAssertFalse(FileManager.default.fileExists(atPath: ddi.path), "A previously absent directory must stay absent")

        try FileManager.default.createDirectory(at: ddi, withIntermediateDirectories: true)
        let original = Data("original disk image fixture".utf8)
        try original.write(to: ddi.appendingPathComponent("sentinel"))
        try seedDiskImageFixture(imageBytesCount: 16, at: ddi)
        try restoreDiskImageFixture()
        XCTAssertEqual(try Data(contentsOf: ddi.appendingPathComponent("sentinel")), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: ddi.path), ["sentinel"])
    }

    private func seedDiskImageFixture(imageBytesCount: Int = 80 * 1024 * 1024, at ddi: URL = AppFiles.ddiDirectory) throws {
        if FileManager.default.fileExists(atPath: ddi.path) {
            let backup = FileManager.default.temporaryDirectory.appendingPathComponent("ddi-baseline-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.moveItem(at: ddi, to: backup)
            ddiBackup = backup
        }
        seededDDI = ddi
        try FileManager.default.createDirectory(at: ddi, withIntermediateDirectories: true)
        let payloads: [(key: String, path: String, data: Data)] = [
            ("Cryptex1,GenericDmg", "Image.dmg", Data(repeating: 0x5A, count: imageBytesCount)),
            ("Cryptex1,GenericTrustCache", "Image.dmg.trustcache", Data("trustcache".utf8)),
            ("Cryptex1,CryptexInfoPlist", "Image.dmg.cryptex_info", Data("cryptex".utf8)),
            ("Cryptex1,GenericVolume", "Image.dmg.root_hash", Data("roothash".utf8)),
        ]
        var manifestEntries: [String: Any] = [:]
        for payload in payloads {
            try payload.data.write(to: ddi.appendingPathComponent(payload.path))
            manifestEntries[payload.key] = [
                "Digest": Data(SHA384.hash(data: payload.data)),
                "Info": ["Path": payload.path],
            ]
        }
        let manifest: [String: Any] = [
            "ProductBuildVersion": "99Z999",
            "BuildIdentities": [["Manifest": manifestEntries]],
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: manifest, format: .xml, options: 0)
        try plistData.write(to: ddi.appendingPathComponent("BuildManifest.plist"))
    }

    func testDiskImageAndAppModelInitDoNotVerifySynchronouslyOnMainThread() throws {
        try seedDiskImageFixture()

        let t0 = ContinuousClock.now
        let diskImage = DiskImageStore()
        let model = AppModel(launcher: FakeLauncher(), pairer: FakePairing(), automation: FakeAutomation())
        let chat = ChatModel(app: model)
        let elapsed = ContinuousClock.now - t0
        defer { model.stopSession(); _ = chat }

        XCTAssertEqual(diskImage.state, .missing, "DiskImageStore.init must not synchronously SHA-384 verify 80 MB DDI on the main thread")
        XCTAssertEqual(model.diskImage.state, .missing, "AppModel.init must keep DDI verification off the launch main thread")
        XCTAssertLessThan(elapsed, .milliseconds(150), "AppModel + DiskImageStore init with 80 MB DDI must return immediately (took \(elapsed))")
    }
}
