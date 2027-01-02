import { ordered, restored } from "./placed.fsh";
import { bodyOf, type InstanceId } from "./arenas.fsh";
import { didYouMean } from "./suggest.fsh";
import type { Checked } from "./check.fsh";
import {
  AstValues,
  comptimeBody,
  comptimeCall,
  ComptimeHost,
  copyValue,
} from "./comptime.fsh";
import {
  macroCompilation,
  type Compilation,
  type Tables,
  type Value,
  type Categories,
  type Free,
  type Hygiene,
  type Quote,
  type VersionSpec,
} from "./compilation.fsh";
import { catalogued, CompileError, noted, placeOf } from "./diag.fsh";
import { binaryClass, binaryOptions, type BinaryOptions } from "./binary.fsh";
import { componentMark, importPackage, importSource } from "./component.fsh";
import { validateClientFunction } from "./islands.fsh";
import { durableBody } from "./durable.fsh";
import { actorClasses } from "./actors.fsh";
import { CBOR, MESSAGE_PACK, packedClass } from "./packing.fsh";
import {
  flatten,
  type Loaded,
  type Module,
  type MacroCode,
  refuseStdNames,
} from "./modules.fsh";
import { FILE_SPAN, stdModuleAt, writtenAt, writtenError } from "./program.fsh";
import {
  parse,
  type ClassMember,
  type Expr,
  type Func,
  type Param,
  type Pattern,
  type PropertyName,
  type Span,
  type Specifier,
  type Stmt,
  type TypeMember,
  type TypeNode,
  type TypeParam,
} from "./parser.fsh";
import { built, declaredBy, freshName, quoted } from "./quote.fsh";
import { STD_BASE } from "./std.fsh";
import type { Type } from "./typing.fsh";
import {
  dup,
  nextId,
  NodeMap,
  renumberStmts,
  renumberTypeNode,
  respanClassMember,
  respanStmt,
  Rewrites,
  walk,
  type AnyNode,
  type Ids,
  type MacroSite,
} from "./nodes.fsh";
import { forEachChild } from "./walk.fsh";
import {
  cloneClassMember,
  cloneExpr,
  cloneFunc,
  cloneStmt,
  cloneStmts,
  cloneTypeMember,
  cloneTypeNode,
  cloneTypeParam,
  rebuiltStmts,
} from "./rebuild.fsh";
import { unquoteStmt } from "./unquote.fsh";
import {
  traceAt,
  traceEnter,
  traceExit,
  traceOn,
  traceResult,
} from "./comptrace.fsh";
import { markGenerated } from "./warnings.fsh";
import {
  applyTc39,
  finalizeTc39Decorators,
  resolveTc39,
  type Tc39Prepared,
} from "./decorators.fsh";

// Macros on declarations: `@name` before a top-level declaration runs `macro function name` on
// it while compiling, and what the macro gives replaces it in its file, before the files are
// linked, so what it gives is the file's own and is imported as any declaration is. The macros,
// and the declarations they use, are checked and run on their own first, so a macro can't use
// what an expansion makes.

// How many rounds of expansion a program may take: each applies one decorator per declaration,
// and runs the macros its last round gave.
const ROUNDS = 64;
// The declarations a macro may give: what can stand at the top level.
const TOP_LEVEL = new Set([
  "function",
  "class",
  "typeAlias",
  "interface",
  "enum",
  "let",
  "comptime",
  "declare",
]);
// A declaration given as exported, by a macro wanting it imported from its file.
const isExport = (d: Ref<Stmt>) =>
  d.kind === "export" && TOP_LEVEL.has(d.body.kind);

// A decorated top-level declaration: its file's place in the program and its own place there.
type Site = { module: usize; index: usize };

// Checks the macro code a round gives it, within a compilation of the round's own.
/** @throws {CompileError} */
export type MacroCheck = (compilation: Compilation, program: Stmt[]) => Checked;

// Expands every file's macros in place. A round links a copy of the files, checks the macros
// with every decorator's arguments, then applies each declaration's decorators in turn: its
// members' and parameters', nearest first, then its own. A decorator a macro gave applies in
// the next round.
/** @throws {CompileError | Error} */
export function expandMacros(
  compilation: Mut<Compilation>,
  loaded: Mut<Loaded>,
  library: boolean,
  checkMacros: MacroCheck,
) {
  // The pinned names every round's quotes made, which a later round's macro may give back.
  let pins = new Set<string>();
  let tc39DefStarts = new Set<usize>();
  let tc39UsedNames = new Map<usize, Set<string>>();
  for (let round = 0; ; round++) {
    const sites = decorated(loaded);
    if (sites.length === 0) {
      finalizeTc39Decorators(
        compilation.ids,
        loaded,
        tc39DefStarts,
        tc39UsedNames,
      );
      if (!compilation.session.engineHook) refuseInternals(compilation, loaded);
      return;
    }
    if (round === ROUNDS) {
      const first: Ref<Site> = sites[0]!;
      const found = placed(
        declOf(loaded.modules[first.module]!.statements[first.index]!),
      );
      const at: Ref<Expr> = found[0]!.decorator;
      throw catalogued(
        "E1103",
        "macros.tooDeep",
        [`${ROUNDS}`],
        at.start,
        at.end,
      );
    }
    if (builtinOnly(loaded, sites)) {
      applyBuiltins(compilation, loaded, sites);
      continue;
    }
    // The program as linked, from copies, for checking and running the macros; an import of what
    // an expansion will make isn't there yet, and nothing the macros use may need one.
    let { loaded: copy, of } = copied(compilation.ids, loaded, sites);
    const program = flatten(compilation, copy, library, true);
    const macros = macroFunctions(program);
    let linkedAt = new Map<usize, usize>();
    for (let i: usize = 0; i < program.length; i++)
      linkedAt.set(program[i]!.id, i);
    // Every decorator of this round, by where it is written: the one linked, and its arguments,
    // each one a macro takes as a value computed while compiling, as a constant checked with
    // the macros.
    let prepared = new Map<usize, Prepared>();
    let constants: Stmt[] = [];
    let linked = new Set<usize>();
    let hasMacro = false;
    for (const site of sites) {
      const written: Ref<Stmt> =
        loaded.modules[site.module]!.statements[site.index]!;
      const fromCopy = of.get(written.id);
      if (fromCopy === undefined)
        throw new Error(
          "internal error: a decorated declaration has no linked copy",
        );
      // As linked: linking renames the program's statements, not the copies they were made from.
      const at = linkedAt.get(fromCopy.id);
      const twin: Ref<Stmt> = at !== undefined ? program[at]! : fromCopy;
      let own = placed(declOf(written));
      let twins = placed(declOf(twin));
      while (own.length > 0) {
        const d = own.shift()!;
        const t = twins.shift()!;
        const isBuiltin = builtin(t.decorator, macros);
        let args: Argument[] = [];
        let tc39: Tc39Prepared | undefined = undefined;
        if (!isBuiltin) {
          tc39 = resolveTc39(
            d.decorator,
            t.decorator,
            declOf(written),
            d.where,
            program,
            loaded,
          );
          if (tc39 !== undefined) {
            for (const ds of tc39.defStarts) tc39DefStarts.add(ds);
            let modNames = tc39UsedNames.get(site.module);
            if (modNames === undefined) {
              let fresh = new Set<string>();
              for (const ln of tc39.localNames) fresh.add(ln);
              tc39UsedNames.set(site.module, fresh);
            } else {
              for (const ln of tc39.localNames) modNames.add(ln);
              tc39UsedNames.set(site.module, modNames);
            }
          } else {
            hasMacro = true;
            args = argumentsOf(
              compilation,
              t.decorator,
              macros,
              d.where,
              constants,
            );
          }
        }
        prepared.set(d.decorator.id, {
          linked: t.decorator,
          args,
          builtin: isBuiltin,
          tc39,
        });
      }
      linked.add(declOf(twin).id);
    }
    if (!hasMacro) {
      applyBuiltinsAndTc39(compilation, loaded, sites, prepared);
      continue;
    }
    const spans: Span[] = constants.map((c) => ({
      start: c.start,
      end: c.end,
    }));
    // The same code is checked and read after, as checking puts what it lowers in place.
    const [code, forCheck] = dup(
      macroProgram(program, macros, linked, constants),
    );
    let files = [...(loaded.macroFiles ?? [])];
    for (const s of code) {
      const file = writtenAt(compilation.files, s.start) / (FILE_SPAN as usize);
      if (s.start < STD_BASE && !files.includes(file)) files.push(file);
    }
    loaded.macroFiles = files;
    // Checked here rather than in a helper, as a function value can't be lent to one.
    let checked: MacroHost | undefined;
    try {
      const made = checkMacros(macroCompilation(compilation), forCheck);
      // The ids and counts the check took stay taken, so what the macros make doesn't reuse them.
      compilation.ids.last = made.tables.ids.last;
      compilation.counts = {
        enums: made.tables.counts.enums,
        expansions: made.tables.counts.expansions,
        constants: made.tables.counts.constants,
        checks: made.tables.counts.checks,
      };
      checked = new MacroHost(made);
    } catch (e) {
      throw argumentError(e as CompileError, spans);
    }
    if (checked === undefined)
      throw new Error("internal error: the macro code gave no check");
    let host: MacroHost = checked;
    let roundMembers = new Set<string>();
    let roundFiles = new Map<usize, Set<string>>();
    for (let i: usize = 0; i < loaded.modules.length; i++) {
      const m: Ref<Module> = loaded.modules[i]!;
      roundFiles.set(i, namesIn(m));
      for (const s of m.statements) {
        const d = declOf(s);
        if (d.kind === "enum")
          for (const x of d.members) roundMembers.add(x.name);
      }
    }
    let declaredCache = new Map<string, string[]>();
    for (let k = sites.length; k > 0; k--) {
      const site: Ref<Site> = sites[k - 1]!;
      // What the site's macros give stands in its file as each one runs, so a later one sees it.
      let count: usize = 1;
      for (;;) {
        const at = nextPrepared(
          loaded.modules[site.module]!.statements,
          site.index,
          count,
          prepared,
        );
        if (at < 0) break;
        const s: Ref<Stmt> =
          loaded.modules[site.module]!.statements[site.index + (at as usize)]!;
        const prevNames = namesOf(s);
        const prevDecl = declOf(s);
        const prevEnumMembers: string[] =
          prevDecl.kind === "enum" ? prevDecl.members.map((em) => em.name) : [];
        const pending = pendingOf(prevDecl);
        const ready = prepared.get(pending.decorator.id);
        if (ready === undefined) break;
        let out: Stmt[];
        if (ready.builtin)
          out = derived(
            compilation,
            declOf(s),
            s.kind === "export",
            pending,
            loaded.modules[site.module]!.statements,
          );
        else if (ready.tc39 !== undefined)
          out = applyTc39(
            compilation,
            declOf(s),
            s.kind === "export",
            pending.where,
            pending.index,
            ready.tc39!,
          );
        else {
          const macro = macroOf(ready.linked, macros);
          // A macro that another package's macro wrote is that package's, wherever it says it is.
          const maker = loaded.written?.find((w) =>
            w.code.some((x) => {
              const d = declOf(x);
              return (
                d.kind === "function" &&
                d.macro &&
                written(d.name) === written(macro.name)
              );
            }),
          );
          const by = maker?.by ?? homeOf(loaded, macro, site.module);
          // Another package's macro answers for what it writes here, not for what it was given.
          const theirs =
            by < loaded.modules.length &&
            loaded.modules[by]!.pkg !== loaded.modules[site.module]!.pkg &&
            !ofStd(loaded, by);
          const given: Stmt[] = theirs
            ? [undecorated(compilation.ids, declOf(s), pending)]
            : [];
          const at: Ref<Expr> = pending.decorator;
          const args: Expr[] =
            theirs && at.kind === "call"
              ? at.args.map((x) => cloneExpr(x))
              : [];
          const start = maker?.start ?? macro.start;
          const end = maker?.end ?? macro.end;
          const ran = run(
            declOf(s),
            site.module,
            s.kind === "export",
            pending,
            ready,
            macros,
            host,
            code,
            compilation,
            loaded,
            pins,
            roundMembers,
            roundFiles,
            declaredCache,
            library,
          );
          pins = ran.pins;
          roundMembers = ran.members;
          roundFiles = ran.files;
          out = ran.out;
          if (theirs) {
            const code = out.map((x) => cloneStmt(x));
            const made: MacroCode = {
              name: written(macro.name),
              by,
              at: site.module,
              start,
              end,
              code,
              given,
              args,
            };
            if (loaded.written === undefined) loaded.written = [made];
            else loaded.written.push(made);
          }
        }
        let outNames = new Set<string>();
        let outEnumMembers = new Set<string>();
        for (const x of out) {
          for (const n of namesOf(x)) outNames.add(n);
          const d = declOf(x);
          if (d.kind === "enum") {
            for (const em of d.members) {
              outEnumMembers.add(em.name);
              roundMembers.add(em.name);
            }
          }
        }
        count = count + out.length - 1;
        placeExpansion(
          compilation,
          loaded,
          site.module,
          (site.index as i64) + at,
          out,
        );
        if (prevEnumMembers.some((em) => !outEnumMembers.has(em))) {
          roundMembers = new Set<string>();
          for (const m of loaded.modules) {
            for (const st of m.statements) {
              const d = declOf(st);
              if (d.kind === "enum")
                for (const em of d.members) roundMembers.add(em.name);
            }
          }
        }
        const removed = prevNames.some((n) => !outNames.has(n));
        if (removed)
          roundFiles.set(site.module, namesIn(loaded.modules[site.module]!));
        else {
          let existing = roundFiles.get(site.module);
          if (existing !== undefined) {
            let changed = false;
            for (const n of outNames) {
              if (!existing.has(n)) {
                existing.add(n);
                changed = true;
              }
            }
            if (changed) roundFiles.set(site.module, existing);
          }
        }
      }
    }
  }
}

// Refuses what the program's files name of std's own once every macro has run, as only then are the
// names they declare settled.
/** @throws {CompileError} */
function refuseInternals(compilation: Ref<Compilation>, loaded: Ref<Loaded>) {
  for (const m of loaded.modules) {
    if (m.expands !== true) continue;
    try {
      refuseStdNames(m.statements, m.src, m.base, "expanded");
    } catch (e) {
      let err = writtenError(compilation.files, e as CompileError);
      for (const s of compilation.generated.sitesAt(err.start, err.end))
        err.notes.push(
          noted("macros.generatedHere", [s.macro], s.start, s.end),
        );
      throw err;
    }
  }
}

// Runs the project's `lint function`s over each of its top-level declarations, once its macros
// are expanded, and gives what they find as warnings at the spans they name, each under its lint's
// name, which `// fish-ignore-next-line` and `@allow` take as they take a warning's. A project's
// lints are those its own files declare; they read its own files, never a dependency's or std's,
// and nothing a macro made, which its author can't change.
/** @throws {CompileError | Error} */
export function runLints(
  compilation: Mut<Compilation>,
  loaded: Mut<Loaded>,
  library: boolean,
  checkLints: MacroCheck,
): CompileError[] {
  const own = loaded.modules.length > 0 ? loaded.modules[0]!.pkg : undefined;
  const ours = (m: Ref<Module>) => m.pkg === own && !m.path.startsWith("std:");
  // The lints, by where each is written in the project's files.
  let starts = new Set<usize>();
  for (const m of loaded.modules) {
    if (!ours(m)) continue;
    for (const s of m.statements) {
      const d = declOf(s);
      if (d.kind === "function" && d.lint === true) starts.add(d.start);
    }
  }
  let found: CompileError[] = [];
  if (starts.size === 0) return found;
  const none: Site[] = [];
  let { loaded: copy } = copied(compilation.ids, loaded, none);
  const program = flatten(compilation, copy, library, true);
  let lints = new Map<string, Func>();
  for (const s of program) {
    const d = declOf(s);
    if (d.kind === "function" && d.lint === true && starts.has(d.start))
      lints.set(d.name, cloneFunc(d));
  }
  const empty = new Set<usize>();
  const made = checkLints(
    macroCompilation(compilation),
    macroProgram(program, lints, empty, []),
  );
  compilation.ids.last = made.tables.ids.last;
  compilation.counts = {
    enums: made.tables.counts.enums,
    expansions: made.tables.counts.expansions,
    constants: made.tables.counts.constants,
    checks: made.tables.counts.checks,
  };
  let host = new MacroHost(made);
  let members = new Set<string>();
  let files = new Map<usize, Set<string>>();
  for (let i: usize = 0; i < loaded.modules.length; i++) {
    const m: Ref<Module> = loaded.modules[i]!;
    files.set(i, namesIn(m));
    for (const s of m.statements) {
      const d = declOf(s);
      if (d.kind === "enum") for (const x of d.members) members.add(x.name);
    }
  }
  let hygiene: Hygiene = {
    declared: new Map(),
    namesIn: files,
    pins: new Set(),
    members,
    suffix: `@m${compilation.counts.expansions++}`,
    made: new Set(),
    declarations: new Map<string, Stmt>(),
  };
  host.tables.hygienes.push(hygiene);
  try {
    for (const lint of lints.values())
      lintAll(host, lint, loaded, compilation, ours, found);
  } finally {
    host.tables.hygienes.pop();
  }
  return found;
}

