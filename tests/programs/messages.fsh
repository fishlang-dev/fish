// case: messages_unexpected_character
// error: error[E0002]: unexpected character '¤'
function main() {
  const x = ¤;
}
// case: messages_binary_digit
// error: error[E0002]: binary digit expected
function main() {
  console.log(0b);
}
// case: messages_unterminated_comment
// error: error[E0002]: unterminated comment
function main() {
  /* never closed
}
