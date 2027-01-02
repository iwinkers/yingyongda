import Foundation
import AppKit

/// 应用搭自身的版本信息（来自 GitHub Releases）
struct SelfReleaseInfo {
    let version: String
    let pageURL: String
    let zipURL: String?
    let notes: String?
}

/// 检查 / 安装「应用搭」自己的新版本
enum SelfUpdate {
    static let repo = "iwinkers/yingyongda"

    static var currentVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0"
    }

    enum CheckResult: Equatable {
        /// 有新版本
        case newer(version: String, hasPackage: Bool)
        case upToDate(String)
        /// 仓库还没有发布任何 Release
        case noRelease
        case failed(String)

        var message: String {
            switch self {
            case .newer(let v, let hasPackage):
                return hasPackage
                    ? "发现新版本 \(v)，可以自动更新。"
                    : "发现新版本 \(v)，但该版本未提供 zip 安装包，请到发布页手动下载。"
            case .upToDate(let v):
                return "已是最新版本（\(v)）。"
            case .noRelease:
                return "GitHub 上还没有发布版本，暂时无法检查应用搭自身的更新。"
            case .failed(let m):
                return "检查失败：\(m)"
            }
        }
    }

    /// 最近一次检查到的可更新版本，供菜单直接触发自动更新
    private(set) static var pendingRelease: SelfReleaseInfo?

    static func check() async -> CheckResult {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            return .failed("地址无效")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        req.setValue("应用搭/\(currentVersion) (macOS)", forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else { return .failed("没有收到响应") }
            if http.statusCode == 404 { return .noRelease }
            guard http.statusCode == 200 else {
                // 匿名 API 限流（403/429）时改走网页，别让自身更新直接失效
                return await fallbackViaHTML(status: http.statusCode)
            }
            guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                return .failed("返回内容格式异常")
            }

            let tag = (json["tag_name"] as? String) ?? ""
            let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            guard !version.isEmpty else { return .failed("未能解析版本号") }

            var zip: String?
            if let assets = json["assets"] as? [[String: Any]] {
                for a in assets {
                    if let name = a["name"] as? String, name.lowercased().hasSuffix(".zip"),
                       let link = a["browser_download_url"] as? String {
                        zip = link
                        break
                    }
                }
            }

            let info = SelfReleaseInfo(
                version: version,
                pageURL: (json["html_url"] as? String) ?? "https://github.com/\(repo)/releases",
                zipURL: zip,
                notes: json["body"] as? String
            )

            if compareVersions(local: currentVersion, remote: version) == .newer {
                pendingRelease = info
                return .newer(version: version, hasPackage: zip != nil)
            }
            pendingRelease = nil
            return .upToDate(currentVersion)
        } catch {
            // 直连 api.github.com 不通（国内常见）时同样退到网页解析，别让检查直接失败
            return await fallbackViaHTML(status: -1, reason: error.localizedDescription)
        }
    }

    /// API 不可用（限流 / 异常）时用网页解析兜底
    private static func fallbackViaHTML(status: Int, reason: String? = nil) async -> CheckResult {
        guard let gh = await GitHubChecker.htmlRelease(repo: repo, preferZip: true),
              !gh.version.isEmpty
        else {
            if let reason { return .failed(reason) }
            return .failed("GitHub 返回 \(status)")
        }

        let info = SelfReleaseInfo(
            version: gh.version,
            pageURL: gh.pageURL,
            zipURL: gh.assetURL,
            notes: gh.notes
        )
        if compareVersions(local: currentVersion, remote: gh.version) == .newer {
            pendingRelease = info
            return .newer(version: gh.version, hasPackage: gh.assetURL != nil)
        }
        pendingRelease = nil
        return .upToDate(currentVersion)
    }

    enum SelfInstallError: LocalizedError {
        case noPackage
        case unpackFailed(String)
        case verifyFailed(String)

        var errorDescription: String? {
            switch self {
            case .noPackage: return "该版本没有提供 zip 安装包"
            case .unpackFailed(let m): return "解包失败：\(m)"
            case .verifyFailed(let m): return "安装包校验不通过：\(m)"
            }
        }
    }

    /// 下载并安装自身新版本：解包、校验后交给后台脚本延迟替换当前 App 并重启
    static func install(_ info: SelfReleaseInfo, report: @escaping (String) -> Void) async throws {
        guard let link = info.zipURL, let url = URL(string: link) else {
            throw SelfInstallError.noPackage
        }

        let fm = FileManager.default
        let support = Installer.supportDir
        try? fm.createDirectory(at: support, withIntermediateDirectories: true)
        let work = support.appendingPathComponent("selfupdate", isDirectory: true)
        try? fm.removeItem(at: work)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)

        let archive = work.appendingPathComponent("payload.zip")
        report("正在下载 \(info.version)…")
        let downloaded = await Installer.CurlDownloader.download(url: url, to: archive, tag: "selfupdate") { _ in }
        guard downloaded.ok else {
            throw SelfInstallError.unpackFailed(downloaded.message.isEmpty ? "下载失败" : downloaded.message)
        }

        report("正在解包…")
        let unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
        try fm.createDirectory(at: unpacked, withIntermediateDirectories: true)
        let unzip = await Shell.run("/usr/bin/ditto", ["-x", "-k", archive.path, unpacked.path], timeout: 180)
        guard unzip.code == 0 else {
            throw SelfInstallError.unpackFailed(String(unzip.output.suffix(200)))
        }

        guard let newApp = findApp(in: unpacked) else {
            throw SelfInstallError.unpackFailed("压缩包里没有找到 .app")
        }
        let newBundleId = Installer.readBundleId(newApp) ?? ""
        guard newBundleId == Bundle.main.bundleIdentifier else {
            throw SelfInstallError.verifyFailed("包内应用标识为 \(newBundleId.isEmpty ? "未知" : newBundleId)")
        }
        let newVersion = Installer.readVersion(newApp) ?? ""
        guard compareVersions(local: newVersion, remote: info.version) == .same
                || compareVersions(local: info.version, remote: newVersion) == .same else {
            throw SelfInstallError.verifyFailed("包内版本为 \(newVersion)，与发布版本 \(info.version) 不一致")
        }

        report("正在替换当前版本…")
        let targetPath = Bundle.main.bundlePath
        try launchReplaceScript(newApp: newApp.path, target: targetPath)
    }

    /// 自身进程被替换时不能自己动手，交给独立脚本：等本进程退出后原子替换并重启
    private static func launchReplaceScript(newApp: String, target: String) throws {
        let work = Installer.supportDir.appendingPathComponent("selfupdate", isDirectory: true)
        let script = work.appendingPathComponent("replace.sh")
        let staged = target + ".new"

        let body = """
        #!/bin/bash
        # 等旧进程退出
        for i in $(seq 1 40); do
            if ! pgrep -x UpdateRadar >/dev/null 2>&1; then break; fi
            sleep 0.25
        done
        /usr/bin/ditto "\(newApp)" "\(staged)"
        if [ ! -d "\(staged)" ]; then exit 2; fi
        /bin/rm -rf "\(target)"
        /bin/mv "\(staged)" "\(target)"
        /usr/bin/xattr -dr com.apple.quarantine "\(target)" 2>/dev/null
        /usr/bin/open "\(target)"
        """
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [script.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
    }

    private static func findApp(in dir: URL) -> URL? {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return nil }
        for item in items where item.pathExtension.lowercased() == "app" {
            return item
        }
        for item in items {
            let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            guard isDir else { continue }
            if let nested = try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: nil),
               let app = nested.first(where: { $0.pathExtension.lowercased() == "app" }) {
                return app
            }
        }
        return nil
    }
}
