#!/usr/bin/env bash
# Load the pinned UBERON + CL release (uberon/composite-vertebrate.obo) into the add-on's read-only ontology tables, which back
# the tissue / cell-type menus, ID lookups and the import (addons/openbench_task_layout/lib/openbench_task_layout/ontology.rb).
# The file never enters git (32 MB): it is downloaded into $SCINOTE_ROOT/data/ontology, its sha256 checked against the pin in
# ontology.rb, and loaded through scinote-run.sh exec (the directory is bound read-only at /ontology). Safe to re-run: the release is
# swapped in one transaction and option labels follow their terms.
# Usage: SCINOTE_ROOT=~/scinote deploy/bin/ontology.sh
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=common.sh
. "$here/common.sh"
rel="$(current_release)"
pin="$rel/addons/openbench_task_layout/lib/openbench_task_layout/ontology.rb"
url="$(sed -n "s/^      url: '\(.*\)',$/\1/p" "$pin")"
sha="$(sed -n "s/^      sha256: '\([0-9a-f]\{64\}\)'$/\1/p" "$pin")"
[ -n "$url" ] && [ -n "$sha" ] || die "ontology.sh: no pinned url/sha256 in $pin"
mkdir -p "$ONTOLOGY_DIR"
file="$ONTOLOGY_DIR/$(basename "$url")"
if [ ! -f "$file" ] || [ "$(sha256sum "$file" | cut -d' ' -f1)" != "$sha" ]; then
  log "ontology.sh: downloading $url"
  curl -fsSL --max-time 600 -o "$file.part" "$url"
  mv "$file.part" "$file"
fi
got="$(sha256sum "$file" | cut -d' ' -f1)"
[ "$got" = "$sha" ] || die "ontology.sh: sha256 $got does not match the pinned $sha (file kept for inspection: $file)"
log "ontology.sh: checksum ok; loading"
"$here/scinote-run.sh" exec bin/rails runner addons/openbench_task_layout/script/ontology_load.rb "/ontology/$(basename "$file")"
