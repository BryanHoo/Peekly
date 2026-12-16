import AppKit
import Foundation
import MSnipCore

/// 自绘「极客」控件的无障碍与键盘支持（外观与鼠标操作不变）：
/// - 旁白：每个控件报出类型（按钮、开关、单选组、弹出菜单、滑块）、名称与当前值，并响应旁白的「按下」「增减」；
/// - 键盘：系统设置打开「键盘导航」后，Tab 可移到控件上并显示系统焦点环，空格 / 回车触发，分段与滑块支持方向键；
///   鼠标按下时不接收焦点，点击不会把焦点从正在编辑的输入框抢走（与原生按钮一致）。
/// 开关、下拉、滑块、输入框本身没有文字，由 `linkRowLabels(in:)` 把同一行左侧的说明文字设为它的标题元素。
@MainActor
enum GeekAccessibility {
    // MARK: 键盘

    /// 空格、回车、小键盘回车（不带 ⌘ / ⌃ / ⌥）
    static func isActivationKey(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection([.command, .control, .option]).isEmpty && [49, 36, 76].contains(event.keyCode)
    }

    /// 方向键：← ↑ 为 -1，→ ↓ 为 +1（单选组顺序）；不带 ⌘ / ⌃ / ⌥
    static func arrowStep(_ event: NSEvent) -> Int? {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return nil }
        switch event.keyCode {
        case 123, 126: return -1
        case 124, 125: return 1
        default: return nil
        }
    }

    /// 只在键盘导航开启、且不是鼠标按下时接收焦点：Tab 能走到控件上，点击则保持原来的焦点
    static var acceptsKeyboardFocus: Bool {
        guard NSApp.isFullKeyboardAccessEnabled else { return false }
        let type = NSApp.currentEvent?.type
        return type != .leftMouseDown && type != .rightMouseDown && type != .otherMouseDown
    }

    static func canBecomeKeyView(_ view: NSView) -> Bool {
        NSApp.isFullKeyboardAccessEnabled && view.window != nil && !view.isHiddenOrHasHiddenAncestor
    }

    /// 获得焦点后滚到可见处（设置页在滚动区里，Tab 到屏幕外的控件时要跟过去）
    static func didBecomeFocused(_ view: NSView, _ accepted: Bool) -> Bool {
        if accepted { view.scrollToVisible(view.bounds.insetBy(dx: -12, dy: -12)) }
        return accepted
    }

    static func fillRoundedMask(_ rect: NSRect, radius: CGFloat) {
        NSGraphicsContext.current?.cgContext.fillRoundedRect(rect, radius: radius, color: NSColor.black.cgColor)
    }

    static func announceValueChange(_ element: Any) {
        NSAccessibility.post(element: element, notification: .valueChanged)
    }

    // MARK: 行标签配对

    /// 把同一行左侧的说明文字设为开关、下拉、滑块、快捷键框、分段与输入框的标题元素（旁白据此读名称）。
    /// 引用的是标签本身，标签文字之后改变（如切换服务类型）也会跟着读新文字；已有名称的控件不动。
    static func linkRowLabels(in root: NSView) {
        var labels: [NSTextField] = []
        var targets: [NSView] = []
        collect(root, labels: &labels, targets: &targets)
        for control in targets {
            let element: NSView = (control as? GeekInputBox)?.field
                ?? (control as? GeekNumericStepper)?.field
                ?? control
            guard name(of: element) == nil else { continue }
            // 先只看同一容器里的兄弟标签：动态行把标签和控件放在同一行容器里，而建窗时各动态行都叠在第 0 行，
            // 要等之后的排版才挪开，不能拿来和卡片上的固定行比位置；兄弟里没有，再到所在卡片里找
            guard let parent = control.superview else { continue }
            let scopes: [(NSView, (NSTextField) -> Bool)] = [
                (parent, { $0.superview === parent }),
                (enclosingCard(of: control) ?? parent, { !$0.isDescendant(of: control) }),
            ]
            for (scope, accepts) in scopes {
                let pool = labels.filter { $0.isDescendant(of: scope) && accepts($0) }
                let candidates = pool.map { RowLabelMatcher.Candidate(frame: textFrame(of: $0, in: scope), fontSize: $0.font?.pointSize ?? 13) }
                if let idx = RowLabelMatcher.bestLabel(for: control.convert(control.bounds, to: scope), among: candidates) {
                    element.setAccessibilityTitleUIElement(pool[idx])
                    break
                }
            }
        }
    }

    private static func collect(_ view: NSView, labels: inout [NSTextField], targets: inout [NSView]) {
        switch view {
        case let field as NSTextField where !field.isEditable && !(field.superview is GeekInputBox) && !(field.superview is GeekNumericStepper):
            labels.append(field)
        case is GeekDropdownPill, is GeekToggleSwitch, is GeekHotKeyPill, is GeekProgressSlider, is GeekSegmentControl, is GeekInputBox, is GeekNumericStepper:
            targets.append(view)
        default: break
        }
        for sub in view.subviews { collect(sub, labels: &labels, targets: &targets) }
    }

    private static func enclosingCard(of view: NSView) -> NSView? {
        var v = view.superview
        while let cur = v, !(cur is GeekCardView) { v = cur.superview }
        return v
    }

    /// 标签文字实际占的区域（固定宽度的标签框常比文字宽，按对齐方式收窄到文字本身）
    private static func textFrame(of label: NSTextField, in scope: NSView) -> CGRect {
        let f = label.convert(label.bounds, to: scope)
        let textW = min(f.width, ceil(label.attributedStringValue.size().width) + 4)
        switch label.alignment {
        case .right: return CGRect(x: f.maxX - textW, y: f.minY, width: textW, height: f.height)
        case .center: return CGRect(x: f.midX - textW * 0.5, y: f.minY, width: textW, height: f.height)
        default: return CGRect(x: f.minX, y: f.minY, width: textW, height: f.height)
        }
    }

    /// 旁白会读出的名称：自身标签、标题，或配对的说明文字
    static func name(of view: NSView) -> String? {
        for text in [view.accessibilityLabel(), view.accessibilityTitle(), (view.accessibilityTitleUIElement() as? NSTextField)?.stringValue] {
            if let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty { return t }
        }
        return nil
    }

    #if DEBUG
    // MARK: 离屏检查（仅 Debug 构建，供 --debug-render-settings 使用）

    /// 旁白会读到的控件清单（类型｜名称｜值），供离屏检查写进报告，人工核对配对是否正确
    static func report(in root: NSView) -> [String] {
        var lines: [String] = []
        func visit(_ v: NSView) {
            let element: NSView? = (v as? GeekInputBox)?.field
                ?? (v as? GeekNumericStepper)?.field
                ?? ((v is GeekButton || v is GeekSegmentControl || v is GeekDropdownPill || v is GeekToggleSwitch
                    || v is GeekHotKeyPill || v is GeekProgressSlider) ? v : nil)
            if let e = element {
                // 离屏时系统控件的类型由单元格提供（控件本身报 AXUnknown），这里按单元格的读
                let cellRole = (e as? NSControl)?.cell?.accessibilityRole()
                let role = (e.accessibilityRole() == .unknown ? cellRole : e.accessibilityRole())?.rawValue ?? "-"
                let value = e.accessibilityValue().map { "\($0)" } ?? ""
                let items = (e as? GeekSegmentControl)?.items.joined(separator: " / ") ?? ""
                lines.append([role, name(of: e) ?? "(无名称)", items.isEmpty ? value : items].joined(separator: " | "))
            }
            for sub in v.subviews { visit(sub) }
        }
        visit(root)
        return lines
    }

    /// 每个可交互的自绘控件与输入框都要能被旁白识别并读出名称；返回问题说明（空数组表示通过）
    static func audit(in root: NSView) -> [String] {
        var failures: [String] = []
        func place(_ v: NSView) -> String {
            let f = v.convert(v.bounds, to: nil)
            let hint = [v.toolTip, (v as? GeekDropdownPill).flatMap { $0.accessibilityValue() as? String }].compactMap { $0 }.first ?? ""
            return "\(type(of: v)) at (\(Int(f.minX)), \(Int(f.minY)))" + (hint.isEmpty ? "" : " [\(hint)]")
        }
        func visit(_ v: NSView) {
            switch v {
            case let seg as GeekSegmentControl:
                if seg.items.contains(where: { $0.trimmingCharacters(in: .whitespaces).isEmpty }) || (seg.accessibilityChildren()?.count ?? 0) != seg.items.count {
                    failures.append("\(place(seg)): every segment needs a readable title")
                }
                let children = seg.accessibilityChildren() as? [GeekSegmentAXItem] ?? []
                if !children.allSatisfy({ $0.isAccessibilityEnabled() }) { failures.append("\(place(seg)): selectable segment reported disabled") }
            case let button as OCRPillButton where !button.isHiddenOrHasHiddenAncestor:
                if !button.isAccessibilityElement() || button.accessibilityRole() != .button || name(of: button) == nil {
                    failures.append("OCR: button not exposed with a name: \(button.title)")
                }
            case let box as GeekInputBox:
                if name(of: box.field) == nil { failures.append("\(place(box)): text field has no label") }
            case let stepper as GeekNumericStepper:
                if name(of: stepper.field) == nil { failures.append("\(place(stepper)): stepper text field has no label") }
                let btns = (stepper.accessibilityChildren() ?? []).compactMap { $0 as? GeekStepperButtonAXItem }
                if btns.count != 2 || btns.contains(where: { ($0.accessibilityLabel() ?? "").isEmpty }) {
                    failures.append("\(place(stepper)): stepper decrement/increment buttons need readable labels")
                }
            case is GeekButton, is GeekDropdownPill, is GeekToggleSwitch, is GeekHotKeyPill, is GeekProgressSlider, is GeekWindowCloseButton:
                if v.accessibilityRole() == nil || !v.isAccessibilityElement() { failures.append("\(place(v)): not exposed to VoiceOver") }
                if name(of: v) == nil { failures.append("\(place(v)): no name for VoiceOver") }
            default: break
            }
            for sub in v.subviews { visit(sub) }
        }
        visit(root)
        return failures
    }

    /// 键盘与旁白操作自检：用独立控件模拟空格、方向键与旁白的「按下」「增减」，确认确实触发对应回调
    static func selfTest() -> [String] {
        func key(_ code: UInt16, _ chars: String) -> NSEvent? {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                             characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)
        }
        guard let space = key(49, " "), let right = key(124, "\u{F703}"), let left = key(123, "\u{F702}") else { return ["Could not synthesize key events"] }
        var failures: [String] = []

        var clicks = 0
        let button = GeekButton(title: "OK"); button.onClick = { clicks += 1 }
        button.keyDown(with: space); _ = button.accessibilityPerformPress()
        button.isEnabled = false; button.keyDown(with: space); _ = button.accessibilityPerformPress()
        if clicks != 2 { failures.append("Button: Space and VoiceOver press should click only while enabled (got \(clicks))") }

        let copy = OCRPillButton(title: "Copy")
        var copied = 0
        copy.onClick = { copied += 1 }
        let pressed = copy.accessibilityPerformPress()
        copy.keyDown(with: space)
        if !pressed || copied != 2 { failures.append("OCR: AXPress and Space should each activate once") }

        var toggled: [Bool] = []
        let toggle = GeekToggleSwitch(isOn: false); toggle.onToggle = { toggled.append($0) }
        toggle.keyDown(with: space); _ = toggle.accessibilityPerformPress()
        if toggled != [true, false] || (toggle.accessibilityValue() as? NSNumber)?.intValue != 0 { failures.append("Switch: Space and VoiceOver press should toggle (got \(toggled))") }

        var picked: [Int] = []
        let seg = GeekSegmentControl(items: ["A", "B", "C"]); seg.onSelect = { picked.append($0) }
        seg.keyDown(with: right); seg.keyDown(with: right); seg.keyDown(with: right); seg.keyDown(with: left)
        _ = (seg.accessibilityChildren()?.first as? GeekSegmentAXItem)?.accessibilityPerformPress()
        if picked != [1, 2, 1, 0] { failures.append("Segments: arrows should move one step without wrapping, VoiceOver press should select (got \(picked))") }

        var commits: [CGFloat] = []
        let slider = GeekProgressSlider(value: 0.45); slider.onCommit = { commits.append($0) }
        slider.keyDown(with: right); _ = slider.accessibilityPerformDecrement(); _ = slider.accessibilityPerformDecrement()
        if commits.map({ Int(($0 * 100).rounded()) }) != [50, 45, 40] { failures.append("Slider: arrows and VoiceOver should step by 5% (got \(commits))") }

        var stepperSteps: [Int] = []
        let stepper = GeekNumericStepper(frame: NSRect(x: 0, y: 0, width: 138, height: 28), unit: "s", minusLabel: "Dec", plusLabel: "Inc")
        stepper.onStep = { stepperSteps.append($0) }
        let axBtns = (stepper.accessibilityChildren() ?? []).compactMap { $0 as? GeekStepperButtonAXItem }
        _ = axBtns.first?.accessibilityPerformPress()
        _ = axBtns.last?.accessibilityPerformPress()
        stepper.canDecrement = false
        _ = axBtns.first?.accessibilityPerformPress()
        if stepperSteps != [-1, 1] { failures.append("NumericStepper: VoiceOver decrement/increment should respect enabled state (got \(stepperSteps))") }

        var hotKeyClicks = 0
        let pill = GeekHotKeyPill(); pill.onClick = { hotKeyClicks += 1 }
        pill.configure(label: "⌥A", recording: false); pill.keyDown(with: space)
        pill.configure(label: nil, recording: true); pill.keyDown(with: space)
        if hotKeyClicks != 1 { failures.append("Shortcut field: Space should start recording but be left to the recorder while recording (got \(hotKeyClicks))") }
        return failures
    }
    #endif
}

