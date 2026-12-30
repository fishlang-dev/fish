// Node's node:diagnostics_channel: named publish/subscribe channels, TracingChannel for
// synchronous and Promise-returning operations, and zero-cost fast paths when no subscriber is
// attached. Std's HTTP server and fetch publish Node's standard HTTP channels when subscribed.

export type DiagnosticMessage = Json;
export type ChannelListener = (
  message: DiagnosticMessage,
  name: string,
) => void;

export type TracingChannelSubscribers = {
  start?: ChannelListener;
  end?: ChannelListener;
  asyncStart?: ChannelListener;
  asyncEnd?: ChannelListener;
  error?: ChannelListener;
};

export type TracingChannelCollection = {
  start: DiagnosticsChannel;
  end: DiagnosticsChannel;
  asyncStart: DiagnosticsChannel;
  asyncEnd: DiagnosticsChannel;
  error: DiagnosticsChannel;
};

// A named diagnostics channel backed by shared process-wide state. Multiple handles for the same
// name share one subscriber list and atomic subscriber count. Exported as both DiagnosticsChannel
// and Channel (since Fish's built-in message-passing Channel<T> reserves the class name Channel).
export class DiagnosticsChannel {
  readonly name: string;
  #state: __diagChannelState;

  constructor(name: string) {
    this.name = name.clone();
    this.#state = __diagChannelGet(name);
  }

  get hasSubscribers(): boolean {
    return this.#state.count.load() > 0;
  }

  subscribe(onMessage: ChannelListener): void {
    __diagSubscribeState(this.#state, onMessage);
  }

  unsubscribe(onMessage: ChannelListener): boolean {
    return __diagUnsubscribeState(this.#state, onMessage);
  }

  publish(message: DiagnosticMessage): void {
    __diagPublishState(this.#state, message);
  }
}

export { DiagnosticsChannel as Channel };

export function channel(name: string): DiagnosticsChannel {
  return new DiagnosticsChannel(name);
}

export function subscribe(name: string, onMessage: ChannelListener): void {
  const ch = new DiagnosticsChannel(name);
  ch.subscribe(onMessage);
}

export function unsubscribe(
  name: string,
  onMessage: ChannelListener,
): boolean {
  return __diagUnsubscribeByName(name, onMessage);
}

export function hasSubscribers(name: string): boolean {
  return __diagHasSubscribers(name);
}

// Groups the five standard Node tracing sub-channels (start, end, asyncStart, asyncEnd, error)
// for tracing synchronous functions and async Promise-returning functions.
export class TracingChannel {
  start: DiagnosticsChannel;
  end: DiagnosticsChannel;
  asyncStart: DiagnosticsChannel;
  asyncEnd: DiagnosticsChannel;
  error: DiagnosticsChannel;

  constructor(nameOrChannels: string | TracingChannelCollection) {
    let s: DiagnosticsChannel;
    let e: DiagnosticsChannel;
    let aS: DiagnosticsChannel;
    let aE: DiagnosticsChannel;
    let err: DiagnosticsChannel;
    if (typeof nameOrChannels === "string") {
      s = channel("tracing:" + nameOrChannels + ":start");
      e = channel("tracing:" + nameOrChannels + ":end");
      aS = channel("tracing:" + nameOrChannels + ":asyncStart");
      aE = channel("tracing:" + nameOrChannels + ":asyncEnd");
      err = channel("tracing:" + nameOrChannels + ":error");
    } else {
      s = nameOrChannels.start;
      e = nameOrChannels.end;
      aS = nameOrChannels.asyncStart;
      aE = nameOrChannels.asyncEnd;
      err = nameOrChannels.error;
    }
    this.start = s;
    this.end = e;
    this.asyncStart = aS;
    this.asyncEnd = aE;
    this.error = err;
  }

  get hasSubscribers(): boolean {
    return (
      this.start.hasSubscribers ||
      this.end.hasSubscribers ||
      this.asyncStart.hasSubscribers ||
      this.asyncEnd.hasSubscribers ||
      this.error.hasSubscribers
    );
  }

  subscribe(subscribers: TracingChannelSubscribers): void {
    if (subscribers.start !== null) this.start.subscribe(subscribers.start);
    if (subscribers.end !== null) this.end.subscribe(subscribers.end);
    if (subscribers.asyncStart !== null)
      this.asyncStart.subscribe(subscribers.asyncStart);
    if (subscribers.asyncEnd !== null)
      this.asyncEnd.subscribe(subscribers.asyncEnd);
    if (subscribers.error !== null) this.error.subscribe(subscribers.error);
  }

  unsubscribe(subscribers: TracingChannelSubscribers): boolean {
    let done = true;
    if (subscribers.start !== null) {
      if (!this.start.unsubscribe(subscribers.start)) done = false;
    }
    if (subscribers.end !== null) {
      if (!this.end.unsubscribe(subscribers.end)) done = false;
    }
    if (subscribers.asyncStart !== null) {
      if (!this.asyncStart.unsubscribe(subscribers.asyncStart)) done = false;
    }
    if (subscribers.asyncEnd !== null) {
      if (!this.asyncEnd.unsubscribe(subscribers.asyncEnd)) done = false;
    }
    if (subscribers.error !== null) {
      if (!this.error.unsubscribe(subscribers.error)) done = false;
    }
    return done;
  }

  traceSync<R, E = never>(
    fn: () => R throws E,
    context?: Map<string, Json>,
  ): R throws E {
    if (!this.hasSubscribers) {
      return fn();
    }
    let ctx = context !== null ? context : new Map<string, Json>();
    this.start.publish(ctx.clone());
    try {
      const result = fn();
      this.end.publish(ctx.clone());
      return result;
    } catch (e) {
      ctx.set("error", true);
      this.error.publish(ctx.clone());
      this.end.publish(ctx.clone());
      throw e;
    }
  }

  async tracePromise<R, E = never>(
    fn: () => Promise<R> throws E,
    context?: Map<string, Json>,
  ): Promise<R> throws E {
    if (!this.hasSubscribers) {
      return await fn();
    }
    let ctx = context !== null ? context : new Map<string, Json>();
    this.start.publish(ctx.clone());
    let syncDone = false;
    try {
      const job = fn();
      syncDone = true;
      this.end.publish(ctx.clone());
      const value = await job;
      this.asyncStart.publish(ctx.clone());
      this.asyncEnd.publish(ctx.clone());
      return value;
    } catch (e) {
      ctx.set("error", true);
      this.error.publish(ctx.clone());
      if (!syncDone) {
        this.end.publish(ctx.clone());
      } else {
        this.asyncStart.publish(ctx.clone());
        this.asyncEnd.publish(ctx.clone());
      }
      throw e;
    }
  }
}

export function tracingChannel(
  nameOrChannels: string | TracingChannelCollection,
): TracingChannel {
  return new TracingChannel(nameOrChannels);
}
