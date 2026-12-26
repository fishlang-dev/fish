import { writtenAt } from "./program.fsh";
import type { Compilation, Declarations } from "./compilation.fsh";
import { nextId, respanExpr, type Ids } from "./nodes.fsh";
import { catalogued, CompileError } from "./diag.fsh";
import {
  parseExpression,
  type Expr,
  type ObjectProp,
  type Pattern,
  type Span,
  type TypeMember,
  type TypeNode,
} from "./parser.fsh";
import { cloneExpr, cloneTypeMember, cloneTypeNode } from "./rebuild.fsh";
import { cliScripts, type CliCommand } from "./cliscripts.fsh";

type Call = Extract<Expr, { kind: "call" }>;

const SETTINGS = [
  "args",
  "options",
  "strict",
  "allowPositionals",
  "allowNegative",
  "tokens",
];
const OPTION_KEYS = ["type", "short", "multiple", "default"];

// The arguments std's parseArgs takes in place of a call's config literal: the arguments to
// read, the options as specs, the two settings Fish reads, and a builder of the values typed as
// @types/node types them, a field per option, optional unless it has a default.
/** @throws {CompileError} */
export function parseArgsArgs(ids: Mut<Ids>, e: Ref<Call>): Expr[] {
  if (e.args.length > 1)
    throw catalogued(
      "E0504",
      "parseargs.oneConfig",
      [],
      e.args[1]!.start,
      e.args[e.args.length - 1]!.end,
    );
  const config = e.args.at(0);
  if (config !== undefined && config.kind !== "object")
    throw catalogued(
      "E0504",
      "parseargs.literalConfig",
      [],
      config.start,
      config.end,
    );
  let settings = new Map<string, Expr>();
  if (config !== undefined) {
    for (const p of config.props) {
      const key = keyOf(p, "parseargs.keysConfig", []);
      if (!SETTINGS.includes(key))
        throw catalogued(
          "E0504",
          "parseargs.notSetting",
          [key, SETTINGS.join(", ")],
          p.start,
          p.end,
        );
      if (p.kind === "shorthand")
        settings.set(key, {
          id: nextId(ids),
          kind: "ident",
          name: p.name,
          start: p.start,
          end: p.end,
        });
      else if (p.kind === "property") settings.set(key, cloneExpr(p.value));
    }
  }
  const flag = (name: string, fallback: boolean): boolean => {
    const v = settings.get(name);
    if (v === undefined) return fallback;
    if (v.kind !== "bool")
      throw catalogued(
        "E0504",
        "parseargs.flagLiteral",
        [name],
        v.start,
        v.end,
      );
    return v.value;
  };
  if (!flag("strict", true))
    throw catalogued(
      "E0801",
      "parseargs.strictFalse",
      [],
      settings.get("strict")!.start,
      settings.get("strict")!.end,
    );
  if (flag("tokens", false))
    throw catalogued(
      "E0801",
      "parseargs.tokens",
      [],
      settings.get("tokens")!.start,
      settings.get("tokens")!.end,
    );
  const options = settings.get("options");
  if (options !== undefined && options.kind !== "object")
    throw catalogued(
      "E0504",
      "parseargs.literalOptions",
      [],
      options.start,
      options.end,
    );
  let defaults: Expr[] = [];
  let specs: string[] = [];
  let fields: string[] = [];
  let reads: string[] = [];
  let names = new Set<string>();
  if (options !== undefined) {
    for (let i: usize = 0; i < options.props.length; i++) {
      const p: Ref<ObjectProp> = options.props[i]!;
      const name = keyOf(p, "parseargs.keysOptions", []);
      if (names.has(name))
        throw catalogued(
          "E0504",
          "parseargs.optionTwice",
          [name],
          p.start,
          p.end,
        );
      names.add(name);
      if (p.kind !== "property" || p.value.kind !== "object") {
        const spanAt: Span =
          p.kind === "property"
            ? { start: p.value.start, end: p.value.end }
            : { start: p.start, end: p.end };
        throw catalogued(
          "E0504",
          "parseargs.literalOption",
          [name],
          spanAt.start,
          spanAt.end,
        );
      }
      let set = new Map<string, Expr>();
      for (const q of p.value.props) {
        const key = keyOf(q, "parseargs.keysOption", [name]);
        if (!OPTION_KEYS.includes(key) || q.kind !== "property")
          throw catalogued(
            "E0504",
            "parseargs.notOptionSetting",
            [key, OPTION_KEYS.join(", ")],
            q.start,
            q.end,
          );
        set.set(key, cloneExpr(q.value));
      }
      const type = set.get("type");
      if (
        type === undefined ||
        type.kind !== "string" ||
        (type.value !== "string" && type.value !== "boolean")
      ) {
        const spanAt: Span =
          type !== undefined
            ? { start: type.start, end: type.end }
            : { start: p.start, end: p.end };
        throw catalogued(
          "E0504",
          "parseargs.optionType",
          [name],
          spanAt.start,
          spanAt.end,
        );
      }
      const short = set.get("short");
      if (
        short !== undefined &&
        (short.kind !== "string" ||
          short.value.length !== 1 ||
          short.value === "-")
      ) {
        throw catalogued(
          "E0504",
          "parseargs.optionShort",
          [name],
          short.start,
          short.end,
        );
      }
      const multiple = set.get("multiple");
      if (multiple !== undefined && multiple.kind !== "bool")
        throw catalogued(
          "E0504",
          "parseargs.optionMultiple",
          [name],
          multiple.start,
          multiple.end,
        );
      const many = multiple !== undefined && multiple.value === true;
      const text = type.value === "string";
      const fallback = set.get("default");
      if (fallback !== undefined && wrongDefault(fallback, type.value, many)) {
        throw catalogued(
          "E0504",
          many ? "parseargs.defaultArray" : "parseargs.defaultType",
          [name, type.value],
          fallback.start,
          fallback.end,
        );
      }
      specs.push(
        `{ name: ${JSON.stringify(name)}, short: ${JSON.stringify(short !== undefined && short.kind === "string" ? short.value : "")}, text: ${text}, multiple: ${many} }`,
      );
      const key = /^[A-Za-z_$][\w$]*$/.test(name) ? name : JSON.stringify(name);
      fields.push(
        `${key}${fallback !== undefined ? "" : "?"}: ${type.value}${many ? "[]" : ""}`,
      );
      // A default is an argument of the read, typed by its parameter, so `[]` is a string[].
      const read = `${text ? "text" : "flag"}${many ? (text ? "s" : "List") : ""}`;
      const hasDefault = fallback !== undefined;
      if (fallback !== undefined) defaults.push(fallback);
      reads.push(
        `${key}: p.${read}${hasDefault ? `Or(${i}, fsh_default_${defaults.length - 1})` : `(${i})`}`,
      );
    }
  }
  const list: Expr = respanExpr(
    parseExpression(`[${specs.join(", ")}]`, ids),
    e,
  );
  let builder: Expr = respanExpr(
    parseExpression(
      `(p): { ${fields.join("; ")} } => ({ ${reads.join(", ")} })`,
      ids,
    ),
    e,
  );
  // The builder's parameter takes a name a program can't write, so a default naming its own
  // `p` reads the program's.
  builder = finishBuilder(builder, defaults);
  const allowPos = flag("allowPositionals", false);
  const allowNeg = flag("allowNegative", false);
  let argsExpr: Expr = {
    id: nextId(ids),
    kind: "null",
    start: e.start,
    end: e.end,
  };
  const gotArgs = settings.get("args");
  if (gotArgs !== undefined) argsExpr = gotArgs;
  return [
    argsExpr,
    list,
    {
      id: nextId(ids),
      kind: "bool",
      value: allowPos,
      start: e.start,
      end: e.end,
    },
    {
      id: nextId(ids),
      kind: "bool",
      value: allowNeg,
      start: e.start,
      end: e.end,
    },
    builder,
  ];
}

