import AVFoundation
import KanataCore
import KanataRender
import SwiftUI
import UniformTypeIdentifiers
#if canImport(UIKit)
import UIKit
#endif

/// 使用单调时钟计算长按位移，短片保留精度，长片可跨越多分钟。
private struct SeekPreview {
    let origin: Double
    let duration: Double
    let direction: Double
    let started = ProcessInfo.processInfo.systemUptime

    /// 起步精调，随后平滑加速，持续按住四秒后可跨越大片段。
    var target: Double {
        let elapsed = max(0, ProcessInfo.processInfo.systemUptime - started)
        let ramp = min(max(elapsed - 0.6, 0), 3.4)
        let base = min(20, duration / 15)
        let peak = min(360, duration / 12)
        let distance = min(10, duration / 12) + base * elapsed
            + (peak - base) * (ramp * ramp / 6.8 + max(elapsed - 4, 0))
        return min(max(origin + direction * distance, 0), duration)
    }
}

/// 根据片长提供最多十二个整点，未知时长的直播不提供跳转。
private func playbackJumpPoints(_ duration: Double) -> [Double] {
    guard duration.isFinite, duration > 0 else { return [] }
    let intervals: [Double] = [1, 5, 10, 30, 60, 120, 300, 600, 900, 1800, 3600]
    let step = intervals.first { duration <= $0 * 12 } ?? ceil(duration / 12)
    return Array(stride(from: 0, to: duration, by: step))
}

/// 播放画面的缩放方式。
enum PlayerScalingMode: String, CaseIterable, Identifiable {
    case fit
    case fill
    case stretch

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fit: "适应"
        case .fill: "填充"
        case .stretch: "拉伸"
        }
    }

    var gravity: AVLayerVideoGravity {
        switch self {
        case .fit: .resizeAspect
        case .fill: .resizeAspectFill
        case .stretch: .resize
        }
    }

    /// 返回通用解码内核对应的 UIKit 缩放模式。
    var contentMode: UIView.ContentMode {
        switch self {
        case .fit: .scaleAspectFit
        case .fill: .scaleAspectFill
        case .stretch: .scaleToFill
        }
    }
}

/// 当前视频使用的读取路径；自动模式会在原始流失败后切换服务器兼容流。
enum PlaybackRouteMode: String, CaseIterable, Identifiable {
    case automatic
    case direct
    case compatible

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: "自动（推荐）"
        case .direct: "原始流"
        case .compatible: "兼容流"
        }
    }

    var detail: String {
        switch self {
        case .automatic: "依次尝试系统解码、通用解码与媒体服务器兼容流"
        case .direct: "直接读取原始文件，MKV 等格式自动使用通用解码器"
        case .compatible: "直接请求 Jellyfin、Emby 或 Plex 的兼容 HLS"
        }
    }
}

/// 合集播放结束后的处理方式。
enum PlaybackQueueMode: String, CaseIterable, Identifiable {
    case continuous
    case stop
    case repeatOne
    case repeatAll

    var id: String { rawValue }

    var title: String {
        switch self {
        case .continuous: "自动下一集"
        case .stop: "播完暂停"
        case .repeatOne: "单集循环"
        case .repeatAll: "列表循环"
        }
    }
}

/// 播放器睡眠定时器选项。
enum SleepTimerMode: String, CaseIterable, Identifiable {
    case off
    case minutes15
    case minutes30
    case minutes60
    case endOfEpisode

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: "关闭"
        case .minutes15: "15 分钟"
        case .minutes30: "30 分钟"
        case .minutes60: "60 分钟"
        case .endOfEpisode: "播完本集"
        }
    }

    var seconds: Double? {
        switch self {
        case .minutes15: 15 * 60
        case .minutes30: 30 * 60
        case .minutes60: 60 * 60
        case .off, .endOfEpisode: nil
        }
    }
}

/// 播放器专用的系统液态玻璃承载层；旧系统自动降级为轻量材质。
private struct PlayerGlassSurfaceModifier: ViewModifier {
    let cornerRadius: CGFloat
    let tint: Color?
    let isInteractive: Bool

    /// 根据系统版本绘制原生 Liquid Glass 或兼容材质。
    /// - Parameter content: 需要悬浮在视频内容上方的控件。
    /// - Returns: 保持同一圆角与主题染色的玻璃表面。
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, tvOS 26.0, *) {
            let glass = tint.map { Glass.regular.tint($0) } ?? .regular
            content.glassEffect(
                isInteractive ? glass.interactive() : glass,
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
        } else {
            content
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .background {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(tint?.opacity(0.18) ?? Color.clear)
                }
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(.white.opacity(0.16), lineWidth: 1)
                }
        }
    }
}

/// 将相邻播放器玻璃控件放入同一采样区域，避免折射和高光彼此割裂。
private struct PlayerGlassEffectGroup<Content: View>: View {
    let spacing: CGFloat?
    let content: Content

    /// 创建共享采样区域的播放器玻璃控件组。
    /// - Parameters:
    ///   - spacing: 相邻玻璃元素开始融合的距离。
    ///   - content: 需要共享背景采样的控件集合。
    init(spacing: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        if #available(iOS 26.0, tvOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
    }
}

private extension View {
    /// 为播放器悬浮控件应用原生液态玻璃，并为旧系统提供材质降级。
    /// - Parameters:
    ///   - cornerRadius: 玻璃轮廓圆角。
    ///   - tint: 用于表达焦点或主操作的可选主题染色。
    ///   - isInteractive: 是否让玻璃实时响应按压、触控和焦点。
    /// - Returns: 适合覆盖在视频画面上的功能层。
    func playerGlassSurface(
        cornerRadius: CGFloat,
        tint: Color? = nil,
        isInteractive: Bool = false
    ) -> some View {
        modifier(PlayerGlassSurfaceModifier(
            cornerRadius: cornerRadius,
            tint: tint,
            isInteractive: isInteractive
        ))
    }
}

/// 播放器专用按钮样式；保留按压反馈但不改变尺寸，避免焦点或触控造成画面缩放。
private struct PlayerControlButtonStyle: ButtonStyle {
    let isProminent: Bool
    #if os(tvOS)
    @Environment(\.isFocused) private var isFocused
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 创建播放器玻璃按钮样式。
    /// - Parameter isProminent: 是否为播放/暂停等主要操作。
    init(isProminent: Bool = false) {
        self.isProminent = isProminent
    }

    /// 构建带系统液态玻璃和克制焦点反馈的播放器按钮。
    /// - Parameter configuration: SwiftUI 按钮按压状态。
    /// - Returns: 不改变布局尺寸的玻璃按钮内容。
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.72 : 1)
            #if os(tvOS)
            .foregroundStyle(isFocused ? Color.black : Color.white)
            .background(isFocused ? Color.white : .clear, in: Circle())
            .focusEffectDisabled()
            .scaleEffect(isFocused ? 1.08 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isFocused)
            #else
            .foregroundStyle(Color.white)
            .playerGlassSurface(
                cornerRadius: isProminent ? 30 : 24,
                tint: controlTint,
                isInteractive: true
            )
            .scaleEffect(1)
            .animation(nil, value: configuration.isPressed)
            #endif
    }

    /// 返回主操作或当前电视焦点对应的玻璃染色。
    private var controlTint: Color? {
        #if os(tvOS)
        if isFocused { return KanataTheme.accent.opacity(0.58) }
        #endif
        return isProminent ? KanataTheme.accent.opacity(0.32) : Color.black.opacity(0.10)
    }
}

#if os(tvOS)
/// 在播放控件隐藏时直接接收 Siri Remote 按键，避免透明全屏按钮产生巨大焦点光晕。
private struct TVRemoteCommandCaptureView: UIViewRepresentable {
    let onSelect: () -> Void
    let onLeft: () -> Void
    let onRight: () -> Void
    let onUp: () -> Void
    let onDown: () -> Void
    let onExit: () -> Void

    /// 创建透明的遥控器按键接收视图。
    /// - Parameter context: SwiftUI 表示层上下文。
    /// - Returns: 可成为第一响应者但不参与绘制的 UIKit 视图。
    func makeUIView(context: Context) -> RemoteCommandView {
        let view = RemoteCommandView()
        updateCallbacks(for: view)
        view.activate()
        return view
    }

    /// 同步最新回调，并在视图重新挂载后恢复第一响应者。
    /// - Parameters:
    ///   - uiView: 当前遥控器按键接收视图。
    ///   - context: SwiftUI 表示层上下文。
    func updateUIView(_ uiView: RemoteCommandView, context: Context) {
        updateCallbacks(for: uiView)
        uiView.activate()
    }

    /// 视图移除时释放第一响应者，避免抢占已显示控件的焦点事件。
    /// - Parameters:
    ///   - uiView: 即将移除的按键接收视图。
    ///   - coordinator: SwiftUI 协调器上下文。
    static func dismantleUIView(_ uiView: RemoteCommandView, coordinator: Void) {
        uiView.onSelect = nil
        uiView.onLeft = nil
        uiView.onRight = nil
        uiView.onUp = nil
        uiView.onDown = nil
        uiView.onExit = nil
        uiView.resignFirstResponder()
    }

    /// 把 SwiftUI 回调同步到 UIKit 事件视图。
    /// - Parameter view: 需要更新的遥控器事件视图。
    private func updateCallbacks(for view: RemoteCommandView) {
        view.onSelect = onSelect
        view.onLeft = onLeft
        view.onRight = onRight
        view.onUp = onUp
        view.onDown = onDown
        view.onExit = onExit
    }

    /// 不绘制内容、只处理 tvOS 遥控器按键的响应视图。
    final class RemoteCommandView: UIView {
        var onSelect: (() -> Void)?
        var onLeft: (() -> Void)?
        var onRight: (() -> Void)?
        var onUp: (() -> Void)?
        var onDown: (() -> Void)?
        var onExit: (() -> Void)?

        override var canBecomeFirstResponder: Bool { true }

        /// 视图进入窗口后主动取得第一响应者。
        override func didMoveToWindow() {
            super.didMoveToWindow()
            activate()
        }

        /// 在下一次主线程循环取得按键事件，确保视图已经加入窗口。
        func activate() {
            guard window != nil else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil else { return }
                _ = self.becomeFirstResponder()
            }
        }

        /// 根据 tvOS 按键类型触发播放器动作。
        /// - Parameters:
        ///   - presses: 当前结束的遥控器按键集合。
        ///   - event: tvOS 按键事件。
        override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            var handled = false
            for press in presses {
                switch press.type {
                case .select:
                    if let onSelect {
                        onSelect()
                        handled = true
                    }
                case .leftArrow:
                    if let onLeft {
                        onLeft()
                        handled = true
                    }
                case .rightArrow:
                    if let onRight {
                        onRight()
                        handled = true
                    }
                case .upArrow:
                    if let onUp {
                        onUp()
                        handled = true
                    }
                case .downArrow:
                    if let onDown {
                        onDown()
                        handled = true
                    }
                case .menu:
                    if let onExit {
                        onExit()
                        handled = true
                    }
                default:
                    break
                }
            }
            if !handled {
                super.pressesEnded(presses, with: event)
            }
        }
    }
}

/// 只在播放器允许快进时识别遥控器长按，短按仍交给原来的焦点和按钮。
private struct TVSeekHold: UIViewRepresentable {
    let direction: (UIPress.PressType) -> Double?
    let onStart: (Double) -> Void
    let onFinish: (Bool) -> Void
    let onCancel: () -> Void

    /// 建立不参与焦点导航的监听视图。
    func makeUIView(context: Context) -> Receiver {
        Receiver()
    }

    /// 更新当前播放器允许的按键及回调。
    func updateUIView(_ view: Receiver, context: Context) {
        view.callbacks = self
    }

    /// 离开播放页时解绑，避免拦截其他页面的按键。
    static func dismantleUIView(_ view: Receiver, coordinator: Void) {
        view.callbacks = nil
        view.detach()
    }

    /// 遥控器事件发往焦点所在的视图，因此在它们所属的窗口上识别长按。
    final class Receiver: UIView, UIGestureRecognizerDelegate {
        var callbacks: TVSeekHold?
        private var direction = 0.0
        private lazy var hold = UILongPressGestureRecognizer(target: self, action: #selector(handleHold))
        private lazy var cancel = UITapGestureRecognizer(target: self, action: #selector(cancelHold))

        /// 分开识别长按与返回取消，不影响触控板滑动。
        override func didMoveToWindow() {
            super.didMoveToWindow()
            detach()
            guard let window else { return }
            hold.minimumPressDuration = 0.38
            hold.allowedTouchTypes = []
            hold.allowedPressTypes = [UIPress.PressType.leftArrow, .rightArrow, .select].map { NSNumber(value: $0.rawValue) }
            hold.delegate = self
            window.addGestureRecognizer(hold)
            cancel.allowedTouchTypes = []
            cancel.allowedPressTypes = [NSNumber(value: UIPress.PressType.menu.rawValue)]
            cancel.delegate = self
            window.addGestureRecognizer(cancel)
        }

        /// 从旧窗口移除识别器。
        func detach() {
            hold.view?.removeGestureRecognizer(hold)
            cancel.view?.removeGestureRecognizer(cancel)
        }

        /// 按下时确定方向，拒绝菜单、弹窗和其他控件上的按键。
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive press: UIPress) -> Bool {
            if gestureRecognizer === cancel {
                return press.type == .menu && (hold.state == .began || hold.state == .changed)
            }
            guard let direction = callbacks?.direction(press.type) else { return false }
            self.direction = direction
            return true
        }

        /// 长按期间独立识别返回键，避免方向键松开时仍然跳转。
        @objc private func cancelHold() {
            callbacks?.onCancel()
        }

        /// 时间轴的焦点识别器也需要方向键，允许两者同时跟踪长按。
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }

        /// 松手提交，系统取消手势时仅清除预览。
        @objc private func handleHold() {
            switch hold.state {
            case .began: callbacks?.onStart(direction)
            case .ended: callbacks?.onFinish(true)
            case .cancelled: callbacks?.onFinish(false)
            default: break
            }
        }
    }
}

/// 把 Siri Remote 触控区的连续平移手势转发给 SwiftUI 时间轴。
private struct TVRemotePanGestureView: UIViewRepresentable {
    let isEnabled: Bool
    let onChanged: (CGFloat) -> Void
    let onEnded: (CGFloat) -> Void

    /// 创建负责接收 tvOS 间接触控事件的协调器。
    /// - Returns: 保存最新回调并处理平移状态的协调器。
    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    /// 创建透明手势承载视图并注册遥控器平移识别器。
    /// - Parameter context: SwiftUI 表示层上下文。
    /// - Returns: 不参与绘制、只接收触控区手势的视图。
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let recognizer = UIPanGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handlePan(_:))
        )
        recognizer.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
        recognizer.allowedPressTypes = []
        recognizer.cancelsTouchesInView = false
        recognizer.delegate = context.coordinator
        view.addGestureRecognizer(recognizer)
        context.coordinator.recognizer = recognizer
        return view
    }

    /// 同步暂停状态和最新 SwiftUI 回调。
    /// - Parameters:
    ///   - uiView: 当前透明手势视图。
    ///   - context: SwiftUI 表示层上下文。
    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.recognizer?.isEnabled = isEnabled
    }

    /// 管理遥控器连续平移识别与滑动速度投影。
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: TVRemotePanGestureView
        weak var recognizer: UIPanGestureRecognizer?

        /// 保存首次创建时的 SwiftUI 表示层参数。
        /// - Parameter parent: 当前手势视图配置。
        init(parent: TVRemotePanGestureView) {
            self.parent = parent
        }

        /// 连续转发横向位移，并在松手时加入轻量速度投影。
        /// - Parameter recognizer: 当前遥控器平移识别器。
        @objc func handlePan(_ recognizer: UIPanGestureRecognizer) {
            let translation = recognizer.translation(in: recognizer.view).x
            switch recognizer.state {
            case .began, .changed:
                parent.onChanged(translation)
            case .ended:
                let velocity = recognizer.velocity(in: recognizer.view).x
                parent.onEnded(translation + velocity * 0.12)
            case .cancelled, .failed:
                parent.onEnded(translation)
            default:
                break
            }
        }

        /// 仅接管暂停状态下的横向滑动，纵向手势继续交给焦点系统。
        /// - Parameter gestureRecognizer: 即将开始识别的平移手势。
        /// - Returns: 横向速度占优且当前允许拖动时返回 true。
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard parent.isEnabled,
                  let recognizer = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = recognizer.velocity(in: recognizer.view)
            return abs(velocity.x) > abs(velocity.y)
        }

        /// 允许遥控器平移与 SwiftUI 的确认点击共存。
        /// - Parameters:
        ///   - gestureRecognizer: 当前平移识别器。
        ///   - otherGestureRecognizer: 同一视图层级中的其他识别器。
        /// - Returns: 始终允许并行识别。
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}

/// Apple TV 专用进度控件；获得焦点后可用遥控器左右键跳转。
private struct TVSeekBar: View {
    let value: Double
    let duration: Double
    let isPlaying: Bool
    let isHighlighted: Bool
    let onScrubChanged: (Double) -> Void
    let onSeek: (Double) -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onTogglePlayback: () -> Void
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scrubStartValue: Double?

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.white.opacity(showsFocus ? 0.32 : 0.24))
                Capsule()
                    .fill(KanataTheme.accent)
                    .frame(width: width * progress)
                Circle()
                    .fill(.white)
                    .frame(width: showsFocus ? 24 : 16, height: showsFocus ? 24 : 16)
                    .offset(x: max(0, width * progress - (showsFocus ? 12 : 8)))
                    .opacity(showsFocus ? 1 : 0.82)
            }
            .frame(height: showsFocus ? 14 : 8)
            .frame(maxHeight: .infinity, alignment: .center)
            .overlay {
                TVRemotePanGestureView(
                    isEnabled: showsFocus && !isPlaying,
                    onChanged: { updatePausedScrub(translation: $0, width: width) },
                    onEnded: { finishPausedScrub(translation: $0, width: width) }
                )
            }
        }
        .frame(height: 38)
        .contentShape(Rectangle())
        .focusable()
        .focusEffectDisabled()
        .padding(.horizontal, 12)
        .background(showsFocus ? Color.white.opacity(0.12) : .clear, in: Capsule())
        .scaleEffect(showsFocus ? 1.012 : 1)
        .shadow(color: showsFocus ? KanataTheme.accent.opacity(0.24) : .clear, radius: 16, y: 6)
        .animation(reduceMotion ? nil : .snappy(duration: 0.20), value: showsFocus)
        .onMoveCommand(perform: handleMove)
        .onTapGesture(perform: onTogglePlayback)
        .onChange(of: showsFocus) { _, focused in
            if !focused, scrubStartValue != nil {
                scrubStartValue = nil
                onSeek(value)
            }
        }
        .accessibilityLabel("播放进度")
        .accessibilityValue("已播放 \(Int(value)) 秒，共 \(Int(duration)) 秒")
        .accessibilityAdjustableAction(adjustAccessibilityValue)
    }

    /// 返回限制在 0 到 1 之间的播放进度。
    private var progress: CGFloat {
        guard duration.isFinite, duration > 0 else { return 0 }
        return CGFloat(min(max(value / duration, 0), 1))
    }

    /// 合并系统焦点环境与播放器显式焦点状态，确保高亮反馈始终可见。
    private var showsFocus: Bool {
        isFocused || isHighlighted
    }

    /// 暂停时根据遥控器横向滑动持续更新进度预览。
    /// - Parameters:
    ///   - translation: 当前累计水平位移。
    ///   - width: 时间轴可用宽度。
    private func updatePausedScrub(translation: CGFloat, width: CGFloat) {
        guard showsFocus, !isPlaying else { return }
        let start = scrubStartValue ?? value
        if scrubStartValue == nil { scrubStartValue = start }
        onScrubChanged(scrubTarget(from: start, translation: translation, width: width))
    }

    /// 遥控器滑动结束后提交带速度投影的目标进度。
    /// - Parameters:
    ///   - translation: 已包含松手速度投影的水平位移。
    ///   - width: 时间轴可用宽度。
    private func finishPausedScrub(translation: CGFloat, width: CGFloat) {
        guard let start = scrubStartValue, showsFocus, !isPlaying else {
            scrubStartValue = nil
            return
        }
        scrubStartValue = nil
        onSeek(scrubTarget(from: start, translation: translation, width: width))
    }

    /// 按时间轴宽度和滑动距离计算加速后的目标时间。
    /// - Parameters:
    ///   - start: 本次滑动开始时的播放时间。
    ///   - translation: 遥控器触控区的水平位移。
    ///   - width: 时间轴可用宽度。
    /// - Returns: 限制在媒体时长内的目标时间。
    private func scrubTarget(from start: Double, translation: CGFloat, width: CGFloat) -> Double {
        let acceleratedProgress = Double(translation / max(width, 1)) * 1.8
        return min(max(start + duration * acceleratedProgress, 0), duration)
    }

    /// 处理遥控器方向键，短视频每次十秒，长视频每次三十秒。
    /// - Parameter direction: Siri Remote 当前移动方向。
    private func handleMove(_ direction: MoveCommandDirection) {
        let step = duration >= 7_200 ? 30.0 : 10.0
        switch direction {
        case .left:
            onSeek(max(0, value - step))
        case .right:
            onSeek(min(duration, value + step))
        case .up:
            onMoveUp()
        case .down:
            onMoveDown()
        @unknown default:
            break
        }
    }

    /// 支持辅助功能的增减手势调整播放位置。
    /// - Parameter direction: 辅助功能请求的增减方向。
    private func adjustAccessibilityValue(_ direction: AccessibilityAdjustmentDirection) {
        let step = duration >= 7_200 ? 30.0 : 10.0
        switch direction {
        case .increment:
            onSeek(min(duration, value + step))
        case .decrement:
            onSeek(max(0, value - step))
        @unknown default:
            break
        }
    }
}

/// Apple TV 播放器底部快捷操作标签，默认不遮挡视频内容。
private struct TVPlayerActionLabel: View {
    let symbol: String
    let title: String
    let detail: String?
    let isActive: Bool
    @Environment(\.isFocused) private var isFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 25, weight: .medium))
                .foregroundStyle(isFocused ? Color.black : (isActive ? KanataTheme.accent : .white))
                .frame(width: 28)
            Text(title)
                .font(.system(size: 26, weight: .medium))
                .lineLimit(1)
            if let detail {
                Text(detail)
                    .font(.system(size: 21).monospacedDigit())
                    .foregroundStyle(isFocused ? Color.black.opacity(0.65) : Color.white.opacity(0.72))
                    .lineLimit(1)
            }
        }
        .foregroundStyle(isFocused ? Color.black : Color.white)
        .padding(.horizontal, 15)
        .frame(minWidth: 118, minHeight: 66, alignment: .center)
        .background(isFocused ? Color.white : .clear, in: Capsule())
        .scaleEffect(isFocused && !reduceMotion ? 1.035 : 1)
        .animation(reduceMotion ? nil : .snappy(duration: 0.20), value: isFocused)
        .contentShape(Capsule(style: .continuous))
    }
}

/// Apple TV 播放器快捷操作的克制焦点样式。
private struct TVPlayerActionButtonStyle: ButtonStyle {
    /// 绘制尺寸稳定的快捷操作，避免焦点动画触发视频层重复合成。
    /// - Parameter configuration: SwiftUI 按钮状态。
    /// - Returns: 保持尺寸稳定的播放器快捷操作。
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .focusEffectDisabled()
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}

/// Apple TV 播放器右侧浮层的高对比度行按钮样式。
private struct TVPlayerQuickMenuRowStyle: ButtonStyle {
    @Environment(\.isFocused) private var isFocused

    /// 使用实色焦点，让当前菜单行在视频上清晰可见。
    /// - Parameter configuration: SwiftUI 按钮状态。
    /// - Returns: 适合遥控器上下选择的整行按钮。
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isFocused ? Color.black : .white)
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity, minHeight: 72)
            .background(isFocused ? Color.white : .clear, in: RoundedRectangle(cornerRadius: 14))
            .focusEffectDisabled()
            .opacity(configuration.isPressed ? 0.74 : 1)
    }
}

/// Apple TV 电视播放选项支持直接选择数值，焦点从子菜单返回原行。
private struct TVPlayerQuickSettingsPanel: View {
    @Binding var playbackRate: Double
    @Binding var scalingMode: PlayerScalingMode
    let duration: Double
    let currentTime: Double
    let timeLabel: (Double) -> String
    let onJump: (Double) -> Void
    let onRestart: () -> Void
    let onOpenSubtitles: () -> Void
    let onOpenSettings: () -> Void
    let initialFocus: Action
    let onDismiss: () -> Void
    @State private var showsJumpPoints = false
    @State private var returnAction: Action?
    @FocusState private var focusedAction: Action?

