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
        if let pattern = rule.hapticPattern {
            return pattern == .none ? .silent : .pattern(pattern)
        }
        return .forceDetent
    }

    static func forHardwareForce(_ rule: GestureRule) {
        switch resolveHardwareForceFeedback(for: rule, masterEnabled: Settings.shared.hapticFeedbackEnabled) {
        case .silent:
            return
        case .forceDetent:
            HapticEngine.shared.playForceDetent()
        case .pattern(let pattern):
            HapticEngine.shared.playDeviceBound(pattern)
        }
    }

    /// Rule-aware entry point: per-gesture override wins, else the pattern
    /// assigned to the action's category.
    static func forRule(_ rule: GestureRule) {
        if let pattern = rule.hapticPattern {
            HapticEngine.shared.play(pattern)
        } else {
            forAction(rule.action)
        }
    }

    static func forAction(_ action: GestureAction) {
        switch action {
        case .doNothing:
            return
        case .quitApp, .forceQuitApp, .quitFrontmost, .closeWindow, .emptyTrash:
            HapticEngine.shared.play(event: .destructiveAction)
        case .minimizeWindow, .minimizeAllApps, .restoreMinimizedApps,
             .maximizeWindow, .restoreWindow, .nativeZoom,
             .enterFullscreen, .exitFullscreen, .toggleFullscreen,
             .snapLeft, .snapRight, .snapTopLeft, .snapTopRight,
             .snapBottomLeft, .snapBottomRight, .centerWindow, .moveNextDisplay:
            HapticEngine.shared.play(event: .windowAction)
        default:
            HapticEngine.shared.play(event: .otherAction)
        }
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
            let line = "[\(timestampFormatter.string(from: date))] \(body)"
            print(line)
            appendLineLocked(line + "\n")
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
        diagnostic("[Diag] \(reason) | Glide \(version) | AX=\(AXIsProcessTrusted()) | engineRunning=\(GestureEngine.shared.isRunning)")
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
        fileQueue.sync {
            do {
                let fm = FileManager.default
                try fm.createDirectory(at: logDirectoryURL, withIntermediateDirectories: true)
                let backup = logDirectoryURL.appendingPathComponent("debug.log.old")
                if fm.fileExists(atPath: backup.path) { try fm.removeItem(at: backup) }
                try "".write(to: logFileURL, atomically: true, encoding: .utf8)
                return true
            } catch { return false }
        }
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

    private static func appendLineLocked(_ line: String) {
        let fm = FileManager.default
        let dir = logDirectoryURL
        let url = logFileURL
        do {
            if !fm.fileExists(atPath: dir.path) {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            if let attrs = try? fm.attributesOfItem(atPath: url.path),
               let size = attrs[.size] as? UInt64,
               size >= maxLogBytes {
                let backup = dir.appendingPathComponent("debug.log.old")
                try? fm.removeItem(at: backup)
                try? fm.moveItem(at: url, to: backup)
            }
            let data = Data(line.utf8)
            if fm.fileExists(atPath: url.path) {
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } else {
                try data.write(to: url, options: .atomic)
            }
        } catch {
            // Avoid recursive logging on disk failure.
        }
    }
}
