import Foundation
import CryptoKit
import RealityKit

struct HomeGeneratedRun:Codable {
    let request:HomeDesignRequest
    var status="queued"
    var manifestDigest:String?=nil
    var modelDigest:String?=nil
    var cacheID:UUID?=nil
}
struct HomeGeneratedStatus:Decodable {
    let id:UUID;let previewJob:UUID;let approvalID:UUID;let inputDigest:String;let previewDigest:String
    let status:String;let stage:String;let result:HomeGeneratedManifest?;let error:HomeDesignServiceStatus.Problem?
    func validate(run:HomeDesignRun)throws {
        let expected=try HomeDesignRunFiles.previewDigest(run)
        guard previewDigest==expected, id==run.model?.request.id,previewJob==run.request.id,approvalID==run.serverApprovalID,inputDigest==run.workflow.inputs.digest,
              ["queued","working","done","failed","cancelled","needs_review"].contains(status) else { throw HomeDesignServiceFailure.invalid }
    }
}
struct HomeGeneratedManifest:Codable {
    struct Asset:Codable,Equatable { let bytes:Int;let digest:String }
    struct Room:Codable { let roomID:UUID;let floorY:Double;let vertices:[ManualPlanPoint];let openings:[ManualPlanOpening] }
    struct Item:Codable {
        let roomID:UUID;let sourceID:UUID;let rootName:String;let sourceTransformYUp:[Double];let sourceDimensions:[Double]
        var fitMode:String?=nil;var unfittedExtentsZUp:[Double]?=nil;var localExtentsZUp:[Double]?=nil;var localCenterZUp:[Double]?=nil
    }
    struct Node:Codable { let name:String;let roomID:UUID;let role:String }
    let version:Int;let artifactKind:String;let scope:String;let inputDigest:String;let approvalID:UUID
    let previewDigest:String;let planDigest:String;let compilerDigest:String;let rendererVersion:String
    let geometryObjects:Int;let triangles:Int;let packedImages:Int
    let rooms:[Room];let objects:[Item];let structureNodes:[Node];let files:[String:Asset]
    func validate(run:HomeDesignRun,snapshot:HomeDesignSubmission,context:(plan:String,compiler:String))throws {
        let expectedPreview=try HomeDesignRunFiles.previewDigest(run)
        guard previewDigest==expectedPreview,run.workflow.approval != nil,run.serverApprovalID==approvalID,version==1,artifactKind=="whole-home",scope=="all-rooms",
              inputDigest==snapshot.inputs.digest,inputDigest==run.workflow.inputs.digest,planDigest==context.plan,compilerDigest==context.compiler,
              ["fixed-layout-preview-v1",HomeRoomAppearanceContract.rendererVersion].contains(rendererVersion),HomeStructureDraft.isDigest(previewDigest),
              (1...1_000_000).contains(triangles),(1...100_000).contains(geometryObjects),(0...64).contains(packedImages),
              rooms.count==snapshot.layout.rooms.count,Set(rooms.map(\.roomID))==Set(snapshot.layout.rooms.map(\.id)),
              Set(structureNodes.map(\.name)).count==structureNodes.count,
              structureNodes.allSatisfy({ node in ["floor","wall"].contains(node.role) && snapshot.layout.rooms.contains(where:{ r in r.id==node.roomID }) }) else { throw HomeDesignServiceFailure.invalid }
        var keys=Set<String>()
        for room in snapshot.layout.rooms {
            guard let record=rooms.first(where:{ $0.roomID==room.id }),record.vertices==room.plan.vertices,record.openings==room.plan.openings,
                  let floor=HomeDesignGeometry.floorElevation(room),abs(record.floorY-floor)<1e-5,
                  structureNodes.filter({ $0.roomID==room.id && $0.role=="floor" }).count==1 else { throw HomeDesignServiceFailure.invalid }
            for item in room.furniture {
                keys.insert(room.id.uuidString+"/"+item.id.uuidString)
                guard let record=objects.first(where:{ $0.roomID==room.id && $0.sourceID==item.id }),
                      record.sourceTransformYUp==item.transform,record.sourceDimensions==item.dimensions else { throw HomeDesignServiceFailure.invalid }
                if let mode=record.fitMode {
                    guard mode=="scan-bounds" || HomeRoomAppearanceContract.supports(run.estimate),let extent=record.unfittedExtentsZUp,let size=record.localExtentsZUp,let center=record.localCenterZUp else { throw HomeDesignServiceFailure.invalid }
                    let fit=try HomeDesignGeometry.furnitureFit(item,room:room,mode:mode,extent:extent)
                    guard mode==fit.mode,size.count==3,center.count==3,
                          zip(size,fit.size).allSatisfy({ $0.isFinite && abs($0-$1)<1e-5 }),
                          zip(center,fit.center).allSatisfy({ $0.isFinite && abs($0-$1)<1e-5 }) else { throw HomeDesignServiceFailure.invalid }
                }
            }
        }
        guard objects.count==keys.count,Set(objects.map { $0.roomID.uuidString+"/"+$0.sourceID.uuidString })==keys,
              let model=files["model.usdz"],(1...200_000_000).contains(model.bytes),HomeStructureDraft.isDigest(model.digest),
              files.allSatisfy({ name,a in URL(fileURLWithPath:name).lastPathComponent==name && !name.contains("\\") && !name.hasPrefix(".") && (1...250_000_000).contains(a.bytes) && HomeStructureDraft.isDigest(a.digest) }) else { throw HomeDesignServiceFailure.invalid }
    }
}
extension HomeDesignRunFiles {
    func modelDirectory(_ run:HomeDesignRun)throws->URL {
        guard let model=run.model,model.request.inputDigest==run.workflow.inputs.digest else { throw HomeDesignServiceFailure.invalid }
        let base=directory(run.request).appendingPathComponent("models/"+model.request.id.uuidString,isDirectory:true)
        return model.cacheID.map { base.appendingPathComponent("downloads/"+$0.uuidString,isDirectory:true) } ?? base
    }
    static func previewDigest(_ run:HomeDesignRun)throws->String {
        guard let p=run.workflow.preview else { throw HomeDesignServiceFailure.invalid }
        let result=HomeDesignServiceResult(id:p.id,imageDigest:p.imageDigest,designDigest:p.designDigest,inputDigest:run.workflow.inputs.digest,provider:"openai")
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        return HomeStructureDraft.digest(try encoder.encode(result))
    }
    func modelContext(_ run:HomeDesignRun)throws->(plan:String,compiler:String) {
        guard let preview=run.workflow.preview,run.workflow.approval?.preview==preview,run.serverApprovalID != nil,
              run.estimate.generationMode=="experimental-geometry-recipe" else { throw HomeDesignServiceFailure.invalid }
        let data=try capture.read(directory(run.request).appendingPathComponent("design.json"),limit:20_000_000)
        guard HomeStructureDraft.digest(data)==preview.designDigest,
              let m=try JSONSerialization.jsonObject(with:data) as? [String:Any],let plan=m["planDigest"] as? String,
              let audit=m["renderAudit"] as? [String:Any],let compiler=audit["compilerDigest"] as? String,
              HomeStructureDraft.isDigest(plan),HomeStructureDraft.isDigest(compiler) else { throw HomeDesignServiceFailure.message("此二维方案尚未包含可导出的冻结造型，请保留原方案。") }
        return (plan,compiler)
    }
    static func fileDigest(_ file:URL)throws->String {
        let handle=try FileHandle(forReadingFrom:file);defer { try? handle.close() };var hash=SHA256()
        while let data=try handle.read(upToCount:512*1024),!data.isEmpty { hash.update(data:data) }
        return hash.finalize().map { String(format:"%02x",$0) }.joined()
    }
    func modelURL(_ run:HomeDesignRun,snapshot:HomeDesignSubmission)throws->URL? {
        guard let state=run.model,state.status=="done",let manifestDigest=state.manifestDigest,let modelDigest=state.modelDigest,run.workflow.modelDigest==modelDigest else { return nil }
        let folder=try modelDirectory(run);try capture.checkDirectory(folder)
        let data=try capture.read(folder.appendingPathComponent("manifest.json"),limit:2_000_000)
        guard HomeStructureDraft.digest(data)==manifestDigest else { throw HomeDesignServiceFailure.invalid }
        let manifest=try JSONDecoder().decode(HomeGeneratedManifest.self,from:data)
        try manifest.validate(run:run,snapshot:snapshot,context:modelContext(run))
        let url=folder.appendingPathComponent("model.usdz"),info=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard info.isRegularFile==true,info.isSymbolicLink != true,info.fileSize==manifest.files["model.usdz"]?.bytes,
              modelDigest==manifest.files["model.usdz"]?.digest,try Self.fileDigest(url)==modelDigest else { throw HomeDesignServiceFailure.invalid }
        return url
    }
}

