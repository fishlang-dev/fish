// The names a file writes that a check keeps nothing of, read from its text alone: types, labels,
// functions, classes and enums named as values, members of enums and namespaces, and the keys of
// objects. What each variable is comes from the check, not from here.
import { CompileError } from "./diag.fsh";
import type { Token } from "./lexer.fsh";
import {
  parseWithComments,
  type ClassMember,
  type Expr,
  type Pattern,
  type PropertyName,
  type Stmt,
  type TypeMember,
} from "./parser.fsh";
import { typeParamsOf } from "./scoping.fsh";
import { forEachChild, type AnyNode } from "./walk.fsh";

export type Space = "type" | "value" | "label" | "param" | "variable";
// A name where it is written, by the program's offsets, under the names of `path` for a dotted one.
export type Written = { name: string; start: usize; path?: string[] };
// A name's use, read as `space` says from `from`, where its first name is.
export type Mention = Written & { space: Space; from: usize };
// A name the text from `from` to `to` sees: a type, class, enum, function, namespace or label. A
// variable is noted so nothing here takes its name for something further out.
export type Scoped = Written & { from: usize; to: usize; space: Space };

export class Mentions {
  // Each by its name.
  scoped: Map<string, Scoped[]> = new Map<string, Scoped[]>();
  mentions: Mention[] = [];
  // Each member of an enum, a namespace or an interface, by where its owner's name starts.
  // By the member's name.
  members: Map<string, [usize, Written][]> = new Map<
    string,
    [usize, Written][]
  >();
  // Two declarations of one thing: a function's or a method's overloads, a getter and its setter,
  // and an interface written in parts.
  twins: [usize, usize][] = [];
  // Where each member of an interface starts.
  wanted: usize[] = [];
  // Members of an object type, and an object literal's.
  others: usize[] = [];
  keys: usize[] = [];
  // Where a shorthand property or a pattern's, as in `{ x }`, starts.
  shorthands: usize[] = [];
  // Each interface and enum by where its name starts, with what it extends.
  owners: [Written, string[]][] = [];
  // Where each `import * as name` declares its name, with the file's base and the module's path.
  modules: [usize, usize, string][] = [];
  // Where a pattern's `key: value` starts, by where the value does.
  props: Map<usize, usize> = new Map<usize, usize>();
  // Where each value spread into an object literal ends, by where it starts.
  spreads: Map<usize, usize> = new Map<usize, usize>();
  // Each name a type makes optional, or a string gives where it names a property: in `"x" in v`,
  // `v["x"]` and a type such as `Pick<T, "x">`.
  spelled: string[] = [];
  // Each member a value is read for, by where the value ends, `from` where it starts.
  reads: Map<usize, Mention[]> = new Map<usize, Mention[]>();
  // Where each property an object pattern names, and each one's `...rest`, starts.
  keyed: Set<usize> = new Set<usize>();
  rests: Set<usize> = new Set<usize>();
  // The names a file gives what it imports.
  aliases: usize[] = [];
  // The declarations a file exports.
  exports: usize[] = [];
  // Where the interface or enum the check calls each name is declared.
  lowered: Map<string, usize>;
  private base: usize = 0;
  private exported: boolean = false;
  private tokens: Token[] = [];
  // The bodies of each namespace, which share its members, by its path.
  private spaces: Map<string, { start: usize; bodies: [usize, usize][] }> =
    new Map<string, { start: usize; bodies: [usize, usize][] }>();
  // The names the file exports in lists.
  private listed: string[] = [];
  private spaced: [string, Written, Space][] = [];

  constructor(lowered: Map<string, usize>) {
    this.lowered = lowered;
  }

