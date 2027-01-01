import { dirname, resolve } from "std:path";
import type { Edit } from "./migrate.fsh";
import { forEachChild, type AnyNode } from "./nodes.fsh";
import {
  parse,
  type ClassMember,
  type Declarator,
  type Expr,
  type ObjectProp,
  type Param,
  type Pattern,
  type PropertyName,
  type Stmt,
  type TypeNode,
} from "./parser.fsh";
import { applied, stmtEnd } from "./routes.fsh";

// Shared module state rewriting for `fishc port`: top-level mutable module bindings (`let` that
// changes, or `const` holding a mutable class instance or collection such as `new TodoStore()`,
// `Map`, `Set`, or an array) are rewritten to `const` holding `Atomic<i64>`, `Atomic<boolean>`,
// or `Lock<T>` instead of being commented out with E0404. Uses in functions, route handlers, and
// importing files are rewritten through `.load()` / `.store()` / `.add()` / `.sub()` or
// `.update((s) => ...)`, and any lock use spanning an `await` is marked for concurrency review.

export const LOCK_AWAIT_COMMENT =
  "// TODO(port): lock held across await; review concurrency";

export type StateFile = {
  path: string;
  text: string;
};

export type StateFileResult = {
  path: string;
  text: string;
  count: usize;
  guided: usize;
};

type StateKind = "atomic_int" | "atomic_bool" | "lock" | "const_only";

type StateVar = {
  kind: StateKind;
  // For atomic_int, the integer type (default "i64"). For lock, whether the held type is a Copy
  // scalar (e.g. f64) that can be returned directly from `.update((v) => v)` without `.clone()`.
  typeName: string;
  copyScalar: boolean;
  // When initialized with `new ClassName(...)`, the class name for async/mutator method lookup.
  className: string;
};

type Candidate = {
  fileIndex: usize;
  stmtIndex: usize;
  declIndex: usize;
  name: string;
  exported: boolean;
  exportNames: string[];
  keyword: "let" | "const" | "var" | "using" | "await using";
  typeText: string;
  initText: string;
  initKind: string;
  className: string;
  mutated: boolean;
  sawFloatWrite: boolean;
  sawNonAtomicMutation: boolean;
};

type ImportRef = {
  targetFile: usize;
  exportName: string;
  localName: string;
};

type NamedReExportEdge = {
  targetFile: usize;
  importedName: string;
  exportedName: string;
};

type ClassInfo = {
  mutatingMethods: Set<string>;
  asyncMethods: Set<string>;
};

type ParsedFile = {
  path: string;
  resolved: string;
  text: string;
  program: Stmt[];
  parsed: boolean;
};

type RewriteCtx = {
  src: string;
  vars: Map<string, StateVar>;
  classes: Map<string, ClassInfo>;
  heldLocks: Map<string, string>;
  markedStmts: Set<usize>;
  stmtEdits: Edit[];
  guided: usize;
  count: usize;
};

const INTEGER_TYPES = new Set<string>([
  "i8",
  "i16",
  "i32",
  "i64",
  "isize",
  "u8",
  "u16",
  "u32",
  "u64",
  "usize",
]);

const FLOAT_TYPES = new Set<string>(["f32", "f64"]);

const INTERIOR_WRAPPERS = new Set<string>(["Atomic", "Lock", "RwLock", "Cell"]);

const MUTATING_METHODS = new Set<string>([
  "push",
  "pop",
  "shift",
  "unshift",
  "splice",
  "sort",
  "reverse",
  "fill",
  "copyWithin",
  "set",
  "delete",
  "clear",
  "add",
  "remove",
  "insert",
  "append",
  "prepend",
  "put",
  "patch",
  "write",
  "reset",
  "update",
  "toggle",
  "mark",
  "complete",
  "inc",
  "dec",
  "enqueue",
  "dequeue",
]);

const IMMUTABLE_CONSTRUCTORS = new Set<string>([
  "RegExp",
  "URL",
  "URLPattern",
  "Error",
  "TypeError",
  "RangeError",
  "SyntaxError",
  "TextEncoder",
  "TextDecoder",
  "Atomic",
  "Lock",
  "RwLock",
  "Cell",
]);

export function migrateSharedState(
  path: string,
  src: string,
): { text: string; count: usize; guided: usize } {
  let res = migrateProjectSharedState([{ path, text: src }]);
  if (res.length === 0) return { text: src, count: 0, guided: 0 };
  const first = res.shift()!;
  return { text: first.text, count: first.count, guided: first.guided };
}

