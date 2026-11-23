import SwiftUI
import AppKit

enum PrefsTab: String, CaseIterable, Identifiable {
    case gestures      = "Gestures"
    case keyboard      = "Keyboard"
    case appSwitcher   = "App Switcher"
    case trackPoint    = "TrackPoint"
    case edgeControls  = "Edge Controls"
    case surfaceFeel   = "Surface Feel"
    case tuning        = "Tuning"
    case general       = "General"
    case configuration = "Configuration"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .appSwitcher:   return "rectangle.2.swap"
        case .trackPoint:    return "dot.circle.and.hand.point.up.left.fill"
        case .edgeControls:  return "rectangle.inset.filled"
        case .surfaceFeel:   return "waveform"
        case .gestures:      return "hand.draw"
        case .keyboard:      return "keyboard"
        case .tuning:        return "slider.horizontal.3"
        case .general:       return "gearshape"
        case .configuration: return "doc.text"
        }
    }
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
            preferences.contentMinSize = NSSize(width: 760, height: 520)
            preferences.setContentSize(NSSize(width: 820, height: 600))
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
        let _ = preferencesStore.language
        NavigationSplitView {
            List(PrefsTab.allCases, selection: $navigator.tab) { tab in
                Label(tab.localizedName, systemImage: tab.systemImage)
                    .tag(tab)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 220)
            .safeAreaInset(edge: .bottom) { sidebarStatus }
        } detail: {
            Group {
                switch selectedTab {
                case .appSwitcher:   AppSwitcherTab()
                case .trackPoint:    TrackPointTab()
                case .edgeControls:  EdgeControlsTab()
                case .surfaceFeel:   FeelTab()
                case .gestures:      GesturesTab()
                case .keyboard:      KeyboardTab()
                case .tuning:        TuningTab()
                case .general:       GeneralTab()
                case .configuration: ConfigurationTab()
                }
            }
            .navigationTitle(selectedTab.localizedName)
        }
        .frame(minWidth: 760, minHeight: 520)
    }

    /// Engine status pinned under the sidebar — visible from every tab.
    private var sidebarStatus: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Toggle(isOn: $engineBridge.isEnabled) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(engineBridge.isEnabled && preferencesStore.accessibilityGranted ? .green : .orange)
                        .frame(width: 8, height: 8)
                    Text(engineBridge.isEnabled
                         ? (preferencesStore.accessibilityGranted
                            ? L("Gestures active", "手势已启用")
                            : L("Needs permission", "需要辅助功能权限"))
                         : L("Gestures paused", "手势已暂停"))
                        .font(.callout)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }
}
