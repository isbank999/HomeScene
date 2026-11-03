import Foundation

/// The manifest is small. Original sensor images are separate, unreferenced
/// USDZ entries and are copied/hashed as files, never base64-expanded together.
struct NativeAreaSensorArchive:Sendable {
    static let entry="HomeSceneAreaCaptureV2.usda",key="homesceneAreaCaptureV2"
    static let imagePrefix="AreaCapture/Images/"
    static let maximumShots=128,maximumRawBytes=300_000_000,maximumImageBytes=10_000_000,maximumManifestBytes=1_000_000
    struct Image:Codable,Sendable { let name:String,digest:String,size:Int,info:NativeAreaSampleInfo }
    struct Record:Codable,Sendable { let version:Int,coordinateSpace:String,images:[Image] }
    let record:Record,layer:Data,imagesDirectory:URL
    var digest:String { ScanReferenceFrame.hash(layer) }
    var cameras:[NativeCameraAlignment.Camera] {
        record.images.compactMap { image in image.info.usable ? image.info.camera.map { .init(name:image.name,transform:$0) }:nil }
    }
    static func imageName(_ name:String)->Bool {
        !name.contains("/") && ScanStructureArchive.validName(name) &&
        ["heic","heif","jpg","jpeg"].contains((name as NSString).pathExtension.lowercased())
    }
    static func prepare(images:URL,inspector:any NativeAreaSampleInspecting=SystemNativeAreaSampleInspector())throws->Self {
        let a=try images.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard a.isDirectory==true,a.isSymbolicLink != true else { throw NativeRoomFailure.insufficient }
        let files=try FileManager.default.contentsOfDirectory(at:images,includingPropertiesForKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey]).filter { imageName($0.lastPathComponent) }.sorted { $0.lastPathComponent<$1.lastPathComponent }
        guard (6...maximumShots).contains(files.count) else { throw NativeRoomFailure.insufficient }
        var records=[Image](),total=0
        for file in files {
            try Task.checkCancellation()
            let attrs=try file.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
            guard attrs.isRegularFile==true,attrs.isSymbolicLink != true,let size=attrs.fileSize,
                  (1...maximumImageBytes).contains(size),total<=maximumRawBytes-size else { throw SolidScanMeshError.limit }
            let digest=try SceneAssetDigests.hash(file),info=try inspector.inspect(file)
            guard try SceneAssetDigests.hash(file)==digest else { throw NativeRoomFailure.changed }
            records.append(.init(name:file.lastPathComponent,digest:digest,size:size,info:info));total+=size
        }
        return try make(record:.init(version:2,coordinateSpace:"objectCaptureSession",images:records),images:images)
    }
    private static func validate(_ record:Record)throws {
        let images=record.images,usable=images.filter { $0.info.usable }
        guard record.version==2,record.coordinateSpace=="objectCaptureSession",(6...maximumShots).contains(images.count),
              Set(images.map(\.name)).count==images.count,
              images.allSatisfy({ imageName($0.name) && SceneObjectCatalog.isDigest($0.digest) && (1...maximumImageBytes).contains($0.size) }),
              images.reduce(0,{ $0+$1.size })<=maximumRawBytes,
              usable.count>=6,usable.count*10>=images.count*7,Set(usable.compactMap { $0.info.sessionID }).count==1 else { throw NativeRoomFailure.insufficient }
    }
    private static func make(record:Record,images:URL)throws->Self {
        try validate(record)
        let encoder=PropertyListEncoder();encoder.outputFormat = .binary
        let bytes=try encoder.encode(record)
        let layer=Data(("#usda 1.0\n( customLayerData = { string homesceneAreaIndexV2 = \""+bytes.base64EncodedString()+"\" } )\n").utf8)
        guard layer.count<=maximumManifestBytes else { throw SolidScanMeshError.limit }
        return .init(record:record,layer:layer,imagesDirectory:images)
    }
    static func read(extracted:URL,root:Data)throws->Self? {
        guard let text=String(data:root.prefix(256000),encoding:.utf8),let start=text.range(of:"string \(key) = \"")?.upperBound else { return nil }
        guard let end=text[start...].firstIndex(of:"\"") else { throw SolidScanMeshError.encoding }
        let file=extracted.appendingPathComponent(entry),attrs=try file.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey,.isSymbolicLinkKey])
        guard attrs.isRegularFile==true,attrs.isSymbolicLink != true,let size=attrs.fileSize,(1...maximumManifestBytes).contains(size) else { throw SolidScanMeshError.limit }
        let layer=try Data(contentsOf:file)
        guard ScanReferenceFrame.hash(layer)==String(text[start..<end]) else { throw SolidScanMeshError.invalidGeometry }
        let open=Data("#usda 1.0\n( customLayerData = { string homesceneAreaIndexV2 = \"".utf8),close=Data("\" } )\n".utf8)
        guard layer.starts(with:open),layer.suffix(close.count)==close,
              let bytes=Data(base64Encoded:layer.dropFirst(open.count).dropLast(close.count)) else { throw SolidScanMeshError.encoding }
        let record=try PropertyListDecoder().decode(Record.self,from:bytes);try validate(record)
        let value=Self(record:record,layer:layer,imagesDirectory:extracted.appendingPathComponent(imagePrefix))
        try value.verifyFiles();return value
    }
    func verifyFiles()throws {
        let a=try imagesDirectory.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
        guard a.isDirectory==true,a.isSymbolicLink != true else { throw NativeRoomFailure.changed }
        for image in record.images {
            try Task.checkCancellation()
            let url=imagesDirectory.appendingPathComponent(image.name),attrs=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
            guard attrs.isRegularFile==true,attrs.isSymbolicLink != true,attrs.fileSize==image.size,
                  try SceneAssetDigests.hash(url)==image.digest else { throw NativeRoomFailure.changed }
        }
        let names=try FileManager.default.contentsOfDirectory(atPath:imagesDirectory.path)
        guard Set(names)==Set(record.images.map(\.name)) else { throw NativeRoomFailure.changed }
    }
    func restore(to directory:URL)throws->Self {
        guard !FileManager.default.fileExists(atPath:directory.path) else { throw SolidScanMeshError.destination }
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        do {
            for image in record.images {
                try Task.checkCancellation()
                try FileManager.default.copyItem(at:imagesDirectory.appendingPathComponent(image.name),to:directory.appendingPathComponent(image.name))
            }
            let copy=Self(record:record,layer:layer,imagesDirectory:directory);try copy.verifyFiles();return copy
        } catch { try? FileManager.default.removeItem(at:directory);throw error }
    }
    func archiveFiles(manifestAt url:URL)throws->[(name:String,url:URL)] {
        try verifyFiles();try layer.write(to:url,options:.atomic)
        return [(Self.entry,url)]+record.images.map { (Self.imagePrefix+$0.name,imagesDirectory.appendingPathComponent($0.name)) }
    }
}

