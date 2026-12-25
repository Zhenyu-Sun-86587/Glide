import Cocoa

// A separate bridge callback prevents any normal gesture, edge slider or
// TrackPoint action from receiving the stroke being taught to Glide.
private let recordingCallback: GLDTFrameCallback = { raw, count, timestamp, start, elapsed, info, context in
    let generation = UInt64(UInt(bitPattern: context))
    guard generation == TouchTracker.currentBridgeGeneration(), count >= 0 else { return }
    let contacts = UnsafeBufferPointer(start: raw, count: min(Int(count), 2)).map {
        ContactSnapshot(id: $0.identifier, state: $0.state, x: $0.x, y: $0.y,
                        vx: $0.vx, vy: $0.vy, size: $0.size)
    }
    let frame = ContactFrameSnapshot(bridgeGeneration: generation, timestamp: timestamp,
        sessionStartUptime: start, hostUptime: ProcessInfo.processInfo.systemUptime,
        landingInterval: elapsed, rawActiveCount: Int(count), contacts: contacts,
        sessionSequence: info.session_sequence, leadingContactMoved: info.leading_contact_moved)
    let pressed = GLDTGetLastButtonState() != 0
    DispatchQueue.main.async {
        guard generation == TouchTracker.currentBridgeGeneration() else { return }
        StrokeRecorder.active?.receive(frame, pressed: pressed)
    }
}

@MainActor
final class StrokeRecorder: ObservableObject {
    // Keep the capture alive until finish restores the engine, even if the
    // sheet disappears mid-session. The timeout limits its lifetime.
    static private(set) var active: StrokeRecorder?
    @Published private(set) var sampling = false
    @Published private(set) var preview: [RecordedStroke.Point] = []
    @Published private(set) var template: RecordedStroke?
    @Published private(set) var message = ""
    @Published private(set) var verified = false
    private(set) var attempted: RecordedStroke?
    private(set) var builtIn: StrokePattern?
    private var tester = false
    private var fingers = 1
    private(set) var scale: Float = 0.625
    private var matcher = StrokeRecognizer()
    private var startAfter: TimeInterval = 0
    private var timeout: Task<Void, Never>?

    func arm(fingers: Int, test: Bool, saved: RecordedStroke? = nil) {
        guard !sampling, Self.active == nil, !test || saved != nil || template != nil else { return }
        guard ControlAccess.read().canStart, EngineBridge.shared.isEnabled else {
            message = L("Check control access and enable gestures in General first.",
                        "请先确认全局控制权限并启用手势。")
            return
        }
        self.fingers = fingers
        tester = test
        template = test ? (saved ?? template) : nil
        attempted = nil
        builtIn = nil
        verified = false
        matcher = StrokeRecognizer()
        preview = []
        Self.active = self
        GestureEngine.shared.stop(cancelActions: true)
        TouchTracker.advanceBridgeGeneration()
        let bridge = MultitouchBridge.shared
        bridge.start(callback: recordingCallback, recording: true)
        guard bridge.isRunning else {
            finish(L("Trackpad unavailable. Try again.", "未能连接触控板，请重试。"))
            return
        }
        var w = 0.0, h = 0.0
        if GLDTGetSurfaceDimensions(&w, &h), w > 0, h > 0 { scale = Float(min(1, max(0.4, h / w))) }
        // Ignore the click that opened this sheet, including its lift tail.
        startAfter = ProcessInfo.processInfo.systemUptime + 0.45
        sampling = true
        message = L("Lift all fingers first…", "请先抬起所有手指…")
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            self?.message = L("Draw now, then lift. Don’t press down.", "现在轻轻画一笔，画完抬手。请勿按下。")
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled else { return }
            self?.finish(L("Timed out. Try again.", "录制超时，请重试。"))
        }
    }

    fileprivate func receive(_ frame: ContactFrameSnapshot, pressed: Bool) {
        guard sampling, frame.sessionStartUptime >= startAfter else { return }
        guard NSApp.isActive else { cancel(); return }
        let count = matcher.track(frame, acceptsOne: fingers == 1, acceptsTwo: fingers == 2,
                                  scale: scale, blocked: pressed, customOne: fingers == 1, customTwo: fingers == 2)
        if frame.rawActiveCount > 0 {
            if matcher.points.count != preview.count {
                preview = matcher.points.map { $0 - SIMD2<Float>(0.5, scale / 2) }
            }
            return
        }
        guard count == fingers, let stroke = RecordedStroke(samples: matcher.points) else {
            finish(L("Use \(fingers) finger(s). Draw a larger curve or turn within 3.5 seconds.",
                     "请用 \(fingers) 指在 3.5 秒内画出明显的弯曲或转折，轨迹可以再大一些。"))
            return
        }
        if tester, let template {
            attempted = stroke
            builtIn = matcher.builtInPattern
            verified = stroke.closest(in: [template]) != nil
            finish(verified ? L("Shape matched. No action was sent.", "形状匹配，试画不会执行动作。")
                            : L("Try again in the same direction.", "形状未匹配，请按录制方向再试。"))
        } else {
            template = stroke
            finish(L("Captured. Try it once more or save.", "已录好，可以试画或保存。"))
        }
    }

    func cancel() {
        finish(L("Recording stopped.", "录制已停止。"))
    }

    private func finish(_ text: String) {
        guard Self.active === self else { return }
        timeout?.cancel()
        timeout = nil
        Self.active = nil
        sampling = false
        message = text
        matcher.cancel()
        preview = []
        MultitouchBridge.shared.stop()
        TouchTracker.advanceBridgeGeneration()
        EngineBridge.shared.refreshAccess()
    }
}
