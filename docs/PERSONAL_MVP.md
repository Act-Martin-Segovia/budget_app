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

## Upgrade an existing personal household

Stop the old uvicorn process and keep the existing project directory, branch, stack and `.env`. Download a household export from **Report** before upgrading. For recovery to the exact previous database, take a private local PostgreSQL backup before applying the migration. From the checkout with the existing virtual environment:

```sh
npm --prefix frontend run build
.venv/bin/python backend/db/setup_local.py
.venv/bin/uvicorn sobio.api:app --app-dir backend --env-file .env --host 127.0.0.1 --port 8000
```

The helper applies pending migrations to the named local stack. Migration 0003 assigns each previous nonzero monthly savings total to **Previously planned savings**, preserving every plan revision, its income and its original category allocations. No actual contributions are inferred. You can distribute the current target across named goals in a new plan revision. Migration 0004 adds one full-amount allocation to every existing purchase revision, including voids, and links existing credits to that allocation. Legacy credits retain their original revision-one reference and their existing category reporting. New credits identify the exact purchase revision and split selected at entry. Both upgrades run transactionally. After new financial entries have been recorded, use a forward repair to retain them. A database reset would discard personal data.

## First household session

1. The welcome guide opens over the planner. Use the action on a step to jump into setup, or dismiss it and reopen **Help / Setup guide**. Its checks reflect positive planned income, a funded spending category, a targeted savings category, an active payment label, and a recorded expense or contribution. The financial setup checks use the selected month. The first entry can be in any month. Each member can finish or dismiss the guide independently.
2. In **Plan**, create spending categories, savings categories with optional destination labels, and payment labels. Enter income, spending budgets and individual savings targets under **Monthly funding**, then save. Compare original and current amounts, including unallocated allowance. Each save creates a revision. Archiving retains the definition and its history.
3. **Quick add → Expense** starts with one category. Choose **Split into categories** to divide a receipt. Enter each category amount and optionally a subcategory. Add subcategories under **Plan → Spending categories**. The remaining unallocated amount must reach zero before saving. The receipt has one date, merchant and payment label. In **Activity → Edit**, you can convert an earlier purchase or revise its breakdown. **Quick add → Savings contribution** records a dated amount only after confirmation. You can exceed the target. To update the target as well, choose the combined option and confirm both changes. This uses the selected month's saved plan. **Activity** supports editing, voiding and inspecting the revisions.
4. For a refund or reimbursement, open **Activity** in the purchase month, select **Record reimbursement**, choose the original allocation and credit type, then enter the receipt date and receiving label. Unknown labels are allowed. Activity shows the credit in its receipt month. Each credit reduces net spending in the selected allocation’s category. Gross purchases stay on the original payment label. Correct or void linked credits before removing or recategorizing their allocation, reducing it below the credited total, or voiding the purchase. Sobio blocks credits dated before purchase and cumulative credits above the selected allocation.
5. **Overview** and **Report** distinguish spending against budget from contributions toward targets. A $3,000 income plan with $200 Vacation and $300 General Savings targets has $2,500 of spending allowance. A $100 contribution leaves this allowance intact. Increasing Vacation's target to $300 lowers it to $2,400. A $40 reimbursement received on debit against a $100 Visa purchase leaves $100 gross on Visa and reduces household spending to $60.
6. **Report → Export household data** downloads all months, definitions, plan revisions, targets, purchase revisions, savings contributions and linked credits with their revision histories, plus recurring rules and occurrences. The JSON format is `sobio-personal-v4`. Each purchase revision contains its ordered splits and each credit revision identifies its linked allocation. Keep it privately with your manual backups.

## Recurring expenses

After applying migration `20261204000300_recurring_expenses.sql`, open **Plan → Recurring Expenses**. An owner first saves the household timezone, such as `America/Regina`. Create a weekly or monthly expense with one payment label and one or more exact category allocations. The first scheduled date is the selected start date. Later monthly dates use the selected anchor and fall on the last day when a month is shorter.

Opening or refreshing Sobio as an owner or editor processes due active dates. Automatic expenses appear in Activity under their scheduled dates. Review mode adds a queue to Overview where you can edit the pending amount, confirm, skip, or link an existing purchase dated that day. For an upcoming date you have already recorded, use **Link purchase to next date** under the rule in Plan. Purchases recorded separately remain independent until explicitly linked. Pause or end keeps posted expenses and already-generated pending items. Resume skips the inactive interval. Changing a rule keeps generated pending snapshots available for separate review and leaves posted purchases and their revisions intact. If a payment label or category is archived, an affected automatic occurrence is sent for review so you can change its details or skip it.

