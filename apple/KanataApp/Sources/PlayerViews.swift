import AVFoundation
import AVKit
import KanataCore
import KanataRender
import KSPlayer
import SwiftUI
import UIKit
import UniformTypeIdentifiers

#if os(tvOS)
/// 将抽屉标题与关闭操作限制在面板内，避免系统工具栏漂浮到视频上。
struct TVPlayerPanelHeader: View {
    let title: String
    let onClose: () -> Void
    var autofocus = true
    @FocusState private var isCloseFocused: Bool

    var body: some View {
        HStack {
            Text(title).font(.system(size: 32, weight: .bold))
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 22, weight: .semibold))
                    .frame(width: 56, height: 56)
            }
            .buttonStyle(KanataTVActionButtonStyle())
            .focused($isCloseFocused)
            .accessibilityLabel("完成")
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 36)
        .padding(.vertical, 24)
        .onAppear(perform: focusCloseButton)
    }

    /// 抽屉展开后接管焦点，向下即可进入设置列表。
    private func focusCloseButton() {
        guard autofocus else { return }
        Task { @MainActor in
            await Task.yield()
            isCloseFocused = true
        }
    }
}
#endif

/// 管理 AVPlayerLayer 关联的画中画控制器，避免 SwiftUI 重建时丢失引用。
@MainActor
final class PlayerSurfaceController {
    private weak var containerView: VideoSurface.PlayerContainerView?

    /// 绑定当前承载视频图层的 UIKit 视图。
    /// - Parameter view: SwiftUI 当前创建的容器。
    func attach(_ view: VideoSurface.PlayerContainerView) {
        containerView = view
        view.preparePictureInPicture()
    }

    /// 启动或停止系统画中画；设备不支持时安全忽略。
    func togglePictureInPicture() {
        containerView?.togglePictureInPicture()
    }

    /// 当前设备是否支持画中画。
    var isPictureInPictureSupported: Bool {
        AVPictureInPictureController.isPictureInPictureSupported()
    }
}

/// 在 SwiftUI 状态与 UIKit 弹幕画布之间转发数据，并处理两者创建顺序不确定的问题。
@MainActor
final class DanmakuCanvasBridge {
    private weak var canvas: DanmakuCanvasView?
    private var items: [DanmakuItem] = []
    private var time: Double = 0
    private var rate: Double = 0

    /// 绑定新创建的画布，并立即补发最新弹幕与播放时间。
    /// - Parameter canvas: SwiftUI 当前承载的弹幕画布。
    func attach(_ canvas: DanmakuCanvasView) {
        self.canvas = canvas
        canvas.load(items: items)
        canvas.sync(time: time, rate: rate)
    }

    /// 保存并转发整集弹幕；画布尚未创建时仅缓存数据。
    /// - Parameter items: 已按时间升序排列的弹幕列表。
    func load(items: [DanmakuItem]) {
        self.items = items
        canvas?.load(items: items)
    }

    /// 保存并转发播放器时间，保证后创建的画布能恢复到当前进度。
    /// - Parameters:
    ///   - time: 当前播放时间，单位秒。
    ///   - rate: 当前播放速率，暂停时为 0。
    func sync(time: Double, rate: Double) {
        self.time = time
        self.rate = rate
        canvas?.sync(time: time, rate: rate)
    }
}

/// 承载 AVPlayerLayer 的视频画面层
struct VideoSurface: UIViewRepresentable {
    let player: AVPlayer?
    let videoGravity: AVLayerVideoGravity
    let allowsPictureInPicture: Bool
    let controller: PlayerSurfaceController

