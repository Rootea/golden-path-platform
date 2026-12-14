# Görev 3 — Performans: yük testi, kapasite ve kesintisiz deploy

Bütün ölçümler bu laptop'taki kind cluster'ında. Yük üretici cluster içinde, `loadtest` namespace'inde bir Job (`perf/run.sh`). Her koşunun ham çıktısı `perf/results/<UTC zaman>-<senaryo>.{json,log}` altında. Tablolardaki sayılar bu dosyalardan ve Prometheus'tan.

## Ortam ve ölçüm koşulları

| | |
|---|---|
| Makine | Windows 11, Docker Desktop (engine 26.1.4, WSL2 kernel 5.15), Docker'a 8 vCPU / 15,5 GiB |
| Cluster | kind, Kubernetes v1.37.0, 1 control-plane + 1 worker |
| Hedef | `http://web-portal.prod.svc.cluster.local:8080/` (prod, Service üzerinden) |
| Yük üretici | k6 v2.4.0, 1 CPU / 1Gi Guaranteed pod; `dropped_iterations=0` her koşuda üreticinin yetiştiğini gösteriyor |
| Güç ve yük | Şarj takılı, uyku kapalı, makinede başka ağır iş yok. Pil altında aynı sayfa 19,2 yerine 32,4 ms CPU tuttu. Bir koşu makine uykuya geçince (34 dk), bir koşu da host'ta ağır bir iş başlayınca (host CPU %76) bozuldu. Bu koşular atıldı ya da tabloda geçersiz diye işaretlendi. Docker'a makinenin 8 mantıksal çekirdeğinin hepsi verilmiş; host'taki her yük doğrudan ölçüme biniyor. |

**Neden cluster içinde:** dışarıdan (port-forward ya da ingress) gelen yük Docker'ın host-kind ağ katmanından geçer; o katman kendi gecikmesini ekler ve uygulamadan önce darboğaz olur. İçeride yük, servis trafiğinin gittiği yoldan gidiyor (Service DNS, kube-proxy, NetworkPolicy).

### VM saati yavaş: ölçümlere etkisi

Docker Desktop'ın WSL2 VM'inde saat gerçek zamandan yavaş akıyor. Ölçüm zinciri:

1. Bir HTTP sunucusunun `Date` başlığına göre 61 sn geçerken host'ta 61,28 sn, node'da (`/proc/uptime`) 55,92 sn geçti.
2. 87 saniyelik ikinci bir ölçümde node/host oranı 0,916 çıktı. Bir buçuk saat boyunca tekrarlanan ölçümler 0,913-0,916 arasında kaldı.
3. VM kernel'inde adjtimex `tick=9139` (normali 10000), yani oran 0,914. Saatin hızı bu ayardan geliyor. Bir zaman senkronizasyon servisi saati sürekli yavaşlatıyor, başka bir mekanizma da yaklaşık 30 sn'de bir 2,7 sn ileri atlatıyor. Bu iki mekanizmanın kim olduğunu doğrulamadım; Docker Desktop/WSL güncellemesi düzeltmesi beklenir.
4. Saat kaynağını `tsc`'den `hyperv_clocksource_tsc_page`'e çevirmek oranı değiştirmedi (0,915). Bu değişiklik geri alındı.

**Etkileri ve aldığım önlemler:**
- **Adım etiketleri:** k6'nın adım etiketi önce duvar saatinden hesaplanıyordu. Saat atladığı için her adımın isteklerinin ~%10'u son adıma yazılıyordu (8 istek/sn'lik bir adımda 60 sn'de 670 istek). Etiket artık k6'nın kendi planındaki iterasyon sırasından geliyor (commit `259fb8b`); o tarihten önceki stress koşuları kullanılmadı.
- **Gecikme ve hız:** k6 süreleri VM'in monotonic saatiyle ölçüyor. Gerçek zamanda gecikmeler ~%8,6 daha uzun, istek hızı ~%8,6 daha düşük. Tablolar VM saatinde. SLO sınırına yakın kararlarda pay bırakıldı: ölçülen p95 > 455 ms ise (500 × 0,914) SLO kırılmış sayıldı.
- **CPU limiti:** CFS kotası VM saatiyle sayıldığı için 250m limit gerçek zamanda ~0,229 core ediyor. Prometheus'ta doymuş bir pod'un CPU'su 0,25 değil ~0,225 görünüyor.
- **Karşılaştırma:** saat hızı ölçüm boyunca sabit kaldığı için deneylerin birbiriyle karşılaştırılması geçerli.

