import Foundation
import ApplicationServices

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

    static let stateLock = NSLock()
    private static let frameDispatchLock = NSLock()
    private static var pendingTerminalFrame: TouchFrameData?
    private static var pendingLatestFrame: TouchFrameData?
    private static var frameDispatchScheduled = false

    fileprivate static func enqueueFrame(_ frame: TouchFrameData) {
        frameDispatchLock.lock()
        if frame.count < 3 {
            pendingTerminalFrame = frame
            pendingLatestFrame = nil
        } else {
            pendingLatestFrame = frame
        }
        let shouldSchedule = !frameDispatchScheduled
        if shouldSchedule { frameDispatchScheduled = true }
        frameDispatchLock.unlock()

        if shouldSchedule {
            DispatchQueue.main.async { drainLatestFrame() }
        }
    }

    private static func drainLatestFrame() {
        frameDispatchLock.lock()
        let frame: TouchFrameData?
        if let terminal = pendingTerminalFrame {
            frame = terminal
            pendingTerminalFrame = nil
        } else {
            frame = pendingLatestFrame
            pendingLatestFrame = nil
        }
        frameDispatchLock.unlock()

        if let frame { GestureEngine.shared.onTouches(frame) }

        frameDispatchLock.lock()
        let hasPendingFrame = pendingTerminalFrame != nil || pendingLatestFrame != nil
        if !hasPendingFrame { frameDispatchScheduled = false }
        frameDispatchLock.unlock()

        if hasPendingFrame {
            DispatchQueue.main.async { drainLatestFrame() }
        }
    }

    fileprivate static var _deviceFingerCounts: [UnsafeMutableRawPointer: Int] = [:]
    fileprivate static var _sessionPeakActiveTouches: Int = 0
    fileprivate static var _fingerFirstSeen: [Int32: TimeInterval] = [:]
    fileprivate static var _activeTouches: Int32 = 0
    fileprivate static var _clickFingerCount: Int32 = 0
    fileprivate static var _lastMTTimestamp: TimeInterval = 0
    fileprivate static var _lastDispatchedCount: Int32 = 0
    fileprivate static var _oldestFingerAge: Double = 0
    fileprivate static var _newestFingerAge: Double = 0
    fileprivate static var _lastFingerLiftTime: TimeInterval = 0

    fileprivate static var _edgeMarginEnabled: Bool = false
    fileprivate static var _edgeMargin: EdgeMargin = EdgeMargin(left: 0, right: 0, top: 0, bottom: 0)

    static func updateTuningCache(edgeMarginEnabled: Bool, edgeMargin: EdgeMargin) {
        stateLock.lock()
        defer { stateLock.unlock() }
        _edgeMarginEnabled = edgeMarginEnabled
        _edgeMargin = edgeMargin
    }

    fileprivate static var _trackPointEnabled: Bool = false
    fileprivate static var _trackPointMode: TrackPointActivationMode = .twoFingerHold
    /// The single corner that anchors the stick. Scrolling is a second finger on
    /// the pad, not a second corner, so one zone covers both modes.
    fileprivate static var _trackPointZone: TrackpadZone = .bottomRight
    fileprivate static var _trackPointReach: Float = 0.16
    /// Identifier of the contact the TrackPoint is following, or -1. Keeps frames
    /// flowing for that one finger even after others join — so a second finger can
    /// tap-to-click or scroll without dropping the session, and so the controller
    /// still hears the lift of a contact it has already disqualified.
    fileprivate static var _trackPointAnchoredID: Int32 = -1
    fileprivate static var _trackPointStreaming: Bool = false

    static func updateTrackPointCache(enabled: Bool,
                                      mode: TrackPointActivationMode,
                                      zone: TrackpadZone,
                                      reach: Float) {
        stateLock.lock()
        defer { stateLock.unlock() }
        _trackPointEnabled = enabled
        _trackPointMode = mode
        _trackPointZone = zone
        _trackPointReach = reach
        if !enabled {
            _trackPointAnchoredID = -1
            _trackPointStreaming = false
        }
    }

    static var trackPointAnchoredID: Int32 {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _trackPointAnchoredID }
        set { stateLock.lock(); defer { stateLock.unlock() }; _trackPointAnchoredID = newValue }
    }

    fileprivate static var _edgeControlsEnabled: Bool = false
    fileprivate static var _edgeControlsStreaming: Bool = false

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
        _edgeControlsEnabled = enabled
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
    fileprivate static var discreteSessionStart: TimeInterval?
    fileprivate static var discreteSingleContactID: Int32?
    fileprivate static var discreteSessionEnd: TimeInterval?
    fileprivate static var discreteSettingsUptime: TimeInterval = 0

    /// AppKit timestamps and these contact bounds use host uptime. Keep the
    /// closed interval through lift so pressure can still cancel a queued Tap.
    static func discreteSession(at uptime: TimeInterval) -> (generation: UInt64, start: TimeInterval)? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard uptime.isFinite, let start = discreteSessionStart, uptime >= start,
              uptime <= (discreteSessionEnd ?? .infinity) else { return nil }
        return (_bridgeGeneration, start)
    }

    static func isLiveHold(_ schedule: DiscreteHoldSchedule) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _bridgeGeneration == schedule.bridgeGeneration && discreteSessionStart == schedule.sessionStartUptime
            && discreteSessionEnd == nil && discreteSingleContactID == schedule.contactID
    }

    static func currentBridgeGeneration() -> UInt64 {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _bridgeGeneration
    }

    @discardableResult
    static func advanceBridgeGeneration() -> UInt64 {
        stateLock.lock()
        defer { stateLock.unlock() }
        _bridgeGeneration &+= 1
        discreteSessionStart = nil
        return _bridgeGeneration
    }

    static func updateDiscreteGestureCache(enabled: Bool, since uptime: TimeInterval) {
        stateLock.lock()
        defer { stateLock.unlock() }
        _discreteGesturesEnabled = enabled
        discreteSettingsUptime = uptime
        discreteSessionStart = nil
    }

    // MARK: Surface feel cache

    fileprivate static var _surfaceFeelSnapshot = SurfaceFeelSnapshot()

    /// Refreshes the MT-thread snapshot. Called from
    /// `SurfaceFeelEngine.settingsDidChange()`.
    static func updateSurfaceFeelCache(_ snapshot: SurfaceFeelSnapshot) {
        stateLock.lock()
        defer { stateLock.unlock() }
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
        _fingerFirstSeen.removeAll(keepingCapacity: true)
        _oldestFingerAge = 0
        _newestFingerAge = 0
        _lastFingerLiftTime = 0
        _trackPointAnchoredID = -1
        _trackPointStreaming = false
        _edgeControlsStreaming = false
        discreteSessionStart = nil
        _bridgeGeneration &+= 1
        stateLock.unlock()

        frameDispatchLock.lock()
        pendingTerminalFrame = nil
        pendingLatestFrame = nil
        frameDispatchLock.unlock()
    }
}
let glideMTCallback: GLDTFrameCallback = { points, count, timestamp, sessionStartUptime, context in
    let generation = UInt64(UInt(bitPattern: context))
    guard generation == TouchTracker.currentBridgeGeneration() else { return }
    feedTrackPoint(points, count, generation)
    feedEdgeControls(points, count, timestamp, generation)
    feedSurfaceFeel(points, count, timestamp)
    feedDiscreteGestures(points, count, timestamp, sessionStartUptime, generation)

    var activeTouches: [GLDTouchPoint] = []
    if let points = points, count > 0 {
        let n = Int(count)
        activeTouches.reserveCapacity(n)
        TouchTracker.stateLock.lock()
        let edge = TouchTracker._edgeMarginEnabled
        let m = TouchTracker._edgeMargin
        TouchTracker.stateLock.unlock()

        for i in 0..<n {
            let t = points[i]
            guard t.state >= 3 && t.state <= 4 else { continue }
            if edge {
                if t.x < m.left || t.x > 1.0 - m.right || t.y < m.bottom || t.y > 1.0 - m.top { continue }
            }
            activeTouches.append(t)
        }
    }

    // Since the C-bridge abstracts devices and only opens the default one,
    // we use a dummy pointer to track its finger count.
    let dummyDevice = UnsafeMutableRawPointer(bitPattern: 1)!
    TouchTracker.updateDeviceFingerCount(device: dummyDevice, count: activeTouches.count)

    let activeCount = Int32(activeTouches.count)
    let nowTs = ProcessInfo.processInfo.systemUptime

    TouchTracker.stateLock.lock()
    TouchTracker._lastMTTimestamp = nowTs

    guard activeCount > 0 else {
        let hadTouches = TouchTracker._activeTouches > 0
        if hadTouches {
            TouchTracker._activeTouches = 0
            TouchTracker._lastDispatchedCount = 0
            TouchTracker._fingerFirstSeen.removeAll(keepingCapacity: true)
            TouchTracker._oldestFingerAge = 0
            TouchTracker._newestFingerAge = 0
        }
        TouchTracker.stateLock.unlock()
        if hadTouches {
            TouchTracker.enqueueFrame(
                TouchFrameData(count: 0, cx: 0, cy: 0, spread: 0, coherence: 1)
            )
        }
        return
    }

    let n = Int(activeCount)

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

    if skipDispatch { return }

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

    let frameData = TouchFrameData(count: activeCount, cx: cx, cy: cy, spread: spread, coherence: coherence)
    TouchTracker.enqueueFrame(frameData)
}

