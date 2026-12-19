#!/usr/bin/env python3
"""Head-to-head dry-run comparison harness: Mole (`mo`) vs scour.

SAFETY CONTRACT (do not weaken):
  * Only `mo clean --dry-run`, `mo purge --dry-run`, `mo installer --dry-run`
    and `scour clean --json` (WITHOUT `--apply`) are ever constructed here.
  * `assert_safe_argv()` refuses any argv containing apply/confirm flags and
    requires the dry-run flags; there is no generic "run this command" mode.
  * Child processes get stdin=/dev/null, a hard timeout, NO_COLOR=1 and
    MOLE_TEST_NO_AUTH=1, and a temporary PATH shim that blocks `sudo` and
    `osascript` (credential prompts abort instead of appearing).
  * Raw stdout/stderr, mo's preview list and metadata containing personal paths
    go to an untracked directory (default bench/results/...). Only the
    redacted report is intended for a PR.

Subcommands:
  collect  Run mo dry-runs FIRST, then scour dry-run immediately after.
  report   Parse collected raw files and emit a redacted markdown scorecard
           (plus a local-only details markdown next to the raw data).

Usage:
  python3 bench/mo-parity/mo_parity.py collect \
      --out bench/results/mo-parity-$(date -u +%Y%m%dT%H%M%SZ) \
      [--scour-bin implementations/swift-cpp/.build/release/scour] \
      [--max-load 25] [--timeout 600] [--categories cat1,cat2] [--force]

  python3 bench/mo-parity/mo_parity.py report \
      --raw bench/results/mo-parity-20261217T210000Z \
      --out bench/mo-parity/REPORT.md
"""
from __future__ import annotations

import argparse
import dataclasses
import datetime as _dt
import json
import os
import platform
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Dict, Iterable, List, Optional, Sequence, Tuple

REPO_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_SCOUR_BIN = REPO_ROOT / "implementations/swift-cpp/.build/release/scour"
RAW_FILES = {
    "mo_clean_stdout": "mo-clean.stdout.txt",
    "mo_clean_stderr": "mo-clean.stderr.txt",
    "mo_clean_list": "mo-clean-list.txt",
    "mo_clean_list_original": "mo-clean-list.original.txt",
    "mo_purge_stdout": "mo-purge.stdout.txt",
    "mo_purge_stderr": "mo-purge.stderr.txt",
    "mo_purge_list": "mo-purge-export-list.txt",
    "mo_installer_stdout": "mo-installer.stdout.txt",
    "mo_installer_stderr": "mo-installer.stderr.txt",
    "scour_stdout": "scour.json",
    "scour_stderr": "scour.stderr.txt",
    "mo_help": "mo-help.txt",
    "mo_version": "mo-version.txt",
    "scour_version": "scour-version.txt",
}
ANSI_RE = re.compile(r"\x1b(?:\[[0-?]*[ -/]*[@-~]|\][^\x07]*(?:\x07|\x1b\\)|[()][A-Za-z0-9]|[=>])")
SIZE_RE = re.compile(r"^([0-9]+(?:\.[0-9]+)?)\s*(B|KB|MB|GB|TB)$", re.IGNORECASE)

# Categories known at the launch of this harness (base v1 + PR #17 v1.1).
BASE_CATEGORIES = [
    "derived-data", "xcresult", "swift-build", "rust-target", "node-modules",
    "next-build", "git-worktree", "scratch-clone", "homebrew-cache",
    "cargo-cache", "npm-cache", "pnpm-store", "python-cache",
]
V11_CATEGORIES = {
    "simulator", "xctest-device", "device-support", "gradle-cache",
    "maven-cache", "bun-cache", "library-caches", "library-logs",
}
ALL_KNOWN_CATEGORIES = set(BASE_CATEGORIES) | V11_CATEGORIES | {
    "ios-backup", "time-machine-snapshot", "browser-cache", "installer",
    "trash", "orphan-leftover",
}
CATEGORY_ORDER = BASE_CATEGORIES + [
    "simulator", "xctest-device", "device-support", "gradle-cache",
    "maven-cache", "bun-cache", "library-caches", "library-logs",
    "ios-backup", "time-machine-snapshot", "browser-cache", "trash",
    "installer", "orphan-leftover", "app-caches", "system-caches",
    "other/out-of-scope",
]

TRASH_REASON = "behavior: Trash default-on in mo; scour never defaults to Trash"


# ---------------------------------------------------------------------------
# Parsing helpers
# ---------------------------------------------------------------------------

def strip_ansi(text: str) -> str:
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    return ANSI_RE.sub("", text)


def clean_stdout(text: str) -> List[str]:
    """Strip ANSI and carriage-return spinner redraws, return lines."""
    text = strip_ansi(text)
    lines: List[str] = []
    for line in text.split("\n"):
        # Some spinner output uses bare \r before ANSI stripping; keep the tail.
        if "\r" in line:
            line = line.split("\r")[-1]
        lines.append(line.rstrip())
    return lines


def parse_human_size(human: Optional[str]) -> Optional[int]:
    """Parse mo's bytes_to_human output (base-10 units) to an approximate byte count."""
    if human is None:
        return None
    h = human.strip().replace(" ", "")
    m = SIZE_RE.match(h)
    if not m:
        return None
    value = float(m.group(1))
    unit = m.group(2).upper()
    mult = {"B": 1, "KB": 1_000, "MB": 1_000_000,
            "GB": 1_000_000_000, "TB": 1_000_000_000_000}[unit]
    return int(round(value * mult))


def expand_tilde(path: Optional[str], home: Optional[str] = None) -> Optional[str]:
    if path is None:
        return None
    p = path.strip()
    if p == "~" or p.startswith("~/"):
        base = (home or os.path.expanduser("~")).rstrip("/")
        p = base + p[1:]
    return p


def normalize_path(path: Optional[str], home: Optional[str] = None) -> Optional[str]:
    p = expand_tilde(path, home)
    if p is None:
        return None
    p = p.strip()
    if not p:
        return None
    p = re.sub(r"/+$", "", p)
    if not p:
        p = "/"
    if p.startswith("/private/tmp/"):
        p = "/tmp/" + p[len("/private/tmp/"):]
    if p.startswith("/private/var/"):
        p = "/var/" + p[len("/private/var/"):]
    return p


def basename(path: Optional[str]) -> str:
    if not path:
        return ""
    return path.rstrip("/").rsplit("/", 1)[-1]


@dataclasses.dataclass
class MoItem:
    origin: str                 # mo-clean | mo-purge | mo-installer
    section: str
    path: Optional[str]
    bytes: Optional[int] = None
    human: Optional[str] = None
    nested_count: int = 1
    covered_by: Optional[str] = None
    unknown_size: bool = False
    name: Optional[str] = None  # installer rows lack a full path in non-TTY output
    source: Optional[str] = None


@dataclasses.dataclass
class ScourItem:
    path: str
    category: str
    bytes: int
    safe: bool
    reason: str
    scope: str = ""
    age_days: int = -1
    file_count: int = 0
    contained_by: Optional[str] = None
    prune_only: bool = False


def parse_mo_clean_preview(text: str, home: Optional[str] = None) -> List[MoItem]:
    """Parse ~/.config/mole/clean-list.txt written by `mo clean --dry-run`."""
    items: List[MoItem] = []
    section = "clean"
    for raw in strip_ansi(text).split("\n"):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        m = re.match(r"^===\s*(.+?)\s*===$", line)
        if m:
            section = m.group(1).strip()
            continue
        if "  # " not in line:
            continue
        path, meta = line.split("  # ", 1)
        path = normalize_path(path.strip(), home) or ""
        if not path:
            continue
        meta = meta.strip()
        covered_by: Optional[str] = None
        m = re.search(r",\s*counted under\s+(.+)$", meta)
        if m:
            covered_by = normalize_path(m.group(1).strip())
            meta = meta[:m.start()].rstrip()
        nested = 1
        m = re.search(r",\s*(\d+)\s+items?$", meta)
        if m and not m.group(0).startswith(", size"):
            nested = int(m.group(1))
            meta = meta[:m.start()].rstrip()
        unknown = False
        human: Optional[str] = None
        size_bytes: Optional[int] = None
        if meta.lower() in ("size unknown", "unknown"):
            unknown = True
        else:
            token = meta.split(",", 1)[0].strip()
            human = token
            size_bytes = parse_human_size(token)
            if size_bytes is None:
                unknown = True
        items.append(MoItem(
            origin="mo-clean", section=section, path=path,
            bytes=size_bytes, human=human, nested_count=nested,
            covered_by=covered_by, unknown_size=unknown,
        ))
    return items


_DRY_RUN_LINE_RE = re.compile(
    r"\[DRY RUN\]\s+(.+?),\s*([0-9]+(?:\.[0-9]+)?\s*(?:B|KB|MB|GB|TB))\s*$",
    re.IGNORECASE,
)


def parse_mo_purge_stdout(text: str, home: Optional[str] = None) -> List[MoItem]:
    """Parse `[DRY RUN] <path>, <size>` lines from `mo purge --dry-run`."""
    items: List[MoItem] = []
    section = "Project artifacts (mo purge)"
    for line in clean_stdout(text):
        m = _DRY_RUN_LINE_RE.search(line)
        if not m:
            continue
        path = normalize_path(m.group(1).strip(), home) or m.group(1).strip()
        human = m.group(2).strip()
        items.append(MoItem(
            origin="mo-purge", section=section, path=path,
            bytes=parse_human_size(human), human=human,
        ))
    return items


