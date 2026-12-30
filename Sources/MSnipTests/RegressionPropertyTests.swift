import AppKit
import MSnipCore

func testRegressionProperties() throws {
    try testHistorySequences()
    try testReplacementSequences()
    testSelectionSequences()
    testTranslationRoutingProperties()
    testScrollProperties()

    // 92ae91c、fc95b45：枚举启动来源、所有命令和空命令，确保手动启动不会失去设置入口。
    for origin in [MSnipLaunchOrigin.manual, .background, .loginItem] {
        for visible in [false, true] {
            for cmd in [nil] + MSnipLaunchCommand.allCases.map(Optional.some) {
                let opens = MSnipLaunchOrigin.shouldOpenSettingsOnLaunch(origin: origin, menuBarIconVisible: visible, launchCommand: cmd)
                check(opens == (origin == .manual && !visible && cmd == nil), "异常冷启动 \(origin) \(visible) \(String(describing: cmd))")
            }
        }
    }
    for name in ["full", "screen", "fullscreen", "FULLSCREEN"] {
        for prefix in ["--", "--enter=", "msnip://", "peekly://", "peekly:///"] {
            let cmd = MSnipLaunchCommand.parse(arguments: ["Peekly", prefix + name])
            check(cmd == .fullscreen && cmd?.resolvedForExternalTrigger == .capture, "外部全屏命令必须交互确认 \(prefix + name)")
        }
    }

    // f6ed21b：敏感内容出现在截断边界前后，输出仍必须是单行且不泄露令牌片段。
    for n in [0, 1, 575, 595, 600, 640] {
        for prefix in ["Bearer ", "api_key=", "https://test.invalid/", "password="] {
            let s = DiagnosticLogText.sanitize(String(repeating: "字", count: n) + "\t" + prefix + "fakeSECRET1234\r\nend")
            check(!s.contains("fake") && !s.contains(where: \.isNewline) && s.count <= DiagnosticLogText.maxMessageLength + 1,
                  "日志脱敏与截断 \(n) \(prefix)")
        }
    }

    // 5a86ead：无论何时清理，过期标注都不能通过撤销复活。同一时刻再次清理不改变状态。
    for now in [0.0, 0.5, 1.0, 1.5, 2.0] {
        let marks = (0..<4).map { RecordingLiveAnnotation(kind: .pen([.zero]), isAutoFade: $0 != 0,
                                                          updatedAt: Double($0) / 8, isDraft: $0 == 3) }
        var visible = marks, stack = marks.indices.map { Array(marks.prefix($0)) }
        func prune() {
            _ = RecordingLiveAnnotation.pruneExpiredHistory(annotations: &visible, undoStack: &stack, at: now, fadeDuration: 1)
        }
        prune()
        let kept = marks.filter { $0.isDraft || !$0.isAutoFade || ($0.updatedAt...($0.updatedAt + 1)).contains(now) }
        check(visible == kept && stack.joined().allSatisfy(kept.contains), "撤销栈不能恢复失效标注 \(now)")
        let first = stack
        prune()
        check(visible == kept && stack == first, "重复清理应幂等 \(now)")
    }
}

private func testHistorySequences() throws {
    // 18edefb、c6717f7、92d59c6：以有限队列为参考模型，每次更改上限后从真实磁盘重开。
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let image = EffectRaster(width: 12, height: 16, background: CGColor(gray: 1, alpha: 1)).image()
    let ring = CaptureHistoryRing(directoryURL: dir, maxCount: 3)
    var expected: [CaptureHistoryEntry] = []
    for limit in [3, 1, 4, 2, 0, 2] {
        ring.updateMaxCount(limit)
        expected = Array(expected.prefix(limit))
        for i in 0..<3 {
            let entry = ring.record(cgImage: image, scaleFactor: 2, isCollage: i == 1)
            check((entry == nil) == (limit == 0), "关闭历史期间禁止记录 \(limit)")
            if let entry { expected = Array(([entry] + expected).prefix(limit)) }
        }
        ring.flushPendingWrites()
        let disk = CaptureHistoryRing(directoryURL: dir, maxCount: limit)
        disk.flushPendingWrites()
        let ids = expected.map(\.id)
        check(ring.entries.map(\.id) == ids && disk.entries.map(\.id) == ids, "历史重启后顺序或上限变化 \(limit)")
        check(disk.originalEntries.map(\.id) == expected.filter { !$0.isCollage }.map(\.id), "拼图不能作为下一张拼图的素材")
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("shot-") }
        check(Set(files) == Set(expected.map(\.fileName)), "历史原图与索引必须一一对应 \(limit)")
    }
}

