import Foundation
import CryptoKit

struct RoomPhotoAnalysis {
    let colors: [ScanObjectColorEstimate]
    let beds: [BedPhotoEvidence]
    var seating: [SeatingPhotoEvidence] = []
}

/// Keeps only completed photo evidence in this process. Neither scenes nor JPEGs are retained.
/// Call from the existing background analysis task; cancelling one caller never cancels another.
enum RoomPhotoAnalysisCache {
    struct Statistics {
        let hits: Int
        let misses: Int
        let entries: Int
        /// Conservative in-memory accounting, including result strings and array overhead.
        let retainedBytes: Int
    }

    private static let shared = Storage()

    static var statistics: Statistics { shared.statistics }

    static func estimate(scene: SceneDocument) throws -> RoomPhotoAnalysis {
        try shared.estimate(scene: scene) { source in
            let colors = try ScanPhotoColors.estimate(scene: source)
            try Task.checkCancellation()
            let beds = try BedPhotoAppearance.estimate(scene: source)
            try Task.checkCancellation()
            let seating = try SeatingPhotoAppearance.estimate(scene: source)
            return RoomPhotoAnalysis(colors: colors, beds: beds, seating: seating)
        }
    }

    /// Separate instances make eviction, failure and cancellation tests independent of app state.
    final class Storage {
        private struct Entry {
            let key: Data
            let result: RoomPhotoAnalysis
            let cost: Int
        }
        private struct EncodedColor: Encodable {
            let objectID: UUID
            let hex: String
            let confidence: Double
            let frameCount: Int
            let sampleCount: Int
            let source: String
            let cartoonHex: String?
            let textureHint: String?
            init(_ value: ScanObjectColorEstimate) {
                objectID = value.objectID; hex = value.hex; confidence = value.confidence
                frameCount = value.frameCount; sampleCount = value.sampleCount
                source = value.source.rawValue; cartoonHex = value.cartoonHex; textureHint = value.textureHint?.rawValue
            }
        }
        private struct EncodedResult: Encodable {
            let colors: [EncodedColor]
            let beds: [BedPhotoEvidence]
            let seating: [SeatingPhotoEvidence]
        }

        private let lock = NSLock()
        private let maximumEntries: Int
        private let maximumResultBytes: Int
        // Least recently used first. A tiny array keeps reads and eviction predictable.
        private var entries: [Entry] = []
        private var retainedBytes = 0
        private var hits = 0
        private var misses = 0

        init(maximumEntries: Int = 3, maximumResultBytes: Int = 6 * 1_024 * 1_024) {
            self.maximumEntries = min(3, max(0, maximumEntries))
            self.maximumResultBytes = min(6 * 1_024 * 1_024, max(0, maximumResultBytes))
        }

        var statistics: Statistics {
            lock.lock(); defer { lock.unlock() }
            return Statistics(hits: hits, misses: misses, entries: entries.count, retainedBytes: retainedBytes)
        }

        func estimate(scene: SceneDocument,
                      compute: (SceneDocument) throws -> RoomPhotoAnalysis) throws -> RoomPhotoAnalysis {
            try Task.checkCancellation()
            let key = try Self.fingerprint(scene)
            if let cached = try cached(key) { return cached }
            // Do not hold a lock or share a Task during expensive work. In-flight requests are
            // independent, so a cancelled preview cannot poison a successful concurrent preview.
            let result = try compute(scene)
            try Task.checkCancellation()
            if let cost = Self.cost(result), cost <= maximumResultBytes, maximumEntries > 0 {
                try retain(result, key: key, cost: cost)
            } else {
                try Task.checkCancellation()
            }
            return result
        }

        private func cached(_ key: Data) throws -> RoomPhotoAnalysis? {
            lock.lock(); defer { lock.unlock() }
            try Task.checkCancellation()
            guard let index = entries.firstIndex(where: { $0.key == key }) else {
                misses &+= 1
                return nil
            }
            let entry = entries.remove(at: index)
            entries.append(entry)
            hits &+= 1
            return entry.result
        }

        private func retain(_ result: RoomPhotoAnalysis, key: Data, cost: Int) throws {
            lock.lock(); defer { lock.unlock() }
            try Task.checkCancellation()
            if let old = entries.firstIndex(where: { $0.key == key }) {
                retainedBytes -= entries.remove(at: old).cost
            }
            while entries.count >= maximumEntries || retainedBytes > maximumResultBytes - cost {
                guard !entries.isEmpty else { break }
                retainedBytes -= entries.removeFirst().cost
            }
            entries.append(Entry(key: key, result: result, cost: cost))
            retainedBytes += cost
        }

        private static func fingerprint(_ scene: SceneDocument) throws -> Data {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            // Including the whole document binds evidence to object geometry, camera metadata,
            // and actual JPEG bytes. A stale or forged frame.digest cannot cause a cache hit.
            let bytes = try encoder.encode(scene)
            try Task.checkCancellation()
            var hash = SHA256()
            hash.update(data: Data("HomeScene.RoomPhotoAnalysis.1\0".utf8))
            let chunkSize = 256 * 1_024
            for start in stride(from: 0, to: bytes.count, by: chunkSize) {
                try Task.checkCancellation()
                hash.update(data: bytes.subdata(in: start..<min(bytes.count, start + chunkSize)))
            }
            return Data(hash.finalize())
        }

        private static func cost(_ result: RoomPhotoAnalysis) -> Int? {
            // Codable also accounts for new evidence fields without silently omitting them.
            // Four times the encoded payload plus per-object overhead is intentionally generous:
            // these results contain only value arrays, numbers, UUIDs and short UTF-8 strings.
            guard let encoded = try? JSONEncoder().encode(EncodedResult(colors: result.colors.map(EncodedColor.init),
                                                                       beds: result.beds, seating: result.seating)) else { return nil }
            let payload = encoded.count.multipliedReportingOverflow(by: 4)
            let objects = result.colors.count.addingReportingOverflow(result.beds.count + result.seating.count)
            guard !payload.overflow, !objects.overflow else { return nil }
            let count = objects.partialValue.addingReportingOverflow(1)
            guard !count.overflow else { return nil }
            let overhead = count.partialValue.multipliedReportingOverflow(by: 256)
            guard !overhead.overflow else { return nil }
            let total = payload.partialValue.addingReportingOverflow(overhead.partialValue)
            return total.overflow ? nil : total.partialValue
        }
    }
}
