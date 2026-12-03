\set ON_ERROR_STOP on
\ir guard_disposable.sql
INSERT INTO sobio.household_members(household_id,user_id,member_role)
VALUES ('aaaaaaaa-0000-4000-8000-000000000001','00000000-0000-4000-8000-000000000099','editor')
ON CONFLICT DO NOTHING;
\connect sobio_isolation_test sobio_test_request
\o /dev/null
SET ROLE authenticated;
BEGIN;
DO $test$
DECLARE
    a uuid := 'aaaaaaaa-0000-4000-8000-000000000001';
    b uuid := 'bbbbbbbb-0000-4000-8000-000000000002';
    owner_id uuid := '00000000-0000-4000-8000-000000000001';
    dual_id uuid := '00000000-0000-4000-8000-000000000003';
    revoked_id uuid := '00000000-0000-4000-8000-000000000002';
    cat uuid; card uuid; debit uuid; purchase uuid := gen_random_uuid(); view_data jsonb;
BEGIN
    IF pg_has_role(current_user,'sobio_planner_writer','SET')
       OR has_table_privilege(current_user,'sobio.purchase_revisions','INSERT')
       OR EXISTS (SELECT FROM pg_roles WHERE rolname='sobio_planner_writer' AND (rolsuper OR rolbypassrls OR rolcanlogin))
       OR has_function_privilege('anon','sobio_api.month_view(uuid,date)','EXECUTE') THEN
        RAISE EXCEPTION 'Restricted permissions failed';
    END IF;
    PERFORM set_config('request.headers', jsonb_build_object('x-sobio-household',a)::text,true);
    PERFORM set_config('request.jwt.claims', jsonb_build_object('sub',owner_id)::text,true);
    cat := sobio_api.add_definition(a,'category','Food');
    card := sobio_api.add_definition(a,'credit','Credit');
    debit := sobio_api.add_definition(a,'debit','Debit');
    PERFORM sobio_api.save_plan(a,'2026-11-01',0,100,10,jsonb_build_object(cat,'80.00'));
    BEGIN
        PERFORM sobio_api.save_plan(a,'2026-11-01',1,100,10,jsonb_build_object(cat,'90.01'));
        RAISE EXCEPTION 'Oversubscribed plan accepted';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    BEGIN
        PERFORM sobio_api.save_plan(a,'2026-11-01',1,100,10,jsonb_build_object(gen_random_uuid(),'5'));
        RAISE EXCEPTION 'Unknown category accepted';
    EXCEPTION WHEN foreign_key_violation THEN NULL; END;
    PERFORM sobio_api.save_plan(a,'2026-11-01',1,100,15,jsonb_build_object(cat,'85.00'));
    PERFORM sobio_api.save_plan(a,'2026-12-01',0,10,20,'{}');
    BEGIN
        PERFORM sobio_api.save_purchase(a,purchase,0,'2026-11-30',1.005,cat,card,'','');
        RAISE EXCEPTION 'Fractional cent accepted';
    EXCEPTION WHEN check_violation THEN NULL; END;
    BEGIN
        PERFORM sobio_api.save_purchase(a,purchase,0,'2026-11-30','NaN',cat,card,'','');
        RAISE EXCEPTION 'NaN accepted';
    EXCEPTION WHEN check_violation THEN NULL; END;
    PERFORM sobio_api.save_purchase(a,purchase,0,'2026-11-30',7.35,cat,card,'Shop','');
    BEGIN
        PERFORM sobio_api.save_purchase(a,purchase,0,'2026-11-30',7.35,cat,card,'Shop','');
        RAISE EXCEPTION 'Retry duplicated purchase';
    EXCEPTION WHEN serialization_failure THEN NULL; END;
    PERFORM sobio_api.save_purchase(a,purchase,1,'2026-12-01',8.11,cat,debit,'Shop','corrected');
    IF sobio_api.month_view(a,'2026-11-01')->'purchases' <> '[]'::jsonb
       OR sobio_api.month_view(a,'2026-12-01')#>>'{purchases,0,amount}' <> '8.11' THEN
        RAISE EXCEPTION 'Date correction counted incorrectly';
    END IF;
    PERFORM sobio_api.void_purchase(a,purchase,2);
    IF jsonb_array_length(sobio_api.purchase_history(a,purchase))<>3
        OR sobio_api.purchase_history(a,purchase)#>>'{0,voided}' <> 'true'
        OR sobio_api.purchase_history(a,purchase)#>>'{0,actor}' <> owner_id::text THEN
        RAISE EXCEPTION 'Immutable audit history missing';
    END IF;
    view_data := sobio_api.export_planner(a);
    IF jsonb_array_length(view_data->'plans')<>3 OR view_data#>>'{budgets,0,amount}'<>'80.00'
        OR jsonb_array_length(view_data->'purchases')<>3 THEN RAISE EXCEPTION 'Incomplete backup'; END IF;

    PERFORM set_config('request.jwt.claims','{"sub":"00000000-0000-4000-8000-000000000099"}',true);
    PERFORM sobio_api.save_purchase(a,gen_random_uuid(),0,'2026-12-02',1.23,cat,card,'','');
    PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',dual_id)::text,true);
    BEGIN
        PERFORM sobio_api.void_purchase(a,purchase,3); RAISE EXCEPTION 'Viewer could write';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        PERFORM sobio_api.export_planner(b); RAISE EXCEPTION 'Conflicting export scope';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    PERFORM set_config('request.headers',jsonb_build_object('x-sobio-household',b)::text,true);
    IF sobio_api.export_planner(b)->'purchases' <> '[]'::jsonb
       OR sobio_api.purchase_history(b,purchase)<>'[]'::jsonb THEN RAISE EXCEPTION 'Households mixed'; END IF;
    BEGIN
        PERFORM sobio_api.save_plan(b,'2026-12-01',0,100,10,jsonb_build_object(cat,1));
        RAISE EXCEPTION 'Cross-household category';
    EXCEPTION WHEN foreign_key_violation THEN NULL; END;
    PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',revoked_id)::text,true);
    BEGIN
        PERFORM sobio_api.month_view(b,'2026-12-01'); RAISE EXCEPTION 'Unrelated user admitted';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    PERFORM set_config('request.headers',jsonb_build_object('x-sobio-household',a)::text,true);
    BEGIN
        PERFORM sobio_api.export_planner(a); RAISE EXCEPTION 'Revoked user admitted';
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $test$;
ROLLBACK;
\o
\echo PASS financial commands, audit history, dates, monetary constraints and scoped reports/exports
