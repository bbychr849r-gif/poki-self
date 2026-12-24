import RealityKit
import XCTest
@testable import Poki

@MainActor
final class BearWardrobeTests: XCTestCase {
    func testEveryNumberedOutfitLoadsBothPiecesAndAllThumbnails() async throws {
        let wardrobe = BearWardrobe.shared
        XCTAssertEqual(BearOutfit.allCases.map(\.rawValue), Array(1...22))
        var pieces: Set<String> = []
        var thumbnails: Set<String> = ["BearOutfit-bare"]
        for outfit in BearOutfit.allCases {
            XCTAssertEqual(outfit.thumbnail, String(format: "BearOutfit-%02d", outfit.rawValue))
            thumbnails.insert(outfit.thumbnail)
            for slot in BearOutfitSlot.allCases {
                let name = outfit.piece(slot).asset
                XCTAssertTrue(pieces.insert(name).inserted, "Repeated piece: \(name)")
                let model = await wardrobe.load(outfit, for: slot)
                XCTAssertNotNil(model, "Could not load BearOutfit-\(name).usdz")
                thumbnails.insert("BearOutfit-\(name)")
            }
        }
        XCTAssertEqual(pieces.count, 44)
        XCTAssertEqual(thumbnails.count, 67)
        for name in thumbnails {
            let image = try XCTUnwrap(wardrobe.thumbnail(name)?.cgImage, name)
            XCTAssertGreaterThan(image.width, 0, name)
            XCTAssertGreaterThan(image.height, 0, name)
        }
    }

    func testNewClothesLoadSeparateLeftAndRightSleeveShapes() async throws {
        func shapeNames(in entity: Entity) -> Set<String> {
            var names = Set<String>()
            if let model = entity as? ModelEntity, let mesh = model.model?.mesh {
                let weights = BlendShapeWeightsComponent(weightsMapping: .init(meshResource: mesh))
                for group in weights.weightSet { names.formUnion(group.weightNames) }
            }
            for child in entity.children { names.formUnion(shapeNames(in: child)) }
            return names
        }

        for outfit in BearOutfit.allCases where (13...22).contains(outfit.id) {
            let loaded = await BearWardrobe.shared.load(outfit, for: .clothes)
            let names = shapeNames(in: try XCTUnwrap(loaded))
            let fittings: Set<String> = ["TuckedSleeve_L", "TurningSleeve_L", "WaveSleeve_L",
                                         "TuckedSleeve_R", "TurningSleeve_R", "WaveSleeve_R"]
            XCTAssertTrue(fittings.isSubset(of: names),
                          "Missing independent sleeve fittings in \(outfit): \(names.sorted())")
        }
    }

    func testStillIdleIgnoresStageLaunchFrame() throws {
        let defaults = UserDefaults.standard
        let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        var stageArguments = arguments
        stageArguments["pokiBearFrame"] = "42"
        defaults.setVolatileDomain(stageArguments, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain) }

        let clips = try BearClips(json: Data("""
        {"fps":30,"clips":{"idle":[95,105],"wave":[20,94],"blink":[5,12]}}
        """.utf8))
        XCTAssertEqual(clips.time(.idle, after: 0) * clips.fps, 95, accuracy: 0.0001)
    }

    func testOldSavePreservesMixedPiecesAndClothesColorsAcrossAHeadwearEdit() throws {
        let suite = "WardrobeTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let archive = #"{"selection":{"headwear":7,"clothes":4},"colors":[4,{"primary":1193046,"accent":11259375}]}"#
        defaults.set(Data(archive.utf8), forKey: BearWardrobe.defaultsKey)
        let wardrobe = BearWardrobe(defaults: defaults)
        let clothes = BearOutfitColors(primary: 0x123456, accent: 0xABCDEF)
        XCTAssertEqual(wardrobe.selection.headwear, .king)
        XCTAssertEqual(wardrobe.selection.clothes, .scholar)
        XCTAssertEqual(wardrobe.wornColors.clothes, clothes)
        XCTAssertEqual(wardrobe.wornColors.headwear, BearOutfitColors())
        let edit = BearOutfitColors(primary: 0x112233)
        wardrobe[colors: .headwear] = edit
        let reopened = BearWardrobe(defaults: defaults)
        XCTAssertEqual(reopened.selection, wardrobe.selection)
        XCTAssertEqual(reopened.wornColors.clothes, clothes)
        XCTAssertEqual(reopened.wornColors.headwear, edit)
    }

    func testHeadwearPaletteMatchesItsEditableMaterials() async throws {
        // These two original meshes per hat are the user-editable fabric or frame and trim.
        let legacy: [Int: (String, String)] = [
            1: ("01_p", "01_t"), 2: ("02_shell", "02_ring"), 3: ("03_p", "03_t"),
            5: ("05_p", "05_a"), 6: ("06_p", "06_a"), 7: ("07_p", "07_a"),
            8: ("08_p", "08_a"), 9: ("09_p", "09_a"), 10: ("10_frame", "10_a"),
            11: ("11_p", "11_gog"), 12: ("12_p", "12_a"),
        ]
        for outfit in BearOutfit.allCases {
            let template = await BearWardrobe.shared.load(outfit, for: .headwear)
            let root = try XCTUnwrap(template, outfit.piece(.headwear).asset)
            let palette = BearDressing.originalHeadwearColors(in: root)
            let pair = legacy[outfit.id]
            var expected: [BearOutfitColorChannel: [UIColor]] = [:]
            func visit(_ entity: Entity) {
                if let model = entity as? ModelEntity, let component = model.model {
                    for mesh in component.mesh.contents.models {
                        let channel: BearOutfitColorChannel
                        if mesh.id.hasPrefix("Primary_") || pair.map({ mesh.id == "Fixed_N_" + $0.0 }) == true {
                            channel = .primary
                        } else if mesh.id.hasPrefix("Accent_") || pair.map({ mesh.id == "Fixed_N_" + $0.1 }) == true {
                            channel = .accent
                        } else { continue }
                        for part in mesh.parts {
                            if let mat = component.materials[part.materialIndex] as? PhysicallyBasedMaterial {
                                expected[channel, default: []].append(mat.baseColor.tint)
                            }
                        }
                    }
                }
                entity.children.forEach(visit)
            }
            visit(root)
            if outfit == .scholar {
                XCTAssertTrue(palette.isEmpty, "Round Glasses keep their original frame and lenses")
            } else {
                for channel in BearOutfitColorChannel.allCases {
                    let tint = try XCTUnwrap(palette[channel], "\(outfit) \(channel)")
                    XCTAssertTrue(expected[channel]?.contains(tint) == true, "\(outfit) \(channel)")
                }
            }
        }
    }
}