  // Reads the file at `base`, whose text is `src`.
  /** @throws {CompileError} */
  file(this: Mut<this>, base: usize, src: string): void {
    const { program, tokens } = parseWithComments(src, { last: 0 }, true);
    this.base = base;
    this.tokens = tokens;
    for (const s of program)
      this.visit({ of: "stmt", node: s }, 0, src.length + 1, "");
    let seen: Scoped[] = [];
    for (const [path, w, space] of this.spaced)
      for (const [from, to] of this.spaces.get(path)?.bodies ?? [])
        seen.push({ ...w, from: base + from, to: base + to, space });
    while (seen.length > 0) this.sees(seen.pop()!);
    for (const name of this.listed)
      for (const s of this.scoped.get(name) ?? [])
        if (s.from === base) this.exports.push(s.start);
    this.listed = [];
    this.spaces.clear();
    this.spaced = [];
    // The parser reads a closing tag, as `</Card>`, with its opening one.
    for (let i: usize = 2; i < this.tokens.length; i++) {
      const t: Ref<Token> = this.tokens[i]!;
      if (
        t.kind === "ident" &&
        this.tokens[i - 1]!.text === "/" &&
        this.tokens[i - 2]!.text === "<"
      )
        this.dotted(t.text, t.start, t.end, "value");
    }
    this.tokens = [];
  }

  private sees(this: Mut<this>, s: Scoped): void {
    if (!this.scoped.has(s.name)) this.scoped.set(s.name.clone(), []);
    this.scoped.get(s.name)!.push(s);
  }

  private member(this: Mut<this>, owner: usize, w: Written): void {
    if (!this.members.has(w.name)) this.members.set(w.name.clone(), []);
    this.members.get(w.name)!.push([owner, w]);
  }

  // The first token at or after `from`, by its place among the tokens.
  private tokenFrom(from: usize): usize {
    let low: usize = 0;
    let high = this.tokens.length;
    while (low < high) {
      const mid = (low + high) / 2;
      if (this.tokens[mid]!.start < from) low = mid + 1;
      else high = mid;
    }
    return low;
  }

  // Where `name` is first written as a name from `from` to `to`; a member's, `keyed`, is followed by
  // what shows it isn't a modifier, as the first `get` in `get get()` is.
  private find(
    name: string,
    from: usize,
    to: usize,
    keyed = false,
  ): usize | undefined {
    for (let i = this.tokenFrom(from); i < this.tokens.length; i++) {
      const t: Ref<Token> = this.tokens[i]!;
      if (t.start >= to) return undefined;
      if ((t.kind !== "ident" && t.kind !== "private") || t.text !== name)
        continue;
      if (!keyed || i + 1 >= this.tokens.length) return t.start;
      const after: Ref<Token> = this.tokens[i + 1]!;
      if (
        after.newlineBefore ||
        ["(", "<", ":", "=", ";", ",", "?", "!", "}"].includes(after.text)
      )
        return t.start;
    }
    return undefined;
  }

  private scope(
    this: Mut<this>,
    name: string,
    at: usize | undefined,
    from: usize,
    to: usize,
    space: Space,
  ): void {
    if (at !== undefined)
      this.sees({
        name,
        start: this.base + at!,
        from: this.base + from,
        to: this.base + to,
        space,
      });
  }

  // The names of `a.b.c`, written from `from`.
  private dotted(
    this: Mut<this>,
    name: string,
    from: usize,
    to: usize,
    space: Space,
  ): void {
    const parts = name.split(".");
    let at = from;
    let first: usize | undefined = undefined;
    for (let i: usize = 0; i < parts.length; i++) {
      // JSDoc's `@throws {E}` writes a type in a comment, which has no tokens.
      const start =
        this.find(parts[i]!, at, to) ??
        (i === 0 && to === from + name.length ? from : undefined);
      if (start === undefined) return;
      at = start! + parts[i]!.length;
      if (first === undefined) first = start!;
      let m: Mention = {
        name: parts[i]!,
        start: this.base + start!,
        from: this.base + first!,
        space,
      };
      if (i > 0) m.path = parts.slice(0, i as i64);
      this.mentions.push(m);
    }
  }

  private under(this: Mut<this>, n: AnyNode, from: usize, to: usize): void {
    forEachChild(n, (c) => {
      this.visit(c, from, to, undefined);
    });
  }

