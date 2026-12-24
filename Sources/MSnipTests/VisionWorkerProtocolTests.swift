import Carbon
import CoreGraphics
import Foundation
import MSnipCore

func testVisionWorkerAndIdleGuards() {
    testVisionModelPreparation()
    testWorkerOCRStrips()

    // 1. VisionWorkerRequestHeader 编解码与防越界校验
    let hdr = VisionWorkerRequestHeader(
        op: .ocr, exactCodeMode: true, detectBarcodes: true,
        width: 120, height: 80, payloadLength: 120 * 80 * 4
    )
    let encodedHdr = hdr.encode()
    check(encodedHdr.count == VisionWorkerRequestHeader.byteSize, "请求头固定 20 字节")
    check(VisionWorkerRequestHeader.decode(encodedHdr) == hdr, "请求头往返编解码一致")

    var badMagic = encodedHdr
    badMagic[0] ^= 0xFF
    check(VisionWorkerRequestHeader.decode(badMagic) == nil, "非法魔数应被拒绝")

    let mismatch = VisionWorkerRequestHeader(op: .barcodes, width: 10, height: 10, payloadLength: 100).encode()
    check(VisionWorkerRequestHeader.decode(mismatch) == nil, "像素长度不匹配应被拒绝")

    let zeroDim = VisionWorkerRequestHeader(op: .sensitiveBoxes, width: 0, height: 10, payloadLength: 0).encode()
    check(VisionWorkerRequestHeader.decode(zeroDim) == nil, "零宽高图像应被拒绝")

    // 2. VisionWorkerResponse 往返编解码（含中文文本、条码与隐私框）
    let resp = VisionWorkerResponse(
        observations: [
            OCRLineObservation(box: CGRect(x: 0.125, y: 0.25, width: 0.5, height: 0.125), text: "你好 MSnip 🚀"),
            OCRLineObservation(box: CGRect(x: 0.0, y: 0.75, width: 1.0, height: 0.25), text: "key = 12345")
        ],
        barcodes: ["https://example.com/qr", "CODE-128"],
        sensitiveBoxes: [CGRect(x: 0.25, y: 0.5, width: 0.25, height: 0.125)],
        barcodeItems: [
            DetectedBarcode(payload: "https://example.com/qr", box: CGRect(x: 0.125, y: 0.25, width: 0.25, height: 0.25), isQRCode: true),
            DetectedBarcode(payload: "CODE-128", box: CGRect(x: 0.5, y: 0.5, width: 0.375, height: 0.125), isQRCode: false)
        ]
    )
    let frame = resp.encodeFrame()
    let parsedHdr = VisionWorkerResponse.decodeHeader(frame.prefix(VisionWorkerResponse.headerByteSize))
    check(parsedHdr?.ok == true, "响应头应为 ok")
    check(parsedHdr?.payloadLength == frame.count - VisionWorkerResponse.headerByteSize, "响应体长度一致")
    let decodedResp = VisionWorkerResponse.decodeBody(Data(frame.dropFirst(VisionWorkerResponse.headerByteSize)))
    check(decodedResp == resp, "响应体往返编解码完全一致")

    let emptyFrame = VisionWorkerResponse().encodeFrame()
    let emptyHdr = VisionWorkerResponse.decodeHeader(emptyFrame.prefix(VisionWorkerResponse.headerByteSize))
    check(emptyHdr?.ok == true, "空响应头应为 ok")
    check(VisionWorkerResponse.decodeBody(Data(emptyFrame.dropFirst(VisionWorkerResponse.headerByteSize))) == VisionWorkerResponse(), "空响应体往返一致")
    check(VisionWorkerResponse.decodeBody(Data([1, 2])) == nil, "截断响应体应被拒绝")

    // 3. VisionWorkerCodec RGBA 像素无损往返
    let w = 8, h = 6
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(colorSpace: cs, components: [0.2, 0.6, 0.8, 1.0])!)
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    let srcImg = ctx.makeImage()!
    let extracted = VisionWorkerCodec.extractRGBA(from: srcImg)
    check(extracted != nil && extracted?.width == w && extracted?.height == h && extracted?.data.count == w * h * 4, "extractRGBA 输出合法尺寸与字节数")
    let rebuilt = VisionWorkerCodec.makeCGImage(rgba: extracted!.data, width: w, height: h)
    check(rebuilt != nil && rebuilt?.width == w && rebuilt?.height == h, "makeCGImage 重建尺寸一致")
    let reExtracted = VisionWorkerCodec.extractRGBA(from: rebuilt!)
    check(reExtracted?.data == extracted?.data, "RGBA 往返像素零失真")

    // 4. ShelfTriggerGeometry 顶边 2pt 感应条几何与 hitsTopCenterTrigger 对齐
    for scr in [CGRect(x: 0, y: 0, width: 1440, height: 900), CGRect(x: -1920, y: 0, width: 1920, height: 1080), CGRect(x: 0, y: 0, width: 3440, height: 1440)] {
        let strip = ShelfTriggerGeometry.topCenterSensorRect(for: scr)
        check(strip.maxY == scr.maxY && strip.height == 2.0, "感应条紧贴屏幕物理顶边 2pt")
        check(abs(strip.midX - scr.midX) <= 1.0, "感应条水平居中")
        check(ShelfTriggerGeometry.hitsTopCenterTrigger(point: CGPoint(x: strip.midX, y: scr.maxY), screenFrame: scr, isDragging: false), "中心命中顶边热区")
        check(ShelfTriggerGeometry.hitsTopCenterTrigger(point: CGPoint(x: strip.minX + 1, y: scr.maxY - 1), screenFrame: scr, isDragging: false), "左端内侧命中顶边热区")
        check(!ShelfTriggerGeometry.hitsTopCenterTrigger(point: CGPoint(x: strip.minX - 10, y: scr.maxY), screenFrame: scr, isDragging: false), "热区外侧不误触发")
    }

    // 5. EditorPasteMonitor 剪贴板改写快捷键精确过滤（屏蔽普通打字与 ⌘S/⌘P/⌘F/⌘Z/⌘V）
    check(EditorPasteMonitor.isClipboardMutationShortcut(keyCode: kVK_ANSI_C, modifiers: .maskCommand), "⌘C 应触发剪贴板归属复核")
    check(EditorPasteMonitor.isClipboardMutationShortcut(keyCode: kVK_ANSI_X, modifiers: .maskCommand), "⌘X 应触发剪贴板归属复核")
    check(EditorPasteMonitor.isClipboardMutationShortcut(keyCode: kVK_ANSI_C, modifiers: [.maskCommand, .maskShift]), "⌘⇧C 应触发剪贴板归属复核")
    check(!EditorPasteMonitor.isClipboardMutationShortcut(keyCode: kVK_ANSI_V, modifiers: .maskCommand), "⌘V 单独处理不走泛键复核")
    check(!EditorPasteMonitor.isClipboardMutationShortcut(keyCode: kVK_ANSI_S, modifiers: .maskCommand), "⌘S 不应唤醒剪贴板复核")
    check(!EditorPasteMonitor.isClipboardMutationShortcut(keyCode: kVK_ANSI_F, modifiers: .maskCommand), "⌘F 不应唤醒剪贴板复核")
    check(!EditorPasteMonitor.isClipboardMutationShortcut(keyCode: kVK_ANSI_Z, modifiers: .maskCommand), "⌘Z 不应唤醒剪贴板复核")
    check(!EditorPasteMonitor.isClipboardMutationShortcut(keyCode: kVK_ANSI_C, modifiers: []), "普通按键 c 不应唤醒")
    check(!EditorPasteMonitor.isClipboardMutationShortcut(keyCode: kVK_ANSI_C, modifiers: [.maskCommand, .maskControl]), "⌘⌃C 不应唤醒")
}

