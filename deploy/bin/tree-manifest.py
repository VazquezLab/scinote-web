#!/usr/bin/env python3
"""Manifest of a release tree: every file, directory and symlink with its mode (and sha256 / link target).

Usage: tree-manifest.py write DIR    writes DIR/RELEASE.files (the manifest excludes itself)
       tree-manifest.py verify DIR   recomputes and compares with DIR/RELEASE.files; exit 1 and a short diff on any difference
Line format: TYPE MODE DATA PATH   TYPE f|d|l, MODE octal permission bits, DATA sha256 (f) | - (d) | hex of the link target (l);
PATH relative to DIR, last on the line (it may contain spaces; names with newlines are refused).
"""
import hashlib
import os
import stat
import sys

NAME = "RELEASE.files"


def contained(root, rel):
    """Resolve rel (relative to root) one component at a time, following links; False as soon as the walk leaves root."""
    stack = []
    pending = [p for p in rel.split("/") if p not in ("", ".")]
    hops = 0
    while pending:
        part = pending.pop(0)
        if part == "..":
            if not stack:
                return False
            stack.pop()
            continue
        stack.append(part)
        path = os.path.join(root, *stack)
        if os.path.islink(path):
            hops += 1
            if hops > 40:
                return False
            target = os.readlink(path)
            if os.path.isabs(target):
                return False
            stack.pop()
            pending = [p for p in target.split("/") if p not in ("", ".")] + pending
    return True


def walk_error(err):
    sys.exit(f"cannot scan {err.filename}: {err.strerror}")


def entries(root, require_readonly=False):
    out = []
    root_real = os.path.realpath(root)
    for dirpath, dirnames, filenames in os.walk(root, followlinks=False, onerror=walk_error):
        dirnames.sort()
        rel_dir = os.path.relpath(dirpath, root)
        for name in sorted(dirnames) + sorted(filenames):
            path = os.path.join(dirpath, name)
            rel = os.path.normpath(os.path.join(rel_dir, name))
            if rel == NAME:
                continue
            if "\n" in rel or "\r" in rel:
                sys.exit(f"refusing a file name with a newline: {rel!r}")
            st = os.lstat(path)
            mode = "%o" % stat.S_IMODE(st.st_mode)
            if require_readonly and not stat.S_ISLNK(st.st_mode) and st.st_mode & 0o222:
                sys.exit(f"{rel} is writable; a release must be read-only")
            if stat.S_ISLNK(st.st_mode):
                target = os.readlink(path)
                # every step of the resolution must stay inside the root (a target may not leave and re-enter it)
                if os.path.isabs(target) or not contained(root, rel):
                    sys.exit(f"refusing a symlink that leaves the tree: {rel} -> {target}")
                out.append(f"l {mode} {os.readlink(path).encode('utf-8', 'surrogateescape').hex()} {rel}")
            elif stat.S_ISDIR(st.st_mode):
                out.append(f"d {mode} - {rel}")
            elif stat.S_ISREG(st.st_mode):
                h = hashlib.sha256()
                with open(path, "rb") as fh:
                    for chunk in iter(lambda: fh.read(1 << 20), b""):
                        h.update(chunk)
                out.append(f"f {mode} {h.hexdigest()} {rel}")
            else:
                sys.exit(f"refusing a special file: {rel}")
    return out


def main():
    if len(sys.argv) != 3 or sys.argv[1] not in ("write", "verify"):
        sys.exit(__doc__)
    root = sys.argv[2]
    lines = entries(root, require_readonly=(sys.argv[1] == "verify"))
    target = os.path.join(root, NAME)
    if sys.argv[1] == "write":
        if os.path.lexists(target):
            sys.exit(f"{target} already exists")
        with open(target, "w", encoding="utf-8", errors="surrogateescape") as fh:
            fh.write("\n".join(lines) + "\n")
        print(f"{len(lines)} entries")
        return
    # the frozen release: root and manifest read-only, the manifest a regular file (not a link)
    for path in (root, target):
        st = os.lstat(path) if os.path.lexists(path) else None
        if st is None:
            sys.exit(f"missing {path}")
        if st.st_mode & 0o222:
            sys.exit(f"{path} is writable; a release must be read-only")
    if not stat.S_ISREG(os.lstat(target).st_mode):
        sys.exit(f"{target} is not a regular file")
    try:
        with open(target, encoding="utf-8", errors="surrogateescape") as fh:
            want = fh.read().split("\n")
            if want and want[-1] == "":
                want.pop()
    except OSError as e:
        sys.exit(f"cannot read {target}: {e}")
    if want == lines:
        print(f"tree OK ({len(lines)} entries)")
        return
    have_by_path = {l.split(" ", 3)[3]: l for l in lines}
    want_by_path = {l.split(" ", 3)[3]: l for l in want}
    diffs = []
    for p in sorted(set(have_by_path) | set(want_by_path)):
        a, b = want_by_path.get(p), have_by_path.get(p)
        if a != b:
            diffs.append(f"  {'missing' if b is None else 'extra' if a is None else 'changed'}: {p}")
    print(f"tree MISMATCH in {root} ({len(diffs)} entries):", file=sys.stderr)
    print("\n".join(diffs[:40]), file=sys.stderr)
    sys.exit(1)


if __name__ == "__main__":
    main()
