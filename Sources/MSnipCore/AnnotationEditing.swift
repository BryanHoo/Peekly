import CoreGraphics
import Foundation

// MARK: - 标注控制柄与二次编辑核心几何

/// 选中标注对象的可拖拽控制柄类型（支持八向框体/四边拖拽、箭头/直线双端点与曲线锚点、步骤徽章半径与尾针、文字/笔迹四角缩放）
public enum AnnotationHandle: Equatable, Sendable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    case startPoint, endPoint
    case curveAnchor(Int)
    case curveInsert(Int)
    case stepTail
    case stepRadius
    case textTail

    public var isGhostHandle: Bool {
        if case .curveInsert = self { return true }
        return false
    }
}

/// 控制柄类型与其在画布坐标系中的锚点位置
public struct AnnotationHandlePoint: Equatable, Sendable {
    public let handle: AnnotationHandle
    public let point: CGPoint

    public init(handle: AnnotationHandle, point: CGPoint) {
        self.handle = handle
        self.point = point
    }
}

public extension Annotation {
    /// 对应当前标注的源工具类型（供前台工具直拖优先级与二级样式栏自动联动）
    var sourceTool: ToolKind {
        switch payload {
        case .rect:         return .rect
        case .ellipse:      return .ellipse
        case .arrow:        return .arrow
        case .line:         return .line
        case .pen:          return .pen
        case .highlighter:  return .highlighter
        case .step:         return .step
        case .mosaic:       return .mosaic
        case .gaussianBlur: return .gaussianBlur
        case .spotlight:    return .spotlight
        case .text:         return .text
        }
    }

    /// 判定在当前工具激活态下，点击已有标注时是否应直接选中并拖拽（PixPin 风格：无需先取消工具）：
    /// - 橡皮擦始终执行擦除；已选中 / 无工具 / 按住 ⌘ 始终允许直拖；
    /// - 画笔与荧光笔自由涂鸦期间不抢占未选中的标注；
    /// - 框线、箭头/直线、文字、步骤序号以及非涂鸦工具下的自由笔迹均可直接点中拖动；
    /// - 大面积底纹（马赛克/毛玻璃/聚光灯）仅在同类工具或已选中/无工具下直拖，避免在打码区上方画红框时误拖底层打码。
    func canDirectlyGrab(activeTool: ToolKind?, isSelected: Bool, commandHeld: Bool) -> Bool {
        if activeTool == .eraser { return false }
        if isSelected || activeTool == nil || commandHeld { return true }
        if activeTool == .pen || activeTool == .highlighter { return false }
        switch payload {
        case .rect, .ellipse, .arrow, .line, .text, .step, .pen, .highlighter:
            return true
        case .mosaic, .gaussianBlur, .spotlight:
            return activeTool == sourceTool
        }
    }

    /// 矩形 / 椭圆 / 打码 / 文字 / 笔迹用于绘制控制柄与选中框的基准几何框
    var handleBox: CGRect? {
        switch payload {
        case .rect(let r), .ellipse(let r), .mosaic(let r), .gaussianBlur(let r), .spotlight(let r):
            return r
        case .text(let origin, _, let size, _):
            return CGRect(origin: origin, size: CGSize(width: max(20, size.width), height: max(20, size.height)))
        case .pen(let pts), .highlighter(let pts):
            guard let first = pts.first else { return nil }
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for p in pts {
                minX = min(minX, p.x); maxX = max(maxX, p.x)
                minY = min(minY, p.y); maxY = max(maxY, p.y)
            }
            return CGRect(x: minX, y: minY, width: max(8, maxX - minX), height: max(8, maxY - minY))
        case .arrow, .line, .step:
            return nil
        }
    }

    /// 选中态虚线框几何范围（与控制柄严格对齐；箭头、直线与步骤序号不画外接矩形框）
    var selectionOutlineRect: CGRect? {
        switch payload {
        case .arrow, .line, .step:
            return nil
        default:
            return handleBox
        }
    }

