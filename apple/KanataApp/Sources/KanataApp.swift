import SwiftUI

@main
struct KanataApp: App {
    @Environment(\.scenePhase) private var phase
    @State private var privacy = PrivacyController()
    @State private var cloudSync = CloudSyncStore.shared
    @State private var sponsorshipStore = SponsorshipStore.shared

    /// 注册用户导入字体，保证直接进入播放器时也能恢复上次字体。
    init() {
        DanmakuFontRegistry.registerStoredFonts()
    }

    var body: some Scene {
        WindowGroup {
            let space = privacy.space
            let settings = space.settings
            LibraryView(space: space)
                .environment(space)
                .environment(privacy)
                .environment(settings)
                .environment(cloudSync)
                .environment(sponsorshipStore)
                .preferredColorScheme(settings.appearance.colorScheme)
                .tint(settings.accentTheme.accent)
                .id(ObjectIdentifier(space))
                .onChange(of: phase) { _, phase in privacy.updatePhase(phase) }
                .task {
                    guard !space.isPrivate else { return }
                    cloudSync.configure(settings: settings)
                    if settings.shouldShowFreeAppNotice { settings.markFreeAppNoticeShown() }
                }
        }
    }
}
