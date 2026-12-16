#!/usr/bin/env python3
"""Installs the Command Workshop agent skill from AppletBuilder's bundle.

AppletBuilder carries each flavor's SKILL.md (Contents/Resources/Skill/<flavor>/SKILL.md, written by the
repository's Skill/build_skill.py). An installed skill is assembled from the bundle: the flavor's SKILL.md,
docs/ (the Markdown files at the top of Contents/Resources/Documentation) and scripts/ (the command file
verifier, Contents/Library/command_verifier). It is a copy, so it keeps working when AppletBuilder moves or
is replaced; installing again refreshes it.

Where it goes (--mode):
  claude-user     Claude Code, every project: ~/.claude/skills/<name>/ (the claude flavor)
  folder          another agent: <folder>/<name>/, the flavor's SKILL.md with docs/ and scripts/

The skill was called "omc" before 6.0. Installing removes a skill of that name beside the new one (one
whose SKILL.md says "name: omc"; a folder or link of that name that is not one is left alone).

Usage:
  install_agent_skill.py where   --mode MODE [--in FOLDER] [--flavor capable|lite]   prints the destination
  install_agent_skill.py version --mode MODE [--in FOLDER] [--flavor ...]             prints the installed
                                                                                       version, or nothing
  install_agent_skill.py earlier --mode MODE [--in FOLDER] [--flavor ...]             prints the version and
                                                                                       path (tab between) of
                                                                                       a skill under its
                                                                                       earlier name, which
                                                                                       install removes, or
                                                                                       nothing
  install_agent_skill.py bundled --mode MODE [--flavor ...] [--bundle APP]               prints the version
                                                                                       AppletBuilder carries
  install_agent_skill.py install --mode MODE [--in FOLDER] [--flavor ...] [--bundle APP]
                                                                                       installs, replacing an
                                                                                       earlier one and
                                                                                       removing one under its
                                                                                       earlier name; prints
                                                                                       the destination
  --bundle defaults to the AppletBuilder.app this script is in.

Exit status: 0 done, 1 the install failed, 2 bad arguments (a missing --in, an unknown mode or flavor).
"""

from __future__ import annotations

import argparse
import os
import re
import shutil
import sys
import tempfile
from pathlib import Path

# The skill's name: its folder in a skills folder, and the "name:" of its SKILL.md front matter
SKILL_NAME = "command-workshop"
# Its names before: a skill under one of them, beside the new one, is removed when it is installed. It
# must also hold this file, which every installed copy of it has, since another tool may use the name.
EARLIER_NAMES = ("omc",)
EARLIER_MARKER = Path("docs") / "omc_command_reference.md"
OTHER_AGENT_FLAVORS = ("capable", "lite")
MODES = ("claude-user", "folder")
# Top-level keys only: a nested "name:" (under metadata:, say) is not the skill's
FRONT_MATTER_PATTERN = re.compile(r'^(name|version):\s*"?([^"\s]+)"?\s*$')


class UsageError(Exception):
    pass


def default_bundle() -> Path:
    # <App>.app/Contents/Resources/Scripts/install_agent_skill.py
    return Path(__file__).resolve().parents[3]


def flavor_for(mode: str, flavor: str | None) -> str:
    if mode == "claude-user":
        return "claude"
    if flavor not in OTHER_AGENT_FLAVORS:
        raise UsageError(f"--flavor must be one of {', '.join(OTHER_AGENT_FLAVORS)} for --mode {mode}")
    return flavor


def destination(mode: str, folder: str | None, flavor: str | None) -> Path:
    if mode not in MODES:
        raise UsageError(f"unknown --mode {mode}: one of {', '.join(MODES)}")
    flavor_for(mode, flavor)
    if mode == "claude-user":
        return Path.home() / ".claude" / "skills" / SKILL_NAME
    if not folder:
        raise UsageError(f"--mode {mode} needs --in <folder>")
    base = Path(folder).expanduser()
    if not base.is_absolute():
        raise UsageError(f"--in must be an absolute path: {folder}")
    return base / SKILL_NAME


def front_matter(folder: Path) -> dict[str, str] | None:
    """The name and version in the front matter of the folder's SKILL.md (either may be missing), or None
    when there is no SKILL.md to read there."""
    file = folder / "SKILL.md"
    if not file.is_file():
        return None
    found: dict[str, str] = {}
    try:
        with file.open(encoding="utf-8", errors="replace") as handle:
            if handle.readline().strip() != "---":
                return found
            for line in handle:
                if line.strip() == "---":
                    break
                match = FRONT_MATTER_PATTERN.match(line.rstrip())
                if match:
                    found.setdefault(match.group(1), match.group(2))
    except OSError:
        return None
    return found


def installed_version(folder: Path) -> str:
    """The version of the skill installed in the folder, "?" for one with none, or "" when nothing is
    installed there."""
    found = front_matter(folder)
    if found is None:
        return ""
    return found.get("version", "?")


