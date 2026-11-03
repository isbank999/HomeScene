import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let homeScenePackage=UTType(exportedAs:"com.example.homescene.scene",conformingTo:.data)
}
struct ScenePackageExportView:View {
    @ObservedObject var scene:SceneStore
    var project:WholeHomeStore?=nil
    @Environment(\.dismiss) private var dismiss
    @State private var file:URL?
    @State private var error:String?
    var body:some View {
        NavigationStack {
            VStack(spacing:16) {
                Text(project == nil ? "当前房间包包含原扫描、绑定、自动参考及场景记录。需要保留补充照片、家具草稿、家具修正／清理／补面与显示风格，请改用“导出全屋项目”。" : "全屋包包含已收录房间快照、自动参考、补充照片、家具草稿、已保存摆放／修正／清理／补面／局部修形／配色和显示风格。当前房间若有新改动，请先在全屋项目更新快照。")
                if let file {
                    ShareLink(item:file) { Label("分享场景包 / 存储到文件",systemImage:"square.and.arrow.up") }.buttonStyle(.borderedProminent)
                    Text("接收后可在 Mac 打开此 .homescene 文件，或在 HomeScene 中选择导入。传输自动加编号不影响导入。")
                } else if let error { Text(error).foregroundStyle(.red) }
                else { ProgressView("正在打包场景…") }
            }.padding().navigationTitle(project == nil ? "导出单文件场景包" : "导出全屋资源包")
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("关闭") { dismiss() } } }
        }.task {
            let snapshot=scene.document,directory=scene.directory
            let homeSnapshot=project?.document,homeDirectory=project?.directory
            let output=FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0].appendingPathComponent("HomeSceneExports").appendingPathComponent((project == nil ? "房间-" : "全屋-")+UUID().uuidString+".homescene")
            do {
                try await Task.detached(priority:.userInitiated) { if let homeSnapshot,let homeDirectory { try WholeHomePackage.create(document:homeSnapshot,directory:homeDirectory,output:output) } else { try ScenePackage.create(document:snapshot,directory:directory,output:output) } }.value
                guard !Task.isCancelled else { try? FileManager.default.removeItem(at:output);return }
                file=output
            } catch { self.error=error.localizedDescription }
        }
    }
}
