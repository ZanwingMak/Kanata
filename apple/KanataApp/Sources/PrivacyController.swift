import CommonCrypto
import CryptoKit
import KanataCore
import Security
import SwiftUI
#if os(iOS)
import LocalAuthentication
#endif

/// 密码保护随机生成的数据密钥，更换密码无需重写媒体库。
private struct PasswordRecord: Codable, Sendable {
    let numeric: Bool
    let salt: Data
    let wrappedKey: Data
    var biometricAccount: String?
    var failures = 0
    var retryAfter = Date.distantPast

    /// 用独立随机盐和 PBKDF2 派生密钥，派生失败时终止解锁。
    static func derive(_ password: String, salt: Data) throws -> SymmetricKey {
        var bytes = [UInt8](repeating: 0, count: 32)
        let result = salt.withUnsafeBytes { buffer in
            CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2), password, password.utf8.count,
                buffer.bindMemory(to: UInt8.self).baseAddress, salt.count,
                CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &bytes, 32
            )
        }
        guard result == kCCSuccess else { throw PrivacyError.storage }
        return SymmetricKey(data: bytes)
    }

    /// 首次设置或修改密码时生成新盐，加密现有数据密钥。
    static func make(password: String, numeric: Bool, key: Data) throws -> Self {
        let salt = SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) }
        let derived = try derive(password, salt: salt)
        guard let wrapped = try AES.GCM.seal(key, using: derived).combined else { throw PrivacyError.storage }
        return Self(numeric: numeric, salt: salt, wrappedKey: wrapped)
    }

    /// 只有通过认证的密码才能还原原始数据密钥。
    func unlock(_ password: String) throws -> Data {
        let derived = try Self.derive(password, salt: salt)
        do {
            return try AES.GCM.open(AES.GCM.SealedBox(combined: wrappedKey), using: derived)
        } catch {
            throw PrivacyError.wrongPassword
        }
    }
}

enum PrivacyError: LocalizedError {
    case storage, wrongPassword, biometric, wait(Int)

    var errorDescription: String? {
        switch self {
        case .storage: "无法访问本机钥匙串，请解锁设备后重试。"
        case .wrongPassword: "密码不正确，请重试。"
        case .biometric: "生物识别不可用或已取消，请使用空间密码。"
        case .wait(let seconds): "密码错误次数过多，请在 \(seconds) 秒后重试。"
        }
    }
}

/// 管理解锁生命周期。认证结果仅在发起操作的前台会话内有效。
@MainActor
@Observable
final class PrivacyController {
    private static let account = "private.access.v1"
    private var record: PasswordRecord?
    private var unlockedKey: Data?
    private var generation = 0
    private var shield: UIWindow?
    private var showingBiometricPrompt = false
    private(set) var space = MediaSpace.normal
    private(set) var busy = false
    private(set) var accessUnavailable = false
    var configured: Bool { record != nil }
    var numeric: Bool { record?.numeric ?? true }
    var biometricsEnabled: Bool { record?.biometricAccount != nil }

    /// 从设备钥匙串取回受密码保护的记录，不自动打开空间。
    init() {
        loadRecord()
    }

    /// 设备未解锁或记录损坏时暂停创建，允许恢复前台后重新读取。
    func loadRecord() {
        guard record == nil, !busy else { return }
        do {
            record = try KeychainStore.readData(account: Self.account).map {
                try JSONDecoder().decode(PasswordRecord.self, from: $0)
            }
            accessUnavailable = false
        } catch {
            accessUnavailable = true
        }
    }

    /// 仅在首次创建时使用新增，防止读取失败被误判为允许覆盖密码。
    private func save(_ updated: PasswordRecord) throws {
        let data = try JSONEncoder().encode(updated)
        guard KeychainStore.set(data, account: Self.account, createOnly: record == nil) else {
            throw PrivacyError.storage
        }
        record = updated
    }

    /// 确认认证期间未退到后台，也没有离开密码页。
    private func validate(_ token: Int) throws {
        guard generation == token, !Task.isCancelled else { throw CancellationError() }
    }

    /// 连续错误五次后暂停一分钟，重启应用也保留等待时间。
    private func verify(_ password: String, token: Int) async throws -> Data {
        guard var current = record else { throw PrivacyError.storage }
        let delay = current.retryAfter.timeIntervalSinceNow
        if delay > 0 { throw PrivacyError.wait(Int(ceil(delay))) }
        do {
            let snapshot = current
            let key = try await Task.detached { try snapshot.unlock(password) }.value
            try validate(token)
            if current.failures > 0 {
                current.failures = 0
                current.retryAfter = .distantPast
                try save(current)
            }
            return key
        } catch PrivacyError.wrongPassword {
            current.failures += 1
            if current.failures >= 5 { current.retryAfter = Date().addingTimeInterval(60) }
            try save(current)
            if current.failures >= 5 { throw PrivacyError.wait(60) }
            throw PrivacyError.wrongPassword
        }
    }

