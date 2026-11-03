import XCTest
import RealityKit
import Combine
final class RoomModelCacheTests:XCTestCase {
 @MainActor func testRefinementTimeoutShowsRawOnceAndLateResultCannotReplaceOrCacheIt() async throws {
  var decodes=0,refinements=0,callbacks=0
  let raw=Entity();raw.name="raw"
  let cache=RoomModelCache(loader:{ _,complete in decodes+=1;complete(.success(raw));return AnyCancellable {} },refiner:{ entity in
   refinements+=1
   if refinements==1 { try? await Task.sleep(nanoseconds:200_000_000) }
   let copy=entity.clone(recursive:true);copy.name="refined";return copy
  },timeout:0.03)
  let url=URL(fileURLWithPath:"/tmp/"+UUID().uuidString+".usdz")
  var first:Entity?
  cache.load(url,refineSolid:true) { callbacks+=1;first=try? $0.get() }
  try await Task.sleep(nanoseconds:100_000_000)
  XCTAssertEqual(first?.name,"raw");XCTAssertEqual(callbacks,1)
  var retry:Entity?
  cache.load(url,refineSolid:true) { retry=try? $0.get() }
  for _ in 0..<50 { if retry != nil { break };try await Task.sleep(nanoseconds:10_000_000) }
  XCTAssertEqual(retry?.name,"refined");XCTAssertEqual(decodes,2);XCTAssertEqual(callbacks,1)
 }
 @MainActor func testConcurrentRequestsDecodeOnceAndReturnIndependentClones() throws {
  var completions:[RoomModelCache.Completion]=[]
  let cache=RoomModelCache(loader:{ _, completion in completions.append(completion); return AnyCancellable {} })
  let url=URL(fileURLWithPath:"/tmp/"+UUID().uuidString+".usdz")
  var first:Entity?, second:Entity?, third:Entity?
  cache.load(url) { first=try? $0.get() }; cache.load(url) { second=try? $0.get() }
  XCTAssertEqual(completions.count,1)
  let master=Entity(); master.name="original"; let child=Entity();child.name="child"; master.addChild(child)
  completions[0](.success(master))
  XCTAssertNotNil(first); XCTAssertNotNil(second); XCTAssertFalse(first === second)
  first?.name="edited"; first?.children.first?.name="edited child"
  cache.load(url) { third=try? $0.get() }
  XCTAssertEqual(completions.count,1); XCTAssertEqual(third?.name,"original"); XCTAssertEqual(third?.children.first?.name,"child")
 }
 @MainActor func testFailureCanRetryAndOldResultCannotCompleteNewAttempt() {
  var completions:[RoomModelCache.Completion]=[]
  let cache=RoomModelCache(loader:{ _, completion in completions.append(completion);return AnyCancellable {} })
  let url=URL(fileURLWithPath:"/tmp/"+UUID().uuidString+".usdz")
  var succeeded=false
  cache.load(url) { _ in }
  completions[0](.failure(CocoaError(.fileReadCorruptFile)))
  cache.load(url) { if case .success = $0 { succeeded=true } }
  XCTAssertEqual(completions.count,2)
  completions[0](.success(Entity())); XCTAssertFalse(succeeded)
  completions[1](.success(Entity())); XCTAssertTrue(succeeded)
 }
 @MainActor func testChangedFileAndEvictionTriggerNewDecode() throws {
  var count=0
  let cache=RoomModelCache(loader:{ _, complete in count+=1; complete(.success(Entity()));return AnyCancellable {} })
  let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at:url) }
  try Data([1]).write(to:url)
  cache.load(url) { _ in }; cache.load(url) { _ in }; XCTAssertEqual(count,1)
  try Data([1,2]).write(to:url)
  cache.load(url) { _ in }; XCTAssertEqual(count,2)
  cache.load(URL(fileURLWithPath:"/tmp/"+UUID().uuidString)) { _ in }
  cache.load(URL(fileURLWithPath:"/tmp/"+UUID().uuidString)) { _ in }
  cache.load(url) { _ in }; XCTAssertEqual(count,5)
 }
}
