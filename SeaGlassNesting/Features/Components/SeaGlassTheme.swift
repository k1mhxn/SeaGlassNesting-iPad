import Foundation
import SwiftUI

enum SeaGlassTheme {
    static let ink = Color(red: 0.035, green: 0.105, blue: 0.225)
    static let mutedInk = Color(red: 0.29, green: 0.38, blue: 0.51)
    static let ocean = Color(red: 0.075, green: 0.34, blue: 0.78)
    static let oceanDark = Color(red: 0.035, green: 0.19, blue: 0.45)
    static let electricBlue = Color(red: 0.10, green: 0.52, blue: 0.92)
    static let mint = Color(red: 0.78, green: 0.89, blue: 1.00)
    static let sand = Color(red: 0.92, green: 0.96, blue: 1.00)
    static let foam = Color(red: 0.965, green: 0.98, blue: 1.00)
    static let line = Color(red: 0.78, green: 0.86, blue: 0.96)
    static let warning = Color(red: 0.78, green: 0.40, blue: 0.08)

    static let background = LinearGradient(
        colors: [Color.white, foam, Color(red: 0.88, green: 0.93, blue: 1.00)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

struct BlueAmbientBackground: View {
    let reduceMotion: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: reduceMotion)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            ZStack {
                SeaGlassTheme.background
                Circle()
                    .fill(SeaGlassTheme.electricBlue.opacity(0.075))
                    .frame(width: 460, height: 460)
                    .blur(radius: 24)
                    .offset(
                        x: -360 + CGFloat(sin(time / 4.3)) * 32,
                        y: -240 + CGFloat(cos(time / 5.1)) * 24
                    )
                Circle()
                    .fill(SeaGlassTheme.ocean.opacity(0.055))
                    .frame(width: 560, height: 560)
                    .blur(radius: 32)
                    .offset(
                        x: 430 + CGFloat(cos(time / 5.7)) * 38,
                        y: 330 + CGFloat(sin(time / 4.8)) * 30
                    )
            }
        }
        .ignoresSafeArea()
    }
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
            .background(.white.opacity(0.93), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(SeaGlassTheme.line.opacity(0.9), lineWidth: 1)
            }
            .shadow(color: SeaGlassTheme.oceanDark.opacity(0.08), radius: 18, y: 8)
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
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .shadow(color: isEnabled ? SeaGlassTheme.ocean.opacity(0.20) : .clear, radius: 10, y: 4)
            .scaleEffect(configuration.isPressed ? 0.975 : 1)
            .animation(.spring(response: 0.24, dampingFraction: 0.82), value: configuration.isPressed)
    }
}

struct SecondaryActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline.weight(.semibold))
            .foregroundStyle(SeaGlassTheme.oceanDark)
            .padding(.horizontal, 22)
            .frame(minHeight: 56)
            .background(.white.opacity(configuration.isPressed ? 0.76 : 0.94), in: RoundedRectangle(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14)
                    .stroke(SeaGlassTheme.line, lineWidth: 1)
            }
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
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
            .background(SeaGlassTheme.mint.opacity(0.82), in: Capsule())
    }
}

struct ClubBrandMark: View {
    var compact = false

    var body: some View {
        HStack(spacing: compact ? 0 : 14) {
            Image("ClubLogo")
                .resizable()
                .scaledToFit()
                .frame(width: compact ? 68 : 92, height: compact ? 68 : 92)
                .accessibilityHidden(true)

            if !compact {
                VStack(alignment: .leading, spacing: 3) {
                    Text("송도고등학교")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(SeaGlassTheme.mutedInk)
                    Text("수학체험부")
                        .font(.title3.weight(.black))
                        .foregroundStyle(SeaGlassTheme.oceanDark)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("송도고등학교 수학체험부")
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

            ClubBrandMark(compact: true)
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
                    .contentTransition(.numericText())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(SeaGlassTheme.sand.opacity(0.88), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(SeaGlassTheme.line.opacity(0.75), lineWidth: 1)
        }
    }
}
