import AVFoundation

/// Şimdilik telefonun hazır Türkçe sesi, kalınlaştırılmış. Sonra kendi kayıtlarımız buraya girecek.
final class Voice {
    private let synth = AVSpeechSynthesizer()
    private lazy var turkish = AVSpeechSynthesisVoice.speechVoices()
        .filter { $0.language == "tr-TR" }
        .max { $0.quality.rawValue < $1.quality.rawValue }

    init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: .duckOthers)
    }

    func say(_ text: String) {
        synth.stopSpeaking(at: .immediate)
        let line = AVSpeechUtterance(string: text)
        line.voice = turkish ?? AVSpeechSynthesisVoice(language: "tr-TR")
        line.pitchMultiplier = 0.6
        line.rate = AVSpeechUtteranceDefaultSpeechRate * 1.05
        synth.speak(line)
    }

    func hush() { synth.stopSpeaking(at: .immediate) }
}
