import SwiftUI
import ApplicationServices

class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--test-gestures") {
            runGestureVerification(forceFailure: false)
            exit(0)
        }
        if CommandLine.arguments.contains("--test-gestures-fail") {
            runGestureVerification(forceFailure: true)
            exit(0)
        }
        if CommandLine.arguments.contains("--diag-edges") {
            let seconds = CommandLine.arguments
                .first { $0.hasPrefix("--diag-seconds=") }
                .flatMap { Double($0.dropFirst("--diag-seconds=".count)) } ?? 30
            EdgeDiagnostics.run(seconds: seconds)
            exit(0)
        }
        if CommandLine.arguments.contains("--test-edge-controls") {
            runEdgeControlsVerification(forceFailure: false)
            exit(0)
        }
        if CommandLine.arguments.contains("--test-edge-controls-fail") {
            runEdgeControlsVerification(forceFailure: true)
            exit(0)
        }
        if CommandLine.arguments.contains("--test-click-haptics") {
            runClickHapticVerification(forceFailure: false)
            exit(0)
        }
        if CommandLine.arguments.contains("--test-click-haptics-fail") {
            runClickHapticVerification(forceFailure: true)
            exit(0)
        }

        if CommandLine.arguments.contains("--test-haptic-reacquire") {
            runHapticReacquireVerification()
            exit(0)
        }

        if CommandLine.arguments.contains("--test-click-pressure") {
            runClickPressureVerification(forceFailure: false)
            exit(0)
        }
        if CommandLine.arguments.contains("--test-click-pressure-fail") {
            runClickPressureVerification(forceFailure: true)
            exit(0)
        }

        if CommandLine.arguments.contains("--test-click-hold") {
            runClickHoldVerification(forceFailure: false)
            exit(0)
        }
        if CommandLine.arguments.contains("--test-click-hold-fail") {
            runClickHoldVerification(forceFailure: true)
            exit(0)
        }

        EngineBridge.shared.startEngine()
        // An explicit one-time launch request, never persisted for login or updates.
        if CommandLine.arguments.contains("--request-global-control") {
            PreferencesWindowController.shared.show(tab: .general)
            EngineBridge.shared.requestGlobalControl()
        } else if OnboardingController.shouldShow {
            SplashOverlay.present { OnboardingController.shared.show() }
        }
        // Re-assert on launch — System Settings may have re-enabled native gestures.
        SystemGestureManager.reconcileIfAutoEnabled()

        // One quiet check shortly after launch, so an available update shows up
        // in the menu bar instead of waiting to be hunted for. Delayed to keep
        // it off the critical path of getting gestures running.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            UpdateChecker.shared.checkIfDue()
        }

    }

    func applicationWillTerminate(_ notification: Notification) {
        // Restore native click feedback even if Quit arrives with the pad depressed.
        GLDTSetButtonStateCallback(nil, nil)
        MultitouchBridge.shared.stop()
        GlideConfigStore.shared.flushPendingSave()
    }

    @MainActor
    private func runGestureVerification(forceFailure: Bool) {
        print("[TEST] Running GestureAnimationView verification suite...")

        if forceFailure {
            print("[TEST] Forced failure requested -> exiting with code 1")
            exit(1)
        }

        var testedCount = 0
        for dir in GestureDirection.allCases {
            for fingers in dir.supportedFingers {
                for zone in TrackpadZone.allCases {
                    for mod in ModifierFilter.allCases {
                        for spd in GestureSpeed.allCases {
                            _ = GestureAnimationView(
                                direction: dir,
                                fingerCount: fingers,
                                zone: zone,
                                modifierFilter: mod,
                                speed: spd,
                                continuous: false,
                                action: .doNothing,
                                showLabel: true
                            )
                            testedCount += 1
                        }
                    }
                }
            }
        }
        print("[TEST] Initialized and verified \(testedCount) permutations of GestureAnimationView (including all speed tiers)")

        var samples: [(name: String, dir: GestureDirection, fingers: Int, zone: TrackpadZone, mod: ModifierFilter, spd: GestureSpeed, cont: Bool, act: GestureAction)] = [
            ("preview_3finger_swipe_fast.png", .swipeRight, 3, .topLeft, .shiftHeld, .fast, false, .switchAppNext),
            ("preview_3finger_swipe_slow.png", .swipeLeft, 3, .any, .any, .slow, false, .missionControl),
            ("preview_4finger_continuous.png", .swipeLeftRight, 4, .any, .noModifiers, .normal, true, .appSwitcherNext),
            ("preview_4finger_forceclick.png", .forceClick, 4, .any, .noModifiers, .normal, false, .lockScreen)
        ]

        let newPreviews: [(GestureDirection, Int)] = [
            (.tapHold, 2), (.tap, 3), (.doubleTap, 4), (.tipTapLeft, 2), (.tipTapRight, 3),
            (.rotateLeft, 2), (.rotateRight, 3), (.pinch, 4), (.spread, 5),
            (.circleClockwise, 1), (.circleCounterclockwise, 2), (.polyline, 1), (.polyline, 2),
            (.recorded, 1), (.recorded, 2)
        ]
        for (direction, fingers) in newPreviews {
            samples.append(("\(direction.rawValue)-\(fingers).png", direction, fingers, .any, .any, .normal, false, .middleClick))
        }

        func saveFrame(_ image: CGImage, to url: URL) throws -> Data {
            guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            try png.write(to: url, options: .atomic)
            let saved = try Data(contentsOf: url)
            guard saved == png, let decoded = NSBitmapImageRep(data: saved),
                  decoded.pixelsWide == image.width, decoded.pixelsHigh == image.height else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: url.path])
            }
            return saved
        }

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: directory) }
            for sample in samples {
                var view = GestureAnimationView(
                    direction: sample.dir, fingerCount: sample.fingers, zone: sample.zone,
                    modifierFilter: sample.mod, speed: sample.spd, continuous: sample.cont, action: sample.act
                )
                if sample.dir == .recorded {
                    view.recordedStroke = RecordedStroke(samples: StrokeVerification.checkmark())
                }
                var firstFrame: Data?
                for (index, progress) in [0.12, 0.42].enumerated() {
                    view.fixedProgress = progress
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = 2
                    guard let image = renderer.cgImage else { throw CocoaError(.fileWriteUnknown) }
                    let url = directory.appendingPathComponent("\(index)-\(sample.name)")
                    let saved = try saveFrame(image, to: url)
                    guard firstFrame != saved else {
                        throw CocoaError(.fileReadCorruptFile, userInfo: [NSFilePathErrorKey: url.path])
                    }
                    if index == 0 && sample.name == samples.first?.name {
                        let missing = directory.appendingPathComponent("absent/preview.png")
                        if (try? saveFrame(image, to: missing)) != nil {
                            fputs("[TEST] Unexpected preview success for a missing destination directory\n", stderr)
                            exit(1)
                        }
                    }
                    firstFrame = saved
                }
            }
            print("[TEST] Verified two distinct PNG animation frames for each of \(samples.count) previews.")
        } catch {
            fputs("[TEST] Preview verification failed: \(error)\n", stderr)
            exit(1)
        }

        print("[TEST] ✅ GestureAnimationView verification PASSED.")
    }

    @MainActor
    private func runEdgeControlsVerification(forceFailure: Bool) {
        print("[TEST-EDGE] Running Trackpad Edge Controls verification suite...")

        if forceFailure {
            print("[TEST-EDGE] Forced failure requested -> exiting with code 1")
            exit(1)
        }

        let replay = EdgeGestureEngine.Replay()

        // 1. Verify TickAccumulator quantization & rate limiting
        let accumulator = TickAccumulator(configuration: TickConfiguration(stepSize: 5.0, maximumTickRate: 24.0))
        let now = ProcessInfo.processInfo.systemUptime
        let firstOutcome = accumulator.consume(delta: 2.0, timestamp: now, phase: .active)
        assert(firstOutcome.count == 0, "Sub-step delta should not produce a tick")
        let secondOutcome = accumulator.consume(delta: 4.0, timestamp: now + 0.01, phase: .active) // total 6mm >= 5mm step
        assert(secondOutcome.count == 1, "Cumulative delta exceeding stepSize must produce exactly 1 tick")
        print("[TEST-EDGE] TickAccumulator step quantization passed.")

        // 2. Verify Edge detection geometry
        let engine = EdgeGestureEngine(config: EdgeGestureEngine.Configuration(
            isEnabled: true,
            topAction: .appSwitcher,
            bottomAction: .keyboardBacklight,
            leftAction: .brightness,
            rightAction: .volume,
            marginMm: 10.0
        ), replay: replay)

        // Center touch (x: 0.5, y: 0.5) must NOT start edge gesture
        let centerPoint = GLDTouchPoint(identifier: 1, state: 3, x: 0.5, y: 0.5, vx: 0, vy: 0, size: 1)
        engine.consume(touch: centerPoint, contacts: 1, timestamp: now)
        assert(engine.activeEdge == nil, "Center touch must not start edge gesture")
        print("[TEST-EDGE] Center touch rejection passed.")

        // Moving center touch into the edge (x: 0.5 -> x: 0.98) must NOT trigger edge controls (disqualified origin)
        let draggedToEdgePoint = GLDTouchPoint(identifier: 1, state: 3, x: 0.98, y: 0.5, vx: 100, vy: 0, size: 1)
        engine.consume(touch: draggedToEdgePoint, contacts: 1, timestamp: now + 0.02)
        assert(engine.activeEdge == nil, "Touch originating away from edge must not activate edge controls when moving into edge")
        print("[TEST-EDGE] Non-edge origin disqualification passed.")

        // Right edge touch (x: 0.98, y: 0.5) must start .right (volume)
        let rightEdgePoint = GLDTouchPoint(identifier: 2, state: 3, x: 0.98, y: 0.5, vx: 0, vy: 0, size: 1)
        engine.consume(touch: rightEdgePoint, contacts: 1, timestamp: now + 0.05)
        assert(engine.activeEdge == .right, "Right edge touch must start right edge gesture")
        print("[TEST-EDGE] Right edge detection passed.")

        // Slide along right edge (y: 0.5 -> y: 0.8, x remains at 0.97 near edge)
        let rightSlidePoint = GLDTouchPoint(identifier: 2, state: 4, x: 0.97, y: 0.8, vx: 0, vy: 50, size: 1)
        engine.consume(touch: rightSlidePoint, contacts: 1, timestamp: now + 0.10)
        assert(engine.activeEdge == .right, "Gesture remains active during slide within margin")
        print("[TEST-EDGE] Edge slide continuation passed.")

        // Drifting inward away from edge (x: 0.80 is ~31mm from right edge, > 10mm margin) must cancel
        let inwardDriftPoint = GLDTouchPoint(identifier: 2, state: 4, x: 0.80, y: 0.8, vx: -50, vy: 0, size: 1)
        engine.consume(touch: inwardDriftPoint, contacts: 1, timestamp: now + 0.12)
        assert(engine.activeEdge == nil, "Drifting inward away from edge must cancel edge gesture")
        print("[TEST-EDGE] Inward drift cancellation passed.")

        // Perpendicular inward movement from edge on fresh touch must be rejected
        let edgeFreshPoint = GLDTouchPoint(identifier: 4, state: 3, x: 0.98, y: 0.5, vx: 0, vy: 0, size: 1)
        engine.consume(touch: edgeFreshPoint, contacts: 1, timestamp: now + 0.13)
        assert(engine.activeEdge == .right)
        let perpInwardPoint = GLDTouchPoint(identifier: 4, state: 3, x: 0.95, y: 0.501, vx: -50, vy: 0, size: 1) // ~4.7mm inward, 0.1mm vertical
        engine.consume(touch: perpInwardPoint, contacts: 1, timestamp: now + 0.14)
        assert(engine.activeEdge == nil, "Inward movement into trackpad must not trigger along-edge swipe")
        print("[TEST-EDGE] Perpendicular inward motion rejection passed.")

        // Multitouch rejection (contacts == 2) must cancel edge gesture
        let rightEdgeStartPoint = GLDTouchPoint(identifier: 5, state: 3, x: 0.98, y: 0.5, vx: 0, vy: 0, size: 1)
        engine.consume(touch: rightEdgeStartPoint, contacts: 1, timestamp: now + 0.15)
        assert(engine.activeEdge == .right)
        let twoFingerPoint = GLDTouchPoint(identifier: 5, state: 4, x: 0.97, y: 0.8, vx: 0, vy: 0, size: 1)
        engine.consume(touch: twoFingerPoint, contacts: 2, timestamp: now + 0.16)
        assert(engine.activeEdge == nil, "Two-finger touch must immediately drop edge gesture for scrolling")
        print("[TEST-EDGE] Multitouch isolation (2+ contacts dropped) passed.")

        // 2b. Verify the activation gate — the defence against accidental triggers.
        // Each case starts a fresh touch id on the right edge, then moves once.
        func armAttempt(id: Int32, toX: Float, toY: Float, at offset: TimeInterval,
                        action: EdgeAction = .volume) -> Bool {
            let engine = EdgeGestureEngine(config: EdgeGestureEngine.Configuration(
                isEnabled: true,
                topAction: .none, bottomAction: .none, leftAction: .none,
                rightAction: action,
                marginMm: 10.0,
                activationTravelMm: 4.0
            ), replay: replay)
            let start = GLDTouchPoint(identifier: id, state: 3, x: 0.99, y: 0.5, vx: 0, vy: 0, size: 1)
            engine.consume(touch: start, contacts: 1, timestamp: now + offset)
            assert(engine.activeEdge == .right, "Touch on the right edge must be a candidate")
            let move = GLDTouchPoint(identifier: id, state: 4, x: toX, y: toY, vx: 0, vy: 0, size: 1)
            engine.consume(touch: move, contacts: 1, timestamp: now + offset + 0.02)
            let armed = engine.hasCommittedGesture
            engine.consume(touch: nil, contacts: 0, timestamp: now + offset + 0.04)
            return armed
        }

        // Travel below the threshold must not commit. 0.5 -> 0.53 is ~2.9mm.
        assert(!armAttempt(id: 20, toX: 0.99, toY: 0.53, at: 0.50),
               "A 2.9mm slide must not trip a 4.0mm activation threshold")
        // Just past it must commit. 0.5 -> 0.55 is ~4.9mm.
        assert(armAttempt(id: 21, toX: 0.99, toY: 0.55, at: 0.55),
               "A 4.9mm slide along the edge must commit")

        // A diagonal sweep away from the edge must not commit however far it travels
        // along the edge — this is ordinary cursor movement that happens to start at
        // the rim, and it is the most common accidental trigger.
        assert(!armAttempt(id: 22, toX: 0.93, toY: 0.62, at: 0.60),
               "A diagonal sweep inward must not commit despite 11mm of along-edge travel")

        // A straight inward push has no along-axis travel for a ratio to catch, so
        // the absolute perpendicular cap is what has to reject it.
        assert(!armAttempt(id: 23, toX: 0.95, toY: 0.5, at: 0.65),
               "A straight inward push must not commit")

        // A shallow diagonal that stays inside the perpendicular cap: 4.5mm along,
        // 2.5mm across. Far enough to pass the travel threshold, but only the purity
        // ratio can tell it apart from a real edge slide.
        assert(!armAttempt(id: 28, toX: 0.9742, toY: 0.546, at: 0.66),
               "A 4.5mm-along / 2.5mm-across diagonal must fail the direction-purity test")

        // 9mm along, 4mm across: straight enough to satisfy the purity ratio, but it
        // has wandered too far from the rim to still be an edge gesture. Only the
        // absolute perpendicular cap rejects this one, which is what keeps the
        // decision anchored near where the finger landed.
        assert(!armAttempt(id: 29, toX: 0.96465, toY: 0.59202, at: 0.67),
               "A slide that drifts 4mm inward before committing must be rejected")

        // Slight drift across the edge is fine — fingers are not rulers.
        assert(armAttempt(id: 24, toX: 0.985, toY: 0.57, at: 0.70),
               "A near-parallel slide with minor drift must still commit")

        // Raising the threshold must make the same gesture stop qualifying.
        let strict = EdgeGestureEngine(config: EdgeGestureEngine.Configuration(
            isEnabled: true,
            topAction: .none, bottomAction: .none, leftAction: .none, rightAction: .volume,
            marginMm: 10.0,
            activationTravelMm: 12.0
        ), replay: replay)
        let strictStart = GLDTouchPoint(identifier: 25, state: 3, x: 0.99, y: 0.5, vx: 0, vy: 0, size: 1)
        strict.consume(touch: strictStart, contacts: 1, timestamp: now + 0.75)
        let strictMove = GLDTouchPoint(identifier: 25, state: 4, x: 0.99, y: 0.57, vx: 0, vy: 0, size: 1)
        strict.consume(touch: strictMove, contacts: 1, timestamp: now + 0.77)
        assert(!strict.hasCommittedGesture, "A 6.8mm slide must not trip a 12.0mm threshold")
        strict.consume(touch: nil, contacts: 0, timestamp: now + 0.79)
        print("[TEST-EDGE] Activation gate (travel + direction purity) passed.")

        // 2c. Pointer suppression is positional, not conditional on committing.
        //
        // The pointer must be still for the whole time the finger is in an assigned
        // strip, including the activation travel. Freezing only on commit leaves that
        // travel unguarded, which is the cursor movement that was actually reported.
        func suppressionEngine(_ action: EdgeAction) -> EdgeGestureEngine {
            EdgeGestureEngine(config: EdgeGestureEngine.Configuration(
                isEnabled: true,
                topAction: .none, bottomAction: .none, leftAction: .none, rightAction: action,
                marginMm: 6.5,
                activationTravelMm: 4.0
            ), replay: replay)
        }

        // Every action, not just scroll — the cursor drifts the same way regardless.
        for (index, action) in [EdgeAction.volume, .brightness, .scroll, .appSwitcher,
                                .keyboardBacklight, .nightShift].enumerated() {
            let engine = suppressionEngine(action)
            let id = Int32(50 + index)
            let landing = GLDTouchPoint(identifier: id, state: 3, x: 0.995, y: 0.5, vx: 0, vy: 0, size: 1)
            engine.consume(touch: landing, contacts: 1, timestamp: now + 0.85 + Double(index) * 0.01)
            assert(engine.isSuppressingPointer,
                   "\(action.rawValue): the pointer must freeze on touch-down in the strip")
            assert(!engine.hasCommittedGesture,
                   "\(action.rawValue): landing alone must not commit the action")
            engine.consume(touch: nil, contacts: 0, timestamp: now + 0.86 + Double(index) * 0.01)
            assert(!engine.isSuppressingPointer, "\(action.rawValue): lifting must free the pointer")
        }

        // A touch that sweeps in from the middle of the pad is cursor work and must
        // never be frozen, even as it crosses the strip.
        let sweepEngine = suppressionEngine(.volume)
        let sweepStart = GLDTouchPoint(identifier: 60, state: 3, x: 0.5, y: 0.5, vx: 0, vy: 0, size: 1)
        sweepEngine.consume(touch: sweepStart, contacts: 1, timestamp: now + 0.95)
        assert(!sweepEngine.isSuppressingPointer, "A touch starting mid-pad must not freeze the pointer")
        let sweepIntoEdge = GLDTouchPoint(identifier: 60, state: 4, x: 0.995, y: 0.5, vx: 0, vy: 0, size: 1)
        sweepEngine.consume(touch: sweepIntoEdge, contacts: 1, timestamp: now + 0.97)
        assert(!sweepEngine.isSuppressingPointer,
               "Sweeping into the strip from mid-pad must still not freeze the pointer")
        sweepEngine.consume(touch: nil, contacts: 0, timestamp: now + 0.99)

        // Heading inward hands the pointer straight back — "between the edge and the
        // trackpad" is cursor territory.
        let inwardEngine = suppressionEngine(.volume)
        let inwardStart = GLDTouchPoint(identifier: 61, state: 3, x: 0.995, y: 0.5, vx: 0, vy: 0, size: 1)
        inwardEngine.consume(touch: inwardStart, contacts: 1, timestamp: now + 1.00)
        assert(inwardEngine.isSuppressingPointer, "test setup: should be frozen on landing")
        // ~4mm inward, past the 3mm pre-commit perpendicular cap.
        let inwardMove = GLDTouchPoint(identifier: 61, state: 4, x: 0.97, y: 0.5, vx: 0, vy: 0, size: 1)
        inwardEngine.consume(touch: inwardMove, contacts: 1, timestamp: now + 1.02)
        assert(!inwardEngine.isSuppressingPointer,
               "Moving inward must release the pointer promptly, not hold it hostage")
        inwardEngine.consume(touch: nil, contacts: 0, timestamp: now + 1.04)
        print("[TEST-EDGE] Positional pointer suppression (strip = frozen) passed.")

        // 2c-2. Hysteresis: a committed gesture survives inward drift that would have
        // stopped it from starting. Without this, a tight margin drops the gesture
        // partway through a slide, and because that releases the pointer the cursor
        // visibly comes back to life mid-gesture.
        //
        // Run at a 6.5mm margin, which is tight enough that ordinary finger wander
        // exceeds it — the configuration this was actually reported against.
        func slideThenDrift(driftToX: Float, id: Int32, at offset: TimeInterval) -> Bool {
            let engine = EdgeGestureEngine(config: EdgeGestureEngine.Configuration(
                isEnabled: true,
                topAction: .none, bottomAction: .none, leftAction: .none, rightAction: .scroll,
                marginMm: 6.5,
                activationTravelMm: 4.0
            ), replay: replay)
            // Land on the rim and commit with a clean 6.8mm slide.
            let start = GLDTouchPoint(identifier: id, state: 3, x: 0.995, y: 0.5, vx: 0, vy: 0, size: 1)
            engine.consume(touch: start, contacts: 1, timestamp: now + offset)
            let commit = GLDTouchPoint(identifier: id, state: 4, x: 0.995, y: 0.57, vx: 0, vy: 0, size: 1)
            engine.consume(touch: commit, contacts: 1, timestamp: now + offset + 0.02)
            assert(engine.hasCommittedGesture, "test setup: the gesture must commit first")
            // Now let the finger wander inward while continuing along the edge.
            let drift = GLDTouchPoint(identifier: id, state: 4, x: driftToX, y: 0.64, vx: 0, vy: 0, size: 1)
            engine.consume(touch: drift, contacts: 1, timestamp: now + offset + 0.04)
            let survived = engine.hasCommittedGesture && engine.activeEdge == .right
            engine.consume(touch: nil, contacts: 0, timestamp: now + offset + 0.06)
            return survived
        }

        // 0.93 is ~11mm from the right edge: well past the 6.5mm entry margin, inside
        // the 16.5mm a committed gesture is allowed.
        assert(slideThenDrift(driftToX: 0.93, id: 30, at: 1.20),
               "A committed gesture must survive 11mm of inward drift at a 6.5mm margin")
        // 0.995 -> 0.86 is ~22mm inward, past the retain limit: the finger has clearly
        // left the edge and the cursor should get control back.
        assert(!slideThenDrift(driftToX: 0.86, id: 31, at: 1.25),
               "Drifting past the retain limit must still end the gesture")
        // Hysteresis must not loosen *entry*: the same 11mm is still too far to start.
        assert(!armAttempt(id: 32, toX: 0.93, toY: 0.57, at: 1.30),
               "Entry must stay strict — 11mm inward is not a place to start a gesture")
        print("[TEST-EDGE] Commit hysteresis (loose to keep, strict to start) passed.")

        // 2d. Corners belong to no edge. With any real margin the four zones overlap
        // there, so a corner touch has no correct owner — and it is also where the
        // TrackPoint's corner activation lives.
        let cornerEngine = EdgeGestureEngine(config: EdgeGestureEngine.Configuration(
            isEnabled: true,
            topAction: .volume, bottomAction: .volume, leftAction: .volume, rightAction: .volume,
            marginMm: 12.0,
            activationTravelMm: 4.0
        ), replay: replay)
        // 1.6mm from the right edge and 2.9mm from the bottom: inside both zones.
        let cornerTouch = GLDTouchPoint(identifier: 40, state: 3, x: 0.99, y: 0.03, vx: 0, vy: 0, size: 1)
        cornerEngine.consume(touch: cornerTouch, contacts: 1, timestamp: now + 1.00)
        assert(cornerEngine.activeEdge == nil, "A corner touch must belong to no edge")

        // The middle of the same edge is still fine.
        let midEdgeTouch = GLDTouchPoint(identifier: 41, state: 3, x: 0.99, y: 0.5, vx: 0, vy: 0, size: 1)
        cornerEngine.consume(touch: midEdgeTouch, contacts: 1, timestamp: now + 1.02)
        assert(cornerEngine.activeEdge == .right, "Mid-edge touches must still be accepted")
        cornerEngine.consume(touch: nil, contacts: 0, timestamp: now + 1.04)

        // With TrackPoint corner activation in use, the exclusion has to grow to
        // cover its zone: 0.198 of the 97.8mm short axis is 19.4mm, so a touch 15.6mm
        // up the right edge clears the 12mm floor but still lands in the corner zone.
        func rightEdgeAccepted(cornerZone: Double, y: Float, id: Int32) -> Bool {
            let engine = EdgeGestureEngine(config: EdgeGestureEngine.Configuration(
                isEnabled: true,
                topAction: .none, bottomAction: .none, leftAction: .none, rightAction: .volume,
                marginMm: 12.0,
                activationTravelMm: 4.0,
                trackPointCornerZone: cornerZone
            ), replay: replay)
            let touch = GLDTouchPoint(identifier: id, state: 3, x: 0.99, y: y, vx: 0, vy: 0, size: 1)
            engine.consume(touch: touch, contacts: 1, timestamp: now + 1.06)
            let accepted = engine.activeEdge == .right
            engine.consume(touch: nil, contacts: 0, timestamp: now + 1.08)
            return accepted
        }
        assert(rightEdgeAccepted(cornerZone: 0, y: 0.16, id: 42),
               "15.6mm up the edge is fine when TrackPoint has no corner zone")
        assert(!rightEdgeAccepted(cornerZone: 0.198, y: 0.16, id: 43),
               "The same spot must be refused when it falls inside the TrackPoint corner zone")
        assert(rightEdgeAccepted(cornerZone: 0.198, y: 0.5, id: 44),
               "The middle of the edge stays available regardless of the corner zone")
        print("[TEST-EDGE] Corner exclusion (edge overlap + TrackPoint zone) passed.")

        // 2e. Committing must undo the pointer drift the pre-commit travel caused.
        // Suppression only stops drift from the commit onward; the events that moved
        // the cursor while the gesture was being recognised are already delivered.
        do {
            let landed = replay.cursor

            let restoreEngine = EdgeGestureEngine(config: EdgeGestureEngine.Configuration(
                isEnabled: true,
                topAction: .none, bottomAction: .none, leftAction: .none, rightAction: .volume,
                marginMm: 12.0,
                activationTravelMm: 4.0
            ), replay: replay)
            let restoreStart = GLDTouchPoint(identifier: 45, state: 3, x: 0.99, y: 0.5, vx: 0, vy: 0, size: 1)
            restoreEngine.consume(touch: restoreStart, contacts: 1, timestamp: now + 1.10)
            assert(restoreEngine.activeEdge == .right)

            // Stand in for the drift those first few millimetres would produce.
            replay.cursor = CGPoint(x: landed.x + 60, y: landed.y + 40)
            let drifted = replay.cursor
            let driftedBy = hypot(drifted.x - landed.x, drifted.y - landed.y)
            assert(driftedBy > 20, "test setup: the cursor should have moved, moved \(driftedBy)")

            let restoreCommit = GLDTouchPoint(identifier: 45, state: 4, x: 0.99, y: 0.56, vx: 0, vy: 0, size: 1)
            restoreEngine.consume(touch: restoreCommit, contacts: 1, timestamp: now + 1.12)
            assert(restoreEngine.hasCommittedGesture, "test setup: the gesture should have committed")
            let restored = replay.cursor
            let offBy = hypot(restored.x - landed.x, restored.y - landed.y)
            assert(offBy < 3.0,
                   "Committing must put the cursor back where the finger landed, off by \(offBy)")

            restoreEngine.consume(touch: nil, contacts: 0, timestamp: now + 1.14)
            print("[TEST-EDGE] Pre-commit cursor drift is undone on commit.")
        }

        // 2f. Pre-commit cursor lock & bidirectional scrubbing
        do {
            let baseLoc = replay.cursor

            let lockEngine = EdgeGestureEngine(config: EdgeGestureEngine.Configuration(
                isEnabled: true,
                topAction: .none, bottomAction: .none, leftAction: .none, rightAction: .volume,
                marginMm: 12.0,
                activationTravelMm: 4.0
            ), replay: replay)
            let landTouch = GLDTouchPoint(identifier: 48, state: 3, x: 0.99, y: 0.5, vx: 0, vy: 0, size: 1)
            lockEngine.consume(touch: landTouch, contacts: 1, timestamp: now + 1.15)
            assert(lockEngine.isSuppressingPointer, "Must suppress pointer immediately on edge touch")

            let preCommitSlide = GLDTouchPoint(identifier: 48, state: 4, x: 0.99, y: 0.52, vx: 0, vy: 0, size: 1)
            lockEngine.consume(touch: preCommitSlide, contacts: 1, timestamp: now + 1.16)
            assert(!lockEngine.hasCommittedGesture, "Must not have committed yet")
            assert(lockEngine.isSuppressingPointer, "Must maintain pointer suppression while trying to trigger")

            let midLoc = replay.cursor
            let driftPreCommit = hypot(midLoc.x - baseLoc.x, midLoc.y - baseLoc.y)
            assert(driftPreCommit < 3.0, "Cursor must not move while trying to trigger gesture, drifted \(driftPreCommit)")

            let commitSlide = GLDTouchPoint(identifier: 48, state: 4, x: 0.99, y: 0.56, vx: 0, vy: 0, size: 1)
            lockEngine.consume(touch: commitSlide, contacts: 1, timestamp: now + 1.17)
            assert(lockEngine.hasCommittedGesture, "Must be committed")
            assert(lockEngine.isSuppressingPointer, "Must stay suppressed after commit")

            let scrubBack = GLDTouchPoint(identifier: 48, state: 4, x: 0.985, y: 0.48, vx: 0, vy: 0, size: 1)
            lockEngine.consume(touch: scrubBack, contacts: 1, timestamp: now + 1.18)
            assert(lockEngine.hasCommittedGesture, "Must stay committed when scrubbing back across start position")
            assert(lockEngine.isSuppressingPointer, "Pointer must stay suppressed until gesture finishes")

            lockEngine.consume(touch: nil, contacts: 0, timestamp: now + 1.19)
            assert(!lockEngine.isSuppressingPointer, "Pointer must be released when gesture finishes")
            print("[TEST-EDGE] Pre-commit cursor lock and bidirectional scrubbing passed.")
        }

        // 3. Verify App Switcher customization on different edges
        engine.config.topAction = .appSwitcher
        let topEdgePoint = GLDTouchPoint(identifier: 3, state: 3, x: 0.5, y: 0.98, vx: 0, vy: 0, size: 1)
        engine.consume(touch: topEdgePoint, contacts: 1, timestamp: now + 0.20)
        assert(engine.activeEdge == .top, "Top edge touch must start top edge gesture (App Switcher)")
        print("[TEST-EDGE] Customizable App Switcher scrub on Top edge passed.")

        // 4. Verify scroll direction mapping.
        // Two coordinate spaces meet here: trackpad travel is positive up/right,
        // while CGEvent wheel1 is positive toward the *start* of the document.
        // Getting that backwards inverts scrolling for everyone.
        var scrollSettings = EdgeControlsSettings()
        scrollSettings.scrollSpeed = 20.0
        scrollSettings.invertScroll = false

        let forward = EdgeGestureEngine.scrollPoints(travelMm: 3.0, settings: scrollSettings)
        assert(abs(forward + 60.0) < 0.001,
               "3mm forward at 20 pt/mm must yield -60 points (down the document, natural direction), got \(forward)")

        let backward = EdgeGestureEngine.scrollPoints(travelMm: -3.0, settings: scrollSettings)
        assert(abs(backward - 60.0) < 0.001, "Reversing travel must reverse the sign")

        assert(EdgeGestureEngine.scrollPoints(travelMm: 0, settings: scrollSettings) == 0,
               "No travel must produce no scroll")

        // Speed must scale linearly, so the preference means what it says.
        scrollSettings.scrollSpeed = 40.0
        let doubled = EdgeGestureEngine.scrollPoints(travelMm: 3.0, settings: scrollSettings)
        assert(abs(doubled - 2 * forward) < 0.001, "Doubling scroll speed must double the output")

        scrollSettings.scrollSpeed = 20.0
        scrollSettings.invertScroll = true
        let inverted = EdgeGestureEngine.scrollPoints(travelMm: 3.0, settings: scrollSettings)
        assert(abs(inverted + forward) < 0.001, "invertScroll must flip the axis")
        assert(!EdgeControlsSettings().invertScroll, "Natural scrolling must be the default")
        print("[TEST-EDGE] Scroll direction mapping passed.")

        // 5. Verify scroll is continuous (bypasses the tick quantizer) and silent
        assert(EdgeAction.scroll.isContinuous, "Scroll must be continuous")
        assert(!EdgeAction.volume.isContinuous, "Notched actions must not be continuous")
        assert(!EdgeAction.scroll.wantsHapticTicks, "Scroll must not fire a haptic per frame")
        assert(EdgeAction.volume.wantsHapticTicks, "Volume must keep its haptic ticks")
        assert(!EdgeAction.appSwitcher.wantsHapticTicks, "App Switcher keeps its own haptics")
        print("[TEST-EDGE] Continuous-action classification passed.")

        // 6. Verify a scroll gesture claims pointer suppression and hands it back.
        // A single contact drives both the cursor and the edge scroll, so a leaked
        // claim would freeze the pointer for the rest of the session.
        let scrollEngine = EdgeGestureEngine(config: EdgeGestureEngine.Configuration(
            isEnabled: true,
            topAction: .none,
            bottomAction: .none,
            leftAction: .none,
            rightAction: .scroll,
            marginMm: 10.0
        ), replay: replay)
        let scrollStart = GLDTouchPoint(identifier: 10, state: 3, x: 0.98, y: 0.5, vx: 0, vy: 0, size: 1)
        scrollEngine.consume(touch: scrollStart, contacts: 1, timestamp: now + 0.30)
        assert(scrollEngine.activeEdge == .right, "Scroll edge touch must start the gesture")
        assert(!scrollEngine.hasCommittedGesture, "The gesture must not commit on touch-down alone")
        assert(scrollEngine.isSuppressingPointer, "The pointer must freeze as soon as the finger lands in the strip")

        // 0.5 -> 0.57 of 97.8mm is ~6.8mm, past the 4.0mm activation travel
        let scrollSlide = GLDTouchPoint(identifier: 10, state: 4, x: 0.98, y: 0.57, vx: 0, vy: 30, size: 1)
        scrollEngine.consume(touch: scrollSlide, contacts: 1, timestamp: now + 0.32)
        assert(scrollEngine.activeEdge == .right, "Scroll gesture must survive the slide")
        assert(scrollEngine.hasCommittedGesture, "The slide must commit the gesture")
        assert(scrollEngine.isSuppressingPointer, "A committed scroll gesture must still hold the pointer")

        scrollEngine.consume(touch: nil, contacts: 0, timestamp: now + 0.34)
        assert(scrollEngine.activeEdge == nil, "Lifting the finger must end the scroll gesture")
        assert(!scrollEngine.isSuppressingPointer, "Pointer suppression must be released on lift")
        print("[TEST-EDGE] Scroll pointer-suppression lifecycle passed.")

        // 6b. A horizontal edge must drive scrolling too. Travel there is measured
        // along x, and it feeds the same vertical-only output as a side edge —
        // top/bottom scroll vertically, not horizontally.
        EdgeScrollSession.shared.cancel()
        scrollEngine.config.topAction = .scroll
        scrollEngine.config.rightAction = .none
        let topStart = GLDTouchPoint(identifier: 11, state: 3, x: 0.5, y: 0.98, vx: 0, vy: 0, size: 1)
        scrollEngine.consume(touch: topStart, contacts: 1, timestamp: now + 0.40)
        assert(scrollEngine.activeEdge == .top, "Top edge must start a scroll gesture")
        assert(!scrollEngine.hasCommittedGesture, "The gesture must not commit on touch-down alone")

        // 0.5 -> 0.55 of 157.8mm is ~7.9mm along x, past the 4.0mm activation travel
        let topSlide = GLDTouchPoint(identifier: 11, state: 4, x: 0.55, y: 0.98, vx: 30, vy: 0, size: 1)
        scrollEngine.consume(touch: topSlide, contacts: 1, timestamp: now + 0.42)
        assert(scrollEngine.activeEdge == .top, "Top edge scroll must survive the slide")
        assert(scrollEngine.hasCommittedGesture, "The top-edge slide must commit")
        assert(scrollEngine.isSuppressingPointer, "A committed top-edge scroll must hold the pointer")

        scrollEngine.consume(touch: nil, contacts: 0, timestamp: now + 0.44)
        assert(!scrollEngine.isSuppressingPointer, "Top edge scroll must release suppression on lift")
        print("[TEST-EDGE] Horizontal-edge (top/bottom) scrolling passed.")

        // 6c. Session plumbing: travel arms the drive clock, cancel parks it.
        // The 120 Hz smoothing curve itself needs a live run loop and is verified
        // separately by simulation; only the state transitions are checked here.
        EdgeScrollSession.shared.cancel()
        assert(!EdgeScrollSession.shared.isRunning, "A cancelled session must not be running")
        EdgeScrollSession.shared.begin(pointsPerMm: 26)
        assert(!EdgeScrollSession.shared.isRunning, "begin() alone must not start the clock")
        EdgeScrollSession.shared.addTravel(points: 40)
        assert(EdgeScrollSession.shared.isRunning, "Handing over travel must start the clock")
        EdgeScrollSession.shared.addTravel(points: .nan)
        EdgeScrollSession.shared.addTravel(points: 0)
        EdgeScrollSession.shared.cancel()
        assert(!EdgeScrollSession.shared.isRunning, "cancel() must park the clock")
        assert(!EdgeScrollSession.shared.isFlickGlide, "cancel() must drop momentum")

        // Momentum is earned: no finger velocity means no glide, even with momentum
        // enabled. Without the flick gate a slow, deliberate drag would keep
        // travelling after the finger stopped and overshoot the target.
        EdgeScrollSession.shared.begin(pointsPerMm: 26)
        EdgeScrollSession.shared.addTravel(points: 40)
        EdgeScrollSession.shared.end(momentum: true)
        assert(!EdgeScrollSession.shared.isFlickGlide,
               "A lift with no finger velocity must settle, not glide")
        EdgeScrollSession.shared.cancel()
        print("[TEST-EDGE] Scroll session clock lifecycle passed.")

        // 7. Verify YAML Serialization round-trip
        var testConfig = GlideConfig()
        testConfig.edgeControls.enabled = true
        testConfig.edgeControls.topEdge = "app_switcher"
        testConfig.edgeControls.bottomEdge = "keyboard_backlight"
        testConfig.edgeControls.leftEdge = "brightness"
        testConfig.edgeControls.rightEdge = "volume"
        testConfig.edgeControls.marginMm = 12.5

        let yaml = GlideConfigSerializer.serialize(testConfig)
        guard let parsed = GlideConfigParser.parse(yaml: yaml) else {
            fatalError("Failed to parse emitted YAML with edge_controls")
        }
        assert(parsed.edgeControls.enabled == true)
        assert(parsed.edgeControls.topEdge == "app_switcher")
        assert(parsed.edgeControls.bottomEdge == "keyboard_backlight")
        assert(parsed.edgeControls.leftEdge == "brightness")
        assert(parsed.edgeControls.rightEdge == "volume")
        assert(abs(parsed.edgeControls.marginMm - 12.5) < 0.01)
        print("[TEST-EDGE] YAML config serialization roundtrip passed.")

        // 7b. Activation travel must survive the round-trip and be clamped. Note it
        // sits next to margin_mm, and both are "_mm" doubles — an easy pair to cross.
        var travelConfig = GlideConfig()
        travelConfig.edgeControls.marginMm = 9.5
        travelConfig.edgeControls.activationTravelMm = 7.5
        guard let travelParsed = GlideConfigParser.parse(yaml: GlideConfigSerializer.serialize(travelConfig)) else {
            fatalError("Failed to parse emitted YAML with activation travel")
        }
        assert(abs(travelParsed.edgeControls.activationTravelMm - 7.5) < 0.01,
               "activation_travel_mm must round-trip, got \(travelParsed.edgeControls.activationTravelMm)")
        assert(abs(travelParsed.edgeControls.marginMm - 9.5) < 0.01,
               "margin_mm must not be clobbered by activation_travel_mm")
        assert(abs(travelParsed.toEdgeControls().activationTravelMm - 7.5) < 0.01)

        travelConfig.edgeControls.activationTravelMm = 500
        assert(abs(travelConfig.toEdgeControls().activationTravelMm
                   - EdgeControlsSettings.activationTravelMmRange.upperBound) < 0.01,
               "An absurd activation travel must clamp to the ceiling")
        travelConfig.edgeControls.activationTravelMm = -3
        assert(abs(travelConfig.toEdgeControls().activationTravelMm
                   - EdgeControlsSettings.activationTravelMmRange.lowerBound) < 0.01,
               "A negative activation travel must clamp to the floor")
        assert(abs(EdgeControlsSettings().activationTravelMm - 4.0) < 0.01,
               "Default activation travel must be 4mm")
        print("[TEST-EDGE] Activation travel persistence and clamping passed.")

        // 8. Verify the scroll action and its tuning survive a YAML round-trip.
        // `edge_controls` and `track_point` both carry scroll_speed / invert_scroll,
        // so this also guards against the two sections bleeding into each other.
        var scrollConfig = GlideConfig()
        scrollConfig.edgeControls.rightEdge = "scroll"
        scrollConfig.edgeControls.scrollSpeed = 37.5
        scrollConfig.edgeControls.invertScroll = true
        scrollConfig.edgeControls.scrollMomentum = false
        scrollConfig.trackPoint.scrollSpeed = 1234
        scrollConfig.trackPoint.invertScroll = false

        guard let scrollParsed = GlideConfigParser.parse(yaml: GlideConfigSerializer.serialize(scrollConfig)) else {
            fatalError("Failed to parse emitted YAML with edge scroll settings")
        }
        assert(scrollParsed.edgeControls.rightEdge == "scroll")
        assert(abs(scrollParsed.edgeControls.scrollSpeed - 37.5) < 0.01, "edge scroll_speed must round-trip")
        assert(scrollParsed.edgeControls.invertScroll == true, "edge invert_scroll must round-trip")
        assert(scrollParsed.edgeControls.scrollMomentum == false, "edge scroll_momentum must round-trip")
        assert(abs(scrollParsed.trackPoint.scrollSpeed - 1234) < 0.01, "track_point scroll_speed must stay independent")
        assert(scrollParsed.trackPoint.invertScroll == false, "track_point invert_scroll must stay independent")

        let mapped = scrollParsed.toEdgeControls()
        assert(mapped.rightEdge == .scroll, "\"scroll\" must map onto EdgeAction.scroll")
        assert(mapped.invertScroll == true)
        assert(mapped.scrollMomentum == false)
        assert(mapped.usesScroll, "usesScroll must report an assigned scroll edge")
        assert(EdgeControlsSettings().scrollMomentum, "Momentum must be on by default")
        print("[TEST-EDGE] Edge scroll YAML roundtrip passed.")

        // 9. Verify out-of-range scroll speed is clamped rather than accepted
        var wild = GlideConfig()
        wild.edgeControls.scrollSpeed = 9999
        let clampedHigh = wild.toEdgeControls().scrollSpeed
        assert(abs(clampedHigh - EdgeControlsSettings.scrollSpeedRange.upperBound) < 0.01,
               "Absurd scroll_speed must clamp to the range ceiling, got \(clampedHigh)")
        wild.edgeControls.scrollSpeed = -50
        let clampedLow = wild.toEdgeControls().scrollSpeed
        assert(abs(clampedLow - EdgeControlsSettings.scrollSpeedRange.lowerBound) < 0.01,
               "Negative scroll_speed must clamp to the range floor, got \(clampedLow)")
        assert(!EdgeControlsSettings().usesScroll, "Default settings assign no scroll edge")
        print("[TEST-EDGE] Scroll speed clamping passed.")

        // 10. Verify Split Edge (Half-Half) configuration, YAML serialization, and detection
        var splitConfig = GlideConfig()
        splitConfig.edgeControls.enabled = true
        splitConfig.edgeControls.rightEdge = "volume"
        splitConfig.edgeControls.splitRight = true
        splitConfig.edgeControls.rightEdgeSecondary = "brightness"
        splitConfig.edgeControls.topEdge = "app_switcher"
        splitConfig.edgeControls.splitTop = true
        splitConfig.edgeControls.topEdgeSecondary = "scroll"

        let splitYaml = GlideConfigSerializer.serialize(splitConfig)
        guard let parsedSplit = GlideConfigParser.parse(yaml: splitYaml) else {
            fatalError("Failed to parse YAML with split edge controls")
        }
        assert(parsedSplit.edgeControls.splitRight == true, "split_right must round-trip")
        assert(parsedSplit.edgeControls.rightEdgeSecondary == "brightness", "right_edge_secondary must round-trip")
        assert(parsedSplit.edgeControls.splitTop == true, "split_top must round-trip")
        assert(parsedSplit.edgeControls.topEdgeSecondary == "scroll", "top_edge_secondary must round-trip")

        let splitSettings = parsedSplit.toEdgeControls()
        assert(splitSettings.isSplit(.right), "isSplit(.right) must be true")
        assert(splitSettings.primaryAction(for: .right) == .volume)
        assert(splitSettings.secondaryAction(for: .right) == .brightness)
        assert(splitSettings.isSplit(.top), "isSplit(.top) must be true")
        assert(splitSettings.primaryAction(for: .top) == .appSwitcher)
        assert(splitSettings.secondaryAction(for: .top) == .scroll)
        assert(splitSettings.usesScroll, "usesScroll must be true due to split top secondary action")
        print("[TEST-EDGE] Split Edge YAML roundtrip and settings mapping passed.")

        // Test split edge detection in EdgeGestureEngine:
        let splitEngine = EdgeGestureEngine(config: EdgeGestureEngine.Configuration(
            isEnabled: true,
            topAction: .appSwitcher,
            bottomAction: .none,
            leftAction: .none,
            rightAction: .volume,
            splitTop: true,
            splitBottom: false,
            splitLeft: false,
            splitRight: true,
            topSecondaryAction: .scroll,
            bottomSecondaryAction: .none,
            leftSecondaryAction: .none,
            rightSecondaryAction: .brightness,
            marginMm: 12.0,
            activationTravelMm: 4.0
        ), replay: replay)

        // Right edge top half: normalized y = 0.8 (>= 0.5) must trigger primary action (.volume)
        let rightTopHalf = GLDTouchPoint(identifier: 80, state: 3, x: 0.99, y: 0.8, vx: 0, vy: 0, size: 1)
        splitEngine.consume(touch: rightTopHalf, contacts: 1, timestamp: now + 2.0)
        assert(splitEngine.activeEdge == .right, "Right top-half must detect .right")
        assert(splitEngine.actionForEdge(.right, at: CGPoint(x: 0.99, y: 0.8)) == .volume, "Right top-half action must be .volume")
        splitEngine.consume(touch: nil, contacts: 0, timestamp: now + 2.01)

        // Right edge bottom half: normalized y = 0.2 (< 0.5) must trigger secondary action (.brightness)
        let rightBottomHalf = GLDTouchPoint(identifier: 81, state: 3, x: 0.99, y: 0.2, vx: 0, vy: 0, size: 1)
        splitEngine.consume(touch: rightBottomHalf, contacts: 1, timestamp: now + 2.02)
        assert(splitEngine.activeEdge == .right, "Right bottom-half must detect .right")
        assert(splitEngine.actionForEdge(.right, at: CGPoint(x: 0.99, y: 0.2)) == .brightness, "Right bottom-half action must be .brightness")
        splitEngine.consume(touch: nil, contacts: 0, timestamp: now + 2.03)

        // Top edge left half: normalized x = 0.25 (< 0.5) must trigger primary action (.appSwitcher)
        let topLeftHalf = GLDTouchPoint(identifier: 82, state: 3, x: 0.25, y: 0.99, vx: 0, vy: 0, size: 1)
        splitEngine.consume(touch: topLeftHalf, contacts: 1, timestamp: now + 2.04)
        assert(splitEngine.activeEdge == .top, "Top left-half must detect .top")
        assert(splitEngine.actionForEdge(.top, at: CGPoint(x: 0.25, y: 0.99)) == .appSwitcher, "Top left-half action must be .appSwitcher")
        splitEngine.consume(touch: nil, contacts: 0, timestamp: now + 2.05)

        // Top edge right half: normalized x = 0.75 (>= 0.5) must trigger secondary action (.scroll)
        let topRightHalf = GLDTouchPoint(identifier: 83, state: 3, x: 0.75, y: 0.99, vx: 0, vy: 0, size: 1)
        splitEngine.consume(touch: topRightHalf, contacts: 1, timestamp: now + 2.06)
        assert(splitEngine.activeEdge == .top, "Top right-half must detect .top")
        assert(splitEngine.actionForEdge(.top, at: CGPoint(x: 0.75, y: 0.99)) == .scroll, "Top right-half action must be .scroll")
        splitEngine.consume(touch: nil, contacts: 0, timestamp: now + 2.07)
        print("[TEST-EDGE] Split Edge half-half touch detection passed.")

        print("[TEST-EDGE] ✅ Trackpad Edge Controls verification PASSED.")
    }

    /// Verifies the sleep/wake haptic recovery (issue #8): a wake closes the
    /// stale actuator handle and the retry chain re-opens it, so playback
    /// keeps driving the Taptic Engine instead of degrading to the weak
    /// NSHapticFeedbackManager fallback. The real trigger is sleep/wake
    /// re-enumerating the pad; this exercises the same recovery path.
    /// Run with: Glide --test-haptic-reacquire — you should feel two
    /// identical strong knocks, one before and one after the simulated wake.
    @MainActor
    private func runHapticReacquireVerification() {
        print("[TEST-HAPTIC-REACQUIRE] Running wake re-acquisition verification…")
        let engine = HapticEngine.shared

        let savedHaptics = Settings.shared.hapticFeedbackEnabled
        defer { Settings.shared.hapticFeedbackEnabled = savedHaptics }
        Settings.shared.hapticFeedbackEnabled = true   // play() gates on the master toggle

        guard engine.waveformsAvailable else {
            print("[TEST-HAPTIC-REACQUIRE] ❌ FAILED: no actuator open at launch — a built-in Force Touch trackpad is required")
            exit(1)
        }
        print("[TEST-HAPTIC-REACQUIRE] Baseline: actuator open, waveforms available")

        // Knock 1 — before the simulated wake: strong, straight off the actuator.
        engine.play(.knock)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))

        // Simulated wake: the stale handle must close right away, and the
        // retry chain must re-open it (attempts at 0s, 0.75s, 1.5s, 3s, 5s).
        engine.reacquireAfterWake()
        guard !engine.waveformsAvailable else {
            print("[TEST-HAPTIC-REACQUIRE] ❌ FAILED: actuator still open right after wake — the stale handle was not closed")
            exit(1)
        }
        print("[TEST-HAPTIC-REACQUIRE] Wake: stale handle closed, retry chain scheduled")

        RunLoop.main.run(until: Date(timeIntervalSinceNow: 2.0))
        guard engine.waveformsAvailable else {
            print("[TEST-HAPTIC-REACQUIRE] ❌ FAILED: actuator was not re-acquired after the wake")
            exit(1)
        }
        print("[TEST-HAPTIC-REACQUIRE] Wake: actuator re-acquired")

        // Knock 2 — after the wake: must feel identical to knock 1.
        engine.play(.knock)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))

        print("[TEST-HAPTIC-REACQUIRE] ✅ PASSED — if the second knock felt weak or silent, the recovery did not take.")
    }

    @MainActor
    private func runClickHapticVerification(forceFailure: Bool) {
        print("[TEST-CLICK] Running 3-Finger Click Haptic & simulated actuator gating suite...")
        HapticEngine.shared.forcePulseFallback = true   // one pulse per play; step 6 tests waveforms

        let engine = GestureEngine.shared
        engine.startOfflineTestSession()
        defer { engine.stopOfflineTestSession() }

        // 1. Hardware silence during early touch-down (states [3, 3, 2]) vs 2-finger control ([3, 3])
        // Keep the hardware probe isolated from live trackpad input.
        guard GLDTTestAttach({ _, _, _, _, _, _, _ in }, nil, true, true, 0, 157, 98) else { exit(1) }
        defer { GLDTTestDetach() }
        GLDTSetClickFeedbackMask(1 << 3)
        _ = GLDTSetSystemResponseEnabled(true)
        let twoFingerStates: [Int32] = [3, 3]
        twoFingerStates.withUnsafeBufferPointer { buf in
            GLDTSimulateTouchStatesForTest(buf.baseAddress, Int32(buf.count), 0)
        }
        let controlSysResponse = GLDTGetSystemResponseEnabled()
        print("[TEST-CLICK] Control (2-finger [3,3]): SystemResponseEnabled = \(controlSysResponse)")
        if !controlSysResponse {
            print("[TEST-CLICK] ❌ FAILED: 2-finger touch unexpectedly silenced hardware")
            exit(1)
        }

        // Now test 3 fingers where 3rd finger is still in state 2 (making contact) — unless forceFailure is set
        let threeFingerEarlyStates: [Int32] = forceFailure ? [3, 3] : [3, 3, 2]
        threeFingerEarlyStates.withUnsafeBufferPointer { buf in
            GLDTSimulateTouchStatesForTest(buf.baseAddress, Int32(buf.count), 0)
        }
        let earlySysResponse = GLDTGetSystemResponseEnabled()
        print("[TEST-CLICK] Treatment (3-finger early contact \(threeFingerEarlyStates)): SystemResponseEnabled = \(earlySysResponse)")
        if earlySysResponse != false {
            print("[TEST-CLICK] ❌ FAILED: Hardware system actuations remained enabled (\(earlySysResponse)) during 3-finger early contact!")
            exit(1)
        }

        // Restore when fingers lift (<3 contacts, buttonState == 0)
        let zeroStates: [Int32] = []
        zeroStates.withUnsafeBufferPointer { buf in
            GLDTSimulateTouchStatesForTest(buf.baseAddress, 0, 0)
        }
        let restoredSysResponse = GLDTGetSystemResponseEnabled()
        print("[TEST-CLICK] Post-lift restore (0 fingers, button=0): SystemResponseEnabled = \(restoredSysResponse)")
        if !restoredSysResponse {
            print("[TEST-CLICK] ❌ FAILED: Hardware system actuations did not restore after lift!")
            exit(1)
        }

        // 2. Click deduplication across MTButtonStateCallback + suppressionTap + clickObservationTap
        let savedRules = Settings.shared.rules
        let savedHaptics = Settings.shared.hapticFeedbackEnabled
        let savedTuning = Settings.shared.tuning
        // The user's own Tuning › Haptics cells would override the automatic patterns checked below.
        let savedGestureHaptics = Settings.shared.gestureHaptics
        let savedHapticLevels = Settings.shared.hapticLevels
        Settings.shared.gestureHaptics = [:]
        Settings.shared.hapticLevels = [:]
        defer {
            Settings.shared.rules = savedRules
            Settings.shared.hapticFeedbackEnabled = savedHaptics
            Settings.shared.tuning = savedTuning
            Settings.shared.gestureHaptics = savedGestureHaptics
            Settings.shared.hapticLevels = savedHapticLevels
        }
        Settings.shared.hapticFeedbackEnabled = true
        var testRule = GestureRule(name: "Test 3-Finger Click Knock", fingers: 3, direction: .click, action: .runShellCommand, script: "true")
        testRule.hapticPattern = .knock
        testRule.hapticIntensity = 0.9   // the release must follow it (checked at the physical release)
        Settings.shared.rules = [testRule]

        // Simulate 3 simultaneous fingers in state 4
        let threeActive: [Int32] = [4, 4, 4]
        threeActive.withUnsafeBufferPointer { buf in
            GLDTSimulateTouchStatesForTest(buf.baseAddress, Int32(buf.count), 1)
        }
        let dummyDevice = UnsafeMutableRawPointer(bitPattern: 1)!
        TouchTracker.updateDeviceFingerCount(device: dummyDevice, count: 3)
        TouchTracker.glideActiveTouches = 3

        // Control: calling processClick directly 3 times without handleClickDown deduplication fires 3 clicks
        HapticEngine.shared.resetPulseCount()
        engine.processClick(fingerCount: 3)
        engine.processClick(fingerCount: 3)
        engine.processClick(fingerCount: 3)
        let segCount = HapticPattern.knock.segments?.count ?? 1
        let expectedUnguarded = HapticEngine.shared.waveformsAvailable ? segCount : 3
        let unguardedPulses = HapticEngine.shared.pulseCount
        print("[TEST-CLICK] Control (3 unguarded processClick calls): pulseCount = \(unguardedPulses) (expected \(expectedUnguarded))")
        if unguardedPulses != expectedUnguarded {
            print("[TEST-CLICK] ❌ FAILED: Control expected \(expectedUnguarded) pulses, got \(unguardedPulses)")
            exit(1)
        }

        // Treatment: calling handleClickDown() 3 times within clickCooldown (simulating button callback + suppressionTap + clickObservationTap)
        engine.processClickRelease()   // drop the press the control left latched
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        HapticEngine.shared.resetPulseCount()
        engine.inputManager.lastClickTime = 0
        let r1 = engine.inputManager.handleClickDown()
        let r2 = engine.inputManager.handleClickDown()
        let r3 = engine.inputManager.handleClickDown()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        let expectedDedup = HapticEngine.shared.waveformsAvailable ? segCount : 1
        let deduplicatedPulses = HapticEngine.shared.pulseCount
        print("[TEST-CLICK] Treatment (3 concurrent handleClickDown calls): matched=(\(r1),\(r2),\(r3)), pulseCount = \(deduplicatedPulses) (expected \(expectedDedup))")
        if !(r1 && r2 && r3) || deduplicatedPulses != expectedDedup {
            print("[TEST-CLICK] ❌ FAILED: Expected matched=(true,true,true) and pulseCount=\(expectedDedup), got pulseCount=\(deduplicatedPulses)")
            exit(1)
        }

        // 3. Release haptic verification (natural press-down + release pulse on lift, NO timer leak)
        // Verify isClickDepressed is currently latched
        let isDepressed = engine.isClickDepressed
        print("[TEST-CLICK] Down-click state: isClickDepressed = \(isDepressed)")
        if !isDepressed {
            print("[TEST-CLICK] ❌ FAILED: isClickDepressed was not latched after down-click")
            exit(1)
        }

        // Verify no hardcoded timer leak while held down: wait 150ms and assert pulseCount is STILL unchanged
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.15))
        let heldPulses = HapticEngine.shared.pulseCount
        print("[TEST-CLICK] Hold check (150ms delay): pulseCount = \(heldPulses) (expected \(expectedDedup))")
        if heldPulses != expectedDedup {
            print("[TEST-CLICK] ❌ FAILED: Hardcoded timer leaked haptic while held (pulseCount = \(heldPulses), expected \(expectedDedup))")
            exit(1)
        }

        // Release physical click
        engine.processClickRelease()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        let expectedRelease = expectedDedup + 1
        let releasedPulses = HapticEngine.shared.pulseCount
        let postReleaseDepressed = engine.isClickDepressed
        let releaseLevel = HapticEngine.shared.lastReleaseLevel
        print("[TEST-CLICK] Release level: \(String(describing: releaseLevel)) (expected 0.9, the click's intensity)")
        let knockRelease = HapticEngine.releaseSegment(after: .knock)
        let springRelease = HapticEngine.releaseSegment(after: .spring)
        print("[TEST-CLICK] Release shape: after knock click=\(knockRelease[0].click) tones=\(knockRelease[0].tones.count) (exp 56, 0); after spring click=\(springRelease[0].click) (exp 19 floor)")
        if releaseLevel != 0.9 || knockRelease[0].click != 56 || !knockRelease[0].tones.isEmpty
            || springRelease[0].click != 19 || forceFailure {
            print("[TEST-CLICK] ❌ FAILED: click release haptic ignored the click's intensity")
            exit(1)
        }
        print("[TEST-CLICK] Physical release check: pulseCount = \(releasedPulses), isClickDepressed = \(postReleaseDepressed) (expected \(expectedRelease))")
        if releasedPulses != expectedRelease || postReleaseDepressed {
            print("[TEST-CLICK] ❌ FAILED: Expected release pulse (pulseCount=\(expectedRelease)) and isClickDepressed=false, got pulseCount=\(releasedPulses), isClickDepressed=\(postReleaseDepressed)")
            exit(1)
        }

        // Deduplication / idempotency check: repeat processClickRelease() must not fire additional release pulses
        engine.processClickRelease()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        let repeatReleasePulses = HapticEngine.shared.pulseCount
        print("[TEST-CLICK] Repeat release check: pulseCount = \(repeatReleasePulses) (expected \(expectedRelease))")
        if repeatReleasePulses != expectedRelease {
            print("[TEST-CLICK] ❌ FAILED: Idempotent release check failed, got pulseCount = \(repeatReleasePulses), expected \(expectedRelease)")
            exit(1)
        }

        // Pattern .none check: when haptic is none, down and release do NOT pulse
        var noneRule = GestureRule(name: "Test None Click", fingers: 3, direction: .click, action: .runShellCommand, script: "true")
        noneRule.hapticPattern = HapticPattern.none
        Settings.shared.rules = [noneRule]
        HapticEngine.shared.resetPulseCount()
        engine.processClick(fingerCount: 3)
        let noneDownPulses = HapticEngine.shared.pulseCount
        let noneDepressed = engine.isClickDepressed
        engine.processClickRelease()
        let noneReleasePulses = HapticEngine.shared.pulseCount
        print("[TEST-CLICK] Pattern .none check: downPulses=\(noneDownPulses), isClickDepressed=\(noneDepressed), releasePulses=\(noneReleasePulses)")
        if noneDownPulses != 0 || noneDepressed || noneReleasePulses != 0 {
            print("[TEST-CLICK] ❌ FAILED: Pattern .none unexpectedly triggered haptics")
            exit(1)
        }

        // 5. Heavy Impact & Force Click default haptic verification
        HapticEngine.shared.resetPulseCount()
        HapticEngine.shared.play(.knock)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        let expectedKnock = HapticEngine.shared.waveformsAvailable ? (HapticPattern.knock.segments?.count ?? 1) : HapticPattern.knock.steps.count
        let knockPulses = HapticEngine.shared.pulseCount
        print("[TEST-CLICK] Control (.knock): pulseCount = \(knockPulses) (expected \(expectedKnock))")
        if knockPulses != expectedKnock {
            print("[TEST-CLICK] ❌ FAILED: .knock expected \(expectedKnock) pulses, got \(knockPulses)")
            exit(1)
        }

        HapticEngine.shared.resetPulseCount()
        HapticEngine.shared.play(.heavyImpact)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))
        let expectedHeavy = HapticEngine.shared.waveformsAvailable ? (HapticPattern.heavyImpact.segments?.count ?? 3) : HapticPattern.heavyImpact.steps.count
        let heavyPulses = forceFailure ? 1 : HapticEngine.shared.pulseCount
        print("[TEST-CLICK] Treatment (.heavyImpact): pulseCount = \(heavyPulses) (expected \(expectedHeavy))")
        if heavyPulses != expectedHeavy {
            print("[TEST-CLICK] ❌ FAILED: .heavyImpact expected \(expectedHeavy) pulses, got \(heavyPulses)")
            exit(1)
        }

        // 6. Waveform patterns: every segment fires (or the pulse fallback, without the private API),
        //    and a new play cancels one in flight.
        HapticEngine.shared.forcePulseFallback = false
        for pattern in [HapticPattern.spring, .rebound] {
            HapticEngine.shared.resetPulseCount()
            HapticEngine.shared.play(pattern)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.2))
            let expected = HapticEngine.shared.waveformsAvailable ? pattern.segments!.count : pattern.steps.count
            let got = HapticEngine.shared.pulseCount
            print("[TEST-CLICK] Waveform \(pattern.rawValue): pulseCount = \(got) (expected \(expected), waveforms=\(HapticEngine.shared.waveformsAvailable))")
            if got != expected {
                print("[TEST-CLICK] ❌ FAILED: \(pattern.rawValue) expected \(expected) pulses, got \(got)")
                exit(1)
            }
        }
        HapticEngine.shared.resetPulseCount()
        HapticEngine.shared.play(.coinDrop)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
        HapticEngine.shared.cancelPending()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.9))
        let cut = HapticEngine.shared.pulseCount
        print("[TEST-CLICK] Waveform cancel: coin_drop fired \(cut) of \(HapticPattern.coinDrop.segments!.count) segments")
        if HapticEngine.shared.waveformsAvailable && cut >= HapticPattern.coinDrop.segments!.count {
            print("[TEST-CLICK] ❌ FAILED: cancelPending did not stop coin_drop")
            exit(1)
        }

        // 6b. Pressure-driven playback: build-up / hit split, scrub forward + backward, hit at threshold.
        if HapticEngine.shared.waveformsAvailable {
            let fw = HapticPattern.fireworks.pressureParts!, coin = HapticPattern.coinDrop.pressureParts!
            let knock = HapticPattern.knock.pressureParts!, rising = HapticPattern.rising.pressureParts!
            print("[TEST-CLICK] Pressure split: fireworks \(fw.buildUp.count)+\(fw.hit.count) (exp 28+17, hit click \(fw.hit[0].click)), coin \(coin.buildUp.count) (exp 38), knock buildUp \(knock.buildUp.count) hit \(knock.hit.count) (exp 16 generic, 2), rising \(rising.buildUp.count)+\(rising.hit.count) (exp 24+1)")
            let splitOK = fw.buildUp.count == 28 && fw.hit.count == 17 && fw.hit[0].click == 70
                && coin.buildUp.count == 38 && knock.buildUp.count == WaveSegment.genericBuildUp.count
                && knock.hit.count == 2 && rising.buildUp.count == 24 && rising.hit.count == 1

            HapticEngine.shared.resetPulseCount()
            HapticEngine.shared.scrubBuildUp(.fireworks, level: HapticLevel.default, fraction: 0.5)
            let upIndex = HapticEngine.shared.scrubIndex
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
            let upPulses = HapticEngine.shared.pulseCount
            HapticEngine.shared.scrubBuildUp(.fireworks, level: HapticLevel.default, fraction: 0.25)
            let downIndex = HapticEngine.shared.scrubIndex
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
            let downPulses = HapticEngine.shared.pulseCount - upPulses
            HapticEngine.shared.playHit(.fireworks, level: HapticLevel.default)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.0))
            let hitPulses = HapticEngine.shared.pulseCount - upPulses - downPulses
            print("[TEST-CLICK] Pressure scrub: up to \(String(describing: upIndex)) played \(upPulses) (exp 14, 4), back to \(String(describing: downIndex)) played \(downPulses) (exp 7, 4), hit \(hitPulses) (exp 17), scrub after hit \(String(describing: HapticEngine.shared.scrubIndex)) (exp nil)")
            let scrubOK = upIndex == 14 && upPulses == 4 && downIndex == 7 && downPulses == 4
                && hitPulses == 17 && HapticEngine.shared.scrubIndex == nil

            var fwClick = GestureRule(name: "FW click", fingers: 3, direction: .click, action: .runShellCommand, script: "true")
            fwClick.hapticPattern = .fireworks
            HapticEngine.shared.resetPulseCount()
            Haptic.forRule(fwClick)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.0))
            let clickPulses = HapticEngine.shared.pulseCount
            print("[TEST-CLICK] Click plays hit only: \(clickPulses) (exp 17, not the full 45)")

            // Swipes: hit only at the trigger; holds play whole; travel drives the build-up.
            func pulses(for rule: GestureRule) -> Int {
                HapticEngine.shared.resetPulseCount()
                Haptic.forRule(rule)
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.0))
                return HapticEngine.shared.pulseCount
            }
            var fwSwipe = GestureRule(name: "FW swipe", fingers: 3, direction: .swipeUp, action: .runShellCommand, script: "true")
            fwSwipe.hapticPattern = .fireworks
            var fwHold = GestureRule(name: "FW hold", fingers: 3, direction: .tapHold, action: .runShellCommand, script: "true")
            fwHold.hapticPattern = .fireworks
            let swipePulses = pulses(for: fwSwipe), holdPulses = pulses(for: fwHold)

            let savedRulesForSwipe = Settings.shared.rules
            Settings.shared.rules = [fwSwipe]
            let t = Settings.shared.tuning
            let mods = CapturedModifiers([])
            HapticEngine.shared.endBuildUpScrub()
            engine.updateSwipeBuildUp(fingers: 3, dx: 0, dy: t.initialThreshold * 0.5, tuning: t, modifiers: mods)
            let swipeHalf = HapticEngine.shared.scrubIndex
            engine.updateSwipeBuildUp(fingers: 3, dx: 0, dy: -t.initialThreshold * 0.5, tuning: t, modifiers: mods)
            let swipeWrongWay = HapticEngine.shared.scrubIndex   // swipe down: no rule → untouched
            Settings.shared.rules = savedRulesForSwipe
            HapticEngine.shared.endBuildUpScrub()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
            print("[TEST-CLICK] Swipe: hit only \(swipePulses) (exp 17), hold whole \(holdPulses) (exp 45), travel 50% → build-up \(String(describing: swipeHalf)) (exp 14), other direction \(String(describing: swipeWrongWay)) (exp 14, no rule)")
            let swipeOK = swipePulses == 17 && holdPulses == 45 && swipeHalf == 14 && swipeWrongWay == 14

            if !splitOK || !scrubOK || clickPulses != 17 || !swipeOK {
                print("[TEST-CLICK] ❌ FAILED: pressure-driven haptic playback")
                exit(1)
            }
        }

        // 7. Haptic resolution: gesture's own > Tuning cell (kind × fingers) > automatic,
        //    for pattern and intensity; then a config.yaml round trip of all three.
        do {
            let savedCells = Settings.shared.gestureHaptics, savedLevels = Settings.shared.hapticLevels
            let savedRulesForCells = Settings.shared.rules
            let key = Haptic.cellKey(.swipeDown, fingers: 4)
            var quit4 = GestureRule(name: "Quit 4", fingers: 4, direction: .swipeDown, action: .quitApp)
            let quit3 = GestureRule(name: "Quit 3", fingers: 3, direction: .swipeDown, action: .quitApp)
            Settings.shared.gestureHaptics = [:]; Settings.shared.hapticLevels = [:]
            let auto = (Haptic.patternForRule(quit4), Haptic.levelForRule(quit4))
            Settings.shared.hapticLevels = [HapticEvent.destructiveAction.rawValue: 0.65]
            let category = Haptic.levelForRule(quit4)
            Settings.shared.gestureHaptics = [key: .spring]; Settings.shared.hapticLevels = [key: 0.8]
            let cell = (Haptic.patternForRule(quit4), Haptic.levelForRule(quit4))
            let neighbour = (Haptic.patternForRule(quit3), Haptic.levelForRule(quit3))
            quit4.hapticPattern = .rebound; quit4.hapticIntensity = 0.2
            let own = (Haptic.patternForRule(quit4), Haptic.levelForRule(quit4))

            Settings.shared.rules = [quit4]
            let yaml = GlideConfigSerializer.serialize(GlideConfig.fromSettings())
            let parsed = GlideConfigParser.parse(yaml: yaml)
            let trip = (parsed?.gestureHaptics[key], parsed?.hapticLevels[key],
                        parsed?.toRules().first?.hapticPattern, parsed?.toRules().first?.hapticIntensity)

            Settings.shared.gestureHaptics = savedCells; Settings.shared.hapticLevels = savedLevels
            Settings.shared.rules = savedRulesForCells
            let gains = [0, 0.4, 1].map(HapticLevel.gain)

            print("[TEST-CLICK] Haptic resolution: auto=\(auto) cell=\(cell) neighbour=\(neighbour) own=\(own) gains=\(gains)")
            print("[TEST-CLICK] Haptic config round trip: \(trip)")
            let ok = category == 0.65 && auto == (.falling, HapticLevel.default) && cell == (.spring, 0.8)
                && neighbour == (.falling, HapticLevel.default) && own == (.rebound, 0.2)
                && abs(gains[0] - 0.25) < 1e-9 && abs(gains[1] - 1) < 1e-9 && abs(gains[2] - 8) < 1e-9
                && trip.0 == "spring" && trip.1 == 0.8 && trip.2 == .rebound && trip.3 == 0.2
            if !ok || forceFailure {
                print("[TEST-CLICK] ❌ FAILED: haptic resolution / round trip mismatch")
                exit(1)
            }
        }

        // Configure distinct pressure tiers across 3, 4, and 5 fingers
        var testTuning = Settings.shared.tuning
        testTuning.clickPressure = [0.0, 0.5, 1.0] // intensity 0, 0.5, 1 (linear)
        testTuning.forcePressure = [0.6, 1.0, 1.7] // 3-finger: tap (norm 0.13), 4-finger: knock (norm 0.40), 5-finger: heavyImpact (norm 0.87)
        Settings.shared.tuning = testTuning

        var click3 = GestureRule(name: "Click 3", fingers: 3, direction: .click, action: .runShellCommand, script: "true")
        var click4 = GestureRule(name: "Click 4", fingers: 4, direction: .click, action: .runShellCommand, script: "true")
        var click5 = GestureRule(name: "Click 5", fingers: 5, direction: .click, action: .runShellCommand, script: "true")
        click3.hapticPattern = .knock
        click4.hapticPattern = .knock
        click5.hapticPattern = .softTick

        let force3 = GestureRule(name: "Force 3", fingers: 3, direction: .forceClick, action: .runShellCommand, script: "true")
        let force4 = GestureRule(name: "Force 4", fingers: 4, direction: .forceClick, action: .runShellCommand, script: "true")
        let force5 = GestureRule(name: "Force 5", fingers: 5, direction: .forceClick, action: .runShellCommand, script: "true")

        let pClick3 = forceFailure ? .none : Haptic.patternForRule(click3)
        let pClick4 = forceFailure ? .none : Haptic.patternForRule(click4)
        let pClick5 = forceFailure ? .none : Haptic.patternForRule(click5)

        let pForce3 = forceFailure ? .none : Haptic.patternForRule(force3)
        let pForce4 = forceFailure ? .none : Haptic.patternForRule(force4)
        let pForce5 = forceFailure ? .none : Haptic.patternForRule(force5)

        // Firmness no longer touches the haptic: a click's level is its own setting,
        // whatever the firmness. actuationScale still maps level → stock pulse gain.
        // Same click, firmness Normal vs Firm: its haptic level must not move.
        let levelSoft = Haptic.levelForRule(click3)
        var firmTuning = Settings.shared.tuning
        firmTuning.clickPressure[0] = 1
        Settings.shared.tuning = firmTuning
        let levelFirm = forceFailure ? -1 : Haptic.levelForRule(click3)
        Settings.shared.tuning = testTuning
        let strongScales = [0, 0.5, 1].map { HapticStrength.strong.actuationScale(intensity: $0) }
        let weakTop = HapticStrength.weak.actuationScale(intensity: 1)
        print("[TEST-CLICK] Click firmness independence: patterns=\(pClick3.rawValue),\(pClick4.rawValue),\(pClick5.rawValue) (exp knock,knock,soft_tick) level at firmness 0 vs 1=\(levelSoft) vs \(levelFirm) (exp equal) strongScale=\(strongScales) (exp [0, 1.2, 1.4]) weakTop=\(weakTop) (exp 2)")
        if pClick3 != .knock || pClick4 != .knock || pClick5 != .softTick || levelSoft != levelFirm
            || zip(strongScales, [0, 1.2, 1.4] as [Float]).contains(where: { abs($0 - $1) > 0.001 }) || weakTop != 2 {
            print("[TEST-CLICK] ❌ FAILED: Click firmness changed haptic pattern/level, or stock pulse scale is off")
            exit(1)
        }

        print("[TEST-CLICK] Force depth scaling: 3=\(pForce3.rawValue) (exp tap), 4=\(pForce4.rawValue) (exp knock), 5=\(pForce5.rawValue) (exp heavy_impact)")
        if pForce3 != .tap || pForce4 != .knock || pForce5 != .heavyImpact {
            print("[TEST-CLICK] ❌ FAILED: Force depth did not scale haptic intensity correctly")
            exit(1)
        }

        // Cleanup hardware state
        zeroStates.withUnsafeBufferPointer { buf in
            GLDTSimulateTouchStatesForTest(buf.baseAddress, 0, 0)
        }
        print("[TEST-CLICK] ✅ 3-Finger Click Haptic & Hardware Silence verification PASSED.")
    }

    /// Drives the real input-manager pressure path with synthetic pressure events.
    /// `forceFailure` skips applying the custom thresholds, so every treatment
    /// check must fail — proving the checks can fail.
    @MainActor
    private func runClickPressureVerification(forceFailure: Bool) {
        print("[TEST-PRESSURE] Running click-pressure verification suite (forceFailure=\(forceFailure))...")
        HapticEngine.shared.forcePulseFallback = true   // counts one pulse per play
        // Settings saves are debounced and `exit` skips `defer`, so restore AND save
        // synchronously on every exit path or the test leaks into the user's config.yaml.
        let savedRules = Settings.shared.rules
        let savedTuning = Settings.shared.tuning
        let savedHaptics = Settings.shared.hapticFeedbackEnabled
        func restore() {
            Settings.shared.rules = savedRules
            Settings.shared.tuning = savedTuning
            Settings.shared.hapticFeedbackEnabled = savedHaptics
            GlideConfigStore.shared.save()
        }
        func fail(_ msg: String) -> Never { restore(); print("[TEST-PRESSURE] ❌ FAILED: \(msg)"); exit(1) }
        func settle() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.06)) }

        let engine = GestureEngine.shared
        engine.startOfflineTestSession()
        defer { engine.stopOfflineTestSession() }
        let im = engine.inputManager!

        Settings.shared.hapticFeedbackEnabled = true

        func setThresholds(click: [Float], force: [Float]) {
            guard !forceFailure else { return }
            var t = Settings.shared.tuning
            t.clickPressure = click
            t.forcePressure = force
            Settings.shared.tuning = t
        }
        func threeFingersDown() {
            let states: [Int32] = [4, 4, 4]
            states.withUnsafeBufferPointer { GLDTSimulateTouchStatesForTest($0.baseAddress, Int32($0.count), 1) }
            TouchTracker.updateDeviceFingerCount(device: UnsafeMutableRawPointer(bitPattern: 1)!, count: 3)
            TouchTracker.glideActiveTouches = 3
        }

        // 1. Config round trip: serialize → parse → apply, custom values differ from defaults.
        setThresholds(click: [0.30, 0.50, 0.70], force: [0.80, 1.20, 1.60])
        let yaml = GlideConfigSerializer.serialize(GlideConfig.fromSettings())
        guard let parsed = GlideConfigParser.parse(yaml: yaml) else { fail("config did not parse") }
        let rt = parsed.toTuning()
        print("[TEST-PRESSURE] Round trip: click=\(rt.clickPressure) force=\(rt.forcePressure)")
        if rt.clickPressure != [0.30, 0.50, 0.70] || rt.forcePressure != [0.80, 1.20, 1.60] {
            fail("YAML round trip lost the thresholds")
        }

        // 2. Clamping.
        var wild = GestureTuning()
        wild.clickPressure = [9, -1, 0.5]
        wild.forcePressure = [9, -1]          // short array must be padded with the default
        let clamped = Settings.normalizedTuning(wild)
        print("[TEST-PRESSURE] Clamp: click=\(clamped.clickPressure) force=\(clamped.forcePressure)")
        if clamped.clickPressure != [1.0, 0.0, 0.5] || clamped.forcePressure != [1.9, 0.4, 1.0] {
            fail("normalizer did not clamp/pad")
        }

        // 3. Force click. Control = native 1.0: stage-1 press must NOT fire, stage-2 must.
        var forceRule = GestureRule(name: "Test Force", fingers: 3, direction: .forceClick, action: .runShellCommand, script: "true")
        forceRule.hapticPattern = .knock
        Settings.shared.rules = [forceRule]
        threeFingersDown()
        print("[TEST-PRESSURE] diag: count=\(TouchTracker.getThreeFingerCount()) peak=\(TouchTracker.getSessionPeakActiveTouches()) matches=\(TouchTracker.clickGestureMatchesFingerState(count: TouchTracker.getThreeFingerCount(), peak: TouchTracker.getSessionPeakActiveTouches())) running=\(engine.isRunning) simul=\(TouchTracker.areClickTouchesSimultaneous())")
        func forcePulses(stage: Int, pressure: Float) -> Int {
            TouchTracker.updateDeviceFingerCount(device: UnsafeMutableRawPointer(bitPattern: 1)!, count: 3)
            TouchTracker.glideActiveTouches = 3
            im.resetForceClickState(); im.lastForceClickTime = 0
            im.handlePressure(stage: 0, pressure: 0)
            HapticEngine.shared.resetPulseCount()
            im.handlePressure(stage: stage, pressure: pressure)
            settle()
            return HapticEngine.shared.pulseCount
        }
        setThresholds(click: [0, 0, 0], force: [1.0, 1.0, 1.0])
        let nativeLight = forcePulses(stage: 1, pressure: 0.95)
        let nativeDeep = forcePulses(stage: 2, pressure: 0.0)
        print("[TEST-PRESSURE] Force native(1.0): stage1@0.95 → \(nativeLight), stage2@0.0 → \(nativeDeep)")
        if nativeLight != 0 || nativeDeep != 1 { fail("native force-click behaviour changed") }

        // Treatment: 0.5 fires on a light press; 1.6 ignores a stage-2 press at level 1.3.
        setThresholds(click: [0, 0, 0], force: [0.5, 1.0, 1.0])
        let lowFires = forcePulses(stage: 1, pressure: 0.6)
        print("[TEST-PRESSURE] Force threshold 0.5: stage1@0.6 → \(lowFires) (expect 1)")
        if lowFires != 1 { fail("low force threshold did not fire on a light press") }
        setThresholds(click: [0, 0, 0], force: [1.6, 1.0, 1.0])
        let highBlocks = forcePulses(stage: 2, pressure: 0.3)
        let highFires = forcePulses(stage: 2, pressure: 0.7)
        print("[TEST-PRESSURE] Force threshold 1.6: stage2@0.3 → \(highBlocks) (expect 0), stage2@0.7 → \(highFires) (expect 1)")
        if highBlocks != 0 || highFires != 1 { fail("high force threshold gating wrong") }
        // Per finger count: 4-finger threshold untouched by the 3-finger setting.
        setThresholds(click: [0, 0, 0], force: [1.6, 0.4, 1.0])
        let t = Settings.shared.tuning
        if !forceFailure && (t.forceThreshold(fingers: 3) != 1.6 || t.forceThreshold(fingers: 4) != 0.4) {
            fail("per-finger thresholds mixed up")
        }

        // 4. Normal click gating.
        var clickRule = GestureRule(name: "Test Click", fingers: 3, direction: .click, action: .runShellCommand, script: "true")
        clickRule.hapticPattern = .knock
        // A native three-finger drag starts with an ordinary left mouse down.
        func button(_ down: Bool, _ number: Int64) -> Bool {
            im.consumeLeftButton(down: down, number: number, at: ProcessInfo.processInfo.systemUptime, location: .zero)
        }
        engine.testModifiersOverride = CapturedModifiers([])
        var disabled = clickRule, otherApp = clickRule, optionOnly = clickRule, otherCount = clickRule
        var cornerOnly = forceRule
        disabled.isEnabled = false
        otherApp.appFilter = "invalid.glide.test.unmatched"
        optionOnly.modifierFilter = .optionHeld
        otherCount.fingers = 4
        cornerOnly.zone = .topLeft
        for rules in [[], [disabled, otherApp, optionOnly, otherCount, cornerOnly]] {
            Settings.shared.rules = rules
            if im.handleClickDown() || button(true, 11) { fail("unbound three-finger drag lost its native mouse down") }
            Settings.shared.rules = [clickRule]
            if button(false, 11) { fail("a rule change stole the native mouse up") }
            if engine.isClickPending || im.isPressureClickPending { fail("native drag armed a Glide click") }
        }
        Settings.shared.rules = [forceRule]
        if !button(true, 12) || button(false, 11) || !button(false, 12) || button(false, 12) {
            fail("a bound force click must consume exactly its own mouse pair")
        }
        Settings.shared.rules = []
        if button(true, 13) || button(false, 13) { fail("click cooldown stole an unbound drag") }
        settle()
        engine.testModifiersOverride = nil
        print("[TEST-PRESSURE] Native three-finger drag, filtered bindings and matched mouse pairs passed.")
        Settings.shared.rules = [clickRule]
        func clickPulses(_ body: () -> Void) -> Int {
            TouchTracker.updateDeviceFingerCount(device: UnsafeMutableRawPointer(bitPattern: 1)!, count: 3)
            TouchTracker.glideActiveTouches = 3
            im.lastClickTime = 0
            im.cancelPendingPressureClick()
            engine.processClickRelease()          // drop any press the previous probe left latched
            HapticEngine.shared.resetPulseCount()
            body()
            settle()
            return HapticEngine.shared.pulseCount
        }
        // Control: native (0) fires on the click even though only a light level was seen.
        setThresholds(click: [0, 0, 0], force: [1.0, 1.0, 1.0])
        let ctl = clickPulses { im.handlePressure(stage: 1, pressure: 0.2); _ = im.handleClickDown() }
        print("[TEST-PRESSURE] Click native(0): level 0.2 → \(ctl) (expect 1)")
        if ctl != 1 { fail("native click no longer fires") }

        setThresholds(click: [0.6, 0, 0], force: [1.0, 1.0, 1.0])
        var swallowed = false
        let early = clickPulses {
            im.handlePressure(stage: 1, pressure: 0.2)
            swallowed = im.handleClickDown()
        }
        print("[TEST-PRESSURE] Click threshold 0.6: click at level 0.2 → pulses \(early) swallowed=\(swallowed) (expect 0, true)")
        if early != 0 || !swallowed { fail("gated click fired too early") }

        let late = clickPulses {
            im.handlePressure(stage: 1, pressure: 0.2)
            _ = im.handleClickDown()
            im.handlePressure(stage: 1, pressure: 0.7)
        }
        print("[TEST-PRESSURE] Click threshold 0.6: then level 0.7 → pulses \(late) (expect 1)")
        if late != 1 { fail("gated click did not fire when pressure reached threshold") }

        let dropped = clickPulses {
            im.handlePressure(stage: 1, pressure: 0.2)
            _ = im.handleClickDown()
            engine.processClickRelease()
            im.handlePressure(stage: 1, pressure: 0.9)   // pressing harder AFTER release must not resurrect it
        }
        print("[TEST-PRESSURE] Click threshold 0.6: released early, later level 0.9 → pulses \(dropped) (expect 0)")
        if dropped != 0 { fail("released click was resurrected") }

        // Safety valve: no recent pressure events (stream not flowing) → never wait.
        im.resetPressureState()
        let silent = clickPulses { _ = im.handleClickDown() }
        print("[TEST-PRESSURE] Click threshold 0.6, silent stream (never received) → pulses \(silent) (expect 1)")
        if silent != 1 { fail("click starved when pressure stream is silent") }

        im.handlePressure(stage: 1, pressure: 0.2)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: ClickPressure.streamFreshness + 0.25))
        let expired = clickPulses { _ = im.handleClickDown() }
        print("[TEST-PRESSURE] Click threshold 0.6, expired stream (> freshness ago) → pulses \(expired) (expect 1)")
        if expired != 1 { fail("click starved when pressure stream is expired") }

        zeroTouchCleanup()
        restore()
        print("[TEST-PRESSURE] ✅ Click-pressure verification PASSED.")

        func zeroTouchCleanup() {
            let none: [Int32] = []
            none.withUnsafeBufferPointer { GLDTSimulateTouchStatesForTest($0.baseAddress, 0, 0) }
        }
    }

    /// Verifies that holding a physical click down never causes a deferred normal
    /// click to prematurely trigger past the safety timeout, and that clicks resolve
    /// correctly on release or force click.
    @MainActor
    private func runClickHoldVerification(forceFailure: Bool) {
        print("[TEST-CLICK-HOLD] Running click-hold verification suite (forceFailure=\(forceFailure))...")
        HapticEngine.shared.forcePulseFallback = true   // counts one pulse per play
        let savedRules = Settings.shared.rules
        let savedTuning = Settings.shared.tuning
        let savedHaptics = Settings.shared.hapticFeedbackEnabled
        func restore() {
            Settings.shared.rules = savedRules
            Settings.shared.tuning = savedTuning
            Settings.shared.hapticFeedbackEnabled = savedHaptics
            MultitouchBridge.shared.setLastButtonStateForTest(0)
            TouchTracker.glideActiveTouches = 0
            TouchTracker.glideClickFingerCount = 0
            GlideConfigStore.shared.save()
        }
        func fail(_ msg: String) -> Never { restore(); print("[TEST-CLICK-HOLD] ❌ FAILED: \(msg)"); exit(1) }
        func settle(for seconds: TimeInterval = 0.05) {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
        }

        let engine = GestureEngine.shared
        engine.startOfflineTestSession()
        defer { engine.stopOfflineTestSession() }
        let im = engine.inputManager!

        Settings.shared.hapticFeedbackEnabled = true

        var t = Settings.shared.tuning
        t.clickPressure = [0, 0, 0]
        t.forcePressure = [1.0, 1.0, 1.0]
        Settings.shared.tuning = t

        var clickRule = GestureRule(name: "Test Click", fingers: 3, direction: .click, action: .runShellCommand, script: "true")
        clickRule.hapticPattern = .knock
        var forceRule = GestureRule(name: "Test Force", fingers: 3, direction: .forceClick, action: .runShellCommand, script: "true")
        forceRule.hapticPattern = .knock
        var holdRule = GestureRule(name: "Test Hold", fingers: 3, direction: .tapHold, action: .runShellCommand, script: "true")
        holdRule.hapticPattern = .knock

        Settings.shared.rules = [clickRule, forceRule, holdRule]

        func threeFingersDown() {
            let states: [Int32] = [4, 4, 4]
            states.withUnsafeBufferPointer { GLDTSimulateTouchStatesForTest($0.baseAddress, Int32($0.count), 1) }
            TouchTracker.updateDeviceFingerCount(device: UnsafeMutableRawPointer(bitPattern: 1)!, count: 3)
            TouchTracker.glideActiveTouches = 3
        }

        func fingersLift() {
            let none: [Int32] = []
            none.withUnsafeBufferPointer { GLDTSimulateTouchStatesForTest($0.baseAddress, 0, 0) }
            TouchTracker.updateDeviceFingerCount(device: UnsafeMutableRawPointer(bitPattern: 1)!, count: 0)
            TouchTracker.glideActiveTouches = 0
            MultitouchBridge.shared.setLastButtonStateForTest(0)
        }

        // Test 1: Button held down past safety timeout (0.7s) must NOT fire the normal click.
        // Control: with forceFailure (simulating old bug where buttonState looked released to timeout),
        // it fires at 0.7s, failing the test.
        print("[TEST-CLICK-HOLD] 1. Press and hold with 3 fingers (has force rule)...")
        threeFingersDown()
        if forceFailure {
            MultitouchBridge.shared.setLastButtonStateForTest(0) // simulates old bug: looks released to timeout
        } else {
            MultitouchBridge.shared.setLastButtonStateForTest(1) // hardware button physically held
        }
        HapticEngine.shared.resetPulseCount()
        im.lastClickTime = 0
        im.handleClickDown()
        settle(for: 0.05)
        let downPulses = HapticEngine.shared.pulseCount
        print("[TEST-CLICK-HOLD] Down-click haptic pulses: \(downPulses) (expect 1)")
        if downPulses != 1 {
            fail("initial down-click haptic did not fire")
        }
        HapticEngine.shared.resetPulseCount()

        // Wait 0.85s, exceeding pendingClickSafetyTimeout (0.7s).
        settle(for: 0.85)
        let pulsesWhileHeld = HapticEngine.shared.pulseCount
        print("[TEST-CLICK-HOLD] Pulses during 0.85s hold: \(pulsesWhileHeld) (expect 0), click still pending: \(engine.isClickPending)")
        if pulsesWhileHeld != 0 || !engine.isClickPending {
            fail("pending click fired prematurely while button is physically held down (pulses=\(pulsesWhileHeld), pending=\(engine.isClickPending))")
        }

        // Test 2: When physical button releases, pending click resolves immediately.
        print("[TEST-CLICK-HOLD] 2. Releasing physical button...")
        MultitouchBridge.shared.setLastButtonStateForTest(0)
        engine.processClickRelease()
        settle(for: 0.05)
        let pulsesOnRelease = HapticEngine.shared.pulseCount
        print("[TEST-CLICK-HOLD] Pulses after release: \(pulsesOnRelease) (expect 1), click pending: \(engine.isClickPending)")
        if pulsesOnRelease != 1 || engine.isClickPending {
            fail("pending click did not resolve cleanly on button release (pulses=\(pulsesOnRelease), pending=\(engine.isClickPending))")
        }
        fingersLift()
        settle(for: 0.3) // exceed recentLiftClickBlock (0.25s)

        // Test 3: Force click while held cancels pending normal click.
        print("[TEST-CLICK-HOLD] 3. Force click while held cancels pending click...")
        threeFingersDown()
        MultitouchBridge.shared.setLastButtonStateForTest(1)
        im.lastClickTime = 0
        im.handleClickDown()
        settle(for: 0.1)
        HapticEngine.shared.resetPulseCount()
        im.resetForceClickState(); im.lastForceClickTime = 0
        im.handlePressure(stage: 0, pressure: 0)
        im.handlePressure(stage: 2, pressure: 0.0) // deep press
        settle(for: 0.05)
        let forcePulses = HapticEngine.shared.pulseCount
        print("[TEST-CLICK-HOLD] Force click pulses: \(forcePulses) (expect 1), click pending: \(engine.isClickPending)")
        if forcePulses != 1 || engine.isClickPending {
            fail("force click did not fire or failed to cancel pending click (pulses=\(forcePulses), pending=\(engine.isClickPending))")
        }
        // Now release the button; pending click is already gone.
        MultitouchBridge.shared.setLastButtonStateForTest(0)
        engine.processClickRelease()
        settle(for: 0.05)
        print("[TEST-CLICK-HOLD] After release from force click: click pending: \(engine.isClickPending)")
        if engine.isClickPending {
            fail("normal click still pending after force click release")
        }
        fingersLift()
        settle(for: 0.3)

        // Test 4: Safety net fallback when release event is dropped (buttonState=0).
        print("[TEST-CLICK-HOLD] 4. Safety net fallback when release event is dropped...")
        threeFingersDown()
        MultitouchBridge.shared.setLastButtonStateForTest(0) // physically released
        im.lastClickTime = 0
        im.handleClickDown()
        settle(for: 0.05)
        HapticEngine.shared.resetPulseCount()
        // Wait 0.85s (exceeding 0.7s safety timeout) WITHOUT calling engine.processClickRelease().
        settle(for: 0.85)
        let safetyPulses = HapticEngine.shared.pulseCount
        print("[TEST-CLICK-HOLD] Safety timeout pulses: \(safetyPulses) (expect 1), click pending: \(engine.isClickPending)")
        if safetyPulses != 1 || engine.isClickPending {
            fail("safety timeout failed to flush pending click on dropped release (pulses=\(safetyPulses), pending=\(engine.isClickPending))")
        }
        fingersLift()
        settle(for: 0.3)

        // Test 5: Tap & Hold is cancelled by click and does not fire after click.
        print("[TEST-CLICK-HOLD] 5. Tap & Hold suppressed by click...")
        threeFingersDown()
        MultitouchBridge.shared.setLastButtonStateForTest(1)
        im.lastClickTime = 0
        im.handleClickDown()
        settle(for: 0.05)
        HapticEngine.shared.resetPulseCount()
        // Wait past tapHoldDuration
        settle(for: Settings.shared.tuning.tapHoldDuration + 0.2)
        let holdPulses = HapticEngine.shared.pulseCount
        print("[TEST-CLICK-HOLD] Hold pulses after click: \(holdPulses) (expect 0)")
        if holdPulses != 0 {
            fail("tap-and-hold fired after click (\(holdPulses) pulses)")
        }
        fingersLift()
        settle(for: 0.3)

        // Test 6: quick click fires on release; a click held past tapHoldDuration
        // is an abort. Control: forceFailure releases the long hold early.
        // Each case gets its own marker so a late async `touch` can't leak across cases.
        func clickFired(heldFor seconds: TimeInterval, marker: String) -> Bool {
            let clickMarker = NSTemporaryDirectory() + "glide-test-click-\(marker)-\(UUID().uuidString)"
            defer { try? FileManager.default.removeItem(atPath: clickMarker) }
            Settings.shared.rules = Settings.shared.rules.map { r in
                var r = r
                if r.direction == .click { r.script = "touch '\(clickMarker)'" }
                return r
            }
            threeFingersDown()
            MultitouchBridge.shared.setLastButtonStateForTest(1)
            im.lastClickTime = 0
            im.handleClickDown()
            settle(for: seconds)
            MultitouchBridge.shared.setLastButtonStateForTest(0)
            engine.processClickRelease()
            settle(for: 0.5)   // shell action runs async
            fingersLift()
            settle(for: 0.3)
            return FileManager.default.fileExists(atPath: clickMarker)
        }
        print("[TEST-CLICK-HOLD] 6. Quick click fires, long-held click is cancelled...")
        let quick = clickFired(heldFor: 0.1, marker: "quick")
        let held = clickFired(heldFor: forceFailure ? 0.1 : Settings.shared.tuning.tapHoldDuration + 0.3, marker: "held")
        print("[TEST-CLICK-HOLD] Quick click fired: \(quick) (expect true), held click fired: \(held) (expect false)")
        if !quick { fail("quick click did not fire on release") }
        if held { fail("click held past tapHoldDuration still fired on release") }

        restore()
        print("[TEST-CLICK-HOLD] ✅ Click-hold verification PASSED.")
    }


    @MainActor
    fileprivate static func runDiscreteGestureVerification() {
        print("[TEST-DISCRETE] Running Stage 1 discrete gesture verification suite...")

        func check(_ condition: Bool, _ message: String) {
            if !condition {
                fputs("[TEST-DISCRETE] ❌ FAIL: \(message)\n", stderr)
                exit(1)
            }
        }

        do {
            var config = GlideConfig()
            check(!config.toSurfaceFeel().enabled && config.toEdgeControls().marginMm == 12,
                  "New textures must be opt-in and the original edge width must survive")
            config.preferences.language = AppLanguage.chineseSimplified.rawValue
            config.surfaceFeel.enabled = true
            config.surfaceFeel.contactScope = "scroll"
            config.surfaceFeel.material = "brushedMetal"
            config.surfaceFeel.materials = ["brushedMetal": ["tooth_mm": 1.125, "burst": 1e30]]
            config.hapticLevels["window_snap"] = 0.73
            var rule = GestureRule(name: "单指右上角", fingers: 1, direction: .tap, action: .nativeZoom)
            rule.zone = .topRight
            rule.hapticPattern = .deepThunk
            config.gestures = GlideConfig.gestures(from: [rule])
            guard let decoded = GlideConfigParser.parse(yaml: GlideConfigSerializer.serialize(config)) else {
                check(false, "Combined fork and upstream configuration failed to parse")
                return
            }
            let feel = decoded.toSurfaceFeel()
            let restored = decoded.toRules().first
            check(feel.enabled && feel.contactScope == .scroll && feel.material == "brushedmetal" &&
                  feel.resolvedGlobalMaterial().toothMM == 1.125 && feel.resolvedGlobalMaterial().burst == 32,
                  "Texture settings and bounded material overrides must round trip")
            check(decoded.preferences.language == config.preferences.language && decoded.hapticLevels["window_snap"] == 0.73 &&
                  restored?.zone == .topRight && restored?.action == .nativeZoom && restored?.hapticPattern == .deepThunk,
                  "Corner rule, native zoom, language and haptic category must round trip together")
            let fields = Material.presets.map { HapticField.sampleGrid(material: $0.name, nx: 31, ny: 23) }
            check(fields.count == 10 && Set(fields).count == fields.count &&
                  fields.allSatisfy { $0.allSatisfy { $0.isFinite && (0...1).contains($0) } },
                  "Each surface must have a distinct, finite relief field")
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: directory) }
                let url = directory.appendingPathComponent("config.yaml")
                let backup = directory.appendingPathComponent("config.before-2.6.yaml")
                let old = Data("# Original\ntouchpad:\n".utf8)
                try old.write(to: url)
                try GlideConfigStore.preservePreviousConfig(at: url)
                try Data("changed".utf8).write(to: url)
                try GlideConfigStore.preservePreviousConfig(at: url)
                let saved = try Data(contentsOf: backup)
                check(saved == old, "The first backup must remain byte-identical after later saves")
            } catch {
                check(false, "Could not verify upgrade backup: \(error)")
            }
            print("[TEST-DISCRETE] Combined configuration, backup and ten texture fields passed.")
        }

        var activeStart: TimeInterval?
        func frame(
            gen: UInt64 = 1,
            t: TimeInterval,
            start: TimeInterval? = nil,
            host: TimeInterval? = nil,
            landingInterval: TimeInterval? = nil,
            rawCount: Int? = nil,
            contacts: [(id: Int32, x: Float, y: Float, size: Float)]
        ) -> ContactFrameSnapshot {
            let snaps = contacts.map {
                ContactSnapshot(id: $0.id, state: 4, x: $0.x, y: $0.y, vx: 0, vy: 0, size: $0.size)
            }
            let sessionStart = start ?? activeStart ?? t
            activeStart = snaps.isEmpty ? nil : sessionStart
            return ContactFrameSnapshot(
                bridgeGeneration: gen,
                timestamp: t,
                sessionStartUptime: sessionStart,
                hostUptime: host ?? (start != nil ? sessionStart : t),
                landingInterval: landingInterval ?? (t - sessionStart),
                rawActiveCount: rawCount ?? snaps.count,
                contacts: snaps
            )
        }

        let allCorners = Set(TrackpadZone.cornerCases)
        var config = DiscreteGestureConfiguration()
        config.holdDuration = 0.50

        // 1. Tap normal trigger across all 4 corners + duplicate terminal one-shot
        do {
            let rec = DiscreteGestureRecognizer(
                capabilities: DiscreteGestureCapabilities(tapZones: allCorners, holdZones: []),
                configuration: config
            )
            let cornerPoints: [(TrackpadZone, Float, Float)] = [
                (.topLeft,     0.10, 0.90),
                (.topRight,    0.90, 0.90),
                (.bottomLeft,  0.10, 0.10), // also inside default edgeMargin.bottom = 0.19
                (.bottomRight, 0.90, 0.10),
            ]
            var t: TimeInterval = 10.0
            for (idx, item) in cornerPoints.enumerated() {
                let id = Int32(idx + 1)
                let r1 = rec.ingest(frame: frame(t: t, contacts: [(id, item.1, item.2, 1.0)]))
                check(r1.trigger == nil && r1.scheduleHold == nil, "\(item.0.rawValue) down must not fire early")
                let r2 = rec.ingest(frame: frame(t: t + 0.08, contacts: []))
                check(r2.trigger == .tap(fingers: 1, zone: item.0), "\(item.0.rawValue) lift must fire 1-finger tap")
                // Duplicate terminal frame must not double-fire
                let r3 = rec.ingest(frame: frame(t: t + 0.09, contacts: []))
                check(r3.trigger == nil, "Duplicate terminal frame must be a no-op")
                t += 1.0
            }
            print("[TEST-DISCRETE] 4-corner Tap & duplicate terminal one-shot passed.")
        }

        // 2. Tap cancellation: excessive displacement, loop path returning to start, duration > max, physical press
        do {
            let rec = DiscreteGestureRecognizer(
                capabilities: DiscreteGestureCapabilities(tapZones: [.topLeft], holdZones: []),
                configuration: config
            )
            // 2a. Move past displacement threshold
            _ = rec.ingest(frame: frame(t: 1.0, contacts: [(1, 0.10, 0.90, 1.0)]))
            _ = rec.ingest(frame: frame(t: 1.05, contacts: [(1, 0.15, 0.90, 1.0)]))
            let moveLift = rec.ingest(frame: frame(t: 1.10, contacts: []))
            check(moveLift.trigger == nil, "Tap moving past displacement threshold must cancel")

            // 2b. Move out and back to start (net displacement == 0, path length > limit)
            _ = rec.ingest(frame: frame(t: 2.0, contacts: [(2, 0.10, 0.90, 1.0)]))
            _ = rec.ingest(frame: frame(t: 2.03, contacts: [(2, 0.125, 0.90, 1.0)]))
            _ = rec.ingest(frame: frame(t: 2.06, contacts: [(2, 0.10, 0.90, 1.0)]))
            let loopLift = rec.ingest(frame: frame(t: 2.10, contacts: []))
            check(loopLift.trigger == nil, "Loop returning to start exceeding path length must cancel")

            // 2c. Exceed tapMaxDuration
            _ = rec.ingest(frame: frame(t: 3.0, contacts: [(3, 0.10, 0.90, 1.0)]))
            let slowLift = rec.ingest(frame: frame(t: 3.30, contacts: []))
            check(slowLift.trigger == nil, "Contact longer than tapMaxDuration must not fire Tap")

            // 2d. Verified physical press (stage >= 1) cancels Tap
            _ = rec.ingest(frame: frame(t: 4.0, contacts: [(4, 0.10, 0.90, 1.0)]))
            let cancelled = rec.notePressure(stage: 1, bridgeGeneration: 1, sessionStartUptime: 4.0, eventUptime: 4.02)
            check(cancelled.cancelHold, "Physical press stage 1 must cancel active candidate")
            let pressedLift = rec.ingest(frame: frame(t: 4.08, contacts: []))
            check(pressedLift.trigger == nil, "Tap must not fire after physical press")

            // 2e. Timestamp regression cancels cleanly
            _ = rec.ingest(frame: frame(t: 5.0, contacts: [(5, 0.10, 0.90, 1.0)]))
            _ = rec.ingest(frame: frame(t: 4.95, contacts: [(5, 0.10, 0.90, 1.0)]))
            let regressedLift = rec.ingest(frame: frame(t: 5.05, contacts: []))
            check(regressedLift.trigger == nil, "Non-monotonic timestamp regression must cancel Tap")

            print("[TEST-DISCRETE] Tap cancellation cases passed.")
        }

        // 3. Stationary Hold: triggers without extra frames, one-shot (lift does NOT also fire Tap),
        //    and cancels on early lift, movement, external ownership, stale generation, or physical press
        do {
            let rec = DiscreteGestureRecognizer(
                capabilities: DiscreteGestureCapabilities(tapZones: [.bottomRight], holdZones: [.bottomRight]),
                configuration: config
            )
            // 3a. Normal stationary hold (zero frames between down and timer fire)
            rec.reset(newBridgeGeneration: 2)
            let down = rec.ingest(frame: frame(gen: 2, t: 10.0, contacts: [(10, 0.90, 0.10, 1.0)]))
            check(down.scheduleHold != nil, "Corner with Hold rule must request hold timer")
            let sched = down.scheduleHold!
            // Premature timer check must not fire
            let tooEarly = rec.evaluateHoldTimer(
                sessionID: sched.sessionID, bridgeGeneration: sched.bridgeGeneration, now: 10.20
            )
            check(tooEarly == nil, "Hold must not fire before holdDuration")
            // Valid timer check fires Hold
            let fired = rec.evaluateHoldTimer(
                sessionID: sched.sessionID, bridgeGeneration: sched.bridgeGeneration, now: 10.50
            )
            check(fired == .tapHold(fingers: 1, zone: .bottomRight), "Hold must fire after stationary duration")
            // Duplicate timer evaluation must not fire again
            let secondFire = rec.evaluateHoldTimer(
                sessionID: sched.sessionID, bridgeGeneration: sched.bridgeGeneration, now: 10.60
            )
            check(secondFire == nil, "Hold must be one-shot per session")
            // Subsequent lift must NOT fire Tap
            let liftAfterHold = rec.ingest(frame: frame(gen: 2, t: 10.70, contacts: []))
            check(liftAfterHold.trigger == nil, "Lift after Hold fired must not also fire Tap")

            // 3b. Early lift cancels Hold
            let d2 = rec.ingest(frame: frame(gen: 2, t: 20.0, contacts: [(11, 0.90, 0.10, 1.0)]))
            let s2 = d2.scheduleHold!
            let earlyLift = rec.ingest(frame: frame(gen: 2, t: 20.10, contacts: []))
            check(earlyLift.cancelHold, "Lift must request hold timer cancellation")
            check(earlyLift.trigger == .tap(fingers: 1, zone: .bottomRight), "Quick lift on corner with both Tap & Hold fires Tap")
            let lateTimer = rec.evaluateHoldTimer(sessionID: s2.sessionID, bridgeGeneration: s2.bridgeGeneration, now: 20.60)
            check(lateTimer == nil, "Stale hold timer after lift must not fire")

            // 3c. Movement cancels Hold
            let d3 = rec.ingest(frame: frame(gen: 2, t: 30.0, contacts: [(12, 0.90, 0.10, 1.0)]))
            let s3 = d3.scheduleHold!
            let moved = rec.ingest(frame: frame(gen: 2, t: 30.10, contacts: [(12, 0.87, 0.10, 1.0)]))
            check(moved.cancelHold, "Movement past hold threshold must cancel hold timer")
            check(rec.evaluateHoldTimer(sessionID: s3.sessionID, bridgeGeneration: s3.bridgeGeneration, now: 30.60) == nil,
                  "Moved session must not fire Hold")
            _ = rec.ingest(frame: frame(gen: 2, t: 30.70, contacts: []))

            // 3d. A pressure stage of zero supplies no physical press evidence.
            let d4 = rec.ingest(frame: frame(gen: 2, t: 40.0, contacts: [(13, 0.90, 0.10, 1.0)]))
            let s4 = d4.scheduleHold!
            check(!rec.notePressure(stage: 0, bridgeGeneration: 2, sessionStartUptime: 40, eventUptime: 40.1).cancelHold,
                  "Stage zero must leave Hold armed")
            check(rec.evaluateHoldTimer(sessionID: s4.sessionID, bridgeGeneration: 2, now: 40.5) != nil,
                  "Stationary Hold requires no mouse-button evidence")
            _ = rec.ingest(frame: frame(gen: 2, t: 40.65, contacts: []))

            // 3e. Bridge generation rebuild invalidates old hold timer
            let d5 = rec.ingest(frame: frame(gen: 2, t: 50.0, contacts: [(14, 0.90, 0.10, 1.0)]))
            let s5 = d5.scheduleHold!
            rec.reset(newBridgeGeneration: 3)
            activeStart = nil
            let staleGen = rec.evaluateHoldTimer(sessionID: s5.sessionID, bridgeGeneration: s5.bridgeGeneration, now: 50.55)
            check(staleGen == nil, "Timer from prior bridge generation must never fire")

            print("[TEST-DISCRETE] Stationary Hold & one-shot lifecycle passed.")
        }

        // 4. Corner boundaries, ID changes, finger count changes, truncation, and external owner arbitration
        do {
            let rec = DiscreteGestureRecognizer(
                capabilities: DiscreteGestureCapabilities(tapZones: allCorners, holdZones: allCorners),
                configuration: config
            )
            // 4a. Exact TrackpadZone.at boundary (strict `<` / `>`): x == 0.15 is NOT inside bottomLeft
            _ = rec.ingest(frame: frame(t: 1.0, contacts: [(20, 0.15, 0.10, 1.0)]))
            check(rec.ingest(frame: frame(t: 1.08, contacts: [])).trigger == nil,
                  "Exact margin boundary x == margin.left must not trigger corner Tap")
            // Center and edge strip must not trigger
            _ = rec.ingest(frame: frame(t: 2.0, contacts: [(21, 0.50, 0.50, 1.0)]))
            check(rec.ingest(frame: frame(t: 2.08, contacts: [])).trigger == nil,
                  "Center touch must not trigger corner Tap")
            _ = rec.ingest(frame: frame(t: 3.0, contacts: [(22, 0.10, 0.50, 1.0)]))
            check(rec.ingest(frame: frame(t: 3.08, contacts: [])).trigger == nil,
                  "Left edge strip must not trigger corner Tap")

            // 4b. Contact ID change mid-session cancels
            let dID = rec.ingest(frame: frame(t: 4.0, contacts: [(23, 0.10, 0.90, 1.0)]))
            check(dID.scheduleHold != nil, "Initial valid corner touch schedules Hold")
            let swapped = rec.ingest(frame: frame(t: 4.04, contacts: [(24, 0.10, 0.90, 1.0)]))
            check(swapped.cancelHold, "Contact ID swap must cancel Hold")
            check(rec.ingest(frame: frame(t: 4.08, contacts: [])).trigger == nil,
                  "Contact ID swap must prevent Tap on lift")

            // 4c. Finger count change (1 -> 2 -> 1 -> 0) and (2 -> 1 -> 0) must never fire 1-finger Tap
            _ = rec.ingest(frame: frame(t: 5.0, contacts: [(25, 0.10, 0.90, 1.0)]))
            let addedSecond = rec.ingest(frame: frame(t: 5.03, contacts: [(25, 0.10, 0.90, 1.0), (26, 0.50, 0.50, 1.0)]))
            check(addedSecond.cancelHold, "Adding 2nd finger must cancel 1-finger candidate")
            _ = rec.ingest(frame: frame(t: 5.06, contacts: [(25, 0.10, 0.90, 1.0)]))
            check(rec.ingest(frame: frame(t: 5.09, contacts: [])).trigger == nil,
                  "1->2->1->0 must not fire 1-finger Tap")

            _ = rec.ingest(frame: frame(t: 6.0, contacts: [(27, 0.10, 0.90, 1.0), (28, 0.50, 0.50, 1.0)]))
            _ = rec.ingest(frame: frame(t: 6.04, contacts: [(27, 0.10, 0.90, 1.0)]))
            check(rec.ingest(frame: frame(t: 6.08, contacts: [])).trigger == nil,
                  "2->1->0 must not start a fresh 1-finger Tap")

            // 4d. Truncated rawActiveCount > contacts.count rejected
            let trunc = rec.ingest(frame: frame(t: 7.0, rawCount: 6, contacts: [(29, 0.10, 0.90, 1.0)]))
            check(trunc.scheduleHold == nil, "Truncated frame with extra contacts must be rejected")
            check(rec.ingest(frame: frame(t: 7.05, contacts: [])).trigger == nil,
                  "Truncated frame must never fire Tap")

            // 4e. External owner (TrackPoint / Edge Controls) blocks and cancels
            let extStart = rec.ingest(frame: frame(t: 8.0, contacts: [(30, 0.90, 0.10, 1.0)]), externalOwnerActive: true)
            check(extStart.scheduleHold == nil, "TrackPoint/Edge owner at start must block Hold")
            check(rec.ingest(frame: frame(t: 8.08, contacts: []), externalOwnerActive: false).trigger == nil,
                  "Externally owned session must not fire Tap on lift")

            let midStart = rec.ingest(frame: frame(t: 9.0, contacts: [(31, 0.90, 0.10, 1.0)]), externalOwnerActive: false)
            let midSched = midStart.scheduleHold!
            let midClaim = rec.ingest(frame: frame(t: 9.05, contacts: [(31, 0.90, 0.10, 1.0)]), externalOwnerActive: true)
            check(midClaim.cancelHold, "External owner taking control mid-session must cancel Hold")
            check(rec.evaluateHoldTimer(sessionID: midSched.sessionID, bridgeGeneration: midSched.bridgeGeneration, now: 9.60) == nil,
                  "Externally claimed session must not fire Hold")
            check(rec.ingest(frame: frame(t: 9.65, contacts: [])).trigger == nil,
                  "Externally claimed session must not fire Tap")

            print("[TEST-DISCRETE] Corner boundaries, ID/count changes & TrackPoint/Edge arbitration passed.")
        }

        // Cross-queue order, reused IDs, and independent source/host clocks.
        do {
            let rec = DiscreteGestureRecognizer(
                capabilities: DiscreteGestureCapabilities(tapZones: allCorners, holdZones: allCorners),
                configuration: config
            )
            let point: [(id: Int32, x: Float, y: Float, size: Float)] = [(5, 0.10, 0.90, 1)]
            let old = rec.ingest(frame: frame(t: 1000, start: 2, contacts: point)).scheduleHold!
            rec.reset(newBridgeGeneration: 2)
            let down = frame(gen: 2, t: 2000, start: 3, contacts: point)
            let live = rec.ingest(frame: down).scheduleHold!
            let oldDown = frame(t: 1000, start: 2, contacts: point)
            check(rec.ingest(frame: oldDown) == DiscreteRecognitionResult(), "Queued old down must be ignored after restart")
            check(rec.ingest(frame: frame(t: 1000.1, start: 2, contacts: [])).trigger == nil, "Old lift must not fire")
            check(rec.evaluateHoldTimer(sessionID: old.sessionID, bridgeGeneration: 1, now: 3.6) == nil, "Old timer after new down")
            check(!rec.notePressure(stage: 2, bridgeGeneration: 1, sessionStartUptime: 2, eventUptime: 2.1).cancelHold, "Old pressure after restart")
            check(rec.evaluateHoldTimer(sessionID: live.sessionID, bridgeGeneration: 2, now: 3.499) == nil, "Hold cannot fire early")
            check(rec.evaluateHoldTimer(sessionID: live.sessionID, bridgeGeneration: 2, now: 3.5) != nil,
                  "Stale frames must leave the new Hold intact; use host uptime for its deadline")

            _ = rec.ingest(frame: frame(gen: 2, t: 2001, start: 3, contacts: []))
            let next = rec.ingest(frame: frame(gen: 2, t: 2002, start: 4, contacts: point)).scheduleHold!
            check(rec.evaluateHoldTimer(sessionID: live.sessionID, bridgeGeneration: 2, now: 4.6) == nil,
                  "Stale timer in same generation with reused contact ID")
            check(!rec.notePressure(stage: 1, bridgeGeneration: 2, sessionStartUptime: 3, eventUptime: 3.1).cancelHold, "Stale press with reused ID")
            _ = rec.ingest(frame: frame(gen: 2, t: 2002.10, start: 4, contacts: point))
            check(rec.ingest(frame: frame(gen: 2, t: 2002.05, start: 4, contacts: [])).trigger == nil,
                  "Lift older than last move must not fire Tap")
            check(rec.evaluateHoldTimer(sessionID: next.sessionID, bridgeGeneration: 2, now: 4.6) == nil, "Regressed lift cancels Hold")
            let queued = DiscreteFrameDelivery(frame(gen: 2, t: 2003, start: 5, contacts: point))
            queued.observe(.pressure(stage: 1, behavior: .primary), at: 5.01) { _, _ in check(false, "Input overtook its queued frame") }
            _ = rec.ingest(frame: queued.frame)
            queued.didProcessFrame { input, uptime in
                if case .pressure(let stage, let behavior) = input {
                    check(rec.notePressure(stage: stage, pressureBehavior: behavior, bridgeGeneration: 2, sessionStartUptime: 5,
                                           eventUptime: uptime).cancelHold, "Queued pressure cancels Hold")
                }
            }
            check(rec.ingest(frame: frame(gen: 2, t: 2003.1, start: 5, contacts: [])).trigger == nil, "Pressed session cannot Tap")
            let first = rec.ingest(frame: frame(gen: 2, t: 2004, start: 6, contacts: point), reserveTap: true)
            check(first.scheduleHold != nil, "TrackPoint's first tap permits a stationary Hold")
            check(rec.ingest(frame: frame(gen: 2, t: 2004.1, start: 6, contacts: [])).trigger == nil,
                  "TrackPoint's first tap cannot fire a discrete Tap")
            let arming = rec.ingest(frame: frame(gen: 2, t: 2005, start: 7, contacts: point), reserveHold: true)
            check(arming.scheduleHold == nil, "Anywhere TrackPoint arming reserves Hold")
            check(rec.ingest(frame: frame(gen: 2, t: 2005.1, start: 7, contacts: [])).trigger != nil,
                  "A quick tap can finish before Anywhere TrackPoint engages")
            _ = rec.ingest(frame: frame(gen: 2, t: 2006, start: 8, contacts: point), reserveHold: true)
            rec.cancelCandidate()
            check(rec.ingest(frame: frame(gen: 2, t: 2006.1, start: 8, contacts: [])).trigger == nil,
                  "An owner committing from its timer remains exclusive through lift")
            print("[TEST-DISCRETE] Stale frames, session timers, pressure ordering and double-tap reservation passed.")
        }

        // Replay at the actual Swift bridge entry, including the legacy palm filter.
        do {
            TouchTracker.resetGlobalMTState()
            let gen = TouchTracker.currentBridgeGeneration()
            let context = UnsafeMutableRawPointer(bitPattern: UInt(gen))
            TouchTracker.updateTuningCache(edgeMarginEnabled: true, edgeMargin: config.forceClickMargin)
            TouchTracker.updateDiscreteGestureCache(enabled: true, since: 1)
            var point = GLDTouchPoint()
            point.identifier = 17
            point.state = 4
            point.x = 0.05
            point.y = 0.05
            TouchTracker.recordKeyboardActivity()
            let hold = DiscreteHoldSchedule(sessionID: 1, bridgeGeneration: gen, sessionStartUptime: 2,
                                            contactID: point.identifier, deadlineUptime: 2.5)
            glideMTCallback(&point, 1, 100, 2, 0, GLDTFrameInfo(), context)
            check(TouchTracker.glideActiveTouches == 0 && TouchTracker.isLiveHold(hold),
                  "A raw corner contact must survive only on the discrete path")
            check(TouchTracker.discreteFrame(at: 1.99) == nil && TouchTracker.discreteFrame(at: 2.05)?.frame.sessionStartUptime == 2,
                  "Pressure must fall inside the current session in host uptime")
            let rec = DiscreteGestureRecognizer(capabilities: .init(holdZones: [.topLeft]))
            check(!rec.allowsLegacyPress(for: nil) && DiscreteGestureRecognizer().allowsLegacyPress(for: nil),
                  "Missing history must not turn delayed low-finger pressure into a legacy action")
            rec.reset(newBridgeGeneration: gen)
            let landing = TouchTracker.discreteFrame(at: 2)!.frame
            _ = rec.ingest(frame: landing)
            check(rec.finishedSessionStart == 2, "An unbound corner must finish the singleton session")
            TouchTracker.finishDiscreteMotion(for: landing)
            for index in 1...120 {
                let dt = Double(index) / 120
                point.x = Float(dt) * 0.3 + 0.05
                glideMTCallback(&point, 1, 100 + dt, 2, dt, GLDTFrameInfo(), context)
                let delivery = TouchTracker.discreteFrame(at: 2 + dt)
                check(delivery?.isRedundantMotion == true && delivery?.frame.contacts.first?.x == point.x,
                      "Rejected motion must bypass the main queue and retain the acquisition sample")
            }
            check(TouchTracker.discreteFrame(at: 3.01, throughLatestSampleOnly: true) == nil,
                  "A gesture ahead of the raw stream can belong to a new landing")
            point.identifier += 1
            glideMTCallback(&point, 1, 101.01, 2, 1.01, GLDTFrameInfo(), context)
            check(TouchTracker.discreteFrame(at: 3.01)?.isRedundantMotion == false && !TouchTracker.isLiveHold(hold),
                  "ID replacement must pass the gate and invalidate the old hold")
            var second = point
            second.identifier += 1
            [point, second].withUnsafeBufferPointer { buffer in
                glideMTCallback(buffer.baseAddress, 2, 101.02, 2, 1.02, GLDTFrameInfo(), context)
            }
            check(TouchTracker.discreteFrame(at: 3.02)?.isRedundantMotion == false,
                  "The next count boundary must reach the recognizer")
            [point, second].withUnsafeBufferPointer { buffer in
                glideMTCallback(buffer.baseAddress, 2, 101.03, 2, 1.03, GLDTFrameInfo(), context)
            }
            let scrollUptime = 2.0 + 1.03
            check(TouchTracker.discreteFrame(at: scrollUptime.nextDown)?.isRedundantMotion == false &&
                  TouchTracker.discreteFrame(at: scrollUptime)?.isRedundantMotion == true,
                  "Scrolling with a rejected pair must not schedule a discrete motion job")
            check(!TouchTracker.isLiveHold(hold), "A queued second contact must block the old Hold")
            TouchTracker.updateDiscreteGestureCache(enabled: true, since: 3)
            glideMTCallback(&point, 1, 100.2, 2, 0, GLDTFrameInfo(), context)
            check(TouchTracker.discreteFrame(at: 3.1) == nil, "Rules edited mid-touch must wait for a new session")
            glideMTCallback(nil, 0, 100.3, 2, 0, GLDTFrameInfo(), context)
            glideMTCallback(&point, 1, 101, 4, 0, GLDTFrameInfo(), context)
            check(TouchTracker.discreteFrame(at: 4.1)?.frame.sessionStartUptime == 4, "New session after editing must be observed")
            glideMTCallback(nil, 0, 101.1, 4, 0, GLDTFrameInfo(), context)
            TouchTracker.updateDiscreteGestureCache(enabled: false, since: 5)
            print("[TEST-DISCRETE] Raw frame bypass, live contact count and rule-edit boundary passed.")
        }

        // 5. Rules, matchSignature, YAML round-trip, legacy config preservation & disable fallback
        do {
            // 5a. Default rules must stay unchanged (no injected 1-finger rules)
            check(GestureRuleResolver.minimumDiscreteRuleFingers(in: Settings.defaultRules) == nil,
                  "Default rules must not inject any enabled <3 finger rules")
            check(!GestureRuleResolver.discreteGestureCapabilities(in: Settings.defaultRules).isActive,
                  "Default rules must keep discrete low-finger recognizer inactive")

            // 5b. Distinct corners produce distinct matchSignatures (no false shadowing)
            let tapTL = GestureRule(fingers: 1, direction: .tap, zone: .topLeft, action: .missionControl)
            let tapBR = GestureRule(fingers: 1, direction: .tap, zone: .bottomRight, action: .showDesktop)
            let holdTL = GestureRule(fingers: 1, direction: .tapHold, zone: .topLeft, action: .lockScreen)
            let hold3 = GestureRule(fingers: 3, direction: .tapHold, zone: .any, action: .spotlight)
            let badTapNoZone = GestureRule(fingers: 1, direction: .tap, zone: .any, action: .missionControl)

            check(tapTL.matchSignature != tapBR.matchSignature, "1-finger Tap rules in different corners must have distinct matchSignatures")
            check(tapTL.matchSignature != holdTL.matchSignature, "1-finger Tap and Hold in same corner must have distinct matchSignatures")
            check(tapTL.isActive && tapBR.isActive && holdTL.isActive && hold3.isActive, "Valid rules must be active")
            check(!badTapNoZone.isActive, "1-finger Tap without a corner zone must stay inactive")
            check(Settings.normalizedRule(tapTL).fingers == 1 && Settings.normalizedRule(tapTL).zone == .topLeft,
                  "Normalization must preserve 1-finger corner Tap")
            check(Settings.normalizedRule(hold3).fingers == 3 && Settings.normalizedRule(hold3).zone == .any,
                  "Normalization must preserve legacy 3-finger Hold with .any zone")

            for (count, direction) in [(2, GestureDirection.click), (1, .swipeUp), (6, .tapHold), (2, .tap), (Int.min, .forceClick)] {
                let rule = Settings.normalizedRule(GestureRule(fingers: count, direction: direction, zone: .topRight, action: .lockScreen))
                check(rule.fingers == count && !rule.isActive && GestureRuleResolver.minimumDiscreteRuleFingers(in: [rule]) == nil,
                      "Unsupported binding must stay inert without changing its finger count")
            }
            var edgeTap = tapTL
            edgeTap.zone = .leftEdge
            check(!edgeTap.isActive, "Edge strip is not a valid corner Tap")
            check(Settings.normalizedRule(hold3).matchSignature == GestureRule(fingers: 3, direction: .tapHold, zone: .topLeft, action: .spotlight).matchSignature,
                  "Legacy Hold signature ignores the zone")
            // 5c. YAML round-trip for legacy + new 1-finger corner rules
            let sampleYAML = """
            touchpad:
              gestures:
                - type: swipe
                  direction: up
                  fingers: 3
                  speed: normal
                  enabled: true
                  action: "Mission Control"
                  app_filter: null
                  reciprocal: true
                - type: hold
                  fingers: 3
                  enabled: true
                  action: "Spotlight"
                  app_filter: null
                - fingers: 1
                  type: "tap"
                  enabled: true
                  action: "Show Desktop"
                  zone: top_left
                  modifier_filter: shift_held
                  window_state: fullscreen
                  app_filter: "com.apple.Safari"
                - zone: bottom_right
                  fingers: 1
                  type: hold
                  enabled: true
                  action: "Lock Screen"
                  app_filter: null
            """
            guard let parsed = GlideConfigParser.parse(yaml: sampleYAML) else {
                check(false, "Sample YAML with legacy + Stage 1 rules failed to parse")
                return
            }
            let rules = parsed.toRules().map(Settings.normalizedRule)
            check(rules.count == 4, "Expected 4 parsed rules, got \(rules.count)")
            check(rules[0].fingers == 3 && rules[0].direction == .swipeUp && rules[0].zone == .any,
                  "Legacy 3-finger swipe must remain intact")
            check(rules[1].fingers == 3 && rules[1].direction == .tapHold && rules[1].zone == .any,
                  "Legacy 3-finger hold must keep .any zone")
            check(rules[2].fingers == 1 && rules[2].direction == .tap && rules[2].zone == .topLeft
                  && rules[2].modifierFilter == .shiftHeld && rules[2].appFilter == "com.apple.Safari",
                  "1-finger corner Tap must preserve zone, modifier, and app filter")
            check(rules[3].fingers == 1 && rules[3].direction == .tapHold && rules[3].zone == .bottomRight,
                  "1-finger corner Hold must preserve corner zone")

            // Serialize via production GlideConfig.gestures(from:) without mutating live disk config
            var roundTripCfg = GlideConfig()
            roundTripCfg.gestures = GlideConfig.gestures(from: rules)
            let serialized = GlideConfigSerializer.serialize(roundTripCfg)
            guard let reparsed = GlideConfigParser.parse(yaml: serialized) else {
                check(false, "Serialized YAML failed to re-parse")
                return
            }
            let reparsedRules = reparsed.toRules().map(Settings.normalizedRule)
            check(reparsedRules.count == 4, "Round-trip must preserve all 4 rules")
            let rtTap = reparsedRules.first { $0.fingers == 1 && $0.direction == .tap }
            let rtHold = reparsedRules.first { $0.fingers == 1 && $0.direction == .tapHold }
            let rtLegacyHold = reparsedRules.first { $0.fingers == 3 && $0.direction == .tapHold }
            check(rtTap?.matchSignature == rules[2].matchSignature && rtTap?.windowStateFilter == .fullscreen,
                  "YAML must retain app, modifiers, window condition and corner")
            check(rtTap?.zone == .topLeft, "Serialized 1-finger Tap must keep zone: top_left")
            check(rtHold?.zone == .bottomRight, "Serialized 1-finger Hold must keep zone: bottom_right")
            check(rtLegacyHold?.zone == .any, "Serialized 3-finger Hold must keep .any zone")

            // 5d. Capabilities & minimum contact floor turn off cleanly when new rules are disabled
            let activeCaps = GestureRuleResolver.discreteGestureCapabilities(in: reparsedRules)
            check(activeCaps.tapZones == [.topLeft] && activeCaps.holdZones == [.bottomRight],
                  "Active capabilities must reflect configured corners")
            check(GestureRuleResolver.minimumDiscreteRuleFingers(in: reparsedRules) == 1,
                  "Active 1-finger rules must request minimum contact count 1")

            let disabledRules = reparsedRules.map { rule -> GestureRule in
                var copy = rule
                if copy.fingers == 1 { copy.isEnabled = false }
                return copy
            }
            check(!GestureRuleResolver.discreteGestureCapabilities(in: disabledRules).isActive,
                  "Disabling 1-finger rules must deactivate discrete recognizer")
            check(GestureRuleResolver.minimumDiscreteRuleFingers(in: disabledRules) == nil,
                  "Disabling 1-finger rules must return minimum contact floor to legacy 3-finger logic")

            print("[TEST-DISCRETE] Legacy config, zone round-trip & disable fallback passed.")
        }

        // 6. Stage 2: 1-finger corner Click & Force Click mutual exclusion, dedup, release ordering, timeout & cleanup
        do {
            activeStart = nil
            let rec = DiscreteGestureRecognizer(
                capabilities: DiscreteGestureCapabilities(
                    tapZones: [.topLeft],
                    holdZones: [.topLeft],
                    clickZones: [.topLeft, .bottomRight],
                    forceClickZones: [.topLeft]
                ),
                configuration: config
            )
            rec.reset(newBridgeGeneration: 10)

            // 6a. Normal release via pressure stage 0 triggers Click once; subsequent mouseUp & raw lift do not duplicate
            let down1 = rec.ingest(frame: frame(gen: 10, t: 100.0, contacts: [(1, 0.10, 0.90, 1.0)]))
            check(down1.scheduleHold != nil, "Corner with Hold+Click+Force arms Hold initially")
            let press1 = rec.notePressure(stage: 1, bridgeGeneration: 10, sessionStartUptime: 100.0, eventUptime: 100.05)
            check(press1.cancelHold && press1.schedulePressTimeout != nil && press1.trigger == nil,
                  "Stage 1 cancels Hold, enters Pressed, and schedules press timeout")
            // Duplicate stage 1 must be idempotent and not reschedule timeout
            let dupStage1 = rec.notePressure(stage: 1, bridgeGeneration: 10, sessionStartUptime: 100.0, eventUptime: 100.08)
            check(dupStage1.trigger == nil && dupStage1.schedulePressTimeout == nil, "Duplicate stage 1 must be ignored")
            // Stage 0 release fires Click once
            let rel1 = rec.notePressure(stage: 0, bridgeGeneration: 10, sessionStartUptime: 100.0, eventUptime: 100.12)
            check(rel1.trigger == .click(fingers: 1, zone: .topLeft) && rel1.cancelPressTimeout,
                  "Stage 0 release must fire 1-finger corner Click")
            // Follow-up mouseUp and raw lift must NOT fire Click or Tap again
            check(rec.noteMouseUp(bridgeGeneration: 10, sessionStartUptime: 100.0, eventUptime: 100.13).trigger == nil,
                  "mouseUp after stage 0 release must not double-fire Click")
            check(rec.ingest(frame: frame(gen: 10, t: 100.15, contacts: [])).trigger == nil,
                  "Raw lift after Click resolved must not double-fire Click or Tap")

            // 6b. Release order variation: leftMouseUp arrives BEFORE stage 0 and raw lift
            _ = rec.ingest(frame: frame(gen: 10, t: 101.0, contacts: [(2, 0.10, 0.90, 1.0)]))
            _ = rec.notePressure(stage: 1, bridgeGeneration: 10, sessionStartUptime: 101.0, eventUptime: 101.04)
            let upFirst = rec.noteMouseUp(bridgeGeneration: 10, sessionStartUptime: 101.0, eventUptime: 101.10)
            check(upFirst.trigger == .click(fingers: 1, zone: .topLeft), "mouseUp before stage 0 must fire Click once")
            check(rec.notePressure(stage: 0, bridgeGeneration: 10, sessionStartUptime: 101.0, eventUptime: 101.11).trigger == nil,
                  "Subsequent stage 0 must not duplicate Click")
            check(rec.ingest(frame: frame(gen: 10, t: 101.12, contacts: [])).trigger == nil,
                  "Subsequent raw lift must not duplicate Click")

            // 6c. Release order variation: raw lift arrives BEFORE stage 0 / leftMouseUp
            _ = rec.ingest(frame: frame(gen: 10, t: 102.0, contacts: [(3, 0.10, 0.90, 1.0)]))
            _ = rec.notePressure(stage: 1, bridgeGeneration: 10, sessionStartUptime: 102.0, eventUptime: 102.04)
            let rawLiftFirst = rec.ingest(frame: frame(gen: 10, t: 102.09, contacts: []))
            check(rawLiftFirst.trigger == .click(fingers: 1, zone: .topLeft), "Raw lift while Pressed must fire Click once")
            check(rec.notePressure(stage: 0, bridgeGeneration: 10, sessionStartUptime: 102.0, eventUptime: 102.10).trigger == nil,
                  "Late stage 0 after raw lift must not duplicate Click")
            check(rec.noteMouseUp(bridgeGeneration: 10, sessionStartUptime: 102.0, eventUptime: 102.11).trigger == nil,
                  "Late mouseUp after raw lift must not duplicate Click")

            // 6d. Stage 1 -> Stage 2 fires Force Click ONLY; release does NOT fire Click; duplicate stage 2 deduped
            _ = rec.ingest(frame: frame(gen: 10, t: 103.0, contacts: [(4, 0.10, 0.90, 1.0)]))
            _ = rec.notePressure(stage: 1, bridgeGeneration: 10, sessionStartUptime: 103.0, eventUptime: 103.04)
            let force1 = rec.notePressure(stage: 2, bridgeGeneration: 10, sessionStartUptime: 103.0, eventUptime: 103.10)
            check(force1.trigger == .forceClick(fingers: 1, zone: .topLeft, cx: 0.10, cy: 0.90) && force1.cancelPressTimeout,
                  "Stage 2 must fire Force Click and cancel pending Click")
            check(rec.notePressure(stage: 2, bridgeGeneration: 10, sessionStartUptime: 103.0, eventUptime: 103.12).trigger == nil,
                  "Duplicate stage 2 must not double-fire Force Click")
            check(rec.notePressure(stage: 0, bridgeGeneration: 10, sessionStartUptime: 103.0, eventUptime: 103.18).trigger == nil,
                  "Stage 2->0 release must not also fire Click")
            check(rec.noteMouseUp(bridgeGeneration: 10, sessionStartUptime: 103.0, eventUptime: 103.19).trigger == nil,
                  "mouseUp after Force Click must not also fire Click")
            check(rec.ingest(frame: frame(gen: 10, t: 103.20, contacts: [])).trigger == nil,
                  "Raw lift after Force Click must not fire Click or Tap")

            // 6e. Direct stage 2 as first trusted pressure event (without observing stage 1 first)
            _ = rec.ingest(frame: frame(gen: 10, t: 104.0, contacts: [(5, 0.10, 0.90, 1.0)]))
            let directForce = rec.notePressure(stage: 2, bridgeGeneration: 10, sessionStartUptime: 104.0, eventUptime: 104.05)
            check(directForce.trigger == .forceClick(fingers: 1, zone: .topLeft, cx: 0.10, cy: 0.90) && directForce.cancelHold,
                  "First trusted stage 2 without prior stage 1 must fire Force Click")
            check(rec.ingest(frame: frame(gen: 10, t: 104.12, contacts: [])).trigger == nil,
                  "Release after direct Force Click must not fire anything else")

            // 6f. Drag movement while Pressed cancels Click and Force Click
            _ = rec.ingest(frame: frame(gen: 10, t: 105.0, contacts: [(6, 0.10, 0.90, 1.0)]))
            _ = rec.notePressure(stage: 1, bridgeGeneration: 10, sessionStartUptime: 105.0, eventUptime: 105.03)
            let dragged = rec.ingest(frame: frame(gen: 10, t: 105.06, contacts: [(6, 0.15, 0.90, 1.0)]))
            check(dragged.cancelPressTimeout, "Dragging past threshold while Pressed must cancel press timeout")
            check(rec.notePressure(stage: 2, bridgeGeneration: 10, sessionStartUptime: 105.0, eventUptime: 105.09).trigger == nil,
                  "Dragged session must not fire Force Click")
            check(rec.notePressure(stage: 0, bridgeGeneration: 10, sessionStartUptime: 105.0, eventUptime: 105.12).trigger == nil,
                  "Dragged session must not fire Click on release")
            _ = rec.ingest(frame: frame(gen: 10, t: 105.15, contacts: []))

            // 6g. Press timeout cancels stale pending Click; old generation pressure rejected
            _ = rec.ingest(frame: frame(gen: 10, t: 106.0, contacts: [(7, 0.90, 0.10, 1.0)]))
            let press7 = rec.notePressure(stage: 1, bridgeGeneration: 10, sessionStartUptime: 106.0, eventUptime: 106.05)
            let timeoutSched = press7.schedulePressTimeout!
            check(!rec.evaluatePressTimeout(sessionID: timeoutSched.sessionID, bridgeGeneration: 10, now: 106.50),
                  "Press timeout must not fire before clickMaxPressDuration")
            check(rec.evaluatePressTimeout(sessionID: timeoutSched.sessionID, bridgeGeneration: 10, now: 107.00),
                  "Press timeout must cancel long held press")
            check(rec.notePressure(stage: 0, bridgeGeneration: 10, sessionStartUptime: 106.0, eventUptime: 107.10).trigger == nil,
                  "Timed-out press must not fire Click on release")
            _ = rec.ingest(frame: frame(gen: 10, t: 107.15, contacts: []))

            // 6h. Reset/stop clears pending press cleanly with no residual state
            _ = rec.ingest(frame: frame(gen: 10, t: 108.0, contacts: [(8, 0.90, 0.10, 1.0)]))
            let press8 = rec.notePressure(stage: 1, bridgeGeneration: 10, sessionStartUptime: 108.0, eventUptime: 108.02)
            let sched8 = press8.schedulePressTimeout!
            rec.reset(newBridgeGeneration: 11)
            activeStart = nil
            check(!rec.evaluatePressTimeout(sessionID: sched8.sessionID, bridgeGeneration: 10, now: 109.5),
                  "Old generation press timeout must be ignored after reset")
            check(rec.notePressure(stage: 0, bridgeGeneration: 10, sessionStartUptime: 108.0, eventUptime: 108.10).trigger == nil,
                  "Old generation stage 0 must be ignored after reset")

            // 6i. Tap to Click synthetic mouseUp without stage 1 never triggers Click
            _ = rec.ingest(frame: frame(gen: 11, t: 110.0, contacts: [(9, 0.90, 0.10, 1.0)]))
            check(rec.noteMouseUp(bridgeGeneration: 11, sessionStartUptime: 110.0, eventUptime: 110.05).trigger == nil,
                  "mouseUp without verified stage 1 pressure must never trigger Click")
            _ = rec.ingest(frame: frame(gen: 11, t: 110.06, contacts: []))

            // Deep pressure on a Click-only binding cannot produce a normal Click.
            _ = rec.ingest(frame: frame(gen: 11, t: 111, contacts: [(1, 0.9, 0.1, 1)]))
            _ = rec.notePressure(stage: 1, bridgeGeneration: 11, sessionStartUptime: 111, eventUptime: 111.02)
            check(rec.notePressure(stage: 2, bridgeGeneration: 11, sessionStartUptime: 111, eventUptime: 111.03).trigger == nil,
                  "No Force rule in this corner")
            check(rec.ingest(frame: frame(gen: 11, t: 111.1, contacts: [])).trigger == nil, "Deep press cannot fall back to Click")

            _ = rec.ingest(frame: frame(gen: 11, t: 112, contacts: [(1, 0.1, 0.9, 1)]))
            _ = rec.notePressure(stage: 1, bridgeGeneration: 11, sessionStartUptime: 112, eventUptime: 112.1)
            check(rec.noteMouseUp(bridgeGeneration: 11, sessionStartUptime: 112, eventUptime: 112.05).trigger == nil,
                  "Release timestamp before press cannot trigger Click")
            check(rec.notePressure(stage: 2, bridgeGeneration: 11, sessionStartUptime: 112, eventUptime: 113.2).trigger == nil,
                  "An expired press cannot fire Force even if its timer has not run")
            _ = rec.ingest(frame: frame(gen: 11, t: 113.3, contacts: []))

            _ = rec.ingest(frame: frame(gen: 11, t: 114, contacts: [(1, 0.1, 0.9, 1)]))
            _ = rec.notePressure(stage: 1, bridgeGeneration: 11, sessionStartUptime: 114, eventUptime: 114.1)
            check(rec.cancelInput(bridgeGeneration: 11, sessionStartUptime: 114, eventUptime: 114.12).cancelPressTimeout,
                  "Observed native drag cancels a pending press before raw movement reaches threshold")
            check(rec.noteMouseUp(bridgeGeneration: 11, sessionStartUptime: 114, eventUptime: 114.2).trigger == nil,
                  "Drag release cannot Click")
            _ = rec.ingest(frame: frame(gen: 11, t: 114.2, contacts: []))

            print("[TEST-DISCRETE] Stage 2 1-finger Click/Force Click mutual exclusion & lifecycle passed.")
        }

        // 7. Stage 2: 2-finger Force Click session correlation, ordering, rejection & dedup
        do {
            activeStart = nil
            let rec = DiscreteGestureRecognizer(
                capabilities: DiscreteGestureCapabilities(twoFingerForceZones: [.any, .topRight]),
                configuration: config
            )
            rec.reset(newBridgeGeneration: 20)

            // 7a. Simultaneous 2 contacts (0 -> 2) + array reorder + direct stage 2 -> fires once with fresh centroid
            _ = rec.ingest(frame: frame(gen: 20, t: 200.0, start: 200.0, host: 200.0,
                                        contacts: [(10, 0.45, 0.50, 1.0), (11, 0.55, 0.50, 1.0)]))
            // Reordered contacts with identical IDs must keep session alive
            _ = rec.ingest(frame: frame(gen: 20, t: 200.02, start: 200.0, host: 200.02,
                                        contacts: [(11, 0.56, 0.50, 1.0), (10, 0.46, 0.50, 1.0)]))
            // Stage 1 does not trigger or cancel 2-finger Force Click
            check(rec.notePressure(stage: 1, bridgeGeneration: 20, sessionStartUptime: 200.0, eventUptime: 200.03).trigger == nil,
                  "Stage 1 must not trigger 2-finger Force Click")
            let twoForce = rec.notePressure(stage: 2, bridgeGeneration: 20, sessionStartUptime: 200.0, eventUptime: 200.06)
            check(twoForce.trigger == .forceClick(fingers: 2, zone: .any, cx: 0.51, cy: 0.50),
                  "2-finger stage 2 must fire Force Click with fresh raw centroid")
            // Duplicate stage 2 deduped
            check(rec.notePressure(stage: 2, bridgeGeneration: 20, sessionStartUptime: 200.0, eventUptime: 200.08).trigger == nil,
                  "Duplicate 2-finger stage 2 must be deduped")
            _ = rec.ingest(frame: frame(gen: 20, t: 200.12, start: 200.0, host: 200.12, contacts: []))

            // 7b. Staggered 1 -> 2 landing within simultaneity window (0.06s <= 0.15s) in .topRight corner
            _ = rec.ingest(frame: frame(gen: 20, t: 201.0, start: 201.0, host: 201.0, contacts: [(12, 0.80, 0.85, 1.0)]))
            _ = rec.ingest(frame: frame(gen: 20, t: 201.06, start: 201.0, host: 201.06,
                                        contacts: [(12, 0.80, 0.85, 1.0), (13, 0.90, 0.85, 1.0)]))
            let cornerTwoForce = rec.notePressure(stage: 2, bridgeGeneration: 20, sessionStartUptime: 201.0, eventUptime: 201.10)
            check(cornerTwoForce.trigger == .forceClick(fingers: 2, zone: .topRight, cx: 0.85, cy: 0.85),
                  "2-finger Force Click in topRight must match exact zone")
            _ = rec.ingest(frame: frame(gen: 20, t: 201.15, start: 201.0, host: 201.15, contacts: []))

            // 7c. Late second finger (> 0.15s) must be rejected
            _ = rec.ingest(frame: frame(gen: 20, t: 202.0, start: 202.0, host: 202.0, contacts: [(14, 0.45, 0.50, 1.0)]))
            _ = rec.ingest(frame: frame(gen: 20, t: 202.30, start: 202.0, host: 202.30,
                                        contacts: [(14, 0.45, 0.50, 1.0), (15, 0.55, 0.50, 1.0)]))
            check(rec.notePressure(stage: 2, bridgeGeneration: 20, sessionStartUptime: 202.0, eventUptime: 202.35).trigger == nil,
                  "Late second finger must not trigger 2-finger Force Click")
            _ = rec.ingest(frame: frame(gen: 20, t: 202.40, start: 202.0, host: 202.40, contacts: []))

            // 7d. Finger count change (2 -> 3 -> 2) and ID swap must cancel 2-finger Force Click
            _ = rec.ingest(frame: frame(gen: 20, t: 203.0, start: 203.0, host: 203.0,
                                        contacts: [(16, 0.45, 0.50, 1.0), (17, 0.55, 0.50, 1.0)]))
            _ = rec.ingest(frame: frame(gen: 20, t: 203.03, start: 203.0, host: 203.03,
                                        contacts: [(16, 0.45, 0.50, 1.0), (17, 0.55, 0.50, 1.0), (18, 0.65, 0.50, 1.0)]))
            _ = rec.ingest(frame: frame(gen: 20, t: 203.05, start: 203.0, host: 203.05,
                                        contacts: [(16, 0.45, 0.50, 1.0), (17, 0.55, 0.50, 1.0)]))
            check(rec.notePressure(stage: 2, bridgeGeneration: 20, sessionStartUptime: 203.0, eventUptime: 203.08).trigger == nil,
                  "2->3->2 finger count change must cancel 2-finger Force Click")
            _ = rec.ingest(frame: frame(gen: 20, t: 203.10, start: 203.0, host: 203.10, contacts: []))

            // ID swap on 2 contacts
            _ = rec.ingest(frame: frame(gen: 20, t: 204.0, start: 204.0, host: 204.0,
                                        contacts: [(19, 0.45, 0.50, 1.0), (20, 0.55, 0.50, 1.0)]))
            _ = rec.ingest(frame: frame(gen: 20, t: 204.03, start: 204.0, host: 204.03,
                                        contacts: [(19, 0.45, 0.50, 1.0), (21, 0.55, 0.50, 1.0)]))
            check(rec.notePressure(stage: 2, bridgeGeneration: 20, sessionStartUptime: 204.0, eventUptime: 204.06).trigger == nil,
                  "Contact ID swap must cancel 2-finger Force Click")
            _ = rec.ingest(frame: frame(gen: 20, t: 204.10, start: 204.0, host: 204.10, contacts: []))

            // 7e. Large contact size WITHOUT stage 2 must NEVER trigger 2-finger Force Click
            _ = rec.ingest(frame: frame(gen: 20, t: 205.0, start: 205.0, host: 205.0,
                                        contacts: [(22, 0.45, 0.50, 9.9), (23, 0.55, 0.50, 9.9)]))
            check(rec.notePressure(stage: 1, bridgeGeneration: 20, sessionStartUptime: 205.0, eventUptime: 205.04).trigger == nil,
                  "High contact size with only stage 1 must never simulate stage 2")
            _ = rec.ingest(frame: frame(gen: 20, t: 205.10, start: 205.0, host: 205.10, contacts: []))

            let pair: [(id: Int32, x: Float, y: Float, size: Float)] = [(1, 0.4, 0.5, 1), (2, 0.6, 0.5, 1)]
            for (index, counts) in [[2, 1, 2], [3, 2], [2, 3, 2]].enumerated() {
                let start = 210.0 + Double(index)
                for (step, count) in counts.enumerated() {
                    let points = Array((pair + [(3, 0.5, 0.5, 1)]).prefix(count))
                    let time = start + Double(step) * 0.01
                    _ = rec.ingest(frame: frame(gen: 20, t: time, start: start, host: time, contacts: points))
                }
                check(rec.notePressure(stage: 2, bridgeGeneration: 20, sessionStartUptime: start, eventUptime: start + 0.05).trigger == nil,
                      "Rejected contact sequence must not rearm before all-up")
                _ = rec.ingest(frame: frame(gen: 20, t: start + 0.1, contacts: []))
            }

            _ = rec.ingest(frame: frame(gen: 20, t: 215.3, start: 215, host: 215.01, landingInterval: 0.3, contacts: pair))
            check(rec.notePressure(stage: 2, bridgeGeneration: 20, sessionStartUptime: 215, eventUptime: 215.04).trigger == nil,
                  "A late second finger below the C floor is late on the device clock")
            _ = rec.ingest(frame: frame(gen: 20, t: 215.4, contacts: []))

            rec.noteUnassociatedPress(at: 216.01)
            _ = rec.ingest(frame: frame(gen: 20, t: 216.04, start: 216, host: 216.04, contacts: pair))
            check(rec.notePressure(stage: 2, bridgeGeneration: 20, sessionStartUptime: 216, eventUptime: 216.08).trigger == nil,
                  "A press already observed on the hidden singleton must not promote to a two-finger Force")
            _ = rec.ingest(frame: frame(gen: 20, t: 216.1, contacts: []))

            _ = rec.ingest(frame: frame(gen: 20, t: 217.04, start: 217, host: 217.04, contacts: pair))
            check(rec.notePressure(stage: 2, bridgeGeneration: 20, sessionStartUptime: 217, eventUptime: 217.01).trigger == nil,
                  "Delayed pressure that predates the pair cannot Force")
            _ = rec.ingest(frame: frame(gen: 20, t: 217.1, contacts: []))

            _ = rec.ingest(frame: frame(gen: 20, t: 218, contacts: pair))
            let pressedPair = rec.notePressure(stage: 1, bridgeGeneration: 20, sessionStartUptime: 218, eventUptime: 218.01)
            check(pressedPair.schedulePressTimeout != nil, "A pending two-contact press is bounded")
            check(rec.notePressure(stage: 0, bridgeGeneration: 20, sessionStartUptime: 218, eventUptime: 218.05).cancelPressTimeout,
                  "Pressure release closes the pair")
            check(rec.notePressure(stage: 2, bridgeGeneration: 20, sessionStartUptime: 218, eventUptime: 218.06).trigger == nil,
                  "Release followed by a repeated stage 2 cannot Force")
            _ = rec.ingest(frame: frame(gen: 20, t: 218.1, contacts: []))
            // The midpoint crosses a zone boundary by less than the motion limit
            // while AppKit is delivering stage 2 for the preceding raw sample.
            let inCorner = frame(gen: 20, t: 219, contacts: [(1, 0.64, 0.8, 1), (2, 0.68, 0.8, 1)])
            _ = rec.ingest(frame: inCorner)
            _ = rec.ingest(frame: frame(gen: 20, t: 219.04, contacts: [(1, 0.62, 0.8, 1), (2, 0.66, 0.8, 1)]))
            let delayed = rec.notePressure(stage: 2, bridgeGeneration: 20, sessionStartUptime: 219,
                                           eventUptime: 219.02, observedFrame: inCorner)
            let midpoint = (inCorner.contacts[0].x + inCorner.contacts[1].x) * 0.5
            check(delayed.trigger == .forceClick(fingers: 2, zone: .topRight, cx: midpoint, cy: 0.8),
                  "Delayed pressure must use its original midpoint and zone")
            let third = frame(gen: 20, t: 219.08, start: 219, host: 219.08, contacts: pair + [(3, 0.5, 0.5, 1)])
            _ = rec.ingest(frame: third)
            check(!rec.allowsLegacyPress(for: third), "Repeated low-finger Force must not fire a second legacy action")
            _ = rec.ingest(frame: frame(gen: 20, t: 219.1, contacts: []))
            print("[TEST-DISCRETE] Stage 2 2-finger Force Click correlation & negative cases passed.")
        }

        // 8. Stage 2 rules, zone round-trip & bridge contact floor (1 vs 2 vs nil)
        do {
            let click1TL = GestureRule(fingers: 1, direction: .click, zone: .topLeft, action: .missionControl)
            let force1TL = GestureRule(fingers: 1, direction: .forceClick, zone: .topLeft, action: .showDesktop)
            let force2Any = GestureRule(fingers: 2, direction: .forceClick, zone: .any, action: .spotlight)
            let force2BR = GestureRule(fingers: 2, direction: .forceClick, zone: .bottomRight, action: .lockScreen)
            let badClick1NoZone = GestureRule(fingers: 1, direction: .click, zone: .any, action: .missionControl)
            let badClick2 = GestureRule(fingers: 2, direction: .click, zone: .any, action: .missionControl)

            check(click1TL.isActive && force1TL.isActive && force2Any.isActive && force2BR.isActive,
                  "Valid Stage 2 rules must be active")
            check(!badClick1NoZone.isActive, "1-finger Click without corner zone must stay inactive")
            check(!badClick2.isActive, "Unsupported 2-finger Click must stay inactive")
            check(click1TL.matchSignature != force1TL.matchSignature, "1-finger Click and Force Click must not shadow each other")
            check(force2Any.matchSignature != force2BR.matchSignature, "2-finger Force Click .any and corner must have distinct signatures")

            // Minimum contact floor: 2-finger Force Click alone requests 2; adding 1-finger rule requests 1
            check(GestureRuleResolver.minimumDiscreteRuleFingers(in: [force2Any]) == 2,
                  "2-finger Force Click alone must request minimum contact count 2")
            check(GestureRuleResolver.minimumDiscreteRuleFingers(in: [force2Any, click1TL]) == 1,
                  "Adding 1-finger Click must request minimum contact count 1")

            var cfg = GlideConfig()
            cfg.gestures = GlideConfig.gestures(from: [click1TL, force1TL, force2Any, force2BR])
            let yaml = GlideConfigSerializer.serialize(cfg)
            guard let reparsed = GlideConfigParser.parse(yaml: yaml) else {
                check(false, "Stage 2 YAML failed to re-parse")
                return
            }
            let rt = reparsed.toRules().map(Settings.normalizedRule)
            check(rt.count == 4, "Stage 2 YAML round-trip must preserve all 4 rules")
            check(rt.contains { $0.fingers == 1 && $0.direction == .click && $0.zone == .topLeft },
                  "Stage 2 YAML round-trip must preserve 1-finger Click corner zone")
            check(rt.contains { $0.fingers == 1 && $0.direction == .forceClick && $0.zone == .topLeft },
                  "Stage 2 YAML round-trip must preserve 1-finger Force Click corner zone")
            check(rt.contains { $0.fingers == 2 && $0.direction == .forceClick && $0.zone == .any },
                  "Stage 2 YAML round-trip must preserve 2-finger Force Click .any zone")
            check(rt.contains { $0.fingers == 2 && $0.direction == .forceClick && $0.zone == .bottomRight },
                  "Stage 2 YAML round-trip must preserve 2-finger Force Click corner zone")

            for zone in [nil, "botom_right"] as [String?] {
                var imported = cfg
                imported.gestures = GlideConfig.gestures(from: [force2BR])
                imported.gestures[0].zone = zone
                check(imported.toRules().first?.isActive == false, "Missing or mistyped scope must not enable a whole-pad action")
            }
            print("[TEST-DISCRETE] Stage 2 rules, YAML round-trip & 2-finger contact floor passed.")
        }

        do {
            let legacy = GlideConfigParser.parse(yaml: """
            touchpad:
              tuning:
                force_click_corner_margin: 0.28
            """)!
            let tuning = legacy.toTuning()
            check(tuning.singleFingerCornerWidth == 0.15 && tuning.singleFingerCornerHeight == 0.15 && tuning.forceClickMargin.left == 0.28,
                  "Legacy force margin only applies to multi-finger gestures")
            let legacyScalarReach = GlideConfigParser.parse(yaml: """
            touchpad:
              tuning:
                single_finger_corner_reach: 0.18
            """)!.toTuning()
            check(abs(legacyScalarReach.singleFingerCornerWidth - 0.18) < 0.001
                  && abs(legacyScalarReach.singleFingerCornerHeight - 0.18) < 0.001,
                  "Legacy single_finger_corner_reach scalar must populate both width and height")
            var customized = legacy
            customized.tuning.singleFingerCornerWidth = 0.22
            customized.tuning.singleFingerCornerHeight = 0.09
            customized.tuning.forceClickMarginRight = 0.41
            customized.tuning.forceClickMarginTop = 0.35
            customized.preferences.language = AppLanguage.chineseSimplified.rawValue
            check(customized.toTuning().forceClickMargin.top == 0.35, "An explicit 35% side overrides the legacy scalar")
            let legacyExport = GlideConfigSerializer.serialize(customized)
            let reparsedCustom = GlideConfigParser.parse(yaml: legacyExport)!
            check(reparsedCustom.toTuning() == customized.toTuning(),
                  "Serializing an old config directly must retain every force-click margin and corner proportion")
            check(AppLanguage(yamlValue: reparsedCustom.preferences.language) == .chineseSimplified,
                  "Language preference must survive YAML serialization round-trip")
            Settings.shared.apply(customized)
            check(Settings.shared.language == .chineseSimplified && L("Gestures", "手势") == "手势" && GestureDirection.tapHold.localizedName == "轻触长按",
                  "Chinese localization must reflect Settings.shared.language immediately")
            // Apply in memory. The preference setter would schedule a debounced
            // save of the test fixtures to the user's config during later replays.
            customized.preferences.language = AppLanguage.english.rawValue
            Settings.shared.apply(customized)
            check(L("Gestures", "手势") == "Gestures" && GestureDirection.tapHold.localizedName == "Tap & Hold",
                  "English localization must reflect Settings.shared.language immediately")
            let exported = GlideConfigSerializer.serialize(GlideConfig.fromSettings())
            let restored = GlideConfigParser.parse(yaml: exported)!.toTuning()
            check(restored == Settings.normalizedTuning(customized.toTuning()), "Independent corner settings must survive YAML export and import")
            customized.tuning.singleFingerCornerWidth = 1
            customized.tuning.singleFingerCornerHeight = 0.01
            let clampedCorner = Settings.normalizedTuning(customized.toTuning())
            check(clampedCorner.singleFingerCornerWidth == 0.30 && clampedCorner.singleFingerCornerHeight == 0.05,
                  "Out-of-range corner width/height must clamp to 0.05...0.30")
            check(GestureDirection.supportedDirections(forFingers: 1).first == .tapHold, "Prefer Hold in new one-finger rules")

            let rec = DiscreteGestureRecognizer(capabilities: DiscreteGestureCapabilities(tapZones: [], holdZones: allCorners),
                                                configuration: config)
            let outer = rec.ingest(frame: frame(t: 400, contacts: [(1, 0.24, 0.10, 1)]))
            check(outer.scheduleHold == nil, "Legacy multi-finger zone must not arm single-finger Hold")
            _ = rec.ingest(frame: frame(t: 400.1, contacts: []))
            rec.configuration.singleFingerCornerMargin = EdgeMargin(left: 0.26, right: 0.26, top: 0.12, bottom: 0.12)
            check(rec.ingest(frame: frame(t: 401, contacts: [(1, 0.24, 0.10, 1)])).scheduleHold != nil,
                  "Wide-short corner rectangle must accept x=0.24, y=0.10")
            _ = rec.ingest(frame: frame(t: 401.1, contacts: []))
            check(rec.ingest(frame: frame(t: 402, contacts: [(1, 0.24, 0.14, 1)])).scheduleHold == nil,
                  "Wide-short corner rectangle must reject y=0.14 above corner height 0.12")
            _ = rec.ingest(frame: frame(t: 402.1, contacts: []))

            // Repeated stage 1 must not move ordering watermark past delayed stage 2 or release.
            let pressRec = DiscreteGestureRecognizer(
                capabilities: DiscreteGestureCapabilities(clickZones: [.topLeft], forceClickZones: [.topLeft]),
                configuration: config
            )
            _ = pressRec.ingest(frame: frame(t: 410.0, contacts: [(1, 0.10, 0.90, 1)]))
            let st1 = pressRec.notePressure(stage: 1, bridgeGeneration: 1, sessionStartUptime: 410.0, eventUptime: 410.02)
            check(st1.claimsPhysicalPress && st1.schedulePressTimeout != nil, "Stage 1 must claim physical press")
            _ = pressRec.notePressure(stage: 1, bridgeGeneration: 1, sessionStartUptime: 410.0, eventUptime: 410.08)
            let delayedSt2 = pressRec.notePressure(stage: 2, bridgeGeneration: 1, sessionStartUptime: 410.0, eventUptime: 410.06)
            check(delayedSt2.trigger == .forceClick(fingers: 1, zone: .topLeft, cx: 0.10, cy: 0.90),
                  "Repeated stage 1 must not block an earlier-timestamped stage 2")
            _ = pressRec.ingest(frame: frame(t: 410.2, contacts: []))
            print("[TEST-DISCRETE] Independent corner proportions, localization, press dedup and YAML migration passed.")
        }

        // 9. EventClock normalization, repeat presses without lifting, super-corner settle & 2F secondary Force Anywhere
        do {
            // 9a. EventClock Apple Silicon (125/3) vs Intel (1/1) timestamp recovery
            let machRaw: UInt64 = 2_233_621_570_002
            let nsRaw: UInt64 = 93_067_565_618_041
            let receipt: TimeInterval = 93_067.570
            let decodedMach = EventClock.uptime(raw: machRaw, received: receipt, numer: 125, denom: 3)
            let decodedNS = EventClock.uptime(raw: nsRaw, received: receipt, numer: 125, denom: 3)
            check(decodedMach != nil && abs(decodedMach! - 93_067.565416750) < 0.000001,
                  "EventClock must convert 24 MHz Apple Silicon Mach ticks to host uptime seconds")
            check(decodedNS != nil && abs(decodedNS! - 93_067.565618041) < 0.000001,
                  "EventClock must preserve nanosecond gesture/pressure timestamps verbatim")
            check(EventClock.uptime(raw: nsRaw, received: receipt, numer: 1, denom: 1) != nil,
                  "EventClock must accept nanosecond timestamps on 1:1 timebase")
            check(EventClock.uptime(raw: 0, received: receipt, numer: 125, denom: 3) == nil,
                  "EventClock must reject zero timestamps")
            check(EventClock.uptime(raw: 93_065_000_000_000, received: receipt, numer: 125, denom: 3) == nil,
                  "EventClock must reject stale timestamps beyond maxAge")
            check(EventClock.uptime(raw: 93_067_600_000_000, received: receipt, numer: 125, denom: 3) == nil,
                  "EventClock must reject future timestamps beyond 2ms tolerance")

            // 9b. Repeated 1-finger corner Click without lifting finger + cycle timeout isolation + no Tap/Hold on lift
            activeStart = nil
            var repeatCfg = config
            repeatCfg.singleFingerCornerMargin = EdgeMargin(left: 0.05, right: 0.05, top: 0.12, bottom: 0.12)
            repeatCfg.verticalScale = 0.625
            let clickRec = DiscreteGestureRecognizer(
                capabilities: DiscreteGestureCapabilities(
                    tapZones: [.bottomRight],
                    holdZones: [.bottomRight],
                    clickZones: [.bottomRight],
                    forceClickZones: [.bottomRight]
                ),
                configuration: repeatCfg
            )
            clickRec.reset(newBridgeGeneration: 30)
            _ = clickRec.ingest(frame: frame(gen: 30, t: 500.0, contacts: [(1, 0.97, 0.05, 1.0)]))
            // Vertical fingertip roll inside small corner (dy=0.04 => scaled 0.025 <= 0.05 pre-press budget)
            _ = clickRec.ingest(frame: frame(gen: 30, t: 500.05, contacts: [(1, 0.97, 0.09, 1.0)]))
            let c1Down = clickRec.notePressure(stage: 1, bridgeGeneration: 30, sessionStartUptime: 500.0, eventUptime: 500.10)
            check(c1Down.pressOnset && c1Down.schedulePressTimeout != nil, "In-corner vertical roll must stay eligible for stage 1")
            let c1Timeout = c1Down.schedulePressTimeout!
            let c1Up = clickRec.notePressure(stage: 0, bridgeGeneration: 30, sessionStartUptime: 500.0, eventUptime: 500.18)
            check(c1Up.trigger == .click(fingers: 1, zone: .bottomRight), "First press release must fire Click")
            check(clickRec.finishedSessionStart == nil, "Re-armed press session must not be marked finished")
            // Isolated late stage 2 immediately after release without fresh stage 1 must stay inert
            check(clickRec.notePressure(stage: 2, bridgeGeneration: 30, sessionStartUptime: 500.0, eventUptime: 500.19).trigger == nil,
                  "Isolated late stage 2 right after release must stay inert")
            // Second click without lifting finger
            let c2Down = clickRec.notePressure(stage: 1, bridgeGeneration: 30, sessionStartUptime: 500.0, eventUptime: 500.30)
            check(c2Down.pressOnset && c2Down.schedulePressTimeout != nil, "Second click without lifting must arm")
            check(c2Down.schedulePressTimeout!.cycleID != c1Timeout.cycleID, "Each press cycle must get a distinct cycleID")
            check(!clickRec.evaluatePressTimeout(sessionID: c1Timeout.sessionID, cycleID: c1Timeout.cycleID, bridgeGeneration: 30, now: 501.2),
                  "Stale cycle-1 timeout must never cancel cycle-2 press")
            let c2Up = clickRec.notePressure(stage: 0, bridgeGeneration: 30, sessionStartUptime: 500.0, eventUptime: 500.38)
            check(c2Up.trigger == .click(fingers: 1, zone: .bottomRight), "Second press without lifting must fire Click")
            // Third press escalates to Force Click with 2->1->2 bounce and release -> no Click, then 4th Force Click!
            _ = clickRec.notePressure(stage: 1, bridgeGeneration: 30, sessionStartUptime: 500.0, eventUptime: 500.50)
            let f1 = clickRec.notePressure(stage: 2, bridgeGeneration: 30, sessionStartUptime: 500.0, eventUptime: 500.58)
            check(f1.trigger == .forceClick(fingers: 1, zone: .bottomRight, cx: 0.97, cy: 0.09) && f1.forceSource == .nativeStage2,
                  "Third press escalating to stage 2 must fire Force Click")
            // Hardware bounce 2 -> 1 -> 2 must NOT re-fire Force Click
            check(clickRec.notePressure(stage: 1, bridgeGeneration: 30, sessionStartUptime: 500.0, eventUptime: 500.61).trigger == nil,
                  "Deep press descent to stage 1 must stay inert")
            check(clickRec.notePressure(stage: 2, bridgeGeneration: 30, sessionStartUptime: 500.0, eventUptime: 500.63).trigger == nil,
                  "Deep press bounce 2->1->2 must never double-fire Force Click")
            check(clickRec.notePressure(stage: 0, bridgeGeneration: 30, sessionStartUptime: 500.0, eventUptime: 500.68).trigger == nil,
                  "Deep press release to stage 0 must never fire Click")
            // Fresh 1 -> 2 cycle without lifting fires a second Force Click
            _ = clickRec.notePressure(stage: 1, bridgeGeneration: 30, sessionStartUptime: 500.0, eventUptime: 500.80)
            let f2 = clickRec.notePressure(stage: 2, bridgeGeneration: 30, sessionStartUptime: 500.0, eventUptime: 500.88)
            check(f2.trigger == .forceClick(fingers: 1, zone: .bottomRight, cx: 0.97, cy: 0.09),
                  "Repeat Force Click without lifting finger must trigger cleanly after stage 0")
            _ = clickRec.notePressure(stage: 0, bridgeGeneration: 30, sessionStartUptime: 500.0, eventUptime: 500.95)
            // Final lift must never fire Tap or Hold after physical press
            check(clickRec.evaluateHoldTimer(sessionID: c1Timeout.sessionID, bridgeGeneration: 30, now: 501.0) == nil,
                  "Hold must stay permanently disabled after any physical press")
            check(clickRec.ingest(frame: frame(gen: 30, t: 501.0, contacts: [])).trigger == nil,
                  "Final lift after press cycles must never fire Tap or Click")

            // 9c. Actual drag after stage 1 still cancels Click
            _ = clickRec.ingest(frame: frame(gen: 30, t: 505.0, contacts: [(2, 0.97, 0.06, 1.0)]))
            _ = clickRec.notePressure(stage: 1, bridgeGeneration: 30, sessionStartUptime: 505.0, eventUptime: 505.03)
            let activeDrag = clickRec.ingest(frame: frame(gen: 30, t: 505.06, contacts: [(2, 0.935, 0.06, 1.0)]))
            check(activeDrag.cancelPressTimeout, "Horizontal drag > 0.03 during active press must cancel press")
            check(clickRec.notePressure(stage: 0, bridgeGeneration: 30, sessionStartUptime: 505.0, eventUptime: 505.10).trigger == nil,
                  "Cancelled drag press must not fire Click on release")
            _ = clickRec.ingest(frame: frame(gen: 30, t: 505.12, contacts: []))

            // 9d. 2-finger Force Click Anywhere via calibrated secondary-route hardware force (+ repeat without lifting)
            func forceFrame(gen: UInt64, t: TimeInterval, start: TimeInterval, supportsForce: Bool = true,
                            p0: Float, p1: Float, x0: Float = 0.45, y0: Float = 0.50, x1: Float = 0.55, y1: Float = 0.50) -> ContactFrameSnapshot {
                ContactFrameSnapshot(
                    bridgeGeneration: gen,
                    timestamp: t,
                    sessionStartUptime: start,
                    hostUptime: t,
                    landingInterval: t - start,
                    rawActiveCount: 2,
                    contacts: [
                        ContactSnapshot(id: 50, state: 4, x: x0, y: y0, vx: 0, vy: 0, size: 1.0, pressure: p0),
                        ContactSnapshot(id: 51, state: 4, x: x1, y: y1, vx: 0, vy: 0, size: 1.0, pressure: p1),
                    ],
                    deviceSupportsForce: supportsForce
                )
            }

            let pairRec = DiscreteGestureRecognizer(
                capabilities: DiscreteGestureCapabilities(twoFingerForceZones: [.any]),
                configuration: repeatCfg
            )
            pairRec.reset(newBridgeGeneration: 40)

            // Normal firm right-click (sum 180 -> 360) must NEVER trigger Force Click
            _ = pairRec.ingest(frame: forceFrame(gen: 40, t: 600.00, start: 600.00, p0: 80, p1: 90))
            _ = pairRec.noteSecondaryDown(bridgeGeneration: 40, sessionStartUptime: 600.00, eventUptime: 600.02)
            _ = pairRec.notePressure(stage: 1, pressureBehavior: .unknown, bridgeGeneration: 40, sessionStartUptime: 600.00, eventUptime: 600.021)
            check(pairRec.ingest(frame: forceFrame(gen: 40, t: 600.04, start: 600.00, p0: 170, p1: 190)).trigger == nil,
                  "Normal firm 2-finger right-click below force threshold must not trigger Force Click")
            _ = pairRec.notePressure(stage: 0, bridgeGeneration: 40, sessionStartUptime: 600.00, eventUptime: 600.08)

            // Intentional 2-finger secondary deep squeeze in center (sum 190 -> 620 -> 880) fires once with .hardwareForceThreshold
            _ = pairRec.noteSecondaryDown(bridgeGeneration: 40, sessionStartUptime: 600.00, eventUptime: 600.15)
            _ = pairRec.notePressure(stage: 1, pressureBehavior: .unknown, bridgeGeneration: 40, sessionStartUptime: 600.00, eventUptime: 600.151)
            // First above-threshold sample arms stability counter (needs 2 samples)
            check(pairRec.ingest(frame: forceFrame(gen: 40, t: 600.18, start: 600.00, p0: 300, p1: 320)).trigger == nil,
                  "Single-frame force spike must wait for stability sample")
            let secForce1 = pairRec.ingest(frame: forceFrame(gen: 40, t: 600.19, start: 600.00, p0: 420, p1: 460))
            check(secForce1.trigger == .forceClick(fingers: 2, zone: .any, cx: 0.50, cy: 0.50)
                  && secForce1.forceSource == .hardwareForceThreshold,
                  "Sustained 2-finger secondary force crossing must trigger Anywhere Force Click")
            // Higher peak & bounce must NOT double-fire before stage 0
            check(pairRec.ingest(frame: forceFrame(gen: 40, t: 600.22, start: 600.00, p0: 650, p1: 660)).trigger == nil,
                  "Peak after secondary crossing must not double-fire")
            check(pairRec.notePressure(stage: 2, bridgeGeneration: 40, sessionStartUptime: 600.00, eventUptime: 600.24).trigger == nil,
                  "Late native stage 2 in same cycle must be deduped after secondary force crossing")
            // Stage 0 re-arms without lifting fingers -> second deep squeeze fires a 2nd time!
            _ = pairRec.notePressure(stage: 0, bridgeGeneration: 40, sessionStartUptime: 600.00, eventUptime: 600.30)
            _ = pairRec.ingest(frame: forceFrame(gen: 40, t: 600.31, start: 600.00, p0: 40, p1: 40))
            _ = pairRec.noteSecondaryDown(bridgeGeneration: 40, sessionStartUptime: 600.00, eventUptime: 600.40)
            _ = pairRec.notePressure(stage: 1, pressureBehavior: .unknown, bridgeGeneration: 40, sessionStartUptime: 600.00, eventUptime: 600.401)
            _ = pairRec.ingest(frame: forceFrame(gen: 40, t: 600.43, start: 600.00, p0: 340, p1: 360))
            let secForce2 = pairRec.ingest(frame: forceFrame(gen: 40, t: 600.44, start: 600.00, p0: 450, p1: 470))
            check(secForce2.trigger == .forceClick(fingers: 2, zone: .any, cx: 0.50, cy: 0.50)
                  && secForce2.forceSource == .hardwareForceThreshold,
                  "Repeat 2-finger secondary Force Click without lifting must fire cleanly")
            _ = pairRec.ingest(frame: frame(gen: 40, t: 600.50, start: 600.00, host: 600.50, contacts: []))

            // Heavy resting fingers (420) clicking softly to 560 must not false-trigger; squeezing to 700+ must trigger
            _ = pairRec.ingest(frame: forceFrame(gen: 40, t: 602.00, start: 602.00, p0: 210, p1: 210))
            _ = pairRec.noteSecondaryDown(bridgeGeneration: 40, sessionStartUptime: 602.00, eventUptime: 602.02)
            _ = pairRec.notePressure(stage: 1, pressureBehavior: .unknown, bridgeGeneration: 40, sessionStartUptime: 602.00, eventUptime: 602.021)
            check(pairRec.ingest(frame: forceFrame(gen: 40, t: 602.04, start: 602.00, p0: 280, p1: 280)).trigger == nil,
                  "Light delta (+140) above heavy resting baseline must not trigger")
            check(pairRec.ingest(frame: forceFrame(gen: 40, t: 602.05, start: 602.00, p0: 280, p1: 280)).trigger == nil,
                  "Repeated light delta above heavy resting baseline must not trigger")
            _ = pairRec.ingest(frame: forceFrame(gen: 40, t: 602.07, start: 602.00, p0: 350, p1: 350))
            check(pairRec.ingest(frame: forceFrame(gen: 40, t: 602.08, start: 602.00, p0: 390, p1: 390)).trigger != nil,
                  "True squeeze (+280/+360) above heavy resting baseline must trigger")
            _ = pairRec.ingest(frame: frame(gen: 40, t: 602.12, start: 602.00, host: 602.12, contacts: []))

            // Tap-to-Click secondaryDown WITHOUT stage 1 OR unsupported force device must NEVER trigger
            _ = pairRec.ingest(frame: forceFrame(gen: 40, t: 604.00, start: 604.00, p0: 100, p1: 100))
            _ = pairRec.noteSecondaryDown(bridgeGeneration: 40, sessionStartUptime: 604.00, eventUptime: 604.02)
            check(pairRec.ingest(frame: forceFrame(gen: 40, t: 604.04, start: 604.00, p0: 500, p1: 500)).trigger == nil,
                  "secondaryDown without stage 1 (e.g. Tap-to-Click) must never trigger Force Click")
            check(pairRec.ingest(frame: forceFrame(gen: 40, t: 604.05, start: 604.00, p0: 550, p1: 550)).trigger == nil,
                  "Repeated high force without stage 1 must never trigger Force Click")
            _ = pairRec.ingest(frame: frame(gen: 40, t: 604.08, start: 604.00, host: 604.08, contacts: []))

            _ = pairRec.ingest(frame: forceFrame(gen: 40, t: 606.00, start: 606.00, supportsForce: false, p0: 100, p1: 100))
            _ = pairRec.noteSecondaryDown(bridgeGeneration: 40, sessionStartUptime: 606.00, eventUptime: 606.02)
            _ = pairRec.notePressure(stage: 1, pressureBehavior: .unknown, bridgeGeneration: 40, sessionStartUptime: 606.00, eventUptime: 606.021)
            check(pairRec.ingest(frame: forceFrame(gen: 40, t: 606.04, start: 606.00, supportsForce: false, p0: 600, p1: 600)).trigger == nil,
                  "Device without Force Touch support must never fire secondary hardware force route")
            check(pairRec.ingest(frame: forceFrame(gen: 40, t: 606.05, start: 606.00, supportsForce: false, p0: 650, p1: 650)).trigger == nil,
                  "Device without Force Touch support must stay native-stage-only")
            _ = pairRec.ingest(frame: frame(gen: 40, t: 606.08, start: 606.00, host: 606.08, contacts: []))

            print("[TEST-DISCRETE] EventClock, repeat presses without lifting, super-corner settle & 2F secondary Force Anywhere passed.")
        }

        // 10. Stage 3: 2-finger & 3-finger Pinch/Spread, negative cases, Force coexistence, 3F swipe arbitration & YAML
        do {
            activeStart = nil
            var pinchCfg = config
            pinchCfg.verticalScale = 0.625

            // 10a. 2-finger Pinch & Spread positive triggers + one-shot anti-jitter + natural asymmetric pinch
            let rec2 = DiscreteGestureRecognizer(
                capabilities: DiscreteGestureCapabilities(twoFingerPinch: true, twoFingerSpread: true),
                configuration: pinchCfg
            )
            rec2.reset(newBridgeGeneration: 50)

            // Symmetric 2-finger Pinch (r0 = 0.15 -> 0.09, logScale = -0.51, dr = 0.06)
            _ = rec2.ingest(frame: frame(gen: 50, t: 700.00, start: 700.00, host: 700.00,
                                         contacts: [(1, 0.35, 0.50, 1.0), (2, 0.65, 0.50, 1.0)]))
            check(rec2.ingest(frame: frame(gen: 50, t: 700.01, start: 700.00, host: 700.01,
                                           contacts: [(1, 0.39, 0.50, 1.0), (2, 0.61, 0.50, 1.0)])).trigger == nil,
                  "1st stability frame must not trigger 2F pinch yet")
            check(rec2.ingest(frame: frame(gen: 50, t: 700.02, start: 700.00, host: 700.02,
                                           contacts: [(1, 0.40, 0.50, 1.0), (2, 0.60, 0.50, 1.0)])).trigger == nil,
                  "2nd stability frame must not trigger 2F pinch yet")
            let p2 = rec2.ingest(frame: frame(gen: 50, t: 700.03, start: 700.00, host: 700.03,
                                              contacts: [(1, 0.41, 0.50, 1.0), (2, 0.59, 0.50, 1.0)]))
            check(p2.trigger == .pinch(fingers: 2), "3rd consistent frame must trigger 2-finger Pinch")
            // Jittering outward immediately after Pinch in same session must NOT trigger Spread or repeat Pinch
            check(rec2.ingest(frame: frame(gen: 50, t: 700.05, start: 700.00, host: 700.05,
                                           contacts: [(1, 0.20, 0.50, 1.0), (2, 0.80, 0.50, 1.0)])).trigger == nil,
                  "Consumed pinch session must not trigger Spread on rebound")
            _ = rec2.ingest(frame: frame(gen: 50, t: 700.07, start: 700.00, host: 700.07, contacts: []))

            // Asymmetric natural 2-finger Spread (thumb moves 25% of index)
            _ = rec2.ingest(frame: frame(gen: 50, t: 701.00, start: 701.00, host: 701.00,
                                         contacts: [(3, 0.44, 0.50, 1.0), (4, 0.56, 0.50, 1.0)]))
            _ = rec2.ingest(frame: frame(gen: 50, t: 701.01, start: 701.00, host: 701.01,
                                         contacts: [(3, 0.425, 0.50, 1.0), (4, 0.61, 0.50, 1.0)]))
            _ = rec2.ingest(frame: frame(gen: 50, t: 701.02, start: 701.00, host: 701.02,
                                         contacts: [(3, 0.42, 0.50, 1.0), (4, 0.625, 0.50, 1.0)]))
            let s2 = rec2.ingest(frame: frame(gen: 50, t: 701.03, start: 701.00, host: 701.03,
                                              contacts: [(3, 0.415, 0.50, 1.0), (4, 0.64, 0.50, 1.0)]))
            check(s2.trigger == .spread(fingers: 2), "Natural asymmetric 2-finger Spread must trigger")
            _ = rec2.ingest(frame: frame(gen: 50, t: 701.05, start: 701.00, host: 701.05, contacts: []))

            // 10b. 2-finger negative cases: pure scroll/translation, pure rotation, single-finger move, 2->3->2, ID swap, jitter
            // Pure translation (2-finger scroll)
            _ = rec2.ingest(frame: frame(gen: 50, t: 702.00, start: 702.00, host: 702.00,
                                         contacts: [(5, 0.40, 0.30, 1.0), (6, 0.60, 0.30, 1.0)]))
            for step in 1...5 {
                let dy = Float(step) * 0.04
                let r = rec2.ingest(frame: frame(gen: 50, t: 702.00 + Double(step) * 0.01, start: 702.00, host: 702.00 + Double(step) * 0.01,
                                                 contacts: [(5, 0.40, 0.30 + dy, 1.0), (6, 0.60, 0.30 + dy, 1.0)]))
                check(r.trigger == nil, "Pure 2-finger translation/scroll must never trigger pinch/spread")
            }
            _ = rec2.ingest(frame: frame(gen: 50, t: 702.10, start: 702.00, host: 702.10, contacts: []))

            // Pure rotation around center (constant physical radius)
            let rotR: Float = 0.12
            _ = rec2.ingest(frame: frame(gen: 50, t: 703.00, start: 703.00, host: 703.00,
                                         contacts: [(7, 0.50 - rotR, 0.50, 1.0), (8, 0.50 + rotR, 0.50, 1.0)]))
            for step in 1...5 {
                let ang = Float(step) * 0.25
                let dx = rotR * cos(ang)
                let dy = (rotR * sin(ang)) / pinchCfg.verticalScale
                let r = rec2.ingest(frame: frame(gen: 50, t: 703.00 + Double(step) * 0.01, start: 703.00, host: 703.00 + Double(step) * 0.01,
                                                 contacts: [(7, 0.50 - dx, 0.50 - dy, 1.0), (8, 0.50 + dx, 0.50 + dy, 1.0)]))
                check(r.trigger == nil, "Pure 2-finger rotation must never trigger pinch/spread")
            }
            _ = rec2.ingest(frame: frame(gen: 50, t: 703.10, start: 703.00, host: 703.10, contacts: []))

            // Single-finger moves inward while the other stays completely stationary
            _ = rec2.ingest(frame: frame(gen: 50, t: 704.00, start: 704.00, host: 704.00,
                                         contacts: [(9, 0.30, 0.50, 1.0), (10, 0.70, 0.50, 1.0)]))
            for step in 1...4 {
                let r = rec2.ingest(frame: frame(gen: 50, t: 704.00 + Double(step) * 0.01, start: 704.00, host: 704.00 + Double(step) * 0.01,
                                                 contacts: [(9, 0.30, 0.50, 1.0), (10, 0.70 - Float(step) * 0.04, 0.50, 1.0)]))
                check(r.trigger == nil, "Single-finger movement with stationary partner must not trigger 2F pinch")
            }
            _ = rec2.ingest(frame: frame(gen: 50, t: 704.10, start: 704.00, host: 704.10, contacts: []))

            // Contact count excursion 2 -> 3 -> 2 cancels 2F pinch
            _ = rec2.ingest(frame: frame(gen: 50, t: 705.00, start: 705.00, host: 705.00,
                                         contacts: [(11, 0.35, 0.50, 1.0), (12, 0.65, 0.50, 1.0)]))
            _ = rec2.ingest(frame: frame(gen: 50, t: 705.01, start: 705.00, host: 705.01,
                                         contacts: [(11, 0.35, 0.50, 1.0), (12, 0.65, 0.50, 1.0), (13, 0.50, 0.60, 1.0)]))
            for step in 2...5 {
                let r = rec2.ingest(frame: frame(gen: 50, t: 705.00 + Double(step) * 0.01, start: 705.00, host: 705.00 + Double(step) * 0.01,
                                                 contacts: [(11, 0.42, 0.50, 1.0), (12, 0.58, 0.50, 1.0)]))
                check(r.trigger == nil, "2->3->2 count excursion must permanently cancel 2F pinch until lift")
            }
            _ = rec2.ingest(frame: frame(gen: 50, t: 705.10, start: 705.00, host: 705.10, contacts: []))

            // Threshold jitter reversing direction before 3 stability frames must not fire
            _ = rec2.ingest(frame: frame(gen: 50, t: 706.00, start: 706.00, host: 706.00,
                                         contacts: [(14, 0.35, 0.50, 1.0), (15, 0.65, 0.50, 1.0)]))
            check(rec2.ingest(frame: frame(gen: 50, t: 706.01, start: 706.00, host: 706.01,
                                           contacts: [(14, 0.40, 0.50, 1.0), (15, 0.60, 0.50, 1.0)])).trigger == nil, "Jitter frame 1")
            check(rec2.ingest(frame: frame(gen: 50, t: 706.02, start: 706.00, host: 706.02,
                                           contacts: [(14, 0.40, 0.50, 1.0), (15, 0.60, 0.50, 1.0)])).trigger == nil, "Jitter frame 2")
            check(rec2.ingest(frame: frame(gen: 50, t: 706.03, start: 706.00, host: 706.03,
                                           contacts: [(14, 0.36, 0.50, 1.0), (15, 0.64, 0.50, 1.0)])).trigger == nil,
                  "Dip below threshold must reset stability counter")
            check(rec2.ingest(frame: frame(gen: 50, t: 706.04, start: 706.00, host: 706.04,
                                           contacts: [(14, 0.40, 0.50, 1.0), (15, 0.60, 0.50, 1.0)])).trigger == nil,
                  "First frame after jitter dip must restart stability count at 1")
            _ = rec2.ingest(frame: frame(gen: 50, t: 706.06, start: 706.00, host: 706.06, contacts: []))

            // 10c. 2-finger Force Click + 2-finger Pinch coexistence
            let rec2Both = DiscreteGestureRecognizer(
                capabilities: DiscreteGestureCapabilities(twoFingerForceZones: [.any], twoFingerPinch: true, twoFingerSpread: true),
                configuration: pinchCfg
            )
            rec2Both.reset(newBridgeGeneration: 51)
            // Pinch travels past 0.05 Force displacement limit and still triggers 2F Pinch, then blocks Force
            _ = rec2Both.ingest(frame: frame(gen: 51, t: 710.00, start: 710.00, host: 710.00,
                                             contacts: [(20, 0.30, 0.50, 1.0), (21, 0.70, 0.50, 1.0)]))
            _ = rec2Both.ingest(frame: frame(gen: 51, t: 710.01, start: 710.00, host: 710.01,
                                             contacts: [(20, 0.38, 0.50, 1.0), (21, 0.62, 0.50, 1.0)]))
            _ = rec2Both.ingest(frame: frame(gen: 51, t: 710.02, start: 710.00, host: 710.02,
                                             contacts: [(20, 0.40, 0.50, 1.0), (21, 0.60, 0.50, 1.0)]))
            let coexPinch = rec2Both.ingest(frame: frame(gen: 51, t: 710.03, start: 710.00, host: 710.03,
                                                         contacts: [(20, 0.42, 0.50, 1.0), (21, 0.58, 0.50, 1.0)]))
            check(coexPinch.trigger == .pinch(fingers: 2), "2F Pinch must succeed past 0.05 Force displacement limit when both enabled")
            check(rec2Both.notePressure(stage: 2, bridgeGeneration: 51, sessionStartUptime: 710.00, eventUptime: 710.05).trigger == nil,
                  "Fired 2F Pinch must consume session and block Force Click")
            _ = rec2Both.ingest(frame: frame(gen: 51, t: 710.08, start: 710.00, host: 710.08, contacts: []))
            // Physical stage 1 cancels 2F Pinch and allows 2F Force Click
            _ = rec2Both.ingest(frame: frame(gen: 51, t: 711.00, start: 711.00, host: 711.00,
                                             contacts: [(22, 0.40, 0.50, 1.0), (23, 0.60, 0.50, 1.0)]))
            _ = rec2Both.notePressure(stage: 1, bridgeGeneration: 51, sessionStartUptime: 711.00, eventUptime: 711.01)
            let coexForce = rec2Both.notePressure(stage: 2, bridgeGeneration: 51, sessionStartUptime: 711.00, eventUptime: 711.04)
            check(coexForce.trigger == .forceClick(fingers: 2, zone: .any, cx: 0.50, cy: 0.50),
                  "Physical press must cancel 2F Pinch and still fire 2F Force Click")
            _ = rec2Both.ingest(frame: frame(gen: 51, t: 711.08, start: 711.00, host: 711.08, contacts: []))

            // 10d. 3-finger Pinch & Spread (simultaneous, staggered 1->2->3, inline collinear) + 3F swipe arbitration + negative cases
            let rec3 = DiscreteGestureRecognizer(
                capabilities: DiscreteGestureCapabilities(threeFingerPinch: true, threeFingerSpread: true),
                configuration: pinchCfg
            )
            rec3.reset(newBridgeGeneration: 52)

            // Simultaneous 3-finger triangular Pinch
            _ = rec3.ingest(frame: frame(gen: 52, t: 720.00, start: 720.00, host: 720.00,
                                         contacts: [(30, 0.35, 0.35, 1.0), (31, 0.65, 0.35, 1.0), (32, 0.50, 0.72, 1.0)]))
            _ = rec3.ingest(frame: frame(gen: 52, t: 720.01, start: 720.00, host: 720.01,
                                         contacts: [(30, 0.41, 0.41, 1.0), (31, 0.59, 0.41, 1.0), (32, 0.50, 0.62, 1.0)]))
            _ = rec3.ingest(frame: frame(gen: 52, t: 720.02, start: 720.00, host: 720.02,
                                         contacts: [(30, 0.43, 0.43, 1.0), (31, 0.57, 0.43, 1.0), (32, 0.50, 0.58, 1.0)]))
            let p3 = rec3.ingest(frame: frame(gen: 52, t: 720.03, start: 720.00, host: 720.03,
                                              contacts: [(30, 0.44, 0.44, 1.0), (31, 0.56, 0.44, 1.0), (32, 0.50, 0.56, 1.0)]))
            check(p3.trigger == .pinch(fingers: 3), "3-finger triangular Pinch must trigger")
            check(rec3.finishedSessionStart == 720.00, "Triggered 3F Pinch must mark session finished/consumed")
            _ = rec3.ingest(frame: frame(gen: 52, t: 720.06, start: 720.00, host: 720.06, contacts: []))

            // Staggered 1 -> 2 -> 3 inline collinear Spread (middle finger sits at centroid)
            _ = rec3.ingest(frame: frame(gen: 52, t: 721.00, start: 721.00, host: 721.00,
                                         contacts: [(33, 0.42, 0.50, 1.0)]))
            _ = rec3.ingest(frame: frame(gen: 52, t: 721.02, start: 721.00, host: 721.02,
                                         contacts: [(33, 0.42, 0.50, 1.0), (34, 0.50, 0.50, 1.0)]))
            _ = rec3.ingest(frame: frame(gen: 52, t: 721.04, start: 721.00, host: 721.04,
                                         contacts: [(33, 0.42, 0.50, 1.0), (34, 0.50, 0.50, 1.0), (35, 0.58, 0.50, 1.0)]))
            _ = rec3.ingest(frame: frame(gen: 52, t: 721.06, start: 721.00, host: 721.06,
                                         contacts: [(33, 0.35, 0.50, 1.0), (34, 0.50, 0.50, 1.0), (35, 0.65, 0.50, 1.0)]))
            _ = rec3.ingest(frame: frame(gen: 52, t: 721.07, start: 721.00, host: 721.07,
                                         contacts: [(33, 0.33, 0.50, 1.0), (34, 0.50, 0.50, 1.0), (35, 0.67, 0.50, 1.0)]))
            let s3 = rec3.ingest(frame: frame(gen: 52, t: 721.08, start: 721.00, host: 721.08,
                                              contacts: [(33, 0.31, 0.50, 1.0), (34, 0.50, 0.50, 1.0), (35, 0.69, 0.50, 1.0)]))
            check(s3.trigger == .spread(fingers: 3), "Staggered 1->2->3 inline collinear Spread must trigger")
            _ = rec3.ingest(frame: frame(gen: 52, t: 721.12, start: 721.00, host: 721.12, contacts: []))

            // 3-finger pure swipe translation must NEVER trigger 3F pinch/spread
            _ = rec3.ingest(frame: frame(gen: 52, t: 722.00, start: 722.00, host: 722.00,
                                         contacts: [(36, 0.35, 0.30, 1.0), (37, 0.50, 0.35, 1.0), (38, 0.65, 0.30, 1.0)]))
            for step in 1...5 {
                let dy = Float(step) * 0.05
                let r = rec3.ingest(frame: frame(gen: 52, t: 722.00 + Double(step) * 0.01, start: 722.00, host: 722.00 + Double(step) * 0.01,
                                                 contacts: [(36, 0.35, 0.30 + dy, 1.0), (37, 0.50, 0.35 + dy, 1.0), (38, 0.65, 0.30 + dy, 1.0)]))
                check(r.trigger == nil, "Pure 3-finger swipe must never trigger 3F pinch/spread")
            }
            _ = rec3.ingest(frame: frame(gen: 52, t: 722.10, start: 722.00, host: 722.10, contacts: []))

            // 4th finger joining (3 -> 4 -> 3) must cancel 3F pinch immediately
            _ = rec3.ingest(frame: frame(gen: 52, t: 723.00, start: 723.00, host: 723.00,
                                         contacts: [(39, 0.35, 0.35, 1.0), (40, 0.65, 0.35, 1.0), (41, 0.50, 0.72, 1.0)]))
            _ = rec3.ingest(frame: frame(gen: 52, t: 723.01, start: 723.00, host: 723.01,
                                         contacts: [(39, 0.38, 0.38, 1.0), (40, 0.62, 0.38, 1.0), (41, 0.50, 0.66, 1.0), (42, 0.25, 0.25, 1.0)]))
            for step in 2...5 {
                let r = rec3.ingest(frame: frame(gen: 52, t: 723.00 + Double(step) * 0.01, start: 723.00, host: 723.00 + Double(step) * 0.01,
                                                 contacts: [(39, 0.44, 0.44, 1.0), (40, 0.56, 0.44, 1.0), (41, 0.50, 0.56, 1.0)]))
                check(r.trigger == nil, "3->4->3 thumb/4th-finger excursion must permanently cancel 3F pinch")
            }
            _ = rec3.ingest(frame: frame(gen: 52, t: 723.10, start: 723.00, host: 723.10, contacts: []))

            // Legacy 3-finger swipe locking cancels 3F pinch mutually exclusively
            _ = rec3.ingest(frame: frame(gen: 52, t: 724.00, start: 724.00, host: 724.00,
                                         contacts: [(43, 0.35, 0.35, 1.0), (44, 0.65, 0.35, 1.0), (45, 0.50, 0.72, 1.0)]))
            rec3.cancelThreeFingerPinch(reason: "legacy swipe locked")
            for step in 1...4 {
                let r = rec3.ingest(frame: frame(gen: 52, t: 724.00 + Double(step) * 0.01, start: 724.00, host: 724.00 + Double(step) * 0.01,
                                                 contacts: [(43, 0.44, 0.44, 1.0), (44, 0.56, 0.44, 1.0), (45, 0.50, 0.56, 1.0)]))
                check(r.trigger == nil, "Once legacy 3-finger swipe locks, 3F pinch must never trigger")
            }
            _ = rec3.ingest(frame: frame(gen: 52, t: 724.10, start: 724.00, host: 724.10, contacts: []))

            // 10e. Stage 3 rules, finger gating, YAML round-trip & localization
            let pinch2Rule = GestureRule(fingers: 2, direction: .pinch, action: .minimizeWindow)
            let spread2Rule = GestureRule(fingers: 2, direction: .spread, action: .maximizeWindow)
            let pinch3Rule = GestureRule(fingers: 3, direction: .pinch, action: .showDesktop)
            let spread3Rule = GestureRule(fingers: 3, direction: .spread, action: .missionControl)
            let badPinch1 = GestureRule(fingers: 1, direction: .pinch, action: .showDesktop)
            let badSpread6 = GestureRule(fingers: 6, direction: .spread, action: .showDesktop)
            check(pinch2Rule.isActive && spread2Rule.isActive && pinch3Rule.isActive && spread3Rule.isActive,
                  "All 4 Stage 3 pinch/spread rules (2F/3F) must be active")
            check(!badPinch1.isActive && !badSpread6.isActive,
                  "Unsupported finger counts (1F/6F) for pinch/spread must stay inactive")
            check(pinch2Rule.matchSignature != spread2Rule.matchSignature && pinch3Rule.matchSignature != spread3Rule.matchSignature,
                  "Pinch and Spread must have distinct match signatures")
            check(GestureRuleResolver.minimumDiscreteRuleFingers(in: [pinch3Rule, spread3Rule]) == 3,
                  "3-finger pinch/spread alone must keep minimum contact floor at 3")
            check(GestureRuleResolver.minimumDiscreteRuleFingers(in: [pinch2Rule, spread3Rule]) == 2,
                  "Adding 2-finger pinch must request minimum contact floor 2")
            let pinchOnlyCaps = GestureRuleResolver.discreteGestureCapabilities(in: [pinch2Rule, spread3Rule])
            check(pinchOnlyCaps.observesPressureInput && !pinchOnlyCaps.observesPressActions,
                  "Pinch-only configs must keep listen-only pressure observation active (M3) without enabling pointer press monitors")

            var stage3Cfg = GlideConfig()
            stage3Cfg.gestures = GlideConfig.gestures(from: [pinch2Rule, spread2Rule, pinch3Rule, spread3Rule])
            let stage3YAML = GlideConfigSerializer.serialize(stage3Cfg)
            guard let reparsedStage3 = GlideConfigParser.parse(yaml: stage3YAML) else {
                check(false, "Stage 3 YAML failed to re-parse")
                return
            }
            let rt3 = reparsedStage3.toRules().map(Settings.normalizedRule)
            check(rt3.count == 4, "Stage 3 YAML round-trip must preserve all 4 rules")
            check(rt3.contains { $0.fingers == 2 && $0.direction == .pinch && $0.action == .minimizeWindow },
                  "YAML round-trip must preserve 2-finger Pinch")
            check(rt3.contains { $0.fingers == 2 && $0.direction == .spread && $0.action == .maximizeWindow },
                  "YAML round-trip must preserve 2-finger Spread")
            check(rt3.contains { $0.fingers == 3 && $0.direction == .pinch && $0.action == .showDesktop },
                  "YAML round-trip must preserve 3-finger Pinch")
            check(rt3.contains { $0.fingers == 3 && $0.direction == .spread && $0.action == .missionControl },
                  "YAML round-trip must preserve 3-finger Spread")
            check(GestureDirection.pinch.rawValue == "Pinch" && GestureDirection.spread.rawValue == "Spread",
                  "English rawValues for pinch/spread must stay stable")

            print("[TEST-DISCRETE] Stage 3 2F/3F pinch/spread, negative cases, coexistence, 3F swipe arbitration & YAML passed.")
        }

        // 11. End-to-End C-Callback-to-Swift-Engine Hardening Regressions (Codex Review H1–H5, M1–M7, L1–L2)
        verifyStage3HardeningRegressions(check)
        verifyStage4NativeZoom(check)

        verifyLogFile(check)
        verifyTrackPointFrames(check)
        print("[TEST-DISCRETE] ✅ Stages 1–4, common trackpad gestures and Native Zoom verification PASSED.")
    }

    private static func verifyLogFile(_ check: (Bool, String) -> Void) {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let url = dir.appendingPathComponent("debug.log")
        let old = url.appendingPathExtension("old")
        let file = AppLogger.LogFile(url: url, limit: 8)
        defer {
            file.close()
            try? fm.removeItem(at: dir)
        }
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("ab".utf8).write(to: url)
            try file.append(Data("cd".utf8))
            // Rename the open inode. A per-line reopen would write to a different file.
            let moved = dir.appendingPathComponent("open")
            try fm.moveItem(at: url, to: moved)
            try file.append(Data("efgh".utf8))
            check(try Data(contentsOf: moved) == Data("abcdefgh".utf8), "Logger must reuse its open handle")
            try fm.moveItem(at: moved, to: url)
            try file.append(Data("12345678".utf8))
            check(try Data(contentsOf: old) == Data("abcdefgh".utf8), "Rotation must include pre-existing bytes")
            try file.append(Data("9".utf8))
            check(try Data(contentsOf: old) == Data("12345678".utf8), "Rotation must replace the older backup")
            check(try Data(contentsOf: url) == Data("9".utf8), "Rotated line belongs in the new file")
            try file.clear()
            check(try Data(contentsOf: url).isEmpty && !fm.fileExists(atPath: old.path), "Clear resets both log files")
            try file.append(Data("after".utf8))
            file.close()
            try file.append(Data("off".utf8))
            check(try Data(contentsOf: url) == Data("afteroff".utf8), "Writer must resume after clear and close")
            print("[TEST-DISCRETE] Persistent log handle, rotation, clear and reopen passed.")
        } catch {
            check(false, "Log file fixture failed: \(error)")
        }
    }

    @MainActor
    private static func verifyStage3HardeningRegressions(_ check: (Bool, String) -> Void) {
        func drainMain() {
            var done = false
            DispatchQueue.main.async { done = true }
            let limit = Date(timeIntervalSinceNow: 1.0)
            while !done && Date() < limit {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.002))
            }
            check(done, "Main queue must drain test packets")
        }

        func pt(_ id: Int32, _ x: Float, _ y: Float, vx: Float = 0, vy: Float = 0, pressure: Float = 0) -> GLDTouchPoint {
            GLDTouchPoint(identifier: id, state: 4, x: x, y: y, vx: vx, vy: vy, size: 1.0, pressure: pressure)
        }

        func inject(_ t: TimeInterval, _ contacts: [GLDTouchPoint]) {
            contacts.withUnsafeBufferPointer { buf in
                GLDTTestInjectFrame(buf.baseAddress, Int32(buf.count), t)
            }
        }

        // --- H1 + H4: Direct C callback -> Swift recognizer across floors 1, 2, 3 ---
        do {
            final class CaptureBox {
                var frames: [ContactFrameSnapshot] = []
                var generation: UInt64 = 900
            }
            let box = CaptureBox()
            let captureCallback: GLDTFrameCallback = { points, count, timestamp, startUptime, landingInterval, info, ctx in
                guard let ctx else { return }
                let b = Unmanaged<CaptureBox>.fromOpaque(ctx).takeUnretainedValue()
                let list: [ContactSnapshot]
                if let points, count > 0 {
                    list = UnsafeBufferPointer(start: points, count: Int(count)).map {
                        ContactSnapshot(id: $0.identifier, state: $0.state, x: $0.x, y: $0.y,
                                        vx: $0.vx, vy: $0.vy, size: $0.size, pressure: $0.pressure)
                    }
                } else {
                    list = []
                }
                let host = (landingInterval.isFinite && landingInterval >= 0) ? (startUptime + landingInterval) : startUptime
                b.frames.append(ContactFrameSnapshot(
                    bridgeGeneration: b.generation,
                    timestamp: timestamp,
                    sessionStartUptime: startUptime,
                    hostUptime: host,
                    landingInterval: landingInterval,
                    rawActiveCount: Int(count),
                    contacts: list,
                    sessionSequence: info.session_sequence, leadingContactMoved: info.leading_contact_moved,
                    deviceSupportsForce: GLDTDeviceSupportsForce(),
                    secondaryForceProfileSupported: GLDTDeviceSupportsCalibratedSecondaryForce()
                ))
            }

            let rawBox = Unmanaged.passUnretained(box).toOpaque()
            defer { GLDTTestDetach() }

            // H1 across floors 1, 2, and 3:
            for floor: Int32 in [1, 2, 3] {
                box.generation += 1
                check(GLDTTestAttach(captureCallback, rawBox, true, true, 0x72, 142.67, 85.09), "GLDTTestAttach must succeed")
                GLDTSetMinimumContactCount(floor, true, (1 << 2) | (1 << 3), 0, false)

                var cfg = DiscreteGestureConfiguration()
                cfg.verticalScale = Float(85.09 / 142.67)
                let rec = DiscreteGestureRecognizer(
                    capabilities: DiscreteGestureCapabilities(threeFingerPinch: true, threeFingerSpread: true),
                    configuration: cfg
                )
                rec.reset(newBridgeGeneration: box.generation)

                func runAndCollectTriggers() -> [DiscreteGestureTrigger] {
                    let delivered = box.frames
                    box.frames.removeAll()
                    var triggers: [DiscreteGestureTrigger] = []
                    for f in delivered {
                        if let tr = rec.ingest(frame: f).trigger { triggers.append(tr) }
                    }
                    return triggers
                }

                // 1) Direct 0 -> [A,B,C] + pinch
                let baseT = 100.0 + Double(floor) * 10.0
                inject(baseT + 0.000, [pt(1, 0.35, 0.35), pt(2, 0.65, 0.35), pt(3, 0.50, 0.72)])
                inject(baseT + 0.024, [pt(1, 0.42, 0.42), pt(2, 0.58, 0.42), pt(3, 0.50, 0.58)])
                inject(baseT + 0.048, [pt(1, 0.43, 0.43), pt(2, 0.57, 0.43), pt(3, 0.50, 0.56)])
                inject(baseT + 0.072, [pt(1, 0.44, 0.44), pt(2, 0.56, 0.44), pt(3, 0.50, 0.55)])
                inject(baseT + 0.120, [])
                check(runAndCollectTriggers() == [.pinch(fingers: 3)],
                      "H1 floor \(floor): direct 0->3 landing must pass C bridge and trigger 3F Pinch")

                // 2) Staggered [A] -> [A,B,C] (24ms) + spread
                let t2 = baseT + 1.0
                inject(t2 + 0.000, [pt(4, 0.42, 0.50)])
                inject(t2 + 0.024, [pt(4, 0.42, 0.50), pt(5, 0.50, 0.50), pt(6, 0.58, 0.50)])
                inject(t2 + 0.048, [pt(4, 0.34, 0.50), pt(5, 0.50, 0.50), pt(6, 0.66, 0.50)])
                inject(t2 + 0.072, [pt(4, 0.32, 0.50), pt(5, 0.50, 0.50), pt(6, 0.68, 0.50)])
                inject(t2 + 0.096, [pt(4, 0.30, 0.50), pt(5, 0.50, 0.50), pt(6, 0.70, 0.50)])
                inject(t2 + 0.140, [])
                check(runAndCollectTriggers() == [.spread(fingers: 3)],
                      "H1 floor \(floor): 1->3 landing retaining original ID must trigger 3F Spread")

                // 3) Staggered [A] -> [A,B] -> [A,B,C] (24ms steps) + spread
                let t3 = baseT + 2.0
                inject(t3 + 0.000, [pt(7, 0.42, 0.50)])
                inject(t3 + 0.024, [pt(7, 0.42, 0.50), pt(8, 0.50, 0.50)])
                inject(t3 + 0.048, [pt(7, 0.42, 0.50), pt(8, 0.50, 0.50), pt(9, 0.58, 0.50)])
                inject(t3 + 0.072, [pt(7, 0.34, 0.50), pt(8, 0.50, 0.50), pt(9, 0.66, 0.50)])
                inject(t3 + 0.096, [pt(7, 0.32, 0.50), pt(8, 0.50, 0.50), pt(9, 0.68, 0.50)])
                inject(t3 + 0.120, [pt(7, 0.30, 0.50), pt(8, 0.50, 0.50), pt(9, 0.70, 0.50)])
                inject(t3 + 0.160, [])
                check(runAndCollectTriggers() == [.spread(fingers: 3)],
                      "H1 floor \(floor): 1->2->3 landing retaining both IDs must trigger 3F Spread")

                // 4) Hidden ID loss [A,B] -> [B] -> [B,C] -> [B,C,D] must return landingInterval < 0 and 0 triggers
                let t4 = baseT + 3.0
                inject(t4 + 0.000, [pt(10, 0.42, 0.50), pt(11, 0.50, 0.50)])
                inject(t4 + 0.024, [pt(11, 0.50, 0.50)])
                inject(t4 + 0.048, [pt(11, 0.50, 0.50), pt(12, 0.58, 0.50)])
                inject(t4 + 0.072, [pt(11, 0.50, 0.50), pt(12, 0.58, 0.50), pt(13, 0.42, 0.50)])
                inject(t4 + 0.096, [pt(11, 0.50, 0.50), pt(12, 0.68, 0.50), pt(13, 0.32, 0.50)])
                inject(t4 + 0.120, [pt(11, 0.50, 0.50), pt(12, 0.70, 0.50), pt(13, 0.30, 0.50)])
                inject(t4 + 0.144, [pt(11, 0.50, 0.50), pt(12, 0.72, 0.50), pt(13, 0.28, 0.50)])
                inject(t4 + 0.180, [])
                if let firstTriplet = box.frames.first(where: { $0.rawActiveCount == 3 }) {
                    check(firstTriplet.landingInterval < 0,
                          "H1 floor \(floor): hidden ID loss [A,B]->[B]->[B,C]->[B,C,D] must report negative landingInterval")
                }
                check(runAndCollectTriggers().isEmpty,
                      "H1 floor \(floor): hidden ID loss must never trigger 3F Spread")

                // 5) Same-frame ID swap [A,B] -> [B,C] -> [B,C,D] must also be rejected
                let t5 = baseT + 4.0
                inject(t5 + 0.000, [pt(20, 0.42, 0.50), pt(21, 0.50, 0.50)])
                inject(t5 + 0.024, [pt(21, 0.50, 0.50), pt(22, 0.58, 0.50)])
                inject(t5 + 0.048, [pt(21, 0.50, 0.50), pt(22, 0.58, 0.50), pt(23, 0.42, 0.50)])
                inject(t5 + 0.072, [pt(21, 0.50, 0.50), pt(22, 0.68, 0.50), pt(23, 0.32, 0.50)])
                inject(t5 + 0.096, [pt(21, 0.50, 0.50), pt(22, 0.70, 0.50), pt(23, 0.30, 0.50)])
                inject(t5 + 0.120, [pt(21, 0.50, 0.50), pt(22, 0.72, 0.50), pt(23, 0.28, 0.50)])
                inject(t5 + 0.160, [])
                check(runAndCollectTriggers().isEmpty,
                      "H1 floor \(floor): same-frame ID swap [A,B]->[B,C]->[B,C,D] must never trigger")

                // 6) Excursion above 3 ([A,B] -> [A,B,C,D] -> [A,B,C]) must stay rejected
                let t6 = baseT + 5.0
                inject(t6 + 0.000, [pt(30, 0.42, 0.50), pt(31, 0.50, 0.50)])
                inject(t6 + 0.024, [pt(30, 0.42, 0.50), pt(31, 0.50, 0.50), pt(32, 0.58, 0.50), pt(33, 0.50, 0.70)])
                inject(t6 + 0.048, [pt(30, 0.42, 0.50), pt(31, 0.50, 0.50), pt(32, 0.58, 0.50)])
                inject(t6 + 0.072, [pt(30, 0.32, 0.50), pt(31, 0.50, 0.50), pt(32, 0.68, 0.50)])
                inject(t6 + 0.096, [pt(30, 0.30, 0.50), pt(31, 0.50, 0.50), pt(32, 0.70, 0.50)])
                inject(t6 + 0.120, [pt(30, 0.28, 0.50), pt(31, 0.50, 0.50), pt(32, 0.72, 0.50)])
                inject(t6 + 0.160, [])
                check(runAndCollectTriggers().isEmpty,
                      "H1 floor \(floor): excursion above 3 must stay rejected until all-up")

                GLDTTestDetach()
            }

            // H4: Stationary confirmation plateaus (2F Spread, 3F Pinch, 2F Force plateau & slow threshold crossings)
            box.generation += 1
            check(GLDTTestAttach(captureCallback, rawBox, true, true, 0x72, 150.0, 93.75), "GLDTTestAttach for H4")
            GLDTSetMinimumContactCount(2, true, (1 << 2) | (1 << 3), 0, false)
            box.frames.removeAll()
            // 2F Spread baseline + 12 identical stationary spread samples 24ms apart
            inject(200.000, [pt(1, 0.45, 0.50), pt(2, 0.55, 0.50)])
            for step in 1...12 {
                inject(200.000 + Double(step) * 0.024, [pt(1, 0.36, 0.50), pt(2, 0.64, 0.50)])
            }
            inject(200.350, [])
            let delivered2FSpread = box.frames
            check(delivered2FSpread.count >= 5 && delivered2FSpread.count <= 10,
                  "H4: stationary 2F spread plateau must forward bounded confirmation samples then stay silent (got \(delivered2FSpread.count))")
            let recH4 = DiscreteGestureRecognizer(
                capabilities: DiscreteGestureCapabilities(twoFingerForceZones: [.any], twoFingerSpread: true, threeFingerPinch: true)
            )
            recH4.reset(newBridgeGeneration: box.generation)
            var spreadTriggered = false
            for f in delivered2FSpread {
                if recH4.ingest(frame: f).trigger == .spread(fingers: 2) { spreadTriggered = true }
            }
            check(spreadTriggered, "H4: stationary 2F Spread plateau through C bridge must confirm and trigger")

            // Stationary 2F Force plateau: 150 -> 12 identical 600 frames
            box.frames.removeAll()
            inject(205.000, [pt(1, 0.45, 0.50, pressure: 75), pt(2, 0.55, 0.50, pressure: 75)])
            for step in 1...12 {
                inject(205.000 + Double(step) * 0.024, [pt(1, 0.45, 0.50, pressure: 300), pt(2, 0.55, 0.50, pressure: 300)])
            }
            inject(205.350, [])
            let deliveredForcePlateau = box.frames
            check(deliveredForcePlateau.count >= 4 && deliveredForcePlateau.count <= 10,
                  "H4: stationary 600-unit force plateau must forward bounded confirmation ticks then stay silent (got \(deliveredForcePlateau.count))")
            var forcePlateauTriggered = false
            for (idx, f) in deliveredForcePlateau.enumerated() {
                if idx == 1 {
                    _ = recH4.noteSecondaryDown(bridgeGeneration: f.bridgeGeneration, sessionStartUptime: f.sessionStartUptime, eventUptime: f.sessionStartUptime + 0.01)
                    _ = recH4.notePressure(stage: 1, pressureBehavior: .unknown, bridgeGeneration: f.bridgeGeneration, sessionStartUptime: f.sessionStartUptime, eventUptime: f.sessionStartUptime + 0.011)
                }
                let r = recH4.ingest(frame: f)
                if case .forceClick(fingers: 2, _, _, _) = r.trigger { forcePlateauTriggered = true }
            }
            check(forcePlateauTriggered, "H4: stationary 600-unit 2F force plateau must confirm and trigger Force Click")

            // Small threshold crossing (< 15 units): 542 -> 552 -> 552
            box.frames.removeAll()
            inject(210.000, [pt(1, 0.45, 0.50, pressure: 75), pt(2, 0.55, 0.50, pressure: 75)])
            inject(210.024, [pt(1, 0.45, 0.50, pressure: 271), pt(2, 0.55, 0.50, pressure: 271)]) // 542
            inject(210.048, [pt(1, 0.45, 0.50, pressure: 276), pt(2, 0.55, 0.50, pressure: 276)]) // 552 (+10 < 15!)
            inject(210.072, [pt(1, 0.45, 0.50, pressure: 276), pt(2, 0.55, 0.50, pressure: 276)]) // 552 stationary confirm
            inject(210.120, [])
            var smallCrossingTriggered = false
            for (idx, f) in box.frames.enumerated() {
                if idx == 1 {
                    _ = recH4.noteSecondaryDown(bridgeGeneration: f.bridgeGeneration, sessionStartUptime: f.sessionStartUptime, eventUptime: f.sessionStartUptime + 0.01)
                    _ = recH4.notePressure(stage: 1, pressureBehavior: .unknown, bridgeGeneration: f.bridgeGeneration, sessionStartUptime: f.sessionStartUptime, eventUptime: f.sessionStartUptime + 0.011)
                }
                if case .forceClick(fingers: 2, _, _, _) = recH4.ingest(frame: f).trigger {
                    smallCrossingTriggered = true
                }
            }
            check(smallCrossingTriggered, "H4: small <15-unit force crossing across 550 must be forwarded and trigger Force Click")

            // H4 Defect #3a: Elevated baseline 400 (Swift threshold = 620): 10 ticks at 619 then 8 ticks at 620 must still forward & trigger!
            box.frames.removeAll()
            inject(211.000, [pt(1, 0.45, 0.50, pressure: 200), pt(2, 0.55, 0.50, pressure: 200)]) // baseline 400
            for step in 1...10 {
                inject(211.000 + Double(step) * 0.024, [pt(1, 0.45, 0.50, pressure: 309.5), pt(2, 0.55, 0.50, pressure: 309.5)]) // 619
            }
            for step in 11...18 {
                inject(211.000 + Double(step) * 0.024, [pt(1, 0.45, 0.50, pressure: 310.0), pt(2, 0.55, 0.50, pressure: 310.0)]) // 620
            }
            inject(211.500, [])
            let delivered620 = box.frames.filter { $0.contacts.count == 2 && ($0.contacts[0].pressure + $0.contacts[1].pressure) >= 620 }
            check(delivered620.count >= 2, "H4: 619->620 crossing after 10 ticks at 619 must forward >=2 ticks at 620 (got \(delivered620.count))")
            var triggered620 = false
            for (idx, f) in box.frames.enumerated() {
                if idx == 1 {
                    _ = recH4.noteSecondaryDown(bridgeGeneration: f.bridgeGeneration, sessionStartUptime: f.sessionStartUptime, eventUptime: f.sessionStartUptime + 0.01)
                    _ = recH4.notePressure(stage: 1, pressureBehavior: .unknown, bridgeGeneration: f.bridgeGeneration, sessionStartUptime: f.sessionStartUptime, eventUptime: f.sessionStartUptime + 0.011)
                }
                if case .forceClick(fingers: 2, _, _, _) = recH4.ingest(frame: f).trigger {
                    triggered620 = true
                }
            }
            check(triggered620, "H4: baseline-400 crossing 619->620 must trigger 2F Force Click")

            // H4 Defect #3b: 2F Spread r0 = 0.15000 (log threshold ~0.18321): 10 ticks at 0.18315 then 8 ticks at 0.18330 must forward & trigger!
            box.frames.removeAll()
            inject(213.000, [pt(1, 0.35000, 0.50), pt(2, 0.65000, 0.50)]) // r0 = 0.15000
            for step in 1...10 {
                inject(213.000 + Double(step) * 0.024, [pt(1, 0.50 - 0.18315, 0.50), pt(2, 0.50 + 0.18315, 0.50)])
            }
            for step in 11...18 {
                inject(213.000 + Double(step) * 0.024, [pt(1, 0.50 - 0.18330, 0.50), pt(2, 0.50 + 0.18330, 0.50)])
            }
            inject(213.500, [])
            var slowSpreadTriggered = false
            for f in box.frames {
                if recH4.ingest(frame: f).trigger == .spread(fingers: 2) { slowSpreadTriggered = true }
            }
            check(slowSpreadTriggered, "H4: hovering at 0.18315 before nudging to 0.18330 must NOT exhaust budget and must trigger 2F Spread")

            // H4 Final #3a: Interrupted force crossing (baseline 400 -> 1x 621 -> 10x 619 -> 8x 620) must still forward 620 and trigger!
            box.frames.removeAll()
            inject(213.600, [pt(1, 0.45, 0.50, pressure: 200), pt(2, 0.55, 0.50, pressure: 200)]) // baseline 400
            inject(213.624, [pt(1, 0.45, 0.50, pressure: 310.5), pt(2, 0.55, 0.50, pressure: 310.5)]) // 621 (1 sample)
            for step in 2...11 {
                inject(213.600 + Double(step) * 0.024, [pt(1, 0.45, 0.50, pressure: 309.5), pt(2, 0.55, 0.50, pressure: 309.5)]) // 619 x 10
            }
            for step in 12...19 {
                inject(213.600 + Double(step) * 0.024, [pt(1, 0.45, 0.50, pressure: 310.0), pt(2, 0.55, 0.50, pressure: 310.0)]) // 620 x 8
            }
            inject(214.200, [])
            let interrupted620 = box.frames.filter { $0.contacts.count == 2 && abs(($0.contacts[0].pressure + $0.contacts[1].pressure) - 620.0) < 0.1 }
            check(interrupted620.count >= 2,
                  "H4 #3a: interrupted force crossing 621->619x10->620x8 must forward >=2 samples at 620 (got \(interrupted620.count))")
            var interruptedForceTriggered = false
            for (idx, f) in box.frames.enumerated() {
                if idx == 1 {
                    _ = recH4.noteSecondaryDown(bridgeGeneration: f.bridgeGeneration, sessionStartUptime: f.sessionStartUptime, eventUptime: f.sessionStartUptime + 0.01)
                    _ = recH4.notePressure(stage: 1, pressureBehavior: .unknown, bridgeGeneration: f.bridgeGeneration, sessionStartUptime: f.sessionStartUptime, eventUptime: f.sessionStartUptime + 0.011)
                }
                if case .forceClick(fingers: 2, _, _, _) = recH4.ingest(frame: f).trigger {
                    interruptedForceTriggered = true
                }
            }
            check(interruptedForceTriggered, "H4 #3a: interrupted 621->619x10->620x8 must confirm and trigger 2F Force Click")

            // H4 Sign-off #3c: 1.8s pre-press dwell at pair force 460 followed by squeeze to 700 must forward >=2 samples at 700 and trigger!
            box.frames.removeAll()
            inject(214.000, [pt(1, 0.45, 0.50, pressure: 230), pt(2, 0.55, 0.50, pressure: 230)]) // 460
            for step in 1...75 { // 1.80s dwell at 460
                inject(214.000 + Double(step) * 0.024, [pt(1, 0.45, 0.50, pressure: 230), pt(2, 0.55, 0.50, pressure: 230)])
            }
            for step in 76...83 { // 8 ticks at 700 after 1.8s dwell
                inject(214.000 + Double(step) * 0.024, [pt(1, 0.45, 0.50, pressure: 350), pt(2, 0.55, 0.50, pressure: 350)])
            }
            inject(216.100, [])
            let dwell700 = box.frames.filter { $0.contacts.count == 2 && abs(($0.contacts[0].pressure + $0.contacts[1].pressure) - 700.0) < 0.1 }
            check(dwell700.count >= 2,
                  "H4 #3c: 1.8s pre-press dwell at 460 then squeeze to 700 must forward >=2 samples at 700 (got \(dwell700.count))")
            var dwell700Triggered = false
            for (idx, f) in box.frames.enumerated() {
                if idx == 1 {
                    // Press onset happens near the end of the 1.8s dwell (at baseline 460 -> threshold 680 < 700)
                    _ = recH4.noteSecondaryDown(bridgeGeneration: f.bridgeGeneration, sessionStartUptime: f.sessionStartUptime, eventUptime: f.sessionStartUptime + 1.80)
                    _ = recH4.notePressure(stage: 1, pressureBehavior: .unknown, bridgeGeneration: f.bridgeGeneration, sessionStartUptime: f.sessionStartUptime, eventUptime: f.sessionStartUptime + 1.805)
                }
                if case .forceClick(fingers: 2, _, _, _) = recH4.ingest(frame: f).trigger {
                    dwell700Triggered = true
                }
            }
            check(dwell700Triggered, "H4 #3c: 1.8s pre-press dwell at 460 followed by press + 700 squeeze must trigger 2F Force Click")

            // H4 Sign-off #3d: 1.8s dwell at 610 followed by GLDTNoteSecondaryPressOnset + tiny +10 squeeze to 620 (<15) also forwards >=2 samples!
            box.frames.removeAll()
            inject(216.200, [pt(1, 0.45, 0.50, pressure: 305), pt(2, 0.55, 0.50, pressure: 305)]) // 610
            let dwellStartUptime = box.frames.first!.sessionStartUptime
            for step in 1...75 { // 1.80s dwell at 610
                inject(216.200 + Double(step) * 0.024, [pt(1, 0.45, 0.50, pressure: 305), pt(2, 0.55, 0.50, pressure: 305)])
            }
            GLDTNoteSecondaryPressOnset(dwellStartUptime)
            for step in 76...83 { // tiny +10 squeeze to 620 after press onset
                inject(216.200 + Double(step) * 0.024, [pt(1, 0.45, 0.50, pressure: 310), pt(2, 0.55, 0.50, pressure: 310)])
            }
            inject(218.300, [])
            let dwell620 = box.frames.filter { $0.contacts.count == 2 && abs(($0.contacts[0].pressure + $0.contacts[1].pressure) - 620.0) < 0.1 }
            check(dwell620.count >= 2,
                  "H4 #3d: GLDTNoteSecondaryPressOnset after 1.8s dwell at 610 must forward >=2 samples on +10 squeeze to 620 (got \(dwell620.count))")

            // H4 Final #3b: Asymmetric single-finger move (0.35/0.65 -> 0.27/0.65 x10) then symmetric settle (0.31/0.69 x8) must trigger 2F Spread!
            box.frames.removeAll()
            inject(214.400, [pt(1, 0.35, 0.50), pt(2, 0.65, 0.50)])
            for step in 1...10 {
                inject(214.400 + Double(step) * 0.024, [pt(1, 0.27, 0.50), pt(2, 0.65, 0.50)])
            }
            for step in 11...18 {
                inject(214.400 + Double(step) * 0.024, [pt(1, 0.31, 0.50), pt(2, 0.69, 0.50)])
            }
            inject(214.950, [])
            let symmetricSamples = box.frames.filter { $0.contacts.count == 2 && abs($0.contacts[0].x - 0.31) < 0.001 && abs($0.contacts[1].x - 0.69) < 0.001 }
            check(symmetricSamples.count >= 3,
                  "H4 #3b: symmetric settle 0.31/0.69 after asymmetric 0.27/0.65 must forward >=3 samples (got \(symmetricSamples.count))")
            var asymThenSymTriggered = false
            for f in box.frames {
                if recH4.ingest(frame: f).trigger == .spread(fingers: 2) { asymThenSymTriggered = true }
            }
            check(asymThenSymTriggered, "H4 #3b: asymmetric-then-symmetric 2F Spread must trigger cleanly")

            // M6: Unmeasured built-in trackpad family (0x99 != 0x72) must report calibrated secondary force as false!
            GLDTTestDetach()
            check(GLDTTestAttach(captureCallback, rawBox, true, true, 0x99, 150.0, 93.75), "Attach unmeasured built-in family")
            check(!GLDTDeviceSupportsCalibratedSecondaryForce(),
                  "M6: unmeasured built-in Force Touch family must stay native-stage-only")
            GLDTTestDetach()
            check(GLDTTestAttach(captureCallback, rawBox, true, true, 0x72, 150.0, 93.75), "Re-attach calibrated family 0x72")
            check(GLDTDeviceSupportsCalibratedSecondaryForce(),
                  "M6: measured built-in family 0x72 must enable calibrated secondary force")

            // Stationary 3F Pinch plateau at floor 3
            GLDTSetMinimumContactCount(3, true, (1 << 2) | (1 << 3), 0, false)
            box.frames.removeAll()
            inject(215.000, [pt(1, 0.35, 0.35), pt(2, 0.65, 0.35), pt(3, 0.50, 0.72)])
            for step in 1...12 {
                inject(215.000 + Double(step) * 0.024, [pt(1, 0.43, 0.43), pt(2, 0.57, 0.43), pt(3, 0.50, 0.56)])
            }
            inject(215.350, [])
            var pinch3PlateauTriggered = false
            for f in box.frames {
                if recH4.ingest(frame: f).trigger == .pinch(fingers: 3) { pinch3PlateauTriggered = true }
            }
            check(pinch3PlateauTriggered, "H4: stationary 3F Pinch plateau at floor 3 must confirm and trigger")
            GLDTTestDetach()
            print("[TEST-DISCRETE] H1 & H4 C-bridge landing-set & stationary confirmation replays passed.")
        }

        // --- H5 + M6: Secondary Force Click route attribution & unknown/external hardware profile ---
        do {
            let rec = DiscreteGestureRecognizer(
                capabilities: DiscreteGestureCapabilities(twoFingerForceZones: [.any])
            )
            rec.reset(newBridgeGeneration: 950)

            func f2(_ t: TimeInterval, start: TimeInterval, p0: Float, p1: Float, builtInProfile: Bool = true) -> ContactFrameSnapshot {
                ContactFrameSnapshot(
                    bridgeGeneration: 950, timestamp: t, sessionStartUptime: start, hostUptime: t,
                    landingInterval: t - start, rawActiveCount: 2,
                    contacts: [
                        ContactSnapshot(id: 1, state: 4, x: 0.45, y: 0.50, vx: 0, vy: 0, size: 1, pressure: p0),
                        ContactSnapshot(id: 2, state: 4, x: 0.55, y: 0.50, vx: 0, vy: 0, size: 1, pressure: p1),
                    ],
                    deviceSupportsForce: true,
                    secondaryForceProfileSupported: builtInProfile
                )
            }
            func up(_ t: TimeInterval, start: TimeInterval) -> ContactFrameSnapshot {
                ContactFrameSnapshot(bridgeGeneration: 950, timestamp: t, sessionStartUptime: start, hostUptime: t,
                                     landingInterval: t - start, rawActiveCount: 0, contacts: [], deviceSupportsForce: true)
            }

            // 1) Unknown pressure behavior WITHOUT rightDown must NEVER fire hardware-force trigger
            _ = rec.ingest(frame: f2(10.00, start: 10.00, p0: 80, p1: 80))
            _ = rec.notePressure(stage: 1, pressureBehavior: .unknown, bridgeGeneration: 950, sessionStartUptime: 10.00, eventUptime: 10.02)
            check(rec.ingest(frame: f2(10.04, start: 10.00, p0: 300, p1: 300)).trigger == nil, "H5: unknown stage 1 without rightDown (sample 1)")
            check(rec.ingest(frame: f2(10.06, start: 10.00, p0: 325, p1: 325)).trigger == nil,
                  "H5: unknown pressure without rightDown must NEVER synthesize hardware force detent")
            // Native stage 2 still works
            let nativeAfterUnknown = rec.notePressure(stage: 2, pressureBehavior: .unknown, bridgeGeneration: 950, sessionStartUptime: 10.00, eventUptime: 10.08)
            check(nativeAfterUnknown.trigger != nil && nativeAfterUnknown.forceSource == .nativeStage2,
                  "H5: native stage 2 must still work when route was unconfirmed")
            _ = rec.ingest(frame: up(10.12, start: 10.00))

            // 2) Primary stage 1 + unrelated external mouse rightDown must NEVER upgrade to secondary hardware force
            _ = rec.ingest(frame: f2(11.00, start: 11.00, p0: 80, p1: 80))
            _ = rec.notePressure(stage: 1, pressureBehavior: .primary, bridgeGeneration: 950, sessionStartUptime: 11.00, eventUptime: 11.02)
            _ = rec.noteSecondaryDown(bridgeGeneration: 950, sessionStartUptime: 11.00, eventUptime: 11.025)
            check(rec.ingest(frame: f2(11.04, start: 11.00, p0: 320, p1: 320)).trigger == nil, "H5: primary + rightDown sample 1")
            check(rec.ingest(frame: f2(11.06, start: 11.00, p0: 350, p1: 350)).trigger == nil,
                  "H5: external mouse rightDown during primary trackpad press must NEVER synthesize secondary detent")
            // Unrelated mouse rightUp must not close the primary press either, and late native stage 2 still fires
            _ = rec.noteMouseUp(secondary: true, bridgeGeneration: 950, sessionStartUptime: 11.00, eventUptime: 11.07)
            let nativePrimary = rec.notePressure(stage: 2, pressureBehavior: .primary, bridgeGeneration: 950, sessionStartUptime: 11.00, eventUptime: 11.08)
            check(nativePrimary.trigger != nil && nativePrimary.forceSource == .nativeStage2,
                  "H5: native stage 2 after primary press + unrelated mouse right click must still fire natively")
            _ = rec.ingest(frame: up(11.12, start: 11.00))

            // 3) Unrelated mouse rightDown BEFORE primary stage 1 must also stay native-only
            _ = rec.ingest(frame: f2(12.00, start: 12.00, p0: 80, p1: 80))
            _ = rec.noteSecondaryDown(bridgeGeneration: 950, sessionStartUptime: 12.00, eventUptime: 12.015)
            _ = rec.notePressure(stage: 1, pressureBehavior: .primary, bridgeGeneration: 950, sessionStartUptime: 12.00, eventUptime: 12.02)
            _ = rec.ingest(frame: f2(12.04, start: 12.00, p0: 340, p1: 340))
            check(rec.ingest(frame: f2(12.06, start: 12.00, p0: 360, p1: 360)).trigger == nil,
                  "H5: prior unrelated rightDown must not hijack primary stage 1")
            _ = rec.ingest(frame: up(12.10, start: 12.00))

            // 4) Legitimate Order B: stage 1 (.unknown) BEFORE rightDown (within 80ms) -> fires .hardwareForceThreshold
            _ = rec.ingest(frame: f2(13.00, start: 13.00, p0: 80, p1: 80))
            _ = rec.notePressure(stage: 1, pressureBehavior: .unknown, bridgeGeneration: 950, sessionStartUptime: 13.00, eventUptime: 13.020)
            _ = rec.noteSecondaryDown(associatedPressure: true, bridgeGeneration: 950, sessionStartUptime: 13.00, eventUptime: 13.025)
            _ = rec.ingest(frame: f2(13.04, start: 13.00, p0: 300, p1: 300))
            let orderB = rec.ingest(frame: f2(13.06, start: 13.00, p0: 330, p1: 330))
            check(orderB.trigger != nil && orderB.forceSource == .hardwareForceThreshold,
                  "H5: legitimate stage 1 (.unknown) followed by rightDown within 80ms must fire hardware force click")
            _ = rec.ingest(frame: up(13.10, start: 13.00))

            // 4b) H5 Defect #4a: External mouse rightDown (associatedPressure == false) within 80ms of .unknown stage 1 stays native-only!
            _ = rec.ingest(frame: f2(13.20, start: 13.20, p0: 80, p1: 80))
            _ = rec.noteSecondaryDown(associatedPressure: false, bridgeGeneration: 950, sessionStartUptime: 13.20, eventUptime: 13.215)
            _ = rec.notePressure(stage: 1, pressureBehavior: .unknown, bridgeGeneration: 950, sessionStartUptime: 13.20, eventUptime: 13.220)
            _ = rec.ingest(frame: f2(13.24, start: 13.20, p0: 320, p1: 320))
            check(rec.ingest(frame: f2(13.26, start: 13.20, p0: 350, p1: 350)).trigger == nil,
                  "H5: external mouse rightDown (associatedPressure=false) must NEVER confirm secondary trackpad force")
            _ = rec.ingest(frame: up(13.30, start: 13.20))

            // 4c) H5 Defect #4b: Out-of-order late-delivered trackpad rightDown (t=13.525) AFTER stage 1 (.unknown, t=13.530) MUST pair!
            _ = rec.ingest(frame: f2(13.50, start: 13.50, p0: 80, p1: 80))
            _ = rec.notePressure(stage: 1, pressureBehavior: .unknown, bridgeGeneration: 950, sessionStartUptime: 13.50, eventUptime: 13.530)
            _ = rec.noteSecondaryDown(associatedPressure: true, bridgeGeneration: 950, sessionStartUptime: 13.50, eventUptime: 13.525)
            _ = rec.ingest(frame: f2(13.55, start: 13.50, p0: 300, p1: 300))
            let reorderedSec = rec.ingest(frame: f2(13.57, start: 13.50, p0: 330, p1: 330))
            check(reorderedSec.trigger != nil && reorderedSec.forceSource == .hardwareForceThreshold,
                  "H5: late-delivered rightDown (9.025) after stage 1 (.unknown, 9.030) must pair cleanly")
            // Stage 0 release at 13.60 -> Cycle 2 stage 1 at 13.62 -> stale Cycle 1 rightDown (13.59 <= 13.60) must NOT pair!
            _ = rec.notePressure(stage: 0, bridgeGeneration: 950, sessionStartUptime: 13.50, eventUptime: 13.60)
            _ = rec.ingest(frame: f2(13.61, start: 13.50, p0: 80, p1: 80))
            _ = rec.notePressure(stage: 1, pressureBehavior: .unknown, bridgeGeneration: 950, sessionStartUptime: 13.50, eventUptime: 13.62)
            _ = rec.noteSecondaryDown(associatedPressure: true, bridgeGeneration: 950, sessionStartUptime: 13.50, eventUptime: 13.59)
            _ = rec.ingest(frame: f2(13.64, start: 13.50, p0: 320, p1: 320))
            check(rec.ingest(frame: f2(13.66, start: 13.50, p0: 350, p1: 350)).trigger == nil,
                  "H5: stale rightDown from prior completed cycle must never pair with next press cycle")
            _ = rec.ingest(frame: up(13.70, start: 13.50))

            // 4d) H5 Final #4 (Post-release Force Click regression): stage 1 (.unknown, 13.830) -> right-up (13.840) -> delayed rightDown (13.825) -> force 600, 650 MUST produce 0 actions!
            _ = rec.ingest(frame: f2(13.80, start: 13.80, p0: 80, p1: 80))
            _ = rec.notePressure(stage: 1, pressureBehavior: .unknown, bridgeGeneration: 950, sessionStartUptime: 13.80, eventUptime: 13.830)
            _ = rec.noteMouseUp(secondary: true, bridgeGeneration: 950, sessionStartUptime: 13.80, eventUptime: 13.840)
            _ = rec.noteSecondaryDown(associatedPressure: true, bridgeGeneration: 950, sessionStartUptime: 13.80, eventUptime: 13.825)
            check(rec.ingest(frame: f2(13.85, start: 13.80, p0: 300, p1: 300)).trigger == nil,
                  "H5 #4: post-release force sample 1 must never trigger")
            check(rec.ingest(frame: f2(13.87, start: 13.80, p0: 325, p1: 325)).trigger == nil,
                  "H5 #4: delayed rightDown after observed right-up must NEVER authorize post-release Force Click")
            _ = rec.ingest(frame: up(13.90, start: 13.80))

            // 4e) H5 Sign-off #4 (Stale A stage 1 pairing forward with B down):
            // A down (13.915) -> A up (13.940) -> delayed A stage 1 (.unknown, 13.930) -> B down (13.955) -> force 600, 650 MUST produce 0 actions!
            _ = rec.ingest(frame: f2(13.905, start: 13.905, p0: 80, p1: 80))
            _ = rec.noteSecondaryDown(associatedPressure: true, bridgeGeneration: 950, sessionStartUptime: 13.905, eventUptime: 13.915)
            _ = rec.noteMouseUp(secondary: true, bridgeGeneration: 950, sessionStartUptime: 13.905, eventUptime: 13.940)
            _ = rec.notePressure(stage: 1, pressureBehavior: .unknown, bridgeGeneration: 950, sessionStartUptime: 13.905, eventUptime: 13.930)
            _ = rec.noteSecondaryDown(associatedPressure: true, bridgeGeneration: 950, sessionStartUptime: 13.905, eventUptime: 13.955)
            check(rec.ingest(frame: f2(13.960, start: 13.905, p0: 300, p1: 300)).trigger == nil,
                  "H5 #4e: delayed A stage 1 before A up paired with B down (sample 1) must NOT trigger")
            check(rec.ingest(frame: f2(13.970, start: 13.905, p0: 325, p1: 325)).trigger == nil,
                  "H5 #4e: delayed A stage 1 before A up must NEVER pair forward with B down to trigger Force Click")
            // A real B stage 1 (.unknown, 13.975 > 13.940) STILL pairs with B down (13.955 > 13.940) cleanly!
            _ = rec.ingest(frame: f2(13.972, start: 13.905, p0: 80, p1: 80))
            _ = rec.notePressure(stage: 1, pressureBehavior: .unknown, bridgeGeneration: 950, sessionStartUptime: 13.905, eventUptime: 13.975)
            _ = rec.ingest(frame: f2(13.980, start: 13.905, p0: 300, p1: 300))
            let validBForce = rec.ingest(frame: f2(13.990, start: 13.905, p0: 325, p1: 325))
            check(validBForce.trigger != nil && validBForce.forceSource == .hardwareForceThreshold,
                  "H5 #4e: genuine B stage 1 after A up must still pair with B down and fire Force Click")
            _ = rec.ingest(frame: up(13.995, start: 13.905))

            // 5) M6: External / unknown trackpad profile (secondaryForceProfileSupported = false) stays native-stage-only
            _ = rec.ingest(frame: f2(14.00, start: 14.00, p0: 80, p1: 80, builtInProfile: false))
            _ = rec.noteSecondaryDown(bridgeGeneration: 950, sessionStartUptime: 14.00, eventUptime: 14.020)
            _ = rec.notePressure(stage: 1, pressureBehavior: .unknown, bridgeGeneration: 950, sessionStartUptime: 14.00, eventUptime: 14.022)
            _ = rec.ingest(frame: f2(14.04, start: 14.00, p0: 320, p1: 320, builtInProfile: false))
            check(rec.ingest(frame: f2(14.06, start: 14.00, p0: 360, p1: 360, builtInProfile: false)).trigger == nil,
                  "M6: unknown/external trackpad profile must stay native-stage-only")
            let extNative = rec.notePressure(stage: 2, pressureBehavior: .unknown, bridgeGeneration: 950, sessionStartUptime: 14.00, eventUptime: 14.08)
            check(extNative.trigger != nil && extNative.forceSource == .nativeStage2,
                  "M6: external trackpad must still fire on native stage 2")
            _ = rec.ingest(frame: up(14.12, start: 14.00))
            print("[TEST-DISCRETE] H5 & M6 secondary-route attribution & hardware profile boundary passed.")
        }

        // --- M3, M4, M7, L1, L2 recognizer & utility checks ---
        do {
            // M3: pinch-only stage 1 pressure cancels armed 2F & 3F pinch
            let pinchOnlyRec = DiscreteGestureRecognizer(
                capabilities: DiscreteGestureCapabilities(twoFingerPinch: true, threeFingerPinch: true)
            )
            pinchOnlyRec.reset(newBridgeGeneration: 960)
            let snap2 = ContactFrameSnapshot(
                bridgeGeneration: 960, timestamp: 1.0, sessionStartUptime: 1.0, hostUptime: 1.0, landingInterval: 0,
                rawActiveCount: 2, contacts: [
                    ContactSnapshot(id: 1, state: 4, x: 0.35, y: 0.50, vx: 0, vy: 0, size: 1),
                    ContactSnapshot(id: 2, state: 4, x: 0.65, y: 0.50, vx: 0, vy: 0, size: 1),
                ])
            _ = pinchOnlyRec.ingest(frame: snap2)
            _ = pinchOnlyRec.notePressure(stage: 1, pressureBehavior: .primary, bridgeGeneration: 960, sessionStartUptime: 1.0, eventUptime: 1.01)
            for step in 1...4 {
                let f = ContactFrameSnapshot(
                    bridgeGeneration: 960, timestamp: 1.01 + Double(step) * 0.01, sessionStartUptime: 1.0, hostUptime: 1.01 + Double(step) * 0.01,
                    landingInterval: 0.01 + Double(step) * 0.01, rawActiveCount: 2,
                    contacts: [
                        ContactSnapshot(id: 1, state: 4, x: 0.42, y: 0.50, vx: 0, vy: 0, size: 1),
                        ContactSnapshot(id: 2, state: 4, x: 0.58, y: 0.50, vx: 0, vy: 0, size: 1),
                    ])
                check(pinchOnlyRec.ingest(frame: f).trigger == nil, "M3: stage 1 pressure must cancel 2F Pinch in pinch-only mode")
            }
            _ = pinchOnlyRec.ingest(frame: ContactFrameSnapshot(bridgeGeneration: 960, timestamp: 1.1, sessionStartUptime: 1.0, hostUptime: 1.1, landingInterval: 0.1, rawActiveCount: 0, contacts: []))

            // M4: Mixed 2F+3F pinch caps must NOT break staggered 3F Spread on tight initial pair OR 150-180ms pair gap
            let mixedRec = DiscreteGestureRecognizer(
                capabilities: DiscreteGestureCapabilities(twoFingerPinch: true, twoFingerSpread: true, threeFingerPinch: true, threeFingerSpread: true)
            )
            mixedRec.reset(newBridgeGeneration: 961)
            // Case 4a: Tight pair (0.450, 0.451 => r0 = 0.0005 < 0.015) stays near landing as 3rd finger joins at 100ms -> 3F Spread
            _ = mixedRec.ingest(frame: ContactFrameSnapshot(
                bridgeGeneration: 961, timestamp: 20.00, sessionStartUptime: 20.00, hostUptime: 20.00, landingInterval: 0,
                rawActiveCount: 2, contacts: [
                    ContactSnapshot(id: 1, state: 4, x: 0.450, y: 0.50, vx: 0, vy: 0, size: 1),
                    ContactSnapshot(id: 2, state: 4, x: 0.451, y: 0.50, vx: 0, vy: 0, size: 1),
                ]))
            _ = mixedRec.ingest(frame: ContactFrameSnapshot(
                bridgeGeneration: 961, timestamp: 20.10, sessionStartUptime: 20.00, hostUptime: 20.10, landingInterval: 0.10,
                rawActiveCount: 3, contacts: [
                    ContactSnapshot(id: 1, state: 4, x: 0.450, y: 0.50, vx: 0, vy: 0, size: 1),
                    ContactSnapshot(id: 2, state: 4, x: 0.451, y: 0.50, vx: 0, vy: 0, size: 1),
                    ContactSnapshot(id: 3, state: 4, x: 0.580, y: 0.50, vx: 0, vy: 0, size: 1),
                ]))
            var m4TightTriggered = false
            for step in 1...4 {
                let t = 20.10 + Double(step) * 0.02
                let r = mixedRec.ingest(frame: ContactFrameSnapshot(
                    bridgeGeneration: 961, timestamp: t, sessionStartUptime: 20.00, hostUptime: t, landingInterval: t - 20.00,
                    rawActiveCount: 3, contacts: [
                        ContactSnapshot(id: 1, state: 4, x: 0.34, y: 0.50, vx: 0, vy: 0, size: 1),
                        ContactSnapshot(id: 2, state: 4, x: 0.451, y: 0.50, vx: 0, vy: 0, size: 1),
                        ContactSnapshot(id: 3, state: 4, x: 0.70, y: 0.50, vx: 0, vy: 0, size: 1),
                    ]))
                if r.trigger == .spread(fingers: 3) { m4TightTriggered = true }
            }
            check(m4TightTriggered, "M4: tight initial pair with 2F+3F caps must still promote to staggered 3F Spread")
            _ = mixedRec.ingest(frame: ContactFrameSnapshot(bridgeGeneration: 961, timestamp: 20.30, sessionStartUptime: 20.00, hostUptime: 20.30, landingInterval: 0.30, rawActiveCount: 0, contacts: []))

            // Case 4b: First visible pair at 160ms (between 150ms and 180ms), 3rd finger at 170ms -> 3F Spread
            _ = mixedRec.ingest(frame: ContactFrameSnapshot(
                bridgeGeneration: 961, timestamp: 21.16, sessionStartUptime: 21.00, hostUptime: 21.16, landingInterval: 0.16,
                rawActiveCount: 2, contacts: [
                    ContactSnapshot(id: 4, state: 4, x: 0.42, y: 0.50, vx: 0, vy: 0, size: 1),
                    ContactSnapshot(id: 5, state: 4, x: 0.50, y: 0.50, vx: 0, vy: 0, size: 1),
                ]))
            _ = mixedRec.ingest(frame: ContactFrameSnapshot(
                bridgeGeneration: 961, timestamp: 21.17, sessionStartUptime: 21.00, hostUptime: 21.17, landingInterval: 0.17,
                rawActiveCount: 3, contacts: [
                    ContactSnapshot(id: 4, state: 4, x: 0.42, y: 0.50, vx: 0, vy: 0, size: 1),
                    ContactSnapshot(id: 5, state: 4, x: 0.50, y: 0.50, vx: 0, vy: 0, size: 1),
                    ContactSnapshot(id: 6, state: 4, x: 0.58, y: 0.50, vx: 0, vy: 0, size: 1),
                ]))
            var m4GapTriggered = false
            for step in 1...4 {
                let t = 21.17 + Double(step) * 0.02
                let r = mixedRec.ingest(frame: ContactFrameSnapshot(
                    bridgeGeneration: 961, timestamp: t, sessionStartUptime: 21.00, hostUptime: t, landingInterval: t - 21.00,
                    rawActiveCount: 3, contacts: [
                        ContactSnapshot(id: 4, state: 4, x: 0.30, y: 0.50, vx: 0, vy: 0, size: 1),
                        ContactSnapshot(id: 5, state: 4, x: 0.50, y: 0.50, vx: 0, vy: 0, size: 1),
                        ContactSnapshot(id: 6, state: 4, x: 0.70, y: 0.50, vx: 0, vy: 0, size: 1),
                    ]))
                if r.trigger == .spread(fingers: 3) { m4GapTriggered = true }
            }
            check(m4GapTriggered, "M4: pair landing at 160ms with 2F+3F caps must promote to 3F Spread at 170ms")
            _ = mixedRec.ingest(frame: ContactFrameSnapshot(bridgeGeneration: 961, timestamp: 21.40, sessionStartUptime: 21.00, hostUptime: 21.40, landingInterval: 0.40, rawActiveCount: 0, contacts: []))

            // M4 Defect #7: Pair starts at 0.300/0.301, next frame retained IDs jump to 0.450/0.550 as 3rd finger lands at 0.650 -> MUST REJECT!
            _ = mixedRec.ingest(frame: ContactFrameSnapshot(
                bridgeGeneration: 961, timestamp: 22.00, sessionStartUptime: 22.00, hostUptime: 22.00, landingInterval: 0,
                rawActiveCount: 2, contacts: [
                    ContactSnapshot(id: 7, state: 4, x: 0.300, y: 0.50, vx: 0, vy: 0, size: 1),
                    ContactSnapshot(id: 8, state: 4, x: 0.301, y: 0.50, vx: 0, vy: 0, size: 1),
                ]))
            _ = mixedRec.ingest(frame: ContactFrameSnapshot(
                bridgeGeneration: 961, timestamp: 22.02, sessionStartUptime: 22.00, hostUptime: 22.02, landingInterval: 0.02,
                rawActiveCount: 3, contacts: [
                    ContactSnapshot(id: 7, state: 4, x: 0.450, y: 0.50, vx: 0, vy: 0, size: 1),
                    ContactSnapshot(id: 8, state: 4, x: 0.550, y: 0.50, vx: 0, vy: 0, size: 1),
                    ContactSnapshot(id: 9, state: 4, x: 0.650, y: 0.50, vx: 0, vy: 0, size: 1),
                ]))
            for step in 1...4 {
                let t = 22.02 + Double(step) * 0.02
                let r = mixedRec.ingest(frame: ContactFrameSnapshot(
                    bridgeGeneration: 961, timestamp: t, sessionStartUptime: 22.00, hostUptime: t, landingInterval: t - 22.00,
                    rawActiveCount: 3, contacts: [
                        ContactSnapshot(id: 7, state: 4, x: 0.320, y: 0.50, vx: 0, vy: 0, size: 1),
                        ContactSnapshot(id: 8, state: 4, x: 0.550, y: 0.50, vx: 0, vy: 0, size: 1),
                        ContactSnapshot(id: 9, state: 4, x: 0.780, y: 0.50, vx: 0, vy: 0, size: 1),
                    ]))
                check(r.trigger == nil, "M4: pair jumping >0.04 on the 3-finger landing frame itself must NOT promote to 3F Spread")
            }
            _ = mixedRec.ingest(frame: ContactFrameSnapshot(bridgeGeneration: 961, timestamp: 22.20, sessionStartUptime: 22.00, hostUptime: 22.20, landingInterval: 0.20, rawActiveCount: 0, contacts: []))

            // M7: Vertical physical travel parity (dy = 0.048 at vScale = 0.625 => 0.030 physical <= 0.040 promotion guard)
            var m7Cfg = DiscreteGestureConfiguration()
            m7Cfg.verticalScale = 0.625
            let m7Rec = DiscreteGestureRecognizer(
                capabilities: DiscreteGestureCapabilities(twoFingerForceZones: [.any], threeFingerSpread: true),
                configuration: m7Cfg
            )
            m7Rec.reset(newBridgeGeneration: 962)
            _ = m7Rec.ingest(frame: ContactFrameSnapshot(
                bridgeGeneration: 962, timestamp: 30.00, sessionStartUptime: 30.00, hostUptime: 30.00, landingInterval: 0,
                rawActiveCount: 2, contacts: [
                    ContactSnapshot(id: 1, state: 4, x: 0.42, y: 0.50, vx: 0, vy: 0, size: 1),
                    ContactSnapshot(id: 2, state: 4, x: 0.50, y: 0.50, vx: 0, vy: 0, size: 1),
                ]))
            // Shift vertically by 0.048 normalized (0.030 pad-widths) — previously rejected by unscaled 0.04 guard!
            _ = m7Rec.ingest(frame: ContactFrameSnapshot(
                bridgeGeneration: 962, timestamp: 30.02, sessionStartUptime: 30.00, hostUptime: 30.02, landingInterval: 0.02,
                rawActiveCount: 2, contacts: [
                    ContactSnapshot(id: 1, state: 4, x: 0.42, y: 0.548, vx: 0, vy: 0, size: 1),
                    ContactSnapshot(id: 2, state: 4, x: 0.50, y: 0.548, vx: 0, vy: 0, size: 1),
                ]))
            _ = m7Rec.ingest(frame: ContactFrameSnapshot(
                bridgeGeneration: 962, timestamp: 30.04, sessionStartUptime: 30.00, hostUptime: 30.04, landingInterval: 0.04,
                rawActiveCount: 3, contacts: [
                    ContactSnapshot(id: 1, state: 4, x: 0.42, y: 0.548, vx: 0, vy: 0, size: 1),
                    ContactSnapshot(id: 2, state: 4, x: 0.50, y: 0.548, vx: 0, vy: 0, size: 1),
                    ContactSnapshot(id: 3, state: 4, x: 0.58, y: 0.548, vx: 0, vy: 0, size: 1),
                ]))
            var m7VerticalPromoted = false
            for step in 1...4 {
                let t = 30.04 + Double(step) * 0.02
                if m7Rec.ingest(frame: ContactFrameSnapshot(
                    bridgeGeneration: 962, timestamp: t, sessionStartUptime: 30.00, hostUptime: t, landingInterval: t - 30.00,
                    rawActiveCount: 3, contacts: [
                        ContactSnapshot(id: 1, state: 4, x: 0.30, y: 0.548, vx: 0, vy: 0, size: 1),
                        ContactSnapshot(id: 2, state: 4, x: 0.50, y: 0.548, vx: 0, vy: 0, size: 1),
                        ContactSnapshot(id: 3, state: 4, x: 0.70, y: 0.548, vx: 0, vy: 0, size: 1),
                    ])).trigger == .spread(fingers: 3) {
                    m7VerticalPromoted = true
                }
            }
            check(m7VerticalPromoted, "M7: aspect-scaled vertical drift (0.048*0.625=0.030) must admit 2->3 promotion like horizontal 0.030")
            _ = m7Rec.ingest(frame: ContactFrameSnapshot(bridgeGeneration: 962, timestamp: 30.20, sessionStartUptime: 30.00, hostUptime: 30.20, landingInterval: 0.20, rawActiveCount: 0, contacts: []))

            // L1: Duplicate timestamps & collapsed near-zero radius must not advance consecutive stability streak
            let l1Rec = DiscreteGestureRecognizer(capabilities: DiscreteGestureCapabilities(twoFingerPinch: true))
            l1Rec.reset(newBridgeGeneration: 963)
            _ = l1Rec.ingest(frame: ContactFrameSnapshot(
                bridgeGeneration: 963, timestamp: 40.00, sessionStartUptime: 40.00, hostUptime: 40.00, landingInterval: 0,
                rawActiveCount: 2, contacts: [
                    ContactSnapshot(id: 1, state: 4, x: 0.35, y: 0.50, vx: 0, vy: 0, size: 1),
                    ContactSnapshot(id: 2, state: 4, x: 0.65, y: 0.50, vx: 0, vy: 0, size: 1),
                ]))
            // 3 replayed identical timestamps at 40.04 -> only 1 distinct sample -> must NOT trigger
            for _ in 0..<3 {
                let r = l1Rec.ingest(frame: ContactFrameSnapshot(
                    bridgeGeneration: 963, timestamp: 40.04, sessionStartUptime: 40.00, hostUptime: 40.04, landingInterval: 0.04,
                    rawActiveCount: 2, contacts: [
                        ContactSnapshot(id: 1, state: 4, x: 0.42, y: 0.50, vx: 0, vy: 0, size: 1),
                        ContactSnapshot(id: 2, state: 4, x: 0.58, y: 0.50, vx: 0, vy: 0, size: 1),
                    ]))
                check(r.trigger == nil, "L1: duplicate timestamps must never advance pinch stability streak")
            }
            _ = l1Rec.ingest(frame: ContactFrameSnapshot(bridgeGeneration: 963, timestamp: 40.10, sessionStartUptime: 40.00, hostUptime: 40.10, landingInterval: 0.10, rawActiveCount: 0, contacts: []))

            // 2 qualifying samples -> collapsed zero-radius sample -> 1 qualifying sample must NOT trigger
            _ = l1Rec.ingest(frame: ContactFrameSnapshot(
                bridgeGeneration: 963, timestamp: 41.00, sessionStartUptime: 41.00, hostUptime: 41.00, landingInterval: 0,
                rawActiveCount: 2, contacts: [
                    ContactSnapshot(id: 3, state: 4, x: 0.35, y: 0.50, vx: 0, vy: 0, size: 1),
                    ContactSnapshot(id: 4, state: 4, x: 0.65, y: 0.50, vx: 0, vy: 0, size: 1),
                ]))
            _ = l1Rec.ingest(frame: ContactFrameSnapshot(
                bridgeGeneration: 963, timestamp: 41.01, sessionStartUptime: 41.00, hostUptime: 41.01, landingInterval: 0.01,
                rawActiveCount: 2, contacts: [
                    ContactSnapshot(id: 3, state: 4, x: 0.42, y: 0.50, vx: 0, vy: 0, size: 1),
                    ContactSnapshot(id: 4, state: 4, x: 0.58, y: 0.50, vx: 0, vy: 0, size: 1),
                ]))
            _ = l1Rec.ingest(frame: ContactFrameSnapshot(
                bridgeGeneration: 963, timestamp: 41.02, sessionStartUptime: 41.00, hostUptime: 41.02, landingInterval: 0.02,
                rawActiveCount: 2, contacts: [
                    ContactSnapshot(id: 3, state: 4, x: 0.43, y: 0.50, vx: 0, vy: 0, size: 1),
                    ContactSnapshot(id: 4, state: 4, x: 0.57, y: 0.50, vx: 0, vy: 0, size: 1),
                ]))
            // Collapsed radius (r = 0) breaks streak!
            _ = l1Rec.ingest(frame: ContactFrameSnapshot(
                bridgeGeneration: 963, timestamp: 41.03, sessionStartUptime: 41.00, hostUptime: 41.03, landingInterval: 0.03,
                rawActiveCount: 2, contacts: [
                    ContactSnapshot(id: 3, state: 4, x: 0.50, y: 0.50, vx: 0, vy: 0, size: 1),
                    ContactSnapshot(id: 4, state: 4, x: 0.50, y: 0.50, vx: 0, vy: 0, size: 1),
                ]))
            let afterCollapse = l1Rec.ingest(frame: ContactFrameSnapshot(
                bridgeGeneration: 963, timestamp: 41.04, sessionStartUptime: 41.00, hostUptime: 41.04, landingInterval: 0.04,
                rawActiveCount: 2, contacts: [
                    ContactSnapshot(id: 3, state: 4, x: 0.43, y: 0.50, vx: 0, vy: 0, size: 1),
                    ContactSnapshot(id: 4, state: 4, x: 0.57, y: 0.50, vx: 0, vy: 0, size: 1),
                ]))
            check(afterCollapse.trigger == nil, "L1: collapsed near-zero radius frame must reset consecutive stability streak")
            _ = l1Rec.ingest(frame: ContactFrameSnapshot(bridgeGeneration: 963, timestamp: 41.10, sessionStartUptime: 41.00, hostUptime: 41.10, landingInterval: 0.10, rawActiveCount: 0, contacts: []))

            // L2: Hardware-force detent respects master toggle, per-rule .none silence, custom pattern, & 2-pad actuator preference
            let ruleDefault = GestureRule(fingers: 2, direction: .forceClick, zone: .any, action: .spotlight)
            var ruleSilent  = GestureRule(fingers: 2, direction: .forceClick, zone: .any, action: .spotlight)
            ruleSilent.hapticPattern = HapticPattern.none
            var ruleCustom  = GestureRule(fingers: 2, direction: .forceClick, zone: .any, action: .spotlight)
            ruleCustom.hapticPattern = .doubleTap
            check(Haptic.resolveHardwareForceFeedback(for: ruleDefault, masterEnabled: false) == .silent, "L2: master OFF must silence hardware force detent")
            check(Haptic.resolveHardwareForceFeedback(for: ruleSilent, masterEnabled: true) == .silent, "L2: per-rule .none must silence hardware force detent")
            check(Haptic.resolveHardwareForceFeedback(for: ruleDefault, masterEnabled: true) == .forceDetent, "L2: default rule pattern must play force detent")
            check(Haptic.resolveHardwareForceFeedback(for: ruleCustom, masterEnabled: true) == .pattern(.doubleTap), "L2: explicit custom rule pattern must be honored")
            check(HapticEngine.resolveTargetActuatorID(preferredDeviceID: 0x222, availableDeviceIDs: [0x111, 0x222, 0x333]) == 0x222,
                  "L2: two attached pads must strictly target the active input MT device ID")
            check(HapticEngine.resolveTargetActuatorID(preferredDeviceID: 0x222, availableDeviceIDs: [0x111, 0x333]) == nil,
                  "L2: disconnected preferred pad must NOT fall back to another trackpad")
            check(HapticEngine.resolveTargetActuatorID(preferredDeviceID: 0, availableDeviceIDs: [0x111, 0x222]) == nil,
                  "L2: unknown source device with 2+ pads must NOT guess and pulse an arbitrary pad")
            check(HapticEngine.resolveTargetActuatorID(preferredDeviceID: 0, availableDeviceIDs: [0x111]) == 0x111,
                  "L2: single attached pad resolves cleanly when source ID is unavailable")
            print("[TEST-DISCRETE] M3, M4, M7, L1 & L2 hardening regressions passed.")
        }

        // --- Full-Stack C Callback -> TouchTracker -> GestureEngine Replays (H2, H3, M1, M2, M5, M7) ---
        do {
            let engine = GestureEngine.shared
            var actions: [(rule: GestureRule, label: String, fingers: Int)] = []

            func setupEngine(rules: [GestureRule], edgeMarginEnabled: Bool = true, widthMm: Double = 142.67, heightMm: Double = 85.09, continuousDebounce: Double = 0.15, configure: (inout GlideConfig) -> Void = { _ in }) {
                engine.stopOfflineTestSession()
                GLDTTestDetach()
                actions.removeAll()

                var cfg = GlideConfig()
                cfg.gestures = GlideConfig.gestures(from: rules)
                cfg.trackPoint.enabled = false
                cfg.edgeControls.enabled = false
                cfg.surfaceFeel.enabled = false
                cfg.appSwitcher.enabled = false
                cfg.tuning.edgeMarginEnabled = edgeMarginEnabled
                cfg.tuning.edgeMarginLeft = 0.08
                cfg.tuning.edgeMarginRight = 0.08
                cfg.tuning.edgeMarginTop = 0.08
                cfg.tuning.edgeMarginBottom = 0.08
                cfg.tuning.tapHoldDuration = 0.35
                cfg.tuning.continuousDebounce = continuousDebounce
                configure(&cfg)
                Settings.shared.apply(cfg)

                engine.testActionObserver = { rule, label, fingers in
                    actions.append((rule, label, fingers))
                }
                engine.startOfflineTestSession()
                let ctx = UnsafeMutableRawPointer(bitPattern: UInt(TouchTracker.currentBridgeGeneration()))
                check(GLDTTestAttach(glideMTCallback, ctx, true, true, 0x72, widthMm, heightMm),
                      "Full-stack C bridge attach must succeed")
                // Re-sync after attach to mirror production startup order (M7)
                engine.syncDiscreteGestureSettings()
            }

            defer {
                GLDTTestDetach()
                engine.stopOfflineTestSession()
            }

            let spread3 = GestureRule(fingers: 3, direction: .spread, action: .missionControl)
            let pinch3  = GestureRule(fingers: 3, direction: .pinch, action: .showDesktop)
            let swipeUp3 = GestureRule(fingers: 3, direction: .swipeUp, action: .maximizeWindow)
            let hold3 = GestureRule(fingers: 3, direction: .tapHold, action: .spotlight)

            do {
                // Replay the public bridge and action dispatch with a sensor clock independent of main.
                func chordRule(_ n: Int, _ direction: GestureDirection) -> GestureRule {
                    GestureRule(fingers: n, direction: direction, action: .middleClick)
                }
                func ring(_ n: Int, radius: Float = 0.14, angle: Float = 0, dx: Float = 0) -> [GLDTouchPoint] {
                    (0..<n).map { i in
                        let a = angle + 2 * Float.pi * Float(i) / Float(n)
                        return pt(Int32(i + 1), 0.5 + dx + radius * cos(a), 0.5 + radius * sin(a) / 0.60)
                    }
                }
                func sample(_ t: Double, _ points: [GLDTouchPoint]) {
                    inject(t, points)
                    drainMain()
                }
                func tap(_ t: Double, _ count: Int) {
                    sample(t, ring(count))
                    sample(t + 0.08, [])
                }
                var fired: [GestureDirection] { actions.map { $0.rule.direction } }
                engine.testTrackpadZoomEnabled = false
                defer { engine.testTrackpadZoomEnabled = nil }
                // Drawings share the live bridge and rule filters, including the
                // two-contact floor when no singleton rule needs raw input.
                do {
                    StrokeVerification.run(check)
                    func pathRule(_ count: Int, _ code: String) -> GestureRule {
                        var rule = chordRule(count, .polyline)
                        rule.strokeCode = code
                        return rule
                    }
                    var time = 800.0
                    func draw(_ path: [StrokeVerification.XY], _ count: Int, stagger: Bool = false, interval: Double = 0.016,
                              distort: (Int, inout [GLDTouchPoint]) -> Void = { _, _ in }) {
                        let before = actions.count
                        var last: [GLDTouchPoint] = []
                        for (i, point) in path.enumerated() {
                            let y = 0.5 + point.y / 0.60
                            var contacts = [pt(111, 0.5 + point.x - (count == 2 ? 0.065 : 0), y)]
                            if count == 2 {
                                if stagger && i == 0 { sample(time - 0.04, contacts) }
                                contacts.append(pt(112, 0.565 + point.x, y))
                                if !i.isMultiple(of: 2) { contacts.reverse() }
                            }
                            distort(i, &contacts)
                            inject(time, contacts)
                            if i.isMultiple(of: 8) { drainMain() }
                            time += interval
                            last = contacts
                        }
                        drainMain()
                        if stagger { sample(time, [last[0]]); time += 0.032 }
                        check(actions.count == before, "A drawing may only commit after all contacts lift")
                        sample(time, [])
                        time += 0.20
                    }

                    for n in 1...2 {
                        let rules = [chordRule(n, .circleClockwise), chordRule(n, .circleCounterclockwise),
                                     pathRule(n, "DR"), pathRule(n, "DRU"), pathRule(n, "LURDL")]
                        setupEngine(rules: rules)
                        check(GestureRuleResolver.minimumDiscreteRuleFingers(in: rules) == n, "Drawing contact floor")
                        draw(StrokeVerification.circle(-1), n, stagger: n == 2)
                        draw(StrokeVerification.circle(1), n)
                        draw(StrokeVerification.legs("DRU"), n)
                        draw(StrokeVerification.legs("DR"), n)
                        draw(StrokeVerification.legs("LURDL"), n)
                        check(fired == [.circleClockwise, .circleCounterclockwise, .polyline, .polyline, .polyline] &&
                              actions.compactMap { $0.rule.strokeCode } == ["DRU", "DR", "LURDL"],
                              "Drawing direction, exact path or staggered lift failed for (n) fingers: (fired)")
                        draw(StrokeVerification.legs("R"), n)
                        draw(StrokeVerification.legs("DL"), n)
                        draw(StrokeVerification.legs("DRUL"), n)
                        draw(StrokeVerification.circle(1, radius: 0.04), n)
                        draw(StrokeVerification.circle(1, turns: 0.7), n)
                        draw(StrokeVerification.circle(-1, turns: 2), n)
                        draw(StrokeVerification.legs("DR"), n) { i, p in if i == 7 { p[0].identifier = 900 } }
                        draw(StrokeVerification.circle(1), n) { i, p in if i == 18 { p[0].size = 3.2 } }
                        if n == 2 {
                            draw(StrokeVerification.circle(-1), 2) { i, p in if i == 17 { p[0].y += 0.12 } }
                            draw(StrokeVerification.legs("DR"), 2) { i, p in if i == 10 { p.append(pt(113, 0.7, 0.5)) } }
                        }
                        check(fired.count == 5, "Reject line, wrong turn, square, partial/tiny/double loop, ID change, palm, twist or extra finger")
                        var cfg = GlideConfig()
                        cfg.gestures = GlideConfig.gestures(from: rules)
                        let restored = GlideConfigParser.parse(yaml: GlideConfigSerializer.serialize(cfg))?.toRules() ?? []
                        check(restored.map(\.matchSignature) == rules.map(\.matchSignature) &&
                              Set(restored.map(\.matchSignature)).count == 5, "Distinct paths must survive YAML and conflict checks")
                        cfg.gestures[2].direction = "DU"
                        check(!cfg.toRules()[2].isActive, "An invalid path cannot activate a different action")
                    }

                    let mark = StrokeVerification.checkmark()
                    let mirrored = mark.map { StrokeVerification.XY(-$0.x, $0.y) }
                    let variant = mark.map { StrokeVerification.XY($0.x, $0.y * 0.96) }
                    let shifted = mark.enumerated().map { index, point in
                        point * Float(0.80) + StrokeVerification.XY(0.11, 0.04 + 0.002 * sin(Float(index)))
                    }
                    check(RecordedStroke(samples: StrokeVerification.legs("R")) == nil &&
                          RecordedStroke(samples: mark.map { $0 * 0.2 }) == nil, "Reject lines and tiny strokes")
                    for n in 1...2 {
                        // The user saves a new recording while other rules are already
                        // running. Exercise the settings update without restarting the engine.
                        let neighbors = [chordRule(1, .circleCounterclockwise), chordRule(2, .rotateLeft)]
                        setupEngine(rules: neighbors)
                        var draft = GestureRule.newDraft()
                        draft.fingers = n
                        draft.direction = .recorded
                        draft.recordedStroke = RecordedStroke(samples: mark)
                        Settings.shared.rules = neighbors + [draft]
                        draw(mark, n)
                        check(fired.isEmpty, "Recording without an action must not dispatch")
                        draft.action = .middleClick
                        draft.isDraft = false
                        Settings.shared.rules = neighbors + [draft]
                        let informal = StrokeVerification.freehandMark()
                        draw(informal, n, stagger: n == 2, interval: 0.078)
                        draw(informal, n, interval: 0.0035)
                        draw(Array(informal.reversed()), n)
                        draw(StrokeVerification.legs("D"), n)
                        draw(StrokeVerification.legs("DR"), n)
                        draw(informal, n) { i, p in if i == 8 { p[0].size = 3.2 } }
                        check(fired == [.recorded, .recorded] && actions.allSatisfy { $0.rule.id == draft.id },
                              "Live edit, freehand tilt, changed corner, small scale, slow/fast stroke or rejection failed for \(n)F: \(fired)")
                        draft.recordedStroke = RecordedStroke(samples: StrokeVerification.circle(-1))
                        Settings.shared.rules = [draft]
                        draw(StrokeVerification.offsetLoop(-1), n)
                        draw(StrokeVerification.offsetLoop(1), n)
                        check(fired == [.recorded, .recorded, .recorded],
                              "A loop may start elsewhere but must retain its direction")
                        setupEngine(rules: [draft, chordRule(n, .circleClockwise)])
                        draw(StrokeVerification.circle(-1), n, interval: 0.071)
                        check(fired == [.recorded], "A custom time window must not expand a built-in rule")

                        var rule = chordRule(n, .recorded)
                        rule.recordedStroke = RecordedStroke(samples: mark)
                        var similar = rule
                        similar.recordedStroke = RecordedStroke(samples: variant)
                        similar.modifierFilter = .optionHeld
                        var cfg = GlideConfig()
                        cfg.gestures = GlideConfig.gestures(from: [rule])
                        let yaml = GlideConfigSerializer.serialize(cfg)
                        let restored = GlideConfigParser.parse(yaml: yaml)?.toRules().first
                        let json = (try? JSONEncoder().encode(rule)).flatMap { try? JSONDecoder().decode(GestureRule.self, from: $0) }
                        check(rule.isActive && restored?.recordedStroke == rule.recordedStroke &&
                              json?.recordedStroke == rule.recordedStroke, "Custom stroke round trip")
                        cfg.gestures[0].template = "v1_bad"
                        check(!cfg.toRules()[0].isActive, "Malformed recording must stay inactive")
                        setupEngine(rules: [rule, similar])
                        engine.testModifiersOverride = CapturedModifiers([])
                        draw(mark, n, stagger: n == 2)
                        draw(shifted, n)
                        draw(Array(mark.reversed()), n)
                        draw(mirrored, n)
                        draw(StrokeVerification.legs("R"), n)
                        check(fired == [.recorded, .recorded], "Custom stroke direction, scale or modifiers failed for \(n) fingers: \(fired)")
                        similar.modifierFilter = rule.modifierFilter
                        setupEngine(rules: [rule, similar])
                        draw(mark, n)
                        check(fired.isEmpty, "Near-identical recordings must abstain")
                        rule.recordedStroke = RecordedStroke(samples: StrokeVerification.circle(-1))
                        setupEngine(rules: [rule, chordRule(n, .circleClockwise)])
                        draw(StrokeVerification.circle(-1), n) { i, contacts in
                            if n == 2 {
                                for j in contacts.indices {
                                    let offset: Float = contacts[j].identifier == 111 ? 0.045 : -0.045
                                    contacts[j].y += offset * sin(Float(i) * .pi / 42)
                                }
                            }
                        }
                        check(fired == [.circleClockwise], "Built-in circle wins with mild separation drift")
                        var scopedCircle = chordRule(n, .circleClockwise)
                        scopedCircle.modifierFilter = .optionHeld
                        setupEngine(rules: [rule, scopedCircle])
                        engine.testModifiersOverride = CapturedModifiers([])
                        draw(StrokeVerification.circle(-1), n)
                        check(fired == [.recorded], "Filtered circle cannot mask a custom binding")
                    }
                    print("[TEST-DISCRETE] Live custom rules, freehand variation, loop phase, persistence, ambiguity and priority passed.")

                    var filtered = pathRule(1, "DR")
                    filtered.modifierFilter = .optionHeld
                    setupEngine(rules: [filtered, chordRule(2, .circleClockwise), chordRule(2, .pinch),
                                        chordRule(2, .rotateRight), chordRule(1, .circleCounterclockwise)])
                    engine.testModifiersOverride = CapturedModifiers([])
                    draw(StrokeVerification.legs("DR"), 1)
                    check(fired.isEmpty, "Drawing must honor modifier filters")
                    engine.testModifiersOverride = CapturedModifiers(.option)
                    draw(StrokeVerification.legs("DR"), 1)
                    engine.testModifiersOverride = CapturedModifiers([])
                    draw(StrokeVerification.circle(-1), 2, stagger: true)
                    draw(StrokeVerification.circle(1), 1)
                    check(fired == [.polyline, .circleClockwise, .circleCounterclockwise],
                          "Mixed singleton and pair rules must arbitrate with pinch and rotation")
                    print("[TEST-DISCRETE] Drawing direction, polygons, contact floors, staggered lifts, cancellation and rule filters passed.")
                }

                for n in 3...5 {
                    // A double-tap rule for a different count cannot delay this single.
                    setupEngine(rules: [chordRule(n, .tap), chordRule(2, .doubleTap)])
                    tap(20, n)
                    check(fired == [.tap], "Immediate single tap at all-up for \(n) fingers")
                    sample(21, ring(n))
                    sample(21.04, ring(n, dx: 0.09))
                    sample(21.08, ring(n))
                    sample(21.12, [])
                    check(fired == [.tap], "An out-and-back drag must reject a \(n)-finger tap")
                }
                for n in 2...4 {
                    setupEngine(rules: [chordRule(n, .doubleTap)] + (n >= 3 ? [chordRule(n, .tap)] : []))
                    tap(30, n)
                    check(actions.isEmpty, "Matching double tap must wait for a second lift")
                    tap(30.18, n)
                    check(fired == [.doubleTap], "Two \(n)-finger taps must dispatch exactly one double tap")
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.38))
                    check(fired == [.doubleTap], "Paired taps must cancel the single-tap timeout")
                }
                setupEngine(rules: [chordRule(3, .doubleTap), chordRule(3, .tap)])
                tap(40, 3)
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.38))
                check(fired == [.tap], "Unpaired tap must dispatch its original single rule on expiry")
                engine.testTrackpadZoomEnabled = true
                tap(41, 3)
                tap(41.16, 3)
                check(fired == [.tap], "Accessibility zoom must own both three-finger taps")
                engine.testTrackpadZoomEnabled = false

                for n in 2...3 {
                    let anchors = (1..<n).map { pt(Int32($0), 0.46 + Float($0 - 1) * 0.08, 0.5) }
                    setupEngine(rules: [chordRule(n, .tipTapLeft), chordRule(n, .tipTapRight), chordRule(n, .doubleTap)])
                    sample(50, anchors)
                    sample(50.25, anchors + [pt(8, 0.30, 0.52)])
                    sample(50.31, anchors)
                    sample(50.39, anchors + [pt(9, 0.7, 0.48)])
                    sample(50.46, anchors)
                    sample(50.48, [])
                    check(fired == [.tipTapLeft, .tipTapRight], "Repeated \(n)F TipTap must preserve anchors across both sides")
                    sample(51, anchors)
                    sample(51.04, anchors + [pt(8, 0.30, 0.52)])
                    sample(51.10, anchors)
                    sample(51.14, [])
                    check(fired == [.tipTapLeft, .tipTapRight], "Fast staggered landings must not produce TipTap")

                    setupEngine(rules: [chordRule(n, .rotateLeft), chordRule(n, .rotateRight),
                                        chordRule(n, .pinch), chordRule(n, .spread)])
                    for (i, sign) in [Float(1), -1].enumerated() {
                        let t = 60 + Double(i)
                        sample(t, ring(n))
                        sample(t + 0.05, ring(n, angle: sign * 0.45))
                        sample(t + 0.11, ring(n, angle: -sign * 0.60))
                        sample(t + 0.16, [])
                    }
                    check(fired == [.rotateLeft, .rotateRight], "Rigid \(n)F rotation must fire once and ignore rebound")
                    sample(64, ring(n))
                    sample(64.06, ring(n, dx: 0.12))
                    sample(64.11, [])
                    check(actions.count == 2, "Translation alone must not fire rotate or pinch")
                }
                for n in 4...5 {
                    setupEngine(rules: [.pinch, .spread, .tap, .swipeRight, .tapHold, .click].map { chordRule(n, $0) })
                    for (i, radius) in [Float(0.09), 0.20].enumerated() {
                        let t = 70 + Double(i)
                        sample(t, ring(n))
                        for j in 1...5 { sample(t + Double(j) * 0.025, ring(n, radius: radius)) }
                        sample(t + 0.16, ring(n))
                        sample(t + 0.18, [])
                    }
                    check(fired == [.pinch, .spread], "\(n)F radial plateau must commit once over tap/hold/swipe")
                }
                setupEngine(rules: [chordRule(2, .tapHold), chordRule(2, .forceClick)])
                sample(80, ring(2))
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.39))
                sample(80.45, [])
                check(fired == [.tapHold], "Stationary 2F hold must dispatch from its deadline without extra frames")
                sample(81, ring(2))
                sample(81.04, ring(2, dx: 0.07))
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.39))
                sample(81.45, [])
                check(fired == [.tapHold], "Scrolling must cancel 2F hold")
                setupEngine(rules: [chordRule(2, .tapHold)]) {
                    $0.trackPoint.enabled = true
                    $0.trackPoint.activationMode = "two_finger_hold"
                    $0.trackPoint.hapticFeedback = false
                }
                sample(82, ring(2))
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.39))
                sample(82.46, [])
                check(actions.isEmpty, "TrackPoint two-finger activation must reserve the hold")

                setupEngine(rules: [chordRule(3, .tap), chordRule(3, .rotateRight), chordRule(3, .tipTapRight)])
                sample(83, ring(3))
                if let frame = TouchTracker.discreteFrame(at: .greatestFiniteMagnitude)?.frame {
                    engine.applyDiscreteInput(.pressure(stage: 1, behavior: .primary), at: frame.hostUptime, frame: frame)
                } else { check(false, "Missing 3F press sample") }
                sample(83.06, ring(3, angle: -0.46))
                sample(83.12, [])
                sample(84, ring(3))
                sample(84.05, Array(ring(3).prefix(2)))
                sample(84.08, ring(3))
                sample(84.12, [])
                check(actions.isEmpty, "A physical press or lifted-finger rebound must disqualify the chord")
                let anchors = [pt(1, 0.42, 0.5), pt(2, 0.52, 0.5)]
                sample(85, [anchors[0]])
                sample(85.25, anchors)
                sample(85.50, anchors + [pt(3, 0.65, 0.5)])
                sample(85.57, anchors)
                sample(85.60, [])
                check(fired == [.tipTapRight], "Separately settled anchors must support a 3F tip")
                sample(86, anchors)
                sample(86.22, anchors + [pt(3, 0.65, 0.5)])
                sample(86.28, [anchors[0], pt(3, 0.65, 0.5)])
                sample(86.31, [])
                check(fired == [.tipTapRight], "Lifting an anchor instead of the tip must reject the gesture")

                setupEngine(rules: [chordRule(2, .doubleTap), chordRule(4, .doubleTap)])
                tap(87, 2)
                tap(87.15, 4)
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.38))
                tap(88, 4)
                sample(88.15, ring(4, dx: 0.24))
                sample(88.21, [])
                check(actions.isEmpty, "Mixed counts, an expired gap, and distant taps must not form a pair")
                setupEngine(rules: [chordRule(2, .tapHold), chordRule(2, .forceClick)])
                sample(89, ring(2))
                if let frame = TouchTracker.discreteFrame(at: .greatestFiniteMagnitude)?.frame {
                    engine.applyDiscreteInput(.pressure(stage: 2, behavior: .primary), at: frame.hostUptime, frame: frame)
                }
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.39))
                sample(89.45, [])
                check(fired == [.forceClick], "2F Force Click must cancel the pending pair hold")

                // Motion before the forwarding floor, including a stroke split across the handoff.
                for extraRules in [[], [chordRule(2, .tipTapLeft)]] {
                    setupEngine(rules: [chordRule(3, .tap)] + extraRules)
                    let trio = ring(3)
                    sample(90, [pt(1, 0.23, trio[0].y)])
                    sample(90.055, [trio[0]])
                    sample(90.09, trio)
                    sample(90.14, [])
                    var end = trio
                    end[0].x += 0.015
                    sample(91, [pt(1, trio[0].x - 0.015, trio[0].y)])
                    sample(91.04, trio)
                    sample(91.08, end)
                    sample(91.14, [])
                    sample(91.5, [trio[0]])
                    sample(91.53, [pt(1, trio[0].x + 0.013, trio[0].y)])
                    sample(91.56, [trio[0]])
                    sample(91.59, [pt(1, trio[0].x + 0.013, trio[0].y)])
                    sample(91.62, trio)
                    sample(91.68, [])
                    check(actions.isEmpty, "H1: pointer strokes must reject taps at both forwarding floors")
                    tap(92, 3)
                    check(fired == [.tap], "H1: a fresh stationary tap must recover")
                }

                setupEngine(rules: [chordRule(2, .tipTapRight), chordRule(3, .tipTapRight)])
                let a = pt(1, 0.42, 0.5), b = pt(2, 0.59, 0.5), c = pt(3, 0.75, 0.5)
                sample(93, [a])
                sample(93.25, [a, b])
                sample(93.31, [a])
                sample(93.40, [a, b])
                sample(93.42, [a, b, c])
                sample(93.48, [a, b])
                sample(93.51, [])
                check(fired == [.tipTapRight] && actions.first?.fingers == 2,
                      "H2: a newly added tip cannot immediately become a second repeat anchor")

                setupEngine(rules: [chordRule(2, .doubleTap)])
                tap(94, 2)
                tap(94.10, 1)
                tap(94.21, 2)
                check(actions.isEmpty, "H3: a below-floor physical session must break a double tap")
                tap(94.32, 2)
                check(fired == [.doubleTap], "H3: the next consecutive tap must pair with the new first tap")

                var otherAppTap = chordRule(3, .tap)
                otherAppTap.appFilter = "com.example.B"
                for rules in [[hold3], [hold3, otherAppTap]] {
                    setupEngine(rules: rules)
                    engine.testBundleIDOverride = "com.example.A"
                    sample(95, ring(3))
                    sample(95.045, ring(3, dx: 0.022))
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.40))
                    check(fired == [.tapHold], "M1: Hold must keep its own motion tolerance in app A")
                    sample(95.5, [])
                }

                for zoomEnabled in [true, false] {
                    setupEngine(rules: [chordRule(3, .rotateLeft)])
                    engine.testTrackpadZoomEnabled = zoomEnabled
                    tap(96, 3)
                    sample(96.20, ring(3))
                    sample(96.25, ring(3, angle: 0.45))
                    sample(96.30, [])
                    check(fired == (zoomEnabled ? [] : [.rotateLeft]),
                          "M2: Accessibility zoom alone reserves rotation after a three-finger tap")
                }

                for n in 2...3 {
                    setupEngine(rules: [chordRule(n, .rotateLeft)])
                    sample(97, ring(n))
                    sample(97.020, ring(n, angle: 0.45))
                    check(actions.isEmpty, "M3: retain the rotation minimum duration")
                    for tick in 1...9 { sample(97.020 + Double(tick) * 0.015, ring(n, angle: 0.45)) }
                    sample(97.20, [])
                    check(fired == [.rotateLeft], "M3: an early rotation held on a plateau must fire exactly once")
                    sample(98, ring(n))
                    sample(98.020, ring(n, angle: 0.45))
                    sample(98.022, [])
                    check(fired == [.rotateLeft], "M3: lifting early must discard an unconfirmed rotation")
                }

                var commandTap = chordRule(3, .tap)
                commandTap.modifierFilter = .commandHeld
                setupEngine(rules: [commandTap, chordRule(3, .doubleTap)])
                engine.testModifiersOverride = CapturedModifiers(.command)
                tap(99, 3)
                check(actions.isEmpty, "M4: matching double tap must defer the single")
                engine.testModifiersOverride = CapturedModifiers([])
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.40))
                check(fired == [.tap], "M4: releasing Command after lift must preserve the captured single")

                var appTap = commandTap
                appTap.appFilter = "com.example.A"
                setupEngine(rules: [appTap, chordRule(3, .doubleTap)])
                engine.testBundleIDOverride = "com.example.A"
                engine.testModifiersOverride = CapturedModifiers(.command)
                tap(99.5, 3)
                engine.testBundleIDOverride = "com.example.B"
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.40))
                check(actions.isEmpty, "M4: a deferred app-specific action must respect focus changes")

                setupEngine(rules: [chordRule(2, .tipTapRight)])
                sample(100, [pt(1, 0.30, 0.50)])
                for tick in 1...30 {
                    sample(100 + Double(tick) * 0.015, [pt(1, 0.30 + Float(tick) * 0.01, 0.50)])
                }
                let lastPointerFrame = TouchTracker.discreteFrame(at: .greatestFiniteMagnitude)?.frame.timestamp
                check(lastPointerFrame.map { $0 < 100.15 } == true, "M5: rejected TipTap anchor motion must stop at C")
                sample(100.5, [pt(1, 0.60, 0.50), c])
                check(TouchTracker.discreteFrame(at: .greatestFiniteMagnitude)?.frame.rawActiveCount == 2,
                      "M5: suppression must still deliver count boundaries")
                sample(100.6, [])
                sample(101, [a])
                sample(101.25, [a, b])
                sample(101.31, [a])
                sample(101.34, [])
                check(fired == [.tipTapRight], "M5: a fresh anchor after all-up must still work")

                var keyboardPinch = chordRule(4, .pinch)
                keyboardPinch.isKeyboardBinding = true
                keyboardPinch.triggerShortcut = KeyboardShortcut(keyCode: 35, command: true)
                var config = GlideConfig()
                config.gestures = GlideConfig.gestures(from: [keyboardPinch])
                let hotkeys = GlideConfigParser.parse(yaml: GlideConfigSerializer.serialize(config))?.toRules() ?? []
                var switcher = AppSwitcherSettings()
                switcher.enabled = false
                check(hotkeys.count == 1 && hotkeys[0].isActive && hotkeys[0].isKeyboardBinding &&
                      hotkeys[0].direction == .pinch && hotkeys[0].fingers == 4,
                      "M6: fixture must import a registerable keyboard-only pinch rule")
                check(SystemGestureManager.currentConflicts(rules: hotkeys, appSwitcher: switcher,
                                                            nativeEnabled: { _ in true }).isEmpty,
                      "M6: keyboard-only bindings cannot disable native trackpad gestures")
                let conflicts = SystemGestureManager.currentConflicts(rules: [chordRule(4, .pinch)], appSwitcher: switcher,
                                                                     nativeEnabled: { _ in true })
                check(conflicts.map(\.id) == [SystemGestureManager.launchpadPinch.key],
                      "M6: an actual four-finger pinch must still report its conflict")

                let newBindings = (2...5).flatMap { n in
                    GestureDirection.supportedDirections(forFingers: n).filter { direction in
                        !GestureRuleResolver.discreteGestureCapabilities(in: [chordRule(n, direction)]).chords.isEmpty
                    }.map { chordRule(n, $0) }
                }
                var export = GlideConfig()
                export.gestures = GlideConfig.gestures(from: newBindings)
                let restored = GlideConfigParser.parse(yaml: GlideConfigSerializer.serialize(export))?.toRules() ?? []
                check(newBindings.count == 19 && restored.count == newBindings.count && newBindings.allSatisfy { binding in
                    restored.contains { $0.isActive && $0.matchSignature == binding.matchSignature && $0.action == .middleClick }
                }, "All common gesture/count combinations and Middle Click must round-trip through YAML")
                check(GestureRuleResolver.discreteGestureCapabilities(in: Settings.defaultRules).chords.isEmpty,
                      "Common gestures must be opt-in")
                let point = CGPoint(x: 134, y: 237)
                let events = ActionExecutor.middleClickEvents(at: point)
                check(events.map(\.type) == [.otherMouseDown, .otherMouseUp] && events.allSatisfy {
                    $0.location == point && $0.getIntegerValueField(.mouseEventButtonNumber) == 2
                }, "Middle Click must construct a matched button-2 down/up at the Quartz pointer location")
                print("[TEST-DISCRETE] Common gesture bridge replays, arbitration, YAML and Middle Click passed.")
            }

            // Observe frames on the Swift side of the production C callback, even
            // when the finished recognizer no longer enqueues its delivery on main.
            func latestFrame() -> ContactFrameSnapshot? {
                TouchTracker.discreteFrame(at: .greatestFiniteMagnitude)?.frame
            }
            let cornerClick = GestureRule(fingers: 1, direction: .click, zone: .topLeft, action: .spotlight)
            let center = pt(1, 0.5, 0.5)
            let partner = pt(2, 0.6, 0.5)
            setupEngine(rules: [cornerClick])
            inject(200, [center])
            drainMain()
            inject(200.01, [pt(1, 0.51, 0.5)])
            let lastMotion = latestFrame()?.timestamp
            check(lastMotion != nil, "Center landing must reach the discrete recognizer")
            for tick in 1...120 {
                inject(200.01 + Double(tick) / 200, [pt(1, 0.51 + Float(tick) / 1000, 0.5)])
            }
            check(latestFrame()?.timestamp == lastMotion, "Rejected cursor motion must stop at the C bridge")
            inject(200.8, [pt(1, 0.01, 0.5)])
            check(TouchTracker.glideActiveTouches == 0, "Moving into the legacy margin must update the filtered count")
            inject(200.81, [center])
            check(TouchTracker.glideActiveTouches == 1, "Moving out of the legacy margin must restore the filtered contact")
            inject(201, [pt(4, 0.4, 0.5)])
            check(latestFrame()?.contacts.first?.id == 4, "Same-count replacement must cross a quiet bridge")
            inject(201.001, [pt(4, 0.4, 0.5), partner])
            check(latestFrame()?.rawActiveCount == 2, "1→2 landing must bypass interval and suppression")
            inject(201.002, [pt(4, 0.4, 0.5), partner, center])
            check(latestFrame()?.rawActiveCount == 3, "2→3 landing must bypass interval and suppression")
            inject(201.003, [])
            drainMain()
            check(latestFrame() == nil, "Quiet sessions must still close at all-up")

            // The same physical finger can click twice. Movement between presses
            // must still update the HID correlation frame for the second click.
            inject(202, [pt(1, 0.03, 0.97)])
            drainMain()
            for cycle in 0..<2 {
                let sampleTime = 202.01 + Double(cycle) * 0.03
                inject(sampleTime, [pt(1, 0.031 + Float(cycle) * 0.001, 0.97)])
                drainMain()
                guard let f = latestFrame() else { check(false, "Missing repeat press sample"); return }
                check(f.timestamp == sampleTime, "Re-armed press must keep receiving moved frames")
                engine.applyDiscreteInput(.pressure(stage: 1, behavior: .primary), at: f.hostUptime, frame: f)
                engine.applyDiscreteInput(.pressure(stage: 0, behavior: .primary), at: f.hostUptime + 0.0001, frame: f)
            }
            check(actions.map { $0.rule.direction } == [.click, .click], "Both presses must fire without an intervening lift")
            inject(202.2, [])
            drainMain()

            setupEngine(rules: [cornerClick]) {
                $0.trackPoint.enabled = true
                $0.trackPoint.activationMode = "two_finger_hold"
                $0.trackPoint.hapticFeedback = false
            }
            inject(203, [center])
            drainMain()
            inject(203.01, [pt(1, 0.501, 0.5)])
            inject(203.02, [pt(1, 0.502, 0.5)])
            check(latestFrame()?.timestamp == 203.01, "TrackPoint waiting for two fingers may idle on the first")
            inject(203.021, [center, partner])
            drainMain()
            inject(203.03, [pt(1, 0.501, 0.5), partner])
            inject(203.04, [pt(1, 0.502, 0.5), partner])
            check(latestFrame()?.timestamp == 203.04 && TrackPointController.shared.isClaimingSession,
                  "Joining TrackPoint contact must restore continuous pair motion")
            inject(203.041, [partner])
            check(latestFrame()?.rawActiveCount == 1, "2→1 TrackPoint lift must bypass the motion gate")
            inject(203.05, [])
            drainMain()

            setupEngine(rules: [cornerClick]) { $0.edgeControls.enabled = true }
            inject(204, [center])
            drainMain()
            inject(204.01, [pt(1, 0.51, 0.5)])
            inject(204.02, [pt(1, 0.52, 0.5)])
            check(latestFrame()?.timestamp == 204.01, "Disqualified off-edge contact may idle")
            inject(204.021, [pt(5, 0.02, 0.5)])
            drainMain()
            inject(204.03, [pt(5, 0.02, 0.501)])
            inject(204.04, [pt(5, 0.02, 0.502)])
            check(latestFrame()?.timestamp == 204.04 && EdgeControlsController.shared.activeEdge == .left,
                  "Replacement edge contact must revive the stream and retain edge ownership")
            inject(204.05, [])
            drainMain()

            setupEngine(rules: [cornerClick])
            inject(205, [center])
            drainMain()
            inject(205.01, [pt(1, 0.501, 0.5)])
            inject(205.02, [pt(1, 0.502, 0.5)])
            check(latestFrame()?.timestamp == 205.01, "Surface Feel test must start with a quiet contact")
            TouchTracker.updateSurfaceFeelCache(SurfaceFeelSnapshot(enabled: true, intensity: 0))
            inject(205.03, [pt(1, 0.503, 0.5)])
            inject(205.04, [pt(1, 0.504, 0.5)])
            check(latestFrame()?.timestamp == 205.04, "Enabling Surface Feel must immediately resume motion")
            inject(205.05, [])
            drainMain()
            print("[TEST-DISCRETE] Sparse motion suppression, boundaries, repeat presses and consumer wakeup passed.")

            // M7: Measured aspect ratio from GLDTGetSurfaceDimensions (85.09 / 142.67 = 0.5964 != 0.625)
            setupEngine(rules: [spread3, pinch3, swipeUp3, hold3], edgeMarginEnabled: true, widthMm: 142.67, heightMm: 85.09)
            check(abs(engine.testCurrentVerticalScale - Float(85.09 / 142.67)) < 0.001,
                  "M7: engine must pick up measured trackpad aspect ratio after bridge start (got \(engine.testCurrentVerticalScale))")

            // H2 (Forward): 3F Spread fires -> 1 finger crosses bottom edge margin (filtered 3->2->3, raw stays 3) -> swipe up -> EXACTLY 1 action!
            inject(300.000, [pt(1, 0.42, 0.50), pt(2, 0.50, 0.50), pt(3, 0.58, 0.50)])
            drainMain()
            inject(300.025, [pt(1, 0.34, 0.50), pt(2, 0.50, 0.50), pt(3, 0.66, 0.50)])
            drainMain()
            inject(300.050, [pt(1, 0.32, 0.50), pt(2, 0.50, 0.50), pt(3, 0.68, 0.50)])
            drainMain()
            inject(300.075, [pt(1, 0.30, 0.50), pt(2, 0.50, 0.50), pt(3, 0.70, 0.50)])
            drainMain()
            check(actions.count == 1 && actions[0].rule.direction == .spread,
                  "H2: 3F Spread must fire cleanly before edge excursion (got \(actions.count))")
            check(engine.testHasDiscreteThreeFingerClaim, "H2: 3F Spread must latch physical session ownership")
            // Move finger 3 into bottom edge margin (y = 0.02 < 0.08 => filtered count drops 3 -> 2 while raw stays 3!)
            inject(300.100, [pt(1, 0.30, 0.50), pt(2, 0.50, 0.50), pt(3, 0.70, 0.02)])
            drainMain()
            check(engine.testHasDiscreteThreeFingerClaim,
                  "H2: filtered 3->2 edge margin excursion must NOT clear physical session ownership")
            // Bring finger 3 back inside (filtered 2 -> 3) and perform a strong coherent upward swipe!
            for step in 0...6 {
                let y = Float(0.30) + Float(step) * 0.03
                inject(300.130 + Double(step) * 0.025, [
                    pt(1, 0.30, y, vx: 0, vy: 1.0),
                    pt(2, 0.50, y, vx: 0, vy: 1.0),
                    pt(3, 0.70, y, vx: 0, vy: 1.0),
                ])
                drainMain()
            }
            check(actions.count == 1, "H2: filtered 3->2->3 edge excursion must NOT allow a second action in the same physical touch (got \(actions.count))")
            check(!engine.testIsHoldArmed, "H2: claimed 3F session must not arm Hold after edge re-entry")
            // True raw all-up releases ownership
            inject(300.350, [])
            drainMain()
            check(!engine.testHasDiscreteThreeFingerClaim, "H2: raw all-up must release physical session latch")

            // H2 (Reverse): 3F Swipe Up fires -> filtered 3->2->3 edge excursion -> radial spread + another swipe -> EXACTLY 1 action!
            actions.removeAll()
            for step in 0...7 {
                let y = Float(0.30) + Float(step) * 0.025
                inject(302.000 + Double(step) * 0.025, [
                    pt(10, 0.40, y, vx: 0, vy: 1.0),
                    pt(11, 0.50, y, vx: 0, vy: 1.0),
                    pt(12, 0.60, y, vx: 0, vy: 1.0),
                ])
                drainMain()
            }
            check(actions.count == 1 && actions[0].rule.direction == .swipeUp,
                  "H2 reverse: initial 3F Swipe Up must fire (got \(actions.count))")
            // Edge excursion 3 -> 2 -> 3 while raw stays 3
            inject(302.220, [pt(10, 0.40, 0.50), pt(11, 0.50, 0.50), pt(12, 0.60, 0.02)])
            drainMain()
            inject(302.250, [pt(10, 0.40, 0.30), pt(11, 0.50, 0.30), pt(12, 0.60, 0.30)])
            drainMain()
            // Try spreading and swiping again in same physical touch
            for step in 1...5 {
                let y = Float(0.30) + Float(step) * 0.03
                inject(302.275 + Double(step) * 0.025, [
                    pt(10, 0.28, y, vx: 0, vy: 1.0),
                    pt(11, 0.50, y, vx: 0, vy: 1.0),
                    pt(12, 0.72, y, vx: 0, vy: 1.0),
                ])
                drainMain()
            }
            check(actions.count == 1, "H2 reverse: filtered 3->2->3 after legacy swipe must NOT fire a second action (got \(actions.count))")
            inject(302.500, [])
            drainMain()

            // H3: Blocked main-queue A/B/C delivery + adjacent Session 2 must produce identical winner as unblocked replay!
            actions.removeAll()
            // Queue ALL frames of Session 1 (pinch confirms at B, then a slight translation at C) AND Session 2 WITHOUT draining main!
            inject(305.000, [pt(20, 0.35, 0.35), pt(21, 0.65, 0.35), pt(22, 0.50, 0.72)])
            inject(305.025, [pt(20, 0.42, 0.42), pt(21, 0.58, 0.42), pt(22, 0.50, 0.58)])
            inject(305.050, [pt(20, 0.43, 0.43), pt(21, 0.57, 0.43), pt(22, 0.50, 0.56)])
            // Frame B confirms 3F Pinch; Frame C adds coherent upward translation that must NEVER overtake B!
            inject(305.075, [pt(20, 0.44, 0.44), pt(21, 0.56, 0.44), pt(22, 0.50, 0.55)])
            inject(305.100, [pt(20, 0.44, 0.52, vx: 0, vy: 2.0), pt(21, 0.56, 0.52, vx: 0, vy: 2.0), pt(22, 0.50, 0.63, vx: 0, vy: 2.0)])
            inject(305.125, [])
            // Adjacent Session 2 (3F Spread) queued in the same backlog!
            inject(305.200, [pt(23, 0.42, 0.50), pt(24, 0.50, 0.50), pt(25, 0.58, 0.50)])
            inject(305.225, [pt(23, 0.34, 0.50), pt(24, 0.50, 0.50), pt(25, 0.66, 0.50)])
            inject(305.250, [pt(23, 0.32, 0.50), pt(24, 0.50, 0.50), pt(25, 0.68, 0.50)])
            inject(305.275, [pt(23, 0.30, 0.50), pt(24, 0.50, 0.50), pt(25, 0.70, 0.50)])
            inject(305.300, [])
            drainMain()
            check(actions.count == 2 && actions[0].rule.direction == .pinch && actions[1].rule.direction == .spread,
                  "H3: blocked-main A/B/C backlog + adjacent Session 2 must preserve strict acquisition order (got \(actions.map(\.rule.direction.rawValue)))")

            // M2: Tiny 0.0032 landing drift (entering provisional .lockedSwipe) followed by clear 3F Spread must fire Spread!
            actions.removeAll()
            inject(310.000, [pt(30, 0.4200, 0.50, vx: 0.06, vy: 0), pt(31, 0.5000, 0.50, vx: 0.06, vy: 0), pt(32, 0.5800, 0.50, vx: 0.06, vy: 0)])
            drainMain()
            inject(310.025, [pt(30, 0.4216, 0.50, vx: 0.06, vy: 0), pt(31, 0.5016, 0.50, vx: 0.06, vy: 0), pt(32, 0.5816, 0.50, vx: 0.06, vy: 0)])
            drainMain()
            inject(310.050, [pt(30, 0.4232, 0.50, vx: 0.06, vy: 0), pt(31, 0.5032, 0.50, vx: 0.06, vy: 0), pt(32, 0.5832, 0.50, vx: 0.06, vy: 0)])
            drainMain()
            // Now fingers open radially!
            inject(310.075, [pt(30, 0.3432, 0.50), pt(31, 0.5032, 0.50), pt(32, 0.6632, 0.50)])
            drainMain()
            inject(310.100, [pt(30, 0.3232, 0.50), pt(31, 0.5032, 0.50), pt(32, 0.6832, 0.50)])
            drainMain()
            inject(310.125, [pt(30, 0.3032, 0.50), pt(31, 0.5032, 0.50), pt(32, 0.7032, 0.50)])
            drainMain()
            inject(310.160, [])
            drainMain()
            check(actions.count == 1 && actions[0].rule.direction == .spread,
                  "M2: tiny 0.0032 landing drift before clear radial Spread must NOT permanently lock Swipe (got \(actions.map(\.rule.direction.rawValue)))")

            // M5: Slow symmetric 3F spread cancels armed 3F Hold (centroid fixed!) AND never re-arms on subsequent stationary frames!
            actions.removeAll()
            inject(315.000, [pt(40, 0.42, 0.50), pt(41, 0.50, 0.50), pt(42, 0.58, 0.50)])
            drainMain()
            check(engine.testIsHoldArmed, "M5: stationary 3F landing should initially arm 3F Hold")
            // Move outer fingers symmetrically by 0.025 (centroid stays exactly 0.50, 0.50!)
            inject(315.025, [pt(40, 0.395, 0.50), pt(41, 0.50, 0.50), pt(42, 0.605, 0.50)])
            drainMain()
            check(!engine.testIsHoldArmed, "M5: symmetric radial spread change must cancel armed 3F Hold even when centroid is fixed")
            // Hold stationary after radial motion -> Hold MUST STAY DISQUALIFIED (Defect #5a: never re-arm!)
            inject(315.050, [pt(40, 0.395, 0.50), pt(41, 0.50, 0.50), pt(42, 0.605, 0.50)])
            drainMain()
            check(!engine.testIsHoldArmed, "M5: subsequent stationary frame after radial motion must NOT re-arm 3F Hold")
            inject(315.075, [pt(40, 0.34, 0.50), pt(41, 0.50, 0.50), pt(42, 0.66, 0.50)])
            drainMain()
            inject(315.100, [pt(40, 0.32, 0.50), pt(41, 0.50, 0.50), pt(42, 0.68, 0.50)])
            drainMain()
            inject(315.125, [pt(40, 0.30, 0.50), pt(41, 0.50, 0.50), pt(42, 0.70, 0.50)])
            drainMain()
            inject(315.150, [])
            drainMain()
            check(actions.count == 1 && actions[0].rule.direction == .spread, "M5: symmetric 3F Spread must fire")
            engine.testTrackpadZoomEnabled = true
            // Immediate retouch after completed symmetric 3F Spread must NOT be classified as system zoom drag!
            inject(315.180, [pt(43, 0.42, 0.50), pt(44, 0.50, 0.50), pt(45, 0.58, 0.50)])
            drainMain()
            check(!engine.testIsSystemZoomSession,
                  "M5: completed short symmetric 3F Spread must NOT turn the next retouch into a system zoom session")
            inject(315.220, [])
            drainMain()

            // M5 Defect #5b: Moving 1 finger across bottom edge margin and back (3->2->3 filtered, raw stays 3) must NEVER invent a zoom retouch!
            setupEngine(rules: [spread3, pinch3, swipeUp3, hold3], edgeMarginEnabled: true)
            inject(317.000, [pt(46, 0.42, 0.50), pt(47, 0.50, 0.50), pt(48, 0.58, 0.50)])
            drainMain()
            check(!engine.testIsSystemZoomSession, "M5: fresh 3F landing must not start in system zoom session")
            inject(317.040, [pt(46, 0.42, 0.50), pt(47, 0.50, 0.50), pt(48, 0.58, 0.02)]) // edge dip -> filtered 2, raw 3
            drainMain()
            inject(317.080, [pt(46, 0.42, 0.50), pt(47, 0.50, 0.50), pt(48, 0.58, 0.50)]) // back inside -> filtered 3, SAME session
            drainMain()
            check(!engine.testIsSystemZoomSession,
                  "M5: filtered 3->2->3 edge excursion with same 3 physical contacts must NEVER invent a system zoom retouch")
            inject(317.120, [])
            drainMain()

            // M5/H3 Defect #5c: Queued 450ms all-up gap during a real blocked main-thread stall must use acquisition uptime (NOT drain wall clock)!
            setupEngine(rules: [spread3, pinch3, swipeUp3, hold3], edgeMarginEnabled: true)
            // Session 1: brief motionless 3F tap queued while main is blocked
            inject(318.000, [pt(49, 0.42, 0.50), pt(50, 0.50, 0.50), pt(51, 0.58, 0.50)])
            inject(318.050, [])
            // Real 450ms main-thread stall (> 400ms doubleTapWindow) before Session 2 arrives!
            Thread.sleep(forTimeInterval: 0.45)
            // Session 2: queued onto the SAME undrained main queue, then both sessions drain in <1ms of wall clock!
            inject(318.500, [pt(52, 0.42, 0.50), pt(53, 0.50, 0.50), pt(54, 0.58, 0.50)])
            inject(318.525, [pt(52, 0.34, 0.50), pt(53, 0.50, 0.50), pt(54, 0.66, 0.50)])
            inject(318.550, [pt(52, 0.32, 0.50), pt(53, 0.50, 0.50), pt(54, 0.68, 0.50)])
            inject(318.575, [pt(52, 0.30, 0.50), pt(53, 0.50, 0.50), pt(54, 0.70, 0.50)])
            inject(318.610, [])
            drainMain()
            check(actions.count == 1 && actions[0].rule.direction == .spread,
                  "H3/M5: queued 450ms all-up gap must NOT be misclassified as zoom retouch during main stall (got \(actions.count))")

            // True brief motionless 3F tap followed by immediate retouch -> IS system zoom session and blocks Glide 3F Spread!
            actions.removeAll()
            inject(320.000, [pt(50, 0.42, 0.50), pt(51, 0.50, 0.50), pt(52, 0.58, 0.50)])
            drainMain()
            inject(320.050, [])
            drainMain()
            // Immediate retouch + radial spread during native zoom drag
            inject(320.120, [pt(53, 0.42, 0.50), pt(54, 0.50, 0.50), pt(55, 0.58, 0.50)])
            drainMain()
            check(engine.testIsSystemZoomSession, "M5: true brief motionless 3F tap + retouch must enter system zoom session")
            inject(320.145, [pt(53, 0.34, 0.50), pt(54, 0.50, 0.50), pt(55, 0.66, 0.50)])
            drainMain()
            inject(320.170, [pt(53, 0.32, 0.50), pt(54, 0.50, 0.50), pt(55, 0.68, 0.50)])
            drainMain()
            inject(320.195, [pt(53, 0.30, 0.50), pt(54, 0.50, 0.50), pt(55, 0.70, 0.50)])
            drainMain()
            inject(320.230, [])
            drainMain()
            check(actions.isEmpty, "M5: reserved system zoom session must block Glide 3F Spread")

            // M5 Final #5: Genuine brief staggered 3->2->0 tap lift (~37ms) + retouch (~50ms) MUST still reserve system zoom!
            setupEngine(rules: [spread3, pinch3, swipeUp3, hold3], edgeMarginEnabled: true)
            inject(322.000, [pt(56, 0.42, 0.50), pt(57, 0.50, 0.50), pt(58, 0.58, 0.50)])
            drainMain()
            inject(322.020, [pt(56, 0.42, 0.50), pt(57, 0.50, 0.50)]) // staggered 3 -> 2 lift
            drainMain()
            inject(322.037, []) // complete 2 -> 0 all-up
            drainMain()
            inject(322.087, [pt(59, 0.42, 0.50), pt(60, 0.50, 0.50), pt(61, 0.58, 0.50)])
            drainMain()
            check(engine.testIsSystemZoomSession,
                  "M5 #5: brief monotonic staggered 3->2->0 lift followed by retouch must reserve system zoom")
            inject(322.120, [])
            drainMain()
            // Rebound 3->2->3->0 without lifting all fingers must NOT reserve system zoom!
            setupEngine(rules: [spread3, pinch3, swipeUp3, hold3], edgeMarginEnabled: true)
            inject(323.000, [pt(62, 0.42, 0.50), pt(63, 0.50, 0.50), pt(64, 0.58, 0.50)])
            drainMain()
            inject(323.015, [pt(62, 0.42, 0.50), pt(63, 0.50, 0.50)]) // drop to 2
            drainMain()
            inject(323.030, [pt(62, 0.42, 0.50), pt(63, 0.50, 0.50), pt(65, 0.58, 0.50)]) // rebound to 3
            drainMain()
            inject(323.045, [])
            drainMain()
            inject(323.090, [pt(66, 0.42, 0.50), pt(67, 0.50, 0.50), pt(68, 0.58, 0.50)])
            drainMain()
            check(!engine.testIsSystemZoomSession,
                  "M5 #5: 3->2->3 rebound without full lift must NOT reserve system zoom")
            inject(323.120, [])
            drainMain()

            // M5 Sign-off #5: Legacy-only mode (NO discrete rules -> discrete_enabled=false, floor=3):
            // brief staggered 3->2->0 tap over 37ms + retouch 50ms later MUST deliver final all-up and reserve system zoom!
            setupEngine(rules: [swipeUp3], edgeMarginEnabled: true)
            inject(324.000, [pt(69, 0.42, 0.50), pt(70, 0.50, 0.50), pt(71, 0.58, 0.50)])
            drainMain()
            inject(324.020, [pt(69, 0.42, 0.50), pt(70, 0.50, 0.50)]) // staggered 3 -> 2 peel
            drainMain()
            inject(324.037, []) // 2 -> 0 all-up MUST reach Swift even in legacy-only floor-3 mode!
            drainMain()
            inject(324.087, [pt(72, 0.42, 0.50), pt(73, 0.50, 0.50), pt(74, 0.58, 0.50)])
            drainMain()
            check(engine.testIsSystemZoomSession,
                  "M5 Sign-off #5: legacy-only floor-3 staggered 3->2->0 tap + retouch must deliver final all-up and reserve system zoom")
            inject(324.120, [])
            drainMain()

            engine.testTrackpadZoomEnabled = nil

            // M1: App-filtered & modifier-filtered 3F Pinch in App B must NOT consume/block 3F Swipe in App A!
            let appBPinch = GestureRule(fingers: 3, direction: .pinch, action: .showDesktop,
                                        appFilter: "com.example.AppB", modifierFilter: .commandHeld)
            setupEngine(rules: [appBPinch, swipeUp3], edgeMarginEnabled: false)
            // In App A with no modifiers: pinch motion produces 0 pinch actions and does NOT claim session;
            // subsequent swipe up in App A fires normally!
            engine.testBundleIDOverride = "com.example.AppA"
            engine.testModifiersOverride = CapturedModifiers([])
            inject(330.000, [pt(60, 0.35, 0.35), pt(61, 0.65, 0.35), pt(62, 0.50, 0.72)])
            drainMain()
            inject(330.025, [pt(60, 0.42, 0.42), pt(61, 0.58, 0.42), pt(62, 0.50, 0.58)])
            drainMain()
            inject(330.050, [pt(60, 0.43, 0.43), pt(61, 0.57, 0.43), pt(62, 0.50, 0.56)])
            drainMain()
            inject(330.075, [pt(60, 0.44, 0.44), pt(61, 0.56, 0.44), pt(62, 0.50, 0.55)])
            drainMain()
            check(actions.isEmpty && !engine.testHasDiscreteThreeFingerClaim,
                  "M1: App B pinch rule must neither fire nor claim session in App A")
            let liveFrame = TouchTracker.discreteFrame(at: ProcessInfo.processInfo.systemUptime)?.frame
            check(engine.allowsLegacyPress(for: liveFrame),
                  "M1: declined context-filtered pinch must NOT arm legacy-click veto")
            inject(330.120, [])
            drainMain()
            // Valid 3F Swipe Up in App A succeeds!
            for step in 0...7 {
                let y = Float(0.30) + Float(step) * 0.025
                inject(331.000 + Double(step) * 0.025, [
                    pt(63, 0.40, y, vx: 0, vy: 1.0),
                    pt(64, 0.50, y, vx: 0, vy: 1.0),
                    pt(65, 0.60, y, vx: 0, vy: 1.0),
                ])
                drainMain()
            }
            inject(331.250, [])
            drainMain()
            check(actions.count == 1 && actions[0].rule.direction == .swipeUp,
                  "M1: 3F Swipe Up in App A must succeed with App B pinch configured")

            // In App B without Command modifier -> declined; WITH Command modifier -> fires Pinch!
            actions.removeAll()
            engine.testBundleIDOverride = "com.example.AppB"
            engine.testModifiersOverride = CapturedModifiers([])
            inject(332.000, [pt(66, 0.35, 0.35), pt(67, 0.65, 0.35), pt(68, 0.50, 0.72)])
            inject(332.025, [pt(66, 0.42, 0.42), pt(67, 0.58, 0.42), pt(68, 0.50, 0.58)])
            inject(332.050, [pt(66, 0.43, 0.43), pt(67, 0.57, 0.43), pt(68, 0.50, 0.56)])
            inject(332.075, [pt(66, 0.44, 0.44), pt(67, 0.56, 0.44), pt(68, 0.50, 0.55)])
            inject(332.110, [])
            drainMain()
            check(actions.isEmpty, "M1: missing Command modifier in App B must decline 3F Pinch without claiming")

            engine.testModifiersOverride = CapturedModifiers(.command)
            inject(333.000, [pt(69, 0.35, 0.35), pt(70, 0.65, 0.35), pt(71, 0.50, 0.72)])
            inject(333.025, [pt(69, 0.42, 0.42), pt(70, 0.58, 0.42), pt(71, 0.50, 0.58)])
            inject(333.050, [pt(69, 0.43, 0.43), pt(70, 0.57, 0.43), pt(71, 0.50, 0.56)])
            inject(333.075, [pt(69, 0.44, 0.44), pt(70, 0.56, 0.44), pt(71, 0.50, 0.55)])
            inject(333.110, [])
            drainMain()
            check(actions.count == 1 && actions[0].rule.direction == .pinch,
                  "M1: matching App B + Command modifier must commit and fire 3F Pinch")

            // Defect #1 (Continuous Swipe & App Switcher): legacy winner MUST keep receiving updates and release!
            var contRule = GestureRule(fingers: 3, direction: .swipeUpDown, action: .volumeUp)
            contRule.continuous = true
            contRule.continuousPositiveAction = .volumeUp
            contRule.continuousNegativeAction = .volumeDown
            contRule.continuousEndAction = .spotlight
            setupEngine(rules: [contRule, spread3], edgeMarginEnabled: false, continuousDebounce: 0)
            var contUpdates: [GestureAction] = []
            engine.testContinuousActionObserver = { action in contUpdates.append(action) }
            // Drive 3F upward continuous swipe: begin -> multiple step updates -> lift end action
            for step in 0...14 {
                let y = Float(0.20) + Float(step) * 0.03
                inject(340.000 + Double(step) * 0.08, [
                    pt(80, 0.40, y, vx: 0, vy: 1.0),
                    pt(81, 0.50, y, vx: 0, vy: 1.0),
                    pt(82, 0.60, y, vx: 0, vy: 1.0),
                ])
                drainMain()
            }
            check(engine.currentPhaseName == "Continuous",
                  "Defect #1: continuous 3F swipe must remain in .continuousSwipe across subsequent frames (got \(engine.currentPhaseName))")
            check(!contUpdates.isEmpty, "Defect #1: continuous 3F swipe must emit step updates while held")
            inject(341.500, [])
            drainMain()
            check(contUpdates.last == .spotlight,
                  "Defect #1: continuous 3F swipe must fire continuousEndAction on lift (got \(contUpdates.map(\.rawValue)))")

            // App Switcher phase retention across subsequent frames until lift
            inject(342.000, [pt(83, 0.40, 0.50), pt(84, 0.50, 0.50), pt(85, 0.60, 0.50)])
            drainMain()
            engine.testSetSwitchingAppsPhase(fingerCount: 3)
            inject(342.030, [pt(83, 0.41, 0.50), pt(84, 0.51, 0.50), pt(85, 0.61, 0.50)])
            drainMain()
            check(engine.currentPhaseName == "App Switcher",
                  "Defect #1: active App Switcher must NEVER be overwritten to .fired on subsequent frames (got \(engine.currentPhaseName))")
            inject(342.060, [])
            drainMain()

            // Defect #2: Deferred 3F Click from session A flushing AFTER session B lands must NOT claim/cancel session B!
            let click3 = GestureRule(fingers: 3, direction: .click, action: .spotlight)
            let force3 = GestureRule(fingers: 3, direction: .forceClick, zone: .any, action: .lockScreen)
            setupEngine(rules: [click3, force3, spread3], edgeMarginEnabled: false)
            // Session A lands & queues deferred 3F Click
            inject(345.000, [pt(90, 0.42, 0.50), pt(91, 0.50, 0.50), pt(92, 0.58, 0.50)])
            drainMain()
            engine.processClick(fingerCount: 3)
            // Session A lifts, Session B lands BEFORE A's async mouse-up flushes!
            inject(345.040, [])
            drainMain()
            inject(345.100, [pt(93, 0.42, 0.50), pt(94, 0.50, 0.50), pt(95, 0.58, 0.50)])
            drainMain()
            // Late mouse-up flushes Session A's pending Click
            engine.flushPendingClick()
            check(actions.count == 1 && actions[0].rule.direction == .click, "Defect #2: Session A deferred Click must fire")
            check(!engine.testHasLegacyThreeFingerClaim,
                  "Defect #2: Session A's late deferred Click must NEVER claim Session B")
            // Session B completes 3F Spread cleanly!
            inject(345.125, [pt(93, 0.34, 0.50), pt(94, 0.50, 0.50), pt(95, 0.66, 0.50)])
            drainMain()
            inject(345.150, [pt(93, 0.32, 0.50), pt(94, 0.50, 0.50), pt(95, 0.68, 0.50)])
            drainMain()
            inject(345.175, [pt(93, 0.30, 0.50), pt(94, 0.50, 0.50), pt(95, 0.70, 0.50)])
            drainMain()
            inject(345.200, [])
            drainMain()
            check(actions.count == 2 && actions[1].rule.direction == .spread,
                  "Defect #2: Session B's 3F Spread must still succeed after Session A's late Click flush")

            // Defect #2b: Session A pending Click + Session B ALSO pending Click -> A's late release flushes ONLY A, then B's Force Click succeeds!
            setupEngine(rules: [click3, force3, spread3], edgeMarginEnabled: false)
            inject(346.000, [pt(96, 0.42, 0.50), pt(97, 0.50, 0.50), pt(98, 0.58, 0.50)])
            drainMain()
            engine.processClick(fingerCount: 3, downUptime: 346.010)
            inject(346.040, [])
            drainMain()
            // Session B lands AND also presses down (queues its own pending Click!) before A's mouse-up arrives
            inject(346.100, [pt(99, 0.42, 0.50), pt(100, 0.50, 0.50), pt(101, 0.58, 0.50)])
            drainMain()
            engine.processClick(fingerCount: 3, downUptime: 346.120)
            // Session A's late mouse-up (timestamped 346.050 < B's down 346.120) arrives!
            engine.flushPendingClick(at: 346.050)
            check(actions.count == 1 && actions[0].rule.direction == .click,
                  "Defect #2b: Session A's late release must fire A's Click")
            check(!engine.testHasLegacyThreeFingerClaim,
                  "Defect #2b: Session A's late release must NOT claim Session B or flush B's Click")
            // The hardware callback can repeat A's release with a later receipt time.
            engine.processClickRelease(at: 346.125, sessionBridgeGeneration: TouchTracker.currentBridgeGeneration(),
                                       sessionStartUptime: 346.000)
            check(actions.count == 1 && engine.isClickPending,
                  "A keyed duplicate release must not consume the next physical press")
            // Session B escalates to Force Click -> MUST fire Force Click!
            engine.processForceClick(fingerCount: 3)
            check(actions.count == 2 && actions[1].rule.direction == .forceClick,
                  "Defect #2b: Session B's Force Click must succeed after A's late Click flush (got \(actions.map(\.rule.direction.rawValue)))")
            inject(346.200, [])
            drainMain()

            // Sign-off #2c (Legacy-only delayed stage-2 Force Click attribution):
            // ONLY legacy rules enabled (discrete_enabled = false, so discreteFrame == nil!):
            // Session A queues pending Click -> A lifts -> Session B lands & queues pending Click ->
            // Delayed Session A stage-2 arrives -> fires A Force Click, supersedes A Click, NEVER claims B ->
            // A's late mouse-up fires NOTHING -> B's Force Click still succeeds!
            setupEngine(rules: [click3, force3, swipeUp3], edgeMarginEnabled: false)
            inject(347.000, [pt(102, 0.42, 0.50), pt(103, 0.50, 0.50), pt(104, 0.58, 0.50)])
            drainMain()
            let nowA = ProcessInfo.processInfo.systemUptime
            let legacyKeyA = TouchTracker.physicalSessionKey(at: nowA)
            check(legacyKeyA != nil, "Sign-off #2c: TouchTracker.physicalSessionKey must track sessions even in legacy-only mode")
            engine.processClick(fingerCount: 3, downUptime: nowA,
                                sessionBridgeGeneration: legacyKeyA?.bridgeGeneration,
                                sessionStartUptime: legacyKeyA?.sessionStartUptime)
            let forceUptimeA = nowA + 0.005
            inject(347.040, [])
            drainMain()
            Thread.sleep(forTimeInterval: 0.015)
            inject(347.100, [pt(105, 0.42, 0.50), pt(106, 0.50, 0.50), pt(107, 0.58, 0.50)])
            drainMain()
            let nowB = ProcessInfo.processInfo.systemUptime
            let legacyKeyB = TouchTracker.physicalSessionKey(at: nowB)
            check(legacyKeyB != nil && legacyKeyB?.sessionStartUptime != legacyKeyA?.sessionStartUptime,
                  "Sign-off #2c: Session B must resolve a distinct physical session key in legacy-only mode")
            engine.processClick(fingerCount: 3, downUptime: nowB,
                                sessionBridgeGeneration: legacyKeyB?.bridgeGeneration,
                                sessionStartUptime: legacyKeyB?.sessionStartUptime)
            // Delayed Session A stage 2 arrives (even without explicit key, matched by eventUptime, AND with explicit key!)
            engine.processForceClick(fingerCount: 3, eventUptime: forceUptimeA,
                                     sessionBridgeGeneration: legacyKeyA?.bridgeGeneration,
                                     sessionStartUptime: legacyKeyA?.sessionStartUptime)
            check(actions.count == 1 && actions[0].rule.direction == .forceClick,
                  "Sign-off #2c: delayed Session A stage 2 must fire A's Force Click")
            check(!engine.testHasLegacyThreeFingerClaim,
                  "Sign-off #2c: delayed Session A stage 2 must NEVER claim Session B")
            // Session A's late release must NOT also fire Click (A's pending click was superseded by A's Force Click!)
            engine.flushPendingClick(at: forceUptimeA + 0.003,
                                     sessionBridgeGeneration: legacyKeyA?.bridgeGeneration,
                                     sessionStartUptime: legacyKeyA?.sessionStartUptime)
            check(actions.count == 1,
                  "Sign-off #2c: A's release after A's delayed stage 2 must NOT also fire Click (got \(actions.map(\.rule.direction.rawValue)))")
            engine.processClickRelease(at: nowB + 0.002, sessionBridgeGeneration: legacyKeyA?.bridgeGeneration,
                                       sessionStartUptime: legacyKeyA?.sessionStartUptime)
            check(actions.count == 1 && engine.isClickPending,
                  "A late duplicate release for A must not consume B's keyed click")
            // Session B escalates to Force Click -> MUST succeed!
            engine.processForceClick(fingerCount: 3, eventUptime: nowB + 0.005,
                                     sessionBridgeGeneration: legacyKeyB?.bridgeGeneration,
                                     sessionStartUptime: legacyKeyB?.sessionStartUptime)
            check(actions.count == 2 && actions[1].rule.direction == .forceClick,
                  "Sign-off #2c: Session B's Force Click must succeed cleanly (got \(actions.map(\.rule.direction.rawValue)))")
            inject(347.200, [])
            drainMain()

            // Sign-off #2d: Force-only legacy rule (no pending Click) — delayed A stage 2 with A's key/context fires A without claiming B!
            setupEngine(rules: [force3, spread3], edgeMarginEnabled: false)
            inject(348.000, [pt(108, 0.42, 0.50), pt(109, 0.50, 0.50), pt(110, 0.58, 0.50)])
            drainMain()
            let earlyStage2Uptime = ProcessInfo.processInfo.systemUptime
            let earlyCtxA = TouchTracker.physicalSessionContext(at: earlyStage2Uptime)
            inject(348.030, [])
            drainMain()
            Thread.sleep(forTimeInterval: 0.015)
            inject(348.100, [pt(111, 0.42, 0.50), pt(112, 0.50, 0.50), pt(113, 0.58, 0.50)])
            drainMain()
            engine.processForceClick(fingerCount: 3, eventUptime: earlyStage2Uptime,
                                     sessionBridgeGeneration: earlyCtxA?.bridgeGeneration,
                                     sessionStartUptime: earlyCtxA?.sessionStartUptime,
                                     cx: earlyCtxA?.cx, cy: earlyCtxA?.cy)
            check(actions.count == 1 && actions[0].rule.direction == .forceClick, "Sign-off #2d: delayed stage 2 fires A")
            check(!engine.testHasLegacyThreeFingerClaim,
                  "Sign-off #2d: delayed stage 2 older than Session B start must NEVER claim Session B")
            inject(348.200, [])
            drainMain()

            // Sign-off #2e (Different corner bindings — Bottom-Left A vs Top-Right B, A's delayed stage 2 BEFORE A's release):
            // Legacy-only mode: A in Bottom-Left, B in Top-Right -> A's delayed stage 2 MUST fire Bottom-Left (NOT Top-Right!),
            // A's late release fires NOTHING, and B's stage 2 still fires Top-Right!
            let force3BL = GestureRule(fingers: 3, direction: .forceClick, zone: .bottomLeft, action: .lockScreen)
            let force3TR = GestureRule(fingers: 3, direction: .forceClick, zone: .topRight, action: .missionControl)
            setupEngine(rules: [click3, force3BL, force3TR], edgeMarginEnabled: false)
            inject(348.400, [pt(114, 0.05, 0.05), pt(115, 0.07, 0.06), pt(116, 0.09, 0.07)]) // Bottom-Left centroid ~(0.07, 0.06)
            drainMain()
            let tA_bl = ProcessInfo.processInfo.systemUptime
            let ctxA_bl = TouchTracker.physicalSessionContext(at: tA_bl)
            check(ctxA_bl?.cx != nil && (ctxA_bl?.cx ?? 0.5) < 0.15 && (ctxA_bl?.cy ?? 0.5) < 0.15,
                  "Sign-off #2e: TouchTracker must capture Session A Bottom-Left centroid")
            engine.processClick(fingerCount: 3, downUptime: tA_bl,
                                sessionBridgeGeneration: ctxA_bl?.bridgeGeneration,
                                sessionStartUptime: ctxA_bl?.sessionStartUptime,
                                cx: ctxA_bl?.cx, cy: ctxA_bl?.cy)
            inject(348.440, [])
            drainMain()
            Thread.sleep(forTimeInterval: 0.015)
            inject(348.500, [pt(117, 0.91, 0.91), pt(118, 0.93, 0.93), pt(119, 0.95, 0.95)]) // Top-Right centroid ~(0.93, 0.93)
            drainMain()
            let tB_tr = ProcessInfo.processInfo.systemUptime
            let ctxB_tr = TouchTracker.physicalSessionContext(at: tB_tr)
            engine.processClick(fingerCount: 3, downUptime: tB_tr,
                                sessionBridgeGeneration: ctxB_tr?.bridgeGeneration,
                                sessionStartUptime: ctxB_tr?.sessionStartUptime,
                                cx: ctxB_tr?.cx, cy: ctxB_tr?.cy)
            // Delayed stage 2 from A (even WITHOUT passing cx/cy explicitly — must still resolve A's BL centroid, NEVER B's TR!)
            engine.processForceClick(fingerCount: 3, eventUptime: tA_bl + 0.004,
                                     sessionBridgeGeneration: ctxA_bl?.bridgeGeneration,
                                     sessionStartUptime: ctxA_bl?.sessionStartUptime)
            check(actions.count == 1 && actions[0].rule.zone == .bottomLeft && actions[0].rule.action == .lockScreen,
                  "Sign-off #2e: A's delayed stage 2 must execute Bottom-Left binding, NEVER B's Top-Right (got \(actions.map { "\($0.rule.zone.rawValue):\($0.rule.action.rawValue)" }))")
            check(!engine.testHasLegacyThreeFingerClaim, "Sign-off #2e: A's delayed stage 2 must leave B unclaimed")
            // A's late release must NOT also fire Click
            engine.flushPendingClick(at: tA_bl + 0.008,
                                     sessionBridgeGeneration: ctxA_bl?.bridgeGeneration,
                                     sessionStartUptime: ctxA_bl?.sessionStartUptime)
            check(actions.count == 1, "Sign-off #2e: A's late release after Force Click must emit 0 additional actions")
            // B's stage 2 fires Top-Right!
            engine.processForceClick(fingerCount: 3, eventUptime: tB_tr + 0.004,
                                     sessionBridgeGeneration: ctxB_tr?.bridgeGeneration,
                                     sessionStartUptime: ctxB_tr?.sessionStartUptime,
                                     cx: ctxB_tr?.cx, cy: ctxB_tr?.cy)
            check(actions.count == 2 && actions[1].rule.zone == .topRight && actions[1].rule.action == .missionControl,
                  "Sign-off #2e: B's stage 2 must still execute Top-Right binding")
            inject(348.600, [])
            drainMain()

            // Sign-off #2f (Reverse order — A's release processed FIRST, then A's delayed stage 2 arrives):
            // Must dispatch ONLY ONE action for A (Click), NEVER Click + Force Click, while B still fires Top-Right Force Click!
            setupEngine(rules: [click3, force3BL, force3TR], edgeMarginEnabled: false)
            inject(348.700, [pt(120, 0.05, 0.05), pt(121, 0.07, 0.06), pt(122, 0.09, 0.07)]) // Bottom-Left A
            drainMain()
            let tA_rev = ProcessInfo.processInfo.systemUptime
            let ctxA_rev = TouchTracker.physicalSessionContext(at: tA_rev)
            engine.processClick(fingerCount: 3, downUptime: tA_rev,
                                sessionBridgeGeneration: ctxA_rev?.bridgeGeneration,
                                sessionStartUptime: ctxA_rev?.sessionStartUptime,
                                cx: ctxA_rev?.cx, cy: ctxA_rev?.cy)
            inject(348.740, [])
            drainMain()
            Thread.sleep(forTimeInterval: 0.015)
            inject(348.800, [pt(123, 0.91, 0.91), pt(124, 0.93, 0.93), pt(125, 0.95, 0.95)]) // Top-Right B
            drainMain()
            let tB_rev = ProcessInfo.processInfo.systemUptime
            let ctxB_rev = TouchTracker.physicalSessionContext(at: tB_rev)
            engine.processClick(fingerCount: 3, downUptime: tB_rev,
                                sessionBridgeGeneration: ctxB_rev?.bridgeGeneration,
                                sessionStartUptime: ctxB_rev?.sessionStartUptime,
                                cx: ctxB_rev?.cx, cy: ctxB_rev?.cy)
            // A's release flushes FIRST
            engine.flushPendingClick(at: tA_rev + 0.008,
                                     sessionBridgeGeneration: ctxA_rev?.bridgeGeneration,
                                     sessionStartUptime: ctxA_rev?.sessionStartUptime)
            check(actions.count == 1 && actions[0].rule.direction == .click,
                  "Sign-off #2f: A's release first must fire A's Click")
            // Now A's delayed stage 2 arrives AFTER A's release -> MUST be rejected (zero second action)!
            engine.processForceClick(fingerCount: 3, eventUptime: tA_rev + 0.004,
                                     sessionBridgeGeneration: ctxA_rev?.bridgeGeneration,
                                     sessionStartUptime: ctxA_rev?.sessionStartUptime,
                                     cx: ctxA_rev?.cx, cy: ctxA_rev?.cy)
            check(actions.count == 1,
                  "Sign-off #2f: A's delayed stage 2 after A's release must NEVER dispatch a second action (got \(actions.map { "\($0.rule.direction.rawValue):\($0.rule.zone.rawValue)" }))")
            check(!engine.testHasLegacyThreeFingerClaim, "Sign-off #2f: A's completed cycle must leave B unclaimed")
            // Session B's stage 2 still fires Top-Right cleanly!
            engine.processForceClick(fingerCount: 3, eventUptime: tB_rev + 0.004,
                                     sessionBridgeGeneration: ctxB_rev?.bridgeGeneration,
                                     sessionStartUptime: ctxB_rev?.sessionStartUptime,
                                     cx: ctxB_rev?.cx, cy: ctxB_rev?.cy)
            check(actions.count == 2 && actions[1].rule.zone == .topRight && actions[1].rule.action == .missionControl,
                  "Sign-off #2f: B's stage 2 must still fire Top-Right cleanly")
            inject(348.900, [])
            drainMain()

            // Sign-off #2g (Center A with NO Force Click match vs Bottom-Left B):
            // A in Center (no corner Force Click rule), B in Bottom-Left (has force3BL): A's delayed stage 2 must NOT match B's corner!
            setupEngine(rules: [click3, force3BL], edgeMarginEnabled: false)
            inject(349.000, [pt(126, 0.42, 0.50), pt(127, 0.50, 0.50), pt(128, 0.58, 0.50)]) // Center A
            drainMain()
            let tA_ctr = ProcessInfo.processInfo.systemUptime
            let ctxA_ctr = TouchTracker.physicalSessionContext(at: tA_ctr)
            engine.processClick(fingerCount: 3, downUptime: tA_ctr,
                                sessionBridgeGeneration: ctxA_ctr?.bridgeGeneration,
                                sessionStartUptime: ctxA_ctr?.sessionStartUptime,
                                cx: ctxA_ctr?.cx, cy: ctxA_ctr?.cy)
            inject(349.040, [])
            drainMain()
            Thread.sleep(forTimeInterval: 0.015)
            inject(349.100, [pt(129, 0.05, 0.05), pt(130, 0.07, 0.06), pt(131, 0.09, 0.07)]) // Bottom-Left B
            drainMain()
            let tB_bl = ProcessInfo.processInfo.systemUptime
            let ctxB_bl = TouchTracker.physicalSessionContext(at: tB_bl)
            engine.processClick(fingerCount: 3, downUptime: tB_bl,
                                sessionBridgeGeneration: ctxB_bl?.bridgeGeneration,
                                sessionStartUptime: ctxB_bl?.sessionStartUptime,
                                cx: ctxB_bl?.cx, cy: ctxB_bl?.cy)
            // Center A's delayed stage 2 must match NO Force Click rule (must NOT borrow B's Bottom-Left centroid!)
            engine.processForceClick(fingerCount: 3, eventUptime: tA_ctr + 0.004,
                                     sessionBridgeGeneration: ctxA_ctr?.bridgeGeneration,
                                     sessionStartUptime: ctxA_ctr?.sessionStartUptime)
            check(actions.isEmpty, "Sign-off #2g: Center A delayed stage 2 must NOT fire B's Bottom-Left Force Click")
            engine.flushPendingClick(at: tA_ctr + 0.008,
                                     sessionBridgeGeneration: ctxA_ctr?.bridgeGeneration,
                                     sessionStartUptime: ctxA_ctr?.sessionStartUptime)
            check(actions.count == 1 && actions[0].rule.direction == .click,
                  "Sign-off #2g: Center A late release must still flush A's normal Click")
            engine.processForceClick(fingerCount: 3, eventUptime: tB_bl + 0.004,
                                     sessionBridgeGeneration: ctxB_bl?.bridgeGeneration,
                                     sessionStartUptime: ctxB_bl?.sessionStartUptime)
            check(actions.count == 2 && actions[1].rule.zone == .bottomLeft,
                  "Sign-off #2g: Bottom-Left B stage 2 must still fire Bottom-Left Force Click")
            inject(349.200, [])
            drainMain()

            // Sign-off #2h (Production GestureInputManager.dispatchLegacyStage2 per-session dedup at 100ms spacing!):
            // Verifies ALL THREE replays directly through GestureInputManager's pressure observer path:
            // (1) duplicate observer for A is deduped, AND
            // (2) Session B stage 2 arriving only 100ms (< 400ms!) after A's delayed stage 2 STILL fires B's corner Force Click!
            do {
                // 2h-1: Bottom-Left A vs Top-Right B, A stage 2 first (plus duplicate observer), then B stage 2 at +100ms
                setupEngine(rules: [click3, force3BL, force3TR], edgeMarginEnabled: false)
                inject(349.300, [pt(132, 0.05, 0.05), pt(133, 0.07, 0.06), pt(134, 0.09, 0.07)]) // BL A
                drainMain()
                let tA1 = ProcessInfo.processInfo.systemUptime
                let ctxA1 = TouchTracker.physicalSessionContext(at: tA1)
                engine.processClick(fingerCount: 3, downUptime: tA1,
                                    sessionBridgeGeneration: ctxA1?.bridgeGeneration,
                                    sessionStartUptime: ctxA1?.sessionStartUptime,
                                    cx: ctxA1?.cx, cy: ctxA1?.cy)
                inject(349.340, [])
                drainMain()
                Thread.sleep(forTimeInterval: 0.015)
                inject(349.400, [pt(135, 0.91, 0.91), pt(136, 0.93, 0.93), pt(137, 0.95, 0.95)]) // TR B
                drainMain()
                let tB1 = ProcessInfo.processInfo.systemUptime
                let ctxB1 = TouchTracker.physicalSessionContext(at: tB1)
                engine.processClick(fingerCount: 3, downUptime: tB1,
                                    sessionBridgeGeneration: ctxB1?.bridgeGeneration,
                                    sessionStartUptime: ctxB1?.sessionStartUptime,
                                    cx: ctxB1?.cx, cy: ctxB1?.cy)
                // Deliver A's delayed stage 2 twice (simulating suppression tap + AppKit global monitor)
                let receiptA = tB1 + 0.010
                engine.inputManager.dispatchLegacyStage2(uptime: tA1 + 0.002, receipt: receiptA)
                engine.inputManager.dispatchLegacyStage2(uptime: tA1 + 0.002, receipt: receiptA + 0.001)
                drainMain()
                check(actions.count == 1 && actions[0].rule.zone == .bottomLeft,
                      "Sign-off #2h-1: duplicate A stage-2 observers must fire Bottom-Left exactly once")
                engine.flushPendingClick(at: tA1 + 0.006,
                                         sessionBridgeGeneration: ctxA1?.bridgeGeneration,
                                         sessionStartUptime: ctxA1?.sessionStartUptime)
                check(actions.count == 1, "Sign-off #2h-1: A's release after stage 2 must emit nothing")
                // Deliver B's stage 2 only 100ms after A's receipt (< 400ms old global cooldown!)
                engine.inputManager.dispatchLegacyStage2(uptime: tB1 + 0.004, receipt: receiptA + 0.100)
                drainMain()
                check(actions.count == 2 && actions[1].rule.zone == .topRight && actions[1].rule.action == .missionControl,
                      "Sign-off #2h-1: B's stage 2 at +100ms MUST dispatch Top-Right Force Click (got \(actions.map { "\($0.rule.direction.rawValue):\($0.rule.zone.rawValue)" }))")
                engine.inputManager.dispatchLegacyStage2(uptime: tB1 + 0.650, receipt: receiptA + 0.750)
                drainMain()
                check(actions.count == 2, "Held Force Click must not repeat past the old cooldown")
                inject(349.500, [])
                drainMain()

                // 2h-2: Same corners, A's release FIRST, then A's delayed stage 2, then B's stage 2 at +100ms
                setupEngine(rules: [click3, force3BL, force3TR], edgeMarginEnabled: false)
                inject(349.550, [pt(138, 0.05, 0.05), pt(139, 0.07, 0.06), pt(140, 0.09, 0.07)]) // BL A
                drainMain()
                let tA2 = ProcessInfo.processInfo.systemUptime
                let ctxA2 = TouchTracker.physicalSessionContext(at: tA2)
                engine.processClick(fingerCount: 3, downUptime: tA2,
                                    sessionBridgeGeneration: ctxA2?.bridgeGeneration,
                                    sessionStartUptime: ctxA2?.sessionStartUptime,
                                    cx: ctxA2?.cx, cy: ctxA2?.cy)
                inject(349.590, [])
                drainMain()
                Thread.sleep(forTimeInterval: 0.015)
                inject(349.650, [pt(141, 0.91, 0.91), pt(142, 0.93, 0.93), pt(143, 0.95, 0.95)]) // TR B
                drainMain()
                let tB2 = ProcessInfo.processInfo.systemUptime
                let ctxB2 = TouchTracker.physicalSessionContext(at: tB2)
                engine.processClick(fingerCount: 3, downUptime: tB2,
                                    sessionBridgeGeneration: ctxB2?.bridgeGeneration,
                                    sessionStartUptime: ctxB2?.sessionStartUptime,
                                    cx: ctxB2?.cx, cy: ctxB2?.cy)
                engine.flushPendingClick(at: tA2 + 0.006,
                                         sessionBridgeGeneration: ctxA2?.bridgeGeneration,
                                         sessionStartUptime: ctxA2?.sessionStartUptime)
                let receiptA2 = tB2 + 0.010
                engine.inputManager.dispatchLegacyStage2(uptime: tA2 + 0.002, receipt: receiptA2)
                drainMain()
                check(actions.count == 1 && actions[0].rule.direction == .click,
                      "Sign-off #2h-2: A release first + A delayed stage 2 must emit Click only")
                engine.inputManager.dispatchLegacyStage2(uptime: tB2 + 0.004, receipt: receiptA2 + 0.100)
                drainMain()
                check(actions.count == 2 && actions[1].rule.zone == .topRight && actions[1].rule.action == .missionControl,
                      "Sign-off #2h-2: B's stage 2 at +100ms MUST dispatch Top-Right Force Click (got \(actions.map { "\($0.rule.direction.rawValue):\($0.rule.zone.rawValue)" }))")
                inject(349.750, [])
                drainMain()

                // 2h-3: Center A (unmatched stage 2) vs Bottom-Left B -> B's stage 2 at +100ms MUST dispatch Bottom-Left!
                setupEngine(rules: [click3, force3BL], edgeMarginEnabled: false)
                inject(349.800, [pt(144, 0.42, 0.50), pt(145, 0.50, 0.50), pt(146, 0.58, 0.50)]) // Center A
                drainMain()
                let tA3 = ProcessInfo.processInfo.systemUptime
                let ctxA3 = TouchTracker.physicalSessionContext(at: tA3)
                engine.processClick(fingerCount: 3, downUptime: tA3,
                                    sessionBridgeGeneration: ctxA3?.bridgeGeneration,
                                    sessionStartUptime: ctxA3?.sessionStartUptime,
                                    cx: ctxA3?.cx, cy: ctxA3?.cy)
                inject(349.840, [])
                drainMain()
                Thread.sleep(forTimeInterval: 0.015)
                inject(349.900, [pt(147, 0.05, 0.05), pt(148, 0.07, 0.06), pt(149, 0.09, 0.07)]) // BL B
                drainMain()
                let tB3 = ProcessInfo.processInfo.systemUptime
                let ctxB3 = TouchTracker.physicalSessionContext(at: tB3)
                engine.processClick(fingerCount: 3, downUptime: tB3,
                                    sessionBridgeGeneration: ctxB3?.bridgeGeneration,
                                    sessionStartUptime: ctxB3?.sessionStartUptime,
                                    cx: ctxB3?.cx, cy: ctxB3?.cy)
                let receiptA3 = tB3 + 0.010
                engine.inputManager.dispatchLegacyStage2(uptime: tA3 + 0.002, receipt: receiptA3)
                drainMain()
                check(actions.isEmpty, "Sign-off #2h-3: Center A stage 2 must not match BL")
                engine.flushPendingClick(at: tA3 + 0.006,
                                         sessionBridgeGeneration: ctxA3?.bridgeGeneration,
                                         sessionStartUptime: ctxA3?.sessionStartUptime)
                check(actions.count == 1 && actions[0].rule.direction == .click, "Sign-off #2h-3: Center A release fires Click")
                engine.inputManager.dispatchLegacyStage2(uptime: tB3 + 0.004, receipt: receiptA3 + 0.100)
                drainMain()
                check(actions.count == 2 && actions[1].rule.zone == .bottomLeft && actions[1].rule.action == .lockScreen,
                      "Sign-off #2h-3: Bottom-Left B stage 2 at +100ms MUST dispatch Bottom-Left Force Click (got \(actions.map { "\($0.rule.direction.rawValue):\($0.rule.zone.rawValue)" }))")
                inject(349.980, [])
                drainMain()
            }

            // Defect #6 (H3 Queue Overflow > 512 packets): preserve disqualifying 3->4->3 boundary AND reject truncated 2F excursion AND never strand continuous swipe!
            setupEngine(rules: [spread3], edgeMarginEnabled: false)
            inject(350.000, [pt(100, 0.42, 0.50), pt(101, 0.50, 0.50), pt(102, 0.58, 0.50)])
            // Queue 260 steady interior frames, then a brief disqualifying 4-finger excursion, then 270 more frames + spread!
            for step in 1...260 {
                let jitter: Float = (step % 2 == 0) ? 0.002 : -0.002
                inject(350.000 + Double(step) * 0.02, [
                    pt(100, 0.42 + jitter, 0.50), pt(101, 0.50, 0.50), pt(102, 0.58 - jitter, 0.50),
                ])
            }
            // Brief 4th finger excursion (semantic boundary — MUST NOT be evicted!)
            inject(355.300, [pt(100, 0.42, 0.50), pt(101, 0.50, 0.50), pt(102, 0.58, 0.50), pt(103, 0.50, 0.70)])
            for step in 1...270 {
                let jitter: Float = (step % 2 == 0) ? 0.002 : -0.002
                inject(355.320 + Double(step) * 0.02, [
                    pt(100, 0.42 + jitter, 0.50), pt(101, 0.50, 0.50), pt(102, 0.58 - jitter, 0.50),
                ])
            }
            inject(361.000, [pt(100, 0.30, 0.50), pt(101, 0.50, 0.50), pt(102, 0.70, 0.50)])
            inject(361.025, [pt(100, 0.28, 0.50), pt(101, 0.50, 0.50), pt(102, 0.72, 0.50)])
            inject(361.050, [pt(100, 0.26, 0.50), pt(101, 0.50, 0.50), pt(102, 0.74, 0.50)])
            check(TouchTracker.pendingEnginePacketCountForTest <= 512,
                  "Defect #6: packet queue must stay strictly bounded <= 512 (got \(TouchTracker.pendingEnginePacketCountForTest))")
            inject(361.100, [])
            drainMain()
            check(actions.isEmpty,
                  "Defect #6: >512 packet overflow must preserve disqualifying 3->4->3 excursion boundary (got \(actions.count))")

            // Defect #6b: 2F overflow with an interior centroid excursion (> 0.09) must NOT turn a rejected 2F gesture into a false 2F Spread!
            let spread2RuleTest = GestureRule(fingers: 2, direction: .spread, action: .maximizeWindow)
            setupEngine(rules: [spread2RuleTest], edgeMarginEnabled: false)
            inject(365.000, [pt(110, 0.45, 0.50), pt(111, 0.55, 0.50)])
            // Interior centroid excursion (+0.15 > 0.09) followed by 520 interior frames + symmetric spread!
            inject(365.010, [pt(110, 0.60, 0.50), pt(111, 0.70, 0.50)])
            for step in 1...520 {
                let jitter: Float = (step % 2 == 0) ? 0.002 : -0.002
                inject(365.020 + Double(step) * 0.01, [pt(110, 0.45 + jitter, 0.50), pt(111, 0.55 - jitter, 0.50)])
            }
            inject(371.000, [pt(110, 0.30, 0.50), pt(111, 0.70, 0.50)])
            inject(371.015, [pt(110, 0.28, 0.50), pt(111, 0.72, 0.50)])
            inject(371.030, [pt(110, 0.26, 0.50), pt(111, 0.74, 0.50)])
            inject(371.060, [])
            drainMain()
            check(actions.isEmpty,
                  "Defect #6b: >512 packet eviction of 2F centroid excursion must reject candidate and emit 0 false Spreads (got \(actions.count))")

            // Defect #6c: Active Continuous Swipe whose terminal [] is displaced by 512 4-finger boundary packets MUST still run continuousEndAction and NOT strand!
            setupEngine(rules: [contRule, spread3], edgeMarginEnabled: false, continuousDebounce: 0)
            var overflowContUpdates: [GestureAction] = []
            engine.testContinuousActionObserver = { action in overflowContUpdates.append(action) }
            for step in 0...8 {
                let y = Float(0.20) + Float(step) * 0.03
                inject(375.000 + Double(step) * 0.025, [
                    pt(120, 0.40, y, vx: 0, vy: 1.0),
                    pt(121, 0.50, y, vx: 0, vy: 1.0),
                    pt(122, 0.60, y, vx: 0, vy: 1.0),
                ])
                drainMain()
            }
            check(engine.currentPhaseName == "Continuous", "Defect #6c: setup must enter Continuous phase")
            // Queue A's terminal [], then saturate with 520 4-finger boundary packets from B before draining!
            inject(375.500, [])
            for step in 1...520 {
                let jitter: Float = (step % 2 == 0) ? 0.003 : -0.003
                inject(375.600 + Double(step) * 0.02, [
                    pt(130, 0.30 + jitter, 0.50), pt(131, 0.40, 0.50), pt(132, 0.50, 0.50), pt(133, 0.60, 0.50),
                ])
            }
            drainMain()
            check(engine.currentPhaseName != "Continuous",
                  "Defect #6c: boundary overflow must finish displaced Continuous owner cleanly (got \(engine.currentPhaseName))")
            check(overflowContUpdates.last == .spotlight,
                  "Defect #6c: boundary overflow must still execute displaced continuousEndAction (got \(overflowContUpdates.map(\.rawValue)))")
            inject(390.000, [])
            drainMain()

            // Sign-off #6d: 3F centroid excursion followed by 520 settled frames (evicting the excursion!) MUST permanently disqualify 3F Hold (both discrete+legacy AND legacy-only)!
            for (label, rulesForHoldTest) in [("mixed", [hold3, spread3]), ("legacy-only", [hold3, swipeUp3])] {
                setupEngine(rules: rulesForHoldTest, edgeMarginEnabled: false)
                inject(392.000, [pt(140, 0.42, 0.50), pt(141, 0.50, 0.50), pt(142, 0.58, 0.50)])
                // Interior centroid excursion (+0.06 > tapMaxMovement 0.03)
                inject(392.020, [pt(140, 0.48, 0.50), pt(141, 0.56, 0.50), pt(142, 0.64, 0.50)])
                // 520 settled frames back at the starting position -> queue overflow evicts the excursion!
                for step in 1...520 {
                    let jitter: Float = (step % 2 == 0) ? 0.002 : -0.002
                    inject(392.040 + Double(step) * 0.02, [
                        pt(140, 0.42 + jitter, 0.50), pt(141, 0.50, 0.50), pt(142, 0.58 - jitter, 0.50),
                    ])
                }
                drainMain()
                check(!engine.testIsHoldArmed,
                      "Sign-off #6d (\(label)): evicting 3F centroid excursion under queue saturation must permanently disqualify Hold")
                // Verify settling even more frames in the same session still never re-arms Hold!
                inject(403.000, [pt(140, 0.42, 0.50), pt(141, 0.50, 0.50), pt(142, 0.58, 0.50)])
                drainMain()
                check(!engine.testIsHoldArmed && actions.isEmpty,
                      "Sign-off #6d (\(label)): subsequent settled frames after overflow must NOT re-arm or fire Hold")
                inject(403.100, [])
                drainMain()
            }

            print("[TEST-DISCRETE] Full-stack C->TouchTracker->GestureEngine regressions (H2, H3, M1, M2, M5, M7 + Re-verify #1-#10 + Final + Sign-off #2-#6) passed.")
        }
    }

    @MainActor
    private static func verifyStage4NativeZoom(_ check: (Bool, String) -> Void) {
        // 1. Action catalog, defaults, localization, icon, reciprocal & YAML round-trip (including native_zoom alias)
        check(GestureAction.nativeZoom.rawValue == "Native Zoom", "Stage 4: nativeZoom canonical rawValue")
        check(GestureAction.nativeZoom.inverseAction == .nativeZoom, "Stage 4: nativeZoom reciprocal toggles itself")
        check(!GestureAction.nativeZoom.localizedName.isEmpty && !GestureAction.nativeZoom.iconName.isEmpty,
              "Stage 4: nativeZoom must provide localized name and SF Symbol icon")
        let windowsCat = GestureAction.catalog.first { $0.category == "Windows" }?.actions ?? []
        check(windowsCat.contains(.nativeZoom), "Stage 4: nativeZoom must appear in Windows action catalog")
        check(!Settings.defaultRules.contains { $0.action == .nativeZoom },
              "Stage 4: default rules must NOT inject any enabled nativeZoom rule")
        check(GestureAction.fromYAML("Native Zoom") == .nativeZoom, "Stage 4: canonical Native Zoom parses")
        check(GestureAction.fromYAML("native_zoom") == .nativeZoom, "Stage 4: snake_case native_zoom alias parses")
        check(GestureAction.fromYAML("Maximize Window") == .maximizeWindow, "Stage 4: maximizeWindow rawValue preserved")
        check(GestureAction.fromYAML("Toggle Fullscreen") == .toggleFullscreen, "Stage 4: toggleFullscreen rawValue preserved")

        let stage4YAML = """
        touchpad:
          gestures:
            - type: click
              fingers: 1
              zone: top_left
              enabled: true
              action: "native_zoom"
            - type: spread
              fingers: 3
              enabled: true
              action: "Native Zoom"
              app_filter: "com.apple.Safari"
              modifier_filter: option_held
              window_state: not_fullscreen
            - type: swipe
              direction: up
              fingers: 4
              speed: normal
              enabled: true
              action: "Maximize Window"
              reciprocal: true
              reciprocal_action: "native_zoom"
        """
        guard let parsed = GlideConfigParser.parse(yaml: stage4YAML) else {
            check(false, "Stage 4: YAML with nativeZoom rules failed to parse")
            return
        }
        let rules = parsed.toRules().map(Settings.normalizedRule)
        check(rules.count == 3, "Stage 4: expected 3 parsed rules, got \(rules.count)")
        check(rules[0].action == .nativeZoom && rules[0].fingers == 1 && rules[0].direction == .click && rules[0].zone == .topLeft,
              "Stage 4: 1F corner Click bound to native_zoom alias must parse cleanly")
        check(rules[1].action == .nativeZoom && rules[1].fingers == 3 && rules[1].direction == .spread
              && rules[1].appFilter == "com.apple.Safari" && rules[1].modifierFilter == .optionHeld
              && rules[1].windowStateFilter == .notFullscreen,
              "Stage 4: 3F Spread bound to Native Zoom must preserve all filters")
        check(rules[2].action == .maximizeWindow && rules[2].reciprocalAction == .nativeZoom,
              "Stage 4: maximizeWindow must remain independent while reciprocal_action supports native_zoom")

        var rtCfg = GlideConfig()
        rtCfg.gestures = GlideConfig.gestures(from: rules)
        let serialized = GlideConfigSerializer.serialize(rtCfg)
        guard let reparsed = GlideConfigParser.parse(yaml: serialized) else {
            check(false, "Stage 4: serialized YAML failed to re-parse")
            return
        }
        let rtRules = reparsed.toRules().map(Settings.normalizedRule)
        check(rtRules.count == 3 && rtRules[0].action == .nativeZoom && rtRules[1].action == .nativeZoom
              && rtRules[2].action == .maximizeWindow && rtRules[2].reciprocalAction == .nativeZoom,
              "Stage 4: YAML round-trip must preserve nativeZoom and keep maximizeWindow distinct")

        // 2. ActionExecutor dispatches .nativeZoom strictly to nativeZoom (NEVER maximize / restore / fullscreen!)
        var nativeZoomDispatches: [NativeZoomCapture] = []
        var otherWindowOps: [String] = []
        ActionExecutor.shared.testNativeZoomHandler = { cap in nativeZoomDispatches.append(cap) }
        ActionExecutor.shared.testWindowOpObserver = { op in otherWindowOps.append(op) }
        ActionExecutor.shared.execute(.nativeZoom)
        check(nativeZoomDispatches.count == 1 && otherWindowOps.isEmpty,
              "Stage 4: ActionExecutor.execute(.nativeZoom) must dispatch ONLY to nativeZoom (other ops: \(otherWindowOps))")
        ActionExecutor.shared.execute(.maximizeWindow)
        ActionExecutor.shared.execute(.toggleFullscreen)
        check(nativeZoomDispatches.count == 1 && otherWindowOps == ["maximize", "toggleFullscreen"],
              "Stage 4: maximizeWindow and toggleFullscreen must stay untouched and separate from nativeZoom")
        ActionExecutor.shared.testNativeZoomHandler = nil
        ActionExecutor.shared.testWindowOpObserver = nil

        // 3. NativeZoomPlanner strict capability reads & conservative path ordering (#6)
        func coreSnap(role: NativeZoomStringRead = .value(kAXWindowRole as String),
                      isFullscreen: NativeZoomBoolRead = .value(false),
                      isMinimized: NativeZoomBoolRead = .value(false),
                      isSizeSettable: NativeZoomBoolRead = .value(true),
                      windowActions: [String] = [],
                      zoomButton: NativeZoomButtonRead = .absent) -> NativeZoomCoreInspection {
            NativeZoomCoreInspection(
                role: role,
                isFullscreen: isFullscreen,
                isMinimized: isMinimized,
                isSizeSettable: isSizeSettable,
                windowActions: windowActions,
                zoomButton: zoomButton
            )
        }

        check(NativeZoomPlanner.planDirect(from: coreSnap(role: .value(kAXSheetRole as String))) == .fail(.unsupported(.notAWindow), rawAXError: nil),
              "Stage 4: non-window role returns notAWindow")
        check(NativeZoomPlanner.planDirect(from: coreSnap(isFullscreen: .value(true))) == .fail(.unsupported(.fullscreenWindow), rawAXError: nil),
              "Stage 4: fullscreen window rejected without exiting fullscreen")
        check(NativeZoomPlanner.planDirect(from: coreSnap(isMinimized: .value(true))) == .fail(.unsupported(.minimizedWindow), rawAXError: nil),
              "Stage 4: minimized window rejected without unminimizing")
        // #6: Failed capability reads (including AXZoomButton read error!) must fail closed
        check(NativeZoomPlanner.planDirect(from: coreSnap(isFullscreen: .failed(AXError.cannotComplete.rawValue)))
              == .fail(.cannotComplete(nil, axError: AXError.cannotComplete.rawValue), rawAXError: AXError.cannotComplete.rawValue),
              "Stage 4 #6: failed AXFullScreen read must fail closed")
        check(NativeZoomPlanner.planDirect(from: coreSnap(isMinimized: .failed(AXError.cannotComplete.rawValue)))
              == .fail(.cannotComplete(nil, axError: AXError.cannotComplete.rawValue), rawAXError: AXError.cannotComplete.rawValue),
              "Stage 4 #6: failed AXMinimized read must fail closed")
        check(NativeZoomPlanner.planDirect(from: coreSnap(zoomButton: .failed(AXError.cannotComplete.rawValue)))
              == .fail(.cannotComplete(nil, axError: AXError.cannotComplete.rawValue), rawAXError: AXError.cannotComplete.rawValue),
              "Stage 4 #6: failed AXZoomButton attribute read must fail closed separately from absence")

        let disabledZoomBtn = NativeZoomButtonInspection(
            subrole: kAXZoomButtonSubrole as String, enabled: .value(false),
            actions: [kAXPressAction as String], fullscreenIdentity: .confirmedDistinct
        )
        check(NativeZoomPlanner.planDirect(from: coreSnap(zoomButton: .present(disabledZoomBtn))) == .fail(.unsupported(.zoomButtonDisabled), rawAXError: nil),
              "Stage 4: disabled AXZoomButton returns zoomButtonDisabled")

        let unreadableEnabledBtn = NativeZoomButtonInspection(
            subrole: kAXZoomButtonSubrole as String, enabled: .absent,
            actions: [kAXPressAction as String], fullscreenIdentity: .confirmedDistinct
        )
        check(NativeZoomPlanner.planDirect(from: coreSnap(zoomButton: .present(unreadableEnabledBtn))) == .needsMenuPath,
              "Stage 4 #6: unreadable AXZoomButton enabled state must NOT authorize AXPress")

        let unverifiedFSBtn = NativeZoomButtonInspection(
            subrole: kAXZoomButtonSubrole as String, enabled: .value(true),
            actions: [kAXPressAction as String], fullscreenIdentity: .unverified(AXError.cannotComplete.rawValue)
        )
        check(NativeZoomPlanner.planDirect(from: coreSnap(zoomButton: .present(unverifiedFSBtn))) == .needsMenuPath,
              "Stage 4 #6: failed AXFullScreenButton comparison must NOT treat zoom button as distinct")

        let classicZoomBtn = NativeZoomButtonInspection(
            subrole: kAXZoomButtonSubrole as String, enabled: .value(true),
            actions: [kAXPressAction as String], fullscreenIdentity: .confirmedDistinct
        )
        check(NativeZoomPlanner.planDirect(from: coreSnap(zoomButton: .present(classicZoomBtn))) == .execute(.zoomButtonAXPress),
              "Stage 4: confirmed distinct enabled AXZoomButton authorizes AXPress")

        let fsOnlyBtn = NativeZoomButtonInspection(
            subrole: kAXFullScreenButtonSubrole as String, enabled: .value(true),
            actions: [kAXPressAction as String, "AXZoomWindow"], fullscreenIdentity: .sameAsFullscreenButton
        )
        // #6: Experimental AXZoomWindow is OFF in default production!
        check(NativeZoomPlanner.planDirect(from: coreSnap(zoomButton: .present(fsOnlyBtn)), allowExperimentalAXZoomWindow: false) == .needsMenuPath,
              "Stage 4 #6: unverified AXZoomWindow must NOT run ahead of menu in production default")
        check(NativeZoomPlanner.planDirect(from: coreSnap(zoomButton: .present(fsOnlyBtn)), allowExperimentalAXZoomWindow: true) == .execute(.zoomButtonAXZoomWindow),
              "Stage 4 #6: experimental AXZoomWindow runs only when explicitly opted in")

        check(NativeZoomPlanner.planMenu(core: coreSnap(zoomButton: .present(fsOnlyBtn)), menuSelection: .enabled(index: 1),
                                         isTargetStrictlyFocused: true, isTargetAppFrontmost: true) == .execute(.axWindowMenu),
              "Stage 4: verified focused window with enabled Zoom command uses axWindowMenu")
        check(NativeZoomPlanner.planMenu(core: coreSnap(zoomButton: .present(fsOnlyBtn)), menuSelection: .unreadableEnabled,
                                         isTargetStrictlyFocused: true, isTargetAppFrontmost: true) == .fail(.unsupported(.noSupportedPath), rawAXError: nil),
              "Stage 4 #6: unreadable menu enabled bit must NEVER be treated as enabled")
        // #8: Non-resizable background dialog must NEVER trigger focusThenExecuteMenu!
        check(NativeZoomPlanner.planMenu(core: coreSnap(isSizeSettable: .value(false), zoomButton: .absent),
                                         menuSelection: .disabledCommand(index: 1),
                                         isTargetStrictlyFocused: false, isTargetAppFrontmost: false) == .fail(.unsupported(.notResizable), rawAXError: nil),
              "Stage 4 #8: non-resizable background dialog must NOT be focused/raised")
        check(NativeZoomPlanner.planMenu(core: coreSnap(isSizeSettable: .value(true), zoomButton: .absent),
                                         menuSelection: .disabledCommand(index: 1),
                                         isTargetStrictlyFocused: false, isTargetAppFrontmost: false) == .focusThenExecuteMenu,
              "Stage 4 #8: resizable background window of inactive app can focus-and-verify")

        check(NativeZoomPlanner.mapAXResult(.success, path: .axWindowMenu) == .performed(.axWindowMenu), "Stage 4: AX success maps to performed")
        check(NativeZoomPlanner.mapAXResult(.cannotComplete, path: .axWindowMenu) == .cannotComplete(.axWindowMenu, axError: AXError.cannotComplete.rawValue),
              "Stage 4: AX cannotComplete stays single-shot without retry")
        check(NativeZoomPlanner.mapAXResult(.invalidUIElement, path: .zoomButtonAXPress) == .targetChanged, "Stage 4: invalidUIElement maps to targetChanged")
        check(NativeZoomPlanner.mapAXResult(.apiDisabled, path: .zoomButtonAXPress) == .permissionDenied, "Stage 4: apiDisabled maps to permissionDenied")

        // 4. Localized Window > Zoom menu matcher + document-named-"Zoom" & document.zoom ID exclusion (#7)
        for winTitle in ["Window", "window", "窗口", "視窗", "ウインドウ", "Fenster", "Fenêtre", "Ventana", "윈도우"] {
            check(NativeZoomMenuMatcher.isWindowMenuTitle(winTitle), "Stage 4: Window menu title '\(winTitle)' must match")
        }
        for nonWinTitle in ["View", "File", "Edit", "显示", "视图", "Window Settings", ""] {
            check(!NativeZoomMenuMatcher.isWindowMenuTitle(nonWinTitle), "Stage 4: non-Window menu '\(nonWinTitle)' rejected")
        }
        for zoomTitle in ["Zoom", " zoom ", "缩放", "縮放", "拡大/縮小", "Zoomen", "Réduire/agrandir", "확대/축소"] {
            check(NativeZoomMenuMatcher.isZoomMenuItemTitle(zoomTitle), "Stage 4: Zoom item title '\(zoomTitle)' must match")
        }
        for badItem in ["Zoom All", "Zoom In", "Zoom Out", "Actual Size", "Fill", "Enter Full Screen",
                        "缩放全部", "放大", "缩小", "实际大小", "填充", "进入全屏幕", ""] {
            check(!NativeZoomMenuMatcher.isZoomMenuItemTitle(badItem), "Stage 4: non-Zoom item '\(badItem)' rejected")
        }

        // #7 Fixture: disabled command "Zoom" + separator + trailing document named "Zoom" WITH identifier "document.zoom"!
        let disabledCmdPlusDocZoomID: [NativeZoomMenuItemDescriptor] = [
            .init(index: 0, title: "Minimize", identifier: nil, markChar: nil, isSeparator: false, hasSubmenu: false, enabled: .value(true), isPressable: true),
            .init(index: 1, title: "Zoom", identifier: nil, markChar: nil, isSeparator: false, hasSubmenu: false, enabled: .value(false), isPressable: true),
            .init(index: 2, title: "", identifier: nil, markChar: nil, isSeparator: true, hasSubmenu: false, enabled: .absent, isPressable: false),
            .init(index: 3, title: "Report.pdf", identifier: "document.report", markChar: "✓", isSeparator: false, hasSubmenu: false, enabled: .value(true), isPressable: true),
            .init(index: 4, title: "Zoom", identifier: "document.zoom", markChar: nil, isSeparator: false, hasSubmenu: false, enabled: .value(true), isPressable: true),
        ]
        check(NativeZoomMenuMatcher.selectZoomCommand(from: disabledCmdPlusDocZoomID) == .disabledCommand(index: 1),
              "Stage 4 #7: trailing document 'Zoom' with identifier 'document.zoom' must NEVER beat disabled real Zoom command")
        check(!NativeZoomMenuMatcher.isExplicitZoomIdentifier("document.zoom"),
              "Stage 4 #7: broad '.zoom' suffix identifier must NOT be accepted as a verified command identifier")

        let noCmdOnlyDocZoom: [NativeZoomMenuItemDescriptor] = [
            .init(index: 0, title: "Minimize", identifier: nil, markChar: nil, isSeparator: false, hasSubmenu: false, enabled: .value(true), isPressable: true),
            .init(index: 1, title: "", identifier: nil, markChar: nil, isSeparator: true, hasSubmenu: false, enabled: .absent, isPressable: false),
            .init(index: 2, title: "Zoom", identifier: "performZoom:", markChar: nil, isSeparator: false, hasSubmenu: false, enabled: .value(true), isPressable: true),
        ]
        check(NativeZoomMenuMatcher.selectZoomCommand(from: noCmdOnlyDocZoom) == .notFound,
              "Stage 4 #7: window-list entry in trailing section must be excluded even if identifier matches")

        let markedZoomItem: [NativeZoomMenuItemDescriptor] = [
            .init(index: 0, title: "Zoom", identifier: nil, markChar: "✓", isSeparator: false, hasSubmenu: false, enabled: .value(true), isPressable: true),
        ]
        check(NativeZoomMenuMatcher.selectZoomCommand(from: markedZoomItem) == .notFound,
              "Stage 4 #7: checked/marked window-list item named 'Zoom' must be rejected")

        let ambiguousCommands: [NativeZoomMenuItemDescriptor] = [
            .init(index: 0, title: "Zoom", identifier: nil, markChar: nil, isSeparator: false, hasSubmenu: false, enabled: .value(true), isPressable: true),
            .init(index: 1, title: "Zoom", identifier: nil, markChar: nil, isSeparator: false, hasSubmenu: false, enabled: .value(true), isPressable: true),
            .init(index: 2, title: "", identifier: nil, markChar: nil, isSeparator: true, hasSubmenu: false, enabled: .absent, isPressable: false),
            .init(index: 3, title: "Doc", identifier: nil, markChar: "✓", isSeparator: false, hasSubmenu: false, enabled: .value(true), isPressable: true),
        ]
        check(NativeZoomMenuMatcher.selectZoomCommand(from: ambiguousCommands) == .ambiguous,
              "Stage 4 #7: ambiguous duplicate Zoom commands must be declined")

        let explicitIDCommand: [NativeZoomMenuItemDescriptor] = [
            .init(index: 0, title: "Minimize", identifier: nil, markChar: nil, isSeparator: false, hasSubmenu: false, enabled: .value(true), isPressable: true),
            .init(index: 1, title: "Custom Zoom Label", identifier: "performZoom:", markChar: nil, isSeparator: false, hasSubmenu: false, enabled: .value(true), isPressable: true),
            .init(index: 2, title: "", identifier: nil, markChar: nil, isSeparator: true, hasSubmenu: false, enabled: .absent, isPressable: false),
            .init(index: 3, title: "Zoom", identifier: "document.zoom", markChar: "✓", isSeparator: false, hasSubmenu: false, enabled: .value(true), isPressable: true),
        ]
        check(NativeZoomMenuMatcher.selectZoomCommand(from: explicitIDCommand) == .enabled(index: 1),
              "Stage 4 #7: verified performZoom: AX identifier in command section wins cleanly")

        // 5. Vertically stacked display Quartz coordinate conversion + overlapping frontmost cursor hit (#5)
        let stackedUpper = WindowTargeting.quartzPoint(fromCocoaPoint: CGPoint(x: 200, y: 1200), primaryScreenHeight: 900)
        check(stackedUpper.x == 200 && stackedUpper.y == -300,
              "Stage 4 #5: display stacked above primary must map using primary height, not desktop maxY (got \(stackedUpper))")
        let stackedLower = WindowTargeting.quartzPoint(fromCocoaPoint: CGPoint(x: 200, y: -400), primaryScreenHeight: 900)
        check(stackedLower.x == 200 && stackedLower.y == 1300,
              "Stage 4 #5: display stacked below primary must map using primary height (got \(stackedLower))")

        // #5: Overlapping windows — cursor over front ID 101 while AX only exposes rear sibling 202 -> MUST return unverifiableFrontWindow, NEVER 202!
        let cgOverlap = [
            NativeZoomCGWindowEntry(pid: 500, windowID: 101, rect: CGRect(x: 100, y: 100, width: 600, height: 400)),
            NativeZoomCGWindowEntry(pid: 500, windowID: 202, rect: CGRect(x: 80, y: 80, width: 700, height: 500)),
        ]
        let overlapRes = NativeZoomCursorMatcher.resolveFrontmostHit(at: CGPoint(x: 200, y: 200), cgWindows: cgOverlap) { _ in
            [(windowID: CGWindowID(202), frame: CGRect(x: 80, y: 80, width: 700, height: 500))]
        }
        check(overlapRes == .unverifiableFrontWindow,
              "Stage 4 #5: cursor over front window 101 must NOT fall through to rear sibling 202 when AX omits 101 (got \(overlapRes))")
        let emptySpaceRes = NativeZoomCursorMatcher.resolveFrontmostHit(at: CGPoint(x: 20, y: 20), cgWindows: cgOverlap) { _ in [] }
        check(emptySpaceRes == .emptySpace, "Stage 4 #5: point outside all windows returns emptySpace")

        // 6. Live WindowTargeting.performNativeZoom execution replays via injectable NativeZoomBackend (#1, #2, #4, #6, #8)
        final class FakeNativeZoomBackend: NativeZoomBackend {
            var deferredFocusDelay: TimeInterval = 0
            var trusted = true
            var liveWindows: [CGWindowID: NativeZoomResolvedWindow] = [:]
            var focusedWindowID: CGWindowID? = 101
            var coreByID: [CGWindowID: NativeZoomCoreInspection] = [:]
            var buttonHandleByID: [CGWindowID: NSObject] = [:]
            var activeButtonHandleByID: [CGWindowID: NSObject] = [:]
            var menuByID: [CGWindowID: NativeZoomMenuScanResult] = [:]
            var onMenuScan: ((CGWindowID, TimeInterval) -> Void)?
            var onVerifyFocus: ((CGWindowID, Int) -> NativeZoomFocusVerification?)?
            var menuScanCount = 0
            var verifyFocusCount = 0
            var lastObservedDeadline: TimeInterval?
            var focusCalls: [CGWindowID] = []
            var capturedFocusGuards: [() -> Bool] = []
            var windowActionCalls: [(NativeZoomPath, CGWindowID)] = []
            var menuActionCalls: [CGWindowID] = []

            func isTrusted() -> Bool { trusted }
            func currentCursorQuartzPoint() -> CGPoint { .zero }

            func resolveTarget(capture: NativeZoomCapture, mode: WindowTargetingMode, cursorPoint: CGPoint?, deadline: TimeInterval) -> NativeZoomTargetResolution {
                lastObservedDeadline = deadline
                switch capture {
                case .captureFailed:
                    return .failed(.unsupported(.noTargetWindow), rawAXError: nil, source: "capture_failed")
                case .captured(let snap):
                    guard let id = snap.windowID, id > 0, let w = liveWindows[id] else {
                        return .failed(.targetChanged, rawAXError: nil, source: "captured_closed")
                    }
                    return .resolved(w, source: "captured")
                case .resolveAtDispatch:
                    if let fid = focusedWindowID, let w = liveWindows[fid] {
                        return .resolved(w, source: "focused")
                    }
                    return .failed(.unsupported(.noTargetWindow), rawAXError: nil, source: "none")
                }
            }

            func verifyTargetStillExists(_ target: NativeZoomResolvedWindow, deadline: TimeInterval) -> Bool {
                lastObservedDeadline = deadline
                guard let id = target.windowID else { return false }
                return liveWindows[id] != nil
            }

            func inspectWindowCore(_ target: NativeZoomResolvedWindow, deadline: TimeInterval) -> NativeZoomCoreContext {
                lastObservedDeadline = deadline
                guard let id = target.windowID, let c = coreByID[id] else {
                    return NativeZoomCoreContext(
                        inspection: NativeZoomCoreInspection(role: .absent, isFullscreen: .absent, isMinimized: .absent,
                                                             isSizeSettable: .absent, windowActions: [], zoomButton: .absent),
                        zoomButtonHandle: nil
                    )
                }
                return NativeZoomCoreContext(inspection: c, zoomButtonHandle: buttonHandleByID[id])
            }

            func inspectWindowZoomMenu(for target: NativeZoomResolvedWindow, deadline: TimeInterval) -> NativeZoomMenuScanResult {
                lastObservedDeadline = deadline
                menuScanCount += 1
                if let id = target.windowID { onMenuScan?(id, deadline) }
                return target.windowID.flatMap { menuByID[$0] }
                    ?? NativeZoomMenuScanResult(selection: .notFound, itemHandle: nil, isAppFrontmost: true)
            }

            func verifyTargetStrictlyFocused(_ target: NativeZoomResolvedWindow, deadline: TimeInterval) -> NativeZoomFocusVerification {
                lastObservedDeadline = deadline
                verifyFocusCount += 1
                if let id = target.windowID, let override = onVerifyFocus?(id, verifyFocusCount) {
                    return override
                }
                guard let id = target.windowID, id > 0, focusedWindowID == id else { return .notFocused }
                return .confirmedFocused
            }

            func focusTargetWindow(_ target: NativeZoomResolvedWindow, shouldContinue: @escaping () -> Bool) {
                capturedFocusGuards.append(shouldContinue)
                guard shouldContinue() else { return }
                if let id = target.windowID {
                    focusCalls.append(id)
                    focusedWindowID = id
                }
            }

            func performWindowBoundAction(path: NativeZoomPath, validatedButtonHandle: AnyObject?, on target: NativeZoomResolvedWindow, deadline: TimeInterval) -> NativeZoomActionOutcome {
                guard let id = target.windowID else {
                    return NativeZoomActionOutcome(result: .targetChanged, rawAXError: nil)
                }
                if path == .zoomButtonAXPress || path == .zoomButtonAXZoomWindow {
                    // Reject replacement button handle (#6)!
                    guard let expected = validatedButtonHandle, let current = activeButtonHandleByID[id], expected === current else {
                        return NativeZoomActionOutcome(result: .targetChanged, rawAXError: nil)
                    }
                }
                windowActionCalls.append((path, id))
                return NativeZoomActionOutcome(result: .performed(path), rawAXError: 0)
            }

            func performMenuZoomAction(_ itemHandle: AnyObject?, on target: NativeZoomResolvedWindow, deadline: TimeInterval) -> NativeZoomActionOutcome {
                if let id = target.windowID { menuActionCalls.append(id) }
                return NativeZoomActionOutcome(result: .performed(.axWindowMenu), rawAXError: 0)
            }

            func readFrame(of target: NativeZoomResolvedWindow, deadline: TimeInterval) -> CGRect? { nil }
            func readFullscreenState(of target: NativeZoomResolvedWindow, deadline: TimeInterval) -> NativeZoomBoolRead { .value(false) }
        }

        do {
            let fake = FakeNativeZoomBackend()
            let winA = NativeZoomResolvedWindow(pid: 500, windowID: 101, logToken: "0065", element: nil, opaqueHandle: nil)
            let winB = NativeZoomResolvedWindow(pid: 500, windowID: 202, logToken: "00ca", element: nil, opaqueHandle: nil)
            let btnA = NSObject()
            fake.liveWindows = [101: winA, 202: winB]
            fake.coreByID[101] = coreSnap(zoomButton: .present(fsOnlyBtn))
            fake.coreByID[202] = coreSnap(zoomButton: .present(fsOnlyBtn))
            fake.buttonHandleByID[101] = btnA
            fake.activeButtonHandleByID[101] = btnA
            fake.menuByID[101] = NativeZoomMenuScanResult(selection: .enabled(index: 1), itemHandle: NSObject(), isAppFrontmost: true)
            fake.menuByID[202] = NativeZoomMenuScanResult(selection: .enabled(index: 1), itemHandle: NSObject(), isAppFrontmost: true)
            WindowTargeting.shared.testNativeZoomBackend = fake
            defer { WindowTargeting.shared.testNativeZoomBackend = nil }

            // #1: Captured A closes before release while sibling B is focused -> MUST return .targetChanged, NEVER zoom B!
            fake.liveWindows.removeValue(forKey: 101)
            fake.focusedWindowID = 202
            let closedRes = WindowTargeting.shared.performNativeZoom(capture: .captured(NativeZoomTargetSnapshot(pid: 500, windowID: 101, expectedRect: nil)))
            check(closedRes == .targetChanged && fake.menuActionCalls.isEmpty && fake.focusCalls.isEmpty,
                  "Stage 4 #1: closing captured window A must return targetChanged and NEVER zoom sibling B")

            // #1b: captureFailed at press onset must NEVER fall back to current focus B!
            let capFailRes = WindowTargeting.shared.performNativeZoom(capture: .captureFailed)
            check(capFailRes == .unsupported(.noTargetWindow) && fake.menuActionCalls.isEmpty,
                  "Stage 4 #1b: captureFailed must return noTargetWindow without touching B")

            // #2: Focus switches from A to sibling B DURING the Window menu scan -> aborts with .targetChanged, 0 focus/press!
            fake.liveWindows[101] = winA
            fake.focusedWindowID = 101
            fake.onMenuScan = { _, _ in fake.focusedWindowID = 202 }
            let midScanRes = WindowTargeting.shared.performNativeZoom(capture: .captured(NativeZoomTargetSnapshot(pid: 500, windowID: 101, expectedRect: nil)))
            check(midScanRes == .targetChanged && fake.menuActionCalls.isEmpty && fake.focusCalls.isEmpty,
                  "Stage 4 #2: focus switch A->B during menu scan must abort with targetChanged and 0 presses")
            fake.onMenuScan = nil

            // #4 + #6: Direct classic AXZoomButton executes with ZERO menu scans, and replacement button is rejected!
            fake.menuScanCount = 0
            fake.coreByID[101] = coreSnap(zoomButton: .present(classicZoomBtn))
            let directRes = WindowTargeting.shared.performNativeZoom(capture: .captured(NativeZoomTargetSnapshot(pid: 500, windowID: 101, expectedRect: nil)))
            check(directRes == .performed(.zoomButtonAXPress) && fake.menuScanCount == 0 && fake.windowActionCalls.count == 1,
                  "Stage 4 #4: direct AXZoomButton must skip menu walk completely")
            fake.activeButtonHandleByID[101] = NSObject() // button replaced by fullscreen button!
            let replacedRes = WindowTargeting.shared.performNativeZoom(capture: .captured(NativeZoomTargetSnapshot(pid: 500, windowID: 101, expectedRect: nil)))
            check(replacedRes == .targetChanged && fake.windowActionCalls.count == 1,
                  "Stage 4 #6: replaced zoom button between inspect and press must be rejected with targetChanged (got \(replacedRes))")
            fake.activeButtonHandleByID[101] = btnA

            // #8: Non-resizable background dialog must NEVER call focusTargetWindow!
            fake.coreByID[101] = coreSnap(isSizeSettable: .value(false), zoomButton: .absent)
            fake.menuByID[101] = NativeZoomMenuScanResult(selection: .disabledCommand(index: 1), itemHandle: NSObject(), isAppFrontmost: false)
            fake.focusedWindowID = 202
            fake.focusCalls.removeAll()
            let dialogRes = WindowTargeting.shared.performNativeZoom(capture: .captured(NativeZoomTargetSnapshot(pid: 500, windowID: 101, expectedRect: nil)))
            check(dialogRes == .unsupported(.notResizable) && fake.focusCalls.isEmpty,
                  "Stage 4 #8: non-resizable background dialog must return notResizable with 0 focus calls")

            // #8b: Cancellation DURING deferred menu rescan delivers .cancelled once AND emits 0 menu presses!
            fake.deferredFocusDelay = 0
            fake.coreByID[101] = coreSnap(zoomButton: .present(fsOnlyBtn))
            fake.menuByID[101] = NativeZoomMenuScanResult(selection: .enabled(index: 1), itemHandle: NSObject(), isAppFrontmost: false)
            fake.focusedWindowID = 202
            fake.menuActionCalls.removeAll()
            var scanPass = 0
            fake.onMenuScan = { _, _ in
                scanPass += 1
                if scanPass == 2 { // deferred rescan after focus!
                    WindowTargeting.shared.cancelPendingNativeZoom()
                }
            }
            var deferredOutcomes: [NativeZoomResult] = []
            _ = WindowTargeting.shared.performNativeZoom(
                capture: .captured(NativeZoomTargetSnapshot(pid: 500, windowID: 101, expectedRect: nil))
            ) { deferredOutcomes.append($0) }
            check(deferredOutcomes == [.cancelled] && fake.menuActionCalls.isEmpty,
                  "Stage 4 #8b: cancellation during deferred menu rescan must deliver [.cancelled] once with 0 menu presses (got \(deferredOutcomes), presses=\(fake.menuActionCalls))")
            fake.onMenuScan = nil

            // #8c: Cancellation DURING final focus check of the IMMEDIATE menu path delivers [.cancelled] once with 0 presses!
            fake.focusedWindowID = 101
            fake.menuByID[101] = NativeZoomMenuScanResult(selection: .enabled(index: 1), itemHandle: NSObject(), isAppFrontmost: true)
            fake.menuActionCalls.removeAll()
            fake.verifyFocusCount = 0
            fake.onVerifyFocus = { _, callNum in
                if callNum == 2 { // final blocking focus read after menu scan!
                    WindowTargeting.shared.cancelPendingNativeZoom()
                    return .confirmedFocused
                }
                return .confirmedFocused
            }
            var immediateCancelOutcomes: [NativeZoomResult] = []
            _ = WindowTargeting.shared.performNativeZoom(
                capture: .captured(NativeZoomTargetSnapshot(pid: 500, windowID: 101, expectedRect: nil))
            ) { immediateCancelOutcomes.append($0) }
            check(immediateCancelOutcomes == [.cancelled] && fake.menuActionCalls.isEmpty,
                  "Stage 4 #8c: cancellation during final focus check of immediate menu path must deliver [.cancelled] with 0 presses (got \(immediateCancelOutcomes), presses=\(fake.menuActionCalls))")
            fake.onVerifyFocus = nil

            // #4b: Single 350 ms overall deadline covers deferred focus delay + rescan + dispatch (never extended to 470 ms)!
            fake.deferredFocusDelay = 0.12
            fake.focusedWindowID = 202
            fake.menuByID[101] = NativeZoomMenuScanResult(selection: .enabled(index: 1), itemHandle: NSObject(), isAppFrontmost: false)
            fake.menuActionCalls.removeAll()
            var deferredScanCount = 0
            var deferredObservedDeadline: TimeInterval = 0
            let deadlineSubmitStart = ProcessInfo.processInfo.systemUptime
            fake.onMenuScan = { _, dl in
                deferredScanCount += 1
                if deferredScanCount == 2 {
                    deferredObservedDeadline = dl
                    // Sleep 260ms on top of 120ms focus wait (~385ms total > 350ms limit, < old 470ms bug!)
                    Thread.sleep(forTimeInterval: 0.26)
                }
            }
            let deadlineSema = DispatchSemaphore(value: 0)
            var deadlineOutcomes: [NativeZoomResult] = []
            _ = WindowTargeting.shared.performNativeZoom(
                capture: .captured(NativeZoomTargetSnapshot(pid: 500, windowID: 101, expectedRect: nil))
            ) { res in
                deadlineOutcomes.append(res)
                deadlineSema.signal()
            }
            let waited = deadlineSema.wait(timeout: .now() + 2.0)
            check(waited == .success, "Stage 4 #4b: deferred deadline test must complete promptly")
            check(deferredObservedDeadline - deadlineSubmitStart <= 0.37,
                  "Stage 4 #4b: deferred worker must receive original 350ms submission deadline, not +120ms (budget=\(deferredObservedDeadline - deadlineSubmitStart))")
            check(deadlineOutcomes == [.cannotComplete(.axWindowMenu, axError: AXError.cannotComplete.rawValue)] && fake.menuActionCalls.isEmpty,
                  "Stage 4 #4b: deferred menu crossing 350ms submission limit must return cannotComplete(-25204) with 0 presses (got \(deadlineOutcomes), presses=\(fake.menuActionCalls))")
            // #4c: Queued main-queue app-activation callback firing AFTER timeout must be rejected by shouldContinue()!
            check(fake.capturedFocusGuards.last?() == false,
                  "Stage 4 #4c-1: queued app-activation fallback must be rejected once submission deadline expires")
            fake.onMenuScan = nil
            fake.deferredFocusDelay = 0

            // #4c-2: Even BEFORE 350ms deadline, once deferred request reaches terminal completion, queued activation must be rejected!
            fake.capturedFocusGuards.removeAll()
            fake.focusedWindowID = 202
            fake.menuByID[101] = NativeZoomMenuScanResult(selection: .enabled(index: 1), itemHandle: NSObject(), isAppFrontmost: false)
            fake.menuActionCalls.removeAll()
            var fastDeferredOutcomes: [NativeZoomResult] = []
            _ = WindowTargeting.shared.performNativeZoom(
                capture: .captured(NativeZoomTargetSnapshot(pid: 500, windowID: 101, expectedRect: nil))
            ) { fastDeferredOutcomes.append($0) }
            check(fastDeferredOutcomes == [.performed(.axWindowMenu)] && fake.capturedFocusGuards.last?() == false,
                  "Stage 4 #4c-2: queued app-activation fallback must be invalidated immediately upon terminal completion (outcomes=\(fastDeferredOutcomes))")

            // #10b: Failed final AXFocusedWindow read preserves raw AXError separately from verified mismatch!
            var loggedLines: [String] = []
            WindowTargeting.shared.testNativeZoomLogObserver = { loggedLines.append($0) }
            defer { WindowTargeting.shared.testNativeZoomLogObserver = nil }

            // #10c: Pure strict window-ID comparison preserves _AXUIElementGetWindow AXErrors separately from mismatch!
            check(NativeZoomPlanner.compareWindowIDs(lhs: .failed(AXError.cannotComplete.rawValue), rhs: .found(101), expectedID: 101)
                  == .failed(AXError.cannotComplete.rawValue),
                  "Stage 4 #10c-1: _AXUIElementGetWindow timeout (-25204) on focused window must propagate .failed(-25204)")
            check(NativeZoomPlanner.compareWindowIDs(lhs: .found(101), rhs: .failed(AXError.invalidUIElement.rawValue), expectedID: 101)
                  == .failed(AXError.invalidUIElement.rawValue),
                  "Stage 4 #10c-2: _AXUIElementGetWindow invalidUIElement (-25202) on target window must propagate .failed(-25202)")
            check(NativeZoomPlanner.compareWindowIDs(lhs: .unavailable, rhs: .failed(AXError.cannotComplete.rawValue), expectedID: 101)
                  == .failed(AXError.cannotComplete.rawValue),
                  "Stage 4 #10c-3: unavailable focused ID + target timeout (-25204) must propagate .failed(-25204)")
            check(NativeZoomPlanner.compareWindowIDs(lhs: .found(0), rhs: .failed(AXError.invalidUIElement.rawValue), expectedID: 101)
                  == .failed(AXError.invalidUIElement.rawValue),
                  "Stage 4 #10c-4: zero focused ID + target invalidUIElement (-25202) must propagate .failed(-25202)")
            check(NativeZoomPlanner.compareWindowIDs(lhs: .found(202), rhs: .failed(AXError.cannotComplete.rawValue), expectedID: 101)
                  == .failed(AXError.cannotComplete.rawValue),
                  "Stage 4 #10c-5: unequal focused ID + target timeout (-25204) must propagate .failed(-25204)")
            check(NativeZoomPlanner.compareWindowIDs(lhs: .found(202), rhs: .found(101), expectedID: 101) == .different,
                  "Stage 4 #10c-6: distinct valid window IDs must classify as verified .different")
            check(NativeZoomPlanner.compareWindowIDs(lhs: .found(101), rhs: .found(101), expectedID: 101) == .same,
                  "Stage 4 #10c-7: matching positive window IDs must classify as .same")

            fake.focusedWindowID = 101
            fake.menuByID[101] = NativeZoomMenuScanResult(selection: .enabled(index: 1), itemHandle: NSObject(), isAppFrontmost: true)
            fake.menuActionCalls.removeAll()

            // Case A: AXError.cannotComplete (-25204) on final focus read
            fake.verifyFocusCount = 0
            fake.onVerifyFocus = { _, n in n == 2 ? .failed(AXError.cannotComplete.rawValue) : .confirmedFocused }
            loggedLines.removeAll()
            let focusTimeoutRes = WindowTargeting.shared.performNativeZoom(capture: .captured(NativeZoomTargetSnapshot(pid: 500, windowID: 101, expectedRect: nil)))
            check(focusTimeoutRes == .cannotComplete(.axWindowMenu, axError: AXError.cannotComplete.rawValue)
                  && fake.menuActionCalls.isEmpty
                  && loggedLines.contains(where: { $0.contains("axErr=-25204") }),
                  "Stage 4 #10b-A: failed final AXFocusedWindow (-25204) must return cannotComplete(-25204) and log axErr=-25204 (got \(focusTimeoutRes), logs=\(loggedLines))")

            // Case B: AXError.invalidUIElement (-25202) on final focus read
            fake.verifyFocusCount = 0
            fake.onVerifyFocus = { _, n in n == 2 ? .failed(AXError.invalidUIElement.rawValue) : .confirmedFocused }
            loggedLines.removeAll()
            let focusInvalidRes = WindowTargeting.shared.performNativeZoom(capture: .captured(NativeZoomTargetSnapshot(pid: 500, windowID: 101, expectedRect: nil)))
            check(focusInvalidRes == .targetChanged
                  && fake.menuActionCalls.isEmpty
                  && loggedLines.contains(where: { $0.contains("axErr=-25202") }),
                  "Stage 4 #10b-B: invalidUIElement (-25202) on final AXFocusedWindow must log raw axErr=-25202 (got \(focusInvalidRes), logs=\(loggedLines))")

            // Case C: Verified identity mismatch (.notFocused) still logs target_changed axErr=n/a
            fake.verifyFocusCount = 0
            fake.onVerifyFocus = { _, n in n == 2 ? .notFocused : .confirmedFocused }
            loggedLines.removeAll()
            let focusMismatchRes = WindowTargeting.shared.performNativeZoom(capture: .captured(NativeZoomTargetSnapshot(pid: 500, windowID: 101, expectedRect: nil)))
            check(focusMismatchRes == .targetChanged
                  && fake.menuActionCalls.isEmpty
                  && loggedLines.contains(where: { $0.contains("result=target_changed axErr=n/a") }),
                  "Stage 4 #10b-C: verified identity mismatch must log target_changed axErr=n/a (got \(focusMismatchRes), logs=\(loggedLines))")
            fake.onVerifyFocus = nil
        }

        // 7. Press-onset capture carried end-to-end across long >315ms 1F press & legacy routes (#3)
        do {
            let engine = GestureEngine.shared
            var receivedCaptures: [NativeZoomCapture] = []
            ActionExecutor.shared.testNativeZoomHandler = { cap in receivedCaptures.append(cap) }
            defer {
                ActionExecutor.shared.testNativeZoomHandler = nil
                WindowTargeting.shared.testNativeZoomCaptureOverride = nil
                engine.stopOfflineTestSession()
            }

            let snapA = NativeZoomTargetSnapshot(pid: 700, windowID: 1111, expectedRect: nil)
            let snapB = NativeZoomTargetSnapshot(pid: 700, windowID: 2222, expectedRect: nil)

            // 7a. Long continuous 1F press (>315ms) with repeated stage-1 after focus moved to B:
            // MUST retain press-onset snapA (1111), NEVER overwrite with snapB (2222)!
            var cfg = GlideConfig()
            cfg.gestures = GlideConfig.gestures(from: [
                GestureRule(fingers: 1, direction: .click, zone: .topLeft, action: .nativeZoom),
                GestureRule(fingers: 1, direction: .forceClick, zone: .bottomRight, action: .toggleFullscreen),
            ])
            cfg.edgeControls.enabled = false
            cfg.trackPoint.enabled = false
            Settings.shared.apply(cfg)
            engine.startOfflineTestSession()
            let gen = TouchTracker.currentBridgeGeneration()
            let ctx = UnsafeMutableRawPointer(bitPattern: UInt(gen))
            var p = GLDTouchPoint(identifier: 1, state: 4, x: 0.05, y: 0.95, vx: 0, vy: 0, size: 1, pressure: 50)
            let t0 = ProcessInfo.processInfo.systemUptime
            glideMTCallback(&p, 1, t0, t0, 0, GLDTFrameInfo(), ctx)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            // Earliest press onset captures snapA
            engine.recordDiscretePressZoomCapture(.captured(snapA), at: t0 + 0.005)
            // Focus shifts to snapB; repeated stage 1 arrives at +350ms (> old 300ms heuristic!)
            WindowTargeting.shared.testNativeZoomCaptureOverride = { .captured(snapB) }
            engine.recordDiscretePressZoomCapture(.captured(snapB), at: t0 + 0.355)
            if let f = TouchTracker.discreteFrame(at: t0 + 0.005)?.frame {
                engine.applyDiscreteInput(.pressure(stage: 1, behavior: .primary), at: t0 + 0.006, frame: f)
                engine.applyDiscreteInput(.pressure(stage: 1, behavior: .primary), at: t0 + 0.355, frame: f)
                engine.applyDiscreteInput(.mouseUp(secondary: false), at: t0 + 0.380, frame: f)
            }
            check(receivedCaptures == [.captured(snapA)],
                  "Stage 4 #3a: long 1F press (>315ms) with repeated stage-1 must retain snapA, NEVER switch to snapB (got \(receivedCaptures))")
            glideMTCallback(nil, 0, t0 + 0.40, t0, 0.40, GLDTFrameInfo(), ctx)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))

            // 7a-2. Mouse-down arrives BEFORE the first raw MT frame (unkeyed snapA), then MT frame arrives
            // + focus shifts to snapB + pressure/pressOnset run -> MUST bind & dispatch snapA (1111), NEVER snapB (2222)!
            engine.stopOfflineTestSession()
            engine.startOfflineTestSession()
            let genPre = TouchTracker.currentBridgeGeneration()
            let ctxPre = UnsafeMutableRawPointer(bitPattern: UInt(genPre))
            receivedCaptures.removeAll()
            WindowTargeting.shared.testNativeZoomCaptureOverride = { .captured(snapA) }
            let tPre = ProcessInfo.processInfo.systemUptime - 0.005
            check(TouchTracker.discreteFrame(at: tPre) == nil && TouchTracker.physicalSessionKey(at: tPre) == nil,
                  "Stage 4 #3a-2 setup: mouse-down must precede the first raw MT frame")
            // Mouse-down happens before ANY raw MT frame exists for the new session (stores unkeyed snapA).
            engine.ensureDiscretePressZoomCapture(at: tPre)
            // Focus shifts to snapB before the first raw MT frame lands.
            WindowTargeting.shared.testNativeZoomCaptureOverride = { .captured(snapB) }
            let tFrame = ProcessInfo.processInfo.systemUptime
            var pPre = GLDTouchPoint(identifier: 2, state: 4, x: 0.05, y: 0.95, vx: 0, vy: 0, size: 1, pressure: 50)
            glideMTCallback(&pPre, 1, tFrame, tFrame, 0, GLDTFrameInfo(), ctxPre)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            // Pressure observer arrives after frame, then pressOnset & mouseUp correlate to frame.
            engine.ensureDiscretePressZoomCapture(at: tFrame + 0.002)
            let fPre = TouchTracker.discreteFrame(at: tFrame + 0.002)?.frame
            check(fPre != nil, "Stage 4 #3a-2 setup: correlated frame must exist after first MT frame")
            if let fPre {
                engine.applyDiscreteInput(.pressure(stage: 1, behavior: .primary), at: tFrame + 0.002, frame: fPre)
                engine.applyDiscreteInput(.mouseUp(secondary: false), at: tFrame + 0.020, frame: fPre)
            }
            check(receivedCaptures == [.captured(snapA)],
                  "Stage 4 #3a-2: mouse-down before first raw MT frame must bind snapA to correlated frame and NEVER dispatch snapB (got \(receivedCaptures))")
            glideMTCallback(nil, 0, tFrame + 0.03, tFrame, 0.03, GLDTFrameInfo(), ctxPre)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))

            // 7a-3. Even if BOTH mouse-down AND pressure observer arrived before the first MT frame
            // (after a prior session closed), pressOnset correlation must bind unkeyed snapA instead of sampling snapB!
            engine.stopOfflineTestSession()
            engine.startOfflineTestSession()
            let genPre2 = TouchTracker.currentBridgeGeneration()
            let ctxPre2 = UnsafeMutableRawPointer(bitPattern: UInt(genPre2))
            receivedCaptures.removeAll()
            WindowTargeting.shared.testNativeZoomCaptureOverride = { .captured(snapA) }
            let tPre2 = ProcessInfo.processInfo.systemUptime - 0.005
            check(TouchTracker.discreteFrame(at: tPre2) == nil && TouchTracker.physicalSessionKey(at: tPre2) == nil,
                  "Stage 4 #3a-3 setup: mouse-down + pressure must precede first raw MT frame")
            engine.ensureDiscretePressZoomCapture(at: tPre2) // mouse-down (unkeyed snapA)
            WindowTargeting.shared.testNativeZoomCaptureOverride = { .captured(snapB) }
            engine.ensureDiscretePressZoomCapture(at: tPre2 + 0.001) // pressure before MT frame (keeps unkeyed snapA)
            let tFrame2 = ProcessInfo.processInfo.systemUptime
            var pPre2 = GLDTouchPoint(identifier: 3, state: 4, x: 0.05, y: 0.95, vx: 0, vy: 0, size: 1, pressure: 50)
            glideMTCallback(&pPre2, 1, tFrame2, tFrame2, 0, GLDTFrameInfo(), ctxPre2)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            let fPre2 = TouchTracker.discreteFrame(at: tFrame2)?.frame
            check(fPre2 != nil, "Stage 4 #3a-3 setup: correlated frame must exist after first MT frame")
            if let fPre2 {
                engine.applyDiscreteInput(.pressure(stage: 1, behavior: .primary), at: tFrame2 + 0.001, frame: fPre2)
                engine.applyDiscreteInput(.mouseUp(secondary: false), at: tFrame2 + 0.020, frame: fPre2)
            }
            check(receivedCaptures == [.captured(snapA)],
                  "Stage 4 #3a-3: mouse-down + pressure before first MT frame must bind snapA on pressOnset and NEVER dispatch snapB (got \(receivedCaptures))")
            glideMTCallback(nil, 0, tFrame2 + 0.03, tFrame2, 0.03, GLDTFrameInfo(), ctxPre2)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            engine.stopOfflineTestSession()

            // 7b. Legacy 3F Click + delayed Force Click (.nativeZoom) + closed session missing down capture fails closed!
            receivedCaptures.removeAll()
            var cfgLegacy = GlideConfig()
            cfgLegacy.gestures = GlideConfig.gestures(from: [
                GestureRule(fingers: 3, direction: .click, action: .nativeZoom),
                GestureRule(fingers: 3, direction: .forceClick, zone: .any, action: .nativeZoom),
            ])
            cfgLegacy.edgeControls.enabled = false
            cfgLegacy.trackPoint.enabled = false
            Settings.shared.apply(cfgLegacy)
            engine.startOfflineTestSession()
            let genL = TouchTracker.currentBridgeGeneration()
            let ctxL = UnsafeMutableRawPointer(bitPattern: UInt(genL))
            let pts3 = [
                GLDTouchPoint(identifier: 10, state: 4, x: 0.42, y: 0.50, vx: 0, vy: 0, size: 1),
                GLDTouchPoint(identifier: 11, state: 4, x: 0.50, y: 0.50, vx: 0, vy: 0, size: 1),
                GLDTouchPoint(identifier: 12, state: 4, x: 0.58, y: 0.50, vx: 0, vy: 0, size: 1),
            ]
            let tL1 = ProcessInfo.processInfo.systemUptime
            pts3.withUnsafeBufferPointer { buf in glideMTCallback(buf.baseAddress, 3, tL1, tL1, 0, GLDTFrameInfo(), ctxL) }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            engine.processClick(fingerCount: 3, downUptime: tL1 + 0.005,
                                sessionBridgeGeneration: genL, sessionStartUptime: tL1,
                                cx: 0.50, cy: 0.50, capturedZoom: .captured(snapA))
            WindowTargeting.shared.testNativeZoomCaptureOverride = { .captured(snapB) }
            engine.flushPendingClick(at: tL1 + 0.020, sessionBridgeGeneration: genL, sessionStartUptime: tL1)
            check(receivedCaptures == [.captured(snapA)],
                  "Stage 4 #3b: legacy 3F Click release must carry press-onset snapA")
            glideMTCallback(nil, 0, tL1 + 0.03, tL1, 0.03, GLDTFrameInfo(), ctxL)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))

            // Closed legacy session WITH stored down capture -> delayed stage 2 inherits snapA!
            receivedCaptures.removeAll()
            let tL2 = ProcessInfo.processInfo.systemUptime + 0.05
            pts3.withUnsafeBufferPointer { buf in glideMTCallback(buf.baseAddress, 3, tL2, tL2, 0, GLDTFrameInfo(), ctxL) }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            engine.processClick(fingerCount: 3, downUptime: tL2 + 0.005,
                                sessionBridgeGeneration: genL, sessionStartUptime: tL2,
                                cx: 0.50, cy: 0.50, capturedZoom: .captured(snapA))
            glideMTCallback(nil, 0, tL2 + 0.02, tL2, 0.02, GLDTFrameInfo(), ctxL)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            engine.processForceClick(fingerCount: 3, eventUptime: tL2 + 0.010,
                                     sessionBridgeGeneration: genL, sessionStartUptime: tL2,
                                     cx: 0.50, cy: 0.50, capturedZoom: .captureFailed)
            check(receivedCaptures == [.captured(snapA)],
                  "Stage 4 #3c: legacy 3F delayed Force Click must inherit stored press-onset snapA")

            // Closed legacy session WITHOUT stored down capture -> MUST fail closed (.captureFailed), NEVER .resolveAtDispatch!
            receivedCaptures.removeAll()
            let tL3 = ProcessInfo.processInfo.systemUptime + 0.10
            pts3.withUnsafeBufferPointer { buf in glideMTCallback(buf.baseAddress, 3, tL3, tL3, 0, GLDTFrameInfo(), ctxL) }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            glideMTCallback(nil, 0, tL3 + 0.02, tL3, 0.02, GLDTFrameInfo(), ctxL)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            // Session B now active
            let tL4 = ProcessInfo.processInfo.systemUptime + 0.15
            pts3.withUnsafeBufferPointer { buf in glideMTCallback(buf.baseAddress, 3, tL4, tL4, 0, GLDTFrameInfo(), ctxL) }
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            engine.processForceClick(fingerCount: 3, eventUptime: tL3 + 0.008,
                                     sessionBridgeGeneration: genL, sessionStartUptime: tL3,
                                     cx: 0.50, cy: 0.50, capturedZoom: .resolveAtDispatch)
            check(receivedCaptures == [.captureFailed],
                  "Stage 4 #3d: closed legacy session missing down capture must fail closed (.captureFailed), got \(receivedCaptures)")
            engine.stopOfflineTestSession()
        }

        // 8. Validate the ACTUAL literal YAML block shipped in docs/stage1-4-manual-acceptance.md (#9)
        do {
            let repoRoot = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent() // App
                .deletingLastPathComponent() // Sources
                .deletingLastPathComponent() // repo root
            let docURL = repoRoot.appendingPathComponent("docs/stage1-4-manual-acceptance.md")
            let docText = try? String(contentsOf: docURL, encoding: .utf8)
            check(docText != nil, "Stage 4 #9: tracked docs/stage1-4-manual-acceptance.md must be readable at \(docURL.path)")
            if let docText,
               let startRange = docText.range(of: "```yaml\n"),
               let endRange = docText.range(of: "\n```", range: startRange.upperBound..<docText.endIndex) {
                let literalYAML = String(docText[startRange.upperBound..<endRange.lowerBound])
                guard let sampleParsed = GlideConfigParser.parse(yaml: literalYAML) else {
                    check(false, "Stage 4 #9: shipped manual acceptance YAML block failed to parse")
                    return
                }
                check(WindowTargetingMode(rawValue: sampleParsed.preferences.windowTargeting) == .focusedThenCursor,
                      "Stage 4 #9: shipped window_targeting must parse cleanly to .focusedThenCursor (got '\(sampleParsed.preferences.windowTargeting)')")
                let cursorVariantYAML = literalYAML.replacingOccurrences(of: "\"Focused Window First\"", with: "\"Window Under Cursor First\"")
                let cursorParsed = GlideConfigParser.parse(yaml: cursorVariantYAML)
                check(cursorParsed.flatMap { WindowTargetingMode(rawValue: $0.preferences.windowTargeting) } == .cursorThenFocused,
                      "Stage 4 #9: switching shipped window_targeting to cursor-first must parse to .cursorThenFocused")
                let sampleRules = sampleParsed.toRules().map(Settings.normalizedRule)
                check(sampleRules.count == 9 && sampleRules.allSatisfy(\.isEnabled) && sampleRules.allSatisfy(\.isActive),
                      "Stage 4 #9: all 9 shipped manual acceptance rules (including 2F Force Click zone: any) must be enabled & active")
            } else {
                check(false, "Stage 4 #9: could not extract fenced ```yaml block from docs/stage1-4-manual-acceptance.md")
            }
        }

        // 9. Live call in untrusted offline test process safely returns .permissionDenied without crashing
        if !ControlAccess.hasGlobalControl {
            check(WindowTargeting.shared.performNativeZoom() == .permissionDenied,
                  "Stage 4: live performNativeZoom without AX trust must safely return permissionDenied")
        }

        print("[TEST-DISCRETE] Stage 4 nativeZoom model, YAML, dispatch, backend replays (#1-#10) & shipped acceptance sample passed.")
    }

    @MainActor
    private static func verifyTrackPointFrames(_ check: (Bool, String) -> Void) {
        // Offline raw input only. The engine is stopped and no platform event
        // taps, haptics, actions or persistent settings are needed.
        var config = GlideConfig()
        config.gestures = []
        config.edgeControls.enabled = false
        config.surfaceFeel.enabled = false
        config.trackPoint.hapticFeedback = false
        config.trackPoint.activationDelay = 0.5
        Settings.shared.apply(config)
        TouchTracker.resetGlobalMTState()
        let controller = TrackPointController.shared
        let context = UnsafeMutableRawPointer(bitPattern: UInt(TouchTracker.currentBridgeGeneration()))
        let a = GLDTouchPoint(identifier: 5, state: 4, x: 0.05, y: 0.08, vx: 0, vy: 0, size: 1)
        let b = GLDTouchPoint(identifier: 8, state: 4, x: 0.65, y: 0.70, vx: 0, vy: 0, size: 1)
        var c = b
        c.identifier = 9

        var sessionStart: TimeInterval?
        func send(_ timestamp: TimeInterval, _ contacts: [GLDTouchPoint]) {
            let start = sessionStart ?? ProcessInfo.processInfo.systemUptime
            contacts.withUnsafeBufferPointer { buffer in
                glideMTCallback(buffer.baseAddress, Int32(buffer.count), timestamp, start, 0, GLDTFrameInfo(), context)
            }
            sessionStart = contacts.isEmpty ? nil : start
        }
        func drain() {
            var delivered = false
            DispatchQueue.main.async { delivered = true }
            let limit = Date(timeIntervalSinceNow: 1)
            while !delivered && Date() < limit {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.002))
            }
            check(delivered, "Raw input must reach the main queue")
        }

        func replay(_ frames: (TimeInterval, [GLDTouchPoint])...) {
            for (timestamp, contacts) in frames { send(timestamp, contacts) }
            drain()
        }

        // All these frames can be waiting on main at once. ID reuse across
        // the lift is legal, and the short gap is measured on the device.
        replay((1, [a]), (1.1, []), (1.2, [a]), (1.71, [a]))
        check(controller.isEngaged, "Double tap followed by a held contact must engage, including inside the palm margin")
        replay((1.8, []))
        check(!controller.isEngaged, "All-up must release the pointer")
        replay((2, [a]), (2.4, []), (2.5, [b]), (3.1, [b]))
        check(!controller.isEngaged, "A long first tap must fail even when all frames are dequeued together")
        replay((3.2, []), (4, [a]), (4.1, []), (4.6, [b]), (5.2, [b]))
        check(!controller.isEngaged, "Late second tap must start a new sequence")
        replay((5.3, []), (5.4, [a]), (5.45, []), (5.5, [a]), (5.55, [b]), (5.9, [b]))
        check(!controller.isClaimingSession, "A moving or replaced second contact must cancel the hold")
        replay((5.95, []), (6, [a]), (6.1, []), (6.2, [b]))
        check(controller.reservesHold, "A timely second tap must own the hold")
        send(6.3, [b]) // Already in flight under the old mode.
        config.trackPoint.activationMode = "two_finger_hold"
        Settings.shared.apply(config)
        replay((6.4, [a, b]))
        check(!controller.isClaimingSession, "Changing mode must discard queued frames and the previous physical session")
        replay((6.5, []))

        replay((7, [a]), (7.01, [a, b]), (7.2, [b, a]), (7.52, [a, b]), (7.54, [b, a]), (7.6, [b]))
        check(controller.isEngaged && TouchTracker.trackPointAnchoredID == b.identifier,
              "Reordered original pair must engage the surviving finger")
        replay((7.7, []), (8, [a, b]), (8.6, [c]))
        check(!controller.isEngaged, "An unrelated survivor must never drive the pointer")
        replay((8.7, []), (9, [a, b]), (9.1, [a, b, c]), (9.2, []), (10, [a, b]), (10.6, [a]))
        check(controller.isEngaged, "A direct 2→3→0 cancellation must allow the very next pair, even if its timer is queued")
        replay((10.7, []), (11, [a, b]), (11.1, [b]))
        check(!controller.isEngaged, "An early lift must cancel")
        replay((11.2, []), (12, [a, b]), (12.6, [a, c]), (12.7, [a]))
        check(!controller.isEngaged, "Replacing an armed pair member must cancel")
        replay((12.8, []))

        // Run the readiness timer before delivering a lift acquired too early.
        let lateArrival = ProcessInfo.processInfo.systemUptime
        controller.ingest(first: TrackPointSample(a), second: TrackPointSample(b), contacts: 2,
                          timestamp: 12.8, arrival: lateArrival - 1, sessionStart: lateArrival)
        drain()
        controller.ingest(first: TrackPointSample(b), second: nil, contacts: 1,
                          timestamp: 12.81, arrival: lateArrival, sessionStart: lateArrival)
        check(!controller.isEngaged, "A delayed pre-deadline lift must not engage an already armed pair")
        controller.ingest(first: nil, second: nil, contacts: 0, timestamp: 12.82,
                          arrival: lateArrival, sessionStart: lateArrival)

        // Peeling finger rolls slightly while lifting after arming; stationary survivor must still engage.
        var peelingA = a
        peelingA.x += 0.04
        replay((12.81, [a, b]), (13.33, [a, b]), (13.36, [peelingA, b]), (13.40, [b]))
        check(controller.isEngaged && TouchTracker.trackPointAnchoredID == b.identifier,
              "One finger peeling away after arming must engage its stationary partner")
        replay((13.45, []))

        // Double-tap & hold with brief fingertip roll during second-tap landing settle must still engage.
        config.trackPoint.activationMode = "double_tap_hold"
        config.trackPoint.activationDelay = 0.2
        Settings.shared.apply(config)
        var settledA = a
        settledA.y += 0.022 // 0.022 * 0.625 = 0.01375 <= 2 * 0.012 settle radius
        replay((13.50, [a]), (13.58, []), (13.68, [a]), (13.71, [settledA]), (13.90, [settledA]))
        check(controller.isEngaged, "Slight fingertip roll on second-tap landing must settle and engage")
        replay((13.95, []))
        config.trackPoint.activationMode = "two_finger_hold"
        config.trackPoint.activationDelay = 0.5
        Settings.shared.apply(config)

        var edgeFinger = a
        edgeFinger.x = 0.02
        edgeFinger.y = 0.5
        config.edgeControls.enabled = true
        Settings.shared.apply(config)
        replay((12.9, [edgeFinger, b]), (13.41, [edgeFinger]))
        check(controller.isEngaged && EdgeControlsController.shared.activeEdge == nil,
              "The surviving pointer finger must not also open an edge control")
        replay((13.5, []))

        var center = edgeFinger
        center.x = 0.5
        replay((13.6, [center]))
        replay((13.65, [edgeFinger]))
        check(EdgeControlsController.shared.activeEdge == nil, "A rejected center contact cannot enter the edge by sliding")
        replay((13.7, []), (13.8, [edgeFinger]))
        check(EdgeControlsController.shared.activeEdge == .left, "A new landing at the edge can reuse the rejected ID")
        replay((13.9, []))

        // A completely stationary device need not publish another frame.
        config.edgeControls.enabled = false
        config.trackPoint.activationMode = "double_tap_hold"
        config.trackPoint.activationDelay = 0.02
        Settings.shared.apply(config)
        replay((14, [a]), (14.08, []), (14.2, [b]))
        let timeout = Date(timeIntervalSinceNow: 1)
        while !controller.isEngaged && Date() < timeout {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
        }
        check(controller.isEngaged, "The stationary second tap must engage from its timer")
        replay((14.5, []))
        check(!controller.isEngaged, "A timer-driven hold must release on the terminal frame")
        replay((15, [a]), (15.08, []), (15.2, [a]))
        controller.engineWillStop()
        TouchTracker.resetGlobalMTState()
        send(15.8, [a]) // Queued callback from the old generation.
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        check(!controller.isClaimingSession && !controller.reservesFirstTap,
              "Stop must retire timers and stale raw callbacks")
        print("[TEST-DISCRETE] Raw TrackPoint double-tap and two-finger activation, cancellation and mode switches passed.")
    }
}

@main
struct GestureApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    init() {
        if CommandLine.arguments.contains("--test-permissions") {
            ControlAccess.verify()
            exit(0)
        }
        if CommandLine.arguments.contains("--test-discrete-gestures") {
            AppDelegate.runDiscreteGestureVerification()
            exit(0)
        }
        if !CommandLine.arguments.contains(where: { $0.hasPrefix("--test-") }) { GlideConfigStore.shared.load() }
    }

    @StateObject private var preferencesStore = PreferencesStore.shared
    @StateObject private var engineBridge = EngineBridge.shared

    var body: some Scene {
        MenuBarExtra("Glide", systemImage: "hand.draw") {
            MenuBarView()
                .environmentObject(preferencesStore)
                .environmentObject(engineBridge)
        }
        .menuBarExtraStyle(.menu)

        SwiftUI.Settings { EmptyView() }
            .commands {
                CommandGroup(replacing: .appSettings) {
                    Button(L("Open Preferences…", "打开偏好设置…")) {
                        PreferencesWindowController.shared.show()
                    }
                    .keyboardShortcut(",", modifiers: .command)
                }
            }
    }
}
import SwiftUI
import Cocoa
import Combine
import ApplicationServices

/// Connects the SwiftUI App lifecycle to the background engine and handles sleep/wake logic.
@MainActor
final class EngineBridge: ObservableObject {
    static let shared = EngineBridge()
    private init() {}

    @Published var isEnabled = true {
        didSet { refreshAccess() }
    }
    @Published private(set) var access = ControlAccess.unknown
    @Published private(set) var status = ControlAccess.Status.needsAccess
    private var settingsObserver: NSObjectProtocol?

    private var sleepObserver: NSObjectProtocol?
    private var wakeObservers: [NSObjectProtocol] = []
    private var accessibilityActiveObserver: NSObjectProtocol?
    private var accessibilityPollTimer: Timer?
    private var tapHealthTimer: Timer?
    /// User's toggle state captured at sleep so wake can restore it instead of
    /// force-enabling gestures the user had switched off.
    private var enabledBeforeSleep = true
    /// Whether sleep is what disabled the engine, so `enabledBeforeSleep` is only
    /// written once per sleep and still means the user's own choice on wake.
    private var suspendedForSleep = false
    private var started = false

    func startEngine() {
        guard !started else { return }
        started = true

        refreshAccess()
        startAccessibilityMonitoring()

        // Global keyboard-shortcut bindings (independent of the trackpad event tap).
        HotkeyManager.shared.reload()

        // Stop/restart around sleep-wake cycle (trackpad hardware reinits after wake)
        let ws = NSWorkspace.shared.notificationCenter
        sleepObserver = ws.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                GlideConfigStore.shared.flushPendingSave()
                // macOS can announce sleep more than once without a wake in between.
                // Capturing the toggle again on the second announcement would record
                // the suspended state as the user's preference, and the engine would
                // then stay off for good after waking.
                guard !self.suspendedForSleep else {
                    NSLog("[App] Sleep — already suspended, keeping preference \(self.enabledBeforeSleep)")
                    return
                }
                NSLog("[App] Sleep — stopping engine")
                self.suspendedForSleep = true
                self.enabledBeforeSleep = self.isEnabled
                self.isEnabled = false
            }
        }
        // Both notifications are observed because neither is guaranteed for a given
        // wake, and a wake that goes unnoticed leaves the engine suspended for good.
        // Handling is idempotent, so being told twice costs one extra rebuild.
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            let observer = ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.handleWake()
                }
            }
            wakeObservers.append(observer)
        }
    }

    @MainActor
    private func handleWake() {
        // The trackpad is re-enumerated across sleep, so the haptic actuator
        // handle opened at launch can outlive the hardware it stood for and
        // haptics degrade to the weak system fallback. Re-acquire it whether
        // or not the engine is running: the handle goes stale the same way,
        // and re-enabling later would otherwise start on a dead one.
        HapticEngine.shared.reacquireAfterWake()

        // The engine is only suspended when sleep suspended it; a wake with no sleep
        // recorded still has to rebuild, because the device may have died anyway.
        let shouldRun = suspendedForSleep ? enabledBeforeSleep : isEnabled
        suspendedForSleep = false
        NSLog("[App] Wake — restoring engine (enabled: \(shouldRun))")

        guard shouldRun else {
            if isEnabled { isEnabled = false }
            return
        }
        if isEnabled {
            // Already the right value, so `didSet` cannot be relied on to do this.
            restartEngine()
        } else {
            isEnabled = true
        }
        verifyDeviceAfterWake(attemptsRemaining: 4)
    }

    @MainActor
    private func restartEngine() {
        GestureEngine.shared.stop()
        refreshAccess()
    }

    /// The wake notification arrives before the trackpad has necessarily come back,
    /// and a device acquired too early reports as started while never delivering a
    /// frame. So the device is checked over the seconds after a wake rather than
    /// trusted once, and rebuilt whenever it is not running.
    @MainActor
    private func verifyDeviceAfterWake(attemptsRemaining: Int) {
        guard attemptsRemaining > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { [weak self] in
            Task { @MainActor in
                guard let self, self.isEnabled, GestureEngine.shared.isRunning else { return }
                self.refreshAccess()
                self.verifyDeviceAfterWake(attemptsRemaining: attemptsRemaining - 1)
            }
        }
    }

    /// Re-read the OS grant on every transition. A grant alone is not evidence
    /// that the event ports were created or the trackpad opened successfully.
    func refreshAccess() {
        let current = ControlAccess.read()
        let engine = GestureEngine.shared
        let enabled = isEnabled && !suspendedForSleep
        if let recorder = StrokeRecorder.active {
            if !enabled || !current.canStart { recorder.cancel() }
            return
        }
        switch current.transition(enabled: enabled, running: engine.isRunning) {
        case .wait: break
        case .stop: engine.stop(cancelActions: !current.canStart)
        case .start: engine.start()
        case .checkHealth:
            engine.checkHealth()
            if !engine.inputManager.tapsReady { engine.stop(cancelActions: true) }
        }
        let state = current.status(enabled: enabled,
            taps: engine.isRunning && engine.inputManager.tapsReady,
            device: engine.isRunning && MultitouchBridge.shared.isDeviceRunning)
        if access != current { access = current }
        if status != state {
            status = state
            AppLogger.diagnostic("[Access] scope=\(current.scope.rawValue) post=\(current.canPost) listen=\(current.canListen) status=\(state)")
        }
        if current.canStart || !enabled {
            accessibilityPollTimer?.invalidate()
            accessibilityPollTimer = nil
        }
        // Retry a failed tap attachment as well as checking a running engine.
        if !enabled || !current.canStart {
            tapHealthTimer?.invalidate()
            tapHealthTimer = nil
        } else if tapHealthTimer == nil {
            let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refreshAccess() }
            }
            timer.tolerance = 5
            RunLoop.main.add(timer, forMode: .common)
            tapHealthTimer = timer
        }
    }

    private func startAccessibilityMonitoring() {
        // Keep both observers after a grant so revocation and later re-grants work.
        accessibilityActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refreshAccess() }
        }
        settingsObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == "com.apple.systempreferences" else { return }
            Task { @MainActor in self?.refreshAccess() }
        }
        if !access.canStart { watchGrant() }
    }

    /// Only poll during a short permission flow. Returning to Glide or leaving
    /// System Settings also triggers a fresh check after the timer has expired.
    func watchGrant() {
        accessibilityPollTimer?.invalidate()
        let deadline = ProcessInfo.processInfo.systemUptime + 60
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.refreshAccess()
                if ProcessInfo.processInfo.systemUptime >= deadline {
                    self.accessibilityPollTimer?.invalidate()
                    self.accessibilityPollTimer = nil
                }
            }
        }
        timer.tolerance = 0.25
        accessibilityPollTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func openControlSettings() {
        watchGrant()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func requestGlobalControl() {
        watchGrant()
        if !ControlAccess.hasGlobalControl {
            _ = ControlAccess.check(target: kAXTrustedCheckTargetAllApplications, prompt: true)
        } else if !CGPreflightPostEventAccess() {
            _ = CGRequestPostEventAccess()
        }
        refreshAccess()
    }

    deinit {
        accessibilityPollTimer?.invalidate()
        tapHealthTimer?.invalidate()
        if let observer = accessibilityActiveObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let settingsObserver { NSWorkspace.shared.notificationCenter.removeObserver(settingsObserver) }
        if let o = sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        for o in wakeObservers { NSWorkspace.shared.notificationCenter.removeObserver(o) }
    }
}
