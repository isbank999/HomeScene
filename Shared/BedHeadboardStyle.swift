import Foundation
import simd

/// A local curve test, not an inferred full-width outline. Image residuals use
/// a 512-pixel maximum dimension, independent of the captured JPEG resolution.
struct BedHeadboardStyleDiagnostic: Codable {
    let columnCount: Int
    let spanPixels: Double
    let lineRMSE: Double
    let curveRMSE: Double
    let sagPixels: Double
    let normalizedSag: Double
    let heightQuadratic: Double
    let heightBow: Double
    let normalizedXRange: [Double]
    let improvement: Double
}

struct BedHeadboardStyleObservation: Codable {
    let frameID: UUID
    let cameraTransform: [Double]
    let end: Int
    let diagnostic: BedHeadboardStyleDiagnostic
}

struct BedHeadboardStyleEvidence: Codable {
    let style: BedHeadboardStyleHint
    let confidence: Double
    let frameIDs: [UUID]
    let observations: [BedHeadboardStyleObservation]
}

enum BedHeadboardStyle {
    struct BoundaryPoint {
        let normalizedX: Double
        let height: Double
        let uv: SIMD2<Double>
    }

    /// Reuses the caller's projection and occlusion checks. A 25 mm coarse
    /// search is refined only at a detected boundary, rather than rescanning
    /// the entire plane at the smaller 6.25 mm interval.
    static func inspect(frame: ScanReferenceFrame, extent: SIMD3<Double>,
                        sample: (SIMD3<Double>) -> (uv: SIMD2<Double>, rgb: SIMD3<Double>)?,
                        end: Int, color: SIMD3<Double>) -> BedHeadboardStyleObservation? {
        guard [-1, 1].contains(end), extent.x > 0, extent.y > 0, extent.z > 0,
              (0..<3).allSatisfy({ extent[$0].isFinite && color[$0].isFinite }),
              frame.width > 0, frame.height > 0 else { return nil }
        var points: [BoundaryPoint] = []
        for column in 0..<33 {
            if Task.isCancelled { return nil }
            let normalizedX = -0.92 + Double(column) * 1.84 / 32
            func read(_ height: Double) -> (uv: SIMD2<Double>, rgb: SIMD3<Double>)? {
                guard let value = sample(SIMD3(normalizedX * extent.x, extent.y + height, Double(end) * extent.z)),
                      value.uv.x.isFinite, value.uv.y.isFinite,
                      (0...1).contains(value.uv.x), (0...1).contains(value.uv.y),
                      (0..<3).allSatisfy({ value.rgb[$0].isFinite }) else { return nil }
                return value
            }
            let samples = (0..<43).map { read(Double($0) * 0.025) }
            let matches = samples.map { $0.map { simd_distance($0.rgb, color) <= 0.18 } ?? false }
            var start: Int?, best: (Int, Int)?
            for row in 0...43 {
                let match = row < 43 && matches[row]
                if match && start == nil { start = row }
                if !match, let first = start {
                    if row - first >= 4, row + 3 < 43,
                       samples[row..<(row + 3)].allSatisfy({ $0 != nil }),
                       !matches[row..<(row + 3)].contains(true),
                       best.map({ row - first > $0.1 - $0.0 }) ?? true { best = (first, row) }
                    start = nil
                }
            }
            guard let best else { continue }
            var edgeHeight = Double(best.1) * 0.025
            var edgeUV = samples[best.1]?.uv
            for quarter in 1...4 {
                let height = Double(best.1 - 1) * 0.025 + Double(quarter) * 0.00625
                guard let value = read(height) else { edgeUV = nil; break }
                if simd_distance(value.rgb, color) > 0.18 {
                    edgeHeight = height; edgeUV = value.uv; break
                }
            }
            if let uv = edgeUV { points.append(.init(normalizedX: normalizedX, height: edgeHeight, uv: uv)) }
        }
        return observation(frame: frame, end: end, points: points)
    }

