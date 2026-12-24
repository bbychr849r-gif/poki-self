import Foundation
import Security
import XCTest
@testable import Poki

/// Captures a fixed list of UserDefaults keys (distinguishing absent keys from stored values)
/// and restores them verbatim on `restore()`.
struct DefaultsSnapshot {
    let defaults: UserDefaults
    private let values: [(key: String, value: Any?)]

    init(keys: [String], defaults: UserDefaults = .standard, clear: Bool = false) {
        self.defaults = defaults
        values = keys.map { key in
            let existing = defaults.object(forKey: key)
            if clear { defaults.removeObject(forKey: key) }
            return (key, existing)
        }
    }

    func restore() {
        for (key, value) in values {
            if let value {
                defaults.set(value, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
    }
}

/// Isolated UserDefaults suite with optional temporary directory and deterministic teardown.
final class IsolatedDefaultsSuite {
    let suiteName: String
    private(set) var defaults: UserDefaults
    let folder: URL?

    init(prefix: String, withFolder: Bool = false) throws {
        let id = UUID().uuidString
        suiteName = "\(prefix)-\(id)"
        UserDefaults().removePersistentDomain(forName: suiteName)
        guard let created = UserDefaults(suiteName: suiteName) else {
            throw NSError(domain: "IsolatedDefaultsSuite", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Could not create UserDefaults suite \(suiteName)",
            ])
        }
        defaults = created
        if withFolder {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("\(prefix)-\(id)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            folder = dir
        } else {
            folder = nil
        }
    }

    func resetDefaults() throws {
        defaults.removePersistentDomain(forName: suiteName)
        guard let recreated = UserDefaults(suiteName: suiteName) else {
            throw NSError(domain: "IsolatedDefaultsSuite", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Could not recreate UserDefaults suite \(suiteName)",
            ])
        }
        defaults = recreated
    }

    func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        if let folder {
            try? FileManager.default.removeItem(at: folder)
        }
    }
}

/// Shared Keychain cleanup and synthetic Codex/JWT fixture helpers for tests.
enum TestKeychain {
    static func deleteAll(in service: String) throws {
        let items = try Keychain.readAll(service: service)
        for item in items {
            try Keychain.remove(item.account, service: service)
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    static func assertCleanedUp(
        _ service: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        do {
            try deleteAll(in: service)
            let remaining = try Keychain.readAll(service: service)
            XCTAssertTrue(remaining.isEmpty, "Expected Keychain service \(service) to be clean", file: file, line: line)
        } catch {
            XCTFail("Failed to clean up Keychain service \(service): \(error)", file: file, line: line)
        }
    }

    static func addRaw(
        service: String,
        account: String,
        data: Data,
        accessible: CFString? = nil,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
        ]
        if let accessible {
            query[kSecAttrAccessible as String] = accessible
        }
        let status = SecItemAdd(query as CFDictionary, nil)
        XCTAssertEqual(status, errSecSuccess, "SecItemAdd failed with OSStatus \(status)", file: file, line: line)
    }

    static func makeJWT(payload: [String: Any], alg: String = "RS256", typ: String? = "JWT") throws -> String {
        var headerObject: [String: Any] = ["alg": alg]
        if let typ { headerObject["typ"] = typ }
        let header = try TestJSON.encodeObject(headerObject)
        let body = try TestJSON.encodeObject(payload)
        return "\(header.base64URL).\(body.base64URL).sig"
    }

    static func makeJWT(exp: Int, subject: String) throws -> String {
        try makeJWT(payload: [
            "exp": exp,
            "sub": subject,
            "https://api.openai.com/auth": [
                "chatgpt_account_id": "acct-fixture",
                "chatgpt_user_id": "user-fixture",
            ],
        ])
    }

    static func makeCodexCredentialData(
        accessToken: String,
        refreshToken: String = "ref-fixture",
        idToken: String? = nil,
        lastRefresh: String? = nil
    ) throws -> Data {
        let resolvedIDToken = try idToken ?? makeJWT(exp: 4_100_000_000, subject: "id-fixture")
        var json: [String: Any] = [
            "auth_mode": "chatgpt",
            "tokens": [
                "access_token": accessToken,
                "refresh_token": refreshToken,
                "id_token": resolvedIDToken,
            ],
        ]
        if let lastRefresh {
            json["last_refresh"] = lastRefresh
        }
        return try TestJSON.encodeObject(json)
    }
}