// A literal default that isn't what the option gives; anything else is checked as a value.
function wrongDefault(v: Ref<Expr>, type: string, many: boolean): boolean {
  if (v.kind === "ident" && v.name === "undefined") return true;
  const literal = (x: Ref<Expr>) =>
    x.kind === "string" ||
    x.kind === "bool" ||
    x.kind === "int" ||
    x.kind === "float" ||
    x.kind === "null" ||
    x.kind === "object";
  const wrong = (x: Ref<Expr>) =>
    x.kind === "array" ||
    (literal(x) && x.kind !== (type === "string" ? "string" : "bool"));
  if (many)
    return v.kind === "array"
      ? v.elements.some((el) => el !== undefined && wrong(el))
      : literal(v);
  return wrong(v);
}

/** @throws {CompileError} */
function keyOf(p: Ref<ObjectProp>, key: string, args: string[]): string {
  if (p.kind === "shorthand") return p.name;
  if (p.kind === "property") {
    if (typeof p.key === "string") return p.key;
    if (p.key.kind === "string") return p.key.value;
  }
  if (p.kind === "method" && typeof p.key === "string") return p.key;
  throw catalogued("E0504", key, args, p.start, p.end);
}

// Renames the builder's parameter and puts the written defaults in place of their placeholders.
function finishBuilder(builder: Expr, defaults: Mut<Expr[]>): Expr {
  let b = builder;
  if (b.kind !== "arrow") return b;
  if (b.params.length > 0) {
    let param = b.params.shift()!;
    if (param.pattern.kind === "ident") param.pattern.name = "parsed-args";
    b.params.unshift(param);
  }
  if (Array.isArray(b.body) || b.body.kind !== "object") return b;
  let oldProps = b.body.props.splice(0);
  while (oldProps.length > 0) {
    let prop = oldProps.shift()!;
    if (prop.kind === "property" && prop.value.kind === "call") {
      if (
        prop.value.callee.kind === "member" &&
        prop.value.callee.object.kind === "ident"
      ) {
        prop.value.callee.object.name = "parsed-args";
      }
      if (prop.value.args.length === 2) {
        prop.value.args.pop();
        prop.value.args.push(defaults.shift()!);
      }
    }
    b.body.props.push(prop);
  }
  return b;
}

