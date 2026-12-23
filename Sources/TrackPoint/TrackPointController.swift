import Cocoa

// ─────────────────────────────────────────────
// MARK: - TrackPointSample
// ─────────────────────────────────────────────

/// One contact, reduced to what the stick cares about. Built on the multitouch
/// thread, consumed on the main thread.
struct TrackPointSample {
    let id: Int32
    let x: Float
    let y: Float

    var position: CGPoint { CGPoint(x: CGFloat(x), y: CGFloat(y)) }

    func distance(to anchor: CGPoint) -> CGFloat {
        TrackPointController.correctedMagnitude(CGPoint(x: position.x - anchor.x, y: position.y - anchor.y))
    }

    init(_ touch: GLDTouchPoint) {
        id = touch.identifier
        x = touch.x
        y = touch.y
    }
}

// ─────────────────────────────────────────────
// MARK: - TrackPointController
// ─────────────────────────────────────────────

/// Turns a corner of the trackpad into a pointing stick.
///
/// A trackpad is absolute: finger position maps to cursor position, so range is
/// capped by the size of the pad. A TrackPoint is relative: displacement maps to
/// cursor *velocity*, so a fingertip-sized patch reaches the whole screen and
/// the finger never has to lift and reset.
///
/// Lifecycle, driven entirely by `ingest`:
///
///   idle ──lone contact in zone──▶ arming ──held still past delay──▶ engaged
///                                    │                                  │
///                                    ├──pushed too far first──▶ rejected┤
///                                    ▼                                  ▼
///                                   idle ◀────────contact lifted────────┘
///
/// `arming` exists so an ordinary cursor drag that happens to start in the
/// corner is left alone: commit to the corner and it becomes a stick, sweep out
/// of it and macOS keeps the touch. Native cursor tracking is only suppressed
/// once engaged, so a rejected touch never loses any movement.
///
/// `.doubleTapHold` puts two extra states in front of the same `arming` step, so
/// a lone finger merely resting on the pad never activates anything:
///
///   idle ──lone contact──▶ firstTapDown ──lifted quickly──▶ awaitingSecondTap
///                               │                                   │
///                     held long / moved / joined                    │
///                               ▼                        contact lands in time
///                        rejected or idle                           │
///                                                                   ▼
///                                                     arming ──▶ engaged
///
/// All methods run on the main thread.
final class TrackPointController {

    static let shared = TrackPointController()
    private init() {}

    private enum State {
        case idle
        /// Waiting out the activation delay. `anchor` is where the finger landed.
        case arming(id: Int32, anchor: CGPoint, deadline: TimeInterval)
        /// Only the two original contacts may complete this hold, in either order.
        case twoFingerHold(first: TrackPointSample, second: TrackPointSample, deadline: TimeInterval, ready: Bool)
        /// Double-tap & hold: a lone contact is down and may turn out to be the
        /// first of the two taps. `landed` is when it arrived, so its duration can
        /// be measured on lift.
        case firstTapDown(id: Int32, anchor: CGPoint, landed: TimeInterval)
        /// Double-tap & hold: the first tap has lifted cleanly. A second contact
        /// landing inside `doubleTapWindow` starts the hold.
        case awaitingSecondTap(liftedAt: TimeInterval)
        /// This contact moved too far to be a stick; ignore it until it lifts.
        case rejected(id: Int32, reason: String)
        case engaged(id: Int32, anchor: CGPoint, mode: TrackPointMode)

        var diagnosticName: String {
            switch self {
            case .idle: return "idle"
            case .arming(let id, _, _): return "arming(\(id))"
            case .twoFingerHold(let a, let b, _, let ready): return "pair(\(a.id),\(b.id),ready=\(ready))"
            case .firstTapDown(let id, _, _): return "firstTap(\(id))"
            case .awaitingSecondTap: return "awaitSecondTap"
            case .rejected(_, let reason): return "rejected(\(reason))"
            case .engaged(let id, _, let mode): return "engaged(\(id),\(mode.rawValue))"
            }
        }

        /// The contact this feature is following, or -1. Published to the
        /// multitouch thread so Surface Feel can skip this contact.
        var trackedID: Int32 {
            switch self {
            case .idle:                        return -1
            case .arming(let id, _, _):        return id
            case .twoFingerHold:               return -1
            case .firstTapDown(let id, _, _):  return id
            // Nothing is on the pad between the taps; the next contact will be a
            // fresh identifier, so there is nothing to follow.
            case .awaitingSecondTap:           return -1
            case .rejected(let id, _):            return id
            case .engaged(let id, _, _):       return id
            }
        }

