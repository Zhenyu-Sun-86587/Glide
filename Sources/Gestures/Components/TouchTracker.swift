import Foundation
import ApplicationServices

enum DiscretePressureBehavior: Equatable {
    case primary
    case unknown
    case other
}

enum DiscreteInput: Equatable {
    case pressure(stage: Int, behavior: DiscretePressureBehavior)
    case secondaryDown(associatedPressure: Bool)
    case mouseUp(secondary: Bool)
    case cancel
}

/// A monitor can run on main before an already published raw frame is
/// consumed there. Attach its observations to that frame, after movement,
/// contact IDs and external ownership have been evaluated.
final class DiscreteFrameDelivery {
    let frame: ContactFrameSnapshot
    let isRedundantMotion: Bool
    init(_ frame: ContactFrameSnapshot, isRedundantMotion: Bool = false) {
        self.frame = frame
        self.isRedundantMotion = isRedundantMotion
    }

    // Only the frame is read on the producer thread. Observations belong to main,
    // except `hasObservedInputs` which is guarded by `inputLock` so queue overflow
    // never drops a packet carrying attached HID observations.
    private let inputLock = NSLock()
    private var processed = false
    private var pending: [(DiscreteInput, TimeInterval)] = []

    var hasPendingInputs: Bool {
        inputLock.lock()
        defer { inputLock.unlock() }
        return !pending.isEmpty
    }

    func observe(_ input: DiscreteInput, at uptime: TimeInterval,
                 deliver: (DiscreteInput, TimeInterval) -> Void) {
        guard !isRedundantMotion else { return }
        inputLock.lock()
        if processed {
            inputLock.unlock()
            deliver(input, uptime)
            return
        }
        if pending.last?.0 != .cancel {
            if let last = pending.indices.last, pending[last].0 == input {
                pending[last].1 = min(pending[last].1, uptime)
            } else if pending.count >= 16 {
                pending = [(.cancel, uptime)]
            } else {
                pending.append((input, uptime))
            }
        }
        inputLock.unlock()
    }

    func didProcessFrame(deliver: (DiscreteInput, TimeInterval) -> Void) {
        inputLock.lock()
        processed = true
        let batch = pending
        pending.removeAll()
        inputLock.unlock()
        // Several monitor callbacks can overtake the same queued raw frame.
        // Resolve their original event order, retaining delivery order on ties.
        for (input, uptime) in batch.sorted(by: { $0.1 < $1.1 }) { deliver(input, uptime) }
    }

}

enum TouchTracker {
    // ─────────────────────────────────────────────
    // MARK: - Global MT state
    //
    // Written on the MT/HID callback thread, read (and sometimes written) on
    // the main thread. Every mutable field below is guarded by `stateLock`;
    // the public accessors take the lock, the MT callback takes it once per
    // frame and works on the backing fields directly. NSLock is not
    // re-entrant — never call a public accessor while holding the lock.
    // ─────────────────────────────────────────────

    struct EngineFramePacket {
        let generation: UInt64
        let discrete: DiscreteFrameDelivery?
        let legacy: TouchFrameData?
        /// True on session onset, terminal all-up, contact count changes, ID changes,
        /// or >3 excursions so queue overflow never silently erases ownership-critical boundaries (H3).
        let isSemanticBoundary: Bool
        /// Set when any interior motion packet was evicted under saturation so un-committed
        /// candidates are explicitly invalidated rather than deciding on missing history (H3).
        let overflowTruncatedCandidate: Bool
        /// Set when a boundary/terminal packet had to be evicted under extreme 512+ boundary
        /// overload so an active continuous swipe / App Switcher owner finishes cleanly (H3).
        let overflowDroppedBoundary: Bool
    }

    static let stateLock = NSLock()
    private static let frameDispatchLock = NSLock()
    private static var pendingEnginePackets: [EngineFramePacket] = []
    private static var frameDispatchScheduled = false
    private static let maxPendingEnginePackets = 512

    private static func isBoundaryPacket(discrete: DiscreteFrameDelivery?,
                                         legacy: TouchFrameData?,
                                         previous: EngineFramePacket?) -> Bool {
        if let raw = discrete?.frame {
            if raw.rawActiveCount == 0 || raw.rawActiveCount > 3 { return true }
            guard let prevRaw = previous?.discrete?.frame else { return true }
            if prevRaw.sessionStartUptime != raw.sessionStartUptime { return true }
            if prevRaw.rawActiveCount != raw.rawActiveCount { return true }
            let curIDs = Set(raw.contacts.map(\.id))
            let prevIDs = Set(prevRaw.contacts.map(\.id))
            if curIDs != prevIDs { return true }
        }
        if let leg = legacy {
            if leg.count < 3 || leg.rawActiveCount == 0 || leg.rawActiveCount > 3 { return true }
            guard let prevLeg = previous?.legacy else { return true }
            if prevLeg.sessionStartUptime != leg.sessionStartUptime { return true }
            if prevLeg.count != leg.count || prevLeg.rawActiveCount != leg.rawActiveCount { return true }
        }
        return false
    }

