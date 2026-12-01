import test from "node:test";
import assert from "node:assert/strict";
import { Clock, runLoop, startBlockPoll, startFeeds, startWsFeed, StepMode, Waker, WsLike } from "../src/wake";
import { parseConfig } from "../src/config";

// ------------------------------------------------------------------ a fake clock: timers run when the test advances time
class FakeClock implements Clock {
  t = 1_000_000;
  timers: { at: number; fn: () => void; id: number }[] = [];
  seq = 0;
  now(): number {
    return this.t;
  }
  setTimer(fn: () => void, ms: number): () => void {
    const id = ++this.seq;
    this.timers.push({ at: this.t + ms, fn, id });
    return () => {
      this.timers = this.timers.filter((x) => x.id !== id);
    };
  }
  /** moves time forward, firing timers in order, letting promises settle after each */
  async advance(ms: number): Promise<void> {
    const end = this.t + ms;
    for (;;) {
      this.timers.sort((a, b) => a.at - b.at);
      const nxt = this.timers[0];
      if (!nxt || nxt.at > end) break;
      this.t = nxt.at;
      this.timers.shift();
      nxt.fn();
      await settle();
    }
    this.t = end;
    await settle();
  }
}
const settle = async (): Promise<void> => {
  for (let i = 0; i < 20; i++) await Promise.resolve();
};
const mk = (o: Partial<{ backstopMs: number; minGapMs: number; wanted: () => boolean }> = {}) => {
  const clock = new FakeClock();
  const waker = new Waker({ backstopMs: 20_000, minGapMs: 1_500, wanted: () => true, ...o }, clock);
  return { clock, waker };
};

test("the first wake-up is the full step at once (start-up), then the backstop runs the full step every backstopMs", async () => {
  const { clock, waker } = mk();
  assert.deepEqual(await waker.next(), { mode: "full", reason: "timer" });
  waker.stepDone("full");
  let got: unknown = "pending";
  void waker.next().then((v) => (got = v));
  await clock.advance(19_999);
  assert.equal(got, "pending");
  await clock.advance(1);
  assert.deepEqual(got, { mode: "full", reason: "timer" });
  assert.equal(clock.timers.length, 0, "no timer is left behind");
});

test("a block wake-up runs a watch step after the minimum gap, not before", async () => {
  const { clock, waker } = mk();
  await waker.next();
  waker.stepDone("full");
  await clock.advance(100);
  let got: unknown = "pending";
  void waker.next().then((v) => (got = v));
  await settle();
  waker.trigger("block");
  await clock.advance(1_000);
  assert.equal(got, "pending", "inside the gap (1.5 s since the last step ended)");
  await clock.advance(400);
  assert.deepEqual(got, { mode: "watch", reason: "block" });
  assert.equal(waker.stats.block, 1);
});

test("wake-ups during a wait are COALESCED into one step, and a swap outranks a block as the reason", async () => {
  const { clock, waker } = mk();
  await waker.next();
  waker.stepDone("full");
  waker.trigger("block");
  waker.trigger("block");
  waker.trigger("swap");
  waker.trigger("block");
  const ev = waker.next();
  await clock.advance(1_500);
  assert.deepEqual(await ev, { mode: "watch", reason: "swap" });
  assert.equal(waker.stats.coalesced, 3);
  waker.stepDone("watch");
  // nothing pending: the next wake-up is the backstop, not a second watch step
  let got: unknown = "pending";
  void waker.next().then((v) => (got = v));
  await clock.advance(1_000);
  assert.equal(got, "pending");
});

test("wake-ups are IGNORED while nothing is watched (no step, no RPC), counted", async () => {
  let watching = false;
  const { clock, waker } = mk({ wanted: () => watching });
  await waker.next();
  waker.stepDone("full");
  waker.trigger("block");
  waker.trigger("swap");
  assert.equal(waker.stats.ignored, 2);
  let got: unknown = "pending";
  void waker.next().then((v) => (got = v));
  await clock.advance(5_000);
  assert.equal(got, "pending", "still waiting for the backstop");
  watching = true;
  waker.trigger("block");
  await clock.advance(1_500);
  assert.deepEqual(got, { mode: "watch", reason: "block" });
});

test("when the backstop is due, the FULL step wins over a pending watch step and clears it", async () => {
  const { clock, waker } = mk({ backstopMs: 3_000, minGapMs: 2_500 });
  await waker.next();
  waker.stepDone("full");
  await clock.advance(1_000);
  waker.trigger("block"); // would be due at +2.5 s after the step, the backstop is at +3 s
  const ev = waker.next();
  await clock.advance(1_500);
  assert.deepEqual(await ev, { mode: "watch", reason: "block" }, "the gap elapsed first");
  waker.stepDone("watch");
  waker.trigger("block");
  const ev2 = waker.next();
  await clock.advance(2_000); // watch gap not yet over, the backstop (3 s after the FULL step) is
  assert.deepEqual(await ev2, { mode: "full", reason: "timer" });
});

