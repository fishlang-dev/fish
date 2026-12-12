declare function adler32(start: u64, data: Ptr<u8>, length: u32): u64;

// zlib's Adler-32 of `bytes`, linked through this package's `links` rather than `--link`.
export function adler(bytes: u8[], length: u32): u64 {
  return unsafe { adler32(1, ptrOf(bytes[0]), length) };
}
