import OrbKit
import SwiftUI

/// A switch in orb's style: a graphite track that fills with the accent, a light knob.
struct AccentSwitch: View {
    @Binding var isOn: Bool
    var accent: Accent

    var body: some View {
        Capsule()
            .fill(isOn ? Tokens.Colour.accent(accent) : Color.white.opacity(0.14))
            .frame(width: 32, height: 19)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle().fill(Tokens.Colour.ink).frame(width: 15, height: 15).padding(2)
                    .shadow(color: .black.opacity(0.3), radius: 1.5, y: 0.5)
            }
            .contentShape(Capsule())
            .onTapGesture { withAnimation(Tokens.Motion.hover) { isOn.toggle() } }
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityValue(isOn ? "On" : "Off")
    }
}

/// A group of rows under a small title, each row ending on a hairline: no box around them.
struct SettingsGroup<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            Text(title.uppercased()).font(Tokens.Font.overline).tracking(0.6).foregroundStyle(Tokens.Colour.ink3)
            VStack(spacing: 0) { content }
                .overlay(alignment: .top) { Rectangle().fill(Tokens.Colour.hairline).frame(height: 0.5) }
        }
    }
}

/// A row: a label with one line of help, and a control on the right.
struct SettingsRow<Trailing: View>: View {
    var title: String
    var detail: String?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: Tokens.Space.l) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Tokens.Font.bodyStrong).foregroundStyle(Tokens.Colour.ink)
                if let detail {
                    Text(detail).font(Tokens.Font.caption).foregroundStyle(Tokens.Colour.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Tokens.Space.m)
            trailing
        }
        .padding(.vertical, Tokens.Space.m)
        .overlay(alignment: .bottom) { Rectangle().fill(Tokens.Colour.hairline).frame(height: 0.5) }
    }
}

struct ToggleRow: View {
    var title: String
    var detail: String?
    @Binding var isOn: Bool
    var accent: Accent

    var body: some View {
        SettingsRow(title: title, detail: detail) { AccentSwitch(isOn: $isOn, accent: accent) }
    }
}

/// A row of small choices; the chosen one is lit.
struct Pills<Value: Hashable>: View {
    var options: [(Value, String)]
    @Binding var selection: Value
    var accent: Accent

    var body: some View {
        HStack(spacing: Tokens.Space.xs) {
            ForEach(options, id: \.0) { value, label in
                let on = value == selection
                Text(label)
                    .font(.system(size: 12, weight: on ? .semibold : .medium))
                    .foregroundStyle(on ? Tokens.Colour.ink : Tokens.Colour.ink2)
                    .padding(.horizontal, 11)
                    .frame(height: 26)
                    .background(Capsule().fill(on ? Color.white.opacity(0.1) : .clear))
                    .background(Capsule().strokeBorder(on ? Tokens.Colour.accent(accent).opacity(0.7) : Tokens.Colour.hairline,
                                                       lineWidth: on ? 1 : 0.5))
                    .fixedSize()
                    .contentShape(Capsule())
                    .onTapGesture { withAnimation(Tokens.Motion.hover) { selection = value } }
                    .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
            }
        }
    }
}

/// The small glowing dot that marks the chosen thing: the orb, in miniature.
struct AccentDot: View {
    var accent: Accent
    var size: CGFloat = 6

    var body: some View {
        Circle().fill(Tokens.Colour.accent(accent)).frame(width: size, height: size)
            .shadow(color: Tokens.Colour.accent(accent).opacity(0.8), radius: size * 0.7)
    }
}

/// A quiet capsule button; `prominent` fills it with ink.
struct CapsuleButton: View {
    var title: String
    var icon: String?
    var prominent = false
    var tint: Color = Tokens.Colour.ink
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon { Image(systemName: icon).font(.system(size: 11, weight: .semibold)) }
                Text(title).font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(prominent ? Color.black : tint)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(Capsule().fill(prominent ? tint : tint.opacity(0.1)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
