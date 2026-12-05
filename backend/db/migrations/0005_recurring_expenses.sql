BEGIN;

CREATE TABLE sobio.recurring_timezone (
    household_id uuid PRIMARY KEY REFERENCES sobio.households,
    timezone text NOT NULL
);

CREATE TABLE sobio.recurring_rules (
    household_id uuid NOT NULL REFERENCES sobio.households,
    id uuid NOT NULL,
    version integer NOT NULL CHECK (version > 0),
    merchant text NOT NULL CHECK (length(btrim(merchant)) BETWEEN 1 AND 160),
    amount sobio.dollars NOT NULL CHECK (amount > 0),
    label_id uuid NOT NULL,
    allocations jsonb NOT NULL,
    starts_on date NOT NULL CHECK (isfinite(starts_on)),
    created_on date NOT NULL CHECK (isfinite(created_on)),
    next_on date NOT NULL CHECK (isfinite(next_on)),
    frequency text NOT NULL CHECK (frequency IN ('weekly','monthly')),
    anchor_day integer,
    mode text NOT NULL CHECK (mode IN ('automatic','confirmation')),
    status text NOT NULL CHECK (status IN ('active','paused','ended')),
    eligible_from date NOT NULL CHECK (isfinite(eligible_from)),
    PRIMARY KEY (household_id,id),
    FOREIGN KEY (household_id,label_id) REFERENCES sobio.payment_labels,
    CHECK (starts_on >= created_on AND eligible_from >= created_on AND next_on >= greatest(starts_on,eligible_from)),
    CHECK ((frequency='weekly' AND anchor_day IS NULL)
        OR (frequency='monthly' AND anchor_day IS NOT NULL AND anchor_day BETWEEN 1 AND 31))
);

CREATE TABLE sobio.recurring_occurrences (
    household_id uuid NOT NULL,
    id uuid NOT NULL DEFAULT gen_random_uuid(),
    rule_id uuid NOT NULL,
    scheduled_on date NOT NULL CHECK (isfinite(scheduled_on)),
    version integer NOT NULL DEFAULT 1 CHECK (version > 0),
    merchant text NOT NULL CHECK (length(btrim(merchant)) BETWEEN 1 AND 160),
    amount sobio.dollars NOT NULL CHECK (amount > 0),
    label_id uuid NOT NULL,
    allocations jsonb NOT NULL,
    status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','posted','skipped')),
    needs_attention boolean NOT NULL DEFAULT false,
    resolution text CHECK (resolution IN ('automatic','confirm','link','skip')),
    resolved_by uuid,
    resolved_at timestamptz,
    purchase_id uuid,
    purchase_version integer,
    PRIMARY KEY (household_id,id),
    UNIQUE (household_id,rule_id,scheduled_on),
    UNIQUE (household_id,purchase_id),
    FOREIGN KEY (household_id,rule_id) REFERENCES sobio.recurring_rules,
    FOREIGN KEY (household_id,label_id) REFERENCES sobio.payment_labels,
    FOREIGN KEY (household_id,purchase_id,purchase_version) REFERENCES sobio.purchase_revisions,
    CHECK ((status='pending' AND resolution IS NULL AND resolved_by IS NULL AND resolved_at IS NULL)
        OR (status='posted' AND resolution IS NOT NULL AND resolution IN ('automatic','confirm','link')
            AND resolved_by IS NOT NULL AND resolved_at IS NOT NULL)
        OR (status='skipped' AND resolution IS NOT NULL AND resolution='skip'
            AND resolved_by IS NOT NULL AND resolved_at IS NOT NULL)),
    CHECK ((status='posted')=(purchase_id IS NOT NULL)),
    CHECK ((purchase_id IS NULL)=(purchase_version IS NULL))
);
CREATE INDEX recurring_pending ON sobio.recurring_occurrences(household_id,scheduled_on) WHERE status='pending';

