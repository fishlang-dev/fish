import { spawnSync } from "std:child_process";
import { existsSync, mkdtempSync, rmSync, writeFileSync } from "std:fs";
import { tmpdir } from "std:os";
import { join, resolve } from "std:path";
import { filesOf, parseUnit, RESERVED, SCALARS, type CNode } from "./bindc.fsh";
import { comparison, outcomeOf } from "./compare.fsh";

// `fishc port --from-c <lib.c>`: a C file's functions, read from clang's JSON AST, written as
// `unsafe` Fish that keeps the C ABI, so the library's own C tests can link against either. Every
// pointer is a `MutPtr`, a field through a pointer is reached at its offset in the C layout, and
// unsigned arithmetic wraps as C's does. What can't be translated yet is skipped with the reason,
// and each pointer parameter gets a suggestion of the safe Fish type it could become.

// The Fish source, each function left out with why, and the pointer suggestions.
export type CPort = {
  source: string;
  skipped: string[];
  suggestions: string[];
};

// Where a value lives: a Fish local (`path`) or the memory a pointer expression points at (`ptr`).
type Place = { path?: string; ptr?: string; type: string };

// What a pointer parameter's uses say about it.
type Uses = {
  indexed: boolean;
  nullable: boolean;
  written: boolean;
  freed: boolean;
  kept: boolean;
  passed: string[];
};

const UNSIGNED = new Set<string>(["u8", "u16", "u32", "u64", "u128", "usize"]);
const COMPARISONS = new Set<string>(["<", ">", "<=", ">=", "==", "!="]);
const ALLOCATORS = new Set<string>(["malloc", "calloc", "realloc", "strdup"]);

class Translator {
  charSigned: boolean;
  // What each typedef name stands for, and every struct defined, by its C name (`struct vec`).
  typedefs: Map<string, string>;
  structs: Map<string, CNode>;
  // The structs pointers point at, declared as opaque `@c` classes, in the order first met.
  classes: string[];
  // Every function the unit declares, by name, and the ones this file defines.
  declared: Map<string, CNode>;
  defined: Set<string>;
  // The functions bodies call that this file doesn't define.
  called: string[];
  enums: string[];
  // The function being translated: its locals and their Fish types, the parameters copied into a
  // `let` because the body assigns or points at them, its temporaries, and why it can't be ported.
  locals: Map<string, string>;
  copied: Set<string>;
  pre: string[];
  temps: i64;
  refused: string | undefined;
  lines: string[];
  skipped: string[];
  suggestions: string[];

  constructor(charSigned: boolean) {
    this.charSigned = charSigned;
    this.typedefs = new Map<string, string>();
    this.structs = new Map<string, CNode>();
    this.classes = [];
    this.declared = new Map<string, CNode>();
    this.defined = new Set<string>();
    this.called = [];
    this.enums = [];
    this.locals = new Map<string, string>();
    this.copied = new Set<string>();
    this.pre = [];
    this.temps = 0;
    this.refused = undefined;
    this.lines = [];
    this.skipped = [];
    this.suggestions = [];
  }

  refuse(this: Mut<this>, why: string): string {
    if (this.refused === undefined) this.refused = why;
    return "0";
  }

  // A C type as clang spells it, with its typedef names expanded, qualifiers dropped.
  expand(this: Ref<this>, written: string): string {
    let t = written
      .replace(/\b(__restrict|restrict|volatile|const)\b/g, "")
      .replace(/\s+/g, " ")
      .replace(/ \*/g, "*")
      .replace(/\*/g, " *")
      .trim();
    for (let hops = 0; hops < 32; hops++) {
      if (t.endsWith("*")) return `${this.expand(t.slice(0, -1).trim())} *`;
      const array = /^(.*?)\s*\[(\d+)\]$/.exec(t);
      if (array !== null) return `${this.expand(array[1]!)} [${array[2]!}]`;
      const named = /^[A-Za-z_][A-Za-z0-9_]*$/.test(t)
        ? this.typedefs.get(t)
        : undefined;
      if (named === undefined) break;
      t = named.replace(/\bconst\b/g, "").trim();
    }
    return t;
  }

  // A C type as a Fish type, or why it can't be one yet prefixed with `!`.
  fish(this: Mut<this>, written: string): string {
    const t = this.expand(written);
    if (t.includes("("))
      return /\(\s*\*\)/.test(t)
        ? "!a function pointer, which isn't ported yet"
        : `!the type '${written}', which isn't ported yet`;
    const array = /^(.*) \[(\d+)\]$/.exec(t);
    if (array !== null) {
      const element = this.fish(array[1]!);
      return element.startsWith("!")
        ? element
        : `FixedArray<${element}, ${array[2]!}>`;
    }
    if (t.endsWith(" *")) {
      const pointee = t.slice(0, -2);
      if (pointee === "void") return "MutPtr<u8>";
      if (pointee.startsWith("struct "))
        return `MutPtr<${this.named(pointee)}>`;
      const to = this.fish(pointee);
      return to.startsWith("!") ? to : `MutPtr<${to}>`;
    }
    const scalar = SCALARS.get(t);
    if (scalar !== undefined) return scalar;
    if (t === "char") return this.charSigned ? "i8" : "u8";
    if (t === "void") return "void";
    if (t.startsWith("enum ")) return "i32";
    if (t.startsWith("struct "))
      return `!the struct value '${t}', which isn't ported yet; pass it by pointer`;
    if (t.startsWith("union ")) return "!a C union, which isn't ported yet";
    return `!the type '${written}', which isn't ported yet`;
  }

  // The opaque class a struct pointed at is declared as.
  named(this: Mut<this>, c: string): string {
    const name = safe(c.slice("struct ".length as i64));
    if (!this.classes.includes(name)) this.classes.push(name);
    return name;
  }

  // A C type's size and alignment in bytes on an LP64 target, or `[0, 0]` when it has no layout.
  layout(this: Ref<this>, written: string): [i64, i64] {
    const t = this.expand(written);
    if (t.endsWith("*")) return [8, 8];
    const array = /^(.*) \[(\d+)\]$/.exec(t);
    if (array !== null) {
      const [size, align] = this.layout(array[1]!);
      return [size * (Number.parseInt(array[2]!) ?? 0), align];
    }
    if (
      t === "char" ||
      t === "signed char" ||
      t === "unsigned char" ||
      t === "_Bool" ||
      t === "bool"
    )
      return [1, 1];
    if (t === "short" || t === "unsigned short") return [2, 2];
    if (
      t === "int" ||
      t === "unsigned int" ||
      t === "float" ||
      t.startsWith("enum ")
    )
      return [4, 4];
    if (
      t === "long" ||
      t === "unsigned long" ||
      t === "long long" ||
      t === "unsigned long long" ||
      t === "double"
    )
      return [8, 8];
    if (t === "__int128" || t === "unsigned __int128") return [16, 16];
    const s = this.structs.get(t);
    if (s === undefined) return [0, 0];
    let size: i64 = 0;
    let align: i64 = 1;
    if (s.inner !== undefined)
      for (const f of s.inner!) {
        if (f.kind !== "FieldDecl") continue;
        const [fs, fa] = this.layout(typeText(f));
        if (fa === 0 || f.isBitfield === true) return [0, 0];
        size = roundUp(size, fa) + fs;
        if (fa > align) align = fa;
      }
    return [roundUp(size, align), align];
  }

