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
    let sessionSequence: UInt64
    let leadingContactMoved: Bool
    let rawActiveCount: Int
    let contacts: [ContactSnapshot]
    let deviceSupportsForce: Bool
    /// True only when the active trackpad matches the calibrated built-in Apple Force Touch
    /// hardware pressure profile. Unknown/external trackpads stay on native-stage-only Force Click.
    let secondaryForceProfileSupported: Bool

    init(bridgeGeneration: UInt64,
         timestamp: TimeInterval,
         sessionStartUptime: TimeInterval,
         hostUptime: TimeInterval,
         landingInterval: TimeInterval,
         rawActiveCount: Int,
         contacts: [ContactSnapshot],
         sessionSequence: UInt64 = 0, leadingContactMoved: Bool = false,
         deviceSupportsForce: Bool = false,
         secondaryForceProfileSupported: Bool? = nil) {
        self.bridgeGeneration = bridgeGeneration
        self.timestamp = timestamp
        self.sessionStartUptime = sessionStartUptime
        self.hostUptime = hostUptime
        self.landingInterval = landingInterval
        self.sessionSequence = sessionSequence
        self.leadingContactMoved = leadingContactMoved
        self.rawActiveCount = rawActiveCount
        self.contacts = contacts
        self.deviceSupportsForce = deviceSupportsForce
        self.secondaryForceProfileSupported = secondaryForceProfileSupported ?? deviceSupportsForce
    }
}

// ─────────────────────────────────────────────
// MARK: - Recognizer contracts
// ─────────────────────────────────────────────

/// Active rule capabilities queried by `DiscreteGestureRecognizer`.
/// Covers Stage 1 (1-finger corner Tap/Hold), Stage 2 (1-finger corner Click/Force Click
/// and 2-finger Force Click), and Stage 3 (2-finger & 3-finger Pinch/Spread).
struct DiscreteGestureCapabilities: Equatable {
    var tapZones: Set<TrackpadZone> = []
    var holdZones: Set<TrackpadZone> = []
    var clickZones: Set<TrackpadZone> = []
    var forceClickZones: Set<TrackpadZone> = []
    var twoFingerForceZones: Set<TrackpadZone> = []
    var twoFingerPinch: Bool = false
    var twoFingerSpread: Bool = false
    var threeFingerPinch: Bool = false
    var threeFingerSpread: Bool = false

    var drawings: [Int: Set<StrokePattern>] = [:]
    var chords: [Int: Set<GestureDirection>] = [:]

    var needsOneFinger: Bool {
        !tapZones.isEmpty || !holdZones.isEmpty || !clickZones.isEmpty || !forceClickZones.isEmpty
    }
    var needsTwoFingerPinch: Bool { twoFingerPinch || twoFingerSpread }
    var needsTwoFingers: Bool { !twoFingerForceZones.isEmpty || needsTwoFingerPinch }
    var needsThreeFingerPinch: Bool { threeFingerPinch || threeFingerSpread }
    var isActive: Bool { needsOneFinger || needsTwoFingers || needsThreeFingerPinch || !chords.isEmpty || !drawings.isEmpty }
    var observesPressActions: Bool { !drawings.isEmpty || !clickZones.isEmpty || !forceClickZones.isEmpty || !twoFingerForceZones.isEmpty }
    /// Keep listen-only pressure observation active whenever any discrete rule is active so
    /// physical presses (`stage >= 1`) cancel armed 2F/3F pinch/spread sessions even in pinch-only configs.
    var observesPressureInput: Bool { isActive }

    var minimumRequiredFingers: Int? {
        var floor = needsOneFinger ? 1 : needsTwoFingers ? 2 : needsThreeFingerPinch ? 3 : nil
        if let n = drawings.keys.min() { floor = min(floor ?? n, n) }
        for (count, directions) in chords {
            let tip = directions.contains(.tipTapLeft) || directions.contains(.tipTapRight)
            let required = tip ? count - 1 : count
            floor = min(floor ?? required, required)
        }
        return floor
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
    var holdMaxDisplacement: Float = GLDT_CHORD_MAX_DISPLACEMENT
    /// Maximum cumulative path length (normalized) for a stationary 1-finger Hold.
    var holdMaxPathLength: Float = GLDT_CHORD_MAX_PATH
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
    /// Maximum centroid displacement (aspect-scaled pad-width units) allowed during a 2-finger Force Click session.
    var twoFingerForceMaxCentroidDisplacement: Float = 0.04
    /// Maximum per-finger displacement (aspect-scaled pad-width units) allowed during a 2-finger Force Click session.
    var twoFingerForceMaxFingerDisplacement: Float = 0.05
    /// Provisional built-in Apple Force Touch 2-contact hardware force sum threshold (device units)
    /// for secondary-route 2-finger Force Click. Only applied when `secondaryForceProfileSupported` is true;
    /// unknown/external trackpads stay on native-stage-only Force Click.
    var twoFingerSecondaryForceThreshold: Float = 550.0
    /// Minimum additional force above stage-1 press baseline required to distinguish intentional Force Click from firm right-click.
    var twoFingerSecondaryForceMinDelta: Float = 220.0
    /// Consecutive distinct above-threshold sensor frames required before triggering secondary-route 2-finger Force Click.
    var twoFingerSecondaryForceStabilitySamples: Int = 2
    /// Maximum cross-stream arrival gap (seconds) to pair `rightMouseDown` with an `.unknown` stage-1 pressure event.
    var secondaryRoutePairingWindow: TimeInterval = 0.08
    /// Sanity upper bounds on provisional built-in Apple Force Touch unit scale; readings beyond
    /// these indicate an incompatible unit scale and defer to native-stage-only recognition.
    var twoFingerSecondaryForceMaxBaseline: Float = 2500.0
    var twoFingerSecondaryForceMaxSanity: Float = 5000.0
    /// Maximum landing time gap (seconds) for staggered 3-finger pinch/spread starts.
    var threeFingerSimultaneityWindow: TimeInterval = 0.18
    /// Minimum baseline mean radius (pad-width units) required for pinch/spread.
    var minPinchInitialRadius: Float = 0.015
    /// Minimum relative log-scale magnitude (`abs(log(r / r0))`) for pinch/spread (~0.20 => 0.82x pinch / 1.22x spread).
    var pinchLogScaleThreshold: Float = 0.20
    /// Minimum absolute mean radius change (pad-width units) to prevent noise on tightly clustered fingers.
    var minPinchRadialDelta: Float = 0.018
    /// Maximum centroid translation (pad-width units) allowed during a pinch/spread gesture.
    var maxPinchCentroidDisplacement: Float = 0.09
    /// Minimum ratio of radial change to centroid movement (`abs(r - r0) / centroidMove`) to reject swipes/scrolls.
    var pinchRadialToCentroidRatio: Float = 0.65
    /// Minimum per-finger radial projection (pad-width units) along the intended pinch/spread direction.
    var pinchMinFingerRadialMove: Float = 0.004
    /// For 2-finger pinch/spread, minimum ratio of smaller-moving finger to larger-moving finger radial travel.
    var pinchTwoFingerMinRatio: Float = 0.15
    /// Maximum opposite radial movement (pad-width units) allowed on any finger before disqualifying.
    var pinchMaxOpposingFingerRadial: Float = 0.012
    /// Number of consecutive above-threshold frames agreeing on direction before firing pinch/spread.
    var pinchStabilityFrames: Int = 3
    /// Minimum elapsed device duration (seconds) before committing pinch/spread.
    var pinchMinDuration: TimeInterval = 0.02
    /// Maximum elapsed device duration (seconds) for a pinch/spread candidate before expiring.
    var pinchMaxDuration: TimeInterval = 1.8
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
    case drawing(fingers: Int, pattern: StrokePattern)
    case chord(fingers: Int, direction: GestureDirection)
    case pinch(fingers: Int)
    case spread(fingers: Int)
}

struct DiscreteHoldSchedule: Equatable {
    let sessionID: UInt64
    let bridgeGeneration: UInt64
    let sessionStartUptime: TimeInterval
    let contactID: Int32
    let deadlineUptime: TimeInterval
    var secondContactID: Int32? = nil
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
        case pressed(cycleID: UInt64,
                     pressedAtUptime: TimeInterval,
                     behavior: DiscretePressureBehavior,
                     secondaryConfirmed: Bool,
                     baselineForce: Float,
                     peakForce: Float,
                     highForceFrames: Int)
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
        let verticalScale: Float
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

