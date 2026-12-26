import AVFoundation
import Speech

/// Homur'un kulağı. Adını beklerken ses telefondan çıkmaz: cihaz içi tanıma yoksa hiç beklemez.
final class Ears {
    enum State { case idle, waiting, listening }

    var onState: ((State) -> Void)?
    var onPartial: ((String) -> Void)?
    var onQuestion: ((String) -> Void)?     // boş metin: kimse bir şey demedi
    var onNote: ((String?) -> Void)?

    private(set) var state = State.idle { didSet { if state != oldValue { onState?(state) } } }

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "tr-TR"))
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var session = 0                 // eski görevlerin geç gelen cevaplarını ayıklar
    private var calledByName = false
    private var question = ""
    private var silence: Timer?
    private var renew: Timer?
    private var failures = 0

    var hearsOnDevice: Bool { recognizer?.supportsOnDeviceRecognition ?? false }

    static func askPermission(_ done: @escaping (Bool) -> Void) {
        SFSpeechRecognizer.requestAuthorization { speech in
            AVAudioApplication.requestRecordPermission { mic in
                DispatchQueue.main.async { done(speech == .authorized && mic) }
            }
        }
    }

    static var allowed: Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized && AVAudioApplication.shared.recordPermission == .granted
    }

    /// Adını bekle.
    func wait() {
        guard hearsOnDevice else {
            onNote?("Bu telefonda Türkçe cihaz içi tanıma yok. Adını beklemek yerine Konuş düğmesini kullan.")
            return
        }
        open(.waiting)
    }

    /// Hemen soruyu dinle (Konuş düğmesi).
    func listen() {
        calledByName = false
        open(.listening)
    }

    func stop() {
        close()
        state = .idle
    }

    // MARK: Ses akışı

    private func open(_ next: State) {
        close()
        guard let recognizer, recognizer.isAvailable else {
            onNote?("Türkçe ses tanıma şu an kullanılamıyor.")
            state = .idle
            return
        }
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .duckOthers])
            try audio.setActive(true)

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
            request.contextualStrings = ["Homur", "Hey Homur"]
            self.request = request

            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                onNote?("Mikrofon hazır değil.")
                state = .idle
                return
            }
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
            engine.prepare()
            try engine.start()

            session += 1
            let mine = session
            task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                let text = result?.bestTranscription.formattedString
                let ended = error != nil || (result?.isFinal ?? false)
                DispatchQueue.main.async { self?.heard(text, ended: ended, session: mine) }
            }
            question = ""
            state = next
            if next == .listening {
                armSilence(6)
            } else {
                renew = Timer.scheduledTimer(withTimeInterval: 50, repeats: false) { [weak self] _ in self?.wait() }
            }
        } catch {
            close()
            state = .idle
            onNote?("Mikrofon açılamadı: \(error.localizedDescription)")
        }
    }

    private func close() {
        session += 1
        silence?.invalidate()
        renew?.invalidate()
        engine.inputNode.removeTap(onBus: 0)
        if engine.isRunning { engine.stop() }
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
    }

    private func heard(_ text: String?, ended: Bool, session mine: Int) {
        guard mine == session else { return }
        if let text, !text.isEmpty {
            failures = 0
            if state == .waiting, Self.afterName(text) != nil {
                calledByName = true
                renew?.invalidate()
                state = .listening
                armSilence(5)
            }
            if state == .listening {
                let now = calledByName ? (Self.afterName(text) ?? text) : text
                if now != question {
                    question = now
                    onPartial?(now)
                    if !now.isEmpty { armSilence(1.4) }
                }
            }
        }
        guard ended else { return }
        if state == .listening {
            finish()
        } else if state == .waiting {
            failures += 1
            guard failures < 8 else {
                stop()
                onNote?("Ses tanıma üst üste kapandı, adımı dinlemeyi bıraktım.")
                return
            }
            close()
            renew = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in self?.wait() }
        }
    }

    private func armSilence(_ seconds: TimeInterval) {
        silence?.invalidate()
        silence = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in self?.finish() }
    }

    private func finish() {
        let asked = question.trimmingCharacters(in: .whitespacesAndNewlines)
        stop()
        onQuestion?(asked)
    }

    // MARK: Adını tanıma

    static func words(_ text: String) -> [String] {
        text.lowercased(with: Locale(identifier: "tr_TR"))
            .replacingOccurrences(of: "ı", with: "i")
            .folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US"))
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }

    /// Adından sonra söylenenler; adı geçmediyse nil. "Homur" uydurma bir kelime olduğu için tek harf yanılmayı kabul eder.
    static func afterName(_ text: String) -> String? {
        let parts = text.split(whereSeparator: { $0.isWhitespace })
        guard let index = parts.lastIndex(where: { part in
            guard let word = words(String(part)).first else { return false }
            return isName(word)
        }) else { return nil }
        return parts[(index + 1)...].joined(separator: " ")
    }

    private static func isName(_ word: String) -> Bool {
        let name = Array("homur"), other = Array(word)
        if other.starts(with: name) && other.count <= 7 { return true }     // homurr, homura
        guard other.count == name.count else { return false }
        return zip(name, other).filter { $0 != $1 }.count <= 1              // hamur, komur, humur
    }
}