    /// 选中态移动命中测试：已选中对象允许直接拖拽其整个包围盒内部，不再要求精准点中细边框
    func hitMoveTarget(at p: CGPoint, isSelected: Bool, tolerance: CGFloat = 7.0) -> Bool {
        if isSelected, let box = handleBox {
            if box.insetBy(dx: -tolerance, dy: -tolerance).contains(p) {
                return true
            }
        }
        return hitTest(p, tolerance: tolerance)
    }

    /// 计算步骤序号徽章的圆周缩放控制柄位置（有尾针时自动落在与尾针正交的另一侧避免重叠）
    private func stepRadiusHandlePoint(center: CGPoint, tail: CGPoint?) -> CGPoint {
        let r = style.stepBadgeRadius
        if let tail {
            let dx = tail.x - center.x
            let dy = tail.y - center.y
            let dist = hypot(dx, dy)
            if dist > 1.0 {
                let nx = -dx / dist
                let ny = -dy / dist
                return CGPoint(x: center.x + nx * r, y: center.y + ny * r)
            }
        }
        let d = r * 0.70710678
        return CGPoint(x: center.x + d, y: center.y + d)
    }

    /// 返回当前标注支持的二次编辑控制柄列表（角点/端点在前、边中点在后，确保小框优先命中角点）
    func editableHandles() -> [AnnotationHandlePoint] {
        switch payload {
        case .rect(let r), .ellipse(let r), .mosaic(let r), .gaussianBlur(let r), .spotlight(let r):
            var list: [AnnotationHandlePoint] = [
                AnnotationHandlePoint(handle: .topLeft, point: CGPoint(x: r.minX, y: r.minY)),
                AnnotationHandlePoint(handle: .topRight, point: CGPoint(x: r.maxX, y: r.minY)),
                AnnotationHandlePoint(handle: .bottomLeft, point: CGPoint(x: r.minX, y: r.maxY)),
                AnnotationHandlePoint(handle: .bottomRight, point: CGPoint(x: r.maxX, y: r.maxY))
            ]
            if r.width >= 24 {
                list.append(AnnotationHandlePoint(handle: .top, point: CGPoint(x: r.midX, y: r.minY)))
                list.append(AnnotationHandlePoint(handle: .bottom, point: CGPoint(x: r.midX, y: r.maxY)))
            }
            if r.height >= 24 {
                list.append(AnnotationHandlePoint(handle: .left, point: CGPoint(x: r.minX, y: r.midY)))
                list.append(AnnotationHandlePoint(handle: .right, point: CGPoint(x: r.maxX, y: r.midY)))
            }
            return list
        case .arrow(let a, let b, let anchors), .line(let a, let b, let anchors):
            var list: [AnnotationHandlePoint] = [
                AnnotationHandlePoint(handle: .startPoint, point: a),
                AnnotationHandlePoint(handle: .endPoint, point: b)
            ]
            for (i, pt) in anchors.enumerated() {
                list.append(AnnotationHandlePoint(handle: .curveAnchor(i), point: pt))
            }
            if anchors.count < AnnotationCurve.maxAnchors {
                let segs = AnnotationCurve.segments(from: a, to: b, anchors: anchors)
                for (i, seg) in segs.enumerated() where hypot(seg.p3.x - seg.p0.x, seg.p3.y - seg.p0.y) >= AnnotationCurve.minInsertSegmentLength {
                    list.append(AnnotationHandlePoint(handle: .curveInsert(i), point: AnnotationCurve.midpoint(of: seg)))
                }
            }
            return list
        case .step(let center, let tail, _):
            var list: [AnnotationHandlePoint] = []
            if let tail {
                list.append(AnnotationHandlePoint(handle: .stepTail, point: tail))
            }
            list.append(AnnotationHandlePoint(handle: .stepRadius, point: stepRadiusHandlePoint(center: center, tail: tail)))
            return list
        case .text(_, _, _, let tail):
            guard let r = handleBox else { return [] }
            var list: [AnnotationHandlePoint] = [
                AnnotationHandlePoint(handle: .topLeft, point: CGPoint(x: r.minX, y: r.minY)),
                AnnotationHandlePoint(handle: .topRight, point: CGPoint(x: r.maxX, y: r.minY)),
                AnnotationHandlePoint(handle: .bottomLeft, point: CGPoint(x: r.minX, y: r.maxY)),
                AnnotationHandlePoint(handle: .bottomRight, point: CGPoint(x: r.maxX, y: r.maxY))
            ]
            if let tail {
                list.insert(AnnotationHandlePoint(handle: .textTail, point: tail), at: 0)
            }
            return list
        case .pen, .highlighter:
            guard let r = handleBox else { return [] }
            return [
                AnnotationHandlePoint(handle: .topLeft, point: CGPoint(x: r.minX, y: r.minY)),
                AnnotationHandlePoint(handle: .topRight, point: CGPoint(x: r.maxX, y: r.minY)),
                AnnotationHandlePoint(handle: .bottomLeft, point: CGPoint(x: r.minX, y: r.maxY)),
                AnnotationHandlePoint(handle: .bottomRight, point: CGPoint(x: r.maxX, y: r.maxY))
            ]
        }
    }

