import SwiftUI

/// Same palette as the desktop app (client/src/ui.h).
enum Theme {
    static let bg = Color(hex: 0x0C0D11)
    static let card = Color(hex: 0x15171E)
    static let border = Color(hex: 0x23262F)
    static let field = Color(hex: 0x1D2029)
    static let text = Color(hex: 0xECEEF3)
    static let muted = Color(hex: 0x868C99)
    static let accent = Color(hex: 0xC4FF3A)
    static let accentInk = Color(hex: 0x0F1400)
    static let danger = Color(hex: 0xFF5470)
    static let warn = Color(hex: 0xFFC24D)

    static let spring = Animation.spring(response: 0.4, dampingFraction: 0.82)
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

/// Shrinks a little while pressed.
struct PressStyle: ButtonStyle {
    var scale: CGFloat = 0.96

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

/// Slides up and fades in once, after `delay`.
struct AppearIn: ViewModifier {
    let delay: Double
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 18)
            .onAppear {
                withAnimation(.spring(response: 0.6, dampingFraction: 0.85).delay(delay)) { shown = true }
            }
    }
}

extension View {
    func appearIn(_ delay: Double) -> some View { modifier(AppearIn(delay: delay)) }
}

struct Card<Content: View>: View {
    let title: String
    let icon: String
    let content: Content

    init(_ title: String, icon: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.icon = icon
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(Theme.accent)
                Text(title.uppercased())
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .tracking(1.3)
                    .foregroundColor(Theme.muted)
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Theme.card)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Theme.border, lineWidth: 1)
        )
    }
}

struct FieldBox: View {
    let label: String
    @Binding var text: String
    var placeholder = ""
    var mono = false
    var uppercase = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Theme.muted)
            TextField("", text: $text, prompt: Text(placeholder).foregroundColor(Theme.muted.opacity(0.55)))
                .font(mono ? .system(size: 16, weight: .medium, design: .monospaced) : .system(size: 16))
                .foregroundColor(Theme.text)
                .textInputAutocapitalization(uppercase ? .characters : .never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.field))
        }
    }
}