## 3a. Test tasarımı

Script'ler `perf/scripts/`, çalıştırma talimatı `perf/README.md`.

| Senaryo | Executor | Soru |
|---|---|---|
| smoke | 1 VU, 30 sıralı istek | Prod ayakta mı, her sayfa sipariş listesini gösteriyor mu? Hata payı sıfır. |
| load | `constant-arrival-rate` | `RATE` istek/sn'de `DURATION` boyunca SLO tutuyor mu? |
| stress | `ramping-arrival-rate`, merdiven | SLO hangi adımda kırılıyor? Her adım ayrı değerlendiriliyor. |
| spike | `ramping-arrival-rate` | Ani sıçramada SLO tutuyor mu, sonra toparlanıyor mu? |
| rollout | `constant-arrival-rate` | Kapasitenin %60'ında yük varken GitOps rollout'unda kaç istek başarısız oluyor? |

- **Başarı tanımı:** HTTP 200 başarı değil. `page.js` orders-api'ye ulaşamayınca da 200 dönüyor ve "ulaşılamadı" yazıyor. Bir istek ancak gövdede başlık, en az bir `ORD-` satırı ve "Toplam N" satırı varsa başarılı (`order_list_visible`). Başarısızlıklar nedene göre sayılıyor: `network`, `http_status`, `upstream_error`, `unexpected_body`.
- **SLO threshold:** `http_req_duration p(95)<500` ve `order_list_visible rate>=0.99`. Kırılırsa k6 99 koduyla, yani kırmızı bitiyor.
- **Yük modeli: istek hızı (open model).** Gerçek kullanıcılar birbirinin cevabını beklemeden gelir. VU tabanlı kapalı modelde sistem yavaşladıkça gönderilen yük de düşer (coordinated omission); gecikme olduğundan iyi görünür ve RPS kontrol edilen girdi olmaktan çıkıp bir sonuç olur. Kapasite sorusu "X istek/sn'de SLO tutuyor mu" olduğu için girdi istek hızı olmalı.

## 3b. Kapasite

### Deney 0: başlangıç ayarları

İki uygulama da 1 replika, CPU 250m/250m, bellek 256Mi/512Mi. Stress merdiveni: 6-16 istek/sn, adım başına 1 dk ([sonuç](../perf/results/20261213T113113Z-stress.json)).

| Adım (istek/sn) | 6 | 8 | 10 | 11 | 12 | 13 | 14 | 16 |
|---|---|---|---|---|---|---|---|---|
| p95 | 34 ms | 67 ms | 79 ms | 196 ms | 164 ms | 162 ms | **3,28 sn** | 5,83 sn |
| Başarı | %100 | %100 | %100 | %100 | %100 | %100 | **%62,7** | %32,2 |

13'ten 14'e geçerken sistem uçurumdan düşüyor. Bütün hatalar `upstream_error`: web-portal orders-api'yi 3 sn bekleyip hata sayfası dönüyor.

**Merdiven kapasiteyi olduğundan yüksek gösteriyor.** Bir dakikalık adım, birikmeleri ve probe kaynaklı restart'ları göstermeye yetmiyor. Kapasiteyi 5 dakikalık sabit yüklerle doğruladım.

Her koşudan önce:
- iki pod da Ready olmalı ve 60 sn boyunca restart olmamalı;
- 6 istek/sn × 1 dk ısınma koşulur ve sonucu atılır (JIT).

| Sabit yük (5 dk) | p95 | p99 | Başarı | orders-api restart | Sonuç |
|---|---|---|---|---|---|
| [7 istek/sn](../perf/results/20261213T124246Z-load.json) | 66 ms | 197 ms | %100 | 0 | **yeşil** |
| [8 istek/sn](../perf/results/20261213T122520Z-load.json) | 469 ms | 1,12 sn | %100 | 0 | sınırda: VM saatinde yeşil, saat payıyla (455 ms) değil |
| [9 istek/sn](../perf/results/20261213T123353Z-load.json) | 1,37 sn | 3,01 sn | %98,89 | 0 | kırmızı |
| [10 istek/sn](../perf/results/20261213T115954Z-load.json) | 1,51 sn | 4,24 sn | %99,77 | 0 | kırmızı (p95) |
| [11 istek/sn](../perf/results/20261213T120823Z-load.json) | 3,02 sn | 5,85 sn | %86,70 | 0 | kırmızı |
| [12 istek/sn](../perf/results/20261213T121656Z-load.json) | 5,83 sn | 5,92 sn | %41,63 | **3** | çöküş: liveness restart'ları |

