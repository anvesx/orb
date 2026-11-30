import AVFoundation
import OrbKit
import SwiftUI

/// The settings inside the notch (notch-ui.md section 4): a sidebar of four sections and the chosen one.
struct NotchSettings: View {
    @Bindable var model: AppModel
    let section: NotchSection
    let notchHeight: CGFloat
    let actions: NotchActions

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                HStack(spacing: 7) {
                    Logo().frame(width: 15, height: 15)
                    Text("orb").font(Tokens.Font.wordmark).foregroundStyle(Tokens.Colour.ink)
                }
                Spacer()
                IconButton(icon: "xmark", label: "Close settings") { actions.send(.closeSettings) }
            }
            .padding(.horizontal, Tokens.Space.xl)
            .frame(height: max(notchHeight, 32) + Tokens.Space.s)
            HStack(spacing: 0) {
                Sidebar(section: section, accent: model.settings.accent, send: actions.send,
                        openInspector: actions.openInspector)
                Rectangle().fill(Tokens.Colour.hairline).frame(width: 0.5)
                ScrollView {
                    page.padding(.horizontal, Tokens.Space.xxl).padding(.vertical, Tokens.Space.xl)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.never)
                .id(section)
            }
        }
        .arrives()
        .onAppear { model.refresh() }
    }

    @ViewBuilder var page: some View {
        switch section {
        case .general: GeneralPage(model: model, shortcut: actions.shortcut())
        case .voice: VoicePage(model: model)
        case .screen: ScreenPage(model: model, allowScreen: actions.allowScreen)
        case .cursor: CursorPage(model: model)
        }
    }
}

extension NotchSection {
    var title: String {
        switch self {
        case .general: "General"
        case .voice: "Voice"
        case .screen: "Screen"
        case .cursor: "Cursor"
        }
    }

    var icon: String {
        switch self {
        case .general: "slider.horizontal.3"
        case .voice: "waveform"
        case .screen: "eye"
        case .cursor: "cursorarrow.motionlines"
        }
    }

    var line: String {
        switch self {
        case .general: "How you call orb, and the service behind it."
        case .voice: "How orb sounds. A change applies from your next call."
        case .screen: "What orb may see while you talk."
        case .cursor: "orb's colour beside your pointer and in its drawings."
        }
    }
}

struct Sidebar: View {
    let section: NotchSection
    let accent: Accent
    let send: (Notch.Event) -> Void
    let openInspector: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(NotchSection.allCases, id: \.self) { s in
                SidebarItem(section: s, selected: s == section, accent: accent) { send(.openSettings(s)) }
            }
            Spacer()
            Button(action: openInspector) {
                Label("Inspector", systemImage: "list.bullet.rectangle").font(Tokens.Font.caption)
                    .foregroundStyle(Tokens.Colour.ink3)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, Tokens.Space.m)
            .padding(.bottom, Tokens.Space.l)
        }
        .padding(.horizontal, Tokens.Space.m)
        .padding(.top, Tokens.Space.xs)
        .frame(width: 184, alignment: .leading)
    }
}

struct SidebarItem: View {
    let section: NotchSection
    let selected: Bool
    let accent: Accent
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: section.icon).font(.system(size: 12.5, weight: .medium)).frame(width: 18)
                Text(section.title).font(selected ? Tokens.Font.bodyStrong : Tokens.Font.body)
                Spacer()
                if selected { AccentDot(accent: accent, size: 5) }
            }
            .foregroundStyle(selected ? Tokens.Colour.ink : hover ? Tokens.Colour.ink : Tokens.Colour.ink2)
            .padding(.horizontal, Tokens.Space.m)
            .frame(height: 32)
            .background(RoundedRectangle(cornerRadius: Tokens.Radius.control)
                .fill(selected ? Tokens.Colour.raised : hover ? Tokens.Colour.well : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Tokens.Motion.hover) { hover = h } }
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

struct PageHeader: View {
    let section: NotchSection

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(section.title).font(Tokens.Font.title).foregroundStyle(Tokens.Colour.ink)
            Text(section.line).font(Tokens.Font.caption).foregroundStyle(Tokens.Colour.ink3)
        }
        .padding(.bottom, Tokens.Space.s)
    }
}

// MARK: - General

struct GeneralPage: View {
    @Bindable var model: AppModel
    let shortcut: AnyView