// Runs one lint over every declaration of the project's files, adding what it finds to `found`.
/** @throws {CompileError | Error} */
function lintAll(
  host: Mut<MacroHost>,
  lint: Ref<Func>,
  loaded: Ref<Loaded>,
  compilation: Ref<Compilation>,
  ours: (m: Ref<Module>) => boolean,
  found: Mut<CompileError[]>,
) {
  const id = macroInstance(host, lint);
  if (id === undefined)
    throw new CompileError(
      "E1103",
      "a lint's parameter can't be an object type or an interface, which makes it generic; use 'Ast' or 'AstStmt'",
      lint.start,
      lint.end,
    );
  const returns = host.tables.arenas.instanceOf(id).returns;
  if (
    typeof returns === "string" ||
    host.tables.typing.kindOf(returns) === "literal"
  )
    throw new CompileError(
      "E1103",
      `a lint gives what it finds, as an 'AstLint[]', not '${host.tables.typing.show(returns)}'`,
      lint.start,
      lint.end,
    );
  const input = localType(host, id, lint.params[0]!);
  const name = written(lint.name);
  for (const m of loaded.modules) {
    if (!ours(m)) continue;
    for (const s of m.statements) {
      const d = declOf(s);
      if (
        !TOP_LEVEL.has(d.kind) ||
        compilation.generated.has(d) ||
        (d.kind === "function" && d.macro)
      )
        continue;
      const value = inputValue(
        host.tables,
        cloneStmt(d),
        input,
        lint.params[0]!,
      );
      let comptime = new ComptimeHost(host.tables);
      const result = comptimeCall(comptime, id, [value], {
        start: d.start,
        end: d.end,
      });
      for (const v of givenValues(result)) found.push(linted(v, name, d));
    }
  }
}

// A warning for one thing a lint found: its message, at the node it names, or at the declaration
// it read when that node is one the lint made, with no place in the source.
/** @throws {Error} */
function linted(v: Ref<Value>, name: string, d: Ref<Stmt>): CompileError {
  if (v !== null && typeof v === "object" && v.kind === "member")
    return linted(v.value, name, d);
  if (v === null || typeof v !== "object" || v.kind !== "record")
    throw new Error(
      "internal error: a lint gave something other than an AstLint",
    );
  const message = textIn(v.fields.get("message"));
  const held = v.fields.get("at");
  const at = nodeIn(held);
  let start = d.start;
  let end = d.end;
  if (at !== null && typeof at === "object" && at.kind === "record") {
    const from = at.fields.get("start");
    const to = at.fields.get("end");
    if (typeof from === "bigint" && typeof to === "bigint" && to > from) {
      start = Number(from.toString())! as usize;
      end = Number(to.toString())! as usize;
    }
  }
  return new CompileError(
    name,
    message !== undefined ? message : "",
    start,
    end,
  );
}

// The node a value holds, through an enum member.
function nodeIn(v: Ref<Value | undefined>): Ref<Value | undefined> {
  if (v !== null && typeof v === "object" && v.kind === "member")
    return nodeIn(v.value);
  return v;
}

// The expansion takes the decorated statement's place, its statements in order.
function placeExpansion(
  compilation: Mut<Compilation>,
  loaded: Mut<Loaded>,
  module: usize,
  index: i64,
  out: Stmt[],
) {
  if (out.length === 1) {
    loaded.modules[module]!.statements[index as usize] = ordered(
      out.pop()!,
      compilation.files,
      loaded.sources,
    );
    return;
  }
  let at = index;
  let next: Stmt[] = [];
  loaded.modules[module]!.statements.reverse();
  while (loaded.modules[module]!.statements.length > 0) {
    const s = loaded.modules[module]!.statements.pop()!;
    if ((next.length as i64) !== at) {
      next.push(s);
      continue;
    }
    out.reverse();
    while (out.length > 0)
      next.push(ordered(out.pop()!, compilation.files, loaded.sources));
    // Every statement after it is kept, though an empty expansion leaves as many as before.
    at = -1;
  }
  loaded.modules[module]!.statements = next;
}

// Whether a round's decorators are all the compiler's own, in a program with no macro function
// outside std that one might name: such a round runs no macro code, so it links and checks
// nothing first.
function builtinOnly(loaded: Ref<Loaded>, sites: Ref<Site[]>): boolean {
  const none = new Map<string, Func>();
  for (const m of loaded.modules) {
    if (m.path.startsWith("std:")) continue;
    for (const s of m.statements) {
      const d = declOf(s);
      if (d.kind === "function" && d.macro && d.lint !== true) return false;
    }
  }
  for (const site of sites) {
    for (const p of placed(
      declOf(loaded.modules[site.module]!.statements[site.index]!),
    ))
      if (!builtin(p.decorator, none)) return false;
  }
  return true;
}

// A round of the compiler's own decorators, applied as a round with macros applies them.
/** @throws {CompileError | Error} */
function applyBuiltins(
  compilation: Mut<Compilation>,
  loaded: Mut<Loaded>,
  sites: Ref<Site[]>,
) {
  let prepared = new Map<usize, Prepared>();
  for (const site of sites) {
    let own = placed(
      declOf(loaded.modules[site.module]!.statements[site.index]!),
    );
    own.reverse();
    while (own.length > 0) {
      const d = own.pop()!;
      prepared.set(d.decorator.id, {
        linked: d.decorator,
        args: [],
        builtin: true,
      });
    }
  }
  for (let k = sites.length; k > 0; k--) {
    const site: Ref<Site> = sites[k - 1]!;
    let count: usize = 1;
    for (;;) {
      const at = nextPrepared(
        loaded.modules[site.module]!.statements,
        site.index,
        count,
        prepared,
      );
      if (at < 0) break;
      const s: Ref<Stmt> =
        loaded.modules[site.module]!.statements[site.index + (at as usize)]!;
      const pending = pendingOf(declOf(s));
      if (!prepared.has(pending.decorator.id)) break;
      let out = derived(
        compilation,
        declOf(s),
        s.kind === "export",
        pending,
        loaded.modules[site.module]!.statements,
      );
      count = count + out.length - 1;
      placeExpansion(
        compilation,
        loaded,
        site.module,
        (site.index as i64) + at,
        out,
      );
    }
  }
}

// Where in the statements from `from`, `count` of them, the first declaration is that holds a
// decorator of this round, or -1.
function nextPrepared(
  statements: Ref<Stmt[]>,
  from: usize,
  count: usize,
  prepared: Ref<Map<usize, Prepared>>,
): i64 {
  for (let i = from; i < from + count && i < statements.length; i++) {
    for (const p of placed(declOf(statements[i]!)))
      if (prepared.has(p.decorator.id)) return (i - from) as i64;
  }
  return -1;
}

// What checking the macros and their arguments threw, a constant's type that doesn't fit said
// as the argument's.
function argumentError(e: CompileError, constants: Ref<Span[]>): CompileError {
  if (
    e instanceof CompileError &&
    constants.some((c) => e.start >= c.start && e.end <= c.end)
  ) {
    const misfit = /^type '(.*)' is not assignable to return type '(.*)'$/.exec(
      e.message,
    );
    if (misfit !== null)
      return catalogued(
        "E1103",
        "macros.argumentMisfit",
        [misfit[1]!, misfit[2]!],
        e.start,
        e.end,
      );
  }
  return e;
}

type Prepared = {
  linked: Expr;
  args: Argument[];
  builtin: boolean;
  tc39?: Tc39Prepared;
};

// A round with only builtin and TC39 decorators (no macro functions): runs without invoking
// the macro checker.
/** @throws {CompileError | Error} */
function applyBuiltinsAndTc39(
  compilation: Mut<Compilation>,
  loaded: Mut<Loaded>,
  sites: Ref<Site[]>,
  prepared: Ref<Map<usize, Prepared>>,
): void {
  for (let k = sites.length; k > 0; k--) {
    const site: Ref<Site> = sites[k - 1]!;
    let count: usize = 1;
    for (;;) {
      const at = nextPrepared(
        loaded.modules[site.module]!.statements,
        site.index,
        count,
        prepared,
      );
      if (at < 0) break;
      const s: Ref<Stmt> =
        loaded.modules[site.module]!.statements[site.index + (at as usize)]!;
      const pending = pendingOf(declOf(s));
      const ready = prepared.get(pending.decorator.id);
      if (ready === undefined) break;
      let out: Stmt[] = ready.builtin
        ? derived(
            compilation,
            declOf(s),
            s.kind === "export",
            pending,
            loaded.modules[site.module]!.statements,
          )
        : applyTc39(
            compilation,
            declOf(s),
            s.kind === "export",
            pending.where,
            pending.index,
            ready.tc39!,
          );
      count = count + out.length - 1;
      placeExpansion(
        compilation,
        loaded,
        site.module,
        (site.index as i64) + at,
        out,
      );
    }
  }
}

// The checked macro code, as the host comptime runs the macros in: every function in it is
// checked already.
export class MacroHost {
  tables: Tables;
  instances: InstanceId[];
  byName = new Map<string, InstanceId>();
  byNameAndStart = new Map<string, InstanceId>();
  usesDeclarationOf = false;

  constructor(checked: Checked) {
    this.tables = checked.tables;
    this.instances = checked.instances;
    for (const id of this.instances) {
      const b = bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id));
      if (!this.byName.has(b.name)) this.byName.set(b.name, id);
      const key = `${b.name}@${b.start}`;
      if (!this.byNameAndStart.has(key)) this.byNameAndStart.set(key, id);
      if (
        !this.usesDeclarationOf &&
        stdModuleAt(this.tables.files, b.start) === "std:comptime" &&
        (b.name === "declarationOf" || b.name.startsWith("declarationOf-fsh"))
      )
        this.usesDeclarationOf = true;
    }
  }
}

// Whether a decorator is `@derive(...)`, `@c`, `@durable`, `@actor`, `@binary`, `@component.export`
// or `.import`, or one of `@json.rename`, `@json.skip` and `@json.default`, which the compiler gives
// unless the program has its own.
function builtin(d: Ref<Expr>, macros: Ref<Map<string, Func>>): boolean {
  if (componentMark(d) !== undefined) return !macros.has("component");
  const callee: Ref<Expr> = d.kind === "call" ? d.callee : d;
  if (jsonAttribute(callee) !== undefined) return true;
  return (
    callee.kind === "ident" &&
    (callee.name === "derive" ||
      callee.name === "binary" ||
      callee.name === "version" ||
      ((callee.name === "c" ||
        callee.name === "durable" ||
        callee.name === "client") &&
        d.kind === "ident") ||
      (callee.name === "client" && d.kind === "call") ||
      callee.name === "actor" ||
      callee.name === "pg") &&
    !macros.has(callee.name)
  );
}

// `@derive(Eq, Json)`: a mark on the class or enum that `===` and `JSON` read, and on a class
// with Eq, the `equals` comparing every field that `===` calls, unless the class has one.
/** @throws {CompileError | Error} */
function derived(
  compilation: Mut<Compilation>,
  given: Ref<Stmt>,
  exported: boolean,
  pending: Ref<Pending>,
  file: Ref<Stmt[]>,
): Stmt[] {
  if (compilation.files.every((f) => f.made === undefined))
    return derivedFrom(compilation, given, exported, pending, file);
  // Some read their declaration's text by where it is written.
  const d = restored(cloneStmt(given), compilation.files);
  return derivedFrom(compilation, d, exported, pending, file);
}

/** @throws {CompileError | Error} */
function derivedFrom(
  compilation: Mut<Compilation>,
  d: Ref<Stmt>,
  exported: boolean,
  pending: Ref<Pending>,
  file: Ref<Stmt[]>,
): Stmt[] {
  const at: Ref<Expr> = pending.decorator;
  const mark = componentMark(at);
  if (mark === "export") return componentExport(compilation, d, pending);
  if (mark === "import")
    return componentImport(compilation, d, exported, pending, file);
  if (at.kind === "ident" && at.name === "c")
    return cStruct(compilation, d, exported, pending);
  if (at.kind === "ident" && at.name === "durable")
    return durable(compilation, d, exported, pending);
  const named: Ref<Expr> = at.kind === "call" ? at.callee : at;
  if (named.kind === "ident" && named.name === "actor")
    return actor(compilation, d, exported, pending);
  const callee: Ref<Expr> = at.kind === "call" ? at.callee : at;
  if (callee.kind === "ident" && callee.name === "version")
    return versionedType(compilation, d, exported, pending);
  if (callee.kind === "ident" && callee.name === "binary")
    return binaryField(compilation, d, exported, pending);
  if (callee.kind === "ident" && callee.name === "pg")
    return pgExport(compilation, d, pending);
  if (callee.kind === "ident" && callee.name === "client")
    return clientIsland(compilation, d, pending, file);
  const jsonAttr = jsonAttribute(callee);
  if (jsonAttr === "strict")
    return jsonStrict(compilation, d, exported, pending);
  if (jsonAttr !== undefined)
    return jsonField(compilation, d, exported, pending);
  const derivable = d.kind === "class" || d.kind === "enum";
  if (pending.where !== "own" || !derivable)
    throw catalogued("E1104", "macros.deriveTarget", [], at.start, at.end);
  if (at.kind !== "call" || at.args.length === 0)
    throw catalogued("E1104", "macros.deriveNames", [], at.start, at.end);
  let names: string[] = [];
  for (const t of at.args) {
    if (t.kind !== "ident" || !DERIVABLE.includes(t.name))
      throw t.kind === "ident"
        ? catalogued("E1104", "macros.deriveUnknown", [t.name], t.start, t.end)
        : catalogued("E1104", "macros.deriveUnknownForm", [], t.start, t.end);
    names.push(t.name);
  }
  const eq = names.includes("Eq");
  const id = nextId(compilation.ids);
  let decl: Stmt;
  for (const codec of ["Binary", "MessagePack", "Cbor"]) {
    if (d.kind === "enum" && names.includes(codec))
      throw catalogued(
        "E1104",
        "macros.deriveCodecEnum",
        [codec],
        at.start,
        at.end,
      );
  }
  if (d.kind === "enum" && names.includes("Ord"))
    throw new CompileError(
      "E1104",
      "'derive(Ord)' applies to a class; an enum's members have no order to compare by",
      at.start,
      at.end,
    );
  if (d.kind === "enum" && names.includes("Copy"))
    throw catalogued("E1104", "macros.deriveCopyEnum", [], at.start, at.end);
  if (d.kind === "enum" && names.includes("Default"))
    throw catalogued("E1104", "macros.deriveDefaultEnum", [], at.start, at.end);
  if (hashWithoutEq(d, names)) {
    // A key is found by its hash and then compared, so the two must agree: Hash comes with Eq.
    throw catalogued("E1104", "macros.hashWithoutEq", [], at.start, at.end);
  }
  if (d.kind === "enum")
    decl = {
      ...d,
      id,
      decorators: withoutLast(d.decorators),
      derives: derivesWith(d.derives, names),
    };
  else if (d.kind !== "class")
    throw catalogued("E1104", "macros.deriveTarget", [], at.start, at.end);
  else {
    let derives = derivesWith(d.derives, names);
    let members: ClassMember[] = [...d.members];
    if (names.includes("Binary")) {
      const options = binaryMarks(derives);
      derives = derives.filter((m) => !m.startsWith("binary "));
      let added = codecMembers(
        compilation,
        d,
        "Binary",
        binaryClass(d.name ?? "", d.members, options),
        at,
      );
      while (added.length > 0) members.push(added.shift()!);
    }
    for (const f of [MESSAGE_PACK, CBOR]) {
      if (!names.includes(f.derive)) continue;
      let added = codecMembers(
        compilation,
        d,
        f.derive,
        packedClass(d.name ?? "", d.members, f),
        at,
      );
      while (added.length > 0) members.push(added.shift()!);
    }
    if (names.includes("Ord") && !hasMethod(d.members, "compare"))
      members.push(compareMethod(compilation, d, at));
    if (eq && !hasMethod(d.members, "equals")) {
      const fields = fieldNames(d.members);
      const base = baseName(d.extends);
      if (base === "Map" || base === "Set") {
        const shown = base === "Map" ? "Map" : "Set";
        throw catalogued(
          "E1104",
          "macros.eqCollection",
          [shown],
          at.start,
          at.end,
        );
      }
      // A base's fields compare through the base's own `equals`.
      let parts: string[] =
        d.extends !== undefined ? ["super.equals(other)"] : [];
      for (const f of fields)
        parts.push(`${fieldAccess("this", f)} === ${fieldAccess("other", f)}`);
      const test = parts.length === 0 ? "true" : parts.join(" && ");
      let made = parse(
        `class X { equals(other: Ref<this>): boolean { return ${test}; } }`,
        compilation.ids,
      );
      let made0 = made.shift();
      if (made0 === undefined || made0.kind !== "class")
        throw new Error(
          "internal error: the derived 'equals' didn't parse as a class",
        );
      const method = respanClassMember(made0.members.shift()!, {
        start: at.start,
        end: at.end,
      });
      markGenerated(
        compilation.generated,
        { of: "classMember", node: method },
        derivedAt(at, d.start, d.end),
      );
      compilation.upcasts.add(`${at.start}:${at.end}`);
      members.push(method);
    }
    if (names.includes("Default") && !hasStaticDefault(d.members))
      members = defaulted(compilation, d, members, at);
    decl = {
      ...d,
      id,
      decorators: withoutLast(d.decorators),
      derives,
      members,
    };
  }
  if (!exported) return [decl];
  const start = decl.start;
  const end = decl.end;
  return [
    { id: nextId(compilation.ids), kind: "export", body: decl, start, end },
  ];
}

// Where a `@derive(...)` was applied, named as written, and the class it was applied to.
function derivedAt(
  at: Ref<Expr>,
  start: usize,
  end: usize,
): { site: MacroSite; own: Span } {
  let names: string[] = [];
  if (at.kind === "call")
    for (const t of at.args) if (t.kind === "ident") names.push(t.name);
  return {
    site: {
      macro: `@derive(${names.join(", ")})`,
      start: at.start,
      end: at.end,
    },
    own: { start, end },
  };
}

// `@c`: a class laid out as C lays out a struct, marked `C` among what it derives, which the
// checker reads to let it cross to C by value and to hold it to fields C has.
/** @throws {CompileError} */
function cStruct(
  compilation: Mut<Compilation>,
  d: Ref<Stmt>,
  exported: boolean,
  pending: Ref<Pending>,
): Stmt[] {
  const at: Ref<Expr> = pending.decorator;
  if (pending.where !== "own" || d.kind !== "class")
    throw catalogued("E1104", "macros.cTarget", [], at.start, at.end);
  if (d.typeParams.length > 0)
    throw catalogued("E1007", "macros.cGeneric", [], d.start, d.end);
  if (d.extends !== undefined)
    throw catalogued(
      "E1007",
      "macros.cExtends",
      [],
      d.extends.start,
      d.extends.end,
    );
  if (d.abstract)
    throw catalogued("E1007", "macros.cAbstract", [], d.start, d.end);
  const decl: Stmt = {
    ...d,
    id: nextId(compilation.ids),
    decorators: withoutLast(d.decorators),
    derives: derivesWith(d.derives, ["C"]),
  };
  if (!exported) return [decl];
  const start = decl.start;
  const end = decl.end;
  return [
    { id: nextId(compilation.ids), kind: "export", body: decl, start, end },
  ];
}

