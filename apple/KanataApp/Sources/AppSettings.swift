import Foundation
import KanataCore
import KanataRender
import Observation
import Security

/// 应用级设置。使用 UserDefaults 持久化，非敏感播放偏好可通过 CloudSyncStore 同步。
@Observable
final class AppSettings {
    /// 当前安装是否已开放完整的在线弹幕与账号相关入口。
    private(set) var isFullFeatureAccessEnabled: Bool {
        didSet { defaults.set(isFullFeatureAccessEnabled, forKey: Keys.fullFeatureAccessEnabled) }
    }

    /// 是否需要展示首次安装的免费使用提示。
    private(set) var shouldShowFreeAppNotice: Bool

    /// 网关地址，例如 http://192.168.1.7:9321
    var gatewayURLString: String {
        didSet { defaults.set(gatewayURLString, forKey: Keys.gatewayURL) }
    }

    /// 网关访问令牌
    var gatewayToken: String {
        didSet { KeychainStore.setString(gatewayToken, account: accountPrefix + KeychainAccounts.gatewayToken) }
    }

    /// B 站登录 Cookie 中的核心会话字段。
    var bilibiliSESSDATA: String { didSet { persistBilibiliCredential() } }
    var bilibiliJct: String { didSet { persistBilibiliCredential() } }
    var bilibiliUserID: String { didSet { persistBilibiliCredential() } }
    var bilibiliBuvid3: String { didSet { persistBilibiliCredential() } }

    /// 无需部署网关即可使用的内置 B 站来源开关。
    var builtInBilibiliEnabled: Bool {
        didSet { defaults.set(builtInBilibiliEnabled, forKey: Keys.builtInBilibiliEnabled) }
    }

    /// 所有内置平台弹幕来源的总开关，沿用旧存储键保留用户设置。
    var builtInPublicSourcesEnabled: Bool {
        didSet {
            defaults.set(builtInPublicSourcesEnabled, forKey: Keys.builtInPublicSourcesEnabled)
            if builtInPublicSourcesEnabled && !oldValue {
                builtInBilibiliEnabled = true
                builtInIqiyiEnabled = true
                builtInQQEnabled = true
                builtInBahamutEnabled = true
                builtInAcfunEnabled = true
                builtInYoukuEnabled = true
            }
        }
    }

    /// 独立启用爱奇艺内置弹幕来源。
    var builtInIqiyiEnabled: Bool {
        didSet { defaults.set(builtInIqiyiEnabled, forKey: Keys.builtInIqiyiEnabled) }
    }

    /// 独立启用腾讯视频内置弹幕来源。
    var builtInQQEnabled: Bool {
        didSet { defaults.set(builtInQQEnabled, forKey: Keys.builtInQQEnabled) }
    }

    /// 独立启用巴哈姆特动画疯内置弹幕来源。
    var builtInBahamutEnabled: Bool {
        didSet { defaults.set(builtInBahamutEnabled, forKey: Keys.builtInBahamutEnabled) }
    }

    /// 独立启用 AcFun 内置弹幕来源。
    var builtInAcfunEnabled: Bool {
        didSet { defaults.set(builtInAcfunEnabled, forKey: Keys.builtInAcfunEnabled) }
    }

    /// 独立启用优酷内置弹幕来源。
    var builtInYoukuEnabled: Bool {
        didSet { defaults.set(builtInYoukuEnabled, forKey: Keys.builtInYoukuEnabled) }
    }

    /// 用户自行配置的弹弹play开放平台渠道开关。
    var dandanplayChannelEnabled: Bool {
        didSet { defaults.set(dandanplayChannelEnabled, forKey: Keys.dandanplayChannelEnabled) }
    }

    /// 用户自建的弹弹play兼容聚合服务地址，可提供更多平台的弹幕。
    var compatibleDanmakuURLString: String {
        didSet { KeychainStore.setString(compatibleDanmakuURLString, account: accountPrefix + KeychainAccounts.compatibleDanmakuURL) }
    }

    /// 用户自己的弹弹play开放平台 AppID，仅保存在本机 Keychain。
    var dandanplayAppID: String {
        didSet { KeychainStore.setString(dandanplayAppID, account: accountPrefix + KeychainAccounts.dandanplayAppID) }
    }

