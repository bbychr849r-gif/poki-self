import SwiftUI
import UIKit
import XCTest
@testable import Poki

@MainActor
final class TransferLayoutEvidenceTests: XCTestCase {
    func testLongChangeInstructionsRemainReadableAtAccessibilitySizes() {
        func height(_ change: String) -> CGFloat {
            let legs = [
                ResultCardLeg(number: "G1", from: "A", to: "B", arrive: "11:00", seats: []),
                ResultCardLeg(number: "G2", from: "B", to: "C", depart: "11:40", wait: "40 min", change: change, seats: [])
            ]
            let host = UIHostingController(rootView: ResultCardChanges(legs: legs, warning: RailwayTransfers.change)
                .environment(\.dynamicTypeSize, .accessibility5))
            return host.sizeThatFits(in: CGSize(width: 315, height: CGFloat.greatestFiniteMagnitude)).height
        }
        XCTAssertGreaterThan(height("Leave the station and walk to the other terminal before boarding the connecting train."),
                             height("Change trains") + 20,
                             "Long transfer instructions must wrap instead of being truncated")
    }

    func testRenderSupportedTransferLayoutSizes() throws {
        let object: [String: Any] = ["app": "cn.12306.rails12306", "kind": RailwayTransfers.kind,
            "recommended": "a", "primary": ["label": "查看", "say": "打开 {title}"],
            "items": [["id": "a", "title": "G1234 → G5678", "duration": "全程5小时42分", "price": "¥1568",
                "legs": [
                    ["number": "G1234", "from": "上海虹桥", "to": "武汉站", "depart": "08:30", "arrive": "11:00", "seats": [["name": "二等座", "left": "有"], ["name": "一等座", "left": "12张"]]],
                    ["number": "G5678", "from": "武汉站", "to": "长沙南", "depart": "11:40", "arrive": "14:12", "wait": "40分钟", "change": "需出站换乘", "seats": [["name": "二等座", "left": "有"], ["name": "商务座", "left": "3张"]]]
                ]]]]
        let card = try JSONDecoder().decode(ResultCard.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(card.problem)
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("transfer-layout-evidence")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for size in [DynamicTypeSize.large, .accessibility2, .accessibility5] {
            for scheme in [ColorScheme.light, .dark] {
                let view = ResultCardView(entry: UUID(), card: card, chosen: nil, actions: nil)
                    .frame(width: 343)
                    .environment(\.dynamicTypeSize, size)
                    .environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let image = try XCTUnwrap(renderer.uiImage)
                let data = try XCTUnwrap(image.pngData())
                try data.write(to: folder.appendingPathComponent("\(size)-\(scheme).png"))
                XCTAssertGreaterThan(image.size.height, 0)
            }
        }
    }
}
