import Foundation

// MARK: - 通用 HTTP

enum HTTP {
    static func data(from url: URL, timeout: TimeInterval = 20) async throws -> Data {
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        req.setValue("UpdateRadar/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode >= 400 {
            throw URLError(.badServerResponse)
        }
        return data
    }
}

// MARK: - 子进程

enum Shell {
    /// 子进程默认超时：brew / mas / codesign 等一旦挂起，不能把整轮检测永久卡住
    static let defaultTimeout: TimeInterval = 25

    @discardableResult
    static func run(
        _ executable: String,
        _ args: [String],
        env: [String: String]? = nil,
        onLine: ((String) -> Void)? = nil,
        timeout: TimeInterval = defaultTimeout
    ) async -> (code: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        if let env {
            var e = ProcessInfo.processInfo.environment
            e.merge(env) { _, new in new }
            process.environment = e
        }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let lock = NSLock()
        var buffer = Data()
        var resumed = false

        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<(code: Int32, output: String), Never>) in
                pipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    guard !chunk.isEmpty else { return }
                    lock.lock(); buffer.append(chunk); lock.unlock()
                    if let text = String(data: chunk, encoding: .utf8), let onLine {
                        for line in text.split(separator: "\n") where !line.isEmpty {
                            onLine(String(line))
                        }
                    }
                }

                process.terminationHandler = { proc in
                    pipe.fileHandleForReading.readabilityHandler = nil
                    lock.lock()
                    let already = resumed
                    resumed = true
                    let existing = buffer
                    lock.unlock()
                    if already { return }
                    let tail = pipe.fileHandleForReading.readDataToEndOfFile()
                    var all = existing
                    all.append(tail)
                    let out = String(data: all, encoding: .utf8) ?? ""
                    cont.resume(returning: (proc.terminationStatus, out))
                }

                do {
                    try process.run()
                } catch {
                    lock.lock(); resumed = true; lock.unlock()
                    cont.resume(returning: (-1, error.localizedDescription))
                    return
                }

                // 超时兜底：到点还没退出就掐掉，terminationHandler 会正常回收并 resume
                if timeout > 0 {
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                        if process.isRunning { process.terminate() }
                    }
                }
            }
        } onCancel: {
            // 任务被取消时同样杀掉子进程，避免后台残留
            if process.isRunning { process.terminate() }
        }
    }
}

// MARK: - Mac App Store

struct StoreLookup {
    let version: String
    let trackId: String
    let pageURL: String?
    let releaseNotes: String?
    /// 商店包里记录的安装包字节数
    let fileSize: Int64?
    /// 商店里登记的开发者（个人或公司名）
    let artistName: String?
    /// 该版本在商店的上架时间
    let releaseDate: Date?
}

enum AppStoreChecker {
    static func lookup(bundleId: String) async -> StoreLookup? {
        guard !bundleId.isEmpty,
              let encoded = bundleId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
        else { return nil }

        // 地区跟随「切换商店」里的选择（所选地区优先，cn / us 兜底）
        for country in StoreRegion.lookupOrder {
            guard let url = URL(string: "https://itunes.apple.com/lookup?bundleId=\(encoded)&country=\(country)") else { continue }
            guard let data = try? await HTTP.data(from: url),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let count = json["resultCount"] as? Int, count > 0,
                  let results = json["results"] as? [[String: Any]],
                  let first = results.first
            else { continue }

            let version = (first["version"] as? String) ?? ""
            guard !version.isEmpty else { continue }
            let trackId = (first["trackId"] as? Int).map(String.init) ?? ""
            let fileSize = (first["fileSizeBytes"] as? String).flatMap { Int64($0) }
                ?? (first["fileSizeBytes"] as? Int64)
                ?? (first["fileSizeBytes"] as? NSNumber).map { $0.int64Value }
            return StoreLookup(
                version: version,
                trackId: trackId,
                pageURL: first["trackViewUrl"] as? String,
                releaseNotes: first["releaseNotes"] as? String,
                fileSize: fileSize,
                artistName: first["artistName"] as? String,
                releaseDate: DateParse.iso(first["currentVersionReleaseDate"] as? String)
            )
        }
        return nil
    }

