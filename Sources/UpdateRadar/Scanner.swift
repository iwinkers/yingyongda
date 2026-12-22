import Foundation

/// 扫描本机已安装的应用
enum AppScanner {

    static let searchPaths: [String] = [
        "/Applications",
        NSHomeDirectory() + "/Applications"
    ]

    static func scan() -> [InstalledApp] {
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

    private static func readApp(at url: URL) -> InstalledApp? {
        let plistURL = url.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let dict = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
        else { return nil }

        let bundleId = (dict["CFBundleIdentifier"] as? String) ?? ""
        // 系统自带应用走系统更新，跳过（Xcode 例外，它通过 App Store 更新）
        if bundleId.hasPrefix("com.apple.") && bundleId != "com.apple.dt.Xcode" {
            return nil
        }
        if bundleId == "com.iwinkers.updateradar" { return nil }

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
            feedURL: feed
        )
    }

    private static func readFeedURL(in dict: [String: Any]) -> String? {
        if let s = dict["SUFeedURL"] as? String, !s.isEmpty { return s }
        // 部分应用把 Sparkle 配置写在嵌套 plist 里
        if let s = dict["SUFeedURL"] as? String { return s }
        return nil
    }
}
