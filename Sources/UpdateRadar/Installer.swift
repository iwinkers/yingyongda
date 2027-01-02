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
    case needsAdmin(String)
    case adminFailed(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .appRunning(let n): return "\(n) 正在运行且无法退出，请手动退出后重试"
        case .downloadFailed(let m): return "下载失败：\(m)"
        case .unpackFailed(let m): return "解包失败：\(m)"
        case .bundleMismatch(let m): return "安装包校验不通过：\(m)"
        case .backupFailed(let m): return "备份原应用失败：\(m)"
        case .replaceFailed(let m): return "替换应用失败：\(m)"
        case .needsAdmin(let m): return m
        case .adminFailed(let m): return "管理员安装失败：\(m)"
        case .cancelled: return "已取消"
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
    /// 每个安装任务（用 app.id 作 key）当前在跑的 curl 进程，用于支持取消
    private static var active: [String: Process] = [:]
    private static var cancelledTags: Set<String> = []
    private static let lock = NSLock()

    static func cancel(tag: String) {
        lock.lock()
        cancelledTags.insert(tag)
        let process = active[tag]
        lock.unlock()
        process?.terminate()
    }

    /// 新一轮安装开始时清掉上一次的取消标记，否则会立刻被当成"已取消"
    static func reset(_ tag: String) {
        lock.lock(); cancelledTags.remove(tag); lock.unlock()
    }

    static func isCancelled(_ tag: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelledTags.contains(tag)
    }

    private static func begin(tag: String, process: Process) {
        lock.lock()
        cancelledTags.remove(tag)
        active[tag] = process
        lock.unlock()
    }

    private static func end(tag: String) {
        lock.lock()
        active.removeValue(forKey: tag)
        lock.unlock()
    }

    /// GitHub 的 release 附件会跳到 objects.githubusercontent.com，国内直连常年几十 KB/s 甚至断流，
    /// 所以按「直连 → 镜像」顺序尝试，每个源都设最低速度，太慢就掐掉换下一个。
    static func mirrorCandidates(for url: URL) -> [URL] {
        let raw = url.absoluteString
        guard raw.contains("github.com/"), raw.contains("/releases/download/") else { return [url] }
        // 实测直连 objects.githubusercontent.com 只有几 KB/s，镜像能到 2 MB/s，所以镜像优先、直连兜底
        let mirrors = GitHubChecker.mirrorPrefixes
        var list: [URL] = []
        for m in mirrors {
            if let u = URL(string: m + raw) { list.append(u) }
        }
        list.append(url)
        return list
    }

    static func download(url: URL, to dest: URL, tag: String, knownTotal: Int64? = nil, progress: @escaping (Double) -> Void) async -> (ok: Bool, message: String) {
        let candidates = mirrorCandidates(for: url)
        // 多源时先并发短时探活，按实测速度把最快的排前面，避免卡在「慢但没慢到阈值」的源上
        let ordered = await probeOrder(candidates: candidates, tag: tag)
        var lastMessage = ""
        for (index, candidate) in ordered.enumerated() {
            if isCancelled(tag) { return (false, "已取消") }
            // 最后一个源不再卡速度，慢也让它慢慢下完
            let isLast = index == ordered.count - 1
            let result = await downloadOnce(
                url: candidate,
                to: dest,
                tag: tag,
                knownTotal: knownTotal,
                progress: progress,
                enforceSpeed: !isLast
            )
            if result.ok { return result }
            if result.message == "已取消" || isCancelled(tag) { return (false, "已取消") }
            lastMessage = result.message
            if index < ordered.count - 1 {
                InstallLog.write("下载换源 \(candidate.host ?? "?")\(candidate.path.prefix(40)) 失败，试下一个")
            }
        }
        return (false, lastMessage.isEmpty ? "下载失败" : lastMessage)
    }

    /// 并发对各候选源做 3 秒短时测速，按平均速度从高到低排序；连不上的排末尾
    private static func probeOrder(candidates: [URL], tag: String) async -> [URL] {
        guard candidates.count > 1 else { return candidates }
        let probed = await withTaskGroup(of: (URL, Double).self) { group in
            for c in candidates {
                group.addTask { await probeSpeed(url: c, tag: tag) }
            }
            var out: [(URL, Double)] = []
            for await r in group { out.append(r) }
            return out
        }
        let sorted = probed.sorted { $0.1 > $1.1 }
        for (u, s) in sorted {
            InstallLog.write("探活 \(u.host ?? "") \(Int(s)) B/s")
        }
        return sorted.map { $0.0 }
    }

    /// 单个源探活：拉 3 秒，按收到字节数估算速度；失败/无数据记 0
    private static func probeSpeed(url: URL, tag: String) async -> (URL, Double) {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("probe-\(tag)-\(UUID().uuidString).bin")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let start = Date()
        _ = await curlProbe(url: url, to: tmp.path)
        let elapsed = max(Date().timeIntervalSince(start), 0.001)
        let size = fileSize(tmp)
        return (url, Double(size) / elapsed)
    }

    /// 探活用的短时 curl：不登记取消表、不做续传，只取前 3 秒数据
    private static func curlProbe(url: URL, to destPath: String) async -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        p.arguments = [
            "-L", "--fail", "--silent", "--show-error",
            "--connect-timeout", "6", "--max-time", "3",
            "-A", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
            "-o", destPath, url.absoluteString
        ]
        let errPipe = Pipe()
        p.standardError = errPipe
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus
        } catch {
            return -1
        }
    }

    private static func downloadOnce(
        url: URL,
        to dest: URL,
        tag: String,
        knownTotal: Int64?,
        progress: @escaping (Double) -> Void,
        enforceSpeed: Bool
    ) async -> (ok: Bool, message: String) {
        try? FileManager.default.removeItem(at: dest)
        let total: Int64?
        if let knownTotal {
            total = knownTotal
        } else {
            total = await headContentLength(url: url)
        }
        var lastMessage = ""
        // 1 轮全新下载 + 最多 2 轮 Range 续传：有些官网（Lutra 的 lutranotes.com）
        // 每次都在 8.0 MB 左右把连接掐断，curl 却以 0 退出，只能靠续传把剩下的补上。
        for round in 1...3 {
            if isCancelled(tag) { return (false, "已取消") }
            let resume = round > 1
            let r = await curlRun(
                url: url,
                to: dest,
                tag: tag,
                total: total,
                progress: progress,
                enforceSpeed: enforceSpeed && !resume,
                resume: resume
            )
            if isCancelled(tag) { return (false, "已取消") }
            let size = fileSize(dest)
            InstallLog.write("下载 \(url.host ?? "") \(url.lastPathComponent.prefix(40)) 第\(round)轮"
                             + (resume ? "(续传)" : "") + " exit=\(r.exit) size=\(size)")
            if r.exit == 0 {
                if let total, total > 0, size > 0, size + 1024 < total {
                    lastMessage = "安装包下载不完整（\(size / 1024) KB / 应有 \(total / 1024) KB）"
                    InstallLog.write("下载不完整 \(size)/\(total)，下一轮续传")
                    continue
                }
                progress(1)
                return (true, "")
            }
            lastMessage = r.message.isEmpty ? "下载失败（curl 退出码 \(r.exit)）" : r.message
            if size > 0, round < 3 {
                InstallLog.write("下载中断（\(lastMessage)），下一轮续传")
                continue
            }
            return (false, lastMessage)
        }
        return (false, lastMessage.isEmpty ? "下载失败" : lastMessage)
    }

    /// 跑一次 curl。resume=true 时用 `-C -` 从已有字节继续。
    private static func curlRun(
        url: URL,
        to dest: URL,
        tag: String,
        total: Int64?,
        progress: @escaping (Double) -> Void,
        enforceSpeed: Bool,
        resume: Bool
    ) async -> (exit: Int32, message: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        var args = [
            "-L", "--fail", "--silent", "--show-error",
            "--connect-timeout", "30",
            "--max-time", "2700",
            // 不少官网下载服务器（如哔哩哔哩 dl.hdslb.com）会直接拒绝空 UA 的请求，返回 403
            "-A", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
        ]
        if resume {
            args += ["-C", "-"]
        } else {
            args += ["--retry", enforceSpeed ? "0" : "2", "--retry-delay", "2"]
        }
        if enforceSpeed {
            // 低于 100 KB/s 持续 8 秒就当作这个源不通，交给下一个镜像
            args += ["--speed-limit", "102400", "--speed-time", "8"]
        }
        args += ["-o", dest.path, url.absoluteString]
        process.arguments = args
        let errPipe = Pipe()
        process.standardError = errPipe

        do {
            try process.run()
        } catch {
            return (-1, error.localizedDescription)
        }
        begin(tag: tag, process: process)

        while process.isRunning {
            try? await Task.sleep(nanoseconds: 400_000_000)
            if isCancelled(tag) { break }
            let size = fileSize(dest)
            if let total, total > 0, size > 0 {
                progress(min(0.99, Double(size) / Double(total)))
            }
        }
        if process.isRunning, isCancelled(tag) { process.terminate() }
        process.waitUntilExit()
        end(tag: tag)

        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        let message = String(data: errData, encoding: .utf8) ?? ""
        return (process.terminationStatus, message)
    }

    private static func fileSize(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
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

    /// 挂载磁盘映像。macOS 26 起会先打一行 hdiutil 弃用 WARNING，但系统新推的
    /// `diskutil image attach` 在本机实测对正常 dmg 也报 "Failed to mount the volume"，
    /// 所以仍用 hdiutil（-noverify 跳过校验，避免大包慢），只把警告从报错里滤掉。
    private static func attachImage(_ archive: URL, to mountPoint: URL) async -> (ok: Bool, output: String) {
        let r = await Shell.run("/usr/bin/hdiutil", [
            "attach", "-nobrowse", "-readonly", "-noverify",
            "-mountpoint", mountPoint.path, archive.path
        ], timeout: 180)
        return (r.code == 0, r.output)
    }

    /// 挂载失败时给一句人话，不要把弃用警告当原因抛给用户
    private static func imageErrorMessage(_ output: String) -> String {
        let lines = output
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.contains("WARNING") && !$0.contains("deprecated") }
        let tail = lines.suffix(2).joined(separator: "；")
        if tail.contains("无法识别映像") || tail.contains("not recognized")
            || tail.contains("attach failed") || tail.contains("已损坏") || tail.contains("corrupt") {
            return "安装包不完整或已损坏，请重试"
        }
        return tail.isEmpty ? "磁盘映像挂载失败，请重试" : tail
    }

    /// 清理上次异常退出遗留的磁盘映像挂载（Homebrew dmg / 本应用 mnt），否则 attach 会报「资源忙」
    /// 清理历史安装残留（上次异常退出/被强杀留下的下载包与解包目录），
    /// 正常结束时 installArchive 自己会删，这里只兜底启动时清理一次
    static func cleanStaleWorkDirs() {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: fm.temporaryDirectory, includingPropertiesForKeys: nil) else { return }
        var freed: Int64 = 0
        for item in items where item.lastPathComponent.hasPrefix("UpdateRadar-") {
            let size = directorySize(item)
            runSync("/usr/bin/hdiutil", ["detach", item.appendingPathComponent("mnt").path, "-force"])
            try? fm.removeItem(at: item)
            freed += size
        }
        if freed > 0 {
            InstallLog.write("启动清理安装残留 \(ByteCountFormatter.string(fromByteCount: freed, countStyle: .file))")
        }
    }

    private static func runSync(_ path: String, _ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }

    private static func directorySize(_ url: URL) -> Int64 {
        let fm = FileManager.default
        guard let en = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let f as URL in en {
            if let s = try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize { total += Int64(s) }
        }
        return total
    }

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

    /// 通过官方安装包直链（dmg / zip）下载并替换安装
    static func installArchive(
        app: InstalledApp,
        downloadURL: String,
        expectedVersion: String,
        expectedSHA256: String? = nil,
        expectedBytes: Int64? = nil,
        allowAdmin: Bool = true,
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
            if CurlDownloader.isCancelled(app.id) { throw InstallError.cancelled }
            let result = await CurlDownloader.download(url: url, to: archive, tag: app.id, knownTotal: expectedBytes) { p in
                report("正在下载 \(expectedVersion)…", p)
            }
            if result.ok {
                lastError = nil
                break
            }
            if CurlDownloader.isCancelled(app.id) { throw InstallError.cancelled }
            lastError = result.message
            if attempt < 3 {
                report("下载中断，正在重试（\(attempt + 1)/3）…", nil)
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
        if let lastError {
            throw InstallError.downloadFailed(lastError)
        }
        if CurlDownloader.isCancelled(app.id) { throw InstallError.cancelled }

        // 校验下载完整性
        if let sha = expectedSHA256, !sha.isEmpty, sha.count == 64 {
            report("正在校验安装包…", nil)
            let actual = sha256Hex(of: archive)
            guard actual == sha.lowercased() else {
                throw InstallError.bundleMismatch("安装包 SHA256 校验不通过，已终止安装")
            }
        }

        // 2. 解包
        if CurlDownloader.isCancelled(app.id) { throw InstallError.cancelled }
        report("正在解包…", nil)
        let unpackDir = work.appendingPathComponent("unpacked", isDirectory: true)
        try fm.createDirectory(at: unpackDir, withIntermediateDirectories: true)

        var candidateApp: URL?
        var mounted: String?

        if ext == "zip" {
            let r = await Shell.run("/usr/bin/ditto", ["-x", "-k", archive.path, unpackDir.path], timeout: 180)
            guard r.code == 0 else { throw InstallError.unpackFailed(r.output.suffix(300).description) }
            candidateApp = findApp(in: unpackDir)
        } else if ["xz", "gz", "tgz", "bz2"].contains(ext) {
            // Sparkle 允许发 tar.xz / tar.gz 这类包（如 Meso）
            let fname = url.lastPathComponent.lowercased()
            let flag: String
            if fname.hasSuffix(".tar.gz") || fname.hasSuffix(".tgz") { flag = "-xzf" }
            else if fname.hasSuffix(".tar.bz2") { flag = "-xjf" }
            else { flag = "-xJf" }
            let r = await Shell.run("/usr/bin/tar", [flag, archive.path, "-C", unpackDir.path], timeout: 180)
            guard r.code == 0 else { throw InstallError.unpackFailed(r.output.suffix(300).description) }
            candidateApp = findApp(in: unpackDir)
        } else if ext == "pkg" || ext == "mpkg" {
            // 少数项目（如 Open Screen Sharing）只发 pkg：解开载荷直接取里面的 .app，不用管理员密码
            // pkgutil 要求目标目录不存在，单独给它一个子目录
            let pkgRoot = unpackDir.appendingPathComponent("pkgroot", isDirectory: true)
            let r = await Shell.run("/usr/sbin/pkgutil", ["--expand-full", archive.path, pkgRoot.path], timeout: 180)
            guard r.code == 0 else { throw InstallError.unpackFailed(r.output.suffix(300).description) }
            candidateApp = findApp(in: unpackDir)
        } else if ext == "dmg" || ext == "img" {
            let mountPoint = work.appendingPathComponent("mnt", isDirectory: true)
            try fm.createDirectory(at: mountPoint, withIntermediateDirectories: true)
            await detachStaleMounts()
            var attach = await attachImage(archive, to: mountPoint)
            if !attach.ok {
                // 常见原因：上次安装异常退出留下的挂载占着卷，清理后重试一次
                InstallLog.write("attach 第一次失败：\(attach.output.suffix(200))")
                await detachStaleMounts()
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                attach = await attachImage(archive, to: mountPoint)
            }
            guard attach.ok else {
                InstallLog.write("attach 最终失败：\(attach.output.suffix(300))")
                throw InstallError.unpackFailed(imageErrorMessage(attach.output))
            }
            mounted = mountPoint.path

            guard let found = findApp(in: mountPoint) else {
                _ = await Shell.run("/usr/bin/hdiutil", ["detach", mountPoint.path, "-force"])
                throw InstallError.unpackFailed("磁盘映像中未找到 .app")
            }
            let copyDest = unpackDir.appendingPathComponent(found.lastPathComponent)
            let cp = await Shell.run("/usr/bin/ditto", [found.path, copyDest.path], timeout: 180)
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

        // 3b. 签名团队校验：同一应用的更新不该换签名团队，防止被替换成别人的包
        if let oldTeam = await teamIdentifier(of: app.path) {
            let newTeam = await teamIdentifier(of: newApp)
            if newTeam == nil {
                throw InstallError.bundleMismatch("安装包没有签名，与已装的签名版本（\(oldTeam)）不一致，已终止安装")
            }
            if let newTeam, newTeam != oldTeam {
                throw InstallError.bundleMismatch("安装包签名团队为 \(newTeam)，与已装的 \(oldTeam) 不一致，已终止安装")
            }
        }

        let stamp = Int(Date().timeIntervalSince1970)
        let backup = backupDir.appendingPathComponent("\(app.path.lastPathComponent).\(stamp).bak")

        // 系统目录里属主是 root 的应用，普通权限搬不动，需要一次管理员授权
        if needsAdmin(for: app) {
            guard allowAdmin else {
                throw InstallError.needsAdmin("\(app.name) 装在系统目录且属主是 root，自动更新需要管理员授权，请在列表里手动点更新")
            }
            report("正在请求管理员权限…", nil)
            try await installWithAdmin(app: app, newApp: newApp, backup: backup)
            let doneVersion = readVersion(app.path) ?? ""
            if !doneVersion.isEmpty, compareVersions(local: doneVersion, remote: expectedVersion) == .older {
                throw InstallError.replaceFailed("安装后版本仍为 \(doneVersion)")
            }
            cleanupBackups(keep: backup)
            return doneVersion.isEmpty ? expectedVersion : doneVersion
        }

        // 4. 备份原应用（移动，便于失败回滚）
        try fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
        do {
            try fm.moveItem(at: app.path, to: backup)
        } catch {
            throw InstallError.backupFailed(error.localizedDescription)
        }

        // 5. 写入新版本
        report("正在安装…", nil)
        let install = await Shell.run("/usr/bin/ditto", [newApp.path, app.path.path], timeout: 180)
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

    /// 目标应用或它所在的目录当前用户写不了，就说明得提权
    static func needsAdmin(for app: InstalledApp) -> Bool {
        let fm = FileManager.default
        let parent = app.path.deletingLastPathComponent()
        return !fm.isWritableFile(atPath: app.path.path) || !fm.isWritableFile(atPath: parent.path)
    }

    private static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// 用一次管理员授权完成「备份 → 写入 → 去掉隔离属性 → 把属主交还给当前用户」
    private static func installWithAdmin(app: InstalledApp, newApp: URL, backup: URL) async throws {
        let uid = getuid(), gid = getgid()
        let script = """
        #!/bin/bash
        DEST=\(shellQuote(app.path.path))
        NEW=\(shellQuote(newApp.path))
        BACKUP=\(shellQuote(backup.path))
        OWNER="\(uid):\(gid)"
        /bin/mkdir -p "$(/usr/bin/dirname "$BACKUP")" || exit 11
        /bin/rm -rf "$BACKUP" || exit 12
        if [ -e "$DEST" ]; then /bin/mv "$DEST" "$BACKUP" || exit 13; fi
        if ! /usr/bin/ditto "$NEW" "$DEST"; then
          /bin/rm -rf "$DEST"
          [ -e "$BACKUP" ] && /bin/mv "$BACKUP" "$DEST"
          exit 14
        fi
        /usr/bin/xattr -dr com.apple.quarantine "$DEST" >/dev/null 2>&1
        /usr/sbin/chown -R "$OWNER" "$DEST" >/dev/null 2>&1
        [ -e "$BACKUP" ] && /usr/sbin/chown -R "$OWNER" "$BACKUP" >/dev/null 2>&1
        exit 0
        """

        let fm = FileManager.default
        let scriptURL = fm.temporaryDirectory.appendingPathComponent("updateradar-admin-\(UUID().uuidString).sh")
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        defer { try? fm.removeItem(at: scriptURL) }

        let inner = "/bin/bash \(shellQuote(scriptURL.path))"
        let escaped = inner.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let prompt = "应用搭 需要管理员权限才能更新 \(app.name)".replacingOccurrences(of: "\"", with: "\\\"")
        let apple = "do shell script \"\(escaped)\" with prompt \"\(prompt)\" with administrator privileges"

        InstallLog.write("↑ \(app.name) 属主非当前用户，改用管理员授权安装")
        await MainActor.run { NSApp.activate(ignoringOtherApps: true) }
        let result = await Shell.run("/usr/bin/osascript", ["-e", apple])
        guard result.code == 0 else {
            let out = result.output
            if out.contains("User canceled") || out.contains("(-128)") {
                throw InstallError.cancelled
            }
            switch result.code {
            case 11, 12: throw InstallError.backupFailed("无法创建备份目录")
            case 13: throw InstallError.backupFailed("没有权限移动原应用")
            case 14: throw InstallError.replaceFailed("写入新版本失败，已回滚")
            default:
                let tail = out.split(separator: "\n").suffix(2).joined(separator: " ")
                throw InstallError.adminFailed(tail.isEmpty ? "授权未通过" : tail)
            }
        }
        InstallLog.write("✓ \(app.name) 已通过管理员授权安装完成")
    }

    private static func cleanupBackups(keep: URL) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: backupDir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for item in items where item.lastPathComponent != keep.lastPathComponent {
            try? fm.removeItem(at: item)
        }
    }

    private static func findApp(in dir: URL) -> URL? {
        // 逐层往下找（pkg 里的 app 藏在 component.pkg/Payload 下面，深度不止一层），取最浅的那个
        searchApp(in: dir, depth: 0)
    }

    private static func searchApp(in dir: URL, depth: Int) -> URL? {
        guard depth <= 5 else { return nil }
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        for item in items where item.pathExtension.lowercased() == "app" {
            return item
        }
        for item in items {
            let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
            guard isDir else { continue }
            if let nested = searchApp(in: item, depth: depth + 1) { return nested }
        }
        return nil
    }

    /// 计算文件 SHA256
    /// codesign -dv 里的 TeamIdentifier（adhoc / 未签名为 nil）
    static func teamIdentifier(of appURL: URL) async -> String? {
        let r = await Shell.run("/usr/bin/codesign", ["-dv", "--verbose=2", appURL.path])
        for line in r.output.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            guard text.hasPrefix("TeamIdentifier=") else { continue }
            let value = String(text.dropFirst("TeamIdentifier=".count))
                .trimmingCharacters(in: .whitespaces)
            if value.isEmpty || value == "not set" { return nil }
            return value
        }
        return nil
    }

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