// MARK: - 按钮

extension GeekButton {
    override var acceptsFirstResponder: Bool { isEnabled && GeekAccessibility.acceptsKeyboardFocus }
    override var canBecomeKeyView: Bool { isEnabled && GeekAccessibility.canBecomeKeyView(self) }
    override func becomeFirstResponder() -> Bool { GeekAccessibility.didBecomeFocused(self, super.becomeFirstResponder()) }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { GeekAccessibility.fillRoundedMask(bounds.insetBy(dx: 0.5, dy: 0.5), radius: 7) }
    override func keyDown(with event: NSEvent) {
        guard GeekAccessibility.isActivationKey(event) else { return super.keyDown(with: event) }
        if isEnabled { onClick?() }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? {
        if let own = super.accessibilityLabel(), !own.isEmpty { return own }
        return title.isEmpty ? toolTip : title
    }
    override func accessibilityHelp() -> String? {
        super.accessibilityHelp() ?? ((title.isEmpty || toolTip == title) ? nil : toolTip)
    }
    override func isAccessibilityEnabled() -> Bool { isEnabled }
    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        onClick?()
        return true
    }
}

// MARK: - 识字与翻译结果按钮

extension OCRPillButton {
    override var acceptsFirstResponder: Bool { onClick != nil && GeekAccessibility.acceptsKeyboardFocus }
    override var canBecomeKeyView: Bool { onClick != nil && GeekAccessibility.canBecomeKeyView(self) }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { GeekAccessibility.fillRoundedMask(bounds.insetBy(dx: 1, dy: 1), radius: 6) }
    override func keyDown(with event: NSEvent) {
        guard GeekAccessibility.isActivationKey(event) else { return super.keyDown(with: event) }
        if !event.isARepeat { _ = activate() }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? {
        if let label = super.accessibilityLabel(), !label.isEmpty { return label }
        return title.isEmpty ? toolTip : title
    }
    override func accessibilityHelp() -> String? { toolTip == accessibilityLabel() ? nil : toolTip }
    override func isAccessibilityEnabled() -> Bool { onClick != nil }
    override func accessibilityPerformPress() -> Bool { activate() }
}

// MARK: - 分段（单选组）

/// 分段控件里的一段，旁白当作单选按钮读
final class GeekSegmentAXItem: NSAccessibilityElement {
    weak var owner: GeekSegmentControl?
    let index: Int

