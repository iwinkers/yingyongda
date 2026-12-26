import SwiftUI
import AppKit

/// 应用体检页：列出架构、体积、签名、多份、久未更新这几类问题
struct HealthPage: View {
    @ObservedObject var checker: HealthChecker

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
        }
        .task {
            if checker.lastRun == nil { await checker.run() }
        }
    }

    // MARK: - 页头

    private var header: some View {
        HStack(spacing: 12) {
            if checker.running {
                ProgressView().controlSize(.small)
                Text(checker.progress.isEmpty ? "正在体检…" : checker.progress)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
            } else if checker.issues.isEmpty {
                Text(checker.lastRun == nil ? "还没有体检过" : "体检通过，没发现问题")
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
            } else {
                Text(summaryText)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            GlassActionBar {
                GlassActionSegment(title: checker.running ? "体检中…" : "重新体检",
                                   enabled: !checker.running) {
                    Task { await checker.run() }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var summaryText: String {
        var counts: [HealthIssue.Kind: Int] = [:]
        for issue in checker.issues { counts[issue.kind, default: 0] += 1 }
        let parts = HealthIssue.Kind.allCases.compactMap { kind -> String? in
            guard let n = counts[kind], n > 0 else { return nil }
            return "\(kind.title) \(n)"
        }
        return "\(checker.issues.count) 项 · " + parts.joined(separator: " · ") + "（共查 \(checker.total) 个应用）"
    }

    // MARK: - 列表

    @ViewBuilder
    private var content: some View {
        if checker.running && checker.issues.isEmpty {
            VStack(spacing: 12) {
                ProgressView().controlSize(.large)
                Text("正在检查架构、体积、签名与更新情况…")
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if checker.issues.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "checkmark.seal")
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(.secondary)
                Text("没发现问题，全部健康")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List {
                ForEach(groups, id: \.kind) { group in
                    groupHeader(group.kind, count: group.items.count)
                        .listRowInsets(EdgeInsets(top: 10, leading: 20, bottom: 2, trailing: 20))
                        .listRowSeparator(.hidden)
                    ForEach(group.items) { issue in
                        HealthRow(issue: issue)
                            .listRowInsets(EdgeInsets(top: 6, leading: 20, bottom: 6, trailing: 20))
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
        }
    }
}

extension HealthPage {
    struct Group: Identifiable {
        let kind: HealthIssue.Kind
        let items: [HealthIssue]
        var id: HealthIssue.Kind { kind }
    }

    var groups: [Group] {
        var order: [HealthIssue.Kind] = []
        var bucket: [HealthIssue.Kind: [HealthIssue]] = [:]
        for issue in checker.issues {
            if bucket[issue.kind] == nil { order.append(issue.kind) }
            bucket[issue.kind, default: []].append(issue)
        }
        return order.map { Group(kind: $0, items: bucket[$0] ?? []) }
    }

    func groupHeader(_ kind: HealthIssue.Kind, count: Int) -> some View {
        HStack(spacing: 7) {
            Image(systemName: kind.symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(kind.tint)
            Text(kind.title)
                .font(.system(size: 13, weight: .semibold))
            Text("\(count)")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Text("· " + kind.advice)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 2)
    }
}

private struct HealthRow: View {
    let issue: HealthIssue
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(nsImage: issue.app.icon)
                .resizable()
                .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(issue.app.name)
                        .font(.system(size: 15, weight: .semibold))
                        .lineLimit(1)
                    chip
                }
                Text("\(issue.app.version.isEmpty ? "版本未知" : issue.app.version) · \(Cleanup.tildePath(issue.app.path.path))")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(issue.detail)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 12)

            Button {
                NSWorkspace.shared.activateFileViewerSelecting([issue.app.path])
            } label: {
                Text("在访达中显示")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .opacity(hovering ? 1 : 0.55)
        }
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(hovering ? 0.04 : 0))
                .padding(.horizontal, -8)
        )
        .onHover { hovering = $0 }
        .help(issue.kind.advice)
    }

    private var chip: some View {
        HStack(spacing: 4) {
            Image(systemName: issue.kind.symbol)
                .font(.system(size: 10, weight: .semibold))
            Text(issue.kind.title)
                .font(.system(size: 11, weight: .semibold))
        }
        .foregroundStyle(issue.kind.tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(
            Capsule(style: .continuous)
                .fill(issue.kind.tint.opacity(0.14))
        )
    }
}