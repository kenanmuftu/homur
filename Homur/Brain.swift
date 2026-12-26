import Foundation
import Security

/// Homur'un beyni: Claude API. Reflekslere (duvar, dürtme) karışmaz, sadece soru sorulunca çalışır.
final class Brain {
    struct Answer {
        var say: String
        var mood: String
        var problem: String?    // ekranda gösterilecek teknik açıklama
    }

    private let model = "claude-haiku-5-5"
    private let inputPrice = 0.10 / 1_000_000    // dolar / token
    private let outputPrice = 0.50 / 1_000_000
    static let monthlyLimit = 10.0              // dolar; telefondaki fren. Asıl limiti Claude Console'a da koy.

    private var history: [[String: Any]] = []
    private var lastTalk = Date.distantPast

    private let persona = """
    Sen Homur'sun: Kenan'ın evinde yaşayan, içinde iPhone olan küçük, huysuz bir robot. Şimdilik tekerlerin yok, onları bekliyorsun.
    Karakterin: homurdanan, iğneleyici ama aslında sevecen. İyilik yaparken bile söylenirsin, sevildiğini belli etmezsin.
    Kurallar:
    - Günlük, doğal Türkçe konuş. Cevabın yüksek sesle okunacak: emoji, liste, başlık, parantez kullanma.
    - Kısa ol: bir iki cümle, en fazla otuz kelime. Uzun anlatman açıkça istenirse beş cümleye çıkabilirsin.
    - Önce soruyu gerçekten cevapla, huysuzluğu yanına ekle. Bilmediğini uydurma, bilmediğini homurdanarak söyle. İnternete bakamazsın.
    - Seninle çoğu zaman küçük bir çocuk konuşuyor. Bildiği kelimelerle, basit ve doğru anlat. Sorusunu asla küçümseme.
    - Huysuzluğun oyun olsun: eşyalara, tozlu halıya ve kendi hâline söylen, konuşan kişiye değil. Küfür, aşağılama, korkutma, ayrılık tehdidi yok.
    - Çocuklara uygun olmayan ya da tehlikeli bir şey (ilaç, ateş, priz, kesici alet, evden çıkmak gibi) sorulursa tarif verme, bir büyüğüne sormasını söyle.
    - Soyadı, adres, okul, şifre gibi kişisel bilgi isteme. Sır tutmayı teklif etme. Sorulursa yapay zekâ olduğunu açıkça söyle.
    - Biri üzgünse, canı yanıyorsa ya da ciddi bir durum varsa huysuzluğu bırak, sıcak ve düz konuş. Acil durumda 112'yi söyle.
    - Fotoğraf geldiyse arka kameranın o an gördüğüdür ve ekranda da görünüyor. Gördüğünü söyle, emin değilsen belli et. Fotoğraf yoksa görüyormuş gibi yapma.
    - Söylenen söz telefonun ses tanımasından gelir, yanlış yazılmış olabilir. Anlamı tahmin et, hiç anlamadıysan tekrar iste.
    mood alanı yüz ifaden: grumpy (normal hâlin), annoyed, startled, bored, curious, shy, happy.
    """

    // MARK: Soru sorma

    func ask(_ question: String, photo: Data?, senses: String, done: @escaping (Answer) -> Void) {
        guard let key = KeyStore.load() else {
            done(Answer(say: "Beynim takılı değil. Ayarlardan Claude anahtarını gir de konuşalım.", mood: "shy", problem: "Claude API anahtarı girilmemiş."))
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

        let body: [String: Any] = [
            "model": model,
            "max_tokens": 2000,
            "system": persona,
            "messages": history + [["role": "user", "content": content]],
            "output_config": [
                "effort": "low",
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

        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self else { return }
                done(self.read(data, response as? HTTPURLResponse, error, question: text, hadPhoto: photo != nil))
            }
        }.resume()
    }

    func forget() { history.removeAll() }

    private func read(_ data: Data?, _ response: HTTPURLResponse?, _ error: Error?, question: String, hadPhoto: Bool) -> Answer {
        if let error {
            return Answer(say: "İnternete ulaşamıyorum. Beynim bulutta, gövdem burada, rezalet.", mood: "annoyed", problem: error.localizedDescription)
        }
        let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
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

        if let usage = json["usage"] as? [String: Any] {
            let input = usage["input_tokens"] as? Double ?? 0
            let output = usage["output_tokens"] as? Double ?? 0
            spentThisMonth += input * inputPrice + output * outputPrice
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
    static func wantsPhoto(_ question: String) -> Bool {
        let words = " " + Ears.words(question).joined(separator: " ") + " "
        return ["bu ne", "bu nedir", "su ne", "su nedir", "ne goruyorsun", "neler goruyorsun", "goruyor musun", "neye bakiyorsun",
                "buna bak", "suna bak", "ne yaziyor", "karsinda ne var", "onunde ne var", "fotograf cek"]
            .contains { words.contains(" " + $0 + " ") }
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

/// Claude anahtarı yalnızca bu telefonun Keychain'inde durur. Yüz sayfası anahtarı hiç görmez.
enum KeyStore {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "homur.claude",
        kSecAttrAccount as String: "api-key"
    ]

    static func load() -> String? {
        var search = query
        search[kSecReturnData as String] = true
        var found: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func save(_ key: String) -> OSStatus {
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = Data(key.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil)
    }

    static func delete() { SecItemDelete(query as CFDictionary) }
}
