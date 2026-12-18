#!/usr/bin/env bash
# Derive the LOCAL branch `prod` from a source ref (default: dev) as ONE new commit on top of prod:
# the source tree minus tests, test data and samples, checked mechanically. Nothing is pushed.
#
# Usage:  deploy/make-prod.sh [source-ref]     (run from inside the scinote-web repository)
#         deploy/make-prod.sh --check COMMIT  is COMMIT exactly what this script would release? (pre-push hook)
#   DRY_RUN=1 make-prod.sh dev                 build and check the tree, print what would change; no commit, no branch update
#                                              (git may still store the trimmed tree object in the repository)
#
# This is a GUARD, not a proof that the tree holds no data: it blocks known data shapes and unknown top-level
# directories, and prints every file added since the previous prod so a human reviews the delta before pushing.
# Commit identity comes from the environment (GIT_AUTHOR_*/GIT_COMMITTER_*); the script refuses to run without it so a
# default email can never reach the public fork. The commit is created with `git commit-tree` and is UNSIGNED
# (commit-tree ignores commit.gpgSign in older Git; signing is currently off by decision).
set -euo pipefail

CHECK=0; if [ "${1:-}" = --check ]; then CHECK=1; shift; : "${1:?--check needs a commit}"; fi
SRC="${1:-dev}"
if [ "$CHECK" = 0 ]; then
: "${GIT_AUTHOR_NAME:?set GIT_AUTHOR_NAME}" "${GIT_AUTHOR_EMAIL:?set GIT_AUTHOR_EMAIL}"
: "${GIT_COMMITTER_NAME:?set GIT_COMMITTER_NAME}" "${GIT_COMMITTER_EMAIL:?set GIT_COMMITTER_EMAIL}"
export GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL
fi

# Removed from prod: all tests and test data (upstream and the add-on's own), test tooling, upstream sample material.
# prod keeps only what is needed to build and host SciNote.
EXCLUDE=(
  spec features test
  addons/openbench_task_layout/spec addons/openbench_task_layout/test addons/openbench_task_layout/sync/test
  deploy/test                   # the kit's own unit tests (run on dev)
  .rspec Dockerfile.test docker-compose.test.yml
  app/assets/templates          # upstream "SciNote Examples" sample experiments and their spreadsheets
  db/load_users_template.yml    # sample teams/users with a sample password (not referenced by code)
  .yarn/install-state.gz        # generated yarn install state committed by an upstream bump; `yarn install` recreates it
)

top="$(git rev-parse --show-toplevel)"; cd "$top"
src_sha="$(git rev-parse --verify --end-of-options "$SRC^{commit}")" || { echo "make-prod: unknown ref $SRC" >&2; exit 1; }

# prod must be a plain branch, not checked out anywhere (updating a checked-out branch would desync its worktree)
if git symbolic-ref -q refs/heads/prod >/dev/null 2>&1; then echo "make-prod: refs/heads/prod is a symbolic ref; refusing" >&2; exit 1; fi
if [ "$CHECK" = 0 ] && git worktree list --porcelain | grep -qx 'branch refs/heads/prod'; then echo "make-prod: prod is checked out in a worktree; switch away first" >&2; exit 1; fi
old="$(git rev-parse -q --verify refs/heads/prod^{commit} 2>/dev/null || true)"

# Build the trimmed tree in a throwaway index: no checkout, no hooks, no filters, no worktree to clean up.
idx="$(mktemp -u "${TMPDIR:-/tmp}/make-prod-index.XXXXXX")"; trap 'rm -f "$idx"' EXIT
export GIT_INDEX_FILE="$idx"
git read-tree "$src_sha"
git rm -rqf --cached --ignore-unmatch -- "${EXCLUDE[@]}"

# ---- checks, on the staged objects (NUL-delimited, no filename quoting issues) ----
python3 -I - "$old" <<'PY'
import os, re, subprocess, sys

def run(*a, inp=None):
    return subprocess.run(a, check=True, capture_output=True, input=inp).stdout

ALLOW_TOP_DIRS = {"app", "addons", "bin", "config", "data", "db", "deploy", "docs", "lib", "log", "public", "script", "storage", "tmp", "vendor"}
ALLOW_EXACT = {"db/structure.sql", "db/cable_structure.sql"}
# exact blank report assets the PDF generator needs (reviewed); every other file with a denied extension is refused
ALLOW_EXACT |= {f"app/assets/report_templates/{n}" for n in (
    "A4_landscape_empty_page.pdf", "A4_portrait_empty_page.pdf", "letter_landscape_empty_page.pdf", "letter_portrait_empty_page.pdf")}
DENY_EXT = re.compile(r"\.(sql|dump|bak|backup|sqlite3?|db|csv|tsv|xlsx?|ods|docx?|pdf|zip|tar|t?gz|bz2|xz|7z|rar|sif|pem|key|p12|env|log)$", re.I)
DENY_NAME = {".env", "production.env", "config/application.yml", "config/master.key"}
RUNTIME_DIRS = ("storage/", "data/", "tmp/", "log/", "public/uploads/", "public/system/")
TESTLIKE = re.compile(
    r"(^|/)(spec|specs|test|tests|__tests__|__mocks__|fixtures|features|cypress|e2e)(/|$)"
    r"|[._-](spec|test)\.(rb|py|[cm]?[jt]sx?)$|(^|/)[a-z_]*fixtures[a-z_]*\.(rb|js|mjs|json|ya?ml)$"
    r"|(^|/)(\.rspec|Dockerfile\.test|docker-compose\.test\.yml)$", re.I)