@MainActor enum HomeGeneratedRealityAudit {
    /// Load via the normal cache so the interactive viewer reuses mesh resources.
    static func inspect(_ url:URL,manifest:HomeGeneratedManifest)async throws {
        let root:Entity=try await withCheckedThrowingContinuation { continuation in
            RoomModelCache.shared.load(url) { continuation.resume(with:$0) }
        }
        var count=0,triangles=0
        func visit(_ entity:Entity) {
            if let m=entity.components[ModelComponent.self] {
                count += 1
                for mesh in m.mesh.contents.models { for p in mesh.parts { triangles += (p.triangleIndices?.count ?? 0)/3 } }
            }
            for child in entity.children { visit(child) }
        };visit(root)
        guard count==manifest.geometryObjects,triangles==manifest.triangles else { throw HomeDesignServiceFailure.message("模型网格不完整，原小屋仍保留。") }
        let inverseBasis=simd_float4x4(columns:(SIMD4<Float>(1,0,0,0),SIMD4<Float>(0,0,-1,0),SIMD4<Float>(0,1,0,0),SIMD4<Float>(0,0,0,1)))
        for item in manifest.objects {
            guard let node=root.findEntity(named:item.rootName),item.sourceTransformYUp.count==16,item.sourceDimensions.count==3 else { throw HomeDesignServiceFailure.invalid }
            let a=item.sourceTransformYUp.map(Float.init)
            let source=simd_float4x4(columns:(SIMD4(a[0],a[1],a[2],a[3]),SIMD4(a[4],a[5],a[6],a[7]),SIMD4(a[8],a[9],a[10],a[11]),SIMD4(a[12],a[13],a[14],a[15])))
            let wanted=source*inverseBasis,actual=node.transformMatrix(relativeTo:nil)
            guard (0..<4).allSatisfy({ c in (0..<4).allSatisfy({ abs(wanted[c][$0]-actual[c][$0])<0.0002 }) }) else { throw HomeDesignServiceFailure.message("模型家具位置与已确认布局不同。") }
            var low=SIMD3<Float>(repeating:.infinity),high=SIMD3<Float>(repeating:-.infinity)
            func bounds(_ entity:Entity) {
                let matrix=entity.transformMatrix(relativeTo:node)
                if let m=entity.components[ModelComponent.self] {
                    for mesh in m.mesh.contents.models { for part in mesh.parts { for v in part.positions {
                        let p=matrix*SIMD4<Float>(v,1),q=SIMD3<Float>(p.x,p.y,p.z);low=simd_min(low,q);high=simd_max(high,q)
                    } } }
                }
                for child in entity.children { bounds(child) }
            };bounds(node)
            let d=item.sourceDimensions,extents=item.fitMode != nil ? item.localExtentsZUp ?? []:[d[0],d[2],d[1]],center=item.fitMode != nil ? item.localCenterZUp ?? []:[0,0,0]
            guard extents.count==3,center.count==3 else { throw HomeDesignServiceFailure.invalid }
            let target=SIMD3<Float>(Float(extents[0]),Float(extents[1]),Float(extents[2])),wantedCenter=SIMD3<Float>(Float(center[0]),Float(center[1]),Float(center[2]))
            guard simd_length(high-low-target)<0.0005,simd_length((high+low)/2-wantedCenter)<0.0005 else { throw HomeDesignServiceFailure.message("模型家具范围与已确认造型不同。") }
        }
        for room in manifest.rooms {
            guard let record=manifest.structureNodes.first(where:{ $0.roomID==room.roomID && $0.role=="floor" }),let node=root.findEntity(named:record.name) else { throw HomeDesignServiceFailure.invalid }
            var points=[SIMD3<Float>]()
            var floorTriangles=[[SIMD3<Float>]]()
            func collect(_ entity:Entity) {
                let matrix=entity.transformMatrix(relativeTo:nil)
                if let m=entity.components[ModelComponent.self] {
                    for mesh in m.mesh.contents.models { for part in mesh.parts {
                        let transformed=part.positions.map { v -> SIMD3<Float> in let p=matrix*SIMD4<Float>(v,1);return .init(p.x,p.y,p.z) };points+=transformed
                        if let buffer=part.triangleIndices {
                            let indices=Array(buffer)
                            for i in stride(from:0,to:indices.count-2,by:3) {
                                let triangle=(0..<3).map { transformed[Int(indices[i+$0])] }
                                let a=triangle[0],b=triangle[1],c=triangle[2],area=(b.x-a.x)*(c.z-a.z)-(b.z-a.z)*(c.x-a.x)
                                if abs(area)>1e-8,triangle.allSatisfy({ abs($0.y-Float(room.floorY))<0.0005 }) { floorTriangles.append(triangle) }
                            }
                        }
                    } }
                }
                for child in entity.children { collect(child) }
            };collect(node)
            guard room.vertices.allSatisfy({ v in
                if points.contains(where:{ simd_length($0-SIMD3<Float>(Float(v.x),Float(room.floorY),Float(v.z)))<0.0005 }) { return true }
                return floorTriangles.contains { t in
                    let p=SIMD2<Float>(Float(v.x),Float(v.z))
                    func orient(_ a:SIMD3<Float>,_ b:SIMD3<Float>)->Float { (b.x-a.x)*(p.y-a.z)-(b.z-a.z)*(p.x-a.x) }
                    let s=[orient(t[0],t[1]),orient(t[1],t[2]),orient(t[2],t[0])]
                    return s.allSatisfy({ $0 >= -0.00001 }) || s.allSatisfy({ $0 <= 0.00001 })
                }
            }) else { throw HomeDesignServiceFailure.message("模型地面轮廓与户型不同。") }
        }
    }
}

