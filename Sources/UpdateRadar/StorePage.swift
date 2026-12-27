import SwiftUI
import AppKit

/// 「切换商店」：选择应用搭查询 App Store 时使用的地区（版本 / 价格 / 商店链接）。
/// 这台 Mac 的 App Store 商店由 Apple 账户决定，本地改不了，这里也不去改系统设置。
struct StorePage: View {
    @ObservedObject var engine: UpdateEngine
    @AppStorage(StoreRegion.key) private var regionCode = "cn"

    /// 切换后的即时反馈文字
    @State private var note: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                regionsCard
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
            Text("选哪个地区，应用搭就按那个地区的 App Store 目录查版本、价格和商店链接。只影响应用搭自己的查询，不改这台 Mac 的 App Store 商店 —— 商店跟着 Apple 账户走，系统没有只改商店显示的开关。")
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
        .help(isOn ? "应用搭正在按\(country.name)商店查询" : "按\(country.name)商店查询")
    }

    // MARK: - 这台 Mac 的 App Store

    private var systemCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("这台 Mac 的 App Store")
                .font(.system(size: 15, weight: .semibold))

            HStack(spacing: 10) {
                Text("Apple 账户所在地区")
                    .font(.system(size: 13.5))
                Spacer(minLength: 8)
                if let name = StoreRegion.appStoreLiveName ?? StoreRegion.systemStorefrontName {
                    Text(name)
                        .font(.system(size: 13.5, weight: .medium))
                } else {
                    Text("未读到")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
            }

            Text("App Store 打开的是账户所在地区的商店，这一点应用搭改不了，也不去改你的系统设置。要换商店只有两条路：App Store 里点左下角账户 →「账户设置」→「更改国家或地区」，或用另一个地区的 Apple ID 重新登录。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button {
                    openAppStore()
                } label: {
                    Text("打开 App Store")
                        .font(.system(size: 13.5, weight: .medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .frame(minWidth: 132)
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
        StoreRegion.set(country.code)
        note = "已记下\(country.name)：之后按\(country.name)商店查版本、价格和商店链接。"
    }

    private func openAppStore() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/App Store.app"))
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