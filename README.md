# LimitWidget

macOS için menü çubuğunda yaşayan yapay zekâ kota izleyicisi. **Claude Code**, **Antigravity**, **Codex** ve **OpenCode** aboneliklerinin kalan kotasını menü çubuğunda, ana pencerede ve masaüstü widget'ında gösterir. macOS 26 ve sonrasında Liquid Glass görünümüyle çalışır.

## Özellikler

- **Menü çubuğu:** Halka gösterge ve en yüksek kullanım yüzdesi. Üzerine gelince (isteğe bağlı) ya da tıklayınca sistem cam panelinde tüm sağlayıcılar açılır; sağ tık menüsünden yenile, ayarlar ve çıkış.
- **Ana pencere:** Özet kartı (en yüksek kullanım, ortalama, sıradaki yenilenme) ve sağlayıcı listesi. Cam araç çubuğunda sıralama/filtre, yenile (⌘R), sağlayıcı ekle (⌘N) ve ayarlar (⌘,).
- **Sağlayıcı işlemleri:** Düzenle, ana kota dönemini değiştir (5 saatlik / haftalık / aylık), menü çubuğunda gizle, yukarı/aşağı taşı, onaylı silme.
- **Masaüstü widget'ı:** Küçük ve orta boyda Pil widget'ı düzeninde halkalar, büyük boyda satır listesi. Masaüstü tek renkli moddayken de okunur.
- **Ayarlar:** Tema (Sistem / Açık / Koyu), menü çubuğu gösterimi, yenileme sıklığı, kota eşiği bildirimi, oturum açılışında başlatma, varsayılan sağlayıcılara dönüş.
- **Canlı kota okuyucular (`LocalUsageCollector`):**
  - **Claude Code:** `claude` CLI `get_usage` sorgusu (5 saat, haftalık ve model kotası). Otomatik turlarda en fazla ~2 dakikada bir çalışır; elle yenileme her zaman sorgular. Yedek: `plan-usage-history.json`, yalnız son canlı okumadan yeni ve haftalık pencere sıfırlamasından sonra alınmışsa.
  - **Antigravity:** Yerel OmniRoute OAuth oturumu ve Cloud Code `retrieveUserQuota` model kovaları (Antigravity uygulamasının model listesinde gösterdiği kalan oranla aynı). Gemini ve Claude/GPT grupları ayrı gösterilir; ana değer en dolu gruptur.
  - **Codex:** `codex app-server` `account/rateLimits/read`; pencereler sıraya göre değil süreye göre eşlenir (300 dk → 5 saat, 10080 dk → haftalık). Yedek: en yeni rollout satırı, yalnız son canlı okumadan yeniyse.
  - **OpenCode:** `~/.local/share/opencode/auth.json` ve `opencode.ai/zen/go/v1/usage`.
  - Canlı sorgu başarısızsa bir kez yeniden denenir; yine olmazsa son başarılı canlı değer korunur ve satırda "Güncellenemedi · 12 dk önce okundu" yazar. Hiç okunamayan kota "—" ve "Okunamadı" olarak görünür.
  - Özet kartı, menü çubuğu, "en yüksek" değeri, filtre/sıralama ve bildirimler her sağlayıcının tüm okunan dönemlerini (5 saat, haftalık, aylık, model ve model grubu) sayar; satırdaki büyük rakam seçilen ana dönem olarak kalır.
  - Tanılama: `log show --last 1h --info --predicate 'subsystem == "com.hayriodabas.LimitWidget"'` her sorgunun sonucunu ve süresini gösterir (gizli veri yazılmaz). Başarısızlığı denemek için: `defaults write com.hayriodabas.LimitWidget LimitWidgetDebugFailLiveProbes "claude_code,codex,antigravity"` (geri almak için `defaults delete com.hayriodabas.LimitWidget LimitWidgetDebugFailLiveProbes`).

## Logolar

Sağlayıcı logoları [LobeHub Icons](https://github.com/lobehub/lobe-icons) koleksiyonundan (MIT) alınmıştır (`Shared/ProviderLogos.xcassets`). Logolar ve markalar sahiplerine (Anthropic, Google, OpenAI, OpenCode, Anysphere, GitHub, Windsurf, DeepSeek) aittir ve yalnızca ilgili hizmeti tanıtmak için kullanılır.

## Yapı

- `Shared/DesignSystem.swift` — renk tonları, sağlayıcı simgeleri, kullanım çubuğu ve halkası
- `Shared/ProviderRows.swift` — panel ve widget satırları
- `LimitWidgetApp/` — menü çubuğu denetleyicisi, ana pencere, ayarlar, tercihler ve bildirimler
- `LimitWidgetApp/AppIcon.icon` — Icon Composer biçiminde cam uygulama simgesi
- `LimitWidgetExtension/` — WidgetKit masaüstü widget'ı

## Derleme, test ve kurulum

```bash
xcodegen generate
xcodebuild -project LimitWidget.xcodeproj -scheme LimitWidget -destination 'platform=macOS' -derivedDataPath .derivedData build test
xcodebuild -project LimitWidget.xcodeproj -scheme LimitWidget -configuration Release -destination 'platform=macOS' -derivedDataPath .derivedData build
ditto .derivedData/Build/Products/Release/LimitWidget.app /Applications/LimitWidget.app
```
