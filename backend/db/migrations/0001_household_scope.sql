BEGIN;

-- Platform prerequisites: authenticated, anon, service_role, auth.uid(), auth.jwt().
CREATE ROLE sobio_membership_reader NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS;
CREATE SCHEMA sobio;
CREATE SCHEMA sobio_api;
REVOKE ALL ON SCHEMA sobio, sobio_api FROM PUBLIC, anon, authenticated, service_role;
GRANT USAGE ON SCHEMA sobio TO authenticated, sobio_membership_reader;
GRANT USAGE ON SCHEMA sobio_api TO authenticated;

CREATE TABLE sobio.households (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    name text NOT NULL CHECK (btrim(name) <> '')
);

CREATE TABLE sobio.household_members (
    household_id uuid NOT NULL REFERENCES sobio.households (id) ON DELETE RESTRICT,
    user_id uuid NOT NULL,
    member_role text NOT NULL CHECK (member_role IN ('owner', 'editor', 'viewer')),
    revoked_at timestamptz,
    PRIMARY KEY (household_id, user_id)
);

CREATE TABLE sobio.categories (
    household_id uuid NOT NULL REFERENCES sobio.households (id) ON DELETE RESTRICT,
    id uuid NOT NULL DEFAULT gen_random_uuid(),
    name text NOT NULL CHECK (btrim(name) <> ''),
    archived boolean NOT NULL DEFAULT false,
    PRIMARY KEY (household_id, id)
);
CREATE UNIQUE INDEX categories_active_name ON sobio.categories (household_id, lower(btrim(name)))
    WHERE NOT archived;

CREATE TABLE sobio.subcategories (
    household_id uuid NOT NULL,
    id uuid NOT NULL DEFAULT gen_random_uuid(),
    category_id uuid NOT NULL,
    name text NOT NULL CHECK (btrim(name) <> ''),
    archived boolean NOT NULL DEFAULT false,
    PRIMARY KEY (household_id, id),
    FOREIGN KEY (household_id, category_id)
        REFERENCES sobio.categories (household_id, id) ON DELETE RESTRICT
);
CREATE UNIQUE INDEX subcategories_active_name
    ON sobio.subcategories (household_id, category_id, lower(btrim(name))) WHERE NOT archived;

ALTER TABLE sobio.households ENABLE ROW LEVEL SECURITY;
ALTER TABLE sobio.households FORCE ROW LEVEL SECURITY;
ALTER TABLE sobio.household_members ENABLE ROW LEVEL SECURITY;
ALTER TABLE sobio.household_members FORCE ROW LEVEL SECURITY;
ALTER TABLE sobio.categories ENABLE ROW LEVEL SECURITY;
ALTER TABLE sobio.categories FORCE ROW LEVEL SECURITY;
ALTER TABLE sobio.subcategories ENABLE ROW LEVEL SECURITY;
ALTER TABLE sobio.subcategories FORCE ROW LEVEL SECURITY;

-- PostgREST supplies lower-case HTTP header names for the current transaction.
-- Missing/blank scope becomes NULL; malformed JSON or UUID aborts the operation.
CREATE FUNCTION sobio.selected_household() RETURNS uuid
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = pg_catalog, pg_temp AS $$
    SELECT nullif(nullif(current_setting('request.headers', true), '')::jsonb
                  ->> 'x-sobio-household', '')::uuid
$$;

-- PostgreSQL binds the qualified auth functions when the migration creates
-- the policy. The reader needs EXECUTE on them, not CREATE or USAGE on auth.
GRANT SELECT (household_id, user_id, member_role, revoked_at)
    ON sobio.household_members TO sobio_membership_reader;
CREATE POLICY membership_lookup ON sobio.household_members
    FOR SELECT TO sobio_membership_reader USING (
        household_id = (SELECT sobio.selected_household())
        AND user_id = (SELECT auth.uid()) AND revoked_at IS NULL
        AND coalesce((SELECT auth.jwt()) ->> 'is_anonymous', 'false') = 'false'
    );

-- Forced RLS applies to this non-owner reader. Its SELECT policy above limits
-- even the helper to the verified subject's active row in the selected household.
CREATE FUNCTION sobio.membership_role(target_household uuid) RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = pg_catalog, pg_temp AS $$
    SELECT m.member_role FROM sobio.household_members AS m
    WHERE m.household_id = target_household
$$;

