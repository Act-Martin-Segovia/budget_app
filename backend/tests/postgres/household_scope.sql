\set ON_ERROR_STOP on
\ir guard_disposable.sql
\set owner '00000000-0000-4000-8000-000000000001'
\set dual '00000000-0000-4000-8000-000000000003'
\set home_a 'aaaaaaaa-0000-4000-8000-000000000001'
\set home_b 'bbbbbbbb-0000-4000-8000-000000000002'
\set cat_a 'cccccccc-0000-4000-8000-000000000001'
\set cat_b 'cccccccc-0000-4000-8000-000000000002'
\set editor '00000000-0000-4000-8000-000000000002'
INSERT INTO sobio.households (id, name) VALUES (:'home_a','A'), (:'home_b','B');
INSERT INTO sobio.household_members VALUES
    (:'home_a','00000000-0000-4000-8000-000000000001','owner',NULL),
    (:'home_a',:'editor','editor',NULL),
    (:'home_a','00000000-0000-4000-8000-000000000003','viewer',NULL),
    (:'home_b','00000000-0000-4000-8000-000000000003','owner',NULL);
INSERT INTO sobio.categories (household_id,id,name) VALUES (:'home_b',:'cat_b','Private');
INSERT INTO sobio.subcategories (household_id,category_id,name) VALUES (:'home_b',:'cat_b','Private');

