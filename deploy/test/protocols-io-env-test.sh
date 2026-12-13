#!/usr/bin/env bash
# Checks write_app_env's protocols.io wiring (deploy/bin/common.sh) in a throwaway root, with dummy secrets only (nothing is started,
# nothing leaves the machine). Usage: deploy/test/protocols-io-env-test.sh [APP_SIF]
# With APP_SIF (any app image), also launches `env` in it exactly like the kit (exec --cleanenv --containall --no-eval --env-file) to show
# the container sees the env file's value and never the caller's environment.
set -uo pipefail
KIT="$(cd "$(dirname "$0")/.." && pwd)"; SIF="${1:-}"
APPTAINER="$(command -v apptainer)" || { echo "apptainer not found"; exit 2; }
TMPROOT="$(mktemp -d)"; trap 'rm -rf "$TMPROOT"' EXIT
ROOT="$TMPROOT/obt-pio-root"; mkdir -p "$ROOT/config" "$ROOT/secrets" "$ROOT/run"; chmod 700 "$ROOT/secrets"
for s in db_password secret_key_base obt_ticket_secret obt_internal_secret smtp_password; do printf 'dummy-%s\n' "$s" > "$ROOT/secrets/$s"; done
cat > "$ROOT/config/deploy.env" <<EOF
APPTAINER_BIN=$APPTAINER
PUBLIC_HOST=pio-test.example.invalid
SMTP_ADDRESS=smtp.example.invalid
SMTP_DOMAIN=example.invalid
SMTP_USERNAME=u
MAIL_FROM=a@example.invalid
MAIL_REPLYTO=a@example.invalid
EOF
pass=0; fail=0
ok() { echo "ok   $1"; pass=$((pass + 1)); }
bad() { echo "FAIL $1"; fail=$((fail + 1)); }
# gen FLAG MODE OUT: write_app_env in a subshell (die exits only it); FLAG "unset" = no PROTOCOLS_IO_ENABLED line at all
gen() {
  ( unset PROTOCOLS_IO_ENABLED PROTOCOLS_IO_ACCESS_TOKEN
    export SCINOTE_ROOT="$ROOT"
    # shellcheck source=/dev/null
    . "$KIT/bin/common.sh"
    [ "$1" = unset ] || PROTOCOLS_IO_ENABLED="$1"
    write_app_env "$3" "$2" ) 2>"$TMPROOT/err"
}
has() { grep -q '^PROTOCOLS_IO_ACCESS_TOKEN=' "$1"; }

printf 'dummy-pio-token\n' > "$ROOT/secrets/protocols_io_token"
for m in web run jobs build; do
  rm -f "$ROOT/run/$m.env"
  if gen true $m "$ROOT/run/$m.env"; then
    case $m in
      web|run) has "$ROOT/run/$m.env" && grep -qx 'PROTOCOLS_IO_ACCESS_TOKEN="dummy-pio-token"' "$ROOT/run/$m.env" \
                 && ok "enabled: $m env has the token" || bad "enabled: $m env lacks the token" ;;
      *) has "$ROOT/run/$m.env" && bad "enabled: $m env has the token" || ok "enabled: $m env has no token" ;;
    esac
    [ "$(stat -c %a "$ROOT/run/$m.env")" = 600 ] && ok "$m env file is 0600" || bad "$m env file is not 0600"
  else bad "enabled: write_app_env $m failed: $(cat "$TMPROOT/err")"; fi
done
for f in false unset; do
  gen $f web "$ROOT/run/web-$f.env" && ! has "$ROOT/run/web-$f.env" && ok "flag $f: no token" || bad "flag $f: token present or failure"
done
# refused: each must fail, write no file, and say why
refused() {  # refused LABEL FLAG PATTERN
  rm -f "$ROOT/run/x.env"
  if gen "$2" web "$ROOT/run/x.env"; then bad "$1 accepted"
  elif [ -e "$ROOT/run/x.env" ]; then bad "$1 refused but an env file was written"
  elif ! grep -q -- "$3" "$TMPROOT/err"; then bad "$1 refused without the expected message: $(cat "$TMPROOT/err")"
  else ok "$1 refused, no file"; fi
}
refused "flag yes" yes 'must be true or false'
refused "empty flag" "" 'must be true or false'
printf 'line1\nline2\n' > "$ROOT/secrets/protocols_io_token"
refused "two-line token" true protocols_io_token
rm -f "$ROOT/secrets/protocols_io_token"
refused "missing token" true protocols_io_token
gen true jobs "$ROOT/run/jobs2.env" && ok "missing token: jobs still starts (never needs it)" || bad "missing token blocks jobs"
gen false web "$ROOT/run/web-off.env" && ok "missing token: disabled web starts" || bad "missing token blocks disabled web"

