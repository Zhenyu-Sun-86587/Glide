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

    // MARK: Start

    func start(callback: @escaping GLDTFrameCallback) {
        guard !isRunning else { return }
        // An opaque value copied by the C callback before it releases its lock.
        // An in-flight callback keeps its original generation across a restart.
        let context = UnsafeMutableRawPointer(bitPattern: UInt(TouchTracker.currentBridgeGeneration()))
        if GLDTStart(callback, context) {
            isRunning = true
            AppLogger.diagnostic("[MT] Started C-Bridge")
        } else {
            AppLogger.diagnostic("[MT] Failed to start C-Bridge. Status: \(GLDTGetLastStartStatus())")
        }
    }

    // MARK: Stop

    func stop() {
        guard isRunning else { return }
        GLDTStop()
        isRunning = false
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
    func updateMinimumContactCount() {
        let trackPointActive = Settings.shared.trackPoint.enabled
        let edgeControlsActive = Settings.shared.edgeControls.enabled && (
            Settings.shared.edgeControls.topEdge != .none ||
            Settings.shared.edgeControls.bottomEdge != .none ||
            Settings.shared.edgeControls.leftEdge != .none ||
            Settings.shared.edgeControls.rightEdge != .none
        )
        let surfaceFeelActive = Settings.shared.surfaceFeel.enabled
        let existingFloor = (trackPointActive || edgeControlsActive || surfaceFeelActive) ? 1 : 3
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
                                   radialMask, rotationMask, !caps.chords.isEmpty)
    }
}
