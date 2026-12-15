# Görev 2 — Demo kanıtları

Ortam `scripts/up.sh` ile kuruldu (kind, Kubernetes v1.37.0). Saatler UTC ve cluster saatine göre.

## Argo CD: iki uygulama, iki ortam

10 Application'ın hepsi `Synced / Healthy`: root, platform bileşenleri ve ApplicationSet'in ürettiği `orders-api-dev`, `orders-api-prod`, `web-portal-dev`, `web-portal-prod`. `up.sh` bitişindeki çıktı:

```
external-secrets=Synced/Healthy
metrics-server=Synced/Healthy
monitoring=Synced/Healthy
orders-api-dev=Synced/Healthy
orders-api-prod=Synced/Healthy
root=Synced/Healthy
tenancy=Synced/Healthy
traefik=Synced/Healthy
web-portal-dev=Synced/Healthy
web-portal-prod=Synced/Healthy
```

Argo CD arayüzü, 2026-12-15: 10 Application, filtre panelinde Healthy 10, Synced 10.

![Argo CD applications](argocd-applications.png)

Portal, 2026-12-15 (dev'de mavi `DEV`, prod'da kırmızı `PROD` bandı):

![web-portal dev](portal-dev.png)

![web-portal prod](portal-prod.png)

Bu görüntüler alınırken iki ortamda aynı kaynağın farklı build'leri çalışıyordu: prod web-portal'da rollback demosundaki `sha-b097f1b4fbc2`, dev'de sonraki bir CI build'i. `platform.yaml` değişikliği de CI'ı tetikliyor ve her build yeni bir digest üretiyor. Aynı digest'in iki ortamda iki bant gösterdiğinin kanıtı aşağıdaki `kubectl` + `curl` çıktısı.

## Build once, deploy many

Promotion'dan sonra (PR #5 ve #6) dev ve prod'daki pod'lar birebir aynı image digest'ini çalıştırıyor. Bant ise ortama göre değişiyor:

```
$ kubectl -n <ns> get pods -o jsonpath='{..imageID}'
dev/orders-api   ghcr.io/rootea/golden-path-platform/orders-api@sha256:19400ec6568289a9cb2633b8e5618066a1a807b673f9573b546253f1ff8c24ae
prod/orders-api  ghcr.io/rootea/golden-path-platform/orders-api@sha256:19400ec6568289a9cb2633b8e5618066a1a807b673f9573b546253f1ff8c24ae
dev/web-portal   ghcr.io/rootea/golden-path-platform/web-portal@sha256:f48c9e08fa0fc6e3a73feb8a1a5f475589f09cc3953a9b752a9aa4dfbbe7516f
prod/web-portal  ghcr.io/rootea/golden-path-platform/web-portal@sha256:f48c9e08fa0fc6e3a73feb8a1a5f475589f09cc3953a9b752a9aa4dfbbe7516f

$ curl -s http://portal.dev.localtest.me:8080/  | grep -o 'Ortam: <strong>[A-Z]*</strong>'
Ortam: <strong>DEV</strong>
$ curl -s http://portal.prod.localtest.me:8080/ | grep -o 'Ortam: <strong>[A-Z]*</strong>'
Ortam: <strong>PROD</strong>
```

## Promotion ve rollback (Git geçmişi)

| Ne | PR | Değişiklik |
|---|---|---|
| İlk prod çıkışı | [#2](https://github.com/Rootea/golden-path-platform/pull/2), [#3](https://github.com/Rootea/golden-path-platform/pull/3) | `gitops/envs/prod/*.yaml` oluşturuldu, `sha-b097f1b4fbc2` |
| Promotion | [#5](https://github.com/Rootea/golden-path-platform/pull/5), [#6](https://github.com/Rootea/golden-path-platform/pull/6) | iki uygulama `sha-b097f1b4fbc2` → `sha-5e67fb9cf162` (dev'in digest'i) |
| Rollback | [#7](https://github.com/Rootea/golden-path-platform/pull/7) | web-portal `sha-5e67fb9cf162` → `sha-b097f1b4fbc2`. Digest registry'den çözüldü: `sha256:4a33dc61…`, ilk build'in digest'iyle aynı. |

- **Akış:** Actions > promote > Run workflow (`app`, isteğe bağlı `tag`). Workflow prod pointer'ını yazar, render'ı doğrular, branch'i push eder ve PR açar. Merge, prod onayıdır. Argo CD 30 sn polling + jitter ile senkronlar.
- **Rollback'in ayırt edilmesi:** `ci/promote.sh` istenen tag'in commit'i prod'dakinin atasıysa PR başlığını "roll back" yapar.
- **Bot PR'larında check:** promotion PR'ları `GITHUB_TOKEN` ile açılıyor. GitHub bu PR'lardaki `pull_request` run'larını onay bekleyen durumda (`action_required`) oluşturuyor; reviewer "Approve workflows to run" ile doğrulamayı başlatır. Onaysız merge edilen PR'ların bekleyen run'ları sonradan `failure` görünüyor (#2, #3). İçerik zaten promote job'unda doğrulanıyor (`ci/render-and-validate.sh`).

## Prod'da drift ve selfHeal

Prod Application'ları `automated` + `prune` + `selfHeal` (`gitops/argocd/apps.yaml`). Deney: Git'te 1 replika olan prod web-portal elle 3'e çıkarıldı.

```
$ kubectl -n prod scale deploy web-portal --replicas=3

# kubectl -n argocd get events (web-portal-prod)
10:17:50Z  ResourceUpdated     Updated sync status: Synced -> OutOfSync
10:17:50Z  OperationStarted    Initiated automated sync to 'f62aab0...'
10:17:51Z  OperationCompleted  Partial sync operation ... succeeded
10:17:51Z  ResourceUpdated     Updated sync status: OutOfSync -> Synced
# kubectl -n prod get events
10:17:51Z  ScalingReplicaSet   Scaled down replica set web-portal-5496d6ddf9 from 3 to 1
```

**Yorum:**
- Değişiklik yaklaşık 1 saniyede geri alındı. Argo CD izlediği kaynaklardaki değişikliği watch ile anında görüyor; 30 sn'lik polling yalnız Git tarafı için geçerli.
- Açılan iki ek pod başlar başlamaz silindi.
- Elle yapılan değişiklik Argo CD event'lerinde görünüyor. Application geçmişine ise girmiyor; selfHeal aynı revision'a partial sync yapıyor.
- Kubernetes event'leri varsayılan olarak 1 saat saklanıyor. Kalıcı bir drift kaydı için Argo CD notifications ya da bir event exporter'ın merkezi log'a yazması gerekir (bu case'te kapalı, `PLATFORM_DESIGN.md` §2).

**Neden prod'da da selfHeal:** Bugünkü sorunun kaynağı (§1, sorun 1) elle yapılan değişikliklerin birikmesi. Prod'da selfHeal kapalı olsaydı drift yalnızca "OutOfSync" olarak görünür, birisi düzeltene kadar kalırdı.

**Bedeli:** On-call bir olay sırasında `kubectl` ile hızlı düzeltme yapamaz. Acil durum yolu yine Git'ten geçer: bir commit, ya da Application'da `selfHeal`'i kapatan, onu da kayda geçen bir değişiklik.

**Dev ile farkı:** Dev'de de aynı politika var. Dev'de denemek isteyen ekip kendi branch'inde render edip PR açar. Cluster'da elle deney yapmak platformun kabul ettiği bir iş akışı değil.
