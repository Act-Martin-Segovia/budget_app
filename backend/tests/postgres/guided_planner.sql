\set ON_ERROR_STOP on
\ir guard_disposable.sql
\connect sobio_isolation_test sobio_test_request
SET ROLE authenticated;
BEGIN;
DO $test$
DECLARE
    a uuid:='aaaaaaaa-0000-4000-8000-000000000001'; b uuid:='bbbbbbbb-0000-4000-8000-000000000002';
    owner_id uuid:='00000000-0000-4000-8000-000000000001'; viewer uuid:='00000000-0000-4000-8000-000000000003';
    vacation uuid; general uuid; category uuid; visa uuid; debit uuid; c uuid:=gen_random_uuid(); p uuid:=gen_random_uuid();
    credit uuid:=gen_random_uuid(); cmd uuid:=gen_random_uuid(); m date:='2026-12-01'; d jsonb;
BEGIN
    PERFORM set_config('request.headers',jsonb_build_object('x-sobio-household',a)::text,true);
    PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',owner_id)::text,true);
    d:=sobio_api.month_view(a,'2025-01-01');
    IF (d#>>'{plan,savings}')::numeric IS DISTINCT FROM 123.45 OR
       (SELECT sum(value::numeric) FROM jsonb_each_text(d#>'{plan,targets}')) IS DISTINCT FROM 123.45 THEN RAISE EXCEPTION 'Lost legacy savings'; END IF;
    vacation:=sobio_api.manage_definition(a,'savings',NULL,'Vacation','Travel goal',false);
    general:=sobio_api.manage_definition(a,'savings',NULL,'General Savings','',false);
    category:=sobio_api.manage_definition(a,'category',NULL,'Food','','f');
    visa:=sobio_api.manage_definition(a,'credit',NULL,'Visa','','f');
    debit:=sobio_api.manage_definition(a,'debit',NULL,'Debit','','f');
    PERFORM sobio_api.manage_definition(a,'credit',visa,'Visa gold','',true);
    PERFORM sobio_api.manage_definition(a,'credit',visa,'Visa','',false);
    PERFORM sobio_api.manage_definition(a,'category',category,'Food and drink','',false);
    PERFORM sobio_api.manage_definition(a,'savings',vacation,'Vacation','Travel',false);
    PERFORM sobio_api.save_month_plan(a,m,0,3000,jsonb_build_object(category,200),jsonb_build_object(vacation,200,general,300));
    PERFORM sobio_api.save_contribution(a,c,cmd,0,m,vacation,100,'',true,false,NULL,NULL);
    PERFORM sobio_api.save_contribution(a,c,cmd,0,m,vacation,100,'',true,false,NULL,NULL);
    d:=sobio_api.month_view(a,m);
    IF jsonb_array_length(d->'contributions')<>1 OR (d#>>'{plan,savings}')::numeric<>500 THEN RAISE EXCEPTION 'Actual changed plan'; END IF;
    BEGIN
        PERFORM sobio_api.save_contribution(a,gen_random_uuid(),gen_random_uuid(),0,m,vacation,100,'',false,false,300,1);
        RAISE EXCEPTION 'Unconfirmed combined save';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    BEGIN
        PERFORM sobio_api.save_contribution(a,c,gen_random_uuid(),1,m,vacation,350,'',true,false,300,1);
        RAISE EXCEPTION 'Missing second confirmation';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    BEGIN
        PERFORM sobio_api.save_contribution(a,c,gen_random_uuid(),1,m,vacation,350,'',true,false,2900,1,true);
        RAISE EXCEPTION 'Invalid combined allocation accepted';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    PERFORM sobio_api.save_contribution(a,c,gen_random_uuid(),1,m,vacation,350,'corrected',true,false,300,1,true);
    d:=sobio_api.month_view(a,m);
    IF (d#>>'{plan,savings}')::numeric<>600 OR (d#>>'{contributions,0,amount}')::numeric<>350 OR jsonb_array_length(d->'plan_history')<>2
        THEN RAISE EXCEPTION 'Combined edit'; END IF;
    PERFORM sobio_api.save_contribution(a,c,gen_random_uuid(),2,m,vacation,350,'',false,true,NULL,NULL);
    PERFORM sobio_api.save_purchase(a,p,0,m,100,category,visa,'store','');
    cmd:=gen_random_uuid();
    PERFORM sobio_api.save_credit(a,credit,cmd,0,p,m,'reimbursement',40,debit,'',false);
    PERFORM sobio_api.save_credit(a,credit,cmd,0,p,m,'reimbursement',40,debit,'',false);
    BEGIN
        PERFORM sobio_api.save_credit(a,gen_random_uuid(),gen_random_uuid(),0,p,m,'refund',61,visa,'',false);
        RAISE EXCEPTION 'Excess credit accepted';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    BEGIN
        PERFORM sobio_api.void_purchase(a,p,1); RAISE EXCEPTION 'Dangling credit';
    EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    PERFORM sobio_api.save_credit(a,credit,gen_random_uuid(),1,p,'2027-01-02','reimbursement',40,debit,'',false);
    IF jsonb_array_length(sobio_api.month_view(a,m)->'credits')<>0 OR
        (sobio_api.month_view(a,'2027-01-01')#>>'{credits,0,amount}')::numeric<>-40 THEN RAISE EXCEPTION 'Receipt month'; END IF;
    PERFORM sobio_api.set_guide(a,m,'completed');
    d:=sobio_api.export_planner(a);
    IF jsonb_array_length(d->'credits')<>2 OR jsonb_array_length(d->'contributions')<>3 THEN RAISE EXCEPTION 'Incomplete export'; END IF;
    PERFORM set_config('request.jwt.claims',jsonb_build_object('sub',viewer)::text,true);
    IF sobio_api.month_view(a,m)->>'guide_state' IS NOT NULL THEN RAISE EXCEPTION 'Shared guide state'; END IF;
    BEGIN
        PERFORM sobio_api.save_contribution(a,c,gen_random_uuid(),3,m,vacation,1,'',true,false,NULL,NULL);
        RAISE EXCEPTION 'Viewer wrote'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    BEGIN
        PERFORM sobio_api.save_credit(b,credit,gen_random_uuid(),0,p,m,'refund',1,NULL,'',false);
        RAISE EXCEPTION 'Mismatched scope'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    PERFORM set_config('request.headers',jsonb_build_object('x-sobio-household',b)::text,true);
    IF sobio_api.export_planner(b)->'credits'<>'[]'::jsonb THEN RAISE EXCEPTION 'Mixed households'; END IF;
    BEGIN
        PERFORM sobio_api.save_contribution(b,gen_random_uuid(),gen_random_uuid(),0,m,vacation,1,'',true,false,NULL,NULL);
        RAISE EXCEPTION 'Foreign goal accepted'; EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
END $test$;
ROLLBACK;
\echo PASS existing-plan migration, goals, contribution and credit histories, replay, atomic changes, scope and guide state
