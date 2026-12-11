declare function fsh_rt_zone_offset(name: Ptr<u8>, length: i64, at: i64): i64;

// An IANA zone's offset from UTC in milliseconds at a time, from the system's zoneinfo or the
// table the runtime embeds; a name that is no zone panics, where JavaScript throws a RangeError.
function __dateZoneOffset(zone: string, ms: i64): i64 {
  const name = new TextEncoder().encode(zone);
  const at = (ms - (((ms % 1000) + 1000) % 1000)) / 1000;
  // The runtime's answer for a name that is no zone.
  const none: i64 = 1000000000;
  const seconds =
    name.length === 0
      ? none
      : unsafe { fsh_rt_zone_offset(ptrOf(name[0]), name.length as i64, at) };
  assert(seconds !== none, "Invalid time zone specified: " + zone);
  return seconds * 1000;
}
