#!/usr/bin/env python3
"""Fixture tests for the mo-vs-scour dry-run comparison harness.

Runs only against synthetic samples under bench/mo-parity/fixtures and temp
directories; never invokes mo or scour and never touches real user paths.
"""
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import mo_parity as mp  # noqa: E402

FIX = HERE / "fixtures"


def sample_meta():
    return {
        "schema_version": 1,
        "collected_at_utc": "2026-12-17T12:00:00Z",
        "finished_at_utc": "2026-12-17T12:01:00Z",
        "host": {
            "macos": "27.0.1", "arch": "arm64", "home": "/Users/example",
            "load_before": [2.0, 2.5, 3.0], "load_after": [1.5, 2.0, 2.4],
            "disk_free_before_bytes": 22_000_000_000,
            "disk_free_after_bytes": 22_000_000_000,
        },
        "mo": {"bin": "/opt/homebrew/bin/mo", "version": "Mole version 1.76.0"},
        "scour": {"bin": "/tmp/fake/scour", "version": "scour 0.1.0",
                  "git_head": "abc123", "git_branch": "main", "git_dirty": ""},
        "environment": {"NO_COLOR": "1", "MOLE_TEST_NO_AUTH": "1"},
        "safety": {"apply_used": False, "deletions": 0},
        "commands": [],
        "commands_display": [
            "mo clean --dry-run",
            "mo purge --dry-run",
            "mo installer --dry-run",
            "scour clean --json --include-global-caches --root <each existing mo purge root: 2 roots>",
        ],
        "merged_prs_start": {"available": True, "merged": [3, 13], "open": [15, 16, 17, 20, 24]},
        "merged_prs_end": {"available": True, "queried_at_utc": "2026-12-17T12:01:00Z",
                           "merged": [3, 13, 16, 17], "open": [15, 20, 24]},
        "mo_clean_list": {"path": "/Users/example/.config/mole/clean-list.txt",
                          "existed_before": False, "restored": True},
        "aborted": None,
        "blocked_credential_helper_calls": [],
    }


class ParserTests(unittest.TestCase):
    def test_parse_human_size_base10(self):
        self.assertEqual(mp.parse_human_size("1.20GB"), 1_200_000_000)
        self.assertEqual(mp.parse_human_size("500.0MB"), 500_000_000)
        self.assertEqual(mp.parse_human_size("42KB"), 42_000)
        self.assertEqual(mp.parse_human_size("12B"), 12)
        self.assertIsNone(mp.parse_human_size("size unknown"))
        self.assertIsNone(mp.parse_human_size(""))

    def test_parse_clean_preview(self):
        items = mp.parse_mo_clean_preview((FIX / "mo-clean-list.sample").read_text())
        self.assertEqual(len(items), 7)
        by_path = {i.path: i for i in items}
        build = by_path["/Users/example/Developer/clean-swift/.build"]
        self.assertEqual(build.origin, "mo-clean")
        self.assertEqual(build.section, "Dev caches")
        self.assertEqual(build.bytes, 1_200_000_000)
        self.assertEqual(build.nested_count, 600)
        self.assertFalse(build.unknown_size)
        extra = by_path["/Users/example/Library/Developer/Xcode/DerivedData/App-abc-extra"]
        self.assertEqual(extra.covered_by,
                         "/Users/example/Library/Developer/Xcode/DerivedData/App-abc")
        mystery = by_path["/Users/example/Library/Caches/mystery"]
        self.assertTrue(mystery.unknown_size)
        self.assertIsNone(mystery.bytes)
        trash = by_path["/Users/example/.Trash/old.dmg"]
        self.assertEqual(trash.section, "Trash")
        self.assertEqual(trash.bytes, 3_000_000_000)

    def test_parse_purge_with_ansi_and_skips(self):
        raw = (FIX / "mo-purge.stdout.sample").read_text()
        items = mp.parse_mo_purge_stdout(raw)
        self.assertEqual(len(items), 1)
        self.assertEqual(items[0].path, "/Users/example/Developer/rust-app/target")
        self.assertEqual(items[0].bytes, 1_000_000_000)
        self.assertEqual(items[0].origin, "mo-purge")
        # ANSI-colored dry-run lines still parse.
        colored = "\x1b[32m✓\x1b[0m [DRY RUN] /Users/example/Developer/a/node_modules, 200.0MB\n"
        got = mp.parse_mo_purge_stdout(colored)
        self.assertEqual(len(got), 1)
        self.assertEqual(got[0].bytes, 200_000_000)

    def test_parse_installer_rows(self):
        items = mp.parse_mo_installer_stdout((FIX / "mo-installer.stdout.sample").read_text())
        self.assertEqual(len(items), 2)
        self.assertEqual(items[0].name, "Xcode_16.xip")
        self.assertEqual(items[0].bytes, 2_500_000_000)
        self.assertEqual(items[0].source, "Downloads")
        self.assertIsNone(items[0].path)
        self.assertEqual(items[1].name, "old.dmg")
        self.assertEqual(items[1].bytes, 12_000)

    def test_parse_purge_expands_tilde_and_version(self):
        items = mp.parse_mo_purge_stdout("[DRY RUN] ~/Developer/app/target, 1.0GB\n", home="/Users/example")
        self.assertEqual(len(items), 1)
        self.assertEqual(items[0].path, "/Users/example/Developer/app/target")
        self.assertEqual(mp.extract_mo_version("\nMole version 1.76.0\nmacOS: 27\n"), "Mole version 1.76.0")
        self.assertEqual(mp.extract_mo_version(""), None)

    def test_parse_scour_json_and_containment(self):
        data = mp.parse_scour_json((FIX / "scour.json.sample").read_text())
        items = mp.scour_items_from_json(data)
        self.assertEqual(len(items), 6)
        primary = [i for i in items if not i.contained_by]
        self.assertEqual(len(primary), 5)
        self.assertEqual(sum(i.bytes for i in primary), data["summary"]["total_bytes"])
        contained = [i for i in items if i.contained_by]
        self.assertEqual(contained[0].category, "derived-data")
        refused = next(i for i in primary if not i.safe)
        self.assertEqual(refused.category, "node-modules")
        self.assertIn("dirty", refused.reason)


