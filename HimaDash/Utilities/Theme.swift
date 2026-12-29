import SwiftUI
import UIKit

enum HimaTheme {
    // Hanle Black & Himalayan Gold palette
    static let bgPrimary = Color(hex: "#0D1117")
    static let bgCard = Color(hex: "#161B22")
    static let bgElevated = Color(hex: "#21262D")
    static let borderSubtle = Color(hex: "#30363D")

    static let amber = Color(hex: "#F5A623")
    static let amberSoft = Color(hex: "#FFB84D")
    static let routeCyan = Color(hex: "#00D4FF")
    static let alertRed = Color(hex: "#FF3B30")
    static let safeGreen = Color(hex: "#30D158")
    static let warningOrange = Color(hex: "#FF9500")
    static let ripioBrown = Color(hex: "#D4A373")
    static let mountainPurple = Color(hex: "#AF52DE")

    static let textPrimary = Color(hex: "#F0F6FC")
    static let textSecondary = Color(hex: "#8B949E")

    // UIKit equivalents for MapKit & CoreGraphics
    static let uiBgPrimary = UIColor(red: 13/255, green: 17/255, blue: 23/255, alpha: 1)
    static let uiBgCard = UIColor(red: 22/255, green: 27/255, blue: 34/255, alpha: 1)
    static let uiAmber = UIColor(red: 245/255, green: 166/255, blue: 35/255, alpha: 1)
    static let uiRouteCyan = UIColor(red: 0/255, green: 212/255, blue: 255/255, alpha: 1)
    static let uiAlertRed = UIColor(red: 255/255, green: 59/255, blue: 48/255, alpha: 1)
    static let uiSafeGreen = UIColor(red: 48/255, green: 209/255, blue: 88/255, alpha: 1)
}

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        let a, r, g, b: UInt64
        switch cleaned.count {
        case 6:
            (a, r, g, b) = (255, (value >> 16) & 0xFF, (value >> 8) & 0xFF, value & 0xFF)
        case 8:
            (a, r, g, b) = ((value >> 24) & 0xFF, (value >> 16) & 0xFF, (value >> 8) & 0xFF, value & 0xFF)
        default:
            (a, r, g, b) = (255, 245, 166, 35)
        }
        self.init(
            .sRGB,
            red: Double(r) / 255.0,
            green: Double(g) / 255.0,
            blue: Double(b) / 255.0,
            opacity: Double(a) / 255.0
        )
    }
}

extension UIColor {
    convenience init(hex: String, alpha: CGFloat = 1.0) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        let r = CGFloat((value >> 16) & 0xFF) / 255.0
        let g = CGFloat((value >> 8) & 0xFF) / 255.0
        let b = CGFloat(value & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b, alpha: alpha)
    }
}

struct HimaCardModifier: ViewModifier {
    var cornerRadius: CGFloat = 18
    var strokeColor: Color = HimaTheme.borderSubtle

    func body(content: Content) -> some View {
        content
            .background(HimaTheme.bgCard)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(strokeColor.opacity(0.65), lineWidth: 1)
            )
    }
}

struct GloveButtonStyle: ButtonStyle {
    var background: Color = HimaTheme.amber
    var foreground: Color = Color.black

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .bold))
            .foregroundStyle(foreground)
            .frame(minHeight: 52)
            .padding(.horizontal, 18)
            .background(configuration.isPressed ? background.opacity(0.75) : background)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

extension View {
    func himaCard(cornerRadius: CGFloat = 18, strokeColor: Color = HimaTheme.borderSubtle) -> some View {
        modifier(HimaCardModifier(cornerRadius: cornerRadius, strokeColor: strokeColor))
    }
}
