BEGIN;

ALTER TABLE sobio.subcategories ADD UNIQUE (household_id,category_id,id);
ALTER TABLE sobio.purchase_revisions ALTER COLUMN category_id DROP NOT NULL;
CREATE TABLE sobio.purchase_splits (
    household_id uuid NOT NULL, purchase_id uuid NOT NULL, version integer NOT NULL,
    split_id uuid NOT NULL, position integer NOT NULL CHECK(position>0),
    category_id uuid NOT NULL, subcategory_id uuid, amount sobio.dollars NOT NULL CHECK(amount>0),
    PRIMARY KEY(household_id,purchase_id,version,split_id),
    UNIQUE(household_id,purchase_id,version,position),
    FOREIGN KEY(household_id,purchase_id,version) REFERENCES sobio.purchase_revisions,
    FOREIGN KEY(household_id,category_id) REFERENCES sobio.categories,
    FOREIGN KEY(household_id,category_id,subcategory_id) REFERENCES sobio.subcategories(household_id,category_id,id)
);

-- Owner-only backfill under exclusive DDL locks. Each former revision had
-- exactly one allocation, so its purchase UUID is a stable split identifier.
ALTER TABLE sobio.purchase_revisions NO FORCE ROW LEVEL SECURITY;
ALTER TABLE sobio.credits NO FORCE ROW LEVEL SECURITY;
INSERT INTO sobio.purchase_splits
    SELECT household_id,id,version,id,1,category_id,NULL,amount FROM sobio.purchase_revisions;
ALTER TABLE sobio.credits ADD COLUMN split_id uuid, ADD COLUMN split_version integer;
-- Legacy credits referenced revision one and followed the purchase's current
-- category. Keep that recorded anchor; timestamps cannot prove which edit
-- was visible when a concurrent credit was entered.
UPDATE sobio.credits SET split_id=purchase_id, split_version=original_version;
ALTER TABLE sobio.credits ALTER COLUMN split_id SET NOT NULL, ALTER COLUMN split_version SET NOT NULL,
    ADD FOREIGN KEY(household_id,purchase_id,split_version,split_id) REFERENCES sobio.purchase_splits;
ALTER TABLE sobio.credits FORCE ROW LEVEL SECURITY;
ALTER TABLE sobio.purchase_revisions FORCE ROW LEVEL SECURITY;
CREATE OR REPLACE VIEW sobio.latest_credits WITH(security_invoker=true) AS
    SELECT DISTINCT ON(household_id,id) * FROM sobio.credits ORDER BY household_id,id,version DESC;

ALTER TABLE sobio.purchase_splits ENABLE ROW LEVEL SECURITY;
ALTER TABLE sobio.purchase_splits FORCE ROW LEVEL SECURITY;
REVOKE ALL ON sobio.purchase_splits FROM PUBLIC,anon,authenticated,service_role;
GRANT SELECT ON sobio.purchase_splits TO authenticated,sobio_planner_writer;
GRANT INSERT ON sobio.purchase_splits TO sobio_planner_writer;
CREATE POLICY scoped_read ON sobio.purchase_splits FOR SELECT TO authenticated,sobio_planner_writer
    USING(sobio.planner_role(household_id) IS NOT NULL);
CREATE POLICY scoped_insert ON sobio.purchase_splits FOR INSERT TO sobio_planner_writer
    WITH CHECK(sobio.planner_role(household_id) IN ('owner','editor'));
GRANT SELECT(household_id,id,category_id,archived) ON sobio.subcategories TO sobio_planner_writer;
CREATE POLICY writer_subcategory_read ON sobio.subcategories FOR SELECT TO sobio_planner_writer
    USING(sobio.planner_role(household_id) IN ('owner','editor'));

-- Runtime roles can only append immutable rows. Check both ends of that
-- relation so a missing breakdown or a later extra line cannot commit.
CREATE FUNCTION sobio.check_split_sum() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog,pg_temp AS $$
DECLARE pid uuid; total numeric; allocated numeric;
BEGIN
    IF TG_TABLE_NAME='purchase_revisions' THEN pid:=NEW.id; ELSE pid:=NEW.purchase_id; END IF;
    SELECT amount INTO STRICT total FROM sobio.purchase_revisions
        WHERE (household_id,id,version)=(NEW.household_id,pid,NEW.version);
    SELECT sum(amount) INTO allocated FROM sobio.purchase_splits
        WHERE (household_id,purchase_id,version)=(NEW.household_id,pid,NEW.version);
    IF total IS DISTINCT FROM allocated THEN
        RAISE EXCEPTION 'Allocations must equal the purchase amount' USING ERRCODE='22023'; END IF;
    RETURN NULL;
