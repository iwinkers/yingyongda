import SwiftUI
import AppKit

/// 「切换商店」：选择应用搭查询 App Store 时使用的地区。
/// 只影响应用搭自己的查询（版本 / 价格 / 商店链接），不切换账号、不改系统设置。
struct StorePage: View {
    @ObservedObject var engine: UpdateEngine
    @AppStorage(StoreRegion.key) private var regionCode = "cn"

    /// 切换后的即时反馈文字
    @State private var note: String?

    private var selected: StoreCountry {
        StoreRegion.country(code: regionCode) ?? StoreRegion.all[0]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                currentCard
                regionsCard
                systemCard
            }
            .padding(.horizontal, RowColumns.contentInset)
            .padding(.top, 6)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - 当前地区

    private var currentCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                regionChip(selected.chip, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("当前查询地区：\(selected.name)")
                        .font(.system(size: 16, weight: .semibold))
                    Text(selected.currencyText)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                Button {
                    note = nil
                    Task { await engine.checkAll() }
                } label: {
                    Text("用这个地区重新检查")
                        .font(.system(size: 13.5, weight: .medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .glassCard(radius: 9)
                }
                .buttonStyle(.plain)
                .disabled(engine.phase.isRunning)
                .opacity(engine.phase.isRunning ? 0.5 : 1)
            }

            Text("检查 App Store 应用的版本、开发者与商店链接时，都按这个地区查询。系统 App Store 本身的地区由 Apple 账户决定，这里不切换账号，也不修改任何系统设置。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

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

    // MARK: - 地区选择

    private var regionsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("选择地区")
                .font(.system(size: 15, weight: .semibold))
            Text("App Store 在不同地区上架的应用、价格和版本可能不同。切到别的地区，能查到只在该地区上架或更新的 App。")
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
        .help(isOn ? "应用搭正在按\(country.name)商店查询" : "切到\(country.name)商店查询")
    }

    // MARK: - 系统商店

    private var systemCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("系统 App Store")
                .font(.system(size: 15, weight: .semibold))

            HStack(spacing: 10) {
                Text("账户商店标识")
                    .font(.system(size: 13.5))
                Spacer(minLength: 8)
                Text(StoreRegion.systemStorefrontIdentifier ?? "未读到")
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            Text("这个标识由 Apple 账户所在地区决定，应用搭只读不改。要让系统 App Store 本身换成别的地区，只能在 App Store 里点左下角账户 →「账户设置」→「更改国家或地区」，需要同意新条款并绑定当地付款方式，Apple 没有提供只换显示地区、不动账户的开关。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                openAppStore()
            } label: {
                Text("打开 App Store")
                    .font(.system(size: 13.5, weight: .medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .glassCard(radius: 9)
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(radius: 12)
    }

    // MARK: - 交互

    private func choose(_ country: StoreCountry) {
        guard country.code != regionCode else { return }
        StoreRegion.set(country.code)
        note = "已切换到\(country.name)商店，正在按该地区重新检查…"
        Task { await engine.checkAll() }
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