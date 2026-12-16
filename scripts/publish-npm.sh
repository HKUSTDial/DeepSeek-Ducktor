#!/usr/bin/env bash
# Publish one release of deepseek-ducktor to npm, from the tarball attached to its GitHub Release.
#
#   PACK_ONLY=1  scripts/publish-npm.sh <version>   pack tag v<version>; write ./deepseek-ducktor.tgz for the Release
#   CHECK_ONLY=1 scripts/publish-npm.sh <version>   every check, no login, nothing sent
#                scripts/publish-npm.sh <version>   the checks, then login if needed, confirm, publish
#   OIDC=1       scripts/publish-npm.sh <version>   GitHub Actions only: the checks, then publish by trusted publishing
#
# Steps for a whole release: scripts/发布流程.md.
#
# What gets published: the bytes of the Release asset deepseek-ducktor.tgz. The dsh-market catalog maps
# this package to npm and falls back to that asset, so both routes must serve the same file. Before using
# it, the script packs a clean `git archive` of tag v<version> with `npm pack` and stops if the two
# sha256 differ. Packing is reproducible (npm sets every mtime to 1985), except for file modes: they
# follow the umask, so the script fixes it at 077 (files 0600), which is how 0.2.4 was packed.
#
# Why the publish goes the way it does:
#   - It publishes the unpacked folder. `npm publish <file.tgz>` writes the tarball's absolute local path
#     into the public manifest (_resolved, _from).
#   - The folder sits in a fresh directory under $HOME, and the script stops if any parent holds .git:
#     npm 10 takes the nearest parent with a .git as the repository and publishes its HEAD as gitHead.
#   - `npm publish --dry-run` repacks the folder; its shasum must equal the sha1 of the asset.
#   - npm asks for the 2FA code only on a TTY, so the publish mode refuses to run without one.
#     Run it yourself in a terminal (e.g. a tmux window).
#   - OIDC=1 is for .github/workflows/publish.yml. npm exchanges the job's OIDC token for a short-lived
#     publish token (npm trusted publishing), so there is no login, no TTY, no confirmation and no logout.
#     It runs only where GITHUB_ACTIONS=true, RUNNER_ENVIRONMENT=github-hosted and
#     ACTIONS_ID_TOKEN_REQUEST_URL is set (a job with permission id-token: write). It needs npm 11.5.1 and node 22.14.0 or later; STAGE=1 needs npm 11.15.0.
#     The checks before the publish are the same as in the publish mode.
#   - STAGE=1 (with OIDC=1) runs `npm stage publish` instead of `npm publish`: the version waits in
#     Staged Packages on npmjs.com until a maintainer approves it with 2FA. Use it when the trusted
#     publisher on npmjs.com allows only `npm stage publish`.
#   - npm may hold a first publish in staged publishing (11-30: a 0.0.0-stage placeholder, live about
#     5 minutes later). The script polls the registry and, if the version does not show up, says where
#     to approve it.
#   - It logs out at the end only if it logged in.
#
# Environment:
#   CHECK_ONLY=1, PACK_ONLY=1, OIDC=1
#                               see above; at most one of them
#   STAGE=1                     with OIDC=1: stage the version instead of publishing it (ignored otherwise)
#   OUT=<dir>                   where PACK_ONLY writes deepseek-ducktor.tgz (default: the current directory)
#   TGZ=<file> EXPECT_SHA256=<hex>
#                               use this local tarball instead of the Release asset; its sha256 must be
#                               EXPECT_SHA256. Skips the download and the tag pack. For a release whose
#                               npm tarball is not the Release asset (0.2.4 only).
#   DIST_TAG=<tag>              required for a prerelease version (e.g. next); a release always goes to latest
#   POLL_MINUTES=<n>            how long to wait for the version on the registry after publishing (default 10)
#   Proxy variables (https_proxy etc.) are used as set. npm_config_* variables are removed, so that
#   e.g. npm_config_tag or npm_config_dry_run cannot change the publish. This also removes
#   NPM_CONFIG_USERCONFIG, which actions/setup-node points at its .npmrc (a token line that reads
#   NODE_AUTH_TOKEN): npm does not read that file here. Every npm call passes --registry, and with OIDC=1
#   npm keeps the exchanged token in its own config.
#
# Needs: bash, git, grep, curl, tar, sha1sum, sha256sum, sort, node 18+ and npm 10 on PATH (tested with node
# 22.22.1, npm 10.9.4; OIDC=1: see above), network access to github.com and registry.npmjs.org.
set -euo pipefail
umask 077

NAME=deepseek-ducktor
ASSET=deepseek-ducktor.tgz
SLUG=HKUSTDial/DeepSeek-Ducktor
REG=https://registry.npmjs.org/

