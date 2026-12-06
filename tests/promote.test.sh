#!/usr/bin/env bash
# Tests for promote/promote.sh against a throwaway GitOps repository and a stubbed `gh`.
# Needs bash, git, jq and yq (mikefarah). Run: tests/promote.test.sh
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
promote="$root/promote/promote.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

d1="sha256:$(printf 'a%.0s' {1..64})"
d2="sha256:$(printf 'b%.0s' {1..64})"
sha="0123456789abcdef0123456789abcdef01234567"
failures=0

# gh stub: logs every call, answers what promote.sh asks
mkdir -p "$tmp/bin"
cat >"$tmp/bin/gh" <<'EOF'
#!/usr/bin/env bash
echo "gh $*" >>"$GH_LOG"
case "$1 $2" in
  "pr list") printf '%s' "${GH_EXISTING_PR:-}" ;;
  "pr create") echo "https://github.com/acme/gitops/pull/999" ;;
  "pr merge") ;;
  "api "*) cat "$GH_CHECK_RUNS" ;;
  *) echo "unexpected gh call: $*" >&2; exit 2 ;;
esac
EOF
chmod +x "$tmp/bin/gh"

# A fresh GitOps clone with application "shop" (staging and production)
setup() {
  rm -rf "$tmp/origin.git" "$tmp/work"
  git init -q --bare -b main "$tmp/origin.git"
  git init -q -b main "$tmp/work"
  for env in staging production; do
    mkdir -p "$tmp/work/applications/shop/$env"
    printf 'resources: [../base]\nimages: [{"name": "ghcr.io/acme/shop-app", "digest": "%s"}]\n' "$d1" \
      >"$tmp/work/applications/shop/$env/kustomization.yaml"
  done
  git -C "$tmp/work" add -A
  git -C "$tmp/work" -c user.name=t -c user.email=t@t commit -qm init
  git -C "$tmp/work" remote add origin "$tmp/origin.git"
  git -C "$tmp/work" push -q origin main
  : >"$tmp/gh.log"
  echo '[]' >"$tmp/checks.json"
}

# run <images> [extra env...]: runs promote.sh in the clone; output in $out, status in $status
run() {
  local images="$1"; shift
  set +e
  out="$(cd "$tmp/work" && env PATH="$tmp/bin:$PATH" GH_LOG="$tmp/gh.log" GH_CHECK_RUNS="$tmp/checks.json" \
    GITHUB_STEP_SUMMARY="$tmp/summary" PROMOTE_CHECK_ATTEMPTS=2 PROMOTE_CHECK_INTERVAL=0 \
    TARGET=acme/gitops BASE=main PATH_TEMPLATE="applications/{app}/{environment}/kustomization.yaml" \
    APP=shop ENVIRONMENT=production MERGE=false IMAGE_PATTERN='^ghcr\.io/acme/shop-[a-z-]+$' \
    SOURCE_REPOSITORY=acme/shop SHA="$sha" BOT_NAME=bot BOT_EMAIL=bot@example.com \
    IMAGES="$images" "$@" "$promote" 2>&1)"
  status=$?
  set -e
}

ok() { echo "ok   $1"; }
fail() { echo "FAIL $1"; while IFS= read -r l; do echo "     $l"; done <<<"$out"; failures=$((failures + 1)); }
check() { local name="$1"; shift; if "$@"; then ok "$name"; else fail "$name"; fi; }
branch_exists() { git -C "$tmp/origin.git" rev-parse -q --verify "refs/heads/$1" >/dev/null; }
logged() { grep -q -- "$1" "$tmp/gh.log"; }

setup
run "ghcr.io/acme/shop-web=$d2
ghcr.io/acme/shop-app=$d2"
check "new digests: exits 0" test "$status" -eq 0
check "new digests: branch pushed" branch_exists "shop/production-0123456789ab"
check "new digests: images sorted, both set" test \
  "$(git -C "$tmp/origin.git" show shop/production-0123456789ab:applications/shop/production/kustomization.yaml | yq -o=json -I=0 '.images')" \
  = "[{\"name\":\"ghcr.io/acme/shop-app\",\"digest\":\"$d2\"},{\"name\":\"ghcr.io/acme/shop-web\",\"digest\":\"$d2\"}]"
check "new digests: staging untouched" test \
  "$(git -C "$tmp/origin.git" show shop/production-0123456789ab:applications/shop/staging/kustomization.yaml | yq '.images[0].digest')" = "$d1"
check "new digests: pull request opened" logged "pr create --repo acme/gitops --base main --head shop/production-0123456789ab --title shop: deploy 0123456789ab to production"
check "new digests: body names the source" logged "Images built from acme/shop@$sha"
check "new digests: not merged" bash -c "! grep -q 'pr merge' '$tmp/gh.log'"