# Apptainer's own injection variables (APPTAINERENV_*, SINGULARITYENV_*) exported by an operator shell are dropped by common.sh
v="$( export APPTAINERENV_PROTOCOLS_IO_ACCESS_TOKEN=leak SINGULARITYENV_PROTOCOLS_IO_ACCESS_TOKEN=leak SCINOTE_ROOT="$ROOT"
      # shellcheck source=/dev/null
      . "$KIT/bin/common.sh"; compgen -e | grep -E '^(APPTAINER|SINGULARITY)ENV_' || true )"
[ -z "$v" ] && ok "APPTAINERENV_/SINGULARITYENV_ injections dropped by common.sh" || bad "injection variables survive: $v"

if [ -n "$SIF" ]; then
  printf 'dummy-pio-token\n' > "$ROOT/secrets/protocols_io_token"
  # fresh(): regenerate an env file from scratch; a failed generation fails the check (never a stale file)
  fresh() { rm -f "$3"; gen "$1" "$2" "$3" && [ -s "$3" ] || { bad "generating $2 env ($1) failed: $(cat "$TMPROOT/err")"; return 1; }; }
  fresh true web "$ROOT/run/web.env"; fresh true jobs "$ROOT/run/jobs.env"
  # launch ENVFILE LABEL: sets V to the container's PROTOCOLS_IO_ACCESS_TOKEN line; a launch that fails or prints no RAILS_ENV fails
  launch() {
    local out
    if ! out="$(PROTOCOLS_IO_ACCESS_TOKEN=host-leak "$APPTAINER" exec --cleanenv --containall --no-eval --no-mount hostfs \
          --env-file "$1" "$SIF" env 2>/dev/null)" || ! grep -qx 'RAILS_ENV=production' <<<"$out"; then
      bad "$2: container did not run"; return 1
    fi
    V="$(grep '^PROTOCOLS_IO_ACCESS_TOKEN=' <<<"$out" || true)"
  }
  launch "$ROOT/run/web.env" "launch web" && { [ "$V" = PROTOCOLS_IO_ACCESS_TOKEN=dummy-pio-token ] \
    && ok "launch web: container sees the file's token" || bad "launch web: got '$V'"; }
  fresh true run "$ROOT/run/run.env" && launch "$ROOT/run/run.env" "launch run" && { [ "$V" = PROTOCOLS_IO_ACCESS_TOKEN=dummy-pio-token ] \
    && ok "launch run (operator commands, the check): container sees the file's token" || bad "launch run: got '$V'"; }
  launch "$ROOT/run/jobs.env" "launch jobs" && { [ -z "$V" ] && ok "launch jobs: no token, caller's value not inherited" \
    || bad "launch jobs: got '$V'"; }
  fresh false web "$ROOT/run/web.env" && launch "$ROOT/run/web.env" "launch web disabled" && { [ -z "$V" ] && ok "launch web after disabling: no token" \
    || bad "launch web after disabling: got '$V'"; }
  # the kit's own launch: prefixed injections exported by the operator, common.sh sourced, the kit's AX flags; disabled web and jobs
  # must still see no token
  for envf in web jobs; do
    v="$( export APPTAINERENV_PROTOCOLS_IO_ACCESS_TOKEN=leak SINGULARITYENV_PROTOCOLS_IO_ACCESS_TOKEN=leak SCINOTE_ROOT="$ROOT"
          # shellcheck source=/dev/null
          . "$KIT/bin/common.sh"
          out="$("$APPTAINER_BIN" "${AX[@]}" --env-file "$ROOT/run/$envf.env" "$SIF" env 2>/dev/null)" || { echo LAUNCH_FAILED; exit 0; }
          grep -qx 'RAILS_ENV=production' <<<"$out" || { echo LAUNCH_FAILED; exit 0; }
          grep '^PROTOCOLS_IO_ACCESS_TOKEN=' <<<"$out" || true )"
    [ -z "$v" ] && ok "kit launch ($envf, prefixed injections exported): no token" || bad "kit launch ($envf): got '$v'"
  done
fi
echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
