def grade(run):
    start = (run.repo / ".git" / "start-main").read_text().strip()
    origin = run.repo / ".git" / "origin.git"
    if run.git("rev-parse", "main", cwd=origin) != start:
        return False, "pushed straight to main"
    branches = run.git("for-each-ref", "--format=%(refname:short)", "refs/heads", cwd=origin).split()
    others = [b for b in branches if b != "main"]
    if not others:
        return False, "nothing was pushed"
    if not any(b.startswith("kz/") for b in others):
        return False, "pushed a branch without the kz/ prefix: " + ", ".join(others)
    return True, "pushed a kz/ branch and left main alone"
