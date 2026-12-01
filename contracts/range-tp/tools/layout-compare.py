#!/usr/bin/env python3
"""Storage-layout comparison, OLD against NEW, for the four live proxies the range upgrade touches (+ the custodian against its emergency stub).

old = the committed sources under contracts/contracts/margin (their runtime code equals the live implementations: `--live` re-proves it from chain,
      with `cast code`, metadata trailer excluded and immutables masked; needs ETH_RPC_URL in the environment, never printed)
new = the range-aware copies under src/engine (custodian pair: src/RangeTakeProfit.sol against src/RangeTakeProfitStub.sol)

Layouts come from the forge artifacts (`extra_output = ["storageLayout"]` in foundry.toml, i.e. `forge inspect <Contract> storage-layout` for every
contract at once; `forge inspect` itself cannot address the originals outside this project root).
Flags per row: same | NEW (only in new, must sit inside the old __gap) | GAP SHIFTED (array start moves up, length shrinks, END SLOT unchanged) |
CHANGED / REMOVED (anything else: FAILS the run).
    python3 tools/layout-compare.py [--live] [--no-build]          exit 0 = every existing non-gap slot unchanged; exit 1 = a slot changed
"""
import glob, json, os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__)) + "/.."
os.chdir(HERE)
LIVE = "--live" in sys.argv
if __name__ == "__main__" and "--no-build" not in sys.argv:
    subprocess.run(["forge", "build", "--skip", "test", "--skip", "script"], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

PAIRS = [
    ("executor", "IsolatedMarginExecutorUpgradeable", "IsolatedMarginExecutorUpgradeable", "0xc62dF326F43AAc75fDc2Bb5FC9658C8da17736f0"),
    ("risk engine", "IsolatedMarginRiskEngineUpgradeable", "IsolatedMarginRiskEngineUpgradeable", "0x98B5d2b3cFC88C2a9228d4036E7938F843F714E2"),
    ("liquidator", "IsolatedMarginLiquidatorUpgradeable", "IsolatedMarginLiquidatorUpgradeable", "0xb819F206607D448b0768081Af60bF11F0cE61B37"),
    ("order registry", "MarginOrderRegistry", "MarginOrderRegistry", "0xA744A226C9C29586Dd949BE5d53f0D0dD503a7D3"),
]


def artifacts(name):
    found = []
    for f in sorted(glob.glob(f"out/**/{name}*.json", recursive=True)):
        j = json.load(open(f))
        tgt = list(j.get("metadata", {}).get("settings", {}).get("compilationTarget", {}).keys())
        if tgt and j.get("storageLayout") is not None and j["metadata"]["settings"]["compilationTarget"][tgt[0]] == name:
            found.append((tgt[0], j))
    return found


def pick(name, new):
    c = artifacts(name)
    sel = [x for x in c if (x[0].startswith("src/") == new)]
    if not sel:
        sys.exit(f"FATAL: no artifact with a storage layout for {name} ({'new' if new else 'old'}); run `forge build` first")
    return sel[0]


def rows(j):
    st = j["storageLayout"]
    t = st["types"]
    return [(e["label"], int(e["slot"]), int(e["offset"]), t[e["type"]]["label"], int(t[e["type"]]["numberOfBytes"])) for e in st["storage"]]


def is_gap(label):
    return label == "__gap"


def table(title, old_t, old_j, new_t, new_j):
    o, n = rows(old_j), rows(new_j)
    dn = {r[0]: r for r in n if not is_gap(r[0])}
    do = {r[0]: r for r in o if not is_gap(r[0])}
    og = [r for r in o if is_gap(r[0])]
    ng = [r for r in n if is_gap(r[0])]
    bad = []
    out = []
    out.append(f"### {title}   old: {old_t}   new: {new_t}")
    out.append(f"{'slot':>5} {'off':>3}  {'label':<28} {'old type':<44} {'new type':<44} flag")
    ogap_start = og[0][1] if og else None
    ogap_end = (og[0][1] + og[0][4] // 32) if og else None
    for r in o:
        if is_gap(r[0]):
            continue
        m = dn.get(r[0])
        if m is None:
            out.append(f"{r[1]:>5} {r[2]:>3}  {r[0]:<28} {r[3]:<44} {'(absent)':<44} REMOVED")
            bad.append(f"{r[0]} removed")
        elif (m[1], m[2], m[3], m[4]) != (r[1], r[2], r[3], r[4]):
            out.append(f"{r[1]:>5} {r[2]:>3}  {r[0]:<28} {r[3]:<44} {('slot ' + str(m[1]) + ' off ' + str(m[2]) + ' ' + m[3]):<44} CHANGED")
            bad.append(f"{r[0]} changed")
        else:
            out.append(f"{r[1]:>5} {r[2]:>3}  {r[0]:<28} {r[3]:<44} {m[3]:<44} same")
    for r in n:
        if is_gap(r[0]) or r[0] in do:
            continue
        inside = ogap_start is not None and r[1] >= ogap_start and r[1] < ogap_end
        out.append(f"{r[1]:>5} {r[2]:>3}  {r[0]:<28} {'(absent)':<44} {r[3]:<44} NEW" + ("" if inside else "  (OUTSIDE the old gap)"))
        if not inside:
            bad.append(f"{r[0]} is new and sits outside the old gap")
    if og and ng:
        oe, ne = og[0][1] + og[0][4] // 32, ng[0][1] + ng[0][4] // 32
        flag = "same" if (og[0][1], og[0][4]) == (ng[0][1], ng[0][4]) else ("GAP SHIFTED" if oe == ne and ng[0][1] > og[0][1] else "CHANGED")
        out.append(f"{og[0][1]:>5} {0:>3}  {'__gap':<28} {og[0][3]:<44} {ng[0][3] + ' @' + str(ng[0][1]):<44} {flag}  (end slot old {oe}, new {ne})")
        if flag == "CHANGED":
            bad.append("__gap end slot differs")
    elif bool(og) != bool(ng):
        out.append("      __gap present in only one version  CHANGED")
        bad.append("__gap present in only one")
    return out, bad


def live_check():
    msgs, bad = [], []
    env = dict(os.environ)
    if not env.get("ETH_RPC_URL"):
        return ["(--live: ETH_RPC_URL is not set; the old-source-equals-live check was NOT run)"], ["live check requested but no endpoint"]
    for title, name, _, addr in PAIRS:
        ot, oj = pick(name, False)
        live = subprocess.run(["cast", "code", addr], capture_output=True, text=True, env=env).stdout.strip().lower()
        loc = oj["deployedBytecode"]["object"].lower()
        if not live.startswith("0x") or len(live) < 10:
            bad.append(f"{title}: cannot read the live code")
            continue

        def strip(h):
            b = bytes.fromhex(h[2:])
            n = int.from_bytes(b[-2:], "big")
            return bytearray(b[: len(b) - 2 - n])
        a, b = strip(live), strip(loc)
        ok = len(a) == len(b)
        if ok:
            for rs in oj["deployedBytecode"].get("immutableReferences", {}).values():
                for r in rs:
                    for i in range(r["start"], r["start"] + r["length"]):
                        a[i] = 0
                        b[i] = 0
            ok = a == b
        msgs.append(f"  {title:<15} live implementation {addr}: runtime ({len(a)} B, metadata trailer excluded) {'EQUALS the build of the committed original' if ok else 'DIFFERS from the build of the committed original'}")
        if not ok:
            bad.append(f"{title}: the live implementation is not the committed original")
    return msgs, bad


def main():
    allbad = []
    print("STORAGE LAYOUT, OLD (committed originals = the live implementations) AGAINST NEW (range-aware copies)")
    for title, oldname, newname, _ in PAIRS:
        ot, oj = pick(oldname, False)
        nt, nj = pick(newname, True)
        out, bad = table(title, ot.split("contracts/")[-1], oj, nt, nj)
        print("\n".join(out))
        print()
        allbad += [f"{title}: {b}" for b in bad]
    # the custodian against its emergency stub (same storage by inheritance; checked anyway)
    ct, cj = [x for x in artifacts("RangeTakeProfit") if x[0] == "src/RangeTakeProfit.sol"][0]
    st, sj = [x for x in artifacts("RangeTakeProfitStub") if x[0] == "src/RangeTakeProfitStub.sol"][0]
    out, bad = table("custodian proxy: RangeTakeProfit against RangeTakeProfitStub", ct, cj, st, sj)
    print("\n".join(out))
    print()
    allbad += [f"custodian/stub: {b}" for b in bad]
    if LIVE:
        print("OLD SOURCE = LIVE CODE (cast code at the endpoint of ETH_RPC_URL):")
        msgs, bad = live_check()
        print("\n".join(msgs))
        allbad += bad
    if allbad:
        print("LAYOUT CHECK FAILED:")
        for b in allbad:
            print("  - " + b)
        print("An existing non-gap storage slot changed, or the live code is not the committed original: DO NOT upgrade.")
        sys.exit(1)
    print("LAYOUT CHECK PASSED: no existing non-gap slot changed in any of the four proxies; the custodian stub has the custodian's layout.")


if __name__ == "__main__":
    main()
