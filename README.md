# git-pages Helm chart

Deploys [git-pages](https://codeberg.org/git-pages/git-pages), a static site server for Git forges.
Requires Kubernetes 1.28 or newer. This is not an official chart of the git-pages project.

## Installation

The chart is published as an OCI artifact in the GitHub Container Registry:

```console
helm install pages oci://ghcr.io/kaiehrhardt/charts/git-pages --version 0.3.1 \
  --namespace pages --create-namespace --values my-values.yaml
```

To list all options, or to upgrade an existing release:

```console
helm show values oci://ghcr.io/kaiehrhardt/charts/git-pages --version 0.3.1
helm upgrade pages oci://ghcr.io/kaiehrhardt/charts/git-pages --version 0.3.1 \
  --namespace pages --values my-values.yaml
```

From a clone of this repository, use `.` in place of the `oci://` URL and omit `--version`. Download the
dependencies first:

```console
helm repo add rustfs https://charts.rustfs.com
helm dependency build
```

All options are documented in [values.yaml](values.yaml). Everything under `config` is rendered to
git-pages' `config.toml` with the same keys as in the
[upstream example](https://codeberg.org/git-pages/git-pages/src/branch/main/conf/config.example.toml).

## Wildcard domain behind an Ingress

Sites are published at `https://<user>.pages.example.org/<project>/`. TLS is up to the Ingress and
needs a wildcard certificate (with ACME: a DNS-01 challenge).

```yaml
config:
  wildcard:
    - domain: pages.example.org
      clone-url: https://git.example.org/<user>/<project>.git
      index-repo: pages
      index-repo-branch: main
      authorization: forgejo
ingress:
  enabled: true
  className: nginx
  annotations:
    # At least [limits].max-site-size, for uploads of archives.
    nginx.ingress.kubernetes.io/proxy-body-size: 128m
  hosts: ["*.pages.example.org"]
  tls:
    - secretName: pages-wildcard-tls
      hosts: ["*.pages.example.org"]
```

For the Gateway API, use `httpRoute` instead, as shown below.

### Gateway API with Cilium

The chart can create the Gateway along with the HTTPRoute. This example uses
[Cilium](https://docs.cilium.io/en/stable/network/servicemesh/gateway-api/gateway-api/), which needs
the CRDs of the Gateway API, and `kubeProxyReplacement=true` and `gatewayAPI.enabled=true` in its Helm
values. The Gateway gets its address from a LoadBalancer service, so your cloud provider or
[Cilium's LB IPAM](https://docs.cilium.io/en/stable/network/lb-ipam/) has to assign one.

```yaml
# In addition to config.wildcard, as above.
gateway:
  enabled: true
  className: cilium
  listeners:
    - name: https
      protocol: HTTPS
      port: 443
      hostname: "*.pages.example.org"
      tls:
        certificateRefs:
          - name: pages-wildcard-tls
httpRoute:
  enabled: true
  hostnames: ["*.pages.example.org"]
```

The wildcard certificate must exist as the Secret `pages-wildcard-tls` in the namespace of the release.

To use an existing Gateway, omit `gateway` and set `httpRoute.parentRefs`. If the Gateway is in another
namespace, its listener must allow routes from the namespace of the release (`allowedRoutes`):

```yaml
httpRoute:
  enabled: true
  parentRefs:
    - name: my-gateway
      namespace: gateway-system
      sectionName: https
  hostnames: ["*.pages.example.org"]
```

## Custom domains with automatic certificates

With `caddy.enabled`, the Caddy included in the git-pages image runs as a sidecar and obtains a
certificate for each published domain on the first request. Ports 80 and 443 must be reachable from
the internet, so this needs its own load balancer.

```yaml
caddy:
  enabled: true
  email: admin@example.org
service:
  type: LoadBalancer
  externalTrafficPolicy: Local
```

Certificates are kept next to the site data, on the volume or in the bucket.

## S3 storage and multiple replicas

```yaml
replicaCount: 2
storage:
  type: s3
  s3:
    endpoint: s3.eu-central-1.amazonaws.com
    region: eu-central-1
    bucket: my-pages
    existingSecret: pages-s3   # keys: access-key-id, secret-access-key
```

Each replica caches site metadata. After publishing, the other replicas can serve the previous
version, or a 404 for a new site, until `config.storage.s3.site-cache.max-age` (60s) has passed.

### Bundled RustFS

Without an existing object store, the chart can install [RustFS](https://rustfs.com) and connect
git-pages to it. Endpoint, bucket and credentials are configured automatically:

```yaml
replicaCount: 2
rustfs:
  enabled: true
  storageclass:
    dataStorageSize: 50Gi
```

Everything under `rustfs` is passed to the
[RustFS chart](https://github.com/rustfs/rustfs/tree/main/helm/rustfs).

- RustFS runs as a single pod by default, so the storage is not redundant.
- A job (a Helm hook) generates the credentials in the Secret `git-pages-rustfs`, unless it already
  exists. It never changes an existing Secret, so this also works with Argo CD and Flux.
- To manage the credentials yourself (External Secrets, SOPS, ...), create the Secret with the keys
  `RUSTFS_ACCESS_KEY` and `RUSTFS_SECRET_KEY`, and set `storage.rustfs.generateSecret: false`.
- The Secret and the volume of RustFS are kept on `helm uninstall`.
- git-pages waits in an init container until RustFS is ready.
- The first upgrade after the installation restarts RustFS once, because its chart only then sees the
  generated credentials.
- Sites are not migrated when switching from `storage.type: fs`.

## Notes

- Published sites survive `helm uninstall`: the PersistentVolumeClaim is kept and must be deleted
  manually.
- With filesystem storage and one replica, updates cause a few seconds of downtime.
- If you use `limits.allow-expiration` or `max-preview-lifetime`, enable
  `maintenance.expireSites`; expired sites are not removed otherwise.
- git-pages derives its heap limit from the memory limit, so consider setting `resources`.
- Never set `PAGES_INSECURE` outside of tests: it lets anyone publish.
- `ci/` contains example values used to test the chart.

## Development and releases

The [workflow](.github/workflows/chart.yaml) runs the unit tests, lints the chart, validates the
manifests for all values in `ci/`, and installs it in a kind cluster for every pull request and every
push to `main`.

The unit tests in `tests/` use [helm-unittest](https://github.com/helm-unittest/helm-unittest), with one
suite for the default values, one for each file in `ci/`, and one for the validation of the values. With
the plugin installed, and the dependencies downloaded as shown above, run them with:

```console
helm unittest --strict .
```

Commit messages and pull request titles must follow
[Conventional Commits](https://www.conventionalcommits.org/). This is checked for every pull request,
because [semantic-release](https://semantic-release.org) derives the next version from the commits on
`main`:

| Commit                                         | Release               |
| ---------------------------------------------- | --------------------- |
| `fix: ...`, `perf: ...`                        | Patch (0.1.0 → 0.1.1) |
| `feat: ...`                                    | Minor (0.1.0 → 0.2.0) |
| `feat!: ...`, or a `BREAKING CHANGE:` footer   | Major (0.1.0 → 1.0.0) |
| `docs: ...`, `ci: ...`, `chore: ...` and so on | None                  |

Once the tests on `main` have passed, the [release job](.releaserc.json) updates the version in
`Chart.yaml` and in the commands above, commits that to `main`, creates the tag and a GitHub release, and
pushes the chart to `oci://ghcr.io/kaiehrhardt/charts/git-pages`. Do not change `version` or push tags
manually. For a new git-pages release, update `appVersion` in a `fix` or `feat` commit.

[Renovate](https://docs.renovatebot.com) opens pull requests for new versions of git-pages, the RustFS
chart, the kubectl image, and everything used in the workflows, as configured in
[renovate.json](renovate.json). Updates of the chart itself are `fix` or `feat` commits and thus lead to a
release, updates of the workflows are `ci` commits. This needs the
[Renovate GitHub App](https://github.com/apps/renovate) to be installed for the repository.

No secrets need to be configured. The release job pushes to `main` with the `GITHUB_TOKEN`, so a branch
protection rule that requires pull requests would block it.

After the very first release, the package is private. To allow installing it without logging in, set
its visibility to public in the package settings on GitHub.

## License

This chart is licensed under the [MIT License](LICENSE). git-pages itself is licensed under 0BSD.
