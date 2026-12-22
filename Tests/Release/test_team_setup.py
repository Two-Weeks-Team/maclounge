"""Keep the contributor matrix aligned with both app targets and the replay."""
import re
from pathlib import Path
from unittest import TestCase

ROOT = Path(__file__).resolve().parents[2]


class TeamSetup(TestCase):
    def test_team_setup(self):
        project = (ROOT / "project.yml").read_text()
        package = (ROOT / "Package.swift").read_text()
        replay = (ROOT / "lounge/README.md").read_text()
        setup = ROOT / "docs/team-setup.md"
        self.assertTrue(setup.is_file(), "Missing contributor setup guide")
        guide = setup.read_text()

        for platform, version in (("macOS", "14.0"), ("iOS", "17.0")):
            with self.subTest(platform=platform):
                self.assertRegex(project, rf'(?m)^\s+{platform}: "{re.escape(version)}"$')
                self.assertIn(f".{platform}(.v{version.split('.')[0]})", package)
                self.assertIn(f"| {platform} | {version} |", guide)

        self.assertIn("swift-tools-version: 5.10", package)
        self.assertIn("| Swift tools | 5.10 |", guide)
        self.assertIn("python3.12 -m venv", replay)
        self.assertIn("| Python | 3.12 |", guide)
        self.assertIn("../lounge/README.md#run-without-a-key", guide)
        self.assertIn("../README.md#build-and-connect", guide)
        self.assertIn("ROADMAP.md", guide)

        contributing = (ROOT / "CONTRIBUTING.md").read_text()
        self.assertIn("docs/team-setup.md", contributing)
        self.assertIn("docs/superpowers/plans/2026-12-22-maclounge-team-release.md", contributing)
        self.assertTrue((ROOT / ".github/ISSUE_TEMPLATE/device.yml").is_file())
