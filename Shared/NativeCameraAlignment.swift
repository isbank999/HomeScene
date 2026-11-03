import Foundation
import simd

/// Maps reconstructed camera poses back to the original AR coordinate system.
/// Residuals describe camera agreement, not room measurement accuracy.
struct NativeCameraAlignment:Codable,Sendable {
    struct Camera:Sendable { let name:String;let transform:[Double] }
    let matrix:[Double],scale:Double
    let matchedViews:Int,inlierViews:Int
    let medianPositionErrorMeters:Double,maximumPositionErrorMeters:Double,medianAngleDegrees:Double
    enum Failure:Error { case insufficientViews,unreliableAlignment }
    static func rigid(_ a:[Double])->Bool {
        guard ScanReferenceFrame.validTransform(a) else { return false }
        let r=rotation(a),identity=r.transpose*r
        return abs(simd_determinant(r)-1)<0.01 && (0..<3).allSatisfy { c in
            (0..<3).allSatisfy { row in abs(identity[c][row]-(c==row ? 1:0))<0.01 }
        }
    }
    static func solve(original:[Camera],reconstructed:[Camera])throws->Self {
        guard Set(original.map(\.name)).count==original.count,Set(reconstructed.map(\.name)).count==reconstructed.count,
              original.allSatisfy({ rigid($0.transform) }),reconstructed.allSatisfy({ rigid($0.transform) }),
              original.count<=128,reconstructed.count<=128 else { throw Failure.unreliableAlignment }
        let originals=Dictionary(uniqueKeysWithValues:original.map { ($0.name,$0) })
        let pairs=reconstructed.sorted { $0.name<$1.name }.compactMap { native in originals[native.name].map { (native,$0) } }
        guard pairs.count>=6,pairs.count*10>=original.count*7 else { throw Failure.insufficientViews }
        let x=pairs.map { position($0.0.transform) },y=pairs.map { position($0.1.transform) }
        let n=x.count
        var best:[Int]=[],bestError=Double.infinity
        // Deterministic bounded triples, with broad coverage even for 64 frames.
        var triples=[[Int]]()
        if n<=20 {
            for a in 0..<n { for b in (a+1)..<n { for c in (b+1)..<n { triples.append([a,b,c]) } } }
        } else {
            var seed:UInt64=0x48534e4154495645,seen=Set<String>()
            for _ in 0..<2048 {
                var ids=Set<Int>()
                while ids.count<3 { seed=seed &* 6364136223846793005 &+ 1;ids.insert(Int((seed>>32)%UInt64(n))) }
                let t=ids.sorted(),key=t.map(String.init).joined(separator:",")
                if seen.insert(key).inserted { triples.append(t) }
                if triples.count==1024 { break }
            }
        }
        for t in triples {
            try Task.checkCancellation()
            guard simd_length(simd_cross(x[t[1]]-x[t[0]],x[t[2]]-x[t[0]]))>0.0001,
                  simd_length(simd_cross(y[t[1]]-y[t[0]],y[t[2]]-y[t[0]]))>0.0001,
                  let f=fit(t.map { x[$0] },t.map { y[$0] }) else { continue }
            let errors=(0..<n).map { simd_distance(f.s*f.r*x[$0]+f.t,y[$0]) }
            let ids=errors.indices.filter { errors[$0]<0.05 },error=median(ids.map { errors[$0] })
            if ids.count>best.count || (ids.count==best.count && error<bestError) { best=ids;bestError=error }
        }
        guard best.count>=6,best.count*10>=n*8,let f=fit(best.map { x[$0] },best.map { y[$0] }),
              (0.25...4).contains(f.s) else { throw Failure.unreliableAlignment }
        let errors=best.map { simd_distance(f.s*f.r*x[$0]+f.t,y[$0]) }
        let angles=best.map { i -> Double in
            let delta=rotation(pairs[i].1.transform).transpose*f.r*rotation(pairs[i].0.transform)
            return acos(min(1,max(-1,(delta[0][0]+delta[1][1]+delta[2][2]-1)/2)))*180/Double.pi
        }
        let center=best.reduce(SIMD3<Double>.zero) { $0+y[$1] }/Double(best.count)
        let spread=best.map { simd_distance(y[$0],center) }.max() ?? 0
        guard spread>=0.10,median(errors)<=0.03,(errors.max() ?? 1)<=0.05,
              median(angles)<=8,(angles.max() ?? 180)<=15 else { throw Failure.unreliableAlignment }
        let m=simd_double4x4(SIMD4(f.r[0]*f.s,0),SIMD4(f.r[1]*f.s,0),SIMD4(f.r[2]*f.s,0),SIMD4(f.t,1))
        return .init(matrix:(0..<4).flatMap { c in (0..<4).map { m[c][$0] } },scale:f.s,matchedViews:n,inlierViews:best.count,
                     medianPositionErrorMeters:median(errors),maximumPositionErrorMeters:errors.max()!,medianAngleDegrees:median(angles))
    }
    private static func position(_ a:[Double])->SIMD3<Double> { .init(a[12],a[13],a[14]) }
    private static func rotation(_ a:[Double])->simd_double3x3 { .init(.init(a[0],a[1],a[2]),.init(a[4],a[5],a[6]),.init(a[8],a[9],a[10])) }
    private static func median(_ values:[Double])->Double { let v=values.sorted();return v.isEmpty ? .infinity:v.count%2==0 ? (v[v.count/2-1]+v[v.count/2])/2:v[v.count/2] }
    private static func fit(_ x:[SIMD3<Double>],_ y:[SIMD3<Double>])->(s:Double,r:simd_double3x3,t:SIMD3<Double>)? {
        let count=Double(x.count),mx=x.reduce(.zero,+)/count,my=y.reduce(.zero,+)/count
        var s=Array(repeating:Array(repeating:0.0,count:3),count:3),variance=0.0
        for i in x.indices {
            let a=x[i]-mx,b=y[i]-my;variance+=simd_length_squared(a)
            for row in 0..<3 { for col in 0..<3 { s[row][col]+=a[row]*b[col] } }
        }
        guard variance>0.000001 else { return nil }
        let trace=s[0][0]+s[1][1]+s[2][2]
        var a=[[trace,s[1][2]-s[2][1],s[2][0]-s[0][2],s[0][1]-s[1][0]],
               [s[1][2]-s[2][1],s[0][0]-s[1][1]-s[2][2],s[0][1]+s[1][0],s[0][2]+s[2][0]],
               [s[2][0]-s[0][2],s[0][1]+s[1][0],-s[0][0]+s[1][1]-s[2][2],s[1][2]+s[2][1]],
               [s[0][1]-s[1][0],s[0][2]+s[2][0],s[1][2]+s[2][1],-s[0][0]-s[1][1]+s[2][2]]]
        var v=(0..<4).map { row in (0..<4).map { row==$0 ? 1.0:0.0 } }
        for _ in 0..<64 {
            var p=0,q=1
            for i in 0..<4 { for j in (i+1)..<4 { if abs(a[i][j])>abs(a[p][q]) { p=i;q=j } } }
            if abs(a[p][q])<1e-12 { break }
            let theta=0.5*atan2(2*a[p][q],a[q][q]-a[p][p]),c=cos(theta),sn=sin(theta)
            let app=a[p][p],aqq=a[q][q],apq=a[p][q]
            for k in 0..<4 where k != p && k != q {
                let kp=a[k][p],kq=a[k][q];a[k][p]=c*kp-sn*kq;a[p][k]=a[k][p];a[k][q]=sn*kp+c*kq;a[q][k]=a[k][q]
            }
            a[p][p]=c*c*app-2*c*sn*apq+sn*sn*aqq;a[q][q]=sn*sn*app+2*c*sn*apq+c*c*aqq;a[p][q]=0;a[q][p]=0
            for k in 0..<4 { let kp=v[k][p],kq=v[k][q];v[k][p]=c*kp-sn*kq;v[k][q]=sn*kp+c*kq }
        }
        let index=(0..<4).max { a[$0][$0]<a[$1][$1] }!,r=simd_double3x3(simd_quatd(ix:v[1][index],iy:v[2][index],iz:v[3][index],r:v[0][index]).normalized)
        let scale=x.indices.reduce(0.0) { $0+simd_dot(y[$1]-my,r*(x[$1]-mx)) }/variance
        guard scale.isFinite,scale>0 else { return nil }
        return (scale,r,my-scale*r*mx)
    }
}
