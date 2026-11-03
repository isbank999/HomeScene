import XCTest
import CryptoKit

final class LampParametersTests:XCTestCase {
    private let policy=FurnitureLampPolicy(powerType:"power",lightServiceType:"light",switchServiceType:"switch",outletServiceType:"outlet",brightnessType:"brightness")
    private func control(_ id:ControlID?=nil,type:String="power",service:String="light",value:NSNumber?=true,reachable:Bool=true,readable:Bool=true,writable:Bool=true,metadata:ControlNumberMetadata?=nil)->DeviceControl {
        .init(id:id ?? .init(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID()),homeName:"测试家庭",name:"同名",room:"房间",type:type,serviceType:service,reachable:reachable,readable:readable,writable:writable,value:value,numberMetadata:metadata)
    }
    private func numeric(_ power:DeviceControl,metadata:ControlNumberMetadata?=nil)->DeviceControl { control(.init(home:power.id.home,accessory:power.id.accessory,service:power.id.service,characteristic:UUID()),type:"brightness",value:45,metadata:metadata) }
    func testCircuitRequiresExactSupportedServiceAndExplicitConfirmation() {
        for service in ["switch","outlet"] {
            let device=control(service:service)
            XCTAssertTrue(policy.isCandidate(device));XCTAssertFalse(policy.supports(device));XCTAssertTrue(policy.supports(device,circuitConfirmed:true))
            XCTAssertFalse(FurnitureLampState.evaluate(control:device,authorized:true,busy:false,error:nil,policy:policy).canToggle)
            XCTAssertTrue(FurnitureLampState.evaluate(control:device,authorized:true,busy:false,error:nil,policy:policy,circuitConfirmed:true).canToggle)
        }
        for device in [control(service:"heater"),control(type:"active",service:"switch"),control(service:"outlet",readable:false)] { XCTAssertFalse(policy.supports(device,circuitConfirmed:true)) }
        XCTAssertTrue(policy.supports(control()))
    }
    func testApprovalIsExactPerContextAndRemapRevokesIt()throws {
        let original=control().id,mac=control().id,context=UUID().uuidString,other=UUID().uuidString
        let binding=try FurnitureLampBinding(objectID:UUID(),sourceScanDigest:String(repeating:"a",count:64),control:original).mapped(to:original,contextID:context,circuitConfirmed:true)
        XCTAssertTrue(binding.approvesCircuit(contextID:context));XCTAssertFalse(binding.approvesCircuit(contextID:other))
        let remap=try binding.mapped(to:mac,contextID:context);XCTAssertFalse(remap.approvesCircuit(contextID:context));XCTAssertNil(remap.circuitApprovals)
        var invalid=binding;invalid.circuitApprovals?[context]=mac;XCTAssertFalse(invalid.isValid)
        invalid=binding;invalid.circuitApprovals=["bad":original];XCTAssertFalse(invalid.isValid)
        let otherMap=try binding.mapped(to:mac,contextID:other,circuitConfirmed:true)
        XCTAssertTrue(otherMap.approvesCircuit(contextID:context));XCTAssertTrue(otherMap.approvesCircuit(contextID:other));XCTAssertEqual(otherMap.control,original)
    }
    func testLegacyEncodingHasNoApprovalFieldAndNewFieldsRoundTrip()throws {
        let old=FurnitureLampBinding(objectID:UUID(),sourceScanDigest:String(repeating:"a",count:64),control:control().id),data=try JSONEncoder().encode(old)
        XCTAssertFalse(String(decoding:data,as:UTF8.self).contains("circuitApprovals"));XCTAssertEqual(try JSONDecoder().decode(FurnitureLampBinding.self,from:data),old)
        let binding=try old.mapped(to:old.control,contextID:UUID().uuidString,circuitConfirmed:true)
        XCTAssertEqual(try JSONDecoder().decode(FurnitureLampBinding.self,from:JSONEncoder().encode(binding)),binding)
    }
    func testBrightnessUsesActualRangeStepAndDiscreteValues()throws {
        let standard=try XCTUnwrap(LampBrightnessScale(nil));XCTAssertEqual(standard.values.count,101)
        let scale=try XCTUnwrap(LampBrightnessScale(.init(minimum:20,maximum:82,step:5)))
        XCTAssertEqual(scale.values,[20,25,30,35,40,45,50,55,60,65,70,75,80]);XCTAssertFalse(scale.contains(82));XCTAssertNil(scale.value(at:1.5));XCTAssertNil(scale.value(at:.nan));XCTAssertEqual(scale.index(nearest:44),5)
        let discrete=try XCTUnwrap(LampBrightnessScale(.init(minimum:0,maximum:100,step:5,validValues:[50,10,10,90])))
        XCTAssertEqual(discrete.values,[10,50,90]);XCTAssertEqual(discrete.value(at:1),50);XCTAssertFalse(discrete.contains(20))
        XCTAssertEqual(LampBrightnessScale(.init(minimum:0,maximum:100,step:0.1))?.values.count,1001)
    }
    func testMalformedMetadataCannotOfferAValue() {
        for metadata in [ControlNumberMetadata(minimum:-1,maximum:100,step:1),.init(minimum:0,maximum:101,step:1),.init(minimum:10,maximum:10,step:1),.init(minimum:0,maximum:100,step:0),.init(minimum:0,maximum:100,step:.nan),.init(minimum:0,maximum:100,step:0.000001),.init(minimum:0,maximum:100,step:1,validValues:[]),.init(minimum:0,maximum:100,step:5,validValues:[12,50]),.init(minimum:0,maximum:100,step:1,validValues:[50,.infinity])] {
            XCTAssertNil(LampBrightnessScale(metadata))
        }
    }
    func testBrightnessNeverMatchesNameOrAnotherAccessoryServiceHome()throws {
        let power=control(),number=numeric(power),descriptor=try XCTUnwrap(FurnitureLampBrightness.resolve(power:power,controls:[power,number],policy:policy))
        XCTAssertEqual(descriptor.power,power.id);XCTAssertEqual(descriptor.id,number.id)
        for id in [ControlID(home:UUID(),accessory:power.id.accessory,service:power.id.service,characteristic:UUID()),.init(home:power.id.home,accessory:UUID(),service:power.id.service,characteristic:UUID()),.init(home:power.id.home,accessory:power.id.accessory,service:UUID(),characteristic:UUID())] {
            XCTAssertNil(FurnitureLampBrightness.resolve(power:power,controls:[power,control(id,type:"brightness")],policy:policy))
        }
        XCTAssertNil(FurnitureLampBrightness.resolve(power:power,controls:[power,number,numeric(power)],policy:policy))
        XCTAssertNil(FurnitureLampBrightness.resolve(power:control(power.id,service:"outlet"),controls:[number],policy:policy))
        XCTAssertNil(FurnitureLampBrightness.resolve(power:power,controls:[control(number.id,type:"brightness",writable:false)],policy:policy))
    }
    func testBrightnessSubmissionRechecksTargetPermissionOfflineMetadataAndWholeServiceBusy()throws {
        let power=control(),number=numeric(power),controls=[power,number],descriptor=try XCTUnwrap(FurnitureLampBrightness.resolve(power:power,controls:controls,policy:policy)),target=FurnitureLampTarget(objectID:UUID(),modelID:UUID(),control:power.id)
        func allowed(_ value:Double=45,_ devices:[DeviceControl]?=nil,_ busy:Set<ControlID>=[],authorized:Bool=true,target selected:FurnitureLampTarget?=nil)->Bool { descriptor.canSubmit(value,target:selected ?? target,controls:devices ?? controls,authorized:authorized,busy:busy,policy:policy) }
        XCTAssertTrue(allowed());XCTAssertTrue(allowed(0));XCTAssertFalse(allowed(45.5));XCTAssertFalse(allowed(.nan));XCTAssertFalse(allowed(101));XCTAssertFalse(allowed(authorized:false))
        XCTAssertFalse(allowed(45,nil,[power.id]));XCTAssertFalse(allowed(45,nil,[number.id]));XCTAssertTrue(allowed(45,nil,[control().id]))
        XCTAssertFalse(allowed(45,[control(power.id,reachable:false),number]));XCTAssertFalse(allowed(45,[power,control(number.id,type:"brightness",reachable:false)]))
        XCTAssertFalse(allowed(45,[power,control(number.id,type:"brightness",metadata:.init(minimum:10,maximum:90,step:5))]))
        XCTAssertFalse(allowed(target:.init(objectID:target.objectID,modelID:target.modelID,control:control().id)))
    }
    func testNonBooleanPowerIsUnknownAndDoesNotPretendToBeOn() {
        XCTAssertEqual(FurnitureLampState.evaluate(control:control(value:2),authorized:true,busy:false,error:nil,policy:policy).status,.unknown)
    }
    @MainActor private func fixture(_ root:URL)throws->(WholeHomeStore,SceneDocument) {
        _=try ManualRoomDefinition().buildDraft(in:root.appendingPathComponent("source"));let scene=SceneStore(directory:root.appendingPathComponent("source"));scene.setStructureChecked(true);XCTAssertTrue(scene.acceptScan())
        let project=WholeHomeStore(directory:root.appendingPathComponent("project"));XCTAssertTrue(project.collect(scene,name:"测试"))
        let draft=try FurnitureAdditionDraft.prepare(scene:scene.document,recipe:.init(kind:.floorLamp,palette:.naturalWood,dimensions:FurnitureCatalogKind.floorLamp.defaultDimensions),title:"灯",position:[0,0,0],heading:0,stagingParent:root);defer { draft.discard() }
        XCTAssertTrue(project.saveFurnitureAddition(draft,roomID:project.document.rooms[0].id,expectedRevision:project.document.revision));return (project,scene.document)
    }
    @MainActor func testCircuitProposalRejectsUnconfirmedAndPanelReadDoesNotWrite()throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
        let (project,scene)=try fixture(root),room=project.document.rooms[0],context=UUID().uuidString,id=room.furniturePlacements![0].objectID,device=control(service:"outlet")
        XCTAssertThrowsError(try FurnitureLampProposal.prepare(scene:scene,room:room,objectID:id,selected:device,contextID:context,policy:policy))
        let proposal=try FurnitureLampProposal.prepare(scene:scene,room:room,objectID:id,selected:device,contextID:context,policy:policy,circuitConfirmed:true)
        XCTAssertTrue(project.saveLampBinding(proposal,expectedRevision:project.document.revision));let before=try Data(contentsOf:project.directory.appendingPathComponent("project.json"))
        let panel=project.lampPanelRooms(current:scene,contextID:context);XCTAssertEqual(panel.count,1);XCTAssertTrue(panel[0].targets[0].circuitConfirmed)
        XCTAssertEqual(try Data(contentsOf:project.directory.appendingPathComponent("project.json")),before)
        XCTAssertFalse(project.lampPanelRooms(current:scene,contextID:UUID().uuidString)[0].targets[0].circuitConfirmed)
        var unchecked=scene;unchecked.review?.acceptedAt=nil;XCTAssertTrue(project.lampPanelRooms(current:unchecked,contextID:context)[0].targets.isEmpty)
        XCTAssertNotNil(project.lampPanelRooms(current:unchecked,contextID:context)[0].issue)
        let target=panel[0].targets[0];XCTAssertTrue(project.lampTargetIsCurrent(target,roomID:room.id,current:scene,contextID:context))
        let other=WholeHomeStore(directory:project.directory);var changed=other.document;changed.rooms[0].name="其他窗口已更新";XCTAssertTrue(other.commit(changed))
        XCTAssertFalse(project.lampTargetIsCurrent(target,roomID:room.id,current:scene,contextID:context))
    }
    @MainActor func testV16ReimportKeepsOnlyExactLocalApprovalAndRejectsForgedV15()async throws {
        let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString);defer { try? FileManager.default.removeItem(at:root) }
        let (source,scene)=try fixture(root),room=source.document.rooms[0],objectID=room.furniturePlacements![0].objectID,phoneContext=UUID().uuidString,context=UUID().uuidString,phone=control(service:"switch"),mac=control(service:"outlet")
        func proposal(_ store:WholeHomeStore,_ scene:SceneDocument,_ device:DeviceControl,_ ctx:String)throws->FurnitureLampProposal { try .prepare(scene:scene,room:store.document.rooms[0],objectID:objectID,selected:device,contextID:ctx,policy:policy,circuitConfirmed:true) }
        XCTAssertTrue(source.saveLampBinding(try proposal(source,scene,phone,phoneContext),expectedRevision:source.document.revision))
        let file=root.appendingPathComponent("v16.homescene");try WholeHomePackage.create(document:source.document,directory:source.directory,output:file)
        XCTAssertEqual(try WholeHomePackage.extract(file,to:root.appendingPathComponent("extracted")).version,16)
        let target=WholeHomeStore(directory:root.appendingPathComponent("target"));await target.prepareProjectPackage(file,contextID:context);XCTAssertTrue(target.finishProjectImport(try XCTUnwrap(target.pendingProjectImport)))
        let imported=SceneStore(directory:target.roomDirectory(target.document.rooms[0])).document
        XCTAssertFalse(target.lampTargets(for:imported,contextID:context)[0].circuitConfirmed)
        XCTAssertTrue(target.saveLampBinding(try proposal(target,imported,mac,context),expectedRevision:target.document.revision))
        await target.prepareProjectPackage(file,contextID:context);XCTAssertTrue(target.finishProjectImport(try XCTUnwrap(target.pendingProjectImport)))
        let kept=try XCTUnwrap(target.document.rooms[0].lampBindings?.first);XCTAssertEqual(kept.resolved(contextID:context),mac.id);XCTAssertTrue(kept.approvesCircuit(contextID:context));XCTAssertTrue(kept.approvesCircuit(contextID:phoneContext))
        let data=try Data(contentsOf:file),length=data[8..<12].enumerated().reduce(0) { $0 | Int($1.element)<<($1.offset*8) },header=try JSONDecoder().decode(WholeHomePackage.Header.self,from:data[44..<(44+length)])
        let encoded=try JSONEncoder().encode(WholeHomePackage.Header(version:15,project:header.project,entries:header.entries));var forged=Data(data.prefix(8));forged.append(contentsOf:(0..<4).map { UInt8((encoded.count>>($0*8))&255) });forged.append(Data(SHA256.hash(data:encoded)));forged.append(encoded);forged.append(data[(44+length)...]);let bad=root.appendingPathComponent("bad.homescene");try forged.write(to:bad)
        XCTAssertThrowsError(try WholeHomePackage.extract(bad,to:root.appendingPathComponent("bad-extract")));XCTAssertFalse(FileManager.default.fileExists(atPath:root.appendingPathComponent("bad-extract").path))
        let light=control(),clear=try FurnitureLampProposal.prepare(scene:scene,room:source.document.rooms[0],objectID:objectID,selected:light,contextID:phoneContext,policy:policy)
        XCTAssertTrue(source.saveLampBinding(clear,expectedRevision:source.document.revision));let downgraded=root.appendingPathComponent("v15.homescene");try WholeHomePackage.create(document:source.document,directory:source.directory,output:downgraded);XCTAssertEqual(try WholeHomePackage.extract(downgraded,to:root.appendingPathComponent("v15-extract")).version,15)
    }
    @MainActor func testBrightnessExecutorConfirmsActualValueAndSuppressesDuplicateRequests()async throws {
        let executor=ControlCommandExecutor(),id=control().id,done=expectation(description:"confirmed"),gate=expectation(description:"write suspended");var continuation:CheckedContinuation<Void,Never>?,writes:[Double]=[],reads=0
        XCTAssertTrue(executor.submit(id,intent:.number(45),availability:{ nil },read:{ reads+=1;return 40 },write:{ value in writes.append(value.doubleValue);await withCheckedContinuation { continuation=$0;gate.fulfill() } },completion:{ result in if case .success(let actual)=result { XCTAssertEqual(actual?.doubleValue,40) } else { XCTFail() };done.fulfill() }))
        await fulfillment(of:[gate],timeout:3)
        XCTAssertFalse(executor.submit(id,intent:.number(60),availability:{ nil },read:{ XCTFail();return nil },write:{ _ in XCTFail() },completion:{ _ in XCTFail() }))
        continuation?.resume();await fulfillment(of:[done],timeout:3);XCTAssertEqual(writes,[45]);XCTAssertEqual(reads,1)
    }
}
