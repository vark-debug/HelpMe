import SwiftUI

/// Liquid Glass 视觉样式：macOS 26 使用系统玻璃效果，旧系统回退到材质 + 描边。
enum HelpMeGlassStyle {
    static let cardRadius: CGFloat = 18
    static let panelRadius: CGFloat = 26
    static let insetRadius: CGFloat = 12
}

extension View {
    /// 卡片/浮窗的主玻璃表面。
    @ViewBuilder
    func helpMeGlassSurface(
        cornerRadius: CGFloat = HelpMeGlassStyle.cardRadius,
        interactive: Bool = false
    ) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(
                interactive ? .regular.interactive() : .regular,
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
        } else {
            background(
                .ultraThinMaterial,
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.8)
            )
        }
    }

    /// 玻璃表面内部的次级区域：轻量半透明填充，避免多层真玻璃叠加导致视觉杂乱。
    func helpMeGlassInset(cornerRadius: CGFloat = HelpMeGlassStyle.insetRadius) -> some View {
        background(
            Color.primary.opacity(0.055),
            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.6)
        )
    }

    /// 按钮样式：主要操作用 glassProminent，次要操作用 glass。
    @ViewBuilder
    func helpMeGlassButton(prominent: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            if prominent {
                buttonStyle(.glassProminent)
            } else {
                buttonStyle(.glass)
            }
        } else if prominent {
            buttonStyle(.borderedProminent)
        } else {
            buttonStyle(.bordered)
        }
    }
}
