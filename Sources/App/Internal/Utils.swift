import Cocoa
import Foundation

// ─────────────────────────────────────────────
// MARK: - Haptic engine
// ─────────────────────────────────────────────

enum HardwareForceHaptic: Equatable {
    case silent
    case forceDetent
    case pattern(HapticPattern)
}

enum Haptic {

    /// Resolves haptic feedback for a hardware-force-threshold trigger (where macOS
    /// suppressed its native stage-2 tactile click, e.g. 2-finger secondary Force Click):
    /// - Master haptics OFF or explicit per-rule `.none` → silent.
    /// - Default rule pattern (`nil`) → one crisp Force Touch detent pulse.
    /// - Explicit custom rule pattern → plays that pattern directly.
    static func resolveHardwareForceFeedback(for rule: GestureRule, masterEnabled: Bool) -> HardwareForceHaptic {
        guard masterEnabled else { return .silent }
        if let pattern = rule.hapticPattern ?? Settings.shared.gestureHapticPattern(cellKey(rule.direction, fingers: rule.fingers)) {
            return pattern == .none ? .silent : .pattern(pattern)
        }
        return .forceDetent
    }

    static func forHardwareForce(_ rule: GestureRule) {
        switch resolveHardwareForceFeedback(for: rule, masterEnabled: Settings.shared.hapticFeedbackEnabled) {
        case .silent:
            return
        case .forceDetent:
            HapticEngine.shared.playForceDetent(level: levelForRule(rule))
        case .pattern(let pattern):
            HapticEngine.shared.playDeviceBound(pattern, level: levelForRule(rule))
        }
    }

    /// Tuning-cell key for a gesture kind × finger count, e.g. "swipe_up_3".
    /// Persisted in config.yaml under `gesture_haptics:` / `haptic_levels:`.
    static func cellKey(_ direction: GestureDirection, fingers: Int) -> String {
        let kind: String
        switch direction {
        case .tap:            kind = "tap"
        case .pinch:          kind = "pinch"
        case .spread:         kind = "spread"
        case .doubleTap:      kind = "double_tap"
        case .tipTapLeft:     kind = "tip_tap_left"
        case .tipTapRight:    kind = "tip_tap_right"
        case .circleClockwise: kind = "circle_cw"
        case .circleCounterclockwise: kind = "circle_ccw"
        case .polyline: kind = "polyline"
        case .recorded: kind = "recorded"
        case .rotateLeft:     kind = "rotate_left"
        case .rotateRight:    kind = "rotate_right"
        case .click:          kind = "click"
        case .forceClick:     kind = "force_click"
        case .tapHold:        kind = "tap_hold"
        case .swipeLeftRight: kind = "swipe_left_right"
        case .swipeUpDown:    kind = "swipe_up_down"
        case .swipeLeft:      kind = "swipe_left"
        case .swipeRight:     kind = "swipe_right"
        case .swipeUp:        kind = "swipe_up"
        case .swipeDown:      kind = "swipe_down"
        }
        return "\(kind)_\(fingers)"
    }

    /// Pattern resolution: the gesture's own choice, else its Tuning cell
    /// (kind × fingers), else automatic.
    static func patternForRule(_ rule: GestureRule) -> HapticPattern {
        if let pattern = rule.hapticPattern { return pattern }
        if let pattern = Settings.shared.gestureHapticPattern(cellKey(rule.direction, fingers: rule.fingers)) {
            return pattern
        }
        return automaticPattern(for: rule)
    }

    /// What "Automatic" plays: force clicks scale with depth, everything else
    /// follows what the action does.
    static func automaticPattern(for rule: GestureRule) -> HapticPattern {
        if rule.direction == .forceClick {
            return patternForPressure(direction: .forceClick, fingers: rule.fingers)
        }
        return automaticPattern(for: rule.action)
    }

    static func automaticPattern(for action: GestureAction) -> HapticPattern {
        guard let event = event(for: action) else { return .none }
        return Settings.shared.hapticPattern(for: event)
    }

    private static func event(for action: GestureAction) -> HapticEvent? {
        switch action {
        case .doNothing:
            return nil
        case .quitApp, .forceQuitApp, .quitFrontmost, .closeWindow, .emptyTrash:
            return .destructiveAction
        case .snapLeft, .snapRight, .snapTopLeft, .snapTopRight,
             .snapBottomLeft, .snapBottomRight:
            return .windowSnap
        case .minimizeWindow, .minimizeAllApps, .restoreMinimizedApps,
             .maximizeWindow, .restoreWindow, .nativeZoom,
             .enterFullscreen, .exitFullscreen, .toggleFullscreen,
             .centerWindow, .moveNextDisplay:
            return .windowAction
        default:
            return .otherAction
        }
    }

