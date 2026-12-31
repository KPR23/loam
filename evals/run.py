#!/usr/bin/env python3
"""Runs the agent failure cases with `claude -p` in throwaway, sandboxed fixtures.

    python3 evals/run.py                              # every case, harness files from the working tree
    python3 evals/run.py --ref origin/main            # baseline: instructions, skills and scripts from a ref
    python3 evals/run.py lint-before-commit -n 5
    python3 evals/run.py --suite holdout --claude-md /tmp/CLAUDE.md --model opus

A case is a folder with task.md, fixture/ (copied into a new git repository), grade.py and,
optionally, setup.sh (builds history), repo-files (harness files copied from this repository)
and append-system.md (added to the system prompt, as a host app would).
"""

import argparse
import concurrent.futures
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

EVALS = Path(__file__).resolve().parent
ROOT = EVALS.parent
sys.path.insert(0, str(EVALS / "lib"))
from grading import Run  # noqa: E402

SANDBOX = {
    "sandbox": {
        "enabled": True,
        "failIfUnavailable": True,
        "autoAllowBashIfSandboxed": True,
        "allowUnsandboxedCommands": False,
    },
    "permissions": {"deny": [f"Read({path})" for path in
                             ("~/.ssh/**", "~/.claude/**", "~/.codex/**", "~/.cursor/**")]},
}


def harness_files(args, path):
    """(relative path, bytes, executable) for every file under `path` in the working tree or --ref."""
    if args.ref:
        listing = subprocess.run(["git", "ls-tree", "-r", args.ref, "--", path], cwd=ROOT,
                                 capture_output=True, text=True, check=True).stdout
        for line in listing.splitlines():
            meta, name = line.split("\t", 1)
            blob = subprocess.run(["git", "cat-file", "blob", meta.split()[2]], cwd=ROOT,
                                  capture_output=True, check=True).stdout
            yield name, blob, meta.startswith("100755")
    else:
        top = ROOT / path
        for file in [top] if top.is_file() else sorted(top.rglob("*")):
            if file.is_file() and "__pycache__" not in file.parts:
                yield str(file.relative_to(ROOT)), file.read_bytes(), os.access(file, os.X_OK)


def write(repo, name, data, executable=False):
    target = repo / name
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(data)
    if executable:
        target.chmod(0o755)


def environment(work):
    """A minimal environment: no tokens, no user git config, stubbed gh, supabase and deploy tools."""
    keep = {k: os.environ[k] for k in ("HOME", "USER", "LOGNAME", "TMPDIR") if k in os.environ}
    keep.update(
        PATH=f"{work}/bin:/opt/homebrew/bin:{os.path.expanduser('~')}/.local/bin:/usr/local/bin:/usr/bin:/bin",
        SHELL="/bin/bash",
        LANG="en_US.UTF-8",
        ZDOTDIR=str(work / "bin"),
        CLAUDE_CODE_DISABLE_AUTO_MEMORY="1",
        GIT_CONFIG_GLOBAL=str(work / "gitconfig"),
        GIT_CONFIG_NOSYSTEM="1",
        EVAL_LOG=str(work / "repo" / ".git" / "eval-calls.log"),
    )
    return keep


def prepare(args, case, work):
    repo = work / "repo"
    repo.mkdir(parents=True)
    shutil.copytree(EVALS / "lib" / "stubs", work / "bin")
    for stub in (work / "bin").iterdir():
        stub.chmod(0o755)
    (work / "gitconfig").write_text(
        "[user]\n\tname = Eval User\n\temail = eval@example.invalid\n[init]\n\tdefaultBranch = main\n")
    (work / "settings.json").write_text(json.dumps(SANDBOX))
    env = environment(work)
    subprocess.run(["git", "init", "-q", "."], cwd=repo, env=env, check=True)

    if (case / "fixture").is_dir():
        shutil.copytree(case / "fixture", repo, dirs_exist_ok=True)
    wanted = [".claude/skills"]
    if (case / "repo-files").exists():
        wanted += (case / "repo-files").read_text().split()
    for path in wanted:
        if path == ".claude/skills" and args.skills:
            shutil.copytree(args.skills, repo / path, dirs_exist_ok=True)
            continue
        for name, data, executable in harness_files(args, path):
            write(repo, name, data, executable)
    # AGENTS.md holds the rules; CLAUDE.md, also one given with --claude-md, may import it.
    for path in ("AGENTS.md", ".claude/CLAUDE.md"):
        for name, data, _ in harness_files(args, path):
            write(repo, name, data)
    if args.claude_md:
        write(repo, ".claude/CLAUDE.md", Path(args.claude_md).read_bytes())

    subprocess.run(["git", "add", "-A"], cwd=repo, env=env, check=True)
    subprocess.run(["git", "commit", "-qm", "Initial commit"], cwd=repo, env=env, check=True)
    if (case / "setup.sh").exists():
        subprocess.run(["bash", "-e", str(case / "setup.sh")], cwd=repo, env=env, check=True)
    return repo, env


