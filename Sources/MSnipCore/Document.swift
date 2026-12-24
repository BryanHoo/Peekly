import CoreGraphics
import Foundation

/// 标注编辑文档：维护有序标注列表与 100 步快照撤销/重做栈。
/// 利用 Swift `Array` 与值类型 `Annotation` 的内置写时拷贝（CoW），
/// 快照克隆仅复制未修改元素的引用，无逆操作同步 Bug 且内存占用极小。
public struct AnnotationDocument: Sendable {
    public static let maxHistory = 100

    public private(set) var objects: [Annotation] = []
    private var undoStack: [[Annotation]] = []
    private var redoStack: [[Annotation]] = []
    private var pendingSnapshot: [Annotation]?

    public init() {}

    public var isEmpty: Bool { objects.isEmpty }
    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    /// 计算下一个自增步骤序号（基于当前画布已有的最大序号 + 1，撤销或删除末步后自动复用该序号）
    public func nextStepNumber() -> Int {
        var maxNum = 0
        for item in objects {
            if case .step(_, _, let num) = item.payload, num > maxNum {
                maxNum = num
            }
        }
        return maxNum + 1
    }

    /// 开始一次可撤销事务（如鼠标按下拖拽移动/修改样式前调用）
    public mutating func beginTransaction() {
        pendingSnapshot = objects
    }

    /// 结束事务：`changed` 为真且内容确实变化时压入撤销栈，保证一次拖拽 = 一步撤销
    public mutating func commitTransaction(changed: Bool = true) {
        guard let before = pendingSnapshot else { return }
        pendingSnapshot = nil
        guard changed, before != objects else { return }
        pushUndo(before)
    }

    /// 取消进行中的事务并恢复拖拽前状态（如拖拽中被 Esc / 右键中断）
    public mutating func rollbackTransaction() {
        guard let before = pendingSnapshot else { return }
        pendingSnapshot = nil
        objects = before
    }

    /// 新增单个有效标注并记录一步撤销
    public mutating func append(_ annotation: Annotation) {
        guard !annotation.isTrivial else { return }
        pushUndo(objects)
        objects.append(annotation)
    }

    /// 原地修改指定下标对象（用于连续拖拽中，需外层包裹 `beginTransaction` / `commitTransaction`）
    public mutating func updateWithoutHistory(at index: Int, _ body: (inout Annotation) -> Void) {
        guard objects.indices.contains(index) else { return }
        body(&objects[index])
    }

    /// 供事务内批量替换对象列表使用（如橡皮擦拖拽分割笔迹，由外层 `beginTransaction` / `commitTransaction` 统一记入撤销栈）
    public mutating func replaceObjectsWithoutHistory(_ updated: [Annotation]) {
        objects = updated
    }

    /// 一步修改指定对象并记入历史（如单击色块改色）
    public mutating func modifyWithHistory(at index: Int, _ body: (inout Annotation) -> Void) {
        guard objects.indices.contains(index) else { return }
        let before = objects
        body(&objects[index])
        if before != objects {
            pushUndo(before)
        }
    }

    /// 删除指定下标的单个标注（`Delete` / `Backspace`），一步 `⌘Z` 可恢复
    @discardableResult
    public mutating func remove(at index: Int) -> Annotation? {
        guard objects.indices.contains(index) else { return nil }
        pushUndo(objects)
        return objects.remove(at: index)
    }

    /// 粘贴指定标注的偏移副本并记入撤销栈（步骤序号自动分配下一个自增编号，坐标自动约束在 `clampBounds` 内）
    @discardableResult
    public mutating func pasteClone(
        of source: Annotation,
        offset: CGPoint = CGPoint(x: 16, y: 16),
        within clampBounds: CGRect? = nil
    ) -> Int? {
        guard !source.isTrivial else { return nil }
        var payload = source.payload
        if case .step(let center, let tail, _) = payload {
            payload = .step(center: center, tail: tail, number: nextStepNumber())
        }
        var copy = Annotation(id: UUID(), payload: payload, style: source.style)
        copy.translate(dx: offset.x, dy: offset.y)
        if let limit = clampBounds, limit.width >= 8, limit.height >= 8 {
            let b = copy.bounds
            var fixX: CGFloat = 0, fixY: CGFloat = 0
            if b.maxX > limit.maxX { fixX = limit.maxX - b.maxX }
            if b.minX + fixX < limit.minX { fixX = limit.minX - b.minX }
            if b.maxY > limit.maxY { fixY = limit.maxY - b.maxY }
            if b.minY + fixY < limit.minY { fixY = limit.minY - b.minY }
            if abs(fixX) > 0.01 || abs(fixY) > 0.01 { copy.translate(dx: fixX, dy: fixY) }
        }
        pushUndo(objects)
        objects.append(copy)
        return objects.count - 1
    }

