import Foundation

/// Homur'un internete baktığı yer. Araçların tarifi Web/brain.json'da, işi yapan kod burada.
/// Hava: Open-Meteo.com (CC BY 4.0). Arama: Tavily; anahtar yoksa ya da hak bittiyse Vikipedi.
enum Lookup {
    struct Found {
        var text: String
        var failed = false
    }

    private struct Problem: Error { var status: Int }

    static func run(_ tool: String, _ input: [String: Any]) async -> Found {
        do {
            switch tool {
            case "hava_durumu":
                let city = (input["sehir"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                return try await weather(city.isEmpty ? "İstanbul" : city)
            case "web_ara":
                let query = String((input["sorgu"] as? String ?? "").prefix(300))
                guard !query.isEmpty else { return Found(text: "Arama kelimesi boş.", failed: true) }
                return try await search(query)
            default:
                return Found(text: "Böyle bir araç yok.", failed: true)
            }
        } catch let error as Problem {
            return Found(text: "Servis hata verdi (\(error.status)).", failed: true)
        } catch {
            return Found(text: "Ulaşılamadı: \(error.localizedDescription)", failed: true)
        }
    }

    // MARK: Hava

    private static func weather(_ city: String) async throws -> Found {
        let places = try await get("https://geocoding-api.open-meteo.com/v1/search",
                                   ["name": city, "count": "1", "language": "tr"])
        guard let place = (places["results"] as? [[String: Any]])?.first,
              let latitude = place["latitude"] as? Double, let longitude = place["longitude"] as? Double else {
            return Found(text: "\(city) diye bir yer bulunamadı.", failed: true)
        }
        let sky = try await get("https://api.open-meteo.com/v1/forecast", [
            "latitude": String(latitude), "longitude": String(longitude), "timezone": "auto", "forecast_days": "7",
            "current": "temperature_2m,apparent_temperature,precipitation,weather_code,wind_speed_10m",
            "daily": "weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,wind_speed_10m_max"
        ])

        func whole(_ value: Any?) -> String { (value as? Double).map { String(Int($0.rounded())) } ?? "?" }
        var lines = ["Yer: \(place["name"] as? String ?? city), \(place["country"] as? String ?? "")"]
        if let now = sky["current"] as? [String: Any] {
            lines.append("Şu an: \(describe(now["weather_code"])), \(whole(now["temperature_2m"])) derece, hissedilen \(whole(now["apparent_temperature"])), rüzgâr \(whole(now["wind_speed_10m"])) km/s")
        }
        if let daily = sky["daily"] as? [String: Any], let dates = daily["time"] as? [String] {
            func column(_ name: String, _ row: Int) -> Any? {
                guard let values = daily[name] as? [Any], row < values.count else { return nil }
                return values[row]
            }
            let reader = DateFormatter()
            reader.locale = Locale(identifier: "en_US_POSIX")
            reader.dateFormat = "yyyy-MM-dd"
            let writer = DateFormatter()
            writer.locale = Locale(identifier: "tr_TR")
            writer.dateFormat = "d MMMM EEEE"
            for (row, date) in dates.enumerated() {
                let day = reader.date(from: date).map(writer.string) ?? date
                let label = row == 0 ? "Bugün (\(day))" : row == 1 ? "Yarın (\(day))" : day
                lines.append("\(label): \(describe(column("weather_code", row))), en düşük \(whole(column("temperature_2m_min", row))), en yüksek \(whole(column("temperature_2m_max", row))), yağış ihtimali yüzde \(whole(column("precipitation_probability_max", row))), rüzgâr en çok \(whole(column("wind_speed_10m_max", row))) km/s")
            }
        }
        return lines.count > 1 ? Found(text: lines.joined(separator: "\n")) : Found(text: "Hava verisi boş geldi.", failed: true)
    }

    private static func describe(_ code: Any?) -> String {
        switch code as? Int ?? -1 {
        case 0: return "açık"
        case 1: return "çoğunlukla açık"
        case 2: return "parçalı bulutlu"
        case 3: return "kapalı"
        case 45, 48: return "sisli"
        case 51, 53, 55: return "çiseli"
        case 56, 57, 66, 67: return "donan yağmur"
        case 61: return "hafif yağmur"
        case 63: return "yağmur"
        case 65: return "kuvvetli yağmur"
        case 71: return "hafif kar"
        case 73, 77: return "kar"
        case 75: return "yoğun kar"
        case 80, 81: return "sağanak"
        case 82: return "çok kuvvetli sağanak"
        case 85, 86: return "kar sağanağı"
        case 95, 97: return "gök gürültülü fırtına"
        case 96, 99: return "dolulu fırtına"
        default: return "belirsiz"
        }
    }

    // MARK: Arama

    private static func search(_ query: String) async throws -> Found {
        guard let key = KeyStore.load(.tavily) else {
            return try await wikipedia(query, why: "Web araması kapalı, yalnızca Vikipedi'ye bakıldı; güncel olmayabilir.")
        }
        do {
            return try await tavily(query, key: key, safe: true)
        } catch let error as Problem {
            switch error.status {
            case 400, 403, 422:     // güvenli arama bu planda yoksa onsuz dene
                if let found = try? await tavily(query, key: key, safe: false) { return found }
                return try await wikipedia(query, why: "Web araması hata verdi, Vikipedi'ye bakıldı.")
            case 401:
                return try await wikipedia(query, why: "Arama anahtarı geçersiz, ayarlardan yenilenmeli. Vikipedi'ye bakıldı.")
            case 432, 433:
                return try await wikipedia(query, why: "Bu ayki bedava web araması hakkı bitti. Vikipedi'ye bakıldı; güncel olmayabilir.")
            default:
                return try await wikipedia(query, why: "Web araması şu an çalışmıyor, Vikipedi'ye bakıldı.")
            }
        }
    }

    private static func tavily(_ query: String, key: String, safe: Bool) async throws -> Found {
        var request = URLRequest(url: URL(string: "https://api.tavily.com/search")!, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["query": query, "search_depth": "basic", "max_results": 4]
        if safe { body["safe_search"] = true }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let results = try await send(request)["results"] as? [[String: Any]] ?? []
        guard !results.isEmpty else { return Found(text: "Sonuç çıkmadı.") }
        return Found(text: results.map { item in
            let site = (item["url"] as? String).flatMap { URL(string: $0)?.host() } ?? "?"
            return "[\(site)] \(item["title"] as? String ?? "")\n\((item["content"] as? String ?? "").prefix(900))"
        }.joined(separator: "\n\n"))
    }

    private static func wikipedia(_ query: String, why: String) async throws -> Found {
        let reply = try await get("https://tr.wikipedia.org/w/api.php", [
            "action": "query", "format": "json", "formatversion": "2",
            "generator": "search", "gsrsearch": query, "gsrlimit": "3",
            "prop": "extracts", "exintro": "1", "explaintext": "1", "exlimit": "3", "exchars": "900"
        ])
        let pages = (reply["query"] as? [String: Any])?["pages"] as? [[String: Any]] ?? []
        let text = pages.sorted { ($0["index"] as? Int ?? 0) < ($1["index"] as? Int ?? 0) }
            .map { "[Vikipedi] \($0["title"] as? String ?? "")\n\($0["extract"] as? String ?? "")" }
            .joined(separator: "\n\n")
        return Found(text: why + "\n\n" + (text.isEmpty ? "Vikipedi'de de sonuç çıkmadı." : text))
    }

    // MARK: Ağ

    private static func get(_ address: String, _ query: [String: String]) async throws -> [String: Any] {
        var parts = URLComponents(string: address)!
        parts.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        var request = URLRequest(url: parts.url!, timeoutInterval: 12)
        request.setValue("Homur/1.0 (hobi robotu; https://github.com/kenanmuftu/homur)", forHTTPHeaderField: "User-Agent")
        return try await send(request)
    }

    private static func send(_ request: URLRequest) async throws -> [String: Any] {
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Problem(status: status) }
        return try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    }
}