// `@pg` / `@pg(...)`: marks a function for export in a Postgres extension built with
// `fishc build --pg-extension`, ensuring it is exported so the generated entry can import it.
/** @throws {CompileError} */
function pgExport(
  compilation: Mut<Compilation>,
  d: Ref<Stmt>,
  pending: Ref<Pending>,
): Stmt[] {
  const at: Ref<Expr> = pending.decorator;
  if (pending.where !== "own" || d.kind !== "function")
    throw new CompileError(
      "E1104",
      "'@pg' can only decorate a function",
      at.start,
      at.end,
    );
  const decl: Stmt = {
    ...d,
    id: nextId(compilation.ids),
    decorators: withoutLast(d.decorators),
  };
  const start = decl.start;
  const end = decl.end;
  return [
    { id: nextId(compilation.ids), kind: "export", body: decl, start, end },
  ];
}

// `@client`: an interactive JSX island component. Validates JSON-serializable props at compile
// time. On the JS target, exports the component directly for client hydration; on native SSR
// targets, wraps its output in `<fish-island data-island="..." data-props="...">...</fish-island>`.
/** @throws {CompileError} */
function clientIsland(
  compilation: Mut<Compilation>,
  d: Ref<Stmt>,
  pending: Ref<Pending>,
  file: Ref<Stmt[]>,
): Stmt[] {
  const at: Ref<Expr> = pending.decorator;
  if (pending.where !== "own" || d.kind !== "function") {
    throw catalogued("E1127", "islands.target", [], at.start, at.end);
  }
  const info = validateClientFunction(d, file, at);
  const restDecs: Expr[] =
    d.decorators !== undefined ? withoutLast(d.decorators!) : [];
  const stripped: Func = {
    ...d,
    id: nextId(compilation.ids),
    decorators: restDecs.length > 0 ? restDecs : undefined,
  };
  const start = d.start;
  const end = d.end;
  const isJsTarget =
    compilation.session.build !== undefined &&
    compilation.session.build!.triple === "js";
  if (isJsTarget) {
    return [
      {
        id: nextId(compilation.ids),
        kind: "export",
        body: stripped,
        start,
        end,
      },
    ];
  }

  const helperName = `__islandRender_${d.name}`;
  const helperFn: Stmt = {
    ...stripped,
    id: nextId(compilation.ids),
    name: helperName,
  };

  let wrapperParams: Param[] = [];
  let wrapperBody: Stmt[] = [];
  const helperCallee: Expr = {
    id: nextId(compilation.ids),
    kind: "ident",
    name: helperName,
    start,
    end,
  };
  const wrapCallee: Expr = {
    id: nextId(compilation.ids),
    kind: "ident",
    name: "__islandWrap",
    start,
    end,
  };
  const nameLit: Expr = {
    id: nextId(compilation.ids),
    kind: "string",
    value: d.name,
    start,
    end,
  };

  if (info.hasProps) {
    const origParam: Ref<Param> = d.params[0]!;
    const propIdent = "__islandProps";
    const propsJsonIdent = "__islandPropsJson";
    wrapperParams.push({
      id: nextId(compilation.ids),
      pattern: {
        id: nextId(compilation.ids),
        kind: "ident",
        name: propIdent,
        start: origParam.start,
        end: origParam.end,
      },
      type: cloneTypeNode(origParam.type!),
      optional: origParam.optional,
      default:
        origParam.default !== undefined
          ? cloneExpr(origParam.default!)
          : undefined,
      rest: false,
      comptime: false,
      modifiers: [],
      decorators: [],
      start: origParam.start,
      end: origParam.end,
    });
    const stringifyCall: Expr = {
      id: nextId(compilation.ids),
      kind: "call",
      callee: {
        id: nextId(compilation.ids),
        kind: "member",
        object: {
          id: nextId(compilation.ids),
          kind: "ident",
          name: "JSON",
          start,
          end,
        },
        name: "stringify",
        optional: false,
        start,
        end,
      },
      typeArgs: [],
      args: [
        {
          id: nextId(compilation.ids),
          kind: "ident",
          name: propIdent,
          start,
          end,
        },
      ],
      optional: false,
      start,
      end,
    };
    wrapperBody.push({
      id: nextId(compilation.ids),
      kind: "let",
      keyword: "const",
      declarations: [
        {
          id: nextId(compilation.ids),
          target: {
            id: nextId(compilation.ids),
            kind: "ident",
            name: propsJsonIdent,
            start,
            end,
          },
          type: undefined,
          init: stringifyCall,
          start,
          end,
        },
      ],
      start,
      end,
    });
    const renderCall: Expr = {
      id: nextId(compilation.ids),
      kind: "call",
      callee: helperCallee,
      typeArgs: [],
      args: [
        {
          id: nextId(compilation.ids),
          kind: "ident",
          name: propIdent,
          start,
          end,
        },
      ],
      optional: false,
      start,
      end,
    };
    wrapperBody.push({
      id: nextId(compilation.ids),
      kind: "return",
      value: {
        id: nextId(compilation.ids),
        kind: "call",
        callee: wrapCallee,
        typeArgs: [],
        args: [
          nameLit,
          {
            id: nextId(compilation.ids),
            kind: "ident",
            name: propsJsonIdent,
            start,
            end,
          },
          renderCall,
        ],
        optional: false,
        start,
        end,
      },
      start,
      end,
    });
  } else {
    const renderCall: Expr = {
      id: nextId(compilation.ids),
      kind: "call",
      callee: helperCallee,
      typeArgs: [],
      args: [],
      optional: false,
      start,
      end,
    };
    wrapperBody.push({
      id: nextId(compilation.ids),
      kind: "return",
      value: {
        id: nextId(compilation.ids),
        kind: "call",
        callee: wrapCallee,
        typeArgs: [],
        args: [
          nameLit,
          {
            id: nextId(compilation.ids),
            kind: "string",
            value: "{}",
            start,
            end,
          },
          renderCall,
        ],
        optional: false,
        start,
        end,
      },
      start,
      end,
    });
  }

  const returnType: TypeNode =
    d.returnType !== undefined
      ? cloneTypeNode(d.returnType!)
      : {
          id: nextId(compilation.ids),
          kind: "ref",
          name: "Html",
          args: [],
          start,
          end,
        };

  const wrapperFn: Stmt = {
    id: nextId(compilation.ids),
    kind: "function",
    name: d.name,
    async: false,
    generator: false,
    macro: false,
    typeParams: [],
    params: wrapperParams,
    returnType,
    body: wrapperBody,
    start,
    end,
  };

  return [
    helperFn,
    {
      id: nextId(compilation.ids),
      kind: "export",
      body: wrapperFn,
      start,
      end,
    },
  ];
}

// `@component.export`: a class whose interfaces a wasm32-wasip2 build exports, always exported
// from its file, since that build's generated entry imports it.
/** @throws {CompileError} */
function componentExport(
  compilation: Mut<Compilation>,
  d: Ref<Stmt>,
  pending: Ref<Pending>,
): Stmt[] {
  const at: Ref<Expr> = pending.decorator;
  if (pending.where !== "own" || d.kind !== "class")
    throw catalogued(
      "E1104",
      "macros.componentExportTarget",
      [],
      at.start,
      at.end,
    );
  if (at.kind === "call")
    throw catalogued(
      "E1104",
      "macros.componentExportArgs",
      [],
      at.start,
      at.end,
    );
  const decl: Stmt = {
    ...d,
    id: nextId(compilation.ids),
    decorators: withoutLast(d.decorators),
  };
  const start = decl.start;
  const end = decl.end;
  return [
    { id: nextId(compilation.ids), kind: "export", body: decl, start, end },
  ];
}

// `@component.import`: an interface a component imports, lowered in `src/component.fsh` to a class
// of its name whose static methods call the imports. `file` holds the declarations its types name.
/** @throws {CompileError} */
function componentImport(
  compilation: Mut<Compilation>,
  d: Ref<Stmt>,
  exported: boolean,
  pending: Ref<Pending>,
  file: Ref<Stmt[]>,
): Stmt[] {
  const at: Ref<Expr> = pending.decorator;
  if (pending.where !== "own" || d.kind !== "interface")
    throw catalogued(
      "E1104",
      "macros.componentImportTarget",
      [],
      at.start,
      at.end,
    );
  // A package that isn't one is refused here, in every build, not only a component's.
  importPackage(at);
  let made = parse(importSource(d, file), compilation.ids);
  let out: Stmt[] = [];
  while (made.length > 0) {
    let s = respanStmt(made.shift()!, { start: d.start, end: d.end });
    markGenerated(compilation.generated, { of: "stmt", node: s });
    out.push(
      exported && s.kind === "class"
        ? {
            id: nextId(compilation.ids),
            kind: "export",
            body: s,
            start: d.start,
            end: d.end,
          }
        : s,
    );
  }
  return out;
}

// `@durable`: an async function whose awaits its run records, lowered in `src/durable.fsh`.
/** @throws {CompileError | Error} */
function durable(
  compilation: Mut<Compilation>,
  d: Ref<Stmt>,
  exported: boolean,
  pending: Ref<Pending>,
): Stmt[] {
  const at: Ref<Expr> = pending.decorator;
  if (pending.where !== "own" || d.kind !== "function")
    throw catalogued("E1108", "macros.durableTarget", [], at.start, at.end);
  const body = durableBody(compilation, d, at);
  const decl: Stmt = {
    ...d,
    id: nextId(compilation.ids),
    decorators: withoutLast(d.decorators),
    body,
  };
  if (!exported) return [decl];
  const start = decl.start;
  const end = decl.end;
  return [
    { id: nextId(compilation.ids), kind: "export", body: decl, start, end },
  ];
}

// `@actor`: a class whose calls run one at a time on a task of its own, lowered in `src/actors.fsh`
// into its state and the handle callers hold.
/** @throws {CompileError | Error} */
function actor(
  compilation: Mut<Compilation>,
  d: Ref<Stmt>,
  exported: boolean,
  pending: Ref<Pending>,
): Stmt[] {
  const at: Ref<Expr> = pending.decorator;
  if (pending.where !== "own")
    throw catalogued("E1104", "macros.actorTarget", [], at.start, at.end);
  let out = actorClasses(compilation, d, at);
  if (!exported) return out;
  const handle = out.pop()!;
  const start = handle.start;
  const end = handle.end;
  out.push({
    id: nextId(compilation.ids),
    kind: "export",
    body: handle,
    start,
    end,
  });
  return out;
}

// `@binary(...)` on a field of a class deriving Binary: the field's byte order and length prefixes,
// kept among what the class derives as `binary <field> <little> <prefix>` until the derive reads them.
/** @throws {CompileError} */
function binaryField(
  compilation: Mut<Compilation>,
  d: Ref<Stmt>,
  exported: boolean,
  pending: Ref<Pending>,
): Stmt[] {
  const at: Ref<Expr> = pending.decorator;
  const misplaced = catalogued(
    "E1104",
    "macros.binaryMisplaced",
    [],
    at.start,
    at.end,
  );
  if (pending.where !== "member" || d.kind !== "class") throw misplaced;
  const m: Ref<ClassMember> = d.members[pending.index]!;
  const field =
    m.kind === "field" && typeof m.name === "string" ? m.name : undefined;
  if (field === undefined || !d.decorators.some((x) => derivesBinary(x)))
    throw misplaced;
  const options = binaryOptions(at);
  let members: ClassMember[] = [];
  for (let i: usize = 0; i < d.members.length; i++)
    members.push(
      i === pending.index
        ? withDecorators(d.members[i]!, withoutLast(d.members[i]!.decorators))
        : cloneClassMember(d.members[i]!),
    );
  const mark = `binary ${field} ${options.little ? 1 : 0} ${options.prefix}`;
  const decl: Stmt = {
    ...d,
    id: nextId(compilation.ids),
    members,
    derives: derivesWith(d.derives, [mark]),
  };
  if (!exported) return [decl];
  const start = decl.start;
  const end = decl.end;
  return [
    { id: nextId(compilation.ids), kind: "export", body: decl, start, end },
  ];
}

// `@version(n)` or `@version(n, migrateFn)` / `@version(n, { from?: PrevType, migrate: fn })`:
// marks a type alias, data-only interface, or class as a versioned stored record. The checker
// verifies the migration chain `1 -> 2 -> ... -> n` and codegen tags JSON with `"__v": n` and
// upgrades older records on `JSON.parse<T>`.
/** @throws {CompileError} */
function versionedType(
  compilation: Mut<Compilation>,
  d: Ref<Stmt>,
  exported: boolean,
  pending: Ref<Pending>,
): Stmt[] {
  const at: Ref<Expr> = pending.decorator;
  if (
    pending.where !== "own" ||
    (d.kind !== "typeAlias" && d.kind !== "interface" && d.kind !== "class")
  )
    throw new CompileError(
      "E1104",
      "'@version' applies to a type, interface, or class declaration",
      at.start,
      at.end,
    );
  if (d.typeParams.length > 0)
    throw new CompileError(
      "E1104",
      "'@version' cannot be placed on a generic declaration",
      at.start,
      at.end,
    );
  if (at.kind !== "call" || at.args.length === 0 || at.args.length > 2)
    throw new CompileError(
      "E1104",
      "'@version' takes a positive integer version number, as in '@version(1)' or '@version(2, migrateFn)'",
      at.start,
      at.end,
    );
  const arg0: Ref<Expr> = at.args[0]!;
  if (arg0.kind !== "int" || arg0.value < 1n || arg0.value > 9007199254740991n)
    throw new CompileError(
      "E1104",
      "'@version' requires a positive integer version number (>= 1)",
      arg0.start,
      arg0.end,
    );
  const version = (Number(arg0.value.toString()) ?? 0.0) as i64;
  if (version < 1)
    throw new CompileError(
      "E1104",
      "'@version' requires a positive integer version number (>= 1)",
      arg0.start,
      arg0.end,
    );
  let spec: VersionSpec = {
    version,
    start: at.start,
    end: at.end,
  };
  if (version === 1) {
    if (at.args.length > 1)
      throw new CompileError(
        "E1104",
        "'@version(1)' does not take a migration function; version 1 is the initial version",
        at.args[1]!.start,
        at.args[1]!.end,
      );
  } else {
    if (at.args.length < 2)
      throw new CompileError(
        "E1104",
        `'@version(${version})' requires a migration function from version ${version - 1}, as in '@version(${version}, migrateFn)' or '@version(${version}, { from: PrevType, migrate: migrateFn })'`,
        at.start,
        at.end,
      );
    const arg1: Ref<Expr> = at.args[1]!;
    if (arg1.kind === "ident") {
      spec.migrate = arg1.name;
      spec.migrateStart = arg1.start;
      spec.migrateEnd = arg1.end;
    } else if (arg1.kind === "object") {
      for (const p of arg1.props) {
        if (p.kind === "shorthand") {
          if (p.name === "migrate") {
            spec.migrate = p.name;
            spec.migrateStart = p.start;
            spec.migrateEnd = p.end;
          } else if (p.name === "from") {
            spec.from = p.name;
            spec.fromStart = p.start;
            spec.fromEnd = p.end;
          } else {
            throw new CompileError(
              "E1104",
              `unknown '@version' option '${p.name}'; expected 'from' or 'migrate'`,
              p.start,
              p.end,
            );
          }
        } else if (p.kind === "property" && typeof p.key === "string") {
          if (p.key === "migrate") {
            if (p.value.kind !== "ident")
              throw new CompileError(
                "E1104",
                "'@version' 'migrate' option must name a top-level function",
                p.value.start,
                p.value.end,
              );
            spec.migrate = p.value.name;
            spec.migrateStart = p.value.start;
            spec.migrateEnd = p.value.end;
          } else if (p.key === "from") {
            if (p.value.kind !== "ident")
              throw new CompileError(
                "E1104",
                "'@version' 'from' option must name the previous version's type",
                p.value.start,
                p.value.end,
              );
            spec.from = p.value.name;
            spec.fromStart = p.value.start;
            spec.fromEnd = p.value.end;
          } else {
            throw new CompileError(
              "E1104",
              `unknown '@version' option '${p.key}'; expected 'from' or 'migrate'`,
              p.start,
              p.end,
            );
          }
        } else {
          throw new CompileError(
            "E1104",
            "'@version' options object only accepts 'from' and 'migrate' properties",
            p.start,
            p.end,
          );
        }
      }
      if (spec.migrate === undefined)
        throw new CompileError(
          "E1104",
          `'@version(${version})' options object must specify a 'migrate' function`,
          arg1.start,
          arg1.end,
        );
    } else {
      throw new CompileError(
        "E1104",
        "'@version' migration argument must be a function name or '{ from?: PrevType, migrate: fn }'",
        arg1.start,
        arg1.end,
      );
    }
  }
  if (compilation.versionSpecs.has(d.start))
    throw new CompileError(
      "E1104",
      `duplicate '@version' decorator on '${d.name ?? "class"}'`,
      at.start,
      at.end,
    );
  compilation.versionSpecs.set(d.start, spec);
  let decl: Stmt;
  if (d.kind === "interface") {
    if (
      d.extends.length > 0 ||
      d.members.some((m) => m.kind !== "property" || typeof m.name !== "string")
    )
      throw new CompileError(
        "E1104",
        "'@version' on an interface requires a data-only interface with property fields",
        at.start,
        at.end,
      );
    const members: TypeMember[] = d.members.map((m) => cloneTypeMember(m));
    const rest: Expr[] =
      d.decorators !== undefined ? withoutLast(d.decorators) : [];
    decl = {
      id: nextId(compilation.ids),
      kind: "typeAlias",
      name: d.name,
      typeParams: [],
      type: {
        id: nextId(compilation.ids),
        kind: "object",
        members,
        start: d.start,
        end: d.end,
      },
      decorators: rest.length > 0 ? rest : undefined,
      start: d.start,
      end: d.end,
    };
  } else if (d.kind === "typeAlias") {
    const rest: Expr[] =
      d.decorators !== undefined ? withoutLast(d.decorators) : [];
    decl = {
      ...d,
      id: nextId(compilation.ids),
      decorators: rest.length > 0 ? rest : undefined,
    };
  } else {
    decl = {
      ...d,
      id: nextId(compilation.ids),
      decorators: withoutLast(d.decorators),
    };
  }
  if (!exported) return [decl];
  const start = decl.start;
  const end = decl.end;
  return [
    { id: nextId(compilation.ids), kind: "export", body: decl, start, end },
  ];
}

