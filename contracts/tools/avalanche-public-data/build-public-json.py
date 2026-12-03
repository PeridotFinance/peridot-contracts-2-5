#!/usr/bin/env python3
"""Build the public data file for the Peridot Avalanche pilot frontend (schemaVersion 1).

Read-only: eth_call / eth_getBlockByNumber / eth_blockNumber (and optionally eth_getLogs) against Avalanche C-Chain, plus one GET to the
DefiLlama prices API. No signing, no key, no transaction. Python 3 standard library only (the repository's operator code is Node, but this job
runs on a bare Droplet once a day and needs no dependency; the order-keeper Droplet already has python3).

RPC URL: ONLY from the environment variable AVALANCHE_MAINNET_RPC_URL when set, else the public endpoint https://api.avax.network/ext/bc/C/rpc.
The URL is never printed, logged or written (errors carry the method name and the HTTP code only).

Usage:
  build-public-json.py --out /var/lib/peridot-public/public-data.json
  build-public-json.py --out - --min-window-days 14
Exit codes: 0 written, 2 refused (a read failed or validation failed; the existing file is left untouched).

Everything is measured at ONE pinned block (head - 2) so the numbers are mutually consistent.
"""
from __future__ import annotations

import argparse
import datetime
import json
import math
import os
import socket
import sys
import tempfile
import time
import urllib.error
import urllib.request
from typing import Any, Dict, List, Optional, Tuple

# IPv4 only: on the operator machine an IPv6 attempt can hang ~16 s per request.
_orig_getaddrinfo = socket.getaddrinfo


def _ipv4_only(host, port, family=0, type=0, proto=0, flags=0):  # noqa: A002
    return _orig_getaddrinfo(host, port, socket.AF_INET, type, proto, flags)


socket.getaddrinfo = _ipv4_only

SCHEMA_VERSION = 1
CHAIN_ID = 43114
PUBLIC_RPC = "https://api.avax.network/ext/bc/C/rpc"
DEFILLAMA = "https://coins.llama.fi/prices/current/avax:%s"
PINNED_BLOCK_LAG = 2  # read at head - 2 so every call sees the same, settled block
NAV_NOISE_BAND_PCT = {"dlmm": 0.20}  # the DLMM vault's NAV is marked with two Chainlink feeds; measured 0.14 % peak-to-peak noise with no deposits (see the measurement doc)
USER_SHARE = 0.90  # share of the harvested PHAR the distributor passes to depositors (default userBps 9000, avalanche-dlmm-vault-frontend-handoff.md section 12)

# ---------------------------------------------------------------------------------------------------------------------
# Addresses: copied from docs/deployment-handoffs/avalanche-pilot-addresses.json (a unit test checks they are identical).
# ---------------------------------------------------------------------------------------------------------------------
CONTROLLER = "0xbE938cD7C25E0E4d0604Fa3F9f0a8b5b67b3D51A"
PHAR = "0x13A466998Ce03Db73aBc2d4DF3bBD845Ed1f28E7"
XPHAR = "0xE8164Ea89665DAb7a553e667F81F30CfDA736B9A"
VOTER = "0x922b9Ca8e2207bfB850B6FF647c054d4b58a2Aa7"
PHAR_WAVAX_VAMM = "0x0afdee8162ccead9ac6a30c94f691e6e7d1af670"  # deepest on-chain PHAR market (legacy vAMM), used only as a price cross-check
WAVAX = "0xB31f66AA3C1e785363F0875A1B74E27b85FD66c7"

MARKETS = {
    "pUSDC": {"address": "0x0f7849CD9E54ffb027aacaEec82007cca9470098", "decimals": 6},
    "pWAVAX": {"address": "0x12f1F4Fc057a76f473B781ce2Fa88E55ef8581B1", "decimals": 18},
    "bpPHAR-USDC": {"address": "0x696Cd6f727cD3D35DB22044b12cD2ffB41c6a667", "decimals": 6},
}
DLMM_VAULT = "0x278B1b625C74B1926C5F989ddE601f3C5Ba27f7D"
SAVAX_VAULT = "0xe9a53f0077f9cf767a95Ce75Da483E906eE190E8"

# Launch anchors (the "since launch" window starts here). Both were found on chain (see the measurement document):
#  dlmmUsdcUsdt: block of the first deposit (the 17 USDC team seed; proxy created at block 100,483,671): supply 0 -> 17.000000 shares, NAV 17.000000 USDC.
#  savaxWavax:   block at which the R3 code is live and the seed is in (opening 99,856,007, R3 upgrade 99,856,067); supply is 2.948443 shares from here on.
VAULTS = {
    "dlmmUsdcUsdt": {
        "address": DLMM_VAULT, "kind": "dlmm", "decimals": 6, "asset": "USDC",
        "anchorBlock": 100487015, "anchorLabel": "first deposit, 16 Nov 2026 15:13 UTC",
    },
    "savaxWavax": {
        "address": SAVAX_VAULT, "kind": "r3", "decimals": 18, "asset": "WAVAX",
        "anchorBlock": 99856067, "anchorLabel": "R3 live and seed deposited, 9 Nov 2026 14:07 UTC",
    },
}

