"""Always test preview guards. Exercise the exact pair with a local AC checkout."""

import importlib.util
import json
import os
import subprocess
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import SkipTest, TestCase
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "Scripts/check_team_preview.py"


class TeamPreviewTests(TestCase):
    def setUp(self):
        self.assertTrue(SCRIPT.is_file(), "Missing source preview verifier")
        spec = importlib.util.spec_from_file_location("preview", SCRIPT)
        preview = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(preview)
        self.preview = preview

    def test_preview_exports_the_selected_repository(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            repo, other = root / "source", root / "other"
            clean = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}

            def git(*args):
                return subprocess.check_output(
                    ["git", *args], cwd=root, env=clean, text=True
                ).strip()

            git("init", "-q", repo)
            git("init", "-q", other)
            (repo / "sample").write_text("source")
            git("-C", repo, "add", "sample")
            git(
                "-C",
                repo,
                "-c",
                "user.name=Sample",
                "-c",
                "user.email=sample@example.org",
                "-c",
                "core.hooksPath=/dev/null",
                "commit",
                "--no-gpg-sign",
                "-qm",
                "sample",
            )
            sha = git("-C", repo, "rev-parse", "HEAD")
            original = git("-C", repo, "rev-parse", "HEAD:sample")
            (repo / "sample").write_text("replacement")
            replacement = git("-C", repo, "hash-object", "-w", "sample")
            git("-C", repo, "replace", original, replacement)
            self.assertEqual(git("-C", repo, "show", "HEAD:sample"), "replacement")
            with patch.dict(
                os.environ,
                GIT_NO_REPLACE_OBJECTS="1",
                GIT_DIR=str(other / ".git"),
                GIT_WORK_TREE=str(other),
                GIT_INDEX_FILE=str(other / ".git/index"),
            ):
                self.preview.export(repo, sha, root / "copy")
                self.assertEqual((root / "copy/sample").read_text(), "source")
                self.assertEqual(self.preview.head(repo), sha)
                os.environ.pop("GIT_NO_REPLACE_OBJECTS")
                self.preview.export(repo, sha, root / "default")
                self.assertEqual((root / "default/sample").read_text(), "source")

    def test_required_preview_cannot_skip(self):
        with patch.dict(
            os.environ, MACLOUNGE_PREVIEW_AGENTCOTTAGE="", MACLOUNGE_REQUIRE_PREVIEW="1"
        ):
            try:
                with self.assertRaisesRegex(
                    AssertionError, "MACLOUNGE_PREVIEW_AGENTCOTTAGE"
                ):
                    self.test_team_preview()
            except SkipTest:
                self.fail("A mandatory replay was skipped")

    def test_team_preview(self):
        repo = os.environ.get("MACLOUNGE_PREVIEW_AGENTCOTTAGE")
        if not repo:
            if os.environ.get("MACLOUNGE_REQUIRE_PREVIEW") == "1":
                self.fail("Set MACLOUNGE_PREVIEW_AGENTCOTTAGE for the required replays")
            self.skipTest("Set MACLOUNGE_PREVIEW_AGENTCOTTAGE for two clean builds")
        preview = self.preview
        ml = preview.head(ROOT)
        with TemporaryDirectory() as temp:
            out = Path(os.environ.get("MACLOUNGE_PREVIEW_OUT", Path(temp) / "run"))
            shared = Path(temp) / "shared"
            with patch.dict(
                os.environ,
                CARGO_BUILD_TARGET_DIR=str(shared),
                CARGO_BUILD_BUILD_DIR=str(shared / "intermediate"),
            ):
                preview.build(ml, preview.AC, Path(repo), out)
            self.assertFalse(shared.exists())
            results = json.loads((out / "preview-manifest.json").read_bytes())
            self.assertEqual(results["runs"], 2)
            self.assertEqual(
                (results["maclounge"], results["agentcottage"]), (ml, preview.AC)
            )
            self.assertEqual(results["sha256"], preview.HASHES)
            for n in (1, 2):
                for tool in ("swift", "rust"):
                    name = f"{tool}-{n}.log"
                    self.assertEqual(
                        results["log_sha256"][name], preview.digest(out / name)
                    )

    def test_preview_guards(self):
        preview = self.preview
        self.assertIn("--target-dir", preview.RUST)
        view = (ROOT / "Sources/MacLoungeKit/FirstAssignment.swift").read_text()
        items = [
            "Compare the candidate revision with the reviewed revision.",
            "Check the test results and list unverified cases.",
            "Confirm that the release notes describe recovery limits.",
        ]
        preview.check_checklist(view, items)
        for changed in (["Different item", *items[1:]], items[::-1], items[:-1]):
            with self.assertRaises(ValueError):
                preview.check_checklist(view, changed)
        ml, ac = "a" * 40, preview.AC
        reply = {
            "status": "verified",
            "replay": False,
            "start": {"execution_id": "team:op-1", "started_at": 23},
            "effect": {
                "execution_id": "team:op-1",
                "observer": "audit",
                "observed_at": 24,
            },
        }
        swift = "\n".join(
            f"Test Case '-[MacLoungeKitTests.{case}]' passed (0.01 seconds)."
            for case in preview.SWIFT_TESTS
        )
        packet_case = "TeamHandoffTests testHandoffSampleRequiresPacketFields"
        missing_packet = "\n".join(
            row for row in swift.splitlines() if packet_case not in row
        )
        rust = "\n".join(f"test {name} ... ok" for name in preview.RUST_TESTS)
        line = (
            "\nverified true before "
            + json.dumps(reply)
            + " after offer "
            + json.dumps(reply)
        )
        proofs = []
        for _ in range(2):
            with TemporaryDirectory() as directory:
                copy = Path(directory) / "deadline-v1.json"
                copy.write_bytes(
                    (ROOT / "lounge/fixtures/team" / copy.name).read_bytes()
                )
                evidence = preview.evidence(swift, rust + line, copy)
                self.assertEqual(evidence["deadline"], ["2026-12-22", "2026-12-27"])
                self.assertEqual(evidence["readback"], reply)
                proofs.append(evidence)
                for broken in (
                    rust,
                    rust + line.replace("audit", "worker"),
                    rust + line.replace("op-1", "op-2", 1),
                    rust + line.replace("24", "22"),
                    (rust + line).replace("independent_readback ... ok", "ignored"),
                ):
                    with self.assertRaises(ValueError):
                        preview.evidence(swift, broken, copy)
                with self.assertRaises(ValueError):
                    preview.evidence(
                        swift.replace("testHandoffPreview", "ignored"),
                        rust + line,
                        copy,
                    )
                with self.assertRaisesRegex(ValueError, packet_case):
                    preview.evidence(missing_packet, rust + line, copy)
                copy.write_text("{}")
                with self.assertRaises(ValueError):
                    preview.evidence(swift, rust + line, copy)

        hashes = preview.HASHES.copy()
        changed = dict(proofs[0], deadline=["2026-12-22", "2026-12-22"])
        manifest = preview.manifest(ml, ac, hashes, proofs)
        with TemporaryDirectory() as directory:
            out = Path(directory)
            logs = {}
            for n in (1, 2):
                for tool, text in (("swift", swift), ("rust", rust + line)):
                    log = out / f"{tool}-{n}.log"
                    log.write_text(text)
                    logs[log.name] = preview.digest(log)
            record = out / "preview-manifest.json"
            record.write_text(json.dumps(dict(manifest, log_sha256=logs)))
            self.assertEqual(preview.verify_run(ml, out), preview.digest(record))
            with self.assertRaises(ValueError):
                preview.verify_run("b" * 40, out)
            (out / "swift-2.log").write_text(swift + "\n")
            with self.assertRaises(ValueError):
                preview.verify_run(ml, out)
        self.assertEqual(manifest["maclounge"], ml)
        self.assertEqual(manifest["agentcottage"], ac)
        self.assertEqual(manifest["runs"], 2)
        self.assertIn(packet_case, manifest["passed"]["maclounge"])
        for args in [
            ("", ac, hashes, proofs),
            (ml, "", hashes, proofs),
            (ml, ml, hashes, proofs),
            (ml, ac, {}, proofs),
            (ml, ac, hashes, proofs[:1]),
            (ml, ac, hashes, [{}, {}]),
            (ml, ac, hashes, [proofs[0], changed]),
        ]:
            with self.assertRaises(ValueError):
                preview.manifest(*args)