    /// 从二级页面返回时恢复原来的入口。
    enum Action: Hashable {
        case speed, scaling, jump, restart, subtitles, settings
        case point(Double)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(showsJumpPoints ? "跳转至" : "播放选项")
                .font(.system(size: 34, weight: .semibold))
                .padding(.horizontal, 16)
                .padding(.bottom, 18)
            if showsJumpPoints {
                jumpGrid
            } else {
                options
            }
        }
        .buttonStyle(TVPlayerQuickMenuRowStyle())
        .environment(\.colorScheme, .dark)
        .foregroundStyle(.white)
        .padding(24)
        .frame(width: 540)
        .background(Color(white: 0.07).opacity(0.97), in: RoundedRectangle(cornerRadius: 26))
        .shadow(color: .black.opacity(0.30), radius: 28, y: 14)
        .focusSection()
        .onExitCommand {
            if showsJumpPoints {
                showsJumpPoints = false
            } else {
                onDismiss()
            }
        }
        .task(id: showsJumpPoints) {
            await Task.yield()
            guard !Task.isCancelled else { return }
            if showsJumpPoints {
                focusedAction = .point(jumpPoints.last(where: { $0 <= currentTime }) ?? 0)
            } else {
                focusedAction = returnAction ?? initialFocus
            }
        }
    }

    /// 常用操作直接显示当前值。
    @ViewBuilder
    private var options: some View {
        Menu {
            Picker("播放速度", selection: $playbackRate) {
                ForEach([0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4], id: \.self) { rate in
                    Text(rate == 1 ? "正常" : "\(rate.formatted())×").tag(rate)
                }
            }
        } label: {
            quickMenuLabel("播放速度", value: playbackRate == 1 ? "正常" : "\(playbackRate.formatted())×", symbol: "speedometer")
        }
        .focused($focusedAction, equals: .speed)

        Menu {
            Picker("画面比例", selection: $scalingMode) {
                ForEach(PlayerScalingMode.allCases) { mode in Text(mode.title).tag(mode) }
            }
        } label: {
            quickMenuLabel("画面比例", value: scalingMode.title, symbol: "rectangle.inset.filled")
        }
        .focused($focusedAction, equals: .scaling)

        Button(action: onOpenSubtitles) {
            quickMenuLabel("字幕与音轨", symbol: "captions.bubble")
        }
        .focused($focusedAction, equals: .subtitles)

        Divider().padding(.vertical, 8).padding(.horizontal, 16)
        if duration.isFinite, duration > 0 {
            Button {
                returnAction = .jump
                showsJumpPoints = true
            } label: {
                quickMenuLabel("跳转至", value: timeLabel(currentTime), symbol: "clock")
            }
            .focused($focusedAction, equals: .jump)
        }
        Button(action: onRestart) {
            quickMenuLabel("从头播放", symbol: "backward.end", opensMenu: false)
        }
        .focused($focusedAction, equals: .restart)

        Button(action: onOpenSettings) {
            quickMenuLabel("全部播放设置", symbol: "slider.horizontal.3")
        }
        .focused($focusedAction, equals: .settings)
    }

    /// 在原面板内展示所有时间点，默认聚焦当前播放区间。
    private var jumpGrid: some View {
        let points = jumpPoints
        return LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
            ForEach(points, id: \.self) { point in
                Button { onJump(point) } label: {
                    Text(timeLabel(point))
                        .font(.system(size: 28, weight: .medium).monospacedDigit())
                        .frame(maxWidth: .infinity)
                }
                .focused($focusedAction, equals: .point(point))
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    /// 与触摸端共用时间点间隔。
    private var jumpPoints: [Double] { playbackJumpPoints(duration) }

    /// 仅下一级有内容的菜单显示箭头，数值与右边缘对齐。
    private func quickMenuLabel(_ title: String, value: String? = nil, symbol: String, opensMenu: Bool = true) -> some View {
        HStack(spacing: 18) {
            Image(systemName: symbol).font(.system(size: 24)).frame(width: 32)
            Text(title).font(.system(size: 27, weight: .medium)).fixedSize()
            Spacer()
            if let value {
                Text(value).font(.system(size: 24).monospacedDigit()).opacity(0.76)
            }
            if opensMenu {
                Image(systemName: "chevron.right").font(.system(size: 17, weight: .semibold)).opacity(0.6)
            }
        }
    }
}

/// 播放器分集列表。
private struct TVPlayerEpisodeShelf: View {
    @Environment(MediaSpace.self) private var space
    let items: [LibraryItem]
    let currentItemID: String
    let isPlaying: Bool
    let onSelect: (LibraryItem) -> Void
    let onDismiss: () -> Void
    @FocusState private var focusedItemID: String?

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("选集")
                            .font(.system(size: 34, weight: .bold))
                        Text("\(items.first?.collectionTitle ?? "当前列表") · 共 \(items.count) 集")
                            .font(.headline)
                            .foregroundStyle(.white.opacity(0.66))
                    }
                    Spacer()
                    Button(action: onDismiss) {
                        Label("收起", systemImage: "chevron.down")
                    }
                    .buttonStyle(KanataTVActionButtonStyle())
                }

                ScrollView(.horizontal) {
                    LazyHStack(spacing: 16) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { offset, item in
                            Button {
                                onSelect(item)
                            } label: {
                                episodeCard(item: item, offset: offset)
                            }
                            .buttonStyle(TVPlayerActionButtonStyle())
                            .focused($focusedItemID, equals: item.id)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 10)
                }
                .frame(height: 138)
                .scrollIndicators(.hidden)
            }
            .padding(.horizontal, 54)
            .padding(.top, 28)
            .padding(.bottom, 32)
            .background(Color(red: 0.055, green: 0.065, blue: 0.085).opacity(0.94), in: RoundedRectangle(cornerRadius: 30))
            .overlay {
                RoundedRectangle(cornerRadius: 30).strokeBorder(.white.opacity(0.16), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.30), radius: 28, y: 14)
            .padding(.horizontal, 38)
            .padding(.bottom, 26)
        }
        .background(
            LinearGradient(
                colors: [.clear, .black.opacity(0.10), .black.opacity(0.42)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
        .focusSection()
        .onExitCommand(perform: onDismiss)
        .onAppear(perform: focusCurrentItem)
    }

    /// 构建带缩略图、集数和当前播放状态的横向分集卡片。
    /// - Parameters:
    ///   - item: 当前媒体条目。
    ///   - offset: 条目在列表中的位置。
    /// - Returns: 固定电视阅读距离的分集卡片。
    private func episodeCard(item: LibraryItem, offset: Int) -> some View {
        let isFocused = focusedItemID == item.id
        return HStack(spacing: 16) {
            ZStack {
                episodeArtwork(item)
                Text("\(item.episode ?? item.collectionIndex ?? offset + 1)")
                    .font(.title3.bold().monospacedDigit())
                    .frame(width: 44, height: 44)
                    .background(.black.opacity(0.60), in: Circle())
            }
            .frame(width: 116, height: 78)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

            VStack(alignment: .leading, spacing: 6) {
                Text(item.episodeLabel ?? "第 \(offset + 1) 集")
                    .font(.headline.weight(.semibold))
                    .lineLimit(1)
                Text(item.libraryTitle)
                    .font(.callout)
                    .foregroundStyle(isFocused ? Color.black.opacity(0.68) : Color.white.opacity(0.72))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Image(systemName: item.id == currentItemID ? (isPlaying ? "speaker.wave.2.fill" : "pause.fill") : "play.fill")
                    Text(item.id == currentItemID ? (isPlaying ? "正在播放" : "已暂停") : "播放此集")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(isFocused ? Color.black.opacity(0.72) : item.id == currentItemID ? KanataTheme.accent : .white.opacity(0.58))
            }
        }
        .foregroundStyle(isFocused ? Color.black : Color.white)
        .frame(width: 344, alignment: .leading)
        .padding(12)
        .background(isFocused ? Color.white : Color.white.opacity(item.id == currentItemID ? 0.18 : 0.08), in: RoundedRectangle(cornerRadius: 20))
        .overlay {
            RoundedRectangle(cornerRadius: 20)
                .strokeBorder(isFocused ? KanataTheme.accent : .white.opacity(item.id == currentItemID ? 0.34 : 0.10), lineWidth: isFocused ? 3 : 1)
        }
    }

    /// 返回分集海报；没有海报时使用主题渐变占位图。
    /// - Parameter item: 需要展示缩略图的媒体条目。
    /// - Returns: 填满分集卡片的海报视图。
    @ViewBuilder
    private func episodeArtwork(_ item: LibraryItem) -> some View {
        if !space.isPrivate, let value = item.artworkURLString, let url = URL(string: value) {
            AsyncImage(url: url) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                episodeArtworkPlaceholder
            }
        } else {
            episodeArtworkPlaceholder
        }
    }

    /// 没有海报时使用与应用主题一致的柔和占位画面。
    private var episodeArtworkPlaceholder: some View {
        LinearGradient(
            colors: [KanataTheme.accent.opacity(0.88), KanataTheme.ambientCompanion.opacity(0.74)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .overlay {
            Image(systemName: "play.rectangle.fill")
                .font(.system(size: 48, weight: .medium))
                .foregroundStyle(.white.opacity(0.78))
        }
    }

    /// 分集架展开后优先聚焦当前正在播放的条目。
    private func focusCurrentItem() {
        Task { @MainActor in
            await Task.yield()
            focusedItemID = currentItemID
        }
    }
}

/// 电视播放器内可由 Siri Remote 到达的焦点目标。
private enum TVPlayerFocus: Hashable {
    case background
    case back
    case more
    case progress
    case rewind
    case previousEpisode
    case playPause
    case forward
    case nextEpisode
    case playlist
    case subtitle
    case danmakuToggle
    case danmakuSettings
    case manualMatch
    case failureCompatibility
    case failureRetry
    case failureBack
}
#endif

#if os(iOS)
/// 用同一个按钮区分点按与长按，长按识别后取消原来的轻点事件。
private struct TouchSeekButton: UIViewRepresentable {
    let forward: Bool
    let onTap: () -> Void
    let onHold: () -> Void
    let onLift: (Bool) -> Void

    /// 让 UIKit 处理滚动手势竞争与系统取消事件，避免松手重复跳转。
    func makeUIView(context: Context) -> SeekButton {
        let button = SeekButton(type: .system)
        button.tintColor = .white
        button.setPreferredSymbolConfiguration(.init(pointSize: 23, weight: .medium), forImageIn: .normal)
        button.addTarget(button, action: #selector(SeekButton.tap), for: .touchUpInside)
        let hold = UILongPressGestureRecognizer(target: button, action: #selector(SeekButton.hold(_:)))
        hold.minimumPressDuration = 0.36
        hold.allowableMovement = 18
        button.addGestureRecognizer(hold)
        return button
    }

    /// 更新当前回调、方向与旁白提示。
    func updateUIView(_ button: SeekButton, context: Context) {
        button.actions = self
        button.setImage(UIImage(systemName: forward ? "goforward.10" : "gobackward.10"), for: .normal)
        button.accessibilityLabel = forward ? "前进 10 秒" : "后退 10 秒"
        button.accessibilityHint = "长按加速，松开跳转，滑出按钮取消"
    }

    /// 长按时按指尖与按钮的相对位置决定是否提交。
    final class SeekButton: UIButton {
        var actions: TouchSeekButton?

        /// 轻点只执行一次固定步长跳转。
        @objc func tap() { actions?.onTap() }

        /// 允许少量指尖偏移，滑出或系统打断时取消预览。
        @objc func hold(_ gesture: UILongPressGestureRecognizer) {
            let inside = bounds.insetBy(dx: -12, dy: -12).contains(gesture.location(in: self))
            switch gesture.state {
            case .began: actions?.onHold()
            case .changed where !inside: actions?.onLift(false)
            case .ended: actions?.onLift(inside)
            case .cancelled: actions?.onLift(false)
            default: break
            }
        }
    }
}

/// iPhone 与 iPad 播放画面的连续手势类型。
private enum PlayerGestureMode {
    case seek
    case brightness
    case volume
}
#endif

/// 播放页。视频、弹幕、控制三层叠加。
struct PlayerScreen: View {
    let space: MediaSpace
    let items: [LibraryItem]
    private let onDismissPlayer: (() -> Void)?
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var viewModel: PlayerViewModel
    @State private var canvasBridge = DanmakuCanvasBridge()
    @State private var surfaceController = PlayerSurfaceController()
    @State private var isShowingControls = true
    @State private var isShowingDanmakuPanel = false
    @State private var isShowingPlaybackPanel = false
    @State private var playbackPanelStartsAtSubtitles = false
    @State private var isShowingPlaylist = false
    @State private var isPlaying = false
    @State private var currentTime: Double = 0
    @State private var isSeeking = false
    @State private var pendingSeekTarget: Double?
    @State private var isImportingDanmaku = false
    @State private var isImportingSubtitle = false
    @State private var danmakuOperationError: String?
    /// 短暂显示的操作反馈（FR-PLY-403）
    @State private var osdText: String?
    @State private var osdTask: Task<Void, Never>?
    @State private var controlsTask: Task<Void, Never>?
    @State private var sleepTask: Task<Void, Never>?
    @State private var scalingMode = PlayerScalingMode.fit
    @State private var activeIndex: Int
    @State private var queueMode = PlaybackQueueMode.continuous
    @State private var sleepMode = SleepTimerMode.off
    @State private var isInteractionLocked = false
    @State private var externalSubtitleCues: [ExternalSubtitleCue] = []
    @State private var externalSubtitleName: String?
    @State private var externalSubtitleResources: [ExternalSubtitleResource] = []
    @State private var selectedExternalSubtitleID: String?
    @State private var selectedOnlineSubtitleFileID: Int?
    @State private var externalSubtitleOffset = 0.0
    @State private var isExternalSubtitleEnabled = true
    @State private var isFetchingExternalSubtitles = false
    @State private var subtitleFetchTask: Task<Void, Never>?
    @State private var skipSegment = PlaybackSkipSegment()
    @State private var isConfirmingExit = false
    @State private var resumesAfterExitCancellation = false
    @State private var isUsingCompatibilityStream = false
    @State private var forcesUniversalPlayer = false
    @State private var playbackRouteMode = PlaybackRouteMode.automatic
    #if os(tvOS)
    @State private var isShowingTVQuickSettings = false
    @State private var tvScan: SeekPreview?
    @State private var quickReturn: TVPlayerQuickSettingsPanel.Action?
    @State private var isTVRemoteSeekPending = false
    @State private var lastTVExitCommandDate = Date.distantPast
    @FocusState private var tvFocusedControl: TVPlayerFocus?
    #endif
    #if os(iOS)
    @State private var touchScan: SeekPreview?
    @State private var isShowingJumpPoints = false
    @State private var gestureMode: PlayerGestureMode?
    @State private var gestureStartValue: Double = 0
    @State private var isLandscapeFullscreen = false
    @State private var isWindowExpanded = false
    @State private var isChangingOrientation = false
    #endif

    /// 创建单视频或合集播放器，并定位用户点击的起始条目。
    /// - Parameters:
    ///   - items: 同一合集的有序媒体条目，单视频时只有一项。
    ///   - initialItemID: 用户点击的起始条目 ID。
    init(
        space: MediaSpace,
        items: [LibraryItem],
        initialItemID: String,
        onDismissPlayer: (() -> Void)? = nil
    ) {
        self.space = space
        _viewModel = State(initialValue: PlayerViewModel(space: space))
        _queueMode = State(initialValue: space.continuous ? .continuous : .stop)
        let playable = items.filter { $0.resolveURL(in: space) != nil }
        let values = playable.isEmpty ? items : playable
        self.items = values
        self.onDismissPlayer = onDismissPlayer
        let index = values.firstIndex(where: { $0.id == initialItemID }) ?? 0
        self._activeIndex = State(initialValue: index)
    }

    /// 当前正在播放的媒体库条目。
    private var activeItem: LibraryItem { items[min(max(activeIndex, 0), max(items.count - 1, 0))] }

    var body: some View {
        @Bindable var settings = settings

        GeometryReader { geometry in
        let portrait = usesPortraitLayout(geometry.size)
        let videoWidth = portrait ? geometry.size.width : geometry.size.width + geometry.safeAreaInsets.leading + geometry.safeAreaInsets.trailing
        let videoHeight = portrait ? min(geometry.size.width * 9 / 16, geometry.size.height * 0.46) : geometry.size.height + geometry.safeAreaInsets.top + geometry.safeAreaInsets.bottom
        ZStack {
            Color.black.ignoresSafeArea()
            ZStack {
            if viewModel.usesUniversalPlayer {
                UniversalVideoSurface(
                    playerLayer: viewModel.universalPlayerLayer,
                    contentMode: scalingMode.contentMode
                )
            } else {
                VideoSurface(
                    player: viewModel.player,
                    videoGravity: scalingMode.gravity,
                    allowsPictureInPicture: !space.isPrivate,
                    controller: surfaceController
                )
            }

            GeometryReader { proxy in
                let viewport = danmakuViewport(
                    size: proxy.size,
                    safeAreaInsets: proxy.safeAreaInsets
                )
                DanmakuOverlay(
                    config: settings.danmakuConfig,
                    isRenderingSuspended: isCandidatePageCoveringPlayback
                ) { view in
                    canvasBridge.attach(view)
                }
                .frame(width: viewport.width, height: viewport.height)
                .position(x: viewport.midX, y: viewport.midY)
            }
            .ignoresSafeArea(.container, edges: .horizontal)
            .allowsHitTesting(false)

            #if !os(tvOS)
            externalSubtitleOverlay(bottomInset: portrait ? 12 : (isShowingControls ? 112 : 38))
            #endif

            interactionLayer(width: videoWidth)
                .disabled(isShowingPlaybackPanel || isShowingDanmakuPanel || isShowingPlaylist)

            skipSegmentOverlay
            #if os(iOS)
            if let touchScan { touchSeekOverlay(touchScan) }
            #endif
            }
            .frame(width: videoWidth, height: videoHeight)
            #if os(iOS)
            .onChange(of: portrait) { _, _ in cancelTouchSeek() }
            .onChange(of: geometry.size.width >= geometry.size.height) { _, wide in
                if wide { isWindowExpanded = false }
            }
            #endif
            .clipped()
            .position(
                x: portrait ? geometry.size.width / 2 : (geometry.size.width + geometry.safeAreaInsets.trailing - geometry.safeAreaInsets.leading) / 2,
                y: portrait ? 56 + videoHeight / 2 : (geometry.size.height + geometry.safeAreaInsets.bottom - geometry.safeAreaInsets.top) / 2
            )

            if portrait, !isInteractionLocked, !isPlaybackFailed {
                portraitControls(videoHeight: videoHeight, inlineJump: geometry.size.width >= 650 && geometry.size.height >= 980)
            } else if shouldShowPlayerControls {
                if isInteractionLocked {
                    lockedControlsLayer
                } else {
                    controlsLayer
                }
            }
            #if os(tvOS)
            externalSubtitleOverlay(bottomInset: shouldShowPlayerControls && tvPanelInset == 0 ? 322 : 64)
                .padding(.trailing, tvPanelInset)
                .opacity(tvScan == nil ? 1 : 0)
            if isShowingPlaylist {
                TVPlayerEpisodeShelf(
                    items: items,
                    currentItemID: activeItem.id,
                    isPlaying: isPlaying,
                    onSelect: selectItem,
                    onDismiss: dismissTVPlaylist
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(3)
            }
            if isShowingTVQuickSettings {
                tvQuickSettingsOverlay
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                    .zIndex(4)
            }
            if isShowingPlaybackPanel {
                tvPlaybackOptionsDrawer
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                    .zIndex(5)
            }
            if isShowingDanmakuPanel {
                tvDanmakuSettingsDrawer
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                    .zIndex(6)
            }
            #endif
            if viewModel.isBuffering, case .ready = viewModel.state {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
                    .padding(18)
                    .playerGlassSurface(cornerRadius: 40, tint: Color.black.opacity(0.22))
                    .allowsHitTesting(false)
            }
            stateOverlay
            if let osdText {
                Text(osdText)
                    .font(.title3.monospacedDigit())
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .playerGlassSurface(cornerRadius: 18, tint: Color.black.opacity(0.22))
                    .shadow(color: .black.opacity(0.20), radius: 14, y: 6)
                    .foregroundStyle(.white)
                    #if os(tvOS)
                    .padding(.trailing, tvPanelInset)
                    #else
                    .offset(y: portrait ? 56 + (videoHeight - geometry.size.height) / 2 : 0)
                    #endif
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        }
        #if os(tvOS)
        .background {
            TVSeekHold(direction: tvSeekDirection, onStart: beginTVScan, onFinish: finishTVScan) {
                if tvScan != nil { handleTVExitCommand() }
            }
        }
        .overlay {
            if let tvScan { tvScanOverlay(tvScan) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            finishTVScan(false)
        }
        .onPlayPauseCommand {
            finishTVScan(false)
            togglePlayback()
            setControlsVisible(true)
        }
        .onExitCommand(perform: tvExitAction)
        .onChange(of: shouldShowPlayerControls) { _, visible in
            synchronizeTVPlayerFocus(isVisible: visible)
        }
        .onChange(of: viewModel.state) { _, state in
            if state != .ready { finishTVScan(false) }
            synchronizeTVPlayerFocus(for: state)
        }
        .onChange(of: tvFocusedControl) { _, focus in
            handleTVControlFocusChange(focus)
        }
        #else
        .sheet(isPresented: $isShowingJumpPoints, onDismiss: scheduleControlsHide) {
            jumpPointPanel
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            cancelTouchSeek()
        }
        .onChange(of: viewModel.state) { _, state in
            if state != .ready { cancelTouchSeek() }
        }
        .onChange(of: activeItem.id) { _, _ in
            isShowingJumpPoints = false
            cancelTouchSeek()
        }
        #endif
        .kanataStatusBarHidden()
        .interactiveDismissDisabled()
        .onAppear { setIdleTimerDisabled(true) }
        .task(id: activeItem.id) {
            isUsingCompatibilityStream = playbackRouteMode == .compatible
            forcesUniversalPlayer = false
            await openActiveItem()
        }
        .onChange(of: sleepMode) { _, value in
            configureSleepTimer(value)
        }
        .onDisappear {
            osdTask?.cancel()
            controlsTask?.cancel()
            sleepTask?.cancel()
            subtitleFetchTask?.cancel()
            #if os(tvOS)
            tvScan = nil
            #else
            touchScan = nil
            #endif
            viewModel.teardown()
            setIdleTimerDisabled(false)
            #if os(iOS)
            if isLandscapeFullscreen {
                PlayerOrientationController.requestLandscape(false) { _ in }
            }
            #endif
        }
        .kanataModal(isPresented: danmakuPanelModalBinding) {
            DanmakuSettingsPanel(
                config: $settings.danmakuConfig,
                offset: $viewModel.offset,
                onOffsetChanged: { showOSD(String(format: "弹幕延迟 %@%.1fs", viewModel.offset >= 0 ? "+" : "", viewModel.offset)) },
                onDismissPanel: nil
            )
            .presentationDetents([.fraction(0.62), .large])
            .presentationDragIndicator(.visible)
        }
        .kanataModal(isPresented: playbackPanelModalBinding) {
            playbackOptionsPanel(onDismissPanel: nil)
                .presentationDetents([.fraction(0.62), .large])
                .presentationDragIndicator(.visible)
        }
        .kanataModal(isPresented: playlistModalBinding) {
            PlaylistPicker(
                items: items,
                currentItemID: activeItem.id,
                onSelect: selectItem
            )
        }
        .kanataModal(isPresented: $viewModel.isShowingCandidates, onDismiss: restoreCandidateFocus) {
            CandidatePicker(
                viewModel: viewModel,
                initialKeyword: savedDanmakuSearchTitle
            )
        }
        .kanataFileImporter(
            isPresented: $isImportingDanmaku,
            allowedContentTypes: danmakuFileTypes,
            allowsMultipleSelection: false,
            onCompletion: handleDanmakuImport
        )
        .kanataFileImporter(
            isPresented: $isImportingSubtitle,
            allowedContentTypes: subtitleFileTypes,
            allowsMultipleSelection: false,
            onCompletion: handleSubtitleImport
        )
        .alert(
            "播放操作失败",
            isPresented: Binding(
                get: { danmakuOperationError != nil },
                set: { if !$0 { danmakuOperationError = nil } }
            )
        ) {
            Button("好", role: .cancel) {}
        } message: {
            Text(danmakuOperationError ?? "未知错误")
        }
        .alert("退出播放器？", isPresented: $isConfirmingExit) {
            Button("继续观看", role: .cancel) { cancelExitConfirmation() }
            Button("退出并返回首页", role: .destructive) { dismissPlayer() }
        } message: {
            Text("当前播放进度会自动保存，下次可以继续观看。")
        }
    }

    /// 仅在播放器已经准备完成时显示控制层，避免错误页底部残留不可用按钮。
    private var shouldShowPlayerControls: Bool {
        guard isShowingControls else { return false }
        if case .ready = viewModel.state { return true }
        return false
    }

    /// 当前是否正在显示播放失败操作，供 tvOS 排除透明画面焦点。
    private var isPlaybackFailed: Bool {
        if case .failed = viewModel.state { return true }
        return false
    }

    /// tvOS 由播放页内嵌分集架承载，触控设备继续使用系统模态页。
    private var playlistModalBinding: Binding<Bool> {
        #if os(tvOS)
        Binding(get: { false }, set: { _ in })
        #else
        Binding(
            get: { isShowingPlaylist },
            set: { isShowingPlaylist = $0 }
        )
        #endif
    }

    /// tvOS 在播放画面右侧显示设置抽屉，触控设备继续使用系统 Sheet。
    private var playbackPanelModalBinding: Binding<Bool> {
        #if os(tvOS)
        Binding(get: { false }, set: { _ in })
        #else
        Binding(
            get: { isShowingPlaybackPanel },
            set: { isShowingPlaybackPanel = $0 }
        )
        #endif
    }

    /// tvOS 在播放画面右侧显示弹幕设置抽屉，触控设备继续使用系统 Sheet。
    private var danmakuPanelModalBinding: Binding<Bool> {
        #if os(tvOS)
        Binding(get: { false }, set: { _ in })
        #else
        Binding(
            get: { isShowingDanmakuPanel },
            set: { isShowingDanmakuPanel = $0 }
        )
        #endif
    }

    /// 创建完整播放设置内容，并按承载方式注入关闭操作。
    /// - Parameter onDismissPanel: tvOS 右侧抽屉使用的显式关闭回调；系统 Sheet 传 nil。
    /// - Returns: 包含播放、字幕、弹幕和媒体信息的设置内容。
    private func playbackOptionsPanel(onDismissPanel: (() -> Void)?) -> some View {
        PlaybackOptionsPanel(
            viewModel: viewModel,
            startsAtSubtitles: playbackPanelStartsAtSubtitles,
            scalingMode: $scalingMode,
            queueMode: $queueMode,
            sleepMode: $sleepMode,
            playbackRouteMode: playbackRouteMode,
            playbackPathLabel: playbackPathLabel,
            isCompatibilityAvailable: isCompatibilityAvailable,
            hasExternalSubtitle: !externalSubtitleCues.isEmpty,
            externalSubtitleName: externalSubtitleName,
            externalSubtitleResources: externalSubtitleResources,
            selectedExternalSubtitleID: selectedExternalSubtitleID,
            selectedOnlineSubtitleFileID: selectedOnlineSubtitleFileID,
            subtitleSearchTitle: activeItem.libraryTitle,
            subtitleVideoFileName: activeItem.displayName,
            subtitleSearchSeason: activeItem.season,
            subtitleSearchEpisode: activeItem.episode ?? activeItem.collectionIndex,
            subtitleSourceProfile: activeItem.sourceProfileID.flatMap { space.profiles.profile(id: $0) },
            subtitleVideoURL: activeItem.resolveURL(in: space),
            subtitleServerItemID: activeItem.serverItemID,
            externalSubtitleEnabled: $isExternalSubtitleEnabled,
            externalSubtitleOffset: $externalSubtitleOffset,
            isFetchingExternalSubtitles: isFetchingExternalSubtitles,
            skipSegment: skipSegment,
            onImportDanmaku: {
                isShowingPlaybackPanel = false
                isImportingDanmaku = true
            },
            onMatchDanmaku: {
                isShowingPlaybackPanel = false
                viewModel.isShowingCandidates = true
            },
            onImportSubtitle: {
                isShowingPlaybackPanel = false
                isImportingSubtitle = true
            },
            onFetchExternalSubtitles: fetchExternalSubtitles,
            onSelectExternalSubtitle: selectExternalSubtitle,
            onSelectBrowsedSubtitle: selectBrowsedSubtitle,
            onSelectOnlineSubtitle: loadOnlineSubtitle,
            onMarkIntro: { updateSkipSegment(introEnd: currentTime) },
            onMarkOutro: { updateSkipSegment(outroStart: currentTime) },
            onClearSkipSegment: clearSkipSegment,
            onSelectPlaybackRoute: selectPlaybackRoute,
            onPictureInPicture: {
                if !viewModel.toggleUniversalPictureInPicture() {
                    surfaceController.togglePictureInPicture()
                }
            },
            onDismissPanel: onDismissPanel
        )
    }

    /// 计算弹幕可用画布；播放字幕时预留底部阅读区域。
    /// - Parameters:
    ///   - size: 播放器容器尺寸。
    ///   - safeAreaInsets: 当前方向的系统安全区。
    /// - Returns: 弹幕允许显示的本地坐标矩形。
    private func danmakuViewport(
        size: CGSize,
        safeAreaInsets: EdgeInsets
    ) -> CGRect {
        let bounds = CGRect(origin: .zero, size: size)
        let portrait = size.height > size.width
        let protectedTop = safeAreaInsets.top + (portrait ? 14 : 12)
        let hasSubtitles = (isExternalSubtitleEnabled && externalSubtitleName != nil)
            || viewModel.selectedSubtitleTrackID != "off"
        let subtitleInset = hasSubtitles ? max(portrait ? 48 : 72, size.height * 0.12) : 0
        let protectedBottom = size.height - safeAreaInsets.bottom - (portrait ? 6 : 12) - subtitleInset
        let left = bounds.minX
        let right = bounds.maxX
        let top = max(bounds.minY, protectedTop)
        let bottom = min(bounds.maxY, protectedBottom)
        guard right - left > 1, bottom - top > 1 else { return bounds }
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// 在画面底部显示当前外挂字幕，避免遮挡系统安全区和播放控制。
    @ViewBuilder
    private func externalSubtitleOverlay(bottomInset: CGFloat) -> some View {
        if isExternalSubtitleEnabled,
           let cue = activeSubtitleCue(at: currentTime - externalSubtitleOffset) {
            VStack {
                Spacer()
                Text(cue.text)
                    #if os(tvOS)
                    .font(.system(size: 36, weight: .medium))
                    #else
                    .font(.system(size: 22, weight: .semibold))
                    #endif
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .shadow(color: .black, radius: 1.5, x: 0, y: 1)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(.black.opacity(0.38), in: RoundedRectangle(cornerRadius: 7))
                    .padding(.horizontal, 24)
                    .padding(.bottom, bottomInset)
            }
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    /// 在片头或片尾区间显示清晰的一键跳过操作。
    @ViewBuilder
    private var skipSegmentOverlay: some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                if let introEnd = skipSegment.introEnd,
                   currentTime >= 0.5,
                   currentTime < introEnd - 0.5 {
                    Button("跳过片头") {
                        commitSeek(to: introEnd)
                        showOSD("已跳过片头")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.black.opacity(0.72))
                } else if let outroStart = skipSegment.outroStart,
                          currentTime >= outroStart,
                          currentTime < viewModel.duration - 1 {
                    Button(activeIndex < items.count - 1 ? "播放下一集" : "结束播放") {
                        if activeIndex < items.count - 1 {
                            moveEpisode(by: 1)
                        } else {
                            commitSeek(to: viewModel.duration)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.black.opacity(0.72))
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, isShowingControls ? 106 : 30)
        }
    }

    /// 使用二分查找定位当前时间覆盖的外挂字幕。
    /// - Parameter time: 已扣除字幕延迟的播放秒数。
    /// - Returns: 当前应显示的字幕；空档时返回 nil。
    private func activeSubtitleCue(at time: Double) -> ExternalSubtitleCue? {
        guard !externalSubtitleCues.isEmpty else { return nil }
        var lower = 0
        var upper = externalSubtitleCues.count - 1
        var candidate: ExternalSubtitleCue?
        while lower <= upper {
            let middle = (lower + upper) / 2
            let cue = externalSubtitleCues[middle]
            if cue.start <= time {
                candidate = cue
                lower = middle + 1
            } else {
                upper = middle - 1
            }
        }
        guard let candidate, time <= candidate.end else { return nil }
        return candidate
    }

    /// 覆盖在视频与弹幕之上的手势层；控制按钮出现时仍由上层按钮优先响应。
    @ViewBuilder
    private func interactionLayer(width: CGFloat) -> some View {
        if isInteractionLocked {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { setControlsVisible(!isShowingControls) }
                #if os(tvOS)
                .focusable(!shouldShowPlayerControls && !isPlaybackFailed)
                .focused($tvFocusedControl, equals: .background)
                .onMoveCommand(perform: handleTVRemoteMove)
                #endif
        } else {
            #if os(tvOS)
            if !shouldShowPlayerControls && !isPlaybackFailed {
                TVRemoteCommandCaptureView(
                    onSelect: handleTVBackgroundConfirm,
                    onLeft: {
                        guard !shouldShowPlayerControls else { return }
                        seekFromTVRemote(by: -10)
                    },
                    onRight: {
                        guard !shouldShowPlayerControls else { return }
                        seekFromTVRemote(by: 10)
                    },
                    onUp: {
                        guard !shouldShowPlayerControls else { return }
                        setControlsVisible(true)
                    },
                    onDown: {
                        guard !shouldShowPlayerControls else { return }
                        setControlsVisible(true)
                    },
                    onExit: handleTVExitCommand
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel(isPlaying ? "暂停播放" : "继续播放")
            } else {
                Color.clear
                    .allowsHitTesting(false)
            }
            #else
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { point in
                    if point.x < width * 0.3 {
                        stepTouchSeek(forward: false)
                    } else if point.x > width * 0.7 {
                        stepTouchSeek(forward: true)
                    } else {
                        togglePlayback()
                        showOSD(isPlaying ? "播放" : "暂停")
                    }
                }
                .onTapGesture {
                    setControlsVisible(!isShowingControls)
                }
                .gesture(playerDragGesture(width: width))
            #endif
        }
    }

    /// 锁屏状态只保留解锁入口，避免其他触控误操作。
    private var lockedControlsLayer: some View {
        HStack {
            Button {
                isInteractionLocked = false
                showOSD("操作已解锁")
            } label: {
                VStack(spacing: 6) {
                    controlSymbol("lock.fill", prominent: true)
                    Text("防误触已开启\n点此解锁")
                        .font(.caption)
                        .multilineTextAlignment(.center)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("解锁播放器操作")
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .background(.black.opacity(0.08))
    }

    #if os(iOS)
    /// 只在解码器已就绪且有有效片长时开放跳转。
    private var canTouchSeek: Bool {
        viewModel.state == .ready && viewModel.duration.isFinite && viewModel.duration > 0
    }

    /// 轻点或双击时以十秒为步长，提示实际跳到的时间。
    private func stepTouchSeek(forward: Bool) {
        guard canTouchSeek, touchScan == nil, !isSeeking else { return }
        commitSeek(to: currentTime + (forward ? 10 : -10))
        showOSD("\(forward ? "快进" : "后退") · \(timeLabel(currentTime))")
    }

    /// 方向按钮共享电视端的加速曲线，按住期间不向解码器重复发送请求。
    private func touchSeekButton(forward: Bool) -> some View {
        TouchSeekButton(forward: forward, onTap: { stepTouchSeek(forward: forward) }, onHold: {
            guard canTouchSeek, touchScan == nil, !isSeeking else { return }
            controlsTask?.cancel()
            osdTask?.cancel()
            osdText = nil
            touchScan = SeekPreview(origin: currentTime, duration: viewModel.duration, direction: forward ? 1 : -1)
        }, onLift: { commit in
            guard let scan = touchScan, (scan.direction > 0) == forward else { return }
            touchScan = nil
            if commit && canTouchSeek {
                commitSeek(to: scan.target)
                showOSD("跳转至 \(timeLabel(currentTime))")
            } else {
                showOSD("已取消跳转")
                scheduleControlsHide()
            }
        })
        .frame(width: 48, height: 48)
        .disabled(!canTouchSeek)
        .opacity(canTouchSeek ? 1 : 0.45)
    }

    /// 切集、离开前台或旋转时丢弃未提交的预览。
    private func cancelTouchSeek() {
        touchScan = nil
        gestureMode = nil
        if isSeeking {
            isSeeking = false
            currentTime = viewModel.currentPlaybackTime
        }
        scheduleControlsHide()
    }

    /// 将长按预览固定在视频内，避免遮住实际按下的按钮。
    private func touchSeekOverlay(_ scan: SeekPreview) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24)) { _ in
            let target = scan.target
            VStack(spacing: 9) {
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: scan.direction > 0 ? "forward.fill" : "backward.fill")
                    Text(timeLabel(target)).font(.title2.bold())
                    Spacer()
                    Text((scan.direction > 0 ? "+" : "−") + timeLabel(abs(target - scan.origin)))
                }
                .monospacedDigit()
                ProgressView(value: target, total: scan.duration).tint(.white)
                Text("松开跳转，滑出按钮取消").font(.caption)
            }
            .foregroundStyle(.white)
            .padding(16)
            .frame(maxWidth: 280)
            .background(.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 20))
            .allowsHitTesting(false)
        }
    }

    /// 从横竖屏的同一入口快速选速，保持播放状态。
    private var touchSpeedMenu: some View {
        Menu {
            Picker("播放速度", selection: Binding(get: { viewModel.playbackRate }, set: viewModel.setPlaybackRate)) {
                ForEach([0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4], id: \.self) { speed in
                    Text(speed == 1 ? "正常" : "\(speed.formatted())×").tag(speed)
                }
            }
        } label: {
            Text("\(viewModel.playbackRate.formatted())×")
                .monospacedDigit().font(.subheadline.weight(.semibold))
                .padding(.horizontal, 12)
                .frame(minWidth: 54, minHeight: 44)
                .background(.white.opacity(0.11), in: Capsule())
        }
        .accessibilityLabel("播放速度")
        .accessibilityValue("\(viewModel.playbackRate.formatted()) 倍")
    }

    /// 选时期间保留原控制面板，关闭后恢复自动隐藏。
    private func openJumpPoints() {
        guard canTouchSeek else { return }
        controlsTask?.cancel()
        isShowingJumpPoints = true
    }

    /// 自适应列数的分段时间表，同时突出当前播放区间。
    private var jumpPointGrid: some View {
        let points = playbackJumpPoints(viewModel.duration)
        let selected = points.last(where: { $0 <= currentTime })
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 94), spacing: 10)], spacing: 10) {
            ForEach(points, id: \.self) { point in
                Button {
                    commitSeek(to: point)
                    isShowingJumpPoints = false
                } label: {
                    Text(timeLabel(point))
                        .font(.body.monospacedDigit().weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(selected == point ? KanataTheme.accent : Color.primary.opacity(0.07),
                                    in: RoundedRectangle(cornerRadius: 14))
                        .foregroundStyle(selected == point ? Color.white : Color.primary)
                }
                .accessibilityAddTraits(selected == point ? .isSelected : [])
            }
        }
    }

    /// 在横屏和小窗口中以系统面板呈现时间点。
    private var jumpPointPanel: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    HStack {
                        Text("当前 \(timeLabel(currentTime))")
                        Spacer()
                        Text("总时长 \(timeLabel(viewModel.duration))")
                    }
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                    jumpPointGrid
                }
                .padding(20)
            }
            .navigationTitle("跳转至")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { isShowingJumpPoints = false }
                }
            }
        }
        .presentationDetents([.height(390), .large])
        .presentationDragIndicator(.visible)
    }

    /// 横向拖动快进/后退，纵向拖动左侧亮度、右侧音量。
    private func playerDragGesture(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 18)
            .onChanged { value in
                if gestureMode == nil {
                    guard touchScan == nil else { return }
                    osdTask?.cancel()
                    controlsTask?.cancel()
                    if abs(value.translation.width) >= abs(value.translation.height) {
                        guard canTouchSeek else {
                            scheduleControlsHide()
                            return
                        }
                        gestureMode = .seek
                        gestureStartValue = currentTime
                        isSeeking = true
                    } else if value.startLocation.x < width / 2 {
                        gestureMode = .brightness
                        gestureStartValue = Double(UIScreen.main.brightness)
                    } else {
                        gestureMode = .volume
                        gestureStartValue = viewModel.volume
                    }
                }
                switch gestureMode {
                case .seek:
                    let span = min(max(viewModel.duration / 8, 30), 300)
                    currentTime = min(
                        max(gestureStartValue + Double(value.translation.width / max(width, 1)) * span, 0),
                        max(viewModel.duration, 0)
                    )
                    let delta = currentTime - gestureStartValue
                    osdText = "\(timeLabel(currentTime))  \(delta >= 0 ? "+" : "−")\(timeLabel(abs(delta)))"
                case .brightness:
                    let value = min(max(gestureStartValue - Double(value.translation.height / 300), 0.05), 1)
                    UIScreen.main.brightness = CGFloat(value)
                    osdText = "亮度 · \(Int(value * 100))%"
                case .volume:
                    let volume = min(max(gestureStartValue - Double(value.translation.height / 300), 0), 1)
                    viewModel.setVolume(volume)
                    osdText = "音量 · \(Int(volume * 100))%"
                case nil:
                    break
                }
            }
            .onEnded { _ in
                let finalText = osdText
                if gestureMode == .seek {
                    commitSeek(to: currentTime)
                }
                gestureMode = nil
                if let finalText { showOSD(finalText) }
                scheduleControlsHide()
            }
    }
    #endif

    /// 根据播放器加载状态显示进度或可恢复的错误提示。
    @ViewBuilder
    private var stateOverlay: some View {
        switch viewModel.state {
        case .preparing(let message):
            VStack(spacing: 12) {
                ProgressView()
                Text(message).font(.callout)
            }
            .padding(20)
            .playerGlassSurface(cornerRadius: 20, tint: Color.black.opacity(0.24))
            .foregroundStyle(.white)
        case .failed(let message):
            #if os(tvOS)
            let actionLayout = AnyLayout(HStackLayout(spacing: 16))
            #else
            let actionLayout = AnyLayout(VStackLayout(spacing: 12))
            #endif
            VStack(spacing: 18) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 54, weight: .semibold))
                    .foregroundStyle(KanataTheme.warning)
                Text("无法播放视频")
                    .font(.title.bold())
                Text(message)
                    .font(.headline)
                    .foregroundStyle(.white.opacity(0.74))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 760)
                actionLayout {
                    if !isUsingCompatibilityStream, isCompatibilityAvailable {
                        Button("兼容播放") { retryWithCompatibilityStream() }
                            .buttonStyle(KanataPrimaryButtonStyle())
                            #if os(tvOS)
                            .frame(width: 220)
                            .focused($tvFocusedControl, equals: .failureCompatibility)
                            #else
                            .frame(maxWidth: .infinity)
                            #endif
                    }
                    Button("重试") {
                        Task { await openActiveItem() }
                    }
                    .buttonStyle(KanataSecondaryButtonStyle())
                    #if os(tvOS)
                    .frame(width: 220)
                    .focused($tvFocusedControl, equals: .failureRetry)
                    #else
                    .frame(maxWidth: .infinity)
                    #endif
                    Button("返回") { handleBack() }
                        .buttonStyle(KanataSecondaryButtonStyle())
                        #if os(tvOS)
                        .frame(width: 220)
                        .focused($tvFocusedControl, equals: .failureBack)
                        #else
                        .frame(maxWidth: .infinity)
                        #endif
                }
                #if os(tvOS)
                .focusSection()
                #endif
            }
            #if os(tvOS)
            .padding(.horizontal, 46)
            .padding(.vertical, 38)
            #else
            .frame(maxWidth: 340)
            .padding(.horizontal, 24)
            .padding(.vertical, 28)
            #endif
            .foregroundStyle(.white)
            .playerGlassSurface(cornerRadius: 30, tint: Color.black.opacity(0.28))
            .shadow(color: .black.opacity(0.30), radius: 28, y: 14)
        case .idle, .ready:
            EmptyView()
        }
    }

    /// 根据当前平台选择适合观看距离的播放控制层。
    @ViewBuilder
    private var controlsLayer: some View {
        #if os(tvOS)
        tvControlsLayer
            .opacity(isShowingPlaybackPanel || isShowingDanmakuPanel || isShowingTVQuickSettings ? 0 : 1)
            .mask { Rectangle().fill(tvScan == nil ? Color.white : .clear) }
            .disabled(isShowingPlaybackPanel || isShowingDanmakuPanel || isShowingTVQuickSettings || isShowingPlaylist)
        #else
        touchControlsLayer
        #endif
    }

    #if os(tvOS)
    /// Apple TV 播放控制层：保留完整画面，以底部渐变承载信息、时间轴和快捷操作。
    private var tvControlsLayer: some View {
        ZStack {
            LinearGradient(
                colors: [.black.opacity(0.36), .clear, .clear, .black.opacity(0.52), .black.opacity(0.92)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
            .allowsHitTesting(false)

            VStack(spacing: 0) {
                PlayerGlassEffectGroup(spacing: 18) {
                    HStack(alignment: .center, spacing: 18) {
                        Button(action: handleBack) {
                            Image(systemName: "chevron.left")
                                .font(.title2.bold())
                                .frame(width: 58, height: 58)
                        }
                        .buttonStyle(PlayerControlButtonStyle())
                        .focused($tvFocusedControl, equals: .back)
                        .onMoveCommand(perform: handleTVHeaderMove)
                        .accessibilityLabel("返回媒体库")

                        Spacer()
                    }
                }
                .padding(.horizontal, 74)
                .padding(.top, 44)
                .focusSection()

                Spacer()

                VStack(alignment: .leading, spacing: 14) {
                    if tvFocusedControl == .progress {
                        Label("长按左右键快速定位，松开跳转", systemImage: "arrow.left.and.right")
                            .font(.system(size: 26, weight: .medium))
                            .frame(maxWidth: .infinity)
                    } else {
                        tvNowPlayingMetadata
                    }

                    HStack(spacing: 12) {
                        Text(timeLabel(currentTime))
                            .fixedSize()
                        TVSeekBar(
                            value: currentTime,
                            duration: max(viewModel.duration, 1),
                            isPlaying: isPlaying,
                            isHighlighted: tvFocusedControl == .progress,
                            onScrubChanged: previewTVSeek,
                            onSeek: commitTVSeek,
                            onMoveUp: focusTVHeader,
                            onMoveDown: { tvFocusedControl = .playPause },
                            onTogglePlayback: togglePlayback
                        )
                        .focused($tvFocusedControl, equals: .progress)
                        Text(timeLabel(viewModel.duration))
                            .fixedSize()
                    }
                    .font(.caption.monospacedDigit().weight(.semibold))

                    PlayerGlassEffectGroup(spacing: 22) {
                        HStack(alignment: .center, spacing: 28) {
                            tvTransportRow
                            Spacer()
                            tvPlaybackActionRow
                        }
                        .padding(.top, 12)
                    }
                    .focusSection()
                }
                .padding(.horizontal, 74)
                .padding(.bottom, 46)
            }
        }
        .foregroundStyle(.white)
        .transaction { transaction in transaction.animation = nil }
    }

    /// Apple TV 时间轴上方的当前媒体信息。
    private var tvNowPlayingMetadata: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(activeItem.libraryTitle)
                .font(.system(size: 40, weight: .bold))
                .lineLimit(1)
            HStack(spacing: 8) {
                if let episode = activeItem.episodeLabel {
                    Text(episode)
                    Text("·")
                }
                if viewModel.mediaInfo.resolution != "未知" {
                    Text(viewModel.mediaInfo.resolution)
                    Text("·")
                }
                Text(activeItem.sourceName ?? viewModel.mediaInfo.source)
            }
            .font(.caption)
            .foregroundStyle(.white.opacity(0.62))
            .lineLimit(1)
        }
        .frame(maxWidth: 1200, alignment: .leading)
    }

    /// 底栏各操作使用同一基线，状态紧跟标题展示。
    private var tvPlaybackActionRow: some View {
        HStack(alignment: .center, spacing: 6) {
            if items.count > 1 {
                Button(action: presentTVPlaylist) {
                    TVPlayerActionLabel(
                        symbol: "rectangle.stack.fill",
                        title: "分集",
                        detail: "\(activeIndex + 1)/\(items.count)",
                        isActive: false
                    )
                }
                .buttonStyle(TVPlayerActionButtonStyle())
                .focused($tvFocusedControl, equals: .playlist)
                .onMoveCommand { handleTVActionMove($0, from: .playlist) }
                .accessibilityLabel("选择分集")
            }

            Button(action: presentSubtitleOptions) {
                TVPlayerActionLabel(
                    symbol: "captions.bubble",
                    title: "字幕与音轨",
                    detail: nil,
                    isActive: isExternalSubtitleEnabled && externalSubtitleName != nil
                )
            }
            .buttonStyle(TVPlayerActionButtonStyle())
            .focused($tvFocusedControl, equals: .subtitle)
            .onMoveCommand { handleTVActionMove($0, from: .subtitle) }
            .accessibilityLabel("字幕与音轨")

            Button(action: toggleDanmaku) {
                TVPlayerActionLabel(
                    symbol: settings.danmakuConfig.enabled ? "text.bubble.fill" : "text.bubble",
                    title: "弹幕",
                    detail: settings.danmakuConfig.enabled ? "开" : "关",
                    isActive: settings.danmakuConfig.enabled
                )
            }
            .buttonStyle(TVPlayerActionButtonStyle())
            .focused($tvFocusedControl, equals: .danmakuToggle)
            .onMoveCommand { handleTVActionMove($0, from: .danmakuToggle) }
            .accessibilityLabel(settings.danmakuConfig.enabled ? "关闭弹幕" : "开启弹幕")

            Button(action: presentDanmakuSettings) {
                TVPlayerActionLabel(
                    symbol: "slider.horizontal.3",
                    title: "弹幕设置",
                    detail: nil,
                    isActive: false
                )
            }
            .buttonStyle(TVPlayerActionButtonStyle())
            .focused($tvFocusedControl, equals: .danmakuSettings)
            .onMoveCommand { handleTVActionMove($0, from: .danmakuSettings) }
            .accessibilityLabel("弹幕设置")

            if settings.isFullFeatureAccessEnabled {
                Button(action: presentDanmakuCandidates) {
                    TVPlayerActionLabel(
                        symbol: "text.magnifyingglass",
                        title: "匹配",
                        detail: nil,
                        isActive: false
                    )
                }
                .buttonStyle(TVPlayerActionButtonStyle())
                .focused($tvFocusedControl, equals: .manualMatch)
                .onMoveCommand { handleTVActionMove($0, from: .manualMatch) }
                .accessibilityLabel("选择弹幕来源")
            }

            Button(action: presentTVQuickSettings) {
                TVPlayerActionLabel(
                    symbol: "ellipsis",
                    title: "更多",
                    detail: nil,
                    isActive: false
                )
            }
            .buttonStyle(TVPlayerActionButtonStyle())
            .focused($tvFocusedControl, equals: .more)
            .onMoveCommand { handleTVActionMove($0, from: .more) }
            .accessibilityLabel("更多播放设置")
        }
    }

    /// Apple TV 时间轴下方只保留高频传输控制，避免与快捷操作重复。
    private var tvTransportRow: some View {
        HStack(spacing: 14) {
            Button {
                guard tvScan == nil else { return }
                commitSeek(to: currentTime - 10)
                showOSD("后退 10 秒")
            } label: {
                controlSymbol("gobackward.10", prominent: false)
            }
            .buttonStyle(PlayerControlButtonStyle())
            .focused($tvFocusedControl, equals: .rewind)
            .onMoveCommand { handleTVTransportMove($0, from: .rewind) }
            .accessibilityLabel("后退 10 秒")

            if items.count > 1 {
                Button { moveEpisode(by: -1) } label: {
                    controlSymbol("backward.end.fill", prominent: false)
                }
                .buttonStyle(PlayerControlButtonStyle())
                .focused($tvFocusedControl, equals: .previousEpisode)
                .onMoveCommand { handleTVTransportMove($0, from: .previousEpisode) }
                .disabled(activeIndex == 0)
                .accessibilityLabel("上一集")
            }

            Button(action: togglePlayback) {
                controlSymbol(isPlaying ? "pause.fill" : "play.fill", prominent: true)
            }
            .buttonStyle(PlayerControlButtonStyle(isProminent: true))
            .focused($tvFocusedControl, equals: .playPause)
            .onMoveCommand { handleTVTransportMove($0, from: .playPause) }
            .accessibilityLabel(isPlaying ? "暂停" : "播放")

            if items.count > 1 {
                Button { moveEpisode(by: 1) } label: {
                    controlSymbol("forward.end.fill", prominent: false)
                }
                .buttonStyle(PlayerControlButtonStyle())
                .focused($tvFocusedControl, equals: .nextEpisode)
                .onMoveCommand { handleTVTransportMove($0, from: .nextEpisode) }
                .disabled(activeIndex >= items.count - 1)
                .accessibilityLabel("下一集")
            }

            Button {
                guard tvScan == nil else { return }
                commitSeek(to: currentTime + 10)
                showOSD("前进 10 秒")
            } label: {
                controlSymbol("goforward.10", prominent: false)
            }
            .buttonStyle(PlayerControlButtonStyle())
            .focused($tvFocusedControl, equals: .forward)
            .onMoveCommand { handleTVTransportMove($0, from: .forward) }
            .accessibilityLabel("前进 10 秒")
        }
    }

    /// 将字幕和操作提示居中放在抽屉以外的画面区域。
    private var tvPanelInset: CGFloat {
        if isShowingTVQuickSettings { return 540 + 74 }
        return isShowingPlaybackPanel || isShowingDanmakuPanel ? 820 + 38 : 0
    }

    /// Apple TV 右侧浮动播放选项，保持视频和时间轴可见。
    private var tvQuickSettingsOverlay: some View {
        VStack {
            Spacer(minLength: 0)
            HStack {
                Spacer()
                TVPlayerQuickSettingsPanel(
                    playbackRate: Binding(get: { viewModel.playbackRate }, set: viewModel.setPlaybackRate),
                    scalingMode: $scalingMode,
                    duration: viewModel.duration,
                    currentTime: currentTime,
                    timeLabel: timeLabel,
                    onJump: { target in
                        commitTVSeek(target)
                        dismissTVQuickSettings(returningTo: .progress)
                    },
                    onRestart: restartFromTVQuickSettings,
                    onOpenSubtitles: openSubtitleOptionsFromTVQuickSettings,
                    onOpenSettings: openPlaybackOptionsFromTVQuickSettings,
                    initialFocus: quickReturn ?? .speed,
                    onDismiss: { dismissTVQuickSettings() }
                )
            }
            Spacer(minLength: 0)
        }
        .padding(.trailing, 74)
        .background(Color.black.opacity(0.08))
    }

    /// Apple TV 完整播放设置使用不超过半屏的右侧抽屉。
    private var tvPlaybackOptionsDrawer: some View {
        HStack(spacing: 0) {
            Color.black.opacity(0.10)
                .allowsHitTesting(false)
            playbackOptionsPanel(onDismissPanel: dismissTVPlaybackOptions)
                .frame(width: 820)
                .environment(\.colorScheme, .dark)
                .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                .shadow(color: .black.opacity(0.34), radius: 32, y: 14)
                .padding(.vertical, 34)
                .padding(.trailing, 38)
        }
        .background(Color.black.opacity(0.16))
    }

    /// Apple TV 弹幕设置沿用与播放设置一致的半屏右侧抽屉。
    private var tvDanmakuSettingsDrawer: some View {
        HStack(spacing: 0) {
            Color.black.opacity(0.10)
                .allowsHitTesting(false)
            DanmakuSettingsPanel(
                config: Binding(
                    get: { settings.danmakuConfig },
                    set: { settings.danmakuConfig = $0 }
                ),
                offset: $viewModel.offset,
                onOffsetChanged: {
                    showOSD(String(
                        format: "弹幕延迟 %@%.1fs",
                        viewModel.offset >= 0 ? "+" : "",
                        viewModel.offset
                    ))
                },
                onDismissPanel: dismissTVDanmakuSettings
            )
            .frame(width: 820)
            .environment(\.colorScheme, .dark)
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .shadow(color: .black.opacity(0.34), radius: 32, y: 14)
            .padding(.vertical, 34)
            .padding(.trailing, 38)
        }
        .background(Color.black.opacity(0.16))
        .onExitCommand(perform: dismissTVDanmakuSettings)
    }
    #endif

    /// 仅在触控设备竖屏使用独立的视频区与常驻操作区。
    private func usesPortraitLayout(_ size: CGSize) -> Bool {
        #if os(iOS)
        size.height > size.width && !isWindowExpanded
        #else
        false
        #endif
    }

    /// 匹配页完全关闭后恢复入口焦点，避免第一次方向键只用于找回焦点。
    private func restoreCandidateFocus() {
        #if os(tvOS)
        currentTime = viewModel.currentPlaybackTime
        setControlsVisible(true)
        tvFocusedControl = .manualMatch
        #endif
    }

    /// 电视匹配页覆盖整个画面时，暂停不可见的界面刷新，视频仍继续播放。
    private var isCandidatePageCoveringPlayback: Bool {
        #if os(tvOS)
        viewModel.isShowingCandidates
        #else
        false
        #endif
    }

    /// 竖屏按观看、信息、进度与操作分区，弹幕和字幕只显示在视频区域。
    @ViewBuilder
    private func portraitControls(videoHeight: CGFloat, inlineJump: Bool) -> some View {
        #if os(iOS)
        VStack(spacing: 0) {
            HStack {
                Button(action: handleBack) {
                    Image(systemName: "chevron.left").frame(width: 44, height: 44)
                }
                .accessibilityLabel("返回媒体库")
                Spacer()
                Text("正在播放").font(.subheadline.weight(.medium)).foregroundStyle(.white.opacity(0.65))
                Spacer()
                Button(action: presentPlaybackOptions) {
                    Image(systemName: "ellipsis").frame(width: 44, height: 44)
                }
                .accessibilityLabel("播放设置")
            }
            .padding(.horizontal, 12)
            .frame(height: 56)
            Color.clear.frame(height: videoHeight).allowsHitTesting(false)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(playerDisplayTitle).font(.title2.weight(.semibold)).lineLimit(2)
                            Text(touchMediaDetail)
                                .font(.subheadline).foregroundStyle(.white.opacity(0.62)).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        touchSpeedMenu
                    }
                    VStack(spacing: 0) {
                        touchProgress
                        HStack {
                            Text(timeLabel(currentTime))
                            Spacer()
                            Text(timeLabel(viewModel.duration))
                        }
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.65))
                    }
                    HStack(spacing: 0) {
                        if inlineJump {
                            Menu {
                                Picker("睡眠定时器", selection: $sleepMode) {
                                    ForEach(SleepTimerMode.allCases) { mode in
                                        Text(mode.title).tag(mode)
                                    }
                                }
                            } label: {
                                Image(systemName: "moon.zzz").frame(width: 44, height: 48)
                            }
                            .accessibilityLabel("睡眠定时器")
                            .accessibilityValue(sleepMode.title)
                        } else {
                            Button(action: openJumpPoints) {
                                Image(systemName: "clock.arrow.circlepath").frame(width: 44, height: 48)
                            }
                            .accessibilityLabel("跳转至")
                            .disabled(!canTouchSeek)
                        }
                        Spacer()
                        touchSeekButton(forward: false)
                        Spacer()
                        Button(action: togglePlayback) {
                            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 25, weight: .semibold))
                                .foregroundStyle(.black)
                                .frame(width: 64, height: 64)
                                .background(.white, in: Circle())
                        }
                        .accessibilityLabel(isPlaying ? "暂停" : "播放")
                        Spacer()
                        touchSeekButton(forward: true)
                        Spacer()
                        Button(action: toggleLandscapeFullscreen) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 44, height: 48)
                        }
                        .accessibilityLabel(isPad ? "窗口内全屏" : "横屏全屏")
                    }
                    .font(.title3)
                    Text("长按快进或后退可加速")
                        .font(.caption).foregroundStyle(.white.opacity(0.58))
                        .frame(maxWidth: .infinity)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 134), spacing: 10)], spacing: 10) {
                        portraitAction("字幕与音轨", symbol: "captions.bubble", action: presentSubtitleOptions)
                        if items.count > 1 {
                            portraitAction("分集列表", symbol: "list.number") { isShowingPlaylist = true }
                        } else {
                            Menu {
                                Picker("画面比例", selection: $scalingMode) {
                                    ForEach(PlayerScalingMode.allCases) { mode in
                                        Text(mode.title).tag(mode)
                                    }
                                }
                            } label: {
                                portraitLabel("画面比例", symbol: "aspectratio")
                            }
                            .accessibilityValue(scalingMode.title)
                        }
                        portraitAction(settings.danmakuConfig.enabled ? "弹幕已开启" : "弹幕已关闭",
                                       symbol: settings.danmakuConfig.enabled ? "text.bubble.fill" : "text.bubble") {
                            settings.danmakuConfig.enabled.toggle()
                        }
                        portraitAction("弹幕设置", symbol: "textformat.size") { isShowingDanmakuPanel = true }
                        if settings.isFullFeatureAccessEnabled {
                            portraitAction("匹配弹幕", symbol: "text.magnifyingglass") { viewModel.isShowingCandidates = true }
                        }
                    }
                    if inlineJump && canTouchSeek {
                        Divider().overlay(.white.opacity(0.09)).padding(.top, 8)
                        Text("快速跳转").font(.headline)
                        jumpPointGrid
                    }
                }
                .frame(maxWidth: 680)
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .background(Color(white: 0.055))
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        #endif
    }

    #if os(iOS)
    /// 缺少来源或集数时仍显示可用的媒体信息。
    private var touchMediaDetail: String {
        let resolution = viewModel.mediaInfo.resolution
        return [activeItem.sourceName ?? viewModel.mediaInfo.source,
                resolution == "未知" ? nil : resolution]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// 竖屏快捷按钮保持可读文字和足够触控面积，不把多枚图标挤在一行。
    private func portraitAction(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { portraitLabel(title, symbol: symbol) }
    }

    /// 让弹出菜单和普通按钮的图标与文字保持对齐。
    private func portraitLabel(_ title: String, symbol: String) -> some View {
        Label {
            Text(title).font(.subheadline.weight(.medium))
        } icon: {
            Image(systemName: symbol).foregroundStyle(Color(red: 0.77, green: 0.68, blue: 1))
        }
        .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
        .padding(.horizontal, 14)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
    }

    /// 横竖屏使用相同的时间轴，未知时长及正在长按时禁用拖动。
    private var touchProgress: some View {
        Slider(value: $currentTime, in: 0...(canTouchSeek ? viewModel.duration : 1), onEditingChanged: editTouchSeek)
            .tint(.white)
            .disabled(!canTouchSeek || touchScan != nil)
            .accessibilityLabel("播放进度")
            .accessibilityValue(timeLabel(currentTime))
    }

    /// 拖动时只预览时间，松手后向解码器提交跳转。
    private func editTouchSeek(_ editing: Bool) {
        if editing {
            isSeeking = true
            pendingSeekTarget = nil
            controlsTask?.cancel()
        } else {
            commitSeek(to: currentTime)
        }
    }
    #endif

    #if os(iOS)
    /// 触控设备横屏控制层：顶部信息 + 底部进度与按钮。
    private var touchControlsLayer: some View {
        VStack {
            PlayerGlassEffectGroup(spacing: 12) {
                HStack(alignment: .top) {
                    Button {
                        handleBack()
                    } label: {
                        controlSymbol("chevron.left", prominent: false)
                    }
                    .buttonStyle(PlayerControlButtonStyle())
                    .accessibilityLabel(isFullscreenBackAction ? "退出全屏" : "返回媒体库")
                    VStack(alignment: .leading, spacing: 3) {
                        Text(playerDisplayTitle)
                            .font(.headline).lineLimit(1)
                        if viewModel.currentBinding != nil {
                            Label(viewModel.episodeAlignment.title, systemImage: viewModel.episodeAlignment.symbol)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(episodeAlignmentColor)
                                .lineLimit(1)
                        }
                        Text(viewModel.danmakuStats)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.72))
                            .lineLimit(1)
                    }
                    Spacer()
                    touchSpeedMenu
                    Button(action: openJumpPoints) {
                        controlSymbol("clock.arrow.circlepath", prominent: false)
                    }
                    .disabled(!canTouchSeek)
                    .buttonStyle(PlayerControlButtonStyle())
                    .accessibilityLabel("跳转至")
                    Button(action: presentSubtitleOptions) {
                        controlSymbol("captions.bubble", prominent: false)
                    }
                    .buttonStyle(PlayerControlButtonStyle())
                    .accessibilityLabel("字幕与音轨")
                    if settings.isFullFeatureAccessEnabled {
                        Button {
                            viewModel.isShowingCandidates = true
                        } label: {
                            controlSymbol("text.magnifyingglass", prominent: false)
                        }
                        .buttonStyle(PlayerControlButtonStyle())
                        .accessibilityLabel("选择弹幕来源")
                    }
                    Button(action: presentPlaybackOptions) {
                        controlSymbol("ellipsis", prominent: false)
                    }
                    .buttonStyle(PlayerControlButtonStyle())
                    .accessibilityLabel("更多播放设置")
                }
            }
            .frame(maxWidth: 1660)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, playerControlHorizontalPadding)
            .padding(.top, playerControlTopPadding)
            .padding(.bottom, 30)
            .background(
                LinearGradient(
                    colors: [.black.opacity(0.78), .black.opacity(0.35), .clear],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )

            Spacer()

            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Text(timeLabel(currentTime)).font(.caption.monospacedDigit())
                    touchProgress
                    Text(timeLabel(viewModel.duration)).font(.caption.monospacedDigit())
                }

                PlayerGlassEffectGroup(spacing: 12) {
                    ViewThatFits(in: .horizontal) {
                        playbackControlRow(showAllActions: true, compact: false)
                        playbackControlRow(showAllActions: false, compact: true)
                    }
                }
            }
            .frame(maxWidth: 1660)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, playerControlHorizontalPadding)
            .padding(.top, 28)
            .padding(.bottom, playerControlBottomPadding)
            .background(
                LinearGradient(
                    colors: [.clear, .black.opacity(0.28), .black.opacity(0.72)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
        .foregroundStyle(.white)
        .transaction { transaction in transaction.animation = nil }
    }

    /// 根据可用宽度生成完整或紧凑的播放器按钮行。
    /// - Parameters:
    ///   - showAllActions: 是否展示弹幕开关与锁定等次要操作。
    ///   - compact: 是否使用更小的触控图标尺寸。
    /// - Returns: 不会超出安全宽度的控制按钮行。
    private func playbackControlRow(showAllActions: Bool, compact: Bool) -> some View {
        let spacing: CGFloat = compact ? 6 : 10
        return HStack(spacing: spacing) {
            touchSeekButton(forward: false)
            if items.count > 1 {
                Button {
                    moveEpisode(by: -1)
                } label: {
                    controlSymbol("backward.end.fill", prominent: false, compact: compact)
                }
                .buttonStyle(PlayerControlButtonStyle())
                .disabled(activeIndex == 0)
                .accessibilityLabel("上一集")
            }
            Button {
                togglePlayback()
            } label: {
                controlSymbol(isPlaying ? "pause.fill" : "play.fill", prominent: true, compact: compact)
            }
            .buttonStyle(PlayerControlButtonStyle(isProminent: true))
            .accessibilityLabel(isPlaying ? "暂停" : "播放")
            touchSeekButton(forward: true)
            if items.count > 1 {
                Button {
                    moveEpisode(by: 1)
                } label: {
                    controlSymbol("forward.end.fill", prominent: false, compact: compact)
                }
                .buttonStyle(PlayerControlButtonStyle())
                .disabled(activeIndex >= items.count - 1)
                .accessibilityLabel("下一集")
            }
            Spacer(minLength: 0)
            if items.count > 1 {
                Button {
                    isShowingPlaylist = true
                } label: {
                    controlSymbol("list.number", prominent: false, compact: compact)
                }
                .buttonStyle(PlayerControlButtonStyle())
                .accessibilityLabel("选择分集")
            }
            if showAllActions {
                Button {
                    settings.danmakuConfig.enabled.toggle()
                    showOSD(settings.danmakuConfig.enabled ? "弹幕已开启" : "弹幕已关闭")
                } label: {
                    controlSymbol(
                        settings.danmakuConfig.enabled ? "text.bubble.fill" : "text.bubble",
                        prominent: false,
                        compact: compact
                    )
                }
                .buttonStyle(PlayerControlButtonStyle())
                .accessibilityLabel(settings.danmakuConfig.enabled ? "关闭弹幕" : "开启弹幕")
            }
            Button {
                isShowingDanmakuPanel = true
            } label: {
                controlSymbol("slider.horizontal.3", prominent: false, compact: compact)
            }
            .buttonStyle(PlayerControlButtonStyle())
            .accessibilityLabel("弹幕设置")
            if !isPad || isWindowExpanded {
                Button(action: toggleLandscapeFullscreen) {
                    controlSymbol(
                        isFullscreenBackAction ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                        prominent: false,
                        compact: compact
                    )
                }
                .buttonStyle(PlayerControlButtonStyle())
                .accessibilityLabel(isFullscreenBackAction ? "退出全屏" : "横屏全屏")
            }
            if showAllActions {
                Button {
                    isInteractionLocked = true
                    setControlsVisible(true)
                    showOSD("操作已锁定")
                } label: {
                    controlSymbol("lock.open", prominent: false, compact: compact)
                }
                .buttonStyle(PlayerControlButtonStyle())
                .accessibilityLabel("锁定播放器操作")
            }
        }
    }
    #endif

    /// 统一播放器控制按钮的尺寸、材质与高对比度。
    /// - Parameters:
    ///   - name: SF Symbol 名称。
    ///   - prominent: 是否为中心播放主按钮。
    /// - Returns: 可直接放进 Button label 的图标视图。
    private func controlSymbol(_ name: String, prominent: Bool, compact: Bool = false) -> some View {
        #if os(tvOS)
        let regularSize: CGFloat = 60
        let primarySize: CGFloat = 72
        return Image(systemName: name)
            .font(.system(size: prominent ? 32 : 27, weight: .medium))
            .frame(
                width: prominent ? primarySize : regularSize,
                height: prominent ? primarySize : regularSize
            )
            .contentShape(RoundedRectangle(cornerRadius: prominent ? 22 : 17, style: .continuous))
        #else
        let regularSize: CGFloat = 44
        let primarySize: CGFloat = compact ? 46 : 52
        return Image(systemName: name)
            .font(prominent ? .title2.weight(.semibold) : .body.weight(.semibold))
            .frame(
                width: prominent ? primarySize : regularSize,
                height: prominent ? primarySize : regularSize
            )
            .contentShape(RoundedRectangle(cornerRadius: prominent ? 22 : 17, style: .continuous))
        #endif
    }

    #if os(tvOS)
    /// 限制长按作用域，菜单中保留正常的方向导航。
    private func tvSeekDirection(_ press: UIPress.PressType) -> Double? {
        guard case .ready = viewModel.state, viewModel.duration.isFinite, viewModel.duration > 0,
              !isInteractionLocked, !isShowingTVQuickSettings, !isShowingPlaybackPanel,
              !isShowingDanmakuPanel, !isShowingPlaylist, !isConfirmingExit,
              !isCandidatePageCoveringPlayback, danmakuOperationError == nil else { return nil }
        if press == .select, shouldShowPlayerControls {
            if tvFocusedControl == .forward { return 1 }
            if tvFocusedControl == .rewind { return -1 }
        }
        guard !shouldShowPlayerControls || tvFocusedControl == .progress || tvFocusedControl == .playPause else { return nil }
        switch press {
        case .leftArrow: return -1
        case .rightArrow: return 1
        default: return nil
        }
    }

    /// 长按达到阈值后只预览时间，不反复请求网络视频或写入观看记录。
    private func beginTVScan(_ direction: Double) {
        guard tvScan == nil, !isSeeking, viewModel.duration > 0 else { return }
        controlsTask?.cancel()
        osdTask?.cancel()
        osdText = nil
        tvScan = SeekPreview(origin: currentTime, duration: viewModel.duration, direction: direction)
    }

    /// 松手只执行一次跳转，保持播放或暂停状态以及原有控件可见性。
    private func finishTVScan(_ commit: Bool) {
        guard let scan = tvScan else { return }
        tvScan = nil
        guard commit else {
            if shouldShowPlayerControls { scheduleControlsHide() }
            return
        }
        let target = scan.target
        isTVRemoteSeekPending = !shouldShowPlayerControls
        commitSeek(to: target)
        if shouldShowPlayerControls { tvFocusedControl = .progress }
        showOSD("跳转至 \(timeLabel(target))")
    }

    /// 长按过程中显示目标时间、位移和完整时间轴，播放画面继续保持原速。
    private func tvScanOverlay(_ scan: SeekPreview) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24)) { _ in
            let target = scan.target
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .firstTextBaseline, spacing: 22) {
                    Image(systemName: scan.direction > 0 ? "forward.fill" : "backward.fill")
                        .font(.system(size: 36))
                    Text(timeLabel(target)).font(.system(size: 58, weight: .semibold))
                    Text((scan.direction > 0 ? "+" : "−") + timeLabel(abs(target - scan.origin)))
                        .font(.system(size: 30)).foregroundStyle(.white.opacity(0.8))
                    Spacer()
                    Text("松开跳转  ·  返回取消").font(.system(size: 26))
                }
                ProgressView(value: target, total: scan.duration).tint(.white)
                HStack {
                    Text("00:00")
                    Spacer()
                    Text(timeLabel(scan.duration))
                }
                .font(.system(size: 24))
            }
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 96)
            .padding(.bottom, 76)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .background(LinearGradient(colors: [.clear, .clear, .black.opacity(0.92)], startPoint: .top, endPoint: .bottom))
            .allowsHitTesting(false)
        }
    }

    /// 时间轴拖动过程中只更新预览位置，松手前不重复向解码器提交跳转。
    /// - Parameter target: 遥控器当前预览的目标秒数。
    private func previewTVSeek(_ target: Double) {
        isSeeking = true
        pendingSeekTarget = nil
        controlsTask?.cancel()
        currentTime = target
    }

    /// 提交 Apple TV 时间轴的最终目标并保持控制层可见。
    /// - Parameter target: 用户松开方向键或触控区时的目标秒数。
    private func commitTVSeek(_ target: Double) {
        guard tvScan == nil else { return }
        currentTime = target
        commitSeek(to: target)
        showOSD("跳转至 \(timeLabel(target))")
        setControlsVisible(true)
    }

    /// 时间轴向上移动时回到顶部返回入口。
    private func focusTVHeader() {
        tvFocusedControl = .back
    }

    /// 返回当前播放器快捷操作从左到右的焦点顺序。
    /// - Returns: 与画面显示一致的可聚焦操作列表。
    private func tvActionFocusOrder() -> [TVPlayerFocus] {
        var controls: [TVPlayerFocus] = []
        if items.count > 1 { controls.append(.playlist) }
        controls.append(contentsOf: [.subtitle, .danmakuToggle, .danmakuSettings])
        if settings.isFullFeatureAccessEnabled { controls.append(.manualMatch) }
        controls.append(.more)
        return controls
    }

    /// 返回当前播放器运输控件从左到右的焦点顺序。
    /// - Returns: 与当前分集边界状态一致的运输控件列表。
    private func tvTransportFocusOrder() -> [TVPlayerFocus] {
        var controls: [TVPlayerFocus] = [.rewind]
        if activeIndex > 0 { controls.append(.previousEpisode) }
        controls.append(.playPause)
        if activeIndex < items.count - 1 { controls.append(.nextEpisode) }
        controls.append(.forward)
        return controls
    }

    /// 处理顶部返回入口的向下移动，直接进入时间轴。
    /// - Parameter direction: Siri Remote 当前移动方向。
    private func handleTVHeaderMove(_ direction: MoveCommandDirection) {
        if direction == .down { tvFocusedControl = .progress }
    }

    /// 让底部快捷操作拥有稳定的左右顺序，并可向上回到时间轴。
    /// - Parameters:
    ///   - direction: Siri Remote 当前移动方向。
    ///   - control: 当前获得焦点的快捷操作。
    private func handleTVActionMove(_ direction: MoveCommandDirection, from control: TVPlayerFocus) {
        let controls = tvActionFocusOrder()
        guard let index = controls.firstIndex(of: control) else { return }
        switch direction {
        case .left:
            tvFocusedControl = index > 0 ? controls[index - 1] : tvTransportFocusOrder().last
        case .right:
            if index + 1 < controls.count { tvFocusedControl = controls[index + 1] }
        case .up:
            tvFocusedControl = .progress
        case .down:
            break
        @unknown default:
            break
        }
    }

    /// 让运输控件拥有稳定的左右顺序，并把最右侧与快捷操作连接起来。
    /// - Parameters:
    ///   - direction: Siri Remote 当前移动方向。
    ///   - control: 当前获得焦点的运输控件。
    private func handleTVTransportMove(_ direction: MoveCommandDirection, from control: TVPlayerFocus) {
        let controls = tvTransportFocusOrder()
        guard let index = controls.firstIndex(of: control) else { return }
        switch direction {
        case .left:
            if index > 0 { tvFocusedControl = controls[index - 1] }
        case .right:
            tvFocusedControl = index + 1 < controls.count
                ? controls[index + 1]
                : tvActionFocusOrder().first
        case .up:
            tvFocusedControl = .progress
        case .down:
            break
        @unknown default:
            break
        }
    }

    /// 切换弹幕显示并提供电视端即时反馈。
    private func toggleDanmaku() {
        settings.danmakuConfig.enabled.toggle()
        showOSD(settings.danmakuConfig.enabled ? "弹幕已开启" : "弹幕已关闭")
        setControlsVisible(true)
    }

    /// 打开弹幕设置并暂停控制层自动隐藏。
    private func presentDanmakuSettings() {
        controlsTask?.cancel()
        isShowingDanmakuPanel = true
        tvFocusedControl = nil
    }

    /// 收起右侧弹幕设置并恢复弹幕设置入口焦点。
    private func dismissTVDanmakuSettings() {
        isShowingDanmakuPanel = false
        restoreTVFocus(.danmakuSettings)
        setControlsVisible(true)
    }

    /// 打开弹幕候选列表并暂停控制层自动隐藏。
    private func presentDanmakuCandidates() {
        controlsTask?.cancel()
        viewModel.isShowingCandidates = true
    }

    #endif

    /// 打开完整播放设置面板，重置字幕定位；各平台复用入口，无参数或返回值。
    private func presentPlaybackOptions() {
        controlsTask?.cancel()
        #if os(tvOS)
        isShowingTVQuickSettings = false
        tvFocusedControl = nil
        #endif
        playbackPanelStartsAtSubtitles = false
        isShowingPlaybackPanel = true
    }

    /// 直接聚焦播放设置中的字幕中心，避免字幕按钮落在播放分区。
    private func presentSubtitleOptions() {
        controlsTask?.cancel()
        #if os(tvOS)
        isShowingTVQuickSettings = false
        quickReturn = nil
        tvFocusedControl = nil
        #endif
        playbackPanelStartsAtSubtitles = true
        isShowingPlaybackPanel = true
    }

    #if os(tvOS)
    /// 等焦点所属的控件重新挂载后，返回原来的操作位置。
    private func restoreTVFocus(_ focus: TVPlayerFocus) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            guard shouldShowPlayerControls, !isShowingTVQuickSettings, !isShowingPlaybackPanel,
                  !isShowingDanmakuPanel, !isShowingPlaylist else { return }
            tvFocusedControl = focus
        }
    }

    /// 收起播放设置时沿原路径返回快捷菜单或底栏。
    private func dismissTVPlaybackOptions() {
        isShowingPlaybackPanel = false
        if quickReturn != nil {
            isShowingTVQuickSettings = true
        } else {
            restoreTVFocus(playbackPanelStartsAtSubtitles ? .subtitle : .more)
            setControlsVisible(true)
        }
    }

    /// 展开右侧轻量播放选项浮层。
    private func presentTVQuickSettings() {
        quickReturn = nil
        controlsTask?.cancel()
        isShowingTVQuickSettings = true
        tvFocusedControl = nil
    }

    /// 收起播放选项，选定时间后回到进度条以便继续微调。
    private func dismissTVQuickSettings(returningTo focus: TVPlayerFocus = .more) {
        guard isShowingTVQuickSettings else { return }
        Task { @MainActor in
            await Task.yield()
            isShowingTVQuickSettings = false
            quickReturn = nil
            restoreTVFocus(focus)
            scheduleControlsHide()
        }
    }

    /// 展开当前合集的底部分集架。
    private func presentTVPlaylist() {
        controlsTask?.cancel()
        isShowingPlaylist = true
        tvFocusedControl = nil
    }

    /// 收起底部分集架，并把焦点放回分集入口。
    private func dismissTVPlaylist() {
        isShowingPlaylist = false
        tvFocusedControl = .playlist
        scheduleControlsHide()
    }

    /// 从头播放并收起轻量设置浮层。
    private func restartFromTVQuickSettings() {
        commitSeek(to: 0)
        if !isPlaying {
            viewModel.play()
            isPlaying = true
            canvasBridge.sync(time: 0, rate: viewModel.playbackRate)
        }
        showOSD("已从头播放")
        dismissTVQuickSettings()
    }

    /// 从轻量浮层进入右侧完整设置抽屉。
    private func openPlaybackOptionsFromTVQuickSettings() {
        presentPlaybackOptions()
        quickReturn = .settings
    }

    /// 从快捷菜单直达字幕设置区域。
    private func openSubtitleOptionsFromTVQuickSettings() {
        presentSubtitleOptions()
        quickReturn = .subtitles
    }

    /// 控件隐藏时响应遥控器中间确认键，切换播放状态并显示控制层。
    private func handleTVBackgroundConfirm() {
        guard !shouldShowPlayerControls,
              !isPlaybackFailed,
              !isShowingTVQuickSettings,
              !isShowingPlaybackPanel,
              !isShowingDanmakuPanel,
              !isShowingPlaylist else { return }
        togglePlayback()
        setControlsVisible(true)
        tvFocusedControl = .playPause
        showOSD(isPlaying ? "播放" : "暂停")
    }

    /// 控制层隐藏时只负责唤出控件，后续方向事件交给 tvOS 焦点引擎。
    /// - Parameter direction: Siri Remote 当前移动方向。
    private func handleTVRemoteMove(_ direction: MoveCommandDirection) {
        guard !shouldShowPlayerControls,
              !isPlaybackFailed,
              !isShowingTVQuickSettings,
              !isShowingPlaybackPanel,
              !isShowingDanmakuPanel,
              !isShowingPlaylist else { return }
        switch direction {
        case .left:
            seekFromTVRemote(by: -10)
        case .right:
            seekFromTVRemote(by: 10)
        case .up, .down:
            setControlsVisible(true)
        @unknown default:
            setControlsVisible(true)
        }
    }

    /// 设置页的导航栈自行处理返回，避免播放器同时关闭整层菜单。
    private var tvExitAction: (() -> Void)? {
        if isShowingPlaybackPanel || isShowingTVQuickSettings { return nil }
        return handleTVExitCommand
    }

    /// 菜单键第一次隐藏播放控件，控件已隐藏时再执行返回。
    private func handleTVExitCommand() {
        let now = Date()
        if tvScan != nil {
            lastTVExitCommandDate = now
            finishTVScan(false)
            return
        }
        guard now.timeIntervalSince(lastTVExitCommandDate) > 0.45 else { return }
        lastTVExitCommandDate = now
        if isShowingTVQuickSettings {
            dismissTVQuickSettings()
            return
        }
        if isShowingDanmakuPanel {
            dismissTVDanmakuSettings()
            return
        }
        if isShowingPlaylist {
            dismissTVPlaylist()
            return
        }
        if shouldShowPlayerControls {
            setControlsVisible(false)
        } else {
            handleBack()
        }
    }

    /// 控制层出现后把焦点交给时间轴，隐藏后交回透明视频层。
    /// - Parameter isVisible: 控制层当前是否可见且可操作。
    private func synchronizeTVPlayerFocus(isVisible: Bool) {
        Task { @MainActor in
            await Task.yield()
            guard !isPlaybackFailed else {
                focusPlaybackFailureActions()
                return
            }
            if isVisible {
                if tvFocusedControl == nil || tvFocusedControl == .background {
                    tvFocusedControl = .playPause
                }
            } else {
                tvFocusedControl = .background
            }
        }
    }

    /// 用户在控件之间移动时刷新自动隐藏计时，避免操作过程中控制层消失。
    /// - Parameter focus: 当前获得焦点的播放器控件。
    private func handleTVControlFocusChange(_ focus: TVPlayerFocus?) {
        guard shouldShowPlayerControls, focus != nil, focus != .background else { return }
        scheduleControlsHide()
    }

    /// 播放状态变化时把焦点交给错误操作或播放时间轴。
    /// - Parameter state: 播放器最新加载状态。
    private func synchronizeTVPlayerFocus(for state: PlayerViewModel.LoadState) {
        Task { @MainActor in
            await Task.yield()
            switch state {
            case .failed:
                controlsTask?.cancel()
                focusPlaybackFailureActions()
            case .ready:
                tvFocusedControl = shouldShowPlayerControls ? .playPause : .background
            case .idle, .preparing:
                tvFocusedControl = nil
            }
        }
    }

    /// 选择播放失败弹窗中最合适的默认操作。
    private func focusPlaybackFailureActions() {
        tvFocusedControl = !isUsingCompatibilityStream && isCompatibilityAvailable
            ? .failureCompatibility
            : .failureRetry
    }

    /// 在画面焦点下响应左右跳转，只显示操作提示并保持控件条隐藏。
    /// - Parameter seconds: 正数快进，负数快退。
    private func seekFromTVRemote(by seconds: Double) {
        guard tvScan == nil else { return }
        let target = min(max(currentTime + seconds, 0), max(viewModel.duration, 0))
        isTVRemoteSeekPending = true
        currentTime = target
        commitSeek(to: target)
        showOSD("\(seconds < 0 ? "后退" : "前进") \(Int(abs(seconds))) 秒 · \(timeLabel(target))")
    }
    #endif

    /// 返回播放器控制层在电视与触控设备上的水平安全间距。
    private var playerControlHorizontalPadding: CGFloat {
        #if os(tvOS)
        72
        #else
        16
        #endif
    }

    /// 返回播放器顶部信息与电视边框之间的安全间距。
    private var playerControlTopPadding: CGFloat {
        #if os(tvOS)
        42
        #else
        8
        #endif
    }

    /// 返回播放器底部控制与电视边框之间的安全间距。
    private var playerControlBottomPadding: CGFloat {
        #if os(tvOS)
        46
        #else
        12
        #endif
    }

    /// 当前集数对应状态使用的高对比度提示色。
    private var episodeAlignmentColor: Color {
        switch viewModel.episodeAlignment {
        case .matched: KanataTheme.success
        case .mismatched: KanataTheme.warning
        case .unavailable, .unverified: .white.opacity(0.72)
        }
    }

    /// 把 ViewModel 的数据与时间回调接到渲染层
    private func wireCallbacks() {
        let bridge = canvasBridge
        viewModel.onItemsChanged = { items in
            bridge.load(items: items)
        }
        viewModel.onTimeChanged = { time, rate in
            if let target = pendingSeekTarget {
                guard abs(time - target) <= 0.75 else { return }
                pendingSeekTarget = nil
            }
            if !isSeeking, !isCandidatePageCoveringPlayback { currentTime = time }
            bridge.sync(time: time, rate: rate)
        }
        viewModel.onPlaybackStateChanged = { playing in
            #if os(tvOS)
            // 遥控跳转引起的临时缓冲不视为用户暂停，也不唤出控件条。
            if isTVRemoteSeekPending, !playing, viewModel.isBuffering { return }
            if playing { isTVRemoteSeekPending = false }
            #endif
            isPlaying = playing
            bridge.sync(time: currentTime, rate: playing ? viewModel.playbackRate : 0)
            if playing {
                scheduleControlsHide()
            } else {
                setControlsVisible(true)
            }
        }
        viewModel.onPlaybackEnded = {
            handlePlaybackEnded()
        }
        viewModel.onPlaybackFailed = { message in
            handlePlaybackFailure(message)
        }
        viewModel.onPreviousTrackRequested = {
            if currentTime > 5 {
                commitSeek(to: 0)
            } else {
                moveEpisode(by: -1)
            }
        }
        viewModel.onNextTrackRequested = {
            moveEpisode(by: 1)
        }
    }

    /// 按睡眠定时器与队列模式决定播完后的下一步。
    private func handlePlaybackEnded() {
        if sleepMode == .endOfEpisode {
            sleepMode = .off
            finishPlayback(message: "已播完本集")
            return
        }
        switch queueMode {
        case .continuous:
            if activeIndex < items.count - 1 {
                moveEpisode(by: 1)
            } else {
                finishPlayback(message: "播放结束")
            }
        case .stop:
            finishPlayback(message: "播放结束")
        case .repeatOne:
            viewModel.seek(to: 0)
            viewModel.play()
            isPlaying = true
            showOSD("重新播放本集")
        case .repeatAll:
            if activeIndex < items.count - 1 {
                moveEpisode(by: 1)
            } else if items.count > 1 {
                activeIndex = 0
            } else {
                viewModel.seek(to: 0)
                viewModel.play()
                isPlaying = true
            }
        }
    }

    /// 把播放器恢复为播完暂停状态并显示控制层。
    /// - Parameter message: 播放画面中央显示的反馈文案。
    private func finishPlayback(message: String) {
        isPlaying = false
        currentTime = viewModel.duration
        canvasBridge.sync(time: currentTime, rate: 0)
        setControlsVisible(true)
        showOSD(message)
    }

    /// 释放上一集资源、打开当前条目并恢复其断点进度。
    private func openActiveItem() async {
        viewModel.teardown()
        canvasBridge.load(items: [])
        externalSubtitleCues = []
        externalSubtitleName = nil
        externalSubtitleResources = []
        selectedExternalSubtitleID = nil
        selectedOnlineSubtitleFileID = nil
        externalSubtitleOffset = 0
        subtitleFetchTask?.cancel()
        skipSegment = space.segments.segment(for: skipSegmentKey)
        currentTime = 0
        pendingSeekTarget = nil
        isSeeking = false
        isPlaying = false
        let directURL = activeItem.resolveURL(in: space)
        let compatibilityURL = activeItem.compatibilityPlaybackURL(in: space)
        let url: URL?
        switch playbackRouteMode {
        case .automatic:
            url = isUsingCompatibilityStream ? (compatibilityURL ?? directURL) : directURL
        case .direct:
            isUsingCompatibilityStream = false
            url = directURL
        case .compatible:
            isUsingCompatibilityStream = compatibilityURL != nil
            url = compatibilityURL
        }
        guard let url else {
            if playbackRouteMode == .compatible {
                danmakuOperationError = "当前视频源不提供服务器兼容流，请切换为自动或原始流"
            } else {
                danmakuOperationError = "无法访问 \(activeItem.displayName)，请重新连接媒体源"
            }
            return
        }
        if DemoMediaStore.contains(activeItem) {
            settings.danmakuConfig.enabled = true
        }
        if space.autoSubtitles { scheduleExternalSubtitleDiscovery(for: directURL ?? url) }
        wireCallbacks()
        await viewModel.open(
            url: url,
            displayName: automaticMatchName,
            settings: settings,
            requestHeaders: activeItem.requestHeaders(in: space),
            mediaFileName: activeItem.displayName,
            forceUniversalPlayer: forcesUniversalPlayer,
            progressKey: activeItem.mediaKey,
            danmakuMatchKey: danmakuMatchKey,
            nowPlaying: PlaybackNowPlayingMetadata(
                title: activeItem.libraryTitle,
                collectionTitle: activeItem.collectionTitle,
                subtitle: activeItem.episodeLabel,
                sourceName: activeItem.sourceName,
                queueIndex: activeIndex,
                queueCount: items.count,
                identifier: activeItem.id
            )
        )
        guard !space.locked, !Task.isCancelled else { return }
        if case .ready = viewModel.state {
            viewModel.play()
            isPlaying = true
            if let resumePosition = viewModel.resumePosition {
                currentTime = resumePosition
                showOSD("继续播放 · \(timeLabel(resumePosition))")
            } else if items.count > 1 {
                showOSD("第 \(activeIndex + 1) / \(items.count) 集")
            }
            scheduleControlsHide()
        }
    }

    /// 原始媒体流失败时自动切换 Jellyfin、Emby 或 Plex 的服务端兼容 HLS。
    /// - Parameter message: 原始播放器返回的错误说明。
    private func handlePlaybackFailure(_ message: String) {
        if !viewModel.usesUniversalPlayer {
            forcesUniversalPlayer = true
            showOSD("系统解码失败，正在切换通用解码器…")
            Task { await openActiveItem() }
            return
        }
        guard playbackRouteMode == .automatic,
              !isUsingCompatibilityStream,
              activeItem.compatibilityPlaybackURL(in: space) != nil else { return }
        isUsingCompatibilityStream = true
        showOSD("原始文件不兼容，正在切换服务器转码…")
        Task { await openActiveItem() }
    }

    /// 当前媒体是否提供由媒体服务器生成的兼容播放地址。
    private var isCompatibilityAvailable: Bool {
        activeItem.compatibilityPlaybackURL(in: space) != nil
    }

    /// 设置面板显示的实际播放路径。
    private var playbackPathLabel: String {
        switch playbackRouteMode {
        case .automatic:
            if isUsingCompatibilityStream { return "自动 · 服务器兼容流" }
            return viewModel.usesUniversalPlayer ? "自动 · 通用解码" : "自动 · 系统解码"
        case .direct:
            return "原始流"
        case .compatible:
            return isCompatibilityAvailable ? "兼容流" : "不可用"
        }
    }

    /// 应用用户选择的播放路径，并从当前集的断点重新打开视频。
    /// - Parameter mode: 自动、原始流或服务器兼容流。
    private func selectPlaybackRoute(_ mode: PlaybackRouteMode) {
        guard mode != .compatible || isCompatibilityAvailable else {
            showOSD("当前视频源不提供兼容流")
            return
        }
        guard mode != playbackRouteMode || (mode == .automatic && isUsingCompatibilityStream) else { return }
        playbackRouteMode = mode
        isUsingCompatibilityStream = mode == .compatible
        forcesUniversalPlayer = false
        showOSD("播放路径 · \(mode.title)")
        Task { await openActiveItem() }
    }

    /// 在播放失败页直接改用媒体服务器兼容流。
    private func retryWithCompatibilityStream() {
        playbackRouteMode = .compatible
        isUsingCompatibilityStream = true
        forcesUniversalPlayer = false
        showOSD("正在请求服务器兼容流…")
        Task { await openActiveItem() }
    }

    /// 返回当前节目各分集共享的片头片尾存储键。
    private var skipSegmentKey: String {
        activeItem.collectionID ?? activeItem.collectionTitle ?? activeItem.title
    }

    /// 使用稳定合集标识共享搜索名称，独立视频只保存自己的名称。
    private var danmakuSearchTitleKey: String {
        activeItem.collectionID.map { "collection:\($0)" } ?? "item:\(activeItem.id)"
    }

    /// 同一合集的不同季度分别确认，独立电影保留自己的偏好。
    private var danmakuMatchKey: String {
        let season = activeItem.season ?? ((activeItem.episode ?? activeItem.collectionIndex) == nil ? 0 : 1)
        return "\(danmakuSearchTitleKey)|season:\(season)"
    }

    /// 优先展示成功确认的搜索词，旧搜索词仅用于输入框，不影响自动匹配。
    private var savedDanmakuSearchTitle: String? {
        space.bindings.confirmedMatch(for: danmakuMatchKey)?.searchTitle
            ?? space.bindings.searchTitle(for: danmakuSearchTitleKey)
    }

    /// 用媒体库的作品名、季号和集号生成匹配词，避免季目录或冗长文件名降低命中率。
    private var automaticMatchName: String {
        let collectionTitle = activeItem.collectionTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let parsedTitle = activeItem.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let isSeasonFolder = collectionTitle.range(
            of: #"(?i)^(?:season|series|s)\s*0*\d{1,3}$|^第?\s*0*\d{1,3}\s*[季期部]$"#,
            options: .regularExpression
        ) != nil
        let title = !collectionTitle.isEmpty && !isSeasonFolder
            ? collectionTitle
            : (parsedTitle.isEmpty ? activeItem.displayName : parsedTitle)
        let episode = activeItem.episode ?? activeItem.collectionIndex
        guard let episode else { return title }
        return "\(title) S\(activeItem.season ?? 1)E\(episode)"
    }

    /// 播放器顶部同时显示作品名和当前集数。
    private var playerDisplayTitle: String {
        let title = activeItem.collectionTitle ?? viewModel.parsed?.title ?? activeItem.displayName
        guard let episodeLabel = activeItem.episodeLabel else { return title }
        return "\(title) · \(episodeLabel)"
    }

    /// 修改当前合集的一项跳过位置并立即持久化。
    /// - Parameters:
    ///   - introEnd: 新片头结束秒数；nil 表示保持不变。
    ///   - outroStart: 新片尾开始秒数；nil 表示保持不变。
    private func updateSkipSegment(introEnd: Double? = nil, outroStart: Double? = nil) {
        if let introEnd { skipSegment.introEnd = max(introEnd, 0) }
        if let outroStart { skipSegment.outroStart = max(outroStart, 0) }
        space.segments.save(skipSegment, for: skipSegmentKey)
        showOSD(introEnd != nil ? "已记住片头结束位置" : "已记住片尾开始位置")
    }

    /// 清除当前合集保存的片头与片尾位置。
    private func clearSkipSegment() {
        skipSegment = PlaybackSkipSegment()
        space.segments.save(skipSegment, for: skipSegmentKey)
        showOSD("已清除片头片尾位置")
    }

    /// 选择播放队列中的指定媒体条目。
    /// - Parameter item: 分集列表中点击的媒体。
    private func selectItem(_ item: LibraryItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }), index != activeIndex else {
            isShowingPlaylist = false
            return
        }
        isShowingPlaylist = false
        activeIndex = index
    }

    /// 从当前分集向前或向后移动一集。
    /// - Parameter delta: -1 表示上一集，1 表示下一集。
    private func moveEpisode(by delta: Int) {
        let target = min(max(activeIndex + delta, 0), items.count - 1)
        guard target != activeIndex else { return }
        activeIndex = target
    }

    /// 按选项创建或取消睡眠倒计时。
    /// - Parameter mode: 用户选择的睡眠模式。
    private func configureSleepTimer(_ mode: SleepTimerMode) {
        sleepTask?.cancel()
        guard let seconds = mode.seconds else {
            if mode == .off { showOSD("睡眠定时器已关闭") }
            return
        }
        showOSD("将在 \(mode.title)后暂停")
        sleepTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            viewModel.pause()
            isPlaying = false
            sleepMode = .off
            setControlsVisible(true)
            showOSD("睡眠定时器已暂停播放")
        }
    }

    /// 播放期间保持屏幕常亮，退出播放器后恢复系统策略。
    /// - Parameter disabled: true 表示禁用系统自动熄屏。
    private func setIdleTimerDisabled(_ disabled: Bool) {
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = disabled
        #endif
    }

    /// 切换播放或暂停，并同步弹幕插值状态。
    private func togglePlayback() {
        if isPlaying {
            viewModel.pause()
            isPlaying = false
            canvasBridge.sync(time: currentTime, rate: 0)
        } else {
            viewModel.play()
            isPlaying = true
            canvasBridge.sync(time: currentTime, rate: viewModel.playbackRate)
        }
        scheduleControlsHide()
    }

    /// 提交一次进度跳转，并在播放器确认目标时间前屏蔽旧周期回调。
    /// - Parameter time: 用户期望跳转到的播放秒数。
    private func commitSeek(to time: Double) {
        let upperBound = max(viewModel.duration, 0)
        let target = min(max(time, 0), upperBound)
        currentTime = target
        pendingSeekTarget = target
        isSeeking = false
        viewModel.seek(to: target)
        canvasBridge.sync(time: target, rate: isPlaying ? viewModel.playbackRate : 0)
        scheduleControlsHide()
    }

    #if os(iOS)
    /// iPad 的窗口尺寸可以独立于设备方向，不能依赖强制转屏。
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// iPad 在当前窗口内切换沉浸布局，iPhone 请求系统旋转。
    private func toggleLandscapeFullscreen() {
        if isPad {
            isWindowExpanded.toggle()
            setControlsVisible(true)
            return
        }
        guard !isChangingOrientation else { return }
        let target = !isFullscreenBackAction
        isChangingOrientation = true
        PlayerOrientationController.requestLandscape(target) { result in
            isChangingOrientation = false
            switch result {
            case .success:
                isLandscapeFullscreen = target
                showOSD(target ? "已进入横屏全屏" : "已退出横屏全屏")
            case .failure(let error):
                isLandscapeFullscreen = PlayerOrientationController.isLandscape()
                danmakuOperationError = "无法切换屏幕方向：\(error.localizedDescription)"
            }
        }
    }
    #endif

    /// 处理播放器返回动作；横屏全屏时优先恢复竖屏，再次点击才关闭播放器。
    private func handleBack() {
        if isPlaybackFailed {
            dismissPlayer()
            return
        }
        #if os(iOS)
        if isFullscreenBackAction {
            toggleLandscapeFullscreen()
            return
        }
        viewModel.pause()
        isPlaying = false
        dismissPlayer()
        #else
        resumesAfterExitCancellation = isPlaying
        viewModel.pause()
        isPlaying = false
        setControlsVisible(true)
        isConfirmingExit = true
        #endif
    }

    /// 关闭播放器；电视端内嵌覆盖层优先回调首页，触屏端继续使用系统模态关闭。
    private func dismissPlayer() {
        if let onDismissPlayer {
            onDismissPlayer()
        } else {
            dismiss()
        }
    }

    /// 取消退出确认，并在弹窗出现前处于播放状态时继续播放。
    private func cancelExitConfirmation() {
        setControlsVisible(true)
        #if os(tvOS)
        tvFocusedControl = .playPause
        #endif
        guard resumesAfterExitCancellation else { return }
        resumesAfterExitCancellation = false
        viewModel.play()
        isPlaying = true
        canvasBridge.sync(time: currentTime, rate: viewModel.playbackRate)
        scheduleControlsHide()
    }

    /// 返回按钮当前是否执行退出全屏动作。
    private var isFullscreenBackAction: Bool {
        #if os(iOS)
        isPad ? isWindowExpanded : (isLandscapeFullscreen || PlayerOrientationController.isLandscape())
        #else
        false
        #endif
    }

    /// 显示一条 1.5 秒后自动淡出的操作反馈
    private func showOSD(_ text: String) {
        osdTask?.cancel()
        if reduceMotion { osdText = text } else { withAnimation { osdText = text } }
        osdTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            if reduceMotion { osdText = nil } else { withAnimation { osdText = nil } }
        }
    }

    /// 显示或隐藏控制层，并遵守“减少动态效果”辅助功能设置。
    private func setControlsVisible(_ visible: Bool) {
        controlsTask?.cancel()
        #if os(tvOS)
        if visible { isTVRemoteSeekPending = false }
        #endif
        if reduceMotion {
            isShowingControls = visible
        } else {
            withAnimation(.easeInOut(duration: 0.2)) { isShowingControls = visible }
        }
        if visible { scheduleControlsHide() }
    }

    /// 播放时在六秒无操作后自动隐藏控制层。
    private func scheduleControlsHide() {
        controlsTask?.cancel()
        guard isPlaying, !isSeeking else { return }
        #if os(tvOS)
        guard shouldShowPlayerControls, tvScan == nil, !isShowingTVQuickSettings,
              !isShowingPlaybackPanel,
              !isShowingDanmakuPanel,
              !isShowingPlaylist else { return }
        #else
        guard touchScan == nil, !isShowingJumpPoints else { return }
        #endif
        controlsTask = Task {
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            if reduceMotion {
                isShowingControls = false
            } else {
                withAnimation(.easeInOut(duration: 0.2)) { isShowingControls = false }
            }
        }
    }

    /// 处理文件选择结果，并在安全作用域内读取本地弹幕。
    private func handleDanmakuImport(_ result: Result<[URL], Error>) {
        do {
            guard let fileURL = try result.get().first else { return }
            let hasAccess = fileURL.startAccessingSecurityScopedResource()
            defer {
                if hasAccess { fileURL.stopAccessingSecurityScopedResource() }
            }
            let data = try Data(contentsOf: fileURL)
            Task {
                do {
                    try await viewModel.importLocalDanmaku(data: data, fileName: fileURL.lastPathComponent)
                    showOSD("已导入 \(viewModel.localDanmakuCount) 条本地弹幕")
                } catch {
                    danmakuOperationError = error.localizedDescription
                }
            }
        } catch {
            danmakuOperationError = error.localizedDescription
        }
    }

    /// 读取并解析用户选择的 SRT、VTT、ASS 或 SSA 外挂字幕。
    /// - Parameter result: 系统文件选择结果。
    private func handleSubtitleImport(_ result: Result<[URL], Error>) {
        do {
            guard let fileURL = try result.get().first else { return }
            let hasAccess = fileURL.startAccessingSecurityScopedResource()
            defer { if hasAccess { fileURL.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: fileURL)
            let fileName = fileURL.lastPathComponent
            Task {
                do {
                    let cues = try await Task.detached(priority: .utility) {
                        try ExternalSubtitleParser.parse(data: data, fileName: fileName)
                    }.value
                    externalSubtitleCues = cues
                    externalSubtitleName = fileName
                    externalSubtitleResources = []
                    selectedExternalSubtitleID = nil
                    selectedOnlineSubtitleFileID = nil
                    isExternalSubtitleEnabled = true
                    showOSD("已载入 \(cues.count) 条外挂字幕")
                } catch {
                    danmakuOperationError = error.localizedDescription
                }
            }
        } catch {
            danmakuOperationError = error.localizedDescription
        }
    }

    /// 用户主动重新获取当前视频的同目录或媒体服务器字幕。
    private func fetchExternalSubtitles() {
        guard let videoURL = activeItem.resolveURL(in: space) else {
            danmakuOperationError = ExternalSubtitleError.notFound.localizedDescription
            return
        }
        scheduleExternalSubtitleDiscovery(for: videoURL, announcesResult: true)
    }

    /// 启动可取消的外挂字幕发现任务，切集时不会把旧结果写入新视频。
    /// - Parameters:
    ///   - videoURL: 当前视频原始地址。
    ///   - announcesResult: 是否向用户反馈未找到、成功或失败。
    private func scheduleExternalSubtitleDiscovery(
        for videoURL: URL,
        announcesResult: Bool = false
    ) {
        subtitleFetchTask?.cancel()
        let item = activeItem
        isFetchingExternalSubtitles = true
        subtitleFetchTask = Task {
            defer {
                if activeItem.id == item.id { isFetchingExternalSubtitles = false }
            }
            do {
                let resources = try await externalSubtitleResources(for: item, videoURL: videoURL)
                guard !Task.isCancelled, activeItem.id == item.id else { return }
                externalSubtitleResources = resources
                guard let preferred = preferredAutomaticSubtitle(in: resources, for: item) else {
                    if announcesResult {
                        if resources.isEmpty {
                            danmakuOperationError = ExternalSubtitleError.notFound.localizedDescription
                        } else {
                            showOSD("发现 \(resources.count) 个目录字幕，请手动选择")
                        }
                    }
                    return
                }
                _ = await loadExternalSubtitle(preferred, for: item.id, announcesResult: announcesResult)
            } catch {
                guard !Task.isCancelled, activeItem.id == item.id, announcesResult else { return }
                danmakuOperationError = "外挂字幕获取失败：\(error.localizedDescription)"
            }
        }
    }

    /// 汇总本地、WebDAV、DSM、Jellyfin、Emby 与 Plex 提供的外挂字幕。
    /// - Parameters:
    ///   - item: 当前媒体库条目。
    ///   - videoURL: 当前视频原始地址。
    /// - Returns: 已按设备语言优先级排序的可用字幕。
    private func externalSubtitleResources(
        for item: LibraryItem,
        videoURL: URL
    ) async throws -> [ExternalSubtitleResource] {
        let resources: [ExternalSubtitleResource]
        if videoURL.isFileURL {
            resources = try localSubtitleResources(beside: videoURL)
        } else if let profileID = item.sourceProfileID,
                  let profile = space.profiles.profile(id: profileID) {
            switch profile.kind {
            case .webDAV:
                let values = try await WebDAVClient(profile: profile).subtitleFiles(
                    directory: videoURL.deletingLastPathComponent()
                )
                resources = values
            case .synology:
                let storedPath = item.serverItemID?.replacingOccurrences(of: "synology:", with: "")
                    ?? URLComponents(url: videoURL, resolvingAgainstBaseURL: false)?.queryItems?
                        .first(where: { $0.name == "path" })?.value
                guard let storedPath else { return [] }
                let values = try await SynologyFileStationClient().subtitleFiles(
                    profile: profile,
                    videoPath: storedPath
                )
                resources = values
            case .jellyfin, .emby:
                guard let itemID = item.serverItemID else { return [] }
                resources = try await MediaBrowserClient().subtitleFiles(
                    profile: profile,
                    itemID: itemID,
                    preferredMediaSourceID: item.serverMediaSourceID
                )
            case .plex:
                guard let rawID = item.serverItemID else { return [] }
                let itemID = rawID.replacingOccurrences(of: "plex-video:", with: "")
                resources = try await PlexClient().subtitleFiles(profile: profile, itemID: itemID)
            }
        } else {
            resources = []
        }
        let unique = Dictionary(resources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ExternalSubtitlePreference.sorted(Array(unique.values), videoName: item.displayName)
    }

    /// 扫描本地视频同目录中的全部支持字幕，同名候选会在后续排序中优先。
    /// - Parameters:
    ///   - videoURL: 本地视频地址。
    /// - Returns: 可在安全作用域内读取的字幕资源。
    private func localSubtitleResources(beside videoURL: URL) throws -> [ExternalSubtitleResource] {
        let hasAccess = videoURL.startAccessingSecurityScopedResource()
        defer { if hasAccess { videoURL.stopAccessingSecurityScopedResource() } }
        return try FileManager.default.contentsOfDirectory(
            at: videoURL.deletingLastPathComponent(),
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        .filter {
            ExternalSubtitlePreference.supportedExtensions.contains($0.pathExtension.lowercased())
        }
        .map { ExternalSubtitleResource(url: $0, name: $0.lastPathComponent, requestHeaders: [:]) }
    }

    /// 选择适合自动加载的同目录或媒体服务器字幕，避免误载同目录中的其他视频字幕。
    /// - Parameters:
    ///   - resources: 当前媒体来源发现的字幕。
    ///   - item: 当前视频条目。
    /// - Returns: 同名且符合本地语言的字幕；媒体服务器专属字幕可直接返回首项。
    private func preferredAutomaticSubtitle(
        in resources: [ExternalSubtitleResource],
        for item: LibraryItem
    ) -> ExternalSubtitleResource? {
        if let profileID = item.sourceProfileID,
           let kind = space.profiles.profile(id: profileID)?.kind,
           [.jellyfin, .emby, .plex].contains(kind) {
            return resources.first
        }
        return resources.first {
            ExternalSubtitlePreference.matches(subtitleName: $0.name, videoName: item.displayName)
        }
    }

    /// 选择已发现的另一份外挂字幕并立即载入。
    /// - Parameter id: 字幕资源 URL 标识。
    private func selectExternalSubtitle(_ id: String) {
        guard let resource = externalSubtitleResources.first(where: { $0.id == id }) else { return }
        let itemID = activeItem.id
        subtitleFetchTask?.cancel()
        isFetchingExternalSubtitles = true
        subtitleFetchTask = Task {
            defer { if activeItem.id == itemID { isFetchingExternalSubtitles = false } }
            _ = await loadExternalSubtitle(resource, for: itemID, announcesResult: true)
        }
    }

    /// 接收用户在媒体源目录中手动选中的字幕并立即载入。
    /// - Parameter resource: 目录浏览器返回的字幕资源。
    private func selectBrowsedSubtitle(_ resource: ExternalSubtitleResource) {
        if !externalSubtitleResources.contains(where: { $0.id == resource.id }) {
            externalSubtitleResources.append(resource)
            externalSubtitleResources = ExternalSubtitlePreference.sorted(
                externalSubtitleResources,
                videoName: activeItem.displayName
            )
        }
        let itemID = activeItem.id
        subtitleFetchTask?.cancel()
        isFetchingExternalSubtitles = true
        subtitleFetchTask = Task {
            defer { if activeItem.id == itemID { isFetchingExternalSubtitles = false } }
            _ = await loadExternalSubtitle(resource, for: itemID, announcesResult: true)
        }
    }

    /// 下载并解析一份外挂字幕，成功后切换当前字幕轨。
    /// - Parameters:
    ///   - resource: 本地或远程字幕资源。
    ///   - itemID: 发起加载时的视频标识。
    ///   - announcesResult: 是否显示成功与失败反馈。
    /// - Returns: 字幕成功应用时返回 true。
    private func loadExternalSubtitle(
        _ resource: ExternalSubtitleResource,
        for itemID: String,
        announcesResult: Bool
    ) async -> Bool {
        do {
            let data = try await externalSubtitleData(from: resource)
            let cues = try await Task.detached(priority: .utility) {
                try ExternalSubtitleParser.parse(data: data, fileName: resource.name)
            }.value
            guard !Task.isCancelled, activeItem.id == itemID else { return false }
            externalSubtitleCues = cues
            externalSubtitleName = resource.name
            selectedExternalSubtitleID = resource.id
            selectedOnlineSubtitleFileID = nil
            isExternalSubtitleEnabled = true
            if announcesResult { showOSD("已载入 \(resource.name)") }
            return true
        } catch {
            guard !Task.isCancelled, activeItem.id == itemID, announcesResult else { return false }
            danmakuOperationError = "外挂字幕读取失败：\(error.localizedDescription)"
            return false
        }
    }

    /// 下载并加载用户在字幕中心选择的在线字幕。
    /// - Parameter candidate: OpenSubtitles 搜索候选。
    /// - Returns: 下载、解析并应用成功时返回 true。
    private func loadOnlineSubtitle(_ candidate: OnlineSubtitleCandidate) async -> Bool {
        guard let client = settings.makeOpenSubtitlesClient() else {
            danmakuOperationError = OpenSubtitlesError.missingConfiguration.localizedDescription
            return false
        }
        let itemID = activeItem.id
        isFetchingExternalSubtitles = true
        defer { if activeItem.id == itemID { isFetchingExternalSubtitles = false } }
        do {
            let downloaded = try await client.download(candidate)
            let cues = try await Task.detached(priority: .utility) {
                try ExternalSubtitleParser.parse(data: downloaded.data, fileName: downloaded.fileName)
            }.value
            guard !Task.isCancelled, activeItem.id == itemID else { return false }
            externalSubtitleCues = cues
            externalSubtitleName = downloaded.fileName
            selectedExternalSubtitleID = nil
            selectedOnlineSubtitleFileID = candidate.fileID
            isExternalSubtitleEnabled = true
            showOSD("已载入 \(ExternalSubtitlePreference.languageDisplayName(candidate.language))字幕")
            return true
        } catch {
            guard !Task.isCancelled, activeItem.id == itemID else { return false }
            danmakuOperationError = "在线字幕加载失败：\(error.localizedDescription)"
            return false
        }
    }

    /// 从本地安全作用域或带认证头的网络地址读取字幕数据。
    /// - Parameter resource: 待读取字幕资源。
    /// - Returns: 字幕原始数据。
    private func externalSubtitleData(from resource: ExternalSubtitleResource) async throws -> Data {
        if resource.url.isFileURL {
            let hasAccess = resource.url.startAccessingSecurityScopedResource()
            defer { if hasAccess { resource.url.stopAccessingSecurityScopedResource() } }
            return try await Task.detached(priority: .utility) {
                try Data(contentsOf: resource.url)
            }.value
        }
        var request = URLRequest(url: resource.url)
        resource.requestHeaders.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        let (data, response) = try await space.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ExternalSubtitleError.http(-1) }
        guard (200..<300).contains(http.statusCode) else { throw ExternalSubtitleError.http(http.statusCode) }
        return data
    }

    /// 返回文件选择器允许显示的本地弹幕类型。
    private var danmakuFileTypes: [UTType] {
        [.xml, .json, UTType(filenameExtension: "ass") ?? .plainText]
    }

    /// 返回外挂字幕文件选择器支持的格式。
    private var subtitleFileTypes: [UTType] {
        ["srt", "vtt", "ass", "ssa"].compactMap { UTType(filenameExtension: $0) }
    }

    /// 秒数转 mm:ss 或 h:mm:ss
    private func timeLabel(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "00:00" }
        let total = Int(seconds)
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%02d:%02d", m, s)
    }
}

