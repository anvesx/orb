import AppKit
import AVFoundation
import OrbKit

/// Says a call's failure with the Mac's own voice after a short sound (docs/design/failures.md): when the voice
/// backend is what failed, nothing else can speak, and a failure shown only on screen is missed by someone who looked
/// away (Apple HIG, Feedback: more than one channel).
@MainActor
final class FailureVoice {
    static let shared = FailureVoice()
    private let synthesizer = AVSpeechSynthesizer()

    func say(_ failure: Failure) {
        NSSound(named: "Funk")?.play()
        let line = AVSpeechUtterance(string: failure.say)
        line.preUtteranceDelay = 0.35  // after the sound
        line.rate = AVSpeechUtteranceDefaultSpeechRate
        synthesizer.stopSpeaking(at: .immediate)
        synthesizer.speak(line)
    }
}
