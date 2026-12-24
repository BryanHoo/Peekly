import Foundation
import MSnipCore

/// 设置窗的存储边界。离屏交互测试用内存替换这些操作，避免触碰用户的配置和钥匙串。
@MainActor
final class SettingsPersistence {
    var loadTranslation: @MainActor () -> TranslationSettingsConfig
    var loadOCR: @MainActor () -> OCRRecognitionConfig
    var loadLatex: @MainActor () -> LatexRecognitionConfig
    var saveTranslation: @MainActor (TranslationSettingsConfig) -> Bool
    var saveOCR: @MainActor (OCRRecognitionConfig, Bool, OCRRecognitionConfig?) -> Bool
    var saveLatex: @MainActor (LatexRecognitionConfig, Bool, LatexRecognitionConfig?) -> Bool
    var notify: @MainActor () -> Void
    var saveWindowSize: @MainActor (NSSize) -> Void

    init(
        loadTranslation: @escaping @MainActor () -> TranslationSettingsConfig = { TranslationService.shared.settings },
        loadOCR: @escaping @MainActor () -> OCRRecognitionConfig = { OCRRecognitionConfig.load() },
        loadLatex: @escaping @MainActor () -> LatexRecognitionConfig = { LatexRecognitionConfig.load() },
        saveTranslation: @escaping @MainActor (TranslationSettingsConfig) -> Bool = { config in TranslationService.shared.updateSettings { $0 = config } },
        saveOCR: @escaping @MainActor (OCRRecognitionConfig, Bool, OCRRecognitionConfig?) -> Bool = { $0.save(useKeychain: $1, previous: $2) },
        saveLatex: @escaping @MainActor (LatexRecognitionConfig, Bool, LatexRecognitionConfig?) -> Bool = { $0.save(useKeychain: $1, previous: $2) },
        notify: @escaping @MainActor () -> Void = { NotificationCenter.default.post(name: .msnipOCRLatexConfigChanged, object: nil) },
        saveWindowSize: @escaping @MainActor (NSSize) -> Void = { size in
            UserDefaults.standard.set(NSStringFromSize(size), forKey: TranslationSettingsWindow.savedSizeDefaultsKey)
        }
    ) {
        self.loadTranslation = loadTranslation; self.loadOCR = loadOCR; self.loadLatex = loadLatex
        self.saveTranslation = saveTranslation; self.saveOCR = saveOCR; self.saveLatex = saveLatex
        self.notify = notify; self.saveWindowSize = saveWindowSize
    }
}
