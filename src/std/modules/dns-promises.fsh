import { isIP } from "std:net";

declare function fsh_rt_dns_lookup(
  host: Ptr<u8>,
  family: i64,
  out: MutPtr<u8>,
  size: i64,
): i64;

// An address lookup gives, as Node's: its text and 4 or 6.
export type LookupAddress = { address: string; family: i64 };

// The host's addresses in the order the system resolver gives them, as Node's default
// order "verbatim"; an IP address is its own answer, whatever family asks for.
@blocking
function resolved(host: string, family: i64): LookupAddress[] throws IoError {
  if (family !== 0 && family !== 4 && family !== 6) {
    let e = new IoError(
      `The property 'options.family' must be one of: 0, 4, 6. Received ${family}`,
    );
    e.code = "ERR_INVALID_ARG_VALUE";
    throw e;
  }
  const literal = isIP(host);
  if (literal !== 0) return [{ address: host.clone(), family: literal }];
  let e = new IoError(`getaddrinfo ENOTFOUND ${host}`);
  e.code = "ENOTFOUND";
  e.syscall = "getaddrinfo";
  if (host.includes("\0")) throw e;
  let out: u8[] = new Array(4096).fill(0 as u8);
  const n = unsafe {
    fsh_rt_dns_lookup(cString(host), family, mutPtrOf(out[0]), 4096)
  };
  if (n === -2) {
    e.message = `getaddrinfo EAI_AGAIN ${host}`;
    e.code = "EAI_AGAIN";
  }
  if (n < 0) throw e;
  const text = unsafe { fromCString(ptrOf(out[0])) };
  return text
    .split("\n")
    .map((a) => ({ address: a, family: a.includes(":") ? 6 : 4 }));
}

// A call naming all: true, as lookup(host, { all: true }), is linked to lookupAll, which gives
// every address.
export async function lookup(
  host: string,
  options: { family?: i64; all?: boolean } = {},
): Promise<LookupAddress> throws IoError {
  const family = options.family ?? 0;
  let all = await spawnBlocking(() => resolved(host, family));
  return all.shift()!;
}

export async function lookupAll(
  host: string,
  options: { family?: i64; all?: boolean } = {},
): Promise<LookupAddress[]> throws IoError {
  const family = options.family ?? 0;
  return await spawnBlocking(() => resolved(host, family));
}