private func testReplacementSequences() throws {
    // c6717f7、92d59c6：即使选中文字一样，位置或 UTF-16 内容变化也要拒绝写回。
    typealias Snapshot = InputReplacementSnapshot
    for word in ["a", "中文", "👩‍💻", "e\u{301}"] {
        let full = word + word
        func snapshot(_ text: String, _ start: Int) throws -> Snapshot {
            try Snapshot.makeFromRange(fullText: text, range: NSRange(location: start, length: word.utf16.count)).get()
        }
        let before = try snapshot(full, 0), moved = try snapshot(full, word.utf16.count), edited = try snapshot(full + "!", 0)
        check(Snapshot.validateUnchanged(before: before, after: before) == nil &&
              Snapshot.validateUnchanged(before: before, after: moved) == .selectionChanged &&
              Snapshot.validateUnchanged(before: before, after: edited) == .contentChanged, "异步回填保护 \(word)")
        for i in [full.utf16.count, Int.max] {
            check(Snapshot.makeFromRange(fullText: full, range: NSRange(location: i, length: 1)) == .failure(.unreadable),
                  "越界选区必须拒绝 \(i)")
        }
    }
    for role in ["AXTextField", "AXGroup", "AXTextArea", "AXWebArea"] {
        for editable in [nil, false, true] {
            check(!Snapshot.isEditableRole(role: role, subrole: "AXSecureTextField", isValueSettable: true, isAXEditable: editable),
                  "可编辑标志不能覆盖密码框保护 \(role)")
        }
    }
    // 只使用隔离剪贴板。写回期间用户再次复制时，绝不覆盖新内容。
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    for writes in 0...3 {
        board.clearContents()
        board.setString("原文", forType: .string)
        let snapshot = TranslationPasteboard(board, owned: false)!
        let version = snapshot.writeTranslation("译文")!
        for i in 0..<writes {
            board.clearContents()
            board.setString("新内容\(i)", forType: .string)
        }
        check(snapshot.restore(ifUnchangedSince: version) == (writes == 0) &&
              board.string(forType: .string) == (writes == 0 ? "原文" : "新内容\(writes - 1)"), "恢复不能覆盖后来复制的内容 \(writes)")
    }
}

private func testSelectionSequences() {
    // 1668e26、a9d2365：穷举三次读取的结果。遇到保护、明确空选区或旧选文之后禁止继续主动复制。
    let readings: [SelectionReading] = [.unavailable, .empty, .blocked, .text("原文")]
    for before in readings {
        for a in readings {
            for b in readings {
                for c in readings {
                    let reads = [a, b, c]
                    for menu in [true, false] {
                        var inspection = SelectionBubbleInspection(before: before, clickCount: 1)
                        var result = SelectionBubbleStep.retry
                        for (i, read) in reads.enumerated() {
                            result = inspection.step(read, differentElement: false, final: i == 2,
                                                     menuCopyAllowed: menu, terminalCopyAvailable: false)
                            if result != .retry { break }
                        }
                        let allowed = menu && (before == .unavailable || before == .empty) && reads.allSatisfy { $0 == .unavailable }
                        check((result == .copyFromMenu) == allowed, "划词越权或漏掉回退 \(before) \(reads) menu=\(menu)")
                    }
                }
            }
        }
    }
    for ticks in 0...32 {
        var copy = AutomaticCopyPolicy()
        copy.mouseDown(clickCount: 1)
        copy.mouseDragged(at: 1)
        copy.mouseUp(at: 2)
        let t = 2 + Double(ticks) / 16
        check(copy.isAutomaticCopy(at: t) == (t < 3), "误复制保护应在一秒边界结束 \(t)")
        copy.modifiersChanged(command: true, isKeyboardCommandKey: true, at: t)
        check(!copy.isAutomaticCopy(at: t), "物理键盘复制必须放行 \(t)")
    }
    // 814bbb4、2a68a67：远程像素画面不可发送裸键，截断的辅助功能树不足以判定普通编辑框。
    for id in ["com.netease.uuremote", "com.microsoft.rdc.macos", "example.unknown"] {
        for role in [nil, "AXImage", "AXGroup", "AXWindow"] {
            check(!SelectionGestureFilter.allowsSyntheticCommandKey(bundleID: id, targetRole: role), "非文字目标禁止合成按键 \(id)")
        }
    }
    for depth in 0...8 {
        let nodes = [AXNodeSnapshot(role: "AXTextArea", identifier: "generic-input")] + Array(repeating: AXNodeSnapshot(role: "AXGroup"), count: depth)
        check(EditorTerminalFocusDetector.classifyFocusChain(nodes, isComplete: false) == .indeterminate &&
              EditorTerminalFocusDetector.classifyFocusChain(nodes + [AXNodeSnapshot(role: "AXGroup", title: "Terminal")]) == .terminal,
              "超时不能把终端误判为编辑器 \(depth)")
    }
}