// Which of `json.rename`, `json.skip`, `json.default` and `json.strict` a decorator's callee is, if any.
function jsonAttribute(callee: Ref<Expr>): string | undefined {
  if (
    callee.kind !== "member" ||
    callee.object.kind !== "ident" ||
    callee.object.name !== "json"
  )
    return undefined;
  return ["rename", "skip", "default", "strict"].includes(callee.name)
    ? callee.name
    : undefined;
}

// `@json.strict` on a type alias, data-only interface, or `@derive(Json)` class: refuses unknown
// fields during JSON and form parsing and emits `"additionalProperties": false` in schemas.
/** @throws {CompileError} */
function jsonStrict(
  compilation: Mut<Compilation>,
  d: Ref<Stmt>,
  exported: boolean,
  pending: Ref<Pending>,
): Stmt[] {
  const at: Ref<Expr> = pending.decorator;
  if (
    pending.where !== "own" ||
    (d.kind !== "typeAlias" && d.kind !== "interface" && d.kind !== "class")
  )
    throw new CompileError(
      "E1104",
      "'@json.strict' applies to a type, interface, or class declaration",
      at.start,
      at.end,
    );
  if (at.kind === "call")
    throw new CompileError(
      "E1104",
      "'@json.strict' takes no arguments",
      at.start,
      at.end,
    );
  let decl: Stmt;
  if (d.kind === "class") {
    const hasJson =
      (d.derives !== undefined && d.derives.includes("Json")) ||
      d.decorators.some((x) => derivesJson(x));
    if (!hasJson)
      throw new CompileError(
        "E1104",
        "'@json.strict' on a class requires '@derive(Json)'",
        at.start,
        at.end,
      );
    if (d.derives !== undefined && d.derives.includes("JsonStrict"))
      throw new CompileError(
        "E1104",
        `duplicate '@json.strict' decorator on '${d.name ?? "class"}'`,
        at.start,
        at.end,
      );
    decl = {
      ...d,
      id: nextId(compilation.ids),
      decorators: withoutLast(d.decorators),
      derives: derivesWith(d.derives, ["JsonStrict"]),
    };
  } else if (d.kind === "interface") {
    if (
      d.extends.length > 0 ||
      d.members.some((m) => m.kind !== "property" || typeof m.name !== "string")
    )
      throw new CompileError(
        "E1104",
        "'@json.strict' on an interface requires a data-only interface with property fields",
        at.start,
        at.end,
      );
    if (compilation.strictJsonTypes.has(d.start))
      throw new CompileError(
        "E1104",
        `duplicate '@json.strict' decorator on '${d.name}'`,
        at.start,
        at.end,
      );
    compilation.strictJsonTypes.add(d.start);
    const members: TypeMember[] = d.members.map((m) => cloneTypeMember(m));
    const rest: Expr[] =
      d.decorators !== undefined ? withoutLast(d.decorators) : [];
    decl = {
      id: nextId(compilation.ids),
      kind: "typeAlias",
      name: d.name,
      typeParams: d.typeParams.map((tp) => cloneTypeParam(tp)),
      type: {
        id: nextId(compilation.ids),
        kind: "object",
        members,
        start: d.start,
        end: d.end,
      },
      decorators: rest.length > 0 ? rest : undefined,
      start: d.start,
      end: d.end,
    };
  } else {
    if (compilation.strictJsonTypes.has(d.start))
      throw new CompileError(
        "E1104",
        `duplicate '@json.strict' decorator on '${d.name}'`,
        at.start,
        at.end,
      );
    compilation.strictJsonTypes.add(d.start);
    const rest: Expr[] =
      d.decorators !== undefined ? withoutLast(d.decorators) : [];
    decl = {
      ...d,
      id: nextId(compilation.ids),
      decorators: rest.length > 0 ? rest : undefined,
    };
  }
  if (!exported) return [decl];
  const start = decl.start;
  const end = decl.end;
  return [
    { id: nextId(compilation.ids), kind: "export", body: decl, start, end },
  ];
}

// `@json.rename("key")`, `@json.skip` and `@json.default(value)` on a field of a class deriving
// Json, kept among what the class derives as `json <attribute> <field> <argument>`, the key or the
// default as JSON text, for the class's record to hold.
/** @throws {CompileError} */
function jsonField(
  compilation: Mut<Compilation>,
  d: Ref<Stmt>,
  exported: boolean,
  pending: Ref<Pending>,
): Stmt[] {
  const at: Ref<Expr> = pending.decorator;
  const callee: Ref<Expr> = at.kind === "call" ? at.callee : at;
  const attribute = jsonAttribute(callee)!;
  if (pending.where !== "member" || d.kind !== "class")
    throw new CompileError(
      "E1104",
      `'@json.${attribute}' applies to a field of a class with '@derive(Json)'`,
      at.start,
      at.end,
    );
  const m: Ref<ClassMember> = d.members[pending.index]!;
  const field =
    m.kind === "field" &&
    typeof m.name === "string" &&
    !m.modifiers.includes("static") &&
    !m.name.startsWith("#")
      ? m.name
      : undefined;
  if (field === undefined || !d.decorators.some((x) => derivesJson(x)))
    throw new CompileError(
      "E1104",
      `'@json.${attribute}' applies to a field of a class with '@derive(Json)'`,
      at.start,
      at.end,
    );
  const count = at.kind === "call" ? at.args.length : 0;
  let markKind = attribute;
  let argument = "";
  let extraMember: ClassMember | undefined = undefined;
  if (attribute === "skip") {
    if (at.kind === "call")
      throw new CompileError(
        "E1104",
        "'@json.skip' takes no arguments",
        at.start,
        at.end,
      );
  } else if (at.kind !== "call" || count !== 1) {
    throw new CompileError(
      "E1104",
      attribute === "rename"
        ? `'@json.rename' takes the field's JSON key as a string, as in '@json.rename("user_id")'`
        : "'@json.default' takes the value a missing field reads as, as in '@json.default(0)'",
      at.start,
      at.end,
    );
  } else if (attribute === "rename") {
    const key: Ref<Expr> = at.args[0]!;
    if (key.kind !== "string")
      throw new CompileError(
        "E1104",
        `'@json.rename' takes the field's JSON key as a string, as in '@json.rename("user_id")'`,
        at.start,
        at.end,
      );
    argument = key.value;
  } else {
    const expr: Ref<Expr> = at.args[0]!;
    const constant = tryConstantJson(expr);
    if (constant !== undefined) {
      argument = constant;
    } else {
      markKind = "computed";
      const methodName = `__fsh_json_default_${field}`;
      argument = methodName;
      let returnType: TypeNode | undefined = undefined;
      if (m.kind === "field" && m.type !== undefined) {
        const freshType = renumberTypeNode(cloneTypeNode(m.type), () =>
          nextId(compilation.ids),
        );
        if (m.optional) {
          const nullNode: TypeNode = {
            id: nextId(compilation.ids),
            kind: "ref",
            name: "null",
            args: [],
            start: m.start,
            end: m.end,
          };
          returnType = {
            id: nextId(compilation.ids),
            kind: "union",
            types: [freshType, nullNode],
            start: m.start,
            end: m.end,
          };
        } else {
          returnType = freshType;
        }
      }
      const body: Stmt[] = renumberStmts(
        [
          {
            id: nextId(compilation.ids),
            kind: "return",
            value: cloneExpr(expr),
            start: expr.start,
            end: expr.end,
          },
        ],
        () => nextId(compilation.ids),
      );
      extraMember = {
        id: nextId(compilation.ids),
        kind: "method",
        name: methodName,
        modifiers: ["private", "static"],
        decorators: [],
        optional: false,
        generator: false,
        typeParams: [],
        params: [],
        returnType,
        body,
        start: expr.start,
        end: expr.end,
      };
    }
  }
  const taken = `json ${markKind} ${field} `;
  const dup =
    attribute === "default"
      ? d.derives !== undefined &&
        d.derives.some(
          (x) =>
            x.startsWith(`json default ${field} `) ||
            x.startsWith(`json computed ${field} `),
        )
      : d.derives !== undefined && d.derives.some((x) => x.startsWith(taken));
  if (dup)
    throw new CompileError(
      "E1104",
      `'${field}' already has '@json.${attribute}'`,
      at.start,
      at.end,
    );
  let members: ClassMember[] = [];
  for (let i: usize = 0; i < d.members.length; i++)
    members.push(
      i === pending.index
        ? withDecorators(d.members[i]!, withoutLast(d.members[i]!.decorators))
        : cloneClassMember(d.members[i]!),
    );
  if (extraMember !== undefined) members.push(extraMember);
  const decl: Stmt = {
    ...d,
    id: nextId(compilation.ids),
    members,
    derives: derivesWith(d.derives, [taken + argument]),
  };
  if (!exported) return [decl];
  const start = decl.start;
  const end = decl.end;
  return [
    { id: nextId(compilation.ids), kind: "export", body: decl, start, end },
  ];
}

// A constant `@json.default` value as JSON text: a number, string, boolean or null, or an array
// of them; undefined when the argument is a computed expression evaluated on each missing field.
function tryConstantJson(e: Ref<Expr>): string | undefined {
  if (e.kind === "int") return `${e.value}`;
  if (e.kind === "float") return JSON.stringify(e.value);
  if (e.kind === "string") return JSON.stringify(e.value);
  if (e.kind === "bool") return e.value ? "true" : "false";
  if (e.kind === "null") return "null";
  if (
    e.kind === "unary" &&
    e.op === "-" &&
    (e.operand.kind === "int" || e.operand.kind === "float")
  ) {
    const inner = tryConstantJson(e.operand);
    return inner !== undefined ? `-${inner}` : undefined;
  }
  if (e.kind === "array") {
    let parts: string[] = [];
    for (const x of e.elements) {
      if (x === undefined || x.kind === "spread") return undefined;
      const part = tryConstantJson(x);
      if (part === undefined) return undefined;
      parts.push(part);
    }
    return `[${parts.join(",")}]`;
  }
  return undefined;
}

// Whether a decorator is `@derive(...)` naming Json.
function derivesJson(x: Ref<Expr>): boolean {
  return (
    x.kind === "call" &&
    x.callee.kind === "ident" &&
    x.callee.name === "derive" &&
    x.args.some((a) => a.kind === "ident" && a.name === "Json")
  );
}

// Whether a decorator is `@derive(...)` naming Binary.
function derivesBinary(x: Ref<Expr>): boolean {
  return derivesNamed(x, "Binary");
}

// Whether a class or an enum derives Hash and not Eq, here or in another of its decorators.
function hashWithoutEq(d: Ref<Stmt>, names: Ref<string[]>): boolean {
  if (!names.includes("Hash")) return false;
  if (d.kind === "enum")
    return (
      !derivesWith(d.derives, names).includes("Eq") &&
      !(
        d.decorators !== undefined &&
        d.decorators.some((x) => derivesNamed(x, "Eq"))
      )
    );
  if (d.kind === "class")
    return (
      !derivesWith(d.derives, names).includes("Eq") &&
      !d.decorators.some((x) => derivesNamed(x, "Eq"))
    );
  return false;
}

// Whether a decorator is `@derive(...)` naming `name`.
function derivesNamed(x: Ref<Expr>, name: string): boolean {
  return (
    x.kind === "call" &&
    x.callee.kind === "ident" &&
    x.callee.name === "derive" &&
    x.args.some((a) => a.kind === "ident" && a.name === name)
  );
}

// The options `@binary` left among what a class derives, by field.
function binaryMarks(derives: Ref<string[]>): Map<string, BinaryOptions> {
  let out = new Map<string, BinaryOptions>();
  for (const mark of derives) {
    if (!mark.startsWith("binary ")) continue;
    const parts = mark.split(" ");
    out.set(parts[1]!, {
      little: parts[2] === "1",
      prefix: parts[3] === "1" ? 1 : parts[3] === "2" ? 2 : 4,
    });
  }
  return out;
}

const DERIVABLE = [
  "Eq",
  "Ord",
  "Hash",
  "Json",
  "Binary",
  "MessagePack",
  "Cbor",
  "Copy",
  "Default",
];

// The codec members a derive adds to class d from `source`, the class its generator wrote, spanned
// at the decorator.
/** @throws {CompileError | Error} */
function codecMembers(
  compilation: Mut<Compilation>,
  d: Ref<Extract<Stmt, { kind: "class" }>>,
  what: string,
  source: string,
  at: Ref<Expr>,
): ClassMember[] {
  if (d.name === undefined)
    throw catalogued("E1104", "macros.codecUnnamed", [what], at.start, at.end);
  if (d.typeParams.length > 0)
    throw catalogued("E1104", "macros.codecGeneric", [what], at.start, at.end);
  let made = parse(source, compilation.ids);
  let made0 = made.shift();
  if (made0 === undefined || made0.kind !== "class")
    throw new Error(
      `internal error: the derived ${what} codec didn't parse as a class`,
    );
  let out: ClassMember[] = [];
  while (made0.members.length > 0) {
    const method = respanClassMember(made0.members.shift()!, {
      start: at.start,
      end: at.end,
    });
    markGenerated(
      compilation.generated,
      { of: "classMember", node: method },
      derivedAt(at, d.start, d.end),
    );
    out.push(method);
  }
  return out;
}

// What a declaration derives, with `names` after what it derived before.
function derivesWith(
  before: Ref<string[] | undefined>,
  names: Ref<string[]>,
): string[] {
  let all: string[] = before !== undefined ? [...before] : [];
  for (const n of names) all.push(n);
  return all;
}

// A list of decorators without its last one, which is applying now.
function withoutLast(list: Ref<Expr[] | undefined>): Expr[] {
  return list === undefined ? [] : list.slice(0, -1);
}

// Whether a class has its own instance method `name`.
function hasMethod(members: Ref<ClassMember[]>, name: string): boolean {
  for (const m of members)
    if (
      m.kind === "method" &&
      memberName(m) === name &&
      !m.modifiers.includes("static")
    )
      return true;
  return false;
}

// `@derive(Ord)`'s `compare`, ordering by the base's `compare` and then each field in the order
// the class declares them, negative when `this` comes first. `<` and `sort()` call it.
/** @throws {CompileError | Error} */
function compareMethod(
  compilation: Mut<Compilation>,
  d: Ref<Extract<Stmt, { kind: "class" }>>,
  at: Ref<Expr>,
): ClassMember {
  const base = baseName(d.extends);
  if (base === "Map" || base === "Set")
    throw new CompileError(
      "E1104",
      `'derive(Ord)' can't order a class extending '${base === "Map" ? "Map" : "Set"}', which has no order; write the class's 'compare'`,
      at.start,
      at.end,
    );
  let body =
    d.extends !== undefined
      ? "const base = super.compare(other); if (base !== 0) return base; "
      : "";
  for (const f of fieldNames(d.members))
    body += `if (${fieldAccess("this", f)} < ${fieldAccess("other", f)}) return -1; if (${fieldAccess("other", f)} < ${fieldAccess("this", f)}) return 1; `;
  let made = parse(
    `class X { compare(other: Ref<this>): i64 { ${body}return 0; } }`,
    compilation.ids,
  );
  let made0 = made.shift();
  if (made0 === undefined || made0.kind !== "class")
    throw new Error(
      "internal error: the derived 'compare' didn't parse as a class",
    );
  const method = respanClassMember(made0.members.shift()!, {
    start: at.start,
    end: at.end,
  });
  markGenerated(
    compilation.generated,
    { of: "classMember", node: method },
    derivedAt(at, d.start, d.end),
  );
  compilation.upcasts.add(`${at.start}:${at.end}`);
  return method;
}

// Whether a class has its own static `default`, which `T.default()` calls in its place.
function hasStaticDefault(members: Ref<ClassMember[]>): boolean {
  for (const m of members)
    if (memberName(m) === "default" && m.modifiers.includes("static"))
      return true;
  return false;
}

