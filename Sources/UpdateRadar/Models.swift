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

    static func makeID(bundleId: String, path: URL) -> String {
        bundleId.isEmpty ? path.path : "\(bundleId)|\(path.path)"
    }
}

/// 更新来源
enum UpdateChannel: String, Codable, CaseIterable {
    case appStore = "App Store"
    case homebrew = "Homebrew"
    case sparkle = "官网直更"
    case manual = "需手动"

    var badgeColorHex: String {
        switch self {
        case .appStore: return "0A84FF"
        case .homebrew: return "F5A524"
        case .sparkle: return "30D158"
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
