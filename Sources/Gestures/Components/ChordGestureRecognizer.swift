import Foundation

/// Tracks a chord through staggered landings and lifts. IDs, distances and
/// elapsed times come from the sensor, so callback cadence does not define a tap.
final class ChordGestureRecognizer {
    private typealias Point = SIMD2<Float>
    private struct Finger {
        let origin: Point
        var last: Point
        var travel: Float = 0
    }

    private var fingers: [Int32: Finger] = [:]
    private var active: Set<Int32> = []
    private var peak = 0
    private var start: TimeInterval = -.infinity
    private var lastTime: TimeInterval = -.infinity
    private var changedAt: TimeInterval = 0
    private var firstLift: TimeInterval?
    private var simultaneous = true
    private var stationary = true
    private var tip: (id: Int32, direction: GestureDirection)?
    private var pairHold: DiscreteHoldSchedule?
    private var pinch: DiscreteGestureRecognizer.PinchTracker?
    private var shapeOrigin: [Int32: Point] = [:]
    private(set) var finished = false
    private var repeatAnchors: Set<Int32>?
    private var ownsTipSequence: Bool { repeatAnchors != nil }
    private(set) var tapCenter = SIMD2<Float>.zero

    func cancel() {
        finished = true
        pairHold = nil
        tip = nil
    }

    func commit(_ trigger: DiscreteGestureTrigger) {
        if case .chord(_, let direction) = trigger, direction == .tipTapLeft || direction == .tipTapRight {
            repeatAnchors = active
        } else {
            cancel()
        }
    }

    func commitHold(_ schedule: DiscreteHoldSchedule, now: TimeInterval) -> Bool {
        guard !finished, pairHold == schedule, now >= schedule.deadlineUptime else { return false }
        cancel()
        return true
    }

    func ingest(_ frame: ContactFrameSnapshot, rules: [Int: Set<GestureDirection>],
                geometry: DiscreteGestureRecognizer, blocked: Bool, reserveHold: Bool, zoomRetouch: Bool,
                result: inout DiscreteRecognitionResult) -> DiscreteGestureTrigger? {
        if frame.sessionStartUptime > start {
            start = frame.sessionStartUptime
            fingers.removeAll(keepingCapacity: true)
            active.removeAll(keepingCapacity: true)
            shapeOrigin.removeAll(keepingCapacity: true)
            peak = 0
            firstLift = nil
            tip = nil
            pairHold = nil
            pinch = nil
            stationary = true
            simultaneous = true
            finished = false
            repeatAnchors = nil
            lastTime = -.infinity
        }
        guard !finished, frame.sessionStartUptime == start else { return nil }
        let n = frame.rawActiveCount
        guard !blocked, frame.timestamp.isFinite, frame.hostUptime.isFinite, frame.hostUptime >= start,
              frame.timestamp >= lastTime, frame.contacts.count == n, (0...5).contains(n) else {
            cancel()
            return nil
        }
        lastTime = frame.timestamp
        let config = geometry.configuration
        if frame.leadingContactMoved { stationary = false }
        let previous = active
        var ids = Set<Int32>()
        for contact in frame.contacts {
            guard ids.insert(contact.id).inserted, (0...1).contains(contact.x), (0...1).contains(contact.y) else {
                cancel()
                return nil
            }
            let point = Point(contact.x, contact.y * config.verticalScale)
            var finger = fingers[contact.id] ?? Finger(origin: point, last: point)
            finger.travel += length(point - finger.last)
            finger.last = point
            if length(point - finger.origin) > config.holdMaxDisplacement || finger.travel > config.holdMaxPathLength {
                stationary = false
            }
            fingers[contact.id] = finger
        }
        active = ids
        let changed = previous != ids
        if changed || !stationary || reserveHold { pairHold = nil }
        let contactDuration = frame.timestamp - changedAt
        if n == 0 {
            cancel()
            guard simultaneous, stationary, !ownsTipSequence,
                  frame.landingInterval >= 0, frame.landingInterval <= config.tapMaxDuration,
                  firstLift.map({ frame.timestamp - $0 <= 0.09 }) ?? true,
                  let enabled = rules[peak], enabled.contains(.tap) || enabled.contains(.doubleTap) else { return nil }
            return .chord(fingers: peak, direction: .tap)
        }
        if changed {
            guard rules.keys.contains(where: { $0 >= n }) else { cancel(); return nil }
            changedAt = frame.timestamp
            pinch = nil
            shapeOrigin.removeAll(keepingCapacity: true)
            if ids.isStrictSubset(of: previous) {
                firstLift = firstLift ?? frame.timestamp
                let liftedTip = tip
                tip = nil
                for id in previous.subtracting(ids) { fingers.removeValue(forKey: id) }
                if let liftedTip, previous.subtracting(ids) == [liftedTip.id], stationary,
                   contactDuration >= 0.018, contactDuration <= 0.20, !zoomRetouch {
                    // Leave the original anchor origins intact for the next tap.
                    return .chord(fingers: previous.count, direction: liftedTip.direction)
                }
                if ownsTipSequence { cancel() }
                return nil
            }
            guard previous.isSubset(of: ids) else { cancel(); return nil }
            let added = ids.subtracting(previous)
            // An established, stationary anchor must precede the tip. On a
            // repeat the unchanged anchor(s) have already satisfied the dwell.
            if !previous.isEmpty, added.count == 1, stationary, !zoomRetouch,
               (contactDuration >= 0.19 || previous == repeatAnchors), let id = added.first,
               let direction = side(of: id, anchors: previous), rules[n]?.contains(direction) == true,
               firstLift == nil || previous == repeatAnchors {
                simultaneous = false
                tip = (id, direction)
                return nil
            }
            guard !ownsTipSequence, firstLift == nil else { cancel(); return nil }
            tip = nil
            peak = max(peak, n)
            simultaneous = simultaneous && frame.landingInterval >= 0 && frame.landingInterval <= 0.15
            guard simultaneous else {
                // Two fingertips may settle separately before a third becomes the tip.
                let next = rules[n + 1]
                if !stationary || (next?.contains(.tipTapLeft) != true && next?.contains(.tipTapRight) != true) {
                    cancel()
                }
                return nil
            }
            tapCenter = center(of: ids)
            if n == 2, stationary, !reserveHold, rules[2]?.contains(.tapHold) == true {
                let schedule = DiscreteHoldSchedule(sessionID: 0, bridgeGeneration: frame.bridgeGeneration,
                    sessionStartUptime: start, contactID: frame.contacts[0].id,
                    deadlineUptime: frame.hostUptime + config.holdDuration, secondContactID: frame.contacts[1].id)
                pairHold = schedule
                result.scheduleHold = schedule
            }
            if stationary, let enabled = rules[n], !zoomRetouch {
                if enabled.contains(.rotateLeft) || enabled.contains(.rotateRight) {
                    shapeOrigin = fingers.mapValues(\.last)
                }
                if n >= 4, enabled.contains(.pinch) || enabled.contains(.spread) {
                    pinch = geometry.makePinchTracker(contacts: frame.contacts, timestamp: frame.timestamp,
                        verticalScale: config.verticalScale, allowPinch: enabled.contains(.pinch), allowSpread: enabled.contains(.spread))
                }
            }
            return nil
        }
        // Motion permanently rules out stationary anchors and future landings.
        // Established pinch and rotation trackers still need their motion frames.
        if !stationary && pinch == nil && shapeOrigin.isEmpty { cancel(); return nil }
        guard firstLift == nil, simultaneous, !zoomRetouch, let enabled = rules[n] else {
            return nil
        }
        if var tracker = pinch {
            let evaluation = geometry.evaluatePinch(tracker: &tracker, contacts: frame.contacts, timestamp: frame.timestamp)
            pinch = tracker
            switch evaluation {
            case .triggered(let direction): return .chord(fingers: n, direction: direction == .pinch ? .pinch : .spread)
            case .disqualified:
                pinch = nil
                if !stationary && shapeOrigin.isEmpty { cancel(); return nil }
            case .tracking: break
            }
        }
        if !shapeOrigin.isEmpty, contactDuration >= GLDT_ROTATION_MIN_DURATION, contactDuration <= config.pinchMaxDuration,
           let direction = rotation(), enabled.contains(direction) {
            return .chord(fingers: n, direction: direction)
        }
        return nil
    }