/// Limits are resource stops, never evidence that a room is fully observed.
enum NativeAreaCaptureBudget {
    static let reserveBytes=30_000_000
    static func mustStop(shots:Int,sdkMaximum:Int,rawBytes:Int)->Bool {
        shots>=max(1,min(NativeAreaSensorArchive.maximumShots,sdkMaximum)-1) ||
        rawBytes>=NativeAreaSensorArchive.maximumRawBytes-reserveBytes
    }
}

enum SolidScanArchiveLimits {
    static let maximumEntries=256,maximumBytes=402_000_000
    static func recoveryBytes(_ files:[(name:String,size:Int)])throws->Int {
        let manifestNames=[NativeAreaSensorArchive.entry,NativeAreaCompositeArchive.entry]
        let native=files.filter { manifestNames.contains($0.name) || $0.name.hasPrefix(NativeAreaSensorArchive.imagePrefix) }
        let legacy=files.filter { $0.name==SolidScanRecovery.entryName || $0.name==NativeAreaCapturePayload.entry }
        if !native.isEmpty {
            let manifests=native.filter { manifestNames.contains($0.name) },images=native.filter { !manifestNames.contains($0.name) }
            guard legacy.isEmpty,manifests.count==1,(1...NativeAreaSensorArchive.maximumManifestBytes).contains(manifests[0].size),
                  (6...NativeAreaSensorArchive.maximumShots).contains(images.count),
                  images.allSatisfy({ NativeAreaSensorArchive.imageName(String($0.name.dropFirst(NativeAreaSensorArchive.imagePrefix.count))) && (1...NativeAreaSensorArchive.maximumImageBytes).contains($0.size) }),
                  images.reduce(0,{ $0+$1.size })<=NativeAreaSensorArchive.maximumRawBytes else { throw SolidScanMeshError.limit }
            return native.reduce(0) { $0+$1.size }
        }
        let size=legacy.reduce(0) { $0+$1.size }
        guard size<=SolidScanRecovery.maximumLayerBytes else { throw SolidScanMeshError.limit };return size
    }
}