_INSTALLER_ROW_RE = re.compile(
    r"^\s{2}(.+?)\s+([0-9]+(?:\.[0-9]+)?\s*(?:B|KB|MB|GB|TB))\s+\|\s+(.+?)\s*$",
    re.IGNORECASE,
)


def parse_mo_installer_stdout(text: str) -> List[MoItem]:
    """Parse `mo installer --dry-run` non-TTY rows: `  name  size | source`."""
    items: List[MoItem] = []
    for line in clean_stdout(text):
        m = _INSTALLER_ROW_RE.match(line)
        if not m:
            continue
        name = m.group(1).strip()
        human = m.group(2).strip()
        source = m.group(3).strip()
        items.append(MoItem(
            origin="mo-installer", section="Installers (mo installer)",
            path=None, name=name, bytes=parse_human_size(human), human=human,
            source=source,
        ))
    return items


def parse_scour_json(text: str) -> dict:
    data = json.loads(text)
    if not isinstance(data, dict) or data.get("schema_version") != 1:
        raise ValueError("unsupported scour JSON (expected schema_version 1)")
    return data


def scour_items_from_json(data: dict) -> List[ScourItem]:
    out: List[ScourItem] = []
    for raw in data.get("items", []):
        out.append(ScourItem(
            path=normalize_path(raw.get("path", "")) or "",
            category=str(raw.get("category", "unknown")),
            bytes=int(raw.get("bytes", 0)),
            safe=bool(raw.get("safe", False)),
            reason=str(raw.get("reason", "")),
            scope=str(raw.get("scope", "")),
            age_days=int(raw.get("age_days", -1)),
            file_count=int(raw.get("file_count", 0)),
            contained_by=normalize_path(raw.get("contained_by")),
            prune_only=bool(raw.get("prune_only", False)),
        ))
    return out


# ---------------------------------------------------------------------------
# Collection (mo dry-runs first, scour dry-run immediately after)
# ---------------------------------------------------------------------------