    /// Rule overrides cell, which overrides the action category.
    static func levelForRule(_ rule: GestureRule) -> Double {
        if let level = rule.hapticIntensity { return level }
        let key = cellKey(rule.direction, fingers: rule.fingers)
        if let level = Settings.shared.hapticLevels[key] { return level }
        guard let category = event(for: rule.action) else { return HapticLevel.default }
        return Settings.shared.hapticLevel(for: category.rawValue)
    }

    /// Dynamically scales intensity to match the configured pressure threshold for `fingers`:
    /// higher depth set by the user → stronger haptic pattern.
    static func patternForPressure(direction: GestureDirection, fingers: Int) -> HapticPattern {
        switch direction {
        case .forceClick:
            let raw = Settings.shared.tuning.forceThreshold(fingers: fingers)
            let span = ClickPressure.forceRange.upperBound - ClickPressure.forceRange.lowerBound
            let norm = (raw - ClickPressure.forceRange.lowerBound) / span
            if norm <= 0.33 { return .tap }
            if norm <= 0.67 { return .knock }
            return .heavyImpact

        default:
            return .tap
        }
    }

    /// Rule-aware entry point (see `patternForRule` / `levelForRule`). Clicks, force
    /// clicks and swipes fire at a threshold (pressure / travel), so they play only the
    /// pattern's hit — the build-up belongs to the approach (`GestureEngine.updatePressureHaptic`,
    /// `updateSwipeBuildUp`). Holds and continuous swipes play whole.
    static func forRule(_ rule: GestureRule) {
        let pattern = patternForRule(rule), level = levelForRule(rule)
        let hasBuildUp = rule.direction.hasSpeed || rule.direction == .click || rule.direction == .forceClick
        if rule.fingers >= 3 && hasBuildUp && !rule.continuous {
            HapticEngine.shared.playHit(pattern, level: level)
        } else {
            HapticEngine.shared.play(pattern, level: level)
        }
    }

    /// Continuous-gesture steps: no rule context, so the automatic pattern at the category intensity.
    static func forAction(_ action: GestureAction) {
        if let category = event(for: action) { HapticEngine.shared.play(event: category) }
    }

    static func switcherStep()   { HapticEngine.shared.play(event: .switcherStep) }
    static func switcherOpen()   { HapticEngine.shared.play(event: .switcherOpen) }
    static func switcherCommit() { HapticEngine.shared.play(event: .switcherCommit) }
    static func reciprocal()     { HapticEngine.shared.play(event: .reciprocal) }
}

// ─────────────────────────────────────────────
// MARK: - AppLogger
// ─────────────────────────────────────────────

/// Diagnostic logger gated by `Settings.shared.debugLoggingEnabled` (off by default).
/// Only gesture diagnostics opt in to the shareable file. General debug
/// messages can contain configured keyboard shortcuts, menu paths or script errors.
enum AppLogger {
    private static let fileQueue = DispatchQueue(label: "com.glide.logger", qos: .utility)
    private static let maxLogBytes: UInt64 = 2 * 1024 * 1024 // 2 MB
    private static let file = LogFile(url: logFileURL, limit: maxLogBytes)
    private static var fileLoggingEnabled = false // fileQueue only

    static func setFileLoggingEnabled(_ enabled: Bool) {
        fileQueue.async {
            fileLoggingEnabled = enabled
            if !enabled { file.close() }
        }
    }