/// 播放中的合集选集面板。
private struct PlaylistPicker: View {
    let items: [LibraryItem]
    let currentItemID: String
    let onSelect: (LibraryItem) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            #if os(tvOS)
            tvContent
            #else
            List {
                ForEach(Array(items.enumerated()), id: \.element.id) { offset, item in
                    Button {
                        onSelect(item)
                        dismiss()
                    } label: {
                        HStack(spacing: 12) {
                            Text("\(item.collectionIndex ?? offset + 1)")
                                .font(.caption.monospacedDigit())
                                .frame(width: 34, height: 34)
                                .background(.secondary.opacity(0.12), in: Circle())
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.displayName)
                                    .lineLimit(2)
                                Text(item.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if item.id == currentItemID {
                                Image(systemName: "speaker.wave.2.fill")
                                    .foregroundStyle(KanataTheme.accent)
                            }
                        }
                    }
                }
            }
            .navigationTitle(items.first?.collectionTitle ?? "选择分集")
            .kanataInlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .kanataToolbarTextButton()
                }
            }
            #endif
        }
    }

    #if os(tvOS)
    /// 构建电视端全屏分集面板，以独立背景和短标题避免文字与视频叠在一起。
    private var tvContent: some View {
        ZStack {
            KanataAmbientBackground()

            VStack(alignment: .leading, spacing: 26) {
                HStack(alignment: .center, spacing: 24) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(items.first?.collectionTitle ?? "选择分集")
                            .font(.largeTitle.bold())
                        Text("共 \(items.count) 集 · 选择后立即播放")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { dismiss() } label: {
                        Label("关闭", systemImage: "xmark")
                    }
                    .buttonStyle(KanataTVActionButtonStyle())
                }

                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { offset, item in
                            Button {
                                onSelect(item)
                                dismiss()
                            } label: {
                                HStack(spacing: 18) {
                                    Text("\(item.episode ?? item.collectionIndex ?? offset + 1)")
                                        .font(.headline.monospacedDigit())
                                        .foregroundStyle(item.id == currentItemID ? Color.black : Color.secondary)
                                        .frame(width: 52, height: 52)
                                        .background(
                                            item.id == currentItemID ? KanataTheme.accent : KanataTheme.elevatedSurface,
                                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        )
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(item.episodeLabel ?? "第 \(offset + 1) 集")
                                            .font(.title3.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Text(item.displayName)
                                            .font(.body)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 24)
                                    if item.id == currentItemID {
                                        Label("正在播放", systemImage: "speaker.wave.2.fill")
                                            .font(.headline)
                                            .foregroundStyle(KanataTheme.accent)
                                    } else {
                                        Image(systemName: "play.fill")
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, minHeight: 82, alignment: .leading)
                                .padding(.horizontal, 18)
                            }
                            .kanataDirectoryRowStyle(cornerRadius: 16)
                        }
                    }
                    .padding(6)
                }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
            }
            .frame(maxWidth: 1540, maxHeight: 920)
            .padding(.horizontal, 72)
            .padding(.vertical, 52)
        }
        .navigationBarHidden(true)
    }
    #endif
}

