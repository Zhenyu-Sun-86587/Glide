import Cocoa
import CoreGraphics
import Darwin
import IOKit.pwr_mgt

@_silgen_name("_AXUIElementGetWindow")
func _AXUIElementGetWindow(_ element: AXUIElement, _ idOut: inout UInt32) -> AXError

// ─────────────────────────────────────────────
// MARK: - ActionExecutor
// ─────────────────────────────────────────────

final class WindowTargeting {

    static let shared = WindowTargeting()
    private init() {}

    // MARK: - Maximize / Restore frame memory

    private struct WindowKey: Hashable {
        let pid: pid_t; let identity: Int
    }

    private var savedFrames: [WindowKey: CGRect] = [:]

    /// Prunes savedFrames entries for PIDs that are no longer running.
    /// Only runs when the dict exceeds 20 entries to avoid background overhead.
    private func pruneOrphanedFrames() {
        guard savedFrames.count > 20 else { return }
        let running = Set(NSWorkspace.shared.runningApplications.map { $0.processIdentifier })
        savedFrames = savedFrames.filter { running.contains($0.key.pid) }
    }

    // MARK: - Minimize / Restore state

    private struct MinimizedWindowRecord {
        let window: AXUIElement
        let pid: pid_t
    }

    private struct MinimizeAllSession {
        /// Only windows that were visible *before* the gesture (we minimized them).
        var windows: [MinimizedWindowRecord]
        let frontmostPID: pid_t?
        /// PIDs that were already minimized before we ran — we leave those alone.
        let preMinimizedPIDs: Set<pid_t>
    }

    private var minimizeAllSession: MinimizeAllSession?
    /// Tracks in-flight async work so we can cancel a restore if minimize fires again.
    private var pendingRestoreWorkItems: [DispatchWorkItem] = []

    /// Tracks in-flight fullscreen transitions per window so rapid repeated toggles
    /// invert parity cleanly instead of re-sending the stale pre-animation state.
    private struct FullscreenTransition {
        let expectedState: Bool
        let expiresAt: TimeInterval
        var deferredWorkItem: DispatchWorkItem?
    }
    private var fullscreenTransitions: [WindowKey: FullscreenTransition] = [:]
    private var fullscreenRequestCounter: UInt64 = 0
    private let nativeZoomLock = NSLock()
    private let nativeZoomQueue = DispatchQueue(label: "com.glide.native-zoom", qos: .userInitiated)
    private var nativeZoomRequestCounter: UInt64 = 0
    private var liveNativeZoomReqID: UInt64 = 0
    private var pendingNativeZoomWorkItem: DispatchWorkItem?
    private var activeNativeZoomCompletion: (reqID: UInt64, handler: (NativeZoomResult) -> Void)?
    /// Offline self-test seams (`--test-discrete-gestures` only; nil in production).
    var testNativeZoomBackend: NativeZoomBackend?
    var testNativeZoomCaptureOverride: (() -> NativeZoomCapture)?
    var testNativeZoomLogObserver: ((String) -> Void)?
    var testAllowExperimentalAXZoomWindow: Bool = false

    // MARK: - App under cursor

    func quitAppAtCursor(_ location: NSPoint) {
        guard let pid = pidAtLocation(location) else { return }
        NSRunningApplication(processIdentifier: pid)?.terminate()
    }

    func forceQuitAtCursor() {
        guard let pid = pidAtLocation(NSEvent.mouseLocation) else { return }
        NSRunningApplication(processIdentifier: pid)?.forceTerminate()
        activateAnotherApp(excluding: pid)
    }

