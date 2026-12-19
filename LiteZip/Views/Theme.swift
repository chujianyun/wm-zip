import SwiftUI

/// 全局视觉主题：清新薄荷青配色，圆角卡片，柔和留白。
enum Theme {
    static let accent = Color(red: 0.08, green: 0.72, blue: 0.65)        // #14b8a6
    static let accentDark = Color(red: 0.05, green: 0.58, blue: 0.53)     // #0d9488
    static let accentSoft = Color(red: 0.80, green: 0.98, blue: 0.94)     // #ccfbf1
    static let accentTint = Color(red: 0.94, green: 0.99, blue: 0.98)     // #f0fdfa
    static let textPrimary = Color(red: 0.06, green: 0.09, blue: 0.16)
    static let textSecondary = Color(red: 0.39, green: 0.45, blue: 0.53)
    static let textTertiary = Color(red: 0.58, green: 0.64, blue: 0.70)
    static let cardBorder = Color(red: 0.90, green: 0.92, blue: 0.95)
    static let controlBorder = Color(red: 0.83, green: 0.86, blue: 0.90)
    static let rowHover = Color(red: 0.973, green: 0.988, blue: 0.992)
    static let disabledBG = Color(red: 0.886, green: 0.910, blue: 0.941)
    static let disabledText = Color(red: 0.392, green: 0.455, blue: 0.545)
    static let danger = Color(red: 0.96, green: 0.25, blue: 0.37)
    static let good = Color(red: 0.02, green: 0.47, blue: 0.34)
    static let goodSoft = Color(red: 0.863, green: 0.988, blue: 0.906)
    static let infoBG = Color(red: 0.937, green: 0.965, blue: 1.0)
    static let infoBorder = Color(red: 0.749, green: 0.859, blue: 0.996)
    static let infoText = Color(red: 0.118, green: 0.251, blue: 0.686)
    static let warnBG = Color(red: 1.0, green: 0.98, blue: 0.92)
    static let warnBorder = Color(red: 0.99, green: 0.90, blue: 0.64)
    static let warnText = Color(red: 0.71, green: 0.33, blue: 0.03)
}

/// 圆角卡片容器
struct CardModifier: ViewModifier {
    var padding: CGFloat = 14
    var background: Color = Color.white
    var border: Color = Theme.cardBorder
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(background)
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(border, lineWidth: 1))
            )
    }
}

extension View {
    func card(padding: CGFloat = 14, background: Color = Color.white, border: Color = Theme.cardBorder) -> some View {
        modifier(CardModifier(padding: padding, background: background, border: border))
    }
}

/// 小巧键盘快捷键胶囊
struct KeyCap: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
            .foregroundColor(Theme.textSecondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color(red: 0.93, green: 0.95, blue: 0.97)))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).stroke(Theme.cardBorder, lineWidth: 0.8))
    }
}

/// 轻巧描边次按钮样式
struct SubtleButtonStyle: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundColor(hovered ? Theme.accentDark : Theme.textSecondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(configuration.isPressed ? Theme.accentTint : Color.white)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(hovered ? Theme.accent : Theme.controlBorder, lineWidth: 1)
            )
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}
