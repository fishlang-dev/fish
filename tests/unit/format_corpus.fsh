// Every test program and every compiler source formats to text that keeps its comments, parses
// again to the same tree and formats again to the same text. A file of `// case:` programs is
// checked one case at a time, as the golden runner builds them. A test's name is a literal, so the
// programs are a few tests by the first letter of their file, to stay inside a test's time, each
// reporting every failing program, and the sources are listed by name, both held to the files
// there are by the last test.
import { readdirSync } from "std:fs";
import { join } from "std:path";
import type { Comment } from "../../src/lexer.fsh";
import { parse, parseWithComments } from "../../src/parser.fsh";
import { format, programShape } from "../../src/printer.fsh";
import { read, root } from "./support.fsh";

// Programs the parser refuses on purpose, each an error test.
const REFUSED: [string, string][] = [
  ["tests/programs/octal_escape.fsh", "octal escapes are refused"],
  [
    "tests/programs/probe.fsh > probe_on_function",
    "'@probe' on a function with a body",
  ],
  [
    "tests/programs/several_errors.fsh > errors_syntax_each_reported",
    "syntax errors reported together",
  ],
  [
    "tests/programs/several_errors.fsh > errors_syntax_unclosed_bracket_once",
    "an unclosed bracket",
  ],
  [
    "tests/programs/match.fsh > match_template_hole",
    "a template pattern's hole that isn't a name",
  ],
  [
    "tests/programs/match.fsh > match_undefined_shorthand",
    "a field called 'undefined' bound under its own name",
  ],
  [
    "tests/programs/regex.fsh > regex_unterminated",
    "an unterminated regular expression",
  ],
  [
    "tests/programs/regex.fsh > regex_backslash_line_end",
    "an unterminated regular expression",
  ],
  [
    "tests/programs/numeric_literals.fsh > numeric_exponent_operator",
    "an exponent with no digit",
  ],
  [
    "tests/programs/numeric_literals.fsh > numeric_exponent_letter",
    "an exponent with no digit",
  ],
  [
    "tests/programs/numeric_literals.fsh > numeric_exponent_bare",
    "an exponent with no digit",
  ],
  [
    "tests/programs/numeric_literals.fsh > numeric_exponent_sign",
    "an exponent with no digit",
  ],
  [
    "tests/programs/numeric_literals.fsh > numeric_hex_empty",
    "a base prefix with no digit",
  ],
  [
    "tests/programs/numeric_literals.fsh > numeric_binary_empty",
    "a base prefix with no digit",
  ],
  [
    "tests/programs/numeric_literals.fsh > numeric_octal_empty",
    "a base prefix with no digit",
  ],
  [
    "tests/programs/numeric_literals.fsh > numeric_binary_bad_digit",
    "a base prefix with no digit",
  ],
  [
    "tests/programs/numeric_literals.fsh > numeric_separator_after_prefix",
    "a misplaced numeric separator",
  ],
  [
    "tests/programs/numeric_literals.fsh > numeric_separator_trailing",
    "a misplaced numeric separator",
  ],
  [
    "tests/programs/numeric_literals.fsh > numeric_separator_doubled",
    "a misplaced numeric separator",
  ],
  [
    "tests/programs/numeric_literals.fsh > numeric_literals_separator_after_zero",
    "a number starting with an extra zero",
  ],
  [
    "tests/programs/numeric_literals.fsh > numeric_literals_leading_zero",
    "a number starting with an extra zero",
  ],
  [
    "tests/programs/type.fsh > type_newline_extends",
    "'extends' on a new line after a type",
  ],
  ["tests/programs/throw.fsh > throw_newline", "a line break after 'throw'"],
  [
    "tests/programs/modules_parse_error_elsewhere/b.fsh",
    "a parse error in an imported file",
  ],
  [
    "tests/programs/jsdoc_throws.fsh > jsdoc_throws_conflict",
    "a JSDoc @throws disagreeing with the written clause",
  ],
  [
    "tests/programs/jsdoc_throws.fsh > jsdoc_throws_still_conflicts",
    "a JSDoc @throws disagreeing with the written clause",
  ],
  ["tests/programs/error_codes.fsh > code_syntax", "a syntax error's code"],
  [
    "tests/programs/string_raw.fsh > string_raw_invalid_escape",
    "an invalid escape outside String.raw",
  ],
  [
    "tests/programs/string_raw.fsh > string_raw_invalid_escape_tag",
    "an invalid escape outside String.raw",
  ],
  [
    "tests/programs/string_raw.fsh > string_raw_invalid_escape_unterminated",
    "an invalid escape outside String.raw",
  ],
  [
    "tests/programs/string_raw.fsh > string_raw_invalid_escape_pattern",
    "an invalid escape outside String.raw",
  ],
  [
    "tests/programs/string_raw.fsh > string_raw_invalid_escape_import",
    "an invalid escape outside String.raw",
  ],
  [
    "tests/programs/jsx.fsh > jsx_closing_tag",
    "a closing tag for another element",
  ],
  [
    "tests/programs/jsx.fsh > jsx_void_with_content",
    "an element with no content written open",
  ],
  ["tests/programs/jsx.fsh > jsx_never_closed", "an element never closed"],
  [
    "tests/programs/jsx.fsh > jsx_attribute_string_unterminated",
    "an attribute string never closed",
  ],
  [
    "tests/programs/nesting.fsh > nesting_too_deep",
    "nesting past what the compiler's stack takes",
  ],
  [
    "tests/programs/nesting.fsh > nesting_conditional_chain_too_long",
    "nesting past what the compiler's stack takes",
  ],
  [
    "tests/programs/nesting.fsh > nesting_else_if_chain_too_long",
    "nesting past what the compiler's stack takes",
  ],
  [
    "tests/programs/messages.fsh > messages_unexpected_character",
    "a lexer message from the catalog",
  ],
  [
    "tests/programs/messages.fsh > messages_binary_digit",
    "a lexer message from the catalog",
  ],
  [
    "tests/programs/messages.fsh > messages_unterminated_comment",
    "a lexer message from the catalog",
  ],
  [
    "tests/programs/messages.fsh > messages_parser_found_token",
    "a parser message from the catalog",
  ],
  [
    "tests/programs/messages.fsh > messages_parser_found_string",
    "a parser message from the catalog",
  ],
  [
    "tests/programs/messages.fsh > messages_parser_found_end",
    "a parser message from the catalog",
  ],
  [
    "tests/programs/messages.fsh > messages_parser_pipe_topic",
    "a parser message from the catalog",
  ],
  [
    "tests/programs/static_interfaces.fsh > static_interface_property",
    "an interface's static member that isn't a method",
  ],
  [
    "tests/programs/nopanic.fsh > nopanic_not_function",
    "'@noPanic' on something other than a function",
  ],
  [
    "tests/programs/nopanic.fsh > nopanic_declared",
    "a function without a body has nothing to prove",
  ],
  [
    "tests/programs/hints.fsh > hints_declared",
    "a function without a body has nothing to inline",
  ],
  [
    "tests/programs/hints.fsh > hints_bad_inline",
    'an \'@inline\' argument that isn\'t "always" or "never"',
  ],
  [
    "tests/programs/hints.fsh > hints_twice",
    "a second '@inline' or '@cold' on one function",
  ],
  [
    "tests/programs/hints.fsh > hints_not_a_function",
    "'@inline' or '@cold' on something without a body",
  ],
];

