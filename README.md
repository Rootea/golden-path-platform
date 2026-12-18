# Platform engineering case — golden path prototipi

300 uygulamalık bir telekom platformu için "golden path"in küçük ölçekli, çalışan bir prototipi:
- **Terraform:** tek komutla kind cluster'ı ve Argo CD'yi kurar.
- **Argo CD:** bütün platform bileşenlerini ve uygulamaları Git'ten yönetir.
- **Merkezi CI pipeline:** image'ı bir kez build edip tarar, dev'e Git commit'iyle deploy eder.
- **Prod:** aynı digest bir PR ile prod'a çıkar.

Brief: [`docs/CASE.md`](docs/CASE.md).

| Doküman | İçerik |
|---|---|
| [`docs/IMAGES.md`](docs/IMAGES.md) | Görev 1: image boyutu, Trivy, hadolint, rebuild süresi, rastgele UID + salt-okunur çalıştırma, Next.js build-once |
| [`docs/demo/`](docs/demo/README.md) | Görev 2: Synced/Healthy, promotion ve rollback PR'ları, drift ve selfHeal |
| [`docs/PERFORMANCE.md`](docs/PERFORMANCE.md) | Görev 3: test tasarımı, kapasite deneyleri, HPA, yük altında deploy |
| [`docs/PLATFORM_YAML.md`](docs/PLATFORM_YAML.md) | Görev 5a: `platform.yaml` kontratı, Görev 3'ün dosyayı nasıl değiştirdiği, `size: small`'ın anlamı |
| [`docs/PLATFORM_DESIGN.md`](docs/PLATFORM_DESIGN.md) | Görev 5b: 300 uygulama / 40 ekip tasarımı, AI SRE agent, S1/S2 |
| [`docs/AI_KULLANIMI.md`](docs/AI_KULLANIMI.md) | Görev 5c |
| [`perf/README.md`](perf/README.md) | k6 senaryoları ve çalıştırma |

## Sıfırdan kurulum

### Gerekenler

- Docker: uçtan uca 8 CPU / 16 GB'ta denendi. Cluster boşta ~6,4 GB bellek kullanıyor, worker'daki CPU request'leri yük üreticiyle 3,2 core; en az 4 CPU / 10 GB ver (bu boyut denenmedi). **cgroup v2 şart:** Kubernetes 1.35+ kubelet'i cgroup v1'de açılmıyor. `docker info --format '{{.CgroupVersion}}'` 2 demeli.
  - Docker Desktop + WSL2'de değer 1 ise: `%UserProfile%\.wslconfig` dosyasına `[wsl2]` altında `kernelCommandLine = cgroup_no_v1=all` ekle, `wsl --shutdown` çalıştır, Docker'ı yeniden aç. `scripts/up.sh` bunu baştan kontrol ediyor.
