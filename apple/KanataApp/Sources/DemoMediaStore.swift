import Foundation

/// 管理所有用户都可离线体验、删除和恢复的原创演示视频。
enum DemoMediaStore {
    private static let installedKey = "library.demo-media-installed.v1"
    private static let resourceVersionKey = "library.demo-media-resource-version"
    private static let resourceVersion = 2
    private static let fileName = "山海之间 · Kanata 演示.mp4"

    /// 返回演示副本的位置；tvOS 仅允许将可恢复的资源写入缓存目录。
    private static func videoURL() throws -> URL {
        #if os(tvOS)
        let directory: FileManager.SearchPathDirectory = .cachesDirectory
        #else
        let directory: FileManager.SearchPathDirectory = .applicationSupportDirectory
        #endif
        return try FileManager.default.url(
            for: directory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: false
        ).appendingPathComponent("DemoMedia", isDirectory: true)
            .appendingPathComponent(fileName)
    }

    /// 安装或升级有声演示并修复系统清理的缓存；用户主动删除后只响应明确恢复。
    static func install(into items: [LibraryItem], restoring: Bool = false) throws -> [LibraryItem] {
        let existingIndex = items.firstIndex(where: contains)
        guard restoring || existingIndex != nil || !UserDefaults.standard.bool(forKey: installedKey) else { return items }
        guard let bundledURL = Bundle.main.url(forResource: "kanata-demo", withExtension: "mp4") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let destination = try videoURL()
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if !FileManager.default.fileExists(atPath: destination.path)
            || UserDefaults.standard.integer(forKey: resourceVersionKey) != resourceVersion {
            try Data(contentsOf: bundledURL).write(to: destination, options: .atomic)
        }
        try installSubtitles(beside: destination)
        guard var item = LibraryItem(url: destination) else { throw CocoaError(.fileReadUnknown) }
        item.title = "山海之间 · Kanata 演示"
        var updated = items
        if let existingIndex {
            updated[existingIndex] = item
        } else {
            updated.append(item)
        }
        LibraryStore(storage: .standard).save(updated)
        UserDefaults.standard.set(true, forKey: installedKey)
        UserDefaults.standard.set(resourceVersion, forKey: resourceVersionKey)
        return updated
    }

    /// 识别由应用创建的演示副本，普通用户媒体不会被删除。
    static func contains(_ item: LibraryItem) -> Bool {
        if let resolvedURL = item.resolveURL(), contains(videoURL: resolvedURL) { return true }
        // 缓存清理后书签可能无法解析，保留的受控路径仍能识别演示索引。
        guard item.id.hasPrefix("local:"), let url = URL(string: String(item.id.dropFirst(6))) else { return false }
        return isDemoPath(url)
    }

    /// 按受控文件路径识别演示视频；其他视频即使同名也不使用演示数据。
    static func contains(videoURL url: URL) -> Bool {
        isDemoPath(url)
    }

    /// 仅识别应用沙盒内的专用演示目录，同时兼容旧版本存储位置和沙盒迁移。
    private static func isDemoPath(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let path = url.standardizedFileURL.path
        let home = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.path
        let suffixes = ["/Library/Caches/DemoMedia/\(fileName)", "/Library/Application Support/DemoMedia/\(fileName)"]
        if suffixes.contains(where: { path == home + $0 }) { return true }
        // LibraryItem.id 保存旧容器的绝对路径；只接受系统应用容器中的历史演示路径。
        return path.contains("/Containers/Data/Application/") && suffixes.contains(where: path.hasSuffix)
    }

    /// 安装原创中英文字幕供真实字幕发现流程读取；资源缺失或写入失败时抛错。
    private static func installSubtitles(beside url: URL) throws {
        for language in ["zh", "en"] {
            guard let source = Bundle.main.url(forResource: "kanata-demo.\(language)", withExtension: "srt") else {
                throw CocoaError(.fileNoSuchFile)
            }
            let destination = url.deletingPathExtension().appendingPathExtension("\(language).srt")
            if !FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.copyItem(at: source, to: destination)
            }
        }
    }

    /// 删除演示副本并保留首次安装标记，确保重启或升级后不会自动恢复。
    static func remove(_ item: LibraryItem) throws {
        guard contains(item) else { return }
        let destination = try videoURL()
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        for language in ["zh", "en"] {
            let subtitle = destination.deletingPathExtension().appendingPathExtension("\(language).srt")
            if FileManager.default.fileExists(atPath: subtitle.path) {
                try FileManager.default.removeItem(at: subtitle)
            }
        }
        UserDefaults.standard.set(true, forKey: installedKey)
    }
}
