import XCTest
import simd

final class NativeRoomTextureTests:XCTestCase {
    private func root()throws->URL {
        let url=FileManager.default.temporaryDirectory.appendingPathComponent("TextureQA-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true);return url
    }
    private func view(_ url:URL,depth:[Float]?=nil)->NativeRoomTexture.View {
        .init(url:url,inverse:matrix_identity_float4x4,k:.init(SIMD3(50,0,0),SIMD3(0,50,0),SIMD3(50,50,1)),width:100,height:100,depthWidth:16,depthHeight:16,depth:depth ?? [Float](repeating:1,count:256))
    }
    private var surface:NativeRoomTexture.Surface {
        .init(points:[SIMD3(-0.2,-0.2,-1),SIMD3(0.2,-0.2,-1),SIMD3(-0.2,0.2,-1)],uv:[SIMD2(0.48,0.48),SIMD2(0.52,0.48),SIMD2(0.48,0.52)],indices:[0,1,2],texture:"0/color.png")
    }
    func testCameraProjectionUsesRawSensorAxes() {
        let v=view(URL(fileURLWithPath:"/unused"))
        XCTAssertEqual(v.project(SIMD3(0,0,-1)),SIMD3(0.5,0.5,1))
        XCTAssertEqual(v.project(SIMD3(0.2,0.2,-1)),SIMD3(0.6,0.4,1))
        XCTAssertNil(v.project(SIMD3(0,0,1)));XCTAssertNil(v.project(SIMD3(0,0,-7)))
        XCTAssertNil(v.project(SIMD3(Float.nan,0,-1)))
    }
    func testDepthVetoesForegroundBackgroundUnknownAndDiscontinuities() {
        let url=URL(fileURLWithPath:"/unused"),v=view(url)
        XCTAssertTrue(v.supports(SIMD3(0.5,0.5,1)))
        for z:Float in [0.8,1.2,.nan] { XCTAssertFalse(v.supports(SIMD3(0.5,0.5,z))) }
        var d=[Float](repeating:1,count:256);d[8*16+9]=0
        XCTAssertFalse(view(url,depth:d).supports(SIMD3(0.5,0.5,1)))
        d[8*16+9]=1.3;XCTAssertFalse(view(url,depth:d).supports(SIMD3(0.5,0.5,1)))
        XCTAssertFalse(v.supports(SIMD3(0,0,1)));XCTAssertFalse(v.supports(SIMD3(1,1,1)))
    }
    func testRasterRoundtripPreservesTopLeftAndColour()throws {
        let dir=try root();defer { try? FileManager.default.removeItem(at:dir) }
        let file=dir.appendingPathComponent("corners.png")
        let raster=NativeRoomTexture.Raster(width:2,height:2,pixels:[255,0,0,255,0,255,0,255,0,0,255,255,255,255,255,255])
        try raster.write(file);let decoded=try NativeRoomTexture.Raster.load(file)
        XCTAssertEqual(decoded.pixels,raster.pixels)
        XCTAssertEqual(decoded.color(0.25,0.25),SIMD3(255,0,0))
        XCTAssertEqual(decoded.color(0.25,0.75),SIMD3(0,0,255))
    }
    func testSupportedDetailWritesTextureWithoutChangingGeometry()throws {
        let dir=try root();defer { try? FileManager.default.removeItem(at:dir) }
        let photo=dir.appendingPathComponent("photo.png"),base=dir.appendingPathComponent("base.png"),output=dir.appendingPathComponent("out.png")
        var pixels=[UInt8](repeating:255,count:100*100*4)
        for y in 0..<100 { for x in 0..<100 { for c in 0..<3 { pixels[(y*100+x)*4+c]=x%4==0 ? 148:118 } } }
        try NativeRoomTexture.Raster(width:100,height:100,pixels:pixels).write(photo)
        try NativeRoomTexture.Raster(width:1,height:1,pixels:[128,128,128,255]).write(base)
        let mesh=surface,original=try Data(contentsOf:base)
        let report=try NativeRoomTexture.bake(surface:mesh,views:[view(photo)],diffuse:base,output:output,side:2048)
        XCTAssertEqual(report.faces,1);XCTAssertEqual(report.selectedFaces,1);XCTAssertGreaterThan(report.writtenPixels,100)
        XCTAssertEqual(mesh.points,surface.points);XCTAssertEqual(mesh.indices,[0,1,2]);XCTAssertEqual(mesh.uv,surface.uv)
        XCTAssertEqual(try Data(contentsOf:base),original)
        XCTAssertEqual(try NativeRoomTexture.Raster.load(output).width,2048)
    }
    func testMissingDepthLeavesOriginalColourAndDoesNotOpenPhoto()throws {
        let dir=try root();defer { try? FileManager.default.removeItem(at:dir) }
        let base=dir.appendingPathComponent("base.png"),out=dir.appendingPathComponent("out.png")
        try NativeRoomTexture.Raster(width:1,height:1,pixels:[42,84,126,255]).write(base)
        let report=try NativeRoomTexture.bake(surface:surface,views:[view(dir.appendingPathComponent("missing.heic"),depth:[Float](repeating:0,count:256))],diffuse:base,output:out,side:2048)
        XCTAssertEqual(report.selectedFaces,0);XCTAssertEqual(report.writtenPixels,0)
        XCTAssertEqual(try NativeRoomTexture.Raster.load(out).color(0.5,0.5),SIMD3(42,84,126))
    }
    func testLimitsAndExpiredBudgetDoNotWriteOutput()throws {
        let dir=try root();defer { try? FileManager.default.removeItem(at:dir) }
        let file=dir.appendingPathComponent("absent.png")
        XCTAssertThrowsError(try NativeRoomTexture.bake(surface:surface,views:[view(file)],diffuse:file,output:file,side:8192))
        XCTAssertThrowsError(try NativeRoomTexture.bake(surface:surface,views:[view(file)],diffuse:file,output:file,maximumSeconds:0))
        XCTAssertThrowsError(try NativeRoomTexture.bake(surface:surface,views:[view(file)],diffuse:file,output:file,maximumSeconds:1e-12))
        XCTAssertFalse(FileManager.default.fileExists(atPath:file.path))
    }
    func testCancellationDoesNotWriteOutput()async throws {
        let dir=try root();defer { try? FileManager.default.removeItem(at:dir) }
        let file=dir.appendingPathComponent("absent.png"),mesh=surface,v=view(file)
        let task=Task.detached {
            while !Task.isCancelled { await Task.yield() }
            return try NativeRoomTexture.bake(surface:mesh,views:[v],diffuse:file,output:file)
        }
        task.cancel()
        do { _=try await task.value;XCTFail("cancel ignored") } catch is CancellationError {} catch { XCTFail("wrong error: \(error)") }
        XCTAssertFalse(FileManager.default.fileExists(atPath:file.path))
    }
    func testUnsupportedModelAndChangedSourceRemainUntouched()async throws {
        let dir=try root();defer { try? FileManager.default.removeItem(at:dir) }
        let file=dir.appendingPathComponent("empty.usda"),bytes=Data("#usda 1.0\ndef Xform \"Empty\" {}\n".utf8)
        try bytes.write(to:file)
        XCTAssertThrowsError(try NativeRoomTexture.Surface.load(file))
        do { _=try await NativeAreaReconstruction.enhanceExisting(model:file,expectedDigest:String(repeating:"0",count:64),directory:dir);XCTFail("changed source accepted") }
        catch { XCTAssertEqual(try Data(contentsOf:file),bytes) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:dir.path),["empty.usda"])
    }
}