class ComparisonTests(unittest.TestCase):
    def setUp(self):
        self.preview = mp.parse_mo_clean_preview((FIX / "mo-clean-list.sample").read_text())
        self.purge = mp.parse_mo_purge_stdout((FIX / "mo-purge.stdout.sample").read_text())
        self.installer = mp.parse_mo_installer_stdout((FIX / "mo-installer.stdout.sample").read_text())
        self.mo_items = self.preview + self.purge + self.installer
        self.scour = mp.parse_scour_json((FIX / "scour.json.sample").read_text())

    def test_headline_numbers(self):
        c = mp.build_comparison(self.mo_items, self.scour, [16, 17], home="/Users/example")
        h = c["headline"]
        # 6 active preview rows + 1 purge + 2 installer rows; 1 covered preview row excluded.
        self.assertEqual(h["mo_items"], 9)
        self.assertEqual(h["mo_contained_items"], 1)
        self.assertEqual(h["mo_unknown"], 1)
        self.assertEqual(h["mo_known_bytes"],
                         1_200_000_000 + 500_000_000 + 200_000_000 + 42_000
                         + 3_000_000_000 + 1_000_000_000 + 2_500_000_000 + 12_000)
        self.assertEqual(h["scour_items"], 5)
        self.assertEqual(h["scour_total_bytes"], 2_950_000_000)
        self.assertEqual(h["scour_reclaimable_bytes"], 2_750_000_000)
        self.assertEqual(h["scour_skipped_bytes"], 200_000_000)
        self.assertEqual(h["scour_contained_items"], 1)
        self.assertEqual(h["matched_items"], 4)
        self.assertEqual(h["matched_safe_items"], 3)
        self.assertEqual(h["matched_refused_items"], 1)
        self.assertEqual(h["matched_mo_bytes"], 2_900_000_000)
        self.assertEqual(h["matched_scour_safe_bytes"], 2_700_000_000)
        self.assertEqual(h["matched_scour_refused_bytes"], 200_000_000)
        self.assertEqual(h["mo_only_items"], 5)
        self.assertEqual(h["mo_only_unknown"], 1)
        self.assertEqual(h["scour_only_safe_items"], 1)
        self.assertEqual(h["scour_only_safe_bytes"], 50_000_000)
        self.assertEqual(h["scour_only_unsafe_items"], 0)
        kinds = {mt.mo.path: mt.kind for mt in c["matches"] if mt.mo.path}
        self.assertEqual(kinds["/Users/example/Developer/clean-swift/.build"], "exact")

    def test_matched_refusal_reason_and_gap_classification(self):
        c = mp.build_comparison(self.mo_items, self.scour, [16, 17], home="/Users/example")
        refused = [mt for mt in c["matches"] if not mt.all_safe]
        self.assertEqual(len(refused), 1)
        self.assertEqual(refused[0].mo.path, "/Users/example/Developer/node-app/node_modules")
        self.assertIn("dirty", refused[0].scour[0].reason)
        reasons = {m.path or m.name: r for m, r in c["mo_only"]}
        self.assertEqual(reasons["/Users/example/.Trash/old.dmg"], mp.TRASH_REASON)
        self.assertIn("library-caches", reasons["/Users/example/Library/Caches/com.example.app"])
        self.assertIn("PR #20", reasons["Xcode_16.xip"])
        self.assertIn("PR #20", reasons["old.dmg"])
        # PR #20 gates installers/browser caches; merged PR #20 changes those
        # classifications but not the raw counts.
        browser = mp.MoItem(origin="mo-clean", section="Browsers",
                            path="/Users/example/Library/Caches/Google/Chrome", bytes=100)
        c_b = mp.build_comparison([browser], self.scour, [16, 17], home="/Users/example")
        self.assertIn("PR #20", c_b["mo_only"][0][1])
        c2 = mp.build_comparison(self.mo_items + [browser], self.scour, [16, 17, 20, 24], home="/Users/example")
        reasons2 = {m.path or m.name: r for m, r in c2["mo_only"]}
        self.assertIn("candidate-gap", reasons2["Xcode_16.xip"])
        self.assertIn("mo-more-aggressive", reasons2["/Users/example/Library/Caches/Google/Chrome"])
        self.assertEqual(c["headline"]["mo_only_items"] + 1, c2["headline"]["mo_only_items"])

    def test_v11_category_classification(self):
        mo = [mp.MoItem(origin="mo-clean", section="Dev caches",
                        path="/Users/example/.gradle/caches", bytes=100)]
        data = {"schema_version": 1, "roots": ["/Users/example/Developer"],
                "summary": {"item_count": 0, "total_bytes": 0,
                            "reclaimable_bytes": 0, "skipped_bytes": 0},
                "items": [], "errors": []}
        c = mp.build_comparison(mo, data, [16], home="/Users/example")
        self.assertEqual(c["mo_only"][0][0].path, "/Users/example/.gradle/caches")
        self.assertIn("gradle-cache", c["mo_only"][0][1])
        self.assertIn("PR #17", c["mo_only"][0][1])
        c17 = mp.build_comparison(mo, data, [16, 17], home="/Users/example")
        self.assertNotIn("PR #17", c17["mo_only"][0][1])

    def test_containment_matching_both_directions(self):
        # scour ancestor covers mo child; mo ancestor covers multiple scour children
        mo = [
            mp.MoItem(origin="mo-clean", section="Dev", path="/Users/example/Developer/clone/.build", bytes=100),
            mp.MoItem(origin="mo-purge", section="Purge", path="/Users/example/Developer/repo", bytes=500),
        ]
        data = {
            "schema_version": 1, "roots": ["/Users/example/Developer"],
            "summary": {"item_count": 3, "total_bytes": 300, "reclaimable_bytes": 300,
                        "skipped_bytes": 0},
            "items": [
                {"path": "/Users/example/Developer/clone", "category": "scratch-clone",
                 "bytes": 200, "safe": True, "reason": "clean old clone"},
                {"path": "/Users/example/Developer/repo/node_modules", "category": "node-modules",
                 "bytes": 50, "safe": True, "reason": "ok"},
                {"path": "/Users/example/Developer/repo/.next", "category": "next-build",
                 "bytes": 50, "safe": True, "reason": "ok"},
            ],
        }
        c = mp.build_comparison(mo, data, [16, 17], home="/Users/example")
        kinds = [mt.kind for mt in c["matches"]]
        self.assertIn("scour-ancestor", kinds)
        self.assertIn("mo-ancestor", kinds)
        self.assertEqual(c["headline"]["matched_items"], 2)
        self.assertEqual(c["headline"]["mo_only_items"], 0)
        self.assertEqual(c["headline"]["scour_only_items"], 0)

    def test_one_scour_ancestor_covers_many_mo_children(self):
        mo = [
            mp.MoItem(origin="mo-clean", section="Dev", path="/Users/example/Library/Caches/Homebrew/a", bytes=10),
            mp.MoItem(origin="mo-clean", section="Dev", path="/Users/example/Library/Caches/Homebrew/b", bytes=20),
        ]
        data = {
            "schema_version": 1, "roots": [],
            "summary": {"item_count": 1, "total_bytes": 30, "reclaimable_bytes": 30,
                        "skipped_bytes": 0},
            "items": [
                {"path": "/Users/example/Library/Caches/Homebrew", "category": "homebrew-cache",
                 "bytes": 30, "safe": True, "reason": "Homebrew download cache", "scope": "global"},
            ],
        }
        c = mp.build_comparison(mo, data, [15, 16, 17, 18, 19, 20, 21, 22, 23, 24],
                                home="/Users/example")
        self.assertEqual(c["headline"]["matched_items"], 2)
        self.assertEqual(c["headline"]["mo_only_items"], 0)
        self.assertEqual(c["headline"]["scour_only_items"], 0)
        self.assertTrue(all(mt.kind == "scour-ancestor" for mt in c["matches"]))

    def test_category_inference(self):
        self.assertEqual(mp.infer_category("/Users/x/Library/Developer/Xcode/DerivedData/App-a"), "derived-data")
        self.assertEqual(mp.infer_category("/Users/x/Dev/proj/.build"), "swift-build")
        self.assertEqual(mp.infer_category("/Users/x/Dev/proj/target"), "rust-target")
        self.assertEqual(mp.infer_category("/Users/x/Dev/proj/node_modules"), "node-modules")
        self.assertEqual(mp.infer_category("/Users/x/Dev/proj/.next"), "next-build")
        self.assertEqual(mp.infer_category("/Users/x/Dev/Test.xcresult"), "xcresult")
        self.assertEqual(mp.infer_category("/Users/x/.Trash/a.dmg"), "trash")
        self.assertEqual(mp.infer_category("/Users/x/Library/Caches/Homebrew"), "homebrew-cache")
        self.assertEqual(mp.infer_category("/Users/x/Library/Caches/com.foo"), "library-caches")
        self.assertEqual(mp.infer_category("/Users/x/Library/Logs/foo.log"), "library-logs")
        self.assertEqual(mp.infer_category("/Library/Caches/foo.cache"), "system-caches")
        self.assertEqual(mp.infer_category(None, origin="mo-installer"), "installer")
        self.assertEqual(mp.infer_category("/Users/x/Library/Caches/Google/Chrome"), "browser-cache")
        self.assertEqual(mp.infer_category("/Users/x/Library/Application Support/MobileSync/Backup/dev1"), "ios-backup")
        self.assertEqual(mp.infer_category("/TimeMachineSnapshots/com.apple.TimeMachine.2026-01-01-000000.local"),
                         "time-machine-snapshot")
        self.assertEqual(mp.infer_category("/Users/x/Downloads/old.dmg"), "installer")
        self.assertEqual(mp.infer_category("/Users/x/Library/Application Support/Google"), "orphan-leftover")


