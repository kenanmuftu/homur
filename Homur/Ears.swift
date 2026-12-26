import AVFoundation
import Speech

/// Homur'un kulağı. Adını beklerken ses telefondan çıkmaz: cihaz içi tanıma yoksa hiç beklemez.
final class Ears {
    enum State { case idle, waiting, listening }

    var onState: ((State) -> Void)?
    var onPartial: ((String) -> Void)?
    var onQuestion: ((String) -> Void)?     // boş metin: kimse bir şey demedi
    var onNote: ((String?) -> Void)?
    var onFail: ((String) -> Void)?         // Konuş'a basıldı ama dinleyemedik

    private(set) var state = State.idle { didSet { if state != oldValue { onState?(state) } } }

    private var recognizer = SFSpeechRecognizer(locale: Locale(identifier: "tr-TR"))
    private var useServer = false           // yalnızca Konuş düğmesinde, cihaz içi tanıma çalışmazsa
    private var engine: AVAudioEngine?     // her dinlemede yeni: çalma modunda açılan motorun mikrofonu 0 Hz kalıyor
    private var retriedMic = false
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
        useServer = false
        open(.listening)
    }

    func stop() {
        close()
        state = .idle
    }

    // MARK: Ses akışı

    private func open(_ next: State) {
        close()
        // İzin verilmeden önce oluşan tanıyıcı "kullanılamaz" kalabiliyor; tazele.
        if recognizer?.isAvailable != true { recognizer = SFSpeechRecognizer(locale: Locale(identifier: "tr-TR")) }
        guard let recognizer, recognizer.isAvailable else {
            fail(next, "Türkçe ses tanıma kullanılamıyor. Telefonda Ayarlar > Genel > Klavye > Dikte açık mı?")
            return
        }
        do {
            let audio = AVAudioSession.sharedInstance()
            try audio.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .duckOthers])
            try audio.setActive(true)
            if next == .listening { Trace.mark("ses modu") }

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.requiresOnDeviceRecognition = next == .waiting || (recognizer.supportsOnDeviceRecognition && !useServer)
            request.contextualStrings = ["Homur", "Hey Homur"]
            self.request = request

            let engine = AVAudioEngine()        // kayıt modu açıldıktan SONRA oluşturulmalı
            self.engine = engine
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                guard retriedMic else {
                    retriedMic = true
                    state = next
                    renew = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in self?.open(next) }
                    return
                }
                retriedMic = false
                fail(next, "Mikrofon ses vermiyor (\(Int(format.sampleRate)) Hz, \(format.channelCount) kanal).")
                return
            }
            retriedMic = false
            if next == .listening { Trace.mark("mikrofon \(Int(format.sampleRate)) Hz") }
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
            engine.prepare()
            try engine.start()

            session += 1
            let mine = session
            task = recognizer.recognitionTask(with: request) { [weak self] result, error in
                let text = result?.bestTranscription.formattedString
                let ended = error != nil || (result?.isFinal ?? false)
                let problem = error?.localizedDescription
                DispatchQueue.main.async { self?.heard(text, ended: ended, problem: problem, session: mine) }
            }
            question = ""
            if next == .listening { Trace.mark(useServer ? "dinliyor (Apple sunucusu)" : "dinliyor") }
            state = next
            if next == .listening {
                armSilence(6)
            } else {
                renew = Timer.scheduledTimer(withTimeInterval: 50, repeats: false) { [weak self] _ in self?.wait() }
            }
        } catch {
            fail(next, "Mikrofon açılamadı: \(error.localizedDescription)")
        }
    }

    private func fail(_ wanted: State, _ reason: String) {
        stop()
        if wanted == .listening { onFail?(reason) } else { onNote?(reason) }
    }

    private func close() {
        session += 1
        silence?.invalidate()
        renew?.invalidate()
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
    }

    private func heard(_ text: String?, ended: Bool, problem: String?, session mine: Int) {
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
            if question.isEmpty, let problem {
                Trace.mark("tanıma hatası: \(problem)")
                if !calledByName && !useServer {
                    useServer = true
                    open(.listening)
                } else {
                    fail(.listening, "Ses tanıma hatası: \(problem)")
                }
                return
            }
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
        Trace.mark(asked.isEmpty ? "söz duyulmadı" : "\(asked.count) harf duyuldu")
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

/// Son dinleme denemesinin adımları. Uygulama kapansa da kalır; söylenen sözler buraya yazılmaz.
enum Trace {
    static var onChange: (() -> Void)?
    static var text: String { UserDefaults.standard.string(forKey: "trace") ?? "" }

    static func begin(_ step: String) { write(step) }
    static func mark(_ step: String) { write(text + " › " + step) }

    private static func write(_ value: String) {
        UserDefaults.standard.set(String(value.suffix(600)), forKey: "trace")
        onChange?()
    }
}