    /// 用户自己的弹弹play开放平台 AppSecret，仅保存在本机 Keychain。
    var dandanplayAppSecret: String {
        didSet { KeychainStore.setString(dandanplayAppSecret, account: accountPrefix + KeychainAccounts.dandanplayAppSecret) }
    }

    /// 用户自行申请的 OpenSubtitles API Key，仅保存在当前设备 Keychain。
    var openSubtitlesAPIKey: String {
        didSet { KeychainStore.setString(openSubtitlesAPIKey, account: accountPrefix + KeychainAccounts.openSubtitlesAPIKey) }
    }

    /// 全局强调色主题。
    var accentTheme: KanataAccentTheme {
        didSet { defaults.set(accentTheme.rawValue, forKey: Keys.accentTheme) }
    }

    /// 全局浅色、深色或跟随系统外观。
    var appearance: KanataAppearance {
        didSet { defaults.set(appearance.rawValue, forKey: Keys.appearance) }
    }

    /// 弹幕渲染配置，播放页直接读写
    var danmakuConfig: DanmakuRenderConfig {
        didSet { persistDanmakuConfig() }
    }

    /// 在线弹幕设备缓存上限，单位 MB。
    var onlineDanmakuCacheLimitMB: Int {
        didSet { defaults.set(onlineDanmakuCacheLimitMB, forKey: Keys.onlineDanmakuCacheLimitMB) }
    }

    private let defaults: MediaStorage
    private let accountPrefix: String
    private var suppressesCloudPush = false

    private enum Keys {
        static let gatewayURL = "gateway.url"
        static let gatewayToken = "gateway.token"
        static let fontScale = "danmaku.fontScale"
        static let fontName = "danmaku.fontName"
        static let opacity = "danmaku.opacity"
        static let displayArea = "danmaku.displayArea"
        static let scrollDuration = "danmaku.scrollDuration"
        static let enabled = "danmaku.enabled"
        static let bold = "danmaku.bold"
        static let strokeWidth = "danmaku.strokeWidth"
        static let lineSpacing = "danmaku.lineSpacing"
        static let visualStyleVersion = "danmaku.visualStyleVersion"
        static let densityLimit = "danmaku.densityLimit"
        static let mergeDuplicates = "danmaku.mergeDuplicates"
        static let blockColorful = "danmaku.blockColorful"
        static let blockRepeated = "danmaku.blockRepeated"
        static let blockKeywords = "danmaku.blockKeywords"
        static let onlineDanmakuCacheLimitMB = "danmaku.onlineCacheLimitMB"
        static let builtInBilibiliEnabled = "source.bilibili.builtInEnabled"
        static let builtInPublicSourcesEnabled = "source.public.builtInEnabled"
        static let builtInIqiyiEnabled = "source.iqiyi.builtInEnabled"
        static let builtInQQEnabled = "source.qq.builtInEnabled"
        static let builtInBahamutEnabled = "source.bahamut.builtInEnabled"
        static let builtInAcfunEnabled = "source.acfun.builtInEnabled"
        static let builtInYoukuEnabled = "source.youku.builtInEnabled"
        static let dandanplayChannelEnabled = "source.dandanplay.channelEnabled"
        static let legacyBuiltInDandanplayEnabled = "source.dandanplay.builtInEnabled"
        static let accentTheme = KanataTheme.accentStorageKey
        static let appearance = "appearance.mode"
        static let fullFeatureAccessEnabled = "app.fullFeatureAccessEnabled"
        static let freeAppNoticeShown = "app.freeAppNoticeShown"
    }

    private enum KeychainAccounts {
        static let gatewayToken = "gateway.token"
        static let bilibiliCredential = "credential.bilibili"
        static let dandanplayAppID = "credential.dandanplay.appID"
        static let dandanplayAppSecret = "credential.dandanplay.appSecret"
        static let openSubtitlesAPIKey = "credential.opensubtitles.apiKey"
        static let compatibleDanmakuURL = "credential.compatibleDanmaku.url"
    }