// `@derive(Default)`: a `static default()` making the class with its constructor, each parameter
// property given its type's default. With no constructor, each field written without a value
// starts at its type's default. Those defaults are `default of<T>()`, which the checker makes
// once it knows the type, as it does `T.default()`.
/** @throws {CompileError | Error} */
function defaulted(
  compilation: Mut<Compilation>,
  d: Ref<Extract<Stmt, { kind: "class" }>>,
  members: Ref<ClassMember[]>,
  at: Ref<Expr>,
): ClassMember[] {
  if (d.name === undefined)
    throw catalogued("E1104", "macros.defaultUnnamed", [], at.start, at.end);
  if (d.typeParams.length > 0)
    throw catalogued("E1104", "macros.defaultGeneric", [], at.start, at.end);
  if (d.abstract)
    throw catalogued("E1104", "macros.defaultAbstract", [], at.start, at.end);
  let args: Expr[] = [];
  let out: ClassMember[] = [];
  const constructs = members.some(
    (m) => m.kind === "constructor" && m.body !== undefined,
  );
  let made = false;
  for (const m of members) {
    let copy = cloneClassMember(m);
    if (
      !constructs &&
      copy.kind === "field" &&
      copy.init === undefined &&
      !copy.optional &&
      !copy.definite &&
      !copy.modifiers.includes("static")
    ) {
      const field = typeof copy.name === "string" ? copy.name : undefined;
      if (copy.type === undefined)
        throw field !== undefined
          ? catalogued(
              "E1104",
              "macros.defaultType",
              [field!],
              copy.start,
              copy.end,
            )
          : catalogued(
              "E1104",
              "macros.defaultTypeField",
              [],
              copy.start,
              copy.end,
            );
      copy.init = defaultOf(compilation, copy.type!, {
        start: at.start,
        end: at.end,
      });
    }
    if (m.kind === "constructor" && m.body !== undefined && !made) {
      made = true;
      for (const p of m.params) {
        if (p.optional || p.rest || p.default !== undefined) break;
        const named: Ref<Pattern> = p.pattern;
        const param = named.kind === "ident" ? named.name : undefined;
        if (p.modifiers.length === 0)
          throw param !== undefined
            ? catalogued(
                "E1104",
                "macros.defaultNotProperty",
                [param!],
                p.start,
                p.end,
              )
            : catalogued(
                "E1104",
                "macros.defaultNotPropertyParameter",
                [],
                p.start,
                p.end,
              );
        if (p.type === undefined)
          throw param !== undefined
            ? catalogued(
                "E1104",
                "macros.defaultType",
                [param!],
                p.start,
                p.end,
              )
            : catalogued(
                "E1104",
                "macros.defaultTypeParameter",
                [],
                p.start,
                p.end,
              );
        args.push(
          defaultOf(compilation, p.type!, { start: at.start, end: at.end }),
        );
      }
    }
    out.push(copy);
  }
  let parsed = parse(
    `class X { static default(): ${d.name!} {} }`,
    compilation.ids,
  );
  let class0 = parsed.shift();
  if (class0 === undefined || class0.kind !== "class")
    throw new Error(
      "internal error: the derived 'default' didn't parse as a class",
    );
  let method = respanClassMember(class0.members.shift()!, {
    start: at.start,
    end: at.end,
  });
  if (method.kind !== "method")
    throw new Error(
      "internal error: the derived 'default' didn't parse as a method",
    );
  const span = { start: at.start, end: at.end };
  const callee: Expr = {
    id: nextId(compilation.ids),
    kind: "ident",
    name: d.name!,
    ...span,
  };
  const value: Expr = {
    id: nextId(compilation.ids),
    kind: "new",
    callee,
    typeArgs: [],
    args,
    ...span,
  };
  method.body = [
    { id: nextId(compilation.ids), kind: "return", value, ...span },
  ];
  markGenerated(
    compilation.generated,
    { of: "classMember", node: method },
    derivedAt(at, d.start, d.end),
  );
  out.push(method);
  return out;
}

// The default of a type written `t`, at `at`.
function defaultOf(
  compilation: Mut<Compilation>,
  t: Ref<TypeNode>,
  at: Ref<Span>,
): Expr {
  let ids: Mut<Ids> = compilation.ids;
  const callee: Expr = {
    id: nextId(ids),
    kind: "ident",
    name: "default of",
    start: at.start,
    end: at.end,
  };
  // The type stands where it is written too, and a node standing twice has an id in each.
  const own = renumberTypeNode(cloneTypeNode(t), () => nextId(ids));
  return {
    id: nextId(ids),
    kind: "call",
    callee,
    typeArgs: [own],
    args: [],
    optional: false,
    start: at.start,
    end: at.end,
  };
}

// The fields a class declares, its parameter properties among them.
function fieldNames(members: Ref<ClassMember[]>): string[] {
  let fields: string[] = [];
  for (const m of members) {
    if (m.kind === "field") {
      const name: Ref<PropertyName> = m.name;
      if (typeof name === "string" && !m.modifiers.includes("static"))
        fields.push(name);
    }
    if (m.kind === "constructor") {
      for (const p of m.params) {
        const pattern: Ref<Pattern> = p.pattern;
        if (p.modifiers.length > 0 && pattern.kind === "ident")
          fields.push(pattern.name);
      }
    }
  }
  return fields;
}

// The name a class's `extends` writes, through any type arguments.
function baseName(e: Ref<Expr | undefined>): string | undefined {
  if (e === undefined) return undefined;
  const base: Ref<Expr> = e.kind === "instantiation" ? e.expr : e;
  return base.kind === "ident" ? base.name : undefined;
}

// A member's name, when it has one written as a name.
function memberName(m: Ref<ClassMember>): string {
  if (
    m.kind !== "field" &&
    m.kind !== "method" &&
    m.kind !== "get" &&
    m.kind !== "set"
  )
    return "";
  const name: Ref<PropertyName> = m.name;
  return typeof name === "string" ? name : "";
}

// A top-level statement's declaration: an export's body, an ambient interface or other ambient
// declaration's body, or the statement itself. A declared C function stays whole, since its
// macros take the `declare` statement.
function declOf(s: Ref<Stmt>): Ref<Stmt> {
  if (s.kind === "export") return s.body;
  if (s.kind === "declare" && !declaresFunction(s)) return s.body;
  return s;
}

function declaresFunction(s: Ref<Stmt>): boolean {
  return s.kind === "declare" && s.body.kind === "function";
}

// A declaration's own decorators, none for a kind that can't have any.
function ownDecorators(d: Ref<Stmt>): Ref<Expr[]> | undefined {
  if (d.kind === "class") return d.decorators;
  if (d.kind === "function") return present(d.decorators);
  if (d.kind === "enum") return present(d.decorators);
  if (d.kind === "typeAlias") return present(d.decorators);
  if (d.kind === "interface") return present(d.decorators);
  if (d.kind === "declare" && d.body.kind === "function")
    return present(d.body.decorators);
  return undefined;
}

// A function's parameters, or a declared C function's.
function paramsOf(d: Ref<Stmt>): Ref<Param[]> | undefined {
  if (d.kind === "function") return d.params;
  if (d.kind === "declare" && d.body.kind === "function") return d.body.params;
  return undefined;
}

// An optional list, as a borrow of it when there is one.
function present(list: Ref<Expr[] | undefined>): Ref<Expr[]> | undefined {
  if (list === undefined) return undefined;
  return list;
}

// A class member's parameters, for the kinds that have them.
function memberParams(m: Ref<ClassMember>): Ref<Param[]> | undefined {
  if (m.kind === "method") return m.params;
  if (m.kind === "constructor") return m.params;
  if (m.kind === "get" || m.kind === "set") return m.params;
  if (m.kind === "index") return m.params;
  return undefined;
}

type Where = "own" | "member" | "param" | "memberParam";
type Placed = { decorator: Expr; where: Where };

// Each decorator a declaration holds, with where it is written: its own, its members' and their
// parameters', then its parameters'.
function placed(d: Ref<Stmt>): Placed[] {
  let out: Placed[] = [];
  const own = ownDecorators(d);
  if (own !== undefined)
    for (const x of own) out.push({ decorator: cloneExpr(x), where: "own" });
  if (d.kind === "class") {
    for (const m of d.members) {
      for (const x of m.decorators)
        out.push({ decorator: cloneExpr(x), where: "member" });
      const params = memberParams(m);
      if (params !== undefined)
        for (const p of params)
          for (const x of p.decorators)
            out.push({ decorator: cloneExpr(x), where: "memberParam" });
    }
  }
  const params = paramsOf(d);
  if (params !== undefined)
    for (const p of params)
      for (const x of p.decorators)
        out.push({ decorator: cloneExpr(x), where: "param" });
  return out;
}

// Every file's statements copied, so linking the copy leaves the files as written, and the copy
// of each decorated statement, by the id of the one it copies. An import's target and a global
// stay the handles the files hold, as linking reads only where each one is.
function copied(
  ids: Mut<Ids>,
  loaded: Ref<Loaded>,
  sites: Ref<Site[]>,
): { loaded: Loaded; of: Map<usize, Stmt> } {
  let wanted = new Set<usize>();
  for (const site of sites)
    wanted.add(loaded.modules[site.module]!.statements[site.index]!.id);
  let of = new Map<usize, Stmt>();
  let modules: Module[] = [];
  for (let k: usize = 0; k < loaded.modules.length; k++) {
    const m: Ref<Module> = loaded.modules[k]!;
    let fresh = renumberStmts(cloneStmts(m.statements), () => nextId(ids));
    fresh.reverse();
    let statements: Stmt[] = [];
    let targets = new NodeMap<Stmt, Module>();
    while (fresh.length > 0) {
      const s = fresh.pop()!;
      const written: Ref<Stmt> = m.statements[statements.length]!;
      const target = m.targets.get(written);
      if (target !== undefined) targets.set(cloneStmt(s), target);
      if (wanted.has(written.id)) {
        // The copy stands in both, as one statement.
        const [kept, seen] = dup(s);
        of.set(written.id, seen);
        statements.push(kept);
      } else statements.push(s);
    }
    let globals = new Map<string, Module>();
    for (const name of m.globals.keys())
      globals.set(name, m.globals.get(name)!);
    const owner: Ref<{ name: string; dir: string; lib: string } | undefined> =
      m.owner;
    modules.push({
      path: m.path,
      file: m.file,
      base: m.base,
      src: m.src,
      statements,
      targets,
      globals,
      whole: m.whole,
      owner:
        owner === undefined
          ? undefined
          : { name: owner.name, dir: owner.dir, lib: owner.lib },
      pkg: m.pkg,
    });
  }
  // Linking the copy reads its files alone.
  return { loaded: { modules, sources: [], packages: [], rust: [] }, of };
}

// The names a file means by itself: its own declarations and its imports.
function namesIn(module: Ref<Module>): Set<string> {
  let names = new Set<string>();
  for (const s of module.statements) for (const n of namesOf(s)) names.add(n);
  for (const s of module.statements) {
    if (s.kind !== "import") continue;
    const fallback = s.default;
    if (fallback !== undefined) names.add(fallback);
    const namespace = s.namespace;
    if (namespace !== undefined) names.add(namespace);
    const named: Ref<Specifier[] | undefined> = s.named;
    if (named === undefined) continue;
    for (const x of named) {
      const alias = x.alias;
      names.add(alias !== undefined ? alias : x.name);
    }
  }
  return names;
}

// The declaration each name a file declares or imports refers to, as written so far: an import
// is followed to the file declaring the name.
function declarationsIn(loaded: Ref<Loaded>, module: usize): Map<string, Stmt> {
  let out = new Map<string, Stmt>();
  const m: Ref<Module> = loaded.modules[module]!;
  for (const s of m.statements) {
    const d = declOf(s);
    for (const n of namesOf(s)) {
      if (!out.has(n)) out.set(n, cloneStmt(d));
    }
  }
  for (const s of m.statements) {
    if (s.kind !== "import") continue;
    const named: Ref<Specifier[] | undefined> = s.named;
    if (named === undefined) continue;
    const target = m.targets.get(s);
    if (target === undefined) continue;
    for (const t of loaded.modules) {
      if (t.base !== target.base) continue;
      for (const x of named) {
        const local = x.alias !== undefined ? x.alias : x.name;
        if (out.has(local)) continue;
        const d = declarationIn(loaded, t, x.name, 1);
        if (d !== undefined) out.set(local, d);
      }
      break;
    }
  }
  return out;
}

// How many imports deep a name is followed, past which a ring of re-exports gives nothing.
const IMPORTS_DEEP: usize = 32;

function declarationIn(
  loaded: Ref<Loaded>,
  m: Ref<Module>,
  name: string,
  depth: usize,
): Stmt | undefined {
  if (depth > IMPORTS_DEEP) return undefined;
  for (const s of m.statements)
    if (namesOf(s).includes(name)) return cloneStmt(declOf(s));
  for (const s of m.statements) {
    let original: string | undefined = undefined;
    if (s.kind === "import") original = importedAs(s.named, name);
    else if (s.kind === "exportNamed" && s.module !== undefined)
      original = importedAs(s.specifiers, name);
    if (original === undefined) continue;
    const target = m.targets.get(s);
    if (target === undefined) return undefined;
    for (const t of loaded.modules)
      if (t.base === target.base)
        return declarationIn(loaded, t, original, depth + 1);
    return undefined;
  }
  return undefined;
}

// The name a specifier list brings in as `name` has in the file it comes from.
function importedAs(
  named: Ref<Specifier[] | undefined>,
  name: string,
): string | undefined {
  if (named === undefined) return undefined;
  for (const x of named) {
    const alias = x.alias;
    if ((alias !== undefined ? alias : x.name) === name) return x.name;
  }
  return undefined;
}

// The statements of the macro code a macro reaches, its own first, by their places in it.
function reached(code: Ref<Stmt[]>, macro: string): usize[] {
  let byName = new Map<string, usize>();
  for (let i: usize = 0; i < code.length; i++)
    for (const n of namesOf(code[i]!)) byName.set(n, i);
  let found = new Set<usize>();
  let order: usize[] = [];
  let stack: usize[] = [];
  const first = byName.get(macro);
  if (first !== undefined) stack.push(first);
  // Each is taken before what it uses, and what it uses in order, as a recursive walk would.
  while (stack.length > 0) {
    const i = stack.pop()!;
    if (found.has(i)) continue;
    found.add(i);
    order.push(i);
    const names = [...freeNames(code[i]!)];
    for (let k = names.length; k > 0; k--) {
      const used = byName.get(names[k - 1]!);
      if (used !== undefined) stack.push(used);
    }
  }
  return order;
}

function decorated(loaded: Ref<Loaded>): Site[] {
  let sites: Site[] = [];
  for (let module: usize = 0; module < loaded.modules.length; module++) {
    const statements: Ref<Stmt[]> = loaded.modules[module]!.statements;
    for (let index: usize = 0; index < statements.length; index++)
      if (placed(declOf(statements[index]!)).length > 0)
        sites.push({ module, index });
  }
  return sites;
}

// The decorator that applies next: a member's parameter's, then the member's, then a
// parameter's, nearest first, before the declaration's own. `index` is the member's or the
// parameter's place, and `param` a member's parameter's.
type Pending = { where: Where; index: usize; param: usize; decorator: Expr };
/** @throws {Error} */
function pendingOf(d: Ref<Stmt>): Pending {
  if (d.kind === "class") {
    for (let index: usize = 0; index < d.members.length; index++) {
      const m: Ref<ClassMember> = d.members[index]!;
      const params = memberParams(m);
      if (params !== undefined) {
        for (let param: usize = 0; param < params.length; param++) {
          const decorators: Ref<Expr[]> = params[param]!.decorators;
          if (decorators.length > 0)
            return {
              where: "memberParam",
              index,
              param,
              decorator: cloneExpr(decorators[decorators.length - 1]!),
            };
        }
      }
      const decorators: Ref<Expr[]> = m.decorators;
      if (decorators.length > 0)
        return {
          where: "member",
          index,
          param: 0,
          decorator: cloneExpr(decorators[decorators.length - 1]!),
        };
    }
  }
  const params = paramsOf(d);
  if (params !== undefined) {
    for (let index: usize = 0; index < params.length; index++) {
      const decorators: Ref<Expr[]> = params[index]!.decorators;
      if (decorators.length > 0)
        return {
          where: "param",
          index,
          param: 0,
          decorator: cloneExpr(decorators[decorators.length - 1]!),
        };
    }
  }
  const own = ownDecorators(d);
  if (own === undefined || own.length === 0)
    throw new Error(
      "internal error: a declaration with no decorator left to apply",
    );
  return {
    where: "own",
    index: 0,
    param: 0,
    decorator: cloneExpr(own[own.length - 1]!),
  };
}

// How many values a macro takes before a decorator's arguments: what it is applied to, then the
// member's index or the parameter's, or both for a member's parameter.
function leading(where: Where): usize {
  if (where === "own") return 1;
  return where === "memberParam" ? 3 : 2;
}

export function macroFunctions(program: Ref<Stmt[]>): Map<string, Func> {
  let found = new Map<string, Func>();
  for (const s of program) {
    const d = declOf(s);
    if (d.kind === "function" && d.macro && d.lint !== true)
      found.set(d.name, cloneFunc(d));
  }
  return found;
}

// A name as written, without the suffix the linker gives it.
const written = (name: string) => name.replace(/-fsh\d+$/, "");

// The macro a decorator names, `@name` or `@name(args)`.
/** @throws {CompileError} */
function macroOf(d: Ref<Expr>, macros: Ref<Map<string, Func>>): Func {
  const callee: Ref<Expr> = d.kind === "call" ? d.callee : d;
  if (callee.kind !== "ident")
    throw catalogued("E1104", "macros.decoratorName", [], d.start, d.end);
  const macro = macros.get(callee.name);
  if (macro === undefined) {
    const hint = didYouMean(
      written(callee.name),
      [...macros.keys()]
        .map(written)
        .concat([
          "derive",
          "durable",
          "actor",
          "blocking",
          "noPanic",
          "probe",
          "weak",
          "init",
          "threadLocal",
          "budget",
        ]),
    );
    throw hint !== ""
      ? catalogued(
          "E1104",
          "macros.notMacroHint",
          [written(callee.name), hint],
          callee.start,
          callee.end,
        )
      : catalogued(
          "E1104",
          "macros.notMacro",
          [written(callee.name)],
          callee.start,
          callee.end,
        );
  }
  return macro;
}

// A decorator's argument: its syntax, for a parameter typed `Ast` or `AstExpr`, or else the
// name of the constant that computes its value.
type Argument = {
  expr: Expr | undefined;
  syntax: boolean;
  name?: string;
  none?: true;
};

// Whether a type annotation is an index's, as an array is indexed, `usize`, or as an integer is
// written, `i64`.
function isIndex(t: Ref<TypeNode | undefined>): boolean {
  return (
    t !== undefined &&
    t.kind === "ref" &&
    (t.name === "i64" || t.name === "usize")
  );
}

