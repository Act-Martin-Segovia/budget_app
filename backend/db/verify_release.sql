-- Read-only post-migration checks for the private release and recurring upgrade.
\set ON_ERROR_STOP on
BEGIN READ ONLY;
DO $$
DECLARE
    expected text[] := ARRAY['add_definition','add_subcategory','entry_history','export_planner',
        'list_categories','manage_definition','month_view','purchase_history','save_allocated_purchase',
        'save_contribution','save_credit','save_month_plan','save_purchase','save_split_credit',
        'set_guide','void_purchase'];
    actual text[];
BEGIN
    IF to_regclass('sobio.recurring_rules') IS NOT NULL THEN
        SELECT array_agg(name ORDER BY name COLLATE "C") INTO expected
        FROM unnest(expected || ARRAY['link_next_recurring','process_recurring','resolve_recurring','save_recurring_rule',
            'set_recurring_status','set_recurring_timezone']) AS names(name);
    END IF;
    SELECT array_agg(proname::text ORDER BY proname::text COLLATE "C") INTO actual
        FROM pg_proc WHERE pronamespace='sobio_api'::regnamespace;
    IF actual IS DISTINCT FROM expected OR EXISTS (
        SELECT FROM pg_class WHERE relnamespace='sobio_api'::regnamespace
    ) THEN RAISE EXCEPTION 'Unexpected exposed objects'; END IF;

    IF EXISTS (SELECT FROM pg_proc WHERE pronamespace='sobio_api'::regnamespace AND
        (has_function_privilege('anon',oid,'EXECUTE') OR NOT has_function_privilege('authenticated',oid,'EXECUTE')
        OR (prosecdef AND proowner <> 'sobio_planner_writer'::regrole)))
    OR has_schema_privilege('anon','sobio_api','USAGE')
    OR has_schema_privilege('authenticated','sobio_api','CREATE')
    OR has_schema_privilege('authenticated','sobio','CREATE')
    OR NOT has_schema_privilege('authenticated','sobio_api','USAGE')
    THEN RAISE EXCEPTION 'Unexpected runtime privileges'; END IF;

    IF EXISTS (SELECT FROM pg_class WHERE relnamespace='sobio'::regnamespace AND
        ((relkind IN ('r','p') AND (NOT relrowsecurity OR NOT relforcerowsecurity))
        OR (relkind='v' AND NOT coalesce(reloptions @> ARRAY['security_invoker=true'],false))
        OR relowner IN ('authenticated'::regrole,'sobio_planner_writer'::regrole,'sobio_membership_reader'::regrole)))
    OR EXISTS (SELECT FROM pg_roles WHERE rolname IN ('authenticated','sobio_planner_writer','sobio_membership_reader')
        AND (rolsuper OR rolbypassrls OR rolcanlogin OR rolcreaterole))
    OR pg_has_role('authenticated','sobio_planner_writer','SET')
    OR pg_has_role('authenticated','service_role','SET')
    OR has_any_column_privilege('authenticated','sobio.household_members','INSERT')
    OR has_any_column_privilege('authenticated','sobio.households','INSERT')
    THEN RAISE EXCEPTION 'Household isolation or bootstrap privilege check failed'; END IF;
END $$;
COMMIT;
\echo PASS private release object, privilege and RLS checks
