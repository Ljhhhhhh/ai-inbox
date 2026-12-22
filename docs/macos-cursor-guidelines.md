# macOS 端交互光标与禁用手势工程规范

本规范沉淀自「拾页」macOS 端光标体验排查复盘，适用于所有 SwiftUI 交互控件（`Button`、`Toggle`、`Picker`、`Menu`、可点击卡片、分栏拖拽线及居中浮层）。

## 一、历史问题复盘（为什么会出现“可点是箭头、禁用无禁用手势”）

1. **为什么不能用 `.onHover + NSCursor.set()`，也不能直接用 `hitTest -> nil` 的 `NSView.addCursorRect`**：
   - **`.onHover + NSCursor.set()` 的竞态与失灵**：鼠标从相邻按钮 A 滑入 B 时，`A.onHover(false)` 经常把 B 的手型覆写回箭头；`ScrollView` / `Toggle` / `Picker` 触发 `cursorUpdate` 时也会冲掉光标；`.disabled(true)` 还会抑制 `.onHover`。
   - **`addCursorRect` 在 SwiftUI 透明覆盖层上的失效陷阱**：在 SwiftUI `NSHostingView` 中，若把 `NSViewRepresentable` 覆盖层设为 `hitTest(_:) -> nil`（不拦截点击），AppKit 的窗口光标命中判定会直接跳过该 `NSView`，导致 `addCursorRect` 全部失效、整窗退回默认箭头；若不返回 `nil` 又会截获按钮点击。
   - **正确解法（窗口级单源仲裁 `WindowCursorManager`）**：每个交互控件挂载零点击拦截的 `CursorNSView`（`hitTest -> nil` + `.allowsHitTesting(false)`），向全局 `WindowCursorManager` 登记自身热区与期望光标；`WindowCursorManager` 统一监听 `[.mouseMoved, .mouseEntered, .mouseExited, .cursorUpdate, .leftMouseUp, .scrollWheel]`，按 `view.bounds.intersection(view.visibleRect)` 几何命中（**注意：macOS 14+ `NSView.clipsToBounds` 默认为 `false`，直接用 `visibleRect` 会扩大到整窗，必须与 `bounds` 求交**）并取最小热区设置光标，命中时同时拦截默认 `.cursorUpdate` 防止被 AppKit 覆写回箭头。
2. **`Pointer` 缺失禁用态语义**：旧实现只在 `enabled == true` 时设 `.pointingHand`，禁用态保持或切回 `.arrow`，从未设置 `NSCursor.operationNotAllowed`。
3. **`.disabled(...)` 与 `.pointer()` 顺序反转陷阱**：
   - SwiftUI 的 `.disabled(flag)` 只向**内层被包裹视图**下发 `@Environment(\.isEnabled)`。
   - 写成 `.disabled(flag).pointer()` 时，`.pointer()` 处于外层，读到的 `isEnabled` 恒为 `true`，导致**禁用按钮反而显示可点击手型**。
4. **纯文字 `.plain` 按钮缺失 `.contentShape(...)`**：点击热区与视觉区域不一致，边缘留白处易掉回箭头。
5. **居中浮层未挂起底层光标**：同一窗口内 `ZStack` 弹出居中浮层（如「索问」「设置」）时，若不挂起底层 `CursorNSView`，底层按钮的 cursor rect 会穿透遮罩影响上层。

## 二、强制开发规则

1. **统一使用 `WindowCursorManager` 驱动光标（严禁业务视图直接 `NSCursor.*.set()` 或裸用 `addCursorRect`）**：
   - 所有可点击控件统一使用 [Design.swift](../macos/Sources/Shiye/Design.swift) 提供的 `.pointer()` / `.pointer(disabled:)`；
   - 特殊固定光标（如分栏拖拽线 `.resizeLeftRight`）统一使用 `.cursor(_:)`；
   - `CursorNSView` 覆盖 `hitTest(_:) -> nil` 且叠加 `.allowsHitTesting(false)`，绝不拦截点击、拖拽或滚轮，由 `WindowCursorManager` 统一通过 `visibleRect` 几何命中并拦截 `.cursorUpdate`。
2. **禁用态统一呈现 `NSCursor.operationNotAllowed`，杜绝顺序陷阱**：
   - 可用态自动映射为 `NSCursor.pointingHand`，禁用态自动映射为 `NSCursor.operationNotAllowed`。
   - **优先使用 `.pointer(disabled: cond)`**（内部固定展开为 `.modifier(Pointer()).disabled(cond)`，从 API 层面防呆）；若分开书写，`.pointer()` **必须**位于 `.disabled(...)` 之前（或内置在自定义按钮组件内部，如 `PaperStyle`、`ActionButton`、`compactButton`）。
3. **纯文字与自定义形状按钮必须显式声明 `.contentShape(...)`**：
   - 所有 `.buttonStyle(.plain)` 按钮须与视觉边界一致地声明 `.contentShape(Rectangle() / RoundedRectangle(...) / Capsule())`，并在内边距上保证合理可点面积。
4. **同窗 `ZStack` 居中浮层必须挂起底层光标**：
   - 底层主界面在浮层显示期间必须设置 `.environment(\.cursorRectsSuspended, true)`，浮层根视图显式恢复 `.environment(\.cursorRectsSuspended, false)`。
5. **不要覆盖文本输入区与系统确认弹窗**：
   - `TextField`、`TextEditor`、`SecureField` 保持系统 I-beam 光标；`DatePicker` 与 `.confirmationDialog` 按钮由系统原生管理。

## 三、自动化防回归护栏

[CursorTests.swift](../macos/Tests/ShiyeTests/CursorTests.swift) 已纳入 `swift test` 必跑门禁：
- 运行时验证可用态 → `NSCursor.pointingHand`、禁用态 → `NSCursor.operationNotAllowed`、挂起态正确生效，且 `hitTest` 恒返 `nil`；
- 静态扫描 `macos/Sources/Shiye/*.swift`，一旦出现 `.disabled(...)` 写在 `.pointer()` 之前或残留 `NSCursor.*.set()` 即直接构建/测试失败。
