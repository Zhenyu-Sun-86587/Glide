import Foundation

// ─────────────────────────────────────────────
// MARK: - Raw contact snapshots
// ─────────────────────────────────────────────

/// Immutable copy of one active raw multitouch contact, safe to pass across
/// threads after the C callback returns.
struct ContactSnapshot: Equatable {
    let id: Int32
    let state: Int32
    let x: Float
    let y: Float
    let vx: Float
    let vy: Float
    let size: Float
    /// Per-contact Force Touch pressure from byte offset +52 (0 when unsupported).
    let pressure: Float

    init(id: Int32, state: Int32, x: Float, y: Float, vx: Float, vy: Float, size: Float, pressure: Float = 0) {
        self.id = id
        self.state = state
        self.x = x
        self.y = y
        self.vx = vx
        self.vy = vy
        self.size = size
        self.pressure = pressure
    }
}

/// Immutable copy of a raw multitouch frame.
///
/// `rawActiveCount` always carries the exact number of active contacts on the
/// sensor even when `contacts` is capped at `maxStoredContacts`, so extra
/// fingers or palm contacts are never hidden by array truncation.
struct ContactFrameSnapshot: Equatable {
    static let maxStoredContacts = 5

    let bridgeGeneration: UInt64
    let timestamp: TimeInterval          // Device clock, for raw frame ordering and duration.
    let sessionStartUptime: TimeInterval // Host monotonic clock stamped at session start.
    let hostUptime: TimeInterval         // Sample acquisition time mapped to host uptime.
    let landingInterval: TimeInterval    // Device elapsed time, including frames below the C floor.
    let rawActiveCount: Int
    let contacts: [ContactSnapshot]
    let deviceSupportsForce: Bool

    init(bridgeGeneration: UInt64,
         timestamp: TimeInterval,
         sessionStartUptime: TimeInterval,
         hostUptime: TimeInterval,
         landingInterval: TimeInterval,
         rawActiveCount: Int,
         contacts: [ContactSnapshot],
         deviceSupportsForce: Bool = false) {
        self.bridgeGeneration = bridgeGeneration
        self.timestamp = timestamp
        self.sessionStartUptime = sessionStartUptime
        self.hostUptime = hostUptime
        self.landingInterval = landingInterval
        self.rawActiveCount = rawActiveCount
        self.contacts = contacts
        self.deviceSupportsForce = deviceSupportsForce
    }
}

// ─────────────────────────────────────────────
// MARK: - Recognizer contracts
// ─────────────────────────────────────────────

/// Active rule capabilities queried by `DiscreteGestureRecognizer`.
/// Covers Stage 1 (1-finger corner Tap/Hold), Stage 2 (1-finger corner Click/Force Click
/// and 2-finger Force Click), and is extensible to Stage 3 (2/3-finger pinch/spread).
struct DiscreteGestureCapabilities: Equatable {
    var tapZones: Set<TrackpadZone> = []
    var holdZones: Set<TrackpadZone> = []
    var clickZones: Set<TrackpadZone> = []
    var forceClickZones: Set<TrackpadZone> = []
    var twoFingerForceZones: Set<TrackpadZone> = []

    var needsOneFinger: Bool {
        !tapZones.isEmpty || !holdZones.isEmpty || !clickZones.isEmpty || !forceClickZones.isEmpty
    }
    var needsTwoFingers: Bool { !twoFingerForceZones.isEmpty }
    var isActive: Bool { needsOneFinger || needsTwoFingers }
    var observesPressActions: Bool { !clickZones.isEmpty || !forceClickZones.isEmpty || needsTwoFingers }

    var minimumRequiredFingers: Int? {
        if needsOneFinger { return 1 }
        if needsTwoFingers { return 2 }
        return nil
    }
}

/// Tuning thresholds for discrete gesture recognition.
struct DiscreteGestureConfiguration: Equatable {
    var singleFingerCornerMargin = GestureTuning().singleFingerCornerMargin
    var forceClickMargin = GestureTuning().forceClickMargin
    // Scalar compatibility for callers setting a square region.
    var singleFingerCornerReach: Float {
        get { singleFingerCornerMargin.left }
        set { singleFingerCornerMargin = EdgeMargin(left: newValue, right: newValue, top: newValue, bottom: newValue) }
    }
    /// Small outward tolerance once a contact has started inside a corner.
    var cornerZoneHysteresis: Float = 0.02
    /// Maximum contact duration (seconds) for a 1-finger corner Tap.
    var tapMaxDuration: TimeInterval = 0.25
    /// Maximum net displacement from start (normalized) for a 1-finger corner Tap.
    var tapMaxDisplacement: Float = 0.03
    /// Maximum cumulative path length (normalized) for a 1-finger corner Tap.
    var tapMaxPathLength: Float = 0.045
    /// Maximum net displacement from start (normalized) for a stationary 1-finger Hold.
    var holdMaxDisplacement: Float = 0.02
    /// Maximum cumulative path length (normalized) for a stationary 1-finger Hold.
    var holdMaxPathLength: Float = 0.035
    /// Motionless contact duration (seconds) before stationary 1-finger Hold triggers.
    var holdDuration: TimeInterval = 0.5
    /// Trackpad aspect ratio (`height / width`) used to convert vertical delta into pad-width units
    /// for 1-finger Click/Force Click motion checks (~0.625 on standard 1.6:1 Force Touch pads).
    var verticalScale: Float = 0.625
    /// Maximum pre-press settling net displacement (pad-width units) inside a corner before stage 1.
    var prePressClickMaxDisplacement: Float = 0.05
    /// Maximum pre-press settling cumulative path length (pad-width units) inside a corner before stage 1.
    var prePressClickMaxPathLength: Float = 0.08
    /// Maximum net displacement (pad-width units) during an active 1-finger Click/Force Click press.
    var clickMaxDisplacement: Float = 0.03
    /// Maximum cumulative path length (pad-width units) during an active 1-finger Click/Force Click press.
    var clickMaxPathLength: Float = 0.045
    /// Maximum duration (seconds) to resolve a verified 1-finger stage 1 press.
    var clickMaxPressDuration: TimeInterval = 0.9
    /// Maximum duration (seconds) to resolve a 2-finger Force Click squeeze.
    var twoFingerForceMaxPressDuration: TimeInterval = 1.5
    /// Maximum landing time gap (seconds) between first and second contacts in a 2-finger Force Click session.
    var twoFingerSimultaneityWindow: TimeInterval = 0.15
    /// Maximum centroid displacement (normalized) allowed during a 2-finger Force Click session.
    var twoFingerForceMaxCentroidDisplacement: Float = 0.04
    /// Maximum per-finger displacement (normalized) allowed during a 2-finger Force Click session.
    var twoFingerForceMaxFingerDisplacement: Float = 0.05
    /// Calibrated 2-contact hardware force sum threshold (device units) for secondary-route 2-finger Force Click.
    var twoFingerSecondaryForceThreshold: Float = 550.0
    /// Minimum additional force above stage-1 press baseline required to distinguish intentional Force Click from firm right-click.
    var twoFingerSecondaryForceMinDelta: Float = 220.0
    /// Consecutive above-threshold frames (~8 ms each) required before triggering secondary-route 2-finger Force Click.
    var twoFingerSecondaryForceStabilitySamples: Int = 2
    /// Optional contact size ceiling for single-finger corner rejection.
    /// `nil` by default until calibrated against hardware; preserved in snapshots for future tuning.
    var maxSingleFingerCornerSize: Float? = nil
}

