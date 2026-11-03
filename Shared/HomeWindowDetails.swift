import Foundation
import Vision
import ImageIO
import simd

/// Local appearance evidence is tied to an accepted window, never a free geometry proposal.
enum HomeWindowDetails {
    struct Anchor {
        let id:UUID,wallID:UUID
        let transform:[Double]
        let width:Double,height:Double,sill:Double
        let inwardSign:Double?
    }
    struct Curtain:Codable {
        let hex:String
        let frameIDs:[UUID]
        let minimumRecognition:Double
        let shapeBasis:String
    }
    struct Record:Codable {
        let roomID:UUID,openingID:UUID,wallID:UUID
        let sillDepth:Double
        let sillPolygon:[[Double]]?
        let sillBasis:String
        let supportingWallIDs:[UUID]
        let supportingOpeningID:UUID?
        let curtain:Curtain?
        let evaluatedFrames:Int,recognizedFrames:Int,colorFrames:Int
        let maximumRecognition:Double
    }
    private struct Observation {
        let frame:ScanReferenceFrame
        let rgb:SIMD3<Double>
        let probability:Double
    }
    static func anchors(room:HomeFloorRoom)->[Anchor] {
        guard let floor=HomeDesignGeometry.floorElevation(room) else { return [] }
        return room.plan.openings.filter{$0.kind == .window}.compactMap { opening in
            guard let (a,b)=room.plan.edge(opening.wallID) else { return nil }
            let length=hypot(b.x-a.x,b.z-a.z),tx=(b.x-a.x)/length,tz=(b.z-a.z)/length
            guard length>0.001 else { return nil }
            let x=a.x+(b.x-a.x)*opening.position,z=a.z+(b.z-a.z)*opening.position
            let left=room.plan.contains(x:x-tz*0.08,z:z+tx*0.08),right=room.plan.contains(x:x+tz*0.08,z:z-tx*0.08)
            let sign:Double?=left != right ? (left ? 1:-1):nil
            return .init(id:opening.id,wallID:opening.wallID,transform:ManualPlanBuilder.matrix(x:x,y:floor+opening.sill+opening.height/2,z:z,tx:tx,tz:tz),width:opening.width,height:opening.height,sill:opening.sill,inwardSign:sign)
        }
    }
    static func estimate(room:HomeFloorRoom,catalog:SceneObjectCatalog,frames:[ScanReferenceFrame],classify:((CGImage,Int)throws->Double)?=nil)throws->[Record] {
        guard catalog.isValid,frames.count<=64 else { return [] }
        let windows=anchors(room:room),boxes=catalog.objects.compactMap(ScanPhotoProjection.Box.init)
        let openings=boxes.filter{[.door,.window,.opening].contains($0.object.kind)}
        let bays=CartoonWindowGeometry.proposals(catalog:catalog)
        let recognizer=VNClassifyImageRequest()
        var observations=[UUID:[Observation]](),probabilities=[UUID:[Double]]()
        for frame in frames {
            try Task.checkCancellation()
            guard ScanPhotoProjection.isRigid(frame.cameraTransform),ScanPhotoProjection.validIntrinsics(frame),let camera=ScanPhotoProjection.matrix(frame.cameraTransform) else { continue }
            let raster=try ReferenceColorRaster(data:frame.jpeg),point=SIMD3(camera.columns.3.x,camera.columns.3.y,camera.columns.3.z)
            for window in windows {
                guard let sign=window.inwardSign,let transform=ScanPhotoProjection.matrix(window.transform) else { continue }
                let local=transform.inverse*SIMD4(point,1)
                guard local.z*sign>0.03 else { continue }
                func world(_ x:Double,_ y:Double)->SIMD3<Double> { let p=transform*SIMD4(x,y,sign*0.10,1);return [p.x,p.y,p.z] }
                let corners=[world(-window.width/2,-window.height/2),world(window.width/2,-window.height/2),world(window.width/2,window.height/2),world(-window.width/2,window.height/2)]
                let uv=visiblePolygon(corners,camera:camera.inverse,frame:frame)
                guard let image=raster.cgImage,let crop=crop(image,uv:uv) else { continue }
                let probability:Double
                do { probability=try classify?(crop,frame.displayRotation) ?? recognizeCurtain(crop,rotation:frame.displayRotation,request:recognizer) }
                catch { continue } // A missing local classifier never blocks the room preview.
                probabilities[window.id,default:[]].append(probability)
                guard probability>=0.20 else { continue }
                var samples=[SIMD3<Double>](),pixels=Set<Int>()
                for side in [-1.0,1.0] { for ix in 0..<9 { for iy in 0..<13 {
                    let sample=world(side*window.width*(0.27+Double(ix)*0.028),window.height*(-0.45+Double(iy)*0.075))
                    guard let pixel=ScanPhotoProjection.project(sample,inverseCamera:camera.inverse,frame:frame),
                          !ScanPhotoProjection.occluded(from:point,to:sample,target:window.id,boxes:boxes,openings:openings),
                          let value=raster.sample(x:pixel.x,y:pixel.y),let rgb=rgb(value),rgb.min()>0.06,rgb.max()<0.98 else { continue }
                    let key=Int(pixel.y*Double(raster.height))*raster.width+Int(pixel.x*Double(raster.width))
                    if pixels.insert(key).inserted { samples.append(rgb) }
                } } }
                guard samples.count>=12 else { continue }
                let color=median(samples),agree=samples.filter{simd_distance($0,color)<0.22}
                guard agree.count>=12,Double(agree.count)/Double(samples.count)>=0.5 else { continue }
                observations[window.id,default:[]].append(.init(frame:frame,rgb:median(agree),probability:probability))
            }
        }
        var records=[Record]()
        for window in windows {
            let values=observations[window.id] ?? [],color=median(values.map(\.rgb)),agree=values.filter{simd_distance($0.rgb,color)<=0.18}
            let reliable=distinct(agree.map(\.frame))
            let curtain:Curtain?=reliable ? .init(hex:hex(median(agree.map(\.rgb))),frameIDs:agree.map{$0.frame.id}.sorted{$0.uuidString<$1.uuidString},minimumRecognition:agree.map(\.probability).min() ?? 0,shapeBasis:"recognized-fabric-at-window-standard-open-drapery-not-measured"):nil
            let bay=bays.first{$0.windowID==window.id && $0.isConfirmedBay}
            let contour=contourRecess(window:window,room:room)
            var depth=window.sill>=0.15 && window.inwardSign != nil ? (contour?.depth ?? bay?.sillDepth ?? 0.08):0
            // A sill detail stays inside the confirmed outline, including concave bays.
            if let sign=window.inwardSign {
                let t=window.transform
                while depth>0.01 && ![-0.45,0.0,0.45].allSatisfy({ x in
                    room.plan.contains(x:t[12]+t[0]*window.width*x+t[8]*depth*sign,z:t[14]+t[2]*window.width*x+t[10]*depth*sign)
                }) { depth/=2 }
            }
            if depth<=0.01 { depth=0 }
            let basis:String
            if contour != nil { basis="accepted-contour-recess" }
            else if bay != nil { basis="same-scan-return-walls-and-inner-opening" }
            else { basis="standard-thin-ledge-not-measured" }
            let scores:[Double]=probabilities[window.id] ?? []
            let polygon:[[Double]]?=depth>0 ? contour?.polygon:nil
            let walls:[UUID]=contour?.walls ?? bay?.supportingWallIDs ?? []
            records.append(Record(roomID:room.id,openingID:window.id,wallID:window.wallID,sillDepth:depth,
                sillPolygon:polygon,sillBasis:basis,supportingWallIDs:walls,supportingOpeningID:bay?.supportingOpeningID,
                curtain:curtain,evaluatedFrames:scores.count,recognizedFrames:scores.filter{$0>=0.20}.count,
                colorFrames:values.count,maximumRecognition:scores.max() ?? 0))
        }
        return records
    }

