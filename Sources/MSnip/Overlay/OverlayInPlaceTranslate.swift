import AppKit
import CoreGraphics
import CoreText
import Foundation
import MSnipCore

/// 截图选区内原位译文覆盖视图（纯画面无遮挡展示段落级译文 + 按住对比原图 + 右键即时切换目标语言重译）
final class InPlaceTranslationOverlayView: NSView {
    struct Source {
        let rect: CGRect
        let annotations: [Annotation]
        let image: CGImage
        let recognition: Task<[OCRParagraphBlock], Never>
        var seed: OCRDualPaneSeed?
    }

    var source: Source? { didSet { needsDisplay = true } }
    var translatedImage: CGImage? { didSet { needsDisplay = true; onStateChanged?() } }
    /// 流式翻译中的预览，只用于屏幕显示；复制、保存、贴图只认整段译完的 `translatedImage`，中途导出仍是原图
    var streamingPreview: CGImage? { didSet { needsDisplay = true } }
    var statusBanner: String? { didSet { if statusBanner != oldValue { onStateChanged?() } } }
    var isTranslating = false
    fileprivate weak var previewRenderer: InPlaceStreamCoalescer?
    var activeTask: Task<Void, Never>? {
        // 旧请求可能还在等待网络取消，先停止其预览回填，避免切换语言后闪回旧译文。
        willSet { previewRenderer?.finish(); activeTask?.cancel() }
    }
    var onStateChanged: (() -> Void)?
    var onSwitchTargetLang: ((TranslationTargetLang) -> Void)?
    var onOpenDualPane: (() -> Void)?
    var onExitInPlace: (() -> Void)?
    private(set) var comparingOriginal = false { didSet { needsDisplay = true; onStateChanged?() } }

    private static let quickLangs: [TranslationTargetLang] = [
        .autoZhEn, .zhHans, .zhHant, .en, .ja, .ko, .fr, .de, .es
    ]

    deinit { activeTask?.cancel(); source?.recognition.cancel() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if translatedImage != nil || streamingPreview != nil { comparingOriginal = true }
    }

