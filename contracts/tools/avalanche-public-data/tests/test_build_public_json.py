#!/usr/bin/env python3
"""Offline unit tests for build-public-json.py and spaces_s3.py (no network, no secrets). Run:
    python3 -I -m unittest discover -s contracts/tools/avalanche-public-data/tests -v
"""
import copy
import datetime
import importlib.util
import json
import os
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.dirname(HERE)


def _load(name, filename):
    spec = importlib.util.spec_from_file_location(name, os.path.join(TOOL, filename))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


B = _load("build_public_json", "build-public-json.py")
S3 = _load("spaces_s3", "spaces_s3.py")

W = 10 ** 18


def rd(p, mode="rb"):
    with open(p, mode) as fh:
        return fh.read()


def wr(p, text):
    with open(p, "w") as fh:
        fh.write(text)


def w(n):
    return "%064x" % n


def aw(a):
    return a.lower().replace("0x", "").rjust(64, "0")


class FakeRpc:
    """Canned chain. table: {(to_lower, selector_hex or full_data_hex): int | [ints] | callable(block)->int | [ints] | Exception}."""

    def __init__(self, table, head=102_000_000, now_ts=1796300000, anchor_ts=None, logs=None):
        self.t = {(k[0].lower(), k[1].lower()): v for k, v in table.items()}
        self.head, self.now_ts = head, now_ts
        self.anchor_ts = anchor_ts or {}
        self.logs = logs or []
        self.calls = 0
        self.log_calls = []

    def block_number(self):
        return self.head

    def block_ts(self, b):
        return self.anchor_ts.get(b, self.now_ts)

    def eth_call(self, to, data, block):
        self.calls += 1
        d = data[2:].lower()
        for key in ((to.lower(), d), (to.lower(), d[:8])):
            if key in self.t:
                v = self.t[key]
                if callable(v):
                    v = v(block)
                if isinstance(v, Exception):
                    raise v
                return "0x" + "".join(w(x) for x in (v if isinstance(v, list) else [v]))
        raise B.ReadError("no canned reply for %s %s" % (to, d[:8]))

    def get_logs(self, params):
        self.log_calls.append(params)
        lo, hi = int(params["fromBlock"], 16), int(params["toBlock"], 16)
        return [lg for lg in self.logs if lo <= lg["blockNumber"] <= hi]


SEL = B.SEL
CTRL, MK, DV, SV = B.CONTROLLER, B.MARKETS, B.DLMM_VAULT, B.SAVAX_VAULT
ORACLE = "0x939520DC0e93b23AD82aB123c728beBfD2979b1B"
IRM = "0xe5a82bF40b493cf37C06851A934370F3f0896263"
SAFE = "0x80f4207e0810EA2C39B6C8387E5ffC6FF34dfB12"
GAUGE = "0xCB348abA8D8CE40a45353955ad63ca72095E152d"
POOL = "0x65B9016c376604Fe0aF38c1E336Ffcec0F8ecBbD"
REWARDER = "0x32E68C4b8Edc6d1F16E99EbA826B292FDC18daDC"
DANCHOR, SANCHOR = B.VAULTS["dlmmUsdcUsdt"]["anchorBlock"], B.VAULTS["savaxWavax"]["anchorBlock"]


def addr_word(a):
    return int(a, 16)