// The compiler's sources, each with a test of its own below.
const SOURCES: string[] = [
  "src/actors.fsh",
  "src/addon.fsh",
  "src/advisories.fsh",
  "src/allocs.fsh",
  "src/analysis.fsh",
  "src/apiclient.fsh",
  "src/apidocs.fsh",
  "src/apistubs.fsh",
  "src/arenas.fsh",
  "src/arithmetic.fsh",
  "src/arm64.fsh",
  "src/arrays.fsh",
  "src/ast.fsh",
  "src/astgen.fsh",
  "src/awaits.fsh",
  "src/benches.fsh",
  "src/binary.fsh",
  "src/bindc.fsh",
  "src/bindrust.fsh",
  "src/bloat.fsh",
  "src/bodies.fsh",
  "src/bounds.fsh",
  "src/breaking.fsh",
  "src/buildscript.fsh",
  "src/builtins.fsh",
  "src/bundle.fsh",
  "src/callbacks.fsh",
  "src/calls.fsh",
  "src/cancels.fsh",
  "src/capabilities.fsh",
  "src/casemap.fsh",
  "src/cells.fsh",
  "src/check.fsh",
  "src/checkcache.fsh",
  "src/classes.fsh",
  "src/client.fsh",
  "src/cliscripts.fsh",
  "src/codegen.fsh",
  "src/codemod.fsh",
  "src/codes.fsh",
  "src/coercion.fsh",
  "src/commands.fsh",
  "src/comments.fsh",
  "src/compare.fsh",
  "src/compat.fsh",
  "src/compilation.fsh",
  "src/completion.fsh",
  "src/component.fsh",
  "src/comptime.fsh",
  "src/comptrace.fsh",
  "src/constants.fsh",
  "src/context.fsh",
  "src/control.fsh",
  "src/coverage.fsh",
  "src/crossings.fsh",
  "src/css.fsh",
  "src/csv.fsh",
  "src/daemon.fsh",
  "src/dbcheck.fsh",
  "src/dbdiff.fsh",
  "src/dbpull.fsh",
  "src/deadcode.fsh",
  "src/deadstores.fsh",
  "src/debuginfo.fsh",
  "src/declarations.fsh",
  "src/defaults.fsh",
  "src/demangle.fsh",
  "src/depapi.fsh",
  "src/dependencies.fsh",
  "src/deps.fsh",
  "src/destructuring.fsh",
  "src/dev.fsh",
  "src/diag.fsh",
  "src/dist.fsh",
  "src/doc.fsh",
  "src/docs.fsh",
  "src/doctor.fsh",
  "src/dts.fsh",
  "src/dumps.fsh",
  "src/durable.fsh",
  "src/dynamic.fsh",
  "src/dynimports.fsh",
  "src/edits.fsh",
  "src/elide.fsh",
  "src/embeds.fsh",
  "src/emit.fsh",
  "src/emoji.fsh",
  "src/enums.fsh",
  "src/erase.fsh",
  "src/eval.fsh",
  "src/evaluation.fsh",
  "src/expand.fsh",
  "src/expecting.fsh",
  "src/explain.fsh",
  "src/explore.fsh",
  "src/expressions.fsh",
  "src/extract.fsh",
  "src/fix.fsh",
  "src/flow.fsh",
  "src/fmt.fsh",
  "src/frontend.fsh",
  "src/futures.fsh",
  "src/fuzz.fsh",
  "src/generics.fsh",
  "src/git.fsh",
  "src/glue.fsh",
  "src/handedon.fsh",
  "src/heap.fsh",
  "src/heldcopies.fsh",
  "src/hir.fsh",
  "src/i18n.fsh",
  "src/idmap.fsh",
  "src/ids.fsh",
  "src/incremental.fsh",
  "src/interfaces.fsh",
  "src/interop.fsh",
  "src/invocation.fsh",
  "src/irread.fsh",
  "src/js.fsh",
  "src/js_native.fsh",
  "src/jsgen.fsh",
  "src/jsimports.fsh",
  "src/jsruntime.fsh",
  "src/jsvalues.fsh",
  "src/jsx.fsh",
  "src/jupyter.fsh",
  "src/keys.fsh",
  "src/layout.fsh",
  "src/learn.fsh",
  "src/lexer.fsh",
  "src/libfiles.fsh",
  "src/library.fsh",
  "src/lifts.fsh",
  "src/lineedit.fsh",
  "src/links.fsh",
  "src/lintrules.fsh",
  "src/load.fsh",
  "src/loadenv.fsh",
  "src/locals.fsh",
  "src/lostcopies.fsh",
  "src/lsp.fsh",
  "src/macho.fsh",
  "src/macros.fsh",
  "src/main.fsh",
  "src/manifest.fsh",
  "src/match.fsh",
  "src/matchers.fsh",
  "src/mathlib.fsh",
  "src/mcp.fsh",
  "src/mcu.fsh",
  "src/memo.fsh",
  "src/mentions.fsh",
  "src/messages.fsh",
  "src/migrate.fsh",
  "src/mobile.fsh",
  "src/mock.fsh",
  "src/modules.fsh",
  "src/moves.fsh",
  "src/mutate.fsh",
  "src/namespaces.fsh",
  "src/narrow.fsh",
  "src/native.fsh",
  "src/navigate.fsh",
  "src/needless.fsh",
  "src/noderesolve.fsh",
  "src/nodes.fsh",
  "src/nodestd.fsh",
  "src/nopanic.fsh",
  "src/numbers.fsh",
  "src/objectcache.fsh",
  "src/openapi.fsh",
  "src/operations.fsh",
  "src/operators.fsh",
  "src/overloads.fsh",
  "src/ownerdiff.fsh",
  "src/ownership.fsh",
  "src/packing.fsh",
  "src/parseargs.fsh",
  "src/parser.fsh",
  "src/patterns.fsh",
  "src/placed.fsh",
  "src/perfect.fsh",
  "src/places.fsh",
  "src/playground.fsh",
  "src/port.fsh",
  "src/portable.fsh",
  "src/portc.fsh",
  "src/printer.fsh",
  "src/probes.fsh",
  "src/program.fsh",
  "src/publish.fsh",
  "src/python.fsh",
  "src/queries.fsh",
  "src/quote.fsh",
  "src/ranges.fsh",
  "src/rank.fsh",
  "src/reads.fsh",
  "src/rebuild.fsh",
  "src/receivers.fsh",
  "src/redos.fsh",
  "src/reduce.fsh",
  "src/refcounted.fsh",
  "src/regex.fsh",
  "src/registry.fsh",
  "src/registry_index.fsh",
  "src/rendering.fsh",
  "src/rename.fsh",
  "src/repl.fsh",
  "src/resolve.fsh",
  "src/roles.fsh",
  "src/routeclient.fsh",
  "src/routes.fsh",
  "src/rules.fsh",
  "src/runtime.fsh",
  "src/rust.fsh",
  "src/rustshim.fsh",
  "src/sandbox.fsh",
  "src/sbom.fsh",
  "src/scoping.fsh",
  "src/scripts.fsh",
  "src/semver.fsh",
  "src/serverless.fsh",
  "src/site.fsh",
  "src/sizes.fsh",
  "src/sketch.fsh",
  "src/snapshots.fsh",
  "src/split.fsh",
  "src/sql.fsh",
  "src/startup.fsh",
  "src/stalecopies.fsh",
  "src/statements.fsh",
  "src/states.fsh",
  "src/std.fsh",
  "src/stdcalls.fsh",
  "src/stuck.fsh",
  "src/suggest.fsh",
  "src/suites.fsh",
  "src/suppress.fsh",
  "src/survey.fsh",
  "src/tails.fsh",
  "src/taint.fsh",
  "src/tar.fsh",
  "src/target.fsh",
  "src/templates.fsh",
  "src/testcache.fsh",
  "src/testreport.fsh",
  "src/tests.fsh",
  "src/thisparams.fsh",
  "src/throwfix.fsh",
  "src/toml.fsh",
  "src/tomlread.fsh",
  "src/topology.fsh",
  "src/tracetest.fsh",
  "src/transfers.fsh",
  "src/trial.fsh",
  "src/tsconfig.fsh",
  "src/typefns.fsh",
  "src/typelayout.fsh",
  "src/types.fsh",
  "src/typing.fsh",
  "src/typings.fsh",
  "src/unicode.fsh",
  "src/unions.fsh",
  "src/uniprops.fsh",
  "src/unquote.fsh",
  "src/unsafeaudit.fsh",
  "src/unsupported.fsh",
  "src/unused.fsh",
  "src/upgrade.fsh",
  "src/values.fsh",
  "src/walk.fsh",
  "src/warnings.fsh",
  "src/wasi.fsh",
  "src/watch.fsh",
  "src/workers.fsh",
  "src/workspace.fsh",
  "src/yaml.fsh",
  "src/zod.fsh",
];