    func hideAppAtCursor(othersOnly: Bool = false) {
        guard let pid = pidAtLocation(NSEvent.mouseLocation) else { return }
        if othersOnly {
            NSRunningApplication(processIdentifier: pid)?.activate(options: .activateIgnoringOtherApps)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                KeyboardEmulator.shared.sendKey(0x04, [.maskCommand, .maskAlternate])
            }
        } else {
            NSRunningApplication(processIdentifier: pid)?.hide()
        }
    }

    private func activateAnotherApp(excluding pid: pid_t) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            NSWorkspace.shared.runningApplications
                .first { $0.activationPolicy == .regular
                      && $0.processIdentifier != pid
                      && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }?
                .activate(options: .activateIgnoringOtherApps)
        }
    }

    func openApp(path: String) {
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path),
                                           configuration: .init()) { _, _ in }
    }

    // MARK: - Window targeting

    private func targetWindow() -> AXUIElement? {
        switch Settings.shared.windowTargetingMode {
        case .focusedThenCursor: return focusedWindow() ?? windowAtCursor()
        case .cursorThenFocused: return windowAtCursor() ?? focusedWindow()
        }
    }

    func windowAtCursor(_ location: NSPoint? = nil) -> AXUIElement? {
        let cgPt = location.map { quartzPoint(from: $0) } ?? currentCursorQuartzPoint()
        let myPID = ProcessInfo.processInfo.processIdentifier

        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }

        for win in list {
            guard let bounds = win[kCGWindowBounds as String] as? [String: CGFloat],
                  let pid    = win[kCGWindowOwnerPID as String] as? pid_t,
                  let layer  = win[kCGWindowLayer as String] as? Int,
                  pid != myPID, layer == 0 else { continue }
            let rect = CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0,
                              width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0)
            guard rect.contains(cgPt) else { continue }
            let targetID = (win[kCGWindowNumber as String] as? NSNumber)
                .map { CGWindowID($0.uint32Value) }
                .flatMap { $0 > 0 ? $0 : nil }
            let appEl = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appEl, 0.12)
            var wRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &wRef) == .success,
                  let windows = wRef as? [AXUIElement] else { continue }
            if let matched = matchAXWindow(in: windows, targetID: targetID, expectedRect: rect) {
                return matched
            }
        }
        return nil
    }

    /// Strict cursor-to-AX window matching (#5):
    /// 1. Exact non-zero CGWindowID match always wins.
    /// 2. If any AX window exposes a non-zero CGWindowID and none match `targetID`,
    ///    never fall back to a sibling with a contradicting ID.
    /// 3. Only when AX windows expose no CGWindowIDs at all, require an unambiguous
    ///    single origin+size geometry match (never grabbing the first of overlapping siblings).
    private func matchAXWindow(in windows: [AXUIElement],
                               targetID: CGWindowID?,
                               expectedRect: CGRect) -> AXUIElement? {
        if let targetID, targetID > 0 {
            var anyExposedID = false
            for w in windows {
                AXUIElementSetMessagingTimeout(w, 0.12)
                if let id = cgWindowID(for: w) {
                    anyExposedID = true
                    if id == targetID { return w }
                }
            }
            if anyExposedID { return nil }
        }
        let exactBoundsMatches = windows.filter { w in
            guard let f = axFrame(w) else { return false }
            return abs(f.minX - expectedRect.minX) < 12 && abs(f.minY - expectedRect.minY) < 12
                && abs(f.width - expectedRect.width) < 16 && abs(f.height - expectedRect.height) < 16
        }
        if exactBoundsMatches.count == 1 { return exactBoundsMatches[0] }
        return nil
    }

    /// Captures the intended fullscreen target at press onset before a forwarded native click
    /// can shift focus. Honors `windowTargetingMode`, skipping Glide's own unsupported panels
    /// when a valid target exists via the secondary lookup.
    func captureFullscreenTarget() -> AXUIElement? {
        resolveFullscreenTarget().window
    }

    /// Lightweight press-onset target capture for Native Zoom (#1, #3, #4, #5).
    /// Uses WindowServer `CGWindowListCopyWindowInfo` + Quartz cursor coordinates with
    /// ZERO remote AX IPC so the input tap / main RunLoop never blocks on slow apps.
    func captureNativeZoomTargetAtPress(cursorQuartzPoint: CGPoint? = nil) -> NativeZoomCapture {
        if let override = testNativeZoomCaptureOverride {
            return override()
        }
        let cgPt = cursorQuartzPoint ?? currentCursorQuartzPoint()
        let myPID = ProcessInfo.processInfo.processIdentifier
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return .captureFailed }

        func findCursorWindow() -> NativeZoomTargetSnapshot? {
            for win in list {
                guard let bounds = win[kCGWindowBounds as String] as? [String: CGFloat],
                      let pid    = win[kCGWindowOwnerPID as String] as? pid_t,
                      let layer  = win[kCGWindowLayer as String] as? Int,
                      pid != myPID, layer == 0 else { continue }
                let rect = CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0,
                                  width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0)
                guard rect.contains(cgPt) else { continue }
                let wid = (win[kCGWindowNumber as String] as? NSNumber)
                    .map { CGWindowID($0.uint32Value) }
                    .flatMap { $0 > 0 ? $0 : nil }
                return NativeZoomTargetSnapshot(pid: pid, windowID: wid, expectedRect: rect)
            }
            return nil
        }

        func findFrontmostWindow() -> NativeZoomTargetSnapshot? {
            guard let frontPID, frontPID > 0 else { return nil }
            for win in list {
                guard let bounds = win[kCGWindowBounds as String] as? [String: CGFloat],
                      let pid    = win[kCGWindowOwnerPID as String] as? pid_t,
                      let layer  = win[kCGWindowLayer as String] as? Int,
                      pid == frontPID, layer == 0 else { continue }
                let rect = CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0,
                                  width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0)
                guard rect.width >= 40, rect.height >= 40 else { continue }
                let wid = (win[kCGWindowNumber as String] as? NSNumber)
                    .map { CGWindowID($0.uint32Value) }
                    .flatMap { $0 > 0 ? $0 : nil }
                return NativeZoomTargetSnapshot(pid: pid, windowID: wid, expectedRect: rect)
            }
            return nil
        }

        switch Settings.shared.windowTargetingMode {
        case .focusedThenCursor:
            if let snap = findFrontmostWindow() ?? findCursorWindow() {
                return .captured(snap)
            }
            return .captureFailed
        case .cursorThenFocused:
            if let snap = findCursorWindow() ?? findFrontmostWindow() {
                return .captured(snap)
            }
            return .captureFailed
        }
    }

    private func resolveFullscreenTarget(capturedTarget: AXUIElement? = nil) -> (window: AXUIElement?, source: String) {
        if let capturedTarget, isLiveAXWindow(capturedTarget) {
            return (capturedTarget, "captured")
        }
        let myPID = ProcessInfo.processInfo.processIdentifier
        let focused = focusedWindow()
        let underCursor = windowAtCursor()
        func isAcceptable(_ w: AXUIElement?) -> Bool {
            guard let w else { return false }
            var pid: pid_t = 0
            AXUIElementGetPid(w, &pid)
            if pid == myPID && !supportsFullscreen(w) { return false }
            return true
        }
        switch Settings.shared.windowTargetingMode {
        case .focusedThenCursor:
            if isAcceptable(focused) { return (focused, "focused") }
            if isAcceptable(underCursor) { return (underCursor, "cursor_fallback") }
            return (focused ?? underCursor, focused != nil ? "focused_unverified" : "none")
        case .cursorThenFocused:
            if isAcceptable(underCursor) { return (underCursor, "cursor") }
            if isAcceptable(focused) { return (focused, "focused_fallback") }
            return (underCursor ?? focused, underCursor != nil ? "cursor_unverified" : "none")
        }
    }

    private func isLiveAXWindow(_ window: AXUIElement) -> Bool {
        axRole(window) == (kAXWindowRole as String)
    }

    private func supportsFullscreen(_ window: AXUIElement) -> Bool {
        var settable: DarwinBoolean = false
        if AXUIElementIsAttributeSettable(window, "AXFullScreen" as CFString, &settable) == .success && settable.boolValue {
            return true
        }
        return fullscreenActionButton(on: window) != nil
    }

    private func fullscreenActionButton(on window: AXUIElement) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, "AXFullScreenButton" as CFString, &ref) == .success,
              let btn = axElement(from: ref) else { return nil }
        if axBool(btn, attribute: kAXEnabledAttribute as CFString) == false { return nil }
        var actionsRef: CFArray?
        guard AXUIElementCopyActionNames(btn, &actionsRef) == .success,
              let actions = actionsRef as? [String],
              actions.contains(kAXPressAction as String) else { return nil }
        return btn
    }

    private func pidAtLocation(_ loc: NSPoint) -> pid_t? {
        let cgPt  = quartzPoint(from: loc)
        let myPID = ProcessInfo.processInfo.processIdentifier
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        for win in list {
            guard let bounds = win[kCGWindowBounds as String] as? [String: CGFloat],
                  let pid    = win[kCGWindowOwnerPID as String] as? pid_t,
                  let layer  = win[kCGWindowLayer as String] as? Int,
                  pid != myPID, layer == 0 else { continue }
            let rect = CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0,
                              width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0)
            if rect.contains(cgPt) { return pid }
        }
        return nil
    }

    private func focusedWindow() -> AXUIElement? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &ref) == .success else { return nil }
        return axElement(from: ref)
    }

    // MARK: - Window state queries

    func isFrontmostWindowFullscreen() -> Bool {
        guard let w = focusedWindow() else { return false }
        return axBool(w, attribute: "AXFullScreen" as CFString) ?? false
    }

    func isFrontmostWindowMaximized() -> Bool {
        guard let w = focusedWindow() else { return false }
        return isWindowMaximized(w)
    }

    internal func isWindowMaximized(_ window: AXUIElement) -> Bool {
        guard let frame = axFrame(window), let screen = screen(for: window) else { return false }
        let visible   = axFrame(fromVisibleFrame: screen.visibleFrame)
        let tolerance: CGFloat = 16
        return abs(frame.minX - visible.minX) <= tolerance
            && abs(frame.minY - visible.minY) <= tolerance
            && abs(frame.width  - visible.width)  <= tolerance
            && abs(frame.height - visible.height) <= tolerance
    }

    // MARK: - Window operations

    func minimizeFocused() {
        guard let w = targetWindow() else { return }
        minimize(window: w)
    }

    private func minimize(window: AXUIElement) {
        let currentApp = NSWorkspace.shared.frontmostApplication
        guard setAXBool(window, attribute: kAXMinimizedAttribute as CFString, value: true) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            self.activateNextApp(excluding: currentApp)
        }
    }

    private func activateNextApp(excluding current: NSRunningApplication?) {
        let myPID = ProcessInfo.processInfo.processIdentifier
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular
            && $0.processIdentifier != myPID
            && $0.processIdentifier != (current?.processIdentifier ?? 0)
            && !$0.isHidden
        }
        let appWithVisible = apps.first { app in
            self.windows(for: app.processIdentifier).contains {
                self.axBool($0, attribute: kAXMinimizedAttribute as CFString) == false
            }
        }
        if let next = appWithVisible ?? apps.first {
            next.activate(options: .activateIgnoringOtherApps)
        } else {
            NSApp.deactivate()
        }
    }

    func minimizeAllApps() {
        // Cancel any in-flight restore work so minimize always wins.
        pendingRestoreWorkItems.forEach { $0.cancel() }
        pendingRestoreWorkItems = []

        let myPID    = ProcessInfo.processInfo.processIdentifier
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier

        // Snapshot which PIDs already had every window minimized — don't record those,
        // so we don't accidentally un-minimize them on restore.
        var preMinimizedPIDs = Set<pid_t>()
        for app in NSWorkspace.shared.runningApplications
            where app.activationPolicy == .regular && app.processIdentifier != myPID {
            let wins = windows(for: app.processIdentifier)
            if !wins.isEmpty && wins.allSatisfy({ axBool($0, attribute: kAXMinimizedAttribute as CFString) == true }) {
                preMinimizedPIDs.insert(app.processIdentifier)
            }
        }

        var backWindows:  [MinimizedWindowRecord] = []
        var frontWindows: [MinimizedWindowRecord] = []

        for app in NSWorkspace.shared.runningApplications
            where app.activationPolicy == .regular
               && app.processIdentifier != myPID
               && !preMinimizedPIDs.contains(app.processIdentifier) {
            for w in windows(for: app.processIdentifier) {
                guard shouldMinimizeWindow(w) else { continue }
                let record = MinimizedWindowRecord(window: w, pid: app.processIdentifier)
                if app.processIdentifier == frontPID {
                    frontWindows.append(record)
                } else {
                    backWindows.append(record)
                }
            }
        }

        // Send all minimize commands at once — macOS handles concurrent AX writes
        // fine and all windows animate simultaneously (like Show Desktop).
        let ordered = backWindows + frontWindows
        for record in ordered {
            setAXBool(record.window, attribute: kAXMinimizedAttribute as CFString, value: true)
        }

        if !ordered.isEmpty {
            minimizeAllSession = MinimizeAllSession(
                windows: ordered,
                frontmostPID: frontPID,
                preMinimizedPIDs: preMinimizedPIDs
            )
        }

        // After animations finish, surface the Finder / Desktop.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            NSWorkspace.shared.runningApplications
                .first { $0.bundleIdentifier == "com.apple.finder" }?
                .activate(options: .activateIgnoringOtherApps)
        }
    }

    func restoreMinimizedApps() {
        pruneStaleMinimizedWindows()
        guard let session = minimizeAllSession, !session.windows.isEmpty else { return }

        // Clear immediately so a rapid second gesture can start fresh.
        minimizeAllSession = nil

        // Cancel any previous in-flight restore (shouldn't normally happen, but be safe).
        pendingRestoreWorkItems.forEach { $0.cancel() }
        pendingRestoreWorkItems = []

        // Restore in reverse order (frontmost app's windows come back on top).
        let toRestore    = session.windows.reversed()
        let frontmostPID = session.frontmostPID

        for (idx, record) in toRestore.enumerated() {
            let item = DispatchWorkItem {
                _ = self.setAXBool(record.window, attribute: kAXMinimizedAttribute as CFString, value: false)
            }
            pendingRestoreWorkItems.append(item)
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(idx) * 0.04, execute: item)
        }

        // Activate the previously-frontmost app once all animations have settled.
        let totalDelay = Double(toRestore.count) * 0.04 + 0.12
        let activateItem = DispatchWorkItem {
            if let pid = frontmostPID,
               let app = NSRunningApplication(processIdentifier: pid),
               !app.isTerminated {
                app.activate(options: .activateIgnoringOtherApps)
            }
            // Clear work-item list when fully done.
            self.pendingRestoreWorkItems.removeAll()
        }
        pendingRestoreWorkItems.append(activateItem)
        DispatchQueue.main.asyncAfter(deadline: .now() + totalDelay, execute: activateItem)
    }

    /// Unminimizes every minimized window of the given app (app-switcher commit).
    func unminimizeWindows(of pid: pid_t) {
        for w in windows(for: pid) where axBool(w, attribute: kAXMinimizedAttribute as CFString) == true {
            setAXBool(w, attribute: kAXMinimizedAttribute as CFString, value: false)
        }
    }

    func maximize() {
        guard let w = targetWindow() else { return }
        pruneOrphanedFrames()
        if axBool(w, attribute: kAXMinimizedAttribute as CFString) == true {
            _ = setAXBool(w, attribute: kAXMinimizedAttribute as CFString, value: false)
        }
        if !isWindowMaximized(w), let frame = axFrame(w) {
            savedFrames[windowKey(for: w)] = frame
        }
        guard let screen = screen(for: w) else { return }
        setFrame(w, axFrame(fromVisibleFrame: screen.visibleFrame))
    }

    func restore() {
        guard let w = targetWindow() else { return }
        if axBool(w, attribute: kAXMinimizedAttribute as CFString) == true {
            _ = setAXBool(w, attribute: kAXMinimizedAttribute as CFString, value: false)
            return
        }
        if isWindowMaximized(w) {
            let key = windowKey(for: w)
            if let saved = savedFrames.removeValue(forKey: key) {
                setFrame(w, saved)
            } else if let fallback = defaultRestoredFrame(for: w) {
                setFrame(w, fallback)
            }
        } else {
            minimize(window: w)
        }
    }

    // MARK: - Native Window Zoom (Stage 4)

    /// Cancels any pending or in-flight deferred Native Zoom request (called on engine stop
    /// or when a newer Zoom request supersedes it), delivering `.cancelled` at most once (#8).
    func cancelPendingNativeZoom() {
        nativeZoomLock.lock()
        nativeZoomRequestCounter &+= 1
        liveNativeZoomReqID = 0
        let oldWork = pendingNativeZoomWorkItem
        let oldActive = activeNativeZoomCompletion
        pendingNativeZoomWorkItem = nil
        activeNativeZoomCompletion = nil
        nativeZoomLock.unlock()

        oldWork?.cancel()
        oldActive?.handler(.cancelled)
    }

    private func deliverNativeZoomCompletion(reqID: UInt64, result: NativeZoomResult) {
        nativeZoomLock.lock()
        if liveNativeZoomReqID == reqID {
            liveNativeZoomReqID = 0
        }
        if pendingNativeZoomWorkItem != nil && nativeZoomRequestCounter == reqID {
            pendingNativeZoomWorkItem = nil
        }
        let handler: ((NativeZoomResult) -> Void)?
        if let active = activeNativeZoomCompletion, active.reqID == reqID {
            handler = active.handler
            activeNativeZoomCompletion = nil
        } else {
            handler = nil
        }
        nativeZoomLock.unlock()
        handler?(result)
    }

    /// True only while `reqID` is still the current non-terminal request AND within its
    /// original 350 ms submission deadline — used to gate queued app-activation fallbacks (#4).
    private func isNativeZoomFocusStillAllowed(reqID: UInt64, deadline: TimeInterval) -> Bool {
        guard ProcessInfo.processInfo.systemUptime < deadline else { return false }
        nativeZoomLock.lock()
        defer { nativeZoomLock.unlock() }
        return nativeZoomRequestCounter == reqID && liveNativeZoomReqID == reqID
    }

    /// Single atomic ordering point between cancellation/superseding and committing to dispatch (#8).
    /// Either cancellation wins (delivering `.cancelled` once with 0 action presses) or dispatch
    /// wins (claiming completion ownership before executing the action, so `.cancelled` is never
    /// delivered alongside a press). Also enforces the single submission deadline (#4).
    private enum NativeZoomDispatchGate {
        case proceed(((NativeZoomResult) -> Void)?)
        case cancelled
        case timedOut
    }

    private func claimNativeZoomDispatch(reqID: UInt64, deadline: TimeInterval) -> NativeZoomDispatchGate {
        nativeZoomLock.lock()
        defer { nativeZoomLock.unlock() }
        guard nativeZoomRequestCounter == reqID else {
            return .cancelled
        }
        guard ProcessInfo.processInfo.systemUptime < deadline else {
            return .timedOut
        }
        if liveNativeZoomReqID == reqID {
            liveNativeZoomReqID = 0
        }
        let handler: ((NativeZoomResult) -> Void)?
        if let active = activeNativeZoomCompletion, active.reqID == reqID {
            handler = active.handler
            activeNativeZoomCompletion = nil
        } else {
            handler = nil
        }
        if pendingNativeZoomWorkItem != nil {
            pendingNativeZoomWorkItem = nil
        }
        return .proceed(handler)
    }

    /// Invokes macOS native Window Zoom on the resolved or press-captured target window.
    ///
    /// Hard invariants:
    /// - Supplied press-onset captures are strictly binding: if the captured window closed or
    ///   changed, returns `.targetChanged` and NEVER retargets another window (#1).
    /// - Single overall 350 ms submission deadline carried through every wait, focus, AX IPC,
    ///   and final dispatch; expiry always fails explicitly with `.cannotComplete` and never
    ///   reports `.performed` without acting (#4).
    /// - Re-verifies exact focused window (positive matching ID, no `AXMainWindow` fallback)
    ///   as the VERY LAST blocking AX read immediately before pressing `Window > Zoom`,
    ///   preserving AX read errors separately from verified identity mismatches (#2, #10).
    /// - Validates and retains the exact `AXZoomButton` handle across inspection and press,
    ///   rejecting replacement buttons and failing closed on unreadable AX capabilities (#6).
    /// - Cancellation and the decision to dispatch share a single atomic ordering point after
    ///   the final blocking read, delivering `.cancelled` at most once with 0 post-cancel presses (#8).
    @discardableResult
    func performNativeZoom(capture: NativeZoomCapture = .resolveAtDispatch,
                           completion: ((NativeZoomResult) -> Void)? = nil) -> NativeZoomResult {
        let submissionNow = ProcessInfo.processInfo.systemUptime
        let backend = testNativeZoomBackend ?? LiveNativeZoomAXBackend(targeting: self)
        // Single 350 ms overall submission deadline covering all AX IPC, deferred wait, focus,
        // rescan, and final dispatch (#4).
        let deadline = submissionNow + 0.35

        nativeZoomLock.lock()
        nativeZoomRequestCounter &+= 1
        let reqID = nativeZoomRequestCounter
        liveNativeZoomReqID = reqID
        let supersededWork = pendingNativeZoomWorkItem
        let supersededActive = activeNativeZoomCompletion
        pendingNativeZoomWorkItem = nil
        activeNativeZoomCompletion = completion.map { (reqID: reqID, handler: $0) }
        nativeZoomLock.unlock()

        supersededWork?.cancel()
        supersededActive?.handler(.cancelled)

        let mode = Settings.shared.windowTargetingMode
        let debugEnabled = Settings.shared.debugLoggingEnabled
        let allowExperimental = testAllowExperimentalAXZoomWindow

        // Fast synchronous guards before any remote IPC or queue hop.
        guard backend.isTrusted() else {
            let result: NativeZoomResult = .permissionDenied
            logNativeZoom(reqID: reqID, token: "none", source: "none", path: nil,
                          inspection: nil, result: result, rawAXError: nil, beforeFrame: nil)
            deliverNativeZoomCompletion(reqID: reqID, result: result)
            return result
        }

        if case .captureFailed = capture {
            let result: NativeZoomResult = .unsupported(.noTargetWindow)
            logNativeZoom(reqID: reqID, token: "none", source: "capture_failed", path: nil,
                          inspection: nil, result: result, rawAXError: nil, beforeFrame: nil)
            deliverNativeZoomCompletion(reqID: reqID, result: result)
            return result
        }

        // Capture cursor Quartz point on caller thread (instant CGEvent lookup) before hopping off-main.
        let cursorPoint: CGPoint? = {
            if case .resolveAtDispatch = capture {
                return backend.currentCursorQuartzPoint()
            }
            return nil
        }()

        // In production, run remote AX work off the main input RunLoop (#4);
        // injected offline test backends run synchronously for deterministic replay.
        if testNativeZoomBackend != nil {
            return runNativeZoomWorker(
                reqID: reqID,
                capture: capture,
                mode: mode,
                cursorPoint: cursorPoint,
                backend: backend,
                deadline: deadline,
                allowExperimental: allowExperimental,
                debugEnabled: debugEnabled
            )
        } else {
            nativeZoomQueue.async { [weak self] in
                guard let self else { return }
                _ = self.runNativeZoomWorker(
                    reqID: reqID,
                    capture: capture,
                    mode: mode,
                    cursorPoint: cursorPoint,
                    backend: backend,
                    deadline: deadline,
                    allowExperimental: allowExperimental,
                    debugEnabled: debugEnabled
                )
            }
            return .dispatchedAsync
        }
    }

    private func isCurrentNativeZoomRequest(_ reqID: UInt64) -> Bool {
        nativeZoomLock.lock()
        defer { nativeZoomLock.unlock() }
        return nativeZoomRequestCounter == reqID
    }

    private func runNativeZoomWorker(reqID: UInt64,
                                     capture: NativeZoomCapture,
                                     mode: WindowTargetingMode,
                                     cursorPoint: CGPoint?,
                                     backend: NativeZoomBackend,
                                     deadline: TimeInterval,
                                     allowExperimental: Bool,
                                     debugEnabled: Bool) -> NativeZoomResult {
        guard isCurrentNativeZoomRequest(reqID) else {
            deliverNativeZoomCompletion(reqID: reqID, result: .cancelled)
            return .cancelled
        }

        let resolution = backend.resolveTarget(capture: capture, mode: mode, cursorPoint: cursorPoint, deadline: deadline)
        let target: NativeZoomResolvedWindow
        let source: String
        switch resolution {
        case .resolved(let resolvedWindow, let src):
            target = resolvedWindow
            source = src
        case .failed(let failResult, let rawErr, let src):
            logNativeZoom(reqID: reqID, token: "none", source: src, path: nil,
                          inspection: nil, result: failResult, rawAXError: rawErr, beforeFrame: nil)
            deliverNativeZoomCompletion(reqID: reqID, result: failResult)
            return failResult
        }

        let beforeFrame = debugEnabled ? backend.readFrame(of: target, deadline: deadline) : nil

        // Step 1: Window-level & Zoom-button inspection (NO menu bar walk yet — lazy & bounded #4).
        let coreCtx = backend.inspectWindowCore(target, deadline: deadline)
        let core = coreCtx.inspection
        let directPlan = NativeZoomPlanner.planDirect(from: core, allowExperimentalAXZoomWindow: allowExperimental)

        switch directPlan {
        case .fail(let result, let rawErr):
            logNativeZoom(reqID: reqID, token: target.logToken, source: source, path: nil,
                          inspection: core, result: result, rawAXError: rawErr, beforeFrame: beforeFrame)
            deliverNativeZoomCompletion(reqID: reqID, result: result)
            return result

        case .execute(let path):
            switch claimNativeZoomDispatch(reqID: reqID, deadline: deadline) {
            case .cancelled:
                deliverNativeZoomCompletion(reqID: reqID, result: .cancelled)
                return .cancelled
            case .timedOut:
                let err = AXError.cannotComplete.rawValue
                let r: NativeZoomResult = .cannotComplete(path, axError: err)
                logNativeZoom(reqID: reqID, token: target.logToken, source: source, path: path,
                              inspection: core, result: r, rawAXError: err, beforeFrame: beforeFrame)
                deliverNativeZoomCompletion(reqID: reqID, result: r)
                return r
            case .proceed(let claimedHandler):
                let outcome = backend.performWindowBoundAction(
                    path: path,
                    validatedButtonHandle: coreCtx.zoomButtonHandle,
                    on: target,
                    deadline: deadline
                )
                logNativeZoom(reqID: reqID, token: target.logToken, source: source, path: path,
                              inspection: core, result: outcome.result, rawAXError: outcome.rawAXError, beforeFrame: beforeFrame)
                if debugEnabled, case .performed = outcome.result {
                    schedulePostZoomObservation(reqID: reqID, target: target, backend: backend)
                }
                claimedHandler?(outcome.result)
                return outcome.result
            }

        case .needsMenuPath:
            break
        }

        // Step 2: Menu path — distinguish an already-focused target losing focus mid-scan
        // (abort with .targetChanged, never steal focus back!) from an intentional background
        // cursor target, and ALWAYS run strict focus verification as the VERY LAST blocking read
        // immediately before the atomic dispatch gate (#2, #7, #8, #10).
        let preScanFocus = backend.verifyTargetStrictlyFocused(target, deadline: deadline)
        guard isCurrentNativeZoomRequest(reqID) else {
            deliverNativeZoomCompletion(reqID: reqID, result: .cancelled)
            return .cancelled
        }
        if case .failed(let axErr) = preScanFocus {
            let r = NativeZoomPlanner.mapFocusReadError(axErr, path: .axWindowMenu)
            logNativeZoom(reqID: reqID, token: target.logToken, source: source, path: .axWindowMenu,
                          inspection: core, result: r, rawAXError: axErr, beforeFrame: beforeFrame)
            deliverNativeZoomCompletion(reqID: reqID, result: r)
            return r
        }
        let wasAlreadyFocused = (preScanFocus == .confirmedFocused)

        let menuScan = backend.inspectWindowZoomMenu(for: target, deadline: deadline)
        guard isCurrentNativeZoomRequest(reqID) else {
            deliverNativeZoomCompletion(reqID: reqID, result: .cancelled)
            return .cancelled
        }
        guard ProcessInfo.processInfo.systemUptime < deadline else {
            let err = AXError.cannotComplete.rawValue
            let r: NativeZoomResult = .cannotComplete(.axWindowMenu, axError: err)
            logNativeZoom(reqID: reqID, token: target.logToken, source: source, path: .axWindowMenu,
                          inspection: core, result: r, rawAXError: err, beforeFrame: beforeFrame)
            deliverNativeZoomCompletion(reqID: reqID, result: r)
            return r
        }

        // Final blocking read before planning & atomic dispatch commit (#2, #8, #10).
        let postScanFocus = backend.verifyTargetStrictlyFocused(target, deadline: deadline)
        guard isCurrentNativeZoomRequest(reqID) else {
            deliverNativeZoomCompletion(reqID: reqID, result: .cancelled)
            return .cancelled
        }
        switch postScanFocus {
        case .failed(let axErr):
            let r = NativeZoomPlanner.mapFocusReadError(axErr, path: .axWindowMenu)
            logNativeZoom(reqID: reqID, token: target.logToken, source: source, path: .axWindowMenu,
                          inspection: core, result: r, rawAXError: axErr, beforeFrame: beforeFrame)
            deliverNativeZoomCompletion(reqID: reqID, result: r)
            return r
        case .notFocused where wasAlreadyFocused:
            let r: NativeZoomResult = .targetChanged
            logNativeZoom(reqID: reqID, token: target.logToken, source: source, path: .axWindowMenu,
                          inspection: core, result: r, rawAXError: nil, beforeFrame: beforeFrame)
            deliverNativeZoomCompletion(reqID: reqID, result: r)
            return r
        case .confirmedFocused, .notFocused:
            break
        }

        let stillFocusedAfterScan = (postScanFocus == .confirmedFocused)
        let menuPlan = NativeZoomPlanner.planMenu(
            core: core,
            menuSelection: menuScan.selection,
            isTargetStrictlyFocused: stillFocusedAfterScan,
            isTargetAppFrontmost: menuScan.isAppFrontmost
        )

        switch menuPlan {
        case .fail(let result, let rawErr):
            logNativeZoom(reqID: reqID, token: target.logToken, source: source, path: nil,
                          inspection: core, result: result, rawAXError: rawErr, beforeFrame: beforeFrame)
            deliverNativeZoomCompletion(reqID: reqID, result: result)
            return result

        case .execute(let path):
            // Single atomic ordering point immediately after the final blocking read (`postScanFocus`)
            // with zero blocking reads in between (#2, #4, #8).
            switch claimNativeZoomDispatch(reqID: reqID, deadline: deadline) {
            case .cancelled:
                deliverNativeZoomCompletion(reqID: reqID, result: .cancelled)
                return .cancelled
            case .timedOut:
                let err = AXError.cannotComplete.rawValue
                let r: NativeZoomResult = .cannotComplete(path, axError: err)
                logNativeZoom(reqID: reqID, token: target.logToken, source: source, path: path,
                              inspection: core, result: r, rawAXError: err, beforeFrame: beforeFrame)
                deliverNativeZoomCompletion(reqID: reqID, result: r)
                return r
            case .proceed(let claimedHandler):
                let outcome = backend.performMenuZoomAction(menuScan.itemHandle, on: target, deadline: deadline)
                logNativeZoom(reqID: reqID, token: target.logToken, source: source, path: path,
                              inspection: core, result: outcome.result, rawAXError: outcome.rawAXError, beforeFrame: beforeFrame)
                if debugEnabled, case .performed = outcome.result {
                    schedulePostZoomObservation(reqID: reqID, target: target, backend: backend)
                }
                claimedHandler?(outcome.result)
                return outcome.result
            }

        case .focusThenExecuteMenu:
            guard isCurrentNativeZoomRequest(reqID) else {
                deliverNativeZoomCompletion(reqID: reqID, result: .cancelled)
                return .cancelled
            }
            let delay = max(0, backend.deferredFocusDelay)
            // Enforce the SAME original 350 ms submission deadline across focus wait + rescan + dispatch (#4).
            guard ProcessInfo.processInfo.systemUptime + delay < deadline else {
                let err = AXError.cannotComplete.rawValue
                let r: NativeZoomResult = .cannotComplete(.axWindowMenu, axError: err)
                logNativeZoom(reqID: reqID, token: target.logToken, source: source, path: .axWindowMenu,
                              inspection: core, result: r, rawAXError: err, beforeFrame: beforeFrame)
                deliverNativeZoomCompletion(reqID: reqID, result: r)
                return r
            }
            backend.focusTargetWindow(target, shouldContinue: { [weak self] in
                self?.isNativeZoomFocusStillAllowed(reqID: reqID, deadline: deadline) == true
            })
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.isCurrentNativeZoomRequest(reqID) else { return }
                _ = self.completeDeferredMenuZoom(
                    target: target,
                    source: "\(source)+focused",
                    reqID: reqID,
                    backend: backend,
                    deadline: deadline,
                    beforeFrame: beforeFrame,
                    debugEnabled: debugEnabled
                )
            }
            nativeZoomLock.lock()
            guard nativeZoomRequestCounter == reqID else {
                nativeZoomLock.unlock()
                deliverNativeZoomCompletion(reqID: reqID, result: .cancelled)
                return .cancelled
            }
            pendingNativeZoomWorkItem = work
            nativeZoomLock.unlock()

            if delay <= 0 {
                work.perform()
            } else {
                nativeZoomQueue.asyncAfter(deadline: .now() + delay, execute: work)
            }
            return .deferredFocusVerification
        }
    }

    private func completeDeferredMenuZoom(target: NativeZoomResolvedWindow,
                                          source: String,
                                          reqID: UInt64,
                                          backend: NativeZoomBackend,
                                          deadline: TimeInterval,
                                          beforeFrame: CGRect?,
                                          debugEnabled: Bool) -> NativeZoomResult {
        guard isCurrentNativeZoomRequest(reqID) else {
            deliverNativeZoomCompletion(reqID: reqID, result: .cancelled)
            return .cancelled
        }
        guard ProcessInfo.processInfo.systemUptime < deadline else {
            let err = AXError.cannotComplete.rawValue
            let r: NativeZoomResult = .cannotComplete(.axWindowMenu, axError: err)
            logNativeZoom(reqID: reqID, token: target.logToken, source: source, path: .axWindowMenu,
                          inspection: nil, result: r, rawAXError: err, beforeFrame: beforeFrame)
            deliverNativeZoomCompletion(reqID: reqID, result: r)
            return r
        }
        guard backend.isTrusted() else {
            let r: NativeZoomResult = .permissionDenied
            logNativeZoom(reqID: reqID, token: target.logToken, source: source, path: .axWindowMenu,
                          inspection: nil, result: r, rawAXError: nil, beforeFrame: beforeFrame)
            deliverNativeZoomCompletion(reqID: reqID, result: r)
            return r
        }
        guard backend.verifyTargetStillExists(target, deadline: deadline) else {
            let timedOut = ProcessInfo.processInfo.systemUptime >= deadline
            let rawErr: Int32? = timedOut ? AXError.cannotComplete.rawValue : nil
            let r: NativeZoomResult = timedOut ? .cannotComplete(.axWindowMenu, axError: AXError.cannotComplete.rawValue) : .targetChanged
            logNativeZoom(reqID: reqID, token: target.logToken, source: source, path: .axWindowMenu,
                          inspection: nil, result: r, rawAXError: rawErr, beforeFrame: beforeFrame)
            deliverNativeZoomCompletion(reqID: reqID, result: r)
            return r
        }
        let core = backend.inspectWindowCore(target, deadline: deadline).inspection
        if case .fail(let failResult, let rawErr) = NativeZoomPlanner.validateCoreState(core) {
            logNativeZoom(reqID: reqID, token: target.logToken, source: source, path: .axWindowMenu,
                          inspection: core, result: failResult, rawAXError: rawErr, beforeFrame: beforeFrame)
            deliverNativeZoomCompletion(reqID: reqID, result: failResult)
            return failResult
        }
        guard isCurrentNativeZoomRequest(reqID) else {
            deliverNativeZoomCompletion(reqID: reqID, result: .cancelled)
            return .cancelled
        }
        guard ProcessInfo.processInfo.systemUptime < deadline else {
            let err = AXError.cannotComplete.rawValue
            let r: NativeZoomResult = .cannotComplete(.axWindowMenu, axError: err)
            logNativeZoom(reqID: reqID, token: target.logToken, source: source, path: .axWindowMenu,
                          inspection: core, result: r, rawAXError: err, beforeFrame: beforeFrame)
            deliverNativeZoomCompletion(reqID: reqID, result: r)
            return r
        }

        // Scan menu FIRST, check cancellation & deadline, then run strict focus verification
        // as the final blocking read before the single atomic dispatch gate (#2, #4, #8, #10).
        let menuScan = backend.inspectWindowZoomMenu(for: target, deadline: deadline)
        guard isCurrentNativeZoomRequest(reqID) else {
            deliverNativeZoomCompletion(reqID: reqID, result: .cancelled)
            return .cancelled
        }
        guard ProcessInfo.processInfo.systemUptime < deadline else {
            let err = AXError.cannotComplete.rawValue
            let r: NativeZoomResult = .cannotComplete(.axWindowMenu, axError: err)
            logNativeZoom(reqID: reqID, token: target.logToken, source: source, path: .axWindowMenu,
                          inspection: core, result: r, rawAXError: err, beforeFrame: beforeFrame)
            deliverNativeZoomCompletion(reqID: reqID, result: r)
            return r
        }
        guard case .enabled = menuScan.selection else {
            let (r, rawErr): (NativeZoomResult, Int32?) = {
                switch menuScan.selection {
                case .ambiguous:       return (.unsupported(.ambiguousMenu), nil)
                case .failed(let err): return (NativeZoomPlanner.mapInspectionError(err), err)
                default:               return (.unsupported(.noSupportedPath), nil)
                }
            }()
            logNativeZoom(reqID: reqID, token: target.logToken, source: source, path: .axWindowMenu,
                          inspection: core, result: r, rawAXError: rawErr, beforeFrame: beforeFrame)
            deliverNativeZoomCompletion(reqID: reqID, result: r)
            return r
        }

        let focusCheck = backend.verifyTargetStrictlyFocused(target, deadline: deadline)
        guard isCurrentNativeZoomRequest(reqID) else {
            deliverNativeZoomCompletion(reqID: reqID, result: .cancelled)
            return .cancelled
        }
        switch focusCheck {
        case .confirmedFocused:
            break
        case .notFocused:
            let r: NativeZoomResult = .targetChanged
            logNativeZoom(reqID: reqID, token: target.logToken, source: source, path: .axWindowMenu,
                          inspection: core, result: r, rawAXError: nil, beforeFrame: beforeFrame)
            deliverNativeZoomCompletion(reqID: reqID, result: r)
            return r
        case .failed(let axErr):
            let r = NativeZoomPlanner.mapFocusReadError(axErr, path: .axWindowMenu)
            logNativeZoom(reqID: reqID, token: target.logToken, source: source, path: .axWindowMenu,
                          inspection: core, result: r, rawAXError: axErr, beforeFrame: beforeFrame)
            deliverNativeZoomCompletion(reqID: reqID, result: r)
            return r
        }

        switch claimNativeZoomDispatch(reqID: reqID, deadline: deadline) {
        case .cancelled:
            deliverNativeZoomCompletion(reqID: reqID, result: .cancelled)
            return .cancelled
        case .timedOut:
            let err = AXError.cannotComplete.rawValue
            let r: NativeZoomResult = .cannotComplete(.axWindowMenu, axError: err)
            logNativeZoom(reqID: reqID, token: target.logToken, source: source, path: .axWindowMenu,
                          inspection: core, result: r, rawAXError: err, beforeFrame: beforeFrame)
            deliverNativeZoomCompletion(reqID: reqID, result: r)
            return r
        case .proceed(let claimedHandler):
            let outcome = backend.performMenuZoomAction(menuScan.itemHandle, on: target, deadline: deadline)
            logNativeZoom(reqID: reqID, token: target.logToken, source: source, path: .axWindowMenu,
                          inspection: core, result: outcome.result, rawAXError: outcome.rawAXError, beforeFrame: beforeFrame)
            if debugEnabled, case .performed = outcome.result {
                schedulePostZoomObservation(reqID: reqID, target: target, backend: backend)
            }
            claimedHandler?(outcome.result)
            return outcome.result
        }
    }

    private func schedulePostZoomObservation(reqID: UInt64,
                                             target: NativeZoomResolvedWindow,
                                             backend: NativeZoomBackend) {
        guard testNativeZoomBackend == nil else { return }
        nativeZoomQueue.asyncAfter(deadline: .now() + 0.35) {
            let obsDeadline = ProcessInfo.processInfo.systemUptime + 0.20
            let afterFrame = backend.readFrame(of: target, deadline: obsDeadline)
            let afterFS = backend.readFullscreenState(of: target, deadline: obsDeadline)
            let frameDesc = afterFrame.map {
                String(format: "%.0f,%.0f %.0fx%.0f", $0.minX, $0.minY, $0.width, $0.height)
            } ?? "n/a"
            AppLogger.diagnostic("[Window] nativeZoom req=#\(reqID) win=\(target.logToken) observed after=[\(frameDesc)] fs=\(afterFS)")
        }
    }

    private func logNativeZoom(reqID: UInt64,
                               token: String,
                               source: String,
                               path: NativeZoomPath?,
                               inspection: NativeZoomCoreInspection?,
                               result: NativeZoomResult,
                               rawAXError: Int32?,
                               beforeFrame: CGRect?) {
        let debugEnabled = Settings.shared.debugLoggingEnabled
        let observer = testNativeZoomLogObserver
        guard debugEnabled || observer != nil else { return }
        let pathDesc = path?.rawValue ?? "none"
        let axErrDesc: String = {
            if let rawAXError { return "\(rawAXError)" }
            if case .cannotComplete(_, let e) = result { return "\(e)" }
            return "n/a"
        }()
        let zbDesc: String = {
            guard let zbRead = inspection?.zoomButton else { return "none" }
            switch zbRead {
            case .absent: return "absent"
            case .failed(let e): return "err(\(e))"
            case .present(let zb): return "sub=\(zb.subrole ?? "nil")/en=\(zb.enabled)/fsId=\(zb.fullscreenIdentity)"
            }
        }()
        let fsDesc = inspection.map { "\($0.isFullscreen)" } ?? "n/a"
        let frameDesc = beforeFrame.map {
            String(format: "%.0f,%.0f %.0fx%.0f", $0.minX, $0.minY, $0.width, $0.height)
        } ?? "n/a"
        let line = "[Window] nativeZoom req=#\(reqID) win=\(token) src=\(source) path=\(pathDesc) result=\(result) axErr=\(axErrDesc) zb=[\(zbDesc)] before=[\(frameDesc)] fs=\(fsDesc)"
        if debugEnabled {
            AppLogger.diagnostic(line)
        }
        observer?(line)
    }

    func closeWindow() {
        guard let w = targetWindow() else { return }
        var ref: CFTypeRef?
        if AXUIElementCopyAttributeValue(w, kAXCloseButtonAttribute as CFString, &ref) == .success,
           let btn = axElement(from: ref) {
            AXUIElementPerformAction(btn, kAXPressAction as CFString)
        }
    }

    func setFullscreen(_ targetState: Bool?, capturedTarget: AXUIElement? = nil) {
        fullscreenRequestCounter &+= 1
        let reqID = fullscreenRequestCounter
        let resolved = resolveFullscreenTarget(capturedTarget: capturedTarget)
        guard let w = resolved.window else {
            AppLogger.diagnostic("[Window] fullscreen req=#\(reqID) skipped: no target window (mode=\(Settings.shared.windowTargetingMode.rawValue))")
            return
        }
        let key = windowKey(for: w)
        let now = ProcessInfo.processInfo.systemUptime
        fullscreenTransitions = fullscreenTransitions.filter { $0.value.expiresAt > now }

        if var inFlight = fullscreenTransitions[key], now < inFlight.expiresAt {
            let next = targetState ?? !inFlight.expectedState
            inFlight.deferredWorkItem?.cancel()
            let delay = min(0.65, max(0.25, inFlight.expiresAt - now + 0.05))
            let work = DispatchWorkItem { [weak self] in
                self?.fullscreenTransitions.removeValue(forKey: key)
                self?.applyFullscreen(window: w, key: key, targetState: next, source: "\(resolved.source)+queued", reqID: reqID)
            }
            inFlight.deferredWorkItem = work
            fullscreenTransitions[key] = FullscreenTransition(expectedState: next, expiresAt: now + delay + 0.9, deferredWorkItem: work)
            AppLogger.diagnostic("[Window] fullscreen req=#\(reqID) queued during transition target=\(next) delayMs=\(Int(delay * 1000))")
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
            return
        }

        applyFullscreen(window: w, key: key, targetState: targetState, source: resolved.source, reqID: reqID)
    }

    private func applyFullscreen(window w: AXUIElement, key: WindowKey, targetState: Bool?, source: String, reqID: UInt64) {
        if axBool(w, attribute: kAXMinimizedAttribute as CFString) == true {
            _ = setAXBool(w, attribute: kAXMinimizedAttribute as CFString, value: false)
        }
        var rawRef: CFTypeRef?
        let readErr = AXUIElementCopyAttributeValue(w, "AXFullScreen" as CFString, &rawRef)
        let knownState: Bool? = (readErr == .success) ? (rawRef as? Bool) : nil

        let desiredState: Bool?
        if let targetState {
            if let knownState, knownState == targetState {
                AppLogger.diagnostic("[Window] fullscreen req=#\(reqID) noop src=\(source) already=\(knownState)")
                return
            }
            desiredState = targetState
        } else {
            desiredState = knownState.map { !$0 }
        }

        var settable: DarwinBoolean = false
        let settableErr = AXUIElementIsAttributeSettable(w, "AXFullScreen" as CFString, &settable)
        var writeErr: AXError = .attributeUnsupported
        var usedFallback = false
        var succeeded = false

        if let next = desiredState, settableErr == .success, settable.boolValue {
            writeErr = AXUIElementSetAttributeValue(w, "AXFullScreen" as CFString, next as CFTypeRef)
            succeeded = (writeErr == .success)
        }

        if !succeeded {
            // Fall back to pressing an enabled AXFullScreenButton when AXFullScreen is unsupported
            // or non-settable. Explicit enter/exit requires a known opposite state to avoid inverting.
            let allowButtonToggle = (targetState == nil) || (knownState != nil && knownState != targetState)
            if allowButtonToggle, let btn = fullscreenActionButton(on: w) {
                let pressErr = AXUIElementPerformAction(btn, kAXPressAction as CFString)
                usedFallback = true
                writeErr = pressErr
                succeeded = (pressErr == .success)
            }
        }

        let expectedNext = desiredState ?? true
        if succeeded {
            let now = ProcessInfo.processInfo.systemUptime
            fullscreenTransitions[key] = FullscreenTransition(expectedState: expectedNext, expiresAt: now + 0.95, deferredWorkItem: nil)
        }

        if Settings.shared.debugLoggingEnabled {
            let token = String(format: "%04x", abs(key.identity) & 0xFFFF)
            let initialDesc = knownState.map { $0 ? "true" : "false" } ?? "unknown(\(readErr.rawValue))"
            let reqDesc = desiredState.map { $0 ? "true" : "false" } ?? "toggle"
            AppLogger.diagnostic("[Window] fullscreen req=#\(reqID) win=\(token) src=\(source) initial=\(initialDesc) req=\(reqDesc) settable=\(settable.boolValue) axErr=\(writeErr.rawValue) fallbackBtn=\(usedFallback) ok=\(succeeded)")
            if succeeded {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                    guard self != nil else { return }
                    var verifyRef: CFTypeRef?
                    let vErr = AXUIElementCopyAttributeValue(w, "AXFullScreen" as CFString, &verifyRef)
                    let observed = (vErr == .success) ? ((verifyRef as? Bool).map { $0 ? "true" : "false" } ?? "nil") : "err(\(vErr.rawValue))"
                    AppLogger.diagnostic("[Window] fullscreen req=#\(reqID) win=\(token) verified=\(observed)")
                }
            }
        }
    }

    // MARK: - Snapping

    func snap(_ fraction: CGRect) {
        guard let w = targetWindow() else { return }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let mainH = globalScreenMaxY()
        let vf    = screen.visibleFrame
        let x  = vf.minX + vf.width  * fraction.minX
        let y  = vf.minY + vf.height * fraction.minY
        let sw = vf.width  * fraction.width
        let sh = vf.height * fraction.height
        setFrame(w, CGRect(x: x, y: mainH - (y + sh), width: sw, height: sh))
    }

    func centerWindow() {
        guard let w = targetWindow(), let f = axFrame(w) else { return }
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let mainH = globalScreenMaxY()
        let vf    = screen.visibleFrame
        let cx    = vf.minX + (vf.width  - f.width)  / 2
        let cy    = vf.minY + (vf.height - f.height) / 2
        var pos   = CGPoint(x: cx, y: mainH - cy - f.height)
        if let pr = AXValueCreate(.cgPoint, &pos) {
            AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, pr)
        }
    }

    func moveToNextDisplay() {
        guard let w = targetWindow(), NSScreen.screens.count > 1, let f = axFrame(w) else { return }
        let mainH     = globalScreenMaxY()
        let cocoaY    = mainH - f.minY - f.height
        let winCentre = CGPoint(x: f.midX, y: cocoaY + f.height / 2)
        let screens   = NSScreen.screens
        guard let curIdx = screens.firstIndex(where: { $0.frame.contains(winCentre) }) else { return }
        let cur  = screens[curIdx]
        let next = screens[(curIdx + 1) % screens.count]
        let relX = (f.minX - cur.frame.minX) / cur.frame.width
        let relY = (cocoaY - cur.frame.minY) / cur.frame.height
        let nx   = next.frame.minX + relX * next.frame.width
        let ny   = next.frame.minY + relY * next.frame.height
        var pos  = CGPoint(x: nx, y: mainH - ny - f.height)
        if let pr = AXValueCreate(.cgPoint, &pos) {
            AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, pr)
        }
    }

    // MARK: - App switching

    func activateAdjacentApp(forward: Bool) {
        // MRU order (same as the switcher) — raw runningApplications is launch order
        // and shifts as apps come and go, making "next app" unpredictable.
        let apps = AppSwitcherState.shared.getOrderedApps()
        guard apps.count > 1, let cur = NSWorkspace.shared.frontmostApplication,
              let idx = apps.firstIndex(where: { $0.processIdentifier == cur.processIdentifier }) else { return }
        let next = forward
            ? apps[(idx + 1) % apps.count]
            : apps[(idx + apps.count - 1) % apps.count]
            
        if let window = windows(for: next.processIdentifier).first {
            focus(window: window)
        } else {
            next.activate(options: .activateIgnoringOtherApps)
        }
    }

    func focus(window: AXUIElement) {
        var pid: pid_t = 0
        AXUIElementGetPid(window, &pid)
        guard pid > 0 else { return }

        var windowID: UInt32 = 0
        if _AXUIElementGetWindow(window, &windowID) == .success && windowID > 0 {
            if GLDWFocusWindow(pid, windowID) {
                return
            }
        }
        
        // Fallback if C-bridge fails or private API is unavailable
        if let app = NSRunningApplication(processIdentifier: pid) {
            app.activate(options: .activateIgnoringOtherApps)
            AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        }
    }

    // MARK: - AX helpers

    private func axFrame(_ w: AXUIElement) -> CGRect? {
        var pr: CFTypeRef?, sr: CFTypeRef?
        AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &pr)
        AXUIElementCopyAttributeValue(w, kAXSizeAttribute     as CFString, &sr)
        guard let pv = axValue(from: pr), let sv = axValue(from: sr) else { return nil }
        var pos = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(pv, .cgPoint, &pos), AXValueGetValue(sv, .cgSize, &size) else { return nil }
        return CGRect(origin: pos, size: size)
    }

    private func setFrame(_ w: AXUIElement, _ frame: CGRect) {
        var pos  = frame.origin; var size = frame.size
        if let pr = AXValueCreate(.cgPoint, &pos)  { AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, pr) }
        if let sr = AXValueCreate(.cgSize,  &size) { AXUIElementSetAttributeValue(w, kAXSizeAttribute     as CFString, sr) }
    }

    private func axBool(_ e: AXUIElement, attribute: CFString) -> Bool? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attribute, &ref) == .success else { return nil }
        return ref as? Bool
    }

    private func axRole(_ e: AXUIElement) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, kAXRoleAttribute as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    private func axSubrole(_ e: AXUIElement) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, kAXSubroleAttribute as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    @discardableResult
    private func setAXBool(_ e: AXUIElement, attribute: CFString, value: Bool) -> Bool {
        AXUIElementSetAttributeValue(e, attribute, value as CFTypeRef) == .success
    }

    private func axValue(from ref: CFTypeRef?) -> AXValue? {
        guard let ref, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        return unsafeBitCast(ref, to: AXValue.self)
    }

    private func axElement(from ref: CFTypeRef?) -> AXUIElement? {
        guard let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(ref, to: AXUIElement.self)
    }

    private func windowKey(for w: AXUIElement) -> WindowKey {
        var pid: pid_t = 0
        AXUIElementGetPid(w, &pid)
        return WindowKey(pid: pid, identity: Int(CFHash(w)))
    }

    /// The first Accessibility request to a process pays a one-off connection
    /// handshake — measured at ~40ms per application, ~250ms across a typical set.
    /// Paying that on the first switcher open is exactly the quarter-second stall
    /// the panel must not have, so it is paid in the background ahead of time.
    /// Every later request to the same process costs well under a millisecond.
    func warmAccessibilityConnection(for pid: pid_t) {
        DispatchQueue.global(qos: .utility).async { _ = self.windows(for: pid) }
    }

    func warmAccessibilityConnections() {
        let pids = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .map(\.processIdentifier)
        DispatchQueue.global(qos: .utility).async {
            for pid in pids { _ = self.windows(for: pid) }
        }
    }

    func windows(for pid: pid_t) -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &ref) == .success,
              let wins = ref as? [AXUIElement] else { return [] }
        return wins
    }

    /// One pass over the window manager, shared by every application in a switcher
    /// open. Accessibility only ever describes windows on the active Space, so the
    /// set of windows that exist — and whether each is on this Space or merely
    /// ordered out — comes from the WindowServer instead.
    private struct WindowServerSnapshot {
        /// Front-to-back, per owning process. Layer 0 and at least 40×40, so menus,
        /// tooltips, shadows and status items never reach the switcher.
        var idsByProcess: [pid_t: [CGWindowID]] = [:]
        var sizes: [CGWindowID: CGSize] = [:]
        var titles: [CGWindowID: String] = [:]
        var onCurrentSpace: Set<CGWindowID> = []
        var orderedIn: Set<CGWindowID> = []
    }

    private func copyWindowServerIDs(currentSpaceOnly: Bool, orderedInOnly: Bool) -> Set<CGWindowID>? {
        guard let unmanaged = GLDWCopyWindowIDs(currentSpaceOnly, orderedInOnly) else { return nil }
        let ids = unmanaged.takeRetainedValue() as NSArray
        return Set(ids.compactMap { ($0 as? NSNumber).map { CGWindowID($0.uint32Value) } })
    }

    private func windowServerSnapshot() -> WindowServerSnapshot {
        var snapshot = WindowServerSnapshot()
        // nil means the private symbols are gone (a future macOS). Everything then
        // falls back to the on-screen flag, which only sees the active Space —
        // the old behaviour, rather than an empty switcher.
        let managed = copyWindowServerIDs(currentSpaceOnly: false, orderedInOnly: false)
        let current = copyWindowServerIDs(currentSpaceOnly: true, orderedInOnly: false)
        let ordered = copyWindowServerIDs(currentSpaceOnly: false, orderedInOnly: true)
        // An empty answer is treated as no answer: reporting every window as
        // "another Space" would be worse than the pre-Spaces heuristic.
        let useOnscreenFlag = managed == nil || current?.isEmpty != false
        snapshot.onCurrentSpace = current ?? []
        snapshot.orderedIn = ordered ?? []

        guard let info = CGWindowListCopyWindowInfo(
            [.optionAll, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else { return snapshot }

        for row in info {
            guard let pidNumber = row[kCGWindowOwnerPID as String] as? NSNumber,
                  let layerNumber = row[kCGWindowLayer as String] as? NSNumber,
                  layerNumber.intValue == 0,
                  let idNumber = row[kCGWindowNumber as String] as? NSNumber,
                  let bounds = row[kCGWindowBounds as String] as? [String: Any] else { continue }
            let size = CGSize(
                width: (bounds["Width"] as? NSNumber)?.doubleValue ?? 0,
                height: (bounds["Height"] as? NSNumber)?.doubleValue ?? 0
            )
            guard size.width >= 40, size.height >= 40 else { continue }

            let id = CGWindowID(idNumber.uint32Value)
            // The window manager knows which of an application's surfaces are real
            // windows; Core Graphics also lists hidden scratch windows that no
            // switcher should offer.
            if let managed, !managed.contains(id) { continue }
            if useOnscreenFlag,
               (row[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue == true {
                snapshot.onCurrentSpace.insert(id)
            }
            if ordered == nil { snapshot.orderedIn.insert(id) }
            snapshot.idsByProcess[pidNumber.int32Value, default: []].append(id)
            snapshot.sizes[id] = size
            // Only populated when the user has granted Screen Recording; used as a
            // title of last resort for windows Accessibility cannot describe.
            if let name = row[kCGWindowName as String] as? String, !name.isEmpty {
                snapshot.titles[id] = name
            }
        }
        return snapshot
    }

    func switcherWindows(for apps: [NSRunningApplication]) -> [[AppSwitcherWindow]] {
        let snapshot = windowServerSnapshot()
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier

        return apps.map { app in
            let windowIDs = snapshot.idsByProcess[app.processIdentifier] ?? []
            guard !windowIDs.isEmpty else { return [] }

            let appElement = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(appElement, 0.1)
            var focusedRef: CFTypeRef?
            let focusedWindow: AXUIElement? = {
                guard AXUIElementCopyAttributeValue(
                    appElement,
                    kAXFocusedWindowAttribute as CFString,
                    &focusedRef
                ) == .success else { return nil }
                return axElement(from: focusedRef)
            }()
            let focusedID = focusedWindow.flatMap(cgWindowID)

            var elementsByID: [CGWindowID: AXUIElement] = [:]
            for window in windows(for: app.processIdentifier) {
                if let id = cgWindowID(for: window) { elementsByID[id] = window }
            }

            var result = windowIDs.compactMap { windowID -> AppSwitcherWindow? in
                let element = elementsByID[windowID]
                let isOrderedIn = snapshot.orderedIn.contains(windowID)
                guard isSwitcherWindow(
                    element,
                    isOrderedIn: isOrderedIn,
                    size: snapshot.sizes[windowID] ?? .zero
                ) else { return nil }
                let axTitle = element
                    .flatMap { axString($0, attribute: kAXTitleAttribute as CFString) }?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let title = [axTitle, snapshot.titles[windowID], app.localizedName]
                    .compactMap { $0 }
                    .first { !$0.isEmpty }
                return AppSwitcherWindow(
                    id: Int(windowID),
                    processIdentifier: app.processIdentifier,
                    windowID: windowID,
                    element: element,
                    title: title ?? "Untitled Window",
                    isMinimized: element.map { axBool($0, attribute: kAXMinimizedAttribute as CFString) == true }
                        ?? false,
                    isOnCurrentSpace: snapshot.onCurrentSpace.contains(windowID),
                    isApplicationHidden: app.isHidden
                )
            }

            if let focusedID,
               let index = result.firstIndex(where: { $0.windowID == focusedID }) {
                let focused = result.remove(at: index)
                if app.processIdentifier == frontmostPID, !result.isEmpty {
                    // Returning to the app you are already using should pick its
                    // alternate window first, mirroring the intent of ⌘`.
                    result.append(focused)
                } else {
                    result.insert(focused, at: 0)
                }
            }
            return result
        }
    }

    func activateSwitcherWindow(_ window: AppSwitcherWindow, in app: NSRunningApplication) {
        app.unhide()

        // Activating a process is enough to reach a target on another Space, as long
        // as the process has nothing on the Space in front of us: macOS then moves to
        // where its windows actually are, full-screen Spaces included. An application
        // holding windows on both Spaces is the case that breaks, because activating
        // it just raises the window already here — which is how a full-screen window
        // ends up unreachable while its ordinary sibling keeps coming forward.
        //
        // Accessibility is no help in resolving it: it stops describing a window
        // while that window's Space is inactive, so the target arrives here with no
        // element and every AX call below is a no-op. Nor can the Space be changed
        // directly; the window manager refuses to show and hide Spaces for an
        // ordinary connection, and doing half of it leaves the abandoned Space
        // composited on screen. So macOS is asked to make the move itself, by the
        // same shortcut the user would press.
        if let windowID = window.windowID,
           inactiveSpace(containing: windowID) != nil,
           hasWindowOnCurrentSpace(app.processIdentifier),
           let steps = spaceWalkSteps(toSpaceOf: windowID),
           let shortcut = MissionControlShortcut.moveToSpace(next: steps > 0) {
            walkSpaces(steps: steps, pressing: shortcut) { [weak self] in
                self?.focusSwitcherWindow(window, in: app, attemptsRemaining: 6)
            }
            return
        }

        if window.isMinimized, let element = window.element {
            _ = setAXBool(element, attribute: kAXMinimizedAttribute as CFString, value: false)
        }

        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        func focus(_ element: AXUIElement?) {
            guard let element else { return }
            AXUIElementSetAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, element)
            AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        }

        // Claim the exact target before activating the process. A successful
        // WindowServer focus alone does not guarantee that macOS moves to the
        // target's Space, so it must never short-circuit this sequence.
        focus(window.element)
        app.activate(options: .activateIgnoringOtherApps)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { [weak self] in
            guard let self else { return }
            let element = window.element ?? window.windowID.flatMap { targetID in
                self.windows(for: app.processIdentifier).first { candidate in
                    self.cgWindowID(for: candidate) == targetID
                }
            }
            focus(element)
            if let windowID = window.windowID {
                _ = GLDWFocusWindow(app.processIdentifier, windowID)
            }

            // The app activation and Space transition are asynchronous. Reapply
            // the AX focus after the transition so macOS cannot fall back to the
            // application's most recently focused window on another Space.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                focus(element)
            }
        }
    }

    /// The Space owning a window, but only when it is not already on screen.
    /// `nil` also covers the case where the window manager cannot answer, so an
    /// unsupported macOS simply keeps the plain activation path.
    private func inactiveSpace(containing windowID: CGWindowID) -> UInt64? {
        let space = GLDWSpaceForWindow(windowID)
        guard space != 0, !GLDWIsSpaceCurrent(space) else { return nil }
        return space
    }

    /// Whether the process has any window on a Space that is on screen — the reason
    /// activating it alone would not move anywhere.
    private func hasWindowOnCurrentSpace(_ pid: pid_t) -> Bool {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionAll, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]] else { return false }

        for row in list {
            guard (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  (row[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let idNumber = row[kCGWindowNumber as String] as? NSNumber else { continue }
            let space = GLDWSpaceForWindow(CGWindowID(idNumber.uint32Value))
            if space != 0, GLDWIsSpaceCurrent(space) { return true }
        }
        return false
    }

    /// Steps of the "move one Space" shortcut needed to bring a window's Space on
    /// screen, or `nil` when there is no such route. Distant Spaces are refused
    /// rather than animated through one transition at a time.
    private func spaceWalkSteps(toSpaceOf windowID: CGWindowID) -> Int? {
        let space = GLDWSpaceForWindow(windowID)
        guard space != 0 else { return nil }
        var steps: Int32 = 0
        guard GLDWSpaceWalkSteps(space, &steps), steps != 0, abs(steps) <= 8 else { return nil }
        return Int(steps)
    }

    /// Presses the user's own move-a-Space shortcut, one Space at a time, letting
    /// each transition finish before the next. Every step goes the same direction,
    /// so the shortcut is resolved once and reused.
    private func walkSpaces(
        steps: Int,
        pressing shortcut: MissionControlShortcut,
        then completion: @escaping () -> Void
    ) {
        guard steps != 0 else {
            completion()
            return
        }
        KeyboardEmulator.shared.sendKey(shortcut.keyCode, shortcut.flags)
        let remaining = steps > 0 ? steps - 1 : steps + 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            self.walkSpaces(steps: remaining, pressing: shortcut, then: completion)
        }
    }

    /// Focuses a switcher target after its Space has been made current. The Space
    /// changes immediately, but Accessibility only starts describing windows there
    /// about a frame later, so the element is retried until it resolves — a
    /// full-screen window cannot be raised without it.
    private func focusSwitcherWindow(
        _ window: AppSwitcherWindow,
        in app: NSRunningApplication,
        attemptsRemaining: Int
    ) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, !app.isTerminated else { return }

            let element = window.element ?? window.windowID.flatMap { targetID in
                self.windows(for: app.processIdentifier).first { candidate in
                    self.cgWindowID(for: candidate) == targetID
                }
            }
            guard element != nil || attemptsRemaining <= 1 else {
                self.focusSwitcherWindow(window, in: app, attemptsRemaining: attemptsRemaining - 1)
                return
            }

            let appElement = AXUIElementCreateApplication(app.processIdentifier)
            func claim() {
                guard let element else { return }
                AXUIElementSetAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, element)
                AXUIElementPerformAction(element, kAXRaiseAction as CFString)
            }

            if let element,
               self.axBool(element, attribute: kAXMinimizedAttribute as CFString) == true {
                // Unminimizing had to wait for the Space too, for the same reason.
                _ = self.setAXBool(element, attribute: kAXMinimizedAttribute as CFString, value: false)
            }
            claim()
            app.activate(options: .activateIgnoringOtherApps)
            if let windowID = window.windowID {
                _ = GLDWFocusWindow(app.processIdentifier, windowID)
            }
            // Activation is asynchronous, so reassert the target afterwards or macOS
            // can settle on the application's previously focused window instead.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { claim() }
        }
    }

    fileprivate func lookupCGWindowID(for window: AXUIElement) -> NativeZoomWindowIDRead {
        var windowID: UInt32 = 0
        let err = _AXUIElementGetWindow(window, &windowID)
        if err == .success {
            return windowID > 0 ? .found(windowID) : .unavailable
        }
        if err == .attributeUnsupported || err == .noValue {
            return .unavailable
        }
        return .failed(err.rawValue)
    }

    fileprivate func cgWindowID(for window: AXUIElement) -> CGWindowID? {
        if case .found(let id) = lookupCGWindowID(for: window) { return id }
        return nil
    }

    private func axString(_ element: AXUIElement, attribute: CFString) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &ref) == .success else { return nil }
        return ref as? String
    }

    /// The switcher represents document-style windows, not sheets, dialogs, or
    /// floating panels. Window management actions are deliberately more permissive,
    /// since they legitimately operate on dialogs.
    ///
    /// A window with no AX element lives on another Space (or its application
    /// refuses Accessibility): the WindowServer is then the only witness, and it
    /// only vouches for windows that are ordered in.
    private func isSwitcherWindow(_ window: AXUIElement?, isOrderedIn: Bool, size: CGSize) -> Bool {
        guard let window else {
            // Nothing can report a subrole here, so shape stands in for it. A
            // full-screen Space adds a display-wide title strip alongside the real
            // window; no document window is that letterboxed.
            return isOrderedIn && size.width >= 200 && size.height >= 100
        }
        guard axRole(window) == (kAXWindowRole as String) else { return false }
        // Subrole degrades to AXDialog while a window is ordered out — minimized,
        // or its application hidden — so it only means anything while ordered in.
        guard isOrderedIn, let subrole = axSubrole(window) else { return true }
        return subrole == (kAXStandardWindowSubrole as String)
    }

    private func shouldMinimizeWindow(_ window: AXUIElement) -> Bool {
        guard axBool(window, attribute: kAXMinimizedAttribute as CFString) == false else { return false }
        guard axBool(window, attribute: "AXFullScreen" as CFString) != true else { return false }
        guard let frame = axFrame(window), frame.width >= 1, frame.height >= 1 else { return false }
        return true
    }

    private func screen(for window: AXUIElement) -> NSScreen? {
        guard let frame = axFrame(window) else { return NSScreen.main }
        let cocoa  = cocoaFrame(fromAXFrame: frame)
        let center = CGPoint(x: cocoa.midX, y: cocoa.midY)
        return NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main
    }

    private func defaultRestoredFrame(for window: AXUIElement) -> CGRect? {
        guard let screen = screen(for: window) else { return nil }
        let vf = screen.visibleFrame
        let w  = vf.width * 0.7; let h = vf.height * 0.7
        return axFrame(fromVisibleFrame: CGRect(
            x: vf.minX + (vf.width - w) / 2,
            y: vf.minY + (vf.height - h) / 2,
            width: w, height: h))
    }

    private func pruneStaleMinimizedWindows() {
        guard var session = minimizeAllSession else { return }
        session.windows.removeAll { record in
            // Drop if the app has quit.
            if NSRunningApplication(processIdentifier: record.pid)?.isTerminated == true { return true }
            // Drop if the window is no longer minimized (e.g. user manually restored it).
            return axBool(record.window, attribute: kAXMinimizedAttribute as CFString) != true
        }
        if session.windows.isEmpty {
            minimizeAllSession = nil
        } else {
            minimizeAllSession = session
        }
    }

    // MARK: - Coordinate conversion

    /// Quartz global coordinates place Y=0 at the TOP of the primary display
    /// (`NSScreen.screens[0]`), NOT `screens.map(\.frame.maxY).max()`. Using primary
    /// display height keeps cursor & window hit-testing accurate on vertically stacked
    /// displays where a secondary monitor sits above the primary display (#5).
    static func quartzPoint(fromCocoaPoint cocoaPoint: CGPoint, primaryScreenHeight: CGFloat) -> CGPoint {
        CGPoint(x: cocoaPoint.x, y: primaryScreenHeight - cocoaPoint.y)
    }

    private func primaryDisplayHeight() -> CGFloat {
        if let primary = NSScreen.screens.first(where: { $0.frame.origin == .zero }) ?? NSScreen.screens.first {
            return primary.frame.height
        }
        return NSScreen.main?.frame.height ?? 0
    }

    fileprivate func currentCursorQuartzPoint() -> CGPoint {
        if let ev = CGEvent(source: nil) {
            return ev.location
        }
        return Self.quartzPoint(fromCocoaPoint: NSEvent.mouseLocation, primaryScreenHeight: primaryDisplayHeight())
    }

    private func globalScreenMaxY() -> CGFloat {
        primaryDisplayHeight()
    }

    private func quartzPoint(from cocoaPoint: CGPoint) -> CGPoint {
        Self.quartzPoint(fromCocoaPoint: cocoaPoint, primaryScreenHeight: primaryDisplayHeight())
    }

    private func cocoaFrame(fromAXFrame frame: CGRect) -> CGRect {
        CGRect(x: frame.minX, y: globalScreenMaxY() - frame.maxY,
               width: frame.width, height: frame.height)
    }

    private func axFrame(fromVisibleFrame frame: CGRect) -> CGRect {
        CGRect(x: frame.minX, y: globalScreenMaxY() - frame.maxY,
               width: frame.width, height: frame.height)
    }

}

