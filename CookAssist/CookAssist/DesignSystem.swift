import SwiftUI

/// The visual language shared by onboarding, Kitchen, Recipe, and Profile.
/// Keeping these values in one place makes the app feel intentional without
/// preventing SwiftUI controls from retaining their accessibility behavior.
enum CookAssistTheme {
    static let background = Color(red: 0.055, green: 0.070, blue: 0.082)
    static let surface = Color(red: 0.105, green: 0.125, blue: 0.140)
    static let raised = Color(red: 0.145, green: 0.170, blue: 0.185)
    static let accent = Color(red: 1.000, green: 0.565, blue: 0.270)
    static let mint = Color(red: 0.360, green: 0.790, blue: 0.680)
    static let sky = Color(red: 0.400, green: 0.690, blue: 0.900)
    static let warning = Color(red: 1.000, green: 0.780, blue: 0.300)
    static let danger = Color(red: 0.960, green: 0.360, blue: 0.340)
    static let text = Color.white
    static let muted = Color.white.opacity(0.64)
    static let faint = Color.white.opacity(0.42)
    static let line = Color.white.opacity(0.11)
    static let radius: CGFloat = 22
}

struct CookCardModifier: ViewModifier {
    var fill: Color = CookAssistTheme.surface
    var padding: CGFloat = 18

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: CookAssistTheme.radius, style: .continuous)
                    .fill(fill)
            )
            .overlay {
                RoundedRectangle(cornerRadius: CookAssistTheme.radius, style: .continuous)
                    .stroke(CookAssistTheme.line, lineWidth: 1)
            }
    }
}

struct CookPrimaryButtonStyle: ButtonStyle {
    var tint: Color = CookAssistTheme.accent

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline.weight(.semibold))
            .foregroundStyle(CookAssistTheme.background)
            .padding(.horizontal, 18)
            .padding(.vertical, 13)
            .frame(minHeight: 48)
            .background(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(tint)
            )
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.86 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct CookSecondaryButtonStyle: ButtonStyle {
    var tint: Color = CookAssistTheme.accent

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .frame(minHeight: 44)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(tint.opacity(0.12))
            )
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(tint.opacity(0.38), lineWidth: 1)
            }
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.78 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct CookFieldModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.body)
            .foregroundStyle(CookAssistTheme.text)
            .tint(CookAssistTheme.accent)
            .padding(.horizontal, 13)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(CookAssistTheme.raised)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .stroke(CookAssistTheme.line, lineWidth: 1)
            }
    }
}

struct CookPill: View {
    let text: String
    var color: Color = CookAssistTheme.mint
    var systemImage: String?

    var body: some View {
        HStack(spacing: 6) {
            if let systemImage { Image(systemName: systemImage) }
            Text(text)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(color)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Capsule().fill(color.opacity(0.14)))
        .overlay(Capsule().stroke(color.opacity(0.28), lineWidth: 1))
    }
}

struct CookPageHeader: View {
    let eyebrow: String
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(eyebrow.uppercased())
                .font(.caption.weight(.bold))
                .tracking(1.4)
                .foregroundStyle(CookAssistTheme.accent)
            Text(title)
                .font(.system(size: 34, weight: .bold, design: .rounded))
                .foregroundStyle(CookAssistTheme.text)
            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(CookAssistTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

extension View {
    func cookCard(fill: Color = CookAssistTheme.surface, padding: CGFloat = 18) -> some View {
        modifier(CookCardModifier(fill: fill, padding: padding))
    }

    func cookField() -> some View {
        modifier(CookFieldModifier())
    }

    func cookScreen() -> some View {
        self
            .background(CookAssistTheme.background.ignoresSafeArea())
            .foregroundStyle(CookAssistTheme.text)
            .tint(CookAssistTheme.accent)
    }
}
