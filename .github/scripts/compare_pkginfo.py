#!/usr/bin/env python3
"""usage: compare_pkginfo.py REFERENCE_DIR CANDIDATE_DIR

Every <name>.plist in REFERENCE_DIR must exist in CANDIDATE_DIR and be equal, ignoring `_metadata`.
"""
import os
import plistlib
import sys


def load(path):
    with open(path, "rb") as f:
        info = plistlib.load(f)
    info.pop("_metadata", None)
    return info


ref_dir, cand_dir = sys.argv[1:3]
names = sorted(n for n in os.listdir(ref_dir) if n.endswith(".plist"))
if not names:
    sys.exit(f"no reference plists in {ref_dir}")
failed = False
for name in names:
    ref = load(os.path.join(ref_dir, name))
    cand_path = os.path.join(cand_dir, name)
    cand = load(cand_path) if os.path.exists(cand_path) else None
    if ref == cand:
        print(f"MATCH   {name} ({len(ref.get('receipts', []))} receipts, version {ref.get('version')})")
        continue
    failed = True
    print(f"DIFFERS {name}" if cand is not None else f"MISSING {name}")
    for key in sorted(set(ref) | set(cand or {})):
        if ref.get(key) != (cand or {}).get(key):
            print(f"  {key}: reference={ref.get(key)!r} candidate={(cand or {}).get(key)!r}"[:300])
sys.exit(1 if failed else 0)
