import AVFoundation
import UIKit

/// Voice callouts that play over other audio (and through a Bluetooth/wired headset).
@MainActor
final class Callouts {
    private let synth = AVSpeechSynthesizer()
    var enabled = true

    init() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers])
    }

    func say(_ text: String) {
        guard enabled else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        synth.stopSpeaking(at: .immediate)
        let u = AVSpeechUtterance(string: text)
        u.rate = 0.52
        u.volume = 1.0
        synth.speak(u)
    }

    func haptic(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        UINotificationFeedbackGenerator().notificationOccurred(type)
    }
}
