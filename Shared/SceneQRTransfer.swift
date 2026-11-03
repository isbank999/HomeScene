import Foundation
import MultipeerConnectivity
import Combine

struct SceneQRLink:Codable {
    let version:Int
    let peer:Data
    let token:String
    let expires:Date
    func encoded() throws ->String { "homescene-qr:"+(try JSONEncoder().encode(self)).base64EncodedString() }
    static func decode(_ text:String,now:Date=Date()) throws ->Self {
        guard text.hasPrefix("homescene-qr:"),text.utf8.count <= 4096,
              let data=Data(base64Encoded:String(text.dropFirst("homescene-qr:".count))) else { throw QRTransferError.invalidCode }
        let link=try JSONDecoder().decode(Self.self,from:data)
        guard link.version == 1,link.peer.count <= 2048,UUID(uuidString:link.token) != nil,
              link.expires > now,link.expires.timeIntervalSince(now) <= 660 else { throw QRTransferError.invalidCode }
        return link
    }
}
enum QRTransferError:LocalizedError {
    case invalidCode,network
    var errorDescription:String? { self == .invalidCode ? "二维码无效或已过期，请在接收端重新生成" : "附近连接失败，请检查两端 Wi-Fi、蓝牙及本地网络权限" }
}
private struct QRInvitation:Codable { let token:String;let size:Int }