export function migrateProjectSharedState(
  files: Ref<StateFile[]>,
): StateFileResult[] {
  let parsed: ParsedFile[] = [];
  let pathToIndex = new Map<string, usize>();
  let ids: { last: usize } = { last: 0 };

  for (let i: usize = 0; i < files.length; i++) {
    const f: Ref<StateFile> = files[i]!;
    const abs = resolve(f.path);
    pathToIndex.set(abs, i);
    let program: Stmt[] = [];
    let ok = true;
    try {
      program = parse(f.text, ids);
    } catch (_e) {
      ok = false;
    }
    parsed.push({
      path: f.path,
      resolved: abs,
      text: f.text,
      program,
      parsed: ok,
    });
  }

  // Pass 1: collect class method metadata (mutating methods and async methods) across all files.
  let classes = new Map<string, ClassInfo>();
  for (const pf of parsed) {
    if (!pf.parsed) continue;
    collectClassInfo(pf.program, classes);
  }

  // Pass 2: collect top-level candidate declarations and named exports in each file.
  let candidates: Candidate[] = [];
  // fileIndex -> localName -> candidate index
  let fileCandidates: Map<string, usize>[] = [];
  for (let i: usize = 0; i < parsed.length; i++) {
    fileCandidates.push(new Map<string, usize>());
  }

  for (let i: usize = 0; i < parsed.length; i++) {
    const pf: Ref<ParsedFile> = parsed[i]!;
    if (!pf.parsed) continue;
    let reExports = new Map<string, string[]>();
    for (const st of pf.program) {
      if (
        st.kind === "exportNamed" &&
        !st.typeOnly &&
        st.module === undefined
      ) {
        for (const spec of st.specifiers) {
          if (spec.typeOnly) continue;
          const exportedAs = spec.alias ?? spec.name;
          let list = reExports.get(spec.name);
          if (list === undefined) {
            reExports.set(spec.name, [exportedAs]);
          } else {
            list.push(exportedAs);
            reExports.set(spec.name, list);
          }
        }
      }
    }
    for (let si: usize = 0; si < pf.program.length; si++) {
      const st: Ref<Stmt> = pf.program[si]!;
      const exported = st.kind === "export";
      const inner: Ref<Stmt> = st.kind === "export" ? st.body : st;
      if (inner.kind !== "let") continue;
      if (inner.keyword === "using" || inner.keyword === "await using")
        continue;
      for (let di: usize = 0; di < inner.declarations.length; di++) {
        const d: Ref<Declarator> = inner.declarations[di]!;
        if (d.target.kind !== "ident" || d.init === undefined) continue;
        const init: Ref<Expr> = d.init!;
        if (init.kind === "arrow" || init.kind === "function") continue;
        if (isAlreadyInterior(init)) continue;
        const name = d.target.name;
        const typeText =
          d.type === undefined
            ? ""
            : pf.text.slice(d.type.start as i64, d.type.end as i64).trim();
        const initText = pf.text
          .slice(init.start as i64, init.end as i64)
          .trim();
        const clsName = constructedClassName(init);
        let exportNames: string[] = [];
        if (exported) exportNames.push(name);
        const extra = reExports.get(name);
        if (extra !== undefined) {
          for (const en of extra) {
            if (!exportNames.includes(en)) exportNames.push(en);
          }
        }
        const idx = candidates.length;
        candidates.push({
          fileIndex: i,
          stmtIndex: si,
          declIndex: di,
          name,
          exported: exportNames.length > 0,
          exportNames,
          keyword: inner.keyword,
          typeText,
          initText,
          initKind: initKindOf(init),
          className: clsName,
          mutated: false,
          sawFloatWrite: false,
          sawNonAtomicMutation: false,
        });
        fileCandidates[i]!.set(name, idx);
      }
    }
  }

  // Pass 3: resolve relative imports and barrel re-exports across project files.
  let fileImports: ImportRef[][] = [];
  let fileNamedReExports: NamedReExportEdge[][] = [];
  let fileWildcardReExports: usize[][] = [];
  for (let i: usize = 0; i < parsed.length; i++) {
    let refs: ImportRef[] = [];
    let namedEdges: NamedReExportEdge[] = [];
    let wildcardEdges: usize[] = [];
    const pf: Ref<ParsedFile> = parsed[i]!;
    if (pf.parsed) {
      const baseDir = dirname(pf.resolved);
      for (const st of pf.program) {
        if (st.kind === "import" && !st.typeOnly && st.named !== undefined) {
          const targetIdx = resolveImportTarget(
            baseDir,
            st.module,
            pathToIndex,
          );
          if (targetIdx === undefined) continue;
          for (const spec of st.named!) {
            if (spec.typeOnly) continue;
            refs.push({
              targetFile: targetIdx!,
              exportName: spec.name,
              localName: spec.alias ?? spec.name,
            });
          }
        } else if (
          st.kind === "exportNamed" &&
          !st.typeOnly &&
          st.module !== undefined
        ) {
          const targetIdx = resolveImportTarget(
            baseDir,
            st.module!,
            pathToIndex,
          );
          if (targetIdx === undefined) continue;
          for (const spec of st.specifiers) {
            if (spec.typeOnly) continue;
            namedEdges.push({
              targetFile: targetIdx!,
              importedName: spec.name,
              exportedName: spec.alias ?? spec.name,
            });
          }
        } else if (
          st.kind === "exportAll" &&
          !st.typeOnly &&
          st.alias === undefined
        ) {
          const targetIdx = resolveImportTarget(
            baseDir,
            st.module,
            pathToIndex,
          );
          if (targetIdx === undefined) continue;
          wildcardEdges.push(targetIdx!);
        }
      }
    }
    fileImports.push(refs);
    fileNamedReExports.push(namedEdges);
    fileWildcardReExports.push(wildcardEdges);
  }

  // Map (fileIndex, exportName) -> candidate index (direct exports).
  let directExports: Map<string, usize>[] = [];
  for (let i: usize = 0; i < parsed.length; i++) {
    directExports.push(new Map<string, usize>());
  }
  for (let ci: usize = 0; ci < candidates.length; ci++) {
    const c: Ref<Candidate> = candidates[ci]!;
    for (const en of c.exportNames) {
      directExports[c.fileIndex]!.set(en, ci);
    }
  }

  // Pass 4: scan all files for mutations of local and imported candidates.
  for (let i: usize = 0; i < parsed.length; i++) {
    const pf: Ref<ParsedFile> = parsed[i]!;
    if (!pf.parsed) continue;
    let visible = new Map<string, usize>();
    for (const [name, ci] of fileCandidates[i]!) visible.set(name, ci);
    for (const imp of fileImports[i]!) {
      let visited = new Set<string>();
      const ci = resolveExportedCandidate(
        imp.targetFile,
        imp.exportName,
        directExports,
        fileNamedReExports,
        fileWildcardReExports,
        visited,
      );
      if (ci !== undefined) visible.set(imp.localName, ci!);
    }
    if (visible.size === 0) continue;
    scanMutationsInProgram(pf.program, visible, candidates, classes);
  }

  // Pass 5: decide StateKind for each candidate and build exported state table.
  let decided = new Map<usize, StateVar>();
  for (let ci: usize = 0; ci < candidates.length; ci++) {
    const c: Ref<Candidate> = candidates[ci]!;
    const sv = classifyCandidate(c);
    if (sv !== undefined) decided.set(ci, sv!);
  }

  // Pass 6: rewrite each file's declarations and uses (local + imported).
  let results: StateFileResult[] = [];
  for (let i: usize = 0; i < parsed.length; i++) {
    const pf: Ref<ParsedFile> = parsed[i]!;
    if (!pf.parsed) {
      results.push({ path: pf.path, text: pf.text, count: 0, guided: 0 });
      continue;
    }

    let activeVars = new Map<string, StateVar>();
    let declRewrites = new Map<usize, StateVar>();
    for (const [name, ci] of fileCandidates[i]!) {
      const sv = decided.get(ci);
      if (sv === undefined) continue;
      declRewrites.set(ci, {
        kind: sv.kind,
        typeName: sv.typeName,
        copyScalar: sv.copyScalar,
        className: sv.className,
      });
      if (sv.kind !== "const_only") {
        activeVars.set(name, {
          kind: sv.kind,
          typeName: sv.typeName,
          copyScalar: sv.copyScalar,
          className: sv.className,
        });
      }
    }
    for (const imp of fileImports[i]!) {
      let visited = new Set<string>();
      const ci = resolveExportedCandidate(
        imp.targetFile,
        imp.exportName,
        directExports,
        fileNamedReExports,
        fileWildcardReExports,
        visited,
      );
      if (ci === undefined) continue;
      const sv = decided.get(ci!);
      if (sv === undefined || sv.kind === "const_only") continue;
      activeVars.set(imp.localName, {
        kind: sv.kind,
        typeName: sv.typeName,
        copyScalar: sv.copyScalar,
        className: sv.className,
      });
    }

    if (declRewrites.size === 0 && activeVars.size === 0) {
      results.push({ path: pf.path, text: pf.text, count: 0, guided: 0 });
      continue;
    }

    let ctx: RewriteCtx = {
      src: pf.text,
      vars: activeVars,
      classes: classes.clone(),
      heldLocks: new Map<string, string>(),
      markedStmts: new Set<usize>(),
      stmtEdits: [],
      guided: 0,
      count: 0,
    };
    let edits: Edit[] = [];

    for (let si: usize = 0; si < pf.program.length; si++) {
      const st: Ref<Stmt> = pf.program[si]!;
      if (
        rewriteTopDecl(
          pf.text,
          st,
          si,
          i,
          fileCandidates[i]!,
          declRewrites,
          ctx,
          edits,
        )
      ) {
        continue;
      }
      if (ctx.vars.size > 0) {
        rewriteStmt(ctx, st, new Set<string>(), edits);
      }
    }

    for (const se of ctx.stmtEdits) {
      edits.push({ start: se.start, end: se.end, text: se.text });
    }

    const outText =
      edits.length === 0 ? pf.text : applied(pf.text, 0, pf.text.length, edits);
    results.push({
      path: pf.path,
      text: outText,
      count: ctx.count,
      guided: ctx.guided,
    });
  }

  return results;
}

function resolveExportedCandidate(
  fileIdx: usize,
  exportName: string,
  directExports: Ref<Map<string, usize>[]>,
  namedReExports: Ref<NamedReExportEdge[][]>,
  wildcardReExports: Ref<usize[][]>,
  visited: Mut<Set<string>>,
): usize | undefined {
  const key = `${fileIdx}:${exportName}`;
  if (visited.has(key)) return undefined;
  visited.add(key);

  const direct = directExports[fileIdx]!.get(exportName);
  if (direct !== undefined) return direct!;

  for (const edge of namedReExports[fileIdx]!) {
    if (edge.exportedName !== exportName) continue;
    const hit = resolveExportedCandidate(
      edge.targetFile,
      edge.importedName,
      directExports,
      namedReExports,
      wildcardReExports,
      visited,
    );
    if (hit !== undefined) return hit!;
  }

  for (const targetFile of wildcardReExports[fileIdx]!) {
    const hit = resolveExportedCandidate(
      targetFile,
      exportName,
      directExports,
      namedReExports,
      wildcardReExports,
      visited,
    );
    if (hit !== undefined) return hit!;
  }

  return undefined;
}

function resolveImportTarget(
  baseDir: string,
  spec: string,
  pathToIndex: Ref<Map<string, usize>>,
): usize | undefined {
  if (!spec.startsWith(".")) return undefined;
  const direct = resolve(baseDir, spec);
  const hit = pathToIndex.get(direct);
  if (hit !== undefined) return hit!;
  const stripped = spec.replace(/\.(tsx|mts|ts|jsx|mjs|js|fsh)$/, "");
  const asFsh = resolve(baseDir, `${stripped}.fsh`);
  const hit2 = pathToIndex.get(asFsh);
  if (hit2 !== undefined) return hit2!;
  const asIndex = resolve(baseDir, stripped, "index.fsh");
  const hit3 = pathToIndex.get(asIndex);
  if (hit3 !== undefined) return hit3!;
  return undefined;
}