    private struct PendingThreeFingerStart {
        let contactIDs: Set<Int32>
        let startTimestamp: TimeInterval
        let verticalScale: Float
        let startPositions: [Int32: (x: Float, y: Float)]
        let startCentroid: (x: Float, y: Float)
        var maxCentroidDisplacement: Float
        var maxFingerDisplacement: Float
        var lastTimestamp: TimeInterval
    }

    enum PinchDirection: Equatable {
        case pinch
        case spread
    }

    struct PinchTracker {
        let fingers: Int
        let verticalScale: Float
        let startTimestamp: TimeInterval
        var lastSampleTimestamp: TimeInterval
        let startPositions: [Int32: (x: Float, y: Float)] // aspect-scaled physical positions
        let startCentroid: (x: Float, y: Float)
        let initialRadius: Float
        var allowPinch: Bool
        var allowSpread: Bool
        var candidateDirection: PinchDirection?
        var consistentFrames: Int
    }

    private struct ThreeFingerPinchSession {
        let sessionID: UInt64
        let bridgeGeneration: UInt64
        let contactIDs: Set<Int32>
        var lastTimestamp: TimeInterval
        var tracker: PinchTracker
    }

    private struct TwoFingerForceSession {
        let sessionID: UInt64
        let bridgeGeneration: UInt64
        let contactIDs: Set<Int32>
        let firstDownTimestamp: TimeInterval
        let verticalScale: Float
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
        var secondaryDownUptime: TimeInterval?
        var lastSecondaryUpUptime: TimeInterval
        var lastCompletedCycleReleaseUptime: TimeInterval
        var everPhysicalPress: Bool
        var requiresStage1ForNextForce: Bool
        var canForceClick: Bool
        var pinchTracker: PinchTracker?
        var pressState: PressCycleState
    }

    private enum Phase {
        case idle
        case singleCornerCandidate(SingleCornerSession)
        /// First contact landed outside a 1-finger corner while 2/3-finger discrete rules are active;
        /// waits within the simultaneity window for additional contacts to join.
        case singlePendingTwoFinger(PendingTwoFingerStart)
        /// Two contacts landed while only 3-finger pinch/spread is active; waits briefly for a 3rd contact.
        case twoPendingThreeFinger(PendingThreeFingerStart)
        /// Two stable contacts landed simultaneously; tracks 2-finger Force Click and/or 2-finger Pinch/Spread
        /// (and can promote to 3-finger Pinch/Spread if a 3rd contact joins before movement/press).
        case twoFingerForceCandidate(TwoFingerForceSession)
        /// Three stable contacts landed simultaneously; tracks 3-finger Pinch/Spread with swipe arbitration.
        case threeFingerPinchCandidate(ThreeFingerPinchSession)
        /// Terminal discrete action (e.g. stationary Hold or Pinch/Spread) already fired in this touch session; ignore until all fingers lift.
        case consumed
        /// Session disqualified; stay rejected until all fingers lift or a fresh session starts.
        case rejected
    }

    var capabilities: DiscreteGestureCapabilities
    var configuration: DiscreteGestureConfiguration

    private var stroke = StrokeRecognizer()
    private(set) var chord = ChordGestureRecognizer()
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
        if !capabilities.drawings.isEmpty && !stroke.finished { return nil }
        if !capabilities.chords.isEmpty && !chord.finished { return nil }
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
        stroke = StrokeRecognizer()
        chord = ChordGestureRecognizer()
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
        stroke.cancel()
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
                reserveHold: Bool = false,
                legacySwipeClaimed: Bool = false,
                zoomRetouch: Bool = false,
                edgeReserved: Bool = false,
                canCommitTrigger: ((DiscreteGestureTrigger) -> Bool)? = nil) -> DiscreteRecognitionResult {
        guard frame.bridgeGeneration == currentBridgeGeneration, frame.sessionStartUptime >= latestSessionStart else { return .init() }
        var result = ingestLegacy(frame: frame, externalOwnerActive: externalOwnerActive, reserveTap: reserveTap,
                                  reserveHold: reserveHold, legacySwipeClaimed: legacySwipeClaimed || zoomRetouch,
                                  canCommitTrigger: canCommitTrigger)
        guard !capabilities.chords.isEmpty || !capabilities.drawings.isEmpty else { return result }
        let blocked = externalOwnerActive || legacySwipeClaimed || result.trigger != nil
            || lastUnassociatedPress >= frame.sessionStartUptime
        if !capabilities.chords.isEmpty, let candidate = chord.ingest(frame, rules: capabilities.chords, geometry: self, blocked: blocked,
                                        reserveHold: reserveHold, zoomRetouch: zoomRetouch, result: &result),
           canCommitTrigger?(candidate) != false {
            chord.commit(candidate)
            consumeSession()
            result.cancelHold = true
            result.cancelPressTimeout = true
            result.trigger = candidate
        }
        if !capabilities.drawings.isEmpty,
           let candidate = stroke.ingest(frame, rules: capabilities.drawings, scale: configuration.verticalScale,
                                         blocked: blocked || zoomRetouch || edgeReserved || result.trigger != nil ||
                                             lastConsumedStart == frame.sessionStartUptime,
                                         canCommit: canCommitTrigger) {
            chord.cancel()
            consumeSession()
            result.cancelHold = true
            result.cancelPressTimeout = true
            result.trigger = candidate
        }
        return result
    }

