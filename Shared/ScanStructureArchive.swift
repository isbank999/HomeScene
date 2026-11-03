import Foundation

/// USDZ is a stored ZIP. Keep the original layers byte-for-byte and compose a new root.
/// No files are extracted and no scanned furniture is re-exported through another format.
enum ScanStructureArchive {
    struct Entry:Equatable { let name:String;let data:Data }
    static let main="HomeSceneCorrected.usda"
    static func crc(_ data:Data)->UInt32 {
        var result:UInt32=0xffffffff
        for byte in data { result ^= UInt32(byte);for _ in 0..<8 { result=(result>>1) ^ (result&1==1 ? 0xedb88320:0) } }
        return result ^ 0xffffffff
    }
    static func validName(_ name:String)->Bool {
        !name.isEmpty && name.utf8.count<=240 && !name.hasPrefix("/") && !name.contains("\\")
        && name.split(separator:"/",omittingEmptySubsequences:false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
        && name.utf8.allSatisfy { (32...126).contains($0) && ![UInt8(34),64,58].contains($0) }
    }
    static func read(_ data:Data)throws->[Entry] {
        guard data.count<=120_000_000,data.count>=22 else { throw ScanStructureFailure.archive }
        func uint(_ p:Int,_ count:Int)throws->UInt32 {
            guard p>=0,p<=data.count-count else { throw ScanStructureFailure.archive }
            return (0..<count).reduce(UInt32(0)) { $0 | UInt32(data[p+$1]) << UInt32($1*8) }
        }
        var entries:[Entry]=[],offsets:[Int]=[],checks:[UInt32]=[],p=0
        while try uint(p,4)==0x04034b50 {
            try Task.checkCancellation()
            guard entries.count<256,try uint(p+6,2)&0xf7ff==0,try uint(p+8,2)==0 else { throw ScanStructureFailure.archive }
            let checksum=try uint(p+14,4),size=Int(try uint(p+18,4)),rawSize=Int(try uint(p+22,4)),n=Int(try uint(p+26,2)),extra=Int(try uint(p+28,2)),start=p+30+n+extra
            guard size==rawSize,size>0,size<=20_000_000,n>0,start<=data.count-size,start%64==0,
                  let name=String(data:data[(p+30)..<(p+30+n)],encoding:.utf8),validName(name),
                  !entries.contains(where:{ $0.name==name }) else { throw ScanStructureFailure.archive }
            let body=Data(data[start..<(start+size)])
            guard crc(body)==checksum else { throw ScanStructureFailure.archive }
            offsets.append(p);checks.append(checksum);entries.append(.init(name:name,data:body));p=start+size
        }
        let central=p
        for i in entries.indices {
            guard try uint(p,4)==0x02014b50,try uint(p+8,2)&0xf7ff==0,try uint(p+10,2)==0,
                  try uint(p+16,4)==checks[i],try uint(p+20,4)==entries[i].data.count,try uint(p+24,4)==entries[i].data.count,
                  try uint(p+34,2)==0,try uint(p+42,4)==offsets[i] else { throw ScanStructureFailure.archive }
            let n=Int(try uint(p+28,2)),e=Int(try uint(p+30,2)),c=Int(try uint(p+32,2)),end=p+46+n+e+c
            guard end<=data.count,let name=String(data:data[(p+46)..<(p+46+n)],encoding:.utf8),name==entries[i].name else { throw ScanStructureFailure.archive }
            p=end
        }
        guard !entries.isEmpty,try uint(p,4)==0x06054b50,try uint(p+4,2)==0,try uint(p+6,2)==0,
              try uint(p+8,2)==entries.count,try uint(p+10,2)==entries.count,
              try uint(p+12,4)==p-central,try uint(p+16,4)==central,try uint(p+20,2)==0,p+22==data.count else { throw ScanStructureFailure.archive }
        return entries
    }
    static func pack(_ entries:[Entry])throws->Data {
        guard !entries.isEmpty,entries.count<=256,Set(entries.map(\.name)).count==entries.count,
              entries.allSatisfy({ validName($0.name) && !$0.data.isEmpty && $0.data.count<=20_000_000 }),
              entries.reduce(0,{ $0+$1.data.count })<=119_000_000 else { throw ScanStructureFailure.archive }
        var output=Data(),central=Data()
        func u16(_ v:UInt16,_ d:inout Data) { var x=v.littleEndian;withUnsafeBytes(of:&x) { d.append(contentsOf:$0) } }
        func u32(_ v:UInt32,_ d:inout Data) { var x=v.littleEndian;withUnsafeBytes(of:&x) { d.append(contentsOf:$0) } }
        for entry in entries {
            try Task.checkCancellation()
            let offset=output.count,name=Data(entry.name.utf8),size=UInt32(entry.data.count),checksum=crc(entry.data)
            var pad=(64-(offset+30+name.count)%64)%64;if pad>0 && pad<4 { pad += 64 }
            u32(0x04034b50,&output);u16(20,&output);u16(0,&output);u16(0,&output);u16(0,&output);u16(0x21,&output)
            u32(checksum,&output);u32(size,&output);u32(size,&output);u16(UInt16(name.count),&output);u16(UInt16(pad),&output);output.append(name)
            if pad>0 { u16(0x1986,&output);u16(UInt16(pad-4),&output);output.append(Data(repeating:0,count:pad-4)) }
            output.append(entry.data)
            u32(0x02014b50,&central);u16(20,&central);u16(20,&central);u16(0,&central);u16(0,&central);u16(0,&central);u16(0x21,&central)
            u32(checksum,&central);u32(size,&central);u32(size,&central);u16(UInt16(name.count),&central);u16(0,&central);u16(0,&central);u16(0,&central);u16(0,&central);u32(0,&central);u32(UInt32(offset),&central);central.append(name)
        }
        let offset=output.count;output.append(central)
        u32(0x06054b50,&output);u16(0,&output);u16(0,&output);u16(UInt16(entries.count),&output);u16(UInt16(entries.count),&output);u32(UInt32(central.count),&output);u32(UInt32(offset),&output);u16(0,&output)
        return output
    }
    /// The initial scope is RoomPlan's ASCII parametric hierarchy. Reject other layouts.
    static func validateLayers(_ entries:[Entry],originalEntry:String)throws {
        let names=Set(entries.map(\.name))
        guard let source=entries.first(where:{ $0.name==originalEntry }),source.name.lowercased().hasSuffix(".usda"),
              let root=String(data:source.data,encoding:.utf8),root.utf8.count<2_000_000,
              root.contains("def Xform \"Parametric_grp\""),root.contains("def Xform \"Arch_grp\""),
              root.contains("def Xform \"Floor_grp\""),root.contains("def Xform \"Object_grp\""),
              !root.contains("payload"),!root.contains("subLayers") else { throw ScanStructureFailure.layout }
        var dependencies:[String:Set<String>]=[:]
        for entry in entries {
            guard ["usda","png","jpg","jpeg"].contains((entry.name as NSString).pathExtension.lowercased()) else { throw ScanStructureFailure.layout }
            guard entry.name.hasSuffix(".usda") else { continue }
            guard let text=String(data:entry.data,encoding:.utf8) else { throw ScanStructureFailure.layout }
            let expression=try NSRegularExpression(pattern:"@([^@]+)@")
            let identity=try NSRegularExpression(pattern:#"\basset\s+identifier\s*=\s*@[^@]+@"#)
            let identities=identity.matches(in:text,range:NSRange(text.startIndex...,in:text)).map(\.range)
            for match in expression.matches(in:text,range:NSRange(text.startIndex...,in:text)) {
                let ref=(text as NSString).substring(with:match.range(at:1))
                guard !ref.hasPrefix("/"),!ref.contains(":"),!ref.contains("\\") else { throw ScanStructureFailure.layout }
                let relative=(entry.name as NSString).deletingLastPathComponent
                let path=URL(fileURLWithPath:"/"+relative).appendingPathComponent(ref).standardizedFileURL.path
                guard names.contains(String(path.dropFirst())) else { throw ScanStructureFailure.layout }
                // RoomPlan labels each layer with its own asset identifier. This is
                // provenance metadata, not a composition reference back into itself.
                if !identities.contains(where:{ NSLocationInRange(match.range.location,$0) }) {
                    dependencies[entry.name,default:[]].insert(String(path.dropFirst()))
                }
            }
        }
        var done:Set<String>=[]
        func visit(_ name:String,path:Set<String>,depth:Int)throws {
            guard depth<=32,!path.contains(name) else { throw ScanStructureFailure.layout }
            if done.contains(name) { return }
            for next in dependencies[name] ?? [] { try visit(next,path:path.union([name]),depth:depth+1) }
            done.insert(name)
        }
        for name in names { try visit(name,path:[],depth:0) }
    }
}
/// Preserve the original furniture array's JSON number tokens. Foundation's
/// NSNumber re-serialization can otherwise shift a Double by one ULP.
enum ScanStructureJSON {
    static func objects(in data:Data)throws->Data {
        let bytes=[UInt8](data);var i=0,found:Data?
        func whitespace(_ n:UInt8)->Bool { [9,10,13,32].contains(n) }
        func skip(_ p:inout Int) { while p<bytes.count && whitespace(bytes[p]) { p += 1 } }
        func stringEnd(_ start:Int)throws->Int {
            guard start<bytes.count,bytes[start]==34 else { throw ScanStructureFailure.source };var p=start+1
            while p<bytes.count {
                if bytes[p]==92 { p += 2;continue }
                if bytes[p]==34 { return p+1 };p += 1
            };throw ScanStructureFailure.source
        }
        func valueEnd(_ start:Int)throws->Int {
            guard start<bytes.count else { throw ScanStructureFailure.source }
            if bytes[start]==34 { return try stringEnd(start) }
            if bytes[start]==91 || bytes[start]==123 {
                var stack:[UInt8]=[bytes[start]==91 ? 93:125],p=start+1
                while p<bytes.count {
                    let b=bytes[p]
                    if b==34 { p=try stringEnd(p);continue }
                    if b==91 || b==123 { stack.append(b==91 ? 93:125) }
                    if b==93 || b==125 {
                        guard stack.popLast()==b else { throw ScanStructureFailure.source }
                        if stack.isEmpty { return p+1 }
                    };p += 1
                };throw ScanStructureFailure.source
            }
            var p=start
            while p<bytes.count && !whitespace(bytes[p]) && bytes[p] != 44 && bytes[p] != 125 { p += 1 }
            guard p>start else { throw ScanStructureFailure.source };return p
        }
        skip(&i);guard i<bytes.count,bytes[i]==123 else { throw ScanStructureFailure.source };i += 1
        while i<bytes.count {
            skip(&i);guard i<bytes.count else { throw ScanStructureFailure.source }
            if bytes[i]==125 { i += 1;break }
            let keyStart=i,keyEnd=try stringEnd(i),key=try JSONDecoder().decode(String.self,from:Data(bytes[keyStart..<keyEnd]));i=keyEnd
            skip(&i);guard i<bytes.count,bytes[i]==58 else { throw ScanStructureFailure.source };i += 1;skip(&i)
            let start=i,end=try valueEnd(i)
            if key=="objects" { guard found==nil,bytes[start]==91 else { throw ScanStructureFailure.source };found=Data(bytes[start..<end]) }
            i=end;skip(&i);guard i<bytes.count else { throw ScanStructureFailure.source }
            if bytes[i]==44 { i += 1;continue }
            guard bytes[i]==125 else { throw ScanStructureFailure.source };i += 1;break
        }
        skip(&i);guard i==bytes.count else { throw ScanStructureFailure.source }
        return found ?? Data("[]".utf8)
    }
    static func encode(_ raw:[String:Any],objects:Data)throws->Data {
        var root=raw;root.removeValue(forKey:"objects")
        var data=try JSONSerialization.data(withJSONObject:root,options:[.sortedKeys])
        guard data.last==125 else { throw ScanStructureFailure.source }
        data.removeLast();data.append(Data((root.isEmpty ? "\"objects\":" : ",\"objects\":").utf8));data.append(objects);data.append(125)
        return data
    }
}
enum ScanStructureFailure:LocalizedError {
    case archive,layout,outline,opening,source,mesh
    var errorDescription:String? { switch self {
    case .archive:return "此USDZ不是当前支持的完整未压缩场景包，或文件已损坏／过大。原扫描保留。"
    case .layout:return "当前只支持RoomPlan参数化模型的结构调整，此模型的资源层级暂不支持。原扫描保留。"
    case .outline:return "扫描墙段暂不能可靠连成单一封闭轮廓（可能有间断、内墙、曲墙或过近转角）。请先保留原扫描；不会自动猜成矩形。"
    case .opening:return "扫描门窗无法完整放入初始轮廓或当前层高。请保留原扫描；不会静默移除门窗。"
    case .source:return "扫描修正版的来源记录与当前结构不一致，请重新打开完整项目。"
    case .mesh:return "模型中的墙、地板或家具无法与原扫描唯一对应，已停止生成，原资料保留。"
    } }
}