    private struct StoredBilibiliCredential: Codable {
        let SESSDATA: String
        let biliJct: String
        let userID: String
        let buvid3: String
    }

    /// 从本机偏好和钥匙串恢复配置；完整功能仅恢复显式解锁状态，不因旧外观配置自动开启。
    init(defaults: MediaStorage) {
        let accountPrefix = defaults.isPrivate ? "private." : ""
        self.accountPrefix = accountPrefix
        self.defaults = defaults
        let hasExistingInstallation = (defaults.value(forKey: Keys.visualStyleVersion) as Int?) != nil
        let fullFeatureAccessEnabled = defaults.value(forKey: Keys.fullFeatureAccessEnabled) as Bool?
            ?? (defaults.isPrivate && UserDefaults.standard.bool(forKey: Keys.fullFeatureAccessEnabled))
        self.isFullFeatureAccessEnabled = fullFeatureAccessEnabled
        self.shouldShowFreeAppNotice = !hasExistingInstallation
            && defaults.value(forKey: Keys.freeAppNoticeShown) != true
        self.gatewayURLString = defaults.value(forKey: Keys.gatewayURL) as String? ?? ""
        let legacyGatewayToken = defaults.value(forKey: Keys.gatewayToken) as String?
        let storedGatewayToken = KeychainStore.string(account: accountPrefix + KeychainAccounts.gatewayToken)
            ?? legacyGatewayToken
            ?? ""
        self.gatewayToken = storedGatewayToken == "87654321" ? "" : storedGatewayToken
        let storedCredential = KeychainStore.data(account: accountPrefix + KeychainAccounts.bilibiliCredential)
            .flatMap { try? JSONDecoder().decode(StoredBilibiliCredential.self, from: $0) }
        self.bilibiliSESSDATA = storedCredential?.SESSDATA ?? ""
        self.bilibiliJct = storedCredential?.biliJct ?? ""
        self.bilibiliUserID = storedCredential?.userID ?? ""
        self.bilibiliBuvid3 = storedCredential?.buvid3 ?? ""
        self.builtInBilibiliEnabled = fullFeatureAccessEnabled
            && (defaults.value(forKey: Keys.builtInBilibiliEnabled) as Bool? ?? true)
        self.builtInPublicSourcesEnabled = fullFeatureAccessEnabled
            && (defaults.value(forKey: Keys.builtInPublicSourcesEnabled) as Bool? ?? true)
        self.builtInIqiyiEnabled = fullFeatureAccessEnabled
            && (defaults.value(forKey: Keys.builtInIqiyiEnabled) as Bool? ?? true)
        self.builtInQQEnabled = fullFeatureAccessEnabled
            && (defaults.value(forKey: Keys.builtInQQEnabled) as Bool? ?? true)
        self.builtInBahamutEnabled = fullFeatureAccessEnabled
            && (defaults.value(forKey: Keys.builtInBahamutEnabled) as Bool? ?? true)
        self.builtInAcfunEnabled = fullFeatureAccessEnabled
            && (defaults.value(forKey: Keys.builtInAcfunEnabled) as Bool? ?? true)
        self.builtInYoukuEnabled = fullFeatureAccessEnabled
            && (defaults.value(forKey: Keys.builtInYoukuEnabled) as Bool? ?? true)
        self.dandanplayAppID = KeychainStore.string(account: accountPrefix + KeychainAccounts.dandanplayAppID) ?? ""
        self.dandanplayAppSecret = KeychainStore.string(account: accountPrefix + KeychainAccounts.dandanplayAppSecret) ?? ""
        self.dandanplayChannelEnabled = defaults.value(forKey: Keys.dandanplayChannelEnabled) as Bool? ?? false
        self.compatibleDanmakuURLString = KeychainStore.string(account: accountPrefix + KeychainAccounts.compatibleDanmakuURL) ?? ""
        self.openSubtitlesAPIKey = KeychainStore.string(account: accountPrefix + KeychainAccounts.openSubtitlesAPIKey) ?? ""
        self.accentTheme = KanataAccentTheme(
            rawValue: defaults.value(forKey: Keys.accentTheme) as String? ?? ""
        ) ?? .appDefault
        self.appearance = KanataAppearance(
            rawValue: defaults.value(forKey: Keys.appearance) as String? ?? ""
        ) ?? .dark
        self.onlineDanmakuCacheLimitMB = max(
            defaults.value(forKey: Keys.onlineDanmakuCacheLimitMB) as Int? ?? 250,
            50
        )

        var config = DanmakuRenderConfig()
        let storedFontScale = defaults.value(forKey: Keys.fontScale) as Double?
        if let storedFontScale { config.fontScale = storedFontScale }
        config.fontName = defaults.value(forKey: Keys.fontName) as String?
        if let opacity = defaults.value(forKey: Keys.opacity) as Double? { config.opacity = opacity }
        if let area = defaults.value(forKey: Keys.displayArea) as String?,
           let parsed = DanmakuDisplayArea(rawValue: area) { config.displayArea = parsed }
        if let duration = defaults.value(forKey: Keys.scrollDuration) as Double? { config.scrollDuration = duration }
        if let enabled = defaults.value(forKey: Keys.enabled) as Bool? { config.enabled = enabled }
        if !fullFeatureAccessEnabled { config.enabled = false }
        if let bold = defaults.value(forKey: Keys.bold) as Bool? { config.bold = bold }
        if let stroke = defaults.value(forKey: Keys.strokeWidth) as Double? { config.strokeWidth = stroke }
        if let spacing = defaults.value(forKey: Keys.lineSpacing) as Double? { config.lineSpacing = spacing }
        if let density = defaults.value(forKey: Keys.densityLimit) as Int? { config.densityLimit = density }
        if let merge = defaults.value(forKey: Keys.mergeDuplicates) as Bool? { config.mergeDuplicates = merge }
        if let colorful = defaults.value(forKey: Keys.blockColorful) as Bool? {
            config.blockRules.blockColorful = colorful
        }
        if let repeated = defaults.value(forKey: Keys.blockRepeated) as Bool? {
            config.blockRules.blockRepeated = repeated
        }
        config.blockRules.keywords = defaults.value(forKey: Keys.blockKeywords) ?? []
        let storedVisualStyleVersion = defaults.value(forKey: Keys.visualStyleVersion) ?? 0
        let requiresVisualMigration = storedVisualStyleVersion < 5
        if requiresVisualMigration {
            config.fontScale = 0.9
            config.opacity = 1
            config.scrollDuration = 9
            config.lineSpacing = 7
            config.bold = false
            config.strokeWidth = 0.6
            config.densityLimit = 100
        }
        #if os(tvOS)
        if storedVisualStyleVersion < 7,
           storedFontScale == nil
            || abs(config.fontScale - 0.9) < 0.001
            || abs(config.fontScale - 1.15) < 0.001 {
            config.fontScale = 1.3
        }
        #endif
        self.danmakuConfig = config

        if let legacyGatewayToken {
            KeychainStore.setString(legacyGatewayToken, account: accountPrefix + KeychainAccounts.gatewayToken)
            defaults.removeObject(forKey: Keys.gatewayToken)
        }
        defaults.removeObject(forKey: Keys.legacyBuiltInDandanplayEnabled)
        if storedVisualStyleVersion < 7 {
            defaults.set(7, forKey: Keys.visualStyleVersion)
            suppressesCloudPush = true
            persistDanmakuConfig()
            suppressesCloudPush = false
        }
    }