/// Feeds the corner TrackPoint from the raw contact list, ahead of everything
/// the gesture pipeline does with the same frame.
///
/// Deliberately independent of `TouchFrameData`: it reads a single contact,
/// which no gesture rule ever matches, and it runs *before* the edge-margin
/// palm rejection — a stick anchored in the corner of the pad would otherwise
/// be filtered away by the very margin that protects swipes from stray thumbs.
///
/// Costs nothing when the feature is off, and nothing beyond a bounds check
/// when it's on but no finger is in the zone.
private func feedTrackPoint(_ points: UnsafePointer<GLDTouchPoint>?, _ count: Int32, _ generation: UInt64) {
    TouchTracker.stateLock.lock()
    let enabled      = TouchTracker._trackPointEnabled
    let mode         = TouchTracker._trackPointMode
    let zone         = TouchTracker._trackPointZone
    let reach        = TouchTracker._trackPointReach
    let anchoredID   = TouchTracker._trackPointAnchoredID
    let wasStreaming = TouchTracker._trackPointStreaming
    TouchTracker.stateLock.unlock()

    guard enabled else { return }

    var contacts = 0
    var s1: TrackPointSample?
    var s2: TrackPointSample?
    var anchored: TrackPointSample?
    if let points, count > 0 {
        for index in 0..<Int(count) {
            let touch = points[index]
            guard touch.state >= 3 && touch.state <= 4 else { continue }
            contacts += 1
            let sample = TrackPointSample(touch)
            if contacts == 1 { s1 = sample }
            else if contacts == 2 { s2 = sample }
            if touch.identifier == anchoredID { anchored = sample }
        }
    }

    var candidate: TrackPointSample?
    if contacts == 1, let s1 {
        switch mode {
        case .cornerZone:
            if zone.contains(x: s1.x, y: s1.y, reach: reach) { candidate = s1 }
        case .anywhere, .doubleTapHold:
            candidate = s1
        case .twoFingerHold:
            candidate = nil
        }
    }

    let streaming: Bool
    if anchoredID >= 0 {
        streaming = true
    } else {
        switch mode {
        case .cornerZone, .anywhere, .doubleTapHold:
            streaming = candidate != nil
        case .twoFingerHold:
            streaming = contacts == 2 || (wasStreaming && contacts == 1)
        }
    }

    guard streaming || wasStreaming else { return }

    TouchTracker.stateLock.lock()
    TouchTracker._trackPointStreaming = streaming
    TouchTracker.stateLock.unlock()

    DispatchQueue.main.async {
        guard generation == TouchTracker.currentBridgeGeneration() else { return }
        TrackPointController.shared.ingest(
            candidate: candidate,
            tracked: anchored,
            sample1: s1,
            sample2: s2,
            contacts: contacts
        )
    }
}

