import Foundation
import CryptoKit

enum ScenePackage {
    static let fileExtension="homescene"
    private static let magic=Data("HSCENE01".utf8)
    private struct Header:Codable { let version:Int;let sizes:[Int];let digests:[String] }
    enum Failure:LocalizedError {
        case invalid,changed
        var errorDescription:String? {
            switch self {
            case .invalid:return "场景包不完整、已损坏或版本不受支持，请重新导出"
            case .changed:return "导出期间场景文件发生变化，请重新导出"
            }
        }
    }
    static func read(_ handle:FileHandle,count:Int)throws->Data {
        guard let data=try handle.read(upToCount:count),data.count == count else { throw Failure.invalid };return data
    }
    static func transfer(_ source:FileHandle,to target:FileHandle,count:Int)throws->String {
        var remaining=count,hash=SHA256()
        while remaining > 0 {
            let bytes=try read(source,count:min(1_048_576,remaining))
            try target.write(contentsOf:bytes);hash.update(data:bytes);remaining -= bytes.count
        }
        return hash.finalize().map { String(format:"%02x",$0) }.joined()
    }
    /// Bounded, streaming container: fixed roles, no archive paths or compression expansion.
    static func create(document:SceneDocument,directory:URL,output:URL)throws {
        var document=try document.validated()
        let model=directory.appendingPathComponent(document.modelFile),scan=directory.appendingPathComponent(document.modelFile+".json")
        let assets=try SceneAssetDigests(modelURL:model,scanURL:scan)
        guard document.assets.map({ $0.model == assets.model && $0.scan == assets.scan }) ?? true else { throw Failure.changed }
        document.assets=assets;document=try document.validated()
        let manifest=try JSONEncoder().encode(document)
        let sizes=[manifest.count,try model.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0,try scan.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 0]
        guard sizes[0] <= 5_000_000,(1...450_000_000).contains(sizes[1]),(1...50_000_000).contains(sizes[2]) else { throw Failure.invalid }
        let header=Header(version:document.schemaVersion,sizes:sizes,digests:[ScanReferenceFrame.hash(manifest),assets.model,assets.scan])
        let encoded=try JSONEncoder().encode(header)
        try FileManager.default.createDirectory(at:output.deletingLastPathComponent(),withIntermediateDirectories:true)
        let temp=output.deletingLastPathComponent().appendingPathComponent(UUID().uuidString+".partial")
        defer { try? FileManager.default.removeItem(at:temp) }
        guard FileManager.default.createFile(atPath:temp.path,contents:nil) else { throw Failure.invalid }
        let target=try FileHandle(forWritingTo:temp);defer { try? target.close() }
        try target.write(contentsOf:magic)
        try target.write(contentsOf:Data((0..<4).map { UInt8((encoded.count >> ($0*8)) & 255) }))
        try target.write(contentsOf:encoded);try target.write(contentsOf:manifest)
        for (index,url) in [model,scan].enumerated() {
            let source=try FileHandle(forReadingFrom:url);defer { try? source.close() }
            guard try transfer(source,to:target,count:sizes[index+1]) == header.digests[index+1],(try source.read(upToCount:1))?.isEmpty != false else { throw Failure.changed }
        }
        try target.synchronize();try target.close()
        try FileManager.default.moveItem(at:temp,to:output)
    }
    private static func containerHeader(_ input:URL,source:FileHandle)throws->Header {
        let values=try input.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard values.isRegularFile == true,values.isSymbolicLink != true,let total=values.fileSize,total <= 506_000_000 else { throw Failure.invalid }
        guard try read(source,count:8) == magic else { throw Failure.invalid }
        let length=try read(source,count:4).enumerated().reduce(0) { $0 | (Int($1.element) << ($1.offset*8)) }
        guard (1...65_536).contains(length) else { throw Failure.invalid }
        let header=try JSONDecoder().decode(Header.self,from:read(source,count:length))
        guard (1...7).contains(header.version),header.sizes.count == 3,header.digests.count == 3,header.digests.allSatisfy(SceneObjectCatalog.isDigest),
              (1...5_000_000).contains(header.sizes[0]),(1...450_000_000).contains(header.sizes[1]),(1...50_000_000).contains(header.sizes[2]),
              total == 12+length+header.sizes.reduce(0,+) else { throw Failure.invalid }
        return header
    }
    private static func validatedManifest(_ bytes:Data,header:Header)throws->SceneDocument {
        guard ScanReferenceFrame.hash(bytes) == header.digests[0] else { throw Failure.invalid }
        let document=try JSONDecoder().decode(SceneDocument.self,from:bytes).validated()
        guard header.version >= document.schemaVersion else { throw Failure.invalid }
        return document
    }
    /// Reads only the bounded manifest, for an already digest-verified outer room entry.
    /// Asset bytes are verified by extract or by the containing whole-home package.
    static func manifest(in input:URL)throws->SceneDocument {
        let source=try FileHandle(forReadingFrom:input);defer { try? source.close() }
        let header=try containerHeader(input,source:source)
        return try validatedManifest(read(source,count:header.sizes[0]),header:header)
    }
    /// Returns a private staging folder. Caller removes it after prepareImport copies its inputs.
    static func extract(_ input:URL,to directory:URL)throws->[URL] {
        let source=try FileHandle(forReadingFrom:input);defer { try? source.close() }
        let header=try containerHeader(input,source:source)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false)
        var success=false
        defer { if !success { try? FileManager.default.removeItem(at:directory) } }
        let urls=["scene.json","model.usdz","scan.json"].map { directory.appendingPathComponent($0) }
        for (index,url) in urls.enumerated() {
            guard FileManager.default.createFile(atPath:url.path,contents:nil) else { throw Failure.invalid }
            let target=try FileHandle(forWritingTo:url);defer { try? target.close() }
            guard try transfer(source,to:target,count:header.sizes[index]) == header.digests[index] else { throw Failure.invalid }
            try target.close()
        }
        guard (try source.read(upToCount:1))?.isEmpty != false else { throw Failure.invalid }
        _=try validatedManifest(Data(contentsOf:urls[0]),header:header)
        success=true;return urls
    }
}

extension SceneStore {
    func prepareSceneInput(_ urls:[URL]) async {
        guard urls.count == 1,let url=urls.first,url.pathExtension.lowercased() == ScenePackage.fileExtension else { prepareImport(urls);return }
        discardImport()
        let ticket=UUID();packageImportTicket=ticket;packageBusy=true
        let accessed=url.startAccessingSecurityScopedResource()
        let stage=directory.appendingPathComponent(".package-"+ticket.uuidString)
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
            try? FileManager.default.removeItem(at:stage)
            if packageImportTicket == ticket { packageImportTicket=nil;packageBusy=false }
        }
        do {
            let files=try await Task.detached(priority:.userInitiated) { try ScenePackage.extract(url,to:stage) }.value
            guard packageImportTicket == ticket,!Task.isCancelled else { return }
            prepareImport(files)
        } catch {
            guard packageImportTicket == ticket else { return }
            self.error="场景包导入失败：\(error.localizedDescription)；当前场景已保留"
        }
    }
}
