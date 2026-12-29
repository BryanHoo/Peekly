import AppKit
import MSnipCore
import ApplicationServices
import CoreGraphics
import Foundation

/// 长截图自动滚轮控制器：
/// 启动时自动将光标移至选区内侧安静边缘（避免点完按钮光标留在选区外导致滚不动，也避开中央内容 Hover 高亮），
/// 以 60Hz 按 `ScrollAutoPilot` 的指令投递像素级滚轮事件：滚一步、等画面停稳、看拼接进度再滚，跟丢时先往回找。
/// 用户接管时把光标留在原处；正常结束时若用户未挪动鼠标则还原位置。
///
/// 事件带 `scrollCount`：Mos 这类滚轮工具据此把它当作触控板事件放行。不带时，开了「反转方向」的 Mos 会把
/// 「向下」翻成向上，还按平滑设置放大约 8 倍（实测往上滚了 134 行）。其他工具若仍把方向翻转，
/// 用第一步实际位移校准，纵横轴分开记忆。
@MainActor
final class AutoScroller {
    var onStateChanged: ((Bool) -> Void)?
    /// 光标移出可滚区域（或停在操作栏上）导致自动滚动暂挂/恢复时回调
    var onPausedByCursorChanged: ((Bool) -> Void)?
    /// 节奏控制器决定结束时调用（在 onStateChanged(false) 之后）
    var onFinished: ((ScrollAutoPilot.End) -> Void)?
    /// 长图当前的总像素长度，由会话按拼接结果缓存，不在定时器里等拼接器的锁
    var progress: () -> Int = { 0 }

    private var timer: Timer?
    private var pilot: ScrollAutoPilot?
    private var savedCursorQuartz: CGPoint?
    private var warpedCursorQuartz: CGPoint?
    private var userMovedCursor = false
    private var initialWarpDone = false
    private var warpSettled = false
    private var warpGraceUntil: Double = 0
    private var pausedDuration: Double = 0
    private var pausedSince: Double?
    private var cursorPausedNotified = false
    var isRunning: Bool { pilot != nil }
    private static var inverted = (vertical: false, horizontal: false)
    private static let syntheticTag: Int64 = 0x4D53_6E70

    static func isSynthetic(_ event: NSEvent) -> Bool {
        event.cgEvent?.getIntegerValueField(.eventSourceUserData) == syntheticTag
    }

    private func setSavedInverted(_ value: Bool, axis: ScrollStitchAxis) {
        if axis == .vertical { Self.inverted.vertical = value }
        else { Self.inverted.horizontal = value }
    }

    private func pilotNow() -> Double {
        let now = ProcessInfo.processInfo.systemUptime
        let activePause = pausedSince.map { max(0, now - $0) } ?? 0
        return now - pausedDuration - activePause
    }

    /// 仅在实际移动光标或发送滚轮时复核，停下来等画面时不轮询权限。
    @discardableResult
    private func sendInput(_ onDenied: () -> Void, _ send: () -> Void) -> Bool {
        guard InputEventAccess.shared.post(send) else {
            stop(restoreCursor: false)
            onDenied()
            return false
        }
        return true
    }

