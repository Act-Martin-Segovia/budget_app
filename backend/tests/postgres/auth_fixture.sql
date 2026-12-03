\set ON_ERROR_STOP on
\ir guard_disposable.sql
-- Local contract stand-ins. These read test claims; they do not validate JWTs.
CREATE ROLE anon NOLOGIN;
CREATE ROLE authenticated NOLOGIN;
CREATE ROLE service_role NOLOGIN BYPASSRLS;
CREATE SCHEMA auth;
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$
    SELECT (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub')::uuid
$$;
CREATE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $$
    SELECT nullif(current_setting('request.jwt.claims', true), '')::jsonb
$$;

CREATE ROLE sobio_test_migrator LOGIN CREATEROLE NOSUPERUSER NOBYPASSRLS;
GRANT CREATE ON DATABASE sobio_isolation_test TO sobio_test_migrator;
GRANT USAGE ON SCHEMA auth TO authenticated, sobio_test_migrator;
-- Exercise removal of named platform grants as well as PostgreSQL's PUBLIC defaults.
ALTER DEFAULT PRIVILEGES FOR ROLE sobio_test_migrator
    GRANT ALL ON TABLES TO authenticated, anon, service_role;
ALTER DEFAULT PRIVILEGES FOR ROLE sobio_test_migrator
    GRANT EXECUTE ON FUNCTIONS TO authenticated, anon, service_role;

CREATE ROLE sobio_test_request LOGIN NOINHERIT NOSUPERUSER NOCREATEROLE NOBYPASSRLS;
GRANT authenticated, anon TO sobio_test_request WITH SET TRUE, INHERIT FALSE;
