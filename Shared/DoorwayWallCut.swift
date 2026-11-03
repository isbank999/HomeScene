import Foundation
struct DoorwayRect:Equatable {
    let minX:Double
    let minY:Double
    let maxX:Double
    let maxY:Double
    var isValid:Bool { [minX,minY,maxX,maxY].allSatisfy(\.isFinite) && maxX-minX > 0.000001 && maxY-minY > 0.000001 }
    var area:Double { (maxX-minX)*(maxY-minY) }
}
enum DoorwayWallCut {
    /// Exact rectangular subdivision; overlapping holes are removed once, with bounded cell count.
    static func cells(wall:DoorwayRect,holes:[DoorwayRect])->[DoorwayRect]? {
        guard wall.isValid,holes.count <= 32 else { return nil }
        let clipped=holes.filter(\.isValid).map { DoorwayRect(minX:max(wall.minX,$0.minX),minY:max(wall.minY,$0.minY),maxX:min(wall.maxX,$0.maxX),maxY:min(wall.maxY,$0.maxY)) }.filter(\.isValid)
        guard !clipped.isEmpty else { return nil }
        let xs=Array(Set([wall.minX,wall.maxX]+clipped.flatMap { [$0.minX,$0.maxX] })).sorted()
        let ys=Array(Set([wall.minY,wall.maxY]+clipped.flatMap { [$0.minY,$0.maxY] })).sorted()
        var result:[DoorwayRect]=[]
        for ix in 0..<(xs.count-1) { for iy in 0..<(ys.count-1) {
            let cell=DoorwayRect(minX:xs[ix],minY:ys[iy],maxX:xs[ix+1],maxY:ys[iy+1])
            guard cell.isValid else { continue }
            let x=(cell.minX+cell.maxX)/2,y=(cell.minY+cell.maxY)/2
            if !clipped.contains(where: { x > $0.minX && x < $0.maxX && y > $0.minY && y < $0.maxY }) { result.append(cell) }
        } }
        return result
    }
}
