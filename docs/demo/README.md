# Görev 2 — Demo kanıtları

Ortam `scripts/up.sh` ile kuruldu (kind, Kubernetes v1.37.0). Saatler UTC ve cluster saatine göre.

## Argo CD: iki uygulama, iki ortam

`up.sh` bitişindeki çıktı: root, platform bileşenleri ve ApplicationSet'in ürettiği dört uygulama.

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

Argo CD arayüzü, 2026-12-17:

![Argo CD applications](argocd-applications.png)

Portal, 2026-12-17 (dev'de mavi `DEV`, prod'da kırmızı `PROD` bandı):

![web-portal dev](portal-dev.png)

![web-portal prod](portal-prod.png)

## Build once, deploy many

orders-api dev ve prod'da birebir aynı digest'i çalıştırıyor (promotion, PR #5); bant ise ortama göre değişiyor. web-portal prod'u bilerek farklı: rollback (PR #7) onu ilk build'in digest'ine döndürdü.

```
$ kubectl -n <ns> get pods -l app.kubernetes.io/name=<app> -o jsonpath='{..imageID}'   # 2026-12-17T19:33Z
dev/orders-api   ghcr.io/rootea/golden-path-platform/orders-api@sha256:3cdb76d004264e5e03e92897836356ed3c10a1349cbd065b89ca701a50eee092
prod/orders-api  ghcr.io/rootea/golden-path-platform/orders-api@sha256:3cdb76d004264e5e03e92897836356ed3c10a1349cbd065b89ca701a50eee092
dev/web-portal   ghcr.io/rootea/golden-path-platform/web-portal@sha256:ad68f5da59a0324376789eafa7bc2c9781eadddebc83d18c144b3aa7c840da41
prod/web-portal  ghcr.io/rootea/golden-path-platform/web-portal@sha256:2ce9f51f0596ad770adc7391a4b741aef72877c75f221b10fa071fed720df4d4

$ curl -s http://portal.dev.localtest.me:8080/  | grep -o 'Ortam: <strong>[A-Z]*</strong>'
Ortam: <strong>DEV</strong>
$ curl -s http://portal.prod.localtest.me:8080/ | grep -o 'Ortam: <strong>[A-Z]*</strong>'
Ortam: <strong>PROD</strong>
```

## Promotion ve rollback (Git geçmişi)

| Ne | PR | Değişiklik |
|---|---|---|
| İlk prod çıkışı | [#2](https://github.com/Rootea/golden-path-platform/pull/2), [#3](https://github.com/Rootea/golden-path-platform/pull/3) | iki uygulama prod'a `sha-277ce99a976b` (dev'in digest'i) |
| Promotion | [#5](https://github.com/Rootea/golden-path-platform/pull/5), [#6](https://github.com/Rootea/golden-path-platform/pull/6) | iki uygulama `sha-277ce99a976b` → `sha-e132404c80c8` (dev'in digest'i) |
| Rollback | [#7](https://github.com/Rootea/golden-path-platform/pull/7) | web-portal `sha-e132404c80c8` → `sha-277ce99a976b`. Digest registry'den çözüldü: `sha256:2ce9f51f…`, ilk build'in digest'iyle aynı. |

- **Akış:** Actions > promote > Run workflow (`app`, isteğe bağlı `tag`). Workflow prod pointer'ını yazar, render'ı doğrular, branch'i push eder ve PR açar. Merge, prod onayıdır. Argo CD 30 sn polling + jitter ile senkronlar.
- **Rollback'in ayırt edilmesi:** `ci/promote.sh` istenen tag'in commit'i prod'dakinin atasıysa PR başlığını "roll back" yapar.
- **Bot PR'larında check:** promotion PR'ları `GITHUB_TOKEN` ile açılıyor. GitHub bu PR'lardaki `pull_request` run'larını onay bekleyen durumda (`action_required`) oluşturuyor; reviewer "Approve workflows to run" ile doğrulamayı başlatır. Onaysız merge edilen PR'ların bekleyen run'ları sonradan `failure` görünüyor (#2, #3). İçerik zaten promote job'unda doğrulanıyor (`ci/render-and-validate.sh`).

## OpenShift Route çıktısı

Aynı chart `platform.target=openshift` ile Ingress yerine Route üretir. web-portal prod için (`ci/render-and-validate.sh` ile aynı bayraklar):

```
helm template web-portal gitops/charts/app -n prod --kube-version 1.37.0 \
  -f gitops/apps/web-portal/platform.yaml -f gitops/envs/prod/web-portal.yaml \
  --set environment=prod --set platform.target=openshift
```

Çıktıdaki yalnız Route belgesi:

```yaml
# Source: app/templates/route.yaml
apiVersion: route.openshift.io/v1
kind: Route
metadata:
  name: web-portal
  labels:
    app.kubernetes.io/name: web-portal
    app.kubernetes.io/version: "sha-277ce99a976b"
    app.kubernetes.io/managed-by: Helm
    platform.example.com/team: storefront
    platform.example.com/environment: prod
spec:
  host: portal.prod.localtest.me
  to:
    kind: Service
    name: web-portal
    weight: 100
  port:
    targetPort: http
  tls:
    termination: edge
    insecureEdgeTerminationPolicy: Redirect
  wildcardPolicy: None
```

Ingress varyantından farkı: `networking.k8s.io/v1` Ingress (`ingressClassName: traefik`) yerine `route.openshift.io/v1` Route gelir; TLS router'da edge olarak sonlanır ve HTTP istekleri yönlendirilir (`insecureEdgeTerminationPolicy: Redirect`). Host, hedef Service ve etiketler aynı. Bu çıktı cluster'da uygulanmadı; yalnız render ve şema doğrulaması yapıldı (`ci/validate-manifests.sh`).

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
- Elle yapılan değişiklik Argo CD event'lerinde görünüyor. Application geçmişine ise girmiyor; selfHeal aynı revision'a partial sync yapıyor.
- Kubernetes event'leri varsayılan olarak 1 saat saklanıyor. Kalıcı bir drift kaydı için Argo CD notifications ya da bir event exporter'ın merkezi log'a yazması gerekir (bu case'te kapalı, `PLATFORM_DESIGN.md` §2).

**Neden prod'da da selfHeal:** Bugünkü sorunun kaynağı (CASE.md §1, sorun 1) elle yapılan değişikliklerin birikmesi. Prod'da selfHeal kapalı olsaydı drift yalnızca "OutOfSync" olarak görünür, birisi düzeltene kadar kalırdı.

**Bedeli:** On-call bir olay sırasında `kubectl` ile hızlı düzeltme yapamaz. Acil durum yolu yine Git'ten geçer: bir commit, ya da Application'da `selfHeal`'i kapatan, onu da kayda geçen bir değişiklik.

**Dev'de:** Aynı politika. Denemek isteyen ekip kendi branch'inde render edip PR açar; cluster'da elle deney platformun kabul ettiği bir iş akışı değil.
