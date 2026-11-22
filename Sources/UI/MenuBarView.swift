import SwiftUI
import AppKit

struct MenuBarView: View {
    @EnvironmentObject var preferencesStore: PreferencesStore
    @EnvironmentObject var engineBridge:  EngineBridge
    @ObservedObject private var updater = UpdateChecker.shared
    @Environment(\.openWindow) var openWindow

    var body: some View {
        let _ = preferencesStore.language
        Button(L("Open Preferences…", "打开偏好设置…")) {
            showPreferences()
        }
        .keyboardShortcut(",", modifiers: .command)

        Divider()

        Toggle(L("Enable Gestures", "启用手势"), isOn: $engineBridge.isEnabled)

        if !preferencesStore.accessibilityGranted {
            Button(L("⚠️ Grant Accessibility Access…", "⚠️ 授予辅助功能权限…")) {
                let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
                NSWorkspace.shared.open(url)
            }
        }

        Divider()

        let activeCount = preferencesStore.rules.filter { $0.isActive && !$0.isKeyboardBinding }.count
        Text(L("\(activeCount) active gestures", "\(activeCount) 个生效手势"))
            .foregroundStyle(.secondary)

        Divider()

        updateItem

        Text("Glide \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")")
            .foregroundStyle(.secondary)

        Divider()

        Button(L("Quit Glide", "退出 Glide")) {
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q", modifiers: .command)
    }

    /// Updates are downloaded and installed inside the app, so every path here
    /// leads to the General tab rather than out to the browser.
    @ViewBuilder
    private var updateItem: some View {
        switch updater.state {
        case .available(let update):
            Button(L("Install Update \(update.tag)…", "安装更新 \(update.tag)…")) {
                showPreferences(tab: .general)
                updater.downloadAndInstall(update)
            }

        case .installed:
            Button(L("Relaunch to Finish Update", "重启以完成更新")) {
                updater.relaunch()
            }

        case .downloading, .installing:
            Text(L("Updating Glide…", "正在更新 Glide…"))
                .foregroundStyle(.secondary)

        case .idle, .checking, .upToDate, .failed, .manualInstall:
            Button(L("Check for Updates…", "检查更新…")) {
                showPreferences(tab: .general)
                updater.check()
            }
        }
    }

    private func showPreferences(tab: PrefsTab? = nil) {
        if let tab { PreferencesNavigator.shared.tab = tab }
        NSApp.setActivationPolicy(.regular)
        openWindow(id: "preferences")
        NSApp.activate(ignoringOtherApps: true)
    }
}
