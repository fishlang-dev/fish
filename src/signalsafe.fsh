import {
  bodyOf,
  statementsOf,
  type Body,
  type Instance,
  type InstanceId,
  type LocalId,
} from "./arenas.fsh";
import type { Tables } from "./compilation.fsh";
import { bodyWritten, integerMethod } from "./context.fsh";
import { catalogued, type CompileError } from "./diag.fsh";
import { proveSignalSafePanicFree } from "./nopanic.fsh";
import type { Expr, ObjectProp, Pattern, Span, Stmt } from "./parser.fsh";
import { isInteger, isNumeric, TypeSet, type Type } from "./typing.fsh";

// Checked async-signal-safe static analysis for `@signalSafe` functions and methods.
//
// Inside a `@signalSafe` body:
// - No async/generator frames, no `@budget` hooks, no `throw`/`try`/`catch`/`finally`.
// - No heap allocations (`new` of heap types, dynamic array literals, string concatenation,
//   template literals with interpolation, bigint ops, closures, `copyFrom`, `shared`).
// - No owning or dropping values whose type frees heap memory or acquires locks.
// - No locks (`Lock`, `RwLock`), channels/groups/signals, or task spawning (`spawn`).
// - Transitive callee safety: every called Fish function/method must be marked `@signalSafe`,
//   and every called `declare function` must be on the POSIX async-signal-safe allowlist or
//   explicitly marked `@signalSafe declare function`.
// - Panic-freedom: proven using `nopanic.fsh`'s integer-range and bounds-check prover extended
//   for pointer intrinsics, `Atomic` operations, `@signalSafe` callees, and safe syscalls.

// Standard POSIX.1-2008 / POSIX.1-2024 async-signal-safe C functions, plus platform errno
// accessors (`__error` on macOS/BSD, `__errno_location` on Linux/glibc) and `close_range`.
const POSIX_SIGNAL_SAFE = new Set([
  "_Exit",
  "_exit",
  "abort",
  "accept",
  "access",
  "aio_error",
  "aio_return",
  "aio_suspend",
  "alarm",
  "bind",
  "cfgetispeed",
  "cfgetospeed",
  "cfsetispeed",
  "cfsetospeed",
  "chdir",
  "chmod",
  "chown",
  "clock_gettime",
  "close",
  "close_range",
  "connect",
  "creat",
  "dup",
  "dup2",
  "execl",
  "execle",
  "execv",
  "execve",
  "faccessat",
  "fchdir",
  "fchmod",
  "fchmodat",
  "fchown",
  "fchownat",
  "fcntl",
  "fdatasync",
  "fexecve",
  "fork",
  "fstat",
  "fstatat",
  "fsync",
  "ftruncate",
  "futimens",
  "getegid",
  "geteuid",
  "getgid",
  "getgroups",
  "getpeername",
  "getpgrp",
  "getpid",
  "getppid",
  "getsockname",
  "getsockopt",
  "getuid",
  "kill",
  "link",
  "linkat",
  "listen",
  "lseek",
  "lstat",
  "mkdir",
  "mkdirat",
  "mkfifo",
  "mkfifoat",
  "mknod",
  "mknodat",
  "open",
  "openat",
  "pause",
  "pipe",
  "poll",
  "posix_trace_event",
  "pselect",
  "pthread_kill",
  "pthread_self",
  "pthread_sigmask",
  "raise",
  "read",
  "readlink",
  "readlinkat",
  "recv",
  "recvfrom",
  "recvmsg",
  "rename",
  "renameat",
  "rmdir",
  "select",
  "sem_post",
  "send",
  "sendmsg",
  "sendto",
  "setgid",
  "setpgid",
  "setsid",
  "setsockopt",
  "setuid",
  "shutdown",
  "sigaction",
  "sigaddset",
  "sigdelset",
  "sigemptyset",
  "sigfillset",
  "sigismember",
  "siglongjmp",
  "signal",
  "sigpause",
  "sigpending",
  "sigprocmask",
  "sigqueue",
  "sigset",
  "sigsuspend",
  "sleep",
  "sockatmark",
  "socket",
  "socketpair",
  "stat",
  "symlink",
  "symlinkat",
  "tcdrain",
  "tcflow",
  "tcflush",
  "tcgetattr",
  "tcgetpgrp",
  "tcsendbreak",
  "tcsetattr",
  "tcsetpgrp",
  "time",
  "timer_getoverrun",
  "timer_gettime",
  "timer_settime",
  "times",
  "umask",
  "uname",
  "unlink",
  "unlinkat",
  "utime",
  "utimensat",
  "utimes",
  "wait",
  "waitpid",
  "write",
  "__error",
  "__errno_location",
]);

