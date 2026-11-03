#if !targetEnvironment(macCatalyst)
import SwiftUI
import AVFoundation
struct SceneQRScanner:View {
    var title="扫描 HomeScene 接收码"
    let onScan:(String)->Void
    @Environment(\.dismiss) private var dismiss
    var body:some View {
        NavigationStack {
            QRScannerSurface(onScan:onScan).navigationTitle(title)
                .toolbar { ToolbarItem(placement:.cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}
private struct QRScannerSurface:UIViewControllerRepresentable {
    let onScan:(String)->Void
    func makeUIViewController(context:Context)->QRScannerController { let view=QRScannerController();view.onScan=onScan;return view }
    func updateUIViewController(_ controller:QRScannerController,context:Context) {}
    static func dismantleUIViewController(_ controller:QRScannerController,coordinator:()) { controller.stop() }
}
private final class QRScannerController:UIViewController,AVCaptureMetadataOutputObjectsDelegate {
    var onScan:((String)->Void)?
    private let capture=AVCaptureSession()
    private let queue=DispatchQueue(label:"HomeScene.QRCamera")
    private var preview:AVCaptureVideoPreviewLayer?
    private let message=UILabel()
    private var active=true
    private var found=false
    override func viewDidLoad() {
        super.viewDidLoad();view.backgroundColor = .black
        message.textColor = .white;message.numberOfLines=0;message.textAlignment = .center;message.text="将接收端二维码完整放入镜头"
        view.addSubview(message)
        AVCaptureDevice.requestAccess(for:.video) { [weak self] allowed in
            DispatchQueue.main.async { guard let self,self.active else { return };if allowed { self.configure() } else { self.message.text="请在系统设置中允许 HomeScene 使用相机" } }
        }
    }
    override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews();preview?.frame=view.bounds;message.frame=CGRect(x:16,y:view.bounds.height-100,width:view.bounds.width-32,height:80) }
    private func configure() {
        do {
            guard let camera=AVCaptureDevice.default(for:.video) else { message.text="相机不可用";return }
            let input=try AVCaptureDeviceInput(device:camera),output=AVCaptureMetadataOutput()
            guard capture.canAddInput(input),capture.canAddOutput(output) else { message.text="扫码相机不可用";return }
            capture.addInput(input);capture.addOutput(output);output.setMetadataObjectsDelegate(self,queue:.main);output.metadataObjectTypes=[.qr]
            let preview=AVCaptureVideoPreviewLayer(session:capture);preview.videoGravity = .resizeAspectFill;preview.frame=view.bounds
            self.preview=preview;view.layer.insertSublayer(preview,at:0)
            queue.async { [capture] in capture.startRunning() }
        } catch { message.text=error.localizedDescription }
    }
    func metadataOutput(_ output:AVCaptureMetadataOutput,didOutput metadataObjects:[AVMetadataObject],from connection:AVCaptureConnection) {
        guard active,!found,let code=(metadataObjects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
        guard (try? SceneQRLink.decode(code)) != nil else { message.text="请扫描 HomeScene 中未过期的接收二维码";return }
        found=true;stop();onScan?(code)
    }
    func stop() { active=false;queue.async { [capture] in capture.stopRunning() } }
}
#endif