private func testWorkerOCRStrips() {
    typealias Header = VisionWorkerRequestHeader
    for (w, h) in [(2048, 8192), (4096, 4096), (16_384, 1024), (1, 16_384)] {
        check(Header.canTransfer(width: w, height: h), "刚好在传输上限内的图片不分段")
    }
    check(!Header.canTransfer(width: Int.max, height: 2) && !Header.canTransfer(width: 1, height: 0),
          "先拒绝非法尺寸，避免像素长度溢出")
    let portrait = OCRStripPlanner.transferStrips(width: 2048, height: 8300)
    check(portrait.vertical && portrait.strips.count == 4 && portrait.strips.allSatisfy { $0.range.count == 2375 },
          "刚超限的长图要保留整行，四段等长并留出接缝上下文")
    let landscape = OCRStripPlanner.transferStrips(width: 6000, height: 3200)
    check(landscape.vertical && landscape.strips.count == 2 && landscape.strips.allSatisfy { $0.range.count == 1800 },
          "普通宽屏大图沿行分两段，避免切断同行文字")
    for (w, h) in [(2048, 8300), (2048, 8193), (6000, 3200), (16_385, 160), (1080, 17_000), (20_000, 18_000)] {
        var pieces = [(w, h)], leaves = 0, valid = true
        while let (width, height) = pieces.popLast() {
            if Header.canTransfer(width: width, height: height) {
                leaves += 1
                continue
            }
            let (vertical, parts) = OCRStripPlanner.transferStrips(width: width, height: height)
            let length = vertical ? height : width
            guard parts.count > 1, parts.first?.owned.lowerBound == 0, parts.last?.owned.upperBound == length,
                  parts.allSatisfy({ $0.range.count < length && !$0.owned.isEmpty && $0.owned.clamped(to: $0.range) == $0.owned }),
                  zip(parts, parts.dropFirst()).allSatisfy({ $0.owned.upperBound == $1.owned.lowerBound &&
                      $0.range.upperBound - $1.range.lowerBound >= OCRStripPlanner.defaultOverlap }) else { valid = false; break }
            for part in parts {
                pieces.append(vertical ? (width, part.range.count) : (part.range.count, height))
            }
        }
        check(valid && leaves > 1, "超尺寸或超字节上限的图片须分成有重叠、无缺口、都能独立发送的原比例分段")
    }

    // 两段都看得到接缝处同一行与同一码，中心恰好落在归属区边界。
    let strips = [OCRStrip(range: 0..<96, owned: 0..<64), OCRStrip(range: 32..<128, owned: 64..<128)]
    let image = CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
    for vertical in [true, false] {
        var calls = 0
        let result = OCRStripPlanner.recognize(image, vertical: vertical, strips: strips) { piece in
            check((vertical ? piece.height : piece.width) == 96, "识别段直接取原图像素，不能缩放")
            let center = (CGFloat(64 - strips[calls].range.lowerBound)) / 96
            calls += 1
            let box = CGRect(x: (vertical ? 0.5 : center) - 0.125, y: (vertical ? 1 - center : 0.5) - 0.125,
                             width: 0.25, height: 0.25)
            let textBox = box.offsetBy(dx: vertical ? -0.3 : 0, dy: vertical ? 0 : 0.3)
            return ([OCRLineObservation(box: textBox, text: "A")], ["QR"])
        }
        guard let (lines, codes) = result, let line = lines.first else { check(false, "重叠区文字丢失"); return }
        check(calls == 2 && lines.count == 1 && line.text == "A" && codes == ["QR"], "接缝处的文字和条码只保留一次")
        check(abs(line.box.midY - (vertical ? 0.5 : 0.8)) < 1e-6 && abs(line.box.midX - (vertical ? 0.2 : 0.5)) < 1e-6,
              "横竖图的识别框应映射回原图")

        // 同一行分别落在接缝两侧，按中心硬切时一种偏移会重复，另一种会丢失。
        for offset in [-2, 2] {
            var i = 0
            let shifted = OCRStripPlanner.recognize(image, vertical: vertical, strips: strips) { _ in
                let center = CGFloat(64 + (i == 0 ? offset : -offset) - strips[i].range.lowerBound) / 96
                i += 1
                func line(at cross: CGFloat) -> OCRLineObservation {
                    OCRLineObservation(box: CGRect(x: (vertical ? cross : center) - 0.1, y: (vertical ? 1 - center : cross) - 0.1,
                                                   width: 0.2, height: 0.2), text: "Bridge")
                }
                return ([line(at: 0.2), line(at: 0.7)], [])
            }
            check(shifted?.0.count == 2, "接缝处几像素误差不能漏字或重字，不同位置的相同文字应分别保留")
        }
    }
    var calls = 0
    let cancelled = OCRStripPlanner.recognize(image, vertical: true, strips: strips) { _ in calls += 1; return nil }
    check(cancelled == nil && calls == 1, "取消后不再识别下一段，也不回传半张图")
}

