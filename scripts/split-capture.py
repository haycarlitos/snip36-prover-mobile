#!/usr/bin/env python3
"""Turns a capture of snip-36-prover-wasm into what the measurement apps and smoke tests read.

    scripts/split-capture.py NAME OUT_DIR      NAME: a capture in executor/pins.json, or in the
                                               pins.json of the directory SNIP36_PRIVATE_CAPTURES

Writes OUT_DIR/{proof_input,class_input,request}.json, the three inputs of execute(), and
OUT_DIR/NAME.capture.json, one object with the same three documents as strings, so an app hands
them over without parsing or re-encoding them. Prints the expected PIE and proof hashes.
"""
import json
import os
import pathlib
import sys

root = pathlib.Path(__file__).resolve().parent.parent
if len(sys.argv) != 3:
    sys.exit(__doc__)
name, out = sys.argv[1], pathlib.Path(sys.argv[2])
pins = json.loads((root / "executor/pins.json").read_text())["captures"]
folder = root / pins["path"]
if private := os.environ.get("SNIP36_PRIVATE_CAPTURES"):
    more = json.loads((pathlib.Path(private) / "pins.json").read_text())
    if name in more:
        pins, folder = more, pathlib.Path(private)
capture = json.loads((folder / pins[name]["file"]).read_text())
os.umask(0o077)  # a capture can hold a viewing key
out.mkdir(parents=True, exist_ok=True)
parts = {}
for key, app_key in (("proof_input", "proofInput"), ("class_input", "classInput"), ("request", "request")):
    parts[app_key] = json.dumps(capture[key], separators=(",", ":"))
    (out / f"{key}.json").write_text(parts[app_key])
(out / f"{name}.capture.json").write_text(json.dumps(parts))
print(pins[name]["pie_sha256"], pins[name]["proof_sha256"])