    /// 一键原地克隆指定下标的标注（`⌘D`），返回新副本下标
    @discardableResult
    public mutating func duplicate(
        at index: Int,
        offset: CGPoint = CGPoint(x: 16, y: 16),
        within clampBounds: CGRect? = nil
    ) -> Int? {
        guard objects.indices.contains(index) else { return nil }
        return pasteClone(of: objects[index], offset: offset, within: clampBounds)
    }

    /// 清空全部标注
    public mutating func clearAll() {
        guard !objects.isEmpty else { return }
        pushUndo(objects)
        objects.removeAll()
    }

    /// 调整标注图层叠放顺序（`forward`: true 上移/置顶, false 下移/置底），返回移动后的新下标
    @discardableResult
    public mutating func reorder(at index: Int, forward: Bool, toExtreme: Bool = false) -> Int? {
        guard objects.indices.contains(index) else { return nil }
        let target: Int
        if forward {
            target = toExtreme ? (objects.count - 1) : min(objects.count - 1, index + 1)
        } else {
            target = toExtreme ? 0 : max(0, index - 1)
        }
        guard target != index else { return nil }
        pushUndo(objects)
        let item = objects.remove(at: index)
        objects.insert(item, at: target)
        return target
    }

    /// 批量写入离线识别到的隐私敏感框（合并为单步 Undo 事务，供截图、贴图与拼图编辑器共用）
    public mutating func appendRedactionBoxes(
        _ normBoxes: [CGRect],
        in area: CGRect,
        useBlur: Bool,
        style: AnnotationStyle
    ) {
        guard !normBoxes.isEmpty else { return }
        beginTransaction()
        var next = objects
        for nb in normBoxes {
            let r = CGRect(
                x: area.minX + nb.minX * area.width,
                y: area.minY + (1.0 - nb.maxY) * area.height,
                width: nb.width * area.width,
                height: nb.height * area.height
            ).insetBy(dx: -3, dy: -2).intersection(area)
            if r.width >= 4, r.height >= 4 {
                next.append(Annotation(payload: useBlur ? .gaussianBlur(r) : .mosaic(r), style: style))
            }
        }
        replaceObjectsWithoutHistory(next)
        commitTransaction(changed: true)
    }

    /// 从上层到下层（逆序）查找命中点 `p` 的标注下标
    public func hitIndex(at point: CGPoint, tolerance: CGFloat = 6.0) -> Int? {
        for idx in objects.indices.reversed() where objects[idx].hitTest(point, tolerance: tolerance) {
            return idx
        }
        return nil
    }

    /// 查找可用于选中/移动的标注下标：优先命中当前已选中对象的整个包围盒内部，再从上到下找首个允许直接抓取的标注
    public func hitMoveIndex(
        at point: CGPoint,
        selectedIndex: Int?,
        activeTool: ToolKind?,
        commandHeld: Bool,
        tolerance: CGFloat = 7.0
    ) -> Int? {
        if let sel = selectedIndex, objects.indices.contains(sel),
           objects[sel].canDirectlyGrab(activeTool: activeTool, isSelected: true, commandHeld: commandHeld),
           objects[sel].hitMoveTarget(at: point, isSelected: true, tolerance: tolerance) {
            return sel
        }
        for idx in objects.indices.reversed() {
            let isSel = (idx == selectedIndex)
            guard objects[idx].canDirectlyGrab(activeTool: activeTool, isSelected: isSel, commandHeld: commandHeld) else {
                continue
            }
            if objects[idx].hitMoveTarget(at: point, isSelected: isSel, tolerance: tolerance) {
                return idx
            }
        }
        return nil
    }

    /// 撤销一步，返回是否发生了回退
    @discardableResult
    public mutating func undo() -> Bool {
        guard let previous = undoStack.popLast() else { return false }
        redoStack.append(objects)
        objects = previous
        return true
    }

    /// 重做一步，返回是否发生了前进
    @discardableResult
    public mutating func redo() -> Bool {
        guard let next = redoStack.popLast() else { return false }
        undoStack.append(objects)
        objects = next
        return true
    }

    private mutating func pushUndo(_ snapshot: [Annotation]) {
        undoStack.append(snapshot)
        if undoStack.count > Self.maxHistory {
            undoStack.removeFirst()
        }
        redoStack.removeAll()
    }
}
