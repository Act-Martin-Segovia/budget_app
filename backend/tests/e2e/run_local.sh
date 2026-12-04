#!/usr/bin/env bash
# Start only a brand-new local stack. No hosted project config or existing DSN.
set -euo pipefail
umask 077
repo=$(cd "$(dirname "$0")/../../.." && pwd)
work=$(mktemp -d /tmp/sobio-mvp-stack.XXXXXXXX)
stack="test-$(basename "$work" | tr '[:upper:].' '[:lower:]-')"
mkdir -p "$work/supabase/migrations"
# Keep the personal stack's ports available even when it is already running.
sed -e 's/port = 54321/port = 55461/' -e 's/port = 54322/port = 55462/'     "$repo/supabase/config.toml" > "$work/private-api.toml"
# A brand-new database cannot serve sobio_api before its migration creates it.
# Rehearse this same ordering as the hosted rollout, entirely on loopback.
sed 's/schemas = \["sobio_api"\]/schemas = ["public"]/' "$work/private-api.toml" > "$work/supabase/config.toml"
export SUPABASE_EXPERIMENTAL_STACK=1 DO_NOT_TRACK=1
cli=(supabase --output-format json --workdir "$work" stack)
cleanup() {
    "${cli[@]}" stop --stack "$stack" >/dev/null
}
trap cleanup EXIT
# CLI status includes keys. Keep the output under the private temporary directory.
start_stack() {
    if ! "${cli[@]}" start --stack "$stack" --runtime native --eager \
        --exclude realtime,storage,functions,studio,mail,analytics,pooler >"$work/start.log" 2>&1; then
        echo "Local stack startup failed. Private log: $work/start.log" >&2
        exit 1
    fi
}
start_stack
cp -L "$repo"/supabase/migrations/*.sql "$work/supabase/migrations/"
supabase --workdir "$work" db push --stack "$stack" --skip-vault --dry-run
supabase --workdir "$work" db push --stack "$stack" --skip-vault
"${cli[@]}" stop --stack "$stack" >/dev/null
cp "$work/private-api.toml" "$work/supabase/config.toml"
start_stack
"${SOBIO_TEST_PYTHON:-$repo/.venv/bin/python}" "$repo/backend/tests/e2e/verify_local.py" "$work"
