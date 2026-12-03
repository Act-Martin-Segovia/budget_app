\set ON_ERROR_STOP on
\ir guard_disposable.sql
\connect sobio_isolation_test sobio_test_request
SET ROLE authenticated;
BEGIN;
SELECT set_config('request.headers','{"x-sobio-household":"aaaaaaaa-0000-4000-8000-000000000001"}',true),
       set_config('request.jwt.claims','{"sub":"00000000-0000-4000-8000-000000000001"}',true);
\if :before_upgrade
DO $$
DECLARE h uuid:='aaaaaaaa-0000-4000-8000-000000000001'; p uuid:='01000000-0000-4000-8000-000000000001'; g uuid; v uuid;
BEGIN
    g:=sobio_api.manage_definition(h,'category',NULL,'Groceries','',false);
    v:=sobio_api.manage_definition(h,'credit',NULL,'RBC Visa','',false);
    PERFORM sobio_api.save_purchase(h,p,0,'2026-11-01',500,g,v,'Walmart','');
    PERFORM sobio_api.save_credit(h,gen_random_uuid(),gen_random_uuid(),0,p,'2026-11-02','refund',10,v,'legacy',false);
END $$;
\else
DO $$
DECLARE h uuid:='aaaaaaaa-0000-4000-8000-000000000001'; b uuid:='bbbbbbbb-0000-4000-8000-000000000002';
    p uuid:='01000000-0000-4000-8000-000000000001'; baby uuid; sub uuid; baby_line uuid:=gen_random_uuid();
    g uuid; v uuid; parts jsonb; credit uuid:=gen_random_uuid(); cmd uuid:=gen_random_uuid(); d jsonb; hist jsonb;