function isAlreadyInterior(e: Ref<Expr>): boolean {
  if (e.kind !== "new") return false;
  const callee: Ref<Expr> = e.callee;
  return callee.kind === "ident" && INTERIOR_WRAPPERS.has(callee.name);
}

function constructedClassName(e: Ref<Expr>): string {
  if (e.kind !== "new") return "";
  const callee: Ref<Expr> = e.callee;
  return callee.kind === "ident" ? callee.name : "";
}

function initKindOf(e: Ref<Expr>): string {
  if (e.kind === "int") return "int";
  if (e.kind === "float") return "float";
  if (e.kind === "bool") return "bool";
  if (e.kind === "string") return "string";
  if (e.kind === "array") return "array";
  if (e.kind === "object") return "object";
  if (e.kind === "new") return "new";
  if (e.kind === "unary") {
    if (
      (e.op === "-" || e.op === "+") &&
      (e.operand.kind === "int" || e.operand.kind === "float")
    ) {
      return e.operand.kind;
    }
    if (e.op === "!" && e.operand.kind === "bool") return "bool";
  }
  return "other";
}

function classifyCandidate(c: Ref<Candidate>): StateVar | undefined {
  const isLet = c.keyword === "let" || c.keyword === "var";
  if (!isLet && !c.mutated) return undefined;
  if (isLet && !c.mutated && !c.exported) {
    return {
      kind: "const_only",
      typeName: c.typeText,
      copyScalar: false,
      className: c.className,
    };
  }
  if (!c.sawNonAtomicMutation) {
    if (
      c.typeText === "boolean" ||
      (c.typeText === "" && c.initKind === "bool")
    ) {
      return {
        kind: "atomic_bool",
        typeName: "boolean",
        copyScalar: true,
        className: "",
      };
    }
    if (!c.sawFloatWrite) {
      if (INTEGER_TYPES.has(c.typeText)) {
        return {
          kind: "atomic_int",
          typeName: c.typeText,
          copyScalar: true,
          className: "",
        };
      }
      if (
        (c.typeText === "" || c.typeText === "number") &&
        c.initKind === "int"
      ) {
        return {
          kind: "atomic_int",
          typeName: "i64",
          copyScalar: true,
          className: "",
        };
      }
    }
  }
  const copyScalar =
    FLOAT_TYPES.has(c.typeText) ||
    INTEGER_TYPES.has(c.typeText) ||
    c.typeText === "boolean" ||
    c.initKind === "float" ||
    c.initKind === "int" ||
    c.initKind === "bool";
  return {
    kind: "lock",
    typeName: c.typeText,
    copyScalar,
    className: c.className,
  };
}

function collectClassInfo(
  program: Ref<Stmt[]>,
  classes: Mut<Map<string, ClassInfo>>,
): void {
  for (const st of program) {
    const inner: Ref<Stmt> =
      st.kind === "export"
        ? st.body
        : st.kind === "exportDefault" && st.declaration !== undefined
          ? st.declaration!
          : st;
    if (inner.kind !== "class" || inner.name === undefined) continue;
    let info: ClassInfo = {
      mutatingMethods: new Set<string>(),
      asyncMethods: new Set<string>(),
    };
    for (const m of inner.members) {
      if (m.kind !== "method" || typeof m.name !== "string") continue;
      if (m.modifiers.includes("async")) info.asyncMethods.add(m.name);
      if (methodMutatesThis(m)) info.mutatingMethods.add(m.name);
    }
    classes.set(inner.name!, info);
  }
}

function methodMutatesThis(m: Ref<ClassMember>): boolean {
  if (m.kind !== "method") return false;
  for (const p of m.params) {
    if (
      p.pattern.kind === "ident" &&
      p.pattern.name === "this" &&
      p.type !== undefined &&
      p.type.kind === "ref" &&
      p.type.name === "Mut"
    ) {
      return true;
    }
  }
  if (m.body === undefined) return false;
  let mutates = false;
  for (const st of m.body!) {
    if (stmtMutatesThis({ of: "stmt", node: st })) {
      mutates = true;
      break;
    }
  }
  return mutates;
}

function stmtMutatesThis(n: AnyNode): boolean {
  if (n.of === "expr") {
    const e: Ref<Expr> = n.node;
    if (e.kind === "assign" && rootIsThis(e.target)) return true;
    if (e.kind === "update" && rootIsThis(e.operand)) return true;
    if (e.kind === "call" && e.callee.kind === "member") {
      if (MUTATING_METHODS.has(e.callee.name) && rootIsThis(e.callee.object)) {
        return true;
      }
    }
  }
  let found = false;
  forEachChild(n, (c) => {
    if (!found && stmtMutatesThis(c)) found = true;
  });
  return found;
}

function rootIsThis(e: Ref<Expr>): boolean {
  if (e.kind === "this") return true;
  if (e.kind === "member" || e.kind === "index") return rootIsThis(e.object);
  if (e.kind === "nonNull") return rootIsThis(e.expr);
  return false;
}

function rootIdentName(e: Ref<Expr>): string | undefined {
  if (e.kind === "ident") return e.name;
  if (e.kind === "member" || e.kind === "index") return rootIdentName(e.object);
  if (e.kind === "call") return rootIdentName(e.callee);
  if (e.kind === "nonNull") return rootIdentName(e.expr);
  return undefined;
}

function scanMutationsInProgram(
  program: Ref<Stmt[]>,
  visible: Ref<Map<string, usize>>,
  candidates: Mut<Candidate[]>,
  classes: Ref<Map<string, ClassInfo>>,
): void {
  for (const st of program) {
    scanMutationsInStmt(st, visible, new Set<string>(), candidates, classes);
  }
}