/// All UI and connection state changes run on the main queue. Framework callbacks marshal here.
final class SceneQRTransport:NSObject,ObservableObject {
    static let service="homescene-xfer"
    @Published var code:String?
    @Published var status="准备连接"
    @Published var receivedURL:URL?
    @Published var fraction:Double=0
    private let peer=MCPeerID(displayName:"HomeScene-"+String(UUID().uuidString.prefix(8)))
    private lazy var session:MCSession = { let s=MCSession(peer:peer,securityIdentity:nil,encryptionPreference:.required);s.delegate=self;return s }()
    private var advertiser:MCNearbyServiceAdvertiser?
    private var browser:MCNearbyServiceBrowser?
    private var token=UUID().uuidString
    private var expires=Date()
    private var expectedPeer:MCPeerID?
    private var acceptedPeer:MCPeerID?
    private var package:URL?
    private var progress:Progress?
    private var running=false
    private var sent=false
    func receive() {
        stop();running=true;token=UUID().uuidString;expires=Date().addingTimeInterval(600)
        do {
            let archived=try NSKeyedArchiver.archivedData(withRootObject:peer,requiringSecureCoding:true)
            code=try SceneQRLink(version:1,peer:archived,token:token,expires:expires).encoded()
            _=session
            let ad=MCNearbyServiceAdvertiser(peer:peer,discoveryInfo:["version":"1"],serviceType:Self.service)
            advertiser=ad;ad.delegate=self;ad.startAdvertisingPeer()
            status="等待手机扫码 · 十分钟有效"
        } catch { status=error.localizedDescription;stop() }
    }
    func send(code:String,file:URL) throws {
        stop()
        let link=try SceneQRLink.decode(code)
        guard let target=try NSKeyedUnarchiver.unarchivedObject(ofClass:MCPeerID.self,from:link.peer),
              let size=try file.resourceValues(forKeys:[.fileSizeKey]).fileSize,(1...506_000_000).contains(size) else { throw QRTransferError.invalidCode }
        running=true;expires=link.expires;token=link.token;expectedPeer=target;package=file;sent=false
        _=session
        let browser=MCNearbyServiceBrowser(peer:peer,serviceType:Self.service)
        self.browser=browser;browser.delegate=self;browser.startBrowsingForPeers();status="正在寻找接收端，请保持两端应用在前台"
    }
    func tick() {
        if running,Date() >= expires { status="二维码已过期，请重新生成";stop();return }
        if let progress { fraction=progress.fractionCompleted }
    }
    func stop() {
        running=false;code=nil
        advertiser?.stopAdvertisingPeer();advertiser=nil
        browser?.stopBrowsingForPeers();browser=nil
        progress?.cancel();progress=nil
        session.disconnect();acceptedPeer=nil;expectedPeer=nil
    }
    private func connected(_ remote:MCPeerID) {
        guard running else { return }
        advertiser?.stopAdvertisingPeer();browser?.stopBrowsingForPeers()
        guard expectedPeer == remote,let package,!sent else { status="已连接，正在接收场景…";return }
        sent=true;status="正在发送场景…"
        progress=session.sendResource(at:package,withName:"scene.homescene",toPeer:remote) { [weak self] error in
            DispatchQueue.main.async {
                guard let self,self.running else { return }
                self.status=error.map { "发送失败："+$0.localizedDescription } ?? "发送完成，请在接收端预览并确认导入"
                self.progress=nil;self.fraction=error == nil ? 1 : 0
            }
        }
    }
}
extension SceneQRTransport:MCNearbyServiceAdvertiserDelegate {
    func advertiser(_ advertiser:MCNearbyServiceAdvertiser,didReceiveInvitationFromPeer peerID:MCPeerID,withContext context:Data?,invitationHandler:@escaping (Bool,MCSession?)->Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self,self.running,Date() < self.expires,self.acceptedPeer == nil,
                  let context,context.count <= 1024,let request=try? JSONDecoder().decode(QRInvitation.self,from:context),
                  request.token == self.token,(1...506_000_000).contains(request.size) else { invitationHandler(false,nil);return }
            self.acceptedPeer=peerID;invitationHandler(true,self.session)
        }
    }
    func advertiser(_ advertiser:MCNearbyServiceAdvertiser,didNotStartAdvertisingPeer error:Error) {
        DispatchQueue.main.async { [weak self] in self?.status="无法接收："+error.localizedDescription }
    }
}
extension SceneQRTransport:MCNearbyServiceBrowserDelegate {
    func browser(_ browser:MCNearbyServiceBrowser,foundPeer peerID:MCPeerID,withDiscoveryInfo info:[String:String]?) {
        DispatchQueue.main.async { [weak self] in
            guard let self,self.running,self.expectedPeer == peerID,self.acceptedPeer == nil,let file=self.package,
                  let size=try? file.resourceValues(forKeys:[.fileSizeKey]).fileSize,
                  let data=try? JSONEncoder().encode(QRInvitation(token:self.token,size:size)) else { return }
            self.acceptedPeer=peerID;browser.invitePeer(peerID,to:self.session,withContext:data,timeout:30);self.status="正在建立加密连接…"
        }
    }
    func browser(_ browser:MCNearbyServiceBrowser,lostPeer peerID:MCPeerID) {}
    func browser(_ browser:MCNearbyServiceBrowser,didNotStartBrowsingForPeers error:Error) {
        DispatchQueue.main.async { [weak self] in self?.status="无法连接："+error.localizedDescription }
    }
}
extension SceneQRTransport:MCSessionDelegate {
    func session(_ session:MCSession,peer peerID:MCPeerID,didChange state:MCSessionState) {
        DispatchQueue.main.async { [weak self] in
            guard let self,self.running,self.acceptedPeer == peerID else { return }
            if state == .connected { self.connected(peerID) }
            else if state == .notConnected,self.receivedURL == nil,self.fraction < 1 { self.status="连接已中断，请关闭后重试" }
        }
    }
    func session(_ session:MCSession,didReceive data:Data,fromPeer peerID:MCPeerID) {}
    func session(_ session:MCSession,didReceive stream:InputStream,withName streamName:String,fromPeer peerID:MCPeerID) {}
    func session(_ session:MCSession,didStartReceivingResourceWithName resourceName:String,fromPeer peerID:MCPeerID,with progress:Progress) {
        DispatchQueue.main.async { [weak self] in
            guard let self,self.running,self.acceptedPeer == peerID,self.receivedURL == nil,resourceName == "scene.homescene",progress.totalUnitCount <= 506_000_000 else { progress.cancel();return }
            self.progress=progress;self.status="正在接收场景…"
        }
    }
    func session(_ session:MCSession,didFinishReceivingResourceWithName resourceName:String,fromPeer peerID:MCPeerID,at localURL:URL?,withError error:Error?) {
        // MCSession's temporary URL is only valid during this callback; copy before returning.
        var copied:URL?
        if error == nil,resourceName == "scene.homescene",let localURL,
           let size=try? localURL.resourceValues(forKeys:[.fileSizeKey]).fileSize,(1...506_000_000).contains(size) {
            let target=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".homescene")
            do { try FileManager.default.copyItem(at:localURL,to:target);copied=target } catch {}
        }
        DispatchQueue.main.async { [weak self] in
            guard let self,self.running,self.acceptedPeer == peerID,self.receivedURL == nil else { if let copied { try? FileManager.default.removeItem(at:copied) };return }
            guard let copied else { self.status="接收失败："+(error?.localizedDescription ?? "文件无效");return }
            self.receivedURL=copied;self.progress=nil;self.fraction=1;self.status="接收完成，正在进入校验预览";self.advertiser?.stopAdvertisingPeer()
        }
    }
}
