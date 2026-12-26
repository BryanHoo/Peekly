import CoreGraphics
import Foundation

/// 空选区与无法读取选区的含义不同。只有后者可以主动尝试复制。
package enum SelectionReading: Equatable, Sendable {
    case text(String, range: NSRange? = nil, bounds: CGRect? = nil)
    case empty, unavailable, blocked
}

package enum SelectionBubbleStep: Equatable, Sendable {
    case show, retry, fallback, stop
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

    /// I 形光标说明应用此刻允许拖选文字，表格单元格、画布和列表都不会显示它。只比外形比例和热点的相对位置，
    /// 用户调大指针或改了颜色也能认出，竖排文字的光标外形相近，也在容差内。
    package static func isTextCursor(size: CGSize, hotSpot: CGPoint, like beam: CGSize, beamHotSpot: CGPoint) -> Bool {
        // 尺寸为零时比值是 inf 或 nan，比较结果都是 false。
        func close(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.03 }
        return close(size.width / size.height, beam.width / beam.height)
            && close(hotSpot.x / size.width, beamHotSpot.x / beam.width)
            && close(hotSpot.y / size.height, beamHotSpot.y / beam.height)
    }

    /// retrying 只记录松手后的第一次查询，不能把按下时的旧选区当作重试依据。
    package static func bubbleStep(
        before: SelectionReading, after: SelectionReading, clickCount: Int, differentElement: Bool,
        retrying first: SelectionReading?, isTerminal: Bool
    ) -> SelectionBubbleStep {
        guard before != .blocked, first != .blocked else { return .stop }
        switch after {
        case .blocked: return .stop
        case .empty, .unavailable:
            guard let first else { return .retry }
            if first == .unavailable && after == .unavailable { return .fallback }
            guard isTerminal, first == .empty || first == .unavailable else { return .stop }
            return .terminalCopy
        case .text(let text, let range, let bounds):
            guard isValidBubbleSelection(text) else { return .stop }
            guard clickCount < 2, !differentElement,
                  case .text(let old, let oldRange, let oldBounds) = before, old == text else { return .show }
            if let range, let oldRange {
                if range != oldRange { return .show }
            } else if didWindowGeometryChange(before: oldBounds, after: bounds) {
                return .show
            }
            // 松手首帧应用可能还没有更新选区。重试仍是原处的原文时，复制也只会得到旧选区。
            return first == nil ? .retry : .stop
        }
    }
}