        /// The contact TrackPoint owns right now, or -1. Only the engaged
        /// contact is muted from surface feel; arming / first-tap / rejected
        /// contacts are still ordinary touches and keep their texture.
        var engagedID: Int32 {
            switch self {
            case .engaged(let id, _, _): return id
            default:                    return -1
            }
        }
    }

    /// Normalized multitouch coordinates stretch the short axis: on a ~1.6:1 pad
    /// the same physical push reads 1.6× larger vertically. Scaling y by the
    /// inverse makes a push feel like the same push in every direction.
    private static let verticalScale = 0.625
    private static let tickInterval = 1.0 / 120.0
    /// Ceiling on a single integration step, so a stalled main thread can't
    /// discharge its whole backlog into one cursor jump.
    private static let maxStep = 0.05

    /// Longest a contact may stay down and still read as the first *tap* of a
    /// double tap. Anything longer is someone resting or dragging, and is left to
    /// macOS rather than becoming the opening half of an activation.
    private static let tapMaxDuration: TimeInterval = 0.30
    /// Travel allowed during that first tap. Looser than `activationMovement`,
    /// which governs a deliberate motionless hold — a quick tap rolls the
    /// fingertip a little and shouldn't be punished for it.
    private static let tapMaxMovement: CGFloat = 0.03

    /// Kept in lockstep with the multitouch thread's view of what to follow, so
    /// the two can't drift apart on any path out of a session.
    private var state: State = .idle {
        didSet {
            // A trailing anchor rewrites `state` on most frames; only the contact
            // being followed needs publishing, and that rarely changes.
            if Settings.shared.debugLoggingEnabled, oldValue.diagnosticName != state.diagnosticName {
                AppLogger.diagnostic("[TrackPoint] \(oldValue.diagnosticName) -> \(state.diagnosticName) session=\(lastSessionStart ?? 0)")
            }
            if case .rejected = state, let lastSessionStart {
                TouchTracker.rejectTrackPointMotion(for: lastSessionStart)
            }
            // Publish the ENGAGED id (not trackedID): arming / first-tap /
            // rejected contacts are still ordinary touches and must keep
            // their surface texture. Only an engaged stick owns its contact.
            let engaged = state.engagedID
            if engaged != oldValue.engagedID { TouchTracker.trackPointAnchoredID = engaged }
        }
    }
    private var lastSessionStart: TimeInterval?
    // After arming, one contact can roll while peeling away. Only its stationary
    // partner can take over, within a short device-time window.
    private var secondLanding: (origin: CGPoint, until: TimeInterval)?
    private var peel: (id: Int32, since: TimeInterval)?
    private static let peelWindow: TimeInterval = 0.12
    private var lastSample: TrackPointSample?
    private var offset: CGPoint = .zero
    /// Time-filtered view of `offset`, and what actually drives the cursor. Kept
    /// separate so the raw push stays available for the dead-zone re-arm check.
    private var smoothedOffset: CGPoint = .zero
    private var armTimer: DispatchWorkItem?
    private var appliedSettings: TrackPointSettings?
    private var settingsSince: TimeInterval = 0
    private var driveTimer: DispatchSourceTimer?
    private var lastTick: TimeInterval = 0

    var isEngaged: Bool {
        if case .engaged = state { return true }
        return false
    }

    /// Whether TrackPoint currently owns or is actively arming on this touch session,
    /// so discrete corner gestures should yield instead of firing alongside it.
    var isClaimingSession: Bool {
        switch state {
        case .engaged, .twoFingerHold:
            return true
        case .arming:
            return Settings.shared.trackPoint.activationMode != .anywhere
        case .idle, .firstTapDown, .awaitingSecondTap, .rejected:
            return false
        }
    }

    /// Anywhere mode competes with a stationary Hold, but a short tap can
    /// finish before the stick engages.
    var reservesHold: Bool {
        if case .arming = state { return true }
        return false
    }