    /// 用 mas 升级（需要 App Store 已登录）
    static func upgradeWithMas(storeID: String, onLine: @escaping (String) -> Void) async -> (ok: Bool, output: String) {
        let masPath = "/opt/homebrew/bin/mas"
        guard FileManager.default.fileExists(atPath: masPath) else {
            return (false, "未安装 mas，无法自动更新 App Store 应用")
        }
        let result = await Shell.run(masPath, ["upgrade", storeID], onLine: onLine)
        return (result.code == 0, result.output)
    }
}

// MARK: - Homebrew

struct CaskInfo {
    let token: String
    let version: String
    let appNames: [String]
    let homepage: String?
    /// 通过 pkg 安装时，cask 里记录的 package id / bundle id
    let quitBundleIds: [String]
    /// 是否为 pkg 安装（安装时需要管理员密码，不适合无人值守自动安装）
    let isPkg: Bool
    /// 官方安装包直链（dmg / zip）
    let downloadURL: String?
    let sha256: String?
    /// cask 源文件在 homebrew-cask 仓库里的路径（用来查该版本的收录日期）
    let rubySourcePath: String?
}

enum HomebrewChecker {
    static let brewPath = "/opt/homebrew/bin/brew"

    static var isAvailable: Bool {
        FileManager.default.fileExists(atPath: brewPath)
    }

    /// 本机用 brew 装过的 cask
    static func installedCaskTokens() async -> Set<String> {
        guard isAvailable else { return [] }
        let r = await Shell.run(brewPath, ["list", "--cask"])
        guard r.code == 0 else { return [] }
        let tokens = r.output
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return Set(tokens)
    }

    static func fetchCask(token: String) async -> CaskInfo? {
        guard let url = URL(string: "https://formulae.brew.sh/api/cask/\(token).json") else { return nil }
        guard let data = try? await HTTP.data(from: url),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        if json["token"] == nil { return nil }

        let version = (json["version"] as? String) ?? ""
        guard !version.isEmpty else { return nil }

        var appNames: [String] = []
        var quitBundleIds: [String] = []
        var isPkg = false
        if let artifacts = json["artifacts"] as? [[String: Any]] {
            for art in artifacts {
                if let appValue = art["app"] {
                    appNames.append(contentsOf: names(from: appValue))
                }
                if art["pkg"] != nil { isPkg = true }
                if let uninstallList = art["uninstall"] as? [[String: Any]] {
                    for item in uninstallList {
                        if let quit = item["quit"] as? String {
                            quitBundleIds.append(quit)
                        }
                        if let pkgutil = item["pkgutil"] as? String {
                            quitBundleIds.append(pkgutil)
                        }
                    }
                }
            }
        }
        return CaskInfo(
            token: (json["token"] as? String) ?? token,
            version: version,
            appNames: appNames,
            homepage: json["homepage"] as? String,
            quitBundleIds: quitBundleIds,
            isPkg: isPkg,
            downloadURL: json["url"] as? String,
            sha256: json["sha256"] as? String,
            rubySourcePath: json["ruby_source_path"] as? String
        )
    }