    /// 应用 iCloud 弹幕配置，同时保留 Apple TV 适合观看距离的本机字号。
    /// - Parameter config: 云端通用弹幕配置。
    func applyCloudDanmakuConfig(_ config: DanmakuRenderConfig) {
        var value = config
        if !isFullFeatureAccessEnabled { value.enabled = false }
        #if os(tvOS)
        value.fontScale = danmakuConfig.fontScale
        #endif
        suppressesCloudPush = true
        danmakuConfig = value
        suppressesCloudPush = false
    }

    /// 按当前设置构建网关客户端，地址非法时返回 nil
    func makeClient() -> GatewayClient? {
        let value = gatewayURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: value), ["http", "https"].contains(url.scheme?.lowercased()) else {
            return nil
        }
        var credential: [String: [String: String]]?
        if !bilibiliSESSDATA.isEmpty {
            credential = [
                "bilibili": [
                    "SESSDATA": bilibiliSESSDATA,
                    "bili_jct": bilibiliJct,
                    "DedeUserID": bilibiliUserID,
                    "buvid3": bilibiliBuvid3,
                ].filter { !$0.value.isEmpty },
            ]
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 15
        return GatewayClient(
            baseURL: url,
            token: gatewayToken,
            credential: credential,
            session: URLSession(configuration: configuration)
        )
    }