    var body: some View {
        let accent = model.settings.accent
        VStack(alignment: .leading, spacing: Tokens.Space.xxl) {
            PageHeader(section: .general)
            SettingsGroup(title: "Talk") {
                SettingsRow(title: "Hold to talk", detail: "Hold the keys, ask, let go.") { shortcut }
                ToggleRow(title: "Double-tap ⌥ for hands-free", detail: model.doubleTapBlocked ?? "Talk without holding a key; double-tap again to stop.",
                          isOn: $model.settings.doubleTapOption, accent: accent)
                SettingsRow(title: "Keep the call up", detail: "After your last word, before orb hangs up.") {
                    MinuteStepper(minutes: $model.settings.idleMinutes)
                }
            }
            SettingsGroup(title: "Service") {
                SettingsRow(title: "Agent service", detail: model.serviceUp == true ? "Running" : model.serviceUp == false ? "Not running: start it with make dev-gemini" : "Checking…") {
                    HStack(spacing: Tokens.Space.s) {
                        Circle().fill(model.serviceUp == true ? Tokens.Colour.listen : model.serviceUp == false ? Tokens.Colour.alert : Tokens.Colour.ink3)
                            .frame(width: 6, height: 6)
                        TextField("", text: $model.settings.serviceURL)
                            .textFieldStyle(.plain).font(Tokens.Font.mono).foregroundStyle(Tokens.Colour.ink2)
                            .frame(width: 170)
                            .padding(.horizontal, 8).frame(height: 26)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Tokens.Colour.well))
                            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Tokens.Colour.hairline, lineWidth: 0.5))
                            .onSubmit { model.refresh() }
                    }
                }
            }
        }
    }
}

/// − 3 min +
struct MinuteStepper: View {
    @Binding var minutes: Double

    var body: some View {
        HStack(spacing: 0) {
            step("minus") { minutes = max(1, minutes - 1) }
            Text("\(Int(minutes)) min").font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(Tokens.Colour.ink).frame(width: 52)
            step("plus") { minutes = min(15, minutes + 1) }
        }
        .frame(height: 26)
        .overlay(Capsule().strokeBorder(Tokens.Colour.hairline, lineWidth: 0.5))
    }

    func step(_ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 10, weight: .bold)).foregroundStyle(Tokens.Colour.ink2)
                .frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Voice

struct VoicePage: View {
    @Bindable var model: AppModel
    @State private var filter: VoiceInfo.Gender?
    @State private var player = SamplePlayer()

