// Quick fixes for an unhandled throw: the throws clause added after a return type or parameters,
// the callers it makes fail, the call wrapped in try/catch, and the wrap refused when it wouldn't check.
import { join } from "std:path";
import { throwFixes, type Edit } from "../../src/throwfix.fsh";
import { removed, same, scratch, write } from "./support.fsh";

const PARSE = `function parsePrice(s: string): i64 throws Error {
  const n = parseInt(s) ?? 0;
  if (n < 0) throw new Error("negative");
  return n;
}
`;

// Each fix for the call at `call` in `src`: its title, then the source it makes or why it can't.
function fixes(src: string, call: string): string[] {
  const dir = scratch("fish-throwfix-");
  const file = join(dir, "main.fsh");
  write(file, src);
  const at = src.indexOf(call);
  assert(at >= 0, `'${call}' isn't in the source`);
  let out: string[] = [];
  try {
    const found = throwFixes(
      file,
      src,
      new Map<string, string>(),
      at as usize,
      at as usize,
    );
    for (const fix of found) {
      let made = src;
      for (let i = fix.edits.length; i > 0; i--) {
        const d: Ref<Edit> = fix.edits[i - 1]!;
        made =
          made.slice(0, d.start as i64) + d.text + made.slice(d.end as i64);
      }
      out.push(`${fix.title}\n${fix.disabled ?? made}`);
    }
  } catch (e) {
    assert(false, e.message);
  }
  removed(dir);
  return out;
}

function has(got: string, want: string) {
  assert(got.includes(want), `expected '${want}' in:\n${got}`);
}

test("a call nothing handles gets the clause, and the try/catch around its statement", () => {
  const got = fixes(
    `${PARSE}
function total(): i64 {
  const n = parsePrice("3");
  return n;
}

function main() throws Error {
  console.log(total());
}
`,
    `parsePrice("3")`,
  );
  same(String(got.length), "2", "two fixes");
  has(got[0]!, "Add 'throws Error' to 'total'\n");
  has(got[0]!, "function total(): i64 throws Error {");
  has(got[1]!, "Wrap the call in try/catch\n");
  has(got[1]!, "wrapping it wouldn't check");
});

test("the clause names the callers it makes fail, and a statement on its own is wrapped", () => {
  const got = fixes(
    `${PARSE}
function report(s: string) {
  parsePrice(s);
}

function main() {
  report("3");
}
`,
    `parsePrice(s)`,
  );
  same(String(got.length), "2", "two fixes");
  has(
    got[0]!,
    "Add 'throws Error' to 'report', though 'main' then fails to handle it\n",
  );
  has(got[0]!, "function report(s: string) throws Error {");
  has(got[1]!, "Wrap the call in try/catch\n");
  has(
    got[1]!,
    "  try {\n    parsePrice(s);\n  } catch (e) {\n    // handle the 'Error' it throws\n  }\n",
  );
});

// A closure held in a const infers what it throws, so the clause goes on the function calling it.
test("a call of a closure that throws gets its caller's clause", () => {
  const got = fixes(
    `${PARSE}
function main() {
  const f = (s: string) => {
    parsePrice(s);
  };
  f("1");
}
`,
    `f("1")`,
  );
  has(got[0]!, "Add 'throws Error' to 'main'\n");
  has(got[0]!, "function main() throws Error {");
});

test("a call whose error is handled has no fixes", () => {
  same(
    String(
      fixes(
        `${PARSE}
function main() throws Error {
  console.log(parsePrice("3"));
}
`,
        `parsePrice("3")`,
      ).length,
    ),
    "0",
    "no fixes",
  );
});