die() { echo "stop: $*" >&2; exit 1; }
usage() { sed -n '2,7p' "$0" >&2; exit 2; }
# true if version $1 >= version $2
version_ge() { [ "$(printf '%s\n' "$2" "$1" | sort -V | head -n1)" = "$2" ]; }

VERSION=${1:-}
[ $# -eq 1 ] || usage
[[ $VERSION =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]] || usage
TAG=v$VERSION
if [[ $VERSION == *-* ]]; then
  # npm would put a prerelease on latest, which an install without a version takes
  DIST=${DIST_TAG:-}
  [ "${PACK_ONLY:-}" = 1 ] || { [ -n "$DIST" ] && [ "$DIST" != latest ]; } || die "$VERSION is a prerelease: set DIST_TAG to a tag other than latest (e.g. next)"
else
  DIST=latest
  [ -z "${DIST_TAG:-}" ] || [ "$DIST_TAG" = latest ] || die "$VERSION is a release; it goes to latest, DIST_TAG must not be set"
fi
for v in $(compgen -e); do [[ ${v,,} == npm_config_* ]] && unset "$v"; done
MODE=publish
[ "${CHECK_ONLY:-}" = 1 ] && MODE=check
[ "${PACK_ONLY:-}" = 1 ] && MODE=pack
[ "${CHECK_ONLY:-}" = 1 ] && [ "${PACK_ONLY:-}" = 1 ] && die "set CHECK_ONLY or PACK_ONLY, not both"
if [ "${OIDC:-}" = 1 ]; then
  [ "$MODE" = publish ] || die "set OIDC, CHECK_ONLY or PACK_ONLY, not two of them"
  { [ "${GITHUB_ACTIONS:-}" = true ] && [ -n "${ACTIONS_ID_TOKEN_REQUEST_URL:-}" ]; } \
    || die "OIDC=1 runs only in a GitHub Actions job with permission id-token: write"
  [ "${RUNNER_ENVIRONMENT:-}" = github-hosted ] || die "OIDC=1 needs a GitHub-hosted runner (npm trusted publishing supports no other)"
  [ -z "${TGZ:-}" ] || die "OIDC=1 publishes the Release asset; TGZ is for the manual publish"
  case ${STAGE:-} in ''|0|1) ;; *) die "STAGE must be 0 or 1, not $STAGE" ;; esac
  MODE=oidc
fi
if [ "$MODE" = publish ] && { [ ! -t 0 ] || [ ! -t 1 ]; }; then
  die "publishing needs a real terminal (npm asks for the 2FA code only on a TTY); CHECK_ONLY=1 runs without one"
fi
for c in git grep curl tar sha1sum sha256sum sort node npm; do command -v "$c" >/dev/null || die "$c is not on PATH"; done
if [ "$MODE" = oidc ]; then
  # minimum versions from the npm docs on trusted publishing and staged publishing
  if [ "${STAGE:-}" = 1 ]; then need=11.15.0; what="npm stage publish"; else need=11.5.1; what="trusted publishing"; fi
  have=$(npm -v)
  version_ge "$have" "$need" || die "npm $have is too old: $what needs npm $need or later"
  have=$(node -v)
  version_ge "${have#v}" 22.14.0 || die "node $have is too old: trusted publishing needs node 22.14.0 or later"
fi
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
echo "$NAME $VERSION ($MODE); node $(node -v), npm $(npm -v)"

WORK=$(mktemp -d "$HOME/ddpub.XXXXXX")
LOGGED_IN_HERE=0
# shellcheck disable=SC2329  # called by the EXIT trap
cleanup() {
  if [ "$LOGGED_IN_HERE" = 1 ]; then
    npm logout --registry="$REG" || echo "WARNING: npm logout failed; the login token is still in ~/.npmrc. Run: npm logout --registry=$REG"
  fi
  case "$WORK" in "$HOME"/ddpub.??????) rm -rf -- "$WORK" ;; esac
}
trap cleanup EXIT

# Stop if the folder or any parent holds .git (npm would publish that repository's HEAD as gitHead).
no_git_above() {
  local p=$1
  while :; do
    [ -e "$p/.git" ] && die "$p/.git exists; npm would take its HEAD as gitHead. Set HOME or move it."
    [ "$p" = / ] && return 0
    p=$(dirname "$p")
  done
}

# name, version and "private" of the package.json in folder $1
check_manifest() {
  # shellcheck disable=SC2016  # JavaScript, not shell
  node -e '
    const m = require(process.argv[1] + "/package.json")
    const [name, version] = process.argv.slice(2)
    const bad = []
    if (m.name !== name) bad.push(`name is ${m.name}, not ${name}`)
    if (m.version !== version) bad.push(`version is ${m.version}, not ${version}`)
    if (m.private) bad.push("package.json has \"private\": true")
    if (bad.length) { console.error("stop: " + bad.join("; ")); process.exit(1) }
  ' "$1" "$NAME" "$VERSION"
}

