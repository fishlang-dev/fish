// `fishc bloat`'s reading of IR text and of `nm -n` output, and how it groups instances.
import {
  binaryFunctions,
  bloat,
  bloatDiff,
  bloatJson,
  bloatWhy,
  bloatWhyJson,
  changes,
  formatBloat,
  formatBloatWhy,
  groupOf,
  irFunctions,
  readBloat,
  unnumbered,
  type BloatWhy,
} from "../../src/bloat.fsh";
import { flagsOf, usageOf } from "../../src/commands.fsh";

function same(got: string, want: string): void {
  assert(got === want, `got ${got}, want ${want}`);
}

function ir(): string {
  return [
    "%T = type { i64 }",
    'define internal i64 @"fsh.id#rv34vv"(i64 %x.arg) {',
    "entry:",
    "  ret i64 %x.arg",
    "}",
    "",
    'define internal ptr @"fsh.id#0sdgx7"(ptr %x.arg) {',
    "entry:",
    "  ret ptr %x.arg",
    "}",
    "",
    "define internal void @fsh.drop.13syk5vj9doth(ptr %p) {",
    "entry:",
    "  ret void",
    "}",
    "",
    'define internal void @"fsh.main"() {',
    "entry:",
    "  ret void",
    "}",
    "",
  ].join("\n");
}

test("each define is measured to its closing brace", () => {
  const fns = irFunctions(ir());
  same(
    fns.map((f) => f.name).join("|"),
    [
      '"fsh.id#rv34vv"',
      '"fsh.id#0sdgx7"',
      "fsh.drop.13syk5vj9doth",
      '"fsh.main"',
    ].join("|"),
  );
  // Its define line, `entry:`, the `ret` and the brace, each with its newline.
  same(`${fns[3]!.bytes}`, `${37 + 7 + 11 + 2}`);
});

test("instances group by their body, helpers by their family", () => {
  same(groupOf('"fsh.id#rv34vv"'), "fsh.id");
  same(groupOf('"fsh.Box<Map<string, i64>>.get#nnl9lf"'), "fsh.Box.get");
  same(groupOf('"fsh.f#ja329j.2.closure1"'), "fsh.f.closure1");
  same(groupOf('"fsh.C.#count"'), "fsh.C.#count");
  same(groupOf('"fsh.apply<(x: i64) => i64>#abc123"'), "fsh.apply");
  same(groupOf('"fsh.walk~1a2b3c"'), "fsh.walk");
  same(groupOf("fsh.drop.13syk5vj9doth"), "fsh.drop.*");
  same(groupOf("main"), "main");
});

test("a report sums each group and leaves out functions that are their own", () => {
  const b = bloat("IR text", irFunctions(ir()));
  same(
    b.groups.map((g) => `${g.name} ${g.instances}`).join("|"),
    ["fsh.id 2", "fsh.drop.* 1"].join("|"),
  );
  same(`${b.total}`, `${b.functions.reduce((n, f) => n + f.bytes, 0)}`);
  same(
    formatBloat(b, 1).split("\n")[0]!,
    `${b.total} bytes of IR text in 4 functions, 2 generic bodies and helper families`,
  );
});

test("a binary's code symbols are sized to the next symbol", () => {
  const nm = [
    "0000000100000000 T __mh_execute_header",
    "00000001000008f0 T _fsh.Response.text",
    "000000010000093c t _fsh.drop.13syk5vj9doth",
    "0000000100000a00 D _data",
    "0000000100000b00 T _last",
    "",
  ].join("\n");
  const fns = binaryFunctions(nm);
  same(
    fns.map((f) => `${f.name} ${f.bytes}`).join("|"),
    [
      "_mh_execute_header 2288",
      '"fsh.Response.text" 76',
      "fsh.drop.13syk5vj9doth 196",
    ].join("|"),
  );
});

test("a diff matches an instance by its name whatever its numbering", () => {
  same(unnumbered('"fsh.id#rv34vv.2"'), '"fsh.id#rv34vv"');
  same(unnumbered('"fsh.f#ja329j.2.closure1"'), '"fsh.f#ja329j.closure1"');
  same(unnumbered('"fsh.C.#count"'), '"fsh.C.#count"');
});

