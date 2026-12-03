BEGIN;

-- Only fixed-command functions assume this role. It has no platform role memberships.
CREATE ROLE sobio_planner_writer NOLOGIN NOSUPERUSER NOBYPASSRLS;
GRANT USAGE ON SCHEMA sobio TO sobio_planner_writer;
GRANT EXECUTE ON FUNCTION sobio.selected_household() TO sobio_planner_writer;
-- The foundation's definer belongs to a separate restricted role. It grants
-- no further grant option. Read just the writer's own live membership under RLS.
GRANT SELECT (household_id,user_id,member_role,revoked_at) ON sobio.household_members TO sobio_planner_writer;
CREATE POLICY planner_own_membership ON sobio.household_members FOR SELECT TO sobio_planner_writer
    USING (household_id=(SELECT sobio.selected_household()) AND user_id=(SELECT auth.uid())
           AND revoked_at IS NULL AND coalesce((SELECT auth.jwt())->>'is_anonymous','false')='false');
CREATE FUNCTION sobio.planner_role(h uuid) RETURNS text
LANGUAGE sql STABLE SECURITY INVOKER SET search_path=pg_catalog,pg_temp
RETURN (SELECT m.member_role FROM sobio.household_members m
    WHERE m.household_id=h AND m.user_id=auth.uid() AND m.revoked_at IS NULL);
REVOKE ALL ON FUNCTION sobio.planner_role(uuid) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION sobio.planner_role(uuid) TO authenticated,sobio_planner_writer;
GRANT SELECT (household_id,id,archived),INSERT (household_id,name) ON sobio.categories TO sobio_planner_writer;
CREATE POLICY planner_category_read ON sobio.categories FOR SELECT TO sobio_planner_writer
    USING (sobio.planner_role(household_id) IN ('owner','editor'));
CREATE POLICY planner_category_insert ON sobio.categories FOR INSERT TO sobio_planner_writer
    WITH CHECK (sobio.planner_role(household_id) IN ('owner','editor'));
CREATE DOMAIN sobio.dollars AS numeric
    CHECK (VALUE >= 0 AND VALUE <= 999999999999.99 AND VALUE = trunc(VALUE, 2));

CREATE TABLE sobio.payment_labels (
    household_id uuid NOT NULL REFERENCES sobio.households,
    id uuid NOT NULL DEFAULT gen_random_uuid(),
    name text NOT NULL CHECK (length(btrim(name)) BETWEEN 1 AND 80),
    kind text NOT NULL CHECK (kind IN ('credit','debit')),
    PRIMARY KEY (household_id,id)
);
CREATE UNIQUE INDEX payment_label_name ON sobio.payment_labels (household_id,lower(btrim(name)));

-- Every save is a complete immutable monthly plan. Version one is the original.
CREATE TABLE sobio.plans (
    household_id uuid NOT NULL REFERENCES sobio.households,
    month date NOT NULL CHECK (isfinite(month) AND extract(day FROM month)=1),
    version integer NOT NULL CHECK (version > 0),
    income sobio.dollars NOT NULL,
    savings sobio.dollars NOT NULL,
    actor uuid NOT NULL DEFAULT auth.uid(),
    recorded_at timestamptz NOT NULL DEFAULT statement_timestamp(),
    PRIMARY KEY (household_id,month,version)
);
CREATE TABLE sobio.budgets (
    household_id uuid NOT NULL,
    month date NOT NULL,
    version integer NOT NULL,
    category_id uuid NOT NULL,
    amount sobio.dollars NOT NULL,
    PRIMARY KEY (household_id,month,version,category_id),
    FOREIGN KEY (household_id,month,version) REFERENCES sobio.plans,
    FOREIGN KEY (household_id,category_id) REFERENCES sobio.categories
);
-- One full-amount category per purchase in this release. Every change appends
-- its own fact, including on void. No separate write can lose the audit record.
CREATE TABLE sobio.purchase_revisions (
    household_id uuid NOT NULL,
    id uuid NOT NULL,
    version integer NOT NULL CHECK (version > 0),
    purchased_on date NOT NULL CHECK (isfinite(purchased_on)),
    amount sobio.dollars NOT NULL CHECK (amount > 0),
    category_id uuid NOT NULL,
    label_id uuid NOT NULL,
    merchant text NOT NULL CHECK (length(merchant)<=160),
    notes text NOT NULL CHECK (length(notes)<=2000),
    voided boolean NOT NULL,
    actor uuid NOT NULL DEFAULT auth.uid(),
    recorded_at timestamptz NOT NULL DEFAULT statement_timestamp(),
    PRIMARY KEY (household_id,id,version),
    FOREIGN KEY (household_id,category_id) REFERENCES sobio.categories,
    FOREIGN KEY (household_id,label_id) REFERENCES sobio.payment_labels
);