    /// A short first tap opens TrackPoint's double-tap window. A stationary
    /// first contact can still be a corner Hold without engaging TrackPoint.
    var reservesFirstTap: Bool {
        switch state {
        case .firstTapDown, .awaitingSecondTap: return true
        default: return false
        }
    }

    /// One finger drives the pointer; a second resting finger turns the stick into
    /// a scroller, the way a TrackPoint's middle button does. Three or more is a
    /// gesture and never reaches here.
    private func mode(forContacts contacts: Int) -> TrackPointMode {
        contacts >= 2 && Settings.shared.trackPoint.scrollEnabled ? .scroll : .pointer
    }

    // MARK: - Settings

    /// Publish the input floor and retire sessions opened under different activation settings.
    func applySettings() {
        let settings = Settings.shared.trackPoint
        let previous = appliedSettings
        if previous?.enabled != settings.enabled || previous?.activationMode != settings.activationMode ||
            previous?.zone != settings.zone || previous?.zoneSize != settings.zoneSize ||
            previous?.activationDelay != settings.activationDelay || previous?.activationMovement != settings.activationMovement ||
            previous?.doubleTapWindow != settings.doubleTapWindow {
            reset()
            settingsSince = ProcessInfo.processInfo.systemUptime
            TouchTracker.updateTrackPointCache(settings)
        }
        appliedSettings = settings
        MultitouchBridge.shared.updateMinimumContactCount()
    }

    /// Drops any session and returns the cursor to macOS.
    func reset() {
        cancelArmTimer()
        if isEngaged { releaseControl(playHaptic: false) }
        state = .idle
        lastSessionStart = nil
        secondLanding = nil
        peel = nil
        lastSample = nil
        offset = .zero
    }

    // MARK: - Touch input

