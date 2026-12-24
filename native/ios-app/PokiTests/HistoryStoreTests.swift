import Foundation
import XCTest
import SwiftUI
import UIKit
@testable import Poki

/// Use a disposable database, never the owner's shared Screen History store.
final class HistoryStoreTests: XCTestCase {
    private var folder: URL!
    private var store: HistoryStore!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        store = HistoryStore(folder: folder)
    }

    override func tearDown() async throws {
        store.close()
        // Wait for the serial queue to close the database without opening it again.
        _ = await store.summaryGeneration()
        store = nil
        try FileManager.default.removeItem(at: folder)
    }

    func testSummaryWithoutReadsCanStillBeCleared() async {
        let start = Date()
        store.add(at: start, app: "com.example.fixture", title: "Fixture", text: "Synthetic read")
        let generation = await store.summaryGeneration()
        let kept = await store.keep(BacktapeNote(title: "Fixture", body: "Synthetic summary"), start: start, generation: generation)
        XCTAssertTrue(kept)
        store.tidy(processes: ["com.example.fixture"], web: [], browser: "")
        let size = await store.size()
        XCTAssertEqual(size.entries, 0)
        XCTAssertTrue(size.hasContent, "Clear History must remain available for a retained summary")
        await store.deleteEverything()
        let cleared = await store.size()
        XCTAssertFalse(cleared.hasContent)
        let summary = await store.note(start: start)
        XCTAssertNil(summary)
    }

    func testObservingRecordWithoutReadsCanStillBeCleared() async {
        store.note("fixture", "Synthetic record")
        let size = await store.size()
        XCTAssertEqual(size.entries, 0)
        XCTAssertTrue(size.hasContent, "Clear History also removes the observing record")
        await store.deleteEverything()
        let cleared = await store.size()
        XCTAssertFalse(cleared.hasContent)
        let records = await store.records()
        XCTAssertTrue(records.isEmpty)
    }

    @MainActor
    func testRenderSettingsWithOnlySummary() async throws {
        let start = Date()
        let generation = await store.summaryGeneration()
        let kept = await store.keep(BacktapeNote(title: "Fixture", body: "Synthetic summary"), start: start, generation: generation)
        XCTAssertTrue(kept)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let host = UIHostingController(rootView: NavigationStack { ScreenHistorySettingsView(store: store).settingsPage() })
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
            let window = UIWindow(windowScene: scene)
            window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
            window.overrideUserInterfaceStyle = style
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            // Let the view's asynchronous storage snapshot and the system List layout settle.
            try await Task.sleep(for: .milliseconds(300))
            host.view.layoutIfNeeded()
            func scrollViews(_ view: UIView) -> [UIScrollView] {
                (view as? UIScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
            }
            let scroll = try XCTUnwrap(scrollViews(host.view).first)
            // List refines its estimated content height as the last sections become visible.
            for _ in 0..<3 {
                scroll.setContentOffset(CGPoint(x: 0, y: max(-scroll.adjustedContentInset.top,
                    scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom)), animated: false)
                try await Task.sleep(for: .milliseconds(200))
            }
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
            }
            let attachment = XCTAttachment(image: image)
            attachment.name = "history-clear-summary-" + (style == .light ? "light" : "dark")
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    func testEmptyStoreAndReadCount() async {
        let empty = await store.size()
        XCTAssertEqual(empty.entries, 0)
        XCTAssertFalse(empty.hasContent)
        store.add(at: Date(), app: "com.example.fixture", title: "Fixture", text: "Synthetic read")
        let size = await store.size()
        XCTAssertEqual(size.entries, 1)
        XCTAssertTrue(size.hasContent)
    }
}