  // A field's offset in the struct `c` names, and its C type.
  field(this: Ref<this>, c: string, name: string): [i64, string] | undefined {
    const s = this.structs.get(this.expand(c));
    if (s === undefined) return undefined;
    let at: i64 = 0;
    if (s.inner !== undefined)
      for (const f of s.inner!) {
        if (f.kind !== "FieldDecl") continue;
        const [fs, fa] = this.layout(typeText(f));
        if (fa === 0 || f.isBitfield === true) return undefined;
        at = roundUp(at, fa);
        if (f.name === name) return [at, typeText(f)];
        at += fs;
      }
    return undefined;
  }

  temp(this: Mut<this>): string {
    this.temps++;
    return `__t${this.temps}`;
  }

  // The Fish type of an expression, from its C type.
  typeOfNode(this: Mut<this>, n: Ref<CNode>): string {
    const t = this.fish(typeText(n));
    if (t.startsWith("!")) return this.refuse(t.slice(1));
    return t;
  }

  // An expression as a Fish value of its type. A comparison or a logical operator, a boolean in
  // Fish, is an `int` here as C's is.
  value(this: Mut<this>, n: Ref<CNode>): string {
    const kind = n.kind;
    if (kind === "ParenExpr") return `(${this.value(child(n, 0))})`;
    if (
      kind === "IntegerLiteral" ||
      kind === "FloatingLiteral" ||
      kind === "CharacterLiteral"
    ) {
      const v = n.value;
      const text = typeof v === "string" ? v : `${v ?? 0}`;
      if (kind === "FloatingLiteral" && !/[.eEn]/.test(text))
        return `${text}.0`;
      return text;
    }
    if (kind === "ConstantExpr") return this.value(child(n, 0));
    if (kind === "DeclRefExpr") {
      const p = this.place(n);
      return this.read(p);
    }
    if (kind === "ImplicitCastExpr" || kind === "CStyleCastExpr")
      return this.cast(n);
    if (kind === "UnaryExprOrTypeTraitExpr") {
      const of =
        n.argType !== undefined
          ? n.argType.qualType
          : count(n) > 0
            ? typeText(child(n, 0))
            : "";
      const [size, align] = this.layout(of);
      if (align === 0)
        return this.refuse(
          `it takes the size of '${of}', which has no layout here`,
        );
      return `${n.name === "sizeof" ? size : align}`;
    }
    if (kind === "UnaryOperator") return this.unary(n);
    if (kind === "BinaryOperator") return this.binary(n);
    if (kind === "CompoundAssignOperator") {
      const t = this.temp();
      const updated = this.update(n);
      this.pre.push(updated);
      const p = this.place(child(n, 0));
      const now = this.read(p);
      this.pre.push(`const ${t} = ${now};`);
      return t;
    }
    if (kind === "ConditionalOperator") {
      const c = this.condition(child(n, 0));
      const before = this.pre.length;
      const a = this.value(child(n, 1));
      const b = this.value(child(n, 2));
      this.settled(before);
      return `(${c} ? ${a} : ${b})`;
    }
    if (kind === "CallExpr") return this.call(n);
    return this.refuse(`it uses a C '${kind}', which isn't ported yet`);
  }

  // Refuses when what was translated since `before` needs statements of its own, which can't run
  // first where C may not run it at all: an arm of `?:`, `&&` or `||`.
  settled(this: Mut<this>, before: usize): void {
    if (this.pre.length !== before)
      this.refuse(
        "it assigns inside '?:', '&&' or '||', which isn't ported yet",
      );
  }

  // An expression as a Fish boolean, as C tests it for not being zero.
  condition(this: Mut<this>, n: Ref<CNode>): string {
    const kind = n.kind;
    if (kind === "ParenExpr") return this.condition(child(n, 0));
    if (kind === "BinaryOperator" && (n.opcode === "&&" || n.opcode === "||")) {
      const a = this.condition(child(n, 0));
      const before = this.pre.length;
      const b = this.condition(child(n, 1));
      this.settled(before);
      return `(${a} ${n.opcode!} ${b})`;
    }
    if (kind === "BinaryOperator" && COMPARISONS.has(n.opcode ?? ""))
      return this.comparison(n);
    if (kind === "UnaryOperator" && n.opcode === "!")
      return `!${this.condition(child(n, 0))}`;
    const v = this.value(n);
    const t = this.typeOfNode(n);
    if (t === "boolean") return v;
    if (t.startsWith("MutPtr<")) return `!(${v}).isNull()`;
    return `(${v}) !== 0`;
  }

  comparison(this: Mut<this>, n: Ref<CNode>): string {
    const a = child(n, 0);
    const pointers = this.typeOfNode(a).startsWith("MutPtr<");
    let l = this.value(a);
    let r = this.value(child(n, 1));
    const op =
      n.opcode === "==" ? "===" : n.opcode === "!=" ? "!==" : n.opcode!;
    if (pointers && op !== "===" && op !== "!==")
      return `((${l}) as usize ${op} (${r}) as usize)`;
    return `(${l} ${op} ${r})`;
  }

  cast(this: Mut<this>, n: Ref<CNode>): string {
    const inner = child(n, 0);
    const to = this.typeOfNode(n);
    switch (n.castKind ?? "") {
      case "LValueToRValue": {
        const p = this.place(inner);
        return this.read(p);
      }
      case "NoOp":
      case "ToVoid":
      case "FunctionToPointerDecay":
        return this.value(inner);
      case "NullToPointer":
        return `nullPtr<${to.slice("MutPtr<".length as i64, -1)}>()`;
      case "ArrayToPointerDecay":
        return this.decay(inner, to);
      case "IntegralToBoolean":
      case "FloatingToBoolean":
        return `(${this.value(inner)} !== 0)`;
      case "PointerToBoolean":
        return `!(${this.value(inner)}).isNull()`;
      case "IntegralToPointer":
      case "PointerToIntegral":
        return `((${this.value(inner)}) as usize as ${to})`;
      case "BitCast":
      case "IntegralCast":
      case "FloatingCast":
      case "IntegralToFloating":
      case "FloatingToIntegral": {
        const from = this.typeOfNode(inner);
        const v = this.value(inner);
        if (from === to) return v;
        if (from === "boolean") return `(${v} ? 1 : 0) as ${to}`;
        return `(${v} as ${to})`;
      }
      default:
        return this.refuse(
          `it uses a C '${n.castKind ?? ""}' conversion, which isn't ported yet`,
        );
    }
  }