    /// Timestamp measures intervals on the sensor clock. Arrival is host uptime
    /// for the corresponding acquisition, used to schedule a stationary hold.
    func ingest(first: TrackPointSample?, second: TrackPointSample?, contacts: Int,
                timestamp: TimeInterval, arrival: TimeInterval, sessionStart: TimeInterval) {
        let settings = Settings.shared.trackPoint
        guard settings.enabled, sessionStart >= settingsSince, timestamp.isFinite else { return }
        lastSessionStart = sessionStart
        let candidate: TrackPointSample?
        if contacts == 1, let first, settings.activationMode != .twoFingerHold,
           settings.activationMode != .cornerZone || settings.zone.contains(x: first.x, y: first.y, reach: settings.zoneSize) {
            candidate = first
        } else {
            candidate = nil
        }

        switch state {
        case .engaged(let id, let anchor, let activeMode):
            if contacts >= 3 {
                // Three fingers down is a gesture, not a stick. Hand the frame
                // back rather than steer the cursor through someone's swipe.
                // The contact stays rejected until it lifts, so releasing the
                // gesture doesn't silently re-engage under their fingers.
                releaseControl(playHaptic: false)
                state = .rejected(id: id, reason: "third contact while driving")
                offset = .zero
            } else if let tracked = first?.id == id ? first : second, tracked.id == id {
                let wanted = mode(forContacts: contacts)
                if wanted != activeMode {
                    switchMode(to: wanted, at: tracked, id: id)
                } else {
                    updateOffset(from: tracked, anchor: anchor, id: id, mode: activeMode)
                }
            } else if let candidate {
                // The driving contact dropped out of the multitouch state and
                // came back under a fresh identifier (fingers that barely move
                // do this). Re-anchor instead of letting a stale offset fling
                // the cursor, and keep the session alive.
                reanchor(to: candidate)
            } else if contacts == 1, let s1 = first, Settings.shared.trackPoint.activationMode != .cornerZone {
                // In anywhere modes, re-anchor to the lone contact if the identifier dropped
                reanchor(to: s1)
            } else {
                releaseControl(playHaptic: true)
                state = .idle
                offset = .zero
            }

        case .twoFingerHold(let a, let b, let deadline, let ready):
            // A timer can run ahead of a delayed sample acquired before the
            // deadline. Judge motion and lift on the sensor clock.
            let armed = timestamp >= deadline
            let limit = CGFloat(settings.activationMovement) * (armed ? 2 : 1)
            if contacts == 0 {
                cancelArmTimer()
                state = .idle
                return
            }
            if contacts == 1, let first {
                let anchor = first.id == a.id ? a : b
                let reason: String
                if !armed { reason = "one lifted before hold deadline" }
                else if first.id != anchor.id { reason = "survivor ID changed" }
                else if first.distance(to: anchor.position) > limit { reason = "survivor moved" }
                else if let peel, peel.id == first.id || timestamp - peel.since > Self.peelWindow {
                    reason = "moving finger survived or peel timed out"
                } else {
                    engage(with: first)
                    return
                }
                rejectPair(reason)
                return
            }
            guard contacts == 2, let first, let second, first.id != second.id else {
                rejectPair("count=\(contacts) or duplicate ID")
                return
            }
            let (one, two) = first.id == a.id ? (first, second) : (second, first)
            guard one.id == a.id, two.id == b.id else { rejectPair("pair IDs replaced"); return }
            let movedA = one.distance(to: a.position) > limit
            let movedB = two.distance(to: b.position) > limit
            if movedA || movedB {
                guard armed, movedA != movedB else { rejectPair("pair moved before ready or both moved"); return }
                let moving = movedA ? one.id : two.id
                if let peel {
                    guard peel.id == moving, timestamp - peel.since <= Self.peelWindow else {
                        rejectPair("sustained pair motion")
                        return
                    }
                } else {
                    peel = (moving, timestamp)
                }
            } else {
                peel = nil
            }
            if armed && !ready { markPairReady() }

        case .arming(let id, let anchor, let deadline):
            // A second tap rolls onto the pad differently from an already
            // resting finger. Allow the contact centroid to settle briefly,
            // bounded from the original down so a slow drag cannot ratchet it.
            if let landing = secondLanding, timestamp < landing.until, let candidate {
                let radius = min(Self.tapMaxMovement, CGFloat(settings.activationMovement) * 2)
                guard candidate.distance(to: landing.origin) <= radius else {
                    cancelArmTimer()
                    state = .rejected(id: id, reason: "second landing moved beyond \(radius)")
                    return
                }
                state = .arming(id: candidate.id, anchor: candidate.position, deadline: deadline)
                lastSample = candidate
                return
            }
            secondLanding = nil
            // A resting singleton can acquire a new ID without an all-up.
            // Keep its original deadline only while it remains at the anchor.
            guard let candidate, candidate.id == id || candidate.distance(to: anchor) <= CGFloat(settings.activationMovement) else {
                cancelArmTimer()
                state = contacts == 0 ? .idle : .rejected(id: id, reason: "arming contact count, ID or zone changed")
                return
            }
            if timestamp >= deadline, let lastSample {
                // A queued movement after the deadline is the first push.
                let driver = candidate.id == id ? lastSample : candidate
                engage(with: driver)
                if isEngaged {
                    updateOffset(from: candidate, anchor: driver.position, id: driver.id, mode: .pointer)
                }
            } else if candidate.distance(to: anchor) > CGFloat(settings.activationMovement) {
                cancelArmTimer()
                state = .rejected(id: id, reason: "hold drift \(candidate.distance(to: anchor)) > \(settings.activationMovement)")
            } else {
                if candidate.id != id { state = .arming(id: candidate.id, anchor: anchor, deadline: deadline) }
                lastSample = candidate
            }

        case .firstTapDown(let id, let anchor, let landed):
            if contacts == 0 {
                // The tap is over. Only a brief, near-motionless contact counts as
                // the opening half; a long press or a drag is someone using the
                // trackpad normally, and gets no window.
                let duration = timestamp - landed
                AppLogger.diagnostic("[TrackPoint] first tap duration=\(duration)s max=\(Self.tapMaxDuration)s")
                state = (0...Self.tapMaxDuration).contains(duration) ? .awaitingSecondTap(liftedAt: timestamp) : .idle
            } else if let candidate, candidate.distance(to: anchor) <= Self.tapMaxMovement {
                // A stationary finger can be renumbered. Keep the original down time and anchor.
                state = .firstTapDown(id: candidate.id, anchor: anchor, landed: landed)
            } else {
                state = .rejected(id: id, reason: candidate == nil ? "first tap count/zone changed" : "first tap moved")
            }

        case .awaitingSecondTap(let liftedAt):
            guard contacts > 0 else { return }
            guard let candidate else {
                state = .rejected(id: -1, reason: "second landing not a singleton")
                return
            }
            // Expire on the next down. A wall-clock timeout could overtake a
            // valid second contact waiting to be delivered on the main queue.
            AppLogger.diagnostic("[TrackPoint] second landing gap=\(timestamp - liftedAt)s window=\(settings.doubleTapWindow)s")
            if (0...settings.doubleTapWindow).contains(timestamp - liftedAt) {
                arm(candidate, timestamp: timestamp, arrival: arrival)
            } else {
                beginFirstTap(candidate, timestamp: timestamp)
            }

        case .rejected:
            if contacts == 0 { state = .idle }

        case .idle:
            guard contacts > 0 else { return }
            if settings.activationMode == .twoFingerHold {
                if contacts == 2, let first, let second, first.id != second.id {
                    peel = nil
                    let delay = settings.activationDelay
                    state = .twoFingerHold(first: first, second: second, deadline: timestamp + delay, ready: false)
                    scheduleArm(at: arrival + delay) { [weak self] in self?.markPairReady() }
                } else if contacts >= 2 {
                    state = .rejected(id: -1, reason: "ineligible initial contact count/IDs: \(contacts)")
                }
            } else if let candidate {
                if settings.activationMode == .doubleTapHold {
                    beginFirstTap(candidate, timestamp: timestamp)
                } else {
                    arm(candidate, timestamp: timestamp, arrival: arrival)
                }
            } else if contacts > 1 {
                state = .rejected(id: -1, reason: "ineligible initial contact count/IDs: \(contacts)")
            }
        }
    }