function scanMutationsInStmt(
  st: Ref<Stmt>,
  visible: Ref<Map<string, usize>>,
  shadowed: Ref<Set<string>>,
  candidates: Mut<Candidate[]>,
  classes: Ref<Map<string, ClassInfo>>,
): void {
  switch (st.kind) {
    case "export":
      scanMutationsInStmt(st.body, visible, shadowed, candidates, classes);
      return;
    case "exportDefault":
      if (st.declaration !== undefined)
        scanMutationsInStmt(
          st.declaration!,
          visible,
          shadowed,
          candidates,
          classes,
        );
      if (st.value !== undefined)
        scanMutationsInExpr(st.value!, visible, shadowed, candidates, classes);
      return;
    case "function": {
      if (st.body === undefined) return;
      let inner = cloneSet(shadowed);
      for (const p of st.params) {
        if (p.default !== undefined)
          scanMutationsInExpr(p.default!, visible, inner, candidates, classes);
        collectPatternNames(p.pattern, inner);
      }
      scanMutationsInBlock(st.body!, visible, inner, candidates, classes);
      return;
    }
    case "class": {
      for (const m of st.members) {
        if (m.kind === "field" && m.init !== undefined) {
          scanMutationsInExpr(m.init!, visible, shadowed, candidates, classes);
        } else if (
          (m.kind === "method" ||
            m.kind === "constructor" ||
            m.kind === "get" ||
            m.kind === "set") &&
          m.body !== undefined
        ) {
          let inner = cloneSet(shadowed);
          for (const p of m.params) {
            if (p.default !== undefined)
              scanMutationsInExpr(
                p.default!,
                visible,
                inner,
                candidates,
                classes,
              );
            collectPatternNames(p.pattern, inner);
          }
          scanMutationsInBlock(m.body!, visible, inner, candidates, classes);
        }
      }
      return;
    }
    case "let":
      for (const d of st.declarations) {
        if (d.init !== undefined)
          scanMutationsInExpr(d.init!, visible, shadowed, candidates, classes);
      }
      return;
    case "expr":
      scanMutationsInExpr(st.expr, visible, shadowed, candidates, classes);
      return;
    case "return":
      if (st.value !== undefined)
        scanMutationsInExpr(st.value!, visible, shadowed, candidates, classes);
      return;
    case "throw":
      scanMutationsInExpr(st.value, visible, shadowed, candidates, classes);
      return;
    case "if":
      scanMutationsInExpr(st.cond, visible, shadowed, candidates, classes);
      scanMutationsInBlock(st.then, visible, shadowed, candidates, classes);
      if (st.else !== undefined)
        scanMutationsInBlock(st.else!, visible, shadowed, candidates, classes);
      return;
    case "while":
      scanMutationsInExpr(st.cond, visible, shadowed, candidates, classes);
      scanMutationsInBlock(st.body, visible, shadowed, candidates, classes);
      return;
    case "doWhile":
      scanMutationsInBlock(st.body, visible, shadowed, candidates, classes);
      scanMutationsInExpr(st.cond, visible, shadowed, candidates, classes);
      return;
    case "block":
      scanMutationsInBlock(st.body, visible, shadowed, candidates, classes);
      return;
    case "for": {
      let inner = cloneSet(shadowed);
      if (st.init !== undefined) {
        const initStmt: Ref<Stmt> = st.init!;
        if (initStmt.kind === "let") {
          for (const d of initStmt.declarations) {
            if (d.init !== undefined)
              scanMutationsInExpr(d.init!, visible, inner, candidates, classes);
            collectPatternNames(d.target, inner);
          }
        } else {
          scanMutationsInStmt(initStmt, visible, inner, candidates, classes);
        }
      }
      if (st.test !== undefined)
        scanMutationsInExpr(st.test!, visible, inner, candidates, classes);
      if (st.update !== undefined)
        scanMutationsInExpr(st.update!, visible, inner, candidates, classes);
      scanMutationsInBlock(st.body, visible, inner, candidates, classes);
      return;
    }
    case "forOf":
    case "forIn": {
      scanMutationsInExpr(st.right, visible, shadowed, candidates, classes);
      let inner = cloneSet(shadowed);
      if (st.left.kind === "let") {
        for (const d of st.left.declarations)
          collectPatternNames(d.target, inner);
      }
      scanMutationsInBlock(st.body, visible, inner, candidates, classes);
      return;
    }
    case "try": {
      scanMutationsInBlock(st.block, visible, shadowed, candidates, classes);
      if (st.handler !== undefined) {
        let inner = cloneSet(shadowed);
        if (st.param !== undefined) collectPatternNames(st.param!, inner);
        scanMutationsInBlock(st.handler!, visible, inner, candidates, classes);
      }
      if (st.finalizer !== undefined)
        scanMutationsInBlock(
          st.finalizer!,
          visible,
          shadowed,
          candidates,
          classes,
        );
      return;
    }
    case "switch":
      scanMutationsInExpr(
        st.discriminant,
        visible,
        shadowed,
        candidates,
        classes,
      );
      for (const c of st.cases) {
        if (c.test !== undefined)
          scanMutationsInExpr(c.test!, visible, shadowed, candidates, classes);
        scanMutationsInBlock(c.body, visible, shadowed, candidates, classes);
      }
      return;
    case "labeled":
      scanMutationsInStmt(st.body, visible, shadowed, candidates, classes);
      return;
    default:
      return;
  }
}

function scanMutationsInBlock(
  stmts: Ref<Stmt[]>,
  visible: Ref<Map<string, usize>>,
  shadowed: Ref<Set<string>>,
  candidates: Mut<Candidate[]>,
  classes: Ref<Map<string, ClassInfo>>,
): void {
  let local = cloneSet(shadowed);
  for (const st of stmts) {
    if (st.kind === "let") {
      for (const d of st.declarations) {
        if (d.init !== undefined)
          scanMutationsInExpr(d.init!, visible, local, candidates, classes);
        collectPatternNames(d.target, local);
      }
      continue;
    }
    scanMutationsInStmt(st, visible, local, candidates, classes);
  }
}

function scanMutationsInExpr(
  e: Ref<Expr>,
  visible: Ref<Map<string, usize>>,
  shadowed: Ref<Set<string>>,
  candidates: Mut<Candidate[]>,
  classes: Ref<Map<string, ClassInfo>>,
): void {
  switch (e.kind) {
    case "assign": {
      const root = rootIdentName(e.target);
      if (root !== undefined && !shadowed.has(root!)) {
        const ci = visible.get(root!);
        if (ci !== undefined) {
          candidates[ci!]!.mutated = true;
          if (e.target.kind !== "ident")
            candidates[ci!]!.sawNonAtomicMutation = true;
          if (isFloatExpr(e.value)) candidates[ci!]!.sawFloatWrite = true;
        }
      }
      scanMutationsInExpr(e.target, visible, shadowed, candidates, classes);
      scanMutationsInExpr(e.value, visible, shadowed, candidates, classes);
      return;
    }
    case "update": {
      const root = rootIdentName(e.operand);
      if (root !== undefined && !shadowed.has(root!)) {
        const ci = visible.get(root!);
        if (ci !== undefined) {
          candidates[ci!]!.mutated = true;
          if (e.operand.kind !== "ident")
            candidates[ci!]!.sawNonAtomicMutation = true;
        }
      }
      scanMutationsInExpr(e.operand, visible, shadowed, candidates, classes);
      return;
    }
    case "call": {
      if (e.callee.kind === "member") {
        const root = rootIdentName(e.callee.object);
        if (root !== undefined && !shadowed.has(root!)) {
          const ci = visible.get(root!);
          if (ci !== undefined) {
            if (isMutatingCallOn(candidates[ci!]!, e.callee.name, classes)) {
              candidates[ci!]!.mutated = true;
              candidates[ci!]!.sawNonAtomicMutation = true;
            }
          }
        }
      }
      scanMutationsInExpr(e.callee, visible, shadowed, candidates, classes);
      for (const a of e.args)
        scanMutationsInExpr(a, visible, shadowed, candidates, classes);
      return;
    }
    case "arrow": {
      let inner = cloneSet(shadowed);
      for (const p of e.params) {
        if (p.default !== undefined)
          scanMutationsInExpr(p.default!, visible, inner, candidates, classes);
        collectPatternNames(p.pattern, inner);
      }
      if (Array.isArray(e.body)) {
        scanMutationsInBlock(e.body, visible, inner, candidates, classes);
      } else {
        scanMutationsInExpr(e.body, visible, inner, candidates, classes);
      }
      return;
    }
    case "function": {
      let inner = cloneSet(shadowed);
      for (const p of e.params) {
        if (p.default !== undefined)
          scanMutationsInExpr(p.default!, visible, inner, candidates, classes);
        collectPatternNames(p.pattern, inner);
      }
      scanMutationsInBlock(e.body, visible, inner, candidates, classes);
      return;
    }
    default: {
      forEachChild({ of: "expr", node: e }, (c) => {
        if (c.of === "expr") {
          scanMutationsInExpr(c.node, visible, shadowed, candidates, classes);
        } else if (c.of === "stmt") {
          scanMutationsInStmt(c.node, visible, shadowed, candidates, classes);
        } else if (c.of === "stmts") {
          scanMutationsInBlock(c.node, visible, shadowed, candidates, classes);
        }
      });
      return;
    }
  }
}

function isMutatingCallOn(
  cand: Ref<Candidate>,
  method: string,
  classes: Ref<Map<string, ClassInfo>>,
): boolean {
  if (cand.className !== "" && IMMUTABLE_CONSTRUCTORS.has(cand.className)) {
    return false;
  }
  if (cand.className !== "") {
    const info = classes.get(cand.className);
    if (info !== undefined && info.mutatingMethods.has(method)) return true;
  }
  return MUTATING_METHODS.has(method);
}

function isFloatExpr(e: Ref<Expr>): boolean {
  if (e.kind === "float") return true;
  if (e.kind === "unary" && (e.op === "-" || e.op === "+"))
    return e.operand.kind === "float";
  return false;
}