// Each `.fsh` file under `dir`, relative to the repository's root as `rel`.
function fshFiles(dir: string, rel: string, out: Mut<string[]>): void {
  try {
    const entries = readdirSync(dir, { withFileTypes: true });
    for (const e of entries) {
      if (e.isDirectory()) fshFiles(join(dir, e.name), `${rel}/${e.name}`, out);
      else if (e.name.endsWith(".fsh")) out.push(`${rel}/${e.name}`);
    }
  } catch (e) {
    assert(false, `can't list ${dir}: ${e.message}`);
  }
}

function srcFiles(): string[] {
  try {
    let out: string[] = [];
    const names = readdirSync(join(root(), "src"));
    for (const f of names) if (f.endsWith(".fsh")) out.push(`src/${f}`);
    out.sort();
    return out;
  } catch (e) {
    assert(false, `can't list src: ${e.message}`);
    return [];
  }
}

// Each program: a file, or each case in it, named `<file> > <case>`; the names, then the sources.
type Units = { names: string[]; sources: string[] };

function isMarker(line: string): boolean {
  return line.startsWith("// case: ") && !line.includes("\r");
}

function programs(file: string, units: Mut<Units>): void {
  const src = read(join(root(), file));
  if (!(
    src.startsWith("// case: ") ||
    src.includes("\n// case: ") ||
    src.includes("\r// case: ")
  )) {
    units.names.push(file);
    units.sources.push(src);
    return;
  }
  let lines: string[] = [];
  let open = false;
  const all = src.split("\n");
  for (const line of all) {
    if (isMarker(line)) {
      if (open) units.sources.push(lines.join("\n"));
      units.names.push(`${file} > ${line.slice(9).trim()}`);
      lines = [];
      open = true;
    } else if (open) lines.push(line);
  }
  if (open) units.sources.push(lines.join("\n"));
}

