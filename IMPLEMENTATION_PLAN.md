# Sobio v2 — phased implementation roadmap

**Status:** Planning deliverable, not authorization to alter application code.  
**Reference:** All five documents in `docs/requirements/`, with Topic 04's later income assumption superseding earlier income-receipt interpretations.  
**Development approach:** Build v2 alongside the current working Streamlit application; validate before any cutover or legacy data migration.

## Product outcome and V1 scope
A household-scoped, mobile-first PWA for planned income and savings, custom category budgets, expense entry by debit/credit **label**, month-end manual review, reports/trends, rule-based alerts, and carefully permissioned AI transaction entry and report commentary. No bank aggregation, account balances, card bills or settlement ledger.

## Provisional architecture (confirm at Phase 0)
- **Frontend:** React + TypeScript, mobile-first PWA, navigation and accessible forms, service worker/installability; keep offline writes out of scope unless explicitly approved.
- **API:** Python (FastAPI proposed), deterministic budgeting domain package with tests, role/household authorization and typed validation.
- **Data:** PostgreSQL/Supabase and versioned SQL migrations. Server-side membership checks and PostgreSQL row-level security where applicable. Do not reuse legacy per-username SQLite files as the new operational DB.
- **Background jobs:** idempotent recurring entries/alerts and reminders, provisioned separately from browser sessions. Design actual hosting/scheduler after functional core.
- **AI:** OpenAI API exclusively via server-side proxy, restricted household read tools and confirmation-gated transaction commands. Only aggregate financial summaries for automatic month-end narratives.
- **Infrastructure:** local development first; choose free or paid deployment only after integration tests and reliability review. No hosting or API charges required for phases 0–2.

## Phase 0 — Freeze requirements and establish repository baseline (no app-code changes)
**Tasks**
1. Verify working branch (e.g. `feature/sobio-v2`) and clean `git status`.
2. Add `AGENTS.md`, this plan, and five requirements `.txt` files under `docs/requirements/`.
3. Inspect `src/budget_app/app/main.py`, `src/budget_app/app/helper_functions.py`, `src/budget_app/db/db.py`, `src/budget_app/sql/schema.sql`, `src/budget_app/utils/billing.py`, tests, packaging, and dependencies. Verify local test runner before any refactor.
4. Inventory legacy tables/features/data types and create a preservation/migration mapping (without changing data).
5. Document unresolved policy questions in `docs/OPEN_DECISIONS.md` and obtain product choices where outcomes could materially change financial totals.
6. Decide the minimum V1 subset for the first integrated release; keep all agreed requirements on roadmap, but don't implement everything in the first PR.
**Acceptance:** all five requirement files present and unedited; a reproducible test baseline (or documented blockers); a reviewed schema proposal; no modifications to legacy app logic; no secrets checked in.

## Phase 1 — Architecture, tooling, and financial domain skeleton
**Tasks:** agree frontend/API libraries; establish separate app folders (suggest `frontend/` and `backend/`); lint/format/test commands and basic CI; deterministic budget arithmetic/types using decimal-safe numbers; month/date and currency conventions; role/household authorization interface; local database and test setup. Preserve Streamlit app.
**Tests:** category spend, remaining allowance, 80%/100% boundaries, fixed budget snapshots, multi-tenant authorized context, failure cases.
**Acceptance:** clean local setup and tests passing, no live secrets, existing app still starts.

## Phase 2 — Multi-household database, auth, and core financial planner
**Tasks:** Supabase/PostgreSQL schema for users, household memberships, payment method labels, savings destinations, categories/subcategories, standard budget templates, monthly income assumptions, monthly plans, one-off income allocation to categories/planned savings, budget adjustments and audit events; minimum read/write API endpoints; strict tenancy enforcement.
**Tests:** cross-household access denial, authorization to import/export, independent household plans, invalid/fractional/negative amount checks, no bank balances/transfer ledger.
**Acceptance:** independently signed-in household users cannot access the other household even via hand-crafted API requests.

## Phase 3 — Mobile PWA shell and planning UX
**Tasks:** accessible login, household switching, Home (income-based remaining allowance as main metric), category warnings (80%, >100%), Budgets list, category details, budget-edit workflow with recorded funding source and current-month default/future-month opt-in, user settings for payment labels, savings destinations and categories. Apply existing dark palette. Confirm final navigation/font/logo.
**Tests:** relevant UX journeys on phone + desktop, keyboard/a11y, math from API rather than frontend duplication.
**Acceptance:** user's original plan and adjusted allowances remain separately inspectable; budget transfers/reallocations cannot conjure additional spending capacity.

## Phase 4 — Transaction workflows
**Tasks:** Quick Add with blank amount/category/combined 'Paid with', editable today date; detailed expense/split; safe corrections and voids with audit trail; linked refunds/reimbursements recognized in receipt month; robust duplicate warnings; standardized CSV preflight/edit/exclude/one-shot atomic import; recurring expense rules automatic vs pending and idempotent scheduler. Reconcile recurring *income* requirement with no-income-receipt policy before implementing it.
**Tests:** split sum == purchase, net category spending and card report distinctions, true/false positive duplicates and explicit overrides, repeated CSV import, closed-month correction, rollback on failed batch, scheduler replay.
**Acceptance:** all supported transaction entry methods produce consistent reports and never count a purchase more than once.

