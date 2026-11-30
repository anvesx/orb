import OrbKit
import SwiftUI

/// orb's one surface (notch-ui.md): the notch grows out of the hardware notch for a call, a peek or the settings, and
/// goes back into it. The window is as big as the shape; the shape is top-centred in it.
public struct NotchView: View {
    public static let shadow: CGFloat = 28

    let model: AppModel
    let presence: NotchPresence
    let actions: NotchActions

    public init(model: AppModel, presence: NotchPresence, actions: NotchActions) {
        (self.model, self.presence, self.actions) = (model, presence, actions)
    }

    /// The window that holds the shape of `state`: the shape, its shoulders and room for its shadow.
    public static func windowSize(_ state: NotchState, notch: CGSize) -> CGSize {
        let body = Notch.size(of: state, notch: notch)
        return CGSize(width: body.width + 2 * Tokens.Radius.shoulder + 2 * shadow, height: body.height + shadow)
    }

    public var body: some View {
        let state = presence.state
        let size = Notch.size(of: state, notch: presence.notchSize)
        ZStack(alignment: .top) {
            NotchShape(bottom: state.radius, shoulder: Tokens.Radius.shoulder)
                .fill(Tokens.Colour.notch)
                .frame(width: size.width + 2 * Tokens.Radius.shoulder, height: size.height)
                .shadow(color: .black.opacity(state.open ? 0.55 : 0), radius: 22, y: 10)
            content(state)
                .frame(width: size.width, height: size.height, alignment: .top)
                .clipShape(NotchShape(bottom: state.radius, shoulder: 0))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .opacity(state == .closed && !presence.hardware ? 0 : 1)
        .animation(Tokens.Motion.open, value: state)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder func content(_ state: NotchState) -> some View {
        switch state {
        case .closed: Color.clear
        case .live: LiveWings(model: model, notch: presence.notchSize).transition(.opacity)
        case .peek:
            PeekView(model: model, notchHeight: presence.notchSize.height, actions: actions)
                .transition(.opacity)
        case .settings(let section):
            NotchSettings(model: model, section: section, notchHeight: presence.notchSize.height, actions: actions)
                .transition(.opacity)
        }
    }
}

/// A call with the notch closed: the orb on the left wing, the voice's level on the right.
struct LiveWings: View {
    let model: AppModel
    let notch: CGSize

    var body: some View {
        let mood = Mood(model.call, youSpeaking: model.youSpeaking)
        HStack(spacing: 0) {
            OrbView(mood: mood) { [levels = model.levels] in mood == .speaking ? levels.orb : levels.you }
                .frame(width: 20, height: 20)
                .frame(width: Notch.wing)
            Spacer(minLength: notch.width)
            LevelBars(mood: mood, levels: model.levels, accent: model.settings.accent)
                .frame(width: Notch.wing)
        }
        .frame(height: notch.height)
    }
}

/// Five bars that move with whoever speaks, in the state's colour; a slow breath otherwise.
struct LevelBars: View {
    var mood: Mood
    var levels: AudioLevels
    var accent: Accent
    @State private var smoother = Smoother()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { t in
            let level = CGFloat(smoother.value.step(mood == .speaking ? levels.orb : levels.you))
            let time = t.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2.5) {
                ForEach(0..<5, id: \.self) { i in
                    let wave = 0.5 + 0.5 * sin(time * 6 + Double(i) * 1.1)
                    Capsule().fill(mood.tint(accent))
                        .frame(width: 2.5, height: 4 + 12 * max(0.12, level * (0.6 + 0.4 * wave)))
                }
            }
        }
        .frame(height: 18)
    }
}

/// The pointer on the notch: the orb and its state, the last words, what orb can use, talk and the settings.
struct PeekView: View {
    let model: AppModel
    let notchHeight: CGFloat
    let actions: NotchActions

    var body: some View {
        let mood = Mood(model.call, youSpeaking: model.youSpeaking)
        let accent = model.settings.accent
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            HStack(spacing: Tokens.Space.m) {
                OrbView(mood: mood) { [levels = model.levels] in mood == .speaking ? levels.orb : levels.you }
                    .frame(width: 34, height: 34)
                    .shadow(color: mood.tint(accent).opacity(mood == .idle ? 0 : 0.5), radius: 8)
                VStack(alignment: .leading, spacing: 1) {
                    Text(stateLine(mood)).font(Tokens.Font.state)
                        .foregroundStyle(model.call.failure != nil ? Tokens.Colour.alert
                                         : mood == .idle || mood == .ready ? Tokens.Colour.ink : mood.tint(accent))
                        .contentTransition(.opacity)
                    Text(subline).font(Tokens.Font.caption).foregroundStyle(Tokens.Colour.ink3).lineLimit(1)
                }
                Spacer()
                IconButton(icon: "gearshape", label: "Settings") { actions.send(.openSettings(.general)) }
            }
            if let failure = model.call.failure {
                FailureCard(failure: failure, model: model, openSettings: { actions.send(.openSettings(.voice)) })
            } else {
                words
            }
            HStack(spacing: Tokens.Space.s) {
                SensesRow(model: model, allowScreen: actions.allowScreen)
                Spacer(minLength: 0)
                if model.call.phase != .idle {
                    CapsuleButton(title: "Hang up", icon: "phone.down.fill", tint: Tokens.Colour.alert) { model.hangUp() }
                }
                TalkButton(model: model, shortcut: model.talkShortcut, accent: accent)
            }
        }
        .padding(.horizontal, Tokens.Space.xl)
        .padding(.top, notchHeight + Tokens.Space.s)
        .padding(.bottom, Tokens.Space.l)
        .arrives()
    }

    var subline: String {
        if let warning = model.warning { return warning }
        if model.call.phase == .idle { return "Hold \(model.talkShortcut) and ask about anything on your screen" }
        return model.call.handsFree ? "Hands-free · double-tap ⌥ to stop" : "Hold \(model.talkShortcut) to talk"
    }

    @ViewBuilder var words: some View {
        let c = model.captions
        let (text, mine) = !c.orb.isEmpty ? (c.orb, false) : (c.you, true)
        Text(text.isEmpty ? "Your last exchange shows here." : text)
            .font(Tokens.Font.words)
            .foregroundStyle(text.isEmpty ? Tokens.Colour.ink3 : mine ? Tokens.Colour.ink2 : Tokens.Colour.ink)
            .lineLimit(2)
            .truncationMode(.head)
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .topLeading)
            .textSelection(.enabled)
    }

    func stateLine(_ mood: Mood) -> String {
        if let failure = model.call.failure { return failure.title }
        if model.call.reconnecting { return "Reconnecting…" }
        switch mood {
        case .idle: return "orb"
        case .listening: return model.youSpeaking ? "Hearing you…" : "Speak now"
        default: return mood.words
        }
    }
}