    override func mouseUp(with event: NSEvent) {
        comparingOriginal = false
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        let curLang = TranslationService.shared.settings.targetLang
        m.addActionItem(L("切换目标语种并原位重译")).isEnabled = false
        for (i, lang) in Self.quickLangs.enumerated() {
            m.addActionItem(lang.displayName, target: self, action: #selector(pickTargetLang(_:)), tag: i).state = (lang == curLang) ? .on : .off
        }
        m.addItem(.separator())
        m.addActionItem(L("打开双栏流式对照窗…"), target: self, action: #selector(openDual))
        m.addActionItem(L("退出原位翻译"), target: self, action: #selector(exitTranslate))
        return m
    }

    @objc private func pickTargetLang(_ sender: NSMenuItem) {
        guard Self.quickLangs.indices.contains(sender.tag) else { return }
        onSwitchTargetLang?(Self.quickLangs[sender.tag])
    }

    @objc private func openDual() { onOpenDualPane?() }
    @objc private func exitTranslate() { onExitInPlace?() }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let activeCG = comparingOriginal ? source?.image : (translatedImage ?? streamingPreview ?? source?.image)
        if let cg = activeCG {
            ctx.saveGState()
            ctx.translateBy(x: 0, y: bounds.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(cg, in: bounds)
            ctx.restoreGState()
        }
    }
}

/// 覆盖层页内段落级原位截图翻译 (`译` / `Y`) 扩展：支持导出/复制/贴出已翻译图片及右键快速切换目标语言
@MainActor
extension OverlayView {
    /// 底图在当前截图会话内固定。必须核对完整标注，移动或改色并不会改变标注数量。
    func inPlaceSource(for rect: CGRect) -> InPlaceTranslationOverlayView.Source? {
        guard let source = inPlaceTranslateView?.source, source.rect == rect, source.annotations == doc.objects else { return nil }
        return source
    }

    /// 供选区外部顶部 HUD 胶囊显示翻译进度或对比提示，彻底避免小截图内被气泡遮挡译文
    var inPlaceTranslateHUDTag: String? {
        guard let tr = inPlaceTranslateView, !tr.isHidden else { return nil }
        if let banner = tr.statusBanner, !banner.isEmpty { return banner }
        if tr.translatedImage != nil {
            if tr.comparingOriginal { return L("原图预览中") }
            // 左下角快捷键卡片已列出全部按键；卡片隐藏时在这里补上最常用的「⇧↩ 复制译文」
            return showShortcutTips ? L("已翻译 · 按住对比 · 右键切语种") : L("已翻译 · ⇧↩ 复制译文 · 右键切语种")
        }
        return nil
    }

    /// 原位译文已经出来（不在翻译中、未收起）
    var inPlaceTranslationReady: Bool {
        guard !isRecordingMode, toolbar.inPlaceTranslateActive, let tr = inPlaceTranslateView, !tr.isHidden else { return false }
        return tr.translatedImage != nil && !tr.isTranslating
    }

    func toggleInPlaceTranslate() {
        if toolbar.inPlaceTranslateActive {
            deactivateInPlaceTranslate()
        } else {
            activateInPlaceTranslate()
        }
    }

    func activateInPlaceTranslate(targetLangOverride: TranslationTargetLang? = nil) {
        commitTextEditing()
        if selection == nil, let snap = hoveredAutoRect { selection = snap }
        guard let sel = selection, sel.width >= 12, sel.height >= 12 else {
            ToastHUD.show(message: L("请先框选需要原位翻译的区域"))
            return
        }
        if let lang = targetLangOverride {
            TranslationService.shared.updateSettings { $0.targetLang = lang }
        }
        let cfg = TranslationService.shared.settings
        let targetLang = targetLangOverride ?? cfg.targetLang
        let dispatch = cfg.resolveDispatch()
        let activeProfile: TranslationProviderProfile
        let skippedDefault: SkippedDefaultServiceNotice?
        switch dispatch {
        case .ready(let profile, let skipped):
            activeProfile = profile
            skippedDefault = skipped
        case .unavailable:
            if toolbar.inPlaceTranslateActive { deactivateInPlaceTranslate() }
            ToastHUD.show(
                message: dispatch.unavailableHeadline,
                subtitle: dispatch.unavailableGuidance,
                actionTitle: L("配置翻译接口 ›"),
                essential: true,
                onAction: { [weak self] in
                    if let open = self?.onOpenTranslationSettings {
                        open()
                    } else {
                        NotificationCenter.default.post(name: .msnipOpenTranslationSettings, object: nil)
                    }
                }
            )
            return
        }

        let previous = inPlaceSource(for: sel)
        guard let baked = previous?.image ?? AnnotationRenderer.bakeExportImage(
            sampler: snapshot.sampler,
            selection: sel,
            imageScale: snapshot.scaleFactor,
            annotations: doc.objects
        ) else { return }

        activeTool = nil
        eyedropperActive = false
        selectedObjectIndex = nil
        toolbar.inPlaceTranslateActive = true

        let overlay = inPlaceTranslateView ?? {
            let v = InPlaceTranslationOverlayView(frame: sel)
            v.onStateChanged = { [weak self] in self?.syncGPUChromeLayers(); self?.needsDisplay = true }
            v.onSwitchTargetLang = { [weak self] lang in self?.activateInPlaceTranslate(targetLangOverride: lang) }
            v.onOpenDualPane = { [weak self] in self?.exportAndFinish(mode: .translateWindow) }
            v.onExitInPlace = { [weak self] in self?.deactivateInPlaceTranslate() }
            addSubview(v, positioned: .below, relativeTo: toolbar)
            inPlaceTranslateView = v
            return v
        }()
        overlay.frame = sel
        // 切换目标语种只重启翻译；识字未完成时等待同一个任务，完成后直接取回段落。
        if previous == nil { overlay.source?.recognition.cancel() }
        let recognition = previous?.recognition ?? Task { await VisionTextExtractor.recognizeParagraphsOffMain(cgImage: baked) }
        overlay.source = .init(rect: sel, annotations: doc.objects, image: baked, recognition: recognition)
        overlay.translatedImage = nil; overlay.streamingPreview = nil
        overlay.isTranslating = true
        let activeName = activeProfile.displayName
        if let skipped = skippedDefault {
            overlay.statusBanner = L("%@ · 本次改用「%@」译为%@…", skipped.shortReasonText, activeName, targetLang.displayName)
        } else {
            overlay.statusBanner = L("正在用「%@」译为%@…", activeName, targetLang.displayName)
        }
        overlay.isHidden = false
        updateToolbarLayout(); syncGPUChromeLayers()
        needsDisplay = true

        let hostWin = self.window
        overlay.activeTask = Task { @MainActor [weak self, weak overlay] in
            guard let self, let overlay, !Task.isCancelled, self.toolbar.inPlaceTranslateActive else { return }
            let blocks = await recognition.value
            guard !Task.isCancelled, self.toolbar.inPlaceTranslateActive else { return }
            guard !blocks.isEmpty else {
                overlay.isTranslating = false
                overlay.statusBanner = nil
                self.deactivateInPlaceTranslate()
                ToastHUD.show(message: L("选区内未检测到可翻译的文字"))
                return
            }

            let imgScale = max(1.0, self.snapshot.scaleFactor)
            // 流式渲染合并器：单后台渲染槽位 + 150ms 节流（新段落收尾或首帧立即绘制），流结束由最终全量烘焙覆盖，确保零抖动、零重叠
            let coalescer = InPlaceStreamCoalescer(
                baked: baked,
                blocks: blocks,
                scale: imgScale,
                applyPreview: { [weak self, weak overlay] preview in
                    guard let self, let overlay, self.toolbar.inPlaceTranslateActive else { return }
                    overlay.streamingPreview = preview
                }
            )
            overlay.previewRenderer = coalescer
            defer { coalescer.finish() }

            do {
                let srcTexts = blocks.map(\.text)
                let batch = try await TranslationService.shared.translateBatchLines(
                    lines: srcTexts,
                    targetOverride: targetLang,
                    hostWindow: hostWin,
                    onPartial: { [weak self, weak overlay] parsed in
                        guard let self, let overlay, !coalescer.isFinished, self.toolbar.inPlaceTranslateActive else { return }
                        if blocks.count > 1 {
                            let progress = "\(parsed.readyCount)/\(blocks.count)"
                            if let skipped = skippedDefault {
                                overlay.statusBanner = L("%@ · 本次改用「%@」%@…", skipped.shortReasonText, activeName, progress)
                            } else {
                                overlay.statusBanner = L("正在用「%@」译为%@ · %@…", activeName, targetLang.displayName, progress)
                            }
                        }
                        coalescer.submit(parsed)
                    }
                )
                coalescer.finish()
                guard !Task.isCancelled, self.toolbar.inPlaceTranslateActive else { return }
                let finalSlots = batch.lines.map(Optional.some)
                let rendered = await Task.detached(priority: .userInitiated) {
                    InPlaceTranslateRenderer.bakeParagraphBlocks(onto: baked, blocks: blocks, translations: finalSlots, scaleFactor: imgScale)
                }.value
                guard !Task.isCancelled, self.toolbar.inPlaceTranslateActive else { return }
                overlay.isTranslating = false
                overlay.statusBanner = nil
                overlay.translatedImage = rendered; overlay.streamingPreview = nil
                let joined = batch.lines.joined(separator: "\n")
                let srcJoined = srcTexts.joined(separator: "\n")
                TranslationService.shared.recordReadTranslation(
                    appKey: self.regionDetector.sourceAppKey,
                    sourceText: srcJoined
                )
                overlay.source?.seed = OCRDualPaneSeed(
                    sourceTextOverride: srcJoined,
                    preTranslatedText: joined,
                    preTranslatedProvider: batch.providerName,
                    preTranslatedTargetLang: targetLang,
                    preTranslatedEngineID: batch.profileID
                )
                self.syncGPUChromeLayers()
                self.syncShortcutTipsView()
                let toastSubtitle = batch.skippedDefault?.localizedMessage(using: batch.providerName) ?? batch.providerName
                // 按键说明放在左下角快捷键卡片里，Toast 只说结果
                ToastHUD.show(
                    message: L("✓ 已译为%@", targetLang.displayName),
                    subtitle: toastSubtitle,
                    actionTitle: L("双栏流式对照 ›"),
                    essential: batch.skippedDefault != nil,
                    onAction: { [weak self] in
                        self?.exportAndFinish(mode: .translateWindow)
                    }
                )
            } catch {
                coalescer.finish()
                guard !Task.isCancelled else { return }
                overlay.isTranslating = false
                overlay.statusBanner = nil
                self.deactivateInPlaceTranslate()
                ToastHUD.show(
                    message: L("翻译失败：%@", error.localizedDescription),
                    actionTitle: L("配置翻译接口 ›"),
                    onAction: { [weak self] in
                        if let open = self?.onOpenTranslationSettings {
                            open()
                        } else {
                            NotificationCenter.default.post(name: .msnipOpenTranslationSettings, object: nil)
                        }
                    }
                )
            }
        }
    }

    func deactivateInPlaceTranslate() {
        guard toolbar.inPlaceTranslateActive || inPlaceTranslateView != nil else { return }
        toolbar.inPlaceTranslateActive = false
        inPlaceTranslateView?.isTranslating = false
        inPlaceTranslateView?.activeTask = nil
        inPlaceTranslateView?.source?.recognition.cancel()
        inPlaceTranslateView?.source = nil
        inPlaceTranslateView?.translatedImage = nil; inPlaceTranslateView?.streamingPreview = nil
        inPlaceTranslateView?.removeFromSuperview()
        inPlaceTranslateView = nil
        updateToolbarLayout(); syncGPUChromeLayers(); syncShortcutTipsView()
        needsDisplay = true
    }

    /// 原位译文已显示时 ⇧↩ 只复制译文文字并结束截图（翻译不再自动写剪贴板）；没有译文时返回 false，⇧↩ 照旧截取当前窗口
    func copyInPlaceTranslationAndFinish() -> Bool {
        guard toolbar.inPlaceTranslateActive,
              let selection, let text = inPlaceSource(for: selection)?.seed?.preTranslatedText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return false }
        ClipboardAndSave.copyText(text)
        ToastHUD.show(message: L("✓ 已复制译文（%@ 字）", text.count))
        onCancel?()
        return true
    }
}

// MARK: - 原位流式合并渲染调度器

/// 原位翻译流式预览合并器：严格单槽位后台出图 + 150ms 节流（首帧或整段收尾立即出图），流结束或取消立即停机，不覆盖终版烘焙图
@MainActor
private final class InPlaceStreamCoalescer {
    private let baked: CGImage
    private let blocks: [OCRParagraphBlock]
    private let scale: CGFloat
    private let applyPreview: (CGImage) -> Void
    private(set) var isFinished = false
    private var latest: LLMProtocolHelpers.PartialBatchParse?
    private var lastBaked: LLMProtocolHelpers.PartialBatchParse?
    private var lastCompletedCount = 0
    private var lastBakeAt: TimeInterval = 0
    private var isBaking = false
    private var delayTask: Task<Void, Never>?

    init(baked: CGImage, blocks: [OCRParagraphBlock], scale: CGFloat, applyPreview: @escaping (CGImage) -> Void) {
        self.baked = baked
        self.blocks = blocks
        self.scale = scale
        self.applyPreview = applyPreview
    }

    func submit(_ parsed: LLMProtocolHelpers.PartialBatchParse) {
        guard !isFinished else { return }
        let newlyCompleted = parsed.completedCount > lastCompletedCount
        if newlyCompleted { lastCompletedCount = parsed.completedCount }
        latest = parsed
        schedule(immediate: newlyCompleted)
    }

    func finish() {
        isFinished = true
        delayTask?.cancel()
        delayTask = nil
    }

    private func schedule(immediate: Bool) {
        guard !isFinished, !isBaking, let target = latest, target != lastBaked else { return }
        let elapsed = ProcessInfo.processInfo.systemUptime - lastBakeAt
        let waitSec = (immediate || lastBakeAt == 0) ? 0 : max(0, 0.15 - elapsed)
        if waitSec > 0.005 {
            guard delayTask == nil else { return }
            delayTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(waitSec * 1_000_000_000))
                guard let self else { return }
                self.delayTask = nil
                self.schedule(immediate: true)
            }
            return
        }
        delayTask?.cancel(); delayTask = nil
        isBaking = true
        lastBaked = target
        lastBakeAt = ProcessInfo.processInfo.systemUptime
        let slots = target.slots, base = baked, blks = blocks, sc = scale
        Task { @MainActor [weak self] in
            let preview = await Task.detached(priority: .userInitiated) {
                InPlaceTranslateRenderer.bakeParagraphBlocks(onto: base, blocks: blks, translations: slots, scaleFactor: sc)
            }.value
            guard let self else { return }
            self.isBaking = false
            guard !self.isFinished else { return }
            if let preview { self.applyPreview(preview) }
            if self.latest != self.lastBaked { self.schedule(immediate: false) }
        }
    }
}

