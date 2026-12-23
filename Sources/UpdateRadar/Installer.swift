import Foundation
import AppKit
import CryptoKit

enum InstallError: LocalizedError {
    case appRunning(String)
    case downloadFailed(String)
    case unpackFailed(String)
    case bundleMismatch(String)
    case backupFailed(String)
    case replaceFailed(String)

    var errorDescription: String? {
        switch self {
        case .appRunning(let n): return "\(n) 正在运行且无法退出，请手动退出后重试"
        case .downloadFailed(let m): return "下载失败：\(m)"
        case .unpackFailed(let m): return "解包失败：\(m)"
        case .bundleMismatch(let m): return "安装包校验不通过：\(m)"
        case .backupFailed(let m): return "备份原应用失败：\(m)"
        case .replaceFailed(let m): return "替换应用失败：\(m)"
        }
    }
}

/// 安装日志（落盘，便于事后排查失败原因）
enum InstallLog {
    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/应用搭.log")

    static func write(_ line: String) {
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd HH:mm:ss"
        guard let data = "[\(stamp.string(from: Date()))] \(line)\n".data(using: .utf8) else { return }
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: url)
            return
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        }
    }

    static func trimIfNeeded() {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int, size > 1_000_000,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let keep = text.split(separator: "\n").suffix(2000).joined(separator: "\n")
        try? keep.write(to: url, atomically: true, encoding: .utf8)
    }
}

/// 下载器（带进度）
final class FileDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    static let shared = FileDownloader()

    private var continuation: CheckedContinuation<URL, Error>?
    private var destination: URL?
    private var progressHandler: ((Double) -> Void)?
    private var session: URLSession!

    func download(url: URL, to destination: URL, progress: @escaping (Double) -> Void) async throws -> URL {
        self.destination = destination
        self.progressHandler = progress
        let config = URLSessionConfiguration.default
        // 国内下载 GitHub 直链常常前几十秒几乎没有速度，超时要放宽
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 3600
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)

        defer {
            session.finishTasksAndInvalidate()
            session = nil
        }

        let tempURL: URL = try await withCheckedThrowingContinuation { cont in
            self.continuation = cont
            let task = session.downloadTask(with: url)
            task.resume()
        }
        return tempURL
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let p = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        progressHandler?(min(max(p, 0), 1))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let dest = destination else {
            continuation?.resume(throwing: InstallError.downloadFailed("目标路径缺失"))
            continuation = nil
            return
        }
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.moveItem(at: location, to: dest)
            continuation?.resume(returning: dest)
        } catch {
            continuation?.resume(throwing: InstallError.downloadFailed(error.localizedDescription))
        }
        continuation = nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, continuation != nil else { return }
        continuation?.resume(throwing: InstallError.downloadFailed(error.localizedDescription))
        continuation = nil
    }
}

enum Installer {
    static var supportDir: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/UpdateRadar", isDirectory: true)
    }

    static var backupDir: URL {
        supportDir.appendingPathComponent("Backups", isDirectory: true)
    }

    /// 用系统 curl 下载：对国内访问 GitHub 这类慢链路比 URLSession 稳定得多
enum CurlDownloader {
    static func download(url: URL, to dest: URL, progress: @escaping (Double) -> Void) async -> (ok: Bool, message: String) {
        try? FileManager.default.removeItem(at: dest)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = [
            "-L", "--fail", "--silent", "--show-error",
            "--retry", "3", "--retry-delay", "2",
            "--connect-timeout", "60",
            "--max-time", "2700",
            "-o", dest.path,
            url.absoluteString
        ]
        let errPipe = Pipe()
        process.standardError = errPipe

        do {
            try process.run()
        } catch {
            return (false, error.localizedDescription)
        }

        let total = await headContentLength(url: url)
        while process.isRunning {
            try? await Task.sleep(nanoseconds: 400_000_000)
            if let total, total > 0,
               let attrs = try? FileManager.default.attributesOfItem(atPath: dest.path),
               let size = attrs[.size] as? Int64 {
                progress(min(0.99, Double(size) / Double(total)))
            }
        }
        process.waitUntilExit()

        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        let message = String(data: errData, encoding: .utf8) ?? ""
        if process.terminationStatus == 0 {
            progress(1)
            return (true, "")
        }
        return (false, message.isEmpty ? "下载失败（curl 退出码 \(process.terminationStatus)）" : message)
    }