END $$;
CREATE CONSTRAINT TRIGGER header_split_total AFTER INSERT ON sobio.purchase_revisions
    DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION sobio.check_split_sum();
CREATE CONSTRAINT TRIGGER line_split_total AFTER INSERT ON sobio.purchase_splits
    DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION sobio.check_split_sum();

CREATE FUNCTION sobio.split_json(h uuid,p uuid,v integer) RETURNS jsonb LANGUAGE sql STABLE
SECURITY INVOKER SET search_path=pg_catalog,pg_temp AS $$
    SELECT jsonb_agg(jsonb_build_object('split_id',split_id,'category_id',category_id,
        'subcategory_id',subcategory_id,'amount',amount::text) ORDER BY position)
    FROM sobio.purchase_splits WHERE (household_id,purchase_id,version)=(h,p,v)
$$;
CREATE FUNCTION sobio_api.add_subcategory(target_household uuid,parent_category uuid,new_name text)
RETURNS uuid LANGUAGE plpgsql SECURITY INVOKER SET search_path=pg_catalog,pg_temp AS $$
DECLARE result uuid;
BEGIN
    PERFORM sobio.require_scope(target_household,true);
    IF length(btrim(new_name)) NOT BETWEEN 1 AND 80 OR NOT EXISTS(
        SELECT FROM sobio.categories WHERE household_id=target_household AND id=parent_category AND NOT archived) THEN
        RAISE EXCEPTION 'Choose an active category and a subcategory name' USING ERRCODE='22023'; END IF;
    INSERT INTO sobio.subcategories(household_id,category_id,name)
        VALUES(target_household,parent_category,btrim(new_name)) RETURNING id INTO result;
    RETURN result;
END $$;

CREATE FUNCTION sobio_api.save_allocated_purchase(target_household uuid,purchase_id uuid,expected_version integer,
    purchase_date date,purchase_amount numeric,allocations jsonb,paid_with uuid,merchant_name text,note text)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE prev sobio.purchase_revisions; v integer:=expected_version+1;