# Pack tag v$VERSION from a clean export into $WORK/local.tgz.
pack_tag() {
  git -C "$REPO" rev-parse -q --verify "refs/tags/$TAG^{commit}" >/dev/null || die "tag $TAG is not in $REPO (git fetch --tags?)"
  local here there
  here=$(git -C "$REPO" rev-parse "$TAG^{commit}")
  echo "tag $TAG = $here"
  there=$(git ls-remote "https://github.com/$SLUG.git" "refs/tags/$TAG" "refs/tags/$TAG^{}" | sort -k2 | tail -n1 | cut -f1) \
    || die "could not read tag $TAG from github.com/$SLUG"
  [ "$here" = "$there" ] || die "tag $TAG on github.com/$SLUG is ${there:-missing}, not $here"
  mkdir "$WORK/src"
  git -C "$REPO" archive --format=tar --prefix=package/ "$TAG" | tar -x -C "$WORK/src"
  no_git_above "$WORK/src/package"
  (cd "$WORK/src/package" && npm pack --ignore-scripts --pack-destination "$WORK" >/dev/null 2>"$WORK/pack.log") \
    || { cat "$WORK/pack.log"; die "npm pack failed"; }
  mv "$WORK"/*.tgz "$WORK/local.tgz"   # named after the version in the tag's package.json
  echo "local pack of $TAG: sha256 $(sha256sum "$WORK/local.tgz" | cut -d' ' -f1)"
}

# One line about $NAME@$VERSION on the registry: "absent", or "present <shasum> <fields npm should not have>".
# Exits non-zero on any other answer (network error, 5xx), so an error is never read as "absent".
registry_state() {
  # shellcheck disable=SC2016  # JavaScript, not shell
  node --input-type=module -e '
    const [reg, name, version] = process.argv.slice(1)
    const res = await fetch(reg + name, { headers: { accept: "application/json", "cache-control": "no-cache" }, signal: AbortSignal.timeout(60000) })
    if (res.status === 404) { console.log("absent"); process.exit(0) }
    if (res.status !== 200) { console.error(`registry answered ${res.status}`); process.exit(1) }
    const doc = await res.json()
    const v = doc.versions?.[version]
    if (!v) { console.log("absent"); process.exit(0) }
    const extra = ["gitHead", "_resolved", "_from"].filter(k => k in v)
    console.log(`present ${v.dist?.shasum} ${extra.length ? extra.join(",") : "-"}`)
  ' "$REG" "$NAME" "$VERSION" 2>&1
}

# 1. The tarball
if [ "$MODE" = pack ]; then
  pack_tag
  check_manifest "$WORK/src/package"
  dest=${OUT:-$PWD}/$ASSET
  [ -e "$dest" ] && die "$dest exists; remove it or set OUT"
  cp "$WORK/local.tgz" "$dest"
  echo "wrote $dest"
  echo "  sha256 $(sha256sum "$dest" | cut -d' ' -f1)"
  echo "  sha1   $(sha1sum "$dest" | cut -d' ' -f1) (npm shasum)"
  echo "attach it to the GitHub Release $TAG under this exact name: $ASSET"
  exit 0
fi

if [ -n "${TGZ:-}" ]; then
  [ -n "${EXPECT_SHA256:-}" ] || die "TGZ needs EXPECT_SHA256"
  echo "*** TGZ is set: using $TGZ; the Release asset and the tag pack are NOT compared ***"
  cp "$TGZ" "$WORK/asset.tgz"
  got=$(sha256sum "$WORK/asset.tgz" | cut -d' ' -f1)
  [ "$got" = "$EXPECT_SHA256" ] || die "sha256 of $TGZ is $got, not EXPECT_SHA256 $EXPECT_SHA256"
  echo "sha256 $got = EXPECT_SHA256"
else
  pack_tag
  url=https://github.com/$SLUG/releases/download/$TAG/$ASSET
  echo "download $url"
  curl -fsSL --retry 5 --retry-all-errors --connect-timeout 20 -o "$WORK/asset.tgz" "$url" || die "could not download the Release asset"
  a=$(sha256sum "$WORK/asset.tgz" | cut -d' ' -f1)
  l=$(sha256sum "$WORK/local.tgz" | cut -d' ' -f1)
  echo "Release asset: sha256 $a"
  if [ "$a" != "$l" ]; then
    echo "stop: the Release asset differs from the pack of $TAG (sha256 $a vs $l)." >&2
    echo "      Either the asset was not packed from $TAG with PACK_ONLY=1, or npm $(npm -v) packs differently from the npm that made it." >&2
    exit 1
  fi
  echo "Release asset = pack of $TAG"
fi
SHA1=$(sha1sum "$WORK/asset.tgz" | cut -d' ' -f1)
SHA256=$(sha256sum "$WORK/asset.tgz" | cut -d' ' -f1)

# 2. The folder npm will publish
mkdir "$WORK/pub"
tar -xzf "$WORK/asset.tgz" -C "$WORK/pub"
PKG=$WORK/pub/package
no_git_above "$PKG"
check_manifest "$PKG"
cd "$PKG"   # npm's project prefix is then this folder, so no outside .npmrc is read as project config
npm publish "$PKG" --ignore-scripts --dry-run --tag="$DIST" --registry="$REG" >"$WORK/dry-run.log" 2>&1 || { cat "$WORK/dry-run.log"; die "dry run failed"; }
grep -E "name:|version:|shasum:|total files:|Publishing to" "$WORK/dry-run.log" | sed 's/^npm notice /  /' || true
grep -q "shasum: *$SHA1\$" "$WORK/dry-run.log" || die "the repacked folder differs from the tarball (expected shasum $SHA1)"
echo "dry run shasum = sha1 of the tarball ($SHA1)"

# 3. Not on npm yet
state=$(registry_state) || die "could not read $REG$NAME: $state"
case "$state" in
  absent) echo "$NAME@$VERSION is not on npm yet" ;;
  present*)
    read -r _ npmsha _ <<<"$state"
    if [ "$npmsha" = "$SHA1" ]; then same="the same tarball"; else same="a DIFFERENT tarball (npm shasum $npmsha)"; fi
    die "$NAME@$VERSION is already on npm, with $same; npm never accepts a version twice" ;;
  *) die "unexpected registry answer: $state" ;;
esac

if [ "$MODE" = check ]; then echo "check only: all checks passed, nothing sent"; exit 0; fi

# 4. Publish
if [ "$MODE" = oidc ] && [ "${STAGE:-}" = 1 ]; then
  # `npm stage publish` takes the same flags as `npm publish` (in npm 11.19.1, lib/commands/stage/publish.js
  # extends lib/commands/publish.js and keeps its params). It runs in $PKG, the form the npm docs show.
  npm stage publish --ignore-scripts --dry-run=false --tag="$DIST" --registry="$REG"
  echo "staged $NAME@$VERSION $(date -u +%FT%TZ); sha256 $SHA256, shasum $SHA1"
  echo "next: a maintainer approves it with 2FA: npmjs.com, Staged Packages, Approve (or npm stage approve <stage-id>)."
  echo "then: node scripts/check-npm-mirrors.mjs $VERSION $SHA256"
  exit 0
elif [ "$MODE" = oidc ]; then
  npm publish "$PKG" --ignore-scripts --dry-run=false --tag="$DIST" --registry="$REG"
else
  if ! npm whoami --registry="$REG" >/dev/null 2>&1; then
    npm login --registry="$REG" --browser=false
    LOGGED_IN_HERE=1
  fi
  user=$(npm whoami --registry="$REG")
  echo "npm user: $user (its email becomes public in the package's maintainers)"
  read -r -p "type $VERSION to publish $NAME@$VERSION with tag $DIST as $user: " a
  [ "$a" = "$VERSION" ] || die "not confirmed; nothing sent"
  npm publish "$PKG" --ignore-scripts --browser=false --dry-run=false --tag="$DIST" --registry="$REG"
fi
echo "published $NAME@$VERSION $(date -u +%FT%TZ); sha256 $SHA256, shasum $SHA1"

# 5. Wait for it on the registry
end=$(( $(date +%s) + ${POLL_MINUTES:-10} * 60 ))
while :; do
  state=$(registry_state) || state="error: $state"
  case "$state" in
    present*)
      read -r _ npmsha extra <<<"$state"
      [ "$npmsha" = "$SHA1" ] || die "on npm, but its shasum is $npmsha, not $SHA1"
      [ "$extra" = - ] || die "on npm, but the public manifest has $extra"
      echo "on npm: shasum $npmsha (= the tarball); the manifest has no gitHead, _resolved, _from"
      echo "next: node scripts/check-npm-mirrors.mjs $VERSION $SHA256"
      exit 0 ;;
  esac
  [ "$(date +%s)" -ge "$end" ] && break
  echo "$(date -u +%T) not visible yet ($state); next check in 30 s"
  sleep 30
done
echo "$NAME@$VERSION is not visible on $REG after ${POLL_MINUTES:-10} minutes."
echo "npm may hold it in staged publishing: open npmjs.com, account settings, Staged Packages, and approve it"
echo "(npm CLI 11.15 and later also has 'npm stage approve'). Then run: node scripts/check-npm-mirrors.mjs $VERSION $SHA256"
exit 1