    init(owner: GeekSegmentControl, index: Int) {
        self.owner = owner
        self.index = index
        super.init()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .radioButton }
    override func accessibilityLabel() -> String? {
        guard let owner, owner.items.indices.contains(index) else { return nil }
        return owner.items[index]
    }
    override func isAccessibilityEnabled() -> Bool { owner?.items.indices.contains(index) == true }
    override func accessibilityValue() -> Any? { NSNumber(value: owner?.selectedIndex == index ? 1 : 0) }
    override func accessibilityParent() -> Any? { owner }
    override func accessibilityFrame() -> NSRect { owner?.screenFrame(ofSegment: index) ?? .zero }
    override func accessibilityPerformPress() -> Bool {
        guard isAccessibilityEnabled(), let owner else { return false }
        owner.selectSegment(index)
        return true
    }
}

extension GeekSegmentControl {
    /// 键盘或旁白选中某一段：与鼠标点击一样回调 `onSelect`，选中项不变时不回调
    func selectSegment(_ index: Int) {
        guard items.indices.contains(index), index != selectedIndex else { return }
        selectedIndex = index
        onSelect?(index)
        GeekAccessibility.announceValueChange(self)
    }

    func screenFrame(ofSegment index: Int) -> NSRect {
        let rects = segmentRects()
        guard rects.indices.contains(index), let win = window else { return .zero }
        return win.convertToScreen(convert(rects[index], to: nil))
    }