    private func ingestLegacy(frame: ContactFrameSnapshot,
                              externalOwnerActive: Bool,
                              reserveTap: Bool,
                              reserveHold: Bool,
                              legacySwipeClaimed: Bool,
                              canCommitTrigger: ((DiscreteGestureTrigger) -> Bool)?) -> DiscreteRecognitionResult {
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

            if frame.rawActiveCount == 3, frame.contacts.count == 3 {
                if capabilities.needsThreeFingerPinch && !legacySwipeClaimed {
                    startThreeFingerPinchSession(frame: frame)
                } else {
                    reject(legacySwipeClaimed ? "legacy swipe claimed 3-finger session" : "3-finger discrete rules disabled")
                }
                return result
            }

            if frame.rawActiveCount == 2, frame.contacts.count == 2 {
                if capabilities.needsTwoFingers {
                    startTwoFingerSession(
                        frame: frame,
                        fallbackToPendingThreeFinger: capabilities.needsThreeFingerPinch && !legacySwipeClaimed,
                        sessionOriginTimestamp: nil
                    )
                } else if capabilities.needsThreeFingerPinch && !legacySwipeClaimed {
                    startPendingThreeFinger(frame: frame)
                } else {
                    reject("2-finger discrete rules disabled")
                }
                return result
            }

            // Multi-finger start (>3) or truncated frame disqualifies this session until all lift.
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
                        verticalScale: configuration.verticalScale,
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

            // Not a configured 1-finger corner; if 2- or 3-finger discrete rules are enabled,
            // wait briefly for additional contacts to join.
            if (capabilities.needsTwoFingers || capabilities.needsThreeFingerPinch), validCoords {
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
            let maxWait = capabilities.needsThreeFingerPinch
                ? max(configuration.twoFingerSimultaneityWindow, configuration.threeFingerSimultaneityWindow)
                : configuration.twoFingerSimultaneityWindow
            if frame.rawActiveCount == 1, frame.contacts.count == 1 {
                let contact = frame.contacts[0]
                guard contact.id == pending.contactID,
                      (0...1).contains(contact.x), (0...1).contains(contact.y),
                      (frame.timestamp - pending.startTimestamp) <= maxWait else {
                    reject("leading finger changed or pair landing timed out")
                    return result
                }
                pending.lastTimestamp = frame.timestamp
                phase = .singlePendingTwoFinger(pending)
                return result
            }
            if frame.rawActiveCount == 2, frame.contacts.count == 2 {
                let dtDevice = frame.timestamp - pending.startTimestamp
                guard dtDevice >= 0, dtDevice <= maxWait,
                      frame.contacts.contains(where: { $0.id == pending.contactID }) else {
                    reject("late or replaced second landing")
                    return result
                }
                if capabilities.needsTwoFingers, dtDevice <= configuration.twoFingerSimultaneityWindow {
                    startTwoFingerSession(
                        frame: frame,
                        fallbackToPendingThreeFinger: capabilities.needsThreeFingerPinch && !legacySwipeClaimed,
                        sessionOriginTimestamp: pending.startTimestamp
                    )
                } else if capabilities.needsThreeFingerPinch && !legacySwipeClaimed {
                    startPendingThreeFinger(frame: frame, startTimestamp: pending.startTimestamp)
                } else {
                    reject("late or replaced second landing")
                }
                return result
            }
            if frame.rawActiveCount == 3, frame.contacts.count == 3,
               capabilities.needsThreeFingerPinch, !legacySwipeClaimed {
                let dtDevice = frame.timestamp - pending.startTimestamp
                guard dtDevice >= 0, dtDevice <= configuration.threeFingerSimultaneityWindow,
                      frame.contacts.contains(where: { $0.id == pending.contactID }) else {
                    reject("late or replaced third landing")
                    return result
                }
                startThreeFingerPinchSession(frame: frame)
                return result
            }
            reject("unexpected count before pair")
            return result

        case .twoPendingThreeFinger(var pending):
            if frame.rawActiveCount == 0 {
                phase = .idle
                return result
            }
            if legacySwipeClaimed {
                reject("legacy swipe claimed 3-finger session")
                return result
            }
            if frame.timestamp < pending.lastTimestamp {
                reject("sensor timestamp regressed")
                return result
            }
            if frame.rawActiveCount == 2, frame.contacts.count == 2 {
                let c0 = frame.contacts[0]
                let c1 = frame.contacts[1]
                let ids = Set([c0.id, c1.id])
                guard ids == pending.contactIDs,
                      (0...1).contains(c0.x), (0...1).contains(c0.y),
                      (0...1).contains(c1.x), (0...1).contains(c1.y),
                      (frame.timestamp - pending.startTimestamp) <= configuration.threeFingerSimultaneityWindow else {
                    reject("pair changed or third landing timed out")
                    return result
                }
                let cx = (c0.x + c1.x) * 0.5
                let cy = (c0.y + c1.y) * 0.5
                let centroidDist = scaledDistance(
                    dx: cx - pending.startCentroid.x,
                    dy: cy - pending.startCentroid.y,
                    verticalScale: pending.verticalScale
                )
                pending.maxCentroidDisplacement = max(pending.maxCentroidDisplacement, centroidDist)
                for contact in frame.contacts {
                    if let start = pending.startPositions[contact.id] {
                        let dist = scaledDistance(
                            dx: contact.x - start.x,
                            dy: contact.y - start.y,
                            verticalScale: pending.verticalScale
                        )
                        pending.maxFingerDisplacement = max(pending.maxFingerDisplacement, dist)
                    }
                }
                pending.lastTimestamp = frame.timestamp
                phase = .twoPendingThreeFinger(pending)
                return result
            }
            if frame.rawActiveCount == 3, frame.contacts.count == 3 {
                let dtDevice = frame.timestamp - pending.startTimestamp
                let ids = Set(frame.contacts.map(\.id))
                guard dtDevice >= 0, dtDevice <= configuration.threeFingerSimultaneityWindow,
                      pending.contactIDs.isSubset(of: ids),
                      !pairExceededPromotionMotion(
                        frameContacts: frame.contacts,
                        pairIDs: pending.contactIDs,
                        startPositions: pending.startPositions,
                        startCentroid: pending.startCentroid,
                        verticalScale: pending.verticalScale,
                        priorMaxCentroid: pending.maxCentroidDisplacement,
                        priorMaxFinger: pending.maxFingerDisplacement
                      ) else {
                    reject("late, moved or replaced third landing")
                    return result
                }
                startThreeFingerPinchSession(frame: frame)
                return result
            }
            reject("unexpected count waiting for third finger")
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
                if case .pressed(_, let pressedAt, _, _, _, _, _) = session.pressState {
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

            // Additional finger(s) joined an unpressed 1-finger candidate within the simultaneity window:
            // cancel 1-finger candidate and promote to 2-finger or 3-finger discrete session if configured.
            if frame.rawActiveCount == 2, frame.contacts.count == 2,
               (capabilities.needsTwoFingers || capabilities.needsThreeFingerPinch),
               !session.everPhysicalPress, !session.pressState.isActive {
                result.cancelHold = true
                let dtDevice = frame.timestamp - session.startTime
                if capabilities.needsTwoFingers, dtDevice >= 0, dtDevice <= configuration.twoFingerSimultaneityWindow,
                   frame.contacts.contains(where: { $0.id == session.contactID }) {
                    startTwoFingerSession(
                        frame: frame,
                        fallbackToPendingThreeFinger: capabilities.needsThreeFingerPinch && !legacySwipeClaimed,
                        sessionOriginTimestamp: session.startTime
                    )
                } else if capabilities.needsThreeFingerPinch && !legacySwipeClaimed,
                          dtDevice >= 0, dtDevice <= configuration.threeFingerSimultaneityWindow,
                          frame.contacts.contains(where: { $0.id == session.contactID }) {
                    startPendingThreeFinger(frame: frame, startTimestamp: session.startTime)
                } else {
                    reject("late or replaced second landing")
                }
                return result
            }
            if frame.rawActiveCount == 3, frame.contacts.count == 3,
               capabilities.needsThreeFingerPinch, !legacySwipeClaimed,
               !session.everPhysicalPress, !session.pressState.isActive {
                result.cancelHold = true
                let dtDevice = frame.timestamp - session.startTime
                if dtDevice >= 0, dtDevice <= configuration.threeFingerSimultaneityWindow,
                   frame.contacts.contains(where: { $0.id == session.contactID }) {
                    startThreeFingerPinchSession(frame: frame)
                } else {
                    reject("late or replaced third landing")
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

            let scaledStep = scaledDistance(dx: dxStep, dy: dyStep, verticalScale: session.verticalScale)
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
                    let settleNet = scaledDistance(dx: contact.x - session.settleAnchorX,
                                                   dy: contact.y - session.settleAnchorY,
                                                   verticalScale: session.verticalScale)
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
                    let pressNet = scaledDistance(dx: contact.x - session.pressAnchorX,
                                                  dy: contact.y - session.pressAnchorY,
                                                  verticalScale: session.verticalScale)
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
            // Promote staggered 2 -> 3 landing to 3-finger Pinch/Spread if still unpressed and within window.
            if frame.rawActiveCount == 3, frame.contacts.count == 3,
               capabilities.needsThreeFingerPinch, !legacySwipeClaimed,
               !session.everPhysicalPress, !session.pressState.isActive {
                let dtDevice = frame.timestamp - session.firstDownTimestamp
                let ids = Set(frame.contacts.map(\.id))
                if dtDevice >= 0, dtDevice <= configuration.threeFingerSimultaneityWindow,
                   session.contactIDs.isSubset(of: ids),
                   !pairExceededPromotionMotion(
                    frameContacts: frame.contacts,
                    pairIDs: session.contactIDs,
                    startPositions: session.startPositions,
                    startCentroid: session.startCentroid,
                    verticalScale: session.verticalScale,
                    priorMaxCentroid: session.maxCentroidDisplacement,
                    priorMaxFinger: session.maxFingerDisplacement
                   ) {
                    startThreeFingerPinchSession(frame: frame)
                } else {
                    reject("pair contact count changed")
                }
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

            let isNewSample = frame.timestamp > session.lastTimestamp
            session.lastTimestamp = frame.timestamp

            let cx = (c0.x + c1.x) * 0.5
            let cy = (c0.y + c1.y) * 0.5
            session.latestCentroid = (x: cx, y: cy)
            session.latestPositions = [c0.id: (x: c0.x, y: c0.y), c1.id: (x: c1.x, y: c1.y)]
            let centroidDist = scaledDistance(
                dx: cx - session.startCentroid.x,
                dy: cy - session.startCentroid.y,
                verticalScale: session.verticalScale
            )
            session.maxCentroidDisplacement = max(session.maxCentroidDisplacement, centroidDist)

            for contact in frame.contacts {
                if let start = session.startPositions[contact.id] {
                    let dist = scaledDistance(
                        dx: contact.x - start.x,
                        dy: contact.y - start.y,
                        verticalScale: session.verticalScale
                    )
                    session.maxFingerDisplacement = max(session.maxFingerDisplacement, dist)
                }
            }

            if session.canForceClick,
               (session.maxCentroidDisplacement > configuration.twoFingerForceMaxCentroidDisplacement ||
                session.maxFingerDisplacement > configuration.twoFingerForceMaxFingerDisplacement) {
                session.canForceClick = false
                if session.pressState.isPressed { result.cancelPressTimeout = true }
                session.pressState = .ready
            }

            // Evaluate 2-finger Pinch / Spread if active and no physical press has started.
            if var tracker = session.pinchTracker, !session.everPhysicalPress, !session.pressState.isActive {
                switch evaluatePinch(tracker: &tracker, contacts: frame.contacts, timestamp: frame.timestamp) {
                case .triggered(let dir):
                    let proposed: DiscreteGestureTrigger = (dir == .pinch) ? .pinch(fingers: 2) : .spread(fingers: 2)
                    if canCommitTrigger?(proposed) ?? true {
                        if session.pressState.isPressed { result.cancelPressTimeout = true }
                        consumeSession()
                        result.trigger = proposed
                        return result
                    } else {
                        if dir == .pinch { tracker.allowPinch = false } else { tracker.allowSpread = false }
                        tracker.candidateDirection = nil
                        tracker.consistentFrames = 0
                        if tracker.allowPinch || tracker.allowSpread {
                            session.pinchTracker = tracker
                        } else {
                            session.pinchTracker = nil
                            if !session.canForceClick {
                                reject("no matching 2-finger pinch rule in current context")
                                return result
                            }
                        }
                    }
                case .disqualified(let reason):
                    session.pinchTracker = nil
                    if !session.canForceClick {
                        reject(reason)
                        return result
                    }
                case .tracking:
                    session.pinchTracker = tracker
                }
            }

            if !session.canForceClick && session.pinchTracker == nil {
                reject("pair movement exceeded limit")
                return result
            }

            let pairForce: Float = frame.deviceSupportsForce
                ? (max(0, c0.pressure) + max(0, c1.pressure))
                : 0
            session.deviceSupportsForce = frame.deviceSupportsForce
            session.latestPairForce = pairForce
            if session.canForceClick {
                if case .ready = session.pressState {
                    session.prePressForce = pairForce
                } else if case .pressed(let cycleID, let pressedAt, let behavior, let secondaryConfirmed, var baselineForce, var peakForce, var highForceFrames) = session.pressState,
                          frame.deviceSupportsForce,
                          frame.hostUptime >= pressedAt,
                          frame.hostUptime < pressedAt + configuration.twoFingerForceMaxPressDuration {
                    peakForce = max(peakForce, pairForce)
                    let eligibleForHardwareForce =
                        secondaryConfirmed &&
                        frame.secondaryForceProfileSupported &&
                        pairForce <= configuration.twoFingerSecondaryForceMaxSanity &&
                        baselineForce <= configuration.twoFingerSecondaryForceMaxBaseline
                    if eligibleForHardwareForce && isNewSample {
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
                            session.pinchTracker = nil
                            session.requiresStage1ForNextForce = true
                            lastConsumedStart = latestSessionStart
                            session.pressState = .deepAwaitingRelease(cycleID: cycleID, pressedAtUptime: pressedAt)
                            let zone = matchedTwoFingerForceZone(cx: cx, cy: cy)
                            result.claimsPhysicalPress = zone != nil
                            if let zone {
                                AppLogger.diagnostic(String(
                                    format: "[Discrete] 2F secondary force crossing pairForce=%.1f baseline=%.1f threshold=%.1f peak=%.1f zone=%@",
                                    pairForce, baselineForce, threshold, peakForce, zone.rawValue
                                ))
                                result.trigger = .forceClick(fingers: 2, zone: zone, cx: cx, cy: cy)
                                result.forceSource = .hardwareForceThreshold
                            } else {
                                AppLogger.diagnostic(String(
                                    format: "[Discrete] 2F secondary force crossing outside bound pair zone pairForce=%.1f",
                                    pairForce
                                ))
                            }
                            phase = .twoFingerForceCandidate(session)
                            return result
                        }
                    }
                    session.pressState = .pressed(
                        cycleID: cycleID,
                        pressedAtUptime: pressedAt,
                        behavior: behavior,
                        secondaryConfirmed: secondaryConfirmed,
                        baselineForce: baselineForce,
                        peakForce: peakForce,
                        highForceFrames: highForceFrames
                    )
                }
            }

            phase = .twoFingerForceCandidate(session)
            return result

        case .threeFingerPinchCandidate(var session):
            if frame.rawActiveCount == 0 {
                phase = .idle
                return result
            }
            if legacySwipeClaimed {
                reject("legacy swipe locked")
                return result
            }
            if frame.timestamp < session.lastTimestamp {
                reject("3-finger timestamp regressed")
                return result
            }
            guard frame.rawActiveCount == 3, frame.contacts.count == 3 else {
                reject("3-finger contact count changed")
                return result
            }
            let ids = Set(frame.contacts.map(\.id))
            guard ids.count == 3, ids == session.contactIDs,
                  frame.contacts.allSatisfy({ (0...1).contains($0.x) && (0...1).contains($0.y) }) else {
                reject("3-finger IDs or coordinates changed")
                return result
            }
            session.lastTimestamp = frame.timestamp
            switch evaluatePinch(tracker: &session.tracker, contacts: frame.contacts, timestamp: frame.timestamp) {
            case .triggered(let dir):
                let proposed: DiscreteGestureTrigger = (dir == .pinch) ? .pinch(fingers: 3) : .spread(fingers: 3)
                if canCommitTrigger?(proposed) ?? true {
                    consumeSession()
                    result.trigger = proposed
                    return result
                } else {
                    if dir == .pinch { session.tracker.allowPinch = false } else { session.tracker.allowSpread = false }
                    session.tracker.candidateDirection = nil
                    session.tracker.consistentFrames = 0
                    if session.tracker.allowPinch || session.tracker.allowSpread {
                        phase = .threeFingerPinchCandidate(session)
                    } else {
                        reject("no matching 3-finger pinch rule in current context")
                    }
                    return result
                }
            case .disqualified(let reason):
                reject(reason)
                return result
            case .tracking:
                phase = .threeFingerPinchCandidate(session)
                return result
            }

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
        chord.cancel()
        stroke.cancel()
        switch phase {
        case .singleCornerCandidate(let session):
            result.cancelHold = true
            if session.pressState.isPressed { result.cancelPressTimeout = true }
            reject(reason)
        case .singlePendingTwoFinger, .twoPendingThreeFinger, .twoFingerForceCandidate, .threeFingerPinchCandidate:
            result.cancelPressTimeout = pressTimeout != nil
            reject(reason)
        case .idle, .consumed, .rejected:
            break
        }
        return result
    }

    /// Cancels an active 3-finger pinch/spread candidate when the legacy 3-finger swipe engine
    /// locks or fires, guaranteeing mutual exclusion without affecting 1- or 2-finger sessions.
    func cancelThreeFingerPinch(reason: String = "legacy swipe locked") {
        switch phase {
        case .threeFingerPinchCandidate, .twoPendingThreeFinger:
            reject(reason)
        default:
            break
        }
    }

    /// Notes an observed physical secondary button down (e.g. macOS 2-finger rightDown).
    /// Alone it never starts a press cycle (blocking Tap-to-Click and external mice),
    /// requires `associatedPressure == true` (excluding ordinary external mice), and
    /// NEVER upgrades a confirmed `.primary` trackpad press. Supports modest cross-stream
    /// reordering in either order within `secondaryRoutePairingWindow` of an open `.unknown`
    /// cycle while enforcing strict prior-cycle release boundaries (H5).
    @discardableResult
    func noteSecondaryDown(associatedPressure: Bool = true,
                           bridgeGeneration: UInt64,
                           sessionStartUptime: TimeInterval,
                           eventUptime: TimeInterval,
                           observedFrame: ContactFrameSnapshot? = nil,
                           externalOwnerActive: Bool = false) -> DiscreteRecognitionResult {
        guard associatedPressure else { return .init() }
        guard capabilities.isActive,
              bridgeGeneration == currentBridgeGeneration,
              sessionStartUptime == latestSessionStart,
              eventUptime.isFinite,
              eventUptime >= sessionStartUptime else { return .init() }
        chord.cancel()
        stroke.cancel()
        if externalOwnerActive { return cancelCandidate() }
        guard case .twoFingerForceCandidate(var session) = phase else { return .init() }
        let releaseFloor = max(session.lastCompletedCycleReleaseUptime, session.lastSecondaryUpUptime)
        guard eventUptime >= session.pairStartUptime,
              eventUptime > releaseFloor else { return .init() }
        switch session.pressState {
        case .pressed(let cycleID, let pressedAt, behavior: .unknown, secondaryConfirmed: false, var baseline, let peak, let highFrames):
            // Both onset timestamps (`pressedAt` and `eventUptime`) must strictly follow
            // any observed release boundary so a released press can never pair forward (#4).
            guard pressedAt > releaseFloor,
                  abs(eventUptime - pressedAt) <= configuration.secondaryRoutePairingWindow else { return .init() }
            session.secondaryDownUptime = eventUptime
            if baseline <= 0 {
                baseline = resolvedBaselineForce(for: session, observedFrame: observedFrame)
            }
            session.pressState = .pressed(
                cycleID: cycleID,
                pressedAtUptime: pressedAt,
                behavior: .unknown,
                secondaryConfirmed: true,
                baselineForce: baseline,
                peakForce: peak,
                highForceFrames: highFrames
            )
            phase = .twoFingerForceCandidate(session)
            GLDTNoteSecondaryPressOnset(sessionStartUptime)
        case .ready:
            guard eventUptime >= lastInputUptime else { return .init() }
            session.secondaryDownUptime = eventUptime
            phase = .twoFingerForceCandidate(session)
            GLDTNoteSecondaryPressOnset(sessionStartUptime)
        default:
            break
        }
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
                      pressureBehavior: DiscretePressureBehavior = .primary,
                      bridgeGeneration: UInt64,
                      sessionStartUptime: TimeInterval,
                      eventUptime: TimeInterval,
                      observedFrame: ContactFrameSnapshot? = nil,
                      externalOwnerActive: Bool = false) -> DiscreteRecognitionResult {
        guard acceptsInput(bridgeGeneration, sessionStartUptime, eventUptime), stage >= 0 else { return .init() }
        if externalOwnerActive { return cancelCandidate() }
        if stage == 0 { return releasePress(at: eventUptime, isStage0: true, secondary: nil) }
        chord.cancel()
        stroke.cancel()
        if let deadline = pressTimeout?.deadlineUptime, eventUptime >= deadline { return cancelCandidate(reason: "press deadline elapsed") }
        var result = DiscreteRecognitionResult()
        switch phase {
        case .singleCornerCandidate(var session):
            switch session.pressState {
            case .deepAwaitingRelease:
                // Ignore 2 -> 1 -> 2 bounce or repeated stage 1/2 until stage 0 release.
                return result
            case .pressed(let cycleID, let pressedAt, _, _, _, _, _):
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
                    let postAnchorDist = scaledDistance(dx: session.lastX - anchor.x,
                                                        dy: session.lastY - anchor.y,
                                                        verticalScale: session.verticalScale)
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
                        behavior: pressureBehavior,
                        secondaryConfirmed: false,
                        baselineForce: 0,
                        peakForce: 0,
                        highForceFrames: 0
                    )
                    phase = .singleCornerCandidate(session)
                    result.schedulePressTimeout = pressTimeout
                } else {
                    reject("physical pressure cancelled light gesture")
                    result.cancelHold = true
                }
            }
        case .singlePendingTwoFinger, .twoPendingThreeFinger:
            reject("pressure preceded multi-finger landing")
        case .threeFingerPinchCandidate:
            reject("physical pressure cancelled 3-finger pinch")
        case .twoFingerForceCandidate(var session):
            // Pressure recorded before the second landing cannot establish a
            // two-contact press, even if its AppKit delivery was delayed.
            guard eventUptime >= session.pairStartUptime else { return cancelCandidate(reason: "pressure before pair landing") }
            guard session.canForceClick else {
                reject("physical pressure cancelled 2-finger pinch")
                return result
            }
            session.pinchTracker = nil
            switch session.pressState {
            case .deepAwaitingRelease:
                // Ignore 2 -> 1 -> 2 bounce or repeated stage 1/2 until stage 0 release.
                return result
            case .pressed(let cycleID, let pressedAt, let currentBehavior, let secondaryConfirmed, var baseline, let peak, let highForceFrames):
                if stage == 1 {
                    let releaseFloor = max(session.lastCompletedCycleReleaseUptime, session.lastSecondaryUpUptime)
                    if currentBehavior == .unknown,
                       pressureBehavior == .unknown,
                       !secondaryConfirmed,
                       let downAt = session.secondaryDownUptime,
                       pressedAt > releaseFloor,
                       downAt > releaseFloor,
                       abs(pressedAt - downAt) <= configuration.secondaryRoutePairingWindow {
                        if baseline <= 0 {
                            baseline = resolvedBaselineForce(for: session, observedFrame: observedFrame)
                        }
                        session.pressState = .pressed(
                            cycleID: cycleID,
                            pressedAtUptime: pressedAt,
                            behavior: .unknown,
                            secondaryConfirmed: true,
                            baselineForce: baseline,
                            peakForce: peak,
                            highForceFrames: highForceFrames
                        )
                        phase = .twoFingerForceCandidate(session)
                        GLDTNoteSecondaryPressOnset(sessionStartUptime)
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
                    let releaseFloor = max(session.lastCompletedCycleReleaseUptime, session.lastSecondaryUpUptime)
                    // An `.unknown` stage-1 pressure timestamped at or before an observed secondary
                    // release belongs to that already-released press and must never start a new cycle (#4).
                    if pressureBehavior == .unknown && eventUptime <= releaseFloor {
                        return result
                    }
                    lastInputUptime = eventUptime
                    let matchedZone = matchedTwoFingerForceZone(cx: session.latestCentroid.x, cy: session.latestCentroid.y)
                    result.claimsPhysicalPress = matchedZone != nil
                    result.pressOnset = matchedZone != nil
                    session.everPhysicalPress = true
                    // Require BOTH `.unknown` pressure behavior AND an associated `rightDown`
                    // (both strictly after `releaseFloor`) within `secondaryRoutePairingWindow`.
                    let confirmedSecondary = (pressureBehavior == .unknown) && (session.secondaryDownUptime.map {
                        $0 > releaseFloor && abs(eventUptime - $0) <= configuration.secondaryRoutePairingWindow
                    } ?? false)
                    let baseline = (pressureBehavior == .unknown)
                        ? resolvedBaselineForce(for: session, observedFrame: observedFrame)
                        : 0
                    nextPressCycleID &+= 1
                    session.pressState = .pressed(
                        cycleID: nextPressCycleID,
                        pressedAtUptime: eventUptime,
                        behavior: pressureBehavior,
                        secondaryConfirmed: confirmedSecondary,
                        baselineForce: baseline,
                        peakForce: session.latestPairForce,
                        highForceFrames: 0
                    )
                    phase = .twoFingerForceCandidate(session)
                    if confirmedSecondary {
                        GLDTNoteSecondaryPressOnset(sessionStartUptime)
                    }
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
            case .pressed(_, let pressedAt, let pressBehavior, _, _, _, _):
                if let secondary, secondary != (pressBehavior == .unknown) { return result }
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
                    session.secondaryDownUptime = nil
                    session.lastSecondaryUpUptime = max(session.lastSecondaryUpUptime, uptime)
                    phase = .twoFingerForceCandidate(session)
                }
                return result
            case .pressed(_, _, let pressBehavior, let secondaryConfirmed, let baseline, let peak, _):
                if let secondary {
                    if pressBehavior == .unknown {
                        // A secondary right-up ALWAYS closes an `.unknown` press cycle — even if
                        // the delayed `rightDown` has not yet arrived — so a late `rightDown`
                        // can never authorize a Force Click after release (H5).
                        guard secondary == true else { return result }
                    } else {
                        // Confirmed primary press ignores unrelated external-mouse right-up.
                        guard secondary == false else { return result }
                    }
                }
                if pressBehavior == .unknown {
                    AppLogger.diagnostic(String(
                        format: "[Discrete] 2F secondary cycle release confirmed=%@ baseline=%.1f peak=%.1f",
                        secondaryConfirmed ? "true" : "false", baseline, peak
                    ))
                }
                lastInputUptime = uptime
                result.cancelPressTimeout = true
                if secondary == true {
                    session.lastSecondaryUpUptime = max(session.lastSecondaryUpUptime, uptime)
                }
                rearmTwoFinger(&session, releasedAt: uptime)
                phase = .twoFingerForceCandidate(session)
            case .deepAwaitingRelease:
                if secondary == true {
                    session.lastSecondaryUpUptime = max(session.lastSecondaryUpUptime, uptime)
                    phase = .twoFingerForceCandidate(session)
                }
                guard isStage0 else { return result }
                lastInputUptime = uptime
                rearmTwoFinger(&session, releasedAt: uptime)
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

    private func rearmTwoFinger(_ session: inout TwoFingerForceSession, releasedAt: TimeInterval) {
        session.pressState = .ready
        session.requiresStage1ForNextForce = true
        session.secondaryDownUptime = nil
        session.lastCompletedCycleReleaseUptime = max(session.lastCompletedCycleReleaseUptime, releasedAt)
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
            AppLogger.diagnostic(String(
                format: "[Discrete] 2F native stage 2 onset pairForce=%.1f prePressForce=%.1f zone=%@",
                session.latestPairForce, session.prePressForce, zone.rawValue
            ))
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

    private func scaledDistance(dx: Float, dy: Float, verticalScale: Float? = nil) -> Float {
        hypot(dx, dy * (verticalScale ?? configuration.verticalScale))
    }

    /// Evaluates whether the retained pair exceeded 2->3 promotion movement bounds,
    /// including their positions on the incoming 3-finger landing frame itself (M4).
    private func pairExceededPromotionMotion(frameContacts: [ContactSnapshot],
                                             pairIDs: Set<Int32>,
                                             startPositions: [Int32: (x: Float, y: Float)],
                                             startCentroid: (x: Float, y: Float),
                                             verticalScale: Float,
                                             priorMaxCentroid: Float,
                                             priorMaxFinger: Float) -> Bool {
        let retained = frameContacts.filter { pairIDs.contains($0.id) }
        guard retained.count == 2 else { return true }
        guard retained.allSatisfy({ (0...1).contains($0.x) && (0...1).contains($0.y) }) else { return true }
        let cx = (retained[0].x + retained[1].x) * 0.5
        let cy = (retained[0].y + retained[1].y) * 0.5
        let currentCentroidDist = scaledDistance(
            dx: cx - startCentroid.x,
            dy: cy - startCentroid.y,
            verticalScale: verticalScale
        )
        let maxCentroid = max(priorMaxCentroid, currentCentroidDist)
        var maxFinger = priorMaxFinger
        for c in retained {
            guard let start = startPositions[c.id] else { return true }
            let d = scaledDistance(dx: c.x - start.x, dy: c.y - start.y, verticalScale: verticalScale)
            maxFinger = max(maxFinger, d)
        }
        return maxCentroid > 0.03 || maxFinger > 0.04
    }

    private var pressTimeout: DiscretePressTimeoutSchedule? {
        switch phase {
        case .singleCornerCandidate(let session):
            guard case .pressed(let cycleID, let pressedAt, _, _, _, _, _) = session.pressState else { return nil }
            return DiscretePressTimeoutSchedule(sessionID: session.sessionID, cycleID: cycleID,
                                               bridgeGeneration: currentBridgeGeneration,
                                               sessionStartUptime: latestSessionStart,
                                               deadlineUptime: pressedAt + configuration.clickMaxPressDuration)
        case .twoFingerForceCandidate(let session):
            guard case .pressed(let cycleID, let pressedAt, _, _, _, _, _) = session.pressState else { return nil }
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
        chord.cancel()
        return .tapHold(fingers: 1, zone: session.corner)
    }

    func commitPairHold(_ schedule: DiscreteHoldSchedule, now: TimeInterval) -> Bool {
        guard currentBridgeGeneration == schedule.bridgeGeneration,
              chord.commitHold(schedule, now: now) else { return false }
        consumeSession()
        return true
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

    private func startTwoFingerSession(frame: ContactFrameSnapshot,
                                       fallbackToPendingThreeFinger: Bool = false,
                                       sessionOriginTimestamp: TimeInterval? = nil) {
        let hostGap = frame.hostUptime - frame.sessionStartUptime
        guard capabilities.needsTwoFingers,
              !(frame.sessionStartUptime..<frame.hostUptime).contains(lastUnassociatedPress),
              frame.landingInterval.isFinite, frame.landingInterval >= 0,
              hostGap.isFinite, hostGap >= 0 else {
            reject("pair disabled, prior singleton press or invalid landing")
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

        let originTimestamp = sessionOriginTimestamp ?? (frame.timestamp - frame.landingInterval)
        let withinPairWindow = frame.landingInterval <= configuration.twoFingerSimultaneityWindow
            && hostGap <= configuration.twoFingerSimultaneityWindow
        if !withinPairWindow {
            let withinTripletWindow = frame.landingInterval <= configuration.threeFingerSimultaneityWindow
                && hostGap <= configuration.threeFingerSimultaneityWindow
            if fallbackToPendingThreeFinger && withinTripletWindow {
                startPendingThreeFinger(frame: frame, startTimestamp: originTimestamp)
            } else {
                reject("late pair landing")
            }
            return
        }

        let cx = (c0.x + c1.x) * 0.5
        let cy = (c0.y + c1.y) * 0.5
        let vScale = configuration.verticalScale
        let positions: [Int32: (x: Float, y: Float)] = [
            c0.id: (x: c0.x, y: c0.y),
            c1.id: (x: c1.x, y: c1.y),
        ]
        let canForce = !capabilities.twoFingerForceZones.isEmpty
        let pinchTracker: PinchTracker? = capabilities.needsTwoFingerPinch
            ? makePinchTracker(contacts: frame.contacts, timestamp: frame.timestamp,
                               verticalScale: vScale,
                               allowPinch: capabilities.twoFingerPinch, allowSpread: capabilities.twoFingerSpread)
            : nil
        guard canForce || pinchTracker != nil else {
            if fallbackToPendingThreeFinger {
                startPendingThreeFinger(frame: frame, startTimestamp: originTimestamp)
            } else {
                reject("2-finger baseline invalid for pinch and force disabled")
            }
            return
        }
        nextSessionID &+= 1
        let initialForce: Float = frame.deviceSupportsForce ? (max(0, c0.pressure) + max(0, c1.pressure)) : 0
        let session = TwoFingerForceSession(
            sessionID: nextSessionID,
            bridgeGeneration: frame.bridgeGeneration,
            contactIDs: [c0.id, c1.id],
            firstDownTimestamp: originTimestamp,
            verticalScale: vScale,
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
            secondaryDownUptime: nil,
            lastSecondaryUpUptime: -.infinity,
            lastCompletedCycleReleaseUptime: -.infinity,
            everPhysicalPress: false,
            requiresStage1ForNextForce: false,
            canForceClick: canForce,
            pinchTracker: pinchTracker,
            pressState: .ready
        )
        phase = .twoFingerForceCandidate(session)
        AppLogger.diagnostic("[Discrete] pair ready session=\(latestSessionStart) landingGap=\(frame.landingInterval) zone=\(matchedTwoFingerForceZone(cx: cx, cy: cy)?.rawValue ?? "unbound") pinch=\(pinchTracker != nil)")
    }

    private func startPendingThreeFinger(frame: ContactFrameSnapshot, startTimestamp: TimeInterval? = nil) {
        let hostGap = frame.hostUptime - frame.sessionStartUptime
        guard !(frame.sessionStartUptime..<frame.hostUptime).contains(lastUnassociatedPress),
              frame.landingInterval.isFinite, frame.landingInterval >= 0,
              frame.landingInterval <= configuration.threeFingerSimultaneityWindow,
              hostGap.isFinite, hostGap >= 0,
              hostGap <= configuration.threeFingerSimultaneityWindow else {
            reject("prior press or late pair while waiting for 3rd finger")
            return
        }
        let c0 = frame.contacts[0]
        let c1 = frame.contacts[1]
        let ids: Set<Int32> = [c0.id, c1.id]
        guard ids.count == 2,
              (0...1).contains(c0.x), (0...1).contains(c0.y),
              (0...1).contains(c1.x), (0...1).contains(c1.y) else {
            reject("invalid pair while waiting for 3rd finger")
            return
        }
        let cx = (c0.x + c1.x) * 0.5
        let cy = (c0.y + c1.y) * 0.5
        let positions: [Int32: (x: Float, y: Float)] = [
            c0.id: (x: c0.x, y: c0.y),
            c1.id: (x: c1.x, y: c1.y),
        ]
        phase = .twoPendingThreeFinger(PendingThreeFingerStart(
            contactIDs: ids,
            startTimestamp: startTimestamp ?? (frame.timestamp - frame.landingInterval),
            verticalScale: configuration.verticalScale,
            startPositions: positions,
            startCentroid: (x: cx, y: cy),
            maxCentroidDisplacement: 0,
            maxFingerDisplacement: 0,
            lastTimestamp: frame.timestamp
        ))
    }

    private func startThreeFingerPinchSession(frame: ContactFrameSnapshot) {
        let hostGap = frame.hostUptime - frame.sessionStartUptime
        guard capabilities.needsThreeFingerPinch,
              !(frame.sessionStartUptime..<frame.hostUptime).contains(lastUnassociatedPress),
              (0...configuration.threeFingerSimultaneityWindow).contains(frame.landingInterval),
              (0...configuration.threeFingerSimultaneityWindow).contains(hostGap),
              frame.contacts.count == 3 else {
            reject("3-finger pinch disabled, prior press or late landing")
            return
        }
        let ids = Set(frame.contacts.map(\.id))
        guard ids.count == 3,
              frame.contacts.allSatisfy({ (0...1).contains($0.x) && (0...1).contains($0.y) }),
              let tracker = makePinchTracker(contacts: frame.contacts, timestamp: frame.timestamp,
                                             verticalScale: configuration.verticalScale,
                                             allowPinch: capabilities.threeFingerPinch,
                                             allowSpread: capabilities.threeFingerSpread) else {
            reject("3-finger pinch baseline invalid")
            return
        }
        nextSessionID &+= 1
        phase = .threeFingerPinchCandidate(ThreeFingerPinchSession(
            sessionID: nextSessionID,
            bridgeGeneration: frame.bridgeGeneration,
            contactIDs: ids,
            lastTimestamp: frame.timestamp,
            tracker: tracker
        ))
        AppLogger.diagnostic(String(format: "[Discrete] 3F pinch ready session=%.6f r0=%.4f", latestSessionStart, tracker.initialRadius))
    }

    enum PinchEvaluation {
        case tracking
        case triggered(PinchDirection)
        case disqualified(String)
    }

    func makePinchTracker(contacts: [ContactSnapshot], timestamp: TimeInterval,
                                  verticalScale: Float,
                                  allowPinch: Bool, allowSpread: Bool) -> PinchTracker? {
        guard allowPinch || allowSpread, (2...5).contains(contacts.count) else { return nil }
        let vScale = verticalScale
        var positions: [Int32: (x: Float, y: Float)] = [:]
        var sumX: Float = 0, sumY: Float = 0
        for c in contacts {
            let px = c.x
            let py = c.y * vScale
            guard px.isFinite && py.isFinite else { return nil }
            positions[c.id] = (x: px, y: py)
            sumX += px; sumY += py
        }
        let n = Float(contacts.count)
        let cx = sumX / n, cy = sumY / n
        var sumR: Float = 0
        for p in positions.values {
            sumR += hypot(p.x - cx, p.y - cy)
        }
        let r0 = sumR / n
        guard r0.isFinite, r0 >= configuration.minPinchInitialRadius else { return nil }
        return PinchTracker(
            fingers: contacts.count,
            verticalScale: vScale,
            startTimestamp: timestamp,
            lastSampleTimestamp: timestamp,
            startPositions: positions,
            startCentroid: (x: cx, y: cy),
            initialRadius: r0,
            allowPinch: allowPinch,
            allowSpread: allowSpread,
            candidateDirection: nil,
            consistentFrames: 0
        )
    }

    func evaluatePinch(tracker: inout PinchTracker, contacts: [ContactSnapshot], timestamp: TimeInterval) -> PinchEvaluation {
        if timestamp < tracker.lastSampleTimestamp {
            return .disqualified("pinch timestamp regressed")
        }
        // Replayed / duplicate acquisition timestamp must never advance consecutive stability frames (L1).
        if timestamp == tracker.lastSampleTimestamp {
            return .tracking
        }
        tracker.lastSampleTimestamp = timestamp

        let elapsed = timestamp - tracker.startTimestamp
        guard elapsed >= 0 else { return .disqualified("pinch timestamp regressed") }
        if elapsed > configuration.pinchMaxDuration {
            return .disqualified(String(format: "pinch duration exceeded (%.3fs)", elapsed))
        }

        let vScale = tracker.verticalScale
        var currentPositions: [Int32: (x: Float, y: Float)] = [:]
        var sumX: Float = 0, sumY: Float = 0
        for c in contacts {
            let px = c.x
            let py = c.y * vScale
            guard px.isFinite && py.isFinite else { return .disqualified("non-finite pinch coordinates") }
            currentPositions[c.id] = (x: px, y: py)
            sumX += px; sumY += py
        }
        let n = Float(contacts.count)
        let cx = sumX / n, cy = sumY / n
        let centroidMove = hypot(cx - tracker.startCentroid.x, cy - tracker.startCentroid.y)
        if centroidMove > configuration.maxPinchCentroidDisplacement {
            return .disqualified(String(format: "pinch centroid moved too far (%.4f/%.4f)", centroidMove, configuration.maxPinchCentroidDisplacement))
        }

        var sumR: Float = 0
        for p in currentPositions.values {
            sumR += hypot(p.x - cx, p.y - cy)
        }
        let r = sumR / n
        guard r.isFinite, r > 0.0005 else {
            // Collapsed / unusable geometry breaks any consecutive stability streak (L1).
            tracker.candidateDirection = nil
            tracker.consistentFrames = 0
            return .tracking
        }

        let logScale = log(r / tracker.initialRadius)
        let radialDelta = abs(r - tracker.initialRadius)
        guard logScale.isFinite else { return .disqualified("non-finite pinch scale") }

        let direction: PinchDirection?
        if logScale <= -configuration.pinchLogScaleThreshold && radialDelta >= configuration.minPinchRadialDelta {
            direction = .pinch
        } else if logScale >= configuration.pinchLogScaleThreshold && radialDelta >= configuration.minPinchRadialDelta {
            direction = .spread
        } else {
            direction = nil
        }

        guard let dir = direction else {
            tracker.candidateDirection = nil
            tracker.consistentFrames = 0
            return .tracking
        }

        // Radial change must compete with centroid translation (rejects scrolls/swipes).
        guard radialDelta >= centroidMove * configuration.pinchRadialToCentroidRatio else {
            tracker.candidateDirection = nil
            tracker.consistentFrames = 0
            return .tracking
        }

        // Verify genuine multi-finger radial motion (rejects pure rotation & single-finger drags).
        let sign: Float = (dir == .spread) ? 1.0 : -1.0
        var radialProjections: [Float] = []
        for (id, startPos) in tracker.startPositions {
            guard let curPos = currentPositions[id] else { return .disqualified("missing pinch contact ID") }
            let rx0 = startPos.x - tracker.startCentroid.x
            let ry0 = startPos.y - tracker.startCentroid.y
            let r0i = hypot(rx0, ry0)
            // Skip a finger seated directly on the initial centroid (e.g., middle finger in inline 3-finger posture).
            guard r0i >= 0.005 else { continue }
            let ux = rx0 / r0i
            let uy = ry0 / r0i
            let proj = ((curPos.x - startPos.x) * ux + (curPos.y - startPos.y) * uy) * sign
            if proj < -configuration.pinchMaxOpposingFingerRadial {
                tracker.candidateDirection = nil
                tracker.consistentFrames = 0
                return .tracking
            }
            radialProjections.append(proj)
        }

        let agreeingCount = radialProjections.filter { $0 >= configuration.pinchMinFingerRadialMove }.count
        guard agreeingCount >= max(2, radialProjections.count / 2 + 1) else {
            tracker.candidateDirection = nil
            tracker.consistentFrames = 0
            return .tracking
        }
        if tracker.fingers == 2, radialProjections.count == 2 {
            let lo = min(radialProjections[0], radialProjections[1])
            let hi = max(radialProjections[0], radialProjections[1])
            guard hi > 0, (lo / hi) >= configuration.pinchTwoFingerMinRatio else {
                tracker.candidateDirection = nil
                tracker.consistentFrames = 0
                return .tracking
            }
        }

        // Reject if only the opposite direction is configured (prevent crossing into an unbound direction).
        if (dir == .pinch && !tracker.allowPinch) || (dir == .spread && !tracker.allowSpread) {
            tracker.candidateDirection = nil
            tracker.consistentFrames = 0
            return .tracking
        }

        if tracker.candidateDirection == dir {
            tracker.consistentFrames += 1
        } else {
            tracker.candidateDirection = dir
            tracker.consistentFrames = 1
        }

        if tracker.consistentFrames >= max(1, configuration.pinchStabilityFrames),
           elapsed >= configuration.pinchMinDuration {
            AppLogger.diagnostic(String(
                format: "[Discrete] %dF %@ triggered logScale=%.3f dr=%.4f centroid=%.4f frames=%d",
                tracker.fingers, dir == .pinch ? "pinch" : "spread", logScale, radialDelta, centroidMove, tracker.consistentFrames
            ))
            return .triggered(dir)
        }
        return .tracking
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
