# Homur

iPhone'un içinde yaşayan huysuz robot. Bu ilk sürüm bir deneme: uygulama telefona yükleniyor mu, ön kamera ile LiDAR aynı anda çalışıyor mu?

## Ne var

- `Homur/Web/index.html`: Homur'un yüzü, replikleri ve ayarları. En çok burası değişecek.
- `Homur/Senses.swift`: arka kamera, LiDAR ve ön kamerayla yüz takibi (ARKit).
- `Homur/FaceController.swift`: yüzü gösterir, sensörlerle konuşturur.
- `Homur/Voice.swift`: telefonun hazır Türkçe sesi.
- `.github/workflows/build.yml`: GitHub'da derler, `Homur.ipa` üretir.

## 1. Derle

1. Bu dosyaları herkese açık bir GitHub deposunun `main` dalına koy. `.github` klasörü gizli görünür, onu unutma.
2. Depoda **Actions > Homur'u derle** sayfasını aç. Kendiliğinden başlamadıysa **Run workflow** de.
3. Yeşil olunca sayfanın altından **Homur-ipa** dosyasını indir, zip ise aç. İçinden `Homur.ipa` çıkar.

## 2. Telefona yükle (bilgisayar ve kablo gerekir)

1. Sideloadly'yi sideloadly.io adresinden kur.
2. iPhone'u kabloyla bağla, "Bu bilgisayara güven" de.
3. `Homur.ipa` dosyasını Sideloadly'ye sürükle, Apple hesabını yaz, başlat. Ana hesabın yerine ayrı bir Apple hesabı kullan.
4. Telefonda **Ayarlar > Genel > VPN ve Aygıt Yönetimi** içinden hesaba güven.
5. iOS isterse **Ayarlar > Gizlilik ve Güvenlik > Geliştirici Modu**'nu aç, telefon yeniden başlar.

Ücretsiz hesapla uygulama 7 gün çalışır, sonra yeniden imzalamak gerekir.

## 3. Dene

Uygulamayı aç, kamera iznini ver, **Ayarlar**'a dokun:

| Satır | Beklenen |
| --- | --- |
| Yüzün (ön kamera) | Telefona bakınca santim olarak uzaklığın |
| Karşısı (LiDAR) | Telefonun arkasındaki duvara uzaklık |
| Oda haritası | Gezdikçe artan parça sayısı |

Üçü birden sayı gösteriyorsa iki kamera birlikte çalışıyor demektir.

## 4. Beyin

1. platform.claude.com adresinde bir API anahtarı üret, bakiye yükle ve aylık harcama sınırını koy.
2. Uygulamada **Ayarlar > Anahtarı gir**. Anahtar yalnızca telefonun Keychain'inde durur.
3. **Konuş**'a bas ve sor. İstersen **Adını dinle**'yi aç, "Homur, saat kaç?" diye seslen.

Ne nereye gidiyor:

- Adını beklerken ses telefonda işlenir, hiçbir yere gitmez.
- Sorduğun soru yazı olarak Claude'a gider. Telefonda cihaz içi Türkçe tanıma yoksa Konuş düğmesindeki ses yazıya çevrilmek için Apple'a gider.
- "Bu ne?", "ne görüyorsun?" gibi bir şey dersen arka kameradan tek kare de Claude'a gider. Kare geçmişte tutulmaz.

## İnternet

- Hava durumu: [Open-Meteo.com](https://open-meteo.com) (CC BY 4.0), anahtar istemez.
- Web araması: [Tavily](https://tavily.com) ücretsiz planı. **Ayarlar > Arama anahtarı**. Anahtar yoksa ya da aylık hak bittiyse Vikipedi'ye bakar.
- Arama kelimeleri bu servislere gider, sorunun tamamı ve fotoğraf gitmez.

## Güncelleme

`Homur/Web` içindeki yüz (`index.html`) ve karakter (`brain.json`) uygulamadan **Ayarlar > Güncelle** ile gelir, `.ipa` gerekmez. Swift dosyaları değişince Mac'ten yeniden yüklemek gerekir.

- `brain.json` içindeki `version` her değişiklikte artar, `news` Homur'un güncellenince söyleyeceği laftır.
- Yeni sayfa uygulamada olmayan bir şey istiyorsa `needs` artırılır. Eski uygulama o zaman güncellemeyi reddeder.
- İndirilen yüz açılmazsa Homur paketteki yüzüne döner.

## Yüzü yeniden yüklemeden değiştirmek

Mac ve iPhone aynı Wi-Fi'dayken:

```
cd Homur/Web
python3 -m http.server 8000
```

Uygulamada **Ayarlar** > **Yüzü Mac'ten canlı yükle** kutusuna `mac-adın.local:8000` yaz, **Yükle** de. Değişiklikten sonra **Yenile** yeter.

## Not

Depo herkese açık. Claude API anahtarını hiçbir dosyaya yazma.
