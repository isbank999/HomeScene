import SwiftUI

struct FurnitureImportSource:Identifiable {
    let id=UUID()
    let url:URL
    let object:SceneObject
    let title:String
    let issue:FurnitureScanIssue
}
struct FurnitureModelImportView:View {
    @ObservedObject var project:WholeHomeStore
    let roomID:UUID
    let source:FurnitureImportSource
    let scanDigest:String
    @State private var folder:URL?
    @State private var staged:URL?
    @State private var ready=false
    @State private var saving=false
    @State private var error:String?
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:14) {
                    Text("导入到："+source.title).font(.headline)
                    if let staged { FurnitureModelPreview(url:staged,onReady:{ ready=$0 }) }
                    else if error == nil { ProgressView("正在复制并检查模型…") }
                    Text("先转动检查模型。保存后可在草稿详情点“放回房间 / 调整摆放”，确认前不替换原家具。")
                        .font(.caption).foregroundStyle(.secondary)
                    if let error=error ?? project.error { Text(error).foregroundStyle(.red) }
                }.padding()
            }.navigationTitle("导入家具 USDZ")
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() }.disabled(saving) }
                ToolbarItem(placement:.confirmationAction) { Button("保存为草稿") { save() }.disabled(!ready || staged == nil || saving) }
            }
        }.interactiveDismissDisabled(saving)
        .task(id:source.id) {
            let directory=FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0].appendingPathComponent("FurnitureImports").appendingPathComponent(UUID().uuidString)
            let target=directory.appendingPathComponent("furniture.usdz")
            let access=source.url.startAccessingSecurityScopedResource();var retained=false
            defer { if access { source.url.stopAccessingSecurityScopedResource() };if !retained { try? FileManager.default.removeItem(at:directory) } }
            do {
                let url=source.url
                try await Task.detached(priority:.userInitiated) {
                    try FurnitureModelFiles.validate(url)
                    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
                    try FileManager.default.copyItem(at:url,to:target)
                    try FurnitureModelFiles.validate(target)
                }.value
                guard !Task.isCancelled else { return }
                folder=directory;staged=target;retained=true
            } catch { if !Task.isCancelled { self.error="模型导入失败：\(error.localizedDescription)；原家具保留" } }
        }.onDisappear { if let folder { try? FileManager.default.removeItem(at:folder) } }
    }
    private func save() {
        guard ready,!saving,let staged else { return };saving=true
        Task { @MainActor in
            defer { saving=false }
            do {
                let digest=try await Task.detached(priority:.userInitiated) { try SceneAssetDigests.hash(staged) }.value
                let record=FurnitureModelRecord(id:UUID(),objectID:source.object.id,sourceScanDigest:scanDigest,title:source.title,issue:source.issue,digest:digest,sourceDimensions:source.object.dimensions,imageCount:0,createdAt:Date(),imported:true)
                if project.saveFurnitureModel(record,from:staged,roomID:roomID) { dismiss() }
            } catch { self.error="模型未保存：\(error.localizedDescription)" }
        }
    }
}
