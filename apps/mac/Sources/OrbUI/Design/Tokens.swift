import OrbKit
import SwiftUI

/// orb's design tokens (notch-ui.md section 3): graphite and ink with one accent. Views use these, never literals.
public enum Tokens {
    public enum Colour {
        /// The notch body: pure black, so the closed notch is the hardware notch.
        public static let notch = Color.black
        public static let raised = Color.white.opacity(0.05)
        public static let well = Color.white.opacity(0.03)
        public static let hairline = Color.white.opacity(0.09)
        public static let ink = Color(hex: 0xF4F3EF)
        public static let ink2 = Color.white.opacity(0.62)
        public static let ink3 = Color.white.opacity(0.38)
        public static let listen = Color(hex: 0x2DD4BF)
        public static let think = Color(hex: 0x8B7CF6)
        public static let alert = Color(hex: 0xFF4D5E)

        public static func accent(_ a: Accent) -> Color { Color(hex: a.hex) }
    }

    public enum Font {
        public static let title = SwiftUI.Font.system(size: 17, weight: .semibold)
        public static let body = SwiftUI.Font.system(size: 13)
        public static let bodyStrong = SwiftUI.Font.system(size: 13, weight: .medium)
        public static let caption = SwiftUI.Font.system(size: 11.5)
        public static let overline = SwiftUI.Font.system(size: 10.5, weight: .semibold)
        public static let state = SwiftUI.Font.system(size: 13, weight: .medium, design: .rounded)
        public static let wordmark = SwiftUI.Font.system(size: 15, weight: .semibold, design: .rounded)
        public static let words = SwiftUI.Font.system(size: 15)
        public static let mono = SwiftUI.Font.system(size: 11, design: .monospaced)
    }

    public enum Space {
        public static let xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 12, l: CGFloat = 16, xl: CGFloat = 20,
                          xxl: CGFloat = 24, xxxl: CGFloat = 32
    }

    public enum Radius {
        public static let closed: CGFloat = 10, peek: CGFloat = 22, settings: CGFloat = 26, shoulder: CGFloat = 8,
                          tile: CGFloat = 14, control: CGFloat = 9
    }

    public enum Motion {
        public static let open = Animation.spring(response: 0.42, dampingFraction: 0.86)
        public static let hover = Animation.easeOut(duration: 0.16)
        public static let content = Animation.easeOut(duration: 0.22).delay(0.06)
    }
}

/// A view's content arriving after the notch has opened: it rises 6 pt as it fades in.
struct Arrive: ViewModifier {
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 6)
            .onAppear { withAnimation(Tokens.Motion.content) { shown = true } }
    }
}

extension View {
    func arrives() -> some View { modifier(Arrive()) }
}