    /// 内部视图：让 AVPlayerLayer 成为 layerClass，随视图自动布局
    final class PlayerContainerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }

        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        private var pictureInPictureController: AVPictureInPictureController?
        private var pictureInPicturePossibilityObservation: NSKeyValueObservation?
        private var startsPictureInPictureWhenReady = false

        /// 在图层已有播放器后创建系统画中画控制器。
        func preparePictureInPicture() {
            guard AVPictureInPictureController.isPictureInPictureSupported(),
                  pictureInPictureController == nil else { return }
            guard let controller = AVPictureInPictureController(playerLayer: playerLayer) else { return }
#if os(iOS)
            controller.canStartPictureInPictureAutomaticallyFromInline = true
#endif
            pictureInPictureController = controller
            pictureInPicturePossibilityObservation = controller.observe(
                \.isPictureInPicturePossible,
                options: [.initial, .new]
            ) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self,
                          let controller = self.pictureInPictureController,
                          self.startsPictureInPictureWhenReady,
                          controller.isPictureInPicturePossible else { return }
                    self.startsPictureInPictureWhenReady = false
                    controller.startPictureInPicture()
                }
            }
        }

        /// 切换系统画中画状态。
        func togglePictureInPicture() {
            preparePictureInPicture()
            guard let pictureInPictureController else { return }
            if pictureInPictureController.isPictureInPictureActive {
                startsPictureInPictureWhenReady = false
                pictureInPictureController.stopPictureInPicture()
            } else if pictureInPictureController.isPictureInPicturePossible {
                startsPictureInPictureWhenReady = false
                pictureInPictureController.startPictureInPicture()
            } else {
                startsPictureInPictureWhenReady = true
            }
        }
    }

    func makeUIView(context: Context) -> PlayerContainerView {
        let view = PlayerContainerView()
        view.backgroundColor = .black
        view.playerLayer.videoGravity = videoGravity
        if allowsPictureInPicture { controller.attach(view) }
        return view
    }

    func updateUIView(_ uiView: PlayerContainerView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
        if uiView.playerLayer.videoGravity != videoGravity {
            uiView.playerLayer.videoGravity = videoGravity
        }
        if allowsPictureInPicture { uiView.preparePictureInPicture() }
    }
}

/// 承载 KSPlayer/FFmpeg 视频画面的 SwiftUI 容器，用于 MKV 等系统播放器不稳定支持的格式。
struct UniversalVideoSurface: UIViewRepresentable {
    let playerLayer: KSPlayerLayer?
    let contentMode: UIView.ContentMode

    /// 创建透明容器，实际渲染视图由播放内核提供。
    /// - Parameter context: SwiftUI 表示层上下文。
    /// - Returns: 用于固定内核视图约束的容器。
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        attachPlayerView(to: view)
        return view
    }

    /// 播放内核或缩放模式变化时更新实际渲染视图。
    /// - Parameters:
    ///   - uiView: 当前 SwiftUI 容器。
    ///   - context: SwiftUI 表示层上下文。
    func updateUIView(_ uiView: UIView, context: Context) {
        attachPlayerView(to: uiView)
        playerLayer?.player.contentMode = contentMode
    }

    /// 把内核 UIView 约束到整个播放器容器，避免切换解码器后尺寸漂移。
    /// - Parameter container: SwiftUI 创建的外层容器。
    private func attachPlayerView(to container: UIView) {
        guard let playerView = playerLayer?.player.view else { return }
        playerLayer?.player.contentMode = contentMode
        guard playerView.superview !== container else { return }
        container.subviews.forEach { $0.removeFromSuperview() }
        playerView.removeFromSuperview()
        playerView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(playerView)
        NSLayoutConstraint.activate([
            playerView.topAnchor.constraint(equalTo: container.topAnchor),
            playerView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            playerView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            playerView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
    }
}

#if os(iOS)
/// 系统 AirPlay 路由选择按钮。
struct AirPlayRouteButton: UIViewRepresentable {
    var isVisuallyHidden = false

    /// 创建原生路由选择器，使用动态前景色同时适配浅色设置页和深色播放器。
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = true
        view.accessibilityLabel = "选择 AirPlay 设备"
        applyColors(to: view)
        return view
    }

    /// 路由状态由系统维护，仅同步可见性对应的动态颜色。
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        applyColors(to: uiView)
    }

    /// 配置可见图标或整行透明命中层使用的颜色。
    /// - Parameter view: 系统 AirPlay 路由选择器。
    private func applyColors(to view: AVRoutePickerView) {
        view.tintColor = isVisuallyHidden ? .clear : .label
        view.activeTintColor = isVisuallyHidden ? .clear : .systemCyan
    }
}
#endif

