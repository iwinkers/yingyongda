import SwiftUI

// MARK: - Liquid Glass 操作条（Tab Bar 形态：一段玻璃胶囊里放几个动作）

/// 操作条容器：整条一个玻璃胶囊，内部按段放动作，段之间用细分隔线
struct GlassActionBar<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(spacing: 0) {
            content()
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
        .modifier(GlassActionBarBackground())
    }
}

/// 一段动作：hover 时淡淡亮起，禁用时文字转灰
struct GlassActionSegment: View {
    let title: String
    var enabled: Bool = true
    let action: () -> Void

    @State private var hovering = false
    @Environment(\.colorScheme) private var colorScheme

    /// 显式按深浅色取字色：plain 按钮在深色下会把 label 拉成黑色，交给系统反而看不清
    private var labelColor: Color {
        let dark = colorScheme == .dark
        if enabled {
            return dark ? .white.opacity(0.92) : .black.opacity(0.86)
        }
        return dark ? .white.opacity(0.38) : .black.opacity(0.30)
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(labelColor)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(hovering && enabled ? 0.075 : 0))
                )
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hovering = $0 }
    }
}

/// 段与段之间的细分隔线
struct GlassActionDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.12))
            .frame(width: 1, height: 15)
            .padding(.horizontal, 1)
            .allowsHitTesting(false)
    }
}

/// 玻璃底：macOS 26 走原生 glassEffect，低版本退回毛玻璃胶囊；
/// 两种情况都补一层极淡填充与描边，保证在浅色面板上也看得出胶囊轮廓
private struct GlassActionBarBackground: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .glassEffect(.regular, in: .capsule)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(0.05))
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.primary.opacity(0.14), Color.primary.opacity(0.06)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.8
                        )
                        .allowsHitTesting(false)
                )
        } else {
            content
                .background(.ultraThinMaterial, in: Capsule(style: .continuous))
                .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.04)))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.8)
                        .allowsHitTesting(false)
                )
        }
    }
}