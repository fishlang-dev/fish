// The language reference's pages: each feature shown by test programs from tests/programs, with
// the output, compile error or panic they are checked against. scripts/reference.fsh writes them
// under docs/reference/, and tests/unit/reference.fsh fails when a page there differs from what
// this gives, so a page can't drift from the program it shows.
import { readFileSync } from "std:fs";
import { join } from "std:path";

// A program in tests/programs, a whole file or one `// case:` in it, and why it is on the page.
export type Example = { file: string; name?: string; note: string };
export type Page = {
  slug: string;
  title: string;
  intro: string;
  examples: Example[];
};

export const PAGES: Page[] = [
  {
    slug: "basics",
    title: "Programs and printing",
    intro:
      "A program is a file whose `main` function runs. `console.log` and `print` write a line; integer arithmetic panics on overflow rather than losing precision.",
    examples: [
      {
        file: "hello.fsh",
        note: "Both print spellings, and a call to a function declared further down.",
      },
      {
        file: "overflow.fsh",
        name: "overflow",
        note: "An `i64` that overflows is a panic in a debug build, as in Rust.",
      },
    ],
  },
  {
    slug: "ownership",
    title: "Ownership and moves",
    intro:
      "Each value has one owner. Assigning or passing an object moves it, and the old name can't be used until it is given a value again; numbers, booleans and other small values are copied.",
    examples: [
      {
        file: "moves.fsh",
        note: "Objects move, copy values don't, and `clone()` makes a second owner.",
      },
      {
        file: "move.fsh",
        name: "move_after_let",
        note: "Using a name after its value moved is a compile error.",
      },
      {
        file: "move.fsh",
        name: "move_after_call",
        note: "Passing a value to a function that takes it moves it too.",
      },
    ],
  },
  {
    slug: "borrowing",
    title: "Borrowing",
    intro:
      "`Ref<T>` lends a value read-only and `Mut<T>` lends it with leave to change it; the owner keeps it. A borrow lasts until its last use.",
    examples: [
      {
        file: "borrows.fsh",
        note: "Borrows end at their last use, and a call lends only for the call.",
      },
      {
        file: "borrow.fsh",
        name: "borrow_change",
        note: "The owner can't change a value while a borrow of it is still used.",
      },
    ],
  },
  {
    slug: "option",
    title: "Absence and Option",
    intro:
      "A value that may be missing is `T | null`, also spelled `Option<T>`. It must be checked before it is used, with a comparison, `??` or `?.`.",
    examples: [
      {
        file: "option.fsh",
        name: "option_read_through",
        note: "Reading through an optional value once it is checked.",
      },
      {
        file: "option.fsh",
        name: "option_unchecked",
        note: "Using it unchecked is a compile error.",
      },
    ],
  },
  {
    slug: "unions",
    title: "Unions and narrowing",
    intro:
      "A union holds one of its members, tagged. `typeof`, literal comparisons, discriminants and `instanceof` narrow it, and `===` compares by value.",
    examples: [
      {
        file: "union.fsh",
        name: "union_compare",
        note: "Comparing unions and their members by value.",
      },
      {
        file: "narrowing.fsh",
        name: "narrowing_kind_among_literals",
        note: "A discriminant comparison narrows to the members it allows.",
      },
      {
        file: "narrowing.fsh",
        name: "narrowing_needed",
        note: "An operator one member doesn't take needs the union narrowed first.",
      },
    ],
  },
  {
    slug: "match",
    title: "Pattern matching",
    intro:
      "`match` tests a value against patterns in order, binding what they name, and must cover every case.",
    examples: [
      {
        file: "match.fsh",
        name: "match_enum_bare",
        note: "Matching an enum's members by name.",
      },
      {
        file: "match.fsh",
        name: "match_missing_enum",
        note: "A member no arm covers is a compile error.",
      },
    ],
  },
  {
    slug: "errors",
    title: "Errors and panics",
    intro:
      "A function that can throw says what with `throws`, and its caller catches it or declares it in turn. A bug that should end the program is a panic, which no `catch` sees.",
    examples: [
      {
        file: "throws.fsh",
        name: "throws_missing",
        note: "Throwing without declaring it is a compile error.",
      },
      {
        file: "try.fsh",
        name: "try_finally_after",
        note: "`finally` runs however the `try` ends.",
      },
      {
        file: "string.fsh",
        name: "string_index_panic",
        note: "Indexing past the end is a panic.",
      },
    ],
  },
  {
    slug: "classes",
    title: "Classes and interfaces",
    intro:
      "Classes are nominal, with fields, constructors, methods and accessors; interfaces are satisfied by shape.",
    examples: [
      {
        file: "classes.fsh",
        note: "Fields, a constructor, methods, getters and `extends`.",
      },
      {
        file: "interface.fsh",
        name: "interface",
        note: "An object literal typed by an interface.",
      },
      {
        file: "interface.fsh",
        name: "interface_missing",
        note: "A missing member is a compile error naming it.",
      },
    ],
  },
  {
    slug: "generics",
    title: "Generics",
    intro:
      "Generic functions and classes are compiled once per set of type arguments, inferred from the call or written out.",
    examples: [
      { file: "generics.fsh", note: "Generic functions, classes and bounds." },
      {
        file: "generic.fsh",
        name: "generic_print",
        note: "A type parameter's value printed.",
      },
    ],
  },
  {
    slug: "async",
    title: "Async and await",
    intro:
      "An `async` function gives a promise that runs when it is awaited or spawned, on a multithreaded runtime.",
    examples: [
      {
        file: "async.fsh",
        name: "async_await_nested",
        note: "Awaits inside other expressions.",
      },
      {
        file: "async.fsh",
        name: "async_arrow_spawn_drops",
        note: "A task started with `spawn` and awaited for its result.",
      },
    ],
  },
  {
    slug: "comptime",
    title: "Compile-time evaluation",
    intro:
      "`comptime` runs code while compiling and puts its result in the program.",
    examples: [
      {
        file: "comptime.fsh",
        name: "comptime_mut_let",
        note: "The same function run while the program runs and while it compiles.",
      },
      {
        file: "comptime.fsh",
        name: "comptime_divide",
        note: "A panic while compiling is a compile error.",
      },
    ],
  },
];

