import AppKit
import ApplicationServices
import AVFoundation
import Carbon
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import MSnipCore
import UniformTypeIdentifiers

func testMilestone3To5Features() {
    // 1) KeyCombo 显示文案、菜单修饰掩码与 JSON 编解码
    let combo = KeyCombo(keyCode: UInt32(kVK_ANSI_X), carbonModifiers: UInt32(cmdKey | shiftKey))
    check(combo.displayString == "⇧⌘X", "KeyCombo 应输出标准修饰符顺序文案，实际: \(combo.displayString)")
    check(combo.menuKeyEquivalent == "x", "菜单等效键应为小写字母 x")
    check(combo.cocoaModifierMask.contains(.command) && combo.cocoaModifierMask.contains(.shift), "应正确还原 Cocoa 修饰键掩码")
    if let data = try? JSONEncoder().encode(combo),
       let decoded = try? JSONDecoder().decode(KeyCombo.self, from: data) {
        check(decoded == combo, "KeyCombo JSON 持久化往返应完全一致")
    } else {
        check(false, "KeyCombo 编解码不应失败")
    }

    let f3 = KeyCombo(keyCode: UInt32(kVK_F3), carbonModifiers: 0)
    check(f3.displayString == "F3", "功能键 F3 应直接显示 F3")

    // 2) CaptureHistoryRing 有界 15 张环形淘汰、磁盘文件回收与重启索引恢复
    let tempHistDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("MSnipTestHist-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempHistDir) }

    let ring = CaptureHistoryRing(directoryURL: tempHistDir, maxCount: 15)
    var recordedEntries: [CaptureHistoryEntry] = []
    for i in 0..<18 {
        let frame = makeSolidFrame(width: 64 + i * 2, height: 48, r: Double(i * 12) / 255.0, g: 0.4, b: 0.8)
        if let entry = ring.record(cgImage: frame, scaleFactor: 2.0) {
            recordedEntries.append(entry)
        }
    }
    check(ring.entries.count == 15, "超出 15 张上限后内存列表应严格保持 15 条，实际: \(ring.entries.count)")
    check(ring.entries.first?.id == recordedEntries.last?.id, "最新一张截图应位于历史队首")
    ring.flushPendingWrites()
    for evicted in recordedEntries.prefix(3) {
        let path = tempHistDir.appendingPathComponent(evicted.fileName).path
        check(!FileManager.default.fileExists(atPath: path), "被淘汰的最早 3 张 PNG 文件必须从磁盘清理")
    }

    // 模拟应用重启重新加载历史目录，并校验缩略图绝不常驻全尺寸位图内存
    let reloaded = CaptureHistoryRing(directoryURL: tempHistDir, maxCount: 15)
    check(reloaded.entries.count == 15 && reloaded.entries.first?.pixelWidth == 64 + 17 * 2, "重启加载应完整恢复最近 15 条索引")
    check(reloaded.loadCGImage(for: reloaded.entries[0])?.width == 64 + 17 * 2, "应能按需从磁盘解码原尺寸 CGImage")
    if let thumb = reloaded.menuThumbnail(for: reloaded.entries[0]) {
        let rep = thumb.representations.first
        check((rep?.pixelsWide ?? 999) <= 64 && (rep?.pixelsHigh ?? 999) <= 64, "菜单栏缩略图必须为 56×36 轻量独立小位图，绝不驻留原尺寸大图")
    } else {
        check(false, "应能生成菜单栏圆角缩略图")
    }
    check(reloaded.shelfThumbnail(for: reloaded.entries[0]) != nil, "应能按需加载暂存架 212×124 缩略图")
    reloaded.releaseShelfThumbnailCache()
    check(reloaded.shelfThumbnail(for: reloaded.entries[0]) != nil, "释放暂存架缩略图缓存后再次打开应能从磁盘无损重载")
    reloaded.clearAll()

    // 刚截的图的大缩略图只留到写盘完成：从没打开过暂存架时不常驻；暂存架读过的照常缓存，闲置销毁时清空
    let residentDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("MSnipTestHistResident-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: residentDir) }
    let residentRing = CaptureHistoryRing(directoryURL: residentDir, maxCount: 15)
    var residentEntries: [CaptureHistoryEntry] = []
    for i in 0..<4 {
        let frame = makeSolidFrame(width: 300 + i, height: 200, r: 0.2, g: 0.5, b: Double(i) / 4.0)
        if let entry = residentRing.record(cgImage: frame, scaleFactor: 2.0) { residentEntries.append(entry) }
    }
    residentRing.flushPendingWrites()
    check(residentEntries.count == 4, "应记录 4 张截图")
    check(residentRing.residentShelfThumbnailCount == 0, "写盘完成后、暂存架没读过时不应常驻大缩略图，实际: \(residentRing.residentShelfThumbnailCount)")
    check(residentRing.menuThumbnail(for: residentEntries[0]) != nil, "大缩略图不常驻后菜单图标仍应可用")
    if let shelfThumb = residentRing.shelfThumbnail(for: residentEntries[0]) {
        check(shelfThumb.size.width == 106 && shelfThumb.size.height == 62, "从磁盘重读的暂存架缩略图应为 212×124 @2x，实际: \(shelfThumb.size)")
    } else {
        check(false, "大缩略图不常驻后，暂存架仍应能从 thumb 文件读到")
    }
    check(residentRing.residentShelfThumbnailCount == 1, "暂存架读过的缩略图应照常缓存，实际: \(residentRing.residentShelfThumbnailCount)")
    residentRing.releaseShelfThumbnailCache()
    check(residentRing.residentShelfThumbnailCount == 0, "暂存架闲置销毁后不应再留大缩略图")
    check(reloaded.entries.isEmpty, "清空历史后列表应为空")

    // 2b) ClipboardImagePromise 延迟剪贴板提供器：按需兑现 PNG 与 Retina 逻辑尺寸 NSImage
    let testPB = NSPasteboard.withUniqueName()
    defer { testPB.releaseGlobally() }
    let retinaShot = makeSolidFrame(width: 240, height: 140, r: 0.18, g: 0.62, b: 0.95)
    let written = ClipboardImagePromise.write(cgImage: retinaShot, scaleFactor: 2.0, to: testPB)
    check(written == testPB.changeCount && written >= 0, "剪贴板应返回截图实际持有的版本")
    if let pngBytes = testPB.data(forType: .png),
       let decodedRep = NSBitmapImageRep(data: pngBytes) {
        check(decodedRep.pixelsWide == 240 && decodedRep.pixelsHigh == 140, "延迟剪贴板按需编码的 PNG 应保留完整 240×140 物理像素")
    } else {
        check(false, "外部应用请求 .png 时 ClipboardImagePromise 应按需编码返回有效 PNG 数据")
    }
    if let pastedImages = testPB.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage],
       let pastedFirst = pastedImages.first {
        check(abs(pastedFirst.size.width - 120) < 0.5 && abs(pastedFirst.size.height - 70) < 0.5, "延迟剪贴板兑现的 NSImage 应保留 @2x 逻辑点尺寸 120×70")
    } else {
        check(false, "外部应用请求 NSImage 时应能成功兑现")
    }
    AnnotationRenderer.purgeCaches()

    // 3) MediaClipEncoder 零依赖原生 GIF 与 H.264 MP4 动图合成测试
    let clipDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("MSnipTestClips-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: clipDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: clipDir) }

    let gifURL = clipDir.appendingPathComponent("sample.gif")
    let gifEnc = MediaClipEncoder(format: .gif, outputURL: gifURL)
    for i in 0..<6 {
        let img = makeSolidFrame(width: 160, height: 120, r: Double(i) * 0.16, g: 0.5, b: 0.9)
        gifEnc.appendFrame(img, at: Double(i) * 0.12)
    }
    check(FileManager.default.fileExists(atPath: gifEnc.spoolFileURL.path), "GIF 录制期应将帧数据流式写入磁盘暂存池而非堆积内存")
    let finishedGIF = runAsyncSync { await gifEnc.finish(finalTimestamp: 0.80) }
    check(finishedGIF == gifURL && FileManager.default.fileExists(atPath: gifURL.path), "GIF 编码器应生成有效 .gif 文件")
    check(!FileManager.default.fileExists(atPath: gifEnc.spoolFileURL.path), "GIF 合成完成后磁盘暂存池文件必须立即自动清理")
    if let src = CGImageSourceCreateWithURL(gifURL as CFURL, nil) {
        check(CGImageSourceGetCount(src) == 6, "合成的动画 GIF 应包含完整 6 帧，实际: \(CGImageSourceGetCount(src))")
    } else {
        check(false, "ImageIO 应能读取生成的 GIF")
    }

    testStreamingGIF(in: clipDir)
    testSparseGIFFallback(in: clipDir)

    // 验证大图自动限幅与取消录制时磁盘暂存清理

    let largeGifURL = clipDir.appendingPathComponent("large.gif")
    let largeEnc = MediaClipEncoder(format: .gif, outputURL: largeGifURL)
    largeEnc.appendFrame(makeSolidFrame(width: 1200, height: 600, r: 0.9, g: 0.3, b: 0.2), at: 0.0)
    let finishedLargeGIF = runAsyncSync { await largeEnc.finish(finalTimestamp: 0.25) }
    if let url = finishedLargeGIF, let src = CGImageSourceCreateWithURL(url as CFURL, nil),
       let firstCG = CGImageSourceCreateImageAtIndex(src, 0, nil) {
        check(firstCG.width == 960 && firstCG.height == 480, "超大尺寸 GIF 帧应自动等比缩放到默认 960px 长边，实际: \(firstCG.width)×\(firstCG.height)")
    } else {
        check(false, "大图降采样 GIF 应成功导出")
    }

    let cancelGifURL = clipDir.appendingPathComponent("cancelled.gif")
    let cancelEnc = MediaClipEncoder(format: .gif, outputURL: cancelGifURL)
    cancelEnc.appendFrame(makeSolidFrame(width: 120, height: 90, r: 0.2, g: 0.8, b: 0.4), at: 0.0)
    cancelEnc.cancel()
    check(!FileManager.default.fileExists(atPath: cancelEnc.spoolFileURL.path) && !FileManager.default.fileExists(atPath: cancelGifURL.path), "取消录制后暂存文件与目标文件均应彻底移除")

    let mp4URL = clipDir.appendingPathComponent("sample.mp4")
    let mp4Enc = MediaClipEncoder(format: .mp4, outputURL: mp4URL)
    for i in 0..<6 {
        let img = makeSolidFrame(width: 160, height: 120, r: 0.2, g: Double(i) * 0.15, b: 0.8)
        mp4Enc.appendFrame(img, at: Double(i) * 0.10)
    }
    let finishedMP4 = runAsyncSync { await mp4Enc.finish(finalTimestamp: 0.70) }
    check(finishedMP4 == mp4URL && FileManager.default.fileExists(atPath: mp4URL.path), "MP4 编码器应生成有效 .mp4 文件")
    let videoTrackSizes: [CGSize] = runAsyncSync {
        let asset = AVURLAsset(url: mp4URL)
        guard let tracks = try? await asset.loadTracks(withMediaType: .video) else { return [] }
        var sizes: [CGSize] = []
        for t in tracks { if let s = try? await t.load(.naturalSize) { sizes.append(s) } }
        return sizes
    }
    check(videoTrackSizes == [CGSize(width: 160, height: 120)], "H.264 MP4 视频轨分辨率应精准为 160×120")

    testCapturedMP4Overlay(in: clipDir)
    testMP4BurstPresentationTimes(in: clipDir)

    // 4) BackdropBeautifier 一键美观背景衬底（渐变留白 + 圆角 + 悬浮阴影）测试
    check(BackdropStyle.none.next == .oceanAurora && BackdropStyle.noirCarbon.next == .none, "衬底主题循环顺序应闭环")
    let whiteCard = makeSolidFrame(width: 160, height: 120, r: 1.0, g: 1.0, b: 1.0)
    let sampler = PixelSampler(cgImage: whiteCard)
    let beautified = AnnotationRenderer.bakeExportImage(
        sampler: sampler,
        selection: CGRect(x: 0, y: 0, width: 80, height: 60),
        imageScale: 2.0,
        annotations: [],
        cornerRadiusPt: 0,
        backdropStyle: .oceanAurora
    )
    check(beautified != nil, "启用极光蓝紫衬底后应成功烘焙导出")
    if let bImg = beautified {
        // 80×60 pt 最小边距 32pt -> @2x 下四周各扩 64px => 288 × 248 px
        check(bImg.width == 288 && bImg.height == 248, "2x 渐变衬底尺寸应包含均衡留白边距 (288×248)，实际: \(bImg.width)×\(bImg.height)")
        let bSampler = PixelSampler(cgImage: bImg)
        let cornerGrad = bSampler.sampleRGB(px: 6, py: 6)
        let centerWhite = bSampler.sampleRGB(px: bImg.width / 2, py: bImg.height / 2)
        check(cornerGrad.2 > 150 && cornerGrad.1 < 120, "外圈画布角部应呈现极光蓝紫渐变色: \(cornerGrad)")
        check(centerWhite.0 > 250 && centerWhite.1 > 250 && centerWhite.2 > 250, "衬底中心截图卡片区域应保持纯白不偏色: \(centerWhite)")
    }

    // 5) CaptureImageExporter 多格式 (PNG/JPG/HEIC/AVIF/BMP/TIFF) 运行时探测与 Retina 1× 缩放回归单测
    let src2x = makeSolidFrame(width: 160, height: 120, r: 0.12, g: 0.48, b: 0.92)
    let supportedFmts = CaptureExportFormat.supportedFormats
    check(
        supportedFmts.contains(.png) && supportedFmts.contains(.jpeg) && supportedFmts.contains(.bmp) && supportedFmts.contains(.tiff),
        "所有 macOS 14+ 系统均应原生支持 PNG / JPG / BMP / TIFF 编码"
    )
    for fmt in supportedFmts {
        let encoded = CaptureImageExporter.encodeWithFallback(cgImage: src2x, scaleFactor: 2.0, format: fmt, exportAt1x: false)
        check(encoded != nil && encoded?.actualFormat == fmt && (encoded?.data.count ?? 0) > 40, "当前系统已声明支持的 \(fmt.segmentTitle) 格式应无依赖编码成功")
    }
    check(
        CaptureExportFormat.from(fileExtension: "jpeg") == .jpeg
            && CaptureExportFormat.from(fileExtension: "AVIF") == .avif
            && CaptureExportFormat.from(fileExtension: "tif") == .tiff
            && CaptureExportFormat.from(fileExtension: "bmp") == .bmp,
        "扩展名反查应准确识别各图片保存格式"
    )
    let jpgData = CaptureImageExporter.encode(cgImage: src2x, scaleFactor: 2.0, format: .jpeg, exportAt1x: false)
    let scaled1x = CaptureImageExporter.prepareImage(src2x, scaleFactor: 2.0, exportAt1x: true)
    check(
        scaled1x.image.width == 80 && scaled1x.image.height == 60 && scaled1x.effectiveScale == 1.0,
        "开启 1× 导出后 2x Retina 图像应精准缩放至逻辑点尺寸 (80×60 @1x)"
    )
    if let jpg = jpgData, let src = CGImageSourceCreateWithData(jpg as CFData, nil), let dec = CGImageSourceCreateImageAtIndex(src, 0, nil) {
        check(dec.width == 160 && dec.height == 120, "JPEG 编码解码应保持精确像素尺寸")
    }

    // 6) ClipboardTerminalAdapter 终端/访达动态剪贴板投影与惰性临时路径单测
    check(
        ClipboardTerminalAdapter.projectionMode(forBundleID: "com.mitchellh.ghostty", adaptiveEnabled: true) == .terminalImageAndPath
            && ClipboardTerminalAdapter.projectionMode(forBundleID: "com.googlecode.iterm2", adaptiveEnabled: true) == .terminalImageAndPath
            && ClipboardTerminalAdapter.projectionMode(forBundleID: "com.apple.Terminal", adaptiveEnabled: true) == .terminalImageAndPath
            && ClipboardTerminalAdapter.projectionMode(forBundleID: "dev.warp.Warp-Stable", adaptiveEnabled: true) == .terminalImageAndPath
            && ClipboardTerminalAdapter.projectionMode(forBundleID: "com.apple.finder", adaptiveEnabled: true) == .imageAndFileURL
            && ClipboardTerminalAdapter.projectionMode(forBundleID: "com.google.Chrome", adaptiveEnabled: true) == .imageOnly
            && ClipboardTerminalAdapter.projectionMode(forBundleID: "com.mitchellh.ghostty", adaptiveEnabled: false) == .imageOnly,
        "剪贴板投影策略应精准区分终端、访达、普通应用与总开关关闭态"
    )
    let termPB = NSPasteboard(name: NSPasteboard.Name("MSnipTermAdaptTest-\(UUID().uuidString)"))
    _ = ClipboardImagePromise.write(cgImage: src2x, scaleFactor: 2.0, to: termPB, mode: .terminalImageAndPath, transient: true)
    let termPNG = termPB.data(forType: .png)
    let termPath = termPB.string(forType: .string)
    let termURL = (termPB.readObjects(forClasses: [NSURL.self])?.first as? URL)
    check(
        (termPNG?.count ?? 0) > 40 && termPath != nil && termURL?.path == termPath && FileManager.default.fileExists(atPath: termPath ?? ""),
        "终端投影模式应同时提供无损 PNG、fileURL 与真实落盘的无空格临时 PNG 路径"
    )
    if let p = termPath { try? FileManager.default.removeItem(atPath: p) }

    // 6b) 自定义文件名模板：访达 fileURL 原样保留模板名与宽高，终端路径含空格时自动单引号转义防 shell 拆参
    let customBox = ClipboardFileBox(
        filenameTemplate: "Doc Shot (1) {w}x{h}", pixelWidth: src2x.width, pixelHeight: src2x.height
    )
    let customPB = NSPasteboard(name: NSPasteboard.Name("MSnipCustomNameTest-\(UUID().uuidString)"))
    _ = ClipboardImagePromise.write(
        cgImage: src2x, scaleFactor: 2.0, to: customPB, mode: .terminalImageAndPath, transient: true, fileBox: customBox
    )
    let customURL = (customPB.readObjects(forClasses: [NSURL.self])?.first as? URL)
    let customTermStr = customPB.string(forType: .string)
    check(
        customURL?.lastPathComponent.hasPrefix("Doc Shot (1) \(src2x.width)x\(src2x.height)-") == true
            && customURL?.pathExtension == "png"
            && customTermStr == customURL.map { "'\($0.path)'" },
        "自定义模板应准确生效于访达 fileURL 并在终端路径含空格时安全单引号包裹（url=\(customURL?.lastPathComponent ?? "nil"), str=\(customTermStr ?? "nil")）"
    )
    if let customURL { try? FileManager.default.removeItem(at: customURL) }
    check(
        ClipboardFileBox.terminalPathString(for: URL(fileURLWithPath: "/tmp/it's shot.png")) == "'/tmp/it'\\''s shot.png'",
        "终端路径含单引号时应按 POSIX 规则正确转义"
    )

    // 7) 编辑器 Bundle 识别、AX 焦点语义分类与消费探针单测
    check(
        ClipboardTerminalAdapter.isEditorBundleID("com.microsoft.VSCode")
            && ClipboardTerminalAdapter.isEditorBundleID("com.todesktop.230313mzl4w4u92")
            && ClipboardTerminalAdapter.isEditorBundleID("dev.zed.Zed")
            && ClipboardTerminalAdapter.isEditorBundleID("com.jetbrains.intellij")
            && ClipboardTerminalAdapter.isEditorBundleID("com.google.antigravity")
            && !ClipboardTerminalAdapter.isEditorBundleID("com.google.Chrome")
            && !ClipboardTerminalAdapter.isEditorBundleID("com.mitchellh.ghostty"),
        "编辑器 Bundle ID 识别应覆盖主流 IDE 且绝不误伤浏览器或独立终端"
    )
    check(
        ClipboardTerminalAdapter.projectionMode(forBundleID: "com.microsoft.VSCode", adaptiveEnabled: true, editorFocus: .terminal) == .terminalImageAndPath
            && ClipboardTerminalAdapter.projectionMode(forBundleID: "com.microsoft.VSCode", adaptiveEnabled: true, editorFocus: .nonTerminalInput) == .imageOnly
            && ClipboardTerminalAdapter.projectionMode(forBundleID: "com.microsoft.VSCode", adaptiveEnabled: true, editorFocus: .indeterminate) == .imageOnly,
        "编辑器在焦点明确命中终端时应立即投影路径，编辑区与不透明态应先保持纯净图像"
    )
    let xtermChain = [AXNodeSnapshot(role: "AXTextArea", domClasses: ["xterm-helper-textarea"], description: "Terminal 1, zsh")]
    let zhTermChain = [AXNodeSnapshot(role: "AXTextArea", description: "终端 1, zsh")]
    let jbTermChain = [
        AXNodeSnapshot(role: "AXTextArea"),
        AXNodeSnapshot(role: "AXScrollArea"),
        AXNodeSnapshot(role: "AXGroup", title: "Terminal")
    ]
    let xcodeConsoleChain = [AXNodeSnapshot(role: "AXTextArea", identifier: "IDEConsoleTextView", description: "Debug Console")]
    let codeFilenameTrap = [AXNodeSnapshot(role: "AXTextArea", domClasses: ["inputarea", "monaco-mouse-cursor-text"], description: "ClipboardTerminalAdapter.swift")]
    let aiChatChain = [AXNodeSnapshot(role: "AXTextArea", domClasses: ["aislash-editor-input"], description: "Ask anything")]
    let opaqueWebChain = [AXNodeSnapshot(role: "AXWebArea")]
    check(
        EditorTerminalFocusDetector.classifyFocusChain(xtermChain) == .terminal
            && EditorTerminalFocusDetector.classifyFocusChain(zhTermChain) == .terminal
            && EditorTerminalFocusDetector.classifyFocusChain(jbTermChain) == .terminal
            && EditorTerminalFocusDetector.classifyFocusChain(xcodeConsoleChain) == .terminal
            && EditorTerminalFocusDetector.classifyFocusChain(codeFilenameTrap) == .nonTerminalInput
            && EditorTerminalFocusDetector.classifyFocusChain(aiChatChain) == .nonTerminalInput
            && EditorTerminalFocusDetector.classifyFocusChain(opaqueWebChain) == .indeterminate
            && EditorTerminalFocusDetector.classifyFocusChain([]) == .indeterminate,
        "编辑器 AX 焦点语义分类应精准区分终端、代码文件名陷阱、AI 聊天框与不透明节点"
    )
    let probePB = NSPasteboard(name: NSPasteboard.Name("MSnipProbeTest-\(UUID().uuidString)"))
    let probeFired = AsyncResultBox<Bool>()
    let probe = ClipboardConsumptionProbe { probeFired.value = true }
    _ = ClipboardImagePromise.write(cgImage: src2x, scaleFactor: 2.0, to: probePB, mode: .imageOnly, transient: true, probe: probe)
    check(!probe.wasImageRequested && probeFired.value == nil, "目标应用未读取图像前消费探针应保持未触发状态")
    _ = probePB.data(forType: .png)
    check(probe.wasImageRequested && probeFired.value == true, "目标应用读取 PNG 后消费探针应立即感知并回调")

    check(
        EditorTerminalFocusDetector.axMessagingTimeout > 0 && EditorTerminalFocusDetector.axMessagingTimeout <= 0.05,
        "编辑器 AX 探测超时应控制在 50ms 以内，防止阻塞主线程或触发系统 6s 默认超时"
    )
    check(
        EditorTerminalFocusDetector.detectFocusedTarget(pid: 0) == .indeterminate
            && EditorTerminalFocusDetector.detectFocusedTarget(pid: -1) == .indeterminate,
        "无效 PID 的焦点探测应立即返回 .indeterminate"
    )
    var unsupportedErr = AXError.attributeUnsupported
    if let axErrPlaceholder = AXValueCreate(.axError, &unsupportedErr) {
        let batchedValues: [AnyObject] = [
            "AXTextArea" as CFString,
            axErrPlaceholder,
            axErrPlaceholder,
            axErrPlaceholder,
            axErrPlaceholder,
            ["xterm-helper-textarea"] as CFArray,
            "Terminal 1, zsh" as CFString,
            axErrPlaceholder,
            axErrPlaceholder
        ]
        if let parsed = EditorTerminalFocusDetector.parseBatchedNode(batchedValues) {
            check(
                parsed.snapshot.role == "AXTextArea"
                    && parsed.snapshot.domClasses == ["xterm-helper-textarea"]
                    && parsed.snapshot.description == "Terminal 1, zsh"
                    && parsed.snapshot.subrole.isEmpty
                    && parsed.parent == nil
                    && EditorTerminalFocusDetector.classifyFocusChain([parsed.snapshot]) == .terminal,
                "批量 AX 属性解析应兼容可选属性缺失占位并准确识别终端节点"
            )
        } else {
            check(false, "有效的 9 项批量 AX 属性数组不应返回 nil")
        }
    } else {
        check(false, "构造 AXError 占位值不应失败")
    }
    check(
        EditorTerminalFocusDetector.parseBatchedNode(["AXTextArea" as CFString]) == nil,
        "残缺的批量 AX 属性数组应返回 nil 以提前中止回溯"
    )
    // 祖先链因超时/错误中断时，弱元数据文本控件不可误判为 .nonTerminalInput，但强信号仍应直接命中
    let genericTextArea = AXNodeSnapshot(role: "AXTextArea", identifier: "generic-input")
    let strongCodeEditor = AXNodeSnapshot(role: "AXTextArea", domClasses: ["monaco-editor"])
    check(
        EditorTerminalFocusDetector.classifyFocusChain([genericTextArea], isComplete: true) == .nonTerminalInput
            && EditorTerminalFocusDetector.classifyFocusChain([genericTextArea], isComplete: false) == .indeterminate
            && EditorTerminalFocusDetector.classifyFocusChain([strongCodeEditor], isComplete: false) == .nonTerminalInput,
        "祖先链提前中断时仅放行强信号，普通弱元数据文本控件应回退 .indeterminate"
    )
    MainActor.assumeIsolated { testAsyncEditorClipboardProjectionStateMachine(sampleImage: src2x) }

    // 8) 录屏交互回显快速探测 hasActiveVisuals 与 MP4 零拷贝 CVPixelBuffer 直通单测
    let comp = RecordingOverlayCompositor(isEnabled: true)
    check(!comp.hasActiveVisuals(at: 1.0), "无交互事件时 hasActiveVisuals 应返回 false 以启用零拷贝直通")
    comp.recordClick(normalizedX: 0.5, normalizedY: 0.5, isRightClick: false, at: 1.0)
    check(comp.hasActiveVisuals(at: 1.1) && !comp.hasActiveVisuals(at: 2.0), "点击波纹应在有效期内返回 true、过期后回落为 false")
    comp.recordKeyBadge("⌘C", at: 2.5)
    check(comp.hasActiveVisuals(at: 3.0) && !comp.hasActiveVisuals(at: 4.5), "按键角标应在有效期内返回 true、过期后回落为 false")
    comp.isEnabled = false
    check(!comp.hasActiveVisuals(at: 3.0), "关闭交互回显后 hasActiveVisuals 应立即返回 false")

    let zcURL = clipDir.appendingPathComponent("zerocopy.mp4")
    let zcEnc = MediaClipEncoder(format: .mp4, outputURL: zcURL)
    var tinyPB: CVPixelBuffer?
    CVPixelBufferCreate(kCFAllocatorDefault, 33, 33, kCVPixelFormatType_32BGRA, nil, &tinyPB)
    if let tinyPB { check(!zcEnc.appendPixelBuffer(tinyPB, at: 0.0), "奇数/过小 PixelBuffer 应返回 false 以便回退 CGImage 路径") }
    var bgraPB: CVPixelBuffer?
    CVPixelBufferCreate(kCFAllocatorDefault, 160, 120, kCVPixelFormatType_32BGRA, nil, &bgraPB)
    if let bgraPB {
        for i in 0..<4 { check(zcEnc.appendPixelBuffer(bgraPB, at: Double(i) * 0.08), "偶数 32BGRA PixelBuffer 应零拷贝直通成功") }
    }
    let finishedZC = runAsyncSync { await zcEnc.finish(finalTimestamp: 0.45) }
    check(finishedZC == zcURL && FileManager.default.fileExists(atPath: zcURL.path), "零拷贝 CVPixelBuffer 直通应成功封装有效 MP4")
}

/// 只移动一个色块，含重复帧、双轴偏移和右下角边界，并与逐帧整图的实际编码体积对照。
private func testStreamingGIF(in directory: URL) {
    let url = directory.appendingPathComponent("local-palettes.gif")
    let encoder = MediaClipEncoder(format: .gif, outputURL: url)
    let colors: [(Int, Int, Int)] = [(255, 0, 0), (0, 255, 0), (0, 0, 255)]
    let delays = (0..<12).map { $0.isMultiple(of: 2) ? 0.13 : 0.21 }
    let width = 800, height = 512
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { check(false, "无法创建 GIF 测试画布"); return }
    let nativeBytes = NSMutableData()
    guard let fullFrames = CGImageDestinationCreateWithData(nativeBytes, UTType.gif.identifier as CFString, delays.count, nil) else {
        check(false, "无法创建 GIF 体积对照"); return
    }
    let settings: [CFString: Any] = [kCGImagePropertyGIFHasGlobalColorMap: false, kCGImagePropertyGIFLoopCount: 0]
    CGImageDestinationSetProperties(fullFrames, [kCGImagePropertyGIFDictionary: settings] as CFDictionary)
    func step(_ i: Int) -> Int { i == 4 ? 3 : i }
    func rect(_ i: Int) -> CGRect {
        let n = step(i)
        return CGRect(x: n == 11 ? width - 17 : n * 59, y: n == 11 ? 0 : 305 - n * 23, width: 17, height: 19)
    }
    var time = 0.0
    for (i, delay) in delays.enumerated() {
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let rgb = colors[step(i) % colors.count]
        context.setFillColor(CGColor(srgbRed: CGFloat(rgb.0) / 255, green: CGFloat(rgb.1) / 255, blue: CGFloat(rgb.2) / 255, alpha: 1))
        context.fill(rect(i))
        let image = context.makeImage()!
        CGImageDestinationAddImage(fullFrames, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
        encoder.appendFrame(image, at: time)
        time += delay
    }
    let end = time
    let output = runAsyncSync { await encoder.finish(finalTimestamp: end) }
    guard output == url, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          CGImageSourceGetCount(source) == delays.count else { check(false, "逐帧调色 GIF 必须含全部帧"); return }
    let fileBytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? Int.max
    check(CGImageDestinationFinalize(fullFrames) && fileBytes < nativeBytes.length / 2, "小区域移动的 GIF 应比逐帧写整张画布小一半以上")
    let properties = CGImageSourceCopyProperties(source, nil) as? [String: Any]
    let gif = properties?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
    check(gif?[kCGImagePropertyGIFLoopCount as String] as? Int == 0, "逐帧调色 GIF 应无限循环")
    for (i, delay) in delays.enumerated() {
        guard let image = CGImageSourceCreateImageAtIndex(source, i, nil) else { check(false, "无法解码 GIF 帧 \(i)"); continue }
        let pixels = PixelSampler(cgImage: image)
        check(image.width == width && image.height == height, "逐帧调色应保留 GIF 画布尺寸")
        func sample(_ rect: CGRect) -> (Int, Int, Int) {
            pixels.sampleRGB(px: Int(rect.midX), py: height - 1 - Int(rect.midY))
        }
        check(sample(rect(i)) == colors[step(i) % colors.count], "GIF 帧 \(i) 色块位置或颜色错误")
        if i > 0 && rect(i) != rect(i - 1) { check(sample(rect(i - 1)) == (255, 255, 255), "GIF 帧 \(i) 保留了上一帧的残影") }
        let frame = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [String: Any]
        let timing = frame?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
        check(abs((timing?[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double ?? 0) - delay) < 0.006, "GIF 帧 \(i) 的时长应为 \(delay) 秒")
    }
    check(!FileManager.default.fileExists(atPath: encoder.spoolFileURL.path), "逐帧调色后应删除暂存文件")
}

/// 已收下数帧局部更新之后出现透明区或渐变时，须能从第一帧重新导出，且不混入暂存池里的旧像素。
private func testSparseGIFFallback(in directory: URL) {
    let width = 720, height = 540, count = 12
    let canvas = CGRect(x: 0, y: 0, width: width, height: height)
    for transparent in [false, true] {
        let url = directory.appendingPathComponent(transparent ? "late-alpha.gif" : "late-gradient.gif")
        let encoder = MediaClipEncoder(format: .gif, outputURL: url)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { check(false, "无法准备 GIF 回退样本"); continue }
        for i in 0..<count {
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(canvas)
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(CGRect(x: i * 10, y: 0, width: 5, height: height))
            if i == count - 1 {
                if transparent {
                    context.clear(CGRect(x: 300, y: 200, width: 100, height: 100))
                } else {
                    for x in 0..<512 {
                        context.setFillColor(CGColor(srgbRed: CGFloat(x % 256) / 255, green: x < 256 ? 0 : 1, blue: 0, alpha: 1))
                        context.fill(CGRect(x: x, y: 200, width: 1, height: 100))
                    }
                }
            }
            encoder.appendFrame(context.makeImage()!, at: Double(i) / 10)
        }
        let output = runAsyncSync { await encoder.finish(finalTimestamp: Double(count) / 10) }
        guard output == url, let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) == count,
              let first = CGImageSourceCreateImageAtIndex(source, 0, nil), let last = CGImageSourceCreateImageAtIndex(source, count - 1, nil)
        else { check(false, "回退导出必须保留所有 GIF 帧"); continue }
        check(PixelSampler(cgImage: first).sampleRGB(px: 2, py: 0) == (0, 0, 0), "回退后仍须从首帧开始")
        context.setBlendMode(.copy)
        context.draw(last, in: canvas)
        let bytes = context.data!.assumingMemoryBound(to: UInt8.self)
        let row = (height - 1 - 250) * width * 4
        if transparent {
            check(bytes[row + 350 * 4 + 3] == 0 && bytes[row + 250 * 4 + 3] == 255, "末帧透明区域不应残留上一帧的不透明背景")
        } else {
            check(bytes[row + 400 * 4 + 1] > 230 && bytes[row + 120 * 4 + 1] < 25, "颜色超出局部调色预算时仍应保留完整渐变")
        }
        check(!FileManager.default.fileExists(atPath: encoder.spoolFileURL.path), "回退导出也须移除暂存文件")
    }
}

private func makeSolidFrame(width: Int, height: Int, r: Double, g: Double, b: Double) -> CGImage {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1.0))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx.makeImage()!
}

private final class AsyncResultBox<T>: @unchecked Sendable {
    var value: T?
}

/// 核对编码后的 HUD 坐标、原帧只读、行填充与奇数尺寸的回退路径。
private func testCapturedMP4Overlay(in directory: URL) {
    for (width, height) in [(320, 192), (321, 193)] {
        let url = directory.appendingPathComponent("hud-\(width).mp4")
        let attributes: [String: Any] = [kCVPixelBufferBytesPerRowAlignmentKey as String: 512,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]]
        var raw: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &raw) == kCVReturnSuccess,
              let buffer = raw else { check(false, "应能创建带行填充的采集帧"); return }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        CVPixelBufferLockBaseAddress(buffer, [])
        let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        for row in 0..<height {
            for x in 0..<width {
                let p = base + row * stride + x * 4
                p[0] = 32; p[1] = 32; p[2] = row < height / 2 ? 32 : 125; p[3] = 255
            }
        }
        let original = Data(bytes: base, count: stride * height)
        CVPixelBufferUnlockBaseAddress(buffer, [])

        let compositor = RecordingOverlayCompositor()
        compositor.recordClick(normalizedX: 0.25, normalizedY: 0.25, isRightClick: false, at: 0)
        let encoder = MediaClipEncoder(format: .mp4, outputURL: url, options: RecordingOptions(mp4Resolution: .native))
        encoder.appendCapturedPixelBuffer(buffer, at: 0, compositor: compositor)
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        let sourceUnchanged = original == Data(bytes: CVPixelBufferGetBaseAddress(buffer)!, count: stride * height)
        CVPixelBufferUnlockBaseAddress(buffer, .readOnly)
        check(sourceUnchanged, "特效不得写入采集原帧")
        let finished = runAsyncSync { await encoder.finish(finalTimestamp: 0.2) }
        let stats = encoder.mp4FrameStatistics
        check(finished == url && stats.received == 1 && stats.written == 1 && stats.failures == 0 && stats.backpressureDrops == 0,
              "直绘和回退路径均应恰好写入一个输入样本，补尾帧不计入统计")
        let correctPixels: Bool = runAsyncSync {
            let asset = AVURLAsset(url: url)
            guard let track = try? await asset.loadTracks(withMediaType: .video).first,
                  let reader = try? AVAssetReader(asset: asset) else { return false }
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
            reader.add(output)
            guard reader.startReading(), let sample = output.copyNextSampleBuffer(),
                  let frame = CMSampleBufferGetImageBuffer(sample) else { return false }
            defer { reader.cancelReading() }
            CVPixelBufferLockBaseAddress(frame, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
            let w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame), rowBytes = CVPixelBufferGetBytesPerRow(frame)
            let px = CVPixelBufferGetBaseAddress(frame)!.assumingMemoryBound(to: UInt8.self)
            func hasCyanRing(at yCenter: Int) -> Bool {
                for y in (yCenter - 12)...(yCenter + 12) {
                    for x in (w/4 - 12)...(w/4 + 12) {
                        let p = px + y * rowBytes + x * 4
                        if Int(p[0]) - Int(p[2]) > 80 && p[1] > 95 { return true }
                    }
                }
                return false
            }
            let upper = px + h/4 * rowBytes + w/2 * 4, lower = px + (3*h/4) * rowBytes + w/2 * 4
            return w % 2 == 0 && h % 2 == 0 && abs(w - width) <= 1 && abs(h - height) <= 1
                && hasCyanRing(at: h/4) && !hasCyanRing(at: 3*h/4) && Int(lower[2]) - Int(upper[2]) > 55
        }
        check(correctPixels, "解码后的点击环和背景上下分区应保持位置、颜色与尺寸（输入 \(width)×\(height)）")
    }
}

