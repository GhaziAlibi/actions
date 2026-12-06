# actions

Shared GitHub Actions for the apps deployed on the k3s platform (cluster repository
`GhaziAlibi/infra-k3s`). One copy, used by every app repository. Pin them by commit SHA:

```yaml
- uses: GhaziAlibi/actions/publish-image@<commit sha> # v1.0.0
```

| Action | What it does |
|---|---|
| `publish-image` | Builds an image once, scans it with Trivy (critical, fixable findings fail), pushes it to GHCR as `:sha-<commit>` and `:<version>`, returns its digest. Needs `packages: write` |
| `release-bot-token` | Signs in to Vaultic with the job's GitHub OIDC token (provider `platform-github` by default), reads the release GitHub App credentials (`platform/release-bot/main`) and returns an installation token limited to `GhaziAlibi/infra-k3s`, plus the bot's git name and email. Needs `id-token: write` and a trust rule for the calling repository |
| `promote` | Sets an app's image digests in `applications/<app>/<environment>/kustomization.yaml` of `GhaziAlibi/infra-k3s` and opens a pull request. With `merge: 'true'` it waits for the checks and merges (STAGING); otherwise a human merges (PRODUCTION) |

## A release job

```yaml
deploy:
  needs: image
  runs-on: ubuntu-latest
  permissions:
    contents: read
    id-token: write # GitHub OIDC token for Vaultic
  steps:
    - id: bot
      uses: GhaziAlibi/actions/release-bot-token@<commit sha> # v1.0.0

    - uses: GhaziAlibi/actions/promote@<commit sha> # v1.0.0
      with:
        token: ${{ steps.bot.outputs.token }}
        bot-name: ${{ steps.bot.outputs.name }}
        bot-email: ${{ steps.bot.outputs.email }}
        app: shop
        environment: staging
        merge: 'true'
        image-pattern: '^ghcr\.io/acme/shop-[a-z-]+$'
        images: |
          ghcr.io/acme/shop-app=${{ needs.image.outputs.digest }}
```

`promote` checks every input before it writes anything: the app id, the environment (`staging` or
`production`), each image name against `image-pattern`, each digest. An app's first overlay is added
to `infra-k3s` by hand: until it exists, `promote` fails and prints the digests to put in it.

## Development

`tests/promote.test.sh` runs `promote/promote.sh` against a throwaway repository with a stubbed
`gh` (needs bash, git, jq and [yq](https://github.com/mikefarah/yq)). CI also runs actionlint and
shellcheck.
