// Run from the checkout with
// swiftc -O Sources/Gestures/Components/RecordedStroke.swift Verification/StrokeVariation/main.swift -o /tmp/stroke-test && /tmp/stroke-test
// Deterministic shape comparisons only. Sensor gating and action dispatch are
// covered separately by --test-discrete-gestures. No hardware accuracy claims.
import Foundation
import simd

typealias XY = SIMD2<Float>
enum Shape: CaseIterable {
    case checkmark, loop, sCurve, wave, arch, retraced

    func samples(_ variant: Int) -> [XY] {
        let f = Float(variant)
        let tilt = sin(f * 1.8) * 0.42
        let aspect = 1 + 0.45 * sin(f * 0.2)
        let scale = 1 + 0.48 * sin(f * 0.72)
        var path: [XY] = []
        for j in 0...64 {
            let t = Float(j) / 64
            let a = Float(2) * .pi * t
            let p: XY
            switch self {
            case .checkmark:
                let bend = 0.33 + 0.18 * sin(f * 0.43)
                let y = t < bend ? 0.08 - 0.42 * t / bend : -0.34 + 0.68 * (t - bend) / (1 - bend)
                p = XY(t - 0.5, y)
            case .loop:
                let b = a * (1 + 0.14 * sin(f * 0.29)) + f * 0.125
                p = XY(cos(b) * 0.50, sin(b) * 0.42)
            case .sCurve: p = XY(-sin(a) * 0.31, 0.5 - t)
            case .wave: p = XY(t - 0.5, sin(a) * 0.36)
            case .arch: p = XY(cos(.pi * t) * 0.50, 0.42 - sin(.pi * t) * 0.74)
            case .retraced: p = XY(0.4 * sin(a), 0.48 * cos(a * 2))
            }
            let x = p.x + 0.046 * sin(t * 13) * sin(f * 0.98)
            let y = p.y * aspect + 0.032 * cos(t * 17) * sin(f * 1.3)
            let q = XY(cos(tilt) * x - sin(tilt) * y, sin(tilt) * x + cos(tilt) * y)
            path.append(q * (0.21 * scale))
        }
        return path
    }
}

let templates = Shape.allCases.map { RecordedStroke(samples: $0.samples(0))! }
var passed = true
for (shape, expected) in zip(Shape.allCases, templates) {
    var hits = 0, wrong = 0, reversed = 0
    for i in 1...400 {
        let path = shape.samples(i)
        if let hit = RecordedStroke(samples: path)?.closest(in: templates) {
            if hit == expected { hits += 1 } else { wrong += 1 }
        }
        if RecordedStroke(samples: path.reversed())?.closest(in: [expected]) != nil { reversed += 1 }
    }
    print(shape, "correct", hits, "/ 400, wrong binding", wrong, "reverse accepted", reversed)
    if hits < 360 || wrong > 0 || reversed > 0 { passed = false }
}
if !passed { exit(1) }
