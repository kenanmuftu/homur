import UIKit
import WebKit

/// Yüz bir web sayfası (Web/index.html). Bu sınıf sayfayı gösterir ve iki yönlü köprüyü kurar:
///   Swift -> sayfa : window.homur.sense({...})   sensör raporu
///   sayfa -> Swift : webkit.messageHandlers.homur.postMessage({...})   say / hush / live / reload
final class FaceController: UIViewController, WKScriptMessageHandler, WKNavigationDelegate {
    private let senses = Senses()
    private let voice = Voice()
    private var web: WKWebView!
    private var pageReady = false
    private var pageNote: String?
    private let liveKey = "liveURL"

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
        loadPage()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        senses.start()
    }

    // MARK: Sayfayı yükleme

    private func loadPage() {
        pageReady = false
        if let text = UserDefaults.standard.string(forKey: liveKey), let url = URL(string: text) {
            web.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5))
        } else {
            loadBundledPage()
        }
    }

    private func loadBundledPage() {
        let bundle = Bundle.main
        guard let page = bundle.url(forResource: "index", withExtension: "html")
            ?? bundle.url(forResource: "index", withExtension: "html", subdirectory: "Web") else {
            web.loadHTMLString("<h1>index.html pakette yok</h1>", baseURL: nil)
            return
        }
        web.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pageReady = true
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
        guard pageReady else { return }
        var report = report
        if report.note == nil { report.note = pageNote }
        guard let data = try? JSONEncoder().encode(report),
              let json = String(data: data, encoding: .utf8) else { return }
        web.evaluateJavaScript("window.homur && window.homur.sense(\(json))", completionHandler: nil)
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        if let text = body["say"] as? String { voice.say(text) }
        if body["hush"] != nil { voice.hush() }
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
}
