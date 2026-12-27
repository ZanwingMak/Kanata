import KanataCore
import SwiftUI
import UIKit

/// 设置页：网关配置与源状态（FR-SET-001 / FR-SET-002）
struct SettingsView: View {
    let space: MediaSpace
    let usesParentNavigation: Bool
    let onRestoreDemo: (() -> String)?
    @State private var demoResult: String?
    @State private var demoPlaying: LibraryItem?
    @Environment(AppSettings.self) private var settings
    @Environment(CloudSyncStore.self) private var cloudSync
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var selectedResource: KanataAppResource?
    @State private var testResult: String?
    @State private var isTesting = false
    @State private var sources: [SourceStatus] = []
    @State private var onlineCacheUsage = DanmakuStorageUsage(fileCount: 0, totalBytes: 0)
    @State private var localDanmakuUsage = DanmakuStorageUsage(fileCount: 0, totalBytes: 0)
    @State private var storageResult: String?
    @State private var clearTarget: ClearTarget?
    @State private var bilibiliCookieInput = ""
    @State private var bilibiliResult: String?
    @State private var isVerifyingBilibili = false
    @State private var builtInSourceResult: String?
    @State private var isTestingBuiltInSource = false
    @State private var dandanplayChannelResult: String?
    @State private var isTestingDandanplayChannel = false
    @State private var compatibleDanmakuResult: String?
    @State private var isTestingCompatibleDanmaku = false
    @State private var isShowingBilibiliQRCode = false
    @State private var versionTapCount = 0
    @State private var isShowingFeatureAccessNotice = false
    @State private var selectedCategory: SettingsCategory = .appearance
    #if os(tvOS)
    @FocusState private var appearanceFocus: AppearanceFocus?
    private enum AppearanceFocus: Hashable {
        case category(SettingsCategory)
        case theme(KanataAccentTheme)
    }
    #endif
    #if os(iOS)
    @State private var selectedIconName: String?
    @State private var iconResult: String?
    @State private var isChangingIcon = false
    #endif

    /// 创建设置界面；Apple TV 可沿用媒体库导航栈作为独立页面。
    /// - Parameter usesParentNavigation: 是否由外层 NavigationStack 提供返回操作。
    init(space: MediaSpace, usesParentNavigation: Bool = false, onRestoreDemo: (() -> String)? = nil) {
        self.space = space
        _selectedCategory = State(initialValue: space.isPrivate ? .privacy : .appearance)
        self.usesParentNavigation = usesParentNavigation
        self.onRestoreDemo = onRestoreDemo
    }

    private enum ClearTarget {
        case onlineCache
        case importedDanmaku
        case bilibiliCredential

        var title: String {
            switch self {
            case .onlineCache: "清除在线弹幕缓存？"
            case .importedDanmaku: "删除全部导入弹幕？"
            case .bilibiliCredential: "清除 B 站登录凭证？"
            }
        }

        var actionTitle: String {
            switch self {
            case .onlineCache: "清除缓存"
            case .importedDanmaku: "全部删除"
            case .bilibiliCredential: "退出登录"
            }
        }
    }

