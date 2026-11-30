import AppKit
import OrbKit
import OrbUI
import SwiftUI

/// The notch's window (notch-ui.md section 1): a borderless panel on the screen's top edge, centred on the notch and
/// as big as the shape of the state, so the rest of the screen stays clickable. The pointer is checked 20 times a
/// second against the shape: 120 ms on it opens the peek, 400 ms off closes it. The settings stay open until a click
/// outside or Esc.
@MainActor
final class NotchWindow {
    static let dwell = 0.12, leave = 0.4, shrinkAfter = 0.45

    let panel = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let presence = NotchPresence()
    let model: AppModel
    var geometry: NotchGeometry
    var timer: Timer?
    var enteredAt: Date?, leftAt: Date?
    var alertFailure: Failure?, alertAt: Date?
    static let alertShown: TimeInterval = 10
    var outsideClicks: Any?, keys: Any?
    var shrink: Task<Void, Never>?

    init(model: AppModel) {
        self.model = model
        geometry = Self.geometry()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar + 1
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        presence.notchSize = geometry.notch.size
        presence.hardware = geometry.hardware
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
    }

    func show(_ actions: NotchActions) {
        let host = NSHostingView(rootView: NotchView(model: model, presence: presence, actions: actions))
        host.sizingOptions = []
        panel.contentView = host
        place(presence.state)
        panel.orderFrontRegardless()
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    /// The main screen's notch, or a virtual one at its top centre.
    static func geometry() -> NotchGeometry {
        let screen = NSScreen.screens.first ?? NSScreen.main!
        return NotchGeometry(screen: screen.frame, safeTop: screen.safeAreaInsets.top, left: screen.auxiliaryTopLeftArea,
                             right: screen.auxiliaryTopRightArea, menuBar: NSStatusBar.system.thickness)
    }

    func screensChanged() {
        geometry = Self.geometry()
        presence.notchSize = geometry.notch.size
        presence.hardware = geometry.hardware
        place(presence.state)
    }

    func tick() {
        let callOn = model.call.phase != .idle
        if callOn != presence.notch.callOn { send(.call(callOn)) }
        let now = Date.now
        // a fresh failure opens the peek for a while, so it is seen without the pointer (docs/design/failures.md)
        if model.call.failure != alertFailure {
            alertFailure = model.call.failure
            alertAt = alertFailure == nil ? nil : now
        }
        let alert = alertAt.map { now.timeIntervalSince($0) < Self.alertShown } ?? false
        if alert != presence.notch.alert { send(.alert(alert)) }
        if geometry.hotZone(for: presence.state).contains(NSEvent.mouseLocation) {
            leftAt = nil
            if !presence.notch.pointerIn {
                enteredAt = enteredAt ?? now
                if now.timeIntervalSince(enteredAt!) >= Self.dwell { send(.pointerEntered) }
            }
        } else {
            enteredAt = nil
            if presence.notch.pointerIn {
                leftAt = leftAt ?? now
                if now.timeIntervalSince(leftAt!) >= Self.leave { send(.pointerLeft) }
            }
        }
    }

    func send(_ event: Notch.Event) {
        let before = presence.state
        presence.notch.apply(event)
        let after = presence.state
        guard after != before else { return }
        if case .settings = after { model.refresh() }
        changed(from: before, to: after)
    }

    func changed(from before: NotchState, to after: NotchState) {
        let grows = NotchView.windowSize(after, notch: geometry.notch.size).area
            >= NotchView.windowSize(before, notch: geometry.notch.size).area
        shrink?.cancel()
        if grows {
            place(after)
        } else {  // the shape animates down inside the big window first
            shrink = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.shrinkAfter))
                guard !Task.isCancelled, let self else { return }
                self.place(self.presence.state)
            }
        }
        let open = after == .peek || { if case .settings = after { true } else { false } }()
        panel.ignoresMouseEvents = !open
        if case .settings = after { settingsOpened() } else { settingsClosed() }
    }

    func place(_ state: NotchState) {
        let size = NotchView.windowSize(state, notch: geometry.notch.size)
        panel.setFrame(geometry.frame(for: size), display: true)
    }

    func settingsOpened() {
        panel.makeKey()
        if outsideClicks == nil {
            outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { self?.send(.closeSettings) }
            }
        }
        if keys == nil {
            keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
                guard e.keyCode == 53 else { return e }  // Esc
                MainActor.assumeIsolated { self?.send(.closeSettings) }
                return nil
            }
        }
    }

    func settingsClosed() {
        if let m = outsideClicks { NSEvent.removeMonitor(m) }
        if let m = keys { NSEvent.removeMonitor(m) }
        (outsideClicks, keys) = (nil, nil)
        if panel.isKeyWindow { panel.resignKey() }
    }

    /// Opens the settings at a section, or closes them when they are open.
    func toggleSettings(_ section: NotchSection = .general) {
        if case .settings = presence.state { send(.closeSettings) } else { send(.openSettings(section)) }
    }
}

/// A non-activating panel that can still take keys: the service URL field and the shortcut recorder.
final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

extension CGSize {
    var area: CGFloat { width * height }
}