    /// 检测鼠标点是否命中某个二次编辑控制柄：
    /// - 对小框在中心保留明确移动区，避免 4 个角柄重叠压死导致无法拖动；
    /// - 对矩形/椭圆/打码/聚光灯支持直接拖选中框四条边本身（不必只瞄准中间圆点）。
    func hitEditableHandle(at point: CGPoint, radius: CGFloat = 9.0) -> AnnotationHandle? {
        if case .text(_, _, _, let tail?) = payload,
           hypot(point.x - tail.x, point.y - tail.y) <= radius {
            return .textTail
        }
        if let r = handleBox {
            // 极小标注保留中心 ~44% 区域专门用于移动，从外侧/角点仍享有完整半径便于抓柄
            let innerReserve = r.insetBy(dx: min(radius, r.width * 0.28), dy: min(radius, r.height * 0.28))
            if innerReserve.width > 0 && innerReserve.height > 0 && innerReserve.contains(point) {
                return nil
            }
        } else if case .step(let center, _, _) = payload {
            // 步骤徽章中心 60% 区域专留给移动，避免小徽章被圆周半径控制柄挤占中心
            if hypot(point.x - center.x, point.y - center.y) < style.stepBadgeRadius * 0.6 {
                return nil
            }
        }
        // 1) 优先命中显式控制柄（实体端点/锚点严格优先于幽灵插点，且同类内选最近的一个防交叉错选）
        var bestHandle: AnnotationHandle?
        var bestDist = radius + 0.001
        var bestGhost: AnnotationHandle?
        var bestGhostDist = radius + 0.001
        for item in editableHandles() {
            let d = hypot(point.x - item.point.x, point.y - item.point.y)
            guard d <= radius else { continue }
            if item.handle.isGhostHandle {
                if d < bestGhostDist { bestGhostDist = d; bestGhost = item.handle }
            } else if d < bestDist {
                bestDist = d; bestHandle = item.handle
            }
        }
        if let bestHandle { return bestHandle }
        if let bestGhost { return bestGhost }

        // 2) 对八向框体支持直接拖动四条边本身缩放
        switch payload {
        case .rect(let r), .ellipse(let r), .mosaic(let r), .gaussianBlur(let r), .spotlight(let r):
            let edgeTol = min(5.5, max(3.5, radius * 0.6))
            let cornerGuard = max(radius, 9.0)
            if r.width >= 24, point.x >= r.minX + cornerGuard, point.x <= r.maxX - cornerGuard {
                if abs(point.y - r.minY) <= edgeTol { return .top }
                if abs(point.y - r.maxY) <= edgeTol { return .bottom }
            }
            if r.height >= 24, point.y >= r.minY + cornerGuard, point.y <= r.maxY - cornerGuard {
                if abs(point.x - r.minX) <= edgeTol { return .left }
                if abs(point.x - r.maxX) <= edgeTol { return .right }
            }
        default:
            break
        }
        return nil
    }

