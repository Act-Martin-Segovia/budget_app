-- Run once from psql as a trusted setup administrator. Set owner_id to a
-- verified Supabase Auth user UUID. No change to an existing household.
\set ON_ERROR_STOP on
BEGIN;
SELECT id AS verified_user FROM auth.users
 WHERE id=:'owner_id'::uuid AND email_confirmed_at IS NOT NULL AND NOT coalesce(is_anonymous,false) \gset
INSERT INTO sobio.households(name) VALUES (:'household_name') RETURNING id AS household_id \gset
INSERT INTO sobio.household_members(household_id,user_id,member_role)
 VALUES (:'household_id',:'verified_user','owner');
COMMIT;
\echo SOBIO_HOUSEHOLD_ID=:household_id
