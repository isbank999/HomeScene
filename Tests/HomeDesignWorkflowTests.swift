import XCTest

final class HomeDesignWorkflowTests:XCTestCase {
    private let a=String(repeating:"a",count:64),b=String(repeating:"b",count:64),c=String(repeating:"c",count:64)
    private func inputs(_ id:UUID=UUID(),layout:String?=nil,photos:String?=nil,style:String?=nil)->HomeDesignInputs {
        .init(projectID:id,layoutDigest:layout ?? a,photosDigest:photos ?? b,styleDigest:style ?? c)
    }
    private func prepared()throws->HomeDesignWorkflow {
        var value=try HomeDesignWorkflow(inputs:inputs()),request=try value.beginPreview()
        XCTAssertTrue(value.receivePreview(request:request,previewID:UUID(),imageDigest:a,designDigest:b));return value
    }
    func testImageViewedDoesNotAuthorize3DAndDoubleClickReusesTask()throws {
        var value=try prepared()
        XCTAssertThrowsError(try value.beginGeneration(approvalID:UUID()))
        let approval=try value.approve(previewID:value.preview!.id)
        XCTAssertEqual(try value.approve(previewID:value.preview!.id),approval)
        let request=try value.beginGeneration(approvalID:approval.id)
        XCTAssertEqual(try value.beginGeneration(approvalID:approval.id),request)
        XCTAssertThrowsError(try value.regeneratePreview())
        XCTAssertTrue(value.receiveModel(request:request,digest:c))
        XCTAssertFalse(value.receiveModel(request:request,digest:c))
        XCTAssertThrowsError(try value.beginGeneration(approvalID:approval.id))
    }
    func testEveryChangedInputInvalidatesApprovalAndLateModel()throws {
        for field in 0..<4 {
            var value=try prepared();let original=value.inputs
            let approval=try value.approve(previewID:value.preview!.id),task=try value.beginGeneration(approvalID:approval.id)
            let next=inputs(field==3 ? UUID():original.projectID,layout:field==0 ? c:original.layoutDigest,photos:field==1 ? a:original.photosDigest,style:field==2 ? b:original.styleDigest)
            XCTAssertEqual(try value.replaceInputs(next),[task.id]);XCTAssertNil(value.preview);XCTAssertNil(value.approval)
            XCTAssertFalse(value.receiveModel(request:task,digest:a));XCTAssertThrowsError(try value.beginGeneration(approvalID:approval.id))
        }
    }
    func testRegenerationAndLateOldPreviewCannotOverwriteNewDesign()throws {
        var value=try HomeDesignWorkflow(inputs:inputs()),first=try value.beginPreview()
        XCTAssertEqual(try value.beginPreview(),first)
        XCTAssertTrue(value.receivePreview(request:first,previewID:UUID(),imageDigest:a,designDigest:b))
        let approval=try value.approve(previewID:value.preview!.id),next=try value.regeneratePreview()
        XCTAssertNil(value.approval);XCTAssertNotEqual(first.id,next.id)
        XCTAssertFalse(value.receivePreview(request:first,previewID:UUID(),imageDigest:c,designDigest:c))
        XCTAssertThrowsError(try value.beginGeneration(approvalID:approval.id))
        XCTAssertTrue(value.receivePreview(request:next,previewID:UUID(),imageDigest:b,designDigest:c))
        XCTAssertThrowsError(try value.beginPreview())
    }
    func testIdenticalInputsAndSerializationPreserveApproval()throws {
        var value=try prepared();_ = try value.approve(previewID:value.preview!.id)
        XCTAssertEqual(try value.replaceInputs(value.inputs),[])
        let data=try JSONEncoder().encode(value),restored=try JSONDecoder().decode(HomeDesignWorkflow.self,from:data)
        XCTAssertEqual(restored,value);XCTAssertEqual(restored.inputs.digest,value.inputs.digest)
    }
    func testInvalidDigestCannotAdvanceOrMutateWorkflow()throws {
        XCTAssertThrowsError(try HomeDesignWorkflow(inputs:inputs(layout:"bad")))
        var value=try HomeDesignWorkflow(inputs:inputs());let task=try value.beginPreview(),before=value
        XCTAssertFalse(value.receivePreview(request:task,previewID:UUID(),imageDigest:"bad",designDigest:b));XCTAssertEqual(value,before)
        XCTAssertThrowsError(try value.replaceInputs(inputs(photos:"bad")));XCTAssertEqual(value,before)
        XCTAssertThrowsError(try value.approve(previewID:UUID()))
    }
    func testRestoredGenerationWithoutApprovalIsRejected()throws {
        var value=try prepared();let approval=try value.approve(previewID:value.preview!.id)
        _ = try value.beginGeneration(approvalID:approval.id)
        var raw=try XCTUnwrap(JSONSerialization.jsonObject(with:JSONEncoder().encode(value)) as? [String:Any])
        raw.removeValue(forKey:"approval")
        XCTAssertThrowsError(try JSONDecoder().decode(HomeDesignWorkflow.self,from:JSONSerialization.data(withJSONObject:raw)))
    }
}