/// 弹幕渲染层的 SwiftUI 包装。
/// 时间同步不走 SwiftUI 的状态更新，而是由 ViewModel 持有画布引用后直接调用，
/// 避免每 0.1 秒触发一次视图 diff。
struct DanmakuOverlay: UIViewRepresentable {
    let config: DanmakuRenderConfig
    var isRenderingSuspended = false
    /// 画布创建后回传，供上层直接驱动
    let onCreate: (DanmakuCanvasView) -> Void

    /// 创建画布并应用当前可见状态，后台播放不启动被遮挡的绘制。
    func makeUIView(context: Context) -> DanmakuCanvasView {
        let view = DanmakuCanvasView()
        view.isRenderingSuspended = isRenderingSuspended
        view.config = config
        onCreate(view)
        return view
    }

    /// 更新配置和遮挡状态，不修改用户保存的弹幕开关。
    func updateUIView(_ uiView: DanmakuCanvasView, context: Context) {
        uiView.isRenderingSuspended = isRenderingSuspended
        if uiView.config != config {
            uiView.config = config
        }
    }
}

/// 弹幕设置面板（FR-DMK-103 / FR-SYNC-001）。
/// Apple TV 把播放中常用的开关、密度和延迟放在最上方。
struct DanmakuSettingsPanel: View {
    @Binding var config: DanmakuRenderConfig
    @Binding var offset: Double
    let onOffsetChanged: () -> Void
    let onDismissPanel: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var fontOptions = DanmakuFontRegistry.availableFonts()
    @State private var isImportingFont = false
    @State private var fontImportError: String?
    #if os(tvOS)
    @FocusState private var displayToggleFocused: Bool
    #endif

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                #if os(tvOS)
                TVPlayerPanelHeader(title: "弹幕设置", onClose: closePanel, autofocus: false)
                #endif
            KanataSettingsForm(playerPanel: true) {
                #if os(tvOS)
                Section("显示与同步") {
                    Toggle("显示弹幕", isOn: $config.enabled)
                        .focused($displayToggleFocused)
                        .task {
                            await Task.yield()
                            displayToggleFocused = true
                        }
                    TVValueAdjuster(
                        title: "同屏上限",
                        value: "\(config.densityLimit) 条",
                        onDecrement: { config.densityLimit = max(25, config.densityLimit - 25) },
                        onIncrement: { config.densityLimit = min(500, config.densityLimit + 25) }
                    )
                    TVValueAdjuster(
                        title: "弹幕延迟", value: offsetLabel,
                        onDecrement: {
                            offset -= TimelineResolver.offsetStep
                            onOffsetChanged()
                        },
                        onIncrement: {
                            offset += TimelineResolver.offsetStep
                            onOffsetChanged()
                        },
                        onReset: {
                            offset = 0
                            onOffsetChanged()
                        }
                    )
                    displayAreaPicker
                }
                #endif
                Section("清晰样式") {
                    Button {
                        applyReadableDanmakuStyle()
                    } label: {
                        KanataRowLabel(
                            title: "应用清晰细描边样式",
                            detail: "常规字重、白字、细黑边与柔和阴影",
                            symbol: "textformat"
                        )
                    }
                    .buttonStyle(KanataSecondaryButtonStyle())
                }

                Section("字体大小") {
                    #if os(tvOS)
                    TVValueAdjuster(
                        title: "字号比例",
                        value: "\(Int(config.fontScale * 100))%",
                        onDecrement: { config.fontScale = max(0.5, config.fontScale - 0.05) },
                        onIncrement: { config.fontScale = min(2, config.fontScale + 0.05) }
                    )
                    #else
                    HStack {
                        Text("\(Int(config.fontScale * 100))%")
                            .monospacedDigit()
                            .frame(width: 60, alignment: .leading)
                        Slider(value: $config.fontScale, in: 0.5...2.0, step: 0.05)
                    }
                    #endif
                    #if os(tvOS)
                    TVDanmakuScalePicker(selection: $config.fontScale)
                    #else
                    Picker("快捷档位", selection: $config.fontScale) {
                        Text("小").tag(0.75)
                        Text("清晰").tag(0.9)
                        Text("中").tag(1.1)
                        Text("大").tag(1.35)
                    }
                    .pickerStyle(.segmented)
                    #endif
                }

                Section("弹幕字体") {
                    #if os(tvOS)
                    TVDanmakuFontPicker(options: fontOptions, selection: selectedFontName)
                    Text("Apple TV 支持上方内置字体；字体文件导入目前仅在 iPhone 和 iPad 提供。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    #else
                    Picker("字体", selection: selectedFontName) {
                        ForEach(fontOptions) { option in
                            Text(option.title).tag(option.id)
                        }
                    }
                    Button {
                        isImportingFont = true
                    } label: {
                        Label("导入字体文件", systemImage: "text.badge.plus")
                    }
                    Text("支持 TTF、OTF 和 TTC；字体仅保存在本机应用目录，不会上传。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    #endif
                }

                #if !os(tvOS)
                Section("弹幕延迟") {
                    delayControls
                    Slider(value: $offset, in: -120...120, step: TimelineResolver.offsetStep) { editing in
                        if !editing { onOffsetChanged() }
                    }
                    Text("正值表示弹幕延后播放。设置会按季记住，同季其他集自动沿用。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                #endif

                Section("显示") {
                    #if !os(tvOS)
                    Toggle("显示弹幕", isOn: $config.enabled)
                    #endif
                    #if os(tvOS)
                    TVValueAdjuster(
                        title: "不透明度",
                        value: "\(Int(config.opacity * 100))%",
                        onDecrement: { config.opacity = max(0.1, config.opacity - 0.05) },
                        onIncrement: { config.opacity = min(1, config.opacity + 0.05) }
                    )
                    #else
                    HStack {
                        Text("不透明度")
                        Slider(value: $config.opacity, in: 0.1...1.0, step: 0.05)
                        Text("\(Int(config.opacity * 100))%").monospacedDigit().frame(width: 50)
                    }
                    #endif
                    #if !os(tvOS)
                    displayAreaPicker
                    #endif
                    #if os(tvOS)
                    TVValueAdjuster(
                        title: "滚动速度",
                        value: String(format: "%.1f 秒", config.scrollDuration),
                        onDecrement: { config.scrollDuration = max(3, config.scrollDuration - 0.5) },
                        onIncrement: { config.scrollDuration = min(15, config.scrollDuration + 0.5) }
                    )
                    #else
                    HStack {
                        Text("滚动速度")
                        Slider(value: $config.scrollDuration, in: 3...15, step: 0.5)
                        Text("\(config.scrollDuration, specifier: "%.1f")s").monospacedDigit().frame(width: 50)
                    }
                    #endif
                    Toggle("加粗", isOn: $config.bold)
                    Toggle("合并重复弹幕", isOn: $config.mergeDuplicates)
                    #if os(tvOS)
                    TVValueAdjuster(
                        title: "描边宽度",
                        value: String(format: "%.1f", config.strokeWidth),
                        onDecrement: { config.strokeWidth = max(0, config.strokeWidth - 0.25) },
                        onIncrement: { config.strokeWidth = min(3, config.strokeWidth + 0.25) }
                    )
                    #else
                    HStack {
                        Text("描边")
                        Slider(value: $config.strokeWidth, in: 0...3, step: 0.25)
                        Text("\(config.strokeWidth, specifier: "%.2g")").monospacedDigit().frame(width: 36)
                    }
                    HStack {
                        Text("同屏上限")
                        Slider(
                            value: Binding(
                                get: { Double(config.densityLimit) },
                                set: { config.densityLimit = Int($0) }
                            ),
                            in: 50...500,
                            step: 50
                        )
                        Text("\(config.densityLimit)").monospacedDigit().frame(width: 40)
                    }
                    #endif
                }

                Section("弹幕类型") {
                    modeToggle("滚动", mode: .scroll)
                    modeToggle("顶部", mode: .top)
                    modeToggle("底部", mode: .bottom)
                    modeToggle("逆向", mode: .reverse)
                }

                Section("屏蔽") {
                    Toggle("屏蔽彩色弹幕", isOn: $config.blockRules.blockColorful)
                    Toggle("相同内容只显示一次", isOn: $config.blockRules.blockRepeated)
                    TextField("屏蔽关键词，用逗号分隔", text: keywordsText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Text("关键词会立即应用到当前视频；可同时填写中文逗号和英文逗号。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section {
                    Button("恢复默认弹幕样式", role: .destructive) {
                        config = DanmakuRenderConfig()
                        #if os(tvOS)
                        config.fontScale = 1.3
                        #endif
                        offset = 0
                        onOffsetChanged()
                    }
                }
            }
            .kanataFormBackground()
            #if !os(tvOS)
            .navigationTitle("弹幕设置")
            .kanataInlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", action: closePanel)
                        .kanataToolbarTextButton()
                }
            }
            #endif
            .kanataFileImporter(
                isPresented: $isImportingFont,
                allowedContentTypes: fontFileTypes,
                allowsMultipleSelection: false,
                onCompletion: handleFontImport
            )
            .alert(
                "无法导入字体",
                isPresented: Binding(
                    get: { fontImportError != nil },
                    set: { if !$0 { fontImportError = nil } }
                )
            ) {
                Button("好", role: .cancel) {}
            } message: {
                Text(fontImportError ?? "未知错误")
            }
            }
            .background(KanataTheme.background.opacity(0.96))
        }
    }

    /// 将全部显示范围集中在一个菜单中，避免两组选项状态不一致。
    private var displayAreaPicker: some View {
        Picker("显示区域", selection: $config.displayArea) {
            Text("1/4 屏").tag(DanmakuDisplayArea.quarter)
            Text("半屏").tag(DanmakuDisplayArea.half)
            Text("3/4 屏").tag(DanmakuDisplayArea.threeQuarters)
            Text("全屏").tag(DanmakuDisplayArea.full)
            Text("仅顶部").tag(DanmakuDisplayArea.topOnly)
            Text("仅底部").tag(DanmakuDisplayArea.bottomOnly)
        }
    }

    /// 播放中直接调整弹幕时间偏移，并保持与现有季级记忆逻辑一致。
    private var delayControls: some View {
        HStack {
            Text(offsetLabel)
                .monospacedDigit()
                .frame(width: 80, alignment: .leading)
            Spacer()
            Button {
                offset -= TimelineResolver.offsetStep
                onOffsetChanged()
            } label: {
                Image(systemName: "minus.circle.fill").font(.title2)
            }
            Button {
                offset += TimelineResolver.offsetStep
                onOffsetChanged()
            } label: {
                Image(systemName: "plus.circle.fill").font(.title2)
            }
            Button("归零") {
                offset = 0
                onOffsetChanged()
            }
            .font(.footnote)
        }
        .buttonStyle(.plain)
    }

    /// 根据承载方式关闭系统 Sheet 或 tvOS 右侧抽屉。
    private func closePanel() {
        if let onDismissPanel {
            onDismissPanel()
        } else {
            dismiss()
        }
    }

    /// 把可空字体名映射成 Picker 使用的字符串。
    private var selectedFontName: Binding<String> {
        Binding(
            get: { config.fontName ?? "" },
            set: { config.fontName = $0.isEmpty ? nil : $0 }
        )
    }

    /// 应用参考主流视频网站观感的常规字重、细描边和柔和阴影配置。
    private func applyReadableDanmakuStyle() {
        config.fontName = nil
        #if os(tvOS)
        config.fontScale = 1.3
        #else
        config.fontScale = 0.9
        #endif
        config.opacity = 1
        config.lineSpacing = 7
        config.bold = false
        config.strokeWidth = 0.6
    }

    /// 返回字体文件选择器允许显示的类型。
    private var fontFileTypes: [UTType] {
        ["ttf", "otf", "ttc"].compactMap { UTType(filenameExtension: $0) }
    }

    /// 读取安全作用域字体文件、注册字体并立刻切换为新字体。
    /// - Parameter result: 系统文件选择器结果。
    private func handleFontImport(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else { return }
            let hasAccess = url.startAccessingSecurityScopedResource()
            defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
            let fontName = try DanmakuFontRegistry.importFont(from: url)
            fontOptions = DanmakuFontRegistry.availableFonts()
            config.fontName = fontName
        } catch {
            fontImportError = error.localizedDescription
        }
    }