// A decorator's arguments, the constant computing each one taken as a value added to `constants`.
/** @throws {CompileError} */
function argumentsOf(
  compilation: Mut<Compilation>,
  d: Ref<Expr>,
  macros: Ref<Map<string, Func>>,
  where: Where,
  constants: Mut<Stmt[]>,
): Argument[] {
  const macro = macroOf(d, macros);
  const before = leading(where);
  const indexed = macro.params.length > 1 && isIndex(macro.params[1]!.type);
  if (
    where === "memberParam" &&
    !(indexed && macro.params.length > 2 && isIndex(macro.params[2]!.type))
  ) {
    throw new CompileError(
      "E1103",
      "a macro on a method's or constructor's parameter takes the class, the member's index and the parameter's index, as in 'macro function check(input: Ast, member: i64, param: i64): Ast'",
      d.start,
      d.end,
    );
  }
  if (before === 2 && !indexed) {
    throw catalogued(
      "E1103",
      where === "member" ? "macros.memberParams" : "macros.parameterParams",
      [],
      d.start,
      d.end,
    );
  }
  const given: usize = d.kind === "call" ? d.args.length : 0;
  const params = macro.params.slice(before as i64);
  let needed: usize = 0;
  for (const p of params) if (p.default === undefined && !p.optional) needed++;
  if (given < needed || given > params.length) {
    const index = where === "own" && indexed && given < needed ? "Index" : "";
    const name = written(macro.name);
    // With one parameter, a range is "0 to 1 argument".
    if (needed === params.length)
      throw params.length === 1
        ? catalogued(
            "E1103",
            `macros.argumentOne${index}`,
            [name, `${given}`],
            d.start,
            d.end,
          )
        : catalogued(
            "E1103",
            `macros.arguments${index}`,
            [name, `${needed}`, `${given}`],
            d.start,
            d.end,
          );
    throw params.length === 1
      ? catalogued(
          "E1103",
          `macros.argumentRangeOne${index}`,
          [name, `${given}`],
          d.start,
          d.end,
        )
      : catalogued(
          "E1103",
          `macros.argumentRange${index}`,
          [name, `${needed}`, `${params.length}`, `${given}`],
          d.start,
          d.end,
        );
  }
  // A parameter left out takes its default, the macro's own code computing its value, or else
  // nothing.
  let out: Argument[] = [];
  for (let i: usize = 0; i < params.length; i++) {
    const param: Ref<Param> = params[i]!;
    const t: Ref<TypeNode | undefined> = param.type;
    const fallback: Ref<Expr | undefined> = param.default;
    let expr: Expr;
    if (d.kind === "call" && i < d.args.length) {
      expr = cloneExpr(d.args[i]!);
      if (
        t !== undefined &&
        t.kind === "ref" &&
        (t.name === "Ast" || t.name === "AstExpr") &&
        t.args.length === 0
      ) {
        out.push({ expr, syntax: true });
        continue;
      }
    } else if (fallback !== undefined) expr = cloneExpr(fallback);
    else {
      out.push({ expr: cloneExpr(d), syntax: false, none: true });
      continue;
    }
    const name = `__fishArgument${compilation.counts.constants++}`;
    const start = expr.start;
    const end = expr.end;
    constants.push({
      id: nextId(compilation.ids),
      kind: "let",
      keyword: "const",
      declarations: [
        {
          id: nextId(compilation.ids),
          target: {
            id: nextId(compilation.ids),
            kind: "ident",
            name,
            start,
            end,
          },
          type: t === undefined ? undefined : cloneTypeNode(t),
          init: expr,
          start,
          end,
        },
      ],
      start,
      end,
    });
    out.push({ expr: undefined, syntax: false, name });
  }
  return out;
}

// What a top-level statement declares.
function namesOf(s: Ref<Stmt>): string[] {
  const d = declOf(s);
  if (d.kind === "let") {
    let out: string[] = [];
    for (const x of d.declarations) {
      const target: Ref<Pattern> = x.target;
      if (target.kind === "ident") out.push(target.name);
    }
    return out;
  }
  if (d.kind === "class") {
    const name = d.name;
    return name !== undefined ? [name] : [];
  }
  if (
    d.kind === "function" ||
    d.kind === "typeAlias" ||
    d.kind === "interface" ||
    d.kind === "enum" ||
    d.kind === "namespace" ||
    d.kind === "importEquals" ||
    d.kind === "exportAsNamespace"
  )
    return [d.name];
  return [];
}

// The first name a top-level statement declares.
function firstName(s: Ref<Stmt>): string | undefined {
  const names = namesOf(s);
  return names.length > 0 ? names[0]! : undefined;
}

// Accessing `name` on `recv`, bracketing names that are not plain identifiers.
function fieldAccess(recv: string, name: string): string {
  return /^[A-Za-z_$][\w$]*$/.test(name)
    ? `${recv}.${name}`
    : `${recv}[${JSON.stringify(name)}]`;
}

// The names a statement uses from outside it, as values or types: those it doesn't bind itself.
function freeNames(s: Ref<Stmt>): Set<string> {
  let used = new Set<string>();
  const top = declOf(s);
  collectFree({ of: "stmt", node: top }, false, new Set<string>(), used);
  return used;
}

function copyNames(names: Ref<Set<string>>): Set<string> {
  let out = new Set<string>();
  for (const n of names) out.add(n);
  return out;
}

function collectPattern(
  p: Ref<Pattern | undefined>,
  scope: Mut<Set<string>>,
  used: Mut<Set<string>>,
): void {
  if (p === undefined) return;
  if (p.kind === "ident") {
    scope.add(p.name);
    return;
  }
  if (p.kind === "default") {
    collectFree({ of: "expr", node: p.value }, true, scope, used);
    collectPattern(p.target, scope, used);
    return;
  }
  if (p.kind === "object") {
    for (const x of p.props) {
      if (typeof x.key !== "string")
        collectFree({ of: "expr", node: x.key }, true, scope, used);
      collectPattern(x.value, scope, used);
    }
    collectPattern(p.rest, scope, used);
    return;
  }
  if (p.kind === "array") {
    for (const x of p.elements) collectPattern(x, scope, used);
    collectPattern(p.rest, scope, used);
    return;
  }
  if (p.kind === "expr") {
    collectFree({ of: "expr", node: p.expr }, true, scope, used);
    return;
  }
  if (p.kind === "literal") {
    collectFree({ of: "expr", node: p.value }, true, scope, used);
    return;
  }
  if (p.kind === "range") {
    collectFree({ of: "expr", node: p.low }, true, scope, used);
    collectFree({ of: "expr", node: p.high }, true, scope, used);
    return;
  }
  if (p.kind === "template") {
    for (const h of p.holes) collectPattern(h, scope, used);
    return;
  }
  if (p.kind === "regex") {
    collectFree({ of: "expr", node: p.value }, true, scope, used);
    for (const h of p.holes) collectPattern(h, scope, used);
    return;
  }
  if (p.kind === "typed") {
    collectFree({ of: "typeNode", node: p.type }, true, scope, used);
    collectPattern(p.target, scope, used);
    return;
  }
  if (p.kind === "at") {
    collectPattern(p.target, scope, used);
    collectPattern(p.pattern, scope, used);
    return;
  }
  if (p.kind === "variant") {
    const root = p.name.split(".")[0]!;
    if (!scope.has(root)) used.add(root);
    if (p.args !== undefined)
      for (const a of p.args) collectPattern(a, scope, used);
    return;
  }
  if (p.kind === "or") {
    for (const alt of p.patterns) collectPattern(alt, scope, used);
  }
}

function collectBlock(
  stmts: Ref<Stmt[]>,
  outer: Ref<Set<string>>,
  used: Mut<Set<string>>,
): void {
  let scope = copyNames(outer);
  for (const st of stmts) {
    if (
      st.kind === "function" ||
      st.kind === "typeAlias" ||
      st.kind === "interface" ||
      st.kind === "enum"
    )
      scope.add(st.name);
    else if (st.kind === "class" && st.name !== undefined) scope.add(st.name);
  }
  for (const st of stmts) {
    if (st.kind === "let") {
      for (const x of st.declarations) {
        if (x.type !== undefined)
          collectFree({ of: "typeNode", node: x.type }, true, scope, used);
        if (x.init !== undefined)
          collectFree({ of: "expr", node: x.init }, true, scope, used);
        collectPattern(x.target, scope, used);
      }
      continue;
    }
    collectFree({ of: "stmt", node: st }, true, scope, used);
  }
}

// Walks `n` with the lexical `scope` of names bound around it, recording free uses in `used`.
function collectFree(
  n: AnyNode,
  inner: boolean,
  scope: Ref<Set<string>>,
  used: Mut<Set<string>>,
): void {
  if (n.of === "stmts") {
    collectBlock(n.node, scope, used);
    return;
  }
  if (n.of === "expr") {
    const e = n.node;
    if (e.kind === "ident") {
      const root = e.name.split(".")[0]!;
      if (!scope.has(root)) used.add(root);
      return;
    }
    if (e.kind === "function" || e.kind === "arrow" || e.kind === "class") {
      let sub = copyNames(scope);
      if (inner && (e.kind === "function" || e.kind === "class")) {
        const name = e.name;
        if (name !== undefined) sub.add(name);
      }
      if (e.kind === "function" || e.kind === "arrow") {
        bindParams(e.params, sub);
        bindTypeParams(e.typeParams, sub);
      } else bindTypeParams(e.typeParams, sub);
      forEachChild(n, (c) => collectFree(c, true, sub, used));
      return;
    }
  } else if (n.of === "typeNode") {
    const t = n.node;
    if (t.kind === "ref") {
      const root = t.name.split(".")[0]!;
      if (!scope.has(root)) used.add(root);
    }
    if (t.kind === "function") {
      let sub = copyNames(scope);
      bindParams(t.params, sub);
      bindTypeParams(t.typeParams, sub);
      forEachChild(n, (c) => collectFree(c, true, sub, used));
      return;
    }
  } else if (n.of === "pattern") {
    const p = n.node;
    if (p.kind === "ident" || p.kind === "variant") {
      const root = p.name.split(".")[0]!;
      if (!scope.has(root)) used.add(root);
    }
  } else if (n.of === "stmt") {
    const d = n.node;
    if (d.kind === "block") {
      collectBlock(d.body, scope, used);
      return;
    }
    if (d.kind === "for") {
      let sub = copyNames(scope);
      if (d.init !== undefined) {
        if (d.init.kind === "let") {
          for (const x of d.init.declarations) {
            if (x.type !== undefined)
              collectFree({ of: "typeNode", node: x.type }, true, sub, used);
            if (x.init !== undefined)
              collectFree({ of: "expr", node: x.init }, true, sub, used);
            collectPattern(x.target, sub, used);
          }
        } else collectFree({ of: "stmt", node: d.init }, true, sub, used);
      }
      if (d.test !== undefined)
        collectFree({ of: "expr", node: d.test }, true, sub, used);
      if (d.update !== undefined)
        collectFree({ of: "expr", node: d.update }, true, sub, used);
      collectBlock(d.body, sub, used);
      return;
    }
    if (d.kind === "forOf" || d.kind === "forIn") {
      collectFree({ of: "expr", node: d.right }, true, scope, used);
      let sub = copyNames(scope);
      if (d.left.kind === "let") {
        for (const x of d.left.declarations) {
          if (x.type !== undefined)
            collectFree({ of: "typeNode", node: x.type }, true, sub, used);
          collectPattern(x.target, sub, used);
        }
      } else {
        forEachChild(n, (c) => {
          if (c.of === "pattern") collectFree(c, true, scope, used);
        });
      }
      collectBlock(d.body, sub, used);
      return;
    }
    if (d.kind === "try") {
      collectBlock(d.block, scope, used);
      if (d.handler !== undefined) {
        let sub = copyNames(scope);
        if (d.paramType !== undefined)
          collectFree({ of: "typeNode", node: d.paramType }, true, scope, used);
        collectPattern(d.param, sub, used);
        collectBlock(d.handler, sub, used);
      }
      if (d.finalizer !== undefined) collectBlock(d.finalizer, scope, used);
      return;
    }
    if (d.kind === "switch") {
      collectFree({ of: "expr", node: d.discriminant }, true, scope, used);
      for (const c of d.cases) {
        if (c.test !== undefined)
          collectFree({ of: "expr", node: c.test }, true, scope, used);
        collectBlock(c.body, scope, used);
      }
      return;
    }
    if (
      d.kind === "function" ||
      d.kind === "class" ||
      d.kind === "typeAlias" ||
      d.kind === "interface" ||
      d.kind === "enum"
    ) {
      let sub = copyNames(scope);
      if (d.kind === "function") {
        if (inner) sub.add(d.name);
        bindParams(d.params, sub);
        bindTypeParams(d.typeParams, sub);
      } else if (d.kind === "class") {
        if (inner && d.name !== undefined) sub.add(d.name);
        bindTypeParams(d.typeParams, sub);
      } else {
        if (inner) sub.add(d.name);
        bindTypeParams(d.typeParams, sub);
      }
      forEachChild(n, (c) => collectFree(c, true, sub, used));
      return;
    }
  } else if (n.of === "func") {
    const f = n.node;
    let sub = copyNames(scope);
    if (inner) sub.add(f.name);
    bindParams(f.params, sub);
    bindTypeParams(f.typeParams, sub);
    forEachChild(n, (c) => collectFree(c, true, sub, used));
    return;
  } else if (n.of === "typeAlias") {
    let sub = copyNames(scope);
    if (inner) sub.add(n.node.name);
    bindTypeParams(n.node.typeParams, sub);
    forEachChild(n, (c) => collectFree(c, true, sub, used));
    return;
  } else if (n.of === "interface") {
    let sub = copyNames(scope);
    if (inner) sub.add(n.node.name);
    bindTypeParams(n.node.typeParams, sub);
    forEachChild(n, (c) => collectFree(c, true, sub, used));
    return;
  } else if (n.of === "classNode") {
    let sub = copyNames(scope);
    bindTypeParams(n.node.typeParams, sub);
    forEachChild(n, (c) => collectFree(c, true, sub, used));
    return;
  } else if (n.of === "classMember") {
    const m = n.node;
    const params = memberParams(m);
    if (params !== undefined || m.kind === "method") {
      let sub = copyNames(scope);
      if (params !== undefined) bindParams(params, sub);
      if (m.kind === "method") bindTypeParams(m.typeParams, sub);
      forEachChild(n, (c) => collectFree(c, true, sub, used));
      return;
    }
  } else if (n.of === "typeMember") {
    const m = n.node;
    const params = typeMemberParams(m);
    if (
      params !== undefined ||
      m.kind === "method" ||
      m.kind === "call" ||
      m.kind === "construct"
    ) {
      let sub = copyNames(scope);
      if (params !== undefined) bindParams(params, sub);
      if (m.kind === "method" || m.kind === "call" || m.kind === "construct")
        bindTypeParams(m.typeParams, sub);
      forEachChild(n, (c) => collectFree(c, true, sub, used));
      return;
    }
  } else if (n.of === "matchArm") {
    let sub = copyNames(scope);
    collectPattern(n.node.pattern, sub, used);
    if (n.node.guard !== undefined)
      collectFree({ of: "expr", node: n.node.guard! }, true, sub, used);
    if (n.node.body.kind === "block") collectBlock(n.node.body.body, sub, used);
    else collectFree({ of: "expr", node: n.node.body }, true, sub, used);
    return;
  } else if (n.of === "objectProp") {
    const p = n.node;
    if (p.kind === "shorthand") {
      const root = p.name.split(".")[0]!;
      if (!scope.has(root)) used.add(root);
    } else if (p.kind === "method" || p.kind === "get" || p.kind === "set") {
      let sub = copyNames(scope);
      bindParams(p.params, sub);
      if (p.kind === "method") bindTypeParams(p.typeParams, sub);
      forEachChild(n, (c) => collectFree(c, true, sub, used));
      return;
    }
  }
  forEachChild(n, (c) => collectFree(c, true, scope, used));
}

// A type member's parameters, for the kinds that have them.
function typeMemberParams(m: Ref<TypeMember>): Ref<Param[]> | undefined {
  if (m.kind === "method") return m.params;
  if (m.kind === "call" || m.kind === "construct") return m.params;
  if (m.kind === "index") return m.params;
  if (m.kind === "get" || m.kind === "set") return m.params;
  return undefined;
}

function bindParams(params: Ref<Param[]>, bound: Mut<Set<string>>) {
  for (const p of params) bindPattern(p.pattern, bound);
}

function bindTypeParams(params: Ref<TypeParam[]>, bound: Mut<Set<string>>) {
  for (const p of params) bound.add(p.name);
}

// The names a binding pattern binds.
function bindPattern(
  p: Ref<Pattern | undefined>,
  bound: Mut<Set<string>>,
): void {
  if (p === undefined) return;
  if (p.kind === "ident") bound.add(p.name);
  if (p.kind === "default") bindPattern(p.target, bound);
  if (p.kind === "object") {
    for (const x of p.props) bindPattern(x.value, bound);
    bindPattern(p.rest, bound);
  }
  if (p.kind === "array") {
    for (const x of p.elements) bindPattern(x, bound);
    bindPattern(p.rest, bound);
  }
}

// What uses a declaration, for the error when what it uses is an expansion's: a macro, by its
// name, or a decorator's argument.
type By = { macro: string | undefined; start: usize; end: usize };
type Visit = { at: usize; via: string | undefined };

// The std library, the macros, and every declaration they use, found by name, then the
// arguments' constants.
/** @throws {CompileError} */
export function macroProgram(
  program: Stmt[],
  macros: Ref<Map<string, Func>>,
  sites: Ref<Set<usize>>,
  constants: Stmt[],
): Stmt[] {
  let byName = new Map<string, usize>();
  for (let i: usize = 0; i < program.length; i++)
    if (program[i]!.start < STD_BASE)
      for (const n of namesOf(program[i]!)) byName.set(n, i);
  let kept = new Set<usize>();
  for (const m of macros.values()) {
    const at = byName.get(m.name);
    if (at !== undefined)
      keep(program, byName, sites, kept, at, {
        macro: m.name,
        start: m.start,
        end: m.end,
      });
  }
  for (const c of constants) {
    for (const name of freeNames(c)) {
      const used = byName.get(name);
      if (used !== undefined)
        keep(program, byName, sites, kept, used, {
          macro: undefined,
          start: c.start,
          end: c.end,
        });
    }
  }
  let std: Stmt[] = [];
  let own: Stmt[] = [];
  let rest = program;
  rest.reverse();
  let i: usize = 0;
  while (rest.length > 0) {
    const s = rest.pop()!;
    if (s.start >= STD_BASE) std.push(s);
    else if (kept.has(i)) own.push(s);
    i++;
  }
  let out = std;
  own.reverse();
  while (own.length > 0) out.push(own.pop()!);
  let args = constants;
  args.reverse();
  while (args.length > 0) out.push(args.pop()!);
  return out;
}

