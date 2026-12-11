// What serve calls from TRACE, as stubs, in a program that imports none of std:trace, std:log and
// std:metrics: nothing there can turn tracing or request logs on.
type __traceRecord = boolean;

function __traceOn(): boolean {
  return false;
}

function __traceWords(): i64[] {
  return [];
}

function __traceEnter(_words: Ref<i64[]>): void {}

function __traceRequest(_req: Ref<Request>): __traceRecord {
  return false;
}

function __traceServed(_open: Mut<__traceRecord[]>, _status: i64): void {}

async function __traceMetricsEvery(_stop: AbortSignal): Promise<void> {}

async function __traceSend(): Promise<void> {}

function __logServed(
  _method: string,
  _path: string,
  _status: i64,
  _began: f64,
  _cost: Ref<i64[]>,
): void {}