// ─────────────────────────────────────────────
// MARK: - Native Window Zoom Types, Planner & Backend (Stage 4)
// ─────────────────────────────────────────────

struct NativeZoomTargetSnapshot: Equatable {
    let pid: pid_t
    let windowID: CGWindowID?
    let expectedRect: CGRect?
}

enum NativeZoomCapture: Equatable {
    case resolveAtDispatch
    case captured(NativeZoomTargetSnapshot)
    case captureFailed
}

enum NativeZoomPath: String, Equatable {
    case zoomButtonAXZoomWindow = "zoom_button_ax_zoom_window"
    case windowAXZoomWindow     = "window_ax_zoom_window"
    case zoomButtonAXPress      = "zoom_button_ax_press"
    case axWindowMenu           = "ax_window_menu"
}

enum NativeZoomUnsupportedReason: String, Equatable {
    case noTargetWindow     = "no_target_window"
    case notAWindow         = "not_a_window"
    case fullscreenWindow   = "fullscreen_window"
    case minimizedWindow    = "minimized_window"
    case zoomButtonDisabled = "zoom_button_disabled"
    case notResizable       = "not_resizable"
    case ambiguousMenu      = "ambiguous_menu"
    case noSupportedPath    = "no_supported_path"
}

enum NativeZoomResult: Equatable, CustomStringConvertible {
    case performed(NativeZoomPath)
    case dispatchedAsync
    case deferredFocusVerification
    case cancelled
    case unsupported(NativeZoomUnsupportedReason)
    case permissionDenied
    case targetChanged
    case cannotComplete(NativeZoomPath?, axError: Int32)

