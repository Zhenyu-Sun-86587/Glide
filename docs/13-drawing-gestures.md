[返回使用手册 · Back to manual](../USAGE.md)

# 画圈与折线手势

打开「偏好设置 → 手势」，新增一条规则，选 1 指或 2 指，再选「顺时针画圈」「逆时针画圈」或「画折线」。选择动作后生效。新手势默认没有绑定，不会改动已有规则。

| 想做的操作 | 设置示例 | 触发方式 |
| --- | --- | --- |
| 打开聚焦搜索 | 单指顺时针画圈，按住 ⌥ | 从触控板中部任意一点开始，画一圈后抬手 |
| 打开调度中心 | 双指逆时针画圈，按住 ⌥ | 两指一起移动，保持间距和朝向 |
| 先下后右 | 单指折线 `↓ →` | 向下滑一段，拐直角向右，再抬手 |
| 先下后右再上 | 双指折线 `↓ → ↑` | 转两个直角，最后两指一起抬起 |

**折线编辑**　点击任一箭头选择方向，使用「＋」「−」增删末段。每条路径可以有 2 至 5 段，相邻两段互相垂直。第一段横竖切换时，整条路径会跟着转向。相同手指数下，`↓ →` 和 `↓ → ↑` 可以同时绑定，只有抬手时的完整路径会执行一次。

**落指与抬手**　建议画直径约 3 厘米的圆，或每段约 2 厘米的折线，在 2 秒内完成。不要用力按下。双指画圈时让两指的中点绕圈，原地拧动会交给「旋转」手势。请避开已启用的边缘滑条和小红点触发区。

**防误触**　识别期间 macOS 仍然移动指针或滚动页面。建议给画图手势选一个修饰键，按住到抬手后再松开。可以限定应用，也可以给每条路径设置单独的触感。

# Drawing gestures

In **Preferences → Gestures**, add a rule, choose one or two fingers, then select **Draw Circle Clockwise**, **Draw Circle Counterclockwise** or **Draw Polyline**. Pick an action to activate the rule.

- Start a circle anywhere away from assigned edge controls. Aim for a diameter of about 3 cm. For two fingers, move the fingertips together around the loop without twisting them.
- Use the arrow menus to pick directions and the plus and minus buttons to add or remove the last segment. A path has two to five perpendicular segments. Aim for 2 cm per segment.
- Finish within two seconds and lift together. Only the complete path fires. Normal pointer movement and native scrolling remain enabled. Hold a modifier through lift to restrict recognition.

## YAML

The three gesture types are `circle_cw`, `circle_ccw` and `polyline`. Polyline directions use `U`, `D`, `L` and `R` in drawing order. Append entries like these under the existing `touchpad.gestures` list. A missing or invalid polyline direction disables the imported binding.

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
