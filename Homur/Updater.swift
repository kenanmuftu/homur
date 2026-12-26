import Foundation

/// Claude ayarları ve karakter: Web/brain.json. GitHub'dan yenilenebilir, o yüzden Swift'e gömülü değil.
struct BrainSettings: Decodable {
    var version: Int
    var needs: Int          // bu dosyaların istediği en düşük Updater.bridge
    var news: String?
    var model: String
    var effort: String
    var maxTokens: Int
    var inputPrice: Double  // milyon token başına dolar
    var outputPrice: Double
    var photoPhrases: [String]
    var persona: [String]
    var voice: VoiceTone?

    struct VoiceTone: Decodable {
        var pitch: Float    // 1 = doğal, küçüldükçe kalın
        var rate: Float     // 1 = normal hız
    }
}

/// Homur'un yüzünü ve karakterini kendi GitHub deposundan indirir. Claude anahtarı bu trafiğe hiç girmez.
enum Updater {
    enum Outcome {
        case updated(news: String?)
        case same
        case needsMac
        case failed(String)
    }

    /// Sayfa ile uygulama arasındaki köprünün sürümü. Köprüye yeni bir şey eklenince artar.
    static let bridge = 2
    private static let repo = "kenanmuftu/homur"
    private static let names = ["index.html", "brain.json"]
    private static let shaKey = "faceCommit", buildKey = "faceBuild"

    private static var folder: URL {
        URL.applicationSupportDirectory.appending(path: "face", directoryHint: .isDirectory)
    }
    private static var build: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "" }

    /// Mac'ten yeni sürüm yüklendiyse eski indirme geçersizdir: paketteki daha yenidir.
    static var hasDownload: Bool {
        UserDefaults.standard.string(forKey: buildKey) == build
            && names.allSatisfy { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) }
    }

    static func file(_ name: String) -> URL? {
        if hasDownload { return folder.appending(path: name) }
        let parts = name.split(separator: ".").map(String.init)
        return Bundle.main.url(forResource: parts[0], withExtension: parts[1])
            ?? Bundle.main.url(forResource: parts[0], withExtension: parts[1], subdirectory: "Web")
    }

    static func settings() -> BrainSettings? {
        guard let url = file("brain.json"), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(BrainSettings.self, from: data)
    }

    /// Claude'a verilecek araç tarifleri. Bilmediğimiz bir araç adı gelirse Lookup reddeder.
    static func tools() -> [[String: Any]] {
        guard let url = file("brain.json"), let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        return json["tools"] as? [[String: Any]] ?? []
    }

    static func discard() {
        try? FileManager.default.removeItem(at: folder)
        UserDefaults.standard.removeObject(forKey: buildKey)
        UserDefaults.standard.removeObject(forKey: shaKey)
    }

    static func update() async -> Outcome {
        do {
            // Önce son sürümün kimliği, sonra tam o sürümün dosyaları: yarım ya da eski kopya karışmaz.
            let shaData = try await get("https://api.github.com/repos/\(repo)/commits/main", accept: "application/vnd.github.sha")
            let sha = String(decoding: shaData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard sha.count == 40, sha.allSatisfy(\.isHexDigit) else { return .failed("GitHub beklenmedik bir cevap verdi.") }

            let current = hasDownload ? UserDefaults.standard.string(forKey: shaKey)
                : Bundle.main.infoDictionary?["HomurCommit"] as? String
            if sha == current { return .same }

            let base = "https://raw.githubusercontent.com/\(repo)/\(sha)/Homur/Web/"
            let page = try await get(base + names[0])
            let brain = try await get(base + names[1])

            let html = String(decoding: page, as: UTF8.self)
            guard html.contains("window.homur="), html.contains("</html>"),
                  let settings = try? JSONDecoder().decode(BrainSettings.self, from: brain) else {
                return .failed("İndirilen dosyalar bozuk, eskisiyle devam.")
            }
            guard settings.needs <= bridge else { return .needsMac }
            // README gibi başka bir dosya değiştiyse Homur'da değişen bir şey yok.
            if let oldPage = file(names[0]), let oldBrain = file(names[1]),
               try Data(contentsOf: oldPage) == page, try Data(contentsOf: oldBrain) == brain { return .same }

            let files = FileManager.default
            let fresh = URL.applicationSupportDirectory.appending(path: "face-new", directoryHint: .isDirectory)
            try? files.removeItem(at: fresh)
            try files.createDirectory(at: fresh, withIntermediateDirectories: true)
            try page.write(to: fresh.appending(path: names[0]))
            try brain.write(to: fresh.appending(path: names[1]))
            try? files.removeItem(at: folder)
            try files.moveItem(at: fresh, to: folder)
            UserDefaults.standard.set(sha, forKey: shaKey)
            UserDefaults.standard.set(build, forKey: buildKey)
            return .updated(news: settings.news)
        } catch let error as Problem {
            return .failed(error.text)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private struct Problem: Error { var text: String }

    private static func get(_ address: String, accept: String = "*/*") async throws -> Data {
        guard let url = URL(string: address) else { throw Problem(text: "Adres hatalı.") }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw Problem(text: status == 403 || status == 429 ? "GitHub şimdilik yeter dedi, biraz sonra dene." : "GitHub hatası: \(status)")
        }
        return data
    }
}
