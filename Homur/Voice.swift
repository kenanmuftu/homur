import AVFoundation

/// Şimdilik telefonun hazır Türkçe sesi, kalınlaştırılmış. Sonra kendi kayıtlarımız buraya girecek.
final class Voice: NSObject, AVSpeechSynthesizerDelegate {
    var onDone: (() -> Void)?

    private let synth = AVSpeechSynthesizer()
    private var current: AVSpeechUtterance?
    private var turkish: AVSpeechSynthesisVoice?
    var tone: BrainSettings.VoiceTone?

    var isSpeaking: Bool { current != nil }

    override init() {
        super.init()
        synth.delegate = self
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: .duckOthers)
    }

    /// Telefona sonradan indirilen daha iyi sesi de yakala.
    func refresh() {
        turkish = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language == "tr-TR" }
            .max { $0.quality.rawValue < $1.quality.rawValue }
    }

    func say(_ text: String) {
        if turkish == nil { refresh() }
        let line = AVSpeechUtterance(string: text)
        line.voice = turkish ?? AVSpeechSynthesisVoice(language: "tr-TR")
        line.pitchMultiplier = min(2, max(0.5, tone?.pitch ?? 0.85))
        line.rate = AVSpeechUtteranceDefaultSpeechRate * min(1.6, max(0.6, tone?.rate ?? 1))
        current = line
        synth.stopSpeaking(at: .immediate)
        synth.speak(line)
    }

    func hush() {
        current = nil
        synth.stopSpeaking(at: .immediate)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) { ended(utterance) }
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) { ended(utterance) }

    private func ended(_ utterance: AVSpeechUtterance) {
        DispatchQueue.main.async {
            guard utterance === self.current else { return }
            self.current = nil
            self.onDone?()
        }
    }
}
