# Sobio Budget Planner — Codex project instructions

## Mission and authority
Build **Sobio v2**, a mobile-first household financial **planning** PWA. This repository currently contains a Streamlit/SQLite application. Preserve the functioning legacy app and existing data while building the new product incrementally.

**Source of truth:** Read all five files in `docs/requirements/` before proposing or implementing product behavior. Read `IMPLEMENTATION_PLAN.md` for development sequence and acceptance criteria. Later confirmed decisions supersede contradictory older descriptions. If two confirmed requirements conflict, **stop and flag the conflict**; do not invent a policy.

**Approval boundary:** Creating these planning documents does **not** authorize modifications to application source code. Until the owner explicitly approves Phase 1 implementation, perform only review, planning, or clarification tasks. Do not write code, migrations, run destructive commands, or modify GitHub remotely without the owner's request.

## Confirmed product boundaries — do not violate
- A planner, **not** a banking/accounting ledger: no bank feed synchronization; no bank or savings balances; no inter-account transfers; no credit-card payment, statement-cycle, due-date, or outstanding-debt tracking.
- Debit accounts/credit cards are **payment-method labels** used to attribute spending; count purchases in the month purchased, including credit cards. Per-card monthly spending helps plan full payment but **is not a bank-verified statement balance**.
- Household-defined categories have explicit monetary budgets; never auto-allocate fixed percentages of income. Subcategories optional.
- Income is a **planning assumption**: planned income is treated as realized for budget purposes, with explicitly allocated one-off additional income. Do not reintroduce income received/variance cards or deposit reconciliations.
- Planned savings reduce available spending; actual savings counts only **confirmed real contributions** (amount, date, destination goal/account; no source account). A month-end 'allocate to savings' decision requires attesting an actual contribution. One-off extra income allocated to savings increases **planned** savings only until a contribution is separately confirmed.
- Month closing involves review of category surpluses/deficits, **manual** redistribution, and individual reset/carryover/actual-savings choices. Closing may retain an uncovered deficit; it does not reduce next month's standard category budgets.
- Manual, CSV-batch and AI-assisted entry share one validation model. Quick Add amount/category/combined 'Paid with' start blank; date defaults to today. Split purchases charge one payment method once. Refunds/reimbursements are distinct linked negative expenses recognized in month received.
- Audited edits/voids allowed in closed months; preserve original budget decisions and flag invalidated month-end conclusions for review. Potential duplicates trigger warnings/overrides, never silent deletion.
- AI can **never save prepared transactions without explicit user review/confirmation**. Merchant categorization memory requires separate explicit opt-in. Only proactive AI analysis is a saved 3–5-point narrative in the month-end report; all other AI analysis is initiated by user chat. Month-end AI receives **aggregated household financial summaries only**, never raw transactions/merchant notes.
- Rule-based alerts at 80% and >100% for categories and overall spending allowance; at most once per threshold/household/budget/month, with per-member opt-in PWA push. Five-day **manual-download** backup reminder is separate. No automated off-site backup.
- Multi-household strict isolation on every API, query, AI tool, report, download, restore, background job, and import. Do not trust household IDs supplied by the client; check active authorized membership.
- Household-scoped portable manual backup/restore with preview and explicit destructive confirmation; a legacy SQLite migration route is required. No automated off-site backup.

## Engineering practices
- Prefer a React + TypeScript mobile-first PWA, a Python API service, and PostgreSQL/Supabase (architectural proposal, not a finalized library choice). Build independently of legacy Streamlit paths until a migration is validated.
- For monetary amounts, use decimal-safe calculations (Python `Decimal`, SQL `NUMERIC`, or integer minor units); never rely on floating point for money. Model transaction type separately from spending category and payment-method type.
- Put authorization checks server-side and enforce row-level protection in PostgreSQL; test cross-household access denial, including service-role/backend paths.
- Use database migrations with rollback/recovery plans. Never point tests at live financial data; use fixtures. Do not copy users' production databases into commits or AI prompts.
- Use explicit, auditable domain events for budgets, adjustments, month close, income allocations, contributions and corrections. Preserve source records. Ensure imports, recurring jobs, alerts, and close-month operations are idempotent and transactional.
- Keep OpenAI API credentials strictly in the backend. Do not print, commit, or expose tokens, passwords, secrets, or household financial records. Keep `.env` files ignored and provide redacted `.env.example` only when appropriate.
- Write unit tests for core budget math and boundary conditions; API/integration tests for authorization and idempotency; E2E tests for the critical user flows. Check existing tests first. Do not break the old app without an agreed cutover.
- UI follows original Sobio dark navy/slate (#111827, #0f172a), amber/gold (#f59e0b, #fde68a), green (#22c55e), red (#ef4444). Font, navigation details and logo placement remain proposals unless approved.
- Keep PRs/commits small, describe changed files and tested behavior, distinguish accepted requirements from proposals, and request approval before destructive or high-impact changes.

## First session instructions
1. Inspect repository and `docs/requirements/*.txt` and `IMPLEMENTATION_PLAN.md`.
2. Run only safe read-only inspection unless implementation was explicitly authorized.
3. Produce a short architecture outline, a dependency/risk list, and any unresolved requirement questions.
4. Before each approved coding phase, state exact files to be changed and acceptance tests.

## Known unresolved policy questions — do not silently decide
- Topic 03 allows confirmation-required recurring **income**, but Topic 04 treats planned income as assumed realized; define whether income schedules remain informational rather than requiring receipt confirmation.
- Positive carryovers, unallocated income-based spending capacity, and additional savings allocations must not double-count the same funds; exact cross-month funding equation remains open.
- Cross-method reimbursements can make net category spending differ from total card/debit activity; the monthly report must explain the reconciliation without claiming equal totals.
- Constraints and migration strategy for prior months after audited corrections, especially months already closed or initialized.
- Exact CSV schema/split encoding, backup encryption/format, scheduler/push architecture, default categories, final navigation/font/logo, and reporting export schemas remain to be specified.

## Reference material
`docs/requirements/` contains the five approved topic files. `docs/REFERENCE_NOTES.md` explains reference prototypes and known source-code locations. `IMPLEMENTATION_PLAN.md` is a staged roadmap, **not** an instruction to implement everything at once.
