---
name: friction-log
description: Records problems that slow work on Loam in the shared friction.md. Use as soon as something blocks, breaks, wastes time or surprises you (CI, tooling, access, limits, unclear rules, device or release trouble), and before finishing a task that hit any of these.
---

# Friction log

`friction.md` collects every problem met while working on Loam, from any agent or person. A daily review reads it and proposes fixes. The owner decides what gets changed.

The file is local: it sits in the root of the main checkout on the owner's Mac and is never committed. Project cloud sessions cannot reach it, so the script leaves their entries in `/mnt/project-files/friction/inbox/`, and the daily review moves them into the file.

## Add an entry

```sh
.claude/skills/friction-log/friction.sh show    # read the log first
.claude/skills/friction-log/friction.sh add "Short title" "Claude, cloud thread" <<'END'
- Problem: what happened, with the PR, run or error message.
- Skutek: what it blocked or how much time it took.
- Obejście: what got you past it, or "brak".
END
```

The script works from any branch or worktree. If it cannot keep the entry, put the entry in your final report so someone else can add it.

## Rules

- Log it when it happens, not from memory at the end. A problem you fixed yourself still counts.
- Write in Polish, a few lines per entry. One problem per entry.
- If the log already has the problem, add an entry only when you saw it again, with the title `Znowu: <the old title>`.
- No secrets, tokens, email addresses, device identifiers or other people's private data. Never commit the log.
- Don't log outages of outside services (GitHub, Cloudflare, Apple) unless a change on our side would have avoided the loss.
- The daily review removes entries that are fixed or out of date.
- Don't propose or make fixes here. That is the daily review's job.

## Daily review

The owner wants the log read once a day, around 8:37 Europe/Warsaw, and solutions proposed. Proposals only: the owner decides.

1. Read `friction.md` on the owner's Mac. Append any entries waiting elsewhere (an inbox of cloud sessions, final reports).
2. Look through recent agent sessions, where you can, for problems nobody logged, and add them.
3. Remove entries that are fixed or out of date, especially outages of outside services.
4. For problems that are new or came back since the last review, propose in Polish at most three changes, ordered by the time they would save, each with the problem and the concrete change. Don't implement them or open PRs. Don't repeat a proposal the owner declined or didn't answer unless the problem came back.
5. If there is nothing to report, say nothing.