export const INTEGER_LIMITS: [string, string, string][] = [
  ["i8", "-128", "127"],
  ["i16", "-32768", "32767"],
  ["i32", "-2147483648", "2147483647"],
  ["i64", "-9223372036854775808", "9223372036854775807"],
  ["isize", "-9223372036854775808", "9223372036854775807"],
  ["u8", "0", "255"],
  ["u16", "0", "65535"],
  ["u32", "0", "4294967295"],
  ["u64", "0", "9223372036854775807"],
  ["usize", "0", "9223372036854775807"],
];

// A field of `parseArgs<T>()`'s type as the command line takes it: what it reads, whether it may be
// left out, and whether it may be given more than once.
type ArgKind = { base: string; optional: boolean; many: boolean };

/** @throws {CompileError} */
function argKind(t: Ref<TypeNode>, optional: boolean): ArgKind {
  if (t.kind === "union") {
    let rest: TypeNode[] = [];
    let empty = false;
    for (const m of t.types) {
      if (
        (m.kind === "ref" &&
          (m.name === "null" || m.name === "undefined") &&
          m.args.length === 0) ||
        (m.kind === "literal" && m.value.kind === "null")
      )
        empty = true;
      else rest.push(cloneTypeNode(m));
    }
    if (empty && rest.length === 1) return argKind(rest[0]!, true);
  }
  if (t.kind === "ref" && t.name === "Option" && t.args.length === 1)
    return argKind(t.args[0]!, true);
  if (t.kind === "array" && !optional) {
    const element = argKind(t.element, false);
    if (!element.optional && !element.many)
      return { base: element.base, optional: false, many: true };
  }
  if (
    t.kind === "ref" &&
    t.args.length === 0 &&
    (t.name === "boolean" ||
      t.name === "string" ||
      t.name === "f32" ||
      t.name === "f64" ||
      INTEGER_LIMITS.some((l) => l[0] === t.name))
  )
    return { base: t.name, optional, many: false };
  throw catalogued("E0504", "parseargs.fieldTypes", [], t.start, t.end);
}

