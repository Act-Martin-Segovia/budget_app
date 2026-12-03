-- Deliberately destructive only inside the runner's private disposable cluster.
BEGIN;
DO $$
BEGIN
    IF current_database() <> 'sobio_isolation_test' OR inet_server_addr() IS NOT NULL
       OR current_setting('listen_addresses') <> ''
       OR current_setting('cluster_name') <> 'sobio_disposable_isolation'
       OR current_setting('data_directory') !~ '^(/private)?/tmp/sobio-hh\.[A-Za-z0-9]+/data$'
    THEN
        RAISE EXCEPTION 'Refusing rollback outside the disposable local Sobio test cluster';
    END IF;
END $$;

DROP FUNCTION sobio_api.list_categories(uuid);
DROP TABLE sobio.subcategories, sobio.categories, sobio.household_members, sobio.households;
DROP FUNCTION sobio.membership_role(uuid);
DROP FUNCTION sobio.selected_household();
DROP SCHEMA sobio_api, sobio;
DROP ROLE sobio_membership_reader;
COMMIT;