enum DiscreteForceSource: Equatable {
    case nativeStage2
    case hardwareForceThreshold
}

enum DiscreteGestureTrigger: Equatable {
    case tap(fingers: Int, zone: TrackpadZone)
    case tapHold(fingers: Int, zone: TrackpadZone)
    case click(fingers: Int, zone: TrackpadZone)
    case forceClick(fingers: Int, zone: TrackpadZone, cx: Float, cy: Float)
}

struct DiscreteHoldSchedule: Equatable {
    let sessionID: UInt64
    let bridgeGeneration: UInt64
    let sessionStartUptime: TimeInterval
    let contactID: Int32
    let deadlineUptime: TimeInterval
}

struct DiscretePressTimeoutSchedule: Equatable {
    let sessionID: UInt64
    let cycleID: UInt64
    let bridgeGeneration: UInt64
    let sessionStartUptime: TimeInterval
    let deadlineUptime: TimeInterval
}

struct DiscreteRecognitionResult: Equatable {
    var claimsPhysicalPress = false
    /// True at the onset of a physical press cycle (stage 1 or direct stage 2), so the engine
    /// can snapshot the intended target window before a forwarded native click shifts focus.
    var pressOnset = false
    var trigger: DiscreteGestureTrigger? = nil
    var forceSource: DiscreteForceSource? = nil
    var scheduleHold: DiscreteHoldSchedule? = nil
    var cancelHold: Bool = false
    var schedulePressTimeout: DiscretePressTimeoutSchedule? = nil
    var cancelPressTimeout: Bool = false
}

// ─────────────────────────────────────────────
// MARK: - DiscreteGestureRecognizer
// ─────────────────────────────────────────────

/// Pure state-machine recognizer for discrete gestures:
/// - Stage 1: 1-finger corner Tap & stationary Hold
/// - Stage 2: 1-finger corner Click/Force Click & 2-finger Force Click
/// - Stage 3: extensible to 2/3-finger pinch/spread
///
/// Timers are requested via `DiscreteHoldSchedule` / `DiscretePressTimeoutSchedule`
/// and evaluated back through `evaluateHoldTimer(...)` / `evaluatePressTimeout(...)`
/// so hardware callbacks, AppKit monitors, and unit tests share the exact same
/// deterministic state transitions.
final class DiscreteGestureRecognizer {

    private enum PressCycleState: Equatable {
        case ready
        case pressed(cycleID: UInt64, pressedAtUptime: TimeInterval, secondary: Bool, baselineForce: Float, highForceFrames: Int)
        case deepAwaitingRelease(cycleID: UInt64, pressedAtUptime: TimeInterval)

        var isPressed: Bool {
            if case .pressed = self { return true }
            return false
        }

        var isActive: Bool {
            if case .ready = self { return false }
            return true
        }
    }

    private struct SingleCornerSession {
        let sessionID: UInt64
        let bridgeGeneration: UInt64
        let contactID: Int32
        let corner: TrackpadZone
        let startTime: TimeInterval
        var lastTimestamp: TimeInterval
        let startX: Float
        let startY: Float
        var lastX: Float
        var lastY: Float
        /// Raw movement from landing, preserved for Tap and stationary Hold.
        var maxDisplacement: Float
        var totalPathLength: Float
        /// Aspect-scaled pre-press settling movement inside the corner (reset on re-arm).
        var settleAnchorX: Float
        var settleAnchorY: Float
        var prePressMaxDisplacement: Float
        var prePressPathLength: Float
        /// Aspect-scaled movement since trusted stage-1 onset.
        var pressAnchorX: Float
        var pressAnchorY: Float
        var pressMaxDisplacement: Float
        var pressPathLength: Float
        var canTap: Bool
        var canHold: Bool
        var canClick: Bool
        var canForceClick: Bool
        var everPhysicalPress: Bool
        /// Set after any press cycle completes so an isolated late stage 2 cannot fire without a fresh stage 1.
        var requiresStage1ForNextForce: Bool
        var pressState: PressCycleState
    }

    private struct PendingTwoFingerStart {
        let contactID: Int32
        let startTimestamp: TimeInterval
        var lastTimestamp: TimeInterval
    }

    private struct TwoFingerForceSession {
        let sessionID: UInt64
        let bridgeGeneration: UInt64
        let contactIDs: Set<Int32>
        var startPositions: [Int32: (x: Float, y: Float)]
        var latestPositions: [Int32: (x: Float, y: Float)]
        let pairStartUptime: TimeInterval
        var startCentroid: (x: Float, y: Float)
        var latestCentroid: (x: Float, y: Float)
        var lastTimestamp: TimeInterval
        var maxCentroidDisplacement: Float
        var maxFingerDisplacement: Float
        var deviceSupportsForce: Bool
        var prePressForce: Float
        var latestPairForce: Float
        var sawSecondaryDown: Bool
        var everPhysicalPress: Bool
        var requiresStage1ForNextForce: Bool
        var pressState: PressCycleState
    }

    private enum Phase {
        case idle
        case singleCornerCandidate(SingleCornerSession)
        /// First contact landed outside a 1-finger corner while 2-finger Force Click is active;
        /// waits within `twoFingerSimultaneityWindow` for a second contact to join.
        case singlePendingTwoFinger(PendingTwoFingerStart)
        /// Two stable contacts landed simultaneously; listens for correlated hardware stage 2
        /// or calibrated secondary-route hardware force crossing.
        case twoFingerForceCandidate(TwoFingerForceSession)
        /// Terminal discrete action (e.g. stationary Hold) already fired in this touch session; ignore until all fingers lift.
        case consumed
        /// Session disqualified; stay rejected until all fingers lift or a fresh session starts.
        case rejected
    }

    var capabilities: DiscreteGestureCapabilities
    var configuration: DiscreteGestureConfiguration

    private var phase: Phase = .idle
    private var lastConsumedStart: TimeInterval?
    private var nextSessionID: UInt64 = 0
    private var nextPressCycleID: UInt64 = 0
    private var currentBridgeGeneration: UInt64 = 1
    private var latestSessionStart: TimeInterval = -.infinity
    private var lastUnassociatedPress: TimeInterval = -.infinity
    private var loggedStaleInput = false
    private var lastInputUptime: TimeInterval = -.infinity

    // Only these phases are irreversible until all-up. In particular, a
    // leading singleton can still become a two-finger Force Click candidate.
    var finishedSessionStart: TimeInterval? {
        switch phase {
        case .rejected, .consumed: return latestSessionStart
        default: return nil
        }
    }

    init(capabilities: DiscreteGestureCapabilities = DiscreteGestureCapabilities(),
         configuration: DiscreteGestureConfiguration = DiscreteGestureConfiguration()) {
        self.capabilities = capabilities
        self.configuration = configuration
    }

    /// Clears all state and advances the accepted bridge generation.
    func reset(newBridgeGeneration: UInt64) {
        lastConsumedStart = nil
        currentBridgeGeneration = newBridgeGeneration
        latestSessionStart = -.infinity
        lastInputUptime = -.infinity
        lastUnassociatedPress = -.infinity
        phase = .idle
    }

