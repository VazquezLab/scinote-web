#!/usr/bin/env bash
# Copy a rehearsed release (its directory and the image files its RELEASE names) from another root into this one, without rebuilding.
# Usage: SCINOTE_ROOT=<target root> promote-release.sh SOURCE_ROOT RELEASE_NAME
# The tree is copied and verified against its RELEASE.files FIRST (so the image names it records are trusted), then each SIF is copied to a
# unique temporary name and checked against the recorded sha256; publication (renames) happens under images/.publish.lock. Site settings are
# never copied: the target's env files always come from its own config/deploy.env.
. "$(dirname "$0")/common.sh"

src_root="${1:?usage: promote-release.sh SOURCE_ROOT RELEASE_NAME}"; name="${2:?usage: promote-release.sh SOURCE_ROOT RELEASE_NAME}"
case "$name" in */*|.*|''|*[[:space:]]*) die "bad release name $name" ;; esac
src="$src_root/releases/$name"; rel="$RELEASES/$name"
[ -f "$src/RELEASE" ] && [ -f "$src/RELEASE.files" ] || die "$src is not a release"
[ -e "$rel" ] && die "$rel already exists"
mkdir -p "$RELEASES" "$IMAGES"

# the copy lives directly in releases/ in a reserved unique directory (same parent: renaming a read-only directory to another parent
# would be refused); it gets the source root's mode after the copy
work="$(mktemp -d "$RELEASES/.promote-$name.XXXXXX")"; staged=()
cleanup() { [ -n "$work" ] && [ -e "$work" ] && { chmod -R u+w "$work"; rm -rf "$work"; }; local f; for f in "${staged[@]}"; do rm -f "$f"; done; }
trap cleanup EXIT

cp -a "$src/." "$work/"
chmod --reference="$src" "$work"
verify_tree "$work" || die "copied release does not match its manifest"
declare -A sums=()
for k in APP PG NODE; do
  img="$(release_get "${k}_IMAGE_FILE" "$work")"; sum="$(release_get "${k}_IMAGE_SHA256" "$work")"
  case "$img" in */*|.*|''|*[[:space:]]*|scinote.sif|postgres18.sif|node22.sif) die "bad image name '$img' in RELEASE" ;; esac
  sums[$img]="$sum"
done
for img in "${!sums[@]}"; do
  [ -e "$IMAGES/$img" ] && continue                                   # verified under the lock below
  [ -f "$src_root/images/$img" ] && [ ! -L "$src_root/images/$img" ] || die "source image $src_root/images/$img missing or not a regular file"
  t="$(mktemp "$IMAGES/.$img.XXXXXX")"; staged+=("$t"); cp "$src_root/images/$img" "$t"
  [ "$(sha256sum "$t" | cut -d' ' -f1)" = "${sums[$img]}" ] || die "image $img does not match the sha256 recorded in RELEASE"
done

exec 7>"$IMAGES/.publish.lock"; flock -w 3600 7 || die "image publication lock busy"
[ -e "$rel" ] && die "$rel appeared meanwhile"
for t in "${staged[@]}"; do
  img="$(basename "$t")"; img="${img#.}"; img="${img%.*}"
  if [ -e "$IMAGES/$img" ]; then continue; fi
  chmod a-w "$t"; mv -n "$t" "$IMAGES/$img"; [ ! -e "$t" ] || die "could not publish $img"
done
verify_release_images "$work" || die "installed images do not match the release"
mv -T "$work" "$rel"; work=""      # the staging name is free again: never clean it up (another promotion may reserve it)
echo "promoted $name into $RELEASES (tree and images verified)"