    private func rejectPair(_ reason: String) {
        cancelArmTimer()
        peel = nil
        state = .rejected(id: -1, reason: reason)
    }

    /// A verified physical action beats a provisional hold on the same touch.
    func yieldToPhysicalPress(sessionStart: TimeInterval) {
        guard lastSessionStart == sessionStart else { return }
        switch state {
        case .firstTapDown, .arming, .twoFingerHold:
            cancelArmTimer()
            state = .rejected(id: state.trackedID, reason: "discrete physical press")
        case .awaitingSecondTap: state = .idle
        case .idle, .engaged, .rejected: break
        }
    }

    /// Engine shutdown, sleep, or the feature being switched off.
    func engineWillStop() { reset() }

    // MARK: - State transitions

    private func scheduleArm(at deadline: TimeInterval, action: @escaping () -> Void) {
        cancelArmTimer()
        let work = DispatchWorkItem(block: action)
        armTimer = work
        // Queue even an overdue timer behind already captured frames so an
        // early lift or a movement in the backlog can still cancel it.
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline - ProcessInfo.processInfo.systemUptime), execute: work)
    }

    private func markPairReady() {
        guard case .twoFingerHold(let first, let second, let deadline, false) = state else { return }
        cancelArmTimer()
        state = .twoFingerHold(first: first, second: second, deadline: deadline, ready: true)
        playHaptic(.softTick)
        AppLogger.diagnostic("[TrackPoint] Two-finger armed — awaiting lift of one finger")
    }

    private func arm(_ sample: TrackPointSample, timestamp: TimeInterval, arrival: TimeInterval) {
        let delay = Settings.shared.trackPoint.activationDelay
        secondLanding = Settings.shared.trackPoint.activationMode == .doubleTapHold
            ? (sample.position, timestamp + min(delay, 0.05)) : nil
        state = .arming(id: sample.id, anchor: sample.position, deadline: timestamp + delay)
        lastSample = sample
        offset = .zero
        scheduleArm(at: arrival + delay) { [weak self] in
            guard let self, case .arming(let id, _, _) = self.state,
                  let last = self.lastSample, last.id == id else { return }
            self.engage(with: last)
        }
    }

    private func engage(with sample: TrackPointSample) {
        cancelArmTimer()
        GestureEngine.shared.flushDiscreteInput()
        if case .rejected = state { return } // A queued physical press won.
        let edges = EdgeControlsController.shared
        guard !edges.hasCommittedGesture else {
            state = .rejected(id: sample.id, reason: "edge gesture committed")
            return
        }
        let startMode = mode(forContacts: 1)
        let anchor = CGPoint(x: CGFloat(sample.x), y: CGFloat(sample.y))
        lastSample = sample
        state = .engaged(id: sample.id, anchor: anchor, mode: startMode)
        // The next raw frame might already be the release. Latch ownership
        // now, while the arm timer is committing this contact.
        GestureEngine.shared.cancelDiscreteCandidate()
        offset = .zero
        smoothedOffset = .zero

        prepareDriver(for: startMode)
        GestureEngine.shared.inputManager?.setTrackPointSuppression(true)
        if edges.isSuppressingPointer { edges.reset() }
        startDriveTimer()
        playHaptic(.softTick)
        AppLogger.diagnostic("[TrackPoint] pointer suppression=\(GestureEngine.shared.inputManager?.trackPointSuppressionEnabled == true)")
    }

    /// Swaps what the stick drives without ending the session. Re-anchors so the
    /// new mode starts from neutral: carrying a full-scale pointer push straight
    /// into scrolling would launch the page the instant the second finger lands.
    private func switchMode(to newMode: TrackPointMode, at sample: TrackPointSample, id: Int32) {
        state = .engaged(id: id, anchor: CGPoint(x: CGFloat(sample.x), y: CGFloat(sample.y)), mode: newMode)
        offset = .zero
        smoothedOffset = .zero
        prepareDriver(for: newMode)
        // The mode is invisible on screen, so it gets its own confirmation.
        playHaptic(.softTick)
        AppLogger.diagnostic("[TrackPoint] Mode → \(newMode.rawValue)")
    }

    private func prepareDriver(for newMode: TrackPointMode) {
        switch newMode {
        case .pointer: CursorDriver.shared.begin()
        case .scroll:  ScrollDriver.shared.begin()
        }
    }

    private func reanchor(to sample: TrackPointSample) {
        state = .engaged(id: sample.id,
                         anchor: CGPoint(x: CGFloat(sample.x), y: CGFloat(sample.y)),
                         mode: mode(forContacts: 1))
        offset = .zero
        smoothedOffset = .zero
    }

    /// Gives the cursor back to macOS. Leaves `state` to the caller, which knows
    /// whether the contact is gone or merely disqualified.
    private func releaseControl(playHaptic shouldPlay: Bool) {
        stopDriveTimer()
        GestureEngine.shared.inputManager?.setTrackPointSuppression(false)
        if shouldPlay { playHaptic(.softTick) }
        AppLogger.diagnostic("[TrackPoint] Released")
    }

    private func cancelArmTimer() {
        armTimer?.cancel()
        armTimer = nil
    }

    private func beginFirstTap(_ sample: TrackPointSample, timestamp: TimeInterval) {
        state = .firstTapDown(id: sample.id, anchor: sample.position, landed: timestamp)
        offset = .zero
    }

    /// Measures the push, and lets the anchor trail a finger that has pushed past
    /// full scale.
    ///
    /// A physical pointing stick cannot deflect beyond its socket — past that
    /// limit it simply reports "hard over in this direction". A fixed anchor has
    /// no such limit, and everything beyond full scale used to collapse to the
    /// same max-speed reading while the *direction* kept swinging wildly around a
    /// point the finger had long since left. Circling was the worst case: the
    /// finger orbits a centre that isn't the anchor, so the push raked from the
    /// dead zone to several times full scale and back once per revolution — the
    /// cursor stalled on the near side and raced on the far side.
    ///
    /// Clamping the push and dragging the anchor along behind it fixes that
    /// without touching the feel of a deliberate small push, which never reaches
    /// the limit: below full scale the anchor is perfectly still and fine control
    /// is exactly as before. Above it, the push settles into the direction the
    /// finger is actually travelling, so an orbiting finger yields a steady
    /// circle instead of a lopsided one.
    private func updateOffset(from sample: TrackPointSample, anchor: CGPoint, id: Int32, mode: TrackPointMode) {
        var push = CGPoint(x: CGFloat(sample.x) - anchor.x, y: CGFloat(sample.y) - anchor.y)
        let range = CGFloat(Settings.shared.trackPoint.pushRange)
        let magnitude = Self.correctedMagnitude(push)

        if magnitude > range, magnitude > 0 {
            let scale = range / magnitude
            push.x *= scale
            push.y *= scale
            state = .engaged(id: id,
                             anchor: CGPoint(x: CGFloat(sample.x) - push.x,
                                             y: CGFloat(sample.y) - push.y),
                             mode: mode)
        }
        offset = push

        // Frames only arrive while the finger moves, but the cursor has to start
        // gliding the instant the push crosses out of the dead zone — so re-arm the
        // drive timer here if `tick()` parked it. `startDriveTimer` resets the
        // integration clock, so the first step after a pause can't discharge a stale
        // interval into one cursor jump.
        if driveTimer == nil,
           magnitude > CGFloat(Settings.shared.trackPoint.deadZone) {
            startDriveTimer()
        }
    }

    /// Push magnitude with the trackpad's aspect ratio taken out, so a given
    /// physical distance reads the same in every direction.
    fileprivate static func correctedMagnitude(_ push: CGPoint) -> CGFloat {
        let x = Double(push.x)
        let y = Double(push.y) * verticalScale
        return CGFloat((x * x + y * y).squareRoot())
    }

    private func playHaptic(_ pattern: HapticPattern) {
        guard Settings.shared.trackPoint.hapticFeedback else { return }
        HapticEngine.shared.play(pattern)
    }

    // MARK: - Cursor drive loop

    private func startDriveTimer() {
        stopDriveTimer()
        lastTick = ProcessInfo.processInfo.systemUptime
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + Self.tickInterval,
                       repeating: Self.tickInterval,
                       leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in self?.tick() }
        driveTimer = timer
        timer.resume()
    }

    private func stopDriveTimer() {
        driveTimer?.cancel()
        driveTimer = nil
    }

    private func tick() {
        guard case .engaged(_, _, let mode) = state else {
            stopDriveTimer()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = min(now - lastTick, Self.maxStep)
        lastTick = now
        guard elapsed > 0 else { return }

        let settings = Settings.shared.trackPoint

        // Ease the push toward what the finger is actually doing rather than taking
        // each frame at face value. Filtered on the clock instead of per frame, so
        // the feel is the same whether frames arrive at 60 Hz or 125 Hz, and so a
        // finger holding a steady deflection still converges on it.
        let smoothing = Double(settings.smoothing)
        let blend = smoothing > 0 ? 1 - exp(-elapsed / smoothing) : 1.0
        smoothedOffset.x += (offset.x - smoothedOffset.x) * CGFloat(blend)
        smoothedOffset.y += (offset.y - smoothedOffset.y) * CGFloat(blend)

        let pushX = Double(smoothedOffset.x)
        let pushY = Double(smoothedOffset.y) * Self.verticalScale
        let magnitude = Double(Self.correctedMagnitude(smoothedOffset))

        let deadZone = Double(settings.deadZone)
        guard magnitude > deadZone else {
            // Resting inside the dead zone: the cursor must not move, so the 120 Hz
            // timer has nothing left to do. Stop it and let `updateOffset` restart it
            // the moment the finger pushes back out. A *steady* push outside the dead
            // zone never trips this guard, so holding a deflection keeps the cursor
            // gliding without depending on new frames — only a finger settled on the
            // anchor stops the wake-ups, which is exactly when they were pure waste.
            // Smoothing may still be catching up to a real, stationary push.
            // The bridge suppresses identical frames, so parking here would
            // leave that push stuck until the finger moved a second time.
            if Double(Self.correctedMagnitude(offset)) <= deadZone { stopDriveTimer() }
            return
        }

        // Normalize the push to 0…1 of its useful range, then curve it. The
        // exponent is what makes a stick usable: near the anchor it crawls for
        // pixel work, at full push it crosses the screen.
        let span = max(Double(settings.pushRange) - deadZone, 0.001)
        let fraction = min((magnitude - deadZone) / span, 1.0)
        let topSpeed = Double(mode == .scroll ? settings.scrollSpeed : settings.maxSpeed)
        let step = topSpeed * pow(fraction, Double(settings.acceleration)) * elapsed

        let unitX = pushX / magnitude
        let unitY = pushY / magnitude

        switch mode {
        case .pointer:
            // Core Graphics y grows downward, the trackpad's grows up.
            CursorDriver.shared.move(dx: CGFloat(unitX * step), dy: CGFloat(-unitY * step))
        case .scroll:
            // Pushing up moves up through the document, the way a stick or a
            // scrollbar behaves rather than the way dragging content does.
            let direction = settings.invertScroll ? -1.0 : 1.0
            ScrollDriver.shared.scroll(vertical: unitY * step * direction,
                                       horizontal: -unitX * step * direction)
        }
    }
}
