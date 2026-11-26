import AppKit
import OrbKit
import OrbUI
import SwiftUI

/// Every state of the notch, drawn by the real views (notch-ui.md, UI-7): `swift run orb-gallery <out> notch`. The
/// voices come from the agent service when it runs.
@MainActor
func notchSheets() async throws {
    _ = NSApplication.shared
    var settings = Settings()
    settings.voice = "Kore"
    let model = AppModel(transport: StillVoice(), settings: settings, microphone: { false })
    model.refresh()
    try? await Task.sleep(for: .seconds(1.5))
    let presence = NotchPresence()
    presence.notchSize = CGSize(width: 185, height: 32)
    let actions = NotchActions(send: { _ in }, allowScreen: {}, openInspector: {}, shortcut: {
        AnyView(Text("⌥ Space").font(.system(size: 12, weight: .medium, design: .rounded)).foregroundStyle(.white.opacity(0.8))
            .padding(.horizontal, 10).frame(height: 26).overlay(Capsule().strokeBorder(.white.opacity(0.12))))
    })
    let states: [(String, Notch.Event?)] = [("live", .call(true)), ("peek", .pointerEntered)]
        + NotchSection.allCases.map { ("settings-\($0.rawValue)", .openSettings($0)) }
    for (name, event) in states {
        presence.notch = Notch()
        if let event { presence.notch.apply(event) }
        let size = NotchView.windowSize(presence.state, notch: presence.notchSize)
        let view = ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.22, green: 0.27, blue: 0.36), Color(red: 0.42, green: 0.36, blue: 0.40)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            NotchView(model: model, presence: presence, actions: actions)
        }
        .frame(width: size.width + 80, height: size.height + 40)
        try snapshot(view, size: CGSize(width: size.width + 80, height: size.height + 40), to: "notch-\(name).png")
    }
}

/// A view drawn through an AppKit hosting view, so text fields and scroll views draw as in the app.
@MainActor
func snapshot<V: View>(_ view: V, size: CGSize, to name: String) throws {
    let host = NSHostingView(rootView: view)
    host.frame = CGRect(origin: .zero, size: size)
    let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date.now.addingTimeInterval(0.6))  // the content's arrival animation
    let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
    host.cacheDisplay(in: host.bounds, to: rep)
    let url = out.appendingPathComponent(name)
    try rep.representation(using: .png, properties: [:])!.write(to: url)
    print("wrote \(url.path)")
}

/// A transport that never connects: the gallery shows the notch without a call.
final class StillVoice: VoiceTransport, @unchecked Sendable {
    let levels = AudioLevels()
    func connect(url: String, token: String) async throws -> AsyncStream<VoiceEvent> { AsyncStream { $0.finish() } }
    func setMicrophone(_ on: Bool) async throws {}
    func serve(_ method: String, _ handler: @escaping @Sendable (String) async -> String) async {}
    func startScreen() async -> ScreenSink? { nil }
    func disconnect() async {}
}