// Keeps the statement at `root` and every one it uses, each before what it uses, refusing one
// that a macro makes or changes. `via` names the declaration a use came through.
/** @throws {CompileError} */
function keep(
  program: Ref<Stmt[]>,
  byName: Ref<Map<string, usize>>,
  sites: Ref<Set<usize>>,
  kept: Mut<Set<usize>>,
  root: usize,
  by: Ref<By>,
) {
  let stack: Visit[] = [{ at: root, via: undefined }];
  while (stack.length > 0) {
    const top = stack.pop()!;
    const at = top.at;
    const via = top.via;
    if (kept.has(at)) continue;
    const s: Ref<Stmt> = program[at]!;
    if (sites.has(declOf(s).id)) {
      const first = firstName(s);
      const name = written(first !== undefined ? first : "");
      if (by.macro !== undefined)
        throw via !== undefined
          ? catalogued(
              "E1103",
              "macros.dependsOnExpansionVia",
              [written(by.macro!), name, written(via!)],
              by.start,
              by.end,
            )
          : catalogued(
              "E1103",
              "macros.dependsOnExpansion",
              [written(by.macro!), name],
              by.start,
              by.end,
            );
      throw via !== undefined
        ? catalogued(
            "E1103",
            "macros.argumentDependsOnExpansionVia",
            [name, written(via!)],
            by.start,
            by.end,
          )
        : catalogued(
            "E1103",
            "macros.argumentDependsOnExpansion",
            [name],
            by.start,
            by.end,
          );
    }
    kept.add(at);
    const self = firstName(s);
    const next = by.macro !== undefined && self === by.macro ? via : self;
    let uses: Visit[] = [];
    for (const name of freeNames(s)) {
      const used = byName.get(name);
      if (used !== undefined && used !== at) uses.push({ at: used, via: next });
    }
    while (uses.length > 0) stack.push(uses.pop()!);
  }
}

// The top-level declarations a program's quotes make.
function quoteDeclarations(tables: Mut<Tables>, s: Ref<Stmt>): string[] {
  let quotes: Expr[] = [];
  walk({ of: "stmt", node: s }, (n) => {
    if (n.of !== "expr") return;
    const e = n.node;
    if (e.kind !== "tagged") return;
    const tag: Ref<Expr> = e.tag;
    if (
      tag.kind === "ident" &&
      (tag.name === "quote" || tag.name === "quoteType")
    )
      quotes.push(cloneExpr(e));
  });
  let found: string[] = [];
  for (const q of quotes) {
    if (q.kind !== "tagged") continue;
    const tag: Ref<Expr> = q.tag;
    const asType = tag.kind === "ident" && tag.name === "quoteType";
    try {
      for (const name of declaredBy(quoted(tables, q, asType)))
        found.push(name);
    } catch {
      // A quote that doesn't parse is reported when the macro is checked.
    }
  }
  return found;
}

// What running a macro gives: the declarations that replace the one it was applied to, and the
// pinned names, enum members, and module name tables returned from its hygiene.
type Ran = {
  out: Stmt[];
  pins: Set<string>;
  members: Set<string>;
  files: Map<usize, Set<string>>;
};

// Runs the decorator that applies next to a declaration and gives what replaces it. The macro
// takes the declaration without any decorators; those still to apply go back on what it gives,
// on the declaration of the same name, or the same kind, and on its members and parameters of
// the same name, or at the same place.
/** @throws {CompileError | Error} */
function run(
  decl: Ref<Stmt>,
  module: usize,
  exported: boolean,
  pending: Ref<Pending>,
  ready: Ref<Prepared>,
  macros: Ref<Map<string, Func>>,
  host: Mut<MacroHost>,
  code: Ref<Stmt[]>,
  compilation: Mut<Compilation>,
  loaded: Ref<Loaded>,
  pins: Set<string>,
  members: Set<string>,
  files: Map<usize, Set<string>>,
  declaredCache: Mut<Map<string, string[]>>,
  library: boolean,
): Ran {
  const nearest: Ref<Expr> = ready.linked;
  const macro = macroOf(nearest, macros);
  const before = leading(pending.where);
  const id = macroInstance(host, macro);
  // A parameter of an object or interface type makes a function generic, with no instance until
  // it is called.
  if (id === undefined)
    throw catalogued(
      "E1103",
      "macros.genericParams",
      [],
      macro.start,
      macro.end,
    );
  const param: Ref<Param> = macro.params[0]!;
  if (param.type?.kind === "array")
    throw catalogued(
      "E1103",
      "macros.parameterType",
      [],
      param.start,
      param.end,
    );
  const returns = host.tables.arenas.instanceOf(id).returns;
  if (
    typeof returns === "string" ||
    host.tables.typing.kindOf(returns) === "literal"
  )
    throw catalogued(
      "E1103",
      "macros.givesType",
      [host.tables.typing.show(returns)],
      macro.start,
      macro.end,
    );
  const input = localType(host, id, param);
  const [bare, strip] = stripped(compilation.ids, decl, pending);
  const value = inputValue(host.tables, bare, input, param);
  const trusted = ofStd(loaded, homeOf(loaded, macro, module));
  let kin = new Set<string>();
  if (!trusted) outsideIn(value, loaded, kin);
  const suffix = `@m${compilation.counts.expansions++}`;
  // The declarations this macro's quotes make are known from the start, so a quote naming one
  // made by a quote it builds later means it.
  let cachedDeclared = declaredCache.get(macro.name);
  if (cachedDeclared === undefined) {
    let found: string[] = [];
    for (const i of reached(code, macro.name))
      for (const n of quoteDeclarations(host.tables, code[i]!)) found.push(n);
    declaredCache.set(macro.name, found);
    cachedDeclared = declaredCache.get(macro.name);
  }
  const declared: Ref<string[]> = cachedDeclared!;
  let hygiene: Hygiene = {
    declared: new Map(),
    namesIn: files,
    pins,
    members,
    suffix,
    made: new Set(),
    declarations: host.usesDeclarationOf
      ? declarationsIn(loaded, module)
      : new Map<string, Stmt>(),
  };
  for (const n of declared) {
    const fresh = freshName(hygiene, n);
    hygiene.declared.set(n, fresh);
  }
  // An argument taken as a value is its constant's; one taken as syntax is the argument as written.
  let types: Type[] = [];
  for (let i: usize = 0; i < ready.args.length; i++)
    types.push(localType(host, id, macro.params[i + before]!));
  // The arguments are computed in the macro's hygiene, so a quote in an argument or a default
  // means its file's names.
  host.tables.hygienes.push(hygiene);
  let back: Hygiene | undefined = undefined;
  let result: Value = null;
  const entry = traceOn()
    ? traceEnter(
        "macro",
        [`@${macro.name}`, macro.name],
        traceAt(host.tables.files, nearest.start),
        [firstName(decl) ?? decl.kind],
      )
    : -1;
  try {
    let args: Value[] = [value];
    if (before >= 2) args.push(BigInt(pending.index));
    if (before === 3) args.push(BigInt(pending.param));
    for (let i: usize = 0; i < ready.args.length; i++)
      args.push(
        argumentValue(host, ready.args[i]!, pending.decorator, i, types[i]!),
      );
    let comptime = new ComptimeHost(host.tables);
    result = comptimeCall(comptime, id, args, {
      start: nearest.start,
      end: nearest.end,
    });
    traceExit(entry, "");
  } catch (e) {
    traceExit(entry, undefined);
    throw e;
  } finally {
    const h = host.tables.hygienes.pop();
    // An error the expansion throws names them as written too.
    if (h !== undefined) {
      for (const n of h.made) compilation.names.local.add(n);
      back = h;
    }
  }
  if (back === undefined)
    throw new Error("internal error: a macro's hygiene went missing");
  const restored: Hygiene = back;
  const kept = restored.pins;
  givenChecked(result);
  let items = givenValues(result);
  // A name past the linker's suffix is one only a pin may write, as `ident` can't.
  for (const v of items) {
    const forged = forgedIn(v, kept);
    if (forged !== undefined)
      throw catalogued(
        "E1103",
        "macros.forgedName",
        [written(macro.name), forged!],
        nearest.start,
        nearest.end,
      );
  }
  if (!trusted) {
    const at: Span = { start: nearest.start, end: nearest.end };
    for (const v of items) refuseForged(v, macro.name, at);
    let outside = new Set<string>();
    for (const v of items) outsideIn(v, loaded, outside);
    if (![...outside].every((x) => kin.has(x)))
      items = items.map((v) => rehomed(v, loaded, kin, at));
  }
  for (const v of items) {
    if (!declares(v)) {
      const kind = givenKind(v);
      throw kind !== undefined
        ? catalogued(
            "E1103",
            "macros.givesKind",
            [written(macro.name), kind!],
            nearest.start,
            nearest.end,
          )
        : catalogued(
            "E1103",
            "macros.givesNothing",
            [written(macro.name)],
            nearest.start,
            nearest.end,
          );
    }
  }
  let made: Stmt[] = [];
  for (const v of items) {
    const s = unquoteStmt(compilation.ids, v);
    markGenerated(
      compilation.generated,
      { of: "stmt", node: s },
      {
        site: {
          macro: `@${written(macro.name)}`,
          start: pending.decorator.start,
          end: pending.decorator.end,
        },
        own: { start: decl.start, end: decl.end },
      },
    );
    made.push(s);
  }
  // A macro on a member gives the class back, and one on a parameter its function.
  if (
    pending.where !== "own" &&
    !made.some((d) => declOf(d).kind === decl.kind)
  ) {
    throw catalogued(
      "E1103",
      pending.where === "member"
        ? "macros.memberGaveNone"
        : pending.where === "memberParam"
          ? "macros.methodParamGaveNone"
          : "macros.parameterGaveNone",
      [written(macro.name)],
      nearest.start,
      nearest.end,
    );
  }
  if (entry >= 0) {
    let gave: string[] = [];
    for (const d of made) for (const n of namesOf(d)) gave.push(n);
    traceResult(entry, gave.join(", "));
  }
  let rewrites = new Rewrites();
  restore(strip, decl, pending, made, rewrites);
  rebuiltStmts(made, rewrites);
  const name = firstName(decl);
  let out: Stmt[] = [];
  while (made.length > 0) {
    const d = made.shift()!;
    // On an exported declaration, what the macro gives under names the program can see is
    // exported too; its private declarations aren't. A library's exports are C functions, so
    // there only the declaration's own name stays exported.
    const visible =
      namesOf(d).every((n) => !compilation.names.local.has(n)) &&
      EXPORTABLE.has(d.kind) &&
      (!library || firstName(d) === name);
    if (exported && !isExport(d) && visible) {
      const start = d.start;
      const end = d.end;
      out.push({
        id: nextId(compilation.ids),
        kind: "export",
        body: d,
        start,
        end,
      });
    } else out.push(d);
  }
  return {
    out,
    pins: kept,
    members: restored.members,
    files: restored.namesIn,
  };
}

// The instance the checked macro code compiles a macro to, found by where it is written.
export function macroInstance(
  host: Ref<MacroHost>,
  macro: Ref<Func>,
): InstanceId | undefined {
  return host.byNameAndStart.get(`${macro.name}@${macro.start}`);
}

// The type of a parameter of a checked instance.
/** @throws {Error} */
function localType(
  host: Ref<MacroHost>,
  id: InstanceId,
  param: Ref<Param>,
): Type {
  const local = host.tables.arenas.instanceOf(id).locals.get(param);
  if (local === undefined)
    throw new Error("internal error: a macro's parameter has no local");
  return host.tables.arenas.localOf(local).type;
}

// The declaration a macro is applied to, as the value its parameter takes.
/** @throws {CompileError} */
function inputValue(
  tables: Mut<Tables>,
  bare: Stmt,
  input: Type,
  param: Ref<Param>,
): Value {
  const types: Categories = { AstExpr: input, AstStmt: input, AstType: input };
  let quote: Quote = {
    tree: { of: "stmt", node: bare },
    category: "AstStmt",
    holes: [],
    asExpressions: new Set(),
    names: new Set(),
    listed: new Set(),
    lists: new Set(),
  };
  let values = new AstValues([], [], [], [], { start: 0, end: 0 });
  let scope = new Map<string, string>();
  let free: Free = new Map();
  try {
    return built<Value, AstValues>(
      tables,
      quote,
      types,
      undefined,
      values,
      scope,
      free,
    );
  } catch (e) {
    if (e instanceof CompileError && e.code !== "E1103") throw e;
    throw catalogued(
      "E1103",
      "macros.parameterType",
      [],
      param.start,
      param.end,
    );
  }
}

// The value a macro takes for one of a decorator's arguments: nothing, its constant's value, or
// the argument as written, whose syntax is `t`.
/** @throws {CompileError | Error} */
function argumentValue(
  host: Mut<MacroHost>,
  a: Ref<Argument>,
  decorator: Ref<Expr>,
  i: usize,
  t: Type,
): Value {
  if (a.none === true) return null;
  if (!a.syntax) {
    const name = a.name;
    const constant = constantInstance(
      host,
      `const ${name !== undefined ? name : ""}`,
    );
    let comptime = new ComptimeHost(host.tables);
    return comptimeBody(comptime, constant);
  }
  const fallback: Ref<Expr | undefined> = a.expr;
  let node: Expr;
  if (decorator.kind === "call" && i < decorator.args.length)
    node = cloneExpr(decorator.args[i]!);
  else if (fallback !== undefined) node = cloneExpr(fallback);
  else throw new Error("internal error: an argument taken as syntax has none");
  const types: Categories = { AstExpr: t, AstStmt: t, AstType: t };
  let quote: Quote = {
    tree: { of: "expr", node },
    category: "AstExpr",
    holes: [],
    asExpressions: new Set(),
    names: new Set(),
    listed: new Set(),
    lists: new Set(),
  };
  let values = new AstValues([], [], [], [], { start: 0, end: 0 });
  let scope = new Map<string, string>();
  let free: Free = new Map();
  return built<Value, AstValues>(
    host.tables,
    quote,
    types,
    undefined,
    values,
    scope,
    free,
  );
}

// The instance of a constant the macro code checked, by its body's name.
/** @throws {Error} */
function constantInstance(host: Ref<MacroHost>, name: string): InstanceId {
  const found = host.byName.get(name);
  if (found !== undefined) return found;
  throw new Error(`internal error: no instance computes '${name}'`);
}

// A declaration without its decorators, and the decorators still to apply, to go back on what a
// macro gives in its place: its own, and each member's or parameter's.
type Strip = {
  own: Expr[];
  members: Expr[][];
  memberParams: Expr[][][];
  params: Expr[][];
};

function stripped(
  ids: Mut<Ids>,
  decl: Ref<Stmt>,
  pending: Ref<Pending>,
): [Stmt, Strip] {
  const all = ownDecorators(decl);
  const own: Expr[] =
    all === undefined
      ? []
      : pending.where === "own"
        ? all.slice(0, -1)
        : [...all];
  let members: Expr[][] = [];
  let ofMembers: Expr[][][] = [];
  let params: Expr[][] = [];
  if (decl.kind === "class") {
    for (let i: usize = 0; i < decl.members.length; i++) {
      members.push(later(decl.members[i]!.decorators, i, "member", pending));
      let lists: Expr[][] = [];
      const mine = memberParams(decl.members[i]!);
      if (mine !== undefined) {
        for (let k: usize = 0; k < mine.length; k++) {
          const decorators: Ref<Expr[]> = mine[k]!.decorators;
          lists.push(
            pending.where === "memberParam" &&
              pending.index === i &&
              pending.param === k
              ? decorators.slice(0, -1)
              : [...decorators],
          );
        }
      }
      ofMembers.push(lists);
    }
  }
  const declParams = paramsOf(decl);
  if (declParams !== undefined)
    for (let i: usize = 0; i < declParams.length; i++)
      params.push(later(declParams[i]!.decorators, i, "param", pending));
  let bare: Stmt;
  const none: Expr[] = [];
  if (decl.kind === "class")
    bare = {
      ...decl,
      id: nextId(ids),
      decorators: none,
      members: decl.members.map((m) => bareMember(m)),
    };
  else if (decl.kind === "function")
    bare = {
      ...decl,
      id: nextId(ids),
      decorators: undefined,
      params: decl.params.map((p) => bareParam(p)),
    };
  else if (decl.kind === "enum")
    bare = { ...decl, id: nextId(ids), decorators: undefined };
  else if (decl.kind === "typeAlias")
    bare = { ...decl, id: nextId(ids), decorators: undefined };
  else if (decl.kind === "interface")
    bare = { ...decl, id: nextId(ids), decorators: undefined };
  else if (decl.kind === "declare" && decl.body.kind === "function") {
    const fn: Stmt = {
      ...decl.body,
      id: nextId(ids),
      decorators: undefined,
      params: decl.body.params.map((p) => bareParam(p)),
    };
    bare = { ...decl, id: nextId(ids), body: fn };
  } else bare = cloneStmt(decl);
  return [bare, { own, members, memberParams: ofMembers, params }];
}

// A declaration as it is with the decorator `pending` names taken off, and the others back on it.
/** @throws {CompileError} */
function undecorated(
  ids: Mut<Ids>,
  decl: Ref<Stmt>,
  pending: Ref<Pending>,
): Stmt {
  const [bare, strip] = stripped(ids, decl, pending);
  let out = [bare];
  let rewrites = new Rewrites();
  restore(strip, decl, pending, out, rewrites);
  rebuiltStmts(out, rewrites);
  return out.pop()!;
}

