import SwiftUI
import UniformTypeIdentifiers

/// Shared by setup and General. Only explicit user actions can prompt.
struct ControlAccessView: View {
    @ObservedObject private var bridge = EngineBridge.shared
    @ViewState private var confirmGlobal = false
    @ViewState private var target: (name: String, id: String)?
    @ViewState private var targetAllowed = false

    private var ready: Bool { bridge.status == .ready }
    private var access: ControlAccess { bridge.access }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(bridge.status.title, systemImage: ready ? "checkmark.shield.fill" : "hand.raised.fill")
                .font(.title3.weight(.semibold))
                .foregroundStyle(ready ? Color.accentColor : Color.primary)
            Text(bridge.status.detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                GridRow {
                    Text(L("Control scope", "控制范围"))
                    Text(access.label)
                }
                GridRow {
                    Text(L("Event posting", "发送输入事件"))
                    Text(access.canPost ? L("Allowed", "已允许") : L("Unavailable", "不可用"))
                }
                GridRow {
                    Text(L("Gesture listener", "手势监听"))
                    Text(ready || bridge.status == .deviceUnavailable ? L("Active", "已建立")
                         : bridge.status == .inputUnavailable ? L("Unavailable", "建立失败") : L("Stopped", "未启动"))
                }
            }
            .font(.callout)
            if let target {
                Label(target.name + " · " + (targetAllowed ? L("Allowed", "已允许") : L("Access unconfirmed", "尚未确认授权")),
                      systemImage: targetAllowed ? "checkmark.circle" : "questionmark.circle")
                    .font(.callout)
                    .lineLimit(1)
            }
            if !access.canStart {
                HStack {
                    if access.scope == .all {
                        Button(L("Request Input Control…", "请求输入控制…")) { bridge.requestGlobalControl() }
                    } else {
                        Button(L("Choose App…", "选择 App…"), action: chooseApp)
                        Button(L("Request Global Control…", "请求全局控制…")) { confirmGlobal = true }
                    }
                }
            }
            HStack {
                Button(L("Open System Settings", "打开系统设置")) { bridge.openControlSettings() }
                Button(L("Check Again", "重新检测"), action: refresh)
                if bridge.status == .inputUnavailable && !access.canListen {
                    Button(L("Input Monitoring", "输入监控")) {
                        bridge.watchGrant()
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
            if !ready {
                Text(L("Privacy & Security → System & App Protection Override → Glide",
                       "隐私与安全 → 系统与 App 保护覆盖 → Glide"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.bordered)
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshTarget()
        }
        .onChange(of: access) { _, _ in refreshTarget() }
        .alert(L("Request control of your Mac and all apps?", "请求控制整台 Mac 和所有 App？"), isPresented: $confirmGlobal) {
            Button(L("Cancel", "取消"), role: .cancel) {}
            Button(L("Request Access", "向系统请求授权")) { bridge.requestGlobalControl() }
        } message: {
            Text(L("This lets Glide control other apps, see windows and monitor input. You can keep access limited to selected apps if you only need menu commands.",
                   "此权限允许 Glide 控制其他 App、查看窗口及监控输入。若只需执行菜单命令，可保留指定 App 授权。"))
        }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = L("Choose", "选择")
        guard panel.runModal() == .OK, let url = panel.url,
              let id = Bundle(url: url)?.bundleIdentifier, id != Bundle.main.bundleIdentifier else { return }
        target = (url.deletingPathExtension().lastPathComponent, id)
        targetAllowed = ControlAccess.allowsApp(id, prompt: true)
        bridge.watchGrant()
    }

    private func refreshTarget() {
        if let target { targetAllowed = ControlAccess.allowsApp(target.id) }
    }

    private func refresh() {
        bridge.refreshAccess()
        refreshTarget()
    }
}