// What the native formatter takes too long on to check inside a test's time: most of it goes to
// finding string positions by offset in a long source.
const SLOW: [string, string][] = [
  ["src/codegen.fsh", "takes about 8 of the 10 seconds a test has"],
];

function slow(name: string): boolean {
  for (const s of SLOW) if (s[0] === name) return true;
  return false;
}

// The programs' groups by the first letter of the file under tests/programs, one test each.
const GROUPS: string[] = [
  "ab",
  "cd",
  "efg",
  "hijkl",
  "mno",
  "pqr",
  "st",
  "uvwxyz",
];

// lock.fsh is a group of its own, holding the corpus's most deeply nested callbacks.
const LOCK = "tests/programs/lock.fsh";

function groupOf(file: string): usize | undefined {
  if (file === LOCK) return GROUPS.length;
  const first = file.slice(15, 16);
  for (let i: usize = 0; i < GROUPS.length; i++)
    if (GROUPS[i]!.includes(first)) return i;
  return undefined;
}

// The programs of every file, or of the files in one group.
function units(group: usize | undefined = undefined): Units {
  let files: string[] = [];
  fshFiles(join(root(), "tests", "programs"), "tests/programs", files);
  files.sort();
  let out: Units = { names: [], sources: [] };
  for (const f of files)
    if (group === undefined || groupOf(f) === group) programs(f, out);
  return out;
}