// MARK: - 原位译文抹底与贴合渲染器

/// 纯 CoreGraphics + CoreText 段落级原位翻译位图烘焙器（100% 后台线程安全，支持多行自然折行与自适应底色融合）
private enum InPlaceTranslateRenderer {
    static func bakeParagraphBlocks(
        onto base: CGImage,
        blocks: [OCRParagraphBlock],
        translations: [String?],
        scaleFactor: CGFloat = 2.0
    ) -> CGImage? {
        let w = base.width, h = base.height, sc = max(1.0, scaleFactor)
        let cs = (base.colorSpace?.model == .rgb && base.colorSpace?.supportsOutput == true)
            ? base.colorSpace!
            : ColorSpaces.sRGB
        guard let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // 先在原生左下角坐标系绘制原图（CTFramesetter 亦原生工作于左下角坐标系，无需反复翻转 Y 轴）
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: w, height: h))
        let sampler = PixelSampler(cgImage: base)
        let isSingleBlock = (blocks.count == 1)
        let isSingleShort = (blocks.count == 1 && blocks[0].lineCount == 1)
        let W = CGFloat(w), H = CGFloat(h)
        // 左下角原点（CGContext）与左上角原点（采样器、排版）互换：y 翻转，两次即还原
        func flipped(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: H - r.maxY, width: r.width, height: r.height) }
        func rawSourceRect(_ blk: OCRParagraphBlock) -> CGRect {
            let bx = max(2, blk.box.minX * W), by = max(2, blk.box.minY * H)
            let bx2 = min(W - 2, blk.box.maxX * W), by2 = min(H - 2, blk.box.maxY * H)
            return CGRect(x: bx, y: by, width: max(8, bx2 - bx), height: max(8, by2 - by))
        }
        func paddedSourceRect(_ blk: OCRParagraphBlock) -> CGRect {
            let lineHPx = max(12, blk.avgLineHeight * H)
            let padX = max(4, lineHPx * 0.20), padY = max(1.5, lineHPx * 0.10)
            let bx = max(2, blk.box.minX * W - padX), by = max(2, blk.box.minY * H - padY)
            let bx2 = min(W - 2, blk.box.maxX * W + padX), by2 = min(H - 2, blk.box.maxY * H + padY)
            return CGRect(x: bx, y: by, width: max(8, bx2 - bx), height: max(8, by2 - by))
        }
        // 先算出所有段落的原文底色块并切分紧邻竖向重叠：译文既不会涂盖上一行，向外扩时也不压住其他段落
        let rawTopLeft = blocks.map { flipped(rawSourceRect($0)) }
        let paddedTopLeft = blocks.map { flipped(paddedSourceRect($0)) }
        let sourceRects = TranslationPatchLayout.resolveVerticalOverlaps(paddedTopLeft, rawBoxes: rawTopLeft, gap: max(1.0, sc))
            .map(flipped)
        var placed: [CGRect] = []
        let safeBounds = CGRect(x: 2, y: 2, width: max(8, W - 4), height: max(8, H - 4))

        for (i, blk) in blocks.enumerated() where translations.indices.contains(i) {
            guard let rawText = translations[i] else { continue }
            let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }

            let lineHPx = max(12, blk.avgLineHeight * H)
            var rect = sourceRects[i]

            // 采样外沿 8 点中位底色，按底图色域构造填色，避免 Display P3 底图按 sRGB 误解导致底色块偏鲜
            let bgRGB = samplePerimeterColor(sampler: sampler, rectBottomLeft: rect, imgW: w, imgH: h)
            let luma = (bgRGB.0 * 299 + bgRGB.1 * 587 + bgRGB.2 * 114) / 1000
            let bgColor = CGColor(
                colorSpace: cs,
                components: [CGFloat(bgRGB.0) / 255.0, CGFloat(bgRGB.1) / 255.0, CGFloat(bgRGB.2) / 255.0, 1.0]
            ) ?? CGColor(
                srgbRed: CGFloat(bgRGB.0) / 255.0,
                green: CGFloat(bgRGB.1) / 255.0,
                blue: CGFloat(bgRGB.2) / 255.0,
                alpha: 1.0 // 完全盖住原文：半透明会让原文残影透出来，和译文叠在一起
            )
            let fgColor = luma < 138
                ? CGColor(srgbRed: 0.97, green: 0.97, blue: 0.98, alpha: 1.0)
                : CGColor(srgbRed: 0.08, green: 0.10, blue: 0.14, alpha: 1.0)

            let step = max(4, (lineHPx * 0.3).rounded())
            func neededHeight(width: CGFloat, refHeight: CGFloat, pointSize: CGFloat, centered: Bool) -> CGFloat {
                let ins = TranslationPatchLayout.adaptiveTextInsets(for: CGSize(width: width, height: refHeight), scale: sc, isSingleBlock: isSingleBlock)
                return paragraphHeight(text: text, pointSize: pointSize, baseLineHeight: lineHPx, scale: sc, width: width - ins.dx * 2, centered: centered) + ins.dy * 2
            }
            if isSingleBlock {
                // 单段/单行译文：先向选区内四周纯底色空白舒展；若背景有渐变/边框导致仍放不下舒适字号，则顺着选区可用空间继续借位
                var expanded = TranslationPatchLayout.expandIntoBlankCanvas(
                    flipped(rect), within: safeBounds, step: step,
                    isBlank: { isPlain(sampler: sampler, region: $0, like: bgRGB) }
                )
                let prefPt = TranslationPatchLayout.adaptiveFontRange(boxSize: expanded.size, baseLineHeight: lineHPx, scale: sc, isSingleBlock: true).preferredPt
                if neededHeight(width: expanded.width, refHeight: expanded.height, pointSize: prefPt, centered: isSingleShort) > expanded.height + 0.5 {
                    let refH = expanded.height
                    expanded = TranslationPatchLayout.grow(
                        expanded, within: safeBounds, avoiding: [], step: step, isBlank: { _ in true },
                        heightNeeded: { neededHeight(width: $0, refHeight: refH, pointSize: prefPt, centered: isSingleShort) }
                    )
                }
                rect = flipped(expanded)
            } else {
                // 多段页面：按舒适字号探测，放不下时依次向右、向下、向左、向上扩进纯底色空白处，绝不压住相邻段落或图片
                let prefPt = TranslationPatchLayout.adaptiveFontRange(boxSize: rect.size, baseLineHeight: lineHPx, scale: sc, isSingleBlock: false).preferredPt
                let others = sourceRects.indices.filter { $0 != i }.map { flipped(sourceRects[$0]) } + placed
                let refH = rect.height
                rect = flipped(TranslationPatchLayout.grow(
                    flipped(rect), within: safeBounds, avoiding: others, step: step,
                    isBlank: { isPlain(sampler: sampler, region: $0, like: bgRGB) },
                    heightNeeded: { neededHeight(width: $0, refHeight: refH, pointSize: prefPt, centered: false) }
                ))
            }
            placed.append(flipped(rect))

            let radius = min(8 * sc, min(rect.width, rect.height) * 0.18)
            let bgPath = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            ctx.saveGState()
            ctx.setFillColor(bgColor)
            ctx.addPath(bgPath); ctx.fillPath()
            let rimAlpha: CGFloat = (luma < 138) ? 0.10 : 0.06
            let rimGray: CGFloat = (luma < 138) ? 1.0 : 0.0
            ctx.setStrokeColor(CGColor(srgbRed: rimGray, green: rimGray, blue: rimGray, alpha: rimAlpha))
            ctx.setLineWidth(sc)
            ctx.addPath(bgPath); ctx.strokePath()
            ctx.restoreGState()

            let insets = TranslationPatchLayout.adaptiveTextInsets(for: rect.size, scale: sc, isSingleBlock: isSingleBlock)
            drawFittedParagraph(
                text: text,
                in: rect.insetBy(dx: insets.dx, dy: insets.dy),
                baseLineHeight: lineHPx,
                scale: sc,
                fgColor: fgColor,
                centered: isSingleShort,
                isSingleBlock: isSingleBlock,
                ctx: ctx
            )
        }
        return ctx.makeImage()
    }

    private static func drawFittedParagraph(
        text: String,
        in box: CGRect,
        baseLineHeight: CGFloat,
        scale sc: CGFloat,
        fgColor: CGColor,
        centered: Bool,
        isSingleBlock: Bool,
        ctx: CGContext
    ) {
        guard box.width >= 6 * sc, box.height >= 6 * sc else { return }
        let range = TranslationPatchLayout.adaptiveFontRange(
            boxSize: box.size,
            baseLineHeight: baseLineHeight,
            scale: sc,
            isSingleBlock: isSingleBlock
        )

        // 1) 单行精确光学拟合（无冗余行距，让窄矮单行框与宽横幅都能用到最大清晰字号）
        let canBeSingleLine = !text.contains("\n")
        func makeSingleLine(_ pt: CGFloat) -> (line: CTLine, width: CGFloat, ascent: CGFloat, descent: CGFloat) {
            let attr = NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: pt, weight: .medium),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): fgColor
            ])
            let line = CTLineCreateWithAttributedString(attr)
            var asc: CGFloat = 0, desc: CGFloat = 0
            let w = CGFloat(CTLineGetTypographicBounds(line, &asc, &desc, nil))
            return (line, w, asc, desc)
        }
        var singleBestPt: CGFloat? = nil
        if canBeSingleLine {
            let probeMin = makeSingleLine(range.minPt)
            if probeMin.width <= box.width + 0.5 && (probeMin.ascent + probeMin.descent) <= box.height + 0.5 {
                singleBestPt = TranslationPatchLayout.bestFittingFontSize(minPt: range.minPt, maxPt: range.maxPt, iterations: 12) { pt in
                    let m = makeSingleLine(pt)
                    return m.width <= box.width + 0.5 && (m.ascent + m.descent) <= box.height + 0.5
                }
            }
        }

        // 2) 多行自动折行拟合（高/方框内自动折行以获得比单行更大的舒适阅读字号，同时校验 100% 字符可见零截断）
        func makeAttr(_ pt: CGFloat) -> NSAttributedString {
            paragraphAttributes(text: text, pointSize: pt, baseLineHeight: baseLineHeight, scale: sc, fgColor: fgColor, centered: centered)
        }
        let probePath = CGPath(rect: CGRect(origin: .zero, size: box.size), transform: nil)
        let multiBestPt = TranslationPatchLayout.bestFittingFontSize(minPt: range.minPt, maxPt: range.maxPt, iterations: 12) { pt in
            let attr = makeAttr(pt)
            let fs = CTFramesetterCreateWithAttributedString(attr)
            let fit = CTFramesetterSuggestFrameSizeWithConstraints(
                fs, CFRange(location: 0, length: 0), nil,
                CGSize(width: box.width, height: .greatestFiniteMagnitude), nil
            )
            guard fit.width <= box.width + 0.5, fit.height <= box.height + 0.5 else { return false }
            let frame = CTFramesetterCreateFrame(fs, CFRange(location: 0, length: 0), probePath, nil)
            return CTFrameGetVisibleStringRange(frame).length >= attr.length
        }

        // 3) 取单行与多行中字号更大、阅读最清晰的一套方案渲染
        if let sPt = singleBestPt, sPt >= multiBestPt - 0.25 {
            let m = makeSingleLine(sPt)
            let drawX = centered ? (box.midX - m.width * 0.5) : box.minX
            let baselineY = box.midY - (m.ascent - m.descent) * 0.5
            ctx.saveGState()
            ctx.clip(to: box)
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: drawX, y: baselineY)
            CTLineDraw(m.line, ctx)
            ctx.restoreGState()
            return
        }

        let finalAttr = makeAttr(multiBestPt)
        let fs = CTFramesetterCreateWithAttributedString(finalAttr)
        let fit = CTFramesetterSuggestFrameSizeWithConstraints(
            fs, CFRange(location: 0, length: 0), nil,
            CGSize(width: box.width, height: .greatestFiniteMagnitude), nil
        )
        let drawH = min(box.height, ceil(fit.height) + 2)
        let yOffset = max(0, (box.height - drawH) * 0.5)
        let frameRect = CGRect(x: box.minX, y: box.minY + yOffset, width: box.width, height: drawH)
        let framePath = CGPath(rect: frameRect, transform: nil)
        let ctFrame = CTFramesetterCreateFrame(fs, CFRange(location: 0, length: 0), framePath, nil)

        ctx.saveGState()
        ctx.clip(to: box)
        ctx.textMatrix = .identity
        CTFrameDraw(ctFrame, ctx)
        ctx.restoreGState()
    }

    private static func paragraphAttributes(
        text: String,
        pointSize pt: CGFloat,
        baseLineHeight: CGFloat,
        scale sc: CGFloat,
        fgColor: CGColor,
        centered: Bool
    ) -> NSAttributedString {
        let pStyle = NSMutableParagraphStyle()
        pStyle.lineBreakMode = .byWordWrapping
        pStyle.lineSpacing = TranslationPatchLayout.adaptiveLineSpacing(pointSize: pt, baseLineHeight: baseLineHeight, scale: sc)
        pStyle.alignment = centered ? .center : .left
        return NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: pt, weight: .medium),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): fgColor,
            .paragraphStyle: pStyle
        ])
    }

    /// 译文在给定宽度、字号下排版后的高度
    private static func paragraphHeight(
        text: String,
        pointSize: CGFloat,
        baseLineHeight: CGFloat,
        scale sc: CGFloat,
        width: CGFloat,
        centered: Bool
    ) -> CGFloat {
        guard width > 1 else { return .greatestFiniteMagnitude }
        let attr = paragraphAttributes(text: text, pointSize: pointSize, baseLineHeight: baseLineHeight, scale: sc, fgColor: CGColor(gray: 0, alpha: 1), centered: centered)
        let fs = CTFramesetterCreateWithAttributedString(attr)
        return ceil(CTFramesetterSuggestFrameSizeWithConstraints(
            fs, CFRange(location: 0, length: 0), nil, CGSize(width: width, height: .greatestFiniteMagnitude), nil
        ).height)
    }

    /// 这块区域（左上角原点像素坐标）在原图上是否基本只有底色：
    /// 按 48px 水平分桶 + 2px 细采样，防止宽长条左侧的一小段浅灰文字被大面积纯黑底色稀释漏检，遇到真实文字或图标立即停住。
    private static func isPlain(sampler: PixelSampler, region r: CGRect, like bg: (Int, Int, Int)) -> Bool {
        let x0 = Int(r.minX.rounded(.down)), x1 = Int(r.maxX.rounded(.up)) - 1
        let y0 = Int(r.minY.rounded(.down)), y1 = Int(r.maxY.rounded(.up)) - 1
        guard x1 >= x0, y1 >= y0 else { return true }
        let chunkW = 48
        var cx = x0
        while cx <= x1 {
            let cxEnd = min(x1, cx + chunkW - 1)
            var total = 0, outliers = 0
            for y in stride(from: y0, through: y1, by: 2) {
                for x in stride(from: cx, through: cxEnd, by: 2) {
                    total += 1
                    let c = sampler.sampleRGB(px: x, py: y)
                    if max(abs(c.0 - bg.0), abs(c.1 - bg.1), abs(c.2 - bg.2)) > 24 {
                        outliers += 1
                    }
                }
            }
            if total > 0 && (outliers * 25 > total || outliers >= 4) { return false }
            cx = cxEnd + 1
        }
        return true
    }

    private static func samplePerimeterColor(
        sampler: PixelSampler,
        rectBottomLeft r: CGRect,
        imgW: Int,
        imgH: Int
    ) -> (Int, Int, Int) {
        // PixelSampler 使用左上角原点 Y 轴
        let topY = max(0, min(imgH - 1, imgH - 1 - Int(r.maxY.rounded())))
        let botY = max(0, min(imgH - 1, imgH - 1 - Int(r.minY.rounded())))
        let midY = (topY + botY) / 2
        let leftX = max(0, min(imgW - 1, Int(r.minX.rounded())))
        let rightX = max(0, min(imgW - 1, Int(r.maxX.rounded())))
        let midX = (leftX + rightX) / 2

        let pts = [
            (leftX, topY), (midX, topY), (rightX, topY),
            (leftX, midY), (rightX, midY),
            (leftX, botY), (midX, botY), (rightX, botY)
        ]
        var rs: [Int] = [], gs: [Int] = [], bs: [Int] = []
        for (px, py) in pts {
            let c = sampler.sampleRGB(px: px, py: py)
            rs.append(c.0); gs.append(c.1); bs.append(c.2)
        }
        rs.compactSort(); gs.compactSort(); bs.compactSort()
        let m = rs.count / 2
        return (rs[m], gs[m], bs[m])
    }
}
