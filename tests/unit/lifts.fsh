// What lifts each not-supported-yet refusal: every E0801 form has a feature and what to write today.
import { readdirSync } from "std:fs";
import { join } from "std:path";
import { explain } from "../../src/codes.fsh";
import { LIFTS, liftHelp } from "../../src/lifts.fsh";
import { ENGLISH } from "../../src/messages.fsh";
import { walk } from "../../src/nodes.fsh";
import { parse, type Expr, type Stmt } from "../../src/parser.fsh";
import { read, root, same } from "./support.fsh";

// The catalog keys a key argument gives as written: a key literal or a choice between them.
function keysIn(e: Ref<Expr> | undefined): string[] | undefined {
  if (e === undefined) return undefined;
  if (e.kind === "string") return [e.value];
  if (e.kind !== "conditional") return undefined;
  const then = keysIn(e.then);
  const other = keysIn(e.else);
  if (then === undefined || other === undefined) return undefined;
  return [...then, ...other];
}

type Refusals = { keys: Set<string>; wrong: string[] };

// The keys every `catalogued("E0801", ...)` in the compiler's source raises, and the sites raising
// E0801 any other way than through the catalog, which leave no key to look a lift up by. A call of
// `unsupported` raises an `unsupported.` key, which the catalog lists.
function refusals(): Refusals {
  let keys = new Set<string>();
  let wrong: string[] = [];
  let files: string[] = [];
  try {
    files = readdirSync(join(root(), "src")).filter((f) => f.endsWith(".fsh"));
  } catch (e) {
    assert(false, e.message);
  }
  for (const f of files) {
    const text = read(join(root(), "src", f));
    let program: Stmt[] = [];
    try {
      program = parse(text, { last: 0 });
    } catch (e) {
      assert(false, `${f} doesn't parse: ${e.message}`);
    }
    walk({ of: "stmts", node: program }, (n) => {
      if (n.of !== "expr") return;
      // A line number counts the text before the node, so it is only counted for a site reported.
      const at = n.node.start;
      const site = () => `${f}:${text.slice(0, at as i64).split("\n").length}`;
      if (n.node.kind === "new") {
        const callee: Ref<Expr> = n.node.callee;
        const first: Ref<Expr> | undefined =
          n.node.args !== undefined && n.node.args!.length > 0
            ? n.node.args[0]
            : undefined;
        if (
          callee.kind === "ident" &&
          callee.name === "CompileError" &&
          first !== undefined &&
          first.kind === "string" &&
          first.value === "E0801"
        )
          wrong.push(`${site()}: raised in place`);
        return;
      }
      if (n.node.kind !== "call") return;
      const called: Ref<Expr> = n.node.callee;
      const code: Ref<Expr> | undefined =
        n.node.args.length > 0 ? n.node.args[0] : undefined;
      if (
        called.kind !== "ident" ||
        called.name !== "catalogued" ||
        code === undefined ||
        code.kind !== "string" ||
        code.value !== "E0801"
      )
        return;
      const given = keysIn(n.node.args.length > 1 ? n.node.args[1] : undefined);
      // `unsupported` itself passes on the key its callers give, which are counted at the calls.
      if (given === undefined && f !== "unsupported.fsh")
        wrong.push(`${site()}: a key made elsewhere`);
      else if (given !== undefined) for (const k of given!) keys.add(k);
    });
  }
  for (const k of Object.keys(ENGLISH))
    if (k.startsWith("unsupported.")) keys.add(k);
  return { keys, wrong };
}

test("every not-supported-yet refusal names what lifts it and what to write today", () => {
  const found = refusals();
  assert(found.keys.size > 350, `only ${found.keys.size} refusals`);
  let wrong = [...found.wrong];
  for (const k of found.keys)
    if (liftHelp(k) === undefined) wrong.push(`${k}: no lift`);
  same(wrong.join("\n"), "", "refusals with no lift");
});

test("each lift names keys the catalog has, once each, with a feature and a lowercase today", () => {
  let seen = new Set<string>();
  let wrong: string[] = [];
  for (const l of LIFTS) {
    if (l.feature !== undefined && l.feature!.trim() === "")
      wrong.push(`an empty feature over ${l.keys[0]!}`);
    if (!/^[a-z]/.test(l.today))
      wrong.push(`${l.feature ?? "a rule"}: today doesn't start lowercase`);
    if (l.keys.length === 0) wrong.push(`${l.feature ?? "a rule"}: no keys`);
    for (const k of l.keys) {
      if (ENGLISH[k] === undefined) wrong.push(`${k}: not in the catalog`);
      if (seen.has(k)) wrong.push(`${k}: listed twice`);
      seen.add(k);
    }
  }
  same(wrong.join("\n"), "", "lifts");
});

test("the help line names the feature, or says none is planned, then what to write", () => {
  same(
    liftHelp("unsupported.intersectionTypes") ?? "",
    "help: 'Intersection types' lifts this; until then, write the combined type out as one object type, or intersect only object types and interfaces",
    "a planned feature",
  );
  assert(
    (liftHelp("resolve.constTypeParam") ?? "").startsWith(
      "help: no planned feature lifts this",
    ),
    "a rule of Fish's own",
  );
  assert(liftHelp("expr.noSuchKey") === undefined, "an unknown key");
});

test("explain E0801 lists each feature with what to write today", () => {
  const text = explain("E0801") ?? "";
  assert(
    text.includes("What lifts each form, and what to write until then:"),
    "the list's head",
  );
  assert(text.includes("- Intersection types ("), "a feature in the list");
  assert(
    !(explain("E0802") ?? "").includes("What lifts each form"),
    "only E0801 lists them",
  );
});