    private func reject(_ reason: String) {
        if case .rejected = phase { return }
        AppLogger.diagnostic("[Discrete] rejected session=\(latestSessionStart) reason=\(reason)")
        phase = .rejected
    }

    private func consumeSession() {
        lastConsumedStart = latestSessionStart
        phase = .consumed
    }

    /// A delayed repeat from a low-finger press cannot become a legacy press
    /// merely because another finger landed before its monitor ran.
    func allowsLegacyPress(for frame: ContactFrameSnapshot?) -> Bool {
        // With low-finger rules enabled, a miss may be an evicted sample or
        // an older session. The current finger count cannot identify that press.
        guard let frame else { return !capabilities.isActive }
        return frame.bridgeGeneration == currentBridgeGeneration && frame.rawActiveCount >= 3
            && frame.sessionStartUptime != lastConsumedStart && frame.sessionStartUptime >= latestSessionStart
    }

    /// A press observed below the C floor can disqualify a later pair. It
    /// cannot itself trigger an action without a correlated raw frame.
    func noteUnassociatedPress(at uptime: TimeInterval) {
        if uptime.isFinite { lastUnassociatedPress = max(lastUnassociatedPress, uptime) }
    }

    /// Processes a raw multitouch snapshot.
    ///
    /// - Parameters:
    ///   - frame: Safe snapshot copied from the multitouch callback.
    ///   - externalOwnerActive: `true` when TrackPoint or Edge Controls currently owns
    ///     the touch session and discrete gestures must yield.
    ///   - reserveTap: `true` when TrackPoint reserves the first tap (e.g. `doubleTapHold`).
    ///   - reserveHold: `true` when TrackPoint reserves stationary hold.
    func ingest(frame: ContactFrameSnapshot,
                externalOwnerActive: Bool = false,
                reserveTap: Bool = false,
                reserveHold: Bool = false) -> DiscreteRecognitionResult {
        var result = DiscreteRecognitionResult()

        guard frame.bridgeGeneration == currentBridgeGeneration, capabilities.isActive,
              frame.sessionStartUptime.isFinite, frame.sessionStartUptime >= latestSessionStart else {
            return result
        }

        // Only a real all-up at the sensor can advance `sessionStartUptime`. A late lift
        // from an older contact (including a reused finger ID) cannot end a newer session.
        if frame.sessionStartUptime > latestSessionStart {
            if case .singleCornerCandidate = phase { result.cancelHold = true }
            latestSessionStart = frame.sessionStartUptime
            if pressTimeout != nil { result.cancelPressTimeout = true }
            loggedStaleInput = false
            lastInputUptime = frame.sessionStartUptime
            phase = .idle
        } else if case .idle = phase {
            return result // Already saw this session's terminal.
        }

        guard frame.timestamp.isFinite, frame.hostUptime.isFinite, frame.hostUptime >= frame.sessionStartUptime,
              !externalOwnerActive else {
            if pressTimeout != nil {
                result.cancelPressTimeout = true
            }
            if frame.rawActiveCount == 0 { phase = .idle } else { reject(externalOwnerActive ? "external owner committed" : "invalid frame clock") }
            result.cancelHold = true
            return result
        }

        switch phase {
        case .idle:
            guard frame.rawActiveCount > 0 else { return result }

            if frame.rawActiveCount == 2, frame.contacts.count == 2 {
                startTwoFingerSession(frame: frame)
                return result
            }

            // Multi-finger start (>2) or truncated frame disqualifies this session until all lift.
            guard frame.rawActiveCount == 1, frame.contacts.count == 1 else {
                reject("unsupported count or incomplete sample")
                return result
            }

            let contact = frame.contacts[0]
            if let maxSize = configuration.maxSingleFingerCornerSize, contact.size > maxSize {
                reject("initial contact size")
                return result
            }

            let validCoords = (0...1).contains(contact.x) && (0...1).contains(contact.y)
            let corner: TrackpadZone? = validCoords ? TrackpadZone.at(
                cx: contact.x, cy: contact.y, margin: configuration.singleFingerCornerMargin
            ).flatMap { TrackpadZone.cornerCases.contains($0) ? $0 : nil } : nil

            AppLogger.diagnostic("[Discrete] landing zone=\(corner?.rawValue ?? "outside") reserveTap=\(reserveTap) reserveHold=\(reserveHold)")
            if let corner {
                let canTap = !reserveTap && capabilities.tapZones.contains(corner)
                let canHold = !reserveHold && capabilities.holdZones.contains(corner)
                let canClick = capabilities.clickZones.contains(corner)
                let canForceClick = capabilities.forceClickZones.contains(corner)

                if canTap || canHold || canClick || canForceClick {
                    nextSessionID &+= 1
                    let session = SingleCornerSession(
                        sessionID: nextSessionID,
                        bridgeGeneration: frame.bridgeGeneration,
                        contactID: contact.id,
                        corner: corner,
                        startTime: frame.timestamp,
                        lastTimestamp: frame.timestamp,
                        startX: contact.x,
                        startY: contact.y,
                        lastX: contact.x,
                        lastY: contact.y,
                        maxDisplacement: 0,
                        totalPathLength: 0,
                        settleAnchorX: contact.x,
                        settleAnchorY: contact.y,
                        prePressMaxDisplacement: 0,
                        prePressPathLength: 0,
                        pressAnchorX: contact.x,
                        pressAnchorY: contact.y,
                        pressMaxDisplacement: 0,
                        pressPathLength: 0,
                        canTap: canTap,
                        canHold: canHold,
                        canClick: canClick,
                        canForceClick: canForceClick,
                        everPhysicalPress: false,
                        requiresStage1ForNextForce: false,
                        pressState: .ready
                    )
                    phase = .singleCornerCandidate(session)
                    if canHold {
                        result.scheduleHold = DiscreteHoldSchedule(
                            sessionID: session.sessionID,
                            bridgeGeneration: session.bridgeGeneration,
                            sessionStartUptime: frame.sessionStartUptime,
                            contactID: contact.id,
                            deadlineUptime: frame.sessionStartUptime + configuration.holdDuration
                        )
                    }
                    return result
                }
            }

            // Not a configured 1-finger corner; if 2-finger Force Click is enabled and no press
            // has already occurred on this lone finger, wait briefly for a second contact to join.
            if capabilities.needsTwoFingers, validCoords {
                phase = .singlePendingTwoFinger(PendingTwoFingerStart(
                    contactID: contact.id,
                    startTimestamp: frame.timestamp,
                    lastTimestamp: frame.timestamp
                ))
            } else {
                reject("no eligible corner rule")
            }
            return result

        case .singlePendingTwoFinger(var pending):
            if frame.rawActiveCount == 0 {
                phase = .idle
                return result
            }
            if frame.timestamp < pending.lastTimestamp {
                reject("sensor timestamp regressed")
                return result
            }
            if frame.rawActiveCount == 1, frame.contacts.count == 1 {
                let contact = frame.contacts[0]
                guard contact.id == pending.contactID,
                      (0...1).contains(contact.x), (0...1).contains(contact.y),
                      (frame.timestamp - pending.startTimestamp) <= configuration.twoFingerSimultaneityWindow else {
                    reject("leading finger changed or pair landing timed out")
                    return result
                }
                pending.lastTimestamp = frame.timestamp
                phase = .singlePendingTwoFinger(pending)
                return result
            }
            if frame.rawActiveCount == 2, frame.contacts.count == 2 {
                let dtDevice = frame.timestamp - pending.startTimestamp
                guard dtDevice >= 0, dtDevice <= configuration.twoFingerSimultaneityWindow,
                      frame.contacts.contains(where: { $0.id == pending.contactID }) else {
                    reject("late or replaced second landing")
                    return result
                }
                startTwoFingerSession(frame: frame)
                return result
            }
            reject("unexpected count before pair")
            return result

        case .singleCornerCandidate(var session):
            if reserveTap { session.canTap = false }
            if reserveHold && session.canHold {
                session.canHold = false
                result.cancelHold = true
            }
            if frame.timestamp < session.lastTimestamp {
                if session.pressState.isPressed { result.cancelPressTimeout = true }
                if frame.rawActiveCount == 0 { phase = .idle } else { reject("sensor timestamp regressed") }
                result.cancelHold = true
                return result
            }

            // Terminal frame: all contacts lifted.
            if frame.rawActiveCount == 0 {
                phase = .idle
                result.cancelHold = true
                if case .pressed(_, let pressedAt, _, _, _) = session.pressState {
                    result.cancelPressTimeout = true
                    if session.canClick,
                       frame.contacts.isEmpty,
                       frame.hostUptime >= pressedAt, frame.hostUptime >= lastInputUptime,
                       frame.hostUptime < pressedAt + configuration.clickMaxPressDuration,
                       session.pressMaxDisplacement <= configuration.clickMaxDisplacement,
                       session.pressPathLength <= configuration.clickMaxPathLength {
                        lastConsumedStart = latestSessionStart
                        result.trigger = .click(fingers: 1, zone: session.corner)
                    }
                    return result
                }
                if session.everPhysicalPress { return result }
                let dt = frame.timestamp - session.startTime
                if session.canTap,
                   frame.contacts.isEmpty,
                   dt >= 0,
                   dt <= configuration.tapMaxDuration,
                   session.maxDisplacement <= configuration.tapMaxDisplacement,
                   session.totalPathLength <= configuration.tapMaxPathLength {
                    result.trigger = .tap(fingers: 1, zone: session.corner)
                }
                return result
            }

            // Second finger joined an unpressed 1-finger candidate within the simultaneity window:
            // cancel 1-finger candidate and promote to 2-finger Force Click if configured.
            if frame.rawActiveCount == 2, frame.contacts.count == 2,
               capabilities.needsTwoFingers, !session.everPhysicalPress, !session.pressState.isActive {
                result.cancelHold = true
                let dtDevice = frame.timestamp - session.startTime
                if dtDevice >= 0, dtDevice <= configuration.twoFingerSimultaneityWindow,
                   frame.contacts.contains(where: { $0.id == session.contactID }) {
                    startTwoFingerSession(frame: frame)
                } else {
                    reject("late or replaced second landing")
                }
                return result
            }

            // Any other finger count change or truncation cancels the candidate immediately.
            guard frame.rawActiveCount == 1, frame.contacts.count == 1 else {
                if session.pressState.isPressed { result.cancelPressTimeout = true }
                reject("single contact count changed")
                result.cancelHold = true
                return result
            }

            let contact = frame.contacts[0]

            // Contact identifier must stay identical throughout the session.
            guard contact.id == session.contactID, (0...1).contains(contact.x), (0...1).contains(contact.y) else {
                if session.pressState.isPressed { result.cancelPressTimeout = true }
                reject("single contact ID or coordinates changed")
                result.cancelHold = true
                return result
            }

            session.lastTimestamp = frame.timestamp

            if let maxSize = configuration.maxSingleFingerCornerSize, contact.size > maxSize {
                if session.pressState.isPressed { result.cancelPressTimeout = true }
                reject("contact size")
                result.cancelHold = true
                return result
            }

            let dxStep = contact.x - session.lastX
            let dyStep = contact.y - session.lastY
            let stepDist = hypot(dxStep, dyStep)
            session.totalPathLength += stepDist
            let netDist = hypot(contact.x - session.startX, contact.y - session.startY)
            session.maxDisplacement = max(session.maxDisplacement, netDist)

            let scaledStep = scaledDistance(dx: dxStep, dy: dyStep)
            session.lastX = contact.x
            session.lastY = contact.y

            guard Self.isInsideCornerWithHysteresis(
                x: contact.x,
                y: contact.y,
                corner: session.corner,
                margin: configuration.singleFingerCornerMargin,
                hysteresis: configuration.cornerZoneHysteresis
            ) else {
                if session.pressState.isPressed { result.cancelPressTimeout = true }
                reject("left corner")
                result.cancelHold = true
                return result
            }

            var lastDisqualificationReason: String?

            if session.canHold,
               (session.maxDisplacement > configuration.holdMaxDisplacement ||
                session.totalPathLength > configuration.holdMaxPathLength) {
                session.canHold = false
                result.cancelHold = true
                lastDisqualificationReason = String(
                    format: "hold movement exceeded limit (disp=%.4f/%.4f path=%.4f/%.4f)",
                    session.maxDisplacement, configuration.holdMaxDisplacement,
                    session.totalPathLength, configuration.holdMaxPathLength
                )
            }

            let elapsed = frame.timestamp - session.startTime
            if session.canTap,
               (session.maxDisplacement > configuration.tapMaxDisplacement ||
                session.totalPathLength > configuration.tapMaxPathLength ||
                elapsed > configuration.tapMaxDuration) {
                session.canTap = false
                lastDisqualificationReason = elapsed > configuration.tapMaxDuration
                    ? String(format: "tap duration exceeded (%.3fs/%.3fs)", elapsed, configuration.tapMaxDuration)
                    : String(format: "tap movement exceeded limit (disp=%.4f/%.4f path=%.4f/%.4f)",
                             session.maxDisplacement, configuration.tapMaxDisplacement,
                             session.totalPathLength, configuration.tapMaxPathLength)
            }

            if session.canClick || session.canForceClick {
                if case .ready = session.pressState {
                    session.prePressPathLength += scaledStep
                    let settleNet = scaledDistance(dx: contact.x - session.settleAnchorX, dy: contact.y - session.settleAnchorY)
                    session.prePressMaxDisplacement = max(session.prePressMaxDisplacement, settleNet)
                    if session.prePressMaxDisplacement > configuration.prePressClickMaxDisplacement ||
                       session.prePressPathLength > configuration.prePressClickMaxPathLength {
                        session.canClick = false
                        session.canForceClick = false
                        lastDisqualificationReason = String(
                            format: "pre-press settle movement exceeded limit (disp=%.4f/%.4f path=%.4f/%.4f)",
                            session.prePressMaxDisplacement, configuration.prePressClickMaxDisplacement,
                            session.prePressPathLength, configuration.prePressClickMaxPathLength
                        )
                    }
                } else {
                    session.pressPathLength += scaledStep
                    let pressNet = scaledDistance(dx: contact.x - session.pressAnchorX, dy: contact.y - session.pressAnchorY)
                    session.pressMaxDisplacement = max(session.pressMaxDisplacement, pressNet)
                    if session.pressMaxDisplacement > configuration.clickMaxDisplacement ||
                       session.pressPathLength > configuration.clickMaxPathLength {
                        session.canClick = false
                        session.canForceClick = false
                        if session.pressState.isPressed { result.cancelPressTimeout = true }
                        lastDisqualificationReason = String(
                            format: "active-press movement exceeded limit (disp=%.4f/%.4f path=%.4f/%.4f)",
                            session.pressMaxDisplacement, configuration.clickMaxDisplacement,
                            session.pressPathLength, configuration.clickMaxPathLength
                        )
                    }
                }
            }

            if !session.canTap && !session.canHold && !session.canClick && !session.canForceClick {
                if session.pressState.isPressed { result.cancelPressTimeout = true }
                reject(lastDisqualificationReason ?? "reservation disqualified all actions")
                result.cancelHold = true
                return result
            }

            phase = .singleCornerCandidate(session)
            return result

        case .twoFingerForceCandidate(var session):
            if frame.rawActiveCount == 0 {
                result.cancelPressTimeout = session.pressState.isPressed
                phase = .idle
                return result
            }
            if frame.timestamp < session.lastTimestamp {
                result.cancelPressTimeout = session.pressState.isPressed
                reject("pair timestamp regressed")
                return result
            }
            guard frame.rawActiveCount == 2, frame.contacts.count == 2 else {
                result.cancelPressTimeout = session.pressState.isPressed
                reject("pair contact count changed")
                return result
            }
            let c0 = frame.contacts[0]
            let c1 = frame.contacts[1]
            guard c0.id != c1.id,
                  (0...1).contains(c0.x), (0...1).contains(c0.y),
                  (0...1).contains(c1.x), (0...1).contains(c1.y),
                  session.contactIDs.contains(c0.id),
                  session.contactIDs.contains(c1.id) else {
                result.cancelPressTimeout = session.pressState.isPressed
                reject("pair IDs or coordinates changed")
                return result
            }

            session.lastTimestamp = frame.timestamp

            let cx = (c0.x + c1.x) * 0.5
            let cy = (c0.y + c1.y) * 0.5
            session.latestCentroid = (x: cx, y: cy)
            session.latestPositions = [c0.id: (x: c0.x, y: c0.y), c1.id: (x: c1.x, y: c1.y)]
            let centroidDist = hypot(cx - session.startCentroid.x, cy - session.startCentroid.y)
            session.maxCentroidDisplacement = max(session.maxCentroidDisplacement, centroidDist)

            for contact in frame.contacts {
                if let start = session.startPositions[contact.id] {
                    let dist = hypot(contact.x - start.x, contact.y - start.y)
                    session.maxFingerDisplacement = max(session.maxFingerDisplacement, dist)
                }
            }

            if session.maxCentroidDisplacement > configuration.twoFingerForceMaxCentroidDisplacement ||
               session.maxFingerDisplacement > configuration.twoFingerForceMaxFingerDisplacement {
                result.cancelPressTimeout = session.pressState.isPressed
                reject("pair movement exceeded limit")
                return result
            }

            let pairForce: Float = frame.deviceSupportsForce
                ? (max(0, c0.pressure) + max(0, c1.pressure))
                : 0
            session.deviceSupportsForce = frame.deviceSupportsForce
            session.latestPairForce = pairForce
            if case .ready = session.pressState {
                session.prePressForce = pairForce
            } else if case .pressed(let cycleID, let pressedAt, secondary: true, var baselineForce, var highForceFrames) = session.pressState,
                      frame.deviceSupportsForce,
                      frame.hostUptime >= pressedAt,
                      frame.hostUptime < pressedAt + configuration.twoFingerForceMaxPressDuration {
                if baselineForce <= 0 && pairForce > 0 && pairForce < configuration.twoFingerSecondaryForceThreshold {
                    baselineForce = pairForce
                }
                let threshold = max(configuration.twoFingerSecondaryForceThreshold,
                                    baselineForce + configuration.twoFingerSecondaryForceMinDelta)
                if pairForce >= threshold {
                    highForceFrames += 1
                } else {
                    highForceFrames = 0
                }
                let requiredSamples = max(1, configuration.twoFingerSecondaryForceStabilitySamples)
                if highForceFrames >= requiredSamples {
                    result.cancelPressTimeout = true
                    session.requiresStage1ForNextForce = true
                    lastConsumedStart = latestSessionStart
                    session.pressState = .deepAwaitingRelease(cycleID: cycleID, pressedAtUptime: pressedAt)
                    let zone = matchedTwoFingerForceZone(cx: cx, cy: cy)
                    result.claimsPhysicalPress = zone != nil
                    if let zone {
                        AppLogger.diagnostic(String(
                            format: "[Discrete] 2F secondary force crossing pairForce=%.1f baseline=%.1f threshold=%.1f zone=%@",
                            pairForce, baselineForce, threshold, zone.rawValue
                        ))
                        result.trigger = .forceClick(fingers: 2, zone: zone, cx: cx, cy: cy)
                        result.forceSource = .hardwareForceThreshold
                    } else {
                        AppLogger.diagnostic(String(
                            format: "[Discrete] 2F secondary force crossing outside bound pair zone pairForce=%.1f",
                            pairForce
                        ))
                    }
                } else {
                    session.pressState = .pressed(
                        cycleID: cycleID,
                        pressedAtUptime: pressedAt,
                        secondary: true,
                        baselineForce: baselineForce,
                        highForceFrames: highForceFrames
                    )
                }
            }

            phase = .twoFingerForceCandidate(session)
            return result

        case .consumed, .rejected:
            if frame.rawActiveCount == 0 {
                phase = .idle
            }
            return result
        }
    }