function rewriteTopDecl(
  src: string,
  st: Ref<Stmt>,
  _stmtIndex: usize,
  _fileIndex: usize,
  localCandidates: Ref<Map<string, usize>>,
  declRewrites: Ref<Map<usize, StateVar>>,
  ctx: Mut<RewriteCtx>,
  edits: Mut<Edit[]>,
): boolean {
  const exported = st.kind === "export";
  const inner: Ref<Stmt> = st.kind === "export" ? st.body : st;
  if (inner.kind !== "let") return false;

  let anyRewritten = false;
  for (const d of inner.declarations) {
    if (d.target.kind !== "ident") continue;
    const ci = localCandidates.get(d.target.name);
    if (ci !== undefined && declRewrites.has(ci!)) {
      anyRewritten = true;
      break;
    }
  }
  if (!anyRewritten) return false;

  const prefix = exported ? "export " : "";
  let parts: string[] = [];
  for (const d of inner.declarations) {
    if (d.target.kind !== "ident" || d.init === undefined) {
      parts.push(
        `${prefix}${inner.keyword} ${src.slice(d.start as i64, d.end as i64)};`,
      );
      continue;
    }
    const name = d.target.name;
    const ci = localCandidates.get(name);
    const sv = ci === undefined ? undefined : declRewrites.get(ci!);
    const initText = src.slice(d.init!.start as i64, d.init!.end as i64).trim();
    const typeText =
      d.type === undefined
        ? ""
        : src.slice(d.type!.start as i64, d.type!.end as i64).trim();
    if (sv === undefined) {
      const ty = typeText !== "" ? `: ${typeText}` : "";
      parts.push(`${prefix}${inner.keyword} ${name}${ty} = ${initText};`);
      continue;
    }
    ctx.count++;
    if (sv.kind === "const_only") {
      const ty = typeText !== "" ? `: ${typeText}` : "";
      parts.push(`${prefix}const ${name}${ty} = ${initText};`);
    } else if (sv.kind === "atomic_int") {
      parts.push(
        `${prefix}const ${name} = new Atomic<${sv.typeName}>(${initText});`,
      );
    } else if (sv.kind === "atomic_bool") {
      parts.push(`${prefix}const ${name} = new Atomic<boolean>(${initText});`);
    } else {
      if (typeText !== "") {
        parts.push(
          `${prefix}const ${name} = new Lock<${typeText}>(${initText});`,
        );
      } else {
        parts.push(`${prefix}const ${name} = new Lock(${initText});`);
      }
    }
  }

  const end = stmtEnd(src, st.end);
  edits.push({ start: st.start, end, text: parts.join("\n") });
  return true;
}

function rewriteStmt(
  ctx: Mut<RewriteCtx>,
  st: Ref<Stmt>,
  shadowed: Ref<Set<string>>,
  edits: Mut<Edit[]>,
): void {
  switch (st.kind) {
    case "export":
      rewriteStmt(ctx, st.body, shadowed, edits);
      return;
    case "exportDefault":
      if (st.declaration !== undefined)
        rewriteStmt(ctx, st.declaration!, shadowed, edits);
      if (st.value !== undefined)
        rewriteExpr(ctx, st.value!, shadowed, false, st.start, edits);
      return;
    case "function": {
      if (st.body === undefined) return;
      let inner = cloneSet(shadowed);
      for (const p of st.params) {
        if (p.default !== undefined)
          rewriteExpr(ctx, p.default!, inner, false, p.start, edits);
        collectPatternNames(p.pattern, inner);
      }
      rewriteBlock(ctx, st.body!, inner, edits);
      return;
    }
    case "class": {
      for (const m of st.members) {
        if (m.kind === "field" && m.init !== undefined) {
          rewriteExpr(ctx, m.init!, shadowed, false, m.start, edits);
        } else if (
          (m.kind === "method" ||
            m.kind === "constructor" ||
            m.kind === "get" ||
            m.kind === "set") &&
          m.body !== undefined
        ) {
          let inner = cloneSet(shadowed);
          for (const p of m.params) {
            if (p.default !== undefined)
              rewriteExpr(ctx, p.default!, inner, false, p.start, edits);
            collectPatternNames(p.pattern, inner);
          }
          rewriteBlock(ctx, m.body!, inner, edits);
        }
      }
      return;
    }
    case "let":
      for (const d of st.declarations) {
        if (d.init !== undefined)
          rewriteExpr(ctx, d.init!, shadowed, false, st.start, edits);
      }
      return;
    case "expr":
      rewriteExpr(ctx, st.expr, shadowed, true, st.start, edits);
      return;
    case "return":
      if (st.value !== undefined)
        rewriteExpr(ctx, st.value!, shadowed, false, st.start, edits);
      return;
    case "throw":
      rewriteExpr(ctx, st.value, shadowed, false, st.start, edits);
      return;
    case "if":
      rewriteExpr(ctx, st.cond, shadowed, false, st.start, edits);
      rewriteBlock(ctx, st.then, shadowed, edits);
      if (st.else !== undefined) rewriteBlock(ctx, st.else!, shadowed, edits);
      return;
    case "while":
      rewriteExpr(ctx, st.cond, shadowed, false, st.start, edits);
      rewriteBlock(ctx, st.body, shadowed, edits);
      return;
    case "doWhile":
      rewriteBlock(ctx, st.body, shadowed, edits);
      rewriteExpr(ctx, st.cond, shadowed, false, st.start, edits);
      return;
    case "block":
      rewriteBlock(ctx, st.body, shadowed, edits);
      return;
    case "for": {
      let inner = cloneSet(shadowed);
      if (st.init !== undefined) {
        const initStmt: Ref<Stmt> = st.init!;
        if (initStmt.kind === "let") {
          for (const d of initStmt.declarations) {
            if (d.init !== undefined)
              rewriteExpr(ctx, d.init!, inner, false, st.start, edits);
            collectPatternNames(d.target, inner);
          }
        } else {
          rewriteStmt(ctx, initStmt, inner, edits);
        }
      }
      if (st.test !== undefined)
        rewriteExpr(ctx, st.test!, inner, false, st.start, edits);
      if (st.update !== undefined)
        rewriteExpr(ctx, st.update!, inner, true, st.start, edits);
      rewriteBlock(ctx, st.body, inner, edits);
      return;
    }
    case "forOf":
    case "forIn": {
      rewriteExpr(ctx, st.right, shadowed, false, st.start, edits);
      let inner = cloneSet(shadowed);
      if (st.left.kind === "let") {
        for (const d of st.left.declarations)
          collectPatternNames(d.target, inner);
      }
      rewriteBlock(ctx, st.body, inner, edits);
      return;
    }
    case "try": {
      rewriteBlock(ctx, st.block, shadowed, edits);
      if (st.handler !== undefined) {
        let inner = cloneSet(shadowed);
        if (st.param !== undefined) collectPatternNames(st.param!, inner);
        rewriteBlock(ctx, st.handler!, inner, edits);
      }
      if (st.finalizer !== undefined)
        rewriteBlock(ctx, st.finalizer!, shadowed, edits);
      return;
    }
    case "switch":
      rewriteExpr(ctx, st.discriminant, shadowed, false, st.start, edits);
      for (const c of st.cases) {
        if (c.test !== undefined)
          rewriteExpr(ctx, c.test!, shadowed, false, c.start, edits);
        rewriteBlock(ctx, c.body, shadowed, edits);
      }
      return;
    case "labeled":
      rewriteStmt(ctx, st.body, shadowed, edits);
      return;
    default:
      return;
  }
}

function rewriteBlock(
  ctx: Mut<RewriteCtx>,
  stmts: Ref<Stmt[]>,
  shadowed: Ref<Set<string>>,
  edits: Mut<Edit[]>,
): void {
  let local = cloneSet(shadowed);
  for (const st of stmts) {
    if (st.kind === "let") {
      for (const d of st.declarations) {
        if (d.init !== undefined)
          rewriteExpr(ctx, d.init!, local, false, st.start, edits);
        collectPatternNames(d.target, local);
      }
      continue;
    }
    rewriteStmt(ctx, st, local, edits);
  }
}

function markLockAcrossAwait(ctx: Mut<RewriteCtx>, stmtStart: usize): void {
  if (ctx.markedStmts.has(stmtStart)) return;
  ctx.markedStmts.add(stmtStart);
  const lineStart = (ctx.src.lastIndexOf("\n", stmtStart as i64) + 1) as usize;
  const indent = /^[ \t]*/.exec(
    ctx.src.slice(lineStart as i64, stmtStart as i64),
  )![0]!;
  ctx.stmtEdits.push({
    start: lineStart,
    end: lineStart,
    text: `${indent}${LOCK_AWAIT_COMMENT}\n`,
  });
  ctx.guided++;
}

function heldLockParam(
  ctx: Ref<RewriteCtx>,
  name: string,
  shadowed: Ref<Set<string>>,
): string | undefined {
  if (shadowed.has(name)) return undefined;
  return ctx.heldLocks.get(name);
}

