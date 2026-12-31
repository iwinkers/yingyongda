import SwiftUI
import AppKit

extension Notification.Name {
    /// ⌘F：把焦点移到侧栏搜索框
    static let focusAppSearch = Notification.Name("app.focusAppSearch")
}

struct RowModel: Identifiable {
    let app: InstalledApp
    let update: AppUpdate?
    var id: String { app.id }
}

enum FilterKind: String, CaseIterable, Identifiable, Hashable {
    case updates
    case latest
    case uninstall
    case orphans
    case junk
    case space
    case health
    case installers
    case duplicates

    var id: String { rawValue }

    var title: String {
        switch self {
        case .updates: return "全部可更新"
        case .latest: return "已是最新"
        case .uninstall: return "应用程序"
        case .orphans: return "孤立文件"
        case .junk: return "系统垃圾"
        case .space: return "空间占用"
        case .health: return "应用体检"
        case .installers: return "安装器与备份"
        case .duplicates: return "重复项"
        }
    }

    var icon: String {
        switch self {
        case .updates: return "arrow.down.circle"
        case .latest: return "checkmark.seal"
        case .uninstall: return "square.grid.2x2"
        case .orphans: return "questionmark.folder"
        case .junk: return "trash"
        case .space: return "internaldrive"
        case .health: return "stethoscope"
        case .installers: return "shippingbox"
        case .duplicates: return "square.on.square"
        }
    }
}

/// 侧边栏分组：原生 List 的小标题把入口分类，组内顺序仍可拖动
enum SidebarGroup: String, CaseIterable {
    case apps
    case cleanup

    var title: String {
        switch self {
        case .apps: return "应用"
        case .cleanup: return "清理"
        }
    }

    func contains(_ kind: FilterKind) -> Bool {
        switch self {
        case .apps: return kind == .updates || kind == .latest
        case .cleanup: return [.orphans, .junk, .space, .health, .installers, .duplicates].contains(kind)
        }
    }
}

struct MainWindow: View {
    @ObservedObject var engine: UpdateEngine
    @State private var filter: FilterKind = MainWindow.initialFilter
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    /// 侧边栏顺序（可拖动调整，持久化到 UserDefaults）
    @AppStorage("sidebarOrder") private var sidebarOrder = "updates,latest"
    /// 侧边栏透明度：1 = 全透（只看桌面毛玻璃），0 = 完全实色挡住桌面
    @AppStorage(WindowAppearance.sidebarKey) private var sidebarTransparency: Double = 1

