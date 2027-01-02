import Foundation

/// 取更新包大小（字节）：先 HEAD，拿不到再用 Range 探一次；
/// GitHub Release 附件走镜像前缀，避免直连 objects.githubusercontent.com 卡住
enum PackageSize {
    /// 有的 CDN（如 dl.hdslb.com）对非浏览器 UA 直接回 403，探测时用 Safari 的 UA
    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"

    /// 同一附件 URL 在一轮检测里可能被探两次（渠道比对 + 补全包大小），内存缓存命中就不再发 HEAD/Range
    private static let cache: NSCache<NSString, NSNumber> = {
        let c = NSCache<NSString, NSNumber>()
        c.countLimit = 200
        return c
    }()

    static func resolve(_ urlString: String) async -> Int64? {
        if let hit = cache.object(forKey: urlString as NSString)?.int64Value, hit > 0 {
            return hit
        }
        for candidate in candidates(for: urlString) {
            guard let url = URL(string: candidate), url.scheme?.hasPrefix("http") == true else { continue }
            if let n = await byHEAD(url) {
                cache.setObject(NSNumber(value: n), forKey: urlString as NSString)
                return n
            }
            if let n = await byRange(url) {
                cache.setObject(NSNumber(value: n), forKey: urlString as NSString)
                return n
            }
        }
        return nil
    }

    private static func candidates(for urlString: String) -> [String] {
        guard urlString.contains("github.com/"),
              urlString.contains("/releases/download/") else { return [urlString] }
        return GitHubChecker.mirrorPrefixes.map { $0 + urlString } + [urlString]
    }

    private static func byHEAD(_ url: URL) async -> Int64? {
        var req = URLRequest(url: url)
        req.httpMethod = "HEAD"
        req.timeoutInterval = 12
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (_, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode)
        else { return nil }
        if let raw = http.value(forHTTPHeaderField: "Content-Length"), let n = Int64(raw), n > 0 {
            return n
        }
        return nil
    }

    private static func byRange(_ url: URL) async -> Int64? {
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (_, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse
        else { return nil }
        if let range = http.value(forHTTPHeaderField: "Content-Range"),
           let total = range.split(separator: "/").last,
           let n = Int64(total), n > 0 {
            return n
        }
        if http.statusCode == 200,
           let raw = http.value(forHTTPHeaderField: "Content-Length"),
           let n = Int64(raw), n > 0 {
            return n
        }
        return nil
    }
}