**Başlangıç kapasitesi: 7 istek/sn.** 8'de p95 469 ms ile sınırda. 7 ile 8 arasındaki eşik keskin. 5 dakikalık ortalamalar:
- 7 istek/sn: orders-api CPU'su efektif limitin %44'ü, throttled periyot %3;
- 8 istek/sn: %70 ve %30.

Throttling başlayınca p95 66 ms'den 469 ms'ye sıçrıyor.

İlk denemedeki 12 ve 13 istek/sn koşuları ([12](../perf/results/20261213T114406Z-load.json), [13](../perf/results/20261213T114948Z-load.json)) merdivenden hemen sonra, liveness restart'ları süren bir pod'a denk geldi; başarı %14 ve %10. Kapasite sonucu olarak sayılmadılar, deney 1'in "önce" kanıtı oldular.

### Darboğaz: orders-api'nin CPU limiti

Adım pencereleri k6'nın Prometheus'a yazdığı `phase` etiketinden alındı; değerler pencere ortalaması.

| Adım | orders-api CPU (core) | orders-api throttled periyot oranı | web-portal CPU | web-portal throttled oranı |
|---|---|---|---|---|
| 6 | 0,080 | 0,01 | 0,064 | 0,05 |
| 10 | 0,143 | 0,10 | 0,096 | 0,09 |
| 12 | 0,156 | 0,14 | 0,096 | 0,08 |
| 13 | 0,178 | 0,31 | 0,090 | 0,08 |
| 14 | **0,225** | **0,97** | 0,108 | 0,16 |
| 16 | **0,222** | **0,98** | 0,097 | 0,16 |

- **CPU tavanda:** 14 istek/sn'den sonra orders-api CPU'su ~0,225 core'da düz kalıyor; 250m limitin VM saatindeki karşılığı bu (bkz. ortam). Throttled periyot oranı %97-98: neredeyse her 100 ms'lik CFS periyodu kota bitince durduruluyor.
- **JVM:** canlı thread sayısı 12 istek/sn'de 31, 16'da 103 (`jvm_threads_live_threads`). CPU yetmeyince istekler Tomcat'te birikiyor, gecikme 3 sn'lik upstream timeout'u geçiyor. GC payı %0,6'dan %2,3'e çıkıyor; bellek sorun değil (512Mi limitin 178Mi'si kullanılıyor). JVM yalnız 1 CPU görüyor (`system_cpu_count=1`).
- **web-portal darboğaz değil:** limitinin ~%40'ında.
- **İstek başına maliyet** (JIT ısındıktan sonra): orders-api ~19 ms CPU, web-portal ~9 ms. Sebep `/api/orders/summary`: her istekte 50 sipariş × 3000 tur SHA-256.
- **Teorik tavan:** 0,229 / 0,019 ≈ 12-13 istek/sn. Ölçülen uçurumla örtüşüyor.
- **Sürdürülebilir kapasitenin tavanın çok altında kalma sebebi:** CFS kotası 100 ms'lik periyotlarla işliyor. 250m limitte her periyotta ~23 ms CPU hakkı var, tek bir sayfanın summary hesabı ~19 ms istiyor. Aynı periyoda iki istek denk gelince biri bir sonraki periyodu bekliyor ve birikmeler kuyruk gecikmesini katlıyor. 10 istek/sn'de CPU ortalaması ~0,18 core (%80), ama 15 sn'lik pencerelerde 0,24'e vuran patlamalar var ve throttled oranı %70-87'ye çıkıyor (`perf/results/20261213T115954Z-load.json` dönemi, Prometheus).
- **Aşırı yükte ikinci bir arıza:** liveness probe'u 1 sn'de cevap alamayınca orders-api'yi yeniden başlatıyor. Soğuk JVM yük altında toparlanamıyor ve ölüm sarmalı başlıyor. Event: `Liveness probe failed ... context deadline exceeded`, 12 istek/sn'lik 5 dakikada 3 restart. Bu, kapasite sorununu kesintiye çeviriyor.

### Deneyler

Her deney bir commit. Argo CD rollout'u bitince ölçüm koşuldu. "Sürdürülebilir" = 5 dakikalık sabit yükte iki SLO da yeşil ve restart yok. Ölçümler VM saatinde (bkz. ortam).