\connect sobio_isolation_test sobio_test_request
\o /dev/null
CREATE FUNCTION pg_temp.require(ok boolean, description text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    IF ok IS DISTINCT FROM true THEN RAISE EXCEPTION 'FAILED: %', description; END IF;
END $$;
CREATE FUNCTION pg_temp.expect_error(statement text, state text) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    BEGIN
        EXECUTE statement;
    EXCEPTION WHEN OTHERS THEN
        IF SQLSTATE = state THEN RETURN; END IF;
        RAISE;
    END;
    RAISE EXCEPTION 'Expected SQLSTATE % for %', state, statement;
END $$;
-- Simulate the pre-verified claims and lower-case headers installed by PostgREST.
CREATE FUNCTION pg_temp.request_context(subject uuid, household uuid, guest boolean DEFAULT false)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
    PERFORM set_config('request.jwt.claims', jsonb_build_object(
        'sub',subject,'role','authenticated','is_anonymous',guest,
        'user_metadata',jsonb_build_object('member_role','owner'))::text, true);
    PERFORM set_config('request.headers',
        jsonb_build_object('x-sobio-household',household)::text, true);
END $$;
SELECT pg_backend_pid() AS pool_pid \gset
SET ROLE anon;
SELECT pg_temp.require(NOT has_schema_privilege(current_user,'sobio','USAGE')
    AND NOT has_schema_privilege(current_user,'sobio_api','USAGE'), 'anonymous ACLs');
SELECT pg_temp.expect_error(format('SELECT * FROM sobio_api.list_categories(%L)', :'home_a'), '42501');
RESET ROLE;

-- One shared, restricted effective role for every user, selected only once.
SET ROLE authenticated;
SELECT pg_temp.require(current_user='authenticated' AND session_user='sobio_test_request'
    AND NOT pg_has_role(session_user,'sobio_membership_reader','SET')
    AND NOT pg_has_role(session_user,'service_role','SET')
    AND NOT pg_has_role(session_user,'sobio_test_migrator','SET')
    AND NOT EXISTS (SELECT FROM pg_roles WHERE rolname IN
        (current_user,session_user,'sobio_membership_reader','sobio_test_migrator')
        AND (rolsuper OR rolbypassrls))
    AND NOT EXISTS (SELECT FROM pg_class WHERE relnamespace='sobio'::regnamespace
        AND relkind='r' AND (NOT relrowsecurity OR NOT relforcerowsecurity
            OR pg_has_role(current_user,relowner,'USAGE'))), 'restricted runtime and forced RLS');
SELECT pg_temp.require((SELECT count(*)=1 AND bool_and(NOT prosecdef)
    FROM pg_proc WHERE pronamespace='sobio_api'::regnamespace)
    AND NOT has_schema_privilege('authenticated','sobio_api','CREATE')
    AND NOT has_schema_privilege('sobio_membership_reader','sobio','CREATE')
    AND NOT pg_has_role('sobio_test_migrator','sobio_membership_reader','SET')
    AND NOT has_table_privilege('authenticated','sobio.categories','TRUNCATE'),
    'only one invoker RPC; temporary owner-transfer permissions removed');

BEGIN;
SELECT pg_temp.request_context(NULL, :'home_a');
SELECT pg_temp.require(auth.uid() IS NULL AND NOT EXISTS (SELECT FROM sobio.households)
    AND NOT EXISTS (SELECT FROM sobio.household_members), 'null identity denied');
SELECT pg_temp.expect_error(format('SELECT * FROM sobio_api.list_categories(%L)', :'home_a'), '42501');
SELECT pg_temp.request_context(:'editor', :'home_a', true);
SELECT pg_temp.expect_error(format('SELECT * FROM sobio_api.list_categories(%L)', :'home_a'), '42501');
SELECT pg_temp.request_context(:'editor', :'home_a');
SELECT pg_temp.require((SELECT count(*)=1 FROM sobio.households)
    AND (SELECT count(*)=1 FROM sobio.household_members)
    AND NOT EXISTS (SELECT FROM sobio.categories), 'editor sees only A and own membership');
INSERT INTO sobio.categories (household_id,id,name) VALUES (:'home_a',:'cat_a','Groceries');
INSERT INTO sobio.subcategories (household_id,category_id,name) VALUES (:'home_a',:'cat_a','Fruit');
SELECT pg_temp.expect_error(format('INSERT INTO sobio.subcategories (household_id,category_id,name)
    VALUES (%L,%L,''Foreign parent'')', :'home_a', :'cat_b'), '23503');
SELECT pg_temp.expect_error(format('INSERT INTO sobio.categories (household_id,name)
    VALUES (%L,''Foreign'')', :'home_b'), '42501');
SELECT pg_temp.expect_error(format('INSERT INTO sobio.categories (household_id,name)
    VALUES (%L,'' groceries '')', :'home_a'), '23505');
WITH changed AS (UPDATE sobio.household_members SET member_role='owner'
    WHERE user_id=:'editor' RETURNING 1)
SELECT pg_temp.require(count(*)=0, 'editor cannot promote self') FROM changed;
SELECT pg_temp.expect_error(format('INSERT INTO sobio.household_members VALUES (%L,%L,''owner'',NULL)',
    :'home_a', :'dual'), '42501');
UPDATE sobio.categories SET archived=true WHERE id=:'cat_a';
SELECT pg_temp.require((SELECT archived FROM sobio_api.list_categories(:'home_a') WHERE id=:'cat_a')
    AND (SELECT count(*)=1 FROM sobio.subcategories), 'archival preserves history');
SELECT pg_temp.request_context(:'editor', :'home_b');
SELECT pg_temp.require(NOT EXISTS (SELECT FROM sobio.categories)
    AND NOT EXISTS (SELECT FROM sobio.subcategories), 'selector cannot authorize nonmember');
SELECT pg_temp.expect_error(format('SELECT * FROM sobio_api.list_categories(%L)', :'home_b'), '42501');
COMMIT;

SELECT pg_temp.require(pg_backend_pid()=:pool_pid AND auth.uid() IS NULL
    AND sobio.selected_household() IS NULL, 'commit clears both request settings');
BEGIN;
SELECT pg_temp.request_context(:'dual', :'home_a');
SELECT pg_temp.require((SELECT count(*)=1 AND bool_and(id=:'cat_a') FROM sobio.categories)
    AND (SELECT count(*)=1 AND bool_and(id=:'cat_a') FROM sobio_api.list_categories(:'home_a'))
    AND (SELECT count(*)=1 FROM sobio.household_members), 'dual member/viewer scoped to A');
SELECT pg_temp.expect_error(format('SELECT * FROM sobio_api.list_categories(%L)', :'home_b'), '42501');
SELECT pg_temp.expect_error('SELECT * FROM sobio_api.list_categories(NULL)', '42501');
SELECT pg_temp.expect_error(format('INSERT INTO sobio.categories (household_id,name)
    VALUES (%L,''Forbidden'')', :'home_a'), '42501');
SELECT pg_temp.expect_error(format('INSERT INTO sobio.subcategories (household_id,category_id,name)
    VALUES (%L,%L,''Forbidden'')', :'home_a', :'cat_a'), '42501');
WITH changed AS (UPDATE sobio.categories SET archived=false RETURNING 1)
SELECT pg_temp.require(count(*)=0, 'viewer cannot update either household with A selected') FROM changed;
WITH changed AS (UPDATE sobio.subcategories SET name='Forbidden' RETURNING 1)
SELECT pg_temp.require(count(*)=0, 'viewer cannot edit subcategories') FROM changed;
SELECT pg_temp.expect_error('DELETE FROM sobio.categories', '42501');
SELECT pg_temp.expect_error('DELETE FROM sobio.subcategories', '42501');
SELECT pg_temp.request_context(:'dual', :'home_b');
SELECT pg_temp.require((SELECT count(*)=1 AND bool_and(id=:'cat_b') FROM sobio_api.list_categories(:'home_b'))
    AND sobio.membership_role(:'home_b')='owner' AND sobio.membership_role(:'home_a') IS NULL,
    'same identity, only B visible with B selected');
SELECT set_config('request.headers','{}',true);
SELECT pg_temp.require(NOT EXISTS (SELECT FROM sobio.categories), 'missing scope returns no rows');
SELECT pg_temp.expect_error(format('SELECT * FROM sobio_api.list_categories(%L)', :'home_b'), '42501');
SELECT set_config('request.headers','{"x-sobio-household":"invalid-uuid"}',true);
SELECT pg_temp.expect_error('SELECT * FROM sobio.categories', '22P02');
SELECT pg_temp.expect_error(format('SELECT * FROM sobio_api.list_categories(%L)', :'home_b'), '22P02');
ROLLBACK;

SELECT pg_temp.require(pg_backend_pid()=:pool_pid AND auth.uid() IS NULL
    AND sobio.selected_household() IS NULL, 'rollback clears both request settings');
BEGIN;
SELECT pg_temp.request_context(:'owner', :'home_a');
SELECT pg_temp.require((SELECT count(*)=3 FROM sobio.household_members), 'owner roster');
WITH changed AS (UPDATE sobio.households SET name='Renamed' RETURNING 1)
SELECT pg_temp.require(count(*)=1, 'owner renames only selected household') FROM changed;
SELECT pg_temp.expect_error(format('UPDATE sobio.household_members SET member_role=''owner''
    WHERE user_id=%L', :'editor'), '42501');
WITH changed AS (UPDATE sobio.household_members SET revoked_at=now()
    WHERE user_id=:'editor' RETURNING 1)
SELECT pg_temp.require(count(*)=1, 'owner revokes editor') FROM changed;
COMMIT;
BEGIN;
SELECT pg_temp.request_context(:'editor', :'home_a');
SELECT pg_temp.require(NOT EXISTS (SELECT FROM sobio.households)
    AND NOT EXISTS (SELECT FROM sobio.household_members) AND NOT EXISTS (SELECT FROM sobio.categories)
    AND NOT EXISTS (SELECT FROM sobio.subcategories), 'same subject and scope after revocation');
SELECT pg_temp.expect_error(format('SELECT * FROM sobio_api.list_categories(%L)', :'home_a'), '42501');
SELECT pg_temp.expect_error(format('INSERT INTO sobio.categories (household_id,name)
    VALUES (%L,''Revoked'')', :'home_a'), '42501');
COMMIT;
\o
\echo PASS shared authenticated role, scoped invoker RPC, household permissions and revocation