    fileprivate static func enqueueEnginePacket(discrete: DiscreteFrameDelivery?,
                                                legacy: TouchFrameData?,
                                                generation: UInt64,
                                                discreteActive: Bool) {
        guard discrete != nil || legacy != nil else { return }
        frameDispatchLock.lock()
        let isBoundary = isBoundaryPacket(discrete: discrete, legacy: legacy, previous: pendingEnginePackets.last)
        let packet = EngineFramePacket(
            generation: generation,
            discrete: discrete,
            legacy: legacy,
            isSemanticBoundary: isBoundary,
            overflowTruncatedCandidate: false,
            overflowDroppedBoundary: false
        )
        // Keep strict FIFO acquisition order (bounded at 512 packets with semantic
        // boundary preservation and overflow resync) in BOTH discrete and legacy-only
        // modes so interior excursions (e.g. 3F Hold movement) are never silently
        // erased by lossy last-packet coalescing (#6).
        if pendingEnginePackets.count >= maxPendingEnginePackets {
            // First prefer evicting an interior steady-state motion packet with no
            // semantic boundary and no attached HID observations, marking the next
            // surviving packet so un-committed candidates reject cleanly instead of
            // misclassifying missing motion history (e.g. a dropped 2F/3F excursion).
            if let dropIndex = pendingEnginePackets.firstIndex(where: {
                !$0.isSemanticBoundary && ($0.discrete?.hasPendingInputs != true)
            }) {
                pendingEnginePackets.remove(at: dropIndex)
                let markIndex = min(dropIndex, pendingEnginePackets.count - 1)
                if markIndex >= 0 {
                    let target = pendingEnginePackets[markIndex]
                    pendingEnginePackets[markIndex] = EngineFramePacket(
                        generation: target.generation,
                        discrete: target.discrete,
                        legacy: target.legacy,
                        isSemanticBoundary: target.isSemanticBoundary,
                        overflowTruncatedCandidate: true,
                        overflowDroppedBoundary: target.overflowDroppedBoundary
                    )
                }
            } else {
                // Pathological saturation of 512+ boundary/input packets: enforce the
                // hard cap and flag boundary eviction so any displaced active owner
                // (e.g. continuous swipe or App Switcher) executes its release cleanly (H3).
                pendingEnginePackets.removeFirst()
                if let first = pendingEnginePackets.first {
                    pendingEnginePackets[0] = EngineFramePacket(
                        generation: first.generation,
                        discrete: first.discrete,
                        legacy: first.legacy,
                        isSemanticBoundary: true,
                        overflowTruncatedCandidate: true,
                        overflowDroppedBoundary: true
                    )
                }
            }
        }
        pendingEnginePackets.append(packet)
        let shouldSchedule = !frameDispatchScheduled
        if shouldSchedule { frameDispatchScheduled = true }
        frameDispatchLock.unlock()

        if shouldSchedule {
            DispatchQueue.main.async { drainEnginePackets() }
        }
    }

    private static func drainEnginePackets() {
        while true {
            frameDispatchLock.lock()
            guard !pendingEnginePackets.isEmpty else {
                frameDispatchScheduled = false
                frameDispatchLock.unlock()
                return
            }
            let packet = pendingEnginePackets.removeFirst()
            frameDispatchLock.unlock()

            guard packet.generation == currentBridgeGeneration() else { continue }
            let engine = GestureEngine.shared
            if packet.overflowTruncatedCandidate || packet.overflowDroppedBoundary {
                let overflowSessionStart = packet.legacy?.sessionStartUptime ?? packet.discrete?.frame.sessionStartUptime ?? 0
                engine.handleQueueOverflowResync(
                    droppedBoundary: packet.overflowDroppedBoundary,
                    sessionBridgeGeneration: packet.generation,
                    sessionStartUptime: overflowSessionStart > 0 ? overflowSessionStart : nil
                )
            }
            if let delivery = packet.discrete {
                engine.onDiscreteTouchFrame(delivery.frame)
                delivery.didProcessFrame { engine.applyDiscreteInput($0, at: $1, frame: delivery.frame) }
            }
            if let legacy = packet.legacy {
                engine.onTouches(legacy)
            }
        }
    }

    static var pendingEnginePacketCountForTest: Int {
        frameDispatchLock.lock()
        defer { frameDispatchLock.unlock() }
        return pendingEnginePackets.count
    }

    fileprivate static var _deviceFingerCounts: [UnsafeMutableRawPointer: Int] = [:]
    fileprivate static var _sessionPeakActiveTouches: Int = 0
    fileprivate static var _fingerFirstSeen: [Int32: TimeInterval] = [:]
    fileprivate static var _activeTouches: Int32 = 0
    fileprivate static var _clickFingerCount: Int32 = 0
    fileprivate static var _lastMTTimestamp: TimeInterval = 0
    fileprivate static var _lastDispatchedCount: Int32 = 0
    fileprivate static var _acquisitionSequence: UInt64 = 0
    fileprivate static var _hadLegacySessionTouches: Bool = false
    fileprivate static var _oldestFingerAge: Double = 0
    fileprivate static var _newestFingerAge: Double = 0
    fileprivate static var _lastFingerLiftTime: TimeInterval = 0
    fileprivate static var _thumbTouching: Bool = false

