import Foundation

struct FloorPlanImagePoint:Codable,Equatable,Identifiable {
    var id=UUID()
    var u:Double
    var v:Double
    var isValid:Bool { u.isFinite && v.isFinite && (0...1).contains(u) && (0...1).contains(v) }
}
/// Optional local-reference metadata. Actual room geometry remains in origin.plan and USDZ.
struct FloorPlanCalibration:Codable,Equatable {
    var version=1
    let start:FloorPlanImagePoint
    let end:FloorPlanImagePoint
    let meters:Double
    func metersPerPixel(width:Double,height:Double)throws->Double {
        guard version==1,start.isValid,end.isValid,start.id != end.id,(1...1536).contains(width),(1...1536).contains(height),
              meters.isFinite,(0.25...50).contains(meters) else { throw FloorPlanTraceFailure.calibration }
        let distance=hypot((end.u-start.u)*width,(end.v-start.v)*height)
        guard distance>=8 else { throw FloorPlanTraceFailure.shortRuler }
        let scale=meters/distance
        guard scale.isFinite,scale>0,max(width,height)*scale<=100 else { throw FloorPlanTraceFailure.scale }
        return scale
    }
    func world(_ point:FloorPlanImagePoint,width:Double,height:Double)throws->ManualPlanPoint {
        guard point.isValid else { throw FloorPlanTraceFailure.point }
        let scale=try metersPerPixel(width:width,height:height)
        return .init(id:point.id,x:(point.u-0.5)*width*scale,z:(point.v-0.5)*height*scale)
    }
    func image(_ point:ManualPlanPoint,width:Double,height:Double)throws->FloorPlanImagePoint {
        let scale=try metersPerPixel(width:width,height:height)
        let result=FloorPlanImagePoint(id:point.id,u:point.x/(width*scale)+0.5,v:point.z/(height*scale)+0.5)
        guard result.isValid else { throw FloorPlanTraceFailure.point };return result
    }
}
/// Shared aspect-fit mapping for display, hit testing, zoom and pan. Letterbox clicks are rejected.
struct FloorPlanViewport {
    let imageWidth:Double
    let imageHeight:Double
    let viewWidth:Double
    let viewHeight:Double
    var zoom=1.0
    var panX=0.0
    var panY=0.0
    var scale:Double? {
        guard [imageWidth,imageHeight,viewWidth,viewHeight,zoom,panX,panY].allSatisfy(\.isFinite),
              imageWidth>0,imageHeight>0,viewWidth>0,viewHeight>0,(1...6).contains(zoom),
              abs(panX)<=viewWidth*2,abs(panY)<=viewHeight*2 else { return nil }
        return min(viewWidth/imageWidth,viewHeight/imageHeight)*zoom
    }
    func screen(_ p:FloorPlanImagePoint)->(Double,Double)? {
        guard p.isValid,let scale else { return nil }
        return (viewWidth/2+panX+(p.u-0.5)*imageWidth*scale,viewHeight/2+panY+(p.v-0.5)*imageHeight*scale)
    }
    func image(x:Double,y:Double)->FloorPlanImagePoint? {
        guard x.isFinite,y.isFinite,let scale else { return nil }
        let p=FloorPlanImagePoint(u:(x-viewWidth/2-panX)/(imageWidth*scale)+0.5,v:(y-viewHeight/2-panY)/(imageHeight*scale)+0.5)
        return p.isValid ? p:nil
    }
}
struct FloorPlanTraceState:Equatable {
    var ruler:[FloorPlanImagePoint]=[]
    var calibration:FloorPlanCalibration?
    var corners:[FloorPlanImagePoint]=[]
    var openings:[ManualPlanOpening]=[]
    var closed=false
}
struct FloorPlanTraceDraft {
    let floorID:UUID
    let thickness:Double
    private let partitions:[InteriorWall]?
    private let suppressed:[UUID]?
    private(set) var state:FloorPlanTraceState
    private let inheritedCalibration:FloorPlanCalibration?
    private let inheritedCorners:[FloorPlanImagePoint]
    private let inheritedVertices:[ManualPlanPoint]
    private var past:[FloorPlanTraceState]=[]
    private var future:[FloorPlanTraceState]=[]
    init(reference:FloorPlanReference,plan:ManualRoomPlan) {
        floorID=plan.floorID;thickness=plan.thickness;partitions=plan.partitions;suppressed=plan.suppressedScanWalls
        if let calibration=reference.calibration,let size=reference.pixelSize,
           let corners=try? plan.vertices.map({ try calibration.image($0,width:size.width,height:size.height) }) {
            state = .init(ruler:[calibration.start,calibration.end],calibration:calibration,corners:corners,openings:plan.openings,closed:true)
            inheritedCalibration=calibration;inheritedCorners=corners;inheritedVertices=plan.vertices
        } else { state = .init();inheritedCalibration=nil;inheritedCorners=[];inheritedVertices=[] }
    }
    var canUndo:Bool { !past.isEmpty }
    var canRedo:Bool { !future.isEmpty }
    mutating func set(_ next:FloorPlanTraceState) {
        guard next != state else { return };past.append(state);if past.count>100 { past.removeFirst() };state=next;future=[]
    }
    mutating func undo() { guard let next=past.popLast() else { return };future.append(state);state=next }
    mutating func redo() { guard let next=future.popLast() else { return };past.append(state);state=next }
    mutating func markRuler(_ p:FloorPlanImagePoint)throws {
        guard p.isValid else { throw FloorPlanTraceFailure.point }
        var next=state;if next.ruler.count==2 { next.ruler=[] };next.ruler.append(p);next.calibration=nil;set(next)
    }
    mutating func resetRuler() { var next=state;next.ruler=[];next.calibration=nil;set(next) }
    mutating func calibrate(meters:Double,width:Double,height:Double)throws {
        guard state.ruler.count==2 else { throw FloorPlanTraceFailure.calibration }
        let c=FloorPlanCalibration(start:state.ruler[0],end:state.ruler[1],meters:meters);_=try c.metersPerPixel(width:width,height:height)
        var next=state;next.calibration=c;set(next)
    }
    mutating func add(_ p:FloorPlanImagePoint)throws {
        guard state.calibration != nil else { throw FloorPlanTraceFailure.calibration }
        guard p.isValid,!state.closed,state.corners.count<24,!state.corners.contains(where:{ $0.id==p.id || hypot($0.u-p.u,$0.v-p.v)<1e-9 }) else { throw FloorPlanTraceFailure.point }
        var next=state;next.corners.append(p);set(next)
    }
    mutating func move(_ id:UUID,to p:FloorPlanImagePoint)throws {
        guard p.isValid else { throw FloorPlanTraceFailure.point };var next=state
        if let i=next.ruler.firstIndex(where:{ $0.id==id }) { next.ruler[i].u=p.u;next.ruler[i].v=p.v;next.calibration=nil }
        else if let i=next.corners.firstIndex(where:{ $0.id==id }) { next.corners[i].u=p.u;next.corners[i].v=p.v }
        else { throw FloorPlanTraceFailure.point };set(next)
    }
    mutating func remove(_ id:UUID)throws {
        guard let i=state.corners.firstIndex(where:{ $0.id==id }) else { throw FloorPlanTraceFailure.point }
        let previous=state.corners[(i+state.corners.count-1)%state.corners.count].id
        guard !state.openings.contains(where:{ $0.wallID==id || $0.wallID==previous }) else { throw FloorPlanTraceFailure.openings }
        var next=state;next.corners.remove(at:i);next.closed=false;set(next)
    }
    mutating func clearOutline() { var next=state;next.corners=[];next.openings=[];next.closed=false;set(next) }
    mutating func reopen() { var next=state;next.closed=false;set(next) }
    mutating func close(width:Double,height:Double,roomHeight:Double)throws {
        var next=state;next.closed=true;_=try Self.plan(next,floorID:floorID,thickness:thickness,width:width,height:height,roomHeight:roomHeight,exact:exactVertices(next),partitions:partitions,suppressed:suppressed);set(next)
    }
    func plan(width:Double,height:Double,roomHeight:Double)throws->ManualRoomPlan {
        try Self.plan(state,floorID:floorID,thickness:thickness,width:width,height:height,roomHeight:roomHeight,exact:exactVertices(state),partitions:partitions,suppressed:suppressed)
    }
    private func exactVertices(_ next:FloorPlanTraceState)->[UUID:ManualPlanPoint] {
        guard next.calibration==inheritedCalibration else { return [:] }
        return Dictionary(uniqueKeysWithValues:zip(inheritedCorners,inheritedVertices).filter { image,_ in next.corners.contains(image) }.map { ($0.1.id,$0.1) })
    }
    private static func plan(_ state:FloorPlanTraceState,floorID:UUID,thickness:Double,width:Double,height:Double,roomHeight:Double,exact:[UUID:ManualPlanPoint],partitions:[InteriorWall]?,suppressed:[UUID]?)throws->ManualRoomPlan {
        guard state.closed,let calibration=state.calibration else { throw FloorPlanTraceFailure.notClosed }
        _=try calibration.metersPerPixel(width:width,height:height)
        let vertices=try state.corners.map { try exact[$0.id] ?? calibration.world($0,width:width,height:height) }
        return try ManualRoomPlan(vertices:vertices,openings:state.openings,floorID:floorID,thickness:thickness,partitions:partitions,suppressedScanWalls:suppressed).validated(height:roomHeight)
    }
}
enum FloorPlanTraceFailure:LocalizedError {
    case calibration,shortRuler,scale,point,notClosed,openings,changed
    var errorDescription:String? { switch self {
    case .calibration:return "先在图上点选已知尺寸的两端，填写0.25–50米，再应用比例。可使用图纸标注，无需重新尺量。"
    case .shortRuler:return "标尺两端太近，请放大图纸并选择相距至少8个原图像素的两点。"
    case .scale:return "此比例使整张图跨度超过100米，请核对米数、两端位置或先裁好图纸再导入。"
    case .point:return "请在图像范围内选择不同墙角，最多24个。缩放／移动视图不会改变已描坐标。"
    case .notClosed:return "请先应用有效比例，沿房间内侧墙角依次描点，再点“闭合并检查轮廓”。"
    case .openings:return "相邻墙段已有门窗，请返回轮廓编辑先移除相关门窗，再删除此转角。不会静默丢门窗。"
    case .changed:return "户型图或房间草稿已变化，请重新打开描图。原草稿保留。"
    } }
}