type SsState = {
  id: InstanceId;
  name: string;
  refusal: CompileError | undefined;
};

// Checks every compiled `@signalSafe` instance, throwing at the first violation.
/** @throws {CompileError} */
export function checkSignalSafe(
  tables: Ref<Tables>,
  compiled: Ref<InstanceId[]>,
): void {
  let first: CompileError | undefined = undefined;
  for (const id of compiled) {
    const inst = tables.arenas.instanceOf(id);
    const body = bodyOf(tables.arenas, inst);
    if (body.signalSafe !== true || body.foreign === true) continue;
    const err = checkInstance(tables, id);
    if (err !== undefined && (first === undefined || err.start < first!.start))
      first = err;
  }
  if (first !== undefined) throw first!;
}

function refuse(
  st: Mut<SsState>,
  at: Ref<Span>,
  key: string,
  extra: string[] = [],
): void {
  if (st.refusal !== undefined && st.refusal!.start <= at.start) return;
  st.refusal = catalogued("E0611", key, [st.name, ...extra], at.start, at.end);
}

function checkInstance(
  tables: Ref<Tables>,
  id: InstanceId,
): CompileError | undefined {
  const inst = tables.arenas.instanceOf(id);
  const body = bodyOf(tables.arenas, inst);
  const bodySpan: Span = { start: body.start, end: body.end };
  let st: SsState = {
    id,
    name: bodyWritten(body),
    refusal: undefined,
  };
  if (body.async === true || body.generator === true) {
    refuse(
      st,
      bodySpan,
      "ss.async",
      [body.async === true ? "async" : "generator"],
    );
    return st.refusal;
  }
  if (body.budget !== undefined) {
    refuse(st, bodySpan, "ss.budget");
    return st.refusal;
  }
  if (body.throws !== undefined) {
    refuse(st, bodySpan, "ss.exception", ["throws"]);
    return st.refusal;
  }
  // Owned parameters and owned `this` must not require heap-freeing or locking drops.
  if (body.self !== undefined && body.self!.owned === true) {
    const selfType = body.self!.type;
    if (needsHeapDrop(tables, selfType))
      refuse(st, bodySpan, "ss.drop", ["this", tables.typing.show(selfType)]);
  }
  for (const param of body.params) {
    const local = inst.locals.getById(param.id);
    if (local !== undefined)
      checkOwnedLocal(tables, st, local, {
        start: param.start,
        end: param.end,
      });
    checkPatternLocals(tables, st, param.pattern);
  }
  if (inst.captures !== undefined) {
    for (const alias of inst.captures.keys())
      checkOwnedLocal(tables, st, alias, bodySpan);
  }
  const stmts = statementsOf(tables.arenas, inst);
  checkStmts(tables, st, stmts);
  if (st.refusal !== undefined) return st.refusal;

  // Reuse `@noPanic`'s range and bounds prover to forbid all panic paths.
  const panicErr = proveSignalSafePanicFree(tables, id);
  if (panicErr !== undefined) {
    const marker = "may panic here: ";
    const idx = panicErr.message.indexOf(marker);
    const reason =
      idx >= 0
        ? panicErr.message.slice(idx + (marker.length as i64))
        : panicErr.message;
    return catalogued(
      "E0611",
      "ss.panic",
      [st.name, reason],
      panicErr.start,
      panicErr.end,
    );
  }
  return undefined;
}

function checkOwnedLocal(
  tables: Ref<Tables>,
  st: Mut<SsState>,
  local: LocalId,
  at: Ref<Span>,
): void {
  const info = tables.arenas.localOf(local);
  if (needsHeapDrop(tables, info.type))
    refuse(st, at, "ss.drop", [info.name, tables.typing.show(info.type)]);
}