- Host'ta 8080 ve 8443 portları boş olmalı (kind node'una eşleniyor, `infra/cluster/variables.tf`).
- x86_64 ya da arm64 (Apple Silicon): uygulama image'ları ve platform image'larının hepsi iki mimaride var ([`docs/IMAGES.md`](docs/IMAGES.md#multi-arch-amd64--arm64)). Kurulum uçtan uca yalnız Windows + WSL2'de (x86_64) denendi.
- Terraform >= 1.17, kubectl, bash (Windows'ta Git Bash).
- Gerekmeyenler: kind CLI (Terraform provider'ı kuruyor), Helm (Terraform'un Helm provider'ı), yerelde k6 (yük cluster içinde koşuyor).

### Adımlar

```bash
git clone https://github.com/Rootea/golden-path-platform.git && cd golden-path-platform
cp infra/bootstrap/terraform.tfvars.example infra/bootstrap/terraform.tfvars
# Repo public, token gerekmez. Private bir fork için: gitops_repo_private = true + gitops_repo_username; up.sh salt-okunur token'ı sorar (ekrana basılmaz, diske yazılmaz).
bash scripts/up.sh
```

`up.sh` sırasıyla şunları yapar:
1. kind cluster'ı kurar (`infra/cluster`).
2. Argo CD'yi ve root app'i kurar (`infra/bootstrap`).
3. Argo CD'deki her uygulama Synced/Healthy olana kadar bekler, sonunda adresleri basar.

Yarıda kalırsa (ör. Terraform registry'ye ağ hatası) aynı komutu yeniden çalıştırmak yeter; her adım tekrar çalıştırılabilir.

Bu laptop'ta ölçülen süre 8-11 dk: public repo'nun temiz klonundan 11 dk (17 Aralık); `down.sh` (20 sn) ardından sıfırdan kurulum 8 dk (18 Aralık; 10/10 Healthy, smoke testi [yeşil](perf/results/20261218T084029Z-smoke.json)).

| Adres | |
|---|---|
| http://argocd.localtest.me:8080 | Argo CD (`admin`, şifre komutunu up.sh basıyor) |
| http://grafana.localtest.me:8080 | Grafana: k6 ve JVM dashboard'ları |
| http://portal.dev.localtest.me:8080, http://portal.prod.localtest.me:8080 | web-portal dev / prod |

`*.localtest.me` herkese açık DNS'te `127.0.0.1`'e çözülüyor, hosts dosyasına dokunmak gerekmiyor. Kubeconfig `~/.kube/kind-case`; `~/.kube/config`'e dokunulmuyor.

### Demo komutları

```bash
export KUBECONFIG=~/.kube/kind-case
bash perf/run.sh smoke                          # prod ayakta ve doğru mu
bash perf/run.sh load RATE=32 DURATION=5m       # son ayarın kapasitesi, SLO threshold'ları
# Prod'a çıkış: Actions > promote > Run workflow (app, isteğe bağlı tag) -> PR -> merge
bash scripts/down.sh                            # her şeyi kaldır
```

### Promotion'ı kendi fork'unuzda denemek

Klonla kurulan cluster bu repoyu izler; promotion PR'ı yazma yetkisi istediği için kendi fork'unuzda denenir:

1. Fork'ta Actions'ı açın; Settings > Actions > General'da "Allow GitHub Actions to create and approve pull requests"ı işaretleyin (promote workflow PR açıyor).
2. `bash scripts/use-fork.sh <owner>/<repo>`: Argo CD kaynaklarını (`gitops/argocd/`) ve tfvars'ı fork'a çevirir. Commit'leyip fork'a push'layın, sonra `bash scripts/up.sh`.
3. Pointer'lar fork'un ilk CI build'ine kadar bu repodaki public image'ları gösterir; fork'un CI'ı kendi `ghcr.io/<owner>/<repo>` image'larını yazar. kind image'ı kimliksiz çeker: paket private oluşursa Package settings'ten public yapın.

## Mimari

```
Geliştirici -> PR -> platform-ci (test, hadolint, Semgrep, build, Trivy, policy smoke test, render+kubeconform)
            -> main: GHCR'a repo:sha-<12hex> push + gitops/envs/dev/<app>.yaml commit (CI cluster'a dokunmaz)
            -> Argo CD (ApplicationSet, git files generator) dev'i senkronlar
promote     -> gitops/envs/prod/<app>.yaml'a aynı digest + PR -> merge = prod onayı -> Argo CD prod'u senkronlar
```

| Katman | Sahibi | Yer |
|---|---|---|
| kind cluster, Argo CD, root app, repo kimliği, secret tohumları | Terraform | `infra/cluster`, `infra/bootstrap` |
| metrics-server, Traefik, External Secrets, kube-prometheus-stack, namespace/quota/NetworkPolicy | Argo CD | `gitops/argocd/platform`, `gitops/platform` |
| Uygulamalar | Argo CD ApplicationSet | `gitops/apps/<app>/platform.yaml` + `gitops/envs/<env>/<app>.yaml` |
| Ortak chart | platform | `gitops/charts/app` |
| Merkezi pipeline | platform | `.github/workflows/platform-ci.yml` + `ci/*.sh` |

## Karar kaydı

| Karar | Neden | Bedeli |
|---|---|---|
| Bootstrap Terraform'da, geri kalan her şey Argo CD'de | Tek `apply` ile tekrarlanabilir kurulum; Git doğruluğun kaynağı kalıyor, Argo CD kendi kurulumunu yönetmiyor | İki araç; sınır yukarıdaki katman tablosunda |
| Tek ortak Helm chart | 300 uygulamada güvenlik politikası, probe'lar ve rollout ayarları tek yerden; geliştirici yalnız `platform.yaml` yazar | Uygulamaya özel ihtiyaçlar chart'a parametre olarak girmeli |
| ApplicationSet + git files generator | Yeni uygulama = yeni pointer dosyası; Argo CD'de elle hiçbir şey yapılmıyor | Bir dosya = bir Application; dosya düzeni kontrat |
| Pointer'da tag + digest | Tag okunsun diye, digest değişmezlik için; prod'a dev'de test edilen digest çıkıyor | Pointer'ı yalnız CI ve promote script'i yazar |
| Prod onayı = promotion PR'ının merge'ü | Onay Git'te kalıyor; rollback aynı yoldan | Onayı branch protection ve CODEOWNERS zorlar; bu repoda yok (aşağıda) |
| `automated` + `prune` + `selfHeal` iki ortamda da | Bugünkü sorun elle yapılan değişiklikler; prod'da drift ~1 sn'de geri alınıyor | On-call `kubectl` ile hızlı düzeltme yapamaz, acil yol da Git |
| External Secrets, Kubernetes provider | Repoda düz metin yok; tohum Terraform'da write-only argümanla, state'e girmiyor | Bu repoda kaynak cluster içi bir Secret (aşağıda) |
| Distroless runtime image | Shell ve paket yöneticisi yok, düşük CVE | `kubectl exec` yok; debug için `kubectl debug` |
| Next.js banner'ı server-side `APP_ENV` | Aynı image her ortamda doğru bandı gösteriyor | Bant artık statik değil (`docs/IMAGES.md`) |
| Trivy yalnız düzeltmesi olan CRITICAL'da kırıyor | Düzeltilemeyen bulguda kırmak gate'i bypass ettirir | HIGH'lar özet ve artifact'ta izleniyor |
| k6 open model, cluster içinde | Coordinated omission yok, host-kind ağı ölçüme karışmıyor | Üretici de laptop CPU'sunu paylaşıyor |

## Pipeline mantığı CI aracına ne kadar bağlı? (Görev 4)

Mantık `ci/*.sh` script'lerinde: `trivy-gate.sh`, `smoke-test.sh`, `render-and-validate.sh`, `deploy-dev.sh`, `promote.sh` ve diğerleri. Workflow dosyaları çoğunlukla script'leri sırayla çağırıyor; YAML'da kalan mantık: tag hesabı (`sha-<12 hex>`, iki satır), image build (`docker/build-push-action`), multi-arch index (`docker buildx imagetools create`) ve job summary'ler. Script'ler araçları checksum doğrulamalı kuruyor (`ci/install-tools.sh`) ve bir runner'dan başka bir şey beklemiyor: bash, docker, git.

**Jenkins'e olduğu gibi taşınanlar:** bütün `ci/*.sh` (gate'ler, tarama, smoke test, render/validate, kota kontrolü, pointer yazma, promotion), gate eşikleri, GitOps akışı. Jenkins Shared Library'de her adım tek satırlık `sh 'bash ci/<script>.sh ...'` olur.

**Yeniden yazılanlar:**
- Reusable workflow çağrısı → Shared Library `vars/platformCi.groovy` (bu repoda [`jenkins/`](jenkins/vars/platformCi.groovy), çalıştırılmadı).
- YAML'daki tag hesabı, `docker/build-push-action` ve index adımı → `sh` içinde aynı `docker buildx` komutları.
- `GITHUB_TOKEN` ile GHCR girişi ve bot commit'i → Jenkins credentials.
- `actions/checkout`, buildx GHA layer cache → Jenkins agent workspace ve registry cache (`--cache-to type=registry`).
- Job summary → Jenkins artifact / HTML raporu.
- Promotion PR'ını açan adım → `gh`/API çağrısı aynı kalır, yalnızca token değişir.

Yeşil run'lar ve bir gate'in kırdığı kırmızı run: [`docs/IMAGES.md`](docs/IMAGES.md).

## Bilerek basitleştirdiklerim

- Uygulama kodu, GitOps tanımları ve chart aynı repoda. Gerçekte uygulama, platform ve GitOps repoları ayrı olur (`docs/PLATFORM_DESIGN.md` §1).
- Tek cluster'da iki namespace (dev, prod). Gerçekte ortam başına cluster ve kendi Argo CD'si.
- External Secrets'in kaynağı cluster içindeki bir Secret. Gerçekte Vault ya da bulut secret manager.
- Chart ve `platform.yaml` değişiklikleri iki ortama da doğrudan `main`'den gider; promotion'dan yalnız image pointer'ı geçer (`gitops/argocd/apps.yaml` ikisini de `main`'den okuyor). Görev 3 deney commit'leri prod'u böyle değiştirdi. Gerçekte chart sürümü ya da config ref'i ortam pointer'ında tutulur.
- Prod onayı zorunlu değil: repo public, `main`'de force-push ve silmeyi engelleyen bir ruleset var, ama PR/review şartı yok; CI dev pointer'ını doğrudan `main`'e yazıyor ve repo tek bakımcılı. Gerçekte `gitops/envs/prod` için zorunlu CODEOWNERS review'u olur, dev pointer commit'i için bypass yetkili bir GitHub App kullanılır. `.github/CODEOWNERS` niyeti gösteriyor.
- `infra/bootstrap/github.tf` `manage_github = true` iken reviewer'lı bir `prod` GitHub environment'ı oluşturabilir, ama hiçbir workflow `environment:` kullanmıyor; yani bu onay kapısı bağlı değil.
- NetworkPolicy yalnız ingress'i kısıtlıyor (brief'in istediği). Egress default-deny ve platform namespace'lerinde default-deny yok.
- `platform` AppProject'i geniş: eklentiler cluster-scope kaynak kuruyor. `apps` projesi yalnız `dev` ve `prod`'a, namespace-scope kaynaklara yazabiliyor; ResourceQuota ve LimitRange'e dokunamıyor (`gitops/argocd/projects.yaml`).
- TLS yok, `*.localtest.me` üzerinden HTTP.
- Promotion PR'ları `GITHUB_TOKEN` ile açılıyor, bu yüzden check'leri elle onaylanmalı ([`docs/demo/`](docs/demo/README.md)). Gerçekte bir GitHub App token'ı kullanılır.
- Laptop'ta Docker Desktop VM saati yavaş akıyor. Ölçümler buna göre yorumlandı (`docs/PERFORMANCE.md`, ortam bölümü).

## Bonuslar

**Yapılanlar:**
- **Ölçüm altyapısı:** Prometheus + Grafana. k6 metrikleri remote write ile Prometheus'a gidiyor; Grafana'da k6 ve JVM dashboard'ları var (`gitops/platform/monitoring/values.yaml`).
- **Bütçe zorlama (pipeline katmanında):** `ci/check-quota.sh` rollout'un en kötü anını prod kotasıyla karşılaştırıyor ve sığmayan PR'ı kırıyor. Admission katmanı (Kyverno) yok.
- **Jenkins Shared Library karşılığı:** [`jenkins/vars/platformCi.groovy`](jenkins/vars/platformCi.groovy) aynı `ci/*.sh` adımlarını aynı sırayla çağırıyor; uygulama tarafı [tek çağrı](jenkins/Jenkinsfile.orders-api). Çalıştırılmadı.

## Yapsaydım nasıl yapardım

- **Performans smoke testi pipeline'da:** dev deploy'undan sonra kısa bir `load` koşusu, threshold'lar gate. Script'ler hazır (`perf/`). Eksik olan, CI runner'ının cluster'a erişmesi: kind laptop'ta, runner GitHub'da.
- **Rollout'ta gecikme:** image'da AppCDS ya da JDK 25 AOT cache; ya da yük dengeleyicide slow start (`docs/PERFORMANCE.md` 3d).
- **Kyverno:** chart'ın güvenlik varsayılanlarını ve bütçeyi admission'da zorlayan politikalar. Aynı politikalar pipeline'da `kyverno apply` ile koşar (`docs/PLATFORM_DESIGN.md` §4).
- **`platformctl`:** `platform.yaml`'dan pointer, caller workflow ve CODEOWNERS satırı üreten küçük bir CLI.
- **Argo Rollouts:** prod'da canary; adımları k6'nın SLO metriklerine bağlı analysis.
- **AI SRE agent prototipi:** salt-okunur kubectl, Prometheus ve Argo CD erişimi; eylemler yalnız promote akışından PR olarak (`docs/PLATFORM_DESIGN.md` §6).

## Harcanan süre

Toplam **~18 saat** etkin çalışma, 8-18 Aralık arasında (brief'in tahmini 10-12 saat). Case'in kendisi ~12 saat; son ~6,5 saat teslim öncesi sağlamlaştırma. Kaynak: çalışma oturumu kayıtları (UTC günleri); 20 dakikadan uzun boşluklar sayılmadı.

| Gün | Süre | İş |
|---|---|---|
| 8 Aralık | 0,8 sa | Brief, plan |
| 12 Aralık | 1,9 sa | Terraform bootstrap, image'lar, ortak chart, merkezi pipeline, ilk promotion |
| 13 Aralık | 6,6 sa | Promotion, rollback ve drift kanıtları; Görev 3 deney 0-4; 3d ilk ölçüm |
| 14 Aralık | 2,0 sa | 3c, 3d düzeltmeleri, sonuç ve dokümanlar |
| 15 Aralık | 0,4 sa | Ekran görüntüleri, son kontrol |
| 17 Aralık | 4,9 sa | Teslim öncesi: GitHub kanıtları (PR #1-#7 ve CI run'ları) son pipeline ile yeniden üretildi, temiz klondan kurulum testi, repo güvenlik ayarları, multi-arch image, fork'ta promotion düzeltmesi, SLO alarmı, smoke ısınması, doküman düzeltmeleri |
| 18 Aralık | 1,5 sa | Teslim öncesi: kapasite ve rollout'un yeniden ölçümü, gürültülü host teşhisi, `down.sh` + `up.sh` ile sıfırdan kurulum testi |

Bu sürenin ~5,5 saati 54 k6 koşusunun kendisi (`perf/results/*.json`, `durationS` toplamı).