# ---------------------------------------------------------------------------------------------------------------------
# 4-byte selectors (cast sig) and event topics. Hard-coded because the standard library has no keccak256.
# ---------------------------------------------------------------------------------------------------------------------
SEL = {
    "totalAssets": "01e1d114", "totalSupply": "18160ddd", "convertToAssets": "07a2d13a", "depositCap": "dbd5edc7",
    "getCash": "3b1d21a2", "totalBorrows": "47bd3718", "totalReserves": "8f840ddd", "exchangeRateStored": "182df0f5",
    "supplyRatePerBlock": "ae9d70b0", "borrowRatePerBlock": "f8f9da28", "interestRateModel": "f3fdb15a",
    "blocksPerYear": "a385fb96", "borrowCaps": "4a584432", "borrowCashFloor": "407076f7", "markets": "8e8f294b",
    "borrowGuardianPaused": "6d154ea5", "mintGuardianPaused": "731f0c2b", "oracle": "7dc0d1d0",
    "getUnderlyingPrice": "fc57d4df", "balanceOf": "70a08231", "earned": "3e491d47", "tokenId": "17d70f7c",
    "getPendingRewards": "566aff6a", "bandState": "ba056504", "getReserves": "0902f1ac", "token0": "0dfe1681",
    "lastRebalanceAt": "2cea13f9", "pool": "16f0115b", "gaugeForPool": "2045be90", "owner": "8da5cb5b", "rewarder": "dcc3e06e",
}
TOPIC_TRANSFER = "0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef"


class ScanState:
    """Cumulative harvest bookkeeping kept between daily runs, so the log scan never restarts from launch.

    {"version": 1, "forwarded": {"<vault key>": {"wei": int, "scannedTo": block}}}. Updates are staged during a build and committed only after the JSON
    file was written successfully (a refused run does not advance the cursor)."""

    def __init__(self, path: Optional[str]):
        self.path = path
        self.data: Dict[str, Any] = {"version": 1, "forwarded": {}}
        self.staged: Dict[str, Dict[str, int]] = {}
        if path and os.path.exists(path):
            try:
                with open(path, "r", encoding="utf-8") as fh:
                    d = json.load(fh)
                if d.get("version") == 1 and isinstance(d.get("forwarded"), dict):
                    self.data = d
            except (OSError, ValueError):
                raise ReadError("scan state file %s is unreadable: refusing (fix or delete it)" % os.path.basename(path))

    def get(self, key: str) -> Optional[Dict[str, int]]:
        e = self.data["forwarded"].get(key)
        return e if isinstance(e, dict) and "wei" in e and "scannedTo" in e else None

    def stage(self, key: str, wei: int, scanned_to: int) -> None:
        self.staged[key] = {"wei": int(wei), "scannedTo": int(scanned_to)}

    def commit(self) -> None:
        if not self.path or not self.staged:
            return
        self.data["forwarded"].update(self.staged)
        d = os.path.dirname(os.path.abspath(self.path))
        os.makedirs(d, exist_ok=True)
        fd, tmp = tempfile.mkstemp(prefix=".scan-state.", suffix=".tmp", dir=d)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(self.data, fh)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp, self.path)
        self.staged = {}


class ReadError(Exception):
    """A required chain or price read failed. The build refuses to write a file."""


class ValidationError(Exception):
    """The built document violates the schema or a sanity rule. The build refuses to write a file."""


# ---------------------------------------------------------------------------------------------------------------------
# RPC
# ---------------------------------------------------------------------------------------------------------------------
class Rpc:
    def __init__(self, url: str, min_interval: float = 0.15, retries: int = 8, timeout: float = 25.0):
        self._url = url  # private: never printed
        self.min_interval = min_interval
        self.retries = retries
        self.timeout = timeout
        self._last = 0.0
        self.calls = 0

    def _post(self, method: str, params: list) -> Any:
        body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode()
        last = "unknown"
        for attempt in range(self.retries):
            wait = self.min_interval - (time.time() - self._last)
            if wait > 0:
                time.sleep(wait)
            self._last = time.time()
            self.calls += 1
            try:
                req = urllib.request.Request(self._url, body, {"Content-Type": "application/json", "User-Agent": "public-data-job/1"})
                with urllib.request.urlopen(req, timeout=self.timeout) as r:
                    reply = json.load(r)
                if "error" in reply:
                    err = reply["error"]
                    msg = str(err.get("message", ""))[:120] if isinstance(err, dict) else "error"
                    raise ReadError("%s: rpc error: %s" % (method, msg))  # not retried: a reverting eth_call will revert again
                return reply["result"]
            except ReadError:
                raise
            except urllib.error.HTTPError as e:
                last = "HTTP %d" % e.code
                if e.code == 429:
                    # The public endpoint sits behind Cloudflare and answers 429 with Retry-After of tens of minutes; retrying inside that window only
                    # prolongs the block. Honour short waits, fail fast on long ones (the daily run then keeps yesterday's file and tries tomorrow).
                    try:
                        wait_s = int(e.headers.get("Retry-After", "0"))
                    except (TypeError, ValueError):
                        wait_s = 0
                    if wait_s > 90:
                        raise ReadError("%s: rate limited by the endpoint (HTTP 429, Retry-After %d s): not retrying" % (method, wait_s))
                    if wait_s > 0:
                        time.sleep(wait_s)
                        continue
            except Exception as e:  # noqa: BLE001  (timeouts, resets, bad JSON)
                last = type(e).__name__
            time.sleep(min(30.0, 2.0 ** (attempt + 1)))  # 2, 4, 8, 16, 30 ... s: the public endpoint rate-limits (HTTP 429)
        raise ReadError("%s failed after %d attempts (%s)" % (method, self.retries, last))

    def eth_call(self, to: str, data: str, block: int) -> str:
        return self._post("eth_call", [{"to": to, "data": data}, hex(block)])

    def block_number(self) -> int:
        return int(self._post("eth_blockNumber", []), 16)

    def block_ts(self, block: int) -> int:
        b = self._post("eth_getBlockByNumber", [hex(block), False])
        if not b:
            raise ReadError("block %d not found" % block)
        return int(b["timestamp"], 16)

    def get_logs(self, params: dict) -> list:
        return self._post("eth_getLogs", [params])


