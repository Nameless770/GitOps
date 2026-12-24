# From `git push` to running

This repository runs [Cliniqo](https://github.com/Nameless770/Cliniqo), a clinic management
app, on Kubernetes. One push to Cliniqo tests it, scans it, builds it and deploys it, and
Grafana shows it happening. Nobody runs a deploy command.

```mermaid
flowchart LR
    dev(["git push"]) --> ci
    browser(["Your browser"]) --> traefik

    subgraph github["GitHub"]
        ci["<b>GitHub Actions</b><br/>test, build, scan with Trivy"]
        registry[("Container<br/>registry")]
        repo[("<b>This repository</b><br/>what should be running")]
        ci -- "pushes the image" --> registry
        ci -- "commits its tag" --> repo
    end

    subgraph k3s["k3s server, created by Terraform"]
        argo["<b>Argo CD</b>"]
        traefik["Traefik"]
        subgraph app["cliniqo"]
            pods["<b>Cliniqo</b><br/>2 to 4 pods"] --> db[("PostgreSQL")]
        end
        subgraph mon["monitoring"]
            prom["<b>Prometheus</b><br/>and the alert"] --> grafana["<b>Grafana</b>"]
        end
        traefik --> pods
        argo -- "makes it so" --> app
        argo -- "makes it so" --> mon
        prom -. "is the site up?" .-> traefik
    end

    repo -- "read every 30 s" --> argo
    registry -- "image" --> pods
```

Git is the only way in. CI cannot reach the cluster: it commits a version number here, and
Argo CD, inside the cluster, makes reality match. So the history of this repository is the
history of what ran, and undoing a deployment is `git revert`.

![The dashboard during an outage and its recovery](docs/grafana.png)

## Breaking it on purpose

Measured on a laptop, with visitors sending 10 requests a second. Where runs differed, the range
is given: Argo CD needs up to a minute to notice a commit.

| I broke | What happened | Visitors saw |
| --- | --- | --- |
| **A pod**, killed without warning | A new one was ready 7 seconds later. | Nothing: 279 of 279 requests answered |
| **A release** that crashes on start | The new pod kept crashing, so the old version was never taken down. `git revert` removed it in 28 to 63 seconds. | Nothing: 1,780 of 1,780 requests answered |
| **The database**, with a wrong setting in a commit | The site went down, and the alert fired a minute and a half later. `git revert` alone brought the site back in 38 to 44 seconds. | A 2 minute outage, most of it waiting for the alert |
| **The cluster**, by editing the app and deleting its Service by hand | Argo CD put back what Git says in 4 to 6 seconds. | 4 seconds of errors |

For comparison, a good release takes 35 to 80 seconds from commit to serving everywhere, and no
request is lost.

It did not go this well the first time. The drills found four mistakes in this setup, all fixed:

- **A commit that only removed a line was never deployed,** while Argo CD reported that all was
  well. It was comparing in a way that cannot see removals
  ([`apps/monitoring/kustomization.yaml`](apps/monitoring/kustomization.yaml) has the reason).
- **`git revert` did not end the outage.** Argo CD kept waiting for the broken database, then
  refused the fix as already tried. Now a stuck deployment gives up after two minutes and
  retries with the newest commit ([`infra/apps.yaml`](infra/apps.yaml)).
- **Kubernetes kept the broken database pod** even after its settings were fixed. Now it is
  replaced ([`apps/cliniqo/postgres.yaml`](apps/cliniqo/postgres.yaml)).
- **The dashboard showed no failing requests while everything was down,** because it counted the
  answers of a service with no pods left. Now it counts at the front door
  ([`apps/monitoring/traefik.yaml`](apps/monitoring/traefik.yaml)).

To repeat them, open Grafana and:

- **Kill a pod.**

  ```powershell
  kubectl -n cliniqo delete (kubectl -n cliniqo get pods -l app=cliniqo -o name)[0] --grace-period=0 --force
  ```

- **Ship a crash.** In `apps/cliniqo/cliniqo.yaml`, add `command: [node, missing.js]` under
  `image: cliniqo`. Commit and push.
- **Cause an outage.** In `apps/cliniqo/postgres.yaml`, change `/tls/tls.crt` to `/tls/nope.crt`.
  Commit and push.

Undo either commit with `git revert HEAD` and a push.

## Run it

You need Docker with 3 GB of memory to spare, [Terraform](https://developer.hashicorp.com/terraform/install)
and `kubectl`. The commands are for PowerShell.

### Once: connect the two repositories

1. Put this repository on GitHub, public, as `Nameless770/GitOps`.
2. Make a key that lets Cliniqo's CI commit here, and nowhere else. Press Enter twice when it
   asks for a passphrase:

   ```powershell
   ssh-keygen -t ed25519 -f deploy-key
   ```

   - `deploy-key.pub` goes in **this** repository: Settings → Deploy keys → Add, and tick
     _Allow write access_.
   - `deploy-key` goes in **Cliniqo**: Settings → Secrets and variables → Actions → New
     repository secret, named `GITOPS_DEPLOY_KEY`.
   - Then delete both files.
3. Push to Cliniqo's `main` and wait for CI to finish. It writes the first version number into
   [`apps/cliniqo/kustomization.yaml`](apps/cliniqo/kustomization.yaml).
4. Make the image public, since the cluster downloads it without a password: your GitHub
   profile → Packages → cliniqo → Package settings → Change visibility.

### Start it

```powershell
terraform -chdir=infra init
```

```powershell
terraform -chdir=infra apply
```

The first start downloads about 1.2 GB. When it settles, these answer, on this machine only:

| | |
| --- | --- |
| Cliniqo | <http://cliniqo.localhost:8090/login> |
| Grafana | <http://grafana.localhost:8090> |
| Argo CD | <http://argocd.localhost:8090>, user `admin`, password from `terraform -chdir=infra output -raw argocd_password` |
| The alert | <http://prometheus.localhost:8090/alerts> |

To use `kubectl`, and to create the first administrator (its password is shown once):

```powershell
$env:KUBECONFIG = "$PWD\infra\kubeconfig"
```

```powershell
kubectl -n cliniqo exec deploy/cliniqo -- env ALLOW_SEED_DATA=true node scripts/seed-dev.js
```

If the page is blank after the first sign-in, reload it: a known bug in Cliniqo.

### Stop it

`docker stop gitops-k3s` pauses everything and `docker start gitops-k3s` brings it back, also
after a reboot. `terraform -chdir=infra destroy` removes it, **database included**. So does any
change to `infra/`: Terraform then replaces the server, and Argo CD rebuilds it from Git.

## What is where

| | |
| --- | --- |
| [`infra/`](infra) | Terraform: the network, the k3s server, the passwords, and Argo CD |
| [`apps/cliniqo/`](apps/cliniqo) | The app, its database and its migrations |
| [`apps/monitoring/`](apps/monitoring) | Prometheus, Grafana, the dashboard and the alert |
| [Cliniqo's `ci.yml`](https://github.com/Nameless770/Cliniqo/blob/main/.github/workflows/ci.yml) | Test, build, scan, push, and the commit that deploys |

A new folder in `apps/` is a new application: Argo CD finds it and deploys it to a namespace of
the same name.

## Decisions worth knowing

- **No patient data.** This is a laptop, not a host with a signed Business Associate Agreement,
  so Cliniqo runs here in staging mode with invented patients.
- **A leaked CI key cannot touch the cluster.** It can commit to this repository, where the
  commit is visible and can be reverted.
- **The scanner is pinned by digest.** In March 2026 the popular Trivy GitHub Action was
  [turned into a credential stealer](https://github.com/aquasecurity/trivy/security/advisories/GHSA-69fq-xp46-6x23)
  by moving its version tags. A digest cannot be moved.
- **The app cannot change its own database schema.** Migrations run first, as a separate job
  with a separate login. If they fail, the version already running stays.
- **The app gets as little as possible:** no root, a read-only disk, no Kubernetes credentials,
  and only it and its migrations can reach the database, over verified TLS.
- **Passwords are never in Git.** Terraform generates them. They are readable in
  `infra/terraform.tfstate` on this machine, which Git ignores.
- **Metrics carry no web addresses,** because a clinic's can contain patient ids.

## What it does not do

One machine, so if it is off, so is the site. No database backups. No HTTPS in the browser. The
alert shows in Grafana and Prometheus but does not message anyone yet.