    static var isThumbTouching: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _thumbTouching
    }

    fileprivate static var _lastKeyboardActivity: TimeInterval = 0
    static let typingLockoutDelay: TimeInterval = 0.25

    static func recordKeyboardActivity() {
        stateLock.lock()
        _lastKeyboardActivity = ProcessInfo.processInfo.systemUptime
        stateLock.unlock()
    }

    static var isTypingLockoutActive: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return (ProcessInfo.processInfo.systemUptime - _lastKeyboardActivity) < typingLockoutDelay
    }

    fileprivate static var _edgeMarginEnabled: Bool = false
    fileprivate static var _edgeMargin: EdgeMargin = EdgeMargin(left: 0, right: 0, top: 0, bottom: 0)

    static func updateTuningCache(edgeMarginEnabled: Bool, edgeMargin: EdgeMargin) {
        stateLock.lock()
        defer { stateLock.unlock() }
        _edgeMarginEnabled = edgeMarginEnabled
        _edgeMargin = edgeMargin
        GLDTSetLegacyEdgeMargin(edgeMarginEnabled, edgeMargin.left, edgeMargin.right, edgeMargin.top, edgeMargin.bottom)
    }

    private static var trackPointSettings: TrackPointSettings?
    private static var lastTrackPointCount: Int32 = 0
    private static var trackPointNeedsMotion = false
    private static var rejectedTrackPointSession: TimeInterval?
    /// Surface Feel skips the contact currently followed by the stick.
    fileprivate static var _trackPointAnchoredID: Int32 = -1

    static func updateTrackPointCache(_ settings: TrackPointSettings) {
        stateLock.lock()
        defer { stateLock.unlock() }
        GLDTInvalidateSparseMotionSuppression()
        trackPointSettings = settings
        lastTrackPointCount = 0
        trackPointNeedsMotion = false
        rejectedTrackPointSession = nil
    }

    static func rejectTrackPointMotion(for sessionStart: TimeInterval) {
        stateLock.lock()
        rejectedTrackPointSession = sessionStart
        stateLock.unlock()
    }

    /// Every count transition crosses the queue. Continuous motion is useful
    /// only once a possible driver appears, through its final all-up.
    fileprivate static func needsTrackPointFrame(count: Int32, points: UnsafePointer<GLDTouchPoint>?,
                                                 sessionStart: TimeInterval, generation: UInt64) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard generation == _bridgeGeneration, let settings = trackPointSettings, settings.enabled else { return false }
        let boundary = count != lastTrackPointCount
        lastTrackPointCount = count
        if !boundary, rejectedTrackPointSession == sessionStart { return false }
        if count == 0 {
            trackPointNeedsMotion = false
        } else if count == 2 {
            trackPointNeedsMotion = true
        } else if count == 1, !trackPointNeedsMotion, let point = points?.pointee {
            switch settings.activationMode {
            case .doubleTapHold, .anywhere: trackPointNeedsMotion = true
            case .cornerZone:
                trackPointNeedsMotion = settings.zone.contains(x: point.x, y: point.y, reach: settings.zoneSize)
            case .twoFingerHold: break
            }
        }
        return boundary || (count > 0 && count <= 2 && trackPointNeedsMotion)
    }

    /// Called under stateLock on the MT thread. A corner-mode singleton outside
    /// its zone still needs samples: sliding into the zone can start arming.
    fileprivate static func otherConsumersNeedMotion(count: Int32, sessionStart: TimeInterval) -> Bool {
        if _surfaceFeelSnapshot.enabled || (_edgeControlsEnabled && !edgeContactDisqualified) { return true }
        guard let settings = trackPointSettings, settings.enabled,
              rejectedTrackPointSession != sessionStart else { return false }
        return trackPointNeedsMotion || count == 2 || settings.activationMode != .twoFingerHold
    }

    static var trackPointAnchoredID: Int32 {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _trackPointAnchoredID }
        set { stateLock.lock(); defer { stateLock.unlock() }; _trackPointAnchoredID = newValue }
    }

    fileprivate static var _edgeControlsEnabled: Bool = false
    fileprivate static var _edgeControlsStreaming: Bool = false
    fileprivate static var edgeContactID: Int32?
    fileprivate static var edgeContactRun: UInt64 = 0
    fileprivate static var edgeContactDisqualified = false

    /// Which edges currently host an Edge Controls action, plus the
    /// engagement margin. Lets the surface-feel engine tell a lone edge-band
    /// contact (the slider's finger) apart from ordinary cursor work.
    struct EdgeControlsZone: Equatable {
        var marginMm: Double = 12
        var top: Bool = false
        var bottom: Bool = false
        var left: Bool = false
        var right: Bool = false
    }

    fileprivate static var _edgeControlsZone = EdgeControlsZone()

    static func updateEdgeControlsCache(enabled: Bool,
                                        marginMm: Double,
                                        activeEdges: (top: Bool, bottom: Bool,
                                                     left: Bool, right: Bool)) {
        stateLock.lock()
        defer { stateLock.unlock() }
        GLDTInvalidateSparseMotionSuppression()
        _edgeControlsEnabled = enabled
        edgeContactRun &+= 1
        edgeContactDisqualified = false
        _edgeControlsZone = EdgeControlsZone(
            marginMm: marginMm,
            top: activeEdges.top, bottom: activeEdges.bottom,
            left: activeEdges.left, right: activeEdges.right)
        if !enabled {
            _edgeControlsStreaming = false
        }
    }

    // MARK: Discrete gesture cache & bridge generation

    fileprivate static var _bridgeGeneration: UInt64 = 1
    fileprivate static var _discreteGesturesEnabled: Bool = false
    // Compact recent physical-session snapshots tracked across BOTH discrete and
    // legacy-only modes so async mouseDown / mouseUp / stage-2 events always carry
    // their exact originating session identity and centroid (#2).
    fileprivate struct PhysicalSessionRecord {
        let gen: UInt64
        let start: TimeInterval
        var end: TimeInterval?
        var cx: Float
        var cy: Float
        var hasCentroid: Bool
        var hasFilteredCentroid: Bool
        var filteredCount: Int
        var filteredPeak: Int
    }
    fileprivate static var physicalSessions: [PhysicalSessionRecord] = []
    // A delayed pressure event must use the midpoint from its own sample.
    // Keep a bounded history for the current physical session only.
    fileprivate static var discreteFrames: [DiscreteFrameDelivery] = []
    fileprivate static var evictedDiscreteFrames = false
    fileprivate static var discreteSessionEnd: TimeInterval?
    fileprivate static var discreteSettingsUptime: TimeInterval = 0
    fileprivate static var finishedDiscreteSession: TimeInterval?

    static func recordPhysicalSession(generation: UInt64,
                                      start: TimeInterval,
                                      sampleUptime: TimeInterval,
                                      activeCount: Int32,
                                      filteredCount: Int = 0,
                                      cx: Float? = nil,
                                      cy: Float? = nil,
                                      isFilteredCentroid: Bool = false) {
        guard generation != 0, start > 0 else { return }
        stateLock.lock()
        defer { stateLock.unlock() }
        guard generation == _bridgeGeneration else { return }
        if activeCount > 0 {
            if let idx = physicalSessions.lastIndex(where: { $0.gen == generation && $0.start == start }) {
                physicalSessions[idx].end = nil
                if filteredCount > 0 {
                    physicalSessions[idx].filteredCount = filteredCount
                    physicalSessions[idx].filteredPeak = max(physicalSessions[idx].filteredPeak, filteredCount)
                }
                if let cx, let cy, (isFilteredCentroid || !physicalSessions[idx].hasFilteredCentroid) {
                    physicalSessions[idx].cx = cx
                    physicalSessions[idx].cy = cy
                    physicalSessions[idx].hasCentroid = true
                    if isFilteredCentroid { physicalSessions[idx].hasFilteredCentroid = true }
                }
            } else {
                if physicalSessions.count >= 8 { physicalSessions.removeFirst() }
                physicalSessions.append(PhysicalSessionRecord(
                    gen: generation,
                    start: start,
                    end: nil,
                    cx: cx ?? 0.5,
                    cy: cy ?? 0.5,
                    hasCentroid: (cx != nil && cy != nil),
                    hasFilteredCentroid: (cx != nil && cy != nil && isFilteredCentroid),
                    filteredCount: filteredCount,
                    filteredPeak: filteredCount
                ))
            }
        } else if let idx = physicalSessions.lastIndex(where: { $0.gen == generation && $0.start == start }) {
            physicalSessions[idx].end = sampleUptime
        }
    }

    static func physicalSessionKey(at uptime: TimeInterval) -> (bridgeGeneration: UInt64, sessionStartUptime: TimeInterval)? {
        guard let ctx = physicalSessionContext(at: uptime) else { return nil }
        return (ctx.bridgeGeneration, ctx.sessionStartUptime)
    }

    static func physicalSessionContext(at uptime: TimeInterval)
        -> (bridgeGeneration: UInt64, sessionStartUptime: TimeInterval, cx: Float?, cy: Float?,
            filteredCount: Int, filteredPeak: Int, isClosed: Bool)? {
        guard uptime.isFinite else { return nil }
        stateLock.lock()
        defer { stateLock.unlock() }
        if let match = physicalSessions.last(where: { uptime >= $0.start && uptime <= ($0.end ?? .infinity) }) {
            return (
                match.gen,
                match.start,
                match.hasCentroid ? match.cx : nil,
                match.hasCentroid ? match.cy : nil,
                match.filteredCount,
                match.filteredPeak,
                match.end != nil
            )
        }
        return nil
    }

    static func finishDiscreteMotion(for frame: ContactFrameSnapshot) {
        stateLock.lock()
        let matches = frame.bridgeGeneration == _bridgeGeneration
            && discreteFrames.last?.frame.sessionStartUptime == frame.sessionStartUptime
        if matches {
            finishedDiscreteSession = frame.sessionStartUptime
        }
        stateLock.unlock()
        if matches {
            GLDTMarkDiscreteSessionFinished(frame.sessionStartUptime)
        }
    }

    /// AppKit timestamps and these contact bounds use host uptime. Keep the
    /// closed interval through lift so pressure can still cancel a queued Tap.
    static func discreteFrame(at uptime: TimeInterval, throughLatestSampleOnly: Bool = false) -> DiscreteFrameDelivery? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard uptime.isFinite, let first = discreteFrames.first, let latest = discreteFrames.last,
              uptime >= first.frame.sessionStartUptime else { return nil }
        let upperBound = discreteSessionEnd ?? (throughLatestSampleOnly ? latest.frame.hostUptime : .infinity)
        guard uptime <= upperBound else { return nil }
        if let sample = discreteFrames.last(where: { $0.frame.hostUptime <= uptime }) { return sample }
        // The first copy reaches Swift just after contact onset. The recognizer
        // additionally checks the actual pair landing time for two-finger Force.
        return evictedDiscreteFrames ? nil : first
    }

    static func correlationDiagnostic(at uptime: TimeInterval) -> String {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let last = discreteFrames.last?.frame else { return "no raw session" }
        return String(format: "n=%d event-start=%+.1fms event-last=%+.1fms end=%@",
                      last.rawActiveCount, (uptime - last.sessionStartUptime) * 1000,
                      (uptime - last.hostUptime) * 1000, discreteSessionEnd.map { String(format: "%.4f", $0) } ?? "open")
    }

    static func isLiveDiscreteSession(_ frame: ContactFrameSnapshot) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _bridgeGeneration == frame.bridgeGeneration && discreteSessionEnd == nil
            && discreteFrames.last?.frame.sessionStartUptime == frame.sessionStartUptime
    }

    static func isLiveHold(_ schedule: DiscreteHoldSchedule) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let frame = discreteFrames.last?.frame else { return false }
        guard frame.bridgeGeneration == schedule.bridgeGeneration, frame.sessionStartUptime == schedule.sessionStartUptime,
              discreteSessionEnd == nil else { return false }
        if let second = schedule.secondContactID {
            return frame.rawActiveCount == 2 && frame.contacts.contains { $0.id == schedule.contactID }
                && frame.contacts.contains { $0.id == second }
        }
        return frame.rawActiveCount == 1 && frame.contacts.first?.id == schedule.contactID
    }

    static func currentBridgeGeneration() -> UInt64 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _bridgeGeneration
    }

    @discardableResult
    static func advanceBridgeGeneration() -> UInt64 {
        stateLock.lock()
        lastTrackPointCount = 0
        trackPointNeedsMotion = false
        rejectedTrackPointSession = nil
        edgeContactID = nil
        edgeContactRun &+= 1
        edgeContactDisqualified = false
        _edgeControlsStreaming = false
        _hadLegacySessionTouches = false
        GLDTInvalidateSparseMotionSuppression()
        _bridgeGeneration &+= 1
        let gen = _bridgeGeneration
        physicalSessions.removeAll(keepingCapacity: true)
        discreteFrames.removeAll(keepingCapacity: true)
        evictedDiscreteFrames = false
        discreteSessionEnd = nil
        stateLock.unlock()

        frameDispatchLock.lock()
        pendingEnginePackets.removeAll(keepingCapacity: true)
        frameDispatchLock.unlock()
        return gen
    }

    static func updateDiscreteGestureCache(enabled: Bool, since uptime: TimeInterval) {
        stateLock.lock()
        defer { stateLock.unlock() }
        GLDTInvalidateSparseMotionSuppression()
        _discreteGesturesEnabled = enabled
        discreteSettingsUptime = uptime
        finishedDiscreteSession = nil
        discreteFrames.removeAll(keepingCapacity: true)
        evictedDiscreteFrames = false
        discreteSessionEnd = nil
    }

    // MARK: Surface feel cache

    fileprivate static var _surfaceFeelSnapshot = SurfaceFeelSnapshot()

    /// Refreshes the MT-thread snapshot. Called from
    /// `SurfaceFeelEngine.settingsDidChange()`.
    static func updateSurfaceFeelCache(_ snapshot: SurfaceFeelSnapshot) {
        stateLock.lock()
        defer { stateLock.unlock() }
        GLDTInvalidateSparseMotionSuppression()
        _surfaceFeelSnapshot = snapshot
    }

    /// One-lock read of everything `SurfaceFeelEngine.feed` needs per frame.
    static func surfaceFeelFrameContext()
        -> (snapshot: SurfaceFeelSnapshot,
            trackPointAnchoredID: Int32,
            edgeControlsStreaming: Bool,
            edgeZone: EdgeControlsZone)
    {
        stateLock.lock()
        defer { stateLock.unlock() }
        return (_surfaceFeelSnapshot, _trackPointAnchoredID,
                _edgeControlsStreaming, _edgeControlsZone)
    }

    static func updateDeviceFingerCount(device: UnsafeMutableRawPointer, count: Int) {
        stateLock.lock()
        defer { stateLock.unlock() }
        _deviceFingerCounts[device] = count

        let currentMax = _deviceFingerCounts.values.max() ?? 0
        if currentMax == 0 {
            _sessionPeakActiveTouches = 0
        } else {
            _sessionPeakActiveTouches = max(_sessionPeakActiveTouches, currentMax)
        }
    }

    static func getThreeFingerCount() -> Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _deviceFingerCounts.values.max() ?? 0
    }

    static func getSessionPeakActiveTouches() -> Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _sessionPeakActiveTouches
    }

    /// Max age difference (seconds) between oldest and newest active finger for a valid click.
    static let maxClickFingerAgeSpread: TimeInterval = 0.15

    /// How long after a finger lift clicks stay blocked. Tap-to-click on an extra
    /// finger (e.g. 3 resting + 4th taps) emits the mouseDown right as that finger
    /// lifts; a deliberate click keeps every finger planted through the press.
    /// Finger *ages* can't be used for this — resting fingers intermittently drop
    /// out of the MT touch state and re-register, resetting their first-seen time.
    static let recentLiftClickBlock: TimeInterval = 0.25

    static func areClickTouchesSimultaneous() -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return areClickTouchesSimultaneousLocked()
    }

    fileprivate static func areClickTouchesSimultaneousLocked() -> Bool {
        let spread = _oldestFingerAge - _newestFingerAge
        return spread <= maxClickFingerAgeSpread
    }

    static func clickGestureMatchesFingerState(count: Int, peak: Int) -> Bool {
        guard count >= 3, peak >= count else { return false }
        stateLock.lock()
        defer { stateLock.unlock() }
        let now = ProcessInfo.processInfo.systemUptime
        if now - _lastFingerLiftTime < recentLiftClickBlock { return false }
        if count == peak { return true }
        return areClickTouchesSimultaneousLocked()
    }

    static var glideActiveTouches: Int32 {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _activeTouches }
        set { stateLock.lock(); defer { stateLock.unlock() }; _activeTouches = newValue }
    }

    static var glideClickFingerCount: Int32 {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _clickFingerCount }
        set { stateLock.lock(); defer { stateLock.unlock() }; _clickFingerCount = newValue }
    }

    static func resetGlobalMTState() {
        stateLock.lock()
        _deviceFingerCounts.removeAll(keepingCapacity: true)
        _sessionPeakActiveTouches = 0
        _activeTouches = 0
        _clickFingerCount = 0
        _lastMTTimestamp = 0
        _lastDispatchedCount = 0
        _acquisitionSequence = 0
        _hadLegacySessionTouches = false
        _fingerFirstSeen.removeAll(keepingCapacity: true)
        _oldestFingerAge = 0
        _newestFingerAge = 0
        _lastFingerLiftTime = 0
        _thumbTouching = false
        _trackPointAnchoredID = -1
        _edgeControlsStreaming = false
        edgeContactID = nil
        edgeContactRun &+= 1
        edgeContactDisqualified = false
        physicalSessions.removeAll(keepingCapacity: true)
        discreteFrames.removeAll(keepingCapacity: true)
        evictedDiscreteFrames = false
        discreteSessionEnd = nil
        lastTrackPointCount = 0
        trackPointNeedsMotion = false
        rejectedTrackPointSession = nil
        GLDTInvalidateSparseMotionSuppression()
        _bridgeGeneration &+= 1
        stateLock.unlock()

        frameDispatchLock.lock()
        pendingEnginePackets.removeAll(keepingCapacity: true)
        frameDispatchLock.unlock()
    }
}
let glideMTCallback: GLDTFrameCallback = { points, count, timestamp, sessionStartUptime, landingInterval, info, context in
    let generation = UInt64(UInt(bitPattern: context))
    guard generation == TouchTracker.currentBridgeGeneration() else { return }
    let received = ProcessInfo.processInfo.systemUptime
    let sampleUptime = landingInterval.isFinite && landingInterval >= 0
        ? min(received, sessionStartUptime + landingInterval) : received
    feedTrackPoint(points, count, timestamp, sessionStartUptime, sampleUptime, generation)
    feedEdgeControls(points, count, timestamp, sessionStartUptime, generation)
    feedSurfaceFeel(points, count, timestamp)
    let (discreteDelivery, discreteActive) = prepareDiscreteDelivery(
        points, count, timestamp, sessionStartUptime, landingInterval, sampleUptime, generation, info
    )

    var activeTouches: [GLDTouchPoint] = []
    var rawSumX: Float = 0
    var rawSumY: Float = 0
    var rawCentroidCount: Int = 0
    if let points = points, count > 0 {
        let n = Int(count)
        TouchTracker.stateLock.lock()
        let edge = TouchTracker._edgeMarginEnabled
        let m = TouchTracker._edgeMargin
        TouchTracker.stateLock.unlock()

        var rawValid: [GLDTouchPoint] = []
        rawValid.reserveCapacity(n)
        for i in 0..<n {
            let t = points[i]
            guard t.state >= 3 && t.state <= 4 else { continue }
            rawSumX += t.x
            rawSumY += t.y
            rawCentroidCount += 1
            if edge {
                if t.x < m.left || t.x > 1.0 - m.right || t.y < m.bottom || t.y > 1.0 - m.top { continue }
            }
            // Palm rejection: large contact size (palm or side of hand)
            if t.size > 2.5 { continue }
            if t.size > 2.0 && (t.x < 0.08 || t.x > 0.92) { continue }
            rawValid.append(t)
        }

        // Resting thumb rejection: bottom ~15% when multiple contacts are present
        var thumbDetected = false
        if rawValid.count >= 2 {
            var lowestIdx = -1
            var lowestY: Float = 1.0
            for (idx, touch) in rawValid.enumerated() {
                if touch.y < lowestY {
                    lowestY = touch.y
                    lowestIdx = idx
                }
            }
            if lowestIdx >= 0 && lowestY < 0.15 {
                var othersAreHigher = true
                for (idx, touch) in rawValid.enumerated() {
                    if idx == lowestIdx { continue }
                    if touch.y < 0.30 || (touch.y - lowestY) < 0.16 {
                        othersAreHigher = false
                        break
                    }
                }
                if othersAreHigher {
                    thumbDetected = true
                    for (idx, touch) in rawValid.enumerated() {
                        if idx != lowestIdx {
                            activeTouches.append(touch)
                        }
                    }
                } else {
                    activeTouches = rawValid
                }
            } else {
                activeTouches = rawValid
            }
        } else {
            activeTouches = rawValid
        }

        TouchTracker.stateLock.lock()
        TouchTracker._thumbTouching = thumbDetected
        TouchTracker.stateLock.unlock()
    }

    var sessionCX: Float? = nil
    var sessionCY: Float? = nil
    var isFilteredCentroid = false
    if activeTouches.count >= 3 {
        var sx: Float = 0, sy: Float = 0
        for t in activeTouches { sx += t.x; sy += t.y }
        sessionCX = sx / Float(activeTouches.count)
        sessionCY = sy / Float(activeTouches.count)
        isFilteredCentroid = true
    } else if rawCentroidCount > 0 {
        sessionCX = rawSumX / Float(rawCentroidCount)
        sessionCY = rawSumY / Float(rawCentroidCount)
    }
    TouchTracker.recordPhysicalSession(
        generation: generation,
        start: sessionStartUptime,
        sampleUptime: sampleUptime,
        activeCount: count,
        filteredCount: activeTouches.count,
        cx: sessionCX,
        cy: sessionCY,
        isFilteredCentroid: isFilteredCentroid
    )

    // Since the C-bridge abstracts devices and only opens the default one,
    // we use a dummy pointer to track its finger count.
    let dummyDevice = UnsafeMutableRawPointer(bitPattern: 1)!
    TouchTracker.updateDeviceFingerCount(device: dummyDevice, count: activeTouches.count)

    let activeCount = Int32(activeTouches.count)
    let nowTs = ProcessInfo.processInfo.systemUptime

    TouchTracker.stateLock.lock()
    let currentlyActive = TouchTracker._activeTouches
    let lockout = (nowTs - TouchTracker._lastKeyboardActivity) < TouchTracker.typingLockoutDelay
    TouchTracker.stateLock.unlock()

    // Typing lockout: if no touches were already active and keyboard was recently used,
    // suppress accidental wrist contact initiation.
    if currentlyActive == 0 && lockout && activeCount > 0 {
        return
    }

    TouchTracker.stateLock.lock()
    TouchTracker._acquisitionSequence &+= 1
    let sequence = TouchTracker._acquisitionSequence
    TouchTracker._lastMTTimestamp = nowTs

    var legacyFrame: TouchFrameData? = nil
    if activeCount == 0 {
        let hadTouches = TouchTracker._activeTouches > 0
        let hadLegacySession = TouchTracker._hadLegacySessionTouches
        if hadTouches {
            TouchTracker._activeTouches = 0
            TouchTracker._lastDispatchedCount = 0
            TouchTracker._fingerFirstSeen.removeAll(keepingCapacity: true)
            TouchTracker._oldestFingerAge = 0
            TouchTracker._newestFingerAge = 0
        }
        if count == 0 {
            TouchTracker._hadLegacySessionTouches = false
        }
        TouchTracker.stateLock.unlock()
        if hadTouches || (count == 0 && hadLegacySession) {
            legacyFrame = TouchFrameData(
                count: 0, cx: 0, cy: 0, spread: 0, coherence: 1,
                bridgeGeneration: generation,
                sessionStartUptime: sessionStartUptime,
                acquisitionUptime: sampleUptime,
                rawActiveCount: count,
                acquisitionSequence: sequence
            )
        }
    } else {
        let n = Int(activeCount)
        TouchTracker._hadLegacySessionTouches = true

        for touch in activeTouches {
            if TouchTracker._fingerFirstSeen[touch.identifier] == nil {
                TouchTracker._fingerFirstSeen[touch.identifier] = nowTs
            }
        }
        // Mutating the dictionary while iterating its own `keys` view forces a copy of
        // the storage mid-loop, on the multitouch thread, every frame a finger lifts.
        // Filtering in place says the same thing without one.
        if TouchTracker._fingerFirstSeen.count != activeTouches.count {
            TouchTracker._fingerFirstSeen = TouchTracker._fingerFirstSeen.filter { entry in
                activeTouches.contains { $0.identifier == entry.key }
            }
        }
        if let oldest = TouchTracker._fingerFirstSeen.values.min(),
           let newest = TouchTracker._fingerFirstSeen.values.max() {
            TouchTracker._oldestFingerAge = nowTs - oldest
            TouchTracker._newestFingerAge = nowTs - newest
        }

        let prevActiveTouches = TouchTracker._activeTouches
        TouchTracker._activeTouches = activeCount
        if activeCount < prevActiveTouches {
            TouchTracker._lastFingerLiftTime = nowTs
        }

        let skipDispatch = activeCount < 3 && activeCount == TouchTracker._lastDispatchedCount
        if !skipDispatch {
            TouchTracker._lastDispatchedCount = activeCount
        }
        TouchTracker.stateLock.unlock()

        if !skipDispatch {
            var sumX: Float = 0, sumY: Float = 0
            for i in 0..<n { sumX += activeTouches[i].x; sumY += activeTouches[i].y }
            let cx = sumX / Float(n)
            let cy = sumY / Float(n)

            var spread: Float = 0
            if n >= 3 {
                var s: Float = 0
                for i in 0..<n {
                    let dx = activeTouches[i].x - cx
                    let dy = activeTouches[i].y - cy
                    s += (dx * dx + dy * dy).squareRoot()
                }
                spread = s / Float(n)
            }

            var coherence: Float = 1.0
            if n >= 3 {
                let countFloat = Float(n)
                var sumVx: Float = 0
                var sumVy: Float = 0
                for i in 0..<n {
                    sumVx += activeTouches[i].vx
                    sumVy += activeTouches[i].vy
                }
                let meanVx = sumVx / countFloat
                let meanVy = sumVy / countFloat
                let meanMag = (meanVx * meanVx + meanVy * meanVy).squareRoot()

                var sumMag: Float = 0
                for i in 0..<n {
                    let vx = activeTouches[i].vx
                    let vy = activeTouches[i].vy
                    sumMag += (vx * vx + vy * vy).squareRoot()
                }
                let meanOfMags = sumMag / countFloat

                if meanOfMags > 0.001 {
                    coherence = meanMag / meanOfMags
                }
            }

            legacyFrame = TouchFrameData(
                count: activeCount, cx: cx, cy: cy, spread: spread, coherence: coherence,
                bridgeGeneration: generation,
                sessionStartUptime: sessionStartUptime,
                acquisitionUptime: sampleUptime,
                rawActiveCount: count,
                acquisitionSequence: sequence
            )
        }
    }

    TouchTracker.enqueueEnginePacket(
        discrete: discreteDelivery,
        legacy: legacyFrame,
        generation: generation,
        discreteActive: discreteActive
    )
}

