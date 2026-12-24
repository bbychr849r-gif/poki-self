import XCTest
@testable import Poki

@MainActor
final class HistoryAppNameLookupTests: XCTestCase {
    private func checkRetry(after status: Int?) async {
        let id = "dev.poki.lookup." + UUID().uuidString.lowercased()
        defer {
            for key in ["history.appNames", "history.appNamesMissed"] {
                var values = UserDefaults.standard.dictionary(forKey: key) ?? [:]
                values[id] = nil
                UserDefaults.standard.set(values, forKey: key)
            }
        }
        let first = await HistoryAppNames.load(id, fetch: { url in
            guard let status else { throw URLError(.notConnectedToInternet) }
            return (Data("{\"error\":\"unavailable\"}".utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        })
        XCTAssertFalse(first)
        let retried = await HistoryAppNames.load(id, fetch: { url in
            (Data("{\"resultCount\":1,\"results\":[{\"trackName\":\"Lookup Fixture\"}]}".utf8),
             HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        XCTAssertTrue(retried, "A transport or server failure must remain retryable")
        XCTAssertEqual(UserDefaults.standard.dictionary(forKey: "history.appNames")?[id] as? String, "Lookup Fixture")
    }

    func testOfflineLookupCanRetryAfterReconnecting() async { await checkRetry(after: nil) }
    func testServerFailureCanRetry() async { await checkRetry(after: 503) }

    func testConfirmedAbsenceIsRemembered() async {
        let id = "dev.poki.absent." + UUID().uuidString.lowercased()
        defer {
            var values = UserDefaults.standard.dictionary(forKey: "history.appNamesMissed") ?? [:]
            values[id] = nil
            UserDefaults.standard.set(values, forKey: "history.appNamesMissed")
        }
        let found = await HistoryAppNames.load(id, fetch: { url in
            (Data("{\"resultCount\":0,\"results\":[]}".utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        XCTAssertFalse(found)
        XCTAssertNotNil(UserDefaults.standard.dictionary(forKey: "history.appNamesMissed")?[id])
        let retry = await HistoryAppNames.load(id, fetch: { _ in
            XCTFail("A confirmed absence should use its daily cache")
            throw URLError(.badServerResponse)
        })
        XCTAssertFalse(retry)
    }
}