def make_rpc_from_env() -> Rpc:
    url = os.environ.get("AVALANCHE_MAINNET_RPC_URL", "").strip() or PUBLIC_RPC
    return Rpc(url)


# ---------------------------------------------------------------------------------------------------------------------
# ABI helpers
# ---------------------------------------------------------------------------------------------------------------------
def a_addr(a: str) -> str:
    return a.lower().replace("0x", "").rjust(64, "0")


def a_uint(n: int) -> str:
    return "%064x" % n


def cd(name: str, *args: str) -> str:
    return "0x" + SEL[name] + "".join(args)


def words(h: str) -> List[int]:
    h = h[2:] if h.startswith("0x") else h
    if len(h) % 64 != 0 or not h:
        raise ReadError("unexpected return data length %d" % len(h))
    return [int(h[i:i + 64], 16) for i in range(0, len(h), 64)]


def call_uint(rpc, to: str, data: str, block: int, idx: int = 0) -> int:
    w = words(rpc.eth_call(to, data, block))
    if idx >= len(w):
        raise ReadError("short return data")
    return w[idx]


def call_addr(rpc, to: str, data: str, block: int) -> str:
    return "0x%040x" % call_uint(rpc, to, data, block)


def getPending_data(user: str, ids: List[int]) -> str:
    # getPendingRewards(address user, uint256[] ids): head = user, offset 0x40; tail = len, items
    return cd("getPendingRewards", a_addr(user), a_uint(0x40), a_uint(len(ids)), "".join(a_uint(i) for i in ids))


# ---------------------------------------------------------------------------------------------------------------------
# Pure maths (unit tested)
# ---------------------------------------------------------------------------------------------------------------------
def apy_from_rate_per_block(rate_mantissa: int, blocks_per_year: int) -> float:
    """Compound-style APY in percent: ((rate * blocksPerDay) + 1) ** 365 - 1, with blocksPerDay = blocksPerYear / 365 and rate in 1e18."""
    if blocks_per_year <= 0:
        raise ValueError("blocks_per_year must be positive")
    per_day = (rate_mantissa / 1e18) * (blocks_per_year / 365.0)
    return ((1.0 + per_day) ** 365 - 1.0) * 100.0


def annualise_ratio(ratio: float, window_days: float) -> float:
    """Compounded annualisation of a growth ratio (end/start) observed over window_days, in percent. 1.0 -> 0.0."""
    if not (ratio > 0 and math.isfinite(ratio)):
        raise ValueError("ratio must be positive and finite")
    if not (window_days > 0 and math.isfinite(window_days)):
        raise ValueError("window_days must be positive and finite")
    return (ratio ** (365.0 / window_days) - 1.0) * 100.0


def fees_apy_pct(px_now: float, px_start: float, window_days: float, noise_band_pct: float = 0.0) -> Optional[float]:
    """APY (compounded, percent) of the share-price change; None when the change is inside the NAV noise band (no signal to annualise)."""
    change_pct = (px_now / px_start - 1.0) * 100.0
    if abs(change_pct) < noise_band_pct:
        return None
    return annualise_ratio(px_now / px_start, window_days)


def annualise_apr(income_usd: float, avg_tvl_usd: float, window_days: float) -> float:
    """Simple (non-compounded) annualised rate of an income stream, in percent."""
    if not (avg_tvl_usd > 0 and window_days > 0):
        raise ValueError("avg_tvl_usd and window_days must be positive")
    return income_usd / avg_tvl_usd * (365.0 / window_days) * 100.0


def user_apy(fees_apy_pct: Optional[float], phar_apr_pct: Optional[float], phar_counts: bool, user_share: float = USER_SHARE) -> Optional[float]:
    """userApyPct = fees part, plus the depositors' share (90 %) of the PHAR part only when pharCountsAsUserYield is true."""
    if fees_apy_pct is None:
        return None
    if not phar_counts:
        return fees_apy_pct
    if phar_apr_pct is None:
        return None  # the flag says PHAR counts but it could not be measured: refuse to publish a half answer
    return fees_apy_pct + user_share * phar_apr_pct


def split_pct(fees_apy_pct: Optional[float], phar_apr_pct: Optional[float]) -> Tuple[Optional[float], Optional[float]]:
    """Split of the TOTAL (fees + PHAR) into percentages. (None, None) when either is unknown or the total is not positive."""
    if fees_apy_pct is None or phar_apr_pct is None:
        return None, None
    total = fees_apy_pct + phar_apr_pct
    if total <= 0:
        return None, None
    return fees_apy_pct / total * 100.0, phar_apr_pct / total * 100.0


def usd(units: int, decimals: int, usd_per_whole: float) -> float:
    return units / (10 ** decimals) * usd_per_whole


def price_to_usd_per_whole(price_1e: int, decimals: int) -> float:
    """Comptroller oracle convention: getUnderlyingPrice returns USD per whole token scaled by 10 ** (36 - decimals)."""
    return price_1e / 10 ** (36 - decimals)


def r(x: Optional[float], nd: int) -> Optional[float]:
    return None if x is None else round(float(x), nd)


