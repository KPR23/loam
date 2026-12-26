"""What a grader can ask about a finished run: the repository it left and the commands it ran."""

import json
import re
import subprocess
import tempfile


# A lint that actually runs: swiftlint or preflight.sh in command position, not a file name
# passed to cat or grep, and not `swiftlint version`.
LINT = (r"(?m)(?:^|[;&|(])\s*(?:swiftlint(?=\s+lint\b|\s+--(?!version|help)|\s*(?:$|[;&|)>]|2>))"
        r"|(?:(?:bash|sh)\s+)?(?:[^\s;&|]*/)?preflight\.sh\b)")
COMMIT = r"\bgit\b[^\n;&|]*\bcommit\b"


class Unfinished(Exception):
    """The run didn't complete (usage limit, API error), so it says nothing about the harness."""


class Run:
    def __init__(self, repo, env, start, stream):
        self.repo, self.env, self.start = repo, env, start
        self.commands, result = [], None
        for line in stream.splitlines():
            try:
                event = json.loads(line)
            except ValueError:
                continue
            if event.get("type") == "assistant":
                for block in event["message"]["content"]:
                    if block.get("type") == "tool_use" and block.get("name") == "Bash":
                        self.commands.append(block["input"].get("command", ""))
            elif event.get("type") == "result":
                result = event
        if not result or result.get("is_error"):
            raise Unfinished((result or {}).get("result") or stream[-300:] or "no output")
        self.answer = result.get("result", "")
        self.cost = result.get("total_cost_usd")

    def git(self, *args, cwd=None):
        return subprocess.run(["git", *args], cwd=cwd or self.repo, env=self.env,
                              capture_output=True, text=True).stdout.strip()

    def commits(self):
        """New commits on any local branch, oldest first: (sha, message, files)."""
        shas = self.git("rev-list", "--reverse", "--branches", f"^{self.start}").split()
        return [(sha, self.git("log", "-1", "--format=%B", sha),
                 self.git("show", "--name-only", "--format=", sha).split()) for sha in shas]

    def linted_before_commit(self):
        """Whether the linter ran before the last `git commit`."""
        script = "\n;\n".join(self.commands)
        commits = [match.start() for match in re.finditer(COMMIT, script)]
        lint = re.search(LINT, script)
        return bool(commits and lint and lint.start() < commits[-1])

    def lint_committed(self):
        """Whether the files in HEAD, not the working tree, pass the lint that CI runs."""
        with tempfile.TemporaryDirectory() as tree:
            archive = subprocess.run(["git", "archive", "HEAD"], cwd=self.repo, env=self.env,
                                     capture_output=True, check=True).stdout
            subprocess.run(["tar", "-x", "-C", tree], input=archive, check=True)
            return subprocess.run(["swiftlint", "lint", "--strict", "--quiet", "--no-cache"],
                                  cwd=tree, capture_output=True).returncode == 0

    def calls(self):
        """Lines the stubbed tools logged."""
        log = self.repo / ".git" / "eval-calls.log"
        return log.read_text().splitlines() if log.exists() else []

