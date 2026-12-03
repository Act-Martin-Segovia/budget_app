-- Fail closed if run standalone or pointed anywhere except the cluster just created.
SELECT current_database() = 'sobio_isolation_test'
    AND inet_server_addr() IS NULL
    AND current_setting('listen_addresses') = ''
    AND current_setting('cluster_name') = 'sobio_disposable_isolation'
    AND current_setting('data_directory') = :'expected_data'
    AND :'expected_data' ~ '^(/private)?/tmp/sobio-hh\.[A-Za-z0-9]+/data$'
    AND system_identifier::text = :'expected_system_id' AS disposable
FROM pg_control_system() \gset
\if :disposable
\else
    DO $$ BEGIN RAISE EXCEPTION 'Expected a new disposable local test cluster'; END $$;
\endif