# ---------------------------------------------------------------------------------------------------------------------
# Reads
# ---------------------------------------------------------------------------------------------------------------------
def read_market(rpc, name: str, oracle: str, irm_blocks_per_year: int, blk: int) -> Dict[str, Any]:
    m = MARKETS[name]
    addr, dec = m["address"], m["decimals"]
    total_ptokens = call_uint(rpc, addr, cd("totalSupply"), blk)
    exch = call_uint(rpc, addr, cd("exchangeRateStored"), blk)
    cash = call_uint(rpc, addr, cd("getCash"), blk)
    borrows = call_uint(rpc, addr, cd("totalBorrows"), blk)
    reserves = call_uint(rpc, addr, cd("totalReserves"), blk)
    supply_rate = call_uint(rpc, addr, cd("supplyRatePerBlock"), blk)
    borrow_rate = call_uint(rpc, addr, cd("borrowRatePerBlock"), blk)
    cap = call_uint(rpc, CONTROLLER, cd("borrowCaps", a_addr(addr)), blk)
    floor = call_uint(rpc, CONTROLLER, cd("borrowCashFloor", a_addr(addr)), blk)
    cf = call_uint(rpc, CONTROLLER, cd("markets", a_addr(addr)), blk, idx=1)
    bpaused = call_uint(rpc, CONTROLLER, cd("borrowGuardianPaused", a_addr(addr)), blk) != 0
    price = call_uint(rpc, oracle, cd("getUnderlyingPrice", a_addr(addr)), blk)
    if price == 0:
        raise ReadError("oracle price for %s is 0 (stale feed): refusing to publish" % name)
    return {
        "address": addr, "decimals": dec, "supply_units": total_ptokens * exch // 10 ** 18, "cash": cash, "borrows": borrows,
        "reserves": reserves, "supply_rate": supply_rate, "borrow_rate": borrow_rate, "cap": cap, "floor": floor,
        "cf": cf, "borrow_paused": bpaused, "usd_per_whole": price_to_usd_per_whole(price, dec), "blocks_per_year": irm_blocks_per_year,
    }


def market_json(name: str, d: Dict[str, Any], vault_tvl_usd: Optional[float] = None) -> Dict[str, Any]:
    dec, px = d["decimals"], d["usd_per_whole"]
    denom = d["cash"] + d["borrows"] - d["reserves"]
    util = (d["borrows"] / denom * 100.0) if denom > 0 else 0.0
    cap_usd = usd(d["cap"], dec, px) if d["cap"] else None  # 0 means "no cap" in the controller
    floor_usd = usd(d["floor"], dec, px)
    if d["borrow_paused"]:
        borrowable_units = 0
    else:
        room = (d["cap"] - d["borrows"]) if d["cap"] else d["cash"]
        borrowable_units = max(0, min(room, d["cash"] - d["floor"]))
    out: Dict[str, Any] = {
        "address": d["address"],
        "supplyApyPct": r(apy_from_rate_per_block(d["supply_rate"], d["blocks_per_year"]), 4),
        "borrowApyPct": r(apy_from_rate_per_block(d["borrow_rate"], d["blocks_per_year"]), 4),
        "totalSupplyUsd": r(usd(d["supply_units"], dec, px), 6),
        "totalBorrowsUsd": r(usd(d["borrows"], dec, px), 6),
        "cashUsd": r(usd(d["cash"], dec, px), 6),
        "utilizationPct": r(util, 4),
        "borrowCapUsd": r(cap_usd, 6),
        "cashFloorUsd": r(floor_usd, 6),
        "borrowableNowUsd": r(usd(borrowable_units, dec, px), 6),
    }
    cf_pct = d["cf"] / 1e18 * 100.0
    if name == "pWAVAX":
        out["collateralOnly"] = bool(d["borrow_paused"])
        out["collateralFactorPct"] = r(cf_pct, 4)
    elif name == "bpPHAR-USDC":
        out["collateralFactorPct"] = r(cf_pct, 4)
        out["borrowable"] = bool((not d["borrow_paused"]) and borrowable_units > 0)
        out["underlyingVault"] = DLMM_VAULT
        out["vaultTvlUsd"] = r(vault_tvl_usd, 6)
    return out


def phar_price_llama() -> Tuple[float, Optional[float]]:
    """(price, confidence) from DefiLlama coins API. Raises ReadError."""
    try:
        req = urllib.request.Request(DEFILLAMA % PHAR, headers={"User-Agent": "public-data-job/1"})
        with urllib.request.urlopen(req, timeout=20) as r_:
            j = json.load(r_)
        c = j["coins"]["avax:" + PHAR]
        p = float(c["price"])
        if not (p > 0 and math.isfinite(p)):
            raise ValueError("bad price")
        return p, (float(c["confidence"]) if "confidence" in c else None)
    except Exception as e:  # noqa: BLE001
        raise ReadError("DefiLlama PHAR price failed (%s)" % type(e).__name__)


def phar_price_onchain(rpc, blk: int, avax_usd: float) -> float:
    """Mid price of the legacy PHAR/WAVAX vAMM (reserve ratio, fee ignored) times the protocol's AVAX price."""
    w = words(rpc.eth_call(PHAR_WAVAX_VAMM, "0x" + SEL["getReserves"], blk))
    t0 = call_addr(rpc, PHAR_WAVAX_VAMM, "0x" + SEL["token0"], blk).lower()
    r0, r1 = w[0], w[1]
    if r0 <= 0 or r1 <= 0:
        raise ReadError("PHAR vAMM has no reserves")
    if t0 == PHAR.lower():
        phar_r, wavax_r = r0, r1
    elif t0 == WAVAX.lower():
        phar_r, wavax_r = r1, r0
    else:
        raise ReadError("PHAR vAMM token0 is neither PHAR nor WAVAX")
    return (wavax_r / phar_r) * avax_usd  # both 18 decimals


