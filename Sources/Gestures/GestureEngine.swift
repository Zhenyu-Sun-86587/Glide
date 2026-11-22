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

    /// macOS accessibility zoom is "double-tap three fingers, then drag". A brief,
    /// motionless 3-finger tap followed by an immediate 3-finger re-touch is that
    /// zoom drag — the whole second touch session must not trigger any gesture.
    private var touchSessionStart: (time: TimeInterval, cx: Float, cy: Float)?
    private var touchSessionMovement: Float = 0
    private var lastThreeFingerTapEnd: TimeInterval = 0
    private var isSystemZoomSession = false
    /// Longest contact still considered a "tap" (system double-tap taps are ~0.1s).
    private let tapMaxDuration: TimeInterval = 0.25
    /// Max centroid travel (normalized) for a contact to count as a tap.
    private let tapMaxMovement: Float = 0.025
    /// Max gap between tap release and the zoom drag's re-touch.
    private let doubleTapWindow: TimeInterval = 0.4

    /// A normal click deferred until we know whether it's actually a force click.
    /// Resolved by either a mouse-up (→ normal click) or a deep press (→ force click).
    private var pendingClick: (rule: GestureRule, fingers: Int)?
    /// Safety net that flushes a pending click if a mouse-up event is ever missed.
    private var pendingClickTimeout: DispatchWorkItem?
    /// Upper bound before a deferred click is force-flushed as a normal click.
    private let pendingClickSafetyTimeout: TimeInterval = 0.7

    /// Pending Tap & Hold — fires when fingers rest motionless past tapHoldDuration.
    private var holdWorkItem: DispatchWorkItem?
    private var holdArmedFingerCount = 0
    private var holdStartCentroid: (x: Float, y: Float)?
    private var holdMaxMovement: Float = 0

    /// Discrete low-finger recognizer (Stage 1: 1-finger corner Tap/Hold;
    /// Stage 2: 1-finger corner Click/Force Click & 2-finger Force Click).
    private let discreteRecognizer = DiscreteGestureRecognizer()
    // A HID transition can reach main just before MT publishes the corresponding
    // frame. Retain only a short, bounded set and replay by the original timestamp.
    private var pendingInput: [(input: DiscreteInput, uptime: TimeInterval, diagnose: Bool)] = []
    private var inputFlush: DispatchWorkItem?
    private(set) var discretePressSession: TimeInterval?
    private var loggedSession: TimeInterval?
    private var loggedCount = -1
    private var discreteSettingsUptime: TimeInterval = 0
    private var discreteHoldWorkItem: DispatchWorkItem?
    private var discretePressTimeoutWorkItem: DispatchWorkItem?
    /// Snapshot of the intended fullscreen target captured at press onset before
    /// a forwarded native click can alter window focus.
    private var capturedFullscreenTarget: AXUIElement?
    /// True once a 3-finger discrete pinch/spread has fired in the current 3+ finger
    /// contact session, preventing the legacy swipe engine from also locking or firing.
    private var discreteClaimedThreeFinger = false

    // MARK: - Observable state
    private(set) var currentPhaseName: String = "Idle"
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
        guard AXIsProcessTrusted() else { AppLogger.diagnostic("[Engine] Not trusted"); return }
        guard !isRunning else { return }

        TouchTracker.resetGlobalMTState()
        phase = .idle
        reciprocalToken = nil
        removeEscapeMonitors()
        lastFiredSwipe = nil
        pendingClickTimeout?.cancel(); pendingClickTimeout = nil; pendingClick = nil
        cancelHoldTimer()
        cancelDiscreteHoldTimer()
        cancelDiscretePressTimeout()
        touchSessionStart = nil; touchSessionMovement = 0
        lastThreeFingerTapEnd = 0; isSystemZoomSession = false

        TouchTracker.updateTuningCache(edgeMarginEnabled: Settings.shared.tuning.edgeMarginEnabled,
                                        edgeMargin: Settings.shared.tuning.edgeMargin)
        TrackPointController.shared.applySettings()
        EdgeControlsController.shared.applySettings()
        syncDiscreteGestureSettings()
        inputManager.setupTaps()
        MultitouchBridge.shared.start(callback: glideMTCallback)
        inputManager.installMonitors()
        inputManager.setDiscreteInputObservation(
            pressure: discreteRecognizer.capabilities.observesPressureInput,
            pressActions: discreteRecognizer.capabilities.observesPressActions
        )
        AppSwitcherState.shared.startMRUTracking()

        isRunning = true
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
    }

    func stop() {
        guard isRunning else { return }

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
        pendingClickTimeout?.cancel(); pendingClickTimeout = nil; pendingClick = nil
        cancelHoldTimer()
        cancelDiscreteHoldTimer()
        cancelDiscretePressTimeout()
        resetDiscreteInput()
        loggedSession = nil
        discreteRecognizer.reset(newBridgeGeneration: TouchTracker.currentBridgeGeneration())
        isRunning = false
        AppSwitcherState.shared.stopMRUTracking()
        updateObservableState()
        AppLogger.diagnostic("[Engine] Stopped")
    }

    // MARK: - Touch update

    func onTouches(_ frame: TouchFrameData) {
        guard isRunning else { return }
        let now = ProcessInfo.processInfo.systemUptime

        if frame.count >= 3 {
            if touchSessionStart == nil {
                touchSessionStart = (time: now, cx: frame.cx, cy: frame.cy)
                touchSessionMovement = 0
                // Re-touch right after a 3-finger tap → system zoom drag.
                isSystemZoomSession = now - lastThreeFingerTapEnd < doubleTapWindow
                if isSystemZoomSession { phase = .ignored }
            } else if let start = touchSessionStart {
                let dx = frame.cx - start.cx, dy = frame.cy - start.cy
                touchSessionMovement = max(touchSessionMovement, (dx * dx + dy * dy).squareRoot())
            }
        } else if let start = touchSessionStart {
            // Session ended — was it a tap (short + motionless)?
            let wasTap = now - start.time < tapMaxDuration && touchSessionMovement < tapMaxMovement
            lastThreeFingerTapEnd = wasTap ? now : 0
            touchSessionStart = nil
            isSystemZoomSession = false
        }

        // Leave events untouched while a contact could still be a zoom double-tap
        // (short + motionless) and during the zoom drag itself — suppressing the
        // taps starves the system recognizer and native zoom never triggers.
        let couldBeTap: Bool = {
            guard let start = touchSessionStart else { return false }
            return now - start.time < tapMaxDuration && touchSessionMovement < tapMaxMovement
        }()
        // Tap stays active whenever 3+ fingers are down EXCEPT during the native
        // zoom drag, where every event must reach the system. In the initial
        // tap-detection window we keep the tap on but pass gesture-class events
        // (tapWindowActive) so the zoom double-tap is still recognized — while
        // scroll stays suppressed, so a swipe can't scrub video at gesture onset.
        inputManager.tapWindowActive = couldBeTap
        inputManager.setSuppressionActive(frame.count >= 3 && !isSystemZoomSession)
        currentFingerCount = Int(frame.count)

        // Tap & Hold: (re)arm whenever the resting finger count changes, cancel on lift.
        if frame.count >= 3 {
            if Int(frame.count) != holdArmedFingerCount {
                if TouchTracker.areClickTouchesSimultaneous() {
                    armHoldTimer(fingerCount: Int(frame.count), cx: frame.cx, cy: frame.cy)
                } else {
                    cancelHoldTimer()
                }
            } else if holdArmedFingerCount > 0, let start = holdStartCentroid {
                let dx = frame.cx - start.x
                let dy = frame.cy - start.y
                holdMaxMovement = max(holdMaxMovement, (dx * dx + dy * dy).squareRoot())
                if holdMaxMovement >= tapMaxMovement {
                    cancelHoldTimer()
                }
            }
        } else {
            cancelHoldTimer()
        }

        if frame.count < 3 {
            TouchTracker.glideClickFingerCount = 0
            discreteClaimedThreeFinger = false
            finishIfNeeded()
            updateObservableState()
            return
        }

        currentCentroidX = frame.cx
        currentCentroidY = frame.cy

        if discreteClaimedThreeFinger {
            cancelHoldTimer()
            if case .fired = phase { } else { phase = .fired }
            return
        }

        if TouchTracker.glideClickFingerCount >= 3 {
            discreteRecognizer.cancelThreeFingerPinch(reason: "legacy 3-finger physical press")
            return
        }

        if let nextPhase = processor.handleTouches(frame, phase: phase, tuning: Settings.shared.tuning) {
            phase = nextPhase
            if isLegacyThreeFingerClaimed {
                discreteRecognizer.cancelThreeFingerPinch(reason: "legacy 3-finger swipe locked")
            }
            updateObservableState()
        }
    }

    // MARK: - Tap & Hold

    private func armHoldTimer(fingerCount n: Int, cx: Float, cy: Float) {
        holdWorkItem?.cancel()
        holdWorkItem = nil
        holdArmedFingerCount = n
        holdStartCentroid = (x: cx, y: cy)
        holdMaxMovement = 0
        guard GestureRuleResolver.hasHoldRule(fingers: n) else { return }
        let work = DispatchWorkItem { [weak self] in self?.fireHoldIfStillValid(fingerCount: n) }
        holdWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Settings.shared.tuning.tapHoldDuration, execute: work)
    }

    private func cancelHoldTimer() {
        holdWorkItem?.cancel()
        holdWorkItem = nil
        holdArmedFingerCount = 0
        holdStartCentroid = nil
    }

    private func fireHoldIfStillValid(fingerCount n: Int) {
        holdWorkItem = nil
        guard isRunning,
              TouchTracker.glideActiveTouches == Int32(n),
              TouchTracker.glideClickFingerCount == 0,
              NSEvent.pressedMouseButtons & 1 == 0,   // physical press → click/force-click path
              !isSystemZoomSession,
              holdMaxMovement < tapMaxMovement else { return }
        switch phase {
        case .fired, .switchingApps, .continuousSwipe, .lockedSwipe: return
        default: break
        }
        guard let rule = GestureRuleResolver.bestRule(fingers: n, direction: .tapHold,
                                                      modifiers: captureModifiers()) else { return }
        Haptic.forRule(rule)   // the instant the hold is recognized
        fireClickRule(rule, label: "Hold", fingerCount: n)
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
        var surfaceW: Double = 0
        var surfaceH: Double = 0
        if GLDTGetSurfaceDimensions(&surfaceW, &surfaceH), surfaceW > 0, surfaceH > 0 {
            discreteRecognizer.configuration.verticalScale = Float(min(1.0, max(0.4, surfaceH / surfaceW)))
        } else {
            discreteRecognizer.configuration.verticalScale = 0.625
        }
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

    private var isLegacyThreeFingerClaimed: Bool {
        switch phase {
        case .lockedSwipe, .continuousSwipe, .switchingApps, .fired:
            return true
        default:
            return false
        }
    }

    /// Consumes a raw-contact snapshot copied ahead of the 3+ finger edge filter.
    func onDiscreteTouchFrame(_ snapshot: ContactFrameSnapshot) {
        guard isRunning, discreteRecognizer.capabilities.isActive, snapshot.bridgeGeneration == TouchTracker.currentBridgeGeneration(),
              snapshot.sessionStartUptime >= discreteSettingsUptime else { return }
        if snapshot.rawActiveCount == 0 {
            discreteClaimedThreeFinger = false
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
        let swipeClaimed = isLegacyThreeFingerClaimed || TouchTracker.glideClickFingerCount >= 3
        let result = discreteRecognizer.ingest(frame: snapshot, externalOwnerActive: isExternalDiscreteOwnerActive,
                                               reserveTap: reserved || stick.reservesFirstTap,
                                               reserveHold: reserved || stick.reservesHold,
                                               legacySwipeClaimed: swipeClaimed)
        applyDiscreteResult(result)
        flushDiscreteInput(before: snapshot.hostUptime.nextUp)
        if discreteRecognizer.finishedSessionStart == snapshot.sessionStartUptime {
            TouchTracker.finishDiscreteMotion(for: snapshot)
        }
    }

    private func resetDiscreteInput() {
        discretePressSession = nil
        capturedFullscreenTarget = nil
        discreteClaimedThreeFinger = false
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
            if case .pressure(let stage, _) = input, stage >= 1 {
                discreteRecognizer.noteUnassociatedPress(at: uptime)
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
        let owner = isExternalDiscreteOwnerActive
        let result: DiscreteRecognitionResult
        switch input {
        case .pressure(let stage, let secondary):
            result = discreteRecognizer.notePressure(stage: stage, secondary: secondary,
                                                     bridgeGeneration: frame.bridgeGeneration,
                                                     sessionStartUptime: frame.sessionStartUptime,
                                                     eventUptime: uptime, observedFrame: frame, externalOwnerActive: owner)
        case .secondaryDown:
            result = discreteRecognizer.noteSecondaryDown(bridgeGeneration: frame.bridgeGeneration,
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
        applyDiscreteResult(result)
    }

    func cancelDiscreteCandidate() {
        capturedFullscreenTarget = nil
        let result = discreteRecognizer.cancelCandidate()
        if result.cancelHold { cancelDiscreteHoldTimer() }
        if result.cancelPressTimeout { cancelDiscretePressTimeout() }
    }

    private func applyDiscreteResult(_ result: DiscreteRecognitionResult) {
        if result.pressOnset, hasActiveFullscreenRule() {
            capturedFullscreenTarget = WindowTargeting.shared.captureFullscreenTarget()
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
            handleDiscreteTrigger(trigger, forceSource: result.forceSource)
            capturedFullscreenTarget = nil
        } else if result.cancelPressTimeout {
            capturedFullscreenTarget = nil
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
        guard isRunning, TouchTracker.isLiveHold(schedule),
              let trigger = discreteRecognizer.evaluateHoldTimer(
                sessionID: schedule.sessionID, bridgeGeneration: schedule.bridgeGeneration, now: now,
                externalOwnerActive: isExternalDiscreteOwnerActive || TrackPointController.shared.reservesHold || EdgeControlsController.shared.isSuppressingPointer
              ) else { return }
        discreteHoldWorkItem = nil
        handleDiscreteTrigger(trigger, forceSource: nil)
    }

    private func handleDiscreteTrigger(_ trigger: DiscreteGestureTrigger, forceSource: DiscreteForceSource?) {
        let sourceTag = forceSource.map { " source=\($0)" } ?? ""
        AppLogger.diagnostic("[Discrete] trigger \(trigger)\(sourceTag)")
        guard isRunning, AXIsProcessTrusted() else { AppLogger.diagnostic("[Discrete] action skipped: engine or AX unavailable"); return }
        if case .switchingApps = phase { AppLogger.diagnostic("[Discrete] action skipped: switching apps"); return }
        let modifiers = captureModifiers()
        let capturedWindow = capturedFullscreenTarget
        switch trigger {
        case .tap(let fingers, let zone):
            guard let rule = GestureRuleResolver.discreteCornerRule(
                fingers: fingers, direction: .tap, zone: zone, modifiers: modifiers
            ) else { AppLogger.diagnostic("[Discrete] action skipped: no matching rule"); return }
            Haptic.forRule(rule)
            executeClickLikeRule(rule, label: "Tap (\(zone.rawValue))", fingerCount: fingers, capturedWindow: nil)
        case .tapHold(let fingers, let zone):
            guard let rule = GestureRuleResolver.discreteCornerRule(
                fingers: fingers, direction: .tapHold, zone: zone, modifiers: modifiers
            ) else { AppLogger.diagnostic("[Discrete] action skipped: no matching rule"); return }
            Haptic.forRule(rule)
            executeClickLikeRule(rule, label: "Hold (\(zone.rawValue))", fingerCount: fingers, capturedWindow: nil)
        case .click(let fingers, let zone):
            guard let rule = GestureRuleResolver.discreteCornerRule(
                fingers: fingers, direction: .click, zone: zone, modifiers: modifiers
            ) else { AppLogger.diagnostic("[Discrete] action skipped: no matching rule"); return }
            Haptic.forRule(rule)
            executeClickLikeRule(rule, label: "Click (\(zone.rawValue))", fingerCount: fingers, capturedWindow: capturedWindow)
        case .forceClick(let fingers, let zone, let cx, let cy):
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
            // emit one immediate crisp MTActuator Force detent instead of stacking Haptic.forRule.
            if forceSource == .hardwareForceThreshold {
                HapticEngine.shared.playForceDetent()
            } else {
                Haptic.forRule(matchedRule)
            }
            executeClickLikeRule(matchedRule, label: "Force Click (\(matchedRule.zone.rawValue))", fingerCount: fingers, capturedWindow: capturedWindow)
        case .pinch(let fingers):
            if fingers == 3 {
                discreteClaimedThreeFinger = true
                cancelHoldTimer()
                phase = .fired
            }
            guard let rule = GestureRuleResolver.discretePinchRule(
                fingers: fingers, direction: .pinch, modifiers: modifiers
            ) else { AppLogger.diagnostic("[Discrete] action skipped: no matching pinch rule"); return }
            Haptic.forRule(rule)
            executeClickLikeRule(rule, label: "Pinch", fingerCount: fingers, capturedWindow: nil)
        case .spread(let fingers):
            if fingers == 3 {
                discreteClaimedThreeFinger = true
                cancelHoldTimer()
                phase = .fired
            }
            guard let rule = GestureRuleResolver.discretePinchRule(
                fingers: fingers, direction: .spread, modifiers: modifiers
            ) else { AppLogger.diagnostic("[Discrete] action skipped: no matching spread rule"); return }
            Haptic.forRule(rule)
            executeClickLikeRule(rule, label: "Spread", fingerCount: fingers, capturedWindow: nil)
        }
    }

    /// Dispatches the action; each recognizer owns its own one-shot state.
    private func executeClickLikeRule(_ rule: GestureRule, label: String, fingerCount n: Int, capturedWindow: AXUIElement? = nil) {
        AppLogger.diagnostic("[Engine] \(label) — \(n) finger(s) → \(rule.action.rawValue)")
        clearReciprocalToken()

        if rule.action == .quitApp {
            WindowTargeting.shared.quitAppAtCursor(NSEvent.mouseLocation)
        } else {
            ActionExecutor.shared.execute(rule.action, appPath: rule.appPath,
                                          menuItemPath: rule.menuItemPath, menuTargetBundleID: rule.appFilter,
                                          customShortcut: rule.customShortcut,
                                          advancedKeyboard: rule.advancedKeyboard,
                                          shortcutName: rule.shortcutName, script: rule.script,
                                          capturedWindow: capturedWindow)
        }
        updateObservableState()
    }

    // MARK: - Actions

    func allowsLegacyPress(for frame: ContactFrameSnapshot?) -> Bool {
        guard isRunning else { return false }
        if let frame, frame.sessionStartUptime < discreteSettingsUptime { return false }
        return discreteRecognizer.allowsLegacyPress(for: frame)
    }

    func processClick(fingerCount n: Int) {
        if case .switchingApps = phase { return }
        guard TouchTracker.areClickTouchesSimultaneous() else { return }

        let modifiers = captureModifiers()
        guard let rule = GestureRuleResolver.bestRule(fingers: n, direction: .click, modifiers: modifiers) else { return }

        // A Force Touch trackpad emits this normal click (stage 1) *before* the deep
        // press (stage 2). If a force-click rule is also configured for this finger
        // count, we can't yet tell whether this is a normal or force click. Defer it
        // and resolve on whichever happens first:
        //   • mouse-up  → it was a normal click  (flushPendingClick)
        //   • deep press → it was a force click  (processForceClick cancels this)
        // With no force rule, fire instantly (no added latency).
        let hasForceRule = GestureRuleResolver.bestRule(fingers: n, direction: .forceClick, modifiers: modifiers) != nil
        // Haptic at the moment the click is recognized (mouse-down), even when the
        // action itself is deferred until force-click resolution — feedback should
        // track the gesture, not the outcome.
        Haptic.forRule(rule)
        if hasForceRule {
            pendingClickTimeout?.cancel()
            pendingClick = (rule: rule, fingers: n)
            armPendingClickSafetyTimeout()
        } else {
            fireClickRule(rule, label: "Click", fingerCount: n)
        }
    }

    /// Safety net for a missed mouse-up. While the left button is still physically
    /// held, resolving now would fire a click mid-hold (the user may still be heading
    /// for a force click) — so keep re-arming until the button is actually released.
    private func armPendingClickSafetyTimeout() {
        pendingClickTimeout?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.pendingClick != nil else { return }
            if NSEvent.pressedMouseButtons & 1 != 0 {
                self.armPendingClickSafetyTimeout()
            } else {
                self.flushPendingClick()
            }
        }
        pendingClickTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + pendingClickSafetyTimeout, execute: timeout)
    }

    /// Called when a left mouse-up is observed. If a click is pending (no deep press
    /// arrived before release), it was a normal click — fire it now.
    func flushPendingClick() {
        pendingClickTimeout?.cancel()
        pendingClickTimeout = nil
        guard let pc = pendingClick else { return }
        pendingClick = nil
        fireClickRule(pc.rule, label: "Click", fingerCount: pc.fingers)
    }

    func processForceClick(fingerCount n: Int) {
        if case .switchingApps = phase { return }
        guard TouchTracker.areClickTouchesSimultaneous() else { return }

        // Resolve against the corner the fingers rest in (centroid is fresh — the
        // fingers are still down at the deep press). No match (e.g. a center press
        // when only corner rules exist) → leave any pending normal click alone so
        // the mouse-up flushes it as an ordinary click.
        let modifiers = captureModifiers()
        guard let rule = GestureRuleResolver.forceClickRule(
                fingers: n, cx: currentCentroidX, cy: currentCentroidY,
                margin: Settings.shared.tuning.forceClickMargin, modifiers: modifiers) else { return }

        // Matched — the deep press supersedes any pending normal click.
        pendingClickTimeout?.cancel()
        pendingClickTimeout = nil
        pendingClick = nil

        Haptic.forRule(rule)   // at the deep press itself
        fireClickRule(rule, label: "Force Click", fingerCount: n)
    }

    private func fireClickRule(_ rule: GestureRule, label: String, fingerCount n: Int) {
        phase = .fired
        executeClickLikeRule(rule, label: label, fingerCount: n)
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
                selectedApp?.activate(options: .activateIgnoringOtherApps)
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

    func captureModifiers() -> CapturedModifiers { CapturedModifiers(NSEvent.modifierFlags) }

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
