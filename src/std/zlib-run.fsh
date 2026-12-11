declare function fsh_rt_zlib_run(
  inflating: i64,
  bits: i64,
  level: i64,
  memLevel: i64,
  strategy: i64,
  dictionary: Ptr<u8>,
  words: i64,
  data: Ptr<u8>,
  length: i64,
  limit: i64,
  result: MutPtr<i64>,
): Ptr<u8>;
declare function fsh_rt_zlib_take(run: Ptr<u8>, out: MutPtr<u8>): void;
