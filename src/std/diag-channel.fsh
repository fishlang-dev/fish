// Process-wide diagnostics channels backing node:diagnostics_channel, plus fast-path hooks for
// std's HTTP server and fetch. When nothing subscribes to a channel, hasSubscribers and every
// HTTP hook return on a single atomic load without locking or allocating.

type __diagListener = (message: JsonValue, name: string) => void;

type __diagSub = {
  data: u64;
  vtable: u64;
  fn: __diagListener;
};

type __diagChannelState = shared<{
  name: string;
  count: Atomic<i64>;
  subs: Lock<__diagSub[]>;
}>;

const __diagRegistry = lazy(
  () =>
    new Lock<Map<string, __diagChannelState>>(
      new Map<string, __diagChannelState>(),
    ),
);

const __diagTotalSubs = new Atomic<i64>(0);
const __diagHttpStartCount = new Atomic<i64>(0);
const __diagHttpFinishCount = new Atomic<i64>(0);
const __diagUndiciCreateCount = new Atomic<i64>(0);
const __diagUndiciHeadersCount = new Atomic<i64>(0);
const __diagUndiciTrailersCount = new Atomic<i64>(0);
const __diagUndiciErrorCount = new Atomic<i64>(0);

function __diagBumpBuiltin(name: Ref<string>, delta: i64): void {
  if (name === "http.server.request.start") __diagHttpStartCount.add(delta);
  else if (name === "http.server.response.finish")
    __diagHttpFinishCount.add(delta);
  else if (name === "undici:request:create") __diagUndiciCreateCount.add(delta);
  else if (name === "undici:request:headers")
    __diagUndiciHeadersCount.add(delta);
  else if (name === "undici:request:trailers")
    __diagUndiciTrailersCount.add(delta);
  else if (name === "undici:request:error") __diagUndiciErrorCount.add(delta);
}

function __diagChannelGet(name: string): __diagChannelState {
  return __diagRegistry.update((reg): __diagChannelState => {
    const existing = reg.get(name.clone());
    if (existing !== null) return existing.clone();
    const state: __diagChannelState = shared({
      name: name.clone(),
      count: new Atomic<i64>(0),
      subs: new Lock<__diagSub[]>([]),
    });
    reg.set(name, state.clone());
    return state;
  });
}

function __diagChannelFind(name: Ref<string>): __diagChannelState | null {
  return __diagRegistry.update((reg): __diagChannelState | null => {
    const existing = reg.get(name.clone());
    return existing !== null ? existing.clone() : null;
  });
}

function __diagSubscribeState(
  state: Ref<__diagChannelState>,
  fn: __diagListener,
): void {
  let held: __diagListener[] = [fn];
  const p = unsafe { ptrOf(held[0]) as Ptr<u64> };
  const data = unsafe { p.read() };
  const vtable = unsafe { p.offset(1).read() };
  const boxed = held.pop()!;
  state.subs.update((subs) => {
    subs.push({ data, vtable, fn: boxed });
    state.count.store(subs.length as i64);
  });
  __diagTotalSubs.add(1);
  __diagBumpBuiltin(state.name, 1);
}

function __diagUnsubscribeState(
  state: Ref<__diagChannelState>,
  fn: __diagListener,
): boolean {
  let held: __diagListener[] = [fn];
  const p = unsafe { ptrOf(held[0]) as Ptr<u64> };
  const data = unsafe { p.read() };
  const vtable = unsafe { p.offset(1).read() };
  const removed = state.subs.update((subs): boolean => {
    let at: i64 = -1;
    for (let i: usize = 0; i < subs.length; i++) {
      if (subs[i].data === data && subs[i].vtable === vtable) {
        at = i as i64;
        break;
      }
    }
    if (at < 0) return false;
    subs.splice(at, 1);
    state.count.store(subs.length as i64);
    return true;
  });
  if (removed) {
    __diagTotalSubs.add(-1);
    __diagBumpBuiltin(state.name, -1);
  }
  return removed;
}

// Snapshots subscribers and releases the lock before invoking any listener, so re-entrant
// subscribe, unsubscribe or publish calls inside a listener never deadlock.
function __diagPublishState(
  state: Ref<__diagChannelState>,
  message: JsonValue,
): void {
  if (state.count.load() === 0) return;
  const list = state.subs.update((subs): __diagListener[] => {
    let out: __diagListener[] = [];
    for (const s of subs) out.push(s.fn.clone());
    return out;
  });
  for (const fn of list) {
    fn(message.clone(), state.name.clone());
  }
}

