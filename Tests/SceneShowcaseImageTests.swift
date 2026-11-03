import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

final class SceneShowcaseImageTests:XCTestCase {
    private func image(width:Int,height:Int,type:UTType = .png)throws->Data {
        let context=try XCTUnwrap(CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:width*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red:0.3,green:0.5,blue:0.7,alpha:1));context.fill(CGRect(x:0,y:0,width:width,height:height))
        let data=NSMutableData(),destination=try XCTUnwrap(CGImageDestinationCreateWithData(data,type.identifier as CFString,1,nil))
        CGImageDestinationAddImage(destination,try XCTUnwrap(context.makeImage()),nil);XCTAssertTrue(CGImageDestinationFinalize(destination));return data as Data
    }
    func testAllOutputSizesValidateOnlyTheirExactPNGPixels() throws {
        for preset in SceneShowcaseSize.allCases {
            let data=try image(width:preset.pixels.width,height:preset.pixels.height)
            XCTAssertNoThrow(try SceneShowcaseImage.validate(data,size:preset));XCTAssertNoThrow(try SceneShowcaseImage.validate(data))
            let other=try XCTUnwrap(SceneShowcaseSize.allCases.first { $0 != preset })
            XCTAssertThrowsError(try SceneShowcaseImage.validate(data,size:other))
        }
    }
    func testLowResolutionJPEGTruncatedAndOversizeOutputsAreRejected() throws {
        for data in [Data(),Data([137,80,78,71,13,10,26,10]),try image(width:320,height:240),try image(width:1600,height:1200,type:.jpeg),Data(repeating:0,count:SceneShowcaseImage.maximumBytes+1)] {
            XCTAssertThrowsError(try SceneShowcaseImage.validate(data))
        }
    }
    @MainActor func testCaptureSnapshotValidatesAssetsAndRejectsChangedSceneScanModelOrFurniture() throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
        for mutation in 0..<4 {
            let source=root.appendingPathComponent("room\(mutation)");_=try ManualRoomDefinition(name:"客厅").buildDraft(in:source)
            let scene=SceneStore(directory:source),model=try XCTUnwrap(scene.modelURL)
            let draft=try FurnitureAdditionDraft.prepare(scene:scene.document,recipe:.init(kind:.chair,palette:.warmNeutral,dimensions:[0.5,0.9,0.5]),title:"椅",position:[0,0,0],heading:0,stagingParent:root)
            defer { draft.discard() }
            let wall=try XCTUnwrap(scene.document.catalog?.objects.first { $0.kind == .wall })
            let displayed=SceneAppearanceLayer(sceneID:scene.document.id,scanDigest:try XCTUnwrap(scene.document.assets?.scan),overrides:[.init(objectID:wall.id,tintHex:"#D4B790")])
            // A display-only photo palette must not replace the immutable source document.
            let snapshot=SceneShowcaseRoom(document:scene.document,modelURL:model,furniture:[draft.renderItem],displayAppearance:displayed);XCTAssertNoThrow(try snapshot.validate())
            switch mutation {
            case 0:
                var next=scene.document;next.points=[BindingPoint(control:.init(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID()),x:0,y:1,z:0)]
                XCTAssertTrue(scene.commit(next))
            case 1:var data=try Data(contentsOf:model);data.append(0);try data.write(to:model)
            case 2:let scan=source.appendingPathComponent(scene.document.modelFile+".json");var data=try Data(contentsOf:scan);data.append(0x20);try data.write(to:scan)
            default:var data=try Data(contentsOf:draft.url);data.append(0);try data.write(to:draft.url)
            }
            XCTAssertThrowsError(try snapshot.validate())
        }
    }
}