    private func side(of id: Int32, anchors: Set<Int32>) -> GestureDirection? {
        guard let point = fingers[id]?.last else { return nil }
        let positions = anchors.compactMap { fingers[$0]?.last }
        guard positions.contains(where: { abs(point.x - $0.x) <= 0.40 }),
              positions.allSatisfy({ abs(point.y - $0.y) < 0.16 }) else { return nil }
        if positions.allSatisfy({ point.x < $0.x - 0.035 }) { return .tipTapLeft }
        if positions.allSatisfy({ point.x > $0.x + 0.035 }) { return .tipTapRight }
        return nil
    }

    private func length(_ p: Point) -> Float { hypot(p.x, p.y) }

    private func center(of ids: Set<Int32>) -> Point {
        ids.reduce(.zero) { $0 + (fingers[$1]?.last ?? .zero) } / Float(ids.count)
    }

    /// Fit one rigid rotation about the centroid in physical pad coordinates.
    /// Translation, size changes and incoherent single-contact drags fail separately.
    private func rotation() -> GestureDirection? {
        let baseline = shapeOrigin.values.reduce(.zero, +) / Float(shapeOrigin.count)
        let current = center(of: active)
        var cross: Float = 0, dot: Float = 0, energy: Float = 0, currentEnergy: Float = 0
        for (id, origin) in shapeOrigin {
            guard let finger = fingers[id] else { return nil }
            let a = origin - baseline, b = finger.last - current
            cross += a.x * b.y - a.y * b.x
            dot += a.x * b.x + a.y * b.y
            energy += a.x * a.x + a.y * a.y
            currentEnergy += b.x * b.x + b.y * b.y
        }
        let angle = atan2(cross, dot)
        let radius = sqrt(energy / Float(active.count))
        guard radius >= 0.025, abs(angle) >= 0.30, radius * abs(angle) >= 0.018,
              length(current - baseline) <= min(0.05, radius * abs(angle) * 0.6),
              abs(log(currentEnergy / energy)) < min(0.30, abs(angle)),
              hypot(dot, cross) >= 0.97 * sqrt(energy * currentEnergy) else { return nil }
        return angle > 0 ? .rotateLeft : .rotateRight
    }
}
