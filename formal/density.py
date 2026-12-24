#!/usr/bin/env python3
import json
import os
import subprocess
import sys
import time


def fc_rss():
    total = 0
    for pid in os.listdir("/proc"):
        if not pid.isdigit():
            continue
        try:
            with open(f"/proc/{pid}/comm") as f:
                if f.read().strip() != "firecracker":
                    continue
            with open(f"/proc/{pid}/status") as f:
                for line in f:
                    if line.startswith("VmRSS:"):
                        total += int(line.split()[1])
        except Exception:
            pass
    return total


def main():
    binary = sys.argv[1]
    count = int(sys.argv[2]) if len(sys.argv) > 2 else 2
    budget_kb = int(sys.argv[3]) if len(sys.argv) > 3 else 4 * 1024 * 1024
    base = sys.argv[4] if len(sys.argv) > 4 else "/tmp/oikos-density"
    os.system(f"rm -rf {base}")
    procs = []
    for i in range(count):
        env = dict(os.environ)
        env["OIKOS_STATE_DIR"] = f"{base}/state-{i}"
        env["OIKOS_INSTANCE_DIR"] = f"{base}/inst-{i}"
        env["OIKOS_KEEP_INSTANCE"] = "1"
        p = subprocess.Popen([binary], env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        procs.append(p)
    start = time.time()
    peak_kb = 0
    while time.time() - start < 300:
        peak_kb = max(peak_kb, fc_rss())
        if all(p.poll() is not None for p in procs):
            break
        time.sleep(0.5)
    wall = time.time() - start
    results = []
    for i, p in enumerate(procs):
        rc = p.wait()
        rec = json.load(open(f"{base}/state-{i}/record.json"))
        results.append((rc, rec["phase"]))
    print(f"count={count} wall_s={wall:.2f} peak_fc_rss_kb={peak_kb} budget_kb={budget_kb}")
    print("results=" + ",".join(f"{rc}:{phase}" for rc, phase in results))
    if peak_kb > budget_kb:
        print("DENSITY FAIL: peak firecracker RSS above budget")
        sys.exit(1)
    if any(rc != 0 or phase != "done" for rc, phase in results):
        print("DENSITY FAIL: a vm did not finish done")
        sys.exit(1)
    print("DENSITY PASS")


if __name__ == "__main__":
    main()