class ReportTests(unittest.TestCase):
    def _raw_dir(self):
        d = Path(tempfile.mkdtemp(prefix="mo-parity-test-"))
        (d / "meta.json").write_text(json.dumps(sample_meta(), indent=2))
        (d / mp.RAW_FILES["mo_clean_list"]).write_text((FIX / "mo-clean-list.sample").read_text())
        (d / mp.RAW_FILES["mo_purge_stdout"]).write_text((FIX / "mo-purge.stdout.sample").read_text())
        (d / mp.RAW_FILES["mo_installer_stdout"]).write_text((FIX / "mo-installer.stdout.sample").read_text())
        (d / mp.RAW_FILES["scour_stdout"]).write_text((FIX / "scour.json.sample").read_text())
        return d

    def test_redacted_report_leaks_no_paths(self):
        d = self._raw_dir()
        out_md = d / "report.md"
        rc = mp.main(["report", "--raw", str(d), "--out", str(out_md)])
        self.assertEqual(rc, 0)
        report = out_md.read_text()
        for needle in ("/Users/example", "clean-swift", "node-app", "rust-app",
                       "com.example.app", "Xcode_16.xip", "old.dmg", "App-abc",
                       "mystery", "/tmp/fake/scour"):
            self.assertNotIn(needle, report, f"redacted report leaked {needle}")
        self.assertIn("Mole vs scour head-to-head dry-run scorecard (redacted)", report)
        self.assertIn("mo clean --dry-run", report)
        self.assertIn("node-modules", report)
        self.assertIn("matched but scour-refused", report)
        self.assertIn("PR #20", report)
        self.assertIn("| mo dry-run proposed", report)
        # local details are opt-in (unredacted, raw dir only)
        self.assertFalse((d / "local-details.md").exists())
        rc = mp.main(["report", "--raw", str(d), "--out", str(out_md), "--local-details"])
        self.assertEqual(rc, 0)
        local = (d / "local-details.md").read_text()
        self.assertIn("/Users/example/Developer/clean-swift/.build", local)
        self.assertIn("LOCAL DETAILS", local)

    def test_report_redacts_command_display_and_category_values(self):
        meta = sample_meta()
        meta["commands_display"] = [
            "mo clean --dry-run",
            "scour clean --json --category /Users/example/SecretCategory",
        ]
        meta["commands"] = [{
            "name": "scour",
            "display": "scour clean --json --category /Users/example/SecretCategory",
            "start_utc": "2026-12-17T12:00:00Z", "end_utc": "2026-12-17T12:00:01Z",
            "duration_s": 1.0, "returncode": 0, "timed_out": False,
            "load_before": [2.0, 2.5, 3.0], "load_after": [2.0, 2.5, 3.0],
            "disk_free_before_bytes": 1, "disk_free_after_bytes": 1,
        }]
        mo_items = (mp.parse_mo_clean_preview((FIX / "mo-clean-list.sample").read_text())
                    + mp.parse_mo_purge_stdout((FIX / "mo-purge.stdout.sample").read_text())
                    + mp.parse_mo_installer_stdout((FIX / "mo-installer.stdout.sample").read_text()))
        scour = mp.parse_scour_json((FIX / "scour.json.sample").read_text())
        comp = mp.build_comparison(mo_items, scour, [16, 17], home="/Users/example")
        report = mp.render_report(meta, comp, [16, 17], redacted=True)
        self.assertNotIn("/Users/example", report)
        self.assertNotIn("SecretCategory", report)
        self.assertIn("<path>", report)

    def test_high_load_warning_in_report(self):
        meta = sample_meta()
        meta["host"]["load_before"] = [319.48, 561.83, 640.66]
        mo_items = (mp.parse_mo_clean_preview((FIX / "mo-clean-list.sample").read_text())
                    + mp.parse_mo_purge_stdout((FIX / "mo-purge.stdout.sample").read_text())
                    + mp.parse_mo_installer_stdout((FIX / "mo-installer.stdout.sample").read_text()))
        scour = mp.parse_scour_json((FIX / "scour.json.sample").read_text())
        comp = mp.build_comparison(mo_items, scour, [16, 17], home="/Users/example")
        report = mp.render_report(meta, comp, [16, 17], redacted=True)
        self.assertIn("NOT a performance benchmark", report)
        self.assertNotIn("/Users/example", report)

    def test_redacted_report_scrubs_reason_paths_and_app_ids(self):
        mo = [mp.MoItem(origin="mo-clean", section="Dev",
                        path="/Users/example/Developer/SecretRepo/node_modules", bytes=100)]
        data = {
            "schema_version": 1, "roots": ["/Users/example/Developer"],
            "summary": {"item_count": 2, "total_bytes": 200, "reclaimable_bytes": 0,
                        "skipped_bytes": 200},
            "items": [
                {"path": "/Users/example/Developer/SecretRepo/node_modules", "category": "node-modules",
                 "bytes": 100, "safe": False,
                 "reason": "unpushed commits in /Users/example/Developer/SecretProject"},
                {"path": "/Users/example/Library/Caches/com.example.SecretApp", "category": "library-caches",
                 "bytes": 100, "safe": False,
                 "reason": "app appears to be running (com.example.SecretApp); its cache is refused"},
            ],
        }
        meta = sample_meta()
        comp = mp.build_comparison(mo, data, [15, 16, 17, 18, 19, 20, 21, 22, 23, 24],
                                   home="/Users/example")
        report = mp.render_report(meta, comp, [15, 16, 17, 18, 19, 20, 21, 22, 23, 24], redacted=True)
        for needle in ("/Users/example", "SecretProject", "SecretRepo", "SecretApp",
                       "com.example.SecretApp"):
            self.assertNotIn(needle, report)
        self.assertIn("<path>", report)

    def test_report_shows_commands_notes_and_timing_caveat(self):
        meta = sample_meta()
        meta["mo"]["version"] = "Mole version 1.76.0"
        meta["scour"]["engine_source"] = "b4d24ed"
        meta["host"]["load_max_during_1min"] = 99.5
        meta["host"]["timing_caveat"] = "Load spiked during the run;"
        meta["commands"] = [{
            "name": "mo clean", "display": "mo clean --dry-run",
            "start_utc": "2026-12-17T12:00:00Z", "end_utc": "2026-12-17T12:01:00Z",
            "duration_s": 60.0, "returncode": 0, "timed_out": False,
            "load_before": [2.0, 2.5, 3.0], "load_after": [3.0, 2.7, 2.8],
            "load_during_min_1min": 2.0, "load_during_max_1min": 4.5,
            "disk_free_before_bytes": 22_000_000_000,
            "disk_free_after_bytes": 22_000_000_000,
        }]
        meta["run_notes"] = ["mo installer exited 1 (incomplete)."]
        meta["attempt_history"] = ["Attempt 1 timed out; retried once."]
        mo_items = (mp.parse_mo_clean_preview((FIX / "mo-clean-list.sample").read_text())
                    + mp.parse_mo_purge_stdout((FIX / "mo-purge.stdout.sample").read_text())
                    + mp.parse_mo_installer_stdout((FIX / "mo-installer.stdout.sample").read_text()))
        scour = mp.parse_scour_json((FIX / "scour.json.sample").read_text())
        comp = mp.build_comparison(mo_items, scour, [16, 17], home="/Users/example")
        report = mp.render_report(meta, comp, [16, 17], redacted=True)
        self.assertIn("## Command runs (redacted)", report)
        self.assertIn("mo installer exited 1", report)
        self.assertIn("Attempt 1 timed out", report)
        self.assertIn("Timing caveat", report)
        self.assertIn("NOT a performance benchmark", report)
        self.assertIn("engine source b4d24ed", report)
        self.assertNotIn("/Users/example", report)

    def test_pr_state_lines_from_meta(self):
        meta = sample_meta()
        lines = "\n".join(mp.pr_state_lines(meta))
        self.assertIn("Merged in #15–#24: #16, #17", lines)
        self.assertIn("Still open in #15–#24: #15, #20, #24", lines)

    def test_report_missing_scour_json_errors(self):
        d = self._raw_dir()
        (d / mp.RAW_FILES["scour_stdout"]).unlink()
        rc = mp.main(["report", "--raw", str(d)])
        self.assertEqual(rc, 2)


