import AppKit
import CoreGraphics
import Foundation
import MSnipCore
import QuartzCore

/// 选区动图/视频录制的商业级磨砂白底悬浮控制条（倒计时、录制中、封装中均保持同心圆角与精确像素对齐）
final class RecordingControlBarView: NSView {
    enum Action {
        case selectFormat(RecordingFormat)
        case toggleMicrophone
        case pauseToAdjust
        case toggleInteractionHUD
        case toggleDrawing
        case clearDrawings
        case startRecording
        case togglePause
        case finishTrim
        case finishSave
        case finishSaveAs
        case finishCopy
        case cancel
    }

    static let barHeight: CGFloat = 44
    static let shadowPad: CGFloat = 12
    private static let outerPad: CGFloat = 7
    private static let btnH: CGFloat = 30
    private static let btnRadius: CGFloat = 7.5
    private static let coral = MSnipUITheme.rgba(0xED364FFF)

    var onAction: ((Action) -> Void)?
    var format: RecordingFormat = .gif { didSet { refreshLayout() } }
    var microphoneEnabled: Bool = false { didSet { refreshLayout() } }
    var interactionHUDEnabled: Bool = true { didSet { refreshLayout() } }
    var isDrawingActive: Bool = false { didSet { refreshLayout() } }
    var phase = RecordingPhase.adjusting { didSet { refreshLayout() } }
    private var isPaused: Bool { phase == .paused }
    private var isEncoding: Bool { phase == .encoding || phase == .saving }
    var elapsedSeconds: TimeInterval = 0 { didSet { needsDisplay = true } }
    var isHostedOverGlassBackdrop: Bool = false

    private struct HitSlot {
        let rect: CGRect
        let tip: String
        let action: Action
        let draw: (CGContext, CGRect, Bool) -> Void
    }