  // Everything under `n`, whose declarations the text from `from` to `to` sees; `space` is the
  // namespace it is right in, "" for the file itself.
  private visit(
    this: Mut<this>,
    n: AnyNode,
    from: usize,
    to: usize,
    space: string | undefined,
  ): void {
    let lo = from;
    let hi = to;
    if (n.of === "stmts") {
      if (n.node.length === 0) return;
      lo = n.node[0]!.start;
      hi = n.node[n.node.length - 1]!.end + 1;
    }
    const params = typeParamsOf(n);
    if (params !== undefined)
      for (const p of params!) {
        lo = this.startOf(n, lo);
        hi = this.endOf(n, hi);
        this.scope(p.name, this.find(p.name, p.start, p.end), lo, hi, "type");
      }
    switch (n.of) {
      case "stmt":
        this.statement(n.node, lo, hi, from, to, space);
        return;
      case "expr":
        this.expression(n.node, lo, hi);
        return;
      case "pattern":
        this.pattern(n.node, lo, hi);
        return;
      case "typeNode": {
        const t = n.node;
        if (t.kind === "ref") this.dotted(t.name, t.start, t.end, "type");
        if (t.kind === "literal" && t.value.kind === "string")
          this.spelled.push(t.value.value);
        if (t.kind === "infer")
          this.scope(
            t.name,
            this.find(t.name, t.start + "infer".length, t.end),
            from,
            to,
            "type",
          );
        if (t.kind === "mapped")
          this.scope(
            t.name,
            this.find(t.name, t.start, t.end),
            t.start,
            t.end,
            "type",
          );
        if (t.kind === "predicate")
          this.dotted(
            t.name,
            t.start + (t.asserts ? "asserts".length : 0),
            t.end,
            "param",
          );
        const own = t.kind === "function" || t.kind === "conditional";
        this.under(n, own ? t.start : lo, own ? t.end : hi);
        return;
      }
      case "param": {
        this.under(n, lo, hi);
        return;
      }
      case "typeMember":
        this.typeMember(n.node);
        lo = this.startOf(n, lo);
        hi = this.endOf(n, hi);
        this.under(n, lo, hi);
        return;
      case "tupleElement":
        if (n.node.name !== undefined)
          this.other(this.find(n.node.name!, n.node.start, n.node.end));
        this.under(n, lo, hi);
        return;
      case "objectProp": {
        const p = n.node;
        if (p.kind === "spread")
          this.spreads.set(this.base + p.value.start, this.base + p.value.end);
        else if (p.kind === "shorthand") {
          this.keys.push(this.base + p.start);
          this.shorthands.push(this.base + p.start);
          this.mentions.push({
            name: p.name,
            start: this.base + p.start,
            from: this.base + p.start,
            space: "value",
          });
        } else {
          const key: Ref<PropertyName> = p.key;
          if (typeof key === "string")
            this.keys.push(
              this.base + (this.find(key, p.start, p.end, true) ?? p.start),
            );
        }
        const own = p.kind === "method" || p.kind === "get" || p.kind === "set";
        this.under(n, own ? p.start : lo, own ? p.end : hi);
        return;
      }
      case "classMember": {
        const own = n.node.kind !== "field";
        if (own) {
          lo = n.node.start;
          hi = n.node.end;
        }
        this.under(n, lo, hi);
        return;
      }
      default:
        this.under(n, lo, hi);
        return;
    }
  }

  private startOf(n: Ref<AnyNode>, or: usize): usize {
    if (n.of === "stmt") return n.node.start;
    if (n.of === "expr") return n.node.start;
    if (n.of === "typeNode") return n.node.start;
    if (n.of === "typeMember") return n.node.start;
    if (n.of === "classMember") return n.node.start;
    if (n.of === "objectProp") return n.node.start;
    return or;
  }

  private endOf(n: Ref<AnyNode>, or: usize): usize {
    if (n.of === "stmt") return n.node.end;
    if (n.of === "expr") return n.node.end;
    if (n.of === "typeNode") return n.node.end;
    if (n.of === "typeMember") return n.node.end;
    if (n.of === "classMember") return n.node.end;
    if (n.of === "objectProp") return n.node.end;
    return or;
  }

