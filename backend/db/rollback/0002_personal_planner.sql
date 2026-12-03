-- psql only. Requires the disposable runner's verified local cluster identity.
\set ON_ERROR_STOP on
\ir ../../tests/postgres/guard_disposable.sql
BEGIN;
DROP FUNCTION sobio_api.export_planner(uuid),sobio_api.purchase_history(uuid,uuid),
    sobio_api.month_view(uuid,date),sobio_api.void_purchase(uuid,uuid,integer),
    sobio_api.save_purchase(uuid,uuid,integer,date,numeric,uuid,uuid,text,text),
    sobio_api.save_plan(uuid,date,integer,numeric,numeric,jsonb),sobio_api.add_definition(uuid,text,text);
DROP FUNCTION sobio.require_scope(uuid,boolean);
DROP TABLE sobio.purchase_revisions,sobio.budgets,sobio.plans,sobio.payment_labels;
DROP DOMAIN sobio.dollars;
DROP POLICY planner_category_read ON sobio.categories;
DROP POLICY planner_category_insert ON sobio.categories;
REVOKE SELECT (household_id,id,archived),INSERT (household_id,name) ON sobio.categories FROM sobio_planner_writer;
DROP POLICY planner_own_membership ON sobio.household_members;
DROP FUNCTION sobio.planner_role(uuid);
REVOKE SELECT (household_id,user_id,member_role,revoked_at) ON sobio.household_members FROM sobio_planner_writer;
REVOKE EXECUTE ON FUNCTION sobio.selected_household() FROM sobio_planner_writer;
REVOKE USAGE ON SCHEMA sobio FROM sobio_planner_writer;
DROP ROLE sobio_planner_writer;
COMMIT;