BEGIN
    d:=sobio_api.month_view(h,'2026-11-01');
    IF (d#>>'{credits,0,split_id}')::uuid IS DISTINCT FROM p OR (d#>>'{purchases,0,splits,0,amount}')::numeric IS DISTINCT FROM 500
        THEN RAISE EXCEPTION 'Legacy purchase or credit missing'; END IF;
    g:=(d#>>'{purchases,0,category_id}')::uuid; v:=(d#>>'{purchases,0,label_id}')::uuid;
    baby:=sobio_api.manage_definition(h,'category',NULL,'Baby expenses','',false);
    sub:=sobio_api.add_subcategory(h,baby,'Diapers');
    parts:=jsonb_build_array(jsonb_build_object('split_id',baby_line,'amount','100','category_id',baby,'subcategory_id',sub),
                            jsonb_build_object('split_id',p,'amount','400','category_id',g));
    PERFORM sobio_api.save_allocated_purchase(h,p,1,'2026-11-01',500,parts,v,'Walmart','');
    BEGIN
        PERFORM sobio_api.save_allocated_purchase(h,p,2,'2026-11-01',500,jsonb_set(parts,'{1,amount}','"399.99"'),v,'Walmart','');
        RAISE EXCEPTION 'Unbalanced revision accepted'; EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    BEGIN
        PERFORM sobio_api.save_allocated_purchase(h,p,2,'2026-11-01',500,jsonb_set(parts,'{0,category_id}',to_jsonb(g)),v,'Walmart','');
        RAISE EXCEPTION 'Mismatched subcategory'; EXCEPTION WHEN foreign_key_violation THEN NULL; END;
    BEGIN
        PERFORM sobio_api.save_allocated_purchase(h,p,2,'2026-11-01',500,jsonb_set(parts,'{1,category_id}','"cccccccc-0000-4000-8000-000000000002"'),v,'Walmart','');
        RAISE EXCEPTION 'Foreign category accepted'; EXCEPTION WHEN foreign_key_violation THEN NULL; END;
    PERFORM sobio_api.save_split_credit(h,credit,cmd,0,p,'2026-12-03','refund',30,v,'partial',false,baby_line);
    PERFORM sobio_api.save_split_credit(h,credit,cmd,0,p,'2026-12-03','refund',30,v,'partial',false,baby_line);
    BEGIN
        PERFORM sobio_api.save_split_credit(h,gen_random_uuid(),gen_random_uuid(),0,p,'2026-12-03','refund',70.01,v,'',false,baby_line);
        RAISE EXCEPTION 'Split credit cap exceeded'; EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    BEGIN
        PERFORM sobio_api.save_credit(h,gen_random_uuid(),gen_random_uuid(),0,p,'2026-12-03','refund',1,v,'',false);
        RAISE EXCEPTION 'Ambiguous credit'; EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    BEGIN
        PERFORM sobio_api.save_allocated_purchase(h,p,2,'2026-11-01',420,jsonb_set(parts,'{0,amount}','"20"'),v,'Walmart','');
        RAISE EXCEPTION 'Removed credit funding'; EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    PERFORM sobio_api.save_allocated_purchase(h,p,2,'2026-11-01',510,jsonb_set(parts,'{1,amount}','"410"'),v,'Walmart','');
    d:=sobio_api.month_view(h,'2026-12-01');
    IF jsonb_array_length(d->'credits')<>1 OR (d#>>'{credits,0,category_id}')::uuid IS DISTINCT FROM baby OR
       (d#>>'{credits,0,amount}')::numeric IS DISTINCT FROM -30 OR jsonb_array_length(d->'purchases')<>0 THEN RAISE EXCEPTION 'Receipt month or duplicate'; END IF;
    hist:=sobio_api.purchase_history(h,p);
    IF jsonb_array_length(hist)<>3 OR (hist#>>'{1,splits,1,amount}')::numeric IS DISTINCT FROM 400 OR
       (hist#>>'{0,splits,1,amount}')::numeric IS DISTINCT FROM 410 THEN RAISE EXCEPTION 'Revision history'; END IF;
    d:=sobio_api.export_planner(h);
    IF jsonb_array_length(d->'purchases')<>3 OR jsonb_array_length(d->'credits')<>2 OR
       (d#>>'{purchases,1,splits,0,split_id}')::uuid IS DISTINCT FROM baby_line THEN RAISE EXCEPTION 'Export'; END IF;
    PERFORM sobio_api.save_split_credit(h,credit,gen_random_uuid(),1,p,'2026-12-03','refund',30,v,'corrected allocation',false,p);
    hist:=sobio_api.entry_history(h,credit,'credit');
    IF (hist#>>'{0,category_id}')::uuid IS DISTINCT FROM g OR (hist#>>'{1,subcategory_id}')::uuid IS DISTINCT FROM sub
        THEN RAISE EXCEPTION 'Credit correction lost historical allocation'; END IF;
    SET CONSTRAINTS ALL IMMEDIATE;
    PERFORM set_config('request.jwt.claims','{"sub":"00000000-0000-4000-8000-000000000003"}',true);
    BEGIN
        PERFORM sobio_api.save_allocated_purchase(h,p,3,'2026-11-01',500,parts,v,'Walmart','');
        RAISE EXCEPTION 'Viewer wrote'; EXCEPTION WHEN insufficient_privilege THEN NULL; END;
    PERFORM set_config('request.headers',jsonb_build_object('x-sobio-household',b)::text,true);
    IF EXISTS(SELECT FROM sobio.purchase_splits WHERE household_id=h) THEN RAISE EXCEPTION 'Split RLS leak'; END IF;
    BEGIN
        PERFORM sobio_api.save_split_credit(b,gen_random_uuid(),gen_random_uuid(),0,p,'2026-12-03','refund',1,NULL,'',false,baby_line);
        RAISE EXCEPTION 'Foreign purchase'; EXCEPTION WHEN invalid_parameter_value THEN NULL; END;
    IF has_table_privilege('authenticated','sobio.purchase_splits','INSERT') THEN RAISE EXCEPTION 'Direct insert granted'; END IF;
END $$;
\echo PASS split migration, revisions, atomic totals, historical credits, split caps, scope and export
\endif
COMMIT;
