import KanataCore
import Foundation
import SwiftUI
#if os(iOS)
import SafariServices
#endif
import UIKit
import UniformTypeIdentifiers

/// 将 WebDAV 媒体目录接在服务基础路径之后，避免以斜杠开头的目录覆盖反向代理路径。
/// - Parameters:
///   - server: 包含可选基础路径的服务地址。
///   - rootPath: 服务内的媒体起始目录。
/// - Returns: 可用于浏览或测试的完整目录地址。
func webDAVDirectoryURL(server: URL, rootPath: String) -> URL {
    let directory = rootPath.trimmingCharacters(in: .whitespacesAndNewlines)
        .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    return server.appendingPathComponent(directory, isDirectory: true)
}

/// 媒体源表单的非敏感草稿；避免 Apple TV 误触返回后重复输入。
private struct MediaSourceConnectionDraft: Codable {
    var name = ""
    var server = ""
    var rootPath = "/"
    var username = ""
}

/// 只持久化服务器等非敏感字段，密码、令牌与验证码绝不写入 UserDefaults。
private struct MediaSourceDraftStore: Sendable {
    let storage: MediaStorage
    /// 读取指定类型上次未完成的连接草稿。
    /// - Parameter kind: 媒体源类型。
    /// - Returns: 已保存草稿；不存在时返回空草稿。
    func load(for kind: MediaSourceKind) -> MediaSourceConnectionDraft {
        guard let data: Data = storage.value(forKey: key(for: kind)),
              let value = try? JSONDecoder().decode(MediaSourceConnectionDraft.self, from: data) else {
            return MediaSourceConnectionDraft()
        }
        return value
    }

    /// 保存指定类型的非敏感连接草稿。
    /// - Parameters:
    ///   - draft: 当前表单内容。
    ///   - kind: 媒体源类型。
    func save(_ draft: MediaSourceConnectionDraft, for kind: MediaSourceKind) {
        guard let data = try? JSONEncoder().encode(draft) else { return }
        storage.set(data, forKey: key(for: kind))
    }

    /// 连接成功后清除该类型草稿。
    /// - Parameter kind: 媒体源类型。
    func clear(for kind: MediaSourceKind) {
        storage.removeObject(forKey: key(for: kind))
    }

    /// 返回媒体源类型隔离的存储键。
    /// - Parameter kind: 媒体源类型。
    /// - Returns: UserDefaults 键。
    private func key(for kind: MediaSourceKind) -> String {
        "mediaSource.connectionDraft.\(kind.rawValue)"
    }
}

/// 统一媒体源入口，展示历史连接并支持添加四类网络媒体源。
struct MediaSourceSheet: View {
    let onAdd: ([LibraryItem]) -> Void
    let onImport: ([LibraryItem]) -> Void
    let onReturnHome: () -> Void
    let onSourcesChanged: () -> Void
    let usesParentNavigation: Bool
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    let space: MediaSpace
    @State private var profiles: [MediaSourceProfile]
    @State private var browsingProfile: MediaSourceProfile?
    @State private var editingProfile: MediaSourceProfile?
    @State private var isImportingFolder = false
    @State private var importError: String?
    @State private var pendingImport: MediaImportDraft?

    /// 创建媒体源入口；Apple TV 从首页连接卡片进入时仍保留连接列表作为返回层级。
    /// - Parameters:
    ///   - onAdd: 无需导入预览的单视频添加回调。
    ///   - onImport: 经过确认导入页的媒体条目回调。
    ///   - onReturnHome: 导入完成后返回媒体库首页的回调。
    ///   - onSourcesChanged: 历史媒体源变化后的刷新回调。
    ///   - usesParentNavigation: 是否由外层 NavigationStack 管理返回层级。
    ///   - initiallyBrowsingProfile: 首次进入时要打开的已有连接。
    ///   - initiallyEditingProfile: 首次进入时要修改的失效连接。
    init(
        space: MediaSpace,
        onAdd: @escaping ([LibraryItem]) -> Void,
        onImport: @escaping ([LibraryItem]) -> Void,
        onReturnHome: @escaping () -> Void,
        onSourcesChanged: @escaping () -> Void,
        usesParentNavigation: Bool = false,
        initiallyBrowsingProfile: MediaSourceProfile? = nil,
        initiallyEditingProfile: MediaSourceProfile? = nil
    ) {
        self.space = space
        _profiles = State(initialValue: space.profiles.load())
        self.onAdd = onAdd
        self.onImport = onImport
        self.onReturnHome = onReturnHome
        self.onSourcesChanged = onSourcesChanged
        self.usesParentNavigation = usesParentNavigation
        _browsingProfile = State(initialValue: initiallyBrowsingProfile)
        _editingProfile = State(initialValue: initiallyEditingProfile)
    }

    @ViewBuilder
    var body: some View {
        if usesParentNavigation {
            content
        } else {
            NavigationStack { content }
        }
    }

