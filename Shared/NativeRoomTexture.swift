import Foundation
import ModelIO
import RealityKit
import CoreVideo
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import simd

/// Reprojects observed photographs into the EXISTING UV layout. No vertices,
/// normals, indices, material bindings or transforms are exported or modified.
enum NativeRoomTexture {
    enum Failure:LocalizedError {
        case unsupported,invalid,limit,timedOut
        var errorDescription:String? {
            switch self {
            case .unsupported:return "这份扫描暂不支持纹理增强，原模型已保留。"
            case .invalid:return "原始照片与模型资料不一致，原模型已保留。"
            case .limit:return "本次资料超出纹理处理范围，原模型已保留。"
            case .timedOut:return "纹理增强用时较长，已停止。可以稍后重试，原模型已保留。"
            }
        }
    }
    struct Surface:Sendable {
        let points:[SIMD3<Float>],uv:[SIMD2<Float>],indices:[UInt32],texture:String
        static func load(_ model:URL,transform:simd_float4x4=matrix_identity_float4x4)throws->Self {
            try autoreleasepool {
                let asset=MDLAsset(url:model),meshes=asset.childObjects(of:MDLMesh.self).compactMap { $0 as? MDLMesh }
                guard meshes.count==1,let mesh=meshes.first,mesh.vertexCount<=100_000,
                      let p=mesh.vertexAttributeData(forAttributeNamed:MDLVertexAttributePosition,as:.float3),p.stride>=12,
                      let t=mesh.vertexAttributeData(forAttributeNamed:MDLVertexAttributeTextureCoordinate,as:.float2),t.stride>=8,
                      let subs=mesh.submeshes,subs.count==1,let sub=subs[0] as? MDLSubmesh,
                      sub.geometryType == .triangles,sub.indexCount>0,sub.indexCount%3==0,sub.indexCount<=300_000,
                      let material=sub.material else { throw Failure.unsupported }
                let textures=(0..<material.count).compactMap { material[$0] }.filter { $0.semantic == .baseColor }.compactMap(\.stringValue).filter { $0.hasSuffix(".png]") }
                guard textures.count==1,let path=textures.first,let a=path.lastIndex(of:"[") else { throw Failure.unsupported }
                let texture=String(path[path.index(after:a)..<path.index(before:path.endIndex)])
                guard !texture.hasPrefix("/"),!texture.split(separator:"/").contains("..") else { throw Failure.invalid }
                let matrix=transform*MDLTransform.globalTransform(with:mesh,atTime:0)
                var points=[SIMD3<Float>](),uv=[SIMD2<Float>]()
                for i in 0..<mesh.vertexCount {
                    let b=p.dataStart.advanced(by:i*p.stride),c=t.dataStart.advanced(by:i*t.stride)
                    let v=matrix*SIMD4(b.load(as:Float.self),b.load(fromByteOffset:4,as:Float.self),b.load(fromByteOffset:8,as:Float.self),1)
                    let st=SIMD2(c.load(as:Float.self),c.load(fromByteOffset:4,as:Float.self))
                    guard (0..<3).allSatisfy({ v[$0].isFinite && abs(v[$0])<100 }),st.x.isFinite,st.y.isFinite,
                          (0...1).contains(st.x),(0...1).contains(st.y) else { throw Failure.invalid }
                    points.append(SIMD3(v.x,v.y,v.z));uv.append(st)
                }
                let raw=sub.indexBuffer.map().bytes
                var indices=[UInt32]()
                for i in 0..<sub.indexCount {
                    let index:UInt32
                    switch sub.indexType {
                    case .uInt8:index=UInt32(raw.load(fromByteOffset:i,as:UInt8.self))
                    case .uInt16:index=UInt32(raw.load(fromByteOffset:i*2,as:UInt16.self))
                    case .uInt32:index=raw.load(fromByteOffset:i*4,as:UInt32.self)
                    default:throw Failure.unsupported
                    }
                    guard Int(index)<points.count else { throw Failure.invalid };indices.append(index)
                }
                return .init(points:points,uv:uv,indices:indices,texture:texture)
            }
        }
    }
    struct View:Sendable {
        let url:URL,inverse:simd_float4x4,k:simd_float3x3,width:Int,height:Int
        let depthWidth:Int,depthHeight:Int,depth:[Float]
        var sessionID:UUID?=nil
        func mapped(_ toCanonical:simd_float4x4)->Self {
            .init(url:url,inverse:inverse*toCanonical.inverse,k:k,width:width,height:height,depthWidth:depthWidth,depthHeight:depthHeight,depth:depth,sessionID:sessionID)
        }
        func project(_ point:SIMD3<Float>)->SIMD3<Float>? {
            let p=inverse*SIMD4(point,1),z = -p.z
            guard z.isFinite,(0.18...6).contains(z) else { return nil }
            let x=k[0][0]*p.x/z+k[2][0],y=k[2][1]-k[1][1]*p.y/z
            guard x>=2,y>=2,x<Float(width-2),y<Float(height-2) else { return nil }
            return .init(x/Float(width),y/Float(height),z)
        }
        /// Actual sensor depths only. Unknowns and discontinuities veto a pixel.
        func supports(_ p:SIMD3<Float>)->Bool {
            guard p.x.isFinite,p.y.isFinite,p.z.isFinite,(0..<1).contains(p.x),(0..<1).contains(p.y) else { return false }
            let x=Int(p.x*Float(depthWidth)),y=Int(p.y*Float(depthHeight)),t=max(0.025,p.z*0.015)
            for (dx,dy) in [(0,0),(-1,0),(1,0),(0,-1),(0,1)] {
                let a=x+dx,b=y+dy
                guard a>=0,b>=0,a<depthWidth,b<depthHeight else { return false }
                let d=depth[b*depthWidth+a]
                guard d.isFinite,d>=0.18,abs(d-p.z)<=t else { return false }
            }
            return true
        }
        static func load(_ url:URL)throws->Self? {
            guard #available(iOS 18.0,macOS 15.0,macCatalyst 18.0,*) else { return nil }
            return try autoreleasepool {
                let s=try PhotogrammetrySample(contentsOf:url)
                guard let camera=s.camera,let d=s.depthDataMap,CVPixelBufferGetPixelFormatType(d)==kCVPixelFormatType_DepthFloat32 else { return nil }
                let m=camera.transform,k=camera.intrinsics
                guard (0..<4).allSatisfy({ c in (0..<4).allSatisfy { m[c][$0].isFinite } }),
                      (0..<3).allSatisfy({ c in (0..<3).allSatisfy { k[c][$0].isFinite } }),
                      k[0][0]>0,k[1][1]>0,abs(simd_determinant(m)-1)<0.01 else { throw Failure.invalid }
                let w=CVPixelBufferGetWidth(d),h=CVPixelBufferGetHeight(d)
                guard w>0,h>0,w<=512,h<=512 else { throw Failure.limit }
                CVPixelBufferLockBaseAddress(d,.readOnly);defer { CVPixelBufferUnlockBaseAddress(d,.readOnly) }
                guard let start=CVPixelBufferGetBaseAddress(d) else { return nil }
                let stride=CVPixelBufferGetBytesPerRow(d)
                var depth=[Float](repeating:0,count:w*h)
                for y in 0..<h { for x in 0..<w { depth[y*w+x]=start.load(fromByteOffset:y*stride+x*4,as:Float.self) } }
                let iw=CVPixelBufferGetWidth(s.image),ih=CVPixelBufferGetHeight(s.image)
                guard iw>0,ih>0,iw<=8192,ih<=8192 else { throw Failure.limit }
                return .init(url:url,inverse:camera.transform.inverse,k:camera.intrinsics,width:iw,height:ih,depthWidth:w,depthHeight:h,depth:depth,sessionID:s.sessionID)
            }
        }
    }
    struct Raster {
        let width:Int,height:Int
        var pixels:[UInt8]
        static func load(_ url:URL,side:Int?=nil)throws->Self {
            guard let source=CGImageSourceCreateWithURL(url as CFURL,[kCGImageSourceShouldCache:false] as CFDictionary),
                  let image=CGImageSourceCreateImageAtIndex(source,0,[kCGImageSourceShouldCache:false] as CFDictionary) else { throw Failure.invalid }
            let w=side ?? image.width,h=side ?? image.height
            guard (1...4096).contains(w),(1...4096).contains(h) else { throw Failure.limit }
            var bytes=[UInt8](repeating:0,count:w*h*4)
            let ok=bytes.withUnsafeMutableBytes { raw -> Bool in
                guard let context=CGContext(data:raw.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.interpolationQuality = .high;context.draw(image,in:CGRect(x:0,y:0,width:w,height:h));return true
            }
            guard ok else { throw Failure.invalid };return .init(width:w,height:h,pixels:bytes)
        }
        func color(_ u:Float,_ v:Float)->SIMD3<Float> {
            let x=min(Float(width-1),max(0,u*Float(width)-0.5)),y=min(Float(height-1),max(0,v*Float(height)-0.5))
            let a=Int(x),b=Int(y),c=min(width-1,a+1),d=min(height-1,b+1),tx=x-Float(a),ty=y-Float(b)
            func value(_ x:Int,_ y:Int)->SIMD3<Float> { let i=(y*width+x)*4;return .init(Float(pixels[i]),Float(pixels[i+1]),Float(pixels[i+2])) }
            return simd_mix(simd_mix(value(a,b),value(c,b),SIMD3(repeating:tx)),simd_mix(value(a,d),value(c,d),SIMD3(repeating:tx)),SIMD3(repeating:ty))
        }
        func write(_ url:URL)throws {
            let data=Data(pixels)
            guard let provider=CGDataProvider(data:data as CFData),let image=CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:width*4,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:.init(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue),provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent),
                  let writer=CGImageDestinationCreateWithURL(url as CFURL,UTType.png.identifier as CFString,1,nil) else { throw Failure.invalid }
            CGImageDestinationAddImage(writer,image,nil)
            guard CGImageDestinationFinalize(writer) else { throw Failure.invalid }
        }
    }
    struct Report:Codable,Sendable { let version:Int,faces:Int,selectedFaces:Int,writtenPixels:Int,sourceViews:Int,atlasSide:Int,seconds:Double }
    /// Original diffuse fills every unsupported texel. Pixel writes are work
    /// counts, not unique coverage, sharpness scores or completeness claims.
    static func bake(surface:Surface,views:[View],diffuse:URL,output:URL,side:Int=4096,detailOnly:Bool=true,maximumSeconds:Double=45,stage:(@Sendable (String)->Void)?=nil)throws->Report {
        guard [2048,4096].contains(side),!views.isEmpty,views.count<=128,surface.indices.count<=300_000,
              maximumSeconds.isFinite,maximumSeconds>0 else { throw Failure.limit }
        let start=Date();func check()throws { try Task.checkCancellation();if Date().timeIntervalSince(start)>maximumSeconds { throw Failure.timedOut } }
        let faces=surface.indices.count/3
        var groups=[[Int]](repeating:[],count:views.count),selected=0
        for face in 0..<faces {
            if face%256==0 { try check() }
            let ids=(0..<3).map { Int(surface.indices[face*3+$0]) },p=ids.map { surface.points[$0] },center=(p[0]+p[1]+p[2])/3
            let normal=simd_cross(p[1]-p[0],p[2]-p[0]),n=simd_length(normal)
            guard n>1e-9 else { continue }
            var best = -1,bestScore:Float=0
            for (i,v) in views.enumerated() {
                guard let q=v.project(center),v.supports(q) else { continue }
                let eye=v.inverse.inverse.columns.3,camera=SIMD3(eye.x,eye.y,eye.z)-center
                let angle=abs(simd_dot(normal,camera)/(n*simd_length(camera)))
                guard angle>0.35,p.allSatisfy({ v.project($0).map(v.supports) ?? false }) else { continue }
                let score=angle*v.k[0][0]/q.z
                if score>bestScore { best=i;bestScore=score }
            }
            if best>=0 { groups[best].append(face);selected+=1 }
        }
        var atlas=try Raster.load(diffuse,side:side),written=0,used=0
        stage?("atlas-loaded")
        for i in views.indices where !groups[i].isEmpty {
            try check();used+=1
            try autoreleasepool {
                let view=views[i],photo=try Raster.load(view.url)
                stage?("photo-\(i)-loaded")
                guard photo.width==view.width,photo.height==view.height else { throw Failure.invalid }
                for face in groups[i] {
                    if face%64==0 { try check() }
                    let ids=(0..<3).map { Int(surface.indices[face*3+$0]) },p=ids.map { surface.points[$0] }
                    let t=ids.map { id in SIMD2(surface.uv[id].x*Float(side)-0.5,(1-surface.uv[id].y)*Float(side)-0.5) }
                    let e=t[1]-t[0],f=t[2]-t[0],det=e.x*f.y-e.y*f.x
                    guard abs(det)>1e-6 else { continue }
                    let x0=max(0,Int(floor(t.map(\.x).min()!))),x1=min(side-1,Int(ceil(t.map(\.x).max()!)))
                    let y0=max(0,Int(floor(t.map(\.y).min()!))),y1=min(side-1,Int(ceil(t.map(\.y).max()!)))
                    guard x0<=x1,y0<=y1 else { continue }
                    for y in y0...y1 { if y%64==0 { try check() };for x in x0...x1 {
                        let d=SIMD2(Float(x),Float(y))-t[0],b=(d.x*f.y-d.y*f.x)/det,c=(e.x*d.y-e.y*d.x)/det,a=1-b-c
                        guard a>=0,b>=0,c>=0,let q=view.project(a*p[0]+b*p[1]+c*p[2]),view.supports(q) else { continue }
                        let color=photo.color(q.x,q.y),index=(y*side+x)*4
                        let base=SIMD3(Float(atlas.pixels[index]),Float(atlas.pixels[index+1]),Float(atlas.pixels[index+2]))
                        let result:SIMD3<Float>
                        if detailOnly {
                            let dx:Float=10/Float(photo.width),dy:Float=10/Float(photo.height)
                            let smooth=(photo.color(q.x-dx,q.y)+photo.color(q.x+dx,q.y)+photo.color(q.x,q.y-dy)+photo.color(q.x,q.y+dy))/4
                            guard simd_length(smooth-base)<70 else { continue }
                            // Leave the shared edges at the native colour. A
                            // different best photo must not draw triangle seams.
                            let feather=min(1,min(a,min(b,c))*12)
                            result=base+feather*simd_clamp(color-smooth,SIMD3(repeating:-20),SIMD3(repeating:20))
                        } else { result=color }
                        for channel in 0..<3 { atlas.pixels[index+channel]=UInt8(min(255,max(0,result[channel].rounded()))) };written+=1
                    } }
                }
            }
        }
        stage?("before-png");try check();try atlas.write(output);stage?("png-written")
        return .init(version:1,faces:faces,selectedFaces:selected,writtenPixels:written,sourceViews:used,atlasSide:side,seconds:Date().timeIntervalSince(start))
    }
}