/// 写入时间戳不同但不足 1/600 秒的采集突发。两次读取同一成品，分别核对封装样本和实际显示帧。
private func testMP4BurstPresentationTimes(in directory: URL) {
    for fps in [30, 60, 120] {
        let url = directory.appendingPathComponent("burst-\(fps).mp4")
        let enc = MediaClipEncoder(format: .mp4, outputURL: url, options: RecordingOptions(mp4Resolution: .native), targetMP4FPS: fps)
        let times = [0.0, 0.095, 0.09516, 0.09532, 0.09548, 0.09564] + (1...6).map { 0.1 + Double($0) / Double(fps) }
        for (i, time) in times.enumerated() {
            var buffer: CVPixelBuffer?
            guard CVPixelBufferCreate(nil, 160, 96, kCVPixelFormatType_32BGRA, nil, &buffer) == kCVReturnSuccess, let buffer else {
                check(false, "应能创建录屏时间戳测试帧"); return
            }
            CVPixelBufferLockBaseAddress(buffer, [])
            memset(CVPixelBufferGetBaseAddress(buffer), Int32(10 * i), CVPixelBufferGetDataSize(buffer))
            CVPixelBufferUnlockBaseAddress(buffer, [])
            _ = enc.appendPixelBuffer(buffer, at: time)
            Thread.sleep(forTimeInterval: 0.008) // 输入实时编码器的速度与待测的源时间戳独立
        }
        let finished = runAsyncSync { await enc.finish(finalTimestamp: times.last! + 1.0 / Double(fps)) }
        check(finished == url && enc.capturedFrameCount == times.count, "\(fps)fps 启动突发的每一帧都应提交成功")
        let correct: Bool = runAsyncSync {
            let asset = AVURLAsset(url: url)
            guard let track = try? await asset.loadTracks(withMediaType: .video).first else { return false }
            let expected = times.map { Int64(($0 * 60_000).rounded()) }
            for decode in [false, true] {
                guard let reader = try? AVAssetReader(asset: asset) else { return false }
                let settings: [String: Any]? = decode ? [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA] : nil
                let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
                reader.add(output)
                guard reader.startReading() else { return false }
                var ticks: [Int64] = []
                while let sample = output.copyNextSampleBuffer() {
                    // 跳过 edit list 的空标记，按剪辑后时间与已解码画面的起点对齐。
                    guard CMSampleBufferGetNumSamples(sample) > 0 else { continue }
                    let pts = CMSampleBufferGetOutputPresentationTimeStamp(sample)
                    guard pts.isNumeric else { return false }
                    ticks.append(CMTimeConvertScale(pts, timescale: 60_000, method: .roundHalfAwayFromZero).value)
                }
                // 压缩样本按解码顺序返回；解码后的画面必须已经按显示顺序排列。
                if !decode { ticks.sort() }
                guard reader.status == .completed, ticks == expected else { return false }
            }
            return true
        }
        check(correct, "\(fps)fps MP4 的封装和系统解码均须逐帧保留原始 PTS")
    }
}

