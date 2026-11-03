import Foundation
extension SceneStore {
    var hasPreviousScene: Bool { FileManager.default.fileExists(atPath:directory.appendingPathComponent(".saved-scenes/latest.txt").path) }
    func archiveCurrentScene() throws {
        guard modelURL != nil || !document.points.isEmpty else { return }
        let history=directory.appendingPathComponent(".saved-scenes")
        try FileManager.default.createDirectory(at:history,withIntermediateDirectories:true)
        let name=UUID().uuidString, target=history.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at:target,withIntermediateDirectories:true)
            try JSONEncoder().encode(document.validated()).write(to:target.appendingPathComponent("scene.json"),options:.atomic)
            for file in exportFiles where file.lastPathComponent != "scene.json" { try FileManager.default.copyItem(at:file,to:target.appendingPathComponent(file.lastPathComponent)) }
            try Data(name.utf8).write(to:history.appendingPathComponent("latest.txt"),options:.atomic)
        } catch { try? FileManager.default.removeItem(at:target); throw error }
    }
    func preparePreviousScene() {
        do {
            let history=directory.appendingPathComponent(".saved-scenes")
            let name=try String(contentsOf:history.appendingPathComponent("latest.txt"),encoding:.utf8)
            guard UUID(uuidString:name) != nil else { throw SceneTransferError.invalidManifest }
            let root=history.appendingPathComponent(name)
            let old=try JSONDecoder().decode(SceneDocument.self,from:Data(contentsOf:root.appendingPathComponent("scene.json"))).validated()
            prepareImport([root.appendingPathComponent("scene.json"),root.appendingPathComponent(old.modelFile),root.appendingPathComponent(old.modelFile+".json")])
        } catch { self.error="无法读取上次房间备份：\(error.localizedDescription)；当前房间已保留" }
    }
}