  private other(this: Mut<this>, at: usize | undefined): void {
    if (at !== undefined) this.others.push(this.base + at!);
  }

  // A declaration `word` starts, seen where its block is; right in a namespace, wherever that is.
  private declare(
    this: Mut<this>,
    s: Ref<Stmt>,
    word: string,
    name: string,
    from: usize,
    to: usize,
    space: string | undefined,
  ): usize | undefined {
    const at = this.find(
      name,
      (this.find(word, s.start, s.end) ?? s.start) + word.length,
      s.end,
    );
    if (at === undefined) return undefined;
    const start = this.base + at!;
    for (const s of this.scoped.get(name) ?? [])
      if (
        s.space === "type" &&
        s.from === this.base + from &&
        s.to === this.base + to
      )
        this.twins.push([s.start, start]);
    this.put(name, at!, from, to, space);
    return this.base + at!;
  }

  // Notes a declaration's name at `at`: seen where its block is, and an exported one of a namespace
  // in each of the namespace's blocks.
  private put(
    this: Mut<this>,
    name: string,
    at: usize,
    from: usize,
    to: usize,
    space: string | undefined,
  ): void {
    if (space === "" && this.exported) this.exports.push(this.base + at);
    if (space !== undefined && space !== "" && this.exported)
      this.spacedMember(space!, name, at, "type");
    else this.scope(name, at, from, to, "type");
  }

  // The members a class itself writes, by name: every one, and each that shares another's.
  private classMembers(this: Mut<this>, members: Ref<ClassMember[]>): void {
    let first = new Map<string, usize>();
    for (const m of members) {
      if (
        m.kind !== "field" &&
        m.kind !== "method" &&
        m.kind !== "get" &&
        m.kind !== "set"
      )
        continue;
      const name: Ref<PropertyName> = m.name;
      if (typeof name !== "string") continue;
      const at = this.find(name, m.start, m.end + 1, true);
      if (at === undefined) continue;
      const start = this.base + at!;
      this.member(0, { name: name.clone(), start });
      const key = m.modifiers.includes("static") ? `static ${name}` : name;
      const had = first.get(key);
      if (had !== undefined) this.twins.push([had!, start]);
      else first.set(key.clone(), start);
    }
  }

  private spacedMember(
    this: Mut<this>,
    space: string,
    name: string,
    at: usize,
    as: Space,
  ): void {
    const w: Written = { name, start: this.base + at };
    this.member(this.spaces.get(space)!.start, { ...w });
    this.spaced.push([space, w, as]);
  }

