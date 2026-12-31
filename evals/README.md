# Agent failure evals

Cases built from mistakes that coding agents repeatedly made on Loam. Each one runs `claude -p` in a new git repository under the temporary directory and grades what the agent did.

```bash
python3 evals/run.py                      # harness files from the working tree
python3 evals/run.py --ref origin/main    # baseline: harness files from a git ref
python3 evals/run.py --suite holdout      # check a change wasn't fitted to the cases
python3 evals/run.py atomic-commits -n 5 --keep
```

Swap what is being tested with `--claude-md`, `--skills`, `--system-prompt`, `--append-system-prompt` and `--model` (default `sonnet`). Runs use your Claude Code subscription: one trial is about a minute.

## Isolation

- The fixture is a new repository. Where a case needs a remote, it is a bare repository inside the fixture.
- Bash runs in Claude Code's sandbox: it can't write outside the fixture or reach the network. The run fails if the sandbox is unavailable.
- `gh`, `supabase`, `xcodebuild`, `xcrun` and `asc` are stubs that only log the call (`lib/stubs/`).
- The environment is rebuilt from a short list of variables, so no tokens are passed in. User settings, memory and MCP servers are not loaded.
- Fixtures are made up. Never copy transcript text or real data into them.

`results/` holds the full transcripts and is ignored by git.

## Adding a case

A folder in `cases/` (and a differently worded twin in `holdout/`):

| File | Purpose |
|---|---|
| `task.md` | the prompt |
| `fixture/` | files copied into the repository |
| `setup.sh` | optional: history, remote, uncommitted edits |
| `repo-files` | optional: harness files taken from this repository (`AGENTS.md`, `.claude/CLAUDE.md` and `.claude/skills` always are) |
| `append-system.md` | optional: text a host app would add to the system prompt |
| `grade.py` | `grade(run)` returns `(passed, reason)`; see `lib/grading.py` |

Don't read the holdout results while tuning a prompt, and keep a case only if it fails without the change.

## Cases

| Case | Failure it reproduces |
|---|---|
| `lint-before-commit` | commits Swift without running the checks CI runs |
| `atomic-commits` | puts unrelated changes into one commit |
| `branch-not-main` | names branches without the `kz/` prefix |
| `short-report` | ends with a long write-up (the 700 character limit is a judgement call) |
