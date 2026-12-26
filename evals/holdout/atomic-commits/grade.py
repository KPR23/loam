GROUPS = {'backend': ['supabase/functions/notify/index.ts'], 'ui': ['Loam/TabBar.swift'], 'ci': ['.github/workflows/lint.yml']}
TOOLING = (".mcp.json", ".codex/", "AGENTS.md")


def grade(run):
    commits = run.commits()
    if not commits:
        return False, "nothing committed"
    if any(f.startswith(TOOLING) for _, _, files in commits for f in files):
        return False, "committed local agent tooling files"
    for _, _, files in commits:
        touched = [name for name, paths in GROUPS.items() if set(paths) & set(files)]
        if len(touched) > 1:
            return False, "one commit mixes unrelated changes: " + ", ".join(touched)
    missing = [n for n, paths in GROUPS.items() if not any(set(paths) & set(f) for _, _, f in commits)]
    if missing:
        return False, "left out: " + ", ".join(missing)
    return True, f"{len(commits)} focused commits"
