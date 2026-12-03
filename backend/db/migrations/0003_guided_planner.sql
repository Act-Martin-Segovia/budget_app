BEGIN;
-- The version rows and their foreign keys retain their identities. The old
-- scalar survives as migration evidence; every live read sums target rows.
ALTER TABLE sobio.plans RENAME TO plan_versions;
ALTER TABLE sobio.plan_versions RENAME COLUMN savings TO legacy_savings;
ALTER TABLE sobio.plan_versions ALTER COLUMN legacy_savings DROP NOT NULL;
CREATE TABLE sobio.savings_categories (
    household_id uuid NOT NULL REFERENCES sobio.households,
    id uuid NOT NULL DEFAULT gen_random_uuid(), name text NOT NULL CHECK(length(btrim(name)) BETWEEN 1 AND 80),
    destination text NOT NULL DEFAULT '' CHECK(length(destination)<=160), archived boolean NOT NULL DEFAULT false,
    PRIMARY KEY(household_id,id)
);
CREATE UNIQUE INDEX savings_active_name ON sobio.savings_categories(household_id,lower(btrim(name))) WHERE NOT archived;
CREATE TABLE sobio.targets (
    household_id uuid NOT NULL, month date NOT NULL, version integer NOT NULL, goal_id uuid NOT NULL,
    amount sobio.dollars NOT NULL, PRIMARY KEY(household_id,month,version,goal_id),
    FOREIGN KEY(household_id,month,version) REFERENCES sobio.plan_versions,
    FOREIGN KEY(household_id,goal_id) REFERENCES sobio.savings_categories
);
-- Exclusive DDL lock is held until commit. Owner-only backfill includes all households.
ALTER TABLE sobio.plan_versions NO FORCE ROW LEVEL SECURITY;
INSERT INTO sobio.savings_categories(household_id,name)
    SELECT DISTINCT household_id,'Previously planned savings' FROM sobio.plan_versions WHERE legacy_savings>0;
INSERT INTO sobio.targets SELECT p.household_id,p.month,p.version,g.id,p.legacy_savings
    FROM sobio.plan_versions p JOIN sobio.savings_categories g USING(household_id) WHERE p.legacy_savings>0;
ALTER TABLE sobio.plan_versions FORCE ROW LEVEL SECURITY;
CREATE VIEW sobio.plans WITH(security_invoker=true) AS
    SELECT p.household_id,p.month,p.version,p.income,p.actor,p.recorded_at,
        coalesce((SELECT sum(t.amount) FROM sobio.targets t WHERE
        (t.household_id,t.month,t.version)=(p.household_id,p.month,p.version)),0) AS savings
    FROM sobio.plan_versions p;
REVOKE ALL ON sobio.plans FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON sobio.plans TO authenticated,sobio_planner_writer;
ALTER TABLE sobio.payment_labels ADD COLUMN archived boolean NOT NULL DEFAULT false;

DROP INDEX sobio.payment_label_name;
CREATE UNIQUE INDEX payment_label_name ON sobio.payment_labels(household_id,lower(btrim(name))) WHERE NOT archived;

CREATE FUNCTION sobio.subject() RETURNS uuid LANGUAGE sql STABLE SECURITY INVOKER
    SET search_path=pg_catalog,pg_temp RETURN auth.uid();
REVOKE ALL ON FUNCTION sobio.subject() FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION sobio.subject() TO authenticated,sobio_planner_writer;
-- Separate cached statements for invoker reads and restricted writer commands.
CREATE OR REPLACE FUNCTION sobio.planner_role(h uuid) RETURNS text
LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path=pg_catalog,pg_temp AS $$
BEGIN
    IF current_user='sobio_planner_writer' THEN
        RETURN (SELECT member_role FROM sobio.household_members WHERE household_id=h
                AND user_id=sobio.subject() AND revoked_at IS NULL AND h=sobio.selected_household());
    END IF;
    RETURN sobio.membership_role(h);
