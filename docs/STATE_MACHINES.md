# Peekly 状态机索引

按用户操作查找状态的持有者。表中使用 Swift 文件名或类型名，可在 `Sources/MSnip` 和 `Sources/MSnipCore` 搜索。每一行描述一组会改变后续事件处理的状态，最后一列给出修改时要验证的场景。单纯的显示偏好、无后续影响的悬停颜色、局部算法循环未单列。此索引来自静态走查，不能证明所有异步交错都已执行。

## 截图与录屏

[AppController.Capture](../Sources/MSnip/App/AppController.swift) 只持有一个会话。入口在第一次等待之前调用 `beginScreenRead()`。整屏、重复截图和独立窗口直接返回空闲。交互截图把控制权交给选区，选区结束后可交给长截图或录屏。延时截图的计时器独立存在，开始读屏时撤销。

| 状态 | 新读屏 | 手动取词翻译 | 贴图快捷键 |
| --- | --- | --- | --- |
| idle | 允许 | 允许 | 从剪贴板贴图 |
| reading | 拒绝 | 拒绝 | 忽略 |
| overlay | 拒绝 | 拒绝 | 尝试贴当前选区 |
| longShot | 拒绝 | 拒绝 | 尝试贴当前拼接结果 |
| recording | 提示或聚焦剪辑窗 | 允许 | 忽略 |

划词气泡、暂存架和原位替换要求会话空闲，另有各自的菜单、快捷键与权限检查。录屏进入剪辑或保存后仍持有会话，直到完成回调。

[RecordingPhase](../Sources/MSnip/Recording/RecordingSessionSupport.swift) 由 [RegionRecordingSession](../Sources/MSnip/Recording/RegionRecordingSession.swift) 推进。[控制条](../Sources/MSnip/Recording/RecordingControls.swift) 和 [菜单](../Sources/MSnip/App/AppMenuBuilder.swift) 读取阶段。菜单可能延迟重建，处理动作时也要检查当前阶段。

| 阶段 | 事件和去向 | 菜单操作 |
| --- | --- | --- |
| adjusting | 开始 → countdown，首次请求麦克风权限可从倒计时退回此处 | 放弃 |
| countdown(n) | 到时或回车 → recording，微调 → adjusting | 放弃 |
| recording ↔ paused | 空格切换，完成或时长到限 → encoding | 完成并复制、放弃 |
| encoding | 成功 → 复制完成、trimming 或 saving，失败 → finished | 放弃 |
| trimming | 剪辑导出 → 复制完成或 saving，关闭 → finished | 回到剪辑窗口 |
| saving | 另存为取消或保存出错 → trimming，成功 → finished | 仅显示进度，禁止放弃 |
| finished | 停计时、移除监听、释放窗口、交付一次结果 | 无 |

放弃直接进入 finished。录制暂停与绘图模式可以同时存在。跨线程采样时钟由 `RecordingClockBox` 加锁维护，不能从采样线程查询界面。剪辑窗口有自己的导出和取消流程。

## 其余状态与回归场景

### 读屏、选区和长截图

| 持有者 | 状态与事件 | 要验证的边界 |
| --- | --- | --- |
| DelayedCaptureController | 等待 → 到时、立即触发或取消 → 拆除面板与监听 | 到时与 Esc 同时发生 |
| ScreenCapturer、RegionStreamSampler、MicrophoneCapture | 预热或申请 → 启动 → 采样 → 停止，末帧回放另有令牌 | 启动未完成就停止，停止后迟到的错误 |
| RegionDetector、RegionAXPreindexer | 预索引 → 验证 → 缓存，忙时暂存点击和最新悬停 | 移动不能覆盖点击，关闭后停止查询 |
| OverlayAutoSnapState、OverlaySnapAndLayers、AutoSnapPolicy、SnapGlide | 预览 → 细化或手动切层 → 确认，滑动与稳定计时交错 | 旧查询晚到、跨屏切换、点击时矩形仍在移动 |
| OverlaySession、OverlayMenuFocusGuard、OverlayKeyboardAndExport | 接管焦点 → 选区 → 导出或取消 → 恢复焦点 | 外部菜单打开，Esc 和完成同时触发 |
| OverlayView、OverlayInteraction、Document | 拖动操作、工具草稿、文本编辑 → 提交或回滚 → 撤销与重做 | 输入法编辑时快捷键归属，一次拖动一次撤销 |
| OverlayMagnifier、OverlaySelectionExtras、OverlayQRAndWatermarkPanels、ToolbarView | 修饰键或工具开启 → 取色、测量、滑动、输入 → 退出 | 输入框焦点、松键、切换工具后清除临时模式 |
| OverlayInPlaceTranslate | 等待识别 → 流式预览 → 合成 → 对照原图或退出 | 中途切语言、合成晚到、转双栏 |
| LongShotSession、LongShotSelection | 调整 → 锁定 → 采样，已有 Phase 管理采集、导出、结束 | 重新选区后旧拼接器回调，重复导出 |
| LongShotSession | 预览忙时合并刷新，边缘检查可推迟导出 | 末帧未确认时导出、撤销或取消 |
| AutoScroller、LongShotInputGate、ScrollAutoPilot | 探测方向 → 步进 → 等待反馈或恢复 → 停止，指针离开暂停 | 用户手动滚动、权限失效、光标恢复 |
| ScrollContextBand、ScrollBidirectionalStitcher、ScrollViewTracker、ScrollPageCanvas | 收集证据 → 锁定视口 → 追加或等待重叠 → 重定位或撤销 | 反向滚动、重绘、固定侧栏、丢失重叠后恢复 |