    var description: String {
        switch self {
        case .performed(let path):              return "performed(\(path.rawValue))"
        case .dispatchedAsync:                  return "dispatched_async"
        case .deferredFocusVerification:        return "deferred_focus_verification"
        case .cancelled:                        return "cancelled"
        case .unsupported(let reason):          return "unsupported(\(reason.rawValue))"
        case .permissionDenied:                 return "permission_denied"
        case .targetChanged:                    return "target_changed"
        case .cannotComplete(let path, let e):  return "cannot_complete(\(path?.rawValue ?? "inspect"),axErr=\(e))"
        }
    }
}

enum NativeZoomBoolRead: Equatable, CustomStringConvertible {
    case value(Bool)
    case absent
    case failed(Int32)

    var description: String {
        switch self {
        case .value(let b): return b ? "true" : "false"
        case .absent:       return "absent"
        case .failed(let e): return "err(\(e))"
        }
    }
}

enum NativeZoomStringRead: Equatable {
    case value(String)
    case absent
    case failed(Int32)
}

enum NativeZoomFullscreenIdentity: Equatable, CustomStringConvertible {
    case confirmedDistinct
    case sameAsFullscreenButton
    case unverified(Int32)

    var description: String {
        switch self {
        case .confirmedDistinct:      return "distinct"
        case .sameAsFullscreenButton: return "same_fs"
        case .unverified(let e):      return "unverified(\(e))"
        }
    }
}