def earlier_skill(target: Path) -> Path | None:
    """A skill under an earlier name beside the target: a folder, or a link to one, whose SKILL.md has
    that name and which holds EARLIER_MARKER. A folder or link of that name that is not one (a user's own
    "OMC" folder on a case-insensitive volume, another tool's skill) is not."""
    for name in EARLIER_NAMES:
        candidate = target.parent / name
        if candidate.is_symlink() or candidate.is_dir():
            found = front_matter(candidate)
            if found is not None and found.get("name") == name and (candidate / EARLIER_MARKER).is_file():
                return candidate
    return None


def remove_path(path: Path) -> None:
    """Removes a file, a symbolic link (never what it points to) or a folder."""
    if path.is_symlink() or path.is_file():
        path.unlink()
    elif path.is_dir():
        shutil.rmtree(path)


def assemble_folder(bundle: Path, flavor: str, folder: Path) -> None:
    """Writes the flavor's skill into the empty folder: SKILL.md, docs/ and scripts/."""
    source = bundle / "Contents" / "Resources" / "Skill" / flavor / "SKILL.md"
    documentation = bundle / "Contents" / "Resources" / "Documentation"
    verifier = bundle / "Contents" / "Library" / "command_verifier"
    for needed in (source, documentation, verifier):
        if not needed.exists():
            raise OSError(f"AppletBuilder has no {needed}")
    shutil.copyfile(source, folder / "SKILL.md")
    docs = folder / "docs"
    docs.mkdir()
    for item in sorted(documentation.iterdir()):
        if item.is_file() and item.suffix == ".md":
            shutil.copyfile(item, docs / item.name)
    shutil.copytree(verifier, folder / "scripts",
                    ignore=shutil.ignore_patterns("__pycache__", "*.pyc", ".DS_Store"))


def remove_reporting(path: Path, what: str) -> None:
    """Removes the path once the new skill is in place: one that will not go is reported, not a failure"""
    try:
        remove_path(path)
    except OSError as error:
        print(f"install_agent_skill.py: {what} is left at {path}: {error}", file=sys.stderr)


def install(bundle: Path, mode: str, folder: str | None, flavor_option: str | None) -> Path:
    flavor = flavor_for(mode, flavor_option)
    target = destination(mode, folder, flavor_option)
    source = bundle / "Contents" / "Resources" / "Skill" / flavor / "SKILL.md"
    if not source.is_file():
        raise OSError(f"AppletBuilder has no {flavor} skill ({source})")
    # Only an earlier skill is replaced: a folder or file of the user's that happens to have the skill's
    # name (on a case-insensitive volume a "Command-Workshop" folder is "command-workshop") is left
    # alone. A symbolic link is replaced, never followed, so it loses nothing.
    if not target.is_symlink() and target.exists() and not (target / "SKILL.md").is_file():
        raise OSError(f"{target} is there and is not an installed skill: move it away first")
    earlier = earlier_skill(target)
    parent = target.parent
    parent.mkdir(parents=True, exist_ok=True)
    # Made beside the destination, then put in its place: an install that fails partway leaves the
    # earlier skill as it was
    staged = Path(tempfile.mkdtemp(prefix=f".{target.name}.installing.", dir=parent))
    old = None
    try:
        os.chmod(staged, 0o755)
        assemble_folder(bundle, flavor, staged)
        if target.exists() or target.is_symlink():
            old = Path(tempfile.mkdtemp(prefix=f".{target.name}.replaced.", dir=parent))
            os.rmdir(old)
            os.rename(target, old)
        os.rename(staged, target)
    except BaseException:
        if old is not None and not (target.exists() or target.is_symlink()):
            os.rename(old, target)
            old = None
        if staged.exists():
            shutil.rmtree(staged, ignore_errors=True)
        raise
    if old is not None:
        remove_reporting(old, "the earlier skill")
    if earlier is not None:
        remove_reporting(earlier, "the skill under its earlier name")
    return target


def main(arguments: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Install the Command Workshop agent skill from AppletBuilder")
    parser.add_argument("action", choices=("where", "version", "earlier", "bundled", "install"))
    parser.add_argument("--mode", required=True)
    parser.add_argument("--in", dest="folder")
    parser.add_argument("--flavor")
    parser.add_argument("--bundle")
    options = parser.parse_args(arguments)
    try:
        if options.action == "where":
            print(destination(options.mode, options.folder, options.flavor))
            return 0
        if options.action == "version":
            print(installed_version(destination(options.mode, options.folder, options.flavor)))
            return 0
        if options.action == "earlier":
            earlier = earlier_skill(destination(options.mode, options.folder, options.flavor))
            if earlier is not None:
                print(f"{installed_version(earlier)}\t{earlier}")
            return 0
        bundle = Path(options.bundle) if options.bundle else default_bundle()
        if options.action == "bundled":
            flavor = flavor_for(options.mode, options.flavor)
            print(installed_version(bundle / "Contents" / "Resources" / "Skill" / flavor))
            return 0
        print(install(bundle, options.mode, options.folder, options.flavor))
        return 0
    except UsageError as error:
        print(f"install_agent_skill.py: {error}", file=sys.stderr)
        return 2
    except OSError as error:
        print(f"install_agent_skill.py: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
