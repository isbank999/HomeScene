import SwiftUI
import UniformTypeIdentifiers

struct HomeGeneratorConnectionView:View {
    var initial:HomeGeneratorConnection?=nil
    var allowCamera=true
    @Environment(\.dismiss) private var dismiss
    @State private var candidate:HomeGeneratorConnection?
    @State private var importing=false
    @State private var scanning=false
    @State private var busy=false
    @State private var error:String?
    var body:some View {
        NavigationStack {
            VStack(alignment:.leading,spacing:24) {
                Text("连接生成服务").font(.largeTitle.bold())
                Text("开发阶段可连接 Mac 上的 HomeScene 服务。连接本身不上传房间资料，生成前会另行说明范围和费用。") .foregroundStyle(.secondary)
                if let candidate {
                    Label(candidate.url.host ?? "",systemImage:"network").font(.title2)
                    Text("此服务将接收您随后确认提交的户型和照片。请核对它来自您认可的设备。") .foregroundStyle(.secondary)
                    Button("连接此服务") { Task { await connect(candidate) } }.buttonStyle(.borderedProminent).controlSize(.large).disabled(busy)
                }
                #if !targetEnvironment(macCatalyst)
                if allowCamera { Button("扫描服务连接码",systemImage:"qrcode.viewfinder") { scanning=true }.buttonStyle(.bordered).disabled(busy) }
                else { Text("保留扫描机位期间，可导入连接文件。扫码连接可在首页设置中完成。") .font(.caption).foregroundStyle(.secondary) }
                #endif
                Button("导入服务连接文件",systemImage:"square.and.arrow.down") { importing=true }.disabled(busy)
                if busy { ProgressView("正在验证连接…") }
                if let error { Text(error).font(.callout).foregroundStyle(.orange) }
                Spacer()
                Text("连接文件和二维码只含此服务的设备凭证，OpenAI 密钥保留在服务端。") .font(.caption).foregroundStyle(.secondary)
            }.padding(26).frame(maxWidth:650).frame(maxWidth:.infinity).background(HomeShellStyle.canvas.ignoresSafeArea())
                .navigationTitle("生成服务").navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement:.cancellationAction) { Button("关闭") { dismiss() }.disabled(busy) } }
                .task { candidate=initial ?? (try? HomeGeneratorConnection.provided()) ?? HomeGeneratorConnection.load() }
                .fileImporter(isPresented:$importing,allowedContentTypes:[.data,.json]) { result in
                    do {
                        let url=try result.get(),access=url.startAccessingSecurityScopedResource();defer { if access { url.stopAccessingSecurityScopedResource() } }
                        let size=try url.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? 9000;guard size<=8192 else { throw HomeDesignServiceFailure.invalid }
                        candidate=try HomeGeneratorConnection.decode(Data(contentsOf:url));error=nil
                    } catch { self.error="连接文件无法验证，请使用生成服务提供的原文件。" }
                }
                #if !targetEnvironment(macCatalyst)
                .fullScreenCover(isPresented:$scanning) { SceneQRScanner(title:"扫描生成服务连接码",onScan:{ code in
                    scanning=false;do { candidate=try HomeGeneratorConnection.code(code);error=nil } catch { self.error="连接码无法验证，请使用 HomeScene 生成服务的连接码。" }
                }) }
                #endif
                .interactiveDismissDisabled(busy)
        }.tint(HomeShellStyle.accent).preferredColorScheme(.light)
    }
    private func connect(_ value:HomeGeneratorConnection)async {
        busy=true;defer { busy=false };let client=HomeDesignClient(value);defer { client.close() }
        do { _ = try await client.json(HomeGeneratorCapability.self,"v1/capabilities");try value.save();dismiss() }
        catch { self.error="连接验证未通过。请确认服务已运行，连接文件仍有效，并允许本地网络访问。" }
    }
}