    /// An external owner can commit from its own timer between raw frames.
    @discardableResult
    func cancelCandidate(reason: String = "external owner committed") -> DiscreteRecognitionResult {
        var result = DiscreteRecognitionResult()
        switch phase {
        case .singleCornerCandidate(let session):
            result.cancelHold = true
            if session.pressState.isPressed { result.cancelPressTimeout = true }
            reject(reason)
        case .singlePendingTwoFinger, .twoFingerForceCandidate:
            result.cancelPressTimeout = pressTimeout != nil
            reject(reason)
        case .idle, .consumed, .rejected:
            break
        }
        return result
    }

    /// Notes an observed physical secondary button down (e.g. macOS 2-finger rightDown).
    /// Alone it never starts a press cycle (blocking Tap-to-Click and external mice); it pairs
    /// with a verified trackpad stage 1 pressure event to arm the calibrated 2-finger force route.
    @discardableResult
    func noteSecondaryDown(bridgeGeneration: UInt64,
                           sessionStartUptime: TimeInterval,
                           eventUptime: TimeInterval,
                           observedFrame: ContactFrameSnapshot? = nil,
                           externalOwnerActive: Bool = false) -> DiscreteRecognitionResult {
        guard acceptsInput(bridgeGeneration, sessionStartUptime, eventUptime) else { return .init() }
        if externalOwnerActive { return cancelCandidate() }
        guard case .twoFingerForceCandidate(var session) = phase else { return .init() }
        guard eventUptime >= session.pairStartUptime else { return .init() }
        session.sawSecondaryDown = true
        if case .pressed(let cycleID, let pressedAt, secondary: false, _, let highFrames) = session.pressState {
            let baseline = resolvedBaselineForce(for: session, observedFrame: observedFrame)
            session.pressState = .pressed(
                cycleID: cycleID,
                pressedAtUptime: pressedAt,
                secondary: true,
                baselineForce: baseline,
                highForceFrames: highFrames
            )
        }
        phase = .twoFingerForceCandidate(session)
        return .init()
    }

