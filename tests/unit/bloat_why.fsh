// `fishc bloat --why`: end-to-end extraction of specializations, distinguishing type arguments
// and closures, and exact call-site locations from real checked + generated Fish programs.
import {
  bloat,
  bloatWhyJson,
  formatBloat,
  formatBloatWhy,
  irFunctions,
  type BloatWhy,
} from "../../src/bloat.fsh";
import { bloatWhyOf } from "../../src/bloatwhy.fsh";
import { check } from "../../src/check.fsh";
import { codegenChecked } from "../../src/codegen.fsh";
import { newCompilation, newSession } from "../../src/compilation.fsh";
import { parse } from "../../src/parser.fsh";

function same(got: string, want: string): void {
  assert(got === want, `got ${got}, want ${want}`);
}

function runWhy(
  file: string,
  src: string,
): { why: BloatWhy; ir: string } throws Error {
  let compilation = newCompilation(newSession());
  try {
    const program = parse(src, compilation.ids);
    const checked = check(compilation, program, false);
    const done = codegenChecked(checked, {
      src,
      file,
      release: false,
      panic: "unwind",
      keep: true,
    });
    const ir = done.ir.join("\n");
    const sized = irFunctions(ir);
    const why = bloatWhyOf(done.checked, sized, src, file, []);
    return { why, ir };
  } catch (e) {
    throw new Error(e.message);
  }
}

test("bloat --why reports each generic specialization with its type argument and exact call sites", () => {
  const src = [
    "function id<T>(x: T): T {",
    "  return x;",
    "}",
    "function main() {",
    "  const a = id<i64>(1);",
    '  const b = id<string>("hi");',
    "  const c = id<boolean>(true);",
    "  const d = id<i64>(2);",
    "  console.log(a, b, c, d);",
    "}",
  ].join("\n");
  const { why, ir } = runWhy("generics.fsh", src);

  const idGroup = why.groups.find((g) => g.name === "fsh.id");
  assert(idGroup !== undefined, "expected fsh.id group");
  same(`${idGroup!.instances}`, "3");

  let byArg = new Map<string, { bytes: i64; sites: string[] }>();
  for (const s of idGroup!.specializations) {
    assert(s.bytes > 0, `expected positive IR size for ${s.symbol}`);
    byArg.set(s.args.join(", "), { bytes: s.bytes, sites: [...s.sites] });
  }

  assert(byArg.has("T = i64"), "missing T = i64 specialization");
  assert(byArg.has("T = string"), "missing T = string specialization");
  assert(byArg.has("T = boolean"), "missing T = boolean specialization");

  same(
    byArg.get("T = i64")!.sites.join("|"),
    "generics.fsh:5:13|generics.fsh:8:13",
  );
  same(byArg.get("T = string")!.sites.join("|"), "generics.fsh:6:13");
  same(byArg.get("T = boolean")!.sites.join("|"), "generics.fsh:7:13");

  const text = formatBloatWhy(why, 50);
  assert(text.includes("fsh.id"), text);
  assert(text.includes("T = i64"), text);
  assert(text.includes("T = string"), text);
  assert(text.includes("T = boolean"), text);
  assert(text.includes("at generics.fsh:5:13"), text);
  assert(text.includes("at generics.fsh:6:13"), text);
  assert(text.includes("at generics.fsh:7:13"), text);
  assert(text.includes("at generics.fsh:8:13"), text);

  // JSON output parses back with the same structure.
  let parsed: BloatWhy | undefined = undefined;
  try {
    parsed = JSON.parse<BloatWhy>(bloatWhyJson(why));
  } catch (e) {
    assert(false, e.message);
  }
  const parsedId = parsed!.groups.find((g) => g.name === "fsh.id");
  assert(parsedId !== undefined, "expected fsh.id in JSON");
  same(`${parsedId!.instances}`, "3");

  // Normal bloat report remains unchanged.
  const normal = formatBloat(bloat("IR text", irFunctions(ir)), 20);
  assert(normal.includes("largest functions:"), normal);
  assert(
    normal.includes("largest generic bodies and helper families:"),
    normal,
  );
});

test("bloat --why distinguishes closure-taking specializations by closure location and call site", () => {
  const src = [
    "function wrap(f: (n: i64) => i64): (n: i64) => i64 {",
    "  return f;",
    "}",
    "function main() {",
    "  const f1 = wrap((n) => n + 10);",
    "  const f2 = wrap((n) => n * 20);",
    "  console.log(f1(1), f2(2));",
    "}",
  ].join("\n");
  const { why } = runWhy("closures.fsh", src);

  const wrapGroup = why.groups.find((g) => g.name === "fsh.wrap");
  assert(wrapGroup !== undefined, "expected fsh.wrap group");
  same(`${wrapGroup!.instances}`, "2");

  const specs = wrapGroup!.specializations;
  const first = specs.find((s) => s.sites.includes("closures.fsh:5:14"));
  const second = specs.find((s) => s.sites.includes("closures.fsh:6:14"));
  assert(first !== undefined, "missing first wrap specialization");
  assert(second !== undefined, "missing second wrap specialization");
  assert(first!.symbol !== second!.symbol, "expected distinct IR symbols");

  const firstArg = first!.args.join(", ");
  const secondArg = second!.args.join(", ");
  assert(firstArg.includes("f = closure"), firstArg);
  assert(firstArg.includes("closures.fsh:5:19"), firstArg);
  assert(secondArg.includes("f = closure"), secondArg);
  assert(secondArg.includes("closures.fsh:6:19"), secondArg);
  assert(firstArg !== secondArg, "closures must be distinguished");
});