    /// 当前偏移的显示文案，带正负号
    private var offsetLabel: String {
        String(format: "%@%.1fs", offset >= 0 ? "+" : "", offset)
    }

    /// 把屏蔽关键词数组映射成逗号分隔的可编辑文本。
    private var keywordsText: Binding<String> {
        Binding(
            get: { config.blockRules.keywords.joined(separator: "，") },
            set: { value in
                config.blockRules.keywords = value
                    .split(whereSeparator: { $0 == "," || $0 == "，" })
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            }
        )
    }

    /// 单个弹幕模式的开关
    private func modeToggle(_ title: String, mode: DanmakuMode) -> some View {
        Toggle(title, isOn: Binding(
            get: { config.modeFilter.contains(mode) },
            set: { isOn in
                if isOn { config.modeFilter.insert(mode) } else { config.modeFilter.remove(mode) }
            }
        ))
    }
}

#if os(tvOS)
/// tvOS 弹幕字号快捷选择器，避免系统浅色高亮与白字重叠。
private struct TVDanmakuScalePicker: View {
    @Binding var selection: Double
    private let options: [(title: String, value: Double)] = [
        ("小", 0.75),
        ("清晰", 0.9),
        ("中", 1.1),
        ("大", 1.35),
    ]

    var body: some View {
        HStack(spacing: 14) {
            ForEach(options, id: \.value) { option in
                Button {
                    selection = option.value
                } label: {
                    Label(
                        option.title,
                        systemImage: isSelected(option.value) ? "checkmark.circle.fill" : "circle"
                    )
                    .font(.system(size: 24, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(TVDanmakuChoiceButtonStyle(isSelected: isSelected(option.value)))
                .accessibilityValue(isSelected(option.value) ? "已选择" : "未选择")
            }
        }
        .focusSection()
    }

    /// 判断给定字号是否为当前选项，规避浮点数精度差异。
    /// - Parameter value: 待比较的字号比例。
    /// - Returns: 与当前字号近似相等时返回 true。
    private func isSelected(_ value: Double) -> Bool {
        abs(selection - value) < 0.001
    }
}

/// tvOS 弹幕字体选择器，以可横向移动的高对比度按钮替代系统 Picker。
private struct TVDanmakuFontPicker: View {
    let options: [DanmakuFontOption]
    @Binding var selection: String

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 14) {
                ForEach(options) { option in
                    Button {
                        selection = option.id
                    } label: {
                        Label(
                            option.title,
                            systemImage: selection == option.id ? "checkmark.circle.fill" : "textformat"
                        )
                        .lineLimit(1)
                    }
                    .buttonStyle(TVDanmakuChoiceButtonStyle(isSelected: selection == option.id))
                    .accessibilityValue(selection == option.id ? "已选择" : "未选择")
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 8)
        }
        .frame(minHeight: 76)
        .focusSection()
    }
}

/// 弹幕选项统一焦点样式；聚焦时使用主题底色和白字保证电视远距可读性。
private struct TVDanmakuChoiceButtonStyle: ButtonStyle {
    let isSelected: Bool
    @Environment(\.isFocused) private var isFocused

