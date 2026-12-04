#!/usr/bin/env bash
# Build an immutable release directory from a git ref of the fork. Never touches the running release.
# Usage: build-release.sh REF [EXPECTED_COMMIT]
#   REF              a tag on prod (e.g. lab-20261203.1) or any commit-ish in $REPO_URL
#   EXPECTED_COMMIT  full commit hash from the release notes; the build aborts if REF resolves to anything else
. "$(dirname "$0")/common.sh"

ref="${1:?usage: build-release.sh REF [EXPECTED_COMMIT]}"; expected="${2:-}"
need "$APP_IMAGE" "run build-images.sh"; need "$NODE_IMAGE" "run build-images.sh"
mkdir -p "$RELEASES" "$LOGS" "$RUN_DIR"

if [ ! -d "$REPO_DIR/.git" ] && [ ! -f "$REPO_DIR/HEAD" ]; then git clone --bare --quiet "$REPO_URL" "$REPO_DIR"; fi
git -C "$REPO_DIR" fetch --quiet --tags --force "$REPO_URL" '+refs/heads/*:refs/heads/*'
sha="$(git -C "$REPO_DIR" rev-parse --verify --end-of-options "$ref^{commit}")" || die "unknown ref $ref"
[ -z "$expected" ] || [ "$sha" = "$expected" ] || die "$ref is $sha, expected $expected; aborting"

name="$(printf '%s' "$ref" | tr -c 'A-Za-z0-9._-' '_')-${sha:0:12}"
rel="$RELEASES/$name"
[ -e "$rel" ] && die "release $rel already exists (releases are immutable; remove it by hand to rebuild)"
work="$RELEASES/.building-$name"; rm -rf "$work"; mkdir -p "$work"
trap 'echo "build failed; partial tree left in $work" >&2' ERR

git -C "$REPO_DIR" archive --format=tar "$sha" | tar -x -C "$work"
mkdir -p "$work/tmp" "$work/log" "$work/storage"

envf="$RUN_DIR/build.env"; write_app_env "$envf" build
log="$LOGS/build-$name.log"
echo "building $name ($sha); log: $log"
{
  app_exec "$work" "$envf" bash -c '
    set -euo pipefail
    # Not deployment/frozen mode, as upstream Dockerfile.production: the lockfile lists only generic gems (e.g. tailwindcss-rails), and
    # frozen mode would skip the x86_64-linux variants that carry the binaries. Any lockfile change is shown in the build log.
    cp Gemfile.lock tmp/Gemfile.lock.orig
    bundle install --jobs "$(nproc)"   # path/without come from the environment (common.sh)
    diff -u tmp/Gemfile.lock.orig Gemfile.lock || echo "NOTE: bundle install changed Gemfile.lock (diff above)"
    rails assets:precompile
    rails deface:precompile
    rm -rf tmp/cache
  '
  mkdir -p "$RUN_DIR/home"
  apptainer exec --cleanenv --containall --home "$RUN_DIR/home" --bind "$RUN_DIR/scratch:/tmp" --bind "$work/addons/openbench_task_layout/sync:/sync" --pwd /sync \
    "$NODE_IMAGE" npm ci --omit=dev --no-audit --no-fund
} > "$log" 2>&1
rm -f "$envf"

{
  echo "REF=$ref"; echo "COMMIT=$sha"; echo "BUILT=$(date -Is)"
  echo "APP_IMAGE_SHA256=$(sha256sum "$(readlink -f "$APP_IMAGE")" | cut -d' ' -f1)"
  echo "PG_IMAGE_SHA256=$(sha256sum "$(readlink -f "$PG_IMAGE")" | cut -d' ' -f1)"
  echo "NODE_IMAGE_SHA256=$(sha256sum "$(readlink -f "$NODE_IMAGE")" | cut -d' ' -f1)"
  echo "APP_IMAGE_FILE=$(readlink -f "$APP_IMAGE")"; echo "PG_IMAGE_FILE=$(readlink -f "$PG_IMAGE")"; echo "NODE_IMAGE_FILE=$(readlink -f "$NODE_IMAGE")"
} > "$work/RELEASE"
chmod -R a-w "$work"
mv "$work" "$rel"
trap - ERR
echo "release ready: $rel"
echo "activate with: ln -sfn $rel $CURRENT   (first install: then first-run.sh)"
