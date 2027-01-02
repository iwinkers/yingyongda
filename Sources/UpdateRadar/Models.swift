import Foundation

/// 本机已安装的一个应用
struct InstalledApp: Identifiable, Hashable {
    let id: String
    let name: String
    let bundleId: String
    let version: String
    let build: String
    let path: URL
    let feedURL: String?
    /// 本地包最近一次改动（安装 / 更新）时间，取不到为 nil
    let modifiedDate: Date?

    static func makeID(bundleId: String, path: URL) -> String {
        bundleId.isEmpty ? path.path : "\(bundleId)|\(path.path)"
    }
}

/// 更新来源
enum UpdateChannel: String, Codable, CaseIterable {
    case appStore = "App Store"
    case homebrew = "Homebrew"
    case sparkle = "官网直更"
    case github = "GitHub"
    case manual = "需手动"

    var badgeColorHex: String {
        switch self {
        case .appStore: return "0A84FF"
        case .homebrew: return "F5A524"
        case .sparkle: return "30D158"
        case .github: return "8E8E93"
        case .manual: return "8E8E93"
        }
    }
}

/// 一条可更新记录
struct AppUpdate: Identifiable, Hashable {
    var id: String { app.id }
    let app: InstalledApp
    let latestVersion: String
    let channel: UpdateChannel
    /// App Store 的数字 ID
    let storeID: String?
    /// Homebrew cask token
    let caskToken: String?
    /// Sparkle 下载直链（dmg / zip）
    let downloadURL: String?
    /// 官网 / 商店页
    let pageURL: String?
    let canAutoInstall: Bool
    let note: String?
    /// 版本更新说明（App Store releaseNotes / Sparkle 更新描述），没有则为 nil
    var releaseNotes: String? = nil
    /// Homebrew cask 提供的安装包校验值
    var sha256: String? = nil
    /// GitHub Release 附件自带的字节数（缓存时单独保留，避免重启后回落到二次探测值）
    var assetSize: Int64? = nil
    /// 更新包字节数（App Store 查询 / HEAD 探测得到，用于列表展示）
    var packageSize: Int64? = nil
    /// 这一版的发布日期（各渠道能给就给，取不到不显示）
    var releasedAt: Date? = nil

    /// 展示用的包大小：GitHub 附件优先，其次探测值
    var displayBytes: Int64? {
        if let assetSize, assetSize > 0 { return assetSize }
        if let packageSize, packageSize > 0 { return packageSize }
        return nil
    }

    static func == (lhs: AppUpdate, rhs: AppUpdate) -> Bool {
        lhs.app.id == rhs.app.id &&
        lhs.latestVersion == rhs.latestVersion &&
        lhs.channel == rhs.channel
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(app.id)
        hasher.combine(latestVersion)
    }
}

/// 检测阶段
enum CheckPhase: Equatable {
    case idle
    case scanning
    case checking(done: Int, total: Int)
    case finished

    var isRunning: Bool {
        switch self {
        case .idle, .finished: return false
        case .scanning, .checking: return true
        }
    }
}

/// 安装状态
struct InstallState: Identifiable, Equatable {
    let id: String
    var phase: String
    var fraction: Double?
    var finished: Bool = false
    var failed: Bool = false
    var message: String = ""
}

// MARK: - 扫描结果缓存（让重启后先显示上次的结果）

struct CachedApp: Codable {
    let id: String
    let name: String
    let bundleId: String
    let version: String
    let build: String
    let path: String
    let feedURL: String?
    let modifiedDate: Date?

    init(_ app: InstalledApp) {
        self.id = app.id
        self.name = app.name
        self.bundleId = app.bundleId
        self.version = app.version
        self.build = app.build
        self.path = app.path.path
        self.feedURL = app.feedURL
        self.modifiedDate = app.modifiedDate
    }

    var app: InstalledApp {
        InstalledApp(
            id: id, name: name, bundleId: bundleId,
            version: version, build: build,
            path: URL(fileURLWithPath: path), feedURL: feedURL,
            modifiedDate: modifiedDate
        )
    }
}

struct CachedUpdate: Codable {
    let app: CachedApp
    let latestVersion: String
    let channel: String
    let storeID: String?
    let caskToken: String?
    let downloadURL: String?
    let pageURL: String?
    let canAutoInstall: Bool
    let note: String?
    let releaseNotes: String?
    let sha256: String?
    /// GitHub 附件自带体积
    let assetSize: Int64?
    /// 探测得到的安装包体积，重启后仍能显示
    let packageSize: Int64?
    /// 该版本的发布日期
    let releasedAt: Date?

    init(_ update: AppUpdate) {
        self.app = CachedApp(update.app)
        self.latestVersion = update.latestVersion
        self.channel = update.channel.rawValue
        self.storeID = update.storeID
        self.caskToken = update.caskToken
        self.downloadURL = update.downloadURL
        self.pageURL = update.pageURL
        self.canAutoInstall = update.canAutoInstall
        self.note = update.note
        self.releaseNotes = update.releaseNotes
        self.sha256 = update.sha256
        self.assetSize = update.assetSize
        self.packageSize = update.packageSize
        self.releasedAt = update.releasedAt
    }

    var update: AppUpdate? {
        guard let ch = UpdateChannel(rawValue: channel) else { return nil }
        return AppUpdate(
            app: app.app,
            latestVersion: latestVersion,
            channel: ch,
            storeID: storeID,
            caskToken: caskToken,
            downloadURL: downloadURL,
            pageURL: pageURL,
            canAutoInstall: canAutoInstall,
            note: note,
            releaseNotes: releaseNotes,
            sha256: sha256,
            assetSize: assetSize,
            packageSize: packageSize,
            releasedAt: releasedAt
        )
    }
}

struct CachedScan: Codable {
    let savedAt: Date
    let lastCheck: Date?
    let apps: [CachedApp]
    let updates: [CachedUpdate]
    /// app.id → 开发者名字（空串表示查过但没有）
    let developers: [String: String]?
    /// app.id → 上游当前版本发布时间
    let releaseDates: [String: Date]?
}
