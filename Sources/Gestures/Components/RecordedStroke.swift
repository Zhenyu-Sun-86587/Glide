import Foundation
import simd

/// One directed stroke in pad coordinates. Only 32 uniformly spaced, normalized
/// points are persisted. No timestamps, device IDs or absolute touch positions.
struct RecordedStroke: Hashable, Codable {
    typealias Point = SIMD2<Float>
    private static let count = 32
    private static let prefix = "v1_"
    let points: [Point]

    init?(samples: [Point]) {
        guard (5...256).contains(samples.count),
              samples.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        var distance: [Float] = [0]
        for (a, b) in zip(samples, samples.dropFirst()) {
            distance.append(distance.last! + length(b - a))
        }
        let total = distance.last!
        guard (0.115...2.6).contains(total) else { return nil }
        var line: [Point] = []
        var j = 1
        for i in 0..<Self.count {
            let target = Float(i) * total / Float(Self.count - 1)
            while j < samples.count - 1 && distance[j] < target { j += 1 }
            let f = (target - distance[j - 1]) / max(0.000001, distance[j] - distance[j - 1])
            line.append(samples[j - 1] + (samples[j] - samples[j - 1]) * f)
        }
        let low = line.reduce(line[0], simd_min)
        let high = line.reduce(line[0], simd_max)
        let span = max(high.x - low.x, high.y - low.y)
        guard span >= 0.075 else { return nil }
        let center = (high + low) * 0.5
        let normalized = line.map { sample -> Point in
            let scaled = (sample - center) * (254 / span)
            return Point(scaled.x.rounded(), scaled.y.rounded()) / 254
        }
        guard Self.valid(normalized) else { return nil }
        points = normalized
    }

    // Avoid binding normal cursor movement or scrolling, including a diagonal
    // or a line traced back over itself. Measure width across the long axis.
    private static func valid(_ line: [Point]) -> Bool {
        let start = line[0]
        let axis = line.map { $0 - start }.max { length_squared($0) < length_squared($1) }!
        let offsets = line.map { dot($0 - start, Point(-axis.y, axis.x)) }
        let travel = zip(line, line.dropFirst()).reduce(Float(0)) { $0 + length($1.0 - $1.1) }
        return length(axis) >= 0.45 && offsets.max()! - offsets.min()! >= 0.16 * length(axis)
            && (1.04...7.5).contains(travel)
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let stroke = Self(code: try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid stroke")
        }
        self = stroke
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(code)
    }

    var code: String {
        var data = Data()
        for p in points {
            data.append(UInt8((p.x * 254 + 127).rounded()))
            data.append(UInt8((p.y * 254 + 127).rounded()))
        }
        return Self.prefix + data.base64EncodedString()
    }

    init?(code: String) {
        guard code.utf8.count == Self.prefix.count + 88, code.hasPrefix(Self.prefix),
              let bytes = Data(base64Encoded: String(code.dropFirst(Self.prefix.count))),
              bytes.count == Self.count * 2, !bytes.contains(255) else { return nil }
        let line = stride(from: 0, to: bytes.count, by: 2).map {
            (Point(Float(bytes[$0]), Float(bytes[$0 + 1])) - 127) / 254
        }
        guard Self.valid(line) else { return nil }
        points = line
    }

    // Compare shapes at lift only. Use centroid and RMS radius for matching so
    // a single long endpoint does not resize the rest of the stroke.
    private var centered: [Point] {
        let center = points.reduce(.zero, +) / Float(Self.count)
        let radius = sqrt(points.reduce(Float(0)) { $0 + length_squared($1 - center) } / Float(Self.count))
        let scale = 0.36 / max(radius, 0.001)
        return points.map { ($0 - center) * scale }
    }

    private var isLoop: Bool {
        guard length(points[0] - points.last!) < 0.58 else { return false }
        let travel = zip(points, points.dropFirst()).reduce(Float(0)) { $0 + length($1.0 - $1.1) }
        // A retraced path can coincide with its reversal after a cyclic shift.
        // Keep its ends anchored unless the path encloses a meaningful area.
        var twiceArea: Float = 0
        for i in points.indices {
            let p = points[i], q = points[(i + 1) % Self.count]
            twiceArea += p.x * q.y - p.y * q.x
        }
        return travel > 2 && abs(twiceArea) > 0.24
    }

    func distance(to other: Self) -> Float {
        let a = centered, b = other.centered
        let n = Self.count
        // Closed shapes can start anywhere. Shift only forward through the
        // recorded points so clockwise and counterclockwise remain distinct.
        var shift = 0
        if isLoop && other.isLoop {
            var best = Float.infinity
            for offset in 0..<n {
                var cost: Float = 0
                for i in 0..<n {
                    cost += length_squared(a[i] - b[(i + offset) % n])
                    if cost >= best { break }
                }
                if cost < best { best = cost; shift = offset }
            }
        }

        // Permit wrist tilt, but never rotate a sideways gesture upright.
        let target = (0..<n).map { b[($0 + shift) % n] }
        var cross: Float = 0, product: Float = 0
        for (p, q) in zip(a, target) {
            cross += p.x * q.y - p.y * q.x
            product += dot(p, q)
        }
        let angle = min(0.35, max(-0.35, atan2(cross, product)))
        let c = cos(angle), s = sin(angle)
        // Banded dynamic time warping. A corner can move by up to five
        // samples. Both ends stay anchored and skipping a turn has a cost.
        var previous = [Float](repeating: .infinity, count: n + 1)
        var row = previous
        previous[0] = 0
        for i in 1...n {
            let p = a[i - 1]
            let rotated = Point(c * p.x - s * p.y, s * p.x + c * p.y)
            let lo = max(1, i - 5), hi = min(n, i + 5)
            row[lo - 1] = .infinity
            if hi < n { row[hi + 1] = .infinity }
            for j in lo...hi {
                let step = min(previous[j - 1], min(previous[j], row[j - 1]) + 0.003)
                row[j] = step + length_squared(rotated - target[j - 1])
            }
            swap(&previous, &row)
        }
        return sqrt(previous[n] / Float(n))
    }

    func closest(in candidates: [RecordedStroke]) -> Self? {
        var best: Self?
        var first = Float.infinity, second = Float.infinity
        for template in candidates where template != best {
            let d = distance(to: template)
            if d < first {
                second = first
                first = d
                best = template
            } else { second = min(second, d) }
        }
        // Near ties are ambiguous. Never let the hash iteration order choose an action.
        guard first <= 0.165, second - first >= 0.016 else { return nil }
        return best
    }
}
