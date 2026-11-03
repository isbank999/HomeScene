import XCTest
import Metal
import RealityKit
import CoreGraphics

final class ToonMaterialTests:XCTestCase {
    @MainActor private func assertSameTexture(_ actual:TextureResource?,_ expected:TextureResource,file:StaticString=#filePath,line:UInt=#line)throws {
        let actual=try XCTUnwrap(actual,file:file,line:line)
        if #available(macOS 15,iOS 18,macCatalyst 18,*) {
            // RealityKit may return distinct Swift wrappers for the same underlying asset.
            XCTAssertEqual(actual,expected,file:file,line:line)
        } else {
            XCTAssertEqual(actual.width,expected.width,file:file,line:line)
            XCTAssertEqual(actual.height,expected.height,file:file,line:line)
            XCTAssertEqual(actual.semantic,expected.semantic,file:file,line:line)
        }
    }
    @MainActor func testStandardOpaqueEligibilityAndSpecialMaterialsRemainUnchanged() throws {
        var opaque=PhysicallyBasedMaterial();opaque.baseColor.tint = .blue
        XCTAssertTrue(SceneToonMaterials.isEligible(opaque))
        var transparent=opaque;transparent.blending = .transparent(opacity:.init(floatLiteral:0.4))
        var masked=opaque;masked.opacityThreshold=0.5
        var alphaTint=opaque;alphaTint.baseColor.tint = .init(red:0,green:0,blue:1,alpha:0.4)
        var emissive=opaque;emissive.emissiveColor = .init(color:.red);emissive.emissiveIntensity=1
        let unlit=UnlitMaterial(color:.blue),occlusion=OcclusionMaterial()
        for original:any Material in [transparent,masked,alphaTint,emissive,unlit,occlusion] {
            XCTAssertFalse(SceneToonMaterials.isEligible(original))
            let result=SceneToonMaterials.convert(original)
            XCTAssertFalse(result.converted)
            XCTAssertFalse(SceneToonMaterials.isConverted(result.material))
            XCTAssertEqual(String(describing:type(of:result.material)),String(describing:type(of:original)))
        }
        var simple=SimpleMaterial(color:.blue,isMetallic:false)
        XCTAssertTrue(SceneToonMaterials.isEligible(simple))
        simple.color.tint = .init(red:0,green:0,blue:1,alpha:0.5)
        XCTAssertFalse(SceneToonMaterials.isEligible(simple))
        XCTAssertNil(SceneToonMaterials.outlineMaterials(for:[opaque,transparent]))
    }

    @MainActor func testShaderBundleMaterialCopiesPreserveTextureTintUVAndCulling() throws {
        let device=try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let library=try device.makeDefaultLibrary(bundle:Bundle(for:ToonMaterialTests.self))
        XCTAssertEqual(Set(SceneToonMaterials.shaderFunctionNames).count,4)
        for name in SceneToonMaterials.shaderFunctionNames { XCTAssertTrue(library.functionNames.contains(name),name) }
        XCTAssertNil(SceneToonMaterials.diagnosticMessage)
        let context=try XCTUnwrap(CGContext(data:nil,width:2,height:2,bitsPerComponent:8,bytesPerRow:8,
                                           space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red:0.2,green:0.5,blue:0.8,alpha:1));context.fill(CGRect(x:0,y:0,width:2,height:2))
        let texture=try TextureResource.generate(from:try XCTUnwrap(context.makeImage()),options:.init(semantic:.color))
        var original=PhysicallyBasedMaterial()
        original.baseColor = .init(tint:.init(red:0.75,green:0.4,blue:0.2,alpha:1),texture:.init(texture))
        original.textureCoordinateTransform = .init(offset:[0.2,0.3],scale:[2,0.5],rotation:0.2)
        original.faceCulling = .none
        let beforeTint=original.baseColor.tint
        let result=SceneToonMaterials.convert(original)
        XCTAssertTrue(result.converted)
        var custom=try XCTUnwrap(result.material as? CustomMaterial)
        XCTAssertEqual(custom.lightingModel,.unlit)
        XCTAssertTrue(SceneToonMaterials.isConverted(custom));XCTAssertFalse(SceneToonMaterials.isOutline(custom))
        XCTAssertEqual(custom.baseColor.tint,beforeTint)
        try assertSameTexture(custom.baseColor.texture?.resource,texture)
        XCTAssertEqual(custom.textureCoordinateTransform.offset,original.textureCoordinateTransform.offset)
        XCTAssertEqual(custom.textureCoordinateTransform.scale,original.textureCoordinateTransform.scale)
        XCTAssertEqual(custom.textureCoordinateTransform.rotation,original.textureCoordinateTransform.rotation)
        if case .none=custom.faceCulling {} else { XCTFail("Source face culling was changed") }
        XCTAssertEqual(custom.custom.value.x,1)
        // Applying conversion to an already converted value is a stable no-op.
        let again=SceneToonMaterials.convert(custom)
        XCTAssertFalse(again.converted);XCTAssertTrue(SceneToonMaterials.isConverted(again.material))
        custom.baseColor.tint = .red
        XCTAssertEqual(original.baseColor.tint,beforeTint)
        try assertSameTexture(original.baseColor.texture?.resource,texture)
        let outlines=try XCTUnwrap(SceneToonMaterials.outlineMaterials(for:[result.material]))
        XCTAssertEqual(outlines.count,1)
        let hull=try XCTUnwrap(outlines[0] as? CustomMaterial)
        XCTAssertTrue(SceneToonMaterials.isOutline(hull));XCTAssertEqual(hull.lightingModel,.unlit)
        if case .front=hull.faceCulling {} else { XCTFail("Inverted hull must cull front faces") }
        XCTAssertNil(SceneToonMaterials.outlineMaterials(for:[result.material,UnlitMaterial(color:.blue)]))
    }

    @MainActor func testTexturedSimpleAndEmissiveTextureArePreserved() throws {
        let context=try XCTUnwrap(CGContext(data:nil,width:1,height:1,bitsPerComponent:8,bytesPerRow:4,
                                           space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red:1,green:1,blue:1,alpha:0.5));context.fill(CGRect(x:0,y:0,width:1,height:1))
        let texture=try TextureResource.generate(from:try XCTUnwrap(context.makeImage()),options:.init(semantic:.color))
        var simple=SimpleMaterial(color:.white,isMetallic:false);simple.color.texture = .init(texture)
        XCTAssertFalse(SceneToonMaterials.isEligible(simple));XCTAssertFalse(SceneToonMaterials.convert(simple).converted)
        var emissive=PhysicallyBasedMaterial();emissive.emissiveColor = .init(texture:.init(texture))
        XCTAssertFalse(SceneToonMaterials.isEligible(emissive));XCTAssertFalse(SceneToonMaterials.convert(emissive).converted)
        let untextured=SimpleMaterial(color:.blue,isMetallic:false),beforeTint=untextured.color.tint
        let result=SceneToonMaterials.convert(untextured)
        XCTAssertTrue(result.converted)
        let custom=try XCTUnwrap(result.material as? CustomMaterial)
        XCTAssertEqual(custom.custom.value.x,0);XCTAssertEqual(untextured.color.tint,beforeTint)
    }
    @MainActor func testDayUsesSoftStudioWithoutChangingReferenceTintOrNeutralMaterials() throws {
        var original=PhysicallyBasedMaterial();original.baseColor.tint = .init(red:0.18,green:0.35,blue:0.24,alpha:1)
        let tint=original.baseColor.tint
        let neutral=try XCTUnwrap(SceneStyleMaterials.apply(.toonShaded,to:[original])[0] as? CustomMaterial)
        let day=try XCTUnwrap(SceneStyleMaterials.apply(.toonShaded,to:[original],lighting:.day)[0] as? CustomMaterial)
        let night=try XCTUnwrap(SceneStyleMaterials.apply(.toonShaded,to:[original],lighting:.night)[0] as? CustomMaterial)
        XCTAssertEqual(neutral.custom.value.y,0);XCTAssertEqual(day.custom.value.y,1);XCTAssertEqual(night.custom.value.y,0)
        XCTAssertEqual(neutral.baseColor.tint,tint)
        let actual=try XCTUnwrap(day.baseColor.tint.usingColorSpace(.sRGB)),expected=try XCTUnwrap(ScenePresentationLighting.day.tint(tint).usingColorSpace(.sRGB))
        XCTAssertEqual(actual.redComponent,expected.redComponent,accuracy:0.0001)
        XCTAssertEqual(actual.greenComponent,expected.greenComponent,accuracy:0.0001)
        XCTAssertEqual(actual.blueComponent,expected.blueComponent,accuracy:0.0001)
        XCTAssertEqual(original.baseColor.tint,tint);XCTAssertTrue(SceneToonMaterials.isConverted(day))
        XCTAssertFalse(SceneToonMaterials.convert(day,softLighting:true).converted)
    }
}
