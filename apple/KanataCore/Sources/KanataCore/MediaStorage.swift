import CryptoKit
import Foundation

/// 每个媒体库持有自己的存储上下文。异步任务始终写回启动时的空间。
public struct MediaStorage: Sendable {
    public static let standard = MediaStorage(key: nil)
    private let key: SymmetricKey?
    public var isPrivate: Bool { key != nil }

    /// 传入解锁后的数据密钥，普通媒体库沿用原有键和值格式。
    public init(key: SymmetricKey?) {
        self.key = key
    }

    /// 私密记录的键也可能包含片名，用带密钥的摘要代替原文。
    func name(_ name: String) -> String {
        guard let key else { return name }
        let digest = HMAC<SHA256>.authenticationCode(for: Data(name.utf8), using: key)
        return "private." + Data(digest).base64EncodedString().replacingOccurrences(of: "/", with: "_")
    }

    /// 根据空间封装内容，将记录与存储位置绑定，失败时禁止降级为明文。
    func seal(_ data: Data, for name: String) throws -> Data {
        guard let key else { return data }
        guard let result = try AES.GCM.seal(data, using: key, authenticating: Data(name.utf8)).combined else {
            throw CocoaError(.fileWriteUnknown)
        }
        return result
    }

    /// 校验并打开指定记录，密钥或内容不匹配时抛出错误。
    func open(_ data: Data, for name: String) throws -> Data {
        guard let key else { return data }
        return try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key, authenticating: Data(name.utf8))
    }

    /// 读取当前空间的偏好值，记录不存在或校验失败时返回 nil。
    public func value<T: Codable>(forKey key: String) -> T? {
        guard isPrivate else { return UserDefaults.standard.object(forKey: key) as? T }
        guard let data = UserDefaults.standard.data(forKey: name(key)),
              let decoded = try? open(data, for: key) else { return nil }
        if T.self == Data.self { return decoded as? T }
        return try? JSONDecoder().decode(T.self, from: decoded)
    }

    /// 写入偏好值，二进制索引直接加密以免重复编码。
    public func set<T: Codable>(_ value: T, forKey key: String) {
        guard isPrivate else {
            UserDefaults.standard.set(value, forKey: key)
            return
        }
        guard let data = value as? Data ?? (try? JSONEncoder().encode(value)),
              let encrypted = try? seal(data, for: key) else { return }
        UserDefaults.standard.set(encrypted, forKey: name(key))
    }

    /// 仅移除当前空间的指定记录。
    public func removeObject(forKey key: String) {
        UserDefaults.standard.removeObject(forKey: name(key))
    }
}
