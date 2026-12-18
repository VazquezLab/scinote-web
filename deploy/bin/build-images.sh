#!/usr/bin/env bash
# Build/pull the three Apptainer images into $SCINOTE_ROOT/images and record their sha256 in images/SHA256SUMS.
# Usage: build-images.sh [app|postgres|node|all]   (default: all)
# Every build writes a NEW dated file (scinote-YYYYMMDD-HHMMSS.sif, ...) and never overwrites an existing one. The stable names
# (scinote.sif, postgres18.sif, node22.sif) are symlinks that only mean "default for the next build-release.sh"; a running release
# always uses the exact files its RELEASE names (common.sh image_for), so building an image never changes what runs.
# Upstream bases must be pinned by digest in deploy.env, WITHOUT a tag (Apptainer refuses tag+digest): PG_REF=docker://postgres@sha256:<digest of
# postgres:18>, NODE_REF=docker://node@sha256:<digest of node:22-trixie-slim> (the app image's base is pinned in deploy/apptainer/scinote.def).
. "$(dirname "$0")/common.sh"

what="${1:-all}"
case "$what" in app|postgres|node|all) ;; *) die "usage: build-images.sh [app|postgres|node|all]" ;; esac
pinned() { [[ "$1" =~ ^docker://[^@:[:space:]]+@sha256:[0-9a-f]{64}$ ]]; }
if [ "$what" = all ] || [ "$what" = postgres ]; then pinned "${PG_REF:-}" || die "PG_REF must be docker://<name>@sha256:<64 hex>, no tag (deploy.env)"; fi
if [ "$what" = all ] || [ "$what" = node ]; then pinned "${NODE_REF:-}" || die "NODE_REF must be docker://<name>@sha256:<64 hex>, no tag (deploy.env)"; fi
grep -qE '^From: [^@:[:space:]]+@sha256:[0-9a-f]{64}$' "$DEPLOY_DIR/apptainer/scinote.def" || die "scinote.def base is not pinned by digest"

mkdir -p "$IMAGES"; cd "$IMAGES"
exec 7>"$IMAGES/.publish.lock"; flock -w 3600 7 || die "another image build or promotion holds $IMAGES/.publish.lock"
stamp="$(date +%Y%m%d-%H%M%S)"

fakeroot_flags=(--fakeroot)
grep -qi microsoft /proc/sys/kernel/osrelease 2>/dev/null && fakeroot_flags+=(--ignore-subuid)   # WSL2: plain --fakeroot fails (binfmt_misc)

build() {  # build LINKNAME PREFIX SOURCE [FLAGS...]
  local link="$1" file="$2-$stamp.sif" src="$3"; shift 3
  [ -e "$file" ] && die "$IMAGES/$file already exists; images are never overwritten"
  local tmp=".$file.partial"; rm -f "$tmp"
  "$APPTAINER_BIN" build "$@" "$tmp" "$src" || { rm -f "$tmp"; die "build of $file failed"; }
  chmod a-w "$tmp"
  mv -n "$tmp" "$file"; [ ! -e "$tmp" ] || die "$file appeared during the build; left $tmp"
  sha256sum "$file" >> SHA256SUMS
  ln -sfn "$file" "$link.tmp" || die "cannot create $link.tmp"
  mv -fT "$link.tmp" "$link" || die "cannot switch $link"
  echo "$link -> $file  sha256 $(sha256sum "$file" | cut -d' ' -f1)"
}

if [ "$what" = all ] || [ "$what" = app ]; then build scinote.sif scinote "$DEPLOY_DIR/apptainer/scinote.def" "${fakeroot_flags[@]}"; fi
if [ "$what" = all ] || [ "$what" = postgres ]; then build postgres18.sif postgres18 "$PG_REF"; fi
if [ "$what" = all ] || [ "$what" = node ]; then build node22.sif node22 "$NODE_REF"; fi