  // An array where C takes its first element's address: a local array, an array field, or a string
  // literal, which lives as long as the statement it is in.
  decay(this: Mut<this>, n: Ref<CNode>, to: string): string {
    if (n.kind === "StringLiteral") {
      const v = n.value;
      return `(cString(${typeof v === "string" ? v : '""'}) as ${to})`;
    }
    const p = this.place(n);
    if (p.path !== undefined) return `mutPtrOf(${p.path!}[0])`;
    return `(${p.ptr ?? "0"} as ${to})`;
  }

  // Where an lvalue lives. A struct in place has its class's type, which only its fields are read from.
  place(this: Mut<this>, n: Ref<CNode>): Place {
    const kind = n.kind;
    const c = this.expand(typeText(n));
    const type =
      c.startsWith("struct ") && !c.endsWith("*")
        ? this.named(c)
        : this.typeOfNode(n);
    if (kind === "ParenExpr") return this.place(child(n, 0));
    if (kind === "DeclRefExpr") {
      const name = n.referencedDecl?.name ?? "";
      const declared = n.referencedDecl?.kind ?? "";
      if (declared === "EnumConstantDecl" || declared === "FunctionDecl")
        return { path: safe(name), type };
      if (!this.locals.has(name)) {
        this.refuse(`it reads the global '${name}', which isn't ported yet`);
        return { path: "0", type };
      }
      return { path: safe(name), type };
    }
    if (kind === "UnaryOperator" && n.opcode === "*")
      return { ptr: this.value(child(n, 0)), type };
    if (kind === "ArraySubscriptExpr") {
      const a = child(n, 0);
      const pointerFirst = this.typeOfNode(a).startsWith("MutPtr<");
      const base = this.value(pointerFirst ? a : child(n, 1));
      const index = this.value(pointerFirst ? child(n, 1) : a);
      return { ptr: `${base}.offset(${index} as i64)`, type };
    }
    if (kind === "MemberExpr") {
      const base = child(n, 0);
      const name = n.name ?? "";
      let owner = typeText(base);
      let address = "";
      if (n.isArrow === true) {
        owner = this.expand(owner).replace(/ \*$/, "");
        address = this.value(base);
      } else {
        const p = this.place(base);
        if (p.ptr === undefined) {
          this.refuse(
            `it reads a field of the struct value '${owner}', which isn't ported yet; pass it by pointer`,
          );
          return { path: "0", type };
        }
        address = p.ptr!;
      }
      const found = this.field(owner, name);
      if (found === undefined) {
        this.refuse(
          `it reaches the field '${name}' of '${owner}', whose layout isn't known here`,
        );
        return { path: "0", type };
      }
      const [offset, _ft] = found!;
      return {
        ptr: `(((${address}) as usize + ${offset}) as ${pointerTo(type)})`,
        type,
      };
    }
    this.refuse(`it assigns to a C '${kind}', which isn't ported yet`);
    return { path: "0", type };
  }

  read(this: Mut<this>, p: Ref<Place>): string {
    if (p.ptr !== undefined) {
      if (
        p.type.startsWith("FixedArray<") ||
        (/^[A-Za-z_]/.test(p.type) &&
          !SCALAR_TYPES.has(p.type) &&
          !p.type.startsWith("MutPtr<"))
      )
        return this.refuse(
          "it reads a struct or array whole through a pointer, which isn't ported yet",
        );
      return `${p.ptr!}.read()`;
    }
    return p.path ?? "0";
  }

  write(this: Ref<this>, p: Ref<Place>, v: string): string {
    if (p.ptr !== undefined) return `${p.ptr!}.write(${v});`;
    return `${p.path ?? "0"} = ${v};`;
  }

  // `op` applied in C's way to two values of the Fish type `t`.
  arithmetic(
    this: Ref<this>,
    op: string,
    a: string,
    b: string,
    t: string,
  ): string {
    if (UNSIGNED.has(t)) {
      if (op === "+") return `${a}.wrappingAdd(${b})`;
      if (op === "-") return `${a}.wrappingSub(${b})`;
      if (op === "*") return `${a}.wrappingMul(${b})`;
    }
    if (op === "<<" || op === ">>") return `(${a} ${op} (${b} as ${t}))`;
    return `(${a} ${op} ${b})`;
  }

  unary(this: Mut<this>, n: Ref<CNode>): string {
    const op = n.opcode ?? "";
    const inner = child(n, 0);
    if (op === "&") {
      const p = this.place(inner);
      if (p.ptr !== undefined) return p.ptr!;
      if (inner.kind === "DeclRefExpr")
        this.copied.add(inner.referencedDecl?.name ?? "");
      return `mutPtrOf(${p.path ?? "0"})`;
    }
    if (op === "*") {
      const p = this.place(n);
      return this.read(p);
    }
    if (op === "!") return `(${this.condition(inner)} ? 0 : 1)`;
    if (op === "++" || op === "--") {
      const t = this.temp();
      const p = this.place(inner);
      if (n.isPostfix === true) {
        const was = this.read(p);
        this.pre.push(`const ${t} = ${was};`);
        this.pre.push(this.write(p, this.step(t, op, p.type)));
      } else {
        const was = this.read(p);
        this.pre.push(`const ${t} = ${this.step(was, op, p.type)};`);
        this.pre.push(this.write(p, t));
      }
      return t;
    }
    const v = this.value(inner);
    const t = this.typeOfNode(n);
    if (op === "-") return UNSIGNED.has(t) ? `${v}.wrappingNeg()` : `-${v}`;
    if (op === "~") return `~${v}`;
    if (op === "+") return v;
    return this.refuse(
      `it uses the C operator '${op}', which isn't ported yet`,
    );
  }

  // `v` moved one step by `++` or `--`.
  step(this: Ref<this>, v: string, op: string, t: string): string {
    if (t.startsWith("MutPtr<")) return `${v}.offset(${op === "++" ? 1 : -1})`;
    return this.arithmetic(op === "++" ? "+" : "-", v, "1", t);
  }