    private static func headContentLength(url: URL) async -> Int64? {
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.timeoutInterval = 20
        guard let (_, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse else { return nil }
        if let raw = http.value(forHTTPHeaderField: "Content-Length"), let n = Int64(raw), n > 0 {
            return n
        }
        return http.expectedContentLength > 0 ? http.expectedContentLength : nil
    }
}

/// 通过官方安装包直链（dmg / zip）下载并替换安装
    /// 清理上次异常退出遗留的磁盘映像挂载（Homebrew dmg / 本应用 mnt），否则 attach 会报「资源忙」
    static func detachStaleMounts() async {
        let r = await Shell.run("/usr/bin/hdiutil", ["info"])
        var devices: Set<String> = []
        for raw in r.output.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("/dev/disk") else { continue }
            guard line.contains("/private/tmp/homebrew-dmg") || line.contains("UpdateRadar-") else { continue }
            if let dev = line.split(separator: " ").first { devices.insert(String(dev)) }
        }
        for dev in devices {
            _ = await Shell.run("/usr/bin/hdiutil", ["detach", "-force", dev])
            InstallLog.write("清理残留挂载 \(dev)")
        }
    }

    static func installArchive(
        app: InstalledApp,
        downloadURL: String,
        expectedVersion: String,
        expectedSHA256: String? = nil,
        report: @escaping (String, Double?) -> Void
    ) async throws -> String {
        // 1. 退出正在运行的实例
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleId).first {
            report("正在退出 \(app.name)…", nil)
            running.terminate()
            var waited = 0
            while !running.isTerminated && waited < 16 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                waited += 1
            }
            if !running.isTerminated {
                running.forceTerminate()
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
            if !running.isTerminated {
                throw InstallError.appRunning(app.name)
            }
        }

        guard let url = URL(string: downloadURL) else {
            throw InstallError.downloadFailed("下载地址无效")
        }

        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("UpdateRadar-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        let ext = url.lastPathComponent.split(separator: ".").last.map { String($0).lowercased() } ?? ""
        let archive = work.appendingPathComponent("payload.\(ext.isEmpty ? "zip" : ext)")

        report("正在下载 \(expectedVersion)…", 0)
        var lastError: String?
        for attempt in 1...3 {
            let result = await CurlDownloader.download(url: url, to: archive) { p in
                report("正在下载 \(expectedVersion)…", p)
            }
            if result.ok {
                lastError = nil
                break
            }
            lastError = result.message
            if attempt < 3 {
                report("下载中断，正在重试（\(attempt + 1)/3）…", nil)
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
        if let lastError {
            throw InstallError.downloadFailed(lastError)
        }

        // 校验下载完整性
        if let sha = expectedSHA256, !sha.isEmpty, sha.count == 64 {
            report("正在校验安装包…", nil)
            let actual = sha256Hex(of: archive)
            guard actual == sha.lowercased() else {
                throw InstallError.bundleMismatch("安装包 SHA256 校验不通过，已终止安装")
            }
        }

        // 2. 解包
        report("正在解包…", nil)
        let unpackDir = work.appendingPathComponent("unpacked", isDirectory: true)
        try fm.createDirectory(at: unpackDir, withIntermediateDirectories: true)

        var candidateApp: URL?
        var mounted: String?

        if ext == "zip" {
            let r = await Shell.run("/usr/bin/ditto", ["-x", "-k", archive.path, unpackDir.path])
            guard r.code == 0 else { throw InstallError.unpackFailed(r.output.suffix(300).description) }
            candidateApp = findApp(in: unpackDir)
        } else if ext == "dmg" || ext == "img" {
            let mountPoint = work.appendingPathComponent("mnt", isDirectory: true)
            try fm.createDirectory(at: mountPoint, withIntermediateDirectories: true)
            await detachStaleMounts()
            var attach = await Shell.run("/usr/bin/hdiutil", [
                "attach", "-nobrowse", "-readonly", "-noverify",
                "-mountpoint", mountPoint.path, archive.path
            ])
            if attach.code != 0 {
                // 常见原因：上次安装异常退出留下的挂载占着卷，清理后重试一次
                InstallLog.write("attach 第一次失败：\(attach.output.suffix(200))")
                await detachStaleMounts()
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                attach = await Shell.run("/usr/bin/hdiutil", [
                    "attach", "-nobrowse", "-readonly", "-noverify",
                    "-mountpoint", mountPoint.path, archive.path
                ])
            }
            guard attach.code == 0 else {
                InstallLog.write("attach 最终失败：\(attach.output.suffix(300))")
                throw InstallError.unpackFailed(attach.output.suffix(300).description)
            }
            mounted = mountPoint.path

            guard let found = findApp(in: mountPoint) else {
                _ = await Shell.run("/usr/bin/hdiutil", ["detach", mountPoint.path, "-force"])
                throw InstallError.unpackFailed("磁盘映像中未找到 .app")
            }
            let copyDest = unpackDir.appendingPathComponent(found.lastPathComponent)
            let cp = await Shell.run("/usr/bin/ditto", [found.path, copyDest.path])
            _ = await Shell.run("/usr/bin/hdiutil", ["detach", mountPoint.path, "-force"])
            mounted = nil
            guard cp.code == 0 else { throw InstallError.unpackFailed(cp.output.suffix(300).description) }
            candidateApp = copyDest
        } else {
            throw InstallError.unpackFailed("不支持的安装包格式 .\(ext)")
        }

        _ = mounted

        guard let newApp = candidateApp else {
            throw InstallError.unpackFailed("未在安装包中找到应用")
        }

        // 3. 校验包标识，避免装错
        let newBundleId = readBundleId(newApp)
        if !app.bundleId.isEmpty, newBundleId != app.bundleId {
            throw InstallError.bundleMismatch("包内应用标识为 \(newBundleId ?? "未知")，与当前 \(app.bundleId) 不一致")
        }

        // 4. 备份原应用（移动，便于失败回滚）
        try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
        let stamp = Int(Date().timeIntervalSince1970)
        let backup = backupDir.appendingPathComponent("\(app.path.lastPathComponent).\(stamp).bak")
        do {
            try fm.moveItem(at: app.path, to: backup)
        } catch {
            throw InstallError.backupFailed(error.localizedDescription)
        }

        // 5. 写入新版本
        report("正在安装…", nil)
        let install = await Shell.run("/usr/bin/ditto", [newApp.path, app.path.path])
        guard install.code == 0 else {
            // 回滚
            try? fm.moveItem(at: backup, to: app.path)
            throw InstallError.replaceFailed(install.output.suffix(300).description)
        }

        // 6. 去掉隔离属性，避免首次启动被拦
        _ = await Shell.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path.path])

        // 7. 校验装好的版本号
        let installedVersion = readVersion(app.path) ?? ""
        if !installedVersion.isEmpty, compareVersions(local: installedVersion, remote: expectedVersion) == .older {
            // 装完还是旧版本，回滚
            try? fm.removeItem(at: app.path)
            try? fm.moveItem(at: backup, to: app.path)
            throw InstallError.replaceFailed("安装后版本仍为 \(installedVersion)")
        }

        // 8. 清理旧备份，只保留最近一份
        cleanupBackups(keep: backup)

        return installedVersion.isEmpty ? expectedVersion : installedVersion
    }

    private static func cleanupBackups(keep: URL) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: backupDir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for item in items where item.lastPathComponent != keep.lastPathComponent {
            try? fm.removeItem(at: item)
        }
    }

    private static func findApp(in dir: URL) -> URL? {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { return nil }
        // 优先取根目录下的 .app
        for item in items where item.pathExtension.lowercased() == "app" {
            return item
        }
        // 再看一层（有些包把 app 放在子目录）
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

    /// 计算文件 SHA256
    static func sha256Hex(of url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = handle.readData(ofLength: 1 << 20)
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func readBundleId(_ appURL: URL) -> String? {
        let plist = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let dict = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
        else { return nil }
        return dict["CFBundleIdentifier"] as? String
    }

    static func readVersion(_ appURL: URL) -> String? {
        let plist = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let dict = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
        else { return nil }
        return dict["CFBundleShortVersionString"] as? String
    }

    /// 打开 App Store 的更新页（mas 失败时的兜底）
    static func openAppStorePage(trackId: String) {
        openURL("macappstore://apps.apple.com/app/id\(trackId)")
    }

    /// 打开 App Store 的「更新」列表，用户点一次「全部更新」即可
    static func openAppStoreUpdates() {
        openURL("macappstore://showUpdatesPage")
    }

    /// 系统 open 命令比 NSWorkspace 更可靠，两步都做一遍
    static func openURL(_ string: String) {
        if let url = URL(string: string) {
            NSWorkspace.shared.open(url)
        }
        Task.detached {
            _ = await Shell.run("/usr/bin/open", [string])
        }
    }
}
