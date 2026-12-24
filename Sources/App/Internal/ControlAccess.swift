import Cocoa

/// A UI snapshot, never a credential. Check the actual target again at use time.
struct ControlAccess: Equatable {
    enum Scope: String { case none, selected, all }
    let scope: Scope
    let canPost: Bool
    let canListen: Bool

    static let unknown = ControlAccess(scope: .none, canPost: false, canListen: false)

    // On 27.3 the untargeted call can succeed for just one app.
    static func read() -> Self {
        let all = hasGlobalControl
        return Self(scope: all ? .all : (AXIsProcessTrusted() ? .selected : .none),
                    canPost: CGPreflightPostEventAccess(), canListen: CGPreflightListenEventAccess())
    }

    static func check(target: CFString, prompt: Bool = false) -> Bool {
        AXIsProcessTrustedWithOptions([
            kAXTrustedCheckOptionTargetBundleIdentifier as String: target,
            kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt
        ] as CFDictionary)
    }

    static func allowsApp(_ bundleID: String?, prompt: Bool = false) -> Bool {
        guard let id = bundleID, !id.isEmpty, id != (kAXTrustedCheckTargetAllApplications as String)
        else { return false }
        return check(target: id as CFString, prompt: prompt)
    }

    static var hasGlobalControl: Bool { check(target: kAXTrustedCheckTargetAllApplications) }

    // A passive listening preflight alone does not authorize event suppression.
    // An installed, enabled listener is authoritative for our actual mouse mask.
    var canStart: Bool { scope == .all && canPost }

    enum Transition { case wait, start, checkHealth, stop }
    func transition(enabled: Bool, running: Bool) -> Transition {
        if !enabled || !canStart { return running ? .stop : .wait }
        return running ? .checkHealth : .start
    }

    enum Status: Equatable {
        case paused, needsAccess, selectedApps, needsPosting, inputUnavailable, deviceUnavailable, ready

        var title: String {
            switch self {
            case .paused: L("Glide is paused", "Glide 已暂停")
            case .needsAccess: L("Control access needed", "尚未授权控制")
            case .selectedApps: L("Selected apps only", "仅限指定 App")
            case .needsPosting: L("Input control unavailable", "输入控制不可用")
            case .inputUnavailable: L("Event taps unavailable", "事件监听未就绪")
            case .deviceUnavailable: L("Waiting for trackpad", "等待触控板连接")
            case .ready: L("Gestures active", "手势监听已启用")
            }
        }

        var detail: String {
            switch self {
            case .paused: L("Enable gestures to resume listening.", "打开「启用手势」即可恢复监听。")
            case .needsAccess, .selectedApps:
                L("Selected apps allow menu commands for those apps. Global gestures need control of your Mac and all apps. This can expose all your data. Only allow it if you trust Glide.",
                  "按 App 授权可操作指定 App 的菜单。全局手势需要控制整台 Mac 和所有 App，此权限可访问你的所有数据，请仅在信任 Glide 时允许。")
            case .needsPosting:
                L("macOS has not allowed input event posting. Review Glide’s control access and check again.",
                  "macOS 尚未允许发送输入事件。请检查 Glide 的控制范围后重新检测。")
            case .inputUnavailable:
                L("Glide could not establish its input listeners. Check Input Monitoring in Privacy & Security, then retry.",
                  "未能建立输入监听。请检查「隐私与安全」中的「输入监控」，再重新检测。")
            case .deviceUnavailable: L("Connect a trackpad and check again.", "请连接触控板后重新检测。")
            case .ready: L("The trackpad and input listeners are ready.", "触控板和输入监听均已就绪。")
            }
        }
    }

    func status(enabled: Bool, taps: Bool, device: Bool) -> Status {
        guard enabled else { return .paused }
        switch scope {
        case .none: return .needsAccess
        case .selected: return .selectedApps
        case .all: break
        }
        guard canPost else { return .needsPosting }
        guard taps else { return .inputUnavailable }
        return device ? .ready : .deviceUnavailable
    }

    var label: String {
        switch scope {
        case .none: L("No control access", "未授权")
        case .selected: L("Selected apps", "指定 App")
        case .all: L("Mac and all apps", "整台 Mac 和所有 App")
        }
    }

    static func verify() {
        func require(_ ok: Bool, _ reason: String) {
            if !ok { print("[TEST-PERMISSIONS] FAILED \(reason)"); exit(1) }
        }
        var count = 0
        for scope in [Scope.none, .selected, .all] {
            for flags in 0..<32 {
                let post = flags & 1 != 0, listen = flags & 2 != 0, enabled = flags & 4 != 0
                let taps = flags & 8 != 0, device = flags & 16 != 0
                let a = Self(scope: scope, canPost: post, canListen: listen)
                let state = a.status(enabled: enabled, taps: taps, device: device)
                let shouldRun = enabled && scope == .all && post
                require(a.transition(enabled: enabled, running: false) == (shouldRun ? .start : .wait), "startup")
                require(a.transition(enabled: enabled, running: true) == (shouldRun ? .checkHealth : .stop), "revocation")
                require((state == .ready) == (shouldRun && taps && device), "false ready")
                if !enabled { require(state == .paused, "pause must survive a grant") }
                else if scope == .selected { require(state == .selectedApps, "partial access reported as global") }
                else if scope == .none { require(state == .needsAccess, "revocation") }
                else if !post { require(state == .needsPosting, "posting denied") }
                else if !taps { require(state == .inputUnavailable, "missing tap") }
                else if !device { require(state == .deviceUnavailable, "device missing") }
                count += 1
            }
        }
        require(!allowsApp(nil) && !allowsApp("") && !allowsApp(kAXTrustedCheckTargetAllApplications as String),
                "invalid target must never request global access")
        let snapshot = read()
        print("[TEST-PERMISSIONS] \(count) combinations, scope=\(snapshot.scope.rawValue) post=\(snapshot.canPost) listen=\(snapshot.canListen) PASSED")
    }
}
