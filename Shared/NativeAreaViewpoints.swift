import Foundation

/// An acquisition hint, never a completeness/quality score. Pitch alone cannot
/// prove that a hidden surface was observed, or that lowering the phone fixed it.
struct NativeAreaViewpointSummary:Codable,Equatable,Sendable {
    let views:Int,downwardViews:Int,sideViews:Int
    var needsSideViews:Bool {
        (12...128).contains(views) && (0...views).contains(downwardViews) && (0...views).contains(sideViews) &&
        downwardViews+sideViews<=views && downwardViews*5>=views*4 && sideViews<3
    }
    static let captureHint="目前主要是俯拍。把手机放低，从侧面扫椅底、桌下和周围地面。"
    static let draftHint="本次主要是俯拍，椅底和桌下可能模糊、粘连或缺失。增强纹理无法补出这些遮挡；下次请放低手机，从侧面补充视角。"
    static func make(_ samples:[NativeAreaSampleInfo])->Self? {
        let valid=samples.filter(\.usable)
        // Sensor poses may only be compared within their own capture session.
        guard (6...128).contains(valid.count),Set(valid.compactMap(\.sessionID)).count==1 else { return nil }
        let pitch=valid.compactMap { $0.camera?[9] }
        guard pitch.count==valid.count else { return nil }
        // Native area poses use the capture's Y-up coordinates. Camera forward
        // is -Z; m[9] is therefore the sine of the downward viewing angle.
        return .init(views:valid.count,downwardViews:pitch.filter { $0>=0.5 }.count,
                     sideViews:pitch.filter { abs($0)<=sin(20*Double.pi/180) }.count)
    }
}

/// Reads only newly completed native samples off the main thread. A partially
/// written HEIC is retried later; invalid metadata must not stop the camera.
struct NativeAreaViewpoints:Sendable {
    private(set) var samples:[String:NativeAreaSampleInfo]=[:]
    var summary:NativeAreaViewpointSummary? { .make(Array(samples.values)) }
    static func read(images:URL,previous:Self=Self(),maximumNewSamples:Int=128,
                     inspector:any NativeAreaSampleInspecting=SystemNativeAreaSampleInspector())throws->Self {
        let fm=FileManager.default,attrs=try images.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard attrs.isDirectory==true,attrs.isSymbolicLink != true,(1...128).contains(maximumNewSamples) else { throw NativeRoomFailure.insufficient }
        let files=try fm.contentsOfDirectory(at:images,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey],options:[])
            .filter { ["heic","heif"].contains($0.pathExtension.lowercased()) }.sorted { $0.lastPathComponent<$1.lastPathComponent }
        guard files.count<=128 else { throw NativeRoomFailure.insufficient }
        var result=previous,read=0
        // Don't reuse metadata for a removed/renamed sample or another directory.
        result.samples=result.samples.filter { name,_ in files.contains { $0.path==name } }
        for url in files where result.samples[url.path]==nil {
            try Task.checkCancellation()
            if read>=maximumNewSamples { break };read+=1
            guard let a=try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
                  a.isRegularFile==true,a.isSymbolicLink != true,let bytes=a.fileSize,(1...10_000_000).contains(bytes),
                  let info=try? inspector.inspect(url),info.usable else { continue }
            result.samples[url.path]=info
        }
        try Task.checkCancellation();return result
    }
}
