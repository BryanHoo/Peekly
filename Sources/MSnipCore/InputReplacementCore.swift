import Foundation

/// 原地翻译替换的可预期中断与提示原因（纯值类型，零 AppKit 依赖，100% 可单测）
public enum InputReplacementFailure: Error, Equatable, Sendable {
    case missingAccessibility
    case sensitiveApp
    case readOnlyField
    case emptyContent
    case textTooLong(Int)
    case focusChanged
    case controlChanged
    case contentChanged
    case selectionChanged
    case clipboardUnavailable
    case unreadable
    case translationFailed(String)

    public var userMessage: String {
        switch self {
        case .missingAccessibility:
            return L("「翻译并原地替换」需要辅助功能权限")
        case .sensitiveApp:
            return L("出于安全保护，暂不在密码框或敏感应用中替换")
        case .readOnlyField:
            return L("请在可编辑输入框中使用「翻译并原地替换」")
        case .emptyContent:
            return L("当前输入框没有可翻译的文字")
        case .textTooLong(let maxChars):
            return L("单次原地替换最多支持 %@ 字，请缩小选区后重试", maxChars)
        case .focusChanged:
            return L("前台应用已切换，已取消原地替换")
        case .controlChanged:
            return L("输入焦点已离开原输入框，已取消原地替换")
        case .contentChanged:
            return L("输入框原文已变化，已取消原地替换")
        case .selectionChanged:
            return L("文字选区已变化，已取消原地替换")
        case .clipboardUnavailable:
            return L("无法安全还原剪贴板，已取消原地替换")
        case .unreadable:
            return L("未能读取当前输入框内容，可先选中文字再重试")
        case .translationFailed(let detail):
            return L("翻译失败：%@", detail)
        }
    }

    public var logTag: String {
        switch self {
        case .missingAccessibility: return "missingAccessibility"
        case .sensitiveApp:         return "sensitiveApp"
        case .readOnlyField:        return "readOnlyField"
        case .emptyContent:         return "emptyContent"
        case .textTooLong:          return "textTooLong"
        case .focusChanged:         return "focusChanged"
        case .controlChanged:       return "controlChanged"
        case .contentChanged:       return "contentChanged"
        case .selectionChanged:     return "selectionChanged"
        case .clipboardUnavailable: return "clipboardUnavailable"
        case .unreadable:           return "unreadable"
        case .translationFailed:    return "translationFailed"
        }
    }
}

/// 焦点输入框的可替换文本快照（支持标准 UTF-16 选区范围与 Chromium/WebKit 富文本标记双通道）
public struct InputReplacementSnapshot: Equatable, Sendable {
    public static let maxCharacterCount = 12_000

    public enum CaptureKind: String, Equatable, Sendable {
        case axRange
        case axTextMarkers
        case clipboardFallback
    }

    public let fullText: String
    public let sourceText: String
    public let utf16Range: NSRange?
    public let replacesWholeInput: Bool
    public let captureKind: CaptureKind

    public init(
        fullText: String,
        sourceText: String,
        utf16Range: NSRange?,
        replacesWholeInput: Bool,
        captureKind: CaptureKind
    ) {
        self.fullText = fullText
        self.sourceText = sourceText
        self.utf16Range = utf16Range
        self.replacesWholeInput = replacesWholeInput
        self.captureKind = captureKind
    }

    /// 标准原生/AX 范围通道构造与合法性校验（过滤伪装成 `AXValue` 的占位符、越界 UTF-16 坐标与空白输入）
    public static func makeFromRange(
        fullText: String,
        range: NSRange,
        characterCount: Int? = nil,
        placeholder: String? = nil,
        selectedOverride: String? = nil
    ) -> Result<InputReplacementSnapshot, InputReplacementFailure> {
        if characterCount == 0 { return .failure(.emptyContent) }
        let nsFull = fullText as NSString
        let fullLen = nsFull.length
        let coordLen = characterCount ?? fullLen
        guard coordLen >= 0, range.location >= 0, range.length >= 0, range.location != NSNotFound,
              range.location <= coordLen, range.length <= coordLen - range.location else {
            return .failure(.unreadable)
        }

        let replacesWhole = (range.length == 0)
        let extracted: String
        if replacesWhole {
            if let placeholder, !placeholder.isEmpty, fullText == placeholder, characterCount == nil {
                return .failure(.emptyContent)
            }
            extracted = fullText
        } else if let override = selectedOverride, !override.isEmpty {
            extracted = override
        } else if NSMaxRange(range) <= fullLen {
            extracted = nsFull.substring(with: range)
        } else {
            return .failure(.unreadable)
        }

        return validateExtracted(
            fullText: fullText,
            sourceText: extracted,
            utf16Range: range,
            replacesWholeInput: replacesWhole,
            captureKind: .axRange
        )
    }

