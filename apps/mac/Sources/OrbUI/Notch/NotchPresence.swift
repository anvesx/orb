import OrbKit
import SwiftUI

/// The notch's state and the hardware notch's size, owned by the app's notch window, read by the views.
@MainActor @Observable
public final class NotchPresence {
    public var notch = Notch()
    public var notchSize = CGSize(width: 180, height: 32)
    public var hardware = true

    public init() {}

    public var state: NotchState { notch.state }
}

/// What the notch asks of the app: its own state changes, System Settings, windows and the shortcut recorder.
public struct NotchActions {
    public var send: (Notch.Event) -> Void
    public var allowScreen: () -> Void
    public var openInspector: () -> Void
    public var shortcut: () -> AnyView

    public init(send: @escaping (Notch.Event) -> Void, allowScreen: @escaping () -> Void,
                openInspector: @escaping () -> Void, shortcut: @escaping () -> AnyView) {
        (self.send, self.allowScreen, self.openInspector, self.shortcut) = (send, allowScreen, openInspector, shortcut)
    }
}

extension NotchState {
    var radius: CGFloat {
        switch self {
        case .closed, .live: Tokens.Radius.closed
        case .peek: Tokens.Radius.peek
        case .settings: Tokens.Radius.settings
        }
    }

    var open: Bool {
        switch self {
        case .peek, .settings: true
        default: false
        }
    }
}
