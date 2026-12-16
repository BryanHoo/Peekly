# macOS 应用层

- [应用入口](../../../Sources/MSnip/main.swift) 启动菜单栏应用，[AppController.swift](../../../Sources/MSnip/App/AppController.swift) 协调菜单、热键和应用会话。
- [Capture](../../../Sources/MSnip/Capture) 负责取景和系统采集，[Overlay](../../../Sources/MSnip/Overlay) 负责选区、标注与长截图交互。[Settings](../../../Sources/MSnip/Settings) 负责设置窗口，[Config](../../../Sources/MSnip/Config) 负责应用配置。
- 修改截图、全局输入或麦克风流程时，从受影响的入口验证权限已授予和被拒绝时的可见结果，以及取消后能否重新进入。屏幕录制和辅助功能的功能范围见 [用户说明](../../../README_ZH.md)。
- 修改菜单、浮窗或设置交互时，沿受影响的菜单、快捷键或设置入口验收，并检查键盘操作和无障碍标签。