// The doc comment written just before `at` in its file, as one line of help.
function docBefore(files: Ref<Compilation["files"]>, start: usize): string {
  const at = writtenAt(files, start);
  const f = files.findLast((f) => at >= f.base);
  if (f === undefined) return "";
  const before = f.src.slice(0, (at - f.base) as i64).trimEnd();
  if (!before.endsWith("*/")) return "";
  const open = before.lastIndexOf("/**");
  if (open < 0) return "";
  return before
    .slice(open + 3, (before.length - 2) as i64)
    .split("\n")
    .map((l) => l.trim().replace(/^\*\s?/, ""))
    .filter((l) => l !== "")
    .join(" ");
}

// The fields of `parseArgs<T>()`'s type, or that of `who`, as written: an object type, or an
// alias or interface naming one.
/** @throws {CompileError} */
export function writtenFields(
  t: Ref<TypeNode>,
  decls: Ref<Declarations>,
  who: string = "'parseArgs<T>()'",
): TypeMember[] {
  if (t.kind === "object") return t.members.map((m) => cloneTypeMember(m));
  if (t.kind === "ref" && t.args.length === 0) {
    const alias = decls.aliases.get(t.name);
    if (alias !== undefined && alias.type.kind === "object")
      return alias.type.members.map((m) => cloneTypeMember(m));
    const named = decls.interfaces.get(t.name);
    if (named !== undefined && named.extends.length === 0)
      return named.members.map((m) => cloneTypeMember(m));
  }
  throw catalogued("E0504", "parseargs.objectType", [who], t.start, t.end);
}

// A command of `parseArgs<T>()` over a union: its name, the field naming it, its other fields,
// the member as written, and where the doc comments of its tag field and its alias end. T that
// isn't a union is one command with no name or field.
type Command = {
  name: string;
  tag: string;
  members: TypeMember[];
  type: TypeNode;
  docAt: usize;
  aliasAt: usize;
};
// T's commands, and where the doc comment of T's alias ends, the program's line in its man page.
export type Cli = { commands: Command[]; aboutAt: usize };

function commandRefused(
  key: string,
  args: string[],
  start: usize,
  end: usize,
): CompileError {
  return catalogued("E0504", key, args, start, end);
}

function literalName(f: Ref<TypeMember>): string | null {
  if (f.kind !== "property" || f.type === undefined) return null;
  const t: Ref<TypeNode> = f.type!;
  if (t.kind !== "literal" || t.value.kind !== "string") return null;
  return t.value.value;
}

// The commands of `parseArgs<T>()`: when T is a union, written in place or as an alias, each
// member names itself by its one field typed with a string literal.
/** @throws {CompileError} */
export function writtenCommands(
  t: Ref<TypeNode>,
  decls: Ref<Declarations>,
): Cli {
  let union: TypeNode = cloneTypeNode(t);
  let aboutAt: usize = 0;
  if (t.kind === "ref" && t.args.length === 0) {
    const alias = decls.aliases.get(t.name);
    if (alias !== undefined) aboutAt = alias.start;
    if (alias !== undefined && alias.type.kind === "union")
      union = cloneTypeNode(alias.type);
  }
  let out: Command[] = [];
  if (union.kind !== "union") {
    out.push({
      name: "",
      tag: "",
      members: writtenFields(t, decls),
      type: cloneTypeNode(t),
      docAt: 0,
      aliasAt: 0,
    });
    return { commands: out, aboutAt };
  }
  for (const m of union.types) {
    const fields = writtenFields(m, decls);
    let tag = "";
    let name = "";
    let docAt: usize = 0;
    let rest: TypeMember[] = [];
    for (const f of fields) {
      const literal = literalName(f);
      if (
        f.kind === "property" &&
        typeof f.name === "string" &&
        literal !== null
      ) {
        if (tag !== "")
          throw commandRefused(
            "parseargs.commandTwoTags",
            [tag, f.name],
            f.start,
            f.end,
          );
        tag = f.name;
        name = literal;
        docAt = f.start;
      } else rest.push(cloneTypeMember(f));
    }
    if (tag === "")
      throw commandRefused("parseargs.commandUntagged", [], m.start, m.end);
    if (out.length > 0 && out[0]!.tag !== tag)
      throw commandRefused(
        "parseargs.commandOtherTag",
        [tag, out[0]!.tag],
        m.start,
        m.end,
      );
    if (!/^[a-z][a-z0-9]*(-[a-z0-9]+)*$/.test(name))
      throw commandRefused("parseargs.commandName", [name], m.start, m.end);
    if (out.some((c) => c.name === name))
      throw commandRefused("parseargs.commandTwice", [name], m.start, m.end);
    let aliasAt: usize = 0;
    if (m.kind === "ref") {
      const alias = decls.aliases.get(m.name);
      if (alias !== undefined) aliasAt = alias.start;
    }
    out.push({
      name,
      tag,
      members: rest,
      type: cloneTypeNode(m),
      docAt,
      aliasAt,
    });
  }
  return { commands: out, aboutAt };
}