    /// Kept separate from sampling so straight, obstructed and quantized
    /// boundaries can be tested without relying on a particular photograph.
    static func observation(frame: ScanReferenceFrame, end: Int,
                            points: [BoundaryPoint]) -> BedHeadboardStyleObservation? {
        guard [-1, 1].contains(end), points.count >= 20, points.count <= 65,
              frame.width > 0, frame.height > 0,
              ScanPhotoProjection.isRigid(frame.cameraTransform),
              points.allSatisfy({ $0.normalizedX.isFinite && $0.height.isFinite &&
                  $0.uv.x.isFinite && $0.uv.y.isFinite && (0...1).contains($0.uv.x) && (0...1).contains($0.uv.y) }) else { return nil }
        let scale = min(1, 512 / Double(max(frame.width, frame.height)))
        let pixels = points.map { SIMD2($0.uv.x * Double(frame.width) * scale, $0.uv.y * Double(frame.height) * scale) }
        let center = pixels.reduce(.zero, +) / Double(pixels.count)
        var xx = 0.0, xy = 0.0, yy = 0.0
        for point in pixels { let d = point - center; xx += d.x * d.x; xy += d.x * d.y; yy += d.y * d.y }
        let angle = 0.5 * atan2(2 * xy, xx - yy)
        let axis = SIMD2(cos(angle), sin(angle)), normal = SIMD2(-sin(angle), cos(angle))
        let t = pixels.map { simd_dot($0 - center, axis) }, n = pixels.map { simd_dot($0 - center, normal) }
        var indices = Array(points.indices)
        for _ in 0..<3 {
            guard let curve = polynomial(indices.map { t[$0] }, indices.map { n[$0] }, degree: 2) else { return nil }
            let residuals = points.indices.map { n[$0] - evaluate(curve, t[$0]) }
            let middle = median(indices.map { residuals[$0] })
            let mad = median(indices.map { abs(residuals[$0] - middle) })
            let threshold = max(1.25, 3 * 1.4826 * mad)
            indices = points.indices.filter { abs(residuals[$0] - middle) <= threshold }
            guard indices.count >= 20 else { return nil }
        }
        let tx = indices.map { t[$0] }, ny = indices.map { n[$0] }
        guard let curve = polynomial(tx, ny, degree: 2), let line = polynomial(tx, ny, degree: 1),
              let local = polynomial(indices.map { points[$0].normalizedX }, indices.map { points[$0].height }, degree: 2),
              let first = tx.min(), let last = tx.max(),
              let minX = indices.map({ points[$0].normalizedX }).min(), let maxX = indices.map({ points[$0].normalizedX }).max() else { return nil }
        let span = last - first, xRange = maxX - minX
        let lineRMSE = rms(tx, ny, line), curveRMSE = rms(tx, ny, curve)
        let sag = abs(curve[2]) * span * span / 4
        let heightBow = abs(local[2]) * xRange * xRange / 4
        let improvement = 1 - curveRMSE / max(0.000001, lineRMSE)
        // Projective transforms map straight edges to straight edges. Requiring
        // image curvature prevents proxy yaw/depth error from inventing a style.
        guard span >= 80, xRange >= 0.9, sag >= 2.5, curveRMSE <= 1,
              improvement >= 0.55, heightBow >= 0.012,
              indices.count * 5 >= points.count * 4 else { return nil }
        return .init(frameID: frame.id, cameraTransform: frame.cameraTransform, end: end,
                     diagnostic: .init(columnCount: indices.count, spanPixels: span, lineRMSE: lineRMSE,
                                       curveRMSE: curveRMSE, sagPixels: sag, normalizedSag: sag / span,
                                       heightQuadratic: local[2], heightBow: heightBow,
                                       normalizedXRange: [minX, maxX], improvement: improvement))
    }

    static func consensus(_ observations: [BedHeadboardStyleObservation]) -> BedHeadboardStyleEvidence? {
        guard observations.count <= 20, observations.allSatisfy(valid) else { return nil }
        let unique = Dictionary(grouping: observations, by: \.frameID).values.compactMap { $0.count == 1 ? $0.first : nil }
        guard unique.count >= 2 else { return nil }
        var candidates: [[BedHeadboardStyleObservation]] = []
        for anchor in unique {
            let members = unique.filter { value in
                value.end == anchor.end && (value.diagnostic.heightQuadratic > 0) == (anchor.diagnostic.heightQuadratic > 0) &&
                value.diagnostic.normalizedSag > 0 && anchor.diagnostic.normalizedSag > 0 &&
                max(value.diagnostic.normalizedSag, anchor.diagnostic.normalizedSag) /
                    min(value.diagnostic.normalizedSag, anchor.diagnostic.normalizedSag) <= 1.75
            }
            if members.count >= 2, distinctViews(members) { candidates.append(members) }
        }
        guard let best = candidates.max(by: { $0.count < $1.count }),
              best.count * 5 >= unique.count * 3,
              !candidates.contains(where: { $0[0].end != best[0].end ||
                  ($0[0].diagnostic.heightQuadratic > 0) != (best[0].diagnostic.heightQuadratic > 0) }) else { return nil }
        let sorted = best.sorted { $0.frameID.uuidString < $1.frameID.uuidString }
        let agreement = Double(best.count) / Double(unique.count)
        let fitQuality = best.reduce(0) { $0 + $1.diagnostic.improvement } / Double(best.count)
        return .init(style: best[0].diagnostic.heightQuadratic > 0 ? .dipped : .arched,
                     confidence: min(0.92, 0.5 + 0.2 * agreement + 0.2 * fitQuality),
                     frameIDs: sorted.map(\.frameID), observations: sorted)
    }