    private var slots: [HitSlot] = []
    private var hoveredIdx: Int?
    private var dividerX: CGFloat?
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 320, height: Self.barHeight + Self.shadowPad * 2))
        refreshLayout()
    }

    @available(*, unavailable)
    required convenience init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.insetBy(dx: Self.shadowPad, dy: Self.shadowPad).contains(local) else { return nil }
        return super.hitTest(point)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        refreshBoundsTrackingArea(mouseMoved: true)
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let next = slots.firstIndex(where: { $0.rect.contains(p) })
        if next != nil { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() }
        if next != hoveredIdx {
            hoveredIdx = next
            if let i = next, slots.indices.contains(i) {
                FloatingTooltipHUD.show(slots[i].tip, anchorRectInView: slots[i].rect, of: self)
            } else {
                FloatingTooltipHUD.hide(for: self)
            }
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        hoveredIdx = nil
        FloatingTooltipHUD.hide(for: self)
        needsDisplay = true
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { FloatingTooltipHUD.hide(for: self) }
    }

    override func mouseDown(with event: NSEvent) {
        FloatingTooltipHUD.hide(for: self)
        guard !isEncoding else { return }
        let p = convert(event.locationInWindow, from: nil)
        guard let s = slots.first(where: { $0.rect.contains(p) }) else { return }
        if case .finishSave = s.action, event.modifierFlags.contains(.option) { onAction?(.finishSaveAs) }
        else if case .toggleDrawing = s.action, event.modifierFlags.contains(.option) { onAction?(.clearDrawings) }
        else { onAction?(s.action) }
    }

    func refreshLayout() {
        var list: [HitSlot] = []
        let pad = Self.shadowPad
        let y = pad + Self.outerPad
        let h = Self.btnH
        dividerX = nil

        if isEncoding {
            hoveredIdx = nil
            FloatingTooltipHUD.hide(for: self)
            setFrameSize(NSSize(width: 224 + pad * 2, height: Self.barHeight + pad * 2))
            slots = []
            needsDisplay = true
            return
        }

        let hudTip = interactionHUDEnabled
            ? L("已开启：录屏显示鼠标点击波纹与快捷键角标（点击关闭）")
            : L("已关闭：点击开启录屏鼠标波纹与快捷键角标回显")
        let tagW = Self.formatTagWidth(for: format.badgeTitle)
        var x: CGFloat = pad + Self.outerPad

        if case .countdown = phase {
            let lblW = ceil((L("即将录屏") as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12.5, weight: .semibold)]).width)
            let divX = round(pad + 12 + 22 + 8 + lblW + 7 + tagW + 10)
            dividerX = divX
            x = divX + 11
            list.append(iconSlot(x: &x, y: y, symbol: "crop", tip: L("暂停倒计时并微调选区 / 切换格式 / 麦克风"), tint: MSnipUITheme.inkPrimary, action: .pauseToAdjust))
            let nowW = max(94, ceil(GeekTheme.measureTextWidth(L("立即开始"), font: NSFont.systemFont(ofSize: 12.0, weight: .semibold)) + 28))
            let nowRect = CGRect(x: x, y: y, width: nowW, height: h)
            list.append(HitSlot(rect: nowRect, tip: L("跳过倒计时立即开始录制 (↩)"), action: .startRecording) { ctx, rect, hov in
                MSnipUITheme.drawPrimaryCTA(ctx: ctx, rect: rect, radius: Self.btnRadius, color: MSnipUITheme.danger, hovered: hov)
                Self.drawIconAndLabel(symbol: "play.fill", symPt: 9.5, text: L("立即开始"), in: rect, color: .white)
            })
            x += nowW + 6
            list.append(iconSlot(x: &x, y: y, symbol: "xmark", tip: L("取消录制 (Esc)"), tint: MSnipUITheme.inkSecondary, filledBg: true, action: .cancel))
        } else if !phase.isCapturing {
            for fmt in RecordingFormat.allCases {
                let active = (format == fmt)
                let r = CGRect(x: x, y: y, width: 46, height: h)
                list.append(HitSlot(rect: r, tip: L("切换为 %@ 格式", fmt.badgeTitle), action: .selectFormat(fmt)) { ctx, rect, hov in
                    ToolbarView.drawButtonBg(ctx: ctx, rect: rect, active: active, hovered: hov)
                    Self.drawOpticalLabel(fmt.badgeTitle, in: rect, font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold), color: active ? MSnipUITheme.accent : MSnipUITheme.inkSecondary)
                })
                x += 48
            }
            let micOn = (format == .mp4 && microphoneEnabled)
            let micTip: String = {
                if format == .gif { return L("开启麦克风旁白收音（将自动切换为 MP4）") }
                return micOn ? L("已开启麦克风旁白收音（点击关闭）") : L("点击开启麦克风旁白收音 (MP4)")
            }()
            let micTint = micOn ? MSnipUITheme.accent : (format == .mp4 ? MSnipUITheme.inkPrimary : MSnipUITheme.inkSecondary)
            list.append(iconSlot(x: &x, y: y, symbol: micOn ? "mic.fill" : "mic.slash", tip: micTip, tint: micTint, active: micOn, action: .toggleMicrophone))
            list.append(iconSlot(x: &x, y: y, symbol: "cursorarrow.click.2", tip: hudTip, tint: interactionHUDEnabled ? MSnipUITheme.accent : MSnipUITheme.inkPrimary, active: interactionHUDEnabled, action: .toggleInteractionHUD))
            x += 4
            let recW = max(96, ceil(GeekTheme.measureTextWidth(L("开始录制"), font: NSFont.systemFont(ofSize: 12.0, weight: .semibold)) + 28))
            let recRect = CGRect(x: x, y: y, width: recW, height: h)
            list.append(HitSlot(rect: recRect, tip: L("开始录制选区画面 (↩)"), action: .startRecording) { ctx, rect, hov in
                MSnipUITheme.drawPrimaryCTA(ctx: ctx, rect: rect, radius: Self.btnRadius, color: MSnipUITheme.danger, hovered: hov)
                Self.drawDotAndLabel(text: L("开始录制"), in: rect, color: .white)
            })
            x += recW + 6
            list.append(iconSlot(x: &x, y: y, symbol: "xmark", tip: L("取消 (Esc)"), tint: MSnipUITheme.inkSecondary, filledBg: true, action: .cancel))
        } else {
            let timerW = ceil(("00:00" as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)]).width)
            let divX = round(pad + 12 + 12 + 7 + timerW + 7 + tagW + 10)
            dividerX = divX
            x = divX + 10
            list.append(iconSlot(x: &x, y: y, symbol: "cursorarrow.click.2", tip: hudTip, tint: interactionHUDEnabled ? MSnipUITheme.accent : MSnipUITheme.inkPrimary, active: interactionHUDEnabled, action: .toggleInteractionHUD))
            let drawTip = isDrawingActive ? L("关闭录屏标注工具条（回到框内正常点击操作 · ⌥+点击清空全部）") : L("开启录屏实时标注工具条（画笔 / 荧光笔 / 箭头 / 框选 / 序号 / 文字 / 聚光灯 / 激光渐隐）")
            list.append(iconSlot(x: &x, y: y, symbol: "pencil.tip.crop.circle", tip: drawTip, tint: isDrawingActive ? MSnipUITheme.danger : MSnipUITheme.inkPrimary, active: isDrawingActive, action: .toggleDrawing))
            let pauseSym = isPaused ? "play.fill" : "pause.fill"
            let pauseTip = isPaused ? L("继续录制 (Space)") : L("暂停录制 (Space)")
            list.append(iconSlot(x: &x, y: y, symbol: pauseSym, tip: pauseTip, tint: isPaused ? MSnipUITheme.warning : MSnipUITheme.inkPrimary, action: .togglePause))
            let editTip = format == .mp4
                ? L("结束录制并打开剪辑窗口（裁切 / 删片段 / 倍速 / 转 GIF）")
                : L("结束录制并打开剪辑窗口（裁切 / 删片段 / 倍速 / 抽帧）")
            list.append(iconSlot(x: &x, y: y, symbol: "scissors", tip: editTip, tint: MSnipUITheme.inkPrimary, action: .finishTrim))
            list.append(iconSlot(x: &x, y: y, symbol: "square.and.arrow.down", tip: L("结束并保存 %@ 到默认目录（按住 ⌥ 点击另存为）", format.badgeTitle), tint: MSnipUITheme.inkPrimary, action: .finishSave))
            list.append(iconSlot(x: &x, y: y, symbol: "xmark", tip: L("放弃录制 (Esc)"), tint: MSnipUITheme.danger, action: .cancel))
            x += 2
            let okW = max(68, ceil(GeekTheme.measureTextWidth(L("完成"), font: NSFont.systemFont(ofSize: 12.0, weight: .semibold)) + 28))
            let okRect = CGRect(x: x, y: y, width: okW, height: h)
            list.append(HitSlot(rect: okRect, tip: L("完成并复制 %@ 到剪贴板 (↩)", format.badgeTitle), action: .finishCopy) { ctx, rect, hov in
                MSnipUITheme.drawPrimaryCTA(ctx: ctx, rect: rect, radius: Self.btnRadius, hovered: hov)
                Self.drawIconAndLabel(symbol: "checkmark", symPt: 10.5, text: L("完成"), in: rect, color: .white)
            })
            x += okW
        }

        slots = list
        if let idx = hoveredIdx, !list.indices.contains(idx) {
            hoveredIdx = nil
            FloatingTooltipHUD.hide(for: self)
        }
        let rightEdge = list.last?.rect.maxX ?? x
        setFrameSize(NSSize(width: round(rightEdge + Self.outerPad + pad), height: Self.barHeight + pad * 2))
        needsDisplay = true
    }

    @inline(never)
    private func iconSlot(x: inout CGFloat, y: CGFloat, symbol: String, tip: String, tint: NSColor, active: Bool = false, filledBg: Bool = false, action: Action) -> HitSlot {
        let r = CGRect(x: x, y: y, width: Self.btnH, height: Self.btnH)
        x += Self.btnH + 4
        return HitSlot(rect: r, tip: tip, action: action) { ctx, rect, hov in
            if filledBg && !hov && !active {
                ctx.fillRoundedRect(rect, radius: Self.btnRadius, color: MSnipUITheme.subtleFill.cgColor)
            } else {
                ToolbarView.drawButtonBg(ctx: ctx, rect: rect, active: active, hovered: hov)
            }
            ToolbarView.drawSymbol(symbol, in: rect, alpha: 0.95, tint: tint)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let pad = Self.shadowPad
        let barRect = bounds.insetBy(dx: pad, dy: pad)
        if !(isHostedOverGlassBackdrop && GeekTheme.usesGlassSurface) {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 10, color: MSnipUITheme.rgba(0x00000033).cgColor)
            ctx.setFillColor(MSnipUITheme.cardBg.cgColor)
            ctx.addPath(CGPath(roundedRect: barRect, cornerWidth: 12.0, cornerHeight: 12.0, transform: nil))
            ctx.fillPath()
            ctx.restoreGState()
            MSnipUITheme.drawPorcelainBar(ctx: ctx, bounds: barRect, radius: 12.0)
        }

        if isEncoding {
            Self.drawOpticalLabel(phase == .saving ? L("正在保存录屏…") : L("正在封装 %@…", format.badgeTitle), in: barRect, font: NSFont.systemFont(ofSize: 12.5, weight: .semibold), color: MSnipUITheme.accent)
            return
        }

        if case .countdown(let cd) = phase {
            let chipSize: CGFloat = 22
            let chipRect = CGRect(x: pad + 12, y: round(barRect.midY - chipSize * 0.5), width: chipSize, height: chipSize)
            ctx.setFillColor(Self.coral.withAlphaComponent(0.14).cgColor)
            ctx.fillEllipse(in: chipRect)
            ctx.setStrokeColor(Self.coral.withAlphaComponent(0.55).cgColor)
            ctx.setLineWidth(1.25)
            ctx.strokeEllipse(in: chipRect.insetBy(dx: 0.75, dy: 0.75))
            Self.drawOpticalLabel("\(cd)", in: chipRect, font: NSFont.monospacedDigitSystemFont(ofSize: 12.0, weight: .bold), color: Self.coral, yBias: 0)

            let lblFont = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
            let lblW = ceil((L("即将录屏") as NSString).size(withAttributes: [.font: lblFont]).width)
            let lblRect = CGRect(x: chipRect.maxX + 8, y: barRect.minY, width: lblW, height: barRect.height)
            Self.drawOpticalLabel(L("即将录屏"), in: lblRect, font: lblFont, color: MSnipUITheme.inkPrimary)
            Self.drawFormatTag(format.badgeTitle, atX: lblRect.maxX + 7, midY: barRect.midY, in: ctx)
        } else if phase.isCapturing {
            MSnipUITheme.drawStatusDot(ctx: ctx, center: CGPoint(x: pad + 18, y: barRect.midY), color: isPaused ? MSnipUITheme.warning : MSnipUITheme.danger, halo: true)
            let txt = String(format: "%02d:%02d", Int(elapsedSeconds) / 60, Int(elapsedSeconds) % 60)
            let tFont = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
            let tW = ceil((txt as NSString).size(withAttributes: [.font: tFont]).width)
            let tRect = CGRect(x: pad + 31, y: barRect.minY, width: tW, height: barRect.height)
            Self.drawOpticalLabel(txt, in: tRect, font: tFont, color: MSnipUITheme.inkPrimary, yBias: 0)
            Self.drawFormatTag(format.badgeTitle, atX: tRect.maxX + 7, midY: barRect.midY, in: ctx)
        }

        if let dx = dividerX {
            ctx.setFillColor(MSnipUITheme.borderHairline.cgColor)
            ctx.fill(CGRect(x: dx, y: round(barRect.midY - 10), width: 1, height: 20))
        }

        for (i, s) in slots.enumerated() {
            s.draw(ctx, s.rect, hoveredIdx == i)
        }
    }

    private static func formatTagWidth(for badge: String) -> CGFloat {
        let f = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .bold)
        return ceil((badge as NSString).size(withAttributes: [.font: f]).width + 12)
    }

    @inline(never)
    private static func drawFormatTag(_ badge: String, atX x: CGFloat, midY: CGFloat, in ctx: CGContext) {
        let w = formatTagWidth(for: badge)
        let r = CGRect(x: round(x), y: round(midY - 9.5), width: w, height: 19)
        ctx.drawRoundedRect(r.insetBy(dx: 0.5, dy: 0.5), radius: 5, fill: MSnipUITheme.subtleFill.cgColor, stroke: MSnipUITheme.borderHairline.cgColor, lineWidth: 1.0)
        drawOpticalLabel(badge, in: r, font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .bold), color: MSnipUITheme.inkSecondary, yBias: 0)
    }

    @inline(never)
    private static func drawIconAndLabel(symbol: String, symPt: CGFloat, text: String, in rect: CGRect, color: NSColor) {
        let font = NSFont.systemFont(ofSize: 12.0, weight: .semibold)
        let symW = GeekTheme.symbolEntry(symbol, pointSize: symPt, weight: .bold)?.pointSize.width ?? 10
        let textW = GeekTheme.measureTextWidth(text, font: font)
        let gap: CGFloat = 5.0
        let sx = GeekTheme.snap(rect.midX - (symW + gap + textW) * 0.5)
        GeekTheme.drawSymbol(symbol, pointSize: symPt, weight: .bold, in: CGRect(x: sx, y: rect.minY, width: symW, height: rect.height), alpha: 1.0, tint: color)
        GeekTheme.drawText(text, in: CGRect(x: sx + symW + gap, y: rect.minY, width: max(12, rect.maxX - (sx + symW + gap) - 4), height: rect.height), font: font, color: color)
    }

    @inline(never)
    private static func drawDotAndLabel(text: String, in rect: CGRect, color: NSColor) {
        let font = NSFont.systemFont(ofSize: 12.0, weight: .semibold)
        let textW = GeekTheme.measureTextWidth(text, font: font)
        let sx = GeekTheme.snap(rect.midX - (7 + 6 + textW) * 0.5)
        MSnipUITheme.drawStatusDot(ctx: NSGraphicsContext.current!.cgContext, center: CGPoint(x: sx + 3.5, y: rect.midY), color: color, halo: false)
        GeekTheme.drawText(text, in: CGRect(x: sx + 13, y: rect.minY, width: max(12, rect.maxX - (sx + 13) - 4), height: rect.height), font: font, color: color)
    }

    @inline(never)
    private static func drawOpticalLabel(_ text: String, in rect: CGRect, font: NSFont, color: NSColor, yBias: CGFloat = 0) {
        GeekTheme.drawText(text, in: rect.offsetBy(dx: 0, dy: yBias), font: font, color: color, align: .center)
    }
}