SAMPLE = re.compile(r"(^|/)(load_users_template|sample[_-]?data|seed[_-]?data)[^/]*$", re.I)
MAX = 5 * 1024 * 1024

raw = run("git", "ls-files", "-s", "-z").split(b"\0")
entries = []
for rec in raw:
    if not rec:
        continue
    meta, path = rec.split(b"\t", 1)
    mode, oid, _stage = meta.decode().split()
    entries.append((mode, oid, path.decode("utf-8", "surrogateescape")))

fail = []
sizes = {}
if entries:
    out = run("git", "cat-file", "--batch-check=%(objectname) %(objecttype) %(objectsize)",
              inp="".join(o + "\n" for _, o, _ in entries).encode()).decode().splitlines()
    for line in out:
        oid, typ, size = line.split()
        sizes[oid] = int(size)

for mode, oid, path in entries:
    if any(c in path for c in "\n\r\t\0") or not path.isprintable():
        fail.append(f"unusual file name: {path!r}")
    if mode in ("120000", "160000"):
        fail.append(f"symlink or gitlink (review by hand): {path}")
    top = path.split("/", 1)[0]
    if "/" in path and top not in ALLOW_TOP_DIRS:
        fail.append(f"unknown top-level directory (add deliberately to ALLOW_TOP_DIRS): {path}")
    if path.startswith(RUNTIME_DIRS):
        if not (os.path.basename(path) == ".keep" and sizes[oid] == 0):
            fail.append(f"runtime-data path must be an empty .keep: {path}")
        continue
    if path in DENY_NAME or os.path.basename(path) in {".env", "production.env"}:
        fail.append(f"forbidden file: {path}")
    if TESTLIKE.search(path):
        fail.append(f"test file: {path}")
    if SAMPLE.search(path):
        fail.append(f"sample-data file: {path}")
    if DENY_EXT.search(path) and path not in ALLOW_EXACT:
        fail.append(f"forbidden file type: {path}")
    if sizes[oid] > MAX:
        fail.append(f"oversized ({sizes[oid]} bytes): {path}")
if any(p == ".gitmodules" for _, _, p in entries):
    fail.append(".gitmodules present")

# required in every prod tree (licences and notices must ship with the code)
paths = {p for _, _, p in entries}
REQUIRED = ["LICENSE.txt", "addons/openbench_task_layout/THIRD_PARTY_NOTICES.md"]
for r in REQUIRED:
    if r not in paths:
        fail.append(f"required file missing: {r}")
if not any(re.fullmatch(r"public/images/twemoji/LICENSE[^/]*", p) for p in paths):
    fail.append("required file missing: public/images/twemoji/LICENSE*")

if fail:
    for f in fail:
        print("FORBIDDEN:", f, file=sys.stderr)
    print(f"make-prod: {len(fail)} check failure(s); prod not updated", file=sys.stderr)
    sys.exit(2)

# review delta: files added since the previous prod
old = sys.argv[1]
if old:
    d = run("git", "diff", "--cached", "--name-status", "--no-renames", "-z", old).split(b"\0")
    changes = [(d[i].decode(), d[i + 1].decode("utf-8", "surrogateescape")) for i in range(0, len(d) - 1, 2)]
    print(f"make-prod: {len(changes)} file(s) changed since the previous prod" + (":" if changes else ""))
    for st, p in changes:
        print(f"  {st}", p)
    if os.environ.get("DRY_RUN") != "1":
        print(f"make-prod: after the commit below, review the CONTENT before pushing (attributes ignored): "
              f"git diff --text --no-textconv --no-ext-diff {old[:12]} prod")
print(f"make-prod: checks passed on {len(entries)} files")
PY

tree="$(git write-tree)"
if [ "$CHECK" = 1 ]; then
  [ "$tree" = "$(git rev-parse "$src_sha^{tree}")" ] || { echo "FORBIDDEN: it contains files make-prod.sh removes (EXCLUDE)" >&2; exit 2; }
  exit 0
fi
if [ -n "$old" ] && [ "$(git rev-parse "$old^{tree}")" = "$tree" ]; then
  echo "make-prod: prod already has this tree. If only excluded files changed in $SRC, record $src_sha in the release notes."
  exit 0
fi
[ "${DRY_RUN:-0}" = 1 ] && { echo "DRY_RUN: source $src_sha; no commit created"; exit 0; }

parent_args=(); [ -n "$old" ] && parent_args=(-p "$old")
msg="Promote $SRC@${src_sha:0:12} to prod (code only: no data, tests or samples)

Source commit: $src_sha"
commit="$(git commit-tree "$tree" "${parent_args[@]}" -m "$msg")"
# compare-and-swap: fails if prod moved since we read it (an empty old value means "must not exist")
git update-ref -m "make-prod: promote $src_sha" refs/heads/prod "$commit" "${old:-}"
echo "make-prod: local branch prod -> $commit (unsigned)"
if [ -n "$old" ]; then review="git diff --text --no-textconv --no-ext-diff $old prod"; else review="git show --root --patch --text --no-textconv --no-ext-diff prod"; fi
echo "make-prod: NOT pushed. Review the content first: $review. Push is yours: git push origin prod"
