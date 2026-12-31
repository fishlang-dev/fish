type __traceOpen = boolean[];

function __traceFetch(
  _method: string,
  _url: string,
  _host: string,
  _port: i64,
): __traceOpen {
  return [];
}

function __traceHeader(_open: Ref<__traceOpen>): string {
  return "";
}

function __traceFetched(_open: Mut<__traceOpen>, _status: i64): void {}

function __traceQuery(system: string, sql: string): __traceOpen {
  __errorsBreadcrumbQuery(system, sql);
  return [];
}

function __traceCommand(_system: string, _command: string): __traceOpen {
  return [];
}

function __traceMessaging(
  _system: string,
  _operation: string,
  _destination: string,
): __traceOpen {
  return [];
}

function __traceDone(_open: Mut<__traceOpen>, _failure: string | null): void {}
