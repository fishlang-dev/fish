// C-ABI entry point for the Fish time zone runtime unit, matching src/runtime/zones.c.
// Exports only fsh_rt_zone_offset so this module satisfies library C-ABI export rules.
import { FSH_NO_ZONE, isValidZoneByte, zoneOffset } from "./zones_core.fsh";

// Exported C ABI matching src/runtime/zones.c:
//   int64_t fsh_rt_zone_offset(const uint8_t *name, int64_t len, int64_t at);
export function fsh_rt_zone_offset(name: Ptr<u8>, len: i64, at: i64): i64 {
  if (len <= 0 || len > 200 || unsafe { name.isNull() }) return FSH_NO_ZONE;
  let bytes: u8[] = [];
  for (let i: i64 = 0; i < len; i++) {
    const b = unsafe { name.offset(i).read() };
    if (!isValidZoneByte(b)) return FSH_NO_ZONE;
    if (i === 0 && b === 47) return FSH_NO_ZONE;
    bytes.push(b);
  }
  const zone = new TextDecoder().decode(bytes);
  return zoneOffset(zone, at);
}
