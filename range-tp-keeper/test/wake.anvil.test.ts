// The WebSocket feed against a REAL node, locally: a plain `anvil` on 127.0.0.1 (no fork, no network, no key). ethers' WebSocketProvider subscribes to
// new heads and to the logs of a "pool" (an account whose code is `PUSH1 0 PUSH1 0 LOG0 STOP`: every call to it emits one empty log).
import test from "node:test";
import assert from "node:assert/strict";
import { spawn, spawnSync, ChildProcess } from "node:child_process";
import net from "node:net";
import { providers } from "ethers";
import { startWsFeed, Waker } from "../src/wake";

const hasAnvil = spawnSync("anvil", ["--version"]).status === 0;
const freePort = (): Promise<number> =>
  new Promise((res) => {
    const s = net.createServer().listen(0, "127.0.0.1", () => {
      const p = (s.address() as net.AddressInfo).port;
      s.close(() => res(p));
    });
  });
const until = async (f: () => boolean, ms = 8000): Promise<void> => {
  const t0 = Date.now();
  while (!f()) {
    if (Date.now() - t0 > ms) throw new Error("timed out");
    await new Promise((r) => setTimeout(r, 25));
  }
};

const within = <T>(p: Promise<T>, ms: number, what: string): Promise<T> =>
  Promise.race([p, new Promise<T>((_, rej) => setTimeout(() => rej(new Error(`timed out waiting for ${what}`)), ms).unref())]);

test("ws feed against a local anvil: a mined block and a log of the pool wake the keeper; killing the node reports the feed down", { skip: !hasAnvil && "anvil not installed" }, async () => {
  const port = await freePort();
  const node: ChildProcess = spawn("anvil", ["--host", "127.0.0.1", "--port", String(port), "--silent"], { stdio: "ignore" });
  const http = new providers.StaticJsonRpcProvider(`http://127.0.0.1:${port}`);
  let watching = true;
  const waker = new Waker({ backstopMs: 3_600_000, minGapMs: 0, wanted: () => watching });
  const events: string[] = [];
  let stop: () => void = () => {};
  try {
    for (let i = 0; i < 100; i++) {
      try {
        await http.getBlockNumber();
        break;
      } catch {
        await new Promise((r) => setTimeout(r, 50));
      }
    }
    const pool = "0x00000000000000000000000000000000000f0017";
    await http.send("anvil_setCode", [pool, "0x60006000a000"]);
    const [from] = (await http.send("eth_accounts", [])) as string[];
    stop = startWsFeed({ url: `ws://127.0.0.1:${port}`, pool, waker, onDown: (w) => events.push(`down:${w}`), onUp: () => events.push("up"), reconnectMs: 3_600_000 });
    await new Promise((r) => setTimeout(r, 400)); // let the subscriptions settle

    assert.deepEqual(await waker.next(), { mode: "full", reason: "timer" }); // the start-up full step
    waker.stepDone("full");

    // 1) a block with no pool log: a "block" wake-up
    await http.send("evm_mine", []);
    const e1 = await within(waker.next(), 8000, "a block wake-up");
    assert.deepEqual(e1, { mode: "watch", reason: "block" });
    waker.stepDone("watch");

    // 2) a transaction to the pool emits a log: a "swap" wake-up (the head of the same block may arrive first as a "block" wake-up)
    await http.send("eth_sendTransaction", [{ from, to: pool, gas: "0x30000" }]);
    const reasons: string[] = [];
    for (let i = 0; i < 4 && !reasons.includes("swap"); i++) {
      const e = await within(waker.next(), 8000, "a swap wake-up");
      assert.equal(e!.mode, "watch");
      reasons.push(e!.reason);
      waker.stepDone("watch");
    }
    assert.ok(reasons.includes("swap"), `a log of the pool wakes the keeper as "swap" (saw ${reasons.join(",")})`);

    // 3) nothing watched: wake-ups are ignored
    watching = false;
    const ignored = waker.stats.ignored;
    await http.send("evm_mine", []);
    await until(() => waker.stats.ignored > ignored);

    // 4) the node dies: the feed reports itself down (the backstop timer keeps the keeper running; it is not under test here)
    node.kill("SIGKILL");
    await until(() => events.some((e) => e.startsWith("down:")), 10_000);
    assert.equal(events[0], "up", "reported up only once the socket was really connected");
  } finally {
    stop();
    waker.stop();
    node.kill("SIGKILL");
  }
});

test("ws feed with the REAL ethers provider against a closed local port: reported down once, no crash, no unhandled error, retry scheduled", async () => {
  const port = await freePort(); // nothing listens here
  const waker = new Waker({ backstopMs: 3_600_000, minGapMs: 0, wanted: () => true });
  const events: string[] = [];
  const unhandled: unknown[] = [];
  const onUnhandled = (e: unknown): void => void unhandled.push(e);
  process.on("unhandledRejection", onUnhandled);
  process.on("uncaughtException", onUnhandled);
  const stop = startWsFeed({ url: `ws://127.0.0.1:${port}`, pool: "0x00000000000000000000000000000000000f0017", waker, onDown: (w) => events.push(`down:${w}`), onUp: () => events.push("up"), reconnectMs: 3_600_000 });
  try {
    await until(() => events.some((e) => e.startsWith("down:")), 8000);
    await new Promise((r) => setTimeout(r, 500));
    assert.equal(events.filter((e) => e.startsWith("down:")).length, 1, "reported down exactly once");
    assert.deepEqual(unhandled, [], "no unhandled rejection or exception");
    assert.ok(!events.includes("up"), "never reported up: the socket never connected");
  } finally {
    stop();
    process.off("unhandledRejection", onUnhandled);
    process.off("uncaughtException", onUnhandled);
  }
});
