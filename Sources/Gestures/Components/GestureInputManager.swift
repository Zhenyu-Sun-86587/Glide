import Cocoa
import ApplicationServices
import Darwin

/// Normalizes Quartz/AppKit event timestamps onto host monotonic uptime seconds.
///
/// On Apple Silicon (24 MHz Mach timebase, 125/3 ns/tick), mouse button CGEvents
/// can carry raw Mach tick counts while gesture/pressure CGEvents carry nanoseconds.
/// Testing both representations against callback receipt time picks the uniquely
/// plausible host-uptime acquisition timestamp without hardcoding event types or CPUs.
enum EventClock {
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    static func uptime(raw: UInt64, received: TimeInterval, maxAge: TimeInterval = 1.0) -> TimeInterval? {
        uptime(raw: raw, received: received, numer: timebase.numer, denom: timebase.denom, maxAge: maxAge)
    }

    static func uptime(raw: UInt64, received: TimeInterval, numer: UInt32, denom: UInt32,
                       maxAge: TimeInterval = 1.0) -> TimeInterval? {
        guard raw != 0, numer != 0, denom != 0,
              received.isFinite, maxAge.isFinite, maxAge >= 0 else { return nil }

        func fresh(_ t: TimeInterval) -> Bool {
            let age = received - t
            return age >= -0.002 && age <= maxAge
        }

        let asNanoseconds = Double(raw) * 1e-9
        if numer == denom {
            return fresh(asNanoseconds) ? asNanoseconds : nil
        }
        let asMachTicks = asNanoseconds * Double(numer) / Double(denom)
        switch (fresh(asNanoseconds), fresh(asMachTicks)) {
        case (true, false): return asNanoseconds
        case (false, true): return asMachTicks
        default: return nil
        }
    }

    static func uptime(for event: NSEvent, received: TimeInterval, maxAge: TimeInterval = 1.0) -> TimeInterval? {
        if let cgEvent = event.cgEvent {
            return uptime(raw: cgEvent.timestamp, received: received, maxAge: maxAge)
        }
        let ts = event.timestamp
        guard ts.isFinite, ts > 0, received.isFinite, maxAge.isFinite, maxAge >= 0 else { return nil }
        let age = received - ts
        return (age >= -0.002 && age <= maxAge) ? ts : nil
    }
}

final class GestureInputManager {
    weak var engine: GestureEngine?

    var suppressionTap: CFMachPort?
    var suppressionSource: CFRunLoopSource?
    private(set) var suppressionEnabled = false
    private var suppressedDownNumber: Int64?

    /// During the zoom double-tap window the tap stays active, but gesture-class
    /// events are passed through so macOS can recognize the tap. Scroll is always
    /// swallowed at 3+ fingers regardless, so a moving swipe can't scrub video.
    var tapWindowActive = false

    var clickObservationTap: CFMachPort?
    var clickObservationSource: CFRunLoopSource?
    var clickTapInstalled = false

    var trackPointTap: CFMachPort?
    var trackPointSource: CFRunLoopSource?
    private(set) var trackPointSuppressionEnabled = false

    /// Features that currently need native pointer motion swallowed. Held as a
    /// set rather than a flag because two of them can overlap, and whichever
    /// finished first would otherwise switch the tap off underneath the other.
    private var pointerSuppressionOwners: Set<PointerSuppressionOwner> = []

    enum PointerSuppressionOwner: Hashable {
        case trackPoint
        case edgeControls
    }

    var interactionMonitors: [Any] = []
    private var localDiscretePressureMonitor: Any?
    private var observesDiscretePointer = false
    private var observesDiscretePressure = false
    private var lastPressure: [String: (stage: Int, timestamp: TimeInterval)] = [:]
    private var dragObserved = false
    private var lastGestureEnvelopeSession: TimeInterval?
    private var localDiscretePointerMonitor: Any?
    private var globalDiscreteDragMonitor: Any?
    var pressureMonitor: Any?
    var lastClickTime: TimeInterval = 0
    let clickCooldown: TimeInterval = 0.08
    var lastForceClickTime: TimeInterval = 0
    let forceCooldown: TimeInterval = 0.4
    /// Per-session deduplication for legacy stage-2 deep press observations across
    /// suppression tap + AppKit monitors so duplicate observers for the same press
    /// never double-dispatch, while a distinct subsequent session B (even <400ms later)
    /// is never blocked by session A's cooldown (#2).
    private var seenLegacyForceSessions: [(gen: UInt64, start: TimeInterval)] = []

    func resetLegacyForceDedup() {
        suppressedDownNumber = nil
        seenLegacyForceSessions.removeAll(keepingCapacity: true)
        lastForceClickTime = 0
        lastDownSession = nil
        lastClickTime = 0
        resetForceClickState()
    }

    var lockedCursorPosition: CGPoint?

    private var momentumBlockUntil: TimeInterval = 0
    private var momentumTimer: Timer?

    var isMomentumScrollBlocked: Bool {
        ProcessInfo.processInfo.systemUptime < momentumBlockUntil
    }

    func blockMomentumScroll(for duration: TimeInterval = 0.35) {
        momentumBlockUntil = ProcessInfo.processInfo.systemUptime + duration
        setSuppressionActive(true)
        momentumTimer?.invalidate()
        momentumTimer = Timer.scheduledTimer(withTimeInterval: duration, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            if TouchTracker.glideActiveTouches < 3 {
                self.setSuppressionActive(false)
            }
        }
    }