/// Feeds the corner TrackPoint from the raw contact list, ahead of everything
/// the gesture pipeline does with the same frame.
///
/// Keep count transitions and all-up in order, even when the controller has
/// rejected a session. Candidate and driver IDs are resolved on the main
/// thread against this frame, never against an asynchronously published ID.
private func feedTrackPoint(_ points: UnsafePointer<GLDTouchPoint>?, _ count: Int32,
                            _ timestamp: TimeInterval, _ sessionStart: TimeInterval, _ sampleUptime: TimeInterval, _ generation: UInt64) {
    guard TouchTracker.needsTrackPointFrame(count: count, points: points, sessionStart: sessionStart, generation: generation) else { return }

    // The bridge already selected active contacts. Three or more only cancel.
    let first = count == 1 || count == 2 ? points.map { TrackPointSample($0[0]) } : nil
    let second = count == 2 ? points.map { TrackPointSample($0[1]) } : nil
    DispatchQueue.main.async {
        guard generation == TouchTracker.currentBridgeGeneration() else { return }
        TrackPointController.shared.ingest(first: first, second: second, contacts: Int(count),
                                          timestamp: timestamp, arrival: sampleUptime, sessionStart: sessionStart)
    }
}

/// Feeds Edge Controls from raw single-finger contact frames, ahead of
/// the gesture engine. Costs nothing when Edge Controls is off.
private func feedEdgeControls(_ points: UnsafePointer<GLDTouchPoint>?, _ count: Int32, _ timestamp: Double,
                              _ sessionStart: TimeInterval, _ generation: UInt64) {
    TouchTracker.stateLock.lock()
    guard TouchTracker._edgeControlsEnabled, generation == TouchTracker._bridgeGeneration else {
        TouchTracker.stateLock.unlock()
        return
    }
    // The C bridge already selected active contacts. The edge engine rejects
    // an off-edge landing for this ID until the next count or ID boundary.
    let loneTouch = count == 1 ? points?.pointee : nil
    let wasStreaming = TouchTracker._edgeControlsStreaming
    TouchTracker._edgeControlsStreaming = loneTouch != nil
    if TouchTracker.edgeContactID != loneTouch?.identifier {
        TouchTracker.edgeContactID = loneTouch?.identifier
        TouchTracker.edgeContactRun &+= 1
        TouchTracker.edgeContactDisqualified = false
    }
    let run = TouchTracker.edgeContactRun
    let shouldSend = (loneTouch != nil || wasStreaming) && !TouchTracker.edgeContactDisqualified
    TouchTracker.stateLock.unlock()
    guard shouldSend else { return }

    DispatchQueue.main.async {
        guard generation == TouchTracker.currentBridgeGeneration() else { return }
        if count == 1, GestureEngine.shared.discretePressSession == sessionStart { return }
        let disqualified = EdgeControlsController.shared.ingest(
            touch: loneTouch,
            contacts: Int(count),
            timestamp: timestamp
        )
        if disqualified {
            TouchTracker.stateLock.lock()
            if TouchTracker.edgeContactRun == run && TouchTracker._bridgeGeneration == generation {
                TouchTracker.edgeContactDisqualified = true
            }
            TouchTracker.stateLock.unlock()
        }
    }
}