    /// 钳制平移偏移，避免把标注整件拖出选区外被裁剪消失（聚光灯在可容纳时严格贴合选区边界，其余标注允许部分贴边但始终留有可抓回区域）
    func clampedTranslationDelta(dx: CGFloat, dy: CGFloat, within limit: CGRect) -> CGPoint {
        guard limit.width >= 8, limit.height >= 8 else { return CGPoint(x: dx, y: dy) }
        let b = bounds
        if case .spotlight = payload {
            let minDx = b.width <= limit.width ? (limit.minX - b.minX) : (limit.minX + min(24.0, b.width * 0.5) - b.maxX)
            let maxDx = b.width <= limit.width ? (limit.maxX - b.maxX) : (limit.maxX - min(24.0, b.width * 0.5) - b.minX)
            let minDy = b.height <= limit.height ? (limit.minY - b.minY) : (limit.minY + min(24.0, b.height * 0.5) - b.maxY)
            let maxDy = b.height <= limit.height ? (limit.maxY - b.maxY) : (limit.maxY - min(24.0, b.height * 0.5) - b.minY)
            let cx = (minDx <= maxDx) ? min(max(dx, minDx), maxDx) : dx
            let cy = (minDy <= maxDy) ? min(max(dy, minDy), maxDy) : dy
            return CGPoint(x: cx, y: cy)
        }
        let keepX = min(24.0, max(8.0, b.width * 0.5))
        let keepY = min(24.0, max(8.0, b.height * 0.5))
        let minDx = (limit.minX + keepX) - b.maxX
        let maxDx = (limit.maxX - keepX) - b.minX
        let minDy = (limit.minY + keepY) - b.maxY
        let maxDy = (limit.maxY - keepY) - b.minY
        let cx = (minDx <= maxDx) ? min(max(dx, minDx), maxDx) : dx
        let cy = (minDy <= maxDy) ? min(max(dy, minDy), maxDy) : dy
        return CGPoint(x: cx, y: cy)
    }

    /// 缩放控制柄拖拽期间展示的紧凑实时尺寸/字号/角度读数
    func resizeReadoutText(for handle: AnnotationHandle) -> String? {
        switch payload {
        case .rect(let r), .ellipse(let r), .mosaic(let r), .gaussianBlur(let r), .spotlight(let r):
            return "\(Int(r.width.rounded())) × \(Int(r.height.rounded()))"
        case .text(let origin, _, let size, let tail):
            if handle == .textTail, let tail {
                let box = CGRect(origin: origin, size: CGSize(width: max(20, size.width), height: max(20, size.height)))
                let len = Int(hypot(tail.x - box.midX, tail.y - box.midY).rounded())
                return "\(len) px"
            }
            return "\(Int(style.fontSize.rounded())) pt"
        case .step(let center, let tail, _):
            if handle == .stepTail, let tail {
                let len = Int(hypot(tail.x - center.x, tail.y - center.y).rounded())
                return "\(len) px"
            }
            return "\(Int((style.stepBadgeRadius * 2.0).rounded())) px"
        case .arrow(let a, let b, let anchors), .line(let a, let b, let anchors):
            if anchors.isEmpty, handle == .startPoint || handle == .endPoint {
                let dx = b.x - a.x, dy = b.y - a.y
                let len = Int(hypot(dx, dy).rounded())
                var deg = Int((atan2(-dy, dx) * 180.0 / .pi).rounded())
                if deg < 0 { deg += 360 }
                return "\(len) px · \(deg)°"
            }
            let len = Int(AnnotationCurve.arcLength(of: AnnotationCurve.polyline(from: a, to: b, anchors: anchors)).rounded())
            return "\(len) px"
        case .pen, .highlighter:
            guard let r = handleBox else { return nil }
            return "\(Int(r.width.rounded())) × \(Int(r.height.rounded()))"
        }
    }

