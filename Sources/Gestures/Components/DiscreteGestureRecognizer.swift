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
}

/// Immutable copy of a raw multitouch frame.
///
/// `rawActiveCount` always carries the exact number of active contacts on the
/// sensor even when `contacts` is capped at `maxStoredContacts`, so extra
/// fingers or palm contacts are never hidden by array truncation.
struct ContactFrameSnapshot: Equatable {
    static let maxStoredContacts = 5

    let bridgeGeneration: UInt64
    let timestamp: TimeInterval       // Device clock, for raw frame ordering and duration.
    let sessionStartUptime: TimeInterval // Host monotonic clock, shared with timers and NSEvent.
    let rawActiveCount: Int
    let contacts: [ContactSnapshot]
}

// ─────────────────────────────────────────────
// MARK: - Recognizer contracts
// ─────────────────────────────────────────────

/// Active rule capabilities queried by `DiscreteGestureRecognizer`.
/// Structured to accommodate Stage 2 (Click/Force) and Stage 3 (2/3-finger pinch/spread).
struct DiscreteGestureCapabilities: Equatable {
    var tapZones: Set<TrackpadZone> = []
    var holdZones: Set<TrackpadZone> = []

    var needsOneFinger: Bool { !tapZones.isEmpty || !holdZones.isEmpty }
    var isActive: Bool { needsOneFinger }
}

/// Tuning thresholds for discrete gesture recognition.
struct DiscreteGestureConfiguration: Equatable {
    /// Four-sided corner margin (shares `GestureTuning.forceClickMargin`).
    var cornerMargin: EdgeMargin = EdgeMargin(left: 0.35, right: 0.35, top: 0.35, bottom: 0.35)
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
    /// Optional contact size ceiling for single-finger corner rejection.
    /// `nil` by default until calibrated against hardware; preserved in snapshots for future tuning.
    var maxSingleFingerCornerSize: Float? = nil
}

enum DiscreteGestureTrigger: Equatable {
    case tap(fingers: Int, zone: TrackpadZone)
    case tapHold(fingers: Int, zone: TrackpadZone)
}

struct DiscreteHoldSchedule: Equatable {
    let sessionID: UInt64
    let bridgeGeneration: UInt64
    let sessionStartUptime: TimeInterval
    let contactID: Int32
    let deadlineUptime: TimeInterval
}

struct DiscreteRecognitionResult: Equatable {
    var trigger: DiscreteGestureTrigger? = nil
    var scheduleHold: DiscreteHoldSchedule? = nil
    var cancelHold: Bool = false
}

// ─────────────────────────────────────────────
// MARK: - DiscreteGestureRecognizer
// ─────────────────────────────────────────────

