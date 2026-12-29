// U+2028 (Line Separator) and U+2029 (Paragraph Separator) act as line terminators in the lexer.

// case: lexer_u2028_u2029_line_ends
// expect: ls
// expect: ps
function main() {
  // comment ended by LS console.log("ls");   // comment ended by PS console.log("ps");
}

// case: lexer_u2028_in_regex
// error: unterminated
function main() {
  const r = /abc def/;
  console.log(r.test("abc"));
}