    override var acceptsFirstResponder: Bool { GeekAccessibility.acceptsKeyboardFocus }
    override var canBecomeKeyView: Bool { GeekAccessibility.canBecomeKeyView(self) }
    override func becomeFirstResponder() -> Bool { GeekAccessibility.didBecomeFocused(self, super.becomeFirstResponder()) }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { GeekAccessibility.fillRoundedMask(bounds.insetBy(dx: 0.5, dy: 0.5), radius: 8) }
    override func keyDown(with event: NSEvent) {
        guard let step = GeekAccessibility.arrowStep(event), !items.isEmpty else { return super.keyDown(with: event) }
        selectSegment(min(items.count - 1, max(0, selectedIndex + step)))
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .radioGroup }
    override func isAccessibilityEnabled() -> Bool { !items.isEmpty }
    override func accessibilityChildren() -> [Any]? {
        if accessibilityItems.count != items.count {
            accessibilityItems = items.indices.map { GeekSegmentAXItem(owner: self, index: $0) }
        }
        return accessibilityItems
    }
    override func accessibilityHitTest(_ point: NSPoint) -> Any? {
        guard let win = window, let children = accessibilityChildren() as? [GeekSegmentAXItem] else { return self }
        let local = convert(win.convertPoint(fromScreen: point), from: nil)
        return segmentRects().firstIndex { $0.contains(local) }.map { children[$0] } ?? self
    }
}

// MARK: - 下拉

extension GeekDropdownPill {
    override var acceptsFirstResponder: Bool { GeekAccessibility.acceptsKeyboardFocus }
    override var canBecomeKeyView: Bool { GeekAccessibility.canBecomeKeyView(self) }
    override func becomeFirstResponder() -> Bool { GeekAccessibility.didBecomeFocused(self, super.becomeFirstResponder()) }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { GeekAccessibility.fillRoundedMask(bounds.insetBy(dx: 0.5, dy: 0.5), radius: 7) }
    override func keyDown(with event: NSEvent) {
        guard GeekAccessibility.isActivationKey(event) || GeekAccessibility.arrowStep(event) != nil else { return super.keyDown(with: event) }
        openMenu()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .popUpButton }
    override func accessibilityValue() -> Any? {
        customDisplayTitle ?? (items.indices.contains(selectedIndex) ? items[selectedIndex] : nil)
    }
    override func accessibilityPerformPress() -> Bool { openMenu(); return true }
    override func accessibilityPerformShowMenu() -> Bool { openMenu(); return true }
}

// MARK: - 开关

extension GeekToggleSwitch {
    func toggleFromUser() {
        isOn.toggle()
        onToggle?(isOn)
        GeekAccessibility.announceValueChange(self)
    }