function checkPatternLocals(
  tables: Ref<Tables>,
  st: Mut<SsState>,
  p: Ref<Pattern>,
): void {
  const inst = tables.arenas.instanceOf(st.id);
  switch (p.kind) {
    case "ident": {
      const local = inst.locals.getById(p.id);
      if (local !== undefined)
        checkOwnedLocal(tables, st, local, { start: p.start, end: p.end });
      return;
    }
    case "array": {
      for (const item of p.elements)
        if (item !== undefined) checkPatternLocals(tables, st, item);
      if (p.rest !== undefined) checkPatternLocals(tables, st, p.rest);
      return;
    }
    case "object": {
      for (const prop of p.props) checkPatternLocals(tables, st, prop.value);
      if (p.rest !== undefined) checkPatternLocals(tables, st, p.rest);
      return;
    }
    case "default": {
      checkExpr(tables, st, p.value);
      checkPatternLocals(tables, st, p.target);
      return;
    }
    default:
      return;
  }
}

// Checks target bindings overwritten by a destructuring assignment so overwriting a `Mut<T>`
// holding a heap-dropping type is refused even though the binding itself is a reference.
function checkAssignPattern(
  tables: Ref<Tables>,
  st: Mut<SsState>,
  p: Ref<Pattern>,
): void {
  const inst = tables.arenas.instanceOf(st.id);
  switch (p.kind) {
    case "ident": {
      const local = inst.locals.getById(p.id);
      if (local !== undefined) {
        const bareTarget = bareType(tables, tables.arenas.localOf(local).type);
        if (needsHeapDrop(tables, bareTarget))
          refuse(st, { start: p.start, end: p.end }, "ss.dropValue", [
            tables.typing.show(bareTarget),
          ]);
      }
      return;
    }
    case "array": {
      for (const item of p.elements)
        if (item !== undefined) checkAssignPattern(tables, st, item);
      if (p.rest !== undefined) checkAssignPattern(tables, st, p.rest);
      return;
    }
    case "object": {
      for (const prop of p.props) checkAssignPattern(tables, st, prop.value);
      if (p.rest !== undefined) checkAssignPattern(tables, st, p.rest);
      return;
    }
    case "default":
      checkAssignPattern(tables, st, p.target);
      return;
    default:
      return;
  }
}

function checkStmts(
  tables: Ref<Tables>,
  st: Mut<SsState>,
  list: Ref<Stmt[]>,
): void {
  for (const s of list) checkStmt(tables, st, s);
}

function checkStmt(tables: Ref<Tables>, st: Mut<SsState>, s: Ref<Stmt>): void {
  const inst = tables.arenas.instanceOf(st.id);
  switch (s.kind) {
    case "expr": {
      checkExpr(tables, st, s.expr);
      const t = inst.types.get(s.expr);
      if (
        t !== undefined &&
        s.expr.kind !== "string" &&
        needsHeapDrop(tables, t!)
      )
        refuse(st, { start: s.expr.start, end: s.expr.end }, "ss.dropValue", [
          tables.typing.show(t!),
        ]);
      return;
    }
    case "let": {
      const local = inst.locals.get(s);
      if (local !== undefined)
        checkOwnedLocal(tables, st, local, { start: s.start, end: s.end });
      for (const d of s.declarations) {
        if (d.init !== undefined) checkExpr(tables, st, d.init);
        checkPatternLocals(tables, st, d.target);
      }
      return;
    }
    case "return":
      if (s.value !== undefined) checkExpr(tables, st, s.value);
      return;
    case "throw":
      refuse(st, { start: s.start, end: s.end }, "ss.exception", ["throw"]);
      return;
    case "try":
      refuse(st, { start: s.start, end: s.end }, "ss.exception", ["try"]);
      return;
    case "if":
      checkExpr(tables, st, s.cond);
      checkStmts(tables, st, s.then);
      if (s.else !== undefined) checkStmts(tables, st, s.else);
      return;
    case "while":
    case "doWhile":
      checkExpr(tables, st, s.cond);
      checkStmts(tables, st, s.body);
      return;
    case "for":
      if (s.init !== undefined) checkStmt(tables, st, s.init);
      if (s.test !== undefined) checkExpr(tables, st, s.test);
      if (s.update !== undefined) checkExpr(tables, st, s.update);
      checkStmts(tables, st, s.body);
      return;
    case "forOf":
    case "forIn": {
      checkExpr(tables, st, s.right);
      if (s.left.kind === "let") {
        const local = inst.locals.get(s.left);
        if (local !== undefined)
          checkOwnedLocal(tables, st, local, {
            start: s.left.start,
            end: s.left.end,
          });
        for (const d of s.left.declarations)
          checkPatternLocals(tables, st, d.target);
      } else {
        const local = inst.locals.getById(s.left.id);
        if (local !== undefined)
          checkOwnedLocal(tables, st, local, {
            start: s.left.start,
            end: s.left.end,
          });
        checkPatternLocals(tables, st, s.left as Pattern);
      }
      checkStmts(tables, st, s.body);
      return;
    }
    case "switch":
      checkExpr(tables, st, s.discriminant);
      for (const c of s.cases) {
        if (c.test !== undefined) checkExpr(tables, st, c.test);
        checkStmts(tables, st, c.body);
      }
      return;
    case "labeled":
      checkStmt(tables, st, s.body);
      return;
    case "block":
    case "unsafe":
    case "comptime":
      checkStmts(tables, st, s.body);
      return;
    default:
      return;
  }
}

