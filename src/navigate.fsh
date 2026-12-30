// What the language server reads from a check to answer hover, definition, references, the call
// hierarchy and implementations: each expression's type, the declaration each name use, call, member
// read and import names, the calls between the program's functions, the classes satisfying each
// interface, and where each value's type is declared.
// Offsets are the program's as its text reads now: a kept check's spans are mapped through its
// sources' moves, so an edited body's spilled spans land where the body is written now.
import type {
  Arenas,
  BodyId,
  ClassId,
  InstanceId,
  ClassInfo,
} from "./arenas.fsh";
import type { Checked } from "./check.fsh";
import { movedOffset, placeOf, type Source } from "./diag.fsh";
import type { Module } from "./modules.fsh";
import { walk, type Callee, type Site } from "./nodes.fsh";
import type { AnyNode } from "./walk.fsh";
import type {
  Expr,
  Interface,
  Param,
  Pattern,
  Specifier,
  Stmt,
  TypeNode,
} from "./parser.fsh";
import {
  TypeMap,
  idOf,
  type ClassType,
  type LiteralType,
  type Type,
  type Typing,
} from "./typing.fsh";
import { builtinMembers } from "./context.fsh";
import { inheritedId, shownName } from "./classes.fsh";
import type { PatternInfo } from "./match.fsh";
import { Mentions, type Mention, type Scoped } from "./mentions.fsh";
import { STD_BASE } from "./std.fsh";

// A declaration, by where its name is written.
export type Declared = { start: usize; end: usize };
// A place that names a declaration.
export type Use = { start: usize; end: usize; decl: Declared };
// An expression and its type; `name` is set when the expression is a name or a member read.
export type Typed = { start: usize; end: usize; type: Type; name?: string };
// A named function as the call hierarchy shows it: its name, its LSP symbol kind (12 a function, 6 a
// method, 9 a constructor), where its name is written and its whole span.
export type Fn = { name: string; kind: usize; decl: Declared; span: Declared };
// A class or interface as the type hierarchy shows it: its name, its LSP symbol kind (5 a class,
// 11 an interface), where its name is written and its whole span.
export type TypeItem = {
  name: string;
  kind: usize;
  decl: Declared;
  span: Declared;
};
// A call from one function to another, each by where its name starts, and where the callee is named.
export type Call = { caller: usize; callee: usize; at: Declared };
// An interface, or one of its members, and a class, or that class's member, satisfying it; `used`
// when the program passes the class somewhere as that interface.
export type Link = { from: Declared; to: Declared; used: boolean };
// An interface's member as a class must have it: a field or getter, or a method taking `params`.
type Wanted = {
  name: string;
  method: boolean;
  params: usize;
  optional: boolean;
  decl: Declared;
  returns?: TypeNode;
  paramTypes?: (TypeNode | undefined)[];
};
type Shape = {
  name: string;
  decl: Declared;
  span: Declared;
  members: Wanted[];
  bases: string[];
  baseDecls: usize[];
  typeParams: Set<string>;
};

export class Index {
  typed: Typed[];
  uses: Use[];
  // Every declaration a use names, by where its name starts.
  decls: Map<usize, Declared>;
  // The program's files as they read now, which locate this index's offsets with no moves to apply.
  files: Source[];
  // The program's own functions by where their names start, and the calls between them.
  fns: Map<usize, Fn>;
  calls: Call[];
  links: Link[];
  // The program's own classes and interfaces by where their names start, and their hierarchy edges.
  types: Map<usize, TypeItem>;
  supertypes: Map<usize, usize[]>;
  subtypes: Map<usize, usize[]>;
  // The declaration of each class the program declares, and of each type it spells by a name it
  // declares, by the type's id.
  typeDecls: Map<usize, Declared>;
  // Where each shorthand property or destructured name, as in `{ x }`, starts: its key and its
  // value are one name, so renaming one keeps the other by writing `x: y`.
  shorthands: Set<usize>;
  // Where each name starts that no declaration here is what it means: a property of an object type,
  // or a member of a value of std's. `keys` are those of object literals.
  others: Set<usize>;
  keys: Set<usize>;
  // The declarations of two members that have one name because one overrides the other, or because
  // one name of the source's reads both.
  together: [usize, usize][];
  // The declaration of each member a rest pattern or, for `only`'s names, a spread takes by name.
  gathered: Set<usize>;
  // The names files give what they import, a name of its own even when it reads the same.
  aliases: Set<usize>;
  // Every member of a class, an interface or an enum, by its declaration.
  members: Set<usize>;
  // Those an interface declares.
  wanted: Set<usize>;
  // The names a type makes optional or text gives as a string where a property is named.
  spelled: Set<string>;
  // The declarations another file can import.
  shared: Set<usize>;
  // Where each interface and enum is declared, by the name the check has for it.
  private lowered: Map<string, usize>;
  // The base of the one file read, or undefined for every one.
  private within: usize | undefined;
  // The names looked for, or undefined for every one.
  private only: Set<string> | undefined;

  constructor(
    checked: Ref<Checked>,
    modules: Ref<Module[]>,
    sources: Ref<Source[]>,
    only: Set<string> | undefined = undefined,
    lowered: Map<string, usize> = new Map<string, usize>(),
    within?: usize,
  ) {
    this.typed = [];
    this.uses = [];
    this.decls = new Map<usize, Declared>();
    this.files = [];
    this.fns = new Map<usize, Fn>();
    this.calls = [];
    this.links = [];
    this.types = new Map<usize, TypeItem>();
    this.supertypes = new Map<usize, usize[]>();
    this.subtypes = new Map<usize, usize[]>();
    this.typeDecls = new Map<usize, Declared>();
    this.shorthands = new Set<usize>();
    this.others = new Set<usize>();
    this.keys = new Set<usize>();
    this.together = [];
    this.gathered = new Set<usize>();
    this.aliases = new Set<usize>();
    this.members = new Set<usize>();
    this.wanted = new Set<usize>();
    this.spelled = new Set<string>();
    this.shared = new Set<usize>();
    this.lowered = lowered;
    this.only = only;
    this.within = within;
    for (const f of sources)
      this.files.push({ base: f.base, src: f.src, file: f.file });
    this.read(checked, modules, sources);
  }

  // Whether the body at `id` is written in a file that isn't read.
  apart(
    arenas: Ref<Arenas>,
    modules: Ref<Module[]>,
    sources: Ref<Source[]>,
    id: BodyId,
  ): boolean {
    if (this.within === undefined) return false;
    const at = placeOf(sources, arenas.bodyOf(id).start);
    return moduleAt(modules, at)?.base !== this.within;
  }

  // What the program's own files write that the check keeps nothing of, read from their text now.
  mentioned(this: Mut<this>, modules: Ref<Module[]>, sources: Ref<Source[]>) {
    let out = new Mentions(this.lowered.clone());
    for (const m of modules) {
      if (m.path.startsWith("std:") || !m.file.endsWith(".fsh")) continue;
      if (this.within !== undefined && m.base !== this.within!) continue;
      let src = m.src;
      for (const f of sources) if (f.base === m.base) src = f.src;
      if (
        this.only !== undefined &&
        ![...this.only!].some((n) => src.includes(n))
      )
        continue;
      try {
        out.file(m.base, src);
      } catch (_e) {
        // A macro may write what doesn't parse here; its names stay unknown.
        continue;
      }
    }
    for (const named of out.members.values())
      for (const [, w] of named) this.members.add(w.start);
    for (const at of out.others) if (!this.members.has(at)) this.others.add(at);
    for (const at of out.keys) this.keys.add(at);
    for (const at of out.shorthands) this.shorthands.add(at);
    for (const at of out.wanted) this.wanted.add(at);
    for (const at of out.exports) this.shared.add(at);
    for (const at of out.aliases) this.aliases.add(at);
    for (const name of out.spelled) this.spelled.add(name);
    return out;
  }