/// 弹幕来源候选选择（FR-MATCH-003）
struct CandidatePicker: View {
    let viewModel: PlayerViewModel
    let initialKeyword: String?
    @State private var keyword = ""
    @State private var operationError: String?
    @State private var selectedSource: DanmakuSourceId?
    @State private var pendingSeasonMismatch: ProviderCandidate?
    @State private var candidateRows: [CandidateRow] = []
    @State private var sourceCounts: [DanmakuSourceId: Int] = [:]
    @Environment(\.dismiss) private var dismiss

    /// 缓存候选的解析结果，焦点移动与滚动只读取展示数据。
    private struct CandidateRow: Identifiable {
        let candidate: ProviderCandidate
        let season: DanmakuSeasonAlignment
        let episode: DanmakuEpisodeAlignment
        let episodeTitle: String?
        let hasTimelineMismatch: Bool

        /// 沿用来源的稳定标识，避免缓存刷新重建列表焦点。
        var id: String { candidate.id }

        /// 标记需要人工确认的季度冲突。
        var hasSeasonMismatch: Bool {
            if case .mismatched = season { return true }
            return false
        }
    }
    #if os(tvOS)
    @FocusState private var focusedControl: TVCandidateFocus?

    /// Apple TV 弹幕来源弹窗中的可聚焦控件。
    private enum TVCandidateFocus: Hashable {
        case close
        case searchField
        case searchButton
        case removeBinding
        case removeLocal
        case candidate(String)
    }
    #endif