function tree(src: string): string {
  try {
    return programShape(parse(src, { last: 0 }));
  } catch (e) {
    return `<parse threw: ${e.message}>`;
  }
}

// A comment as the formatter may rewrite it: trailing space trimmed, and a JSDoc-shaped block
// comment's lines read without their indentation.
function commentText(c: Ref<Comment>): string {
  const text = c.text.replace(/[ \t]+$/gm, "").replace(/\r\n?/g, "\n");
  if (c.kind !== "block" || !text.includes("\n")) return text;
  const inner = `*${text.slice(2, -2)}*`;
  let lines: string[] = [];
  for (const l of inner.split("\n")) lines.push(l.trimStart());
  if (!lines.every((l) => l.startsWith("*"))) return text;
  let trimmed: string[] = [];
  for (const l of lines) trimmed.push(l.trimEnd());
  return trimmed.join("\n");
}

function comments(src: string): string {
  try {
    let out: string[] = [];
    const parsed = parseWithComments(src, { last: 0 });
    for (const c of parsed.comments) out.push(commentText(c));
    return out.join("\n---\n");
  } catch (e) {
    return `<parse threw: ${e.message}>`;
  }
}

function formatted(src: string): string {
  try {
    return format(src);
  } catch (e) {
    return `<format threw: ${e.message}>`;
  }
}

function reasonOf(name: string): string | undefined {
  for (const r of REFUSED) if (r[0] === name) return r[1];
  return undefined;
}

// What goes wrong with one program, added to `failed`.
function checkProgram(name: string, src: string, failed: Mut<string[]>): void {
  if (slow(name)) return;
  const reason = reasonOf(name);
  if (reason !== undefined) {
    let parses = true;
    try {
      parse(src, { last: 0 });
    } catch (_e) {
      parses = false;
    }
    if (parses)
      failed.push(`${name} is listed as refused (${reason}) but parses`);
    return;
  }
  const out = formatted(src);
  const before = comments(src);
  const after = comments(out);
  if (after !== before)
    failed.push(
      `${name} doesn't keep its comments:\n--- expected\n${before}\n--- got\n${after}`,
    );
  const want = tree(src);
  const got = tree(out);
  if (got !== want)
    failed.push(
      `${name} parses back to another tree:\n--- expected\n${want}\n--- got\n${got}`,
    );
  const again = formatted(out);
  if (again !== out)
    failed.push(
      `${name} formats differently again:\n--- expected\n${out}\n--- got\n${again}`,
    );
}

function checkGroup(group: usize): void {
  const all = units(group);
  let failed: string[] = [];
  for (let i: usize = 0; i < all.names.length; i++)
    checkProgram(all.names[i]!, all.sources[i]!, failed);
  assert(failed.length === 0, failed.join("\n\n"));
}

test("test programs from a to b format keeping their comments, parse back to the same tree and format the same again", () =>
  checkGroup(0));
test("test programs from c to d format keeping their comments, parse back to the same tree and format the same again", () =>
  checkGroup(1));
test("test programs from e to g format keeping their comments, parse back to the same tree and format the same again", () =>
  checkGroup(2));
test("test programs from h to l format keeping their comments, parse back to the same tree and format the same again", () =>
  checkGroup(3));
test("test programs from m to o format keeping their comments, parse back to the same tree and format the same again", () =>
  checkGroup(4));
test("test programs from p to r format keeping their comments, parse back to the same tree and format the same again", () =>
  checkGroup(5));
test("test programs from s to t format keeping their comments, parse back to the same tree and format the same again", () =>
  checkGroup(6));
test("test programs from u to z format keeping their comments, parse back to the same tree and format the same again", () =>
  checkGroup(7));