function checkProp(
  tables: Ref<Tables>,
  st: Mut<SsState>,
  p: Ref<ObjectProp>,
): void {
  if (p.kind === "property") {
    if (typeof p.key !== "string") checkExpr(tables, st, p.key);
    checkExpr(tables, st, p.value);
  } else if (p.kind === "spread") {
    checkExpr(tables, st, p.value);
  }
}

function checkExpr(tables: Ref<Tables>, st: Mut<SsState>, e: Ref<Expr>): void {
  const inst = tables.arenas.instanceOf(st.id);
  const at: Span = { start: e.start, end: e.end };
  switch (e.kind) {
    case "int":
    case "float":
    case "bool":
    case "null":
    case "this":
    case "string":
      return;
    case "bigint":
      refuse(st, at, "ss.alloc", ["bigint literal"]);
      return;
    case "ident": {
      const read = inst.calls.get(e);
      if (read !== undefined) {
        const b = bodyOf(tables.arenas, tables.arenas.instanceOf(read));
        if (b.comptime === undefined && b.name.startsWith("lazy "))
          refuse(st, at, "ss.lazy", [b.name.slice(5)]);
      }
      return;
    }
    case "template":
      if (e.exprs.length > 0)
        refuse(st, at, "ss.alloc", ["template literal"]);
      for (const x of e.exprs) checkExpr(tables, st, x);
      return;
    case "tagged":
      refuse(st, at, "ss.alloc", ["tagged template"]);
      return;
    case "spread":
      checkExpr(tables, st, e.value);
      return;
    case "array": {
      const t = inst.types.get(e);
      const isFixed =
        t !== undefined &&
        typeof t !== "string" &&
        tables.typing.recRef(t!).kind === "fixed";
      if (!isFixed) {
        refuse(st, at, "ss.alloc", ["array literal"]);
      } else if (t !== undefined && needsHeapDrop(tables, t!)) {
        refuse(st, at, "ss.dropValue", [tables.typing.show(t!)]);
      }
      for (const x of e.elements)
        if (x !== undefined) checkExpr(tables, st, x);
      return;
    }
    case "object": {
      const t = inst.types.get(e);
      if (t !== undefined && needsHeapDrop(tables, t!))
        refuse(st, at, "ss.dropValue", [tables.typing.show(t!)]);
      for (const p of e.props) checkProp(tables, st, p);
      return;
    }
    case "member": {
      checkExpr(tables, st, e.object);
      const getter = inst.calls.get(e);
      if (getter !== undefined) {
        checkCallee(tables, st, getter, at);
        const resType = inst.types.get(e);
        if (resType !== undefined && needsHeapDrop(tables, resType!))
          refuse(st, at, "ss.dropValue", [tables.typing.show(resType!)]);
      }
      return;
    }
    case "index":
      checkExpr(tables, st, e.object);
      checkExpr(tables, st, e.index);
      return;
    case "unary": {
      if (e.op === "await") {
        refuse(st, at, "ss.async", ["await"]);
        return;
      }
      checkExpr(tables, st, e.operand);
      if (inst.types.get(e) === "bigint")
        refuse(st, at, "ss.alloc", ["bigint operation"]);
      return;
    }
    case "update": {
      checkExpr(tables, st, e.operand);
      if (inst.types.get(e) === "bigint")
        refuse(st, at, "ss.alloc", ["bigint operation"]);
      return;
    }
    case "binary": {
      checkExpr(tables, st, e.left);
      checkExpr(tables, st, e.right);
      const resType = inst.types.get(e);
      if (e.op === "+" && resType === "string")
        refuse(st, at, "ss.alloc", ["string concatenation"]);
      if (resType === "bigint")
        refuse(st, at, "ss.alloc", ["bigint operation"]);
      return;
    }
    case "conditional":
      checkExpr(tables, st, e.cond);
      checkExpr(tables, st, e.then);
      checkExpr(tables, st, e.else);
      return;
    case "assign": {
      checkExpr(tables, st, e.target);
      checkExpr(tables, st, e.value);
      const setter = inst.calls.get(e);
      if (setter !== undefined) checkCallee(tables, st, setter, at);
      const targetType = inst.types.get(e.target);
      if (targetType !== undefined) {
        const bareTarget = bareType(tables, targetType!);
        if (needsHeapDrop(tables, bareTarget))
          refuse(st, at, "ss.dropValue", [tables.typing.show(bareTarget)]);
      }
      const resType = inst.types.get(e);
      if (e.op === "+=" && resType === "string")
        refuse(st, at, "ss.alloc", ["string concatenation"]);
      if (resType === "bigint")
        refuse(st, at, "ss.alloc", ["bigint operation"]);
      return;
    }
    case "destructure":
      checkExpr(tables, st, e.value);
      checkPatternLocals(tables, st, e.pattern);
      checkAssignPattern(tables, st, e.pattern);
      return;
    case "match":
      checkExpr(tables, st, e.subject);
      for (const arm of e.arms) {
        checkPatternLocals(tables, st, arm.pattern);
        if (arm.guard !== undefined) checkExpr(tables, st, arm.guard);
        if (arm.body.kind === "block") checkStmt(tables, st, arm.body);
        else checkExpr(tables, st, arm.body);
      }
      return;
    case "throw":
      refuse(st, at, "ss.exception", ["throw"]);
      return;
    case "yield":
      refuse(st, at, "ss.async", ["yield"]);
      return;
    case "arrow":
    case "function":
      refuse(st, at, "ss.closure");
      return;
    case "instantiation":
    case "nonNull":
    case "unsafe":
    case "as":
    case "satisfies":
    case "assertion":
    case "matches":
      checkExpr(tables, st, e.expr);
      return;
    case "matchesPattern":
      checkExpr(tables, st, e.expr);
      checkPatternLocals(tables, st, e.pattern);
      return;
    case "pipe":
      checkExpr(tables, st, e.value);
      checkExpr(tables, st, e.body);
      return;
    case "sequence":
      for (const x of e.exprs) checkExpr(tables, st, x);
      return;
    case "new":
      checkNew(tables, st, e);
      return;
    case "call":
      checkCall(tables, st, e);
      return;
    default:
      return;
  }
}

