import Foundation
import Security

/// Homur'un beyni: Claude API. Reflekslere (duvar, dürtme) karışmaz, sadece soru sorulunca çalışır.
final class Brain {
    struct Answer {
        var say: String
        var mood: String
        var problem: String?    // ekranda gösterilecek teknik açıklama
    }

    /// Model, fiyat ve karakter Web/brain.json'dan gelir. Adres ve harcama freni bilerek burada, kodda.
    private(set) var settings = Updater.settings()
    private var tools = Updater.tools()
    var onStep: ((String) -> Void)?     // internete bakarken ekranda yazacak söz
    static let monthlyLimit = 10.0              // dolar; telefondaki fren. Asıl limiti Claude Console'a da koy.

    private var history: [[String: Any]] = []
    private var lastTalk = Date.distantPast

    // MARK: Soru sorma

    func ask(_ question: String, photo: Data?, senses: String, done: @escaping (Answer) -> Void) {
        guard let key = KeyStore.load() else {
            done(Answer(say: "Beynim takılı değil. Ayarlardan Claude anahtarını gir de konuşalım.", mood: "shy", problem: "Claude API anahtarı girilmemiş."))
            return
        }
        guard let settings else {
            done(Answer(say: "Kişiliğimi kaybettim. Ayarlardan Güncelle'ye bas.", mood: "shy", problem: "brain.json okunamadı."))
            return
        }
        guard spentThisMonth < Self.monthlyLimit else {
            done(Answer(say: "Bu ayki konuşma hakkım bitti. Cimriliğin sayesinde susuyorum.", mood: "annoyed", problem: "Aylık \(Int(Self.monthlyLimit)) dolarlık sınıra ulaşıldı."))
            return
        }
        if Date().timeIntervalSince(lastTalk) > 180 { history.removeAll() }
        lastTalk = Date()

        let clock = DateFormatter()
        clock.locale = Locale(identifier: "tr_TR")
        clock.dateFormat = "d MMMM yyyy EEEE HH:mm"
        let text = "[\(clock.string(from: Date())). \(senses)]\n\(question)"

        var content: [[String: Any]] = []
        if let photo {
            content.append(["type": "image", "source": [
                "type": "base64", "media_type": "image/jpeg", "data": photo.base64EncodedString()
            ]])
        }
        content.append(["type": "text", "text": text])

        round(1, key: key, settings: settings, messages: history + [["role": "user", "content": content]],
              question: text, hadPhoto: photo != nil, done: done)
    }

