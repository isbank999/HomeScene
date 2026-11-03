import Foundation

/// Authored resources shipped with the app. Blender is used only when developing assets.
enum HomeMiniatureLibrary {
    private final class BundleToken:NSObject {}
    struct Model { let fragment:String;let entry:ScanStructureArchive.Entry;let family:String }
    private static let directory:URL? = [Bundle.main,Bundle(for:BundleToken.self)].compactMap{
        $0.url(forResource:"MiniatureLibrary",withExtension:nil)
    }.first
    static func resource(_ name:String)throws->Data {
        guard let directory else { throw HomeDesignServiceFailure.message("内置家具资源未完整打包，请更新应用；原资料已保留。") }
        return try Data(contentsOf:directory.appendingPathComponent(name))
    }
    static func textures()throws->[ScanStructureArchive.Entry] {
        try ["wood.png","leather.png","grain-soft.png"].map{.init(name:"Library/"+$0,data:try resource($0))}
    }
    static func model(item:SceneObject,name:String,baseTransform:[Double],baseHex:String,seating:SeatingAppearanceRecipe?)throws->Model? {
        let family:String
        if item.category=="chair" { family="chair" }
        else if ["table","desk"].contains(item.category),item.dimensions[1]>=0.55,item.dimensions[1]<=1.2 { family="desk" }
        else { return nil }
        guard var usd=String(data:try resource(family+".usda-template"),encoding:.utf8) else { throw HomeDesignServiceFailure.invalid }
        let roles=["SEAT":seating?.seatHex ?? baseHex,"BACK":seating?.backHex ?? seating?.seatHex ?? baseHex,
                   "WOOD":seating?.topHex ?? seating?.frameHex ?? baseHex,"METAL":"#A6ABB0","DARK":seating?.frameHex ?? "#282A2D"]
        for (role,hex) in roles { usd=usd.replacingOccurrences(of:"__"+role+"__",with:HomeLocalMiniature.linearRGB(hex).map(FurnitureCatalogUSD.number).joined(separator:",")) }
        guard !usd.contains("__") else { throw HomeDesignServiceFailure.invalid }
        var t=baseTransform
        let d=item.dimensions
        if family=="desk",d[2]>d[0]*1.25 {
            for row in 0..<3 { t[row]=baseTransform[8+row]*d[2];t[4+row]=baseTransform[4+row]*d[1];t[8+row] = -baseTransform[row]*d[0] }
        } else { for axis in 0..<3 { for row in 0..<3 { t[axis*4+row] *= d[axis] } } }
        let rows=(0..<4).map{row in "("+t[(row*4)..<(row*4+4)].map(FurnitureCatalogUSD.number).joined(separator:",")+")"}.joined(separator:",")
        let file=item.id.uuidString+".usda"
        let fragment="""
        def Xform "\(name)" (prepend references = @Library/\(file)@</Furniture>) {
          matrix4d xformOp:transform = (\(rows))
          uniform token[] xformOpOrder = ["xformOp:transform"]
        }
        """
        return .init(fragment:fragment,entry:.init(name:"Library/"+file,data:Data(usd.utf8)),family:family)
    }
}
