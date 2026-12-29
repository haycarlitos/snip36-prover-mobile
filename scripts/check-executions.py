#!/usr/bin/env python3
"""Summarizes a result.json of the measurement apps that started from a capture.

    scripts/check-executions.py RESULT_JSON

Exit 0: every hash is the pinned one. 1: a hash differs or the run failed. 3: not a capture run.
"""
import json
import os
import pathlib
import sys

root = pathlib.Path(__file__).resolve().parent.parent
r = json.load(open(sys.argv[1]))
runs = r.get("executions")
if not runs:
    if "executions" not in r:
        sys.exit(3)
    print(f'{r["fixture"]}: FAILED before any PIE was made: {r.get("error")}')
    sys.exit(1)
name = r["fixture"].removesuffix(".capture.json")
pins = json.loads((root / "executor/pins.json").read_text())["captures"]
if private := os.environ.get("SNIP36_PRIVATE_CAPTURES"):  # see split-capture.py
    pins |= json.loads((pathlib.Path(private) / "pins.json").read_text())
pin = pins[name]
ok = True
for e in runs:
    same = e["pieSha256"] == pin["pie_sha256"]
    ok &= same
    print(f'{name}: executed in {e["wallMs"]} ms ({e["preexecuteMs"]} + {e["virtualOsMs"]}), '
          f'peak {e["footprintPeak"] / 1e6:.0f} MB, PIE {"identical" if same else "DIFFERS"}')
# The two apps name the same fields in their platform's style.
sha, ms, peak = (r.get("proofSha256") or r.get("proof_sha256"), r.get("proveMs") or r.get("prove_ms"),
                 r.get("footprintPeak") or r.get("vm_hwm"))
if r.get("error"):
    ok = False
    print(f'{name}: FAILED: {r["error"]}')
elif sha:
    same = sha == pin["proof_sha256"]
    ok &= same
    print(f'{name}: proved in {ms / 1000:.1f} s, process peak {peak / 1e9:.2f} GB, verified, '
          f'proof {"identical" if same else "DIFFERS"}')
sys.exit(0 if ok else 1)