    /// 根据控制柄拖拽目标点计算新的完整标注（含文字平滑缩放、步骤徽章半径缩放、笔迹等比/自由缩放与边柄自然翻转）
    static func resizedAnnotation(
        from initial: Annotation,
        handle: AnnotationHandle,
        to target: CGPoint,
        shift: Bool = false,
        minBoxSize: CGFloat = 6.0,
        measureText: ((String, CGFloat, Bool) -> CGSize)? = nil
    ) -> Annotation {
        var out = initial
        if case .text(let origin, let content, let measuredSize, let tail) = initial.payload {
            let initBox = CGRect(
                origin: origin,
                size: CGSize(width: max(20, measuredSize.width), height: max(20, measuredSize.height))
            )
            if handle == .textTail {
                let snapped = shift ? Geometry.angleSnappedEnd(from: CGPoint(x: initBox.midX, y: initBox.midY), to: target) : target
                out.payload = .text(origin: origin, content: content, measuredSize: measuredSize, tail: snapped)
                return out
            }
            let anchor: CGPoint
            let sxSign: CGFloat
            let sySign: CGFloat
            switch handle {
            case .topLeft:
                anchor = CGPoint(x: initBox.maxX, y: initBox.maxY); sxSign = -1; sySign = -1
            case .topRight:
                anchor = CGPoint(x: initBox.minX, y: initBox.maxY); sxSign = 1; sySign = -1
            case .bottomLeft:
                anchor = CGPoint(x: initBox.maxX, y: initBox.minY); sxSign = -1; sySign = 1
            case .bottomRight:
                anchor = CGPoint(x: initBox.minX, y: initBox.minY); sxSign = 1; sySign = 1
            default:
                return initial
            }
            // 按水平/垂直归一化伸缩的均值计算字号：横拉与竖拉响应均衡且连续无跳变，对角线精确 1:1
            let u = ((target.x - anchor.x) * sxSign) / initBox.width
            let v = ((target.y - anchor.y) * sySign) / initBox.height
            let rawScale = max(0.15, (u + v) * 0.5)
            let nextFont = min(96.0, max(10.0, (initial.style.fontSize * rawScale * 2.0).rounded() / 2.0))
            let ratio = nextFont / max(1.0, initial.style.fontSize)
            let nextSize = measureText?(content, nextFont, initial.style.textCapsule)
                ?? CGSize(width: max(20, initBox.width * ratio), height: max(20, initBox.height * ratio))
            let newX = (handle == .topLeft || handle == .bottomLeft) ? (anchor.x - nextSize.width) : anchor.x
            let newY = (handle == .topLeft || handle == .topRight) ? (anchor.y - nextSize.height) : anchor.y
            out.style.fontSize = nextFont
            out.payload = .text(origin: CGPoint(x: newX, y: newY), content: content, measuredSize: nextSize, tail: tail)
            return out
        }
        if case .step(let center, _, _) = initial.payload, handle == .stepRadius {
            let dist = hypot(target.x - center.x, target.y - center.y)
            let rawLineW = ((dist - 9.0) / 1.4).rounded()
            out.style.lineWidth = min(18.0, max(1.0, rawLineW))
            return out
        }
        out.payload = resizedPayload(from: initial.payload, handle: handle, to: target, shift: shift, minBoxSize: minBoxSize)
        return out
    }