### 媒体、贴图、拼图和历史

| 持有者 | 状态与事件 | 要验证的边界 |
| --- | --- | --- |
| RecordingAnnotationViews、RecordingOverlayCompositor | 绘制或输入 → 提交 → 渐隐或常驻，叠层变更请求回放 | 暂停时编辑，结束前最后一次改动 |
| MediaClipEncoder、MP4FramePipeline、SparseGIF | 等待首帧 → 追加或丢帧 → 收尾或取消 | 空录制、音视频时间戳、取消与封装竞争 |
| RecordingTrimWindow、RecordingEditorPlayback | 加载 → 播放或暂停 → 异步定位 → 继续，导出时冻结交互 | 连续拖动只采用最新位置，关闭后导出晚到 |
| RecordingTimelineView、EditorCropOverlayView、MediaClipEditPlan | 拖动前快照 → 预览 → 确认或取消 → 撤销与重做 | 裁切取消、片段边界、格式切换 |
| PinManager、PinWindow、PinHoverAndDragViews | 显示或隐藏、穿透、聚焦、移入工具条、拖动、关闭与恢复 | 穿透时输入路由，拖动结束重新判定悬停 |
| PinAnnotationOverlay、PinResizeAndCropOverlays、ImageTransform | 按下 → 拖动或连续点击，裁切或标注 → 提交或取消 | 移动后误双击、失焦、取消时保留底图 |
| PinWindow、LiveTextImageView | 纯预览 → 停留等待 → 分析 → 可选字 → 清理或复用 | 更换图片、离开、关闭后旧分析返回 |
| CollageStudioController、CollageCanvasViews、CollageQuickLook | 导入或排序 → 渲染中合并刷新 → 预览或检查 | 慢预览覆盖新顺序，关窗清理临时文件 |
| CollageInlineEditor、CollageStudioController | 单图或整图编辑 → 应用或还原 → 临时备份过期 | 原图变化后整图覆盖、撤回与过期 |
| CaptureHistoryRing、HistoryPreviewWindow | 内存可见 → 文件与索引提交或回滚 → 淘汰 | 写入中删除、写失败、预览条目已淘汰 |
| ShelfStoreAndWatcher、ShelfPanelController、ShelfViews | 边缘等待 → 显示或固定 → 自动隐藏 → 延迟释放 | 菜单暂停监听、拖拽、手动隐藏、多屏切换 |
| ClipboardAndSave 内的 loadThumbnail | 查询文件版本 → 合并同尺寸请求 → 缓存或失败冷却 | 解码期间替换同名文件，旧回调不得污染缓存 |
| ClipboardAndSave、TemporaryMedia、MediaClipExporter | 排队 → 写入或失败 → 主线程交付，临时文件保留或清理 | 退出时排空队列、同名目标、剪贴板仍引用文件 |

### 识别、翻译、剪贴板与输入