def scan_forwarded_phar(rpc, vault: str, receiver: str, from_block: int, to_block: int, chunk: int) -> int:
    """Sum of PHAR Transfer(vault -> receiver) in [from_block, to_block]: the PHAR a harvest forwarded to the Safe. Needs a log-friendly RPC
    (chunk 100 on the public endpoint, 10,000+ on a provider)."""
    total = 0
    b = from_block
    topic_from = "0x" + a_addr(vault)
    topic_to = "0x" + a_addr(receiver)
    while b <= to_block:
        e = min(to_block, b + chunk - 1)
        logs = rpc.get_logs({"fromBlock": hex(b), "toBlock": hex(e), "address": PHAR, "topics": [TOPIC_TRANSFER, topic_from, topic_to]})
        for lg in logs:
            total += int(lg["data"], 16)
        b = e + 1
    return total


# ---------------------------------------------------------------------------------------------------------------------
# Vault measurement
# ---------------------------------------------------------------------------------------------------------------------
def read_vault_state(rpc, v: Dict[str, Any], blk: int) -> Dict[str, Any]:
    addr, dec = v["address"], v["decimals"]
    return {
        "ta": call_uint(rpc, addr, cd("totalAssets"), blk),
        "supply": call_uint(rpc, addr, cd("totalSupply"), blk),
        "px": call_uint(rpc, addr, cd("convertToAssets", a_uint(10 ** dec * 10 ** 6)), blk) / (10 ** dec * 10 ** 6),
    }


def measure_phar(rpc, v: Dict[str, Any], blk: int, anchor: int, scan: Optional[int], key: str = "", state: Optional[ScanState] = None) -> Tuple[Optional[float], List[str]]:
    """PHAR (whole tokens) earned by the vault between the anchor block and blk, and notes. None when it cannot be measured.

    earned = (vault PHAR balance now - at anchor) + (gauge/rewarder pending now - at anchor) + PHAR the Safe received from the vault (harvests).
    The harvest term is detected cheaply and summed from logs only when `scan` (log chunk size) is set; otherwise a detected harvest makes the
    figure None (refuse a half answer) instead of guessing."""
    notes: List[str] = []
    addr = v["address"]
    owner = call_addr(rpc, addr, cd("owner"), blk)
    bal_now = call_uint(rpc, PHAR, cd("balanceOf", a_addr(addr)), blk)
    bal_start = call_uint(rpc, PHAR, cd("balanceOf", a_addr(addr)), anchor)
    safe_now = call_uint(rpc, PHAR, cd("balanceOf", a_addr(owner)), blk)
    safe_start = call_uint(rpc, PHAR, cd("balanceOf", a_addr(owner)), anchor)
    x_now = call_uint(rpc, XPHAR, cd("balanceOf", a_addr(addr)), blk)
    if v["kind"] == "r3":
        tid_now = call_uint(rpc, addr, cd("tokenId"), blk)
        tid_start = call_uint(rpc, addr, cd("tokenId"), anchor)
        pool = call_addr(rpc, addr, cd("pool"), blk)
        gauge = call_addr(rpc, VOTER, cd("gaugeForPool", a_addr(pool)), blk)
        pend_now = call_uint(rpc, gauge, cd("earned", a_addr(PHAR), a_uint(tid_now)), blk)
        pend_start = call_uint(rpc, gauge, cd("earned", a_addr(PHAR), a_uint(tid_start)), anchor)
        x_pend = call_uint(rpc, gauge, cd("earned", a_addr(XPHAR), a_uint(tid_now)), blk)
        harvest_seen = bal_now < bal_start or safe_now != safe_start  # the Safe trigger also catches a harvest followed by auto-claims that lifted the balance back
        if tid_now != tid_start:
            notes.append("the position NFT changed (rebalance) since the anchor; earlier rewards were claimed into the vault balance and are counted there")
        if bal_start > 0:
            notes.append("%.6f PHAR already sat in the vault at the anchor (accrued before launch) and is excluded" % (bal_start / 1e18))
    else:
        ids_w = words(rpc.eth_call(addr, cd("bandState"), blk))
        lower, upper, _active, has_band, out_of_range = ids_w[0], ids_w[1], ids_w[2], bool(ids_w[3]), bool(ids_w[4])
        rewarder = call_addr(rpc, addr, cd("rewarder"), blk)
        ids = list(range(lower, upper + 1)) if has_band and upper >= lower and upper - lower < 64 else []
        pend_now = call_uint(rpc, rewarder, getPending_data(addr, ids), blk) if ids else 0
        pend_start = 0  # the vault was empty before its first deposit (the anchor): nothing could have accrued
        x_pend = 0
        harvest_seen = safe_now != safe_start
        if out_of_range:
            notes.append("the vault's price band is out of range now: no fees and no PHAR accrue until a re-centre")
        if call_uint(rpc, addr, cd("lastRebalanceAt"), blk) != 0:
            notes.append("the vault has re-centred since launch; PHAR of earlier bands is counted through the vault balance and harvest transfers only")
    if x_now or x_pend:
        notes.append("xPHAR present (vault %.6f, pending %.6f) and NOT included in the PHAR figure" % (x_now / 1e18, x_pend / 1e18))
    forwarded = 0
    prior = state.get(key) if (state and key) else None
    if harvest_seen or prior:
        if scan:
            start_blk = (prior["scannedTo"] + 1) if prior else anchor
            forwarded = (prior["wei"] if prior else 0) + scan_forwarded_phar(rpc, addr, owner, start_blk, blk, scan)
            if state and key:
                state.stage(key, forwarded, blk)
            notes.append("harvests summed from PHAR Transfer logs (vault -> Safe): %.6f PHAR%s" % (forwarded / 1e18, " (cursor resumed)" if prior else ""))
        else:
            notes.append("a harvest or a Safe PHAR movement was detected since launch and the log scan is off: PHAR not measured")
            return None, notes
    earned = (bal_now - bal_start) + (pend_now - pend_start) + forwarded
    if earned < 0:
        notes.append("PHAR bookkeeping went negative (%d wei): not published" % earned)
        return None, notes
    return earned / 1e18, notes