    /// 按当前凭证创建无需自建网关的内置 B 站客户端。
    /// - Returns: 用户关闭内置来源时返回 nil。
    func makeBuiltInBilibiliClient() -> BuiltInBilibiliClient? {
        guard isFullFeatureAccessEnabled, builtInPublicSourcesEnabled, builtInBilibiliEnabled else { return nil }
        return BuiltInBilibiliClient(cookie: bilibiliCookieHeader)
    }

    /// 创建无需网关的其他内置平台弹幕客户端。
    /// - Returns: 用户关闭内置公共来源时返回 nil。
    func makeBuiltInPublicDanmakuClient() -> BuiltInPublicDanmakuClient? {
        guard isFullFeatureAccessEnabled, builtInPublicSourcesEnabled else { return nil }
        var enabledSources = Set<DanmakuSourceId>()
        if builtInIqiyiEnabled { enabledSources.insert(.iqiyi) }
        if builtInQQEnabled { enabledSources.insert(.qq) }
        if builtInBahamutEnabled { enabledSources.insert(.bahamut) }
        if builtInAcfunEnabled { enabledSources.insert(.acfun) }
        if builtInYoukuEnabled { enabledSources.insert(.youku) }
        guard !enabledSources.isEmpty else { return nil }
        return BuiltInPublicDanmakuClient(enabledSources: enabledSources)
    }

    /// 使用用户自己的凭据创建弹弹play渠道客户端。
    /// - Returns: 渠道未启用或凭据不完整时返回 nil。
    func makeDandanplayChannelClient() -> DandanplayChannelClient? {
        guard dandanplayChannelEnabled, hasDandanplayConfiguration else { return nil }
        return DandanplayChannelClient(appID: normalizedDandanplayAppID, appSecret: normalizedDandanplayAppSecret)
    }

