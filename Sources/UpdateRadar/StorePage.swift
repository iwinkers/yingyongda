import SwiftUI
import AppKit

/// 「地区商店」：按所选国家/地区看 App Store 里有哪些应用、卖什么价。
/// 只查该地区的商店目录，不动 Apple 账户，也不改这台的 App Store 商店。
struct StorePage: View {
    @ObservedObject var engine: UpdateEngine
    @AppStorage(StoreRegion.key) private var regionCode = "cn"

    @State private var query = ""
    @State private var results: [StoreSearchItem] = []
    @State private var searching = false
    @State private var hint: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                regionsCard
                searchCard
                HStack(spacing: 4) {
                    Text("这台 Mac 的 App Store 商店仍是 Apple 账户所在地区")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    if let name = StoreRegion.appStoreLiveName ?? StoreRegion.systemStorefrontName {
                        Text("（\(name)）")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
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
            Text("下面的搜索、价格和上架情况都按这里选的地区查，和这台 Mac 的 App Store 商店无关。")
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
        .help(isOn ? "搜索结果按\(country.name)商店" : "改成按\(country.name)商店查")
    }

    // MARK: - 按地区搜应用

    private var searchCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("在\(StoreRegion.current.name)商店里找应用")
                .font(.system(size: 15, weight: .semibold))
            Text("能查到只在该地区上架的 App，价格也是该地区的货币；点结果就在 App Store 里打开它的当地商店页面。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                TextField("搜索应用，例如 MacFamilyTree", text: $query)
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
                        .frame(minWidth: 64)
                        .glassCard(radius: 9)
                }
                .buttonStyle(.plain)
                .disabled(searching || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .opacity(searching ? 0.6 : 1)
            }

            if let hint {
                Text(hint)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }

            if !results.isEmpty {
                VStack(spacing: 6) {
                    ForEach(results) { item in
                        Button {
                            openInAppStore(item)
                        } label: {
                            searchRow(item)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("在 App Store 打开") { openInAppStore(item) }
                            Button("复制商店链接") { copyLink(item) }
                        }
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
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .help("在 App Store 打开它在\(StoreRegion.current.name)商店的页面")
    }

    // MARK: - 交互

    private func choose(_ country: StoreCountry) {
        StoreRegion.set(country.code)
        results = []
        hint = "已改成按\(country.name)商店查，重新搜索即可。"
    }

    private func copyLink(_ item: StoreSearchItem) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(storeLink(item), forType: .string)
        hint = "已复制「\(item.trackName)」在\(StoreRegion.current.name)商店的链接"
    }

    /// 用 App Store 打开它在当前所选地区的商店页面
    private func openInAppStore(_ item: StoreSearchItem) {
        let name = StoreRegion.current.name
        guard let url = URL(string: "macappstore://" + storeLink(item)) else { return }
        NSWorkspace.shared.open(url)
        hint = "正在 App Store 里打开「\(item.trackName)」的\(name)商店页面"
    }

    private func storeLink(_ item: StoreSearchItem) -> String {
        "apps.apple.com/\(StoreRegion.current.code)/app/id\(item.trackId)"
    }

    @MainActor
    private func search() async {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        let cc = StoreRegion.current.code
        let name = StoreRegion.current.name
        searching = true
        hint = "正在查\(name)商店…"
        defer { searching = false }

        var comps = URLComponents(string: "https://itunes.apple.com/search")!
        comps.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "country", value: cc),
            URLQueryItem(name: "entity", value: "software"),
            URLQueryItem(name: "limit", value: "30"),
        ]
        guard let url = comps.url else { return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 20
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let decoded = try JSONDecoder().decode(StoreSearchResponse.self, from: data)
            results = decoded.results
            if results.isEmpty {
                hint = "\(name)商店里没找到「\(term)」"
            } else {
                hint = "\(name)商店里找到 \(results.count) 个「\(term)」的结果"
            }
        } catch {
            results = []
            hint = "查询失败：\(error.localizedDescription)"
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