import XCTest

final class FeatureAccessTests: XCTestCase {
    private struct Restricted: FeatureAccessProviding {
        func canAccess(_ feature:AppFeature)->Bool { false }
    }
    private struct FailedEntitlements: EntitlementProviding {
        func refreshEntitlements() async throws -> EntitlementSnapshot { throw URLError(.notConnectedToInternet) }
    }
    private func root()->URL { FileManager.default.temporaryDirectory.appendingPathComponent("FeatureAccess-"+UUID().uuidString) }
    @MainActor private func scene(_ directory:URL)throws->SceneStore {
        _=try ManualRoomDefinition().buildDraft(in:directory)
        return SceneStore(directory:directory)
    }
    func testDevelopmentOpensAllFeaturesWithoutPretendingToVerifyAProPurchase() async throws {
        for feature in AppFeature.allCases {
            XCTAssertTrue(AppServices.development.featureAccess.canAccess(feature))
            XCTAssertNoThrow(try AppServices.development.featureAccess.require(feature))
        }
        let state=try await AppServices.development.entitlements.refreshEntitlements()
        XCTAssertEqual(state.tier,.unknown);XCTAssertEqual(state.source,.development);XCTAssertNil(state.expiresAt)
    }
    @MainActor func testRestrictedNewRoomFailsBeforePersistingButExistingRoomCanBeUpdated() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let first=try scene(root.appendingPathComponent("first")),second=try scene(root.appendingPathComponent("second"))
        let project=WholeHomeStore(directory:root.appendingPathComponent("project"),featureAccess:Restricted())
        XCTAssertTrue(project.collect(first,name:"已有房间"),project.error ?? "")
        let manifest=try Data(contentsOf:project.directory.appendingPathComponent("project.json"))
        let model=try Data(contentsOf:XCTUnwrap(second.modelURL))
        XCTAssertFalse(project.collect(second,name:"新增房间"))
        XCTAssertEqual(try Data(contentsOf:project.directory.appendingPathComponent("project.json")),manifest)
        XCTAssertEqual(try Data(contentsOf:XCTUnwrap(second.modelURL)),model)
        XCTAssertEqual(project.document.rooms.count,1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:project.directory.appendingPathComponent("rooms").path).count,1)
        XCTAssertTrue(project.collect(first,name:"更新已有房间"),project.error ?? "")
        XCTAssertEqual(project.document.rooms.count,1)
    }
    @MainActor func testPolicyChangeDoesNotDeleteOrPreventLoadingAnExistingMultiRoomProject() throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let first=try scene(root.appendingPathComponent("first")),second=try scene(root.appendingPathComponent("second"))
        let directory=root.appendingPathComponent("project"),project=WholeHomeStore(directory:directory)
        XCTAssertTrue(project.collect(first,name:"房间1"));XCTAssertTrue(project.collect(second,name:"房间2"))
        let manifest=try Data(contentsOf:directory.appendingPathComponent("project.json"))
        let reopened=WholeHomeStore(directory:directory,featureAccess:Restricted())
        XCTAssertEqual(reopened.document.rooms.count,2);XCTAssertNil(reopened.error)
        for room in reopened.document.rooms { XCTAssertNotNil(SceneStore(directory:reopened.roomDirectory(room)).modelURL) }
        XCTAssertEqual(try Data(contentsOf:directory.appendingPathComponent("project.json")),manifest)
    }
    @MainActor func testUnavailableSubscriptionServiceDoesNotBlockLocalSceneOrBindingOperations() async throws {
        let root=root();defer { try? FileManager.default.removeItem(at:root) }
        let source=try scene(root.appendingPathComponent("scene"))
        source.setStructureChecked(true);XCTAssertTrue(source.acceptScan())
        let services=AppServices(featureAccess:Restricted(),entitlements:FailedEntitlements())
        do { _=try await services.entitlements.refreshEntitlements();XCTFail("Expected an offline entitlement result") }
        catch { XCTAssertEqual((error as? URLError)?.code,.notConnectedToInternet) }
        let reopened=SceneStore(directory:source.directory)
        let id=ControlID(home:UUID(),accessory:UUID(),service:UUID(),characteristic:UUID())
        reopened.bind(id,x:0,y:1,z:0)
        XCTAssertEqual(reopened.document.points.map(\.control),[id]);XCTAssertNotNil(reopened.modelURL)
        XCTAssertEqual(SceneStore(directory:source.directory).document.points.map(\.control),[id])
    }
}
