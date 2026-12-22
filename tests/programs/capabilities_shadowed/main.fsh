// expect: 3 4 5
// expect: 6 7
// expect: ran
// A dependency's parameters, constants and own methods named as std's globals are, and a macro that
// calls the function it was given, use nothing.
import { byConst, byLoop, byMethod, byParam, logged } from "files";

@logged
function risky(): void {
  if (unsafe { 3 } === 3) console.log("ran");
}

function main(): void {
  console.log(
    byParam((url) => url.length as i64),
    byConst("four"),
    byLoop([2, 3]),
  );
  console.log(byMethod("static"), byMethod("statics"));
  again();
}