    private static let timestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    static var logDirectoryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/Glide", isDirectory: true)
    }

    static var logFileURL: URL {
        logDirectoryURL.appendingPathComponent("debug.log")
    }

    static var logFileDisplayPath: String {
        "~/Library/Logs/Glide/debug.log"
    }

    static func debug(_ message: @autoclosure () -> String) {
        guard Settings.shared.debugLoggingEnabled else { return }
        print(message())
    }

    static func diagnostic(_ message: @autoclosure () -> String) {
        guard Settings.shared.debugLoggingEnabled else { return }
        let body = message()
        let date = Date()
        fileQueue.async {
            guard fileLoggingEnabled else { return }
            let line = "[\(timestampFormatter.string(from: date))] \(body)"
            print(line)
            try? file.append(Data((line + "\n").utf8))
        }
    }

    /// Writes a compact summary of active capabilities and subsystem states
    /// whenever debug logging is turned on or the engine starts with logging on.
    static func logDiagnosticSnapshot(reason: String) {
        guard Settings.shared.debugLoggingEnabled else { return }
        let s = Settings.shared
        let caps = GestureRuleResolver.discreteGestureCapabilities()
        let tp = s.trackPoint
        let ec = s.edgeControls
        let t = s.tuning
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        diagnostic("[Diag] \(reason) | Glide \(version) | AX=\(ControlAccess.hasGlobalControl) | engineRunning=\(GestureEngine.shared.isRunning)")
        diagnostic("[Diag] Discrete caps: tap=\(caps.tapZones.map(\.rawValue).sorted()) hold=\(caps.holdZones.map(\.rawValue).sorted()) click=\(caps.clickZones.map(\.rawValue).sorted()) force1=\(caps.forceClickZones.map(\.rawValue).sorted()) force2=\(caps.twoFingerForceZones.map(\.rawValue).sorted()) pinch2=\(caps.twoFingerPinch) spread2=\(caps.twoFingerSpread) pinch3=\(caps.threeFingerPinch) spread3=\(caps.threeFingerSpread) | cornerW=\(String(format: "%.2f", t.singleFingerCornerWidth)) cornerH=\(String(format: "%.2f", t.singleFingerCornerHeight)) | targetMode=\(s.windowTargetingMode.rawValue)")
        diagnostic("[Diag] TrackPoint: enabled=\(tp.enabled) mode=\(tp.activationMode.rawValue) delay=\(String(format: "%.2f", tp.activationDelay))s move=\(String(format: "%.3f", tp.activationMovement)) doubleTapWin=\(String(format: "%.2f", tp.doubleTapWindow))s | EdgeControls: enabled=\(ec.enabled)")
    }

    static func openLogFile() {
        ensureLogFileExists()
        NSWorkspace.shared.open(logFileURL)
    }

    static func revealLogInFinder() {
        ensureLogFileExists()
        NSWorkspace.shared.activateFileViewerSelecting([logFileURL])
    }

    @discardableResult
    static func copyRecentLogs(maxLines: Int = 250) -> Bool {
        let content: String = fileQueue.sync {
            guard let text = try? String(contentsOf: logFileURL, encoding: .utf8), !text.isEmpty else {
                return ""
            }
            let lines = text.components(separatedBy: "\n")
            return lines.suffix(maxLines).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !content.isEmpty else { return false }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(content, forType: .string)
        return true
    }

    static func clearLog() -> Bool {
        fileQueue.sync { (try? file.clear()) != nil }
    }

    private static func ensureLogFileExists() {
        fileQueue.sync {
            let fm = FileManager.default
            try? fm.createDirectory(at: logDirectoryURL, withIntermediateDirectories: true)
            if !fm.fileExists(atPath: logFileURL.path) {
                let header = "# Glide Debug Log (\(logFileDisplayPath))\n"
                try? header.write(to: logFileURL, atomically: true, encoding: .utf8)
            }
        }
    }

    /// Owned by fileQueue. Tests use a separate directory and the same writer.
    final class LogFile {
        private let url: URL
        private let limit: UInt64
        private var backup: URL { url.appendingPathExtension("old") }
        private var handle: FileHandle?
        private var bytes: UInt64 = 0

        init(url: URL, limit: UInt64) {
            self.url = url
            self.limit = limit
        }

        func close() {
            try? handle?.close()
            handle = nil
            bytes = 0
        }

        func clear() throws {
            close()
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try removeBackup()
            try Data().write(to: url, options: .atomic)
        }

        private func removeBackup() throws {
            if FileManager.default.fileExists(atPath: backup.path) {
                try FileManager.default.removeItem(at: backup)
            }
        }

        private func openForAppend() throws -> FileHandle {
            if let handle { return handle }
            let fm = FileManager.default
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if !fm.fileExists(atPath: url.path) {
                try Data().write(to: url, options: .withoutOverwriting)
            }
            let opened = try FileHandle(forWritingTo: url)
            handle = opened
            bytes = try opened.seekToEnd()
            return opened
        }

        func append(_ data: Data) throws {
            do {
                var writer = try openForAppend()
                if bytes > 0 && bytes + UInt64(data.count) > limit {
                    close()
                    try removeBackup()
                    try FileManager.default.moveItem(at: url, to: backup)
                    writer = try openForAppend()
                }
                try writer.write(contentsOf: data)
                bytes += UInt64(data.count)
            } catch {
                close()
                throw error
            }
        }
    }
}
