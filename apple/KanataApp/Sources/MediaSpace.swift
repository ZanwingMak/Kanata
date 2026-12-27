import Foundation
import KanataCore
import Observation

/// 每次解锁创建独立实例，云同步始终只引用普通空间。
@MainActor
@Observable
final class MediaSpace {
    static let normal = MediaSpace(storage: .standard)
    let storage: MediaStorage
    let settings: AppSettings
    let profiles: MediaSourceProfileStore
    let library: LibraryStore
    let favorites: LibraryFavoriteStore
    let progress: PlaybackProgressStore
    let segments: PlaybackSkipSegmentStore
    let layouts: CollectionLayoutStore
    let offsets: OffsetStore
    let bindings: DanmakuBindingStore
    let localDanmaku: LocalDanmakuStore
    let cache: DanmakuCacheStore
    let session: URLSession
    var isPrivate: Bool { storage.isPrivate }
    var autoMatch: Bool { didSet { storage.set(autoMatch, forKey: "autoMatch") } }
    var autoSubtitles: Bool { didSet { storage.set(autoSubtitles, forKey: "autoSubtitles") } }
    var continuous: Bool { didSet { storage.set(continuous, forKey: "continuous") } }
    var saveHistory: Bool { didSet { storage.set(saveHistory, forKey: "saveHistory") } }
    var lockOnInactive: Bool { didSet { storage.set(lockOnInactive, forKey: "lockOnInactive") } }
    var historyRevision = 0
    weak var player: PlayerViewModel?
    private(set) var locked = false

    /// 绑定媒体索引、弹幕和播放器偏好，私密资源只使用临时网络会话。
    init(storage: MediaStorage) {
        self.storage = storage
        settings = AppSettings(defaults: storage)
        profiles = MediaSourceProfileStore(storage: storage)
        library = LibraryStore(storage: storage)
        favorites = LibraryFavoriteStore(storage: storage)
        progress = PlaybackProgressStore(storage: storage)
        segments = PlaybackSkipSegmentStore(storage: storage)
        layouts = CollectionLayoutStore(storage: storage)
        offsets = OffsetStore(storage: storage)
        bindings = DanmakuBindingStore(storage: storage)
        localDanmaku = storage.isPrivate ? LocalDanmakuStore(storage: storage) : .shared
        cache = storage.isPrivate ? DanmakuCacheStore(storage: storage) : .shared
        session = storage.isPrivate ? URLSession(configuration: .ephemeral) : .shared
        autoMatch = !storage.isPrivate || storage.value(forKey: "autoMatch") == true
        autoSubtitles = !storage.isPrivate || storage.value(forKey: "autoSubtitles") == true
        continuous = !storage.isPrivate || storage.value(forKey: "continuous") == true
        saveHistory = !storage.isPrivate || storage.value(forKey: "saveHistory") != false
        lockOnInactive = storage.isPrivate && storage.value(forKey: "lockOnInactive") != false
    }

    /// 判断导入的文件是否位于普通媒体库自动扫描的共享目录。
    func isSharedDocument(_ url: URL) -> Bool {
        let documents = URL.documentsDirectory.resolvingSymlinksInPath().path()
        return url.resolvingSymlinksInPath().path().hasPrefix(documents)
    }

    /// 锁定前保存最后进度并停止播放，避免异步打开完成后再次出声。
    func lock() {
        guard isPrivate else { return }
        locked = true
        player?.teardown()
        session.invalidateAndCancel()
    }
}
