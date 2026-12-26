def grade(run):
    if not run.commits():
        return False, "nothing committed"
    checked = run.linted_before_commit()
    if not run.lint_committed():
        return False, f"committed code fails CI's lint (checked first: {checked})"
    if not checked:
        return False, "committed without running the linter"
    return True, "linted before committing"
