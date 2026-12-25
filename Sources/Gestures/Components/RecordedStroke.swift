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
        guard (6...256).contains(samples.count),
              samples.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        var distance: [Float] = [0]
        for (a, b) in zip(samples, samples.dropFirst()) {
            distance.append(distance.last! + length(b - a))
        }
        let total = distance.last!
        guard (0.19...1.85).contains(total) else { return nil }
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
        guard span >= 0.115 else { return nil }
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
        return length(axis) >= 0.45 && offsets.max()! - offsets.min()! >= 0.19 * length(axis)
            && (1.14...6.0).contains(travel)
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

    /// Translation, size and speed are free. Direction, rotation and aspect
    /// ratio distinguish different bindings (e.g. a check mark and its mirror).
    func distance(to other: Self) -> Float {
        var sum: Float = 0
        for (a, b) in zip(points, other.points) { sum += length_squared(a - b) }
        return sqrt(sum / Float(Self.count))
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
        guard first <= 0.115, second - first >= 0.022 else { return nil }
        return best
    }
}
