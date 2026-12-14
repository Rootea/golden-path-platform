# AI kullanımı

## Araçlar ve görevler

İşin büyük kısmında Claude Code (CLI, Opus) kullandım. Bağımsız parçaları paralel alt-agent'lara verdim, her çıktıyı kaynağa karşı kendim kontrol ettim:

- **Doğrudan:** Terraform (`infra/`), Dockerfile'lar, ortak Helm chart, ApplicationSet, CI workflow'ları, k6 script'leri.
- **Taslak:** dokümanların ilk halleri.
- **Kaynak doğrulama:** AI'ın söylediğini sürüm notları ve kaynak koduyla karşılaştırma. Örnekler: Argo CD v3.6.4'ün gömdüğü Helm sürümü, k6 v2.4.0'da değişen output ve summary API'leri.
- **Ölçümlerde:** k6 koşularını, Prometheus sorgularını ve sonuçların yorumunu birlikte yürüttük. Her sayının kaynağı `perf/results/` ya da bir Prometheus sorgusu.

Kural: AI'ın ürettiği hiçbir iddia "kaynağı ya da ölçümü gösterilmeden" dokümana girmedi.

## AI'ın yanlış ya da eksik olduğu yerler

**1. k6 merdiven testi istekleri yanlış adıma yazıyordu.**
- **Ne oldu:** AI'ın yazdığı `stress.js` adım etiketini `Date.now() - scenario.startTime` ile hesaplıyordu. İlk koşuda 8 istek/sn'lik 60 saniyelik adım 670 istek raporladı. Bu fiziksel olarak imkânsız: en fazla ~480 olabilir.
- **Nasıl fark ettim:** toplam istek sayısı beklenenle birebir tutuyordu, demek ki yük doğruydu, dağılım yanlıştı.
- **Ne yaptım:**
  - Aynı testi yerelde koştum; sayılar kusursuzdu.
  - Cluster içinde her iterasyonun zamanını loglayan bir deneme Job'u koştum. Gecikme düzgün artmıyor, tam 2,73 sn'lik basamaklarla sıçrıyordu.
  - Sebep Docker Desktop VM'inin duvar saatinin atlaması. Kernel'de adjtimex `tick=9139` olduğu için VM saati de %8,6 yavaş akıyor (`PERFORMANCE.md`, ortam bölümü).
  - Etiketi k6'nın kendi planındaki iterasyon sırasından hesaplayacak şekilde düzelttim (`259fb8b`), o tarihten önceki stress sonuçlarını attım.

**2. Kapasite tahmini soğuk JVM'den yapılmıştı.**
- **Ne oldu:** İlk smoke testinde ortalama 191 ms görünce AI (ve ben) kapasiteyi ~4-5 istek/sn diye tahmin ettik. Merdivende sistem 13 istek/sn'ye kadar yeşil kaldı.
- **Sebep:** smoke, promotion'dan hemen sonra JIT'i ısınmamış bir JVM'e denk gelmişti. Isınınca sayfa başına CPU ~19 ms'ye iniyor.
- **Ders:** her ölçümden önce ısınma koşusu yapılıyor ve atılıyor.

**3. Ortak chart'ın probe varsayılanları aşırı yükü kesintiye çeviriyordu.**
- **Ne oldu:** Chart probe'larda `timeoutSeconds` vermiyordu, yani Kubernetes varsayılanı 1 sn geçerliydi. Liveness 3 başarısızlıkta pod'u öldürüyordu.
- **Etki:** CPU doyduğunda health endpoint'i 1 sn'de cevap veremedi ve kubelet orders-api'yi yeniden başlattı. Soğuk JVM yük altında hiç toparlanamadı. 12 istek/sn'lik 5 dakikalık koşuda 3 restart oldu, başarı %41,6'ya düştü.
- **Nasıl fark ettim:** başarısızlık oranı CPU doygunluğunun açıklayabileceğinden çok yüksekti; pod event'lerinde `Liveness probe failed ... context deadline exceeded` vardı.
- **Düzeltme:** `PERFORMANCE.md` deney 1.

**4. Bileşenler arası kontrat kayması.**
- **Ne oldu:** k6 alt-agent'ı Prometheus remote write adresini chart'ın varsayılan release adıyla yazmıştı (`kube-prometheus-stack-prometheus`). Bizim release adı `monitoring`, servis de `monitoring-kube-prometheus-prometheus`.
- **Nasıl fark ettim:** ilk koşuda servisleri listeleyince. Düzeltme `4c38340`.
- **Önlem:** bundan sonra ortak isimler `CLAUDE.md`'deki kontrat bölümünden alındı.

**5. Drift'i gizleyecek bir ApplicationSet ayarı.**
- **Ne oldu:** İlk ApplicationSet taslağı bütün uygulamalarda `/spec/replicas` için `ignoreDifferences` koyuyordu, HPA ile çakışmasın diye. Bu, prod'da elle yapılan replika değişikliğini de görünmez yapardı; Görev 2'nin drift demosu tam bunu soruyor.
- **Düzeltme:** ayarı kaldırdım. Chart HPA açıkken `spec.replicas`'ı hiç render etmiyor.

**6. Kurulum makinedeki kullanıcı ayarlarına bağlıydı.**
- **Ne oldu:** Terraform'un Helm provider'ı makinedeki kişisel Helm repo listesini okuyordu. Eski bir repo kaydı ilk `apply`'ı kırdı.
- **Düzeltme:** provider'a kendi repo listesi ve önbelleği verildi (`ef93916`).
- **Aynı tür:** Kubernetes 1.37'nin cgroup v1 makinede açılmaması. `up.sh` artık bunu baştan kontrol ediyor.

## Ölçümden sonra vazgeçtiğim öneri

**1 dakikalık merdiven testinden kapasite okumak.** AI'ın ilk ölçüm planı kapasiteyi merdiven testinden okumaktı: SLO'nun yeşil kaldığı son adım. Başlangıç ayarlarında bu 13 istek/sn çıktı. Aynı ayarlarda 5 dakikalık sabit yükler başka bir tablo gösterdi:
- 10 istek/sn bile p95 1,5 sn ile kırmızı;
- 12 istek/sn liveness restart'larıyla çöküyor.

Merdivenin bir dakikası, CFS throttling birikmelerini ve probe kaynaklı restart'ları göstermeye yetmiyor. Kapasite artık şöyle belirleniyor: merdiven aralığı daraltıyor, sonuç 5 dakikalık sabit yükle teyit ediliyor.

**Bütçeyi küçük pod'lara yaymak (deney 3).** AI'ın önerisi orders-api'yi ölçülen maliyete göre 3×300m'ye yaymaktı. Beklenti ~30 istek/sn'ydi, ölçülen 20'nin altında kaldı. Az ama büyük pod'a döndüm: 2×400m, 34 istek/sn taşıdı (deney 4).

AI'ın başarısızlık için ilk açıklaması "küçük JVM sayfa başına pahalı" idi. Bu açıklama 1 dakikalık merdiven pencerelerinden geliyordu. web-portal aynı ayarla sonradan 5 dakikalık koşuda çok daha ucuz çıktı. Açıklamayı dokümanda silmedim, "zayıf" diye işaretledim.
