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
        deploy[("<b>Cliniqo's deploy branch</b><br/>which version runs")]
        repo[("<b>This repository</b><br/>the platform around it")]
        ci -- "pushes the image" --> registry
        ci -- "commits its tag" --> deploy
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

    deploy -- "read every 30 s" --> argo
    repo -- "read every 30 s" --> argo
    registry -- "image" --> pods
```

Git is the only way in. CI cannot reach the cluster: it commits a version number to Cliniqo's
[`deploy` branch](https://github.com/Nameless770/Cliniqo/tree/deploy), and Argo CD, inside the
cluster, makes reality match. So the history of that branch is the history of what ran, and
undoing a deployment is `git revert`.

![The dashboard during an outage and its recovery](docs/grafana.png)

## Breaking it on purpose

Measured on a laptop, with visitors sending 10 requests a second. Where runs differed, the range
is given: Argo CD needs up to a minute to notice a commit.

| I broke | What happened | Visitors saw |
| --- | --- | --- |
| **A pod**, killed without warning | A new one was ready 7 seconds later. | Nothing: 279 of 279 requests answered |
| **A release** that crashes on start | The new pod kept crashing, so the old version was never taken down. `git revert` removed it in 28 to 63 seconds. | Nothing: 1,780 of 1,780 requests answered |
| **The database**, with a wrong setting in a commit | The site went down, and the alert fired a minute and a half later. `git revert` alone brought the site back in 23 to 65 seconds. | An outage of up to two and a half minutes, most of it waiting for the alert |
| **The cluster**, by editing the app and deleting its Service by hand | Argo CD put back what Git says in 4 to 6 seconds. | 4 seconds of errors |

For comparison, a good release takes 35 to 80 seconds from commit to serving everywhere, and no
request is lost.

It did not go this well the first time. Five mistakes in this setup came to light, all fixed:

- **A commit that only removed a line was never deployed,** while Argo CD reported that all was
  well. It was comparing in a way that cannot see removals
  ([`apps/monitoring/kustomization.yaml`](apps/monitoring/kustomization.yaml) has the reason).
- **`git revert` did not end the outage.** Argo CD kept waiting for the broken database, then
  refused the fix as already tried. Now the database is an application of its own, and a release
  never waits for it
  ([`postgres.yaml`](https://github.com/Nameless770/Cliniqo/blob/deploy/apps/cliniqo-postgres/postgres.yaml)).
- **Kubernetes kept the broken database pod** even after its settings were fixed. Now it is
  replaced: see `podManagementPolicy` in the same file.
- **On a slow connection, the first start never finished.** The first cure for the waiting was a
  two minute limit in Argo CD. The app's image took longer to download, and Argo CD does not
  retry a deployment that it stopped itself. Now only the migrations have a limit. They fail when
  it runs out, and what fails is retried with the newest commit
  ([`migrate.yaml`](https://github.com/Nameless770/Cliniqo/blob/deploy/apps/cliniqo/migrate.yaml)).
- **The dashboard showed no failing requests while everything was down,** because it counted the
  answers of a service with no pods left. Now it counts at the front door
  ([`apps/monitoring/traefik.yaml`](apps/monitoring/traefik.yaml)).

To repeat the drills, open Grafana, and kill a pod:

```powershell
kubectl -n cliniqo delete (kubectl -n cliniqo get pods -l app=cliniqo -o name)[0] --grace-period=0 --force
```

The other two are commits to the `deploy` branch. Get it once, into a folder of its own:

```powershell
git clone --branch deploy https://github.com/Nameless770/Cliniqo.git deploy
```

- **Ship a crash.** In `deploy/apps/cliniqo/cliniqo.yaml`, add `command: [node, missing.js]`
  under `image: cliniqo`. Commit and push.
- **Cause an outage.** In `deploy/apps/cliniqo-postgres/postgres.yaml`, change `/tls/tls.crt`
  to `/tls/nope.crt`. Commit and push.

Undo either commit with `git revert HEAD` and a push. CI commits to this branch too, so
`git pull` before you start.

## Run it

You need Docker with 3 GB of memory to spare, [Terraform](https://developer.hashicorp.com/terraform/install)
and `kubectl`. Both repositories and the image are public, so there is nothing to sign in to. The
commands are for PowerShell.

```powershell
terraform -chdir=infra init
```

```powershell
terraform -chdir=infra apply
```

The first start downloads about 1.2 GB, so it can take a quarter of an hour. When it settles,
these answer, on this machine only:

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

### Your own copy

1. Fork both repositories, with all their branches. Put your name in place of `Nameless770` in
   `infra/main.tf`, in Cliniqo's `ci.yml`, and in `kustomization.yaml` on its `deploy` branch.
2. Turn on Actions in your Cliniqo fork, push to its `main`, and wait for CI to finish.

There are no keys or secrets to set up, and the image is as public as the repository it is
built from.

## What is where

| | |
| --- | --- |
| [`infra/`](infra) | Terraform: the network, the k3s server, the passwords, and Argo CD |
| [`apps/monitoring/`](apps/monitoring) | Prometheus, Grafana, the dashboard and the alert |
| [Cliniqo's `deploy` branch](https://github.com/Nameless770/Cliniqo/tree/deploy) | The app, its database and its migrations, and the version that runs |
| [Cliniqo's `ci.yml`](https://github.com/Nameless770/Cliniqo/blob/main/.github/workflows/ci.yml) | Test, build, scan, push, and the commit that deploys |

A new folder in `apps/` is a new application. Argo CD finds it and deploys it to the namespace its
name starts with, so `cliniqo-postgres` goes to `cliniqo`.

## Decisions worth knowing

- **No patient data.** This is a laptop, not a host with a signed Business Associate Agreement,
  so Cliniqo runs here in staging mode with invented patients.
- **CI has no key to leak.** It commits with the token GitHub makes for each job, which ends with
  that job, and only the last job gets one that can write. Such a token cannot write to another
  repository, which is why the version lives on a branch of Cliniqo and not here. Nothing on
  GitHub can reach the cluster.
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
