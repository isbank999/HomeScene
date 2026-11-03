import XCTest
import CoreFoundation

final class HomeControlCenterTests:XCTestCase {
    private let policy=HomeControlPolicy(powerType:"power",activeType:"active")
    private func c(_ id:ControlID?=nil,type:String="power",service:String="light",name:String="同名灯",room:String="客厅",reachable:Bool=true,readable:Bool=true,writable:Bool=true,value:NSNumber?=true)->DeviceControl {
        .init(id:id ?? .init(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID()),homeName:"家",name:name,room:room,type:type,serviceType:service,reachable:reachable,readable:readable,writable:writable,value:value)
    }
    private func status(_ control:DeviceControl?,ready:Bool=true,authorized:Bool=true,busy:Bool=false,reading:Bool=false,error:String?=nil,age:Double?=0,identity:Bool=true)->HomeControlStatus {
        let now=Date(timeIntervalSince1970:1000)
        return .evaluate(control:control,ready:ready,authorized:authorized,busy:busy,reading:reading,error:error,updatedAt:age.map { now.addingTimeInterval(-$0) },now:now,policy:policy,identityMatches:identity)
    }
    func testStatusPriorityAndRecoveryNeverEnableUnavailableTarget() {
        XCTAssertEqual(status(c(),ready:false).kind,.loading);XCTAssertEqual(status(nil,authorized:false).kind,.denied)
        XCTAssertEqual(status(nil).kind,.missing);XCTAssertEqual(status(c(),identity:false).kind,.missing)
        XCTAssertEqual(status(c(type:"temperature")).kind,.unsupported);XCTAssertEqual(status(c(readable:false)).kind,.unsupported)
        for s in [status(c(),ready:false),status(c(),authorized:false),status(nil),status(c(),identity:false),status(c(reachable:false)),status(c(),busy:true)] { XCTAssertFalse(s.canSet);XCTAssertFalse(s.canRead) }
        XCTAssertEqual(status(c(reachable:false),busy:true).kind,.offline)
        XCTAssertEqual(status(c(),busy:true,reading:true).kind,.reading)
    }
    func testFreshnessShowsLastKnownWithoutPretendingItsCurrent() {
        XCTAssertEqual(status(c()).kind,.on);XCTAssertEqual(status(c(value:false)).kind,.off)
        XCTAssertEqual(status(c(),age:91).kind,.stale);XCTAssertEqual(status(c(),age:nil).kind,.stale)
        XCTAssertEqual(status(c(),age:-6).kind,.stale);XCTAssertEqual(status(c(),age:90).kind,.on)
        XCTAssertTrue(status(c(),age:91).title.contains("上次"));XCTAssertTrue(status(c(),age:91).canSet)
        XCTAssertEqual(status(c(value:2)).kind,.unknown);XCTAssertEqual(status(c(value:nil)).kind,.unknown)
        XCTAssertEqual(status(c(),error:"timeout").kind,.failed);XCTAssertTrue(status(c(),error:"timeout").canRead)
    }
    func testExplicitActionRequiresFullIdentityAndExactTypeInsteadOfDeviceName() {
        let original=c(),action=HomeControlAction(original,enabled:false)
        XCTAssertTrue(action.matches(original,policy:policy));XCTAssertFalse(action.enabled)
        XCTAssertFalse(action.matches(c(),policy:policy));XCTAssertFalse(action.matches(c(original.id,type:"active"),policy:policy))
        XCTAssertFalse(action.matches(c(original.id,service:"outlet"),policy:policy));XCTAssertFalse(action.matches(c(original.id,writable:false),policy:policy))
    }
    func testRefreshAllowsParallelReadsButNeverMixesWithSameServiceWriteOrPlan() {
        let a=c().id,b=ControlID(home:a.home,accessory:a.accessory,service:a.service,characteristic:UUID()),other=c().id
        XCTAssertTrue(HomeControlTraffic.canRefresh(b,commands:[a],statusReads:[a],adjustments:[]))
        XCTAssertFalse(HomeControlTraffic.canRefresh(a,commands:[a],statusReads:[a],adjustments:[]))
        XCTAssertFalse(HomeControlTraffic.canRefresh(b,commands:[a],statusReads:[],adjustments:[]))
        XCTAssertFalse(HomeControlTraffic.canRefresh(b,commands:[],statusReads:[],adjustments:[a]))
        XCTAssertTrue(HomeControlTraffic.canRefresh(b,commands:[other],statusReads:[],adjustments:[]))
    }
    @MainActor func testFavoritesInitializationReadOnlySaveReopenOrderContextAndRemove()throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
        let store=HomeControlFavorites(directory:root),ctx=UUID().uuidString,other=UUID().uuidString,a=c(name:"A"),b=c(name:"B"),d=c(name:"C")
        XCTAssertFalse(FileManager.default.fileExists(atPath:root.path))
        for (device,context) in [(a,ctx),(d,other),(b,ctx)] { XCTAssertTrue(store.add(device,contextID:context,policy:policy,expectedRevision:store.document.revision)) }
        let revision=store.document.revision;XCTAssertTrue(store.add(a,contextID:ctx,policy:policy,expectedRevision:revision));XCTAssertEqual(store.document.revision,revision)
        let first=try XCTUnwrap(store.items(contextID:ctx).first);XCTAssertTrue(store.move(first.id,by:1,contextID:ctx,expectedRevision:revision));XCTAssertEqual(store.items(contextID:ctx).map(\.name),["B","A"])
        XCTAssertEqual(store.items(contextID:other).map(\.name),["C"]);XCTAssertFalse(store.move(first.id,by:Int.min,contextID:ctx,expectedRevision:store.document.revision))
        let reopened=HomeControlFavorites(directory:root);XCTAssertEqual(reopened.document,store.document)
        XCTAssertFalse(reopened.remove(first.id,contextID:other,expectedRevision:reopened.document.revision))
        XCTAssertTrue(reopened.remove(first.id,contextID:ctx,expectedRevision:reopened.document.revision));XCTAssertEqual(HomeControlFavorites(directory:root).items(contextID:ctx).map(\.name),["B"])
    }
    @MainActor func testFavoritesRejectStaleInvalidAndSymlinkWithoutOverwriting()throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
        let a=HomeControlFavorites(directory:root),b=HomeControlFavorites(directory:root),ctx=UUID().uuidString
        XCTAssertTrue(a.add(c(),contextID:ctx,policy:policy,expectedRevision:0));let bytes=try Data(contentsOf:a.file)
        XCTAssertFalse(b.add(c(),contextID:ctx,policy:policy,expectedRevision:0));XCTAssertFalse(a.add(c(type:"temperature"),contextID:ctx,policy:policy,expectedRevision:a.document.revision))
        XCTAssertFalse(a.add(c(),contextID:"bad",policy:policy,expectedRevision:a.document.revision));XCTAssertEqual(try Data(contentsOf:a.file),bytes)
        let source=root.appendingPathComponent("original.json");try FileManager.default.moveItem(at:a.file,to:source);try FileManager.default.createSymbolicLink(at:a.file,withDestinationURL:source)
        XCTAssertNotNil(HomeControlFavorites(directory:root).error);XCTAssertFalse(a.add(c(),contextID:ctx,policy:policy,expectedRevision:a.document.revision));XCTAssertEqual(try Data(contentsOf:source),bytes)
    }
    @MainActor func testFilteringPreservesMissingFavoritesAndNeverMatchesByName()throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
        let store=HomeControlFavorites(directory:root),ctx=UUID().uuidString,original=c(),sameName=c(),desk=c(name:"Desk lamp",room:"书房")
        XCTAssertTrue(store.add(original,contextID:ctx,policy:policy,expectedRevision:0));let saved=store.items(contextID:ctx)
        let favorites=HomeControlCenterItem.items(controls:[sameName,desk],favorites:saved,policy:policy,favoritesOnly:true,search:"",homeID:nil,room:nil)
        XCTAssertEqual(favorites.count,1);XCTAssertNil(favorites[0].control);XCTAssertEqual(favorites[0].id,original.id);XCTAssertFalse(favorites[0].identityMatches)
        let search=HomeControlCenterItem.items(controls:[sameName,desk],favorites:saved,policy:policy,favoritesOnly:false,search:"desk",homeID:desk.id.home,room:"书房")
        XCTAssertEqual(search.map(\.id),[desk.id])
        let changed=HomeControlCenterItem.items(controls:[c(original.id,type:"active")],favorites:saved,policy:policy,favoritesOnly:true,search:"",homeID:nil,room:nil)
        XCTAssertFalse(changed[0].identityMatches)
    }
    @MainActor func testFavoriteLimitValidationAndReadOnlyCapabilities()throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
        let store=HomeControlFavorites(directory:root),ctx=UUID().uuidString
        XCTAssertFalse(store.add(c(readable:false),contextID:ctx,policy:policy,expectedRevision:0));XCTAssertFalse(FileManager.default.fileExists(atPath:root.path))
        var doc=HomeControlFavoritesDocument();doc.items=(0..<101).map { i in let d=c(name:"\(i)");return .init(contextID:ctx,control:d.id,type:d.type,serviceType:d.serviceType,name:d.name,homeName:d.homeName,room:d.room) };XCTAssertFalse(doc.isValid)
        doc.items=[doc.items[0],doc.items[0]];XCTAssertFalse(doc.isValid)
    }
    @MainActor func testReadOnlyReadsOnceAndNeverCallsWriteOrConfirmationPhase()async {
        let executor=ControlCommandExecutor(),key=c().id,done=expectation(description:"read");var reads=0,phases:[ControlCommandPhase]=[]
        executor.submit(key,intent:.readOnly,availability:{ nil },read:{ reads+=1;return true },write:{ _ in XCTFail("status refresh must never write") },onPhase:{ phases.append($0) },completion:{ result in
            if case .success(let actual)=result { XCTAssertEqual(actual?.boolValue,true) } else { XCTFail() };done.fulfill()
        });await fulfillment(of:[done],timeout:2);XCTAssertEqual(reads,1);XCTAssertEqual(phases,[.reading]);XCTAssertTrue(executor.busy.isEmpty)
    }
    @MainActor func testReadOnlyPermissionAndUnknownValueFailWithoutWrite()async {
        let executor=ControlCommandExecutor(),denied=expectation(description:"denied"),unknown=expectation(description:"unknown")
        executor.submit(c().id,intent:.readOnly,availability:{ .permissionDenied },read:{ XCTFail();return nil },write:{ _ in XCTFail() },completion:{ result in if case .success=result { XCTFail() };denied.fulfill() })
        executor.submit(c().id,intent:.readOnly,availability:{ nil },read:{ NSNumber(value:Double.nan) },write:{ _ in XCTFail() },completion:{ result in if case .success=result { XCTFail() };unknown.fulfill() })
        await fulfillment(of:[denied,unknown],timeout:2)
    }
    @MainActor func testReadOnlyTimeoutSuppressesLateResponseAndAllowsAnotherRead()async {
        let executor=ControlCommandExecutor(),key=c().id,entered=expectation(description:"read started"),expired=expectation(description:"expired"),fresh=expectation(description:"new read");var continuation:CheckedContinuation<NSNumber?,Never>?,completionCount=0
        executor.submit(key,intent:.readOnly,timeoutSeconds:0.03,availability:{ nil },read:{ await withCheckedContinuation { continuation=$0;entered.fulfill() } },write:{ _ in XCTFail() },completion:{ result in completionCount+=1;if case .success=result { XCTFail() };expired.fulfill() })
        await fulfillment(of:[entered,expired],timeout:2);XCTAssertTrue(executor.busy.isEmpty)
        executor.submit(key,intent:.readOnly,availability:{ nil },read:{ false },write:{ _ in XCTFail() },completion:{ result in completionCount+=1;if case .success(let actual)=result { XCTAssertEqual(actual?.boolValue,false) } else { XCTFail() };fresh.fulfill() })
        continuation?.resume(returning:true);await fulfillment(of:[fresh],timeout:2);await Task.yield();XCTAssertEqual(completionCount,2)
    }
    @MainActor func testReadOnlyRevocationAfterResponseCannotPublishSuccess()async {
        let executor=ControlCommandExecutor(),key=c().id,done=expectation(description:"revoked");var authorized=true
        executor.submit(key,intent:.readOnly,availability:{ authorized ? nil:.permissionDenied },read:{ authorized=false;return true },write:{ _ in XCTFail() },completion:{ result in if case .success=result { XCTFail() };done.fulfill() })
        await fulfillment(of:[done],timeout:2)
    }
    @MainActor func testExplicitSetUsesRequestedPowerTypeAndOnlyReadsAfterWrite()async {
        for active in [false,true] {
            let executor=ControlCommandExecutor(),key=c().id,done=expectation(description:"set");var events:[String]=[]
            executor.submit(key,intent:.setPower(true,active:active),availability:{ nil },read:{ events.append("read");return false },write:{ value in
                events.append("write");XCTAssertEqual(value.intValue,1);XCTAssertEqual(CFGetTypeID(value),active ? CFNumberGetTypeID():CFBooleanGetTypeID())
            },completion:{ result in if case .success(let actual)=result { XCTAssertEqual(actual?.boolValue,false) } else { XCTFail() };done.fulfill() })
            await fulfillment(of:[done],timeout:2);XCTAssertEqual(events,["write","read"])
        }
    }
    @MainActor func testExplicitSetInvalidReadbackStaysUnconfirmedAndOfflineNeverWrites()async {
        let executor=ControlCommandExecutor(),a=expectation(description:"bad read"),b=expectation(description:"offline");var writes=0
        executor.submit(c().id,intent:.setPower(false,active:false),availability:{ nil },read:{ 2 },write:{ _ in writes+=1 },completion:{ result in if case .success=result { XCTFail() };a.fulfill() })
        executor.submit(c().id,intent:.setPower(false,active:true),availability:{ .offline },read:{ XCTFail();return nil },write:{ _ in XCTFail() },completion:{ result in if case .success=result { XCTFail() };b.fulfill() })
        await fulfillment(of:[a,b],timeout:2);XCTAssertEqual(writes,1)
    }
}