## Phase 5 — Savings and month-end close
**Tasks:** planned savings vs confirmed contribution record (amount/date/destination, no source account), surplus category decisions reset/carry/actually saved, manually funded reallocations for deficits, uncovered deficit acknowledgment, idempotent closing operations, original budget and close decision preservation, carryover processing, reporting impact of subsequent edits, notifications to review invalidated close decisions.
**Tests:** overspending covered/partially uncovered, surplus cannot be allocated twice, savings confirmations cannot be inferred, rollover into existing/future months, closed-month correction revalidation.
**Acceptance:** closed month has reproducible, auditable financial results, even with uncovered deficit; no bank balance reconciliation.

## Phase 6 — Reports, trends, and exports
**Tasks:** Home income-based remainder, Monthly Report summary-first expandable detail, individual credit-card spending immediately visible and clearly not a statement amount, debit totals, per-category original/adjusted/actual, planned vs actual savings, month-end decision history, 12-month trends including in-progress month excluded from completed-month statistics, CSV/PDF for month and trends.
**Tests:** aggregate reconciliation under refunds and cross-method reimbursements; historical baseline vs later adjustments; filters, partial-month exclusions; authorized household only in exports.
**Acceptance:** deterministic output matches known worked examples and never mislabels card purchases as actual bill due.

## Phase 7 — Spending alerts, AI-assisted entry and AI month-end narrative
**Tasks:** immediate deterministic alerts for category/overall 80% and >100% with idempotent per-budget/per-month threshold record, in-app notification bell, user-specific optional mobile push, per-5-day reminder to *manually* download backup (separate from Topic 05); chat initiated solely by user; preview/edit/confirm AI-created transactions and separately approved merchant memory; saved month-end 3–5 aggregate-only insights with manual regenerate and failure-safe close.
**Tests:** 80%, 100%, >100%, zero budgets, refund down-cross/re-cross, repeated background job, per-user push choices, AI permission and consent, AI unavailable at close, aggregate-only AI payload logging guard, tenant isolation.
**Acceptance:** AI never writes a transaction by itself, never learns merchant preference without opt-in, and never proactively sends non-month-end AI analysis.

## Phase 8 — Portable backups, legacy import, hardening and release
**Tasks:** versioned per-household backup package and user-triggered download, restore validation/preview/explicit overwrite confirmation, import of old SQLite Sobio records with user-reviewed category mapping, testing against representative fixtures, error monitoring, deployment/PWA checks, privacy/security tests, backup reminder scheduling, documentation and final cutover plan. **Never add automated off-site backups.**
**Tests:** restore isolation and idempotency, corrupted/incompatible archive rejection, old data preserving original financial events, destructive rollback, user-session and secret protection, iPhone PWA smoke tests.
**Acceptance:** authorized household can manually export/restore, no other household is touched; production cutover only with owner approval and recorded rollback plan.

## Decisions to obtain before irreversible or misleading implementation
1. **Recurring income discrepancy:** Topic 03 allows confirmation-required income scheduling, while Topic 04 treats planned income as realized with no payment-confirmation workflow. Recommend making recurring income schedule a planning template, not a deposit transaction; **not yet approved**.
2. **Carryover accounting:** exactly how positive category carryover changes category allocation vs overall income-based remainder, and how to prevent funding being counted twice.
3. **Budget funding:** how unallocated spending allowance is represented; allocation limits when categories sum to more/less than income minus planned savings.
4. **Additional income:** whether the whole extra amount must be allocated to categories and/or planned savings; savings-goal selection at planning time.
5. **Closed-month edits:** dependency invalidation and explicit re-review handling in already-closed subsequent months.
6. **Refund/reimbursement attribution:** if repayment goes to a payment method other than original card, design report reconciliation between net expenses and gross/net card purchases.
7. **Operational choices:** CSV columns, import split representation, currency/timezone, backup encoding/encryption, auth/session controls, notification scheduler/push service and graceful outages.
8. **UI:** final navigation, font/logo, accessible layout; prototype is reference only.

## Recommended first Codex task (READ ONLY)
> Read `AGENTS.md`, `IMPLEMENTATION_PLAN.md`, and every `.txt` in `docs/requirements/`. Analyze the current Sobio repository and its automated tests. Do NOT modify any files, install dependencies, or make external changes. Summarize the reusable business logic, legacy data migration risks, and conflicts or undefined calculation rules that must be resolved before Phase 1. Propose a minimal architecture for the new React/Python/PostgreSQL system and a first small implementation PR, including exact files and tests. Wait for approval before writing code.

## Development rules
- One approved phase, preferably one small feature branch/PR, at a time; check tests and `git diff` after each change.
- Do not delete or rename old source without a reviewed migration/cutover plan.
- Prefer simplicity for first release; feature flags and stubs for integrations that would otherwise add paid hosting or API costs.
- Track completion in this file only after tests pass and owner reviews results.
