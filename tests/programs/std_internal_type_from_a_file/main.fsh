// error: '__traceEnter'
// A type a file gives the name of one of std's functions doesn't make the function reachable.
import { span } from "std:trace";
import type { __traceEnter } from "./types.fsh";
function main() {
  let s = span("one"); s.end();
  const id: __traceEnter = 1;
  __traceEnter([id]);
}
