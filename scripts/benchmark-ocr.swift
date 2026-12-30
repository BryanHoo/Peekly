import Foundation
import MSnipCore

// 在同一台机器、同一构建模式下比较。预热一次，报告七批次的中位数，每次都核对结果。
func measure(_ name: String, iterations: Int, expected: Int, _ work: () -> Int) {
    precondition(work() == expected, name)
    var samples: [Double] = []
    for _ in 0..<7 {
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<iterations { precondition(work() == expected, name) }
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        samples.append(Double(elapsed) / Double(iterations) / 1000)
    }
    print(name, String(format: "%.2f µs", samples.sorted()[3]))
}

for n in [8, 2048] {
    let text = String(repeating: "测试文本 sample line 12345\n", count: n)
    measure("自动核对 \(n) 行", iterations: n == 8 ? 1000 : 20, expected: n > 15 ? 1 : 0) {
        OCRAutoPresentation.needsReview(text: text, hasTable: false) ? 1 : 0
    }
    measure("合段 \(n) 行", iterations: n == 8 ? 300 : 3, expected: text.utf8.count - n) {
        OCRTextFormatter.mergeTranscriptLines(text).utf8.count
    }
}
for n in [24, 4096] {
    let text = String(repeating: "a", count: n) + " user123@gmail.com"
    measure("打码检测 \(n) 字母前缀", iterations: n == 24 ? 200 : 1, expected: 1) {
        SensitiveTextDetector.detect(in: text).count
    }
}
