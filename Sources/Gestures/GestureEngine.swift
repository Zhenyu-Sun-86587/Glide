import Cocoa
import CoreGraphics
import ApplicationServices

// ─────────────────────────────────────────────
// MARK: - GestureEngine
// ─────────────────────────────────────────────

final class GestureEngine {

    // MARK: - Components
    private(set) var inputManager: GestureInputManager!
    private(set) var processor: GestureProcessor!
    
    // MARK: - State
    private(set) var phase: GesturePhase = .idle
    private var reciprocalToken: ReciprocalToken?
    private var escapeMonitorLocal: Any?
    private var escapeMonitorGlobal: Any?
    /// Direction + finger count of the most recently fired swipe rule.
    /// Used to detect back-to-back same-direction gestures (toggles) so we don't
    /// leave a stale reciprocal token pointing the other way.
    private var lastFiredSwipe: (fingers: Int, direction: GestureDirection)?
    private(set) var isRunning = false
    
    var lastStepTime: TimeInterval = 0
    private lazy var keyEventSource = CGEventSource(stateID: .hidSystemState)

    private struct PhysicalSessionKey: Equatable {
        let bridgeGeneration: UInt64
        let sessionStartUptime: TimeInterval
    }

    /// macOS accessibility zoom is "double-tap three fingers, then drag". A brief,
    /// motionless 3-finger tap followed by an immediate 3-finger re-touch is that
    /// zoom drag — the whole second touch session must not trigger any gesture.
    private var touchSessionStart: (time: TimeInterval, cx: Float, cy: Float, spread: Float, sessionKey: PhysicalSessionKey?)?
    private var touchSessionMovement: Float = 0
    private var touchSessionSpreadDelta: Float = 0
    private var touchSessionHadDiscreteAction = false
    /// Set when raw count drops below 3 mid-session. A monotonic staggered lift (3->2->0)
    /// stays eligible as a brief 3-finger zoom tap; a rebound (3->2->3 without all-up) disqualifies it (M5).
    private var touchSessionDroppedBelowThree = false
    private var zoomTapPeakCount = 0
    private var lastThreeFingerTapEnd: TimeInterval = 0
    private var lastThreeFingerTapSessionKey: PhysicalSessionKey?
    private var isSystemZoomSession = false
    /// Longest contact still considered a "tap" (system double-tap taps are ~0.1s).
    private let tapMaxDuration: TimeInterval = 0.25
    /// Max centroid travel (normalized) for a contact to count as a tap.
    private let tapMaxMovement: Float = 0.025
    /// Max radial spread drift (normalized) for a 3+ finger contact to count as motionless
    /// for Hold or system zoom double-tap classification (M5).
    private let tapMaxSpreadDelta: Float = 0.015
    /// Max gap between tap release and the zoom drag's re-touch.
    private let doubleTapWindow: TimeInterval = 0.4

    private struct PendingLegacyClick {
        let cycleID: UInt64
        let rule: GestureRule
        let fingers: Int
        let sessionKey: PhysicalSessionKey?
        let downUptime: TimeInterval
        let cx: Float
        let cy: Float
        let modifiers: CapturedModifiers
        let capturedZoom: NativeZoomCapture
        var timeout: DispatchWorkItem?
    }

    private struct LegacySessionSnapshot {
        let key: PhysicalSessionKey
        var cx: Float
        var cy: Float
        var simultaneous: Bool
    }

    private struct CompletedLegacyPress {
        let key: PhysicalSessionKey?
        let downUptime: TimeInterval
        let endUptime: TimeInterval
    }

    /// Deferred normal clicks keyed by originating session & press-cycle identity so
    /// an async release from session A can never overwrite, flush, or claim session B.
    private var pendingClicks: [PendingLegacyClick] = []
    private var nextLegacyClickCycleID: UInt64 = 0
    /// Bounded recent 3+ finger session snapshots (centroid & simultaneity) so a delayed
    /// Force Click from session A ALWAYS resolves session A's corner, never session B's (#2).
    private var legacySessionHistory: [LegacySessionSnapshot] = []
    /// Physical sessions and press intervals whose legacy Click/Force Click has already
    /// dispatched, guaranteeing one-shot mutual exclusion regardless of release vs stage-2 order (#2).
    private var completedLegacyClickSessions: [PhysicalSessionKey] = []
    private var completedLegacyPresses: [CompletedLegacyPress] = []
    /// Upper bound before a deferred click is force-flushed as a normal click.
    private let pendingClickSafetyTimeout: TimeInterval = 0.7

    /// Pending Tap & Hold — fires when fingers rest motionless past tapHoldDuration.
    private var holdWorkItem: DispatchWorkItem?
    private var holdArmedFingerCount = 0
    private var holdSessionKey: PhysicalSessionKey?
    private var holdStartCentroid: (x: Float, y: Float)?
    private var holdStartSpread: Float = 0
    private var holdMaxMovement: Float = 0
    private var holdMaxSpreadDelta: Float = 0
    /// Once Hold is disqualified by motion, radial spread, or ownership in a physical
    /// session, never re-arm it again until true raw all-up / a new physical session (M5).
    private var holdDisqualifiedSession: PhysicalSessionKey?
    private var holdDisqualifiedFallback = false
    private var truncatedChordSession: PhysicalSessionKey?

    /// Discrete low-finger recognizer (Stage 1: 1-finger corner Tap/Hold;
    /// Stage 2: 1-finger corner Click/Force Click & 2-finger Force Click;
    /// Stage 3: 2-finger & 3-finger Pinch/Spread).
    private let discreteRecognizer = DiscreteGestureRecognizer()
    // A HID transition can reach main just before MT publishes the corresponding
    // frame. Retain only a short, bounded set and replay by the original timestamp.
    private var pendingInput: [(input: DiscreteInput, uptime: TimeInterval, diagnose: Bool)] = []
    private var inputFlush: DispatchWorkItem?
    private(set) var discretePressSession: TimeInterval?
    private var loggedSession: TimeInterval?
    private var loggedCount = -1
    private var discreteSettingsUptime: TimeInterval = 0
    private struct PendingTap {
        let doubleRule: GestureRule
        let singleRule: GestureRule?
        let center: SIMD2<Float>
        let release: TimeInterval
        let sequence: UInt64
        let modifiersAtLift: CapturedModifiers
        var nextStart: TimeInterval?
        var timeout: DispatchWorkItem?
    }
    private static let chordDoubleTapGap: TimeInterval = 0.35
    private var pendingTap: PendingTap?
    var testTrackpadZoomEnabled: Bool?
    private static let accessibilityPreferences = UserDefaults(suiteName: "com.apple.universalaccess")
    private var reservesThreeFingerTap: Bool {
        testTrackpadZoomEnabled ?? (Self.accessibilityPreferences?.bool(forKey: "closeViewTrackpadGestureZoomEnabled") == true)
    }

    private var discreteHoldWorkItem: DispatchWorkItem?
    private var discretePressTimeoutWorkItem: DispatchWorkItem?
    /// Snapshot of the intended fullscreen target captured at press onset before
    /// a forwarded native click can alter window focus.
    private var capturedFullscreenTarget: AXUIElement?
    /// Earliest-press-onset Native Zoom captures keyed by physical session / cycle
    /// so a forwarded native click shifting focus to sibling B never retargets Zoom (#1, #3).
    private var discretePressZoomCaptures: [(uptime: TimeInterval, sessionStart: TimeInterval?, capture: NativeZoomCapture)] = []
    private var legacySessionZoomCaptures: [(key: PhysicalSessionKey, capture: NativeZoomCapture)] = []
    /// Physical-session latch set once a discrete binding takes ownership,
    /// released ONLY on matching raw all-up or generation reset — never on filtered edge excursions (H2).
    private var discreteClaimedSession: PhysicalSessionKey?
    /// Symmetric physical-session latch once a legacy 3+ finger gesture commits, preventing
    /// a second legacy or discrete action across filtered edge-margin excursions (H2).
    private var legacyClaimedThreeFingerSession: PhysicalSessionKey?
    private var currentActiveSessionKey: PhysicalSessionKey?

    // Offline self-test seams (`--test-discrete-gestures` only; nil/false in production).
    var testActionObserver: ((GestureRule, String, Int) -> Void)?
    var testContinuousActionObserver: ((GestureAction) -> Void)?
    var testBypassAXTrust = false
    var testBundleIDOverride: String?
    var testModifiersOverride: CapturedModifiers?
    var testCurrentVerticalScale: Float { discreteRecognizer.configuration.verticalScale }
    var testHasDiscreteThreeFingerClaim: Bool { discreteClaimedSession != nil }
    var testHasLegacyThreeFingerClaim: Bool { legacyClaimedThreeFingerSession != nil }
    var testIsSystemZoomSession: Bool { isSystemZoomSession }
    var testIsHoldArmed: Bool { holdWorkItem != nil }
    func testSetSwitchingAppsPhase(fingerCount: Int = 3) {
        let dummy = SwitcherData(
            refX: 0.5, refY: 0.5, index: 0, windowIndex: 0,
            fingerCount: fingerCount, apps: [], windowsByApp: [],
            finderIndex: nil, effectiveMin: 0, effectiveMax: 0, usesCustomOverlay: true
        )
        phase = .switchingApps(dummy)
        if let key = currentActiveSessionKey {
            legacyClaimedThreeFingerSession = key
        }
        updateObservableState()
    }

    // MARK: - Observable state
    private(set) var currentPhaseName: String = "Idle"
    private var appNapActivity: NSObjectProtocol? = nil
    private(set) var currentFingerCount: Int = 0
    private(set) var isReciprocalActive: Bool = false
    private(set) var currentCentroidX: Float = 0.5
    private(set) var currentCentroidY: Float = 0.5

    var onStateChange: (() -> Void)?

    private init() {}
    
    static let shared: GestureEngine = {
        let instance = GestureEngine()
        instance.inputManager = GestureInputManager(engine: instance)
        instance.processor = GestureProcessor(engine: instance)
        return instance
    }()

    // MARK: - Lifecycle