    override var acceptsFirstResponder: Bool { GeekAccessibility.acceptsKeyboardFocus }
    override var canBecomeKeyView: Bool { GeekAccessibility.canBecomeKeyView(self) }
    override func becomeFirstResponder() -> Bool { GeekAccessibility.didBecomeFocused(self, super.becomeFirstResponder()) }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        let r = bounds.insetBy(dx: 0.5, dy: 0.5)
        GeekAccessibility.fillRoundedMask(r, radius: r.height * 0.5)
    }
    override func keyDown(with event: NSEvent) {
        guard GeekAccessibility.isActivationKey(event) else { return super.keyDown(with: event) }
        toggleFromUser()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .checkBox }
    override func accessibilitySubrole() -> NSAccessibility.Subrole? { .switch }
    override func accessibilityValue() -> Any? { NSNumber(value: isOn ? 1 : 0) }
    override func accessibilityPerformPress() -> Bool { toggleFromUser(); return true }
}

// MARK: - 快捷键框

extension GeekHotKeyPill {
    override var acceptsFirstResponder: Bool { GeekAccessibility.acceptsKeyboardFocus }
    override var canBecomeKeyView: Bool { GeekAccessibility.canBecomeKeyView(self) }
    override func becomeFirstResponder() -> Bool { GeekAccessibility.didBecomeFocused(self, super.becomeFirstResponder()) }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { GeekAccessibility.fillRoundedMask(bounds.insetBy(dx: 0.5, dy: 0.5), radius: 7) }
    override func keyDown(with event: NSEvent) {
        // 录制中的按键交给窗口的录制拦截处理（空格也可能是要录的键）
        guard !isRecording, GeekAccessibility.isActivationKey(event) else { return super.keyDown(with: event) }
        onClick?()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityValue() -> Any? { text }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }
}