BEGIN
    PERFORM sobio.require_scope(target_household,true);
    PERFORM sobio.lock_purchase(target_household,purchase_id);
    SELECT * INTO prev FROM sobio.purchase_revisions WHERE household_id=target_household AND id=purchase_id ORDER BY version DESC LIMIT 1;
    IF expected_version IS DISTINCT FROM coalesce(prev.version,0) OR prev.voided THEN
        RAISE EXCEPTION 'Purchase changed; reload' USING ERRCODE='40001'; END IF;
    IF jsonb_typeof(allocations) IS DISTINCT FROM 'array' OR jsonb_array_length(allocations)=0 THEN
        RAISE EXCEPTION 'Add at least one allocation' USING ERRCODE='22023'; END IF;
    INSERT INTO sobio.purchase_revisions(household_id,id,version,purchased_on,amount,category_id,label_id,merchant,notes,voided)
        VALUES(target_household,purchase_id,v,purchase_date,purchase_amount,
            CASE WHEN jsonb_array_length(allocations)=1 THEN (allocations#>>'{0,category_id}')::uuid END,paid_with,merchant_name,note,false);
    INSERT INTO sobio.purchase_splits
        SELECT target_household,purchase_id,v,(item->>'split_id')::uuid,ord,(item->>'category_id')::uuid,
            (item->>'subcategory_id')::uuid,(item->>'amount')::numeric
        FROM jsonb_array_elements(allocations) WITH ORDINALITY AS lines(item,ord);

    IF EXISTS(SELECT FROM sobio.purchase_splits s
        JOIN sobio.categories c ON (c.household_id,c.id)=(s.household_id,s.category_id)
        LEFT JOIN sobio.subcategories sub ON (sub.household_id,sub.id)=(s.household_id,s.subcategory_id)
        LEFT JOIN sobio.purchase_splits old ON (old.household_id,old.purchase_id,old.version,old.split_id)=
            (s.household_id,s.purchase_id,expected_version,s.split_id)
        WHERE (s.household_id,s.purchase_id,s.version)=(target_household,save_allocated_purchase.purchase_id,v)
            AND ((c.archived AND c.id IS DISTINCT FROM old.category_id)
                 OR (sub.archived AND sub.id IS DISTINCT FROM old.subcategory_id))) THEN
        RAISE EXCEPTION 'Choose active categories for new allocations' USING ERRCODE='22023'; END IF;

    -- A credited allocation must remain identifiable and funded. Attribute
    -- historical credits as in the preceding revision, including migrated ones.
    IF EXISTS(WITH latest AS (
        SELECT DISTINCT ON(id) split_id,amount,voided FROM sobio.credits
        WHERE household_id=target_household AND credits.purchase_id=save_allocated_purchase.purchase_id ORDER BY id,version DESC
    ), credited AS (SELECT split_id,-sum(amount) AS received FROM latest WHERE NOT voided GROUP BY split_id)
    SELECT FROM credited cr JOIN sobio.purchase_splits old ON (old.household_id,old.purchase_id,old.version,old.split_id)=
        (target_household,save_allocated_purchase.purchase_id,expected_version,cr.split_id)
    LEFT JOIN sobio.purchase_splits s ON (s.household_id,s.purchase_id,s.version,s.split_id)=
        (old.household_id,old.purchase_id,v,old.split_id)
    WHERE s.amount IS NULL OR s.amount<cr.received OR s.category_id<>old.category_id
        OR s.subcategory_id IS DISTINCT FROM old.subcategory_id) THEN
        RAISE EXCEPTION 'Correct or void the linked credits before changing this allocation' USING ERRCODE='22023'; END IF;
    IF purchase_amount IS DISTINCT FROM (SELECT sum(s.amount) FROM sobio.purchase_splits s
        WHERE (s.household_id,s.purchase_id,s.version)=(target_household,save_allocated_purchase.purchase_id,v)) THEN
        RAISE EXCEPTION 'Allocations must equal the purchase amount' USING ERRCODE='22023'; END IF;
    RETURN v;
END $$;

-- A void revision keeps its previous breakdown, including the split identities.
CREATE FUNCTION sobio.copy_void_splits() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,pg_temp AS $$
BEGIN
    INSERT INTO sobio.purchase_splits SELECT household_id,purchase_id,NEW.version,split_id,position,category_id,subcategory_id,amount
        FROM sobio.purchase_splits WHERE (household_id,purchase_id,version)=(NEW.household_id,NEW.id,NEW.version-1);
    RETURN NEW;
END $$;
CREATE TRIGGER void_breakdown AFTER INSERT ON sobio.purchase_revisions
    FOR EACH ROW WHEN(NEW.voided) EXECUTE FUNCTION sobio.copy_void_splits();

GRANT sobio_planner_writer TO CURRENT_USER WITH SET TRUE,INHERIT FALSE;
GRANT CREATE ON SCHEMA sobio_api TO sobio_planner_writer;
ALTER FUNCTION sobio_api.save_allocated_purchase(uuid,uuid,integer,date,numeric,jsonb,uuid,text,text) OWNER TO sobio_planner_writer;
SET LOCAL ROLE sobio_planner_writer;
-- Preserve the original single-category RPC and reject accidental flattening
-- by an older client that has never seen the individual allocations.
CREATE OR REPLACE FUNCTION sobio_api.save_purchase(target_household uuid,purchase_id uuid,expected_version integer,
    purchase_date date,purchase_amount numeric,category uuid,paid_with uuid,merchant_name text,note text) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE lines jsonb; line jsonb;
BEGIN
    PERFORM sobio.require_scope(target_household,true);
    lines:=sobio.split_json(target_household,purchase_id,expected_version);
    IF jsonb_array_length(lines)>1 THEN RAISE EXCEPTION 'Edit the purchase allocations' USING ERRCODE='22023'; END IF;
    line:=jsonb_build_object('split_id',coalesce(lines#>>'{0,split_id}',purchase_id::text),
        'category_id',category,'amount',purchase_amount,
        'subcategory_id',CASE WHEN lines#>>'{0,category_id}'=category::text THEN lines#>>'{0,subcategory_id}' END);
    RETURN sobio_api.save_allocated_purchase(target_household,purchase_id,expected_version,purchase_date,purchase_amount,
        jsonb_build_array(line),paid_with,merchant_name,note);
END $$;
RESET ROLE;

CREATE FUNCTION sobio_api.save_split_credit(target_household uuid,entry_id uuid,command_id uuid,expected_version integer,
    purchase uuid,entry_date date,credit_kind text,amount numeric,receiving_label uuid,note text,void_entry boolean,allocation_id uuid)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
DECLARE p sobio.purchase_revisions; prev sobio.credits; part sobio.purchase_splits; other_credits numeric; payload jsonb;
BEGIN
    PERFORM sobio.require_scope(target_household,true);
    payload:=jsonb_build_array('credit',entry_id,purchase,entry_date,credit_kind,amount,receiving_label,note,void_entry);
    -- An omitted allocation retains the exact pre-upgrade replay fingerprint.
    IF allocation_id IS NOT NULL THEN payload:=payload||to_jsonb(allocation_id); END IF;
    IF NOT sobio.start_entry(target_household,command_id,payload,expected_version+1) THEN RETURN expected_version+1; END IF;
    PERFORM sobio.lock_purchase(target_household,purchase);
    SELECT * INTO p FROM sobio.purchase_revisions WHERE household_id=target_household AND id=purchase ORDER BY version DESC LIMIT 1;
    SELECT * INTO prev FROM sobio.credits WHERE household_id=target_household AND id=entry_id ORDER BY version DESC LIMIT 1;
    IF p.id IS NULL OR p.voided OR (prev.id IS NOT NULL AND prev.purchase_id<>purchase) THEN
        RAISE EXCEPTION 'Choose an active linked purchase' USING ERRCODE='22023'; END IF;
    IF expected_version IS DISTINCT FROM coalesce(prev.version,0) OR prev.voided THEN
        RAISE EXCEPTION 'Credit changed; reload' USING ERRCODE='40001'; END IF;
    IF void_entry THEN
        IF prev.id IS NULL THEN RAISE EXCEPTION 'Missing credit' USING ERRCODE='22023'; END IF;
        INSERT INTO sobio.credits(household_id,id,version,purchase_id,split_id,split_version,kind,date,amount,label_id,notes,voided)
            VALUES(target_household,entry_id,expected_version+1,purchase,prev.split_id,prev.split_version,
                prev.kind,prev.date,prev.amount,prev.label_id,prev.notes,true);
    ELSE
        SELECT * INTO part FROM sobio.purchase_splits s WHERE (s.household_id,s.purchase_id,s.version)=(target_household,purchase,p.version)
          AND (s.split_id=coalesce(allocation_id,prev.split_id) OR
               (allocation_id IS NULL AND prev.id IS NULL AND p.category_id IS NOT NULL));
        IF part.split_id IS NULL THEN RAISE EXCEPTION 'Choose a purchase allocation for this credit' USING ERRCODE='22023'; END IF;
        SELECT coalesce(-sum(c.amount),0) INTO other_credits FROM (
            SELECT DISTINCT ON(id) id,r.amount,r.voided,r.split_id FROM sobio.credits r
            WHERE household_id=target_household AND purchase_id=purchase AND id<>entry_id ORDER BY id,version DESC
        ) c WHERE NOT voided AND c.split_id=part.split_id;
        IF entry_date<p.purchased_on OR amount+other_credits>part.amount THEN
            RAISE EXCEPTION 'Check receipt date and remaining refundable amount for this allocation' USING ERRCODE='22023'; END IF;
        IF receiving_label IS NOT NULL AND receiving_label IS DISTINCT FROM prev.label_id AND NOT EXISTS(
            SELECT FROM sobio.payment_labels WHERE household_id=target_household AND id=receiving_label AND NOT archived) THEN
            RAISE EXCEPTION 'Choose an active receiving label' USING ERRCODE='22023'; END IF;
        INSERT INTO sobio.credits(household_id,id,version,purchase_id,split_id,split_version,kind,date,amount,label_id,notes,voided)
            VALUES(target_household,entry_id,expected_version+1,purchase,part.split_id,p.version,
                credit_kind,entry_date,-amount,receiving_label,note,false);
    END IF;
    RETURN expected_version+1;
END $$;
ALTER FUNCTION sobio_api.save_split_credit(uuid,uuid,uuid,integer,uuid,date,text,numeric,uuid,text,boolean,uuid) OWNER TO sobio_planner_writer;
SET LOCAL ROLE sobio_planner_writer;
CREATE OR REPLACE FUNCTION sobio_api.save_credit(target_household uuid,entry_id uuid,command_id uuid,expected_version integer,
    purchase uuid,entry_date date,credit_kind text,amount numeric,receiving_label uuid,note text,void_entry boolean)
RETURNS integer LANGUAGE sql SECURITY DEFINER SET search_path=pg_catalog,pg_temp AS $$
    SELECT sobio_api.save_split_credit(target_household,entry_id,command_id,expected_version,purchase,entry_date,
        credit_kind,amount,receiving_label,note,void_entry,NULL)
$$;
RESET ROLE;

CREATE OR REPLACE FUNCTION sobio_api.month_view(target_household uuid,plan_month date) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path=pg_catalog,pg_temp AS $$
DECLARE data jsonb := sobio.month_view(target_household,plan_month); snapshots jsonb;
BEGIN
    SELECT coalesce(jsonb_agg(snap || jsonb_build_object('targets',coalesce((
        SELECT jsonb_object_agg(goal_id,amount::text) FROM sobio.targets
        WHERE household_id=target_household AND month=plan_month AND version=(snap->>'version')::int
    ),'{}'::jsonb)) ORDER BY (snap->>'version')::int DESC),'[]') INTO snapshots FROM jsonb_array_elements(data->'plan_history') snap;
    RETURN data||jsonb_build_object('plan_history',snapshots,'plan',snapshots->0,
        'subcategories',coalesce((SELECT jsonb_agg(to_jsonb(s)-'household_id' ORDER BY name,id)
            FROM sobio.subcategories s WHERE household_id=target_household),'[]'::jsonb),
        'purchases',coalesce((SELECT jsonb_agg(item||jsonb_build_object('splits',sobio.split_json(target_household,(item->>'id')::uuid,(item->>'version')::int),'linked_credits',coalesce((
            SELECT jsonb_agg(jsonb_build_object('date',c.date,'amount',c.amount::text,'kind',c.kind,'label_id',c.label_id,'split_id',c.split_id) ORDER BY c.date,c.id)
            FROM sobio.latest_credits c WHERE c.household_id=target_household AND c.purchase_id=(item->>'id')::uuid AND NOT c.voided
        ),'[]'::jsonb)) ORDER BY ordinal) FROM jsonb_array_elements(data->'purchases') WITH ORDINALITY AS items(item,ordinal)),'[]'::jsonb),
        'steps',sobio.setup_steps(target_household,plan_month),
        'guide_state',(SELECT state FROM sobio.guide_preferences WHERE household_id=target_household AND user_id=sobio.subject()),
        'goals',coalesce((SELECT jsonb_agg(to_jsonb(g)-'household_id' ORDER BY name,id) FROM sobio.savings_categories g
            WHERE household_id=target_household),'[]'::jsonb),
        'contributions',coalesce((SELECT jsonb_agg((to_jsonb(c)-'household_id')||jsonb_build_object('amount',amount::text) ORDER BY date DESC,recorded_at DESC)
            FROM sobio.latest_contributions c WHERE household_id=target_household AND date>=plan_month AND date<plan_month+interval '1 month'),'[]'::jsonb),
        'credits',coalesce((SELECT jsonb_agg((to_jsonb(c)-'household_id')||jsonb_build_object('amount',c.amount::text,
            'category_id',coalesce(s.category_id,basis.category_id),'subcategory_id',CASE WHEN s.split_id IS NULL THEN basis.subcategory_id ELSE s.subcategory_id END,
            'purchase_splits',sobio.split_json(target_household,p.id,p.version),'merchant',p.merchant,'purchase_date',p.purchased_on) ORDER BY date DESC,c.recorded_at DESC)
            FROM sobio.latest_credits c JOIN sobio.latest_purchases p ON (p.household_id,p.id)=(c.household_id,c.purchase_id)
            JOIN sobio.purchase_splits basis ON (basis.household_id,basis.purchase_id,basis.version,basis.split_id)=
                (c.household_id,c.purchase_id,c.split_version,c.split_id)
            LEFT JOIN sobio.purchase_splits s ON (s.household_id,s.purchase_id,s.version,s.split_id)=(p.household_id,p.id,p.version,c.split_id)
            WHERE c.household_id=target_household AND date>=plan_month AND date<plan_month+interval '1 month'),'[]'::jsonb));
END $$;
CREATE OR REPLACE FUNCTION sobio_api.entry_history(target_household uuid,entry_id uuid,entry_kind text) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path=pg_catalog,pg_temp AS $$
BEGIN
    PERFORM sobio.require_scope(target_household);
    IF entry_kind='contribution' THEN
        RETURN coalesce((SELECT jsonb_agg(to_jsonb(c)||jsonb_build_object('amount',amount::text) ORDER BY version DESC)
            FROM sobio.contributions c WHERE household_id=target_household AND id=entry_id),'[]');
    END IF;
    RETURN coalesce((SELECT jsonb_agg(to_jsonb(c)||jsonb_build_object('amount',c.amount::text,
        'category_id',s.category_id,'subcategory_id',s.subcategory_id) ORDER BY c.version DESC)
        FROM sobio.credits c JOIN sobio.purchase_splits s
        ON (s.household_id,s.purchase_id,s.version,s.split_id)=(c.household_id,c.purchase_id,c.split_version,c.split_id)
        WHERE c.household_id=target_household AND c.id=entry_id),'[]');
END $$;
CREATE OR REPLACE FUNCTION sobio_api.export_planner(target_household uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path=pg_catalog,pg_temp AS $$
DECLARE data jsonb:=sobio.export_planner(target_household);
BEGIN
    RETURN data||jsonb_build_object('format','sobio-personal-v3',
        'purchases',coalesce((SELECT jsonb_agg(item||jsonb_build_object('splits',
            sobio.split_json(target_household,(item->>'id')::uuid,(item->>'version')::int)) ORDER BY ord)
            FROM jsonb_array_elements(data->'purchases') WITH ORDINALITY AS rows(item,ord)),'[]'::jsonb),
        'savings_categories',coalesce((SELECT jsonb_agg(to_jsonb(g)) FROM sobio.savings_categories g WHERE household_id=target_household),'[]'::jsonb),
        'targets',coalesce((SELECT jsonb_agg(to_jsonb(t)||jsonb_build_object('amount',amount::text)) FROM sobio.targets t WHERE household_id=target_household),'[]'::jsonb),
        'contributions',coalesce((SELECT jsonb_agg(to_jsonb(c)||jsonb_build_object('amount',amount::text) ORDER BY id,version)
            FROM sobio.contributions c WHERE household_id=target_household),'[]'::jsonb),
        'credits',coalesce((SELECT jsonb_agg(to_jsonb(c)||jsonb_build_object('amount',amount::text) ORDER BY id,version)
            FROM sobio.credits c WHERE household_id=target_household),'[]'::jsonb));
END $$;

CREATE OR REPLACE FUNCTION sobio_api.purchase_history(target_household uuid,purchase_id uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path=pg_catalog,pg_temp AS $$
BEGIN
    PERFORM sobio.require_scope(target_household);
    RETURN coalesce((SELECT jsonb_agg((to_jsonb(r)-'household_id')||jsonb_build_object('amount',amount::text,
        'splits',sobio.split_json(target_household,r.id,r.version)) ORDER BY version DESC)
        FROM sobio.purchase_revisions r WHERE household_id=target_household AND id=purchase_id),'[]');
END $$;
-- New writer-owned functions require their owner's ACL during hardening.
SET LOCAL ROLE sobio_planner_writer;
REVOKE ALL ON FUNCTION sobio_api.save_allocated_purchase(uuid,uuid,integer,date,numeric,jsonb,uuid,text,text),
    sobio_api.save_split_credit(uuid,uuid,uuid,integer,uuid,date,text,numeric,uuid,text,boolean,uuid)
    FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION sobio_api.save_allocated_purchase(uuid,uuid,integer,date,numeric,jsonb,uuid,text,text),
    sobio_api.save_split_credit(uuid,uuid,uuid,integer,uuid,date,text,numeric,uuid,text,boolean,uuid) TO authenticated;
RESET ROLE;
REVOKE CREATE ON SCHEMA sobio_api FROM sobio_planner_writer;
REVOKE sobio_planner_writer FROM CURRENT_USER;
REVOKE ALL ON FUNCTION sobio.split_json(uuid,uuid,int),sobio.check_split_sum(),sobio.copy_void_splits(),
    sobio_api.add_subcategory(uuid,uuid,text) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION sobio.split_json(uuid,uuid,int) TO authenticated,sobio_planner_writer;
GRANT EXECUTE ON FUNCTION sobio_api.add_subcategory(uuid,uuid,text) TO authenticated;
NOTIFY pgrst,'reload schema';
COMMIT;
