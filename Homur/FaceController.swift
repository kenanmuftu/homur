import UIKit
import WebKit

/// Yüz bir web sayfası (Web/index.html). Bu sınıf sayfayı gösterir ve iki yönlü köprüyü kurar:
///   Swift -> sayfa : window.homur.sense / state / reply / config
///   sayfa -> Swift : webkit.messageHandlers.homur.postMessage({...})   say / hush / talk / wake / key / update / ready / live / reload
/// Claude anahtarı bu köprüden geçmez; yerel bir pencereden girilir.
final class FaceController: UIViewController, WKScriptMessageHandler, WKNavigationDelegate {
    private let senses = Senses()
    private let voice = Voice()
    private let ears = Ears()
    private let brain = Brain()
    private var thinking = false
    private var brainNote: String?
    private var updateNote: String?
    private var updating = false
    private var news: String?
    private var pageAlive = false
    private var loads = 0
    private var lastReport = SenseReport()
    private var web: WKWebView!
    private var pageReady = false
    private var pageNote: String?
    private let liveKey = "liveURL"
    private let wakeKey = "wake"

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.42, green: 0.165, blue: 0.10, alpha: 1)

        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "homur")
        web = WKWebView(frame: view.bounds, configuration: config)
        web.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        web.navigationDelegate = self
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.isScrollEnabled = false
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.isInspectable = true
        view.addSubview(web)

        senses.onReport = { [weak self] report in self?.send(report) }
        voice.tone = brain.settings?.voice
        brain.onStep = { [weak self] tool in
            Trace.mark(tool == "hava_durumu" ? "havaya baktı" : "internete baktı")
            self?.tell("state", ["s": "thinking", "note": tool == "hava_durumu" ? "Camdan bakıyorum…" : "İnternete bakıyorum…"])
        }
        voice.onDone = { [weak self] in self?.relisten() }
        ears.onState = { [weak self] state in self?.showEars(state) }
        ears.onPartial = { [weak self] text in self?.tell("state", ["s": "listening", "text": text]) }
        ears.onQuestion = { [weak self] question in self?.think(about: question) }
        Trace.onChange = { [weak self] in self?.sendConfig() }
        ears.onFail = { [weak self] reason in
            Trace.mark(reason)
            self?.answer(.init(say: "Seni duyamıyorum. Sebebini Ayarlar'a yazdım.", mood: "annoyed", problem: reason))
        }
        ears.onNote = { [weak self] note in self?.brainNote = note; self?.sendConfig() }

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(sleepEars), name: UIApplication.willResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(wakeUp), name: UIApplication.didBecomeActiveNotification, object: nil)
        loadPage()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        senses.start()
    }

    // MARK: Sayfayı yükleme

    private func loadPage() {
        pageReady = false
        pageAlive = false
        loads += 1
        if let text = UserDefaults.standard.string(forKey: liveKey), let url = URL(string: text) {
            web.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5))
        } else {
            loadBundledPage()
        }
    }

    private func loadBundledPage() {
        guard let page = Updater.file("index.html") else {
            web.loadHTMLString("<h1>index.html pakette yok</h1>", baseURL: nil)
            return
        }
        web.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
        guard Updater.hasDownload else { return }
        // İndirilen yüz kendine gelip "ready" demezse bozuktur: paketteki yüze dön.
        let mine = loads
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.loads == mine, !self.pageAlive, UIApplication.shared.applicationState == .active else { return }
            Updater.discard()
            self.news = nil
            self.updateNote = "İndirilen sürüm açılmadı, paketteki yüze döndüm."
            self.brain.reloadSettings()
            self.voice.tone = self.brain.settings?.voice
            self.loadPage()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pageReady = true
        sendConfig()
        relisten()
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // Yeni bir yükleme eskisini iptal ettiyse bu bir hata değil.
        if (error as NSError).code == NSURLErrorCancelled { return }
        pageNote = "Mac'e ulaşamadım, paketteki yüzü açtım. (\(error.localizedDescription))"
        loadBundledPage()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loadPage()
    }

    // MARK: Köprü

    private func send(_ report: SenseReport) {
        lastReport = report
        guard pageReady else { return }
        var report = report
        if report.note == nil { report.note = pageNote }
        guard let data = try? JSONEncoder().encode(report),
              let json = String(data: data, encoding: .utf8) else { return }
        web.evaluateJavaScript("window.homur && window.homur.sense(\(json))", completionHandler: nil)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        if let text = body["say"] as? String, !thinking, ears.state != .listening {
            ears.stop()     // kendi sesini duymasın
            voice.say(text)
        }
        if body["talk"] != nil { talk() }
        if let on = body["wake"] as? Bool { setWake(on) }
        if let kind = body["key"] as? String { askForKey(kind == "tavily" ? .tavily : .claude) }
        if body["update"] != nil { update() }
        if body["ready"] != nil {
            pageAlive = true
            if let news {
                self.news = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                    self?.answer(.init(say: news, mood: "grumpy", problem: nil))
                }
            }
        }
        if body["hush"] != nil { voice.hush(); relisten() }
        if body["reload"] != nil { pageNote = nil; loadPage() }
        if let live = body["live"] as? String {
            var address = live.trimmingCharacters(in: .whitespacesAndNewlines)
            if !address.isEmpty && !address.contains("://") { address = "http://" + address }
            if address.isEmpty {
                UserDefaults.standard.removeObject(forKey: liveKey)
            } else {
                UserDefaults.standard.set(address, forKey: liveKey)
            }
            pageNote = nil
            loadPage()
        }
    }

    // MARK: Konuşma

    private func talk() {
        if ears.state == .listening { ears.stop(); relisten(); return }   // ikinci basış vazgeçirir
        guard !thinking else { return }
        Trace.begin("düğme")
        Ears.askPermission { [weak self] allowed in
            guard let self else { return }
            Trace.mark(allowed ? "izin var" : "izin yok")
            guard allowed else {
                self.brainNote = "Mikrofon ya da konuşma tanıma izni yok. Ayarlar'da Homur'a izin ver."
                self.sendConfig()
                self.answer(.init(say: "Kulaklarımı tıkamışsın. Ayarlardan izin ver.", mood: "annoyed", problem: self.brainNote))
                return
            }
            self.voice.hush()
            self.ears.listen()
        }
    }

    private func setWake(_ on: Bool) {
        guard on else {
            UserDefaults.standard.set(false, forKey: wakeKey)
            if ears.state == .waiting { ears.stop() }
            sendConfig()
            return
        }
        Ears.askPermission { [weak self] allowed in
            guard let self else { return }
            UserDefaults.standard.set(allowed && self.ears.hearsOnDevice, forKey: self.wakeKey)
            self.brainNote = !allowed ? "Mikrofon ya da konuşma tanıma izni yok."
                : self.ears.hearsOnDevice ? nil : "Bu telefonda Türkçe cihaz içi tanıma yok. Konuş düğmesini kullan."
            self.sendConfig()
            self.relisten()
        }
    }

    @objc private func relisten() {
        guard pageReady, !thinking, !voice.isSpeaking, ears.state == .idle, Ears.allowed,
              UserDefaults.standard.bool(forKey: wakeKey),
              UIApplication.shared.applicationState == .active else { return }
        ears.wait()
    }

    @objc private func sleepEars() { ears.stop() }

    @objc private func wakeUp() {
        voice.refresh()
        relisten()
    }

    private func think(about question: String) {
        guard !question.isEmpty else {
            answer(.init(say: "Ee? Çağırdın, susuyorsun.", mood: "bored", problem: nil))
            return
        }
        thinking = true
        let photo = brain.wantsPhoto(question) ? senses.photo() : nil
        var shown: [String: Any] = ["s": "thinking", "text": question]
        if let photo { shown["photo"] = "data:image/jpeg;base64," + photo.base64EncodedString() }   // Claude'a giden karenin aynısı
        tell("state", shown)

        var facts: [String] = []
        if let face = lastReport.face { facts.append("Karşındaki kişi \(Int(face.d * 100)) cm uzakta") }
        if let near = lastReport.near { facts.append("arkandaki en yakın şey \(Int(near * 100)) cm") }
        brain.ask(question, photo: photo, senses: facts.joined(separator: ", ")) { [weak self] result in
            Trace.mark(result.problem ?? "cevap geldi")
            self?.thinking = false
            self?.answer(result)
        }
    }

    private func answer(_ result: Brain.Answer) {
        brainNote = result.problem
        tell("reply", ["say": result.say, "mood": result.mood])
        sendConfig()
        // Ses kapalıysa konuşma bitti haberi gelmez; dinlemeye buradan döneriz.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.relisten() }
    }

    private func showEars(_ state: Ears.State) {
        switch state {
        case .idle: if !thinking { tell("state", ["s": "idle"]) }
        case .waiting: tell("state", ["s": "waiting"])
        case .listening: tell("state", ["s": "listening", "text": ""])
        }
    }

    private func sendConfig() {
        var config: [String: Any] = [
            "key": KeyStore.load() != nil,
            "search": KeyStore.load(.tavily) != nil,
            "wake": UserDefaults.standard.bool(forKey: wakeKey),
            "spent": brain.spentThisMonth,
            "limit": Brain.monthlyLimit,
            "trace": Trace.text,
            "face": brain.settings?.version ?? 0,
            "model": brain.settings?.model ?? "?",
            "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        ]
        if let brainNote { config["note"] = brainNote }
        if let updateNote { config["update"] = updateNote }
        tell("config", config)
    }

    private func tell(_ name: String, _ value: [String: Any]) {
        guard pageReady, let data = try? JSONSerialization.data(withJSONObject: value),
              let json = String(data: data, encoding: .utf8) else { return }
        web.evaluateJavaScript("window.homur && window.homur.\(name) && window.homur.\(name)(\(json))", completionHandler: nil)
    }

    // MARK: Güncelleme

    private func update() {
        guard !updating, !thinking else { return }
        updating = true
        updateNote = "GitHub'a bakıyorum…"
        sendConfig()
        Task { @MainActor [weak self] in
            let outcome = await Updater.update()
            guard let self else { return }
            self.updating = false
            switch outcome {
            case .updated(let news):
                self.updateNote = "Güncellendi."
                self.news = news ?? "Güncellendim. Eski hâlimi özleyeceksin."
                self.ears.stop()
                self.voice.hush()
                self.brain.reloadSettings()
                self.voice.tone = self.brain.settings?.voice
                self.loadPage()
            case .same: self.updateNote = "Zaten en yeni hâlimdeyim."
            case .needsMac: self.updateNote = "Bu güncelleme için Mac'ten yeni .ipa yüklemen gerekiyor."
            case .failed(let reason): self.updateNote = "Güncelleyemedim: \(reason)"
            }
            self.sendConfig()
        }
    }

    // MARK: Anahtar

    private func askForKey(_ kind: KeyStore.Kind) {
        guard presentedViewController == nil else { return }
        let box = UIAlertController(title: kind == .claude ? "Claude API anahtarı" : "Tavily arama anahtarı",
                                    message: "Yalnızca bu telefonun Keychain'inde saklanır.",
                                    preferredStyle: .alert)
        box.addTextField { field in
            field.placeholder = kind == .claude ? "sk-ant-…" : "tvly-…"
            field.isSecureTextEntry = true
            field.autocorrectionType = .no
            field.autocapitalizationType = .none
        }
        box.addAction(UIAlertAction(title: "Vazgeç", style: .cancel))
        if KeyStore.load(kind) != nil {
            box.addAction(UIAlertAction(title: "Kayıtlı anahtarı sil", style: .destructive) { [weak self] _ in
                KeyStore.delete(kind)
                self?.brain.forget()
                self?.sendConfig()
            })
        }
        box.addAction(UIAlertAction(title: "Kaydet", style: .default) { [weak self, weak box] _ in
            let key = (box?.textFields?.first?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { return }
            let status = KeyStore.save(key, kind)
            self?.brainNote = status == errSecSuccess ? nil : "Anahtar kaydedilemedi (\(status))."
            self?.sendConfig()
        })
        present(box, animated: true)
    }
}