function rewriteSubExpr(
  ctx: Mut<RewriteCtx>,
  e: Ref<Expr>,
  shadowed: Ref<Set<string>>,
  stmtStart: usize,
): string {
  let subEdits: Edit[] = [];
  rewriteExpr(ctx, e, shadowed, false, stmtStart, subEdits);
  if (subEdits.length === 0) {
    return ctx.src.slice(e.start as i64, e.end as i64);
  }
  return applied(ctx.src, e.start, e.end, subEdits);
}

function activeStateVar(
  ctx: Ref<RewriteCtx>,
  name: string,
  shadowed: Ref<Set<string>>,
): StateVar | undefined {
  if (shadowed.has(name)) return undefined;
  const sv = ctx.vars.get(name);
  if (sv === undefined) return undefined;
  return {
    kind: sv.kind,
    typeName: sv.typeName,
    copyScalar: sv.copyScalar,
    className: sv.className,
  };
}

function rewriteExpr(
  ctx: Mut<RewriteCtx>,
  e: Ref<Expr>,
  shadowed: Ref<Set<string>>,
  asStmt: boolean,
  stmtStart: usize,
  edits: Mut<Edit[]>,
): void {
  // 1. `await <lock-chain>`: holding a lock across an await cannot be wrapped in a sync `.update`.
  if (e.kind === "unary" && e.op === "await") {
    const awaitedRoot = rootIdentName(e.operand);
    if (awaitedRoot !== undefined) {
      const sv = activeStateVar(ctx, awaitedRoot!, shadowed);
      if (sv !== undefined && sv.kind === "lock") {
        markLockAcrossAwait(ctx, stmtStart);
        return;
      }
    }
    rewriteExpr(ctx, e.operand, shadowed, false, stmtStart, edits);
    return;
  }

  // 2. Update expressions (`x++`, `++x`, `x--`, `--x`, or `store.n++`).
  if (e.kind === "update") {
    if (e.operand.kind === "ident") {
      const held = heldLockParam(ctx, e.operand.name, shadowed);
      if (held !== undefined) {
        edits.push({
          start: e.operand.start,
          end: e.operand.end,
          text: held!,
        });
        return;
      }
      const sv = activeStateVar(ctx, e.operand.name, shadowed);
      if (sv !== undefined) {
        const name = e.operand.name;
        if (sv.kind === "atomic_int") {
          const method = e.op === "++" ? "add" : "sub";
          const replacement =
            asStmt || !e.prefix
              ? `${name}.${method}(1)`
              : `(${name}.${method}(1) ${e.op === "++" ? "+" : "-"} 1)`;
          edits.push({ start: e.start, end: e.end, text: replacement });
          ctx.count++;
          return;
        }
        if (sv.kind === "lock") {
          const param = freshParam(e, name, ctx.heldLocks);
          const body = e.prefix ? `${e.op}${param}` : `${param}${e.op}`;
          const replacement = asStmt
            ? `${name}.update((${param}) => { ${body}; })`
            : `${name}.update((${param}) => ${body})`;
          edits.push({ start: e.start, end: e.end, text: replacement });
          ctx.count++;
          return;
        }
      }
    } else {
      const root = rootIdentName(e.operand);
      if (root !== undefined) {
        const held = heldLockParam(ctx, root!, shadowed);
        if (held !== undefined) {
          let noHoist: string[] = [];
          const targetBody = replaceRootInChain(
            ctx,
            e.operand,
            root!,
            held!,
            shadowed,
            stmtStart,
            noHoist,
            false,
          );
          const exprText = e.prefix
            ? `${e.op}${targetBody}`
            : `${targetBody}${e.op}`;
          edits.push({ start: e.start, end: e.end, text: exprText });
          return;
        }
        const sv = activeStateVar(ctx, root!, shadowed);
        if (sv !== undefined && sv.kind === "lock") {
          if (containsDirectAwait({ of: "expr", node: e })) {
            markLockAcrossAwait(ctx, stmtStart);
            return;
          }
          const param = freshParam(e, root!, ctx.heldLocks);
          const prev = ctx.heldLocks.get(root!);
          ctx.heldLocks.set(root!, param);
          let hoisted: string[] = [];
          const targetBody = replaceRootInChain(
            ctx,
            e.operand,
            root!,
            param,
            shadowed,
            stmtStart,
            hoisted,
            true,
          );
          if (prev === undefined) ctx.heldLocks.delete(root!);
          else ctx.heldLocks.set(root!, prev!);
          const exprText = e.prefix
            ? `${e.op}${targetBody}`
            : `${targetBody}${e.op}`;
          const replacement =
            hoisted.length > 0
              ? asStmt
                ? `${root!}.update((${param}) => { ${hoisted.join(" ")} ${exprText}; })`
                : `${root!}.update((${param}) => { ${hoisted.join(" ")} return ${exprText}; })`
              : asStmt
                ? `${root!}.update((${param}) => { ${exprText}; })`
                : `${root!}.update((${param}) => ${exprText})`;
          edits.push({ start: e.start, end: e.end, text: replacement });
          ctx.count++;
          return;
        }
      }
    }
    rewriteExpr(ctx, e.operand, shadowed, false, stmtStart, edits);
    return;
  }

  // 3. Assignment expressions (`x = rhs`, `x += rhs`, `store.prop = rhs`, `store[k] = rhs`).
  if (e.kind === "assign") {
    if (e.target.kind === "ident") {
      const held = heldLockParam(ctx, e.target.name, shadowed);
      if (held !== undefined) {
        const rhs = rewriteSubExpr(ctx, e.value, shadowed, stmtStart);
        edits.push({
          start: e.start,
          end: e.end,
          text: `${held!} ${e.op} ${rhs}`,
        });
        return;
      }
      const sv = activeStateVar(ctx, e.target.name, shadowed);
      if (sv !== undefined) {
        const name = e.target.name;
        if (sv.kind === "atomic_int" || sv.kind === "atomic_bool") {
          const rhs = rewriteSubExpr(ctx, e.value, shadowed, stmtStart);
          const replacement = atomicAssignText(
            name,
            sv.kind,
            e.op,
            rhs,
            asStmt,
          );
          edits.push({ start: e.start, end: e.end, text: replacement });
          ctx.count++;
          return;
        }
        if (sv.kind === "lock") {
          if (containsDirectAwait({ of: "expr", node: e.value })) {
            markLockAcrossAwait(ctx, stmtStart);
            return;
          }
          const param = freshParam(e, name, ctx.heldLocks);
          const prev = ctx.heldLocks.get(name);
          ctx.heldLocks.set(name, param);
          const rhs = rewriteSubExpr(ctx, e.value, shadowed, stmtStart);
          if (prev === undefined) ctx.heldLocks.delete(name);
          else ctx.heldLocks.set(name, prev!);
          const selfRef = exprRefsIdent(e.value, name, shadowed);
          const body = selfRef
            ? `const __a0 = ${rhs}; ${param} ${e.op} __a0;`
            : `${param} ${e.op} ${rhs};`;
          edits.push({
            start: e.start,
            end: e.end,
            text: `${name}.update((${param}) => { ${body} })`,
          });
          ctx.count++;
          return;
        }
      }
    } else {
      const root = rootIdentName(e.target);
      if (root !== undefined) {
        const held = heldLockParam(ctx, root!, shadowed);
        if (held !== undefined) {
          let noHoist: string[] = [];
          const targetBody = replaceRootInChain(
            ctx,
            e.target,
            root!,
            held!,
            shadowed,
            stmtStart,
            noHoist,
            false,
          );
          const rhs = rewriteSubExpr(ctx, e.value, shadowed, stmtStart);
          edits.push({
            start: e.start,
            end: e.end,
            text: `${targetBody} ${e.op} ${rhs}`,
          });
          return;
        }
        const sv = activeStateVar(ctx, root!, shadowed);
        if (sv !== undefined && sv.kind === "lock") {
          if (
            containsDirectAwait({ of: "expr", node: e.target }) ||
            containsDirectAwait({ of: "expr", node: e.value })
          ) {
            markLockAcrossAwait(ctx, stmtStart);
            return;
          }
          const param = freshParam(e, root!, ctx.heldLocks);
          const prev = ctx.heldLocks.get(root!);
          ctx.heldLocks.set(root!, param);
          let hoisted: string[] = [];
          const targetBody = replaceRootInChain(
            ctx,
            e.target,
            root!,
            param,
            shadowed,
            stmtStart,
            hoisted,
            true,
          );
          let rhs = rewriteSubExpr(ctx, e.value, shadowed, stmtStart);
          if (exprRefsIdent(e.value, root!, shadowed)) {
            const tmp = `__a${hoisted.length}`;
            hoisted.push(`const ${tmp} = ${rhs};`);
            rhs = tmp;
          }
          if (prev === undefined) ctx.heldLocks.delete(root!);
          else ctx.heldLocks.set(root!, prev!);
          const prefix = hoisted.length > 0 ? `${hoisted.join(" ")} ` : "";
          edits.push({
            start: e.start,
            end: e.end,
            text: `${root!}.update((${param}) => { ${prefix}${targetBody} ${e.op} ${rhs}; })`,
          });
          ctx.count++;
          return;
        }
      }
    }
    rewriteExpr(ctx, e.target, shadowed, false, stmtStart, edits);
    rewriteExpr(ctx, e.value, shadowed, false, stmtStart, edits);
    return;
  }

  // 4. Member / index / call chain rooted at a Lock variable (`store.add(x)`, `items.length`).
  if (e.kind === "call" || e.kind === "member" || e.kind === "index") {
    const root = rootIdentName(e);
    if (root !== undefined) {
      const held = heldLockParam(ctx, root!, shadowed);
      if (held !== undefined) {
        let noHoist: string[] = [];
        const body = replaceRootInChain(
          ctx,
          e,
          root!,
          held!,
          shadowed,
          stmtStart,
          noHoist,
          false,
        );
        edits.push({ start: e.start, end: e.end, text: body });
        return;
      }
      const sv = activeStateVar(ctx, root!, shadowed);
      if (sv !== undefined && sv.kind === "lock") {
        if (
          containsDirectAwait({ of: "expr", node: e }) ||
          callsAsyncClassMethod(e, sv.className, ctx.classes)
        ) {
          markLockAcrossAwait(ctx, stmtStart);
          return;
        }
        const param = freshParam(e, root!, ctx.heldLocks);
        const prev = ctx.heldLocks.get(root!);
        ctx.heldLocks.set(root!, param);
        let hoisted: string[] = [];
        const body = replaceRootInChain(
          ctx,
          e,
          root!,
          param,
          shadowed,
          stmtStart,
          hoisted,
          true,
        );
        if (prev === undefined) ctx.heldLocks.delete(root!);
        else ctx.heldLocks.set(root!, prev!);
        const replacement =
          hoisted.length > 0
            ? asStmt
              ? `${root!}.update((${param}) => { ${hoisted.join(" ")} ${body}; })`
              : `${root!}.update((${param}) => { ${hoisted.join(" ")} return ${body}; })`
            : `${root!}.update((${param}) => ${body})`;
        edits.push({
          start: e.start,
          end: e.end,
          text: replacement,
        });
        ctx.count++;
        return;
      }
    }
  }

  // 5. Plain identifier read (`counter`, `ready`, `items`).
  if (e.kind === "ident") {
    const held = heldLockParam(ctx, e.name, shadowed);
    if (held !== undefined) {
      edits.push({ start: e.start, end: e.end, text: held! });
      return;
    }
    const sv = activeStateVar(ctx, e.name, shadowed);
    if (sv !== undefined) {
      if (sv.kind === "atomic_int" || sv.kind === "atomic_bool") {
        edits.push({
          start: e.start,
          end: e.end,
          text: `${e.name}.load()`,
        });
        ctx.count++;
        return;
      }
      if (sv.kind === "lock") {
        const param = e.name === "s" ? "v" : "s";
        const ret = sv.copyScalar ? param : `${param}.clone()`;
        edits.push({
          start: e.start,
          end: e.end,
          text: `${e.name}.update((${param}) => ${ret})`,
        });
        ctx.count++;
        return;
      }
    }
    return;
  }

  // 6. Object literals: handle shorthand properties `{ counter }` -> `{ counter: counter.load() }`.
  if (e.kind === "object") {
    for (const prop of e.props) {
      rewriteObjectProp(ctx, prop, shadowed, stmtStart, edits);
    }
    return;
  }

  // 7. Nested functions / arrows introduce parameter scopes.
  if (e.kind === "arrow") {
    let inner = cloneSet(shadowed);
    for (const p of e.params) {
      if (p.default !== undefined)
        rewriteExpr(ctx, p.default!, inner, false, p.start, edits);
      collectPatternNames(p.pattern, inner);
    }
    if (Array.isArray(e.body)) {
      rewriteBlock(ctx, e.body, inner, edits);
    } else {
      rewriteExpr(ctx, e.body, inner, false, e.body.start, edits);
    }
    return;
  }
  if (e.kind === "function") {
    let inner = cloneSet(shadowed);
    for (const p of e.params) {
      if (p.default !== undefined)
        rewriteExpr(ctx, p.default!, inner, false, p.start, edits);
      collectPatternNames(p.pattern, inner);
    }
    rewriteBlock(ctx, e.body, inner, edits);
    return;
  }

  // 8. Default: recurse into child expressions and statements.
  forEachChild({ of: "expr", node: e }, (c) => {
    if (c.of === "expr") {
      rewriteExpr(ctx, c.node, shadowed, false, stmtStart, edits);
    } else if (c.of === "stmt") {
      rewriteStmt(ctx, c.node, shadowed, edits);
    } else if (c.of === "stmts") {
      rewriteBlock(ctx, c.node, shadowed, edits);
    }
  });
}

