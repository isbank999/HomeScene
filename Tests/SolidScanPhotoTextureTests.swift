import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import RealityKit

final class SolidScanPhotoTextureTests:XCTestCase {
    private let identity:[Float]=[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]
    private func snapshot()->SolidScanSnapshot {
        .init(chunks:[.init(id:UUID(),transform:identity,positions:[[-1.5,1,-2],[1.5,1,-2],[-1.5,-1,-2],[1.5,-1,-2]],
                           normals:Array(repeating:[0,0,1],count:4),indices:[0,2,1,1,2,3],faceColors:[0x765742,0x765742],faceClassifications:[1,1])])
    }
    private func frame(time:Double=0,width:Int=640,rotation:Int=0,hole:(Int,Int,UInt16)?=nil,stripeWidth:Int?=nil,solid:UInt32?=nil,x:Double=0,pose:[Double]?=nil)throws->ScanReferenceFrame {
        let height=width*3/4
        var pixels=[UInt8](repeating:255,count:width*height*4)
        for y in 0..<height { for x in 0..<width {
            let u=Double(x)/Double(width),v=Double(y)/Double(height)
            var rgb:UInt32=0xe8e1d5
            if (0.27...0.73).contains(u),(0.24...0.76).contains(v) {
                rgb=0x513b2a
                if (0.30...0.70).contains(u),(0.28...0.72).contains(v) {
                    rgb=v<0.5 ? (u<0.5 ? 0xc42b27:0x319c48):(u<0.5 ? 0x2a55bd:0xd3b12a)
                }
            }
            if let solid { rgb=solid }
            if let stripeWidth { rgb=(x/stripeWidth)%2==0 ? 0xffffff:0x000000 }
            let offset=(y*width+x)*4
            pixels[offset]=UInt8((rgb>>16)&255);pixels[offset+1]=UInt8((rgb>>8)&255);pixels[offset+2]=UInt8(rgb&255)
        } }
        let provider=try XCTUnwrap(CGDataProvider(data:Data(pixels) as CFData))
        let image=try XCTUnwrap(CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:width*4,
            space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.last.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent))
        let bytes=NSMutableData(),destination=try XCTUnwrap(CGImageDestinationCreateWithData(bytes,UTType.jpeg.identifier as CFString,1,nil))
        CGImageDestinationAddImage(destination,image,[kCGImageDestinationLossyCompressionQuality:0.95] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        var depth=Data((0..<(96*72)).flatMap { _ in [UInt8(0xd0),UInt8(0x07)] })
        if let (x,y,value)=hole { let offset=(y*96+x)*2;depth[offset]=UInt8(value&255);depth[offset+1]=UInt8(value>>8) }
        let scale=Double(width)/640
        var camera=pose ?? identity.map(Double.init);if pose==nil { camera[12]=x }
        return .init(id:UUID(),timestamp:time,capturedAt:Date(timeIntervalSince1970:time),cameraTransform:camera,intrinsics:[320*scale,0,0,0,320*scale,0,320*scale,240*scale,1],width:width,height:height,nativeWidth:width,nativeHeight:height,displayRotation:rotation,ambientColorTemperature:nil,jpeg:bytes as Data,digest:ScanReferenceFrame.hash(bytes as Data),depth:.init(width:96,height:72,millimeters:depth))
    }
    private func root()->URL { FileManager.default.temporaryDirectory.appendingPathComponent("PhotoTexture-"+UUID().uuidString) }
    private func modelNodes(_ root:Entity)->[Entity] {
        (root.components[ModelComponent.self] == nil ? []:[root])+root.children.flatMap(modelNodes)
    }
    private func partialFrame(value:UInt16)throws->ScanReferenceFrame {
        var photo=try frame();var bytes=photo.depth!.millimeters
        for y in 19...27 { for x in 38...46 { let i=(y*96+x)*2;bytes[i]=UInt8(value&255);bytes[i+1]=UInt8(value>>8) } }
        photo.depth = .init(width:96,height:72,millimeters:bytes);return photo
    }
    private func seamScan()->SolidScanSnapshot {
        .init(chunks:[.init(id:UUID(),transform:identity,positions:[[0,-0.4,-2],[-0.6,0,-2],[0,0.4,-2],[0.6,0,-2]],
            indices:[0,1,2,0,2,3],faceColors:[0x555555,0x555555])])
    }
    private func seamFrames(secondColour:UInt32=0x747474)throws->[ScanReferenceFrame] {
        var photos=try [frame(solid:0x646464,x:-0.2),frame(time:1,solid:secondColour,x:0.2)]
        for (i,point) in [SIMD3<Double>(0.6,0,-2),SIMD3<Double>(-0.6,0,-2)].enumerated() {
            let uv=try XCTUnwrap(ScanPhotoProjection.project(point,inverseCamera:ScanPhotoProjection.matrix(photos[i].cameraTransform)!.inverse,frame:photos[i]))
            let p=(Int(uv.y*72)*96+Int(uv.x*96))*2
            var bytes=photos[i].depth!.millimeters;bytes[p]=0;bytes[p+1]=0
            photos[i].depth = .init(width:96,height:72,millimeters:bytes)
        }
        return photos
    }
    private func sharedEdge(_ plan:SolidScanPhotoDetailPlan,scan:SolidScanSnapshot,face:Int)->Int {
        let tile=plan.tiles[scan.chunks[0].id]![face]!,r=plan.regions[tile],factor=(r.side-3)/9
        // Same room-space point on the common edge, even when tile resolution differs.
        let x=face==0 ? 1:1+4*factor,y=face==0 ? 1+4*factor:1
        return Int(plan.rgba[((r.y+y)*plan.side+r.x+x)*4])
    }
    func testContinuousMeasuredFusionRemovesBrightnessStepAcrossSharedEdge()throws {
        let scan=seamScan(),photos=try seamFrames()
        var before:SolidScanPhotoDetailPlan?
        let after=try XCTUnwrap(SolidScanPhotoDetail.prepare(snapshot:scan,frames:photos,maximumRefinementSeconds:0,captureUnfused:{ before=$0 }))
        let baseline=try XCTUnwrap(before),old=abs(sharedEdge(baseline,scan:scan,face:0)-sharedEdge(baseline,scan:scan,face:1)),new=abs(sharedEdge(after,scan:scan,face:0)-sharedEdge(after,scan:scan,face:1))
        XCTAssertGreaterThanOrEqual(old,12);XCTAssertLessThanOrEqual(new,2)
        XCTAssertGreaterThan(after.fusedTexels,10);XCTAssertGreaterThan(after.fusionChangedTexels,10);XCTAssertEqual(after.fusedFaces,2)
        XCTAssertEqual(after.snapshot,baseline.snapshot);XCTAssertEqual(after.tiles,baseline.tiles);XCTAssertEqual(after.regions,baseline.regions)
        XCTAssertEqual(after.observedTexels,baseline.observedTexels);XCTAssertEqual(after.testedTexels,baseline.testedTexels);XCTAssertTrue(after.matches(scan))
        var invalid=after;invalid.fusionChangedTexels=Int.max;XCTAssertFalse(invalid.matches(scan))
        let folder=root();defer { try? FileManager.default.removeItem(at:folder) }
        let file=folder.appendingPathComponent("fused.usdz");try scan.exportUSDZ(to:file,photoDetail:after)
        let model=try Entity.load(contentsOf:file);XCTAssertFalse(model.children.isEmpty)
        let metadata=try XCTUnwrap(Data(base64Encoded:after.metadata)),decoded=try XCTUnwrap(JSONSerialization.jsonObject(with:metadata) as? [String:Int])
        XCTAssertEqual(decoded["fusedTexels"],after.fusedTexels);XCTAssertEqual(decoded["fusionChangedTexels"],after.fusionChangedTexels)
    }
    func testColourDisagreementAndImageEdgesKeepSharpUnfusedPixels()throws {
        let scan=seamScan(),photos=try seamFrames(secondColour:0xcccccc)
        var before:SolidScanPhotoDetailPlan?
        let after=try XCTUnwrap(SolidScanPhotoDetail.prepare(snapshot:scan,frames:photos,maximumRefinementSeconds:0,captureUnfused:{ before=$0 }))
        XCTAssertEqual(after.rgba,try XCTUnwrap(before).rgba);XCTAssertEqual(after.fusedTexels,0)
        let stripes=try [frame(stripeWidth:1,x:-0.2),frame(time:1,stripeWidth:1,x:0.2)]
        let sharp=try XCTUnwrap(SolidScanPhotoDetail.prepare(snapshot:scan,frames:stripes,maximumRefinementSeconds:0,captureUnfused:{ before=$0 }))
        XCTAssertEqual(sharp.rgba,try XCTUnwrap(before).rgba);XCTAssertEqual(sharp.fusedTexels,0)
    }
    func testFusionBudgetDoesNotCommitHalfTileOrAddUnknownCoverage()throws {
        let scan=seamScan(),photos=try seamFrames()
        var before:SolidScanPhotoDetailPlan?
        let limited=try XCTUnwrap(SolidScanPhotoDetail.prepare(snapshot:scan,frames:photos,maximumRefinementSeconds:0,maximumFusionSamples:1,captureUnfused:{ before=$0 }))
        XCTAssertEqual(limited.rgba,try XCTUnwrap(before).rgba);XCTAssertEqual(limited.fusedTexels,0)
        XCTAssertEqual(limited.fusionTestedTexels,1);XCTAssertEqual(limited.observedTexels,before?.observedTexels)
        var occluded=photos;occluded[1].depth = .init(width:96,height:72,millimeters:Data((0..<6912).flatMap { _ in [UInt8(0xe8),UInt8(0x03)] }))
        let unchanged=try XCTUnwrap(SolidScanPhotoDetail.prepare(snapshot:scan,frames:occluded,maximumRefinementSeconds:0,captureUnfused:{ before=$0 }))
        XCTAssertEqual(unchanged.rgba,try XCTUnwrap(before).rgba);XCTAssertEqual(unchanged.fusedTexels,0)
    }
    func testCancellationAtFusionBoundaryKeepsRawInputAndDoesNotPublishPartialAtlas()async throws {
        let scan=seamScan(),photos=try seamFrames()
        let task=Task { ()throws->SolidScanPhotoDetailPlan? in
            try SolidScanPhotoDetail.prepare(snapshot:scan,frames:photos,maximumRefinementSeconds:0,
                captureUnfused:{ _ in withUnsafeCurrentTask { $0?.cancel() } })
        }
        do { _=try await task.value;XCTFail("Cancelled fusion must stop") } catch is CancellationError { }
        XCTAssertEqual(scan.chunks[0].indices,[0,1,2,0,2,3]);XCTAssertEqual(scan.chunks[0].faceColors,[0x555555,0x555555])
    }
    func testDuplicateCameraPoseDoesNotBecomeIndependentFusionEvidence()throws {
        let scan=seamScan(),photos=try [frame(solid:0x646464),frame(time:1,solid:0x747474)]
        var before:SolidScanPhotoDetailPlan?
        let after=try XCTUnwrap(SolidScanPhotoDetail.prepare(snapshot:scan,frames:photos,maximumRefinementSeconds:0,captureUnfused:{ before=$0 }))
        XCTAssertEqual(after.rgba,try XCTUnwrap(before).rgba);XCTAssertEqual(after.fusedTexels,0);XCTAssertEqual(after.fusionTestedTexels,0)
        XCTAssertTrue(after.matches(scan))
    }
    func testFrustumNeverRejectsVisibleSamplesAcrossRotationBoundsAndNearPlane()throws {
        let photo=try frame(pose:[0,0,-1,0,0,1,0,0,1,0,0,0,0.3,0.2,-0.4,1])
        let camera=ScanPhotoProjection.matrix(photo.cameraTransform)!,inverse=camera.inverse,frustum=try XCTUnwrap(ScanPhotoProjection.Frustum(frame:photo))
        for i in 0..<1000 {
            let ax=Double(i%19-9)*0.5,ay=Double(i%13-6)*0.5,az = -Double(i%31)*0.25+0.2
            let a=SIMD3<Double>(ax,ay,az)
            let b=a+SIMD3<Double>(0.7,-0.2,-0.7),c=a+SIMD3<Double>(-0.5,0.7,0.1)
            func world(_ p:SIMD3<Double>)->SIMD3<Double> { let q=camera*SIMD4(p,1);return SIMD3(q.x,q.y,q.z) }
            let aa=world(a),bb=world(b),cc=world(c)
            var probes:[SIMD3<Double>]=[aa,bb,cc]
            probes.append((aa+bb+cc)*Double(1.0/3.0))
            probes.append((aa+bb)*Double(0.5));probes.append((bb+cc)*Double(0.5));probes.append((aa+cc)*Double(0.5))
            for p in probes {
                let z = -(inverse*SIMD4(p,1)).z
                if z<=6,ScanPhotoProjection.project(p,inverseCamera:inverse,frame:photo) != nil {
                    XCTAssertTrue(frustum.intersects(aa,bb,cc))
                    XCTAssertTrue(frustum.intersects(low:simd_min(aa,simd_min(bb,cc)),high:simd_max(aa,simd_max(bb,cc))))
                }
            }
        }
        let simple=try XCTUnwrap(ScanPhotoProjection.Frustum(frame:frame()))
        XCTAssertFalse(simple.intersects(SIMD3(20.0,0,-2),SIMD3(21,0,-2),SIMD3(20,1,-2)))
        XCTAssertFalse(simple.intersects(SIMD3(0.0,0,2),SIMD3(1,0,2),SIMD3(0,1,2)))
        XCTAssertTrue(simple.intersects(SIMD3(0.0,0,0.2),SIMD3(-0.1,-0.1,-2),SIMD3(0.1,0.1,-2)))
    }
    func testAdaptivePhotographRetainsFineStripesInsteadOfTwelvePixelAliases()throws {
        let scan=snapshot(),photo=try frame(hole:(42,23,0),stripeWidth:12)
        let coarse=try XCTUnwrap(SolidScanPhotoDetail.prepare(snapshot:scan,frames:[photo],maximumRefinementSeconds:0))
        let fine=try XCTUnwrap(SolidScanPhotoDetail.prepare(snapshot:scan,frames:[photo]))
        XCTAssertEqual(coarse.faceCount,fine.faceCount);XCTAssertTrue(fine.matches(scan));XCTAssertGreaterThan(fine.upgradedFaces,0)
        func sample(_ plan:SolidScanPhotoDetailPlan,u:Double,v:Double)throws->Double {
            let tile=try XCTUnwrap(plan.tiles[scan.chunks[0].id]?[0]),region=plan.regions[tile]
            // Linear texture filtering at the same 3D position, including texel centres.
            let x=1+u*Double(region.side-3),y=1+v*Double(region.side-3),ix=Int(x),iy=Int(y)
            func channel(_ dx:Int,_ dy:Int)->Double { Double(plan.rgba[((region.y+iy+dy)*plan.side+region.x+ix+dx)*4]) }
            let fx=x-Double(ix),fy=y-Double(iy)
            return (channel(0,0)*(1-fx)+channel(1,0)*fx)*(1-fy)+(channel(0,1)*(1-fx)+channel(1,1)*fx)*fy
        }
        var oldError=0.0,newError=0.0
        for i in 0..<240 {
            let v=0.02+0.8*(Double(i)+0.37)/240
            let sourceX=Int((0.125+0.75*v)*Double(photo.width)),expected=Double((sourceX/12)%2==0 ? 255:0)
            oldError+=abs(try sample(coarse,u:0.08,v:v)-expected)
            newError+=abs(try sample(fine,u:0.08,v:v)-expected)
        }
        XCTAssertLessThan(newError,oldError*0.75,"Refinement must preserve measured fine detail, not just allocate a larger image")
        XCTAssertEqual(scan.chunks[0].faceColors,[0x765742,0x765742])
    }
    func testAdaptiveResolutionUsesSourcePixelFootprintAndNotPhysicalSizeAlone()throws {
        let scan=SolidScanSnapshot(chunks:[.init(id:UUID(),transform:identity,positions:[[-0.05,0.05,-2],[-0.05,-0.05,-2],[0.05,0.05,-2]],indices:[0,1,2],faceColors:[0x765742])])
        let low=try XCTUnwrap(SolidScanPhotoDetail.prepare(snapshot:scan,frames:[frame(width:320)]))
        let high=try XCTUnwrap(SolidScanPhotoDetail.prepare(snapshot:scan,frames:[frame(width:640)]))
        XCTAssertEqual(low.regions.first?.side,12);XCTAssertGreaterThan(high.regions[0].side,low.regions[0].side)
        XCTAssertEqual(low.faceCount,high.faceCount)
    }
    func testInterruptedRefinementKeepsCompletedBasePixelsAndCoverage()throws {
        let scan=snapshot(),photo=try frame()
        let coarse=try XCTUnwrap(SolidScanPhotoDetail.prepare(snapshot:scan,frames:[photo],maximumRefinementSeconds:0))
        let exhausted=try XCTUnwrap(SolidScanPhotoDetail.prepare(snapshot:scan,frames:[photo],maximumSamples:300))
        XCTAssertEqual(exhausted.tiles,coarse.tiles);XCTAssertEqual(exhausted.regions,coarse.regions)
        XCTAssertEqual(exhausted.rgba,coarse.rgba);XCTAssertEqual(exhausted.observedTexels,coarse.observedTexels)
        XCTAssertTrue(exhausted.matches(scan))
    }
    func testMixedResolutionPackingHasNoOverlapAndBadAtlasIsRefusedBeforeReplacement()throws {
        let sizes=(0..<200).map { [12,21,39,75][$0%4] },packing=try SolidScanPhotoDetail.pack(sizes)
        XCTAssertLessThanOrEqual(packing.side,3072);XCTAssertEqual(packing.regions.map(\.side),sizes)
        var used=Set<Int>()
        for region in packing.regions {
            XCTAssertLessThanOrEqual(region.x+region.blockSide,packing.side);XCTAssertLessThanOrEqual(region.y+region.blockSide,packing.side)
            for y in region.y/12..<(region.y+region.blockSide)/12 { for x in region.x/12..<(region.x+region.blockSide)/12 {
                XCTAssertTrue(used.insert(y*256+x).inserted)
            } }
        }
        XCTAssertThrowsError(try SolidScanPhotoDetail.pack([13]));XCTAssertThrowsError(try SolidScanPhotoDetail.pack(Array(repeating:75,count:2000)))
        let scan=snapshot(),detail=try XCTUnwrap(SolidScanPhotoDetail.prepare(snapshot:scan,frames:[frame()]))
        var regions=detail.regions;regions[1]=regions[0]
        let bad=SolidScanPhotoDetailPlan(snapshot:detail.snapshot,tiles:detail.tiles,regions:regions,side:detail.side,rgba:detail.rgba,observedTexels:detail.observedTexels,testedTexels:detail.testedTexels)
        XCTAssertFalse(bad.matches(scan))
        let folder=root();defer { try? FileManager.default.removeItem(at:folder) }
        let file=folder.appendingPathComponent("original.usdz");try scan.exportUSDZ(to:file);let original=try Data(contentsOf:file)
        XCTAssertThrowsError(try scan.exportUSDZ(to:file,photoDetail:bad));XCTAssertEqual(try Data(contentsOf:file),original)
    }
    func testPartialPhotoKeepsObservedArtworkWhenOneInteriorDepthPixelIsUnavailable()throws {
        let scan=snapshot(),photo=try partialFrame(value:0)
        let base=try XCTUnwrap(SolidScanPhotoTextures.prepare(snapshot:scan,frames:[photo]))
        XCTAssertEqual(base.report.photoTriangles,1)
        let excluded=base.faces.mapValues { values in Set(values.indices.filter { values[$0].source>=0 }) }
        let detail=try XCTUnwrap(SolidScanPhotoDetail.prepare(snapshot:scan,frames:[photo],excluding:excluded))
        XCTAssertTrue(detail.matches(scan));XCTAssertEqual(detail.faceCount,1)
        XCTAssertEqual(detail.tiles[scan.chunks[0].id]?[1],nil)
        XCTAssertGreaterThan(detail.observedTexels,10);XCTAssertLessThan(detail.observedTexels,detail.testedTexels)
        let colours=Set(stride(from:0,to:detail.rgba.count,by:4).map { i in
            UInt32(detail.rgba[i])<<16 | UInt32(detail.rgba[i+1])<<8 | UInt32(detail.rgba[i+2])
        })
        XCTAssertTrue(colours.contains(0x765742),"Unknown depth keeps the measured scan colour")
        XCTAssertGreaterThan(colours.count,8,"Artwork must retain local photograph colours, not an averaged face tint")
    }
    func testPartialPhotoRejectsUnknownDepthForegroundAndBehindCameraWithoutWideningTolerance()throws {
        let scan=snapshot(),original=try frame()
        for value:UInt16 in [0,1000,2100] {
            var photo=original
            photo.depth = .init(width:96,height:72,millimeters:Data((0..<96*72).flatMap { _ in [UInt8(value&255),UInt8(value>>8)] }))
            XCTAssertNil(try SolidScanPhotoDetail.prepare(snapshot:scan,frames:[photo]))
        }
        let chunk=scan.chunks[0],behind=SolidScanSnapshot(chunks:[.init(id:chunk.id,transform:identity,positions:chunk.positions.map { [$0[0],$0[1],2] },indices:chunk.indices)])
        XCTAssertNil(try SolidScanPhotoDetail.prepare(snapshot:behind,frames:[original]))
    }
    func testPartialPhotoUsesAlternativeViewOnlyForPixelsMissingInFirstView()throws {
        let scan=snapshot(),first=try partialFrame(value:0),second=try frame(time:2)
        let partial=try XCTUnwrap(SolidScanPhotoDetail.prepare(snapshot:scan,frames:[first]))
        let combined=try XCTUnwrap(SolidScanPhotoDetail.prepare(snapshot:scan,frames:[first,second]))
        XCTAssertGreaterThan(combined.observedTexels,partial.observedTexels)
        XCTAssertEqual(combined.observedTexels,combined.testedTexels)
    }
    func testPartialPhotoRetainsScanColourAtOccluderAndPhotoColourAtObservedCorner()throws {
        let scan=snapshot(),photo=try partialFrame(value:1000)
        let base=try XCTUnwrap(SolidScanPhotoTextures.prepare(snapshot:scan,frames:[photo]))
        let excluded=base.faces.mapValues { values in Set(values.indices.filter { values[$0].source>=0 }) }
        let detail=try XCTUnwrap(SolidScanPhotoDetail.prepare(snapshot:scan,frames:[photo],excluding:excluded))
        let tile=try XCTUnwrap(detail.tiles[scan.chunks[0].id]?[0])
        func colour(_ x:Int,_ y:Int)->UInt32 {
            let region=detail.regions[tile],factor=(region.side-3)/9
            let i=((region.y+1+(y-1)*factor)*detail.side+region.x+1+(x-1)*factor)*4
            return UInt32(detail.rgba[i])<<16 | UInt32(detail.rgba[i+1])<<8 | UInt32(detail.rgba[i+2])
        }
        XCTAssertEqual(colour(3,5),0x765742,"Foreground colour must not leak into the wall behind it")
        let observed=colour(1,1),expected:UInt32=0xe8e1d5
        for shift in [16,8,0] { XCTAssertEqual(Int((observed>>shift)&255),Int((expected>>shift)&255),accuracy:8) }
        let budget=try XCTUnwrap(SolidScanPhotoDetail.prepare(snapshot:scan,frames:[frame()],maximumSamples:40))
        XCTAssertGreaterThan(budget.observedTexels,0);XCTAssertLessThan(budget.observedTexels,budget.testedTexels)
        XCTAssertTrue(budget.matches(scan))
    }
    func testCachedDepthPreservesConservativeCrossPixelDecision()throws {
        let source=try partialFrame(value:0),depth=try XCTUnwrap(source.depth),cached=try XCTUnwrap(SolidScanTextureDepth(depth))
        for y in stride(from:0,to:72,by:3) { for x in stride(from:0,to:96,by:3) {
            for distance in [1.0,1.97,2.0,2.03,2.1] {
                let u=(Double(x)+0.5)/96,v=(Double(y)+0.5)/72
                XCTAssertEqual(cached.supports(u:u,v:v,depth:distance),depth.supports(u:u,v:v,depth:distance))
            }
        } }
    }
    func testPartialPixelNeedsItsOwnObservedDepthAndStillRejectsNearbyForeground()throws {
        func depth(center:UInt16,neighbour:UInt16)throws->SolidScanTextureDepth {
            var values=[UInt16](repeating:2000,count:96*72);values[36*96+48]=center;values[36*96+47]=neighbour
            let bytes=Data(values.flatMap { [UInt8($0&255),UInt8($0>>8)] })
            return try XCTUnwrap(SolidScanTextureDepth(.init(width:96,height:72,millimeters:bytes)))
        }
        let u=48.5/96,v=36.5/72
        let missingNeighbour=try depth(center:2000,neighbour:0)
        XCTAssertFalse(missingNeighbour.supports(u:u,v:v,depth:2))
        XCTAssertTrue(missingNeighbour.supportsDetail(u:u,v:v,depth:2))
        XCTAssertFalse(try depth(center:0,neighbour:2000).supportsDetail(u:u,v:v,depth:2))
        XCTAssertFalse(try depth(center:1000,neighbour:2000).supportsDetail(u:u,v:v,depth:2))
        XCTAssertFalse(try depth(center:2000,neighbour:1000).supportsDetail(u:u,v:v,depth:2))
        XCTAssertFalse(try depth(center:2000,neighbour:3000).supportsDetail(u:u,v:v,depth:2))
    }
    func testPartialPhotoBudgetsAndCompletedFaceExclusionPreserveInput()async throws {
        let scan=snapshot(),photo=try frame()
        XCTAssertNil(try SolidScanPhotoDetail.prepare(snapshot:scan,frames:[photo],maximumChecks:0))
        XCTAssertNil(try SolidScanPhotoDetail.prepare(snapshot:scan,frames:[photo],maximumSamples:0))
        XCTAssertNil(try SolidScanPhotoDetail.prepare(snapshot:scan,frames:[photo],maximumSeconds:0))
        XCTAssertNil(try SolidScanPhotoDetail.prepare(snapshot:scan,frames:[photo],excluding:[scan.chunks[0].id:Set([0,1])]))
        let cancelled=await Task { ()->Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            do { _=try SolidScanPhotoDetail.prepare(snapshot:scan,frames:[photo]);return false }
            catch is CancellationError { return true } catch { return false }
        }.value
        XCTAssertTrue(cancelled)
    }
    @MainActor func testRealityKitDecodesPartialDetailAlongsideFullPhotosWithoutChangingBounds()throws {
        let scan=snapshot(),photo=try partialFrame(value:1000)
        let base=try XCTUnwrap(SolidScanPhotoTextures.prepare(snapshot:scan,frames:[photo]))
        let excluded=base.faces.mapValues { values in Set(values.indices.filter { values[$0].source>=0 }) }
        let detail=try XCTUnwrap(SolidScanPhotoDetail.prepare(snapshot:scan,frames:[photo],excluding:excluded))
        let folder=root();defer { try? FileManager.default.removeItem(at:folder) }
        let file=folder.appendingPathComponent("detail.usdz");try scan.exportUSDZ(to:file,photoTextures:base,photoDetail:detail)
        let archive=try ScanStructureArchive.read(Data(contentsOf:file))
        XCTAssertTrue(archive.contains { $0.name=="details.png" })
        XCTAssertEqual(try SolidScanPhotoTextureReport.read(modelURL:file),base.report,"Partial pixels must not inflate full-photo face counts")
        let text=try XCTUnwrap(String(data:archive[0].data,encoding:.utf8))
        XCTAssertTrue(text.contains("Faces_21"));XCTAssertTrue(text.contains(SolidScanPhotoDetailPlan.metadataKey))
        let entity=try Entity.load(contentsOf:file),nodes=modelNodes(entity),model=try XCTUnwrap(nodes.first?.components[ModelComponent.self])
        XCTAssertEqual(model.mesh.contents.models.flatMap { $0.parts }.reduce(0) { $0+($1.triangleIndices?.count ?? 0)/3 },2)
        let widths=model.materials.compactMap { ($0 as? PhysicallyBasedMaterial)?.baseColor.texture?.resource.width }
        XCTAssertTrue(widths.contains(detail.side));XCTAssertTrue(widths.contains(photo.width))
        let bounds=entity.visualBounds(relativeTo:nil);XCTAssertEqual(bounds.min.x,-1.5,accuracy:0.0001);XCTAssertEqual(bounds.max.y,1,accuracy:0.0001)
        let unchanged=try Data(contentsOf:file)
        let altered=SolidScanSnapshot(chunks:[.init(id:scan.chunks[0].id,transform:identity,positions:[[-1,1,-2],[1,1,-2],[-1,-1,-2],[1,-1,-2]],indices:scan.chunks[0].indices)])
        XCTAssertThrowsError(try altered.exportUSDZ(to:file,photoDetail:detail))
        XCTAssertEqual(try Data(contentsOf:file),unchanged)
    }
    func testWallArtworkUsesPhotoUVWithoutMovingGeometryOrRequiringRoomPlanFurniture()throws {
        let scan=snapshot(),before=scan,source=try frame()
        let plan=try XCTUnwrap(SolidScanPhotoTextures.prepare(snapshot:scan,frames:[source]))
        XCTAssertTrue(plan.matches(scan));XCTAssertEqual(plan.report.photoTriangles,2);XCTAssertEqual(plan.report.photoFrames,1)
        let face=try XCTUnwrap(plan.faces[scan.chunks[0].id]?.first)
        XCTAssertEqual(face.source,0)
        XCTAssertEqual(face.a.x,0.125,accuracy:0.0001);XCTAssertEqual(face.a.y,1-1.0/6,accuracy:0.0001)
        XCTAssertEqual(face.b.x,0.125,accuracy:0.0001);XCTAssertEqual(face.b.y,1.0/6,accuracy:0.0001)
        XCTAssertEqual(scan,before)
        var rotated=source;rotated=try frame(rotation:90)
        let other=try XCTUnwrap(SolidScanPhotoTextures.prepare(snapshot:scan,frames:[rotated]))
        XCTAssertEqual(other.faces[scan.chunks[0].id]?[0].a,face.a)
        XCTAssertEqual(other.faces[scan.chunks[0].id]?[0].b,face.b)
    }
    func testInteriorOccluderOrMissingDepthRejectsTheAffectedWholeFace()throws {
        let scan=snapshot()
        // Away from vertices/edge midpoints/centroid: requires interior raster checks.
        for value:UInt16 in [1000,0] {
            let image=try frame(hole:(42,23,value))
            let plan=try XCTUnwrap(SolidScanPhotoTextures.prepare(snapshot:scan,frames:[image]))
            XCTAssertEqual(plan.report.photoTriangles,1)
            XCTAssertEqual(plan.faces[scan.chunks[0].id]?[0].source,-1)
            XCTAssertEqual(plan.faces[scan.chunks[0].id]?[1].source,0)
        }
    }
    func testMissingDepthBehindCameraAndUnstableCameraKeepOriginalScanColours()throws {
        let scan=snapshot();var image=try frame();image.depth=nil
        XCTAssertNil(try SolidScanPhotoTextures.prepare(snapshot:scan,frames:[image]))
        let original=scan.chunks[0]
        let behind=SolidScanSnapshot(chunks:[.init(id:original.id,transform:identity,positions:original.positions.map { [$0[0],$0[1],2] },indices:original.indices,faceColors:original.faceColors)])
        XCTAssertNil(try SolidScanPhotoTextures.prepare(snapshot:behind,frames:[frame()]))
        let source=try frame();var pose=source.cameraTransform;pose[0]=2
        let unstable=ScanReferenceFrame(id:source.id,timestamp:source.timestamp,capturedAt:source.capturedAt,cameraTransform:pose,intrinsics:source.intrinsics,width:source.width,height:source.height,nativeWidth:source.nativeWidth,nativeHeight:source.nativeHeight,displayRotation:0,ambientColorTemperature:nil,jpeg:source.jpeg,digest:source.digest,depth:source.depth)
        XCTAssertNil(try SolidScanPhotoTextures.prepare(snapshot:scan,frames:[unstable]))
        XCTAssertEqual(scan.chunks[0].faceColors,[0x765742,0x765742])
    }
    func testBestPhotoUsesActualPixelResolutionAndOnlyUsedImagesArePacked()throws {
        let scan=snapshot(),small=try frame(width:320),large=try frame(time:2,width:640)
        let plan=try XCTUnwrap(SolidScanPhotoTextures.prepare(snapshot:scan,frames:[small,large]))
        XCTAssertEqual(plan.usedSources,[1]);XCTAssertEqual(plan.report.photoFrames,1)
        let folder=root();defer { try? FileManager.default.removeItem(at:folder) }
        let file=folder.appendingPathComponent("photos.usdz");try scan.exportUSDZ(to:file,photoTextures:plan)
        let entries=try ScanStructureArchive.read(Data(contentsOf:file))
        XCTAssertEqual(entries.map(\.name),["SolidScan.usda","colours.png","reference-1.png"])
        XCTAssertEqual(try SolidScanPhotoTextureReport.read(modelURL:file),plan.report)
    }
    func testCanonicalPhotoKeepsFullResolutionArtworkAndRawOrientation()throws {
        let folder=root();defer { try? FileManager.default.removeItem(at:folder) }
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let file=folder.appendingPathComponent("photo.png");try SolidScanPhotoTextures.writePNG(frame(rotation:90),to:file)
        let bytes=try Data(contentsOf:file),source=try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData,nil))
        let image=try XCTUnwrap(CGImageSourceCreateImageAtIndex(source,0,nil))
        XCTAssertEqual(image.width,640);XCTAssertEqual(image.height,480) // no 512px picker thumbnail
        let raster=try ReferenceColorRaster(data:bytes)
        let expected:[(Double,Double,String)]=[(0.4,0.38,"#C42B27"),(0.6,0.38,"#319C48"),(0.4,0.62,"#2A55BD"),(0.6,0.62,"#D3B12A")]
        for (x,y,hex) in expected {
            let actual=try XCTUnwrap(raster.sample(x:x,y:y)),a=try XCTUnwrap(UInt32(actual.dropFirst(),radix:16)),b=try XCTUnwrap(UInt32(hex.dropFirst(),radix:16))
            for shift in [16,8,0] { XCTAssertEqual(Int((a>>shift)&255),Int((b>>shift)&255),accuracy:8,actual+" vs "+hex) }
        }
    }
    func testStaleProjectionIsRefusedBeforeReplacingAnExistingModel()throws {
        let scan=snapshot(),plan=try XCTUnwrap(SolidScanPhotoTextures.prepare(snapshot:scan,frames:[frame()]))
        let original=scan.chunks[0]
        let changed=SolidScanSnapshot(chunks:[.init(id:original.id,transform:identity,positions:original.positions.map { [$0[0]+0.2,$0[1],$0[2]] },indices:original.indices,faceColors:original.faceColors)])
        XCTAssertFalse(plan.matches(changed))
        let folder=root();defer { try? FileManager.default.removeItem(at:folder) }
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let file=folder.appendingPathComponent("old.usdz"),old=Data("original".utf8);try old.write(to:file)
        XCTAssertThrowsError(try changed.exportUSDZ(to:file,photoTextures:plan))
        XCTAssertEqual(try Data(contentsOf:file),old)
    }
    func testBudgetOrCancellationDoesNotPublishPartialPhotoCoverage()async throws {
        let scan=snapshot(),frames=try [frame()]
        XCTAssertNil(try SolidScanPhotoTextures.prepare(snapshot:scan,frames:frames,maximumChecks:0))
        XCTAssertNil(try SolidScanPhotoTextures.prepare(snapshot:scan,frames:frames,maximumDepthChecks:0))
        let cancelled=await Task { ()->Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            do { _=try SolidScanPhotoTextures.prepare(snapshot:scan,frames:frames);return false }
            catch is CancellationError { return true } catch { return false }
        }.value
        XCTAssertTrue(cancelled)
    }
    @MainActor func testRealityKitDecodesMixedPhotoAndFallbackFacesWithOriginalBoundsAndTexture()throws {
        let scan=snapshot(),photo=try frame(hole:(42,23,1000))
        let plan=try XCTUnwrap(SolidScanPhotoTextures.prepare(snapshot:scan,frames:[photo]))
        let folder=root();defer { try? FileManager.default.removeItem(at:folder) }
        let file=folder.appendingPathComponent("mixed.usdz"),raw=folder.appendingPathComponent("raw.usdz")
        try scan.exportUSDZ(to:file,photoTextures:plan);try scan.exportUSDZ(to:raw)
        let before=try ScanStructureArchive.read(Data(contentsOf:raw)),after=try ScanStructureArchive.read(Data(contentsOf:file))
        XCTAssertEqual(before.first { $0.name=="colours.png" }?.data,after.first { $0.name=="colours.png" }?.data)
        let text=try XCTUnwrap(String(data:after[0].data,encoding:.utf8))
        XCTAssertTrue(text.contains("def GeomSubset \"Faces_0\""));XCTAssertTrue(text.contains("def GeomSubset \"Faces_1\""))
        let model=try Entity.load(contentsOf:file),nodes=modelNodes(model)
        XCTAssertEqual(nodes.count,1);XCTAssertTrue(nodes[0].name.hasPrefix("HomeScene_Solid_Wall_"))
        let component=try XCTUnwrap(nodes[0].components[ModelComponent.self])
        XCTAssertEqual(component.mesh.contents.models.flatMap { $0.parts }.reduce(0) { $0+($1.triangleIndices?.count ?? 0)/3 },2)
        let widths=component.materials.compactMap { ($0 as? PhysicallyBasedMaterial)?.baseColor.texture?.resource.width }
        XCTAssertTrue(widths.contains(640),"\(widths)");XCTAssertTrue(widths.contains(4),"\(widths)")
        let bounds=model.visualBounds(relativeTo:nil)
        XCTAssertEqual(bounds.min.x,-1.5,accuracy:0.0001);XCTAssertEqual(bounds.max.y,1,accuracy:0.0001);XCTAssertEqual(bounds.min.z,-2,accuracy:0.0001)
        let display=SolidScanDisplayRenderer();display.capture(model);display.apply(style:.softCartoon,camera:[0,0,2],cutaway:false)
        XCTAssertEqual(display.hiddenCount,0)
        XCTAssertTrue(nodes[0].components[ModelComponent.self]!.materials.allSatisfy { ($0 as? PhysicallyBasedMaterial)?.baseColor.texture != nil })
    }
    @MainActor func testRawCaptureAndBothPackagesRetainPhotoContentWithoutSemanticFurniture()async throws {
        let folder=root();defer { try? FileManager.default.removeItem(at:folder) }
        let scan=snapshot(),photos=try [frame()]
        let staged=try SolidScanExport.prepare(snapshot:scan,semanticJSON:nil,directory:folder.appendingPathComponent("source"),referenceFrames:photos)
        let store=SceneStore(directory:staged.directory)
        try store.installScan(modelFile:staged.modelFile,scanCapture:ScanAppearanceCapture(sessionID:UUID(),frames:photos),captureRepresentation:.solidMesh)
        XCTAssertNil(store.document.catalog);XCTAssertNotNil(store.document.solidCapture)
        let bytes=try Data(contentsOf:staged.modelURL),report=try XCTUnwrap(SolidScanPhotoTextureReport.read(modelURL:staged.modelURL))
        XCTAssertEqual(report.photoTriangles,2)
        let package=folder.appendingPathComponent("single.homescene");try ScenePackage.create(document:store.document,directory:store.directory,output:package)
        let target=SceneStore(directory:folder.appendingPathComponent("target"));await target.prepareSceneInput([package])
        XCTAssertTrue(target.finishImport(try XCTUnwrap(target.pendingImport)),target.error ?? "")
        XCTAssertEqual(try Data(contentsOf:XCTUnwrap(target.modelURL)),bytes)
        let project=WholeHomeStore(directory:folder.appendingPathComponent("project"));XCTAssertTrue(project.collect(store,name:"照片纹理合成验证"),project.error ?? "")
        let whole=folder.appendingPathComponent("whole.homescene");try WholeHomePackage.create(document:project.document,directory:project.directory,output:whole)
        let imported=WholeHomeStore(directory:folder.appendingPathComponent("imported"));await imported.prepareProjectPackage(whole)
        XCTAssertTrue(imported.finishProjectImport(try XCTUnwrap(imported.pendingProjectImport)),imported.error ?? "")
        let room=try XCTUnwrap(imported.document.rooms.first),reopened=SceneStore(directory:imported.roomDirectory(room))
        XCTAssertEqual(try Data(contentsOf:XCTUnwrap(reopened.modelURL)),bytes)
        XCTAssertEqual(try SolidScanPhotoTextureReport.read(modelURL:XCTUnwrap(reopened.modelURL)),report)
        XCTAssertEqual(reopened.document.scanCapture?.frames[0].jpeg,photos[0].jpeg)
        if let path=ProcessInfo.processInfo.environment["HOMESCENE_TEXTURE_FIXTURE"],path.contains("/lu/work/"),!FileManager.default.fileExists(atPath:path) {
            let fixture=WholeHomeStore(directory:URL(fileURLWithPath:path));XCTAssertTrue(fixture.collect(store,name:"照片图案验证"),fixture.error ?? "")
        }
    }
    func testInvalidStatisticsCannotClaimPhotoCoverage() {
        for report in [SolidScanPhotoTextureReport(version:1,triangles:1,photoTriangles:2,photoFrames:1),.init(version:1,triangles:2,photoTriangles:0,photoFrames:1),.init(version:1,triangles:21,photoTriangles:21,photoFrames:21)] {
            XCTAssertFalse(report.isValid);XCTAssertNil(report.metadata)
        }
        XCTAssertNil(SolidScanPhotoTextureReport.read(prefix:Data("not a report".utf8)))
    }
    func testDenseWallRetainsPhotoDetailWithinTheBoundedLocalPass()throws {
        var points:[[Float]]=[],indices:[UInt32]=[]
        for y in 0...32 { for x in 0...64 { points.append([-1.5+Float(x)*3/64,1-Float(y)*2/32,-2]) } }
        for y in 0..<32 { for x in 0..<64 {
            let a=UInt32(y*65+x),b=a+1,c=a+65,d=c+1;indices += [a,c,b,b,c,d]
        } }
        let scan=SolidScanSnapshot(chunks:[.init(id:UUID(),transform:identity,positions:points,indices:indices,faceColors:Array(repeating:0x999999,count:indices.count/3),faceClassifications:Array(repeating:1,count:indices.count/3))])
        let plan=try XCTUnwrap(SolidScanPhotoTextures.prepare(snapshot:scan,frames:[frame()]))
        XCTAssertEqual(plan.report.photoTriangles,4096)
        XCTAssertEqual(scan.chunks[0].positions,points);XCTAssertEqual(scan.chunks[0].indices,indices)
    }
    private func moved(_ source:ScanReferenceFrame,time:Double,x:Double)->ScanReferenceFrame {
        var pose=source.cameraTransform;pose[12]=x
        return .init(id:UUID(),timestamp:time,capturedAt:Date(timeIntervalSince1970:time),cameraTransform:pose,
            intrinsics:source.intrinsics,width:source.width,height:source.height,nativeWidth:source.nativeWidth,nativeHeight:source.nativeHeight,
            displayRotation:source.displayRotation,ambientColorTemperature:nil,jpeg:source.jpeg,digest:source.digest,depth:source.depth)
    }
    @MainActor func testCoverageSelectionIncludesBriefWallViewBetweenTimeSamples()async throws {
        let first=snapshot().chunks[0]
        let second=SolidMeshChunk(id:UUID(),transform:identity,positions:first.positions.map { [$0[0]+4,$0[1],$0[2]] },
            normals:first.normals,indices:first.indices,faceColors:first.faceColors,faceClassifications:first.faceClassifications)
        let scan=SolidScanSnapshot(chunks:[first,second]),image=try frame()
        // The old 0,2,5,8,10,13,16,19 selection omitted the only right-wall view.
        let frames=(0..<20).map { moved(image,time:Double($0),x:$0==1 ? 4:Double($0)*0.005) }
        let plan=try XCTUnwrap(SolidScanPhotoTextures.prepare(snapshot:scan,frames:frames))
        XCTAssertEqual(plan.sources.count,8);XCTAssertEqual(plan.report.photoTriangles,4);XCTAssertEqual(plan.report.photoFrames,2)
        XCTAssertTrue(plan.sources.contains { $0.id==frames[1].id });XCTAssertTrue(plan.matches(scan))
        let folder=root();defer { try? FileManager.default.removeItem(at:folder) }
        let staged=try SolidScanExport.prepare(snapshot:scan,semanticJSON:nil,directory:folder,referenceFrames:frames)
        XCTAssertEqual(try SolidScanPhotoTextureReport.read(modelURL:staged.modelURL)?.photoTriangles,4)
        let store=SceneStore(directory:folder)
        try store.installScan(modelFile:staged.modelFile,scanCapture:ScanAppearanceCapture(sessionID:UUID(),frames:frames),captureRepresentation:.solidMesh)
        let package=folder.appendingPathComponent("coverage.homescene")
        try ScenePackage.create(document:store.document,directory:folder,output:package)
        let target=SceneStore(directory:folder.appendingPathComponent("target"));await target.prepareSceneInput([package])
        XCTAssertTrue(target.finishImport(try XCTUnwrap(target.pendingImport)),target.error ?? "")
        XCTAssertEqual(try Data(contentsOf:XCTUnwrap(target.modelURL)),try Data(contentsOf:staged.modelURL))
        if let path=ProcessInfo.processInfo.environment["HOMESCENE_COVERAGE_FIXTURE"],path.contains("/lu/work/"),!FileManager.default.fileExists(atPath:path) {
            let fixture=WholeHomeStore(directory:URL(fileURLWithPath:path));XCTAssertTrue(fixture.collect(store,name:"两面墙照片覆盖验证"),fixture.error ?? "")
        }
    }
    func testCoverageSelectionRetainsBackupWhenInteriorOcclusionMissesSparseSamples()throws {
        let clear=try frame(),blocked=try frame(hole:(42,23,1000))
        let frames=(0..<20).map { moved($0==1 ? clear:blocked,time:Double($0),x:Double($0)*0.001) }
        let plan=try XCTUnwrap(SolidScanPhotoTextures.prepare(snapshot:snapshot(),frames:frames))
        XCTAssertEqual(plan.report.photoTriangles,2)
        for source in plan.usedSources { XCTAssertEqual(plan.sources[source].depth,clear.depth) }
    }
    func testNeighboringFacesPreferOneValidatedPhotoWithoutBlendingPixels()throws {
        let positions:[SIMD3<Double>]=[[0,0,0],[1,0,0],[0,1,0],[1,1,0]]
        let labels=try SolidScanTextureCoherence.select(indices:[0,1,2,1,3,2],positions:positions,scores:[100,95,95,100],sourceCount:2)
        XCTAssertEqual(labels,[1,1])
    }
    func testCoherenceNeverUsesOccludedOrSubstantiallyCoarserViews()throws {
        let positions:[SIMD3<Double>]=[[0,0,0],[1,0,0],[0,1,0],[1,1,0]]
        for scores:[Float] in [[100,0,0,100],[100,84,0,100]] {
            let labels=try SolidScanTextureCoherence.select(indices:[0,1,2,1,3,2],positions:positions,scores:scores,sourceCount:2)
            XCTAssertEqual(labels,[0,1])
        }
    }
    func testCoherenceDoesNotCrossSharpCornersOrNonManifoldEdges()throws {
        let corner:[SIMD3<Double>]=[[0,0,0],[1,0,0],[0,1,0],[0,0,1]]
        XCTAssertEqual(try SolidScanTextureCoherence.select(indices:[0,1,2,1,0,3],positions:corner,scores:[100,95,95,100],sourceCount:2),[0,1])
        let flat:[SIMD3<Double>]=[[0,0,0],[1,0,0],[0,1,0],[0,-1,0],[1,1,0]]
        XCTAssertEqual(try SolidScanTextureCoherence.select(indices:[0,1,2,1,0,3,0,1,4],positions:flat,scores:[100,95,0,95,100,0],sourceCount:2),[0,1,-1])
    }
    func testCoherenceBudgetOrCancellationKeepsCompletedValidAssignments()async throws {
        let positions:[SIMD3<Double>]=[[0,0,0],[1,0,0],[0,1,0],[1,1,0]]
        XCTAssertEqual(try SolidScanTextureCoherence.select(indices:[0,1,2,1,3,2],positions:positions,scores:[100,95,95,100],sourceCount:2,deadline:0),[0,1])
        let cancelled=await Task { ()->Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            do { _=try SolidScanTextureCoherence.select(indices:[0,1,2,1,3,2],positions:positions,scores:[100,95,95,100],sourceCount:2);return false }
            catch is CancellationError { return true } catch { return false }
        }.value
        XCTAssertTrue(cancelled)
    }
    func testIdenticalSensorObservationsDoNotRepeatProjectionOrDiscardOriginalReferences()throws {
        let image=try frame(),frames=(0..<20).map { moved(image,time:Double($0),x:0) }
        let before=frames.map(\.id),plan=try XCTUnwrap(SolidScanPhotoTextures.prepare(snapshot:snapshot(),frames:frames))
        XCTAssertEqual(plan.sources.count,1);XCTAssertEqual(plan.report.photoFrames,1);XCTAssertEqual(plan.report.photoTriangles,2)
        XCTAssertEqual(frames.map(\.id),before);XCTAssertEqual(frames.count,20)
    }
    func testPreparedDepthExactlyMatchesOriginalCrossPixelRuleAtHolesEdgesAndTolerances()throws {
        var bytes=Data()
        for y in 0..<72 { for x in 0..<96 {
            let value:UInt16=(x==42 && y==23) ? 0:UInt16(2000+(x/24)*15+(y/24)*10)
            bytes.append(UInt8(value&255));bytes.append(UInt8(value>>8))
        } }
        let raw=ScanReferenceDepth(width:96,height:72,millimeters:bytes),prepared=try XCTUnwrap(SolidScanTextureDepth(raw))
        for y in 0..<72 { for x in 0..<96 {
            let u=(Double(x)+0.5)/96,v=(Double(y)+0.5)/72,center=raw.meters(x:x,y:y) ?? 2
            for z in [center,center-0.035,center+0.035,center+0.0349,center+0.0351,center/0.985,center/1.015] {
                XCTAssertEqual(prepared.supports(u:u,v:v,depth:z),raw.supports(u:u,v:v,depth:z),"\(x),\(y),\(z)")
            }
        } }
        for (u,v,z):(Double,Double,Double) in [(1,0.5,2),(0.5,1,2),(-0.1,0.5,2),(0.5,0.5,.nan),(0.5,.infinity,2),(0.5,0.5,0.1)] {
            XCTAssertEqual(prepared.supports(u:u,v:v,depth:z),raw.supports(u:u,v:v,depth:z))
        }
        XCTAssertNil(SolidScanTextureDepth(.init(width:96,height:72,millimeters:Data())))
    }
    @MainActor func testNinthDistinctViewFillsMissingSurfaceWithoutChangingAcceptedPhotos()throws {
        let image=try frame()
        let chunks=(0..<9).map { i in
            SolidMeshChunk(id:UUID(),transform:identity,positions:[[-0.4,0.4,-2],[0.4,0.4,-2],[-0.4,-0.4,-2],[0.4,-0.4,-2]].map { [Float($0[0])+Float(i)*5,Float($0[1]),Float($0[2])] },indices:[0,2,1,1,2,3],faceColors:[0x987654,0x987654])
        }
        let scan=SolidScanSnapshot(chunks:chunks),frames=(0..<9).map { moved(image,time:Double($0),x:Double($0)*5) }
        let base=try XCTUnwrap(SolidScanPhotoTextures.prepare(snapshot:scan,frames:frames,includeAdditionalViews:false))
        XCTAssertEqual(base.report.photoFrames,8);XCTAssertEqual(base.report.photoTriangles,16)
        let complete=try SolidScanPhotoTextures.supplement(base,frames:frames)
        XCTAssertTrue(complete.matches(scan));XCTAssertEqual(complete.snapshot,scan)
        XCTAssertEqual(complete.report.photoFrames,9);XCTAssertEqual(complete.report.photoTriangles,18)
        for chunk in chunks { for face in base.faces[chunk.id]!.indices where base.faces[chunk.id]![face].source>=0 {
            let a=base.faces[chunk.id]![face],b=complete.faces[chunk.id]![face]
            XCTAssertEqual(a.source,b.source);XCTAssertEqual(a.a,b.a);XCTAssertEqual(a.b,b.b);XCTAssertEqual(a.c,b.c)
        } }
        let folder=root();defer { try? FileManager.default.removeItem(at:folder) }
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let file=folder.appendingPathComponent("nine-views.usdz")
        try scan.exportUSDZ(to:file,photoTextures:complete)
        XCTAssertEqual(try SolidScanPhotoTextureReport.read(modelURL:file)?.photoFrames,9)
        let entity=try Entity.load(contentsOf:file)
        XCTAssertEqual(entity.visualBounds(relativeTo:nil).min.x,-0.4,accuracy:0.001)
        XCTAssertEqual(entity.visualBounds(relativeTo:nil).max.x,40.4,accuracy:0.001)
    }
    func testSupplementBudgetRetainsCompletedBase()throws {
        let scan=snapshot(),image=try frame(),base=try XCTUnwrap(SolidScanPhotoTextures.prepare(snapshot:scan,frames:[image]))
        let other=moved(image,time:1,x:0.2)
        for value in [try SolidScanPhotoTextures.supplement(base,frames:[image,other],maximumChecks:0),
                      try SolidScanPhotoTextures.supplement(base,frames:[image,other],maximumDepthChecks:0),
                      try SolidScanPhotoTextures.supplement(base,frames:[image,other],maximumSeconds:0)] {
            XCTAssertEqual(value.report,base.report);XCTAssertTrue(value.matches(scan));XCTAssertEqual(value.sources.map(\.id),base.sources.map(\.id))
        }
    }

    func testWorkBudgetRetainsValidatedTextureFacesWithoutDroppingGeometry()throws {
        let a=snapshot().chunks[0],b=SolidMeshChunk(id:UUID(),transform:identity,positions:a.positions,indices:a.indices,faceColors:a.faceColors)
        let scan=SolidScanSnapshot(chunks:[a,b]),image=try frame()
        let partial=try XCTUnwrap(SolidScanPhotoTextures.prepare(snapshot:scan,frames:[image],maximumChecks:3,includeAdditionalViews:false))
        XCTAssertEqual(partial.report.photoTriangles,3);XCTAssertEqual(partial.report.triangles,4)
        XCTAssertTrue(partial.matches(scan));XCTAssertEqual(partial.snapshot,scan)
    }

}