const DIRECTIVES = [
  "expect",
  "error",
  "errors",
  "warning",
  "note",
  "panic",
  "fails",
  "stderr",
  "mode",
  "link",
  "flag",
  "stdin",
  "args",
  "env",
  "exit",
  "ir",
  "ir-not",
  "timeout",
  "os",
  "spec",
];

function isDirective(line: string): boolean {
  return DIRECTIVES.some((key) => line.startsWith(`// ${key}: `));
}

function stated(lines: Ref<string[]>, key: string): string[] {
  const marker = `// ${key}: `;
  let found: string[] = [];
  for (const line of lines) {
    const at = line.indexOf(marker);
    if (at >= 0) found.push(line.slice(at + (marker.length as i64)));
  }
  return found;
}

// The lines of the case `name` in a file's source, or the whole source with no name; empty when
// the file has no such case.
export function caseLines(src: string, name?: string): string[] {
  const lines = src.split("\n");
  if (name === undefined) return lines;
  let out: string[] = [];
  let inside = false;
  for (const line of lines) {
    if (line.startsWith("// case: ")) {
      if (inside) break;
      inside = line.slice(9).trim() === name;
    } else if (inside) out.push(line);
  }
  return out;
}

function trimmed(lines: Ref<string[]>): string {
  let start: usize = 0;
  let end = lines.length;
  while (start < end && lines[start].trim() === "") start++;
  while (end > start && lines[end - 1].trim() === "") end--;
  return lines.slice(start as i64, end as i64).join("\n");
}

// An example as markdown: the program without its test directives, then what it is checked to do.
export function exampleText(example: Ref<Example>, src: string): string {
  const name = example.name;
  const where = name === undefined ? example.file : `${example.file} > ${name}`;
  const lines = caseLines(src, name);
  if (lines.length === 0)
    return `> tests/programs/${example.file} has no case '${name ?? ""}'\n`;
  const shown = trimmed(lines.filter((l) => !isDirective(l)));
  const errors = stated(lines, "error");
  const panics = stated(lines, "panic");
  let out = `### ${name ?? example.file.replace(".fsh", "")}\n\n${example.note}\n\n\`\`\`ts\n${shown}\n\`\`\`\n\n`;
  if (errors.length > 0)
    out += `It fails to compile with:\n\n\`\`\`text\n${errors.join("\n")}\n\`\`\`\n`;
  else {
    const printed = stated(lines, "expect");
    if (printed.length > 0)
      out += `It prints:\n\n\`\`\`text\n${printed.join("\n")}\n\`\`\`\n`;
    if (panics.length > 0)
      out += `${printed.length > 0 ? "\nThen it" : "It"} panics with:\n\n\`\`\`text\n${panics.join("\n")}\n\`\`\`\n`;
  }
  return (
    out +
    `\nChecked as \`${where}\` in [tests/programs/${example.file}](../../tests/programs/${example.file}).\n`
  );
}

const HEADER =
  "<!-- Written by `fishc run scripts/reference.fsh` from the programs in tests/programs; edit scripts/referencepages.fsh, not this file. -->\n\n";

// A page's markdown, its programs read from tests/programs under root.
export function pageText(page: Ref<Page>, root: string): string throws IoError {
  let out = `${HEADER}# ${page.title}\n\n${page.intro}\n`;
  for (const e of page.examples)
    out +=
      "\n" +
      exampleText(
        e,
        readFileSync(join(root, "tests", "programs", e.file), "utf8"),
      );
  return out;
}

// The reference's contents page.
export function indexText(): string {
  let out = `${HEADER}# Language reference\n\nEach page shows a feature through the test programs that check it: the program, then the output, compile error or panic \`build/fishc run tests/run.fsh\` holds it to. A page is written from the programs themselves, so it changes when they do.\n\n`;
  for (const p of PAGES) out += `- [${p.title}](${p.slug}.md)\n`;
  return out;
}