  binary(this: Mut<this>, n: Ref<CNode>): string {
    const op = n.opcode ?? "";
    if (COMPARISONS.has(op) || op === "&&" || op === "||")
      return `(${this.condition(n)} ? 1 : 0)`;
    if (op === "=") {
      const t = this.temp();
      const v = this.value(child(n, 1));
      this.pre.push(`const ${t} = ${v};`);
      const p = this.place(child(n, 0));
      const written = this.write(p, t);
      this.pre.push(written);
      return t;
    }
    if (op === ",") {
      const first = this.effect(child(n, 0));
      this.pre.push(first);
      return this.value(child(n, 1));
    }
    const a = child(n, 0);
    const b = child(n, 1);
    const ta = this.typeOfNode(a);
    const tb = this.typeOfNode(b);
    const t = this.typeOfNode(n);
    if (ta.startsWith("MutPtr<") && tb.startsWith("MutPtr<")) {
      const [size, _align] = this.layout(
        this.expand(typeText(a)).replace(/ \*$/, ""),
      );
      const l = this.value(a);
      const r = this.value(b);
      return `((((${l}) as usize as i64) - ((${r}) as usize as i64)) / ${size === 0 ? 1 : size})`;
    }
    if (t.startsWith("MutPtr<")) {
      const pointerFirst = ta.startsWith("MutPtr<");
      const p = this.value(pointerFirst ? a : b);
      const i = this.value(pointerFirst ? b : a);
      return `${p}.offset(${op === "-" ? "-" : ""}(${i} as i64))`;
    }
    const l = this.value(a);
    const r = this.value(b);
    return this.arithmetic(op, l, r, t);
  }

  // A compound assignment as a statement: the place read, changed in C's computation type, and
  // written back in its own.
  update(this: Mut<this>, n: Ref<CNode>): string {
    const target = child(n, 0);
    let p = this.place(target);
    if (p.ptr !== undefined && !pure(target)) {
      const t = this.temp();
      this.pre.push(`const ${t} = ${p.ptr!};`);
      p = { ptr: t, type: p.type };
    }
    const op = (n.opcode ?? "").slice(0, -1);
    const rhs = this.value(child(n, 1));
    if (p.type.startsWith("MutPtr<")) {
      const was = this.read(p);
      return this.write(
        p,
        `${was}.offset(${op === "-" ? "-" : ""}(${rhs} as i64))`,
      );
    }
    const computed =
      n.computeLHSType !== undefined
        ? this.fish(n.computeLHSType.qualType)
        : p.type;
    const widened =
      computed === p.type ? this.read(p) : `(${this.read(p)} as ${computed})`;
    const changed = this.arithmetic(op, widened, rhs, computed);
    return this.write(
      p,
      computed === p.type ? changed : `(${changed} as ${p.type})`,
    );
  }

  call(this: Mut<this>, n: Ref<CNode>): string {
    const callee = strip(child(n, 0));
    if (
      callee.kind !== "DeclRefExpr" ||
      callee.referencedDecl?.kind !== "FunctionDecl"
    )
      return this.refuse(
        "it calls through a function pointer, which isn't ported yet",
      );
    const name = callee.referencedDecl!.name ?? "";
    if (!this.defined.has(name) && !this.called.includes(name))
      this.called.push(name);
    let args: string[] = [];
    for (let i: usize = 1; i < count(n); i++)
      args.push(this.value(child(n, i)));
    return `${safe(name)}(${args.join(", ")})`;
  }

  // A statement, appended to `out` at `depth`.
  statement(this: Mut<this>, n: Ref<CNode>): void {
    this.pre = [];
    const made = this.statementText(n);
    for (const line of this.pre) this.lines.push(line);
    this.pre = [];
    if (made !== "") this.lines.push(made);
  }

  // Statements in a block of their own, opened after `head`.
  block(this: Mut<this>, n: Ref<CNode>, head: string): void {
    this.lines.push(head === "" ? "{" : `${head} {`);
    this.body(n);
    this.lines.push("}");
  }

  // The statements of a block, or one statement, inside braces already open.
  body(this: Mut<this>, n: Ref<CNode>): void {
    if (n.kind === "CompoundStmt") {
      if (n.inner !== undefined) for (const s of n.inner!) this.statement(s);
    } else this.statement(n);
  }

  statementText(this: Mut<this>, n: Ref<CNode>): string {
    const kind = n.kind;
    if (kind === "CompoundStmt") {
      this.block(n, "");
      return "";
    }
    if (kind === "NullStmt" || kind === "Null") return "";
    if (kind === "DeclStmt") {
      if (n.inner !== undefined) {
        for (const d of n.inner!) {
          const line = this.declaration(d);
          this.lines.push(line);
        }
      }
      return "";
    }
    if (kind === "ReturnStmt")
      return count(n) === 0 ? "return;" : `return ${this.value(child(n, 0))};`;
    if (kind === "BreakStmt") return "break;";
    if (kind === "ContinueStmt") return "continue;";
    if (kind === "IfStmt") {
      const c = this.condition(child(n, 0));
      this.flush();
      this.block(child(n, 1), `if (${c})`);
      if (n.hasElse === true) {
        // The `else` joins the `if`'s closing brace.
        this.lines.pop();
        this.block(child(n, 2), "} else");
      }
      return "";
    }
    if (kind === "WhileStmt") {
      const c = this.condition(child(n, 0));
      if (this.pre.length === 0) {
        this.block(child(n, 1), `while (${c})`);
      } else {
        this.lines.push("while (true) {");
        this.flush();
        this.lines.push(`if (!(${c})) break;`);
        this.body(child(n, 1));
        this.lines.push("}");
      }
      return "";
    }
    if (kind === "DoStmt") {
      const at = this.lines.length;
      this.block(child(n, 0), "do");
      const c = this.condition(child(n, 1));
      this.lines.pop();
      if (this.pre.length === 0) return `} while (${c});`;
      // The condition's own statements run at the end of each pass, which a `continue` would skip.
      if (continues(child(n, 0)))
        this.refuse(
          "it assigns inside the condition of a 'do...while' that continues, which isn't ported yet",
        );
      this.lines[at] = "while (true) {";
      this.flush();
      this.lines.push(`if (!(${c})) break;`);
      return "}";
    }
    if (kind === "ForStmt") return this.loop(n);
    if (kind === "SwitchStmt") return this.switchOf(n);
    if (kind === "CaseStmt" || kind === "DefaultStmt")
      return this.refuse(
        "it has a 'case' outside a switch's own block, which isn't ported yet",
      );
    if (kind === "LabelStmt" || kind === "GotoStmt")
      return this.refuse("it uses 'goto', which isn't ported yet");
    return this.effect(n);
  }