/// 离线识字模型准备记录：系统版本变了、缓存被清掉或没记录过时都要等系统重新编译，并按此放宽等待上限
private func testVisionModelPreparation() {
    typealias Rec = VisionModelPreparationRecord
    check(Rec.needsPreparation(.text, record: nil, currentBuild: "26B123", cacheDirPresent: true), "没有记录时需要准备")

    let ready = Rec(osBuild: "26B123", textReady: true, formulaReady: true, cacheDirSeen: true)
    check(Rec(serialized: ready.serialized) == ready, "准备记录往返序列化一致")
    check(ready.serialized == "26B123|formula,text|1", "分组按名称排序存储")
    check(Rec(osBuild: "26B123", textReady: true).serialized == "26B123|text|0" && Rec(osBuild: "26B123", formulaReady: true).serialized == "26B123|formula|0"
          && Rec(osBuild: "26B123").serialized == "26B123||0", "只准备了一组或都没准备时的存储格式")
    check(Rec(serialized: "26B123||1") == Rec(osBuild: "26B123", cacheDirSeen: true), "没有分组的记录也能读回")
    check(Rec(serialized: "") == nil && Rec(serialized: "26B123|text") == nil, "残缺记录视为没有记录")
    check(Rec(serialized: "26B123|text,bogus|0") == Rec(osBuild: "26B123", textReady: true), "未知分组被忽略")

    check(!Rec.needsPreparation(.text, record: ready, currentBuild: "26B123", cacheDirPresent: true), "同一系统版本、缓存还在时不用再准备")
    check(Rec.needsPreparation(.text, record: ready, currentBuild: "26C45", cacheDirPresent: true), "升级系统后要重新准备")
    check(Rec.needsPreparation(.text, record: ready, currentBuild: "26B123", cacheDirPresent: false), "缓存被清理工具清掉后要重新准备")
    let textOnly = Rec(osBuild: "26B123", textReady: true, cacheDirSeen: true)
    check(Rec.needsPreparation(.formula, record: textOnly, currentBuild: "26B123", cacheDirPresent: true), "公式模型单独编译，没准备过就要等")
    let noDir = Rec(osBuild: "26B123", textReady: true, cacheDirSeen: false)
    check(!Rec.needsPreparation(.text, record: noDir, currentBuild: "26B123", cacheDirPresent: false), "从没见过缓存目录（如 Intel 版）时不按目录判断")

    let afterUpgrade = Rec.marking(.text, record: ready, currentBuild: "26C45", cacheDirPresent: true)
    check(afterUpgrade == Rec(osBuild: "26C45", textReady: true, cacheDirSeen: true), "升级系统后丢弃旧版本的分组")
    let sameBuild = Rec.marking(.text, record: ready, currentBuild: "26B123", cacheDirPresent: true)
    check(sameBuild.textReady && sameBuild.formulaReady, "同一版本上补记分组时保留已有的")
    let wiped = Rec.marking(.formula, record: Rec(osBuild: "26B123", textReady: true, cacheDirSeen: true), currentBuild: "26B123", cacheDirPresent: false)
    check(!wiped.textReady && wiped.formulaReady, "缓存目录没了时丢弃之前的分组")
    check(wiped.cacheDirSeen && Rec.needsPreparation(.formula, record: wiped, currentBuild: "26B123", cacheDirPresent: false),
          "缓存刚被清掉、内存里的子进程答完一次后，目录没重建前仍按需要编译处理")
    // 缓存被清掉后先作废全部分组；识字重新编译把目录建回来以后，公式仍要重新编译
    let invalidated = Rec.validated(ready, currentBuild: "26B123", cacheDirPresent: false)
    check(invalidated == Rec(osBuild: "26B123", cacheDirSeen: true), "发现缓存被清掉时作废全部分组并保留「见过目录」")
    let textRebuilt = Rec.marking(.text, record: invalidated, currentBuild: "26B123", cacheDirPresent: true)
    check(textRebuilt.textReady && !textRebuilt.formulaReady && Rec.needsPreparation(.formula, record: textRebuilt, currentBuild: "26B123", cacheDirPresent: true),
          "识字重新编好后，被清掉的公式模型仍算没准备好")
    check(Rec.validated(nil, currentBuild: "26B123", cacheDirPresent: false) == Rec(osBuild: "26B123"), "没有记录时从空记录开始")
    check(Rec.validated(ready, currentBuild: "26B123", cacheDirPresent: true) == ready, "一切正常时记录不变，不重复写入")

    check(VisionModelGroup(op: .formula) == .formula && VisionModelGroup(op: .sensitiveBoxes) == .text && VisionModelGroup(op: .barcodes) == .text, "公式单独一组，其余共用文字模型")
    check(!VisionModelGroup.provesPrepared(op: .barcodes) && VisionModelGroup.provesPrepared(op: .ocr), "单独扫码成功不能说明文字模型已编译")

    typealias T = VisionWorkerTimeouts
    check(T.readTimeoutMs(op: .ocr, isLongStrip: false, workerWarm: true, needsPreparation: false) == 12_000, "常驻子进程识字 12 秒")
    check(T.readTimeoutMs(op: .ocr, isLongStrip: false, workerWarm: false, needsPreparation: false) == 22_000, "新起的子进程多给 10 秒")
    check(T.readTimeoutMs(op: .barcodes, isLongStrip: false, workerWarm: true, needsPreparation: false) == 6_000, "扫码 6 秒")
    check(T.readTimeoutMs(op: .ocr, isLongStrip: true, workerWarm: true, needsPreparation: false) == 22_000, "超长图 22 秒")
    // 本机实测第一次编译识字约 21 秒、公式约 16 秒，旧的 22 秒上限会在较慢的 Mac 上反复打断编译
    check(T.readTimeoutMs(op: .formula, isLongStrip: false, workerWarm: true, needsPreparation: true) >= 60_000, "模型没准备好时给足编译时间")
}
