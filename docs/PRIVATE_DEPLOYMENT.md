# First private household release

The Mac and iPhone use one HTTPS Render origin. Render serves the React build and FastAPI. Supabase owns Auth, PostgreSQL and the Data API. The sign-in screen, publishable client configuration and process health are public. Financial requests require a verified permanent user and an active membership in the selected household.

## 1. Approve the release and target

Review the release diff, authorize its commit and push to `Act-Martin-Segovia/budget_app` on `feature/sobio-v2`, and record the resulting SHA. Separately approve the Supabase organization, project ref, production branch, PostgreSQL version and region. Use a dedicated, empty project with PostgreSQL 16+ (17 was rehearsed). The proposed Render service is Free in Oregon. Select the Supabase region with the household owner's agreement. Check both account plans, remaining free capacity and billing limits in their dashboards. Pause if either provider would create billable resources. [Render regions](https://render.com/docs/regions) · [Supabase regions](https://supabase.com/docs/guides/platform/regions)

## 2. Prepare hosted Supabase

1. In **Authentication → Sign In / Providers**, enable Email/password and Confirm Email. Disable **Allow new users to sign up**, anonymous sign-ins and unused providers. In **Authentication → Users → Add user → Create new user**, the account owner or trusted administrator creates the one approved permanent email/password user. Confirm the email through a trusted identity check. Record its Auth UUID privately. Keep public signups disabled during this step. The app has no invitation or household-creation endpoint. [Auth configuration](https://supabase.com/docs/guides/auth/general-configuration)
2. Keep the hosted Data API disabled during the initial database installation, or keep the new app schemas unexposed until migration verification. The repository's `supabase/config.toml` is for local testing and enables local signups. Apply the hosted settings individually.
3. After approval to connect to this exact project, authenticate the Supabase CLI **3.5.0** locally using `supabase login` or its protected credential mechanism. Use a clean checkout of the approved SHA. Set shell variable `SOBIO_PROJECT_REF` to the approved project ref. A database password, if needed, belongs in the administrator's credential store or private prompt. In the target project's SQL Editor first confirm the database version, required platform functions and lack of collisions:

   ```sql
   SELECT current_database(), current_user, current_setting('server_version'),
          to_regprocedure('auth.uid()'), to_regprocedure('auth.jwt()'),
          to_regrole('authenticated'), to_regrole('anon'), to_regrole('service_role');
   SELECT to_regnamespace('sobio'), to_regnamespace('sobio_api'),
          to_regrole('sobio_membership_reader'), to_regrole('sobio_planner_writer');
   ```

   The first query should resolve every named prerequisite. For a first install, the second should return four nulls. Confirm the migration identity can create schemas and NOLOGIN roles and temporarily grant SET membership for function ownership transfer. Local tests cover a restricted migration administrator. Hosted privileges must be checked on the selected project.

4. Preview from the repo root. The explicit remote ref avoids accidentally selecting a personal local stack or a previously linked project.

   ```sh
   supabase migration list --remote="$SOBIO_PROJECT_REF"
   supabase db push --remote="$SOBIO_PROJECT_REF" --skip-vault --dry-run
   ```

   Review the printed target, remote history and exact pending files with the owner. A first install expects these four, in this order:

   | Migration | Database change |
   |---|---|
   | `20261203000100_household_scope.sql` | Private household definitions, membership helper role and forced RLS |
   | `20261203000200_personal_planner.sql` | Restricted writer, monthly plan and purchase revisions, scoped RPCs |
   | `20261204000100_guided_planner.sql` | Savings targets, contributions, credits, guide state and legacy plan backfill |
   | `20261204000200_split_purchases.sql` | Per-revision purchase splits, split-linked credits and prior purchase backfill |

   The CLI lists files and skips seeds, separate role files and Vault updates. The SQL itself creates the two restricted roles. A dry-run does not execute the SQL or certify privileges. Stop on a different target, unexpected pending file, existing Sobio data, partial migration history or an unexpected role collision. [Supabase CLI](https://supabase.com/docs/reference/cli/supabase-db-push)

5. **Obtain explicit approval for that target and that dry-run before applying.** Then execute:

   ```sh
   supabase db push --remote="$SOBIO_PROJECT_REF" --skip-vault
   supabase migration list --remote="$SOBIO_PROJECT_REF"
   supabase db push --remote="$SOBIO_PROJECT_REF" --skip-vault --dry-run
   ```

   Confirm all four versions are recorded and the second dry-run is empty. Each migration is transactional. If one fails, inspect the history before retrying. Use a reviewed forward repair for an already populated database. The local reset and rollback scripts are for disposable fixtures.

6. Use a TLS-verified administrative `psql` connection to the approved primary database (direct or session pooler, from the project's **Connect** panel). Set `PGHOST`, `PGPORT`, `PGUSER`, `PGDATABASE=postgres`, `PGSSLMODE=verify-full` and the appropriate trusted `PGSSLROOTCERT` locally. Use the password prompt or a protected password file. Run `psql -X -f backend/db/verify_release.sql`. It checks the RPC inventory, exposed-schema objects, grants, helper roles, invoker views, ownership and forced RLS using a read-only transaction.
7. In **Integrations → Data API** (API settings), set **Exposed schemas** to exactly `sobio_api`, use `extensions` for the extra search path, and enable the Data API. Remove default `public` and `graphql_public` exposure for this dedicated project. The migrations supply the narrow grants. Direct calls with a publishable key and user JWT still pass through PostgREST, `auth.uid()`, the household selector and live membership. [Custom schemas](https://supabase.com/docs/guides/api/using-custom-schemas)
8. With approval for first-owner provisioning, open the same administrative `psql -X` session from the repo root and enter:

   ```text
   \set first_release 1
   \prompt 'Verified permanent Auth user UUID: ' owner_id
   \prompt 'Household name: ' household_name
   \i backend/db/provision_personal.sql
   ```

   This locks the household tables for the transaction, checks for an empty household installation and a confirmed permanent identity, creates the household and owner together, and returns its UUID. An unexpected existing household or a repeat stops the transaction. If the result was lost, verify the existing membership with the administrator. The setup identity needs administrative visibility through forced RLS. Keep it out of Render.

## 3. Approve and configure Render

Use the repository's `render.yaml`. Proposed settings are **Web Service**, **Docker**, repo root, `./Dockerfile`, **Free**, **Oregon**, branch `feature/sobio-v2`, automatic code deploys off, and health check `/healthz`. No disks, workers, Render database, pre-deploy command or Docker command override. Review the Blueprint preview, GitHub repository access, branch SHA and billing before authorizing the connection and initial deployment. The first Blueprint apply can immediately start a build. Keep subsequent Blueprint syncs manual. [Render Blueprint reference](https://render.com/docs/blueprint-spec)

| Render variable | Source |
|---|---|
| `SUPABASE_URL` | Approved project's canonical HTTPS origin, exactly as used in its access-token issuer before `/auth/v1` |
| `SUPABASE_PUBLISHABLE_KEY` | Project Settings → API Keys → publishable key (`sb_publishable_` type) |
| `SOBIO_HOUSEHOLD_ID` | UUID returned by the approved owner bootstrap |
| `PORT` | Render supplies it. Docker binds `0.0.0.0` to this port |
| `RENDER_EXTERNAL_URL` | Render supplies the canonical HTTPS origin for its assigned hostname |
| `SOBIO_PUBLIC_URL` | Leave unset for the first onrender.com release. An approved custom HTTPS origin can override it later |
| `SOBIO_ENV` | Docker image sets `production` |

Enter the first three through the Render dashboard. The publishable key is delivered to the browser by design. Authenticated calls forward the user's original access token after verification with Supabase Auth. Database passwords, secret keys, JWT signing secrets, CLI credentials and service-role tokens belong outside this service. [Supabase API keys](https://supabase.com/docs/guides/getting-started/api-keys) · [Render environment variables](https://render.com/docs/environment-variables)

Once Render assigns the URL, set hosted **Authentication → URL Configuration → Site URL** to that exact HTTPS origin. Allow only that exact origin/root for redirects. Remove development and wildcard redirect URLs. Email/password sign-in happens on the same page. FastAPI accepts that one Host and browser Origin, serves both UI and API, and enables no cross-origin API sharing. Browser Auth connections go directly to the configured Supabase origin. Requests without an Origin still need independent authentication and household authorization. [Supabase redirect URLs](https://supabase.com/docs/guides/auth/redirect-urls)

Render terminates HTTPS. Confirm HTTP redirects to HTTPS and the dashboard's deployed commit matches the approved SHA. `GET /healthz` returns only process status after startup validates environment and frontend presence. Test authenticated database access separately. Startup runs only Uvicorn as an unprivileged user. Docker excludes setup scripts, SQL and fixtures. Application access logging is disabled; startup and upstream-unavailable messages carry no payloads. Keep provider request, database and Auth logs restricted to administrators. Keep credentials and financial details out of URLs. [Render health checks](https://render.com/docs/health-checks)

## 4. First hosted acceptance session

Obtain approval for synthetic entries in the selected household and for the outsider check. Before real entries, use a dedicated test month and a distinct merchant name. Use the actual HTTPS origin from both Mac and iPhone Safari. Keep credentials in the browser or a private local client.

1. In a signed-out browser confirm the sign-in screen and an HTTP 401 for `GET /api/export`. Sign in as the owner. In Plan enter income 3,000, savings targets 200 and 300, spending budgets 100 Baby and 400 Groceries, plus debit and Visa labels. Starting allowance and remaining capacity should both be 2,500.
2. Add a 500 Visa purchase split 100 Baby and 400 Groceries. Check net spending 500, gross Visa 500, and remaining capacity 2,000. Refresh on the second device and inspect both allocations in Activity.
3. Record a 30 refund on the Baby split, received in the test month. If received on debit, expect Baby net 70, Groceries 400, Visa gross 500, debit credits 30, household net 470, and remaining capacity 2,030.
4. Explicitly confirm a 100 contribution to the 200 savings target. Check 100 contributed, planned savings 500, allowance 2,500 and remaining capacity 2,030. Refresh, inspect the monthly report and download the household JSON privately. Verify one purchase ID, its splits, the linked credit, and the contribution.
5. With an approved permanent account without membership (admin-provisioned if needed), check HTTP 403 for `GET /api/export` and for direct `POST /rest/v1/rpc/month_view` with the publishable key, that account's JWT, `Content-Profile: sobio_api`, the selected `X-Sobio-Household`, and matching `target_household` and `plan_month` arguments. Anonymous Data API requests must fail with 401/403. A valid member requesting `Content-Profile: sobio`, `public` or `graphql_public` must receive a schema denial. Record status codes only. Keep public signup disabled.
6. Void the test credit first, then its purchase, then the contribution. Verify zero current activity and retained revisions. Archive test-only definitions. Preserve any test plan revisions in the designated month or restore prior plan amounts via a new revision. Keep the export in private backup storage. The local E2E runner creates accounts and fixtures exclusively on loopback.

Record the final HTTPS URL, deployed SHA, tested devices, financial results and denial status codes after actual hosted acceptance.