  // The statements expressions so far needed, put before what comes next.
  flush(this: Mut<this>): void {
    for (const line of this.pre) this.lines.push(line);
    this.pre = [];
  }

  // An expression run for what it does.
  effect(this: Mut<this>, n: Ref<CNode>): string {
    const kind = n.kind;
    if (kind === "ParenExpr") return this.effect(child(n, 0));
    if (kind === "CStyleCastExpr" && n.castKind === "ToVoid")
      return this.effect(child(n, 0));
    if (kind === "BinaryOperator" && n.opcode === "=") {
      const v = this.value(child(n, 1));
      const p = this.place(child(n, 0));
      return this.write(p, v);
    }
    if (kind === "BinaryOperator" && n.opcode === ",") {
      const first = this.effect(child(n, 0));
      this.pre.push(first);
      return this.effect(child(n, 1));
    }
    if (kind === "CompoundAssignOperator") return this.update(n);
    if (kind === "UnaryOperator" && (n.opcode === "++" || n.opcode === "--")) {
      const target = child(n, 0);
      let p = this.place(target);
      if (p.ptr !== undefined && !pure(target)) {
        const t = this.temp();
        this.pre.push(`const ${t} = ${p.ptr!};`);
        p = { ptr: t, type: p.type };
      }
      const was = this.read(p);
      return this.write(p, this.step(was, n.opcode!, p.type));
    }
    const v = this.value(n);
    return kind === "CallExpr" ? `${v};` : `const _ = ${v};`;
  }

  declaration(this: Mut<this>, d: Ref<CNode>): string {
    if (d.kind !== "VarDecl")
      return this.refuse(
        `it declares a C '${d.kind}' inside a function, which isn't ported yet`,
      );
    const name = d.name ?? "";
    if (d.storageClass === "static")
      return this.refuse(
        `it has the static local '${name}', which isn't ported yet`,
      );
    const t = this.fish(typeText(d));
    if (t.startsWith("!")) return this.refuse(t.slice(1));
    this.locals.set(name, t);
    let init = zero(t);
    if (count(d) > 0) {
      const i = child(d, 0);
      if (i.kind === "InitListExpr") {
        const fixed = /^FixedArray<(.*), (\d+)>$/.exec(t);
        if (fixed === null)
          return this.refuse(
            "it initializes a struct with braces, which isn't ported yet",
          );
        let items: string[] = [];
        if (i.inner !== undefined)
          for (const x of i.inner!) items.push(this.value(x));
        const length = Number.parseInt(fixed[2]!) ?? 0;
        while ((items.length as i64) < length) items.push(zero(fixed[1]!));
        init = `[${items.join(", ")}]`;
      } else init = this.value(i);
    }
    return `let ${safe(name)}: ${t} = ${init};`;
  }

  loop(this: Mut<this>, n: Ref<CNode>): string {
    // Clang gives a `for` its parts in order: the start, a condition variable, the condition, the
    // step and the body; one left out is a `Null`.
    const start = child(n, 0);
    let head = "";
    if (start.kind === "DeclStmt") {
      let parts: string[] = [];
      if (start.inner !== undefined)
        for (const d of start.inner!)
          parts.push(this.declaration(d).slice("let ".length as i64, -1));
      head = `let ${parts.join(", ")}`;
      this.flush();
    } else if (start.kind !== "Null") {
      const line = this.effect(start);
      this.lines.push(line);
      this.flush();
    }
    const cond = child(n, 2);
    let c = "";
    let inner: string[] = [];
    if (cond.kind !== "Null") {
      c = this.condition(cond);
      inner = [...this.pre];
      this.pre = [];
    }
    const step = child(n, 3);
    let s = "";
    if (step.kind !== "Null") {
      let parts: string[] = [];
      for (const e of commaParts(step))
        parts.push(this.effect(e).replace(/;$/, ""));
      if (this.pre.length !== 0)
        this.refuse(
          "its 'for' step needs statements of its own, which isn't ported yet",
        );
      this.pre = [];
      s = parts.join(", ");
    }
    if (inner.length === 0) {
      this.block(child(n, 4), `for (${head}; ${c}; ${s})`);
    } else {
      this.lines.push(`for (${head}; ; ${s}) {`);
      for (const line of inner) this.lines.push(line);
      this.lines.push(`if (!(${c})) break;`);
      this.body(child(n, 4));
      this.lines.push("}");
    }
    return "";
  }

  switchOf(this: Mut<this>, n: Ref<CNode>): string {
    const subject = this.value(child(n, count(n) - 2));
    this.flush();
    this.lines.push(`switch (${subject}) {`);
    const body = child(n, count(n) - 1);
    if (body.inner !== undefined) for (const s of body.inner!) this.caseOf(s);
    this.lines.push("}");
    return "";
  }

  // A statement in a switch's block, with the `case` and `default` labels it carries.
  caseOf(this: Mut<this>, s: Ref<CNode>): void {
    if (s.kind === "CaseStmt") {
      const label = child(s, 0);
      const v = label.value;
      const shown = typeof v === "string" ? v : this.value(label);
      this.lines.push(`case ${shown}:`);
      this.caseOf(child(s, count(s) - 1));
    } else if (s.kind === "DefaultStmt") {
      this.lines.push("default:");
      this.caseOf(child(s, 0));
    } else this.statement(s);
  }

  // A function definition, or the reason it is skipped.
  definition(this: Mut<this>, f: Ref<CNode>): void {
    const name = f.name ?? "";
    this.locals = new Map<string, string>();
    this.copied = new Set<string>();
    this.temps = 0;
    this.refused = undefined;
    this.pre = [];
    if (name === "main") {
      this.skipped.push(
        "main: a program's 'main' stays C; port the library and link its tests to it with --compare",
      );
      return;
    }
    if (f.variadic === true) {
      this.skipped.push(
        `${name}: it takes variadic arguments, which aren't ported yet`,
      );
      return;
    }
    const shape = typeText(f);
    const returns = this.fish(shape.slice(0, shape.indexOf("(")).trim());
    let params: [string, string][] = [];
    let body: Ref<CNode> | undefined = undefined;
    if (f.inner !== undefined)
      for (const p of f.inner!) {
        if (p.kind === "ParmVarDecl") {
          const t = this.fish(typeText(p));
          if (t.startsWith("!")) this.refuse(t.slice(1));
          params.push([p.name ?? `a${params.length}`, t]);
          this.locals.set(p.name ?? "", t);
        } else if (p.kind === "CompoundStmt") body = p;
      }
    if (returns.startsWith("!")) this.refuse(returns.slice(1));
    // Parameters the body assigns to or points at become locals of their own.
    assignedIn(body!, this.copied);
    const start = this.lines.length;
    this.block(body!, "");
    const made = this.lines.slice(start as i64);
    while (this.lines.length > start) this.lines.pop();
    if (this.refused !== undefined) {
      this.skipped.push(`${name}: ${this.refused!}`);
      return;
    }
    const exported = f.storageClass === "static" ? "" : "export ";
    const signature = params
      .map(([p, t]) => `${this.copied.has(p) ? `${safe(p)}0` : safe(p)}: ${t}`)
      .join(", ");
    this.lines.push(
      `${exported}function ${safe(name)}(${signature}): ${returns} {`,
    );
    this.lines.push("unsafe {");
    for (const [p, t] of params)
      if (this.copied.has(p))
        this.lines.push(`let ${safe(p)}: ${t} = ${safe(p)}0;`);
    // The body's own braces are dropped: the `unsafe` block holds it.
    for (const line of made.slice(1, -1)) this.lines.push(line);
    this.lines.push("}");
    this.lines.push("}");
    this.lines.push("");
    this.suggest(f, params);
  }