class SafetyTests(unittest.TestCase):
    def test_assert_safe_argv_accepts_only_dry_runs(self):
        mp.assert_safe_argv("mo clean", ["mo", "clean", "--dry-run"])
        mp.assert_safe_argv("mo purge", ["mo", "purge", "--dry-run"])
        mp.assert_safe_argv("mo installer", ["mo", "installer", "--dry-run"])
        mp.assert_safe_argv("scour", ["scour", "clean", "--json", "--include-global-caches"])
        mp.assert_safe_argv("scour", ["scour", "clean", "--json", "--include-global-caches",
                                      "--category", "library-logs", "--root", "/tmp/x"])
        mp.assert_safe_argv("scour", ["scour", "clean", "--json", "--category=library-logs",
                                      "--root=/tmp/x"])
        for name, argv in [
            ("mo clean", ["mo", "clean"]),
            ("mo clean", ["mo", "clean", "--dry-run", "--apply"]),
            ("mo clean", ["mo", "clean", "--dry-run", "--apply=x"]),
            ("mo clean", ["mo", "clean", "--dry-run", "--whitelist"]),
            ("mo clean", ["mo", "clean", "--dry-run", "extra"]),
            ("mo purge", ["mo", "purge", "--dry-run", "--yes"]),
            ("mo installer", ["mo", "installer", "--dry-run", "--permanent"]),
            ("mo clean", ["/tmp/fake-mo", "clean", "--dry-run"]),
            ("mo clean", ["/usr/bin/sudo", "clean", "--dry-run"]),
            ("scour", ["scour", "clean", "--json", "--apply"]),
            ("scour", ["scour", "clean", "--json", "--apply=true"]),
            ("scour", ["scour", "clean", "--json", "--path", "/x"]),
            ("scour", ["scour", "clean", "--json", "--path=/x"]),
            ("scour", ["scour", "clean", "--json", "--selection-file=/x"]),
            ("scour", ["scour", "clean", "--json", "--older-than=0"]),
            ("scour", ["scour", "clean", "--json", "-y"]),
            ("scour", ["scour", "clean", "--json", "positional"]),
            ("scour", ["scour", "doctor", "--json"]),
            ("scour", ["/tmp/fake-scour", "clean", "--json"]),
        ]:
            with self.assertRaises(RuntimeError, msg=f"{name} {argv}"):
                mp.assert_safe_argv(name, argv)

    def test_collect_refuses_missing_scour_binary(self):
        with tempfile.TemporaryDirectory() as td:
            rc = mp.main(["collect", "--out", td, "--scour-bin", "/nonexistent/scour"])
            self.assertEqual(rc, 2)

    def test_collect_refuses_unknown_categories(self):
        with tempfile.TemporaryDirectory() as td:
            rc = mp.main(["collect", "--out", td, "--categories", "/Users/example/Secret",
                          "--mo-bin", "/usr/bin/true", "--scour-bin", "/usr/bin/true",
                          "--max-load", "1000000"])
            self.assertEqual(rc, 2)