// A class member without its decorators or its parameters'.
function bareMember(m: Ref<ClassMember>): ClassMember {
  const params = memberParams(m);
  const kept =
    params === undefined
      ? cloneClassMember(m)
      : withParams(
          m,
          params.map((p) => bareParam(p)),
        );
  return withDecorators(kept, []);
}

// A class member holding `params` in place of its own, for the kinds that have them.
function withParams(m: Ref<ClassMember>, params: Param[]): ClassMember {
  if (m.kind === "method") return { ...m, params };
  if (m.kind === "constructor") return { ...m, params };
  if (m.kind === "get" || m.kind === "set") return { ...m, params };
  if (m.kind === "index") return { ...m, params };
  return cloneClassMember(m);
}

// A parameter without its decorators.
function bareParam(p: Ref<Param>): Param {
  const none: Expr[] = [];
  return { ...p, decorators: none };
}

// A class member holding `decorators` in place of its own.
function withDecorators(m: Ref<ClassMember>, decorators: Expr[]): ClassMember {
  if (m.kind === "field") return { ...m, decorators };
  if (m.kind === "method") return { ...m, decorators };
  if (m.kind === "constructor") return { ...m, decorators };
  if (m.kind === "get" || m.kind === "set") return { ...m, decorators };
  if (m.kind === "index") return { ...m, decorators };
  if (m.kind === "staticBlock") return { ...m, decorators };
  return cloneClassMember(m);
}

// A member's or parameter's decorators still to apply after this one.
function later(
  decorators: Ref<Expr[]>,
  i: usize,
  where: Where,
  pending: Ref<Pending>,
): Expr[] {
  return pending.where === where && pending.index === i
    ? decorators.slice(0, -1)
    : [...decorators];
}

// Puts the decorators still to apply back on what a macro gave, each declaration given them
// replaced through `rewrites` by one holding them.
/** @throws {CompileError} */
function restore(
  strip: Ref<Strip>,
  decl: Ref<Stmt>,
  pending: Ref<Pending>,
  given: Ref<Stmt[]>,
  rewrites: Mut<Rewrites>,
) {
  const name = firstName(decl);
  let named = -1;
  let kind = -1;
  for (let i: usize = 0; i < given.length; i++) {
    const d = declOf(given[i]!);
    if (d.kind !== decl.kind) continue;
    if (named < 0 && firstName(d) === name) named = i as i64;
    if (kind < 0) kind = i as i64;
  }
  const at =
    named >= 0
      ? named
      : kind >= 0
        ? kind
        : pending.where === "own" && given.length > 0
          ? 0
          : -1;
  // Decorators of members or parameters need their container back to go on.
  if (named < 0) {
    let lists: Expr[][] = [...strip.members, ...strip.params];
    for (const m of strip.memberParams)
      for (const list of m) lists.push([...list]);
    for (const list of lists) {
      if (list.length > 0)
        throw catalogued(
          "E1104",
          decl.kind === "class"
            ? "macros.gaveNoClass"
            : "macros.gaveNoFunction",
          [name !== undefined ? name : "undefined"],
          list[0]!.start,
          list[0]!.end,
        );
    }
  }
  if (at < 0) return;
  const same = declOf(given[at as usize]!);
  if (strip.own.length > 0) {
    const decorators = [...strip.own, ...allOf(ownDecorators(same))];
    if (same.kind === "class")
      rewrites.replaceStmt(same, { ...same, decorators });
    else if (same.kind === "function")
      rewrites.replaceStmt(same, { ...same, decorators });
    else if (same.kind === "enum")
      rewrites.replaceStmt(same, { ...same, decorators });
    else if (same.kind === "typeAlias")
      rewrites.replaceStmt(same, { ...same, decorators });
    else if (same.kind === "interface")
      rewrites.replaceStmt(same, { ...same, decorators });
    else if (same.kind === "declare" && same.body.kind === "function")
      rewrites.replaceStmt(same.body, { ...same.body, decorators });
  }
  // Each goes back to the member of the same kind and name, or the same kind when it has none,
  // or else the same place, a member taking one member's decorators.
  if (same.kind === "class" && decl.kind === "class")
    restoreMembers(
      same.members,
      decl.members,
      strip.members,
      strip.memberParams,
      rewrites,
    );
  const sameParams = paramsOf(same);
  const declParams = paramsOf(decl);
  if (
    sameParams !== undefined &&
    declParams !== undefined &&
    same.kind === decl.kind
  )
    restoreParams(sameParams, declParams, strip.params, rewrites);
}

// All of a list of decorators, none when there is no list.
function allOf(list: Ref<Expr[]> | undefined): Expr[] {
  return list === undefined ? [] : [...list];
}

// The key a member's decorators go back by: its kind, whether it is static, and its name.
function memberKey(m: Ref<ClassMember>): string {
  return `${m.kind} ${m.modifiers.includes("static") ? "static " : ""}${memberName(m)}`;
}

// A member's own decorators and its parameters' go back in one replacement of the member.
/** @throws {CompileError} */
function restoreMembers(
  list: Ref<ClassMember[]>,
  before: Ref<ClassMember[]>,
  saved: Ref<Expr[][]>,
  savedParams: Ref<Expr[][][]>,
  rewrites: Mut<Rewrites>,
) {
  let taken = new Set<usize>();
  for (let i: usize = 0; i < saved.length; i++) {
    const decorators: Ref<Expr[]> = saved[i]!;
    const paramLists: Ref<Expr[][]> = savedParams[i]!;
    let first: Expr | undefined =
      decorators.length > 0 ? cloneExpr(decorators[0]!) : undefined;
    for (const l of paramLists)
      if (first === undefined && l.length > 0) first = cloneExpr(l[0]!);
    if (first === undefined) continue;
    const want = memberKey(before[i]!);
    let at = -1;
    for (let k: usize = 0; k < list.length && at < 0; k++)
      if (!taken.has(k) && memberKey(list[k]!) === want) at = k as i64;
    if (
      at < 0 &&
      i < list.length &&
      !taken.has(i) &&
      list[i]!.kind === before[i]!.kind
    )
      at = i as i64;
    if (at < 0)
      throw catalogued("E1104", "macros.tookAway", [], first.start, first.end);
    taken.add(at as usize);
    const target: Ref<ClassMember> = list[at as usize]!;
    const member = withDecorators(target, [
      ...decorators,
      ...target.decorators,
    ]);
    const targetParams = memberParams(target);
    const beforeParams = memberParams(before[i]!);
    if (targetParams === undefined || beforeParams === undefined) {
      rewrites.replaceClassMember({ id: target.id }, member);
      continue;
    }
    const places = paramTargets(targetParams, beforeParams, paramLists);
    let params: Param[] = [];
    for (let k: usize = 0; k < targetParams.length; k++) {
      const p: Ref<Param> = targetParams[k]!;
      let back: Expr[] = [];
      for (let s: usize = 0; s < places.length; s++)
        if (places[s]! === (k as i64))
          for (const x of paramLists[s]!) back.push(cloneExpr(x));
      for (const x of p.decorators) back.push(cloneExpr(x));
      params.push({ ...p, decorators: back });
    }
    rewrites.replaceClassMember({ id: target.id }, withParams(member, params));
  }
}

// A parameter's decorators go back to the parameter of the same name, or else the same place.
// One that isn't a name is keyed by its place in the declaration as written, which no parameter
// a macro made is in.
/** @throws {CompileError} */
function restoreParams(
  list: Ref<Param[]>,
  before: Ref<Param[]>,
  saved: Ref<Expr[][]>,
  rewrites: Mut<Rewrites>,
) {
  const places = paramTargets(list, before, saved);
  for (let i: usize = 0; i < places.length; i++) {
    const at = places[i]!;
    if (at < 0) continue;
    const target: Ref<Param> = list[at as usize]!;
    rewrites.replaceParam(target, {
      ...target,
      decorators: [...saved[i]!, ...target.decorators],
    });
  }
}

// Where each list of saved decorators goes back among `list`, by its place in `before`: -1 for
// an empty one.
/** @throws {CompileError} */
function paramTargets(
  list: Ref<Param[]>,
  before: Ref<Param[]>,
  saved: Ref<Expr[][]>,
): i64[] {
  let taken = new Set<usize>();
  let out: i64[] = [];
  for (let i: usize = 0; i < saved.length; i++) {
    const decorators: Ref<Expr[]> = saved[i]!;
    if (decorators.length === 0) {
      out.push(-1);
      continue;
    }
    const pattern: Ref<Pattern> = before[i]!.pattern;
    const want = pattern.kind === "ident" ? pattern.name : `#${i}`;
    let at = -1;
    for (let k: usize = 0; k < list.length && at < 0; k++) {
      const p: Ref<Pattern> = list[k]!.pattern;
      if (!taken.has(k) && (p.kind === "ident" ? p.name : "#-1") === want)
        at = k as i64;
    }
    if (at < 0 && i < list.length && !taken.has(i)) at = i as i64;
    if (at < 0)
      throw catalogued(
        "E1104",
        "macros.tookAway",
        [],
        decorators[0]!.start,
        decorators[0]!.end,
      );
    taken.add(at as usize);
    out.push(at);
  }
  return out;
}

const EXPORTABLE = new Set([
  "function",
  "class",
  "typeAlias",
  "interface",
  "enum",
  "declare",
]);

// Refuses a value no `Ast` holds, which the checker's types keep a macro from giving.
/** @throws {Error} */
function givenChecked(v: Ref<Value>): void {
  if (v === null || typeof v !== "object") return;
  if (v.kind === "member") {
    givenChecked(v.value);
    return;
  }
  if (v.kind === "array") {
    for (const x of v.items) givenChecked(x);
    return;
  }
  if (v.kind !== "record")
    throw new Error(`internal error: an Ast value holding a '${v.kind}'`);
  for (const [_name, x] of v.fields) givenChecked(x);
}

// What a macro gave, one value each: an array's elements, or the one value.
export function givenValues(v: Value): Value[] {
  if (v !== null && typeof v === "object" && v.kind === "member")
    return givenValues(v.value);
  if (v !== null && typeof v === "object" && v.kind === "array") return v.items;
  return [v];
}

// Text a value holds, through an enum member.
function textIn(v: Ref<Value | undefined>): string | undefined {
  if (v !== null && typeof v === "object" && v.kind === "member")
    return textIn(v.value);
  return typeof v === "string" ? v : undefined;
}

// The kind of a node a macro gave, `undefined` for one that is no node, or nothing when it gave
// none.
function givenKind(v: Ref<Value | undefined>): string | undefined {
  if (v !== null && typeof v === "object" && v.kind === "member")
    return givenKind(v.value);
  if (v === null || v === undefined || typeof v !== "object") return undefined;
  if (v.kind !== "record") return "undefined";
  const kind = textIn(v.fields.get("kind"));
  return kind !== undefined ? kind : "undefined";
}

// Whether a value a macro gave is a declaration that can stand at the top level, or one exported.
function declares(v: Ref<Value>): boolean {
  if (v !== null && typeof v === "object" && v.kind === "member")
    return declares(v.value);
  const kind = givenKind(v);
  if (kind !== undefined && TOP_LEVEL.has(kind)) return true;
  if (
    kind !== "export" ||
    v === null ||
    typeof v !== "object" ||
    v.kind !== "record"
  )
    return false;
  const body = givenKind(v.fields.get("body"));
  return body !== undefined && TOP_LEVEL.has(body);
}

// The place in `loaded.modules` of the file holding `macro`, used in the module at `site`. Its offset
// alone isn't trusted, since a macro another one wrote is where that said: found in two files, it is
// another package's.
function homeOf(loaded: Ref<Loaded>, macro: Ref<Func>, site: usize): usize {
  const name = written(macro.name);
  let home = placeOf(loaded.sources, macro.start) / (FILE_SPAN as usize);
  let found = false;
  for (let i: usize = 0; i < loaded.modules.length; i++) {
    const m: Ref<Module> = loaded.modules[i]!;
    const holds = m.statements.some((s) => {
      const d = declOf(s);
      return (
        d.kind === "function" &&
        d.macro &&
        d.start === macro.start &&
        written(d.name) === name
      );
    });
    if (!holds || (found && m.pkg === loaded.modules[site]!.pkg)) continue;
    found = true;
    home = i;
  }
  return home;
}

// Whether the module at `at` is std's; its prelude is none of them.
function ofStd(loaded: Ref<Loaded>, at: usize): boolean {
  return (
    at >= loaded.modules.length || loaded.modules[at]!.path.startsWith("std:")
  );
}

// Refuses what a macro may not write in a syntax tree: a declaration run as an npm package's, and hints
// that are text for the generated IR.
/** @throws {CompileError} */
function refuseForged(v: Ref<Value>, macro: string, at: Ref<Span>): void {
  if (v === null || typeof v !== "object") return;
  if (v.kind === "member") {
    refuseForged(v.value, macro, at);
    return;
  }
  if (v.kind === "array") {
    for (const x of v.items) refuseForged(x, macro, at);
    return;
  }
  if (v.kind !== "record") return;
  const refuse = (key: string, what: string): CompileError =>
    catalogued("E1103", key, [written(macro), what], at.start, at.end);
  for (const name of ["js", "jsClass", "jsSource"])
    if (printed(v.fields.get(name)) !== "null")
      throw refuse("macros.forgedJs", name);
  for (const text of textsIn(v.fields.get("hints")))
    if (!HINTS.has(text)) throw refuse("macros.forgedHints", text);
  for (const [_name, x] of v.fields) refuseForged(x, macro, at);
}

// Adds to `found` each node of `v` placed in no file of the program's, as `printed` writes it.
function outsideIn(
  v: Ref<Value>,
  loaded: Ref<Loaded>,
  found: Mut<Set<string>>,
): void {
  if (v === null || typeof v !== "object") return;
  if (v.kind === "member") outsideIn(v.value, loaded, found);
  else if (v.kind === "array")
    for (const x of v.items) outsideIn(x, loaded, found);
  else if (v.kind === "record") {
    if (isOutside(v.fields.get("start"), loaded)) found.add(printed(v));
    for (const [_name, x] of v.fields) outsideIn(x, loaded, found);
  }
}

// What a macro gave, with the nodes it placed in no file of the program's put at its use, `at`: the
// compiler lets code in std's files do what the program's may not. Those in `kin` came to it from a
// macro of std's, and stay.
function rehomed(
  v: Ref<Value>,
  loaded: Ref<Loaded>,
  kin: Ref<Set<string>>,
  at: Ref<Span>,
): Value {
  if (v === null || typeof v !== "object") return copyValue(v);
  if (v.kind === "member")
    return {
      kind: "member",
      type: v.type,
      value: rehomed(v.value, loaded, kin, at),
    };
  if (v.kind === "array")
    return {
      kind: "array",
      items: v.items.map((x) => rehomed(x, loaded, kin, at)),
      quote: v.quote,
      storage: v.storage,
    };
  if (v.kind !== "record") return copyValue(v);
  const outside = isOutside(v.fields.get("start"), loaded);
  if (outside && kin.has(printed(v))) return copyValue(v);
  let fields = new Map<string, Value>();
  for (const [k, x] of v.fields) fields.set(k, rehomed(x, loaded, kin, at));
  if (outside) {
    fields.set("start", BigInt(at.start));
    fields.set("end", BigInt(at.end));
  }
  return { kind: "record", type: v.type, fields, quote: v.quote };
}

// A value of a syntax tree as text, the same only for equal ones.
function printed(v: Ref<Value | undefined>): string {
  if (v === null || v === undefined) return "null";
  if (typeof v === "string") return JSON.stringify(v);
  if (typeof v === "bigint") return v.toString();
  if (typeof v === "number") return v.toString();
  if (typeof v === "boolean") return v ? "true" : "false";
  if (v.kind === "member") return printed(v.value);
  if (v.kind === "array") return `[${v.items.map((x) => printed(x)).join()}]`;
  if (v.kind !== "record") return v.kind;
  let parts: string[] = [];
  for (const [k, x] of v.fields) parts.push(`${k}:${printed(x)}`);
  parts.sort();
  return `{${parts.join()}}`;
}

// The strings of an array, or none for anything else.
function textsIn(v: Ref<Value | undefined>): string[] {
  if (v === null || v === undefined || typeof v !== "object") return [];
  if (v.kind === "member") return textsIn(v.value);
  return v.kind === "array" ? v.items.map((x) => textIn(x) ?? "") : [];
}

function offsetIn(v: Ref<Value | undefined>): i64 | undefined {
  if (v === null || v === undefined) return undefined;
  if (typeof v === "object" && v.kind === "member") return offsetIn(v.value);
  // One past any offset is as wrong as a negative one.
  if (typeof v === "bigint") return (Number(v.toString()) ?? -1.0) as i64;
  return undefined;
}

// Whether the offset `v` holds is in no file of the program's, or in one of std's.
function isOutside(v: Ref<Value | undefined>, loaded: Ref<Loaded>): boolean {
  const at = offsetIn(v);
  if (at === undefined) return false;
  if (at < 0) return true;
  const place = placeOf(loaded.sources, at as usize);
  return ofStd(loaded, place / (FILE_SPAN as usize));
}

const HINTS = new Set(["inlinehint", "alwaysinline", "noinline", "cold"]);

// The first name in what a macro gave that only the linker writes, unless a pin gave it.
function forgedIn(v: Ref<Value>, pins: Ref<Set<string>>): string | undefined {
  if (v === null || typeof v !== "object") return undefined;
  if (v.kind === "member") return forgedIn(v.value, pins);
  if (v.kind === "array") {
    for (const x of v.items) {
      const found = forgedIn(x, pins);
      if (found !== undefined) return found;
    }
    return undefined;
  }
  if (v.kind !== "record") return undefined;
  const name = textIn(v.fields.get("name"));
  if (name !== undefined && /-fsh\d+$/.test(name) && !pins.has(name))
    return name;
  for (const [_name, x] of v.fields) {
    const found = forgedIn(x, pins);
    if (found !== undefined) return found;
  }
  return undefined;
}