test("tests/programs/lock.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  checkGroup(8));

// One compiler source, checked as each test program is.
function roundTrips(file: string): void {
  let failed: string[] = [];
  checkProgram(file, read(join(root(), file)), failed);
  assert(failed.length === 0, failed.join("\n\n"));
}

test("src/actors.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/actors.fsh"));
test("src/addon.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/addon.fsh"));
test("src/allocs.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/allocs.fsh"));
test("src/analysis.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/analysis.fsh"));
test("src/apiclient.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/apiclient.fsh"));
test("src/apidocs.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/apidocs.fsh"));
test("src/apistubs.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/apistubs.fsh"));
test("src/arenas.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/arenas.fsh"));
test("src/arithmetic.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/arithmetic.fsh"));
test("src/arm64.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/arm64.fsh"));
test("src/arrays.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/arrays.fsh"));
test("src/ast.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/ast.fsh"));
test("src/astgen.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/astgen.fsh"));
test("src/awaits.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/awaits.fsh"));
test("src/benches.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/benches.fsh"));
test("src/binary.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/binary.fsh"));
test("src/bindc.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/bindc.fsh"));
test("src/bloat.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/bloat.fsh"));
test("src/bodies.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/bodies.fsh"));
test("src/bounds.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/bounds.fsh"));
test("src/breaking.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/breaking.fsh"));
test("src/buildscript.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/buildscript.fsh"));
test("src/builtins.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/builtins.fsh"));
test("src/bundle.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/bundle.fsh"));
test("src/callbacks.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/callbacks.fsh"));
test("src/calls.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/calls.fsh"));
test("src/cancels.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/cancels.fsh"));
test("src/capabilities.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/capabilities.fsh"));
test("src/casemap.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/casemap.fsh"));
test("src/cells.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/cells.fsh"));
test("src/check.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/check.fsh"));
test("src/checkcache.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/checkcache.fsh"));
test("src/classes.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/classes.fsh"));
test("src/client.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/client.fsh"));
test("src/cliscripts.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/cliscripts.fsh"));
test("src/codegen.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/codegen.fsh"));
test("src/codemod.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/codemod.fsh"));
test("src/codes.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/codes.fsh"));
test("src/coercion.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/coercion.fsh"));
test("src/commands.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/commands.fsh"));
test("src/comments.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/comments.fsh"));
test("src/compare.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/compare.fsh"));
test("src/compat.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/compat.fsh"));
test("src/compilation.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/compilation.fsh"));
test("src/component.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/component.fsh"));
test("src/comptime.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/comptime.fsh"));
test("src/comptrace.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/comptrace.fsh"));
test("src/constants.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/constants.fsh"));
test("src/context.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/context.fsh"));
test("src/control.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/control.fsh"));
test("src/coverage.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/coverage.fsh"));
test("src/crossings.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/crossings.fsh"));
test("src/css.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/css.fsh"));
test("src/csv.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/csv.fsh"));
test("src/daemon.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/daemon.fsh"));
test("src/dbcheck.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/dbcheck.fsh"));
test("src/dbdiff.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/dbdiff.fsh"));
test("src/dbpull.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/dbpull.fsh"));
test("src/deadcode.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/deadcode.fsh"));
test("src/deadstores.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/deadstores.fsh"));
test("src/debuginfo.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/debuginfo.fsh"));
test("src/declarations.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/declarations.fsh"));
test("src/defaults.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/defaults.fsh"));
test("src/demangle.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/demangle.fsh"));
test("src/depapi.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/depapi.fsh"));
test("src/dependencies.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/dependencies.fsh"));
test("src/deps.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/deps.fsh"));
test("src/destructuring.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/destructuring.fsh"));
test("src/dev.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/dev.fsh"));
test("src/diag.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/diag.fsh"));
test("src/dist.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/dist.fsh"));
test("src/doc.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/doc.fsh"));
test("src/docs.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/docs.fsh"));
test("src/doctor.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/doctor.fsh"));
test("src/dts.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/dts.fsh"));
test("src/dumps.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/dumps.fsh"));
test("src/durable.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/durable.fsh"));
test("src/dynamic.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/dynamic.fsh"));
test("src/dynimports.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/dynimports.fsh"));
test("src/edits.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/edits.fsh"));
test("src/elide.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/elide.fsh"));
test("src/emit.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/emit.fsh"));
test("src/emoji.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/emoji.fsh"));
test("src/enums.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/enums.fsh"));
test("src/evaluation.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/evaluation.fsh"));
test("src/expand.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/expand.fsh"));
test("src/expecting.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/expecting.fsh"));
test("src/explain.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/explain.fsh"));
test("src/explore.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/explore.fsh"));
test("src/expressions.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/expressions.fsh"));
test("src/extract.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/extract.fsh"));
test("src/fix.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/fix.fsh"));
test("src/flow.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/flow.fsh"));
test("src/fmt.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/fmt.fsh"));
test("src/futures.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/futures.fsh"));
test("src/fuzz.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/fuzz.fsh"));
test("src/generics.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/generics.fsh"));
test("src/git.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/git.fsh"));
test("src/glue.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/glue.fsh"));
test("src/handedon.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/handedon.fsh"));
test("src/heap.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/heap.fsh"));
test("src/heldcopies.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/heldcopies.fsh"));
test("src/hir.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/hir.fsh"));
test("src/i18n.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/i18n.fsh"));
test("src/idmap.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/idmap.fsh"));
test("src/ids.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/ids.fsh"));
test("src/incremental.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/incremental.fsh"));
test("src/interfaces.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/interfaces.fsh"));
test("src/interop.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/interop.fsh"));
test("src/invocation.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/invocation.fsh"));
test("src/irread.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/irread.fsh"));
test("src/js.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/js.fsh"));
test("src/js_native.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/js_native.fsh"));
test("src/jsgen.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/jsgen.fsh"));
test("src/jsruntime.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/jsruntime.fsh"));
test("src/jsvalues.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/jsvalues.fsh"));
test("src/jsx.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/jsx.fsh"));
test("src/jupyter.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/jupyter.fsh"));
test("src/keys.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/keys.fsh"));
test("src/layout.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/layout.fsh"));
test("src/learn.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/learn.fsh"));
test("src/lexer.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/lexer.fsh"));
test("src/libfiles.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/libfiles.fsh"));
test("src/library.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/library.fsh"));
test("src/lineedit.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/lineedit.fsh"));
test("src/lintrules.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/lintrules.fsh"));
test("src/load.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/load.fsh"));
test("src/loadenv.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/loadenv.fsh"));
test("src/locals.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/locals.fsh"));
test("src/lostcopies.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/lostcopies.fsh"));
test("src/lsp.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/lsp.fsh"));
test("src/macho.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/macho.fsh"));
test("src/macros.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/macros.fsh"));
test("src/main.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/main.fsh"));
test("src/manifest.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/manifest.fsh"));
test("src/match.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/match.fsh"));
test("src/matchers.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/matchers.fsh"));
test("src/mathlib.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/mathlib.fsh"));
test("src/mcp.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/mcp.fsh"));
test("src/mcu.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/mcu.fsh"));
test("src/mentions.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/mentions.fsh"));
test("src/messages.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/messages.fsh"));
test("src/migrate.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/migrate.fsh"));
test("src/mobile.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/mobile.fsh"));
test("src/mock.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/mock.fsh"));
test("src/modules.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/modules.fsh"));
test("src/moves.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/moves.fsh"));
test("src/mutate.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/mutate.fsh"));
test("src/namespaces.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/namespaces.fsh"));
test("src/narrow.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/narrow.fsh"));
test("src/native.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/native.fsh"));
test("src/navigate.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/navigate.fsh"));
test("src/needless.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/needless.fsh"));
test("src/nodes.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/nodes.fsh"));
test("src/nodestd.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/nodestd.fsh"));
test("src/nopanic.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/nopanic.fsh"));
test("src/numbers.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/numbers.fsh"));
test("src/objectcache.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/objectcache.fsh"));
test("src/openapi.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/openapi.fsh"));
test("src/operations.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/operations.fsh"));
test("src/operators.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/operators.fsh"));
test("src/overloads.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/overloads.fsh"));
test("src/ownership.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/ownership.fsh"));
test("src/packing.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/packing.fsh"));
test("src/parseargs.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/parseargs.fsh"));
test("src/parser.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/parser.fsh"));
test("src/patterns.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/patterns.fsh"));
test("src/placed.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/placed.fsh"));
test("src/perfect.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/perfect.fsh"));
test("src/places.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/places.fsh"));
test("src/playground.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/playground.fsh"));
test("src/port.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/port.fsh"));
test("src/printer.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/printer.fsh"));
test("src/probes.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/probes.fsh"));
test("src/program.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/program.fsh"));
test("src/publish.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/publish.fsh"));
test("src/python.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/python.fsh"));
test("src/queries.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/queries.fsh"));
test("src/quote.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/quote.fsh"));
test("src/ranges.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/ranges.fsh"));
test("src/rank.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/rank.fsh"));
test("src/reads.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/reads.fsh"));
test("src/rebuild.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/rebuild.fsh"));
test("src/receivers.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/receivers.fsh"));
test("src/redos.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/redos.fsh"));
test("src/reduce.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/reduce.fsh"));
test("src/refcounted.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/refcounted.fsh"));
test("src/regex.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/regex.fsh"));
test("src/registry.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/registry.fsh"));
test("src/registry_index.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/registry_index.fsh"));
test("src/rendering.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/rendering.fsh"));
test("src/rename.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/rename.fsh"));
test("src/repl.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/repl.fsh"));
test("src/resolve.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/resolve.fsh"));
test("src/routeclient.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/routeclient.fsh"));
test("src/routes.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/routes.fsh"));
test("src/runtime.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/runtime.fsh"));
test("src/rust.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/rust.fsh"));
test("src/rustshim.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/rustshim.fsh"));
test("src/sandbox.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/sandbox.fsh"));
test("src/sbom.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/sbom.fsh"));
test("src/scoping.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/scoping.fsh"));
test("src/scripts.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/scripts.fsh"));
test("src/semver.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/semver.fsh"));
test("src/serverless.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/serverless.fsh"));
test("src/site.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/site.fsh"));
test("src/sizes.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/sizes.fsh"));
test("src/sketch.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/sketch.fsh"));
test("src/snapshots.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/snapshots.fsh"));
test("src/split.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/split.fsh"));
test("src/sql.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/sql.fsh"));
test("src/stalecopies.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/stalecopies.fsh"));
test("src/statements.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/statements.fsh"));
test("src/std.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/std.fsh"));
test("src/stdcalls.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/stdcalls.fsh"));
test("src/stuck.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/stuck.fsh"));
test("src/suggest.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/suggest.fsh"));
test("src/suppress.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/suppress.fsh"));
test("src/survey.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/survey.fsh"));
test("src/tails.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/tails.fsh"));
test("src/taint.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/taint.fsh"));
test("src/tar.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/tar.fsh"));
test("src/target.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/target.fsh"));
test("src/templates.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/templates.fsh"));
test("src/testcache.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/testcache.fsh"));
test("src/testreport.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/testreport.fsh"));
test("src/tests.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/tests.fsh"));
test("src/toml.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/toml.fsh"));
test("src/tomlread.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/tomlread.fsh"));
test("src/transfers.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/transfers.fsh"));
test("src/trial.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/trial.fsh"));
test("src/tsconfig.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/tsconfig.fsh"));
test("src/typefns.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/typefns.fsh"));
test("src/typelayout.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/typelayout.fsh"));
test("src/types.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/types.fsh"));
test("src/typing.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/typing.fsh"));
test("src/typings.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/typings.fsh"));
test("src/unicode.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/unicode.fsh"));
test("src/unions.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/unions.fsh"));
test("src/uniprops.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/uniprops.fsh"));
test("src/unquote.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/unquote.fsh"));
test("src/unsafeaudit.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/unsafeaudit.fsh"));
test("src/unsupported.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/unsupported.fsh"));
test("src/unused.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/unused.fsh"));
test("src/upgrade.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/upgrade.fsh"));
test("src/values.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/values.fsh"));
test("src/walk.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/walk.fsh"));
test("src/warnings.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/warnings.fsh"));
test("src/wasi.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/wasi.fsh"));
test("src/watch.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/watch.fsh"));
test("src/workers.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/workers.fsh"));
test("src/workspace.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/workspace.fsh"));
test("src/yaml.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/yaml.fsh"));
test("src/zod.fsh formats keeping its comments, parses back to the same tree and formats the same again", () =>
  roundTrips("src/zod.fsh"));