class CollectFixtureTests(unittest.TestCase):
    """End-to-end collector test with fake mo/scour in a throwaway HOME."""

    def test_collect_order_safety_and_preview_restore(self):
        import stat
        import subprocess

        with tempfile.TemporaryDirectory(prefix="mo-parity-collect-") as td:
            td_p = Path(td)
            home = td_p / "home"
            (home / ".config/mole").mkdir(parents=True)
            (home / "Developer").mkdir(parents=True)
            preview = home / ".config/mole/clean-list.txt"
            preview.write_text("ORIGINAL PREVIEW\n")
            bin_dir = td_p / "bin"
            bin_dir.mkdir()
            log = td_p / "invocations.log"
            fake_mo = bin_dir / "mo"
            fake_mo.write_text(f"""#!/usr/bin/env python3
import os, sys
from pathlib import Path
args = sys.argv[1:]
with open({str(log)!r}, "a") as fh:
    fh.write("mo " + " ".join(args) + "\\n")
def sandbox_ok():
    return (os.environ.get("MOLE_TEST_NO_AUTH") == "1"
            and os.environ.get("NO_COLOR") == "1"
            and os.environ.get("TERM") == "dumb"
            and "mo-parity-shim-" in os.environ.get("PATH", ""))
if args == ["--version"]:
    if not sandbox_ok():
        print("unsandboxed preflight", file=sys.stderr); sys.exit(98)
    print("Mole version 0.0-fake"); sys.exit(0)
if args == ["--help"]:
    if not sandbox_ok():
        print("unsandboxed preflight", file=sys.stderr); sys.exit(98)
    print("  mo clean --dry-run  mo purge --dry-run  mo installer --dry-run"); sys.exit(0)
if len(args) == 2 and args[1] == "--help":
    if not sandbox_ok():
        print("unsandboxed preflight", file=sys.stderr); sys.exit(98)
    print("  --dry-run")
    print("Default Paths:")
    print("  * " + str(Path(os.environ["HOME"]) / "Developer"))
    sys.exit(0)
if args and args[0] == "clean" and "--dry-run" in args:
    p = Path(os.environ["HOME"]) / ".config/mole/clean-list.txt"
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text((Path({str(FIX)!r}) / "mo-clean-list.sample").read_text())
    print("Dry Run Mode, Preview only"); sys.exit(0)
if args and args[0] == "purge" and "--dry-run" in args:
    print((Path({str(FIX)!r}) / "mo-purge.stdout.sample").read_text()); sys.exit(0)
if args and args[0] == "installer" and "--dry-run" in args:
    print((Path({str(FIX)!r}) / "mo-installer.stdout.sample").read_text()); sys.exit(2)
print("unexpected args", args, file=sys.stderr); sys.exit(9)
""")
            fake_mo.chmod(0o755)
            fake_scour = bin_dir / "scour"
            fake_scour.write_text(f"""#!/usr/bin/env python3
import os, sys
from pathlib import Path
args = sys.argv[1:]
with open({str(log)!r}, "a") as fh:
    fh.write("scour " + " ".join(args) + "\\n")
if args == ["--version"]:
    if not (os.environ.get("MOLE_TEST_NO_AUTH") == "1"
            and os.environ.get("NO_COLOR") == "1"
            and os.environ.get("TERM") == "dumb"
            and "mo-parity-shim-" in os.environ.get("PATH", "")):
        print("unsandboxed preflight", file=sys.stderr); sys.exit(98)
    print("scour 0.0-fake"); sys.exit(0)
print((Path({str(FIX)!r}) / "scour.json.sample").read_text()); sys.exit(0)
""")
            fake_scour.chmod(0o755)
            fake_gh = bin_dir / "gh"
            fake_gh.write_text("#!/bin/sh\necho '[]'\nexit 0\n")
            fake_gh.chmod(0o755)
            raw = td_p / "raw"
            env = os.environ.copy()
            env["HOME"] = str(home)
            env["PATH"] = f"{bin_dir}:{env.get('PATH', '')}"
            proc = subprocess.run(
                [sys.executable, str(HERE / "mo_parity.py"), "collect",
                 "--out", str(raw), "--mo-bin", str(fake_mo),
                 "--scour-bin", str(fake_scour), "--max-load", "1000000"],
                capture_output=True, text=True, env=env, timeout=60,
            )
            self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
            meta = json.loads((raw / "meta.json").read_text())
            names = [c["name"] for c in meta["commands"]]
            self.assertEqual(names, ["mo clean", "mo purge", "mo installer", "scour"])
            # timestamps ordered and non-overlapping start/end values recorded
            for c in meta["commands"]:
                self.assertIn("start_utc", c)
                self.assertIn("load_after", c)
                self.assertFalse(c["timed_out"])
            # exact dry-run argv, no apply / yes / permanent anywhere
            for c in meta["commands"]:
                joined = " ".join(c["argv"])
                self.assertNotIn("--apply", joined)
                self.assertNotIn("--yes", joined)
                self.assertNotIn("--permanent", joined)
            self.assertIn("--dry-run", meta["commands"][0]["argv"])
            self.assertIn("--dry-run", meta["commands"][1]["argv"])
            self.assertIn("--dry-run", meta["commands"][2]["argv"])
            self.assertEqual(meta["commands"][3]["argv"][1:4],
                             ["clean", "--json", "--include-global-caches"])
            # mo's preview file restored
            self.assertEqual(preview.read_text(), "ORIGINAL PREVIEW\n")
            self.assertTrue(meta["mo_clean_list"]["restored"])
            self.assertIn("residual_risk", meta["mo_clean_list"])
            self.assertTrue((raw / mp.RAW_FILES["mo_clean_list"]).is_file())
            # original preview backup is on disk in the raw dir for crash recovery
            self.assertEqual((raw / mp.RAW_FILES["mo_clean_list_original"]).read_text(),
                             "ORIGINAL PREVIEW\n")
            self.assertEqual(meta["mo_clean_list"]["backup_file"],
                             str((raw / mp.RAW_FILES["mo_clean_list_original"]).resolve()))
            self.assertTrue((raw / mp.RAW_FILES["scour_stdout"]).is_file())
            self.assertEqual(meta.get("blocked_credential_helper_calls", []), [])
            # scour invocation included the mo purge root
            scour_inv = [l for l in log.read_text().splitlines() if l.startswith("scour clean")]
            self.assertEqual(len(scour_inv), 1)
            root_real = os.path.realpath(str(home / "Developer"))
            self.assertIn(root_real, scour_inv[0])
            self.assertTrue(scour_inv[0].endswith("--root " + root_real))
            # ordering in single log: all three mo dry runs before scour
            lines = log.read_text().splitlines()
            idx = [i for i, l in enumerate(lines)
                   if (l.startswith("mo ") and "--dry-run" in l)
                   or l.startswith("scour clean")]
            self.assertEqual(len(idx), 4, lines)
            for i, label in zip(idx, ["mo clean", "mo purge", "mo installer", "scour clean"]):
                self.assertTrue(lines[i].startswith(label), lines[i])

    def test_collect_sigterm_restores_preview_list(self):
        import signal
        import subprocess
        import time

        with tempfile.TemporaryDirectory(prefix="mo-parity-sigterm-") as td:
            td_p = Path(td)
            home = td_p / "home"
            (home / ".config/mole").mkdir(parents=True)
            (home / "Developer").mkdir(parents=True)
            preview = home / ".config/mole/clean-list.txt"
            preview.write_text("ORIGINAL\n")
            bin_dir = td_p / "bin"
            bin_dir.mkdir()
            fake_mo = bin_dir / "mo"
            fake_mo.write_text(f"""#!/usr/bin/env python3
import os, sys, time
from pathlib import Path
args = sys.argv[1:]
if args in (["--version"], ["--help"]):
    print("Mole version 0.0-fake" if args == ["--version"] else "help"); sys.exit(0)
if len(args) == 2 and args[1] == "--help":
    print("  * " + str(Path(os.environ["HOME"]) / "Developer")); sys.exit(0)
if args and args[0] == "clean" and "--dry-run" in args:
    p = Path(os.environ["HOME"]) / ".config/mole/clean-list.txt"
    p.write_text("OVERWRITTEN BY MO\\n")
    time.sleep(30); sys.exit(0)
sys.exit(1)
""")
            fake_mo.chmod(0o755)
            fake_scour = bin_dir / "scour"
            fake_scour.write_text("#!/bin/sh\necho 'scour 0.0-fake'\n")
            fake_scour.chmod(0o755)
            fake_gh = bin_dir / "gh"
            fake_gh.write_text("#!/bin/sh\necho '[]'\nexit 0\n")
            fake_gh.chmod(0o755)
            raw = td_p / "raw"
            env = os.environ.copy()
            env["HOME"] = str(home)
            env["PATH"] = f"{bin_dir}:{env.get('PATH', '')}"
            proc = subprocess.Popen(
                [sys.executable, str(HERE / "mo_parity.py"), "collect",
                 "--out", str(raw), "--mo-bin", str(fake_mo),
                 "--scour-bin", str(fake_scour), "--max-load", "1000000"],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env,
            )
            deadline = time.time() + 10
            while time.time() < deadline:
                if preview.exists() and "OVERWRITTEN" in preview.read_text():
                    break
                time.sleep(0.05)
            self.assertIn("OVERWRITTEN", preview.read_text())
            proc.send_signal(signal.SIGTERM)
            proc.wait(timeout=15)
            self.assertNotEqual(proc.returncode, 0)
            self.assertEqual(preview.read_text(), "ORIGINAL\n")
            # original preserved on disk in the raws for SIGKILL/crash recovery
            self.assertEqual((raw / mp.RAW_FILES["mo_clean_list_original"]).read_text(),
                             "ORIGINAL\n")


if __name__ == "__main__":
    unittest.main(verbosity=2)
