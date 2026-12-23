import SwiftUI
import AppKit

struct RowModel: Identifiable {
    let app: InstalledApp
    let update: AppUpdate?
    var id: String { app.id }
}

enum FilterKind: String, CaseIterable, Identifiable, Hashable {
    case updates
    case auto
    case latest

    var id: String { rawValue }

    var title: String {
        switch self {
        case .updates: return "全部可更新"
        case .auto: return "可自动安装"
        case .latest: return "已是最新"
        }
    }

    var icon: String {
        switch self {
        case .updates: return "arrow.down.circle"
        case .auto: return "bolt"
        case .latest: return "checkmark.seal"
        }
    }
}

struct MainWindow: View {
    @ObservedObject var engine: UpdateEngine
    @State private var filter: FilterKind = .updates
    @State private var showLogs = false
    @Environment(\.controlActiveState) private var controlActiveState

    private var current: FilterKind { filter }

    private func count(_ kind: FilterKind) -> Int {
        switch kind {
        case .updates: return engine.updates.count
        case .auto: return engine.autoInstallableCount
        case .latest: return latestCount
        }
    }

    private var latestCount: Int {
        let updated = Set(engine.updates.map(\.id))
        return engine.allApps.filter { !updated.contains($0.id) }.count
    }

    private var rows: [RowModel] {
        var list: [RowModel]
        if current == .latest {
            let updated = Set(engine.updates.map(\.id))
            list = engine.allApps
                .filter { !updated.contains($0.id) }
                .map { RowModel(app: $0, update: nil) }
        } else {
            var pool = engine.updates
            switch current {
            case .auto: pool = pool.filter(\.canAutoInstall)
            default: break
            }
            list = pool.map { RowModel(app: $0.app, update: $0) }
        }

        let keyword = engine.searchText.trimmingCharacters(in: .whitespaces)
        if !keyword.isEmpty {
            list = list.filter {
                $0.app.name.localizedCaseInsensitiveContains(keyword)
                    || $0.app.bundleId.localizedCaseInsensitiveContains(keyword)
            }
        }
        return list
    }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detailView
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 900, minHeight: 580)
        .onReceive(NotificationCenter.default.publisher(for: .radarShowLogs)) { _ in
            showLogs = true
        }
        .sheet(isPresented: $showLogs) {
            LogSheet(logs: engine.logs)
        }
    }

    // MARK: - 侧边栏

    private var sidebar: some View {
        List(selection: $filter) {
            groupHeader("更新")
            sideRow(.updates)
            sideRow(.auto)
            groupHeader("状态")
            sideRow(.latest)
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 210, ideal: 232, max: 290)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                appHeader
                searchField
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            }
        }
    }

    @ViewBuilder
    private func sideRow(_ kind: FilterKind) -> some View {
        let n = count(kind)
        Group {
            if n > 0 {
                sideLabel(kind)
                    .badge(n)
                    .tag(kind)
            } else {
                sideLabel(kind)
                    .tag(kind)
            }
        }
    }

    private func groupHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.top, 14)
            .padding(.bottom, 1)
            .listRowSeparator(.hidden)
            .selectionDisabled()
    }

    private func iconColor(_ kind: FilterKind) -> AnyShapeStyle {
        if filter == kind {
            // 选中行：窗口为活动状态时系统把文字反白，图标随之反白，避免高亮底上看不见
            return controlActiveState == .key ? AnyShapeStyle(Color.white) : AnyShapeStyle(Color.accentColor)
        }
        return AnyShapeStyle(Color.accentColor)
    }

    private func sideLabel(_ kind: FilterKind) -> some View {
        HStack(spacing: 9) {
            Image(systemName: kind.icon)
                .font(.system(size: 15))
                .foregroundStyle(iconColor(kind))
                .frame(width: 22)
            Text(kind.title)
                .font(.system(size: 15))
        }
        .padding(.vertical, 4)
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("搜索应用", text: $engine.searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
            if !engine.searchText.isEmpty {
                Button {
                    engine.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .modifier(GlassCapsule())
    }

    private var appHeader: some View {
        HStack(spacing: 11) {
            BrandIcon(size: 40)
            Text("应用搭")
                .font(.system(size: 19.5, weight: .semibold))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }

    // MARK: - 详情

    private var detailView: some View {
        content
            .navigationTitle(current.title)
            .navigationSubtitle(subtitle)
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    if engine.phase.isRunning {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.regular)
                            Text(engine.activity)
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    } else {
                        Button {
                            Task { await engine.checkAll() }
                        } label: {
                            Label("重新检查", systemImage: "arrow.clockwise")
                        }
                        .controlSize(.large)
                        .help("重新检查所有应用的更新")

                        Button {
                            Task { await engine.installAll() }
                        } label: {
                            Label("全部更新", systemImage: "arrow.down.circle")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(engine.autoInstallableCount == 0
                                  || engine.installs.values.contains { !$0.finished })
                        .help("安装所有可自动更新的应用")
                    }
                }
            }
    }

    private var subtitle: String {
        if engine.phase.isRunning { return "正在检查更新…" }
        guard let last = engine.lastCheck else {
            return "已扫描 \(engine.allApps.count) 个应用"
        }
        let time = last.formatted(date: .omitted, time: .shortened)
        return "上次检查 \(time) · \(engine.updates.count) 个可更新"
    }

    @ViewBuilder
    private var content: some View {
        if engine.phase.isRunning && engine.updates.isEmpty && current != .latest {
            VStack(spacing: 14) {
                ProgressView()
                    .controlSize(.large)
                Text(engine.activity.isEmpty ? "正在检查更新…" : engine.activity)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                if case .checking(let done, let total) = engine.phase, total > 0 {
                    ProgressView(value: Double(done) / Double(total))
                        .progressViewStyle(.linear)
                        .frame(width: 220)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if rows.isEmpty {
            emptyState
        } else {
            List {
                ForEach(rows) { row in
                    AppRowView(row: row, engine: engine)
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if engine.updates.isEmpty {
            ContentUnavailableView {
                Label("全部应用都是最新版本", systemImage: "checkmark.seal")
            } description: {
                if let last = engine.lastCheck {
                    Text("检查于 \(last.formatted(date: .abbreviated, time: .shortened))")
                }
            }
        } else {
            ContentUnavailableView {
                Label("这个筛选下没有应用", systemImage: "line.3.horizontal.decrease.circle")
            }
        }
    }
}

struct AppRowView: View {
    let row: RowModel
    @ObservedObject var engine: UpdateEngine
    @State private var notesExpanded = false

    private var channelTitle: String {
        guard let update = row.update else { return "已是最新版本" }
        switch update.channel {
        case .appStore: return "App Store"
        case .homebrew: return "Homebrew"
        case .sparkle: return "官网直更"
        case .manual: return "需手动更新"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                Image(nsImage: row.app.icon)
                    .resizable()
                    .frame(width: 44, height: 44)

                VStack(alignment: .leading, spacing: 4) {
                    Text(row.app.name)
                        .font(.system(size: 15.5, weight: .semibold))
                        .lineLimit(1)
                    Text(channelTitle)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 16)

                versionText

                actionArea
                    .frame(width: 184, alignment: .trailing)
            }

            if let notes = row.update?.releaseNotes, !notes.isEmpty, notesExpanded {
                notesBlock(notes)
                    .padding(.leading, 52)
                    .padding(.top, 5)
            }
        }
        .padding(.vertical, 15)
        .contentShape(Rectangle())
        .contextMenu {
            if let notes = row.update?.releaseNotes, !notes.isEmpty {
                Button(notesExpanded ? "收起更新说明" : "查看更新说明") {
                    withAnimation(.easeInOut(duration: 0.15)) { notesExpanded.toggle() }
                }
                Divider()
            }
            if let page = row.update?.pageURL, let url = URL(string: page) {
                Button("打开官网页面") { NSWorkspace.shared.open(url) }
                Divider()
            }
            if row.update?.channel == .appStore {
                Button("不再检查 App Store 更新") { engine.skipAppStore = true }
                Divider()
            }
            Button("不再检查「\(row.app.name)」") { engine.ignore(app: row.app) }
        }
    }

    @ViewBuilder
    private var versionText: some View {
        if let update = row.update {
            HStack(spacing: 6) {
                Text(row.app.version)
                    .foregroundStyle(.secondary)
                Image(systemName: "arrow.right")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.quaternary)
                Text(update.latestVersion)
                    .fontWeight(.medium)
            }
            .font(.system(size: 13.5))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .frame(minWidth: 200, alignment: .trailing)
        } else {
            Text(row.app.version)
                .font(.system(size: 13.5))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .frame(minWidth: 200, alignment: .trailing)
        }
    }

    private func notesBlock(_ notes: String) -> some View {
        let text = notes
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "[\\n\\u{2028}]{2,}", with: "\n", options: .regularExpression)
        return Text(text)
            .font(.system(size: 12.5))
            .foregroundStyle(.secondary)
            .lineLimit(6)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }

    @ViewBuilder
    private var actionArea: some View {
        if let update = row.update {
            if let state = engine.installs[update.id] {
                if !state.finished {
                    HStack(spacing: 7) {
                        ProgressView(value: state.fraction ?? 0)
                            .progressViewStyle(.linear)
                            .frame(width: 60)
                        Text(state.phase)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                } else if state.failed {
                    HStack(spacing: 7) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.orange)
                            .help(state.message)
                        Button("重试") {
                            engine.installs[update.id] = nil
                            Task { await engine.install(update) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } else {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13.5))
                            .foregroundStyle(.green)
                        Text(state.phase)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            } else if update.channel == .appStore, update.storeID != nil {
                Button("前往商店") {
                    Installer.openAppStoreUpdates()
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .help(update.note ?? "打开 App Store 更新列表")
            } else if update.canAutoInstall {
                Button("更新") {
                    Task { await engine.install(update) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            } else {
                Button("下载页") {
                    if let page = update.pageURL, let url = URL(string: page) {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .help(update.note ?? "打开下载页面")
            }
        } else {
            Text("最新")
                .font(.system(size: 13))
                .foregroundStyle(.tertiary)
        }
    }
}

struct LogSheet: View {
    let logs: [String]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("更新日志")
                        .font(.system(size: 17, weight: .semibold))
                    Text("\(logs.count) 条记录")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("关闭") { dismiss() }
                    .buttonStyle(.bordered)
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(logs.enumerated()), id: \.offset) { index, line in
                            Text(line)
                                .font(.system(size: 11.5, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(index)
                        }
                    }
                    .padding(14)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                }
                .onAppear {
                    if !logs.isEmpty { proxy.scrollTo(logs.count - 1, anchor: .bottom) }
                }
            }
        }
        .frame(width: 760, height: 480)
    }
}
/// 侧边栏左上角的品牌图标：浅色 / 深色两套 PNG，跟随系统外观切换
struct BrandIcon: View {
    var size: CGFloat
    @Environment(\.colorScheme) private var colorScheme

    private var image: NSImage? {
        let name = colorScheme == .dark ? "AppIconDark" : "AppIconLight"
        if let url = Bundle.main.url(forResource: name, withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            return img
        }
        return NSApp.applicationIconImage
    }

    var body: some View {
        Image(nsImage: image ?? NSImage())
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous))
    }
}

/// 搜索框外观：macOS 26 起用系统原生 Liquid Glass，低版本退回超薄材质胶囊
private struct GlassCapsule: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular.interactive(), in: .capsule)
                .overlay(
                    Capsule().strokeBorder(
                        colorScheme == .dark ? Color.white.opacity(0.18) : Color.black.opacity(0.07),
                        lineWidth: 0.8
                    )
                )
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.quaternary, lineWidth: 0.8))
        }
    }
}