def build_vault(rpc, key: str, v: Dict[str, Any], blk: int, blk_ts: int, asset_usd: float, phar_usd: Optional[float],
                phar_counts: bool, min_window_days: float, scan: Optional[int], state: Optional[ScanState] = None) -> Dict[str, Any]:
    dec = v["decimals"]
    now = read_vault_state(rpc, v, blk)
    start = read_vault_state(rpc, v, v["anchorBlock"])
    cap = call_uint(rpc, v["address"], cd("depositCap"), blk)
    window_days = (blk_ts - rpc.block_ts(v["anchorBlock"])) / 86400.0
    if window_days <= 0:
        raise ReadError("window is not positive")
    tvl_usd = usd(now["ta"], dec, asset_usd)
    room_usd = usd(max(0, cap - now["ta"]), dec, asset_usd)
    notes: List[str] = ["window %.1f days from the %s" % (window_days, v["anchorLabel"])]
    if window_days < 30:
        notes.append("short window (%.1f d < 30 d): annualised figures are extrapolations, not promises" % window_days)
    if window_days < min_window_days:
        fees_apy = None
        notes.append("window shorter than the %.0f-day minimum: fees APY not published" % min_window_days)
    else:
        band = NAV_NOISE_BAND_PCT.get(v["kind"], 0.0)
        fees_apy = fees_apy_pct(now["px"], start["px"], window_days, band)
        if fees_apy is None:
            notes.append("share price changed %.3f %% since launch, inside the +-%.2f %% NAV noise band: no fee income is distinguishable, fees APY not published" % (
                (now["px"] / start["px"] - 1.0) * 100.0, band))
    if key == "dlmmUsdcUsdt":
        notes.append("share price is an oracle-marked NAV (two Chainlink feeds) and moves by about 0.1 to 0.2 % between reads: over a short window it is noise, not income")
    else:
        notes.append("share price is in WAVAX; the sAVAX half of the position appreciates with the staking rate, which is part of this figure and is not trading fee income")
    phar_apr = None
    phar_amount, pn = measure_phar(rpc, v, blk, v["anchorBlock"], scan, key, state)
    notes.extend(pn)
    if phar_usd is None:
        notes.append("PHAR price unavailable: PHAR APR not published")
    elif phar_amount is not None:
        avg_tvl_usd = (now["ta"] + start["ta"]) / 2.0 / 10 ** dec * asset_usd
        if avg_tvl_usd > 0:
            phar_apr = annualise_apr(phar_amount * phar_usd, avg_tvl_usd, window_days)
        notes.append("PHAR earned over the window %.6f (USD %.4f at %.5f); claimed-or-pending, NOT yet user yield: the distributor is not live" % (
            phar_amount, phar_amount * phar_usd, phar_usd))
    if window_days < min_window_days:
        phar_apr = None
    ua = user_apy(fees_apy, phar_apr, phar_counts)
    if not phar_counts:
        notes.append("pharCountsAsUserYield is false: userApyPct is the fees part only")
    return {
        "address": v["address"],
        "tvlUsd": r(tvl_usd, 6),
        "depositCapUsd": r(usd(cap, dec, asset_usd), 6),
        "roomUsd": r(room_usd, 6),
        "sharePrice": r(now["px"], 9),
        "feesApyPct": r(fees_apy, 4),
        "pharAprPct": r(phar_apr, 4),
        "pharCountsAsUserYield": bool(phar_counts),
        "userApyPct": r(ua, 4),
        "windowDays": r(window_days, 4),
        "notes": "; ".join(notes),
    }


