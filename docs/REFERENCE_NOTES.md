# Source references and boundaries

These five `.txt` files in `docs/requirements/` are the **verbatim finalized requirement artifacts**, not rewritten summaries. Consult them for binding decisions; treat anything under 'open implementation details' as a question, not consent to choose a behavior.

The current GitHub repo `Act-Martin-Segovia/budget_app` has a Streamlit frontend and SQLite implementation, with source paths (as inspected):
- `src/budget_app/app/main.py`: Streamlit UI
- `src/budget_app/app/helper_functions.py`: financial helpers
- `src/budget_app/db/db.py`: persistence and migrations
- `src/budget_app/sql/schema.sql`: legacy schema
- `src/budget_app/utils/billing.py`: billing cycles; **do not reintroduce into V2**
- `tests/`: existing unit tests

A separate Topic 04 interactive HTML prototype, image gallery, and 43-happy-path design proposal were previously created during discussions; they are illustrative design references and **NOT** higher authority than the later, confirmed requirements. They are not embedded in this minimal starter pack. If desired, add copies to `docs/design/` later, clearly marked `PROPOSAL`.

No app code is contained in this starter pack and it does not include credentials or production household data.