DO $acl$
DECLARE tab text;
BEGIN
    FOREACH tab IN ARRAY ARRAY['recurring_timezone','recurring_rules','recurring_occurrences'] LOOP
        EXECUTE format('ALTER TABLE sobio.%I ENABLE ROW LEVEL SECURITY',tab);
        EXECUTE format('ALTER TABLE sobio.%I FORCE ROW LEVEL SECURITY',tab);
        EXECUTE format('REVOKE ALL ON sobio.%I FROM PUBLIC,anon,authenticated,service_role',tab);
        EXECUTE format('GRANT SELECT,INSERT,UPDATE ON sobio.%I TO sobio_planner_writer',tab);
        EXECUTE format('CREATE POLICY scoped_read ON sobio.%I FOR SELECT TO sobio_planner_writer
            USING (sobio.planner_role(household_id) IS NOT NULL)',tab);
        EXECUTE format('CREATE POLICY scoped_insert ON sobio.%I FOR INSERT TO sobio_planner_writer
            WITH CHECK (sobio.planner_role(household_id) IN (%s))',tab,
            CASE WHEN tab='recurring_timezone' THEN '''owner''' ELSE '''owner'',''editor''' END);
        EXECUTE format('CREATE POLICY scoped_update ON sobio.%I FOR UPDATE TO sobio_planner_writer
            USING (sobio.planner_role(household_id) IN (%s))',tab,
            CASE WHEN tab='recurring_timezone' THEN '''owner''' ELSE '''owner'',''editor''' END);
    END LOOP;
END $acl$;

-- Every schedule mutation locks the same household first. Purchase posting also
-- uses the existing per-purchase lock. Ordinary purchases stay independent.
CREATE FUNCTION sobio.lock_recurring(h uuid) RETURNS void
LANGUAGE sql SET search_path=pg_catalog,pg_temp AS $$
    SELECT pg_advisory_xact_lock(hashtextextended('sobio recurring:'||h::text,0))
$$;

CREATE FUNCTION sobio.recurring_on_or_after(first_date date, cadence text, anchor integer, cutoff date)
RETURNS date LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog,pg_temp AS $$
DECLARE month_start date; candidate date;
BEGIN
    IF first_date>=cutoff THEN RETURN first_date; END IF;
    IF cadence='weekly' THEN RETURN first_date+((cutoff-first_date+6)/7)*7; END IF;
    month_start:=date_trunc('month',cutoff::timestamp)::date;
    candidate:=least(month_start+anchor-1,(month_start+interval '1 month')::date-1);
    IF candidate>=cutoff AND date_trunc('month',first_date::timestamp)::date<month_start THEN
        RETURN candidate;
    END IF;
    month_start:=(month_start+interval '1 month')::date;
    RETURN least(month_start+anchor-1,(month_start+interval '1 month')::date-1);
END $$;

CREATE FUNCTION sobio.check_recurring_details(h uuid, merchant text, total numeric, label uuid, parts jsonb)
RETURNS jsonb LANGUAGE plpgsql SET search_path=pg_catalog,pg_temp AS $$
DECLARE allocated numeric; invalid boolean;
BEGIN
    IF merchant IS NULL OR length(btrim(merchant)) NOT BETWEEN 1 AND 160 OR total IS NULL
       OR total::sobio.dollars<=0 OR jsonb_typeof(parts) IS DISTINCT FROM 'array' THEN
        RAISE EXCEPTION 'Enter a description, positive amount and valid allocations' USING ERRCODE='22023';
    END IF;
    IF NOT EXISTS (SELECT FROM sobio.payment_labels WHERE (household_id,id)=(h,label) AND NOT archived) THEN
        RAISE EXCEPTION 'Choose an active payment label' USING ERRCODE='22023';
    END IF;
    SELECT sum(s.amount), bool_or(s.split_id IS NULL OR s.amount IS NULL OR s.amount::sobio.dollars<=0
                    OR c.id IS NULL OR (s.subcategory_id IS NOT NULL AND sub.id IS NULL))
              OR count(DISTINCT s.split_id)<>count(*)
    INTO allocated,invalid
    FROM jsonb_to_recordset(parts) AS s(split_id uuid,category_id uuid,subcategory_id uuid,amount numeric)
    LEFT JOIN sobio.categories c ON (c.household_id,c.id)=(h,s.category_id) AND NOT c.archived
    LEFT JOIN sobio.subcategories sub ON (sub.household_id,sub.category_id,sub.id)=(h,s.category_id,s.subcategory_id)
        AND NOT sub.archived;
    IF allocated IS DISTINCT FROM total OR invalid THEN
        RAISE EXCEPTION 'Use active categories and distinct positive allocations totaling the expense' USING ERRCODE='22023';
    END IF;
    RETURN (SELECT jsonb_agg(jsonb_build_object('split_id',(item->>'split_id')::uuid,
        'category_id',(item->>'category_id')::uuid,'subcategory_id',(item->>'subcategory_id')::uuid,
        'amount',((item->>'amount')::numeric)::text) ORDER BY position)
        FROM jsonb_array_elements(parts) WITH ORDINALITY AS lines(item,position));
END $$;

CREATE FUNCTION sobio.post_recurring(o sobio.recurring_occurrences, method text) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog,pg_temp AS $$
BEGIN
    PERFORM sobio_api.save_allocated_purchase(o.household_id,o.id,0,o.scheduled_on,o.amount,
        o.allocations,o.label_id,o.merchant,'Recurring expense');
    UPDATE sobio.recurring_occurrences SET status='posted',version=version+1,resolution=method,
        resolved_by=sobio.subject(),resolved_at=statement_timestamp(),purchase_id=o.id,purchase_version=1,
        needs_attention=false WHERE (household_id,id)=(o.household_id,o.id);
END $$;

-- Calls are made only by writer-owned commands after scope validation and lock.
CREATE FUNCTION sobio.generate_recurring(r sobio.recurring_rules, through_date date) RETURNS void
LANGUAGE plpgsql SET search_path=pg_catalog,pg_temp AS $$
DECLARE scheduled date:=r.next_on; occurrence sobio.recurring_occurrences;
BEGIN
    IF r.status<>'active' OR scheduled>through_date THEN RETURN; END IF;
    WHILE scheduled<=through_date LOOP
        INSERT INTO sobio.recurring_occurrences(household_id,rule_id,scheduled_on,merchant,amount,label_id,allocations)
        VALUES (r.household_id,r.id,scheduled,r.merchant,r.amount,r.label_id,r.allocations)
        ON CONFLICT (household_id,rule_id,scheduled_on) DO NOTHING RETURNING * INTO occurrence;
        IF FOUND AND r.mode='automatic' THEN
            BEGIN
                PERFORM sobio.post_recurring(occurrence,'automatic');
            EXCEPTION WHEN invalid_parameter_value THEN
                -- Archived payment labels or categories need review.
                UPDATE sobio.recurring_occurrences SET needs_attention=true
                    WHERE (household_id,id)=(occurrence.household_id,occurrence.id);
            END;
        END IF;
        scheduled:=sobio.recurring_on_or_after(scheduled,r.frequency,r.anchor_day,scheduled+1);
    END LOOP;
    UPDATE sobio.recurring_rules SET next_on=scheduled WHERE (household_id,id)=(r.household_id,r.id);
END $$;

CREATE FUNCTION sobio_api.set_recurring_timezone(target_household uuid, zone text) RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
BEGIN
    IF sobio.require_scope(target_household,true)<>'owner' THEN
        RAISE EXCEPTION 'Only an owner can set the household timezone' USING ERRCODE='42501';
    END IF;
    PERFORM sobio.lock_recurring(target_household);
    IF zone IS NULL OR NOT EXISTS (SELECT FROM pg_timezone_names WHERE name=zone) THEN
        RAISE EXCEPTION 'Choose a valid timezone such as America/Regina' USING ERRCODE='22023';
    END IF;
    INSERT INTO sobio.recurring_timezone(household_id,timezone) VALUES(target_household,zone)
    ON CONFLICT (household_id) DO UPDATE SET timezone=excluded.timezone;
    RETURN true;
END $$;

CREATE FUNCTION sobio_api.save_recurring_rule(target_household uuid, rule uuid, expected_version integer,
    description text, expense_amount numeric, paid_with uuid, parts jsonb, start_date date,
    cadence text, monthly_day integer, posting_mode text) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE previous sobio.recurring_rules; local_date date; next_date date;
BEGIN
    PERFORM sobio.require_scope(target_household,true);
    PERFORM sobio.lock_recurring(target_household);
    SELECT (statement_timestamp() AT TIME ZONE timezone)::date INTO local_date
        FROM sobio.recurring_timezone WHERE household_id=target_household;
    IF local_date IS NULL THEN
        RAISE EXCEPTION 'Set the household timezone first' USING ERRCODE='22023';
    END IF;
    SELECT * INTO previous FROM sobio.recurring_rules WHERE (household_id,id)=(target_household,rule);
    IF expected_version IS DISTINCT FROM coalesce(previous.version,0) OR previous.status='ended' THEN
        RAISE EXCEPTION 'Recurring rule changed or ended; reload' USING ERRCODE='40001';
    END IF;
    IF start_date IS NULL OR NOT isfinite(start_date) OR
        (start_date IS DISTINCT FROM previous.starts_on AND start_date<greatest(local_date,previous.created_on)) THEN
        RAISE EXCEPTION 'Choose a start date today or later in the household timezone' USING ERRCODE='22023';
    END IF;
    IF cadence IS NULL OR cadence NOT IN ('weekly','monthly') OR posting_mode IS NULL
        OR posting_mode NOT IN ('automatic','confirmation')
        OR (cadence='weekly' AND monthly_day IS NOT NULL)
        OR (cadence='monthly' AND (monthly_day IS NULL OR monthly_day NOT BETWEEN 1 AND 31)) THEN
        RAISE EXCEPTION 'Choose a valid frequency, anchor day and posting mode' USING ERRCODE='22023';
    END IF;
    parts:=sobio.check_recurring_details(target_household,description,expense_amount,paid_with,parts);
    IF previous.id IS NULL THEN
        INSERT INTO sobio.recurring_rules(household_id,id,version,merchant,amount,label_id,allocations,
            starts_on,created_on,next_on,frequency,anchor_day,mode,status,eligible_from)
        VALUES(target_household,rule,1,btrim(description),expense_amount,paid_with,parts,
            start_date,local_date,start_date,cadence,monthly_day,posting_mode,'active',local_date);
    ELSE
        -- Settle elapsed active dates using the old template. Already generated
        -- pending entries are snapshots, explicitly editable on Overview.
        PERFORM sobio.generate_recurring(previous,local_date-1);
        SELECT next_on INTO next_date FROM sobio.recurring_rules WHERE (household_id,id)=(target_household,rule);
        IF (start_date,cadence,monthly_day) IS DISTINCT FROM (previous.starts_on,previous.frequency,previous.anchor_day) THEN
            next_date:=sobio.recurring_on_or_after(start_date,cadence,monthly_day,greatest(local_date,previous.eligible_from));
        END IF;
        UPDATE sobio.recurring_rules SET version=version+1,merchant=btrim(description),amount=expense_amount,
            label_id=paid_with,allocations=parts,starts_on=start_date,next_on=next_date,
            frequency=cadence,anchor_day=monthly_day,mode=posting_mode WHERE (household_id,id)=(target_household,rule);
    END IF;
    RETURN expected_version+1;
END $$;

CREATE FUNCTION sobio_api.set_recurring_status(target_household uuid, rule uuid, expected_version integer,
    new_status text) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE previous sobio.recurring_rules; local_date date; next_date date; floor_date date;
BEGIN
    PERFORM sobio.require_scope(target_household,true);
    PERFORM sobio.lock_recurring(target_household);
    SELECT * INTO previous FROM sobio.recurring_rules WHERE (household_id,id)=(target_household,rule);
    IF previous.id IS NULL THEN RAISE EXCEPTION 'Recurring rule unavailable' USING ERRCODE='22023'; END IF;
    IF previous.status=new_status THEN RETURN previous.version; END IF;
    IF expected_version IS DISTINCT FROM previous.version OR previous.status='ended' THEN
        RAISE EXCEPTION 'Recurring rule changed or ended; reload' USING ERRCODE='40001';
    END IF;
    IF new_status IS NULL OR new_status NOT IN ('active','paused','ended') THEN
        RAISE EXCEPTION 'Choose an active, paused or ended status' USING ERRCODE='22023';
    END IF;
    SELECT (statement_timestamp() AT TIME ZONE timezone)::date INTO STRICT local_date
        FROM sobio.recurring_timezone WHERE household_id=target_household;
    PERFORM sobio.generate_recurring(previous,local_date-1);
    SELECT next_on INTO next_date FROM sobio.recurring_rules WHERE (household_id,id)=(target_household,rule);
    -- Moving out of active skips the pause date itself. On resumption jump
    -- over all other inactive dates without materializing them.
    floor_date:=greatest(previous.eligible_from,
        CASE WHEN new_status='active' THEN local_date ELSE local_date+1 END);
    next_date:=sobio.recurring_on_or_after(next_date,previous.frequency,previous.anchor_day,floor_date);
    UPDATE sobio.recurring_rules SET status=new_status,version=version+1,next_on=next_date,eligible_from=floor_date
        WHERE (household_id,id)=(target_household,rule);
    RETURN expected_version+1;
END $$;

CREATE FUNCTION sobio_api.process_recurring(target_household uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE membership text; zone text; local_date date; r sobio.recurring_rules;
BEGIN
    membership:=sobio.require_scope(target_household);
    IF membership IN ('owner','editor') THEN PERFORM sobio.lock_recurring(target_household); END IF;
    SELECT timezone INTO zone FROM sobio.recurring_timezone WHERE household_id=target_household;
    local_date:=(statement_timestamp() AT TIME ZONE zone)::date;
    IF membership IN ('owner','editor') AND local_date IS NOT NULL THEN
        FOR r IN SELECT * FROM sobio.recurring_rules
            WHERE household_id=target_household AND status='active' AND next_on<=local_date ORDER BY id
        LOOP
            PERFORM sobio.generate_recurring(r,local_date);
        END LOOP;
    END IF;
    RETURN jsonb_build_object('timezone',zone,'today',local_date,
        'rules',coalesce((SELECT jsonb_agg(to_jsonb(rr)-'household_id'||jsonb_build_object('amount',rr.amount::text,
                'next_on',CASE WHEN rr.status='active' THEN rr.next_on END) ORDER BY rr.merchant,rr.id)
            FROM sobio.recurring_rules rr WHERE rr.household_id=target_household),'[]'::jsonb),
        'pending',coalesce((SELECT jsonb_agg(to_jsonb(o)-'household_id'||jsonb_build_object('amount',o.amount::text)
                ORDER BY o.scheduled_on,o.id)
            FROM sobio.recurring_occurrences o WHERE o.household_id=target_household AND o.status='pending'),'[]'::jsonb));
END $$;

CREATE FUNCTION sobio.link_recurring(o sobio.recurring_occurrences, existing_purchase uuid)
RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog,pg_temp AS $$
DECLARE p sobio.purchase_revisions;
BEGIN
    IF existing_purchase IS NULL THEN
        RAISE EXCEPTION 'Choose a recorded purchase on the scheduled date' USING ERRCODE='22023';
    END IF;
    PERFORM sobio.lock_purchase(o.household_id,existing_purchase);
    SELECT * INTO p FROM sobio.purchase_revisions WHERE (household_id,id)=(o.household_id,existing_purchase)
        ORDER BY version DESC LIMIT 1;
    IF p.id IS NULL OR p.voided OR p.purchased_on<>o.scheduled_on THEN
        RAISE EXCEPTION 'Choose a recorded purchase on the scheduled date' USING ERRCODE='22023';
    END IF;
    UPDATE sobio.recurring_occurrences SET status='posted',resolution='link',version=version+1,
        resolved_by=sobio.subject(),resolved_at=statement_timestamp(),purchase_id=p.id,purchase_version=p.version,
        needs_attention=false WHERE (household_id,id)=(o.household_id,o.id);
END $$;

-- A purchase explicitly recorded for the next scheduled date can be linked
-- before an automatic run sees it. Scope, version and uniqueness still apply.
CREATE FUNCTION sobio_api.link_next_recurring(target_household uuid, rule uuid, expected_version integer,
    scheduled_date date, existing_purchase uuid) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE r sobio.recurring_rules; o sobio.recurring_occurrences;
BEGIN
    PERFORM sobio.require_scope(target_household,true);
    PERFORM sobio.lock_recurring(target_household);
    SELECT * INTO o FROM sobio.recurring_occurrences
        WHERE (household_id,rule_id,scheduled_on)=(target_household,rule,scheduled_date);
    IF o.resolution='link' AND o.purchase_id=existing_purchase THEN RETURN o.id; END IF;
    SELECT * INTO r FROM sobio.recurring_rules WHERE (household_id,id)=(target_household,rule);
    IF o.id IS NOT NULL OR r.status IS DISTINCT FROM 'active' OR r.version IS DISTINCT FROM expected_version
        OR r.next_on IS DISTINCT FROM scheduled_date THEN
        RAISE EXCEPTION 'Next recurring expense changed; reload' USING ERRCODE='40001';
    END IF;
    INSERT INTO sobio.recurring_occurrences(household_id,rule_id,scheduled_on,merchant,amount,label_id,allocations)
    VALUES(target_household,rule,scheduled_date,r.merchant,r.amount,r.label_id,r.allocations) RETURNING * INTO o;
    PERFORM sobio.link_recurring(o,existing_purchase);
    UPDATE sobio.recurring_rules
    SET next_on=sobio.recurring_on_or_after(scheduled_date,r.frequency,r.anchor_day,scheduled_date+1)
    WHERE (household_id,id)=(target_household,rule);
    RETURN o.id;
END $$;

CREATE FUNCTION sobio_api.resolve_recurring(target_household uuid, occurrence uuid, expected_version integer,
    action text, description text DEFAULT NULL, expense_amount numeric DEFAULT NULL, paid_with uuid DEFAULT NULL,
    parts jsonb DEFAULT NULL, existing_purchase uuid DEFAULT NULL) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE o sobio.recurring_occurrences;
BEGIN
    PERFORM sobio.require_scope(target_household,true);
    PERFORM sobio.lock_recurring(target_household);
    SELECT * INTO o FROM sobio.recurring_occurrences WHERE (household_id,id)=(target_household,occurrence);
    IF o.id IS NULL THEN RAISE EXCEPTION 'Recurring occurrence unavailable' USING ERRCODE='22023'; END IF;
    IF o.resolution=action AND (action<>'link' OR o.purchase_id=existing_purchase) THEN RETURN o.version; END IF;
    IF o.status<>'pending' OR expected_version IS DISTINCT FROM o.version THEN
        RAISE EXCEPTION 'Recurring occurrence changed; reload' USING ERRCODE='40001';
    END IF;
    IF action='edit' THEN
        parts:=sobio.check_recurring_details(target_household,description,expense_amount,paid_with,parts);
        UPDATE sobio.recurring_occurrences SET merchant=btrim(description),amount=expense_amount,
            label_id=paid_with,allocations=parts,version=version+1,needs_attention=false
            WHERE (household_id,id)=(target_household,occurrence);
    ELSIF action='confirm' THEN
        PERFORM sobio.post_recurring(o,'confirm');
    ELSIF action='skip' THEN
        UPDATE sobio.recurring_occurrences SET status='skipped',resolution='skip',version=version+1,
            resolved_by=sobio.subject(),resolved_at=statement_timestamp(),needs_attention=false
            WHERE (household_id,id)=(target_household,occurrence);
    ELSIF action='link' THEN
        PERFORM sobio.link_recurring(o,existing_purchase);
    ELSE
        RAISE EXCEPTION 'Choose a valid recurring action' USING ERRCODE='22023';
    END IF;
    RETURN expected_version+1;
END $$;

-- Keep the original export queries under the caller's permissions. Only the
-- recurring fragment needs the restricted writer's existing SELECT grants.
ALTER FUNCTION sobio_api.export_planner(uuid) RENAME TO export_planner_v3;
ALTER FUNCTION sobio_api.export_planner_v3(uuid) SET SCHEMA sobio;

CREATE FUNCTION sobio.export_recurring(target_household uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
BEGIN
    PERFORM sobio.require_scope(target_household);
    RETURN jsonb_build_object(
        'recurring_timezone',(SELECT timezone FROM sobio.recurring_timezone WHERE household_id=target_household),
        'recurring_rules',coalesce((SELECT jsonb_agg(
            to_jsonb(r)||jsonb_build_object('amount',r.amount::text) ORDER BY r.id)
            FROM sobio.recurring_rules r WHERE r.household_id=target_household),'[]'::jsonb),
        'recurring_occurrences',coalesce((SELECT jsonb_agg(
            to_jsonb(o)||jsonb_build_object('amount',o.amount::text) ORDER BY o.scheduled_on,o.id)
            FROM sobio.recurring_occurrences o WHERE o.household_id=target_household),'[]'::jsonb));
END $$;

CREATE FUNCTION sobio_api.export_planner(target_household uuid) RETURNS jsonb
LANGUAGE sql STABLE SECURITY INVOKER SET search_path=pg_catalog,pg_temp AS $$
    SELECT sobio.export_planner_v3(target_household)||sobio.export_recurring(target_household)
        ||jsonb_build_object('format','sobio-personal-v4')
$$;

REVOKE ALL ON FUNCTION sobio.export_recurring(uuid),sobio_api.export_planner(uuid)
    FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION sobio.export_recurring(uuid),sobio_api.export_planner(uuid) TO authenticated;

-- Match the existing migration's managed role ownership and grant pattern.
REVOKE ALL ON FUNCTION sobio.lock_recurring(uuid),sobio.recurring_on_or_after(date,text,integer,date),
    sobio.check_recurring_details(uuid,text,numeric,uuid,jsonb),sobio.post_recurring(sobio.recurring_occurrences,text),
    sobio.generate_recurring(sobio.recurring_rules,date),sobio.link_recurring(sobio.recurring_occurrences,uuid) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION sobio.lock_recurring(uuid),sobio.recurring_on_or_after(date,text,integer,date),
    sobio.check_recurring_details(uuid,text,numeric,uuid,jsonb),sobio.post_recurring(sobio.recurring_occurrences,text),
    sobio.generate_recurring(sobio.recurring_rules,date),sobio.link_recurring(sobio.recurring_occurrences,uuid) TO sobio_planner_writer;

GRANT sobio_planner_writer TO CURRENT_USER WITH SET TRUE,INHERIT FALSE;
GRANT CREATE ON SCHEMA sobio TO sobio_planner_writer;
ALTER FUNCTION sobio.export_recurring(uuid) OWNER TO sobio_planner_writer;
REVOKE CREATE ON SCHEMA sobio FROM sobio_planner_writer;
GRANT CREATE ON SCHEMA sobio_api TO sobio_planner_writer;
DO $acl$
DECLARE fn regprocedure;
BEGIN
    FOREACH fn IN ARRAY ARRAY[
        'sobio_api.link_next_recurring(uuid,uuid,integer,date,uuid)'::regprocedure,
        'sobio_api.set_recurring_timezone(uuid,text)'::regprocedure,
        'sobio_api.save_recurring_rule(uuid,uuid,integer,text,numeric,uuid,jsonb,date,text,integer,text)'::regprocedure,
        'sobio_api.set_recurring_status(uuid,uuid,integer,text)'::regprocedure,
        'sobio_api.process_recurring(uuid)'::regprocedure,
        'sobio_api.resolve_recurring(uuid,uuid,integer,text,text,numeric,uuid,jsonb,uuid)'::regprocedure
    ] LOOP
        EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC,anon,authenticated,service_role',fn);
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated',fn);
        EXECUTE format('ALTER FUNCTION %s OWNER TO sobio_planner_writer',fn);
    END LOOP;
END $acl$;
REVOKE CREATE ON SCHEMA sobio_api FROM sobio_planner_writer;
REVOKE sobio_planner_writer FROM CURRENT_USER;
NOTIFY pgrst,'reload schema';
COMMIT;
