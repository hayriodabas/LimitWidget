# LimitWidget

macOS için menü çubuğunda yaşayan yapay zekâ kota izleyicisi. **Claude Code**, **Antigravity**, **Codex** ve **OpenCode** aboneliklerinin kota kullanımını menü çubuğunda, ana pencerede ve masaüstü widget'ında gösterir. macOS 26 ve sonrasında Liquid Glass görünümüyle çalışır.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/ana-pencere-koyu.png">
  <img src="docs/ana-pencere.png" width="800" alt="LimitWidget ana penceresinde dört sağlayıcının kota dönemleri ve yenilenme süreleri">
</picture>

*Görsellerde örnek veriler kullanılmıştır. [Menü çubuğu panelini görüntüle](docs/menu-paneli.png).*

## Özellikler

- **Menü çubuğu** en yüksek kullanımı halka ve yüzdeyle gösterir. Simgeye tıklayarak veya ayarlardan etkinleştirdiyseniz üzerine gelerek paneli açın. Sağ tık menüsünde yenileme, ayarlar ve çıkış yer alır.
- **Ana pencere** en yüksek kullanımın hangi döneme ait olduğunu, kalan yüzdeyi ve sıradaki yenilenmeyi gösterir. Uzun listeler kaydırılabilir ve pencere yeniden boyutlandırılabilir. Araç çubuğundan kotaları yenileyin (⌘R), sağlayıcı ekleyin (⌘N) veya ayarları açın (⌘,).
- **Dönem seçimi** için desteklenen sağlayıcılarda ilgili çubuğa tıklayın. Raptiye simgesi menü panelinde ve widget’ta gösterilen ana dönemi belirtir. Antigravity için Gemini’nin en dolu dönemi otomatik seçilir.
- **Filtreler ve sıralama** ile kullanım oranı en az %70 olan veya güncel verisi bulunmayan sağlayıcıları ayırın. Listeyi en yüksek kullanıma ya da en yakın yenilenmeye göre sıralayın. Elle taşımak için “Tümü” ve “Kendi sıram” seçeneklerini kullanın.
- **Satır menüsü** düzenleme, ana dönem seçimi, menü çubuğunda ve widget’ta gizleme, taşıma ve onaylı silme işlemlerini içerir.
- **Masaüstü widget’ı** küçük ve orta boyda halkalar, büyük boyda sağlayıcı listesi gösterir. Tek renkli görünümü destekler.
- **Ayarlar** tema, menü çubuğu, yenileme sıklığı, kota bildirimleri ve oturum açılışında başlatma seçeneklerini içerir.

## Kota kaynakları

- **Claude Code** için `claude` CLI üzerinden `get_usage` sorgulanır. Beş saatlik, haftalık ve model bazlı kotalar okunur. Otomatik sorgular arasında en az 110 saniye vardır. Elle yenileme bu süreyi beklemez. Geçerli olduğunda `plan-usage-history.json` yedek olarak kullanılır.
- **Antigravity** için bu Mac’te oturum açılmış Antigravity CLI gerekir. LimitWidget `agy usage --json` komutuyla yalnızca Gemini’nin beş saatlik ve haftalık kotalarını izler. Claude/GPT kotası özetlere, yenilenme sürelerine ve uyarılara dahil edilmez. Menü panelinde iki dönemin kalan yüzdeleri ve bilinen yenilenme süreleri ayrı gösterilir. Ana pencerede her dönemin kullanılan ve kalan yüzdeleri birlikte görünür. Örneğin %69 kaldığında çubuk %31 doludur. Halkalar ve uyarılar en yüksek kullanımı esas alır. Oturum açma ve hesap seçimi `agy` tarafından yönetilir.
- **Codex** için `codex app-server` üzerinden `account/rateLimits/read` çağrılır. Dönemler bildirilen süreye göre eşleştirilir. Örneğin 300 dakika beş saatlik, 10080 dakika haftalık kotadır. Son canlı okumadan daha yeni bir yerel oturum kaydı yedek olarak kullanılabilir.
- **OpenCode** için yerel oturumla `opencode.ai/zen/go/v1/usage` sorgulanır. Beş saatlik, haftalık ve aylık dönemlerin oranları ve bilinen yenilenme zamanları ayrı tutulur. Yüzdelik kota okunamadığında yerel oturum maliyetinden oran türetilmez.

Canlı sorgu başarısız olursa bir kez daha denenir. Geçerli yedek bulunamazsa son canlı değer korunur ve okuma zamanı gösterilir. Hiç okunamayan kota “—” ile belirtilir.

Özet, menü çubuğu ve bildirimler izlenen sağlayıcıların tüm dönemlerini dikkate alır. Ortalama yalnızca okunabilen ana dönemleri kapsar. Panelde ve büyük widget’ta ana dönemden daha dolu bir alt kota %70’e ulaştığında ayrı bir uyarı görünür.

Sorgu sonuçlarını ve sürelerini görmek için `log show --last 1h --info --predicate 'subsystem == "com.hayriodabas.LimitWidget"'` kullanın. Hata durumunu denemek için `defaults write com.hayriodabas.LimitWidget LimitWidgetDebugFailLiveProbes "claude_code,codex,antigravity,opencode"` komutunu çalıştırın. Denemeden sonra `defaults delete com.hayriodabas.LimitWidget LimitWidgetDebugFailLiveProbes` ile normal sorgulara dönün.

## Kayıtlar

Uygulama sağlayıcı sorgularını Mac’teki oturumlar üzerinden yapar. Liste ve son okunan değerler `~/Library/Application Support/LimitWidget/subscriptions.json` dosyasında tutulur. Widget yalnızca okur ve gerektiğinde kendi kapsayıcısındaki kopyayı kullanır.

Son sağlayıcıyı silerseniz liste sonraki açılışta boş kalır. Ayarlardan varsayılanları geri yükleyebilirsiniz. Okunamayan bir dosyanın üzerine otomatik kayıt yapılmaz. Dosyayı düzelttikten veya yedeğinizi geri yükledikten sonra **Yeniden Dene** düğmesine basın.

## Logolar

Sağlayıcı logoları [LobeHub Icons](https://github.com/lobehub/lobe-icons) koleksiyonundan (MIT) alınmıştır (`Shared/ProviderLogos.xcassets`). Logolar ve markalar sahiplerine (Anthropic, Google, OpenAI, OpenCode, Anysphere, GitHub, Windsurf, DeepSeek) aittir ve yalnızca ilgili hizmeti tanıtmak için kullanılır.

## Yapı

- `Shared/DesignSystem.swift` — renk tonları, sağlayıcı simgeleri, kullanım çubuğu ve halkası
- `Shared/ProviderUsage.swift` — dönemler, ana kota, filtreler, sıralama ve özet hesapları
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
