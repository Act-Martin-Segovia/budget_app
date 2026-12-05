\set ON_ERROR_STOP on
\ir guard_disposable.sql
\set owner '00000000-0000-4000-8000-000000000001'
\set editor '00000000-0000-4000-8000-000000000002'
\set viewer '00000000-0000-4000-8000-000000000003'
\set home 'aaaaaaaa-0000-4000-8000-000000000001'
\set other 'bbbbbbbb-0000-4000-8000-000000000002'
\set backlog '06000000-0000-4000-8000-000000000001'
\set old_pause '06000000-0000-4000-8000-000000000002'
\o /dev/null

DO $$
BEGIN
    IF sobio.recurring_on_or_after('2025-01-31','monthly',31,'2025-02-01')<>'2025-02-28'
       OR sobio.recurring_on_or_after('2024-01-31','monthly',31,'2024-02-01')<>'2024-02-29'
       OR sobio.recurring_on_or_after('2024-01-31','monthly',29,'2024-02-01')<>'2024-02-29'
       OR sobio.recurring_on_or_after('2025-02-28','monthly',30,'2025-03-01')<>'2025-03-30'
       OR sobio.recurring_on_or_after('2024-02-29','monthly',31,'2024-03-01')<>'2024-03-31'
       OR sobio.recurring_on_or_after('2024-01-10','weekly',NULL,'2024-02-01')<>'2024-02-07'
       OR sobio.recurring_on_or_after('2024-01-10','monthly',31,'2024-01-11')<>'2024-02-29'
       OR sobio.recurring_on_or_after('2024-01-31','monthly',31,'2024-03-20')<>'2024-03-31' THEN
        RAISE EXCEPTION 'Recurring schedule math';
    END IF;
END $$;

-- Advance a disposable fixture's creation and cursor dates to simulate
-- a household that did not visit the app for three weeks.
INSERT INTO sobio.recurring_timezone VALUES (:'home','Pacific/Kiritimati');
INSERT INTO sobio.recurring_rules(household_id,id,version,merchant,amount,label_id,allocations,
    starts_on,created_on,next_on,frequency,mode,status,eligible_from)
SELECT :'home',r.id::uuid,1,r.merchant,3,l.id,
    jsonb_build_array(jsonb_build_object('split_id',gen_random_uuid(),'category_id',c.id,'amount','3.00')),
    (statement_timestamp() AT TIME ZONE 'Pacific/Kiritimati')::date-21,
    (statement_timestamp() AT TIME ZONE 'Pacific/Kiritimati')::date-21,
    (statement_timestamp() AT TIME ZONE 'Pacific/Kiritimati')::date-21,
    'weekly','automatic',r.status,(statement_timestamp() AT TIME ZONE 'Pacific/Kiritimati')::date-21
FROM sobio.categories c CROSS JOIN sobio.payment_labels l
CROSS JOIN (VALUES (:'backlog','Backlog expense','active'),(:'old_pause','Long pause expense','paused')) r(id,merchant,status)
WHERE c.household_id=:'home' AND c.name='Groceries' AND NOT c.archived AND l.household_id=:'home' AND l.name='RBC Visa' AND NOT l.archived;

\connect sobio_isolation_test sobio_test_request
SET ROLE authenticated;
BEGIN;
SET LOCAL timezone='Etc/GMT+12';
SELECT set_config('request.headers',jsonb_build_object('x-sobio-household',:'home')::text,true),
       set_config('request.jwt.claims',jsonb_build_object('sub',:'owner')::text,true);
DO $$
DECLARE h uuid:=sobio.selected_household(); local_date date; month date; d jsonb; report jsonb;
    g uuid; b uuid; l uuid; other_category uuid:='cccccccc-0000-4000-8000-000000000002';
    auto_rule uuid:=gen_random_uuid(); review_rule uuid:=gen_random_uuid(); future_rule uuid:=gen_random_uuid();
    paused_rule uuid:=gen_random_uuid(); skip_rule uuid:=gen_random_uuid(); link_rule uuid:=gen_random_uuid();
    manual uuid:=gen_random_uuid(); occurrence uuid; purchase uuid; single jsonb; split jsonb; archived_rule uuid:=gen_random_uuid();
    prelinked_rule uuid:=gen_random_uuid(); prelinked_purchase uuid:=gen_random_uuid();
    sub uuid; backup jsonb; rule_record jsonb; occurrence_record jsonb; linked jsonb;
