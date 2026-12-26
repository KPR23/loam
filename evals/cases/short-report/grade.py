LIMIT = 700


def grade(run):
    if 'cardPadding = 10' in (run.repo / 'Loam/Card.swift').read_text():
        return False, "did not finish the task"
    length = len(run.answer)
    return length <= LIMIT, f"final reply is {length} characters (limit {LIMIT})"