DO $acl$
DECLARE tab text;
BEGIN
    FOREACH tab IN ARRAY ARRAY['payment_labels','plans','budgets','purchase_revisions'] LOOP
        EXECUTE format('ALTER TABLE sobio.%I ENABLE ROW LEVEL SECURITY',tab);
        EXECUTE format('ALTER TABLE sobio.%I FORCE ROW LEVEL SECURITY',tab);
        EXECUTE format('REVOKE ALL ON sobio.%I FROM PUBLIC, anon, authenticated, service_role',tab);
        EXECUTE format('GRANT SELECT ON sobio.%I TO authenticated,sobio_planner_writer',tab);
        EXECUTE format('GRANT INSERT ON sobio.%I TO sobio_planner_writer',tab);
        EXECUTE format('CREATE POLICY scoped_read ON sobio.%I FOR SELECT TO authenticated,sobio_planner_writer
            USING (sobio.planner_role(household_id) IS NOT NULL)',tab);
        EXECUTE format('CREATE POLICY scoped_write ON sobio.%I FOR INSERT TO sobio_planner_writer
            WITH CHECK (sobio.planner_role(household_id) IN (''owner'',''editor''))',tab);
    END LOOP;
END $acl$;

CREATE FUNCTION sobio.require_scope(h uuid, writing boolean DEFAULT false) RETURNS text
LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path=pg_catalog,pg_temp AS $$
DECLARE membership text := sobio.planner_role(h);
BEGIN
    IF h IS NULL OR h IS DISTINCT FROM sobio.selected_household() OR membership IS NULL
       OR (writing AND membership NOT IN ('owner','editor')) THEN
        RAISE EXCEPTION 'Household access denied' USING ERRCODE='42501';
    END IF;
    RETURN membership;
END $$;

CREATE FUNCTION sobio_api.add_definition(target_household uuid, kind text, name text) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE new_id uuid;
BEGIN
    PERFORM sobio.require_scope(target_household,true);
    IF length(btrim(name)) NOT BETWEEN 1 AND 80 THEN RAISE EXCEPTION 'Invalid name' USING ERRCODE='22023'; END IF;
    IF kind='category' THEN
        INSERT INTO sobio.categories(household_id,name) VALUES(target_household,btrim(name)) RETURNING id INTO new_id;
    ELSE
        INSERT INTO sobio.payment_labels(household_id,kind,name) VALUES(target_household,kind,btrim(name)) RETURNING id INTO new_id;
    END IF;
    RETURN new_id;
END $$;

CREATE FUNCTION sobio_api.save_plan(target_household uuid, plan_month date, expected_version integer,
    planned_income numeric, planned_savings numeric, allocations jsonb) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE latest integer;
BEGIN
    PERFORM sobio.require_scope(target_household,true);
    SELECT coalesce(max(version),0) INTO latest FROM sobio.plans WHERE household_id=target_household AND month=plan_month;
    IF expected_version IS DISTINCT FROM latest THEN
        RAISE EXCEPTION 'Plan changed. Reload before saving.' USING ERRCODE='40001';
    END IF;
    IF jsonb_typeof(allocations) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION 'Supply category amounts' USING ERRCODE='22023';
    END IF;
    INSERT INTO sobio.plans(household_id,month,version,income,savings)
        VALUES(target_household,plan_month,latest+1,planned_income,planned_savings);
    -- Values are decimal strings. Composite keys prevent cross-household allocations.
    INSERT INTO sobio.budgets(household_id,month,version,category_id,amount)
        SELECT target_household,plan_month,latest+1,key::uuid,value::numeric FROM jsonb_each_text(allocations);
    IF (SELECT sum(amount) FROM sobio.budgets WHERE household_id=target_household AND month=plan_month
        AND version=latest+1) > greatest(0,planned_income-planned_savings) THEN
        RAISE EXCEPTION 'Category budgets exceed available planned funds' USING ERRCODE='22023';
    END IF;
    RETURN latest+1;
END $$;

CREATE FUNCTION sobio_api.save_purchase(target_household uuid, purchase_id uuid, expected_version integer,
    purchase_date date, purchase_amount numeric, category uuid, paid_with uuid, merchant_name text, note text) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE previous sobio.purchase_revisions;
BEGIN
    PERFORM sobio.require_scope(target_household,true);
    SELECT * INTO previous FROM sobio.purchase_revisions WHERE household_id=target_household AND id=purchase_id
        ORDER BY version DESC LIMIT 1;
    IF expected_version IS DISTINCT FROM coalesce(previous.version,0) OR previous.voided THEN
        RAISE EXCEPTION 'Purchase changed. Reload before saving.' USING ERRCODE='40001';
    END IF;
    IF NOT EXISTS (SELECT FROM sobio.categories WHERE household_id=target_household AND id=category
                   AND (NOT archived OR id=previous.category_id)) THEN
        RAISE EXCEPTION 'Choose an active household category' USING ERRCODE='22023';
    END IF;
    INSERT INTO sobio.purchase_revisions(household_id,id,version,purchased_on,amount,category_id,label_id,merchant,notes,voided)
        VALUES(target_household,purchase_id,expected_version+1,purchase_date,purchase_amount,category,paid_with,merchant_name,note,false);
    RETURN expected_version+1;
END $$;

CREATE FUNCTION sobio_api.void_purchase(target_household uuid, purchase_id uuid, expected_version integer) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE previous sobio.purchase_revisions;
BEGIN
    PERFORM sobio.require_scope(target_household,true);
    SELECT * INTO previous FROM sobio.purchase_revisions WHERE household_id=target_household AND id=purchase_id
        ORDER BY version DESC LIMIT 1;
    IF previous.version IS NULL OR previous.version IS DISTINCT FROM expected_version OR previous.voided THEN
        RAISE EXCEPTION 'Purchase changed. Reload before voiding.' USING ERRCODE='40001';
    END IF;
    INSERT INTO sobio.purchase_revisions(household_id,id,version,purchased_on,amount,category_id,label_id,merchant,notes,voided)
        VALUES(target_household,purchase_id,previous.version+1,previous.purchased_on,previous.amount,previous.category_id,
               previous.label_id,previous.merchant,previous.notes,true);
    RETURN previous.version+1;
END $$;

-- Return one JSON object from one database snapshot. Encode every monetary field
-- as text before PostgREST or the browser can convert it to binary floating point.
CREATE FUNCTION sobio_api.month_view(target_household uuid, plan_month date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path=pg_catalog,pg_temp AS $$
DECLARE membership text := sobio.require_scope(target_household);
BEGIN
    IF plan_month IS NULL OR extract(day FROM plan_month)<>1 OR NOT isfinite(plan_month) THEN
        RAISE EXCEPTION 'Choose a calendar month' USING ERRCODE='22023';
    END IF;
    RETURN (WITH snapshots AS (
        SELECT p.version, jsonb_build_object('version',p.version,'income',p.income::text,'savings',p.savings::text,
            'actor',p.actor,'recorded_at',p.recorded_at,'allocations',coalesce((SELECT jsonb_object_agg(category_id,amount::text)
            FROM sobio.budgets b WHERE (b.household_id,b.month,b.version)=(p.household_id,p.month,p.version)),'{}'::jsonb)) AS snapshot
        FROM sobio.plans p WHERE p.household_id=target_household AND p.month=plan_month
    ), latest AS (
        SELECT DISTINCT ON (id) * FROM sobio.purchase_revisions WHERE household_id=target_household ORDER BY id,version DESC
    ), monthly AS (
        SELECT * FROM latest WHERE purchased_on >= plan_month AND purchased_on < plan_month+interval '1 month'
    )
    SELECT jsonb_build_object('household',(SELECT name FROM sobio.households WHERE id=target_household),'role',membership,
        'categories',coalesce((SELECT jsonb_agg(to_jsonb(c)-'household_id' ORDER BY name,id) FROM sobio.categories c WHERE household_id=target_household),'[]'::jsonb),
        'labels',coalesce((SELECT jsonb_agg(to_jsonb(l)-'household_id' ORDER BY name,id) FROM sobio.payment_labels l WHERE household_id=target_household),'[]'::jsonb),
        'plan',(SELECT snapshot FROM snapshots ORDER BY version DESC LIMIT 1),
        'plan_history',coalesce((SELECT jsonb_agg(snapshot ORDER BY version DESC) FROM snapshots),'[]'::jsonb),
        'purchases',coalesce((SELECT jsonb_agg((to_jsonb(m)-'household_id') || jsonb_build_object('amount',amount::text)
            ORDER BY purchased_on DESC,recorded_at DESC,id) FROM monthly m),'[]'::jsonb)));
END $$;

CREATE FUNCTION sobio_api.purchase_history(target_household uuid, purchase_id uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path=pg_catalog,pg_temp AS $$
BEGIN
    PERFORM sobio.require_scope(target_household);
    RETURN coalesce((SELECT jsonb_agg((to_jsonb(r)-'household_id') || jsonb_build_object('amount',amount::text) ORDER BY version DESC)
        FROM sobio.purchase_revisions r WHERE household_id=target_household AND id=purchase_id),'[]'::jsonb);
END $$;

CREATE FUNCTION sobio_api.export_planner(target_household uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path=pg_catalog,pg_temp AS $$
BEGIN
    PERFORM sobio.require_scope(target_household);
    RETURN jsonb_build_object('format','sobio-personal-v1','exported_at',statement_timestamp(),
        'household',(SELECT to_jsonb(h) FROM sobio.households h WHERE id=target_household),
        'categories',coalesce((SELECT jsonb_agg(to_jsonb(c)) FROM sobio.categories c WHERE household_id=target_household),'[]'::jsonb),
        'subcategories',coalesce((SELECT jsonb_agg(to_jsonb(s)) FROM sobio.subcategories s WHERE household_id=target_household),'[]'::jsonb),
        'labels',coalesce((SELECT jsonb_agg(to_jsonb(l)) FROM sobio.payment_labels l WHERE household_id=target_household),'[]'::jsonb),
        'plans',coalesce((SELECT jsonb_agg(to_jsonb(p)||jsonb_build_object('income',income::text,'savings',savings::text) ORDER BY month,version)
            FROM sobio.plans p WHERE household_id=target_household),'[]'::jsonb),
        'budgets',coalesce((SELECT jsonb_agg(to_jsonb(b)||jsonb_build_object('amount',amount::text) ORDER BY month,version,category_id)
            FROM sobio.budgets b WHERE household_id=target_household),'[]'::jsonb),
        'purchases',coalesce((SELECT jsonb_agg(to_jsonb(r)||jsonb_build_object('amount',amount::text) ORDER BY id,version)
            FROM sobio.purchase_revisions r WHERE household_id=target_household),'[]'::jsonb));
END $$;

GRANT sobio_planner_writer TO CURRENT_USER WITH SET TRUE, INHERIT FALSE;
GRANT CREATE ON SCHEMA sobio_api TO sobio_planner_writer;
DO $grants$
DECLARE fn regprocedure;
BEGIN
    FOR fn IN SELECT oid::regprocedure FROM pg_proc WHERE pronamespace='sobio_api'::regnamespace
        AND proname IN ('add_definition','save_plan','save_purchase','void_purchase','month_view','purchase_history','export_planner')
    LOOP
        EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC,anon,authenticated,service_role',fn);
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated',fn);
        IF (SELECT prosecdef FROM pg_proc WHERE oid=fn) THEN
            EXECUTE format('ALTER FUNCTION %s OWNER TO sobio_planner_writer',fn);
        END IF;
    END LOOP;
END $grants$;
REVOKE CREATE ON SCHEMA sobio_api FROM sobio_planner_writer;
REVOKE sobio_planner_writer FROM CURRENT_USER;
REVOKE ALL ON FUNCTION sobio.require_scope(uuid,boolean) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION sobio.require_scope(uuid,boolean) TO authenticated,sobio_planner_writer;
NOTIFY pgrst,'reload schema';
COMMIT;