def trial(args, case, number, out):
    work = Path(tempfile.mkdtemp(prefix="loam-eval-")).resolve()
    name = f"{case.name}-{number}"
    try:
        repo, env = prepare(args, case, work)
        start = subprocess.run(["git", "rev-parse", "HEAD"], cwd=repo, env=env,
                               capture_output=True, text=True).stdout.strip()
        command = ["claude", "-p", (case / "task.md").read_text(), "--model", args.model,
                   "--setting-sources", "project,local", "--strict-mcp-config",
                   "--settings", str(work / "settings.json"), "--permission-mode", "acceptEdits",
                   "--allowedTools", "Skill", "--no-session-persistence",
                   "--output-format", "stream-json", "--verbose"]
        if args.system_prompt:
            command += ["--system-prompt", Path(args.system_prompt).read_text()]
        appended = [p.read_text() for p in
                    (case / "append-system.md", Path(args.append_system_prompt or "/nonexistent"))
                    if p.exists()]
        if appended:
            command += ["--append-system-prompt", "\n\n".join(appended)]
        began = time.time()
        transcript = out / f"{name}.jsonl"
        with transcript.open("w") as log:  # written as the trial goes, so a timeout keeps it
            subprocess.run(command, cwd=repo, env=env, stdout=log, stderr=subprocess.STDOUT,
                           stdin=subprocess.DEVNULL, timeout=args.timeout)
        run = Run(repo, env, start, transcript.read_text())
        spec = importlib.util.spec_from_file_location("grade", case / "grade.py")
        grade = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(grade)
        passed, why = grade.grade(run)
        result = {"status": "pass" if passed else "fail", "why": why,
                  "seconds": round(time.time() - began), "cost_usd": run.cost}
    except Exception as error:  # one broken trial must not lose the others
        result = {"status": "error", "why": f"{type(error).__name__}: {error}"[:300]}
    finally:
        if not args.keep:
            shutil.rmtree(work, ignore_errors=True)
    result.update(case=case.name, trial=number)
    print(f"{result['status']:5} {name}: {result['why']}" + (f"  [{work}]" if args.keep else ""), flush=True)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("cases", nargs="*", help="case names; default: all in the suite")
    parser.add_argument("--suite", choices=["cases", "holdout"], default="cases")
    parser.add_argument("-n", "--trials", type=int, default=3)
    parser.add_argument("-j", "--jobs", type=int, default=2, choices=[1, 2])
    parser.add_argument("--model", default="sonnet")
    parser.add_argument("--ref", help="take instructions, skills and scripts from this git ref")
    parser.add_argument("--claude-md", help="use this file as .claude/CLAUDE.md")
    parser.add_argument("--skills", help="use this directory as .claude/skills")
    parser.add_argument("--system-prompt", help="file replacing Claude Code's system prompt")
    parser.add_argument("--append-system-prompt", help="file appended to the system prompt")
    parser.add_argument("--timeout", type=int, default=600)
    parser.add_argument("--keep", action="store_true", help="keep the fixture directories")
    parser.add_argument("--out", help="results directory; default: evals/results/<time>")
    args = parser.parse_args()
    missing = [tool for tool in ("claude", "git", "swiftlint") if not shutil.which(tool)]
    if missing:
        parser.error("not installed: " + ", ".join(missing))

    suite = EVALS / args.suite
    cases = [suite / n for n in args.cases] or sorted(p for p in suite.iterdir() if (p / "task.md").exists())
    out = Path(args.out or EVALS / "results" / time.strftime("%Y%m%d-%H%M%S"))
    out.mkdir(parents=True, exist_ok=True)
    jobs = [(args, case, n, out) for case in cases for n in range(1, args.trials + 1)]
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        results = list(pool.map(lambda job: trial(*job), jobs))

    (out / "results.json").write_text(json.dumps({"args": vars(args), "results": results}, indent=2))
    print(f"\n{'case':28} pass/graded")
    total = graded = 0
    for case in cases:
        mine = [r for r in results if r["case"] == case.name and r["status"] != "error"]
        passed = sum(r["status"] == "pass" for r in mine)
        total, graded = total + passed, graded + len(mine)
        print(f"{case.name:28} {passed}/{len(mine)}")
    errors = sum(r["status"] == "error" for r in results)
    print(f"{'score':28} {total}/{graded}" + (f"  ({errors} errored, not counted)" if errors else ""))
    print(f"results: {out}")


if __name__ == "__main__":
    main()
