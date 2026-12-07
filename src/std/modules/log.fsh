
// An entry's extra fields: any value with a JSON form, an object's fields joining the entry's own.
export interface LogFields {}

// Writes one line, {"ts", "level", "msg", "requestId"?, ...fields}, when the level is at least
// FISH_LOG's (debug, info, warn or error; info when unset or anything else). requestId is that of
// the request the calling task serves, inside serve.
export function debug(message: string, fields?: LogFields): void {
  if (fields !== null) entry(0, message, JSON.stringify(fields));
  else entry(0, message, "");
}

export function info(message: string, fields?: LogFields): void {
  if (fields !== null) entry(1, message, JSON.stringify(fields));
  else entry(1, message, "");
}

export function warn(message: string, fields?: LogFields): void {
  if (fields !== null) entry(2, message, JSON.stringify(fields));
  else entry(2, message, "");
}

export function error(message: string, fields?: LogFields): void {
  if (fields !== null) entry(3, message, JSON.stringify(fields));
  else entry(3, message, "");
}

const LEVELS = ["debug", "info", "warn", "error"];

// ponytail: FISH_LOG is read for every entry; keep it once read if a hot path logs at a level
// that's off.
function least(): i64 {
  const named = process.env["FISH_LOG"];
  if (named === null) return 1;
  const at = LEVELS.indexOf(named.toLowerCase());
  return at < 0 ? 1 : at;
}

// An object's fields go into the entry; any other JSON value goes in as "fields".
function entry(level: i64, message: string, fields: string): void {
  if (level < least()) return;
  let line = '{"ts":' + JSON.stringify(new Date().toISOString()) + ',"level":"' + LEVELS[level as usize] + '","msg":' + JSON.stringify(message);
  const id = __logRequest();
  if (id.length > 0) line += ',"requestId":' + JSON.stringify(id);
  if (fields.startsWith("{")) {
    if (fields.length > 2) line += "," + fields.slice(1, (fields.length as i64) - 1);
  } else if (fields.length > 0) line += ',"fields":' + fields;
  console.error(line + "}");
}
