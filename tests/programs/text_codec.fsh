// case: text_codec_basics
// expect: 11 195 169
// expect: héllo 🐟 8
// expect: h�i�
// expect: 5 239 191 189
// expect: �A���������€ 12
// expect: 0 0
// expect: 1 A
// UTF-8 as the web's TextEncoder and TextDecoder convert it, broken bytes included.
function main() {
  const bytes = new TextEncoder().encode("héllo 🐟");
  console.log(bytes.length, bytes[1], bytes[2]);
  const back = new TextDecoder().decode(bytes);
  console.log(back, back.length);
  let bad: u8[] = [104, 255, 105, 0xE2, 0x82];
  console.log(new TextDecoder().decode(bad));
  const lone = new TextEncoder().encode("a\uD800b");
  console.log(lone.length, lone[1], lone[2], lone[3]);
  let mixed: u8[] = [0xF0, 0x9F, 0x41, 0xED, 0xA0, 0x80, 0xC0, 0x80, 0xF4, 0x90, 0x80, 0x80, 0xE2, 0x82, 0xAC];
  const out = new TextDecoder().decode(mixed);
  console.log(out, out.length);
  const empty = new TextEncoder().encode("");
  console.log(empty.length, new TextDecoder().decode(empty).length);
  let bom: u8[] = [0xEF, 0xBB, 0xBF, 0x41];
  const stripped = new TextDecoder().decode(bom);
  console.log(stripped.length, stripped);
}
// case: text_decoder_fatal
// expect: hi h 1
// expect: TypeError: The encoded data was not valid for encoding utf-8
// expect: TypeError: The encoded data was not valid for encoding utf-8
// expect: TypeError: The encoded data was not valid for encoding utf-8
// expect: � h
// fatal refuses a stray byte, a cut-short sequence and a surrogate's encoding, where the default
// decoder gives U+FFFD; a U+FFFD that is in the input is valid.
function decoded(bytes: u8[]): string {
  try {
    return new TextDecoder("utf-8", { fatal: true }).decode(bytes);
  } catch (e) {
    return `${e.name}: ${e.message}`;
  }
}
function main() {
  console.log(decoded([104, 105]), decoded([0xEF, 0xBB, 0xBF, 104]), decoded([0xEF, 0xBF, 0xBD]).length);
  console.log(decoded([0xFF]));
  console.log(decoded([0xF0, 0x9F, 0x98]));
  console.log(decoded([0xED, 0xA0, 0x80]));
  console.log(new TextDecoder().decode([0xFF]), new TextDecoder("utf8", { fatal: false }).decode([104]));
}
// case: text_decoder_fatal_uncaught
// error: 'main' must declare 'throws TypeError'
function main() {
  console.log(new TextDecoder("utf-8", { fatal: true }).decode([104]));
}
// case: text_decoder_fatal_not_literal
// error: 'TextDecoder' takes fatal as a literal, true or false
function main() {
  const fatal = true;
  console.log(new TextDecoder("utf-8", { fatal }).decode([104]));
}
// case: text_decoder_stream
// expect: "A" "" "€B" ""
// expect: "A" "�"
// expect: "x" BOM+"x" BOM+"x" "x"
// expect: "" "y"
// expect: BOM+"x" true false utf-8 false
// expect: "��" "" "😀" "€"
function show(s: string): string {
  return s.startsWith("\uFEFF") ? "BOM+" + JSON.stringify(s.slice(1)) : JSON.stringify(s);
}
function main() {
  const d = new TextDecoder();
  const a: u8[] = [0x41, 0xE2];
  const b: u8[] = [0x82];
  const c: u8[] = [0xAC, 0x42];
  const none: u8[] = [];
  console.log(show(d.decode(a, { stream: true })), show(d.decode(b, { stream: true })), show(d.decode(c, { stream: true })), show(d.decode(none)));
  console.log(show(d.decode(a, { stream: true })), show(d.decode(none)));
  const bom: u8[] = [0xEF, 0xBB, 0xBF, 0x78];
  const bomHalf: u8[] = [0xEF, 0xBB];
  const bomRest: u8[] = [0xBF, 0x79];
  console.log(show(d.decode(bom, { stream: true })), show(d.decode(bom, { stream: true })), show(d.decode(bom)), show(d.decode(bom)));
  console.log(show(d.decode(bomHalf, { stream: true })), show(d.decode(bomRest)));
  const keep = new TextDecoder("utf-8", { ignoreBOM: true });
  console.log(show(keep.decode(bom)), keep.ignoreBOM, d.ignoreBOM, d.encoding, d.fatal);
  const bad: u8[] = [0xE0, 0x80];
  const four: u8[] = [0xF0, 0x9F, 0x98];
  const fourEnd: u8[] = [0x80];
  const euro: u8[] = [0xE2, 0x82, 0xAC];
  console.log(show(d.decode(bad, { stream: true })), show(d.decode(four, { stream: true })), show(d.decode(fourEnd, { stream: true })), show(d.decode(euro)));
}
// case: text_decoder_fatal_stream
// expect: A true true utf-8
// expect: TypeError: The encoded data was not valid for encoding utf-8
// expect: 2 x
function main() throws TypeError {
  const f = new TextDecoder("utf-8", { fatal: true, ignoreBOM: true });
  console.log(f.decode([0x41, 0xE2], { stream: true }), f.fatal, f.ignoreBOM, f.encoding);
  try {
    f.decode([]);
  } catch (e) {
    console.log(`${e.name}: ${e.message}`);
  }
  console.log(f.decode([0xEF, 0xBB, 0xBF, 0x78]).length, new TextDecoder("utf-8", { fatal: true }).decode([0xEF, 0xBB, 0xBF, 0x78]));
}
