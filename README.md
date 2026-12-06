# actions

Composite GitHub Actions for a GitOps release flow: build and scan an image, get a short-lived
GitHub App token from [Vaultic](https://vaultic.dev) through GitHub OIDC, and promote the image
digests with a pull request in a GitOps repository (Flux, Argo CD or anything that reads
kustomize).

Pin them by commit SHA:

```yaml
- uses: GhaziAlibi/actions/publish-image@<commit sha> # v2.0.0
```

| Action | What it does |
|---|---|
| `publish-image` | Builds an image once, scans it with Trivy (critical, fixable findings fail), pushes it to GHCR as `:sha-<commit>` and `:<version>`, returns its digest. Needs `packages: write` |
| `release-bot-token` | Signs in to Vaultic with the job's GitHub OIDC token, reads a GitHub App's client ID and private key, and returns an installation token limited to the repositories given, plus the App bot's git name and email. Needs `id-token: write` and a Vaultic trust rule that matches the calling repository |
| `promote` | Sets an app's image digests in a `kustomization.yaml` of the GitOps repository and opens a pull request. With `merge: 'true'` it waits for the pull request's checks and merges it; otherwise a human merges it |

## Example

```yaml
jobs:
  image:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      packages: write
    outputs:
      digest: ${{ steps.publish.outputs.digest }}
    steps:
      - uses: actions/checkout@<commit sha>
      - id: publish
        uses: GhaziAlibi/actions/publish-image@<commit sha> # v2.0.0
        with:
          image: ghcr.io/acme/shop-app
          context: .
          version: ${{ github.run_number }}
          cache-scope: shop-app
          token: ${{ secrets.GITHUB_TOKEN }}

  deploy-staging:
    needs: image
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write # GitHub OIDC token for Vaultic
    steps:
      - id: bot
        uses: GhaziAlibi/actions/release-bot-token@<commit sha> # v2.0.0
        with:
          vaultic-provider: acme-github
          vaultic-workspace: acme
          vaultic-project: release-bot
          repositories: gitops

      - uses: GhaziAlibi/actions/promote@<commit sha> # v2.0.0
        with:
          token: ${{ steps.bot.outputs.token }}
          bot-name: ${{ steps.bot.outputs.name }}
          bot-email: ${{ steps.bot.outputs.email }}
          repository: acme/gitops
          app: shop
          environment: staging
          merge: 'true'
          image-pattern: '^ghcr\.io/acme/shop-[a-z-]+$'
          images: |
            ghcr.io/acme/shop-app=${{ needs.image.outputs.digest }}
```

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