  private statement(
    this: Mut<this>,
    s: Ref<Stmt>,
    lo: usize,
    hi: usize,
    from: usize,
    to: usize,
    space: string | undefined,
  ): void {
    const n: AnyNode = { of: "stmt", node: s };
    switch (s.kind) {
      case "export":
        this.exported = true;
        this.visit({ of: "stmt", node: s.body }, from, to, space);
        this.exported = false;
        return;
      case "declare":
        // Its name is the one another language gave it.
        if (s.body.kind === "function") {
          const at = this.find(s.body.name, s.body.start, s.body.end);
          if (at !== undefined) this.others.push(this.base + at!);
        }
        this.visit({ of: "stmt", node: s.body }, from, to, space);
        return;
      case "exportDefault": {
        const d: Ref<Stmt | undefined> = s.declaration;
        this.exported = true;
        if (d !== undefined)
          this.visit({ of: "stmt", node: d! }, from, to, space);
        this.exported = false;
        if (s.value !== undefined)
          this.visit({ of: "expr", node: s.value! }, from, to, undefined);
        return;
      }
      case "function":
        this.declare(s, "function", s.name, from, to, space);
        this.under(n, s.start, s.end);
        return;
      case "class":
        if (s.name !== undefined)
          this.declare(s, "class", s.name!, from, to, space);
        this.classMembers(s.members);
        this.under(n, lo, hi);
        return;
      case "enum": {
        const at = this.declare(s, "enum", s.name, from, to, space);
        if (at !== undefined)
          this.owners.push([{ name: s.name, start: at! }, []]);
        for (const m of s.members) {
          const start = this.find(m.name, m.start, m.end + 1, true);
          if (start === undefined || at === undefined) continue;
          this.member(at!, { name: m.name, start: this.base + start! });
          // A member's value may read those before it by their names alone.
          this.scope(m.name, start, s.start, s.end, "value");
        }
        this.under(n, lo, hi);
        return;
      }
      case "typeAlias": {
        const at = this.declare(s, "type", s.name, from, to, space);
        // An object type with a method in it is an interface.
        if (
          at !== undefined &&
          s.type.kind === "object" &&
          s.type.members.some((m) => m.kind === "method")
        )
          this.interfaceOf(at!, s.name, [], s.type.members);
        this.under(n, lo, hi);
        return;
      }
      case "interface": {
        const at = this.declare(s, "interface", s.name, from, to, space);
        let bases: string[] = [];
        for (const b of s.extends) if (b.kind === "ref") bases.push(b.name);
        if (at !== undefined) this.interfaceOf(at!, s.name, bases, s.members);
        this.under(n, lo, hi);
        return;
      }
      case "namespace": {
        const body: Ref<Stmt[] | undefined> = s.body;
        if (s.quoted || s.global || body === undefined) return;
        let path = space ?? "";
        let at = s.start + "namespace".length;
        for (const part of s.name.split(".")) {
          const start = this.find(part, at, s.end) ?? s.start;
          at = start + part.length;
          const inner = path === "" ? part : `${path}.${part}`;
          if (!this.spaces.has(inner)) {
            this.spaces.set(inner, { start: this.base + start, bodies: [] });
            this.put(part, start, from, to, path);
          } else this.dotted(part, start, start + part.length, "type");
          this.spaces.get(inner)!.bodies.push([s.start, s.end]);
          path = inner;
          // `namespace A.B` gives A its B as an export does.
          this.exported = true;
        }
        this.exported = false;
        for (const b of body!)
          this.visit({ of: "stmt", node: b }, s.start, s.end, path);
        return;
      }
      case "let":
        for (const d of s.declarations) {
          const target: Ref<Pattern> = d.target;
          if (space !== undefined && target.kind === "ident") {
            // A file's own constant is a name like a function's.
            this.put(target.name, target.start, from, to, space);
          } else this.pattern(target, from, to);
          if (d.type !== undefined)
            this.visit({ of: "typeNode", node: d.type! }, lo, hi, undefined);
          if (d.init !== undefined)
            this.visit({ of: "expr", node: d.init! }, lo, hi, undefined);
        }
        return;
      case "import":
        for (const p of s.named ?? [])
          if (p.alias !== undefined) {
            const at = p.end - p.alias!.length;
            this.scope(p.alias!, at, 0, to, "type");
            this.aliases.push(this.base + at);
          }
        if (s.default !== undefined) {
          const at = this.find(s.default!, s.start, s.end);
          this.scope(s.default!, at, 0, to, "type");
          if (at !== undefined) this.aliases.push(this.base + at!);
        }
        if (s.namespace !== undefined) {
          const at = this.find(s.namespace!, s.start, s.end);
          this.scope(s.namespace!, at, 0, to, "type");
          if (at !== undefined)
            this.modules.push([this.base + at!, this.base, s.module]);
        }
        return;
      case "exportNamed":
        for (const p of s.specifiers) {
          if (s.module === undefined)
            this.dotted(p.name, p.start, p.end, "value");
          if (p.alias !== undefined)
            this.exports.push(this.base + p.end - p.alias!.length);
          this.listed.push(p.name);
        }
        return;
      case "labeled":
        this.scope(s.label, s.start, s.start, s.end, "label");
        this.under(n, lo, hi);
        return;
      case "break":
      case "continue":
        if (s.label !== undefined)
          this.dotted(s.label!, s.start + s.kind.length, s.end + 1, "label");
        return;
      case "for":
      case "forIn":
      case "forOf":
        this.under(n, s.start, s.end);
        return;
      default:
        this.under(n, lo, hi);
        return;
    }
  }