    /// 构造拖拽绘制期的草稿标注（供截图覆盖层、贴图画布与拼图内嵌编辑器统一共用）
    static func makeDraft(
        tool: ToolKind,
        from a: CGPoint,
        to b: CGPoint,
        shift: Bool,
        style: AnnotationStyle,
        limit: CGRect,
        nextStepNumber: Int,
        existingStepNumber: Int? = nil,
        calloutThreshold: CGFloat = 10.0
    ) -> Annotation {
        let boxEnd = shift ? Geometry.squareConstrainedEnd(from: a, to: b) : b
        let lineEnd = shift ? Geometry.angleSnappedEnd(from: a, to: b) : b
        let payload: AnnotationPayload
        switch tool {
        case .rect:         payload = .rect(Geometry.normalizedRect(from: a, to: boxEnd))
        case .ellipse:      payload = .ellipse(Geometry.normalizedRect(from: a, to: boxEnd))
        case .mosaic:       payload = .mosaic(Geometry.normalizedRect(from: a, to: b))
        case .gaussianBlur: payload = .gaussianBlur(Geometry.normalizedRect(from: a, to: b))
        case .spotlight:    payload = .spotlight(Geometry.normalizedRect(from: a, to: boxEnd))
        case .arrow:        payload = .arrow(from: a, to: lineEnd)
        case .line:         payload = .line(from: a, to: lineEnd)
        case .pen:          payload = .pen(points: [a, b])
        case .highlighter:  payload = .highlighter(points: [a, lineEnd])
        case .step:
            let num = existingStepNumber ?? nextStepNumber
            let tail = hypot(lineEnd.x - a.x, lineEnd.y - a.y) >= (style.stepBadgeRadius + 6.0) ? lineEnd : nil
            payload = .step(center: a, tail: tail, number: num)
        case .text:
            if hypot(lineEnd.x - a.x, lineEnd.y - a.y) >= calloutThreshold {
                let sz = CGSize(width: 96, height: max(26, ceil(style.fontSize * (style.textCapsule ? 1.55 : 1.35))))
                let origin = AnnotationCurve.calloutBoxOrigin(target: a, dragEnd: lineEnd, boxSize: sz, within: limit)
                payload = .text(origin: origin, content: "", measuredSize: sz, tail: a)
            } else {
                payload = .text(origin: a, content: "", measuredSize: .zero, tail: nil)
            }
        case .eraser:
            payload = .text(origin: a, content: "", measuredSize: .zero, tail: nil)
        }
        return Annotation(payload: payload, style: style)
    }

    /// 画笔与荧光笔接着画到 `point`，间隔不足 2 点时保持原样。不是笔迹时返回 nil，由调用方重建草稿。
    func extendingStroke(from start: CGPoint, to point: CGPoint, shift: Bool) -> Annotation? {
        var points: [CGPoint], out = self
        let isPen: Bool
        switch payload {
        case .pen(let existing): (points, isPen) = (existing, true)
        case .highlighter(let existing): (points, isPen) = (existing, false)
        default: return nil
        }
        if shift, !isPen {
            points = [start, Geometry.angleSnappedEnd(from: start, to: point)]
        } else if let last = points.last, hypot(point.x - last.x, point.y - last.y) >= 2.0 {
            points.append(point)
        }
        out.payload = isPen ? .pen(points: points) : .highlighter(points: points)
        return out
    }

    /// 拖动整件标注。按住 Shift 只沿位移较大的方向移动，`limit` 内始终留有可抓回的部分。
    func moved(from start: CGPoint, to point: CGPoint, shift: Bool, within limit: CGRect?) -> Annotation {
        var dx = point.x - start.x, dy = point.y - start.y
        if shift { if abs(dy) > abs(dx) { dx = 0 } else { dy = 0 } }
        let delta = limit.map { clampedTranslationDelta(dx: dx, dy: dy, within: $0) } ?? CGPoint(x: dx, y: dy)
        var out = self
        out.translate(dx: delta.x, dy: delta.y)
        return out
    }

    /// 移除文字标注的引导线指针（双击指针端点时退回普通文字标注）
    func removingTextTail() -> Annotation? {
        guard case .text(let o, let c, let sz, let tail) = payload, tail != nil else { return nil }
        var out = self
        out.payload = .text(origin: o, content: c, measuredSize: sz, tail: nil)
        return out
    }

    /// 删除直线或箭头上的指定曲线锚点（双击锚点时还原为更简洁路径或直线）
    func removingCurveAnchor(at anchorIndex: Int) -> Annotation? {
        var out = self
        switch payload {
        case .arrow(let a, let b, var anchors) where anchors.indices.contains(anchorIndex):
            anchors.remove(at: anchorIndex)
            out.payload = .arrow(from: a, to: b, anchors: anchors)
            return out
        case .line(let a, let b, var anchors) where anchors.indices.contains(anchorIndex):
            anchors.remove(at: anchorIndex)
            out.payload = .line(from: a, to: b, anchors: anchors)
            return out
        default:
            return nil
        }
    }