// One typed read: std's port over `given` (source text: null for the program's arguments) with
// specs from the fields, its builder returning `type` and setting `tag` when it is given, inside
// std's helper answering --help and turning a bad argument into exit code 2. `command` is the
// name the usage line gives after the program's. `cli` gets the options read, for writing the
// completion scripts and man page, which the call is given in place of its `[]` at the top level.
/** @throws {CompileError} */
function typedRead(
  ids: Mut<Ids>,
  e: Ref<Call>,
  members: Ref<TypeMember[]>,
  files: Ref<Compilation["files"]>,
  parsed: string,
  given: string,
  command: string,
  tag: string,
  type: Ref<TypeNode>,
  cli: Mut<CliCommand>,
): { call: Expr; inner: Expr } {
  const typed = parsed.replace("parseArgs", "__typedArgs");
  let specs: string[] = [];
  let reads: string[] = [];
  let lines: [string, string][] = [];
  let positionals = false;
  if (tag !== "") reads.push(`${tag}: ${JSON.stringify(command)}`);
  for (const m of members) {
    if (
      m.kind !== "property" ||
      typeof m.name !== "string" ||
      m.type === undefined
    )
      throw catalogued(
        "E0504",
        "parseargs.fieldForm",
        ["'parseArgs<T>()'"],
        m.start,
        m.end,
      );
    const name = m.name;
    if (name === "positionals") {
      const t: Ref<TypeNode> = m.type!;
      if (
        t.kind !== "array" ||
        t.element.kind !== "ref" ||
        t.element.name !== "string" ||
        m.optional
      )
        throw catalogued("E0504", "parseargs.positionals", [], t.start, t.end);
      positionals = true;
      cli.positionals = true;
      reads.push("positionals: p.positionals.clone()");
      continue;
    }
    if (!/^[a-z][A-Za-z0-9]*$/.test(name))
      throw catalogued("E0504", "parseargs.camelCase", [name], m.start, m.end);
    const kind = argKind(m.type!, m.optional);
    const i = specs.length;
    const flag = `--${name.replace(/[A-Z]/g, (c) => `-${c.toLowerCase()}`)}`;
    const text = kind.base !== "boolean";
    specs.push(
      `{ name: ${JSON.stringify(flag.slice(2))}, short: "", text: ${text}, multiple: ${kind.many} }`,
    );
    const f = JSON.stringify(flag);
    const limits = INTEGER_LIMITS.find((l) => l[0] === kind.base);
    let read = "";
    if (kind.base === "boolean")
      read = kind.many
        ? `p.flagListOr(${i}, [])`
        : kind.optional
          ? `p.flag(${i})`
          : `p.flagOr(${i}, false)`;
    else if (kind.base === "string")
      read = kind.many
        ? `p.textsOr(${i}, [])`
        : kind.optional
          ? `p.text(${i})`
          : `p.textGiven(${i}, ${f}, @usage@)`;
    else if (limits !== undefined) {
      const bounds = `${limits[1]} as i64, ${limits[2]} as i64`;
      const cast = kind.base === "i64" ? "" : ` as ${kind.base}`;
      if (kind.many)
        read = `p.integers(${i}, ${f}, @usage@, ${bounds}).map((x) => x${cast})`;
      else if (!kind.optional)
        read = `(p.integer(${i}, ${f}, @usage@, true, ${bounds})!${cast})`;
      else if (kind.base === "i64")
        read = `p.integer(${i}, ${f}, @usage@, false, ${bounds})`;
      else
        read = `((n: i64 | null): ${kind.base} | null => (n === null ? null : n!${cast}))(p.integer(${i}, ${f}, @usage@, false, ${bounds}))`;
    } else {
      const cast = kind.base === "f64" ? "" : ` as ${kind.base}`;
      if (kind.many)
        read = `p.floats(${i}, ${f}, @usage@).map((x) => x${cast})`;
      else if (!kind.optional)
        read = `(p.float(${i}, ${f}, @usage@, true)!${cast})`;
      else if (kind.base === "f64")
        read = `p.float(${i}, ${f}, @usage@, false)`;
      else
        read = `((n: f64 | null): ${kind.base} | null => (n === null ? null : n!${cast}))(p.float(${i}, ${f}, @usage@, false))`;
    }
    reads.push(`${name}: ${read}`);
    const value = text ? (kind.base === "string" ? "text" : kind.base) : "";
    lines.push([
      `${flag}${text ? ` <${value}>` : ""}${kind.many ? "..." : ""}`,
      docBefore(files, m.start),
    ]);
    cli.options.push({
      long: flag.slice(2),
      value,
      doc: docBefore(files, m.start),
    });
  }
  if (given === "null") for (const l of OWN_OPTIONS) lines.push([l[0], l[1]]);
  lines.push(["-h, --help", "Show this help"]);
  const usage = `${command === "" ? "" : ` ${command}`} [options]${positionals ? " [<args>...]" : ""}\n\nOptions:\n${columns(lines)}`;
  // The builder's type is the one written, put in place of the placeholder once parsed.
  const source = `typed(@usage@, ${given}, [], (args: string[]) => parse(args, [${specs.join(", ")}], ${positionals}, false, (p): Placeholder => ({ ${reads.join(", ")} })).values)`;
  let call: Expr = respanExpr(
    parseExpression(source.replaceAll("@usage@", JSON.stringify(usage)), ids),
    e,
  );
  if (call.kind === "call" && call.callee.kind === "ident")
    call.callee.name = typed;
  let inner: Expr | undefined = undefined;
  if (
    call.kind === "call" &&
    call.args.length === 4 &&
    call.args[3]!.kind === "arrow"
  ) {
    let arrow = call.args.pop()!;
    if (
      arrow.kind === "arrow" &&
      !Array.isArray(arrow.body) &&
      arrow.body.kind === "member" &&
      arrow.body.object.kind === "call"
    ) {
      let parse = arrow.body.object;
      if (parse.callee.kind === "ident") parse.callee.name = parsed;
      if (parse.args.length === 5 && parse.args[4]!.kind === "arrow") {
        let builder = parse.args.pop()!;
        if (builder.kind === "arrow") builder.returnType = cloneTypeNode(type);
        parse.args.push(builder);
      }
      inner = cloneExpr(parse);
      arrow.body.object = parse;
    }
    call.args.push(arrow);
  }
  return { call, inner: inner! };
}

