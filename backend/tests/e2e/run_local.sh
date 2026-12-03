#!/usr/bin/env bash
# Start only a brand-new local stack. No hosted project config or existing DSN.
set -euo pipefail
umask 077
repo=$(cd "$(dirname "$0")/../../.." && pwd)
work=$(mktemp -d /tmp/sobio-mvp-stack.XXXXXXXX)
stack="test-$(basename "$work" | tr '[:upper:].' '[:lower:]-')"
mkdir -p "$work/supabase/migrations"
# Keep the personal stack's ports available even when it is already running.
sed -e 's/port = 54321/port = 55461/' -e 's/port = 54322/port = 55462/'     "$repo/supabase/config.toml" > "$work/supabase/config.toml"
cp -L "$repo"/supabase/migrations/20261203*.sql "$work/supabase/migrations/"
export SUPABASE_EXPERIMENTAL_STACK=1 DO_NOT_TRACK=1
cli=(supabase --output-format json --workdir "$work" stack)
cleanup() {
    "${cli[@]}" stop --stack "$stack" >/dev/null
}
trap cleanup EXIT
# CLI status includes keys. Keep the output under the private temporary directory.
if ! "${cli[@]}" start --stack "$stack" --runtime native --eager \
    --exclude realtime,storage,functions,studio,mail,analytics,pooler >"$work/start.log" 2>&1; then
    echo "Local stack startup failed. Private log: $work/start.log" >&2
    exit 1
fi
cp -L "$repo"/supabase/migrations/20261204*.sql "$work/supabase/migrations/"
supabase --workdir "$work" migration up --stack "$stack"
"${SOBIO_TEST_PYTHON:-$repo/.venv/bin/python}" "$repo/backend/tests/e2e/verify_local.py" "$work"
