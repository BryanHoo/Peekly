import Foundation
import Security

/// 敏感凭据存储抽象（支持生产环境系统钥匙串 `Security.framework` 与单测内存隔离实现）
public protocol CredentialStoring: Sendable {
    func readSecret(account: String) -> String?
    /// nil 只代表没有这项凭据，拒绝授权、暂不可用或解码失败必须抛错。
    func checkedSecret(account: String) throws -> String?
    @discardableResult func writeSecret(_ secret: String, account: String) -> Bool
    @discardableResult func deleteSecret(account: String) -> Bool
}

public extension CredentialStoring {
    // 不会发生读取错误的内存实现可继续只提供 readSecret。
    func checkedSecret(account: String) throws -> String? { readSecret(account: account) }
}

/// 空白字段也可能来自被拒绝的读取，仅允许根据上次已加载的非空值判断主动清空。
/// 修改前查旧值，所有更新成功才发布文件，最后删除旧条目。出错时逆序恢复本次变更。
struct CredentialFileWrite {
    private typealias Entry = (account: String, value: String?)
    private let vault: CredentialStoring?
    private let useKeychain: Bool
    private let migratingOut: Bool
    private var updates: [Entry] = []
    private var removals: [String] = []
    private var unknown: [String] = []

    init(vault: CredentialStoring?, useKeychain: Bool, migratingOut: Bool) {
        self.vault = vault
        self.useKeychain = useKeychain
        self.migratingOut = migratingOut
    }

    mutating func prepare(_ secret: inout String, account: String, previous: String?) {
        if !secret.isEmpty && useKeychain {
            updates.append((account, secret))
            secret = ""
        } else if (useKeychain || migratingOut) && (!secret.isEmpty || previous?.isEmpty == false) {
            remove(account)
        } else if migratingOut {
            unknown.append(account)
        }
    }

    mutating func remove(_ account: String) { removals.append(account) }

    func save<T: Encodable>(_ value: T, to url: URL) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            return try commit(encoder.encode(value), to: url)
        } catch {
            MSnipLog.error(.config, "Credential configuration save failed", error: error)
            return false
        }
    }

    private func commit(_ data: Data, to url: URL) throws -> Bool {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        // 在文件可见前设好权限。写入临时文件失败时，钥匙串和现有配置都不变。
        let staging = dir.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: staging) }
        try Self.writePrivate(data, to: staging)
        var undo: [Entry] = []
        var committed = false
        defer {
            if !committed, let vault {
                for old in undo.reversed() {
                    let ok = old.value.map { vault.writeSecret($0, account: old.account) }
                        ?? vault.deleteSecret(account: old.account)
                    if !ok { MSnipLog.error(.config, "Could not roll back credential change") }
                }
            }
        }
        var deleting: [Entry] = []
        if let vault {
            for account in unknown {
                // 上次拒绝了读取，不能在仍有唯一副本时把读取方式切换到本地文件。
                guard try vault.checkedSecret(account: account) == nil else {
                    MSnipLog.warning(.config, "Credential migration stopped: source unavailable at load")
                    return false
                }
            }
            for account in removals {
                if let old = try vault.checkedSecret(account: account) { deleting.append((account, old)) }
            }
            for entry in updates {
                let old = try vault.checkedSecret(account: entry.account)
                guard let value = entry.value, old?.utf8.elementsEqual(value.utf8) != true else { continue }
                guard vault.writeSecret(value, account: entry.account) else {
                    MSnipLog.warning(.config, "Credential store rejected write")
                    return false
                }
                undo.append((entry.account, old))
            }
        } else if !updates.isEmpty || !removals.isEmpty || !unknown.isEmpty { return false }

        let original = !deleting.isEmpty && fm.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
        guard rename(staging.path, url.path) == 0 else { throw POSIXError(.EIO) }
        if let vault {
            for entry in deleting {
                guard vault.deleteSecret(account: entry.account) else {
                    MSnipLog.warning(.config, "Credential store rejected deletion")
                    if let original {
                        try Self.writePrivate(original, to: staging)
                        guard rename(staging.path, url.path) == 0 else { throw POSIXError(.EIO) }
                    } else { try fm.removeItem(at: url) }
                    return false
                }
                undo.append(entry)
            }
        }
        committed = true
        return true
    }

    private static func writePrivate(_ data: Data, to url: URL) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}

/// 基于 macOS 原生 `Security` 框架的钥匙串密钥存储
public struct KeychainCredentialStore: CredentialStoring {
    public let service: String

    public init(service: String = "com.bryanhoo.Peekly.credentials") {
        self.service = service
    }

    public func readSecret(account: String) -> String? { try? checkedSecret(account: account) }

    public func checkedSecret(account: String) throws -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        guard let data = item as? Data, let str = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return str
    }

    @discardableResult
    public func writeSecret(_ secret: String, account: String) -> Bool {
        guard !secret.isEmpty else {
            return deleteSecret(account: account)
        }
        guard let encoded = secret.data(using: .utf8) else { return false }
        let baseQuery: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ]
        let attrsToUpdate: [CFString: Any] = [
            kSecValueData: encoded
        ]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attrsToUpdate as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }
        if updateStatus == errSecItemNotFound {
            var addQuery = baseQuery
            addQuery[kSecValueData] = encoded
            addQuery[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
        }
        return false
    }

    @discardableResult
    public func deleteSecret(account: String) -> Bool {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ]
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

/// 线程安全内存凭据仓（供无界面自动化单测验证密钥脱敏、回填与迁移逻辑，零系统弹窗）
public final class MemoryCredentialStore: CredentialStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    public init() {}

    public func readSecret(account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[account]
    }

    @discardableResult
    public func writeSecret(_ secret: String, account: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if secret.isEmpty {
            storage.removeValue(forKey: account)
        } else {
            storage[account] = secret
        }
        return true
    }

    @discardableResult
    public func deleteSecret(account: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        storage.removeValue(forKey: account)
        return true
    }
}

/// 凭据安全工具集：提供默认钥匙串实例与当前进程代码签名稳定性检测
public enum CredentialVault {
    public static let shared: CredentialStoring = KeychainCredentialStore()

    /// 检测当前运行二进制是否具备非 Ad-hoc 的固定代码签名身份（如 `MSnip Local Signer` 或 `Developer ID`）
    public static func hasStableCodeSignature() -> Bool {
        var codeRef: SecCode?
        guard SecCodeCopySelf([], &codeRef) == errSecSuccess, let code = codeRef else { return false }
        var staticCodeRef: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCodeRef) == errSecSuccess,
              let staticCode = staticCodeRef else { return false }
        var infoRef: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &infoRef) == errSecSuccess,
              let info = infoRef as? [String: Any],
              info[kSecCodeInfoIdentifier as String] != nil else { return false }
        // 非 Ad-hoc 签名（如本机固定证书或 Developer ID）必包含至少一张 X.509 签名证书链
        let certs = info[kSecCodeInfoCertificates as String] as? [Any] ?? []
        return !certs.isEmpty
    }
}