The export includes `recurring_timezone`, `recurring_rules`, and `recurring_occurrences`. Rules carry their version, schedule, mode, status, payment label and category allocations. Occurrences retain their stable ID, rule ID, scheduled date, allocation snapshot, version and resolution details, including skipped and pending items. An occurrence recorded by linking an existing purchase has `resolution: "link"`. Posted and linked occurrences reference the exact purchase revision through `purchase_id` and `purchase_version`, even after a later edit or void. Purchases and their revisions are stored once in the `purchases` array. Payment and category IDs refer to the exported definitions, including archived ones. Rule versions identify the current saved rule. Earlier rule edits and pending edits are not stored as separate revisions.

## Request and data boundaries

React signs in with Supabase Auth. FastAPI asks the configured project's Auth service to validate each bearer token, checks its subject, issuer, audience, user role, expiry and permanent-user status, then forwards the original token to PostgREST. Normal requests use a publishable key. FastAPI supplies a single household UUID from its deployment configuration. Each RPC verifies that UUID against the selected household header and the user's live membership. Use the same canonical Supabase URL in the browser, backend, and JWT issuer. [Supabase Auth user validation](https://supabase.com/docs/reference/javascript/auth-getuser)

Only expose `sobio_api`. Keep `sobio` private. RLS is forced on all application tables. Read operations run as the invoking user. Financial commands execute as a separate non-login, non-owner role with scoped table permissions. Guide preferences use invoker permissions and RLS for the individual member. This role reads only its own live membership under RLS and cannot modify member roles, revise or delete audit rows, or bypass RLS. Direct Data API calls must satisfy the same scopes, monetary and version constraints. Scoped composite foreign keys bind each financial reference to its household. [Supabase custom schemas](https://supabase.com/docs/guides/api/using-custom-schemas)

Amount inputs use decimal strings in the application. PostgreSQL enforces nonnegative plan values, positive purchases, cent precision and an upper limit of 999,999,999,999.99 per input. Whole plan revisions and their category rows save atomically. Each immutable purchase revision has an ordered breakdown. The write RPC verifies the exact sum and PostgreSQL checks it again at commit. Category totals use the allocation rows. Gross household and payment-label totals use each current purchase header once. Credits are serialized against edits and other credits for the same purchase. Functions reject stale versions, including concurrent duplicate creates. Reads find the latest purchase revision before filtering by month. Python calculates totals using Decimal and the existing financial-domain functions. Warnings begin at 80%, including exactly 100%. Spending above the allowance and any negative overall allowance are Over Budget.

## Verify

From the repository root after installing dependencies and building the frontend:

```sh
PYTHONPATH=backend .venv/bin/python -m unittest discover -s backend/tests
bash backend/tests/postgres/run_household_scope.sh
bash backend/tests/e2e/run_local.sh
```

The PostgreSQL test runner requires 16+ server binaries on PATH. It creates and removes a guarded disposable cluster and exercises simulated authenticated identities under restricted credentials. The browser runner starts a separate disposable native stack, provisions synthetic accounts, invokes real Auth/PostgREST, starts a temporary FastAPI server, and drives Chrome at a 390 × 844 viewport. It stops its test services on exit. The test stack uses separate loopback ports 55461 and 55462 and exercises upgrading the previous MVP. CLI start output and generated credentials stay in private temporary directories. The browser test does not use your personal credentials, database or `.env`.

Legacy tests use a separate test dependency set:

```sh
.venv/bin/pip install pytest python-dateutil
.venv/bin/python -m pytest -q tests
```

## Private production deployment

Use the first-release procedure for the hosted project, owner setup, Render service, approval gates and device checks. [Private deployment](PRIVATE_DEPLOYMENT.md)

## Release boundaries

One configured household per app deployment. The database supports multiple households and per-member roles. Initial owner provisioning is administrative. Each purchase has one paid-with label and one or more category allocations. Each refund or reimbursement entry applies to one allocation. For a credit covering several categories, enter the amount for each separately. Monthly plans are explicitly entered and saved. The UI displays dollars with cents. The manual export covers financial data and definitions, and omits authentication and membership administration. Import/restore, additional-income entry, reusable monthly templates, carryovers, closing and offline writes are outside this slice. Docker image execution, managed hosting and physical iPhone Safari require separate deployment/device checks.
