import Foundation
import simd

/// The same pattern identifies the editor selection, rule and recognized stroke.
enum StrokePattern: Hashable {
    case clockwise, counterclockwise, polyline(String), recorded(RecordedStroke)

    init?(_ rule: GestureRule) {
        switch rule.direction {
        case .circleClockwise: self = .clockwise
        case .circleCounterclockwise: self = .counterclockwise
        case .polyline: self = .polyline(rule.polylineCode)
        case .recorded:
            guard let template = rule.recordedStroke else { return nil }
            self = .recorded(template)
        default: return nil
        }
    }

    var direction: GestureDirection {
        switch self {
        case .clockwise: return .circleClockwise
        case .counterclockwise: return .circleCounterclockwise
        case .polyline: return .polyline
        case .recorded: return .recorded
        }
    }

    static let segmentCount = 2...5
    static func isValid(_ code: String) -> Bool {
        guard segmentCount.contains(code.utf8.count) else { return false }
        var horizontal: Bool?
        for letter in code {
            guard "UDLR".contains(letter) else { return false }
            let next = letter == "L" || letter == "R"
            guard next != horizontal else { return false }
            horizontal = next
        }
        return true
    }

    static func arrows(_ code: String) -> String {
        code.map { ["U": "↑", "D": "↓", "L": "←", "R": "→"][$0] ?? "?" }.joined(separator: " ")
    }
}

/// A passive recognizer. Coordinates are in pad widths, positive Y upward.
/// Only classify on all-up so a prefix cannot steal a longer binding.
final class StrokeRecognizer {
    typealias Point = SIMD2<Float>
    private var start = -TimeInterval.infinity
    private var lastTime = -TimeInterval.infinity
    private var firstLift: TimeInterval?
    private var remainingID: Int32?
    private var firstID: Int32?
    private var secondID: Int32?
    private var initialSeparation = Point.zero
    private(set) var points: [Point] = []
    private var travel: Float = 0
    private var builtInEligible = true
    private var customOne = false
    private var customTwo = false
    private(set) var finished = true

    func cancel() {
        finished = true
        points.removeAll(keepingCapacity: true)
    }

    func ingest(_ frame: ContactFrameSnapshot, rules: [Int: Set<StrokePattern>],
                scale: Float, blocked: Bool,
                canCommit: ((DiscreteGestureTrigger) -> Bool)? = nil) -> DiscreteGestureTrigger? {
        if frame.sessionStartUptime > start {
            customOne = rules[1]?.contains(where: { $0.direction == .recorded }) == true
            customTwo = rules[2]?.contains(where: { $0.direction == .recorded }) == true
        }
        guard let count = track(frame, acceptsOne: rules[1] != nil, acceptsTwo: rules[2] != nil,
                                scale: scale, blocked: blocked, customOne: customOne, customTwo: customTwo) else { return nil }
        defer { cancel() }
        guard let enabled = rules[count] else { return nil }
        // Only an eligible built-in binding takes priority. A modifier or app
        // filter may leave the same shape available for a recorded rule.
        if enabled.contains(where: { $0.direction != .recorded }),
           let shape = builtInPattern, enabled.contains(shape) {
            let trigger = DiscreteGestureTrigger.drawing(fingers: count, pattern: shape)
            if canCommit?(trigger) != false { return trigger }
        }
        // Pass the observed trace to the rule resolver so a filtered-out
        // template cannot hide a valid match in another app.
        guard enabled.contains(where: { $0.direction == .recorded }),
              let trace = RecordedStroke(samples: points) else { return nil }
        let trigger = DiscreteGestureTrigger.drawing(fingers: count, pattern: .recorded(trace))
        return canCommit?(trigger) == false ? nil : trigger
    }

