import Foundation
import CoreGraphics
import Metal
import RealityKit

enum SceneSurfacePattern:String,Codable,CaseIterable {
    case woodPlanks,tiles
    var title:String { self == .woodPlanks ? "木地板纹理" : "瓷砖纹理" }
}

/// A local, deterministic albedo pattern. The object's tint supplies its color.
struct SceneSurfaceTexture:Codable,Equatable {
    var pattern:SceneSurfacePattern
    var repeatMeters:Double = 0.3
    var rotationDegrees:Double = 0
    var isValid:Bool {
        repeatMeters.isFinite && (0.05...5).contains(repeatMeters)
            && rotationDegrees.isFinite && (-180...180).contains(rotationDegrees)
    }
}

enum SceneSurfaceTextureFailure:Error { case invalid,unsupported,image }

/// No image files, random generator or network requests are involved.
enum SceneSurfacePatternImage {
    static let side=256
    static func make(_ pattern:SceneSurfacePattern)throws->CGImage {
        var bytes=[UInt8](repeating:255,count:side*side*4)
        let tau=Double.pi*2
        for y in 0..<side { for x in 0..<side {
            // Duplicate the boundary samples exactly so adjacent repeats meet cleanly.
            let u=Double(x == side-1 ? 0:x)/Double(side-1)
            let v=Double(y == side-1 ? 0:y)/Double(side-1)
            let intensity:Double
            switch pattern {
            case .woodPlanks:
                let board=u<0.5 ? 0.0:1.0
                let grain=sin(tau*(u*22+0.8*sin(tau*v)+0.22*sin(tau*v*3)))
                let fine=sin(tau*(u*71+0.25*sin(tau*v*2)))
                let boardTone=board == 0 ? 0.94:0.87
                let join=min(u,abs(u-0.5),1-u)<0.007
                let end=board == 0 ? min(v,1-v)<0.009:abs(v-0.5)<0.009
                intensity=(join || end) ? 0.57:boardTone+grain*0.035+fine*0.012
            case .tiles:
                let grout=min(u,v,1-u,1-v)<0.024
                let bevel=min(u,v,1-u,1-v)<0.039
                let stone=0.019*sin(tau*u*3)*sin(tau*v*2)+0.009*sin(tau*(u*7+v*5))
                intensity=grout ? 0.66:(bevel ? 0.84:0.96+stone)
            }
            let gray=UInt8(max(0,min(255,(intensity*255).rounded())))
            let i=(y*side+x)*4;bytes[i]=gray;bytes[i+1]=gray;bytes[i+2]=gray
        } }
        let data=Data(bytes) as CFData
        guard let provider=CGDataProvider(data:data),let image=CGImage(width:side,height:side,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:side*4,space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.last.rawValue),provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent) else { throw SceneSurfaceTextureFailure.image }
        return image
    }
}

@MainActor enum SceneSurfaceTextures {
    private static var resources:[SceneSurfacePattern:TextureResource]=[:]
    static func resource(_ pattern:SceneSurfacePattern)throws->TextureResource {
        if let cached=resources[pattern] { return cached }
        let texture=try TextureResource.generate(from:SceneSurfacePatternImage.make(pattern),withName:"HomeScene-Procedural-\(pattern.rawValue)",options:.init(semantic:.color))
        resources[pattern]=texture;return texture
    }
    static func materialTexture(_ pattern:SceneSurfacePattern)throws->MaterialParameters.Texture {
        let sampler=MTLSamplerDescriptor()
        sampler.sAddressMode = .repeat;sampler.tAddressMode = .repeat
        sampler.minFilter = .linear;sampler.magFilter = .linear;sampler.mipFilter = .linear
        return .init(try resource(pattern),sampler:.init(sampler))
    }
}

/// XY for walls and RoomPlan floors, XZ for manually built floors.
/// Choosing the two non-thickness dimensions also covers an explicitly oriented YZ floor.
enum SceneSurfacePlane:String {
    case xy,xz,yz
    var axes:(Int,Int) { switch self { case .xy:return (0,1);case .xz:return (0,2);case .yz:return (1,2) } }
    static func resolve(kind:SceneObjectKind,dimensions:[Double])->Self? {
        guard dimensions.count == 3,dimensions.allSatisfy({ $0.isFinite && $0>=0 }) else { return nil }
        if kind == .wall { return dimensions[0]>0 && dimensions[1]>0 ? .xy:nil }
        guard kind == .floor else { return nil }
        let axes=dimensions.indices.sorted { dimensions[$0]>dimensions[$1] }.prefix(2).sorted()
        guard axes.count == 2,dimensions[axes[0]]>0,dimensions[axes[1]]>0 else { return nil }
        return axes == [0,1] ? .xy:(axes == [0,2] ? .xz:.yz)
    }
    func transform(dimensions:[Double],texture:SceneSurfaceTexture)throws->MaterialParameterTypes.TextureCoordinateTransform {
        guard texture.isValid,dimensions.count == 3 else { throw SceneSurfaceTextureFailure.invalid }
        let (a,b)=axes
        guard dimensions[a].isFinite,dimensions[b].isFinite,dimensions[a]>0,dimensions[b]>0 else { throw SceneSurfaceTextureFailure.invalid }
        return .init(scale:[Float(dimensions[a]/texture.repeatMeters),Float(dimensions[b]/texture.repeatMeters)],rotation:Float(texture.rotationDegrees*Double.pi/180))
    }
}

@MainActor enum SceneSurfaceMeshes {
    /// Copies the mesh contents and changes UV0 only. Positions, topology, normals,
    /// material indices and every unrelated buffer remain intact; source resources stay immutable.
    static func planarCopy(_ source:MeshResource,plane:SceneSurfacePlane)throws->MeshResource {
        var contents=source.contents
        guard contents.models.count == 1,contents.instances.count<=1 else { throw SceneSurfaceTextureFailure.unsupported }
        if #available(iOS 18,macOS 15,macCatalyst 18,*) { guard contents.skeletons.isEmpty else { throw SceneSurfaceTextureFailure.unsupported } }
        for instance in contents.instances {
            for c in 0..<4 { for r in 0..<4 {
                guard abs(instance.transform[c][r]-(c == r ? 1:0))<0.000001 else { throw SceneSurfaceTextureFailure.unsupported }
            } }
        }
        let (a,b)=plane.axes,bounds=source.bounds,extent=bounds.max-bounds.min
        guard extent[a]>0.000001,extent[b]>0.000001 else { throw SceneSurfaceTextureFailure.unsupported }
        var total=0
        for var model in contents.models {
            for var part in model.parts {
                total += part.positions.count
                guard total<=250_000,part.positions.rate == .vertex,let triangles=part.triangleIndices,triangles.count<=1_500_000 else { throw SceneSurfaceTextureFailure.unsupported }
                if #available(iOS 18,macOS 15,macCatalyst 18,*) { guard part.skeletonID == nil,part.blendShapeNames.isEmpty else { throw SceneSurfaceTextureFailure.unsupported } }
                let uv=part.positions.map { position in SIMD2<Float>((position[a]-bounds.min[a])/extent[a],(position[b]-bounds.min[b])/extent[b]) }
                guard uv.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { throw SceneSurfaceTextureFailure.unsupported }
                part.textureCoordinates=MeshBuffer(uv)
                model.parts.update(part)
            }
            contents.models.update(model)
        }
        guard total>0 else { throw SceneSurfaceTextureFailure.unsupported }
        return try MeshResource.generate(from:contents)
    }
}
