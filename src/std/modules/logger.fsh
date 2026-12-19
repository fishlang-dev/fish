import { styleText } from "std:util";

// How long a request took, as Hono's logger writes it: milliseconds under a second, otherwise
// rounded seconds, with commas between thousands.
export function elapsed(ms: i64): string {
  if (ms < 1000) return String(ms) + "ms";
  const digits = String((ms + 500) / 1000);
  let out = "";
  let left = digits.length;
  for (const digit of digits) {
    out += digit;
    left--;
    if (left > 0 && left % 3 === 0) out += ",";
  }
  return out + "s";
}

// The status in Hono's colors, shown only where std:util's styleText would show color.
function colored(status: i64): string {
  const text = String(status);
  const hundreds = status / 100;
  if (hundreds === 3) return styleText("cyan", text);
  if (hundreds === 4 || hundreds === 0) return styleText("yellow", text);
  if (hundreds === 5) return styleText("red", text);
  if (hundreds === 7) return styleText("magenta", text);
  return styleText("green", text);
}

// A Router middleware printing `<-- GET /path` as each request comes in and
// `--> GET /path 200 3ms` as its response goes out, through print, console.log by default, as
// Hono's logger does.
export function logger(
  print?: (line: string) => void,
): (
  req: Request,
  next: (req: Request) => Promise<Response>,
) => Promise<Response> {
  return async (req, next) => {
    const route = req.method + " " + req.path;
    const incoming = "<-- " + route;
    if (print !== null) print(incoming);
    else console.log(incoming);
    const start = Date.now();
    const res = await next(req);
    const outgoing =
      "--> " +
      route +
      " " +
      colored(res.status) +
      " " +
      elapsed(Date.now() - start);
    if (print !== null) print(outgoing);
    else console.log(outgoing);
    return res;
  };
}