  // The external function a body calls, declared from the prototype the unit has for it.
  external(this: Mut<this>, name: string): string | undefined {
    const f = this.declared.get(name);
    if (f === undefined) return undefined;
    const shape = typeText(f);
    const returns = this.fish(shape.slice(0, shape.indexOf("(")).trim());
    let params: string[] = [];
    if (f.inner !== undefined)
      for (const p of f.inner!) {
        if (p.kind !== "ParmVarDecl") continue;
        params.push(
          `${safe(p.name ?? `a${params.length}`)}: ${this.fish(typeText(p))}`,
        );
      }
    if (f.variadic === true) params.push("...args: CVarArgs");
    const line = `declare function ${safe(name)}(${params.join(", ")}): ${returns};`;
    return line.includes("!") ? undefined : line;
  }

  // What a function's pointer parameters could become in safe Fish, from how its body uses them.
  suggest(
    this: Mut<this>,
    f: Ref<CNode>,
    params: Ref<[string, string][]>,
  ): void {
    const name = f.name ?? "";
    for (const [p, t] of params) {
      if (!t.startsWith("MutPtr<")) continue;
      let uses: Uses = {
        indexed: false,
        nullable: false,
        written: false,
        freed: false,
        kept: false,
        passed: [],
      };
      if (f.inner !== undefined)
        for (const s of f.inner!)
          if (s.kind === "CompoundStmt") usesOf(s, p, uses);
      const pointee = t.slice("MutPtr<".length as i64, -1);
      let why: string[] = [];
      let made = "";
      const owned = uses.freed || uses.kept;
      if (owned) {
        made = pointee;
        why.push(uses.freed ? "frees it" : "keeps it past the call");
      } else {
        const borrow = uses.written ? "Mut" : "Ref";
        made = uses.indexed
          ? `${borrow}<${pointee}[]>`
          : `${borrow}<${pointee}>`;
        why.push(uses.indexed ? "indexes it" : "reaches one value through it");
        why.push(uses.written ? "writes through it" : "only reads through it");
      }
      if (uses.nullable) {
        made = `Option<${made}>`;
        why.push("tests it for NULL");
      }
      made = owned ? `an owned '${made}'` : `'${made}'`;
      if (uses.passed.length > 0)
        why.push(`passes it to ${uses.passed.map((c) => `'${c}'`).join(", ")}`);
      const last = why.pop()!;
      this.suggestions.push(
        `${name}(${p}): ${made}, since it ${why.length > 0 ? `${why.join(", ")} and ` : ""}${last}`,
      );
    }
    const returns = this.fish(
      typeText(f).slice(0, typeText(f).indexOf("(")).trim(),
    );
    if (returns.startsWith("MutPtr<") && allocates(f))
      this.suggestions.push(
        `${name}(): returns an owned '${returns.slice("MutPtr<".length as i64, -1)}', since what it returns came from an allocator`,
      );
  }
}

const SCALAR_TYPES = new Set<string>([
  "i8",
  "i16",
  "i32",
  "i64",
  "i128",
  "u8",
  "u16",
  "u32",
  "u64",
  "u128",
  "usize",
  "f32",
  "f64",
  "boolean",
]);

function roundUp(n: i64, to: i64): i64 {
  return ((n + to - 1) / to) * to;
}

function typeText(n: Ref<CNode>): string {
  return n.type !== undefined ? n.type.qualType : "";
}

function count(n: Ref<CNode>): usize {
  return n.inner !== undefined ? n.inner.length : 0;
}

function child(n: Ref<CNode>, i: usize): Ref<CNode> {
  return n.inner![i]!;
}

// A name Fish can take.
function safe(name: string): string {
  return RESERVED.has(name) ? `${name}_` : name;
}

function pointerTo(t: string): string {
  return `MutPtr<${t}>`;
}

// The zero C leaves an uninitialized local as, which Fish needs a value for.
function zero(t: string): string {
  if (t === "boolean") return "false";
  if (t.startsWith("MutPtr<"))
    return `nullPtr<${t.slice("MutPtr<".length as i64, -1)}>()`;
  const fixed = /^FixedArray<(.*), (\d+)>$/.exec(t);
  if (fixed !== null)
    return `FixedArray.filled<${fixed[1]!}, ${fixed[2]!}>(${zero(fixed[1]!)})`;
  return "0";
}

// An expression without the conversions and parentheses around it.
function strip(n: Ref<CNode>): Ref<CNode> {
  if (
    (n.kind === "ImplicitCastExpr" ||
      n.kind === "ParenExpr" ||
      n.kind === "CStyleCastExpr") &&
    count(n) > 0
  )
    return strip(child(n, 0));
  return n;
}

// Whether a loop body has a `continue` of its own, outside any loop inside it.
function continues(n: Ref<CNode>): boolean {
  if (n.kind === "ContinueStmt") return true;
  if (n.kind === "ForStmt" || n.kind === "WhileStmt" || n.kind === "DoStmt")
    return false;
  if (n.inner !== undefined)
    for (const c of n.inner!) if (continues(c)) return true;
  return false;
}

// Whether evaluating an lvalue twice does what evaluating it once does: no calls, assignments or steps.
function pure(n: Ref<CNode>): boolean {
  if (n.kind === "CallExpr" || n.kind === "CompoundAssignOperator")
    return false;
  if (n.kind === "BinaryOperator" && n.opcode === "=") return false;
  if (n.kind === "UnaryOperator" && (n.opcode === "++" || n.opcode === "--"))
    return false;
  if (n.inner !== undefined)
    for (const c of n.inner!) if (!pure(c)) return false;
  return true;
}

