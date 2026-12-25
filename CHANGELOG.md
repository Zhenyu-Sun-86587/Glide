# Changelog

## 2.8.1 · macOS 27.3+

- Match recorded strokes with bounded tilt correction and elastic alignment. Simple loops can start at different points. Existing templates still work.
- Allow smaller, quicker and slower custom strokes, up to 3.5 seconds. Give two fingers more time to land and lift together without changing the timing of built-in gestures.
- Save the template immediately and show whether the binding has an action. Test a saved stroke without overwriting it. Preview warns about common conflicts with other drawing rules.
- Exercise live edits and varied strokes in the gesture suite. An independent [shape comparison](Verification/StrokeVariation/main.swift) covers 2,400 synthetic variations and their reversals.

## 2.8.0 · macOS 27.3+

- Record one- or two-finger strokes in Preferences → Gestures. Preview the trace and test it without firing an action. Saved rules store only the normalized shape in the local configuration.
- Match at lift, respecting direction, modifier, app and window filters. Eligible circles and polylines have priority. Ambiguous recordings are ignored.
- Accept smaller circles, slight ovals, near-complete loops and some variation in finger spacing. Keep rejection of swipes, pinches, twists and double loops in the built-in circle recognizer.
- Preserve polyline directions when decoding Codable rules.

## 2.7.2 · macOS 27.3+

- Adopted macOS 27.3 target-specific access checks. Glide distinguishes selected apps from global control and requests access only after a user action.
- Added bilingual controls for individual app access, system-wide control, event posting and listener health in setup and General. Menu scans and menu commands check the actual target app.
- Verify the event taps and trackpad before reporting that gestures are ready. Recheck after permission changes and wake without undoing a manual pause.
- Requires macOS 27.3 or later. Users on 27.0–27.2 should stay on 2.7.1.

## 2.7.1 · macOS 27 fork

- Fixed a regression that blocked native three-finger dragging even when Glide had no matching click or force-click rule. Glide now checks the finger count, modifiers, app, window state and force-click zone before taking a press.
- Mouse releases are suppressed only for a corresponding mouse down handled by Glide. Changing a rule during a native drag no longer steals its release.

## 2.7.0 · macOS 27 fork

- Added clockwise and counterclockwise circles for one or two fingers. Parallel movement of the pair traces a loop, while turning the fingers around their midpoint still uses the rotation rules.
- Added a two-to-five-segment polyline editor with directional arrows and animated previews. Matching on lift lets short and long paths coexist.
- Drawing rules are opt-in and support the existing app and window filters, modifiers, custom feedback and YAML import/export. See the [drawing guide](docs/13-drawing-gestures.md).

## 2.6.0 · macOS 27 fork

- Integrated upstream 2.5.0 with the Stage 1–5 gesture recognizers, native zoom, middle click, corner zones, TrackPoint and English / Simplified Chinese preferences.
- Added independent actions for each half of a trackpad edge. The existing 12 mm default, landing rules and corner exclusions remain in effect.
- Added pressure thresholds for three to five fingers, click cancellation on long presses, pressure and swipe build-up, per-rule intensity, window snap feedback and actuator recovery after sleep.
- Exposed the upstream experimental Surface Feel panel. Ten textures and optional sound are available. The feature is off by default.
- Moved window thumbnails to ScreenCaptureKit, adopted native glass and reduced background preview work. Preferences release their content on close.
- Preserve the original configuration on first upgrade, write exports atomically and restore previous settings if an import cannot be saved.
- Update checks now use this fork. Users of earlier builds should download this release manually once.

## 2.5.0

### Haptics

- Upgraded classic haptic patterns (Soft Tick, Tap, Knock, Heavy Impact, Double Tap,
  Triple Buzz, Rising, Falling, and Heartbeat) to custom synthesized waveforms on supported
  Force Touch trackpads, while preserving pulse steps as fallback on older pads.
- Added a **Deep Thunk** haptic pattern: a strong tap followed by a softer
  medium tap 50 ms later, a single damped thud distinct from the rising/falling
  arcs and the heartbeat.
- Added a **Window Snap** haptic event. Magnetic snaps now get their own
  signature category (default: knock) instead of sharing the generic window
  action feel.
- Click and Force Click haptics now dynamically scale intensity with the
  configured pressure threshold in Tuning (Click firmness: the click's own haptic is driven
  linearly harder, up to the Taptic Engine's maximum gain, as firmness rises;
  Force depth: Tap → Knock → Heavy Impact), with live tactile preview when
  scrubbed in Preferences.
