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
// case: messages_parser_found_token
// error: error[E0001]: expected an expression, found ';'
function main() {
  let x = ;
}
// case: messages_parser_found_string
// error: error[E0001]: expected ';', found a string literal
function main() {
  const x = 1 "a";
}
// case: messages_parser_found_end
// error: error[E0001]: expected '}', found end of file
function main() {
// case: messages_parser_pipe_topic
// error: error[E0004]: the right side of '|>' must use the topic '%'
function f(n: i64): i64 {
  return n;
}
function main() {
  console.log(1 |> f(1));
}