    /// Processes a verified hardware pressure event (`NSEvent.type == .pressure`, stage 0 / 1 / 2+).
    ///
    /// - Stage 1 transitions an eligible ready candidate into `.pressed` (permanently cancelling
    ///   Tap / Hold for the touch session) and re-anchors active-press drag thresholds.
    /// - Stage >= 2 fires Force Click one-shot per press cycle and transitions into
    ///   `.deepAwaitingRelease` so `2 -> 1 -> 2` bounces or release never re-trigger or fall back to Click.
    /// - Stage 0 resolves a pending shallow press (emitting Click for eligible 1-finger corner
    ///   presses) and re-arms the press cycle while the finger(s) remain stationary in-zone.
    @discardableResult
    func notePressure(stage: Int,
                      secondary: Bool = false,
                      bridgeGeneration: UInt64,
                      sessionStartUptime: TimeInterval,
                      eventUptime: TimeInterval,
                      observedFrame: ContactFrameSnapshot? = nil,
                      externalOwnerActive: Bool = false) -> DiscreteRecognitionResult {
        guard acceptsInput(bridgeGeneration, sessionStartUptime, eventUptime), stage >= 0 else { return .init() }
        if externalOwnerActive { return cancelCandidate() }
        if stage == 0 { return releasePress(at: eventUptime, isStage0: true, secondary: nil) }
        if let deadline = pressTimeout?.deadlineUptime, eventUptime >= deadline { return cancelCandidate(reason: "press deadline elapsed") }
        var result = DiscreteRecognitionResult()
        switch phase {
        case .singleCornerCandidate(var session):
            switch session.pressState {
            case .deepAwaitingRelease:
                // Ignore 2 -> 1 -> 2 bounce or repeated stage 1/2 until stage 0 release.
                return result
            case .pressed(let cycleID, let pressedAt, _, _, _):
                if stage == 1 { return result } // Repeat stage 1 must not move ordering watermark.
                lastInputUptime = eventUptime
                result.claimsPhysicalPress = session.canClick || session.canForceClick
                result.cancelHold = true
                result.cancelPressTimeout = true
                session.everPhysicalPress = true
                session.requiresStage1ForNextForce = true
                session.canTap = false
                session.canHold = false
                lastConsumedStart = latestSessionStart
                session.pressState = .deepAwaitingRelease(cycleID: cycleID, pressedAtUptime: pressedAt)
                if session.canForceClick {
                    let pos = observedContactPosition(for: session.contactID, in: observedFrame) ?? (session.lastX, session.lastY)
                    result.trigger = .forceClick(fingers: 1, zone: session.corner, cx: pos.x, cy: pos.y)
                    result.forceSource = .nativeStage2
                }
                phase = .singleCornerCandidate(session)
            case .ready:
                if stage >= 2 {
                    // Reject isolated late stage 2 immediately after a prior release without a fresh stage 1.
                    guard !session.requiresStage1ForNextForce else { return result }
                    guard session.canClick || session.canForceClick else {
                        reject("physical pressure cancelled light gesture")
                        result.cancelHold = true
                        return result
                    }
                    lastInputUptime = eventUptime
                    result.claimsPhysicalPress = true
                    result.pressOnset = true
                    result.cancelHold = true
                    session.everPhysicalPress = true
                    session.requiresStage1ForNextForce = true
                    session.canTap = false
                    session.canHold = false
                    lastConsumedStart = latestSessionStart
                    nextPressCycleID &+= 1
                    session.pressState = .deepAwaitingRelease(cycleID: nextPressCycleID, pressedAtUptime: eventUptime)
                    if session.canForceClick {
                        let pos = observedContactPosition(for: session.contactID, in: observedFrame) ?? (session.lastX, session.lastY)
                        result.trigger = .forceClick(fingers: 1, zone: session.corner, cx: pos.x, cy: pos.y)
                        result.forceSource = .nativeStage2
                    }
                    phase = .singleCornerCandidate(session)
                } else if session.canClick || session.canForceClick {
                    lastInputUptime = eventUptime
                    result.claimsPhysicalPress = true
                    result.pressOnset = true
                    result.cancelHold = true
                    session.everPhysicalPress = true
                    session.canTap = false
                    session.canHold = false
                    // Re-anchor drag displacement at press onset using the event-correlated sample,
                    // while accounting for any motion already ingested since that sample.
                    let anchor = observedContactPosition(for: session.contactID, in: observedFrame) ?? (session.lastX, session.lastY)
                    session.pressAnchorX = anchor.x
                    session.pressAnchorY = anchor.y
                    let postAnchorDist = scaledDistance(dx: session.lastX - anchor.x, dy: session.lastY - anchor.y)
                    session.pressMaxDisplacement = postAnchorDist
                    session.pressPathLength = postAnchorDist
                    if postAnchorDist > configuration.clickMaxDisplacement {
                        reject(String(format: "active-press movement already exceeded at onset (disp=%.4f/%.4f)",
                                      postAnchorDist, configuration.clickMaxDisplacement))
                        return result
                    }
                    nextPressCycleID &+= 1
                    session.pressState = .pressed(
                        cycleID: nextPressCycleID,
                        pressedAtUptime: eventUptime,
                        secondary: secondary,
                        baselineForce: 0,
                        highForceFrames: 0
                    )
                    phase = .singleCornerCandidate(session)
                    result.schedulePressTimeout = pressTimeout
                } else {
                    reject("physical pressure cancelled light gesture")
                    result.cancelHold = true
                }
            }
        case .singlePendingTwoFinger:
            reject("pressure preceded second finger")
        case .twoFingerForceCandidate(var session):
            // Pressure recorded before the second landing cannot establish a
            // two-contact press, even if its AppKit delivery was delayed.
            guard eventUptime >= session.pairStartUptime else { return cancelCandidate(reason: "pressure before pair landing") }
            switch session.pressState {
            case .deepAwaitingRelease:
                // Ignore 2 -> 1 -> 2 bounce or repeated stage 1/2 until stage 0 release.
                return result
            case .pressed(let cycleID, let pressedAt, let currentSecondary, _, let highForceFrames):
                if stage == 1 {
                    if secondary && !currentSecondary {
                        let baseline = resolvedBaselineForce(for: session, observedFrame: observedFrame)
                        session.pressState = .pressed(
                            cycleID: cycleID,
                            pressedAtUptime: pressedAt,
                            secondary: true,
                            baselineForce: baseline,
                            highForceFrames: highForceFrames
                        )
                        phase = .twoFingerForceCandidate(session)
                    }
                    return result
                }
                lastInputUptime = eventUptime
                result.cancelPressTimeout = true
                session.everPhysicalPress = true
                session.requiresStage1ForNextForce = true
                lastConsumedStart = latestSessionStart
                session.pressState = .deepAwaitingRelease(cycleID: cycleID, pressedAtUptime: pressedAt)
                phase = .twoFingerForceCandidate(session)
                emitNativeTwoFingerForce(for: session, bridgeGeneration: bridgeGeneration,
                                         sessionStartUptime: sessionStartUptime, observedFrame: observedFrame, into: &result)
            case .ready:
                if stage >= 2 {
                    guard !session.requiresStage1ForNextForce else { return result }
                    lastInputUptime = eventUptime
                    session.everPhysicalPress = true
                    session.requiresStage1ForNextForce = true
                    lastConsumedStart = latestSessionStart
                    nextPressCycleID &+= 1
                    session.pressState = .deepAwaitingRelease(cycleID: nextPressCycleID, pressedAtUptime: eventUptime)
                    phase = .twoFingerForceCandidate(session)
                    result.pressOnset = matchedTwoFingerForceZone(cx: session.latestCentroid.x, cy: session.latestCentroid.y) != nil
                    emitNativeTwoFingerForce(for: session, bridgeGeneration: bridgeGeneration,
                                             sessionStartUptime: sessionStartUptime, observedFrame: observedFrame, into: &result)
                } else {
                    lastInputUptime = eventUptime
                    let matchedZone = matchedTwoFingerForceZone(cx: session.latestCentroid.x, cy: session.latestCentroid.y)
                    result.claimsPhysicalPress = matchedZone != nil
                    result.pressOnset = matchedZone != nil
                    session.everPhysicalPress = true
                    let isSecondary = secondary || session.sawSecondaryDown
                    let baseline = isSecondary ? resolvedBaselineForce(for: session, observedFrame: observedFrame) : 0
                    nextPressCycleID &+= 1
                    session.pressState = .pressed(
                        cycleID: nextPressCycleID,
                        pressedAtUptime: eventUptime,
                        secondary: isSecondary,
                        baselineForce: baseline,
                        highForceFrames: 0
                    )
                    phase = .twoFingerForceCandidate(session)
                    result.schedulePressTimeout = pressTimeout
                }
            }
        case .idle, .consumed, .rejected:
            break
        }
        return result
    }

