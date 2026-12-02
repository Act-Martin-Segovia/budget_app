# Sobio Budget Planner — current repository context

This document records the behavior of branch `feature/sobio-v2` at commit `d35efb8`. It is based on source and test inspection. The review did not launch the app or execute the tests. Redesign requirements are pending.

Sobio is a local-first Streamlit application built around a monthly transaction ledger. It tracks three balances with different meanings. The **monthly budget balance** includes all posted transactions, **bank cash** includes entries assigned to each bank account, and **savings balances** come from a separate ledger. A card purchase or savings transfer can affect these figures differently.

## Architecture and dependencies

| Component | Responsibility |
| --- | --- |
| [Streamlit entry point](src/budget_app/app/main.py) | A single roughly 2,500-line script handles sign-in, session state, validation, transaction submission, charts, and four tabs covering the dashboard, transactions, settings, and backup restore. Some financial rules live in form handlers. |
| [Application helpers](src/budget_app/app/helper_functions.py) | Settings operations, recurring-entry previews, account queries, allocation calculations, and reporting. These functions query SQLite directly. |
| [Database module](src/budget_app/db/db.py) | Opens SQLite connections, enables foreign keys, initializes and migrates the schema, writes ledger entries, and opens and closes months. The UI calls both this module and the application helpers. |
| [Billing utility](src/budget_app/utils/billing.py) | Calculates statement months and due dates independently of Streamlit and SQLite. |

The project targets Python 3.11+. Streamlit provides the UI, bcrypt verifies password hashes, and python-dateutil handles calendar arithmetic. The app imports Altair for charts, although neither dependency manifest declares it explicitly. pandas appears only in `requirements.txt` and has no direct application import. SQLite comes from Python’s standard library. Development tools include pytest, Ruff, and SQLFluff. [Project metadata](pyproject.toml) · [Requirements](requirements.txt) · [Makefile](Makefile)

The README documents the database module’s default path, `db/budget.db`. The Streamlit entry point requires sign-in, reads bcrypt hashes from Streamlit secrets or a local `users.json`, and selects `data/<username>.db`. A user can download this file as a backup. Restore checks that SQLite can read the upload, then replaces the user’s database after confirmation. [README](README) · [Sign-in and restore](src/budget_app/app/main.py) · [Backup validation](src/budget_app/app/helper_functions.py)

## Database structure

The schema defines ten tables. Months use `YYYY-MM` text keys, transaction dates use ISO date text, and monetary amounts use SQLite `REAL`. Categories and subcategories are text fields. [SQL schema](src/budget_app/sql/schema.sql)

| Tables | What they represent |
| --- | --- |
| `months`, `account_month_balances` | One overall opening balance, ending balance, and open/closed status per month. A separate row keyed by month and bank account stores each bank account’s opening and ending cash balances. |
| `bank_accounts`, `credit_cards`, `savings_accounts` | Account definitions with active flags and effective month ranges. Each card belongs to a bank account and has statement-close and due days. A savings or investment account can have a linked bank account. |
| `transactions` | The signed monthly budget ledger. Each entry has a category and can reference a bank, card, or savings account. Card entries can also carry a statement month, due month, and due date. |
| `savings_movements` | A separate signed ledger for savings opening balances, contributions, and withdrawals. A movement can link to the budget transaction that caused it. |
| `fixed_expenses`, `income_sources` | Recurring templates with an amount, day of month, subcategory, and account assignment. The app copies active templates into the transaction ledger when a month opens. |
| `budget_objectives` | Allocation percentages and active flags. The UI uses category-level objectives for Fixed, Variable, and Savings. Objectives have no month key. |

New databases start from the SQL schema. On authenticated reruns, Python migration code checks for older tables and columns, adds indexes, and handles older savings-ledger formats. Both the schema and the migrations determine compatibility with existing backups. [Database initialization and migrations](src/budget_app/db/db.py)

## Main financial workflows

