import SwiftUI

enum SeaGlassTheme {
    static let ink = Color(red: 0.055, green: 0.16, blue: 0.19)
    static let mutedInk = Color(red: 0.27, green: 0.39, blue: 0.41)
    static let ocean = Color(red: 0.00, green: 0.43, blue: 0.49)
    static let oceanDark = Color(red: 0.00, green: 0.29, blue: 0.34)
    static let mint = Color(red: 0.69, green: 0.91, blue: 0.84)
    static let sand = Color(red: 0.96, green: 0.93, blue: 0.84)
    static let foam = Color(red: 0.94, green: 0.98, blue: 0.97)
    static let line = Color(red: 0.80, green: 0.87, blue: 0.85)
    static let warning = Color(red: 0.78, green: 0.39, blue: 0.13)

    static let background = LinearGradient(
        colors: [Color.white, foam, Color(red: 0.89, green: 0.96, blue: 0.95)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

extension SeaGlassColorToken {
    var swiftUIColor: Color {
        switch self {
        case .aqua: Color(red: 0.18, green: 0.72, blue: 0.74)
        case .cobalt: Color(red: 0.12, green: 0.40, blue: 0.72)
        case .jade: Color(red: 0.20, green: 0.59, blue: 0.42)
        case .amber: Color(red: 0.83, green: 0.58, blue: 0.20)
        case .seafoam: Color(red: 0.46, green: 0.79, blue: 0.68)
        case .clear: Color(red: 0.66, green: 0.84, blue: 0.85)
        }
    }
}

struct BoothCardModifier: ViewModifier {
    var padding: CGFloat = 24

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(.white.opacity(0.94), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .stroke(SeaGlassTheme.line.opacity(0.75), lineWidth: 1)
            }
            .shadow(color: SeaGlassTheme.ink.opacity(0.08), radius: 22, y: 10)
    }
}

extension View {
    func boothCard(padding: CGFloat = 24) -> some View {
        modifier(BoothCardModifier(padding: padding))
    }
}

struct PrimaryActionButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 24)
            .frame(minHeight: 58)
            .background(
                isEnabled ? SeaGlassTheme.ocean : SeaGlassTheme.mutedInk.opacity(0.38),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct SecondaryActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline.weight(.semibold))
            .foregroundStyle(SeaGlassTheme.oceanDark)
            .padding(.horizontal, 22)
            .frame(minHeight: 56)
            .background(.white.opacity(configuration.isPressed ? 0.72 : 0.94), in: RoundedRectangle(cornerRadius: 18))
            .overlay {
                RoundedRectangle(cornerRadius: 18)
                    .stroke(SeaGlassTheme.line, lineWidth: 1)
            }
    }
}

struct DemoModeBadge: View {
    let title: String

    var body: some View {
        Label(title, systemImage: "sparkles.rectangle.stack")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(SeaGlassTheme.oceanDark)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(SeaGlassTheme.mint.opacity(0.7), in: Capsule())
    }
}

struct ScreenHeader: View {
    let eyebrow: String
    let title: String
    let detail: String
    var onBack: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            if let onBack {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.title3.weight(.bold))
                        .frame(width: 50, height: 50)
                }
                .buttonStyle(SecondaryActionButtonStyle())
                .accessibilityLabel("이전 화면")
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(eyebrow)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(SeaGlassTheme.ocean)
                    .textCase(.uppercase)
                Text(title)
                    .font(.largeTitle.weight(.black))
                    .foregroundStyle(SeaGlassTheme.ink)
                Text(detail)
                    .font(.body)
                    .foregroundStyle(SeaGlassTheme.mutedInk)
            }

            Spacer(minLength: 0)
        }
    }
}

struct MetricChip: View {
    let icon: String
    let title: String
    let value: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(SeaGlassTheme.ocean)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(SeaGlassTheme.mutedInk)
                Text(value)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(SeaGlassTheme.ink)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(SeaGlassTheme.foam, in: RoundedRectangle(cornerRadius: 14))
    }
}
