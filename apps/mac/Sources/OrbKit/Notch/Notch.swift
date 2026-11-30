import CoreGraphics

/// The settings sections in the notch (notch-ui.md section 4).
public enum NotchSection: String, CaseIterable, Sendable {
    case general, voice, screen, cursor
}

/// What the notch shows (notch-ui.md section 1).
public enum NotchState: Equatable, Sendable {
    case closed, live, peek, settings(NotchSection)
}

/// The notch's state from three facts: is a call on, is the pointer on the notch, are the settings open.
public struct Notch: Equatable, Sendable {
    public static let wing: CGFloat = 64
    public static let peekWidth: CGFloat = 520
    public static let peekHeight: CGFloat = 184
    public static let settingsSize = CGSize(width: 720, height: 468)

    public enum Event: Sendable {
        case pointerEntered, pointerLeft, call(Bool), openSettings(NotchSection), closeSettings
        /// A fresh failure to show (docs/design/failures.md): it opens the peek without the pointer.
        case alert(Bool)
    }

    public var callOn = false
    public var pointerIn = false
    public var alert = false
    public var section: NotchSection?

    public init() {}

    public var state: NotchState {
        if let section { return .settings(section) }
        if pointerIn || alert { return .peek }
        return callOn ? .live : .closed
    }

    public mutating func apply(_ event: Event) {
        switch event {
        case .pointerEntered: pointerIn = true
        case .pointerLeft: pointerIn = false
        case .call(let on): callOn = on
        case .alert(let on): alert = on
        case .openSettings(let s): section = s
        case .closeSettings:
            section = nil
            pointerIn = false
        }
    }

    /// The shape's size in a state, for a notch of `notch`'s size.
    public static func size(of state: NotchState, notch: CGSize) -> CGSize {
        switch state {
        case .closed: notch
        case .live: CGSize(width: notch.width + 2 * wing, height: notch.height)
        case .peek: CGSize(width: max(peekWidth, notch.width + 2 * wing), height: peekHeight)
        case .settings: settingsSize
        }
    }
}

/// Where the notch is on a screen: the hardware notch between the two menu bar areas, or a virtual one at the top
/// centre of a screen without one.
public struct NotchGeometry: Equatable, Sendable {
    public static let virtualWidth: CGFloat = 200
    public static let strip: CGFloat = 6
    public static let margin: CGFloat = 8

    public let screen: CGRect
    public let notch: CGRect
    public let hardware: Bool

    /// `left` and `right` are the screen's `auxiliaryTopLeftArea` and `auxiliaryTopRightArea`.
    public init(screen: CGRect, safeTop: CGFloat, left: CGRect?, right: CGRect?, menuBar: CGFloat) {
        self.screen = screen
        if safeTop > 0, let left, let right, right.minX > left.maxX {
            notch = CGRect(x: left.maxX, y: screen.maxY - safeTop, width: right.minX - left.maxX, height: safeTop)
            hardware = true
        } else {
            notch = CGRect(x: screen.midX - Self.virtualWidth / 2, y: screen.maxY - menuBar, width: Self.virtualWidth,
                           height: menuBar)
            hardware = false
        }
    }

    /// A shape of `size`, its top on the screen's top edge, centred on the notch.
    public func frame(for size: CGSize) -> CGRect {
        CGRect(x: notch.midX - size.width / 2, y: screen.maxY - size.height, width: size.width, height: size.height)
    }

    /// Where the pointer keeps (or brings) the notch out: the shape and a margin; closed without a hardware notch,
    /// only a thin strip at the top, so the menu bar stays usable.
    public func hotZone(for state: NotchState) -> CGRect {
        if state == .closed && !hardware {
            return CGRect(x: notch.minX, y: screen.maxY - Self.strip, width: notch.width, height: Self.strip)
        }
        return frame(for: Notch.size(of: state, notch: notch.size)).insetBy(dx: -Self.margin, dy: -Self.margin)
    }
}