1. **Configure and open a month.** The UI requires bank-account setup, active fixed expenses, income sources, and objectives. It previews recurring entries and lets the user carry forward the previous month’s available bank ending balances or enter fresh amounts. Their sum becomes the month’s opening balance. Opening the month immediately posts recurring income and bills, including entries dated later that month. Due days are clamped to month-end. The dashboard’s projected ending balance includes future-dated recurring entries from day one. [Initialization screen](src/budget_app/app/main.py) · [Month-opening logic](src/budget_app/db/db.py)

2. **Record income and spending against a plan.** Manual entry offers Income, Variable Expense, and Savings for an open month. Income is positive and assigned to a bank account. Variable expenses are negative and can use debit or a credit card. Each category’s planned amount equals the month’s recorded income multiplied by its active allocation percentage. The three percentages may total less than 100%. A variable expense or savings contribution that exceeds its target prompts for confirmation and can still be posted. [Transaction form](src/budget_app/app/main.py) · [Allocation calculations](src/budget_app/app/helper_functions.py)

3. **Track credit-card timing.** A charge counts as spending in the purchase month. A purchase on or before the statement-close day belongs to that month’s statement. A later purchase rolls to the next statement. Payment is due in the month after the statement, with the due day clamped to month-end. The app stores these dates. Card payments are not posted automatically. One test starts with $3,000, posts $1,200 of debit rent and a $75 card charge, and expects a **$1,725 monthly ending balance** and **$1,800 bank ending balance**. [Billing calculation](src/budget_app/utils/billing.py) · [Month-end example](tests/test_fixed_expenses.py)

4. **Move money into and out of savings.** A contribution creates a negative bank-budget transaction and a positive savings movement. A savings-funded purchase creates three records: a transfer into the linked bank account, the expense from that account, and a withdrawal from savings. The two bank entries cancel, the expense counts in its spending category, and savings falls. A savings opening balance contributes to the account balance and is excluded from contribution history. The dashboard shows current savings across months, even when the user selects an earlier budget month. [Transaction submission](src/budget_app/app/main.py) · [Savings-funded purchases](src/budget_app/db/db.py) · [Savings reporting](src/budget_app/app/helper_functions.py)

5. **Review and close.** The dashboard compares plans with actuals and breaks spending down by subcategory and card. The transaction view supports filtering and grouping. On confirmation, closing stores the overall ending balance as the opening balance plus all signed transactions. It calculates each bank ending balance using only entries assigned to that account and blocks further ordinary transaction entry for the month. The close workflow has no bank-statement matching step. [Dashboard and transaction view](src/budget_app/app/main.py) · [Close calculation](src/budget_app/db/db.py)

## Details that matter for a redesign

- **Historical plans can change.** Editing a recurring template leaves its previously posted transactions intact. Editing an objective can change the plan displayed for an earlier or closed month because reports read the currently active percentage. Savings opening balances can also be entered for any initialized month, including closed months. [Objective lookup](src/budget_app/app/helper_functions.py) · [Opening-balance entry](src/budget_app/app/main.py)
- **Some financial actions span separate commits.** Month creation, recurring postings, and per-account opening balances are saved in stages. Savings contributions and savings-funded purchases also commit their component records separately. An interruption can leave a partial operation. In particular, retrying `open_month` after the month row exists returns immediately, even if some postings are missing. [Ledger writes and month opening](src/budget_app/db/db.py) · [UI submission](src/budget_app/app/main.py)
- **Database selection is shared across sessions.** The signed-in username lives in Streamlit session state. The active database path lives in a mutable Python module global. Concurrent sessions in one process can therefore direct operations to another user’s file. This risk was identified through source inspection. [Session initialization](src/budget_app/app/main.py) · [Connection routing](src/budget_app/db/db.py)
- **Existing tests document expected financial behavior.** Examples cover billing boundaries, legacy fixed-expense migration, recurring card charges, month-end bank cash, savings transfers, opening balances, and subcategory rollups. [Billing tests](tests/test_billing.py) · [Fixed-expense tests](tests/test_fixed_expenses.py) · [Savings tests](tests/test_savings.py) · [Subcategory tests](tests/test_subcategories.py)