/// Feeds Edge Controls from raw single-finger contact frames, ahead of
/// the gesture engine. Costs nothing when Edge Controls is off.
private func feedEdgeControls(_ points: UnsafePointer<GLDTouchPoint>?, _ count: Int32, _ timestamp: Double,
                              _ generation: UInt64) {
    TouchTracker.stateLock.lock()
    let enabled = TouchTracker._edgeControlsEnabled
    let wasStreaming = TouchTracker._edgeControlsStreaming
    TouchTracker.stateLock.unlock()

    guard enabled else { return }

    var contacts = 0
    var loneTouch: GLDTouchPoint?
    if let points, count > 0 {
        for index in 0..<Int(count) {
            let touch = points[index]
            guard touch.state >= 3 && touch.state <= 4 else { continue }
            contacts += 1
            if contacts == 1 { loneTouch = touch }
        }
    }

    let streaming = contacts == 1
    guard streaming || wasStreaming else { return }

    TouchTracker.stateLock.lock()
    TouchTracker._edgeControlsStreaming = streaming
    TouchTracker.stateLock.unlock()

    DispatchQueue.main.async {
        guard generation == TouchTracker.currentBridgeGeneration() else { return }
        EdgeControlsController.shared.ingest(
            touch: loneTouch,
            contacts: contacts,
            timestamp: timestamp
        )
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
/// and feeds `GestureEngine`'s discrete gesture recognizer. Costs nothing when no
/// discrete low-finger rules are active.
private func feedDiscreteGestures(_ points: UnsafePointer<GLDTouchPoint>?, _ count: Int32,
                                  _ timestamp: TimeInterval, _ sessionStartUptime: TimeInterval,
                                  _ generation: UInt64) {
    TouchTracker.stateLock.lock()
    defer { TouchTracker.stateLock.unlock() }
    guard TouchTracker._discreteGesturesEnabled, generation == TouchTracker._bridgeGeneration,
          sessionStartUptime >= TouchTracker.discreteSettingsUptime else { return }

    // The C bridge has already selected states 3/4. Only the copy is capped.
    let stored = UnsafeBufferPointer(start: points, count: min(Int(count), ContactFrameSnapshot.maxStoredContacts))
    let contacts = stored.map {
        ContactSnapshot(id: $0.identifier, state: $0.state, x: $0.x, y: $0.y,
                        vx: $0.vx, vy: $0.vy, size: $0.size)
    }
    TouchTracker.discreteSessionStart = sessionStartUptime
    TouchTracker.discreteSingleContactID = count == 1 ? contacts[0].id : nil
    TouchTracker.discreteSessionEnd = count == 0 ? ProcessInfo.processInfo.systemUptime : nil
    let snapshot = ContactFrameSnapshot(bridgeGeneration: generation, timestamp: timestamp,
                                        sessionStartUptime: sessionStartUptime,
                                        rawActiveCount: Int(count), contacts: contacts)
    DispatchQueue.main.async {
        GestureEngine.shared.onDiscreteTouchFrame(snapshot)
    }
}
