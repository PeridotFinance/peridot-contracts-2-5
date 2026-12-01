// WAKE-UPS. The prototype slept `pollSeconds` (20) between steps. A rung is converted only while the price stays above it, so the time between
// "the pool crossed the rung" and "the keeper's `finalize` is mined" decides whether a short spike is caught. This module shortens the first part:
// instead of waiting out the timer, the keeper is woken by
//   * "block": a new block (eth_blockNumber polled every `blockPollMs`; works over plain HTTP), or
//   * "swap":  any log of the pool (WebSocket `eth_subscribe` logs; any event of the pool, not only Swap, so no event signature is assumed), plus
//              new heads on the same socket.
// The 20 s timer is KEPT as the backstop: it runs the FULL step (discovery of new orders, bookkeeping) whatever the feeds do, so a dead socket,
// a stuck poll or a missed event can only make the keeper as slow as it was before, never slower.
//
// What it does NOT change: a spike that crosses the band and falls back before `finalize` is mined still reverses the conversion (the WAVAX comes
// back, no loss, the take-profit did not happen); the keeper still waits while the pool is more than the pair's deviation bound (100 bp) from the oracle.
//
// SAFETY: steps are SINGLE-FLIGHT (the loop awaits a step before it asks for the next wake-up), which the persisted pending marker relies on;
// wake-ups that arrive during a step are COALESCED into one; two steps are never closer than `minGapMs`; a wake-up is only taken when there is
// something to watch (state.watching), so an idle keeper makes no extra RPC calls.
import { providers } from "ethers";

export type WakeReason = "timer" | "block" | "swap";
export type StepMode = "full" | "watch";
export interface WakeEvent {
  mode: StepMode;
  reason: WakeReason;
}

export interface Clock {
  now(): number;
  /** schedules `fn` after `ms`; returns the cancel function (a cancelled timer leaves nothing behind) */
  setTimer(fn: () => void, ms: number): () => void;
}
export const systemClock: Clock = {
  now: () => Date.now(),
  setTimer: (fn, ms) => {
    const t = setTimeout(fn, ms);
    return () => clearTimeout(t);
  },
};

export interface WakerOptions {
  /** the full step runs at least this often, whatever the feeds do (the old pollSeconds) */
  backstopMs: number;
  /** two steps are never started closer than this */
  minGapMs: number;
  /** wake-ups are ignored (and no feed polls) while this is false: nothing is being watched */
  wanted: () => boolean;
}

export class Waker {
  private pending: WakeReason | null = null;
  private notify: (() => void) | null = null;
  private lastStepEnd = Number.NEGATIVE_INFINITY;
  private lastFull = Number.NEGATIVE_INFINITY;
  private stopped = false;
  /** counters for the logs and the tests */
  readonly stats = { timer: 0, block: 0, swap: 0, coalesced: 0, ignored: 0 };
  constructor(
    private readonly o: WakerOptions,
    private readonly clock: Clock = systemClock,
  ) {}

  trigger(reason: "block" | "swap"): void {
    if (this.stopped) return;
    if (!this.o.wanted()) {
      this.stats.ignored++;
      return;
    }
    if (this.pending !== null) this.stats.coalesced++;
    if (this.pending === null || reason === "swap") this.pending = reason;
    this.notify?.();
  }

  stop(): void {
    this.stopped = true;
    this.notify?.();
  }

  /** the loop calls this when a step has ended (also when it threw): the gap and the backstop are measured from here */
  stepDone(mode: StepMode): void {
    const t = this.clock.now();
    this.lastStepEnd = t;
    if (mode === "full") this.lastFull = t;
  }

  /** resolves with the next step to run, or null after `stop()` */
  async next(): Promise<WakeEvent | null> {
    for (;;) {
      if (this.stopped) return null;
      const t = this.clock.now();
      const untilFull = this.lastFull + this.o.backstopMs - t;
      if (untilFull <= 0) {
        this.pending = null; // the full step covers everything a watch step would
        this.stats.timer++;
        return { mode: "full", reason: "timer" };
      }
      let wait = untilFull;
      if (this.pending !== null) {
        const untilFast = this.lastStepEnd + this.o.minGapMs - t;
        if (untilFast <= 0) {
          const reason = this.pending;
          this.pending = null;
          this.stats[reason]++;
          return { mode: "watch", reason };
        }
        wait = Math.min(wait, untilFast);
      }
      await new Promise<void>((resolve) => {
        const cancel = this.clock.setTimer(() => {
          this.notify = null;
          resolve();
        }, wait);
        this.notify = () => {
          cancel();
          this.notify = null;
          resolve();
        };
      });
    }
  }
}

/** the loop: one step at a time (single-flight); a throwing step is reported and the loop goes on */
export async function runLoop(o: { waker: Waker; step: (ev: WakeEvent) => Promise<void>; onError: (e: unknown) => void }): Promise<void> {
  for (;;) {
    const ev = await o.waker.next();
    if (ev === null) return;
    try {
      await o.step(ev);
    } catch (e) {
      o.onError(e);
    }
    o.waker.stepDone(ev.mode);
  }
}

// ------------------------------------------------------------------ feeds
export interface BlockSource {
  getBlockNumber(): Promise<number>;
}