    /// 验证已有密码，或用新密码创建空间。更改密码必须再次输入原密码。
    func submit(password: String, numeric: Bool, oldPassword: String) async throws {
        guard !busy else { return }
        guard !accessUnavailable else { throw PrivacyError.storage }
        busy = true
        defer { busy = false }
        let token = generation
        if configured && !space.isPrivate {
            let key = try await verify(password, token: token)
            enter(key)
            return
        }
        let key: Data
        if configured {
            key = try await verify(oldPassword, token: token)
        } else {
            key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        }
        var updated = try await Task.detached {
            try PasswordRecord.make(password: password, numeric: numeric, key: key)
        }.value
        try validate(token)
        updated.biometricAccount = record?.biometricAccount
        try save(updated)
        if !space.isPrivate { enter(key) }
    }

    /// 成功验证后才创建私密索引和播放设置。
    private func enter(_ key: Data) {
        unlockedKey = key
        space = MediaSpace(storage: MediaStorage(key: SymmetricKey(data: key)))
    }

    /// 关闭私密会话，销毁播放界面及所有导航状态。
    func lock() {
        generation += 1
        guard space.isPrivate else { return }
        space.lock()
        space = .normal
        unlockedKey = nil
    }

    /// 切换器预览始终遮挡。生物识别弹窗也会暂时失焦，只有真正进入后台才中断该认证。
    func updatePhase(_ phase: ScenePhase) {
        if phase == .active {
            shield?.isHidden = true
            shield = nil
            if accessUnavailable { loadRecord() }
            return
        }
        if space.isPrivate || busy, shield == nil,
           let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            let window = UIWindow(windowScene: scene)
            window.windowLevel = .alert + 1
            window.backgroundColor = .black
            window.rootViewController = UIViewController()
            window.rootViewController?.view.backgroundColor = .black
            window.isHidden = false
            shield = window
        }
        if phase == .background || (!showingBiometricPrompt && (space.lockOnInactive || busy)) {
            lock()
        }
    }

    #if os(iOS)
    var biometricName: String? {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return nil }
        return context.biometryType == .faceID ? "面容 ID" : "触控 ID"
    }

    /// 只允许当前已录入的生物特征读取密钥，不接受系统锁屏密码回退。
    func authenticateBiometrics() async throws {
        guard !busy, var current = record else { return }
        busy = true
        showingBiometricPrompt = true
        defer {
            showingBiometricPrompt = false
            busy = false
        }
        let token = generation
        let context = LAContext()
        context.localizedFallbackTitle = ""
        guard (try? await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                                                  localizedReason: "验证身份以访问 Kanata 隐私空间")) == true else {
            throw PrivacyError.biometric
        }
        try validate(token)
        let account = current.biometricAccount ?? UUID().uuidString
        var query = biometricQuery(account)
        query[kSecUseAuthenticationContext as String] = context
        if let unlockedKey {
            guard let control = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                                                .biometryCurrentSet, nil) else { throw PrivacyError.biometric }
            query[kSecAttrAccessControl as String] = control
            query[kSecValueData as String] = unlockedKey
            guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw PrivacyError.biometric }
            current.biometricAccount = account
            do {
                try save(current)
            } catch {
                SecItemDelete(biometricQuery(account) as CFDictionary)
                throw error
            }
        } else {
            guard current.biometricAccount != nil else { throw PrivacyError.biometric }
            query[kSecReturnData as String] = true
            var result: CFTypeRef?
            guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
                  let key = result as? Data, key.count == 32 else { throw PrivacyError.biometric }
            enter(key)
        }
    }

    /// 独立的钥匙串服务仅保存生物识别所需的密钥副本。
    private func biometricQuery(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.kanata.app.biometry",
         kSecAttrAccount as String: account]
    }

    /// 删除生物识别密钥，指纹或面容录入变化导致密钥失效时也可关闭。
    func disableBiometrics() throws {
        guard space.isPrivate, var current = record, let account = current.biometricAccount else { return }
        let status = SecItemDelete(biometricQuery(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw PrivacyError.storage }
        current.biometricAccount = nil
        try save(current)
    }
    #endif
}
