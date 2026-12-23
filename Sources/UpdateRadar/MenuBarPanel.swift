import SwiftUI
import AppKit

/// 菜单栏面板：贴近系统 popover 的原生排版（小字号、紧凑行高、统一材质）
struct MenuBarPanel: View {
    @ObservedObject var engine: UpdateEngine
    @State private var hoveredID: AppUpdate.ID?

    private var previewUpdates: [AppUpdate] {
        Array(engine.updates.prefix(6))
    }

    private var installBusy: Bool {
        engine.installs.values.contains { !$0.finished }
    }

    private var subtitle: String {
        if engine.phase.isRunning {
            return engine.activity
        }
        if engine.updates.isEmpty {
            return "全部已是最新版本"
        }
        return "\(engine.updates.count) 个可更新 · \(engine.autoInstallableCount) 个可自动安装"
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            content
            footer
        }
        .frame(width: 360)
        .task { await engine.checkIfNeeded() }
    }

    // MARK: - 顶部

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("应用搭")
                    .font(.system(size: 13.5, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            Button {
                Task { await engine.checkAll() }
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 12, weight: .regular))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .disabled(engine.phase.isRunning)
            .help("重新检查")
        }
        .padding(.horizontal, 14)
        .padding(.top, 11)
        .padding(.bottom, 8)
    }

    // MARK: - 主体

    @ViewBuilder
    private var content: some View {
        if engine.phase.isRunning && engine.updates.isEmpty {
            checkingView
        } else if engine.updates.isEmpty {
            emptyView
        } else {
            listView
        }
    }

    private var checkingView: some View {
        VStack(spacing: 9) {
            if case .checking(let done, let total) = engine.phase {
                ProgressView(value: total > 0 ? Double(done) / Double(total) : 0)
                    .progressViewStyle(.linear)
                Text("正在核对 \(done) / \(total)")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
                    .controlSize(.small)
                Text(engine.activity)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity)
    }

    private var emptyView: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 22))
                .foregroundStyle(.green)
            Text("所有应用都是最新版本")
                .font(.system(size: 12))
            if let last = engine.lastCheck {
                Text("检查于 \(last.formatted(date: .omitted, time: .shortened))")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
    }

    private var listView: some View {
        VStack(spacing: 0) {
            ForEach(previewUpdates) { update in
                row(update)
            }

            if engine.updates.count > previewUpdates.count {
                Button {
                    openMainWindow()
                } label: {
                    Text("还有 \(engine.updates.count - previewUpdates.count) 个…")
                        .font(.system(size: 11))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(hoveredID == "more" ? 0.055 : 0))
                )
                .onHover { inside in hoveredID = inside ? "more" : nil }
                .padding(.bottom, 2)
            }
        }
        .padding(.horizontal, 7)
        .padding(.bottom, 4)
    }

    private func row(_ update: AppUpdate) -> some View {
        HStack(spacing: 9) {
            Image(nsImage: update.app.icon)
                .resizable()
                .frame(width: 28, height: 28)
                .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))

            VStack(alignment: .leading, spacing: 1) {
                Text(update.app.name)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Text("\(update.app.version) → \(update.latestVersion)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            trailing(for: update)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(hoveredID == update.id ? 0.055 : 0))
        )
        .contentShape(Rectangle())
        .onHover { inside in
            if inside {
                hoveredID = update.id
            } else if hoveredID == update.id {
                hoveredID = nil
            }
        }
    }

    @ViewBuilder
    private func trailing(for update: AppUpdate) -> some View {
        if let state = engine.installs[update.id], !state.finished {
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                Text(state.phase)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } else if let state = engine.installs[update.id], state.failed {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
                .help(state.message)
        } else if update.channel == .appStore, update.storeID != nil {
            Button("商店更新") {
                Installer.openAppStoreUpdates()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .buttonBorderShape(.capsule)
        } else if update.canAutoInstall {
            Button("更新") {
                Task { await engine.install(update) }
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .buttonBorderShape(.capsule)
        } else {
            Button("下载页") {
                if let page = update.pageURL, let url = URL(string: page) {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .buttonBorderShape(.capsule)
        }
    }

    // MARK: - 底部

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                openMainWindow()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 10.5))
                    Text("查看全部")
                        .font(.system(size: 11))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)

            Spacer(minLength: 6)

            if !engine.updates.isEmpty {
                Button {
                    Task { await engine.installAll() }
                } label: {
                    Label("全部更新", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .buttonBorderShape(.capsule)
                .disabled(engine.autoInstallableCount == 0 || installBusy)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .overlay(alignment: .top) { Divider().opacity(0.6) }
    }

    private func openMainWindow() {
        MainWindowController.shared.show(engine: engine)
    }
}
