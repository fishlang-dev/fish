// case: util_print_formats
// expect: 3 items, first 1
// expect: 100%% kept alone
import { format } from "node:util";
function main() {
  const xs = [1, 2, 3];
  print("%d items, first %s", xs.length, xs[0]);
  print("100%% kept alone");
}
// case: util_format_json
// expect: {"a":1,"b":[1,"x"],"c":null}
// expect: "q\"uote"|1.5|true|null|null
// expect: {"x":1} "w" 7
// expect: [1,2] and { a: { b: { c: [Object] } } }
// expect: "%j" left 1
import { format } from "node:util";
@derive(Json)
class P {
  x: i64 = 1;
}
function main() {
  const c: string | null = null;
  console.log(format("%j", { a: 1, b: [1, "x"], c }));
  const zero = 0.0;
  console.log(format("%j|%j|%j|%j|%j", "q\"uote", 1.5, true, null, zero / zero));
  const u: i64 | string = "w";
  print("%j %j", new P(), u, 7);
  console.log("%j and %O", [1, 2], { a: { b: { c: { d: 1 } } } });
  console.log(format("%j left", "%j", 1));
}
// case: util_format_json_refused
// error: values of type 'Q' can't be written as JSON: a class is written as JSON when it has '@derive(Json)', which 'Q' doesn't
import { format } from "node:util";
class Q {
  x: i64 = 1;
}
function main() {
  console.log(format("%s %j", 1, new Q()));
}
// case: util_format_function_refused
// error: a function formatted with '%s' isn't printed as JavaScript prints it
import { format } from "node:util";
function main() {
  const f = (x: i64): i64 => x;
  console.log(format("%s", f));
}
// case: util_format_function
// expect: f: [Function: f]
import { format } from "node:util";
function main() {
  const f = (x: i64): i64 => x;
  console.log(format("f: %O", f));
}
// case: util_format_not_a_value
// error: rest parameter
import { format } from "node:util";
function main() {
  const f = format;
}
// case: util_unknown_member
// error: 'std:util' has no export named 'promisify'
import { promisify } from "node:util";
function main() {}
// case: util_format_shadowed
// expect: mine 2
function format(a: string, b: i64): string {
  return `mine ${b}`;
}
function main() {
  console.log(format("%d", 2));
}
// case: util_inspect_depth
// expect: { a: { b: { c: [Object] } }, n: 5 }
// expect: { a: [Object], n: 5 }
// expect: { a: { b: [Object] }, n: 5 }
// expect: {
// expect:   a: { b: { c: { d: 1 } } },
// expect:   n: 5
// expect: }
// expect: {
// expect:   a: { b: { c: { d: 1 } } },
// expect:   n: 5
// expect: }
// expect: [ [ [Array] ] ]
// expect: [Object]
import { inspect } from "node:util";
function main() {
  const v = { a: { b: { c: { d: 1 } } }, n: 5 };
  console.log(inspect(v));
  console.log(inspect(v, { depth: 0 }));
  console.log(inspect(v, { depth: 1 }));
  console.log(inspect(v, { depth: null }));
  console.log(inspect(v, { depth: Number.POSITIVE_INFINITY }));
  const d = 1.5;
  console.log(inspect([[[[1, 2]]]], { depth: d }));
  console.log(inspect(v, { depth: -1 }));
}
// case: util_inspect_compact_numbers
// expect: {
// expect:   a: 1,
// expect:   b: [
// expect:     1,
// expect:     2
// expect:   ]
// expect: }
// expect: {
// expect:   a: 1,
// expect:   b: [ 1, 2 ]
// expect: }
// expect: {
// expect:   a: {
// expect:     b: { c: 1 }
// expect:   }
// expect: }
import { inspect } from "node:util";
function main() {
  console.log(inspect({ a: 1, b: [1, 2] }, { compact: false }));
  console.log(inspect({ a: 1, b: [1, 2] }, { compact: 1 }));
  console.log(inspect({ a: { b: { c: 1 } } }, { compact: 1 }));
}
// case: util_inspect_compact_true
// expect: { a: 1, b: [ 1, 2 ] }
// expect: { alpha: 'aaaaaaaa',
// expect:   beta: 'bbbbbbbb',
// expect:   gamma: [ 1, 2, 3 ] }
// expect: [ 'aaaaaaaaaa',
// expect:   'bbbbbbbbbb',
// expect:   'cccccccccc' ]
// expect: { text:
// expect:    'xxxxxxxxxxxxxxxxxxxxxxxxxxxxxx' }
import { inspect } from "node:util";
function main() {
  console.log(inspect({ a: 1, b: [1, 2] }, { compact: true }));
  console.log(inspect({ alpha: "aaaaaaaa", beta: "bbbbbbbb", gamma: [1, 2, 3] }, { compact: true, breakLength: 30 }));
  console.log(inspect(["aaaaaaaaaa", "bbbbbbbbbb", "cccccccccc"], { compact: true, breakLength: 20 }));
  console.log(inspect({ text: "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxx" }, { compact: true, breakLength: 20 }));
}
// case: util_inspect_break_length
// expect: {
// expect:   alpha: 'aaaa',
// expect:   beta: 'bbbb',
// expect:   gamma: 'cccc'
// expect: }
// expect: [
// expect:     0,   7,  14,  21,  28,  35,  42,  49,
// expect:    56,  63,  70,  77,  84,  91,  98, 105,
// expect:   112, 119, 126, 133, 140, 147, 154, 161,
// expect:   168, 175, 182, 189, 196, 203
// expect: ]
// expect: [
// expect:     0,   7,  14,  21,
// expect:    28,  35,  42,  49,
// expect:    56,  63,  70,  77,
// expect:    84,  91,  98, 105,
// expect:   112, 119, 126, 133,
// expect:   140, 147, 154, 161,
// expect:   168, 175, 182, 189,
// expect:   196, 203
// expect: ]
import { inspect } from "node:util";
function main() {
  console.log(inspect({ alpha: "aaaa", beta: "bbbb", gamma: "cccc" }, { breakLength: 20 }));
  let xs: i64[] = [];
  for (let i = 0; i < 30; i++) xs.push(i * 7);
  console.log(inspect(xs, { breakLength: Number.POSITIVE_INFINITY }));
  console.log(inspect(xs, { compact: 1 }));
}
// case: util_inspect_option_unsupported
// error: the inspect option 'colors' isn't supported yet; 'inspect' takes 'depth', 'compact' and 'breakLength'
import { inspect } from "node:util";
function main() {
  console.log(inspect([1], { colors: true }));
}
// case: util_inspect_options_variable
// error: 'inspect' takes its options written in place, as in '{ depth: 4 }'; options held elsewhere aren't supported yet
import { inspect } from "node:util";
function main() {
  const options = { depth: 0 };
  console.log(inspect([1], options));
}
// case: util_inspect_option_type
// error: the inspect option 'depth' takes a number, or null for no limit, not 'string'
import { inspect } from "node:util";
function main() {
  console.log(inspect([1], { depth: "0" }));
}
// case: util_equal_unrelated
// error: have no overlap
import { isDeepStrictEqual } from "node:util";
function main() {
  const a: i64 = 1;
  console.log(isDeepStrictEqual(a, "1"));
}
// case: util_equal_moves_nothing
// expect: true 2
import { isDeepStrictEqual } from "node:util";
function main() {
  const xs = [1, 2];
  const same = isDeepStrictEqual(xs, [1, 2]);
  console.log(same, xs.length);
}
// case: util_parse_args_not_literal
// error: 'parseArgs' takes its config as an object literal written in the call, so its result's type is known while compiling
import { parseArgs } from "node:util";
function main(): void throws ParseArgsError {
  const config = { args: ["a"] };
  parseArgs(config);
}
// case: util_parse_args_options_variable
// error: 'parseArgs' takes 'options' as an object literal written in the call
import { parseArgs } from "node:util";
function main(): void throws ParseArgsError {
  const options = { a: { type: "boolean" } };
  parseArgs({ options });
}
// case: util_parse_args_not_strict
// error: 'strict: false' in parseArgs isn't supported yet; its values would have no type
import { parseArgs } from "node:util";
function main(): void throws ParseArgsError {
  parseArgs({ strict: false });
}
// case: util_parse_args_tokens
// error: 'tokens: true' in parseArgs isn't supported yet
import { parseArgs } from "node:util";
function main(): void throws ParseArgsError {
  parseArgs({ tokens: true });
}
// case: util_parse_args_unknown_setting
// error: 'option' isn't a parseArgs setting; they are args, options, strict, allowPositionals, allowNegative, tokens
import { parseArgs } from "node:util";
function main(): void throws ParseArgsError {
  parseArgs({ option: {} });
}
// case: util_parse_args_bad_type
// error: the option 'n' needs 'type: "string"' or 'type: "boolean"'
import { parseArgs } from "node:util";
function main(): void throws ParseArgsError {
  parseArgs({ options: { n: { type: "number" } } });
}
// case: util_parse_args_long_short
// error: the option 'v' takes 'short' as one character written in the call, like short: "v"
import { parseArgs } from "node:util";
function main(): void throws ParseArgsError {
  parseArgs({ options: { v: { type: "boolean", short: "vv" } } });
}
// case: util_parse_args_bad_default
// error: the option 'n' gives a string, so its default is a string too
import { parseArgs } from "node:util";
function main(): void throws ParseArgsError {
  parseArgs({ options: { n: { type: "string", default: true } } });
}
// case: util_parse_args_not_positional
// error: allowPositionals
import { parseArgs } from "node:util";
function main(): void throws ParseArgsError {
  const on = true;
  parseArgs({ allowPositionals: on });
}
// case: util_parse_args_uncaught
// error: ParseArgsError
import { parseArgs } from "node:util";
function main() {
  parseArgs({ args: [] });
}
// case: util_parse_args_generic_and_async
// expect: 3 a
// expect: 1 b
// expect: true
import { parseArgs } from "node:util";
function count<T>(x: T, args: string[]): i64 throws ParseArgsError {
  const { values, positionals } = parseArgs({ args, options: { k: { type: "string" } }, allowPositionals: true });
  console.log(positionals.length, values.k ?? "-");
  return 0;
}
async function later(): Promise<boolean> throws ParseArgsError {
  await yieldNow();
  const { values } = parseArgs({ args: ["--q"], options: { q: { type: "boolean" } } });
  return values.q ?? false;
}
async function main(): Promise<void> throws ParseArgsError {
  count(1, ["x", "y", "z", "--k", "a"]);
  count("s", ["x", "--k=b"]);
  const q = await later();
  console.log(q);
}
// case: util_parse_args_bad_default_list
// error: the option 'n' gives a string array, so its default is a string[] too
import { parseArgs } from "node:util";
function main(): void throws ParseArgsError {
  parseArgs({ options: { n: { type: "string", multiple: true, default: "a" } } });
}
// case: util_parse_args_defaults
// expect: mine 0 [] true
import { parseArgs } from "node:util";
function main(): void throws ParseArgsError {
  const p = "mine";
  const { values } = parseArgs({ args: [], options: { a: { type: "string", default: p }, t: { type: "string", multiple: true, default: [] }, f: { type: "boolean", multiple: true, default: [] }, q: { type: "boolean", default: true } } });
  console.log(values.a, values.t.length, values.f, values.q);
}
// case: util_parse_args_default_undefined
// error: the option 'a' gives a string, so its default is a string too
import { parseArgs } from "node:util";
function main(): void throws ParseArgsError {
  parseArgs({ options: { a: { type: "string", default: undefined } } });
}
// case: util_parse_args_twice
// error: the option 'a' is given twice
import { parseArgs } from "node:util";
function main(): void throws ParseArgsError {
  parseArgs({ options: { a: { type: "string" }, a: { type: "boolean" } } });
}
// case: util_parse_args_internal
// error: 'std:util' has no export named 'ParsedArgs'
import { ParsedArgs } from "node:util";
function main() {}
// case: util_format_f32
// expect: v 0.1
// expect: 0.1|0.1|0.1|0.1
// expect: 0.1
import { format } from "node:util";
function main() {
  const f: f32 = 0.1;
  const s: string = "v";
  console.log(s, f);
  console.log(format("%s|%d|%f|%o", f, f, f, f));
  const fs: f32[] = [0.1, 2.5];
  console.log(format("%f", fs));
}
// case: util_format_json_at_run_time
// expect: 1 {"a":"b"} "s" 3 [1.5]
import { format } from "node:util";
function main() {
  const fmt: string = "%s %j %j %d %j";
  console.log(format(fmt, 1, { a: "b" }, "s", 3, [1.5]));
}
// case: util_format_json_at_run_time_refused
// panic: '%j' was given a value JSON can't write
import { format } from "node:util";
class Q {
  x: i64 = 1;
}
function main() {
  const fmt: string = "%j";
  console.log(format(fmt, new Q()));
}
// case: util_equal_floats
// expect: true true false false
// Floats compare as Object.is does: NaN equal to NaN, and -0 apart from 0.
import { isDeepStrictEqual } from "node:util";
function main() {
  const a = [0.5];
  const nan = 0.0 / 0.0;
  console.log(isDeepStrictEqual(a, [0.5]), isDeepStrictEqual({ x: [nan] }, { x: [nan] }), isDeepStrictEqual([-0.0], [0.0]), [nan] === [nan]);
}
// case: util_equal_floats_generic
// expect: true
// expect: false
import { isDeepStrictEqual } from "node:util";
function same<T>(a: T, b: T): boolean {
  return isDeepStrictEqual(a, b);
}
function main() {
  console.log(same(1, 1));
  console.log(same([-0.0], [0.0]));
}
// case: util_strip_vt_control_characters
// expect: "value"
// expect: "red!"
// expect: "link"
// expect: "ab"
// expect: "x"
// expect: "up"
// expect: "clear"
// expect: "plain"
// expect: " reset"
// expect: "éü"
import { stripVTControlCharacters } from "node:util";
function main() {
  const cases = ["\u001B[4mvalue\u001B[0m", "\u001B[31;1mred\u001B[39m!", "\u001B]8;;https://a.b\u0007link\u001B]8;;\u0007", "a\u001B]0;title\u001B\\b", "\u009B32mx", "\u001BMup", "\u001B[2Jclear\u001B[H", "plain", "\u001Bc reset", "é\u001B[1mü"];
  for (const c of cases) console.log(JSON.stringify(stripVTControlCharacters(c)));
}
// case: util_style_text_piped
// expect: "a" "b" "c"
import { styleText } from "node:util";
function main() {
  console.log(JSON.stringify(styleText("red", "a")), JSON.stringify(styleText(["bold", "underline"], "b", { stream: process.stderr })), JSON.stringify(styleText("green", "c", { validateStream: true })));
}
// case: util_style_text_forced
// env: FORCE_COLOR=1
// expect: "\u001b[31ma\u001b[39m"
// expect: "\u001b[1m\u001b[4m\u001b[44mb\u001b[49m\u001b[24m\u001b[22m"
// expect: "\u001b[90m\u001b[2mc\u001b[22m\u001b[39m"
// expect: "d"
// expect: "\u001b[1me\u001b[22m"
// expect: "\u001b[2mx\u001b[1my\u001b[22m\u001b[2mz\u001b[22m"
// expect: "\u001b[31m\u001b[4m1\u001b[34m2\u001b[31m\u001b[4m3\u001b[24m\u001b[24m\u001b[39m"
// expect: "\u001b[0mr\u001b[0m\u001b[0ms\u001b[0m"
import { styleText } from "node:util";
function show(s: string) {
  console.log(JSON.stringify(s));
}
function main() {
  show(styleText("red", "a"));
  show(styleText(["bold", "underline", "bgBlue"], "b"));
  show(styleText(["grey", "faint", "none"], "c"));
  show(styleText("none", "d"));
  show(styleText("bold", "e", { stream: process.stderr }));
  show(styleText("dim", "x" + styleText("bold", "y") + "z"));
  show(styleText(["red", "underline"], "1" + styleText("blue", "2") + styleText("underline", "3")));
  show(styleText("reset", "r\u001b[0m\u001b[0ms"));
}
// case: util_style_text_force_off
// env: FORCE_COLOR=0
// expect: "a" "\u001b[31mb\u001b[39m" "c"
import { styleText } from "node:util";
function main() {
  console.log(JSON.stringify(styleText("red", "a")), JSON.stringify(styleText("red", "b", { validateStream: false })), JSON.stringify(styleText("red", "c", { stream: process.stderr })));
}
// case: util_style_text_force_over_no_color
// env: NO_COLOR=1
// env: FORCE_COLOR=3
// expect: "\u001b[31ma\u001b[39m"
import util from "node:util";
function main() {
  console.log(JSON.stringify(util.styleText("red", "a")));
}
// case: util_style_text_unknown_style
// error: argument of type '"purple"' is not assignable to parameter of type
import { styleText } from "node:util";
function main() {
  console.log(styleText("purple", "x"));
}
// case: format_json_of_a_type_argument_json_cannot_write
import { format } from "std:util";
class C {
  n: i64 = 1;
}
function shown<T>(spec: string, x: T): string {
  return format(spec, x);
}
function main(): void {
  console.log(shown<i64>("%j", 4));
  console.log(shown<C>("%j", new C()));
}
// expect: 4
// panic: '%j' was given a value JSON can't write; give it '@derive(Json)'