    private static func moveCursor(to point: CGPoint) {
        CGWarpMouseCursorPosition(point)
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    func note(_ signal: ScrollAutoPilot.Signal, movementPx: Int = 0, viewportPx: Int = 0) {
        guard var pilot else { return }
        let wasConfirmed = pilot.invertedConfirmed
        pilot.note(signal, now: pilotNow(), movementPx: movementPx, viewportPx: viewportPx)
        if pilot.shouldYield {
            stop(restoreCursor: false)
            return
        }
        self.pilot = pilot
        if pilot.invertedConfirmed && !wasConfirmed {
            setSavedInverted(pilot.inverted, axis: pilot.axis)
            MSnipLog.info(.capture, "Auto-scroll confirmed inverted wheel direction")
        }
    }

    func start(targetQuartzPoints: [CGPoint], scrollAreaQuartzRect: CGRect,
               excludedQuartzRects: @escaping () -> [CGRect] = { [] },
               windowPx: Int, pxPerUnit: Double,
               axis: ScrollStitchAxis, towardEnd: Bool, onRequireAccessibility: @escaping () -> Void) {
        guard !isRunning, let initialPoint = targetQuartzPoints.first else { return }
        guard InputEventAccess.shared.canPost else {
            onRequireAccessibility()
            return
        }

        // 仅在点击松手后一次性将光标移入目标可滚区域，之后绝不通过 ev.location 拉扯硬件鼠标，确保用户随时可自由移动鼠标
        let now = ProcessInfo.processInfo.systemUptime
        savedCursorQuartz = CGEvent(source: nil)?.location
        warpedCursorQuartz = initialPoint
        userMovedCursor = false
        warpSettled = false
        pausedDuration = 0
        pausedSince = nil
        cursorPausedNotified = false
        if NSEvent.pressedMouseButtons == 0 {
            Self.moveCursor(to: initialPoint)
            initialWarpDone = true
            warpGraceUntil = now + 0.12
        } else {
            initialWarpDone = false
            warpGraceUntil = now + 0.50
        }

        let savedInv = axis == .vertical ? Self.inverted.vertical : Self.inverted.horizontal
        MSnipLog.info(.capture, "Auto-scroll start axis=\(axis.rawValue) towardEnd=\(towardEnd) inverted=\(savedInv)")
        var activeProbeIndex = 0
        pilot = ScrollAutoPilot(windowPx: windowPx, pxPerUnit: pxPerUnit, probeCount: targetQuartzPoints.count,
                                axis: axis, towardEnd: towardEnd, inverted: savedInv)
        onStateChanged?(true)

        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, var pilot = self.pilot else { return }
                let now = ProcessInfo.processInfo.systemUptime
                if !self.initialWarpDone {
                    if self.pausedSince == nil { self.pausedSince = now }
                    if NSEvent.pressedMouseButtons != 0 && now < self.warpGraceUntil { return }
                    guard self.sendInput(onRequireAccessibility, { Self.moveCursor(to: initialPoint) }) else { return }
                    self.initialWarpDone = true
                    self.warpGraceUntil = now + 0.12
                    return
                }
                let cur = CGEvent(source: nil)?.location
                if !self.warpSettled {
                    if let cur, let warped = self.warpedCursorQuartz, hypot(cur.x - warped.x, cur.y - warped.y) <= 16.0 {
                        self.warpSettled = true
                    } else if now < self.warpGraceUntil {
                        if self.pausedSince == nil { self.pausedSince = now }
                        return
                    } else {
                        self.warpSettled = true
                    }
                }
                if !self.userMovedCursor, let cur, let warped = self.warpedCursorQuartz,
                   hypot(cur.x - warped.x, cur.y - warped.y) > 16.0 {
                    self.userMovedCursor = true
                }
                let onOwnUI = cur.map { pt in excludedQuartzRects().contains { $0.contains(pt) } } ?? false
                let insideTarget = cur.map { scrollAreaQuartzRect.insetBy(dx: 2, dy: 2).contains($0) && !onOwnUI } ?? false
                guard insideTarget else {
                    if self.pausedSince == nil { self.pausedSince = now }
                    if !self.cursorPausedNotified, let since = self.pausedSince, now - since >= 0.25 {
                        self.cursorPausedNotified = true
                        self.onPausedByCursorChanged?(true)
                    }
                    return
                }
                if let since = self.pausedSince {
                    self.pausedDuration += max(0, now - since)
                    self.pausedSince = nil
                }
                if self.cursorPausedNotified {
                    self.cursorPausedNotified = false
                    self.onPausedByCursorChanged?(false)
                }

                let wasInverted = pilot.inverted
                let command = pilot.next(now: self.pilotNow(), totalPx: self.progress())
                let probeIdx = min(pilot.probeIndex, targetQuartzPoints.count - 1)
                self.pilot = pilot
                if wasInverted && !pilot.inverted {
                    self.setSavedInverted(false, axis: pilot.axis)
                    MSnipLog.info(.capture, "Auto-scroll reset wheel direction to normal")
                }
                if probeIdx != activeProbeIndex {
                    activeProbeIndex = probeIdx
                    if !self.userMovedCursor {
                        let nextPt = targetQuartzPoints[probeIdx]
                        guard self.sendInput(onRequireAccessibility, { Self.moveCursor(to: nextPt) }) else { return }
                        self.warpedCursorQuartz = nextPt
                    }
                }
                switch command {
                case .scroll(let units):
                    self.sendInput(onRequireAccessibility) { Self.post(pilot.wheelDeltas(units: units)) }
                case .wait: break
                case .finish(let end):
                    if end == .notScrolling { self.setSavedInverted(false, axis: pilot.axis) }
                    self.stop()
                    self.onFinished?(end)
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// 不改写 `ev.location`：macOS 对带坐标的 HID 滚轮事件会强制把硬件光标拉回该坐标；
    /// 保持默认当前光标投递，既能准确滚动目标视图，又完全不干扰用户自由移动鼠标。
    private static func post(_ delta: (x: Int32, y: Int32)) {
        guard let ev = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: delta.x == 0 ? 1 : 2,
            wheel1: delta.y,
            wheel2: delta.x,
            wheel3: 0
        ) else { return }
        ev.setIntegerValueField(.scrollWheelEventScrollCount, value: 1)
        ev.setIntegerValueField(.eventSourceUserData, value: syntheticTag)
        ev.post(tap: .cghidEventTap)
    }

    func stop(restoreCursor: Bool = true) {
        guard isRunning else { return }
        pilot = nil
        timer?.invalidate()
        timer = nil
        // 仅当用户全程未自行挪动鼠标时还原光标到原按钮位置，绝不与用户抢光标
        if restoreCursor, !userMovedCursor, let saved = savedCursorQuartz, let warped = warpedCursorQuartz,
           InputEventAccess.shared.canPost,
           let cur = CGEvent(source: nil)?.location,
           hypot(cur.x - warped.x, cur.y - warped.y) <= 18.0 {
            Self.moveCursor(to: saved)
        }
        savedCursorQuartz = nil
        warpedCursorQuartz = nil
        userMovedCursor = false
        initialWarpDone = false
        warpSettled = false
        warpGraceUntil = 0
        pausedDuration = 0
        pausedSince = nil
        cursorPausedNotified = false
        onStateChanged?(false)
    }
}
