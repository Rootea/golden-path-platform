# Görev 1 — Container image'lar

Bütün sayılar CI'dan geliyor (GitHub-hosted `ubuntu-24.04` runner, buildx + GHA layer cache); run linkleri tablonun altında.

## Özet

| | orders-api | web-portal |
|---|---|---|
| Runtime base | `gcr.io/distroless/java21-debian13:nonroot` (digest pinli) | `gcr.io/distroless/nodejs24-debian13:nonroot` (digest pinli) |
| Boyut (docker / registry'de sıkıştırılmış) | 207 MB / 83 MB | 198 MB / 74 MB |
| Trivy HIGH / CRITICAL | 9 / 0 | 0 / 0 |
| Mimari | linux/amd64 + linux/arm64, tek index digest | linux/amd64 + linux/arm64, tek index digest |
| hadolint | 0 bulgu (ignore yok, varsayılan kurallar) | 0 bulgu (ignore yok, varsayılan kurallar) |
| Build, cache boş (ilk build) | 83 sn | 102 sn |
| Build, değişiklik yok (bütün katmanlar cache'ten) | 18 sn | 11 sn |
| **Build, yalnız kaynak kod değişti** | **55 sn** | **44 sn** |

- Süreler build adımının kendisi; cache export dahil, Trivy ve smoke test hariç. Tek mimarili pipeline'da (amd64) ölçüldü; multi-arch'ta arm64 job'ı aynı anda kendi runner'ında koşuyor (aşağıda).
- "Yalnız kaynak kod değişti" ölçümü için PR [#4](https://github.com/Rootea/golden-path-platform/pull/4) açıldı ve merge edilmeden kapatıldı. PR her uygulamada tek bir kaynak dosyaya yorum satırı ekliyor; Dockerfile ve bağımlılık dosyaları aynı kaldı.
- Run'lar:
  - İlk build: [orders-api](https://github.com/Rootea/golden-path-platform/actions/runs/50126975479/attempts/2), [web-portal](https://github.com/Rootea/golden-path-platform/actions/runs/50126975400/attempts/2). 1. deneme GHCR paket izni yüzünden push adımında kırıldı; izin düzeltildi, cache silindi, 2. deneme soğuk koştu (0 `CACHED` adım).
  - Değişiklik yok, boyut ve Trivy: [orders-api](https://github.com/Rootea/golden-path-platform/actions/runs/50130358037), [web-portal](https://github.com/Rootea/golden-path-platform/actions/runs/50130358065). Tetikleyen commit yalnız workflow dosyalarını değiştiriyor (`e132404`).
  - Yalnız kaynak: [orders-api](https://github.com/Rootea/golden-path-platform/actions/runs/50130250849), [web-portal](https://github.com/Rootea/golden-path-platform/actions/runs/50130250642).

### orders-api'deki 9 HIGH

Dokuzu da base image'daki Debian paketlerinden geliyor ve hiçbirinin düzeltilmiş sürümü yok: `libexpat1` 2.9.0-1~deb13u1 (5 CVE) ve `libuuid1` 2.41.5-0+deb13u1 (4 CVE). Uygulama jar'larında (Spring Boot, Tomcat) HIGH ya da CRITICAL bulgu yok. Kaynak: Trivy artifact'ı `trivy-orders-api`, `trivy.json`.

## Trivy gate kararı

Pipeline yalnızca **düzeltmesi olan CRITICAL** bulguda kırılıyor (`ci/trivy-gate.sh`).

- Düzeltmesi olmayan bulguda kırmak, ekibin elinde olmayan bir şey yüzünden bütün deploy'ları durdurur. Bu da bir süre sonra herkesin gate'i bypass etmeyi istemesine yol açar.
- HIGH sayıları her run'ın özetinde ve artifact'ında görünür kalıyor. Takibi base image digest güncellemeleriyle yapılır (300 uygulama için Renovate/Dependabot).
- Kırmızı run kanıtı Trivy değil, runtime politika testi: PR [#1](https://github.com/Rootea/golden-path-platform/pull/1). Bu PR `CACHE_DIR`'ı image'dan çıkarıyor ve [run](https://github.com/Rootea/golden-path-platform/actions/runs/50127139707) `Cannot write cache to /app/./cache ... Read-only file system` hatasıyla kırılıyor. Image push edilmiyor.

## Rastgele UID + salt-okunur çalıştırma

CI'daki `ci/smoke-test.sh`'ın yaptığının aynısı:

```bash
# orders-api
docker run --rm -p 8080:8080 --read-only --user 1000750000:0 --cap-drop ALL --security-opt no-new-privileges \
  --tmpfs /tmp:rw,exec,size=256m -e APP_ENV=dev \
  ghcr.io/rootea/golden-path-platform/orders-api:sha-5d1ef8d5a7eb
curl -s localhost:8080/actuator/health/readiness

# web-portal (orders-api olmadan da açılır: /api/health 200 döner, ana sayfa "orders-api'ye ulaşılamadı" yazar)
docker run --rm -p 8081:8080 --read-only --user 1000750000:0 --cap-drop ALL --security-opt no-new-privileges \
  --tmpfs /tmp:rw,exec,size=256m --tmpfs /app/.next/cache:rw,exec,size=256m -e APP_ENV=prod \
  ghcr.io/rootea/golden-path-platform/web-portal:sha-1554c944f55b
curl -s localhost:8081/api/health
```

- `exec` bilerek verildi: Kubernetes emptyDir `exec`'e izin verir, docker'ın `--tmpfs` varsayılanı ise `noexec`. Tomcat ve Node `/tmp`'den bir şey çalıştırırsa test, cluster'dakiyle aynı davranışı görmeli.
- `orders-db` secret'ı olmadan da açılıyor. `ORDERS_DB_PASSWORD` cluster'da ESO'dan geliyor (`gitops/charts/app/templates/externalsecret.yaml`).

### Yazılabilir dizinler

| Uygulama | Dizin | Neden |
|---|---|---|
| orders-api | `/tmp` | Image `CACHE_DIR=/tmp/orders-cache` veriyor. `CacheWarmer` açılışta buraya yazamazsa uygulama kapanıyor (`CacheWarmer.java:36-41`); varsayılan `./cache` (`application.yaml:22`) `/app` altında ve salt-okunur. Embedded Tomcat da `/tmp`'ye yazıyor. |
| web-portal | `/tmp` | Node ve Next geçici dosyaları. |
| web-portal | `/app/.next/cache` | Next image/fetch cache'i. Build sırasında `0775` ve grup 0 ile oluşturuluyor, cluster'da üstüne emptyDir bağlanıyor. |

Cluster'da bu dizinler chart'taki `types.<type>.writablePaths` listesinden emptyDir olarak bağlanıyor (`gitops/charts/app/values.yaml`). Geri kalan her şey salt-okunur.

### Rastgele UID neden çalışıyor

- Image'da `USER 65532:0` var, ama `runAsUser: 1000750000` ile bu UID image'da hiç bulunmuyor. OpenShift'te de durum aynı.
- Uygulama dosyaları root sahipli ve herkes tarafından okunabilir. Çalışma anında image içinde yazılacak tek bir dosya yok; yazma yalnızca emptyDir'lere gidiyor.
- Grup 0 OpenShift'in geleneği. Yazılabilir olması gereken tek image dizini (`/app/.next/cache`) grup 0'a yazma izniyle geliyor.
- Her build'deki smoke test (`--user 1000750000:0`) `passwd`'de kaydı olmayan UID ile açıldığını kanıtlıyor.

## Base image seçimi

**Distroless (Debian 13):**
- Runtime image'da shell, paket yöneticisi ve build aracı yok. Görev "build araçları olmasın" diyor; distroless bunu image'ın kendisiyle garanti ediyor, Dockerfile disiplinine bırakmıyor. Saldırı yüzeyi de CVE sayısı da düşük.
- Build stage'leri de Debian (`eclipse-temurin ... noble`, `node ... trixie-slim`), yani glibc tabanlı. Native modül ya da JNI uyumsuzluğu çıkmıyor.
- `nonroot` varyantı zaten root olmayan bir kullanıcıyla geliyor.

**Neden Alpine değil:** musl libc. JVM ve Node'un native eklentilerinde zaman zaman sürpriz çıkıyor; kazanç ise birkaç MB.

**Neden UBI değil:** OpenShift'te Red Hat desteği isteniyorsa doğru seçim `ubi9/openjdk-21-runtime` ve `ubi9/nodejs-24-minimal` olur. Kurumda zorunluysa chart ve pipeline değişmeden yalnız `FROM` satırı değişir. Bu case'te daha küçük ve daha az bulgu içeren image'ı seçtim.

**Bedeli:** Image'da shell olmadığı için `kubectl exec ... sh` çalışmıyor. Debug için `kubectl debug --profile=general` ile ephemeral container kullanılıyor.

**Pinleme:** Bütün base image'lar `tag@sha256` ile pinli. Tag okunsun diye duruyor; çekilen içerik digest'ten geliyor.

## Multi-arch (amd64 + arm64)

Apple Silicon'daki kind arm64 node açar; tek mimarili image orada çekilemez. CI her mimariyi kendi native runner'ında (`ubuntu-24.04`, `ubuntu-24.04-arm`) build edip Trivy kapısından ve runtime politika smoke test'inden geçiriyor, `<tag>-<arch>` olarak push'luyor. Sonra iki image tek index'te birleşiyor (`docker buildx imagetools create`). Pointer index digest'ini pinliyor; her node, kendi mimarisinde taranıp test edilmiş image'ı çekiyor. QEMU emülasyonu yok: build, Trivy ve smoke test image'ın çalışacağı mimaride koşuyor.

| | orders-api amd64 | orders-api arm64 | web-portal amd64 | web-portal arm64 |
|---|---|---|---|---|
| Boyut (docker / registry'de sıkıştırılmış) | 207 MB / 83 MB | 217 MB / 83 MB | 198 MB / 74 MB | 205 MB / 75 MB |
| Trivy HIGH / CRITICAL | 9 / 0 | 9 / 0 | 0 / 0 | 0 / 0 |
| Index digest (pointer'da) | `sha256:14928431…` | | `sha256:a3df2874…` | |

- Run'lar: [orders-api `sha-5d1ef8d5a7eb`](https://github.com/Rootea/golden-path-platform/actions/runs/50150397422), [web-portal `sha-1554c944f55b`](https://github.com/Rootea/golden-path-platform/actions/runs/50150095999). Her run'ın özetinde index ve mimari digest'leri tablo olarak var.
- Cache kapsamı mimari başına (`<app>-<arch>`); iki job birbirinin cache'ini ezmiyor.
- Platform image'larının hepsinde (Argo CD, Traefik, Prometheus, ESO, kind node, k6) arm64 var; cluster'da çalışan 21 image `docker buildx imagetools inspect` ile kontrol edildi (2026-12-17). Mac'te uçtan uca kurulum denenmedi.

## Katman cache'i

- **orders-api:** önce `pom.xml` ve `mvnw` kopyalanıyor, `dependency:go-offline` kendi katmanında çalışıyor, kaynak (`src/main`) ondan sonra kopyalanıyor. Runtime'da Spring Boot `jarmode=tools extract --layers` çıktısı üç ayrı `COPY` katmanı: dependencies, snapshot-dependencies, application. Kod değişince registry'ye yalnız uygulama katmanı gidiyor, bağımlılık katmanı aynı kalıyor.
- **web-portal:** önce `package.json` ve `package-lock.json`, sonra `npm ci --ignore-scripts`, kaynak en son kopyalanıyor. Runtime'a yalnız Next'in `standalone` çıktısı (`server.js` ve izlenen `node_modules` alt kümesi) ile `.next/static` giriyor.
- `.dockerignore` iki uygulamada da yerel build çıktılarını (`target/`, `.next/`, `node_modules/`), testleri ve `.env*` dosyalarını context'ten çıkarıyor. Next `.env` dosyalarını standalone çıktısına, dolayısıyla image'a kopyaladığı için `.env*` kuralı web-portal'da güvenlik meselesi. Testler CI'da ayrı bir job'da koşuyor (`build and unit test`).
- **Neden cache mount yetmiyor:** GHA cache backend'i `RUN --mount=type=cache` içeriğini dışa aktarmıyor. Bağımlılıkların katmanın içinde kalması bu yüzden şart.

## Next.js: build once, deploy many

**Problem:** Ortam bandı `NEXT_PUBLIC_ENV_NAME`'den okuyordu. Next `NEXT_PUBLIC_*` değerini build sırasında hem client hem server bundle'ına gömüyor. Sonuç: dev için build edilen image prod'da da `DEV` yazar, ya da her ortam için ayrı build gerekir. Görev ikisini de istemiyor.

**Çözüm** (`apps/web-portal/app/EnvBanner.js`, görevin izin verdiği tek kod değişikliği):
- Bant client component olmaktan çıkıp server component oldu.
- Değeri her istekte, `NEXT_PUBLIC_` öneki olmayan `APP_ENV`'den okuyor. Chart bu değeri ortam adıyla dolduruyor (`environment: prod` ise `APP_ENV=prod`).
- `await connection()` component'i dinamik yapıyor. Bu olmadan Next bazı sayfaları (örneğin 404) build sırasında prerender ediyor ve o sayfalarda build anındaki değer kalıyor.
- Ayrıca `next.config.mjs`'ye `output: 'standalone'` eklendi. Bu bir build ayarı: runtime image'ın `npm` ve tam `node_modules` olmadan çalışabilmesi için gerekiyor.

**Trade-off'lar:**
- Bant artık statik HTML değil, her istekte server'da render ediliyor. Ana sayfa zaten her istekte orders-api'yi çağırdığı için ek maliyet ihmal edilebilir.
- Değer client JS'te yok. İleride client tarafında ortam bilgisi gerekirse server component'ten prop olarak geçilir ya da bir `/api/config` endpoint'i eklenir. `window.__ENV` gibi bir inline script enjeksiyonu yerine bunu tercih ederim: CSP ile çakışmıyor, cache'lenen HTML'e ortam bilgisi girmiyor.
- Platform kuralı: `NEXT_PUBLIC_*` yalnızca gerçekten build-time sabiti olan değerler için kullanılır. Ortama göre değişen her değer server-side, çalışma anında okunur.
- Doğrulama: aynı digest dev'de `DEV`, prod'da `PROD` gösteriyor ([`docs/demo/`](demo/README.md#build-once-deploy-many), `kubectl` + `curl` çıktısı).