| 持有者 | 状态与事件 | 要验证的边界 |
| --- | --- | --- |
| AppOCRRouting、VisionWorkerHost、VisionModelPreparation、VisionTextExtractor | 预热或首次准备 → 等待 → 请求 → 返回、重启或关闭 | 取消等待、子进程退出、多个请求共用准备提示 |
| OCRResultController、OCRResultTranslation、CloudOCRService | 本地或云端请求 → 结果编辑 → 翻译，识别与翻译分别计代 | 静默转双栏、换引擎、旧请求晚到、凭据过期 |
| LatexResultController | 识别 → 等待网页就绪或编辑防抖 → 渲染 | 页面加载前连续编辑，关闭时取消 |
| SelectionBubbleController、SelectionAXReader、SelectionBubblePolicy | 按下与拖选 → 探测 → 气泡或隐藏 → 菜单与超时 | 切换应用、空选区、禁用、旧探测返回 |
| AutomaticCopyPolicy | 拖选或双击 → 观察外部复制，按键来源与时序决定放行 | 第三方自动复制不能结束截图，手动复制仍有效 |
| SelectionTextGrabber、TranslationPasteboard、ExternalCopyGuard | 预约 → 直接取词或借用剪贴板 → 还原或放弃 → 迟到复制观察 | 用户同时复制，绝不能覆盖新的剪贴板内容 |
| ReplaceReverseLanguageMemory | 按应用记录原文语种 → 反译续期或失效回退 | 同语种、跨应用、过期和短文本 |
| InputReplacementService、InputReplacementCore | 捕获目标 → 翻译 → 复核目标 → 回填或放弃 | 焦点变更、任务替换、目标文本变化 |
| SmartClipboardProjectionManager、EditorPasteMonitor、ClipboardImagePromise | 持有 → 按焦点投影 → 粘贴探测与回退 → 恢复或失去所有权 | 外部写入、借用嵌套、重复粘贴、编辑器切换 |
| TextTranslateWindow、TextTranslateActions、TextTranslateCards | 输入 → 单引擎或并行翻译 → 流式更新 → 结果、重试或取消 | 单卡重试、切换配置、旧词典结果、关闭自动布局 |
| TranslationService、AppleNativeTranslator、LLMTranslator、SystemDictionaryAndTTS | 选择服务与回退、等待系统翻译、流式分段、朗读所有者交接 | 早到结果、取消后回调、切换朗读卡片 |
| HotKeyManager、InputEventSafety、LongShotInputGate | 注册 → 监听 → 超时恢复、用户停用或降级 | 程序被替换、权限撤回、旧监听迟到事件 |

### 应用、设置和窗口

| 持有者 | 状态与事件 | 要验证的边界 |
| --- | --- | --- |
| AppController、AppMenuBuilder | 延迟启动设置，菜单追踪 → 暂缓重建 → 关闭后补建 | 菜单打开时录屏切阶段，启动即截图 |
| OnDemandWindowSlot、MemoryRelief | 未创建 → 持有 → 待释放 → 再开或释放 | 关窗立即重开，旧回调不能释放新窗口 |
| TranslationSettingsWindow、OCRResultController、TextTranslateWindow、ResultWindowChrome | 固定、失焦宽限、弹窗抑制、待自动关闭 | 点弹窗、切焦点、固定后迟到关闭 |
| SettingsShortcutsTab、HotKeyConflictScanner、HotKeyConflictPopover | 录制全局或画布快捷键 → 冲突探测 → 应用或取消 → 恢复注册 | 录制与探测互斥、超时、取消后恢复 |
| SettingsPersistence、AppConfig、TranslationConfigStore、CredentialStorage | 加载 → 草稿 → 校验 → 写入或保留旧值，偏好可延迟写入 | 切页、失焦、关窗、钥匙串读取失败 |
| TranslationProfileTesting、SettingsOCRAndLatexTab、TranslationSettingsActions | 未测试 → 测试中 → 成功、失败或取消 | 修改服务、密钥或模型后旧结果失效 |
| PermissionGuideWindow、SettingsDockOverlay、DraggableAppCardView | 会话开启 → 定位系统设置 → 拖放与轮询 → 授权或关闭 | 手动关闭、权限变化、重复打开 |
| MSnipOptionPopover、MSnipOptionPopoverViews、InputMethodAwarePanel | 打开 → 输入、选择或排序 → 关闭 → 重新锚定 | 旧关闭动画、同锚点重开、输入法窗口层级恢复 |
| ToastHUD、QuickAccessOverlay、FloatingTooltipHUD | 延迟展示 → 可见 → 悬停或拖动暂停 → 消失 | 新提示替换旧提示，旧计时器晚到 |
| MSnipUITheme、GlassSurfaceBackdrop | 系统外观或辅助显示设置改变 → 重算样式 → 刷新窗口 | 切换减少透明度、浮窗更换宿主 |
| DiagnosticLog | 打开 → 排队追加 → 轮转、清空或刷新 | 轮转后继续写入、退出前排空 |
| UpdateChecker | 合并检查 → 缓存或提示 → 解析下载 → 验证与替换或失败 | 手动与自动检查重叠、忙时推迟、下载回调过期 |

## 验证入口

- `swift build && swift run MSnipTests` 覆盖核心逻辑。按场景定位 `Scroll*Tests`、`EditorClipboardTests`、`InputEventSafetyTests`、`MediaClipEditTests`、`HistoryMediaAndBackdropTests` 等。
- `swift run MSnip --debug-render-settings "$(mktemp -d)"` 在 macOS 图形会话执行离屏检查。录屏菜单见 `auditRecordingMenu`，读屏互斥见 `auditOverlayInput`，保存中取消与退出排空见 `auditQuickSaveDelivery`。检查输出中的失败项，实况文本也依赖系统识别能力。
- 真机复核时从调整选区进入倒计时，打开菜单，开始后暂停、恢复，分别走复制和剪辑。另存为取消应返回剪辑，保存时按 Esc 不得丢失文件。最后再截一次图验证会话已释放。
