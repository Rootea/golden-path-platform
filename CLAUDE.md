# Platform engineering case - notes for Claude

Candidate deliverable for a platform engineering case. The brief is `README.md` (to be moved to `docs/CASE.md` when our README is written).
The interview runs live on the candidate's local kind cluster: every part must be reproducible and explainable by the candidate.

## Hard rules (from the brief)

- Do not change application code under `apps/` (`FraudScoringService` is a business rule). Only exceptions: the Next.js env banner and `next.config.mjs` `output: "standalone"` (build config)
  (build once, deploy many). Code-level ideas go to the docs as proposals, never into the code.
- The security policy is the chart default and is never relaxed to fix a problem: runAsNonRoot, runAsUser 1000750000 / runAsGroup 0,
  readOnlyRootFilesystem, allowPrivilegeEscalation false, drop ALL, seccomp RuntimeDefault, default-deny ingress per app namespace.
- No plaintext secrets in Git. No `latest`: images pinned by tag (+ digest where possible), charts and providers by version.
- Every experiment is a Git commit applied by Argo CD. No `kubectl edit/apply` on app resources (only the deliberate drift demo).
- CI never talks to the cluster; it only changes Git.
- Prod ResourceQuota is `limits.cpu: 2`, `limits.memory: 4Gi`: rolling-update surge pods and HPA max replicas must fit in it.

## Ownership boundary

- Terraform (`infra/`): kind cluster, Argo CD, root app, repo credentials, secret seeds, optional GitHub environments.
- Argo CD (`gitops/`): every platform component (metrics-server, ESO, ingress, monitoring, quota, policies) and every app.
- One owner per object. Argo CD does not manage its own install.

## Contracts (every part relies on these; change them here first)

- Namespaces: apps `dev`, `prod`; platform `argocd`, `ingress`, `external-secrets`, `monitoring`, `loadtest`; secret seeds `platform-secrets-<env>` (Terraform).
- Images: `ghcr.io/rootea/golden-path-platform/<app>`, tag `sha-<first 12 hex of the commit>`, deployed as `repo:tag@digest`. WORKDIR `/app`, port 8080.
- Writable paths (emptyDir; everything else read-only): java `/tmp` (image sets `CACHE_DIR=/tmp/orders-cache`); nextjs `/tmp`, `/app/.next/cache`.
- Runtime env set by the chart: `APP_ENV=<environment>` for every app (web-portal banner reads it at request time);
  web-portal `ORDERS_API_URL=http://orders-api:8080`; orders-api `ORDERS_DB_PASSWORD` from Secret `orders-db` (ESO, ClusterSecretStore `secrets-<env>`).
- Services: `<app>.<env>.svc.cluster.local:8080`. Health: orders-api `/actuator/health/{liveness,readiness}`, web-portal `/api/health`.
- GitOps layout:
  - `gitops/argocd/` root app syncs it (recursive): AppProjects, platform Applications, the apps ApplicationSet.
  - `gitops/platform/<component>/` values and extra manifests of platform components.
  - `gitops/charts/app/` shared chart; values = `platform.yaml` + image pointer + `--set environment=<env>`.
  - `gitops/apps/<app>/platform.yaml` developer contract (task 5a).
  - `gitops/envs/<env>/<app>.yaml` image pointer `image: {repository, tag, digest}`; dev written by CI, prod by a promotion PR.
    One pointer file = one Argo CD Application `<app>-<env>` (ApplicationSet git files generator).
- Render (CI and local): `helm template <app> gitops/charts/app -n <env> -f gitops/apps/<app>/platform.yaml -f gitops/envs/<env>/<app>.yaml --set environment=<env>`;
  `--set platform.target=openshift` renders a Route instead of an Ingress.

## Terraform conventions

- HashiCorp style guide (`terraform-style-guide` skill): `terraform.tf`, `providers.tf`, `main.tf`, `variables.tf`, `outputs.tf`;
  every variable has `type` + `description`, every output has `description`; `for_each` over `count` except for on/off toggles.
- Secrets never reach state or plan: ephemeral resources, write-only arguments (`data_wo`), `ephemeral = true` variables.
  Ephemeral values cannot drive `count`/`for_each`; use a separate boolean.
- `bootstrap` refuses any kube context that is not `kind-*` (the machine also holds work cluster contexts).
- Commit `.terraform.lock.hcl` with `windows_amd64`, `linux_amd64`, `darwin_arm64` hashes.
- Gates: `terraform fmt -check -recursive`, `terraform validate`, `tflint --recursive`, `trivy config`, `terraform test`.

## Measurement rules (task 3)

- Success = the page shows the order list (body check). HTTP 200 is not success: `page.js` renders upstream errors with 200.
- Open-model executors (arrival rate); thresholds encode the SLO (p95 < 500 ms, success >= 99%), so a miss turns the run red.
- The load generator runs in-cluster (`loadtest` namespace) with its own limits.
- Every experiment goes to `docs/PERFORMANCE.md` (hypothesis, expected number, commit, measured, comment); failed ones stay.

## Known traps (verified in source)

- orders-api exits if `CACHE_DIR` is not writable (`CacheWarmer.java:36-41`); embedded Tomcat also needs a writable `/tmp`.
- `/api/orders/summary` = 50 orders x 3000 SHA-256 rounds per request: CPU bound, throttled at 250m.
- web-portal upstream timeout is 3 s (`page.js:10`) and errors render as a 200 page (`page.js:22-28`).
- `NEXT_PUBLIC_*` is inlined at build time (server bundle too): read a non-public variable at request time.
- EnvBanner colour keys are lowercase (`dev`, `test`, `prod`); `PROD` renders grey.
- Next standalone binds to `$HOSTNAME`: set `HOSTNAME=0.0.0.0`, `PORT=8080`; run `node server.js`, not npm (signals).
- HPA + Argo CD: do not render `spec.replicas` when HPA is on, or selfHeal fights the HPA.
- Windows checkout: `.gitattributes` forces LF; `mvnw` with CRLF breaks inside Linux images.

## Local machine

- `terraform apply/destroy`, kind, `docker build/run` and k6 runs change the machine: only on the user's explicit go.
- Case kubeconfig: `~/.kube/kind-case` (`export KUBECONFIG=...`); `~/.kube/config` is never touched.

## Git

- Remote: github.com/Rootea/golden-path-platform (private for now). Conventional Commits in English, no AI co-author trailer; repo-local identity: Rootea noreply address.
- Code, comments and commit messages in English. Deliverable docs (`README.md`, `docs/*.md`) in Turkish, the brief's language.
- Numbers in docs come from a run, a file or a command; open items are `<!-- TODO(gorev3|demo): ... -->` comments, resolved before delivery.
- Evidence kept on GitHub: PR #1 (red run, keep open, never merge), PR #4 (source-only rebuild timing, closed), PRs #2/#3 (first prod promotion).
- Promotion PRs are opened with `GITHUB_TOKEN`: GitHub does not run normal PR checks for them (their `gitops` runs show 0 jobs). `ci/promote.sh` validates before pushing.
