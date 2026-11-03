import Foundation
import Vision
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import simd

/// Observed framed artwork, attached to accepted walls by calibrated camera rays.
/// Does not infer arbitrary 3D objects, mirrors, or invented wall decorations.
enum HomeWallDecor {
    struct Record:Codable {
        let id:UUID,roomID:UUID,wallID:UUID
        let transform:[Double],width:Double,height:Double
        let frameIDs:[UUID],texturePhotoID:UUID
        let texturePhotoDigest:String,textureDigest:String
        let photoQuad:[[Double]],minimumRecognition:Double
        let positionBasis:String
    }
    struct Item { let record:Record,texture:Data }
    struct Wall { let id:UUID,transform:[Double],width:Double,height:Double,thickness:Double }
    struct Placement { let wallID:UUID,transform:[Double],width:Double,height:Double,quad:[SIMD2<Double>] }
    private struct Observation { let placement:Placement,frame:ScanReferenceFrame,score:Double,image:CGImage,pixels:Double }

    static func walls(room:HomeFloorRoom)->[Wall] {
        guard let floor=HomeDesignGeometry.floorElevation(room) else { return [] }
        var values=[Wall]()
        for (i,a) in room.plan.vertices.enumerated() {
            let b=room.plan.vertices[(i+1)%room.plan.vertices.count],length=hypot(b.x-a.x,b.z-a.z)
            guard length>0.001 else { continue }
            values.append(.init(id:a.id,transform:ManualPlanBuilder.matrix(x:(a.x+b.x)/2,y:floor+room.height/2,z:(a.z+b.z)/2,tx:(b.x-a.x)/length,tz:(b.z-a.z)/length),width:length,height:room.height,thickness:room.plan.thickness))
        }
        for wall in room.internalWalls { values.append(.init(id:wall.id,transform:wall.transform,width:wall.dimensions[0],height:wall.dimensions[1],thickness:max(0.08,wall.dimensions[2]))) }
        return values
    }

