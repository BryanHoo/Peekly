import CoreGraphics
import Foundation

/// 空选区与无法读取选区的含义不同。只有后者可以主动尝试复制。
package enum SelectionReading: Equatable, Sendable {
    case text(String, range: NSRange? = nil, bounds: CGRect? = nil)
    case empty, unavailable, blocked

    /// 菜单处理期间，原生选区可能刚刚可读，也可能已被清空。只有仍读不到时才用副本。
    package func textAfterMenuCopy(_ copied: String) -> String? {
        switch self {
        case .text(let text, _, _): return text
        case .unavailable: return copied
        case .empty, .blocked: return nil
        }
    }
}

package enum SelectionBubbleStep: Equatable, Sendable {
    case show, retry, copyFromMenu, stop
    /// 终端程序自行高亮并复制，绝不能按拷贝菜单或发送按键。
    case terminalCopy
}

extension SelectionGestureFilter {
    /// 终端会给每行补空格。只丢弃行尾的空格和制表符，保留缩进及 CR/LF。
    package static func trimmingTrailingLineSpaces(in raw: String) -> String {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(raw.utf8.count)
        var end = 0
        for byte in raw.utf8 {
            if byte == 10 || byte == 13 { bytes.removeSubrange(end...) }
            bytes.append(byte)
            if byte != 32 && byte != 9 { end = bytes.count }
        }
        return String(decoding: bytes[..<end], as: UTF8.self)
    }
}

/// 每次手势独立记录所有读取结果。后续的 AX 超时不能抹掉先前见到的空选区或旧选文。
package struct SelectionBubbleInspection {
    package static let delaysMS = [40, 120, 245]
    private let before: SelectionReading
    private let clickCount: Int
    private var sawText = false
    private var sawEmpty = false

    package init(before: SelectionReading, clickCount: Int) {
        self.before = before
        self.clickCount = clickCount
        if case .text = before { sawText = true }
    }

    package mutating func step(_ after: SelectionReading, differentElement: Bool, final: Bool,
                               menuCopyAllowed: Bool, terminalCopyAvailable: Bool) -> SelectionBubbleStep {
        guard before != .blocked else { return .stop }
        switch after {
        case .blocked: return .stop
        case .empty, .unavailable:
            if after == .empty { sawEmpty = true }
            guard final else { return .retry }
            guard !sawText else { return .stop }
            if terminalCopyAvailable { return .terminalCopy }
            return !sawEmpty && menuCopyAllowed ? .copyFromMenu : .stop
        case .text(let text, let range, let bounds):
            sawText = true
            guard SelectionGestureFilter.isValidBubbleSelection(text) else { return .stop }
            guard clickCount < 2, !differentElement,
                  case .text(let old, let oldRange, let oldBounds) = before, old == text else { return .show }
            if let range, let oldRange {
                if range != oldRange { return .show }
            } else if SelectionGestureFilter.didWindowGeometryChange(before: oldBounds, after: bounds) {
                return .show
            }
            // 松手首帧应用可能还没有更新选区。重试仍是原处的原文时，复制也只会得到旧选区。
            return final ? .stop : .retry
        }
    }
}
