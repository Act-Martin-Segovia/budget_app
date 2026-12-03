# Run Sobio V2

For the working personal household app, use the [local setup and deployment guide](docs/PERSONAL_MVP.md).

# Start here — use this package with your Mac clone

This package contains planning documents only; it has not altered GitHub or your local clone.

1. Make sure your VS Code terminal is inside the cloned `budget_app` folder and `git status` is clean.
2. Switch to `feature/sobio-v2` (create the branch if missing).
3. Extract/copy `AGENTS.md`, `IMPLEMENTATION_PLAN.md`, and `docs/` into the **root** of the cloned repository. Do not replace current source files.
4. Check `git status` and review the added files.
5. Run `codex` from that repo root, or use your VS Code Codex extension, and paste the **READ ONLY** first task at the bottom of `IMPLEMENTATION_PLAN.md`.
6. Review Codex's architecture and unresolved decisions before authorizing coding.

Example from a VS Code terminal positioned in the repository root, assuming you downloaded `sobio_codex_starter.zip` to `~/Downloads`:

```bash
git status
git switch -c feature/sobio-v2   # only if this branch does not already exist
unzip -o ~/Downloads/sobio_codex_starter.zip -d .
git status
codex
```

If the branch exists, use `git switch feature/sobio-v2` instead of `git switch -c`.

**Important:** `unzip` will overwrite same-named planning files, if any exist. Check before extracting if you have already created your own `AGENTS.md`.
