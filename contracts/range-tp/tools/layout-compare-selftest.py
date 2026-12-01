#!/usr/bin/env python3
"""Proves that layout-compare.py FAILS when it must: a moved slot, a changed type, a removed variable, a new variable outside the gap, a gap end that moved."""
import importlib.util, os, sys
here = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("lc", os.path.join(here, "layout-compare.py"))
lc = importlib.util.module_from_spec(spec); spec.loader.exec_module(lc)

def art(entries, gap):
    types = {"t_u": {"label": "uint256", "numberOfBytes": "32"}, "t_a": {"label": "address", "numberOfBytes": "20"}, "t_gap": {"label": "uint256[%d]" % gap[1], "numberOfBytes": str(32 * gap[1])}}
    st = [{"label": l, "slot": str(s), "offset": o, "type": t} for (l, s, o, t) in entries]
    st.append({"label": "__gap", "slot": str(gap[0]), "offset": 0, "type": "t_gap"})
    return {"storageLayout": {"storage": st, "types": types}}

old = art([("a", 0, 0, "t_u"), ("b", 1, 0, "t_a")], (2, 10))
def run(new):
    return lc.table("t", "old", old, "new", new)[1]
assert run(art([("a", 0, 0, "t_u"), ("b", 1, 0, "t_a"), ("n", 2, 0, "t_a")], (3, 9))) == [], "a clean upgrade must pass"
assert run(art([("a", 1, 0, "t_u"), ("b", 1, 0, "t_a")], (2, 10))), "a moved slot must fail"
assert run(art([("a", 0, 0, "t_a"), ("b", 1, 0, "t_a")], (2, 10))), "a changed type must fail"
assert run(art([("a", 0, 0, "t_u")], (1, 11))), "a removed variable must fail"
assert run(art([("a", 0, 0, "t_u"), ("b", 1, 0, "t_a"), ("n", 12, 0, "t_a")], (2, 10))), "a new variable outside the old gap must fail"
assert run(art([("a", 0, 0, "t_u"), ("b", 1, 0, "t_a"), ("n", 2, 0, "t_a")], (3, 10))), "a moved gap END must fail"
print("layout-compare self-test: 6 of 6 behave as required")