    func noteMouseUp(secondary: Bool = false, bridgeGeneration: UInt64, sessionStartUptime: TimeInterval,
                     eventUptime: TimeInterval, externalOwnerActive: Bool = false) -> DiscreteRecognitionResult {
        guard acceptsInput(bridgeGeneration, sessionStartUptime, eventUptime) else { return .init() }
        if externalOwnerActive { return cancelCandidate() }
        return releasePress(at: eventUptime, isStage0: false, secondary: secondary)
    }

    func cancelInput(bridgeGeneration: UInt64, sessionStartUptime: TimeInterval,
                     eventUptime: TimeInterval) -> DiscreteRecognitionResult {
        guard bridgeGeneration == currentBridgeGeneration, sessionStartUptime == latestSessionStart,
              eventUptime.isFinite, eventUptime >= latestSessionStart else { return .init() }
        return cancelCandidate(reason: "pointer dragged")
    }

    private func acceptsInput(_ generation: UInt64, _ start: TimeInterval, _ uptime: TimeInterval) -> Bool {
        let accepted = capabilities.isActive && generation == currentBridgeGeneration && start == latestSessionStart
            && uptime.isFinite && uptime >= start && uptime >= lastInputUptime
        if !accepted && !loggedStaleInput {
            loggedStaleInput = true
            AppLogger.diagnostic("[Discrete] stale input g=\(generation)/\(currentBridgeGeneration) session=\(start)/\(latestSessionStart) event=\(uptime) last=\(lastInputUptime)")
        }
        return accepted
    }