struct NativeZoomButtonInspection: Equatable {
    let subrole: String?
    let enabled: NativeZoomBoolRead
    let actions: [String]
    let fullscreenIdentity: NativeZoomFullscreenIdentity
}

enum NativeZoomButtonRead: Equatable {
    case present(NativeZoomButtonInspection)
    case absent
    case failed(Int32)
}

struct NativeZoomCoreInspection: Equatable {
    let role: NativeZoomStringRead
    let isFullscreen: NativeZoomBoolRead
    let isMinimized: NativeZoomBoolRead
    let isSizeSettable: NativeZoomBoolRead
    let windowActions: [String]
    let zoomButton: NativeZoomButtonRead
}

struct NativeZoomCoreContext {
    let inspection: NativeZoomCoreInspection
    /// Exact validated `AXZoomButton` handle captured during inspection so execution
    /// never presses a different/replacement button (#6).
    let zoomButtonHandle: AnyObject?
}

struct NativeZoomMenuItemDescriptor: Equatable {
    let index: Int
    let title: String?
    let identifier: String?
    let markChar: String?
    let isSeparator: Bool
    let hasSubmenu: Bool
    let enabled: NativeZoomBoolRead
    let isPressable: Bool
}

enum NativeZoomMenuSelection: Equatable {
    case enabled(index: Int)
    case disabledCommand(index: Int)
    case unreadableEnabled
    case ambiguous
    case notFound
    case failed(Int32)
}

