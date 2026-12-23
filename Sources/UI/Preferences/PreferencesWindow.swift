import SwiftUI
import AppKit

enum PrefsTab: String, CaseIterable, Identifiable {
    case gestures      = "Gestures"
    case appSwitcher   = "App Switcher"
    case edgeControls  = "Edge Controls"
    case trackPoint    = "TrackPoint"
    case surfaceFeel   = "Surface Feel"
    case tuning        = "Tuning"
    case general       = "General"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .gestures:      return "hand.draw"
        case .appSwitcher:   return "rectangle.2.swap"
        case .edgeControls:  return "rectangle.inset.filled"
        case .trackPoint:    return "dot.circle.and.hand.point.up.left.fill"
        case .surfaceFeel:   return "waveform"
        case .tuning:        return "slider.horizontal.3"
        case .general:       return "gearshape"
        }
    }

    static let groups: [(title: String?, tabs: [PrefsTab])] = [
        ("Actions",  [.gestures, .appSwitcher]),
        ("Trackpad", [.edgeControls, .trackPoint, .tuning, .surfaceFeel]),
        (nil,        [.general]),
    ]
}

/// Lets other parts of the app decide which tab the Preferences window opens on.
///
/// Held outside the view so callers can set it *before* the window exists —
/// posting a notification at a window that hasn't been created yet would land
/// on nothing.
@MainActor
final class PreferencesNavigator: ObservableObject {
    static let shared = PreferencesNavigator()
    private init() {}

    @Published var tab: PrefsTab = .gestures
}

@MainActor
final class PreferencesWindowController: NSObject, NSWindowDelegate {
    static let shared = PreferencesWindowController()
    private var window: NSWindow?

    func show(tab: PrefsTab? = nil) {
        if let tab { PreferencesNavigator.shared.tab = tab }
        let preferences: NSWindow
        if let window {
            preferences = window
        } else {
            let root = PreferencesWindow()
                .environmentObject(PreferencesStore.shared)
                .environmentObject(EngineBridge.shared)
            preferences = NSWindow(contentViewController: NSHostingController(rootView: root))
            preferences.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            preferences.title = L("Glide Preferences", "Glide 偏好设置")
            preferences.toolbarStyle = .unified
            preferences.toolbar = NSToolbar(identifier: "GlidePreferences")
            preferences.contentMinSize = NSSize(width: 940, height: 560)
            preferences.setContentSize(NSSize(width: 1040, height: 720))
            preferences.center()
            preferences.setFrameAutosaveName("preferences")
            preferences.isReleasedWhenClosed = false
            preferences.delegate = self
            window = preferences
        }
        NSApp.setActivationPolicy(.regular)
        if preferences.isMiniaturized { preferences.deminiaturize(nil) }
        preferences.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        closing.contentViewController = nil
        closing.contentView = nil
        window = nil
        Self.restoreAccessoryPolicy(closing: closing)
    }

    static func restoreAccessoryPolicy(closing: NSWindow) {
        let hasRegularWindow = NSApp.windows.contains {
            $0 !== closing && ($0.isVisible || $0.isMiniaturized)
                && $0.canBecomeMain && !($0 is NSPanel)
        }
        if !hasRegularWindow { NSApp.setActivationPolicy(.accessory) }
    }
}

struct PreferencesWindow: View {
    @ObservedObject private var navigator = PreferencesNavigator.shared
    @EnvironmentObject var preferencesStore: PreferencesStore
    @EnvironmentObject var engineBridge: EngineBridge

    private var selectedTab: PrefsTab { navigator.tab }

    var body: some View {
        NavigationSplitView {
            List(selection: $navigator.tab) {
                ForEach(PrefsTab.groups, id: \.tabs) { group in
                    Section {
                        ForEach(group.tabs) { tab in
                            sidebarRow(tab).tag(tab)
                        }
                    } header: {
                        if let title = group.title { Text(title == "Actions" ? L("Actions", "操作") : L("Trackpad", "触控板")) }
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
            .safeAreaInset(edge: .bottom) { sidebarStatus }
        } detail: {
            Group {
                switch selectedTab {
                case .gestures:      GesturesTab()
                case .appSwitcher:   AppSwitcherTab()
                case .edgeControls:  EdgeControlsTab()
                case .trackPoint:    TrackPointTab()
                case .surfaceFeel:   FeelTab()
                case .tuning:        TuningTab()
                case .general:       GeneralTab()
                }
            }
            .navigationTitle(selectedTab.localizedName)
        }
        // ponytail: bounded so sliders never stretch across a full-screen window
        .frame(minWidth: 940, idealWidth: 1040, maxWidth: 1240,
               minHeight: 560, idealHeight: 700)
    }

    private func sidebarRow(_ tab: PrefsTab) -> some View {
        HStack {
            Label(tab.localizedName, systemImage: tab.systemImage)
            Spacer()
            if let on = isFeatureOn(tab) {
                Circle()
                    .fill(on ? Color.accentColor : Color.secondary.opacity(0.35))
                    .frame(width: 6, height: 6)
                    .accessibilityLabel(on ? L("On", "已开启") : L("Off", "关闭"))
                    .help(on ? L("\(tab.localizedName) is on", "\(tab.localizedName)已启用") : L("\(tab.localizedName) is off", "\(tab.localizedName)已停用"))
            }
        }
    }

    /// Features with their own master switch show it in the sidebar.
    private func isFeatureOn(_ tab: PrefsTab) -> Bool? {
        switch tab {
        case .appSwitcher:  return preferencesStore.appSwitcher.enabled
        case .edgeControls: return preferencesStore.edgeControls.enabled
        case .trackPoint:   return preferencesStore.trackPoint.enabled
        case .surfaceFeel:  return preferencesStore.surfaceFeel.enabled
        default:            return nil
        }
    }

    /// Engine status pinned under the sidebar — visible from every tab.
    private var sidebarStatus: some View {
        let ready = engineBridge.isEnabled && preferencesStore.accessibilityGranted
        return VStack(alignment: .leading, spacing: 8) {
            Divider()
            HStack(spacing: 8) {
                Image(systemName: ready ? "hand.draw.fill" : (engineBridge.isEnabled ? "exclamationmark.triangle.fill" : "pause.circle.fill"))
                    .foregroundStyle(ready ? Color.accentColor : (engineBridge.isEnabled ? Color.orange : Color.secondary))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(engineBridge.isEnabled
                         ? (preferencesStore.accessibilityGranted ? L("Glide is on", "Glide 已启用") : L("Needs permission", "需要辅助功能权限"))
                         : L("Glide is paused", "Glide 已暂停"))
                        .font(.callout.weight(.medium))
                    Text(L("\(preferencesStore.rules.filter(\.isActive).count) gestures active", "已启用 \(preferencesStore.rules.filter(\.isActive).count) 条手势"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
                Spacer()
                Toggle(L("Enable Gestures", "启用手势"), isOn: $engineBridge.isEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }
}