/// Pure state-machine recognizer for discrete gestures (Stage 1: 1-finger corner
/// Tap & stationary Hold; extensible to Stage 2 Click/Force and Stage 3 2/3-finger
/// pinch/spread).
///
/// Timers are requested via `DiscreteHoldSchedule` and evaluated back through
/// `evaluateHoldTimer(...)` so hardware callbacks, AppKit monitors, and unit tests
/// share the exact same deterministic state transitions.
final class DiscreteGestureRecognizer {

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
        var maxDisplacement: Float
        var totalPathLength: Float
        var canTap: Bool
        var canHold: Bool
    }

    private enum Phase {
        case idle
        case singleCornerCandidate(SingleCornerSession)
        /// A discrete action already fired in this touch session; ignore until all fingers lift.
        case consumed
        /// Session disqualified (movement, finger count change, ID change, press, external owner);
        /// stay rejected until all fingers lift so releasing from 2→1 cannot start a fresh 1-finger session.
        case rejected
    }

    var capabilities: DiscreteGestureCapabilities
    var configuration: DiscreteGestureConfiguration

    private var phase: Phase = .idle
    private var nextSessionID: UInt64 = 0
    private var currentBridgeGeneration: UInt64 = 1
    private var latestSessionStart: TimeInterval = -.infinity
    private var pressesBeforeDown: Set<TimeInterval> = []

    init(capabilities: DiscreteGestureCapabilities = DiscreteGestureCapabilities(),
         configuration: DiscreteGestureConfiguration = DiscreteGestureConfiguration()) {
        self.capabilities = capabilities
        self.configuration = configuration
    }

    /// Clears all state and advances the accepted bridge generation.
    func reset(newBridgeGeneration: UInt64) {
        currentBridgeGeneration = newBridgeGeneration
        latestSessionStart = -.infinity
        pressesBeforeDown.removeAll()
        phase = .idle
    }

    /// Processes a raw multitouch snapshot.
    ///
    /// - Parameters:
    ///   - frame: Safe snapshot copied from the multitouch callback.
    ///   - externalOwnerActive: `true` when TrackPoint or Edge Controls currently owns
    ///     the touch session and discrete corner gestures must yield.
    func ingest(frame: ContactFrameSnapshot,
                externalOwnerActive: Bool = false, reserveTap: Bool = false,
                reserveHold: Bool = false) -> DiscreteRecognitionResult {
        var result = DiscreteRecognitionResult()

        guard frame.bridgeGeneration == currentBridgeGeneration, capabilities.isActive,
              frame.sessionStartUptime.isFinite, frame.sessionStartUptime >= latestSessionStart else {
            return result
        }
        // Only a real all-up at the sensor can advance this token. A late lift
        // from an older contact (including a reused finger ID) cannot end this one.
        if frame.sessionStartUptime > latestSessionStart {
            if case .singleCornerCandidate = phase { result.cancelHold = true }
            latestSessionStart = frame.sessionStartUptime
            phase = pressesBeforeDown.remove(frame.sessionStartUptime) == nil ? .idle : .rejected
        } else if case .idle = phase {
            return result // Already saw this session's terminal.
        }

        guard frame.timestamp.isFinite, !externalOwnerActive else {
            phase = frame.rawActiveCount == 0 ? .idle : .rejected
            result.cancelHold = true
            return result
        }

        switch phase {
        case .idle:
            guard frame.rawActiveCount > 0 else { return result }

            // Multi-finger start or truncated frame (>maxStoredContacts) disqualifies
            // this touch session for 1-finger corner gestures until all contacts lift.
            guard frame.rawActiveCount == 1, frame.contacts.count == 1 else {
                phase = .rejected
                return result
            }

            let contact = frame.contacts[0]
            if let maxSize = configuration.maxSingleFingerCornerSize, contact.size > maxSize {
                phase = .rejected
                return result
            }

            guard (0...1).contains(contact.x), (0...1).contains(contact.y),
                  let corner = TrackpadZone.at(cx: contact.x, cy: contact.y, margin: configuration.cornerMargin),
                  TrackpadZone.cornerCases.contains(corner) else {
                phase = .rejected
                return result
            }

            let canTap = !reserveTap && capabilities.tapZones.contains(corner)
            let canHold = !reserveHold && capabilities.holdZones.contains(corner)
            guard canTap || canHold else {
                phase = .rejected
                return result
            }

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
                canTap: canTap,
                canHold: canHold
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

        case .singleCornerCandidate(var session):
            if reserveTap { session.canTap = false }
            if reserveHold && session.canHold {
                session.canHold = false
                result.cancelHold = true
            }
            if frame.timestamp < session.lastTimestamp {
                phase = frame.rawActiveCount == 0 ? .idle : .rejected
                result.cancelHold = true
                return result
            }

            // Terminal frame: all contacts lifted.
            if frame.rawActiveCount == 0 {
                phase = .idle
                result.cancelHold = true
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

            // Any finger count change or truncation cancels the candidate immediately.
            guard frame.rawActiveCount == 1, frame.contacts.count == 1 else {
                phase = .rejected
                result.cancelHold = true
                return result
            }

            let contact = frame.contacts[0]

            // Contact identifier must stay identical throughout the session.
            guard contact.id == session.contactID, (0...1).contains(contact.x), (0...1).contains(contact.y) else {
                phase = .rejected
                result.cancelHold = true
                return result
            }

            session.lastTimestamp = frame.timestamp

            if let maxSize = configuration.maxSingleFingerCornerSize, contact.size > maxSize {
                phase = .rejected
                result.cancelHold = true
                return result
            }

            let stepDist = hypot(contact.x - session.lastX, contact.y - session.lastY)
            session.totalPathLength += stepDist
            let netDist = hypot(contact.x - session.startX, contact.y - session.startY)
            session.maxDisplacement = max(session.maxDisplacement, netDist)
            session.lastX = contact.x
            session.lastY = contact.y

            guard Self.isInsideCornerWithHysteresis(
                x: contact.x,
                y: contact.y,
                corner: session.corner,
                margin: configuration.cornerMargin,
                hysteresis: configuration.cornerZoneHysteresis
            ) else {
                phase = .rejected
                result.cancelHold = true
                return result
            }

            if session.canHold,
               (session.maxDisplacement > configuration.holdMaxDisplacement ||
                session.totalPathLength > configuration.holdMaxPathLength) {
                session.canHold = false
                result.cancelHold = true
            }

            let elapsed = frame.timestamp - session.startTime
            if session.canTap,
               (session.maxDisplacement > configuration.tapMaxDisplacement ||
                session.totalPathLength > configuration.tapMaxPathLength ||
                elapsed > configuration.tapMaxDuration) {
                session.canTap = false
            }

            if !session.canTap && !session.canHold {
                phase = .rejected
                result.cancelHold = true
                return result
            }

            phase = .singleCornerCandidate(session)
            return result

        case .consumed, .rejected:
            if frame.rawActiveCount == 0 {
                phase = .idle
            }
            return result
        }
    }

    /// An external owner can commit from its own timer between raw frames.
    func cancelCandidate() {
        if case .singleCornerCandidate = phase { phase = .rejected }
    }

    /// Notes a verified hardware pressure event (`NSEvent.type == .pressure`, `stage >= 1`).
    ///
    /// A synthetic `leftMouseDown` from Tap to Click is NOT passed here; only genuine
    /// pressure stage evidence cancels a light Tap or stationary rest-Hold.
    ///
    /// Returns `true` if a pending hold timer should be cancelled.
    @discardableResult
    func notePhysicalPress(stage: Int, bridgeGeneration: UInt64, sessionStartUptime: TimeInterval) -> Bool {
        guard stage >= 1, bridgeGeneration == currentBridgeGeneration,
              sessionStartUptime >= latestSessionStart else { return false }
        // AppKit may deliver pressure before the main queue processes the down.
        if sessionStartUptime > latestSessionStart {
            pressesBeforeDown.insert(sessionStartUptime)
            return false
        }
        guard case .singleCornerCandidate = phase else { return false }
        phase = .rejected
        return true
    }

    /// Evaluates a scheduled stationary Hold timer.
    ///
    /// Hardware callbacks may cease while a finger rests completely motionless, so this
    /// relies on session liveness, generation match, elapsed monotonic time, and motion
    /// bounds rather than expecting repeated frames.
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
        guard session.canHold else { return nil }
        guard !externalOwnerActive else {
            phase = .rejected
            return nil
        }
        guard now.isFinite, now >= latestSessionStart + configuration.holdDuration else { return nil }
        guard session.maxDisplacement <= configuration.holdMaxDisplacement,
              session.totalPathLength <= configuration.holdMaxPathLength else {
            phase = .rejected
            return nil
        }

        phase = .consumed
        return .tapHold(fingers: 1, zone: session.corner)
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
