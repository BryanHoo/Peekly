import CoreGraphics
import Foundation
import MSnipCore

/// 自动吸附取舍规则：慢慢移到相邻元素时旧结果不能把高亮拉回去、缓存不能用祖先框或部分重叠框抢走已确认目标、缓存满了也要收新框
func testAutoSnapPolicy() {
    // 布局：面板 P 里并排两个按钮 A、B；窗口 W 包住一切
    let window = CGRect(x: 0, y: 0, width: 800, height: 600)
    let panel = CGRect(x: 100, y: 100, width: 400, height: 120)
    let a = CGRect(x: 120, y: 130, width: 100, height: 40)
    let b = CGRect(x: 230, y: 130, width: 100, height: 40)
    let inA = CGPoint(x: 219, y: 150), inB = CGPoint(x: 236, y: 150) // 相距 17pt：慢速移动常见的跨度，旧逻辑（移开 18pt 以上才丢弃）会把 A 的旧结果套回来

    // 1) 快表：光标还在当前目标里时，祖先框、部分重叠框都不能替换；更具体的子框可以；离开目标或还没目标时总能替换
    check(!AutoSnapPolicy.fastCacheMayReplace(current: b, fastInnermost: panel, point: inB), "光标仍在 B 里时，缓存里的祖先面板不能把高亮抢到外层")
    let overlapping = CGRect(x: 200, y: 125, width: 60, height: 50)
    check(!AutoSnapPolicy.fastCacheMayReplace(current: b, fastInnermost: overlapping, point: inB), "与当前目标部分重叠的旧缓存框不能替换当前目标")
    check(!AutoSnapPolicy.fastCacheMayReplace(current: b, fastInnermost: b, point: inB), "同一个框无需替换")
    check(AutoSnapPolicy.fastCacheMayReplace(current: window, fastInnermost: b, point: inB), "当前只框住窗口时，缓存里窗口内的卡片应立即接管（最大化窗口场景）")
    check(AutoSnapPolicy.fastCacheMayReplace(current: a, fastInnermost: panel, point: inB), "光标离开当前目标后应立即更新")
    check(AutoSnapPolicy.fastCacheMayReplace(current: nil, fastInnermost: nil, point: inB), "还没有目标时应立即显示")

    // 2) 后台结果：在 A 里发出的查询，回来时光标已慢慢移进 B（只移了 21pt）——结果作废，不能把高亮拉回 A
    check(!AutoSnapPolicy.refinedResultMayApply(target: a, queryPoint: inA, livePoint: inB, current: b),
          "光标已移进 B 时，A 处的旧查询结果不能把高亮拉回 A")
    check(!AutoSnapPolicy.refinedResultMayApply(target: a, queryPoint: inA, livePoint: CGPoint(x: 222, y: 150), current: panel),
          "哪怕只移开几点、已不在 A 里，A 的旧结果也要作废")
    check(AutoSnapPolicy.refinedResultMayApply(target: b, queryPoint: inB, livePoint: inB, current: panel), "光标没动时，新结果应正常落位")
    check(AutoSnapPolicy.refinedResultMayApply(target: panel, queryPoint: inB, livePoint: inB, current: b),
          "光标所在点的最新结果是权威的，即便比当前目标更大也要落位")
    check(!AutoSnapPolicy.refinedResultMayApply(target: panel, queryPoint: CGPoint(x: 236, y: 140), livePoint: inB, current: b),
          "旧查询点的结果比当前更具体的目标更大时，不倒退，等新位置的结果")
    check(AutoSnapPolicy.refinedResultMayApply(target: b, queryPoint: CGPoint(x: 240, y: 150), livePoint: inB, current: panel),
          "移动后结果仍覆盖光标且更具体时应落位")
    check(!AutoSnapPolicy.refinedResultMayApply(target: a, queryPoint: inA, livePoint: nil, current: nil), "光标离开这块屏幕后丢弃后台结果")
    check(!AutoSnapPolicy.refinedResultMayApply(target: overlapping, queryPoint: inA, livePoint: inB, current: b),
          "旧位置上仅有部分重叠的框不能覆盖当前按钮")
    check(!AutoSnapPolicy.refinedResultMayApply(target: a, queryPoint: inA, livePoint: CGPoint(x: 220.5, y: 150), current: b),
          "刚离开按钮半个逻辑点也应丢弃它的旧结果")

    // 3) 缓存：在 B 处确认后，包含该点却没被确认的旧框被清掉；不含该点的保留；已有的移到末尾；满了淘汰最早的
    let stale = SnapCacheEntry(rect: overlapping, isLeaf: false)
    let keepA = SnapCacheEntry(rect: a, isLeaf: true)
    let pool = [stale, keepA, SnapCacheEntry(rect: panel, isLeaf: false)]
    let merged = AutoSnapPolicy.mergeVerifiedCache(pool, confirmed: [SnapCacheEntry(rect: b, isLeaf: true), SnapCacheEntry(rect: panel, isLeaf: false)], at: inB)
    check(!merged.contains(stale), "包含探测点却没被确认的旧框应被清掉")
    check(merged.contains(keepA), "不包含探测点的缓存框应保留")
    check(merged.map(\.rect) == [a, b, panel], "确认过的框去重后移到末尾（最近使用）")
    check(AutoSnapPolicy.mergeVerifiedCache(pool, confirmed: [], at: nil) == pool, "不下结论（贴边）时不删除任何缓存")

    var full: [SnapCacheEntry] = (0..<120).map { SnapCacheEntry(rect: CGRect(x: CGFloat($0) * 5, y: 500, width: 4, height: 4), isLeaf: true) }
    full = AutoSnapPolicy.mergeVerifiedCache(full, confirmed: [SnapCacheEntry(rect: b, isLeaf: true)], at: nil)
    check(full.count == 120 && full.last?.rect == b && full.first?.rect.minX == 5, "缓存满了应淘汰最早的一条并收下新框，而不是再也不收")

    // 用单调时间回放悬停轨迹，直接记录用户会看到的框。点下确认走独立路径，不受悬停确认期影响。
    var dwell = AutoSnapHoverDwell()
    var visible: [CGRect] = []
    func probe(_ target: CGRect, at point: CGPoint, ms: Int) {
        dwell.moved(to: point, current: visible.last)
        if dwell.remainingDelay(for: target, current: visible.last, point: point, now: Double(ms) / 1_000) == 0,
           visible.last != target { visible.append(target) }
    }
    let blank = CGPoint(x: 180, y: 190), gap = CGPoint(x: 223, y: 150)
    probe(panel, at: blank, ms: 0)
    let middleA = CGPoint(x: a.midX, y: a.midY)
    probe(a, at: middleA, ms: 5)
    probe(panel, at: blank, ms: 17)
    check(visible == [panel] && !dwell.isPending, "从面板短暂划过按钮再划走时不闪出按钮框")
    dwell.noteCacheHit(a, current: panel, point: middleA, now: 0.030)
    probe(a, at: middleA, ms: 55)
    check(visible == [panel, a], "缓存可以预先计时，精查命中同一按钮后直接切换")
    dwell.noteCacheHit(panel, current: a, point: middleA, now: 0.060)
    check(!dwell.isPending, "仍在按钮内部，快表面板框不参与切换")
    probe(panel, at: gap, ms: 70)
    dwell.moved(to: inA, current: a)
    check(!dwell.isPending, "从缝隙移回按钮立即撤掉待确认的外框")
    probe(panel, at: gap, ms: 90)
    probe(b, at: inB, ms: 100)
    probe(b, at: CGPoint(x: 245, y: 150), ms: 126)
    check(visible == [panel, a, b], "穿过缝隙到相邻按钮时只切一次，移动中也能切换")
    probe(panel, at: blank, ms: 150)
    probe(panel, at: blank, ms: 190)
    check(visible.last == b && dwell.isPending, "短暂的外层结果不能抢走已确认按钮")
    probe(panel, at: blank, ms: 201)
    check(visible == [panel, a, b, panel], "真正停在空白处后能回到整个面板")
    let rimB = CGPoint(x: b.minX + 1, y: b.midY)
    probe(b, at: rimB, ms: 300)
    probe(b, at: rimB, ms: 330)
    check(visible.last == panel, "擦过目标边缘比直入中心多给一点确认时间")
    probe(b, at: rimB, ms: 351)
    check(visible.last == b, "瞄准边缘并停住同样能选中")

    let button = CGRect(x: 12, y: 53, width: 75, height: 33)
    let buttonAtRim = CGRect(x: 12, y: 54, width: 82, height: 31)
    let rimHit = AutoSnapHierarchy([buttonAtRim, window])
    let stillInside = CGPoint(x: 85, y: 69)
    check(rimHit.stabilizingBoundary(keeping: button, at: stillInside).rects == [button, window],
          "同一个按钮的圆角附近即使射线差几列像素，已确认边框也应稳定，宿主仍可滚轮切换")
    check(rimHit.stabilizingBoundary(keeping: button, at: CGPoint(x: 90, y: 69)).preferredRect == buttonAtRim,
          "离开旧框后允许精查纠正边界")
    let distinctTiers = AutoSnapHierarchy([button, window], panel: buttonAtRim)
    check(distinctTiers.stabilizingBoundary(keeping: buttonAtRim, at: stillInside).preferredRect == button,
          "精查明确区分的两个相近层级不能合并")

    // 同一个分组里挪几点，探测有时认出分组、有时只认出整个窗口（系统设置实测）：框不能在两者之间来回换
    let settingsWin = CGRect(x: 288, y: 168, width: 740, height: 626)
    let group = CGRect(x: 540, y: 232, width: 468, height: 320)
    let dot = CGRect(x: 685, y: 300, width: 26, height: 26)
    var trail = AutoSnapStickyTrail()
    func shown(_ h: AutoSnapHierarchy, at p: CGPoint) -> CGRect? { trail.resolve(h, at: p).preferredRect }
    check(shown(AutoSnapHierarchy([settingsWin]), at: CGPoint(x: 640, y: 200)) == settingsWin, "第一个结果直接显示")
    check(shown(AutoSnapHierarchy([group, settingsWin]), at: CGPoint(x: 640, y: 366)) == group, "移进分组后换成更小的分组")
    let flipped = trail.resolve(AutoSnapHierarchy([settingsWin]), at: CGPoint(x: 640, y: 410))
    check(flipped.preferredRect == group && flipped.rects == [group, settingsWin],
          "仍在分组里时，只认出窗口的结果不能把框换成整个窗口，滚轮仍能切到窗口")
    check(shown(AutoSnapHierarchy([dot, group, settingsWin]), at: CGPoint(x: 698, y: 313)) == dot, "移到分组里的色点上换成色点")
    check(shown(AutoSnapHierarchy([settingsWin]), at: CGPoint(x: 760, y: 313)) == group, "离开色点回到分组空白处，退回分组而不是整个窗口")
    let crossing = CGRect(x: 500, y: 400, width: 200, height: 300)
    check(shown(AutoSnapHierarchy([crossing, settingsWin]), at: CGPoint(x: 600, y: 450)) == group, "与当前框交叉的结果不采用")
    check(shown(AutoSnapHierarchy([settingsWin]), at: CGPoint(x: 400, y: 450)) == settingsWin, "离开分组后按新结果显示")
    trail.reset()
    check(shown(AutoSnapHierarchy([group, settingsWin]), at: CGPoint(x: 640, y: 410)) == group, "重置（跨窗口）后直接采用新结果")

    // 窗口 / 控件两个设置分别过滤同一份层级：控件档不能只剩窗口，窗口档也不能被按钮抢走，两个都关时没有目标。
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let scopedHierarchy = AutoSnapHierarchy([screen, settingsWin, group, dot], panel: group, leaves: [dot])
    let both = scopedHierarchy.scoped(to: AutoSnapTargets(windows: true, controls: true),
                                       windowRect: settingsWin, screenRect: screen)
    let controlsOnly = scopedHierarchy.scoped(to: AutoSnapTargets(windows: false, controls: true),
                                              windowRect: settingsWin, screenRect: screen)
    let windowsOnly = scopedHierarchy.scoped(to: AutoSnapTargets(windows: true, controls: false),
                                             windowRect: settingsWin, screenRect: screen)
    let neither = scopedHierarchy.scoped(to: AutoSnapTargets(windows: false, controls: false),
                                         windowRect: settingsWin, screenRect: screen)
    check(both.preferredRect == dot && both.rects == scopedHierarchy.rects, "窗口和控件都开启时沿用完整层级")
    check(controlsOnly.preferredRect == dot && controlsOnly.rects == [dot, group],
          "只识别控件时去掉屏幕与顶层窗口，只留下按钮和面板")
    check(windowsOnly.preferredRect == settingsWin && windowsOnly.rects == [settingsWin, screen],
          "只识别窗口时去掉所有内部控件，默认选中完整窗口")
    check(neither.preferredRect == nil && neither.rects.isEmpty, "窗口和控件都关闭时不产生任何自动吸附目标")

    let dockItem = CGRect(x: 500, y: 850, width: 56, height: 50)
    let dockBar = CGRect(x: 480, y: 845, width: 96, height: 55)
    let dockWithItem = AutoSnapHierarchy([screen, dockBar, dockItem])
    check(dockWithItem.scoped(to: AutoSnapTargets(windows: true, controls: false),
                              windowRect: dockBar, screenRect: screen).preferredRect == dockBar,
          "只识别窗口时程序坞保留底栏但不吸附单个图标")
    check(dockWithItem.scoped(to: AutoSnapTargets(windows: false, controls: true),
                              windowRect: dockBar, screenRect: screen).preferredRect == dockItem,
          "只识别控件时程序坞图标仍可单独吸附")
    let dockBarOnly = AutoSnapHierarchy([screen, dockBar])
    check(dockBarOnly.scoped(to: AutoSnapTargets(windows: false, controls: true),
                             windowRect: dockBar, screenRect: screen).preferredRect == nil,
          "只识别控件时停在窗口或系统栏空白处不应高亮整条栏")

    // 同父并列兄弟项识别：飞书会话列表行（无边框竖排）和横向卡片应命中，单个包装 div 与超大半屏不命中
    let feishuWin = CGSize(width: 1316, height: 679)
    let chatRows = [
        CGRect(x: 180, y: 120, width: 448, height: 62),
        CGRect(x: 180, y: 182, width: 448, height: 62),
        CGRect(x: 180, y: 244, width: 448, height: 62),
    ]
    check(AutoSnapPolicy.siblingItemMask(for: chatRows, windowSize: feishuWin) == [true, true, true],
          "竖排同宽无边框会话列表行应被识别为真实兄弟项")
    check(AutoSnapPolicy.siblingItemMask(for: [CGRect(x: 180, y: 120, width: 448, height: 62)], windowSize: feishuWin) == [false],
          "单个孤立包装容器不能当作兄弟列表项")
    let twoHalves = [
        CGRect(x: 0, y: 0, width: 650, height: 679),
        CGRect(x: 660, y: 0, width: 656, height: 679),
    ]
    check(AutoSnapPolicy.siblingItemMask(for: twoHalves, windowSize: feishuWin) == [false, false],
          "占满窗口两半的大型布局区不能误判为兄弟列表项")
    let cardRow = [
        CGRect(x: 20, y: 100, width: 140, height: 90),
        CGRect(x: 172, y: 100, width: 140, height: 90),
    ]
    check(AutoSnapPolicy.siblingItemMask(for: cardRow, windowSize: feishuWin) == [true, true],
          "横排并列卡片应被识别为真实兄弟项")
    let asymRowSplit = [
        CGRect(x: 634, y: 361, width: 62, height: 57),
        CGRect(x: 696, y: 361, width: 614, height: 57),
    ]
    check(AutoSnapPolicy.siblingItemMask(for: asymRowSplit, windowSize: feishuWin) == [false, false],
          "头像槽与消息体这种宽度悬殊的非对称分栏不能误判为横排卡片")
    let tinyTextPieces = [
        CGRect(x: 244, y: 184, width: 40, height: 22),
        CGRect(x: 580, y: 184, width: 42, height: 22),
    ]
    check(AutoSnapPolicy.siblingItemMask(for: tinyTextPieces, windowSize: feishuWin) == [false, false],
          "行内小文本碎片不能误判为横排兄弟卡片")
}
