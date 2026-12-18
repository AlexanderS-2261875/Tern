import AppKit
import SwiftUI
import TernCore

enum Theme {
    static func font(size: CGFloat) -> NSFont { .monospacedSystemFont(ofSize: size, weight: .regular) }

    static let background = color(light: 0xFDFDFC, dark: 0x1A1B1E)
    static let text = color(light: 0x1D2126, dark: 0xE3E5E8)
    static let secondary = color(light: 0x6B7280, dark: 0x9299A3)
    static let tertiary = color(light: 0xA3A9B1, dark: 0x5D636D)
    /// Popups that float over the editor.
    static let panel = color(light: 0xFFFFFF, dark: 0x25272C)
    static let hover = color(light: 0xEDEDEA, dark: 0x26282D)
    /// A step stronger than hover, for a small control on a row that is already lit.
    static let press = color(light: 0xDEDEDA, dark: 0x34373E)
    static let selected = color(light: 0xDFEFEF, dark: 0x1D3536)
    static let border = color(light: 0xE9E9E6, dark: 0x292B30)
    static let strongBorder = color(light: 0xD8D8D4, dark: 0x393B42)
    /// The one accent: Run, the selected file and the caret.
    static let accent = color(light: 0x0F8B8D, dark: 0x5CC8C4)
    static let onAccent = color(light: 0xFFFFFF, dark: 0x0C1F20)
    static let error = color(light: 0xD43F4F, dark: 0xF07A85)
    static let warning = color(light: 0xC77C11, dark: 0xE5B05C)
    static let occurrence = color(light: 0xE6ECF5, dark: 0x31363F)
    static let unused = color(light: 0x9AA1AB, dark: 0x6C7280)
    static let currentLine = color(light: 0xF4F5F4, dark: 0x212226)
    static let lineNumber = tertiary
    static let bracket = color(light: 0xD5E3F7, dark: 0x3A4A63)

    /// The sixteen colors terminal programs ask for by number: eight plain, then eight bright.
    static let terminal: [NSColor] = [
        color(light: 0x1D2126, dark: 0x3B3F47), color(light: 0xC4314B, dark: 0xF07A85), color(light: 0x1A7F4B, dark: 0x8FCB9B), color(light: 0xA66A00, dark: 0xE0B872),
        color(light: 0x2358C5, dark: 0x82AAF5), color(light: 0xA0309C, dark: 0xD08FDB), color(light: 0x0B7285, dark: 0x72C7D1), color(light: 0x5F6672, dark: 0xC9CED6),
        color(light: 0x6B7280, dark: 0x6F7785), color(light: 0xD43F4F, dark: 0xF59AA3), color(light: 0x2E9A5E, dark: 0xA8DBB2), color(light: 0xC77C11, dark: 0xEBCB8B),
        color(light: 0x3B73E0, dark: 0xA3C2FA), color(light: 0xB84AB4, dark: 0xE0AEE8), color(light: 0x0F8B8D, dark: 0x8FD9E0), color(light: 0x1D2126, dark: 0xFFFFFF),
    ]

    static func color(for kind: TokenKind) -> NSColor { colors[kind] ?? text }

    private static let colors: [TokenKind: NSColor] = [
        .comment: color(light: 0x8A939E, dark: 0x6F7785),
        .string: color(light: 0x1A7F4B, dark: 0x8FCB9B),
        .number: color(light: 0xB35900, dark: 0xE0A872),
        .keyword: color(light: 0xA0309C, dark: 0xD08FDB),
        .type: color(light: 0x0B7285, dark: 0x72C7D1),
        .function: color(light: 0x2358C5, dark: 0x82AAF5),
        .decorator: color(light: 0xB35900, dark: 0xE0A872),
        .tag: color(light: 0xB42343, dark: 0xEC8A97),
        .attribute: color(light: 0xB35900, dark: 0xE0A872),
        .property: color(light: 0x2358C5, dark: 0x82AAF5),
        .variable: color(light: 0xB42343, dark: 0xEC8A97),
        .iri: color(light: 0x1A7F4B, dark: 0x8FCB9B),
        // RDF prefixes recede so the local name carries the line.
        .prefix: color(light: 0x0B7285, dark: 0x72C7D1),
        .heading: color(light: 0x2358C5, dark: 0x82AAF5),
        .interpolation: color(light: 0xB35900, dark: 0xF0A45D),
        .parameter: color(light: 0x8A5A00, dark: 0xE6CB93),
        .member: color(light: 0x3C5A8A, dark: 0xAEC6EC),
        .emphasis: color(light: 0xA0309C, dark: 0xD08FDB),
    ]

    private static func color(light: Int, dark: Int) -> NSColor {
        func make(_ hex: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        let (lightColor, darkColor) = (make(light), make(dark))
        return NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? darkColor : lightColor }
    }
}

/// The theme's colors for SwiftUI.
enum Paint {
    static let background = Color(nsColor: Theme.background)
    static let text = Color(nsColor: Theme.text)
    static let secondary = Color(nsColor: Theme.secondary)
    static let tertiary = Color(nsColor: Theme.tertiary)
    static let panel = Color(nsColor: Theme.panel)
    static let hover = Color(nsColor: Theme.hover)
    static let press = Color(nsColor: Theme.press)
    static let selected = Color(nsColor: Theme.selected)
    static let border = Color(nsColor: Theme.border)
    static let strongBorder = Color(nsColor: Theme.strongBorder)
    static let accent = Color(nsColor: Theme.accent)
    static let onAccent = Color(nsColor: Theme.onAccent)
    static let error = Color(nsColor: Theme.error)
    static let warning = Color(nsColor: Theme.warning)
}

extension Problem.Severity {
    var symbol: String { self == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill" }
    var color: Color { self == .error ? Paint.error : Paint.warning }
    var nsColor: NSColor { self == .error ? Theme.error : Theme.warning }
}

/// A floating card: completion, hover, the palette and prompts.
struct PanelSurface: ViewModifier {
    var radius: CGFloat = 9

    func body(content: Content) -> some View {
        content
            .background(Paint.panel, in: .rect(cornerRadius: radius))
            .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(Paint.strongBorder) }
            .clipShape(.rect(cornerRadius: radius))
    }
}

/// How long a hover or press takes to show: quick enough to feel direct, slow enough not to flicker.
extension Animation {
    static let hover = Animation.easeOut(duration: 0.12)
}

/// Buttons give a little under the pointer.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.hover, value: configuration.isPressed)
    }
}

/// A small symbol that lights up with a rounded plate under the pointer: close, clear, refresh.
struct IconButton: View {
    let title: String
    let symbol: String
    var size: CGFloat = 20
    var symbolSize: CGFloat = 10
    var weight = Font.Weight.semibold
    var tint = Paint.secondary
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: symbolSize, weight: weight))
                .foregroundStyle(isHovered ? Paint.text : tint)
                .frame(width: size, height: size)
                .background(isHovered ? Paint.press : .clear, in: .rect(cornerRadius: size * 0.3))
                .contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        .onHover { isHovered = $0 }
        .animation(.hover, value: isHovered)
        .help(title)
        .accessibilityLabel(title)
    }
}

/// Text-only controls brighten, and may get a plate, under the pointer.
struct HoverLift: ViewModifier {
    var plate = false
    var radius: CGFloat = 6
    @State private var isHovered = false
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .foregroundStyle(isHovered && isEnabled ? Paint.text : Paint.secondary)
            .background(plate && isHovered && isEnabled ? Paint.hover : .clear, in: .rect(cornerRadius: radius))
            .onHover { isHovered = $0 }
            .animation(.hover, value: isHovered)
    }
}