// MARK: - 滑块

extension GeekProgressSlider {
    /// 键盘或旁白按 5% 一档调整，与滚轮一样实时生效并提交
    func nudge(by delta: CGFloat) {
        let pct = (min(1.0, max(0.0, value + delta)) * 100.0).rounded()
        let next = pct <= 1.0 ? 0.0 : pct / 100.0
        guard abs(next - value) > 0.001 else { return }
        value = next
        onChange?(next)
        onCommit?(next)
        GeekAccessibility.announceValueChange(self)
    }

    override var acceptsFirstResponder: Bool { GeekAccessibility.acceptsKeyboardFocus }
    override var canBecomeKeyView: Bool { GeekAccessibility.canBecomeKeyView(self) }
    override func becomeFirstResponder() -> Bool { GeekAccessibility.didBecomeFocused(self, super.becomeFirstResponder()) }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { GeekAccessibility.fillRoundedMask(bounds.insetBy(dx: 1, dy: 1), radius: 6) }
    override func keyDown(with event: NSEvent) {
        guard GeekAccessibility.arrowStep(event) != nil else { return super.keyDown(with: event) }
        let up = event.keyCode == 124 || event.keyCode == 126 // → ↑ 增大，← ↓ 减小
        nudge(by: up ? 0.05 : -0.05)
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .slider }
    override func accessibilityValue() -> Any? { NSNumber(value: Int((value * 100).rounded())) }
    override func accessibilityValueDescription() -> String? {
        let pct = Int((value * 100).rounded())
        return pct == 0 ? zeroLabel : "\(pct)%"
    }
    override func accessibilityMinValue() -> Any? { NSNumber(value: 0) }
    override func accessibilityMaxValue() -> Any? { NSNumber(value: 100) }
    override func accessibilityPerformIncrement() -> Bool { nudge(by: 0.05); return true }
    override func accessibilityPerformDecrement() -> Bool { nudge(by: -0.05); return true }
}

// MARK: - 关闭按钮、品牌版本号、服务列表行与状态行

extension GeekWindowCloseButton {
    private var circleRect: NSRect {
        let d: CGFloat = 12
        return NSRect(x: GeekTheme.snap(bounds.midX - d * 0.5), y: GeekTheme.snap(bounds.midY - d * 0.5), width: d, height: d)
    }

