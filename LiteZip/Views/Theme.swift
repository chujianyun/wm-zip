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
    static let danger = Color(red: 0.96, green: 0.25, blue: 0.37)
    static let good = Color(red: 0.02, green: 0.47, blue: 0.34)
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

/// 分区标题（带右侧延伸细线）
struct SectionLabel: View {
    let text: String
    var body: some View {
        HStack(spacing: 8) {
            Text(text).font(.system(size: 12, weight: .bold)).tracking(0.4)
                .foregroundColor(Theme.textTertiary)
            Rectangle().fill(Theme.cardBorder).frame(height: 1)
        }
        .padding(.vertical, 4)
    }
}
