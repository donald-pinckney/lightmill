#!/usr/bin/env python3
"""Stops Claude from pushing to the public repository's main branch.

A PreToolUse hook for Bash (.claude/settings.json). The maintainer merges everything
that lands on the public main; the private repository's main takes direct pushes. A
text rule like "git push*main*" can't tell the two apart (sessions open both), so this
finds the repository a push actually targets, from `cd` and `git -C`, and asks git for
its remote's URL.

Blocks (exit 2, with the reason on stderr) a `git push` to the public repository that
names main, pushes everything (--all, --mirror), or pushes without a refspec from main.
If it can't tell where a push goes, it blocks it too.
"""
import json
import os
import re
import shlex
import subprocess
import sys

PUBLIC = re.compile(r"github\.com[:/]donald-pinckney/(scenic|lightmill)(\.git)?/?$")


def remote_url(repo, remote):
    try:
        return subprocess.run(["git", "-C", repo, "remote", "get-url", remote],
                              capture_output=True, text=True, timeout=10).stdout.strip()
    except Exception:
        return ""


def current_branch(repo):
    try:
        return subprocess.run(["git", "-C", repo, "symbolic-ref", "--short", "HEAD"],
                              capture_output=True, text=True, timeout=10).stdout.strip()
    except Exception:
        return ""


def names_main(refspec):
    dst = refspec.split(":")[-1].lstrip("+")
    return dst in ("main", "refs/heads/main") or (":" not in refspec and refspec.lstrip("+") in ("main", "refs/heads/main"))


def check_push(words, repo):
    """Returns a reason to block, or None. `words` start after `git`'s own options."""
    args = words[1:]                      # after "push"
    flags = [a for a in args if a.startswith("-")]
    positional = [a for a in args if not a.startswith("-")]
    remote = positional[0] if positional else "origin"
    refspecs = positional[1:]
    url = remote_url(repo, remote)
    if not url:
        return f"can't tell where `git push` from {repo} goes"
    if not PUBLIC.search(url):
        return None
    if any(f in ("--all", "--mirror") for f in flags):
        return "pushes every branch of the public repository, including main"
    if any(names_main(r) for r in refspecs):
        return "pushes to the public repository's main"
    if not refspecs and current_branch(repo) == "main":
        return "pushes the public repository's main (no refspec, on main)"
    return None


def main():
    event = json.load(sys.stdin)
    if event.get("tool_name") != "Bash":
        return 0
    command = event.get("tool_input", {}).get("command", "")
    if "push" not in command:
        return 0
    cwd = event.get("cwd") or os.getcwd()
    for part in re.split(r"&&|\|\||;|\||\n", command):
        try:
            words = shlex.split(part)
        except ValueError:
            words = part.split()
        if not words:
            continue
        if words[0] == "cd" and len(words) > 1:
            cwd = os.path.normpath(os.path.join(cwd, os.path.expanduser(words[1])))
            continue
        # The git command, possibly after `env`, `timeout N` and the like.
        if "git" not in words:
            continue
        rest = words[words.index("git") + 1:]
        repo = cwd
        while rest and rest[0].startswith("-"):
            if rest[0] == "-C" and len(rest) > 1:
                repo = os.path.normpath(os.path.join(repo, os.path.expanduser(rest[1])))
                rest = rest[2:]
            elif rest[0] in ("-c", "--git-dir", "--work-tree") and len(rest) > 1:
                rest = rest[2:]
            else:
                rest = rest[1:]
        if not rest or rest[0] != "push":
            continue
        reason = check_push(rest, repo)
        if reason:
            print(f"Blocked: this {reason}. The maintainer merges to the public main; "
                  "push a branch and open a pull request with gh-bot.", file=sys.stderr)
            return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