    /// 该版本的发布日期：取 homebrew-cask 里这个 cask 文件最近一次提交的时间
    static func releaseDate(for cask: CaskInfo) async -> Date? {
        guard let path = cask.rubySourcePath, !path.isEmpty,
              let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let text = await GitHubChecker.fetchText(
                  "https://api.github.com/repos/Homebrew/homebrew-cask/commits?path=\(encoded)&per_page=1",
                  timeout: 15)
        else { return nil }
        return DateParse.iso(GitHubChecker.firstMatch(#""date"\s*:\s*"([^"]+)""#, in: text))
    }

    private static func names(from value: Any) -> [String] {
        var out: [String] = []
        if let s = value as? String { out.append(s) }
        if let arr = value as? [Any] {
            for item in arr {
                if let s = item as? String { out.append(s) }
                if let d = item as? [String: Any] {
                    for key in ["target", "app", "name"] {
                        if let s = d[key] as? String { out.append(s) }
                    }
                }
            }
        }
        return out
    }

    /// 中文名到 cask token 的固定映射（其余靠英文名推测）
    static let knownTokens: [String: String] = [
        "哔哩哔哩": "bilibili",
        "抖音": "douyin",
        "钉钉": "dingtalk",
        "微信": "wechat",
        "WeChat": "wechat",
        "网易邮箱大师": "mailmaster",
        "迅雷": "thunder",
        "CAD快速看图": "cadreader",
        "剪映专业版": "videofusion",
        "VideoFusion-macOS": "videofusion",
        "阿里云盘": "aliyundrive",
        "豆包": "doubao",
        "QQ": "qq",
        "腾讯QQ": "qq",
        "WPS Office": "wpsoffice",
        "WPS": "wpsoffice",
        "QQ音乐": "qqmusic",
        "网易云音乐": "netease-cloud-music",
        "腾讯会议": "tencent-meeting",
        "百度网盘": "baidunetdisk",
        "Chrome": "google-chrome",
        "Google Chrome": "google-chrome",
        "Firefox": "firefox",
        "Visual Studio Code": "visual-studio-code",
        "Docker": "docker",
        "zoom.us": "zoom",
        "Tailscale": "tailscale-app"
    ]

    static func guessTokens(for app: InstalledApp) -> [String] {
        let base = app.path.deletingPathExtension().lastPathComponent
        var guesses: [String] = []
        if let t = knownTokens[base] { guesses.append(t) }
        if let t = knownTokens[app.name] { guesses.append(t) }

        let normalized = base
            .lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .filter { ($0.isASCII && $0.isLetter) || $0.isNumber || $0 == "-" || $0 == "." || $0 == "+" }
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if !normalized.isEmpty {
            guesses.append(normalized)
            // 不少 cask 用「应用名-app」的命名（如 tailscale-app），补一次后缀尝试
            guesses.append(normalized + "-app")
        }

        if let last = app.bundleId.split(separator: ".").last {
            let s = String(last).lowercased()
            if !s.isEmpty { guesses.append(s) }
        }
        var seen = Set<String>()
        return guesses.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    static func matches(cask: CaskInfo, app: InstalledApp) -> Bool {
        // 1. 文件名 / 显示名一致
        let base = app.path.deletingPathExtension().lastPathComponent.lowercased()
        let display = app.name.lowercased()
        for raw in cask.appNames {
            let n = raw.lowercased()
            let bare = n.hasSuffix(".app") ? String(n.dropLast(4)) : n
            if bare == base || bare == display { return true }
        }
        // 2. pkg 型 cask 用包标识核对
        if !app.bundleId.isEmpty, cask.quitBundleIds.contains(app.bundleId) {
            return true
        }
        return false
    }

    /// 用 brew 覆盖安装指定 cask
    static func install(token: String, onLine: @escaping (String) -> Void) async -> (ok: Bool, output: String) {
        guard isAvailable else { return (false, "未找到 Homebrew") }
        let env = [
            "HOMEBREW_NO_AUTO_UPDATE": "1",
            "HOMEBREW_NO_INSTALL_CLEANUP": "1",
            "HOMEBREW_NO_ENV_HINTS": "1",
            "NONINTERACTIVE": "1"
        ]
        let r = await Shell.run(brewPath, ["install", "--cask", "--force", "--quiet", token], env: env, onLine: onLine)
        return (r.code == 0, r.output)
    }
}

// MARK: - Sparkle 应用内更新（appcast）

struct AppcastEntry {
    var shortVersion: String = ""
    var build: String = ""
    var downloadURL: String?
    /// 该版本的更新说明（appcast 的 description）
    var notes: String? = nil
    /// appcast 里的发布时间
    var pubDate: Date? = nil
    /// 应用主页（item 的 link，取不到时用 channel 的 link）
    var homepage: String? = nil
}

final class AppcastParser: NSObject, XMLParserDelegate {
    private(set) var entries: [AppcastEntry] = []
    /// feed 级 link（通常是应用官网），item 没写 link 时兜底
    private(set) var channelLink: String?
    private var current: AppcastEntry?
    private var text = ""
    private var inItem = false

    func parse(_ data: Data) -> [AppcastEntry] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.shouldProcessNamespaces = false
        parser.parse()
        return entries
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        text = ""
        let name = elementName.lowercased()
        if name == "item" {
            inItem = true
            current = AppcastEntry()
        }
        if inItem, name == "enclosure" {
            // Sparkle item 里常同时挂完整包和增量包（*.delta / sparkle:deltaFrom），
            // 增量包只是个补丁，直接下载会得到不可用的文件，必须跳过
            let isDelta = attributeDict.keys.contains { $0.lowercased().hasSuffix("deltafrom") }
                || (attributeDict["url"]?.lowercased().hasSuffix(".delta") ?? false)
            if !isDelta {
                for (key, value) in attributeDict {
                    let k = key.lowercased()
                    if k.hasSuffix("shortversionstring") {
                        current?.shortVersion = value
                    } else if k.hasSuffix("version") && !k.contains("minimum") && !k.contains("os") {
                        current?.build = value
                    } else if k == "url" {
                        current?.downloadURL = value
                    }
                }
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String,
                namespaceURI: String?, qualifiedName qName: String?) {
        let name = elementName.lowercased()
        if inItem {
            if name.hasSuffix("shortversionstring") {
                current?.shortVersion = text.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if name == "sparkle:version" || name == "version" {
                if (current?.build ?? "").isEmpty {
                    current?.build = text.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            } else if name == "description", (current?.notes ?? "").isEmpty {
                let t = plainText(fromHTML: text).trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { current?.notes = t }
            } else if name == "title" {
                let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if (current?.shortVersion ?? "").isEmpty, !t.isEmpty {
                    current?.shortVersion = t.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
                }
            } else if name == "pubdate" {
                current?.pubDate = DateParse.rfc822(text)
            } else if name == "link" {
                let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { current?.homepage = t }
            }
        } else if name == "link", channelLink == nil {
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.hasPrefix("http") { channelLink = t }
        }
        if name == "item" {
            if let c = current, !c.shortVersion.isEmpty {
                entries.append(c)
            }
            current = nil
            inItem = false
        }
    }
}

/// 版本号里带 beta / alpha / rc / dev 的视为测试版
func isPrerelease(_ version: String) -> Bool {
    let v = version.lowercased()
    return v.contains("beta") || v.contains("alpha") || v.contains("-rc") || v.contains("dev")
}

enum SparkleChecker {
    static func latest(from feedURL: String) async -> AppcastEntry? {
        // GitHub raw 在国内可能偶发失败，重试一次
        for attempt in 0..<2 {
            guard let url = URL(string: feedURL) else { return nil }
            if let data = try? await HTTP.data(from: url, timeout: 25) {
                let parser = AppcastParser()
                let entries = parser.parse(data)
                guard !entries.isEmpty else { return nil }
                // 不把测试版当正式更新：优先在稳定版里挑最新
                let stable = entries.filter { !isPrerelease($0.shortVersion) }
                let pool = stable.isEmpty ? entries : stable
                // max(by:) 的闭包语义是「a 排在 b 之前（a 比 b 旧）」，
                // compareVersions(local:remote:) 返回 .newer 才表示 b 比 a 新
                var best = pool.max { a, b in
                    compareVersions(local: a.shortVersion, remote: b.shortVersion) == .newer
                }
                if (best?.homepage ?? "").isEmpty {
                    best?.homepage = parser.channelLink
                }
                return best
            }
            if attempt == 0 {
                try? await Task.sleep(nanoseconds: 600_000_000)
            }
        }
        return nil
    }
}

/// 把 appcast 里的 HTML 更新说明转成纯文本
func plainText(fromHTML html: String) -> String {
    var s = html
    s = s.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: .regularExpression)
    s = s.replacingOccurrences(of: "</(p|li|div|h[1-6])>", with: "\n", options: .regularExpression)
    s = s.replacingOccurrences(of: "<li>", with: "• ", options: .regularExpression)
    s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
    let entities = ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&nbsp;": " "]
    for (k, v) in entities { s = s.replacingOccurrences(of: k, with: v) }
    // 去掉 Markdown 记号，Sparkle appcast 的 description 常混入 **加粗** 与 `反引号`
    s = s.replacingOccurrences(of: "\\*\\*|__|`", with: "", options: .regularExpression)
    s = s.replacingOccurrences(of: "(?m)^\\s*#{1,6}\\s*", with: "", options: .regularExpression)
    s = s.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
    return s
}

// MARK: - GitHub Releases（自研 App 的发布渠道）

struct GHRelease: Codable {
    let version: String
    let pageURL: String
    let notes: String?
    let assetURL: String?
    var assetSize: Int64? = nil
    /// Release 附件自带的 sha256（GitHub 的 asset.digest，2024 年起提供）
    var assetSHA256: String? = nil
    /// 该 Release 的发布时间
    var releasedAt: Date? = nil
}

/// 自研 App 只在 GitHub 发 Release，没有 App Store / Sparkle / Homebrew 记录，
/// 所以单独走一条通道：匿名读 /releases/latest，比对 tag 与本地版本。
enum GitHubChecker {

    /// bundle id → owner/repo。应用 Info.plist 里写了 GHUpdateRepo 时以 plist 为准
    static let repos: [String: String] = [
        "com.youngmister.shijing": "iwinkers/shijing",
        "com.youngmister.radio": "iwinkers/radio-mac",
        "com.iwinkers.siji": "iwinkers/siji-menubar",
        "com.iwinkers.launchpad": "iwinkers/launchpad",
        // 应用搭自己：在列表里也要能检查、能更新
        "com.iwinkers.updateradar": "iwinkers/yingyongda",
        "com.shaonian.powerbar": "iwinkers/powerbar",
        // 只发 pkg 的第三方开源项目，走 GitHub 直装，别去撞 App Store
        "io.nekohasekai.screensharing": "nekohasekai/open-screen-sharing"
    ]

    /// 成功结果缓存 15 分钟：匿名 API 每小时只有 60 次，反复扫描很容易打满
    private static let okTTL: TimeInterval = 900
    /// 失败（限流 / 断网）只压 2 分钟，免得新版本被压住太久
    private static let failTTL: TimeInterval = 120

    private static let cacheURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/UpdateRadar/github-cache.json")

    private struct Entry: Codable {
        var at: TimeInterval
        var release: GHRelease?
    }

    private static var memory: [String: Entry]?
    private static let lock = NSLock()

    static func repo(for app: InstalledApp) -> String? {
        if let custom = plistRepo(app.path), !custom.isEmpty { return custom }
        return repos[app.bundleId]
    }

    /// 应用自己声明的仓库，便于以后新 App 零改动接入
    private static func plistRepo(_ appURL: URL) -> String? {
        let p = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: p),
              let dict = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
        else { return nil }
        return dict["GHUpdateRepo"] as? String
    }

    static func latest(repo: String) async -> GHRelease? {
        if let hit = cached(repo) { return hit }
        let release = await fetch(repo: repo)
        remember(repo, release)
        return release
    }

    // MARK: 缓存

    private static func cached(_ repo: String) -> GHRelease? {
        lock.lock()
        if memory == nil { memory = loadDisk() }
        let entry = memory?[repo]
        lock.unlock()
        guard let entry else { return nil }
        let age = Date().timeIntervalSince1970 - entry.at
        let ttl = entry.release == nil ? failTTL : okTTL
        guard age >= 0, age < ttl else { return nil }
        return entry.release
    }

    private static func remember(_ repo: String, _ release: GHRelease?) {
        lock.lock()
        if memory == nil { memory = loadDisk() }
        memory?[repo] = Entry(at: Date().timeIntervalSince1970, release: release)
        let snapshot = memory ?? [:]
        lock.unlock()

        let fm = FileManager.default
        if !fm.fileExists(atPath: cacheURL.deletingLastPathComponent().path) {
            try? fm.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        if let data = try? JSONEncoder().encode(snapshot) {
            try? data.write(to: cacheURL)
        }
    }

    private static func loadDisk() -> [String: Entry] {
        guard let data = try? Data(contentsOf: cacheURL),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data)
        else { return [:] }
        return decoded
    }

    // MARK: 网络

    private static func fetch(repo: String) async -> GHRelease? {
        // 匿名 API 每小时只有 60 次，打满后一律退到网页解析，避免又退回「已是最新」
        if let api = await fetchViaAPI(repo: repo) { return api }
        return await htmlRelease(repo: repo)
    }

    private static func fetchViaAPI(repo: String) async -> GHRelease? {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue("UpdateRadar/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

        guard let (data, resp) = try? await URLSession.shared.data(for: req) else { return nil }
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }

        // 草稿 / 预发布不会出现在 latest，这里再挡一次
        if (json["draft"] as? Bool) == true { return nil }
        if (json["prerelease"] as? Bool) == true { return nil }

        let tag = (json["tag_name"] as? String) ?? ""
        guard isVersionTag(tag) else { return nil }
        let version = tag
            .trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !version.isEmpty else { return nil }

        var pick: String?
        var pickSize: Int64?
        var pickSHA: String?
        if let assets = json["assets"] as? [[String: Any]] {
            let usable = assets.compactMap { a -> (String, String, Int64?, String?)? in
                guard let n = (a["name"] as? String)?.lowercased(),
                      let u = a["browser_download_url"] as? String else { return nil }
                // digest 形如 "sha256:abcdef…"，只认 sha256
                var sha: String?
                if let d = a["digest"] as? String, d.hasPrefix("sha256:") {
                    sha = String(d.dropFirst("sha256:".count)).lowercased()
                }
                return (n, u, (a["size"] as? NSNumber)?.int64Value, sha)
            }
            // 只挑 macOS 能装的包：dmg > pkg > zip，排除 dSYM、Windows、APK 之类
            let chosen = bestAsset(usable)
            pick = chosen?.url
            pickSize = chosen?.size
            pickSHA = chosen?.sha256
        }

        let body = ((json["body"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let notes = body.isEmpty ? nil : markdownPlainText(body)
        let page = (json["html_url"] as? String) ?? "https://github.com/\(repo)/releases"

        let published = DateParse.iso(json["published_at"] as? String)
        return GHRelease(version: version, pageURL: page, notes: notes,
                         assetURL: pick, assetSize: pickSize, assetSHA256: pickSHA,
                         releasedAt: published)
    }

    // MARK: 网页兜底（无 API 限流）

    /// 只认数字版本标签：滚动发布（nightly / latest / continuous）不能拿来比版本
    static func isVersionTag(_ tag: String) -> Bool {
        let core = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
        guard let first = core.first, first.isNumber else { return false }
        let allowed = CharacterSet(charactersIn: "0123456789.")
        return core.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    /// 给 Release 附件打分，只为 macOS 能装的包加权，其他平台/调试产物直接排除
    static func assetScore(_ name: String) -> Int? {
        let n = name.lowercased()
        let banned = [
            "dsym", "pdb", ".ipa", ".apk", ".exe", ".msi", ".deb", ".rpm",
            "setup", "portable", "windows", "android", "altstore", ".json",
            ".png", ".svg", ".sha256", ".txt", ".sig"
        ]
        if banned.contains(where: { n.contains($0) }) { return nil }
        if n.hasSuffix(".dmg") { return 100 }
        if n.hasSuffix(".pkg") { return 90 }
        if n.hasSuffix(".zip") { return 60 }
        if n.hasSuffix(".tar.xz") || n.hasSuffix(".tar.gz") || n.hasSuffix(".tgz") { return 30 }
        return nil
    }

    /// 从附件列表里挑 macOS 最优包
    static func bestAsset(_ assets: [(name: String, url: String, size: Int64?, sha256: String?)])
        -> (url: String, size: Int64?, sha256: String?)? {
        assets
            .compactMap { item -> (Int, String, Int64?, String?)? in
                guard let score = assetScore(item.name) else { return nil }
                return (score, item.url, item.size, item.sha256)
            }
            .max { $0.0 < $1.0 }
            .map { ($0.1, $0.2, $0.3) }
    }

    /// 公共镜像：直连 github.com 不通时（国内常见），把原地址整段拼在镜像前缀后面
    static let mirrorPrefixes = [
        "https://gh-proxy.com/",
        "https://ghproxy.net/"
    ]

    /// 先直连、再逐个镜像，取第一份 200 的文本
    static func fetchText(_ urlString: String, timeout: TimeInterval = 20) async -> String? {
        var candidates = [urlString]
        candidates.append(contentsOf: mirrorPrefixes.map { $0 + urlString })
        for candidate in candidates {
            guard let u = URL(string: candidate) else { continue }
            var req = URLRequest(url: u)
            req.timeoutInterval = timeout
            req.setValue("UpdateRadar/1.0 (macOS)", forHTTPHeaderField: "User-Agent")
            guard let (data, resp) = try? await URLSession.shared.data(for: req) else { continue }
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else { continue }
            guard let text = String(data: data, encoding: .utf8), !text.isEmpty else { continue }
            return text
        }
        return nil
    }

    /// 完全走 html：releases.atom 拿 tag，expanded_assets 拿附件，不消耗 API 额度
    static func htmlRelease(repo: String, preferZip: Bool = false) async -> GHRelease? {
        guard let xml = await fetchText("https://github.com/\(repo)/releases.atom") else { return nil }

        // atom 里可能夹着 nightly / latest 这类滚动发布，逐条挑第一个正常版本号
        let entries = allMatches(##"<entry>([\s\S]*?)</entry>"##, in: xml)
        var picked: (entry: String, tag: String, version: String)?
        for entry in entries {
            guard let tag = firstMatch(##"releases/tag/([^"#]+)"##, in: entry),
                  isVersionTag(tag) else { continue }
            let version = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !version.isEmpty else { continue }
            picked = (entry, tag, version)
            break
        }
        guard let picked else { return nil }
        let entry = picked.entry
        let tag = picked.tag
        let version = picked.version

        // 附件：GitHub 会在 expanded_assets 里给出下载直链
        var assetURL: String?
        if let html = await fetchText("https://github.com/\(repo)/releases/expanded_assets/\(tag)") {
            let links = allMatches(##"href="(/[^"]*/releases/download/[^"]+)""##, in: html)
            let assets = links.map { link -> (name: String, url: String, size: Int64?) in
                (String(link.split(separator: "/").last ?? ""), "https://github.com" + link, nil)
            }
            if let pick = bestAsset(assets.map { ($0.name, $0.url, $0.size, nil) }) { assetURL = pick.url }
        }

        var notes: String?
        if let raw = firstMatch(#"<content type="html"[^>]*>([\s\S]*?)</content>"#, in: entry) {
            let unescaped = raw
                .replacingOccurrences(of: "&lt;", with: "<")
                .replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&quot;", with: "\"")
                .replacingOccurrences(of: "&#39;", with: "'")
                .replacingOccurrences(of: "&amp;", with: "&")
            let text = markdownPlainText(plainText(fromHTML: unescaped))
            if !text.isEmpty { notes = String(text.prefix(1500)) }
        }

        return GHRelease(
            version: version,
            pageURL: "https://github.com/\(repo)/releases/tag/\(tag)",
            notes: notes,
            assetURL: assetURL,
            releasedAt: DateParse.iso(firstMatch(#"<updated>([^<]+)</updated>"#, in: entry))
        )
    }

    static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        if m.numberOfRanges > 1, m.range(at: 1).location != NSNotFound {
            return ns.substring(with: m.range(at: 1))
        }
        return ns.substring(with: m.range)
    }

    static func allMatches(_ pattern: String, in text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m in
            m.numberOfRanges > 1 ? ns.substring(with: m.range(at: 1)) : ns.substring(with: m.range)
        }
    }

    /// Release 说明是 Markdown，转成详情页能看的纯文本
    static func markdownPlainText(_ md: String) -> String {
        var s = md
        s = s.replacingOccurrences(of: "\r\n", with: "\n")
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\*\\*|__|`", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?m)^\\s*#{1,6}\\s*", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?m)^\\s*[-*]\\s+", with: "• ", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\[([^\\]]+)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: "\n{3,}", with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}


/// 各渠道给的日期字符串格式不一样，统一解析成 Date
enum DateParse {
    private static let isoFull: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let rfcFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return f
    }()

    private static let rfcFormatterNoDayName: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "dd MMM yyyy HH:mm:ss Z"
        return f
    }()

    static func iso(_ text: String?) -> Date? {
        guard let text, !text.isEmpty else { return nil }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return isoFull.date(from: t) ?? isoFractional.date(from: t)
    }

    static func rfc822(_ text: String?) -> Date? {
        guard let text else { return nil }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        return rfcFormatter.date(from: t) ?? rfcFormatterNoDayName.date(from: t)
    }
}