| # | Hipotez | Değişiklik (commit) | Beklenen | Ölçülen (RPS / p95 / başarı) | Yorum |
|---|---|---|---|---|---|
| 0 | — | Başlangıç ayarları | — | **7** / 66 ms / %100 (8'de 469 ms, sınırda) | Darboğaz orders-api CPU'su. Aşırı yükte liveness restart döngüsü var. |
| 1 | Aşırı yükte health endpoint'i 1 sn'lik probe timeout'unu kaçırıyor; liveness pod'u öldürüyor, readiness Service'ten düşürüyor | Probe timeout'ları: readiness/startup 3 sn, liveness 5 sn ve 6 başarısızlık ([249057d](https://github.com/Rootea/golden-path-platform/commit/249057d)) | Kapasite değişmez (CPU sınırlı), aşırı yükte restart 0 | **12** / 150 ms / %100, restart 0 ([sonuç](../perf/results/20261213T130529Z-load.json)); merdivende 16'ya kadar restart 0 | Restart hipotezi tuttu. "Kapasite değişmez" tutmadı: 7'den en az 12'ye çıktı. |
| 1b | Kontrol: kazanç probe'dan mı, taze ve sakin ısınmış JVM'den mi? | Probe'lar eski haline döndü, pod taze ([23c00d6](https://github.com/Rootea/golden-path-platform/commit/23c00d6)) | JVM'den geliyorsa 12 yine geçer | 10 istek/sn'de 4 restart, başarı %31 ([sonuç](../perf/results/20261213T131615Z-load.json)); liveness 6 istek/sn'lik ısınmada bile düştü | Kazanç probe'lardan. Geri alındı ([4a1b9db](https://github.com/Rootea/golden-path-platform/commit/4a1b9db)). |
| 2 | Darboğaz orders-api; CPU'su 2 katına çıkarsa tavanı da 2 katına çıkar ve darboğaz web-portal'a (250m, ~9 ms/sayfa) geçer | orders-api prod CPU 500m ([e6080c6](https://github.com/Rootea/golden-path-platform/commit/e6080c6)) | ~20 istek/sn, darboğaz web-portal | **16** / 397 ms / %100 ([sonuç](../perf/results/20261213T141601Z-load.json)); 18'de p95 1,38 sn ([sonuç](../perf/results/20261213T135842Z-load.json)) | Yarı tuttu. ~24 istek/sn'de ikisi birden doyuyor ([merdiven](../perf/results/20261213T134457Z-stress.json)): orders-api 0,458 core / throttled %98, web-portal 0,23 core / throttled %86. web-portal biraz önce doyuyor (k6 timeout'ları, `network` hatası). Darboğaz paylaşılıyor. |
| 3 | Bütçeyi ölçülen maliyete göre bölüp yatay ölçekleme: ikisi ~50'de birlikte doyar | orders-api 3×300m, web-portal 2×250m ([5e1d709](https://github.com/Rootea/golden-path-platform/commit/5e1d709)) | ~30 istek/sn (pod limitinin %60-70'i) | **< 20**: merdivende 20'de p95 743 ms, 25'te başarı %96, 30 ve üstü çöküş ([merdiven](../perf/results/20261213T144043Z-stress.json)) | Tutmadı. Merdivende küçük JVM'ler sayfa başına daha pahalı göründü: 20 istek/sn'de orders-api 24,5 ms, web-portal 12 ms; deney 2'de 16,5 ve 8,8 ms. 1,4 CPU ile 0,75 CPU'luk deney 2'yi geçemedi. Bu açıklama zayıf. web-portal'ın ayarı deney 4'te aynıydı (2×250m) ve 5 dakikalık koşularda 7,8 ms tuttu. 1 dakikalık basamak pencereleri ±%30 oynuyor ve deney 3 sonradan 5 dakikalık koşularla ölçülmedi. 25 istek/sn × 5 dk koşusu ([sonuç](../perf/results/20261213T154101Z-load.json)) geçersiz: başladığı dakikada host'ta ağır bir iş başladı (host CPU %76). Rollout'u kota kilidine takıldı (aşağıda). |
| 4 | Az ama büyük JVM. Deney 3'te üç küçük pod sayfa başına pahalıydı. 2×400m, orders-api'ye deney 2'nin 1,6 katı CPU veriyor; iki uygulamanın surge pod'u da kotaya sığıyor (1,95 / 2 CPU) | orders-api 2×400m ([4fa0612](https://github.com/Rootea/golden-path-platform/commit/4fa0612)); web-portal deney 3'teki gibi 2×250m | ~26 istek/sn | **34** / 355 ms / %100 ([sonuç](../perf/results/20261213T231959Z-load.json)). 36'da p95 572 ms ([sonuç](../perf/results/20261213T232841Z-load.json)); 40'ta 606 ms, başarı %100, restart 0 ([merdiven](../perf/results/20261213T222638Z-stress.json)) | Beklentiyi aştı. İstek başına CPU: orders-api 12,8 ms, web-portal 7,8 ms (30-34 istek/sn'lik 5 dk koşuları). 36'da önce orders-api doyuyor (efektif limitin %67'si, throttled %47), web-portal hemen arkasında (%63, %31). Aşırı yükte çöküş yok: gecikme artıyor, ama istekler başarılı kalıyor. Ara adım 2×300m ([f660342](https://github.com/Rootea/golden-path-platform/commit/f660342)) ölçülemedi: ölçümler host'un yüklü olduğu saate denk geldi. |

Deney 1'in sınırı: [13 istek/sn](../perf/results/20261213T132611Z-load.json) ve [14 istek/sn](../perf/results/20261213T133438Z-load.json) toptan çöktü (başarı %11 ve %10), restart yok. **Deney 1'in sürdürülebilir kapasitesi 12 istek/sn.** Çöküş zarif değil:
- Gelen hız işleme hızını geçince orders-api'deki kuyruk sınırsız büyüyor ve her istek 3 sn'yi aşıyor.
- web-portal vazgeçip hata sayfası dönüyor, orders-api ise terk edilmiş istekleri hesaplamaya devam ediyor; başarılı istek kalmıyor.
- Kod değiştirmeden yük atmak mümkün: Tomcat'in eşzamanlılık ve kuyruk sınırları (`SERVER_TOMCAT_*` env). Sınırı aşan istek hemen reddedilir, kapasite kadarı başarılı kalır. Spike bölümüne bakın.

**Deney 1'in dersi:** 250m'de kapasiteyi CPU'dan önce probe'lar sınırlıyordu. CPU %70-80'e çıkınca health endpoint'i de throttle ediliyor ve 1 sn'lik timeout kaçıyor. Bunun iki sonucu var:
- readiness pod'u Service'ten düşürüyor: eski pod'da ölçümler sırasında 125 readiness hatası;
- liveness pod'u yeniden başlatıyor, soğuk JVM yük altında toparlanamıyor.

Probe'lar artık "yavaş" ile "ölü"yü ayırıyor. Bu ayar uygulama başına değil, chart'ın varsayılanı olarak değişti: aynı tuzak 300 uygulamanın hepsinde vardı.

### Deney 3'ün rollout'u kota kilidine takıldı

Deney 3 commit'i orders-api'yi tek seferde 1×500m'den 3×300m'ye geçirdi. Prod 15 dakika yarım rollout'ta kaldı. Event'lerden zaman çizelgesi:

| UTC | Ne oldu |
|---|---|
| 14:23:03 | Yeni ReplicaSet (300m) pod açamıyor: `exceeded quota: compute, requested: limits.cpu=300m, used: limits.cpu=2, limited: limits.cpu=2`. Eski ReplicaSet yeni replika sayısına, yani 3×500m = 1,5 CPU'ya büyümüş; web-portal 2×250m = 0,5 ile kota dolu. `maxUnavailable` 0 (3 replikanın %25'i aşağı yuvarlanınca) olduğu için eski pod silinemiyor: kilit. |
| ~14:26 | Git'ten çıkış: prod orders-api'ye `rollout: { maxUnavailable: 1 }` ([e91f69f](https://github.com/Rootea/golden-path-platform/commit/e91f69f)). Bir eski pod silindi, kotada yer açıldı. |
| 14:26:45 → 14:38:03 | Kotada yer olmasına rağmen yeni ReplicaSet ~11 dk pod açmadı. Onlarca başarısız denemeden sonra ReplicaSet kontrolcüsünün yeniden deneme gecikmesi uzamış olmalı; bu yorumu doğrulamadım, event'lerin sessizliği bununla tutarlı. |
| 14:38:36 | Rollout tamamlandı. |

**Ders:** kotaya sığma tek durum için değil, geçiş için hesaplanmalı. En kötü durum = max(eski limit, yeni limit) × (max(eski, yeni) replika + surge). Bu değişiklikte (3+1)×500m + (2+1)×250m = 2,75 CPU, kota 2. Bunu merge'den önce yakalayan kontrol pipeline'a eklendi (`ci/check-quota.sh`, aşağıda).

<!-- TODO(gorev3): deney 3 olcumu, deney 4 (HPA), sonuc, 3c, 3d, 3e -->
