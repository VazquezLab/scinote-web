#!/usr/bin/env bash
# Build an immutable release directory from a git ref of the fork. Never touches the running release or any live directory.
# Usage: build-release.sh REF EXPECTED_COMMIT
#   REF              a tag on prod (e.g. lab-20261203.1) or any commit-ish in $REPO_URL
#   EXPECTED_COMMIT  the full commit hash from the maintainer's own checkout / release notes (NOT read from the fetched tag)
# The release records the exact image files (names under images/ + sha256) it was built with and a manifest of every file in its tree
# (RELEASE.files: sha256 and mode), so promote/restore/upgrade can verify it. A failed build leaves releases/.building-<name>; a retry needs
# the partial tree removed (the release name itself is never reused once it exists).
. "$(dirname "$0")/common.sh"

ref="${1:?usage: build-release.sh REF EXPECTED_COMMIT}"; expected="${2:?usage: build-release.sh REF EXPECTED_COMMIT (full hash)}"
[[ "$expected" =~ ^[0-9a-f]{40}$ ]] || die "EXPECTED_COMMIT must be a full 40-hex commit hash"
for l in scinote.sif postgres18.sif node22.sif; do need "$IMAGES/$l" "run build-images.sh"; done
mkdir -p "$RELEASES" "$LOGS" "$RUN_DIR"
exec 8>"$RUN_DIR/build.lock"; flock -n 8 || die "another build-release.sh is running for this root"   # one build at a time (shared repo/)

if [ ! -f "$REPO_DIR/HEAD" ]; then git clone --bare --quiet "$REPO_URL" "$REPO_DIR"; fi
git -C "$REPO_DIR" fetch --quiet --tags --force "$REPO_URL" '+refs/heads/*:refs/heads/*'
sha="$(git -C "$REPO_DIR" rev-parse --verify --end-of-options "$ref^{commit}")" || die "unknown ref $ref"
[ "$sha" = "$expected" ] || die "$ref is $sha, expected $expected; aborting"

name="$(printf '%s' "$ref" | tr -c 'A-Za-z0-9._-' '_')-${sha:0:12}"
rel="$RELEASES/$name"; work="$RELEASES/.building-$name"
[ -e "$rel" ] && die "release $rel already exists (releases are immutable; a rebuild needs a new ref)"
[ -e "$work" ] && die "$work exists (an earlier failed build); remove it first"
mkdir -p "$work"

git -C "$REPO_DIR" archive --format=tar "$sha" | tar -x -C "$work"
need "$work/LICENSE.txt" "required in every release"
need "$work/addons/openbench_task_layout/THIRD_PARTY_NOTICES.md" "required in every release"
# core's schema dump must never record an add-on migration: schema:load would mark it applied and a fresh install would skip it
for m in "$work"/addons/openbench_task_layout/db/migrate/*.rb; do
  v="${m##*/}"; v="${v%%_*}"
  ! grep -q "'$v'" "$work/db/structure.sql" || die "db/structure.sql lists add-on migration $v (restore core's dump; see the add-on README)"
done
for out in RELEASE RELEASE.files; do
  [ ! -e "$work/$out" ] && [ ! -L "$work/$out" ] || die "the source tree contains $out (reserved for the build); refusing"
done
# the sync dir is bind-mounted read-write for npm ci: neither it nor a parent may be a link out of the tree
for p in addons addons/openbench_task_layout addons/openbench_task_layout/sync; do
  [ -d "$work/$p" ] && [ ! -L "$work/$p" ] || die "$p must be a real directory in the release"
done
mkdir -p "$work/tmp" "$work/log" "$work/storage"

# The images this release runs with: the current symlink targets, recorded by name (relative to images/) + sha256.
{
  echo "REF=$ref"; echo "COMMIT=$sha"; echo "BUILT=$(date -u +%FT%TZ)"
  for pair in APP:scinote.sif PG:postgres18.sif NODE:node22.sif; do
    k="${pair%%:*}"; f="$(readlink -f "$IMAGES/${pair#*:}")"
    [ "$(dirname "$f")" = "$IMAGES" ] && [ -f "$f" ] && [ ! -L "$f" ] || die "$IMAGES/${pair#*:} must point to a regular file in $IMAGES"
    case "${f##*/}" in scinote.sif|postgres18.sif|node22.sif|.*|*[[:space:]]*) die "$IMAGES/${pair#*:} must be a link to a dated image file" ;; esac
    sum="$(sha256sum "$f")"; sum="${sum%% *}"; [[ "$sum" =~ ^[0-9a-f]{64}$ ]] || die "cannot hash $f"
    echo "${k}_IMAGE_FILE=${f##*/}"; echo "${k}_IMAGE_SHA256=$sum"
  done
} > "$work/RELEASE"

envf="$(mktemp "$RUN_DIR/.build.XXXXXX")"; trap 'rm -f "$envf"' EXIT
write_app_env "$envf" build
log="$LOGS/build-$name.log"
echo "building $name ($sha); log: $log"
app_exec build "$work" "$envf" bash -c '
  set -euo pipefail
  cp Gemfile.lock tmp/Gemfile.lock.orig
  # frozen: the lockfile is the source of truth (it locks the x86_64-linux tailwindcss-rails variant); any change fails the build
  BUNDLE_FROZEN=true bundle install --jobs "$(nproc)"
  rails assets:precompile
  rails deface:precompile
  cmp Gemfile.lock tmp/Gemfile.lock.orig || { echo "Gemfile.lock changed during the build" >&2; exit 1; }
' > "$log" 2>&1 || die "build failed; see $log (partial tree left in $work)"
# jsbundling runs `yarn install`, which drops entries the committed yarn.lock still carries but nothing uses; allow exactly that, nothing else
git -C "$REPO_DIR" show "$sha:yarn.lock" > "$RUN_DIR/build-scratch/yarn.lock.committed"
python3 -I "$DEPLOY_DIR/bin/yarn-lock-pruned.py" "$RUN_DIR/build-scratch/yarn.lock.committed" "$work/yarn.lock" >> "$log" 2>&1 \
  || die "yarn.lock changed beyond pruning during the build; see $log"
"$APPTAINER_BIN" "${AX[@]}" --home "$RUN_DIR/build-home" --bind "$RUN_DIR/build-scratch:/tmp" \
  --bind "$work/addons/openbench_task_layout/sync:/sync" --pwd /sync \
  "$(image_for NODE "$work")" npm ci --omit=dev --no-audit --no-fund >> "$log" 2>&1 || die "npm ci of the sync server failed; see $log"

# release-local runtime dirs are bind-mounted over at runtime; ship them empty
find "$work/tmp" "$work/log" "$work/storage" -mindepth 1 -delete

# never a real host name in the compiled tree (the build used https://build.invalid)
for h in "$PUBLIC_HOST" ${FORBIDDEN_HOSTS:-}; do
  [ -n "$h" ] || continue
  hits="$(grep -rlF -- "$h" "$work" | head -5 || true)"
  [ -z "$hits" ] || die "the built tree contains the host name $h (e.g. $hits); partial tree left in $work"
done

chmod -R a-w "$work"
chmod u+w "$work"; python3 -I "$DEPLOY_DIR/bin/tree-manifest.py" write "$work"; chmod a-w "$work/RELEASE.files" "$work"
verify_tree "$work" || die "manifest check of the frozen tree failed"
mv -T "$work" "$rel"
echo "release ready: $rel"
echo "first install: ln -sfn $rel $CURRENT, then first-run.sh; existing installs: upgrade.sh $name"
