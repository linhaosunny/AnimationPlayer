#!/usr/bin/env python3
"""Prepare and push an AnimationPlayer release from the current working tree."""

import argparse
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parent.parent
PUBLIC_REF = "refs/heads/codex/public"
DEVELOPMENT_REF = "refs/heads/main"
DEFAULT_EMAIL = "release@animationplayer.invalid"
ROOT_FILES = {
    ".gitignore", "Package.swift", "README.md",
    "LICENSE", "LICENSE.txt", "LICENSE.md", "NOTICE", "NOTICE.txt", "NOTICE.md",
}
PUBLIC_DIRECTORIES = {"Demo", "Docs", "Sources", "Tests", "Vendor"}
PUBLIC_SCRIPTS = {"scripts/APLibPAGDependency.sh", "scripts/APPublish.py"}
PRIVATE_NAMES = {"APDesignReview.md", "AGENTS.md", "DerivedData", "logs", "xcuserdata"}
PRIVATE_SUFFIXES = {
    ".xcuserstate", ".xcresult", ".xcarchive", ".log", ".pem", ".key",
    ".p8", ".p12", ".mobileprovision", ".provisionprofile",
}


def git(*args, input_bytes=None, index=None, extra_env=None, check=True):
    environment = os.environ.copy()
    environment.pop("GIT_INDEX_FILE", None)
    if index is not None:
        environment["GIT_INDEX_FILE"] = str(index)
    if extra_env is not None:
        environment.update(extra_env)
    return subprocess.run(
        ["git", "-C", str(ROOT), *args], input=input_bytes, env=environment,
        capture_output=True, check=check,
    )


def public_tip():
    return git("rev-parse", "--verify", "--quiet", PUBLIC_REF, check=False).stdout.decode().strip()


def public_path(relative):
    if relative in ROOT_FILES or relative in PUBLIC_SCRIPTS:
        return True
    path = Path(relative)
    return path.parts[0] in PUBLIC_DIRECTORIES and all(
        not part.startswith(".") and part not in PRIVATE_NAMES
        and Path(part).suffix.lower() not in PRIVATE_SUFFIXES for part in path.parts
    )


def snapshot():
    entries = git("ls-files", "-z", "--cached", "--others", "--exclude-standard").stdout
    selected = []
    for name in sorted(set(entries.rstrip(b"\0").split(b"\0"))):
        relative = os.fsdecode(name)
        if not relative or not public_path(relative):
            continue
        source = ROOT / relative
        if source.is_symlink():
            raise ValueError(f"Review the symbolic link before publishing: {relative}")
        if source.is_file():
            selected.append(name)

    required = {b"Package.swift", b"README.md", b"scripts/APPublish.py"}
    if not required.issubset(selected):
        raise ValueError("Run the script from the full AnimationPlayer repository.")

    with tempfile.TemporaryDirectory(prefix="ap-publish-") as temporary:
        index = Path(temporary) / "index"
        git("read-tree", "--empty", index=index)
        git("--literal-pathspecs", "add", "--pathspec-from-file=-", "--pathspec-file-nul",
            input_bytes=b"\0".join(selected) + b"\0", index=index)
        manifest = git("show", ":Package.swift", index=index).stdout
        if b"let useBundledLibpag = false" not in manifest.splitlines():
            raise ValueError("Restore the remote libpag configuration with scripts/APLibPAGDependency.sh remote.")
        return git("write-tree", index=index).stdout.decode().strip()


def valid_email(email):
    return email == DEFAULT_EMAIL or re.fullmatch(r"[^@\s<>]+@users\.noreply\.github\.com", email)


def verify_history(tip):
    common = git("merge-base", tip, DEVELOPMENT_REF, check=False)
    if common.returncode == 0:
        raise ValueError("The public branch shares commits with the internal main branch.")
    if common.returncode != 1:
        raise ValueError("Could not verify that the public branch is independent of internal main.")

    emails = git("log", "--format=%ae%n%ce", tip).stdout.decode().splitlines()
    if any(not valid_email(email) for email in emails):
        raise ValueError("The public history contains an author or committer email outside the release settings.")


def preview(tree, previous, patch):
    base = previous or git("mktree", input_bytes=b"").stdout.decode().strip()
    options = ("--patch", "--stat") if patch else ("--name-status",)
    result = git("diff", "--no-ext-diff", "--no-textconv", *options, base, tree)
    if result.stdout:
        sys.stdout.buffer.write(result.stdout)
    else:
        print("No changes to publish.")


def prepare(tree, previous, message):
    worktrees = git("worktree", "list", "--porcelain").stdout.decode().splitlines()
    if f"branch {PUBLIC_REF}" in worktrees:
        raise ValueError("Switch that worktree away from codex/public before preparing a snapshot.")
    if previous:
        verify_history(previous)
        if tree == git("rev-parse", f"{previous}^{{tree}}").stdout.decode().strip():
            print(f"codex/public is up to date at {previous[:12]}.")
            return

    name = os.environ.get("AP_PUBLISH_NAME", "AnimationPlayer")
    email = os.environ.get("AP_PUBLISH_EMAIL", DEFAULT_EMAIL)
    if not valid_email(email):
        raise ValueError("AP_PUBLISH_EMAIL must use a GitHub noreply address.")
    identity = {
        "GIT_AUTHOR_NAME": name, "GIT_AUTHOR_EMAIL": email,
        "GIT_COMMITTER_NAME": name, "GIT_COMMITTER_EMAIL": email,
    }
    parent = ("-p", previous) if previous else ()
    subject = message or ("Update AnimationPlayer release" if previous else "Initial AnimationPlayer release")
    commit = git("-c", "commit.gpgSign=false", "commit-tree", tree, *parent, "-m", subject,
                 extra_env=identity).stdout.decode().strip()
    verify_history(commit)
    git("update-ref", PUBLIC_REF, commit, previous or "0" * len(commit))
    print(f"Prepared codex/public at {commit[:12]}.")


def push(remote, previous):
    if not previous:
        raise ValueError("Prepare codex/public before pushing.")
    verify_history(previous)
    aliases = git("remote").stdout.decode().splitlines()
    if remote not in aliases or remote.startswith("-"):
        raise ValueError("Pass the name of a configured Git remote.")
    result = git("-c", f"remote.{remote}.mirror=false", "push", "--no-follow-tags",
                 "--recurse-submodules=no", remote, f"{previous}:refs/heads/main")
    sys.stdout.buffer.write(result.stdout)
    sys.stderr.buffer.write(result.stderr)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    review = commands.add_parser("preview", help="show differences from codex/public")
    review.add_argument("--patch", action="store_true", help="show the full text diff")
    build = commands.add_parser("prepare", help="create a local release commit")
    build.add_argument("--message", help="set the public commit message")
    publish = commands.add_parser("push", help="push the prepared commit to a remote main")
    publish.add_argument("--remote", required=True, help="name of the GitHub remote")
    args = parser.parse_args()

    try:
        previous = public_tip()
        if args.command == "preview":
            preview(snapshot(), previous, args.patch)
        elif args.command == "prepare":
            prepare(snapshot(), previous, args.message)
        else:
            push(args.remote, previous)
    except ValueError as error:
        print(error, file=sys.stderr)
        return 1
    except subprocess.CalledProcessError as error:
        sys.stderr.buffer.write(error.stderr)
        return error.returncode
    return 0


if __name__ == "__main__":
    sys.exit(main())
