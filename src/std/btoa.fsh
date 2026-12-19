// btoa and atob, as the HTML spec has them: base64 of a string's characters as Latin-1 bytes. The
// UTF-8 the string holds is read back as code points up to U+00FF.
function btoa(data: string): string throws TypeError {
  const text = new TextEncoder().encode(data);
  let bytes: u8[] = [];
  bytes.reserve(text.length as i64);
  let i: usize = 0;
  while (i < text.length) {
    const b = text[i];
    if (b < 0x80) {
      bytes.push(b);
      i += 1;
    } else if (b === 0xc2 || b === 0xc3) {
      bytes.push(((b & 3) << 6) | (text[i + 1] & 63));
      i += 2;
    } else {
      throw new TypeError(
        "btoa takes characters up to U+00FF; for other text, encode it as UTF-8 first, as in 'new TextEncoder().encode(s).toBase64()'",
      );
    }
  }
  return __arrayBase64Text(bytes, false, true);
}