enum NativeZoomDirectPlan: Equatable {
    case execute(NativeZoomPath)
    case needsMenuPath
    case fail(NativeZoomResult, rawAXError: Int32?)
}

enum NativeZoomMenuPlan: Equatable {
    case execute(NativeZoomPath)
    case focusThenExecuteMenu
    case fail(NativeZoomResult, rawAXError: Int32?)
}

enum NativeZoomMenuMatcher {
    private static let windowMenuTitles: Set<String> = [
        "window", "窗口", "視窗", "ウインドウ", "fenster", "fenêtre",
        "ventana", "윈도우", "finestra", "janela", "okno", "окно"
    ]

    private static let zoomItemTitles: Set<String> = [
        "zoom", "缩放", "縮放", "拡大/縮小", "zoomen", "réduire/agrandir",
        "확대/축소", "ridimensiona", "ampliar/reduzir", "масштабировать"
    ]

    /// Verified exact AppKit / AX Zoom command identifiers (excludes document IDs like `document.zoom`) (#7).
    private static let explicitZoomIdentifiers: Set<String> = [
        "performzoom:", "_ns:zoom", "axzoomwindow"
    ]

    static func isWindowMenuTitle(_ raw: String?) -> Bool {
        guard let normalized = normalize(raw) else { return false }
        return windowMenuTitles.contains(normalized)
    }

    static func isZoomMenuItemTitle(_ raw: String?) -> Bool {
        guard let normalized = normalize(raw) else { return false }
        return zoomItemTitles.contains(normalized)
    }

    static func isExplicitZoomIdentifier(_ raw: String?) -> Bool {
        guard let normalized = normalize(raw) else { return false }
        return explicitZoomIdentifiers.contains(normalized)
    }

    /// Selects the authoritative `Window > Zoom` command from a Window menu's item list,
    /// strictly excluding open-window document entries (checked/marked items and trailing
    /// window-list sections after the last separator) for BOTH identifier and title matches,
    /// and declining ambiguous matches (#7).
    static func selectZoomCommand(from items: [NativeZoomMenuItemDescriptor]) -> NativeZoomMenuSelection {
        guard !items.isEmpty else { return .notFound }

        // Partition items into separator-delimited sections.
        var sectionOf: [Int: Int] = [:]
        var sectionHasMark = Set<Int>()
        var currentSection = 0
        for item in items {
            if item.isSeparator {
                currentSection += 1
                continue
            }
            sectionOf[item.index] = currentSection
            if let mark = item.markChar, !mark.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                sectionHasMark.insert(currentSection)
            }
        }
        let totalSections = currentSection + 1

        func isWindowListEntry(_ item: NativeZoomMenuItemDescriptor) -> Bool {
            if let mark = item.markChar, !mark.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return true
            }
            guard let sec = sectionOf[item.index] else { return true }
            if sectionHasMark.contains(sec) { return true }
            // When separators exist, macOS places open document windows in the trailing section.
            if totalSections > 1 && sec == totalSections - 1 {
                return true
            }
            return false
        }

        // 1. Prefer a verified exact Zoom AX identifier strictly outside the window-list section (#7).
        let idMatches = items.filter { item in
            !item.isSeparator && !item.hasSubmenu
                && !isWindowListEntry(item)
                && isExplicitZoomIdentifier(item.identifier)
        }
        if idMatches.count > 1 { return .ambiguous }
        if let match = idMatches.first {
            return classifyMatchedItem(match)
        }

        // 2. Match exact localized "Zoom" title strictly within the command section(s).
        let titleMatches = items.filter { item in
            !item.isSeparator && !item.hasSubmenu
                && !isWindowListEntry(item)
                && isZoomMenuItemTitle(item.title)
        }
        if titleMatches.count > 1 { return .ambiguous }
        guard let match = titleMatches.first else { return .notFound }
        return classifyMatchedItem(match)
    }

    private static func classifyMatchedItem(_ item: NativeZoomMenuItemDescriptor) -> NativeZoomMenuSelection {
        switch item.enabled {
        case .value(true):
            return item.isPressable ? .enabled(index: item.index) : .notFound
        case .value(false):
            return .disabledCommand(index: item.index)
        case .absent:
            return .unreadableEnabled
        case .failed(let err):
            return .failed(err)
        }
    }

    private static func normalize(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }
}

enum NativeZoomPlanner {
    /// Validates window core state (role, fullscreen, minimized, zoom button read/enabled),
    /// failing closed on any unreadable / timed-out state (#6).
    static func validateCoreState(_ core: NativeZoomCoreInspection) -> NativeZoomDirectPlan? {
        switch core.role {
        case .value(let role):
            guard role == (kAXWindowRole as String) else { return .fail(.unsupported(.notAWindow), rawAXError: nil) }
        case .absent:
            return .fail(.unsupported(.notAWindow), rawAXError: nil)
        case .failed(let err):
            return .fail(mapInspectionError(err), rawAXError: err)
        }

        switch core.isFullscreen {
        case .value(true):  return .fail(.unsupported(.fullscreenWindow), rawAXError: nil)
        case .value(false), .absent: break
        case .failed(let err): return .fail(mapInspectionError(err), rawAXError: err)
        }

        switch core.isMinimized {
        case .value(true):  return .fail(.unsupported(.minimizedWindow), rawAXError: nil)
        case .value(false), .absent: break
        case .failed(let err): return .fail(mapInspectionError(err), rawAXError: err)
        }

        switch core.zoomButton {
        case .failed(let err):
            return .fail(mapInspectionError(err), rawAXError: err)
        case .present(let zb):
            if zb.enabled == .value(false) {
                return .fail(.unsupported(.zoomButtonDisabled), rawAXError: nil)
            }
            if case .failed(let err) = zb.enabled {
                return .fail(mapInspectionError(err), rawAXError: err)
            }
        case .absent:
            break
        }
        return nil
    }

    /// Evaluates window-bound direct Zoom paths BEFORE scanning any app menu bar (#4, #6).
    /// Experimental `AXZoomWindow` stays OFF by default in production per Reference §8.4.
    static func planDirect(from core: NativeZoomCoreInspection,
                           allowExperimentalAXZoomWindow: Bool = false) -> NativeZoomDirectPlan {
        if let terminal = validateCoreState(core) { return terminal }

        if case .present(let zb) = core.zoomButton {
            // Genuine classic AXZoomButton: requires affirmative enabled==true, AXZoomButton
            // subrole, confirmed distinct from AXFullScreenButton, and AXPress support (#6).
            if zb.enabled == .value(true),
               zb.subrole == (kAXZoomButtonSubrole as String),
               zb.fullscreenIdentity == .confirmedDistinct,
               zb.actions.contains(kAXPressAction as String) {
                return .execute(.zoomButtonAXPress)
            }
            if allowExperimentalAXZoomWindow,
               zb.enabled == .value(true),
               zb.actions.contains("AXZoomWindow") {
                return .execute(.zoomButtonAXZoomWindow)
            }
        }

        if allowExperimentalAXZoomWindow, core.windowActions.contains("AXZoomWindow") {
            return .execute(.windowAXZoomWindow)
        }

        return .needsMenuPath
    }

    /// Evaluates the `Window > Zoom` AX menu path AFTER direct paths did not match (#2, #6, #7, #8).
    static func planMenu(core: NativeZoomCoreInspection,
                         menuSelection: NativeZoomMenuSelection,
                         isTargetStrictlyFocused: Bool,
                         isTargetAppFrontmost: Bool) -> NativeZoomMenuPlan {
        if case .fail(let terminal, let rawErr) = validateCoreState(core) {
            return .fail(terminal, rawAXError: rawErr)
        }

        switch menuSelection {
        case .ambiguous:
            return .fail(.unsupported(.ambiguousMenu), rawAXError: nil)
        case .failed(let err):
            return .fail(mapInspectionError(err), rawAXError: err)
        case .unreadableEnabled, .notFound:
            return .fail(.unsupported(.noSupportedPath), rawAXError: nil)
        case .disabledCommand:
            if isTargetStrictlyFocused {
                return .fail(.unsupported(.noSupportedPath), rawAXError: nil)
            }
            guard hasAffirmativeWindowZoomEvidence(core) else {
                return .fail(.unsupported(.notResizable), rawAXError: nil)
            }
            return .focusThenExecuteMenu
        case .enabled:
            if isTargetStrictlyFocused {
                return .execute(.axWindowMenu)
            }
            guard hasAffirmativeWindowZoomEvidence(core) else {
                return .fail(.unsupported(.notResizable), rawAXError: nil)
            }
            return .focusThenExecuteMenu
        }
    }

    /// Requires affirmative evidence that a background window is zoomable before activating
    /// or raising it for the Window › Zoom menu path (#8).
    static func hasAffirmativeWindowZoomEvidence(_ core: NativeZoomCoreInspection) -> Bool {
        if case .present(let zb) = core.zoomButton {
            return zb.enabled == .value(true)
        }
        return core.isSizeSettable == .value(true)
    }

    static func mapInspectionError(_ rawError: Int32) -> NativeZoomResult {
        switch AXError(rawValue: rawError) {
        case .apiDisabled:
            return .permissionDenied
        case .invalidUIElement, .noValue:
            return .targetChanged
        default:
            return .cannotComplete(nil, axError: rawError)
        }
    }

    static func mapFocusReadError(_ rawError: Int32, path: NativeZoomPath) -> NativeZoomResult {
        switch AXError(rawValue: rawError) {
        case .apiDisabled:
            return .permissionDenied
        case .invalidUIElement, .noValue:
            return .targetChanged
        default:
            return .cannotComplete(path, axError: rawError)
        }
    }

    /// Strict window identity comparison preserving AX read errors from `_AXUIElementGetWindow`
    /// separately from verified identity mismatches (#2, #10).
    static func compareWindowIDs(lhs: NativeZoomWindowIDRead,
                                 rhs: NativeZoomWindowIDRead,
                                 expectedID: CGWindowID?) -> NativeZoomStrictWindowMatch {
        let idL: CGWindowID
        switch lhs {
        case .found(let id) where id > 0: idL = id
        case .found, .unavailable:        return .different
        case .failed(let err):            return .failed(err)
        }
        let idR: CGWindowID
        switch rhs {
        case .found(let id) where id > 0: idR = id
        case .found, .unavailable:        return .different
        case .failed(let err):            return .failed(err)
        }
        if let expectedID, expectedID > 0, (idL != expectedID || idR != expectedID) {
            return .different
        }
        return idL == idR ? .same : .different
    }

    /// Maps an `AXUIElementPerformAction` outcome into a single terminal result
    /// with no retry and no fallback chain.
    static func mapAXResult(_ error: AXError, path: NativeZoomPath) -> NativeZoomResult {
        switch error {
        case .success:
            return .performed(path)
        case .apiDisabled:
            return .permissionDenied
        case .invalidUIElement, .noValue:
            return .targetChanged
        case .actionUnsupported, .notImplemented, .attributeUnsupported:
            return .unsupported(.noSupportedPath)
        default:
            return .cannotComplete(path, axError: error.rawValue)
        }
    }
}

// ─────────────────────────────────────────────
// MARK: - Cursor Hit-Test Helper (pure, unit-testable) (#5)
// ─────────────────────────────────────────────

struct NativeZoomCGWindowEntry: Equatable {
    let pid: pid_t
    let windowID: CGWindowID
    let rect: CGRect
}

enum NativeZoomCursorHitOutcome: Equatable {
    case matched(index: Int)
    case unverifiableFrontWindow
    case emptySpace
}

enum NativeZoomCursorMatcher {
    /// Selects the topmost on-screen window containing `point` and resolves it against
    /// AX candidates strictly: NEVER falls through to a rear sibling window if the frontmost
    /// hit window cannot be verified in AX (#5).
    static func resolveFrontmostHit(at point: CGPoint,
                                    cgWindows: [NativeZoomCGWindowEntry],
                                    axCandidatesForPID: (pid_t) -> [(windowID: CGWindowID?, frame: CGRect?)]) -> NativeZoomCursorHitOutcome {
        guard let frontHit = cgWindows.first(where: { $0.rect.contains(point) }) else {
            return .emptySpace
        }
        let candidates = axCandidatesForPID(frontHit.pid)
        guard !candidates.isEmpty else { return .unverifiableFrontWindow }

        if frontHit.windowID > 0 {
            var anyExposedID = false
            for (idx, c) in candidates.enumerated() {
                if let id = c.windowID, id > 0 {
                    anyExposedID = true
                    if id == frontHit.windowID { return .matched(index: idx) }
                }
            }
            if anyExposedID { return .unverifiableFrontWindow }
        }

        let geometryMatches = candidates.enumerated().filter { _, c in
            guard let f = c.frame else { return false }
            return abs(f.minX - frontHit.rect.minX) < 12 && abs(f.minY - frontHit.rect.minY) < 12
                && abs(f.width - frontHit.rect.width) < 16 && abs(f.height - frontHit.rect.height) < 16
        }
        if geometryMatches.count == 1 {
            return .matched(index: geometryMatches[0].offset)
        }
        return .unverifiableFrontWindow
    }
}

// ─────────────────────────────────────────────
// MARK: - Native Zoom Execution Backend (Live AX + Offline Test Seam)
// ─────────────────────────────────────────────

struct NativeZoomResolvedWindow {
    let pid: pid_t
    let windowID: CGWindowID?
    let logToken: String
    let element: AXUIElement?
    let opaqueHandle: AnyObject?
}

enum NativeZoomTargetResolution {
    case resolved(NativeZoomResolvedWindow, source: String)
    case failed(NativeZoomResult, rawAXError: Int32?, source: String)
}

enum NativeZoomWindowIDRead: Equatable {
    case found(CGWindowID)
    case unavailable
    case failed(Int32)
}

enum NativeZoomStrictWindowMatch: Equatable {
    case same
    case different
    case failed(Int32)
}

enum NativeZoomFocusVerification: Equatable {
    case confirmedFocused
    case notFocused
    case failed(Int32)
}

struct NativeZoomMenuScanResult {
    let selection: NativeZoomMenuSelection
    let itemHandle: AnyObject?
    let isAppFrontmost: Bool
}

struct NativeZoomActionOutcome {
    let result: NativeZoomResult
    let rawAXError: Int32?
}