test("the corpus is counted", () => {
  const all = units();
  const sources = srcFiles();
  console.log(
    `corpus: ${sources.length} src files, ${all.names.length} programs, ${REFUSED.length} refused on purpose`,
  );
  let ungrouped: string[] = [];
  let programFiles: string[] = [];
  fshFiles(join(root(), "tests", "programs"), "tests/programs", programFiles);
  for (const f of programFiles) if (groupOf(f) === undefined) ungrouped.push(f);
  assert(
    ungrouped.length === 0,
    `test programs in no group of GROUPS: ${ungrouped.join(", ")}`,
  );
  let missing: string[] = [];
  for (const r of REFUSED) if (!all.names.includes(r[0])) missing.push(r[0]);
  assert(
    missing.length === 0,
    `listed as refused but not a program: ${missing.join(", ")}`,
  );
  let unknown: string[] = [];
  for (const sl of SLOW)
    if (!all.names.includes(sl[0]) && !sources.includes(sl[0]))
      unknown.push(sl[0]);
  assert(
    unknown.length === 0,
    `listed as slow but not a program or source: ${unknown.join(", ")}`,
  );
  let unlisted: string[] = [];
  for (const f of sources) if (!SOURCES.includes(f)) unlisted.push(f);
  let gone: string[] = [];
  for (const f of SOURCES) if (!sources.includes(f)) gone.push(f);
  assert(
    unlisted.length === 0 && gone.length === 0,
    `SOURCES and its tests are out of step with src: without a test ${unlisted.join(", ")}; no longer in src ${gone.join(", ")}`,
  );
});