    /// 绘制选中、聚焦和按压状态均清晰可辨的弹幕选项。
    /// - Parameter configuration: SwiftUI 按钮状态。
    /// - Returns: 高对比度胶囊按钮。
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 24, weight: .medium))
            .foregroundStyle(isFocused ? Color.black : Color.white)
            .padding(.horizontal, 24)
            .frame(minHeight: 58)
            .background(backgroundColor, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(borderColor, lineWidth: isFocused ? 3 : 1)
            }
            .opacity(configuration.isPressed ? 0.72 : 1)
            .focusEffectDisabled()
    }

    /// 返回当前选项背景色，焦点态始终使用高对比度主题色。
    private var backgroundColor: Color {
        if isFocused { return .white }
        return isSelected ? KanataTheme.accent.opacity(0.34) : .white.opacity(0.08)
    }

    /// 返回当前选项边框，选中项在失焦时仍保留状态提示。
    private var borderColor: Color {
        if isFocused { return .white.opacity(0.72) }
        return isSelected ? KanataTheme.accent.opacity(0.9) : .clear
    }
}

/// tvOS 使用可聚焦的加减按钮替代系统未提供的 Slider 与 Stepper。
struct TVValueAdjuster: View {
    let title: String
    let value: String
    let onDecrement: () -> Void
    let onIncrement: () -> Void
    var onReset: (() -> Void)? = nil
    @FocusState private var focusedAction: Action?