private func runAsyncSync<T: Sendable>(_ operation: @escaping @Sendable () async -> T) -> T {
    let sem = DispatchSemaphore(value: 0)
    let box = AsyncResultBox<T>()
    Task.detached {
        box.value = await operation()
        sem.signal()
    }
    sem.wait()
    return box.value!
}

@MainActor
private final class MockClipboardProjectionDriver: ClipboardProjectionDriver {
    var frontmostPID: pid_t = 4242
    var changeCount: Int = 100
    var writtenModes: [ClipboardProjectionMode] = []
    var failWrite = false
    var syntheticCommandVCount = 0
    var pendingProbes: [@MainActor (EditorFocusClassification) -> Void] = []
    var scheduledItems: [(delay: TimeInterval, work: DispatchWorkItem)] = []

    func isEditorFrontmost(pid: pid_t) -> Bool { pid == frontmostPID }
    func pasteboardChangeCount() -> Int { changeCount }

    func writeProjection(mode: ClipboardProjectionMode, transient: Bool, probe: ClipboardConsumptionProbe?) -> Int {
        changeCount += 1
        if failWrite { return -1 }
        writtenModes.append(mode)
        return changeCount
    }

    func postSyntheticCommandV() { syntheticCommandVCount += 1 }

    func startAsyncFocusProbe(pid: pid_t, completion: @escaping @MainActor (EditorFocusClassification) -> Void) {
        pendingProbes.append(completion)
    }