- Added a **haptic strength slider** for every pattern and feature event in
  Tuning, mapped to felt strength rather than raw amplitude.
- Pressing toward a click threshold now scrubs a rising **pressure
  build-up**, and swipes build up with travel — both land on the gesture's
  hit. Releasing a click plays a mechanical **click back** sized from the
  press.
- When Glide plays its own click haptics, the trackpad's system click
  sound/vibration is muted, so the two never overlap.
- **Fixed**: haptics turning weak after the Mac wakes from sleep (closing
  and reopening the lid). Glide now re-establishes its connection to the
  Taptic Engine on wake instead of needing a relaunch.

### Gestures

- **Split Edge Controls**: each edge can host two different actions, one per
  half — for example the bottom edge does Volume on one side and Brightness
  on the other. Setups with a single action per edge keep working unchanged.
- Force Click no longer re-fires continuously while held; the state latches
  until the fingers lift.

### Preferences

- Redesigned window with a sidebar (Actions / Trackpad / General) and an
  on/off status dot for each feature that has a master switch.
- Preference pages standardized on a shared kit; the window no longer holds
  its full view tree (~14 MB) in memory after being closed.

## 2.4.0

### Gestures

- Added individual enable/disable toggle switches for each gesture.
- Disabled gestures are retained in configuration and YAML exports without matching trackpad events.
- Integrated switches directly into the gesture list rows and the gesture detail editor in Preferences.

## 2.3.0

Performance release. The app switcher used to be the most expensive thing Glide
did; it is now roughly seven times cheaper, and the app wakes the CPU far less
when you are not touching the trackpad.

### App switcher CPU

Holding a swipe through the switcher was measured at about **67 ms of CPU per
selection step** with five apps open — well over half a core for as long as the
swipe lasted, and worse the more apps you had running. It is now about
**9.5 ms per step**.

The cause was SwiftUI spring animations on the panel. A spring re-renders the
view it is attached to on every display frame for as long as it runs, and
selection steps arrive every 100 ms (`appSwitcherDebounce`) while a spring takes
roughly 500 ms to settle — so the curves overlapped and the panel re-laid out
continuously for the whole gesture. One of those springs was attached to the
entire panel, so it animated the layout of the app rail, the window shelf, every
card, and the glass measurement together.

Shortening the curves did not help, because the cost is per animated layout
pass rather than per second of animation. Removing them did.

- Selection now applies instantly, as the system ⌘-Tab panel and AltTab both do.
  Cards still scale when selected; the change just is not tweened.
- **New setting: Preferences → App Switcher → Presentation → "Animate
  selection"**, off by default.
  Turn it on to get the springs back, at roughly double the CPU per step.
  Accessibility's *Reduce Motion* still disables them regardless.

Also in the switcher:

- Glass slab frames are snapped to whole points. They were arriving from a
  SwiftUI `GeometryReader` mid-animation carrying values like
  `160.44298885476712`, changing in the low bits every layout pass, and each
  distinct frame made the WindowServer rebuild its glass.
- The window shelf's glass view is now reused and hidden rather than destroyed
  and rebuilt. It appears and disappears whenever the selection crosses between
  a single-window app and a multi-window one, which is most steps, and building
  an `NSGlassEffectView` makes the WindowServer stand up a whole glass surface.
- Rail icons are rasterised once per app and cached. Every open previously
  redrew a 320x320 bitmap for every running app, synchronously, before the panel
  could appear.

### Battery

- The event-tap health check was a 5 second repeating timer created once at
  launch and never invalidated — about 17,000 wake-ups a day, and it kept firing
  even with gestures switched off or the machine asleep. It now lives and dies
  with the gesture engine and runs every 30 seconds with generous slack, so
  macOS can fold it into a wake it was already making.
- The Accessibility permission poll no longer runs forever. It polls briskly for
  the first minute after launch, then stops; a later grant is still picked up by
  the existing `didBecomeActive` observer.
- The TrackPoint's 120 Hz cursor timer now suspends itself while your finger
  rests inside the dead zone and resumes the moment you push back out. A steady
  push is unaffected, so the cursor still glides without depending on new
  frames.
- The global mouse-up handler no longer schedules main-queue work on every click
  system-wide while the engine is stopped.

Idle CPU with the engine running and no input measures 0.07%.
