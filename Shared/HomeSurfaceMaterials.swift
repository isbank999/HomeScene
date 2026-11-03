import Foundation
import Vision
import ImageIO
import simd

/// Small visible patches recover plain wall paint and recognise wood on the floor.
/// Geometry and occlusion precede image analysis. There is no network or new photo.
enum HomeSurfaceMaterials {
    struct Record:Codable {
        let roomID:UUID,objectID:UUID
        let material:String,hex:String
        let frameIDs:[UUID]
        let minimumRecognition:Double?
        var samplePositions:[[Double]]=[]
    }
    struct Output { let colors:[ScanObjectColorEstimate];let records:[Record] }
    private struct Observation {
        let frame:ScanReferenceFrame,rgb:SIMD3<Double>,wood:Double,point:SIMD2<Double>
    }
    private struct Patch { let crop:CGImage,rgb:SIMD3<Double>,area:Double,uv:CGRect,point:SIMD2<Double> }
    static func estimate(room:HomeFloorRoom,catalog:SceneObjectCatalog,frames:[ScanReferenceFrame],colors:[ScanObjectColorEstimate],classify:((CGImage,Int)throws->[String:Double])?=nil)throws->Output {
        guard catalog.isValid,frames.count<=64 else { return .init(colors:colors,records:[]) }
        let boxes=catalog.objects.compactMap(ScanPhotoProjection.Box.init),targets=boxes.filter{[.floor,.wall].contains($0.object.kind) || ($0.object.kind == .furniture && $0.object.category=="storage")}
        let openings=boxes.filter{[.door,.window,.opening].contains($0.object.kind)},classifier=VNClassifyImageRequest()
        var observations=[UUID:[Observation]]()
        for frame in frames {
            try Task.checkCancellation()
            guard ScanPhotoProjection.isRigid(frame.cameraTransform),ScanPhotoProjection.validIntrinsics(frame),let camera=ScanPhotoProjection.matrix(frame.cameraTransform) else { continue }
            let raster=try ReferenceColorRaster(data:frame.jpeg),point=SIMD3(camera.columns.3.x,camera.columns.3.y,camera.columns.3.z)
            let source=CGImageSourceCreateWithData(frame.jpeg as CFData,nil)
            let highImage=source.flatMap{CGImageSourceCreateImageAtIndex($0,0,nil)}
            for target in targets {
                let candidates=patches(target:target,camera:point,inverse:camera.inverse,frame:frame,raster:raster,boxes:boxes,openings:openings,room:room)
                // At most one classification per surface/view, irrespective of room size.
                guard let patch=candidates.max(by:{$0.area<$1.area}) else { continue }
                let uv=patch.uv
                let crop=highImage.flatMap{$0.cropping(to:CGRect(x:uv.minX*Double($0.width),y:uv.minY*Double($0.height),width:uv.width*Double($0.width),height:uv.height*Double($0.height)).integral)} ?? patch.crop
                let labels:[String:Double]
                do {
                    if let classify { labels=try classify(crop,frame.displayRotation) }
                    else {
                        let orientation:CGImagePropertyOrientation=[0:.up,90:.right,180:.down,270:.left][frame.displayRotation] ?? .up
                        try VNImageRequestHandler(cgImage:crop,orientation:orientation).perform([classifier])
                        labels=Dictionary(uniqueKeysWithValues:(classifier.results ?? []).map{($0.identifier,Double($0.confidence))})
                    }
                } catch { continue }
                let wood=labels["wood_processed"] ?? 0
                if target.object.kind == .wall {
                    guard wood<0.30,(labels["curtain"] ?? 0)<0.20,(labels["frame"] ?? 0)<0.30,(labels["textile"] ?? 0)<0.35 else { continue }
                }
                observations[target.object.id,default:[]].append(.init(frame:frame,rgb:patch.rgb,wood:wood,point:patch.point))
            }
        }
        // A large wall proxy can accidentally vote for an unmodelled curtain or
        // cabinet. Only the checked plain patches below supply local wall paint.
        let wallIDs=Set(targets.filter{$0.object.kind == .wall}.map{$0.object.id})
        var updated=colors.filter{!wallIDs.contains($0.objectID)},records=[Record]()
        for target in targets {
            let values=observations[target.object.id] ?? []
            let prior=updated.first{$0.objectID==target.object.id}
            if target.object.kind == .floor {
                guard var prior,prior.source == .direct,let priorRGB=rgb(prior.hex) else { continue }
                let wooden=values.filter{$0.wood>=0.25 && simd_distance($0.rgb,priorRGB)<0.22}
                let corroborated=prior.frameCount>=2 && prior.confidence>=0.65 && wooden.contains{$0.wood>=0.30}
                guard HomeWindowDetails.distinct(wooden.map(\.frame)) || corroborated else { continue }
                prior.textureHint = .woodPlanks
                updated.removeAll{$0.objectID==target.object.id};updated.append(prior)
                records.append(.init(roomID:room.id,objectID:target.object.id,material:"recognized-wood-with-multiview-color-standard-grain-not-photo-uv",hex:prior.hex,frameIDs:wooden.map{$0.frame.id},minimumRecognition:wooden.map(\.wood).min(),samplePositions:wooden.map{[$0.point.x,$0.point.y]}))
                continue
            }
            guard values.count>=2 else { continue }
            let center=median(values.map(\.rgb)),agree=values.filter{simd_distance($0.rgb,center)<0.16}
            guard agree.count>=2,Double(agree.count)/Double(values.count)>=0.6,HomeWindowDetails.distinct(agree.map(\.frame)) else { continue }
            if target.object.kind == .wall {
                let hex=hex(median(agree.map(\.rgb)))
                // The patch is a colour observation, not a claim of exact paint chemistry.
                updated.removeAll{$0.objectID==target.object.id}
                updated.append(.init(objectID:target.object.id,hex:hex,confidence:0.7,frameCount:agree.count,sampleCount:agree.count*49))
                records.append(.init(roomID:room.id,objectID:target.object.id,material:"plain-observed-wall-patch",hex:hex,frameIDs:agree.map{$0.frame.id},minimumRecognition:nil))
            } else {
                let wooden=agree.filter{$0.wood>=0.25}
                let priorAgreement=prior.flatMap{value -> String? in
                    guard value.frameCount>=2,value.confidence>=0.65,let rgb=rgb(value.hex),
                          wooden.contains(where:{$0.wood>=0.40 && simd_distance($0.rgb,rgb)<0.20}) else { return nil }
                    return value.hex
                }
                let matchedColorViews=HomeWindowDetails.distinct(agree.map(\.frame)) && wooden.contains{$0.wood>=0.40}
                guard HomeWindowDetails.distinct(wooden.map(\.frame)) || matchedColorViews || priorAgreement != nil else { continue }
                let hex=priorAgreement ?? hex(median(agree.map(\.rgb)))
                updated.removeAll{$0.objectID==target.object.id}
                updated.append(.init(objectID:target.object.id,hex:hex,confidence:0.75,frameCount:wooden.count,sampleCount:wooden.count*49,textureHint:.woodPlanks))
                records.append(.init(roomID:room.id,objectID:target.object.id,material:"recognized-wood-cabinet-face-with-multiview-color-standard-grain-not-photo-uv",hex:hex,frameIDs:agree.map{$0.frame.id},minimumRecognition:wooden.map(\.wood).min()))
            }
        }
        return .init(colors:updated,records:records)
    }
    private static func patches(target:ScanPhotoProjection.Box,camera:SIMD3<Double>,inverse:simd_double4x4,frame:ScanReferenceFrame,raster:ReferenceColorRaster,boxes:[ScanPhotoProjection.Box],openings:[ScanPhotoProjection.Box],room:HomeFloorRoom)->[Patch] {
        let local=target.local(camera),axis=target.object.kind != .floor ? 2:((0..<3).min{target.extent[$0]<target.extent[$1]} ?? 2)
        let aa=(axis+1)%3,bb=(axis+2)%3,sign=local[axis]>=0 ? 1.0:-1.0
        let half=target.object.kind == .floor ? 0.16:0.18
        guard target.extent[aa]>half,target.extent[bb]>half,let image=raster.cgImage else { return [] }
        var patches=[Patch]()
        let countA=target.object.kind == .floor ? min(17,max(6,Int(ceil(target.extent[aa]*4)))):6
        let countB=target.object.kind == .floor ? min(17,max(6,Int(ceil(target.extent[bb]*4)))):6
        for i in 0..<countA { for j in 0..<countB {
            var p=SIMD3<Double>.zero;p[axis]=target.extent[axis]*sign
            p[aa]=(-1+Double(i)*2/Double(countA-1))*(target.extent[aa]-half-0.01)
            p[bb]=(-1+Double(j)*2/Double(countB-1))*(target.extent[bb]-half-0.01)
            var pixels=[SIMD2<Double>](),rgb=[SIMD3<Double>]()
            var visible=true
            for u in 0..<7 { for v in 0..<7 {
                var q=p;q[aa] += (-1+Double(u)/3)*half;q[bb] += (-1+Double(v)/3)*half
                let world=target.world(q)
                if target.object.kind == .floor && !room.plan.contains(x:world.x,z:world.z) { visible=false;break }
                if openings.contains(where:{$0.containsSurface(world)}) || ScanPhotoProjection.occluded(from:camera,to:world,target:target.object.id,boxes:boxes,openings:openings) { visible=false;break }
                guard let uv=ScanPhotoProjection.project(world,inverseCamera:inverse,frame:frame),let hex=raster.sample(x:uv.x,y:uv.y),let color=Self.rgb(hex) else { visible=false;break }
                pixels.append(uv);rgb.append(color)
            };if !visible { break } }
            guard visible,pixels.count==49 else { continue }
            let lo=SIMD2(pixels.map(\.x).min()!,pixels.map(\.y).min()!),hi=SIMD2(pixels.map(\.x).max()!,pixels.map(\.y).max()!)
            let width=(hi.x-lo.x)*Double(raster.width),height=(hi.y-lo.y)*Double(raster.height)
            guard min(width,height)>=14,width*height>=650 else { continue }
            let median=median(rgb)
            if target.object.kind == .wall {
                guard median.min()>0.13,median.max()<0.99,rgb.filter({simd_distance($0,median)<0.07}).count>=42 else { continue }
            }
            guard let crop=image.cropping(to:CGRect(x:lo.x*Double(raster.width),y:lo.y*Double(raster.height),width:width,height:height).integral) else { continue }
            let center=target.world(p)
            patches.append(.init(crop:crop,rgb:median,area:width*height,uv:CGRect(x:lo.x,y:lo.y,width:hi.x-lo.x,height:hi.y-lo.y),point:[center.x,center.z]))
        } }
        return patches
    }
    private static func rgb(_ hex:String)->SIMD3<Double>? { guard let v=UInt32(hex.dropFirst(),radix:16) else { return nil };return SIMD3(Double((v>>16)&255),Double((v>>8)&255),Double(v&255))/255 }
    private static func hex(_ c:SIMD3<Double>)->String { String(format:"#%02X%02X%02X",Int((c.x*255).rounded()),Int((c.y*255).rounded()),Int((c.z*255).rounded())) }
    private static func median(_ values:[SIMD3<Double>])->SIMD3<Double> { guard !values.isEmpty else { return .zero };return SIMD3(values.map(\.x).sorted()[values.count/2],values.map(\.y).sorted()[values.count/2],values.map(\.z).sorted()[values.count/2]) }
    static func contains(_ region:HomeDesignGeometry.FloorRegion,point:[Double])->Bool {
        guard point.count==2,point.allSatisfy(\.isFinite) else { return false }
        return region.polygons.contains { polygon in
            var positive=false,negative=false
            for i in polygon.indices {
                let a=polygon[i],b=polygon[(i+1)%polygon.count]
                let cross=(b[0]-a[0])*(point[1]-a[1])-(b[1]-a[1])*(point[0]-a[0])
                positive = positive || cross>1e-7;negative = negative || cross < -1e-7
            }
            return polygon.count>=3 && !(positive && negative)
        }
    }
}
