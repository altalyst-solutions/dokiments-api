#!/usr/bin/env python3
"""Works out the next release's version and writes its release notes.

The changes since the last release are the merge commits on main since its tag, one per pull request: merge commits
take the pull request's title, which follows Conventional Commits (the commit-messages check in ci.yml enforces it).
The branch commits inside each pull request are left out, so a pull request appears once.

The version comes from those titles:

- a breaking change (a "!" before the colon) bumps the major version, or the minor version before 1.0.0, so 1.0.0 is
  always chosen on purpose;
- otherwise any "feat" bumps the minor version;
- otherwise the patch version.

The first release is 0.1.0. An explicit version (--version) wins, as long as it is higher than the last release.

Usage: scripts/release.py [--version X.Y.Z] [--notes FILE]

Prints the version (without the "v") and writes the notes to FILE when given. Run by the Release workflow
(.github/workflows/release.yml); safe to run locally, as it only reads the repository. Uses Python's standard library
only.
"""

import argparse
import re
import subprocess
import sys
from dataclasses import dataclass
from typing import List, Optional, Tuple

Version = Tuple[int, int, int]

FIRST_VERSION: Version = (0, 1, 0)

# <type>(<optional scope>)<optional !>: <description>, as checked in ci.yml.
TITLE = re.compile(r"^(?P<type>[a-z]+)(?:\((?P<scope>[a-z0-9][a-z0-9-]*)\))?(?P<breaking>!)?: (?P<description>.+)$")
VERSION = re.compile(r"^(\d+)\.(\d+)\.(\d+)$")

# The notes' sections, in the order they appear. Empty ones are left out.
BREAKING = "Breaking changes"
FEATURES = "Features"
FIXES = "Fixes"
PERFORMANCE = "Performance"
DEPENDENCIES = "Dependencies"
OTHER = "Other changes"
SECTIONS = [BREAKING, FEATURES, FIXES, PERFORMANCE, DEPENDENCIES, OTHER]


class ReleaseError(Exception):
    """Something that stops a release, with a message for whoever started it."""


@dataclass(frozen=True)
class Change:
    """One merged pull request, from its merge commit's title."""

    title: str
    type: Optional[str]
    scope: Optional[str]
    breaking: bool

    @property
    def section(self) -> str:
        if self.breaking:
            return BREAKING
        if self.type == "feat":
            return FEATURES
        if self.type == "fix":
            return FIXES
        if self.type == "perf":
            return PERFORMANCE
        if self.scope == "deps":
            return DEPENDENCIES
        return OTHER


def parse_change(title: str) -> Change:
    """A title that isn't a Conventional Commit still counts, as an "other" change."""
    match = TITLE.match(title.strip())
    if match is None:
        return Change(title.strip(), None, None, False)
    return Change(title.strip(), match.group("type"), match.group("scope"), match.group("breaking") is not None)


def parse_version(text: str) -> Version:
    match = VERSION.match(text.strip())
    if match is None:
        raise ReleaseError(f'"{text}" is not a version: use X.Y.Z, for example 1.4.0.')
    return int(match.group(1)), int(match.group(2)), int(match.group(3))


def format_version(version: Version) -> str:
    return "%d.%d.%d" % version


def next_version(previous: Optional[Version], changes: List[Change], requested: Optional[str] = None) -> Version:
    if not changes and previous is not None:
        raise ReleaseError(f"Nothing has been merged since v{format_version(previous)}: there is nothing to release.")
    if requested:
        version = parse_version(requested)
        if previous is not None and version <= previous:
            raise ReleaseError(
                f"v{format_version(version)} isn't higher than the last release, v{format_version(previous)}."
            )
        return version
    if previous is None:
        return FIRST_VERSION
    major, minor, patch = previous
    if any(change.breaking for change in changes):
        return (major + 1, 0, 0) if major >= 1 else (major, minor + 1, 0)
    if any(change.type == "feat" for change in changes):
        return (major, minor + 1, 0)
    return (major, minor, patch + 1)


def render_notes(changes: List[Change]) -> str:
    """One line per change, newest first within each section, as in the history."""
    lines: List[str] = []
    for section in SECTIONS:
        titles = [change.title for change in changes if change.section == section]
        if not titles:
            continue
        if lines:
            lines.append("")
        lines.append(f"## {section}")
        lines.append("")
        lines.extend(f"- {title}" for title in titles)
    return "\n".join(lines) + "\n"


def git(*args: str) -> str:
    return subprocess.run(["git", *args], check=True, capture_output=True, text=True).stdout


def last_release() -> Tuple[Optional[str], Optional[Version]]:
    """The newest vX.Y.Z tag reachable from HEAD, or none before the first release."""
    tags = [tag for tag in git("tag", "--merged", "HEAD", "--list", "v*").split() if VERSION.match(tag[1:])]
    if not tags:
        return None, None
    tag = max(tags, key=lambda name: parse_version(name[1:]))
    return tag, parse_version(tag[1:])


def merged_since(tag: Optional[str]) -> List[Change]:
    revisions = f"{tag}..HEAD" if tag else "HEAD"
    titles = git("log", "--first-parent", "--format=%s", revisions).splitlines()
    return [parse_change(title) for title in titles if title.strip()]


def main(argv: List[str]) -> int:
    parser = argparse.ArgumentParser(description="Work out the next release's version and notes.")
    parser.add_argument("--version", help="Use this version (X.Y.Z) instead of working it out.")
    parser.add_argument("--notes", help="Write the release notes to this file.")
    args = parser.parse_args(argv)
    try:
        tag, previous = last_release()
        changes = merged_since(tag)
        version = next_version(previous, changes, args.version)
    except ReleaseError as error:
        print(f"release.py: {error}", file=sys.stderr)
        return 1
    if args.notes:
        with open(args.notes, "w", encoding="utf-8") as notes:
            notes.write(render_notes(changes))
    print(format_version(version))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