    /// 设置按任务分组，避免电视上连续滚动一整页配置。
    private enum SettingsCategory: String, CaseIterable, Identifiable {
        case appearance = "外观"
        case danmaku = "弹幕与账户"
        case subtitles = "字幕"
        case privacy = "隐私空间"
        case storage = "同步与存储"
        case about = "关于与支持"

        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .appearance: "paintpalette"
            case .danmaku: "text.bubble"
            case .subtitles: "captions.bubble"
            case .privacy: "lock.shield"
            case .storage: "externaldrive"
            case .about: "info.circle"
            }
        }
        var detail: String {
            switch self {
            case .appearance: "选择让你看得舒服的色彩与外观。"
            case .danmaku: "管理弹幕渠道、连接与登录凭据。"
            case .subtitles: "为影片找到合适的语言。"
            case .privacy: "只在本机保存独立的媒体库和观看记录。"
            case .storage: "让观看进度随设备同步，按需管理空间。"
            case .about: "一个免费、开放的私人影院。"
            }
        }
    }

    @ViewBuilder
    var body: some View {
        if usesParentNavigation {
            content
        } else {
            NavigationStack { content }
        }
    }

    /// 构建可由弹窗和 Apple TV 独立页面共同复用的设置表单。
    private var content: some View {
        @Bindable var settings = settings
        @Bindable var cloudSync = cloudSync
        return settingsLayout {
            KanataSettingsForm {
                if selectedCategory == .privacy {
                    PrivacySettings()
                }
                if selectedCategory == .appearance {
                Section("外观与个性化") {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("主题氛围")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                        themeChoices
                    }
                    Picker("界面外观", selection: $settings.appearance) {
                        ForEach(KanataAppearance.allCases) { appearance in
                            Text(appearance.title).tag(appearance)
                        }
                    }
                    .pickerStyle(.segmented)
                    #if os(iOS)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("应用图标")
                            .font(.subheadline.weight(.semibold))
                        ScrollView(.horizontal) {
                            LazyHStack(spacing: 14) {
                                ForEach(KanataAppIconChoice.all) { choice in
                                    Button {
                                        applyAppIcon(choice)
                                    } label: {
                                        VStack(spacing: 6) {
                                            Image(choice.previewName)
                                                .resizable()
                                                .scaledToFill()
                                                .frame(width: 62, height: 62)
                                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                                .overlay {
                                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                        .stroke(
                                                            selectedIconName == choice.alternateName
                                                                ? settings.accentTheme.accent
                                                                : Color.clear,
                                                            lineWidth: 3
                                                        )
                                                }
                                            Text(choice.title)
                                                .font(.caption)
                                                .foregroundStyle(.primary)
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(isChangingIcon)
                                }
                            }
                        }
                        .scrollIndicators(.hidden)
                    }
                    if let iconResult {
                        Text(iconResult)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    #endif
                }

                }
                if selectedCategory == .danmaku {
                if !space.isPrivate { demoSection }
                if !settings.isFullFeatureAccessEnabled {
                    Section("在线平台来源（可选）") {
                        Button("启用平台来源与账户选项") {
                            settings.enableFullFeatureAccess()
                        }
                        Text("启用后可按作品搜索平台弹幕，也可以连接自己的第三方账户。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if settings.isFullFeatureAccessEnabled {
                    Section("平台弹幕来源") {
                        Toggle(isOn: $settings.builtInPublicSourcesEnabled) {
                            settingsLabel("启用平台弹幕来源", symbol: "network")
                        }
                        Group {
                            Toggle(isOn: publicSourceBinding(\.builtInBilibiliEnabled)) {
                                settingsLabel("哔哩哔哩", symbol: "play.rectangle.on.rectangle")
                            }
                            Toggle(isOn: publicSourceBinding(\.builtInIqiyiEnabled)) {
                                settingsLabel("爱奇艺", symbol: "i.square")
                            }
                            Toggle(isOn: publicSourceBinding(\.builtInQQEnabled)) {
                                settingsLabel("腾讯视频", symbol: "play.square")
                            }
                            Toggle(isOn: publicSourceBinding(\.builtInBahamutEnabled)) {
                                settingsLabel("巴哈姆特动画疯", symbol: "sparkles.tv")
                            }
                            Toggle(isOn: publicSourceBinding(\.builtInAcfunEnabled)) {
                                settingsLabel("AcFun", symbol: "play.tv")
                            }
                            Toggle(isOn: publicSourceBinding(\.builtInYoukuEnabled)) {
                                settingsLabel("优酷（支持粘贴视频链接）", symbol: "play.rectangle")
                            }
                        }
                        .disabled(!settings.builtInPublicSourcesEnabled)
                        Text("开启总开关会默认启用全部平台，可再单独关闭。优酷支持粘贴视频链接匹配；其他平台可按作品搜索。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button {
                            Task { await testBuiltInSource() }
                        } label: {
                            HStack {
                                Label("测试平台弹幕来源", systemImage: "checkmark.circle")
                                if isTestingBuiltInSource { Spacer(); ProgressView() }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(KanataSecondaryButtonStyle())
                        if let builtInSourceResult {
                            Text(builtInSourceResult).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }

                Section("弹弹play 渠道（可选、自配置）") {
                    LabeledContent("AppID") {
                        TextField("请输入开放平台 AppID", text: $settings.dandanplayAppID)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    LabeledContent("AppSecret") {
                        SecureField("请输入开放平台密钥", text: $settings.dandanplayAppSecret)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    Toggle(isOn: $settings.dandanplayChannelEnabled) {
                        settingsLabel("启用弹弹play渠道", symbol: "key.horizontal")
                    }
                    .disabled(!settings.hasDandanplayConfiguration)
                    Button {
                        Task { await testDandanplayChannel() }
                    } label: {
                        HStack {
                            Label("测试弹弹play渠道", systemImage: "checkmark.shield")
                            if isTestingDandanplayChannel { Spacer(); ProgressView() }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(KanataSecondaryButtonStyle())
                    if settings.hasDandanplayConfiguration {
                        Button("清除渠道配置", role: .destructive) {
                            settings.clearDandanplayConfiguration()
                            dandanplayChannelResult = "弹弹play渠道配置已清除"
                        }
                    }
                    if let dandanplayChannelResult {
                        Text(dandanplayChannelResult).font(.footnote).foregroundStyle(.secondary)
                    }
                    Text("仅在接入弹弹play开放平台时填写 AppID 和 AppSecret。凭据保存在本机钥匙串。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if settings.isFullFeatureAccessEnabled {
                    Section("更多弹幕来源") {
                        TextField("聚合弹幕服务地址（含访问令牌路径）", text: $settings.compatibleDanmakuURLString)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .keyboardType(.URL)
                            #endif
                        Button {
                            Task { await testCompatibleDanmaku() }
                        } label: {
                            HStack {
                                Label("测试聚合来源", systemImage: "network.badge.shield.half.filled")
                                if isTestingCompatibleDanmaku { Spacer(); ProgressView() }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(KanataSecondaryButtonStyle())
                        if let compatibleDanmakuResult {
                            Text(compatibleDanmakuResult).font(.footnote).foregroundStyle(.secondary)
                        }
                        Text("填写自己部署的弹弹play兼容聚合服务地址，搜索时可获得该服务接入的更多平台弹幕。留空则不使用。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                }
                if selectedCategory == .subtitles {
                if !space.isPrivate { demoSection }
                Section("在线字幕") {
                    KanataRowLabel(
                        title: "OpenSubtitles",
                        detail: "在播放器中按作品、季度和集数搜索网络字幕",
                        symbol: "captions.bubble.fill"
                    )
                    LabeledContent("API Key") {
                        SecureField("请输入个人 API Key", text: $settings.openSubtitlesAPIKey)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    if settings.hasOpenSubtitlesConfiguration {
                        Label("网络字幕搜索已就绪", systemImage: "checkmark.shield.fill")
                            .foregroundStyle(KanataTheme.success)
                        Button("清除在线字幕配置", role: .destructive) {
                            settings.clearOpenSubtitlesConfiguration()
                        }
                    } else {
                        Link(destination: URL(string: "https://www.opensubtitles.com/consumers")!) {
                            Label("申请 OpenSubtitles API Key", systemImage: "arrow.up.right.square")
                        }
                    }
                    Text("Kanata 不内置在线字幕凭据。API Key 由用户自行申请并只保存在当前设备的 Keychain；同目录字幕无需配置即可使用。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                }
                if selectedCategory == .danmaku {
                Section("扩展弹幕网关（可选）") {
                    LabeledContent("网关地址") {
                        TextField("可选：填写自己的网关网址", text: $settings.gatewayURLString)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                    }
                    LabeledContent("访问令牌") {
                        SecureField("可选", text: $settings.gatewayToken)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    Button {
                        Task { await testConnection() }
                    } label: {
                        HStack {
                            Label("测试连接", systemImage: "bolt.horizontal.circle")
                            if isTesting { Spacer(); ProgressView() }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(KanataSecondaryButtonStyle())
                    .disabled(isTesting)
                    if let testResult {
                        Text(testResult).font(.footnote).foregroundStyle(.secondary)
                    }
                    Text("用于连接自托管聚合接口及扩展来源。未配置时不影响设备上的其他弹幕渠道。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if settings.isFullFeatureAccessEnabled, !sources.isEmpty {
                    Section("弹幕源") {
                        ForEach(sources) { source in
                            sourceStatusRow(source)
                        }
                    }
                }

                if settings.isFullFeatureAccessEnabled {
                    Section("B 站登录") {
                        if settings.hasBilibiliCredential {
                            Label("已在 Keychain 保存登录凭证", systemImage: "checkmark.shield")
                                .foregroundStyle(.green)
                        }
                        Button {
                            isShowingBilibiliQRCode = true
                        } label: {
                            KanataRowLabel(
                                title: settings.hasBilibiliCredential ? "重新登录 B 站" : "扫码或浏览器登录",
                                detail: "无需复制 Cookie，登录后自动返回确认",
                                symbol: "qrcode.viewfinder"
                            )
                        }
                        .buttonStyle(KanataSecondaryButtonStyle())
                        #if os(tvOS)
                        SecureField("Cookie 备用登录", text: $bilibiliCookieInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        #else
                        DisclosureGroup("Cookie 备用登录") {
                            SecureField("粘贴完整 Cookie", text: $bilibiliCookieInput)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        #endif
                        Button {
                            Task { await verifyBilibiliCredential() }
                        } label: {
                            HStack {
                                Text(bilibiliCookieInput.isEmpty ? "验证已保存凭证" : "导入并验证")
                                if isVerifyingBilibili { Spacer(); ProgressView() }
                            }
                        }
                        .buttonStyle(KanataSecondaryButtonStyle())
                        .disabled(
                            isVerifyingBilibili
                            || (bilibiliCookieInput.isEmpty && !settings.hasBilibiliCredential)
                        )
                        if settings.hasBilibiliCredential {
                            Button("退出 B 站登录", role: .destructive) {
                                clearTarget = .bilibiliCredential
                            }
                        }
                        if let bilibiliResult {
                            Text(bilibiliResult).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }

                }
                if selectedCategory == .storage {
                if space.isPrivate {
                    Section("仅限本机") {
                        Text("隐私空间的媒体源、进度和收藏不参与 iCloud 同步。")
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Section("iCloud 同步") {
                        Toggle(isOn: $cloudSync.isEnabled) {
                            settingsLabel("跨设备同步", symbol: "icloud")
                        }
                        if cloudSync.isEnabled {
                            Button {
                                Task { await cloudSync.syncNow() }
                            } label: {
                                HStack {
                                    Label("立即同步", systemImage: "arrow.triangle.2.circlepath.icloud")
                                    if cloudSync.isSyncing { Spacer(); ProgressView() }
                                }
                            }
                            .buttonStyle(KanataSecondaryButtonStyle())
                            .disabled(cloudSync.isSyncing)
                            if let lastSyncAt = cloudSync.lastSyncAt {
                                LabeledContent("最近同步") {
                                    Text(lastSyncAt.formatted(date: .abbreviated, time: .shortened))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            if let statusMessage = cloudSync.statusMessage {
                                Text(statusMessage)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text("同步普通媒体库、媒体源地址、观看进度、收藏和弹幕偏好。密码、令牌和本地文件留在本机。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                storageSection
                }
                if selectedCategory == .about {
                if !space.isPrivate { demoSection }

                Section("支持 Kanata") {
                    NavigationLink {
                        SponsorshipView()
                    } label: {
                        KanataRowLabel(
                            title: "赞助 / 捐款",
                            detail: "通过 App Store 自愿支持项目维护",
                            symbol: "heart.circle"
                        )
                    }
                }

                Section("关于 Kanata") {
                    Text("Kanata 完全免费。如有问题，可通过下方开源地址反馈。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button(action: registerVersionTap) {
                        LabeledContent("版本", value: appVersionLabel)
                    }
                    .foregroundStyle(.primary)
                    LabeledContent("许可", value: "请参阅开源仓库")
                    Link(destination: openSourceURL) {
                        LabeledContent("开源地址", value: "github.com/ZanwingMak/Kanata")
                    }
                }

                Section("官网与法律信息") {
                    ForEach(KanataAppResource.allCases) { resource in
                        Button {
                            #if os(tvOS)
                            selectedResource = resource
                            #else
                            openURL(resource.url)
                            #endif
                        } label: {
                            KanataRowLabel(
                                title: resource.title,
                                detail: resource.detail,
                                symbol: resource.symbol
                            )
                        }
                        .buttonStyle(KanataSecondaryButtonStyle())
                    }
                    #if os(tvOS)
                    Text("选择入口后可用手机扫描二维码打开对应页面。")
                        .font(.footnote).foregroundStyle(.secondary)
                    #endif
                }

                Section {
                    Text("Kanata 不提供任何影视内容，也不提供弹弹play开放平台凭据。用户配置弹弹play渠道后，数据来源会标注为“弹弹play开放弹幕网络”；其他弹幕版权归对应平台与发送者所有，仅供个人观看时参考。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                }
            }
            .id(selectedCategory)
            #if !os(tvOS)
            .scrollContentBackground(.hidden)
            #endif
            .contentMargins(.horizontal, settingsHorizontalMargin, for: .scrollContent)
            .kanataTVFormControls()
        }
            .tint(settings.accentTheme.accent)
            .background { KanataAmbientBackground() }
            .navigationTitle(space.isPrivate ? "隐私空间设置" : "设置")
            .kanataInlineNavigationTitle()
            .toolbar {
                if !usesParentNavigation {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                            .buttonStyle(.plain)
                            .kanataToolbarTextButton()
                    }
                }
            }
            .task { await refreshStorageUsage() }
            .fullScreenCover(item: $demoPlaying) { item in
                PlayerScreen(space: space, items: [item], initialItemID: item.id)
            }
            #if os(iOS)
            .onAppear { selectedIconName = UIApplication.shared.alternateIconName }
            #endif
            .onChange(of: settings.onlineDanmakuCacheLimitMB) { _, newValue in
                Task { await applyCacheLimit(newValue) }
            }
            .kanataModal(isPresented: $isShowingBilibiliQRCode) {
                BilibiliQRCodeLoginSheet { cookie in
                    if settings.importBilibiliCookie(cookie) {
                        bilibiliResult = "扫码登录成功，凭证已保存"
                        Task { await verifyBilibiliCredential() }
                    } else {
                        bilibiliResult = "扫码完成，但凭证格式无效，请重试"
                    }
                }
            }
            .alert(
                clearTarget?.title ?? "确认清理",
                isPresented: Binding(
                    get: { clearTarget != nil },
                    set: { if !$0 { clearTarget = nil } }
                )
            ) {
                Button("取消", role: .cancel) { clearTarget = nil }
                Button(clearTarget?.actionTitle ?? "删除", role: .destructive) {
                    let target = clearTarget
                    clearTarget = nil
                    Task { await clearConfirmedData(target) }
                }
            } message: {
                Text(clearConfirmationMessage)
            }
            .kanataModal(item: $selectedResource) { resource in
                KanataResourceQRCodeView(resource: resource)
            }
            .alert("功能已解锁", isPresented: $isShowingFeatureAccessNotice) {
                Button("好", role: .cancel) {}
            } message: {
                Text("完整功能与弹幕功能已开启。")
            }
    }

    /// 在相关设置页提供同一演示入口，复用正常播放器、弹幕与字幕控件。
    private var demoSection: some View {
        Section("无需账号的演示体验") {
            Button(action: startDemoExperience) {
                KanataRowLabel(
                    title: "体验演示：视频、弹幕与字幕",
                    detail: "有声原创媒体 · 离线可用 · 无需服务器或登录",
                    symbol: "play.rectangle"
                )
            }
            .disabled(onRestoreDemo == nil)
            Text("进入实际播放器后，可开关弹幕、调整字号和时间偏移、切换中英文字幕，并使用倍速、进度及画面设置。第三方配置均为可选。")
                .font(.footnote).foregroundStyle(.secondary)
            Button("恢复演示资源") { demoResult = onRestoreDemo?() }
                .disabled(onRestoreDemo == nil)
            Text("演示视频可在媒体库中手动删除，删除后不会自动恢复。")
                .font(.footnote).foregroundStyle(.secondary)
            if let demoResult {
                Text(demoResult).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    /// 明确请求恢复演示资源后打开真实播放器；失败时保留恢复操作的错误提示。
    private func startDemoExperience() {
        demoResult = onRestoreDemo?()
        guard let item = space.library.load().first(where: DemoMediaStore.contains),
              let url = item.resolveURL(), FileManager.default.fileExists(atPath: url.path) else { return }
        space.progress.remove(for: item.mediaKey ?? url.absoluteString)
        demoPlaying = item
    }

    /// 两端使用自适应主题网格，让所有主题直接可见。
    @ViewBuilder
    private var themeChoices: some View {
        #if os(tvOS)
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 3), spacing: 14) {
            ForEach(KanataAccentTheme.allCases) { theme in themeButton(theme) }
        }
        .padding(8)
        #else
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 136), spacing: 8)], spacing: 8) {
            ForEach(KanataAccentTheme.allCases) { theme in themeButton(theme) }
        }
        #endif
    }

    /// 主题切换保持明确焦点，并连通侧栏到右侧第一行的方向键路径。
    private func themeButton(_ theme: KanataAccentTheme) -> some View {
        Button { settings.accentTheme = theme } label: {
            KanataThemePreview(theme: theme, isSelected: settings.accentTheme == theme)
        }
        .kanataTVFocus(cornerRadius: 18)
        #if os(tvOS)
        .focused($appearanceFocus, equals: .theme(theme))
        .onMoveCommand { direction in
            if direction == .left,
               let index = KanataAccentTheme.allCases.firstIndex(of: theme),
               index.isMultiple(of: 3) {
                appearanceFocus = .category(.appearance)
            }
        }
        #endif
    }

    /// 使用电视侧栏和手机分类网格承载同一组配置，不复制设置逻辑。
    @ViewBuilder
    private func settingsLayout<Content: View>(@ViewBuilder content: @escaping () -> Content) -> some View {
        #if os(tvOS)
        GeometryReader { geometry in
            let viewportHeight = max(0, geometry.size.height - 80)
            HStack(alignment: .top, spacing: 56) {
                VStack(alignment: .leading, spacing: 30) {
                    Text("你的 Kanata")
                        .font(.system(size: 42, weight: .bold))
                    VStack(spacing: 12) {
                        ForEach(SettingsCategory.allCases) { category in
                            categoryButton(category)
                        }
                    }
                    Spacer()
                    Text("KANATA / SETTINGS")
                        .font(.caption2.weight(.medium))
                        .tracking(3)
                        .foregroundStyle(.tertiary)
                }
                .frame(width: 330, height: viewportHeight, alignment: .topLeading)
                .focusSection()
                VStack(alignment: .leading, spacing: 6) {
                    Text(selectedCategory.rawValue).font(.title2.weight(.semibold))
                    Text(selectedCategory.detail).font(.callout).foregroundStyle(.secondary)
                    content()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .focusSection()
                }
                .padding(.top, 8)
                .frame(height: viewportHeight, alignment: .top)
            }
            .padding(.horizontal, 80)
            .padding(.top, 36)
            .padding(.bottom, 44)
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
        }
        #else
        VStack(spacing: 0) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 106), spacing: 8)], spacing: 8) {
                ForEach(SettingsCategory.allCases) { category in
                    categoryButton(category)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            content()
        }
        #endif
    }

    /// 分类选中状态与遥控焦点分开呈现，切换分类不会自动抢走侧栏焦点。
    private func categoryButton(_ category: SettingsCategory) -> some View {
        Button {
            selectedCategory = category
        } label: {
            #if os(tvOS)
            let iconWidth: CGFloat = 28
            let rowSpacing: CGFloat = 14
            let rowPadding: CGFloat = 18
            #else
            let iconWidth: CGFloat = 18
            let rowSpacing: CGFloat = 5
            let rowPadding: CGFloat = 6
            #endif
            HStack(spacing: rowSpacing) {
                Image(systemName: category.symbol).frame(width: iconWidth)
                Text(category.rawValue)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                #if os(tvOS)
                Spacer()
                if selectedCategory == category {
                    Circle().fill(KanataTheme.accent).frame(width: 6, height: 6)
                }
                #endif
            }
            #if os(tvOS)
            .font(.system(size: 25, weight: .medium))
            #else
            .font(.subheadline.weight(selectedCategory == category ? .semibold : .regular))
            .foregroundStyle(selectedCategory == category ? KanataTheme.accent : Color.primary)
            .frame(maxWidth: .infinity)
            #endif
            .padding(.horizontal, rowPadding)
            .frame(minHeight: 52)
            .background(selectedCategory == category ? KanataTheme.elevatedSurface : .clear,
                        in: RoundedRectangle(cornerRadius: 16))
        }
        .kanataTVFocus(cornerRadius: 16)
        .accessibilityAddTraits(selectedCategory == category ? .isSelected : [])
        #if os(tvOS)
        .focused($appearanceFocus, equals: .category(category))
        .onMoveCommand { direction in
            if direction == .right, selectedCategory == .appearance {
                appearanceFocus = .theme(settings.accentTheme)
            }
        }
        #endif
    }

    /// 设置页顶部概览卡片，说明当前页面的主要设置范围并建立稳定视觉层级。
    private var settingsHero: some View {
        HStack(spacing: 18) {
            Image(systemName: "slider.horizontal.3")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 56, height: 56)
                .background(
                    LinearGradient(
                        colors: [KanataTheme.accent, KanataTheme.accentStrong],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
            VStack(alignment: .leading, spacing: 5) {
                Text("按你的观看方式调整 Kanata")
                    .font(.title3.weight(.bold))
                Text("外观、弹幕、字幕、同步和账户集中管理；敏感凭据仅保存在设备钥匙串。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .kanataGlassSurface(cornerRadius: 22, isElevated: true)
    }

    /// 返回设置表单在当前平台使用的水平安全留白。
    private var settingsHorizontalMargin: CGFloat {
        #if os(tvOS)
        32
        #else
        16
        #endif
    }

    /// 生成设置行统一的图标与文本标签，保证开关和按钮左缘一致。
    /// - Parameters:
    ///   - title: 设置项名称。
    ///   - symbol: SF Symbol 名称。
    /// - Returns: 使用固定图标宽度的标签。
    private func settingsLabel(_ title: String, symbol: String) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: symbol)
                .frame(width: 24)
                .foregroundStyle(settings.accentTheme.accent)
        }
    }

    /// 显示各平台在总开关下的生效状态，并只修改对应平台的选择。
    private func publicSourceBinding(_ keyPath: ReferenceWritableKeyPath<AppSettings, Bool>) -> Binding<Bool> {
        Binding(
            get: { settings.builtInPublicSourcesEnabled && settings[keyPath: keyPath] },
            set: { settings[keyPath: keyPath] = $0 }
        )
    }

    /// 记录版本号连续点击次数，并在达到要求时开放完整功能。
    private func registerVersionTap() {
        guard !settings.isFullFeatureAccessEnabled else { return }
        versionTapCount += 1
        guard versionTapCount >= 15 else { return }
        versionTapCount = 0
        if settings.enableFullFeatureAccess() {
            isShowingFeatureAccessNotice = true
        }
    }

    /// 返回当前 App 的市场版本与构建号。
    private var appVersionLabel: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "-"
        return "\(version) (\(build))"
    }

    /// 项目公开源代码仓库地址。
    private var openSourceURL: URL {
        URL(string: "https://github.com/ZanwingMak/Kanata")!
    }

    #if os(iOS)
    /// 调用系统接口切换 App 图标，并在设置页同步展示结果。
    /// - Parameter choice: 用户选择的主图标或备用图标。
    private func applyAppIcon(_ choice: KanataAppIconChoice) {
        guard UIApplication.shared.supportsAlternateIcons,
              selectedIconName != choice.alternateName,
              !isChangingIcon else { return }
        isChangingIcon = true
        UIApplication.shared.setAlternateIconName(choice.alternateName) { error in
            Task { @MainActor in
                isChangingIcon = false
                if let error {
                    iconResult = "图标切换失败：\(error.localizedDescription)"
                } else {
                    selectedIconName = choice.alternateName
                    iconResult = "已切换为“\(choice.title)”图标"
                }
            }
        }
    }
    #endif

    /// 构建弹幕缓存与导入文件的存储管理分区。
    private var storageSection: some View {
        @Bindable var settings = settings
        return Section("弹幕存储") {
            #if os(tvOS)
            Menu {
                ForEach([100, 250, 500, 1_024], id: \.self) { limit in
                    Button {
                        settings.onlineDanmakuCacheLimitMB = limit
                    } label: {
                        if settings.onlineDanmakuCacheLimitMB == limit {
                            Label(cacheLimitLabel(limit), systemImage: "checkmark")
                        } else {
                            Text(cacheLimitLabel(limit))
                        }
                    }
                }
            } label: {
                LabeledContent("在线缓存上限", value: cacheLimitLabel(settings.onlineDanmakuCacheLimitMB))
            }
            #else
            Picker("在线缓存上限", selection: $settings.onlineDanmakuCacheLimitMB) {
                Text("100 MB").tag(100)
                Text("250 MB").tag(250)
                Text("500 MB").tag(500)
                Text("1 GB").tag(1_024)
            }
            #endif
            LabeledContent("在线缓存") {
                Text(storageLabel(onlineCacheUsage))
                    .foregroundStyle(.secondary)
            }
            LabeledContent("导入弹幕") {
                Text(storageLabel(localDanmakuUsage))
                    .foregroundStyle(.secondary)
            }
            Button("清除在线缓存", role: .destructive) {
                requestStorageClear(.onlineCache, hasFiles: onlineCacheUsage.fileCount > 0)
            }
            Button("删除全部导入弹幕", role: .destructive) {
                requestStorageClear(.importedDanmaku, hasFiles: localDanmakuUsage.fileCount > 0)
            }
            if let storageResult {
                Text(storageResult).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    /// 把缓存容量选项显示为不截断的短标签。
    /// - Parameter limit: 缓存上限，单位为 MB。
    /// - Returns: 面板中的容量文案。
    private func cacheLimitLabel(_ limit: Int) -> String {
        limit == 1_024 ? "1 GB" : "\(limit) MB"
    }

    /// 把存储统计拼成稳定的简短文案。
    /// - Parameter usage: 文件数量与字节数统计。
    /// - Returns: “N 个 · 容量”格式。
    private func storageLabel(_ usage: DanmakuStorageUsage) -> String {
        "\(usage.fileCount) 个 · \(formatBytes(usage.totalBytes))"
    }

    /// 允许电视遥控器聚焦清理入口；空目录直接给出结果，有内容时再请求确认。
    private func requestStorageClear(_ target: ClearTarget, hasFiles: Bool) {
        if hasFiles {
            clearTarget = target
        } else {
            storageResult = target == .onlineCache ? "当前没有在线缓存" : "当前没有导入弹幕"
        }
    }

    /// 渲染单个弹幕来源的可用状态与延迟。
    /// - Parameter source: 网关返回的来源状态。
    /// - Returns: 设置页中的状态行。
    private func sourceStatusRow(_ source: SourceStatus) -> some View {
        HStack {
            Circle()
                .fill(source.available ? .green : .orange)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text(source.id.displayName)
                if let error = source.lastError {
                    Text(error).font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                } else if source.requiresCredential && !source.hasCredential {
                    Text("需要登录后获取完整弹幕")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let latency = source.avgLatencyMs {
                Text(String(format: "%.0fms", latency))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// 测试网关连通性并拉取源状态
    private func testConnection() async {
        if settings.gatewayURLString.localizedCaseInsensitiveContains("kanata") {
            testResult = "功能已解锁"
            if settings.enableFullFeatureAccess() {
                versionTapCount = 0
                isShowingFeatureAccessNotice = true
            }
            return
        }
        guard let client = settings.makeClient() else {
            testResult = "网关地址格式不正确"
            return
        }
        isTesting = true
        defer { isTesting = false }
        let startedAt = Date()
        do {
            _ = try await client.health()
            sources = try await client.sources()
            let elapsed = Int(Date().timeIntervalSince(startedAt) * 1000)
            let usable = sources.filter(\.available).count
            testResult = "连接成功 · \(elapsed)ms · \(usable)/\(sources.count) 个源可用"
        } catch let error as GatewayError {
            testResult = "连接失败：\(error.errorMessage)"
        } catch {
            testResult = "连接失败：\(error.localizedDescription)"
        }
    }

    /// 检查无需网关的内置弹幕来源是否可访问。
    private func testBuiltInSource() async {
        guard !isTestingBuiltInSource else { return }
        let bilibiliClient = settings.makeBuiltInBilibiliClient()
        let publicClient = settings.makeBuiltInPublicDanmakuClient()
        guard bilibiliClient != nil || publicClient != nil else {
            builtInSourceResult = "内置来源已关闭"
            return
        }
        isTestingBuiltInSource = true
        defer { isTestingBuiltInSource = false }
        let startedAt = Date()
        var statuses: [String] = []
        if let bilibiliClient {
            statuses.append("哔哩哔哩\(await bilibiliClient.health() ? "可用" : "失败")")
        }
        if let publicClient {
            let health = await publicClient.health()
            if settings.builtInIqiyiEnabled {
                statuses.append("爱奇艺\(health[.iqiyi] == true ? "可用" : "失败")")
            }
            if settings.builtInQQEnabled {
                statuses.append("腾讯视频\(health[.qq] == true ? "可用" : "失败")")
            }
            if settings.builtInBahamutEnabled {
                statuses.append("巴哈姆特\(health[.bahamut] == true ? "可用" : "失败")")
            }
            if settings.builtInAcfunEnabled {
                statuses.append("AcFun\(health[.acfun] == true ? "可用" : "失败")")
            }
            if settings.builtInYoukuEnabled {
                statuses.append("优酷\(health[.youku] == true ? "可用" : "失败")")
            }
        }
        let elapsed = Int(Date().timeIntervalSince(startedAt) * 1_000)
        builtInSourceResult = "\(statuses.joined(separator: " · ")) · \(elapsed)ms"
    }

    /// 使用用户填写的 AppID 与 AppSecret 检查弹弹play开放平台渠道。
    private func testDandanplayChannel() async {
        guard !isTestingDandanplayChannel else { return }
        guard settings.hasDandanplayConfiguration else {
            dandanplayChannelResult = "请先填写完整的 AppID 与 AppSecret"
            return
        }
        settings.dandanplayChannelEnabled = true
        guard let client = settings.makeDandanplayChannelClient() else {
            settings.dandanplayChannelEnabled = false
            dandanplayChannelResult = "弹弹play渠道配置不完整"
            return
        }
        isTestingDandanplayChannel = true
        defer { isTestingDandanplayChannel = false }
        let startedAt = Date()
        let available = await client.health()
        let elapsed = Int(Date().timeIntervalSince(startedAt) * 1_000)
        settings.dandanplayChannelEnabled = available
        dandanplayChannelResult = available
            ? "连接成功 · \(elapsed)ms · 渠道已启用"
            : "连接失败 · 请检查 AppID、AppSecret 与开放平台额度"
    }

    /// 检查用户配置的聚合弹幕服务能否返回候选分集。
    private func testCompatibleDanmaku() async {
        guard !isTestingCompatibleDanmaku else { return }
        guard let client = settings.makeCompatibleDanmakuClient() else {
            compatibleDanmakuResult = "请填写有效的 HTTP 或 HTTPS 服务地址"
            return
        }
        isTestingCompatibleDanmaku = true
        defer { isTestingCompatibleDanmaku = false }
        compatibleDanmakuResult = await client.health()
            ? "连接成功，已加入弹幕搜索"
            : "连接失败，请检查服务地址及令牌路径"
    }

    /// 导入可选 Cookie 后，通过网关校验 B 站登录态。
    private func verifyBilibiliCredential() async {
        if !bilibiliCookieInput.isEmpty,
           !settings.importBilibiliCookie(bilibiliCookieInput) {
            bilibiliResult = "Cookie 中未找到有效的 SESSDATA"
            return
        }
        isVerifyingBilibili = true
        defer { isVerifyingBilibili = false }
        if let directClient = settings.makeBuiltInBilibiliClient() {
            do {
                let result = try await directClient.verifyCredential()
                if result.valid {
                    bilibiliCookieInput = ""
                    bilibiliResult = result.displayName.map { "登录有效 · \($0)" } ?? "登录有效"
                } else {
                    bilibiliResult = "凭证无效：\(result.message ?? "请重新获取 Cookie")"
                }
            } catch {
                bilibiliResult = "校验失败：\(error.localizedDescription)"
            }
            return
        }
        guard let client = settings.makeClient() else {
            bilibiliResult = "请启用内置来源或填写有效的网关地址"
            return
        }
        do {
            let result = try await client.verifyCredential(source: .bilibili)
            if result.valid {
                bilibiliCookieInput = ""
                bilibiliResult = result.displayName.map { "登录有效 · \($0)" } ?? "登录有效"
            } else {
                bilibiliResult = "凭证无效：\(result.message ?? "请重新获取 Cookie")"
            }
        } catch let error as GatewayError {
            bilibiliResult = "校验失败：\(error.errorMessage)"
        } catch {
            bilibiliResult = "校验失败：\(error.localizedDescription)"
        }
    }

    /// 刷新在线缓存与用户导入弹幕的空间统计。
    private func refreshStorageUsage() async {
        onlineCacheUsage = await space.cache.usage()
        localDanmakuUsage = await space.localDanmaku.usage()
    }

    /// 应用新的在线缓存容量上限并立即裁剪旧文件。
    private func applyCacheLimit(_ megabytes: Int) async {
        do {
            try await space.cache.trim(to: Int64(megabytes) * 1024 * 1024)
            await refreshStorageUsage()
            storageResult = "缓存上限已更新"
        } catch {
            storageResult = "无法调整缓存：\(error.localizedDescription)"
        }
    }

    /// 根据用户确认清理在线缓存或全部导入弹幕。
    private func clearConfirmedData(_ target: ClearTarget?) async {
        do {
            switch target {
            case .onlineCache:
                try await space.cache.removeAll()
                storageResult = "在线缓存已清除"
            case .importedDanmaku:
                try await space.localDanmaku.removeAll()
                storageResult = "导入弹幕已全部删除"
            case .bilibiliCredential:
                settings.clearBilibiliCredential()
                bilibiliCookieInput = ""
                bilibiliResult = "B 站登录凭证已清除"
            case nil:
                return
            }
            await refreshStorageUsage()
        } catch {
            storageResult = "清理失败：\(error.localizedDescription)"
        }
    }

    /// 把字节数格式化为适合设置页显示的容量文本。
    private func formatBytes(_ bytes: Int64) -> String {
        if bytes == 0 { return "0 KB" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    /// 返回当前清理操作对应的不可逆影响说明。
    private var clearConfirmationMessage: String {
        switch clearTarget {
        case .importedDanmaku:
            "所有视频关联的用户导入弹幕都会被删除，此操作无法撤销。"
        case .onlineCache:
            "只清除可重新下载的在线弹幕，不影响用户导入文件。"
        case .bilibiliCredential:
            "凭证会从本机 Keychain 删除，之后将以匿名状态访问 B 站。"
        case nil:
            ""
        }
    }
}

/// 官方资源入口统一维护，避免两端的官网、政策和下载地址不一致。
private enum KanataAppResource: String, CaseIterable, Identifiable {
    case website, appStore, privacy, terms, testFlight

    var id: String { rawValue }

    var title: String {
        switch self {
        case .website: "Kanata 官网"
        case .appStore: "App Store 商店页面"
        case .privacy: "隐私政策"
        case .terms: "服务条款"
        case .testFlight: "TestFlight 公开测试"
        }
    }

    var detail: String {
        switch self {
        case .website: "应用介绍、使用帮助与最新信息"
        case .appStore: "查看商店介绍、下载与更新"
        case .privacy: "了解数据存储、同步和隐私选择"
        case .terms: "了解使用规则与第三方服务说明"
        case .testFlight: "加入公测，体验新版本并反馈问题"
        }
    }

    var symbol: String {
        switch self {
        case .website: "globe"
        case .appStore: "bag"
        case .privacy: "hand.raised"
        case .terms: "doc.text"
        case .testFlight: "airplane"
        }
    }

    var url: URL {
        let address = switch self {
        case .website: "https://zanwingmak.github.io/Kanata/"
        case .appStore: "https://apps.apple.com/app/id6806893112"
        case .privacy: "https://zanwingmak.github.io/Kanata/privacy.html"
        case .terms: "https://zanwingmak.github.io/Kanata/terms.html"
        case .testFlight: "https://testflight.apple.com/join/YbbZrdgv"
        }
        return URL(string: address)!
    }
}

/// Apple TV 没有网页浏览器，通过二维码和可读地址打开官方资源。
private struct KanataResourceQRCodeView: View {
    let resource: KanataAppResource
    @Environment(\.dismiss) private var dismiss
    @State private var qrCode: UIImage?

    var body: some View {
        NavigationStack {
            HStack(spacing: 64) {
                VStack(alignment: .leading, spacing: 24) {
                    Label(resource.title, systemImage: resource.symbol)
                        .font(.title2.bold())
                    Text(resource.detail).foregroundStyle(.secondary)
                    Text("用手机相机扫描二维码，即可打开对应页面。")
                        .font(.callout)
                    Text(resource.url.absoluteString)
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if resource == .appStore {
                        Text("若当前地区尚未开放商店页面，可先使用 TestFlight 公测入口。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: 540, alignment: .leading)
                if let qrCode {
                    Image(uiImage: qrCode)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 340, height: 340)
                        .padding(24)
                        .background(.white, in: RoundedRectangle(cornerRadius: 18))
                        .accessibilityLabel("\(resource.title)二维码")
                } else {
                    Text("可在手机浏览器输入左侧地址打开页面。")
                        .frame(width: 340, height: 340)
                }
            }
            .padding(48)
            .kanataGlassSurface(cornerRadius: 28)
            .padding(48)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { KanataAmbientBackground() }
            .navigationTitle(resource.title)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .buttonStyle(KanataSecondaryButtonStyle())
                }
            }
            .task { qrCode = KanataQRCodeRenderer.image(from: resource.url.absoluteString) }
            #if os(tvOS)
            .onExitCommand { dismiss() }
            #endif
        }
    }
}

#if os(iOS)
/// 设置页可选择的系统 App 图标；nil 表示主图标。
private struct KanataAppIconChoice: Identifiable {
    let alternateName: String?
    let previewName: String
    let title: String

    var id: String { alternateName ?? "AppIcon" }

    static let all = [
        KanataAppIconChoice(
            alternateName: nil,
            previewName: "AppIconPreviewDefault",
            title: "星河"
        ),
        KanataAppIconChoice(
            alternateName: "AppIconAurora",
            previewName: "AppIconPreviewAurora",
            title: "极光"
        ),
        KanataAppIconChoice(
            alternateName: "AppIconSunset",
            previewName: "AppIconPreviewSunset",
            title: "落日"
        ),
    ]
}
#endif
