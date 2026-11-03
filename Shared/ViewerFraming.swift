import Foundation
import simd

/// A transient orbit frame. No room, device or furniture position is changed.
enum ViewerFrameDirection:String,CaseIterable {
    case oblique,top,front
    var title:String { switch self { case .oblique:return "斜视";case .top:return "俯视";case .front:return "正视" } }
    var angles:(yaw:Double,pitch:Double) { switch self { case .oblique:return (0.65,0.8);case .top:return (0,1.5);case .front:return (0,0.05) } }
}
struct ViewerFrameBounds:Equatable {
    let min:SIMD3<Double>
    let max:SIMD3<Double>
    var center:SIMD3<Double> { (min+max)/2 }
    var isValid:Bool {
        (0..<3).allSatisfy { min[$0].isFinite && max[$0].isFinite && abs(min[$0])<=10000 && abs(max[$0])<=10000 && max[$0]>=min[$0] }
        && simd_length(max-min)>0.0001
    }
    var corners:[SIMD3<Double>] {
        (0..<8).map { i in SIMD3(i&1==0 ? min.x:max.x,i&2==0 ? min.y:max.y,i&4==0 ? min.z:max.z) }
    }
}
enum ViewerFraming {
    /// Fit all eight corners to both perspective axes, with a 12% margin.
    /// Depth along the orbit direction matters; a diagonal-length multiplier does not fit portrait viewports.
    static func pose(bounds:ViewerFrameBounds,width:Double,height:Double,yaw:Double,pitch:Double,verticalFOV:Double=60)throws->ViewerCameraPose {
        guard bounds.isValid,[width,height,yaw,pitch,verticalFOV].allSatisfy(\.isFinite),width>0,height>0,
              (0.05...1.5).contains(pitch),abs(yaw)<=1_000_000,(1...179).contains(verticalFOV) else { throw Failure.invalid }
        let vertical=tan(verticalFOV * .pi/360)*0.88,horizontal=vertical*width/height
        let n=SIMD3(sin(yaw)*cos(pitch),sin(pitch),cos(yaw)*cos(pitch))
        let right=SIMD3(cos(yaw),0,-sin(yaw)),up=simd_cross(n,right)
        var distance=0.5
        for corner in bounds.corners {
            let d=corner-bounds.center,depth=simd_dot(d,n)
            distance=Swift.max(distance,depth+abs(simd_dot(d,right))/horizontal,depth+abs(simd_dot(d,up))/vertical,depth+0.02)
        }
        guard distance.isFinite,distance<=100 else { throw Failure.distant }
        let c=bounds.center
        return .init(center:[c.x,c.y,c.z],distance:distance,yaw:yaw,pitch:pitch)
    }
    enum Failure:LocalizedError,Equatable {
        case invalid,distant
        var errorDescription:String? { switch self {
        case .invalid:return "当前模型或画面尚不能适应，请等待加载后重试。"
        case .distant:return "房间布局跨度过大，请只看单间，或返回房间对齐缩小房间间距。"
        } }
    }
}