    /// 校验并创建用户自建的弹弹play兼容聚合弹幕客户端。
    func makeCompatibleDanmakuClient() -> DandanplayChannelClient? {
        guard isFullFeatureAccessEnabled else { return nil }
        let value = compatibleDanmakuURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: value), ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              url.host != nil else { return nil }
        return DandanplayChannelClient(compatibleBaseURL: url)
    }

    /// 当前设备是否已填写完整的弹弹play开放平台凭据。
    var hasDandanplayConfiguration: Bool {
        !normalizedDandanplayAppID.isEmpty && !normalizedDandanplayAppSecret.isEmpty
    }

    /// 清除用户保存的弹弹play渠道凭据并关闭该渠道。
    func clearDandanplayConfiguration() {
        dandanplayChannelEnabled = false
        dandanplayAppID = ""
        dandanplayAppSecret = ""
    }

    /// 使用用户自己的 API Key 创建 OpenSubtitles 在线字幕客户端。
    /// - Returns: 未填写有效 API Key 时返回 nil。
    func makeOpenSubtitlesClient() -> OpenSubtitlesClient? {
        let key = openSubtitlesAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return nil }
        return OpenSubtitlesClient(apiKey: key)
    }

    /// 当前设备是否已经配置在线字幕搜索所需的 API Key。
    var hasOpenSubtitlesConfiguration: Bool {
        !openSubtitlesAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 从当前设备 Keychain 清除 OpenSubtitles API Key。
    func clearOpenSubtitlesConfiguration() {
        openSubtitlesAPIKey = ""
        KeychainStore.remove(account: accountPrefix + KeychainAccounts.openSubtitlesAPIKey)
    }

    /// 返回去除首尾空白的弹弹play AppID。
    private var normalizedDandanplayAppID: String {
        dandanplayAppID.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 返回去除首尾空白的弹弹play AppSecret。
    private var normalizedDandanplayAppSecret: String {
        dandanplayAppSecret.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 组装供内置来源使用的 B 站 Cookie，请求日志不会输出该值。
    private var bilibiliCookieHeader: String {
        [
            ("SESSDATA", bilibiliSESSDATA),
            ("bili_jct", bilibiliJct),
            ("DedeUserID", bilibiliUserID),
            ("buvid3", bilibiliBuvid3),
        ]
        .filter { !$0.1.isEmpty }
        .map { "\($0.0)=\($0.1)" }
        .joined(separator: "; ")
    }

    /// 当前设备是否已保存 B 站会话凭证。
    var hasBilibiliCredential: Bool { !bilibiliSESSDATA.isEmpty }

    /// 开放完整功能并恢复在线弹幕来源的默认开关。
    /// - Returns: 本次是否从未开放状态切换为已开放。
    @discardableResult
    func enableFullFeatureAccess() -> Bool {
        guard !isFullFeatureAccessEnabled else { return false }
        isFullFeatureAccessEnabled = true
        builtInBilibiliEnabled = true
        builtInPublicSourcesEnabled = true
        builtInIqiyiEnabled = true
        builtInQQEnabled = true
        builtInBahamutEnabled = true
        builtInAcfunEnabled = true
        builtInYoukuEnabled = true
        danmakuConfig.enabled = true
        return true
    }

    /// 记录首次安装提示已展示，之后不再重复弹出。
    func markFreeAppNoticeShown() {
        guard shouldShowFreeAppNotice else { return }
        shouldShowFreeAppNotice = false
        defaults.set(true, forKey: Keys.freeAppNoticeShown)
    }

    /// 从完整 Cookie 文本提取并保存 B 站必要字段。
    @discardableResult
    func importBilibiliCookie(_ cookie: String) -> Bool {
        var fields: [String: String] = [:]
        for component in cookie.split(separator: ";") {
            let pair = component.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { continue }
            fields[String(pair[0]).trimmingCharacters(in: .whitespacesAndNewlines)] = String(pair[1])
        }
        guard let sessdata = fields["SESSDATA"], !sessdata.isEmpty else { return false }
        bilibiliSESSDATA = sessdata
        bilibiliJct = fields["bili_jct"] ?? ""
        bilibiliUserID = fields["DedeUserID"] ?? ""
        bilibiliBuvid3 = fields["buvid3"] ?? ""
        return true
    }

    /// 清除当前设备保存的全部 B 站会话字段。
    func clearBilibiliCredential() {
        bilibiliSESSDATA = ""
        bilibiliJct = ""
        bilibiliUserID = ""
        bilibiliBuvid3 = ""
        KeychainStore.remove(account: accountPrefix + KeychainAccounts.bilibiliCredential)
    }

    /// 把弹幕配置中需要跨会话保留的项写入存储
    private func persistDanmakuConfig() {
        defaults.set(danmakuConfig.fontScale, forKey: Keys.fontScale)
        if let fontName = danmakuConfig.fontName {
            defaults.set(fontName, forKey: Keys.fontName)
        } else {
            defaults.removeObject(forKey: Keys.fontName)
        }
        defaults.set(danmakuConfig.opacity, forKey: Keys.opacity)
        defaults.set(danmakuConfig.displayArea.rawValue, forKey: Keys.displayArea)
        defaults.set(danmakuConfig.scrollDuration, forKey: Keys.scrollDuration)
        defaults.set(danmakuConfig.enabled, forKey: Keys.enabled)
        defaults.set(danmakuConfig.bold, forKey: Keys.bold)
        defaults.set(danmakuConfig.strokeWidth, forKey: Keys.strokeWidth)
        defaults.set(danmakuConfig.lineSpacing, forKey: Keys.lineSpacing)
        defaults.set(danmakuConfig.densityLimit, forKey: Keys.densityLimit)
        defaults.set(danmakuConfig.mergeDuplicates, forKey: Keys.mergeDuplicates)
        defaults.set(danmakuConfig.blockRules.blockColorful, forKey: Keys.blockColorful)
        defaults.set(danmakuConfig.blockRules.blockRepeated, forKey: Keys.blockRepeated)
        defaults.set(danmakuConfig.blockRules.keywords, forKey: Keys.blockKeywords)
        if !suppressesCloudPush && !defaults.isPrivate {
            Task { @MainActor in CloudSyncStore.shared.noteLocalChange() }
        }
    }

    /// 把 B 站会话字段编码后写入 Keychain；SESSDATA 为空时删除记录。
    private func persistBilibiliCredential() {
        guard !bilibiliSESSDATA.isEmpty else {
            KeychainStore.remove(account: accountPrefix + KeychainAccounts.bilibiliCredential)
            return
        }
        let credential = StoredBilibiliCredential(
            SESSDATA: bilibiliSESSDATA,
            biliJct: bilibiliJct,
            userID: bilibiliUserID,
            buvid3: bilibiliBuvid3
        )
        guard let data = try? JSONEncoder().encode(credential) else { return }
        KeychainStore.set(data, account: accountPrefix + KeychainAccounts.bilibiliCredential)
    }
}

/// Apple 平台本地 Keychain 最小封装，凭证不可同步到 iCloud。
enum KeychainStore {
    private static let service = "com.kanata.app.credentials"

    /// 读取指定账号的原始凭证数据。
    static func data(account: String) -> Data? {
        try? readData(account: account)
    }

    /// 仅当账号不存在时返回空值，供需要区分设备锁定和首次创建的调用方使用。
    static func readData(account: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        return data
    }

    /// 读取指定账号的 UTF-8 字符串。
    static func string(account: String) -> String? {
        data(account: account).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// 保存 UTF-8 字符串；空值会删除对应记录。
    static func setString(_ value: String, account: String) {
        guard !value.isEmpty, let data = value.data(using: .utf8) else {
            remove(account: account)
            return
        }
        set(data, account: account)
    }

    /// 更新或新增指定账号的凭证数据，并报告 Keychain 是否接受写入。
    @discardableResult
    static func set(_ data: Data, account: String, createOnly: Bool = false) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [kSecValueData as String: data]
        let status = createOnly ? errSecItemNotFound : SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = account.hasPrefix("private.")
                ? kSecAttrAccessibleWhenUnlockedThisDeviceOnly : kSecAttrAccessibleAfterFirstUnlock
            let added = SecItemAdd(item as CFDictionary, nil)
            if added == errSecDuplicateItem && !createOnly {
                return SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecSuccess
                    && Self.data(account: account) == data
            }
            return added == errSecSuccess && Self.data(account: account) == data
        }
        return status == errSecSuccess && Self.data(account: account) == data
    }

    /// 删除指定账号的 Keychain 记录。
    static func remove(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// 弹幕偏移的持久化（FR-SYNC-002）。
/// M0 支持剧集与全局两级，键由解析出的剧名与季集号构成。
struct OffsetStore: Sendable {
    let storage: MediaStorage
    private let key = "danmaku.offsets"

    /// 读取某个剧集的偏移，没有记录时回落到全局值
    func offset(seriesKey: String, seasonKey: String) -> Double {
        let map = storage.value(forKey: key) as [String: Double]? ?? [:]
        return map[seasonKey] ?? map[seriesKey] ?? map["global"] ?? 0
    }

    /// 保存某个季的偏移，同季其他集自动继承
    func save(offset: Double, seasonKey: String) {
        var map = storage.value(forKey: key) as [String: Double]? ?? [:]
        map[seasonKey] = offset
        storage.set(map, forKey: key)
        guard !storage.isPrivate else { return }
        Task { @MainActor in CloudSyncStore.shared.noteLocalChange() }
    }

    /// 导出所有剧集弹幕偏移。
    /// - Returns: JSON 编码失败时返回 nil。
    func exportData() -> Data? {
        let map = storage.value(forKey: key) as [String: Double]? ?? [:]
        return try? JSONEncoder().encode(map)
    }

    /// 从 iCloud 快照替换弹幕偏移。
    /// - Parameter data: JSON 编码的偏移字典。
    func importData(_ data: Data?) {
        guard let data,
              let map = try? JSONDecoder().decode([String: Double].self, from: data) else { return }
        storage.set(map, forKey: key)
    }
}
