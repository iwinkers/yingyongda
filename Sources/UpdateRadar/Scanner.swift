import Foundation

/// 扫描本机已安装的应用
enum AppScanner {

    static let searchPaths: [String] = [
        "/Applications",
        NSHomeDirectory() + "/Applications"
    ]

    static func scan() -> [InstalledApp] {
        AppKind.resetCache()   // 装完新版本后架构可能变了，每轮重读
        var found: [InstalledApp] = []
        var seenPaths = Set<String>()

        for root in searchPaths {
            let rootURL = URL(fileURLWithPath: root)
            let candidates = collectAppURLs(in: rootURL, depth: 0)
            for url in candidates {
                guard !seenPaths.contains(url.path) else { continue }
                seenPaths.insert(url.path)
                if let app = readApp(at: url) { found.append(app) }
            }
        }

        found.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return found
    }

    /// 递归两层，覆盖 /Applications 里带子目录的情况
    private static func collectAppURLs(in dir: URL, depth: Int) -> [URL] {
        guard depth <= 2 else { return [] }
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        var result: [URL] = []
        for item in items {
            let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            guard isDir else { continue }
            if item.pathExtension.lowercased() == "app" {
                result.append(item)
            } else {
                result.append(contentsOf: collectAppURLs(in: item, depth: depth + 1))
            }
        }
        return result
    }

    /// Info.plist 位置：普通 App 在 Contents 里；iOS App（Mac 上的 iPad 应用）为 X.app/Wrapper/xxx.app/Info.plist
    static func plistURL(for url: URL) -> URL? {
        let direct = url.appendingPathComponent("Contents/Info.plist")
        if fm.fileExists(atPath: direct.path) { return direct }
        let wrapper = url.appendingPathComponent("Wrapper")
        if let kids = try? fm.contentsOfDirectory(atPath: wrapper.path) {
            for k in kids.sorted() where k.hasSuffix(".app") {
                let p = wrapper.appendingPathComponent(k).appendingPathComponent("Info.plist")
                if fm.fileExists(atPath: p.path) { return p }
            }
        }
        // 少数 iOS 包直接放顶层
        let top = url.appendingPathComponent("Info.plist")
        return fm.fileExists(atPath: top.path) ? top : nil
    }

    /// iOS App（Wrapper 结构）由 App Store 分发，不参与桌面渠道的更新检查
    static func isIOSWrapper(_ url: URL) -> Bool {
        fm.fileExists(atPath: url.appendingPathComponent("Wrapper").path)
    }

    private static let fm = FileManager.default

    private static func readApp(at url: URL) -> InstalledApp? {
        guard let infoURL = plistURL(for: url),
              let data = try? Data(contentsOf: infoURL),
              let dict = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
        else { return nil }

        let bundleId = (dict["CFBundleIdentifier"] as? String) ?? ""
        // 系统自带应用走系统更新，跳过（Xcode 例外，它通过 App Store 更新）
        if bundleId.hasPrefix("com.apple.") && bundleId != "com.apple.dt.Xcode" {
            return nil
        }
        // 「应用搭」自己也算一个可更新的应用（走 GitHub 发布，由 SelfUpdate 延迟替换自身）

        let name = (dict["CFBundleDisplayName"] as? String)
            ?? (dict["CFBundleName"] as? String)
            ?? url.deletingPathExtension().lastPathComponent

        let version = (dict["CFBundleShortVersionString"] as? String)
            .flatMap { $0.isEmpty ? nil : $0 }
            ?? (dict["CFBundleVersion"] as? String)
            ?? ""

        // 不在主 Info.plist 的，也看看 Info.plist 顶部键与 Sparkle 源
        let feed = readFeedURL(in: dict)

        return InstalledApp(
            id: InstalledApp.makeID(bundleId: bundleId, path: url),
            name: name,
            bundleId: bundleId,
            version: version,
            build: (dict["CFBundleVersion"] as? String) ?? "",
            path: url,
            feedURL: feed,
            modifiedDate: modifiedDate(url)
        )
    }

    /// 打包时打成 1980 年时间戳没有参考价值，早于 2001 年就当取不到
    private static func modifiedDate(_ url: URL) -> Date? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        guard let date = attrs?[.modificationDate] as? Date else { return nil }
        guard date > Date(timeIntervalSince1970: 978_307_200) else { return nil }
        return date
    }

    private static func readFeedURL(in dict: [String: Any]) -> String? {
        if let s = dict["SUFeedURL"] as? String, !s.isEmpty { return s }
        // 部分应用把 Sparkle 配置写在嵌套 plist 里
        if let s = dict["SUFeedURL"] as? String { return s }
        return nil
    }
}