protocol NativeZoomBackend: AnyObject {
    var deferredFocusDelay: TimeInterval { get }
    func isTrusted() -> Bool
    func currentCursorQuartzPoint() -> CGPoint
    func resolveTarget(capture: NativeZoomCapture,
                       mode: WindowTargetingMode,
                       cursorPoint: CGPoint?,
                       deadline: TimeInterval) -> NativeZoomTargetResolution
    func verifyTargetStillExists(_ target: NativeZoomResolvedWindow, deadline: TimeInterval) -> Bool
    func inspectWindowCore(_ target: NativeZoomResolvedWindow, deadline: TimeInterval) -> NativeZoomCoreContext
    func inspectWindowZoomMenu(for target: NativeZoomResolvedWindow, deadline: TimeInterval) -> NativeZoomMenuScanResult
    func verifyTargetStrictlyFocused(_ target: NativeZoomResolvedWindow, deadline: TimeInterval) -> NativeZoomFocusVerification
    func focusTargetWindow(_ target: NativeZoomResolvedWindow, shouldContinue: @escaping () -> Bool)
    func performWindowBoundAction(path: NativeZoomPath,
                                  validatedButtonHandle: AnyObject?,
                                  on target: NativeZoomResolvedWindow,
                                  deadline: TimeInterval) -> NativeZoomActionOutcome
    func performMenuZoomAction(_ itemHandle: AnyObject?,
                               on target: NativeZoomResolvedWindow,
                               deadline: TimeInterval) -> NativeZoomActionOutcome
    func readFrame(of target: NativeZoomResolvedWindow, deadline: TimeInterval) -> CGRect?
    func readFullscreenState(of target: NativeZoomResolvedWindow, deadline: TimeInterval) -> NativeZoomBoolRead
}

private final class LiveNativeZoomAXBackend: NativeZoomBackend {
    private unowned let targeting: WindowTargeting
    let deferredFocusDelay: TimeInterval = 0.12

    init(targeting: WindowTargeting) {
        self.targeting = targeting
    }

    func isTrusted() -> Bool { AXIsProcessTrusted() }

    func currentCursorQuartzPoint() -> CGPoint { targeting.currentCursorQuartzPoint() }

    private func remainingTimeout(deadline: TimeInterval) -> Float? {
        let left = deadline - ProcessInfo.processInfo.systemUptime
        guard left > 0.005 else { return nil }
        return Float(min(0.12, left))
    }

    private func applyTimeout(_ element: AXUIElement, deadline: TimeInterval) -> Bool {
        guard let t = remainingTimeout(deadline: deadline) else { return false }
        AXUIElementSetMessagingTimeout(element, t)
        return true
    }

    private func makeResolved(window: AXUIElement, pid: pid_t, knownID: CGWindowID?) -> NativeZoomResolvedWindow {
        let wid = knownID ?? targeting.cgWindowID(for: window)
        let token = String(format: "%04x", Int(wid ?? UInt32(truncatingIfNeeded: CFHash(window))) & 0xFFFF)
        return NativeZoomResolvedWindow(pid: pid, windowID: wid, logToken: token, element: window, opaqueHandle: nil)
    }