    struct Recess { let depth:Double;let polygon:[[Double]];let walls:[UUID] }
    /// The accepted polygon can explicitly contain an angled or square bay.
    /// Require matching short returns and shoulders continuing parallel to the window wall.
    static func contourRecess(window:Anchor,room:HomeFloorRoom)->Recess? {
        let vertices=room.plan.vertices,n=vertices.count
        guard n>=6,let i=vertices.firstIndex(where:{$0.id==window.wallID}),let sign=window.inwardSign else { return nil }
        let a=vertices[i],b=vertices[(i+1)%n],before=vertices[(i+n-1)%n],after=vertices[(i+2)%n]
        let previous=vertices[(i+n-2)%n],following=vertices[(i+3)%n],t=window.transform
        func local(_ p:ManualPlanPoint)->SIMD2<Double> { let dx=p.x-t[12],dz=p.z-t[14];return [dx*t[0]+dz*t[2],(dx*t[8]+dz*t[10])*sign] }
        let aa=local(a),bb=local(b),left=local(before),right=local(after),p=local(previous),q=local(following)
        guard (0.18...1.2).contains(left.y),(0.18...1.2).contains(right.y),abs(left.y-right.y)<=0.08,
              left.x<=aa.x+0.035,right.x>=bb.x-0.035,aa.x-left.x<=0.50,right.x-bb.x<=0.50,
              abs(p.y-left.y)<=0.06,abs(q.y-right.y)<=0.06,p.x<left.x-0.12,q.x>right.x+0.12 else { return nil }
        let polygon=[aa,bb,right,left]
        var turns=[Double]()
        for i in polygon.indices { let a=polygon[i],b=polygon[(i+1)%4],c=polygon[(i+2)%4];turns.append((b.x-a.x)*(c.y-b.y)-(b.y-a.y)*(c.x-b.x)) }
        guard turns.allSatisfy({$0>0.001}) else { return nil }
        return .init(depth:min(left.y,right.y),polygon:polygon.map{[$0.x,$0.y*sign]},walls:[before.id,b.id])
    }
    static func recognizeCurtain(_ image:CGImage,rotation:Int,request:VNClassifyImageRequest = VNClassifyImageRequest())throws->Double {
        let orientation:CGImagePropertyOrientation=[0:.up,90:.right,180:.down,270:.left][rotation] ?? .up
        try VNImageRequestHandler(cgImage:image,orientation:orientation).perform([request])
        return Double(request.results?.first{$0.identifier=="curtain"}?.confidence ?? 0)
    }
    static func distinct(_ frames:[ScanReferenceFrame])->Bool {
        guard Set(frames.map(\.id)).count>=2 else { return false }
        for (i,a) in frames.enumerated() { for b in frames.dropFirst(i+1) where a.id != b.id {
            let ta=a.cameraTransform,tb=b.cameraTransform
            let distance=sqrt((12...14).reduce(0){$0+pow(ta[$1]-tb[$1],2)})
            let dot=(8...10).reduce(0){$0+ta[$1]*tb[$1]}
            if distance>=0.12 || dot<cos(8*Double.pi/180) { return true }
        } };return false
    }
    /// Clip the physical window polygon to the camera near plane and viewport.
    /// Partial side views retain their visible area instead of requiring four visible corners.
    private static func visiblePolygon(_ world:[SIMD3<Double>],camera:simd_double4x4,frame:ScanReferenceFrame)->[SIMD2<Double>] {
        var cameraPoints=world.map{camera*SIMD4($0,1)},clipped=[SIMD4<Double>]()
        guard !cameraPoints.isEmpty else { return [] }
        for i in cameraPoints.indices {
            let a=cameraPoints[i],b=cameraPoints[(i+1)%cameraPoints.count],ia=a.z<=(-0.18),ib=b.z<=(-0.18)
            if ia { clipped.append(a) }
            if ia != ib { let t=(-0.18-a.z)/(b.z-a.z);clipped.append(a+(b-a)*t) }
        }
        cameraPoints=clipped
        let k=frame.intrinsics
        var uv=cameraPoints.map{p -> SIMD2<Double> in
            let d = -p.z
            return [(k[0]*p.x-k[3]*p.y)/d/Double(frame.width)+k[6]/Double(frame.width),(k[1]*p.x-k[4]*p.y)/d/Double(frame.height)+k[7]/Double(frame.height)]
        }
        for (axis,bound,greater) in [(0,0.01,true),(0,0.99,false),(1,0.01,true),(1,0.99,false)] {
            guard !uv.isEmpty else { return [] };var next=[SIMD2<Double>]()
            for i in uv.indices {
                let a=uv[i],b=uv[(i+1)%uv.count],ia=greater ? a[axis]>=bound:a[axis]<=bound,ib=greater ? b[axis]>=bound:b[axis]<=bound
                if ia { next.append(a) }
                if ia != ib { let t=(bound-a[axis])/(b[axis]-a[axis]);next.append(a+(b-a)*t) }
            };uv=next
        };return uv
    }
    private static func crop(_ image:CGImage,uv:[SIMD2<Double>])->CGImage? {
        guard uv.count>=3 else { return nil }
        let xs=uv.map(\.x),ys=uv.map(\.y),x0=xs.min()!,y0=ys.min()!,x1=xs.max()!,y1=ys.max()!
        let w=x1-x0,h=y1-y0
        var area=0.0
        for i in uv.indices { let a=uv[i],b=uv[(i+1)%uv.count];area += a.x*b.y-b.x*a.y }
        guard w>0.06,h>0.06,abs(area)/2>0.025,abs(area)/2/(w*h)>0.45 else { return nil }
        return image.cropping(to:CGRect(x:x0*Double(image.width),y:y0*Double(image.height),width:w*Double(image.width),height:h*Double(image.height)).integral)
    }
    private static func rgb(_ hex:String)->SIMD3<Double>? { guard let v=UInt32(hex.dropFirst(),radix:16) else { return nil };return SIMD3(Double((v>>16)&255),Double((v>>8)&255),Double(v&255))/255 }
    private static func hex(_ rgb:SIMD3<Double>)->String { String(format:"#%02X%02X%02X",Int((rgb.x*255).rounded()),Int((rgb.y*255).rounded()),Int((rgb.z*255).rounded())) }
    private static func median(_ values:[SIMD3<Double>])->SIMD3<Double> { guard !values.isEmpty else { return .zero };return SIMD3((values.map(\.x).sorted())[values.count/2],(values.map(\.y).sorted())[values.count/2],(values.map(\.z).sorted())[values.count/2]) }
}
