#!/usr/bin/env python3
"""Exit 0 iff NEW yarn.lock (Yarn Berry format) only PRUNES OLD: every entry of NEW exists in OLD with a byte-identical body (same version,
resolution, checksum, dependencies, line endings) and no descriptor that OLD did not list; __metadata is identical; no descriptor is
repeated. Unused entries/descriptors may disappear (Yarn drops them on install when the committed lockfile carries leftovers); nothing may be
added, re-resolved or upgraded. Prints the dropped descriptors for the build log.
Usage: yarn-lock-pruned.py OLD NEW"""
import sys


def entries(path, raw):
    out = {}
    for block in raw.split(b"\n\n"):
        lines = block.split(b"\n")
        while lines and (not lines[0].strip() or lines[0].startswith(b"#")):
            lines.pop(0)
        if not lines:
            continue
        header, body = lines[0], b"\n".join(lines[1:])        # body kept as raw bytes (CR included)
        if body.endswith(b"\n"):                               # the file's final LF belongs to whichever entry is last
            body = body[:-1]
        h = header.decode("utf-8")
        if not h.endswith(":") or h.startswith(" "):
            sys.exit(f"{path}: unexpected block header {h!r}")
        parts = [d.strip().strip('"') for d in h[:-1].strip('"').split(",")]
        if len(parts) != len(set(parts)):
            sys.exit(f"{path}: repeated descriptor in {h}")
        descriptors = frozenset(parts)
        if any(descriptors & seen for seen in out):
            sys.exit(f"{path}: a descriptor appears in more than one entry ({h})")
        out[descriptors] = body
    return out


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    raw_old, raw_new = (open(p, "rb").read() for p in sys.argv[1:3])     # each read once (the paths may be pipes)
    if raw_old.endswith(b"\n") != raw_new.endswith(b"\n"):
        sys.exit("yarn.lock: the final newline changed")
    old, new = entries(sys.argv[1], raw_old), entries(sys.argv[2], raw_new)
    meta = frozenset({"__metadata"})
    if meta not in old or new.get(meta) != old[meta]:
        sys.exit("yarn.lock: the __metadata entry is missing or changed")
    if len(new) < 2:
        sys.exit("yarn.lock: the new lockfile is empty")
    problems, used = [], set()
    for d, body in new.items():
        match = [o for o in old if d <= o and old[o] == body and o not in used]
        if match:
            used.add(match[0])                                     # an old entry may back at most one new entry
        else:
            problems.append(", ".join(sorted(d)))
    if problems:
        print("yarn.lock changed beyond pruning (added or re-resolved entries):", file=sys.stderr)
        for p in problems[:20]:
            print("  " + p, file=sys.stderr)
        sys.exit(1)
    kept = set().union(*new.keys())
    pruned = sorted(d for o in old for d in o if d not in kept)
    print(f"yarn.lock: {len(old) - len(new)} unused entr(y/ies) pruned by yarn, nothing added or re-resolved; dropped descriptors:")
    for d in pruned:
        print("  - " + d)


if __name__ == "__main__":
    main()