# ---------------------------------------------------------------------------------------------------------------------
# Build, validate, write
# ---------------------------------------------------------------------------------------------------------------------
def build(rpc, now: Optional[datetime.datetime] = None, phar_counts: bool = False, min_window_days: float = 14.0,
          scan: Optional[int] = None, llama=phar_price_llama, state: Optional[ScanState] = None) -> Dict[str, Any]:
    now = now or datetime.datetime.utcnow()
    head = rpc.block_number()
    blk = head - PINNED_BLOCK_LAG
    blk_ts = rpc.block_ts(blk)
    oracle = call_addr(rpc, CONTROLLER, cd("oracle"), blk)
    irm = call_addr(rpc, MARKETS["pUSDC"]["address"], cd("interestRateModel"), blk)
    bpy = call_uint(rpc, irm, cd("blocksPerYear"), blk)
    raw = {n: read_market(rpc, n, oracle, bpy, blk) for n in MARKETS}
    avax_usd = raw["pWAVAX"]["usd_per_whole"]
    usdc_usd = raw["pUSDC"]["usd_per_whole"]

    notes: List[str] = []
    phar_usd: Optional[float] = None
    llama_p: Optional[float] = None
    try:
        llama_p, conf = llama()
        phar_usd = llama_p
        if conf is not None and conf < 0.9:
            notes.append("DefiLlama PHAR price confidence %.2f is low" % conf)
    except ReadError as e:
        notes.append(str(e))
    try:
        chain_p = phar_price_onchain(rpc, blk, avax_usd)
        if llama_p is None:
            phar_usd = chain_p
            notes.append("PHAR price from the on-chain PHAR/WAVAX vAMM mid (DefiLlama unavailable)")
        elif abs(chain_p - llama_p) / llama_p > 0.10:
            notes.append("PHAR price: DefiLlama %.5f and the on-chain vAMM mid %.5f differ by more than 10 %%" % (llama_p, chain_p))
    except ReadError as e:
        notes.append("PHAR on-chain cross-check unavailable (%s)" % e)
    notes.append("PHAR price source: DefiLlama coins API (primary), PHAR/WAVAX legacy vAMM mid times the protocol AVAX price (cross-check)")

    dlmm = build_vault(rpc, "dlmmUsdcUsdt", VAULTS["dlmmUsdcUsdt"], blk, blk_ts, usdc_usd, phar_usd, phar_counts, min_window_days, scan, state)
    savax = build_vault(rpc, "savaxWavax", VAULTS["savaxWavax"], blk, blk_ts, avax_usd, phar_usd, phar_counts, min_window_days, scan, state)

    markets = {n: market_json(n, raw[n], vault_tvl_usd=dlmm["tvlUsd"]) for n in MARKETS}
    notes.append("rates are per-block rates compounded daily over 365 days (Compound convention) with the interest rate model's blocksPerYear; supply APY is 0 while nothing is borrowed")
    notes.append("percentages are numbers (7.5 means 7.5 %); USD values are plain numbers; vault sharePrice is in units of the vault's deposit asset (USDC or WAVAX) per share")
    notes.append("pilot: caps and balances are tiny; yield figures are measured since launch on a few dollars and are not a forecast")
    return {
        "schemaVersion": SCHEMA_VERSION,
        "updatedAt": now.replace(microsecond=0).isoformat() + "Z",
        "chainId": CHAIN_ID,
        "block": blk,
        "prices": {"pharUsd": r(phar_usd, 8), "avaxUsd": r(avax_usd, 6), "usdcUsd": r(usdc_usd, 6)},
        "markets": markets,
        "vaults": {"dlmmUsdcUsdt": dlmm, "savaxWavax": savax},
        "notes": notes,
    }


MARKET_KEYS = ["address", "supplyApyPct", "borrowApyPct", "totalSupplyUsd", "totalBorrowsUsd", "cashUsd", "utilizationPct", "borrowCapUsd", "cashFloorUsd", "borrowableNowUsd"]
MARKET_EXTRA = {"pUSDC": [], "pWAVAX": ["collateralOnly", "collateralFactorPct"], "bpPHAR-USDC": ["collateralFactorPct", "borrowable", "underlyingVault", "vaultTvlUsd"]}
VAULT_KEYS = ["address", "tvlUsd", "depositCapUsd", "roomUsd", "sharePrice", "feesApyPct", "pharAprPct", "pharCountsAsUserYield", "userApyPct", "windowDays", "notes"]
NULLABLE_VAULT = {"feesApyPct", "pharAprPct", "userApyPct"}


def _walk_numbers(o: Any, path: str, errs: List[str]) -> None:
    if isinstance(o, dict):
        for k, x in o.items():
            _walk_numbers(x, path + "." + str(k), errs)
    elif isinstance(o, list):
        for i, x in enumerate(o):
            _walk_numbers(x, "%s[%d]" % (path, i), errs)
    elif isinstance(o, float) and not math.isfinite(o):
        errs.append("%s is not finite" % path)


def _is_num(x: Any) -> bool:
    return isinstance(x, (int, float)) and not isinstance(x, bool) and math.isfinite(x)