    var body: some View {
        let accent = model.settings.accent
        let catalog = model.voices
        let chosen = model.settings.voice ?? catalog?.defaultVoice
        VStack(alignment: .leading, spacing: Tokens.Space.xxl) {
            PageHeader(section: .voice)
            SettingsGroup(title: "Engine") {
                SettingsRow(title: "How orb thinks",
                            detail: model.settings.engine == .live
                                ? "One realtime model hears, thinks and speaks."
                                : "A brain writes what orb says and draws; Gemini hears and speaks. From your next call.") {
                    Pills(options: [(VoiceEngine.live, "Live"), (.core, "Core")],
                          selection: $model.settings.engine, accent: accent)
                }
                if model.settings.engine == .core {
                    SettingsRow(title: "Brain", detail: "Claude (this Mac) uses your Claude login; it is slower.") {
                        Pills(options: Brains.all.map { ($0.id as String?, $0.name) }, selection: Binding(
                            get: { model.settings.brain ?? Brains.standard },
                            set: { model.settings.brain = $0 }), accent: accent)
                    }
                }
            }
            if model.settings.engine == .live, let models = model.gemini?.models, models.count > 1 {
                SettingsGroup(title: "Model") {
                    SettingsRow(title: "Voice model", detail: nil) {
                        Pills(options: models.map { ($0 as String?, Self.short($0)) }, selection: Binding(
                            get: { model.settings.voiceModel ?? model.gemini?.defaultModel },
                            set: { model.settings.voiceModel = $0 }), accent: accent)
                    }
                }
            }
            VStack(alignment: .leading, spacing: Tokens.Space.m) {
                HStack {
                    Text("VOICES").font(Tokens.Font.overline).tracking(0.6).foregroundStyle(Tokens.Colour.ink3)
                    Spacer()
                    Pills(options: [(nil, "All"), (.female, "Female"), (.male, "Male")], selection: $filter, accent: accent)
                }
                if let voices = catalog?.voices.filter({ filter == nil || $0.gender == filter }), !voices.isEmpty {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Tokens.Space.s), count: 4),
                              spacing: Tokens.Space.s) {
                        ForEach(voices) { v in
                            VoiceTile(voice: v, selected: v.id == chosen, playing: player.playing == v.id,
                                      loading: player.loading == v.id, accent: accent,
                                      choose: { model.settings.voice = v.id },
                                      play: { player.toggle(v, from: model) })
                        }
                    }
                } else {
                    Text(model.serviceUp == false ? "Start the agent service to see the voices." : "Loading the voices…")
                        .font(Tokens.Font.caption).foregroundStyle(Tokens.Colour.ink3)
                }
            }
            if model.settings.engine == .live {  // the live model's own tools; the voice core has none yet
                SettingsGroup(title: "Behaviour") {
                    ToggleRow(title: "orb personas", detail: "Before each reply orb's rules choose the role it speaks in.",
                              isOn: $model.settings.personas, accent: accent)
                    ToggleRow(title: "Google Search", detail: "orb may look up facts that change over time.",
                              isOn: $model.settings.webSearch, accent: accent)
                    ToggleRow(title: "Read files",
                              detail: "orb may read files anywhere on this Mac when you ask, and sends their text to the voice model. Messages, mail, chats, keys and passwords stay private.",
                              isOn: $model.settings.files, accent: accent)
                }
            }
        }
        .onDisappear { player.stop() }
    }

    /// "gemini-3.8-live-extended-thinking" -> "3.8 Live, extended thinking"
    static func short(_ id: String) -> String {
        let parts = id.replacingOccurrences(of: "gemini-", with: "").split(separator: "-").map(String.init)
        guard parts.count >= 2 else { return id }
        let head = "\(parts[0]) \(parts[1].capitalized)"
        return parts.count > 2 ? head + ", " + parts.dropFirst(2).joined(separator: " ") : head
    }
}

struct VoiceTile: View {
    let voice: VoiceInfo
    let selected: Bool
    let playing: Bool
    let loading: Bool
    let accent: Accent
    let choose: () -> Void
    let play: () -> Void
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .top) {
                Text(voice.name).font(Tokens.Font.bodyStrong).foregroundStyle(Tokens.Colour.ink).lineLimit(1)
                Spacer(minLength: 2)
                if selected { AccentDot(accent: accent, size: 5).padding(.top, 5) }
            }
            Text(voice.tone).font(Tokens.Font.caption).foregroundStyle(Tokens.Colour.ink2).lineLimit(1)
            Spacer(minLength: 0)
            HStack {
                Text(voice.gender?.rawValue.capitalized ?? "").font(.system(size: 10.5)).foregroundStyle(Tokens.Colour.ink3)
                Spacer()
                Button(action: play) {
                    Group {
                        if loading { ProgressView().controlSize(.mini) } else {
                            Image(systemName: playing ? "stop.fill" : "play.fill").font(.system(size: 8.5, weight: .bold))
                        }
                    }
                    .foregroundStyle(playing ? Color.black : Tokens.Colour.ink)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(playing ? Tokens.Colour.accent(accent) : Color.white.opacity(0.1)))
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .opacity(hover || playing || loading ? 1 : 0)
                .accessibilityLabel(playing ? "Stop \(voice.name)" : "Play \(voice.name)")
            }
        }
        .padding(Tokens.Space.m)
        .frame(height: 84)
        .background(RoundedRectangle(cornerRadius: Tokens.Radius.tile).fill(selected || hover ? Tokens.Colour.raised : Tokens.Colour.well))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.tile)
            .strokeBorder(selected ? Tokens.Colour.accent(accent).opacity(0.75) : Tokens.Colour.hairline, lineWidth: selected ? 1 : 0.5))
        .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.tile))
        .onTapGesture(perform: choose)
        .onHover { h in withAnimation(Tokens.Motion.hover) { hover = h } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(voice.name), \(voice.tone)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

/// Plays one voice's sample at a time.
@MainActor @Observable
final class SamplePlayer {
    var playing: String?
    var loading: String?
    @ObservationIgnored var player: AVAudioPlayer?
    @ObservationIgnored var ends: Task<Void, Never>?

    func toggle(_ voice: VoiceInfo, from model: AppModel) {
        if playing == voice.id { return stop() }
        stop()
        loading = voice.id
        Task {
            let data = await model.sample(voice)
            guard loading == voice.id else { return }
            loading = nil
            guard let data, let p = try? AVAudioPlayer(data: data) else { return }
            player = p
            p.play()
            playing = voice.id
            ends = Task { [weak self] in
                try? await Task.sleep(for: .seconds(p.duration + 0.1))
                if !Task.isCancelled, self?.playing == voice.id { self?.playing = nil }
            }
        }
    }

    func stop() {
        player?.stop()
        ends?.cancel()
        (player, playing, loading) = (nil, nil, nil)
    }
}

// MARK: - Screen

struct ScreenPage: View {
    @Bindable var model: AppModel
    let allowScreen: () -> Void

    var body: some View {
        let accent = model.settings.accent
        VStack(alignment: .leading, spacing: Tokens.Space.xxl) {
            PageHeader(section: .screen)
            SettingsGroup(title: "During a call") {
                ToggleRow(title: "Let orb see my screen",
                          detail: "orb sees the display under your pointer, reads its text when you ask, and points at what it explains. Nothing is shared outside a call.",
                          isOn: $model.settings.screen, accent: accent)
                SettingsRow(title: "Screen Recording", detail: model.screenAllowed == false
                            ? "macOS has not allowed orb yet." : "Allowed in System Settings.") {
                    if model.screenAllowed == false {
                        CapsuleButton(title: "Allow", icon: "lock.open", action: allowScreen)
                    } else {
                        Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Tokens.Colour.listen)
                    }
                }
            }
        }
    }
}

