
// Date's zones in a program that never writes timeZone, which so can't name one, keeping the
// runtime's zone table out of it.
function __dateZoneOffset(zone: string, ms: i64): i64 {
  assert(false, "Invalid time zone specified: " + zone);
  return ms - ms;
}