def make_table(sav_bal_now=0.9473, sav_bal_start=0.9473, safe_now=0.0613, safe_start=0.0613, dlmm_ta_now=16_980_000,
               avax_price_1e18=5_970_000_000_000_000_000, savax_ta_now=2_981_000_000_000_000_000):
    t = {}

    def sel(to, name, *args):
        return (to, SEL[name] + "".join(args))

    t[sel(CTRL, "oracle")] = addr_word(ORACLE)
    t[sel(MK["pUSDC"]["address"], "interestRateModel")] = addr_word(IRM)
    t[sel(IRM, "blocksPerYear")] = 33_500_000
    cfg = {  # name: (ptokens, exch, cash, borrows, reserves, srate, brate, cap, floor, cf, paused, price)
        "pUSDC": (1_369_758_687_919, 200_000_577_777_828, 273_952_614, 0, 85, 0, 597_014_925, 200_000_000, 50_000_000, 0, 0, 999_810_680_000_000_000_000_000_000_000),
        "pWAVAX": (6_260_216_070, 200_000_000_006_508_825_501_289_766, 1_252_043_214_040_746_654, 0, 0, 0, 597_014_925, 5_008_172_856_064_459_802, 0, 3 * 10 ** 17, 1, avax_price_1e18),
        "bpPHAR-USDC": (5_000_000_000, 200_000_000_000_000, 1_000_000, 0, 0, 0, 597_014_925, 1, 0, 5 * 10 ** 17, 1, 998_553_917_975_240_000_000_000_000_000),
    }
    for n, (pt, ex, cash, bor, res, sr, br, cap, fl, cf, pa, px) in cfg.items():
        a = MK[n]["address"]
        t[sel(a, "totalSupply")] = pt
        t[sel(a, "exchangeRateStored")] = ex
        t[sel(a, "getCash")] = cash
        t[sel(a, "totalBorrows")] = bor
        t[sel(a, "totalReserves")] = res
        t[sel(a, "supplyRatePerBlock")] = sr
        t[sel(a, "borrowRatePerBlock")] = br
        t[sel(CTRL, "borrowCaps", aw(a))] = cap
        t[sel(CTRL, "borrowCashFloor", aw(a))] = fl
        t[sel(CTRL, "markets", aw(a))] = [1, cf, 0]
        t[sel(CTRL, "borrowGuardianPaused", aw(a))] = pa
        t[sel(ORACLE, "getUnderlyingPrice", aw(a))] = px
    # vaults: state depends on the block (anchor vs now)
    t[sel(DV, "totalAssets")] = lambda b: 17_000_000 if b == DANCHOR else dlmm_ta_now
    t[sel(DV, "totalSupply")] = 17_000_000
    t[sel(DV, "convertToAssets")] = lambda b: (10 ** 12) if b == DANCHOR else dlmm_ta_now * 10 ** 12 // 17_000_000
    t[sel(DV, "depositCap")] = 200_000_000
    t[sel(DV, "owner")] = addr_word(SAFE)
    t[sel(DV, "bandState")] = [8388600, 8388602, 8388592, 1, 1]
    t[sel(DV, "rewarder")] = addr_word(REWARDER)
    t[sel(DV, "lastRebalanceAt")] = 0
    ids = [8388600, 8388601, 8388602]
    t[(REWARDER, B.getPending_data(DV, ids)[2:])] = 103_624_028_795_425_880
    t[sel(B.PHAR, "balanceOf", aw(DV))] = 0
    t[sel(SV, "totalAssets")] = lambda b: 2_974_985_000_000_000_000 if b == SANCHOR else savax_ta_now
    t[sel(SV, "totalSupply")] = 2_948_443_108_249_258_408
    t[sel(SV, "convertToAssets")] = lambda b: (2_974_985_000_000_000_000 * 10 ** 24 // 2_948_443_108_249_258_408) if b == SANCHOR else savax_ta_now * 10 ** 24 // 2_948_443_108_249_258_408
    t[sel(SV, "depositCap")] = 25_040_864_280_322_299_010
    t[sel(SV, "owner")] = addr_word(SAFE)
    t[sel(SV, "tokenId")] = 485416
    t[sel(SV, "pool")] = addr_word(POOL)
    t[sel(B.VOTER, "gaugeForPool", aw(POOL))] = addr_word(GAUGE)
    t[sel(GAUGE, "earned", aw(B.PHAR), w(485416))] = lambda b: 0 if b == SANCHOR else 306_425_108_645_388_025
    t[sel(GAUGE, "earned", aw(B.XPHAR), w(485416))] = 0
    t[sel(B.PHAR, "balanceOf", aw(SV))] = lambda b: int(sav_bal_start * W) if b == SANCHOR else int(sav_bal_now * W)
    t[sel(B.PHAR, "balanceOf", aw(SAFE))] = lambda b: int(safe_start * W) if b in (SANCHOR, DANCHOR) else int(safe_now * W)
    t[sel(B.XPHAR, "balanceOf", aw(SV))] = 0
    t[sel(B.XPHAR, "balanceOf", aw(DV))] = 0
    # PHAR/WAVAX vAMM: 4.7M PHAR, 22,530 WAVAX -> 0.00479 WAVAX per PHAR
    t[sel(B.PHAR_WAVAX_VAMM, "getReserves")] = [4_703_806 * W, 22_530 * W, 1]
    t[sel(B.PHAR_WAVAX_VAMM, "token0")] = addr_word(B.PHAR)
    return t


ANCHOR_TS = {DANCHOR: 1794842023, SANCHOR: 1794224820}
LLAMA_OK = lambda: (0.028, 0.99)  # noqa: E731


def llama_fail():
    raise B.ReadError("DefiLlama PHAR price failed (test)")


def fake(**kw):
    tkw = {k: kw.pop(k) for k in list(kw) if k in ("sav_bal_now", "sav_bal_start", "safe_now", "safe_start", "dlmm_ta_now", "avax_price_1e18", "savax_ta_now")}
    return FakeRpc(make_table(**tkw), anchor_ts=ANCHOR_TS, **kw)


FIXED_NOW = datetime.datetime(2026, 12, 3, 13, 0, 0)


class TestMaths(unittest.TestCase):
    def test_annualise_ratio(self):
        self.assertAlmostEqual(B.annualise_ratio(1.01, 365.0), 1.0, places=9)
        self.assertAlmostEqual(B.annualise_ratio(1.01, 182.5), (1.01 ** 2 - 1) * 100, places=9)
        self.assertAlmostEqual(B.annualise_ratio(1.0, 24.0), 0.0, places=12)
        self.assertLess(B.annualise_ratio(0.99, 30.0), 0.0)
        with self.assertRaises(ValueError):
            B.annualise_ratio(0.0, 10.0)
        with self.assertRaises(ValueError):
            B.annualise_ratio(1.1, 0.0)
        with self.assertRaises(ValueError):
            B.annualise_ratio(float("nan"), 10.0)

    def test_annualise_apr(self):
        # USD 1 of income on USD 100 average TVL in 73 days = 1 % in 73 d = 5 % a year
        self.assertAlmostEqual(B.annualise_apr(1.0, 100.0, 73.0), 5.0, places=9)
        with self.assertRaises(ValueError):
            B.annualise_apr(1.0, 0.0, 73.0)

    def test_rate_per_block_apy(self):
        self.assertEqual(B.apy_from_rate_per_block(0, 33_500_000), 0.0)
        apy = B.apy_from_rate_per_block(597_014_925, 33_500_000)
        self.assertAlmostEqual(apy, 2.0201, places=3)  # 2.00 % APR compounded daily
        self.assertGreater(apy, 2.0)

    def test_fees_apy_noise_band(self):
        self.assertIsNone(B.fees_apy_pct(0.99874, 1.0, 17.0, 0.20))  # -0.126 % is inside +-0.20 %
        self.assertIsNotNone(B.fees_apy_pct(0.99874, 1.0, 17.0, 0.0))
        self.assertAlmostEqual(B.fees_apy_pct(1.0201, 1.0, 365.0, 0.20), 2.01, places=6)

    def test_split(self):
        f, p = B.split_pct(3.0, 1.0)
        self.assertAlmostEqual(f, 75.0)
        self.assertAlmostEqual(p, 25.0)
        self.assertAlmostEqual(sum(B.split_pct(3.11, 0.76)), 100.0)
        self.assertEqual(B.split_pct(None, 1.0), (None, None))
        self.assertEqual(B.split_pct(-1.0, 0.5), (None, None))  # non-positive total: no meaningful split

    def test_user_apy_flag_logic(self):
        self.assertEqual(B.user_apy(3.0, 1.0, False), 3.0)  # PHAR excluded while the distributor is not live
        self.assertAlmostEqual(B.user_apy(3.0, 1.0, True), 3.9)  # fees + 90 % of PHAR
        self.assertIsNone(B.user_apy(None, 1.0, True))
        self.assertIsNone(B.user_apy(3.0, None, True))  # flag true but PHAR unmeasured: no half answer
        self.assertEqual(B.user_apy(3.0, None, False), 3.0)
        self.assertEqual(B.user_apy(-0.5, 1.0, False), -0.5)

    def test_price_scaling(self):
        self.assertAlmostEqual(B.price_to_usd_per_whole(999_810_680_000_000_000_000_000_000_000, 6), 0.99981068)
        self.assertAlmostEqual(B.price_to_usd_per_whole(5_969_350_000_000_000_000, 18), 5.96935)


class TestBuild(unittest.TestCase):
    def build(self, **kw):
        opts = dict(now=FIXED_NOW, llama=LLAMA_OK)
        opts.update({k: kw.pop(k) for k in list(kw) if k in ("phar_counts", "min_window_days", "scan", "llama", "now")})
        return B.build(fake(**kw), **opts)

    def test_schema_and_values(self):
        d = self.build()
        B.validate(d)
        self.assertEqual(d["schemaVersion"], 1)
        self.assertEqual(d["chainId"], 43114)
        self.assertEqual(d["block"], 102_000_000 - B.PINNED_BLOCK_LAG)
        self.assertEqual(d["updatedAt"], "2026-12-03T13:00:00Z")
        self.assertEqual(sorted(d["markets"]), ["bpPHAR-USDC", "pUSDC", "pWAVAX"])
        u = d["markets"]["pUSDC"]
        self.assertEqual(u["supplyApyPct"], 0.0)
        self.assertEqual(u["utilizationPct"], 0.0)
        self.assertAlmostEqual(u["borrowableNowUsd"], 199.962136, places=4)  # min(cap 200, cash 273.95 - floor 50) in USD
        self.assertTrue(d["markets"]["pWAVAX"]["collateralOnly"])
        self.assertEqual(d["markets"]["pWAVAX"]["collateralFactorPct"], 30.0)
        self.assertEqual(d["markets"]["pWAVAX"]["borrowableNowUsd"], 0.0)
        bp = d["markets"]["bpPHAR-USDC"]
        self.assertFalse(bp["borrowable"])
        self.assertEqual(bp["collateralFactorPct"], 50.0)
        self.assertEqual(bp["underlyingVault"], DV)
        self.assertAlmostEqual(bp["vaultTvlUsd"], d["vaults"]["dlmmUsdcUsdt"]["tvlUsd"])
        v = d["vaults"]["savaxWavax"]
        self.assertFalse(v["pharCountsAsUserYield"])
        self.assertEqual(v["userApyPct"], v["feesApyPct"])
        self.assertGreater(v["pharAprPct"], 0)
        # PHAR window = pending now (0.306425) - pending at anchor (0): the 0.9473 already in the vault at the anchor is excluded
        expected_usd = 0.306425108645388025 * 0.028
        avg_tvl = (2_974_985_000_000_000_000 + 2_981_000_000_000_000_000) / 2 / W * d["prices"]["avaxUsd"]
        days = (1796300000 - ANCHOR_TS[SANCHOR]) / 86400
        self.assertAlmostEqual(v["pharAprPct"], expected_usd / avg_tvl * 365 / days * 100, places=3)

    def test_flag_true_adds_ninety_percent_of_phar(self):
        d = self.build(phar_counts=True)
        v = d["vaults"]["savaxWavax"]
        self.assertTrue(v["pharCountsAsUserYield"])
        self.assertAlmostEqual(v["userApyPct"], v["feesApyPct"] + 0.9 * v["pharAprPct"], places=3)
        B.validate(d)

    def test_dlmm_nav_noise_gives_null_fees(self):
        d = self.build()
        v = d["vaults"]["dlmmUsdcUsdt"]
        self.assertIsNone(v["feesApyPct"])  # -0.126 % is noise
        self.assertIsNone(v["userApyPct"])
        self.assertGreater(v["pharAprPct"], 0)
        B.validate(d)

    def test_min_window_days_nulls_apys(self):
        d = self.build(min_window_days=60.0)
        for v in d["vaults"].values():
            self.assertIsNone(v["feesApyPct"])
            self.assertIsNone(v["pharAprPct"])
            self.assertIsNone(v["userApyPct"])
        B.validate(d)

    def test_phar_price_falls_back_to_chain(self):
        d = self.build(llama=llama_fail)
        # vAMM mid 22530/4703806 WAVAX per PHAR times the fake AVAX price 5.97
        self.assertAlmostEqual(d["prices"]["pharUsd"], 22_530 / 4_703_806 * 5.97, places=6)
        self.assertTrue(any("on-chain" in n for n in d["notes"]))

    def test_harvest_detected_without_scan_gives_null_phar(self):
        d = self.build(sav_bal_now=0.0)  # vault balance fell below the anchor balance: someone harvested
        v = d["vaults"]["savaxWavax"]
        self.assertIsNone(v["pharAprPct"])
        self.assertIn("harvest", v["notes"])
        B.validate(d)

    def test_harvest_detected_with_scan_sums_transfers(self):
        # inconsistent bookkeeping (more forwarded than ever accrued): refused as None with a note, never a negative APR
        logs = [{"blockNumber": 101_000_000, "data": "0x" + w(5 * W)}]
        d = B.build(fake(sav_bal_now=0.0, logs=logs), now=FIXED_NOW, llama=LLAMA_OK, scan=10_000_000)
        # (0 - 0.9473) + 0.306 + 5 = positive: counted; the check here is only that it does not crash
        B.validate(d)
        # earned negative: nothing forwarded although the vault balance fell below the anchor balance by more than the pending
        logs = []
        d = B.build(fake(sav_bal_now=0.0, logs=logs), now=FIXED_NOW, llama=LLAMA_OK, scan=10_000_000)
        v = d["vaults"]["savaxWavax"]
        self.assertIsNone(v["pharAprPct"])
        self.assertIn("negative", v["notes"])
        # now a consistent harvest: vault emptied (0.9473 forwarded) and 0.306 pending
        logs = [{"blockNumber": 101_000_000, "data": "0x" + w(int(0.9473 * W))}]
        rpc = fake(sav_bal_now=0.0, logs=logs)
        d = B.build(rpc, now=FIXED_NOW, llama=LLAMA_OK, scan=10_000_000)
        v = d["vaults"]["savaxWavax"]
        self.assertGreater(v["pharAprPct"], 0)
        self.assertTrue(rpc.log_calls)
        self.assertEqual(rpc.log_calls[0]["address"], B.PHAR)

    def test_r3_harvest_detected_by_safe_balance_even_if_vault_balance_recovered(self):
        # harvest forwarded the PHAR to the Safe, then auto-claims lifted the vault balance back above its anchor value
        d = self.build(sav_bal_now=1.2, safe_now=2.0)
        self.assertIsNone(d["vaults"]["savaxWavax"]["pharAprPct"])
        self.assertIn("Safe PHAR movement", d["vaults"]["savaxWavax"]["notes"])

    def test_scan_cursor_resumes_and_commits_only_after_a_successful_write(self):
        logs = [{"blockNumber": 101_000_000, "data": "0x" + w(int(0.9473 * W))}]
        with tempfile.TemporaryDirectory() as td:
            sp, out = os.path.join(td, "scan-state.json"), os.path.join(td, "out.json")
            # run 1: harvest detected, scan from the anchor; refused write (bad output dir is not possible, so force a validation failure) keeps the cursor
            rpc = fake(sav_bal_now=0.0, logs=logs)
            st = B.ScanState(sp)
            B.build(rpc, now=FIXED_NOW, llama=LLAMA_OK, scan=10_000_000, state=st)
            self.assertFalse(os.path.exists(sp))  # staged only, not committed
            # run 2: the full run commits
            rpc = fake(sav_bal_now=0.0, logs=logs)
            rc = B.run(out, rpc, False, 14.0, 10_000_000, llama=LLAMA_OK, state_path=sp)
            self.assertEqual(rc, 0)
            saved = json.loads(rd(sp, "r"))
            self.assertEqual(saved["forwarded"]["savaxWavax"]["scannedTo"], 102_000_000 - B.PINNED_BLOCK_LAG)
            self.assertEqual(saved["forwarded"]["savaxWavax"]["wei"], int(0.9473 * W))
            # run 3, a day later: the scan resumes after the cursor (no restart from launch) and adds a new harvest
            more = logs + [{"blockNumber": 102_000_500, "data": "0x" + w(10 ** 17)}]
            rpc = fake(sav_bal_now=0.0, logs=more, head=102_001_000)
            B.run(out, rpc, False, 14.0, 10_000_000, llama=LLAMA_OK, state_path=sp)
            self.assertTrue(all(int(c["fromBlock"], 16) > 102_000_000 - B.PINNED_BLOCK_LAG for c in rpc.log_calls if c["topics"][1].endswith(aw(SV))))
            saved = json.loads(rd(sp, "r"))
            self.assertEqual(saved["forwarded"]["savaxWavax"]["wei"], int(0.9473 * W) + 10 ** 17)

    def test_refused_run_does_not_advance_the_cursor(self):
        logs = [{"blockNumber": 101_000_000, "data": "0x" + w(int(0.9473 * W))}]
        with tempfile.TemporaryDirectory() as td:
            sp, out = os.path.join(td, "scan-state.json"), os.path.join(td, "out.json")
            t = make_table(sav_bal_now=0.0)
            t[(MK["pUSDC"]["address"], SEL["getCash"])] = B.ReadError("boom")
            rc = B.run(out, FakeRpc(t, anchor_ts=ANCHOR_TS, logs=logs), False, 14.0, 10_000_000, llama=LLAMA_OK, state_path=sp)
            self.assertEqual(rc, 2)
            self.assertFalse(os.path.exists(sp))

    def test_dlmm_harvest_detected_by_safe_balance(self):
        d = self.build(safe_now=0.5)  # the Safe received PHAR since launch
        self.assertIsNone(d["vaults"]["dlmmUsdcUsdt"]["pharAprPct"])

    def test_zero_oracle_price_refuses(self):
        t = make_table()
        t[(ORACLE, SEL["getUnderlyingPrice"] + aw(MK["pWAVAX"]["address"]))] = 0
        with self.assertRaises(B.ReadError):
            B.build(FakeRpc(t, anchor_ts=ANCHOR_TS), now=FIXED_NOW, llama=LLAMA_OK)

    def test_addresses_match_repo_json(self):
        p = os.path.join(TOOL, "..", "..", "..", "docs", "deployment-handoffs", "avalanche-pilot-addresses.json")
        if not os.path.exists(p):
            self.skipTest("addresses JSON not present (running outside the repository)")
        j = json.loads(rd(p, "r"))
        self.assertEqual(j["lending"]["controller"], B.CONTROLLER)
        for n in B.MARKETS:
            self.assertEqual(j["lending"]["markets"][n]["address"], B.MARKETS[n]["address"])
        self.assertEqual(j["vault"]["dlmmVault"]["proxy"], B.DLMM_VAULT)
        self.assertEqual(j["vault"]["wavaxVault"]["proxy"], B.SAVAX_VAULT)


class TestValidateAndWrite(unittest.TestCase):
    def good(self):
        return B.build(fake(), now=FIXED_NOW, llama=LLAMA_OK)

    def test_rejects_nan_and_negative_tvl(self):
        d = self.good()
        bad = copy.deepcopy(d)
        bad["vaults"]["savaxWavax"]["tvlUsd"] = float("nan")
        with self.assertRaises(B.ValidationError):
            B.validate(bad)
        bad = copy.deepcopy(d)
        bad["vaults"]["dlmmUsdcUsdt"]["tvlUsd"] = -1.0
        with self.assertRaises(B.ValidationError):
            B.validate(bad)
        bad = copy.deepcopy(d)
        bad["markets"]["pUSDC"]["totalSupplyUsd"] = -0.01
        with self.assertRaises(B.ValidationError):
            B.validate(bad)
        bad = copy.deepcopy(d)
        bad["prices"]["avaxUsd"] = None
        with self.assertRaises(B.ValidationError):
            B.validate(bad)

    def test_rejects_user_apy_mismatch_while_flag_false(self):
        bad = self.good()
        bad["vaults"]["savaxWavax"]["userApyPct"] = bad["vaults"]["savaxWavax"]["feesApyPct"] + 1.0
        with self.assertRaises(B.ValidationError):
            B.validate(bad)

    def test_rejects_missing_key_and_non_bool_flag(self):
        bad = self.good()
        del bad["markets"]["pWAVAX"]["collateralOnly"]
        with self.assertRaises(B.ValidationError):
            B.validate(bad)
        bad = self.good()
        bad["vaults"]["savaxWavax"]["pharCountsAsUserYield"] = 0
        with self.assertRaises(B.ValidationError):
            B.validate(bad)

    def test_write_atomic_writes_valid_json(self):
        with tempfile.TemporaryDirectory() as td:
            p = os.path.join(td, "x", "public-data.json")
            B.write_atomic(self.good(), p)
            self.assertEqual(json.loads(rd(p, "r"))["schemaVersion"], 1)
            self.assertEqual([f for f in os.listdir(os.path.dirname(p)) if f.endswith(".tmp")], [])

    def test_writer_refuses_a_failed_read_and_keeps_old_file(self):
        with tempfile.TemporaryDirectory() as td:
            p = os.path.join(td, "public-data.json")
            wr(p, '{"old": true}\n')
            before = rd(p)
            t = make_table()
            t[(MK["pUSDC"]["address"], SEL["getCash"])] = B.ReadError("getCash: rpc error: boom")  # the pUSDC cash read fails
            rc = B.run(p, FakeRpc(t, anchor_ts=ANCHOR_TS), False, 14.0, None, llama=LLAMA_OK)
            self.assertEqual(rc, 2)
            self.assertEqual(rd(p), before)
            self.assertEqual([f for f in os.listdir(td) if f.endswith(".tmp")], [])

    def test_writer_refuses_invalid_document_and_keeps_old_file(self):
        with tempfile.TemporaryDirectory() as td:
            p = os.path.join(td, "public-data.json")
            wr(p, '{"old": true}\n')
            before = rd(p)
            bad = self.good()
            bad["vaults"]["savaxWavax"]["tvlUsd"] = float("inf")
            with self.assertRaises(B.ValidationError):
                B.write_atomic(bad, p)
            self.assertEqual(rd(p), before)

    def test_run_success_returns_zero(self):
        with tempfile.TemporaryDirectory() as td:
            p = os.path.join(td, "public-data.json")
            rc = B.run(p, fake(), False, 14.0, None, llama=LLAMA_OK)
            self.assertEqual(rc, 0)
            self.assertTrue(os.path.exists(p))

    def test_rate_limit_with_long_retry_after_fails_fast_without_hammering(self):
        import email.message
        import urllib.error
        import urllib.request
        hdrs = email.message.Message()
        hdrs["Retry-After"] = "1934"
        calls = []

        def fake_urlopen(req, timeout=0):
            calls.append(1)
            raise urllib.error.HTTPError("https://secret.example/key", 429, "Too Many Requests", hdrs, None)

        orig = urllib.request.urlopen
        urllib.request.urlopen = fake_urlopen
        try:
            rpc = B.Rpc("https://secret.example/key", min_interval=0, retries=8)
            with self.assertRaises(B.ReadError) as cm:
                rpc.block_number()
        finally:
            urllib.request.urlopen = orig
        self.assertEqual(len(calls), 1)  # no retries inside the block window
        self.assertIn("Retry-After 1934", str(cm.exception))
        self.assertNotIn("secret.example", str(cm.exception))

    def test_rpc_error_message_carries_no_url(self):
        rpc = B.Rpc("https://secret.example/key-123", min_interval=0, retries=1, timeout=0.2)
        try:
            rpc.block_number()
        except B.ReadError as e:
            self.assertNotIn("secret.example", str(e))
            self.assertNotIn("key-123", str(e))


class TestSigV4(unittest.TestCase):
    def test_aws_documented_example(self):
        # AWS S3 docs, "Example: GET Object": signature f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41
        h = S3.sign_request("GET", "examplebucket.s3.amazonaws.com", "/test.txt", {}, {"Range": "bytes=0-9"}, b"",
                            "AKIAIOSFODNN7EXAMPLE", "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", "us-east-1",
                            now=datetime.datetime(2013, 5, 24, 0, 0, 0))
        self.assertIn("Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41", h["authorization"])
        self.assertIn("SignedHeaders=host;range;x-amz-content-sha256;x-amz-date", h["authorization"])

    def test_refuses_group_readable_secret_file(self):
        with tempfile.TemporaryDirectory() as td:
            p = os.path.join(td, "k")
            wr(p, "abc\n")
            os.chmod(p, 0o644)
            with self.assertRaises(SystemExit):
                S3.read_secret_file(p)
            os.chmod(p, 0o600)
            self.assertEqual(S3.read_secret_file(p), "abc")


if __name__ == "__main__":
    unittest.main()