    /// Bir tur: Claude'a sor. Araç isterse çalıştırıp sonucu geri ver ve yeniden sor. En çok 4 tur.
    private func round(_ number: Int, key: String, settings: BrainSettings, messages: [[String: Any]],
                       question: String, hadPhoto: Bool, done: @escaping (Answer) -> Void) {
        var body: [String: Any] = [
            "model": settings.model,
            "max_tokens": settings.maxTokens,
            "system": settings.persona.joined(separator: "\n"),
            "messages": messages,
            "output_config": [
                "effort": settings.effort,
                "format": ["type": "json_schema", "schema": [
                    "type": "object",
                    "properties": [
                        "say": ["type": "string"],
                        "mood": ["type": "string", "enum": ["grumpy", "annoyed", "startled", "bored", "curious", "shy", "happy"]]
                    ],
                    "required": ["say", "mood"],
                    "additionalProperties": false
                ] as [String: Any]] as [String: Any]
            ] as [String: Any]
        ]
        if !tools.isEmpty {
            body["tools"] = tools
            if number >= 4 { body["tool_choice"] = ["type": "none"] }   // artık cevap ver
        }

        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self else { return }
                let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
                self.count(json)
                let blocks = json["content"] as? [[String: Any]] ?? []
                let calls = blocks.filter { $0["type"] as? String == "tool_use" }
                guard json["stop_reason"] as? String == "tool_use", !calls.isEmpty, number < 4 else {
                    done(self.read(json, response as? HTTPURLResponse, error, question: question, hadPhoto: hadPhoto))
                    return
                }
                Task { @MainActor in
                    var results: [[String: Any]] = []
                    for call in calls.prefix(3) {
                        let name = call["name"] as? String ?? ""
                        self.onStep?(name)
                        let found = await Lookup.run(name, call["input"] as? [String: Any] ?? [:])
                        results.append(["type": "tool_result", "tool_use_id": call["id"] as? String ?? "",
                                        "content": found.text, "is_error": found.failed])
                    }
                    // Her isteğe bir sonuç dönmek zorunlu.
                    for call in calls.dropFirst(3) {
                        results.append(["type": "tool_result", "tool_use_id": call["id"] as? String ?? "",
                                        "content": "Bir seferde en çok üç arama.", "is_error": true])
                    }
                    self.round(number + 1, key: key, settings: settings,
                               messages: messages + [["role": "assistant", "content": blocks], ["role": "user", "content": results]],
                               question: question, hadPhoto: hadPhoto, done: done)
                }
            }
        }.resume()
    }

    func forget() { history.removeAll() }

    func reloadSettings() {
        settings = Updater.settings()
        tools = Updater.tools()
        forget()
    }

    private func count(_ json: [String: Any]) {
        guard let usage = json["usage"] as? [String: Any] else { return }
        let input = usage["input_tokens"] as? Double ?? 0
        let output = usage["output_tokens"] as? Double ?? 0
        spentThisMonth += (input * (settings?.inputPrice ?? 0) + output * (settings?.outputPrice ?? 0)) / 1_000_000
    }

    private func read(_ json: [String: Any], _ response: HTTPURLResponse?, _ error: Error?, question: String, hadPhoto: Bool) -> Answer {
        if let error {
            return Answer(say: "İnternete ulaşamıyorum. Beynim bulutta, gövdem burada, rezalet.", mood: "annoyed", problem: error.localizedDescription)
        }
        let status = response?.statusCode ?? 0

        guard status == 200 else {
            let detail = (json["error"] as? [String: Any])?["message"] as? String ?? "Bilinmeyen hata"
            let say: String
            switch status {
            case 401, 403: say = "Anahtarım çalışmıyor. Ayarlardan yenisini gir."
            case 429: say = "Çok konuşturdun beni. Biraz sonra sor."
            case 500...: say = "Bulut tarafında bir tıkanıklık var. Benim suçum değil."
            default:
                say = detail.contains("credit balance") ? "Param bitmiş. Claude hesabına bakiye yükle." : "Kafam karıştı. Ayarlarda hatayı yazdım."
            }
            return Answer(say: say, mood: "annoyed", problem: "Claude \(status): \(detail)")
        }

        let reason = json["stop_reason"] as? String ?? ""
        if reason == "refusal" {
            return Answer(say: "Bunu konuşmayalım. Başka bir şey sor.", mood: "shy", problem: nil)
        }
        let blocks = json["content"] as? [[String: Any]] ?? []
        let raw = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
        guard let reply = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
              let say = reply["say"] as? String, !say.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return Answer(say: "Lafımı toparlayamadım. Bir daha sor.", mood: "shy", problem: "Cevap okunamadı (\(reason)).")
        }

        // Fotoğrafı geçmişte tutmuyoruz: hem mahremiyet hem masraf.
        history.append(["role": "user", "content": (hadPhoto ? "[Bir fotoğraf gösterildi]\n" : "") + question])
        history.append(["role": "assistant", "content": raw])
        if history.count > 12 { history.removeFirst(history.count - 12) }
        return Answer(say: say, mood: reply["mood"] as? String ?? "grumpy", problem: nil)
    }

    // MARK: Fotoğraf gerekiyor mu?

    /// Bilerek dar: emin olmadığımız cümlede evin fotoğrafını göndermeyiz.
    func wantsPhoto(_ question: String) -> Bool {
        guard let settings else { return false }
        let words = " " + Ears.words(question).joined(separator: " ") + " "
        return settings.photoPhrases.contains { words.contains(" " + $0 + " ") }
    }

    // MARK: Harcama

    private var monthKey: String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month], from: Date())
        return "spent-\(parts.year ?? 0)-\(parts.month ?? 0)"
    }

    private(set) var spentThisMonth: Double {
        get { UserDefaults.standard.double(forKey: monthKey) }
        set { UserDefaults.standard.set(newValue, forKey: monthKey) }
    }
}

/// Anahtarlar yalnızca bu telefonun Keychain'inde durur. Yüz sayfası onları hiç görmez.
enum KeyStore {
    enum Kind: String {
        case claude = "homur.claude"
        case tavily = "homur.tavily"
    }

    private static func query(_ kind: Kind) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: kind.rawValue,
         kSecAttrAccount as String: "api-key"]
    }

    static func load(_ kind: Kind = .claude) -> String? {
        var search = query(kind)
        search[kSecReturnData as String] = true
        var found: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func save(_ key: String, _ kind: Kind) -> OSStatus {
        SecItemDelete(query(kind) as CFDictionary)
        var item = query(kind)
        item[kSecValueData as String] = Data(key.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil)
    }

    static func delete(_ kind: Kind) { SecItemDelete(query(kind) as CFDictionary) }
}
