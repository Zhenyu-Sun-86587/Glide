import Cocoa

final class GestureRuleResolver {
    
    static func bestRule(
        fingers: Int,
        direction: GestureDirection,
        speed: GestureSpeed = .normal,
        modifiers: CapturedModifiers
    ) -> GestureRule? {
        let matching = self.matchingRules(fingers: fingers, direction: direction, modifiers: modifiers)
        return bestRuleMatch(in: matching, speed: speed)
    }

    static func matchingRules(
        fingers: Int,
        direction: GestureDirection,
        modifiers: CapturedModifiers,
        bundleIDOverride: String? = nil,
        windowStateOverride: (isFullscreen: Bool, isMaximized: Bool)? = nil
    ) -> [GestureRule] {
        // The HID tap also resolves presses. Don't query the foreground app
        // or its accessibility tree for unbound or unconditional gestures.
        let candidates = Settings.shared.rules.filter { rule in
            rule.fingers == fingers
                && ruleDirection(rule.direction, matchesActual: direction)
                && !rule.isKeyboardBinding && rule.isActive
                && modifiers.matches(rule.modifierFilter)
        }
        guard candidates.contains(where: { $0.windowStateFilter != .any || $0.appFilter?.isEmpty == false })
        else { return candidates }
        let bid = bundleIDOverride ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let appRules = candidates.filter { matchesAppFilter($0, bundleID: bid) }
        guard appRules.contains(where: { $0.windowStateFilter != .any }) else { return appRules }
        let isFullscreen = windowStateOverride?.isFullscreen ?? WindowTargeting.shared.isFrontmostWindowFullscreen()
        let isMaximized  = windowStateOverride?.isMaximized ?? WindowTargeting.shared.isFrontmostWindowMaximized()
        return appRules.filter { matchesWindowState($0, isFullscreen: isFullscreen, isMaximized: isMaximized) }
    }

    /// Evaluates window-state and app-filter conditions without requiring a gesture
    /// context. Used by keyboard-triggered rules, which skip gesture matching.
    static func passesContextFilters(_ rule: GestureRule) -> Bool {
        let bid = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let isFullscreen = WindowTargeting.shared.isFrontmostWindowFullscreen()
        let isMaximized  = WindowTargeting.shared.isFrontmostWindowMaximized()
        return matchesWindowState(rule, isFullscreen: isFullscreen, isMaximized: isMaximized)
            && matchesAppFilter(rule, bundleID: bid)
    }

    private static func matchesWindowState(_ rule: GestureRule, isFullscreen: Bool, isMaximized: Bool) -> Bool {
        switch rule.windowStateFilter {
        case .any:            return true
        case .fullscreen:     return isFullscreen
        case .notFullscreen:  return !isFullscreen
        case .maximized:      return isMaximized
        case .notMaximized:   return !isMaximized
        }
    }

    private static func matchesAppFilter(_ rule: GestureRule, bundleID: String?) -> Bool {
        guard let filter = rule.appFilter, !filter.isEmpty else { return true }
        return filter == bundleID
    }

    /// Resolves a force-click at a given centroid. A rule bound to the corner the
    /// centroid falls in wins; otherwise the position-blind (`.any`) rule handles
    /// the center and any corner without its own rule. Returns nil when neither
    /// exists — the caller then treats the press as a plain click.
    static func forceClickRule(fingers: Int, cx: Float, cy: Float, margin: EdgeMargin,
                               modifiers: CapturedModifiers) -> GestureRule? {
        let matching = matchingRules(fingers: fingers, direction: .forceClick, modifiers: modifiers)
        if let corner = TrackpadZone.at(cx: cx, cy: cy, margin: margin),
           let zoned = matching.last(where: { $0.zone == corner }) {
            return zoned
        }
        return matching.last(where: { $0.zone == .any })
    }

    static func hasHoldRule(fingers: Int) -> Bool {
        Settings.shared.rules.contains {
            $0.isActive && !$0.isKeyboardBinding && $0.fingers == fingers && $0.direction == .tapHold
        }
    }

    /// Resolves a corner-scoped discrete gesture (1-finger corner Tap, Hold, Click, or Force Click).
    /// Requires an exact corner match; does not fall back to `.any`.
    static func discreteCornerRule(
        fingers: Int,
        direction: GestureDirection,
        zone: TrackpadZone,
        modifiers: CapturedModifiers
    ) -> GestureRule? {
        guard fingers == 1,
              direction == .tap || direction == .tapHold || direction == .click || direction == .forceClick,
              TrackpadZone.cornerCases.contains(zone) else { return nil }
        let matching = matchingRules(fingers: fingers, direction: direction, modifiers: modifiers)
        return matching.last(where: { $0.zone == zone })
    }

