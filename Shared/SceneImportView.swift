import SwiftUI
import RealityKit
import Combine

struct SceneImportView: View {
    @ObservedObject var scene: SceneStore
    @ObservedObject var home: HomeStore
    let prepared: PreparedSceneImport
    @State private var modelReady = false
    @State private var legacyLoad: AnyCancellable?
    @State private var modelError: String?
    private var previewDocument: SceneDocument {
        (try? prepared.document.preservingLocalMapping(from: scene.document, contextID: home.bindingContextID)) ?? prepared.document
    }
    private var unresolved: Int {
        previewDocument.resolvedPoints(contextID: home.bindingContextID).filter { point in !home.controls.contains { $0.id == point.control } }.count
    }
    var body: some View {
        NavigationStack {
            Form {
                Section("待导入场景") {
                    RoomViewer(modelURL: prepared.modelURL, points: previewDocument.resolvedPoints(contextID: home.bindingContextID), controls: home.controls,
                               busy: Set(previewDocument.resolvedPoints(contextID: home.bindingContextID).map(\.control)), onTap: { _ in },
                               onError: { modelError = $0; modelReady = false },catalog:previewDocument.catalog,appearance:previewDocument.appearance,cutawayWalls:previewDocument.captureRepresentation == .solidMesh,captureRepresentation:previewDocument.captureRepresentation).frame(height: 240)
                    if let origin=prepared.document.origin { Text("手动估算房间：\(origin.name)") }
                    Text("设备绑定：\(prepared.document.points.count) 个")
                    if let geometry = prepared.document.geometry {
                        Text("房间墙段：\(geometry.walls.count) 段")
                        Text(prepared.document.captureRepresentation == .solidMesh ? "实景模型可直接放置设备，结构核对与尺寸校准可选" : (prepared.document.review?.acceptedAt == nil ? "户型尚未确认" : "保留已有户型确认记录"))
                    } else { Text(prepared.document.solidCapture != nil ? "实体与颜色已保留；房间分类尚未完成，仍可查看并放置设备标记。":"旧扫描没有尺寸摘要；可先在 iPhone 补读后再导出。") }
                    if home.authorized {
                        Text("当前家庭未匹配的绑定：\(unresolved) 个")
                    } else { Text("家庭数据未授权，暂时无法检查设备匹配情况") }
                    Text("导入保留场景坐标和设备标识。未匹配设备显示未知，不能控制；不会按设备名称重新匹配。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    Text("确认后切换到此场景。当前模型文件保留在本机，但列表中的设备位置将使用导入场景的绑定。请先导出当前场景，方便以后恢复。")
                    Button("确认导入并切换场景") { _ = scene.finishImport(prepared, localContextID: home.bindingContextID) }
                        .disabled(!modelReady || modelError != nil)
                    if !modelReady && modelError == nil { ProgressView("正在检查模型…") }
                    if let modelError { Text(modelError).foregroundStyle(.red) }
                    if let error = scene.error { Text(error).foregroundStyle(.red) }
                }
            }.navigationTitle("导入预览")
            .toolbar { Button("取消") { scene.discardImport() } }
            .onDisappear { legacyLoad?.cancel() }
            .task(id: prepared.id) {
                if #available(iOS 18.0, macCatalyst 18.0, *) {
                    do {
                        _ = try await Entity(contentsOf: prepared.modelURL)
                        modelReady = true
                    } catch { modelError = "模型无法加载：\(error.localizedDescription)" }
                } else {
                    legacyLoad = Entity.loadAsync(contentsOf: prepared.modelURL).receive(on: DispatchQueue.main)
                        .sink(receiveCompletion: { completion in
                            if case .failure(let error) = completion { modelError = "模型无法加载：\(error.localizedDescription)" }
                        }, receiveValue: { _ in modelReady = true })
                }
            }
        }
    }
}