function __diagHasSubscribers(name: Ref<string>): boolean {
  if (__diagTotalSubs.load() === 0) return false;
  const state = __diagChannelFind(name);
  return state !== null && state.count.load() > 0;
}

function __diagUnsubscribeByName(
  name: Ref<string>,
  fn: __diagListener,
): boolean {
  if (__diagTotalSubs.load() === 0) return false;
  const state = __diagChannelFind(name);
  if (state === null) return false;
  return __diagUnsubscribeState(state, fn);
}

function __diagPublishByName(name: string, message: JsonValue): void {
  if (__diagTotalSubs.load() === 0) return;
  const state = __diagChannelFind(name);
  if (state === null) return;
  __diagPublishState(state, message);
}

function __diagHttpServerStart(
  method: Ref<string>,
  url: Ref<string>,
  path: Ref<string>,
): void {
  if (__diagHttpStartCount.load() === 0) return;
  let reqObj = new Map<string, JsonValue>();
  reqObj.set("method", method.clone());
  reqObj.set("url", url.clone());
  reqObj.set("path", path.clone());
  let msg = new Map<string, JsonValue>();
  msg.set("request", reqObj);
  __diagPublishByName("http.server.request.start", msg);
}

function __diagHttpFinishOn(): boolean {
  return __diagHttpFinishCount.load() > 0;
}

function __diagHttpServerFinish(
  method: Ref<string>,
  url: Ref<string>,
  path: Ref<string>,
  status: i64,
): void {
  if (__diagHttpFinishCount.load() === 0) return;
  let reqObj = new Map<string, JsonValue>();
  reqObj.set("method", method.clone());
  reqObj.set("url", url.clone());
  reqObj.set("path", path.clone());
  let resObj = new Map<string, JsonValue>();
  resObj.set("statusCode", status as f64);
  resObj.set("status", status as f64);
  let msg = new Map<string, JsonValue>();
  msg.set("request", reqObj);
  msg.set("response", resObj);
  __diagPublishByName("http.server.response.finish", msg);
}

function __diagUndiciReq(
  method: Ref<string>,
  url: Ref<string>,
  secure: boolean,
  authority: Ref<string>,
  path: Ref<string>,
): Map<string, JsonValue> {
  let reqObj = new Map<string, JsonValue>();
  reqObj.set("method", method.clone());
  reqObj.set("origin", (secure ? "https://" : "http://") + authority);
  reqObj.set("path", path.clone());
  reqObj.set("url", url.clone());
  return reqObj;
}

function __diagUndiciCreate(
  method: Ref<string>,
  url: Ref<string>,
  secure: boolean,
  authority: Ref<string>,
  path: Ref<string>,
): void {
  if (__diagUndiciCreateCount.load() === 0) return;
  let msg = new Map<string, JsonValue>();
  msg.set("request", __diagUndiciReq(method, url, secure, authority, path));
  __diagPublishByName("undici:request:create", msg);
}

function __diagUndiciHeaders(
  method: Ref<string>,
  url: Ref<string>,
  secure: boolean,
  authority: Ref<string>,
  path: Ref<string>,
  status: i64,
  statusText: Ref<string>,
): void {
  if (__diagUndiciHeadersCount.load() === 0) return;
  let resObj = new Map<string, JsonValue>();
  resObj.set("statusCode", status as f64);
  resObj.set("statusText", statusText.clone());
  let msg = new Map<string, JsonValue>();
  msg.set("request", __diagUndiciReq(method, url, secure, authority, path));
  msg.set("response", resObj);
  __diagPublishByName("undici:request:headers", msg);
}

function __diagUndiciTrailers(
  method: Ref<string>,
  url: Ref<string>,
  secure: boolean,
  authority: Ref<string>,
  path: Ref<string>,
  status: i64,
): void {
  if (__diagUndiciTrailersCount.load() === 0) return;
  let resObj = new Map<string, JsonValue>();
  resObj.set("statusCode", status as f64);
  let msg = new Map<string, JsonValue>();
  msg.set("request", __diagUndiciReq(method, url, secure, authority, path));
  msg.set("response", resObj);
  __diagPublishByName("undici:request:trailers", msg);
}

function __diagUndiciError(
  method: Ref<string>,
  url: Ref<string>,
  secure: boolean,
  authority: Ref<string>,
  path: Ref<string>,
  message: Ref<string>,
): void {
  if (__diagUndiciErrorCount.load() === 0) return;
  let errObj = new Map<string, JsonValue>();
  errObj.set("message", message.clone());
  let msg = new Map<string, JsonValue>();
  msg.set("request", __diagUndiciReq(method, url, secure, authority, path));
  msg.set("error", errObj);
  __diagPublishByName("undici:request:error", msg);
}
