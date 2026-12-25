# git-pages Helm chart

Deploys [git-pages](https://codeberg.org/git-pages/git-pages), a static site server for Git forges.
Requires Kubernetes 1.28 or newer. This is not an official chart of the git-pages project.

```console
helm install pages . --namespace pages --create-namespace --values my-values.yaml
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

For the Gateway API, use `httpRoute` instead.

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

## Notes

- Published sites survive `helm uninstall`: the PersistentVolumeClaim is kept and must be deleted
  manually.
- With filesystem storage and one replica, updates cause a few seconds of downtime.
- If you use `limits.allow-expiration` or `max-preview-lifetime`, enable
  `maintenance.expireSites`; expired sites are not removed otherwise.
- git-pages derives its heap limit from the memory limit, so consider setting `resources`.
- Never set `PAGES_INSECURE` outside of tests: it lets anyone publish.
- `ci/` contains example values used to test the chart.

## License

This chart is licensed under the [MIT License](LICENSE). git-pages itself is licensed under 0BSD.