private func testTranslationRoutingProperties() {
    // 3552935：显式选择不可用服务时不得偷偷改派，默认服务不可用时才允许带原因降级。
    for enabled in 0..<8 {
        var profiles = [TranslationProviderProfile.makePreset(.appleNative), .makePreset(.googleFree), .makePreset(.appleNative)]
        for i in profiles.indices { profiles[i].isEnabled = enabled & (1 << i) != 0 }
        for active in profiles {
            let config = TranslationSettingsConfig(activeProfileID: active.id, profiles: profiles)
            let expected = active.isEnabled ? active : profiles.first(where: \.isEnabled)
            check(config.resolvedActiveProfile == expected, "默认服务降级 \(enabled) \(active.name)")
            for selected in profiles {
                let result = config.resolveDispatch(preferredID: selected.id)
                if selected.isEnabled {
                    check(result == .ready(profile: selected, skippedDefault: nil), "就绪服务未被使用 \(enabled)")
                } else {
                    check(result == .unavailable(profile: selected, reason: .disabled, isExplicit: true), "显式指定服务不能被替换 \(enabled)")
                }
            }
        }
    }
    // 1fb0776：对任意单调排版边界，选中的字号应能放下，且误差不超过一次二分后的区间。
    for i in 0...64 {
        let limit = CGFloat(8 + i)
        let size = TranslationPatchLayout.bestFittingFontSize(minPt: 8, maxPt: 72) { $0 <= limit }
        check(size <= limit && limit - size <= 64.0 / 4096, "译文字号不应截断或额外缩小 \(limit)")
    }
}

private func testScrollProperties() {
    // 6249d73、084b593：方向、轴和反转开关正交，回退与前进始终抵消。
    for axis in [ScrollStitchAxis.horizontal, .vertical] {
        for end in [false, true] {
            for inverted in [false, true] {
                let pilot = ScrollAutoPilot(windowPx: 800, pxPerUnit: 2, axis: axis, towardEnd: end, inverted: inverted)
                for n in 1...12 {
                    let f = pilot.wheelDeltas(units: n), b = pilot.wheelDeltas(units: -n)
                    let expected = Int32(end == inverted ? n : -n)
                    check(f.x == -b.x && f.y == -b.y && (axis == .horizontal ? f == (expected, 0) : f == (0, expected)),
                          "自动滚动轴或方向错误 \(axis) \(end) \(inverted) \(n)")
                }
            }
        }
    }
    // 6e6ec1a、d5d6380、eaa06f2：任意起点折返和重复帧都只扩展新区域，结束后只可导出一次。
    let page = effectArticle(height: 700)
    for step in [37, 64, 105] {
        for reverse in [true, false] {
            let stitcher = BidirectionalScrollStitcher()
            let path = [1, 1, 2, 1, 0, 1, 2, 3, 2]
            for n in path {
                let offset = (reverse ? 3 - n : n) * step
                _ = stitcher.ingest(frame: page.slice(offset, 260).image())
            }
            let expected = page.slice(0, 260 + 3 * step)
            let image = stitcher.finishAndRender()
            check(image.map { EffectRaster($0).matches(expected, columns: 0..<page.width) } == true &&
                  stitcher.finishAndRender() == nil, "双向折返后应逐像素还原整页 step=\(step) reverse=\(reverse)")
        }
    }
}
