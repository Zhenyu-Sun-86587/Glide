import Foundation

extension GLDTouchPoint {
    init(identifier: Int32, state: Int32, x: Float, y: Float, vx: Float, vy: Float, size: Float) {
        self.init(identifier: identifier, state: state, x: x, y: y, vx: vx, vy: vy, size: size, pressure: 0)
    }
}

// ─────────────────────────────────────────────
// MARK: - MultitouchBridge
// ─────────────────────────────────────────────

final class MultitouchBridge {

    static let shared = MultitouchBridge()
    private init() {}

    private(set) var isRunning = false

    private var recording = false

    // MARK: Start

    func start(callback: @escaping GLDTFrameCallback, recording: Bool = false) {
        guard !isRunning else { return }
        // An opaque value copied by the C callback before it releases its lock.
        // An in-flight callback keeps its original generation across a restart.
        let context = UnsafeMutableRawPointer(bitPattern: UInt(TouchTracker.currentBridgeGeneration()))
        if GLDTStart(callback, context) {
            self.recording = recording
            isRunning = true
            updateMinimumContactCount()
            AppLogger.debug("[MT] Started C-Bridge")
        } else {
            AppLogger.diagnostic("[MT] Failed to start C-Bridge. Status: \(GLDTGetLastStartStatus())")
        }
    }

    // MARK: Stop

    func stop() {
        guard isRunning else { return }
        GLDTStop()
        isRunning = false
        recording = false
        AppLogger.diagnostic("[MT] Stopped C-Bridge")
    }

    // MARK: Recovery

    /// Whether the trackpad is still actually feeding the bridge. `isRunning` only
    /// records that Glide asked for a device; this asks the device.
    var isDeviceRunning: Bool { GLDTIsDeviceRunning() }

    /// Acquires a new device. The old handle can outlive the hardware it stood for
    /// across a sleep/wake cycle, so recovery means replacing it rather than
    /// starting it again.
    func restart(callback: @escaping GLDTFrameCallback) {
        stop()
        start(callback: callback)
        AppLogger.diagnostic("[MT] Rebuilt device (running: \(isDeviceRunning))")
    }

    // MARK: Frame gating

    /// Coordinates TrackPoint, Edge Controls, surface-feel, and active low-finger
    /// discrete gesture rule requirements so none overrides the other.
    func updateClickFeedback() {
        if recording { GLDTSetClickFeedbackMask(0); return }
        var mask: UInt32 = 0
        if Settings.shared.hapticFeedbackEnabled {
            for rule in Settings.shared.rules where rule.isActive && !rule.isKeyboardBinding &&
                (3...5).contains(rule.fingers) && (rule.direction == .click || rule.direction == .forceClick) {
                if Haptic.patternForRule(rule) != .none { mask |= 1 << rule.fingers }
            }
        }
        GLDTSetClickFeedbackMask(mask)
    }

    func updateMinimumContactCount() {
        updateClickFeedback()
        if recording {
            GLDTSetMinimumContactCount(1, true, 0, 0, false)
            return
        }
        let trackPointActive = Settings.shared.trackPoint.enabled
        let edgeControlsActive = Settings.shared.edgeControls.enabled && (
            Settings.shared.edgeControls.topEdge != .none ||
            Settings.shared.edgeControls.bottomEdge != .none ||
            Settings.shared.edgeControls.leftEdge != .none ||
            Settings.shared.edgeControls.rightEdge != .none ||
            (Settings.shared.edgeControls.splitTop && Settings.shared.edgeControls.topEdgeSecondary != .none) ||
            (Settings.shared.edgeControls.splitBottom && Settings.shared.edgeControls.bottomEdgeSecondary != .none) ||
            (Settings.shared.edgeControls.splitLeft && Settings.shared.edgeControls.leftEdgeSecondary != .none) ||
            (Settings.shared.edgeControls.splitRight && Settings.shared.edgeControls.rightEdgeSecondary != .none)
        )
        let feel = Settings.shared.surfaceFeel
        let surfaceFeelActive = feel.enabled && (
            Settings.shared.hapticFeedbackEnabled || feel.soundEnabled
        )
        let surfaceFeelNeedsOne = surfaceFeelActive && (feel.contactScope == .both || feel.contactScope == .cursor)
        let surfaceFeelNeedsTwo = surfaceFeelActive && feel.contactScope == .scroll

        let existingFloor = (trackPointActive || edgeControlsActive || surfaceFeelNeedsOne) ? 1 : (surfaceFeelNeedsTwo ? 2 : 3)
        let caps = GestureRuleResolver.discreteGestureCapabilities()
        var radialMask: UInt32 = 0
        if caps.needsTwoFingerPinch { radialMask |= 1 << 2 }
        if caps.needsThreeFingerPinch { radialMask |= 1 << 3 }
        for n in 4...5 {
            if let directions = caps.chords[n], directions.contains(.pinch) || directions.contains(.spread) {
                radialMask |= 1 << n
            }
        }
        var rotationMask: UInt32 = 0
        for (count, directions) in caps.chords where directions.contains(.rotateLeft) || directions.contains(.rotateRight) {
            rotationMask |= 1 << count
        }
        GLDTSetMinimumContactCount(Int32(min(existingFloor, caps.minimumRequiredFingers ?? 3)), caps.isActive,
                                   radialMask, rotationMask, !caps.chords.isEmpty || caps.drawings[2] != nil)
    }
    // MARK: - System Response Control

    /// Hardware force response and Taptic actuator system feedback.
    /// Setting this false silences the native physical click sound/vibration
    /// so Glide can deliver pure synthesized haptics without crunch.
    var isSystemResponseEnabled: Bool {
        get { GLDTGetSystemResponseEnabled() }
        set { _ = GLDTSetSystemResponseEnabled(newValue) }
    }

    // MARK: - Hardware Button State Callback

    /// Connects to MultitouchSupport MTRegisterButtonStateCallback for zero-latency
    /// mechanical/Taptic click detection.
    func setButtonStateCallback(_ callback: @escaping GLDTButtonStateCallback) {
        GLDTSetButtonStateCallback(callback, nil)
    }

    /// Last reported hardware button state (1 = pressed, 0 = released).
    var lastButtonState: Int32 {
        GLDTGetLastButtonState()
    }

    /// Sets the simulated button state for test harnesses.
    func setLastButtonStateForTest(_ state: Int32) {
        GLDTSetLastButtonStateForTest(state)
    }
}