  // A generic body's definition and its instances share nodes; the definition's types win, since
  // they are what the source says, `T` included.
  read(
    this: Mut<this>,
    checked: Ref<Checked>,
    modules: Ref<Module[]>,
    sources: Ref<Source[]>,
  ) {
    const arenas: Ref<Arenas> = checked.tables.arenas;
    let classes = new TypeMap<ClassType, ClassId>();
    for (let c: usize = 1; c <= arenas.classCount(); c++)
      classes.set(arenas.classOf(c as ClassId).type, c as ClassId);
    let typedAt = new Map<usize, [usize, boolean]>();
    let localDecls = new Map<usize, Declared>();
    // The variable a closure's binding for one it captures stands for.
    let captured = new Map<usize, usize>();
    // Where each name starts that the checker found a variable for.
    let variables = new Set<usize>();
    for (let i: usize = 1; i <= arenas.instanceCount(); i++) {
      const instance = arenas.instanceOf(i as InstanceId);
      if (this.apart(arenas, modules, sources, instance.body)) continue;
      const definition = !instance.concrete;
      for (const [e, t] of instance.types.entries()) {
        const was = typedAt.get(e.id);
        if (was !== undefined && (was![1] || !definition)) continue;
        let typed: Typed = {
          start: here(sources, e.start),
          end: here(sources, e.end),
          type: t,
        };
        if (e.name !== undefined) typed.name = e.name;
        if (was === undefined) {
          typedAt.set(e.id, [this.typed.length, definition]);
          this.typed.push(typed);
        } else {
          this.typed[was![0]] = typed;
          typedAt.set(e.id, [was![0], definition]);
        }
      }
      if (instance.captures !== undefined)
        for (const [inside, outer] of instance.captures!)
          if (outer !== "this") captured.set(inside, outer);
      for (const [node, local] of instance.locals.entries()) {
        if (!checked.tables.declarations.has(node.id)) continue;
        const name = sourceName(arenas.localOf(local).name);
        // A destructured value is held in a binding named as its pattern reads.
        if (!this.wants(name) || /^[[{]/.test(name)) continue;
        // What a catch names comes after a block that may name another the same.
        const from =
          "kind" in node && node.kind === "try"
            ? (node.param?.start ?? node.start)
            : node.start;
        const decl = named(modules, sources, from, node.end, name);
        this.declare(decl.clone());
        variables.add(decl.start);
        localDecls.set(local, decl);
      }
    }
    const mentions = this.mentioned(modules, sources);
    let seen = new Set<string>();
    for (let i: usize = 1; i <= arenas.instanceCount(); i++) {
      const instance = arenas.instanceOf(i as InstanceId);
      if (this.apart(arenas, modules, sources, instance.body)) continue;
      const caller = callerOf(arenas, instance.body, modules, sources);
      for (const [e, t] of instance.types.entries())
        this.statics(seen, checked, modules, sources, mentions, e, t);
      for (const [node, local] of instance.locals.entries()) {
        if (checked.tables.declarations.has(node.id)) continue;
        const name = sourceName(arenas.localOf(local).name);
        if (!this.wants(name)) continue;
        let of: usize = local;
        while (!localDecls.has(of) && captured.has(of)) of = captured.get(of)!;
        const at = named(modules, sources, node.start, node.end, name);
        if (at.end > at.start) variables.add(at.start);
        const decl = localDecls.get(of);
        if (decl !== undefined) this.use(seen, at, decl!);
      }
      for (const [site, called] of instance.calls.entries()) {
        const target = targetOf(arenas, called, modules, sources);
        if (target === undefined) continue;
        const at = siteCallee(modules, sources, site, target!.name);
        if (at === undefined) continue;
        // Reading a top-level constant runs the function computing it, which is no call of the source's.
        if (site.kind === "ident") {
          const decl: Ref<Declared> = target!.decl;
          const text = textOf(modules, decl.start, decl.end);
          if (text === target!.name) variables.add(at!.start);
          this.use(seen, at!, target!.decl);
          continue;
        }
        this.call(seen, caller, target!, at!.clone());
        this.use(seen, at!, target!.decl);
      }
      for (const [e, called] of instance.setters.entries()) {
        const target = targetOf(arenas, called, modules, sources);
        if (target === undefined) continue;
        const at = calleeOf(modules, sources, e, target!.name);
        if (at === undefined) continue;
        this.call(seen, caller, target!, at!.clone());
        this.use(seen, at!, target!.decl);
      }
      for (const [e, t] of instance.types.entries()) {
        // A pattern's read of a property is where the pattern writes it.
        if (
          e.kind === "member" &&
          e.object !== undefined &&
          e.name !== undefined
        ) {
          const start = here(sources, e.start);
          const rest = mentions.rests.has(start);
          if (this.wants(e.name!) && (rest || mentions.keyed.has(start))) {
            const object = instance.types.getById(e.object!.id);
            if (object !== undefined)
              this.member(
                seen,
                { start, end: rest ? start : start + e.name!.length },
                membersNamed(
                  checked,
                  sources,
                  modules,
                  classes,
                  mentions,
                  object!,
                  e.name!,
                ),
              );
          }
        }
        const reads = mentions.reads.get(here(sources, e.end));
        if (reads === undefined) continue;
        for (const w of reads!)
          if (w.from === here(sources, e.start) && this.wants(w.name))
            this.member(
              seen,
              spanOf(w),
              membersNamed(
                checked,
                sources,
                modules,
                classes,
                mentions,
                t,
                w.name,
              ),
            );
      }
      for (const [p, info] of instance.patterns.entries())
        this.matched(
          seen,
          checked,
          modules,
          sources,
          classes,
          mentions,
          p,
          info,
        );
    }
    let spreading = new Set<string>();
    if (this.only !== undefined) spreading = this.only!.clone();
    if (spreading.size > 0 && mentions.spreads.size > 0)
      for (let i: usize = 1; i <= arenas.instanceCount(); i++)
        for (const [e, t] of arenas.instanceOf(i as InstanceId).types.entries())
          if (
            mentions.spreads.get(here(sources, e.start)) ===
            here(sources, e.end)
          )
            for (const name of spreading)
              this.member(
                seen,
                { start: 0, end: 0 },
                membersNamed(
                  checked,
                  sources,
                  modules,
                  classes,
                  mentions,
                  t,
                  name,
                ),
              );
    this.overrides(checked, modules, sources, mentions);
    for (const m of modules) this.imports(seen, modules, sources, m);
    this.names(seen, modules, sources, mentions, variables);
    this.implementations(checked, modules, sources, classes);
    this.typeNames(checked, modules, sources);
  }

  // Each class by its declaration, then each type a binding, parameter or function's return is
  // annotated with by a name the program declares, by the type the checker gave it: an object type
  // or a union has no name of its own, so the alias the program spells it with is its declaration.
  // ponytail: two aliases spelling one shape lead to whichever annotation is read first; telling
  // them apart needs the checker to keep each annotation's alias.
  typeNames(
    this: Mut<this>,
    checked: Ref<Checked>,
    modules: Ref<Module[]>,
    sources: Ref<Source[]>,
  ) {
    const arenas: Ref<Arenas> = checked.tables.arenas;
    for (let c: usize = 1; c <= arenas.classCount(); c++) {
      const info: Ref<ClassInfo> = arenas.classOf(c as ClassId);
      const node = arenas.classNodeOf(c as ClassId);
      if (node.name === undefined) continue;
      const decl = named(modules, sources, node.start, node.end, node.name!);
      if (decl.start < STD_BASE) this.nameType(info.type, decl);
    }
    let written = new Map<usize, Declared>();
    for (const m of modules) {
      if (m.path.startsWith("std:")) continue;
      let found: { at: usize; name: string }[] = [];
      for (const s of m.statements) {
        walk({ of: "stmt", node: s }, (n) => {
          const a = annotated(n);
          if (a !== undefined) found.push(a!);
        });
      }
      for (const a of found) {
        const decl = declaredFor(modules, sources, m, a.name);
        if (decl !== undefined) written.set(a.at, decl!);
      }
    }
    for (let i: usize = 1; i <= arenas.instanceCount(); i++) {
      const instance = arenas.instanceOf(i as InstanceId);
      for (const [node, local] of instance.locals.entries()) {
        if (!checked.tables.declarations.has(node.id)) continue;
        const l = arenas.localOf(local);
        const decl = written.get(l.at ?? node.start) ?? written.get(node.start);
        if (decl !== undefined) this.nameType(l.type, decl!);
      }
      const body = arenas.bodyOf(instance.body);
      const returned = refName(body.start, body.returnType);
      const m = moduleAt(modules, placeOf(sources, body.start));
      if (
        returned === undefined ||
        m === undefined ||
        m!.path.startsWith("std:")
      )
        continue;
      const decl = declaredFor(modules, sources, m!, returned!.name);
      if (decl !== undefined) this.nameType(instance.returns, decl!);
    }
  }

  nameType(this: Mut<this>, t: Type, decl: Declared) {
    if (typeof t === "string" || this.typeDecls.has(idOf(t))) return;
    this.typeDecls.set(idOf(t), decl);
  }

  // The declaration of the type of the value at `offset`: its class, interface, enum or the alias
  // the program spells it with, through references and `| undefined`; nothing for a primitive or a
  // type written in place.
  typeDeclAt(
    checked: Ref<Checked>,
    modules: Ref<Module[]>,
    sources: Ref<Source[]>,
    offset: usize,
  ): Declared | undefined {
    const typed = this.typedAt(offset);
    return typed === undefined
      ? undefined
      : this.declOfType(
          checked.tables.typing,
          modules,
          sources,
          offset,
          typed!.type,
          0,
        );
  }

  declOfType(
    typing: Ref<Typing>,
    modules: Ref<Module[]>,
    sources: Ref<Source[]>,
    offset: usize,
    t: Type,
    depth: usize,
  ): Declared | undefined {
    if (typeof t === "string" || depth > 8) return undefined;
    const known = this.typeDecls.get(idOf(t));
    if (known !== undefined) return { start: known!.start, end: known!.end };
    const r = typing.recOf(t);
    if (r === undefined) return undefined;
    if (r.kind === "ref")
      return this.declOfType(typing, modules, sources, offset, r.to, depth + 1);
    if (r.kind === "class" || r.kind === "interface")
      return typeNamed(modules, sources, offset, r.generic?.name ?? r.name);
    if (r.kind === "variant")
      return typeNamed(modules, sources, offset, r.enum);
    if (r.kind === "literal" && r.owner !== undefined)
      return typeNamed(modules, sources, offset, r.owner!.enum);
    if (r.kind !== "union") return undefined;
    if (r.name !== undefined)
      return typeNamed(modules, sources, offset, r.name!);
    const held = r.members.filter((m) => m !== "null" && m !== "void");
    return held.length === 1
      ? this.declOfType(typing, modules, sources, offset, held[0]!, depth + 1)
      : undefined;
  }

  // Records a direct subtype -> supertype edge in the type hierarchy, deduplicating both directions.
  private relate(this: Mut<this>, sub: usize, sup: usize) {
    if (sub === sup || !this.types.has(sub) || !this.types.has(sup)) return;
    let supers: usize[] = [];
    const hadSup = this.supertypes.get(sub);
    if (hadSup !== undefined) supers = hadSup!.clone();
    if (!supers.includes(sup)) {
      supers.push(sup);
      this.supertypes.set(sub, supers);
    }
    let subs: usize[] = [];
    const hadSub = this.subtypes.get(sup);
    if (hadSub !== undefined) subs = hadSub!.clone();
    if (!subs.includes(sub)) {
      subs.push(sub);
      this.subtypes.set(sup, subs);
    }
  }

  // Each interface and class the program declares, with class inheritance, interface inheritance,
  // and every class satisfying an interface explicitly or structurally by shape and member types.
  implementations(
    this: Mut<this>,
    checked: Ref<Checked>,
    modules: Ref<Module[]>,
    sources: Ref<Source[]>,
    classes: Ref<TypeMap<ClassType, ClassId>>,
  ) {
    let shapes: Shape[] = [];
    for (const m of modules) {
      if (m.path.startsWith("std:")) continue;
      for (const s of m.statements) {
        const i = interfaceIn(s);
        if (i === undefined) continue;
        const shape = shapeOf(modules, sources, m, i!);
        if (shape.decl.start >= STD_BASE) continue;
        this.types.set(shape.decl.start, {
          name: plainName(shape.name),
          kind: 11,
          decl: shape.decl.clone(),
          span: shape.span.clone(),
        });
        shapes.push(shape);
      }
    }
    for (const shape of shapes) {
      if (shape.baseDecls.length > 0) {
        for (const baseStart of shape.baseDecls)
          this.relate(shape.decl.start, baseStart);
      } else {
        for (const b of shape.bases) {
          const found = shapes.find((s) => s.name === b);
          if (found !== undefined)
            this.relate(shape.decl.start, found!.decl.start);
        }
      }
    }
    const arenas: Ref<Arenas> = checked.tables.arenas;
    const typing: Ref<Typing> = checked.tables.typing;
    // First body instance per BodyId (preferring definitions) for reading resolved return types.
    let bodyInstances = new Map<BodyId, InstanceId>();
    for (let i: usize = 1; i <= arenas.instanceCount(); i++) {
      const instance = arenas.instanceOf(i as InstanceId);
      const id = arenas.bodyOf(instance.body).copyOf ?? instance.body;
      const had = bodyInstances.get(id);
      if (had === undefined || !instance.concrete)
        bodyInstances.set(id, i as InstanceId);
    }
    // Register every user-declared class in the hierarchy before relating bases and interfaces.
    let classDecls: [ClassId, Declared][] = [];
    let done = new Set<usize>();
    for (let c: usize = 1; c <= arenas.classCount(); c++) {
      const node = arenas.classNodeOf(c as ClassId);
      if (node.name === undefined) continue;
      const name = plainName(node.name!);
      const decl = named(modules, sources, node.start, node.end, name);
      if (decl.start >= STD_BASE || done.has(decl.start)) continue;
      done.add(decl.start);
      this.types.set(decl.start, {
        name,
        kind: 5,
        decl: decl.clone(),
        span: { start: here(sources, node.start), end: here(sources, node.end) },
      });
      classDecls.push([c as ClassId, decl]);
    }
    // Direct class `extends` edges.
    for (const [c, decl] of classDecls) {
      const info: Ref<ClassInfo> = arenas.classOf(c);
      if (info.base !== undefined) {
        const baseNode = arenas.classNodeOf(info.base!);
        if (baseNode.name !== undefined) {
          const baseDecl = named(
            modules,
            sources,
            baseNode.start,
            baseNode.end,
            plainName(baseNode.name!),
          );
          if (baseDecl.start < STD_BASE) this.relate(decl.start, baseDecl.start);
        }
      } else if (info.baseName !== undefined) {
        const m = moduleAt(modules, placeOf(sources, arenas.classNodeOf(c).start));
        const baseDecl =
          m === undefined
            ? undefined
            : declaredFor(modules, sources, m!, plainName(info.baseName!));
        if (baseDecl !== undefined && baseDecl!.start < STD_BASE)
          this.relate(decl.start, baseDecl!.start);
      }
    }
    if (shapes.length === 0) return;
    const used = usedAs(checked, classes);
    for (const [c, decl] of classDecls) {
      const info: Ref<ClassInfo> = arenas.classOf(c);
      const node = arenas.classNodeOf(c);
      const m = moduleAt(modules, placeOf(sources, node.start));
      let claimed = new Set<string>();
      let claimedDecls = new Set<usize>();
      for (const t of node.implements) {
        if (t.kind !== "ref") continue;
        claimed.add(t.name);
        if (m !== undefined) {
          const resolved = declaredFor(modules, sources, m!, t.name);
          if (resolved !== undefined) claimedDecls.add(resolved!.start);
        }
      }
      for (const shape of shapes) {
        const members = membersWanted(shapes, shape.name, 0);
        const explicit =
          claimedDecls.has(shape.decl.start) || claimed.has(shape.name);
        if (!explicit && members.length === 0) continue;
        let found: [Declared, Declared][] = [];
        let fits = true;
        for (const w of members) {
          const at = memberOf(
            arenas,
            typing,
            bodyInstances,
            modules,
            sources,
            info,
            w,
            shape.typeParams,
          );
          if (at === undefined) {
            if (!w.optional) fits = false;
          } else found.push([w.decl.clone(), at!]);
        }
        if (!fits && !explicit) continue;
        const isUsed = used.has(`${shape.name} ${node.id}`);
        this.links.push({
          from: shape.decl.clone(),
          to: decl.clone(),
          used: isUsed,
        });
        for (const [from, to] of found)
          this.links.push({ from: from.clone(), to: to.clone(), used: isUsed });
        this.relate(decl.start, shape.decl.start);
      }
    }
  }

  // An enum member read, `Color.Red`, names the member's declaration; a class's static field read,
  // `C.x`, which the checker rewrites into a read of a const but whose site stays the member's,
  // names the field's.
  statics(
    this: Mut<this>,
    seen: Mut<Set<string>>,
    checked: Ref<Checked>,
    modules: Ref<Module[]>,
    sources: Ref<Source[]>,
    mentions: Ref<Mentions>,
    e: Ref<Site>,
    t: Type,
  ) {
    if (e.kind !== "member" || e.name === undefined || e.object === undefined)
      return;
    if (!this.wants(e.name!)) return;
    const at = named(modules, sources, e.object!.end, e.end, e.name!);
    const r = checked.tables.typing.recOf(t);
    if (r?.kind === "literal" && r.owner !== undefined) {
      const owner = ownerNamed(mentions, r.owner!.enum);
      const member =
        owner === undefined
          ? undefined
          : memberAt(mentions, owner!, r.owner!.member);
      if (member !== undefined) this.use(seen, at, member!);
      return;
    }
    const owner = textOf(
      modules,
      placeOf(sources, e.start),
      placeOf(sources, e.object!.end),
    );
    if (!/^[A-Za-z_$][\w$]*$/.test(owner)) return;
    const arenas: Ref<Arenas> = checked.tables.arenas;
    for (let c: usize = 1; c <= arenas.classCount(); c++) {
      const info: Ref<ClassInfo> = arenas.classOf(c as ClassId);
      const cr = checked.tables.typing.recOf(info.type);
      if (cr?.kind !== "class" || cr.name !== owner) continue;
      const field = info.staticFields.get(e.name!);
      if (field !== undefined)
        this.use(
          seen,
          at,
          named(modules, sources, field!.start, field!.end, e.name!),
        );
      return;
    }
  }

  use(this: Mut<this>, seen: Mut<Set<string>>, at: Declared, decl: Declared) {
    if (at.end === at.start) return;
    if (at.start === decl.start) {
      this.declare(decl);
      return;
    }
    const key = `${at.start}:${decl.start}`;
    if (seen.has(key)) return;
    seen.add(key);
    this.decls.set(decl.start, { start: decl.start, end: decl.end });
    this.uses.push({ start: at.start, end: at.end, decl });
  }

  // A call between two of the program's own functions, once however many instances of either make it.
  call(
    this: Mut<this>,
    seen: Mut<Set<string>>,
    caller: Ref<Fn | undefined>,
    callee: Ref<Fn>,
    at: Declared,
  ) {
    if (
      caller === undefined ||
      caller!.decl.start >= STD_BASE ||
      callee.decl.start >= STD_BASE
    )
      return;
    const key = `call:${caller!.decl.start}:${callee.decl.start}:${at.start}`;
    if (seen.has(key)) return;
    seen.add(key);
    if (!this.fns.has(caller!.decl.start))
      this.fns.set(caller!.decl.start, caller!.clone());
    if (!this.fns.has(callee.decl.start))
      this.fns.set(callee.decl.start, callee.clone());
    this.calls.push({
      caller: caller!.decl.start,
      callee: callee.decl.start,
      at,
    });
  }

  // An import's module string names the file it loads, and each name it imports that file's
  // declaration of it.
  imports(
    this: Mut<this>,
    seen: Mut<Set<string>>,
    modules: Ref<Module[]>,
    sources: Ref<Source[]>,
    m: Ref<Module>,
  ) {
    if (m.path.startsWith("std:")) return;
    for (const s of m.statements) {
      if (s.kind === "exportNamed" || s.kind === "exportAll")
        this.reexports(seen, modules, sources, m, s);
      if (s.kind !== "import") continue;
      const target = loadedAt(modules, m.targets.get(s)?.base);
      if (target === undefined) continue;
      const quoted = named(modules, sources, s.start, s.end, s.module, true);
      const base = here(sources, target!.base);
      this.use(seen, quoted, { start: base, end: base });
      if (s.named !== undefined) {
        for (const spec of s.named!) {
          const at = named(modules, sources, spec.start, spec.end, spec.name);
          for (const stop of [false, true]) {
            const decl = exported(
              modules,
              sources,
              target!,
              spec.name,
              0,
              stop,
            );
            if (decl !== undefined) this.use(seen, at.clone(), decl!);
          }
        }
      }
      if (s.default !== undefined) {
        const decl = topLevel(modules, sources, target!, "default");
        if (decl !== undefined)
          this.use(
            seen,
            named(modules, sources, s.start, s.end, s.default!),
            decl!,
          );
      }
    }
  }

  // Each name the check keeps nothing of, by its declaration: a type, a label, a function or class
  // named as a value, a member of an enum or a namespace. `variables` are those it does know.
  names(
    this: Mut<this>,
    seen: Mut<Set<string>>,
    modules: Ref<Module[]>,
    sources: Ref<Source[]>,
    mentions: Ref<Mentions>,
    variables: Ref<Set<usize>>,
  ) {
    let known = new Set<usize>();
    for (const u of this.uses) known.add(u.start);
    // The check has no variable for a parameter of a function's type or of a signature, and a match
    // pattern's name may be an enum's member.
    for (const named of mentions.scoped.values())
      for (const s of named)
        if (s.space !== "variable" || !known.has(s.start))
          this.declare(spanOf(s));
    for (const [a, b] of mentions.twins) this.together.push([a, b]);
    // A pattern reads a property that nothing found a declaration of from an object type.
    for (const at of mentions.props.values())
      if (!known.has(at)) this.others.add(at);
    for (const named of mentions.members.values())
      for (const [, w] of named) this.declare(spanOf(w));
    for (const w of mentions.mentions) {
      if (!this.wants(w.name)) continue;
      const known = variables.has(w.from);
      if (w.path === undefined) {
        if (known && w.space === "value") continue;
        const decl = meaning(mentions, modules, sources, w, w.name);
        if (decl !== undefined) this.use(seen, spanOf(w), decl!);
        continue;
      }
      if (known) continue;
      const path: Ref<string[]> = w.path!;
      let of = meaning(mentions, modules, sources, w, path[0]!);
      const builtin =
        of === undefined
          ? !(mentions.scoped.get(path[0]!) ?? []).some(
              (s) => w.from >= s.from && w.from < s.to,
            )
          : of!.start >= STD_BASE;
      for (let i: usize = 1; i <= path.length && of !== undefined; i++) {
        const next = i < path.length ? path[i]! : w.name;
        const owner = of!.start;
        of = memberAt(mentions, owner, next);
        const whole = mentions.modules.find((m) => m[0] === owner);
        if (of === undefined && whole !== undefined) {
          const target = moduleNamed(modules, whole![1], whole![2]);
          if (target !== undefined)
            of = exported(modules, sources, target!, next, 0, true);
        }
      }
      if (of !== undefined) this.use(seen, spanOf(w), of!);
      // `log` in `console.log`, whose owner is no declaration the check keeps.
      else if (builtin) this.others.add(w.start);
    }
  }

  wants(name: string): boolean {
    return this.only === undefined || this.only!.has(name);
  }

  declare(this: Mut<this>, decl: Declared) {
    if (decl.end > decl.start && !this.decls.has(decl.start))
      this.decls.set(decl.start, { start: decl.start, end: decl.end });
  }

  // A member read at `at`, or gathered by a rest pattern when it isn't written.
  member(
    this: Mut<this>,
    seen: Mut<Set<string>>,
    at: Declared,
    found: { decls: Declared[]; other: boolean },
  ) {
    const written = at.end > at.start;
    if (found.other && written) this.others.add(at.start);
    for (const d of found.decls) {
      if (written) this.use(seen, { start: at.start, end: at.end }, d.clone());
      else this.gathered.add(d.start);
      this.together.push([found.decls[0]!.start, d.start]);
    }
  }

  // The members a match's or a declaration's pattern names: an enum's, or a value's.
  matched(
    this: Mut<this>,
    seen: Mut<Set<string>>,
    checked: Ref<Checked>,
    modules: Ref<Module[]>,
    sources: Ref<Source[]>,
    classes: Ref<TypeMap<ClassType, ClassId>>,
    mentions: Ref<Mentions>,
    p: Ref<Pattern>,
    info: Ref<PatternInfo>,
  ) {
    const typing: Ref<Typing> = checked.tables.typing;
    if (info.kind === "object") {
      if (info.rest !== undefined)
        for (const shape of info.shapes)
          for (const name of this.only ?? new Set<string>())
            this.member(
              seen,
              { start: 0, end: 0 },
              membersNamed(
                checked,
                sources,
                modules,
                classes,
                mentions,
                shape,
                name,
              ),
            );
      for (const [name, value] of info.fields) {
        if (!this.wants(name)) continue;
        const start = mentions.props.get(here(sources, value.start));
        if (start === undefined) continue;
        for (const shape of info.shapes)
          this.member(
            seen,
            { start: start!, end: start! + name.length },
            membersNamed(
              checked,
              sources,
              modules,
              classes,
              mentions,
              shape,
              name,
            ),
          );
      }
      return;
    }
    if (p.kind !== "ident" && p.kind !== "variant") return;
    let of: string | undefined = undefined;
    if (info.kind === "variant") {
      const v = typing.recOf(info.variant);
      if (v?.kind === "variant") of = v.enum;
    } else if (info.kind === "literal" && info.member !== undefined) {
      const l = typing.recOf(info.member!);
      if (l?.kind === "literal" && l.owner !== undefined) of = l.owner!.enum;
    }
    if (of === undefined || p.name.includes(".") || !this.wants(p.name)) return;
    const at = named(modules, sources, p.start, p.end, p.name);
    const owner = ownerNamed(mentions, of!);
    const decl =
      owner === undefined ? undefined : memberAt(mentions, owner!, p.name);
    if (decl !== undefined) this.use(seen, at, decl!);
    else if (owner === undefined) this.others.delete(at.start);
    else this.others.add(at.start);
  }

  // Every member the program's classes declare, and which of them have one name as an override and
  // what it overrides do, or a getter and its setter.
  overrides(
    this: Mut<this>,
    checked: Ref<Checked>,
    modules: Ref<Module[]>,
    sources: Ref<Source[]>,
    mentions: Ref<Mentions>,
  ) {
    const arenas: Ref<Arenas> = checked.tables.arenas;
    let done = new Set<usize>();
    for (let c: usize = 1; c <= arenas.classCount(); c++) {
      const info: Ref<ClassInfo> = arenas.classOf(c as ClassId);
      const node = arenas.classNodeOf(c as ClassId);
      if (node.start >= STD_BASE || done.has(node.id)) continue;
      done.add(node.id);
      for (const name of memberNames(info)) {
        if (!this.wants(name.replace(/^static /, ""))) continue;
        const own = ownMembers(arenas, modules, sources, info, name);
        let first: usize | undefined = undefined;
        for (const d of own) {
          this.declare({ start: d.start, end: d.end });
          this.members.add(d.start);
          if (first === undefined) first = d.start;
          this.together.push([first!, d.start]);
        }
        // A private name is the class's own, whatever its bases call theirs.
        let base = /^(static )?#/.test(name) ? undefined : info.base;
        while (base !== undefined && first !== undefined) {
          const above: Ref<ClassInfo> = arenas.classOf(base!);
          for (const d of ownMembers(arenas, modules, sources, above, name))
            this.together.push([first!, d.start]);
          base = above.base;
        }
      }
      for (const t of node.implements) {
        if (t.kind !== "ref") continue;
        const from = here(sources, t.start);
        const wanted: Mention = {
          name: t.name.clone(),
          start: from,
          from,
          space: "type",
        };
        const plain = plainName(t.name);
        const owner = meaning(mentions, modules, sources, wanted, plain)?.start;
        if (owner === undefined) continue;
        let at: ClassId | undefined = c as ClassId;
        while (at !== undefined) {
          const of: Ref<ClassInfo> = arenas.classOf(at!);
          for (const name of memberNames(of)) {
            if (!this.wants(name)) continue;
            const wanted = memberAt(mentions, owner!, name);
            if (wanted !== undefined)
              for (const d of ownMembers(arenas, modules, sources, of, name))
                this.together.push([wanted!.start, d.start]);
          }
          at = of.base;
        }
      }
    }
  }

  reexports(
    this: Mut<this>,
    seen: Mut<Set<string>>,
    modules: Ref<Module[]>,
    sources: Ref<Source[]>,
    m: Ref<Module>,
    s: Ref<Stmt>,
  ) {
    const target = loadedAt(modules, m.targets.get(s)?.base);
    if (s.kind === "exportAll") {
      if (target === undefined) return;
      const base = here(sources, target!.base);
      this.use(seen, named(modules, sources, s.start, s.end, s.module, true), {
        start: base,
        end: base,
      });
      return;
    }
    if (s.kind !== "exportNamed") return;
    if (s.module !== undefined && target !== undefined) {
      const base = here(sources, target!.base);
      this.use(seen, named(modules, sources, s.start, s.end, s.module!, true), {
        start: base,
        end: base,
      });
    }
    for (const spec of s.specifiers) {
      const at = named(modules, sources, spec.start, spec.end, spec.name);
      if (spec.alias !== undefined) this.declare(aliasOf(sources, spec));
      for (const stop of [false, true]) {
        const decl =
          s.module === undefined
            ? declaredFor(modules, sources, m, spec.name, 0, stop)
            : target === undefined
              ? undefined
              : exported(modules, sources, target!, spec.name, 0, stop);
        if (decl !== undefined) this.use(seen, at.clone(), decl!);
      }
    }
  }

  // The smallest typed expression at `offset`.
  typedAt(offset: usize): Typed | undefined {
    let best: i64 = -1;
    for (let i: usize = 0; i < this.typed.length; i++) {
      const t: Ref<Typed> = this.typed[i]!;
      if (t.start > offset || offset > t.end) continue;
      if (
        best < 0 ||
        t.end - t.start <
          this.typed[best as usize]!.end - this.typed[best as usize]!.start
      )
        best = i as i64;
    }
    return best < 0 ? undefined : this.typed[best as usize]!.clone();
  }

  // The declaration named at `offset`: by the use there, or the declaration's own name.
  declAt(offset: usize): Declared | undefined {
    // One whose name isn't written, such as a constructor a class leaves out, spans all of it.
    let least: Declared | undefined = undefined;
    let size: usize = 0;
    for (const d of this.decls.values())
      if (d.start <= offset && offset <= d.end && d.end > d.start)
        if (least === undefined || d.end - d.start < size) {
          size = d.end - d.start;
          least = { start: d.start, end: d.end };
        }
    let used = false;
    for (const u of this.uses)
      if (u.start <= offset && offset <= u.end) {
        const long = u.end - u.start;
        if (least !== undefined && (used ? long >= size : long > size))
          continue;
        used = true;
        size = long;
        least = { start: u.decl.start, end: u.decl.end };
      }
    return least;
  }

  // The function whose name is written at `offset`, or which the name there calls.
  fnAt(offset: usize): Fn | undefined {
    for (const f of this.fns.values())
      if (f.decl.start <= offset && offset <= f.decl.end) return f.clone();
    const decl = this.declAt(offset);
    if (decl === undefined) return undefined;
    const f = this.fns.get(decl!.start);
    return f === undefined ? undefined : f!.clone();
  }

  // The functions calling the one named at `start`, when `incoming`, or those it calls, each with
  // where the calls name the callee, in the order they were found.
  callsOf(start: usize, incoming: boolean): { fn: Fn; at: Declared[] }[] {
    let out: { fn: Fn; at: Declared[] }[] = [];
    let place = new Map<usize, usize>();
    for (const c of this.calls) {
      if ((incoming ? c.callee : c.caller) !== start) continue;
      const other = incoming ? c.caller : c.callee;
      const fn = this.fns.get(other);
      if (fn === undefined) continue;
      const i = place.get(other);
      if (i === undefined) {
        place.set(other, out.length);
        out.push({
          fn: fn!.clone(),
          at: [{ start: c.at.start, end: c.at.end }],
        });
      } else out[i!]!.at.push({ start: c.at.start, end: c.at.end });
    }
    return out;
  }

  // From an interface or one of its members at `offset`, or a name using one, what satisfies it, the
  // classes the program passes as that interface first; from a class or its member, what it satisfies.
  implementationsAt(offset: usize): Declared[] {
    let at: usize | undefined = undefined;
    for (const l of this.links) {
      if (l.from.start <= offset && offset <= l.from.end) at = l.from.start;
      else if (l.to.start <= offset && offset <= l.to.end) at = l.to.start;
      if (at !== undefined) break;
    }
    if (at === undefined) at = this.declAt(offset)?.start;
    if (at === undefined) return [];
    let first: Declared[] = [];
    let rest: Declared[] = [];
    let seen = new Set<usize>();
    for (const l of this.links) {
      if (l.from.start !== at || seen.has(l.to.start)) continue;
      seen.add(l.to.start);
      if (l.used) first.push({ start: l.to.start, end: l.to.end });
      else rest.push({ start: l.to.start, end: l.to.end });
    }
    if (first.length + rest.length > 0) return [...first, ...rest];
    for (const l of this.links) {
      if (l.to.start !== at || seen.has(l.from.start)) continue;
      seen.add(l.from.start);
      rest.push({ start: l.from.start, end: l.from.end });
    }
    return rest;
  }

  // The class or interface whose name is written at `offset`, or which the name there refers to.
  typeAt(offset: usize): TypeItem | undefined {
    for (const t of this.types.values())
      if (t.decl.start <= offset && offset <= t.decl.end) return t.clone();
    let best: TypeItem | undefined = undefined;
    let size: usize = 0;
    for (const u of this.uses) {
      if (u.start > offset || offset > u.end) continue;
      const t = this.types.get(u.decl.start);
      if (t === undefined) continue;
      const long = u.end - u.start;
      if (best === undefined || long < size) {
        size = long;
        best = t!.clone();
      }
    }
    if (best !== undefined) return best;
    const decl = this.declAt(offset);
    if (decl === undefined) return undefined;
    const t = this.types.get(decl!.start);
    return t === undefined ? undefined : t!.clone();
  }

  // The direct supertypes of the class or interface declared at `start`.
  supertypesOf(start: usize): TypeItem[] {
    let out: TypeItem[] = [];
    const list = this.supertypes.get(start);
    if (list === undefined) return out;
    for (const id of list!) {
      const t = this.types.get(id);
      if (t !== undefined) out.push(t!.clone());
    }
    return out;
  }

  // The direct subtypes of the class or interface declared at `start`.
  subtypesOf(start: usize): TypeItem[] {
    let out: TypeItem[] = [];
    const list = this.subtypes.get(start);
    if (list === undefined) return out;
    for (const id of list!) {
      const t = this.types.get(id);
      if (t !== undefined) out.push(t!.clone());
    }
    return out;
  }

  // Every place naming `decl`.
  usesOf(decl: Ref<Declared>): Declared[] {
    let out: Declared[] = [];
    for (const u of this.uses)
      if (u.decl.start === decl.start) out.push({ start: u.start, end: u.end });
    return out;
  }
}

// The interface a top-level statement declares, exported or not.
function interfaceIn(s: Ref<Stmt>): Interface | undefined {
  if (s.kind === "export") return interfaceIn(s.body);
  return s.kind === "interface" ? s.clone() : undefined;
}

// What a class needs to satisfy interface `i`, each member by where its name is written; a static,
// call, index or setter member is left out.
function shapeOf(
  modules: Ref<Module[]>,
  sources: Ref<Source[]>,
  m: Ref<Module>,
  i: Ref<Interface>,
): Shape {
  let members: Wanted[] = [];
  for (const mem of i.members) {
    if (mem.kind === "property" || mem.kind === "get" || mem.kind === "method") {
      if (
        typeof mem.name !== "string" ||
        (mem.kind === "method" && mem.static === true)
      )
        continue;
      const name = (mem.name as string).clone();
      const method = mem.kind === "method";
      const params = mem.kind === "method" ? arity(mem.params) : 0;
      const optional =
        mem.kind === "property" || mem.kind === "method" ? mem.optional : false;
      let w: Wanted = {
        name,
        method,
        params,
        optional,
        decl: named(modules, sources, mem.start, mem.end, name),
      };
      if (mem.kind === "property" && mem.type !== undefined)
        w.returns = mem.type!.clone();
      else if (
        (mem.kind === "get" || mem.kind === "method") &&
        mem.returns !== undefined
      )
        w.returns = mem.returns!.clone();
      if (mem.kind === "method") {
        let pts: (TypeNode | undefined)[] = [];
        for (const p of mem.params) {
          if (p.pattern.kind === "ident" && p.pattern.name === "this") continue;
          pts.push(p.type === undefined ? undefined : p.type!.clone());
        }
        w.paramTypes = pts;
      }
      members.push(w);
    }
  }
  let bases: string[] = [];
  let baseDecls: usize[] = [];
  for (const b of i.extends) {
    if (b.kind !== "ref") continue;
    bases.push(b.name);
    const resolved = declaredFor(modules, sources, m, b.name);
    if (resolved !== undefined) baseDecls.push(resolved!.start);
  }
  let typeParams = new Set<string>();
  for (const tp of i.typeParams) typeParams.add(tp.name);
  return {
    name: i.name,
    decl: named(modules, sources, i.start, i.end, i.name),
    span: { start: here(sources, i.start), end: here(sources, i.end) },
    members,
    bases,
    baseDecls,
    typeParams,
  };
}

// A function's parameters, `this` left out.
function arity(params: Ref<Param[]>): usize {
  let n: usize = 0;
  for (const p of params)
    if (p.pattern.kind !== "ident" || p.pattern.name !== "this") n++;
  return n;
}

// A function's required parameters, `this` left out.
function requiredArity(params: Ref<Param[]>): usize {
  let n: usize = 0;
  for (const p of params) {
    if (p.pattern.kind === "ident" && p.pattern.name === "this") continue;
    if (!p.optional && p.default === undefined) n++;
  }
  return n;
}

// A simple normalized key for a written TypeNode, or undefined when open/complex.
function typeNodeKey(
  t: Ref<TypeNode>,
  typeParams: Ref<Set<string>>,
): string | undefined {
  if (t.kind === "ref") {
    if (typeParams.has(t.name) || t.name === "unknown" || t.name === "any")
      return undefined;
    if (t.name === "f64") return "number";
    if ((t.name === "Ref" || t.name === "Mut") && t.args.length > 0)
      return typeNodeKey(t.args[0]!, typeParams);
    if (t.args.length === 0) return plainName(t.name);
    return undefined;
  }
  if (t.kind === "array") {
    const el = typeNodeKey(t.element, typeParams);
    return el === undefined ? undefined : `${el}[]`;
  }
  return undefined;
}

// Whether a resolved Type (or fallback TypeNode) is compatible with an interface member's written TypeNode.
function typeFits(
  typing: Ref<Typing>,
  want: Ref<TypeNode | undefined>,
  actualType: Type | undefined,
  actualNode: Ref<TypeNode | undefined>,
  typeParams: Ref<Set<string>>,
): boolean {
  if (want === undefined) return true;
  const wantKey = typeNodeKey(want!, typeParams);
  if (wantKey === undefined) return true;
  if (actualType !== undefined) {
    let at: Type = actualType!;
    const r = typing.recOf(at);
    if (r?.kind === "ref") at = r.to;
    const r2 = typing.recOf(at);
    if (r2?.kind === "literal") at = typing.baseOf(at as LiteralType);
    if (typing.kindOf(at) === "class") {
      let cur: ClassType | undefined = at as ClassType;
      while (cur !== undefined) {
        const cr = typing.recClass(cur!);
        if (plainName(cr.generic?.name ?? cr.name) === wantKey) return true;
        cur = cr.base;
      }
    }
    const shown = plainName(typing.show(at));
    if (shown === wantKey) return true;
    return false;
  }
  if (actualNode === undefined) return true;
  const actualKey = typeNodeKey(actualNode!, new Set<string>());
  return actualKey === undefined || actualKey === wantKey;
}

// The members of the interface named `name` with those of the interfaces it extends.
function membersWanted(
  shapes: Ref<Shape[]>,
  name: string,
  depth: usize,
): Wanted[] {
  let out: Wanted[] = [];
  const shape = shapes.find((s) => s.name === name);
  if (shape === undefined || depth > 16) return out;
  for (const w of shape!.members) out.push(w.clone());
  for (const b of shape!.bases)
    for (const w of membersWanted(shapes, b, depth + 1)) out.push(w.clone());
  return out;
}

// Where class `info` or a class it extends declares a public member standing for `w`, checking
// member types against the checker's resolved types when available.
function memberOf(
  arenas: Ref<Arenas>,
  typing: Ref<Typing>,
  bodyInstances: Ref<Map<BodyId, InstanceId>>,
  modules: Ref<Module[]>,
  sources: Ref<Source[]>,
  info: Ref<ClassInfo>,
  w: Ref<Wanted>,
  typeParams: Ref<Set<string>>,
): Declared | undefined {
  if (w.method) {
    const id = inheritedId(arenas, info, "methods", w.name);
    if (id === undefined) return undefined;
    const body = arenas.bodyOf(id!);
    if ((body.access ?? "public") !== "public") return undefined;
    if (w.params < requiredArity(body.params) || w.params > arity(body.params))
      return undefined;
    const instId = bodyInstances.get(body.copyOf ?? id!);
    const retType: Type | undefined =
      instId === undefined ? undefined : arenas.instanceOf(instId!).returns;
    if (!typeFits(typing, w.returns, retType, body.returnType, typeParams))
      return undefined;
    if (w.paramTypes !== undefined) {
      let classParams: (TypeNode | undefined)[] = [];
      for (const p of body.params) {
        if (p.pattern.kind === "ident" && p.pattern.name === "this") continue;
        classParams.push(p.type === undefined ? undefined : p.type!.clone());
      }
      for (
        let i: usize = 0;
        i < w.paramTypes!.length && i < classParams.length;
        i++
      ) {
        if (
          !typeFits(
            typing,
            w.paramTypes![i]!,
            undefined,
            classParams[i]!,
            typeParams,
          )
        )
          return undefined;
      }
    }
    return fnOf(arenas, id!, modules, sources)?.decl;
  }
  const getter = inheritedId(arenas, info, "getters", w.name);
  if (
    getter !== undefined &&
    (arenas.bodyOf(getter!).access ?? "public") === "public"
  ) {
    const body = arenas.bodyOf(getter!);
    const instId = bodyInstances.get(body.copyOf ?? getter!);
    const retType: Type | undefined =
      instId === undefined ? undefined : arenas.instanceOf(instId!).returns;
    if (!typeFits(typing, w.returns, retType, body.returnType, typeParams))
      return undefined;
    return fnOf(arenas, getter!, modules, sources)?.decl;
  }
  let at: ClassId | undefined = info.classId;
  while (at !== undefined) {
    const c: Ref<ClassInfo> = arenas.classOf(at!);
    for (const f of c.fields) {
      if (f.name !== w.name) continue;
      if (f.access !== "public") return undefined;
      const cr = typing.recClass(c.type);
      const resolved = cr.fields.find((cf) => cf.name === f.name);
      const fieldType: Type | undefined =
        resolved === undefined ? undefined : resolved!.type;
      if (!typeFits(typing, w.returns, fieldType, f.type, typeParams))
        return undefined;
      const start = here(sources, f.start);
      return { start, end: start + f.name.length };
    }
    at = c.base;
  }
  return undefined;
}

// Each interface's name and the node of a class's declaration, as `I 12`, that the program passes as it:
// a generic function's type argument for a parameter bounded by the interface, implicit ones
// included, and a value made a `Dyn` of it.
function usedAs(
  checked: Ref<Checked>,
  classes: Ref<TypeMap<ClassType, ClassId>>,
): Set<string> {
  const arenas: Ref<Arenas> = checked.tables.arenas;
  const typing: Ref<Typing> = checked.tables.typing;
  let out = new Set<string>();
  let definitions = new Map<BodyId, InstanceId>();
  for (let i: usize = 1; i <= arenas.instanceCount(); i++) {
    const instance = arenas.instanceOf(i as InstanceId);
    if (!instance.concrete && instance.bindings.size > 0)
      definitions.set(instance.body, i as InstanceId);
  }
  for (let i: usize = 1; i <= arenas.instanceCount(); i++) {
    const instance = arenas.instanceOf(i as InstanceId);
    if (!instance.concrete) continue;
    // An instance checked on a copy of its own has the definition of the body it copied.
    const copied = arenas.bodyOf(instance.body).copyOf;
    const definition =
      definitions.get(instance.body) ??
      (copied !== undefined ? definitions.get(copied!) : undefined);
    if (definition !== undefined) {
      for (const [name, placeholder] of arenas.instanceOf(definition!)
        .bindings) {
        const p = typing.recOf(placeholder);
        if (p?.kind !== "param" || p.bound === undefined) continue;
        const given = instance.bindings.get(name);
        if (given !== undefined)
          mark(typing, arenas, classes, out, p.bound!, given!);
      }
    }
    for (const [e, to] of instance.coercions.entries()) {
      const d = typing.recOf(to);
      const given = instance.types.getById(e.id);
      if (d?.kind === "dyn" && given !== undefined)
        mark(typing, arenas, classes, out, d.of, given!);
    }
  }
  return out;
}

// Records class `given`, through a reference, as passed for `trait` when `trait` is an interface.
function mark(
  typing: Ref<Typing>,
  arenas: Ref<Arenas>,
  classes: Ref<TypeMap<ClassType, ClassId>>,
  out: Mut<Set<string>>,
  trait: Type,
  given: Type,
) {
  const i = typing.recOf(trait);
  if (i?.kind !== "interface") return;
  let at = given;
  const r = typing.recOf(at);
  if (r?.kind === "ref") at = r.to;
  const id =
    typing.kindOf(at) === "class" ? classes.get(at as ClassType) : undefined;
  if (id === undefined) return;
  out.add(`${i.generic?.name ?? i.name} ${arenas.classNodeOf(id!).id}`);
}

// A method's, accessor's or static's own name, from the name its body is registered under.
function memberName(name: string): string {
  const parts = name.split(".");
  const last = parts[parts.length - 1]!;
  for (const prefix of ["static ", "get ", "set ", "const "])
    if (last.startsWith(prefix))
      return plainName(shownName(last.slice(prefix.length as i64)));
  return plainName(shownName(last));
}

// The body an instance runs, by the member it copies when it is a copy, as a function; undefined
// for a closure, whose calls are calls of the local holding it, which `locals` covers.
function targetOf(
  arenas: Ref<Arenas>,
  called: InstanceId,
  modules: Ref<Module[]>,
  sources: Ref<Source[]>,
): Fn | undefined {
  return fnOf(arenas, arenas.instanceOf(called).body, modules, sources);
}

// The function whose code a body is: a closure's calls are the function's it is written in.
function callerOf(
  arenas: Ref<Arenas>,
  id: BodyId,
  modules: Ref<Module[]>,
  sources: Ref<Source[]>,
): Fn | undefined {
  let at = id;
  while (arenas.bodyOf(at).closure !== undefined)
    at = arenas.instanceOf(arenas.bodyOf(at).closure!.parent).body;
  return fnOf(arenas, at, modules, sources);
}

// A body as a function, by the member it copies when it is a copy, so a generic's instances and a
// template's copies are one function; undefined for a closure.
function fnOf(
  arenas: Ref<Arenas>,
  id: BodyId,
  modules: Ref<Module[]>,
  sources: Ref<Source[]>,
): Fn | undefined {
  let bodyId = id;
  const copied = arenas.bodyOf(bodyId).copyOf;
  if (copied !== undefined) bodyId = copied!;
  const body = arenas.bodyOf(bodyId);
  if (body.closure !== undefined) return undefined;
  const name = memberName(body.name);
  const kind: usize =
    body.self?.constructor === true ? 9 : body.owner !== undefined ? 6 : 12;
  return {
    name,
    kind,
    decl: named(modules, sources, body.start, body.end, name),
    span: { start: here(sources, body.start), end: here(sources, body.end) },
  };
}

// Where a call, `new` or accessor read the calls table keeps names what it runs.
function siteCallee(
  modules: Ref<Module[]>,
  sources: Ref<Source[]>,
  s: Ref<Site>,
  name: string,
): Declared | undefined {
  if (s.callee !== undefined) {
    const c: Ref<Callee> = s.callee!;
    if (c.kind === "member" && c.objectEnd !== undefined)
      return named(modules, sources, c.objectEnd!, c.end, c.name ?? name);
    if (c.kind === "ident" || c.kind === "super")
      return namedOr(modules, sources, c, name);
    return undefined;
  }
  if (s.kind === "member" && s.object !== undefined)
    return named(modules, sources, s.object!.end, s.end, s.name ?? name);
  if (s.kind === "ident") return namedOr(modules, sources, s, name);
  return undefined;
}

// Where `name` is written in `at`, as a module's member is in `lib.f`, or all of it.
function namedOr(
  modules: Ref<Module[]>,
  sources: Ref<Source[]>,
  at: Ref<{ start: usize; end: usize }>,
  name: string,
): Declared {
  const found = named(modules, sources, at.start, at.end, name);
  return found.end > found.start
    ? found
    : { start: here(sources, at.start), end: here(sources, at.end) };
}

function spanOf(w: Ref<{ name: string; start: usize }>): Declared {
  return { start: w.start, end: w.start + w.name.length };
}

// Where a specifier writes the other name it gives.
function aliasOf(sources: Ref<Source[]>, s: Ref<Specifier>): Declared {
  const end = here(sources, s.end);
  return { start: end - (s.alias ?? s.name).length, end };
}

// What `name` means where `w` is: what the nearest scope around it declares, or what the file
// imports; undefined for a variable, which is the check's to tell.
function meaning(
  mentions: Ref<Mentions>,
  modules: Ref<Module[]>,
  sources: Ref<Source[]>,
  w: Ref<Mention>,
  name: string,
): Declared | undefined {
  let best: Scoped | undefined = undefined;
  for (const s of mentions.scoped.get(name) ?? []) {
    if (w.from < s.from || w.from >= s.to) continue;
    if (w.space === "type" && ["variable", "value"].includes(s.space)) continue;
    if ((w.space === "label") !== (s.space === "label")) continue;
    if (best === undefined || s.to - s.from < best!.to - best!.from)
      best = s.clone();
  }
  if (best !== undefined)
    return best!.space === "variable" && w.space !== "param"
      ? undefined
      : spanOf(best!);
  if (w.space === "label" || w.space === "param") return undefined;
  const m = moduleAt(modules, w.from);
  return m === undefined
    ? undefined
    : declaredFor(modules, sources, m!, name, 0, true);
}

// The member `name` of the enum, namespace or interface whose name is at `owner`, or that one it
// extends has.
function memberAt(
  mentions: Ref<Mentions>,
  owner: usize,
  name: string,
  depth: usize = 0,
): Declared | undefined {
  for (const [of, w] of mentions.members.get(name) ?? [])
    if (of === owner) return spanOf(w);
  if (depth > 16) return undefined;
  for (const [of, bases] of mentions.owners) {
    if (of.start !== owner) continue;
    for (const b of bases) {
      const above = ownerNamed(mentions, b);
      const found =
        above === undefined
          ? undefined
          : memberAt(mentions, above!, name, depth + 1);
      if (found !== undefined) return found;
    }
  }
  return undefined;
}

// The name as its declaration writes it: linking and lifting write `N-fsh2`, `N@3` and `Space::N`
// for one written `N`.
function plainName(name: string): string {
  return name
    .replace(/<[^]*$/, "")
    .replace(/^.*(::|\.)/, "")
    .replace(/(@\d+|-fsh\d+)+$/, "");
}

// A local's name as the source writes it: linking renames one that hides an import too.
function sourceName(name: string): string {
  return name.includes("-fsh") ? plainName(name) : name;
}

// Where each interface and enum of `program`, a checked one, is declared, by the name linking and
// lifting gave it.
export function loweredNames(
  modules: Ref<Module[]>,
  sources: Ref<Source[]>,
  program: Ref<Stmt[]>,
): Map<string, usize> {
  let out = new Map<string, usize>();
  for (const s of program)
    if (
      (s.kind === "interface" || s.kind === "enum" || s.kind === "typeAlias") &&
      s.start < STD_BASE
    )
      out.set(
        s.name.clone(),
        named(modules, sources, s.start, s.end, plainName(s.name)).start,
      );
  return out;
}

// Where the only enum or interface the check calls `name` is declared.
function ownerNamed(mentions: Ref<Mentions>, name: string): usize | undefined {
  const known = mentions.lowered.get(name);
  if (known !== undefined) return known;
  const plain = plainName(name);
  const found = mentions.owners.filter((o) => o[0].name === plain);
  return found.length === 1 ? found[0]![0].start : undefined;
}

// The file the module at `base` names as `specifier`.
function moduleNamed(
  modules: Ref<Module[]>,
  base: usize,
  specifier: string,
): Ref<Module> | undefined {
  const m = loadedAt(modules, base);
  if (m === undefined) return undefined;
  for (const s of m!.statements)
    if (s.kind === "import" && s.module === specifier)
      return loadedAt(modules, m!.targets.get(s)?.base);
  return undefined;
}

// The names of the members a class itself declares, a static one's after `static `.
function memberNames(info: Ref<ClassInfo>): Set<string> {
  let out = new Set<string>();
  for (const f of info.fields) out.add(shownName(f.name));
  for (const a of info.abstracts) out.add(a.name);
  for (const name of info.methods.keys()) out.add(shownName(name));
  for (const name of info.getters.keys()) out.add(shownName(name));
  for (const name of info.setters.keys()) out.add(shownName(name));
  for (const name of info.staticFields.keys())
    out.add(`static ${shownName(name)}`);
  for (const name of info.statics.keys())
    out.add(`static ${shownName(name.replace(/^[gs]et /, ""))}`);
  return out;
}

// Where a class itself declares `name`, as `memberNames` writes it.
function ownMembers(
  arenas: Ref<Arenas>,
  modules: Ref<Module[]>,
  sources: Ref<Source[]>,
  info: Ref<ClassInfo>,
  name: string,
): Declared[] {
  let out: Declared[] = [];
  const fixed = name.startsWith("static ");
  const plain = fixed ? name.slice("static ".length as i64) : name;
  // A private name its bases declare too is kept apart from theirs by the class's own.
  const keys = plain.startsWith("#")
    ? [plain, `${plain}@${arenas.classNodeOf(info.classId).name ?? ""}`]
    : [plain];
  for (const key of keys) {
    const bodies = fixed
      ? [
          info.statics.get(key),
          info.statics.get(`get ${key}`),
          info.statics.get(`set ${key}`),
        ]
      : [info.methods.get(key), info.getters.get(key), info.setters.get(key)];
    for (const b of bodies) {
      if (b === undefined) continue;
      const decl = fnOf(arenas, b!, modules, sources)?.decl;
      if (decl !== undefined) out.push(decl!);
    }
    const field = fixed ? info.staticFields.get(key) : undefined;
    if (field !== undefined)
      out.push(named(modules, sources, field!.start, field!.end, plain));
    if (!fixed) {
      for (const f of info.fields)
        if (f.name === key)
          out.push(named(modules, sources, f.start, f.end, plain));
      for (const a of info.abstracts)
        if (a.name === key)
          out.push(named(modules, sources, a.start, a.end, plain));
    }
  }
  return out.filter((d) => d.end > d.start);
}

// Where a call, `new` or accessor read names what it runs.
function calleeOf(
  modules: Ref<Module[]>,
  sources: Ref<Source[]>,
  e: Ref<Expr>,
  name: string,
): Declared | undefined {
  if (e.kind === "call" || e.kind === "new") {
    const callee: Ref<Expr> = e.callee;
    if (callee.kind === "member")
      return named(
        modules,
        sources,
        callee.object.end,
        callee.end,
        callee.name,
      );
    if (callee.kind === "ident" || callee.kind === "super")
      return {
        start: here(sources, callee.start),
        end: here(sources, callee.end),
      };
    return undefined;
  }
  if (e.kind === "member")
    return named(modules, sources, e.object.end, e.end, e.name);
  if (e.kind === "assign" && e.target.kind === "member")
    return named(modules, sources, e.target.object.end, e.target.end, name);
  return undefined;
}

// The declarations a read of `name` off a value of type `t` may name, through references, unions and
// what a type parameter is bounded by; `other` when it may be an object type's property or std's.
function membersNamed(
  checked: Ref<Checked>,
  sources: Ref<Source[]>,
  modules: Ref<Module[]>,
  classes: Ref<TypeMap<ClassType, ClassId>>,
  mentions: Ref<Mentions>,
  t: Type,
  name: string,
): { decls: Declared[]; other: boolean } {
  const typing: Ref<Typing> = checked.tables.typing;
  const arenas: Ref<Arenas> = checked.tables.arenas;
  let decls: Declared[] = [];
  let other = false;
  let next: Type[] = [t];
  for (let i: usize = 0; i < next.length && i < 64; i++) {
    const r = typing.recOf(next[i]!);
    if (r === undefined) {
      if (next[i]! !== "null" && next[i]! !== "void") other = true;
    } else if (r.kind === "ref") next.push(r.to);
    else if (r.kind === "dyn" || r.kind === "shared") next.push(r.of);
    else if (r.kind === "union") for (const m of r.members) next.push(m);
    else if (r.kind === "param") {
      if (r.bound !== undefined) next.push(r.bound!);
      if (r.concrete !== undefined) next.push(r.concrete!);
    } else if (r.kind === "interface") {
      const owner = ownerNamed(mentions, r.generic?.name ?? r.name);
      const found =
        owner === undefined ? undefined : memberAt(mentions, owner!, name);
      if (found !== undefined) decls.push(found!);
      else if (owner !== undefined) other = true;
    } else if (r.kind === "class") {
      let id = classes.get(next[i]! as ClassType);
      let found = false;
      while (id !== undefined && !found) {
        const info: Ref<ClassInfo> = arenas.classOf(id!);
        for (const d of ownMembers(arenas, modules, sources, info, name)) {
          found = true;
          decls.push(d.clone());
        }
        id = info.base;
      }
      if (!found) other = true;
    } else other = true;
  }
  return { decls, other };
}

// The check's text from `first` to `last`, within one module.
function textOf(modules: Ref<Module[]>, first: usize, last: usize): string {
  for (const m of modules) {
    if (first < m.base || last > m.base + m.src.length) continue;
    return m.src.slice((first - m.base) as i64, (last - m.base) as i64);
  }
  return "";
}

// Where an offset of the check is in its file's text now, in the program's offsets.
export function here(sources: Ref<Source[]>, at: usize): usize {
  const offset = placeOf(sources, at);
  for (let i = sources.length; i > 0; i--) {
    const s: Ref<Source> = sources[i - 1]!;
    if (offset >= s.base) return s.base + movedOffset(s, offset - s.base);
  }
  return offset;
}

// Where `name` is first written within the check's span `first..last`, as a whole word, in the text
// now, or the start of the span when it isn't; `quoted` looks for it as a string literal's text.
function named(
  modules: Ref<Module[]>,
  sources: Ref<Source[]>,
  first: usize,
  last: usize,
  name: string,
  quoted = false,
): Declared {
  const start = here(sources, first);
  const end = Math.max(here(sources, last), start);
  for (const m of modules) {
    let src = m.src;
    for (const f of sources) if (f.base === m.base) src = f.src;
    if (start < m.base || start > m.base + src.length) continue;
    // Searched in place, and never past the span: a call's target spans the callee's whole body.
    const lo = (start - m.base) as i64;
    const hi = (Math.min(end, m.base + src.length) - m.base) as i64;
    for (let at = lo; at + (name.length as i64) <= hi; at++) {
      const c = src.charAt(at);
      if (c === "/" && (src.startsWith("//", at) || src.startsWith("/*", at))) {
        const line = src.startsWith("//", at);
        const past = src.indexOf(line ? "\n" : "*/", at + 2);
        if (past < 0) break;
        at = past;
        continue;
      }
      if (!quoted && (c === '"' || c === "'")) {
        const past = src.indexOf(c, at + 1);
        if (past < 0) break;
        at = past;
        continue;
      }
      if (!src.startsWith(name, at)) continue;
      const before = at === lo ? "" : src.charAt(at - 1);
      const after =
        at + (name.length as i64) === hi
          ? ""
          : src.charAt(at + (name.length as i64));
      const word = quoted
        ? before === '"' || before === "'"
        : !/[\w$#]/.test(before) && !/[\w$]/.test(after);
      if (word)
        return {
          start: m.base + (at as usize),
          end: m.base + (at as usize) + name.length,
        };
    }
    break;
  }
  return { start, end: start };
}

// A binding or parameter written with a type named by itself, as in `p: Point`, by where its name
// starts.
function annotated(n: AnyNode): { at: usize; name: string } | undefined {
  if (n.of === "declarator" && n.node.target.kind === "ident")
    return refName(n.node.target.start, n.node.type);
  if (n.of === "param" && n.node.pattern.kind === "ident")
    return refName(n.node.pattern.start, n.node.type);
  return undefined;
}

function refName(
  at: usize,
  t: Ref<TypeNode | undefined>,
): { at: usize; name: string } | undefined {
  if (t === undefined) return undefined;
  const r: Ref<TypeNode> = t!;
  if (r.kind !== "ref" || r.name.includes(".")) return undefined;
  return { at, name: r.name };
}

// The module holding the program offset `at`.
function moduleAt(modules: Ref<Module[]>, at: usize): Ref<Module> | undefined {
  let best: i64 = -1;
  for (let i: usize = 0; i < modules.length; i++) {
    const b = modules[i]!.base;
    if (b <= at && (best < 0 || b > modules[best as usize]!.base))
      best = i as i64;
  }
  return best < 0 ? undefined : modules[best as usize]!;
}

// The program's declaration of the type `name`, as the module at `offset` sees it, else as any of
// the program's own modules declares it.
function typeNamed(
  modules: Ref<Module[]>,
  sources: Ref<Source[]>,
  offset: usize,
  name: string,
): Declared | undefined {
  const m = moduleAt(modules, placeOf(sources, offset));
  if (m !== undefined && !m!.path.startsWith("std:")) {
    const seen = declaredFor(modules, sources, m!, name);
    if (seen !== undefined) return seen;
  }
  for (const other of modules) {
    if (other.path.startsWith("std:")) continue;
    const found = topLevel(modules, sources, other, name);
    if (found !== undefined) return found;
  }
  return undefined;
}

// What `name` names in module `m`: its own top-level declaration, or the declaration of the name it
// imports as `name`; `renamed` stops at the first import or export giving it another name.
export function declaredFor(
  modules: Ref<Module[]>,
  sources: Ref<Source[]>,
  m: Ref<Module>,
  name: string,
  depth: usize = 0,
  renamed = false,
): Declared | undefined {
  const own = topLevel(modules, sources, m, name);
  if (own !== undefined) return own;
  for (const s of m.statements) {
    if (s.kind !== "import" || s.named === undefined) continue;
    const target = loadedAt(modules, m.targets.get(s)?.base);
    if (target === undefined) continue;
    for (const spec of s.named!)
      if ((spec.alias ?? spec.name) === name)
        return renamed && spec.alias !== undefined
          ? aliasOf(sources, spec)
          : exported(modules, sources, target!, spec.name, depth + 1, renamed);
  }
  return undefined;
}

// The declaration module `m` exports as `name`: its own, or one it re-exports, followed through
// the files re-exporting it.
function exported(
  modules: Ref<Module[]>,
  sources: Ref<Source[]>,
  m: Ref<Module>,
  name: string,
  depth: usize,
  renamed = false,
): Declared | undefined {
  const own = topLevel(modules, sources, m, name);
  if (own !== undefined || depth > 16) return own;
  for (const s of m.statements) {
    if (s.kind === "exportNamed") {
      for (const spec of s.specifiers) {
        if ((spec.alias ?? spec.name) !== name) continue;
        if (renamed && spec.alias !== undefined) return aliasOf(sources, spec);
        const target = loadedAt(modules, m.targets.get(s)?.base);
        if (s.module === undefined)
          return declaredFor(
            modules,
            sources,
            m,
            spec.name,
            depth + 1,
            renamed,
          );
        return target === undefined
          ? undefined
          : exported(modules, sources, target!, spec.name, depth + 1, renamed);
      }
    } else if (s.kind === "exportAll" && s.alias === undefined) {
      const target = loadedAt(modules, m.targets.get(s)?.base);
      const found =
        target === undefined
          ? undefined
          : exported(modules, sources, target!, name, depth + 1, renamed);
      if (found !== undefined) return found;
    }
  }
  return undefined;
}

// The module loaded at `base`: an import's or re-export's target as loaded, since the targets table
// holds each as it was before its own statements were read.
function loadedAt(
  modules: Ref<Module[]>,
  base: usize | undefined,
): Ref<Module> | undefined {
  if (base === undefined) return undefined;
  for (let i: usize = 0; i < modules.length; i++)
    if (modules[i]!.base === base) return modules[i]!;
  return undefined;
}

// A module's top-level declaration of `name`, exported or not.
export function topLevel(
  modules: Ref<Module[]>,
  sources: Ref<Source[]>,
  m: Ref<Module>,
  name: string,
): Declared | undefined {
  for (const s of m.statements) {
    const found = declares(s, name);
    if (found)
      return named(
        modules,
        sources,
        s.start,
        s.end,
        name === "default" ? "default" : name,
      );
  }
  return undefined;
}

export function declares(s: Ref<Stmt>, name: string): boolean {
  if (s.kind === "export") return declares(s.body, name);
  if (s.kind === "exportDefault") return name === "default";
  if (
    s.kind === "function" ||
    s.kind === "typeAlias" ||
    s.kind === "interface" ||
    s.kind === "enum"
  )
    return s.name === name;
  if (s.kind === "class") return s.name === name;
  if (s.kind === "let") {
    for (const d of s.declarations)
      if (d.target.kind === "ident" && d.target.name === name) return true;
  }
  return false;
}

// A member completion offers: a field, a method, an accessor read as a property, or an enum's member.
export type Member = {
  name: string;
  kind: "field" | "method" | "property" | "enumMember";
  type?: Type;
};

// The members of the enum `name` declared at a module's top level, exported or not, by where each
// is written.
function enumMembers(
  modules: Ref<Module[]>,
  name: string,
): { name: string; start: usize; end: usize }[] {
  for (const m of modules) {
    for (const s of m.statements) {
      const found = enumIn(s, name);
      if (found.length > 0) return found;
    }
  }
  return [];
}

function enumIn(
  s: Ref<Stmt>,
  name: string,
): { name: string; start: usize; end: usize }[] {
  if (s.kind === "export") return enumIn(s.body, name);
  if (s.kind !== "enum" || s.name !== name) return [];
  return s.members.map((m) => ({ name: m.name, start: m.start, end: m.end }));
}

// The members a value of type `t` offers after `.` at `offset`. A private or `#` member is offered
// only inside its own class, where using it compiles, and std's `__` names never are. A string's,
// an array's, a Map's or a Set's are the checker's own; reading them interns types, hence `Mut`.
export function membersOf(
  checked: Mut<Checked>,
  given: Type,
  offset: usize,
): Member[] {
  // A string literal's type is the literal; its members are a string's.
  const t = checked.tables.typing.widenLet(given);
  const builtin = builtinMembers(checked.tables.typing, t);
  if (builtin !== undefined) {
    let out: Member[] = [];
    for (const p of builtin!.properties) {
      let m: Member = { name: p, kind: "property" };
      if (p === "length" || p === "capacity" || p === "size") m.type = "usize";
      out.push(m);
    }
    let methods = builtin!.methods.clone();
    methods.sort();
    for (const name of methods) out.push({ name, kind: "method" });
    return out;
  }
  const typing: Ref<Typing> = checked.tables.typing;
  let at: Type = t;
  const r = typing.recOf(at);
  if (r?.kind === "ref") at = r.to;
  const d = typing.recOf(at);
  if (d?.kind === "dyn") at = d.of;
  let out: Member[] = [];
  const kind = typing.kindOf(at);
  if (kind === "class") {
    const arenas: Ref<Arenas> = checked.tables.arenas;
    let id: ClassId | undefined = undefined;
    for (let c: usize = 1; c <= arenas.classCount(); c++)
      if (arenas.classOf(c as ClassId).type === at) id = c as ClassId;
    while (id !== undefined) {
      const info: Ref<ClassInfo> = arenas.classOf(id!);
      const inside = within(checked, offset, arenas.classNodeOf(id!).id);
      const fields = typing.fieldsOf(info.type);
      for (const f of info.fields) {
        if (!offered(f.name, f.access, inside)) continue;
        const typed = fields.find((x) => x.name === f.name);
        let m: Member = { name: f.name, kind: "field" };
        if (typed !== undefined) m.type = typed!.type;
        out.push(m);
      }
      for (const [name, body] of info.methods)
        if (offered(name, arenas.bodyOf(body).access, inside))
          out.push({ name, kind: "method" });
      for (const [name, body] of info.getters)
        if (offered(name, arenas.bodyOf(body).access, inside))
          out.push({ name, kind: "property" });
      id = info.base;
    }
    return unique(out);
  }
  if (kind === "interface") {
    const i = typing.recOf(at);
    if (i?.kind === "interface") {
      for (const f of i.fields)
        if (offered(f.name, f.access, false))
          out.push({ name: f.name, kind: "field", type: f.type });
      for (const m of i.methods)
        if (offered(m.name, undefined, false))
          out.push({ name: m.name, kind: "method" });
    }
    return unique(out);
  }
  if (typeof at === "string") return [];
  for (const f of typing.fieldsOf(at as Exclude<Type, string>))
    if (offered(f.name, f.access, false))
      out.push({ name: f.name, kind: "field", type: f.type });
  return unique(out);
}

// The statics of the class named `name`: its static methods and accessors and its static fields;
// or the members of the enum named `name`.
export function staticsOf(
  checked: Ref<Checked>,
  modules: Ref<Module[]>,
  name: string,
  offset: usize,
): Member[] {
  const arenas: Ref<Arenas> = checked.tables.arenas;
  let out: Member[] = [];
  for (let c: usize = 1; c <= arenas.classCount(); c++) {
    const info: Ref<ClassInfo> = arenas.classOf(c as ClassId);
    if (arenas.classNodeOf(c as ClassId).name !== name) continue;
    const inside = within(checked, offset, arenas.classNodeOf(c as ClassId).id);
    for (const [key, body] of info.statics) {
      const accessor = key.startsWith("get ") || key.startsWith("set ");
      const shown = accessor ? key.slice(4) : key;
      const kind: Member["kind"] = accessor ? "property" : "method";
      if (offered(shown, arenas.bodyOf(body).access, inside))
        out.push({ name: shown, kind });
    }
    for (const [key, f] of info.staticFields)
      if (offered(key, f.access, inside))
        out.push({ name: key, kind: "field" });
    return unique(out);
  }
  for (const m of enumMembers(modules, name))
    out.push({ name: m.name, kind: "enumMember" });
  return unique(out);
}

function offered(
  name: string,
  access: string | undefined,
  inside: boolean,
): boolean {
  if (name.startsWith("__") || name === "constructor") return false;
  return inside || (access !== "private" && !name.startsWith("#"));
}

// Whether `offset` is within a constructor, method or accessor of the class declared by `node`.
function within(checked: Ref<Checked>, offset: usize, node: usize): boolean {
  const arenas: Ref<Arenas> = checked.tables.arenas;
  for (let b: usize = 1; b <= arenas.bodyCount(); b++) {
    const body = arenas.bodyOf(b as BodyId);
    if (body.owner === undefined || body.start > offset || offset > body.end)
      continue;
    for (let c: usize = 1; c <= arenas.classCount(); c++) {
      const info: Ref<ClassInfo> = arenas.classOf(c as ClassId);
      if (
        info.type === body.owner! &&
        arenas.classNodeOf(c as ClassId).id === node
      )
        return true;
    }
  }
  return false;
}

// A member a class and the class it extends both declare is offered once.
function unique(members: Member[]): Member[] {
  let seen = new Set<string>();
  let out: Member[] = [];
  let rest = members;
  while (rest.length > 0) {
    const m = rest.shift()!;
    if (seen.has(m.name)) continue;
    seen.add(m.name);
    out.push(m);
  }
  return out;
}
