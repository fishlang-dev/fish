// The hooks serve calls from std:sentry's reporting, as stubs, in a program that serves without it.
function __errorsPanicked(
  _message: string,
  _method: string,
  _path: string,
): void {}

function __errorsThrown(_message: string): void {}
