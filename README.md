# From `git push` to running

This repository runs websites on Kubernetes. One push to a site builds it, scans it and deploys
it, and Grafana shows it happening. Nobody runs a deploy command.

It runs [Cliniqo](https://github.com/Nameless770/Cliniqo), a clinic management app, and
[CircuitLab](https://github.com/Nameless770/CircuitLab), a simulator for digital circuits. Any
other site needs [one short file](#add-a-site).

```mermaid
flowchart TB
    dev(["git push"]) --> ci

    subgraph github["GitHub"]
        ci["<b>GitHub Actions</b><br/>test, build, scan with Trivy"]
        registry[("Container<br/>registry")]
        deploy[("<b>Each site's deploy branch</b><br/>which version runs")]
        repo[("<b>This repository</b><br/>the sites, and the platform around them")]
        ci -- "pushes the image" --> registry
        ci -- "commits its tag" --> deploy
    end

    subgraph k3s["k3s server, created by Terraform"]
        argo["<b>Argo CD</b><br/>makes it so"]
        subgraph app["each site, on its own"]
            direction LR
            pods["<b>The site</b><br/>1 pod or more"] --> db[("Its database")]
        end
        subgraph mon["monitoring"]
            direction LR
            prom["<b>Prometheus</b><br/>and the alert"] --> grafana["<b>Grafana</b>"]
        end
        argo --> app & mon
        mon -. "is the site up?" .-> app
    end

    deploy & repo -- "read every 30 s" --> argo
    registry -- "image" --> app
```

Git is the only way in. CI cannot reach the cluster: it commits a version number to the `deploy`
branch of the site ([Cliniqo's](https://github.com/Nameless770/Cliniqo/tree/deploy), for example),
and Argo CD, inside the cluster, makes reality match. So the history of that branch is the history
of what ran, and undoing a deployment is `git revert`.

![The dashboard during an outage and its recovery](docs/grafana.png)

## Add a site

Every file in [`sites/`](sites) is a site. This one, `sites/blog.yaml`, is complete:

```yaml
image: traefik/whoami:v1.11.0
port: 80
```

Commit it, push it, and about a minute later the site answers at `http://blog.localhost:8090`, with
a health check, an alert, a place in the dashboard, and walls between it and the other sites.
Databases, workers, passwords and the rest take a few more lines, in the words of Docker Compose.
[How to add a site](sites/README.md) has all of it, and how to deploy one with every push.

Tried with three sites that have little in common: the two lines above, an API with a worker,
PostgreSQL and Redis, and a shop with a React frontend, an API and MongoDB. Each took one file.

## Breaking it on purpose

Measured with Cliniqo on a laptop, and visitors sending 10 requests a second. Where runs differed,
the range is given: Argo CD needs up to a minute to notice a commit.

| I broke | What happened | Visitors saw |
| --- | --- | --- |
| **A pod**, killed without warning | A new one was ready 7 seconds later. | Nothing: 279 of 279 requests answered |
| **A release** that crashes on start | The new pod kept crashing, so the old version was never taken down. `git revert` removed it in 28 to 63 seconds. | Nothing: 1,780 of 1,780 requests answered |
| **The database**, with a wrong setting in a commit | The site went down, and the alert fired a minute and a half later. `git revert` alone brought the site back in 23 to 65 seconds. | An outage of up to two and a half minutes, most of it waiting for the alert |
| **The cluster**, by editing the app and deleting its Service by hand | Argo CD put back what Git says in 4 to 6 seconds. | 4 seconds of errors |

For comparison, a good release takes 35 to 80 seconds from commit to serving everywhere, plus the
download of its image, and no request is lost. The first real one took 7 minutes 40 seconds from
`git push`: five on GitHub for the tests, the build and the scan, and 42 seconds for the download.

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
| CircuitLab | <http://circuitlab.localhost:8090> |
| Another site | `http://NAME.localhost:8090`, where `NAME.yaml` is its file in `sites/` |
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

### Stop it

`docker stop gitops-k3s` pauses everything and `docker start gitops-k3s` brings it back, also
after a reboot. `terraform -chdir=infra destroy` removes it, **databases included**. So does any
change to `infra/`: Terraform then replaces the server, and Argo CD rebuilds it from Git.

### Your own copy

1. Fork both repositories, with all their branches. Put your name in place of `Nameless770` in
   `infra/main.tf` and `apps/argocd-sites/sites.yaml`, in Cliniqo's `ci.yml`, and in
   `kustomization.yaml` on its `deploy` branch.
2. Turn on Actions in your Cliniqo fork, push to its `main`, and wait for CI to finish.

There are no keys or secrets to set up, and the image is as public as the repository it is
built from.

To run other sites without Cliniqo, fork only this repository. Take Cliniqo out of `sources` in
`infra/main.tf` before the first start, and out of `targets` in
`apps/monitoring/kustomization.yaml`. A copy also runs CircuitLab, until you delete
`sites/circuitlab.yaml`.

## What is where

| | |
| --- | --- |
| [`sites/`](sites) | One file for each site, and how to write one |
| [`charts/site/`](charts/site) | What such a file turns into, and [every setting](charts/site/example.yaml) it can have |
| [`release.yml`](.github/workflows/release.yml) | Build, scan, push, and the commit that deploys, for any site to use |
| [`infra/`](infra) | Terraform: the network, the k3s server, the passwords, and Argo CD |
| [`apps/argocd-sites/`](apps/argocd-sites) | Makes an application of every file in `sites/` |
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
  repository, which is why the version lives on a branch of the site and not here. Nothing on
  GitHub can reach the cluster.
- **Sites are listed in Git, not in Terraform.** A change in `infra/` replaces the server and every
  database on it. A new site must not cost the others their data.
- **The scanner is pinned by digest.** In March 2026 the popular Trivy GitHub Action was
  [turned into a credential stealer](https://github.com/aquasecurity/trivy/security/advisories/GHSA-69fq-xp46-6x23)
  by moving its version tags. A digest cannot be moved.
- **Cliniqo cannot change its own database schema.** Migrations run first, as a separate job
  with a separate login. If they fail, the version already running stays.
- **Cliniqo gets as little as possible:** no root, a read-only disk, no Kubernetes credentials,
  and only it and its migrations can reach the database, over verified TLS. The other sites get no
  credentials and cannot reach each other either, but they may run as root and write to their disk,
  because many images do not work without it.
- **Passwords are never in Git.** Terraform generates Cliniqo's. They are readable in
  `infra/terraform.tfstate` on this machine, which Git ignores. Those of the other sites are made
  up inside the cluster, once: the chart offers new ones each time, and Argo CD keeps the first.
- **Metrics carry no web addresses,** because a clinic's can contain patient ids.

## What it does not do

One machine, so if it is off, so are the sites, and only that machine can open them. Its memory
decides how many fit: the server may use 2.75 GB. The platform and Cliniqo need 1.5 GB of that, and
CircuitLab 0.3 GB.
No private repositories or images, because those would take a stored key. No database backups. No
HTTPS in the browser. The alert shows in Grafana and Prometheus but does not message anyone yet.