function checkNew(
  tables: Ref<Tables>,
  st: Mut<SsState>,
  e: Ref<Extract<Expr, { kind: "new" }>>,
): void {
  const inst = tables.arenas.instanceOf(st.id);
  const at: Span = { start: e.start, end: e.end };
  if (e.args !== undefined) {
    for (const a of e.args) checkExpr(tables, st, a);
  }
  const t = inst.types.get(e);
  if (t !== undefined && typeof t !== "string") {
    const r = tables.typing.recRef(t);
    if (r.kind === "interior") {
      if (r.which === "Atomic") return;
      if (r.which === "Lock" || r.which === "RwLock") {
        refuse(st, at, "ss.lock", [r.which]);
        return;
      }
    }
    if (r.kind === "block") {
      refuse(st, at, "ss.lock", [r.which]);
      return;
    }
    if (r.kind === "array" || r.kind === "map" || r.kind === "shared") {
      refuse(st, at, "ss.alloc", [`new ${tables.typing.show(t)}`]);
      return;
    }
  }
  const ctor = inst.calls.get(e);
  if (ctor !== undefined) checkCallee(tables, st, ctor, at);
  if (t !== undefined && needsHeapDrop(tables, t!))
    refuse(st, at, "ss.dropValue", [tables.typing.show(t!)]);
}