function rewriteObjectProp(
  ctx: Mut<RewriteCtx>,
  prop: Ref<ObjectProp>,
  shadowed: Ref<Set<string>>,
  stmtStart: usize,
  edits: Mut<Edit[]>,
): void {
  switch (prop.kind) {
    case "shorthand": {
      const held = heldLockParam(ctx, prop.name, shadowed);
      if (held !== undefined) {
        edits.push({
          start: prop.start,
          end: prop.end,
          text: `${prop.name}: ${held!}`,
        });
        return;
      }
      const sv = activeStateVar(ctx, prop.name, shadowed);
      if (sv !== undefined) {
        if (sv.kind === "atomic_int" || sv.kind === "atomic_bool") {
          edits.push({
            start: prop.start,
            end: prop.end,
            text: `${prop.name}: ${prop.name}.load()`,
          });
          ctx.count++;
          return;
        }
        if (sv.kind === "lock") {
          const param = prop.name === "s" ? "v" : "s";
          const ret = sv.copyScalar ? param : `${param}.clone()`;
          edits.push({
            start: prop.start,
            end: prop.end,
            text: `${prop.name}: ${prop.name}.update((${param}) => ${ret})`,
          });
          ctx.count++;
          return;
        }
      }
      return;
    }
    case "property": {
      const key: Ref<PropertyName> = prop.key;
      if (typeof key !== "string")
        rewriteExpr(ctx, key, shadowed, false, stmtStart, edits);
      rewriteExpr(ctx, prop.value, shadowed, false, stmtStart, edits);
      return;
    }
    case "spread":
      rewriteExpr(ctx, prop.value, shadowed, false, stmtStart, edits);
      return;
    case "method":
    case "get":
    case "set": {
      const key: Ref<PropertyName> = prop.key;
      if (typeof key !== "string")
        rewriteExpr(ctx, key, shadowed, false, stmtStart, edits);
      let inner = cloneSet(shadowed);
      for (const p of prop.params) {
        if (p.default !== undefined)
          rewriteExpr(ctx, p.default!, inner, false, p.start, edits);
        collectPatternNames(p.pattern, inner);
      }
      rewriteBlock(ctx, prop.body, inner, edits);
      return;
    }
  }
}

