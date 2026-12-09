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
// case: messages_expr_arguments
// error: error[E0501]: expected 2 arguments, but got 1
function add(a: i64, b: i64): i64 {
  return a + b;
}
function main() {
  console.log(add(1));
}
// case: messages_expr_holds_values
// error: error[E0501]: 'E.A' holds 2 values, but 1 was given
enum E {
  A(i64, i64),
}
function main() {
  const x = E.A(1);
}
// case: messages_expr_condition
// error: error[E0102]: condition must be a boolean, not 'i64'; compare explicitly, e.g. 'n !== 0'
function main() {
  const n = 1;
  if (n) {
    console.log(n);
  }
}
// case: messages_expr_loose_equality
// error: error[E0802]: '==' is not supported; use '==='
function main() {
  const x = 1;
  console.log(x == 2);
}
// case: messages_expr_no_property
// error: error[E0502]: property 'size' does not exist on type 'string'
function main() {
  const s: string = "a";
  console.log(s.size);
}
// case: messages_expr_protected_member
// error: error[E0709]: property 'x' is protected and only accessible within class 'A' and its subclasses
class A {
  protected x: i64;
  constructor() {
    this.x = 1;
  }
}
function main() {
  const a = new A();
  console.log(a.x);
}
// case: messages_expr_literal_range
// error: error[E0110]: '300' doesn't fit in 'u8', which holds 0 to 255
function main() {
  const x: u8 = 300;
  console.log(x);
}
// case: messages_expr_unknown_function
// error: error[E0401]: unknown function 'zzqx'
function main() {
  zzqx();
}
// case: messages_interop_race_empty
// error: error[E0305]: 'Promise.race' needs a Promise to wait for; an empty race never settles
async function main() {
  const r = await Promise.race([]);
}
// case: messages_interop_timer_args
// error: error[E0504]: 'setTimeout' takes the function to run, then the milliseconds to wait
async function main(): Promise<void> {
  setTimeout();
}
// case: messages_interop_helper_count
// error: error[E0504]: 'take' takes 1 argument, a count
function* count(n: i64): Generator<i64> {
  for (let i = 0; i < n; i++) yield i;
}

