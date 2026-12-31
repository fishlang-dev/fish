// An entry's extra fields: any value with a JSON form, an object's fields joining the entry's own.
export interface LogFields {}

// FISH_LOG picks what is written, as RUST_LOG does for env_logger: comma-separated directives, a
// bare level (debug, info, warn, error or off) the default, info when unset, and `module=level` a
// module's own, which covers the modules named under it, as "db" does "db.pool". A bare module
// name turns all of its levels on. "info,db=debug" writes db's debug entries and everyone else's
// from info. It is read once, and an entry that is off is dropped before its fields are formatted.
// While spans go to an OTLP collector, each entry written also goes there as a log record, unless
// OTEL_LOGS_EXPORTER is "none".
// FISH_LOG_FORMAT picks the stderr format: "pretty" or "text" for aligned terminal lines, "json"
// for JSON lines, or unset/auto for pretty lines when stderr is a terminal and JSON lines
// everywhere else. NO_COLOR (when non-empty) disables ANSI colors in pretty output. OTLP export
// is unaffected by stderr formatting.

// Writes one line, {"ts", "level", "module"?, "msg", "requestId"?, ...fields}, when its level is
// on. requestId is that of the request the calling task serves, inside serve.
export function debug(message: string, fields?: LogFields): void {
  if (!__logOn(0, "")) return;
  if (fields !== null) __logWrite(0, "", message, JSON.stringify(fields));
  else __logWrite(0, "", message, "");
}

export function info(message: string, fields?: LogFields): void {
  if (!__logOn(1, "")) return;
  if (fields !== null) __logWrite(1, "", message, JSON.stringify(fields));
  else __logWrite(1, "", message, "");
}

export function warn(message: string, fields?: LogFields): void {
  if (!__logOn(2, "")) return;
  if (fields !== null) __logWrite(2, "", message, JSON.stringify(fields));
  else __logWrite(2, "", message, "");
}

export function error(message: string, fields?: LogFields): void {
  if (!__logOn(3, "")) return;
  if (fields !== null) __logWrite(3, "", message, JSON.stringify(fields));
  else __logWrite(3, "", message, "");
}

export type LogLevel = "debug" | "info" | "warn" | "error";

// Whether an entry at level from module (none, for the functions above) would be written, so a
// costly message is made only when it will be.
export function enabled(level: LogLevel, module: string = ""): boolean {
  return __logOn(
    level === "debug" ? 0 : level === "info" ? 1 : level === "warn" ? 2 : 3,
    module,
  );
}

// A module's logger, whose entries carry "module" and are filtered by FISH_LOG's directive for it.
export class Logger {
  module: string;

  constructor(module: string) {
    this.module = module;
  }

  debug(message: string, fields?: LogFields): void {
    if (!__logOn(0, this.module)) return;
    if (fields !== null)
      __logWrite(0, this.module, message, JSON.stringify(fields));
    else __logWrite(0, this.module, message, "");
  }

  info(message: string, fields?: LogFields): void {
    if (!__logOn(1, this.module)) return;
    if (fields !== null)
      __logWrite(1, this.module, message, JSON.stringify(fields));
    else __logWrite(1, this.module, message, "");
  }

  warn(message: string, fields?: LogFields): void {
    if (!__logOn(2, this.module)) return;
    if (fields !== null)
      __logWrite(2, this.module, message, JSON.stringify(fields));
    else __logWrite(2, this.module, message, "");
  }

  error(message: string, fields?: LogFields): void {
    if (!__logOn(3, this.module)) return;
    if (fields !== null)
      __logWrite(3, this.module, message, JSON.stringify(fields));
    else __logWrite(3, this.module, message, "");
  }
}

export function logger(module: string): Logger {
  return new Logger(module);
}
