#!/usr/bin/env bash
# Always create a new cluster. No DSN, host, database or existing PGDATA input.
set -euo pipefail
repo=$(cd "$(dirname "$0")/../../.." && pwd)
bin=$(pg_config --bindir)
for tool in initdb pg_ctl psql createdb pg_controldata; do
    test -x "$bin/$tool" || { echo "Missing $bin/$tool" >&2; exit 1; }
done
umask 077
work=$(mktemp -d /tmp/sobio-hh.XXXXXXXX)
work=$(cd "$work" && pwd -P)
data="$work/data"
pg=(env -i "PATH=$bin:/usr/bin:/bin" LC_ALL=C "PGPASSFILE=$work/pgpass"
    "PGHOST=$work" PGPORT=5432 PGUSER=sobio_test_admin)
cleanup() {
    if [[ -f "$data/postmaster.pid" ]]; then
        "${pg[@]}" pg_ctl -D "$data" -m fast -w stop || return 1
    fi
    rm -rf -- "$work"
}
trap cleanup EXIT
"${pg[@]}" initdb -D "$data" -U sobio_test_admin --locale=C -E UTF8 \
    --auth-local=trust --auth-host=reject > "$work/init.log"
if ! "${pg[@]}" pg_ctl -D "$data" -l "$work/server.log" -w start \
    -o "-c listen_addresses='' -c unix_socket_directories=$work -c unix_socket_permissions=0700 -c cluster_name=sobio_disposable_isolation"; then
    cat "$work/server.log" >&2
    exit 1
fi
"${pg[@]}" createdb --maintenance-db=postgres sobio_isolation_test
system_id=$("${pg[@]}" pg_controldata "$data" | awk '/Database system identifier:/ {print $NF}')
psql=("${pg[@]}" psql -X -q -v ON_ERROR_STOP=1 -d sobio_isolation_test
    -v "expected_data=$data" -v "expected_system_id=$system_id")
tests="$repo/backend/tests/postgres"
up="$repo/backend/db/migrations/0001_household_scope.sql"
down="$repo/backend/db/rollback/0001_household_scope.sql"
"${psql[@]}" -Atc 'SHOW server_version'
if "${psql[@]}" -v expected_system_id=invalid -f "$tests/guard_disposable.sql" \
    > "$work/guard.log" 2>&1; then
    echo 'Disposable-target guard accepted a different system identifier' >&2
    exit 1
fi
grep -q 'Expected a new disposable local test cluster' "$work/guard.log"
"${psql[@]}" -f "$tests/auth_fixture.sql"
apply_migration() {
    "${psql[@]}" -f "$tests/guard_disposable.sql" \
        -c '\connect sobio_isolation_test sobio_test_migrator' -f "$up"
}
apply_migration
"${psql[@]}" -f "$tests/household_scope.sql"
"${psql[@]}" -f "$tests/guard_disposable.sql" -f "$down"
empty=$("${psql[@]}" -Atc "SELECT to_regnamespace('sobio') IS NULL
    AND to_regnamespace('sobio_api') IS NULL AND to_regrole('sobio_membership_reader') IS NULL
    AND to_regprocedure('auth.uid()') IS NOT NULL AND to_regrole('authenticated') IS NOT NULL")
[[ "$empty" == t ]] || { echo 'Incomplete rollback' >&2; exit 1; }
apply_migration
"${psql[@]}" -f "$tests/household_scope.sql"
tables=$("${psql[@]}" -Atc "SELECT count(*) FROM pg_tables WHERE schemaname='sobio'")
[[ "$tables" == 4 ]] || { echo 'Incomplete reapplication' >&2; exit 1; }
echo 'PASS household isolation, rollback and reapply (simulated Auth)'

planner_up="$repo/backend/db/migrations/0002_personal_planner.sql"
planner_down="$repo/backend/db/rollback/0002_personal_planner.sql"
for pass in 1 2; do
    "${psql[@]}" -f "$tests/guard_disposable.sql" \
        -c '\connect sobio_isolation_test sobio_test_migrator' -f "$planner_up"
    "${psql[@]}" -f "$tests/personal_planner.sql"
    if [[ "$pass" == 1 ]]; then
        "${psql[@]}" -f "$planner_down"
    fi
done
echo 'PASS personal planner, rollback and reapply (simulated Auth)'

# Seed a scalar savings revision as it existed before the upgrade.
"${psql[@]}" -f "$tests/guard_disposable.sql" -c "INSERT INTO sobio.plans(household_id,month,version,income,savings,actor)
    VALUES ('aaaaaaaa-0000-4000-8000-000000000001','2025-01-01',1,2000,123.45,'00000000-0000-4000-8000-000000000001')"
"${psql[@]}" -f "$tests/guard_disposable.sql" -c '\connect sobio_isolation_test sobio_test_migrator' \
    -f "$repo/backend/db/migrations/0003_guided_planner.sql"
"${psql[@]}" -f "$tests/guided_planner.sql"

"${psql[@]}" -v before_upgrade=true -f "$tests/split_purchases.sql"
"${psql[@]}" -f "$tests/guard_disposable.sql" -c '\connect sobio_isolation_test sobio_test_migrator' \
    -f "$repo/backend/db/migrations/0004_split_purchases.sql"
"${psql[@]}" -v before_upgrade=false -f "$tests/split_purchases.sql"

"${psql[@]}" -f "$tests/guard_disposable.sql" -c '\connect sobio_isolation_test sobio_test_migrator' \
    -f "$repo/backend/db/migrations/0005_recurring_expenses.sql"
"${psql[@]}" -f "$tests/recurring_expenses.sql"
