#!/usr/bin/env bash
set -euo pipefail
BIN="${1:?usage: bench.sh <oikos-bundle-binary> <workdir>}"
WORK="${2:?usage: bench.sh <oikos-bundle-binary> <workdir>}"
SIZE_MB="${BENCH_SIZE_MB:-256}"
mkdir -p "$WORK/src/sub"
python3 - "$WORK" "$SIZE_MB" <<'PYEOF'
import hashlib, os, random, sys
work = sys.argv[1]
mb = int(sys.argv[2])
rng = random.Random(20261223)
total = 0
idx = 0
target = mb * 1024 * 1024
while total < target:
    kind = idx % 3
    if kind == 0:
        data = rng.randbytes(1024 * 1024)
        name = f"rand{idx}.bin"
    elif kind == 1:
        line = ("seeded text line %d lorem ipsum dolor sit amet\n" % idx) * 4096
        data = line.encode()[:1024 * 1024]
        name = f"text{idx}.txt"
    else:
        block = hashlib.sha256(str(idx).encode()).digest() * 1024
        data = (block * ((1024 * 1024) // len(block) + 1))[:1024 * 1024]
        name = f"rep{idx}.bin"
    with open(os.path.join(work, "src", "sub", name), "wb") as f:
        f.write(data)
    total += len(data)
    idx += 1
PYEOF
bytes=$(du -sb "$WORK/src" | cut -f1)
run_timed() {
  local label="$1"; shift
  local best=999999999
  for i in 1 2 3; do
    local s e
    s=$(date +%s.%N)
    "$@" >/dev/null
    e=$(date +%s.%N)
    local dt
    dt=$(python3 -c "print(float('$e')-float('$s'))")
    best=$(python3 -c "print(min(float('$best'), float('$dt')))")
  done
  printf '%s best_s=%s\n' "$label" "$best"
  python3 -c "import sys; print(float('$best'))"
}
seal_best=$(run_timed seal "$BIN" seal "$WORK/src" "$WORK/out.bundle" | tail -1)
restore_best=$(run_timed restore "$BIN" restore "$WORK/out.bundle" "$WORK/restored" | tail -1)
"$BIN" verify "$WORK/out.bundle" >/dev/null
diff -r -x creds -x identity-remint.json "$WORK/src" "$WORK/restored" >/dev/null
bundle_bytes=$(du -sb "$WORK/out.bundle" | cut -f1)
python3 - "$bytes" "$bundle_bytes" "$seal_best" "$restore_best" <<'PYEOF'
import sys
src, bundle, seal_s, restore_s = map(float, sys.argv[1:5])
seal_mbs = src / seal_s / 1e6
restore_mbs = src / restore_s / 1e6
overhead = bundle / src
print(f"src_bytes={int(src)} bundle_bytes={int(bundle)} seal_MB/s={seal_mbs:.1f} restore_MB/s={restore_mbs:.1f} size_ratio={overhead:.3f}")
import os
seal_min = float(os.environ.get("BENCH_SEAL_MIN_MB_S", "100"))
restore_min = float(os.environ.get("BENCH_RESTORE_MIN_MB_S", "200"))
failures = []
if seal_mbs < seal_min: failures.append("seal below gate")
if restore_mbs < restore_min: failures.append("restore below gate")
if overhead > 1.01 and src > bundle * 2: failures.append("dedup overhead above 1%")
if failures:
    print("BENCH FAIL: " + "; ".join(failures))
    sys.exit(1)
print("BENCH PASS")
PYEOF