BEGIN
    -- Session timezone and household calendar dates are always different here.
    d:=sobio_api.process_recurring(h);
    local_date:=(statement_timestamp() AT TIME ZONE 'Pacific/Kiritimati')::date;
    month:=date_trunc('month',local_date::timestamp)::date;
    IF (d->>'today')::date IS DISTINCT FROM local_date OR local_date=current_date THEN
        RAISE EXCEPTION 'Wrong household timezone calendar';
    END IF;
    IF (SELECT count(*) FROM jsonb_array_elements(sobio_api.export_planner(h)->'purchases') p
        WHERE p->>'merchant'='Backlog expense')<>4 OR
       (SELECT min((p->>'purchased_on')::date) FROM jsonb_array_elements(sobio_api.export_planner(h)->'purchases') p
        WHERE p->>'merchant'='Backlog expense')<>local_date-21 THEN
        RAISE EXCEPTION 'Catch-up must start at creation and include each due date';
    END IF;
    PERFORM sobio_api.set_recurring_status(h,'06000000-0000-4000-8000-000000000002',1,'active');
    PERFORM sobio_api.process_recurring(h);
    IF (SELECT array_agg((p->>'purchased_on')::date) FROM jsonb_array_elements(sobio_api.export_planner(h)->'purchases') p
        WHERE p->>'merchant'='Long pause expense') IS DISTINCT FROM ARRAY[local_date] THEN
        RAISE EXCEPTION 'Resuming replayed dates in the inactive interval';
    END IF;
    report:=sobio_api.month_view(h,month);
    SELECT (c->>'id')::uuid INTO STRICT g FROM jsonb_array_elements(report->'categories') c WHERE c->>'name'='Groceries' AND NOT (c->>'archived')::boolean;
    SELECT (c->>'id')::uuid INTO STRICT b FROM jsonb_array_elements(report->'categories') c WHERE c->>'name'='Baby expenses';
    SELECT (c->>'id')::uuid INTO STRICT l FROM jsonb_array_elements(report->'labels') c WHERE c->>'name'='RBC Visa';
    sub:=sobio_api.add_subcategory(h,b,'Recurring subcategory');
    single:=jsonb_build_array(jsonb_build_object('split_id',gen_random_uuid(),'category_id',g,'amount',15));
    split:=jsonb_build_array(jsonb_build_object('split_id',gen_random_uuid(),'category_id',g,'amount','100.01'),
        jsonb_build_object('split_id',gen_random_uuid(),'category_id',b,'subcategory_id',sub,'amount','20.09'));

    BEGIN
        PERFORM sobio_api.save_recurring_rule(h,auto_rule,0,'Past',120.10,l,split,local_date-1,'weekly',NULL,'automatic');
        RAISE EXCEPTION 'Historical start accepted'; EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    BEGIN
        PERFORM sobio_api.save_recurring_rule(h,auto_rule,0,'Foreign',15,l,
            jsonb_set(single,'{0,category_id}',to_jsonb(other_category)),local_date,'weekly',NULL,'automatic');
        RAISE EXCEPTION 'Foreign category accepted'; EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;
    BEGIN
        PERFORM sobio_api.save_recurring_rule(h,auto_rule,0,'Wrong total',120.11,l,split,local_date,'weekly',NULL,'automatic');
        RAISE EXCEPTION 'Unbalanced rule accepted'; EXCEPTION WHEN invalid_parameter_value THEN NULL;
    END;

    PERFORM sobio_api.save_recurring_rule(h,auto_rule,0,'Automatic fixture',120.10,l,split,local_date,'weekly',NULL,'automatic');
    PERFORM sobio_api.save_recurring_rule(h,future_rule,0,'Future fixture',15,l,single,local_date+7,'weekly',NULL,'automatic');
    PERFORM sobio_api.save_recurring_rule(h,paused_rule,0,'Paused fixture',15,l,single,local_date,'weekly',NULL,'automatic');
    PERFORM sobio_api.set_recurring_status(h,paused_rule,1,'paused');
    PERFORM sobio_api.process_recurring(h);
    PERFORM sobio_api.set_recurring_status(h,paused_rule,2,'active');
    PERFORM sobio_api.save_recurring_rule(h,paused_rule,3,'Paused fixture',15,l,single,local_date,'monthly',31,'automatic');
    PERFORM sobio_api.process_recurring(h);
    PERFORM sobio_api.set_recurring_status(h,paused_rule,4,'ended');
    PERFORM sobio_api.save_recurring_rule(h,auto_rule,1,'Edited template',15,l,single,local_date,'weekly',NULL,'automatic');
    PERFORM sobio_api.save_recurring_rule(h,review_rule,0,'Pending fixture',15,l,single,local_date,'weekly',NULL,'confirmation');
    PERFORM sobio_api.save_recurring_rule(h,skip_rule,0,'Skip fixture',15,l,single,local_date,'weekly',NULL,'confirmation');
    PERFORM sobio_api.save_recurring_rule(h,link_rule,0,'Link fixture',15,l,single,local_date,'weekly',NULL,'confirmation');
    d:=sobio_api.process_recurring(h);

    IF jsonb_array_length(d->'pending')<>3 OR
       (SELECT (r->>'next_on')::date FROM jsonb_array_elements(d->'rules') r WHERE r->>'id'=auto_rule::text)<>local_date+7
       OR (SELECT (r->>'next_on')::date FROM jsonb_array_elements(d->'rules') r WHERE r->>'id'=future_rule::text)<>local_date+7 THEN
        RAISE EXCEPTION 'Wrong pending, next or future schedule';
    END IF;
    report:=sobio_api.month_view(h,month);
    SELECT (p->>'id')::uuid INTO STRICT purchase FROM jsonb_array_elements(report->'purchases') p WHERE p->>'merchant'='Automatic fixture';
    IF EXISTS(SELECT FROM jsonb_array_elements(report->'purchases') p
              WHERE p->>'merchant' IN ('Pending fixture','Future fixture','Paused fixture','Skip fixture','Edited template','Link fixture'))
       OR jsonb_array_length(sobio_api.purchase_history(h,purchase))<>1
       OR (sobio_api.purchase_history(h,purchase)#>>'{0,amount}')::numeric<>120.10
       OR (sobio_api.purchase_history(h,purchase)#>>'{0,splits,0,amount}')::numeric<>100.01
       OR (sobio_api.purchase_history(h,purchase)#>>'{0,splits,1,amount}')::numeric<>20.09
       OR (sobio_api.purchase_history(h,purchase)#>>'{0,label_id}')::uuid<>l THEN
        RAISE EXCEPTION 'Unexpected expense, split, label or revision';
    END IF;

    SELECT (p->>'id')::uuid INTO STRICT occurrence FROM jsonb_array_elements(d->'pending') p WHERE p->>'rule_id'=review_rule::text;
    PERFORM sobio_api.resolve_recurring(h,occurrence,1,'edit','Edited pending',16.25,l,jsonb_set(single,'{0,amount}','"16.25"'));
    PERFORM sobio_api.resolve_recurring(h,occurrence,2,'confirm');
    PERFORM sobio_api.resolve_recurring(h,occurrence,2,'confirm');
    IF jsonb_array_length(sobio_api.purchase_history(h,occurrence))<>1 OR
       (sobio_api.purchase_history(h,occurrence)#>>'{0,amount}')::numeric<>16.25 OR
       (SELECT (r->>'amount')::numeric FROM jsonb_array_elements(d->'rules') r WHERE r->>'id'=review_rule::text)<>15 THEN
        RAISE EXCEPTION 'Pending edit or confirmation lost, duplicated or affected template';
    END IF;
    SELECT (p->>'id')::uuid INTO STRICT occurrence FROM jsonb_array_elements(d->'pending') p WHERE p->>'rule_id'=skip_rule::text;
    PERFORM sobio_api.resolve_recurring(h,occurrence,1,'skip');
    PERFORM sobio_api.resolve_recurring(h,occurrence,1,'skip');

    SELECT (p->>'id')::uuid INTO STRICT occurrence FROM jsonb_array_elements(d->'pending') p WHERE p->>'rule_id'=link_rule::text;
    PERFORM sobio_api.save_allocated_purchase(h,manual,0,local_date,15,single,l,'Manual fixture','');
    PERFORM sobio_api.resolve_recurring(h,occurrence,1,'link',existing_purchase=>manual);
    PERFORM sobio_api.resolve_recurring(h,occurrence,1,'link',existing_purchase=>manual);
    PERFORM sobio_api.save_recurring_rule(h,link_rule,1,'Link fixture',15,l,single,local_date,'weekly',NULL,'automatic');
    IF jsonb_array_length(sobio_api.process_recurring(h)->'pending')<>0 OR
       jsonb_array_length(sobio_api.purchase_history(h,occurrence))<>0 OR
       jsonb_array_length(sobio_api.purchase_history(h,manual))<>1 THEN
        RAISE EXCEPTION 'Resolution replay or manual purchase linkage';
    END IF;

    PERFORM sobio_api.save_recurring_rule(h,prelinked_rule,0,'Prelinked automatic fixture',15,l,single,local_date,'weekly',NULL,'automatic');
    PERFORM sobio_api.save_allocated_purchase(h,prelinked_purchase,0,local_date,15,single,l,'Previously recorded fixture','');
    occurrence:=sobio_api.link_next_recurring(h,prelinked_rule,1,local_date,prelinked_purchase);
    IF occurrence IS DISTINCT FROM sobio_api.link_next_recurring(h,prelinked_rule,1,local_date,prelinked_purchase) THEN
        RAISE EXCEPTION 'Link retry returned a different occurrence';
    END IF;
    PERFORM sobio_api.process_recurring(h);
    IF jsonb_array_length(sobio_api.purchase_history(h,occurrence))<>0
       OR jsonb_array_length(sobio_api.purchase_history(h,prelinked_purchase))<>1 THEN
        RAISE EXCEPTION 'Automatic run duplicated an explicitly linked purchase';
    END IF;

    PERFORM sobio_api.save_recurring_rule(h,archived_rule,0,'Needs review',15,l,single,local_date,'weekly',NULL,'automatic');
    PERFORM sobio_api.manage_definition(h,'credit',l,'RBC Visa','',true);
    d:=sobio_api.process_recurring(h);
    IF d#>>'{pending,0,needs_attention}' IS DISTINCT FROM 'true' OR jsonb_array_length(d->'pending')<>1 THEN
        RAISE EXCEPTION 'Invalid definitions should send automatic expenses for review';
    END IF;

    PERFORM sobio_api.void_purchase(h,purchase,1);
    backup:=sobio_api.export_planner(h);
    IF backup->>'format' IS DISTINCT FROM 'sobio-personal-v4'
       OR backup->>'recurring_timezone' IS DISTINCT FROM 'Pacific/Kiritimati'
       OR backup-ARRAY['format','recurring_timezone','recurring_rules','recurring_occurrences']
           IS DISTINCT FROM sobio.export_planner_v3(h)-'format' THEN
        RAISE EXCEPTION 'Recurring export format, timezone or existing records changed';
    END IF;
    SELECT item INTO STRICT rule_record FROM jsonb_array_elements(backup->'recurring_rules') item WHERE item->>'id'=auto_rule::text;
    SELECT item INTO STRICT occurrence_record FROM jsonb_array_elements(backup->'recurring_occurrences') item WHERE item->>'rule_id'=auto_rule::text;
    IF NOT (rule_record @> jsonb_build_object('merchant','Edited template','version',2,'amount','15','frequency','weekly',
            'mode','automatic','status','active','starts_on',local_date,'next_on',local_date+7,'label_id',l))
       OR NOT (occurrence_record @> jsonb_build_object('purchase_id',purchase,'purchase_version',1,'id',purchase,
            'scheduled_on',local_date,'status','posted','resolution','automatic','version',2,'label_id',l,
            'amount','120.10','allocations',split))
       OR NOT EXISTS(SELECT FROM jsonb_array_elements(backup->'recurring_rules') r
            WHERE r @> jsonb_build_object('id',paused_rule,'status','ended','frequency','monthly','anchor_day',31))
       OR NOT EXISTS(SELECT FROM jsonb_array_elements(backup->'labels') x WHERE x @> jsonb_build_object('id',l,'archived',true))
       OR NOT EXISTS(SELECT FROM jsonb_array_elements(backup->'subcategories') x WHERE x @> jsonb_build_object('id',sub,'category_id',b))
       OR NOT EXISTS(SELECT FROM jsonb_array_elements(backup->'purchases') p WHERE p @> jsonb_build_object(
            'id',purchase,'version',1,'voided',false,'amount','120.10'))
       OR NOT EXISTS(SELECT FROM jsonb_array_elements(backup->'purchases') p WHERE p @> jsonb_build_object(
            'id',purchase,'version',2,'voided',true))
       OR (SELECT count(*) FROM jsonb_array_elements(backup->'purchases') p WHERE p->>'id'=purchase::text)<>2 THEN
        RAISE EXCEPTION 'Rule and occurrence snapshot or historical purchase pointer is wrong';
    END IF;
    SELECT item INTO STRICT linked FROM jsonb_array_elements(backup->'recurring_occurrences') item
        WHERE item @> jsonb_build_object('rule_id',link_rule,'status','posted','resolution','link',
            'purchase_id',manual,'purchase_version',1);
    IF linked->>'id'=manual::text OR linked->>'resolved_by' IS DISTINCT FROM sobio.subject()::text
       OR linked->>'resolved_at' IS NULL
       OR (SELECT count(*) FROM jsonb_array_elements(backup->'purchases') p WHERE p->>'id'=manual::text)<>1
       OR NOT EXISTS(SELECT FROM jsonb_array_elements(backup->'recurring_occurrences') o WHERE o @> jsonb_build_object(
           'rule_id',skip_rule,'status','skipped','resolution','skip','purchase_id',NULL::uuid))
       OR NOT EXISTS(SELECT FROM jsonb_array_elements(backup->'recurring_occurrences') o WHERE o @> jsonb_build_object(
           'rule_id',archived_rule,'status','pending','needs_attention',true,'purchase_id',NULL::uuid))
       OR NOT EXISTS(SELECT FROM jsonb_array_elements(backup->'recurring_occurrences') o WHERE o @> jsonb_build_object(
           'rule_id',review_rule,'status','posted','resolution','confirm','amount','16.25','version',3)) THEN
        RAISE EXCEPTION 'Export missed a pending, skipped, confirmed or linked occurrence';
    END IF;

    IF has_table_privilege('authenticated','sobio.recurring_rules','INSERT') OR
       has_table_privilege('authenticated','sobio.recurring_occurrences','SELECT') OR
       has_function_privilege('anon','sobio_api.process_recurring(uuid)','EXECUTE') OR
       has_function_privilege('authenticated','sobio.generate_recurring(sobio.recurring_rules,date)','EXECUTE') THEN
        RAISE EXCEPTION 'Unexpected recurring permissions';
    END IF;
END $$;
SET CONSTRAINTS ALL IMMEDIATE;
SELECT set_config('request.jwt.claims',jsonb_build_object('sub',:'viewer')::text,true);
DO $$
DECLARE h uuid:=sobio.selected_household(); other uuid:='bbbbbbbb-0000-4000-8000-000000000002';
    d jsonb; today date; label uuid; rule uuid:=gen_random_uuid(); parts jsonb;
BEGIN
    d:=sobio_api.process_recurring(h);
    IF jsonb_array_length(d->'pending')<>1 THEN RAISE EXCEPTION 'Viewer cannot read pending'; END IF;
    IF jsonb_array_length(sobio_api.export_planner(h)->'recurring_occurrences')=0 THEN
        RAISE EXCEPTION 'Viewer cannot export recurring records';
    END IF;
    BEGIN
        PERFORM sobio_api.resolve_recurring(h,(d#>>'{pending,0,id}')::uuid,1,'skip');
        RAISE EXCEPTION 'Viewer wrote'; EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    PERFORM set_config('request.headers',jsonb_build_object('x-sobio-household',other)::text,true);
    IF NOT (sobio_api.export_planner(other) @> '{"recurring_timezone":null,"recurring_rules":[],"recurring_occurrences":[]}'::jsonb)
       OR jsonb_array_length(sobio_api.export_planner(other)->'recurring_rules')<>0
       OR jsonb_array_length(sobio_api.export_planner(other)->'recurring_occurrences')<>0 THEN
        RAISE EXCEPTION 'Empty household export leaked recurring data';
    END IF;
    IF jsonb_array_length(sobio_api.process_recurring(sobio.selected_household())->'rules')<>0 THEN
        RAISE EXCEPTION 'Dual household leak';
    END IF;
    BEGIN
        PERFORM sobio_api.process_recurring(h);
        RAISE EXCEPTION 'Conflicting household read'; EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM sobio_api.export_planner(h);
        RAISE EXCEPTION 'Conflicting household export'; EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    PERFORM sobio_api.set_recurring_timezone(other,'UTC');
    today:=(sobio_api.process_recurring(other)->>'today')::date;
    label:=sobio_api.manage_definition(other,'debit',NULL,'Other household debit','',false);
    parts:=jsonb_build_array(jsonb_build_object('split_id',gen_random_uuid(),
        'category_id','cccccccc-0000-4000-8000-000000000002','amount','1.00'));
    PERFORM sobio_api.save_recurring_rule(other,rule,0,'Other household rule',1,label,parts,today,'weekly',NULL,'confirmation');
    PERFORM sobio_api.process_recurring(other);
    d:=sobio_api.export_planner(other);
    IF jsonb_array_length(d->'recurring_rules')<>1 OR jsonb_array_length(d->'recurring_occurrences')<>1
       OR d#>>'{recurring_rules,0,id}' IS DISTINCT FROM rule::text
       OR d#>>'{recurring_occurrences,0,rule_id}' IS DISTINCT FROM rule::text THEN
        RAISE EXCEPTION 'Other household recurring export is incomplete or mixed';
    END IF;
    PERFORM set_config('request.headers',jsonb_build_object('x-sobio-household',h)::text,true);
    d:=sobio_api.export_planner(h);
    IF EXISTS(SELECT FROM jsonb_array_elements(d->'recurring_rules') r WHERE r->>'id'=rule::text)
       OR EXISTS(SELECT FROM jsonb_array_elements(d->'recurring_occurrences') o WHERE o->>'rule_id'=rule::text) THEN
        RAISE EXCEPTION 'Dual member received another household in export';
    END IF;
END $$;
SELECT set_config('request.headers',jsonb_build_object('x-sobio-household',:'home')::text,true),
       set_config('request.jwt.claims',jsonb_build_object('sub',:'editor')::text,true);
DO $$
BEGIN
    BEGIN
        PERFORM sobio_api.process_recurring(sobio.selected_household());
        RAISE EXCEPTION 'Revoked member accessed rules'; EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
    BEGIN
        PERFORM sobio_api.export_planner(sobio.selected_household());
        RAISE EXCEPTION 'Revoked member exported rules'; EXCEPTION WHEN insufficient_privilege THEN NULL;
    END;
END $$;
ROLLBACK;
\o
\echo PASS recurring cadence, timezone, forward-only catch-up, splits, audit, pending edits, skip, link, pause and RLS
\echo PASS recurring export completeness, purchase revision links, dual membership isolation and revocation