function checkCall(
  tables: Ref<Tables>,
  st: Mut<SsState>,
  e: Ref<Extract<Expr, { kind: "call" }>>,
): void {
  const inst = tables.arenas.instanceOf(st.id);
  const at: Span = { start: e.start, end: e.end };
  if (e.callee.kind === "member") checkExpr(tables, st, e.callee.object);
  else checkExpr(tables, st, e.callee);
  for (const a of e.args) checkExpr(tables, st, a);

  // Check receiver for locks, channels, atomics, raw pointers, and integer methods.
  const resType = inst.types.get(e);
  if (resType !== undefined && needsHeapDrop(tables, resType!))
    refuse(st, at, "ss.dropValue", [tables.typing.show(resType!)]);
  if (e.callee.kind === "member") {
    const recType = inst.types.get(e.callee.object);
    if (recType !== undefined) {
      const bareRec = bareType(tables, recType);
      if (typeof bareRec !== "string") {
        const r = tables.typing.recRef(bareRec);
        if (r.kind === "interior") {
          if (r.which === "Lock" || r.which === "RwLock") {
            refuse(st, at, "ss.lock", [`${r.which}.${e.callee.name}`]);
            return;
          }
          if (r.which === "Atomic") return;
        }
        if (r.kind === "block") {
          refuse(st, at, "ss.lock", [`${r.which}.${e.callee.name}`]);
          return;
        }
        if (r.kind === "pointer") return;
      }
      if (
        isInteger(bareRec) &&
        integerMethod(e.callee.name) !== undefined &&
        inst.calls.get(e) === undefined
      )
        return;
    }
  }

  // Bit and SIMD intrinsics are register-only and async-signal-safe.
  if (tables.bitCalls.has(e) || tables.simdCalls.has(e)) return;

  const target = inst.calls.get(e);
  if (target !== undefined) {
    checkCallee(tables, st, target, at);
    return;
  }

  // Built-in free functions and intrinsics without a resolved body instance.
  if (tables.asserts.has(e)) return; // Checked by nopanic prover.
  if (e.callee.kind === "ident" && inst.locals.get(e.callee) === undefined) {
    const name = e.callee.name;
    if (
      name === "ptrOf" ||
      name === "mutPtrOf" ||
      name === "nullPtr" ||
      name === "uninitialized"
    )
      return;
    if (
      name === "copyFrom" ||
      name === "uninitializedArray" ||
      name === "shared"
    ) {
      refuse(st, at, "ss.alloc", [name]);
      return;
    }
    if (name === "spawn") {
      refuse(st, at, "ss.lock", ["spawn"]);
      return;
    }
    if (name === "panic") {
      refuse(st, at, "ss.panic", ["explicit panic()"]);
      return;
    }
    refuse(st, at, "ss.builtin", [name]);
    return;
  }
  if (
    e.callee.kind === "member" &&
    e.callee.object.kind === "ident" &&
    e.callee.object.name === "Math" &&
    (e.callee.name === "min" || e.callee.name === "max") &&
    inst.locals.get(e.callee.object) === undefined
  )
    return;

  // Indirect call through a closure, function value, or Dyn interface method.
  const calleeType = inst.types.get(e.callee);
  if (calleeType !== undefined) {
    const bareCallee = bareType(tables, calleeType);
    if (typeof bareCallee !== "string") {
      const r = tables.typing.recRef(bareCallee);
      if (r.kind === "closure" || r.kind === "function" || r.kind === "dyn") {
        refuse(st, at, "ss.closure");
        return;
      }
    }
  }
  refuse(st, at, "ss.builtin", [
    e.callee.kind === "member"
      ? e.callee.name
      : e.callee.kind === "ident"
        ? e.callee.name
        : "this call",
  ]);
}

