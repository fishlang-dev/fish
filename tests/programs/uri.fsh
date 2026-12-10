// The global encodeURIComponent, encodeURI, decodeURIComponent and decodeURI, checked against
// what Node prints, and the URIError their decoders throw.
// case: uri_encode
// expect: a%20b%26c%3Dd%2F%C3%A9%3F%23%E2%82%AC%F0%9F%98%80%3B%3A%40%2B%24%2C!~*'()
// expect: a%20b&c=d/%C3%A9?#%E2%82%AC%F0%9F%98%80;:@+$,!~*'()
// expect: []
function main(): void throws URIError {
  const s = "a b&c=d/é?#€😀;:@+$,!~*'()";
  console.log(encodeURIComponent(s));
  console.log(encodeURI(s));
  console.log(`[${encodeURIComponent("")}]`);
}
// case: uri_decode
// expect: a b&c=d/é?#€😀;:@+$,!~*'()
// expect: a b%26c%3Dd%2Fé%3F%23€😀%3B%3A%40%2B%24%2C!~*'()
// expect: a b&c=d/é?#€😀;:@+$,!~*'()
// expect: €x€
// expect: %3b%2FA
// expect: plain
function main(): void throws URIError {
  const s = "a b&c=d/é?#€😀;:@+$,!~*'()";
  console.log(decodeURIComponent(encodeURIComponent(s)));
  console.log(decodeURI(encodeURIComponent(s)));
  console.log(decodeURI(encodeURI(s)));
  console.log(decodeURIComponent("%E2%82%ACx%e2%82%ac"));
  console.log(decodeURI("%3b%2F%41"));
  console.log(decodeURIComponent("plain"));
}
// case: uri_errors
// A malformed escape, a cut-short, overlong, surrogate or too-large sequence, and a lone surrogate
// to encode each throw URIError.
// expect: % URIError URI malformed true
// expect: %zz URIError URI malformed true
// expect: %41% URIError URI malformed true
// expect: %C3 URIError URI malformed true
// expect: %C3%41 URIError URI malformed true
// expect: %C0%80 URIError URI malformed true
// expect: %ED%A0%80 URIError URI malformed true
// expect: %F4%90%80%80 URIError URI malformed true
// expect: %FF URIError URI malformed true
// expect: URIError URI malformed true
// expect: true
function decoded(s: string) {
  try {
    console.log(decodeURIComponent(s));
  } catch (e) {
    console.log(s, e.name, e.message, e instanceof URIError);
  }
}
function main() {
  for (const s of ["%", "%zz", "%41%", "%C3", "%C3%41", "%C0%80", "%ED%A0%80", "%F4%90%80%80", "%FF"]) decoded(s);
  try {
    console.log(encodeURIComponent("\uD800"));
  } catch (e) {
    console.log(e.name, e.message, e instanceof URIError);
  }
  console.log(Error.isError(new URIError("x")));
}
// case: uri_own_encode
// A program's own encodeURIComponent keeps its name, and std's decodeURIComponent stays.
// expect: mine a b
// expect: a b
function encodeURIComponent(s: string): string { return "mine " + s; }
function main(): void throws URIError {
  console.log(encodeURIComponent("a b"));
  console.log(decodeURIComponent("a%20b"));
}