    private func releasePress(at uptime: TimeInterval, isStage0: Bool, secondary: Bool?) -> DiscreteRecognitionResult {
        var result = DiscreteRecognitionResult()
        switch phase {
        case .singleCornerCandidate(var session):
            switch session.pressState {
            case .ready:
                return result
            case .pressed(_, let pressedAt, let pressSecondary, _, _):
                if let secondary, secondary != pressSecondary { return result }
                lastInputUptime = uptime
                result.cancelPressTimeout = true
                if session.canClick, uptime < pressedAt + configuration.clickMaxPressDuration {
                    lastConsumedStart = latestSessionStart
                    result.trigger = .click(fingers: 1, zone: session.corner)
                }
                rearmSingleCorner(&session)
                phase = .singleCornerCandidate(session)
            case .deepAwaitingRelease:
                // Only stage 0 closes a deep press cycle cleanly; leftUp alone can arrive
                // before a delayed stage-1 descent tail on some paths.
                guard isStage0 else { return result }
                lastInputUptime = uptime
                rearmSingleCorner(&session)
                phase = .singleCornerCandidate(session)
            }
        case .twoFingerForceCandidate(var session):
            switch session.pressState {
            case .ready:
                if secondary == true {
                    session.sawSecondaryDown = false
                    phase = .twoFingerForceCandidate(session)
                }
                return result
            case .pressed(_, _, let pressSecondary, _, _):
                if let secondary, secondary != pressSecondary { return result }
                lastInputUptime = uptime
                result.cancelPressTimeout = true
                rearmTwoFinger(&session)
                phase = .twoFingerForceCandidate(session)
            case .deepAwaitingRelease:
                guard isStage0 else { return result }
                lastInputUptime = uptime
                rearmTwoFinger(&session)
                phase = .twoFingerForceCandidate(session)
            }
        default:
            break
        }
        return result
    }

    private func rearmSingleCorner(_ session: inout SingleCornerSession) {
        session.pressState = .ready
        session.requiresStage1ForNextForce = true
        session.canTap = false
        session.canHold = false
        session.settleAnchorX = session.lastX
        session.settleAnchorY = session.lastY
        session.prePressMaxDisplacement = 0
        session.prePressPathLength = 0
        session.pressAnchorX = session.lastX
        session.pressAnchorY = session.lastY
        session.pressMaxDisplacement = 0
        session.pressPathLength = 0
    }

    private func rearmTwoFinger(_ session: inout TwoFingerForceSession) {
        session.pressState = .ready
        session.requiresStage1ForNextForce = true
        session.sawSecondaryDown = false
        session.startCentroid = session.latestCentroid
        session.startPositions = session.latestPositions
        session.maxCentroidDisplacement = 0
        session.maxFingerDisplacement = 0
        session.prePressForce = session.latestPairForce
    }

    private func emitNativeTwoFingerForce(for session: TwoFingerForceSession,
                                          bridgeGeneration: UInt64,
                                          sessionStartUptime: TimeInterval,
                                          observedFrame: ContactFrameSnapshot?,
                                          into result: inout DiscreteRecognitionResult) {
        let cx: Float, cy: Float
        if let frame = observedFrame {
            guard frame.bridgeGeneration == bridgeGeneration, frame.sessionStartUptime == sessionStartUptime,
                  frame.rawActiveCount == 2, frame.contacts.count == 2,
                  Set(frame.contacts.map(\.id)) == session.contactIDs else { return }
            cx = (frame.contacts[0].x + frame.contacts[1].x) * 0.5
            cy = (frame.contacts[0].y + frame.contacts[1].y) * 0.5
        } else {
            (cx, cy) = session.latestCentroid
        }
        let zone = matchedTwoFingerForceZone(cx: cx, cy: cy)
        result.claimsPhysicalPress = zone != nil
        if let zone {
            result.trigger = .forceClick(fingers: 2, zone: zone, cx: cx, cy: cy)
            result.forceSource = .nativeStage2
        } else {
            AppLogger.diagnostic("[Discrete] stage 2 outside bound pair zone")
        }
    }

