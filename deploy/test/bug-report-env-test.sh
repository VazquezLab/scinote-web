#!/usr/bin/env bash
# Checks the kit's bug report wiring (deploy/bin/common.sh, backup.sh's snapshot step) in a throwaway root and HOME, with dummy secrets and
# stub apptainer / restic (nothing is started, nothing leaves the machine). Usage: deploy/test/bug-report-env-test.sh
set -uo pipefail
KIT="$(cd "$(dirname "$0")/.." && pwd)"
TMPROOT="$(mktemp -d)"; trap 'rm -rf "$TMPROOT"' EXIT
export HOME="$TMPROOT/home"; ROOT="$HOME/obt-bug-root"
mkdir -p "$ROOT/config" "$ROOT/secrets" "$ROOT/run" "$ROOT/images" "$ROOT/releases/r1"; chmod 700 "$ROOT/secrets"
for s in db_password secret_key_base obt_ticket_secret obt_internal_secret smtp_password; do printf 'dummy-%s\n' "$s" > "$ROOT/secrets/$s"; done
printf '#!/bin/sh\nprintf "%%s\\n" "$@"\n' > "$TMPROOT/apptainer"; chmod +x "$TMPROOT/apptainer"   # prints its arguments
: > "$ROOT/images/app.sif"; printf 'APP_IMAGE_FILE=app.sif\n' > "$ROOT/releases/r1/RELEASE"
cat > "$ROOT/config/deploy.env" <<CFG
APPTAINER_BIN=$TMPROOT/apptainer
SMTP_ADDRESS=smtp.example.invalid
SMTP_DOMAIN=example.invalid
SMTP_USERNAME=u
MAIL_FROM=a@example.invalid
MAIL_REPLYTO=a@example.invalid
CFG
pass=0; fail=0
ok() { echo "ok   $1"; pass=$((pass + 1)); }
bad() { echo "FAIL $1"; fail=$((fail + 1)); }
# kit CODE [VAR=VALUE...]: run CODE with common.sh sourced, in a subshell
kit() {
  local code="$1"; shift
  ( unset BUG_REPORT_DIR BUG_REPORT_REPO BUG_REPORTS_GITHUB_ENABLED; export SCINOTE_ROOT="$ROOT"
    # shellcheck source=/dev/null
    . "$KIT/bin/common.sh"
    for kv in "$@"; do printf -v "${kv%%=*}" '%s' "${kv#*=}"; done
    eval "$code" ) 2>"$TMPROOT/err"
}
env_of() { kit "write_app_env '$ROOT/run/$1.env' $1" "${@:2}"; }
has() { grep -q "^$2=" "$ROOT/run/$1.env"; }

printf 'dummy-bug-token\n' > "$ROOT/secrets/bug_report_token"
for m in web run jobs build; do
  rm -f "$ROOT/run/$m.env"
  env_of $m BUG_REPORTS_GITHUB_ENABLED=true || { bad "write_app_env $m: $(cat "$TMPROOT/err")"; continue; }
  if [ $m = web ]; then
    grep -qx 'OBT_BUG_REPORT_TOKEN="dummy-bug-token"' "$ROOT/run/web.env" && grep -qx 'OBT_BUG_REPORT_REPO="VazquezLab/scinote-web"' "$ROOT/run/web.env" \
      && ok "enabled: web env has token and repository" || bad "enabled: web env lacks token or repository"
  else has $m OBT_BUG_REPORT_TOKEN && bad "enabled: $m env has the token" || ok "enabled: $m env has no token"; fi
done
env_of web && ! has web OBT_BUG_REPORT_TOKEN && ok "default (off): no token" || bad "default: token present or failure"
rm -f "$ROOT/run/web.env"
env_of web BUG_REPORTS_GITHUB_ENABLED=yes && bad "flag 'yes' accepted" || { [ ! -e "$ROOT/run/web.env" ] && ok "flag 'yes' refused" || bad "flag 'yes' wrote a file"; }
rm -f "$ROOT/secrets/bug_report_token"
env_of web BUG_REPORTS_GITHUB_ENABLED=true && bad "missing token accepted" || ok "enabled without a token: refused"
env_of jobs BUG_REPORTS_GITHUB_ENABLED=true && ok "missing token: jobs still starts" || bad "missing token blocks jobs"

[ "$(kit 'echo "$BUG_REPORT_DIR"')" = "$HOME/obt-bug-root-bugs" ] && ok "default folder: \$HOME/<instance>-bugs" || bad "default folder"

args() { kit "${1} app_exec run '$ROOT/releases/r1' '$ROOT/run/web.env' true" "${@:2}"; }
out="$(args APP_EXEC_BUGS=1)"; d="$HOME/obt-bug-root-bugs"
grep -qx "$d:/bug-reports" <<<"$out" && grep -qx 'OBT_BUG_REPORT_DIR=/bug-reports' <<<"$out" && [ "$(stat -c %a "$d")" = 700 ] \
  && ok "web/exec: folder created 0700, mounted, variable set" || bad "web/exec: $out $(cat "$TMPROOT/err")"
out="$(args '')"
grep -q 'bug-reports\|OBT_BUG_REPORT' <<<"$out" && bad "jobs: folder mounted" || ok "without the flag (jobs): no mount, no variable"
: > "$TMPROOT/afile"; ln -s "$d" "$TMPROOT/alink"
for v in relative "$TMPROOT/a:b" "$TMPROOT/a,b" "$TMPROOT/afile" "$TMPROOT/alink"; do
  out="$(args APP_EXEC_BUGS=1 "BUG_REPORT_DIR=$v")"
  [ $? = 0 ] && ! grep -q 'bug-reports\|OBT_BUG_REPORT' <<<"$out" && grep -qx true <<<"$out" && grep -q 'WARNING' "$TMPROOT/err" \
    && ok "unusable folder '${v##*/}': warning, app still starts without it" || bad "unusable folder $v: $out"
done

# backup.sh's bug report step, run as written there, with a stub restic
step="$(sed -n '/^# bug reports (screenshots/,/^fi$/p' "$KIT/bin/backup.sh")"
[ -n "$step" ] || bad "backup step not found"
printf '%s\n' "$step" > "$TMPROOT/step.sh"
out="$(kit "restic_run() { echo \"\$@\"; }; . '$TMPROOT/step.sh'")"
grep -qF -- "backup --quiet --tag bugs,deploy-obt-bug-root --exclude .tmp-* --exclude .lock $d" <<<"$out" && ok "backup: separate tagged snapshot" || bad "backup: $out"
out="$(kit "restic_run() { return 3; }; . '$TMPROOT/step.sh'; echo went-on")"
grep -qx went-on <<<"$out" && grep -q 'WARNING' "$TMPROOT/err" && ok "backup: a failure only warns" || bad "backup failure: $out"
out="$(kit "restic_run() { echo CALLED; }; . '$TMPROOT/step.sh'" "BUG_REPORT_DIR=$TMPROOT/alink")"
[ -z "$out" ] && ok "backup: a symlinked folder is skipped" || bad "backup symlink: $out"

echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
