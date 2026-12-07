# actions

Composite GitHub Actions for a GitOps release flow: build and scan an image, get a short-lived
GitHub App token from [Vaultic](https://vaultic.dev) through GitHub OIDC, and promote the image
digests with a pull request in a GitOps repository (Flux, Argo CD or anything that reads
kustomize).

Pin them by commit SHA:

```yaml
- uses: GhaziAlibi/actions/publish-image@<commit sha> # v2.1.0
```

| Action | What it does |
|---|---|
| `publish-image` | Builds an image once, scans it with [Grype](https://github.com/anchore/grype) (critical, fixable findings fail), pushes it to GHCR as `:sha-<commit>` and `:<version>`, returns its digest. Needs `packages: write` |
| `release-bot-token` | Signs in to Vaultic with the job's GitHub OIDC token, reads a GitHub App's client ID and private key, and returns an installation token limited to the repositories given, plus the App bot's git name and email. Needs `id-token: write` and a Vaultic trust rule that matches the calling repository |
| `promote` | Sets an app's image digests in a `kustomization.yaml` of the GitOps repository and opens a pull request. With `merge: 'true'` it waits for the pull request's checks and merges it; otherwise a human merges it |

## Usage

A complete release workflow for an app `shop` (repository `acme/shop`) deployed from the GitOps
repository `acme/gitops`. Every push to `main` builds the image once, deploys it to STAGING (pull
request merged as soon as its checks pass), then opens the PRODUCTION pull request with the same
digest for a human to merge.

`.github/workflows/release.yml` in `acme/shop`:

```yaml
name: release

on:
  push:
    branches: [main]

permissions: {}

concurrency:
  group: release
  cancel-in-progress: false

env:
  IMAGE: ghcr.io/acme/shop-app
  GITOPS: acme/gitops

jobs:
  image:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      packages: write
    outputs:
      digest: ${{ steps.publish.outputs.digest }}
    steps:
      - uses: actions/checkout@<commit sha> # v7.0.1
        with:
          persist-credentials: false
      - id: publish
        uses: GhaziAlibi/actions/publish-image@<commit sha> # v2.1.0
        with:
          image: ${{ env.IMAGE }}
          context: .
          version: build-${{ github.run_number }}
          cache-scope: shop-app
          token: ${{ secrets.GITHUB_TOKEN }}

  staging:
    needs: image
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write # GitHub OIDC token for Vaultic
    steps:
      - id: bot
        uses: GhaziAlibi/actions/release-bot-token@<commit sha> # v2.1.0
        with:
          vaultic-provider: acme-github
          vaultic-workspace: acme
          vaultic-project: release-bot
          repositories: gitops

      - uses: GhaziAlibi/actions/promote@<commit sha> # v2.1.0
        with:
          token: ${{ steps.bot.outputs.token }}
          bot-name: ${{ steps.bot.outputs.name }}
          bot-email: ${{ steps.bot.outputs.email }}
          repository: ${{ env.GITOPS }}
          app: shop
          environment: staging
          merge: 'true' # wait for the pull request's checks, then merge
          image-pattern: '^ghcr\.io/acme/shop-[a-z-]+$'
          images: |
            ${{ env.IMAGE }}=${{ needs.image.outputs.digest }}

  production:
    needs: [image, staging]
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write
    steps:
      - id: bot
        uses: GhaziAlibi/actions/release-bot-token@<commit sha> # v2.1.0
        with:
          vaultic-provider: acme-github
          vaultic-workspace: acme
          vaultic-project: release-bot
          repositories: gitops

      - uses: GhaziAlibi/actions/promote@<commit sha> # v2.1.0
        with:
          token: ${{ steps.bot.outputs.token }}
          bot-name: ${{ steps.bot.outputs.name }}
          bot-email: ${{ steps.bot.outputs.email }}
          repository: ${{ env.GITOPS }}
          app: shop
          environment: production
          merge: 'false' # a human merges it: that merge is the approval
          image-pattern: '^ghcr\.io/acme/shop-[a-z-]+$'
          images: |
            ${{ env.IMAGE }}=${{ needs.image.outputs.digest }}
```

A test step against STAGING (smoke tests, a version check) fits between `staging` and
`production`. Replace each `<commit sha>` with the full commit of the release named in its comment.

### One-time setup

1. **GitOps repository** (`acme/gitops`): one `kustomization.yaml` per app and environment at the
   `path` (default `applications/<app>/<environment>/kustomization.yaml`), with an `images` list.
   `promote` replaces that list, and fails while the file does not exist:

   ```yaml
   resources: [../base]
   images: [{"name": "ghcr.io/acme/shop-app", "digest": "sha256:<first digest>"}]
   ```

   With `merge: 'true'`, the GitOps repository needs at least one check on pull requests (for
   example a workflow that renders and validates the manifests): `promote` waits for the checks
   and fails when none run.
2. **GitHub App** installed on the GitOps repository with repository permissions Contents: read
   and write, Pull requests: read and write, Checks: read. Its client ID and private key go in
   Vaultic as `GH_APP_CLIENT_ID` and `GH_APP_PRIVATE_KEY` (workspace `acme`, project
   `release-bot`, environment `main` in the example).
3. **Vaultic**: a GitHub Actions workload-identity provider (`acme-github`) with a read trust rule
   for the app repository, for example `repository == acme/shop` and `ref == refs/heads/main`.

No repository secrets or variables are needed in `acme/shop`.

## publish-image

| Input | Default | |
|---|---|---|
| `image` | | image name without tag, e.g. `ghcr.io/acme/shop-app` |
| `context` | | build context |
| `file` | `<context>/Dockerfile` | |
| `version` | | tag pushed next to `:sha-<commit>` |
| `build-args` | | one per line |
| `cache-scope` | | GitHub Actions cache scope, one per image |
| `token` | | token that can push to GHCR, e.g. `secrets.GITHUB_TOKEN` |

Output `digest`: the pushed image's `sha256:…` digest.

## release-bot-token

| Input | Default | |
|---|---|---|
| `vaultic-provider` | | workload-identity provider slug |
| `vaultic-workspace`, `vaultic-project` | | where the App's credentials are stored |
| `vaultic-environment` | `main` | |
| `client-id-key`, `private-key-key` | `GH_APP_CLIENT_ID`, `GH_APP_PRIVATE_KEY` | secret names |
| `owner` | the calling repository's owner | owner of `repositories` |
| `repositories` | | repositories the token may use, names without owner |
| `vaultic-cli-version` | `0.1.12` | |

The private key is masked in the job log.

## promote

| Input | Default | |
|---|---|---|
| `repository` | | GitOps repository, `owner/name` |
| `base` | `main` | branch to change |
| `path` | `applications/{app}/{environment}/kustomization.yaml` | `{app}` and `{environment}` are replaced |
| `app`, `environment` | | lowercase letters, digits and dashes |
| `images` | | one `<image>=<sha256:digest>` per line |
| `image-pattern` | | bash regular expression every image name must match |
| `merge` | `false` | `true`: wait for the checks, then squash-merge |

Every input is checked before anything is written: ids, the path (relative, inside the
repository), each image name against `image-pattern`, each digest. A re-run of the same commit
reuses its branch and pull request. When the `kustomization.yaml` does not exist yet (an app's
first release), `promote` fails and prints the digests to put in it.

## Development

`tests/promote.test.sh` runs `promote/promote.sh` against a throwaway repository with a stubbed
`gh` (needs bash, git, jq and [yq](https://github.com/mikefarah/yq)). CI also runs actionlint and
shellcheck.

## License

[MIT](LICENSE)