    func cancelMomentumScrollBlock() {
        momentumBlockUntil = 0
        momentumTimer?.invalidate()
        momentumTimer = nil
        if TouchTracker.glideActiveTouches < 3 {
            setSuppressionActive(false)
        }
    }

    private var workspaceObservers: [NSObjectProtocol] = []

    private static var _cachedSecureInputPID: pid_t? = nil
    private static var _lastSecureInputCheck: TimeInterval = 0
    private static let secureInputCheckInterval: TimeInterval = 0.5

    static func currentSecureInputPID(forceRefresh: Bool = false) -> pid_t? {
        let now = ProcessInfo.processInfo.systemUptime
        if !forceRefresh && (now - _lastSecureInputCheck) < secureInputCheckInterval {
            return _cachedSecureInputPID
        }
        _lastSecureInputCheck = now
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any],
              let pidNumber = dict["kCGSSessionSecureInputPID"] as? NSNumber else {
            _cachedSecureInputPID = nil
            return nil
        }
        let pid = pid_t(pidNumber.int32Value)
        _cachedSecureInputPID = (pid > 0) ? pid : nil
        return _cachedSecureInputPID
    }

    static var isSecureInputActive: Bool {
        return currentSecureInputPID() != nil
    }

    init(engine: GestureEngine) {
        self.engine = engine
        Self.enableBackgroundCursorControl()
    }

    private static func enableBackgroundCursorControl() {
        typealias CGSConnectionID = Int32
        guard let cgsHandle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY) else { return }
        defer { dlclose(cgsHandle) }
        guard let symMain = dlsym(cgsHandle, "CGSMainConnectionID"),
              let symSet = dlsym(cgsHandle, "CGSSetConnectionProperty") else { return }
        typealias CGSMainConnectionIDFunc = @convention(c) () -> CGSConnectionID
        typealias CGSSetConnectionPropertyFunc = @convention(c) (CGSConnectionID, CGSConnectionID, CFString, CFBoolean) -> Int32
        let getMainCGS = unsafeBitCast(symMain, to: CGSMainConnectionIDFunc.self)
        let setProp = unsafeBitCast(symSet, to: CGSSetConnectionPropertyFunc.self)
        let cid = getMainCGS()
        _ = setProp(cid, cid, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }

    // Suppression ports deliberately sleep until a gesture owns them. The
    // listen-only mouse port, in contrast, must always be receiving events.
    var tapsReady: Bool {
        func ready(_ port: CFMachPort?, required: Bool) -> Bool {
            guard let port, CFMachPortIsValid(port) else { return false }
            return !required || CGEvent.tapIsEnabled(tap: port)
        }
        return clickTapInstalled && ready(clickObservationTap, required: true)
            && ready(suppressionTap, required: suppressionEnabled)
            && ready(trackPointTap, required: trackPointSuppressionEnabled)
    }

    func setupTaps() {
        setupSuppressionTap()
        setupClickObservationTap()
        setupTrackPointTap()
        MultitouchBridge.shared.setButtonStateCallback { buttonState, _, _ in
            // Hardware callbacks arrive off-main. Keep all click/pressure state
            // on the same run loop as the HID taps and NSEvent monitors.
            let now = ProcessInfo.processInfo.systemUptime
            let generation = TouchTracker.currentBridgeGeneration()
            DispatchQueue.main.async {
                guard generation == TouchTracker.currentBridgeGeneration(),
                      let im = GestureEngine.shared.inputManager, im.engine?.isRunning == true,
                      !GestureInputManager.isSecureInputActive else { return }
                if buttonState == 1, TouchTracker.glideActiveTouches >= 3 {
                    TouchTracker.glideClickFingerCount = TouchTracker.glideActiveTouches
                    im.handleClickDown(at: now)
                } else if buttonState == 0 {
                    im.releaseClick(at: now)
                }
            }
        }
    }

    func teardownTaps() {
        cancelMomentumScrollBlock()
        GLDTSetButtonStateCallback(nil, nil)
        teardownSuppressionTap()
        teardownClickObservationTap()
        teardownTrackPointTap()
    }

    func setupSuppressionTap() {
        let mask = UInt64(NSEvent.EventTypeMask.gesture.rawValue)
                 | UInt64(NSEvent.EventTypeMask.pressure.rawValue)
                 | UInt64(1 << CGEventType.scrollWheel.rawValue)
                 | UInt64(1 << CGEventType.leftMouseDown.rawValue)
                 | UInt64(1 << CGEventType.leftMouseUp.rawValue)

        suppressionTap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, cgEvent, _ in
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if GestureEngine.shared.inputManager.suppressionEnabled,
                       let tap = GestureEngine.shared.inputManager.suppressionTap {
                        AppLogger.diagnostic("[Input] Suppression tap timed out — re-enabling")
                        CGEvent.tapEnable(tap: tap, enable: true)
                    }
                    return nil
                }
                if GestureInputManager.isSecureInputActive {
                    return Unmanaged.passUnretained(cgEvent)
                }
                if type == .leftMouseDown || type == .leftMouseUp {
                    let now = ProcessInfo.processInfo.systemUptime
                    let consumed = GestureEngine.shared.inputManager.consumeLeftButton(
                        down: type == .leftMouseDown, number: cgEvent.getIntegerValueField(.mouseEventNumber),
                        at: EventClock.uptime(raw: cgEvent.timestamp, received: now) ?? now, location: cgEvent.location)
                    return consumed ? nil : Unmanaged.passUnretained(cgEvent)
                }
                let isScroll = type.rawValue == CGEventType.scrollWheel.rawValue
                if isScroll {
                    if TouchTracker.glideActiveTouches >= 3 {
                        return nil
                    }
                    if let im = GestureEngine.shared.inputManager, im.isMomentumScrollBlocked {
                        if let ns = NSEvent(cgEvent: cgEvent) {
                            if ns.momentumPhase != [] {
                                return nil
                            }
                            if ns.phase == .began {
                                DispatchQueue.main.async { im.cancelMomentumScrollBlock() }
                            }
                        }
                    }
                }
                if TouchTracker.glideActiveTouches >= 3 {
                    let im = GestureEngine.shared.inputManager!
                    let receipt = ProcessInfo.processInfo.systemUptime
                    let eventUptime = EventClock.uptime(raw: cgEvent.timestamp, received: receipt)
                    let isScroll = type.rawValue == CGEventType.scrollWheel.rawValue
                    // A third finger may have joined between the physical
                    // event and this callback. Preserve the native low-finger
                    // event and let the listen-only path handle its pressure.
                    if im.observesDiscretePressure, !isScroll {
                        if let eventUptime,
                           let raw = TouchTracker.discreteFrame(at: eventUptime)?.frame,
                           raw.rawActiveCount < 3 {
                            return Unmanaged.passUnretained(cgEvent)
                        } else if eventUptime == nil {
                            return Unmanaged.passUnretained(cgEvent)
                        }
                    }
                    // Deep-press events are gesture-class, so this tap swallows them
                    // while 3+ fingers are down — exactly when a force click can happen.
                    // The NSEvent pressure monitor would never see them; detect here first.
                    if !isScroll, let ns = NSEvent(cgEvent: cgEvent), ns.type == .pressure {
                        im.observePressure(ns, source: "HID-suppression", hidUptime: eventUptime, receipt: receipt)
                    }
                    // In the zoom tap window, still pass gesture-class events so the double-tap is recognized.
                    return im.tapWindowActive ? Unmanaged.passUnretained(cgEvent) : nil
                }
                return Unmanaged.passUnretained(cgEvent)
            },
            userInfo: nil)



        if let tap = suppressionTap {
            suppressionSource = CFMachPortCreateRunLoopSource(nil, tap, 0)
            // The main run loop explicitly, not "the current one". Every caller is
            // already on main, so this changes nothing today — but a teardown that
            // resolved a different run loop than its setup would strand the source
            // on main forever, and `checkHealth` tears these down and rebuilds them.
            CFRunLoopAddSource(CFRunLoopGetMain(), suppressionSource, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: false)
        }
    }

    func setSuppressionActive(_ active: Bool) {
        let shouldBeActive = active || isMomentumScrollBlocked
        if !shouldBeActive { suppressedDownNumber = nil }
        guard shouldBeActive != suppressionEnabled, let tap = suppressionTap else { return }
        suppressionEnabled = shouldBeActive
        CGEvent.tapEnable(tap: tap, enable: shouldBeActive)
    }

    func teardownSuppressionTap() {
        suppressedDownNumber = nil
        if let tap = suppressionTap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let src = suppressionSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes) }
        // Dropping the last Swift reference is not enough to take the tap down: the
        // Mach port has to be invalidated or the tap stays registered with the
        // WindowServer, which keeps handing it events nobody reads. `checkHealth`
        // rebuilds these on every failure, so each rebuild leaked one live tap.
        if let tap = suppressionTap { CFMachPortInvalidate(tap) }
        suppressionTap    = nil
        suppressionSource = nil
        suppressionEnabled = false
    }

    // MARK: - TrackPoint suppression
    //
    // While the corner TrackPoint drives the cursor, the finger holding the
    // stick is still a finger on the trackpad — macOS reads its drift as
    // ordinary pointer movement and fights the synthetic motion. This tap
    // swallows native pointer movement for the duration, passing only the
    // events CursorDriver posts (identified by their source user data).
    //
    // Scroll is suppressed for the same reason: a second resting finger is what
    // puts the stick into scroll mode, and macOS reads that same pair of contacts
    // as a two-finger scroll. Left unsuppressed, every stick scroll would arrive
    // twice. Below two contacts macOS emits no scroll anyway, so covering it
    // costs the pointer mode nothing.

    func setupTrackPointTap() {
        guard trackPointTap == nil else { return }
        let mask = UInt64(1 << CGEventType.mouseMoved.rawValue)
                 | UInt64(1 << CGEventType.leftMouseDragged.rawValue)
                 | UInt64(1 << CGEventType.rightMouseDragged.rawValue)
                 | UInt64(1 << CGEventType.otherMouseDragged.rawValue)
                 | UInt64(1 << CGEventType.scrollWheel.rawValue)

        trackPointTap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, cgEvent, _ in
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if GestureEngine.shared.inputManager.trackPointSuppressionEnabled,
                       let tap = GestureEngine.shared.inputManager.trackPointTap {
                        AppLogger.diagnostic("[Input] TrackPoint tap timed out — re-enabling")
                        CGEvent.tapEnable(tap: tap, enable: true)
                    }
                    return nil
                }
                if cgEvent.getIntegerValueField(.eventSourceUserData) == CursorDriver.syntheticMarker {
                    return Unmanaged.passUnretained(cgEvent)
                }
                if let locked = GestureEngine.shared.inputManager?.lockedCursorPosition {
                    CGWarpMouseCursorPosition(locked)
                    return nil
                }
                return nil
            },
            userInfo: nil)

        if let tap = trackPointTap {
            trackPointSource = CFMachPortCreateRunLoopSource(nil, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), trackPointSource, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: false)
        }
    }

    func setTrackPointSuppression(_ active: Bool) {
        setPointerSuppression(active, owner: .trackPoint)
    }

    /// Claims or releases pointer suppression on behalf of one feature. The tap
    /// stays on as long as any owner still holds it.
    func setPointerSuppression(_ active: Bool, owner: PointerSuppressionOwner) {
        guard !active || engine?.isRunning == true else { return }
        if active {
            pointerSuppressionOwners.insert(owner)
            if owner == .edgeControls && lockedCursorPosition == nil {
                lockedCursorPosition = CGEvent(source: nil)?.location
            }
        } else {
            pointerSuppressionOwners.remove(owner)
            if owner == .edgeControls || pointerSuppressionOwners.isEmpty {
                lockedCursorPosition = nil
            }
        }
        applyPointerSuppression(!pointerSuppressionOwners.isEmpty)
    }

    private func applyPointerSuppression(_ active: Bool) {
        guard active != trackPointSuppressionEnabled else { return }
        // Create on demand: the tap only exists once the feature is used.
        if active && trackPointTap == nil { setupTrackPointTap() }
        guard let tap = trackPointTap else { AppLogger.diagnostic("[Input] pointer suppression unavailable"); return }
        trackPointSuppressionEnabled = active
        CGAssociateMouseAndMouseCursorPosition(boolean_t(active ? 0 : 1))
        CGEvent.tapEnable(tap: tap, enable: active)
    }

    func teardownTrackPointTap() {
        CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
        lockedCursorPosition = nil
        if let tap = trackPointTap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let src = trackPointSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes) }
        if let tap = trackPointTap { CFMachPortInvalidate(tap) }
        trackPointTap    = nil
        trackPointSource = nil
        trackPointSuppressionEnabled = false
        pointerSuppressionOwners.removeAll()
    }

    func setupClickObservationTap() {
        guard !clickTapInstalled else { return }
        var events: NSEvent.EventTypeMask = [.leftMouseDown]
        if observesDiscretePressure { events.formUnion([.gesture, .pressure]) }
        if observesDiscretePointer {
            events.formUnion([.leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .rightMouseDragged])
        }
        let mask = events.rawValue
        clickObservationTap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, _ in
                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    if let tap = GestureEngine.shared.inputManager.clickObservationTap {
                        CGEvent.tapEnable(tap: tap, enable: true)
                    }
                    return nil
                }
                let manager = GestureEngine.shared.inputManager!
                let receipt = ProcessInfo.processInfo.systemUptime
                let eventUptime = EventClock.uptime(raw: event.timestamp, received: receipt)
                if manager.observesDiscretePressure {
                    manager.observeHID(type: type, event: event, uptime: eventUptime, receipt: receipt)
                }
                if type == .leftMouseDown, !GestureInputManager.isSecureInputActive {
                    manager.handleClickDown(at: eventUptime ?? receipt, location: event.location)
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: nil)

        if let tap = clickObservationTap {
            clickObservationSource = CFMachPortCreateRunLoopSource(nil, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), clickObservationSource, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            clickTapInstalled = true
            AppLogger.diagnostic("[Input] listen-only HID observer pressure=\(observesDiscretePressure) pointer=\(observesDiscretePointer)")
        } else {
            AppLogger.diagnostic("[Input] HID observer unavailable; using AppKit monitors")
        }
        syncDiscretePointerMonitors()
    }

    private func observeHID(type: CGEventType, event: CGEvent, uptime: TimeInterval?, receipt: TimeInterval) {
        switch type {
        case .leftMouseDown, .rightMouseDown, .leftMouseUp, .rightMouseUp:
            dragObserved = false
            let label: String
            switch type {
            case .leftMouseDown: label = "leftDown"
            case .leftMouseUp: label = "leftUp"
            case .rightMouseDown: label = "rightDown"
            case .rightMouseUp: label = "rightUp"
            default: label = "mouse"
            }
            let associatedPressure = NSEvent(cgEvent: event)?.associatedEventsMask.contains(.pressure) == true
            let uptimeText = uptime.map { String(format: "%.6f", $0) } ?? "invalid(raw=\(event.timestamp))"
            AppLogger.diagnostic("[Input] HID \(label) t=\(uptimeText) mousePressure=\(event.getDoubleValueField(.mouseEventPressure)) associatedPressure=\(associatedPressure)")
            guard observesDiscretePointer, let uptime else { return }
            switch type {
            case .leftMouseDown:
                if engine?.hasActiveDiscretePressNativeZoomRule() == true {
                    engine?.ensureDiscretePressZoomCapture(at: uptime, cursorQuartzPoint: event.location)
                }
            case .leftMouseUp:
                engine?.observeDiscreteInput(.mouseUp(secondary: false), uptime: uptime)
            case .rightMouseDown:
                if associatedPressure, engine?.hasActiveDiscretePressNativeZoomRule() == true {
                    engine?.ensureDiscretePressZoomCapture(at: uptime, cursorQuartzPoint: event.location)
                }
                engine?.observeDiscreteInput(.secondaryDown(associatedPressure: associatedPressure), uptime: uptime)
            case .rightMouseUp:
                engine?.observeDiscreteInput(.mouseUp(secondary: true), uptime: uptime)
            default:
                break
            }
        case .leftMouseDragged, .rightMouseDragged:
            guard observesDiscretePointer, let uptime,
                  event.getIntegerValueField(.eventSourceUserData) != CursorDriver.syntheticMarker else { return }
            observeDrag(at: uptime, dx: event.getDoubleValueField(.mouseEventDeltaX), dy: event.getDoubleValueField(.mouseEventDeltaY))
        default:
            guard let uptime else { return }
            // Quartz can wrap AppKit pressure as a gesture-class event.
            // NSEvent.stage is defined only after decoding an actual pressure event.
            // The next down may reach HID before the next MT callback. Only
            // discard an envelope inside an already sampled, finished low-finger session.
            if type.rawValue == NSEvent.EventType.gesture.rawValue,
               TouchTracker.discreteFrame(at: uptime, throughLatestSampleOnly: true)?.isRedundantMotion == true { return }
            guard let ns = NSEvent(cgEvent: event) else { return }
            if ns.type == .pressure {
                observePressure(ns, source: "HID", hidUptime: uptime, receipt: receipt)
            } else if Settings.shared.debugLoggingEnabled,
                      let frame = TouchTracker.discreteFrame(at: uptime)?.frame, frame.rawActiveCount <= 2,
                      lastGestureEnvelopeSession != frame.sessionStartUptime {
                lastGestureEnvelopeSession = frame.sessionStartUptime
                AppLogger.diagnostic("[Input] HID gesture decoded type=\(ns.type.rawValue) without pressure stage, t=\(uptime)")
            }
        }
    }

    private func observeDrag(at uptime: TimeInterval, dx: Double, dy: Double) {
        // A pressure update can accompany a stationary dragged event.
        // Raw displacement independently cancels motion on the trackpad.
        guard !dragObserved, dx != 0 || dy != 0 else { return }
        dragObserved = true
        engine?.observeDiscreteInput(.cancel, uptime: uptime)
    }

    func teardownClickObservationTap() {
        if let tap = clickObservationTap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let src = clickObservationSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes) }
        if let tap = clickObservationTap { CFMachPortInvalidate(tap) }
        clickObservationTap    = nil
        clickObservationSource = nil
        clickTapInstalled      = false
    }

    func installMonitors() {
        if let km = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown], handler: { _ in
            TouchTracker.recordKeyboardActivity()
        }) { interactionMonitors.append(km) }

        if let lkm = NSEvent.addLocalMonitorForEvents(matching: [.keyDown], handler: { event in
            TouchTracker.recordKeyboardActivity()
            return event
        }) { interactionMonitors.append(lkm) }

        if let m = NSEvent.addGlobalMonitorForEvents(matching: [.rightMouseDown, .otherMouseDown], handler: { [weak self] _ in
            self?.engine?.handleExternalInteraction()
        }) { interactionMonitors.append(m) }

        // Resolve a deferred click on release: if no deep press arrived before the
        // fingers lifted, it was a normal click. Dispatched async so it always runs
        // after the mouse-down's processClick has registered the pending click — the
        // flush itself stays inside the async for that ordering, since the pending
        // click can still be in flight at the instant the mouse-up fires. Skipping the
        // dispatch while the engine is stopped keeps every system-wide click from
        // scheduling a main-queue block that could have nothing to do.
        if let up = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp, .rightMouseDown, .rightMouseUp], handler: { [weak self] event in
            guard let self, self.engine?.isRunning == true else { return }
            let receipt = ProcessInfo.processInfo.systemUptime
            if event.type == .leftMouseUp || event.type == .rightMouseUp || event.type == .rightMouseDown {
                self.dragObserved = false
            }
            if self.observesDiscretePointer, !self.clickTapInstalled,
               let uptime = EventClock.uptime(for: event, received: receipt) {
                switch event.type {
                case .leftMouseUp:
                    self.engine?.observeDiscreteInput(.mouseUp(secondary: false), uptime: uptime)
                case .rightMouseDown:
                    self.engine?.observeDiscreteInput(.secondaryDown(associatedPressure: event.associatedEventsMask.contains(.pressure)), uptime: uptime)
                case .rightMouseUp:
                    self.engine?.observeDiscreteInput(.mouseUp(secondary: true), uptime: uptime)
                default:
                    break
                }
            }
            if event.type == .leftMouseUp {
                let upTime = EventClock.uptime(for: event, received: receipt) ?? receipt
                let sample = TouchTracker.discreteFrame(at: upTime)?.frame
                let session = sample.map { ($0.bridgeGeneration, $0.sessionStartUptime) }
                    ?? TouchTracker.physicalSessionKey(at: upTime)
                DispatchQueue.main.async {
                    self.engine?.processClickRelease(
                        at: upTime,
                        sessionBridgeGeneration: session?.0,
                        sessionStartUptime: session?.1
                    )
                }
            }
        }) { interactionMonitors.append(up) }

        // Fallback path only — while 3+ fingers are down the suppression tap consumes
        // pressure events before they reach this monitor, and calls handleDeepPress itself.
        // Discrete low-finger gestures observe real NSEvent.pressure stages (0 / 1 / 2)
        // correlated to the raw touch session, without mistaking Tap-to-Click mouseDown for a press.
        pressureMonitor = NSEvent.addGlobalMonitorForEvents(matching: .pressure) { [weak self] event in
            self?.observePressure(event, source: "AppKit-global", receipt: ProcessInfo.processInfo.systemUptime)
        }
        if let pm = pressureMonitor { interactionMonitors.append(pm) }

        let appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { _ in
            _ = GestureInputManager.currentSecureInputPID(forceRefresh: true)
        }
        workspaceObservers.append(appObserver)
    }

    func setDiscreteInputObservation(pressure: Bool, pressActions: Bool) {
        let flagsChanged = pressure != observesDiscretePressure || pressActions != observesDiscretePointer
        let refreshTap = clickTapInstalled && flagsChanged
        observesDiscretePressure = pressure
        observesDiscretePointer = pressActions
        if flagsChanged {
            lastPressure.removeAll()
            dragObserved = false
        }
        if refreshTap {
            teardownClickObservationTap()
            setupClickObservationTap()
        }
        if pressure, localDiscretePressureMonitor == nil {
            localDiscretePressureMonitor = NSEvent.addLocalMonitorForEvents(matching: .pressure) { [weak self] event in
                self?.observePressure(event, source: "AppKit-local", receipt: ProcessInfo.processInfo.systemUptime)
                return event
            }
        } else if !pressure, let monitor = localDiscretePressureMonitor {
            NSEvent.removeMonitor(monitor)
            localDiscretePressureMonitor = nil
        }

        syncDiscretePointerMonitors()
    }

    // Motion during a drag can arrive at the device rate. The HID tap already
    // sees both local and global drags. Use AppKit when tap creation fails.
    private func syncDiscretePointerMonitors() {
        let needsFallback = observesDiscretePointer && !clickTapInstalled
        if needsFallback, localDiscretePointerMonitor == nil {
            localDiscretePointerMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .rightMouseDragged]) { [weak self] event in
                let receipt = ProcessInfo.processInfo.systemUptime
                guard let self, let uptime = EventClock.uptime(for: event, received: receipt) else { return event }
                switch event.type {
                case .leftMouseUp:
                    self.dragObserved = false
                    self.engine?.observeDiscreteInput(.mouseUp(secondary: false), uptime: uptime)
                case .rightMouseDown:
                    self.dragObserved = false
                    self.engine?.observeDiscreteInput(.secondaryDown(associatedPressure: event.associatedEventsMask.contains(.pressure)), uptime: uptime)
                case .rightMouseUp:
                    self.dragObserved = false
                    self.engine?.observeDiscreteInput(.mouseUp(secondary: true), uptime: uptime)
                case .leftMouseDragged, .rightMouseDragged:
                    if event.cgEvent?.getIntegerValueField(.eventSourceUserData) != CursorDriver.syntheticMarker {
                        self.observeDrag(at: uptime, dx: event.deltaX, dy: event.deltaY)
                    }
                default:
                    break
                }
                return event
            }
        } else if !needsFallback, let monitor = localDiscretePointerMonitor {
            NSEvent.removeMonitor(monitor)
            localDiscretePointerMonitor = nil
        }

        if needsFallback, globalDiscreteDragMonitor == nil {
            globalDiscreteDragMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged, .rightMouseDragged]) { [weak self] event in
                let receipt = ProcessInfo.processInfo.systemUptime
                guard let uptime = EventClock.uptime(for: event, received: receipt) else { return }
                if event.cgEvent?.getIntegerValueField(.eventSourceUserData) != CursorDriver.syntheticMarker {
                    self?.observeDrag(at: uptime, dx: event.deltaX, dy: event.deltaY)
                }
            }
        } else if !needsFallback, let monitor = globalDiscreteDragMonitor {
            NSEvent.removeMonitor(monitor)
            globalDiscreteDragMonitor = nil
        }
    }

    /// Deep-press (stage 2) → force click. Called from both the suppression tap and the
    /// NSEvent pressure monitor; the cooldown dedupes if both ever see the same press.
    private func observePressure(_ event: NSEvent, source: String, hidUptime: TimeInterval? = nil, receipt: TimeInterval? = nil) {
        guard event.type == .pressure, let engine, engine.isRunning else { return }
        let now = receipt ?? ProcessInfo.processInfo.systemUptime
        guard let uptime = hidUptime ?? EventClock.uptime(for: event, received: now) else { return }
        let previous = lastPressure[source]
        let transition = previous?.stage != event.stage || uptime - (previous?.timestamp ?? 0) > 0.4
        lastPressure[source] = (event.stage, uptime)
        let behavior: DiscretePressureBehavior
        switch event.pressureBehavior.rawValue {
        case -1:
            behavior = .unknown
        case 0, 1, 2, 3, 5, 6:
            behavior = .primary
        default:
            behavior = .other
        }
        if transition {
            AppLogger.diagnostic("[Input] \(source) stage=\(event.stage) pressure=\(event.pressure) t=\(uptime) rawNS=\(event.timestamp) lagMs=\(String(format: "%.1f", (now - uptime) * 1000)) behavior=\(event.pressureBehavior.rawValue)")
        }
        if observesDiscretePressure {
            if event.stage >= 1, engine.hasActiveDiscretePressNativeZoomRule() {
                engine.ensureDiscretePressZoomCapture(at: uptime, cursorQuartzPoint: event.cgEvent?.location)
            }
            engine.observeDiscreteInput(.pressure(stage: event.stage, behavior: behavior), uptime: uptime, diagnose: transition)
        }
        handlePressure(stage: event.stage, pressure: event.pressure, uptime: uptime,
                       modifiers: CapturedModifiers(event.modifierFlags), location: event.cgEvent?.location)
    }

    private var pendingPressureClick: (fingers: Int, down: TimeInterval, fire: () -> Void)?
    private var latestPressureLevel: Float = 0
    private var lastPressureEventTime: TimeInterval = 0
    private(set) var isForceClickLatched = false
    private var lastDownSession: (generation: UInt64, start: TimeInterval)?
    var isPressureClickPending: Bool { pendingPressureClick != nil }

    func resetForceClickState() {
        isForceClickLatched = false
        resetPressureState()
    }

    func resetPressureState() {
        pendingPressureClick = nil
        latestPressureLevel = 0
        lastPressureEventTime = 0
    }

    func cancelPendingPressureClick(at time: TimeInterval = ProcessInfo.processInfo.systemUptime,
                                    generation: UInt64? = nil, start: TimeInterval? = nil) {
        if let generation, let start, let down = lastDownSession,
           generation != down.generation || start != down.start { return }
        if time >= (pendingPressureClick?.down ?? lastPressureEventTime) { resetPressureState() }
    }

    // Only the suppressing tap owns a mouse pair. Neither the hardware
    // callback nor the listen-only tap can tell whether macOS saw the down.
    func consumeLeftButton(down: Bool, number: Int64, at time: TimeInterval, location: CGPoint) -> Bool {
        if down {
            suppressedDownNumber = nil
            guard TouchTracker.glideActiveTouches >= 3 else { return false }
            TouchTracker.glideClickFingerCount = TouchTracker.glideActiveTouches
            guard handleClickDown(at: time, location: location) else { return false }
            suppressedDownNumber = number
        } else {
            guard suppressedDownNumber == number else { return false }
            suppressedDownNumber = nil
            releaseClick(at: time)
        }
        return true
    }

    private func releaseClick(at time: TimeInterval) {
        let session = TouchTracker.physicalSessionKey(at: time)
        DispatchQueue.main.async { [weak self] in
            self?.engine?.processClickRelease(at: time, sessionBridgeGeneration: session?.bridgeGeneration,
                                              sessionStartUptime: session?.sessionStartUptime)
        }
    }

    @discardableResult
    func handleClickDown(at time: TimeInterval = ProcessInfo.processInfo.systemUptime,
                         location: CGPoint? = nil) -> Bool {
        guard let engine, engine.isRunning else { return false }
        let count = TouchTracker.getThreeFingerCount()
        let peak = TouchTracker.getSessionPeakActiveTouches()
        guard TouchTracker.clickGestureMatchesFingerState(count: count, peak: peak) else { return false }
        let sample = TouchTracker.discreteFrame(at: time)?.frame
        guard engine.allowsLegacyPress(for: sample) else { return false }
        let ctx = TouchTracker.physicalSessionContext(at: time)
        // macOS three-finger drag also sends a left down. Decide ownership
        // before deduplication: the observation tap may have run first.
        engine.cancelHoldTimer()
        let modifiers = engine.captureModifiers()
        guard TouchTracker.areClickTouchesSimultaneous(),
              GestureRuleResolver.bestRule(fingers: count, direction: .click, modifiers: modifiers) != nil ||
              GestureRuleResolver.forceClickRule(fingers: count, cx: ctx?.cx ?? engine.currentCentroidX,
                  cy: ctx?.cy ?? engine.currentCentroidY, margin: Settings.shared.tuning.forceClickMargin,
                  modifiers: modifiers) != nil else { return false }
        let generation = sample?.bridgeGeneration ?? ctx?.bridgeGeneration
        let start = sample?.sessionStartUptime ?? ctx?.sessionStartUptime
        if let generation, let start {
            if lastDownSession?.generation == generation, lastDownSession?.start == start { return true }
            // Do not promote a missed release from A when pressure arrives for B.
            pendingPressureClick = nil
            lastDownSession = (generation, start)
        } else if time - lastClickTime <= clickCooldown { return true }
        lastClickTime = time
        let target: NativeZoomCapture = engine.hasActiveLegacyPressNativeZoomRule()
            ? WindowTargeting.shared.captureNativeZoomTargetAtPress(cursorQuartzPoint: location)
            : .resolveAtDispatch
        let fire: () -> Void = { [weak engine] in
            DispatchQueue.main.async {
                guard let engine, engine.allowsLegacyPress(for: sample),
                      generation == nil || generation == TouchTracker.currentBridgeGeneration() else { return }
                engine.processClick(fingerCount: count, downUptime: time, sessionBridgeGeneration: generation,
                                    sessionStartUptime: start, cx: ctx?.cx, cy: ctx?.cy, capturedZoom: target)
            }
        }
        if ClickPressure.shouldDeferClick(level: latestPressureLevel,
                                           threshold: Settings.shared.tuning.clickThreshold(fingers: count),
                                           secondsSincePressureEvent: time - lastPressureEventTime) {
            pendingPressureClick = (count, time, fire)
        } else {
            fire()
        }
        return true
    }

    func handlePressure(stage: Int, pressure: Float, uptime: TimeInterval = ProcessInfo.processInfo.systemUptime,
                        modifiers: CapturedModifiers = CapturedModifiers([]), location: CGPoint? = nil) {
        guard let engine, engine.isRunning else { return }
        let ctx = TouchTracker.physicalSessionContext(at: uptime)
        let count = ctx?.isClosed == true ? (ctx?.filteredCount ?? 0) : TouchTracker.getThreeFingerCount()
        guard count >= 3 else { return }
        let level = ClickPressure.level(stage: stage, pressure: pressure)
        let tuning = Settings.shared.tuning
        let threshold = tuning.forceThreshold(fingers: count)
        if ctx?.isClosed != true, uptime >= lastPressureEventTime {
            latestPressureLevel = level
            lastPressureEventTime = uptime
            if let pending = pendingPressureClick, uptime >= pending.down,
               ClickPressure.clickReached(level: level, threshold: tuning.clickThreshold(fingers: pending.fingers)) {
                pendingPressureClick = nil
                pending.fire()
            }
            if ClickPressure.forceRearmed(level: level, threshold: threshold) { isForceClickLatched = false }
            engine.updatePressureHaptic(level: level)
        }
        if ClickPressure.forceReached(level: level, threshold: threshold) {
            dispatchLegacyStage2(uptime: uptime, modifiers: modifiers, cursorQuartzPoint: location)
        }
    }

    /// Routes a stage-2+ pressure event to legacy 3+ finger Force Click dispatch.
    /// Deduplicates by originating physical session `(bridgeGeneration, sessionStartUptime)`
    /// so duplicate observers on the same press are suppressed without blocking a newer
    /// session B arriving within 400ms (#2).
    func dispatchLegacyStage2(uptime: TimeInterval,
                              receipt: TimeInterval = ProcessInfo.processInfo.systemUptime,
                              modifiers: CapturedModifiers = CapturedModifiers([]),
                              cursorQuartzPoint: CGPoint? = nil) {
        guard let engine, engine.isRunning else { return }
        let sample = TouchTracker.discreteFrame(at: uptime)?.frame
        guard engine.allowsLegacyPress(for: sample) else { return }
        let ctx = TouchTracker.physicalSessionContext(at: uptime)
        let sessionGen = sample?.bridgeGeneration ?? ctx?.bridgeGeneration
        let sessionStart = sample?.sessionStartUptime ?? ctx?.sessionStartUptime

        let count: Int
        if let ctx, ctx.isClosed, ctx.filteredCount >= 3 {
            // Delayed stage-2 event for an already-lifted session A: validate against
            // session A's own recorded contact count instead of a newer session B's count.
            guard ctx.filteredPeak >= ctx.filteredCount else { return }
            count = ctx.filteredCount
        } else {
            let liveCount = TouchTracker.getThreeFingerCount()
            let livePeak = TouchTracker.getSessionPeakActiveTouches()
            guard TouchTracker.clickGestureMatchesFingerState(count: liveCount, peak: livePeak) else { return }
            count = liveCount
        }

        if let g = sessionGen, let s = sessionStart, g != 0, s > 0 {
            guard !seenLegacyForceSessions.contains(where: { $0.gen == g && $0.start == s }) else { return }
            if seenLegacyForceSessions.count >= 8 { seenLegacyForceSessions.removeFirst() }
            seenLegacyForceSessions.append((gen: g, start: s))
        } else {
            guard !isForceClickLatched, receipt - lastForceClickTime > forceCooldown else { return }
            lastForceClickTime = receipt
        }

        if ctx?.isClosed != true { isForceClickLatched = true }
        let sampleCentroid: (Float, Float)? = {
            guard let contacts = sample?.contacts, !contacts.isEmpty else { return nil }
            let sx = contacts.reduce(Float(0)) { $0 + $1.x }
            let sy = contacts.reduce(Float(0)) { $0 + $1.y }
            return (sx / Float(contacts.count), sy / Float(contacts.count))
        }()
        let forceCX = ctx?.cx ?? sampleCentroid?.0
        let forceCY = ctx?.cy ?? sampleCentroid?.1
        let capturedZoom: NativeZoomCapture = {
            guard engine.hasActiveLegacyPressNativeZoomRule() else { return .resolveAtDispatch }
            if ctx?.isClosed == true {
                // Closed session without a stored press-onset capture must fail closed rather
                // than resolving against a newer focused window at dispatch (#3).
                return .captureFailed
            }
            return WindowTargeting.shared.captureNativeZoomTargetAtPress(cursorQuartzPoint: cursorQuartzPoint)
        }()
        DispatchQueue.main.async {
            if engine.allowsLegacyPress(for: sample) {
                engine.processForceClick(
                    fingerCount: count,
                    eventUptime: uptime,
                    sessionBridgeGeneration: sessionGen,
                    sessionStartUptime: sessionStart,
                    cx: forceCX,
                    cy: forceCY,
                    eventModifiers: modifiers,
                    capturedZoom: capturedZoom
                )
            }
        }
    }

    func removeMonitors() {
        interactionMonitors.forEach { NSEvent.removeMonitor($0) }
        interactionMonitors.removeAll()
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        workspaceObservers.removeAll()
        pressureMonitor = nil
        resetLegacyForceDedup()
        setDiscreteInputObservation(pressure: false, pressActions: false)
    }

    func checkHealth() {
        if let tap = suppressionTap {
            if !CFMachPortIsValid(tap) {
                teardownSuppressionTap(); setupSuppressionTap()
            } else if !CGEvent.tapIsEnabled(tap: tap) && suppressionEnabled {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
        }
        if let tap = clickObservationTap {
            if !CFMachPortIsValid(tap) {
                teardownClickObservationTap(); setupClickObservationTap()
            } else if !CGEvent.tapIsEnabled(tap: tap) {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
        }
        if clickObservationTap == nil { setupClickObservationTap() }
        if let tap = trackPointTap {
            if !CFMachPortIsValid(tap) {
                // Teardown clears the owner set, so carry it across the rebuild —
                // otherwise a live TrackPoint or edge scroll loses its claim and
                // the native pointer starts fighting the synthetic events again.
                let owners = pointerSuppressionOwners
                teardownTrackPointTap(); setupTrackPointTap()
                pointerSuppressionOwners = owners
                applyPointerSuppression(!owners.isEmpty)
            } else if !CGEvent.tapIsEnabled(tap: tap) && trackPointSuppressionEnabled {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
        } else if !pointerSuppressionOwners.isEmpty {
            // Creation may fail temporarily. Keep the current owner's claim.
            applyPointerSuppression(true)
        }
    }
}