test("a diff sums rows of one name, counts a missing row as 0 and puts the largest change first", () => {
  const before = [
    { name: "a", instances: 1, bytes: 10 },
    { name: "b", instances: 2, bytes: 50 },
    { name: "gone", instances: 1, bytes: 5 },
  ];
  const after = [
    { name: "a", instances: 1, bytes: 10 },
    { name: "b", instances: 1, bytes: 20 },
    { name: "b", instances: 2, bytes: 20 },
    { name: "new", instances: 1, bytes: 30 },
  ];
  same(
    changes(before, after)
      .map((c) => `${c.name} ${c.before} ${c.after} ${c.was}->${c.now}`)
      .join("|"),
    ["new 0 30 0->1", "b 50 40 2->3", "gone 5 0 1->0"].join("|"),
  );
});

test("two saved reports compare by function and by generic body", () => {
  const a = readBloat(bloatJson(bloat("IR text", irFunctions(ir()))));
  const b = readBloat(
    bloatJson(
      bloat(
        "IR text",
        irFunctions(
          ir().replace(
            "  ret i64 %x.arg",
            "  %y = add i64 %x.arg, 1\n  ret i64 %y",
          ),
        ),
      ),
    ),
  );
  const lines = bloatDiff(a, b, 20).split("\n");
  same(lines[2]!, "change: +21 bytes, 0 functions");
  assert(
    lines.some((l) => l.endsWith('+21  "fsh.id#rv34vv"')),
    lines.join("\n"),
  );
  assert(
    lines.some((l) => l.endsWith("+21        2->2  fsh.id")),
    lines.join("\n"),
  );
});

test("a saved report that doesn't add up, or one of another unit, is refused", () => {
  let refused = "";
  try {
    readBloat(
      '{ "unit": "IR text", "total": 9, "functions": [], "groups": [] }',
    );
  } catch (e) {
    refused = e.message;
  }
  assert(refused.includes("don't add up"), refused);
  refused = "";
  try {
    bloatDiff(bloat("IR text", []), bloat("machine code", []), 20);
  } catch (e) {
    refused = e.message;
  }
  assert(refused.includes("measure different things"), refused);
});

test("bloat --why sorts groups and specializations largest first and formats text and json", () => {
  const sized = irFunctions(ir());
  const w = bloatWhy("IR text", sized, [
    {
      name: "fsh.id",
      instances: 0,
      bytes: 0,
      specializations: [
        {
          symbol: '"fsh.id#rv34vv"',
          bytes: sized[0]!.bytes,
          args: ["T = i64"],
          sites: ["app.fsh:8:13", "app.fsh:5:13"],
        },
        {
          symbol: '"fsh.id#0sdgx7"',
          bytes: sized[1]!.bytes,
          args: ["T = string"],
          sites: ["app.fsh:6:13"],
        },
      ],
    },
  ]);
  same(`${w.groups.length}`, "1");
  same(`${w.groups[0]!.instances}`, "2");
  same(`${w.groups[0]!.bytes}`, `${sized[0]!.bytes + sized[1]!.bytes}`);
  // Call sites are sorted deterministically.
  same(
    w.groups[0]!.specializations.find(
      (s) => s.symbol === '"fsh.id#rv34vv"',
    )!.sites.join("|"),
    "app.fsh:5:13|app.fsh:8:13",
  );
  const text = formatBloatWhy(w, 20);
  assert(
    text.includes("generic and closure-taking functions, largest first:"),
    text,
  );
  assert(text.includes('T = i64  ("fsh.id#rv34vv")'), text);
  assert(text.includes("at app.fsh:5:13"), text);
  assert(text.includes("at app.fsh:8:13"), text);
  assert(text.includes('T = string  ("fsh.id#0sdgx7")'), text);
  assert(text.includes("at app.fsh:6:13"), text);

  let parsed: BloatWhy | undefined = undefined;
  try {
    parsed = JSON.parse<BloatWhy>(bloatWhyJson(w));
  } catch (e) {
    assert(false, e.message);
  }
  same(parsed!.unit, "IR text");
  same(`${parsed!.total}`, `${w.total}`);
  same(`${parsed!.functions}`, `${sized.length}`);
  same(`${parsed!.groups.length}`, "1");
  same(parsed!.groups[0]!.name, "fsh.id");
  same(`${parsed!.groups[0]!.specializations.length}`, "2");
});

test("bloat command usage advertises --why", () => {
  assert(flagsOf("bloat").includes("--why"), usageOf("bloat"));
  assert(usageOf("bloat").includes("[--why]"), usageOf("bloat"));
});
