// case: encoding_base32_vectors
// expect: "" "" ""
// expect: "MY======" "CO======" "CR"
// expect: "MZXQ====" "CPNG====" "CSQG"
// expect: "MZXW6===" "CPNMU===" "CSQPY"
// expect: "MZXW6YQ=" "CPNMUOG=" "CSQPYRG"
// expect: "MZXW6YTB" "CPNMUOJ1" "CSQPYRK1"
// expect: "MZXW6YTBOI======" "CPNMUOJ1E8======" "CSQPYRK1E8"
// expect: MZXW6YTBOI
// RFC 4648 section 10's test vectors in its two alphabets, and the same bytes in Crockford's.
import { toBase32 } from "std:encoding";
function main() {
  for (const s of ["", "f", "fo", "foo", "foob", "fooba", "foobar"]) {
    const b = new TextEncoder().encode(s);
    console.log(JSON.stringify(toBase32(b)), JSON.stringify(toBase32(b, { alphabet: "base32hex" })), JSON.stringify(toBase32(b, { alphabet: "crockford" })));
  }
  console.log(toBase32(new TextEncoder().encode("foobar"), { omitPadding: true }));
}
// case: encoding_base32_decode
// expect: foobar foobar foobar foobar
// expect: true
// Either case, padding or none, and Crockford's hyphens and look-alike letters; every length of
// bytes round-trips through every alphabet.
import { fromBase32, toBase32, EncodingError } from "std:encoding";
function main(): void throws EncodingError {
  const text = (b: u8[]): string => new TextDecoder().decode(b);
  console.log(text(fromBase32("MZXW6YTBOI======")), text(fromBase32("mzxw6ytboi")), text(fromBase32("CPNMUOJ1E8", { alphabet: "base32hex" })), text(fromBase32("csqp-yrkie8", { alphabet: "crockford" })));
  let all: u8[] = [];
  for (let i = 0; i < 40; i++) all.push(((i * 37 + 11) % 256) as u8);
  const alphabets: ("base32" | "base32hex" | "crockford")[] = ["base32", "base32hex", "crockford"];
  let same = true;
  for (let n = 0; n < 40; n++) {
    const part = all.slice(0, n);
    for (const a of alphabets) {
      if (fromBase32(toBase32(part, { alphabet: a }), { alphabet: a }).join(",") !== part.join(",")) same = false;
      if (fromBase32(toBase32(part, { alphabet: a, omitPadding: true }), { alphabet: a }).join(",") !== part.join(",")) same = false;
    }
  }
  console.log(same);
}
// case: encoding_base32_errors
// expect: EncodingError base32 text of 9 characters doesn't end on a whole byte: "MZXW6YTBO"
// expect: EncodingError base32 text goes on after its padding, at 8: "MZ======X"
// expect: EncodingError base32 padding must make the text a multiple of 8 characters: "MZXW6="
// expect: EncodingError "1" at 1 isn't a base32 character
import { fromBase32 } from "std:encoding";
function main() {
  for (const bad of ["MZXW6YTBO", "MZ======X", "MZXW6=", "M1"]) {
    try {
      fromBase32(bad);
    } catch (e) {
      console.log(e.name, e.message);
    }
  }
}
// case: encoding_base58
// expect: 2NEpo7TZRRrLZSi2U t1Zv2yaZ
// expect: 11LiA 0,0,1,2,255
// expect: Hello World! true
// expect: EncodingError "0" at 0 isn't a base58 character
// Bitcoin's alphabet, leading zero bytes as leading 1s, and every length round-tripping.
import { fromBase58, toBase58, EncodingError } from "std:encoding";
function main(): void throws EncodingError {
  console.log(toBase58(new TextEncoder().encode("Hello World!")), toBase58(new TextEncoder().encode("foobar")));
  const zeros: u8[] = [0, 0, 1, 2, 255];
  console.log(toBase58(zeros), fromBase58(toBase58(zeros)).join(","));
  let all: u8[] = [];
  for (let i = 0; i < 60; i++) all.push(((i * 91 + 3) % 256) as u8);
  let same = true;
  for (let n = 0; n < 60; n++) if (fromBase58(toBase58(all.slice(0, n))).join(",") !== all.slice(0, n).join(",")) same = false;
  console.log(new TextDecoder().decode(fromBase58("2NEpo7TZRRrLZSi2U")), same);
  try {
    fromBase58("0OIl");
  } catch (e) {
    console.log(e.name, e.message);
  }
}
