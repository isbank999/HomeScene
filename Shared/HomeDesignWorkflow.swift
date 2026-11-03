import Foundation

/// The service and client exchange digests, never infer approval from an image being viewed.
struct HomeDesignInputs:Codable,Equatable {
    let projectID:UUID
    let layoutDigest:String
    let photosDigest:String
    let styleDigest:String
    var isValid:Bool { [layoutDigest,photosDigest,styleDigest].allSatisfy(HomeStructureDraft.isDigest) }
    var digest:String {
        let encoder=JSONEncoder();encoder.outputFormatting=[.sortedKeys]
        return HomeStructureDraft.digest((try? encoder.encode(self)) ?? Data())
    }
}
struct HomeDesignRequest:Codable,Equatable {
    let id:UUID
    let inputDigest:String
}
struct HomeDesignPreview:Codable,Equatable {
    let id:UUID
    let request:HomeDesignRequest
    let imageDigest:String
    let designDigest:String
}
struct HomeDesignApproval:Codable,Equatable {
    let id:UUID
    let preview:HomeDesignPreview
}
/// Local approval gate, independent of any provider. No network request is sent here.
struct HomeDesignWorkflow:Codable,Equatable {
    private(set) var inputs:HomeDesignInputs
    private(set) var previewRequest:HomeDesignRequest?
    private(set) var preview:HomeDesignPreview?
    private(set) var approval:HomeDesignApproval?
    private(set) var generationRequest:HomeDesignRequest?
    private(set) var modelDigest:String?
    private var isValid:Bool {
        guard inputs.isValid else { return false }
        if let previewRequest {
            guard previewRequest.inputDigest==inputs.digest,preview==nil,approval==nil,generationRequest==nil,modelDigest==nil else { return false }
        }
        if let preview {
            guard preview.request.inputDigest==inputs.digest,HomeStructureDraft.isDigest(preview.imageDigest),HomeStructureDraft.isDigest(preview.designDigest) else { return false }
        }
        if let approval { guard preview != nil,approval.preview==preview else { return false } }
        if let generationRequest { guard approval != nil,generationRequest.inputDigest==inputs.digest,modelDigest==nil else { return false } }
        if let modelDigest { guard approval != nil,generationRequest==nil,HomeStructureDraft.isDigest(modelDigest) else { return false } }
        return true
    }
    private enum CodingKeys:String,CodingKey { case inputs,previewRequest,preview,approval,generationRequest,modelDigest }
    init(from decoder:Decoder)throws {
        let values=try decoder.container(keyedBy:CodingKeys.self)
        inputs=try values.decode(HomeDesignInputs.self,forKey:.inputs)
        previewRequest=try values.decodeIfPresent(HomeDesignRequest.self,forKey:.previewRequest)
        preview=try values.decodeIfPresent(HomeDesignPreview.self,forKey:.preview)
        approval=try values.decodeIfPresent(HomeDesignApproval.self,forKey:.approval)
        generationRequest=try values.decodeIfPresent(HomeDesignRequest.self,forKey:.generationRequest)
        modelDigest=try values.decodeIfPresent(String.self,forKey:.modelDigest)
        guard isValid else { throw Failure.invalid }
    }
    init(inputs:HomeDesignInputs)throws {
        guard inputs.isValid else { throw Failure.invalid };self.inputs=inputs
    }
    /// A changed wall, photo/pose, or style invalidates both approval and late callbacks.
    /// Returned IDs are obsolete jobs for the coordinator to cancel or mark superseded.
    @discardableResult mutating func replaceInputs(_ next:HomeDesignInputs)throws->[UUID] {
        guard next.isValid else { throw Failure.invalid }
        guard next != inputs else { return [] }
        let obsolete=[previewRequest?.id,generationRequest?.id].compactMap { $0 }
        inputs=next;previewRequest=nil;preview=nil;approval=nil;generationRequest=nil;modelDigest=nil
        return obsolete
    }
    mutating func beginPreview()throws->HomeDesignRequest {
        if let request=previewRequest { return request }
        guard preview==nil,generationRequest==nil,modelDigest==nil else { throw Failure.alreadyExists }
        let request=HomeDesignRequest(id:UUID(),inputDigest:inputs.digest);previewRequest=request;return request
    }
    /// Regeneration is a separate explicit user action; a repeated submit cannot regenerate.
    mutating func regeneratePreview()throws->HomeDesignRequest {
        guard generationRequest==nil,modelDigest==nil else { throw Failure.alreadyExists }
        if let request=previewRequest { return request }
        preview=nil;approval=nil;return try beginPreview()
    }
    @discardableResult mutating func receivePreview(request:HomeDesignRequest,previewID:UUID,imageDigest:String,designDigest:String)->Bool {
        guard previewRequest==request,request.inputDigest==inputs.digest,
              HomeStructureDraft.isDigest(imageDigest),HomeStructureDraft.isDigest(designDigest) else { return false }
        preview = .init(id:previewID,request:request,imageDigest:imageDigest,designDigest:designDigest)
        previewRequest=nil;approval=nil;return true
    }
    mutating func approve(previewID:UUID)throws->HomeDesignApproval {
        guard let preview,preview.id==previewID,preview.request.inputDigest==inputs.digest else { throw Failure.needsApproval }
        if let approval,approval.preview==preview { return approval }
        let value=HomeDesignApproval(id:UUID(),preview:preview);approval=value;return value
    }
    mutating func beginGeneration(approvalID:UUID)throws->HomeDesignRequest {
        guard let approval,approval.id==approvalID,approval.preview==preview,
              approval.preview.request.inputDigest==inputs.digest else { throw Failure.needsApproval }
        if let request=generationRequest { return request }
        guard modelDigest==nil else { throw Failure.alreadyExists }
        let request=HomeDesignRequest(id:UUID(),inputDigest:inputs.digest);generationRequest=request;return request
    }
    mutating func retryGeneration()throws->HomeDesignRequest {
        guard let approval,approval.preview==preview,modelDigest==nil else { throw Failure.needsApproval }
        generationRequest=nil;return try beginGeneration(approvalID:approval.id)
    }
    @discardableResult mutating func receiveModel(request:HomeDesignRequest,digest:String)->Bool {
        guard generationRequest==request,request.inputDigest==inputs.digest,approval?.preview==preview,
              approval != nil,HomeStructureDraft.isDigest(digest) else { return false }
        modelDigest=digest;generationRequest=nil;return true
    }
    enum Failure:LocalizedError {
        case invalid,needsApproval,alreadyExists
        var errorDescription:String? {
            switch self {
            case .invalid:return "方案资料无法验证，请重新核对户型和照片。"
            case .needsApproval:return "请先确认当前二维方案，再生成三维小屋。"
            case .alreadyExists:return "已有当前方案或生成任务，请先查看结果。"
            }
        }
    }
}
