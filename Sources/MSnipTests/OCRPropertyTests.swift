import CoreGraphics
import Foundation
import MSnipCore

func testOCRProperties() {
    testStripProperties()
    // 相邻框的高度差小于原排序容差，首尾却超过容差。穷举输入顺序，分行不能随识别返回顺序变化。
    for height in [0.007, 0.008, 0.009] {
        let boxes = (0...2).map { i in
            OCRLineObservation(box: CGRect(x: 0.1 + 0.1 * Double(i), y: 0.5 + 0.004 * Double(i),
                                           width: 0.09, height: height), text: String(i))
        }
        let expected = OCRTextFormatter.groupIntoVisualRows(boxes)
        for order in [[0, 2, 1], [1, 0, 2], [1, 2, 0], [2, 0, 1], [2, 1, 0]] {
            check(OCRTextFormatter.groupIntoVisualRows(order.map { boxes[$0] }) == expected,
                  "识别块乱序改变了分行 \(height) \(order)")
        }
    }

    // 在分栏探针两侧移动窄字框。不能只检查阅读顺序，还要验证每个原始块恰好出现一次。
    var items: [OCRLineObservation] = []
    for x in [0.05, 0.68] {
        for y in [0.1, 0.5, 0.9] {
            items.append(.init(box: CGRect(x: x, y: y, width: 0.25, height: 0.04), text: "[\(items.count)]"))
        }
    }
    for x in 35...65 {
        let label = OCRLineObservation(box: CGRect(x: Double(x) / 100, y: 0.5, width: 0.01, height: 0.04), text: "[6]")
        let result = OCRTextFormatter.format(items + [label], mode: .mergeParagraphs)
        for i in 0...6 {
            check(result.components(separatedBy: "[\(i)]").count == 2, "分栏丢字或重复，x=\(x)，结果 \(result)")
        }
    }

    for separator in ["\n", "\r", "\r\n", "\u{2028}", "\u{2029}"] {
        let lines = ["  multi-", "line", "中文", "内容", "", "x--", "y"]
        let raw = lines.joined(separator: separator)
        check(TextTranslationPipeline.hasMultipleLines(raw), "漏判换行 \(separator.debugDescription)")
        check(TextTranslationPipeline.mergeLineBreaks(raw) == "multiline中文内容\n\nx-- y",
              "换行类型不应改变合段结果 \(separator.debugDescription)")
    }

    // 独立按整段统计作为参考。阈值 0 表示禁用，组合字符与 emoji 均按 Character 计数。
    let parts = ["", " a ", " \t", "\r\n", "\u{2028}", "\n字", "e\u{301}👩‍💻"]
    for a in parts {
        for b in parts {
            for c in parts {
                let text = a + b + c
                let rows = text.split(whereSeparator: \.isNewline).filter { !$0.allSatisfy(\.isWhitespace) }.count
                let chars = text.filter { !$0.isWhitespace }.count
                for (l, n) in [(0, 0), (1, 0), (0, 2), (1, 3), (2, 1)] {
                    let policy = OCRAutoOpenPolicy(maxSilentLines: l, maxSilentChars: n)
                    let expected = (l > 0 && rows > l) || (n > 0 && chars > n)
                    check(OCRAutoPresentation.needsReview(text: text, hasTable: false, policy: policy) == expected,
                          "自动核对阈值 \(l)/\(n) 与全文统计不符 \(text.debugDescription)")
                }
            }
        }
    }

    // 0e27464：识别错误、粘连邮箱和非 ASCII 前缀都不能让打码漏掉用户名或错位。
    let echoes = SensitiveTextDetector.echoMatcher(for: ["user123", "user123", "othername"])
    for s in ["user123", "👩‍💻 USER123", "user123@qq.com user123", "user123x user123"] {
        let ranges = echoes(s, SensitiveTextDetector.detect(in: s))
        check(ranges == [s.range(of: "user123", options: [.caseInsensitive, .backwards])!], "跨行复用规则必须排除已打码部分 \(s)")
    }
    for prefix in ["", "中文👩‍💻", "key: ", String(repeating: "a", count: 256) + " "] {
        for at in ["@", "＠", " @ ", "0", "O", "Q", "©", "®"] {
            let first = "user123\(at)gmail.com"
            let text = prefix + first + "，user123@example.org+two@example.net"
            let hits = SensitiveTextDetector.detect(in: text)
            check(hits.map(\.matchedText) == [first, "user123@example.org", "+two@example.net"]
                  && hits.allSatisfy { $0.kind == .email && text[$0.range] == $0.matchedText },
                  "邮箱边界或原文位置错误 \(text)")
            check(SensitiveTextDetector.secretCores(of: hits) == ["user123"], "同一用户名应只提取一次 \(at)")
        }
    }
}

private func testStripProperties() {
    // 非法负重叠不能在两段间留下无人识别的像素。阈值前后、尾段回拉、整图和分片都要覆盖。
    for cross in [1, 7, 120, 620] {
        for n in [6 * cross, 6 * cross + 1, 9 * cross, 15 * cross + 3] {
            for overlap in [-1, 0, 1, 200] {
                let strips = OCRStripPlanner.strips(longLength: n, crossLength: cross, overlap: overlap)
                var next = 0
                for strip in strips {
                    check(strip.owned.lowerBound == next && !strip.owned.isEmpty &&
                          strip.owned.clamped(to: strip.range) == strip.owned && strip.range.clamped(to: 0..<n) == strip.range,
                          "片段归属有空洞、重叠或越界 n=\(n) cross=\(cross) overlap=\(overlap) \(strip)")
                    next = strip.owned.upperBound
                }
                check(next == n, "尾段未覆盖到底 n=\(n)")
            }
        }
    }
    let huge = OCRStripPlanner.transferStrips(width: .max, height: .max).strips
    check(huge.count == 4 && huge.last?.owned.upperBound == Int.max, "大尺寸计算不能在乘法或中点求和时溢出")
    check(OCRStripPlanner.strips(longLength: 123, crossLength: 1, overlap: .max).map(\.owned) == [0..<123],
          "重叠大于整图应退回单段")
    // 4ce87d8：首次模型编译不能被常规读超时打断，暖启动不应延长等待。
    for op in [VisionWorkerOp.ocr, .formula, .sensitiveBoxes, .barcodes] {
        for long in [false, true] {
            func timeout(warm: Bool, preparing: Bool) -> Int32 {
                VisionWorkerTimeouts.readTimeoutMs(op: op, isLongStrip: long, workerWarm: warm, needsPreparation: preparing)
            }
            let cold = timeout(warm: false, preparing: false)
            check(timeout(warm: true, preparing: false) < cold && cold < timeout(warm: false, preparing: true) &&
                  timeout(warm: true, preparing: true) == timeout(warm: false, preparing: true), "模型首次准备时间不足 \(op)")
        }
    }
}
