import Foundation

enum VersionRelation {
    case newer      // 远端确实更新
    case same       // 同一版本（允许构建号差异）
    case older      // 远端更旧
    case unknown    // 无法解析
}

/// 把 "v1.2.3(45)" 这类字符串拆成数字段
func versionNumbers(_ raw: String) -> [Int] {
    var out: [Int] = []
    var cur = ""
    for ch in raw.lowercased() {
        if ch.isASCII, ch.isNumber {
            cur.append(ch)
        } else if !cur.isEmpty {
            out.append(Int(cur) ?? 0)
            cur = ""
        }
    }
    if !cur.isEmpty { out.append(Int(cur) ?? 0) }
    return out
}

/// 比较本地版本与远端版本。
/// 关键取舍：只在「共享的数字段全部相等、只是多出构建号」时判定为同一版本，
/// 避免微信这类 4.2.1 → 4.2.1.100 每次都报更新造成死循环。
func compareVersions(local: String, remote: String) -> VersionRelation {
    let l = versionNumbers(local)
    let r = versionNumbers(remote)
    guard !l.isEmpty, !r.isEmpty else { return .unknown }
    let n = min(l.count, r.count)
    if n == 0 { return .unknown }
    for i in 0..<n {
        if r[i] > l[i] { return .newer }
        if r[i] < l[i] { return .older }
    }
    return .same
}

/// cask 的 version 常写成 "8.8.1,7044145585217083655,593955887" 或 "7.0.0_260812_01"
func primaryCaskVersion(_ raw: String) -> String {
    let first = raw.split(separator: ",").first.map(String.init) ?? raw
    let second = first.split(separator: "_").first.map(String.init) ?? first
    return second.trimmingCharacters(in: .whitespaces)
}

/// 版本跨度是否过大（用于过滤「同名但不是同一个 App」的错误匹配，例如 quiet）
func isVersionJumpPlausible(local: String, remote: String) -> Bool {
    let l = versionNumbers(local)
    let r = versionNumbers(remote)
    guard let lm = l.first, let rm = r.first else { return true }
    return abs(rm - lm) <= 2
}