    var body: some View {
        NavigationStack {
            #if os(tvOS)
            tvContent
            #else
            compactContent
            #endif
        }
        .onAppear {
            keyword = initialKeyword ?? viewModel.parsed?.title ?? ""
            refreshCandidateRows()
            #if os(tvOS)
            focusInitialTVControl()
            #endif
        }
        .onChange(of: viewModel.candidates.map(\.id)) { _, _ in
            refreshCandidateRows()
            selectedSource = nil
        }
        .onChange(of: viewModel.isSearchingCandidates) { _, searching in
            if !searching { refreshCandidateRows() }
        }
        .onChange(of: viewModel.parsed) { _, _ in refreshCandidateRows() }
        .onChange(of: viewModel.duration) { _, _ in refreshCandidateRows() }
        .alert("弹幕季度不同", isPresented: Binding(
            get: { pendingSeasonMismatch != nil },
            set: { if !$0 { pendingSeasonMismatch = nil } }
        )) {
            Button("取消", role: .cancel) { pendingSeasonMismatch = nil }
            Button("仍然使用") {
                if let candidate = pendingSeasonMismatch { loadCandidate(candidate) }
                pendingSeasonMismatch = nil
            }
        } message: {
            if let candidate = pendingSeasonMismatch {
                Text("\(viewModel.seasonAlignment(for: candidate).title)。可能显示另一季的剧情弹幕，请确认后再使用。")
            }
        }
        #if os(tvOS)
        .onChange(of: viewModel.candidates.map(\.id)) { _, ids in
            if let id = ids.first { focusedControl = .candidate(id) }
        }
        .onChange(of: selectedSource) { _, _ in
            if let first = displayedCandidates.first { focusedControl = .candidate(first.id) }
        }
        #endif
        .alert(
            "弹幕操作失败",
            isPresented: Binding(
                get: { operationError != nil },
                set: { if !$0 { operationError = nil } }
            )
        ) {
            Button("好", role: .cancel) {}
        } message: {
            Text(operationError ?? "未知错误")
        }
    }

