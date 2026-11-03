import XCTest

final class LampPresetTests:XCTestCase {
    private let policy=FurnitureLampPolicy(powerType:"power",lightServiceType:"light",brightnessType:"brightness",temperatureType:"temperature")
    private func fixture()->(FurnitureLampTarget,[DeviceControl],LampAdjustment) {
        let key=ControlID(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID()),target=FurnitureLampTarget(objectID:UUID(),modelID:UUID(),control:key)
        func item(_ type:String,_ value:NSNumber,_ metadata:ControlNumberMetadata?=nil)->DeviceControl {
            .init(id:type=="power" ? key:.init(home:key.home,accessory:key.accessory,service:key.service,characteristic:UUID()),homeName:"测试家庭",name:"同名灯",room:"测试",type:type,serviceType:"light",reachable:true,readable:true,writable:true,value:value,numberMetadata:metadata)
        }
        let controls=[item("power",true),item("brightness",50),item("temperature",300,.init(minimum:200,maximum:400,step:5))]
        return (target,controls,try! LampPresetSettings(brightness:50,mired:300).plan(target:target,controls:controls,policy:policy))
    }
    func testTemperatureConvertsIntegerMiredAndSliderRunsWarmToCool()throws {
        let scale=try XCTUnwrap(LampTemperatureScale(.init(minimum:200,maximum:400,step:5)))
        XCTAssertEqual(scale.values.count,41);XCTAssertEqual(scale.values.first,400);XCTAssertEqual(scale.values.last,200)
        XCTAssertEqual(LampTemperatureScale.kelvin(250),4000);XCTAssertNil(LampTemperatureScale.kelvin(0));XCTAssertNil(LampTemperatureScale.kelvin(.nan))
        XCTAssertEqual(scale.values[try XCTUnwrap(scale.index(nearestKelvin:4000))],250)
        XCTAssertEqual(scale.values[try XCTUnwrap(scale.index(nearestKelvin:2700))],370)
        XCTAssertEqual(scale.value(at:0),400);XCTAssertNil(scale.value(at:0.5));XCTAssertNil(scale.value(at:.infinity));XCTAssertFalse(scale.contains(301))
    }
    func testTemperatureRequiresRealBoundsAndValidIntegerMetadata()throws {
        XCTAssertNil(LampTemperatureScale(nil))
        for metadata in [ControlNumberMetadata(minimum:nil,maximum:400),.init(minimum:200,maximum:nil),.init(minimum:0,maximum:400),.init(minimum:200,maximum:400,step:0.5),.init(minimum:200.5,maximum:400),.init(minimum:200,maximum:200),.init(minimum:1,maximum:1000000),.init(minimum:200,maximum:400,validValues:[200,.nan]),.init(minimum:200,maximum:400,step:5,validValues:[201,300])] { XCTAssertNil(LampTemperatureScale(metadata)) }
        XCTAssertEqual(LampTemperatureScale(.init(minimum:200,maximum:400,step:5,validValues:[200,300,300,400]))?.values,[400,300,200])
    }
    func testTemperatureResolutionRejectsAnotherServiceDuplicateReadonlyAndCircuits()throws {
        let (target,controls,_)=fixture(),power=controls[0],temp=controls[2],descriptor=try XCTUnwrap(FurnitureLampTemperature.resolve(power:power,controls:controls,policy:policy))
        XCTAssertTrue(descriptor.canSubmit(300,target:target,controls:controls,authorized:true,busy:[],policy:policy));XCTAssertFalse(descriptor.canSubmit(301,target:target,controls:controls,authorized:true,busy:[],policy:policy))
        XCTAssertFalse(descriptor.canSubmit(300,target:target,controls:controls,authorized:false,busy:[],policy:policy));XCTAssertFalse(descriptor.canSubmit(300,target:target,controls:controls,authorized:true,busy:[controls[1].id],policy:policy))
        let other=DeviceControl(id:.init(home:UUID(),accessory:temp.id.accessory,service:temp.id.service,characteristic:UUID()),homeName:temp.homeName,name:temp.name,room:temp.room,type:temp.type,serviceType:temp.serviceType,reachable:true,readable:true,writable:true,value:300,numberMetadata:temp.numberMetadata)
        XCTAssertNil(FurnitureLampTemperature.resolve(power:power,controls:[power,other],policy:policy))
        XCTAssertNil(FurnitureLampTemperature.resolve(power:power,controls:controls+[temp],policy:policy))
        let readOnly=DeviceControl(id:temp.id,homeName:"",name:"",room:"",type:temp.type,serviceType:temp.serviceType,reachable:true,readable:true,writable:false,value:300,numberMetadata:temp.numberMetadata)
        XCTAssertNil(FurnitureLampTemperature.resolve(power:power,controls:[power,readOnly],policy:policy))
        let circuit=DeviceControl(id:power.id,homeName:"",name:"",room:"",type:"power",serviceType:"outlet",reachable:true,readable:true,writable:true,value:true)
        XCTAssertNil(FurnitureLampTemperature.resolve(power:circuit,controls:controls,policy:policy))
    }
    func testPresetSuggestionsSnapToAllowedValuesWithoutGuessingMissingFeatures()throws {
        let (target,controls,_)=fixture(),settings=try LampPresetSettings.suggestion(brightness:80,kelvin:2700,target:target,controls:controls,policy:policy)
        XCTAssertEqual(settings.brightness,80);XCTAssertEqual(settings.mired,370)
        let brightnessOnly=try LampPresetSettings.suggestion(brightness:10,kelvin:2700,target:target,controls:Array(controls.prefix(2)),policy:policy)
        XCTAssertEqual(brightnessOnly.brightness,10);XCTAssertNil(brightnessOnly.mired)
        XCTAssertThrowsError(try LampPresetSettings.suggestion(brightness:50,kelvin:.nan,target:target,controls:controls,policy:policy))
        XCTAssertThrowsError(try settings.plan(target:target,controls:Array(controls.prefix(2)),policy:policy))
        XCTAssertThrowsError(try LampPresetSettings(brightness:50,mired:301).plan(target:target,controls:controls,policy:policy))
    }
    func testPlanRejectsDuplicatesOtherLampInvalidValuesAndPreflightsAllSteps()throws {
        let (target,controls,plan)=fixture();XCTAssertTrue(plan.isValid);XCTAssertEqual(plan.steps.map(\.title),["色温","亮度"])
        XCTAssertTrue(plan.canSubmit(controls:controls,authorized:true,busy:[],policy:policy));XCTAssertFalse(plan.canSubmit(controls:controls,authorized:true,busy:[controls[1].id],policy:policy))
        XCTAssertFalse(LampAdjustment(target:target,steps:[plan.steps[0],plan.steps[0]]).isValid)
        XCTAssertFalse(LampAdjustment(target:fixture().0,steps:plan.steps).isValid)
        XCTAssertThrowsError(try LampPresetSettings(brightness:.infinity).plan(target:target,controls:controls,policy:policy))
        if case .temperature(let d,_)=plan.steps[0] { XCTAssertFalse(LampAdjustment(target:target,steps:[.temperature(d,301)]).isValid) }
        var offline=controls;let c=controls[2];offline[2] = .init(id:c.id,homeName:c.homeName,name:c.name,room:c.room,type:c.type,serviceType:c.serviceType,reachable:false,readable:true,writable:true,value:300,numberMetadata:c.numberMetadata)
        XCTAssertFalse(plan.canSubmit(controls:offline,authorized:true,busy:[],policy:policy))
    }
    @MainActor func testPresetReadIsSideEffectFreeSaveReopenContextAndDeleteStayLocal()throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
        let store=LampPresetStore(directory:root),context=UUID().uuidString,(target,_,_)=fixture(),settings=LampPresetSettings(brightness:50,mired:300)
        XCTAssertFalse(FileManager.default.fileExists(atPath:root.path));XCTAssertTrue(store.save(name:" 阅读 ",settings:settings,contextID:context,power:target.control,expectedRevision:0))
        let reopened=LampPresetStore(directory:root),item=try XCTUnwrap(reopened.presets(contextID:context,power:target.control).first);XCTAssertEqual(item.name,"阅读");XCTAssertEqual(item.settings,settings)
        XCTAssertTrue(reopened.presets(contextID:UUID().uuidString,power:target.control).isEmpty);XCTAssertTrue(reopened.presets(contextID:context,power:fixture().0.control).isEmpty)
        XCTAssertFalse(reopened.remove(item.id,contextID:UUID().uuidString,power:target.control,expectedRevision:reopened.document.revision))
        XCTAssertTrue(reopened.remove(item.id,contextID:context,power:target.control,expectedRevision:reopened.document.revision));XCTAssertTrue(LampPresetStore(directory:root).document.presets.isEmpty)
    }
    @MainActor func testPresetRejectsStaleWindowInvalidDataAndSymlinkWithoutOverwriting()throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
        let a=LampPresetStore(directory:root),b=LampPresetStore(directory:root),key=fixture().0.control,context=UUID().uuidString,settings=LampPresetSettings(brightness:50)
        XCTAssertTrue(a.save(name:"A",settings:settings,contextID:context,power:key,expectedRevision:0));let bytes=try Data(contentsOf:a.file)
        XCTAssertFalse(b.save(name:"B",settings:settings,contextID:context,power:key,expectedRevision:0));XCTAssertEqual(try Data(contentsOf:a.file),bytes)
        XCTAssertFalse(a.save(name:"",settings:settings,contextID:context,power:key,expectedRevision:a.document.revision));XCTAssertFalse(a.save(name:"bad",settings:.init(mired:0),contextID:context,power:key,expectedRevision:a.document.revision));XCTAssertEqual(try Data(contentsOf:a.file),bytes)
        let source=root.appendingPathComponent("original.json");try FileManager.default.moveItem(at:a.file,to:source);try FileManager.default.createSymbolicLink(at:a.file,withDestinationURL:source)
        XCTAssertNotNil(LampPresetStore(directory:root).error);XCTAssertFalse(a.save(name:"C",settings:settings,contextID:context,power:key,expectedRevision:a.document.revision));XCTAssertEqual(try Data(contentsOf:source),bytes)
    }
    @MainActor func testSequenceHoldsReservationAcrossBothWritesAndUsesActualReadbacks()async throws {
        let (_,_,plan)=fixture(),executor=LampAdjustmentExecutor(),done=expectation(description:"done");var events:[String]=[],busy:[Int]=[]
        executor.onBusyChange={ busy.append($0.count) }
        XCTAssertTrue(executor.submit(plan,availability:{ nil },read:{ id in events.append("read"+id.id);return id==plan.steps[0].id ? 295:45 },write:{ id,value in events.append("write"+id.id);XCTAssertTrue(executor.busy.contains(plan.target.control)) },onStep:{ _,_ in XCTAssertFalse(executor.submit(plan,availability:{ nil },read:{ _ in nil },write:{ _,_ in XCTFail() },completion:{ _ in XCTFail() })) },completion:{ outcome in
            XCTAssertNil(outcome.issue);XCTAssertEqual(outcome.confirmed[plan.steps[0].id],295);XCTAssertEqual(outcome.confirmed[plan.steps[1].id],45);XCTAssertTrue(outcome.summary.contains("2/2"));done.fulfill()
        }))
        await fulfillment(of:[done],timeout:3);XCTAssertEqual(busy,[1,0]);XCTAssertEqual(events,["write"+plan.steps[0].id.id,"read"+plan.steps[0].id.id,"write"+plan.steps[1].id.id,"read"+plan.steps[1].id.id]);XCTAssertTrue(executor.busy.isEmpty)
    }
    @MainActor func testSecondStepFailureReportsPartialAndDoesNotInventRollback()async throws {
        let (_,_,plan)=fixture(),executor=LampAdjustmentExecutor(),done=expectation(description:"done");var writes:[ControlID]=[]
        executor.submit(plan,availability:{ nil },read:{ _ in 300 },write:{ id,_ in writes.append(id);if id==plan.steps[1].id { throw NSError(domain:"write failed",code:1) } },completion:{ outcome in
            XCTAssertEqual(outcome.confirmed.count,1);XCTAssertEqual(outcome.unconfirmed,plan.steps[1].id);XCTAssertNotNil(outcome.issue);XCTAssertTrue(outcome.summary.contains("1/2"));done.fulfill()
        });await fulfillment(of:[done],timeout:3);XCTAssertEqual(writes,plan.steps.map(\.id));XCTAssertTrue(executor.busy.isEmpty)
    }
    @MainActor func testInvalidFirstReadbackStopsBeforeBrightness()async throws {
        let (_,_,plan)=fixture(),executor=LampAdjustmentExecutor(),done=expectation(description:"done");var writes=0
        executor.submit(plan,availability:{ nil },read:{ _ in 0 },write:{ _,_ in writes+=1 },completion:{ outcome in XCTAssertTrue(outcome.confirmed.isEmpty);XCTAssertNotNil(outcome.issue);done.fulfill() })
        await fulfillment(of:[done],timeout:3);XCTAssertEqual(writes,1)
    }
    @MainActor func testTargetChangeAfterFirstReadbackStopsNextWrite()async throws {
        let (_,_,plan)=fixture(),executor=LampAdjustmentExecutor(),done=expectation(description:"done");var available=true,writes=0
        executor.submit(plan,availability:{ available ? nil:.targetChanged },read:{ _ in 300 },write:{ _,_ in writes+=1 },onStep:{ _,_ in available=false },completion:{ outcome in XCTAssertEqual(outcome.confirmed.count,1);XCTAssertNotNil(outcome.issue);done.fulfill() })
        await fulfillment(of:[done],timeout:3);XCTAssertEqual(writes,1)
    }
    @MainActor func testDeniedPreflightProducesNoWrites()async throws {
        let (_,_,plan)=fixture(),executor=LampAdjustmentExecutor(),done=expectation(description:"done")
        executor.submit(plan,availability:{ .permissionDenied },read:{ _ in XCTFail();return nil },write:{ _,_ in XCTFail() },completion:{ outcome in XCTAssertTrue(outcome.confirmed.isEmpty);XCTAssertNotNil(outcome.issue);done.fulfill() })
        await fulfillment(of:[done],timeout:3)
    }
    @MainActor func testCancelInFlightReleasesLampAndSuppressesLateCompletion()async throws {
        let (_,_,plan)=fixture(),executor=LampAdjustmentExecutor(),started=expectation(description:"started"),done=expectation(description:"done");var continuation:CheckedContinuation<Void,Never>?,writes=0,completions=0
        executor.submit(plan,availability:{ nil },read:{ _ in XCTFail();return nil },write:{ _,_ in writes+=1;await withCheckedContinuation { continuation=$0;started.fulfill() } },completion:{ outcome in completions+=1;XCTAssertTrue(outcome.confirmed.isEmpty);XCTAssertNotNil(outcome.issue);done.fulfill() })
        await fulfillment(of:[started],timeout:3);executor.cancelAll(issue:.permissionDenied);await fulfillment(of:[done],timeout:3);XCTAssertTrue(executor.busy.isEmpty)
        continuation?.resume();await Task.yield();await Task.yield();XCTAssertEqual(writes,1);XCTAssertEqual(completions,1)
    }
    @MainActor func testCancellationAtReadbackBoundaryKeepsConfirmedResultAndStopsNextWrite()async throws {
        let (_,_,plan)=fixture(),executor=LampAdjustmentExecutor(),done=expectation(description:"done");var writes=0
        executor.submit(plan,availability:{ nil },read:{ _ in 300 },write:{ _,_ in writes+=1 },onStep:{ _,_ in executor.cancelAll(issue:.permissionDenied) },completion:{ outcome in
            XCTAssertEqual(outcome.confirmed.count,1);XCTAssertNil(outcome.unconfirmed);XCTAssertNotNil(outcome.issue);done.fulfill()
        });await fulfillment(of:[done],timeout:3);XCTAssertEqual(writes,1)
    }
    @MainActor func testTimeoutCannotStartLaterStepAndNextSubmissionCanSucceed()async throws {
        let (_,_,plan)=fixture(),executor=LampAdjustmentExecutor(),started=expectation(description:"started"),expired=expectation(description:"expired"),done=expectation(description:"new done");var continuation:CheckedContinuation<Void,Never>?,writes=0
        executor.submit(plan,timeoutSeconds:0.03,availability:{ nil },read:{ _ in XCTFail();return nil },write:{ _,_ in writes+=1;await withCheckedContinuation { continuation=$0;started.fulfill() } },completion:{ outcome in XCTAssertTrue(outcome.issue?.contains("超时")==true);expired.fulfill() })
        await fulfillment(of:[started,expired],timeout:3);XCTAssertTrue(executor.busy.isEmpty);continuation?.resume();await Task.yield()
        XCTAssertTrue(executor.submit(plan,availability:{ nil },read:{ id in id==plan.steps[0].id ? 300:50 },write:{ _,_ in writes+=1 },completion:{ outcome in XCTAssertNil(outcome.issue);XCTAssertEqual(outcome.confirmed.count,2);done.fulfill() }))
        await fulfillment(of:[done],timeout:3);XCTAssertEqual(writes,3)
    }
}
