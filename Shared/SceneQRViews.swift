import SwiftUI
import CoreImage.CIFilterBuiltins
import UIKit

struct SceneQRReceiveView:View {
    let onReceive:(URL)->Void
    @StateObject private var transfer=SceneQRTransport()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    var body:some View {
        NavigationStack {
            VStack(spacing:16) {
                Text("用 iPhone HomeScene 的扫码发送功能扫描此二维码。两端保持前台，开启 Wi-Fi 和蓝牙，并允许本地网络访问。")
                if let code=transfer.code,let image=qrImage(code) { Image(uiImage:image).interpolation(.none).resizable().scaledToFit().frame(maxWidth:360,maxHeight:360).accessibilityLabel("场景接收配对二维码") }
                Text(transfer.status)
                if transfer.fraction > 0 { ProgressView(value:transfer.fraction) }
                Button("重新生成二维码") { transfer.receive() }
                Text("可传输当前房间或全屋项目包，不经云端。接收后先校验和预览，再由你确认导入。").font(.caption).foregroundStyle(.secondary)
            }.padding().navigationTitle("二维码接收场景")
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("关闭") { dismiss() } } }
        }.onAppear { transfer.receive() }
        .onReceive(Timer.publish(every:1,on:.main,in:.common).autoconnect()) { _ in transfer.tick() }
        .onChange(of:transfer.receivedURL) { _,url in if let url { onReceive(url);dismiss() } }
        .onChange(of:phase) { _,value in if value == .background { transfer.stop() } }
        .onDisappear { transfer.stop() }
    }
    private func qrImage(_ text:String)->UIImage? {
        let filter=CIFilter.qrCodeGenerator();filter.message=Data(text.utf8);filter.correctionLevel="L"
        guard let output=filter.outputImage?.transformed(by:CGAffineTransform(scaleX:6,y:6)),let cg=CIContext().createCGImage(output,from:output.extent) else { return nil }
        return UIImage(cgImage:cg)
    }
}
#if !targetEnvironment(macCatalyst)
struct SceneQRSendView:View {
    @ObservedObject var scene:SceneStore
    var project:WholeHomeStore?=nil
    @StateObject private var transfer=SceneQRTransport()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @State private var scanning=false
    @State private var working=false
    @State private var error:String?
    @State private var file:URL?
    @State private var job:Task<Void,Never>?
    @State private var pendingCode:String?
    var body:some View {
        NavigationStack {
            VStack(spacing:16) {
                Text("先在 Mac HomeScene 点“二维码接收场景”，再扫描 Mac 的二维码。")
                Text(project == nil ? "发送当前房间的原扫描、绑定和自动参考。补充照片、家具草稿、摆放／修正／清理及显示风格请用“扫码发送全屋项目”。" : "发送已保存房间快照、自动参考、补充照片、家具草稿、摆放／修正／清理及显示风格。当前房间若有新改动，请先更新快照。")
                if let error { Text(error).foregroundStyle(.red) }
                if working { ProgressView("正在生成场景包…") }
                Text(transfer.status)
                if transfer.fraction > 0 { ProgressView(value:transfer.fraction) }
                Button("扫描接收端二维码") { scanning=true }.buttonStyle(.borderedProminent).disabled(working)
            }.padding().navigationTitle(project == nil ? "扫码发送当前场景" : "扫码发送全屋项目")
            .toolbar { ToolbarItem(placement:.cancellationAction) { Button("关闭") { dismiss() } } }
            .sheet(isPresented:$scanning,onDismiss:{ if let code=pendingCode { pendingCode=nil;send(code) } }) {
                SceneQRScanner { code in pendingCode=code;scanning=false }
            }
        }
        .onReceive(Timer.publish(every:1,on:.main,in:.common).autoconnect()) { _ in transfer.tick() }
        .onChange(of:phase) { _,value in if value == .background { job?.cancel();transfer.stop() } }
        .onDisappear { job?.cancel();transfer.stop();if let file { try? FileManager.default.removeItem(at:file) } }
    }
    private func send(_ code:String) {
        job?.cancel();transfer.stop();error=nil
        do { _=try SceneQRLink.decode(code) } catch { self.error=error.localizedDescription;return }
        let snapshot=scene.document,directory=scene.directory
        let homeSnapshot=project?.document,homeDirectory=project?.directory
        let output=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".homescene")
        working=true
        job=Task { @MainActor in
            defer { working=false }
            do {
                try await Task.detached(priority:.userInitiated) { if let homeSnapshot,let homeDirectory { try WholeHomePackage.create(document:homeSnapshot,directory:homeDirectory,output:output) } else { try ScenePackage.create(document:snapshot,directory:directory,output:output) } }.value
                guard !Task.isCancelled else { try? FileManager.default.removeItem(at:output);return }
                if let file { try? FileManager.default.removeItem(at:file) };file=output
                try transfer.send(code:code,file:output)
            } catch { try? FileManager.default.removeItem(at:output);self.error=error.localizedDescription }
        }
    }
}
#endif