function checkCallee(
  tables: Ref<Tables>,
  st: Mut<SsState>,
  target: InstanceId,
  at: Ref<Span>,
): void {
  const calleeInst = tables.arenas.instanceOf(target);
  const b = bodyOf(tables.arenas, calleeInst);
  if (b.foreign === true) {
    if (b.signalSafe === true || isPosixSignalSafe(b)) return;
    const name = bodyWritten(b);
    const chain = `${st.name} -> ${name}`;
    refuse(st, at, "ss.foreign", [name, chain]);
    return;
  }
  if (b.signalSafe === true) return;
  const name = bodyWritten(b);
  const chain = traceUnsafeChain(tables, target, [st.name]);
  refuse(st, at, "ss.callee", [name, chain.join(" -> ")]);
}

function isPosixSignalSafe(b: Ref<Body>): boolean {
  const sym = typeof b.declared === "string" ? b.declared : b.name;
  return POSIX_SIGNAL_SAFE.has(sym);
}

// Walks the call graph from an unmarked callee to produce a representative call chain
// (e.g. `handler -> helper -> malloc`) for the diagnostic message.
function traceUnsafeChain(
  tables: Ref<Tables>,
  start: InstanceId,
  prefix: Ref<string[]>,
): string[] {
  let visited = new Set<InstanceId>();
  let chain: string[] = [...prefix];
  let cur: InstanceId | undefined = start;
  let steps: usize = 0;
  while (cur !== undefined && steps < 8) {
    if (visited.has(cur)) break;
    visited.add(cur);
    const inst = tables.arenas.instanceOf(cur);
    const b = bodyOf(tables.arenas, inst);
    chain.push(bodyWritten(b));
    if (b.foreign === true) break;
    let next: InstanceId | undefined = undefined;
    for (const at of inst.calls.ids()) {
      const sub = inst.calls.getById(at);
      if (sub === undefined || visited.has(sub)) continue;
      const subBody = bodyOf(tables.arenas, tables.arenas.instanceOf(sub));
      if (subBody.foreign === true) {
        if (subBody.signalSafe !== true && !isPosixSignalSafe(subBody)) {
          next = sub;
          break;
        }
        continue;
      }
      if (subBody.signalSafe !== true) {
        next = sub;
        break;
      }
    }
    cur = next;
    steps++;
  }
  return chain;
}

function bareType(tables: Ref<Tables>, t: Type): Type {
  if (typeof t === "string") return t;
  const r = tables.typing.recRef(t);
  if (r.kind === "ref") return bareType(tables, r.to);
  if (r.kind === "brand") return bareType(tables, r.base);
  if (r.kind === "recursive") return bareType(tables, r.of);
  return t;
}

// Whether owning a value of type `t` requires a heap-freeing or locking drop when it leaves scope.
function needsHeapDrop(tables: Ref<Tables>, t: Type): boolean {
  let seen = new TypeSet<Type>();
  return needsHeapDropSeen(tables, t, seen);
}

function needsHeapDropSeen(
  tables: Ref<Tables>,
  t: Type,
  seen: Mut<TypeSet<Type>>,
): boolean {
  if (typeof t === "string") {
    if (
      isNumeric(t) ||
      t === "boolean" ||
      t === "void" ||
      t === "never" ||
      t === "null" ||
      t === "symbol"
    )
      return false;
    return true;
  }
  if (tables.typing.simd(t) !== undefined) return false;
  if (seen.has(t)) return false;
  seen.add(t);
  const r = tables.typing.recRef(t);
  switch (r.kind) {
    case "ref":
    case "pointer":
    case "function":
    case "regex":
      return false;
    case "literal":
      return typeof r.value === "string" || typeof r.value === "bigint";
    case "fixed":
      return needsHeapDropSeen(tables, r.element, seen);
    case "brand":
      return needsHeapDropSeen(tables, r.base, seen);
    case "union":
      return r.members.some((m) => needsHeapDropSeen(tables, m, seen));
    case "object":
    case "variant":
      return r.fields.some((f) => needsHeapDropSeen(tables, f.type, seen));
    case "interior":
      if (r.which === "Atomic") return false;
      if (r.which === "Cell") return needsHeapDropSeen(tables, r.of, seen);
      return true;
    case "class":
      if (r.disposes === true || r.rust !== undefined) return true;
      if (r.base !== undefined && needsHeapDropSeen(tables, r.base, seen))
        return true;
      return r.fields.some((f) => needsHeapDropSeen(tables, f.type, seen));
    default:
      return true;
  }
}
