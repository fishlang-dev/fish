// The hooks serve, fetch, trace and db drivers call from std:sentry's reporting, as stubs, in a
// program without it.
function __errorsPanicked(
  _message: string,
  _method: string,
  _path: string,
): void {}

function __errorsPanickedIn(
  _handle: Ref<i64[]>,
  _message: string,
  _method: string,
  _path: string,
): void {}

function __errorsThrown(_message: string): void {}

function __errorsWantsHeaders(): boolean {
  return false;
}

function __errorsBeginRequest(
  _method: string,
  _url: string,
  _remoteAddr: string,
  _headers: Record<string, string>,
): i64[] {
  return [];
}

function __errorsDetachRequest(_handle: Ref<i64[]>): void {}

function __errorsEndRequest(_handle: Ref<i64[]>): void {}

function __errorsSetRequestId(_id: string): void {}

function __errorsSetRoute(_route: string): void {}

function __errorsBreadcrumbLog(
  _level: i64,
  _module: string,
  _message: string,
): void {}

function __errorsBreadcrumbHttp(
  _method: string,
  _url: string,
  _status: i64,
  _error: string,
): void {}

function __errorsBreadcrumbQuery(_system: string, _sql: string): void {}
