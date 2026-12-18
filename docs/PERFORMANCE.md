# Görev 3 — Performans: yük testi, kapasite ve kesintisiz deploy

Yük üretici cluster içinde, `loadtest` namespace'inde bir Job (`perf/run.sh`). Her koşunun ham çıktısı `perf/results/<UTC zaman>-<senaryo>.{json,log}` altında; tablolardaki sayılar bu dosyalardan ve Prometheus'tan.

## Ortam ve ölçüm koşulları

| | |
|---|---|
| Makine | Windows 11 laptop, Docker Desktop (engine 26.1.4, WSL2 kernel 5.15), Docker'a 8 vCPU / 15,5 GiB |
| Cluster | kind, Kubernetes v1.37.0, 1 control-plane + 1 worker |
| Hedef | `http://web-portal.prod.svc.cluster.local:8080/` (prod, Service üzerinden) |
| Yük üretici | k6 v2.4.0, 1 CPU / 1Gi Guaranteed pod; `dropped_iterations=0` her koşuda üreticinin yetiştiğini gösteriyor |
| Güç ve yük | Koşul: şarj takılı, uyku kapalı, makinede başka ağır iş yok. Docker'a 8 mantıksal çekirdeğin hepsi verildi, bu yüzden host'taki her yük ölçüme biniyor: pil altında aynı sayfa 19,2 yerine 32,4 ms CPU tuttu. Koşul dört kez bozuldu: makine uykuya geçti (34 dk); host'ta ağır bir iş başladı (host CPU %76); 17 Aralık akşamı yeniden ölçüm host CPU'su %69 doluyken başladı (iki deneme durduruldu, sonuçlar atıldı); 18 Aralık sabahı takılı kalmış bir sistem servisi bir mantıksal çekirdeği sürekli %100 kullandı ([Sonuç](#gürültülü-host-18-aralık-yeniden-ölçümü)). Bu koşular atıldı ya da tabloda geçersiz diye işaretlendi. Deney 4, 3c ve 3d gece koşuldu (13-14 Aralık, 22:20 UTC sonrası); cluster boştayken host CPU'su %28-38'di (tarayıcı, editör). 18 Aralık'ta host her koşu boyunca 5 sn'de bir örneklendi (Windows performans sayaçları). |

**Neden cluster içinde:** dışarıdan (port-forward ya da ingress) gelen yük Docker'ın host-kind ağ katmanından geçer, o katman kendi gecikmesini ekler ve uygulamadan önce darboğaz olur; içeride yük servis trafiğinin yolundan gider (Service DNS, kube-proxy, NetworkPolicy).

### VM saati yavaş: ölçümlere etkisi

Docker Desktop'ın WSL2 VM'inde saat gerçek zamandan yavaş akıyor. Ölçüm zinciri:

1. Bir HTTP sunucusunun `Date` başlığına göre 61 sn geçerken host'ta 61,28 sn, node'da (`/proc/uptime`) 55,92 sn geçti.
2. 87 saniyelik ikinci bir ölçümde node/host oranı 0,916 çıktı. Bir buçuk saat boyunca tekrarlanan ölçümler 0,913-0,916 arasında kaldı.
3. VM kernel'inde adjtimex `tick=9139` (normali 10000), yani oran 0,914. Saatin hızı bu ayardan geliyor. Bir zaman senkronizasyon servisi saati sürekli yavaşlatıyor, başka bir mekanizma da yaklaşık 30 sn'de bir 2,7 sn ileri atlatıyor. Bu iki mekanizmanın kim olduğunu doğrulamadım.
4. Saat kaynağını `tsc`'den `hyperv_clocksource_tsc_page`'e çevirmek oranı değiştirmedi (0,915). Bu değişiklik geri alındı.

**Etkileri ve aldığım önlemler:**
- **Adım etiketleri:** k6'nın adım etiketi önce duvar saatinden hesaplanıyordu. Saat atladığı için her adımın isteklerinin ~%10'u son adıma yazılıyordu. Etiket artık k6'nın planındaki iterasyon sırasından geliyor (commit `259fb8b`); o tarihten önceki stress koşuları kullanılmadı.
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
- **SLO alarmı (Prometheus):** SLO artık k6 dışında da kural olarak var: `gitops/platform/monitoring/slo/portal-slo.yaml` (PrometheusRule) ve Traefik'i scrape eden `traefik-podmonitor.yaml`; ikisi de `monitoring` Application'ının üçüncü kaynağı olarak Argo CD ile uygulanıyor (`release: monitoring` etiketi Prometheus `ruleSelector`'ı ile eşleşiyor). Hedefler: erişilebilirlik %99 (5xx dışı), gecikme %95 (30 gün penceresi). Kayıt kuralları: `slo:portal_http_availability:ratio_rate{5m,30m,1h,2h,6h,1d}` ve `slo:portal_http_latency_fast:ratio_rate{...}`. Alarmlar (Google SRE workbook, çok pencereli): `PortalAvailabilityBudgetBurnPage`, `PortalAvailabilityBudgetBurnTicket`, `PortalLatencyBudgetBurnPage`, `PortalLatencyBudgetBurnTicket`. Page: 14.4x (1s ve 5dk) ya da 6x (6s ve 30dk); ticket: 3x (1g ve 2s). Alertmanager kapalı kalıyor: alarmlar Prometheus `/alerts` sayfasında görünüyor, bildirim gitmiyor.
  - **SLI = SLO eşiği:** Metrik `traefik_service_*` (`prod-web-portal-*@kubernetes`); orders-api histogram bucket'ı üretmiyor. Traefik'in varsayılan bucket'larında (0,1 / 0,3 / 1,2 / 5 sn) 500 ms sınırı yoktu; `gitops/platform/traefik/values.yaml` 0,5 sn bucket'ını ekliyor ve gecikme SLI'ı `le="0.5"`: "isteklerin %95'i 500 ms altında", k6'daki `p(95)<500` eşiğiyle aynı şey.
  - **Sınırlar:** Portal orders-api düşünce de HTTP 200 döndüğü için erişilebilirlik SLI'ı bu hatayı görmez (k6'daki `order_list_visible` görür). Trafik yoksa oran boş döner ve alarm üretmez. k6 cluster içinden doğrudan servise gidiyor (`BASE_URL`, `perf/scripts/lib.js`), Traefik'i atlıyor; yük testleri bu SLI'da görünmez. Alarmların tetiklendiği denenmedi.
  - **Doğrulama (2026-12-17T21:04Z, Prometheus API):** Traefik hedefi `up=1`; `le="0.5"` bucket'ı var; ingress'ten 40 istekten sonra `slo:portal_http_availability:ratio_rate5m` = 1 ve `slo:portal_http_latency_fast:ratio_rate5m` = 0,975; `portal-slo-sli` (12 kayıt kuralı) ve `portal-slo-alerts` (4 alarm) sağlıklı, alarmlar `inactive`.
  - **SLI'ı okumak:** `slo:portal_http_availability:ratio_rate1h`, `slo:portal_http_latency_fast:ratio_rate1h`. Bütçe yakma hızı: `(1 - slo:portal_http_availability:ratio_rate1h) / 0.01` ve `(1 - slo:portal_http_latency_fast:ratio_rate1h) / 0.05` (1 = bütçe tam 30 günde biter).
- **Yük modeli: istek hızı (open model).** Gerçek kullanıcılar birbirinin cevabını beklemeden gelir. VU tabanlı kapalı modelde sistem yavaşladıkça gönderilen yük de düşer (coordinated omission); gecikme olduğundan iyi görünür ve RPS kontrol edilen girdi olmaktan çıkıp bir sonuç olur. Kapasite sorusu "X istek/sn'de SLO tutuyor mu" olduğu için girdi istek hızı olmalı. Smoke kapalı modelde kalıyor, çünkü doğruluğu ölçüyor, hızı değil.

## 3b. Kapasite

### Deney 0: başlangıç ayarları

İki uygulama da 1 replika, CPU 250m/250m, bellek 256Mi/512Mi. Stress merdiveni: 6-16 istek/sn, adım başına 1 dk ([sonuç](../perf/results/20261213T113113Z-stress.json)).

| Adım (istek/sn) | 6 | 8 | 10 | 11 | 12 | 13 | 14 | 16 |
|---|---|---|---|---|---|---|---|---|
| p95 | 34 ms | 67 ms | 79 ms | 196 ms | 164 ms | 162 ms | **3,28 sn** | 5,83 sn |
| Başarı | %100 | %100 | %100 | %100 | %100 | %100 | **%62,7** | %32,2 |

14'teki uçurumda bütün hatalar `upstream_error`: web-portal orders-api'yi 3 sn bekleyip hata sayfası dönüyor.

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

**Başlangıç kapasitesi: 7 istek/sn.** 7 ile 8 arasındaki eşik keskin. 5 dakikalık ortalamalar:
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

- **CPU tavanda:** 14 istek/sn'den sonra orders-api CPU'su ~0,225 core'da düz kalıyor; 250m limitin VM saatindeki karşılığı bu. Throttled periyot oranı %97-98: neredeyse her 100 ms'lik CFS periyodu kota bitince durduruluyor.
- **JVM:** canlı thread sayısı 12 istek/sn'de 31, 16'da 103 (`jvm_threads_live_threads`). CPU yetmeyince istekler Tomcat'te birikiyor, gecikme 3 sn'lik upstream timeout'u geçiyor. GC payı %0,6'dan %2,3'e çıkıyor; bellek sorun değil (512Mi limitin 178Mi'si kullanılıyor). JVM yalnız 1 CPU görüyor (`system_cpu_count=1`).
- **web-portal darboğaz değil:** limitinin ~%40'ında.
- **İstek başına maliyet:** orders-api ~19 ms CPU, web-portal ~9 ms (5 dakikalık 10 istek/sn koşusu: 0,18 core / 10). Sebep `/api/orders/summary`: her istekte 50 sipariş × 3000 tur SHA-256. Maliyet JVM'in ısınmasına ve pod'un sıkışmasına göre değişiyor: tablonun 1 dakikalık pencereleri 13-14 ms, deney 4'ün saatlerdir yük alan pod'ları 12,8 ms gösteriyor.
- **Teorik tavan:** 0,229 / 0,019 ≈ 12-13 istek/sn. Ölçülen uçurumla örtüşüyor.
- **Sürdürülebilir kapasitenin tavanın çok altında kalma sebebi:** CFS kotası 100 ms'lik periyotlarla işliyor. 250m limitte her periyotta ~23 ms CPU hakkı var, tek bir sayfanın summary hesabı ~19 ms istiyor. Aynı periyoda iki istek denk gelince biri bir sonraki periyodu bekliyor ve birikmeler kuyruk gecikmesini katlıyor. 10 istek/sn'de CPU ortalaması ~0,18 core (%80), ama 15 sn'lik pencerelerde 0,24'e vuran patlamalar var ve throttled oranı %70-87'ye çıkıyor (`perf/results/20261213T115954Z-load.json` dönemi, Prometheus).
- **Aşırı yükte ikinci bir arıza:** liveness probe'u 1 sn'de cevap alamayınca orders-api'yi yeniden başlatıyor. Soğuk JVM yük altında toparlanamıyor ve ölüm sarmalı başlıyor. Event: `Liveness probe failed ... context deadline exceeded`, 12 istek/sn'lik 5 dakikada 3 restart. Bu, kapasite sorununu kesintiye çeviriyor.

### Deneyler

Her deney bir commit; ölçüm Argo CD rollout'u bitince koşuldu. "Sürdürülebilir": 5 dakikalık sabit yükte iki SLO da yeşil, p95 ≤ 455 ms (saat payı), restart yok. Deney 4'ten itibaren ısınma 15 istek/sn × 1-3 dk.

| # | Hipotez | Değişiklik (commit) | Beklenen | Ölçülen (RPS / p95 / başarı) | Yorum |
|---|---|---|---|---|---|
| 0 | — | Başlangıç ayarları | — | **7** / 66 ms / %100 (8'de 469 ms, sınırda) | Darboğaz orders-api CPU'su. Aşırı yükte liveness restart döngüsü var. |
| 1 | Aşırı yükte health endpoint'i 1 sn'lik probe timeout'unu kaçırıyor; liveness pod'u öldürüyor, readiness Service'ten düşürüyor | Probe timeout'ları: readiness/startup 3 sn, liveness 5 sn ve 6 başarısızlık ([249057d](https://github.com/Rootea/golden-path-platform/commit/249057d)) | Kapasite değişmez (CPU sınırlı), aşırı yükte restart 0 | **12** / 150 ms / %100, restart 0 ([sonuç](../perf/results/20261213T130529Z-load.json)); merdivende 16'ya kadar restart 0 | Restart hipotezi tuttu. "Kapasite değişmez" tutmadı: 7'den en az 12'ye çıktı. |
| 1b | Kontrol: kazanç probe'dan mı, taze ve sakin ısınmış JVM'den mi? | Probe'lar eski haline döndü, pod taze ([23c00d6](https://github.com/Rootea/golden-path-platform/commit/23c00d6)) | JVM'den geliyorsa 12 yine geçer | 10 istek/sn'de 4 restart, başarı %31 ([sonuç](../perf/results/20261213T131615Z-load.json)); liveness 6 istek/sn'lik ısınmada bile düştü | Kazanç probe'lardan. Geri alındı ([4a1b9db](https://github.com/Rootea/golden-path-platform/commit/4a1b9db)). |
| 2 | Darboğaz orders-api; CPU'su 2 katına çıkarsa tavanı da 2 katına çıkar ve darboğaz web-portal'a (250m, ~9 ms/sayfa) geçer | orders-api prod CPU 500m ([e6080c6](https://github.com/Rootea/golden-path-platform/commit/e6080c6)) | ~20 istek/sn, darboğaz web-portal | **16** / 397 ms / %100 ([sonuç](../perf/results/20261213T141601Z-load.json)); 18'de p95 1,38 sn ([sonuç](../perf/results/20261213T135842Z-load.json)) | Yarı tuttu. ~24 istek/sn'de ikisi birden doyuyor ([merdiven](../perf/results/20261213T134457Z-stress.json)): orders-api 0,458 core / throttled %98, web-portal 0,23 core / throttled %86. web-portal biraz önce doyuyor (k6 timeout'ları, `network` hatası). Darboğaz paylaşılıyor. |
| 3 | Bütçeyi ölçülen maliyete göre bölüp yatay ölçekleme: ikisi ~50'de birlikte doyar | orders-api 3×300m, web-portal 2×250m ([5e1d709](https://github.com/Rootea/golden-path-platform/commit/5e1d709)) | ~30 istek/sn (pod limitinin %60-70'i) | **< 20**: merdivende 20'de p95 743 ms, 25'te başarı %96, 30 ve üstü çöküş ([merdiven](../perf/results/20261213T144043Z-stress.json)) | Tutmadı. Merdivende küçük JVM'ler sayfa başına daha pahalı göründü: 20 istek/sn'de orders-api 24,5 ms, web-portal 12 ms; deney 2'de 16,5 ve 8,8 ms. 1,4 CPU, 0,75 CPU'luk deney 2'yi geçemedi. Bu açıklama zayıf: web-portal deney 4'te aynı ayarla (2×250m) 5 dakikalık koşularda 7,8 ms tuttu, 1 dakikalık basamak pencereleri ±%30 oynuyor ve deney 3 5 dakikalık koşuyla ölçülmedi. 25 istek/sn × 5 dk koşusu ([sonuç](../perf/results/20261213T154101Z-load.json)) geçersiz: başladığı dakikada host'ta ağır bir iş başladı (host CPU %76). Rollout'u kota kilidine takıldı (aşağıda). |
| 4 | Az ama büyük JVM. Deney 3'te üç küçük pod sayfa başına pahalıydı. 2×400m, orders-api'ye deney 2'nin 1,6 katı CPU veriyor; iki uygulamanın surge pod'u da kotaya sığıyor (1,95 / 2 CPU) | orders-api 2×400m ([4fa0612](https://github.com/Rootea/golden-path-platform/commit/4fa0612)); web-portal deney 3'teki gibi 2×250m | ~26 istek/sn | **34** / 355 ms / %100 ([sonuç](../perf/results/20261213T231959Z-load.json)). 36'da p95 572 ms ([sonuç](../perf/results/20261213T232841Z-load.json)); 40'ta 606 ms, başarı %100, restart 0 ([sonuç](../perf/results/20261213T234546Z-load.json)); [merdiven](../perf/results/20261213T222638Z-stress.json) | Beklentiyi aştı. İstek başına CPU: orders-api 12,8 ms, web-portal 7,8 ms (30-34 istek/sn'lik 5 dk koşuları). 36'da önce orders-api doyuyor, web-portal hemen arkasında (sonuç bölümü). Aşırı yükte çöküş yok: gecikme artıyor, istekler başarılı kalıyor. Ara adım 2×300m ([f660342](https://github.com/Rootea/golden-path-platform/commit/f660342)) ölçülemedi: ölçümler host'taki ağır yükle aynı saate denk geldi. |
| 5 | HPA: düşük yükte 1 pod yeter, spike'ı HPA ~1 dk içinde yakalar | orders-api HPA min 1, max 2, CPU %50 ([6cb7bcd](https://github.com/Rootea/golden-path-platform/commit/6cb7bcd)) | Spike'ın ilk dakikasında birkaç hata | Spike'ta (6 → 30 istek/sn) 3.617 / 7.199 hata, spike fazında başarı %33 ([sonuç](../perf/results/20261214T005829Z-spike.json)); sabit 2 replika, ısınmış pod'larla: 0 hata (3c, kontrol 2) | Tutmadı. Kotada max = sabit replika, HPA kapasite eklemiyor; geri alındı ([4643e19](https://github.com/Rootea/golden-path-platform/commit/4643e19)). Ayrıntı 3c'de. |

Deney 1'in sınırı: [13 istek/sn](../perf/results/20261213T132611Z-load.json) ve [14 istek/sn](../perf/results/20261213T133438Z-load.json) toptan çöktü (başarı %11 ve %10), restart yok. **Deney 1'in sürdürülebilir kapasitesi 12 istek/sn.** Çöküş zarif değil:
- Gelen hız işleme hızını geçince orders-api'deki kuyruk sınırsız büyüyor ve her istek 3 sn'yi aşıyor.
- web-portal vazgeçip hata sayfası dönüyor, orders-api ise terk edilmiş istekleri hesaplamaya devam ediyor; başarılı istek kalmıyor.
- Kod değiştirmeden çözüm: Tomcat'in eşzamanlılık ve kuyruk sınırları (`SERVER_TOMCAT_*` env). Sınırı aşan istek hemen reddedilir, kapasite kadarı başarılı kalır (3c, madde 4).

**Deney 1'in dersi:** 250m'de kapasiteyi CPU'dan önce probe'lar sınırlıyordu. CPU %70-80'e çıkınca health endpoint'i de throttle ediliyor ve 1 sn'lik timeout kaçıyor. readiness pod'u Service'ten düşürüyor (eski pod'da ölçümler sırasında 125 readiness hatası), liveness yeniden başlatıyor. Probe'lar artık "yavaş" ile "ölü"yü ayırıyor; ayar uygulama başına değil, chart varsayılanı olarak değişti.

### Deney 3'ün rollout'u kota kilidine takıldı

Deney 3 commit'i orders-api'yi tek seferde 1×500m'den 3×300m'ye geçirdi. Prod 15 dakika yarım rollout'ta kaldı. Event'lerden zaman çizelgesi:

| UTC | Ne oldu |
|---|---|
| 14:23:03 | Yeni ReplicaSet (300m) pod açamıyor: `exceeded quota: compute, requested: limits.cpu=300m, used: limits.cpu=2, limited: limits.cpu=2`. Eski ReplicaSet yeni replika sayısına, yani 3×500m = 1,5 CPU'ya büyümüş; web-portal 2×250m = 0,5 ile kota dolu. `maxUnavailable` 0 (3 replikanın %25'i aşağı yuvarlanınca) olduğu için eski pod silinemiyor: kilit. |
| ~14:26 | Git'ten çıkış: prod orders-api'ye `rollout: { maxUnavailable: 1 }` ([e91f69f](https://github.com/Rootea/golden-path-platform/commit/e91f69f)). Bir eski pod silindi, kotada yer açıldı. |
| 14:26:45 → 14:38:03 | Kotada yer olmasına rağmen yeni ReplicaSet ~11 dk pod açmadı. Onlarca başarısız denemeden sonra ReplicaSet kontrolcüsünün yeniden deneme gecikmesi uzamış olmalı; bu yorumu doğrulamadım, event'lerin sessizliği bununla tutarlı. |
| 14:38:36 | Rollout tamamlandı. |

**Ders:** kotaya sığma tek durum için değil, geçiş için hesaplanmalı. En kötü durum = max(eski limit, yeni limit) × (max(eski, yeni) replika + surge). Bu değişiklikte (3+1)×500m + (2+1)×250m = 2,75 CPU, kota 2. Bunu merge'den önce yakalayan kontrol pipeline'a eklendi (`ci/check-quota.sh`).

### Sonuç

**Son ayar:** orders-api 2×400m, web-portal 2×250m, ikisinde de memory limiti 512Mi. Replikalar sabit; HPA'nın neden kaldırıldığı 3c'de. Rollout ayarları platformun varsayılanı (3d). Sabit kullanım 1,3 CPU. Rollout'ta iki uygulamanın da surge pod'u açıkken en kötü durum 1,95 CPU, kota 2 (`ci/check-quota.sh prod`).

**Kapasite: 32 istek/sn.** Başlangıçta 7'ydi; aynı kotayla 4,6 kat. `perf/README.md`'deki prosedür (üç yeşil koşu) 18 Aralık'ta son ayarla tamamlandı: [379 ms](../perf/results/20261218T073503Z-load.json), [356 ms](../perf/results/20261218T074453Z-load.json), [329 ms](../perf/results/20261218T075216Z-load.json); üçünde de başarı %100, restart yok. O günkü son ayarın tek farkı orders-api'de memory request = limit ([5d1ef8d](https://github.com/Rootea/golden-path-platform/commit/5d1ef8d)); CPU ayarı ve kod aynı. Önceki yeşiller: son ayarla 14 Aralık'ta [411 ms](../perf/results/20261214T013305Z-load.json), deney 4'te aynı kaynaklarla [335 ms](../perf/results/20261213T231126Z-load.json). Aynı ayar 18 Aralık sabahı üç kez kırmızıydı; sebep host ([aşağıda](#gürültülü-host-18-aralık-yeniden-ölçümü)).

Deney 4'te aynı kaynaklarla 34 geçmişti (355 ms, tek koşu). Son ayarla 34 iki kez koşuldu: [487 ms](../perf/results/20261214T011311Z-load.json) ve [640 ms](../perf/results/20261214T012325Z-load.json). İkisi de saat payının (455 ms) üstünde. Aynı ayarla iki koşu arasında 150 ms fark var: 34, eşiğin tam üstünde.

Sayfa başı CPU da yükseldi: orders-api 12,8 ms'den 13,5-14,0 ms'ye, web-portal 7,8'den 8,1-8,3'e (%4-9). Sebebi ayrıştırılmadı. İki aday var:
- **Yeni JVM'ler:** deney 4'ün pod'ları saatlerdir yük alıyordu, son ayarınkiler 20-60 dakikalıktı. 3c'de pod'un ısınmasının dakikalar sürdüğü görüldü.
- **Keep-alive devri:** her 20 istekte yeni TCP bağlantısı. Kaba tahminle farkın onda birini bile açıklamıyor, ama ölçülmedi.

Kazancın kaynakları:

| Adım | Kapasite | Ne değişti |
|---|---|---|
| Deney 0 | 7 | Başlangıç ayarı |
| Deney 1 | 12 | Probe timeout'ları: CPU değişmedi, sağlıklı pod'u öldürmek bitti |
| Deney 2 | 16 | orders-api CPU'su 2 katına çıktı (500m) |
| Deney 4 | 34 | Bütçe iki uygulamaya ölçülen maliyete göre dağıtıldı: iki uygulama, ikişer pod |
| Son ayar | 32 | Deney 4 + kesintisiz deploy varsayılanları (3d); 34'ü iki koşuda geçemedi |

**Darboğaz şimdi:** Yine orders-api'nin CPU'su, ama web-portal hemen arkasında. 36 istek/sn'de orders-api efektif limitinin %67'sinde (throttled %47), web-portal %63'te (%31). İkisi de CFS'nin kuyruk ürettiği %60-70 bandında. Bütçe dengeli dağılmış: birine CPU eklemek diğerini darboğaz yapar.

**Bütçeyle daha fazlası neden yok:** Sabit 1,3 CPU'nun üstündeki 0,65 CPU, iki surge pod'unun payı. Bu payı sabit replikaya vermek, rollout'ta kapasite düşürmek demek; 3d'de bunun 981 hataya mal olduğu ölçüldü. Kalan 50m'ye pod sığmaz. Bütçe dışı kaldıraçlar:
- **İstek başına maliyet:** orders-api'nin sayfa başına ~13-14 ms CPU'sunun çoğu `/api/orders/summary`'deki SHA-256 döngüsü. Değişmeyen veri için önbellek kapasiteyi katlar. Bu uygulama kodu: geliştirici ekibine öneri, platformun işi değil.
- **CFS periyodu:** kubelet'te `cpuCFSQuotaPeriod` 100 ms yerine 10 ms. Throttle kuyruğu kısalır, node seviyesinde bir ayar (öneri, ölçmedim).

### Gürültülü host: 18 Aralık yeniden ölçümü

Prosedürün eksik iki koşusu için aynı ayar, aynı kod ve aynı image digest'leri yeniden ölçüldü. Sabah üç koşu da kırmızı, aynı gün öğlen üçü de yeşil. Fark host'ta:

| Koşular | Host | Sayfa başı CPU, orders-api / web-portal | orders-api, efektif limitin | Throttled (en kötü pod) | p95 | Hata |
|---|---|---|---|---|---|---|
| Sabah: [1](../perf/results/20261218T060820Z-load.json), [2](../perf/results/20261218T061610Z-load.json), [3](../perf/results/20261218T062402Z-load.json) | Takılı kalmış bir sistem servisi (`STOP_PENDING`) bir mantıksal çekirdeği sürekli %100 kullanıyor, host CPU'sunun %12,4'ü; pod'lar 9 saatlik | 17,5-18,8 / 10,5-11,2 ms | %76-82 | %62-72 | 2,80-4,91 sn | 25-686 |
| [Yeniden başlatmadan sonra](../perf/results/20261218T072344Z-load.json), pod'lar 6 dakikalık | Servis yok | 17,6 / 9,8 ms | %77 | %69 | 1,21 sn | 4 |
| Kapasite 1-3 (yukarıda) | Servis normal (ortalama ≤ %0,7) | 14,7-14,8 / 8,7-8,9 ms | %65 | %35-46 | 329-379 ms | 0 |

Sayfa başı CPU: `container_cpu_usage_seconds_total`, 4 dakikalık pencere, 32 istek/sn'ye bölündü (Prometheus).

- **Mekanizma:** Kod ve kota aynıyken sayfa başı CPU %19-27 arttı ve orders-api pod'unu CFS kuyruğunun başladığı %60-70 bandının epey üstüne itti. 4 çekirdek / 8 thread'lik CPU'da sürekli dolu bir thread, aynı çekirdeği paylaşan thread'i yavaşlatır; bu ayrıca ölçülmedi.
- **Ayrılamayan:** Yeniden başlatma, servisle birlikte başka durumları da sıfırladı (5 gün açık kalma). Etkinin tamamı servise yazılamaz. Sabahki pod'lar 9 saatlikti; JVM ısınması o farkı açıklamıyor.
- **Soğuk JVM ayrıca görünüyor:** Yeniden başlatmadan sonraki ilk koşuda orders-api'nin sayfa başı CPU'su koşu boyunca dakika dakika 17,8 ms'den 15,7 ms'ye indi, bir sonraki koşuda 14,8. İki pod arasında yük de dengesizdi (0,33 ve 0,24 core); 3c'deki "yeni pod dakikalar içinde ısınıyor" bulgusunun ikinci kanıtı.
- **Ders:** 32 istek/sn'de pay ince: orders-api zaten kuyruk bandının içinde (%65). Host gürültüsü bu payı yiyor. Prod'daki karşılığı komşu yük ve CPU modeli farkı: kapasite planına sayı değil yöntem taşınır, kapasite de ortam başına yeniden ölçülür.

### Bellek: orders-api

İki pod, 40 istek/sn'ye kadar yük (Prometheus). Soru `docs/PLATFORM_DESIGN.md` S2'de: JVM'in limit içindeki payı yetiyor mu?

| Metrik | Değer |
|---|---|
| orders-api working set tepesi | 261 MiB / 512 MiB limit |
| Heap kullanımının tepesi | 94 MiB / 371 MiB üst sınır (`jvm_memory_max_bytes`; MaxRAMPercentage=75) |
| Non-heap | ~73 MiB |
| OOMKilled | 0 |

Bu uygulamada %75 güvenli, çünkü canlı veri küçük. Ama heap üst sınırına kadar dolarsa 371 + 73 = 444 MiB eder. Thread stack'leri ve GC yapılarına ~70 MiB kalır, bu da 200 dolu Tomcat thread'iyle sınırdadır. Heap'i gerçekten dolan bir uygulamada oranı %60-65'e indirmek gerekir (öneri; NMT bu turda ölçülmedi).

Working set (261 MiB) memory request'i (256 MiB) aşmış durumda. Node bellek baskısında request'i aşan pod ilk tahliye edilir. Bu yüzden JVM'de memory request limit'e eşitlenmeli; prod'da uygulandı (`gitops/apps/orders-api/platform.yaml`, 512Mi/512Mi). Kota yalnız limit'leri saydığı için bu kotadan yemez, yalnız node'daki planlama payını kullanır.

## 3c. Spike ve otomatik ölçekleme

**Kurulum:** metrics-server Argo CD'den geliyor (`gitops/platform/metrics-server/values.yaml`; `--kubelet-insecure-tls`, ölçüm aralığı 15 sn). HPA chart'ta (`templates/hpa.yaml`): `environments.<env>.autoscaling` verilince chart Deployment'ta `replicas`'ı hiç render etmiyor, böylece Argo CD ile HPA çekişmiyor. `ignoreDifferences` kullanılmadı: HPA'sız uygulamada elle yapılan replika değişikliği drift olarak görünmeye devam ediyor. HPA controller'ı varsayılan ayarlarda: 15 sn senkron, ölçek büyütmede bekleme yok, küçültmede 5 dk.

**Bütçe:** HPA'nın max'ı kotadan geliyor. orders-api 400m'de max 2 replika: 2 pod ve 1 surge pod'u, web-portal'ın 2+1'iyle birlikte 1,95 / 2 CPU (`ci/check-quota.sh`). Kota, HPA'ya sabit 2 replikanın ötesinde kapasite vermiyor. HPA burada yalnız düşük yükte CPU'yu geri veriyor.

**Senaryo:** `perf/run.sh spike BASE_RATE=6 SPIKE_RATE=30`: 2 dk 6 istek/sn, 10 sn'de 30'a çıkış, 3 dk 30 istek/sn, 2 dk 6 istek/sn. 30 istek/sn, iki pod'un kapasitesinin (32-34) ~%90'ı, tek pod'unkinin (16-17) 1,8 katı.

| Koşu | orders-api | Başarısız istek | Spike fazında p95 / başarı | Sonuç |
|---|---|---|---|---|
| Kontrol 1 | Sabit 2 replika, pod'lar 3d rollout'undan ~10 dk sonra | 7 / 7.199 | 2,03 sn / %99,87 | [sonuç](../perf/results/20261214T003844Z-spike.json) |
| Kontrol 2 | Sabit 2 replika, aynı pod'lar bir spike görmüş | **0** / 7.199 | 406 ms / %100 | [sonuç](../perf/results/20261214T004815Z-spike.json) |
| HPA | min 1, max 2, CPU hedefi %50 ([6cb7bcd](https://github.com/Rootea/golden-path-platform/commit/6cb7bcd)) | **3.617** / 7.199 | 6,34 sn / **%33** | [sonuç](../perf/results/20261214T005829Z-spike.json) |

### Ölçekleme sırasında ne oldu

HPA kurulur kurulmaz orders-api'yi 21 sn içinde 1 pod'a indirdi. Yeni HPA'nın geçmişi olmadığı için 5 dakikalık küçültme beklemesi işlemedi. Kalan pod 28 dakikalıktı, sıcaktı.

Zaman çizelgesi: HPA durumu ve pod'lar 5 sn'de bir (`kubectl`), faz sınırları k6'nın Prometheus metriklerinden, hatalar k6 logundan.

| UTC | Ne oldu |
|---|---|
| 01:00:57 | Yük 6'dan 30 istek/sn'ye çıkmaya başlıyor (10 sn) |
| 01:01:10 | 30 istek/sn. Tek pod'un kapasitesi ~17. İlk 10 sn'de 227 hata, sonra saniyede 20-36 |
| 01:01:19 | HPA'nın gördüğü CPU %52. metrics-server 15 sn'lik pencereyle ölçüyor, HPA 15 sn'de bir bakıyor |
| ~01:01:37 | HPA 2 replika istiyor (`SuccessfulRescale`): yükün başlamasından ~40 sn sonra |
| 01:02:13 | Yeni pod hazır: açılış ~35 sn. Hatalar sürüyor |
| 01:02:07-01:03:10 | İki pod'un readiness'ı sırayla düşüp geliyor. Biri düşünce 30 istek/sn'nin tamamı diğerine gidiyor. Eski pod'da liveness timeout'ları da var (restart yok) |
| ~01:03:35 | Hatalar bitiyor: spike başladıktan ~2,5 dk sonra |

**HPA yükü ne kadar sürede yakaladı:** Karar ~40 sn, yeni pod ~75 sn, kullanıcıya etkinin bitmesi ~2,5 dk. Kullanıcılar bu sürede spike isteklerinin üçte ikisinde hata sayfası gördü. 3.529 hata web-portal → orders-api çağrısında (loglananların %98'i 3 sn timeout, gerisi `fetch failed`), 88'i k6 tarafında timeout.

**Neden ikinci pod gelince hemen düzelmedi:**
- Yeni JVM soğuk: 3d'de ölçüldüğü gibi ilk ~45 sn limitine yapışık.
- Aşırı yükte readiness düşüyor ve kapasiteyi tam gerektiği anda azaltıyor.
- orders-api, web-portal'ın 3 sn'de vazgeçtiği istekleri hesaplamaya devam ediyor. Kuyruk, kapasitenin ~%90'ında çalışan iki pod'da yavaş eriyor (deney 1'deki metastable çöküşün aynısı).

**Kontrol 1'in dersi:** Aynı sabit 2 replika, rollout'tan ~10 dakika sonra ilk spike'ta 7 hata ve 2 sn p95 verdi. Bir spike gördükten sonra temiz geçti. Yeni açılmış bir pod saniyeler değil dakikalar içinde ısınıyor. Kampanyadan hemen önce deploy riskli: ya deploy dondurulur ya da yeni pod'lar trafiğe açılmadan ısıtılır.

### Daha iyi olması için

1. **Bu kotada HPA'yı kaldırmak** ([4643e19](https://github.com/Rootea/golden-path-platform/commit/4643e19)). HPA burada kapasite eklemiyor (yukarıda, bütçe), yalnız gecikme ekliyor. Spike'ı karşılayan replika sayısı minimumda durmalı (kontrol 2: 0 hata). HPA, bütçe ekipler arasında paylaşılıyorsa ve tepeler aynı anda gelmiyorsa anlamlı.
2. **Doğru sinyal:** CPU limitte %100'de doyuyor. HPA 1,8 kat aşırı yükle %5'lik aşırı yükü ayırt edemiyor. İstek hızına göre ölçekleme (KEDA + Prometheus, `http_server_requests` hızı) aşırı yükün büyüklüğünü görür ve tek adımda doğru replikaya çıkar (öneri).
3. **Bilinen tepeler için takvim:** Kampanya saati belli. KEDA cron ile spike'tan önce büyümek, ölçmekten ucuz (öneri).
4. **Aşırı yükte zarif davranış:** Tomcat eşzamanlılık sınırı. Tek pod kendi kapasitesi kadarını (~16-17/30, ~%55) başarıyla sunar, gerisini hızlı reddeder; şu an %33. Actuator'ı ayrı bir management portuna almak da probe'ları istek kuyruğundan ayırır (öneri, ölçmedim).
5. **Yeni pod'un hızı:** AppCDS ya da AOT cache ile daha kısa açılış ve ısınma (3d).

## 3d. Yük altında kesintisiz deploy

**Yöntem:** `perf/run.sh rollout CAPACITY=34` kapasitenin %60'ında, 20,4 istek/sn sabit yük uyguluyor (8 dk). O sırada kapasite deney 4'ün 34'üydü; son ayarın 32'sinin %64'ü. Yükün 90. saniyesinde iki uygulamanın prod ortamına aynı commit'le bir ortam değişkeni (`ROLLOUT_ID`) ekleniyor ya da değiştiriliyor. Argo CD Git'i 30 sn'de bir yokluyor; rollout'u commit tetikliyor, `kubectl` değil. Pod'ların hazır olma durumu 5 sn'de bir kaydedildi. k6 başarısız her isteğin sebebini logluyor (`LOG_FAILURES`). Her ölçümden önce pod'lar 15 istek/sn'de ısıtıldı.

| Koşu | Ayar (commit) | Başarısız istek | p95 (tüm koşu) | Sonuç |
|---|---|---|---|---|
| Önce | Kubernetes varsayılanları: maxSurge 25%, maxUnavailable 25%, preStop yok; orders-api'de deney 3'ten kalma `maxUnavailable: 1` ([19f960d](https://github.com/Rootea/golden-path-platform/commit/19f960d)) | **981 / 9.792 (%10)** | 3,03 sn | [sonuç](../perf/results/20261213T235323Z-rollout.json) |
| Düzeltme 1 | Platform varsayılanı maxUnavailable 0 ve 10 sn preStop sleep ([4af3e00](https://github.com/Rootea/golden-path-platform/commit/4af3e00)); ölçüm [e9a97f7](https://github.com/Rootea/golden-path-platform/commit/e9a97f7) | **1 / 9.793** | 536 ms | [sonuç](../perf/results/20261214T000941Z-rollout.json) |
| Düzeltme 2 | JVM'de Tomcat bağlantıyı 20 istekte kapatıyor, minReadySeconds 30 ([aa12c01](https://github.com/Rootea/golden-path-platform/commit/aa12c01)); ölçüm [1076018](https://github.com/Rootea/golden-path-platform/commit/1076018) | **0 / 9.793** | 768 ms | [sonuç](../perf/results/20261214T002818Z-rollout.json) |
| Son ayar, 18 Aralık | Düzeltme 2 + orders-api memory request = limit ([5d1ef8d](https://github.com/Rootea/golden-path-platform/commit/5d1ef8d)); ölçüm [e077067](https://github.com/Rootea/golden-path-platform/commit/e077067) | **0 / 9.793** | 224 ms | [sonuç](../perf/results/20261218T081001Z-rollout.json) |
| Son ayar, 18 Aralık | Aynı; ölçüm [f7e8c10](https://github.com/Rootea/golden-path-platform/commit/f7e8c10) | **0 / 9.793** | 252 ms | [sonuç](../perf/results/20261218T082145Z-rollout.json) |

18 Aralık'ta üç rollout koşusu daha geçersiz sayıldı. Sabahki ikisi ([75 hata](../perf/results/20261218T063152Z-rollout.json), [115 hata](../perf/results/20261218T064300Z-rollout.json)) takılı kalmış servisle koşuldu ([Sonuç](#gürültülü-host-18-aralık-yeniden-ölçümü)). Üçüncüsünde ([222 hata](../perf/results/20261218T075938Z-rollout.json)) hataların hepsi 08:02:18-08:03:07 arasında; host CPU'su tam o pencerede %92-99,8'e çıktı, VM'in payı ise %30-50'ydi. Aynı saniyelerde Windows'un lisans servisi bir migration çalıştırmış (event log); CPU'yu onun kullandığı süreç bazında ölçülmedi. Rollout commit'leri `[skip ci]`: yalnız `ROLLOUT_ID` değişiyor, image build'i gerekmiyor.

### Neden başarısız oluyordu

**Önce koşusunun hata dökümü** (bütün hatalar 23:55:24-23:56:44 arasında, 80 sn):

| Sebep (k6 logu) | Sayı | Kök neden |
|---|---|---|
| web-portal → orders-api 3 sn timeout (`The operation was aborted due to timeout`) | 957 | Kapasite düştü, sonra soğuk JVM'ler trafiğin tamamını aldı |
| k6 → web-portal `request timeout` | 16 | Aynı sebep |
| k6 → web-portal `dial: connection refused` | 6 | preStop yok |
| web-portal → orders-api `fetch failed` | 2 | preStop yok |

Pod zaman çizelgesi (`kubectl get pods`, 5 sn aralık):
1. **23:54:58** commit. Rollout'ta orders-api, `maxUnavailable: 1` ve `maxSurge: 1` ile aynı anda iki yeni pod açıyor ve bir eski pod'u kapatıyor.
2. **23:55:21-23:56:03:** 42 sn boyunca 20 istek/sn'yi tek pod taşıyor. Tek pod'un kapasitesi ~17. Pod doyuyor: liveness ve readiness probe'ları timeout'a düşüyor (event'ler), web-portal'ın 3 sn'lik çağrıları zaman aşımına uğruyor.
3. **23:56:03:** iki yeni pod hazır, son eski pod kapanıyor. Trafiğin tamamı iki soğuk JVM'e geçiyor. Bir yeni pod'un readiness'ı 23:56:25'te düşüp 6 sn sonra geri geliyor.
4. **23:56:44'e kadar** hatalar sürüyor.

**Üç ayrı kök neden:**
1. **Kapasite düşüşü:** `maxUnavailable` > 0 rollout boyunca kapasiteyi bilerek azaltır. Yük, kalan pod'ların kapasitesinden büyükse hata kaçınılmaz. Bu ayar deney 3'te kotaya sığmak için konmuştu; kota planı surge'ü hesaba katmayınca bedelini deploy ödüyor.
2. **Kapanma yarışı:** Pod silinirken endpoint'ten çıkarılması (kube-proxy) ile SIGTERM aynı anda başlıyor. Uygulama kapandığında trafik hâlâ ona gidebiliyor (`connection refused`) ve açık bağlantılar kopuyor (`fetch failed`).
3. **Soğuk JVM:** Yeni orders-api pod'u ilk ~45 sn limitine yapışık çalışıyor: hazır olduktan 6 sn sonra 0,33 core ve throttled %98, 20 sn sonra hâlâ %67, 1 dakikada %16'ya iniyor (Prometheus, düzeltme 1 koşusu). JIT derleyici thread'leri istek thread'leriyle aynı 400m kotayı paylaşıyor.

### Düzeltmeler

**Düzeltme 1** (platform varsayılanı, 300 uygulamanın hepsine):
- `maxUnavailable: 0`. Kapasite hiç düşmüyor; yeni pod hazır olmadan eski pod gitmiyor. Bedeli kotada surge payı (prod'da 1,95 / 2 CPU, `ci/check-quota.sh`).
- `preStop: sleep 10`. Pod önce endpoint'ten çıkıyor, 10 sn sonra SIGTERM alıyor. Spring Boot `server.shutdown: graceful` ile süren isteği bitiriyor. terminationGracePeriod 30 sn bu ikisine yetiyor.

Sonuç: **981 → 1** başarısız istek. Kalan tek hata 00:12:44'te: `fetch failed`, 26 ms'de. Bu bir timeout değil, eski orders-api pod'unun kapanmasından 3-5 sn sonra kopan bir keep-alive bağlantısı. web-portal'ın bağlantı havuzu, sürekli yük altında boşa düşmeyen bir bağlantıyı preStop boyunca eski pod'da kullanmaya devam ediyor. SIGTERM'de Tomcat bağlantıyı kapatırken yolda bir istek varsa kopuyor. p95 de 536 ms'ye çıktı: hata yok, ama soğuk pod'lar yavaş.

**Düzeltme 2** (yalnız `java` tipinin varsayılanı):
- `SERVER_TOMCAT_MAXKEEPALIVEREQUESTS=20`. Tomcat her 20 istekte cevaba `Connection: close` koyuyor. Yük altındaki bir bağlantı preStop'un 10 sn'si içinde temiz şekilde kapanıyor, istemci yeni bağlantıyı yalnız hazır pod'lara açıyor. Doğrulama: web-portal pod'undan aynı bağlantıyla 45 istek, sunucu 20. ve 40. istekte kapattı. Bedeli yük altında saniyede ~1 yeni TCP bağlantısı.
- `minReadySeconds: 30`. Yeni JVM hazır olduktan sonra eski pod'lar 30 sn daha kalıyor. Soğuk pod bu sürede trafiğin yalnız üçte birini alıyor, ısınmadan yarısını almıyor.

Sonuç: **0 başarısız istek** (9.793 / 9.793), restart yok. Hedefe ulaşıldı. 18 Aralık'ta son ayarla iki geçerli koşuda tekrarlandı (tablo).

**Çözülmeyen: rollout sırasında gecikme.** Koşunun tamamında p95 768 ms, yani SLO'nun üstünde. Yeni orders-api pod'u hazır olduktan sonraki ~30 sn, trafiğin yalnız üçte birini alırken bile limitine yapışık çalışıyor: throttled %95-99, 45. saniyede %43, sonra %20 civarı. minReadySeconds'ın gecikmeye faydası görülmedi: 536 ms'den 768 ms'ye. Tek koşu, gürültü payı büyük. Rollout'u pod başına 30 sn uzatıyor, karşılığında soğuk pod'un tam yük almadan ısınmasını garanti ediyor. Ayar duruyor, faydası kanıtlanmadı. 18 Aralık'ın iki geçerli koşusunda tüm koşunun p95'i 224 ve 252 ms, yani SLO içinde; ama p99 713-771 ms ve en yavaş istek 1,8-3,4 sn. Gecikme rollout penceresinde hâlâ sıçrıyor, 8 dakikalık ortalamada görünmüyor.

Gecikme için sıradaki adımlar (ölçmedim):
- **Image'da AppCDS ya da JDK 25 AOT cache:** Açılış maliyetini build'e taşır. Çalışma profili de cache'e girerse ısınma kısalır.
- **Açılışta CPU artırımı:** Pod geçici olarak yüksek limitle başlar, in-place resize ile limiti indirilir. Kotada ayrıca pay gerektirir.
- **Yük dengeleyicide slow start:** Yeni pod'a trafik kademeli verilir (Envoy/Gateway API). kube-proxy bunu yapamıyor.

## 3e. Yorum

### Laptop'taki ölçümler prod hakkında ne söyler, ne söylemez

**Söyler** (mekanizma olduğu için ortamdan bağımsız):
- **Göreli sıralama:** Hangi ayar hangisinden iyi? Probe timeout'u kapasiteyi 7'den 12'ye çıkardı. Aynı CPU'yla 2×400m JVM, 3×300m'yi geçti. Bunlar prod'da da aynı yönde çıkar.
- **Darboğazın yeri ve mekanizması:** CFS throttling, limitin %60-70'inde başlayan kuyruk ve istek başına CPU maliyeti. Bu maliyet kapasite planının girdisi: sıcak pod'larda orders-api 12,8-14 ms, web-portal 7,8-8,3 ms (18 Aralık'ta sakin host'ta 14,7-14,8 ve 8,7-8,9). Prod CPU'su bir katsayıyla çevrilir.
- **Arıza modları:** liveness ölüm sarmalı, terk edilmiş istekleri işlemeye devam eden metastable çöküş, rollout'un kota kilidi, deploy sırasındaki hata kaynakları. Bunlar prod'da da olur, laptop'ta ucuza yakalandı.

**Söylemez:**
- **Mutlak RPS:** Ölçümler tek node'da, host'la paylaşılan 8 vCPU'da yapıldı. VM saati %8,6 yavaş. Host yükü sonucu bozabiliyor: host'ta başlayan ağır bir iş bir koşuyu geçersiz kıldı; 18 Aralık'ta takılı kalmış bir sistem servisi aynı ayarı üç koşuda kırmızıya çevirdi. Prod node'unun CPU'su, turbo davranışı ve komşu yükü farklı. Buradaki "32 istek/sn" prod'da bir sayı değil, bir yöntem.
- **Gerçek trafik:** Tek sayfa, sabit 50 sipariş, cache yok, oturum yok. Gerçek veritabanı, ağ gecikmesi, TLS ve OpenShift router yok; k6 doğrudan ClusterIP'ye gidiyor. Gerçek kullanıcı karışımı başka bir endpoint'i darboğaz yapabilir.
- **Çok node ve zaman:** Node kaybı, pod'ların node'lara dağılımı, node'lar arası ağ yok. Koşular 5 dakika; saatlerce süren bellek sızıntısı ve GC davranışı (soak) ölçülmedi.

### 300 uygulama için yük testi bir platform hizmeti olarak

- **Kontrat:** Ekip `platform.yaml`'da SLO'yu ve beklenen tepe yükü beyan eder (öneri, `docs/PLATFORM_YAML.md`). Başarı tanımı (body kontrolü) da oradadır: bu case'te "sipariş listesi görünüyor". Eşiği ürün ekibi belirler, platform varsayılan ve alt sınır verir.
- **Senaryo platformun:** `perf/` script'leri parametreli bir şablon: açık model, aynı faz etiketleri, aynı threshold'lar. Ekip script yazmaz, yalnız beyan eder.
- **Ne zaman koşar:**
  1. Her dev deploy'undan sonra 1-2 dakikalık performans smoke'u, beyan edilen yükün bir kısmında. Kırmızıysa promotion PR'ı açılmaz.
  2. Prod benzeri izole perf ortamında gece veya haftalık kapasite koşusu: stress, ardından load.
  3. Kampanyadan önce talep üzerine.
- **Sonuçlar:** k6 metrikleri Prometheus'a gider (bu repoda remote write ile). Özet JSON nesne deposuna yazılır ve platform DB'de deploy kaydına (commit, digest, config) bağlanır. Pano Grafana'da.
- **Regresyon:** Aynı senaryo, hız ve ortamda iki metrik bir önceki release ile karşılaştırılır:
  - p95;
  - istek başına CPU (CPU-saniye / istek). Gürültülü ortamda p95'ten çok daha kararlı; bu deneylerde basamaktan basamağa p95 oynarken bu metrik ±%10 içinde kaldı.

  %20'den fazla kötüleşme promotion PR'ına uyarı olarak düşer, SLO ihlali promotion'ı bloklar.
- **Gürültü disiplini:** Yük üretici ve test edilen uygulama izole node'larda koşar. Koşudan önce "ortam temiz mi" kontrolü yapılır (node CPU'su, başka koşu). Karar tek koşuyla değil, 3 koşunun medyanıyla verilir.
- **Kapasiteden boyuta:** Ölçülen istek başına maliyet `size` profillerini ve HPA hedefini besler. "Önceki projeden kopyalandı" değerinin yerine ölçülmüş değer gelir.
