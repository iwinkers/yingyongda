import SwiftUI
import AppKit

/// 系统垃圾清理：按类别勾选，缓存与日志进废纸篓，废纸篓项永久删除
struct JunkPage: View {
    @State private var categories: [Cleanup.JunkCategory] = []
    @State private var selected = Set<String>()
    @State private var scanning = false
    @State private var confirmPurge = false
    @State private var message: String?
    @State private var showMessage = false

    private var chosen: [Cleanup.JunkCategory] { categories.filter { selected.contains($0.id) } }
    private var chosenSize: Int64 { chosen.reduce(0) { $0 + $1.size } }
    private var totalSize: Int64 { categories.reduce(0) { $0 + $1.size } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                if scanning {
                    ProgressView().controlSize(.small)
                    Text("正在统计可清理的空间…")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                } else if categories.isEmpty {
                    Text("没有可清理的项目")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                } else {
                    Text("可清理 \(Cleanup.humanSize(totalSize)) · 共 \(categories.count) 类")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                GlassActionBar {
                    GlassActionSegment(title: scanning ? "扫描中…" : "重新扫描", enabled: !scanning) {
                        scan()
                    }
                    GlassActionDivider()
                    GlassActionSegment(
                        title: chosen.isEmpty
                            ? "清理"
                            : "清理（\(chosen.count) 类 · \(Cleanup.humanSize(chosenSize))）",
                        enabled: !chosen.isEmpty && !scanning
                    ) {
                        confirmPurge = true
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            Divider()

            if scanning && categories.isEmpty {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large)
                    Text("正在统计缓存、日志与开发者文件…")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if categories.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.seal")
                        .font(.system(size: 40, weight: .light))
                        .foregroundStyle(.secondary)
                    Text("很干净，没有可清理的项目")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(categories) { c in
                            categoryRow(c)
                        }
                    }
                    .padding(20)
                }
            }
        }
        .onAppear {
            if categories.isEmpty && !scanning { scan() }
        }
        .alert("清理选中的项目？", isPresented: $confirmPurge) {
            Button("取消", role: .cancel) {}
            Button("清理", role: .destructive) { purge() }
        } message: {
            Text(confirmText)
        }
        .alert("已清理", isPresented: $showMessage) {
            Button("好", role: .cancel) {}
        } message: {
            Text(message ?? "")
        }
    }

    private var confirmText: String {
        let permanent = chosen.contains { $0.permanent }
        var text = "将清理 \(chosen.count) 类，共约 \(Cleanup.humanSize(chosenSize))。"
        text += permanent ? "其中废纸篓会被永久清空，无法恢复。" : "文件会先进废纸篓，可恢复。"
        return text
    }

    private func categoryRow(_ c: Cleanup.JunkCategory) -> some View {
        HStack(spacing: 14) {
            Button {
                if selected.contains(c.id) { selected.remove(c.id) } else { selected.insert(c.id) }
            } label: {
                Image(systemName: selected.contains(c.id) ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18))
                    .foregroundStyle(selected.contains(c.id) ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 4) {
                Text(c.name)
                    .font(.system(size: 15, weight: .medium))
                Text(c.note)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 12)

            Text(Cleanup.humanSize(c.size))
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
        .onTapGesture {
            if selected.contains(c.id) { selected.remove(c.id) } else { selected.insert(c.id) }
        }
    }

    private func scan() {
        guard !scanning else { return }
        scanning = true
        selected.removeAll()
        Task.detached(priority: .userInitiated) {
            let result = Cleanup.junkCategories()
            await MainActor.run {
                categories = result
                selected.removeAll()
                scanning = false
            }
        }
    }

    private func purge() {
        let targets = chosen
        guard !targets.isEmpty else { return }
        scanning = true
        Task.detached(priority: .userInitiated) {
            let outcome = Cleanup.purge(targets)
            let left = Cleanup.junkCategories()
            await MainActor.run {
                categories = left
                selected.removeAll()
                scanning = false
                message = "已清理 \(outcome.count) 项，释放 \(Cleanup.humanSize(outcome.freed))。"
                showMessage = true
            }
        }
    }
}