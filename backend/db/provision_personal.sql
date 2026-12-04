-- Run once from psql as a trusted setup administrator. Set owner_id to a
-- verified Supabase Auth user UUID. No change to an existing household.
\set ON_ERROR_STOP on
BEGIN;
-- Fail rather than mistake rows hidden by RLS for an empty project.
SET LOCAL row_security = off;
LOCK TABLE sobio.households, sobio.household_members IN SHARE ROW EXCLUSIVE MODE;
\if :{?first_release}
DO $$ BEGIN
    IF EXISTS (SELECT FROM sobio.households) THEN
        RAISE EXCEPTION 'Household already exists. Inspect its owner before retrying.';
    END IF;
END $$;
\endif
SELECT id AS verified_user FROM auth.users
 WHERE id=:'owner_id'::uuid AND email_confirmed_at IS NOT NULL AND NOT coalesce(is_anonymous,false)
 AND NOT EXISTS (SELECT FROM sobio.household_members WHERE user_id=:'owner_id'::uuid) \gset
INSERT INTO sobio.households(name) VALUES (:'household_name') RETURNING id AS household_id \gset
INSERT INTO sobio.household_members(household_id,user_id,member_role)
 VALUES (:'household_id',:'verified_user','owner');
COMMIT;
\echo SOBIO_HOUSEHOLD_ID=:household_id