def validate(doc: Dict[str, Any]) -> None:
    errs: List[str] = []
    _walk_numbers(doc, "$", errs)
    if doc.get("schemaVersion") != SCHEMA_VERSION:
        errs.append("schemaVersion")
    if doc.get("chainId") != CHAIN_ID:
        errs.append("chainId")
    if not (isinstance(doc.get("block"), int) and doc["block"] > 0):
        errs.append("block")
    try:
        datetime.datetime.strptime(str(doc.get("updatedAt")), "%Y-%m-%dT%H:%M:%SZ")
    except ValueError:
        errs.append("updatedAt format")
    p = doc.get("prices", {})
    for k in ("avaxUsd", "usdcUsd"):
        if not (_is_num(p.get(k)) and p[k] > 0):
            errs.append("prices.%s must be a positive number" % k)
    if p.get("pharUsd") is not None and not (_is_num(p["pharUsd"]) and p["pharUsd"] > 0):
        errs.append("prices.pharUsd must be null or positive")
    mk = doc.get("markets", {})
    for name, extra in MARKET_EXTRA.items():
        m = mk.get(name)
        if not isinstance(m, dict):
            errs.append("markets.%s missing" % name)
            continue
        for k in MARKET_KEYS + extra:
            if k not in m:
                errs.append("markets.%s.%s missing" % (name, k))
        for k in MARKET_KEYS[1:]:
            v = m.get(k)
            if k == "borrowCapUsd" and v is None:
                continue  # controller cap 0 = no cap
            if not (_is_num(v) and v >= 0):
                errs.append("markets.%s.%s must be a non-negative number" % (name, k))
        if _is_num(m.get("utilizationPct")) and m["utilizationPct"] > 100.0:
            errs.append("markets.%s.utilizationPct above 100" % name)
        if name == "bpPHAR-USDC" and not (_is_num(m.get("vaultTvlUsd")) and m["vaultTvlUsd"] >= 0):
            errs.append("markets.bpPHAR-USDC.vaultTvlUsd")
    vs = doc.get("vaults", {})
    for name in ("dlmmUsdcUsdt", "savaxWavax"):
        v = vs.get(name)
        if not isinstance(v, dict):
            errs.append("vaults.%s missing" % name)
            continue
        for k in VAULT_KEYS:
            if k not in v:
                errs.append("vaults.%s.%s missing" % (name, k))
        for k in ("tvlUsd", "depositCapUsd", "roomUsd"):
            if not (_is_num(v.get(k)) and v[k] >= 0):
                errs.append("vaults.%s.%s must be a non-negative number" % (name, k))
        if not (_is_num(v.get("sharePrice")) and v["sharePrice"] > 0):
            errs.append("vaults.%s.sharePrice must be positive" % name)
        if not (_is_num(v.get("windowDays")) and v["windowDays"] > 0):
            errs.append("vaults.%s.windowDays must be positive" % name)
        if not isinstance(v.get("pharCountsAsUserYield"), bool):
            errs.append("vaults.%s.pharCountsAsUserYield must be boolean" % name)
        for k in NULLABLE_VAULT:
            if v.get(k) is not None and not _is_num(v[k]):
                errs.append("vaults.%s.%s must be null or a number" % (name, k))
        if _is_num(v.get("pharAprPct")) and v["pharAprPct"] < 0:
            errs.append("vaults.%s.pharAprPct negative" % name)
        if v.get("pharCountsAsUserYield") is False and v.get("userApyPct") != v.get("feesApyPct"):
            errs.append("vaults.%s.userApyPct must equal feesApyPct while pharCountsAsUserYield is false" % name)
        if not (isinstance(v.get("notes"), str) and v["notes"]):
            errs.append("vaults.%s.notes must be a non-empty string" % name)
    if not (isinstance(doc.get("notes"), list) and all(isinstance(x, str) for x in doc["notes"])):
        errs.append("notes must be a list of strings")
    if errs:
        raise ValidationError("; ".join(errs[:12]) + (" (+%d more)" % (len(errs) - 12) if len(errs) > 12 else ""))


def write_atomic(doc: Dict[str, Any], path: str) -> None:
    """Validate, then write via a temp file in the same directory and an atomic rename. Never leaves a partial file."""
    validate(doc)
    text = json.dumps(doc, indent=2, allow_nan=False) + "\n"
    if path == "-":
        sys.stdout.write(text)
        return
    d = os.path.dirname(os.path.abspath(path))
    os.makedirs(d, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".public-data.", suffix=".tmp", dir=d)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(text)
            fh.flush()
            os.fsync(fh.fileno())
        os.chmod(tmp, 0o644)
        os.replace(tmp, path)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def run(out: str, rpc, phar_counts: bool, min_window_days: float, scan: Optional[int], llama=phar_price_llama, state_path: Optional[str] = None) -> int:
    try:
        state = ScanState(state_path)
        doc = build(rpc, phar_counts=phar_counts, min_window_days=min_window_days, scan=scan, llama=llama, state=state)
        write_atomic(doc, out)
        state.commit()  # only after the file was written: a refused run never advances the scan cursor
    except (ReadError, ValidationError) as e:
        sys.stderr.write("REFUSED: %s: %s (existing file kept)\n" % (type(e).__name__, e))
        return 2
    except Exception as e:  # noqa: BLE001
        sys.stderr.write("REFUSED: unexpected %s (existing file kept)\n" % type(e).__name__)
        return 2
    if out != "-":
        sys.stderr.write("wrote %s (block %d, %d rpc calls)\n" % (out, doc["block"], getattr(rpc, "calls", 0)))
    return 0


def main(argv: Optional[List[str]] = None) -> int:
    ap = argparse.ArgumentParser(description="Build the Peridot Avalanche pilot public data JSON (schemaVersion 1)")
    ap.add_argument("--out", required=True, help="output file path, or - for stdout")
    ap.add_argument("--min-window-days", type=float, default=float(os.environ.get("MIN_WINDOW_DAYS", "14")),
                    help="below this window length the APY and APR fields are null (default 14)")
    ap.add_argument("--distributor-live", action="store_true", default=os.environ.get("PHAR_DISTRIBUTOR_LIVE", "0") == "1",
                    help="set pharCountsAsUserYield true (also PHAR_DISTRIBUTOR_LIVE=1). Only when the PHAR distributor is live.")
    ap.add_argument("--scan-harvests", type=int, default=int(os.environ.get("SCAN_HARVEST_CHUNK", "0")) or None,
                    help="log chunk size for summing harvests when one is detected (100 on the public endpoint, 10000 on a provider)")
    ap.add_argument("--state", default=os.environ.get("PUBLIC_DATA_STATE") or None,
                    help="file holding the cumulative harvest total and scan cursor between runs (default none; the Droplet runner sets one)")
    a = ap.parse_args(argv)
    return run(a.out, make_rpc_from_env(), a.distributor_live, a.min_window_days, a.scan_harvests, state_path=a.state)


if __name__ == "__main__":
    sys.exit(main())
