#!/usr/bin/env bash
# scour benchmark harness (Phase 0).
#
# Times `scour scan --json` over GENERATED fixtures only (never a real path)
# in warm-cache mode by default, plus cold-start (--version) and a `du`
# baseline over the same tree. Uses hyperfine when available; otherwise
# falls back to a small python timing loop with the same semantics
# (warmup runs discarded, then N timed runs; min/median reported).
#
# Cold cache: set BENCH_COLD=1. Cold runs require purging the macOS file
# cache (`sudo purge`) before each timed run, which needs passwordless sudo
# (`sudo -n true` must succeed). Without it the script says so and runs warm
# instead of hanging on a prompt. On CI/sandboxes expect warm-only numbers.
#
# Env: BENCH_FIXTURE (default bench/fixtures), BENCH_SCALE (default medium),
#      BENCH_RUNS (default 10), BENCH_COLD (default 0), SCOUR_PURGE=1 to purge.
set -u

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO=$(dirname "$SCRIPT_DIR")
BINARY=${1:-$REPO/implementations/blood/scour}
FIXTURE=${BENCH_FIXTURE:-$SCRIPT_DIR/fixtures}
SCALE=${BENCH_SCALE:-medium}
RUNS=${BENCH_RUNS:-10}
COLD=${BENCH_COLD:-0}

if [ ! -x "$BINARY" ]; then
  echo "error: scour binary not executable: $BINARY" >&2
  echo "build it first: (cd implementations/blood && blood build --release -o scour)" >&2
  exit 2
fi
if [ ! -f "$FIXTURE/manifest.json" ]; then
  echo "generating $SCALE fixtures in $FIXTURE ..."
  "$SCRIPT_DIR/generate-fixtures" --output "$FIXTURE" --scale "$SCALE" --force || exit 2
fi
SCALE_ACTUAL=$(python3 -c "import json;print(json.load(open('$FIXTURE/manifest.json'))['scale'])")
FILES=$(python3 -c "import json;print(json.load(open('$FIXTURE/manifest.json'))['generated_file_count'])")
if [ "$SCALE_ACTUAL" != "$SCALE" ]; then
  echo "note: existing fixture scale=$SCALE_ACTUAL (requested $SCALE); using existing"
fi

export HOME="$FIXTURE/home"
CONFIG="$FIXTURE/config.toml"
ROOT="$FIXTURE/home/Developer"
SCAN_CMD="'$BINARY' scan --json --include-global-caches --config '$CONFIG' --root '$ROOT' > /dev/null"
VERSION_CMD="'$BINARY' --version > /dev/null"
DU_CMD="du -s '$FIXTURE/home' > /dev/null"

echo "machine: $(sysctl -n machdep.cpu.brand_string 2>/dev/null) ($(sysctl -n hw.ncpu)CPU) macOS $(sw_vers -productVersion) $(uname -m)"
echo "fixture: $FIXTURE scale=$SCALE_ACTUAL generated_files=$FILES runs=$RUNS cold=$COLD"
echo "binary:  $BINARY ($(stat -f %z "$BINARY") bytes)"

COLD_EFFECTIVE=0
if [ "$COLD" = "1" ]; then
  if [ "${SCOUR_PURGE:-0}" = "1" ] && sudo -n true 2>/dev/null; then
    COLD_EFFECTIVE=1
    echo "cold cache: purging via sudo -n purge before each run"
  else
    echo "WARNING: BENCH_COLD=1 but passwordless sudo purge unavailable; running WARM" >&2
  fi
fi
MODE=warm
if [ "$COLD_EFFECTIVE" = "1" ]; then
  MODE=cold
fi

hyperfine_bench() {
  local label=$1 cmd=$2
  local hf_args=(--warmup 2 --runs "$RUNS" --shell=default --export-json /tmp/scour-bench.json)
  if [ "$COLD_EFFECTIVE" = "1" ]; then
    hf_args+=(--prepare "sudo -n purge")
  fi
  hyperfine "${hf_args[@]}" "$cmd" >/dev/null
  python3 - "$label" <<'PYEOF'
import json, statistics, sys
d = json.load(open("/tmp/scour-bench.json"))
if "benchmarks" in d:  # hyperfine 1.x schema
    b = d["benchmarks"][0]
    ts, mean = b["times"], b["mean"]
else:  # hyperfine 2.x schema
    b = d["results"][0]
    ts = [m["time_wall_clock"]["value"] for m in b["measurements"]]
    mean = b["summary"]["time_wall_clock"]["mean"]
print(f"| {sys.argv[1]} | {min(ts)*1000:.1f} ms | {statistics.median(ts)*1000:.1f} ms | {mean*1000:.1f} ms | {len(ts)} |")
PYEOF
}

fallback_bench() {
  local label=$1 cmd=$2
  LABEL="$label" CMD="$cmd" HOME="$HOME" RUNS="$RUNS" COLD_EFFECTIVE="$COLD_EFFECTIVE" python3 - <<'PY'
import os, statistics, subprocess, sys, time
cmd, runs = os.environ["CMD"], int(os.environ["RUNS"])
cold = os.environ.get("COLD_EFFECTIVE") == "1"
def maybe_purge():
    if not cold:
        return
    try:
        subprocess.run(["sudo", "-n", "purge"], timeout=30, check=True,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except Exception as exc:
        print(f"WARNING: cold purge failed ({exc}); continuing warm", file=sys.stderr)
for _ in range(2):
    maybe_purge()
    subprocess.run(cmd, shell=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
ts = []
for _ in range(runs):
    maybe_purge()
    t0 = time.perf_counter()
    subprocess.run(cmd, shell=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    ts.append(time.perf_counter() - t0)
print(f"| {os.environ['LABEL']} | {min(ts)*1000:.1f} ms | {statistics.median(ts)*1000:.1f} ms | {statistics.mean(ts)*1000:.1f} ms | {len(ts)} |")
PY
}

echo ""
echo "| benchmark | min | median | mean | runs |"
echo "|---|---|---|---|---|"
if command -v hyperfine >/dev/null 2>&1; then
  echo "(timing via hyperfine)"
  hyperfine_bench "scour scan --json ($MODE)" "$SCAN_CMD"
  hyperfine_bench "scour --version (cold start)" "$VERSION_CMD"
  hyperfine_bench "du -s fixture home (baseline)" "$DU_CMD"
else
  echo "(hyperfine not found; using built-in timing loop — install hyperfine for richer stats)"
  fallback_bench "scour scan --json ($MODE)" "$SCAN_CMD"
  fallback_bench "scour --version (cold start)" "$VERSION_CMD"
  fallback_bench "du -s fixture home (baseline)" "$DU_CMD"
fi

echo ""
echo "peak RSS (single scan warm-up run):"
out=$(/usr/bin/time -l "$BINARY" scan --json --include-global-caches --config "$CONFIG" --root "$ROOT" 2>&1 >/dev/null || true)
# Use /usr/bin/grep when present: on dev machines `grep` may be bgrep,
# which rejects -E. Portable -e patterns avoid ERE entirely.
if [ -x /usr/bin/grep ]; then
  GREP_BIN=/usr/bin/grep
else
  GREP_BIN='grep'
fi
echo "$out" | "$GREP_BIN" -e "maximum resident" -e "elapsed" || true
du -sh "$FIXTURE/home" | sed 's/^/fixture home size: /'
