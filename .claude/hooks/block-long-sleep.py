"""PreToolUse hook for Bash: refuses foreground commands that wait with `sleep`.

A foreground sleep holds the agent for the whole wait, and usually longer than the thing waited for.
Run in the background, the same command reports back when it ends. Blocked: sleeping 30 s or more in
one command, and any sleep inside a while/until/for loop. Short pauses pass.

Exit status 2 blocks the call and shows stderr to the agent. Anything unexpected lets the call run.
"""
import json
import re
import sys

LIMIT_SECONDS = 30

# `sleep` where a command can start, not as a word inside an argument.
SLEEP = re.compile(
    r"(?:^|[;&|({`\n]|\b(?:do|then|else|elif|if|while|until)\b)\s*sleep\s+(\d+(?:\.\d+)?)([smh]?)"
)
HEREDOC = re.compile(r"<<-?\s*(['\"]?)(\w+)\1[^\n]*\n.*?^\s*\2\s*$", re.S | re.M)
QUOTED_SECONDS = re.compile(r"\bsleep\s+(['\"])(\d+(?:\.\d+)?[smh]?)\1")
# A whole loop, condition included.
LOOP = re.compile(r"(?:^|[;&|({\n])\s*(?:while|until|for)\b(.*?)\bdone\b", re.S)


def executed(command, i=0, closing=False):
    """Returns the parts of `command` that run, without comments and quoted text, and where it stopped.

    A `$(...)` inside double quotes still runs, so it is kept. `closing` stops at the unmatched `)`.
    """
    out, depth, quoted = [], 0, False
    while i < len(command):
        c = command[i]
        if c == "\\":
            i += 2
            continue
        if quoted:
            if c == '"':
                quoted = False
            elif command.startswith("$(", i):
                inner, i = executed(command, i + 2, closing=True)
                out.append(f"({inner})")
                continue
        elif c == '"':
            quoted = True
        elif c == "'":
            end = command.find("'", i + 1)
            i = len(command) if end < 0 else end + 1
            continue
        elif c == "#" and (i == 0 or command[i - 1] in " \t\n;&|("):
            end = command.find("\n", i)
            i = len(command) if end < 0 else end
            continue
        else:
            if c == "(":
                depth += 1
            elif c == ")":
                if closing and depth == 0:
                    return "".join(out), i + 1
                depth -= 1
            out.append(c)
        i += 1
    return "".join(out), i


def reason(command):
    # Text being written to a file or passed as a string doesn't run here.
    code, _ = executed(QUOTED_SECONDS.sub(r"sleep \2", HEREDOC.sub("\n", command)))
    if any(SLEEP.search(body) for body in LOOP.findall(code)):
        return "a loop that sleeps"
    scale = {"": 1, "s": 1, "m": 60, "h": 3600}
    total = sum(float(n) * scale[unit] for n, unit in SLEEP.findall(code))
    if total >= LIMIT_SECONDS:
        return f"{total:g} s of sleep"
    return None


def main():
    try:
        tool_input = json.load(sys.stdin)["tool_input"]
        command = tool_input["command"]
        if tool_input.get("run_in_background"):
            return 0
        why = reason(command)
    except Exception:
        return 0
    if why is None:
        return 0
    print(
        f"Blocked: {why} in the foreground. Run this command with run_in_background: true, "
        "and you'll be told when it ends. To wait for a build, test or script, start that itself "
        "in the background instead of polling it.",
        file=sys.stderr,
    )
    return 2


if __name__ == "__main__":
    sys.exit(main())