setup
run "ghcr.io/acme/shop-app=$d2" GH_EXISTING_PR="https://github.com/acme/gitops/pull/5"
check "re-run: reuses the open pull request" bash -c "[ $status -eq 0 ] && ! grep -q 'pr create' '$tmp/gh.log'"

setup
run "ghcr.io/acme/shop-app=$d1"
check "same digests: exits 0" test "$status" -eq 0
check "same digests: says so" grep -q "already runs these digests" <<<"$out"
check "same digests: nothing pushed" bash -c "! git -C '$tmp/origin.git' branch --list 'shop/*' | grep -q ."

setup
run "ghcr.io/evil/shop-app=$d2"
check "image outside the pattern: refused" bash -c "[ $status -eq 1 ] && grep -q 'does not match' <<<'$out' && [ ! -s '$tmp/gh.log' ]"

setup
run "ghcr.io/acme/shop-app=sha256:abc"
check "bad digest: refused" bash -c "[ $status -eq 1 ] && grep -q 'invalid digest' <<<'$out'"

setup
run ""
check "no images: refused" bash -c "[ $status -eq 1 ] && grep -q 'no images given' <<<'$out'"

setup
run "ghcr.io/acme/shop-app=$d2" APP="../shop"
check "bad app: refused" bash -c "[ $status -eq 1 ] && grep -q 'invalid app' <<<'$out'"

setup
run "ghcr.io/acme/shop-app=$d2" ENVIRONMENT=Dev
check "bad environment: refused" bash -c "[ $status -eq 1 ] && grep -q 'invalid environment' <<<'$out'"

setup
run "ghcr.io/acme/shop-app=$d2" TARGET="acme/gitops --web"
check "bad repository: refused" bash -c "[ $status -eq 1 ] && grep -q 'invalid repository' <<<'$out'"

setup
run "ghcr.io/acme/shop-app=$d2" PATH_TEMPLATE="../{app}/kustomization.yaml"
check "path leaving the repository: refused" bash -c "[ $status -eq 1 ] && grep -q 'invalid path' <<<'$out'"

setup
mkdir -p "$tmp/work/clusters/one/shop-qa"
printf 'images: []\n' >"$tmp/work/clusters/one/shop-qa/kustomization.yaml"
git -C "$tmp/work" add -A && git -C "$tmp/work" -c user.name=t -c user.email=t@t commit -qm qa && git -C "$tmp/work" push -q origin main
run "ghcr.io/acme/shop-app=$d2" ENVIRONMENT=qa BASE=main PATH_TEMPLATE="clusters/one/{app}-{environment}/kustomization.yaml"
check "custom path and environment: branch pushed with the digest" bash -c "[ $status -eq 0 ] && git -C '$tmp/origin.git' show shop/qa-0123456789ab:clusters/one/shop-qa/kustomization.yaml | grep -q '$d2'"

setup
run "ghcr.io/acme/new-app=$d2" APP=new IMAGE_PATTERN='^ghcr\.io/acme/new-app$'
check "missing overlay: fails and prints the digest" bash -c "[ $status -eq 1 ] && grep -q 'new-app@$d2' <<<'$out' && [ ! -s '$tmp/gh.log' ]"

setup
echo '[{"name":"validate","status":"completed","conclusion":"success"}]' >"$tmp/checks.json"
run "ghcr.io/acme/shop-app=$d2" ENVIRONMENT=staging MERGE=true
check "merge, checks pass: merged" bash -c "[ $status -eq 0 ] && grep -q 'pr merge https://github.com/acme/gitops/pull/999 --repo acme/gitops --squash --delete-branch' '$tmp/gh.log'"

setup
echo '[{"name":"validate","status":"completed","conclusion":"failure"}]' >"$tmp/checks.json"
run "ghcr.io/acme/shop-app=$d2" ENVIRONMENT=staging MERGE=true
check "merge, a check fails: not merged" bash -c "[ $status -eq 1 ] && grep -q 'checks failed' <<<'$out' && ! grep -q 'pr merge' '$tmp/gh.log'"

setup
echo '[{"name":"validate","status":"in_progress","conclusion":null}]' >"$tmp/checks.json"
run "ghcr.io/acme/shop-app=$d2" ENVIRONMENT=staging MERGE=true
check "merge, checks never finish: not merged" bash -c "[ $status -eq 1 ] && grep -q 'did not finish' <<<'$out' && ! grep -q 'pr merge' '$tmp/gh.log'"

echo
if [ "$failures" -eq 0 ]; then echo "all passed"; else echo "$failures failed"; exit 1; fi