function atomicAssignText(
  name: string,
  kind: StateKind,
  op: string,
  rhs: string,
  asStmt: boolean,
): string {
  if (op === "=") {
    if (asStmt) return `${name}.store(${rhs})`;
    return `(() => { const __v = ${rhs}; ${name}.store(__v); return __v; })()`;
  }
  if (kind === "atomic_int") {
    if (op === "+=") {
      return asStmt
        ? `${name}.add(${rhs})`
        : `(${name}.add(${rhs}) + (${rhs}))`;
    }
    if (op === "-=") {
      return asStmt
        ? `${name}.sub(${rhs})`
        : `(${name}.sub(${rhs}) - (${rhs}))`;
    }
    if (op === "&=" && asStmt) return `${name}.and(${rhs})`;
    if (op === "|=" && asStmt) return `${name}.or(${rhs})`;
    if (op === "^=" && asStmt) return `${name}.xor(${rhs})`;
  }
  const baseOp = op.slice(0, -1);
  return `${name}.store(${name}.load() ${baseOp} (${rhs}))`;
}

// Rewrites a member/index/call chain rooted at `rootName`, replacing the root identifier with
// `param` and recursively rewriting any nested arguments or index expressions. When `hoistSelf` is
// true, any call argument or index expression that references `rootName` is hoisted into `hoisted`
// so the outer call does not hold overlapping borrows of `param`.
function replaceRootInChain(
  ctx: Mut<RewriteCtx>,
  e: Ref<Expr>,
  rootName: string,
  param: string,
  shadowed: Ref<Set<string>>,
  stmtStart: usize,
  hoisted: Mut<string[]>,
  hoistSelf: boolean,
): string {
  let innerEdits: Edit[] = [];
  collectChainEdits(
    ctx,
    e,
    rootName,
    param,
    shadowed,
    stmtStart,
    innerEdits,
    hoisted,
    hoistSelf,
  );
  return applied(ctx.src, e.start, e.end, innerEdits);
}

function collectChainEdits(
  ctx: Mut<RewriteCtx>,
  e: Ref<Expr>,
  rootName: string,
  param: string,
  shadowed: Ref<Set<string>>,
  stmtStart: usize,
  edits: Mut<Edit[]>,
  hoisted: Mut<string[]>,
  hoistSelf: boolean,
): void {
  if (e.kind === "ident" && e.name === rootName) {
    edits.push({ start: e.start, end: e.end, text: param });
    return;
  }
  if (e.kind === "member") {
    collectChainEdits(
      ctx,
      e.object,
      rootName,
      param,
      shadowed,
      stmtStart,
      edits,
      hoisted,
      hoistSelf,
    );
    return;
  }
  if (e.kind === "index") {
    collectChainEdits(
      ctx,
      e.object,
      rootName,
      param,
      shadowed,
      stmtStart,
      edits,
      hoisted,
      hoistSelf,
    );
    if (hoistSelf && exprRefsIdent(e.index, rootName, shadowed)) {
      const idxText = rewriteSubExpr(ctx, e.index, shadowed, stmtStart);
      const tmp = `__a${hoisted.length}`;
      hoisted.push(`const ${tmp} = ${idxText};`);
      edits.push({ start: e.index.start, end: e.index.end, text: tmp });
    } else {
      rewriteExpr(ctx, e.index, shadowed, false, stmtStart, edits);
    }
    return;
  }
  if (e.kind === "call") {
    collectChainEdits(
      ctx,
      e.callee,
      rootName,
      param,
      shadowed,
      stmtStart,
      edits,
      hoisted,
      hoistSelf,
    );
    for (const a of e.args) {
      if (hoistSelf && exprRefsIdent(a, rootName, shadowed)) {
        const argText = rewriteSubExpr(ctx, a, shadowed, stmtStart);
        const tmp = `__a${hoisted.length}`;
        hoisted.push(`const ${tmp} = ${argText};`);
        edits.push({ start: a.start, end: a.end, text: tmp });
      } else {
        rewriteExpr(ctx, a, shadowed, false, stmtStart, edits);
      }
    }
    return;
  }
  if (e.kind === "nonNull") {
    collectChainEdits(
      ctx,
      e.expr,
      rootName,
      param,
      shadowed,
      stmtStart,
      edits,
      hoisted,
      hoistSelf,
    );
    return;
  }
}

function exprRefsIdent(
  e: Ref<Expr>,
  name: string,
  shadowed: Ref<Set<string>>,
): boolean {
  if (shadowed.has(name)) return false;
  if (e.kind === "ident") return e.name === name;
  if (e.kind === "arrow") {
    let inner = cloneSet(shadowed);
    for (const p of e.params) {
      if (p.default !== undefined && exprRefsIdent(p.default!, name, inner))
        return true;
      collectPatternNames(p.pattern, inner);
    }
    if (inner.has(name)) return false;
    if (Array.isArray(e.body)) {
      for (const st of e.body) {
        if (nodeRefsIdent({ of: "stmt", node: st }, name)) return true;
      }
      return false;
    }
    return exprRefsIdent(e.body, name, inner);
  }
  if (e.kind === "function") {
    let inner = cloneSet(shadowed);
    for (const p of e.params) {
      if (p.default !== undefined && exprRefsIdent(p.default!, name, inner))
        return true;
      collectPatternNames(p.pattern, inner);
    }
    if (inner.has(name)) return false;
    for (const st of e.body) {
      if (nodeRefsIdent({ of: "stmt", node: st }, name)) return true;
    }
    return false;
  }
  let found = false;
  forEachChild({ of: "expr", node: e }, (c) => {
    if (found) return;
    if (c.of === "expr") {
      if (exprRefsIdent(c.node, name, shadowed)) found = true;
    } else if (nodeRefsIdent(c, name)) {
      found = true;
    }
  });
  return found;
}

function nodeRefsIdent(n: AnyNode, name: string): boolean {
  if (n.of === "expr" && n.node.kind === "ident" && n.node.name === name) {
    return true;
  }
  let found = false;
  forEachChild(n, (c) => {
    if (!found && nodeRefsIdent(c, name)) found = true;
  });
  return found;
}

function callsAsyncClassMethod(
  e: Ref<Expr>,
  className: string,
  classes: Ref<Map<string, ClassInfo>>,
): boolean {
  if (className === "") return false;
  const info = classes.get(className);
  if (info === undefined || info.asyncMethods.size === 0) return false;
  if (e.kind === "call" && e.callee.kind === "member") {
    if (info.asyncMethods.has(e.callee.name)) return true;
  }
  return false;
}

function containsDirectAwait(n: AnyNode): boolean {
  if (n.of === "expr") {
    const e: Ref<Expr> = n.node;
    if (e.kind === "unary" && e.op === "await") return true;
    // Do not cross into nested function or arrow boundaries.
    if (e.kind === "arrow" || e.kind === "function") return false;
  }
  let found = false;
  forEachChild(n, (c) => {
    if (!found && containsDirectAwait(c)) found = true;
  });
  return found;
}

function freshParam(
  e: Ref<Expr>,
  rootName: string,
  heldLocks: Ref<Map<string, string>>,
): string {
  let used = new Set<string>();
  used.add(rootName);
  for (const [, p] of heldLocks) used.add(p);
  collectIdents({ of: "expr", node: e }, used);
  if (!used.has("s")) return "s";
  if (!used.has("v")) return "v";
  if (!used.has("state")) return "state";
  let n: usize = 0;
  while (used.has(`__s${n}`)) n++;
  return `__s${n}`;
}

function collectIdents(n: AnyNode, out: Mut<Set<string>>): void {
  if (n.of === "expr" && n.node.kind === "ident") out.add(n.node.name);
  forEachChild(n, (c) => collectIdents(c, out));
}

function collectPatternNames(p: Ref<Pattern>, out: Mut<Set<string>>): void {
  switch (p.kind) {
    case "ident":
      out.add(p.name);
      return;
    case "object":
      for (const prop of p.props) collectPatternNames(prop.value, out);
      if (p.rest !== undefined) collectPatternNames(p.rest!, out);
      return;
    case "array":
      for (const el of p.elements)
        if (el !== undefined) collectPatternNames(el!, out);
      if (p.rest !== undefined) collectPatternNames(p.rest!, out);
      return;
    case "default":
      collectPatternNames(p.target, out);
      return;
    case "typed":
      collectPatternNames(p.target, out);
      return;
    case "at":
      collectPatternNames(p.target, out);
      collectPatternNames(p.pattern, out);
      return;
    default:
      return;
  }
}

function cloneSet(s: Ref<Set<string>>): Set<string> {
  let out = new Set<string>();
  for (const x of s) out.add(x);
  return out;
}