    /// 根据控制柄拖拽目标点计算新的标注载荷（纯函数，支持八向框体翻转、曲线锚点插删与拖拽、笔迹按原比例缩放与 `⇧` 约束）
    static func resizedPayload(
        from initial: AnnotationPayload,
        handle: AnnotationHandle,
        to target: CGPoint,
        shift: Bool = false,
        minBoxSize: CGFloat = 6.0
    ) -> AnnotationPayload {
        switch initial {
        case .rect(let r):
            return .rect(resizeBox(r, handle: handle, to: target, shift: shift, minSize: minBoxSize))
        case .ellipse(let r):
            return .ellipse(resizeBox(r, handle: handle, to: target, shift: shift, minSize: minBoxSize))
        case .mosaic(let r):
            return .mosaic(resizeBox(r, handle: handle, to: target, shift: shift, minSize: minBoxSize))
        case .gaussianBlur(let r):
            return .gaussianBlur(resizeBox(r, handle: handle, to: target, shift: shift, minSize: minBoxSize))
        case .spotlight(let r):
            return .spotlight(resizeBox(r, handle: handle, to: target, shift: shift, minSize: minBoxSize))
        case .arrow(let a, let b, let anchors):
            let updated = editCurve(from: a, to: b, anchors: anchors, handle: handle, to: target, shift: shift)
            return .arrow(from: updated.from, to: updated.to, anchors: updated.anchors)
        case .line(let a, let b, let anchors):
            let updated = editCurve(from: a, to: b, anchors: anchors, handle: handle, to: target, shift: shift)
            return .line(from: updated.from, to: updated.to, anchors: updated.anchors)
        case .step(let center, let tail, let num):
            guard handle == .stepTail, tail != nil else { return initial }
            let p = shift ? Geometry.angleSnappedEnd(from: center, to: target) : target
            return .step(center: center, tail: p, number: num)
        case .pen(let pts):
            return .pen(points: scalePolyline(pts, handle: handle, to: target, keepAspect: shift, minSize: max(8.0, minBoxSize)))
        case .highlighter(let pts):
            return .highlighter(points: scalePolyline(pts, handle: handle, to: target, keepAspect: shift, minSize: max(8.0, minBoxSize)))
        case .text:
            return initial
        }
    }

    private static func editCurve(
        from a: CGPoint,
        to b: CGPoint,
        anchors: [CGPoint],
        handle: AnnotationHandle,
        to target: CGPoint,
        shift: Bool
    ) -> (from: CGPoint, to: CGPoint, anchors: [CGPoint]) {
        var nextAnchors = anchors
        switch handle {
        case .startPoint:
            let ref = anchors.first ?? b
            return (shift ? Geometry.angleSnappedEnd(from: ref, to: target) : target, b, nextAnchors)
        case .endPoint:
            let ref = anchors.last ?? a
            return (a, shift ? Geometry.angleSnappedEnd(from: ref, to: target) : target, nextAnchors)
        case .curveAnchor(let idx) where nextAnchors.indices.contains(idx):
            nextAnchors[idx] = target
            return (a, b, nextAnchors)
        case .curveInsert(let segIdx) where nextAnchors.count < AnnotationCurve.maxAnchors:
            let pos = min(max(0, segIdx), nextAnchors.count)
            nextAnchors.insert(target, at: pos)
            return (a, b, nextAnchors)
        default:
            return (a, b, nextAnchors)
        }
    }