    static func estimate(room:HomeFloorRoom,catalog:SceneObjectCatalog,frames:[ScanReferenceFrame])throws->[Item] {
        guard catalog.isValid,frames.count<=64 else { return [] }
        let walls=walls(room:room),boxes=catalog.objects.compactMap(ScanPhotoProjection.Box.init),classifier=VNClassifyImageRequest()
        let context=CIContext(options:[.cacheIntermediates:false])
        var observations=[Observation]()
        for frame in frames {
            try Task.checkCancellation()
            guard ScanPhotoProjection.isRigid(frame.cameraTransform),ScanPhotoProjection.validIntrinsics(frame),
                  let source=CGImageSourceCreateWithData(frame.jpeg as CFData,nil),
                  let image=CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,kCGImageSourceThumbnailMaxPixelSize:1024] as CFDictionary) else { continue }
            let detector=VNDetectRectanglesRequest();detector.minimumSize=0.025;detector.maximumObservations=16
            detector.minimumConfidence=0.65;detector.minimumAspectRatio=0.35;detector.quadratureTolerance=25
            do { try VNImageRequestHandler(cgImage:image,orientation:.up).perform([detector]) } catch { continue }
            for rectangle in detector.results ?? [] {
                try Task.checkCancellation()
                let points=[rectangle.topLeft,rectangle.topRight,rectangle.bottomRight,rectangle.bottomLeft].map{SIMD2(Double($0.x),1-Double($0.y))}
                guard let placement=place(quad:points,frame:frame,walls:walls,boxes:boxes) else { continue }
                let box=rectangle.boundingBox
                guard let crop=image.cropping(to:CGRect(x:box.minX*Double(image.width),y:(1-box.maxY)*Double(image.height),width:box.width*Double(image.width),height:box.height*Double(image.height)).integral) else { continue }
                let score:Double
                do {
                    let orientation:CGImagePropertyOrientation=[0:.up,90:.right,180:.down,270:.left][frame.displayRotation] ?? .up
                    try VNImageRequestHandler(cgImage:crop,orientation:orientation).perform([classifier])
                    let labels=classifier.results ?? [],art=Double(labels.first{$0.identifier=="art"}?.confidence ?? 0),framed=Double(labels.first{$0.identifier=="frame"}?.confidence ?? 0)
                    let painting=Double(labels.first{$0.identifier=="painting"}?.confidence ?? 0)
                    guard art>=0.55,framed>=0.55,painting>=0.12 else { continue };score=min(art,framed)
                } catch { continue }
                guard observations.count<64,let rectified=rectify(image,quad:placement.quad,context:context) else { continue }
                observations.append(.init(placement:placement,frame:frame,score:score,image:rectified,pixels:Double(rectified.width*rectified.height)))
            }
        }
        // Largest outer frame wins over a nested inner rectangle from the same view.
        observations.sort{ $0.placement.width*$0.placement.height > $1.placement.width*$1.placement.height }
        var groups=[[Observation]]()
        for observation in observations {
            if let i=groups.firstIndex(where:{sameArtwork($0[0].placement,observation.placement)}) {
                if !groups[i].contains(where:{$0.frame.id==observation.frame.id}) { groups[i].append(observation) }
            } else { groups.append([observation]) }
        }
        var items=[Item]()
        for group in groups.prefix(12) {
            guard let best=group.max(by:{$0.pixels<$1.pixels}) else { continue }
            let multiple=HomeWindowDetails.distinct(group.map(\.frame))
            // A complete, strongly recognised frame can be kept even when another
            // view clips it. Record the single-view assumption rather than ask users
            // to retake photographs merely to recover a small decoration.
            guard multiple || (best.score>=0.85 && best.pixels>=4_000),let texture=png(best.image) else { continue }
            let p=best.placement,t=p.transform
            let key=room.id.uuidString+"/art/"+p.wallID.uuidString+"/"+[t[12],t[13],t[14]].map{String(Int(($0*10).rounded()))}.joined(separator:"/")
            let id=HomeFloorPlanReader.stableID(key)
            let record=Record(id:id,roomID:room.id,wallID:p.wallID,transform:t,width:p.width,height:p.height,
                frameIDs:group.map{$0.frame.id}.sorted{$0.uuidString<$1.uuidString},texturePhotoID:best.frame.id,
                texturePhotoDigest:best.frame.digest,textureDigest:HomeStructureDraft.digest(texture),photoQuad:p.quad.map{[$0.x,$0.y]},
                minimumRecognition:group.map(\.score).min() ?? 0,positionBasis:(multiple ? "multi-view":"single-view-high-recognition")+"-framed-art-camera-rays-to-accepted-wall-coplanarity-assumed")
            items.append(.init(record:record,texture:texture))
        }
        return items
    }

    /// Raw JPEG UV (top-left) → nearest accepted wall. Reject openings, occlusion,
    /// implausible sizes and quadrilaterals that do not lie upright on that wall.
    static func place(quad:[SIMD2<Double>],frame:ScanReferenceFrame,walls:[Wall],boxes:[ScanPhotoProjection.Box])->Placement? {
        guard quad.count==4,quad.allSatisfy({$0.x>0.01 && $0.x<0.99 && $0.y>0.01 && $0.y<0.99}),
              ScanPhotoProjection.isRigid(frame.cameraTransform),ScanPhotoProjection.validIntrinsics(frame),let camera=ScanPhotoProjection.matrix(frame.cameraTransform) else { return nil }
        let k=frame.intrinsics,intrinsics=simd_double3x3(columns:(SIMD3(k[0],k[1],k[2]),SIMD3(k[3],k[4],k[5]),SIMD3(k[6],k[7],k[8]))),inverse=intrinsics.inverse
        let origin=SIMD3(camera.columns.3.x,camera.columns.3.y,camera.columns.3.z)
        let openings=boxes.filter{[.door,.window,.opening].contains($0.object.kind)}
        var candidates=[(Double,Placement)]()
        for wall in walls {
            guard let transform=ScanPhotoProjection.matrix(wall.transform) else { continue }
            let center=SIMD3(transform.columns.3.x,transform.columns.3.y,transform.columns.3.z),axis=SIMD3(transform.columns.0.x,transform.columns.0.y,transform.columns.0.z)
            var normal=SIMD3(transform.columns.2.x,transform.columns.2.y,transform.columns.2.z)
            if simd_dot(origin-center,normal)<0 { normal = -normal }
            let plane=center+normal*(wall.thickness/2+0.012),horizontal=simd_cross(SIMD3<Double>(0,1,0),normal)
            var hits=[(SIMD3<Double>,SIMD2<Double>)]()
            let middleUV=quad.reduce(SIMD2<Double>.zero,+)/4
            for uv in quad+[middleUV] {
                let sensor=inverse*SIMD3(uv.x*Double(frame.width),uv.y*Double(frame.height),1)
                let direction4=camera*SIMD4(sensor.x,-sensor.y,-sensor.z,0),direction=SIMD3(direction4.x,direction4.y,direction4.z),denominator=simd_dot(direction,normal)
                guard abs(denominator)>0.15 else { break }
                let distance=simd_dot(plane-origin,normal)/denominator
                guard distance>0.20,distance<6 else { break }
                let hit=origin+direction*distance,delta=hit-center
                guard abs(simd_dot(delta,axis))<wall.width/2-0.01,abs(delta.y)<wall.height/2-0.01,
                      !openings.contains(where:{$0.containsSurface(hit)}) else { break }
                // Ignore the source fragments of this same accepted plane, but never
                // ignore furniture, a crossing partition, or another room's wall.
                let occluders=boxes.filter { box in
                    guard box.object.kind == .wall else { return true }
                    let t=box.object.transform,n=SIMD3(t[8],t[9],t[10]),c=SIMD3(t[12],t[13],t[14])
                    return abs(simd_dot(n,normal))<0.995 || abs(simd_dot(c-center,normal))>0.08
                }
                guard !ScanPhotoProjection.occluded(from:origin,to:hit,target:wall.id,boxes:occluders,openings:openings) else { break }
                hits.append((hit,uv))
            }
            guard hits.count==5 else { continue };hits.removeLast()
            let middle=hits.reduce(SIMD3<Double>.zero){$0+$1.0}/4
            let coords=hits.map{SIMD2(simd_dot($0.0-middle,horizontal),$0.0.y-middle.y)}
            let width=coords.map(\.x).max()!-coords.map(\.x).min()!,height=coords.map(\.y).max()!-coords.map(\.y).min()!
            guard (0.12...1.5).contains(width),(0.12...1.5).contains(height),middle.y>center.y-wall.height/2+0.6 else { continue }
            var ordered=[SIMD2<Double>]()
            for corner in [SIMD2(-1.0,1.0),SIMD2(1.0,1.0),SIMD2(1.0,-1.0),SIMD2(-1.0,-1.0)] {
                guard let index=coords.indices.min(by:{simd_distance(coords[$0],corner*SIMD2(width/2,height/2))<simd_distance(coords[$1],corner*SIMD2(width/2,height/2))}),
                      abs(coords[index].x-corner.x*width/2)<max(0.025,width*0.13),abs(coords[index].y-corner.y*height/2)<max(0.025,height*0.13) else { break }
                ordered.append(hits[index].1)
            }
            guard ordered.count==4,Set(ordered.map{"\($0.x),\($0.y)"}).count==4 else { continue }
            let pose=[horizontal.x,horizontal.y,horizontal.z,0,0,1,0,0,normal.x,normal.y,normal.z,0,middle.x,middle.y,middle.z,1]
            candidates.append((simd_distance(origin,middle),.init(wallID:wall.id,transform:pose,width:width,height:height,quad:ordered)))
        }
        return candidates.min(by:{$0.0<$1.0})?.1
    }
    private static func sameArtwork(_ a:Placement,_ b:Placement)->Bool {
        guard a.wallID==b.wallID else { return false }
        let distance=sqrt((12...14).reduce(0){$0+pow(a.transform[$1]-b.transform[$1],2)})
        return distance<min(a.width,b.width)*0.35 && min(a.width,b.width)/max(a.width,b.width)>0.60 && min(a.height,b.height)/max(a.height,b.height)>0.60
    }
    private static func rectify(_ image:CGImage,quad:[SIMD2<Double>],context:CIContext)->CGImage? {
        guard let filter=CIFilter(name:"CIPerspectiveCorrection") else { return nil }
        filter.setValue(CIImage(cgImage:image),forKey:kCIInputImageKey)
        for (key,p) in zip(["inputTopLeft","inputTopRight","inputBottomRight","inputBottomLeft"],quad) {
            filter.setValue(CIVector(x:p.x*Double(image.width),y:(1-p.y)*Double(image.height)),forKey:key)
        }
        guard let output=filter.outputImage,output.extent.width>8,output.extent.height>8 else { return nil }
        let scale=min(1,512/max(output.extent.width,output.extent.height)),scaled=output.transformed(by:CGAffineTransform(scaleX:scale,y:scale))
        return context.createCGImage(scaled,from:scaled.extent)
    }
    private static func png(_ image:CGImage)->Data? {
        let data=NSMutableData()
        guard let destination=CGImageDestinationCreateWithData(data,UTType.png.identifier as CFString,1,nil) else { return nil }
        CGImageDestinationAddImage(destination,image,nil)
        return CGImageDestinationFinalize(destination) ? data as Data:nil
    }
    static func meshes(item:Item)->[ManualPlanMesh] {
        let r=item.record,id=r.id.uuidString.replacingOccurrences(of:"-",with:""),prefix="HSFixture_"+r.wallID.uuidString.replacingOccurrences(of:"-",with:"")+"_Art"+id
        let w=r.width,h=r.height,border=min(0.022,min(w,h)*0.09)
        var result=[ManualPlanMesh]()
        for (i,rect) in [[-w/2,-w/2+border,-h/2,h/2],[w/2-border,w/2,-h/2,h/2],[-w/2+border,w/2-border,-h/2,-h/2+border],[-w/2+border,w/2-border,h/2-border,h/2]].enumerated() {
            var mesh=ManualPlanMesh(name:prefix+"Frame\(i)",transform:r.transform,material:"ArtFrame"+id)
            mesh.prism([[rect[0],0],[rect[1],0],[rect[1],0.022],[rect[0],0.022]],bottom:rect[2],top:rect[3]);result.append(mesh)
        }
        var face=ManualPlanMesh(name:prefix+"Image",transform:r.transform,material:"ArtImage"+id)
        let x=w/2-border/2,y=h/2-border/2,z=0.024
        face.triangle([-x,-y,z],[x,-y,z],[x,y,z]);face.triangle([-x,-y,z],[x,y,z],[-x,y,z])
        face.uv=[[0,0],[1,0],[1,1],[0,0],[1,1],[0,1]];result.append(face)
        return result
    }
}
