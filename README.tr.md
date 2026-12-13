# MacBridge

**Claude'un Mac'inizdeki Notlar, Anımsatıcılar, Takvim, Günlük, Kişiler, Mesajlar, Mail, Telefon ve Kestirmeler uygulamalarına ekran kontrolü olmadan erişmesini sağlar.**

[English](README.md)

![MacBridge penceresi](docs/screenshot-tr.png)

MacBridge, küçük bir Mac uygulamasıyla birlikte gelen yerel bir [MCP](https://modelcontextprotocol.io) sunucusudur. Uygulamayı açarsınız, Claude'u (Claude for Mac ve/veya Claude Code) bağlarsınız, istediğiniz uygulamaları bağlarsınız ve her biri için **Okuma** ve **Yazma** iznini ayrı ayrı seçersiniz.

- **Varsayılan olarak yerel.** MacBridge kurulduğu haliyle hiçbir ağı dinlemez, hiçbir yere veri göndermez. Mac'ten dışarı çıkan tek şey, Claude'dan göndermesini ya da başlatmasını istediğiniz mesajlar, e-postalar ve aramalardır. [Uzaktan erişim](#uzaktan-erişim-webde-telefonda-ve-claude-duette-claude) siz açana kadar kapalıdır; açtığınızda da yalnızca seçtiğiniz uygulamaları paylaşır.
- **Silme yok.** Hiçbir uygulamada silme aracı yoktur.
- **Siz açarsınız.** Siz bağlamadan hiçbir şey bağlı değildir; Claude yalnızca açtığınız uygulamaların araçlarını görür.
- **Tek küçük uygulama.** Tek bir Swift ikili dosyası (yaklaşık 1 MB), bağımlılık yok, Apple Silicon ve Intel için. macOS 14 Sonoma veya üstü.
- **Sizin dilinizde.** Uygulama Mac'inizin dilini kullanır (şimdilik İngilizce ve Türkçe).

## Kurulum

### Tek komutla (önerilen)

Terminal'e yapıştırın:

```bash
curl -fsSL https://raw.githubusercontent.com/efey1ldirim/mac-bridge/main/install.sh | bash
```

Komut son sürümü indirir, SHA-256 özetini ve kod imzasını doğrular, `MacBridge.app`'i `/Applications` klasörüne koyar ve açar. Güncellemek için aynı komutu yeniden çalıştırın. Xcode ya da başka bir derleme aracı gerekmez.

### Elle

1. [Son sürüm](https://github.com/efey1ldirim/mac-bridge/releases/latest) sayfasından **MacBridge.zip** dosyasını indirin.
2. Çift tıklayıp açın, **MacBridge**'i **Uygulamalar** klasörüne sürükleyin.
3. MacBridge'i açın. İlk açılışta macOS geliştiriciyi doğrulayamadığını söyler, çünkü MacBridge Apple'a onaylatılmamıştır (bunun için ücretli Apple Developer ID gerekir). **Bitti**'ye tıklayın, sonra **Sistem Ayarları → Gizlilik ve Güvenlik**'e gidin, **Güvenlik** bölümüne inip **Yine de Aç**'a tıklayın. Bunu yalnızca bir kez yaparsınız.

   3. adım yerine Terminal'de `xattr -dr com.apple.quarantine /Applications/MacBridge.app` komutunu da çalıştırabilirsiniz.

MacBridge'i İndirilenler'den değil, Uygulamalar klasöründen açın. İndirilen yerden açılırsa macOS geçici bir kopya çalıştırır ve MacBridge önce uygulamayı taşımanızı ister.

## Ayarlama

MacBridge'i ilk açtığınızda bir hoş geldin ekranı ne yaptığını anlatır. Sonra:

1. **Claude:** **Claude for Mac** ve/veya **Claude Code** kartında **Bağla**'ya tıklayın.
   - Claude for Mac: MacBridge, `~/Library/Application Support/Claude/claude_desktop_config.json` dosyasına eklenir (dosya önce yedeklenir, öteki sunucular korunur). Sonra Claude'u yeniden başlatın.
   - Claude Code: MacBridge, `claude mcp add --scope user` ile tüm projelere eklenir. Yeni oturumlarda geçerli olur.
2. **Uygulamalar:** istediğiniz her uygulamanın kartında **Bağla**'ya tıklayın. macOS gereken izni ister ve **Okuma** açılır. **Yazma** ayrı bir onay kutusudur.
3. Bir iznin Sistem Ayarları'ndan açılması gerekiyorsa (Tam Disk Erişimi gibi) kartta bir ünlem ve **Sistem Ayarları'nı Aç…** bağlantısı çıkar. Ayarlardan dönünce pencere kendini yeniler (⌘R da yeniler).
4. Okuma ve Yazma'nın ikisi de kapatılırsa uygulamanın bağlantısı kesilir.

Seçimler `~/Library/Application Support/MacBridge/access.json` dosyasında tutulur. Sunucu her çağrıda bu dosyaya uyar: kapalı bir uygulamanın araçları Claude'a listelenmez, çağrılırsa reddedilir. Bir şeyi değiştirdiğinizde MacBridge, Claude'a araç listesinin değiştiğini bildirir.

**Yardım → MacBridge'e Hoş Geldiniz** hoş geldin ekranını yeniden açar.

## Uzaktan erişim (webde, telefonda ve Claude Duet'te Claude)

Claude for Mac ve Claude Code, MacBridge'i Mac'inizde kendileri başlatır. Webdeki Claude (claude.ai), telefondaki Claude ve Claude Duet ise bulutta çalışır; MacBridge'e ulaşmak için internette bir adrese ihtiyaç duyarlar. **Uzaktan Erişim**, Mac'inize bir tünel üzerinden ücretsiz böyle bir adres verir ve onu Claude'a *özel bağlayıcı* (custom connector) olarak eklemenizi sağlar. Arada MacBridge'e ait bir sunucu yoktur.

### Açma

**Uzaktan Erişim** kartında **Kur…**'a tıklayın. Kısa bir rehber, her sayfada bir adım olacak şekilde sizi yönlendirir:

1. **MacBridge'i Her Yerden Kullanın:** uzaktan erişimin ne yaptığı ve ne yapmadığı.
2. **Bir Tünel Seçin:**
   - **Tailscale Funnel (önerilen):** ücretsizdir ve adres hep aynı kalır. [Tailscale](https://tailscale.com/download/mac)'i kurun, açın ve giriş yapın (ücretsiz kişisel hesap yeterli).
   - **Cloudflare:** `brew install cloudflared` ile kurun. Hesap gerekmez ama tünel her başladığında (örneğin yeniden başlatmadan sonra) adres değişir ve bağlayıcıyı Claude'a yeniden eklersiniz.

   Sayfa, tünel kurulunca bunu kendiliğinden fark eder.
3. **Neleri Paylaşacağınızı Seçin:** Claude'un uzaktan kullanabileceği uygulamaları işaretleyin. İşaretlemediğiniz hiçbir şey paylaşılmaz; paylaşılan da uygulamanın kendi Okuma ve Yazma izninden fazlasını alamaz.
4. **Açılıyor:** MacBridge arka planda küçük bir hizmet (pencere kapalıyken de çalışır, oturum açtığınızda yeniden başlar) ve tüneli başlatır. Tailscale'de ilk seferde bu Mac için Funnel'a izin vermenizi ister: **Tailscale'i Aç…**'a tıklayın, tarayıcıda izin verin; rehber kendiliğinden devam eder.
5. **MacBridge'i Claude'a Ekleyin:** aşağıdaki adımlar; bağlayıcı adresi ve erişim kodu kopyalamaya hazır.

Sonrasında kart durumu, bağlayıcı adresini, erişim kodunu (göz simgesine basana kadar gizli) ve paylaşılan uygulamaları (**Düzenle…** ile değişir) gösterir. Anahtar uzaktan erişimi kapatıp açar; **⋯** menüsü rehberi yeniden açar ya da yeni erişim kodu üretir.

### Claude'a ekleme
### Claude'a ekleme

1. [claude.ai](https://claude.ai)'da: **Ayarlar → Bağlayıcılar → Özel bağlayıcı ekle** (Settings → Connectors → Add custom connector).
2. MacBridge'deki **Bağlayıcı adresi**ni yapıştırın (`/mcp` ile biter). Gelişmiş OAuth alanlarını boş bırakın.
3. MacBridge'in giriş sayfası açılır. MacBridge'de görünen **Erişim kodu**nu yazın ve **Onayla**'ya tıklayın.

Claude bir kez giriş yapar ve girişli kalır. Özel bağlayıcılar Claude hesabınıza bağlıdır; aynı bağlayıcı Claude mobil uygulamalarında ve Claude Duet'te de görünür.

### Güvenlik

- **Yalnızca Mac uyanıkken.** Claude, MacBridge'e yalnızca Mac'iniz açık, uyanık ve internete bağlıyken ulaşabilir. Mac uyursa araçlar o uyanana kadar çalışmaz. Uyanık tutmak için **Sistem Ayarları → Pil/Enerji**'yi değiştirin ya da Terminal'de `caffeinate -s` çalıştırın.
- **Anahtar, erişim kodudur.** Bağlayıcı adresini *ve* erişim kodunu bilen herkes paylaşılan uygulamaları kullanabilir. Kodu kimseyle paylaşmayın. **Yeni Erişim Kodu…** (**⋯** menüsünde) yeni bir kod üretir ve şu an bağlı tüm Claude'ların oturumunu kapatır; yeni kodla yeniden giriş yaparlar. 5 yanlış denemeden sonra giriş 15 dakika kilitlenir.
- **Girişler yalnızca Claude'a döner.** Giriş sayfası sonucu yalnızca `claude.ai`, `claude.com` veya bu Mac'teki bir programa (`localhost`) gönderir; Claude'u taklit eden bir sayfa bunu toplayamaz. Başka adresler `remote.json` içindeki `allowedRedirectHosts`'a eklenebilir.
- **Neler açılıyor.** Yalnızca paylaşılan olarak işaretli uygulamaların MCP araçları; Mac'inizdeki başka hiçbir şey. Okuma ve Yazma her çağrıda yeniden denetlenir.
- **Tünel neyi görür.** Trafiği tünel şirketi taşır. Tailscale Funnel'da bağlantı Mac'inize kadar şifrelidir; Cloudflare'in hızlı tünelinde şifreleme Cloudflare'de açılır ve Cloudflare trafiği görebilir.
- **Kapatmak için** karttaki anahtarı kapatın. Hizmet durur, tünel kapanır ve adres artık çalışmaz.

Ayarlar ve girişler `~/Library/Application Support/MacBridge/` içinde tutulur (`remote.json`, `remote-auth.json`, `remote-state.json`; yalnızca siz okuyabilirsiniz). Hizmet `~/Library/LaunchAgents/local.mac-bridge.remote.plist`, kaydı `~/Library/Logs/MacBridge/remote.log` dosyasıdır.

**Kendi tüneliniz veya proxy'niz:** `remote.json` içinde `"tunnel": "custom"` ve `"publicURL": "https://sizin.adresiniz"` yazın ve o adresi `http://127.0.0.1:8787`'e (`port` ayarı) yönlendirin. MacBridge'in kendisi yalnızca bu Mac'te (`127.0.0.1`) dinler.

### Nasıl çalışıyor

`mac-bridge remote`, `127.0.0.1` üzerinde MCP'nin Streamable HTTP'sini konuşan (`POST /mcp`, JSON yanıtlar) küçük bir HTTP sunucusudur ve kendi OAuth 2.1 yetkilendirme sunucusudur: keşif (RFC 9728 ve RFC 8414), dinamik istemci kaydı (RFC 7591), PKCE'li (S256) yetkilendirme kodu ve yenilenen refresh token'lar. Erişim token'ları 1 saat, refresh token'lar 90 gün geçerlidir; yalnızca SHA-256 özetleri saklanır. Tünel, internetteki HTTPS adresini bu porta yönlendirir.

## İzinler

İzinler Claude'a değil **MacBridge**'e verilir. Sunucu açılışta kendini "sorumlu süreç" olarak yeniden başlatır, bu yüzden aynı izinler Claude for Mac, Claude Code ve Terminal'de geçerlidir. Sürümler aynı sertifikayla imzalanır, bu yüzden güncellemek izinleri sıfırlamaz.

| Ne için | Ayar (Sistem Ayarları → Gizlilik ve Güvenlik) |
|---|---|
| Takvim | **Takvimler** → MacBridge → Tam Erişim |
| Anımsatıcılar | **Anımsatıcılar** → MacBridge |
| Notlar | **Otomasyon** → MacBridge → Notlar |
| Kişiler | **Kişiler** → MacBridge |
| Günlük, Mesajlar, Mail, arama geçmişi (okuma) | **Tam Disk Erişimi** → `MacBridge.app` ekleyin |
| Mesaj ve e-posta gönderme | **Otomasyon** → MacBridge → Mesajlar / Mail (ilk gönderimde sorulur) |

**Bağla** düğmesi Takvim, Anımsatıcılar, Notlar ve Kişiler izinlerini ister. Tam Disk Erişimi istenemez; MacBridge'i Sistem Ayarları'ndan kendiniz eklersiniz. Bir izin eksik olduğunda araç, hangi ayarın açılacağını söyleyen bir hata döndürür.

## Araçlar

| Araç | Tür | Ne yapar |
|---|---|---|
| `notes_list_folders` | okuma | Hesaplar ve klasörler (alt klasörler dahil), not sayıları |
| `notes_list_recent` | okuma | Son değiştirilen notlar; `folder`, `account`, `since`, `limit` filtreleri |
| `notes_search` | okuma | Başlıkta ve/veya içerikte arama; eşleşme çevresinden alıntı döner |
| `notes_read` | okuma | Notun tam metni (`format: text/html`) |
| `notes_create` | yazma | Yeni not (başlık + metin, klasör seçimi) |
| `notes_append` | yazma | Var olan notun sonuna metin ekler |
| `reminders_list_lists` | okuma | Listeler ve açık anımsatıcı sayıları |
| `reminders_get` | okuma | Açık, tamamlanmış ya da hepsi; liste, tarih aralığı ve metin filtresi |
| `reminders_create` | yazma | Başlık, son tarih (saatli/saatsiz), not, öncelik, liste, URL |
| `reminders_update` | yazma | Tamamlandı işaretleme/geri açma; başlık, tarih, not, öncelik ve liste değiştirme |
| `calendar_list_calendars` | okuma | Takvimler (hesap, renk, yazılabilir mi) |
| `calendar_get_events` | okuma | Tarih aralığındaki etkinlikler. **Tekrarlayan etkinliklerin her örneği ayrı döner.** |
| `calendar_create_event` | yazma | Tüm gün/saatli etkinlik, konum, not, URL, uyarılar, tekrar kuralı |
| `calendar_update_event` | yazma | Etkinliği değiştirir. Tekrarlayanlarda `occurrence_start` + `span: this/future` |
| `journal_list_entries` | okuma | Tarih aralığındaki kayıtlar (başlık, alıntı, konumlar) |
| `journal_read_entry` | okuma | Kaydın tam metni, konumları (ad, şehir, koordinat), ekleri |
| `journal_search` | okuma | Başlık ve metinde arama (büyük/küçük harf ve aksan duyarsız) |
| `contacts_search` | okuma | Ad, şirket, telefon (rakamlara göre) veya e-postayla arama; grup filtresi |
| `contacts_get` | okuma | Kişinin tüm bilgileri: telefonlar, e-postalar, adresler, doğum günü, bağlantılar |
| `contacts_list_groups` | okuma | Gruplar ve kişi sayıları |
| `contacts_create` | yazma | Yeni kişi (ad, şirket, telefonlar, e-postalar, doğum günü, grup) |
| `contacts_update` | yazma | Ad, şirket, unvan, doğum günü değiştirme; telefon ve e-posta ekleme |
| `messages_list_chats` | okuma | Sohbetler: katılımcılar (Kişiler'deki adlarıyla), son mesaj, okunmamış sayısı |
| `messages_read` | okuma | Bir sohbetin mesajları; `chat_id` ya da ad, numara veya e-postayla seçilir |
| `messages_search` | okuma | Tüm mesaj metinlerinde arama (büyük/küçük harf ve aksan duyarsız) |
| `messages_send` | yazma | iMessage veya SMS gönderir (numara, e-posta, `chat_id` ya da tek kişiye denk gelen ad) |
| `mail_list_accounts` | okuma | Hesaplar ve posta kutuları (ileti ve okunmamış sayıları) |
| `mail_list_messages` | okuma | E-postalar; hesap, posta kutusu, tarih, okunmamış ve bayraklı filtreleri. Varsayılan: tüm gelen kutuları |
| `mail_search` | okuma | Konu, gönderen, alıcı ve önizlemede arama. `deep: true` ile tam metinde arar |
| `mail_read` | okuma | E-postanın başlıkları, metni (HTML metne çevrilir) ve ek adları |
| `mail_create_draft` | yazma | E-postayı göndermeden Taslaklar'a kaydeder |
| `mail_send` | yazma | E-posta gönderir |
| `phone_call_history` | okuma | Aramalar (telefon ve FaceTime): kim, ne zaman, gelen/giden, cevapsız, süre |
| `phone_call` | yazma | Telefon veya FaceTime araması başlatır |
| `shortcuts_list` | okuma | Kestirmeler (ad, kimlik, klasör) |
| `shortcuts_run` | yazma | Bir kestirmeyi metin girdisiyle çalıştırır ve çıktısını döndürür |

Tarihler Mac'inizin saat diliminde, ISO 8601 biçiminde döner: `2026-12-07T14:30:00+03:00`. Tüm gün öğeleri `2026-12-07` biçimindedir.

Terminalden deneme:

```bash
B=/Applications/MacBridge.app/Contents/MacOS/mac-bridge
$B tools
$B call calendar_get_events '{"start":"today","end":"2026-12-31"}'
$B call notes_search '{"query":"toplantı"}'
$B setup        # tüm izinleri denetler
```

### Salt okunur mod

`MAC_BRIDGE_READONLY=1` ortam değişkeniyle yazma araçları, uygulamadaki seçimlerden bağımsız olarak ne listelenir ne çalışır.

- Claude for Mac: `mac-bridge` kaydına `"env": {"MAC_BRIDGE_READONLY": "1"}`
- Claude Code: `claude mcp add --scope user mac-bridge -e MAC_BRIDGE_READONLY=1 -- /Applications/MacBridge.app/Contents/MacOS/mac-bridge serve`

### Elle ekleme

**Bağla** düğmelerinin yaptığı:

- Claude for Mac: `~/Library/Application Support/Claude/claude_desktop_config.json` içinde `mcpServers.mac-bridge` = `{"command": "/Applications/MacBridge.app/Contents/MacOS/mac-bridge", "args": ["serve"]}`.
- Claude Code: `claude mcp add --scope user mac-bridge -- /Applications/MacBridge.app/Contents/MacOS/mac-bridge serve`

Aynı ikili dosya hem pencere hem sunucudur: standart girdisi bir boru (pipe) olduğunda ya da `serve` ile MCP sunucusu; Finder'dan, `open` ile ya da `app` ile açıldığında pencere.

## Nasıl çalışıyor

- **Takvim ve Anımsatıcılar:** EventKit. Tekrarlayan etkinlikleri EventKit kendisi açar; en fazla 4 yıllık aralık kabul ettiği için uzun aralıklar 1'er yıllık parçalara bölünür.
- **Notlar:** JXA (JavaScript for Automation), ayrı bir `osascript` sürecinde çalışır (sunucunun içinde çalışsa macOS, Claude'un arka plandaki sunucusunu açık MacBridge uygulaması sanar ve pencere artık açılmaz). Özellikler klasör başına toplu okunur (her özellik için tek Apple Event), bu yüzden aramalar yaklaşık 0,3 saniye sürer. `NoteStore.sqlite` doğrudan okunsa daha hızlı olurdu, ama not gövdeleri sıkıştırılmış ve belgelenmemiş protobuf biçiminde ve Tam Disk Erişimi gerektiriyor; bu yüzden resmî betik arayüzü kullanılıyor.
- **Günlük:** yerel veritabanından okunur (aşağıya bakın).
- **Kişiler:** Contacts çerçevesi. Mesajlar, Mail ve arama geçmişindeki numaralar ve adresler buradan isme çevrilir; numaralar son 10 haneye göre eşleşir, böylece `+90 532…` ile `0532…` aynı kişiye denk gelir.
- **Mesajlar:** `~/Library/Messages/chat.db` dosyasından okunur. Yeni macOS'larda metin çoğu zaman yalnızca arşivlenmiş `attributedBody` alanında durur; bu alan arşiv açılmadan doğrudan baytlardan okunur, böylece bozuk veri sunucuyu çökertemez. Tepkiler (tapback) ve grup olayları gösterilmez. Gönderme, Mesajlar'ın AppleScript `send` komutuyla yapılır.
- **Mail:** listeleme ve arama Mail'in kendi dizininden (`~/Library/Mail/V10/MailData/Envelope Index`) yapılır, Mail'in açık olması gerekmez. Gövdeler `.emlx` dosyalarından okunur ve küçük bir MIME çözücüyle açılır (base64, quoted-printable, karakter kümeleri, HTML'den metne). Gmail'de her ileti bir kez "Tüm Postalar"da tutulur, gelen kutusu ve gönderilenler etiketle gösterilir; filtreler ve `mailbox` alanı bu etiketleri kullanır. Taslak ve gönderme Mail'in AppleScript'iyle yapılır.
- **Telefon:** arama geçmişi `~/Library/Application Support/CallHistoryDB/CallHistory.storedata` dosyasından okunur (iPhone aramaları iCloud ve Süreklilik üzerinden buraya gelir). Arama, `tel:` / `facetime:` bağlantısı açılarak başlatılır.
- **Kestirmeler:** `shortcuts` komut satırı aracı (`list`, `run`).

### Günlük

Günlük'ün AppleScript sözlüğü yok. Kestirmeler eylemleri kayıt oluşturabiliyor ama kayıtları döndüremiyor, bu yüzden okumak için kullanılamıyor. Yerel Core Data deposu (`~/Library/Group Containers/group.com.apple.moments/Library/moments.sqlite`) Tam Disk Erişimi ile korunuyor; başlık ve metin Mac'te şifresiz RTF olarak tutuluyor (uçtan uca şifreleme iCloud eşitlemesi için geçerli), konumlar yer adı, şehir ve koordinat taşıyor.

- **Okuma:** bu veritabanından. Günlük'ün dosyaları hiçbir zaman yazma için açılmaz: her okumada veritabanı ve WAL dosyası özel bir geçici klasöre kopyalanır ve kopya okunur; dosyalar değişmedikçe kopya yeniden kullanılır.
- **Yazma: yok.** Tek yol Kestirmeler'deki *Kayıt Oluştur* eylemi; macOS içinde bir uygulama eylemi bulunan üretilmiş bir kestirmeyi içe aktarmayı reddettiği için bu otomatik kurulamıyor. Veritabanına doğrudan yazmak veriyi ve iCloud eşitlemesini bozabileceği için yapılmıyor.

## Bilinen sınırlar

- **Günlük:** okuma, Apple'ın belgelenmemiş veritabanı şemasına (`ZJOURNALENTRYMO`) dayanır; bir macOS güncellemesi bozabilir (`mac-bridge journal-probe` şemayı gösterir). Yalnızca okuma var. Fotoğraf ve çizim eklerinin yalnızca sayısı döner. Günlük kilidinin (Face ID / parola) yerel veritabanını da şifreleyip şifrelemediği denenmedi; şifreliyorsa araçlar anlaşılır bir hata verir.
- **Notlar:** parolayla kilitli notlar betiklerle okunamaz ve değiştirilemez; `locked: true` olarak işaretlenir. `notes_append` notun HTML'ine ekler, çok karmaşık biçimlendirmede küçük kaymalar olabilir. Son Silinenler, adıyla istenmedikçe aramalara ve listelere dahil edilmez.
- **Takvim:** tekrarlayan etkinliğin tekrar kuralı kaldırılamaz (gelecekteki örnekleri silmekle eşdeğer olurdu). Katılımcı eklenemez; EventKit izin vermiyor.
- **Anımsatıcılar:** alt görevler, etiketler ve akıllı listeler EventKit'te görünmez. Saatli son tarih aynı saate bir uyarı da ekler; `alert: false` ile kapatılır.
- **Kişiler:** kişi notları Apple'ın özel bir yetkisini gerektirir, okunamaz. İlişkiler (anne, eş…) macOS'ta okunamaz.
- **Mesajlar:** belgelenmemiş `chat.db` şemasına dayanır. Eklerin yalnızca adı ve türü döner. Silinmiş veya geri alınmış mesajlarda metin olmayabilir (`unsent: true`). Gönderilen mesaj hemen "gönderildi" sayılır; iletilip iletilmediği `messages_read` ile görülür.
- **Mail:** belgelenmemiş Envelope Index şemasına dayanır. Gövdesi indirilmemiş iletilerde yalnızca Mail'in önizleme metni döner (`note` alanı bunu söyler). `deep` arama en fazla 3000 ileti tarar (denemede yaklaşık 2500 ileti 5 saniye sürdü). Okundu/bayrak işaretleme ve ek indirme yok. Mail 16, AppleScript ile verilen metni görünmez bir alıntı kutusuna koyar: HTML gösteren programlarda normal görünür, düz metin gösterenlerde satırlar "> " ile başlar. `mail_read` bu iletilerin HTML kısmını okuyup temiz metin döndürür.
- **Telefon:** Mac'te sesli mesaj verisi yok. `phone_call` aramayı Telefon/FaceTime'a devreder; macOS ekranda onay isteyebilir.
- **Kestirmeler:** kestirmenin eylemleri okunamaz, düzenlenemez. `shortcuts_run` kestirme ne yapıyorsa onu yapar, bu yüzden yazma aracı sayılır. Metin olmayan çıktılar (görsel, PDF…) `~/Library/Caches/mac-bridge/shortcut-output/` klasörüne kaydedilir.

## Kaynak koddan derleme

Yalnızca kodu değiştirmek istiyorsanız gerekir. Xcode komut satırı araçları gerekir (`xcode-select --install`).

```bash
git clone https://github.com/efey1ldirim/mac-bridge.git
cd mac-bridge
./build.sh                 # bu Mac için build/MacBridge.app
./build.sh --release       # Apple Silicon ve Intel için tek uygulama + dist/MacBridge.zip ve özeti
open build/MacBridge.app
```

`build.sh`, Apple Development ya da Developer ID sertifikanız varsa onunla imzalar; yoksa ad hoc imzalar (o zaman macOS her yeniden derlemeden sonra izinleri yeniden isteyebilir).

## Kaldırma

1. Claude Code'da: `claude mcp remove --scope user mac-bridge`. Claude for Mac'te: `~/Library/Application Support/Claude/claude_desktop_config.json` içinden `mac-bridge`'i silin. Uzaktan Erişim'i kullandıysanız önce anahtarla kapatın (ya da `launchctl bootout gui/$(id -u)/local.mac-bridge.remote` çalıştırıp `~/Library/LaunchAgents/local.mac-bridge.remote.plist` dosyasını silin) ve bağlayıcıyı Claude'dan kaldırın.
2. `/Applications/MacBridge.app` ve `~/Library/Application Support/MacBridge` klasörünü silin.
3. İsterseniz MacBridge'i Sistem Ayarları → Gizlilik ve Güvenlik'ten de kaldırın.

## Dosyalar

```
Sources/main.swift            pencere mi sunucu mu, komut satırı, kendini "sorumlu süreç" olarak başlatma
Sources/AppUI.swift           MacBridge penceresi (SwiftUI): Claude ve uygulama kartları
Sources/Welcome.swift         hoş geldin ekranı (ilk açılış; Yardım menüsü)
Sources/AccessConfig.swift    uygulama başına okuma/yazma ayarları (access.json)
Sources/Permissions.swift     macOS izinlerini denetleme ve isteme
Sources/ClaudeClients.swift   Claude for Mac ve Claude Code'a ekleme
Sources/MCP.swift             MCP (stdio üzerinden JSON-RPC), araç kaydı, erişim ve salt okunur mod denetimi
Sources/RemoteConfig.swift    Uzaktan Erişim ayarları (remote.json) ve arka plan hizmetinin durumu
Sources/RemoteUI.swift        penceredeki Uzaktan Erişim kartı
Sources/RemoteSetup.swift     uzaktan erişim kurulum rehberi (her adım bir sayfa)
Sources/RemoteAgent.swift     arka plan hizmetini (LaunchAgent) kurma ve kaldırma
Sources/RemoteServer.swift    mac-bridge remote: HTTP üzerinden MCP (POST /mcp) ve adresleri
Sources/HTTPServer.swift      127.0.0.1'de küçük bir HTTP/1.1 sunucusu (Network framework)
Sources/OAuth.swift           OAuth 2.1 sunucusu: keşif, kayıt, erişim kodlu giriş sayfası, token'lar
Sources/Tunnel.swift          Tailscale Funnel'ı veya Cloudflare hızlı tünelini başlatma
Sources/CalendarTools.swift   Takvim (EventKit)
Sources/RemindersTools.swift  Anımsatıcılar (EventKit)
Sources/NotesTools.swift      Notlar (JXA)
Sources/JournalTools.swift    Günlük okuma araçları
Sources/JournalStore.swift    SQLite anlık kopya okuyucu (Günlük, Mesajlar, Mail, aramalar)
Sources/ContactsTools.swift   Kişiler ve numara/adres → isim çevirisi
Sources/MessagesTools.swift   Mesajlar (chat.db okuma, AppleScript ile gönderme)
Sources/MailTools.swift       Mail (Envelope Index, .emlx + MIME, AppleScript ile taslak/gönderme)
Sources/PhoneShortcutsTools.swift  Telefon (arama geçmişi, arama) ve Kestirmeler
Sources/JXA.swift             JXA / AppleScript çalıştırıcı, izin hataları
Sources/Setup.swift           mac-bridge setup
Resources/Info.plist          izin açıklamaları, paket kimliği (local.mac-bridge)
Resources/<dil>.lproj/        pencere metinleri ve izin pencereleri: en (temel) ve tr
Resources/AppIcon.icns        uygulama simgesi (tools/make-icon.swift ile çizilir)
install.sh                    tek komutla kurulum
build.sh                      derleme, imzalama, paketleme
```

### Yeni dil ekleme

`Resources/en.lproj` klasörünü `Resources/<kod>.lproj` olarak kopyalayın (örneğin `de.lproj`), `Localizable.strings` içindeki her satırın sağ tarafını çevirin (izin pencereleri için Türkçedeki gibi bir `InfoPlist.strings` ekleyin) ve dil kodunu `Resources/Info.plist` içindeki `CFBundleLocalizations` listesine ekleyin. Kod değişikliği gerekmez.

## Lisans

[MIT](LICENSE)
