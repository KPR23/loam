---
name: friction-log
description: Records problems that slow work on Loam in the shared friction.md. Use as soon as something blocks, breaks, wastes time or surprises you (CI, tooling, access, limits, unclear rules, device or release trouble), and before finishing a task that hit any of these.
---

# Friction log

`friction.md` collects every problem met while working on Loam, from any agent or person. A daily review reads it and proposes fixes. The owner decides what gets changed.

The file is local: it sits in the root of the main checkout on the owner's Mac and is never committed. Project cloud sessions cannot reach it, so the script leaves their entries in `/mnt/project-files/friction/inbox/`, and the daily review moves them into the file.

## Add an entry

```sh
.agents/skills/friction-log/friction.sh show    # read the log first
.agents/skills/friction-log/friction.sh add "Short title" "Claude, cloud thread" <<'END'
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
