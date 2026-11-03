import XCTest
import MultipeerConnectivity
import CoreImage.CIFilterBuiltins
import Vision
final class SceneQRTransferTests:XCTestCase {
 func testPairingCodePreservesExactPeerIdentity() throws {
  let peer=MCPeerID(displayName:"Test"),now=Date()
  let archived=try NSKeyedArchiver.archivedData(withRootObject:peer,requiringSecureCoding:true)
  let link=SceneQRLink(version:1,peer:archived,token:UUID().uuidString,expires:now.addingTimeInterval(600))
  let decoded=try SceneQRLink.decode(link.encoded(),now:now)
  let recovered=try XCTUnwrap(NSKeyedUnarchiver.unarchivedObject(ofClass:MCPeerID.self,from:decoded.peer))
  XCTAssertEqual(recovered,peer)
  XCTAssertNotEqual(recovered,MCPeerID(displayName:"Test"))
  XCTAssertEqual(decoded.token,link.token)
 }
 func testGeneratedPairingQRCodeCanBeDecoded() throws {
  let data=try NSKeyedArchiver.archivedData(withRootObject:MCPeerID(displayName:"HomeScene-Test"),requiringSecureCoding:true)
  let code=try SceneQRLink(version:1,peer:data,token:UUID().uuidString,expires:Date().addingTimeInterval(600)).encoded()
  let filter=CIFilter.qrCodeGenerator();filter.message=Data(code.utf8);filter.correctionLevel="L"
  let image=try XCTUnwrap(filter.outputImage).transformed(by:CGAffineTransform(scaleX:6,y:6))
  let cg=try XCTUnwrap(CIContext().createCGImage(image,from:image.extent))
  let request=VNDetectBarcodesRequest();request.symbologies=[.qr]
  try VNImageRequestHandler(cgImage:cg).perform([request])
  XCTAssertEqual(request.results?.first?.payloadStringValue,code)
 }
 func testExpiredUnsupportedAndUnboundedCodesAreRejected() throws {
  let now=Date(),peer=try NSKeyedArchiver.archivedData(withRootObject:MCPeerID(displayName:"Test"),requiringSecureCoding:true)
  for link in [SceneQRLink(version:1,peer:peer,token:UUID().uuidString,expires:now.addingTimeInterval(-1)),SceneQRLink(version:2,peer:peer,token:UUID().uuidString,expires:now.addingTimeInterval(30)),SceneQRLink(version:1,peer:peer,token:"bad",expires:now.addingTimeInterval(30)),SceneQRLink(version:1,peer:peer,token:UUID().uuidString,expires:now.addingTimeInterval(900))] {
   XCTAssertThrowsError(try SceneQRLink.decode(link.encoded(),now:now))
  }
  XCTAssertThrowsError(try SceneQRLink.decode("https://example.com"))
  XCTAssertThrowsError(try SceneQRLink.decode("homescene-qr:"+String(repeating:"A",count:5000)))
 }
}