    /// 离屏渲染 / 调试时可用 `--filter uninstall` 指定打开的分组
    static var initialFilter: FilterKind {
        if let pending = pendingFilter { return pending }
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "--filter"), idx + 1 < args.count,
           let kind = FilterKind(rawValue: args[idx + 1]) {
            return kind == .uninstall ? .updates : kind
        }
        return .updates
    }
    /// 窗口还没建时先记下来，建好后直接落到这一页（点通知用）
    static var pendingFilter: FilterKind?

    @State private var showLogs = false
    /// 体检结果，侧栏计数和体检页共用一份
    @StateObject private var health = HealthChecker()
    @State private var uninstallTarget: InstalledApp?
    /// 点侧边栏版本号触发自身的更新检查：nil 时显示版本号，非 nil 时显示临时状态文字
    /// 详情区实际宽度：窄窗时收起「类型 / 开发者」两列，避免应用名被挤断
    @State private var detailWidth: CGFloat = 1200
    @FocusState private var searchFocused: Bool
    @State private var selfCheckStatus: String?
    /// 更新失败的原因（点行内警告图标时弹出来，操作列放不下整段文字）
    @State private var installFailure: String?
    @State private var selfChecking = false
    @Environment(\.controlActiveState) private var controlActiveState

    private var current: FilterKind { filter }

    private func count(_ kind: FilterKind) -> Int {
        switch kind {
        case .updates: return engine.updates.count
        case .latest: return latestCount
        case .uninstall: return engine.allApps.count
        case .health: return health.issues.count
        case .orphans, .junk, .space, .installers, .duplicates: return 0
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
                // 按上游当前版本发布时间倒序，越近越靠前；取不到再退回本地包时间，最后按名称兜底
                .sorted { a, b in
                    let da = engine.releaseDates[a.app.id] ?? a.app.modifiedDate ?? .distantPast
                    let db = engine.releaseDates[b.app.id] ?? b.app.modifiedDate ?? .distantPast
                    if da != db { return da > db }
                    return a.app.name.localizedStandardCompare(b.app.name) == .orderedAscending
                }
        } else {
            list = engine.updates.map { RowModel(app: $0.app, update: $0) }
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
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
        } detail: {
            detailView
        }
        .navigationSplitViewStyle(.balanced)
        .onReceive(NotificationCenter.default.publisher(for: .radarToggleSidebar)) { _ in
            withAnimation(.easeInOut(duration: 0.18)) {
                columnVisibility = columnVisibility == .detailOnly ? .all : .detailOnly
            }
        }
        .frame(minWidth: 900, minHeight: 580)
        .onReceive(NotificationCenter.default.publisher(for: .radarShowLogs)) { _ in
            showLogs = true
        }
        .onReceive(NotificationCenter.default.publisher(for: .radarOpenUpdates)) { _ in
            filter = .updates
        }
        .sheet(isPresented: $showLogs) {
            LogSheet(logs: engine.logs)
        }
        .sheet(item: $uninstallTarget) { app in
            UninstallSheet(app: app, engine: engine)
        }
        .alert("更新失败", isPresented: Binding(
            get: { installFailure != nil },
            set: { if !$0 { installFailure = nil } }
        ), presenting: installFailure) { _ in
            Button("好", role: .cancel) {}
        } message: { text in
            Text(text)
        }
    }

    // MARK: - 侧边栏

    private var sidebar: some View {
        ZStack {
            // 自己接管侧栏底色：系统 sidebar 材质不可调，换成
            // 「窗口毛玻璃 + 一层可调不透明度的窗口底色」，滑杆才有意义。
            SidebarGlass()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            Color(nsColor: .windowBackgroundColor)
                .opacity(1 - sidebarTransparency)
                .ignoresSafeArea()
                .allowsHitTesting(false)
            VStack(spacing: 0) {
                appHeader
                searchField
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                sidebarList
            }
        }
        .navigationSplitViewColumnWidth(246)
    }

    /// 列表单独一层，品牌区不再挂在滚动视图的 safeAreaInset 上，
    /// 避免列表出现滚动条 / 切页时把「应用搭」和红绿灯的间距带偏。
    private var sidebarList: some View {
        List(selection: $filter) {
            ForEach(SidebarGroup.allCases, id: \.self) { group in
                if !kinds(in: group).isEmpty {
                    Section {
                        ForEach(kinds(in: group), id: \.self) { kind in
                            sideRow(kind)
                        }
                        .onMove { source, destination in
                            move(group, from: source, to: destination)
                        }
                    } header: {
                        Text(group.title)
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .contentMargins(.top, 2, for: .scrollContent)
    }

    private func kinds(in group: SidebarGroup) -> [FilterKind] {
        orderedKinds.filter { group.contains($0) }
    }

    private func move(_ group: SidebarGroup, from source: IndexSet, to destination: Int) {
        var arr = kinds(in: group)
        arr.move(fromOffsets: source, toOffset: destination)
        var all: [FilterKind] = []
        for g in SidebarGroup.allCases {
            all += (g == group) ? arr : kinds(in: g)
        }
        sidebarOrder = all.map(\.rawValue).joined(separator: ",")
    }

    private var orderedKinds: [FilterKind] {
        let saved = sidebarOrder.split(separator: ",")
            .compactMap { FilterKind(rawValue: String($0)) }
        if saved.isEmpty { return FilterKind.allCases.filter { $0 != .uninstall } }
        var result = saved
        for kind in FilterKind.allCases where !result.contains(kind) {
            guard let idx = FilterKind.allCases.firstIndex(of: kind) else { continue }
            let following = FilterKind.allCases[(idx + 1)...].first { result.contains($0) }
            if let following, let pos = result.firstIndex(of: following) {
                result.insert(kind, at: pos)
            } else {
                result.append(kind)
            }
        }
        // 「应用程序」整页移除，不再出现在侧边栏
        return result.filter { $0 != .uninstall }
    }

    @ViewBuilder
    private func sideRow(_ kind: FilterKind) -> some View {
        sideLabel(kind)
            .tag(kind)
    }

    private func iconColor(_ kind: FilterKind) -> AnyShapeStyle {
        if filter == kind {
            // 选中行：窗口为活动状态时系统把文字反白，图标随之反白，避免高亮底上看不见
            return controlActiveState == .key ? AnyShapeStyle(Color.white) : AnyShapeStyle(Color.accentColor)
        }
        return AnyShapeStyle(Color.accentColor)
    }

    private func sideLabel(_ kind: FilterKind) -> some View {
        let n = count(kind)
        return HStack(spacing: 9) {
            Image(systemName: kind.icon)
                .font(.system(size: 15))
                .foregroundStyle(iconColor(kind))
                .frame(width: 22)
            Text(kind.title)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 6)
            if n > 0 {
                Text("\(n)")
                    .font(.system(size: 12.5))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.secondary.opacity(0.16)))
            }
        }
        .padding(.vertical, 7)
    }

    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("搜索应用", text: $engine.searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .focused($searchFocused)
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
        .onReceive(NotificationCenter.default.publisher(for: .focusAppSearch)) { _ in
            searchFocused = true
        }
    }

    private var appHeader: some View {
        HStack(spacing: 11) {
            Button {
                SettingsWindowController.shared.show(engine: engine)
            } label: {
                BrandIcon(size: 40)
                    .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            }
            .buttonStyle(.plain)
            .focusable(false)
            .onHover { inside in
                if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
            }
            .help("点按打开设置")
            VStack(alignment: .leading, spacing: 2) {
                Text("应用搭")
                    .font(.system(size: 19.5, weight: .semibold))
                if !appVersionText.isEmpty {
                    Button {
                        Task { await runSelfCheck() }
                    } label: {
                        Text(selfCheckStatus ?? appVersionText)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .disabled(selfChecking)
                    .onHover { inside in
                        if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                    }
                    .help("点击检查「应用搭」自身更新")
                }
            }
            .frame(minHeight: 40)
            Spacer(minLength: 0)
            SidebarRefreshButton(engine: engine)
        }
        .padding(.horizontal, 14)
        .padding(.top, -5)
        .padding(.bottom, 8)
    }

    private var appVersionText: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        if short.isEmpty { return build.isEmpty ? "" : build }
        return build.isEmpty ? short : "\(short) (\(build))"
    }

    /// 点侧边栏版本号：检查「应用搭」自身是否有新版本，按需下载安装
    @MainActor
    private func runSelfCheck() async {
        guard !selfChecking else { return }
        selfChecking = true
        selfCheckStatus = "正在检查…"
        let result = await SelfUpdate.check()

        switch result {
        case .newer(let version, let hasPackage):
            guard hasPackage, let info = SelfUpdate.pendingRelease else {
                selfCheckStatus = "发现 \(version)（无安装包）"
                break
            }
            selfCheckStatus = "发现 \(version)"
            let alert = NSAlert()
            alert.messageText = "发现新版本 \(version)"
            alert.informativeText = "当前的 \(SelfUpdate.currentVersion) 可以更新到 \(version)，是否立即下载安装？安装完成后「应用搭」会重新打开。"
            alert.addButton(withTitle: "立即更新")
            alert.addButton(withTitle: "稍后")
            if alert.runModal() == .alertFirstButtonReturn {
                do {
                    engine.appendLog("开始更新应用搭自身到 \(version)")
                    try await SelfUpdate.install(info) { phase in
                        Task { @MainActor in self.selfCheckStatus = phase }
                    }
                    engine.appendLog("应用搭 \(version) 已就绪，正在重启")
                    selfChecking = false
                    NSApp.terminate(nil)
                    return
                } catch {
                    selfCheckStatus = "更新失败"
                    engine.appendLog("应用搭自更新失败：\(error.localizedDescription)")
                }
            }
        case .upToDate:
            selfCheckStatus = "已是最新"
        case .noRelease:
            selfCheckStatus = "暂无发布版本"
        case .failed(let message):
            selfCheckStatus = "检查失败"
            engine.appendLog("检查应用搭更新失败：\(message)")
        }

        selfChecking = false
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        withAnimation(.easeInOut(duration: 0.15)) { selfCheckStatus = nil }
    }

    // MARK: - 详情

    private var detailView: some View {
        VStack(alignment: .leading, spacing: 0) {
            pageHeader
            if current == .uninstall {
                uninstallPage
            } else if current == .orphans {
                CleanListPage(hint: "正在查找已卸载应用留下的文件…",
                              loader: { Cleanup.orphans() })
            } else if current == .installers {
                CleanListPage(hint: "正在查找安装包与旧版本备份…",
                              loader: { Cleanup.installersAndBackups() })
            } else if current == .duplicates {
                DuplicatePage()
            } else if current == .junk {
                JunkPage()
            } else if current == .health {
                HealthPage(checker: health)
            } else if current == .space {
                SpacePage()
            } else {
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .task(id: proxy.size.width) { detailWidth = proxy.size.width }
                }
            )
            // 主内容区始终铺自己的底色：窗口透明时只有侧栏透桌面，正文不会和壁纸叠在一起
            .background(Color(nsColor: .windowBackgroundColor))
            // 空间占用页的竖分隔线画在整页之上（含页头段），保证从上到下一条线画全
            .overlay(alignment: .topLeading) {
                if current == .space {
                    Rectangle()
                        .fill(Color(nsColor: .separatorColor))
                        .frame(width: 1)
                        .frame(maxHeight: .infinity)
                        // 一直顶到窗口最上沿（穿过标题栏那一段），与侧边栏分隔线等高
                        .ignoresSafeArea(.container, edges: .top)
                        .offset(x: 380)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    // 每个页面都保留一个工具栏项，让标题栏高度恒定，红绿灯与品牌区不会随切页跳动
                    Color.clear
                        .frame(width: 24, height: 24)
                        .accessibilityHidden(true)
                }
            }
    }

    private var subtitle: String {
        if current == .uninstall {
            let keyword = engine.searchText.trimmingCharacters(in: .whitespaces)
            return keyword.isEmpty
                ? "共 \(engine.allApps.count) 个应用"
                : "找到 \(uninstallApps.count) 个应用"
        }
        if current == .orphans { return "已卸载应用残留的支持文件、缓存、偏好与容器" }
        if current == .junk { return "应用缓存、日志、废纸篓与开发者文件，可一键清理" }
        if current == .space { return "磁盘与分类占用概览，点开可看位置与释放方式" }
        if current == .health { return "查架构、体积、签名、重复安装与长期未更新的应用" }
        if current == .installers { return "本机残留的安装包与应用旧版本备份" }
        if current == .duplicates { return "内容完全相同的文件，每组列出全部位置，比较后再决定删哪一份" }
        if engine.phase.isRunning { return "正在检查更新…" }
        guard let last = engine.lastCheck else {
            return "已扫描 \(engine.allApps.count) 个应用"
        }
        let time = last.formatted(date: .omitted, time: .shortened)
        return "上次检查 \(time)"
    }

    /// 自绘页面标题：系统大标题字号不可调，这里按需要放大、拉开行距
    private var pageHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(current.title)
                .font(.system(size: 28, weight: .semibold))
            Text(subtitle)
                .font(.system(size: 14.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 20)
        .padding(.top, -19)
        .padding(.bottom, 2)
    }

    @ViewBuilder
    private var content: some View {
        if rows.isEmpty {
            emptyState
        } else {
            VStack(spacing: 0) {
                if current == .updates {
                    BatchBar(engine: engine)
                }
                // 表头和行都放在同一个 ScrollView 的宽度基准里：行不经过 List 的系统内缩，
                // 表头也吃同一份滚动条宽度，两边 padding 都是 contentInset，列才逐列对得上
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ListHeaderRow(showKind: detailWidth >= 760, showDeveloper: detailWidth >= 880,
                                      showSelect: current == .updates,
                                      showAction: current == .updates)
                        ForEach(rows) { row in
                            AppRowView(row: row, engine: engine,
                                       showKind: detailWidth >= 760, showDeveloper: detailWidth >= 880,
                                       showSelect: current == .updates,
                                       showAction: current == .updates,
                                       onShowFailure: { installFailure = $0 })
                                .padding(.vertical, 8)
                                .padding(.horizontal, RowColumns.contentInset)
                        }
                    }
                    .padding(.bottom, 10)
                }
                .scrollContentBackground(.hidden)
            }
        }
    }

    // MARK: - 卸载页

    private var uninstallApps: [InstalledApp] {
        let keyword = engine.searchText.trimmingCharacters(in: .whitespaces)
        guard !keyword.isEmpty else { return engine.allApps }
        return engine.allApps.filter {
            $0.name.localizedCaseInsensitiveContains(keyword)
                || $0.bundleId.localizedCaseInsensitiveContains(keyword)
        }
    }

    @ViewBuilder
    private var uninstallPage: some View {
        if engine.allApps.isEmpty {
            ContentUnavailableView {
                Label("还没有扫描到应用", systemImage: "trash")
            } description: {
                Text("先到「全部可更新」里重新检查一次")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if uninstallApps.isEmpty {
            ContentUnavailableView {
                Label("没有匹配的应用", systemImage: "magnifyingglass")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(uninstallApps) { app in
                    UninstallRow(app: app, ownBundleId: Bundle.main.bundleIdentifier) {
                        uninstallTarget = app
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .contentMargins(.trailing, 18, for: .scrollContent)
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if engine.phase.isRunning {
            ContentUnavailableView {
                Label("正在检查更新…", systemImage: "arrow.clockwise")
            }
        } else if engine.updates.isEmpty {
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

/// 列表的列宽：表头和数据行共用一套，保证上下对齐
enum RowColumns {
    /// 勾选列：只在「全部可更新」里出现
    static let select: CGFloat = 26
    static let icon: CGFloat = 44
    static let kind: CGFloat = 78
    static let developer: CGFloat = 230
    static let version: CGFloat = 156
    static let action: CGFloat = 112
    static let gap: CGFloat = 14

    /// 表头与数据行共用的水平内缩。
    /// 行的 listRowInsets 归零、系统内缩用 contentMargins 清零，内缩改由这里统一给，
    /// 表头在 List 外面也加同一份，两者可用宽度完全相同，列才对得上
    static let contentInset: CGFloat = 20
}

/// 多选更新条：勾选若干应用后串行更新，显示「第几个 / 共几个」
struct BatchBar: View {
    @ObservedObject var engine: UpdateEngine

    private var pickedCount: Int {
        engine.updates.filter { engine.selected.contains($0.id) && $0.canAutoInstall }.count
    }

    private var installableCount: Int {
        engine.updates.filter { $0.canAutoInstall }.count
    }

    var body: some View {
        HStack(spacing: 14) {
            if engine.batchActive {
                ProgressView(value: Double(engine.batchIndex), total: Double(max(engine.batchTotal, 1)))
                    .progressViewStyle(.linear)
                    .frame(width: 132)
                Text("正在更新 \(engine.batchIndex)/\(engine.batchTotal)")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            } else if pickedCount > 0 {
                Text("已选 \(pickedCount) 项")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Button("更新选中项") {
                    Task { await engine.installSelected() }
                }
                .appProminentButton()
                .controlSize(.large)
            } else {
                Text(installableCount > 0
                     ? "勾选左侧圆圈，可多个应用一起排队更新"
                     : "当前没有能一键更新的应用")
                    .font(.system(size: 14))
                    .foregroundStyle(.tertiary)
            }

            Spacer()

            if !engine.batchActive {
                if pickedCount > 0 {
                    Button("取消勾选") { engine.clearSelection() }
                        .appButton()
                        .controlSize(.large)
                } else if installableCount > 0 {
                    Button("全选可更新") { engine.selectAllInstallable() }
                        .appButton()
                        .controlSize(.large)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
        .appGlassBar(radius: 13)
        .padding(.horizontal, RowColumns.contentInset)
        .padding(.top, 10)
        .padding(.bottom, 10)
    }
}

/// 列表表头：名称 / 类型 / 开发者 / 版本 / 操作
struct ListHeaderRow: View {
    var showKind: Bool = true
    var showDeveloper: Bool = true
    var showSelect: Bool = false
    var showAction: Bool = true

    var body: some View {
        HStack(spacing: RowColumns.gap) {
            if showSelect {
                Color.clear.frame(width: RowColumns.select, height: 1)
            }
            Color.clear.frame(width: RowColumns.icon, height: 1)
            Text("名称")
                .frame(maxWidth: .infinity, alignment: .leading)
            if showKind {
                Text("类型")
                    .frame(width: RowColumns.kind, alignment: .center)
            }
            if showDeveloper {
                Text("开发者")
                    .frame(width: RowColumns.developer, alignment: .center)
            }
            Text("版本")
                .frame(width: RowColumns.version, alignment: .center)
            if showAction {
                Text("操作")
                    .frame(width: RowColumns.action, alignment: .center)
            }
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, RowColumns.contentInset)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(height: 1)
                .allowsHitTesting(false)
        }
    }
}

struct AppRowView: View {
    let row: RowModel
    @ObservedObject var engine: UpdateEngine
    var showKind: Bool = true
    var showDeveloper: Bool = true
    var showSelect: Bool = false
    var showAction: Bool = true
    /// 更新失败时把完整原因交给主窗口弹窗（操作列放不下整段文字）
    var onShowFailure: (String) -> Void = { _ in }
    // 离屏渲染时可以默认展开说明（RENDER_EXPAND_NOTES=1），真实运行一直是收起
    @State private var notesExpanded = ProcessInfo.processInfo.environment["RENDER_EXPAND_NOTES"] == "1"
    @State private var hovering = false

    /// 有更新时显示这条更新从哪来；已在最新的应用不再重复写「已是最新版本」
    private var channelTitle: String? {
        guard let update = row.update else { return nil }
        switch update.channel {
        case .appStore: return "App Store"
        case .homebrew: return "Homebrew"
        case .sparkle: return "官网直更"
        case .github: return "GitHub 发布"
        case .manual: return "需手动更新"
        }
    }

    /// 开发者列：取不到就留空
    private var developerText: String? {
        guard let raw = engine.developers[row.app.id], !raw.isEmpty else { return nil }
        return raw
    }

    /// 类型列：通用 / Apple 芯片 / Intel / iOS
    private var kindText: String? {
        AppKind.describe(row.app.path)
    }

    /// 安装包大小（取不到为 nil）
    private var metaSize: String? {
        guard let bytes = row.update?.displayBytes else { return nil }
        return SizeText.of(bytes)
    }

    /// 版本发布日期（取不到为 nil）
    private var metaDate: String? {
        guard let date = row.update?.releasedAt ?? engine.releaseDates[row.app.id] else { return nil }
        return DateText.short(date)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: RowColumns.gap) {
                if showSelect {
                    selectBox
                        .frame(width: RowColumns.select, alignment: .leading)
                }

                Image(nsImage: row.app.icon)
                    .resizable()
                    .frame(width: RowColumns.icon, height: RowColumns.icon)

                VStack(alignment: .leading, spacing: 3) {
                    Text(row.app.name)
                        .font(.system(size: 17, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let title = channelTitle {
                        HStack(spacing: 9) {
                            Text(title)
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            if row.update?.releaseNotes?.isEmpty == false {
                                // 显式「更新说明」入口，不必右键也能展开
                                Button {
                                    withAnimation(.easeInOut(duration: 0.15)) { notesExpanded.toggle() }
                                } label: {
                                    HStack(spacing: 3) {
                                        Text(notesExpanded ? "收起说明" : "更新说明")
                                        Image(systemName: notesExpanded ? "chevron.up" : "chevron.down")
                                            .font(.system(size: 9, weight: .semibold))
                                    }
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(Color.accentColor)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .focusable(false)
                                .help(notesExpanded ? "收起这次的更新内容" : "看看这个版本改了什么")
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if showKind {
                    Text(kindText ?? "—")
                        .font(.system(size: 13))
                        .foregroundStyle(kindText == nil ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                        .frame(width: RowColumns.kind, alignment: .center)
                }

                if showDeveloper {
                    // 名字长就折成两行，仍以列框居中；两行高度（约 32pt）低于图标区，不会把行撑高
                    Text(developerText ?? "—")
                        .font(.system(size: 13))
                        .foregroundStyle(developerText == nil ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.secondary))
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: RowColumns.developer, alignment: .center)
                        .help(developerText ?? "取不到开发者信息")
                }

                versionText
                    .frame(width: RowColumns.version, alignment: .center)

                if showAction {
                    actionArea
                        .frame(width: RowColumns.action, alignment: .center)
                }
            }

            if let notes = row.update?.releaseNotes, !notes.isEmpty, notesExpanded {
                notesBlock(notes)
                    .padding(.leading, 52)
                    .padding(.top, 5)
            }
        }
        // 没有更新说明这一行时，把行高压回图标高度，避免整页看着空荡荡
        .padding(.vertical, row.update == nil ? 10 : 16)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(hovering && !notesExpanded ? 0.04 : 0))
                .padding(.horizontal, -8)
        )
        .onHover { hovering = $0 }
        .overlay(alignment: .bottom) {
            // 行分隔线自己画：List 自带 separator 会横跨到行外，和表头的分隔线对不齐
            Rectangle()
                .fill(Color(nsColor: .separatorColor))
                .frame(height: 1)
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("打开「\(row.app.name)」") {
                NSWorkspace.shared.open(row.app.path)
            }
            Divider()
            if let notes = row.update?.releaseNotes, !notes.isEmpty {
                Button(notesExpanded ? "收起更新说明" : "查看更新说明") {
                    withAnimation(.easeInOut(duration: 0.15)) { notesExpanded.toggle() }
                }
                Divider()
            }
            if let page = row.update?.pageURL, let url = URL(string: page) {
                Button("打开官网页面") { NSWorkspace.shared.open(url) }
            }
            if let dl = row.update?.downloadURL, let url = URL(string: dl) {
                Button("打开下载页") { NSWorkspace.shared.open(url) }
            }
            if row.update?.pageURL != nil || row.update?.downloadURL != nil {
                Divider()
            }
            if row.update?.channel == .appStore {
                Button("不再检查 App Store 更新") { engine.skipAppStore = true }
                Divider()
            }
            Button("不再检查「\(row.app.name)」") { engine.ignore(app: row.app) }
        }
    }

    /// 勾选框：能一键更新的才可勾，其余留空占位保持列对齐
    @ViewBuilder
    private var selectBox: some View {
        if let update = row.update, update.canAutoInstall, engine.installs[update.id] == nil {
            let on = engine.isSelected(update)
            Button {
                engine.toggleSelect(update)
            } label: {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 16))
                    .foregroundStyle(on ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help(on ? "取消勾选" : "勾选后与其他应用一起更新")
        } else {
            Color.clear.frame(width: 16, height: 16)
        }
    }

    @ViewBuilder
    private var versionText: some View {
        VStack(alignment: .center, spacing: 4) {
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
                .font(.system(size: 14))
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.middle)
                .help("\(row.app.version) → \(update.latestVersion)")
            } else {
                Text(row.app.version)
                    .font(.system(size: 14))
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            if let size = metaSize {
                Text(size)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            if let date = metaDate {
                Text(date)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .lineLimit(1)
    }

    private func notesBlock(_ notes: String) -> some View {
        ReleaseNotesView(text: notes)
            .padding(.leading, 52)
            .padding(.trailing, 6)
            .padding(.top, 9)
            .padding(.bottom, 3)
    }

    /// 更新说明正文：按 Markdown 常见写法轻度排版（标题 / 项目符号 / 段落），
/// 字号放大到 14pt、行距放宽，避免一坨灰字挤在一起看不清
struct ReleaseNotesView: View {
    let text: String

    private enum Block {
        case heading(String)
        case bullet(String)
        case paragraph(String)
    }

    private var blocks: [Block] {
        var result: [Block] = []
        var paragraph: [String] = []
        func flush() {
            guard !paragraph.isEmpty else { return }
            result.append(.paragraph(paragraph.joined(separator: "\n")))
            paragraph.removeAll()
        }
        let normalized = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n")

        for raw in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flush(); continue }
            if line.hasPrefix("#") {
                let title = line.replacingOccurrences(of: "^#{1,6}\\s*", with: "", options: .regularExpression)
                if !title.isEmpty {
                    flush()
                    result.append(.heading(title))
                    continue
                }
            }
            if let body = bulletBody(line) {
                flush()
                result.append(.bullet(body))
                continue
            }
            if isVersionLine(line) {
                flush()
                result.append(.heading(line))
                continue
            }
            paragraph.append(line)
        }
        flush()
        return result
    }

    private func bulletBody(_ line: String) -> String? {
        for mark in ["•", "・", "·", "- ", "* "] where line.hasPrefix(mark) {
            return String(line.dropFirst(mark.count)).trimmingCharacters(in: .whitespaces)
        }
        return nil
    }

    /// 「1.76.7: 改了什么」这类版本号开头的行当小标题
    private func isVersionLine(_ line: String) -> Bool {
        line.range(of: "^v?\\d+(\\.\\d+)+[:：]", options: .regularExpression) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let title):
                    Text(title)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                case .bullet(let body):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text(body)
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                            .lineSpacing(4)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                case .paragraph(let body):
                    Text(body)
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }
}

@ViewBuilder
    private var actionArea: some View {
        if let update = row.update {
            if let state = engine.installs[update.id] {
                if !state.finished {
                    // 操作列只有 112pt：进度条 + 取消图标，不再塞状态文字，否则会被压成「正…」
                    HStack(spacing: 7) {
                        ProgressView(value: state.fraction ?? 0)
                            .progressViewStyle(.linear)
                            .frame(width: 66)
                        Button {
                            engine.cancel(update)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 15))
                                .foregroundStyle(.secondary)
                                .frame(width: 18, height: 18)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .help("取消")
                    }
                    .help(state.phase)
                } else if state.failed {
                    // 操作列只有 112pt：不再把长长的失败原因塞进来（会被压成「解包…」），
                    // 只放一个可点的警告图标 + 重试，完整原因点开看
                    HStack(spacing: 7) {
                        Button {
                            onShowFailure(state.message.isEmpty ? "更新失败，没有更多信息" : state.message)
                        } label: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(.orange)
                                .frame(width: 20, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focusable(false)
                        .help("更新失败，点开看原因")
                        Button("重试") {
                            engine.installs[update.id] = nil
                            Task { await engine.install(update) }
                        }
                        .appButton()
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
                .appButton()
                .controlSize(.large)
                .help(update.note ?? "打开 App Store 更新列表")
            } else if update.canAutoInstall {
                Button("更新") {
                    Task { await engine.install(update) }
                }
                .appProminentButton()
                .controlSize(.large)
            } else {
                Button("下载页") {
                    if let page = update.pageURL, let url = URL(string: page) {
                        NSWorkspace.shared.open(url)
                    }
                }
                .appButton()
                .controlSize(.large)
                .help(update.note ?? "打开下载页面")
            }
        } else {
            Text("最新")
                .font(.system(size: 13.5))
                .foregroundStyle(.tertiary)
        }
    }
}

/// 卸载页里的一行：应用 + 版本 + 卸载按钮
struct UninstallRow: View {
    let app: InstalledApp
    let ownBundleId: String?
    var onUninstall: () -> Void

    private var isSelf: Bool {
        guard let own = ownBundleId else { return false }
        return app.bundleId == own
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: app.icon)
                .resizable()
                .frame(width: 44, height: 44)

            VStack(alignment: .leading, spacing: 4) {
                Text(app.name)
                    .font(.system(size: 15.5, weight: .semibold))
                    .lineLimit(1)
                Text(app.bundleId.isEmpty ? app.path.path : app.bundleId)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 16)

            Text(app.version)
                .font(.system(size: 13.5))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .frame(width: 88, alignment: .trailing)

            Button("卸载…") { onUninstall() }
                .appButton()
                .controlSize(.large)
                .disabled(isSelf)
                .help(isSelf ? "应用搭正在运行，不能卸载自己" : "卸载并清理残留")
                .frame(width: 84, alignment: .trailing)
        }
        .padding(.vertical, 13)
        .contentShape(Rectangle())
    }
}

/// 卸载确认面板：列出会被删除的每一项，确认后执行干净卸载
struct UninstallSheet: View {
    let app: InstalledApp
    @ObservedObject var engine: UpdateEngine
    @Environment(\.dismiss) private var dismiss

    @State private var items: [UninstallItem] = []
    /// 离屏渲染时直接注入计划，避免依赖 onAppear
    var initialItems: [UninstallItem] = []
    @State private var running = false
    @State private var status = ""
    @State private var report: UninstallReport?

    private var adminCount: Int { items.filter(\.needsAdmin).count }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if let report {
                resultView(report)
            } else {
                planView
            }
            Divider()
            footer
        }
        .frame(width: 680, height: 580)
        .onAppear {
            if items.isEmpty {
                items = initialItems.isEmpty ? Uninstaller.plan(for: app) : initialItems
            }
        }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(nsImage: app.icon)
                .resizable()
                .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 4) {
                Text(report == nil ? "卸载「\(app.name)」" : "「\(app.name)」已卸载")
                    .font(.system(size: 17.5, weight: .semibold))
                Text(report == nil
                     ? "将删除应用本体、应用数据、缓存、偏好设置、容器与后台项"
                     : "残留已清理")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
    }

    private var planView: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(items) { item in
                        HStack(alignment: .firstTextBaseline, spacing: 11) {
                            Image(systemName: item.needsAdmin ? "lock.shield" : "doc")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .frame(width: 20)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.label)
                                    .font(.system(size: 13.5, weight: .medium))
                                Text(item.path)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .textSelection(.enabled)
                            }
                            Spacer(minLength: 8)
                            if item.needsAdmin {
                                Text("需管理员")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 9)
                    }
                }
                .padding(.vertical, 6)
            }
        }
    }

    private func resultView(_ report: UninstallReport) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: report.succeeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(report.succeeded ? Color.green : Color.orange)
                        Text("已删除 \(report.removed.count) 项\(report.failed.isEmpty ? "" : "，\(report.failed.count) 项未完成")")
                            .font(.system(size: 14, weight: .medium))
                    }
                    if !report.failed.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(report.failed, id: \.self) { line in
                                Text(line)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                    ForEach(report.notes, id: \.self) { note in
                        Text(note)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if running {
                ProgressView()
                    .controlSize(.small)
                Text(status)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else if report == nil {
                VStack(alignment: .leading, spacing: 2) {
                    Text("共 \(items.count) 项 · 删除后无法恢复")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                    if adminCount > 0 {
                        Text("其中 \(adminCount) 项系统级残留需输入一次管理员密码")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            Spacer(minLength: 0)
            if report != nil {
                Button("完成") { dismiss() }
                    .appProminentButton()
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("取消") { dismiss() }
                    .controlSize(.large)
                    .disabled(running)
                Button("卸载") { start() }
                    .appProminentButton()
                    .tint(.red)
                    .controlSize(.large)
                    .disabled(running || items.isEmpty)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func start() {
        guard !running else { return }
        running = true
        status = "准备卸载…"
        Task {
            let result = await Uninstaller.uninstall(app: app, items: items) { line in
                Task { @MainActor in status = line }
            }
            await MainActor.run {
                report = result
                running = false
                engine.forget(app: app)
            }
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
                    .appButton()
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

    private static var trimmedCache: [String: NSImage] = [:]
    private static var fallbackTrimmed: NSImage?

    private var image: NSImage? {
        let name = colorScheme == .dark ? "AppIconDark" : "AppIconLight"
        if let cached = Self.trimmedCache[name] { return cached }
        if let url = Bundle.main.url(forResource: name, withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            let trimmed = img.trimmingTransparentBorder()
            Self.trimmedCache[name] = trimmed
            return trimmed
        }
        if Self.fallbackTrimmed == nil {
            Self.fallbackTrimmed = NSApp.applicationIconImage?.trimmingTransparentBorder()
        }
        return Self.fallbackTrimmed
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

private extension NSImage {
    /// 裁掉四周完全透明的边距，使不透明内容紧贴显示框；扫不到内容或无 alpha 时原样返回。
    func trimmingTransparentBorder() -> NSImage {
        guard let cg = cgImage(forProposedRect: nil, context: nil, hints: nil) else { return self }
        let w = cg.width, h = cg.height
        guard w > 0, h > 0,
              let provider = cg.dataProvider,
              let data = provider.data,
              let base = CFDataGetBytePtr(data) else { return self }
        let bpp = cg.bitsPerPixel / 8
        let stride = cg.bytesPerRow
        let hasAlpha = cg.bitsPerPixel > 24
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            let row = base.advanced(by: y * stride)
            for x in 0..<w {
                let px = row.advanced(by: x * bpp)
                let alpha: UInt8 = hasAlpha ? px[bpp - 1] : 255
                if alpha > 8 {
                    minX = min(minX, x); maxX = max(maxX, x)
                    minY = min(minY, y); maxY = max(maxY, y)
                }
            }
        }
        guard maxX >= minX, maxY >= minY else { return self }
        let crop = CGRect(x: minX, y: h - maxY - 1, width: maxX - minX + 1, height: maxY - minY + 1)
        guard let cropped = cg.cropping(to: crop) else { return self }
        return NSImage(cgImage: cropped, size: NSSize(width: cropped.width, height: cropped.height))
    }
}

/// 侧栏毛玻璃：采样窗口背后的桌面
/// 侧边栏品牌区右侧的刷新按钮：与会计助手、市井同一套品牌区图标写法——
/// 纯 SF Symbol、secondary 色、无圆形背景/填充/描边，15pt medium、24×24 命中区。
private struct SidebarRefreshButton: View {
    @ObservedObject var engine: UpdateEngine
    @State private var angle: Double = 0

    private var running: Bool { engine.phase.isRunning }

    var body: some View {
        Button {
            guard !running else { return }
            angle += 360
            Task { await engine.checkAll() }
        } label: {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(angle))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .disabled(running)
        .opacity(running ? 0.5 : 1)
        .animation(.timingCurve(0.28, 0, 0.2, 1, duration: 0.42), value: angle)
        .onHover { inside in
            if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
        .help(running ? "正在检查…" : "立即检查应用更新")
    }
}

private struct SidebarGlass: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .underWindowBackground
        v.blendingMode = .behindWindow
        v.state = .active
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.material = .underWindowBackground
        v.blendingMode = .behindWindow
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