CREATE FUNCTION sobio_api.list_categories(target_household uuid)
RETURNS TABLE (id uuid, name text, archived boolean)
LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path = pg_catalog, pg_temp AS $$
BEGIN
    IF target_household IS NULL OR target_household IS DISTINCT FROM sobio.selected_household()
       OR sobio.membership_role(target_household) IS NULL THEN
        RAISE EXCEPTION 'Household access denied' USING ERRCODE = '42501';
    END IF;
    RETURN QUERY SELECT c.id, c.name, c.archived FROM sobio.categories AS c
        WHERE c.household_id = target_household ORDER BY c.name, c.id;
END $$;

REVOKE ALL ON ALL FUNCTIONS IN SCHEMA sobio, sobio_api
    FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION sobio.selected_household() TO authenticated, sobio_membership_reader;
GRANT EXECUTE ON FUNCTION sobio.membership_role(uuid), sobio_api.list_categories(uuid)
    TO authenticated;

-- A managed non-superuser migrator needs both SET on the new owner role
-- and CREATE on the target schema for ALTER OWNER. Remove both temporary grants.
GRANT sobio_membership_reader TO CURRENT_USER WITH SET TRUE, INHERIT FALSE;
GRANT CREATE ON SCHEMA sobio TO sobio_membership_reader;
ALTER FUNCTION sobio.membership_role(uuid) OWNER TO sobio_membership_reader;
REVOKE CREATE ON SCHEMA sobio FROM sobio_membership_reader;
REVOKE sobio_membership_reader FROM CURRENT_USER;

REVOKE ALL ON ALL TABLES IN SCHEMA sobio FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON sobio.households, sobio.household_members, sobio.categories, sobio.subcategories
    TO authenticated;
GRANT UPDATE (name) ON sobio.households TO authenticated;
GRANT UPDATE (member_role, revoked_at) ON sobio.household_members TO authenticated;
GRANT INSERT (household_id, id, name), UPDATE (name, archived)
    ON sobio.categories TO authenticated;
GRANT INSERT (household_id, id, category_id, name), UPDATE (name, archived)
    ON sobio.subcategories TO authenticated;

CREATE POLICY household_read ON sobio.households FOR SELECT TO authenticated
    USING (sobio.membership_role(id) IS NOT NULL);
CREATE POLICY household_rename ON sobio.households FOR UPDATE TO authenticated
    USING (sobio.membership_role(id) = 'owner') WITH CHECK (sobio.membership_role(id) = 'owner');

CREATE POLICY member_read ON sobio.household_members FOR SELECT TO authenticated
    USING (sobio.membership_role(household_id) IS NOT NULL AND
        (sobio.membership_role(household_id) = 'owner'
         OR (revoked_at IS NULL AND user_id = (SELECT auth.uid()))));
-- Owners may change or revoke active non-owner memberships. New memberships
-- and reactivation will require invitation acceptance; there is no INSERT grant.
CREATE POLICY member_manage ON sobio.household_members FOR UPDATE TO authenticated
    USING (sobio.membership_role(household_id) = 'owner' AND member_role <> 'owner'
           AND revoked_at IS NULL)
    WITH CHECK (sobio.membership_role(household_id) = 'owner' AND member_role <> 'owner');

CREATE POLICY category_read ON sobio.categories FOR SELECT TO authenticated
    USING (sobio.membership_role(household_id) IS NOT NULL);
CREATE POLICY category_add ON sobio.categories FOR INSERT TO authenticated
    WITH CHECK (sobio.membership_role(household_id) IN ('owner', 'editor'));
CREATE POLICY category_edit ON sobio.categories FOR UPDATE TO authenticated
    USING (sobio.membership_role(household_id) IN ('owner', 'editor'))
    WITH CHECK (sobio.membership_role(household_id) IN ('owner', 'editor'));

CREATE POLICY subcategory_read ON sobio.subcategories FOR SELECT TO authenticated
    USING (sobio.membership_role(household_id) IS NOT NULL);
CREATE POLICY subcategory_add ON sobio.subcategories FOR INSERT TO authenticated
    WITH CHECK (sobio.membership_role(household_id) IN ('owner', 'editor'));
CREATE POLICY subcategory_edit ON sobio.subcategories FOR UPDATE TO authenticated
    USING (sobio.membership_role(household_id) IN ('owner', 'editor'))
    WITH CHECK (sobio.membership_role(household_id) IN ('owner', 'editor'));

COMMIT;
