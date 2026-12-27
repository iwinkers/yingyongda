import SwiftUI
import AppKit

/// 「切换商店」：选择应用搭查询 App Store 时使用的地区，并按该地区搜应用。
/// 只影响应用搭自己的查询（版本 / 价格 / 商店链接），不切换账号、不改系统设置。
struct StorePage: View {
    @ObservedObject var engine: UpdateEngine
    @AppStorage(StoreRegion.key) private var regionCode = "cn"

    /// 切换后的即时反馈文字
    @State private var note: String?

    @State private var query = ""
    @State private var results: [StoreSearchItem] = []
    @State private var searching = false
    @State private var searchMessage: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                regionsCard
                searchCard
                systemCard
            }
            .padding(.horizontal, RowColumns.contentInset)
            .padding(.top, 6)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - 地区选择

    private var regionsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("选择地区")
                .font(.system(size: 15, weight: .semibold))
            Text("App Store 在不同地区上架的应用、价格和版本可能不同。这里选的地区决定应用搭按哪个地区查版本、价格和商店链接，也会用在下面的搜索里；系统 App Store 本体的地区由 Apple 账户决定，不受这里影响。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 236), spacing: 10)], alignment: .leading, spacing: 10) {
                ForEach(StoreRegion.all) { country in
                    regionRow(country)
                }
            }
            .padding(.top, 2)

            if let note {
                Text(note)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(radius: 12)
    }

    private func regionRow(_ country: StoreCountry) -> some View {
        let isOn = country.code == regionCode
        return Button {
            choose(country)
        } label: {
            HStack(spacing: 11) {
                regionChip(country.chip, size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text(country.name)
                        .font(.system(size: 14, weight: isOn ? .semibold : .regular))
                    Text(country.currencyText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                if isOn {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.tint)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isOn ? AnyShapeStyle(Color.accentColor.opacity(0.12)) : AnyShapeStyle(Color.clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(isOn ? 0 : 0.55), lineWidth: 0.8)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(isOn ? "应用搭正在按\(country.name)商店查询" : "切到\(country.name)商店查询")
    }

    // MARK: - 按地区搜索

    private var searchCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("在\(StoreRegion.current.name)商店里找应用")
                .font(.system(size: 15, weight: .semibold))
            Text("搜索走该地区的 App Store 目录，能查到只在那里上架的 App，价格和版本也是那个地区的。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                TextField("搜索应用，例如 微信", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .glassCard(radius: 9)
                    .onSubmit { Task { await search() } }

                Button {
                    Task { await search() }
                } label: {
                    Text(searching ? "搜索中…" : "搜索")
                        .font(.system(size: 13.5, weight: .medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .glassCard(radius: 9)
                }
                .buttonStyle(.plain)
                .disabled(searching || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(searching ? 0.6 : 1)
            }

            if let searchMessage {
                Text(searchMessage)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }

            if !results.isEmpty {
                VStack(spacing: 6) {
                    ForEach(results) { item in
                        Button {
                            open(item)
                        } label: {
                            searchRow(item)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(radius: 12)
    }

    private func searchRow(_ item: StoreSearchItem) -> some View {
        HStack(spacing: 11) {
            Group {
                if let url = item.artworkURL {
                    AsyncImage(url: url) { image in
                        image.resizable().interpolation(.high)
                    } placeholder: {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary)
                    }
                } else {
                    RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quaternary)
                }
            }
            .frame(width: 34, height: 34)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 1) {
                Text(item.trackName)
                    .font(.system(size: 13.5, weight: .medium))
                    .lineLimit(1)
                Text(item.subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(item.priceText)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .help("在浏览器打开该应用在\(StoreRegion.current.name)商店的页面")
    }

    // MARK: - 系统商店

    private var systemCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("系统 App Store")
                .font(.system(size: 15, weight: .semibold))

            HStack(spacing: 10) {
                Text("你的 Apple 账户在")
                    .font(.system(size: 13.5))
                Spacer(minLength: 8)
                if let name = StoreRegion.systemStorefrontName {
                    Text("\(name)（\(StoreRegion.systemStorefrontID ?? "")）")
                        .font(.system(size: 13.5, weight: .medium))
                } else {
                    Text(StoreRegion.systemStorefrontIdentifier ?? "未读到")
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }

            Text("系统 App Store 的地区跟着 Apple 账户走：账户在哪个地区，打开 App Store 就是哪个地区的商店，这一点应用搭改不了 —— macOS 没有「只切显示地区、不动账户」的开关（系统里也没有可写的商店地区偏好），上面选的地区只作用于应用搭的查询和搜索。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            Text("真要换，只有两条路：在 App Store 里点左下角账户 →「账户设置」→「更改国家或地区」（需同意新条款、绑定当地付款方式），或者用另一个地区的 Apple ID 重新登录 App Store。两条都要动账户，所以应用搭不去碰。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    openAppStore()
                } label: {
                    Text("打开系统 App Store")
                        .font(.system(size: 13.5, weight: .medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .glassCard(radius: 9)
                }
                .buttonStyle(.plain)

                Button {
                    openWebStore("cn")
                } label: {
                    Text("看中国大陆区商店网页")
                        .font(.system(size: 13.5, weight: .medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .glassCard(radius: 9)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(radius: 12)
    }

    // MARK: - 交互

    private func choose(_ country: StoreCountry) {
        guard country.code != regionCode else { return }
        StoreRegion.set(country.code)
        // 切地区只记下选择，不触发检查：查一轮所有应用要几十秒，
        // 在「切换商店」页里没有任何理由去扫可更新应用
        note = "已切换到\(country.name)商店。之后检查 App Store 应用时按该地区查询，这里不会立刻重新扫一遍。"
        results = []
        searchMessage = nil
    }

    private func openAppStore() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/App Store.app"))
    }

    private func openWebStore(_ code: String) {
        guard let url = URL(string: "https://apps.apple.com/\(code)/") else { return }
        NSWorkspace.shared.open(url)
    }

    private func open(_ item: StoreSearchItem) {
        guard let url = URL(string: "https://apps.apple.com/\(regionCode)/app/id\(item.trackId)") else { return }
        NSWorkspace.shared.open(url)
    }

    @MainActor
    private func search() async {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        searching = true
        searchMessage = nil
        defer { searching = false }

        var comps = URLComponents(string: "https://itunes.apple.com/search")!
        comps.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "country", value: regionCode),
            URLQueryItem(name: "entity", value: "software"),
            URLQueryItem(name: "limit", value: "20"),
        ]
        guard let url = comps.url else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let decoded = try JSONDecoder().decode(StoreSearchResponse.self, from: data)
            results = decoded.results
            if results.isEmpty {
                searchMessage = "\(StoreRegion.current.name)商店里没找到「\(term)」"
            }
        } catch {
            results = []
            searchMessage = "搜索失败：\(error.localizedDescription)"
        }
    }

    private func regionChip(_ text: String, size: CGFloat) -> some View {
        Text(text)
            .font(.system(size: size * 0.34, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                    .fill(.quaternary)
            )
    }
}

// MARK: - 搜索接口

private struct StoreSearchResponse: Decodable {
    let results: [StoreSearchItem]
}

private struct StoreSearchItem: Decodable, Identifiable {
    let trackId: Int64
    let trackName: String
    let sellerName: String?
    let formattedPrice: String?
    let version: String?
    let artworkUrl60: String?

    var id: Int64 { trackId }

    var artworkURL: URL? {
        artworkUrl60.flatMap { URL(string: $0) }
    }

    /// 副标题：开发者 · 版本
    var subtitle: String {
        var parts: [String] = []
        if let sellerName, !sellerName.isEmpty { parts.append(sellerName) }
        if let version, !version.isEmpty { parts.append("v\(version)") }
        return parts.joined(separator: " · ")
    }

    var priceText: String {
        if let formattedPrice, !formattedPrice.isEmpty { return formattedPrice }
        return "免费"
    }
}