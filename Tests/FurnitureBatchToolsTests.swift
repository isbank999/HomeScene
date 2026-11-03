import XCTest
import RealityKit
import CoreGraphics
import ImageIO

final class FurnitureBatchToolsTests:XCTestCase {
    let bounds=FurnitureModelBounds(min:[-1,-1,-1],max:[1,1,1])
    func testLocalFieldSupportAndJacobianMatchFiniteDifference() throws {
        let stroke=FurnitureLocalDeformation(center:[0.5,0.5,0.5],radiusRatio:0.3,axis:1,strength:0.2)
        let center=stroke.field(at:.zero,bounds:bounds)
        XCTAssertEqual(center.offset.y,0.12,accuracy:1e-10)
        XCTAssertEqual(stroke.field(at:[0.6,0,0],bounds:bounds).offset,.zero)
        XCTAssertEqual(stroke.field(at:[0.8,0,0],bounds:bounds).offset,.zero)
        let point=SIMD3<Double>(0.2,0.15,-0.1),field=stroke.field(at:point,bounds:bounds),epsilon=1e-6
        for axis in 0..<3 {
            var step=SIMD3<Double>.zero;step[axis]=epsilon
            let next=point+step+stroke.field(at:point+step,bounds:bounds).offset
            let derivative=(next-point-field.offset)/epsilon
            XCTAssertLessThan(simd_length(derivative-field.jacobian[axis]),0.0001)
        }
        XCTAssertGreaterThan(simd_determinant(field.jacobian),0.5)
    }
    func testLocalDeformationTransformsNodeVectorsKeepsUVAndOutside() throws {
        func vertex(_ point:SIMD3<Double>)->FurnitureMeshVertex { .init(position:SIMD3<Float>(point/2),reference:point,normal:[0,1,0],tangent:[1,0,0],bitangent:[0,0,1],uv:[0.3,0.7]) }
        let part=FurnitureMeshPartData(node:0,material:0,vertices:[vertex([0,0,0]),vertex([0.2,0,0]),vertex([0,0,0.8])],indices:[0,2,1],localFromReference:matrix_identity_double3x3*0.5)
        let stroke=FurnitureLocalDeformation(radiusRatio:0.3,axis:1,strength:0.2)
        let result=try FurnitureLocalDeformer.process([part],bounds:bounds,strokes:[stroke],check:{})
        let vertices=result.parts[0].vertices
        XCTAssertEqual(vertices[0].position.y,0.06,accuracy:0.000001)
        XCTAssertEqual(vertices[2].position,part.vertices[2].position)
        XCTAssertEqual(vertices[1].uv,part.vertices[1].uv)
        XCTAssertEqual(simd_dot(vertices[1].normal!,vertices[1].tangent!),0,accuracy:0.0001)
        XCTAssertEqual(result.report.affectedVertices,2);XCTAssertEqual(result.parts[0].indices,part.indices)
        let again=try FurnitureLocalDeformer.process([part],bounds:bounds,strokes:[stroke],check:{})
        XCTAssertEqual(again.parts[0].vertices[0].position,vertices[0].position)
        XCTAssertEqual(part.vertices[0].position,.zero)
        XCTAssertThrowsError(try FurnitureLocalDeformer.process([part],bounds:bounds,strokes:[stroke],check:{ throw CancellationError() }))
    }
    func testLocalLimitsLegacyAndHistory() throws {
        var brush=FurnitureLocalDeformation();brush.center=[0,0];XCTAssertFalse(brush.isValid)
        brush=FurnitureLocalDeformation(strength:0.21);XCTAssertFalse(brush.isValid)
        var options=FurnitureMeshCleanup();options.localDeformations=Array(repeating:FurnitureLocalDeformation(),count:9);XCTAssertFalse(options.isValid)
        let legacy=Data("{\"lower\":[0,0,0],\"upper\":[1,1,1],\"minimumIslandAreaRatio\":0}".utf8)
        XCTAssertNil(try JSONDecoder().decode(FurnitureMeshCleanup.self,from:legacy).localDeformations)
        var pose=FurniturePlacement(objectID:UUID(),modelID:UUID(),sourceScanDigest:String(repeating:"a",count:64),x:0,y:0,z:0,heading:0,scale:1)
        var history=FurniturePlacementDraft(pose);pose.surfaceColor=FurnitureSurfaceColor(hex:"#AABBCC");pose.meshCleanup=FurnitureMeshCleanup(localDeformations:[FurnitureLocalDeformation()]);history.set(pose)
        history.undo();XCTAssertNil(history.value.surfaceColor);history.redo();XCTAssertEqual(history.value,pose)
        pose.surfaceColor=FurnitureSurfaceColor(hex:"#oops");history.set(pose);XCTAssertNotEqual(history.value,pose)
    }
    private func imageData() throws->Data {
        let rgba:[UInt8]=[255,0,0,255,0,0,255,255,0,255,0,255,255,255,255,255]
        let provider=try XCTUnwrap(CGDataProvider(data:Data(rgba) as CFData)),space=try XCTUnwrap(CGColorSpace(name:CGColorSpace.sRGB))
        let cg=try XCTUnwrap(CGImage(width:2,height:2,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:8,space:space,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue),provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent))
        let data=NSMutableData(),target=try XCTUnwrap(CGImageDestinationCreateWithData(data,"public.png" as CFString,1,nil));CGImageDestinationAddImage(target,cg,nil);XCTAssertTrue(CGImageDestinationFinalize(target));return data as Data
    }
    func testReferenceRasterRotationSamplesSameDisplayedPixelsAndRejectsInvalidInput() throws {
        let data=try imageData(),base=try ReferenceColorRaster(data:data)
        XCTAssertEqual(base.width,2);XCTAssertEqual(base.height,2)
        // A tiny raster's median window covers all pixels. Validate rotated bytes independently.
        for angle in [90,180,270] {
            let rotated=try ReferenceColorRaster(data:data,rotation:angle)
            for y in 0..<2 { for x in 0..<2 {
                let dx=angle==90 ? 1-y : angle==180 ? 1-x : y
                let dy=angle==90 ? x : angle==180 ? 1-y : 1-x
                XCTAssertEqual(Array(rotated.rgba[((dy*2+dx)*4)..<((dy*2+dx)*4+4)]),Array(base.rgba[((y*2+x)*4)..<((y*2+x)*4+4)]))
            } }
            XCTAssertNotNil(rotated.cgImage);XCTAssertNotNil(rotated.sample(x:0.5,y:0.5))
        }
        XCTAssertNil(base.sample(x:.nan,y:0));XCTAssertNil(base.sample(x:1.01,y:0))
        XCTAssertThrowsError(try ReferenceColorRaster(data:Data([1,2])))
        XCTAssertThrowsError(try ReferenceColorRaster(data:data,rotation:45))
    }
    @MainActor func testSurfaceColorAndFlatStylePreserveTextureTemplateAndSpecialMaterials() throws {
        let data=try imageData(),raster=try ReferenceColorRaster(data:data)
        let texture=try TextureResource.generate(from:try XCTUnwrap(raster.cgImage),options:.init(semantic:.color))
        var material=PhysicallyBasedMaterial();material.baseColor = .init(tint:.white,texture:.init(texture))
        let template=ModelEntity(mesh:.generateBox(size:1),materials:[material]),clone=template.clone(recursive:true)
        FurnitureSurfaceMaterials.apply(.init(hex:"#123456"),to:clone)
        let tinted=try XCTUnwrap(clone.components[ModelComponent.self]?.materials[0] as? PhysicallyBasedMaterial)
        if #available(macOS 15,*) { XCTAssertEqual(tinted.baseColor.texture?.resource,texture) }
        XCTAssertNotEqual(tinted.baseColor.tint,material.baseColor.tint)
        XCTAssertEqual((template.model!.materials[0] as! PhysicallyBasedMaterial).baseColor.tint,material.baseColor.tint)
        let flat=try XCTUnwrap(SceneStyleMaterials.apply(.flatCartoon,to:[tinted])[0] as? UnlitMaterial)
        if #available(macOS 15,*) { XCTAssertEqual(flat.color.texture?.resource,texture) }
        var transparent=material;transparent.blending = .transparent(opacity:.init(floatLiteral:0.4))
        XCTAssertTrue(SceneStyleMaterials.apply(.flatCartoon,to:[transparent])[0] is PhysicallyBasedMaterial)
        XCTAssertTrue(SceneStyleMaterials.apply(.original,to:[tinted])[0] is PhysicallyBasedMaterial)
    }
    func testReferenceMedianRejectsHighlightAndTransparentNeighborhood() throws {
        func raster(alpha:UInt8) throws->ReferenceColorRaster {
            var bytes=[UInt8]()
            for i in 0..<1024 { bytes += i==528 ? [255,255,255,alpha] : [120,80,40,alpha] }
            let provider=try XCTUnwrap(CGDataProvider(data:Data(bytes) as CFData)),space=try XCTUnwrap(CGColorSpace(name:CGColorSpace.sRGB))
            let image=try XCTUnwrap(CGImage(width:32,height:32,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:128,space:space,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.last.rawValue),provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent))
            let data=NSMutableData(),target=try XCTUnwrap(CGImageDestinationCreateWithData(data,"public.png" as CFString,1,nil));CGImageDestinationAddImage(target,image,nil);XCTAssertTrue(CGImageDestinationFinalize(target))
            return try ReferenceColorRaster(data:data as Data)
        }
        let opaque=try raster(alpha:255)
        XCTAssertEqual(opaque.sample(x:0.5,y:0.5),"#785028")
        XCTAssertEqual(opaque.sample(x:0,y:0),"#785028")
        XCTAssertEqual(opaque.sample(x:1,y:1),"#785028")
        XCTAssertNil(try raster(alpha:0).sample(x:0.5,y:0.5))
    }
    func testStrokeOrderAndEmptyListPreserveSource() throws {
        let v=FurnitureMeshVertex(position:[0,0,0],reference:[0,0,0],normal:[0,1,0],uv:[0.2,0.4])
        let part=FurnitureMeshPartData(node:0,material:0,vertices:[v],indices:[])
        let first=FurnitureLocalDeformation(radiusRatio:0.3,axis:0,strength:0.2),second=FurnitureLocalDeformation(radiusRatio:0.3,axis:1,strength:-0.2)
        let result=try FurnitureLocalDeformer.process([part],bounds:bounds,strokes:[first,second],check:{})
        let expected=first.field(at:.zero,bounds:bounds).offset
        let final=expected+second.field(at:expected,bounds:bounds).offset
        XCTAssertLessThan(simd_distance(result.parts[0].vertices[0].reference,final),1e-10)
        let clear=try FurnitureLocalDeformer.process([part],bounds:bounds,strokes:[],check:{})
        XCTAssertEqual(clear.parts[0].vertices[0].position,v.position);XCTAssertEqual(clear.report.affectedVertices,0)
    }

}
