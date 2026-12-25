[返回使用手册 · Back to manual](../USAGE.md)

# 录制轨迹、画圈与折线

## 自定义轨迹

1. 前往「偏好设置 → 手势」，新增规则，选 1 指或 2 指，选择「自定义轨迹」并点击「录制轨迹…」。
2. 抬手，等提示出现，在触控板中间一笔画个对勾或 S 形。双指需一起移动。在 3.5 秒内画完并抬手，不要按下触控板。
3. 点击「试画」验证这一笔，或「重新录制」。采集和试画期间暂停 Glide 的触控手势动作，指针和系统滚动仍可用。切换到其他 App 或超时会停止采集。
4. 点击「保存轨迹」，在下方选择动作。看到「已启用」和动作名称后，抬手即可触发。建议给规则起名并配合 ⌥ 使用。取消重录会保留之前保存的轨迹。

日常使用时，沿相同方向画。允许倾斜、长宽比例变化和拐点偏移。对勾、S 形等开放轨迹从同一端起笔，圆环等简单闭合图形可以换起点。直线或过短的轨迹无法录制。符合当前修饰键、应用和窗口条件的内置画圈、折线优先。两条候选轨迹过于相似时不会触发，可调整形状或分配不同的修饰键。

**试画能通过，日常没反应时**　点击「试画已保存轨迹」检查形状和常见的规则冲突。试画不会执行动作。确认规则已启用、已配置动作并满足修饰键、应用和窗口限制。检查「通用」里的监听状态，避开边缘滑条和小红点触发区。

本地配置只保存 32 个等距采样的归一化点，不含落指位置、时间或设备标识。导出配置时会包含这些模板。

## 内置手势

打开「偏好设置 → 手势」，新增一条规则，选 1 指或 2 指，再选「顺时针画圈」「逆时针画圈」或「画折线」。选择动作后生效。新手势默认没有绑定，不会改动已有规则。

| 想做的操作 | 设置示例 | 触发方式 |
| --- | --- | --- |
| 打开聚焦搜索 | 单指顺时针画圈，按住 ⌥ | 从触控板中部任意一点开始，画一圈后抬手 |
| 打开调度中心 | 双指逆时针画圈，按住 ⌥ | 两指一起移动，保持间距和朝向 |
| 先下后右 | 单指折线 `↓ →` | 向下滑一段，拐直角向右，再抬手 |
| 先下后右再上 | 双指折线 `↓ → ↑` | 转两个直角，最后两指一起抬起 |

**折线编辑**　点击任一箭头选择方向，使用「＋」「−」增删末段。每条路径可以有 2 至 5 段，相邻两段互相垂直。第一段横竖切换时，整条路径会跟着转向。相同手指数下，`↓ →` 和 `↓ → ↑` 可以同时绑定，只有抬手时的完整路径会执行一次。

**落指与抬手**　建议画直径约 2 至 3 厘米的圆，稍扁、首尾留小缺口或多画一点也可以。也可画每段约 2 厘米的折线，在 2 秒内完成。不要用力按下。双指画圈时让两指的中点绕圈，原地拧动会交给「旋转」手势。请避开已启用的边缘滑条和小红点触发区。

**防误触**　识别期间 macOS 仍然移动指针或滚动页面。建议给画图手势选一个修饰键，按住到抬手后再松开。可以限定应用，也可以给每条路径设置单独的触感。

# Drawing gestures

For a custom shape, choose **Preferences → Gestures**, add a one- or two-finger rule and select **Custom Stroke → Record Stroke…**. Lift, wait for the prompt and draw a check mark or S on the trackpad in one motion. Choose **Try It** to compare with the current sample without firing a Glide action. Choose **Save Stroke**, assign an action and check for **Active**. Use **Try Saved Stroke** to verify the saved shape without running the action. Cancel keeps the original binding.

Repeat the stroke in the same direction within 3.5 seconds. Size, tilt, speed and turn positions may vary. Simple loops can start at any point. Avoid short or straight lines. Eligible built-in shapes take priority and close ties between recordings do nothing. A modifier or app filter helps distinguish similar strokes.

In **Preferences → Gestures**, add a rule, choose one or two fingers, then select **Draw Circle Clockwise**, **Draw Circle Counterclockwise** or **Draw Polyline**. Pick an action to activate the rule.

- Start a circle anywhere away from assigned edge controls. Aim for a diameter of about 2–3 cm. Slight ovals and small gaps are fine. For two fingers, move the fingertips together around the loop without twisting them.
- Use the arrow menus to pick directions and the plus and minus buttons to add or remove the last segment. A path has two to five perpendicular segments. Aim for 2 cm per segment.
- Finish within two seconds and lift together. Only the complete path fires. Normal pointer movement and native scrolling remain enabled. Hold a modifier through lift to restrict recognition.

## YAML

Custom strokes use `type: recorded` and a versioned `template` containing 32 normalized points. Exporting your configuration includes these points. A missing or invalid template disables the binding.

The built-in gesture types are `circle_cw`, `circle_ccw` and `polyline`. Polyline directions use `U`, `D`, `L` and `R` in drawing order. Append entries like these under the existing `touchpad.gestures` list. A missing or invalid polyline direction disables the imported binding.

```yaml
- type: circle_cw
  fingers: 1
  modifier_filter: option_held
  action: "Spotlight"
- type: polyline
  direction: DRU
  fingers: 2
  modifier_filter: option_held
  action: "Mission Control"
```
