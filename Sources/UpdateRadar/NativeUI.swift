import SwiftUI

// MARK: - 原生优先 / 液态玻璃优先

/// 全局约定：能用系统原生控件就用原生，能上 Liquid Glass 就上。
/// macOS 26 之前没有 glassEffect，退回系统材质与标准按钮样式。

/// 卡片容器：优先系统原生材质（半透明、跟随深浅色），不再自绘实底色。
/// 液态玻璃只用在浮动层（操作条、搜索框、圆形按钮、弹窗），
/// 卡片整体铺玻璃会在浅色窗口上几乎消失、失去分区感。
struct GlassCardModifier: ViewModifier {
    var radius: CGFloat = 11

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(.regularMaterial)
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 0.8)
            )
    }
}

extension View {
    func glassCard(radius: CGFloat = 11) -> some View {
        modifier(GlassCardModifier(radius: radius))
    }

    /// 次要按钮：macOS 26 用原生玻璃按钮，低版本用 bordered
    @ViewBuilder
    func appButton() -> some View {
        if #available(macOS 26.0, *) {
            self.buttonStyle(.glass)
        } else {
            self.buttonStyle(.bordered)
        }
    }

    /// 浮动操作条：macOS 26 用系统液态玻璃，低版本退回系统材质
    @ViewBuilder
    func appGlassBar(radius: CGFloat = 12) -> some View {
        if #available(macOS 26.0, *) {
            // 玻璃要浮在东西上才看得出层次：先铺一层系统材质，再叠液态玻璃
            self
                .background(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(.regularMaterial)
                )
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        } else {
            self.glassCard(radius: radius)
        }
    }

    /// 主操作按钮：macOS 26 用玻璃打底着色按钮，低版本用 borderedProminent
    @ViewBuilder
    func appProminentButton() -> some View {
        if #available(macOS 26.0, *) {
            self.buttonStyle(.glassProminent)
        } else {
            self.buttonStyle(.borderedProminent)
        }
    }
}