    /// 构建可由弹窗或独立导航页面共同复用的媒体源列表。
    private var content: some View {
        Group {
        #if os(tvOS)
        tvSourcePicker
        #else
        List {
                Section {
                    mediaSourceHero
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())

                #if os(tvOS)
                Section("手机辅助配置") {
                    NavigationLink {
                        TVMediaSourcePairingView(space: space, onSaved: reloadProfiles)
                    } label: {
                        sourceLabel(
                            "扫码在手机上配置",
                            detail: "同一 Wi‑Fi 下用手机浏览器填写地址、账号与密码",
                            symbol: "qrcode.viewfinder"
                        )
                    }
                    .kanataTVFocus(cornerRadius: 14)
                }
                #endif
                if !profiles.isEmpty {
                    Section("最近使用") {
                        ForEach(profiles) { profile in
                            HStack(spacing: 10) {
                                Button {
                                    browsingProfile = profile
                                } label: {
                                    sourceLabel(
                                        profile.name,
                                        detail: historyDetail(profile),
                                        symbol: profile.kind.symbol
                                    )
                                    .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .kanataTVFocus(cornerRadius: 14)
                                Menu {
                                    Button {
                                        editingProfile = profile
                                    } label: {
                                        Label("编辑连接", systemImage: "pencil")
                                    }
                                    Button(role: .destructive) {
                                        space.profiles.remove(profile)
                                        reloadProfiles()
                                    } label: {
                                        Label("删除登录记录", systemImage: "trash")
                                    }
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 38, height: 38)
                                        .background(KanataTheme.surface, in: Circle())
                                        .contentShape(Circle())
                                }
                                .kanataTVFocus(cornerRadius: 19)
                                .accessibilityLabel("管理 \(profile.name)")
                            }
                        }
                    }
                }

                Section("添加视频") {
                    NavigationLink {
                        DirectMediaSourceView { finish([$0]) }
                    } label: {
                        sourceLabel("网络直链 / HLS", detail: "HTTP、HTTPS、m3u8", symbol: "link")
                    }
                    .kanataTVFocus(cornerRadius: 14)
                    #if !os(tvOS)
                    Button {
                        isImportingFolder = true
                    } label: {
                        sourceLabel(
                            "文件夹 / SMB",
                            detail: "通过系统文件 App 选择本机、iCloud 或已连接的 SMB 目录",
                            symbol: "folder.badge.plus"
                        )
                    }
                    .buttonStyle(.plain)
                    #endif
                    ForEach(MediaSourceKind.allCases) { kind in
                        NavigationLink {
                            MediaSourceConnectionView(
                                kind: kind,
                                onSaved: { _ in reloadProfiles() },
                                onAdd: onImport,
                                onReturnHome: onReturnHome
                            )
                        } label: {
                            sourceLabel(kind.title, detail: sourceDetail(kind), symbol: kind.symbol)
                        }
                        .kanataTVFocus(cornerRadius: 14)
                    }
                }

                Section {
                    Text("服务器、用户名和最近目录会保留为历史记录；密码与令牌只存放在本机 Keychain。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
        }
        #endif
        }
        .tint(settings.accentTheme.accent)
        .kanataFormBackground()
        .contentMargins(.horizontal, sourceListHorizontalMargin, for: .scrollContent)
        #if os(tvOS)
        .listStyle(.plain)
        #else
        .listStyle(.insetGrouped)
        #endif
        #if os(tvOS)
        .toolbar(.hidden, for: .navigationBar)
        #else
        .navigationTitle("添加媒体源")
        #endif
        .kanataInlineNavigationTitle()
        .navigationDestination(item: $browsingProfile) { profile in
            MediaSourceChannelView(
                profile: profile,
                onAdd: onImport,
                onReturnHome: onReturnHome
            )
        }
        .navigationDestination(item: $editingProfile) { profile in
            MediaSourceConnectionView(
                kind: profile.kind,
                existingProfile: profile,
                onSaved: { _ in reloadProfiles() },
                onAdd: onImport,
                onReturnHome: onReturnHome
            )
        }
        .toolbar {
            if !usesParentNavigation {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .kanataToolbarTextButton()
                }
            }
        }
        .kanataFileImporter(
            isPresented: $isImportingFolder,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false,
            onCompletion: importFolder
        )
        .alert(
            "文件夹导入失败",
            isPresented: Binding(
                get: { importError != nil },
                set: { if !$0 { importError = nil } }
            )
        ) {
            Button("好") { importError = nil }
        } message: {
            Text(importError ?? "")
        }
        .kanataModal(item: $pendingImport) { draft in
            MediaImportPreview(
                draft: draft,
                presentsSourceCompletion: true,
                onConfirm: onImport,
                onReturnHome: onReturnHome
            )
        }
    }

    #if os(tvOS)
    /// 添加媒体源使用清晰的服务卡片，常用连接与新建入口不再混排。
    private var tvSourcePicker: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("添加媒体源").font(.system(size: 48, weight: .semibold)).padding(.bottom, 14)
                if !profiles.isEmpty {
                    Text("已有连接").font(.system(size: 30, weight: .semibold))
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 18) {
                        ForEach(profiles) { profile in
                            Button { browsingProfile = profile } label: {
                                tvSourceTile(profile.name, detail: historyDetail(profile), symbol: profile.kind.symbol)
                            }
                            .kanataTVFocus(cornerRadius: 18)
                            .contextMenu {
                                Button("编辑连接", systemImage: "pencil") { editingProfile = profile }
                                Button("删除登录记录", systemImage: "trash", role: .destructive) {
                                    space.profiles.remove(profile)
                                    reloadProfiles()
                                }
                            }
                        }
                    }
                    Text("添加新连接").font(.system(size: 30, weight: .semibold))
                }
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 18) {
                    NavigationLink {
                        TVMediaSourcePairingView(space: space, onSaved: reloadProfiles)
                    } label: {
                        tvSourceTile("用手机配置", detail: "扫描二维码，在手机上填写连接信息", symbol: "qrcode")
                    }
                    .kanataTVFocus(cornerRadius: 18)
                    NavigationLink {
                        DirectMediaSourceView { finish([$0]) }
                    } label: {
                        tvSourceTile("网络直链 / HLS", detail: "HTTP、HTTPS、m3u8", symbol: "link")
                    }
                    .kanataTVFocus(cornerRadius: 18)
                    ForEach(MediaSourceKind.allCases) { kind in
                        NavigationLink {
                            MediaSourceConnectionView(
                                kind: kind, onSaved: { _ in reloadProfiles() },
                                onAdd: onImport, onReturnHome: onReturnHome
                            )
                        } label: {
                            tvSourceTile(kind.title, detail: sourceDetail(kind), symbol: kind.symbol)
                        }
                        .kanataTVFocus(cornerRadius: 18)
                    }
                }
                .focusSection()
                Text(space.isPrivate ? "仅在隐私空间显示。服务器仍可能保留访问记录。" : "密码与访问令牌仅保存在当前设备的钥匙串。")
                    .font(.system(size: 23)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 80)
            .padding(.vertical, 36)
        }
        .scrollIndicators(.hidden)
    }

    /// 统一连接卡片的内容尺寸与行距，给长服务说明留足空间。
    private func tvSourceTile(_ title: String, detail: String, symbol: String) -> some View {
        HStack(spacing: 24) {
            Image(systemName: symbol)
                .font(.system(size: 32, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.system(size: 31, weight: .semibold)).lineLimit(1)
                Text(detail).font(.system(size: 24)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, minHeight: 136, alignment: .leading)
        .padding(.horizontal, 28)
        .background(KanataTheme.surface, in: RoundedRectangle(cornerRadius: 16))
    }
    #endif

    /// 媒体源入口顶部说明卡，清晰区分直链、本地目录和媒体服务器三类入口。
    private var mediaSourceHero: some View {
        HStack(spacing: 18) {
            Image(systemName: "play.rectangle.on.rectangle")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 58, height: 58)
                .background(
                    LinearGradient(
                        colors: [KanataTheme.accent, KanataTheme.accentStrong],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
            VStack(alignment: .leading, spacing: 5) {
                Text("连接你的媒体")
                    .font(.title3.weight(.bold))
                Text(space.isPrivate ? "这里添加的媒体源仅在隐私空间显示。服务器仍可能保留访问记录。" : "添加直链、文件目录或媒体服务器。密码和令牌保存在本机钥匙串。")
                    .lineSpacing(3)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(20)
        .kanataGlassSurface(cornerRadius: 22, isElevated: true)
    }

    /// 返回媒体源入口在当前平台使用的水平留白。
    private var sourceListHorizontalMargin: CGFloat {
        #if os(tvOS)
        0
        #else
        16
        #endif
    }

    /// 生成带说明的媒体来源列表标签。
    /// - Parameters:
    ///   - title: 来源名称。
    ///   - detail: 能力说明。
    ///   - symbol: SF Symbol 名称。
    /// - Returns: 统一样式的标签视图。
    private func sourceLabel(_ title: String, detail: String, symbol: String) -> some View {
        KanataRowLabel(
            title: title,
            detail: detail,
            symbol: symbol,
            tint: settings.accentTheme.accent
        )
    }

    /// 返回媒体源在添加列表中的能力说明。
    /// - Parameter kind: 媒体源类型。
    /// - Returns: 一行简短说明。
    private func sourceDetail(_ kind: MediaSourceKind) -> String {
        switch kind {
        case .webDAV: "浏览目录、单文件或整目录合集"
        case .jellyfin: "按媒体库、剧集与文件夹浏览"
        case .emby: "按媒体库、剧集与文件夹浏览"
        case .plex: "浏览电影、剧集和媒体库分区"
        case .synology: "登录 DSM，浏览 File Station 视频"
        }
    }

    /// 生成最近使用媒体源的紧凑说明，保留类型、主机与可选账号。
    /// - Parameter profile: 已保存的媒体源。
    /// - Returns: 不重复显示名称且适合两行列表的说明。
    private func historyDetail(_ profile: MediaSourceProfile) -> String {
        let host = profile.serverURL?.host ?? profile.serverURLString
        let endpoint = profile.username.isEmpty ? host : "\(profile.username) · \(host)"
        return "\(profile.kind.title) · \(endpoint)"
    }

    /// 把选中的单个视频或合集交给首页，并保留当前流程供用户决定是否继续添加。
    /// - Parameter items: 已带来源和合集信息的媒体条目。
    private func finish(_ items: [LibraryItem]) {
        guard !items.isEmpty else { return }
        onAdd(items)
    }

    /// 重新读取媒体源历史并通知首页刷新频道。
    private func reloadProfiles() {
        profiles = space.profiles.load()
        onSourcesChanged()
    }

    /// 递归读取系统文件选择器返回的目录并生成按第一层子目录分组的导入预览。
    /// - Parameter result: 目录选择结果；已连接的 SMB 会由系统文件提供器暴露。
    private func importFolder(_ result: Result<[URL], Error>) {
        do {
            guard let root = try result.get().first else { return }
            let accessing = root.startAccessingSecurityScopedResource()
            defer { if accessing { root.stopAccessingSecurityScopedResource() } }
            if space.isPrivate && space.isSharedDocument(root) {
                importError = "Kanata 文件夹会自动加入普通媒体库，请选择其他目录。"
                return
            }
            let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey]
            guard let enumerator = FileManager.default.enumerator(
                at: root,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else {
                throw MediaSourceError.invalidResponse
            }
            let videos = enumerator.compactMap { value -> URL? in
                guard let url = value as? URL,
                      Self.isVideoFile(url) else { return nil }
                return url
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .prefix(2_000)
            guard !videos.isEmpty else {
                importError = "该目录中没有找到支持的视频文件"
                return
            }
            let title = root.lastPathComponent.removingPercentEncoding ?? root.lastPathComponent
            let grouped = Dictionary(grouping: videos) { url in
                Self.relativeGroupName(for: url, root: root) ?? title
            }
            let items = grouped.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }).flatMap { groupTitle in
                let groupVideos = (grouped[groupTitle] ?? []).sorted {
                    $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
                }
                let collectionID = "folder:\(root.standardizedFileURL.absoluteString)#\(groupTitle)"
                return groupVideos.enumerated().compactMap { offset, url in
                    LibraryItem(
                        url: url,
                        collectionID: collectionID,
                        collectionTitle: groupTitle,
                        collectionIndex: offset + 1
                    )
                }
            }
            guard !items.isEmpty else {
                importError = "系统没有授予该目录的持久访问权限，请重新选择"
                return
            }
            pendingImport = MediaImportDraft(
                title: title,
                items: items,
                prefersMergedCollection: grouped.count == 1
            )
        } catch {
            importError = error.localizedDescription
        }
    }

    /// 判断文件扩展名是否属于本地播放器支持范围。
    /// - Parameter url: 文件提供器返回的文件 URL。
    /// - Returns: 常见视频格式时返回 true。
    private static func isVideoFile(_ url: URL) -> Bool {
        ["mp4", "m4v", "mov", "mkv", "webm", "avi", "ts", "m2ts", "mts", "flv",
         "mpg", "mpeg", "vob", "wmv", "ogv", "3gp", "3g2", "mxf", "rm", "rmvb"]
            .contains(url.pathExtension.lowercased())
    }

    /// 返回视频相对所选根目录的第一层分组名称。
    /// - Parameters:
    ///   - url: 扫描到的视频文件。
    ///   - root: 用户选择的根目录。
    /// - Returns: 第一层子目录名；根目录直放文件时返回 nil。
    private static func relativeGroupName(for url: URL, root: URL) -> String? {
        let rootCount = root.standardizedFileURL.pathComponents.count
        let relative = Array(url.standardizedFileURL.pathComponents.dropFirst(rootCount))
        guard relative.count > 1 else { return nil }
        return relative[0].removingPercentEncoding ?? relative[0]
    }
}

/// 添加普通 HTTP(S) 视频或 HLS 直链。
struct DirectMediaSourceView: View {
    let onAdd: (LibraryItem) -> Void
    @Environment(AppSettings.self) private var settings
    @State private var name = ""
    @State private var urlString = ""
    @State private var errorMessage: String?
    @State private var pendingUnlockedItem: LibraryItem?
    @State private var isShowingFeatureAccessNotice = false

    /// 名称或地址中是否包含完整功能触发词。
    private var containsAccessKeyword: Bool {
        name.localizedCaseInsensitiveContains("kanata")
            || urlString.localizedCaseInsensitiveContains("kanata")
    }

    var body: some View {
        Form {
            Section("视频地址") {
                TextField("名称（可选）", text: $name)
                TextField("https://…/video.mp4 或 playlist.m3u8", text: $urlString)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                if let errorMessage {
                    Text(errorMessage).font(.caption).foregroundStyle(.red)
                }
            }
            Button {
                addVideo()
            } label: {
                Label("加入媒体库", systemImage: "plus.circle.fill")
            }
                .buttonStyle(KanataPrimaryButtonStyle())
                .disabled(
                    urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        && !containsAccessKeyword
                )
        }
        #if os(tvOS)
        .frame(maxWidth: 1260)
        .safeAreaInset(edge: .top, spacing: 36) {
            Text("网络直链").font(.system(size: 48, weight: .semibold))
        }
        .frame(maxWidth: .infinity)
        .toolbar(.hidden, for: .navigationBar)
        #else
        .navigationTitle("网络直链")
        #endif
        .kanataFormBackground()
        .kanataInlineNavigationTitle()
        .alert("功能已解锁", isPresented: $isShowingFeatureAccessNotice) {
            Button("好") {
                if let pendingUnlockedItem {
                    onAdd(pendingUnlockedItem)
                    self.pendingUnlockedItem = nil
                }
            }
        } message: {
            Text("完整功能与弹幕功能已开启。")
        }
    }

    /// 校验直链并创建媒体库条目。
    private func addVideo() {
        let value = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = URL(string: value).flatMap { candidate in
            ["http", "https"].contains(candidate.scheme?.lowercased()) ? candidate : nil
        }
        if containsAccessKeyword, settings.enableFullFeatureAccess() {
            pendingUnlockedItem = url.map {
                LibraryItem(remoteURL: $0, name: name, sourceName: "网络直链")
            }
            errorMessage = nil
            isShowingFeatureAccessNotice = true
            return
        }
        guard let url else {
            errorMessage = "请输入有效的 HTTP 或 HTTPS 地址"
            return
        }
        onAdd(LibraryItem(remoteURL: url, name: name, sourceName: "网络直链"))
    }
}

/// 新媒体源登录界面；连接成功后直接切换到频道浏览器。
private struct MediaSourceConnectionView: View {
    @Environment(MediaSpace.self) private var space
    let kind: MediaSourceKind
    let existingProfile: MediaSourceProfile?
    let onSaved: (MediaSourceProfile) -> Void
    let onAdd: ([LibraryItem]) -> Void
    let onReturnHome: () -> Void
    @State private var name = ""
    @State private var serverScheme = "http"
    @State private var serverHost = ""
    @State private var serverPort = ""
    @State private var serverPath = ""
    @State private var rootPath = "/"
    @State private var username = ""
    @State private var password = ""
    @State private var otp = ""
    @State private var plexToken = ""
    @State private var profile: MediaSourceProfile?
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var isShowingPlexAuthorization = false
    @State private var plexLoginMode = PlexLoginMode.account

    /// Plex 支持的两种登录入口。
    private enum PlexLoginMode: String, CaseIterable, Identifiable {
        case account
        case token

        var id: String { rawValue }

        var title: String {
            switch self {
            case .account: "Plex 账号"
            case .token: "地址与 Token"
            }
        }
    }

    /// 创建新增或编辑媒体源表单；编辑时直接回填全部非敏感字段。
    /// - Parameters:
    ///   - kind: 媒体源类型。
    ///   - existingProfile: 要编辑的历史媒体源，nil 表示新增。
    ///   - onSaved: 保存完成回调。
    ///   - onAdd: 从频道加入媒体库的回调。
    ///   - onReturnHome: 完成导入后返回媒体库首页的回调。
    init(
        kind: MediaSourceKind,
        existingProfile: MediaSourceProfile? = nil,
        onSaved: @escaping (MediaSourceProfile) -> Void,
        onAdd: @escaping ([LibraryItem]) -> Void,
        onReturnHome: @escaping () -> Void
    ) {
        self.kind = kind
        self.existingProfile = existingProfile
        self.onSaved = onSaved
        self.onAdd = onAdd
        self.onReturnHome = onReturnHome
        guard let existingProfile else { return }
        _name = State(initialValue: existingProfile.name)
        _rootPath = State(initialValue: existingProfile.rootPath ?? "/")
        _username = State(initialValue: existingProfile.username)
        _plexLoginMode = State(initialValue: existingProfile.kind == .plex ? .token : .account)
        if let url = existingProfile.serverURL {
            _serverScheme = State(initialValue: url.scheme?.lowercased() == "https" ? "https" : "http")
            _serverHost = State(initialValue: url.host ?? "")
            _serverPort = State(initialValue: url.port.map(String.init) ?? "")
            _serverPath = State(initialValue: url.path == "/" ? "" : url.path)
        }
    }

    var body: some View {
        Group {
            if let profile {
                MediaSourceChannelView(
                    profile: profile,
                    onAdd: onAdd,
                    onReturnHome: onReturnHome
                )
            } else {
                connectionForm
                    #if os(tvOS)
                    .frame(maxWidth: 1340)
                    .frame(maxWidth: .infinity)
                    .background { KanataAmbientBackground() }
                    #endif
            }
        }
        .navigationTitle(profile?.name ?? (existingProfile == nil ? "添加 \(kind.title)" : "编辑 \(kind.title)"))
        .kanataInlineNavigationTitle()
        .onAppear { restoreDraft() }
        .onChange(of: name) { _, _ in saveDraft() }
        .onChange(of: serverScheme) { _, _ in saveDraft() }
        .onChange(of: serverHost) { _, _ in saveDraft() }
        .onChange(of: serverPort) { _, _ in saveDraft() }
        .onChange(of: serverPath) { _, _ in saveDraft() }
        .onChange(of: rootPath) { _, _ in saveDraft() }
        .onChange(of: username) { _, _ in saveDraft() }
        .kanataModal(isPresented: $isShowingPlexAuthorization) {
            PlexAuthorizationView { connection in
                let currentName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                name = currentName.isEmpty ? connection.serverName : currentName
                applyServerURL(connection.serverURL)
                plexToken = connection.token
                isShowingPlexAuthorization = false
                Task { await connect() }
            }
        }
    }

    /// 根据媒体源类型生成分步骤登录表单。
    private var connectionForm: some View {
        Form {
            if kind == .plex {
                Section("连接方式") {
                    Picker("登录模式", selection: $plexLoginMode) {
                        ForEach(PlexLoginMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text(plexLoginMode == .account
                        ? "登录 Plex 账号后自动发现服务器、测试连接并选择最快线路。"
                        : "仅在你已经知道服务器地址和 X-Plex-Token 时使用。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if kind != .plex || plexLoginMode == .token {
                Section("服务器地址") {
                    LabeledContent("显示名称") {
                        TextField("例如：客厅 NAS", text: $name)
                            .multilineTextAlignment(.trailing)
                    }
                    Picker("协议", selection: Binding(
                        get: { serverScheme },
                        set: { changeServerScheme($0) }
                    )) {
                        Text("HTTP").tag("http")
                        Text("HTTPS").tag("https")
                    }
                    .pickerStyle(.segmented)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("域名或 IP 地址")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        TextField("输入服务器域名或 IP 地址", text: $serverHost)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("端口")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        TextField(defaultPort, text: $serverPort)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.numberPad)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("基础路径（可选）")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        TextField(kind == .webDAV ? "例如 /dav" : "例如 /\(kind.rawValue)", text: $serverPath)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        Text("通常留空。服务部署在子路径时填写，例如 /dav。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if kind == .webDAV {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("媒体起始目录（可选）")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                            TextField("例如 /Movies", text: $rootPath)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            Text("填 / 从 WebDAV 根目录开始浏览。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Text("将连接到：\(serverPreview)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if kind == .plex, plexLoginMode == .account {
                Section {
                    Button {
                        isShowingPlexAuthorization = true
                    } label: {
                        Label("登录并自动发现服务器", systemImage: "person.crop.circle.badge.checkmark")
                    }
                    .buttonStyle(KanataPrimaryButtonStyle())
                    Text("Kanata 会优先测试局域网直连，其次远程直连，最后才使用 Plex Relay。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } else {
                Section("登录") {
                    if kind == .plex {
                        SecureField(existingProfile == nil ? "X-Plex-Token" : "留空沿用已保存 Token", text: $plexToken)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } else {
                        TextField(kind == .webDAV ? "用户名（可选）" : "用户名", text: $username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField(passwordPlaceholder, text: $password)
                        if kind == .synology {
                            TextField("两步验证码（如已开启）", text: $otp)
                                .textContentType(.oneTimeCode)
                                .keyboardType(.numberPad)
                        }
                    }
                }
                Section {
                    Button {
                        Task { await connect() }
                    } label: {
                        HStack {
                            Label("测试连接并保存", systemImage: "network.badge.shield.half.filled")
                            if isLoading { Spacer(); ProgressView() }
                        }
                    }
                    .buttonStyle(KanataPrimaryButtonStyle())
                    .disabled(serverHost.isEmpty || isLoading || (kind == .plex && !hasUsablePlexToken))
                    if serverHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("请先填写域名或 IP 地址")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red).font(.footnote)
            }
        }
        .kanataFormBackground()
    }

    /// 校验服务器和凭证，保存历史记录并进入频道浏览器。
    private func connect() async {
        let destination = space
        guard let serverURL = normalizedServerURL() else {
            errorMessage = "请输入有效的 HTTP 或 HTTPS 服务器地址"
            return
        }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let savedSecret = existingProfile.flatMap(MediaSourceProfileStore.secret)
            let secret: MediaSourceSecret
            let replacesSecret: Bool
            switch kind {
            case .webDAV:
                let effectivePassword = password.isEmpty ? (savedSecret?.password ?? "") : password
                let start = webDAVStartURL(server: serverURL)
                let client = WebDAVClient(username: username, password: effectivePassword)
                _ = try await client.list(directory: start)
                secret = MediaSourceSecret(password: effectivePassword, token: nil, userID: nil)
                replacesSecret = !password.isEmpty || existingProfile == nil
            case .jellyfin, .emby:
                if password.isEmpty, let savedSecret, savedSecret.token != nil, savedSecret.userID != nil {
                    _ = try await MediaBrowserClient().items(
                        profile: validationProfile(serverURL: serverURL),
                        parentID: nil
                    )
                    secret = savedSecret
                    replacesSecret = false
                } else {
                    secret = try await MediaBrowserClient().login(
                        server: serverURL,
                        username: username,
                        password: password
                    )
                    replacesSecret = true
                }
            case .plex:
                let effectiveToken = plexToken.isEmpty ? (savedSecret?.token ?? "") : plexToken
                _ = try await PlexClient().verify(server: serverURL, token: effectiveToken)
                secret = MediaSourceSecret(password: nil, token: effectiveToken, userID: nil)
                replacesSecret = !plexToken.isEmpty || existingProfile == nil
            case .synology:
                if password.isEmpty, let savedSecret, savedSecret.token != nil {
                    _ = try await SynologyFileStationClient().items(
                        profile: validationProfile(serverURL: serverURL),
                        parentPath: nil
                    )
                    secret = savedSecret
                    replacesSecret = false
                } else {
                    secret = try await SynologyFileStationClient().login(
                        server: serverURL,
                        username: username,
                        password: password,
                        otp: otp
                    )
                    replacesSecret = true
                }
            }
            guard !destination.locked, !Task.isCancelled else { return }
            let value: MediaSourceProfile
            if let existingProfile {
                value = try destination.profiles.update(
                    existingProfile,
                    name: resolvedName(server: serverURL),
                    serverURL: serverURL,
                    username: username,
                    rootPath: kind == .webDAV ? normalizedRootPath : nil,
                    secret: replacesSecret ? secret : nil
                )
            } else {
                value = try destination.profiles.upsert(
                    kind: kind,
                    name: resolvedName(server: serverURL),
                    serverURL: serverURL,
                    username: username,
                    rootPath: kind == .webDAV ? normalizedRootPath : nil,
                    secret: secret
                )
            }
            profile = value
            if existingProfile == nil { MediaSourceDraftStore(storage: space.storage).clear(for: kind) }
            onSaved(value)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 恢复当前媒体源未完成的非敏感表单字段。
    private func restoreDraft() {
        guard existingProfile == nil,
              profile == nil,
              name.isEmpty,
              serverHost.isEmpty,
              username.isEmpty else { return }
        let draft = MediaSourceDraftStore(storage: space.storage).load(for: kind)
        name = draft.name
        if let url = URL(string: draft.server), url.host != nil {
            applyServerURL(url)
        } else {
            serverScheme = kind == .synology ? "https" : "http"
            serverPort = defaultPort
        }
        rootPath = draft.rootPath
        username = draft.username
    }

    /// 持久化当前媒体源的非敏感表单字段，供误触返回后恢复。
    private func saveDraft() {
        guard profile == nil, existingProfile == nil else { return }
        MediaSourceDraftStore(storage: space.storage).save(
            MediaSourceConnectionDraft(
                name: name,
                server: serverPreview,
                rootPath: rootPath,
                username: username
            ),
            for: kind
        )
    }

    /// 规范化用户输入的服务器根地址。
    /// - Returns: 合法 HTTP(S) URL，非法时返回 nil。
    private func normalizedServerURL() -> URL? {
        var components = URLComponents()
        components.scheme = serverScheme
        components.host = serverHost.trimmingCharacters(in: .whitespacesAndNewlines)
        components.port = Int(serverPort.trimmingCharacters(in: .whitespacesAndNewlines))
        let path = serverPath.trimmingCharacters(in: .whitespacesAndNewlines)
        components.path = path.isEmpty ? "" : (path.hasPrefix("/") ? path : "/\(path)")
        guard let url = components.url,
              components.host?.isEmpty == false,
              ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
        return url
    }

    /// 把自动发现或历史记录中的完整 URL 拆回结构化表单字段。
    /// - Parameter url: 已验证的服务器地址。
    private func applyServerURL(_ url: URL) {
        serverScheme = url.scheme?.lowercased() == "https" ? "https" : "http"
        serverHost = url.host ?? ""
        serverPort = url.port.map(String.init) ?? ""
        serverPath = url.path == "/" ? "" : url.path
    }

    /// 返回当前媒体源的常用端口，作为明确的输入提示与初始值。
    private var defaultPort: String {
        defaultPort(for: serverScheme)
    }

    /// 按协议返回服务默认端口；Plex 的 HTTP 与 HTTPS 使用同一服务端口。
    private func defaultPort(for scheme: String) -> String {
        let secure = scheme == "https"
        switch kind {
        case .webDAV: return secure ? "5006" : "5005"
        case .jellyfin, .emby: return secure ? "8920" : "8096"
        case .plex: return "32400"
        case .synology: return secure ? "5001" : "5000"
        }
    }

    /// 仅在用户切换协议时替换默认端口，保留自定义端口与恢复的服务器地址。
    private func changeServerScheme(_ scheme: String) {
        let port = serverPort.trimmingCharacters(in: .whitespacesAndNewlines)
        let previous = serverScheme
        if port.isEmpty || port == defaultPort(for: previous) {
            serverPort = defaultPort(for: scheme)
        } else if port == (previous == "https" ? "443" : "80") {
            serverPort = scheme == "https" ? "443" : "80"
        }
        serverScheme = scheme
    }

    /// 返回结构化服务器字段合成后的只读预览地址。
    private var serverPreview: String {
        var value = "\(serverScheme)://\(serverHost.isEmpty ? "服务器地址" : serverHost)"
        if !serverPort.isEmpty { value += ":\(serverPort)" }
        let path = serverPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !path.isEmpty { value += path.hasPrefix("/") ? path : "/\(path)" }
        return value
    }

    /// 把 WebDAV 起始路径拼接到服务器根地址。
    /// - Parameter server: WebDAV 根地址。
    /// - Returns: 可用于 PROPFIND 的目录地址。
    private func webDAVStartURL(server: URL) -> URL {
        webDAVDirectoryURL(server: server, rootPath: normalizedRootPath)
    }

    /// 返回带前导斜杠的 WebDAV 起始路径。
    private var normalizedRootPath: String {
        let value = rootPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.isEmpty { return "/" }
        return value.hasPrefix("/") ? value : "/\(value)"
    }

    /// 返回编辑模式下的密码提示，不在表单中回显任何敏感内容。
    private var passwordPlaceholder: String {
        if existingProfile != nil { return "留空沿用已保存密码" }
        return kind == .webDAV ? "密码（可选）" : "密码"
    }

    /// 判断 Plex 表单当前是否已有可用于测试的 Token。
    private var hasUsablePlexToken: Bool {
        !plexToken.isEmpty || existingProfile.flatMap(MediaSourceProfileStore.secret)?.token?.isEmpty == false
    }

    /// 构建复用原 Keychain 账号、但采用表单中新地址和用户名的临时验证配置。
    /// - Parameter serverURL: 当前表单生成的服务器地址。
    /// - Returns: 供服务端客户端验证已有令牌的配置。
    private func validationProfile(serverURL: URL) -> MediaSourceProfile {
        guard let existingProfile else {
            return MediaSourceProfile(
                id: "validation",
                kind: kind,
                name: name,
                serverURLString: serverURL.absoluteString,
                username: username,
                rootPath: kind == .webDAV ? normalizedRootPath : nil,
                credentialAccount: "validation",
                updatedAt: Date()
            )
        }
        return MediaSourceProfile(
            id: existingProfile.id,
            kind: kind,
            name: name,
            serverURLString: serverURL.absoluteString,
            username: username,
            rootPath: kind == .webDAV ? normalizedRootPath : nil,
            credentialAccount: existingProfile.credentialAccount,
            updatedAt: existingProfile.updatedAt
        )
    }

    /// 生成频道显示名称，用户未填写时使用类型和主机名。
    /// - Parameter server: 已校验的服务器 URL。
    /// - Returns: 首页频道标题。
    private func resolvedName(server: URL) -> String {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? "\(kind.title) · \(server.host ?? "服务器")" : value
    }
}

/// Plex 官方网页登录与服务器选择界面。
private struct PlexAuthorizationView: View {
    @Environment(MediaSpace.self) private var space
    #if os(iOS)
    @State private var showsLogin = false
    #endif
    /// Plex 官方授权页可切换的登录呈现方式。
    private enum AuthorizationMode: String, CaseIterable, Identifiable {
        case web
        case qrCode

        var id: String { rawValue }

        var title: String {
            switch self {
            case .web: "网页登录"
            case .qrCode: "扫码登录"
            }
        }

        var symbol: String {
            switch self {
            case .web: "safari"
            case .qrCode: "qrcode"
            }
        }
    }

    let onSelect: (PlexDiscoveredConnection) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var pin: PlexAuthorizationPin?
    @State private var connections: [PlexDiscoveredConnection] = []
    @State private var statusText = "正在创建 Plex 登录会话…"
    @State private var errorMessage: String?
    @State private var didOpenBrowser = false
    @State private var renderedQRCode: UIImage?
    #if !os(tvOS)
    @State private var authorizationMode = AuthorizationMode.web
    #endif
    private let client = PlexAccountClient()
    #if os(tvOS)
    @FocusState private var focusedControl: PlexAuthorizationFocus?

    /// Apple TV Plex 授权页中的焦点目标。
    private enum PlexAuthorizationFocus: Hashable {
        case close
        case retry
        case connection(String)
    }
    #endif

    var body: some View {
        Group {
            #if os(tvOS)
            tvContent
            #else
            compactContent
            #endif
        }
        .task { await beginAuthorization() }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active, didOpenBrowser else { return }
            statusText = "已返回 Kanata，正在发现服务器…"
        }
        #if os(tvOS)
        .onChange(of: connections.map(\.id)) { _, ids in
            if let id = ids.first { focusedControl = .connection(id) }
        }
        #endif
    }

    #if os(tvOS)
    /// 构建适合客厅观看距离的 Plex 授权与服务器选择全屏面板。
    private var tvContent: some View {
        ZStack {
            KanataAmbientBackground()

            VStack(spacing: 34) {
                HStack(alignment: .top, spacing: 24) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("登录 Plex")
                            .font(.largeTitle.bold())
                        Text(tvSubtitle)
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { dismiss() } label: {
                        Label("关闭", systemImage: "xmark")
                    }
                    .buttonStyle(KanataTVActionButtonStyle())
                    .focused($focusedControl, equals: .close)
                }
                .focusSection()

                if !connections.isEmpty {
                    tvConnectionList
                } else if let pin, errorMessage == nil {
                    tvQRCodeAuthorization(pin)
                } else if let errorMessage {
                    VStack(spacing: 24) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 62, weight: .light))
                            .foregroundStyle(KanataTheme.warning)
                        Text("Plex 登录失败")
                            .font(.title.bold())
                        Text(errorMessage)
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("重新生成") { Task { await beginAuthorization() } }
                            .buttonStyle(KanataPrimaryButtonStyle())
                            .focused($focusedControl, equals: .retry)
                            .frame(width: 360)
                    }
                    .padding(48)
                    .frame(maxWidth: 980, maxHeight: 560)
                    .kanataGlassSurface(cornerRadius: 28, isElevated: true)
                } else {
                    VStack(spacing: 22) {
                        ProgressView()
                            .controlSize(.large)
                        Text(statusText)
                            .font(.title2.bold())
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: 1480, maxHeight: 900)
            .padding(.horizontal, 72)
            .padding(.vertical, 54)
        }
        .onExitCommand { dismiss() }
    }

    /// 返回 Apple TV Plex 授权页当前模式对应的副标题。
    private var tvSubtitle: String {
        guard connections.isEmpty else { return "选择要连接的媒体服务器" }
        return "使用手机扫描二维码完成授权"
    }

    /// 构建 Apple TV 默认展示的 Plex 扫码授权内容。
    /// - Parameter pin: 当前 Plex 官方授权会话。
    /// - Returns: 扫码说明、二维码与授权状态。
    private func tvQRCodeAuthorization(_ pin: PlexAuthorizationPin) -> some View {
        HStack(spacing: 42) {
            VStack(alignment: .leading, spacing: 28) {
                Label("用手机扫码", systemImage: "iphone")
                    .font(.title2.bold())
                    .foregroundStyle(KanataTheme.accent)
                plexInstructionRow(number: 1, text: "打开手机相机或扫码工具")
                plexInstructionRow(number: 2, text: "扫描右侧二维码")
                plexInstructionRow(number: 3, text: "登录 Plex 并确认授权")
                Divider()
                Text("授权完成后无需返回操作，Apple TV 会自动发现服务器。")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
            .padding(40)
            .frame(width: 650, alignment: .topLeading)
            .frame(minHeight: 540, alignment: .topLeading)
            .kanataGlassSurface(cornerRadius: 28, isElevated: true)

            VStack(spacing: 22) {
                if let renderedQRCode {
                    Image(uiImage: renderedQRCode)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 350, height: 350)
                        .padding(22)
                        .background(.white, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                        .shadow(color: .black.opacity(0.24), radius: 24, y: 12)
                        .accessibilityLabel("Plex 登录二维码")
                } else {
                    Image(systemName: "qrcode")
                        .font(.system(size: 100, weight: .light))
                        .foregroundStyle(.secondary)
                    Text("二维码生成失败，请重新生成登录会话")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    Button("重新生成") { Task { await beginAuthorization() } }
                        .buttonStyle(KanataSecondaryButtonStyle())
                        .focused($focusedControl, equals: .retry)
                }
                Label(statusText, systemImage: "person.badge.key")
                    .font(.title3.bold())
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
            .padding(36)
            .frame(maxWidth: .infinity, minHeight: 540)
            .kanataGlassSurface(cornerRadius: 28, isElevated: true)
        }
    }

    /// 构建 Plex 授权页的服务器选择列表。
    private var tvConnectionList: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("已发现 \(connections.count) 台可用服务器")
                .font(.title2.bold())
            ScrollView {
                LazyVStack(spacing: 16) {
                    ForEach(Array(connections.enumerated()), id: \.element.id) { index, connection in
                        Button { onSelect(connection) } label: {
                            HStack(spacing: 22) {
                                Image(systemName: connection.isLocal ? "network" : "globe")
                                    .font(.title2)
                                    .foregroundStyle(KanataTheme.accent)
                                    .frame(width: 52)
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack(spacing: 12) {
                                        Text(connection.serverName)
                                            .font(.title3.bold())
                                        if index == 0 {
                                            Label("推荐", systemImage: "checkmark.circle.fill")
                                                .font(.headline)
                                                .foregroundStyle(KanataTheme.success)
                                        }
                                    }
                                    Text(connection.detail)
                                        .font(.headline)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("连接")
                                    .font(.headline.bold())
                                Image(systemName: "chevron.right")
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 28)
                            .frame(maxWidth: .infinity, minHeight: 116)
                            .kanataGlassSurface(cornerRadius: 20, isElevated: true)
                        }
                        .kanataTVFocus(cornerRadius: 24)
                        .focused($focusedControl, equals: .connection(connection.id))
                    }
                }
                .padding(8)
            }
            .scrollClipDisabled()
        }
        .padding(34)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .kanataGlassSurface(cornerRadius: 28, isElevated: true)
        .focusSection()
    }

    /// 生成 Apple TV Plex 授权说明中的单步提示行。
    /// - Parameters:
    ///   - number: 步骤序号。
    ///   - text: 操作说明。
    /// - Returns: 带序号标识的说明行。
    private func plexInstructionRow(number: Int, text: String) -> some View {
        HStack(spacing: 18) {
            Text("\(number)")
                .font(.headline.bold())
                .foregroundStyle(.white)
                .frame(width: 42, height: 42)
                .background(KanataTheme.accent, in: Circle())
            Text(text)
                .font(.title3.weight(.semibold))
        }
    }
    #else
    /// 构建 iPhone 与 iPad 使用的 Plex 授权列表。
    private var compactContent: some View {
        NavigationStack {
            List {
                if let pin, connections.isEmpty, errorMessage == nil {
                    Section("登录方式") {
                        Picker("授权方式", selection: $authorizationMode) {
                            ForEach(AuthorizationMode.allCases) { mode in
                                Label(mode.title, systemImage: mode.symbol).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    if authorizationMode == .web {
                        Section("网页登录") {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("授权码")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(pin.code)
                                    .font(.system(.largeTitle, design: .monospaced, weight: .bold))
                                    .textSelection(.enabled)
                                Label(statusText, systemImage: "person.badge.key")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                Button {
                                    didOpenBrowser = true
                                    statusText = "登录成功后请返回 Kanata"
                                    if space.isPrivate {
                                        showsLogin = true
                                    } else {
                                        openURL(pin.authorizationURL)
                                    }
                                } label: {
                                    Label("打开 Plex 官方登录页", systemImage: "safari")
                                }
                                .buttonStyle(KanataPrimaryButtonStyle())
                                ShareLink(item: pin.authorizationURL) {
                                    Label("发送登录链接到其他设备", systemImage: "square.and.arrow.up")
                                }
                                .buttonStyle(KanataSecondaryButtonStyle())
                            }
                            .padding(.vertical, 8)
                        }
                    } else {
                        Section("扫码登录") {
                            VStack(spacing: 14) {
                                if let renderedQRCode {
                                    Image(uiImage: renderedQRCode)
                                        .interpolation(.none)
                                        .resizable()
                                        .scaledToFit()
                                        .frame(width: 240, height: 240)
                                        .padding(14)
                                        .background(.white, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                                        .accessibilityLabel("Plex 登录二维码")
                                } else {
                                    Label("二维码生成失败", systemImage: "exclamationmark.triangle")
                                        .foregroundStyle(KanataTheme.warning)
                                }
                                Label(statusText, systemImage: "person.badge.key")
                                    .font(.callout.weight(.semibold))
                                Text("请使用另一台设备扫描二维码，在 Plex 官方页面登录并确认授权。")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                        }
                    }
                }

                if !connections.isEmpty {
                    Section("选择服务器") {
                        ForEach(Array(connections.enumerated()), id: \.element.id) { index, connection in
                            Button {
                                onSelect(connection)
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack {
                                        Text(connection.serverName)
                                        if index == 0 {
                                            Text("推荐")
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 3)
                                                .background(KanataTheme.accent.opacity(0.18), in: Capsule())
                                        }
                                    }
                                    Text(connection.detail)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if index == 0 {
                                        Text("已完成连通性测试，优先使用此线路")
                                            .font(.caption2)
                                            .foregroundStyle(KanataTheme.success)
                                    }
                                }
                            }
                        }
                    }
                }

                if errorMessage == nil && pin == nil {
                    ProgressView(statusText)
                }
                if let errorMessage {
                    Section {
                        ContentUnavailableView {
                            Label("Plex 登录失败", systemImage: "exclamationmark.triangle")
                        } description: {
                            Text(errorMessage)
                        } actions: {
                            Button("重新生成") { Task { await beginAuthorization() } }
                                .buttonStyle(KanataPrimaryButtonStyle())
                        }
                    }
                }
            }
            .navigationTitle("登录 Plex")
            .sheet(isPresented: $showsLogin) {
                if let pin { PlexLoginBrowser(url: pin.authorizationURL) }
            }
            .kanataInlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .kanataToolbarTextButton()
                }
            }
        }
    }
    #endif

    /// 创建 PIN 并持续轮询，直到授权成功、失败或界面关闭。
    private func beginAuthorization() async {
        pin = nil
        connections = []
        errorMessage = nil
        didOpenBrowser = false
        renderedQRCode = nil
        statusText = "正在创建 Plex 登录会话…"
        do {
            let value = try await client.createPin()
            pin = value
            renderedQRCode = KanataQRCodeRenderer.image(from: value.authorizationURL.absoluteString)
            statusText = "等待在 Plex 官方页面授权"
            for _ in 0..<150 where !Task.isCancelled {
                if let values = try await client.check(value) {
                    statusText = "登录成功，正在测试最快连接…"
                    let recommendedServers = await client.recommendedServerConnections(in: values)
                    guard !space.locked, !Task.isCancelled else { return }
                    #if os(iOS)
                    showsLogin = false
                    #endif
                    if recommendedServers.count == 1, let recommended = recommendedServers.first {
                        statusText = "已自动选择 \(recommended.serverName)"
                        onSelect(recommended)
                        return
                    }
                    connections = recommendedServers.isEmpty ? values : recommendedServers
                    statusText = "请选择要加入首页的 Plex 服务器"
                    return
                }
                try await Task.sleep(for: .seconds(2))
            }
            if !Task.isCancelled { errorMessage = "授权已超时，请重新生成" }
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// 已保存媒体源的统一频道入口。
struct MediaSourceChannelView: View {
    @Environment(MediaSpace.self) private var space
    let profile: MediaSourceProfile
    let onAdd: ([LibraryItem]) -> Void
    let onReturnHome: () -> Void

    var body: some View {
        Group {
            switch profile.kind {
            case .webDAV:
                WebDAVChannelView(
                    profile: profile,
                    onAdd: onAdd,
                    onReturnHome: onReturnHome
                )
            case .jellyfin, .emby, .plex, .synology:
                MediaServerChannelView(
                    profile: profile,
                    onAdd: onAdd,
                    onReturnHome: onReturnHome
                )
            }
        }
        .navigationTitle(profile.name)
        .kanataInlineNavigationTitle()
        .task { space.profiles.touch(profile) }
    }
}

/// WebDAV 频道浏览器，支持单文件、当前目录或子目录合集。
private struct WebDAVChannelView: View {
    let profile: MediaSourceProfile
    let onAdd: ([LibraryItem]) -> Void
    let onReturnHome: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var directoryStack: [(url: URL, name: String)] = []
    @State private var entries: [WebDAVEntry] = []
    @State private var isLoading = false
    @State private var isNavigatingBack = false
    @State private var lastBackNavigation = Date.distantPast
    @State private var loadRequestID = UUID()
    @State private var errorMessage: String?
    @State private var pendingImport: MediaImportDraft?
    private let client: WebDAVClient
    #if os(tvOS)
    @FocusState private var directoryFocus: TVDirectoryFocus?
    #endif

    /// 从历史记录创建带认证信息的 WebDAV 浏览器。
    /// - Parameters:
    ///   - profile: WebDAV 媒体源。
    ///   - onAdd: 选择媒体后的回调。
    ///   - onReturnHome: 完成导入后返回媒体库首页的回调。
    init(
        profile: MediaSourceProfile,
        onAdd: @escaping ([LibraryItem]) -> Void,
        onReturnHome: @escaping () -> Void
    ) {
        self.profile = profile
        self.onAdd = onAdd
        self.onReturnHome = onReturnHome
        self.client = WebDAVClient(profile: profile)
    }

    var body: some View {
        Group {
        #if os(tvOS)
        TVDirectoryLayout(title: "目录内容", count: entries.count) {
            currentLocationCard
            Button { addCurrentDirectory() } label: {
                Label("选择当前目录", systemImage: "plus")
                    .frame(maxWidth: .infinity, minHeight: 60)
            }
            .kanataDirectoryRowStyle(cornerRadius: 16)
            .disabled(entries.isEmpty || isLoading)
            .focused($directoryFocus, equals: .current)
            if directoryStack.count > 1 {
                Button { goBack() } label: {
                    Label("返回上一级", systemImage: "arrow.turn.up.left")
                        .frame(maxWidth: .infinity, minHeight: 60)
                }
                .kanataDirectoryRowStyle(cornerRadius: 16)
                .focused($directoryFocus, equals: .back)
            }
            Button(action: onReturnHome) {
                Label("返回首页", systemImage: "house")
                    .frame(maxWidth: .infinity, minHeight: 60)
            }
            .kanataDirectoryRowStyle(cornerRadius: 16)
            .focused($directoryFocus, equals: .home)
            Text("选择文件夹浏览内容，或用右侧加号加入媒体库。")
                .font(.caption).foregroundStyle(.secondary)
        } rows: {
            if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
            ForEach(entries) { entry in webDAVEntryRow(entry) }
            if !isLoading && entries.isEmpty && errorMessage == nil {
                ContentUnavailableView("目录为空", systemImage: "folder")
            }
        }
        #else
        List {
            Section("当前位置") {
                currentLocationCard
                Button {
                    addCurrentDirectory()
                } label: {
                    Label("选择整个当前目录", systemImage: "rectangle.stack.badge.plus")
                        .font(.headline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 58)
                        .padding(.horizontal, 18)
                        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .kanataDirectoryRowStyle(cornerRadius: 14)
                .disabled(entries.isEmpty || isLoading)
                .listRowInsets(webDAVControlInsets)
                .listRowBackground(Color.clear)
                #if !os(tvOS)
                .listRowSeparator(.hidden)
                #endif
            }
            if let errorMessage { Text(errorMessage).foregroundStyle(.red).font(.caption) }
            Section("目录内容") {
                ForEach(entries) { entry in
                    webDAVEntryRow(entry)
                }
            }
            if !isLoading && entries.isEmpty && errorMessage == nil {
                ContentUnavailableView("没有视频", systemImage: "film", description: Text("该目录没有支持的视频文件"))
            }
        }
        #endif
        }
        .listStyle(.plain)
        .kanataFormBackground()
        #if os(tvOS)
        .modifier(TVDirectoryFocusRecovery(focus: $directoryFocus, entryIDs: entries.map(\.id), isLoading: isLoading || pendingImport != nil))
        #endif
        .overlay {
            if isLoading {
                ProgressView("正在读取目录…")
                    .padding(24)
                    .background(KanataTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: 16))
                    .allowsHitTesting(false)
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if directoryStack.count > 1 {
                    Button("上一级") { goBack() }
                        #if os(tvOS)
                        .focused($directoryFocus, equals: .parent)
                        #endif
                }
            }
        }
        #if os(tvOS)
        .onExitCommand(perform: handleExitCommand)
        #endif
        .task { await loadInitialDirectory() }
        #if os(tvOS)
        .navigationDestination(
            isPresented: Binding(
                get: { pendingImport != nil },
                set: { if !$0 { pendingImport = nil } }
            )
        ) {
            if let draft = pendingImport {
                MediaImportPreview(
                    draft: draft,
                    usesParentNavigation: true,
                    presentsSourceCompletion: true,
                    onConfirm: onAdd,
                    onReturnHome: onReturnHome
                )
            }
        }
        #else
        .kanataModal(item: $pendingImport) { draft in
            MediaImportPreview(
                draft: draft,
                presentsSourceCompletion: true,
                onConfirm: onAdd,
                onReturnHome: onReturnHome
            )
        }
        #endif
    }

    /// 返回适合当前平台观看距离的目录行高度。
    private var tvDirectoryRowHeight: CGFloat {
        #if os(tvOS)
        96
        #else
        52
        #endif
    }

    /// 返回 WebDAV 顶部控件在列表中的统一留白。
    private var webDAVControlInsets: EdgeInsets {
        #if os(tvOS)
        EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0)
        #else
        EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0)
        #endif
    }

    /// 返回 WebDAV 目录行之间的呼吸空间。
    private var webDAVEntryInsets: EdgeInsets {
        #if os(tvOS)
        EdgeInsets(top: 5, leading: 0, bottom: 5, trailing: 0)
        #else
        EdgeInsets(top: 3, leading: 0, bottom: 3, trailing: 0)
        #endif
    }

    /// 展示当前 WebDAV 目录，固定图标占位以避免与标题重叠。
    @ViewBuilder
    private var currentLocationCard: some View {
        #if os(tvOS)
        TVDirectoryLocation(title: directoryStack.last?.name ?? profile.name,
                            detail: currentLocationDetail, symbol: profile.kind.symbol)
        #else
        HStack(spacing: 16) {
            Image(systemName: profile.kind.symbol)
                .font(.title2.weight(.semibold))
                .foregroundStyle(KanataTheme.accent)
                .frame(width: 52, height: 52)
                .background(KanataTheme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 13))
            VStack(alignment: .leading, spacing: 5) {
                Text(directoryStack.last?.name ?? profile.name)
                    #if os(tvOS)
                    .font(.title2.weight(.semibold))
                    #else
                    .font(.headline)
                    #endif
                    .lineLimit(1)
                Text(currentLocationDetail)
                    #if os(tvOS)
                    .font(.body)
                    #else
                    .font(.caption)
                    #endif
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 12)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .kanataGlassSurface(cornerRadius: 16)
        .listRowInsets(webDAVControlInsets)
        .listRowBackground(Color.clear)
        #if !os(tvOS)
        .listRowSeparator(.hidden)
        #endif
        #endif
    }

    /// 返回不重复媒体源名称的当前 WebDAV 位置说明。
    private var currentLocationDetail: String {
        guard directoryStack.count > 1 else { return "\(profile.kind.title) · 根目录" }
        return directoryStack.map(\.name).joined(separator: " / ")
    }

    /// 构建 WebDAV 目录或视频组合行，让浏览与加入共享同一个外框。
    /// - Parameter entry: 当前 WebDAV 条目。
    /// - Returns: 带稳定内边距和单层焦点边框的列表行。
    private func webDAVEntryRow(_ entry: WebDAVEntry) -> some View {
        HStack(spacing: 18) {
            webDAVBrowseButton(entry)
            if entry.isDirectory {
                webDAVAddButton(entry)
            }
        }
        .listRowInsets(webDAVEntryInsets)
        .listRowBackground(Color.clear)
        #if !os(tvOS)
        .listRowSeparator(.hidden)
        #endif
    }

    /// 构建 WebDAV 条目的主浏览按钮。
    /// - Parameter entry: 当前 WebDAV 条目。
    /// - Returns: 显示名称、类型和导航方向的按钮。
    private func webDAVBrowseButton(_ entry: WebDAVEntry) -> some View {
        Button {
            Task { await select(entry) }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: entry.isDirectory ? "folder.fill" : "play.rectangle")
                    .foregroundStyle(entry.isDirectory ? KanataTheme.accent : .secondary)
                    .frame(width: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.name)
                        .lineLimit(2)
                        #if os(tvOS)
                        .font(.title3.weight(.semibold))
                        #endif
                    Text(entry.isDirectory ? "打开文件夹" : "选择单个视频")
                        #if os(tvOS)
                        .font(.body)
                        #else
                        .font(.caption)
                        #endif
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Image(systemName: entry.isDirectory ? "chevron.right" : "play.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, minHeight: tvDirectoryRowHeight, alignment: .leading)
            .padding(.leading, 18)
            .padding(.trailing, 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(MediaServerJoinedButtonStyle(cornerRadius: 11))
        #if os(tvOS)
        .focused($directoryFocus, equals: .browse(entry.id))
        #endif
    }

    /// 构建 WebDAV 目录右侧的加入合集按钮。
    /// - Parameter entry: 当前 WebDAV 目录。
    /// - Returns: 与主浏览区域共享行底板的独立操作按钮。
    private func webDAVAddButton(_ entry: WebDAVEntry) -> some View {
        Button {
            Task { await addDirectory(url: entry.url, title: entry.name) }
        } label: {
            #if os(tvOS)
            Image(systemName: "plus")
            .font(.headline.weight(.semibold))
            .frame(width: 86)
            .frame(minHeight: tvDirectoryRowHeight)
            #else
            Image(systemName: "plus.circle.fill")
                .frame(width: 52, height: 52)
            #endif
        }
        .foregroundStyle(KanataTheme.accent)
        .buttonStyle(MediaServerJoinedButtonStyle(cornerRadius: 11))
        .accessibilityLabel("把 \(entry.name) 添加为合集")
        #if os(tvOS)
        .focused($directoryFocus, equals: .add(entry.id))
        #endif
    }

    /// 读取配置中的 WebDAV 起始目录。
    private func loadInitialDirectory() async {
        guard directoryStack.isEmpty,
              let server = profile.serverURL else { return }
        let url = webDAVDirectoryURL(server: server, rootPath: profile.rootPath ?? "/")
        directoryStack = [(url, profile.name)]
        await load(url)
    }

    /// 进入目录，或把单个视频交给导入预览确认。
    /// - Parameter entry: 用户选择的 WebDAV 项。
    private func select(_ entry: WebDAVEntry) async {
        if entry.isDirectory {
            directoryStack.append((entry.url, entry.name))
            entries = []
            await load(entry.url)
        } else {
            pendingImport = MediaImportDraft(
                title: entry.name,
                items: [makeItem(entry: entry, collectionID: nil, collectionTitle: nil, index: nil)],
                prefersMergedCollection: false
            )
        }
    }

    /// 把当前目录中所有直接视频作为一个有序合集加入媒体库。
    private func addCurrentDirectory() {
        guard let current = directoryStack.last else { return }
        Task { await prepareDirectoryImport(url: current.url, title: current.name, prefersMerged: false) }
    }

    /// 读取子目录并把其中的直接视频作为合集加入媒体库。
    /// - Parameters:
    ///   - url: 子目录地址。
    ///   - title: 合集标题。
    private func addDirectory(url: URL, title: String) async {
        await prepareDirectoryImport(url: url, title: title, prefersMerged: true)
    }

    /// 创建带合集 ID 和自然顺序的 WebDAV 媒体库条目。
    /// - Parameters:
    ///   - videos: 当前目录的直接视频。
    ///   - directoryURL: 用于生成稳定合集 ID 的目录。
    ///   - title: 合集标题。
    private func addEntries(_ videos: [WebDAVEntry], directoryURL: URL, title: String) {
        guard !videos.isEmpty else { return }
        let collectionID = "webdav:\(profile.id):\(directoryURL.absoluteString)"
        let items = videos.enumerated().map { offset, entry in
            makeItem(
                entry: entry,
                collectionID: collectionID,
                collectionTitle: title,
                index: offset + 1
            )
        }
        onAdd(items)
    }

    /// 扫描目录并按第一层子目录生成可合并或分组的导入预览。
    /// - Parameters:
    ///   - url: 用户选择的目录地址。
    ///   - title: 目录显示名称。
    ///   - prefersMerged: 是否默认合并为一个合集。
    private func prepareDirectoryImport(url: URL, title: String, prefersMerged: Bool) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let firstLevel = try await client.list(directory: url)
            var groups: [(id: String, title: String, videos: [WebDAVEntry])] = []
            let directVideos = firstLevel.filter { !$0.isDirectory }
            if !directVideos.isEmpty {
                groups.append((url.absoluteString, title, directVideos))
            }
            for directory in firstLevel where directory.isDirectory {
                guard groups.reduce(0, { $0 + $1.videos.count }) < 500 else { break }
                let videos = try await collectWebDAVVideos(url: directory.url, depth: 0)
                if !videos.isEmpty {
                    groups.append((directory.url.absoluteString, directory.name, videos))
                }
            }
            if groups.isEmpty {
                let videos = try await collectWebDAVVideos(url: url, depth: 0)
                if !videos.isEmpty { groups = [(url.absoluteString, title, videos)] }
            }
            let items = groups.flatMap { group in
                group.videos.prefix(500).enumerated().map { offset, entry in
                    makeItem(
                        entry: entry,
                        collectionID: "webdav:\(profile.id):\(group.id)",
                        collectionTitle: group.title,
                        index: offset + 1
                    )
                }
            }
            guard !items.isEmpty else {
                errorMessage = "\(title) 中没有找到可播放视频"
                return
            }
            pendingImport = MediaImportDraft(
                title: title,
                items: items,
                prefersMergedCollection: prefersMerged || groups.count == 1
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 递归收集 WebDAV 子目录视频并限制扫描规模。
    /// - Parameters:
    ///   - url: 当前目录。
    ///   - depth: 当前递归深度。
    /// - Returns: 最多 500 个自然排序的视频条目。
    private func collectWebDAVVideos(url: URL, depth: Int) async throws -> [WebDAVEntry] {
        guard depth <= 5 else { return [] }
        let values = try await client.list(directory: url)
        var result = values.filter { !$0.isDirectory }
        for directory in values where directory.isDirectory {
            guard result.count < 500 else { break }
            result.append(contentsOf: try await collectWebDAVVideos(url: directory.url, depth: depth + 1))
        }
        return Array(result.prefix(500)).sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    /// 把 WebDAV 文件转换为可播放媒体库条目。
    /// - Parameters:
    ///   - entry: 视频文件。
    ///   - collectionID: 可选合集标识。
    ///   - collectionTitle: 可选合集名称。
    ///   - index: 合集内顺序。
    /// - Returns: 不在条目中保存明文密码的网络视频。
    private func makeItem(
        entry: WebDAVEntry,
        collectionID: String?,
        collectionTitle: String?,
        index: Int?
    ) -> LibraryItem {
        LibraryItem(
            remoteURL: entry.url,
            name: entry.name,
            sourceName: profile.kind.title,
            sourceProfileID: profile.id,
            collectionID: collectionID,
            collectionTitle: collectionTitle,
            collectionIndex: index
        )
    }

    /// 立即退回单层目录；读取完成前忽略重复返回，避免遥控器连发导致跳级。
    private func goBack() {
        guard directoryStack.count > 1, !isNavigatingBack,
              Date().timeIntervalSince(lastBackNavigation) > 0.35 else { return }
        lastBackNavigation = Date()
        isNavigatingBack = true
        directoryStack.removeLast()
        entries = []
        guard let directory = directoryStack.last?.url else {
            isNavigatingBack = false
            return
        }
        Task {
            await load(directory)
            isNavigatingBack = false
        }
    }

    /// 遥控器返回键在子目录退一层，在媒体源根目录回到连接列表。
    private func handleExitCommand() {
        guard !isNavigatingBack,
              Date().timeIntervalSince(lastBackNavigation) > 0.35 else { return }
        if directoryStack.count > 1 {
            goBack()
        } else {
            dismiss()
        }
    }

    /// 读取并显示指定 WebDAV 目录。
    /// - Parameter directory: 当前目录。
    private func load(_ directory: URL) async {
        let requestID = UUID()
        loadRequestID = requestID
        isLoading = true
        errorMessage = nil
        defer { if loadRequestID == requestID { isLoading = false } }
        do {
            let loadedEntries = try await client.list(directory: directory)
            guard loadRequestID == requestID else { return }
            entries = loadedEntries
        } catch {
            guard loadRequestID == requestID else { return }
            entries = []
            errorMessage = error.localizedDescription
        }
    }
}

/// 媒体服务器频道的分类方式。
private enum MediaChannelFilter: String, CaseIterable, Identifiable {
    case all
    case movies
    case episodes
    case folders

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "全部"
        case .movies: "电影"
        case .episodes: "剧集"
        case .folders: "文件夹"
        }
    }
}

/// Jellyfin、Emby 与 Plex 共用的频道化浏览器。
private struct MediaServerChannelView: View {
    let profile: MediaSourceProfile
    let onAdd: ([LibraryItem]) -> Void
    let onReturnHome: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var stack: [(key: String?, name: String)] = []
    @State private var entries: [MediaSourceEntry] = []
    @State private var filter = MediaChannelFilter.all
    @State private var searchText = ""
    @State private var isLoading = false
    @State private var isNavigatingBack = false
    @State private var lastBackNavigation = Date.distantPast
    @State private var loadRequestID = UUID()
    @State private var errorMessage: String?
    @State private var pendingImport: MediaImportDraft?
    private let mediaBrowserClient = MediaBrowserClient()
    private let plexClient = PlexClient()
    #if os(tvOS)
    @FocusState private var directoryFocus: TVDirectoryFocus?
    #endif

    /// 按搜索关键词和内容类型过滤当前目录。
    private var visibleEntries: [MediaSourceEntry] {
        entries.filter { entry in
            let matchesSearch = searchText.isEmpty
                || entry.name.localizedCaseInsensitiveContains(searchText)
            guard matchesSearch else { return false }
            switch filter {
            case .all: return true
            case .movies: return ["Movie", "movie"].contains(entry.type)
            case .episodes: return ["Series", "Season", "Episode", "show", "season", "episode"].contains(entry.type)
            case .folders: return entry.isDirectory
            }
        }
    }

    var body: some View {
        Group {
        #if os(tvOS)
        TVDirectoryLayout(title: "浏览内容", count: visibleEntries.count) {
            currentLocationCard
            TextField("搜索当前频道", text: $searchText)
                .focused($directoryFocus, equals: .search)
            Picker("浏览分类", selection: $filter) {
                ForEach(MediaChannelFilter.allCases) { value in
                    Text(value.title).tag(value)
                }
            }
            .pickerStyle(.menu)
            .focused($directoryFocus, equals: .filter)
            Button { Task { await addCurrentDirectory() } } label: {
                Label("选择当前内容", systemImage: "plus")
                    .frame(maxWidth: .infinity, minHeight: 60)
            }
            .kanataDirectoryRowStyle(cornerRadius: 16)
            .disabled(entries.isEmpty || isLoading)
            .focused($directoryFocus, equals: .current)
            if stack.count > 1 {
                Button { goBack() } label: {
                    Label("返回上一级", systemImage: "arrow.turn.up.left")
                        .frame(maxWidth: .infinity, minHeight: 60)
                }
                .kanataDirectoryRowStyle(cornerRadius: 16)
                .focused($directoryFocus, equals: .back)
            }
            Button(action: onReturnHome) {
                Label("返回首页", systemImage: "house")
                    .frame(maxWidth: .infinity, minHeight: 60)
            }
            .kanataDirectoryRowStyle(cornerRadius: 16)
            .focused($directoryFocus, equals: .home)
        } rows: {
            if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
            ForEach(visibleEntries) { entry in mediaServerEntryRow(entry) }
            if !isLoading && visibleEntries.isEmpty && errorMessage == nil {
                ContentUnavailableView("没有匹配内容", systemImage: "film.stack")
            }
        }
        #else
        List {
            Section("浏览方式") {
                Picker("分类", selection: $filter) {
                    ForEach(MediaChannelFilter.allCases) { value in
                        Text(value.title).tag(value)
                    }
                }
                .pickerStyle(.segmented)
                currentLocationCard
                Button {
                    Task { await addCurrentDirectory() }
                } label: {
                    Label("选择当前内容", systemImage: "rectangle.stack.badge.plus")
                        .font(.headline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 58)
                        .padding(.horizontal, 18)
                        .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .kanataDirectoryRowStyle(cornerRadius: 14)
                .disabled(entries.isEmpty || isLoading)
                .listRowInsets(mediaServerControlInsets)
                .listRowBackground(Color.clear)
                #if !os(tvOS)
                .listRowSeparator(.hidden)
                #endif
            }
            if let errorMessage { Text(errorMessage).foregroundStyle(.red).font(.caption) }
            Section(stack.last?.name ?? profile.name) {
                ForEach(visibleEntries) { entry in
                    mediaServerEntryRow(entry)
                }
            }
            if !isLoading && visibleEntries.isEmpty && errorMessage == nil {
                ContentUnavailableView("没有匹配内容", systemImage: "film.stack", description: Text("切换分类或搜索其他名称"))
            }
        }
        #endif
        }
        .listStyle(.plain)
        .kanataFormBackground()
        #if os(tvOS)
        .modifier(TVDirectoryFocusRecovery(focus: $directoryFocus, entryIDs: visibleEntries.map(\.id), isLoading: isLoading || pendingImport != nil))
        #endif
        .overlay {
            if isLoading {
                ProgressView("正在读取 \(profile.kind.title)…")
                    .padding(24)
                    .background(KanataTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: 16))
                    .allowsHitTesting(false)
            }
        }
        #if !os(tvOS)
        .searchable(text: $searchText, prompt: "搜索当前频道")
        #endif
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if stack.count > 1 {
                    Button("上一级") { goBack() }
                        #if os(tvOS)
                        .focused($directoryFocus, equals: .parent)
                        #endif
                }
            }
        }
        #if os(tvOS)
        .onExitCommand(perform: handleExitCommand)
        #endif
        .task { await loadInitialContent() }
        #if os(tvOS)
        .navigationDestination(
            isPresented: Binding(
                get: { pendingImport != nil },
                set: { if !$0 { pendingImport = nil } }
            )
        ) {
            if let draft = pendingImport {
                MediaImportPreview(
                    draft: draft,
                    usesParentNavigation: true,
                    presentsSourceCompletion: true,
                    onConfirm: onAdd,
                    onReturnHome: onReturnHome
                )
            }
        }
        #else
        .kanataModal(item: $pendingImport) { draft in
            MediaImportPreview(
                draft: draft,
                presentsSourceCompletion: true,
                onConfirm: onAdd,
                onReturnHome: onReturnHome
            )
        }
        #endif
    }

    /// 返回适合当前平台观看距离的媒体服务器行高度。
    private var tvServerRowHeight: CGFloat {
        #if os(tvOS)
        96
        #else
        62
        #endif
    }

    /// 返回频道顶部控件在列表中的统一留白。
    private var mediaServerControlInsets: EdgeInsets {
        #if os(tvOS)
        EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0)
        #else
        EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0)
        #endif
    }

    /// 返回媒体目录行之间的呼吸空间，避免焦点边框贴住相邻行。
    private var mediaServerEntryInsets: EdgeInsets {
        #if os(tvOS)
        EdgeInsets(top: 5, leading: 0, bottom: 5, trailing: 0)
        #else
        EdgeInsets(top: 3, leading: 0, bottom: 3, trailing: 0)
        #endif
    }

    /// 构建一个媒体服务器目录或视频行，并把浏览与加入操作限制在各自区域。
    /// - Parameter entry: 当前服务器条目。
    /// - Returns: 带统一留白和单层边框的列表行。
    private func mediaServerEntryRow(_ entry: MediaSourceEntry) -> some View {
        HStack(spacing: 18) {
            mediaServerBrowseButton(entry)
            if entry.isDirectory {
                mediaServerAddButton(entry)
            }
        }
        .listRowBackground(Color.clear)
        #if !os(tvOS)
        .listRowSeparator(.hidden)
        #endif
        .listRowInsets(mediaServerEntryInsets)
    }

    /// 构建媒体条目的主浏览按钮。
    /// - Parameter entry: 当前服务器条目。
    /// - Returns: 显示封面、名称、类型和导航方向的按钮。
    private func mediaServerBrowseButton(_ entry: MediaSourceEntry) -> some View {
        Button {
            Task { await select(entry) }
        } label: {
            HStack(spacing: 12) {
                MediaServerArtworkView(
                    url: artworkURL(for: entry),
                    headers: MediaSourceProfileStore.playbackHeaders(for: profile),
                    fallbackSymbol: symbol(for: entry)
                )
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.name)
                        .lineLimit(2)
                        #if os(tvOS)
                        .font(.title3.weight(.semibold))
                        #endif
                    Text(entry.typeLabel)
                        #if os(tvOS)
                        .font(.body)
                        #else
                        .font(.caption)
                        #endif
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: entry.isDirectory ? "chevron.right" : "play.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, minHeight: tvServerRowHeight, alignment: .leading)
            .padding(.leading, 18)
            .padding(.trailing, 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(MediaServerJoinedButtonStyle(cornerRadius: 11))
        #if os(tvOS)
        .focused($directoryFocus, equals: .browse(entry.id))
        #endif
    }

    /// 构建目录右侧独立的加入媒体库按钮。
    /// - Parameter entry: 当前目录条目。
    /// - Returns: 不会与主浏览焦点边框重叠的加入按钮。
    private func mediaServerAddButton(_ entry: MediaSourceEntry) -> some View {
        Button {
            Task { await addDirectory(entry) }
        } label: {
            #if os(tvOS)
            Image(systemName: "plus")
            .font(.headline.weight(.semibold))
            .frame(width: 86)
            .frame(minHeight: tvServerRowHeight)
            #else
            Image(systemName: "plus.circle.fill")
                .frame(width: 44, height: 44)
            #endif
        }
        .foregroundStyle(KanataTheme.accent)
        .buttonStyle(MediaServerJoinedButtonStyle(cornerRadius: 11))
        .accessibilityLabel("把 \(entry.name) 添加为合集")
        #if os(tvOS)
        .focused($directoryFocus, equals: .add(entry.id))
        #endif
    }

    /// 展示当前服务器与浏览层级，避免标题、图标和路径挤在列表边缘。
    @ViewBuilder
    private var currentLocationCard: some View {
        #if os(tvOS)
        TVDirectoryLocation(title: stack.last?.name ?? profile.name,
                            detail: currentLocationDetail, symbol: profile.kind.symbol)
        #else
        HStack(spacing: 16) {
            Image(systemName: profile.kind.symbol)
                .font(.title2.weight(.semibold))
                .foregroundStyle(KanataTheme.accent)
                .frame(width: 52, height: 52)
                .background(KanataTheme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 13))
            VStack(alignment: .leading, spacing: 5) {
                Text(stack.last?.name ?? profile.name)
                    #if os(tvOS)
                    .font(.title2.weight(.semibold))
                    #else
                    .font(.headline)
                    #endif
                    .lineLimit(1)
                Text(currentLocationDetail)
                    #if os(tvOS)
                    .font(.body)
                    #else
                    .font(.caption)
                    #endif
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 12)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .kanataGlassSurface(cornerRadius: 16)
        .listRowInsets(mediaServerControlInsets)
        .listRowBackground(Color.clear)
        #if !os(tvOS)
        .listRowSeparator(.hidden)
        #endif
        #endif
    }

    /// 返回不重复服务器名称的当前位置说明。
    private var currentLocationDetail: String {
        let path = stack.map(\.name).joined(separator: " / ")
        return stack.count > 1 ? path : "\(profile.kind.title) · 当前媒体源"
    }

    /// 首次进入频道时读取根媒体库。
    private func loadInitialContent() async {
        guard stack.isEmpty else { return }
        stack = [(nil, profile.name)]
        await load(key: nil)
    }

    /// 打开文件夹，或把单个视频交给导入预览确认。
    /// - Parameter entry: 当前媒体服务器条目。
    private func select(_ entry: MediaSourceEntry) async {
        if entry.isDirectory, let key = entry.navigationKey {
            stack.append((key, entry.name))
            entries = []
            await load(key: key)
        } else if let item = await makeItem(entry: entry, collectionID: nil, collectionTitle: nil, index: nil) {
            pendingImport = MediaImportDraft(
                title: entry.name,
                items: [item],
                prefersMergedCollection: false
            )
        }
    }

    /// 递归读取一个剧集或文件夹，并把其中视频添加为合集。
    /// - Parameter entry: 用户点击合集按钮的目录。
    private func addDirectory(_ entry: MediaSourceEntry) async {
        guard let key = entry.navigationKey else { return }
        await addCollection(key: key, title: entry.name, prefersMerged: true)
    }

    /// 把当前频道目录的全部可播放项目添加为合集。
    private func addCurrentDirectory() async {
        await addCollection(
            key: stack.last?.key,
            title: stack.last?.name ?? profile.name,
            prefersMerged: false
        )
    }

    /// 收集目录下最多 500 个视频并生成有序媒体库合集。
    /// - Parameters:
    ///   - key: MediaBrowser 项目 ID 或 Plex API 路径。
    ///   - title: 合集显示名称。
    private func addCollection(key: String?, title: String, prefersMerged: Bool) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let firstLevel = try await fetchEntries(key: key)
            var groups: [(key: String, title: String, entries: [MediaSourceEntry])] = []
            let directPlayable = firstLevel.filter(\.isPlayable)
            if !directPlayable.isEmpty {
                groups.append((key ?? "root", title, directPlayable))
            }
            for directory in firstLevel where directory.isDirectory {
                guard groups.reduce(0, { $0 + $1.entries.count }) < 500,
                      let childKey = directory.navigationKey else { continue }
                let playable = try await collectPlayable(key: childKey, depth: 0)
                if !playable.isEmpty {
                    groups.append((childKey, directory.name, playable))
                }
            }
            if groups.isEmpty {
                let playable = try await collectPlayable(key: key, depth: 0)
                if !playable.isEmpty { groups = [(key ?? "root", title, playable)] }
            }
            guard !groups.isEmpty else {
                errorMessage = "\(title) 中没有可播放视频"
                return
            }
            var items: [LibraryItem] = []
            for group in groups {
                let collectionID = "\(profile.kind.rawValue):\(profile.id):\(group.key)"
                for (offset, entry) in sortedPlayableEntries(group.entries).enumerated() where items.count < 500 {
                    if let item = await makeItem(
                        entry: entry,
                        collectionID: collectionID,
                        collectionTitle: group.title,
                        index: entry.index ?? offset + 1
                    ) {
                        items.append(item)
                    }
                }
            }
            guard !items.isEmpty else { throw MediaSourceError.invalidResponse }
            pendingImport = MediaImportDraft(
                title: title,
                items: items,
                prefersMergedCollection: prefersMerged || groups.count == 1
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 递归收集剧集、季度或文件夹中的可播放条目。
    /// - Parameters:
    ///   - key: 当前目录标识。
    ///   - depth: 递归深度，最多四层以避免扫描整台服务器。
    /// - Returns: 按季度、集号和名称排列的可播放项目。
    private func collectPlayable(key: String?, depth: Int) async throws -> [MediaSourceEntry] {
        guard depth <= 4 else { return [] }
        let values = try await fetchEntries(key: key)
        var result = values.filter(\.isPlayable)
        for directory in values where directory.isDirectory {
            guard result.count < 500, let childKey = directory.navigationKey else { continue }
            result.append(contentsOf: try await collectPlayable(key: childKey, depth: depth + 1))
        }
        return sortedPlayableEntries(result)
    }

    /// 按服务端季度、集号和自然名称稳定排列可播放条目。
    /// - Parameter entries: 递归扫描到的视频条目。
    /// - Returns: 可直接用于合集编号的有序条目。
    private func sortedPlayableEntries(_ entries: [MediaSourceEntry]) -> [MediaSourceEntry] {
        entries.sorted { left, right in
            if left.seasonIndex != right.seasonIndex {
                if let leftSeason = left.seasonIndex, let rightSeason = right.seasonIndex {
                    return leftSeason < rightSeason
                }
                return left.seasonIndex != nil
            }
            if left.index != right.index {
                if let leftIndex = left.index, let rightIndex = right.index {
                    return leftIndex < rightIndex
                }
                return left.index != nil
            }
            return left.name.localizedStandardCompare(right.name) == .orderedAscending
        }
    }

    /// 把统一媒体条目转换为带认证引用的 LibraryItem。
    /// - Parameters:
    ///   - entry: 可播放媒体条目。
    ///   - collectionID: 可选合集 ID。
    ///   - collectionTitle: 可选合集名称。
    ///   - index: 合集顺序。
    /// - Returns: 地址无效时返回 nil。
    private func makeItem(
        entry: MediaSourceEntry,
        collectionID: String?,
        collectionTitle: String?,
        index: Int?
    ) async -> LibraryItem? {
        guard let streamPath = entry.streamPath else { return nil }
        do {
            let url: URL
            if profile.kind == .plex {
                url = try await plexClient.streamURL(profile: profile, streamPath: streamPath)
            } else if profile.kind == .synology {
                url = try await SynologyFileStationClient().streamURL(
                    profile: profile,
                    path: streamPath
                )
            } else {
                url = try await mediaBrowserClient.streamURL(profile: profile, itemID: streamPath)
            }
            return LibraryItem(
                remoteURL: url,
                name: entry.name,
                stableID: entry.id,
                sourceName: profile.kind.title,
                artworkURL: artworkURL(for: entry),
                sourceProfileID: profile.id,
                serverItemID: entry.id,
                serverMediaSourceID: entry.mediaSourceID,
                collectionID: collectionID,
                collectionTitle: collectionTitle,
                collectionIndex: index,
                season: entry.seasonIndex,
                episode: entry.index
            )
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    /// 把媒体服务器返回的相对海报路径转换成完整 URL。
    /// - Parameter entry: 当前媒体条目。
    /// - Returns: 可带认证头下载的海报地址。
    private func artworkURL(for entry: MediaSourceEntry) -> URL? {
        guard let server = profile.serverURL,
              let path = entry.artworkPath,
              !path.isEmpty else { return nil }
        return URL(string: path, relativeTo: server)?.absoluteURL
    }

    /// 返回当前媒体类型适合的 SF Symbol。
    /// - Parameter entry: 媒体服务器条目。
    /// - Returns: 文件夹、剧集、电影或普通视频图标。
    private func symbol(for entry: MediaSourceEntry) -> String {
        if entry.isDirectory { return entry.type.lowercased().contains("series") || entry.type == "show" ? "tv" : "folder.fill" }
        if entry.type.lowercased().contains("episode") { return "play.square" }
        if entry.type.lowercased().contains("movie") { return "film" }
        return "play.rectangle"
    }

    /// 立即退回单层媒体目录；读取完成前忽略重复返回。
    private func goBack() {
        guard stack.count > 1, !isNavigatingBack,
              Date().timeIntervalSince(lastBackNavigation) > 0.35 else { return }
        lastBackNavigation = Date()
        isNavigatingBack = true
        stack.removeLast()
        entries = []
        let parentKey = stack.last?.key
        Task {
            await load(key: parentKey)
            isNavigatingBack = false
        }
    }

    /// 遥控器返回键在子目录退一层，在媒体源根目录回到连接列表。
    private func handleExitCommand() {
        guard !isNavigatingBack,
              Date().timeIntervalSince(lastBackNavigation) > 0.35 else { return }
        if stack.count > 1 {
            goBack()
        } else {
            dismiss()
        }
    }

    /// 读取指定媒体服务器目录并更新界面。
    /// - Parameter key: MediaBrowser 项目 ID 或 Plex API 路径。
    private func load(key: String?) async {
        let requestID = UUID()
        loadRequestID = requestID
        isLoading = true
        errorMessage = nil
        defer { if loadRequestID == requestID { isLoading = false } }
        do {
            let loadedEntries = try await fetchEntries(key: key)
            guard loadRequestID == requestID else { return }
            entries = loadedEntries
        } catch {
            guard loadRequestID == requestID else { return }
            entries = []
            errorMessage = error.localizedDescription
        }
    }

    /// 根据媒体源类型调用 MediaBrowser JSON 或 Plex XML 客户端。
    /// - Parameter key: 当前目录标识。
    /// - Returns: 统一媒体条目列表。
    private func fetchEntries(key: String?) async throws -> [MediaSourceEntry] {
        if profile.kind == .plex {
            return try await plexClient.items(profile: profile, navigationKey: key)
        }
        if profile.kind == .synology {
            return try await SynologyFileStationClient().items(profile: profile, parentPath: key)
        }
        return try await mediaBrowserClient.items(profile: profile, parentID: key)
    }
}

/// 媒体服务器组合行的内嵌按钮样式，让主操作和“加入”共享底板且焦点互不挤压。
#if os(tvOS)
/// 目录内的主操作与加入按钮分别持有稳定焦点，不依赖滚动索引接管遥控器。
private enum TVDirectoryFocus: Hashable {
    case current, back, home, parent, search, filter
    case browse(String), add(String)
}

/// 仅在目录按钮失去焦点且没有加载任务时恢复焦点，不干预正常方向移动和输入框。
private struct TVDirectoryFocusRecovery: ViewModifier {
    let focus: FocusState<TVDirectoryFocus?>.Binding
    let entryIDs: [String]
    let isLoading: Bool
    @State private var lastFocus: TVDirectoryFocus?

    /// 等待系统焦点切换完成，再恢复仍然存在的条目；正常获焦会取消等待。
    func body(content: Content) -> some View {
        content
            .onChange(of: focus.wrappedValue) { _, value in
                if let value { lastFocus = value }
            }
            .task(id: focus.wrappedValue == nil && !isLoading && !entryIDs.isEmpty) {
                guard focus.wrappedValue == nil, !isLoading, !entryIDs.isEmpty else { return }
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                guard focus.wrappedValue == nil, !Task.isCancelled else { return }
                switch lastFocus {
                case .browse(let id) where entryIDs.contains(id), .add(let id) where entryIDs.contains(id):
                    focus.wrappedValue = lastFocus
                case .browse, .add, nil:
                    if let id = entryIDs.first { focus.wrappedValue = .browse(id) }
                default:
                    break
                }
            }
    }
}

/// 关闭 tvOS 独立的快速滚动索引；SwiftUI 的 scrollIndicators 不控制该覆盖层。
private struct TVDirectoryScrollConfiguration: UIViewRepresentable {
    /// 创建不接收触摸、也不参与焦点的滚动配置标记。
    func makeUIView(context: Context) -> ScrollMarker {
        let view = ScrollMarker()
        view.isUserInteractionEnabled = false
        return view
    }

    /// SwiftUI 复用目录内容时重新应用配置。
    func updateUIView(_ uiView: ScrollMarker, context: Context) {
        uiView.configureScrollView()
    }

    final class ScrollMarker: UIView {
        /// 加入原生视图树后，仅配置包裹当前目录内容的最近滚动容器。
        override func didMoveToWindow() {
            super.didMoveToWindow()
            configureScrollView()
        }

        /// 禁用会遮住右侧加号并接管遥控导航的索引，保留正常滚动行为。
        func configureScrollView() {
            var ancestor = superview
            while let view = ancestor {
                if let scrollView = view as? UIScrollView {
                    scrollView.indexDisplayMode = .alwaysHidden
                    scrollView.showsVerticalScrollIndicator = false
                    scrollView.showsHorizontalScrollIndicator = false
                    return
                }
                ancestor = view.superview
            }
        }
    }
}

/// 目录侧栏的来源信息，图标与长名称分行，不再挤在一条标题中。
private struct TVDirectoryLocation: View {
    let title: String
    let detail: String
    let symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Image(systemName: symbol)
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(KanataTheme.accent)
                .frame(width: 72, height: 72)
                .background(KanataTheme.surface, in: RoundedRectangle(cornerRadius: 22))
            Text(title)
                .font(.system(size: 34, weight: .bold))
                .lineLimit(3)
            Text(detail)
                .font(.system(size: 21))
                .foregroundStyle(.secondary)
                .lineLimit(3)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 12)
    }
}

/// 固定目录侧栏，右侧独立滚动，让浏览、返回和加入操作始终可达。
private struct TVDirectoryLayout<Sidebar: View, Rows: View>: View {
    let title: String
    let count: Int
    let sidebar: Sidebar
    let rows: Rows

    /// 复用 WebDAV 与媒体服务器的双栏布局，保留各自数据逻辑。
    init(title: String, count: Int, @ViewBuilder sidebar: () -> Sidebar, @ViewBuilder rows: () -> Rows) {
        self.title = title
        self.count = count
        self.sidebar = sidebar()
        self.rows = rows()
    }

    var body: some View {
        HStack(alignment: .top, spacing: 44) {
            VStack(alignment: .leading, spacing: 24) {
                sidebar
                Spacer(minLength: 0)
            }
            .frame(width: 380)
            .focusSection()
            VStack(alignment: .leading, spacing: 24) {
                HStack {
                    Text(title).font(.title2.bold())
                    Spacer()
                    Text("\(count) 项").font(.callout).foregroundStyle(.secondary)
                }
                ScrollView {
                    LazyVStack(spacing: 16) { rows }
                        .padding(6)
                        .background(TVDirectoryScrollConfiguration())
                }
                .scrollIndicators(.hidden)
                .focusSection()
            }
        }
        .padding(.horizontal, 72)
        .padding(.top, 32)
        .padding(.bottom, 40)
    }
}
#endif

private struct MediaServerJoinedButtonStyle: ButtonStyle {
    let cornerRadius: CGFloat
    #if os(tvOS)
    @Environment(\.isFocused) private var isFocused
    #endif

    /// 绘制向内收的焦点背景与边框，保持组合行外框和尺寸稳定。
    /// - Parameter configuration: SwiftUI 按钮状态。
    /// - Returns: 不缩放、不越过相邻操作区域的按钮视图。
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(focusBackground)
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(focusBorder, lineWidth: focusBorderWidth)
            }
            .contentShape(Rectangle())
            #if os(tvOS)
            .focusEffectDisabled()
            #endif
            .opacity(configuration.isPressed ? 0.72 : 1)
    }

    /// 返回当前焦点对应的内嵌背景色。
    private var focusBackground: Color {
        #if os(tvOS)
        isFocused ? KanataTheme.elevatedSurface : KanataTheme.surface
        #else
        KanataTheme.surface
        #endif
    }

    /// 返回当前焦点对应的内嵌边框色。
    private var focusBorder: Color {
        #if os(tvOS)
        isFocused ? Color.primary.opacity(0.92) : .clear
        #else
        KanataTheme.separator
        #endif
    }

    /// 返回当前焦点对应的内嵌边框宽度。
    private var focusBorderWidth: CGFloat {
        #if os(tvOS)
        isFocused ? 3 : 0
        #else
        1
        #endif
    }
}

private extension MediaSourceEntry {
    /// 把服务端类型转换成用户可读的中文分类。
    var typeLabel: String {
        switch type.lowercased() {
        case "movie": "电影"
        case "episode": "剧集"
        case "series", "show": "电视剧 / 动画"
        case "season": "季度"
        case "collectionfolder", "userview": "媒体库"
        default: isDirectory ? "文件夹" : "视频"
        }
    }
}

/// 在媒体源目录滚动时复用已经缩放解码的海报，减少网络与图片解码开销。
@MainActor
private final class MediaSourceArtworkCache {
    static let shared = MediaSourceArtworkCache()
    private let images = NSCache<NSString, UIImage>()

    /// 创建自动受系统内存压力管理的海报缓存。
    private init() {
        images.countLimit = 100
        images.totalCostLimit = 96 * 1_024 * 1_024
    }

    /// 返回地址对应的缓存海报。
    /// - Parameter key: 海报 URL 字符串。
    /// - Returns: 已经完成缩放解码的图片；不存在时返回 nil。
    func image(for key: String) -> UIImage? {
        images.object(forKey: key as NSString)
    }

    /// 保存海报并用像素内存估算缓存成本。
    /// - Parameters:
    ///   - image: 已经完成缩放解码的海报。
    ///   - key: 海报 URL 字符串。
    func insert(_ image: UIImage, for key: String) {
        let pixels = Int(image.size.width * image.scale * image.size.height * image.scale)
        images.setObject(image, forKey: key as NSString, cost: pixels * 4)
    }
}

/// 下载带媒体服务器认证头的频道海报。
private struct MediaServerArtworkView: View {
    @Environment(MediaSpace.self) private var space
    let url: URL?
    let headers: [String: String]
    let fallbackSymbol: String
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(.secondary.opacity(0.12))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: fallbackSymbol)
                    .foregroundStyle(KanataTheme.accent)
            }
        }
        .frame(width: 54, height: 72)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .task(id: url) { await load() }
    }

    /// 下载海报并校验 HTTP 与图片数据。
    private func load() async {
        guard let url else { return }
        let key = url.absoluteString
        if !space.isPrivate, let cached = MediaSourceArtworkCache.shared.image(for: key) {
            image = cached
            return
        }
        var request = URLRequest(url: url)
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        request.cachePolicy = .returnCacheDataElseLoad
        guard let (data, response) = try? await space.session.data(for: request),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let source = UIImage(data: data),
              let value = await source.byPreparingThumbnail(ofSize: CGSize(width: 216, height: 288)) else { return }
        if !space.isPrivate { MediaSourceArtworkCache.shared.insert(value, for: key) }
        image = value
    }
}

#if os(iOS)
/// 在应用内打开 Plex 官方授权页，避免切到外部浏览器触发空间锁定。
private struct PlexLoginBrowser: UIViewControllerRepresentable {
    let url: URL

    /// 用系统浏览器加载本次授权链接。
    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }

    /// 链接在本次授权期间固定，界面刷新时保留登录进度。
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
#endif