#if canImport(UIKit)
import SwiftUI
struct HomeGeneratedPreview:View {
    let url:URL
    @StateObject private var camera=ViewerCameraControls()
    @State private var loading=true
    @State private var error:String?
    @State private var reload=UUID()
    var body:some View {
        ZStack(alignment:.bottom) {
            RoomViewer(modelURL:url,points:[],controls:[],busy:[],onTap:{ _ in },onError:{ error=$0 },cameraControls:camera,reloadID:reload,onLoading:{ busy,problem in
                loading=busy;error=problem
                if !busy,problem==nil { camera.send(.frame(nil,nil)) }
            },backgroundOverride:UIColor(HomeShellStyle.canvas)).ignoresSafeArea(edges:.bottom)
            VStack(spacing:12) {
                if loading { ProgressView("正在打开三维小屋…") }
                if let error { Text(error).foregroundStyle(.orange);Button("重新打开") { reload=UUID() } }
                Text("拖动旋转，双指缩放").font(.callout).foregroundStyle(.secondary)
                Button("回到全屋视角",systemImage:"arrow.up.left.and.arrow.down.right") { camera.send(.frame(nil,nil)) }.buttonStyle(.bordered).disabled(loading)
                Text("模型已保留，尚未替换当前小屋和灯位。") .font(.caption).foregroundStyle(.secondary)
            }.padding(20).frame(maxWidth:520).background(.regularMaterial,in:RoundedRectangle(cornerRadius:24)).padding()
        }.navigationTitle("三维小屋").navigationBarTitleDisplayMode(.inline)
        #if DEBUG
        .background(DebugSimpleHomeCapture(name:"generated-model",ready:!loading && error==nil,details:["sourceCopyOnly":true,"homeKitWrites":0,"adopted":false]))
        #endif
    }
}
#endif
