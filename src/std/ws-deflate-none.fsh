// A program that writes no WebSocket route agrees to no compression, so zlib isn't linked for it.
function __wsZlibOn(): boolean {
  return false;
}
function __wsZlib(
  _inflating: boolean,
  _bits: i64,
  _data: Ref<u8[]>,
  _limit: i64,
): { code: i64; bytes: u8[] } {
  return { code: 1, bytes: [] };
}