    /// Recording and recognition must use exactly the same contact and lift rules.
    /// Returns the finger count once, at all-up. Points remain available to the caller.
    func track(_ frame: ContactFrameSnapshot, acceptsOne: Bool, acceptsTwo: Bool,
               scale: Float, blocked: Bool, customOne: Bool, customTwo: Bool) -> Int? {
        if frame.sessionStartUptime > start {
            start = frame.sessionStartUptime
            lastTime = -.infinity
            firstID = nil
            secondID = nil
            firstLift = nil
            remainingID = nil
            finished = false
            builtInEligible = true
            travel = 0
            points.removeAll(keepingCapacity: true)
        }
        guard !finished, start == frame.sessionStartUptime else { return nil }
        let n = frame.rawActiveCount
        // The C bridge marks the landing interval invalid after the first
        // finger lifts. A short 2 → 1 → 0 tail is still a valid end to a stroke.
        let lifting = n == 1 && secondID != nil
        let custom = (n == 2 || secondID != nil) ? customTwo : customOne
        let liftWindow = custom ? 0.24 : 0.12
        guard !blocked, frame.timestamp.isFinite, frame.timestamp >= lastTime,
              frame.hostUptime.isFinite, frame.hostUptime >= start,
              (lifting || (0...(custom ? 3.5 : 2.2)).contains(frame.landingInterval)), frame.contacts.count == n,
              (0...2).contains(n), (secondID != nil || !frame.leadingContactMoved) else { cancel(); return nil }
        lastTime = frame.timestamp

        if n == 0 {
            finished = true
            let count = secondID == nil ? 1 : 2
            let tail = firstLift.map { frame.timestamp - $0 } ?? 0
            guard (count == 1 ? acceptsOne : acceptsTwo) else { return nil }
            // A recorded binding must not relax coexisting built-in gestures.
            builtInEligible = builtInEligible && (0.15...2.2).contains(frame.landingInterval)
                && tail <= 0.12 && travel >= 0.17 && travel <= 1.85 && points.count >= 6
            let customEligible = custom && frame.landingInterval >= 0.09 && tail <= liftWindow
                && points.count >= 5 && travel >= 0.115
            return builtInEligible || customEligible ? count : nil
        }

        guard frame.contacts.allSatisfy({ (0...1).contains($0.x) && (0...1).contains($0.y)
            && (0...2.5).contains($0.size) }) else { cancel(); return nil }
        let a = frame.contacts[0]
        let position = Point(a.x, a.y * scale)
        if firstID == nil { firstID = a.id }
        if n == 1 {
            if secondID != nil {
                // Do not append the remaining fingertip as a false final segment.
                guard a.id == firstID || a.id == secondID else { cancel(); return nil }
                if let firstLift {
                    if a.id != remainingID || frame.timestamp - firstLift > liftWindow { cancel() }
                } else {
                    firstLift = frame.timestamp
                    remainingID = a.id
                }
                return nil
            }
            guard firstID == a.id, acceptsOne || frame.landingInterval <= (customTwo ? 0.24 : 0.15) else {
                cancel(); return nil
            }
            append(position, custom: custom)
            return nil
        }

        let b = frame.contacts[1]
        let other = Point(b.x, b.y * scale)
        guard acceptsTwo, firstLift == nil, a.id != b.id,
              firstID == a.id || firstID == b.id else { cancel(); return nil }
        let partner = firstID == a.id ? b.id : a.id
        let separation = firstID == a.id ? other - position : position - other
        if secondID == nil {
            builtInEligible = frame.landingInterval <= 0.15 && travel < 0.032
            guard (builtInEligible || (customTwo && frame.landingInterval <= 0.24 && travel < 0.045)),
                  length(separation) > 0.035 else {
                cancel(); return nil
            }
            secondID = partner
            initialSeparation = separation
            points.removeAll(keepingCapacity: true)
            travel = 0
        }
        // Parallel travel is intentional. Pinches, pivoting and finger swaps are not.
        let drift = length(separation - initialSeparation)
        let spacing = length(initialSeparation)
        if drift > min(0.068, spacing * 0.46) { builtInEligible = false }
        guard partner == secondID, builtInEligible || (customTwo && drift <= min(0.085, spacing * 0.60))
        else { cancel(); return nil }
        append((position + other) * 0.5, custom: custom)
        return nil
    }