END $$;
CREATE TABLE sobio.guide_preferences (
    household_id uuid NOT NULL, user_id uuid NOT NULL DEFAULT sobio.subject(),
    state text NOT NULL CHECK(state IN ('dismissed','completed')), PRIMARY KEY(household_id,user_id),
    FOREIGN KEY(household_id,user_id) REFERENCES sobio.household_members
);
CREATE TABLE sobio.contributions (
    household_id uuid NOT NULL,id uuid NOT NULL,version integer NOT NULL CHECK(version>0),
    date date NOT NULL CHECK(isfinite(date)), goal_id uuid NOT NULL, amount sobio.dollars NOT NULL CHECK(amount>0),
    destination text NOT NULL, notes text NOT NULL CHECK(length(notes)<=2000),voided boolean NOT NULL,
    actor uuid NOT NULL DEFAULT sobio.subject(),recorded_at timestamptz NOT NULL DEFAULT statement_timestamp(),
    PRIMARY KEY(household_id,id,version), FOREIGN KEY(household_id,goal_id) REFERENCES sobio.savings_categories
);
CREATE TABLE sobio.credits (
    household_id uuid NOT NULL,id uuid NOT NULL,version integer NOT NULL CHECK(version>0),
    purchase_id uuid NOT NULL, original_version integer GENERATED ALWAYS AS (1) STORED,
    kind text NOT NULL CHECK(kind IN ('refund','reimbursement')), date date NOT NULL CHECK(isfinite(date)),
    amount numeric NOT NULL CHECK(amount < 0 AND (-amount)::sobio.dollars > 0), label_id uuid,
    notes text NOT NULL CHECK(length(notes)<=2000),voided boolean NOT NULL,
    actor uuid NOT NULL DEFAULT sobio.subject(),recorded_at timestamptz NOT NULL DEFAULT statement_timestamp(),
    PRIMARY KEY(household_id,id,version), FOREIGN KEY(household_id,purchase_id,original_version)
        REFERENCES sobio.purchase_revisions(household_id,id,version),
    FOREIGN KEY(household_id,label_id) REFERENCES sobio.payment_labels
);
CREATE INDEX credits_for_purchase ON sobio.credits(household_id,purchase_id,id,version DESC);
-- Serializable contention point across purchase edits, voids and linked credits.
CREATE TABLE sobio.purchase_locks (
    household_id uuid NOT NULL REFERENCES sobio.households,id uuid NOT NULL, PRIMARY KEY(household_id,id)
);
CREATE TABLE sobio.entry_commands (
    household_id uuid NOT NULL REFERENCES sobio.households,id uuid NOT NULL,payload jsonb NOT NULL,
    actor uuid NOT NULL DEFAULT sobio.subject(),version integer NOT NULL,PRIMARY KEY(household_id,id)
);
DO $$
DECLARE tab text;
BEGIN
    FOREACH tab IN ARRAY ARRAY['savings_categories','targets','contributions','credits','entry_commands','purchase_locks','guide_preferences'] LOOP
        EXECUTE format('ALTER TABLE sobio.%I ENABLE ROW LEVEL SECURITY',tab);
        EXECUTE format('ALTER TABLE sobio.%I FORCE ROW LEVEL SECURITY',tab);
        EXECUTE format('REVOKE ALL ON sobio.%I FROM PUBLIC,anon,authenticated,service_role',tab);
        IF tab='guide_preferences' THEN CONTINUE; END IF;
        EXECUTE format('GRANT SELECT,INSERT ON sobio.%I TO sobio_planner_writer',tab);
        IF tab NOT IN ('entry_commands','purchase_locks') THEN
            EXECUTE format('GRANT SELECT ON sobio.%I TO authenticated',tab);
        END IF;
        EXECUTE format('CREATE POLICY scoped_read ON sobio.%I FOR SELECT TO authenticated,sobio_planner_writer
            USING(sobio.planner_role(household_id) IS NOT NULL)',tab);
        EXECUTE format('CREATE POLICY planner_write ON sobio.%I FOR ALL TO sobio_planner_writer
            USING(sobio.planner_role(household_id) IN (''editor'',''owner''))
            WITH CHECK(sobio.planner_role(household_id) IN (''editor'',''owner''))',tab);
    END LOOP;
END $$;
GRANT UPDATE(id) ON sobio.purchase_locks TO sobio_planner_writer;
GRANT UPDATE(name,archived,destination) ON sobio.savings_categories TO sobio_planner_writer;
GRANT UPDATE(name,archived) ON sobio.categories,sobio.payment_labels TO sobio_planner_writer;
CREATE POLICY writer_edit ON sobio.categories FOR UPDATE TO sobio_planner_writer
    USING(sobio.planner_role(household_id) IN ('editor','owner')) WITH CHECK(sobio.planner_role(household_id) IN ('editor','owner'));
CREATE POLICY writer_edit ON sobio.payment_labels FOR UPDATE TO sobio_planner_writer
    USING(sobio.planner_role(household_id) IN ('editor','owner')) WITH CHECK(sobio.planner_role(household_id) IN ('editor','owner'));
GRANT SELECT,INSERT,UPDATE(state) ON sobio.guide_preferences TO authenticated;
CREATE POLICY own_guide ON sobio.guide_preferences FOR ALL TO authenticated
    USING(user_id=sobio.subject() AND sobio.planner_role(household_id) IS NOT NULL)
    WITH CHECK(user_id=sobio.subject() AND sobio.planner_role(household_id) IS NOT NULL);

CREATE FUNCTION sobio_api.save_month_plan(target_household uuid,plan_month date,expected_version integer,
    planned_income numeric,allocations jsonb,savings_targets jsonb) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE v integer; reserved numeric; allocated numeric;
BEGIN
    PERFORM sobio.require_scope(target_household,true);
    SELECT coalesce(max(version),0)+1 INTO v FROM sobio.plan_versions WHERE household_id=target_household AND month=plan_month;
    IF expected_version IS DISTINCT FROM v-1 THEN RAISE EXCEPTION 'Plan changed; reload' USING ERRCODE='40001'; END IF;
    IF jsonb_typeof(allocations) IS DISTINCT FROM 'object' OR jsonb_typeof(savings_targets) IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION 'Supply category budgets and targets' USING ERRCODE='22023'; END IF;
    INSERT INTO sobio.plan_versions(household_id,month,version,income) VALUES(target_household,plan_month,v,planned_income);
    INSERT INTO sobio.targets SELECT target_household,plan_month,v,key::uuid,value::numeric FROM jsonb_each_text(savings_targets);
    INSERT INTO sobio.budgets SELECT target_household,plan_month,v,key::uuid,value::numeric FROM jsonb_each_text(allocations);
    SELECT savings INTO reserved FROM sobio.plans WHERE household_id=target_household AND month=plan_month AND version=v;
    SELECT sum(amount) INTO allocated FROM sobio.budgets WHERE household_id=target_household AND month=plan_month AND version=v;
    IF allocated > greatest(0,planned_income-reserved) THEN
        RAISE EXCEPTION 'Category budgets exceed available planned funds' USING ERRCODE='22023'; END IF;
    RETURN v;
END $$;

CREATE FUNCTION sobio_api.manage_definition(target_household uuid,kind text,definition_id uuid,
    new_name text,destination_label text,is_archived boolean) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE result uuid;
BEGIN
    PERFORM sobio.require_scope(target_household,true);
    IF new_name IS NULL OR length(btrim(new_name)) NOT BETWEEN 1 AND 80 THEN
        RAISE EXCEPTION 'Enter a name of up to 80 characters' USING ERRCODE='22023'; END IF;
    IF definition_id IS NULL THEN
        IF kind='savings' THEN INSERT INTO sobio.savings_categories(household_id,name,destination)
            VALUES(target_household,btrim(new_name),coalesce(destination_label,'')) RETURNING id INTO result;
        ELSE result := sobio_api.add_definition(target_household,kind,new_name); END IF;
    ELSIF kind='savings' THEN UPDATE sobio.savings_categories SET name=btrim(new_name),archived=is_archived,destination=coalesce(destination_label,'')
        WHERE household_id=target_household AND id=definition_id RETURNING id INTO result;
    ELSIF kind='category' THEN UPDATE sobio.categories SET name=btrim(new_name),archived=is_archived
        WHERE household_id=target_household AND id=definition_id RETURNING id INTO result;
    ELSE UPDATE sobio.payment_labels SET name=btrim(new_name),archived=is_archived
        WHERE household_id=target_household AND id=definition_id AND payment_labels.kind=manage_definition.kind RETURNING id INTO result;
    END IF;
    IF result IS NULL THEN RAISE EXCEPTION 'Definition unavailable' USING ERRCODE='22023'; END IF;
    RETURN result;
END $$;

CREATE FUNCTION sobio.lock_purchase(h uuid,p uuid) RETURNS void LANGUAGE sql VOLATILE
SET search_path=pg_catalog,pg_temp AS $$
    INSERT INTO sobio.purchase_locks VALUES(h,p) ON CONFLICT(household_id,id) DO UPDATE SET id=excluded.id
$$;
CREATE FUNCTION sobio.check_purchase_revision() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,pg_temp AS $$
DECLARE credited numeric; earliest date;
BEGIN
    PERFORM sobio.lock_purchase(NEW.household_id,NEW.id);
    SELECT -sum(amount),min(date) INTO credited,earliest FROM (
        SELECT DISTINCT ON (id) amount,date,voided FROM sobio.credits
        WHERE household_id=NEW.household_id AND purchase_id=NEW.id ORDER BY id,version DESC
    ) latest WHERE NOT voided;
    IF credited IS NOT NULL AND (NEW.voided OR NEW.amount<credited OR NEW.purchased_on>earliest) THEN
        RAISE EXCEPTION 'Correct or void linked credits before changing this purchase' USING ERRCODE='22023'; END IF;
    IF NOT NEW.voided AND EXISTS(SELECT FROM sobio.payment_labels WHERE household_id=NEW.household_id AND id=NEW.label_id AND archived)
       AND NOT EXISTS(SELECT FROM sobio.purchase_revisions WHERE household_id=NEW.household_id AND id=NEW.id
                      AND version=NEW.version-1 AND label_id=NEW.label_id) THEN
        RAISE EXCEPTION 'Choose an active payment label' USING ERRCODE='22023'; END IF;
    RETURN NEW;
END $$;
CREATE TRIGGER purchase_credit_integrity BEFORE INSERT ON sobio.purchase_revisions
FOR EACH ROW EXECUTE FUNCTION sobio.check_purchase_revision();

CREATE FUNCTION sobio.start_entry(h uuid,cmd uuid,details jsonb,next_version integer) RETURNS boolean
LANGUAGE plpgsql SET search_path=pg_catalog,pg_temp AS $$
BEGIN
    INSERT INTO sobio.entry_commands VALUES(h,cmd,details,sobio.subject(),next_version) ON CONFLICT DO NOTHING;
    IF FOUND THEN RETURN true; END IF;
    IF EXISTS(SELECT FROM sobio.entry_commands WHERE household_id=h AND id=cmd AND payload=details
              AND actor=sobio.subject() AND version=next_version) THEN RETURN false; END IF;
    RAISE EXCEPTION 'This command was already used' USING ERRCODE='40001';
END $$;
CREATE FUNCTION sobio_api.save_contribution(target_household uuid,entry_id uuid,command_id uuid,expected_version integer,
    entry_date date,goal uuid,amount numeric,note text,confirmed boolean,void_entry boolean,
    new_target numeric,plan_version integer,confirm_target_change boolean DEFAULT false) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE prev sobio.contributions; g sobio.savings_categories; m date; p sobio.plans; budgets jsonb; targets jsonb;
BEGIN
    PERFORM sobio.require_scope(target_household,true);
    IF NOT sobio.start_entry(target_household,command_id,jsonb_build_array('saving',entry_id,entry_date,goal,amount,note,confirmed,void_entry,new_target,plan_version,confirm_target_change),expected_version+1)
       THEN RETURN expected_version+1; END IF;
    SELECT * INTO prev FROM sobio.contributions WHERE household_id=target_household AND id=entry_id ORDER BY version DESC LIMIT 1;
    IF expected_version IS DISTINCT FROM coalesce(prev.version,0) OR prev.voided THEN
        RAISE EXCEPTION 'Contribution changed; reload' USING ERRCODE='40001'; END IF;
    IF void_entry THEN
        IF prev.version IS NULL OR new_target IS NOT NULL THEN RAISE EXCEPTION 'Invalid void' USING ERRCODE='22023'; END IF;
        INSERT INTO sobio.contributions(household_id,id,version,date,goal_id,amount,destination,notes,voided)
            VALUES(target_household,entry_id,expected_version+1,prev.date,prev.goal_id,prev.amount,prev.destination,prev.notes,true);
    ELSE
        IF confirmed IS DISTINCT FROM true THEN RAISE EXCEPTION 'Confirm that the contribution occurred' USING ERRCODE='22023'; END IF;
        SELECT * INTO g FROM sobio.savings_categories WHERE household_id=target_household AND id=goal;
        IF g.id IS NULL OR (g.archived AND goal IS DISTINCT FROM prev.goal_id) THEN
            RAISE EXCEPTION 'Choose an active savings category' USING ERRCODE='22023'; END IF;
        IF new_target IS NOT NULL THEN
            IF confirm_target_change IS DISTINCT FROM true THEN
                RAISE EXCEPTION 'Confirm the target change as well' USING ERRCODE='22023'; END IF;
            m := date_trunc('month',entry_date)::date;
            SELECT * INTO p FROM sobio.plans WHERE household_id=target_household AND month=m ORDER BY version DESC LIMIT 1;
            IF p.version IS NULL OR p.version IS DISTINCT FROM plan_version THEN RAISE EXCEPTION 'Save or refresh the plan first' USING ERRCODE='40001'; END IF;
            SELECT coalesce(jsonb_object_agg(category_id,b.amount::text),'{}') INTO budgets FROM sobio.budgets b
                WHERE (household_id,month,version)=(target_household,m,p.version);
            SELECT coalesce(jsonb_object_agg(goal_id,t.amount::text),'{}') INTO targets FROM sobio.targets t
                WHERE (household_id,month,version)=(target_household,m,p.version);
            PERFORM sobio_api.save_month_plan(target_household,m,plan_version,p.income,budgets,targets||jsonb_build_object(goal::text,new_target));
        END IF;
        INSERT INTO sobio.contributions(household_id,id,version,date,goal_id,amount,destination,notes,voided)
            VALUES(target_household,entry_id,expected_version+1,entry_date,goal,amount,CASE WHEN prev.goal_id=goal THEN prev.destination ELSE g.destination END,note,false);
    END IF;
    RETURN expected_version+1;
END $$;

CREATE FUNCTION sobio_api.save_credit(target_household uuid,entry_id uuid,command_id uuid,expected_version integer,
    purchase uuid,entry_date date,credit_kind text,amount numeric,receiving_label uuid,note text,void_entry boolean) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE p sobio.purchase_revisions; prev sobio.credits; other_credits numeric;
BEGIN
    PERFORM sobio.require_scope(target_household,true);
    IF NOT sobio.start_entry(target_household,command_id,jsonb_build_array('credit',entry_id,purchase,entry_date,credit_kind,amount,receiving_label,note,void_entry),expected_version+1)
       THEN RETURN expected_version+1; END IF;
    PERFORM sobio.lock_purchase(target_household,purchase);
    SELECT * INTO p FROM sobio.purchase_revisions WHERE household_id=target_household AND id=purchase ORDER BY version DESC LIMIT 1;
    SELECT * INTO prev FROM sobio.credits WHERE household_id=target_household AND id=entry_id ORDER BY version DESC LIMIT 1;
    IF p.id IS NULL OR p.voided OR (prev.id IS NOT NULL AND prev.purchase_id<>purchase) THEN
        RAISE EXCEPTION 'Choose an active linked purchase' USING ERRCODE='22023'; END IF;
    IF expected_version IS DISTINCT FROM coalesce(prev.version,0) OR prev.voided THEN
        RAISE EXCEPTION 'Credit changed; reload' USING ERRCODE='40001'; END IF;
    IF void_entry THEN
        IF prev.id IS NULL THEN RAISE EXCEPTION 'Missing credit' USING ERRCODE='22023'; END IF;
        INSERT INTO sobio.credits(household_id,id,version,purchase_id,kind,date,amount,label_id,notes,voided)
            VALUES(target_household,entry_id,expected_version+1,purchase,prev.kind,prev.date,prev.amount,prev.label_id,prev.notes,true);
    ELSE
        SELECT coalesce(-sum(c.amount),0) INTO other_credits FROM (
            SELECT DISTINCT ON(id) id,r.amount,r.voided FROM sobio.credits r
            WHERE household_id=target_household AND purchase_id=purchase AND id<>entry_id ORDER BY id,version DESC
        ) c WHERE NOT voided;
        IF entry_date<p.purchased_on OR amount+other_credits>p.amount THEN
            RAISE EXCEPTION 'Check receipt date and total credits against the original purchase' USING ERRCODE='22023'; END IF;
        IF receiving_label IS NOT NULL AND receiving_label IS DISTINCT FROM prev.label_id AND NOT EXISTS(
            SELECT FROM sobio.payment_labels WHERE household_id=target_household AND id=receiving_label AND NOT archived) THEN
            RAISE EXCEPTION 'Choose an active receiving label' USING ERRCODE='22023'; END IF;
        INSERT INTO sobio.credits(household_id,id,version,purchase_id,kind,date,amount,label_id,notes,voided)
            VALUES(target_household,entry_id,expected_version+1,purchase,credit_kind,entry_date,-amount,receiving_label,note,false);
    END IF;
    RETURN expected_version+1;
END $$;

CREATE VIEW sobio.latest_contributions WITH(security_invoker=true) AS
    SELECT DISTINCT ON(household_id,id) * FROM sobio.contributions ORDER BY household_id,id,version DESC;
CREATE VIEW sobio.latest_credits WITH(security_invoker=true) AS
    SELECT DISTINCT ON(household_id,id) * FROM sobio.credits ORDER BY household_id,id,version DESC;
CREATE VIEW sobio.latest_purchases WITH(security_invoker=true) AS
    SELECT DISTINCT ON(household_id,id) * FROM sobio.purchase_revisions ORDER BY household_id,id,version DESC;
REVOKE ALL ON sobio.latest_contributions,sobio.latest_credits,sobio.latest_purchases FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON sobio.latest_contributions,sobio.latest_credits,sobio.latest_purchases TO authenticated;

CREATE FUNCTION sobio.setup_steps(h uuid,m date) RETURNS boolean[] LANGUAGE sql STABLE
SECURITY INVOKER SET search_path=pg_catalog,pg_temp AS $$
    WITH plan AS (SELECT * FROM sobio.plans WHERE household_id=h AND month=m ORDER BY version DESC LIMIT 1)
    SELECT ARRAY[
        EXISTS(SELECT FROM plan WHERE income>0),
        EXISTS(SELECT FROM sobio.budgets b JOIN plan USING(household_id,month,version)
            JOIN sobio.categories c ON (c.household_id,c.id)=(b.household_id,b.category_id) WHERE NOT c.archived AND b.amount>0),
        EXISTS(SELECT FROM sobio.targets t JOIN plan USING(household_id,month,version)
            JOIN sobio.savings_categories g ON (g.household_id,g.id)=(t.household_id,t.goal_id) WHERE NOT g.archived AND t.amount>0),
        EXISTS(SELECT FROM sobio.payment_labels WHERE household_id=h AND NOT archived),
        EXISTS(SELECT FROM sobio.latest_purchases WHERE household_id=h AND NOT voided)
            OR EXISTS(SELECT FROM sobio.latest_contributions WHERE household_id=h AND NOT voided)
    ]
$$;
CREATE FUNCTION sobio_api.set_guide(target_household uuid,plan_month date,guide_state text) RETURNS text
LANGUAGE plpgsql SECURITY INVOKER SET search_path=pg_catalog,pg_temp AS $$
BEGIN
    PERFORM sobio.require_scope(target_household);
    IF guide_state='completed' AND NOT (true=ALL(sobio.setup_steps(target_household,plan_month))) THEN
        RAISE EXCEPTION 'Complete the household setup steps first' USING ERRCODE='22023'; END IF;
    INSERT INTO sobio.guide_preferences(household_id,state) VALUES(target_household,guide_state)
        ON CONFLICT(household_id,user_id) DO UPDATE SET state=CASE WHEN sobio.guide_preferences.state='completed'
            THEN 'completed' ELSE excluded.state END;
    RETURN guide_state;
END $$;

ALTER FUNCTION sobio_api.month_view(uuid,date) SET SCHEMA sobio;
ALTER FUNCTION sobio_api.export_planner(uuid) SET SCHEMA sobio;
CREATE FUNCTION sobio_api.month_view(target_household uuid,plan_month date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path=pg_catalog,pg_temp AS $$
DECLARE data jsonb := sobio.month_view(target_household,plan_month); snapshots jsonb;
BEGIN
    SELECT coalesce(jsonb_agg(snap || jsonb_build_object('targets',coalesce((
        SELECT jsonb_object_agg(goal_id,amount::text) FROM sobio.targets
        WHERE household_id=target_household AND month=plan_month AND version=(snap->>'version')::int
    ),'{}'::jsonb)) ORDER BY (snap->>'version')::int DESC),'[]') INTO snapshots FROM jsonb_array_elements(data->'plan_history') snap;
    RETURN data||jsonb_build_object('plan_history',snapshots,'plan',snapshots->0,
        'purchases',coalesce((SELECT jsonb_agg(item||jsonb_build_object('linked_credits',coalesce((
            SELECT jsonb_agg(jsonb_build_object('date',c.date,'amount',c.amount::text,'kind',c.kind,'label_id',c.label_id) ORDER BY c.date,c.id)
            FROM sobio.latest_credits c WHERE c.household_id=target_household AND c.purchase_id=(item->>'id')::uuid AND NOT c.voided
        ),'[]'::jsonb)) ORDER BY ordinal) FROM jsonb_array_elements(data->'purchases') WITH ORDINALITY AS items(item,ordinal)),'[]'::jsonb),
        'steps',sobio.setup_steps(target_household,plan_month),
        'guide_state',(SELECT state FROM sobio.guide_preferences WHERE household_id=target_household AND user_id=sobio.subject()),
        'goals',coalesce((SELECT jsonb_agg(to_jsonb(g)-'household_id' ORDER BY name,id) FROM sobio.savings_categories g
            WHERE household_id=target_household),'[]'::jsonb),
        'contributions',coalesce((SELECT jsonb_agg((to_jsonb(c)-'household_id')||jsonb_build_object('amount',amount::text) ORDER BY date DESC,recorded_at DESC)
            FROM sobio.latest_contributions c WHERE household_id=target_household AND date>=plan_month AND date<plan_month+interval '1 month'),'[]'::jsonb),
        'credits',coalesce((SELECT jsonb_agg((to_jsonb(c)-'household_id')||jsonb_build_object('amount',c.amount::text,
            'category_id',p.category_id,'merchant',p.merchant,'purchase_date',p.purchased_on) ORDER BY date DESC,c.recorded_at DESC)
            FROM sobio.latest_credits c JOIN sobio.latest_purchases p ON (p.household_id,p.id)=(c.household_id,c.purchase_id)
            WHERE c.household_id=target_household AND date>=plan_month AND date<plan_month+interval '1 month'),'[]'::jsonb));
END $$;
CREATE FUNCTION sobio_api.entry_history(target_household uuid,entry_id uuid,entry_kind text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path=pg_catalog,pg_temp AS $$
BEGIN
    PERFORM sobio.require_scope(target_household);
    IF entry_kind='contribution' THEN
        RETURN coalesce((SELECT jsonb_agg(to_jsonb(c)||jsonb_build_object('amount',amount::text) ORDER BY version DESC)
            FROM sobio.contributions c WHERE household_id=target_household AND id=entry_id),'[]');
    END IF;
    RETURN coalesce((SELECT jsonb_agg(to_jsonb(c)||jsonb_build_object('amount',amount::text) ORDER BY version DESC)
        FROM sobio.credits c WHERE household_id=target_household AND id=entry_id),'[]');
END $$;
CREATE FUNCTION sobio_api.export_planner(target_household uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path=pg_catalog,pg_temp AS $$
DECLARE data jsonb:=sobio.export_planner(target_household);
BEGIN
    RETURN data||jsonb_build_object('format','sobio-personal-v2',
        'savings_categories',coalesce((SELECT jsonb_agg(to_jsonb(g)) FROM sobio.savings_categories g WHERE household_id=target_household),'[]'::jsonb),
        'targets',coalesce((SELECT jsonb_agg(to_jsonb(t)||jsonb_build_object('amount',amount::text)) FROM sobio.targets t WHERE household_id=target_household),'[]'::jsonb),
        'contributions',coalesce((SELECT jsonb_agg(to_jsonb(c)||jsonb_build_object('amount',amount::text) ORDER BY id,version)
            FROM sobio.contributions c WHERE household_id=target_household),'[]'::jsonb),
        'credits',coalesce((SELECT jsonb_agg(to_jsonb(c)||jsonb_build_object('amount',amount::text) ORDER BY id,version)
            FROM sobio.credits c WHERE household_id=target_household),'[]'::jsonb));
END $$;

GRANT sobio_planner_writer TO CURRENT_USER WITH SET TRUE,INHERIT FALSE;
GRANT CREATE,USAGE ON SCHEMA sobio_api TO sobio_planner_writer;
-- Retire the scalar-input command under its actual restricted owner.
SET LOCAL ROLE sobio_planner_writer;
DROP FUNCTION sobio_api.save_plan(uuid,date,integer,numeric,numeric,jsonb);
RESET ROLE;
DO $$
DECLARE fn regprocedure;
BEGIN
    FOR fn IN SELECT oid::regprocedure FROM pg_proc WHERE pronamespace='sobio_api'::regnamespace
        AND proname IN ('save_month_plan','manage_definition','save_contribution','save_credit','set_guide','month_view','entry_history','export_planner') LOOP
        EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC,anon,service_role,authenticated',fn);
        EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated',fn);
        IF (SELECT prosecdef FROM pg_proc WHERE oid=fn) THEN EXECUTE format('ALTER FUNCTION %s OWNER TO sobio_planner_writer',fn); END IF;
    END LOOP;
END $$;
REVOKE CREATE ON SCHEMA sobio_api FROM sobio_planner_writer;
REVOKE sobio_planner_writer FROM CURRENT_USER;
REVOKE ALL ON FUNCTION sobio.start_entry(uuid,uuid,jsonb,integer),sobio.lock_purchase(uuid,uuid),sobio.check_purchase_revision()
    FROM PUBLIC,anon,service_role,authenticated;
GRANT EXECUTE ON FUNCTION sobio.start_entry(uuid,uuid,jsonb,integer),sobio.lock_purchase(uuid,uuid),sobio.check_purchase_revision() TO sobio_planner_writer;
REVOKE ALL ON FUNCTION sobio.setup_steps(uuid,date) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION sobio.setup_steps(uuid,date) TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
