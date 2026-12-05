import SwiftUI
import AppKit

// "Slate and Chalk": the navy and chalk of the app icon. Only the graph board is fixed
// navy; everything else follows the system appearance. Coral means Claude and nothing else;
// edit cues carry no hue (a pencil, the word, an outline, or a navy/chalk fill).

extension Color {
    /// An appearance-adaptive sRGB color.
    init(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) {
        func ns(_ v: UInt32, _ a: CGFloat) -> NSColor {
            NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255,
                    blue: CGFloat(v & 0xFF) / 255, alpha: a)
        }
        self.init(nsColor: NSColor(name: nil) { ap in
            ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? ns(dark, darkAlpha) : ns(light, lightAlpha)
        })
    }
    /// A fixed sRGB color.
    init(hex v: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255,
                  blue: Double(v & 0xFF) / 255, opacity: alpha)
    }
}

enum Theme {
    static let navy: UInt32 = 0x1F2A44
    static let chalkHex: UInt32 = 0xE9E4D8

    // Window (light | dark)
    static let paperBG = Color(light: 0xFAF8F3, dark: 0x171B24)        // transcript
    static let paperBand = Color(light: 0xF4F1EA, dark: 0x1A1F29)      // header bands, graph details, paper row
    static let paperSurface = Color(light: 0xFFFFFF, dark: 0x1F2430)   // human card, banner, code blocks, Discuss thumb
    static let composerBG = Color(light: 0xF2EFE7, dark: 0x14171E)
    static let fieldBG = Color(light: 0xFFFFFF, dark: 0x1B1F28)
    static let fieldBorder = Color(light: navy, dark: chalkHex, lightAlpha: 0.16, darkAlpha: 0.14)
    static let fieldFocus = Color(light: navy, dark: chalkHex, lightAlpha: 0.55, darkAlpha: 0.50)
    static let ink1 = Color(light: 0x1C2233, dark: 0xE6E2D8)
    static let ink2 = Color(light: 0x596174, dark: 0xA4A9B5)
    static let ink3 = Color(light: 0x727888, dark: 0x7E8494)          // timestamps, placeholders, hints, math delimiters only
    static let hairline = Color(light: navy, dark: chalkHex, lightAlpha: 0.10, darkAlpha: 0.09)
    static let noteBG = Color(light: navy, dark: chalkHex, lightAlpha: 0.05, darkAlpha: 0.06)
    static let mathBG = Color(light: navy, dark: chalkHex, lightAlpha: 0.055, darkAlpha: 0.07)
    static let mathInk = Color(light: 0x26324F, dark: 0xDCD6C8)
    static let accent = Color(light: navy, dark: chalkHex)            // root .tint, Send fill, Edit thumb
    static let onAccent = Color(light: 0xF6F3EC, dark: navy)
    static let accentHover = Color(light: 0x2B3A5E, dark: 0xF5F1E7)
    static let danger = Color(light: 0xA8174F, dark: 0xF27BA6)

    // Board (fixed in both appearances)
    static let boardSurface = Color(hex: navy)
    static let chalk = Color(hex: chalkHex)
    static let chalk2 = Color(hex: chalkHex, alpha: 0.64)
    static let chalk3 = Color(hex: chalkHex, alpha: 0.40)
    static let boardGrid = Color(hex: chalkHex, alpha: 0.07)
    static let boardHairline = Color(hex: chalkHex, alpha: 0.12)
    static let boardPill = Color(hex: 0x19223A, alpha: 0.92)
    static let boardStrip = Color(hex: 0x1A2339)
    static let boardDanger = Color(hex: 0xF27BA6)
    static let boardNavyText = Color(hex: navy)

    // Layout
    static let headerHeight: CGFloat = 40
}

extension Speaker {
    /// Identity color for the transcript, details and composer (adapts to the appearance).
    var ink: Color {
        switch self {
        case .claude: return Color(light: 0xA84B28, dark: 0xEE8E6C)
        case .gemini: return Color(light: 0x2860BE, dark: 0x6FA3F7)
        case .mistral: return Color(light: 0x7A5600, dark: 0xEDC765)
        case .gpt: return Color(light: 0x0E6E73, dark: 0x63CFD3)
        case .local: return Color(light: 0x702A9A, dark: 0xDDB4F7)
        case .human: return Color(light: 0x276F44, dark: 0x7CCB98)
        case .system: return Theme.ink2
        }
    }
    /// Identity color on the navy board.
    var chalk: Color {
        switch self {
        case .claude: return Color(hex: 0xF08E70)
        case .gemini: return Color(hex: 0x7AAEFF)
        case .mistral: return Color(hex: 0xF2D07A)
        case .gpt: return Color(hex: 0x70D6D9)
        case .local: return Color(hex: 0xE0BBFA)
        case .human: return Color(hex: 0x93D6A9)
        case .system: return Theme.chalk2
        }
    }
    var color: Color { ink }
}

/// The one dropdown used everywhere: an optional title outside a native bordered menu whose
/// label always shows the current value. Menu content uses Toggles, Buttons and inline Pickers.
struct ValueMenu<Content: View>: View {
    let title: String?
    let value: String
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 5) {
            if let title {
                Text(title).font(.system(size: 11.5)).foregroundStyle(Theme.ink2)
            }
            Menu { content } label: { Text(value) }
                .menuStyle(.button)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .menuIndicator(.visible)
                // An explicit tint makes AppKit draw a white label on a tinted bezel, and the
                // bezel loses its fill when the window is inactive: the label then disappears
                // in light mode. Use the standard gray bezel.
                .tint(nil)
                .fixedSize()
        }
    }
}

/// A small keycap glyph such as "⌘↩" shown inside buttons (the shortcut itself lives in Commands).
struct Keycap: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .opacity(0.65)
    }
}

/// Filled navy (light) / chalk (dark) button, full width.
struct PrimaryButtonStyle: ButtonStyle {
    var height: CGFloat = 32
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.onAccent)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(hovering && enabled ? Theme.accentHover : Theme.accent))
            .opacity(enabled ? (configuration.isPressed ? 0.85 : 1) : 0.35)
            .onHover { hovering = $0 }
    }
}

/// A 40 pt header band: the three columns' bands line up under the toolbar.
struct HeaderBand<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        HStack(spacing: 8) { content }
            .padding(.horizontal, 12)
            .frame(height: Theme.headerHeight)
            .frame(maxWidth: .infinity)
            .background(Theme.paperBand)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 0.5) }
    }
}