    private static func valid(_ observation: BedHeadboardStyleObservation) -> Bool {
        let d = observation.diagnostic
        let numbers = [d.spanPixels, d.lineRMSE, d.curveRMSE, d.sagPixels,
                       d.normalizedSag, d.heightQuadratic, d.heightBow, d.improvement] + d.normalizedXRange
        guard [-1, 1].contains(observation.end), ScanPhotoProjection.isRigid(observation.cameraTransform),
              numbers.allSatisfy(\.isFinite), (20...65).contains(d.columnCount),
              d.normalizedXRange.count == 2, d.normalizedXRange[0] >= -0.920001,
              d.normalizedXRange[1] <= 0.920001 else { return false }
        let xRange = d.normalizedXRange[1] - d.normalizedXRange[0]
        guard d.spanPixels >= 80, xRange >= 0.9, d.sagPixels >= 2.5,
              d.curveRMSE >= 0, d.curveRMSE <= 1, d.lineRMSE > 0,
              d.improvement >= 0.55, d.improvement <= 1, d.heightBow >= 0.012,
              abs(d.normalizedSag - d.sagPixels / d.spanPixels) <= 0.000001,
              abs(d.improvement - (1 - d.curveRMSE / d.lineRMSE)) <= 0.000001,
              abs(d.heightBow - abs(d.heightQuadratic) * xRange * xRange / 4) <= 0.000001 else { return false }
        return true
    }

    private static func distinctViews(_ values: [BedHeadboardStyleObservation]) -> Bool {
        for a in values { for b in values where a.frameID != b.frameID {
            guard a.cameraTransform.count == 16, b.cameraTransform.count == 16 else { continue }
            let translation = simd_length(SIMD3(a.cameraTransform[12] - b.cameraTransform[12],
                                              a.cameraTransform[13] - b.cameraTransform[13], a.cameraTransform[14] - b.cameraTransform[14]))
            let dot = (8...10).reduce(0.0) { $0 + a.cameraTransform[$1] * b.cameraTransform[$1] }
            if translation >= 0.05 || dot < cos(0.06) { return true }
        } }
        return false
    }

    /// Small normal-equation solver, with centered image coordinates and only
    /// degree 1/2. Partial pivoting rejects singular or repeated-column input.
    private static func polynomial(_ x: [Double], _ y: [Double], degree: Int) -> [Double]? {
        let count = degree + 1
        guard x.count == y.count, x.count >= count else { return nil }
        var matrix = Array(repeating: Array(repeating: 0.0, count: count + 1), count: count)
        for i in x.indices {
            let powers = (0...(degree * 2)).map { pow(x[i], Double($0)) }
            for row in 0..<count {
                for column in 0..<count { matrix[row][column] += powers[row + column] }
                matrix[row][count] += powers[row] * y[i]
            }
        }
        for column in 0..<count {
            guard let pivot = (column..<count).max(by: { abs(matrix[$0][column]) < abs(matrix[$1][column]) }),
                  abs(matrix[pivot][column]) > 1e-10 else { return nil }
            matrix.swapAt(column, pivot)
            let divisor = matrix[column][column]
            for c in column...count { matrix[column][c] /= divisor }
            for row in 0..<count where row != column {
                let factor = matrix[row][column]
                for c in column...count { matrix[row][c] -= factor * matrix[column][c] }
            }
        }
        let result = (0..<count).map { matrix[$0][count] }
        return result.allSatisfy(\.isFinite) ? result : nil
    }
    private static func evaluate(_ coefficients: [Double], _ x: Double) -> Double { coefficients.reversed().reduce(0) { $0 * x + $1 } }
    private static func rms(_ x: [Double], _ y: [Double], _ coefficients: [Double]) -> Double {
        sqrt(x.indices.reduce(0) { $0 + pow(y[$1] - evaluate(coefficients, x[$1]), 2) } / Double(x.count))
    }
    private static func median(_ values: [Double]) -> Double { let sorted = values.sorted(); return sorted[sorted.count / 2] }
}