// The expressions a comma operator joins, in order.
function commaParts(n: Ref<CNode>): CNode[] {
  if (n.kind === "BinaryOperator" && n.opcode === ",")
    return [...commaParts(child(n, 0)), ...commaParts(child(n, 1))];
  return [{ ...n }];
}

// The names a body assigns to, steps or takes the address of.
function assignedIn(n: Ref<CNode>, out: Mut<Set<string>>): void {
  const target =
    (n.kind === "BinaryOperator" && n.opcode === "=") ||
    n.kind === "CompoundAssignOperator" ||
    (n.kind === "UnaryOperator" &&
      (n.opcode === "++" || n.opcode === "--" || n.opcode === "&"));
  if (target && count(n) > 0) {
    const t = strip(child(n, 0));
    if (t.kind === "DeclRefExpr" && t.referencedDecl?.kind === "ParmVarDecl")
      out.add(t.referencedDecl!.name ?? "");
  }
  if (n.inner !== undefined) for (const c of n.inner!) assignedIn(c, out);
}

// The parameter or variable an lvalue is reached through, when a pointer leads to it.
function rootOf(n: Ref<CNode>, p: string): boolean {
  const s = strip(n);
  if (s.kind === "MemberExpr")
    return s.isArrow === true ? names(child(s, 0), p) : rootOf(child(s, 0), p);
  if (s.kind === "UnaryOperator" && s.opcode === "*")
    return names(child(s, 0), p);
  if (s.kind === "ArraySubscriptExpr")
    return names(child(s, 0), p) || names(child(s, 1), p);
  return false;
}

// Whether `n` names the parameter `p`, or any parameter or variable when `p` is empty.
function names(n: Ref<CNode>, p: string): boolean {
  const s = strip(n);
  if (s.kind !== "DeclRefExpr") return false;
  const declared = s.referencedDecl?.kind ?? "";
  if (p === "") return declared === "ParmVarDecl" || declared === "VarDecl";
  return declared === "ParmVarDecl" && s.referencedDecl!.name === p;
}

function usesOf(n: Ref<CNode>, p: string, uses: Mut<Uses>): void {
  const kind = n.kind;
  if (
    kind === "ArraySubscriptExpr" &&
    (names(child(n, 0), p) || names(child(n, 1), p))
  )
    uses.indexed = true;
  if (
    kind === "BinaryOperator" &&
    (n.opcode === "+" || n.opcode === "-") &&
    (names(child(n, 0), p) || names(child(n, 1), p))
  )
    uses.indexed = true;
  if (
    kind === "UnaryOperator" &&
    (n.opcode === "++" || n.opcode === "--") &&
    names(child(n, 0), p)
  )
    uses.indexed = true;
  if (kind === "BinaryOperator" && (n.opcode === "==" || n.opcode === "!=")) {
    const a = child(n, 0);
    const b = child(n, 1);
    if ((names(a, p) && nullish(b)) || (names(b, p) && nullish(a)))
      uses.nullable = true;
  }
  if (kind === "UnaryOperator" && n.opcode === "!" && names(child(n, 0), p))
    uses.nullable = true;
  if (
    (kind === "IfStmt" ||
      kind === "WhileStmt" ||
      kind === "ConditionalOperator") &&
    names(child(n, 0), p)
  )
    uses.nullable = true;
  if (
    kind === "BinaryOperator" &&
    (n.opcode === "&&" || n.opcode === "||") &&
    (names(child(n, 0), p) || names(child(n, 1), p))
  )
    uses.nullable = true;
  const writes =
    (kind === "BinaryOperator" && n.opcode === "=") ||
    kind === "CompoundAssignOperator" ||
    (kind === "UnaryOperator" && (n.opcode === "++" || n.opcode === "--"));
  if (writes && rootOf(child(n, 0), p)) uses.written = true;
  // Stored where a pointer leads, or returned, it outlives the call.
  if (
    kind === "BinaryOperator" &&
    n.opcode === "=" &&
    names(child(n, 1), p) &&
    rootOf(child(n, 0), "")
  )
    uses.kept = true;
  if (kind === "ReturnStmt" && count(n) > 0 && names(child(n, 0), p))
    uses.kept = true;
  if (kind === "CallExpr") {
    const callee = strip(child(n, 0));
    const name = callee.referencedDecl?.name ?? "";
    for (let i: usize = 1; i < count(n); i++) {
      if (!names(child(n, i), p)) continue;
      if (name === "free") uses.freed = true;
      else if (!uses.passed.includes(name)) uses.passed.push(name);
    }
  }
  if (n.inner !== undefined) for (const c of n.inner!) usesOf(c, p, uses);
}

// NULL, or a literal 0, as a pointer.
function nullish(n: Ref<CNode>): boolean {
  const s = strip(n);
  if (s.kind !== "IntegerLiteral") return false;
  const v = s.value;
  return v === "0" || v === 0;
}

// Whether a function returns what an allocator gave: a call to one, or a local one was stored in.
function allocates(f: Ref<CNode>): boolean {
  let fromAllocator = new Set<string>();
  let returned: string[] = [];
  let direct = false;
  allocations(f, fromAllocator, returned);
  for (const r of returned) {
    if (r === "") direct = true;
    else if (fromAllocator.has(r)) direct = true;
  }
  return direct;
}

function allocationCall(n: Ref<CNode>): boolean {
  const s = strip(n);
  return (
    s.kind === "CallExpr" &&
    ALLOCATORS.has(strip(child(s, 0)).referencedDecl?.name ?? "")
  );
}

// The locals an allocator's result is stored in, and what each `return` gives: a local's name, or
// `""` for an allocator's call itself.
function allocations(
  n: Ref<CNode>,
  stored: Mut<Set<string>>,
  returned: Mut<string[]>,
): void {
  if (n.kind === "VarDecl" && count(n) > 0 && allocationCall(child(n, 0)))
    stored.add(n.name ?? "");
  if (
    n.kind === "BinaryOperator" &&
    n.opcode === "=" &&
    allocationCall(child(n, 1))
  ) {
    const t = strip(child(n, 0));
    if (t.kind === "DeclRefExpr") stored.add(t.referencedDecl?.name ?? "");
  }
  if (n.kind === "ReturnStmt" && count(n) > 0) {
    const r = child(n, 0);
    if (allocationCall(r)) returned.push("");
    else {
      const s = strip(r);
      if (s.kind === "DeclRefExpr") returned.push(s.referencedDecl?.name ?? "");
    }
  }
  if (n.inner !== undefined)
    for (const c of n.inner!) allocations(c, stored, returned);
}

