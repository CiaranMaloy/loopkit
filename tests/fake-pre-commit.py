#!/usr/bin/env python3
"""Minimal stand-in for `pre-commit run --all-files`, used by loopkit tests only when the
real pre-commit is not installed. It supports exactly what pre-commit-config.yaml.template
uses (repo: local, language: system, entry, types / types_or, pass_filenames, always_run)
and refuses anything else, so a template change that needs real pre-commit fails loudly.
"""

import os
import shlex
import subprocess
import sys

import yaml


def tags(path: str) -> set[str]:
    base = os.path.basename(path)
    found = set()
    if path.endswith(".py"):
        found.add("python")
    if path.endswith(".pyi"):
        found.add("pyi")
    if path.endswith((".sh", ".bash")):
        found.add("shell")
    elif os.path.isfile(path):
        with open(path, "rb") as fh:
            first = fh.readline()
        if first.startswith(b"#!") and (
            b"sh" in first.split(b"/")[-1] or b"bash" in first
        ):
            found.add("shell")
    if (
        base == "Dockerfile"
        or base.startswith("Dockerfile.")
        or base.endswith(".dockerfile")
    ):
        found.add("dockerfile")
    return found


def main() -> int:
    args = sys.argv[1:]
    if args[:1] == ["--version"]:
        print("pre-commit 0.0.0 (loopkit test stand-in)")
        return 0
    if args[:1] != ["run"] or "--all-files" not in args:
        print("fake pre-commit: only 'run --all-files' is supported", file=sys.stderr)
        return 2
    if not os.path.exists(".pre-commit-config.yaml"):
        if os.environ.get("PRE_COMMIT_ALLOW_NO_CONFIG"):
            return 0
        print("No .pre-commit-config.yaml file was found")
        return 1
    with open(".pre-commit-config.yaml") as fh:
        conf = yaml.safe_load(fh)
    listed = subprocess.run(
        ["git", "ls-files", "-z"], capture_output=True, text=True, check=True
    )
    files = [f for f in listed.stdout.split("\0") if f and os.path.isfile(f)]
    failed = False
    for repo in conf["repos"]:
        if repo.get("repo") != "local":
            print(
                f"fake pre-commit: unsupported repo {repo.get('repo')}", file=sys.stderr
            )
            return 2
        for hook in repo["hooks"]:
            if hook.get("language") != "system":
                print(
                    f"fake pre-commit: unsupported language in {hook['id']}",
                    file=sys.stderr,
                )
                return 2
            want_all = set(hook.get("types", []))
            want_any = set(hook.get("types_or", []))
            chosen = [
                f
                for f in files
                if want_all <= tags(f) and (not want_any or want_any & tags(f))
            ]
            name = hook.get("name", hook["id"])
            if not chosen and not hook.get("always_run"):
                print(f"{name}: (no files to check) Skipped")
                continue
            cmd = shlex.split(hook["entry"])
            if hook.get("pass_filenames", True):
                cmd += chosen
            result = subprocess.run(cmd, check=False)
            print(f"{name}: {'Passed' if result.returncode == 0 else 'Failed'}")
            failed = failed or result.returncode != 0
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
