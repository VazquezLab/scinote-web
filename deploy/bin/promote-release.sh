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
work=""; imgstage=""; staged=()
cleanup() { [ -n "$work" ] && [ -e "$work" ] && { chmod -R u+w "$work"; rm -rf "$work"; }; [ -n "$imgstage" ] && rm -rf "$imgstage"; }
trap cleanup EXIT                                       # installed before any allocation, so a failed second mktemp still cleans up
work="$(mktemp -d "$RELEASES/.promote-$name.XXXXXX")"
imgstage="$(mktemp -d "$IMAGES/.stage-$name.XXXXXX")"   # per-run directory on the image filesystem: publishing moves files OUT of it,
                                                        # so no freed pathname can be reserved by another run and then cleaned up here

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
  t="$imgstage/$img"; staged+=("$t"); cp "$src_root/images/$img" "$t"
  [ "$(sha256sum "$t" | cut -d' ' -f1)" = "${sums[$img]}" ] || die "image $img does not match the sha256 recorded in RELEASE"
done

exec 7>"$IMAGES/.publish.lock"; flock -w 3600 7 || die "image publication lock busy"
[ -e "$rel" ] && die "$rel appeared meanwhile"
for t in "${staged[@]}"; do
  img="$(basename "$t")"
  if [ -e "$IMAGES/$img" ]; then continue; fi
  chmod a-w "$t"; mv -n "$t" "$IMAGES/$img"; [ ! -e "$t" ] || die "could not publish $img"
done
verify_release_images "$work" || die "installed images do not match the release"
# Disarm the staging cleanup BEFORE the rename and never delete the staging path afterwards: once mv frees that name, another
# promotion may reserve it, and even a "failed" mv may have completed the rename before being killed. A failed or interrupted
# rename can therefore leave a hidden .promote-* directory behind; only remove those when no promotion is running.
stage="$work"; work=""
mv -T "$stage" "$rel" || die "mv of the staged release failed; the release may already be in place at $rel - check it before retrying"
echo "promoted $name into $RELEASES (tree and images verified)"
