# Sites

Every `.yaml` or `.yml` file in this folder is a website that runs on this platform. The name of
the file is the name of the site: `blog.yaml` runs at `http://blog.localhost:8090`.

## Add one

A site needs a Linux container image that anyone can download, and the port it listens on. This is
a complete file, and it works:

```yaml
image: traefik/whoami:v1.11.0
port: 80
```

Commit and push it. The site answers about a minute later, plus the time to download its image. It
gets a health check, an alert, a place in the dashboard, and walls: other sites cannot reach its
database.

Most sites need more: environment variables, passwords, a database, a worker, files that stay.
[`example.yaml`](../charts/site/example.yaml) explains every setting. The words are those of Docker
Compose, so a site with a `docker-compose.yml` is mostly copying.

To change a site, change its file. To remove it, delete the file. Its data and passwords stay, for
when the file comes back; `kubectl delete namespace blog` removes those too.

## Deploy with every push

So far the version is in the file here. To have every push to the site's own repository build it,
scan it and deploy it, add this there as `.github/workflows/deploy.yml`:

```yaml
name: Deploy
on:
  push:
    branches: [main]
jobs:
  deploy:
    uses: Nameless770/GitOps/.github/workflows/release.yml@main
    permissions: { contents: write, packages: write }
```

Then name that repository in the site's file here, and leave the version off the image:

```yaml
repo: https://github.com/you/blog.git
image: ghcr.io/you/blog
port: 3000
```

The repository has to be public and have a `Dockerfile`. If it has several, list their folders:
`with: { folders: client server }` under `uses` makes `ghcr.io/you/blog-client` and
`ghcr.io/you/blog-server`. If it has tests, let this job wait for them with `needs`.

The scan stops a release with a serious hole that has a fix. Most of those come with the base image.
The last stage of [Cliniqo's `Dockerfile`](https://github.com/Nameless770/Cliniqo/blob/main/Dockerfile)
shows the cure: update the system packages, and delete npm, which is part of the `node` image but
rarely needed to run a site. The others are in the site's own packages. A hole that you accept for
now goes into a file called `.trivyignore`, by its number: `CVE-2026-12345`.

The version that runs is in `version.yaml` on the `deploy` branch, which the first release makes.
Until then Argo CD shows an error for the site. `git revert` on that branch undoes a release.

## Keys that must be real

The platform makes up a value for every name under `secrets`. That is right for a password, but not
for a key that somebody else gave you, such as Stripe's. List it all the same, and once the site is
there, put the real one in. `STRIPE_SECRET_KEY` is kept under the name `stripe-secret-key`:

```powershell
kubectl -n blog create secret generic stripe-secret-key --from-literal=value=THE_KEY --dry-run=client -o yaml | kubectl apply -f -
```

```powershell
kubectl -n blog rollout restart deployment
```

It never reaches Git, so a new server needs it again.

## When something is wrong

A mistake in a file never touches what already runs. GitHub sends an e-mail about it. Argo CD shows
the reason, but for a site that was fine before, only after three or four minutes.

If the file is right but the site does not answer, look at what it says itself:

```powershell
kubectl -n blog logs deployment/blog --all-containers
```

## A site that needs more than this

It can bring its own Kubernetes files: a folder in [`apps/`](../apps) is deployed as it is, to the
namespace its name starts with. Cliniqo has its own as well, on
[its `deploy` branch](https://github.com/Nameless770/Cliniqo/tree/deploy).