test("the loop is SINGLE-FLIGHT: wake-ups that arrive during a step never start a second step", async () => {
  const { clock, waker } = mk({ minGapMs: 0 });
  let running = 0;
  let maxRunning = 0;
  const modes: StepMode[] = [];
  let release!: () => void;
  const loop = runLoop({
    waker,
    step: async (ev) => {
      modes.push(ev.mode);
      running++;
      maxRunning = Math.max(maxRunning, running);
      await new Promise<void>((r) => (release = r));
      running--;
    },
    onError: () => {},
  });
  await settle();
  assert.deepEqual(modes, ["full"]);
  for (let i = 0; i < 10; i++) waker.trigger("block"); // all during the first step
  await settle();
  assert.equal(maxRunning, 1);
  release();
  await settle();
  assert.deepEqual(modes, ["full", "watch"], "ten wake-ups = one watch step");
  release();
  await settle();
  assert.equal(maxRunning, 1);
  waker.stop();
  await clock.advance(1);
  await loop;
});

test("a throwing step is reported and the loop carries on (the backstop still runs)", async () => {
  const { clock, waker } = mk({ backstopMs: 1_000 });
  const errors: unknown[] = [];
  let n = 0;
  const loop = runLoop({
    waker,
    step: async () => {
      n++;
      if (n === 1) throw new Error("rpc down");
    },
    onError: (e) => errors.push(e),
  });
  await settle();
  await clock.advance(1_000);
  await clock.advance(1_000);
  assert.equal(n, 3);
  assert.equal(errors.length, 1);
  waker.stop();
  await loop;
});

// ------------------------------------------------------------------ feeds
test("block poll: a higher block number is one wake-up; the same number is none; errors are swallowed; nothing is read while idle", async () => {
  const { clock, waker } = mk({ minGapMs: 0 });
  await waker.next();
  waker.stepDone("full");
  let head = 100;
  let calls = 0;
  let fail = false;
  let active = true;
  const stop = startBlockPoll(
    {
      getBlockNumber: async () => {
        calls++;
        if (fail) throw new Error("429");
        return head;
      },
    },
    waker,
    clock,
    2_000,
    () => active,
  );
  await clock.advance(2_000); // baseline read, no wake-up
  assert.equal(calls, 1);
  assert.equal(waker.stats.block, 0);
  await clock.advance(2_000); // same head
  assert.equal(calls, 2);
  head = 101;
  const ev = waker.next();
  await clock.advance(2_000);
  assert.deepEqual(await ev, { mode: "watch", reason: "block" });
  waker.stepDone("watch");
  fail = true;
  await clock.advance(2_000); // a failing read: no throw, no wake-up
  fail = false;
  active = false;
  const before = calls;
  await clock.advance(6_000);
  assert.equal(calls, before, "idle: no eth_blockNumber at all");
  stop();
  assert.equal(clock.timers.filter((t) => t.at > clock.t).length, 0, "stopped: no timer left");
});

class FakeWs implements WsLike {
  handlers: { key: string; fn: (...a: unknown[]) => void }[] = [];
  _websocket = { onclose: null as unknown, onerror: null as unknown };
  removed = false;
  destroyed = false;
  on(event: string | { address?: string }, fn: (...a: unknown[]) => void): unknown {
    this.handlers.push({ key: typeof event === "string" ? event : `pool:${event.address}`, fn });
    return this;
  }
  removeAllListeners(): unknown {
    this.removed = true;
    this.handlers = [];
    return this;
  }
  async destroy(): Promise<void> {
    this.destroyed = true;
  }
  emit(key: string): void {
    for (const h of this.handlers) if (h.key === key) h.fn();
  }
}

