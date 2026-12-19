// case: dns_lookup
// expect: 127.0.0.1 4
// expect: ::1 6
// expect: 10.0.0.1 4
// expect: true true
// expect: ENOTFOUND getaddrinfo getaddrinfo ENOTFOUND nothing.invalid
// expect: ERR_INVALID_ARG_VALUE The property 'options.family' must be one of: 0, 4, 6. Received 5
// An IP address is its own answer, whatever family asks for; `all: true` gives every address.
import { lookup } from "node:dns/promises";
import * as dns from "node:dns/promises";
async function main(): Promise<void> throws IoError {
  const v4 = await lookup("localhost", { family: 4 });
  console.log(v4.address, v4.family);
  const v6 = await lookup("::1");
  console.log(v6.address, v6.family);
  const literal = await dns.lookup("10.0.0.1", { family: 6, all: false });
  console.log(literal.address, literal.family);
  const all = await lookup("localhost", { family: 4, all: true });
  console.log(all.length > 0, all.every((a) => a.family === 4) && all.some((a) => a.address === "127.0.0.1"));
  try {
    await lookup("nothing.invalid");
  } catch (e) {
    console.log(e.code, e.syscall, e.message);
  }
  try {
    await dns.lookup("localhost", { family: 5 });
  } catch (e) {
    console.log(e.code, e.message);
  }
}
// case: dns_lookup_all_not_literal
// error: 'lookup' takes all as a literal, true or false, so whether it gives one address or all of them is known while compiling
import { lookup } from "node:dns/promises";
async function main(): Promise<void> throws IoError {
  const every = process.argv.length > 5;
  const _found = await lookup("localhost", { all: every });
}
