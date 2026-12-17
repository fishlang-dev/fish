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
import { movedOffset, type Source } from "./diag.fsh";
import type { Module } from "./modules.fsh";
import { walk, type Callee, type Site } from "./nodes.fsh";
import type { AnyNode } from "./walk.fsh";
import type {
  Expr,
  Interface,
  Param,
  Pattern,
  Stmt,
  TypeNode,
} from "./parser.fsh";
import {
  TypeMap,
  idOf,
  type ClassType,
  type Type,
  type Typing,
} from "./typing.fsh";
import { builtinMembers } from "./context.fsh";
import { inheritedId } from "./classes.fsh";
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
};
type Shape = {
  name: string;
  decl: Declared;
  members: Wanted[];
  bases: string[];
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
  // The declaration of each class the program declares, and of each type it spells by a name it
  // declares, by the type's id.
  typeDecls: Map<usize, Declared>;
  // Where each shorthand property or destructured name, as in `{ x }`, starts: its key and its
  // value are one name, so renaming one keeps the other by writing `x: y`.
  shorthands: Set<usize>;

  constructor(
    checked: Ref<Checked>,
    modules: Ref<Module[]>,
    sources: Ref<Source[]>,
  ) {
    this.typed = [];
    this.uses = [];
    this.decls = new Map<usize, Declared>();
    this.files = [];
    this.fns = new Map<usize, Fn>();
    this.calls = [];
    this.links = [];
    this.typeDecls = new Map<usize, Declared>();
    this.shorthands = new Set<usize>();
    for (const f of sources)
      this.files.push({ base: f.base, src: f.src, file: f.file });
    this.read(checked, modules, sources);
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
    for (let i: usize = 1; i <= arenas.instanceCount(); i++) {
      const instance = arenas.instanceOf(i as InstanceId);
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
      for (const [node, local] of instance.locals.entries()) {
        if (!checked.tables.declarations.has(node.id)) continue;
        localDecls.set(
          local,
          named(
            modules,
            sources,
            node.start,
            node.end,
            arenas.localOf(local).name,
          ),
        );
      }
    }
    let seen = new Set<string>();
    for (let i: usize = 1; i <= arenas.instanceCount(); i++) {
      const instance = arenas.instanceOf(i as InstanceId);
      const caller = callerOf(arenas, instance.body, modules, sources);
      for (const [e, t] of instance.types.entries())
        this.statics(seen, checked, modules, sources, e, t);
      for (const [node, local] of instance.locals.entries()) {
        if (checked.tables.declarations.has(node.id)) continue;
        const decl = localDecls.get(local);
        if (decl !== undefined)
          this.use(
            seen,
            named(
              modules,
              sources,
              node.start,
              node.end,
              arenas.localOf(local).name,
            ),
            decl!,
          );
      }
      for (const [site, called] of instance.calls.entries()) {
        const target = targetOf(arenas, called, modules, sources);
        if (target === undefined) continue;
        const at = siteCallee(modules, sources, site, target!.name);
        if (at === undefined) continue;
        // Reading a top-level constant runs the function computing it, which is no call of the source's.
        if (site.kind === "ident") {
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
      for (const [e] of instance.types.entries()) {
        if (
          e.kind !== "member" ||
          e.object === undefined ||
          e.name === undefined ||
          instance.calls.getById(e.id) !== undefined
        )
          continue;
        const object = instance.types.getById(e.object!.id);
        if (object === undefined) continue;
        const field = fieldOf(checked, sources, classes, object!, e.name!);
        if (field !== undefined)
          this.use(
            seen,
            named(modules, sources, e.object!.end, e.end, e.name!),
            field!,
          );
      }
    }
    for (const m of modules) {
      this.imports(seen, modules, sources, m);
      this.types(seen, modules, sources, m);
      if (m.path.startsWith("std:")) continue;
      let found: usize[] = [];
      for (const s of m.statements) {
        walk({ of: "stmt", node: s }, (n) => {
          if (n.of === "objectProp" && n.node.kind === "shorthand")
            found.push(n.node.start);
          if (n.of !== "patternProp" || typeof n.node.key !== "string") return;
          const value: Ref<Pattern> =
            n.node.value.kind === "default"
              ? n.node.value.target
              : n.node.value;
          if (value.kind === "ident" && value.start === n.node.start)
            found.push(value.start);
        });
      }
      for (const at of found) this.shorthands.add(here(sources, at));
    }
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
      const m = moduleAt(modules, body.start);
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
    if (r.kind === "interface")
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

  // Each interface the program declares, linked to every registry class satisfying it by shape, and
  // each of its members to the class's member, through the classes it extends. A class written
  // `implements I` was checked against it; any other is matched by its public members' names and
  // its methods' parameter counts.
  // ponytail: names and counts only, not member types; comparing types needs the checker's
  // `unsatisfied`, which can instantiate bodies, so it can't run on a finished check.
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
        if (i !== undefined) shapes.push(shapeOf(modules, sources, i!));
      }
    }
    if (shapes.length === 0) return;
    const used = usedAs(checked, classes);
    const arenas: Ref<Arenas> = checked.tables.arenas;
    let done = new Set<usize>();
    for (let c: usize = 1; c <= arenas.classCount(); c++) {
      const info: Ref<ClassInfo> = arenas.classOf(c as ClassId);
      const node = arenas.classNodeOf(c as ClassId);
      if (node.name === undefined) continue;
      const decl = named(modules, sources, node.start, node.end, node.name!);
      if (decl.start >= STD_BASE || done.has(decl.start)) continue;
      done.add(decl.start);
      let claimed = new Set<string>();
      for (const t of node.implements)
        if (t.kind === "ref") claimed.add(t.name);
      for (const shape of shapes) {
        const members = membersWanted(shapes, shape.name, 0);
        const explicit = claimed.has(shape.name);
        if (!explicit && members.length === 0) continue;
        let found: [Declared, Declared][] = [];
        let fits = true;
        for (const w of members) {
          const at = memberOf(arenas, modules, sources, info, w);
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
    e: Ref<Site>,
    t: Type,
  ) {
    if (e.kind !== "member" || e.name === undefined || e.object === undefined)
      return;
    const at = named(modules, sources, e.object!.end, e.end, e.name!);
    const r = checked.tables.typing.recOf(t);
    if (r?.kind === "literal" && r.owner !== undefined) {
      const member = enumMembers(modules, r.owner!.enum).find(
        (m) => m.name === r.owner!.member,
      );
      if (member !== undefined)
        this.use(
          seen,
          at,
          named(modules, sources, member!.start, member!.end, member!.name),
        );
      return;
    }
    const owner = textOf(modules, e.start, e.object!.end);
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
    for (const s of m.statements) {
      if (s.kind !== "import") continue;
      const target = loadedAt(modules, m.targets.get(s)?.base);
      if (target === undefined) continue;
      const quoted = named(modules, sources, s.start, s.end, s.module, true);
      const base = here(sources, target!.base);
      this.use(seen, quoted, { start: base, end: base });
      if (s.named !== undefined) {
        for (const spec of s.named!) {
          const decl = exported(modules, sources, target!, spec.name, 0);
          if (decl !== undefined)
            this.use(
              seen,
              named(modules, sources, spec.start, spec.end, spec.name),
              decl!,
            );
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

  // Each type a module writes, as in `let x: Foo`, `implements Foo`, `type A = Foo` or a class's
  // `extends Foo`, names its declaration in the module or in the file it is imported from; a
  // re-export's module string names its file, and each name it re-exports that file's declaration.
  // std's modules are left out: nothing navigates into them by their types.
  types(
    this: Mut<this>,
    seen: Mut<Set<string>>,
    modules: Ref<Module[]>,
    sources: Ref<Source[]>,
    m: Ref<Module>,
  ) {
    if (m.path.startsWith("std:")) return;
    for (const s of m.statements) {
      if (s.kind === "exportNamed" || s.kind === "exportAll") {
        this.reexports(seen, modules, sources, m, s);
        continue;
      }
      let refs: { name: string; start: usize; end: usize }[] = [];
      let params = new Set<string>();
      walk({ of: "stmt", node: s }, (n) => {
        if (n.of === "typeParam") params.add(n.node.name);
        const ref = written(n);
        if (ref !== undefined) refs.push(ref!);
      });
      // ponytail: a type parameter anywhere in the statement hides a top-level type of its name
      // throughout it; scoping each parameter to its own declaration would need a scoped walk.
      for (const r of refs) {
        if (params.has(r.name)) continue;
        const decl = declaredFor(modules, sources, m, r.name);
        if (decl !== undefined)
          this.use(
            seen,
            named(modules, sources, r.start, r.end, r.name),
            decl!,
          );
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
      const decl =
        s.module === undefined
          ? declaredFor(modules, sources, m, spec.name)
          : target === undefined
            ? undefined
            : exported(modules, sources, target!, spec.name, 0);
      if (decl !== undefined)
        this.use(
          seen,
          named(modules, sources, spec.start, spec.end, spec.name),
          decl!,
        );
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
    let best: i64 = -1;
    for (let i: usize = 0; i < this.uses.length; i++) {
      const u: Ref<Use> = this.uses[i]!;
      if (u.start > offset || offset > u.end) continue;
      if (
        best < 0 ||
        u.end - u.start <
          this.uses[best as usize]!.end - this.uses[best as usize]!.start
      )
        best = i as i64;
    }
    if (best >= 0)
      return {
        start: this.uses[best as usize]!.decl.start,
        end: this.uses[best as usize]!.decl.end,
      };
    for (const d of this.decls.values())
      if (d.start <= offset && offset <= d.end && d.end > d.start)
        return { start: d.start, end: d.end };
    return undefined;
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
  i: Ref<Interface>,
): Shape {
  let members: Wanted[] = [];
  for (const m of i.members) {
    if (m.kind === "property" || m.kind === "get" || m.kind === "method") {
      if (
        typeof m.name !== "string" ||
        (m.kind === "method" && m.static === true)
      )
        continue;
      const name = (m.name as string).clone();
      const method = m.kind === "method";
      const params = m.kind === "method" ? arity(m.params) : 0;
      const optional =
        m.kind === "property" || m.kind === "method" ? m.optional : false;
      members.push({
        name,
        method,
        params,
        optional,
        decl: named(modules, sources, m.start, m.end, name),
      });
    }
  }
  let bases: string[] = [];
  for (const b of i.extends) if (b.kind === "ref") bases.push(b.name);
  return {
    name: i.name,
    decl: named(modules, sources, i.start, i.end, i.name),
    members,
    bases,
  };
}

// A function's parameters, `this` left out.
function arity(params: Ref<Param[]>): usize {
  let n: usize = 0;
  for (const p of params)
    if (p.pattern.kind !== "ident" || p.pattern.name !== "this") n++;
  return n;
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

// Where class `info` or a class it extends declares a public member standing for `w`.
function memberOf(
  arenas: Ref<Arenas>,
  modules: Ref<Module[]>,
  sources: Ref<Source[]>,
  info: Ref<ClassInfo>,
  w: Ref<Wanted>,
): Declared | undefined {
  if (w.method) {
    const id = inheritedId(arenas, info, "methods", w.name);
    if (id === undefined) return undefined;
    const body = arenas.bodyOf(id!);
    if (
      (body.access ?? "public") !== "public" ||
      arity(body.params) !== w.params
    )
      return undefined;
    return fnOf(arenas, id!, modules, sources)?.decl;
  }
  const getter = inheritedId(arenas, info, "getters", w.name);
  if (
    getter !== undefined &&
    (arenas.bodyOf(getter!).access ?? "public") === "public"
  )
    return fnOf(arenas, getter!, modules, sources)?.decl;
  let at: ClassId | undefined = info.classId;
  while (at !== undefined) {
    const c: Ref<ClassInfo> = arenas.classOf(at!);
    for (const f of c.fields) {
      if (f.name !== w.name) continue;
      if (f.access !== "public") return undefined;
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
    const definition = definitions.get(instance.body);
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
    if (last.startsWith(prefix)) return last.slice(prefix.length as i64);
  return last;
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
      return { start: here(sources, c.start), end: here(sources, c.end) };
    return undefined;
  }
  if (s.kind === "member" && s.object !== undefined)
    return named(modules, sources, s.object!.end, s.end, s.name ?? name);
  if (s.kind === "ident")
    return { start: here(sources, s.start), end: here(sources, s.end) };
  return undefined;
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

// The class field `name` a value of type `t` reads, by its declaration, through references and
// the classes it extends.
function fieldOf(
  checked: Ref<Checked>,
  sources: Ref<Source[]>,
  classes: Ref<TypeMap<ClassType, ClassId>>,
  t: Type,
  name: string,
): Declared | undefined {
  const typing: Ref<Typing> = checked.tables.typing;
  let at: Type = t;
  const r = typing.recOf(at);
  if (r?.kind === "ref") at = r.to;
  if (typing.kindOf(at) !== "class") return undefined;
  let id = classes.get(at as ClassType);
  while (id !== undefined) {
    const info: Ref<ClassInfo> = checked.tables.arenas.classOf(id!);
    for (const f of info.fields) {
      if (f.name !== name) continue;
      const start = here(sources, f.start);
      return { start, end: start + f.name.length };
    }
    id = info.base;
  }
  return undefined;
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
export function here(sources: Ref<Source[]>, offset: usize): usize {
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
  const m = moduleAt(modules, offset);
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

// The type name a node writes: a type reference's first name, or a class's `extends` base.
function written(
  n: AnyNode,
): { name: string; start: usize; end: usize } | undefined {
  if (n.of === "typeNode" && n.node.kind === "ref")
    return {
      name: n.node.name.split(".")[0]!,
      start: n.node.start,
      end: n.node.end,
    };
  if (
    n.of === "stmt" &&
    n.node.kind === "class" &&
    n.node.extends !== undefined
  )
    return heritage(n.node.extends!);
  if (n.of === "classNode" && n.node.extends !== undefined)
    return heritage(n.node.extends!);
  return undefined;
}

function heritage(
  e: Ref<Expr>,
): { name: string; start: usize; end: usize } | undefined {
  if (e.kind === "ident") return { name: e.name, start: e.start, end: e.end };
  if (e.kind === "instantiation") return heritage(e.expr);
  return undefined;
}

// What `name` names in module `m`: its own top-level declaration, or the declaration of the name it
// imports as `name`.
export function declaredFor(
  modules: Ref<Module[]>,
  sources: Ref<Source[]>,
  m: Ref<Module>,
  name: string,
  depth: usize = 0,
): Declared | undefined {
  const own = topLevel(modules, sources, m, name);
  if (own !== undefined) return own;
  for (const s of m.statements) {
    if (s.kind !== "import" || s.named === undefined) continue;
    const target = loadedAt(modules, m.targets.get(s)?.base);
    if (target === undefined) continue;
    for (const spec of s.named!)
      if ((spec.alias ?? spec.name) === name)
        return exported(modules, sources, target!, spec.name, depth + 1);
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
): Declared | undefined {
  const own = topLevel(modules, sources, m, name);
  if (own !== undefined || depth > 16) return own;
  for (const s of m.statements) {
    if (s.kind === "exportNamed") {
      for (const spec of s.specifiers) {
        if ((spec.alias ?? spec.name) !== name) continue;
        const target = loadedAt(modules, m.targets.get(s)?.base);
        if (s.module === undefined)
          return declaredFor(modules, sources, m, spec.name, depth + 1);
        return target === undefined
          ? undefined
          : exported(modules, sources, target!, spec.name, depth + 1);
      }
    } else if (s.kind === "exportAll" && s.alias === undefined) {
      const target = loadedAt(modules, m.targets.get(s)?.base);
      const found =
        target === undefined
          ? undefined
          : exported(modules, sources, target!, name, depth + 1);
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
function topLevel(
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

function declares(s: Ref<Stmt>, name: string): boolean {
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