def utc_now() -> str:
    return _dt.datetime.now(_dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def extract_mo_version(text: str) -> Optional[str]:
    """mo --version starts with a blank line; pick the actual version line."""
    for line in (text or "").splitlines():
        s = line.strip()
        if s.lower().startswith("mole version"):
            return s
    for line in (text or "").splitlines():
        s = line.strip()
        if s:
            return s
    return None


def load_avg() -> List[float]:
    try:
        return [round(x, 2) for x in os.getloadavg()]
    except OSError:
        return []


def disk_free_bytes(path: str = "/") -> Optional[int]:
    try:
        r = subprocess.run(["/bin/df", "-Pk", path], capture_output=True,
                           text=True, timeout=10)
        lines = [l for l in r.stdout.splitlines() if l.strip()]
        if len(lines) >= 2:
            cols = lines[-1].split()
            if len(cols) >= 4 and cols[3].isdigit():
                return int(cols[3]) * 1024
    except Exception:
        pass
    return None


def run_text(argv: Sequence[str], timeout: int = 15, env: Optional[dict] = None) -> Tuple[int, str, str]:
    try:
        r = subprocess.run(list(argv), capture_output=True, text=True,
                           timeout=timeout, stdin=subprocess.DEVNULL, env=env)
        return r.returncode, r.stdout, r.stderr
    except (OSError, subprocess.TimeoutExpired) as e:
        return 127, "", str(e)


def discover_mo_purge_roots(mo_bin: str, home: Path, env: Optional[dict] = None) -> List[str]:
    """mo purge search roots: configured purge_paths if present, else help defaults."""
    roots: List[str] = []
    cfg = home / ".config/mole/purge_paths"
    if cfg.is_file():
        try:
            for line in cfg.read_text(errors="replace").splitlines():
                s = line.strip()
                if not s or s.startswith("#"):
                    continue
                s = os.path.expanduser(s)
                if os.path.isdir(s):
                    roots.append(os.path.realpath(s))
        except OSError:
            pass
    if roots:
        # de-dup preserving order
        seen = set()
        return [r for r in roots if not (r in seen or seen.add(r))]
    rc, out, _ = run_text([mo_bin, "purge", "--help"], timeout=15, env=env)
    if rc == 0:
        for line in out.splitlines():
            m = re.match(r"^\s*\*\s+(/\S.*?)\s*$", line)
            if m:
                p = os.path.expanduser(m.group(1))
                if os.path.isdir(p):
                    roots.append(os.path.realpath(p))
    seen = set()
    return [r for r in roots if not (r in seen or seen.add(r))]


def merged_pr_state(limit: int = 50) -> dict:
    """Lightweight gh query used to label the merged set at run time."""
    out: dict = {"queried_at_utc": utc_now(), "available": False,
                 "merged": [], "open": [], "prs": []}
    try:
        r = subprocess.run(
            ["gh", "pr", "list", "--state", "all", "--limit", str(limit),
             "--json", "number,state,title,mergedAt,updatedAt"],
            capture_output=True, text=True, timeout=30,
            stdin=subprocess.DEVNULL, cwd=str(REPO_ROOT),
        )
        if r.returncode != 0:
            out["error"] = r.stderr.strip()[:300]
            return out
        prs = json.loads(r.stdout)
        out["available"] = True
        out["prs"] = prs
        out["merged"] = sorted(p["number"] for p in prs if p.get("state") == "MERGED")
        out["open"] = sorted(p["number"] for p in prs if p.get("state") == "OPEN")
    except Exception as e:
        out["error"] = str(e)[:300]
    return out


def assert_safe_argv(name: str, argv: Sequence[str]) -> None:
    """Hard safety gate: allow ONLY the exact dry-run argv shapes we construct.

    Fail-closed allowlist: executable basename must be mo/scour, the
    subcommand must match, `--flag=value` is parsed by its flag name, short
    forms and unknown flags are rejected, and positional arguments are
    refused. There is no generic shell mode.
    """
    argv = list(argv)
    if not argv:
        raise RuntimeError(f"refusing empty argv for {name}")
    exe = os.path.basename(argv[0])

    if name in ("mo clean", "mo purge", "mo installer"):
        expected = name.split(" ", 1)[1]
        if exe != "mo":
            raise RuntimeError(f"refusing {name}: executable must be mo, got {argv[0]}")
        if len(argv) < 2 or argv[1] != expected:
            raise RuntimeError(f"refusing {name}: expected subcommand {expected}")
        rest = argv[2:]
        for a in rest:
            if a != "--dry-run":
                raise RuntimeError(f"refusing unapproved mo argument in {name}: {a}")
        if "--dry-run" not in rest:
            raise RuntimeError(f"refusing {name}: --dry-run missing")
        return

    if name == "scour":
        if exe != "scour":
            raise RuntimeError(f"refusing scour: executable must be scour, got {argv[0]}")
        if len(argv) < 2 or argv[1] not in ("clean", "scan"):
            raise RuntimeError("refusing non-scan/clean scour command")
        allowed = {"--json", "--include-global-caches", "--category", "--root"}
        forbidden = {"--apply", "--yes", "--permanent", "--with-data", "--selection-file",
                     "--path", "--older-than", "--fresh-build-days", "--progress"}
        i = 2
        while i < len(argv):
            a = argv[i]
            if not a.startswith("-"):
                raise RuntimeError(f"refusing positional argument in scour argv: {a}")
            flag = a.split("=", 1)[0]
            if flag in forbidden:
                raise RuntimeError(f"refusing forbidden argument in scour: {a}")
            if flag not in allowed:
                raise RuntimeError(f"refusing unapproved scour argument: {a}")
            if "=" in a:
                if flag not in ("--category", "--root") or not a.split("=", 1)[1]:
                    raise RuntimeError(f"refusing unexpected '=' form in scour argv: {a}")
                i += 1
                continue
            if flag in ("--category", "--root"):
                if i + 1 >= len(argv) or argv[i + 1].startswith("-") or argv[i + 1] == "":
                    raise RuntimeError(f"missing value for {flag} in scour argv")
                i += 2
                continue
            i += 1
        if "--json" not in argv:
            raise RuntimeError("scour command must request --json")
        return

    raise RuntimeError(f"refusing unknown command name: {name}")


def _write_shims(shim_dir: Path) -> None:
    shim_dir.mkdir(parents=True, exist_ok=True)
    log = shim_dir / "blocked-commands.log"
    for tool in ("sudo", "osascript"):
        script = shim_dir / tool
        script.write_text(
            "#!/bin/sh\n"
            f"printf 'blocked %s %s\\n' '{tool}' \"$*\" >> '{log}'\n"
            "echo 'mo-parity harness: interactive credential helper blocked' >&2\n"
            "exit 1\n"
        )
        script.chmod(0o755)
    log.touch()


def _run_capture(argv: List[str], out_path: Path, err_path: Path, timeout: int,
                 env: dict, cwd: Path) -> dict:
    start_wall = utc_now()
    start_mono = time.monotonic()
    timed_out = False
    returncode = None
    with open(out_path, "wb") as out_f, open(err_path, "wb") as err_f:
        proc = subprocess.Popen(
            argv, stdin=subprocess.DEVNULL, stdout=out_f, stderr=err_f,
            env=env, cwd=str(cwd), start_new_session=True,
        )
        try:
            returncode = proc.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            timed_out = True
            try:
                os.killpg(proc.pid, signal.SIGTERM)
                proc.wait(timeout=5)
            except Exception:
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                except Exception:
                    pass
                try:
                    proc.wait(timeout=5)
                except Exception:
                    pass
            returncode = 124
        except BaseException:
            # Ctrl-C / SIGTERM / SIGHUP while waiting: never leave the child
            # scanning in its own session; kill the process group, then let
            # the caller's finally restore mo's preview list.
            try:
                os.killpg(proc.pid, signal.SIGTERM)
                proc.wait(timeout=5)
            except Exception:
                try:
                    os.killpg(proc.pid, signal.SIGKILL)
                except Exception:
                    pass
                try:
                    proc.wait(timeout=5)
                except Exception:
                    pass
            raise
    duration = round(time.monotonic() - start_mono, 3)
    return {
        "start_utc": start_wall,
        "end_utc": utc_now(),
        "duration_s": duration,
        "returncode": returncode,
        "timed_out": timed_out,
        "timeout_s": timeout,
    }


def cmd_collect(args: argparse.Namespace) -> int:
    out_dir = Path(args.out).resolve()
    if out_dir.exists() and any(out_dir.iterdir()) and not args.force:
        print(f"error: raw output dir not empty: {out_dir} (use --force)", file=sys.stderr)
        return 2
    out_dir.mkdir(parents=True, exist_ok=True)

    mo_bin = shutil.which(args.mo_bin) if not os.path.isabs(args.mo_bin) else args.mo_bin
    if not mo_bin or not os.access(mo_bin, os.X_OK):
        print("error: mo not found/executable; NOT installing it (needs Will). "
              "Pass --mo-bin if installed elsewhere.", file=sys.stderr)
        return 2
    scour_bin = str(Path(args.scour_bin).resolve())
    if not os.access(scour_bin, os.X_OK):
        print(f"error: scour binary not executable: {scour_bin}\n"
              "build it first (serialized with /tmp/scour-build.lock)", file=sys.stderr)
        return 2

    categories = [c.strip() for c in (args.categories or "").split(",") if c.strip()]
    unknown_categories = [c for c in categories if c not in ALL_KNOWN_CATEGORIES]
    if unknown_categories:
        print(f"error: unknown category id(s): {', '.join(unknown_categories)}", file=sys.stderr)
        return 2

    la = load_avg()
    if la and la[0] > args.max_load and not args.force:
        print(f"error: load gate closed: 1-min load {la[0]} > {args.max_load}; "
              "wait for a calmer window (or pass --force and label timing invalid)",
              file=sys.stderr)
        return 3

    home = Path.home()
    shim_dir = Path(tempfile.mkdtemp(prefix="mo-parity-shim-"))
    _write_shims(shim_dir)
    env = os.environ.copy()
    env["PATH"] = f"{shim_dir}:{env.get('PATH', '/usr/bin:/bin')}"
    env["NO_COLOR"] = "1"
    env["TERM"] = "dumb"
    env["MOLE_TEST_NO_AUTH"] = "1"
    env.pop("MOLE_DRY_RUN", None)
    env.pop("MOLE_PURGE_YES", None)

    meta: dict = {
        "schema_version": 1,
        "collected_at_utc": utc_now(),
        "host": {
            "macos": platform.mac_ver()[0] or platform.platform(),
            "arch": platform.machine(),
            "python": platform.python_version(),
            "home": str(home),
            "load_before": la,
            "disk_free_before_bytes": disk_free_bytes("/"),
        },
        "mo": {"bin": mo_bin, "version": None, "help_flags": {}},
        "scour": {"bin": scour_bin, "version": None, "git_head": None,
                  "git_branch": None, "git_dirty": None},
        "environment": {
            "NO_COLOR": "1", "TERM": "dumb", "MOLE_TEST_NO_AUTH": "1",
            "stdin": "/dev/null",
            "sudo_and_osascript": "blocked via PATH shim",
            "dry_run_only": True,
        },
        "safety": {"apply_used": False, "deletions": 0, "uninstaller": "excluded by design"},
        "load_gate": {"max_load_1min": args.max_load, "closed": False,
                      "load_before": la},
        "commands": [],
        "commands_display": [],
        "merged_prs_start": merged_pr_state(),
        "mo_clean_list": {},
        "aborted": None,
    }

    # Preflight metadata (help/version only; no scans, no sudo). These run
    # with the SAME sandboxed env as the main commands (PATH shim blocking
    # sudo/osascript, NO_COLOR, TERM, MOLE_TEST_NO_AUTH, stdin /dev/null).
    rc, ver, verr = run_text([mo_bin, "--version"], timeout=15, env=env)
    (out_dir / RAW_FILES["mo_version"]).write_text(ver + (("\n[stderr]\n" + verr) if verr else ""))
    meta["mo"]["version"] = extract_mo_version(ver + "\n" + verr)
    _, help_out, _ = run_text([mo_bin, "--help"], timeout=15, env=env)
    (out_dir / RAW_FILES["mo_help"]).write_text(help_out)
    for sub in ("clean", "purge", "installer"):
        rc, out, _ = run_text([mo_bin, sub, "--help"], timeout=15, env=env)
        meta["mo"]["help_flags"][sub] = {
            "returncode": rc,
            "has_dry_run": "--dry-run" in out,
            "help": out,
        }
    rc, sver, sverr = run_text([scour_bin, "--version"], timeout=15, env=env)
    (out_dir / RAW_FILES["scour_version"]).write_text(sver + (("\n[stderr]\n" + sverr) if sverr else ""))
    meta["scour"]["version"] = sver.strip() or None
    for key, gargs in (("git_head", ["git", "rev-parse", "HEAD"]),
                       ("git_branch", ["git", "rev-parse", "--abbrev-ref", "HEAD"]),
                       ("git_dirty", ["git", "status", "--porcelain"])):
        rc, out, _ = run_text(gargs, timeout=10, env=env)
        meta["scour"][key] = out.strip() if rc == 0 else None

    mo_roots = discover_mo_purge_roots(mo_bin, home, env=env)
    meta["mo_purge_roots_count"] = len(mo_roots)
    meta["mo_purge_roots"] = mo_roots  # raw/local only

    # Back up mo's preview list (mo clean/purge write it even in dry-run).
    # The original is also saved on disk in the untracked raw dir so even a
    # hard crash (SIGKILL/power loss, where finally cannot run) leaves a
    # manual-restore copy; SIGINT/SIGTERM/SIGHUP are handled and restore via
    # finally. Nothing can protect against SIGKILL before this copy exists.
    preview_path = home / ".config/mole/clean-list.txt"
    preview_existed = preview_path.is_file()
    preview_backup = preview_path.read_bytes() if preview_existed else None
    backup_file = out_dir / RAW_FILES["mo_clean_list_original"]
    if preview_backup is not None:
        backup_file.write_bytes(preview_backup)
        try:
            os.chmod(backup_file, 0o600)
        except OSError:
            pass
    meta["mo_clean_list"] = {
        "path": str(preview_path),
        "existed_before": preview_existed,
        "backup_file": str(backup_file) if preview_backup is not None else None,
        "restored": False,
        "residual_risk": "SIGKILL/power loss during the mo run can leave mo's preview list overwritten; original copy is in backup_file for manual restore.",
    }

    mo_commands: List[Tuple[str, List[str], dict]] = [
        ("mo clean", [mo_bin, "clean", "--dry-run"], {
            "stdout": RAW_FILES["mo_clean_stdout"],
            "stderr": RAW_FILES["mo_clean_stderr"],
            "preview": RAW_FILES["mo_clean_list"],
        }),
        ("mo purge", [mo_bin, "purge", "--dry-run"], {
            "stdout": RAW_FILES["mo_purge_stdout"],
            "stderr": RAW_FILES["mo_purge_stderr"],
            "preview": RAW_FILES["mo_purge_list"],
        }),
        ("mo installer", [mo_bin, "installer", "--dry-run"], {
            "stdout": RAW_FILES["mo_installer_stdout"],
            "stderr": RAW_FILES["mo_installer_stderr"],
        }),
    ]
    scour_argv = [scour_bin, "clean", "--json", "--include-global-caches"]
    if categories:
        scour_argv += ["--category", ",".join(categories)]
    for root in mo_roots:
        scour_argv += ["--root", root]
    scour_display = "scour clean --json --include-global-caches"
    if categories:
        scour_display += " --category <" + ",".join(categories) + ">"
    scour_display += f" --root <each existing mo purge root: {len(mo_roots)} roots>"

    display_map = {
        "mo clean": "mo clean --dry-run",
        "mo purge": "mo purge --dry-run",
        "mo installer": "mo installer --dry-run",
        "scour": scour_display,
    }

    sig_prev: Dict[int, object] = {}

    def _interrupt_handler(signum, _frame):
        raise KeyboardInterrupt(f"terminated by signal {signum}")

    for _sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        try:
            sig_prev[_sig] = signal.signal(_sig, _interrupt_handler)
        except (ValueError, OSError):
            pass

    try:
        for name, argv, files in mo_commands:
            assert_safe_argv(name, argv)
            record = {
                "name": name,
                "argv": argv,
                "display": display_map[name],
                "stdout_file": files["stdout"],
                "stderr_file": files["stderr"],
                "load_before": load_avg(),
                "disk_free_before_bytes": disk_free_bytes("/"),
            }
            result = _run_capture(argv, out_dir / files["stdout"],
                                  out_dir / files["stderr"], args.timeout, env, REPO_ROOT)
            record.update(result)
            record["load_after"] = load_avg()
            record["disk_free_after_bytes"] = disk_free_bytes("/")
            if "preview" in files:
                preview_bytes = preview_path.read_bytes() if preview_path.is_file() else None
                if preview_bytes is not None:
                    (out_dir / files["preview"]).write_bytes(preview_bytes)
                    record["preview_file"] = files["preview"]
                    record["preview_bytes"] = len(preview_bytes)
                else:
                    record["preview_file"] = None
                    record["preview_bytes"] = 0
            meta["commands"].append(record)
            meta["commands_display"].append(display_map[name])
            if result["timed_out"]:
                meta["aborted"] = f"{name} timed out after {args.timeout}s"
                break

        if not meta["aborted"]:
            assert_safe_argv("scour", scour_argv)
            record = {
                "name": "scour",
                "argv": scour_argv,
                "display": display_map["scour"],
                "stdout_file": RAW_FILES["scour_stdout"],
                "stderr_file": RAW_FILES["scour_stderr"],
                "load_before": load_avg(),
                "disk_free_before_bytes": disk_free_bytes("/"),
            }
            result = _run_capture(scour_argv, out_dir / RAW_FILES["scour_stdout"],
                                  out_dir / RAW_FILES["scour_stderr"], args.timeout,
                                  env, REPO_ROOT)
            record.update(result)
            record["load_after"] = load_avg()
            record["disk_free_after_bytes"] = disk_free_bytes("/")
            meta["commands"].append(record)
            meta["commands_display"].append(display_map["scour"])
        else:
            meta["commands_display"].append(scour_display + " (NOT RUN: previous command timed out)")
    finally:
        # Restore user's pre-existing preview list (or remove one we created).
        try:
            if preview_existed and preview_backup is not None:
                preview_path.parent.mkdir(parents=True, exist_ok=True)
                preview_path.write_bytes(preview_backup)
                meta["mo_clean_list"]["restored"] = True
            elif not preview_existed and preview_path.exists():
                preview_path.unlink()
                meta["mo_clean_list"]["restored"] = True
            else:
                meta["mo_clean_list"]["restored"] = True
        except OSError as e:
            meta["mo_clean_list"]["restore_error"] = str(e)
        blocked = shim_dir / "blocked-commands.log"
        if blocked.is_file():
            meta["blocked_credential_helper_calls"] = blocked.read_text(errors="replace").splitlines()
        shutil.rmtree(shim_dir, ignore_errors=True)
        for _sig, _prev in sig_prev.items():
            try:
                signal.signal(_sig, _prev)
            except (ValueError, OSError):
                pass

    meta["merged_prs_end"] = merged_pr_state()
    meta["host"]["load_after"] = load_avg()
    meta["host"]["disk_free_after_bytes"] = disk_free_bytes("/")
    meta["finished_at_utc"] = utc_now()
    (out_dir / "meta.json").write_text(json.dumps(meta, indent=2) + "\n")
    print(f"raw output: {out_dir}")
    if meta["aborted"]:
        print(f"aborted: {meta['aborted']}", file=sys.stderr)
        return 4
    return 0


# ---------------------------------------------------------------------------
# Comparison / classification
# ---------------------------------------------------------------------------

def fmt_bytes(n: Optional[int]) -> str:
    if n is None:
        return "—"
    if n == 0:
        return "0 B"
    sign = "-" if n < 0 else ""
    n = abs(n)
    for unit, div in (("TB", 1_000_000_000_000), ("GB", 1_000_000_000),
                      ("MB", 1_000_000), ("KB", 1_000)):
        if n >= div:
            return f"{sign}{n / div:.2f} {unit}"
    return f"{sign}{n} B"


def infer_category(path: Optional[str], section: str = "",
                   origin: str = "") -> str:
    if not path:
        if origin == "mo-installer":
            return "installer"
        return "other/out-of-scope"
    p = (normalize_path(path) or "").rstrip("/")
    name = basename(p)
    sec = section.lower()
    low = p.lower()
    if "/.trash/" in low or p.endswith("/.Trash") or "trash" in sec:
        return "trash"
    if "/timemachinesnapshots/" in low or "time machine" in sec:
        return "time-machine-snapshot"
    if "/library/application support/mobilesync/backup" in low:
        return "ios-backup"
    if low.startswith(("/library/", "/system/", "/private/var/")):
        return "system-caches"
    if "/library/developer/xcode/deriveddata/" in low:
        return "derived-data"
    if name.endswith(".xcresult"):
        return "xcresult"
    if name == ".build":
        return "swift-build"
    if name == "target":
        return "rust-target"
    if name == "node_modules":
        return "node-modules"
    if name == ".next":
        return "next-build"
    for prefix in (
        "/library/caches/com.apple.safari",
        "/library/caches/google/chrome",
        "/library/caches/firefox",
        "/library/caches/arc",
        "/library/caches/company.thebrowser.browser",
    ):
        if prefix in low:
            return "browser-cache"
    if "/library/caches/homebrew" in low:
        return "homebrew-cache"
    if "/.cargo/registry/cache" in low or "/.cargo/git/checkouts" in low:
        return "cargo-cache"
    if "/.npm/_cacache" in low or low.endswith("/.npm"):
        return "npm-cache"
    if "/pnpm/store" in low or "/.pnpm-store" in low:
        return "pnpm-store"
    if "/.cache/uv" in low or "/library/caches/pip" in low:
        return "python-cache"
    if "/.gradle/caches" in low:
        return "gradle-cache"
    if "/.m2/repository" in low:
        return "maven-cache"
    if "/.bun/install/cache" in low:
        return "bun-cache"
    if "/coresimulator/devices/" in low:
        return "simulator"
    if "xctestdevices" in low:
        return "xctest-device"
    if "/devicesupport/" in low:
        return "device-support"
    if "/library/logs/" in low:
        return "library-logs"
    if low.startswith("/library/caches/"):
        return "system-caches"
    if "/library/caches/" in low:
        return "library-caches"
    if re.search(r"\.(dmg|pkg|iso|xip|zip)$", name, re.IGNORECASE):
        return "installer"
    if ("/library/application support/" in low or "/library/containers/" in low
            or "/library/group containers/" in low or "/library/preferences/" in low
            or "/library/launchagents/" in low):
        return "orphan-leftover"
    if low.startswith("/library/") or low.startswith("/system/") or low.startswith("/private/var/"):
        return "system-caches"
    return "other/out-of-scope"


def under_path(path: str, parent: str) -> bool:
    p = normalize_path(path) or ""
    a = normalize_path(parent) or ""
    return p == a or p.startswith(a.rstrip("/") + "/")


def inside_scour_scope(path: str, roots: Sequence[str], home: str) -> bool:
    for r in roots:
        if under_path(path, r):
            return True
    global_rel = [
        "Library/Developer/Xcode/DerivedData", "Library/Caches/Homebrew",
        ".cargo/registry/cache", ".cargo/git/checkouts", ".npm/_cacache",
        "Library/pnpm/store", ".cache/uv", "Library/Caches/pip",
        ".gradle/caches", ".m2/repository", ".bun/install/cache",
        "Library/Caches", "Library/Logs",
        "Library/Application Support", "Library/Preferences",
        "Library/Containers", "Library/LaunchAgents",
        "Library/Developer/CoreSimulator", "Library/Developer/Xcode/iOS DeviceSupport",
    ]
    for rel in global_rel:
        if under_path(path, os.path.join(home, rel)):
            return True
    return False


def classify_mo_only(item: MoItem, merged: Sequence[int], roots: Sequence[str],
                     home: str) -> str:
    path = item.path
    expected = infer_category(path, item.section, item.origin)
    if expected == "trash":
        return TRASH_REASON
    if expected == "installer":
        if 20 not in merged:
            return "missing-category: installer leftovers (PR #20 not merged)"
        if path is None:
            return "candidate-gap: installer name-only row in supported category"
        if inside_scour_scope(path, roots, home) or (
                home and any(under_path(path, os.path.join(home, rel))
                             for rel in ("Downloads", "Desktop"))):
            return "candidate-gap: installer leftovers in supported category (guard/age/scope difference)"
        return "outside-scour-roots: installer (mo scanned a location scour was not given)"
    if path is None:
        return "out-of-scope: mo installer row not matchable to a path"
    low = path.lower()
    if low.startswith("/library/") or low.startswith("/system/") or low.startswith("/private/var/"):
        return "system-scope-needs-sudo (mo skips in no-sudo non-interactive dry-run)"
    if expected in V11_CATEGORIES:
        if 17 not in merged:
            return f"missing-category: {expected} (PR #17 not merged)"
        if inside_scour_scope(path, roots, home):
            return f"scour-not-listed: {expected} inside scour scope (opt-in category merged; direct-child-only/guard difference)"
        return f"outside-scour-roots: {expected} (mo scanned a root scour was not given)"
    if expected == "browser-cache":
        if 20 not in merged:
            return "out-of-scope: app/browser caches (PR #20 not merged)"
        return "mo-more-aggressive: app/browser cache (scour browser-cache is enumerated cache dirs only; running-app/age guards)"
    if expected == "library-caches":
        if 17 not in merged:
            return "missing-category: library-caches (PR #17 not merged)"
        if inside_scour_scope(path, roots, home):
            return "mo-more-aggressive: per-app library cache (scour library-caches is direct-child-only and guards running/age)"
        return "outside-scour-roots: library-caches (mo scanned a root scour was not given)"
    if expected == "app-caches":
        if 20 not in merged:
            return "out-of-scope: app/browser caches (PR #20 not merged)"
        return "mo-more-aggressive: app/browser cache (scour library-caches guards running/age)"
    if expected == "orphan-leftover":
        if 24 not in merged:
            return "out-of-scope: orphan app leftovers (PR #24 not merged)"
        return "mo-more-aggressive: app support/cache leftovers (scour orphan-leftover is direct-children-only, ownership-matched and fail-closed)"
    if expected in BASE_CATEGORIES or expected in ("ios-backup", "time-machine-snapshot"):
        if expected == "ios-backup" and not inside_scour_scope(path, roots, home):
            return "outside-scour-roots: ios-backup (mo scanned a location scour was not given)"
        if expected == "time-machine-snapshot":
            return "mo-more-aggressive: Time Machine snapshots (report-only in scour; never deleted)"
        if inside_scour_scope(path, roots, home):
            return f"scour-not-listed: {expected} inside scour scope (candidate gap or guard/age difference)"
        return f"outside-scour-roots: {expected} (mo scanned a root scour was not given)"
    if item.origin == "mo-purge":
        artifact = basename(path)
        labels = {
            "Pods": "Pods", "venv": "Python venv", "dist": "dist/",
            "build": "build/", "__pycache__": "Python __pycache__",
            ".expo": ".expo", ".gradle": "project .gradle",
            ".pytest_cache": ".pytest_cache",
        }
        kind = labels.get(artifact, "project artifact")
        return f"mo-more-aggressive: mo-purge artifact type not covered by scour ({kind})"
    if "/clang/modulecache" in low:
        return "out-of-scope: Clang module cache in temp (mo general cleanup; no scour category)"
    if low.startswith("/applications/") and ".app/" in low:
        return "out-of-scope: old app bundle versions in /Applications (scour never modifies app bundles)"
    if "/.bundle/cache/" in low:
        return "out-of-scope: Ruby Bundler cache (mo general cleanup; no scour category)"
    if "/.cache/opencode/" in low:
        return "out-of-scope: OpenCode cache (mo general cleanup; no scour category)"
    if "/.gem/" in low:
        return "out-of-scope: Ruby gem cache (mo general cleanup; no scour category)"
    if "/__pycache__/" in low or basename(path) == "__pycache__":
        return "out-of-scope: Python __pycache__ under project paths (mo general cleanup; no scour category)"
    return "out-of-scope: mo general cleanup (no scour equivalent)"


def classify_scour_only(item: ScourItem, merged: Sequence[int]) -> str:
    if not item.safe:
        reason = (item.reason or "unsafe").replace("\n", " ")
        return f"scour-lists-unsafe: mo did not list/propose it ({reason})"
    if item.category in V11_CATEGORIES:
        return f"mo-scope-narrower: scour opt-in category {item.category} not reported by mo dry-runs"
    return f"mo-scope-narrower: scour covers {item.category}, mo dry-runs did not report this path"


@dataclasses.dataclass
class Match:
    mo: MoItem
    scour: List[ScourItem]
    kind: str  # exact | scour-ancestor | mo-ancestor | basename

    @property
    def all_safe(self) -> bool:
        return bool(self.scour) and all(s.safe for s in self.scour)

    @property
    def category(self) -> str:
        cats = {s.category for s in self.scour}
        return self.scour[0].category if len(cats) == 1 else "mixed"


def build_comparison(mo_items: List[MoItem], scour_data: dict,
                     merged: Sequence[int], home: str = "") -> dict:
    scour_items = scour_items_from_json(scour_data)
    primary = [s for s in scour_items if not s.contained_by]
    contained = [s for s in scour_items if s.contained_by]
    active_mo = [m for m in mo_items if not m.covered_by]
    contained_mo = [m for m in mo_items if m.covered_by]

    used = set()
    matches: List[Match] = []
    mo_only: List[MoItem] = []
    by_path: Dict[str, List[int]] = {}
    for i, s in enumerate(primary):
        by_path.setdefault(s.path, []).append(i)

    for m in active_mo:
        matched = False
        if m.path:
            p = normalize_path(m.path, home) or ""
            exact = [i for i in by_path.get(p, []) if i not in used]
            if exact:
                i = exact[0]
                used.add(i)
                matches.append(Match(m, [primary[i]], "exact"))
                matched = True
            else:
                # scour item is ancestor of mo path. One scour ancestor can
                # cover several mo descendant rows (e.g. mo lists individual
                # files beneath a directory scour reports once), so reuse is
                # allowed for ancestors; only exact paths are one-to-one.
                anc = [i for i, s in enumerate(primary)
                       if under_path(p, s.path) and p != s.path]
                if anc:
                    i = max(anc, key=lambda k: len(primary[k].path))
                    used.add(i)
                    matches.append(Match(m, [primary[i]], "scour-ancestor"))
                    matched = True
                else:
                    # mo item is ancestor of one or more scour items
                    desc = [i for i, s in enumerate(primary)
                            if i not in used and under_path(s.path, p) and s.path != p]
                    if desc:
                        for i in desc:
                            used.add(i)
                        matches.append(Match(m, [primary[i] for i in desc], "mo-ancestor"))
                        matched = True
        elif m.name:
            cands = [i for i, s in enumerate(primary)
                     if i not in used and basename(s.path) == m.name]
            if cands:
                i = cands[0]
                used.add(i)
                matches.append(Match(m, [primary[i]], "basename"))
                matched = True
        if not matched:
            mo_only.append(m)

    scour_only = [s for i, s in enumerate(primary) if i not in used]

    roots = scour_data.get("roots", [])
    mo_only_typed = [(m, classify_mo_only(m, merged, roots, home)) for m in mo_only]
    scour_only_typed = [(s, classify_scour_only(s, merged)) for s in scour_only]

    summary = scour_data.get("summary", {}) or {}
    mo_known_bytes = sum((m.bytes or 0) for m in active_mo if not m.unknown_size)
    mo_unknown = sum(1 for m in active_mo if m.unknown_size or m.bytes is None)
    matched_mo_items = [mt for mt in matches]
    matched_mo_bytes = sum((mt.mo.bytes or 0) for mt in matched_mo_items if not mt.mo.unknown_size)
    matched_safe = [mt for mt in matched_mo_items if mt.all_safe]
    matched_refused = [mt for mt in matched_mo_items if not mt.all_safe]
    matched_safe_bytes = sum((mt.mo.bytes or 0) for mt in matched_safe if not mt.mo.unknown_size)
    matched_refused_bytes = sum((mt.mo.bytes or 0) for mt in matched_refused if not mt.mo.unknown_size)
    matched_scour_ids = {id(s) for mt in matches for s in mt.scour}
    matched_scour_safe_bytes = sum(s.bytes for s in primary
                                   if id(s) in matched_scour_ids and s.safe)
    matched_scour_refused_bytes = sum(s.bytes for s in primary
                                      if id(s) in matched_scour_ids and not s.safe)

    rows: Dict[str, dict] = {}

    def row(cat: str) -> dict:
        return rows.setdefault(cat, {
            "category": cat, "mo_items": 0, "mo_bytes": 0, "mo_unknown": 0,
            "scour_items": 0, "scour_bytes": 0, "scour_safe_bytes": 0,
            "scour_unsafe_bytes": 0, "matched_items": 0,
            "matched_safe_items": 0, "matched_refused_items": 0,
            "matched_mo_bytes": 0, "mo_only_items": 0, "mo_only_bytes": 0,
            "mo_only_unknown": 0, "scour_only_safe_items": 0,
            "scour_only_safe_bytes": 0, "scour_only_unsafe_items": 0,
        })

    match_by_mo_id = {id(mt.mo): mt for mt in matches}
    for m in active_mo:
        mt = match_by_mo_id.get(id(m))
        cat = mt.category if mt else infer_category(m.path, m.section, m.origin)
        r = row(cat)
        r["mo_items"] += 1
        if m.unknown_size or m.bytes is None:
            r["mo_unknown"] += 1
        else:
            r["mo_bytes"] += m.bytes
        if mt:
            r["matched_items"] += 1
            if mt.all_safe:
                r["matched_safe_items"] += 1
            else:
                r["matched_refused_items"] += 1
            r["matched_mo_bytes"] += (mt.mo.bytes or 0) if not mt.mo.unknown_size else 0
        else:
            r["mo_only_items"] += 1
            if m.unknown_size or m.bytes is None:
                r["mo_only_unknown"] += 1
            else:
                r["mo_only_bytes"] += m.bytes

    for s in primary:
        r = row(s.category)
        r["scour_items"] += 1
        r["scour_bytes"] += s.bytes
        if s.safe:
            r["scour_safe_bytes"] += s.bytes
        else:
            r["scour_unsafe_bytes"] += s.bytes
        if id(s) not in matched_scour_ids:
            if s.safe:
                r["scour_only_safe_items"] += 1
                r["scour_only_safe_bytes"] += s.bytes
            else:
                r["scour_only_unsafe_items"] += 1

    reason_groups: Dict[str, dict] = {}
    for m, reason in mo_only_typed:
        g = reason_groups.setdefault(reason, {"items": 0, "bytes": 0, "unknown": 0})
        g["items"] += 1
        if m.unknown_size or m.bytes is None:
            g["unknown"] += 1
        else:
            g["bytes"] += m.bytes
    scour_only_groups: Dict[str, dict] = {}
    for s, reason in scour_only_typed:
        g = scour_only_groups.setdefault(reason, {"items": 0, "bytes": 0})
        g["items"] += 1
        g["bytes"] += s.bytes

    by_cat_merged = {}
    for r in rows.values():
        by_cat_merged[r["category"]] = r

    return {
        "mo_items_all": mo_items,
        "mo_items_active": active_mo,
        "mo_items_contained": contained_mo,
        "mo_known_bytes": mo_known_bytes,
        "mo_unknown_count": mo_unknown,
        "mo_by_origin": {
            o: {
                "items": sum(1 for m in active_mo if m.origin == o),
                "bytes": sum((m.bytes or 0) for m in active_mo if m.origin == o and not m.unknown_size),
                "unknown": sum(1 for m in active_mo if m.origin == o and (m.unknown_size or m.bytes is None)),
            } for o in sorted({m.origin for m in active_mo})
        },
        "scour_summary": summary,
        "scour_items_all": scour_items,
        "scour_primary": primary,
        "scour_contained": contained,
        "matches": matches,
        "mo_only": mo_only_typed,
        "scour_only": scour_only_typed,
        "reason_groups": reason_groups,
        "scour_only_groups": scour_only_groups,
        "rows": by_cat_merged,
        "headline": {
            "mo_items": len(active_mo),
            "mo_known_bytes": mo_known_bytes,
            "mo_unknown": mo_unknown,
            "mo_contained_items": len(contained_mo),
            "scour_items": len(primary),
            "scour_contained_items": len(contained),
            "scour_total_bytes": int(summary.get("total_bytes", sum(s.bytes for s in primary))),
            "scour_reclaimable_bytes": int(summary.get("reclaimable_bytes",
                                                       sum(s.bytes for s in primary if s.safe))),
            "scour_skipped_bytes": int(summary.get("skipped_bytes",
                                                   sum(s.bytes for s in primary if not s.safe))),
            "matched_items": len(matched_mo_items),
            "matched_safe_items": len(matched_safe),
            "matched_refused_items": len(matched_refused),
            "matched_mo_bytes": matched_mo_bytes,
            "matched_safe_mo_bytes": matched_safe_bytes,
            "matched_refused_mo_bytes": matched_refused_bytes,
            "matched_scour_safe_bytes": matched_scour_safe_bytes,
            "matched_scour_refused_bytes": matched_scour_refused_bytes,
            "mo_only_items": len(mo_only),
            "mo_only_bytes": sum((m.bytes or 0) for m, _ in mo_only_typed if not m.unknown_size),
            "mo_only_unknown": sum(1 for m, _ in mo_only_typed if m.unknown_size or m.bytes is None),
            "scour_only_items": len(scour_only),
            "scour_only_safe_items": sum(1 for s in scour_only if s.safe),
            "scour_only_safe_bytes": sum(s.bytes for s in scour_only if s.safe),
            "scour_only_unsafe_items": sum(1 for s in scour_only if not s.safe),
        },
    }


# ---------------------------------------------------------------------------
# Report rendering (redacted by default; local details stay untracked)
# ---------------------------------------------------------------------------

def load_raw_collection(raw_dir: Path) -> Tuple[dict, List[MoItem], Optional[dict], dict]:
    meta_path = raw_dir / "meta.json"
    if not meta_path.is_file():
        raise FileNotFoundError(f"missing {meta_path}")
    meta = json.loads(meta_path.read_text())
    home = meta.get("host", {}).get("home")
    if not meta.get("mo", {}).get("version"):
        ver_path = raw_dir / RAW_FILES["mo_version"]
        if ver_path.is_file():
            version = extract_mo_version(ver_path.read_text(errors="replace"))
            if version:
                meta.setdefault("mo", {})["version"] = version
    mo_items: List[MoItem] = []
    clean_list = raw_dir / RAW_FILES["mo_clean_list"]
    if clean_list.is_file():
        mo_items += parse_mo_clean_preview(clean_list.read_text(errors="replace"), home=home)
    purge_path = raw_dir / RAW_FILES["mo_purge_stdout"]
    if purge_path.is_file():
        mo_items += parse_mo_purge_stdout(purge_path.read_text(errors="replace"), home=home)
    inst_path = raw_dir / RAW_FILES["mo_installer_stdout"]
    if inst_path.is_file():
        mo_items += parse_mo_installer_stdout(inst_path.read_text(errors="replace"))
    scour_path = raw_dir / RAW_FILES["scour_stdout"]
    scour_data = None
    scour_error = None
    if scour_path.is_file() and scour_path.stat().st_size > 0:
        try:
            scour_data = parse_scour_json(scour_path.read_text(errors="replace"))
        except Exception as e:
            scour_error = str(e)
    return meta, mo_items, scour_data, {"scour_error": scour_error}


def merged_from_meta(meta: dict, override: Optional[Sequence[int]] = None) -> List[int]:
    if override:
        return sorted(int(x) for x in override)
    end = meta.get("merged_prs_end") or {}
    if end.get("available"):
        return [n for n in end.get("merged", []) if 15 <= n <= 24]
    start = meta.get("merged_prs_start") or {}
    return [n for n in start.get("merged", []) if 15 <= n <= 24]


def pr_state_lines(meta: dict) -> List[str]:
    state = meta.get("merged_prs_end") or meta.get("merged_prs_start") or {}
    if not state.get("available"):
        return ["- PR state unavailable from `gh pr list` at run time."]
    merged = [n for n in state.get("merged", []) if 15 <= n <= 24]
    opened = [n for n in state.get("open", []) if 15 <= n <= 24]
    lines = [f"- Queried: {state.get('queried_at_utc', 'unknown')} (UTC)"]
    lines.append(f"- Merged in #15–#24: {', '.join(f'#{n}' for n in merged) if merged else 'none'}")
    lines.append(f"- Still open in #15–#24: {', '.join(f'#{n}' for n in opened) if opened else 'none'}")
    return lines


_ABS_PATH_RE = re.compile(r'(?<![\w.])/(?:Users|private|tmp|var|opt|Applications|Library|System|Volumes)/[^\s;,")\]]*')
_BUNDLE_RE = re.compile(r"\b(?:com|org|net|io|dev|co|app)\.[A-Za-z0-9_.-]+")
_UUID_RE = re.compile(r"\b[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}\b")


def redact_text(text: Optional[str], home: Optional[str] = None) -> str:
    """Scrub personal paths/usernames/identifiers from free-text reasons."""
    if text is None:
        return ""
    s = str(text)
    s = _UUID_RE.sub("<redacted-id>", s)
    s = _ABS_PATH_RE.sub("<path>", s)
    if home:
        s = s.replace(home.rstrip("/"), "<path>")
    s = re.sub(r"~/(?:[^\s;,\")\]]*)", "<path>", s)
    s = re.sub(r"app appears to be running \((?:[^()]|\([^()]*\))*\)", "app appears to be running", s)
    s = re.sub(r"newest DeviceSupport version \((?:[^()]|\([^()]*\))*\)", "newest DeviceSupport version", s)
    s = re.sub(r"system/Apple-owned data \((?:[^()]|\([^()]*\))*\)", "system/Apple-owned data", s)
    s = re.sub(r"runtime \S+ has a booted device", "runtime <redacted-runtime> has a booted device", s)
    s = re.sub(r"simulator state is Booted for \S+", "simulator state is Booted", s)
    s = _BUNDLE_RE.sub("<redacted-id>", s)
    if home:
        user = os.path.basename(home.rstrip("/"))
        if user and len(user) >= 3:
            s = re.sub(r"(?i)\b" + re.escape(user) + r"\b", "<user>", s)
    return s


def redacted_mo_context(m: MoItem) -> str:
    """Coarse, privacy-safe descriptor for a mo item (no filenames/projects)."""
    if m.origin == "mo-purge":
        b = basename(m.path or "")
        known = {
            "Pods": "Pods", "venv": "Python venv", "dist": "dist/",
            "build": "build/", "__pycache__": "Python __pycache__",
            ".expo": ".expo", ".gradle": "project .gradle",
            ".pytest_cache": ".pytest_cache",
        }
        return "mo purge: " + known.get(b, "project artifact")
    if m.origin == "mo-installer":
        return "mo installer: " + infer_category(m.path, m.section, m.origin)
    p = normalize_path(m.path) or ""
    low = p.lower()
    if "/clang/modulecache" in low:
        return "mo clean: Clang module cache (temp)"
    if low.startswith("/applications/") and ".app/" in low:
        return "mo clean: old app bundle version (out-of-scope)"
    if "/.bundle/cache/" in low:
        return "mo clean: Ruby Bundler cache"
    if "/.cache/opencode/" in low:
        return "mo clean: OpenCode cache"
    if "/.gem/" in low:
        return "mo clean: Ruby gem cache"
    if m.section:
        return "mo clean: " + m.section
    return "mo clean: general"


def render_report(meta: dict, comp: dict, merged: List[int],
                  redacted: bool = True) -> str:
    h = comp["headline"]
    host = meta.get("host", {})
    home = host.get("home")

    def clean(text: Optional[str]) -> str:
        return redact_text(text, home) if redacted else (text or "")

    lines: List[str] = []
    mode_note = "redacted" if redacted else "LOCAL DETAILS (contains personal paths — never commit)"
    lines.append(f"# Mole vs scour head-to-head dry-run scorecard ({mode_note})")
    lines.append("")
    collected = meta.get("collected_at_utc", "unknown")
    finished = meta.get("finished_at_utc", "unknown")
    lines.append(f"- Collected (UTC): {collected} → {finished}")
    lines.append(f"- Host: macOS {host.get('macos', '?')} / {host.get('arch', '?')}")
    lines.append(f"- mo: {meta.get('mo', {}).get('version') or 'unknown'}")
    sv = meta.get("scour", {})
    if sv.get("engine_source"):
        src_note = f"(engine source {sv['engine_source']}"
        if sv.get("git_head") and sv["git_head"] not in str(sv["engine_source"]):
            src_note += f"; harness HEAD {sv['git_head']}"
        src_note += ")"
    else:
        src_note = f"(git {sv.get('git_head') or '?'})"
    lines.append(f"- scour: {sv.get('version') or 'unknown'} {src_note}")
    if not redacted:
        lines.append(f"- HOME: {host.get('home', '?')}")
        lines.append(f"- scour binary: {meta.get('scour', {}).get('bin')}")
    loads = host.get("load_before", [])
    loads_after = host.get("load_after", [])
    lines.append(f"- Load 1/5/15 min: before {loads} → after {loads_after}")
    load_max_during = host.get("load_max_during_1min")
    if load_max_during is not None:
        lines.append(f"- 1-min load during run (sampled max): {load_max_during}")
    before_free = host.get("disk_free_before_bytes")
    after_free = host.get("disk_free_after_bytes")
    lines.append(f"- Disk free on /: before {fmt_bytes(before_free)} → after {fmt_bytes(after_free)}")
    lines.append(f"- Merged PRs at run time (#15–#24): "
                 f"{', '.join(f'#{n}' for n in merged) if merged else 'none'}")
    lines.append(f"- Environment: dry-run only; no `--apply`; no deletions; uninstaller excluded; "
                 f"stdin /dev/null; `NO_COLOR=1`, `MOLE_TEST_NO_AUTH=1`; sudo/osascript blocked.")
    lines.append("")
    timing_caveat = host.get("timing_caveat")
    if timing_caveat:
        lines.append(f"> **Timing caveat:** {timing_caveat} "
                     "Timings are NOT a performance benchmark.")
        lines.append("")
    elif loads and loads[0] >= 25:
        lines.append(f"> **Load warning:** 1-min load was {loads[0]} at start. "
                     "Timings below are NOT a performance benchmark.")
        lines.append("")
    lines.append("## Commands used")
    lines.append("")
    for cmd in meta.get("commands_display", []):
        lines.append(f"- `{clean(cmd)}`")
    lines.append("")

    commands = meta.get("commands") or []
    if commands:
        lines.append("## Command runs (redacted)")
        lines.append("")
        lines.append("| Command | Start (UTC) | End (UTC) | Duration s | rc | Timeout | "
                     "Load before 1/5/15 | Load during 1-min min–max | Load after 1/5/15 | "
                     "Disk free before | Disk free after |")
        lines.append("|---|---|---|---:|---:|---|---|---|---|---|---|")
        for c in commands:
            disp = clean(c.get("display") or c.get("name") or "?")
            lb = c.get("load_before") or []
            la = c.get("load_after") or []
            def fmt3(v: list) -> str:
                return "/".join(str(x) for x in v[:3]) if v else "—"
            dmin = c.get("load_during_min_1min")
            dmax = c.get("load_during_max_1min")
            dur = c.get("duration_s")
            dur_s = f"{dur}" if dur is not None else "—"
            lines.append(
                f"| `{disp}` | {c.get('start_utc', '—')} | {c.get('end_utc', '—')} | "
                f"{dur_s} | {c.get('returncode', '—')} | {c.get('timed_out', False)} | "
                f"{fmt3(lb)} | {dmin if dmin is not None else '—'}–{dmax if dmax is not None else '—'} | "
                f"{fmt3(la)} | {fmt_bytes(c.get('disk_free_before_bytes'))} | "
                f"{fmt_bytes(c.get('disk_free_after_bytes'))} |")
        lines.append("")

    if meta.get("run_notes"):
        lines.append("## Run notes")
        lines.append("")
        for note in meta["run_notes"]:
            lines.append(f"- {clean(str(note))}")
        lines.append("")
    if meta.get("attempt_history"):
        lines.append("## Attempt history")
        lines.append("")
        for note in meta["attempt_history"]:
            lines.append(f"- {clean(str(note))}")
        lines.append("")

    lines.append("## Run state / PR state")
    lines.append("")
    lines.extend(pr_state_lines(meta))
    if meta.get("aborted"):
        lines.append(f"- **ABORTED:** {meta['aborted']}")
    blocked = meta.get("blocked_credential_helper_calls") or []
    lines.append(f"- Credential helper calls blocked: {len(blocked)}")
    lines.append("")

    lines.append("## Headline scorecard")
    lines.append("")
    lines.append("| Metric | Items | Bytes |")
    lines.append("|---|---:|---:|")
    lines.append(f"| mo dry-run proposed (clean + purge + installer, non-contained rows) "
                 f"| {h['mo_items']} | {fmt_bytes(h['mo_known_bytes'])} |")
    lines.append(f"| mo items with unknown size | {h['mo_unknown']} | — |")
    for origin, st in sorted(comp["mo_by_origin"].items()):
        lines.append(f"| — {origin} | {st['items']} | {fmt_bytes(st['bytes'])} |")
    lines.append(f"| mo preview rows counted under an ancestor | {h['mo_contained_items']} | — |")
    lines.append(f"| scour total listed (non-contained) | {h['scour_items']} | {fmt_bytes(h['scour_total_bytes'])} |")
    lines.append(f"| scour reclaimable (`safe: true`) | — | {fmt_bytes(h['scour_reclaimable_bytes'])} |")
    lines.append(f"| scour skipped (`safe: false`) | — | {fmt_bytes(h['scour_skipped_bytes'])} |")
    lines.append(f"| scour nested/contained rows | {h['scour_contained_items']} | — |")
    lines.append("")
    lines.append("| Overlap / gap | Items | Bytes |")
    lines.append("|---|---:|---:|")
    lines.append(f"| Matched paths (exact/ancestor/basename) | {h['matched_items']} | {fmt_bytes(h['matched_mo_bytes'])} (mo) |")
    lines.append(f"| — matched and scour-safe | {h['matched_safe_items']} | {fmt_bytes(h['matched_safe_mo_bytes'])} (mo) / {fmt_bytes(h['matched_scour_safe_bytes'])} (scour) |")
    lines.append(f"| — matched but scour-refused (unsafe) | {h['matched_refused_items']} | {fmt_bytes(h['matched_refused_mo_bytes'])} (mo) / {fmt_bytes(h['matched_scour_refused_bytes'])} (scour) |")
    lines.append(f"| mo-only (not matched to any scour item) | {h['mo_only_items']} | {fmt_bytes(h['mo_only_bytes'])} |")
    lines.append(f"| — mo-only unknown size | {h['mo_only_unknown']} | — |")
    lines.append(f"| scour-only listed, safe | {h['scour_only_safe_items']} | {fmt_bytes(h['scour_only_safe_bytes'])} |")
    lines.append(f"| scour-only listed, unsafe | {h['scour_only_unsafe_items']} | — |")
    lines.append("")
    denom = h["mo_known_bytes"] or 1
    lines.append(f"- Share of mo proposed bytes matched by scour paths: "
                 f"{(100.0 * h['matched_mo_bytes'] / denom):.1f}% "
                 f"(safe overlap {100.0 * h['matched_safe_mo_bytes'] / denom:.1f}%)")
    lines.append("")

    lines.append("## Category breakdown")
    lines.append("")
    lines.append("| Category | mo items | mo bytes | scour items | scour safe bytes | matched | matched safe | matched refused | mo-only | mo-only bytes | scour-only safe | scour-only safe bytes |")
    lines.append("|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
    order = {c: i for i, c in enumerate(CATEGORY_ORDER)}
    for cat in sorted(comp["rows"], key=lambda c: (order.get(c, 999), c)):
        r = comp["rows"][cat]
        lines.append(
            f"| {cat} | {r['mo_items']} | {fmt_bytes(r['mo_bytes'])} | "
            f"{r['scour_items']} | {fmt_bytes(r['scour_safe_bytes'])} | "
            f"{r['matched_items']} | {r['matched_safe_items']} | "
            f"{r['matched_refused_items']} | {r['mo_only_items']} | "
            f"{fmt_bytes(r['mo_only_bytes'])} | {r['scour_only_safe_items']} | "
            f"{fmt_bytes(r['scour_only_safe_bytes'])} |"
        )
    lines.append("")

    def merged_groups(groups: Dict[str, dict], unknown_key: bool) -> List[Tuple[str, dict]]:
        agg: Dict[str, dict] = {}
        for reason, g in groups.items():
            key = clean(reason)
            a = agg.setdefault(key, {"items": 0, "bytes": 0, "unknown": 0})
            a["items"] += g.get("items", 0)
            a["bytes"] += g.get("bytes", 0)
            a["unknown"] += g.get("unknown", 0) if unknown_key else 0
        return sorted(agg.items(), key=lambda kv: (-kv[1]["bytes"], kv[0]))

    lines.append("## Why mo-only items differ (grouped)")
    lines.append("")
    if comp["reason_groups"]:
        lines.append("| Reason group | Items | Bytes | Unknown |")
        lines.append("|---|---:|---:|---:|")
        for reason, g in merged_groups(comp["reason_groups"], unknown_key=True):
            lines.append(f"| {reason} | {g['items']} | {fmt_bytes(g['bytes'])} | {g['unknown']} |")
    else:
        lines.append("- No mo-only items.")
    lines.append("")
    lines.append("## Why scour-only items differ (grouped)")
    lines.append("")
    if comp["scour_only_groups"]:
        lines.append("| Reason group | Items | Bytes |")
        lines.append("|---|---:|---:|")
        for reason, g in merged_groups(comp["scour_only_groups"], unknown_key=False):
            lines.append(f"| {reason} | {g['items']} | {fmt_bytes(g['bytes'])} |")
    else:
        lines.append("- No scour-only items.")
    lines.append("")

    lines.append("## Matched items refused by scour (correct refusals)")
    lines.append("")
    if comp["matches"]:
        refused = [mt for mt in comp["matches"] if not mt.all_safe]
        if refused:
            agg: Dict[Tuple[str, str], dict] = {}
            for mt in refused:
                reason = clean("; ".join(s.reason for s in mt.scour if not s.safe))
                key = (mt.category, reason)
                a = agg.setdefault(key, {"items": 0, "bytes": 0})
                a["items"] += 1
                a["bytes"] += (mt.mo.bytes or 0) if not mt.mo.unknown_size else 0
            lines.append("| Category | Correct refusal reason | Items | mo bytes |")
            lines.append("|---|---|---:|---:|")
            for (cat, reason), a in sorted(agg.items(), key=lambda kv: (-kv[1]["bytes"], kv[0])):
                lines.append(f"| {cat} | {reason} | {a['items']} | {fmt_bytes(a['bytes'])} |")
        else:
            lines.append("- None.")
    else:
        lines.append("- None.")
    lines.append("")

    lines.append("## Concrete gap / coverage difference list (ranked by bytes)")
    lines.append("")
    gap_groups: Dict[Tuple[str, str], dict] = {}
    for (m, reason) in comp["mo_only"]:
        if reason.startswith(("scour-not-listed:", "candidate-gap:", "missing-category:",
                              "mo-more-aggressive:")):
            cat = infer_category(m.path, m.section, m.origin)
            key = (cat, clean(reason))
            a = gap_groups.setdefault(key, {"items": 0, "bytes": 0, "largest": 0})
            a["items"] += 1
            b = (m.bytes or 0) if not (m.unknown_size or m.bytes is None) else 0
            a["bytes"] += b
            a["largest"] = max(a["largest"], b)
    if gap_groups:
        lines.append("| Category | Classification | Items | Bytes | Largest item |")
        lines.append("|---|---|---:|---:|---:|")
        for (cat, reason), a in sorted(gap_groups.items(), key=lambda kv: (-kv[1]["bytes"], kv[0])):
            lines.append(f"| {cat} | {reason} | {a['items']} | {fmt_bytes(a['bytes'])} | "
                         f"{fmt_bytes(a['largest'])} |")
        lines.append("")
        lines.append("- `scour-not-listed` / `candidate-gap` / `missing-category` rows are follow-up "
                     "gap candidates in supported categories; `mo-more-aggressive` rows are broader mo "
                     "scope/age/guard differences, not necessarily scour bugs.")
    else:
        lines.append("- No mo-only items fell into supported scour categories.")
    lines.append("")

    lines.append("## Top mo-only items (redacted)")
    lines.append("")
    if comp["mo_only"]:
        lines.append("| Category | Kind (redacted) | Size (mo) | Origin | Classification |")
        lines.append("|---|---|---:|---|---|")
        for m, reason in sorted(comp["mo_only"], key=lambda x: -(x[0].bytes or 0))[:12]:
            cat = infer_category(m.path, m.section, m.origin)
            lines.append(f"| {cat} | {redacted_mo_context(m)} | {fmt_bytes(m.bytes)} | "
                         f"{m.origin} | {clean(reason)} |")
    else:
        lines.append("- None.")
    lines.append("")

    lines.append("## Top scour-only items (redacted)")
    lines.append("")
    if comp["scour_only"]:
        lines.append("| Category | Safe | Size (scour) | Reason |")
        lines.append("|---|---|---:|---|")
        for s, _reason in sorted(comp["scour_only"], key=lambda x: -x[0].bytes)[:12]:
            lines.append(f"| {s.category} | {s.safe} | {fmt_bytes(s.bytes)} | {clean(s.reason)} |")
    else:
        lines.append("- None.")
    lines.append("")

    lines.append("## Behavior differences (not gaps)")
    lines.append("")
    lines.append("- mo clean defaults to moving files to Trash; scour never defaults to Trash "
                 "(deletion only via `clean --apply` or explicit selection).")
    lines.append("- mo `clean` also covers general macOS/app caches, logs, system caches (needs sudo), "
                 "browser caches and orphan app leftovers; scour is an opinionated developer-artifact cleaner "
                 "plus opt-in dev caches with fail-closed guards.")
    lines.append("- mo `uninstall` was not run (excluded by design).")
    lines.append("- scour reports allocated bytes (`safe` / `reason` per item); mo preview sizes are "
                 "human-rounded base-10 all-items figures, so byte comparisons are approximate.")
    lines.append("- mo dry-run with `MOLE_TEST_NO_AUTH=1` does not preview sudo-only system caches.")
    lines.append("")
    lines.append("## Caveats")
    lines.append("")
    lines.append("- Dry-run scans are IO-heavy; machine load was recorded before/during/after "
                 "when available. Do not read durations as a performance benchmark when load was busy.")
    lines.append("- Raw outputs and the local details file contain personal paths and are kept "
                 "untracked under the raw output directory, never committed.")
    lines.append("- Only repository-appropriate aggregate summaries appear in this redacted report.")
    lines.append("")
    return "\n".join(lines)


def _item_label(m: MoItem, redacted: bool) -> str:
    if redacted:
        cat = infer_category(m.path, m.section, m.origin)
        kind = "installer" if m.origin == "mo-installer" else cat
        size = "unknown size" if (m.unknown_size or m.bytes is None) else fmt_bytes(m.bytes)
        return f"<redacted {kind}, {size}>"
    label = m.path if m.path else f"{m.name or '?'} ({m.source or '?'})"
    if m.covered_by:
        label += f" [counted under {m.covered_by}]"
    return f"`{label}`"


def render_local_details(meta: dict, comp: dict, merged: List[int]) -> str:
    lines = [render_report(meta, comp, merged, redacted=False)]
    lines.append("## Local detail: mo-only items")
    lines.append("")
    if comp["mo_only"]:
        lines.append("| Path / name | Origin | Section | mo bytes | Classification |")
        lines.append("|---|---|---|---:|---|")
        for m, reason in sorted(comp["mo_only"], key=lambda x: -(x[0].bytes or 0)):
            label = m.path or f"{m.name} [{m.source or '?'}]"
            lines.append(f"| `{label}` | {m.origin} | {m.section} | {fmt_bytes(m.bytes)} | {reason} |")
    else:
        lines.append("- None.")
    lines.append("")
    lines.append("## Local detail: scour-only items")
    lines.append("")
    if comp["scour_only"]:
        lines.append("| Path | Category | Bytes | Safe | Age (d) | Reason | Classification |")
        lines.append("|---|---|---:|---|---:|---|---|")
        for s, reason in comp["scour_only"]:
            lines.append(f"| `{s.path}` | {s.category} | {s.bytes} | {s.safe} | "
                         f"{s.age_days} | {s.reason} | {reason} |")
    else:
        lines.append("- None.")
    lines.append("")
    lines.append("## Local detail: matched items")
    lines.append("")
    if comp["matches"]:
        lines.append("| mo path / name | mo bytes | Kind | scour path(s) | scour category | scour safe | scour reason |")
        lines.append("|---|---:|---|---|---|---|---|")
        for mt in comp["matches"]:
            mo_label = mt.mo.path or f"{mt.mo.name} [{mt.mo.source or '?'}]"
            sp = "<br>".join(f"`{s.path}`" for s in mt.scour)
            cats = ",".join(sorted({s.category for s in mt.scour}))
            safe = all(s.safe for s in mt.scour)
            reasons = "; ".join(s.reason for s in mt.scour)
            lines.append(f"| `{mo_label}` | {fmt_bytes(mt.mo.bytes)} | {mt.kind} | {sp} | "
                         f"{cats} | {safe} | {reasons} |")
    else:
        lines.append("- None.")
    lines.append("")
    return "\n".join(lines)


def cmd_report(args: argparse.Namespace) -> int:
    raw_dir = Path(args.raw).resolve()
    meta, mo_items, scour_data, extra = load_raw_collection(raw_dir)
    if scour_data is None:
        print(f"error: no parseable scour JSON in {raw_dir}: {extra.get('scour_error')}",
              file=sys.stderr)
        return 2
    override = None
    if args.merged_prs:
        override = [int(x) for x in args.merged_prs.split(",") if x.strip()]
    merged = merged_from_meta(meta, override)
    home = meta.get("host", {}).get("home", "")
    comp = build_comparison(mo_items, scour_data, merged, home=home)
    report = render_report(meta, comp, merged, redacted=True)
    if args.out:
        out_path = Path(args.out)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        out_path.write_text(report)
        print(f"redacted report: {out_path}")
    else:
        print(report)
    if args.local_details:
        local_path = raw_dir / "local-details.md"
        local_path.write_text(render_local_details(meta, comp, merged))
        print(f"local details (untracked, contains paths): {local_path}", file=sys.stderr)
    else:
        print("local details not written (pass --local-details to write unredacted "
              "local-details.md into the raw dir)", file=sys.stderr)
    return 0


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------

def main(argv: Optional[Sequence[str]] = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)

    c = sub.add_parser("collect", help="run mo dry-runs then scour dry-run")
    c.add_argument("--out", required=True, help="untracked output dir (e.g. bench/results/mo-parity-...)")
    c.add_argument("--mo-bin", default=os.environ.get("MO_BIN", "mo"))
    c.add_argument("--scour-bin", default=os.environ.get("SCOUR_BIN", str(DEFAULT_SCOUR_BIN)))
    c.add_argument("--max-load", type=float, default=25.0,
                   help="refuse to run when 1-min load exceeds this (default 25)")
    c.add_argument("--timeout", type=int, default=600, help="per-command timeout seconds")
    c.add_argument("--categories", default="",
                   help="optional comma list passed to scour --category")
    c.add_argument("--force", action="store_true",
                   help="override load gate / non-empty output dir (label timing invalid)")
    c.set_defaults(func=cmd_collect)

    r = sub.add_parser("report", help="parse raw outputs and emit redacted report")
    r.add_argument("--raw", required=True, help="raw collect output dir")
    r.add_argument("--out", default="", help="redacted markdown output path (default stdout)")
    r.add_argument("--local-details", action="store_true",
                   help="also write unredacted local-details.md into the raw dir (opt-in)")
    r.add_argument("--merged-prs", default="",
                   help="override merged PR numbers for classification")
    r.set_defaults(func=cmd_report)

    args = ap.parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