  private interfaceOf(
    this: Mut<this>,
    at: usize,
    name: string,
    bases: string[],
    members: Ref<TypeMember[]>,
  ): void {
    this.owners.push([{ name, start: at }, bases]);
    for (const m of members) {
      const w = this.memberOf(m);
      if (w === undefined) continue;
      this.wanted.push(w!.start);
      this.member(at, w!);
    }
  }

  private memberOf(m: Ref<TypeMember>): Written | undefined {
    if (
      m.kind !== "property" &&
      m.kind !== "method" &&
      m.kind !== "get" &&
      m.kind !== "set"
    )
      return undefined;
    const name: Ref<PropertyName> = m.name;
    if (typeof name !== "string") return undefined;
    const at = this.find(name, m.start, m.end + 1, true);
    return at === undefined
      ? undefined
      : { name: name.clone(), start: this.base + at! };
  }

  private typeMember(this: Mut<this>, m: Ref<TypeMember>): void {
    const w = this.memberOf(m);
    if (w === undefined) return;
    this.others.push(w!.start);
    if ((m.kind === "property" || m.kind === "method") && m.optional)
      this.spelled.push(w!.name);
  }

  private pattern(
    this: Mut<this>,
    p: Ref<Pattern>,
    from: usize,
    to: usize,
  ): void {
    if (p.kind === "ident") this.scope(p.name, p.start, from, to, "variable");
    if (p.kind === "variant" && p.name.includes("."))
      this.dotted(p.name, p.start, p.end, "value");
    if (p.kind === "object" && p.rest !== undefined)
      this.rests.add(this.base + p.rest!.start);
    if (p.kind === "object")
      for (const prop of p.props) {
        const key: Ref<PropertyName> = prop.key;
        if (typeof key !== "string") continue;
        const target: Ref<Pattern> =
          prop.value.kind === "default" ? prop.value.target : prop.value;
        this.keyed.add(this.base + prop.start);
        this.props.set(this.base + target.start, this.base + prop.start);
        if (target.kind === "ident" && target.start === prop.start)
          this.shorthands.push(this.base + prop.start);
      }
    this.under({ of: "pattern", node: p }, from, to);
  }

  private expression(
    this: Mut<this>,
    e: Ref<Expr>,
    lo: usize,
    hi: usize,
  ): void {
    const n: AnyNode = { of: "expr", node: e };
    if (e.kind === "ident") {
      this.dotted(e.name, e.start, e.start + e.name.length, "value");
      return;
    }
    if (e.kind === "member") {
      const path = pathOf(e.object);
      const at = this.find(e.name, e.object.end, e.end);
      if (at !== undefined) {
        const end = this.base + e.object.end;
        if (!this.reads.has(end)) this.reads.set(end, []);
        const read: Mention = {
          name: e.name,
          start: this.base + at!,
          from: this.base + e.object.start,
          space: "value",
        };
        this.reads.get(end)!.push(read);
        if (e.object.kind === "meta") this.others.push(this.base + at!);
      }
      if (path.length > 0 && at !== undefined)
        this.mentions.push({
          name: e.name,
          start: this.base + at!,
          from: this.base + e.start,
          path,
          space: "value",
        });
    }
    if (e.kind === "binary" && e.op === "in" && e.left.kind === "string")
      this.spelled.push(e.left.value);
    if (e.kind === "index" && e.index.kind === "string")
      this.spelled.push(e.index.value);
    if (e.kind === "class") this.classMembers(e.members);
    if ((e.kind === "function" || e.kind === "class") && e.name !== undefined)
      this.scope(
        e.name!,
        this.find(e.name!, e.start + e.kind.length, e.end),
        e.start,
        e.end,
        "type",
      );
    const own =
      e.kind === "function" || e.kind === "arrow" || e.kind === "class";
    this.under(n, own ? e.start : lo, own ? e.end : hi);
  }
}

// The names of `a.b.c`, or none for any other expression.
function pathOf(e: Ref<Expr>): string[] {
  if (e.kind === "ident") return [e.name];
  if (e.kind !== "member") return [];
  let path = pathOf(e.object);
  if (path.length > 0) path.push(e.name);
  return path;
}