    private enum Action: Hashable {
        case decrement
        case increment
        case reset
    }

    var body: some View {
        HStack {
            Text(title)
                .foregroundStyle(.primary)
            Spacer()
            Text(value)
                .monospacedDigit()
                .foregroundStyle(.primary)
            Button(action: onDecrement) {
                Image(systemName: "minus")
                    .frame(width: 52, height: 52)
            }
            .buttonStyle(TVValueAdjusterButtonStyle())
            .focused($focusedAction, equals: .decrement)
            .accessibilityLabel("减小\(title)")
            Button(action: onIncrement) {
                Image(systemName: "plus")
                    .frame(width: 52, height: 52)
            }
            .buttonStyle(TVValueAdjusterButtonStyle())
            .focused($focusedAction, equals: .increment)
            .accessibilityLabel("增大\(title)")
            if let onReset {
                Button(action: onReset) {
                    Image(systemName: "arrow.counterclockwise").frame(width: 52, height: 52)
                }
                .buttonStyle(TVValueAdjusterButtonStyle())
                .focused($focusedAction, equals: .reset)
                .accessibilityLabel("重置\(title)")
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 64)
        .background(
            focusedAction == nil ? Color.clear : KanataTheme.accent.opacity(0.12),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    focusedAction == nil ? Color.clear : KanataTheme.accent.opacity(0.72),
                    lineWidth: 2
                )
        }
    }
}

/// tvOS 数值调节按钮样式，避免系统白色聚焦材质覆盖同一行的文字。
private struct TVValueAdjusterButtonStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused

    /// 绘制不改变文字配色的小型加减按钮。
    /// - Parameter configuration: 当前按钮按压状态。
    /// - Returns: 主题色图标与克制的圆形焦点反馈。
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline.weight(.semibold))
            .foregroundStyle(isFocused ? Color.black : Color.white)
            .background(
                isFocused ? Color.white : Color.white.opacity(0.10),
                in: Circle()
            )
            .overlay {
                Circle()
                    .strokeBorder(isFocused ? Color.white.opacity(0.72) : Color.clear, lineWidth: 2)
            }
            .focusEffectDisabled()
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}
#endif