    private func append(_ point: Point, custom: Bool) {
        if let last = points.last {
            let distance = length(point - last)
            guard distance >= 0.007 else { return } // Ignore sensor noise, roughly one mm.
            travel += distance
            guard distance <= 0.115, travel <= (custom ? 2.6 : 1.85), points.count < 256 else { cancel(); return }
        }
        points.append(point)
    }

    /// Split at the farthest excursion from each chord (Douglas–Peucker).
    /// A U shape has a whole side of nearly equal maxima. A split there
    /// can be in the middle of a straight leg, so simplify again after splitting.
    private func polyline() -> String? {
        func corner(_ lo: Int, _ hi: Int) -> Int? {
            let delta = points[hi] - points[lo]
            let squared = max(length_squared(delta), 0.000001)
            var split: Int?
            var deviation: Float = 0.021
            for j in (lo + 1)..<hi {
                let offset = points[j] - points[lo]
                let along = min(1, max(0, dot(offset, delta) / squared))
                let error = length(offset - delta * along)
                if error > deviation { split = j; deviation = error }
            }
            return split
        }

        var vertices = [0, points.count - 1]
        var i = 0
        while i + 1 < vertices.count {
            if let split = corner(vertices[i], vertices[i + 1]) {
                guard vertices.count < 12 else { return nil }
                vertices.insert(split, at: i + 1)
            } else { i += 1 }
        }
        i = 1
        while i + 1 < vertices.count {
            if corner(vertices[i - 1], vertices[i + 1]) == nil {
                vertices.remove(at: i)
            } else { i += 1 }
        }
        guard StrokePattern.segmentCount.contains(vertices.count - 1) else { return nil }
        var code = ""
        for (lo, hi) in zip(vertices, vertices.dropFirst()) {
            let delta = points[hi] - points[lo]
            var distance: Float = 0
            for j in (lo + 1)...hi { distance += length(points[j] - points[j - 1]) }
            let major = max(abs(delta.x), abs(delta.y))
            let minor = min(abs(delta.x), abs(delta.y))
            guard major >= 0.085, minor <= major * 0.38, distance <= length(delta) * 1.16 else { return nil }
            if abs(delta.x) > abs(delta.y) { code += delta.x > 0 ? "R" : "L" }
            else { code += delta.y > 0 ? "U" : "D" }
        }
        return StrokePattern.isValid(code) ? code : nil
    }

    var builtInPattern: StrokePattern? {
        guard builtInEligible, finished, points.count >= 6 else { return nil }
        if let code = polyline() { return .polyline(code) }
        guard points.count >= 10, travel >= 0.315 else { return nil }
        var low = points[0], high = points[0]
        for point in points {
            low = simd_min(low, point)
            high = simd_max(high, point)
        }
        let size = high - low
        let diameter = max(size.x, size.y)
        let gap = length(points[0] - points[points.count - 1])
        guard diameter >= 0.125, min(size.x, size.y) >= diameter * 0.55,
              gap <= diameter * 0.48 else { return nil }

        // Normalize a slightly elliptical loop. Signed turn distinguishes direction;
        // absolute turn rejects reversals, and circularity rejects angular scribbles.
        let center = (high + low) * 0.5
        var previous = (points[0] - center) / size
        var winding: Float = 0, rotation: Float = 0, perimeter: Float = 0, twiceArea: Float = 0
        // Measure the actual sweep. Adding a synthetic closing line would
        // double-count the overshoot when a finger travels just past the start.
        for point in points.dropFirst() {
            let current = (point - center) / size
            guard (0.27...0.69).contains(length(current)) else { return nil }
            let cross = previous.x * current.y - previous.y * current.x
            let turn = atan2(cross, dot(previous, current))
            winding += turn
            rotation += abs(turn)
            twiceArea += cross
            perimeter += length(current - previous)
            previous = current
        }
        guard (5.23...7.36).contains(abs(winding)), rotation - abs(winding) < 0.85,
              abs(winding * twiceArea) > 0.80 * perimeter * perimeter else { return nil }
        return winding < 0 ? .clockwise : .counterclockwise
    }
}