/** Polls the head every `pollMs` while something is watched; a higher block number is one "block" wake-up. Errors are swallowed (the backstop runs anyway). */
export function startBlockPoll(src: BlockSource, waker: Waker, clock: Clock, pollMs: number, active: () => boolean): () => void {
  let last = -1;
  let stopped = false;
  let cancel: () => void = () => {};
  let inFlight = false;
  const tick = async (): Promise<void> => {
    if (stopped) return;
    if (!inFlight && active()) {
      inFlight = true;
      try {
        const n = await src.getBlockNumber();
        if (last >= 0 && n > last) waker.trigger("block");
        last = n;
      } catch {
        /* the backstop timer still runs the full step */
      } finally {
        inFlight = false;
      }
    } else if (!active()) {
      last = -1; // idle: the first read after a pause only sets the baseline
    }
    if (!stopped) cancel = clock.setTimer(() => void tick(), pollMs);
  };
  cancel = clock.setTimer(() => void tick(), pollMs);
  return () => {
    stopped = true;
    cancel();
  };
}

export interface WsLike {
  on(event: string | { address?: string }, fn: (...a: unknown[]) => void): unknown;
  removeAllListeners(): unknown;
  destroy?: () => Promise<void>;
  _websocket?: { onclose: unknown; onerror: unknown };
  /** ethers' WebSocketProvider: resolves when the socket is up and the network is known, rejects when it cannot connect */
  ready?: Promise<unknown>;
}

export interface WsFeedOptions {
  url: string;
  /** the pool whose logs wake the keeper */
  pool: string;
  waker: Waker;
  clock?: Clock;
  /** called once when the socket closes or errors (the caller falls back to the block poll) */
  onDown: (why: string) => void;
  /** called when a reconnect succeeded */
  onUp: () => void;
  reconnectMs?: number;
  /** injectable for tests */
  connect?: (url: string) => WsLike;
}

/** WebSocket feed: new heads and any log of the pool. On close or error it reports `onDown` and retries every `reconnectMs` (default 60 s). */
export function startWsFeed(o: WsFeedOptions): () => void {
  const clock = o.clock ?? systemClock;
  const connect = o.connect ?? ((u: string) => new providers.WebSocketProvider(u) as unknown as WsLike);
  let stopped = false;
  let ws: WsLike | null = null;
  let cancelRetry: () => void = () => {};
  const down = (why: string): void => {
    if (stopped || ws === null) return;
    const dead = ws;
    ws = null;
    try {
      dead.removeAllListeners();
      void dead.destroy?.().catch(() => {});
    } catch {
      /* already closed */
    }
    o.onDown(why);
    cancelRetry = clock.setTimer(open, o.reconnectMs ?? 60_000);
  };
  const open = (): void => {
    if (stopped) return;
    try {
      const p = connect(o.url);
      ws = p;
      p.on("block", () => o.waker.trigger("block"));
      p.on({ address: o.pool }, () => o.waker.trigger("swap"));
      if (p._websocket) {
        p._websocket.onclose = () => down("socket closed");
        p._websocket.onerror = () => down("socket error");
      }
      // "up" only when the socket really is (ethers' `ready`); a fake without `ready` is up at once
      if (p.ready) void p.ready.then(() => { if (ws === p) o.onUp(); }, () => {});
      else o.onUp();
    } catch (e) {
      ws = null;
      o.onDown(`connect failed: ${e instanceof Error ? e.name : "error"}`);
      cancelRetry = clock.setTimer(open, o.reconnectMs ?? 60_000);
    }
  };
  open();
  return () => {
    stopped = true;
    cancelRetry();
    try {
      ws?.removeAllListeners();
      void ws?.destroy?.().catch(() => {});
    } catch {
      /* ignore */
    }
  };
}

export interface FeedConfig {
  mode: "timer" | "block" | "ws";
  blockPollMs: number;
  /** resolved WebSocket URL (from the environment; never logged) when mode is "ws" */
  wsUrl?: string;
  pool?: string;
  /** injectable socket factory (tests); default is ethers' WebSocketProvider */
  connect?: (url: string) => WsLike;
}

/** Starts the feeds for the configured mode and returns the stop function. "ws" falls back to the block poll while the socket is down. */
export function startFeeds(cfg: FeedConfig, http: BlockSource, waker: Waker, active: () => boolean, log: (m: string) => void, clock: Clock = systemClock): () => void {
  if (cfg.mode === "timer") return () => {};
  if (cfg.mode === "block") return startBlockPoll(http, waker, clock, cfg.blockPollMs, active);
  if (!cfg.wsUrl || !cfg.pool) throw new Error("wake.mode ws needs the WebSocket endpoint (wsRpcEnv) and the pool");
  let wsDown = false;
  const stopPoll = startBlockPoll(http, waker, clock, cfg.blockPollMs, () => wsDown && active());
  const stopWs = startWsFeed({
    url: cfg.wsUrl,
    pool: cfg.pool,
    waker,
    clock,
    connect: cfg.connect,
    onDown: (why) => {
      wsDown = true;
      log(`wake: WebSocket feed down (${why}); polling blocks until it is back; the ${"backstop"} timer is unaffected`);
    },
    onUp: () => {
      if (wsDown) log("wake: WebSocket feed back");
      wsDown = false;
    },
  });
  return () => {
    stopWs();
    stopPoll();
  };
}
