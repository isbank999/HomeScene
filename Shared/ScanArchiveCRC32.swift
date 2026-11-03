import Foundation
import zlib

/// zlib's ZIP CRC-32 keeps large sensor archives off Swift's per-byte loop.
/// State uses the public finalized form: zero initially, no final inversion.
enum ScanArchiveCRC32 {
    static func update(_ state:UInt32,data:Data)->UInt32 {
        guard !data.isEmpty else { return state }
        return data.withUnsafeBytes { bytes in
            UInt32(zlib.crc32(uLong(state),bytes.bindMemory(to:Bytef.self).baseAddress,uInt(bytes.count)))
        }
    }
}
