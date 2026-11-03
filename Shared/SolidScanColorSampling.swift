import Foundation

/// A representative *observed* camera colour. Neighbour pixels must agree in
/// depth and hue with the projected centre; no averaging across silhouettes.
enum SolidScanColorSampling {
    static func sample(u:Double,v:Double,expectedDepth:Float,width:Int,height:Int,rgb:[UInt32],
                       depthWidth:Int,depthHeight:Int,depths:[Float],confidences:[UInt8]?) -> UInt32? {
        guard u.isFinite,v.isFinite,u>0.01,u<0.99,v>0.01,v<0.99,
              expectedDepth.isFinite,(0.15...6).contains(expectedDepth),
              (3...2048).contains(width),(3...2048).contains(height),rgb.count==width*height,
              (1...2048).contains(depthWidth),(1...2048).contains(depthHeight),depths.count==depthWidth*depthHeight,
              confidences == nil || confidences?.count==depths.count else { return nil }
        func depth(_ u:Double,_ v:Double)->Float? {
            let x=min(depthWidth-1,max(0,Int(u*Double(depthWidth)))),y=min(depthHeight-1,max(0,Int(v*Double(depthHeight))))
            let i=y*depthWidth+x,d=depths[i]
            guard d.isFinite,d>0,abs(d-expectedDepth)<=max(0.08,expectedDepth*0.04),
                  confidences.map({ $0[i]>=1 }) ?? true else { return nil }
            return d
        }
        guard let centreDepth=depth(u,v) else { return nil }
        let x=min(width-1,max(0,Int(u*Double(width)))),y=min(height-1,max(0,Int(v*Double(height))))
        let centre=rgb[y*width+x]
        guard centre<=0xffffff else { return nil }
        func distance(_ a:UInt32,_ b:UInt32)->Int {
            let r=Int((a>>16)&255)-Int((b>>16)&255),g=Int((a>>8)&255)-Int((b>>8)&255),blue=Int(a&255)-Int(b&255)
            return r*r+g*g+blue*blue
        }
        var candidates:[UInt32]=[centre]
        for dy in -1...1 { for dx in -1...1 where dx != 0 || dy != 0 {
            let nx=x+dx,ny=y+dy
            guard nx>=0,nx<width,ny>=0,ny<height else { continue }
            let color=rgb[ny*width+nx]
            guard color<=0xffffff,distance(color,centre)<=45*45,
                  let d=depth((Double(nx)+0.5)/Double(width),(Double(ny)+0.5)/Double(height)),
                  abs(d-centreDepth)<=max(0.025,centreDepth*0.015) else { continue }
            candidates.append(color)
        } }
        guard candidates.count>=3 else { return centre }
        // Medoid instead of mean/per-channel median: the returned RGB was
        // actually present in this frame. Keep the centre on equal-cost ties.
        var best=centre,cost=Int.max
        for candidate in candidates {
            let total=candidates.reduce(0) { $0+distance(candidate,$1) }
            if total<cost { best=candidate;cost=total }
        }
        return best
    }
}
