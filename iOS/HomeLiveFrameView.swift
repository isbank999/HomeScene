#if !targetEnvironment(macCatalyst)
import SwiftUI
import ARKit
import CoreImage

/// Displays the existing session's pixels without taking its delegate or running/resetting it.
struct HomeLiveFrameView:UIViewRepresentable {
    let session:ARSession
    func makeUIView(context:Context)->HomeLiveFrameCanvas { HomeLiveFrameCanvas(session:session) }
    func updateUIView(_ view:HomeLiveFrameCanvas,context:Context) {}
    static func dismantleUIView(_ view:HomeLiveFrameCanvas,coordinator:()) { view.stopDisplaying() }
}
final class HomeLiveFrameCanvas:UIView {
    private let session:ARSession
    private let imageView=UIImageView()
    private let imageContext=CIContext(options:[.cacheIntermediates:false])
    private var timer:Timer?
    private var timestamp:TimeInterval?
    init(session:ARSession) {
        self.session=session;super.init(frame:.zero)
        backgroundColor = .black;clipsToBounds=true
        imageView.contentMode = .scaleAspectFill;imageView.clipsToBounds=true;imageView.autoresizingMask=[.flexibleWidth,.flexibleHeight]
        addSubview(imageView)
    }
    required init?(coder:NSCoder) { fatalError("Use init(session:)") }
    override func layoutSubviews() { super.layoutSubviews();imageView.frame=bounds }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        stopDisplaying()
        guard window != nil else { return }
        let timer=Timer(timeInterval:1.0/15,repeats:true) { [weak self] _ in self?.displayFrame() }
        self.timer=timer;RunLoop.main.add(timer,forMode:.common)
    }
    func stopDisplaying() { timer?.invalidate();timer=nil }
    private func displayFrame() {
        guard let frame=session.currentFrame,frame.timestamp != timestamp else { return }
        timestamp=frame.timestamp
        autoreleasepool {
            let raw=CIImage(cvPixelBuffer:frame.capturedImage),scale=min(1,1920/max(raw.extent.width,raw.extent.height))
            let image=raw.transformed(by:CGAffineTransform(scaleX:scale,y:scale))
            guard let cg=imageContext.createCGImage(image,from:image.extent) else { return }
            let orientation=window?.windowScene?.interfaceOrientation
            imageView.image=UIImage(cgImage:cg,scale:1,orientation:orientation == .portrait ? .right:orientation == .portraitUpsideDown ? .left:orientation == .landscapeLeft ? .down:.up)
        }
    }
}
#endif