/// What went wrong, in orb's words, and what you can do about it (docs/design/failures.md).
struct FailureCard: View {
    let failure: Failure
    let model: AppModel
    let openSettings: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: Tokens.Space.m) {
            Circle().fill(failure.fatal ? Tokens.Colour.alert : Tokens.Colour.ink2).frame(width: 8, height: 8)
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: Tokens.Space.s) {
                Text(failure.say).font(Tokens.Font.words).foregroundStyle(Tokens.Colour.ink).lineLimit(2)
                HStack(spacing: Tokens.Space.s) {
                    ForEach(failure.actions, id: \.self) { action in
                        switch action {
                        case .tryAgain: CapsuleButton(title: "Try again", icon: "arrow.clockwise", prominent: true) { model.retry() }
                        case .useCore: CapsuleButton(title: "Use Core", icon: "waveform") { model.useCore() }
                        case .openSettings: CapsuleButton(title: "Settings", icon: "gearshape") { openSettings() }
                        }
                    }
                }
            }
            Spacer(minLength: 0)
            IconButton(icon: "xmark", label: "Dismiss") { model.dismissFailure() }
        }
        .frame(maxWidth: .infinity, minHeight: 40, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(failure.title)
    }
}

struct IconButton: View {
    var icon: String
    var label: String
    var action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 13, weight: .medium))
                .foregroundStyle(hover ? Tokens.Colour.ink : Tokens.Colour.ink2)
                .frame(width: 28, height: 28)
                .background(Circle().fill(hover ? Tokens.Colour.raised : .clear))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(Tokens.Motion.hover) { hover = h } }
        .accessibilityLabel(label)
    }
}

/// What orb can use besides your voice: the screen (and what it read there) and Google Search.
struct SensesRow: View {
    let model: AppModel
    let allowScreen: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            screen
            if model.settings.webSearch, model.settings.engine == .live { Sense(icon: "globe", text: "Search", live: false) }
            if model.settings.files, model.settings.engine == .live {
                Sense(icon: "doc.text", text: model.reading.map { "Read \($0)" } ?? "Files", live: model.reading != nil)
            }
        }
    }

    @ViewBuilder var screen: some View {
        if !model.settings.screen {
            Sense(icon: "eye.slash", text: "Screen off", live: false)
        } else if model.screenAllowed == false {
            Button(action: allowScreen) { Sense(icon: "eye.trianglebadge.exclamationmark", text: "Allow screen", live: false) }
                .buttonStyle(.plain)
                .help("Allow orb in System Settings › Privacy & Security › Screen Recording.")
        } else {
            Sense(icon: "eye", text: model.sharing ? (model.seeing.map { "Sees \($0)" } ?? "Sees your screen") : "Screen",
                  live: model.sharing)
        }
    }
}

struct Sense: View {
    var icon: String
    var text: String
    var live: Bool

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 10, weight: .semibold))
            Text(text).font(.system(size: 11.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: 150)
                .fixedSize(horizontal: true, vertical: false)
            if live { Circle().fill(Tokens.Colour.listen).frame(width: 5, height: 5).shadow(color: Tokens.Colour.listen, radius: 3) }
        }
        .foregroundStyle(live ? Tokens.Colour.ink : Tokens.Colour.ink2)
        .padding(.horizontal, 9)
        .frame(height: 24)
        .background(Capsule().strokeBorder(Tokens.Colour.hairline, lineWidth: 0.5))
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// Press and hold to talk, like the shortcut.
struct TalkButton: View {
    let model: AppModel
    let shortcut: String
    var accent: Accent
    @State private var held = false

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: held ? "waveform" : "mic.fill").font(.system(size: 11, weight: .semibold))
            Text(held ? "Listening" : "Hold to talk").font(.system(size: 12, weight: .semibold))
        }
        .foregroundStyle(Color.black)
        .padding(.horizontal, 13)
        .frame(height: 28)
        .background(Capsule().fill(held ? Tokens.Colour.listen : Tokens.Colour.ink))
        .scaleEffect(held ? 0.97 : 1)
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: held)
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in if !held { held = true; model.talkDown() } }
            .onEnded { _ in held = false; model.talkUp() })
        .help("Or hold \(shortcut)")
        .accessibilityLabel("Hold to talk")
        .accessibilityAddTraits(.isButton)
    }
}