/// Feeds the surface-texture engine from raw contact frames, alongside the
/// TrackPoint and Edge Controls feeds. Costs nothing when surface feel is
/// off — `SurfaceFeelEngine.feed` early-outs on its cached snapshot.
private func feedSurfaceFeel(_ points: UnsafePointer<GLDTouchPoint>?,
                             _ count: Int32,
                             _ timestamp: Double) {
    SurfaceFeelEngine.feed(points: points, count: count, timestamp: timestamp)
}

/// Copies a safe raw-contact snapshot ahead of the ordinary 3+ finger edge filter
/// and returns its delivery handle so `glideMTCallback` can enqueue discrete and
/// filtered views together in strict acquisition order. Costs nothing when no
/// discrete rules are active.
private func prepareDiscreteDelivery(_ points: UnsafePointer<GLDTouchPoint>?, _ count: Int32,
                                     _ timestamp: TimeInterval, _ sessionStartUptime: TimeInterval,
                                     _ landingInterval: TimeInterval, _ sampleUptime: TimeInterval,
                                     _ generation: UInt64, _ info: GLDTFrameInfo) -> (delivery: DiscreteFrameDelivery?, discreteActive: Bool) {
    TouchTracker.stateLock.lock()
    defer { TouchTracker.stateLock.unlock() }
    let discreteActive = TouchTracker._discreteGesturesEnabled
    guard generation == TouchTracker._bridgeGeneration else { return (nil, discreteActive) }
    if (count == 1 || count == 2),
       (!discreteActive || TouchTracker.finishedDiscreteSession == sessionStartUptime),
       !TouchTracker.otherConsumersNeedMotion(count: count, sessionStart: sessionStartUptime) {
        GLDTAllowSparseMotionSuppression(sessionStartUptime, timestamp)
    }
    guard discreteActive, sessionStartUptime >= TouchTracker.discreteSettingsUptime else {
        return (nil, discreteActive)
    }

    // The C bridge has already selected states 3/4. Only the copy is capped.
    let stored = UnsafeBufferPointer(start: points, count: min(Int(count), ContactFrameSnapshot.maxStoredContacts))
    let contacts = stored.map {
        ContactSnapshot(id: $0.identifier, state: $0.state, x: $0.x, y: $0.y,
                        vx: $0.vx, vy: $0.vy, size: $0.size, pressure: $0.pressure)
    }
    let snapshot = ContactFrameSnapshot(
        bridgeGeneration: generation,
        timestamp: timestamp,
        sessionStartUptime: sessionStartUptime,
        hostUptime: sampleUptime,
        landingInterval: landingInterval,
        rawActiveCount: Int(count),
        contacts: contacts,
        sessionSequence: info.session_sequence, leadingContactMoved: info.leading_contact_moved,
        deviceSupportsForce: GLDTDeviceSupportsForce(),
        secondaryForceProfileSupported: GLDTDeviceSupportsCalibratedSecondaryForce()
    )
    let previous = TouchTracker.discreteFrames.last?.frame
    let redundant = (1...3).contains(count) && TouchTracker.finishedDiscreteSession == sessionStartUptime
        && previous?.sessionStartUptime == sessionStartUptime && previous?.rawActiveCount == Int(count)
        && previous?.contacts.elementsEqual(contacts, by: { $0.id == $1.id }) == true
    let delivery = DiscreteFrameDelivery(snapshot, isRedundantMotion: redundant)
    if count > 0 {
        if TouchTracker.discreteFrames.last?.frame.sessionStartUptime != sessionStartUptime {
            TouchTracker.discreteFrames.removeAll(keepingCapacity: true)
            TouchTracker.evictedDiscreteFrames = false
            TouchTracker.finishedDiscreteSession = nil
        } else if TouchTracker.discreteFrames.count >= 32 {
            TouchTracker.discreteFrames.removeFirst()
            TouchTracker.evictedDiscreteFrames = true
        }
        TouchTracker.discreteFrames.append(delivery)
        TouchTracker.discreteSessionEnd = nil
    } else {
        TouchTracker.discreteSessionEnd = sampleUptime
    }
    // Keep the exact timestamp, count and coordinates for HID correlation.
    // Only skip the trip to main after the recognizer has finished this session.
    return (redundant ? nil : delivery, true)
}