    /// Resolves a discrete pinch/spread gesture (2 or 3 fingers).
    static func discretePinchRule(
        fingers: Int,
        direction: GestureDirection,
        modifiers: CapturedModifiers,
        bundleIDOverride: String? = nil,
        windowStateOverride: (isFullscreen: Bool, isMaximized: Bool)? = nil
    ) -> GestureRule? {
        guard (fingers == 2 || fingers == 3),
              direction == .pinch || direction == .spread else { return nil }
        let matching = matchingRules(
            fingers: fingers,
            direction: direction,
            modifiers: modifiers,
            bundleIDOverride: bundleIDOverride,
            windowStateOverride: windowStateOverride
        )
        return matching.last
    }

    /// Summarizes which discrete gesture rules are currently active so the recognizer
    /// and multitouch bridge only process frames when needed.
    static func discreteGestureCapabilities(in rules: [GestureRule] = Settings.shared.rules) -> DiscreteGestureCapabilities {
        var capabilities = DiscreteGestureCapabilities()
        for rule in rules where rule.isActive && !rule.isKeyboardBinding {
            if let pattern = StrokePattern(rule) {
                capabilities.drawings[rule.fingers, default: []].insert(pattern)
                continue
            }
            switch (rule.fingers, rule.direction) {
            case (2, .tapHold), (3...5, .tap), (2...4, .doubleTap),
                 (2...3, .tipTapLeft), (2...3, .tipTapRight), (2...3, .rotateLeft), (2...3, .rotateRight),
                 (4...5, .pinch), (4...5, .spread):
                capabilities.chords[rule.fingers, default: []].insert(rule.direction)
            default: break
            }
            if rule.fingers == 1, TrackpadZone.cornerCases.contains(rule.zone) {
                switch rule.direction {
                case .tap:
                    capabilities.tapZones.insert(rule.zone)
                case .tapHold:
                    capabilities.holdZones.insert(rule.zone)
                case .click:
                    capabilities.clickZones.insert(rule.zone)
                case .forceClick:
                    capabilities.forceClickZones.insert(rule.zone)
                default:
                    break
                }
            } else if rule.fingers == 2 {
                switch rule.direction {
                case .forceClick:
                    capabilities.twoFingerForceZones.insert(rule.zone)
                case .pinch:
                    capabilities.twoFingerPinch = true
                case .spread:
                    capabilities.twoFingerSpread = true
                default:
                    break
                }
            } else if rule.fingers == 3 {
                switch rule.direction {
                case .pinch:
                    capabilities.threeFingerPinch = true
                case .spread:
                    capabilities.threeFingerSpread = true
                default:
                    break
                }
            }
        }
        return capabilities
    }

    /// Fewest simultaneous contacts required by any active low-finger gesture rule,
    /// or `nil` when all active rules require 3+ fingers.
    static func minimumDiscreteRuleFingers(in rules: [GestureRule] = Settings.shared.rules) -> Int? {
        discreteGestureCapabilities(in: rules).minimumRequiredFingers
    }

    static func hasAnySwipeRule(fingers: Int) -> Bool {
        if Settings.shared.appSwitcher.enabled, fingers == Settings.shared.appSwitcher.fingers {
            return true
        }
        let swipeDirs: [GestureDirection] = [.swipeLeftRight, .swipeUpDown, .swipeLeft, .swipeRight, .swipeUp, .swipeDown]
        return Settings.shared.rules.contains {
            $0.isActive && $0.fingers == fingers && swipeDirs.contains($0.direction)
        }
    }

    private static func ruleDirection(_ ruleDirection: GestureDirection, matchesActual actual: GestureDirection) -> Bool {
        switch ruleDirection {
        case .swipeLeftRight:
            return actual == .swipeLeft || actual == .swipeRight
        case .swipeUpDown:
            return actual == .swipeUp || actual == .swipeDown
        default:
            return ruleDirection == actual
        }
    }

    private static func bestRuleMatch(in rules: [GestureRule], speed: GestureSpeed) -> GestureRule? {
        let normalized = normalizedSpeed(speed)
        if let exact = rules.last(where: { normalizedSpeed($0.speed) == normalized }) {
            return exact
        }
        let configuredSpeeds = Set(rules.map { normalizedSpeed($0.speed) })
        if configuredSpeeds.count > 1 { return nil }
        guard speed != .normal else { return nil }
        return rules.last(where: { normalizedSpeed($0.speed) == .normal })
    }

    private static func normalizedSpeed(_ speed: GestureSpeed) -> GestureSpeed {
        speed == .any ? .normal : speed
    }

    static func appSwitcherAction(fingers: Int, direction: GestureDirection,
                                   modifiers: CapturedModifiers) -> GestureAction? {
        let cfg = Settings.shared.appSwitcher
        guard cfg.enabled, fingers == cfg.fingers else { return nil }
        guard modifiers.matches(.noModifiers) else { return nil }
        switch direction {
        case .swipeRight: return .appSwitcherNext
        case .swipeLeft:  return .appSwitcherPrev
        default:          return nil
        }
    }
}
