import Foundation
import CoreGraphics
import Metal
import RealityKit

/// Render-only copies. Source materials, mesh data and textures are never rewritten.
/// The key light is an artistic world-space direction, independent of HomeKit lamps.
@MainActor enum SceneToonMaterials {
    struct Conversion {
        let material:any Material
        let converted:Bool
    }

    private final class BundleToken:NSObject {}
    private static let surfaceName="homeSceneToonSurface"
    private static let normalName="homeSceneToonGeometry"
    private static let outlineSurfaceName="homeSceneOutlineSurface"
    private static let outlineGeometryName="homeSceneOutlineGeometry"
    static let shaderFunctionNames=[surfaceName,normalName,outlineSurfaceName,outlineGeometryName]
    private static let toonTag:Float=45501
    private static let outlineTag:Float=45502
    private static var constructionFailure:String?
    private static let library:Result<any MTLLibrary,Error> = {
        guard let device=MTLCreateSystemDefaultDevice() else { return .failure(LoadError.noDevice) }
        let bundles=[Bundle.main,Bundle(for:BundleToken.self)]
        for bundle in bundles {
            if let value=try? device.makeDefaultLibrary(bundle:bundle),
               shaderFunctionNames.allSatisfy(value.functionNames.contains) {
                return .success(value)
            }
        }
        return .failure(LoadError.missingFunctions)
    }()

    private enum LoadError:LocalizedError {
        case noDevice,missingFunctions
        var errorDescription:String? {
            switch self {
            case .noDevice:return "当前设备没有可用的 Metal 渲染器，已保留原有材质。"
            case .missingFunctions:return "未能载入分段光照着色器，已保留原有材质。"
            }
        }
    }

    /// Nil means shader creation is available; unsupported material slots are deliberately retained.
    static var diagnosticMessage:String? {
        if let constructionFailure { return constructionFailure }
        if case .failure(let error)=library { return error.localizedDescription }
        return nil
    }

    /// Only regular opaque, unmasked standard materials can enter this render pass.
    /// SimpleMaterial has no public blending getter on the supported older OS versions;
    /// requiring no texture and an opaque tint avoids changing unknown texture alpha.
    static func isEligible(_ material:any Material)->Bool {
        if let pbr=material as? PhysicallyBasedMaterial {
            guard case .opaque=pbr.blending,pbr.opacityThreshold==nil,
                  pbr.baseColor.tint.cgColor.alpha>=0.999 else { return false }
            // Emissive objects have authored lighting semantics, including screens and lamp surfaces.
            if pbr.emissiveColor.texture != nil { return false }
            if pbr.emissiveIntensity>0 {
                guard let space=CGColorSpace(name:CGColorSpace.sRGB),
                      let rgb=pbr.emissiveColor.color.cgColor.converted(to:space,intent:.defaultIntent,options:nil),
                      let components=rgb.components,components.count>=3,
                      components.prefix(3).allSatisfy({ $0<=0.0001 }) else { return false }
            }
            return true
        }
        if let simple=material as? SimpleMaterial {
            return simple.color.tint.cgColor.alpha>=0.999 && simple.color.texture==nil
        }
        return false
    }

    static func isConverted(_ material:any Material)->Bool {
        guard let custom=material as? CustomMaterial else { return false }
        return custom.custom.value.w == toonTag
    }

    static func isOutline(_ material:any Material)->Bool {
        guard let custom=material as? CustomMaterial else { return false }
        return custom.custom.value.w == outlineTag
    }

    static func convert(_ original:any Material,softLighting:Bool=false)->Conversion {
        guard isEligible(original),case .success(let library)=library else {
            return Conversion(material:original,converted:false)
        }
        do {
            var value=try CustomMaterial(surfaceShader:.init(named:surfaceName,in:library),
                                         geometryModifier:.init(named:normalName,in:library),lightingModel:.unlit)
            if let pbr=original as? PhysicallyBasedMaterial {
                value.baseColor = .init(pbr.baseColor)
                value.textureCoordinateTransform=pbr.textureCoordinateTransform
                value.faceCulling=pbr.faceCulling
                // Explicit texture presence avoids depending on framework placeholder textures.
                value.custom.value=SIMD4(pbr.baseColor.texture == nil ? 0:1,softLighting ? 1:0,0,toonTag)
            } else if let simple=original as? SimpleMaterial {
                var pbr=PhysicallyBasedMaterial()
                pbr.baseColor = .init(tint:simple.color.tint)
                value.baseColor = .init(pbr.baseColor)
                value.custom.value=SIMD4(0,softLighting ? 1:0,0,toonTag)
                if #available(iOS 18,macOS 15,macCatalyst 18,*) { value.faceCulling=simple.faceCulling }
            }
            value.blending = .opaque
            return Conversion(material:value,converted:true)
        } catch {
            constructionFailure="分段光照材质创建失败，已保留原有材质：\(error.localizedDescription)"
            return Conversion(material:original,converted:false)
        }
    }

    /// One extra back-face-only pass per eligible mesh. Mixed transparent/special meshes are skipped
    /// entirely, so the hull cannot paint over a glass or intentionally invisible material slot.
    /// Use on a child that has only ModelComponent: never copy collision/input/physics components.
    /// Vertex expansion is GPU-only and does not change the CPU mesh's visual bounds.
    static func outlineMaterials(for originals:[any Material])->[any Material]? {
        guard !originals.isEmpty,originals.allSatisfy({ isConverted($0) || isEligible($0) }),
              case .success(let library)=library else { return nil }
        do {
            var value=try CustomMaterial(surfaceShader:.init(named:outlineSurfaceName,in:library),
                                         geometryModifier:.init(named:outlineGeometryName,in:library),lightingModel:.unlit)
            value.faceCulling = .front
            value.blending = .opaque
            // Target fraction of the vertical view span; shader clamps excessive far-distance expansion.
            value.custom.value=SIMD4(0.010,0,0,outlineTag)
            return originals.map { _ in value }
        } catch {
            constructionFailure="轮廓材质创建失败，已跳过描边：\(error.localizedDescription)"
            return nil
        }
    }
}
