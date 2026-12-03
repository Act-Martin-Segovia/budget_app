# Sobio personal household MVP

## Start on this Mac

Run these commands from the repository root. Use Python 3.12, Node 24 or newer, the Supabase CLI 3.5.0, and a PostgreSQL 16+ `psql` client on PATH. The CLI's native runtime supports Apple silicon and downloads its local service binaries on first start. Chrome is needed only for the browser test.

```sh
python3.12 -m venv .venv
.venv/bin/pip install -r backend/requirements-mvp.txt
npm --prefix frontend ci
npm --prefix frontend run build
.venv/bin/python backend/db/setup_local.py
.venv/bin/uvicorn sobio.api:app --app-dir backend --env-file .env --host 127.0.0.1 --port 8000
```

Open **http://127.0.0.1:8000**. The setup helper starts the named local `personal` stack and applies the migrations. On first run it prompts for your local email, password and household name. It verifies the permanent Auth user, provisions the owner's membership in a single SQL transaction, and writes just the public Supabase origin, publishable key and selected household ID to a private ignored `.env`. Local email confirmation is disabled for development. The app's sign-in screen uses those same email and password credentials. Keep the generated configuration and the same project directory and branch between runs.

If `.env` already exists, setup preserves it. Check it against [.env.example](../.env.example). Start the stack again with the same helper after restarting your computer. Stop the API with Ctrl-C and stop the local stack while preserving its data with:

```sh
SUPABASE_EXPERIMENTAL_STACK=1 supabase stack stop --stack personal
```

The repository's tested tool versions are Python 3.12.16, Node 26.14.0, Supabase CLI 3.5.0, native PostgreSQL 17.12, PostgREST 16.6 and Supabase Auth 2.199. PostgreSQL 16.16 also passed the independent migration tests. Local tool binaries installed in temporary directories for development will need replacing if the OS clears them. [Supabase CLI setup](https://supabase.com/docs/guides/local-development/cli/getting-started)

## First household session

1. Open **Plan**. Add each spending category and each paid-with label. Choose **Credit card** or **Debit account** for each payment label.
2. Select the month, enter regular planned income, planned savings, and fixed-dollar category budgets. Save once to establish the original. Later saves create revisions visible in **Plan history**. You may leave some spending allowance unallocated. Total funded category budgets are limited to income less savings, with zero category allocation permitted when allowance is negative.
3. Use **Quick add** from Overview or Activity. Enter the purchase date, amount, category and paid-with label. Merchant and notes are optional. Overview shows income less planned savings less spending. Incoming carryovers are zero in this release.
4. **Activity** supports amendments, voids, and per-purchase history. Editing the purchase date moves recognition into its new calendar month. Refreshing a page reads the saved PostgreSQL data again. Concurrent revisions to the same record conflict and require reloading the latest version.
5. **Report** shows category totals and each credit and debit label's activity. **Export household data** downloads a versioned JSON backup for every month in your selected household, including original and revised plans and purchase history. Store downloads privately. The file contains merchant notes and audit actor IDs. Authentication credentials are excluded.

## Request and data boundaries

React signs in with Supabase Auth. FastAPI asks the configured project's Auth service to validate each bearer token, checks its subject, issuer, audience, user role, expiry and permanent-user status, then forwards the original token to PostgREST. Normal requests use a publishable key. FastAPI supplies a single household UUID from its deployment configuration. Each RPC verifies that UUID against the selected household header and the user's live membership. Use the same canonical Supabase URL in the browser, backend, and JWT issuer. [Supabase Auth user validation](https://supabase.com/docs/reference/javascript/auth-getuser)

Only expose `sobio_api`. Keep `sobio` private. RLS is forced on all application tables. Read operations run as the invoking user. Four write functions execute as a separate non-login, non-owner role with restricted INSERT and SELECT permissions. This role reads only its own live membership under RLS and cannot modify member roles, revise or delete audit rows, or bypass RLS. Direct Data API calls must satisfy the same scopes, monetary and version constraints. Scoped composite foreign keys bind each financial reference to its household. [Supabase custom schemas](https://supabase.com/docs/guides/api/using-custom-schemas)

Amount inputs use decimal strings in the application. PostgreSQL enforces nonnegative plan values, positive purchases, cent precision and an upper limit of 999,999,999,999.99 per input. Whole plan revisions and their category rows save atomically. Each purchase revision is both the audited event and the full single-category allocation. Functions reject stale versions, including concurrent duplicate creates. Reads find the latest purchase revision before filtering by month. Python calculates totals using Decimal and the existing financial-domain functions. Warnings begin at 80%, including exactly 100%. Spending above the allowance and any negative overall allowance are Over Budget.

## Verify

From the repository root after installing dependencies and building the frontend:

```sh
PYTHONPATH=backend .venv/bin/python -m unittest discover -s backend/tests
bash backend/tests/postgres/run_household_scope.sh
bash backend/tests/e2e/run_local.sh
```

The PostgreSQL test runner requires 16+ server binaries on PATH. It creates and removes a guarded disposable cluster and exercises simulated authenticated identities under restricted credentials. The browser runner starts a separate disposable native stack, provisions synthetic accounts, invokes real Auth/PostgREST, starts a temporary FastAPI server, and drives Chrome at a 390 × 844 viewport. It stops its test services on exit. The native stack uses local development ports. Run it before starting the personal stack or after stopping it. CLI start output and generated credentials stay in private temporary directories. The browser test does not use your personal credentials, database or `.env`.

Legacy tests use a separate test dependency set:

```sh
.venv/bin/pip install pytest python-dateutil
.venv/bin/python -m pytest -q tests
```

## Deployment checklist

- After deployment approval, create or select a dedicated Supabase project with PostgreSQL 16+. Enable email/password Auth, verified email and the intended HTTPS site origin. Provision a confirmed permanent user through trusted administration. Disable public signups if only your household will use the project.
- Review and apply migrations `0001` and `0002`, in order, with the migration administrator. The timestamped Supabase migration files link to the canonical SQL. Enable the Data API and expose only `sobio_api` for this application. Check for conflicting endpoints and alternate grants. The local rollback files guard against execution on a populated hosted deployment.
- In an authorized admin psql session set `owner_id` to the confirmed Auth user's UUID and `household_name` to the requested name, then run `\i backend/db/provision_personal.sql` once. Capture the returned household UUID. Keep administrator database credentials in the administrative environment.
- Configure the backend host with `SUPABASE_URL` (canonical HTTPS project origin), `SUPABASE_PUBLISHABLE_KEY` and `SOBIO_HOUSEHOLD_ID`. Build the root Dockerfile with `docker build -t sobio-personal .` and deploy behind HTTPS on port 8000. It serves the built UI and API from one origin. Supply settings at runtime. The image uses an unprivileged runtime user. A process host can also run the local build and uvicorn commands.
- Before entering real household finances, sign in through the deployment on the intended iPhone. Verify purchase persistence across refresh, signed-out and outsider denial, category and per-label totals, plan history, void history and a downloaded export. Save the first backup privately. Use the deployed HTTPS addresses for a physical phone; loopback on the phone points to the phone itself.

## Release boundaries

One configured household per app deployment. The database supports multiple households and per-member roles. Initial owner provisioning is administrative. Each purchase has one category and one paid-with label. Monthly plans are explicitly entered and saved. The UI displays dollars with cents. The manual export covers financial data and definitions, and omits authentication and membership administration. Import/restore, additional-income entry, refunds, split entry, reusable monthly templates, carryovers, closing and offline writes are outside this slice. Docker image execution, managed hosting and physical iPhone Safari require separate deployment/device checks.