    private func resolvedBaselineForce(for session: TwoFingerForceSession, observedFrame: ContactFrameSnapshot?) -> Float {
        let observedPairForce: Float
        if let frame = observedFrame,
           frame.deviceSupportsForce,
           frame.rawActiveCount == 2,
           frame.contacts.count == 2,
           Set(frame.contacts.map(\.id)) == session.contactIDs {
            observedPairForce = max(0, frame.contacts[0].pressure) + max(0, frame.contacts[1].pressure)
        } else {
            observedPairForce = session.latestPairForce
        }
        // Cap fast-slam onset force by the resting pre-press force (with a floor of 260) so a rapid
        // press cannot artificially raise its own baseline, while heavy resting fingers still require +minDelta.
        return min(observedPairForce, max(session.prePressForce, 260.0))
    }

    private func observedContactPosition(for contactID: Int32, in frame: ContactFrameSnapshot?) -> (x: Float, y: Float)? {
        guard let contact = frame?.contacts.first(where: { $0.id == contactID }),
              (0...1).contains(contact.x), (0...1).contains(contact.y) else { return nil }
        return (contact.x, contact.y)
    }

    private func scaledDistance(dx: Float, dy: Float) -> Float {
        hypot(dx, dy * configuration.verticalScale)
    }

    private var pressTimeout: DiscretePressTimeoutSchedule? {
        switch phase {
        case .singleCornerCandidate(let session):
            guard case .pressed(let cycleID, let pressedAt, _, _, _) = session.pressState else { return nil }
            return DiscretePressTimeoutSchedule(sessionID: session.sessionID, cycleID: cycleID,
                                               bridgeGeneration: currentBridgeGeneration,
                                               sessionStartUptime: latestSessionStart,
                                               deadlineUptime: pressedAt + configuration.clickMaxPressDuration)
        case .twoFingerForceCandidate(let session):
            guard case .pressed(let cycleID, let pressedAt, _, _, _) = session.pressState else { return nil }
            return DiscretePressTimeoutSchedule(sessionID: session.sessionID, cycleID: cycleID,
                                               bridgeGeneration: currentBridgeGeneration,
                                               sessionStartUptime: latestSessionStart,
                                               deadlineUptime: pressedAt + configuration.twoFingerForceMaxPressDuration)
        default:
            return nil
        }
    }

    /// Evaluates a scheduled stationary Hold timer.
    func evaluateHoldTimer(sessionID: UInt64,
                           bridgeGeneration: UInt64,
                           now: TimeInterval,
                           externalOwnerActive: Bool = false) -> DiscreteGestureTrigger? {
        guard capabilities.isActive else { return nil }
        guard case .singleCornerCandidate(let session) = phase else { return nil }
        guard session.sessionID == sessionID,
              session.bridgeGeneration == bridgeGeneration,
              session.bridgeGeneration == currentBridgeGeneration else {
            return nil
        }
        guard session.canHold, !session.everPhysicalPress, !session.pressState.isActive else { return nil }
        guard !externalOwnerActive else {
            reject("hold owned by another feature")
            return nil
        }
        guard now.isFinite, now >= latestSessionStart + configuration.holdDuration else { return nil }
        guard session.maxDisplacement <= configuration.holdMaxDisplacement,
              session.totalPathLength <= configuration.holdMaxPathLength else {
            reject("hold movement exceeded limit")
            return nil
        }

        consumeSession()
        return .tapHold(fingers: 1, zone: session.corner)
    }

    /// Evaluates a scheduled pending-press timeout so a long button-hold or missed release
    /// never leaves stale pending state or triggers a late Click.
    @discardableResult
    func evaluatePressTimeout(sessionID: UInt64,
                              cycleID: UInt64? = nil,
                              bridgeGeneration: UInt64,
                              now: TimeInterval) -> Bool {
        guard let timeout = pressTimeout, sessionID == timeout.sessionID,
              (cycleID == nil || cycleID == timeout.cycleID),
              bridgeGeneration == timeout.bridgeGeneration, now.isFinite, now >= timeout.deadlineUptime else {
            return false
        }
        reject("press timeout")
        return true
    }

    // MARK: - Private helpers

    private func startTwoFingerSession(frame: ContactFrameSnapshot) {
        let hostGap = frame.hostUptime - frame.sessionStartUptime
        guard capabilities.needsTwoFingers, !(frame.sessionStartUptime..<frame.hostUptime).contains(lastUnassociatedPress),
              (0...configuration.twoFingerSimultaneityWindow).contains(frame.landingInterval),
              (0...configuration.twoFingerSimultaneityWindow).contains(hostGap) else {
            reject("pair disabled, prior singleton press or late landing")
            return
        }
        let c0 = frame.contacts[0]
        let c1 = frame.contacts[1]
        guard c0.id != c1.id,
              (0...1).contains(c0.x), (0...1).contains(c0.y),
              (0...1).contains(c1.x), (0...1).contains(c1.y) else {
            reject("invalid pair IDs or coordinates")
            return
        }

        let cx = (c0.x + c1.x) * 0.5
        let cy = (c0.y + c1.y) * 0.5
        nextSessionID &+= 1
        let positions: [Int32: (x: Float, y: Float)] = [
            c0.id: (x: c0.x, y: c0.y),
            c1.id: (x: c1.x, y: c1.y),
        ]
        let initialForce: Float = frame.deviceSupportsForce ? (max(0, c0.pressure) + max(0, c1.pressure)) : 0
        let session = TwoFingerForceSession(
            sessionID: nextSessionID,
            bridgeGeneration: frame.bridgeGeneration,
            contactIDs: [c0.id, c1.id],
            startPositions: positions,
            latestPositions: positions,
            pairStartUptime: frame.hostUptime,
            startCentroid: (x: cx, y: cy),
            latestCentroid: (x: cx, y: cy),
            lastTimestamp: frame.timestamp,
            maxCentroidDisplacement: 0,
            maxFingerDisplacement: 0,
            deviceSupportsForce: frame.deviceSupportsForce,
            prePressForce: initialForce,
            latestPairForce: initialForce,
            sawSecondaryDown: false,
            everPhysicalPress: false,
            requiresStage1ForNextForce: false,
            pressState: .ready
        )
        phase = .twoFingerForceCandidate(session)
        AppLogger.diagnostic("[Discrete] pair ready session=\(latestSessionStart) landingGap=\(frame.landingInterval) zone=\(matchedTwoFingerForceZone(cx: cx, cy: cy)?.rawValue ?? "unbound")")
    }

    private func matchedTwoFingerForceZone(cx: Float, cy: Float) -> TrackpadZone? {
        if let exact = TrackpadZone.at(cx: cx, cy: cy, margin: configuration.forceClickMargin),
           capabilities.twoFingerForceZones.contains(exact) {
            return exact
        }
        if capabilities.twoFingerForceZones.contains(.any) {
            return .any
        }
        return nil
    }

    // MARK: - Geometry helpers

    private static func isInsideCornerWithHysteresis(
        x: Float,
        y: Float,
        corner: TrackpadZone,
        margin: EdgeMargin,
        hysteresis: Float
    ) -> Bool {
        let h = max(0, hysteresis)
        switch corner {
        case .topLeft:
            return x <= margin.left + h && y >= (1 - margin.top) - h
        case .topRight:
            return x >= (1 - margin.right) - h && y >= (1 - margin.top) - h
        case .bottomLeft:
            return x <= margin.left + h && y <= margin.bottom + h
        case .bottomRight:
            return x >= (1 - margin.right) - h && y <= margin.bottom + h
        default:
            return false
        }
    }
}