    func scheduleDelay(_ seconds: TimeInterval, action: @escaping @MainActor () -> Void) -> DispatchWorkItem {
        let work = DispatchWorkItem { MainActor.assumeIsolated { action() } }
        scheduledItems.append((seconds, work))
        return work
    }

    func resolveLatestProbe(_ focus: EditorFocusClassification) {
        guard !pendingProbes.isEmpty else { return }
        let fn = pendingProbes.removeLast()
        fn(focus)
    }

    func fireNextTimer() {
        while !scheduledItems.isEmpty {
            let item = scheduledItems.removeFirst()
            if !item.work.isCancelled {
                item.work.perform()
                return
            }
        }
    }
}

@MainActor
private func testAsyncEditorClipboardProjectionStateMachine(sampleImage: CGImage) {
    let editorPID: pid_t = 4242
    let editorBID = "com.google.antigravity"

    // 1) 切进内置终端后在异步探测返回前立刻按 ⌘V：探测命中终端时应升格路径并补发 1 次合成 ⌘V，不吞首贴
    do {
        let drv = MockClipboardProjectionDriver()
        let mgr = SmartClipboardProjectionManager(testDriver: drv)
        mgr.driveEditorActivated(pid: editorPID, bundleID: editorBID, image: sampleImage)
        check(mgr.currentProjectionMode == .imageOnly && drv.pendingProbes.count == 1, "切入编辑器应先投影纯净图像并启动异步探测")
        mgr.driveEditorCommandV()
        drv.resolveLatestProbe(.terminal)
        check(mgr.currentProjectionMode == .terminalImageAndPath && drv.syntheticCommandVCount == 1,
              "切进内置终端后立即按 ⌘V，后台探测命中终端应立刻补发一次合成 ⌘V")
        drv.fireNextTimer()
        check(drv.syntheticCommandVCount == 1, "已由异步探测补发的首次粘贴不应再被 120ms 兜底重复粘贴")
    }

    // 立即确认焦点和延迟复核两条路径都不能在写入失败后继续补粘贴。
    for delayed in [false, true] {
        let drv = MockClipboardProjectionDriver()
        let mgr = SmartClipboardProjectionManager(testDriver: drv)
        mgr.driveEditorActivated(pid: editorPID, bundleID: editorBID, image: sampleImage)
        if delayed { drv.resolveLatestProbe(.indeterminate) }
        mgr.driveEditorCommandV()
        if delayed { drv.fireNextTimer() }
        drv.failWrite = true
        drv.resolveLatestProbe(.terminal)
        check(drv.syntheticCommandVCount == 0 && mgr.currentProjectionMode == .imageOnly,
              "写入终端路径失败时不得补发 ⌘V 或继续持有路径投影")
    }

    // 2) 离开终端切回代码区：焦点变化瞬间应立即撤掉旧路径，避免立即按 ⌘V 把路径插进源码
    do {
        let drv = MockClipboardProjectionDriver()
        let mgr = SmartClipboardProjectionManager(testDriver: drv)
        mgr.driveEditorActivated(pid: editorPID, bundleID: editorBID, image: sampleImage)
        drv.resolveLatestProbe(.terminal)
        check(mgr.currentProjectionMode == .terminalImageAndPath, "终端焦点确认后应处于路径投影模式")
        mgr.driveEditorFocusChanged()
        check(mgr.currentProjectionMode == .imageOnly, "离开终端收到焦点变更时应同步撤掉旧路径并回到纯净图像")
        mgr.driveEditorCommandV()
        drv.resolveLatestProbe(.nonTerminalInput)
        drv.fireNextTimer()
        check(mgr.currentProjectionMode == .imageOnly && drv.syntheticCommandVCount == 0,
              "切回代码区后即使立即按 ⌘V 也绝不应把截图路径插进源码")
    }

    // 3) 已确认处于普通输入框时按 ⌘V，若 120ms 后的后台 AX 复核超时（.indeterminate）绝不补贴路径
    do {
        let drv = MockClipboardProjectionDriver()
        let mgr = SmartClipboardProjectionManager(testDriver: drv)
        mgr.driveEditorActivated(pid: editorPID, bundleID: editorBID, image: sampleImage)
        drv.resolveLatestProbe(.nonTerminalInput)
        mgr.driveEditorCommandV()
        drv.fireNextTimer()
        drv.resolveLatestProbe(.indeterminate)
        check(mgr.currentProjectionMode == .imageOnly && drv.syntheticCommandVCount == 0 && mgr.currentEditorFocus == .nonTerminalInput,
              "已确认普通输入框的 AX 复核超时应保持 .nonTerminalInput 且绝不补贴路径")
    }

    // 4) 120ms 兜底进入后台复核飞行途中，用户按 ⌘C / ⌘X 应立即取消该补粘贴复核
    do {
        let drv = MockClipboardProjectionDriver()
        let mgr = SmartClipboardProjectionManager(testDriver: drv)
        mgr.driveEditorActivated(pid: editorPID, bundleID: editorBID, image: sampleImage)
        drv.resolveLatestProbe(.indeterminate)
        mgr.driveEditorCommandV()
        drv.fireNextTimer() // 120ms 计时器触发，发起飞行中的后台复核探测
        check(drv.pendingProbes.count == 1, "120ms 兜底应发起后台复核探测")
        mgr.driveEditorCopyOrCut()
        drv.resolveLatestProbe(.terminal)
        check(mgr.currentProjectionMode == .imageOnly && drv.syntheticCommandVCount == 0,
              "复制或剪切应立即取消正在飞行的补粘贴复核，绝不覆写剪贴板或补发 ⌘V")
    }

    // 5) 剪贴板借用打断正在飞行的路径回落复核时，归还后仍应恢复并完成路径回落
    do {
        let drv = MockClipboardProjectionDriver()
        let mgr = SmartClipboardProjectionManager(testDriver: drv)
        mgr.driveEditorActivated(pid: editorPID, bundleID: editorBID, image: sampleImage)
        drv.resolveLatestProbe(.indeterminate)
        mgr.driveEditorCommandV()
        drv.fireNextTimer() // 120ms 兜底
        drv.resolveLatestProbe(.indeterminate) // 升格路径、补发 ⌘V 并挂起 220ms 回落
        check(mgr.currentProjectionMode == .terminalImageAndPath && drv.syntheticCommandVCount == 1, "不透明编辑器兜底应升格路径并挂起回落")
        drv.fireNextTimer() // 220ms 计时器触发，进入飞行中的回落复核探测
        check(drv.pendingProbes.count == 1, "220ms 回落计时器触发后应进入异步复核阶段")
        check(mgr.beginTransientPasteboardBorrow(), "借用剪贴板应识别当前归属权")
        check(mgr.endTransientPasteboardBorrow(restoreOwnedProjection: true), "借用结束须确认已恢复截图投影")
        drv.fireNextTimer() // 归还后重新调度的 220ms 回落计时器
        drv.resolveLatestProbe(.indeterminate)
        check(mgr.currentProjectionMode == .imageOnly, "剪贴板借用结束后应恢复未完成的路径回落并回到纯净图像")
        check(mgr.beginTransientPasteboardBorrow() && !mgr.endTransientPasteboardBorrow(restoreOwnedProjection: false),
              "未重挂投影时不能报告还原成功")
    }

    // 取词期间切换应用时，即使剪贴板版本已变化，也不能把终端路径覆盖到新内容上。
    do {
        let drv = MockClipboardProjectionDriver()
        let mgr = SmartClipboardProjectionManager(testDriver: drv)
        mgr.driveEditorActivated(pid: editorPID, bundleID: editorBID, image: sampleImage)
        check(mgr.beginTransientPasteboardBorrow(), "取词前应持有截图")
        drv.changeCount += 1
        let userCopy = drv.changeCount
        mgr.driveEditorActivated(pid: 7, bundleID: "com.apple.Terminal")
        check(drv.changeCount == userCopy && !mgr.endTransientPasteboardBorrow(restoreOwnedProjection: false),
              "借用期间切换应用不得抢回用户刚复制的内容")
    }
}
