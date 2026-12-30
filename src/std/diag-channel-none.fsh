function __diagHttpServerStart(
  _method: Ref<string>,
  _url: Ref<string>,
  _path: Ref<string>,
): void {}

function __diagHttpFinishOn(): boolean {
  return false;
}

function __diagHttpServerFinish(
  _method: Ref<string>,
  _url: Ref<string>,
  _path: Ref<string>,
  _status: i64,
): void {}

function __diagUndiciCreate(
  _method: Ref<string>,
  _url: Ref<string>,
  _secure: boolean,
  _authority: Ref<string>,
  _path: Ref<string>,
): void {}

function __diagUndiciHeaders(
  _method: Ref<string>,
  _url: Ref<string>,
  _secure: boolean,
  _authority: Ref<string>,
  _path: Ref<string>,
  _status: i64,
  _statusText: Ref<string>,
): void {}

function __diagUndiciTrailers(
  _method: Ref<string>,
  _url: Ref<string>,
  _secure: boolean,
  _authority: Ref<string>,
  _path: Ref<string>,
  _status: i64,
): void {}

function __diagUndiciError(
  _method: Ref<string>,
  _url: Ref<string>,
  _secure: boolean,
  _authority: Ref<string>,
  _path: Ref<string>,
  _message: Ref<string>,
): void {}
