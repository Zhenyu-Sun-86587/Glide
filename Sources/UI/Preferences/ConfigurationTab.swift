import SwiftUI

struct ConfigurationTab: View {
    @EnvironmentObject var store: PreferencesStore

    private let configPath: String = {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return support.appendingPathComponent("Glide/config.yaml").path
    }()

    var body: some View {
        let _ = store.language
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {

                // Path info
                GroupBox(label: Label(L("Configuration File", "配置文件"), systemImage: "doc.text")) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            Image(systemName: "folder")
                                .foregroundStyle(.secondary)
                            Text(configPath)
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .truncationMode(.middle)
                        }
                        .padding(10)
                        .background(Color(nsColor: .controlBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 8))

                        Button {
                            openConfigFolder()
                        } label: {
                            Label(L("Open in Finder", "在访达中打开"), systemImage: "folder.badge.questionmark")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(8)
                }

                if let alert = store.configAlert {
                    HStack {
                        switch alert {
                        case .exportSuccess(let path):
                            Label(L("Exported to \(path)", "已导出至 \(path)"), systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        case .importSuccess:
                            Label(L("Configuration imported successfully.", "配置导入成功。"), systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        case .error(let msg):
                            Label(msg, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                        }
                    }
                    .font(.callout)
                    .padding(.horizontal)
                }

                // Export
                GroupBox(label: Label(L("Export", "导出配置"), systemImage: "square.and.arrow.up")) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L("Save a backup copy of your gestures and settings as a `.yaml` file. Share it with other Glide users or keep it as a snapshot.",
                               "将当前手势与偏好设置备份为 `.yaml` 文件，方便分享或归档。"))
                            .foregroundStyle(.secondary)
                            .font(.callout)

                        Button(L("Export Copy…", "导出副本…")) {
                            store.exportConfig()
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(8)
                }

                // Import
                GroupBox(label: Label(L("Import", "导入配置"), systemImage: "square.and.arrow.down")) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L("Load a previously exported `.yaml` file to restore a configuration. This will replace your current gestures and settings.",
                               "载入之前导出的 `.yaml` 配置文件，将覆盖当前的手势与设置。"))
                            .foregroundStyle(.secondary)
                            .font(.callout)

                        Button(L("Import Config…", "导入配置…")) {
                            store.importConfig()
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(8)
                }

                // Reset section
                GroupBox(label: Label(L("Reset", "重置手势"), systemImage: "arrow.counterclockwise")) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L("Restore Glide to its factory default gesture configuration. Your current gestures will be lost.",
                               "将 Glide 恢复为出厂默认手势配置，当前自定义手势将会丢失。"))
                            .foregroundStyle(.secondary)
                            .font(.callout)

                        Button(L("Reset to Defaults…", "恢复默认手势…")) {
                            let alert = NSAlert()
                            alert.messageText = L("Reset to Default Gestures?", "确定恢复默认手势？")
                            alert.informativeText = L("This will replace all your gestures with the built-in defaults. This cannot be undone.",
                                                      "这会用内置默认规则替换你当前的所有手势，且无法撤销。")
                            alert.addButton(withTitle: L("Reset", "恢复默认"))
                            alert.addButton(withTitle: L("Cancel", "取消"))
                            alert.alertStyle = .warning
                            if alert.runModal() == .alertFirstButtonReturn {
                                store.resetRules()
                            }
                        }
                        .buttonStyle(.bordered)
                        .foregroundStyle(.red)
                    }
                    .padding(8)
                }
            }
            .padding()
        }
        .onChange(of: store.configAlert) { alert in
            if alert != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    if store.configAlert == alert {
                        store.configAlert = nil
                    }
                }
            }
        }
    }

    // MARK: - Actions

    private func openConfigFolder() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let glideDir = support.appendingPathComponent("Glide")
        try? FileManager.default.createDirectory(at: glideDir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(glideDir)
    }
}
