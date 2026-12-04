#!/usr/bin/env bash
# Build/pull the three Apptainer images into $SCINOTE_ROOT/images and record their sha256.
# Usage: build-images.sh [app|postgres|node|all]   (default: all)
# New images get a dated name; the stable names (scinote.sif, postgres18.sif, node22.sif) are symlinks switched only after
# a successful build, so a failed build never replaces a working image. Pin upstream bases by digest in deploy.env:
#   PG_REF=docker://postgres:18@sha256:...   NODE_REF=docker://node:22-trixie-slim@sha256:...
. "$(dirname "$0")/common.sh"

PG_REF="${PG_REF:-docker://postgres:18}"
NODE_REF="${NODE_REF:-docker://node:22-trixie-slim}"
what="${1:-all}"; stamp="$(date +%Y%m%d-%H%M%S)"
mkdir -p "$IMAGES"; cd "$IMAGES"

fakeroot_flags=(--fakeroot)
grep -qi microsoft /proc/sys/kernel/osrelease 2>/dev/null && fakeroot_flags+=(--ignore-subuid)   # WSL2: plain --fakeroot fails (binfmt_misc)

publish() {  # publish NEWFILE LINKNAME
  sha256sum "$1" >> SHA256SUMS
  ln -sfn "$1" "$2.tmp" && mv -fT "$2.tmp" "$2"
  echo "$2 -> $1  sha256 $(cut -d' ' -f1 < <(sha256sum "$1"))"
}

if [ "$what" = all ] || [ "$what" = app ]; then
  apptainer build "${fakeroot_flags[@]}" "scinote-$stamp.sif" "$DEPLOY_DIR/apptainer/scinote.def"
  publish "scinote-$stamp.sif" scinote.sif
fi
if [ "$what" = all ] || [ "$what" = postgres ]; then
  apptainer build "postgres18-$stamp.sif" "$PG_REF"
  publish "postgres18-$stamp.sif" postgres18.sif
fi
if [ "$what" = all ] || [ "$what" = node ]; then
  apptainer build "node22-$stamp.sif" "$NODE_REF"
  publish "node22-$stamp.sif" node22.sif
fi
