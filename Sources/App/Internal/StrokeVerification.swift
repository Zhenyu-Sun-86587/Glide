import Foundation
import simd

/// Deterministic device-space samples for the offline gesture suite.
enum StrokeVerification {
    typealias XY = SIMD2<Float>
    static func circle(_ sign: Float, radius: Float = 0.115, turns: Float = 1) -> [XY] {
        (0...42).map { i in
            let angle = 0.38 + sign * turns * Float(i) * .pi / 21
            let r = radius * (1 + 0.045 * sin(3 * angle))
            return XY(r * cos(angle), 0.85 * r * sin(angle))
        }
    }
    static func checkmark() -> [XY] {
        let corner = XY(-0.06, -0.09)
        var path = (0...12).map { i in XY(-0.14, 0.02) + XY(0.08, -0.11) * (Float(i) / 12) }
        for i in 1...22 { path.append(corner + XY(0.20, 0.19) * (Float(i) / 22)) }
        return path
    }

    // Compare imperfect repetitions, not just scaled copies of a template.
    static func freehandMark() -> [XY] {
        var result = [XY]()
        for i in 0...36 {
            let t = Float(i) / 36
            let y: Float = t < 0.45 ? 0.19 - 0.48 * t / 0.45 : -0.29 + 0.56 * (t - 0.45) / 0.55
            let p = XY(t - 0.5, y + 0.018 * cos(t * 14))
            let tilted = XY(0.96 * p.x - 0.28 * p.y, 0.28 * p.x + 0.96 * p.y)
            result.append(tilted * 0.122 + XY(-0.08, 0.045))
        }
        return result
    }

    static func offsetLoop(_ sign: Float) -> [XY] {
        (0...48).map { i in
            let angle = 2.65 + sign * Float(i) * 0.123
            return XY(0.073 * cos(angle), 0.09 * sin(angle))
        }
    }

    static func legs(_ code: String) -> [XY] {
        var result: [XY] = [.zero]
        for letter in code {
            let delta: XY
            switch letter {
            case "U": delta = XY(0, 1)
            case "D": delta = XY(0, -1)
            case "L": delta = XY(-1, 0)
            default: delta = XY(1, 0)
            }
            let from = result.last!
            for i in 1...10 { result.append(from + delta * (Float(i) * 0.013)) }
        }
        let low = result.reduce(XY.zero, simd_min), high = result.reduce(XY.zero, simd_max)
        return result.map { $0 - (low + high) * 0.5 }
    }

    static func run(_ check: (Bool, String) -> Void) {
        func frame(t: Double, start: Double, contacts: [(Int32, Float, Float, Float)]) -> ContactFrameSnapshot {
            ContactFrameSnapshot(bridgeGeneration: 1, timestamp: t, sessionStartUptime: start,
                hostUptime: t, landingInterval: t - start, rawActiveCount: contacts.count,
                contacts: contacts.map { ContactSnapshot(id: $0.0, state: 4, x: $0.1, y: $0.2, vx: 0, vy: 0, size: $0.3) })
        }

        // Every editable code, including squares, overlapping legs and
        // a longer path with a shorter binding as its prefix.
        var codes = ["R", "D", "L", "U"]
        var total = 0
        for _ in StrokePattern.segmentCount {
            codes = codes.flatMap { prefix in
                let next = prefix.hasSuffix("R") || prefix.hasSuffix("L") ? ["D", "U"] : ["L", "R"]
                return next.map { prefix + $0 }
            }
            let patterns = Set(codes.map(StrokePattern.polyline))
            for n in 1...2 {
                let matcher = StrokeRecognizer()
                let available = [n: patterns]
                for code in codes {
                    let points = legs(code)
                    let start = Double(total + 1)
                    for (i, p) in points.enumerated() {
                        // Smooth each turn across three samples and add sub-mm noise.
                        let rounded = (points[max(0, i - 1)] + 2 * p + points[min(points.count - 1, i + 1)]) / 4
                        let x = 0.5 + rounded.x + 0.002 * sin(Float(i))
                        let y = 0.5 + (rounded.y + 0.002 * cos(Float(i))) / 0.625
                        let sample = frame(t: start + Double(i) * 0.016, start: start,
                            contacts: n == 1 ? [(1, x, y, 1)] : [(1, x - 0.06, y, 1), (2, x + 0.06, y, 1)])
                        check(matcher.ingest(sample, rules: available, scale: 0.625, blocked: false) == nil,
                              "Stroke fired before lift")
                    }
                    let lift = frame(t: start + 0.95, start: start, contacts: [])
                    let result = matcher.ingest(lift, rules: available, scale: 0.625, blocked: false)
                    check(result == .drawing(fingers: n, pattern: .polyline(code)), "Noisy path \(n)F \(code) failed")
                    check(matcher.ingest(lift, rules: available, scale: 0.625, blocked: false) == nil,
                          "A repeated lift must be inert")
                    total += 1
                }
            }
        }
        check(total == 240, "Expected 120 right-angle paths for each contact count")

        // A real finger may lift a little before or after its starting point.
        for sign: Float in [-1, 1] {
            let expected: StrokePattern = sign < 0 ? .clockwise : .counterclockwise
            for turns: Float in [0.86, 0.9, 0.94, 1, 1.06, 1.1, 1.14] {
                let rec = DiscreteGestureRecognizer(capabilities: .init(drawings: [1: [expected]]))
                let path = circle(sign, radius: 0.079, turns: turns).map { XY($0.x, $0.y * 0.72) }
                for (i, p) in path.enumerated() {
                    let sample = frame(t: 1 + Double(i) * 0.016, start: 1,
                                       contacts: [(1, 0.5 + p.x, 0.5 + p.y / 0.625, 1)])
                    _ = rec.ingest(frame: sample)
                }
                let result = rec.ingest(frame: frame(t: 1.8, start: 1, contacts: []))
                check(result.trigger == .drawing(fingers: 1, pattern: expected), "Loop tolerance failed at \(turns) turns")
            }
        }

        // A canceled path must stay canceled even when the competing
        // recognizer releases the session before all fingers lift.
        for reason in ["edge", "pressure", "drag", "owner", "timeout", "clock"] {
            let rec = DiscreteGestureRecognizer(capabilities: .init(drawings: [1: [.clockwise]]))
            for (i, p) in circle(-1).enumerated() {
                let t = 1 + Double(i) * 0.016
                let sample = frame(t: reason == "clock" && i == 8 ? 1.01 : t, start: 1,
                                   contacts: [(1, 0.5 + p.x, 0.5 + p.y / 0.625, 1)])
                _ = rec.ingest(frame: sample, externalOwnerActive: i == 7 && reason == "owner",
                               edgeReserved: i == 0 && reason == "edge")
                if i == 8 && reason == "pressure" {
                    _ = rec.notePressure(stage: 1, pressureBehavior: .unknown, bridgeGeneration: 1,
                                         sessionStartUptime: 1, eventUptime: t)
                }
                if i == 8 && reason == "drag" {
                    _ = rec.cancelInput(bridgeGeneration: 1, sessionStartUptime: 1, eventUptime: t)
                }
            }
            let lift = frame(t: reason == "timeout" ? 3.5 : 1.8, start: 1, contacts: [])
            check(rec.ingest(frame: lift).trigger == nil, "Canceled drawing fired after \(reason)")
        }
        print("[TEST-DISCRETE] All \(total) noisy polyline bindings and six cancellation routes passed.")
    }
}
