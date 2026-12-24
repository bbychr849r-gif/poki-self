import XCTest
@testable import Poki

@MainActor
final class SettingsVaultTests: XCTestCase {
    func testLaunchOnlyRewritesTheBackupWhenSettingsDiffer() throws {
        let defaults = UserDefaults.standard
        let key = "chat.vaultTest"
        let account = "settings.v1"
        let original = defaults.object(forKey: key)
        let backup = try Keychain.read(account)
        defer {
            defaults.set(original, forKey: key)
            if let backup { try? Keychain.write(backup, account: account) }
            else { Keychain.delete(account) }
        }

        defaults.set("kept", forKey: key)
        SettingsVault.save()
        let saved = try XCTUnwrap(Keychain.read(account))
        let values = try PropertyListSerialization.propertyList(from: saved, format: nil)
        let xml = try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0)
        try Keychain.write(xml, account: account)

        SettingsVault.restore()
        SettingsVault.watch()
        XCTAssertEqual(try Keychain.read(account), xml, "An unchanged backup should keep its original bytes")

        defaults.set("changed", forKey: key)
        SettingsVault.restore()
        SettingsVault.watch()
        let changed = try XCTUnwrap(Keychain.read(account))
        let updated = try PropertyListSerialization.propertyList(from: changed, format: nil) as? [String: Any]
        XCTAssertEqual(updated?[key] as? String, "changed")
    }
}