    #if !os(tvOS)
    /// 构建 iPhone 与 iPad 使用的紧凑分组列表。
    private var compactContent: some View {
        List {
            if let binding = viewModel.currentBinding {
                Section("当前绑定") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(binding.title)
                        HStack(spacing: 8) {
                            Text(binding.sourceInstanceName ?? binding.source.displayName)
                            if let episodeTitle = binding.episodeTitle, !episodeTitle.isEmpty {
                                Text(normalizedEpisodeTitle(episodeTitle))
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        Label(viewModel.episodeAlignment.title, systemImage: viewModel.episodeAlignment.symbol)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(bindingAlignmentColor)
                    }
                    Button("解除绑定", role: .destructive) {
                        viewModel.removeCurrentBinding()
                    }
                }
            }
            if viewModel.hasLocalDanmaku {
                Section("本地弹幕") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(viewModel.localDanmakuFileName ?? "已导入文件")
                        Text("\(viewModel.localDanmakuCount) 条 · 离线可用")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button("移除本地弹幕", role: .destructive) {
                        removeLocalDanmaku()
                    }
                }
            }
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("剧名、集数或平台播放页链接", text: $keyword)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onSubmit { searchCandidates() }
                        if viewModel.isSearchingCandidates { ProgressView() }
                    }
                    Button("搜索") { searchCandidates() }
                        .buttonStyle(KanataPrimaryButtonStyle())
                        .disabled(isSearchDisabled)
                    Text("请核对季度和集数。不同季的候选需要再次确认，选定后会记住。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Section("候选（\(viewModel.candidates.count)）") {
                sourceSelector
                if viewModel.candidates.isEmpty {
                    Text(emptyCandidateMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(displayedCandidates) { row in
                    Button { selectCandidate(row.candidate) } label: {
                        candidateDetails(row)
                    }
                }
            }
        }
        .navigationTitle("选择弹幕来源")
        .kanataInlineNavigationTitle()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("关闭") { dismiss() }
                    .kanataToolbarTextButton()
                    }
                }
            }
            #endif

    #if os(tvOS)
    /// 构建 Apple TV 双栏弹幕来源选择界面，减少默认列表的大片高亮与焦点跳跃。
    private var tvContent: some View {
        ZStack {
            KanataAmbientBackground()

            VStack(spacing: 28) {
                HStack(spacing: 20) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("选择弹幕来源")
                            .font(.largeTitle.bold())
                        Text("确认当前视频对应的作品与集数")
                            .font(.headline)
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

                HStack(alignment: .top, spacing: 30) {
                    tvSearchColumn
                        .frame(width: 520)
                    tvCandidateColumn
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
            .frame(maxWidth: 1720, maxHeight: 940)
            .padding(.horizontal, 72)
            .padding(.vertical, 50)
        }
        .navigationBarHidden(true)
    }

    /// 构建 Apple TV 左侧搜索、当前绑定与本地弹幕信息栏。
    private var tvSearchColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 14) {
                    Label("搜索作品", systemImage: "magnifyingglass")
                        .font(.system(size: 30, weight: .bold))
                    HStack(spacing: 12) {
                        Image(systemName: "text.magnifyingglass")
                            .foregroundStyle(KanataTheme.accent)
                        TextField("剧名、集数或播放页链接", text: $keyword)
                            .font(.system(size: 26))
                            .textFieldStyle(.plain)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .frame(maxWidth: .infinity)
                            .focused($focusedControl, equals: .searchField)
                            .onSubmit { searchCandidates() }
                        if viewModel.isSearchingCandidates { ProgressView() }
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .frame(minHeight: 84, alignment: .center)
                    Button { searchCandidates() } label: {
                        Label(viewModel.isSearchingCandidates ? "正在搜索" : "搜索弹幕", systemImage: "magnifyingglass")
                    }
                    .buttonStyle(KanataPrimaryButtonStyle())
                    .focused($focusedControl, equals: .searchButton)
                    .disabled(isSearchDisabled)
                    Text("请核对季度和集数；不同季的候选需要再次确认。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(24)
                .kanataGlassSurface(cornerRadius: 22, isElevated: true)

                if let binding = viewModel.currentBinding {
                    VStack(alignment: .leading, spacing: 14) {
                        Label("当前绑定", systemImage: "link.circle.fill")
                            .font(.title3.bold())
                            .foregroundStyle(KanataTheme.accent)
                        Text(binding.title)
                            .font(.headline)
                            .lineLimit(2)
                        HStack(spacing: 8) {
                            Text(binding.sourceInstanceName ?? binding.source.displayName)
                            if let episodeTitle = binding.episodeTitle, !episodeTitle.isEmpty {
                                Text(normalizedEpisodeTitle(episodeTitle))
                            }
                        }
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        Label(viewModel.episodeAlignment.title, systemImage: viewModel.episodeAlignment.symbol)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(bindingAlignmentColor)
                        Button("解除当前绑定", role: .destructive) {
                            viewModel.removeCurrentBinding()
                        }
                        .buttonStyle(KanataSecondaryButtonStyle())
                        .focused($focusedControl, equals: .removeBinding)
                    }
                    .padding(24)
                    .kanataGlassSurface(cornerRadius: 22, isElevated: true)
                }

                if viewModel.hasLocalDanmaku {
                    VStack(alignment: .leading, spacing: 12) {
                        Label("本地弹幕", systemImage: "doc.text.fill")
                            .font(.title3.bold())
                        Text(viewModel.localDanmakuFileName ?? "已导入文件")
                            .font(.headline)
                            .lineLimit(2)
                        Text("\(viewModel.localDanmakuCount) 条 · 离线可用")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Button("移除本地弹幕", role: .destructive) {
                            removeLocalDanmaku()
                        }
                        .buttonStyle(KanataSecondaryButtonStyle())
                        .focused($focusedControl, equals: .removeLocal)
                    }
                    .padding(24)
                    .kanataGlassSurface(cornerRadius: 22, isElevated: true)
                }
            }
            .padding(6)
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        .focusSection()
    }

    /// 构建 Apple TV 候选列表；滚动内容限定在结果区域，焦点框由内边距容纳。
    private var tvCandidateColumn: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                Text("匹配结果")
                    .font(.title2.bold())
                Spacer()
                Text("\(viewModel.candidates.count) 个候选")
                    .font(.headline)
                    .foregroundStyle(.secondary)
            }
            if let parsed = viewModel.parsed {
                Text("当前视频：\(parsed.title)\(parsed.season.map { " · 第 \($0) 季" } ?? "")\(parsed.episode.map { " · 第 \($0) 集" } ?? "")")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            sourceSelector
            if viewModel.candidates.isEmpty {
                VStack(spacing: 18) {
                    Image(systemName: viewModel.isSearchingCandidates ? "hourglass" : "text.magnifyingglass")
                        .font(.system(size: 54, weight: .light))
                        .foregroundStyle(KanataTheme.accent)
                    Text(viewModel.isSearchingCandidates ? "正在查找弹幕…" : emptyCandidateMessage)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 620)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .kanataGlassSurface(cornerRadius: 22, isElevated: true)
            } else {
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(displayedCandidates) { row in
                            Button { selectCandidate(row.candidate) } label: {
                                HStack(spacing: 20) {
                                    Image(systemName: row.hasSeasonMismatch
                                          ? "exclamationmark.triangle.fill"
                                          : row.episode.symbol)
                                        .font(.title2)
                                        .foregroundStyle(candidateAlignmentColor(row))
                                        .frame(width: 42)
                                    candidateDetails(row)
                                    Spacer(minLength: 16)
                                    VStack(alignment: .trailing, spacing: 6) {
                                        Text("\(Int(row.candidate.confidence * 100))%")
                                            .font(.title3.monospacedDigit().bold())
                                        Text(row.hasSeasonMismatch ? "需核对季度" : "匹配度")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Image(systemName: "chevron.right")
                                        .font(.headline)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 22)
                                .padding(.vertical, 18)
                                .frame(maxWidth: .infinity, minHeight: 104, alignment: .leading)
                                .background(
                                    KanataTheme.elevatedSurface,
                                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                                )
                            }
                            .kanataTVFocus(cornerRadius: 22)
                            .focused($focusedControl, equals: .candidate(row.id))
                        }
                    }
                    .padding(12)
                }
                .scrollIndicators(.hidden)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .kanataGlassSurface(cornerRadius: 24, isElevated: true)
        .focusSection()
    }

    /// 将 Apple TV 初始焦点放到首个候选；无候选时落到搜索按钮。
    private func focusInitialTVControl() {
        Task { @MainActor in
            await Task.yield()
            focusedControl = viewModel.candidates.first.map { .candidate($0.id) } ?? .searchButton
        }
    }
    #endif

    /// 返回候选列表没有内容时的状态说明。
    private var emptyCandidateMessage: String {
        viewModel.danmakuStats.isEmpty ? "输入作品关键词开始搜索" : viewModel.danmakuStats
    }

    /// 当前来源筛选后的候选；切换筛选不会重新请求网络。
    private var displayedCandidates: [CandidateRow] {
        guard let selectedSource else { return candidateRows }
        return candidateRows.filter { $0.candidate.source == selectedSource }
    }

    /// 仅在搜索结果或视频信息变化时解析季集号，同名候选共享季度解析结果。
    private func refreshCandidateRows() {
        var seasons: [String: DanmakuSeasonAlignment] = [:]
        var counts: [DanmakuSourceId: Int] = [:]
        candidateRows = viewModel.candidates.map { candidate in
            let season = seasons[candidate.title] ?? viewModel.seasonAlignment(for: candidate)
            seasons[candidate.title] = season
            counts[candidate.source, default: 0] += 1
            return CandidateRow(
                candidate: candidate,
                season: season,
                episode: viewModel.episodeAlignment(for: candidate),
                episodeTitle: candidate.episodeTitle.map(normalizedEpisodeTitle),
                hasTimelineMismatch: viewModel.hasTimelineMismatch(for: candidate)
            )
        }
        sourceCounts = counts
    }

    /// 按实际搜索结果列出来源入口及数量，便于逐平台查找正确季度。
    private var sourceSelector: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 10) {
                sourceButton(nil, title: "全部 · \(candidateRows.count)")
                ForEach(DanmakuSourceId.allCases.filter { source in
                    sourceCounts[source] != nil
                }, id: \.self) { source in
                    let count = sourceCounts[source] ?? 0
                    sourceButton(source, title: "\(source.displayName) · \(count)")
                }
            }
            .padding(4)
        }
        .scrollIndicators(.hidden)
    }

    /// 构建一个可聚焦的弹幕来源筛选按钮。
    private func sourceButton(_ source: DanmakuSourceId?, title: String) -> some View {
        Button { selectedSource = source } label: {
            Text(title)
                .font(.callout.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(
                    selectedSource == source ? KanataTheme.accent.opacity(0.22) : KanataTheme.elevatedSurface,
                    in: Capsule()
                )
        }
        #if os(tvOS)
        .kanataTVFocus(cornerRadius: 20)
        #else
        .buttonStyle(.plain)
        #endif
    }

    /// 返回搜索按钮当前是否不可用。
    private var isSearchDisabled: Bool {
        keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || viewModel.isSearchingCandidates
    }

    /// 发起一次手动弹幕搜索。
    private func searchCandidates() {
        Task { await viewModel.search(keyword: keyword) }
    }

    /// 加载用户选择的弹幕来源，成功后关闭弹窗。
    /// - Parameter candidate: 用户确认的候选分集。
    private func selectCandidate(_ candidate: ProviderCandidate) {
        if candidateHasSeasonMismatch(candidate) {
            pendingSeasonMismatch = candidate
            return
        }
        loadCandidate(candidate)
    }

    /// 加载已由用户确认的弹幕候选。
    private func loadCandidate(_ candidate: ProviderCandidate) {
        Task {
            if await viewModel.confirmCandidate(candidate) { dismiss() }
        }
    }

    /// 判断来源标题是否明确属于另一季。
    private func candidateHasSeasonMismatch(_ candidate: ProviderCandidate) -> Bool {
        if case .mismatched = viewModel.seasonAlignment(for: candidate) { return true }
        return false
    }

    /// 移除当前视频关联的本地弹幕，并显示失败原因。
    private func removeLocalDanmaku() {
        Task {
            do {
                try await viewModel.removeLocalDanmaku()
            } catch {
                operationError = error.localizedDescription
            }
        }
    }

    /// 生成 iOS 与 tvOS 共用的候选标题、来源和集数信息。
    /// - Parameter candidate: 要展示的候选弹幕分集。
    /// - Returns: 不包含操作按钮的候选说明视图。
    private func candidateDetails(_ row: CandidateRow) -> some View {
        let candidate = row.candidate
        return VStack(alignment: .leading, spacing: 6) {
            Text(candidate.title)
                .font(.headline)
                .foregroundStyle(.primary)
                .lineLimit(2)
            HStack(spacing: 8) {
                Text(candidate.sourceInstanceName ?? candidate.source.displayName)
                if let episodeTitle = row.episodeTitle, !episodeTitle.isEmpty {
                    Text(episodeTitle)
                }
                #if !os(tvOS)
                Text("匹配度 \(Int(candidate.confidence * 100))%")
                #endif
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if row.hasSeasonMismatch {
                Label(row.season.title, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(KanataTheme.warning)
            } else if case .matched = row.season {
                Label(row.season.title, systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(KanataTheme.success)
            } else if candidate.source == .bilibili {
                Label("季度未标明，请手动核对", systemImage: "questionmark.circle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Label(
                row.episode.title,
                systemImage: row.episode.symbol
            )
            .font(.caption.weight(.semibold))
            .foregroundStyle(candidateAlignmentColor(row))
            if row.hasTimelineMismatch {
                Label("片长差异较大，请确认是否同一版本", systemImage: "clock.badge.exclamationmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(KanataTheme.warning)
            }
        }
    }

    /// 规范化来源返回的分集标题，确保纯数字结果也明确显示“第几集”。
    /// - Parameter value: 来源返回的原始分集标题。
    /// - Returns: 保留已有集号，或为开头数字追加“第 N 集”。
    private func normalizedEpisodeTitle(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.range(of: #"第\s*\d+\s*[集话]"#, options: .regularExpression) != nil
            || trimmed.range(of: #"\b(?:EP|E)\s*\d+\b"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return trimmed
        }
        guard let match = trimmed.range(of: #"^\d+(?:\.\d+)?"#, options: .regularExpression) else {
            return trimmed
        }
        let number = String(trimmed[match])
        let remainder = trimmed[match.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return remainder.isEmpty ? "第 \(number) 集" : "第 \(number) 集 · \(remainder)"
    }

    /// 返回当前绑定集数对应状态的提示色。
    private var bindingAlignmentColor: Color {
        switch viewModel.episodeAlignment {
        case .matched: KanataTheme.success
        case .mismatched: KanataTheme.warning
        case .unavailable, .unverified: .secondary
        }
    }

    /// 返回候选分集对应状态的提示色。
    /// - Parameter candidate: 当前候选。
    /// - Returns: 一致为绿色，不一致为橙色，其余为次级文字色。
    private func candidateAlignmentColor(_ row: CandidateRow) -> Color {
        if row.hasSeasonMismatch { return KanataTheme.warning }
        return switch row.episode {
        case .matched: KanataTheme.success
        case .mismatched: KanataTheme.warning
        case .unavailable, .unverified: .secondary
        }
    }
}

/// 允许用户逐级浏览 WebDAV 或群晖目录并手动选择字幕。
private struct SubtitleDirectoryBrowserView: View {
    let profile: MediaSourceProfile
    let startKey: String
    let onSelect: (ExternalSubtitleResource) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var directoryStack: [(key: String, name: String)]
    @State private var entries: [ExternalSubtitleBrowserEntry] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    /// 使用当前视频所在目录创建字幕浏览器。
    /// - Parameters:
    ///   - profile: WebDAV 或群晖媒体源配置。
    ///   - startKey: WebDAV 目录 URL 或群晖目录路径。
    ///   - onSelect: 用户确认字幕文件后的回调。
    init(
        profile: MediaSourceProfile,
        startKey: String,
        onSelect: @escaping (ExternalSubtitleResource) -> Void
    ) {
        self.profile = profile
        self.startKey = startKey
        self.onSelect = onSelect
        self._directoryStack = State(initialValue: [(startKey, "视频所在目录")])
    }

    var body: some View {
        List {
            Section("当前位置") {
                HStack(spacing: 14) {
                    Image(systemName: profile.kind.symbol)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(KanataTheme.accent)
                        .frame(width: 44, height: 44)
                        .background(KanataTheme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(directoryStack.last?.name ?? "视频所在目录")
                            .font(.headline)
                        Text(profile.name)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 64)
                .kanataGlassSurface(cornerRadius: 16)
                .listRowBackground(Color.clear)

                if let rootKey = mediaSourceRootKey,
                   directoryStack.last?.key != rootKey {
                    Button {
                        Task { await returnToMediaSourceRoot(rootKey) }
                    } label: {
                        Label("返回媒体源根目录", systemImage: "externaldrive.badge.chevron.backward")
                            .frame(maxWidth: .infinity, minHeight: 54)
                    }
                    .buttonStyle(KanataSecondaryButtonStyle())
                    .listRowBackground(Color.clear)
                }
            }

            if let errorMessage {
                Section {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(KanataTheme.warning)
                }
            }

            Section("文件夹与字幕") {
                ForEach(entries) { entry in
                    Button {
                        select(entry)
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: entry.isDirectory ? "folder.fill" : "captions.bubble.fill")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(entry.isDirectory ? KanataTheme.accent : KanataTheme.success)
                                .frame(width: 42)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.name)
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                Text(entry.isDirectory ? "打开文件夹" : "使用这份字幕")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: entry.isDirectory ? "chevron.right" : "checkmark.circle")
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 16)
                        .frame(maxWidth: .infinity, minHeight: 70, alignment: .leading)
                    }
                    .kanataDirectoryRowStyle(cornerRadius: 16)
                    .listRowBackground(Color.clear)
                }
            }

            if !isLoading && entries.isEmpty && errorMessage == nil {
                ContentUnavailableView(
                    "当前目录没有字幕",
                    systemImage: "captions.bubble",
                    description: Text("可继续进入子文件夹；支持 SRT、VTT、ASS 和 SSA。")
                )
            }
        }
        .kanataFormBackground()
        .navigationTitle("选择字幕文件")
        .kanataInlineNavigationTitle()
        .overlay {
            if isLoading {
                ProgressView("正在读取目录…")
                    .padding(22)
                    .kanataGlassSurface(cornerRadius: 18, isElevated: true)
                    .allowsHitTesting(false)
            }
        }
        .toolbar {
            if directoryStack.count > 1 {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("上一级") { Task { await goBack() } }
                }
            }
        }
        .kanataTVExitCommand(isEnabled: directoryStack.count > 1) {
            Task { await goBack() }
        }
        .task { await load(startKey) }
    }

    /// 进入子文件夹，或确认并返回选中的字幕资源。
    /// - Parameter entry: 用户点击的目录浏览条目。
    private func select(_ entry: ExternalSubtitleBrowserEntry) {
        if entry.isDirectory, let key = entry.navigationKey {
            directoryStack.append((key, entry.name))
            Task { await load(key) }
        } else if let resource = entry.resource {
            onSelect(resource)
            dismiss()
        }
    }

    /// 返回上一级已访问目录并重新加载其内容。
    private func goBack() async {
        guard directoryStack.count > 1 else { return }
        directoryStack.removeLast()
        if let key = directoryStack.last?.key { await load(key) }
    }

    /// 清空当前路径并从媒体源根目录重新浏览。
    /// - Parameter rootKey: WebDAV 根 URL 或群晖空根路径。
    private func returnToMediaSourceRoot(_ rootKey: String) async {
        directoryStack = [(rootKey, profile.name)]
        await load(rootKey)
    }

    /// 返回当前媒体源可浏览的根目录标识。
    private var mediaSourceRootKey: String? {
        switch profile.kind {
        case .webDAV:
            guard let server = profile.serverURL else { return nil }
            return webDAVDirectoryURL(server: server, rootPath: profile.rootPath ?? "/").absoluteString
        case .synology:
            return ""
        case .jellyfin, .emby, .plex:
            return nil
        }
    }

    /// 根据媒体源类型读取当前目录中的文件夹与字幕。
    /// - Parameter key: WebDAV 目录 URL 或群晖目录路径。
    private func load(_ key: String) async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            switch profile.kind {
            case .webDAV:
                guard let directory = URL(string: key) else { throw MediaSourceError.invalidResponse }
                entries = try await WebDAVClient(profile: profile).subtitleBrowserEntries(directory: directory)
            case .synology:
                entries = try await SynologyFileStationClient().subtitleBrowserEntries(
                    profile: profile,
                    parentPath: key.isEmpty ? nil : key
                )
            case .jellyfin, .emby, .plex:
                entries = []
                errorMessage = "该媒体源通过服务器字幕轨道选择，无需浏览文件目录。"
            }
        } catch {
            entries = []
            errorMessage = error.localizedDescription
        }
    }
}

/// 聚合媒体同目录、手动目录浏览与在线搜索结果的字幕中心。
private struct SubtitleCenterView: View {
    let searchTitle: String
    let videoFileName: String
    let season: Int?
    let episode: Int?
    let directoryResources: [ExternalSubtitleResource]
    let selectedDirectoryID: String?
    let selectedOnlineFileID: Int?
    let isDiscoveringDirectory: Bool
    let sourceProfile: MediaSourceProfile?
    let videoURL: URL?
    let serverItemID: String?
    let onRefreshDirectory: () -> Void
    let onSelectDirectory: (String) -> Void
    let onSelectBrowsedSubtitle: (ExternalSubtitleResource) -> Void
    let onSelectOnline: (OnlineSubtitleCandidate) async -> Bool
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @State private var query: String
    @State private var onlineCandidates: [OnlineSubtitleCandidate] = []
    @State private var isSearching = false
    @State private var loadingOnlineFileID: Int?
    @State private var statusMessage: String?

    /// 创建字幕中心并使用当前作品名预填在线搜索关键词。
    /// - Parameters:
    ///   - searchTitle: 当前作品或媒体名称。
    ///   - videoFileName: 当前媒体的原始文件名，用于判断同名字幕。
    ///   - season: 当前季度。
    ///   - episode: 当前集数。
    ///   - directoryResources: 媒体同目录或服务器已发现字幕。
    ///   - selectedDirectoryID: 当前目录字幕标识。
    ///   - selectedOnlineFileID: 当前在线字幕文件标识。
    ///   - isDiscoveringDirectory: 是否正在扫描媒体目录。
    ///   - sourceProfile: 当前网络媒体源配置。
    ///   - videoURL: 当前视频原始地址。
    ///   - serverItemID: 媒体源中的原始条目标识。
    ///   - onRefreshDirectory: 重新扫描媒体目录操作。
    ///   - onSelectDirectory: 选择目录字幕操作。
    ///   - onSelectBrowsedSubtitle: 手动浏览后选择字幕的操作。
    ///   - onSelectOnline: 下载并选择在线字幕操作。
    init(
        searchTitle: String,
        videoFileName: String,
        season: Int?,
        episode: Int?,
        directoryResources: [ExternalSubtitleResource],
        selectedDirectoryID: String?,
        selectedOnlineFileID: Int?,
        isDiscoveringDirectory: Bool,
        sourceProfile: MediaSourceProfile?,
        videoURL: URL?,
        serverItemID: String?,
        onRefreshDirectory: @escaping () -> Void,
        onSelectDirectory: @escaping (String) -> Void,
        onSelectBrowsedSubtitle: @escaping (ExternalSubtitleResource) -> Void,
        onSelectOnline: @escaping (OnlineSubtitleCandidate) async -> Bool
    ) {
        self.searchTitle = searchTitle
        self.videoFileName = videoFileName
        self.season = season
        self.episode = episode
        self.directoryResources = directoryResources
        self.selectedDirectoryID = selectedDirectoryID
        self.selectedOnlineFileID = selectedOnlineFileID
        self.isDiscoveringDirectory = isDiscoveringDirectory
        self.sourceProfile = sourceProfile
        self.videoURL = videoURL
        self.serverItemID = serverItemID
        self.onRefreshDirectory = onRefreshDirectory
        self.onSelectDirectory = onSelectDirectory
        self.onSelectBrowsedSubtitle = onSelectBrowsedSubtitle
        self.onSelectOnline = onSelectOnline
        self._query = State(initialValue: searchTitle)
    }

    var body: some View {
        ZStack {
            KanataAmbientBackground()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: sectionSpacing) {
                    #if os(tvOS)
                    VStack(alignment: .leading, spacing: 8) {
                        Text("字幕中心").font(.system(size: 32, weight: .semibold))
                        Text(searchTitle).font(.system(size: 24)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    #else
                    heroCard
                    #endif
                    directorySection
                    onlineSection
                }
                .frame(maxWidth: contentMaxWidth)
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, verticalPadding)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
        }
        #if os(tvOS)
        .toolbar(.hidden, for: .navigationBar)
        .onExitCommand { dismiss() }
        #else
        .navigationTitle("字幕中心")
        .kanataInlineNavigationTitle()
        #endif
        .task {
            if directoryResources.isEmpty { onRefreshDirectory() }
        }
    }

    /// 构建说明当前视频和搜索范围的玻璃标题卡片。
    private var heroCard: some View {
        HStack(spacing: 18) {
            Image(systemName: "captions.bubble.fill")
                .font(heroIconFont)
                .foregroundStyle(KanataTheme.accent)
                .frame(width: heroIconSize, height: heroIconSize)
                .background(KanataTheme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(KanataTheme.accent.opacity(0.25), lineWidth: 1)
                }
            VStack(alignment: .leading, spacing: 6) {
                Text(searchTitle)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(mediaContextLabel)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text("同目录字幕无需配置；在线结果会优先匹配当前季集和系统语言。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(cardPadding)
        .kanataGlassSurface(cornerRadius: 24, isElevated: true)
    }

    /// 构建媒体源同目录字幕分区。
    private var directorySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader(
                title: "媒体同目录",
                detail: directoryResources.isEmpty ? "尚未发现字幕" : "\(directoryResources.count) 个候选",
                symbol: "folder.badge.gearshape",
                isLoading: isDiscoveringDirectory,
                actionTitle: "重新扫描",
                action: onRefreshDirectory
            )
            if let sourceProfile, let startKey = subtitleBrowserStartKey {
                NavigationLink {
                    SubtitleDirectoryBrowserView(
                        profile: sourceProfile,
                        startKey: startKey,
                        onSelect: onSelectBrowsedSubtitle
                    )
                } label: {
                    KanataRowLabel(
                        title: "浏览媒体目录",
                        detail: "逐级打开文件夹并手动选择字幕文件",
                        symbol: "folder.badge.plus"
                    )
                    .padding(.horizontal, 14)
                }
                .kanataDirectoryRowStyle(cornerRadius: 18)
            }
            if directoryResources.isEmpty {
                emptyCard(
                    title: isDiscoveringDirectory ? "正在扫描媒体目录" : "当前目录没有可用字幕",
                    detail: "支持 SRT、VTT、ASS 和 SSA；WebDAV、群晖及媒体服务器字幕也会显示在这里。",
                    symbol: isDiscoveringDirectory ? "arrow.triangle.2.circlepath" : "doc.text.magnifyingglass"
                )
            } else {
                ForEach(directoryResources) { resource in
                    Button {
                        onSelectDirectory(resource.id)
                        statusMessage = "正在加载 \(resource.name)"
                    } label: {
                        directoryCandidateRow(resource)
                    }
                    .kanataDirectoryRowStyle(cornerRadius: 18)
                    .disabled(isDiscoveringDirectory || loadingOnlineFileID != nil)
                }
            }
        }
    }

    /// 返回可手动浏览的 WebDAV 或群晖起始目录标识。
    private var subtitleBrowserStartKey: String? {
        guard let sourceProfile else { return nil }
        switch sourceProfile.kind {
        case .webDAV:
            return videoURL?.deletingLastPathComponent().absoluteString
        case .synology:
            guard let raw = serverItemID?.replacingOccurrences(of: "synology:", with: "") else { return nil }
            return (raw as NSString).deletingLastPathComponent
        case .jellyfin, .emby, .plex:
            return nil
        }
    }

    /// 构建网络搜索输入和候选结果分区。
    private var onlineSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader(
                title: "在线字幕",
                detail: onlineCandidates.isEmpty ? "OpenSubtitles" : "\(onlineCandidates.count) 个结果",
                symbol: "network",
                isLoading: isSearching
            )
            VStack(spacing: 14) {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(KanataTheme.accent)
                    TextField("输入作品名或文件名", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit { searchOnline() }
                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清空搜索词")
                    }
                }
                .padding(.horizontal, 16)
                .frame(minHeight: searchFieldHeight)
                .background(KanataTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(KanataTheme.separator, lineWidth: 1)
                }

                Button(action: searchOnline) {
                    HStack(spacing: 10) {
                        if isSearching { ProgressView().tint(.white) }
                        Label(isSearching ? "正在搜索…" : "搜索网络字幕", systemImage: "sparkle.magnifyingglass")
                    }
                }
                .buttonStyle(KanataPrimaryButtonStyle())
                .disabled(isSearching || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if !settings.hasOpenSubtitlesConfiguration {
                    Label("请先在设置中填写个人 OpenSubtitles API Key", systemImage: "key.horizontal")
                        .font(.footnote)
                        .foregroundStyle(KanataTheme.warning)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let statusMessage {
                    Text(statusMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(cardPadding)
            .kanataGlassSurface(cornerRadius: 22)

            ForEach(onlineCandidates) { candidate in
                Button {
                    Task { await selectOnline(candidate) }
                } label: {
                    onlineCandidateRow(candidate)
                }
                .kanataDirectoryRowStyle(cornerRadius: 18)
                .disabled(loadingOnlineFileID != nil)
            }
        }
    }

    /// 构建可复用的分区标题与可选刷新操作。
    /// - Parameters:
    ///   - title: 分区标题。
    ///   - detail: 结果数量或来源说明。
    ///   - symbol: 分区图标。
    ///   - isLoading: 是否显示加载状态。
    ///   - actionTitle: 可选操作文案。
    ///   - action: 可选操作。
    /// - Returns: 左右信息对齐的标题栏。
    private func sectionHeader(
        title: String,
        detail: String,
        symbol: String,
        isLoading: Bool,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) -> some View {
        HStack(spacing: 10) {
            Label(title, systemImage: symbol)
                #if os(tvOS)
                .font(.system(size: 27, weight: .semibold))
                #else
                .font(.headline)
                #endif
                .foregroundStyle(.primary)
            if isLoading { ProgressView().controlSize(.small) }
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.plain)
                    .foregroundStyle(KanataTheme.accent)
                    .disabled(isLoading)
            }
        }
        .padding(.horizontal, 4)
    }

    /// 构建一个同目录字幕候选行。
    /// - Parameter resource: 媒体目录或服务器字幕资源。
    /// - Returns: 带格式、语言优先级和选中状态的候选行。
    private func directoryCandidateRow(_ resource: ExternalSubtitleResource) -> some View {
        HStack(spacing: 14) {
            Image(systemName: resource.url.isFileURL ? "doc.text.fill" : "server.rack")
                .font(.title3.weight(.semibold))
                .foregroundStyle(KanataTheme.accent)
                .frame(width: 42)
            VStack(alignment: .leading, spacing: 5) {
                Text(resource.name)
                    #if os(tvOS)
                    .font(.system(size: 26, weight: .medium))
                    .truncationMode(.middle)
                    #else
                    .font(.headline)
                    #endif
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                HStack(spacing: 8) {
                    subtitleBadge(resource.url.pathExtension.uppercased())
                    if ExternalSubtitlePreference.languageRank(fileName: resource.name) == 0 {
                        subtitleBadge("系统语言", tint: KanataTheme.success)
                    }
                    if ExternalSubtitlePreference.matches(subtitleName: resource.name, videoName: videoFileName) {
                        subtitleBadge("同名匹配", tint: KanataTheme.accent)
                    }
                }
            }
            Spacer(minLength: 12)
            if selectedDirectoryID == resource.id {
                Label("使用中", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(KanataTheme.success)
            } else {
                Image(systemName: "chevron.right")
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: candidateRowHeight)
    }

    /// 构建一个在线字幕候选行。
    /// - Parameter candidate: OpenSubtitles 搜索结果。
    /// - Returns: 展示语言、季集、版本和质量信息的候选行。
    private func onlineCandidateRow(_ candidate: OnlineSubtitleCandidate) -> some View {
        HStack(spacing: 14) {
            VStack(spacing: 4) {
                Text(ExternalSubtitlePreference.languageDisplayName(candidate.language))
                    .font(.caption.weight(.bold))
                    .multilineTextAlignment(.center)
                Image(systemName: candidate.isTrusted ? "checkmark.shield.fill" : "captions.bubble")
                    .foregroundStyle(candidate.isTrusted ? KanataTheme.success : KanataTheme.accent)
            }
            .frame(width: languageBadgeWidth)
            VStack(alignment: .leading, spacing: 5) {
                Text(candidate.displayTitle)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(candidate.releaseName ?? candidate.fileName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                HStack(spacing: 8) {
                    if isExactEpisode(candidate) { subtitleBadge("季集匹配", tint: KanataTheme.success) }
                    if candidate.isTrusted { subtitleBadge("可信来源", tint: KanataTheme.success) }
                    if candidate.isHearingImpaired { subtitleBadge("听障字幕") }
                    subtitleBadge("\(candidate.downloadCount.formatted()) 次下载")
                }
            }
            Spacer(minLength: 12)
            if loadingOnlineFileID == candidate.fileID {
                ProgressView()
            } else if selectedOnlineFileID == candidate.fileID {
                Label("使用中", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(KanataTheme.success)
            } else {
                Image(systemName: "arrow.down.circle")
                    .font(.title3)
                    .foregroundStyle(KanataTheme.accent)
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: candidateRowHeight)
    }

    /// 构建紧凑的字幕属性标签。
    /// - Parameters:
    ///   - title: 标签文字。
    ///   - tint: 标签强调色。
    /// - Returns: 带半透明底色的胶囊标签。
    private func subtitleBadge(_ title: String, tint: Color = .secondary) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(tint.opacity(0.10), in: Capsule())
    }

    /// 构建没有候选时的玻璃占位卡片。
    /// - Parameters:
    ///   - title: 状态标题。
    ///   - detail: 说明文字。
    ///   - symbol: 状态图标。
    /// - Returns: 保持页面节奏的空状态卡片。
    private func emptyCard(title: String, detail: String, symbol: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(KanataTheme.accent)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(cardPadding)
        .kanataGlassSurface(cornerRadius: 20)
    }

    /// 发起在线字幕搜索并更新候选列表。
    private func searchOnline() {
        guard !isSearching else { return }
        guard let client = settings.makeOpenSubtitlesClient() else {
            statusMessage = OpenSubtitlesError.missingConfiguration.localizedDescription
            return
        }
        isSearching = true
        statusMessage = nil
        Task {
            defer { isSearching = false }
            do {
                onlineCandidates = try await client.search(query: query, season: season, episode: episode)
                statusMessage = onlineCandidates.isEmpty
                    ? "没有找到匹配结果，可以尝试作品原名或英文名"
                    : "结果已按季集匹配和系统语言排序"
            } catch {
                onlineCandidates = []
                statusMessage = "搜索失败：\(error.localizedDescription)"
            }
        }
    }

    /// 下载并应用一个在线字幕候选。
    /// - Parameter candidate: 用户选中的搜索结果。
    private func selectOnline(_ candidate: OnlineSubtitleCandidate) async {
        guard loadingOnlineFileID == nil else { return }
        loadingOnlineFileID = candidate.fileID
        statusMessage = "正在下载 \(ExternalSubtitlePreference.languageDisplayName(candidate.language))字幕…"
        let success = await onSelectOnline(candidate)
        if success { statusMessage = "字幕已加载并开始显示" }
        loadingOnlineFileID = nil
    }

    /// 判断在线候选是否与当前季集完全一致。
    /// - Parameter candidate: 在线字幕候选。
    /// - Returns: 当前集数一致，且有季度时季度也一致。
    private func isExactEpisode(_ candidate: OnlineSubtitleCandidate) -> Bool {
        guard let episode else { return true }
        guard candidate.episode == episode else { return false }
        guard let season else { return true }
        return candidate.season == season
    }

    /// 当前媒体的季集说明。
    private var mediaContextLabel: String {
        if let season, let episode { return "第 \(season) 季 · 第 \(episode) 集" }
        if let episode { return "第 \(episode) 集" }
        return "单个视频"
    }

    /// 返回不同设备上的页面水平安全间距。
    private var horizontalPadding: CGFloat {
        #if os(tvOS)
        34
        #else
        20
        #endif
    }

    /// 返回不同设备上的页面垂直安全间距。
    private var verticalPadding: CGFloat {
        #if os(tvOS)
        32
        #else
        24
        #endif
    }

    /// 返回字幕中心的最大内容宽度，避免电视端信息过度拉伸。
    private var contentMaxWidth: CGFloat {
        #if os(tvOS)
        1_420
        #else
        760
        #endif
    }

    /// 返回页面各功能区之间的垂直间距。
    private var sectionSpacing: CGFloat { 28 }

    /// 返回玻璃卡片的自适应内边距。
    private var cardPadding: CGFloat {
        #if os(tvOS)
        26
        #else
        18
        #endif
    }

    /// 返回字幕候选行的最小高度。
    private var candidateRowHeight: CGFloat {
        #if os(tvOS)
        104
        #else
        76
        #endif
    }

    /// 返回搜索输入框的最小高度。
    private var searchFieldHeight: CGFloat {
        #if os(tvOS)
        66
        #else
        50
        #endif
    }

    /// 返回标题卡片图标的可视尺寸。
    private var heroIconSize: CGFloat {
        #if os(tvOS)
        82
        #else
        58
        #endif
    }

    /// 返回标题卡片图标使用的动态字号。
    private var heroIconFont: Font {
        #if os(tvOS)
        .largeTitle
        #else
        .title2
        #endif
    }

    /// 返回语言标识栏的固定宽度，保持候选文字纵向对齐。
    private var languageBadgeWidth: CGFloat {
        #if os(tvOS)
        112
        #else
        78
        #endif
    }
}

/// 播放器二级控制面板，集中放置低频但重要的画面、音轨、字幕与媒体信息。
struct PlaybackOptionsPanel: View {
    let viewModel: PlayerViewModel
    let startsAtSubtitles: Bool
    @Environment(AppSettings.self) private var settings
    @Binding var scalingMode: PlayerScalingMode
    @Binding var queueMode: PlaybackQueueMode
    @Binding var sleepMode: SleepTimerMode
    let playbackRouteMode: PlaybackRouteMode
    let playbackPathLabel: String
    let isCompatibilityAvailable: Bool
    let hasExternalSubtitle: Bool
    let externalSubtitleName: String?
    let externalSubtitleResources: [ExternalSubtitleResource]
    let selectedExternalSubtitleID: String?
    let selectedOnlineSubtitleFileID: Int?
    let subtitleSearchTitle: String
    let subtitleVideoFileName: String
    let subtitleSearchSeason: Int?
    let subtitleSearchEpisode: Int?
    let subtitleSourceProfile: MediaSourceProfile?
    let subtitleVideoURL: URL?
    let subtitleServerItemID: String?
    @Binding var externalSubtitleEnabled: Bool
    @Binding var externalSubtitleOffset: Double
    let isFetchingExternalSubtitles: Bool
    let skipSegment: PlaybackSkipSegment
    let onImportDanmaku: () -> Void
    let onMatchDanmaku: () -> Void
    let onImportSubtitle: () -> Void
    let onFetchExternalSubtitles: () -> Void
    let onSelectExternalSubtitle: (String) -> Void
    let onSelectBrowsedSubtitle: (ExternalSubtitleResource) -> Void
    let onSelectOnlineSubtitle: (OnlineSubtitleCandidate) async -> Bool
    let onMarkIntro: () -> Void
    let onMarkOutro: () -> Void
    let onClearSkipSegment: () -> Void
    let onSelectPlaybackRoute: (PlaybackRouteMode) -> Void
    let onPictureInPicture: () -> Void
    let onDismissPanel: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @FocusState private var routeEntryFocused: Bool
    @FocusState private var subtitleEntryFocused: Bool

    /// 从字幕快捷入口进入时只呈现字幕和音轨。
    private var tracksOnly: Bool { startsAtSubtitles }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                #if os(tvOS)
                TVPlayerPanelHeader(title: tracksOnly ? "字幕与音轨" : "播放设置", onClose: closePanel, autofocus: false)
                #endif
            KanataSettingsForm(playerPanel: true) {
                if !tracksOnly {
                    Section("播放") {
                        Menu {
                            ForEach(PlaybackRouteMode.allCases) { mode in
                                Button {
                                    onSelectPlaybackRoute(mode)
                                } label: {
                                    if playbackRouteMode == mode {
                                        Label(mode.title, systemImage: "checkmark")
                                    } else {
                                        Text(mode.title)
                                    }
                                }
                                .disabled(mode == .compatible && !isCompatibilityAvailable)
                            }
                        } label: {
                            LabeledContent("播放路径", value: playbackPathLabel)
                        }
                        #if os(iOS)
                        .foregroundStyle(.primary)
                        #endif
                        .focused($routeEntryFocused)
                        Menu {
                            ForEach([0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4], id: \.self) { rate in
                                Button {
                                    viewModel.setPlaybackRate(rate)
                                } label: {
                                    if abs(viewModel.playbackRate - rate) < 0.001 {
                                        Label(playbackRateLabel(rate), systemImage: "checkmark")
                                    } else {
                                        Text(playbackRateLabel(rate))
                                    }
                                }
                            }
                        } label: {
                            LabeledContent("播放速度", value: playbackRateLabel(viewModel.playbackRate))
                        }
                        #if os(iOS)
                        .foregroundStyle(.primary)
                        #endif
                        #if os(tvOS)
                        Menu {
                            ForEach(PlaybackQueueMode.allCases) { mode in
                                Button { queueMode = mode } label: {
                                    if queueMode == mode { Label(mode.title, systemImage: "checkmark") }
                                    else { Text(mode.title) }
                                }
                            }
                        } label: {
                            LabeledContent("连播方式", value: queueMode.title)
                        }
                        Menu {
                            ForEach(SleepTimerMode.allCases) { mode in
                                Button { sleepMode = mode } label: {
                                    if sleepMode == mode { Label(mode.title, systemImage: "checkmark") }
                                    else { Text(mode.title) }
                                }
                            }
                        } label: {
                            LabeledContent("睡眠定时器", value: sleepMode.title)
                        }
                        Menu {
                            ForEach(PlayerScalingMode.allCases) { mode in
                                Button { scalingMode = mode } label: {
                                    if scalingMode == mode { Label(mode.title, systemImage: "checkmark") }
                                    else { Text(mode.title) }
                                }
                            }
                        } label: {
                            LabeledContent("画面比例", value: scalingMode.title)
                        }
                        #else
                        Picker("连播方式", selection: $queueMode) {
                            ForEach(PlaybackQueueMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        Picker("睡眠定时器", selection: $sleepMode) {
                            ForEach(SleepTimerMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        Picker("画面比例", selection: $scalingMode) {
                            ForEach(PlayerScalingMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }
                        .pickerStyle(.segmented)
                        #endif
                    }

                    Section("片头与片尾") {
                        Button(action: onMarkIntro) {
                            Label("将当前位置设为片头结束", systemImage: "forward.end")
                        }
                        Button(action: onMarkOutro) {
                            Label("将当前位置设为片尾开始", systemImage: "flag.checkered")
                        }
                        if skipSegment.introEnd != nil || skipSegment.outroStart != nil {
                            if let introEnd = skipSegment.introEnd {
                                LabeledContent("片头结束", value: segmentTimeLabel(introEnd))
                            }
                            if let outroStart = skipSegment.outroStart {
                                LabeledContent("片尾开始", value: segmentTimeLabel(outroStart))
                            }
                            Button("清除片头片尾位置", role: .destructive, action: onClearSkipSegment)
                        }
                    }
                }

                if !viewModel.audioTracks.isEmpty {
                    Section("音轨") {
                        #if os(tvOS)
                        Menu {
                            ForEach(viewModel.audioTracks) { track in
                                Button { viewModel.selectAudioTrack(id: track.id) } label: {
                                    if viewModel.selectedAudioTrackID == track.id {
                                        Label(audioTitle(track.title), systemImage: "checkmark")
                                    } else {
                                        Text(audioTitle(track.title))
                                    }
                                }
                            }
                        } label: {
                            LabeledContent(
                                "当前音轨",
                                value: audioTitle(viewModel.audioTracks.first(where: { $0.id == viewModel.selectedAudioTrackID })?.title)
                            )
                        }
                        #else
                        Picker(
                            "当前音轨",
                            selection: Binding(
                                get: { viewModel.selectedAudioTrackID },
                                set: { id in if let id { viewModel.selectAudioTrack(id: id) } }
                            )
                        ) {
                            ForEach(viewModel.audioTracks) { track in
                                Text(audioTitle(track.title)).tag(Optional(track.id))
                            }
                        }
                        #endif
                    }
                }

                Section("字幕") {
                    #if os(tvOS)
                    Menu {
                        ForEach(viewModel.subtitleTracks) { track in
                            Button { viewModel.selectSubtitleTrack(id: track.id) } label: {
                                if viewModel.selectedSubtitleTrackID == track.id {
                                    Label(track.title, systemImage: "checkmark")
                                } else {
                                    Text(track.title)
                                }
                            }
                        }
                    } label: {
                        LabeledContent(
                            "内封字幕",
                            value: viewModel.subtitleTracks.first(where: { $0.id == viewModel.selectedSubtitleTrackID })?.title ?? "关闭"
                        )
                    }
                    #else
                    Picker(
                        "内封字幕",
                        selection: Binding(
                            get: { viewModel.selectedSubtitleTrackID },
                            set: { viewModel.selectSubtitleTrack(id: $0) }
                        )
                    ) {
                        ForEach(viewModel.subtitleTracks) { track in
                            Text(track.title).tag(track.id)
                        }
                    }
                    #endif
                    NavigationLink {
                        SubtitleCenterView(
                            searchTitle: subtitleSearchTitle,
                            videoFileName: subtitleVideoFileName,
                            season: subtitleSearchSeason,
                            episode: subtitleSearchEpisode,
                            directoryResources: externalSubtitleResources,
                            selectedDirectoryID: selectedExternalSubtitleID,
                            selectedOnlineFileID: selectedOnlineSubtitleFileID,
                            isDiscoveringDirectory: isFetchingExternalSubtitles,
                            sourceProfile: subtitleSourceProfile,
                            videoURL: subtitleVideoURL,
                            serverItemID: subtitleServerItemID,
                            onRefreshDirectory: onFetchExternalSubtitles,
                            onSelectDirectory: onSelectExternalSubtitle,
                            onSelectBrowsedSubtitle: onSelectBrowsedSubtitle,
                            onSelectOnline: onSelectOnlineSubtitle
                        )
                    } label: {
                        KanataRowLabel(
                            title: "字幕中心",
                            detail: tracksOnly ? "选择同目录字幕或在线搜索" : subtitleCenterDetail,
                            symbol: "captions.bubble.fill"
                        )
                    }
                    .kanataDirectoryRowStyle(cornerRadius: 12)
                    .listRowBackground(Color.clear)
                    .focused($subtitleEntryFocused)
                    .id("subtitle-center")
                    #if !os(tvOS)
                    Button(action: onImportSubtitle) {
                        Label("导入 SRT / VTT / ASS / SSA", systemImage: "captions.bubble")
                    }
                    #endif
                    if hasExternalSubtitle {
                        Toggle("显示外挂字幕", isOn: $externalSubtitleEnabled)
                        LabeledContent("当前文件", value: externalSubtitleName ?? "已导入")
                        #if !os(tvOS)
                        Stepper(
                            value: $externalSubtitleOffset,
                            in: -30...30,
                            step: 0.1
                        ) {
                            Text(String(
                                format: "字幕延迟 %@%.1f 秒",
                                externalSubtitleOffset >= 0 ? "+" : "",
                                externalSubtitleOffset
                            ))
                        }
                        if externalSubtitleOffset != 0 {
                            Button("重置字幕延迟") { externalSubtitleOffset = 0 }
                        }
                        #else
                        TVValueAdjuster(
                            title: "字幕延迟",
                            value: String(format: "%+.1f 秒", externalSubtitleOffset),
                            onDecrement: { externalSubtitleOffset = max(-30, externalSubtitleOffset - 0.1) },
                            onIncrement: { externalSubtitleOffset = min(30, externalSubtitleOffset + 0.1) },
                            onReset: { externalSubtitleOffset = 0 }
                        )
                        #endif
                    }
                }

                #if os(iOS)
                if !tracksOnly, !viewModel.space.isPrivate {
                Section("输出") {
                    Button {
                        closePanel()
                        onPictureInPicture()
                    } label: {
                        Label("进入画中画", systemImage: "pip.enter")
                    }
                    ZStack {
                        HStack {
                            Label("选择 AirPlay 设备", systemImage: "airplayvideo")
                            Spacer()
                            Image(systemName: "airplayvideo")
                                .foregroundStyle(.tint)
                                .frame(width: 44, height: 44)
                        }
                        .allowsHitTesting(false)
                        AirPlayRouteButton(isVisuallyHidden: true)
                            .frame(maxWidth: .infinity, minHeight: 52)
                    }
                    .contentShape(Rectangle())
                }
                }
                #endif

                if !tracksOnly {
                    if settings.isFullFeatureAccessEnabled {
                        Section("弹幕来源") {
                            Button(action: onMatchDanmaku) {
                                Label("搜索或重新匹配弹幕", systemImage: "text.magnifyingglass")
                            }
                            #if !os(tvOS)
                            Button(action: onImportDanmaku) {
                                Label("导入本地弹幕文件", systemImage: "doc.badge.plus")
                            }
                            #endif
                        }
                    }

                    Section("媒体信息") {
                        LabeledContent("播放路径", value: playbackPathLabel)
                        LabeledContent("分辨率", value: viewModel.mediaInfo.resolution)
                        LabeledContent("时长", value: viewModel.mediaInfo.duration)
                        LabeledContent("来源", value: viewModel.mediaInfo.source)
                        LabeledContent("弹幕", value: viewModel.danmakuStats.isEmpty ? "尚未加载" : viewModel.danmakuStats)
                    }
                }
            }
            .kanataFormBackground()
            #if !os(tvOS)
            .navigationTitle(tracksOnly ? "字幕与音轨" : "播放设置")
            .kanataInlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成", action: closePanel)
                        .kanataToolbarTextButton()
            }
        }
            #endif
            }
            .background(KanataTheme.background.opacity(0.96))
            #if os(tvOS)
            .onExitCommand(perform: closePanel)
            .onAppear(perform: focusInitialSubtitleEntry)
            #endif
    }
    }

    /// 对没有语言标记的系统音轨提供中文名称。
    private func audioTitle(_ title: String?) -> String {
        guard let title else { return "自动" }
        return title.lowercased() == "unknown language" ? "未标注语言" : title
    }

    /// 字幕按钮打开设置时把电视焦点送到字幕中心，系统随焦点滚动至对应分区。
    private func focusInitialSubtitleEntry() {
        Task { @MainActor in
            await Task.yield()
            if startsAtSubtitles {
                subtitleEntryFocused = true
            } else {
                routeEntryFocused = true
            }
        }
    }

    /// 根据当前承载方式关闭系统 Sheet 或 tvOS 右侧抽屉。
    private func closePanel() {
        if let onDismissPanel {
            onDismissPanel()
        } else {
            dismiss()
        }
    }

    /// 返回字幕中心入口的动态状态摘要。
    private var subtitleCenterDetail: String {
        if isFetchingExternalSubtitles { return "正在扫描媒体目录…" }
        if let externalSubtitleName { return "正在使用 · \(externalSubtitleName)" }
        if externalSubtitleResources.isEmpty { return "搜索网络或扫描媒体同目录字幕" }
        return "同目录发现 \(externalSubtitleResources.count) 个候选"
    }

    /// 把跳过位置秒数格式化为播放器时间标签。
    /// - Parameter seconds: 片头或片尾位置秒数。
    /// - Returns: mm:ss 或 h:mm:ss 文本。
    private func segmentTimeLabel(_ seconds: Double) -> String {
        let total = max(Int(seconds), 0)
        let hours = total / 3_600
        let minutes = (total % 3_600) / 60
        let remaining = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, remaining)
            : String(format: "%02d:%02d", minutes, remaining)
    }

    /// 把播放倍率格式化为设置页右侧的稳定文案。
    /// - Parameter rate: 当前播放倍率。
    /// - Returns: 1 倍显示“正常”，其他倍率显示数字与乘号。
    private func playbackRateLabel(_ rate: Double) -> String {
        abs(rate - 1) < 0.001 ? "正常" : "\(rate.formatted())×"
    }
}
