# Görev 5a — Uygulama tanımı: `platform.yaml`

Geliştiricinin yazdığı tek dosya. Bu repodaki gerçek hali (`gitops/apps/orders-api/platform.yaml`):

```yaml
apiVersion: platform.example.com/v1
kind: Application
metadata:
  name: orders-api
  team: payments
spec:
  type: java            # java | nextjs: probe'lar, yazılabilir yollar, runtime ayarları tipten gelir
  size: small           # platformun ölçülmüş profili (aşağıda)
  secrets: [orders-db]  # yalnız ad; değer secret store'da
  allowFrom: [web-portal]
  environments:
    dev:
      replicas: 1
    prod:
      replicas: 2
      resources: { cpu: 400m, memoryRequest: 256Mi, memoryLimit: 512Mi }
```

**Dev'e nasıl gider:** Dosya `gitops/apps/<app>/` altına eklenince uygulamanın pipeline'ı tetiklenir (caller workflow'un `paths` filtresi). Pipeline image'ı build edip tarar ve `gitops/envs/dev/<app>.yaml` pointer'ını yazar. ApplicationSet pointer'ı keşfedip Application'ı oluşturur. Argo CD'de elle bir şey yapılmaz.

**Kontratı ne zorluyor:**
- `values.schema.json`: tipler, sınırlar, bilinmeyen anahtar.
- `ci/render-and-validate.sh`: kontrat dışı üst anahtar. Values merge'ü platformun anahtarlarını ezdirebilirdi.
- `ci/check-quota.sh`: rollout'un en kötü anı kotaya sığıyor mu?

## Görev 3 bu dosyayı nasıl değiştirdi

**`size: small` artık "250m CPU" demek değil.** Aynı 250m'lik Java pod'u başlangıç probe'larıyla 7 istek/sn taşıdı, yalnız probe timeout'ları değişince 12. CPU aynıydı; farkı ayarın yanındaki platform varsayılanları yarattı. 400m'de pod başına 16-17 istek/sn ölçüldü (iki pod 32-34). Yani bir boyut tek başına kapasite söylemez. Kapasite şunların toplamı:
- CPU ve memory;
- probe zamanlaması, rollout stratejisi, runtime ayarları;
- uygulamanın istek başına maliyeti: sıcak pod'larda orders-api 12,8-14 ms, web-portal 7,8-8,3 ms.

İlk ikisi platformun, sonuncusu uygulamanın. Bu yüzden `size` platformun ölçüp garanti ettiği bir paket olmalı: kaynaklar artı onları doğru kullandıran varsayılanlar. Paketin yanında tip başına ölçülmüş bir "pod başına istek/sn" tablosu durur (`docs/PLATFORM_DESIGN.md` §4).

**Geliştiriciden CPU değil ihtiyaç istenmeli.** "Kaç CPU?" sorusunun cevabı bugün "önceki projeden kopyala". Sorulması gereken: beklenen tepe yük ve SLO. Öneri: `performance: { peakRps: 30, p95: 500ms, success: 99% }`. Platform, yük testinde ölçtüğü istek başına maliyetten replika × boyut önerir. `resources` override'ı kaçış kapısı olarak kalır, ama kota ve schema sınırında. Bu repoda prod orders-api'nin 400m'si böyle bir override: deneylerle bulundu, `ci/check-quota.sh` sığdığını her PR'da kontrol ediyor.

**Somut değişiklikler.** Hepsi uygulama başına değil, chart varsayılanı olarak geldi:

| Ders (Görev 3) | Değişiklik |
|---|---|
| 1 sn probe timeout'u yük altında sağlıklı pod'u öldürüyor (deney 1) | Tip varsayılanı: readiness 3 sn, liveness 5 sn × 6 |
| Kota tek durum için değil geçiş için hesaplanmalı (deney 3 kilidi) | `ci/check-quota.sh`: max(eski, yeni) limit × (replika + surge) |
| Varsayılan rollout yük altında %10 hata verdi (3d) | Platform varsayılanı: `maxUnavailable: 0`, 10 sn preStop |
| JVM keep-alive yarışı, soğuk JVM (3d) | `java` tipi: Tomcat 20 istekte bağlantı kapatır, minReadySeconds 30 |
| JVM working set memory request'i aştı | Öneri: JVM'de memory request = limit (`docs/PLATFORM_DESIGN.md` S2) |

Görev 3'teki kazanımların hiçbiri uygulamaya özgü değildi. Hepsi bir tipin ya da bütün platformun tuzağıydı. 40 ekibin bunu ayrı ayrı öğrenmesi yerine bir kez chart'ta çözüldü. `platform.yaml` bu yüzden kısaldı: bu dersler ekibe yazdırılmıyor.

## Kararı kim verir

| Geliştirici | Platform |
|---|---|
| Ad, ekip, tip | Security context, PSA, yazılabilir yollar |
| Ortamlar; kota içinde replika ya da HPA sınırları | Probe zamanlaması |
| Env değişkenleri, secret adları | Rollout stratejisi, preStop, grace süreleri |
| Kim erişebilir (`allowFrom`), dışa açılım (`expose.host`) | `size` profillerinin içeriği, JVM/Node runtime ayarları |
| SLO ve beklenen tepe yük (öneri) | NetworkPolicy, metrik toplama, image kaynağı ve digest |
| Gerekirse `resources` override'ı | Bütçe ve kota; pipeline'daki kontroller |

İlke: geliştirici **ne** istediğini söyler (iş yükü, erişim, hedef). **Nasıl** çalışacağına platform karar verir, çünkü "nasıl"ın her parçası Görev 3'te ölçülerek bulundu ve 300 uygulamada aynı.
