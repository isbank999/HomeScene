import Foundation
import simd

enum NativeRoomTextureArchive {
    static let reportEntry="HomeSceneTextureDetail.usda",originalSuffix=".native-original.png"
    struct Product:Sendable { let model:URL,report:NativeRoomTexture.Report }
    /// Only the bound diffuse PNG changes. The original PNG, root layer,
    /// geometry layers, normal/AO maps and sensor archive remain recoverable.
    static func enhance(model:URL,images:URL,workspace:URL,transform:simd_float4x4=matrix_identity_float4x4,
                        extracted:(directory:URL,entries:[NativeRoomArchive.Entry])?=nil,maximumSeconds:Double=45,stage:(@Sendable (String)->Void)?=nil,
                        cameraMappings:[UUID:[Double]]?=nil)throws->Product {
        try Task.checkCancellation()
        let start=Date(),surface=try NativeRoomTexture.Surface.load(model,transform:transform)
        stage?("surface-loaded")
        let folder=extracted?.directory ?? workspace.appendingPathComponent("texture-source")
        let entries=try extracted?.entries ?? NativeRoomArchive.extract(model,to:folder)
        guard entries.contains(where:{ $0.name==surface.texture }),surface.texture.hasSuffix(".png") else { throw NativeRoomTexture.Failure.unsupported }
        let files=try FileManager.default.contentsOfDirectory(at:images,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey],options:[])
            .filter { ["heic","heif"].contains($0.pathExtension.lowercased()) }.sorted { $0.lastPathComponent<$1.lastPathComponent }
        guard (6...128).contains(files.count) else { throw NativeRoomFailure.insufficient }
        var views=[NativeRoomTexture.View]()
        for file in files {
            try Task.checkCancellation()
            guard Date().timeIntervalSince(start)<maximumSeconds else { throw NativeRoomTexture.Failure.timedOut }
            let a=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
            guard a.isRegularFile==true,a.isSymbolicLink != true else { throw NativeRoomTexture.Failure.invalid }
            if let view=try NativeRoomTexture.View.load(file) {
                if let cameraMappings {
                    guard let id=view.sessionID,let values=cameraMappings[id],NativeAreaCompositeArchive.validMapping(values) else { throw NativeRoomTexture.Failure.invalid }
                    views.append(view.mapped(NativeAreaCompositeArchive.matrix(values)))
                } else { views.append(view) }
            }
        }
        guard views.count>=6 else { throw NativeRoomFailure.insufficient }
        stage?("views-loaded")
        // A suffix survives an outer Render/ namespace on the next generation.
        let recovery=surface.texture+originalSuffix
        let original=folder.appendingPathComponent(entries.contains(where:{ $0.name==recovery }) ? recovery:surface.texture)
        let png=workspace.appendingPathComponent("texture-detail.png")
        let report=try NativeRoomTexture.bake(surface:surface,views:views,diffuse:original,output:png,maximumSeconds:maximumSeconds-Date().timeIntervalSince(start),stage:stage)
        guard report.selectedFaces>=16,report.writtenPixels>=1024 else { throw NativeRoomFailure.insufficient }
        let layer=workspace.appendingPathComponent(reportEntry),data=try JSONEncoder().encode(report)
        try Data(("#usda 1.0\n( customLayerData = { string homesceneTextureDetailV1 = \""+data.base64EncodedString()+"\" } )\n").utf8).write(to:layer)
        var outputFiles=entries.filter { $0.name != reportEntry }.map { ($0.name,$0.name==surface.texture ? png:folder.appendingPathComponent($0.name)) }
        if !entries.contains(where:{ $0.name==recovery }) { outputFiles.append((recovery,original)) }
        outputFiles.append((reportEntry,layer))
        let output=workspace.appendingPathComponent("texture-enhanced.usdz")
        try SolidScanStoredArchive.write(outputFiles,to:output)
        stage?("archive-written")
        try Task.checkCancellation()
        return .init(model:output,report:report)
    }
}
