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
    private var nativeZoomRequestCounter: UInt64 = 0
    private var pendingNativeZoomWorkItem: DispatchWorkItem?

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
        let cgPt  = quartzPoint(from: location ?? NSEvent.mouseLocation)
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
            let targetID = (win[kCGWindowNumber as String] as? NSNumber).map { CGWindowID($0.uint32Value) }
            let appEl = AXUIElementCreateApplication(pid)
            var wRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &wRef) == .success,
                  let windows = wRef as? [AXUIElement] else { continue }
            if let targetID, let exact = windows.first(where: { cgWindowID(for: $0) == targetID }) {
                return exact
            }
            let boundsMatches = windows.filter { w in
                guard let f = axFrame(w) else { return false }
                return abs(f.minX - rect.minX) < 20 && abs(f.minY - rect.minY) < 20
                    && abs(f.width - rect.width) < 24 && abs(f.height - rect.height) < 24
            }
            if boundsMatches.count == 1 { return boundsMatches[0] }
            for w in windows {
                if let f = axFrame(w), abs(f.minX - rect.minX) < 20, abs(f.minY - rect.minY) < 20 { return w }
            }
            if windows.count == 1 { return windows[0] }
        }
        return nil
    }

    /// Captures the intended fullscreen target at press onset before a forwarded native click
    /// can shift focus. Honors `windowTargetingMode`, skipping Glide's own unsupported panels
    /// when a valid target exists via the secondary lookup.
    func captureFullscreenTarget() -> AXUIElement? {
        resolveFullscreenTarget().window
    }

    /// Captures the intended target window at press onset for fullscreen or native zoom actions.
    func captureWindowTarget(preferFullscreenSupport: Bool) -> AXUIElement? {
        if preferFullscreenSupport {
            return resolveFullscreenTarget().window
        }
        return resolveNativeZoomTarget().window
    }

    private func resolveNativeZoomTarget(capturedTarget: AXUIElement? = nil) -> (window: AXUIElement?, source: String) {
        if let capturedTarget, isLiveAXWindow(capturedTarget) {
            return (capturedTarget, "captured")
        }
        let focused = focusedWindow()
        let underCursor = windowAtCursor()
        switch Settings.shared.windowTargetingMode {
        case .focusedThenCursor:
            if let focused, isLiveAXWindow(focused) { return (focused, "focused") }
            if let underCursor, isLiveAXWindow(underCursor) { return (underCursor, "cursor_fallback") }
            return (focused ?? underCursor, focused != nil ? "focused_unverified" : (underCursor != nil ? "cursor_unverified" : "none"))
        case .cursorThenFocused:
            if let underCursor, isLiveAXWindow(underCursor) { return (underCursor, "cursor") }
            if let focused, isLiveAXWindow(focused) { return (focused, "focused_fallback") }
            return (underCursor ?? focused, underCursor != nil ? "cursor_unverified" : (focused != nil ? "focused_unverified" : "none"))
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

    /// Invokes macOS native Window Zoom on the resolved target window (honoring
    /// `windowTargetingMode`). Executes at most ONE verified native zoom path per
    /// invocation, never falls back to fullscreen (`AXFullScreenButton` / `AXFullScreen`)
    /// or manual frame writes (`AXPosition` / `AXSize`), and returns an explicit
    /// diagnostic outcome on unsupported or failed paths.
    @discardableResult
    func performNativeZoom(capturedTarget: AXUIElement? = nil,
                           completion: ((NativeZoomResult) -> Void)? = nil) -> NativeZoomResult {
        nativeZoomRequestCounter &+= 1
        let reqID = nativeZoomRequestCounter
        pendingNativeZoomWorkItem?.cancel()
        pendingNativeZoomWorkItem = nil

        guard AXIsProcessTrusted() else {
            let result: NativeZoomResult = .permissionDenied
            logNativeZoom(reqID: reqID, window: nil, source: "none", inspection: nil, result: result, beforeFrame: nil)
            completion?(result)
            return result
        }

        let resolved = resolveNativeZoomTarget(capturedTarget: capturedTarget)
        guard let window = resolved.window else {
            let result: NativeZoomResult = .unsupported(.noTargetWindow)
            logNativeZoom(reqID: reqID, window: nil, source: resolved.source, inspection: nil, result: result, beforeFrame: nil)
            completion?(result)
            return result
        }

        var pid: pid_t = 0
        AXUIElementGetPid(window, &pid)
        guard pid > 0 else {
            let result: NativeZoomResult = .unsupported(.noTargetWindow)
            logNativeZoom(reqID: reqID, window: window, source: resolved.source, inspection: nil, result: result, beforeFrame: nil)
            completion?(result)
            return result
        }

        AXUIElementSetMessagingTimeout(window, 0.2)
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.2)

        let beforeFrame = Settings.shared.debugLoggingEnabled ? axFrame(window) : nil
        let context = inspectNativeZoomTarget(window: window, axApp: axApp, pid: pid)
        let plan = NativeZoomPlanner.plan(from: context.inspection)

        switch plan {
        case .fail(let result):
            logNativeZoom(reqID: reqID, window: window, source: resolved.source,
                          inspection: context.inspection, result: result, beforeFrame: beforeFrame)
            completion?(result)
            return result

        case .execute(let path):
            let result = executeNativeZoom(path: path, window: window,
                                           zoomButton: context.zoomButton,
                                           menuItem: context.menuItem)
            logNativeZoom(reqID: reqID, window: window, source: resolved.source,
                          inspection: context.inspection, result: result, beforeFrame: beforeFrame)
            completion?(result)
            return result

        case .focusThenExecuteMenu:
            // Background or sibling window under cursor: focus the exact target window
            // asynchronously (no RunLoop blocking), then verify window identity before
            // invoking Window > Zoom so we never zoom a sibling window of the same app.
            let targetWindowID = cgWindowID(for: window)
            focus(window: window)
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.nativeZoomRequestCounter == reqID else { return }
                self.pendingNativeZoomWorkItem = nil
                let outcome = self.completeDeferredMenuZoom(
                    window: window,
                    expectedWindowID: targetWindowID,
                    pid: pid,
                    source: "\(resolved.source)+focused",
                    reqID: reqID,
                    beforeFrame: beforeFrame
                )
                completion?(outcome)
            }
            pendingNativeZoomWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
            return .deferredFocusVerification
        }
    }

    private func completeDeferredMenuZoom(window: AXUIElement,
                                          expectedWindowID: CGWindowID?,
                                          pid: pid_t,
                                          source: String,
                                          reqID: UInt64,
                                          beforeFrame: CGRect?) -> NativeZoomResult {
        guard AXIsProcessTrusted() else {
            let r: NativeZoomResult = .permissionDenied
            logNativeZoom(reqID: reqID, window: window, source: source, inspection: nil, result: r, beforeFrame: beforeFrame)
            return r
        }
        AXUIElementSetMessagingTimeout(window, 0.2)
        guard isLiveAXWindow(window) else {
            let r: NativeZoomResult = .targetChanged
            logNativeZoom(reqID: reqID, window: window, source: source, inspection: nil, result: r, beforeFrame: beforeFrame)
            return r
        }
        if let expectedWindowID, cgWindowID(for: window) != expectedWindowID {
            let r: NativeZoomResult = .targetChanged
            logNativeZoom(reqID: reqID, window: window, source: source, inspection: nil, result: r, beforeFrame: beforeFrame)
            return r
        }
        if axBool(window, attribute: "AXFullScreen" as CFString) == true {
            let r: NativeZoomResult = .unsupported(.fullscreenWindow)
            logNativeZoom(reqID: reqID, window: window, source: source, inspection: nil, result: r, beforeFrame: beforeFrame)
            return r
        }
        if axBool(window, attribute: kAXMinimizedAttribute as CFString) == true {
            let r: NativeZoomResult = .unsupported(.minimizedWindow)
            logNativeZoom(reqID: reqID, window: window, source: source, inspection: nil, result: r, beforeFrame: beforeFrame)
            return r
        }

        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.2)
        guard isTargetWindowActiveForMenu(window, axApp: axApp, pid: pid) else {
            let r: NativeZoomResult = .targetChanged
            logNativeZoom(reqID: reqID, window: window, source: source, inspection: nil, result: r, beforeFrame: beforeFrame)
            return r
        }

        guard let menuItem = findNativeZoomMenuItem(in: axApp, requireEnabled: true)?.element else {
            let r: NativeZoomResult = .unsupported(.noSupportedPath)
            logNativeZoom(reqID: reqID, window: window, source: source, inspection: nil, result: r, beforeFrame: beforeFrame)
            return r
        }

        let result = executeNativeZoom(path: .axWindowMenu, window: window, zoomButton: nil, menuItem: menuItem)
        logNativeZoom(reqID: reqID, window: window, source: source, inspection: nil, result: result, beforeFrame: beforeFrame)
        return result
    }

    private struct NativeZoomRuntimeContext {
        let inspection: NativeZoomInspection
        let zoomButton: AXUIElement?
        let menuItem: AXUIElement?
    }

    private func inspectNativeZoomTarget(window: AXUIElement, axApp: AXUIElement, pid: pid_t) -> NativeZoomRuntimeContext {
        let role = axRole(window)
        let isFullscreen = axBool(window, attribute: "AXFullScreen" as CFString)
        let isMinimized = axBool(window, attribute: kAXMinimizedAttribute as CFString)
        let windowActions = axActionNames(window)

        var zoomBtnRef: CFTypeRef?
        let zoomBtn: AXUIElement? = (AXUIElementCopyAttributeValue(window, kAXZoomButtonAttribute as CFString, &zoomBtnRef) == .success)
            ? axElement(from: zoomBtnRef) : nil

        var fsBtnRef: CFTypeRef?
        let fsBtn: AXUIElement? = (AXUIElementCopyAttributeValue(window, "AXFullScreenButton" as CFString, &fsBtnRef) == .success)
            ? axElement(from: fsBtnRef) : nil

        let zoomButtonInfo: NativeZoomButtonInspection? = zoomBtn.map { btn in
            AXUIElementSetMessagingTimeout(btn, 0.2)
            let sameAsFS = fsBtn.map { CFEqual(btn, $0) } ?? false
            return NativeZoomButtonInspection(
                subrole: axSubrole(btn),
                enabled: axBool(btn, attribute: kAXEnabledAttribute as CFString),
                actions: axActionNames(btn),
                isSameAsFullscreenButton: sameAsFS
            )
        }

        let confirmedForMenu = isTargetWindowActiveForMenu(window, axApp: axApp, pid: pid)
        let menuCandidate = findNativeZoomMenuItem(in: axApp, requireEnabled: confirmedForMenu)
        let hasEnabledZoomMenu = menuCandidate?.enabled == true
        let canAttemptMenuFocus = !confirmedForMenu && menuCandidate != nil

        let inspection = NativeZoomInspection(
            trusted: true,
            hasTargetWindow: true,
            role: role,
            isFullscreen: isFullscreen,
            isMinimized: isMinimized,
            windowActions: windowActions,
            zoomButton: zoomButtonInfo,
            hasEnabledZoomMenuItem: hasEnabledZoomMenu,
            isTargetConfirmedFocusedForMenu: confirmedForMenu,
            canAttemptMenuFocus: canAttemptMenuFocus
        )
        return NativeZoomRuntimeContext(
            inspection: inspection,
            zoomButton: zoomBtn,
            menuItem: menuCandidate?.element
        )
    }

    private func executeNativeZoom(path: NativeZoomPath,
                                   window: AXUIElement,
                                   zoomButton: AXUIElement?,
                                   menuItem: AXUIElement?) -> NativeZoomResult {
        let err: AXError
        switch path {
        case .zoomButtonAXZoomWindow:
            guard let zoomButton else { return .unsupported(.noSupportedPath) }
            err = AXUIElementPerformAction(zoomButton, "AXZoomWindow" as CFString)
        case .windowAXZoomWindow:
            err = AXUIElementPerformAction(window, "AXZoomWindow" as CFString)
        case .zoomButtonAXPress:
            guard let zoomButton else { return .unsupported(.noSupportedPath) }
            err = AXUIElementPerformAction(zoomButton, kAXPressAction as CFString)
        case .axWindowMenu:
            guard let menuItem else { return .unsupported(.noSupportedPath) }
            AXUIElementSetMessagingTimeout(menuItem, 0.2)
            err = AXUIElementPerformAction(menuItem, kAXPressAction as CFString)
        }
        return NativeZoomPlanner.mapAXResult(err, path: path)
    }

    private func isTargetWindowActiveForMenu(_ window: AXUIElement, axApp: AXUIElement, pid: pid_t) -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        let appFocused = axWindowAttribute(axApp, kAXFocusedWindowAttribute as CFString)
        let appMain = axWindowAttribute(axApp, kAXMainWindowAttribute as CFString)
        if let appFocused {
            guard sameAXWindow(appFocused, window) else { return false }
            if let appMain, !sameAXWindow(appMain, window) { return false }
            return true
        }
        if let appMain {
            return sameAXWindow(appMain, window)
        }
        return false
    }

    private func axWindowAttribute(_ axApp: AXUIElement, _ attr: CFString) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, attr, &ref) == .success else { return nil }
        return axElement(from: ref)
    }

    private func sameAXWindow(_ lhs: AXUIElement, _ rhs: AXUIElement) -> Bool {
        if CFEqual(lhs, rhs) { return true }
        if let idL = cgWindowID(for: lhs), let idR = cgWindowID(for: rhs) {
            return idL == idR
        }
        return false
    }

    private func findNativeZoomMenuItem(in axApp: AXUIElement,
                                        requireEnabled: Bool) -> (element: AXUIElement, enabled: Bool)? {
        var menuBarRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXMenuBarAttribute as CFString, &menuBarRef) == .success,
              let menuBar = axElement(from: menuBarRef) else { return nil }

        for barChild in axChildren(menuBar).prefix(24) {
            guard NativeZoomMenuMatcher.isWindowMenuTitle(axString(barChild, attribute: kAXTitleAttribute as CFString)) else {
                continue
            }
            let menu: AXUIElement?
            if axRole(barChild) == (kAXMenuRole as String) {
                menu = barChild
            } else {
                menu = axMenuForBarItem(barChild)
            }
            guard let menu else { continue }

            for item in axChildren(menu).prefix(64) {
                guard axRole(item) == (kAXMenuItemRole as String) else { continue }
                guard NativeZoomMenuMatcher.isZoomMenuItemTitle(axString(item, attribute: kAXTitleAttribute as CFString)) else {
                    continue
                }
                if hasAXSubmenu(item) { continue }
                let enabled = axBool(item, attribute: kAXEnabledAttribute as CFString) ?? true
                if requireEnabled && !enabled { continue }
                let actions = axActionNames(item)
                guard actions.contains(kAXPressAction as String) else { continue }
                return (item, enabled)
            }
        }
        return nil
    }

    private func axChildren(_ element: AXUIElement) -> [AXUIElement] {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &ref) == .success,
              let list = ref as? [AXUIElement] else { return [] }
        return list
    }

    private func hasAXSubmenu(_ element: AXUIElement) -> Bool {
        axChildren(element).contains { axRole($0) == (kAXMenuRole as String) }
    }

    private func axMenuForBarItem(_ item: AXUIElement) -> AXUIElement? {
        if let sub = axChildren(item).first(where: { axRole($0) == (kAXMenuRole as String) }) { return sub }
        var ref: CFTypeRef?
        if AXUIElementCopyAttributeValue(item, "AXMenu" as CFString, &ref) == .success {
            return axElement(from: ref)
        }
        return nil
    }

    private func axActionNames(_ element: AXUIElement) -> [String] {
        var ref: CFArray?
        guard AXUIElementCopyActionNames(element, &ref) == .success,
              let names = ref as? [String] else { return [] }
        return names
    }

    private func logNativeZoom(reqID: UInt64,
                               window: AXUIElement?,
                               source: String,
                               inspection: NativeZoomInspection?,
                               result: NativeZoomResult,
                               beforeFrame: CGRect?) {
        guard Settings.shared.debugLoggingEnabled else { return }
        let token = window.map { String(format: "%04x", abs(windowKey(for: $0).identity) & 0xFFFF) } ?? "none"
        let zbDesc: String = {
            guard let zb = inspection?.zoomButton else { return "none" }
            return "sub=\(zb.subrole ?? "nil")/en=\(zb.enabled.map(String.init) ?? "nil")/sameFS=\(zb.isSameAsFullscreenButton)/acts=\(zb.actions.joined(separator: ","))"
        }()
        let frameDesc = beforeFrame.map {
            String(format: "%.0f,%.0f %.0fx%.0f", $0.minX, $0.minY, $0.width, $0.height)
        } ?? "n/a"
        AppLogger.diagnostic("[Window] nativeZoom req=#\(reqID) win=\(token) src=\(source) zb=[\(zbDesc)] result=\(result) before=[\(frameDesc)]")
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

    private func cgWindowID(for window: AXUIElement) -> CGWindowID? {
        var windowID: UInt32 = 0
        return _AXUIElementGetWindow(window, &windowID) == .success ? windowID : nil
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

    private func globalScreenMaxY() -> CGFloat {
        NSScreen.screens.map(\.frame.maxY).max() ?? NSScreen.main?.frame.maxY ?? 0
    }

    private func quartzPoint(from cocoaPoint: CGPoint) -> CGPoint {
        CGPoint(x: cocoaPoint.x, y: globalScreenMaxY() - cocoaPoint.y)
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
// MARK: - Native Window Zoom Planner (pure, unit-testable)
// ─────────────────────────────────────────────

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
    case noSupportedPath    = "no_supported_path"
}

enum NativeZoomResult: Equatable, CustomStringConvertible {
    case performed(NativeZoomPath)
    case deferredFocusVerification
    case unsupported(NativeZoomUnsupportedReason)
    case permissionDenied
    case targetChanged
    case cannotComplete(NativeZoomPath, axError: Int32)

    var description: String {
        switch self {
        case .performed(let path):              return "performed(\(path.rawValue))"
        case .deferredFocusVerification:        return "deferred_focus_verification"
        case .unsupported(let reason):          return "unsupported(\(reason.rawValue))"
        case .permissionDenied:                 return "permission_denied"
        case .targetChanged:                    return "target_changed"
        case .cannotComplete(let path, let e):  return "cannot_complete(\(path.rawValue),axErr=\(e))"
        }
    }
}

struct NativeZoomButtonInspection: Equatable {
    let subrole: String?
    let enabled: Bool?
    let actions: [String]
    let isSameAsFullscreenButton: Bool
}

struct NativeZoomInspection: Equatable {
    let trusted: Bool
    let hasTargetWindow: Bool
    let role: String?
    let isFullscreen: Bool?
    let isMinimized: Bool?
    let windowActions: [String]
    let zoomButton: NativeZoomButtonInspection?
    let hasEnabledZoomMenuItem: Bool
    let isTargetConfirmedFocusedForMenu: Bool
    let canAttemptMenuFocus: Bool
}

enum NativeZoomPlan: Equatable {
    case execute(NativeZoomPath)
    case focusThenExecuteMenu
    case fail(NativeZoomResult)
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

    static func isWindowMenuTitle(_ raw: String?) -> Bool {
        guard let normalized = normalize(raw) else { return false }
        return windowMenuTitles.contains(normalized)
    }

    static func isZoomMenuItemTitle(_ raw: String?) -> Bool {
        guard let normalized = normalize(raw) else { return false }
        return zoomItemTitles.contains(normalized)
    }

    private static func normalize(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }
}

enum NativeZoomPlanner {
    /// Selects at most ONE verified native zoom path from an AX inspection snapshot.
    ///
    /// Hard invariants:
    /// - Never presses `AXFullScreenButton` (or a zoom button identical to it) with `AXPress`.
    /// - Never falls back to fullscreen toggling or manual `AXPosition`/`AXSize` writes.
    /// - Never uses an app's Window › Zoom menu without confirming exact target window focus.
    static func plan(from inspection: NativeZoomInspection) -> NativeZoomPlan {
        guard inspection.trusted else { return .fail(.permissionDenied) }
        guard inspection.hasTargetWindow else { return .fail(.unsupported(.noTargetWindow)) }
        guard inspection.role == (kAXWindowRole as String) else { return .fail(.unsupported(.notAWindow)) }
        if inspection.isFullscreen == true { return .fail(.unsupported(.fullscreenWindow)) }
        if inspection.isMinimized == true { return .fail(.unsupported(.minimizedWindow)) }

        if let zb = inspection.zoomButton {
            if zb.enabled == false {
                return .fail(.unsupported(.zoomButtonDisabled))
            }
            if zb.actions.contains("AXZoomWindow") {
                return .execute(.zoomButtonAXZoomWindow)
            }
            if inspection.windowActions.contains("AXZoomWindow") {
                return .execute(.windowAXZoomWindow)
            }
            if zb.subrole == (kAXZoomButtonSubrole as String),
               !zb.isSameAsFullscreenButton,
               zb.actions.contains(kAXPressAction as String) {
                return .execute(.zoomButtonAXPress)
            }
        } else if inspection.windowActions.contains("AXZoomWindow") {
            return .execute(.windowAXZoomWindow)
        }

        if inspection.isTargetConfirmedFocusedForMenu {
            if inspection.hasEnabledZoomMenuItem {
                return .execute(.axWindowMenu)
            }
            return .fail(.unsupported(.noSupportedPath))
        }

        if inspection.canAttemptMenuFocus {
            return .focusThenExecuteMenu
        }

        return .fail(.unsupported(.noSupportedPath))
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