test("ws feed: a new head is a block wake-up, a log of the pool a swap wake-up; a closed socket is reported and re-opened; stop() cleans up", async () => {
  const { clock, waker } = mk({ minGapMs: 0 });
  await waker.next();
  waker.stepDone("full");
  const sockets: FakeWs[] = [];
  const events: string[] = [];
  const stop = startWsFeed({
    url: "wss://example.invalid",
    pool: "0xf01449C0bA930B6e2CaCA3DEF3CCBd7a3E589534",
    waker,
    clock,
    reconnectMs: 60_000,
    connect: () => {
      const s = new FakeWs();
      sockets.push(s);
      return s;
    },
    onDown: (why) => events.push(`down:${why}`),
    onUp: () => events.push("up"),
  });
  assert.equal(sockets.length, 1);
  sockets[0]!.emit("block");
  assert.deepEqual(await waker.next(), { mode: "watch", reason: "block" });
  waker.stepDone("watch");
  sockets[0]!.emit("pool:0xf01449C0bA930B6e2CaCA3DEF3CCBd7a3E589534");
  assert.deepEqual(await waker.next(), { mode: "watch", reason: "swap" });
  waker.stepDone("watch");
  // the socket dies
  (sockets[0]!._websocket.onclose as () => void)();
  assert.deepEqual(events, ["up", "down:socket closed"]);
  assert.ok(sockets[0]!.removed && sockets[0]!.destroyed);
  await clock.advance(60_000);
  assert.equal(sockets.length, 2, "reconnected after reconnectMs");
  assert.deepEqual(events, ["up", "down:socket closed", "up"]);
  stop();
  assert.ok(sockets[1]!.removed);
  assert.equal(clock.timers.length, 0);
});

test("startFeeds in ws mode falls back to the block poll while the socket is down and stops polling when it is back", async () => {
  const { clock, waker } = mk({ minGapMs: 0 });
  await waker.next();
  waker.stepDone("full");
  let polls = 0;
  const logs: string[] = [];
  const sockets: FakeWs[] = [];
  const stop = startFeeds(
    {
      mode: "ws",
      blockPollMs: 2_000,
      wsUrl: "wss://example.invalid",
      pool: "0x0000000000000000000000000000000000000001",
      connect: () => {
        const s = new FakeWs();
        sockets.push(s);
        return s;
      },
    },
    { getBlockNumber: async () => (++polls, 100 + polls) },
    waker,
    () => true,
    (m) => logs.push(m),
    clock,
  );
  await clock.advance(10_000);
  assert.equal(polls, 0, "socket up: the poll is idle");
  (sockets[0]!._websocket.onerror as () => void)();
  await clock.advance(10_000);
  assert.ok(polls >= 4, "socket down: the poll runs");
  assert.ok(logs.some((l) => l.includes("WebSocket feed down")));
  await clock.advance(60_000);
  assert.equal(sockets.length, 2);
  assert.ok(logs.some((l) => l.includes("WebSocket feed back")));
  const at = polls;
  await clock.advance(10_000);
  assert.equal(polls, at, "socket back: the poll is idle again");
  stop();
});

test("startFeeds: timer mode starts nothing; ws mode without an endpoint or pool refuses", () => {
  const { clock, waker } = mk();
  const stop = startFeeds({ mode: "timer", blockPollMs: 2000 }, { getBlockNumber: async () => 1 }, waker, () => true, () => {}, clock);
  assert.equal(clock.timers.length, 0);
  stop();
  assert.throws(() => startFeeds({ mode: "ws", blockPollMs: 2000 }, { getBlockNumber: async () => 1 }, waker, () => true, () => {}, clock), /WebSocket endpoint/);
});

// ------------------------------------------------------------------ config
const base = { chainId: 43114, custodian: "0x0000000000000000000000000000000000000001", rpcEnv: "AVALANCHE_MAINNET_RPC_URL", keystore: { path: "/k.json", passwordEnv: "RANGE_KEEPER_KEYSTORE_PASSWORD" } };
test("config: the wake defaults are block mode, 2 s poll, 1.5 s gap; the 20 s poll stays the backstop", () => {
  const c = parseConfig(base);
  assert.deepEqual(c.wake, { mode: "block", blockPollMs: 2000, minGapMs: 1500, wsRpcEnv: undefined, pool: undefined });
  assert.equal(c.pollSeconds, 20);
});
test("config: ws mode needs the NAME of an environment variable (a URL is refused), the pool must be an address, modes are validated", () => {
  assert.throws(() => parseConfig({ ...base, wake: { mode: "ws" } }), /wsRpcEnv/);
  assert.throws(() => parseConfig({ ...base, wake: { mode: "ws", wsRpcEnv: "wss://secret.example/key" } }), /NAME of an environment variable/);
  assert.throws(() => parseConfig({ ...base, wake: { mode: "fast" } }), /wake.mode/);
  assert.throws(() => parseConfig({ ...base, wake: { mode: "block", blockPollMs: 10 } }), /blockPollMs/);
  assert.throws(() => parseConfig({ ...base, wake: { pool: "nope" } }), /pool/);
  const ok = parseConfig({ ...base, wake: { mode: "ws", wsRpcEnv: "AVALANCHE_MAINNET_WS_URL", pool: "0xf01449C0bA930B6e2CaCA3DEF3CCBd7a3E589534" } });
  assert.equal(ok.wake.mode, "ws");
});
