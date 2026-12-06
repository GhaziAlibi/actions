#!/usr/bin/env bash
# Sets an application's image digests in applications/<app>/<environment>/kustomization.yaml of
# the infra-k3s checkout in the current directory, then opens (and with MERGE=true merges) a pull
# request. Every input is checked before anything is written.
#
# Environment: APP, ENVIRONMENT, IMAGES ("<image>=<digest>" lines), IMAGE_PATTERN, MERGE,
# SOURCE_REPOSITORY, SHA, BOT_NAME, BOT_EMAIL, GH_TOKEN (for gh).
set -euo pipefail

target="GhaziAlibi/infra-k3s"
summary="${GITHUB_STEP_SUMMARY:-/dev/null}"

[[ "$APP" =~ ^[a-z0-9][a-z0-9-]*$ ]] || { echo "::error::invalid app: $APP"; exit 1; }
[[ "$ENVIRONMENT" =~ ^(staging|production)$ ]] || { echo "::error::invalid environment: $ENVIRONMENT"; exit 1; }
[[ "$MERGE" =~ ^(true|false)$ ]] || { echo "::error::merge must be true or false: $MERGE"; exit 1; }
[[ "$SHA" =~ ^[0-9a-f]{40}$ ]] || { echo "::error::invalid commit: $SHA"; exit 1; }
[ -n "$IMAGE_PATTERN" ] || { echo "::error::image-pattern is empty"; exit 1; }
file="applications/$APP/$ENVIRONMENT/kustomization.yaml"

# "<image>=<digest>" lines -> the kustomize images list, every value checked first
list="[]"
while IFS= read -r line; do
  [ -z "$line" ] && continue
  name="${line%%=*}"; digest="${line#*=}"
  [[ "$name" =~ $IMAGE_PATTERN ]] || { echo "::error::image $name does not match $IMAGE_PATTERN"; exit 1; }
  [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || { echo "::error::invalid digest for $name: $digest"; exit 1; }
  list="$(jq -c --arg n "$name" --arg d "$digest" '. + [{name: $n, digest: $d}] | sort_by(.name)' <<<"$list")"
done <<<"$IMAGES"
[ "$list" != "[]" ] || { echo "::error::no images given"; exit 1; }
digests="$(jq -r '.[] | "- `\(.name)@\(.digest)`"' <<<"$list")"

if [ ! -f "$file" ]; then
  # First release of an application: its overlay is added to infra-k3s by hand, with these digests
  echo "::error::$file is not in $target. Add the overlay with these digests: $(jq -r '[.[] | "\(.name)@\(.digest)"] | join(" ")' <<<"$list")"
  { echo "$file is not in $target yet. Digests:"; echo; echo "$digests"; } >> "$summary"
  exit 1
fi

LIST="$list" yq -i '.images = env(LIST)' "$file"
if git diff --quiet; then
  echo "$ENVIRONMENT already runs these digests" | tee -a "$summary"
  exit 0
fi

branch="$APP/$ENVIRONMENT-${SHA:0:12}"
title="$APP: deploy ${SHA:0:12} to $ENVIRONMENT"
body="Images built from $SOURCE_REPOSITORY@$SHA:"$'\n\n'"$digests"
git config user.name "$BOT_NAME"
git config user.email "$BOT_EMAIL"
git switch -q -c "$branch"
git commit -qam "$title" -m "$body"
# The branch belongs to the bot: a re-run of the same commit replaces it and reuses its PR
git push -q --force origin "$branch"
url="$(gh pr list --repo "$target" --head "$branch" --state open --json url --jq '.[0].url // empty')"
[ -n "$url" ] || url="$(gh pr create --repo "$target" --base main --head "$branch" --title "$title" --body "$body")"
echo "Pull request: $url" | tee -a "$summary"

if [ "$MERGE" != "true" ]; then
  echo "Merge this pull request to promote to $ENVIRONMENT." >> "$summary"
  exit 0
fi

# Wait for the check runs of the pushed commit (Checks: read is enough; `gh pr checks` also
# reads the workflow runs behind them, which needs Actions: read)
head="$(git rev-parse HEAD)"
attempts="${PROMOTE_CHECK_ATTEMPTS:-90}"
interval="${PROMOTE_CHECK_INTERVAL:-10}"
finished=false
for _ in $(seq 1 "$attempts"); do
  runs="$(gh api "repos/$target/commits/$head/check-runs?per_page=100" --jq '.check_runs')"
  failed="$(jq -r '[.[] | select(.status == "completed" and (.conclusion | IN("success", "skipped", "neutral") | not)) | .name] | join(", ")' <<<"$runs")"
  [ -z "$failed" ] || { echo "::error::checks failed on $url: $failed"; exit 1; }
  if [ "$(jq length <<<"$runs")" -gt 0 ] && [ "$(jq '[.[] | select(.status != "completed")] | length' <<<"$runs")" -eq 0 ]; then
    finished=true
    break
  fi
  sleep "$interval"
done
[ "$finished" = true ] || { echo "::error::checks on $url did not finish in time"; exit 1; }
gh pr merge "$url" --repo "$target" --squash --delete-branch
echo "Merged into main; Flux deploys it within about a minute." >> "$summary"
