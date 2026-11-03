import XCTest
final class HomeBuiltInGroupingTests:XCTestCase {
    func objects(deskZ:Double=0,overhead:Bool=true)->[SceneObject] {
        func item(_ category:String,_ d:[Double],_ x:Double,_ y:Double,_ z:Double)->SceneObject { .init(id:UUID(),kind:.furniture,category:category,dimensions:d,transform:ManualPlanBuilder.matrix(x:x,y:y,z:z)) }
        var result=[item("storage",[4,2.4,0.6],0,1.2,0),item("table",[1.1,0.8,0.58],-1.45,0.4,deskZ)]
        if overhead { result.append(item("storage",[1.1,0.9,0.3],-1.45,1.95,0)) };return result
    }
    func testEdgeDeskAndOverheadExposeRecessWithoutMovingChildren() {
        let source=objects(),result=HomeBuiltInGrouping.refine(source)
        XCTAssertEqual(result.records.count,1);XCTAssertEqual(result.objects.count,source.count)
        XCTAssertLessThan(result.objects[0].dimensions[0],3)
        XCTAssertEqual(result.objects[1],source[1]);XCTAssertEqual(result.objects[2],source[2])
        XCTAssertEqual(result.objects[0].transform[12]+result.objects[0].dimensions[0]/2,2,accuracy:1e-8)
        XCTAssertEqual(result.records[0].sourceDimensions,[4,2.4,0.6])
    }
    func testOrdinaryDeskInFrontAndUnsupportedRecessKeepOriginalCabinet() {
        for source in [objects(deskZ:0.7),objects(overhead:false)] {
            let result=HomeBuiltInGrouping.refine(source)
            XCTAssertTrue(result.records.isEmpty);XCTAssertEqual(result.objects,source)
        }
    }
    func testAmbiguousOverheadsDoNotPickByArrayOrder() {
        var source=objects();var duplicate=source[2]
        duplicate = .init(id:UUID(),kind:duplicate.kind,category:duplicate.category,dimensions:duplicate.dimensions,transform:duplicate.transform)
        source.append(duplicate)
        XCTAssertTrue(HomeBuiltInGrouping.refine(source).records.isEmpty)
    }
}
