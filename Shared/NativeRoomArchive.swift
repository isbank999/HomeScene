import Foundation

/// Strict stored-USDZ extraction into a newly owned, disposable directory.
/// No compressed entries, links, descriptors, duplicate paths or ZIP64.
enum NativeRoomArchive {
    struct Entry:Codable,Sendable { let name:String;let digest:String }
    static func extract(_ url:URL,to directory:URL)throws->[Entry] {
        let attrs=try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard attrs.isRegularFile==true,attrs.isSymbolicLink != true,let size=attrs.fileSize,(22...SolidScanSnapshot.maxRecoverableArchiveBytes).contains(size),
              !FileManager.default.fileExists(atPath:directory.path) else { throw SolidScanMeshError.destination }
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        do { return try extractOwned(url,size:size,to:directory) }
        catch { try? FileManager.default.removeItem(at:directory);throw error }
    }
    private static func extractOwned(_ url:URL,size:Int,to directory:URL)throws->[Entry] {
        let handle=try FileHandle(forReadingFrom:url);defer { try? handle.close() }
        func read(_ offset:Int,_ count:Int)throws->Data {
            guard offset>=0,count>=0,offset<=size-count else { throw SolidScanMeshError.encoding }
            try handle.seek(toOffset:UInt64(offset))
            guard let d=try handle.read(upToCount:count),d.count==count else { throw SolidScanMeshError.encoding };return d
        }
        func u(_ d:Data,_ p:Int,_ count:Int)->Int { (0..<count).reduce(0) { $0 | Int(d[p+$1])<<($1*8) } }
        let end=try read(size-22,22),count=u(end,10,2),central=u(end,16,4),length=u(end,12,4)
        guard u(end,0,4)==0x06054b50,u(end,4,2)==0,u(end,6,2)==0,u(end,8,2)==count,u(end,20,2)==0,
              (1...SolidScanArchiveLimits.maximumEntries).contains(count),length<=65536,central+length==size-22 else { throw SolidScanMeshError.encoding }
        var cursor=central,expected=0,names=Set<String>(),entries=[Entry](),sizes=[(name:String,size:Int)]()
        for _ in 0..<count {
            try Task.checkCancellation()
            let h=try read(cursor,46),n=u(h,28,2),extra=u(h,30,2),comment=u(h,32,2),flags=u(h,8,2)
            guard u(h,0,4)==0x02014b50,[0,0x800].contains(flags),u(h,10,2)==0,u(h,34,2)==0,
                  (1...220).contains(n),cursor+46+n+extra+comment<=central+length,
                  let name=String(data:try read(cursor+46,n),encoding:.utf8),ScanStructureArchive.validName(name),
                  !name.contains("@"),!name.contains("#"),names.insert(name).inserted,
                  (u(h,38,4)>>16)&0xf000 != 0xa000 else { throw SolidScanMeshError.encoding }
            let offset=u(h,42,4),bytes=u(h,20,4),crc=u(h,16,4),local=try read(offset,30),e=u(local,28,2),start=offset+30+n+e
            guard offset==expected,bytes>0,bytes<SolidScanSnapshot.maxArchiveBytes,bytes==u(h,24,4),start%64==0,start<=central-bytes,
                  u(local,0,4)==0x04034b50,u(local,6,2)==flags,u(local,8,2)==0,u(local,14,4)==crc,
                  u(local,18,4)==bytes,u(local,22,4)==bytes,u(local,26,2)==n,
                  try read(offset+30,n)==Data(name.utf8) else { throw SolidScanMeshError.encoding }
            let output=directory.appendingPathComponent(name)
            try FileManager.default.createDirectory(at:output.deletingLastPathComponent(),withIntermediateDirectories:true)
            guard FileManager.default.createFile(atPath:output.path,contents:nil) else { throw SolidScanMeshError.destination }
            let writer=try FileHandle(forWritingTo:output)
            do {
                try handle.seek(toOffset:UInt64(start));var remaining=bytes,checksum:UInt32=0
                while remaining>0 {
                    try Task.checkCancellation()
                    let count=try autoreleasepool { () throws -> Int in
                        guard let block=try handle.read(upToCount:min(1048576,remaining)),!block.isEmpty else { throw SolidScanMeshError.encoding }
                        try writer.write(contentsOf:block)
                        checksum=ScanArchiveCRC32.update(checksum,data:block);return block.count
                    }
                    remaining-=count
                }
                try writer.close()
                guard Int(checksum)==crc else { throw SolidScanMeshError.encoding }
            } catch { try? writer.close();throw error }
            entries.append(.init(name:name,digest:try SceneAssetDigests.hash(output)))
            sizes.append((name,bytes))
            expected=start+bytes;cursor+=46+n+extra+comment
        }
        let recovery=try SolidScanArchiveLimits.recoveryBytes(sizes)
        guard cursor==central+length,expected==central,size<=SolidScanSnapshot.maxArchiveBytes+recovery else { throw SolidScanMeshError.encoding }
        return entries
    }
}