    func start() {
        guard ControlAccess.read().canStart else { return }
        guard !isRunning else { return }

        TouchTracker.resetGlobalMTState()
        phase = .idle
        reciprocalToken = nil
        removeEscapeMonitors()
        lastFiredSwipe = nil
        clearAllPendingClicks()
        legacySessionHistory.removeAll(keepingCapacity: true)
        completedLegacyClickSessions.removeAll(keepingCapacity: true)
        completedLegacyPresses.removeAll(keepingCapacity: true)
        discretePressZoomCaptures.removeAll(keepingCapacity: true)
        legacySessionZoomCaptures.removeAll(keepingCapacity: true)
        WindowTargeting.shared.cancelPendingNativeZoom()
        inputManager?.resetLegacyForceDedup()
        cancelHoldTimer()
        cancelDiscreteHoldTimer()
        cancelDiscretePressTimeout()
        touchSessionStart = nil
        touchSessionMovement = 0
        touchSessionSpreadDelta = 0
        touchSessionHadDiscreteAction = false
        touchSessionDroppedBelowThree = false
        lastThreeFingerTapEnd = 0
        lastThreeFingerTapSessionKey = nil
        isSystemZoomSession = false
        holdDisqualifiedSession = nil
        holdDisqualifiedFallback = false
        discreteClaimedSession = nil
        legacyClaimedThreeFingerSession = nil
        currentActiveSessionKey = nil

        TouchTracker.updateTuningCache(edgeMarginEnabled: Settings.shared.tuning.edgeMarginEnabled,
                                        edgeMargin: Settings.shared.tuning.edgeMargin)
        TrackPointController.shared.applySettings()
        EdgeControlsController.shared.applySettings()
        syncDiscreteGestureSettings()
        SurfaceFeelEngine.settingsDidChange()
        inputManager.setupTaps()
        inputManager.setDiscreteInputObservation(
            pressure: discreteRecognizer.capabilities.observesPressureInput,
            pressActions: discreteRecognizer.capabilities.observesPressActions
        )
        guard inputManager.tapsReady else {
            inputManager.teardownTaps()
            inputManager.removeMonitors()
            AppLogger.diagnostic("[Engine] Input ports unavailable")
            return
        }
        MultitouchBridge.shared.start(callback: glideMTCallback)
        refreshTrackpadAspectScale()
        HapticEngine.shared.syncActuator(preferredDeviceID: GLDTGetActiveDeviceID())
        inputManager.installMonitors()
        AppSwitcherState.shared.startMRUTracking()

        isRunning = true
        if appNapActivity == nil {
            appNapActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .latencyCritical],
                reason: "Glide Realtime Gesture Engine"
            )
        }
        updateObservableState()
        AppLogger.diagnostic("[Engine] Started")
        AppLogger.logDiagnosticSnapshot(reason: "Engine started")
    }

    /// Backstop for the input paths macOS can take away without telling anyone: the
    /// event taps, and the multitouch device, which a sleep/wake cycle can leave
    /// stopped or holding a handle the hardware no longer answers.
    func checkHealth() {
        guard isRunning else { return }
        inputManager.checkHealth()
        guard !MultitouchBridge.shared.isDeviceRunning else { return }
        AppLogger.diagnostic("[Engine] Multitouch device not running — rebuilding")
        let nextGeneration = TouchTracker.advanceBridgeGeneration()
        TrackPointController.shared.reset()
        EdgeControlsController.shared.reset()
        cancelDiscreteHoldTimer()
        cancelDiscretePressTimeout()
        resetDiscreteInput()
        loggedSession = nil
        discreteRecognizer.reset(newBridgeGeneration: nextGeneration)
        MultitouchBridge.shared.restart(callback: glideMTCallback)
        refreshTrackpadAspectScale()
        HapticEngine.shared.syncActuator(preferredDeviceID: GLDTGetActiveDeviceID())
    }

    /// Starts an isolated offline replay session for `--test-discrete-gestures`
    /// without installing platform event taps, AppKit monitors, or touching real hardware.
    func startOfflineTestSession() {
        guard !isRunning else { return }
        TouchTracker.resetGlobalMTState()
        phase = .idle
        reciprocalToken = nil
        lastFiredSwipe = nil
        clearAllPendingClicks()
        legacySessionHistory.removeAll(keepingCapacity: true)
        completedLegacyClickSessions.removeAll(keepingCapacity: true)
        completedLegacyPresses.removeAll(keepingCapacity: true)
        discretePressZoomCaptures.removeAll(keepingCapacity: true)
        legacySessionZoomCaptures.removeAll(keepingCapacity: true)
        WindowTargeting.shared.cancelPendingNativeZoom()
        inputManager?.resetLegacyForceDedup()
        cancelHoldTimer()
        cancelDiscreteHoldTimer()
        cancelDiscretePressTimeout()
        resetDiscreteInput()
        touchSessionStart = nil
        touchSessionMovement = 0
        touchSessionSpreadDelta = 0
        touchSessionHadDiscreteAction = false
        touchSessionDroppedBelowThree = false
        lastThreeFingerTapEnd = 0
        lastThreeFingerTapSessionKey = nil
        isSystemZoomSession = false
        holdDisqualifiedSession = nil
        holdDisqualifiedFallback = false
        TouchTracker.updateTuningCache(edgeMarginEnabled: Settings.shared.tuning.edgeMarginEnabled,
                                        edgeMargin: Settings.shared.tuning.edgeMargin)
        syncDiscreteGestureSettings()
        refreshTrackpadAspectScale()
        testBypassAXTrust = true
        isRunning = true
    }

    func stopOfflineTestSession() {
        cancelHoldTimer()
        cancelDiscreteHoldTimer()
        cancelDiscretePressTimeout()
        clearAllPendingClicks()
        resetDiscreteInput()
        TouchTracker.resetGlobalMTState()
        phase = .idle
        reciprocalToken = nil
        lastFiredSwipe = nil
        touchSessionStart = nil
        touchSessionMovement = 0
        touchSessionSpreadDelta = 0
        touchSessionHadDiscreteAction = false
        touchSessionDroppedBelowThree = false
        lastThreeFingerTapEnd = 0
        lastThreeFingerTapSessionKey = nil
        isSystemZoomSession = false
        holdDisqualifiedSession = nil
        holdDisqualifiedFallback = false
        legacySessionHistory.removeAll(keepingCapacity: true)
        completedLegacyClickSessions.removeAll(keepingCapacity: true)
        completedLegacyPresses.removeAll(keepingCapacity: true)
        discretePressZoomCaptures.removeAll(keepingCapacity: true)
        legacySessionZoomCaptures.removeAll(keepingCapacity: true)
        WindowTargeting.shared.cancelPendingNativeZoom()
        inputManager?.resetLegacyForceDedup()
        loggedSession = nil
        discreteRecognizer.reset(newBridgeGeneration: TouchTracker.currentBridgeGeneration())
        testActionObserver = nil
        testContinuousActionObserver = nil
        testBypassAXTrust = false
        testBundleIDOverride = nil
        testModifiersOverride = nil
        isRunning = false
    }

    func stop(cancelActions: Bool = false) {
        guard isRunning else { return }

        if cancelActions {
            if case .switchingApps = phase { cancelAppSwitcher() }
            phase = .idle
        }
        finishIfNeeded()
        TrackPointController.shared.engineWillStop()
        EdgeControlsController.shared.reset()
        MultitouchBridge.shared.stop()
        inputManager.teardownTaps()
        inputManager.removeMonitors()

        TouchTracker.resetGlobalMTState()
        reciprocalToken = nil
        removeEscapeMonitors()
        lastStepTime = 0
        clearAllPendingClicks()
        legacySessionHistory.removeAll(keepingCapacity: true)
        completedLegacyClickSessions.removeAll(keepingCapacity: true)
        completedLegacyPresses.removeAll(keepingCapacity: true)
        discretePressZoomCaptures.removeAll(keepingCapacity: true)
        legacySessionZoomCaptures.removeAll(keepingCapacity: true)
        WindowTargeting.shared.cancelPendingNativeZoom()
        inputManager?.resetLegacyForceDedup()
        cancelHoldTimer()
        cancelDiscreteHoldTimer()
        cancelDiscretePressTimeout()
        resetDiscreteInput()
        loggedSession = nil
        discreteRecognizer.reset(newBridgeGeneration: TouchTracker.currentBridgeGeneration())
        isRunning = false
        if let activity = appNapActivity {
            ProcessInfo.processInfo.endActivity(activity)
            appNapActivity = nil
        }
        AppSwitcherState.shared.stopMRUTracking()
        updateObservableState()
        AppLogger.diagnostic("[Engine] Stopped")
    }

    // MARK: - Touch update

    /// Called by `TouchTracker` when queue saturation (>512 packets) forced evicting
    /// history. Always cancels un-committed candidates so dropped excursions cannot
    /// fabricate false matches; when a boundary/terminal was evicted (`droppedBoundary`),
    /// also finishes any displaced active owner (continuous swipe / App Switcher) cleanly (H3).
    func handleQueueOverflowResync(droppedBoundary: Bool = false,
                                   sessionBridgeGeneration: UInt64 = 0,
                                   sessionStartUptime: TimeInterval? = nil) {
        guard isRunning else { return }
        cancelHoldTimer()
        cancelDiscreteCandidate()
        pendingTap?.timeout?.cancel()
        pendingTap = nil
        let packetKey: PhysicalSessionKey? = {
            if sessionBridgeGeneration != 0, let s = sessionStartUptime, s > 0 {
                return PhysicalSessionKey(bridgeGeneration: sessionBridgeGeneration, sessionStartUptime: s)
            }
            return nil
        }()
        // Evicting motion history of the active physical session (e.g. a 3F centroid
        // excursion) must permanently disqualify Hold for that session so settling later
        // cannot re-arm Hold on truncated motion history (#6). Any brand-new physical
        // session clears `holdDisqualifiedSession` automatically on key change / all-up.
        if let key = packetKey ?? currentActiveSessionKey {
            holdDisqualifiedSession = key
            truncatedChordSession = key
            holdDisqualifiedFallback = false
        } else {
            holdDisqualifiedFallback = true
        }
        if droppedBoundary {
            finishIfNeeded()
            discreteClaimedSession = nil
            legacyClaimedThreeFingerSession = nil
            touchSessionStart = nil
            touchSessionDroppedBelowThree = false
            isSystemZoomSession = false
        } else {
            switch phase {
            case .candidate, .lockedSwipe:
                phase = .ignored
            default:
                break
            }
        }
        updateObservableState()
    }

    func onTouches(_ frame: TouchFrameData) {
        guard isRunning else { return }
        if frame.bridgeGeneration != 0, frame.bridgeGeneration != TouchTracker.currentBridgeGeneration() { return }
        // Use acquisition uptime when available so main-thread backlogs cannot distort
        // 3-finger tap duration or inter-tap zoom double-tap gaps (H3 / M5).
        let eventNow = frame.acquisitionUptime > 0 ? frame.acquisitionUptime : ProcessInfo.processInfo.systemUptime

        let frameKey: PhysicalSessionKey? = (frame.bridgeGeneration != 0 && frame.sessionStartUptime > 0)
            ? PhysicalSessionKey(bridgeGeneration: frame.bridgeGeneration, sessionStartUptime: frame.sessionStartUptime)
            : nil
        if frame.rawActiveCount == 0 {
            // The HID release or safety timer resolves a pending click. Raw
            // lift can precede delivery of the same press's deep-pressure event.
            if frameKey == nil || discreteClaimedSession == frameKey {
                discreteClaimedSession = nil
            }
            if frameKey == nil || legacyClaimedThreeFingerSession == frameKey {
                legacyClaimedThreeFingerSession = nil
            }
            if frameKey == nil || holdDisqualifiedSession == frameKey {
                holdDisqualifiedSession = nil
                holdDisqualifiedFallback = false
            }
            if frameKey == nil || currentActiveSessionKey == frameKey {
                currentActiveSessionKey = nil
            }
        } else if let frameKey {
            if discreteClaimedSession != frameKey {
                discreteClaimedSession = nil
            }
            if legacyClaimedThreeFingerSession != frameKey {
                legacyClaimedThreeFingerSession = nil
            }
            if holdDisqualifiedSession != frameKey {
                holdDisqualifiedSession = nil
                holdDisqualifiedFallback = false
            }
            currentActiveSessionKey = frameKey
        }

        let claimedByDiscrete = (frameKey != nil && discreteClaimedSession == frameKey)
            || (frameKey == nil && discreteClaimedSession != nil)
        let claimedByLegacy = (frameKey != nil && legacyClaimedThreeFingerSession == frameKey)
        let holdDisqualified = (frameKey != nil && holdDisqualifiedSession == frameKey)
            || (frameKey == nil && holdDisqualifiedFallback)

        if frame.count >= 3 {
            if let existing = touchSessionStart,
               frameKey != nil, existing.sessionKey != nil, existing.sessionKey != frameKey {
                // A brand-new physical session started without an intermediate filtered terminal.
                touchSessionStart = nil
                isSystemZoomSession = false
            }
            if touchSessionStart == nil {
                touchSessionStart = (time: eventNow, cx: frame.cx, cy: frame.cy, spread: frame.spread, sessionKey: frameKey)
                zoomTapPeakCount = Int(frame.rawActiveCount)
                touchSessionMovement = 0
                touchSessionSpreadDelta = 0
                touchSessionHadDiscreteAction = claimedByDiscrete
                touchSessionDroppedBelowThree = false
                // Re-touch right after a genuine prior-session 3-finger tap → system zoom drag.
                // Never invent a zoom retouch within the same physical session (M5).
                let isDifferentSession = (frameKey == nil || frameKey != lastThreeFingerTapSessionKey)
                let gap = eventNow - lastThreeFingerTapEnd
                isSystemZoomSession = frame.rawActiveCount == 3 && !claimedByDiscrete
                    && isDifferentSession
                    && lastThreeFingerTapEnd > 0
                    && gap >= 0
                    && gap < doubleTapWindow
                    && reservesThreeFingerTap
                if isSystemZoomSession {
                    phase = .ignored
                    discreteRecognizer.cancelThreeFingerPinch(reason: "system zoom session")
                }
            } else if let start = touchSessionStart {
                zoomTapPeakCount = max(zoomTapPeakCount, Int(frame.rawActiveCount))
                if touchSessionDroppedBelowThree {
                    // A 3 -> 2 -> 3 rebound without full lift is NOT a 3-finger tap (M5).
                    touchSessionHadDiscreteAction = true
                }
                let dx = frame.cx - start.cx, dy = frame.cy - start.cy
                touchSessionMovement = max(touchSessionMovement, (dx * dx + dy * dy).squareRoot())
                touchSessionSpreadDelta = max(touchSessionSpreadDelta, abs(frame.spread - start.spread))
                if claimedByDiscrete { touchSessionHadDiscreteAction = true }
            }
        } else if let start = touchSessionStart {
            if frame.rawActiveCount == 0 {
                // Genuine raw release (including brief staggered 3->2->0 lift) — was it a motionless 3-finger tap?
                let motionless = touchSessionMovement < tapMaxMovement
                    && touchSessionSpreadDelta < tapMaxSpreadDelta
                    && !touchSessionHadDiscreteAction
                    && !claimedByDiscrete
                let duration = eventNow - start.time
                let wasTap = zoomTapPeakCount == 3 && duration >= 0 && duration < tapMaxDuration && motionless
                lastThreeFingerTapEnd = wasTap ? eventNow : 0
                lastThreeFingerTapSessionKey = wasTap ? start.sessionKey : nil
                touchSessionStart = nil
                touchSessionMovement = 0
                touchSessionSpreadDelta = 0
                touchSessionHadDiscreteAction = false
                touchSessionDroppedBelowThree = false
                isSystemZoomSession = false
            } else if frame.rawActiveCount < 3 {
                // Monotonic staggered lift (3->2->0) stays eligible until all-up;
                // a rebound back to 3 without all-up will disqualify tap above (M5).
                touchSessionDroppedBelowThree = true
            }
            // Note: if `frame.rawActiveCount >= 3` and only filtered `frame.count < 3`
            // (a finger crossed an edge margin), keep `touchSessionStart` intact so
            // returning inside the margin never invents a system zoom retouch (M5).
        }

        // Leave events untouched while a contact could still be a zoom double-tap
        // (short + motionless) and during the zoom drag itself — suppressing the
        // taps starves the system recognizer and native zoom never triggers.
        let couldBeTap: Bool = {
            guard let start = touchSessionStart else { return false }
            let duration = eventNow - start.time
            return duration >= 0
                && duration < tapMaxDuration
                && touchSessionMovement < tapMaxMovement
                && touchSessionSpreadDelta < tapMaxSpreadDelta
                && !touchSessionHadDiscreteAction
                && !claimedByDiscrete
        }()
        // Tap stays active whenever 3+ fingers are down EXCEPT during the native
        // zoom drag, where every event must reach the system. In the initial
        // tap-detection window we keep the tap on but pass gesture-class events
        // (tapWindowActive) so the zoom double-tap is still recognized — while
        // scroll stays suppressed, so a swipe can't scrub video at gesture onset.
        inputManager.tapWindowActive = couldBeTap
        inputManager.setSuppressionActive(frame.count >= 3 && !isSystemZoomSession)
        currentFingerCount = Int(frame.count)

        // Tap & Hold: arm once per physical session when motionless; once cancelled by
        // movement, radial spread, non-simultaneity, or ownership, stay disqualified until
        // true raw all-up so Hold never re-arms after radial motion (M5).
        if frame.count >= 3 && !claimedByDiscrete && !claimedByLegacy && !isSystemZoomSession && !holdDisqualified {
            if Int(frame.count) != holdArmedFingerCount {
                if TouchTracker.areClickTouchesSimultaneous() {
                    armHoldTimer(fingerCount: Int(frame.count), cx: frame.cx, cy: frame.cy, spread: frame.spread, sessionKey: frameKey)
                } else {
                    cancelHoldTimer()
                    holdDisqualifiedSession = frameKey
                    holdDisqualifiedFallback = (frameKey == nil)
                }
            } else if holdArmedFingerCount > 0, let start = holdStartCentroid {
                let dx = frame.cx - start.x
                let dy = frame.cy - start.y
                holdMaxMovement = max(holdMaxMovement, (dx * dx + dy * dy).squareRoot())
                holdMaxSpreadDelta = max(holdMaxSpreadDelta, abs(frame.spread - holdStartSpread))
                if holdMaxMovement >= tapMaxMovement || holdMaxSpreadDelta >= tapMaxSpreadDelta {
                    cancelHoldTimer()
                    holdDisqualifiedSession = frameKey
                    holdDisqualifiedFallback = (frameKey == nil)
                }
            }
        } else {
            cancelHoldTimer()
        }

        if frame.count < 3 {
            TouchTracker.glideClickFingerCount = 0
            // Filtered count dropping below 3 (e.g. a finger crossing an edge margin)
            // may finish legacy tracking, but NEVER releases the physical session latch (H2).
            finishIfNeeded()
            updateObservableState()
            return
        }

        currentCentroidX = frame.cx
        currentCentroidY = frame.cy
        if let frameKey {
            let simultaneous = TouchTracker.areClickTouchesSimultaneous()
            if let idx = legacySessionHistory.lastIndex(where: { $0.key == frameKey }) {
                legacySessionHistory[idx].cx = frame.cx
                legacySessionHistory[idx].cy = frame.cy
                legacySessionHistory[idx].simultaneous = simultaneous
            } else {
                if legacySessionHistory.count >= 16 { legacySessionHistory.removeFirst() }
                legacySessionHistory.append(LegacySessionSnapshot(
                    key: frameKey, cx: frame.cx, cy: frame.cy, simultaneous: simultaneous
                ))
            }
        }

        if claimedByDiscrete {
            cancelHoldTimer()
            if case .fired = phase { } else { phase = .fired }
            updateObservableState()
            return
        }

        if claimedByLegacy {
            cancelHoldTimer()
            // Keep delivering updates to an already-active continuous swipe or App Switcher!
            // Only block starting a second legacy gesture after `.fired` or an edge reset.
            switch phase {
            case .continuousSwipe, .switchingApps:
                break
            default:
                if case .fired = phase { } else { phase = .fired }
                updateObservableState()
                return
            }
        }

        if TouchTracker.glideClickFingerCount >= 3 {
            touchSessionHadDiscreteAction = true
            discreteRecognizer.cancelThreeFingerPinch(reason: "legacy 3-finger physical press")
            return
        }

        if let nextPhase = processor.handleTouches(frame, phase: phase, tuning: Settings.shared.tuning) {
            phase = nextPhase
            if isLegacyThreeFingerClaimed {
                discreteRecognizer.cancelThreeFingerPinch(reason: "legacy 3-finger swipe committed")
                switch nextPhase {
                case .fired, .continuousSwipe, .switchingApps:
                    if let frameKey { legacyClaimedThreeFingerSession = frameKey }
                default:
                    break
                }
            }
            updateObservableState()
        }
    }

    // MARK: - Tap & Hold

    private func armHoldTimer(fingerCount n: Int, cx: Float, cy: Float, spread: Float, sessionKey: PhysicalSessionKey?) {
        holdWorkItem?.cancel()
        holdWorkItem = nil
        holdArmedFingerCount = n
        holdSessionKey = sessionKey
        holdStartCentroid = (x: cx, y: cy)
        holdStartSpread = spread
        holdMaxMovement = 0
        holdMaxSpreadDelta = 0
        guard GestureRuleResolver.hasHoldRule(fingers: n) else { return }
        let work = DispatchWorkItem { [weak self] in self?.fireHoldIfStillValid(fingerCount: n, expectedSession: sessionKey) }
        holdWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Settings.shared.tuning.tapHoldDuration, execute: work)
    }

    func cancelHoldTimer() {
        holdWorkItem?.cancel()
        holdWorkItem = nil
        holdArmedFingerCount = 0
        holdSessionKey = nil
        holdStartCentroid = nil
        holdStartSpread = 0
        holdMaxMovement = 0
        holdMaxSpreadDelta = 0
    }

    private func fireHoldIfStillValid(fingerCount n: Int, expectedSession: PhysicalSessionKey?) {
        holdWorkItem = nil
        guard isRunning,
              expectedSession == holdSessionKey,
              (expectedSession == nil || expectedSession == currentActiveSessionKey),
              TouchTracker.glideActiveTouches == Int32(n),
              TouchTracker.glideClickFingerCount == 0,
              MultitouchBridge.shared.lastButtonState == 0,
              NSEvent.pressedMouseButtons & 1 == 0,   // physical press → click/force-click path
              !isSystemZoomSession,
              discreteClaimedSession == nil,
              legacyClaimedThreeFingerSession == nil,
              (expectedSession == nil ? !holdDisqualifiedFallback : holdDisqualifiedSession != expectedSession),
              holdMaxMovement < tapMaxMovement,
              holdMaxSpreadDelta < tapMaxSpreadDelta else { return }
        switch phase {
        case .fired, .switchingApps, .continuousSwipe, .lockedSwipe: return
        default: break
        }
        guard let rule = GestureRuleResolver.bestRule(fingers: n, direction: .tapHold,
                                                      modifiers: captureModifiers()) else { return }
        if testActionObserver == nil { Haptic.forRule(rule) }   // the instant the hold is recognized
        fireClickRule(rule, label: "Hold", fingerCount: n, sessionKey: expectedSession)
    }

    // MARK: - Discrete low-finger gestures

    /// Syncs discrete gesture rule capabilities, tuning, TouchTracker gating, and
    /// MultitouchBridge minimum contact count whenever rules or tuning change.
    func syncDiscreteGestureSettings() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { self.syncDiscreteGestureSettings() }
            return
        }
        let capabilities = GestureRuleResolver.discreteGestureCapabilities()
        let tuning = Settings.shared.tuning
        // An edit may change only the action or a context filter, leaving the
        // zone sets identical. Require a fresh physical session for every edit.
        discreteSettingsUptime = ProcessInfo.processInfo.systemUptime
        cancelDiscreteHoldTimer()
        cancelDiscretePressTimeout()
        resetDiscreteInput()
        loggedSession = nil
        discreteRecognizer.reset(newBridgeGeneration: TouchTracker.currentBridgeGeneration())
        discreteRecognizer.capabilities = capabilities
        discreteRecognizer.configuration.singleFingerCornerMargin = tuning.singleFingerCornerMargin
        discreteRecognizer.configuration.forceClickMargin = tuning.forceClickMargin
        discreteRecognizer.configuration.holdDuration = tuning.tapHoldDuration
        refreshTrackpadAspectScale()
        if isRunning {
            inputManager.setDiscreteInputObservation(
                pressure: capabilities.observesPressureInput,
                pressActions: capabilities.observesPressActions
            )
        }
        TouchTracker.updateDiscreteGestureCache(enabled: capabilities.isActive, since: discreteSettingsUptime)
        MultitouchBridge.shared.updateMinimumContactCount()
        if Settings.shared.debugLoggingEnabled {
            AppLogger.diagnostic("[Diag] Discrete caps synced: tap=\(capabilities.tapZones.map(\.rawValue).sorted()) hold=\(capabilities.holdZones.map(\.rawValue).sorted()) click=\(capabilities.clickZones.map(\.rawValue).sorted()) force1=\(capabilities.forceClickZones.map(\.rawValue).sorted()) force2=\(capabilities.twoFingerForceZones.map(\.rawValue).sorted()) pinch2=\(capabilities.twoFingerPinch) spread2=\(capabilities.twoFingerSpread) pinch3=\(capabilities.threeFingerPinch) spread3=\(capabilities.threeFingerSpread) | cornerW=\(String(format: "%.2f", tuning.singleFingerCornerWidth)) cornerH=\(String(format: "%.2f", tuning.singleFingerCornerHeight)) vScale=\(String(format: "%.3f", discreteRecognizer.configuration.verticalScale))")
        }
    }

    private func refreshTrackpadAspectScale() {
        var surfaceW: Double = 0
        var surfaceH: Double = 0
        if GLDTGetSurfaceDimensions(&surfaceW, &surfaceH), surfaceW > 0, surfaceH > 0 {
            discreteRecognizer.configuration.verticalScale = Float(min(1.0, max(0.4, surfaceH / surfaceW)))
        } else {
            discreteRecognizer.configuration.verticalScale = 0.625
        }
    }

    private var isLegacyThreeFingerClaimed: Bool {
        switch phase {
        case .continuousSwipe, .switchingApps, .fired:
            return true
        case .lockedSwipe(let data):
            // `.lockedSwipe` is entered provisionally after 3 candidate frames even on tiny
            // landing drift (~0.003). Only treat Swipe as irrevocably owning the 3-finger
            // session once coherent translation reaches `initialThreshold` or locks speed (M2).
            if data.lockedSpeed != nil { return true }
            let moved = hypot(data.lastX - data.startX, data.lastY - data.startY)
            let spreadDelta = abs(data.prevSpread - data.initialSpread)
            return moved >= Settings.shared.tuning.initialThreshold && moved > spreadDelta * 1.25
        default:
            return false
        }
    }

    private func isAXTrustedOrTest() -> Bool {
        testBypassAXTrust || ControlAccess.hasGlobalControl
    }

    /// Resolves a matching rule for pinch/spread triggers ONCE before commit so the
    /// exact same rule and modifier snapshot is dispatched without double-lookup drift (M1).
    private func resolveCommittablePinchRule(for trigger: DiscreteGestureTrigger) -> GestureRule? {
        guard isRunning, isAXTrustedOrTest() else { return nil }
        if case .switchingApps = phase { return nil }
        let modifiers = captureModifiers()
        switch trigger {
        case .pinch(let fingers):
            return GestureRuleResolver.discretePinchRule(
                fingers: fingers,
                direction: .pinch,
                modifiers: modifiers,
                bundleIDOverride: testBundleIDOverride
            )
        case .spread(let fingers):
            return GestureRuleResolver.discretePinchRule(
                fingers: fingers,
                direction: .spread,
                modifiers: modifiers,
                bundleIDOverride: testBundleIDOverride
            )
        default:
            return nil
        }
    }

    /// Consumes a raw-contact snapshot copied ahead of the 3+ finger edge filter.
    func onDiscreteTouchFrame(_ snapshot: ContactFrameSnapshot) {
        guard isRunning, discreteRecognizer.capabilities.isActive, snapshot.bridgeGeneration == TouchTracker.currentBridgeGeneration(),
              snapshot.sessionStartUptime >= discreteSettingsUptime else { return }
        let key = PhysicalSessionKey(bridgeGeneration: snapshot.bridgeGeneration, sessionStartUptime: snapshot.sessionStartUptime)
        if snapshot.rawActiveCount == 0 {
            if discreteClaimedSession == key { discreteClaimedSession = nil }
            if legacyClaimedThreeFingerSession == key { legacyClaimedThreeFingerSession = nil }
            if holdDisqualifiedSession == key { holdDisqualifiedSession = nil; holdDisqualifiedFallback = false }
            if currentActiveSessionKey == key { currentActiveSessionKey = nil }
        } else {
            if discreteClaimedSession != key { discreteClaimedSession = nil }
            if legacyClaimedThreeFingerSession != key { legacyClaimedThreeFingerSession = nil }
            if holdDisqualifiedSession != key { holdDisqualifiedSession = nil; holdDisqualifiedFallback = false }
            currentActiveSessionKey = key
        }
        if let pending = pendingTap, snapshot.rawActiveCount > 0, snapshot.sessionStartUptime >= pending.release {
            if let next = pending.nextStart, next != snapshot.sessionStartUptime {
                finishPendingTap()
            } else if pending.nextStart == nil {
                if snapshot.sessionSequence != (pending.sequence &+ 1) ||
                    snapshot.sessionStartUptime - pending.release > Self.chordDoubleTapGap {
                    finishPendingTap()
                } else {
                    pendingTap?.nextStart = snapshot.sessionStartUptime
                    // The gap ends on the second landing. Give that chord its normal
                    // tap duration to lift even if it landed just before the deadline.
                    armPendingTapTimeout(at: max(pending.release + Self.chordDoubleTapGap,
                        snapshot.sessionStartUptime + discreteRecognizer.configuration.tapMaxDuration))
                }
            }
        }
        // Apply older pressure while the previous contact state is still live.
        // In particular, a pressure on a leading singleton must precede 1 → 2.
        flushDiscreteInput(before: snapshot.hostUptime)
        if loggedSession != snapshot.sessionStartUptime || loggedCount != snapshot.rawActiveCount {
            loggedSession = snapshot.sessionStartUptime
            loggedCount = snapshot.rawActiveCount
            AppLogger.diagnostic("[Discrete] session=\(snapshot.sessionStartUptime) count=\(snapshot.rawActiveCount) sample=\(snapshot.hostUptime)")
        }
        let stick = TrackPointController.shared
        let reserved = stick.isClaimingSession || EdgeControlsController.shared.isSuppressingPointer
        let zoomGap = snapshot.hostUptime - lastThreeFingerTapEnd
        let zoomRetouch = (isSystemZoomSession
            || (touchSessionStart == nil
                && snapshot.rawActiveCount == 3
                && lastThreeFingerTapEnd > 0
                && key != lastThreeFingerTapSessionKey
                && zoomGap >= 0
                && zoomGap < doubleTapWindow)) && reservesThreeFingerTap
        let swipeClaimed = (isLegacyThreeFingerClaimed && discreteClaimedSession != key)
            || TouchTracker.glideClickFingerCount >= 3
            || legacyClaimedThreeFingerSession == key
        var tapMatch: (single: GestureRule?, double: GestureRule?, modifiers: CapturedModifiers)?
        var precommittedRule: GestureRule? = nil
        let result = discreteRecognizer.ingest(
            frame: snapshot,
            externalOwnerActive: isExternalDiscreteOwnerActive || truncatedChordSession == key,
            reserveTap: reserved || stick.reservesFirstTap,
            reserveHold: reserved || stick.reservesHold,
            legacySwipeClaimed: swipeClaimed,
            zoomRetouch: zoomRetouch,
            edgeReserved: EdgeControlsController.shared.isSuppressingPointer,
            canCommitTrigger: { [weak self] trigger in
                guard let self else { return false }
                switch trigger {
                case .drawing(let fingers, let pattern):
                    guard self.isAXTrustedOrTest() else { return false }
                    if case .switchingApps = self.phase { return false }
                    let eligible = GestureRuleResolver.matchingRules(
                        fingers: fingers, direction: pattern.direction, modifiers: self.captureModifiers(),
                        bundleIDOverride: self.testBundleIDOverride
                    )
                    if case .recorded(let trace) = pattern {
                        guard let match = trace.closest(in: eligible.compactMap(\.recordedStroke)) else { return false }
                        precommittedRule = eligible.last { $0.recordedStroke == match }
                    } else {
                        precommittedRule = eligible.last { StrokePattern($0) == pattern }
                    }
                    return precommittedRule != nil
                case .chord(let fingers, let direction):
                    guard self.isAXTrustedOrTest() else { return false }
                    if case .switchingApps = self.phase { return false }
                    if direction == .tap {
                        if fingers == 3 && self.reservesThreeFingerTap { return false }
                        let modifiers = self.captureModifiers()
                        let enabled = self.discreteRecognizer.capabilities.chords[fingers]
                        func match(_ direction: GestureDirection) -> GestureRule? {
                            guard enabled?.contains(direction) == true else { return nil }
                            return self.chordRule(direction, fingers: fingers, modifiers: modifiers)
                        }
                        let single = match(.tap)
                        let double = match(.doubleTap)
                        guard single != nil || double != nil else { return false }
                        tapMatch = (single, double, modifiers)
                        return true
                    }
                    precommittedRule = self.chordRule(direction, fingers: fingers)
                    return precommittedRule != nil
                case .pinch, .spread:
                    let rule = self.resolveCommittablePinchRule(for: trigger)
                    precommittedRule = rule
                    return rule != nil
                default:
                    return true
                }
            }
        )
        if case .chord(_, .tap) = result.trigger, let tapMatch {
            touchSessionHadDiscreteAction = true
            recordCompletedLegacySession(key)
            handleChordTap(single: tapMatch.single, double: tapMatch.double, modifiers: tapMatch.modifiers, frame: snapshot)
        } else {
            applyDiscreteResult(result, frame: snapshot, precommittedRule: precommittedRule)
        }
        flushDiscreteInput(before: snapshot.hostUptime.nextUp)
        if discreteRecognizer.finishedSessionStart == snapshot.sessionStartUptime {
            TouchTracker.finishDiscreteMotion(for: snapshot)
        }
    }

    private func chordRule(_ direction: GestureDirection, fingers: Int, modifiers: CapturedModifiers? = nil) -> GestureRule? {
        GestureRuleResolver.matchingRules(fingers: fingers, direction: direction, modifiers: modifiers ?? captureModifiers(),
                                         bundleIDOverride: testBundleIDOverride).last
    }

    private func performChord(_ rule: GestureRule) {
        if testActionObserver == nil { Haptic.forRule(rule) }
        executeClickLikeRule(rule, label: rule.direction.rawValue, fingerCount: rule.fingers)
    }

    private func finishPendingTap() {
        guard let pending = pendingTap else { return }
        pendingTap = nil
        pending.timeout?.cancel()
        if case .switchingApps = phase { return }
        // Keep the modifiers from lift while rechecking the current app and window.
        if let rule = pending.singleRule, isRunning, isAXTrustedOrTest(),
           !(rule.fingers == 3 && reservesThreeFingerTap),
           chordRule(.tap, fingers: rule.fingers, modifiers: pending.modifiersAtLift)?.id == rule.id {
            performChord(rule)
        }
    }

    private func handleChordTap(single: GestureRule?, double: GestureRule?, modifiers: CapturedModifiers,
                                frame: ContactFrameSnapshot) {
        let center = discreteRecognizer.chord.tapCenter
        if let pending = pendingTap {
            let delta = center - pending.center
            if pending.doubleRule.id == double?.id, frame.sessionSequence == (pending.sequence &+ 1),
               pending.nextStart == frame.sessionStartUptime,
               frame.sessionStartUptime - pending.release <= Self.chordDoubleTapGap, hypot(delta.x, delta.y) <= 0.10 {
                pending.timeout?.cancel()
                pendingTap = nil
                performChord(pending.doubleRule)
                return
            }
            finishPendingTap()
        }
        guard let double else {
            if let single { performChord(single) }
            return
        }
        pendingTap = PendingTap(doubleRule: double, singleRule: single, center: center,
                                release: frame.hostUptime, sequence: frame.sessionSequence, modifiersAtLift: modifiers)
        armPendingTapTimeout(at: frame.hostUptime + Self.chordDoubleTapGap)
    }

    private func armPendingTapTimeout(at deadline: TimeInterval) {
        guard let release = pendingTap?.release else { return }
        pendingTap?.timeout?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pendingTap?.release == release else { return }
            self.finishPendingTap()
        }
        pendingTap?.timeout = work
        let remaining = max(0, deadline - ProcessInfo.processInfo.systemUptime)
        DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: work)
    }

    private func resetDiscreteInput() {
        truncatedChordSession = nil
        pendingTap?.timeout?.cancel()
        pendingTap = nil
        discretePressSession = nil
        capturedFullscreenTarget = nil
        discretePressZoomCaptures.removeAll(keepingCapacity: true)
        discreteClaimedSession = nil
        legacyClaimedThreeFingerSession = nil
        holdDisqualifiedSession = nil
        holdDisqualifiedFallback = false
        currentActiveSessionKey = nil
        inputFlush?.cancel()
        inputFlush = nil
        pendingInput.removeAll(keepingCapacity: true)
    }

    func observeDiscreteInput(_ input: DiscreteInput, uptime: TimeInterval, diagnose: Bool = true) {
        guard isRunning, discreteRecognizer.capabilities.isActive, uptime.isFinite, uptime >= discreteSettingsUptime else { return }
        if let last = pendingInput.last, last.input == input, last.uptime == uptime { return }
        if pendingInput.count >= 32 { flushDiscreteInput() }
        pendingInput.append((input, uptime, diagnose))
        guard inputFlush == nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.flushDiscreteInput() }
        inputFlush = work
        // HID can arrive before MT publishes a landing (including the second
        // finger). Wait at most one 60 Hz frame; stationary contacts need no
        // follow-up raw sample. Keep original timestamps throughout.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(17), execute: work)
    }

    func flushDiscreteInput(before cutoff: TimeInterval = .infinity) {
        guard !pendingInput.isEmpty else { return }
        let due = pendingInput.filter { $0.uptime < cutoff }
        guard !due.isEmpty else { return }
        pendingInput.removeAll { $0.uptime < cutoff }
        if pendingInput.isEmpty {
            inputFlush?.cancel()
            inputFlush = nil
        }
        for (input, uptime, diagnose) in due.sorted(by: { $0.uptime < $1.uptime }) {
            correlate(input, at: uptime, diagnose: diagnose)
        }
    }

    private func correlate(_ input: DiscreteInput, at uptime: TimeInterval, diagnose: Bool) {
        guard let delivery = TouchTracker.discreteFrame(at: uptime) else {
            if diagnose {
                AppLogger.diagnostic("[Discrete] miss \(input) t=\(uptime) \(TouchTracker.correlationDiagnostic(at: uptime))")
            }
            switch input {
            case .pressure(let stage, _) where stage >= 1:
                discreteRecognizer.noteUnassociatedPress(at: uptime)
            case .pressure(let stage, _) where stage == 0:
                discretePressZoomCaptures.removeAll { $0.sessionStart == nil }
            case .mouseUp, .cancel:
                discretePressZoomCaptures.removeAll { $0.sessionStart == nil }
            default:
                break
            }
            return
        }
        if diagnose {
            AppLogger.diagnostic("[Discrete] hit \(input) session=\(delivery.frame.sessionStartUptime) n=\(delivery.frame.rawActiveCount) event-sample=\(String(format: "%+.1f", (uptime - delivery.frame.hostUptime) * 1000))ms")
        }
        delivery.observe(input, at: uptime) { applyDiscreteInput($0, at: $1, frame: delivery.frame) }
    }

    func applyDiscreteInput(_ input: DiscreteInput, at uptime: TimeInterval, frame: ContactFrameSnapshot) {
        guard isRunning, frame.sessionStartUptime >= discreteSettingsUptime else { return }
        switch input {
        case .pressure(let stage, _) where stage >= 1:
            bindPendingDiscretePressZoomCapture(to: frame.sessionStartUptime)
        case .secondaryDown:
            bindPendingDiscretePressZoomCapture(to: frame.sessionStartUptime)
        default:
            break
        }
        let owner = isExternalDiscreteOwnerActive
        let result: DiscreteRecognitionResult
        switch input {
        case .pressure(let stage, let behavior):
            result = discreteRecognizer.notePressure(stage: stage, pressureBehavior: behavior,
                                                     bridgeGeneration: frame.bridgeGeneration,
                                                     sessionStartUptime: frame.sessionStartUptime,
                                                     eventUptime: uptime, observedFrame: frame, externalOwnerActive: owner)
        case .secondaryDown(let associatedPressure):
            result = discreteRecognizer.noteSecondaryDown(associatedPressure: associatedPressure,
                                                          bridgeGeneration: frame.bridgeGeneration,
                                                          sessionStartUptime: frame.sessionStartUptime,
                                                          eventUptime: uptime, observedFrame: frame, externalOwnerActive: owner)
        case .mouseUp(let secondary):
            result = discreteRecognizer.noteMouseUp(secondary: secondary,
                                                    bridgeGeneration: frame.bridgeGeneration,
                                                    sessionStartUptime: frame.sessionStartUptime,
                                                    eventUptime: uptime, externalOwnerActive: owner)
        case .cancel:
            result = discreteRecognizer.cancelInput(bridgeGeneration: frame.bridgeGeneration,
                                                 sessionStartUptime: frame.sessionStartUptime, eventUptime: uptime)
        }
        if result.claimsPhysicalPress {
            discretePressSession = frame.sessionStartUptime
            let edge = EdgeControlsController.shared
            if edge.isSuppressingPointer, !edge.hasCommittedGesture,
               TouchTracker.isLiveDiscreteSession(frame) { edge.reset() }
            TrackPointController.shared.yieldToPhysicalPress(sessionStart: frame.sessionStartUptime)
        }
        applyDiscreteResult(result, frame: frame)
        // When a press cycle releases without firing (or cancels), retire its open Zoom capture
        // so a subsequent press without lifting fingers captures freshly (#3).
        if result.trigger == nil {
            switch input {
            case .mouseUp, .cancel:
                clearDiscretePressZoomCapture(for: frame.sessionStartUptime)
            case .pressure(let stage, _) where stage == 0:
                clearDiscretePressZoomCapture(for: frame.sessionStartUptime)
            default:
                break
            }
        }
    }

    func cancelDiscreteCandidate() {
        capturedFullscreenTarget = nil
        discretePressZoomCaptures.removeAll(keepingCapacity: true)
        let result = discreteRecognizer.cancelCandidate()
        if result.cancelHold { cancelDiscreteHoldTimer() }
        if result.cancelPressTimeout { cancelDiscretePressTimeout() }
    }

    /// Binds an earlier unkeyed press-onset capture (recorded when mouse-down arrived ahead
    /// of the first raw MT frame) to its correlated physical session so subsequent press
    /// events or `pressOnset` never take a fresh post-click lookup (#3).
    private func bindPendingDiscretePressZoomCapture(to sessionStart: TimeInterval) {
        guard !discretePressZoomCaptures.contains(where: { $0.sessionStart == sessionStart }) else { return }
        if let idx = discretePressZoomCaptures.firstIndex(where: { $0.sessionStart == nil }) {
            discretePressZoomCaptures[idx].sessionStart = sessionStart
        }
    }

    /// True if an open press cycle at `uptime` already recorded its earliest onset capture (#3).
    func hasOpenDiscretePressZoomCapture(at uptime: TimeInterval) -> Bool {
        let sessionStart = TouchTracker.discreteFrame(at: uptime)?.frame.sessionStartUptime
            ?? TouchTracker.physicalSessionKey(at: uptime)?.sessionStartUptime
        if let sessionStart {
            bindPendingDiscretePressZoomCapture(to: sessionStart)
            return discretePressZoomCaptures.contains(where: { $0.sessionStart == sessionStart })
        }
        return discretePressZoomCaptures.contains(where: { $0.sessionStart == nil })
    }

    /// Ensures the earliest press-onset Native Zoom capture is recorded (or binds an earlier
    /// unkeyed mouse-down capture to its correlated session) without ever overwriting an open
    /// press cycle's onset target with a later post-click lookup (#3).
    func ensureDiscretePressZoomCapture(at uptime: TimeInterval,
                                        sessionStart: TimeInterval? = nil,
                                        cursorQuartzPoint: CGPoint? = nil) {
        let resolvedStart = sessionStart
            ?? TouchTracker.discreteFrame(at: uptime)?.frame.sessionStartUptime
            ?? TouchTracker.physicalSessionKey(at: uptime)?.sessionStartUptime
        if let resolvedStart {
            bindPendingDiscretePressZoomCapture(to: resolvedStart)
            if discretePressZoomCaptures.contains(where: { $0.sessionStart == resolvedStart }) {
                return
            }
        } else if discretePressZoomCaptures.contains(where: { $0.sessionStart == nil }) {
            return
        }
        let cap = WindowTargeting.shared.captureNativeZoomTargetAtPress(cursorQuartzPoint: cursorQuartzPoint)
        if discretePressZoomCaptures.count >= 8 { discretePressZoomCaptures.removeFirst() }
        discretePressZoomCaptures.append((uptime: uptime, sessionStart: resolvedStart, capture: cap))
    }

    /// Records the FIRST lightweight press-onset Native Zoom target capture for an open
    /// press cycle (ahead of the 17ms pressure correlation queue) and refuses to overwrite
    /// it on repeated stage-1/stage-2 samples regardless of press hold duration (#3).
    func recordDiscretePressZoomCapture(_ capture: NativeZoomCapture, at uptime: TimeInterval) {
        let sessionStart = TouchTracker.discreteFrame(at: uptime)?.frame.sessionStartUptime
            ?? TouchTracker.physicalSessionKey(at: uptime)?.sessionStartUptime
        if let sessionStart {
            bindPendingDiscretePressZoomCapture(to: sessionStart)
            // Already captured for this open press cycle in this session — keep the FIRST capture!
            if discretePressZoomCaptures.contains(where: { $0.sessionStart == sessionStart }) {
                return
            }
        } else if discretePressZoomCaptures.contains(where: { $0.sessionStart == nil }) {
            return
        }
        if discretePressZoomCaptures.count >= 8 { discretePressZoomCaptures.removeFirst() }
        discretePressZoomCaptures.append((uptime: uptime, sessionStart: sessionStart, capture: capture))
    }

    private func clearDiscretePressZoomCapture(for sessionStart: TimeInterval) {
        discretePressZoomCaptures.removeAll { $0.sessionStart == sessionStart || $0.sessionStart == nil }
    }

    private func consumeDiscretePressZoomCapture(for frame: ContactFrameSnapshot?) -> NativeZoomCapture {
        guard hasActiveDiscretePressNativeZoomRule() else { return .resolveAtDispatch }
        if let start = frame?.sessionStartUptime {
            bindPendingDiscretePressZoomCapture(to: start)
            // Always take the EARLIEST (first) capture for this press cycle (#3).
            if let idx = discretePressZoomCaptures.firstIndex(where: { $0.sessionStart == start }) {
                let cap = discretePressZoomCaptures[idx].capture
                discretePressZoomCaptures.removeAll { $0.sessionStart == start || $0.sessionStart == nil }
                return cap
            }
        } else if !discretePressZoomCaptures.isEmpty {
            return discretePressZoomCaptures.removeFirst().capture
        }
        // Fail closed if press-onset capture was required for this press cycle but missing (#3).
        return .captureFailed
    }

    private func applyDiscreteResult(_ result: DiscreteRecognitionResult,
                                     frame: ContactFrameSnapshot? = nil,
                                     precommittedRule: GestureRule? = nil) {
        if result.pressOnset {
            if hasActiveFullscreenRule() {
                capturedFullscreenTarget = WindowTargeting.shared.captureFullscreenTarget()
            }
            if hasActiveDiscretePressNativeZoomRule() {
                ensureDiscretePressZoomCapture(
                    at: frame?.hostUptime ?? ProcessInfo.processInfo.systemUptime,
                    sessionStart: frame?.sessionStartUptime
                )
            }
        }
        if result.cancelHold {
            cancelDiscreteHoldTimer()
        }
        if result.cancelPressTimeout {
            cancelDiscretePressTimeout()
        }
        if let hold = result.scheduleHold {
            scheduleDiscreteHoldTimer(hold)
        }
        if let timeout = result.schedulePressTimeout {
            scheduleDiscretePressTimeout(timeout)
        }
        if let trigger = result.trigger {
            handleDiscreteTrigger(trigger, forceSource: result.forceSource, frame: frame, precommittedRule: precommittedRule)
            capturedFullscreenTarget = nil
        } else if result.cancelPressTimeout {
            capturedFullscreenTarget = nil
            if let start = frame?.sessionStartUptime {
                clearDiscretePressZoomCapture(for: start)
            }
        }
    }

    private func hasActiveFullscreenRule() -> Bool {
        Settings.shared.rules.contains { rule in
            rule.isActive && !rule.isKeyboardBinding && (
                rule.action == .toggleFullscreen ||
                rule.action == .enterFullscreen ||
                rule.action == .exitFullscreen
            )
        }
    }

    func hasActiveDiscretePressNativeZoomRule() -> Bool {
        Settings.shared.rules.contains { rule in
            rule.isActive && !rule.isKeyboardBinding && rule.action == .nativeZoom
                && ((rule.fingers == 1 && (rule.direction == .click || rule.direction == .forceClick))
                    || (rule.fingers == 2 && rule.direction == .forceClick))
        }
    }

    func hasActiveLegacyPressNativeZoomRule() -> Bool {
        Settings.shared.rules.contains { rule in
            rule.isActive && !rule.isKeyboardBinding && rule.action == .nativeZoom
                && rule.fingers >= 3 && (rule.direction == .click || rule.direction == .forceClick)
        }
    }

    private var isExternalDiscreteOwnerActive: Bool {
        TrackPointController.shared.isEngaged || EdgeControlsController.shared.hasCommittedGesture
    }

    private func scheduleDiscreteHoldTimer(_ schedule: DiscreteHoldSchedule) {
        cancelDiscreteHoldTimer()
        let work = DispatchWorkItem { [weak self] in
            // Drain touch updates already queued when the deadline became ready.
            DispatchQueue.main.async { self?.fireDiscreteHoldIfStillValid(schedule) }
        }
        discreteHoldWorkItem = work
        let remaining = max(0, schedule.deadlineUptime - ProcessInfo.processInfo.systemUptime)
        DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: work)
    }

    private func cancelDiscreteHoldTimer() {
        discreteHoldWorkItem?.cancel()
        discreteHoldWorkItem = nil
    }

    private func scheduleDiscretePressTimeout(_ schedule: DiscretePressTimeoutSchedule) {
        cancelDiscretePressTimeout()
        let work = DispatchWorkItem { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.isRunning else { return }
                self.flushDiscreteInput(before: schedule.deadlineUptime)
                if self.discreteRecognizer.evaluatePressTimeout(
                    sessionID: schedule.sessionID,
                    cycleID: schedule.cycleID,
                    bridgeGeneration: schedule.bridgeGeneration,
                    now: ProcessInfo.processInfo.systemUptime
                ) {
                    self.discretePressTimeoutWorkItem = nil
                    self.capturedFullscreenTarget = nil
                }
            }
        }
        discretePressTimeoutWorkItem = work
        let remaining = max(0, schedule.deadlineUptime - ProcessInfo.processInfo.systemUptime)
        DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: work)
    }

    private func cancelDiscretePressTimeout() {
        discretePressTimeoutWorkItem?.cancel()
        discretePressTimeoutWorkItem = nil
    }

    private func fireDiscreteHoldIfStillValid(_ schedule: DiscreteHoldSchedule) {
        let now = ProcessInfo.processInfo.systemUptime
        flushDiscreteInput(before: now.nextUp)
        guard isRunning, TouchTracker.isLiveHold(schedule) else { return }
        if schedule.secondContactID != nil {
            let stick = Settings.shared.trackPoint
            guard !(stick.enabled && stick.activationMode == .twoFingerHold), !isExternalDiscreteOwnerActive,
                  !TrackPointController.shared.reservesHold, !EdgeControlsController.shared.isSuppressingPointer,
                  NSEvent.pressedMouseButtons & 3 == 0, isAXTrustedOrTest(),
                  let rule = chordRule(.tapHold, fingers: 2),
                  discreteRecognizer.commitPairHold(schedule, now: now) else { return }
            discreteClaimedSession = currentActiveSessionKey
            discreteHoldWorkItem = nil
            performChord(rule)
            return
        }
        guard let trigger = discreteRecognizer.evaluateHoldTimer(
                sessionID: schedule.sessionID, bridgeGeneration: schedule.bridgeGeneration, now: now,
                externalOwnerActive: isExternalDiscreteOwnerActive || TrackPointController.shared.reservesHold || EdgeControlsController.shared.isSuppressingPointer
              ) else { return }
        discreteHoldWorkItem = nil
        handleDiscreteTrigger(trigger, forceSource: nil, frame: nil)
    }

    private func handleDiscreteTrigger(_ trigger: DiscreteGestureTrigger,
                                       forceSource: DiscreteForceSource?,
                                       frame: ContactFrameSnapshot?,
                                       precommittedRule: GestureRule? = nil) {
        let sourceTag = forceSource.map { " source=\($0)" } ?? ""
        AppLogger.diagnostic("[Discrete] trigger \(trigger)\(sourceTag)")
        guard isRunning, isAXTrustedOrTest() else { AppLogger.diagnostic("[Discrete] action skipped: engine or AX unavailable"); return }
        if case .switchingApps = phase { AppLogger.diagnostic("[Discrete] action skipped: switching apps"); return }
        let capturedWindow = capturedFullscreenTarget
        let sessionKey = frame.map {
            PhysicalSessionKey(bridgeGeneration: $0.bridgeGeneration, sessionStartUptime: $0.sessionStartUptime)
        } ?? currentActiveSessionKey
        switch trigger {
        case .chord, .drawing:
            guard let rule = precommittedRule else { return }
            discreteClaimedSession = sessionKey
            touchSessionHadDiscreteAction = true
            cancelHoldTimer()
            recordCompletedLegacySession(sessionKey)
            if rule.fingers >= 3 { phase = .fired }
            performChord(rule)
        case .tap(let fingers, let zone):
            guard let rule = GestureRuleResolver.discreteCornerRule(
                fingers: fingers, direction: .tap, zone: zone, modifiers: captureModifiers()
            ) else { AppLogger.diagnostic("[Discrete] action skipped: no matching rule"); return }
            if testActionObserver == nil { Haptic.forRule(rule) }
            executeClickLikeRule(rule, label: "Tap (\(zone.rawValue))", fingerCount: fingers, capturedWindow: nil)
        case .tapHold(let fingers, let zone):
            guard let rule = GestureRuleResolver.discreteCornerRule(
                fingers: fingers, direction: .tapHold, zone: zone, modifiers: captureModifiers()
            ) else { AppLogger.diagnostic("[Discrete] action skipped: no matching rule"); return }
            if testActionObserver == nil { Haptic.forRule(rule) }
            executeClickLikeRule(rule, label: "Hold (\(zone.rawValue))", fingerCount: fingers, capturedWindow: nil)
        case .click(let fingers, let zone):
            let capturedZoom = consumeDiscretePressZoomCapture(for: frame)
            guard let rule = GestureRuleResolver.discreteCornerRule(
                fingers: fingers, direction: .click, zone: zone, modifiers: captureModifiers()
            ) else { AppLogger.diagnostic("[Discrete] action skipped: no matching rule"); return }
            if testActionObserver == nil { Haptic.forRule(rule) }
            executeClickLikeRule(rule, label: "Click (\(zone.rawValue))", fingerCount: fingers,
                                 capturedWindow: capturedWindow, capturedZoom: capturedZoom)
        case .forceClick(let fingers, let zone, let cx, let cy):
            let capturedZoom = consumeDiscretePressZoomCapture(for: frame)
            let modifiers = captureModifiers()
            let rule: GestureRule?
            if fingers == 1 {
                rule = GestureRuleResolver.discreteCornerRule(
                    fingers: 1, direction: .forceClick, zone: zone, modifiers: modifiers
                )
            } else {
                rule = GestureRuleResolver.forceClickRule(
                    fingers: fingers, cx: cx, cy: cy,
                    margin: Settings.shared.tuning.forceClickMargin,
                    modifiers: modifiers
                )
            }
            guard let matchedRule = rule else { AppLogger.diagnostic("[Discrete] action skipped: no matching force rule"); return }
            // When macOS suppressed its native stage-2 actuator click (2-finger secondary route),
            // emit one immediate crisp MTActuator Force detent unless silenced/overridden by the rule (L2).
            if testActionObserver == nil {
                if forceSource == .hardwareForceThreshold {
                    Haptic.forHardwareForce(matchedRule)
                } else {
                    Haptic.forRule(matchedRule)
                }
            }
            executeClickLikeRule(matchedRule, label: "Force Click (\(matchedRule.zone.rawValue))", fingerCount: fingers,
                                 capturedWindow: capturedWindow, capturedZoom: capturedZoom)
        case .pinch(let fingers):
            guard let rule = precommittedRule ?? GestureRuleResolver.discretePinchRule(
                fingers: fingers, direction: .pinch, modifiers: captureModifiers(), bundleIDOverride: testBundleIDOverride
            ) else { AppLogger.diagnostic("[Discrete] action skipped: no matching pinch rule"); return }
            if fingers == 3 {
                discreteClaimedSession = sessionKey
                touchSessionHadDiscreteAction = true
                cancelHoldTimer()
                phase = .fired
            }
            if testActionObserver == nil { Haptic.forRule(rule) }
            executeClickLikeRule(rule, label: "Pinch", fingerCount: fingers, capturedWindow: nil)
        case .spread(let fingers):
            guard let rule = precommittedRule ?? GestureRuleResolver.discretePinchRule(
                fingers: fingers, direction: .spread, modifiers: captureModifiers(), bundleIDOverride: testBundleIDOverride
            ) else { AppLogger.diagnostic("[Discrete] action skipped: no matching spread rule"); return }
            if fingers == 3 {
                discreteClaimedSession = sessionKey
                touchSessionHadDiscreteAction = true
                cancelHoldTimer()
                phase = .fired
            }
            if testActionObserver == nil { Haptic.forRule(rule) }
            executeClickLikeRule(rule, label: "Spread", fingerCount: fingers, capturedWindow: nil)
        }
    }

    /// Dispatches the action; each recognizer owns its own one-shot state.
    private func executeClickLikeRule(_ rule: GestureRule,
                                      label: String,
                                      fingerCount n: Int,
                                      capturedWindow: AXUIElement? = nil,
                                      capturedZoom: NativeZoomCapture = .resolveAtDispatch) {
        AppLogger.diagnostic("[Engine] \(label) — \(n) finger(s) → \(rule.action.rawValue)")
        clearReciprocalToken()
        if let observer = testActionObserver {
            observer(rule, label, n)
            updateObservableState()
            return
        }

        if rule.action == .quitApp {
            WindowTargeting.shared.quitAppAtCursor(NSEvent.mouseLocation)
        } else {
            ActionExecutor.shared.execute(rule.action, appPath: rule.appPath,
                                          menuItemPath: rule.menuItemPath, menuTargetBundleID: rule.appFilter,
                                          customShortcut: rule.customShortcut,
                                          advancedKeyboard: rule.advancedKeyboard,
                                          shortcutName: rule.shortcutName, script: rule.script,
                                          capturedWindow: capturedWindow,
                                          capturedZoom: capturedZoom)
        }
        updateObservableState()
    }

    // MARK: - Actions

    func allowsLegacyPress(for frame: ContactFrameSnapshot?) -> Bool {
        guard isRunning else { return false }
        if let frame, frame.sessionStartUptime < discreteSettingsUptime { return false }
        if let frame,
           discreteClaimedSession == PhysicalSessionKey(
            bridgeGeneration: frame.bridgeGeneration,
            sessionStartUptime: frame.sessionStartUptime
           ) {
            return false
        }
        return discreteRecognizer.allowsLegacyPress(for: frame)
    }

    private func clearAllPendingClicks() {
        depressedClick = nil
        for item in pendingClicks { item.timeout?.cancel() }
        pendingClicks.removeAll()
    }

    private func recordCompletedLegacySession(_ key: PhysicalSessionKey?) {
        guard let key else { return }
        if !completedLegacyClickSessions.contains(key) {
            if completedLegacyClickSessions.count >= 16 { completedLegacyClickSessions.removeFirst() }
            completedLegacyClickSessions.append(key)
        }
    }

    private func recordCompletedLegacyPress(key: PhysicalSessionKey?, downUptime: TimeInterval, endUptime: TimeInterval) {
        if completedLegacyPresses.count >= 16 { completedLegacyPresses.removeFirst() }
        completedLegacyPresses.append(CompletedLegacyPress(
            key: key, downUptime: downUptime, endUptime: max(downUptime, endUptime)
        ))
    }

    func processClick(fingerCount n: Int,
                      downUptime: TimeInterval? = nil,
                      sessionBridgeGeneration: UInt64? = nil,
                      sessionStartUptime: TimeInterval? = nil,
                      cx: Float? = nil,
                      cy: Float? = nil,
                      capturedZoom: NativeZoomCapture = .resolveAtDispatch) {
        if case .switchingApps = phase { return }
        let resolvedKey: PhysicalSessionKey?
        if let g = sessionBridgeGeneration, let s = sessionStartUptime, g != 0, s > 0 {
            resolvedKey = PhysicalSessionKey(bridgeGeneration: g, sessionStartUptime: s)
        } else if let downUptime, let active = currentActiveSessionKey, downUptime < active.sessionStartUptime {
            resolvedKey = nil
        } else {
            resolvedKey = currentActiveSessionKey
        }
        if let key = resolvedKey, capturedZoom != .resolveAtDispatch {
            if let idx = legacySessionZoomCaptures.lastIndex(where: { $0.key == key }) {
                legacySessionZoomCaptures[idx].capture = capturedZoom
            } else {
                if legacySessionZoomCaptures.count >= 8 { legacySessionZoomCaptures.removeFirst() }
                legacySessionZoomCaptures.append((key: key, capture: capturedZoom))
            }
        }
        if let key = resolvedKey {
            guard discreteClaimedSession != key,
                  legacyClaimedThreeFingerSession != key,
                  !completedLegacyClickSessions.contains(key) else { return }
        } else {
            guard discreteClaimedSession == nil,
                  legacyClaimedThreeFingerSession == nil else { return }
        }
        let belongsToCurrent: Bool = {
            if let key = resolvedKey { return key == currentActiveSessionKey }
            if let downUptime, let active = currentActiveSessionKey { return downUptime >= active.sessionStartUptime }
            return true
        }()
        let sessionRecord = resolvedKey.flatMap { key in legacySessionHistory.last(where: { $0.key == key }) }
        let simultaneous = belongsToCurrent
            ? TouchTracker.areClickTouchesSimultaneous()
            : (sessionRecord?.simultaneous ?? true)
        guard simultaneous else { return }

        let modifiers = captureModifiers()
        guard let rule = GestureRuleResolver.bestRule(fingers: n, direction: .click, modifiers: modifiers) else { return }

        let capturedCX = cx ?? sessionRecord?.cx ?? currentCentroidX
        let capturedCY = cy ?? sessionRecord?.cy ?? currentCentroidY

        // Fire on release so a deep press can supersede a normal click, or
        // the user can abort by holding. Keep distinct sessions independent.
        cancelHoldTimer()
        if testActionObserver == nil {
            rememberPressFeedback(rule, at: downUptime, key: resolvedKey)
            Haptic.forRule(rule)
        }
        if n >= 3 && belongsToCurrent { touchSessionHadDiscreteAction = true }
        do {
            nextLegacyClickCycleID &+= 1
            let cycleID = nextLegacyClickCycleID
            let pressTime = downUptime ?? ProcessInfo.processInfo.systemUptime
            // Replace any stale pending entry belonging to the exact same session only;
            // keep an earlier session's un-flushed entry intact so its late mouse-up matches it.
            if let key = resolvedKey {
                for existing in pendingClicks where existing.sessionKey == key {
                    existing.timeout?.cancel()
                }
                pendingClicks.removeAll { $0.sessionKey == key }
            }
            if pendingClicks.count >= 4 {
                pendingClicks.first?.timeout?.cancel()
                pendingClicks.removeFirst()
            }
            let entry = PendingLegacyClick(
                cycleID: cycleID,
                rule: rule,
                fingers: n,
                sessionKey: resolvedKey,
                downUptime: pressTime,
                cx: capturedCX,
                cy: capturedCY,
                modifiers: modifiers,
                capturedZoom: capturedZoom,
                timeout: nil
            )
            pendingClicks.append(entry)
            armPendingClickSafetyTimeout(forCycleID: cycleID)
        }
    }

    private var depressedClick: (time: TimeInterval, level: Double, pattern: HapticPattern, key: PhysicalSessionKey?)?
    var isClickDepressed: Bool { depressedClick != nil }
    var isClickPending: Bool { !pendingClicks.isEmpty }

    private func rememberPressFeedback(_ rule: GestureRule, at time: TimeInterval?, key: PhysicalSessionKey?) {
        let time = time ?? ProcessInfo.processInfo.systemUptime
        guard time >= (depressedClick?.time ?? 0) else { return }
        let pattern = Haptic.patternForRule(rule)
        if Settings.shared.hapticFeedbackEnabled && pattern != .none {
            depressedClick = (time, Haptic.levelForRule(rule), pattern, key)
        }
    }

    /// Pressure → the build-up of the haptic this press is heading for: the click while
    /// it waits on click firmness, then the force click up to its depth. The hit itself
    /// plays from processClick / processForceClick at the threshold (`Haptic.forRule`).
    /// Pressure only flows once the pad has physically clicked, so the build-up spans
    /// physical click → threshold; a click at Normal firmness has no range and just hits.
    func updatePressureHaptic(level: Float) {
        guard Settings.shared.hapticFeedbackEnabled else { return }
        let n = TouchTracker.getThreeFingerCount()
        guard n >= 3 else { return }
        let tuning = Settings.shared.tuning
        let clickT = tuning.clickThreshold(fingers: n), forceT = tuning.forceThreshold(fingers: n)
        let modifiers = captureModifiers()
        if inputManager.isPressureClickPending, clickT > 0,
           let rule = GestureRuleResolver.bestRule(fingers: n, direction: .click, modifiers: modifiers) {
            HapticEngine.shared.scrubBuildUp(Haptic.patternForRule(rule), level: Haptic.levelForRule(rule),
                                              fraction: Double(level / clickT))
            return
        }
        let start = min(clickT, forceT)
        guard !inputManager.isForceClickLatched, level < forceT, forceT > start,
              let rule = GestureRuleResolver.forceClickRule(
                fingers: n, cx: currentCentroidX, cy: currentCentroidY,
                margin: tuning.forceClickMargin, modifiers: modifiers) else { return }
        HapticEngine.shared.scrubBuildUp(Haptic.patternForRule(rule), level: Haptic.levelForRule(rule),
                                          fraction: Double((level - start) / (forceT - start)))
    }

    /// Swipe travel → the build-up of the haptic the swipe is heading for; the hit plays
    /// when the swipe fires (`Haptic.forRule`). Called per frame on the multitouch thread
    /// while the swipe is short of its trigger distance.
    func updateSwipeBuildUp(fingers: Int, dx: Float, dy: Float, tuning: GestureTuning,
                            modifiers: CapturedModifiers) {
        guard Settings.shared.hapticFeedbackEnabled else { return }
        let degrees = atan2(dy, dx) * (180 / .pi)
        guard let direction = GestureDirection.fromAngle(degrees < 0 ? degrees + 360 : degrees,
                                                         tolerance: tuning.swipeAngleTolerance) else { return }
        // Rule matching queries window state over Accessibility — too slow per frame, so
        // resolve once per direction and reuse it while the swipe keeps heading that way.
        let now = ProcessInfo.processInfo.systemUptime
        if swipeBuildUpRule == nil || swipeBuildUpRule!.fingers != fingers
            || swipeBuildUpRule!.direction != direction || now - swipeBuildUpRule!.at > 0.3 {
            // ponytail: speed isn't known yet, so the last matching rule stands in for bestRule.
            let rule = GestureRuleResolver.matchingRules(fingers: fingers, direction: direction, modifiers: modifiers)
                .last { !$0.continuous }
            swipeBuildUpRule = (fingers, direction, rule, now)
        }
        swipeBuildUpRule!.at = now
        guard let rule = swipeBuildUpRule!.rule, tuning.initialThreshold > 0 else { return }
        HapticEngine.shared.scrubBuildUp(Haptic.patternForRule(rule), level: Haptic.levelForRule(rule),
                                         fraction: Double((dx * dx + dy * dy).squareRoot() / tuning.initialThreshold))
    }

    /// Multitouch thread only (see updateSwipeBuildUp).
    private var swipeBuildUpRule: (fingers: Int, direction: GestureDirection, rule: GestureRule?, at: TimeInterval)?

    func processClickRelease(at uptime: TimeInterval? = nil,
                             sessionBridgeGeneration: UInt64? = nil,
                             sessionStartUptime: TimeInterval? = nil,
                             cycleID: UInt64? = nil) {
        let time = uptime ?? ProcessInfo.processInfo.systemUptime
        inputManager.cancelPendingPressureClick(at: time, generation: sessionBridgeGeneration, start: sessionStartUptime)
        flushPendingClick(at: time, sessionBridgeGeneration: sessionBridgeGeneration,
                          sessionStartUptime: sessionStartUptime, cycleID: cycleID)
        guard let press = depressedClick, time >= press.time else { return }
        if let g = sessionBridgeGeneration, let start = sessionStartUptime, let key = press.key,
           g != key.bridgeGeneration || start != key.sessionStartUptime { return }
        depressedClick = nil
        HapticEngine.shared.endBuildUpScrub()
        if Settings.shared.hapticFeedbackEnabled {
            HapticEngine.shared.playRelease(level: press.level, after: press.pattern)
        }
    }

    /// Safety net for a missed mouse-up, scoped strictly to `cycleID`.
    private func armPendingClickSafetyTimeout(forCycleID cycleID: UInt64) {
        guard let idx = pendingClicks.firstIndex(where: { $0.cycleID == cycleID }) else { return }
        pendingClicks[idx].timeout?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            guard let self,
                  let pending = self.pendingClicks.first(where: { $0.cycleID == cycleID }) else { return }
            if (NSEvent.pressedMouseButtons & 1 != 0 || GLDTGetLastButtonState() != 0),
               TouchTracker.glideActiveTouches >= Int32(pending.fingers),
               pending.sessionKey == nil || pending.sessionKey == self.currentActiveSessionKey {
                self.armPendingClickSafetyTimeout(forCycleID: cycleID)
            } else {
                if self.pendingClicks.last?.cycleID == cycleID {
                    self.processClickRelease(sessionBridgeGeneration: pending.sessionKey?.bridgeGeneration,
                                             sessionStartUptime: pending.sessionKey?.sessionStartUptime,
                                             cycleID: cycleID)
                } else {
                    self.flushPendingClick(at: ProcessInfo.processInfo.systemUptime, cycleID: cycleID)
                }
            }
        }
        pendingClicks[idx].timeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + pendingClickSafetyTimeout, execute: timeout)
    }

    /// Resolves a deferred click on left mouse-up or cycle timeout.
    /// Matches by `cycleID`, or by originating `sessionKey` / `upUptime >= downUptime`,
    /// so a delayed release from session A can NEVER flush or claim session B (Defect #2).
    func flushPendingClick(at upUptime: TimeInterval? = nil,
                           sessionBridgeGeneration: UInt64? = nil,
                           sessionStartUptime: TimeInterval? = nil,
                           cycleID: UInt64? = nil) {
        guard !pendingClicks.isEmpty else { return }
        let matchedIndex: Int?
        if let cycleID {
            matchedIndex = pendingClicks.firstIndex(where: { $0.cycleID == cycleID })
        } else if let g = sessionBridgeGeneration, let s = sessionStartUptime, g != 0, s > 0 {
            let upKey = PhysicalSessionKey(bridgeGeneration: g, sessionStartUptime: s)
            // A duplicate release for A may arrive after B has pressed. Only use
            // timestamp matching when the release itself has no physical key.
            matchedIndex = pendingClicks.lastIndex { pending in
                pending.sessionKey == upKey && (upUptime.map { pending.downUptime <= $0 } ?? true)
            }
        } else if let upUptime {
            matchedIndex = pendingClicks.lastIndex(where: { $0.downUptime <= upUptime })
        } else {
            // Unkeyed legacy flush resolves FIFO (oldest pending press first).
            matchedIndex = 0
        }
        guard let idx = matchedIndex else { return }
        let pc = pendingClicks.remove(at: idx)
        pc.timeout?.cancel()
        // Never allow a discrete claim or completed Force Click from the SAME session to also fire Click,
        // and never let a late flush from session A claim or cancel a newer session B.
        if let key = pc.sessionKey,
           discreteClaimedSession == key || completedLegacyClickSessions.contains(key) { return }
        if pc.sessionKey == nil, discreteClaimedSession != nil { return }
        recordCompletedLegacyPress(key: pc.sessionKey, downUptime: pc.downUptime, endUptime: upUptime ?? pc.downUptime)
        if let upUptime, upUptime - pc.downUptime > Settings.shared.tuning.tapHoldDuration {
            recordCompletedLegacySession(pc.sessionKey)
            return
        }
        fireClickRule(pc.rule, label: "Click", fingerCount: pc.fingers, sessionKey: pc.sessionKey,
                      eventUptime: pc.downUptime, capturedZoom: pc.capturedZoom)
    }

    func processForceClick(fingerCount n: Int,
                           eventUptime: TimeInterval? = nil,
                           sessionBridgeGeneration: UInt64? = nil,
                           sessionStartUptime: TimeInterval? = nil,
                           cx: Float? = nil,
                           cy: Float? = nil,
                           eventModifiers: CapturedModifiers? = nil,
                           capturedZoom: NativeZoomCapture = .resolveAtDispatch) {
        if case .switchingApps = phase { return }
        // Resolve the originating session key for this stage-2 event so a delayed
        // stage 2 from Session A uses Session A's own corner/modifiers, supersedes ONLY
        // Session A's pending click, respects one-shot completion if A's release already
        // flushed, and NEVER claims or reads Session B's centroid (#2).
        let explicitKey: PhysicalSessionKey? = {
            if let g = sessionBridgeGeneration, let s = sessionStartUptime, g != 0, s > 0 {
                return PhysicalSessionKey(bridgeGeneration: g, sessionStartUptime: s)
            }
            return nil
        }()
        let matchedPendingIndex: Int? = {
            if let explicitKey {
                return pendingClicks.lastIndex(where: {
                    $0.sessionKey == explicitKey && (eventUptime == nil || $0.downUptime <= eventUptime!)
                })
            }
            if let eventUptime {
                return pendingClicks.lastIndex(where: { $0.downUptime <= eventUptime })
            }
            return pendingClicks.lastIndex(where: {
                currentActiveSessionKey == nil || $0.sessionKey == currentActiveSessionKey || $0.sessionKey == nil
            })
        }()
        let resolvedKey: PhysicalSessionKey?
        if let explicitKey {
            resolvedKey = explicitKey
        } else if let idx = matchedPendingIndex {
            resolvedKey = pendingClicks[idx].sessionKey
        } else if let eventUptime, let active = currentActiveSessionKey, eventUptime < active.sessionStartUptime {
            // Unkeyed delayed stage 2 timestamped before the active session began cannot belong to it.
            resolvedKey = nil
        } else {
            resolvedKey = currentActiveSessionKey
        }

        // Enforce one-shot mutual exclusion across the entire originating physical session/cycle:
        // if Session A already flushed Click (or fired Force Click / discrete pinch), NEVER fire a second action (#2).
        if let key = resolvedKey {
            guard discreteClaimedSession != key,
                  legacyClaimedThreeFingerSession != key,
                  !completedLegacyClickSessions.contains(key) else { return }
        } else if eventUptime == nil || currentActiveSessionKey == nil || eventUptime! >= currentActiveSessionKey!.sessionStartUptime {
            guard discreteClaimedSession == nil,
                  legacyClaimedThreeFingerSession == nil else { return }
        }
        if let eventUptime,
           completedLegacyPresses.contains(where: {
               ($0.key == nil || resolvedKey == nil || $0.key == resolvedKey) &&
               eventUptime >= $0.downUptime && eventUptime <= $0.endUptime
           }) {
            return
        }

        let belongsToCurrentSession: Bool
        if let key = resolvedKey {
            belongsToCurrentSession = (key == currentActiveSessionKey)
        } else if let eventUptime, let active = currentActiveSessionKey {
            belongsToCurrentSession = (eventUptime >= active.sessionStartUptime)
        } else {
            belongsToCurrentSession = true
        }

        let matchedPending = matchedPendingIndex.map { pendingClicks[$0] }
        let sessionRecord = resolvedKey.flatMap { key in legacySessionHistory.last(where: { $0.key == key }) }

        let simultaneous = matchedPending != nil
            || (belongsToCurrentSession ? TouchTracker.areClickTouchesSimultaneous() : (sessionRecord?.simultaneous ?? true))
        guard simultaneous else { return }

        // Resolve centroid strictly from the originating press/session — NEVER borrow a newer session's centroid (#2).
        guard let resolvedCX = cx ?? matchedPending?.cx ?? sessionRecord?.cx ?? (belongsToCurrentSession ? currentCentroidX : nil),
              let resolvedCY = cy ?? matchedPending?.cy ?? sessionRecord?.cy ?? (belongsToCurrentSession ? currentCentroidY : nil) else {
            return
        }

        // Resolve against the corner the originating press rested in. No match (e.g. a center
        // press when only corner rules exist) → leave any pending normal click alone so the
        // mouse-up flushes it as an ordinary click.
        let modifiers = testModifiersOverride ?? eventModifiers ?? matchedPending?.modifiers ?? captureModifiers()
        guard let rule = GestureRuleResolver.forceClickRule(
                fingers: n, cx: resolvedCX, cy: resolvedCY,
                margin: Settings.shared.tuning.forceClickMargin, modifiers: modifiers) else { return }

        let resolvedZoomCapture: NativeZoomCapture = {
            if let pendingCap = matchedPending?.capturedZoom, pendingCap != .resolveAtDispatch {
                return pendingCap
            }
            if let key = resolvedKey,
               let recorded = legacySessionZoomCaptures.last(where: { $0.key == key })?.capture,
               recorded != .resolveAtDispatch {
                return recorded
            }
            if rule.action == .nativeZoom, !belongsToCurrentSession, capturedZoom == .resolveAtDispatch {
                // Delayed stage 2 for an already-closed session with no stored press-onset capture
                // must fail closed rather than resolving against the newer focused window (#3).
                return .captureFailed
            }
            return capturedZoom
        }()

        // Matched — supersede only the pending click belonging to the originating cycle/session.
        if let idx = matchedPendingIndex {
            let superseded = pendingClicks.remove(at: idx)
            superseded.timeout?.cancel()
            recordCompletedLegacyPress(key: superseded.sessionKey ?? resolvedKey,
                                       downUptime: superseded.downUptime,
                                       endUptime: eventUptime ?? superseded.downUptime)
        } else if let key = resolvedKey {
            for item in pendingClicks where item.sessionKey == key { item.timeout?.cancel() }
            pendingClicks.removeAll { $0.sessionKey == key }
        }

        if testActionObserver == nil {
            rememberPressFeedback(rule, at: eventUptime, key: resolvedKey)
            Haptic.forRule(rule)
        }
        fireClickRule(rule, label: "Force Click", fingerCount: n, sessionKey: resolvedKey,
                      eventUptime: eventUptime, capturedZoom: resolvedZoomCapture)
    }

    private func fireClickRule(_ rule: GestureRule,
                               label: String,
                               fingerCount n: Int,
                               sessionKey: PhysicalSessionKey? = nil,
                               eventUptime: TimeInterval? = nil,
                               capturedZoom: NativeZoomCapture = .resolveAtDispatch) {
        recordCompletedLegacySession(sessionKey)
        let belongsToCurrentSession: Bool
        if let sessionKey {
            belongsToCurrentSession = (sessionKey == currentActiveSessionKey)
        } else if let eventUptime, let active = currentActiveSessionKey {
            belongsToCurrentSession = (eventUptime >= active.sessionStartUptime)
        } else {
            belongsToCurrentSession = true
        }
        if belongsToCurrentSession {
            phase = .fired
            if n >= 3 {
                touchSessionHadDiscreteAction = true
                if let key = sessionKey ?? currentActiveSessionKey {
                    legacyClaimedThreeFingerSession = key
                    recordCompletedLegacySession(key)
                }
                discreteRecognizer.cancelThreeFingerPinch(reason: "legacy 3-finger \(label.lowercased()) fired")
            }
        }
        executeClickLikeRule(rule, label: label, fingerCount: n, capturedZoom: capturedZoom)
    }

    func handleExternalInteraction() {
        guard TouchTracker.glideActiveTouches < 3 else { return }
        if case .fired = phase { return }
        if case .switchingApps = phase { return }
        // Don't clear the reciprocal token while idle — mouse movement between
        // two gestures is normal and would otherwise kill a pending reciprocal.
        // The token already has a TTL (1.5s) so it expires on its own.
        if case .idle = phase { return }
        clearReciprocalToken()
    }

    private func finishIfNeeded() {
        inputManager?.resetForceClickState()
        swipeBuildUpRule = nil
        if case .switchingApps(let data) = phase { commitAppSwitcher(data: data) }
        if case .continuousSwipe(let data) = phase { executeContinuousEndAction(for: data) }
        phase = .idle
        lastStepTime = 0
    }

    // MARK: - App Switcher logic

    func beginAppSwitcher(
        for action: GestureAction,
        refX: Float,
        refY: Float,
        fingerCount: Int
    ) -> SwitcherData? {
        let systemApps = AppSwitcherState.shared.getOrderedApps()
        guard systemApps.count > 1 else { return nil }
        let systemWindows = WindowTargeting.shared.switcherWindows(for: systemApps)

        let movingForward = action == .appSwitcherNext
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier

        // Finder's desktop process is always running, so a windowless Finder is the
        // one app worth hiding from the switcher.
        let skipFinder = Settings.shared.appSwitcher.skipWindowlessFinder
        let customIndices = systemApps.indices.filter { index in
            !(skipFinder
              && systemApps[index].bundleIdentifier == "com.apple.finder"
              && systemWindows[index].isEmpty)
        }
        let customApps = customIndices.map { systemApps[$0] }
        let customWindows = customIndices.map { systemWindows[$0] }
        guard !customApps.isEmpty else { return nil }

        let customIndex: Int = {
            guard let frontmostPID,
                  let frontIndex = customApps.firstIndex(where: { $0.processIdentifier == frontmostPID }) else {
                return movingForward ? 0 : customApps.count - 1
            }
            if movingForward { return frontIndex + 1 < customApps.count ? frontIndex + 1 : 0 }
            return frontIndex > 0 ? frontIndex - 1 : customApps.count - 1
        }()
        guard customApps[customIndex].processIdentifier != frontmostPID else { return nil }

        clearReciprocalToken()
        Haptic.switcherOpen()

        if Settings.shared.appSwitcher.style == .newer,
           AppSwitcherOverlayController.shared.show(
            apps: customApps,
            windowsByApp: customWindows,
            selectedAppIndex: customIndex,
            selectedWindowIndex: 0
        ) {
            installEscapeMonitors()
            lastStepTime = ProcessInfo.processInfo.systemUptime
            return SwitcherData(
                refX: refX,
                refY: refY,
                index: customIndex,
                windowIndex: 0,
                fingerCount: fingerCount,
                apps: customApps,
                windowsByApp: customWindows,
                finderIndex: nil,
                effectiveMin: 0,
                effectiveMax: customApps.count - 1,
                usesCustomOverlay: true
            )
        }

        let finderIndex = systemApps.indices.first { index in
            skipFinder
                && systemApps[index].bundleIdentifier == "com.apple.finder"
                && systemWindows[index].isEmpty
        }

        let firstIndex = movingForward ? 1 : systemApps.count - 1
        var nativeIndex = firstIndex
        if finderIndex == nativeIndex { nativeIndex += movingForward ? 1 : -1 }
        let effectiveMin = (finderIndex == 0) ? 1 : 0
        let effectiveMax = (finderIndex == systemApps.count - 1) ? systemApps.count - 2 : systemApps.count - 1
        nativeIndex = min(max(nativeIndex, effectiveMin), effectiveMax)

        sendKeyEvent(0x37, down: true, flags: .maskCommand) // kCmd
        if movingForward { sendCmdTab() } else { sendCmdShiftTab() }
        if finderIndex == firstIndex {
            if movingForward { sendCmdTab() } else { sendCmdShiftTab() }
        }

        installEscapeMonitors()
        lastStepTime = ProcessInfo.processInfo.systemUptime
        return SwitcherData(
            refX: refX,
            refY: refY,
            index: nativeIndex,
            windowIndex: 0,
            fingerCount: fingerCount,
            apps: systemApps,
            windowsByApp: systemWindows,
            finderIndex: finderIndex,
            effectiveMin: effectiveMin,
            effectiveMax: effectiveMax,
            usesCustomOverlay: false
        )
    }

    func updateAppSwitcherSelection(_ data: SwitcherData) {
        guard data.usesCustomOverlay else { return }
        AppSwitcherOverlayController.shared.select(
            appIndex: data.index,
            windowIndex: data.windowIndex
        )
    }

    private func commitAppSwitcher(data: SwitcherData) {
        removeEscapeMonitors()
        Haptic.switcherCommit()
        let selectedApp = data.apps.indices.contains(data.index) ? data.apps[data.index] : nil

        if data.usesCustomOverlay {
            AppSwitcherOverlayController.shared.hide()
            if let selectedApp,
               data.windowsByApp.indices.contains(data.index),
               data.windowsByApp[data.index].indices.contains(data.windowIndex) {
                WindowTargeting.shared.activateSwitcherWindow(
                    data.windowsByApp[data.index][data.windowIndex],
                    in: selectedApp
                )
            } else {
                selectedApp?.unhide()
                selectedApp?.activate(options: [])
            }
        } else {
            // Releasing Command confirms the selection in the native Cmd+Tab panel.
            sendKeyEvent(0x3A, down: true,  flags: [.maskAlternate]) // kOpt
            sendKeyEvent(0x37, down: false, flags: [.maskCommand, .maskAlternate]) // kCmd
            sendKeyEvent(0x3A, down: false, flags: []) // kOpt

            if Settings.shared.appSwitcher.restoreMinimizedOnCommit {
                let selectedPID = selectedApp?.processIdentifier
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    guard let pid = selectedPID ?? NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
                    WindowTargeting.shared.unminimizeWindows(of: pid)
                }
            }
        }
    }

    private func installEscapeMonitors() {
        guard escapeMonitorLocal == nil else { return }
        escapeMonitorLocal = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                self?.cancelAppSwitcher()
                return nil
            }
            return event
        }
        escapeMonitorGlobal = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                self?.cancelAppSwitcher()
            }
        }
    }

    private func removeEscapeMonitors() {
        if let monitor = escapeMonitorLocal { NSEvent.removeMonitor(monitor); escapeMonitorLocal = nil }
        if let monitor = escapeMonitorGlobal { NSEvent.removeMonitor(monitor); escapeMonitorGlobal = nil }
    }

    func cancelAppSwitcher() {
        guard case .switchingApps(let data) = phase else { return }
        removeEscapeMonitors()
        if data.usesCustomOverlay {
            AppSwitcherOverlayController.shared.hide()
        } else {
            sendKeyEvent(0x37, down: false, flags: []) // kCmd
        }
        phase = .idle
        lastStepTime = 0
        updateObservableState()
    }

    // MARK: - Reciprocal & Continuous

    func executeGestureRuleAction(_ rule: GestureRule) {
        if let observer = testActionObserver {
            observer(rule, "Swipe", rule.fingers)
            return
        }
        Haptic.forRule(rule)
        ActionExecutor.shared.execute(rule.action, appPath: rule.appPath,
                                      menuItemPath: rule.menuItemPath, menuTargetBundleID: rule.appFilter,
                                      customShortcut: rule.customShortcut,
                                      advancedKeyboard: rule.advancedKeyboard,
                                      shortcutName: rule.shortcutName, script: rule.script)
    }

    func executeSwipeRule(_ rule: GestureRule, fingers: Int, direction: GestureDirection) {
        executeGestureRuleAction(rule)

        // Track what just fired so we can detect back-to-back same-direction toggles.
        let previousFired = lastFiredSwipe
        lastFiredSwipe = (fingers: fingers, direction: direction)

        if rule.reciprocalEnabled {
            // If the user just fired the same direction twice in a row (e.g. swipe-up
            // to open Mission Control, then swipe-up again to close it), that second
            // gesture consumed the toggle — don't leave a token pointing the other way
            // or the very next gesture in that direction gets hijacked.
            let isToggle = previousFired?.fingers == fingers && previousFired?.direction == direction
            if isToggle {
                clearReciprocalToken()
                // Toggle pair consumed (open → close). The next same-direction swipe
                // re-opens, so it must arm a fresh token — reset tracking to alternate.
                lastFiredSwipe = nil
            } else {
                reciprocalToken = makeReciprocalToken(rule: rule, direction: direction)
            }
        } else {
            clearReciprocalToken()
        }
        updateObservableState()
    }

    func consumeReciprocalToken(fingers: Int, direction: GestureDirection, now: TimeInterval) -> Bool {
        guard let token = reciprocalToken,
              now <= token.expiresAt,
              token.fingers == fingers,
              token.direction == direction else {
            // Don't clear the token on a miss — it may still be valid for the next gesture.
            // It will expire on its own via the TTL, or get replaced when a new rule fires.
            return false
        }
        clearReciprocalToken()
        lastFiredSwipe = nil   // reciprocal consumed — reset toggle tracking
        Haptic.reciprocal()
        ActionExecutor.shared.execute(token.inverseAction)
        return true
    }

    private func makeReciprocalToken(rule: GestureRule, direction: GestureDirection) -> ReciprocalToken? {
        let rev: GestureDirection
        switch direction {
        case .swipeLeft: rev = .swipeRight; case .swipeRight: rev = .swipeLeft
        case .swipeUp:   rev = .swipeDown;  case .swipeDown:  rev = .swipeUp
        default: return nil
        }
        let inverse = rule.reciprocalAction ?? rule.action.inverseAction ?? .doNothing
        return ReciprocalToken(inverseAction: inverse,
                               fingers: rule.fingers, direction: rev, sourceRuleID: rule.id,
                               expiresAt: ProcessInfo.processInfo.systemUptime + 1.5)
    }

    func clearReciprocalToken() { reciprocalToken = nil; isReciprocalActive = false }

    func executeContinuousAction(_ action: GestureAction, shortcut: KeyboardShortcut? = nil, keyboard: [KeyboardInputStep] = []) {
        if let observer = testContinuousActionObserver {
            observer(action)
            return
        }
        Haptic.forAction(action)
        ActionExecutor.shared.execute(action, customShortcut: shortcut, advancedKeyboard: keyboard)
    }

    func executeContinuousEndAction(for data: SwipeTrackData) {
        guard let rule = data.continuousRule else { return }
        executeContinuousAction(rule.continuousEndAction, shortcut: rule.continuousEndShortcut, keyboard: rule.continuousEndKeyboard)
    }

    func continuousUpdateAction(for dir: GestureDirection, in rule: GestureRule) -> GestureAction {
        (dir == .swipeLeft || dir == .swipeDown) ? rule.continuousNegativeAction : rule.continuousPositiveAction
    }
    func continuousUpdateKeyboard(for dir: GestureDirection, in rule: GestureRule) -> [KeyboardInputStep] {
        (dir == .swipeLeft || dir == .swipeDown) ? rule.continuousNegativeKeyboard : rule.continuousPositiveKeyboard
    }
    func continuousUpdateShortcut(for dir: GestureDirection, in rule: GestureRule) -> KeyboardShortcut? {
        (dir == .swipeLeft || dir == .swipeDown) ? rule.continuousNegativeShortcut : rule.continuousPositiveShortcut
    }

    // MARK: - Helpers

    func captureModifiers() -> CapturedModifiers { testModifiersOverride ?? CapturedModifiers(NSEvent.modifierFlags) }

    private func updateObservableState() {
        let newPhaseName: String
        switch phase {
        case .idle: newPhaseName = "Idle"; case .candidate: newPhaseName = "Candidate"
        case .lockedSwipe: newPhaseName = "Locked (Swipe)"; case .ignored: newPhaseName = "Ignored"
        case .fired: newPhaseName = "Fired"; case .continuousSwipe: newPhaseName = "Continuous"
        case .switchingApps: newPhaseName = "App Switcher"
        }
        let newReciprocal = (reciprocalToken != nil)
        let stateChanged = (newPhaseName != currentPhaseName) || (newReciprocal != isReciprocalActive)
        currentPhaseName = newPhaseName
        isReciprocalActive = newReciprocal
        if stateChanged {
            onStateChange?()
        }
    }

    func sendCmdTab() { sendKeyEvent(0x30, down: true, flags: .maskCommand); sendKeyEvent(0x30, down: false, flags: .maskCommand) }
    func sendCmdShiftTab() {
        sendKeyEvent(0x38, down: true,  flags: [.maskCommand, .maskShift])
        sendKeyEvent(0x30, down: true,  flags: [.maskCommand, .maskShift])
        sendKeyEvent(0x30, down: false, flags: [.maskCommand, .maskShift])
        sendKeyEvent(0x38, down: false, flags: .maskCommand)
    }

    private func sendKeyEvent(_ key: CGKeyCode, down: Bool, flags: CGEventFlags) {
        let src = keyEventSource ?? CGEventSource(stateID: .hidSystemState)
        guard let e = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: down) else { return }
        e.flags = flags; e.post(tap: .cghidEventTap)
    }
}