    func resolveTarget(capture: NativeZoomCapture,
                       mode: WindowTargetingMode,
                       cursorPoint: CGPoint?,
                       deadline: TimeInterval) -> NativeZoomTargetResolution {
        switch capture {
        case .captureFailed:
            return .failed(.unsupported(.noTargetWindow), rawAXError: nil, source: "capture_failed")

        case .captured(let snap):
            // Strictly binding: NEVER fall back to current focus/cursor if captured window closed (#1).
            guard snap.pid > 0 else { return .failed(.targetChanged, rawAXError: nil, source: "captured_invalid") }
            guard let targetID = snap.windowID, targetID > 0 else {
                return .failed(.targetChanged, rawAXError: nil, source: "captured_no_id")
            }
            let axApp = AXUIElementCreateApplication(snap.pid)
            guard applyTimeout(axApp, deadline: deadline) else {
                let err = AXError.cannotComplete.rawValue
                return .failed(.cannotComplete(nil, axError: err), rawAXError: err, source: "captured_timeout")
            }
            var wRef: CFTypeRef?
            let err = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &wRef)
            guard err == .success, let windows = wRef as? [AXUIElement] else {
                return .failed(NativeZoomPlanner.mapInspectionError(err.rawValue), rawAXError: err.rawValue, source: "captured_ax_err")
            }
            for w in windows {
                guard applyTimeout(w, deadline: deadline) else {
                    let tErr = AXError.cannotComplete.rawValue
                    return .failed(.cannotComplete(nil, axError: tErr), rawAXError: tErr, source: "captured_timeout")
                }
                switch targeting.lookupCGWindowID(for: w) {
                case .found(let wid) where wid == targetID:
                    return .resolved(makeResolved(window: w, pid: snap.pid, knownID: targetID), source: "captured")
                case .failed(let err) where err == AXError.cannotComplete.rawValue || err == AXError.apiDisabled.rawValue:
                    return .failed(NativeZoomPlanner.mapInspectionError(err), rawAXError: err, source: "captured_wid_err")
                default:
                    continue
                }
            }
            return .failed(.targetChanged, rawAXError: nil, source: "captured_closed")

        case .resolveAtDispatch:
            // Lazy mode-respecting resolution: query secondary ONLY when primary is empty space (#4, #5).
            let pt = cursorPoint ?? targeting.currentCursorQuartzPoint()
            switch mode {
            case .focusedThenCursor:
                if let focused = resolveFocusedWindow(deadline: deadline) {
                    return .resolved(focused, source: "focused")
                }
                switch resolveCursorWindow(at: pt, deadline: deadline) {
                case .resolved(let w):
                    return .resolved(w, source: "cursor_fallback")
                case .unverifiableHit:
                    return .failed(.targetChanged, rawAXError: nil, source: "cursor_unverifiable")
                case .timeout:
                    let tErr = AXError.cannotComplete.rawValue
                    return .failed(.cannotComplete(nil, axError: tErr), rawAXError: tErr, source: "cursor_timeout")
                case .emptySpace:
                    return .failed(.unsupported(.noTargetWindow), rawAXError: nil, source: "none")
                }

            case .cursorThenFocused:
                switch resolveCursorWindow(at: pt, deadline: deadline) {
                case .resolved(let w):
                    return .resolved(w, source: "cursor")
                case .unverifiableHit:
                    // Cursor is over a frontmost window whose AX identity couldn't be verified:
                    // NEVER silently fall through to a rear sibling or an unrelated focused window (#5).
                    return .failed(.targetChanged, rawAXError: nil, source: "cursor_unverifiable")
                case .timeout:
                    let tErr = AXError.cannotComplete.rawValue
                    return .failed(.cannotComplete(nil, axError: tErr), rawAXError: tErr, source: "cursor_timeout")
                case .emptySpace:
                    if let focused = resolveFocusedWindow(deadline: deadline) {
                        return .resolved(focused, source: "focused_fallback")
                    }
                    return .failed(.unsupported(.noTargetWindow), rawAXError: nil, source: "none")
                }
            }
        }
    }

    private func resolveFocusedWindow(deadline: TimeInterval) -> NativeZoomResolvedWindow? {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, pid > 0 else { return nil }
        let axApp = AXUIElementCreateApplication(pid)
        guard applyTimeout(axApp, deadline: deadline) else { return nil }
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &ref) == .success,
              let w = axElement(ref), applyTimeout(w, deadline: deadline) else { return nil }
        return makeResolved(window: w, pid: pid, knownID: nil)
    }

    private enum CursorWindowLookup {
        case resolved(NativeZoomResolvedWindow)
        case unverifiableHit
        case timeout
        case emptySpace
    }

    private func resolveCursorWindow(at cgPt: CGPoint, deadline: TimeInterval) -> CursorWindowLookup {
        let myPID = ProcessInfo.processInfo.processIdentifier
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return .emptySpace }

        // Stop at the FIRST eligible frontmost layer-0 window hit under cursor (#5).
        var cgEntries: [NativeZoomCGWindowEntry] = []
        for win in list {
            guard let bounds = win[kCGWindowBounds as String] as? [String: CGFloat],
                  let pid    = win[kCGWindowOwnerPID as String] as? pid_t,
                  let layer  = win[kCGWindowLayer as String] as? Int,
                  pid != myPID, layer == 0 else { continue }
            let rect = CGRect(x: bounds["X"] ?? 0, y: bounds["Y"] ?? 0,
                              width: bounds["Width"] ?? 0, height: bounds["Height"] ?? 0)
            let wid = (win[kCGWindowNumber as String] as? NSNumber).map { CGWindowID($0.uint32Value) } ?? 0
            cgEntries.append(NativeZoomCGWindowEntry(pid: pid, windowID: wid, rect: rect))
        }

        var fetchedAXWindows: [AXUIElement] = []
        var fetchedPID: pid_t = 0
        var hitTimedOut = false

        let outcome = NativeZoomCursorMatcher.resolveFrontmostHit(at: cgPt, cgWindows: cgEntries) { pid in
            fetchedPID = pid
            let axApp = AXUIElementCreateApplication(pid)
            guard applyTimeout(axApp, deadline: deadline) else { hitTimedOut = true; return [] }
            var wRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &wRef) == .success,
                  let windows = wRef as? [AXUIElement] else { return [] }
            fetchedAXWindows = windows
            var out: [(windowID: CGWindowID?, frame: CGRect?)] = []
            out.reserveCapacity(windows.count)
            for w in windows {
                guard applyTimeout(w, deadline: deadline) else { hitTimedOut = true; return [] }
                let wid: CGWindowID?
                switch targeting.lookupCGWindowID(for: w) {
                case .found(let id):
                    wid = id
                case .failed(let err) where err == AXError.cannotComplete.rawValue:
                    hitTimedOut = true
                    return []
                default:
                    wid = nil
                }
                let frame: CGRect? = (wid != nil) ? nil : readFrame(ofElement: w, deadline: deadline)
                out.append((wid, frame))
            }
            return out
        }

        if hitTimedOut { return .timeout }
        switch outcome {
        case .matched(let idx):
            let matchedEl = fetchedAXWindows[idx]
            let frontID = cgEntries.first(where: { $0.rect.contains(cgPt) })?.windowID
            return .resolved(makeResolved(window: matchedEl, pid: fetchedPID, knownID: (frontID ?? 0) > 0 ? frontID : nil))
        case .unverifiableFrontWindow:
            return .unverifiableHit
        case .emptySpace:
            return .emptySpace
        }
    }

    func verifyTargetStillExists(_ target: NativeZoomResolvedWindow, deadline: TimeInterval) -> Bool {
        guard let w = target.element, applyTimeout(w, deadline: deadline) else { return false }
        guard case .value(let role) = readString(w, kAXRoleAttribute as CFString, deadline: deadline),
              role == (kAXWindowRole as String) else { return false }
        if let expectedID = target.windowID {
            guard expectedID > 0, let liveID = targeting.cgWindowID(for: w), liveID == expectedID else { return false }
        }
        return true
    }

    func inspectWindowCore(_ target: NativeZoomResolvedWindow, deadline: TimeInterval) -> NativeZoomCoreContext {
        let timeoutErr = AXError.cannotComplete.rawValue
        guard let w = target.element, applyTimeout(w, deadline: deadline) else {
            return NativeZoomCoreContext(
                inspection: NativeZoomCoreInspection(
                    role: .failed(timeoutErr),
                    isFullscreen: .failed(timeoutErr),
                    isMinimized: .failed(timeoutErr),
                    isSizeSettable: .failed(timeoutErr),
                    windowActions: [],
                    zoomButton: .failed(timeoutErr)
                ),
                zoomButtonHandle: nil
            )
        }

        let role = readString(w, kAXRoleAttribute as CFString, deadline: deadline)
        let isFullscreen = readBool(w, "AXFullScreen" as CFString, deadline: deadline)
        let isMinimized = readBool(w, kAXMinimizedAttribute as CFString, deadline: deadline)
        let isSizeSettable = readSettable(w, kAXSizeAttribute as CFString, deadline: deadline)
        let windowActions = readActionNames(w, deadline: deadline)

        guard applyTimeout(w, deadline: deadline) else {
            return NativeZoomCoreContext(
                inspection: NativeZoomCoreInspection(
                    role: role, isFullscreen: isFullscreen, isMinimized: isMinimized,
                    isSizeSettable: isSizeSettable, windowActions: windowActions,
                    zoomButton: .failed(timeoutErr)
                ),
                zoomButtonHandle: nil
            )
        }

        var zbRef: CFTypeRef?
        let zbErr = AXUIElementCopyAttributeValue(w, kAXZoomButtonAttribute as CFString, &zbRef)
        let zoomButtonRead: NativeZoomButtonRead
        var zoomButtonHandle: AnyObject? = nil

        if zbErr == .success, let zb = axElement(zbRef) {
            guard applyTimeout(zb, deadline: deadline), applyTimeout(w, deadline: deadline) else {
                return NativeZoomCoreContext(
                    inspection: NativeZoomCoreInspection(
                        role: role, isFullscreen: isFullscreen, isMinimized: isMinimized,
                        isSizeSettable: isSizeSettable, windowActions: windowActions,
                        zoomButton: .failed(timeoutErr)
                    ),
                    zoomButtonHandle: nil
                )
            }
            var fsRef: CFTypeRef?
            let fsErr = AXUIElementCopyAttributeValue(w, "AXFullScreenButton" as CFString, &fsRef)
            let fsIdentity: NativeZoomFullscreenIdentity
            if fsErr == .success, let fsBtn = axElement(fsRef) {
                fsIdentity = CFEqual(zb, fsBtn) ? .sameAsFullscreenButton : .confirmedDistinct
            } else if fsErr == .attributeUnsupported || fsErr == .noValue {
                fsIdentity = .confirmedDistinct
            } else {
                fsIdentity = .unverified(fsErr.rawValue)
            }
            let subrole: String? = {
                if case .value(let s) = readString(zb, kAXSubroleAttribute as CFString, deadline: deadline) { return s }
                return nil
            }()
            let btnEnabled = readBool(zb, kAXEnabledAttribute as CFString, deadline: deadline)
            let btnActions = readActionNames(zb, deadline: deadline)
            zoomButtonRead = .present(NativeZoomButtonInspection(
                subrole: subrole,
                enabled: btnEnabled,
                actions: btnActions,
                fullscreenIdentity: fsIdentity
            ))
            zoomButtonHandle = zb
        } else if zbErr == .attributeUnsupported || zbErr == .noValue {
            zoomButtonRead = .absent
        } else {
            zoomButtonRead = .failed(zbErr.rawValue)
        }

        return NativeZoomCoreContext(
            inspection: NativeZoomCoreInspection(
                role: role,
                isFullscreen: isFullscreen,
                isMinimized: isMinimized,
                isSizeSettable: isSizeSettable,
                windowActions: windowActions,
                zoomButton: zoomButtonRead
            ),
            zoomButtonHandle: zoomButtonHandle
        )
    }

    func inspectWindowZoomMenu(for target: NativeZoomResolvedWindow, deadline: TimeInterval) -> NativeZoomMenuScanResult {
        let isAppFrontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid
        let axApp = AXUIElementCreateApplication(target.pid)
        guard applyTimeout(axApp, deadline: deadline) else {
            return NativeZoomMenuScanResult(selection: .failed(AXError.cannotComplete.rawValue), itemHandle: nil, isAppFrontmost: isAppFrontmost)
        }
        var menuBarRef: CFTypeRef?
        let mbErr = AXUIElementCopyAttributeValue(axApp, kAXMenuBarAttribute as CFString, &menuBarRef)
        guard mbErr == .success, let menuBar = axElement(menuBarRef), applyTimeout(menuBar, deadline: deadline) else {
            let sel: NativeZoomMenuSelection = (mbErr == .attributeUnsupported || mbErr == .noValue) ? .notFound : .failed(mbErr.rawValue)
            return NativeZoomMenuScanResult(selection: sel, itemHandle: nil, isAppFrontmost: isAppFrontmost)
        }

        for barChild in axChildren(menuBar, deadline: deadline).prefix(24) {
            guard applyTimeout(barChild, deadline: deadline) else {
                return NativeZoomMenuScanResult(selection: .failed(AXError.cannotComplete.rawValue), itemHandle: nil, isAppFrontmost: isAppFrontmost)
            }
            let title: String? = {
                if case .value(let s) = readString(barChild, kAXTitleAttribute as CFString, deadline: deadline) { return s }
                return nil
            }()
            guard NativeZoomMenuMatcher.isWindowMenuTitle(title) else { continue }
            let menu: AXUIElement?
            if case .value(let r) = readString(barChild, kAXRoleAttribute as CFString, deadline: deadline), r == (kAXMenuRole as String) {
                menu = barChild
            } else {
                menu = axMenuForBarItem(barChild, deadline: deadline)
            }
            guard let menu, applyTimeout(menu, deadline: deadline) else { continue }

            let rawItems = Array(axChildren(menu, deadline: deadline).prefix(64))
            var descriptors: [NativeZoomMenuItemDescriptor] = []
            descriptors.reserveCapacity(rawItems.count)
            for (idx, item) in rawItems.enumerated() {
                guard applyTimeout(item, deadline: deadline) else {
                    return NativeZoomMenuScanResult(selection: .failed(AXError.cannotComplete.rawValue), itemHandle: nil, isAppFrontmost: isAppFrontmost)
                }
                let itemRole: String? = {
                    if case .value(let r) = readString(item, kAXRoleAttribute as CFString, deadline: deadline) { return r }
                    return nil
                }()
                guard itemRole == (kAXMenuItemRole as String) else { continue }
                let itemTitle: String? = {
                    if case .value(let s) = readString(item, kAXTitleAttribute as CFString, deadline: deadline) { return s }
                    return nil
                }()
                let itemSubrole: String? = {
                    if case .value(let s) = readString(item, kAXSubroleAttribute as CFString, deadline: deadline) { return s }
                    return nil
                }()
                let itemID: String? = {
                    if case .value(let s) = readString(item, kAXIdentifierAttribute as CFString, deadline: deadline) { return s }
                    return nil
                }()
                let markChar: String? = {
                    if case .value(let s) = readString(item, kAXMenuItemMarkCharAttribute as CFString, deadline: deadline) { return s }
                    return nil
                }()
                let isSeparator = (itemSubrole == "AXMenuItemSeparator") || ((itemTitle ?? "").isEmpty)
                let hasSubmenu = !isSeparator && axChildren(item, deadline: deadline).contains { child in
                    guard applyTimeout(child, deadline: deadline) else { return false }
                    if case .value(let r) = readString(child, kAXRoleAttribute as CFString, deadline: deadline) { return r == (kAXMenuRole as String) }
                    return false
                }
                let enabled: NativeZoomBoolRead = isSeparator ? .absent : readBool(item, kAXEnabledAttribute as CFString, deadline: deadline)
                let pressable = !isSeparator && !hasSubmenu && readActionNames(item, deadline: deadline).contains(kAXPressAction as String)
                descriptors.append(NativeZoomMenuItemDescriptor(
                    index: idx,
                    title: itemTitle,
                    identifier: itemID,
                    markChar: markChar,
                    isSeparator: isSeparator,
                    hasSubmenu: hasSubmenu,
                    enabled: enabled,
                    isPressable: pressable
                ))
            }

            let selection = NativeZoomMenuMatcher.selectZoomCommand(from: descriptors)
            switch selection {
            case .enabled(let idx), .disabledCommand(let idx):
                return NativeZoomMenuScanResult(selection: selection, itemHandle: rawItems[idx], isAppFrontmost: isAppFrontmost)
            default:
                return NativeZoomMenuScanResult(selection: selection, itemHandle: nil, isAppFrontmost: isAppFrontmost)
            }
        }
        return NativeZoomMenuScanResult(selection: .notFound, itemHandle: nil, isAppFrontmost: isAppFrontmost)
    }

    func verifyTargetStrictlyFocused(_ target: NativeZoomResolvedWindow, deadline: TimeInterval) -> NativeZoomFocusVerification {
        guard let targetEl = target.element,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid else {
            return .notFocused
        }

        // First verify target state (rejecting fullscreen, minimized, AND preserving read errors #6, #10).
        switch readBool(targetEl, "AXFullScreen" as CFString, deadline: deadline) {
        case .value(false), .absent: break
        case .value(true): return .notFocused
        case .failed(let err): return .failed(err)
        }
        switch readBool(targetEl, kAXMinimizedAttribute as CFString, deadline: deadline) {
        case .value(false), .absent: break
        case .value(true): return .notFocused
        case .failed(let err): return .failed(err)
        }

        let axApp = AXUIElementCreateApplication(target.pid)
        guard applyTimeout(axApp, deadline: deadline) else {
            return .failed(AXError.cannotComplete.rawValue)
        }

        // If AXMainWindow is present, it must agree with targetEl (rejects sheet/inspector ambiguity).
        var mainRef: CFTypeRef?
        let mainErr = AXUIElementCopyAttributeValue(axApp, kAXMainWindowAttribute as CFString, &mainRef)
        if mainErr == .success {
            guard let appMain = axElement(mainRef) else { return .notFocused }
            switch compareWindowStrict(appMain, targetEl, expectedID: target.windowID, deadline: deadline) {
            case .same: break
            case .different: return .notFocused
            case .failed(let err): return .failed(err)
            }
        } else if mainErr != .attributeUnsupported && mainErr != .noValue {
            return .failed(mainErr.rawValue)
        }

        // Make AXFocusedWindow verification the VERY LAST AX read before pressing (#2, #10).
        guard applyTimeout(axApp, deadline: deadline) else {
            return .failed(AXError.cannotComplete.rawValue)
        }
        var focusedRef: CFTypeRef?
        let focusedErr = AXUIElementCopyAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, &focusedRef)
        guard focusedErr == .success else {
            if focusedErr == .attributeUnsupported || focusedErr == .noValue {
                return .notFocused
            }
            return .failed(focusedErr.rawValue)
        }
        guard let appFocused = axElement(focusedRef) else {
            return .notFocused
        }
        switch compareWindowStrict(appFocused, targetEl, expectedID: target.windowID, deadline: deadline) {
        case .same: return .confirmedFocused
        case .different: return .notFocused
        case .failed(let err): return .failed(err)
        }
    }

    /// Strict window identity equality requiring positive matching CGWindowIDs,
    /// preserving raw AXErrors from `_AXUIElementGetWindow` separately from mismatches (#2, #10).
    private func compareWindowStrict(_ lhs: AXUIElement,
                                     _ rhs: AXUIElement,
                                     expectedID: CGWindowID?,
                                     deadline: TimeInterval) -> NativeZoomStrictWindowMatch {
        guard applyTimeout(lhs, deadline: deadline) else {
            return .failed(AXError.cannotComplete.rawValue)
        }
        let lhsRead = targeting.lookupCGWindowID(for: lhs)
        if case .failed = lhsRead {
            return NativeZoomPlanner.compareWindowIDs(lhs: lhsRead, rhs: .unavailable, expectedID: expectedID)
        }
        guard applyTimeout(rhs, deadline: deadline) else {
            return .failed(AXError.cannotComplete.rawValue)
        }
        let rhsRead = targeting.lookupCGWindowID(for: rhs)
        return NativeZoomPlanner.compareWindowIDs(lhs: lhsRead, rhs: rhsRead, expectedID: expectedID)
    }

    func focusTargetWindow(_ target: NativeZoomResolvedWindow, shouldContinue: @escaping () -> Bool) {
        guard shouldContinue() else { return }
        // Fast WindowServer focus (non-blocking, no remote AX raise on main RunLoop #4, #8).
        if let wid = target.windowID, wid > 0, GLDWFocusWindow(target.pid, wid) {
            return
        }
        let pid = target.pid
        DispatchQueue.main.async {
            guard shouldContinue() else { return }
            NSRunningApplication(processIdentifier: pid)?.activate(options: .activateIgnoringOtherApps)
        }
    }

    func performWindowBoundAction(path: NativeZoomPath,
                                  validatedButtonHandle: AnyObject?,
                                  on target: NativeZoomResolvedWindow,
                                  deadline: TimeInterval) -> NativeZoomActionOutcome {
        let timeoutErr = AXError.cannotComplete.rawValue
        guard let w = target.element, applyTimeout(w, deadline: deadline) else {
            return NativeZoomActionOutcome(result: .cannotComplete(path, axError: timeoutErr), rawAXError: timeoutErr)
        }
        let err: AXError
        switch path {
        case .zoomButtonAXPress, .zoomButtonAXZoomWindow:
            // Use the EXACT validated button handle from inspection AND confirm it was not replaced (#6).
            guard let validatedBtn = axElement(validatedButtonHandle) else {
                return NativeZoomActionOutcome(result: .unsupported(.noSupportedPath), rawAXError: nil)
            }
            guard applyTimeout(w, deadline: deadline) else {
                return NativeZoomActionOutcome(result: .cannotComplete(path, axError: timeoutErr), rawAXError: timeoutErr)
            }
            var currentBtnRef: CFTypeRef?
            let checkErr = AXUIElementCopyAttributeValue(w, kAXZoomButtonAttribute as CFString, &currentBtnRef)
            guard checkErr == .success, let currentBtn = axElement(currentBtnRef), CFEqual(currentBtn, validatedBtn) else {
                if checkErr != .success {
                    return NativeZoomActionOutcome(result: NativeZoomPlanner.mapAXResult(checkErr, path: path), rawAXError: checkErr.rawValue)
                }
                return NativeZoomActionOutcome(result: .targetChanged, rawAXError: nil)
            }
            guard applyTimeout(validatedBtn, deadline: deadline) else {
                return NativeZoomActionOutcome(result: .cannotComplete(path, axError: timeoutErr), rawAXError: timeoutErr)
            }
            let action: CFString = (path == .zoomButtonAXZoomWindow) ? ("AXZoomWindow" as CFString) : (kAXPressAction as CFString)
            err = AXUIElementPerformAction(validatedBtn, action)

        case .windowAXZoomWindow:
            err = AXUIElementPerformAction(w, "AXZoomWindow" as CFString)

        case .axWindowMenu:
            return NativeZoomActionOutcome(result: .unsupported(.noSupportedPath), rawAXError: nil)
        }
        return NativeZoomActionOutcome(result: NativeZoomPlanner.mapAXResult(err, path: path), rawAXError: err.rawValue)
    }

    func performMenuZoomAction(_ itemHandle: AnyObject?,
                               on target: NativeZoomResolvedWindow,
                               deadline: TimeInterval) -> NativeZoomActionOutcome {
        let timeoutErr = AXError.cannotComplete.rawValue
        guard let item = axElement(itemHandle), applyTimeout(item, deadline: deadline) else {
            return NativeZoomActionOutcome(result: .cannotComplete(.axWindowMenu, axError: timeoutErr), rawAXError: timeoutErr)
        }
        let err = AXUIElementPerformAction(item, kAXPressAction as CFString)
        return NativeZoomActionOutcome(result: NativeZoomPlanner.mapAXResult(err, path: .axWindowMenu), rawAXError: err.rawValue)
    }

    func readFrame(of target: NativeZoomResolvedWindow, deadline: TimeInterval) -> CGRect? {
        guard let w = target.element else { return nil }
        return readFrame(ofElement: w, deadline: deadline)
    }

    func readFullscreenState(of target: NativeZoomResolvedWindow, deadline: TimeInterval) -> NativeZoomBoolRead {
        guard let w = target.element else { return .failed(AXError.cannotComplete.rawValue) }
        return readBool(w, "AXFullScreen" as CFString, deadline: deadline)
    }

    // MARK: Private AX helpers (all enforce remaining deadline budget before every IPC #4)

    private func axElement(_ ref: CFTypeRef?) -> AXUIElement? {
        guard let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(ref, to: AXUIElement.self)
    }

    private func axValue(_ ref: CFTypeRef?) -> AXValue? {
        guard let ref, CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        return unsafeBitCast(ref, to: AXValue.self)
    }

    private func readFrame(ofElement w: AXUIElement, deadline: TimeInterval) -> CGRect? {
        guard applyTimeout(w, deadline: deadline) else { return nil }
        var pr: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &pr) == .success,
              applyTimeout(w, deadline: deadline) else { return nil }
        var sr: CFTypeRef?
        guard AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &sr) == .success else { return nil }
        guard let pv = axValue(pr), let sv = axValue(sr) else { return nil }
        var pos = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(pv, .cgPoint, &pos), AXValueGetValue(sv, .cgSize, &size) else { return nil }
        return CGRect(origin: pos, size: size)
    }

    private func readBool(_ el: AXUIElement, _ attr: CFString, deadline: TimeInterval) -> NativeZoomBoolRead {
        guard applyTimeout(el, deadline: deadline) else { return .failed(AXError.cannotComplete.rawValue) }
        var ref: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(el, attr, &ref)
        if err == .success {
            if let b = ref as? Bool { return .value(b) }
            if let n = ref as? NSNumber { return .value(n.boolValue) }
            return .absent
        }
        if err == .attributeUnsupported || err == .noValue { return .absent }
        return .failed(err.rawValue)
    }

    private func readSettable(_ el: AXUIElement, _ attr: CFString, deadline: TimeInterval) -> NativeZoomBoolRead {
        guard applyTimeout(el, deadline: deadline) else { return .failed(AXError.cannotComplete.rawValue) }
        var settable: DarwinBoolean = false
        let err = AXUIElementIsAttributeSettable(el, attr, &settable)
        if err == .success { return .value(settable.boolValue) }
        if err == .attributeUnsupported || err == .noValue { return .absent }
        return .failed(err.rawValue)
    }

    private func readString(_ el: AXUIElement, _ attr: CFString, deadline: TimeInterval) -> NativeZoomStringRead {
        guard applyTimeout(el, deadline: deadline) else { return .failed(AXError.cannotComplete.rawValue) }
        var ref: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(el, attr, &ref)
        if err == .success {
            if let s = ref as? String { return .value(s) }
            if let a = ref as? NSAttributedString { return .value(a.string) }
            return .absent
        }
        if err == .attributeUnsupported || err == .noValue { return .absent }
        return .failed(err.rawValue)
    }

    private func readActionNames(_ el: AXUIElement, deadline: TimeInterval) -> [String] {
        guard applyTimeout(el, deadline: deadline) else { return [] }
        var ref: CFArray?
        guard AXUIElementCopyActionNames(el, &ref) == .success,
              let names = ref as? [String] else { return [] }
        return names
    }

    private func axChildren(_ el: AXUIElement, deadline: TimeInterval) -> [AXUIElement] {
        guard applyTimeout(el, deadline: deadline) else { return [] }
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &ref) == .success,
              let list = ref as? [AXUIElement] else { return [] }
        return list
    }

    private func axMenuForBarItem(_ item: AXUIElement, deadline: TimeInterval) -> AXUIElement? {
        if let sub = axChildren(item, deadline: deadline).first(where: { child in
            if case .value(let r) = readString(child, kAXRoleAttribute as CFString, deadline: deadline) { return r == (kAXMenuRole as String) }
            return false
        }) {
            return sub
        }
        guard applyTimeout(item, deadline: deadline) else { return nil }
        var ref: CFTypeRef?
        if AXUIElementCopyAttributeValue(item, "AXMenu" as CFString, &ref) == .success {
            return axElement(ref)
        }
        return nil
    }
}