// The port of the C file `file`, from clang's JSON AST of it, `ast`.
/** @throws {JsonError} */
export function portC(ast: string, file: string, charSigned: boolean): CPort {
  let unit = parseUnit(ast);
  let decls: CNode[] = [];
  if (unit.inner !== undefined) decls = unit.inner!;
  const files = filesOf(decls);
  const own = resolve(file);
  let t = new Translator(charSigned);
  for (let i: usize = 0; i < decls.length; i++) {
    const d: Ref<CNode> = decls[i]!;
    if (
      d.kind === "TypedefDecl" &&
      d.name !== undefined &&
      d.type !== undefined
    ) {
      const desugared = d.type.desugaredQualType;
      t.typedefs.set(
        d.name!,
        desugared !== undefined && desugared !== d.name
          ? desugared!
          : d.type.qualType,
      );
    }
    if (
      d.kind === "RecordDecl" &&
      d.tagUsed === "struct" &&
      d.completeDefinition === true
    ) {
      const named = d.name !== undefined && d.name !== "";
      const after =
        i + 1 < decls.length && decls[i + 1]!.kind === "TypedefDecl"
          ? decls[i + 1]!.name
          : undefined;
      const key = named
        ? `struct ${d.name!}`
        : after !== undefined
          ? `struct ${after!}`
          : "";
      if (key !== "") t.structs.set(key, { ...d });
    }
    if (d.kind === "FunctionDecl" && d.name !== undefined) {
      const ownFile = files[i]! !== "" && resolve(files[i]!) === own;
      const hasBody =
        d.inner !== undefined &&
        d.inner!.some((c) => c.kind === "CompoundStmt");
      if (hasBody && ownFile) t.defined.add(d.name!);
      else if (!t.declared.has(d.name!)) t.declared.set(d.name!, { ...d });
    }
    if (
      d.kind === "EnumDecl" &&
      files[i]! !== "" &&
      resolve(files[i]!) === own
    ) {
      let next = 0;
      if (d.inner !== undefined)
        for (const m of d.inner!) {
          if (m.kind !== "EnumConstantDecl") continue;
          let value = next;
          if (m.inner !== undefined)
            for (const c of m.inner!) {
              const v = c.value;
              if (c.kind === "ConstantExpr" && typeof v === "string")
                value = Number.parseInt(v) ?? 0;
            }
          t.enums.push(`const ${safe(m.name ?? "")}: i32 = ${value};`);
          next = value + 1;
        }
    }
  }
  for (let i: usize = 0; i < decls.length; i++) {
    const d: Ref<CNode> = decls[i]!;
    if (files[i]! === "" || resolve(files[i]!) !== own) continue;
    if (
      d.kind === "FunctionDecl" &&
      d.inner !== undefined &&
      d.inner!.some((c) => c.kind === "CompoundStmt")
    )
      t.definition(d);
    else if (d.kind === "VarDecl")
      t.skipped.push(`${d.name ?? ""}: C global variables aren't ported yet`);
  }
  let out: string[] = [
    `// Ported by 'fishc port --from-c' from ${file}: unsafe Fish keeping the C ABI.`,
    "",
  ];
  let externs: string[] = [];
  for (const name of t.called.clone()) {
    const line = t.external(name);
    if (line !== undefined) externs.push(line);
  }
  for (const line of externs) out.push(line);
  if (externs.length > 0) out.push("");
  for (const c of t.classes) out.push(`@c\nclass ${c} {}\n`);
  for (const e of t.enums) out.push(e);
  if (t.enums.length > 0) out.push("");
  out.push(indent(t.lines));
  return {
    source: out.join("\n"),
    skipped: [...t.skipped],
    suggestions: [...t.suggestions],
  };
}

// The lines with two spaces of indentation per open brace.
function indent(lines: Ref<string[]>): string {
  let depth = 0;
  let out: string[] = [];
  for (const line of lines) {
    if (line.startsWith("}")) depth--;
    const inCase = line.startsWith("case ") || line === "default:";
    out.push(
      line === ""
        ? ""
        : `${"  ".repeat(Math.max(0, inCase ? depth - 1 : depth) as usize)}${line}`,
    );
    if (line.endsWith("{")) depth++;
  }
  return out.join("\n");
}

// Reads `file` through clang and ports it.
/** @throws {Error | IoError | JsonError} */
export function portCFile(file: string, cc: string, args: string[]): CPort {
  if (!existsSync(file)) throw new Error(`can't find '${file}'`);
  const run = spawnSync(cc, [
    "-x",
    "c",
    "-fsyntax-only",
    "-Xclang",
    "-ast-dump=json",
    ...args,
    file,
  ]);
  if (run.status !== 0)
    throw new Error(
      `${cc} couldn't read '${file}':\n${new TextDecoder().decode(run.stderr)}`,
    );
  const signed = !(process.platform === "linux" && process.arch === "arm64");
  return portC(new TextDecoder().decode(run.stdout), file, signed);
}

// The C file's own tests, `test`, linked once to the C library and once to its port, both run and
// compared: 0 when they match, 1 when they differ, 2 when either can't be built.
/** @throws {IoError} */
export function compareC(
  lib: string,
  test: string,
  port: Ref<CPort>,
  cc: string,
  args: string[],
): i64 {
  if (!existsSync(test)) {
    console.error(`fishc port: can't find '${test}'`);
    return 2;
  }
  const dir = mkdtempSync(join(tmpdir(), "fishc-portc-"));
  try {
    const source = join(dir, "port.fsh");
    writeFileSync(source, port.source);
    const original = join(dir, "original");
    const ported = join(dir, "port");
    const library = join(dir, "libport.a");
    const steps: [string, string[]][] = [
      ["the C build", [cc, ...args, "-o", original, lib, test]],
      [
        "the port",
        [process.execPath, "build", source, "--lib=static", "-o", library],
      ],
      [
        "the tests against the port",
        [cc, ...args, "-o", ported, test, library, "-lm", "-pthread"],
      ],
    ];
    for (const [what, command] of steps) {
      const built = Bun.spawnSync(command.clone(), {
        stdout: "inherit",
        stderr: "inherit",
      });
      if (built.exitCode !== 0) {
        console.error(`fishc port: ${what} didn't build`);
        return 2;
      }
    }
    const none: u8[] = [];
    const result = comparison(
      outcomeOf([original], none.clone()),
      outcomeOf([ported], none),
    );
    process.stdout.write(result.report);
    return result.same ? 0 : 1;
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}

// What a port prints beside its source: the functions left out, then the suggestions.
export function portNotes(port: Ref<CPort>): string[] {
  let out: string[] = [];
  for (const s of port.skipped) out.push(`skipped ${s}`);
  for (const s of port.suggestions) out.push(`suggest ${s}`);
  return out;
}
