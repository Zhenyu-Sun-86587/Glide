[← Back to manual](../USAGE.md)

# Permissions Glide asks for

Glide 2.7.2 requires **macOS 27.3 or later**.

## 控制权限

打开「Glide → 偏好设置 → 通用 → 系统与 App 保护覆盖」。

- **选择 App** 只申请控制所选 App。比如只给飞书授权时，可在飞书内通过绑定的快捷键执行其菜单命令。此时全局触控板手势保持关闭。
- **请求全局控制** 用于跨 App 手势、窗口操作及输入事件控制。整机控制权限可让 App 访问所有数据和按键输入。请仅在信任此版本并需要这些功能时授权。
- 如果没有出现授权提示，点「打开系统设置」，在「隐私与安全 → 系统与 App 保护覆盖」中检查 Glide。若列表中没有 Glide，请在主列表点「＋」选择「应用程序」里的 Glide。某个 App 旁的「始终」只适用于该 App。「实时活动」控制状态提示。
- 返回 Glide 后点「重新检测」。若显示「事件监听未就绪」，检查「隐私与安全 → 输入监控」。若显示「等待触控板连接」，请检查触控板是否已连接。手动暂停后需要自行打开「启用手势」。

## Control and input

Open **Glide → Preferences → General → System & App Protection Override**. Choose an app for targeted menu commands via keyboard shortcuts. A grant for a single app does not enable global trackpad gestures.

Global gestures require system-wide control and event posting. Only request this if you trust the build. It can give an app access to all your data and keystrokes. If macOS does not show a prompt, use **Open System Settings** and review Glide in **Privacy & Security → System & App Protection Override**. Use the main list’s plus button to add Glide from Applications if needed.

Return to Glide and click **Check Again**. Glide verifies the mouse listener, the event taps used during gestures and the trackpad. An unavailable listener may need a review of Input Monitoring. Pausing gestures survives permission changes.

See [Apple’s guide to app-specific and system-wide access](https://support.apple.com/en-us/149699).

| Permission | Purpose | Impact if disabled |
|---|---|---|
| **Screen Recording** | Renders live window thumbnails in the App Switcher overlay. | Optional. The switcher displays standard application icons when omitted. |
| **Automation (Apple Events)** | Executes configured AppleScript commands and inspects application menus for menu-item triggers. | Optional. Applies exclusively to "AppleScript…" and "Menu Item…" actions. |

Glide operates locally on your Mac. Network requests occur exclusively when querying GitHub for application updates. No telemetry, analytics, or background reporting services are included.

---
[← Previous: Your configuration file](09-configuration-file.md) · [Back to manual](../USAGE.md) · [Next: Troubleshooting →](11-troubleshooting.md)
