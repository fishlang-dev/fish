// permessage-deflate's runs over the zlib runtime, for a program with a WebSocket route.
function __wsZlibOn(): boolean {
  return true;
}

// A message's payload deflated raw with a window of bits, or inflated whole, a message that ends
// without the stream's end included. code is 0 when it ran, 2 when the output passed limit, and 1
// for anything else, bytes then empty.
function __wsZlib(
  inflating: boolean,
  bits: i64,
  data: Ref<u8[]>,
  limit: i64,
): { code: i64; bytes: u8[] } {
  const none: u8[] = [0 as u8];
  let result: i64[] = [0, 0, 0];
  const done = unsafe {
    fsh_rt_zlib_run(
      inflating ? 2 : 0,
      -bits,
      -1,
      8,
      0,
      ptrOf(none[0]),
      0,
      data.length === 0 ? ptrOf(none[0]) : ptrOf(data[0]),
      data.length as i64,
      limit,
      mutPtrOf(result[0]),
    )
  };
  let out: u8[] = new Array(result[2] === 0 ? 1 : result[2]).fill(0 as u8);
  unsafe {
    fsh_rt_zlib_take(done, mutPtrOf(out[0]));
  }
  if (result[0] !== 0 || result[2] === 0) out = [];
  return { code: result[0] === 2 ? 2 : result[0] === 0 ? 0 : 1, bytes: out };
}