    private static func scalePolyline(
        _ pts: [CGPoint],
        handle: AnnotationHandle,
        to target: CGPoint,
        keepAspect: Bool,
        minSize: CGFloat
    ) -> [CGPoint] {
        guard let first = pts.first, pts.count >= 2 else { return pts }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in pts {
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        let origW = max(1.0, maxX - minX)
        let origH = max(1.0, maxY - minY)
        let orig = CGRect(x: minX, y: minY, width: origW, height: origH)
        let anchor = cornerAnchor(of: orig, for: handle)
        let adjustedTarget: CGPoint
        if keepAspect {
            let dx = target.x - anchor.x
            let dy = target.y - anchor.y
            let scale = max(abs(dx) / origW, abs(dy) / origH)
            adjustedTarget = CGPoint(
                x: anchor.x + (dx >= 0 ? 1 : -1) * origW * scale,
                y: anchor.y + (dy >= 0 ? 1 : -1) * origH * scale
            )
        } else {
            adjustedTarget = target
        }
        let next = resizeBox(orig, handle: handle, to: adjustedTarget, shift: false, minSize: minSize)
        let flipX = (handle == .topLeft || handle == .bottomLeft) ? (adjustedTarget.x > anchor.x) : (adjustedTarget.x < anchor.x)
        let flipY = (handle == .topLeft || handle == .topRight) ? (adjustedTarget.y > anchor.y) : (adjustedTarget.y < anchor.y)
        let sx = next.width / origW
        let sy = next.height / origH
        return pts.map { pt in
            let nx = flipX ? (next.maxX - (pt.x - orig.minX) * sx) : (next.minX + (pt.x - orig.minX) * sx)
            let ny = flipY ? (next.maxY - (pt.y - orig.minY) * sy) : (next.minY + (pt.y - orig.minY) * sy)
            return CGPoint(x: nx, y: ny)
        }
    }

    private static func cornerAnchor(of rect: CGRect, for handle: AnnotationHandle) -> CGPoint {
        switch handle {
        case .topLeft:     return CGPoint(x: rect.maxX, y: rect.maxY)
        case .topRight:    return CGPoint(x: rect.minX, y: rect.maxY)
        case .bottomLeft:  return CGPoint(x: rect.maxX, y: rect.minY)
        default:           return CGPoint(x: rect.minX, y: rect.minY)
        }
    }

    private static func resizeBox(
        _ rect: CGRect,
        handle: AnnotationHandle,
        to target: CGPoint,
        shift: Bool,
        minSize: CGFloat
    ) -> CGRect {
        switch handle {
        case .top:
            let anchor = rect.maxY
            if target.y <= anchor - minSize {
                return CGRect(x: rect.minX, y: target.y, width: rect.width, height: anchor - target.y)
            } else if target.y >= anchor + minSize {
                return CGRect(x: rect.minX, y: anchor, width: rect.width, height: target.y - anchor)
            }
            return CGRect(x: rect.minX, y: anchor - minSize, width: rect.width, height: minSize)
        case .bottom:
            let anchor = rect.minY
            if target.y >= anchor + minSize {
                return CGRect(x: rect.minX, y: anchor, width: rect.width, height: target.y - anchor)
            } else if target.y <= anchor - minSize {
                return CGRect(x: rect.minX, y: target.y, width: rect.width, height: anchor - target.y)
            }
            return CGRect(x: rect.minX, y: anchor, width: rect.width, height: minSize)
        case .left:
            let anchor = rect.maxX
            if target.x <= anchor - minSize {
                return CGRect(x: target.x, y: rect.minY, width: anchor - target.x, height: rect.height)
            } else if target.x >= anchor + minSize {
                return CGRect(x: anchor, y: rect.minY, width: target.x - anchor, height: rect.height)
            }
            return CGRect(x: anchor - minSize, y: rect.minY, width: minSize, height: rect.height)
        case .right:
            let anchor = rect.minX
            if target.x >= anchor + minSize {
                return CGRect(x: anchor, y: rect.minY, width: target.x - anchor, height: rect.height)
            } else if target.x <= anchor - minSize {
                return CGRect(x: target.x, y: rect.minY, width: anchor - target.x, height: rect.height)
            }
            return CGRect(x: anchor, y: rect.minY, width: minSize, height: rect.height)
        case .topLeft, .topRight, .bottomLeft, .bottomRight:
            let anchor = cornerAnchor(of: rect, for: handle)
            let end = shift ? Geometry.squareConstrainedEnd(from: anchor, to: target) : target
            var out = Geometry.normalizedRect(from: anchor, to: end)
            if out.width < minSize {
                out.size.width = minSize
                if target.x < anchor.x { out.origin.x = anchor.x - minSize }
            }
            if out.height < minSize {
                out.size.height = minSize
                if target.y < anchor.y { out.origin.y = anchor.y - minSize }
            }
            return out
        default:
            return rect
        }
    }
}
