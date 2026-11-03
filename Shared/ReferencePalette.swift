import Foundation

/// Normalized coordinates in the same upright raster that is shown to the user.
struct ReferenceColorRegion:Hashable {
    var x:Double
    var y:Double
    var width:Double
    var height:Double
    static let full=Self(x:0,y:0,width:1,height:1)
    var isValid:Bool {
        [x,y,width,height].allSatisfy(\.isFinite) && x>=0 && y>=0 && x<1 && y<1 && width>0 && height>0
            && x+width<=1.00000001 && y+height<=1.00000001
    }
}
struct ReferencePaletteColor:Equatable,Identifiable {
    let hex:String
    let pixelCount:Int
    let totalPixels:Int
    var id:String { hex }
    var share:Double { Double(pixelCount)/Double(max(totalPixels,1)) }
}

/// Deterministic, bounded image statistics; no furniture recognition or color calibration.
enum ReferencePalette {
    private struct Bin { var count=0;var r=0;var g=0;var b=0 }
    private struct RGB {
        let r:Double,g:Double,b:Double
        var hex:String { String(format:"#%02X%02X%02X",Int(r.rounded()),Int(g.rounded()),Int(b.rounded())) }
        var lab:[Double] {
            func linear(_ n:Double)->Double { let s=n/255;return s<=0.04045 ? s/12.92:pow((s+0.055)/1.055,2.4) }
            let a=linear(r),c=linear(g),d=linear(b)
            func f(_ n:Double)->Double { n>0.008856 ? pow(n,1.0/3):7.787*n+16.0/116 }
            let x=f((a*0.4124564+c*0.3575761+d*0.1804375)/0.95047)
            let y=f(a*0.2126729+c*0.7151522+d*0.0721750)
            let z=f((a*0.0193339+c*0.1191920+d*0.9503041)/1.08883)
            return [116*y-16,500*(x-y),200*(y-z)]
        }
    }
    private static func rgb(_ bin:Bin)->RGB {
        let count=Double(bin.count);return RGB(r:Double(bin.r)/count,g:Double(bin.g)/count,b:Double(bin.b)/count)
    }
    private static func distance(_ a:[Double],_ b:[Double])->Double {
        let x=a[0]-b[0],y=a[1]-b[1],z=a[2]-b[2];return x*x+y*y+z*z
    }
    static func extract(_ raster:ReferenceColorRaster,region:ReferenceColorRegion = .full,maximumColors:Int=5)throws->[ReferencePaletteColor] {
        guard region.isValid,(1...5).contains(maximumColors),raster.width>0,raster.height>0,
              raster.rgba.count==raster.width*raster.height*4 else { throw SceneTransferError.invalidManifest }
        let left=min(raster.width-1,Int(region.x*Double(raster.width)))
        let top=min(raster.height-1,Int(region.y*Double(raster.height)))
        let right=min(raster.width,max(left+1,Int(ceil((region.x+region.width)*Double(raster.width)))))
        let bottom=min(raster.height,max(top+1,Int(ceil((region.y+region.height)*Double(raster.height)))))
        let strideSize=max(1,Int(ceil(sqrt(Double((right-left)*(bottom-top))/65_536))))
        var histogram:[Int:Bin]=[:],total=0
        for y in stride(from:top,to:bottom,by:strideSize) {
            try Task.checkCancellation()
            for x in stride(from:left,to:right,by:strideSize) {
                let offset=(y*raster.width+x)*4,alpha=Int(raster.rgba[offset+3]);guard alpha>=230 else { continue }
                let r=min(255,Int(raster.rgba[offset])*255/alpha)
                let g=min(255,Int(raster.rgba[offset+1])*255/alpha)
                let b=min(255,Int(raster.rgba[offset+2])*255/alpha)
                let key=(r>>4)<<8 | (g>>4)<<4 | (b>>4)
                var bin=histogram[key] ?? Bin();bin.count += 1;bin.r += r;bin.g += g;bin.b += b;histogram[key]=bin;total += 1
            }
        }
        guard total>0 else { return [] }
        let ordered=histogram.sorted { $0.value.count == $1.value.count ? $0.key<$1.key:$0.value.count>$1.value.count }
        let samples=ordered.map { (bin:$0.value,lab:rgb($0.value).lab) }
        var seeds:[[Double]]=[]
        for sample in samples {
            if seeds.allSatisfy({ distance($0,sample.lab)>=18*18 }) { seeds.append(sample.lab) }
            if seeds.count==maximumColors { break }
        }
        var groups=[Bin](repeating:Bin(),count:seeds.count)
        for sample in samples {
            let index=seeds.indices.min { distance(seeds[$0],sample.lab)<distance(seeds[$1],sample.lab) }!
            groups[index].count += sample.bin.count;groups[index].r += sample.bin.r
            groups[index].g += sample.bin.g;groups[index].b += sample.bin.b
        }
        var unique:[String:Int]=[:]
        for group in groups where group.count>0 { unique[rgb(group).hex,default:0] += group.count }
        return unique.map { ReferencePaletteColor(hex:$0.key,pixelCount:$0.value,totalPixels:total) }.sorted {
            $0.pixelCount == $1.pixelCount ? $0.hex<$1.hex:$0.pixelCount>$1.pixelCount
        }
    }
}