    override var acceptsFirstResponder: Bool { GeekAccessibility.acceptsKeyboardFocus }
    override var canBecomeKeyView: Bool { GeekAccessibility.canBecomeKeyView(self) }
    override var focusRingMaskBounds: NSRect { circleRect }
    override func drawFocusRingMask() { NSGraphicsContext.current?.cgContext.fillEllipse(in: circleRect) }
    override func keyDown(with event: NSEvent) {
        guard GeekAccessibility.isActivationKey(event) else { return super.keyDown(with: event) }
        performWindowAction()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilitySubrole() -> NSAccessibility.Subrole? {
        switch kind {
        case .close:    return .closeButton
        case .minimize: return .minimizeButton
        case .zoom:     return .zoomButton
        }
    }
    override func accessibilityLabel() -> String? {
        if let explicit = super.accessibilityLabel(), !explicit.isEmpty { return explicit }
        switch kind {
        case .close:    return L("关闭设置")
        case .minimize: return L("最小化设置")
        case .zoom:     return L("缩放设置窗口")
        }
    }
    override func accessibilityPerformPress() -> Bool { performWindowAction(); return true }
}

extension GeekBrandTitleView {
    override var acceptsFirstResponder: Bool { onVersionClick != nil && GeekAccessibility.acceptsKeyboardFocus }
    override var canBecomeKeyView: Bool { onVersionClick != nil && GeekAccessibility.canBecomeKeyView(self) }
    override var focusRingMaskBounds: NSRect { interactiveRect }
    override func drawFocusRingMask() { GeekAccessibility.fillRoundedMask(interactiveRect, radius: 5.5) }
    override func keyDown(with event: NSEvent) {
        guard onVersionClick != nil, GeekAccessibility.isActivationKey(event) else { return super.keyDown(with: event) }
        onVersionClick?()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { onVersionClick != nil ? .button : .staticText }
    override func accessibilityLabel() -> String? {
        if let update = availableUpdateVersion {
            return "Peekly \(versionText), \(L("有新版本 v%@", update))"
        }
        return "Peekly \(versionText)"
    }
    override func accessibilityHelp() -> String? {
        if let update = availableUpdateVersion {
            return L("发现新版本 v%@ · 点击更新", update)
        }
        return onVersionClick != nil ? L("点击检查更新") : nil
    }
    override func accessibilityPerformPress() -> Bool {
        guard let action = onVersionClick else { return false }
        action()
        return true
    }
}

extension ProviderRowCellView {
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityValue() -> Any? {
        "\(titleText), " + (isPrimary ? L("使用中") : (isReady ? L("已就绪") : L("填 Key")))
    }
}

extension GeekDotLabel {
    override func isAccessibilityElement() -> Bool { !text.isEmpty }
    override func accessibilityRole() -> NSAccessibility.Role? { .staticText }
    override func accessibilityValue() -> Any? { detail.isEmpty ? text : "\(text), \(detail)" }
}

// MARK: - 一体化数值步进输入框

final class GeekStepperButtonAXItem: NSAccessibilityElement {
    weak var owner: GeekNumericStepper?
    let delta: Int

    init(owner: GeekNumericStepper, delta: Int) {
        self.owner = owner
        self.delta = delta
        super.init()
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { delta < 0 ? owner?.minusLabel : owner?.plusLabel }
    override func isAccessibilityEnabled() -> Bool {
        guard let owner else { return false }
        return delta < 0 ? owner.canDecrement : owner.canIncrement
    }
    override func accessibilityParent() -> Any? { owner }
    override func accessibilityFrame() -> NSRect {
        guard let owner, let win = owner.window else { return .zero }
        let w = GeekNumericStepper.wingWidth
        let local = delta < 0
            ? NSRect(x: 0, y: 0, width: w, height: owner.bounds.height)
            : NSRect(x: owner.bounds.width - w, y: 0, width: w, height: owner.bounds.height)
        return win.convertToScreen(owner.convert(local, to: nil))
    }
    override func accessibilityPerformPress() -> Bool {
        guard isAccessibilityEnabled(), let owner else { return false }
        owner.triggerStep(delta)
        return true
    }
}

extension GeekNumericStepper {
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? {
        if axButtonsCache == nil {
            axButtonsCache = [
                GeekStepperButtonAXItem(owner: self, delta: -1),
                GeekStepperButtonAXItem(owner: self, delta: 1),
            ]
        }
        guard let btns = axButtonsCache, btns.count == 2 else { return [field] }
        return [btns[0], field, btns[1]]
    }
}