// MARK: - Cursor

struct CursorPage: View {
    @Bindable var model: AppModel

    var body: some View {
        let accent = model.settings.accent
        VStack(alignment: .leading, spacing: Tokens.Space.xxl) {
            PageHeader(section: .cursor)
            VStack(alignment: .leading, spacing: Tokens.Space.m) {
                Text("COLOUR").font(Tokens.Font.overline).tracking(0.6).foregroundStyle(Tokens.Colour.ink3)
                HStack(spacing: Tokens.Space.m) {
                    ForEach(Accent.allCases, id: \.self) { a in
                        Swatch(accent: a, selected: a == accent) { model.settings.accent = a }
                    }
                }
            }
            SettingsGroup(title: "Beside the pointer") {
                ToggleRow(title: "Show orb during a call", detail: "A small orb follows your pointer and points with it.",
                          isOn: $model.settings.companion, accent: accent)
                ToggleRow(title: "Show the latest words", detail: "A bubble with what orb is saying.",
                          isOn: $model.settings.bubble, accent: accent)
            }
        }
    }
}

/// An accent, shown as the companion orb in that colour.
struct Swatch: View {
    let accent: Accent
    let selected: Bool
    let choose: () -> Void
    @State private var hover = false

    var body: some View {
        let colour = Tokens.Colour.accent(accent)
        VStack(spacing: Tokens.Space.s) {
            ZStack {
                Circle().fill(RadialGradient(colors: [colour.opacity(0.95), colour.opacity(0.55), colour.opacity(0.15)],
                                             center: UnitPoint(x: 0.38, y: 0.34), startRadius: 1, endRadius: 18))
                    .frame(width: 28, height: 28)
                    .shadow(color: colour.opacity(0.75), radius: selected ? 10 : 5)
                Circle().strokeBorder(colour.opacity(0.6), lineWidth: 1).frame(width: 40, height: 40)
                    .opacity(selected ? 1 : 0)
            }
            .frame(height: 44)
            Text(accent.name).font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Tokens.Colour.ink : Tokens.Colour.ink2)
        }
        .frame(width: 96, height: 96)
        .background(RoundedRectangle(cornerRadius: Tokens.Radius.tile).fill(selected || hover ? Tokens.Colour.raised : Tokens.Colour.well))
        .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.tile)
            .strokeBorder(selected ? colour.opacity(0.7) : Tokens.Colour.hairline, lineWidth: selected ? 1 : 0.5))
        .contentShape(RoundedRectangle(cornerRadius: Tokens.Radius.tile))
        .onTapGesture(perform: choose)
        .onHover { h in withAnimation(Tokens.Motion.hover) { hover = h } }
        .accessibilityLabel(accent.name)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}