// A command's line of help: its tag field's doc comment, or its alias's.
function commandDoc(files: Ref<Compilation["files"]>, c: Ref<Command>): string {
  const own = docBefore(files, c.docAt);
  return own !== "" || c.aliasAt === 0 ? own : docBefore(files, c.aliasAt);
}

// The options every `parseArgs<T>()` program answers at its top level, besides --help.
const OWN_OPTIONS: [string, string][] = [
  ["--completions <shell>", "Print a bash, zsh or fish completion script"],
  ["--man", "Print a man page"],
];

function scriptsSource(scripts: Ref<string[]>): string {
  return `[${scripts.map((s) => JSON.stringify(s)).join(", ")}]`;
}

// Help lines as two aligned columns.
function columns(lines: Ref<[string, string][]>): string {
  const width = lines.reduce(
    (w, l) => Math.max(w, l[0].length as i64),
    0 as i64,
  );
  return lines
    .map((l) => `  ${l[0].padEnd(width as usize)}  ${l[1]}`.trimEnd())
    .join("\n");
}

// `parseArgs<T>()`: one typed read of T's fields, or over a union of commands, std's dispatch on
// the first argument to the typed read of the command it names. `parsed` is the name std's port
// goes by in the program, which names its helpers too. `inners` are the port's calls, already
// given their arguments.
/** @throws {CompileError} */
export function typedParseArgs(
  ids: Mut<Ids>,
  e: Ref<Call>,
  cli: Ref<Cli>,
  files: Ref<Compilation["files"]>,
  parsed: string,
): { call: Expr; inners: Expr[] } {
  if (e.args.length > 0)
    throw catalogued(
      "E0504",
      "parseargs.typedNoArgs",
      [],
      e.args[0]!.start,
      e.args[e.args.length - 1]!.end,
    );
  const written: Ref<TypeNode> = e.typeArgs[0]!;
  const commands: Ref<Command[]> = cli.commands;
  const about = docBefore(files, cli.aboutAt);
  if (commands.length === 1 && commands[0]!.tag === "") {
    let shape: CliCommand = {
      name: "",
      doc: "",
      options: [],
      positionals: false,
    };
    let one = typedRead(
      ids,
      e,
      commands[0]!.members,
      files,
      parsed,
      "null",
      "",
      "",
      written,
      shape,
    );
    let shapes: CliCommand[] = [shape];
    let call = one.call;
    if (call.kind === "call" && call.args.length === 4) {
      let run = call.args.pop()!;
      call.args.pop();
      call.args.push(
        respanExpr(
          parseExpression(scriptsSource(cliScripts(shapes, about)), ids),
          e,
        ),
      );
      call.args.push(run);
    }
    return { call, inners: [one.inner] };
  }
  let reads: Expr[] = [];
  let inners: Expr[] = [];
  let shapes: CliCommand[] = [];
  for (const c of commands) {
    let shape: CliCommand = {
      name: c.name,
      doc: commandDoc(files, c),
      options: [],
      positionals: false,
    };
    const one = typedRead(
      ids,
      e,
      c.members,
      files,
      parsed,
      "rest",
      c.name,
      c.tag,
      c.type,
      shape,
    );
    shapes.push(shape);
    reads.push(one.call);
    inners.push(one.inner);
  }
  // The reads as `i === 0 ? read0 : i === 1 ? read1 : ...`, built from the last.
  let chain: Expr = reads.pop()!;
  while (reads.length > 0) {
    const cond: Expr = respanExpr(
      parseExpression(`i === ${reads.length - 1}`, ids),
      e,
    );
    chain = {
      id: nextId(ids),
      kind: "conditional",
      cond,
      then: reads.pop()!,
      else: chain,
      start: e.start,
      end: e.end,
    };
  }
  let lines: [string, string][] = commands.map((c): [string, string] => [
    c.name,
    commandDoc(files, c),
  ]);
  let own: [string, string][] = OWN_OPTIONS.map((l): [string, string] => [
    l[0],
    l[1],
  ]);
  own.push(["-h, --help", "Show this help"]);
  const usage = ` <command> [options]\n\nCommands:\n${columns(lines)}\n\nOptions:\n${columns(own)}`;
  const names = commands.map((c) => JSON.stringify(c.name)).join(", ");
  let call: Expr = respanExpr(
    parseExpression(
      `commands(${JSON.stringify(usage)}, [${names}], ${scriptsSource(cliScripts(shapes, about))}, (i: i64, rest: string[]): Placeholder => 0)`,
      ids,
    ),
    e,
  );
  if (call.kind === "call" && call.callee.kind === "ident") {
    call.callee.name = parsed.replace("parseArgs", "__typedCommand");
    const arrow = call.args.pop()!;
    call.args.push(
      arrow.kind === "arrow"
        ? { ...arrow, returnType: cloneTypeNode(written), body: chain }
        : arrow,
    );
  }
  return { call, inners };
}