    /// Chromium / WebKit 富文本（`contenteditable`）`AXTextMarkerRange` 通道构造
    public static func makeFromMarkers(
        documentText: String,
        selectedText: String?,
        placeholder: String? = nil
    ) -> Result<InputReplacementSnapshot, InputReplacementFailure> {
        let sel = selectedText ?? ""
        let hasSelection = !sel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !hasSelection, let placeholder, !placeholder.isEmpty, documentText == placeholder {
            return .failure(.emptyContent)
        }
        let source = hasSelection ? sel : documentText
        return validateExtracted(
            fullText: documentText,
            sourceText: source,
            utf16Range: nil,
            replacesWholeInput: !hasSelection,
            captureKind: .axTextMarkers
        )
    }

    /// 剪贴板兜底通道构造（针对不暴露 AX 文本但确认可编辑的 Electron / 网页富文本编辑器）
    public static func makeFromClipboard(
        text: String,
        replacesWholeInput: Bool
    ) -> Result<InputReplacementSnapshot, InputReplacementFailure> {
        validateExtracted(
            fullText: text,
            sourceText: text,
            utf16Range: nil,
            replacesWholeInput: replacesWholeInput,
            captureKind: .clipboardFallback
        )
    }

    /// 写回前核验输入框文本与选区未在翻译等待期间发生变化，避免用户在异步等待时继续输入导致错位覆盖
    public static func validateUnchanged(
        before: InputReplacementSnapshot,
        after: InputReplacementSnapshot,
        afterSelectAll: Bool = false
    ) -> InputReplacementFailure? {
        if before.captureKind == .clipboardFallback { return nil }
        if !before.fullText.utf16.elementsEqual(after.fullText.utf16) {
            return .contentChanged
        }
        if afterSelectAll {
            guard before.replacesWholeInput, !after.replacesWholeInput,
                  after.sourceText.utf16.elementsEqual(before.fullText.utf16) else { return .selectionChanged }
            return nil
        }
        if let r0 = before.utf16Range, let r1 = after.utf16Range, r0 != r1 {
            return .selectionChanged
        }
        if before.replacesWholeInput != after.replacesWholeInput
            || !before.sourceText.utf16.elementsEqual(after.sourceText.utf16) {
            return .selectionChanged
        }
        return nil
    }

    /// 纯几何/角色可编辑性判定：排除只读网页正文、按钮、标签与密码框，放行原生输入框及浏览器/Electron 富文本编辑区
    public static func isEditableRole(
        role: String,
        subrole: String?,
        isValueSettable: Bool,
        isAXEditable: Bool?
    ) -> Bool {
        if isProtectedRole(role: role, subrole: subrole) { return false }
        switch role {
        case "AXTextField", "AXTextArea", "AXComboBox", "AXSearchField":
            return isValueSettable || (isAXEditable == true)
        case "AXGroup", "AXWebArea", "AXScrollArea":
            return isAXEditable == true
        default:
            return isValueSettable && (isAXEditable == true)
        }
    }

    public static func isProtectedRole(role: String, subrole: String?) -> Bool {
        role == "AXSecureTextField" || subrole == "AXSecureTextField"
    }

    private static func validateExtracted(
        fullText: String,
        sourceText: String,
        utf16Range: NSRange?,
        replacesWholeInput: Bool,
        captureKind: CaptureKind
    ) -> Result<InputReplacementSnapshot, InputReplacementFailure> {
        guard !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(.emptyContent)
        }
        guard sourceText.count <= maxCharacterCount else {
            return .failure(.textTooLong(maxCharacterCount))
        }
        return .success(InputReplacementSnapshot(
            fullText: fullText,
            sourceText: sourceText,
            utf16Range: utf16Range,
            replacesWholeInput: replacesWholeInput,
            captureKind: captureKind
        ))
    }
}
