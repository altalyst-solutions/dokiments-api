"""Tests of scripts/release.py. Run with: python3 -m unittest discover -s scripts -p 'test_*.py'"""

import os
import subprocess
import tempfile
import unittest

import release
from release import ReleaseError, next_version, parse_change, render_notes


def changes(*titles):
    return [parse_change(title) for title in titles]


class NextVersionTest(unittest.TestCase):
    def test_the_first_release_is_0_1_0(self):
        self.assertEqual(next_version(None, changes("feat: the first thing (#1)")), (0, 1, 0))

    def test_only_fixes_bump_the_patch_version(self):
        self.assertEqual(next_version((1, 4, 2), changes("fix: a (#2)", "docs: b (#3)")), (1, 4, 3))

    def test_a_feature_bumps_the_minor_version(self):
        self.assertEqual(next_version((1, 4, 2), changes("fix: a (#2)", "feat(sharing): b (#3)")), (1, 5, 0))

    def test_a_breaking_change_bumps_the_major_version(self):
        self.assertEqual(next_version((1, 4, 2), changes("feat: a (#2)", "fix(auth)!: b (#3)")), (2, 0, 0))

    def test_before_1_0_0_a_breaking_change_only_bumps_the_minor_version(self):
        self.assertEqual(next_version((0, 3, 1), changes("feat!: a (#2)")), (0, 4, 0))

    def test_a_requested_version_wins(self):
        self.assertEqual(next_version((0, 4, 0), changes("fix: a (#2)"), "1.0.0"), (1, 0, 0))

    def test_a_requested_version_must_be_higher_than_the_last_release(self):
        with self.assertRaisesRegex(ReleaseError, "isn't higher"):
            next_version((1, 2, 0), changes("fix: a (#2)"), "1.2.0")

    def test_a_requested_version_must_be_x_y_z(self):
        with self.assertRaisesRegex(ReleaseError, "is not a version"):
            next_version((1, 2, 0), changes("fix: a (#2)"), "v1.3")

    def test_nothing_merged_means_nothing_to_release(self):
        with self.assertRaisesRegex(ReleaseError, "nothing to release"):
            next_version((1, 2, 0), [])


class NotesTest(unittest.TestCase):
    def test_changes_are_grouped_by_kind_in_a_fixed_order_without_empty_sections(self):
        notes = render_notes(
            changes(
                "fix(auth): a (#5)",
                "build(deps): bump something (#4)",
                "feat(sharing)!: b (#3)",
                "feat: c (#2)",
                "docs: d (#1)",
            )
        )

        self.assertEqual(
            notes,
            "## Breaking changes\n\n- feat(sharing)!: b (#3)\n\n"
            "## Features\n\n- feat: c (#2)\n\n"
            "## Fixes\n\n- fix(auth): a (#5)\n\n"
            "## Dependencies\n\n- build(deps): bump something (#4)\n\n"
            "## Other changes\n\n- docs: d (#1)\n",
        )

    def test_a_title_that_isnt_a_conventional_commit_is_another_change(self):
        self.assertEqual(render_notes(changes("Update the readme")), "## Other changes\n\n- Update the readme\n")

    def test_performance_changes_have_their_own_section(self):
        self.assertIn("## Performance\n\n- perf(documents): faster (#9)", render_notes(changes("perf(documents): faster (#9)")))


class GitHistoryTest(unittest.TestCase):
    """Against a real repository: only main's merge commits count, and only since the last release."""

    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.addCleanup(self.folder.cleanup)
        self.previous_folder = os.getcwd()
        os.chdir(self.folder.name)
        self.addCleanup(os.chdir, self.previous_folder)
        self.git("init", "--quiet", "--initial-branch=main")
        self.git("commit", "--quiet", "--allow-empty", "-m", "chore: start")

    def git(self, *args):
        subprocess.run(
            ["git", "-c", "user.name=Test", "-c", "user.email=test@example.com", *args],
            check=True,
            capture_output=True,
        )

    def merge_pull_request(self, branch, title, *commits):
        self.git("switch", "--quiet", "-c", branch)
        for message in commits:
            self.git("commit", "--quiet", "--allow-empty", "-m", message)
        self.git("switch", "--quiet", "main")
        self.git("merge", "--quiet", "--no-ff", branch, "-m", title)

    def test_only_merge_titles_since_the_last_release_count(self):
        self.merge_pull_request("one", "feat: one (#1)", "feat: one, first part", "fix: one, second part")
        self.git("tag", "-a", "v0.1.0", "-m", "Release v0.1.0")
        self.merge_pull_request("two", "fix(auth): two (#2)", "fix(auth): two, the only commit")

        tag, previous = release.last_release()
        merged = release.merged_since(tag)

        self.assertEqual((tag, previous), ("v0.1.0", (0, 1, 0)))
        self.assertEqual([change.title for change in merged], ["fix(auth): two (#2)"])
        self.assertEqual(next_version(previous, merged), (0, 1, 1))

    def test_the_highest_release_tag_counts_and_other_tags_are_ignored(self):
        self.git("tag", "-a", "v0.9.0", "-m", "Release v0.9.0")
        self.git("tag", "-a", "v0.10.0", "-m", "Release v0.10.0")
        self.git("tag", "not-a-release")

        self.assertEqual(release.last_release(), ("v0.10.0", (0, 10, 0)))

    def test_before_the_first_release_everything_on_main_counts(self):
        self.merge_pull_request("one", "feat: one (#1)", "feat: one, first part")

        tag, previous = release.last_release()

        self.assertEqual((tag, previous), (None, None))
        self.assertEqual([change.title for change in release.merged_since(tag)], ["feat: one (#1)", "chore: start"])


if __name__ == "__main__":
    unittest.main()