function main() {
  console.log(count(3).take().toArray());
}
// case: messages_builtin_set_keys
// error: error[E0504]: 'Object.keys' reads an object's fields, and a Set has none; use the Set's own 'keys()'
function main() {
  const s = new Set<string>();
  console.log(Object.keys(s));
}
// case: messages_builtin_set_method
// error: error[E0502]: 'Set' has no method 'frob' yet
function main() {
  const s = new Set<string>();
  s.frob();
}
// case: messages_builtin_buffer_compare
// error: error[E0504]: 'Buffer.compare' takes the two Buffers to compare
function main() {
  console.log(Buffer.compare(Buffer.from("a")));
}
// case: messages_expr_argument_not_assignable
// error: argument of type 'string' is not assignable to parameter of type 'i64'
function f(n: i64): i64 {
  return n;
}
function main() {
  const s: string = "a";
  console.log(f(s));
}
// case: messages_expr_type_not_assignable
// error: type 'string' is not assignable to type 'i64'
function main() {
  const s: string = "a";
  const n: i64 = s;
  console.log(n);
}
// case: messages_expr_new_array_one
// error: error[E0104]: 'new Array(x)' of one value that isn't a length makes '[x]'; write 'Array.of(x)' or '[x]'
function main() {
  const xs = new Array("a");
  console.log(xs.length);
}
// case: messages_library_string_one_argument
// error: error[E0504]: 'repeat' takes 1 argument
function main() {
  const s = "ab";
  console.log(s.repeat());
}
// case: messages_library_string_argument_range
// error: error[E0504]: 'startsWith' takes 1 or 2 arguments
function main() {
  const s = "ab";
  console.log(s.startsWith());
}
// case: messages_library_array_at
// error: error[E0504]: 'at' takes a position, like 'at(-1)' for the last element
function main() {
  const xs: i64[] = [1, 2];
  console.log(xs.at());
}
// case: messages_library_regex_last_index
// error: error[E0508]: a Fish regex keeps no 'lastIndex', so 'test' on a regex with the 'g' flag would start at 0 every time;  drop the flag
function main() {
  const r = /a/g;
  console.log(r.test("a"));
}
// case: messages_check_redeclare
// error: error[E0402]: cannot redeclare 'x' in the same scope
function main() {
  let x = 1;
  let x = 2;
  console.log(x);
}
// case: messages_check_break_outside
// error: error[E0604]: 'break' can only be used inside a loop or 'switch'
function main() {
  break;
}
// case: messages_check_let_needs_type
// error: error[E0406]: 'x' needs a type to be declared without a value, like 'let x: string'; Fish doesn't work it out from later assignments
function main() {
  let x;
  x = 1;
  console.log(x);
}
// case: messages_check_must_declare_throws
// error: error[E0602]: 'f' must declare 'throws Error' after its return type to throw here, or catch it with try/catch
function f(): void {
  throw new Error("no");
}
function main() {
  f();
}
// case: messages_resolve_cannot_find_type
// error: error[E0105]: cannot find type 'Strin'
function main() {
  let x: Strin = "a";
  console.log(x);
}
// case: messages_resolve_not_generic
// error: error[E0106]: type 'string' is not generic
function main() {
  let x: string<i64> = "a";
  console.log(x);
}
// case: messages_resolve_alias_type_args
// error: error[E0106]: type 'Pair' expects 2 type arguments, but got 1
type Pair<A, B> = { a: A; b: B };
function main() {
  let p: Pair<i64> = { a: 1, b: 2 };
  console.log(p.a);
}
// case: messages_typefns_pick_not_field
// error: error[E0114]: 'z' isn't a field of '{ x: i64; y: i64 }', so 'Pick' can't keep it
type P = { x: i64; y: i64 };
function main() {
  let q: Pick<P, "z"> = {};
  console.log(q);
}
// case: messages_control_var
// error: error[E0802]: 'var' is not supported; use 'let' or 'const'
function main() {
  var x = 1;
  console.log(x);
}
// case: messages_destructuring_no_property
// error: error[E0003]: the object on the right has no property 'z' for this target
function main() {
  let x = 0;
  let z = 0;
  ({ x, z } = { x: 1, y: 2 });
  console.log(x + z);
}
// case: messages_classes_one_constructor
// error: error[E0703]: a class can have only one constructor
class A {
  constructor() {}
  constructor() {}
}
function main() {
  new A();
}
// case: messages_enums_duplicate_member
// error: error[E0707]: duplicate enum member 'A'
enum E { A, A }
function main() {
  console.log(E.A);
}
// case: messages_operators_booleans
// error: error[E0103]: operator '&' can't be applied to booleans; use '&&'
function main() {
  const a = true;
  const b = false;
  console.log(a & b);
}
// case: messages_defaults_after_required
// error: error[E0408]: a parameter with a default has to come after the required ones, since Fish calls leave out only trailing arguments
function f(x: i64 = 1, y: i64): i64 {
  return x + y;
}
function main() {
  console.log(f(1, 2));
}
// case: messages_overloads_return_type
// error: error[E0410]: an overload signature needs its return type, as in 'function f(x: string): string;'
function f(x: string);
function f(x: string): string {
  return x;
}
function main() {
  console.log(f("a"));
}
// case: messages_generics_type_argument_count
// error: error[E0106]: type 'Box' expects 1 type argument, but got 2
class Box<T> {
  value: T;
  constructor(value: T) {
    this.value = value;
  }
}
function main() {
  let b: Box<i64, i64> = new Box(1);
  console.log(b.value);
}
// case: messages_moves_part_moved
// error: error[E0201]: 'a.length' can't be used here because 'a' was moved
// error: note: 'a' moved here: 'b' owns it now; use 'a.clone()' to keep a copy
function main() {
  const a = [1, 2];
  const b = a;
  console.log(a.length, b.length);
}
// case: messages_moves_earlier_pass
// error: error[E0201]: 'xs' was moved, so it can't be used here (in an earlier pass through this loop)
// error: note: 'xs' moved here: 'ys' owns it now; use 'xs.clone()' to keep a copy
function main() {
  let xs = [1, 2];
  for (let i = 0; i < 2; i++) {
    const ys = xs;
    console.log(ys.length);
  }
}
// case: messages_moves_lent_to_loop
// error: error[E0203]: cannot change 'xs' while a 'for...of' loop is reading 'xs'
// error: note: 'xs' is lent here, so it can't change or move until the loop ends
function main() {
  let xs = [1, 2];
  for (const x of xs) {
    xs.push(x);
  }
  console.log(xs.length);
}
// case: messages_match_uncovered
// error: error[E0607]: this match doesn't cover Color.Blue; add 'case Color.Blue =>', or 'case _ =>' for the rest
enum Color { Red, Green, Blue }
function main() {
  const c: Color = Color.Red;
  const n = match (c) {
    case Color.Red => 1,
    case Color.Green => 2,
  };
  console.log(n);
}
// case: messages_modules_missing_json
// error: error[E0901]: can't find the file './nope.json' imports from
import data from "./nope.json";
function main() {
  console.log(data);
}
// case: messages_modules_import_type
// error: error[E0911]: an import's type 'yaml' isn't supported; Fish takes 'json', 'text', 'bytes' and 'openapi'
import data from "./data.yaml" with { type: "yaml" };
function main() {
  console.log(data);
}
// case: messages_parseargs_default_array
// error: error[E0504]: the option 'tag' gives a string array, so its default is a string[] too
import { parseArgs } from "node:util";
function main(): void throws ParseArgsError {
  parseArgs({ options: { tag: { type: "string", multiple: true, default: "x" } } });
}
// case: messages_parseargs_option_keys
// error: error[E0504]: 'parseArgs' takes the option 'v' with its keys written as names
import { parseArgs } from "node:util";
function main(): void throws ParseArgsError {
  parseArgs({ options: { v: { [`type`]: "boolean" } } });
}
// case: messages_macro_argument_range
// error: error[E1103]: the macro 'pick' takes 1 to 2 arguments after what it is applied to, but this gives 0
macro function pick(input: Ast, a: string, b: string = "b"): Ast {
  return input;
}
@pick function f() {}
function main() {}
// case: messages_test_each_no_values
// error: error[E1106]: this case gives 0 values but the test takes 2; give each parameter a value, or a default
test.each([[]])("%#", (a: i64, b: i64) => {});
function main() {}
