import { alwaysThrows } from "./flow.fsh";
import { soaElementClass } from "./soa.fsh";
import { inherited, instantiated, selfTyped } from "./classes.fsh";
import { catalogued, CompileError, named } from "./diag.fsh";
import { STD_BASE } from "./std.fsh";
import { stdModuleAt } from "./program.fsh";
import type {
  Declarator,
  Expr,
  Param,
  Pattern,
  Span,
  Stmt,
} from "./parser.fsh";
import {
  budgetMark,
  hasConstantTimeMark,
  hasSignalSafeMark,
  hasNoAllocMark,
  markNote,
} from "./parser.fsh";
import { extractContracts } from "./contracts.fsh";
import { bindings } from "./match.fsh";
import { holdsNode, holdsPause, nextId, nodeIdOf } from "./nodes.fsh";
import {
  cloneDeclarator,
  cloneExpr,
  cloneParam,
  clonePattern,
  cloneStmt,
  cloneTypeNode,
} from "./rebuild.fsh";
import {
  caseKey,
  covered,
  either,
  isPath,
  meet,
  type Facts,
} from "./narrow.fsh";
import {
  declareAs,
  argumentLiterals,
  comparable,
  numberMembers,
  objectsMeet,
  noNumber,
} from "./unions.fsh";
import { unsatisfied } from "./interfaces.fsh";
import { Registry } from "./registry.fsh";
import {
  ASYNC_DISPOSE,
  DISPOSE,
  LIVE,
  ANY_REGEX,
  type UnionType,
  type ObjectType,
  YIELD_NOW,
  type FutureType,
  type GeneratorType,
  type InterfaceType,
  isInteger,
  isNumeric,
  type RefType,
  type ClassType,
  type Type,
} from "./typing.fsh";
import { unsupported, unsupportedDeclaration } from "./unsupported.fsh";
import { needsDrop } from "./places.fsh";
import { numberKey } from "./keys.fsh";
import { Expressions } from "./values.fsh";
import { type Arenas, type BodyId, type LocalId } from "./arenas.fsh";
import {
  actsOnPlace,
  holdsWrapper,
  stringLike,
  notIterable,
  kindOf,
  recOf,
  isClassType,
  isRefType,
  isText,
  type Standing,
} from "./context.fsh";
import {
  Awaited,
  type BodyHost,
  type CheckerHost,
  type ReturnSite,
  SUPER,
  Target,
  arrowFunction,
  declaredNames,
  endsAwaited,
  innerOf,
  isUsing,
  labeledOf,
  letOf,
  lowered,
  objectOf,
  patternText,
  standIn,
  startedName,
  thrownName,
  unwrapped,
  usingInHead,
  addTold,
} from "./bodies.fsh";

// Statements: each statement's check, statement lists and the `using` bindings they dispose of.
export class Control<X extends CheckerHost, H extends BodyHost<X>> {
  host: Mut<H>;
  private syncDisposed = new Set<LocalId>();

  constructor(host: Mut<H>) {
    this.host = host;
  }

  // The expression checker, made over the body checker where it is used.
  exprs(this: Mut<this>): Expressions<H> {
    return new Expressions<H>(this.host);
  }

  // Checks one statement of a list. One that never runs passes where it does with what its type
  // argument leaves read either as the definition left it or as nothing.
  /** @throws {CompileError} */
  private checked(
    this: Mut<this>,
    s: Ref<Stmt>,
    top: boolean,
    from: Ref<Standing>,
  ): Facts | undefined {
    try {
      return top ? this.host.topStatement(s) : this.host.statement(s);
    } catch (e) {
      if (!(e instanceof CompileError) || !this.host.readsNever(from)) throw e;
      try {
        return top ? this.host.topStatement(s) : this.host.statement(s);
      } catch {
        throw e;
      } finally {
        this.host.cx.tables.typing.asNever = false;
      }
    }
  }

  // Checks a list of statements in order. What an `if` that leaves early proves holds for
  // the statements after it, and so does what an assignment sets. Gives the type each binding
  // the list writes has at its end.
  /** @throws {CompileError} */
  statements(
    this: Mut<this>,
    owner: usize,
    field: string,
    given: Ref<Stmt[]>,
    top = false,
  ): Facts {
    // A list is checked as a copy, edited where checking splits, moves or adds statements, and
    // recorded for the rebuild; a list checked again starts from its edited form.
    const tree = this.host.f().tree;
    const edited = this.host.cx.tables.rewrites.listIn(tree, owner, field);
    let list: Stmt[] = edited !== undefined ? edited.slice() : given.slice();
    this.host.separate(list);
    this.host.pausesApart(list);
    this.host.hoist(list);
    // Recorded now as well as at the end: a statement that fails leaves the pauses already moved
    // out of it read by name, so a second check must find the list that declares those names.
    if (
      list.length !== given.length ||
      list.some((x, i) => x.id !== given[i as usize]!.id)
    )
      this.host.cx.tables.rewrites.replaceList(
        tree,
        owner,
        field,
        list.slice(),
      );
    const before = this.host.state.facts.length;
    const writes = this.host.state.written.length;
    const open = this.host.state.awaited.length;
    // A read before a pause that can't be kept, by its node's id, and its error, given once the
    // statement it is in is checked with no error of its own.
    let unkept: { read: usize; error: CompileError } | undefined = undefined;
    // Nothing after a statement that never runs does either, whatever that statement assigns.
    let unrun = false;
    for (let i = 0; i < list.length; i++) {
      let early: usize | undefined;
      let retryFailed = false;
      while (true) {
        early = this.host.cx.tables.earlyReads.get(list[i]!.id)?.e.id;
        try {
          if (this.host.earlySettled(list, i) || this.host.pipeApart(list, i))
            continue;
          break;
        } catch (e) {
          if (!(e instanceof CompileError) || early === undefined) throw e;
          if (unkept === undefined) unkept = { read: early, error: e };
          retryFailed = true;
          break;
        }
      }
      if (retryFailed) continue;
      if (this.host.state.awaited.length > 0) this.disposedBefore(list, i);
      const inserted = this.host.cx.tables.insertedAfter.get(list[i]!);
      if (
        inserted !== undefined &&
        inserted.length > 0 &&
        (i + 1 < list.length ? list[i + 1]!.id : undefined) !== inserted[0]!.id
      )
        for (let k: usize = 0; k < inserted.length; k++)
          list.splice((i + 1 + k) as i64, 0, cloneStmt(inserted[k]!));
      const s: Ref<Stmt> = list[i]!;
      const outerWalking = this.host.state.walking;
      const outerAfter = this.host.state.after.splice(0);
      this.host.state.walking = s.id;
      this.host.state.after = [];
      const mark = this.host.state.changed.length;
      if (this.host.ruledOut()) unrun = true;
      if (unrun) {
        this.host.markUnreached(s);
        this.host.cx.tables.typing.unrunning++;
      }
      const standing = this.host.standing();
      let after: Facts | undefined = undefined;
      let stopped = false;
      try {
        after = this.checked(s, top, standing);
      } catch (e) {
        if (!(e instanceof CompileError)) throw e;
        this.host.doubts(e, s, { of: "stmt", node: s });
        if (!this.host.goesOn(s, e, standing)) throw e;
        stopped = true;
      } finally {
        if (unrun) this.host.cx.tables.typing.unrunning--;
      }
      let added = this.host.state.after.splice(0);
      this.host.state.walking = outerWalking;
      this.host.state.after = outerAfter;
      if (unkept !== undefined) {
        const read = unkept.read as i64;
        const within = holdsNode(
          { of: "stmt", node: s },
          (n) => nodeIdOf(n) === read,
        );
        if (within && !stopped) throw unkept.error;
        if (within) unkept = undefined;
      }
      if (stopped) continue;
      let at = i + 1;
      while (added.length > 0) list.splice(at++ as i64, 0, added.shift()!);
      if (after !== undefined) {
        const kept = this.host.current(after, mark);
        this.host.state.facts.push(kept);
      }
      this.awaitedFrom(list, i);
    }
    if (unkept !== undefined) throw unkept.error;
    this.host.state.awaited.splice(open as i64);
    if (
      list.length !== given.length ||
      list.some((x, i) => x.id !== given[i as usize]!.id)
    )
      this.host.cx.tables.rewrites.replaceList(tree, owner, field, list);
    let ends: Facts = new Map<string, Type>();
    for (const { local } of this.host.state.written.slice(writes as i64)) {
      // A field path written is forgotten wherever it was narrowed, so it is joined as declared;
      // no value has type `void`, so it marks one.
      if (isPath(local)) {
        ends.set(local, "void");
        continue;
      }
      const n = Number(local);
      if (n === undefined) continue;
      const declaredType = this.host.cx.tables.arenas.localOf(
        n as LocalId,
      ).type;
      ends.set(local, this.host.narrowed(n as LocalId) ?? declaredType);
      for (const f of this.host.state.facts) addTold(ends, local, f);
    }
    while (this.host.state.facts.length > before) this.host.state.facts.pop();
    this.host.lostWith();
    return ends;
  }

  // An `await using` declaration just checked, at `i` in its list, opens its binding's scope: the
  // rest of the list, which goes in a `try` of its own. A variable before it says whether the
  // disposer has been started. An error thrown through the scope is caught, the disposer awaited,
  // and the error thrown again; after the `try` the disposer is awaited unless a way out of the
  // scope did that, as `disposedBefore` makes each do.
  private awaitedFrom(this: Mut<this>, list: Mut<Stmt[]>, i: usize): void {
    const s: Ref<Stmt> = list[i]!;
    if (s.kind !== "let" || !isUsing(s.keyword)) return;
    if (s.keyword === "using" && this.host.state.awaited.length === 0) return;
    const d: Ref<Declarator> = s.declarations[0]!;
    const local = this.host.locals().get(s);
    if (local === undefined || d.target.kind !== "ident") return;
    const held = this.host.cx.tables.arenas.localOf(local).type;
    const clears = this.host.cx.tables.typing.disposable(held);
    const bound: Awaited = {
      name: d.target.name,
      local,
      clears,
      targets: this.host.state.targets.length,
      finalizing: this.host.state.finalizing,
      start: s.start,
      end: s.end,
    };
    const at = { start: s.start, end: s.end };
    this.host.state.awaited.push({ ...bound });
    if (s.keyword === "using") {
      this.syncDisposed.add(local);
      return;
    }
    // A list checked again holds what its first check added.
    if (
      i + 1 < list.length &&
      declaredNames(list[i + 1]!).includes(startedName(bound.name))
    )
      return;
    const flag: Pattern = {
      id: nextId(this.host.cx.tables.ids),
      kind: "ident",
      name: startedName(bound.name),
      start: at.start,
      end: at.end,
    };
    const unset: Expr = {
      id: nextId(this.host.cx.tables.ids),
      kind: "bool",
      value: false,
      start: at.start,
      end: at.end,
    };
    const started = letOf(
      nextId(this.host.cx.tables.ids),
      "let",
      {
        id: nextId(this.host.cx.tables.ids),
        target: flag,
        type: undefined,
        init: unset,
        start: at.start,
        end: at.end,
      },
      at,
    );
    const caught: Pattern = {
      id: nextId(this.host.cx.tables.ids),
      kind: "ident",
      name: thrownName(bound.name),
      start: at.start,
      end: at.end,
    };
    const again: Stmt = {
      id: nextId(this.host.cx.tables.ids),
      kind: "throw",
      value: this.host.partIdent(thrownName(bound.name), at),
      start: at.start,
      end: at.end,
    };
    const handler: Stmt[] = [this.unlessStarted(bound, at), again];
    const rest = list.splice((i + 1) as i64);
    list.push(started);
    list.push({
      id: nextId(this.host.cx.tables.ids),
      kind: "try",
      block: rest,
      param: caught,
      paramType: undefined,
      handler,
      finalizer: undefined,
      start: at.start,
      end: at.end,
    });
    list.push(this.unlessStarted(bound, at));
  }

  // Awaits an `await using` binding's disposer unless a way out of its scope already has, as one
  // whose disposer threw into a `catch` inside the scope has.
  private unlessStarted(this: Mut<this>, a: Ref<Awaited>, at: Ref<Span>): Stmt {
    const pending: Expr = {
      id: nextId(this.host.cx.tables.ids),
      kind: "unary",
      op: "!",
      operand: this.host.partIdent(startedName(a.name), at),
      start: at.start,
      end: at.end,
    };
    return {
      id: nextId(this.host.cx.tables.ids),
      kind: "if",
      cond: pending,
      then: this.disposal(a, at),
      else: undefined,
      start: at.start,
      end: at.end,
    };
  }

  // What awaits an `await using` binding's disposer: the variable saying it has been started is
  // set first, so nothing awaits it a second time when it throws. Once it has completed, a class
  // with a disposer too has its liveness marker cleared, so dropping the value doesn't also run
  // that one; a panic or a dropped future before then leaves the marker, and the drop runs it.
  private disposal(this: Mut<this>, a: Ref<Awaited>, at: Ref<Span>): Stmt[] {
    const yes: Expr = {
      id: nextId(this.host.cx.tables.ids),
      kind: "bool",
      value: true,
      start: at.start,
      end: at.end,
    };
    const set: Expr = {
      id: nextId(this.host.cx.tables.ids),
      kind: "assign",
      op: "=",
      target: this.host.partIdent(startedName(a.name), at),
      value: yes,
      start: at.start,
      end: at.end,
    };
    const callee: Expr = {
      id: nextId(this.host.cx.tables.ids),
      kind: "member",
      object: this.host.partIdent(a.name, at),
      name: ASYNC_DISPOSE,
      optional: false,
      start: at.start,
      end: at.end,
    };
    const call: Expr = {
      id: nextId(this.host.cx.tables.ids),
      kind: "call",
      callee,
      typeArgs: [],
      args: [],
      optional: false,
      start: at.start,
      end: at.end,
    };
    const awaited: Expr = {
      id: nextId(this.host.cx.tables.ids),
      kind: "unary",
      op: "await",
      operand: call,
      start: at.start,
      end: at.end,
    };
    let out: Stmt[] = [
      {
        id: nextId(this.host.cx.tables.ids),
        kind: "expr",
        expr: set,
        start: at.start,
        end: at.end,
      },
      {
        id: nextId(this.host.cx.tables.ids),
        kind: "expr",
        expr: awaited,
        start: at.start,
        end: at.end,
      },
    ];
    if (a.clears) {
      const marker: Expr = {
        id: nextId(this.host.cx.tables.ids),
        kind: "member",
        object: this.host.partIdent(a.name, at),
        name: LIVE,
        optional: false,
        start: at.start,
        end: at.end,
      };
      const no: Expr = {
        id: nextId(this.host.cx.tables.ids),
        kind: "bool",
        value: false,
        start: at.start,
        end: at.end,
      };
      const clear: Expr = {
        id: nextId(this.host.cx.tables.ids),
        kind: "assign",
        op: "=",
        target: marker,
        value: no,
        start: at.start,
        end: at.end,
      };
      out.push({
        id: nextId(this.host.cx.tables.ids),
        kind: "expr",
        expr: clear,
        start: at.start,
        end: at.end,
      });
    }
    return out;
  }

  // Disposes a `using` binding synchronously before an outer `await using` disposer runs, clearing
  // its liveness marker first so leaving the scope afterwards does not dispose it a second time.
  private syncDisposal(this: Mut<this>, a: Ref<Awaited>, at: Ref<Span>): Stmt {
    const live: Expr = {
      id: nextId(this.host.cx.tables.ids),
      kind: "member",
      object: this.host.partIdent(a.name, at),
      name: LIVE,
      optional: false,
      start: at.start,
      end: at.end,
    };
    const clear: Expr = {
      id: nextId(this.host.cx.tables.ids),
      kind: "assign",
      op: "=",
      target: {
        id: nextId(this.host.cx.tables.ids),
        kind: "member",
        object: this.host.partIdent(a.name, at),
        name: LIVE,
        optional: false,
        start: at.start,
        end: at.end,
      },
      value: {
        id: nextId(this.host.cx.tables.ids),
        kind: "bool",
        value: false,
        start: at.start,
        end: at.end,
      },
      start: at.start,
      end: at.end,
    };
    const call: Expr = {
      id: nextId(this.host.cx.tables.ids),
      kind: "call",
      callee: {
        id: nextId(this.host.cx.tables.ids),
        kind: "member",
        object: this.host.partIdent(a.name, at),
        name: DISPOSE,
        optional: false,
        start: at.start,
        end: at.end,
      },
      typeArgs: [],
      args: [],
      optional: false,
      start: at.start,
      end: at.end,
    };
    return {
      id: nextId(this.host.cx.tables.ids),
      kind: "if",
      cond: live,
      then: [
        {
          id: nextId(this.host.cx.tables.ids),
          kind: "expr",
          expr: clear,
          start: at.start,
          end: at.end,
        },
        {
          id: nextId(this.host.cx.tables.ids),
          kind: "expr",
          expr: call,
          start: at.start,
          end: at.end,
        },
      ],
      else: undefined,
      start: at.start,
      end: at.end,
    };
  }

  // A `return`, `break` or `continue` at `i` in a list, before it is checked: one that leaves the
  // scope of `await using` bindings first awaits their disposers, innermost first, a returned
  // value computed before them and held in a variable. The statements go before it in the list,
  // so the list still ends with the jump.
  /** @throws {CompileError} */
  private disposedBefore(this: Mut<this>, list: Mut<Stmt[]>, i: usize): void {
    const peeked = this.host.cx.tables.rewrites.getStmt(list[i]!.id);
    const s: Ref<Stmt> = peeked !== undefined ? peeked : list[i]!;
    if (s.kind !== "return" && s.kind !== "break" && s.kind !== "continue")
      return;
    // A list checked again holds what its first check added.
    const prev: Ref<Stmt> | undefined = i > 0 ? list[i - 1]! : undefined;
    if (
      prev !== undefined &&
      (endsAwaited(prev) ||
        (prev.kind === "if" &&
          prev.cond.kind === "member" &&
          prev.cond.name === LIVE))
    )
      return;
    // A jump leaves the bindings declared inside its target, and a `return` all of them, unless
    // it is in a match arm, which it gives a value and never leaves.
    let from = this.host.state.awaited.length;
    if (s.kind === "break" || s.kind === "continue") {
      const target = this.host.jumpTarget(s);
      const depth = this.host.state.targets.findIndex(
        (t) => t.stmt.id === target.id,
      );
      while (
        from > 0 &&
        (this.host.state.awaited[from - 1]!.targets as i64) > depth
      )
        from--;
    } else if (!this.host.state.targets.some((t) => t.kind === "arm")) from = 0;
    if (from === this.host.state.awaited.length) return;
    let hasAsync = false;
    for (let k = from; k < this.host.state.awaited.length; k++)
      if (!this.syncDisposed.has(this.host.state.awaited[k]!.local))
        hasAsync = true;
    if (!hasAsync) return;
    const at = { start: s.start, end: s.end };
    for (let k = from; k < this.host.state.awaited.length; k++) {
      const a: Awaited = { ...this.host.state.awaited[k]! };
      if (
        !this.syncDisposed.has(a.local) &&
        this.host.state.finalizing > a.finalizing
      )
        throw catalogued(
          "E0412",
          "control.awaitUsingLeavesFinally",
          [s.kind, a.name],
          at.start,
          at.end,
        );
      if (this.host.peek(a.name) !== a.local)
        throw catalogued(
          "E0412",
          "control.awaitUsingLeavesHidden",
          [s.kind, a.name],
          at.start,
          at.end,
        );
    }
    let made: Stmt[] = [];
    let exit: Stmt;
    if (s.kind === "break" || s.kind === "continue")
      exit = {
        id: nextId(this.host.cx.tables.ids),
        kind: s.kind,
        label: s.label,
        start: at.start,
        end: at.end,
      };
    else if (s.kind === "return" && s.value !== undefined) {
      const name = `returned ${this.host.state.parts++}`;
      const target: Pattern = {
        id: nextId(this.host.cx.tables.ids),
        kind: "ident",
        name,
        start: at.start,
        end: at.end,
      };
      made.push(
        letOf(
          nextId(this.host.cx.tables.ids),
          "const",
          {
            id: nextId(this.host.cx.tables.ids),
            target,
            type: undefined,
            init: cloneExpr(s.value),
            start: at.start,
            end: at.end,
          },
          at,
        ),
      );
      exit = {
        id: nextId(this.host.cx.tables.ids),
        kind: "return",
        value: this.host.partIdent(name, at),
        start: at.start,
        end: at.end,
      };
    } else
      exit = {
        id: nextId(this.host.cx.tables.ids),
        kind: "return",
        value: undefined,
        start: at.start,
        end: at.end,
      };
    for (let k = this.host.state.awaited.length; k > from; k--) {
      const leaving: Awaited = { ...this.host.state.awaited[k - 1]! };
      made.push(
        this.syncDisposed.has(leaving.local)
          ? this.syncDisposal(leaving, at)
          : this.unlessStarted(leaving, at),
      );
    }
    made.push(exit);
    list.splice(i as i64, 1);
    let to = i;
    while (made.length > 0) list.splice(to++ as i64, 0, made.shift()!);
  }

  /** @throws {CompileError} */
  statement(this: Mut<this>, written: Ref<Stmt>): Facts | undefined {
    const peeked = this.host.cx.tables.rewrites.getStmt(written.id);
    const s: Ref<Stmt> = peeked !== undefined ? peeked : written;
    // An `if` skips `statementOf`, whose frame is large, so a long `else if` chain, which recurses
    // here per branch, uses little stack.
    if (s.kind === "if") return this.host.ifStatement(s);
    if (
      s.kind !== "while" &&
      s.kind !== "doWhile" &&
      s.kind !== "for" &&
      s.kind !== "forOf"
    )
      return this.host.statementOf(s);
    // A loop's condition and update are inside it, run again each time round.
    this.host.forgetLoop(s);
    this.host.state.loops.push({
      facts: this.host.state.facts.length,
      reads: this.host.state.narrowReads.length,
    });
    try {
      return this.host.statementOf(s);
    } finally {
      this.host.state.loops.pop();
    }
  }

  /** @throws {CompileError} */
  ifStatement(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "if" }>>,
  ): Facts | undefined {
    // A `matches` test's names live in a scope around the consequent alone.
    const binds =
      s.cond.kind === "matchesPattern" && bindings(s.cond.pattern).length > 0;
    if (binds) {
      this.host.exprsState.bindingTest = s.cond.id;
      this.host.pushScope(new Map<string, LocalId>());
    }
    let condFailed = false;
    try {
      this.exprs().condition(s.cond);
    } catch (e) {
      if (!(e instanceof CompileError)) throw e;
      if (!this.host.recordBodyError(e)) throw e;
      condFailed = true;
    }
    const proven = condFailed
      ? { yes: new Map<string, Type>(), no: new Map<string, Type>() }
      : this.host.proves(s.cond);
    const entry = [...this.host.state.facts];
    const thenEnds = this.host.scopedAssuming(proven.yes, s.id, "then", s.then);
    if (binds) this.host.popScope();
    const thenLeaves = this.host.leaves(s.then);
    if (thenLeaves) this.host.state.facts = [...entry];
    const beforeElse = [...this.host.state.facts];
    const elseEnds =
      s.else !== undefined
        ? this.host.scopedAssuming(proven.no, s.id, "else", s.else!)
        : new Map<string, Type>();
    // A branch that never reaches its end leaves the other's facts for what follows.
    const elseLeaves = s.else !== undefined ? this.host.leaves(s.else) : false;
    if (elseLeaves && !thenLeaves) this.host.state.facts = [...beforeElse];
    const after =
      thenLeaves && !elseLeaves
        ? new Map<string, Type>([...proven.no])
        : elseLeaves && !thenLeaves
          ? new Map<string, Type>([...proven.yes])
          : undefined;
    const branches: [boolean, Facts, Facts][] = [
      [thenLeaves, thenEnds, proven.yes],
      [elseLeaves, elseEnds, proven.no],
    ];
    return this.host.joined(after, entry, branches);
  }

  // `m.get(k)!.push(x)` or `m.get(k)!.count++` changes the value where the Map holds it: the
  // statement runs on the entry `m.update(k, ...)` lends, the map mutably borrowed for it, and a
  // missing key panics as the `!` would. Anything else is checked as written.
  /** @throws {CompileError} */
  private mapEntryChange(
    this: Mut<this>,
    s: Ref<Stmt>,
    e: Ref<Expr>,
  ): Stmt | undefined {
    const entry = changedEntry(e);
    if (
      entry === undefined ||
      entry.kind !== "nonNull" ||
      entry.expr.kind !== "call" ||
      entry.expr.callee.kind !== "member"
    )
      return undefined;
    // The arrow the statement runs in can't wait or yield.
    if (holdsPause({ of: "expr", node: e })) return undefined;
    const object = cloneExpr(entry.expr.callee.object);
    const key = cloneExpr(entry.expr.args[0]!);
    const named = {
      start: entry.expr.callee.start,
      end: entry.expr.callee.end,
    };
    const held = this.exprs().value(object);
    this.host.exprsState.once.add(object.id);
    const map = isRefType(this.host.cx.tables.typing, held)
      ? this.host.cx.tables.typing.rec(held).to
      : held;
    const r = recOf(this.host.cx.tables.typing, map);
    if (
      r?.kind !== "map" ||
      r.set ||
      r.dict !== undefined ||
      !this.exprs().place(object) ||
      this.copyTaken(e, entry.id, r.value)
    )
      return undefined;
    const at = { start: entry.start, end: entry.end };
    const name = "map value";
    const value: Expr = {
      id: nextId(this.host.cx.tables.ids),
      kind: "ident",
      name,
      ...at,
    };
    const changed: Stmt = {
      id: nextId(this.host.cx.tables.ids),
      kind: "expr",
      expr: withEntry(e, entry.id, value, () =>
        nextId(this.host.cx.tables.ids),
      ),
      start: e.start,
      end: e.end,
    };
    const param: Param = {
      id: nextId(this.host.cx.tables.ids),
      pattern: {
        id: nextId(this.host.cx.tables.ids),
        kind: "ident",
        name,
        ...at,
      },
      type: undefined,
      optional: false,
      rest: false,
      default: undefined,
      modifiers: [],
      decorators: [],
      comptime: false,
      ...at,
    };
    const arrow: Expr = {
      id: nextId(this.host.cx.tables.ids),
      kind: "arrow",
      move: false,
      async: false,
      typeParams: [],
      params: [param],
      returnType: undefined,
      body: [changed],
      start: e.start,
      end: e.end,
    };
    const method: Expr = {
      id: nextId(this.host.cx.tables.ids),
      kind: "member",
      object,
      name: "update",
      optional: false,
      ...named,
    };
    const update: Expr = {
      id: nextId(this.host.cx.tables.ids),
      kind: "call",
      callee: method,
      typeArgs: [],
      args: [key, arrow],
      optional: false,
      ...at,
    };
    this.host.cx.tables.entryUpdates.addId(update.id);
    return this.host.cx.tables.rewrites.replaceStmt(s, {
      id: 0,
      kind: "expr",
      expr: update,
      start: s.start,
      end: s.end,
    });
  }

  // Whether `e` calls a method that takes its object over on the entry `at` of a type that copies:
  // the method works on a copy, so the entry stays as it is.
  /** @throws {CompileError} */
  private copyTaken(
    this: Mut<this>,
    e: Ref<Expr>,
    at: usize,
    held: Type,
  ): boolean {
    if (
      e.kind !== "call" ||
      e.callee.kind !== "member" ||
      e.callee.object.id !== at ||
      !isClassType(this.host.cx.tables.typing, held) ||
      !this.host.cx.tables.typing.isCopy(held)
    )
      return false;
    const { name } = e.callee;
    const classId = this.host.classOf(held);
    const arenas: Ref<Arenas> = this.host.cx.tables.arenas;
    const method = inherited(arenas, arenas.classOf(classId), "methods", name);
    return method?.self?.owned === true;
  }

  // `for (x of xs)` over a variable, field or pattern written before the loop is
  // `for (const each of xs) { x = each; ... }`: each pass assigns the element, dropping the old
  // value, and the variable keeps the last one after the loop, as in JavaScript.
  /** @throws {CompileError} */
  outerLoop(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
  ): Stmt {
    const target: Ref<Stmt | Pattern> = s.left;
    const at = { start: target.start, end: target.end };
    const held = "loop element";
    const each: Expr = {
      id: nextId(this.host.cx.tables.ids),
      kind: "ident",
      name: held,
      ...at,
    };
    let assign: Expr;
    if (target.kind === "ident")
      assign = {
        id: nextId(this.host.cx.tables.ids),
        kind: "assign",
        op: "=",
        target: {
          id: nextId(this.host.cx.tables.ids),
          kind: "ident",
          name: target.name,
          ...at,
        },
        value: each,
        ...at,
      };
    else if (target.kind === "expr")
      assign = {
        id: nextId(this.host.cx.tables.ids),
        kind: "assign",
        op: "=",
        target: cloneExpr(target.expr),
        value: each,
        ...at,
      };
    else if (target.kind === "array" || target.kind === "object")
      assign = {
        id: nextId(this.host.cx.tables.ids),
        kind: "destructure",
        pattern: clonePattern(target),
        value: each,
        ...at,
      };
    else
      throw catalogued(
        "E0801",
        "control.forOfHead",
        [],
        target.start,
        target.end,
      );
    const declarator: Declarator = {
      id: nextId(this.host.cx.tables.ids),
      target: {
        id: nextId(this.host.cx.tables.ids),
        kind: "ident",
        name: held,
        ...at,
      },
      type: undefined,
      init: undefined,
      ...at,
    };
    const write: Stmt = {
      id: nextId(this.host.cx.tables.ids),
      kind: "expr",
      expr: assign,
      ...at,
    };
    // The loop's own body is a block, so it may declare names of its own.
    const body: Stmt = {
      id: nextId(this.host.cx.tables.ids),
      kind: "block",
      body: s.body.slice(),
      start: s.body.length > 0 ? s.body[0]!.start : s.end,
      end: s.end,
    };
    return this.host.cx.tables.rewrites.replaceStmt(s, {
      ...s,
      left: letOf(nextId(this.host.cx.tables.ids), "const", declarator, at),
      body: [write, body],
    });
  }

  /** @throws {CompileError} */
  statementOf(this: Mut<this>, s: Ref<Stmt>): Facts | undefined {
    const declaration = unsupportedDeclaration(s);
    if (declaration !== undefined) throw declaration;
    switch (s.kind) {
      case "expr":
        // `void f();` runs f and drops what it gives, as a statement of f's call would, on purpose.
        if (s.expr.kind === "unary" && s.expr.op === "void") {
          const run = this.host.cx.tables.rewrites.replaceStmt(s, {
            id: 0,
            kind: "expr",
            expr: cloneExpr(s.expr.operand),
            start: s.start,
            end: s.end,
          });
          this.host.cx.tables.discarded.addId(run.id);
          return this.host.statement(run);
        }
        if (
          s.expr.kind === "call" &&
          this.exprs().builtins().objectAssignCall(s.expr)
        ) {
          const lowered = this.exprs().builtins().objectAssign(s.expr);
          const block = this.host.cx.tables.rewrites.replaceStmt(s, lowered);
          return this.host.statement(block);
        }
        const inPlace = this.mapEntryChange(s, s.expr);
        if (inPlace !== undefined) return this.host.statement(inPlace);
        this.host.state.whole = s.expr.id;
        // `yield* g` gives each value `g` gives, as `for (const % of g) yield %;` does.
        if (
          s.expr.kind === "yield" &&
          s.expr.delegate &&
          this.host.state.generatorType !== undefined &&
          s.expr.value !== undefined
        ) {
          const { start, end } = s.expr;
          const value = cloneExpr(s.expr.value);
          const topicId = nextId(this.host.cx.tables.ids);
          const eachId = nextId(this.host.cx.tables.ids);
          const declaratorId = nextId(this.host.cx.tables.ids);
          const each: Stmt = {
            id: eachId,
            kind: "let",
            keyword: "const",
            declarations: [
              {
                id: declaratorId,
                target: { id: topicId, kind: "ident", name: "%", start, end },
                type: undefined,
                init: undefined,
                start,
                end,
              },
            ],
            start,
            end,
          };
          const bodyId = nextId(this.host.cx.tables.ids);
          const yieldId = nextId(this.host.cx.tables.ids);
          const readId = nextId(this.host.cx.tables.ids);
          const body: Stmt[] = [
            {
              id: bodyId,
              kind: "expr",
              expr: {
                id: yieldId,
                kind: "yield",
                value: { id: readId, kind: "ident", name: "%", start, end },
                delegate: false,
                start,
                end,
              },
              start,
              end,
            },
          ];
          const loop = this.host.cx.tables.rewrites.replaceStmt(s, {
            id: 0,
            kind: "forOf",
            await: false,
            left: each,
            right: value,
            body,
            start: s.start,
            end: s.end,
          });
          return this.host.statement(loop);
        }
        if (s.expr.kind === "yield") {
          this.host.yielding(s.expr);
          return undefined;
        }
        if (
          s.expr.kind === "call" &&
          s.expr.callee.kind === "ident" &&
          s.expr.callee.name === "promise settle" &&
          s.expr.args.length === 1
        ) {
          const arg: Ref<Expr> = s.expr.args[0]!;
          const t = this.exprs().result(arg);
          if (this.promises(t)) {
            this.host.exprsState.once.add(arg.id);
            const awaited: Expr = {
              id: this.nodeId(),
              kind: "unary",
              op: "await",
              operand: cloneExpr(arg),
              start: s.expr.start,
              end: s.expr.end,
            };
            const made = this.host.cx.tables.rewrites.replaceStmt(s, {
              ...s,
              expr: awaited,
            });
            return this.host.statement(made);
          }
          this.host.cx.tables.rewrites.replaceStmt(s, {
            ...s,
            expr: cloneExpr(arg),
          });
          if (t === "never") this.host.cx.exhaustive.add(standIn(s));
          this.exprs().receivers().dropped(arg);
          return undefined;
        }
        if (s.expr.kind === "unary" && s.expr.op === "await")
          this.awaiting(s.expr);
        if (s.expr.kind === "match") this.host.st.pausable.addId(s.expr.id);
        if (
          s.expr.kind === "assign" &&
          s.expr.value.kind === "yield" &&
          this.host.cx.tables.rewrites.rewritten(s.expr.value) === undefined
        ) {
          // The target is found after the generator resumes, so it must be one that can be.
          let root: Ref<Expr> = s.expr.target;
          while (root.kind === "member") root = objectOf(root);
          if (
            s.expr.op !== "=" ||
            (root.kind !== "ident" && root.kind !== "this")
          ) {
            throw catalogued(
              "E0801",
              "control.yieldAssign",
              [],
              s.expr.start,
              s.expr.end,
            );
          }
          this.host.st.yieldable.add(cloneExpr(s.expr.value));
        }
        // An await awaited first, as its own statement, is read here as the constant it went into.
        if (
          s.expr.kind === "assign" &&
          s.expr.value.kind === "unary" &&
          s.expr.value.op === "await" &&
          this.host.cx.tables.rewrites.rewritten(s.expr.value) === undefined
        ) {
          // The target is found after the await resumes, so it must be one that can be.
          let root: Ref<Expr> = s.expr.target;
          while (root.kind === "member") root = objectOf(root);
          if (
            s.expr.op !== "=" ||
            (root.kind !== "ident" && root.kind !== "this")
          ) {
            throw catalogued(
              "E0801",
              "control.awaitAssign",
              [],
              s.expr.start,
              s.expr.end,
            );
          }
          this.awaiting(s.expr.value);
        }
        this.exprs().effect(s.expr);
        if (this.host.types().get(s.expr) === "never")
          this.host.cx.exhaustive.add(standIn(s));
        // A promise runs only when awaited, so one made and dropped would silently do nothing.
        const pausing =
          s.expr.kind === "call" &&
          s.expr.callee.kind === "ident" &&
          ["yieldNow", "sleep"].includes(s.expr.callee.name) &&
          !this.host.cx.byName.has(s.expr.callee.name);
        const callee = this.host.calls().get(s.expr);
        const made = pausing
          ? YIELD_NOW
          : (this.host.types().get(s.expr) ??
            this.host.cx.tables.arenas.instanceOf(callee)?.returns);
        const r = recOf(this.host.cx.tables.typing, made);
        const promised = (t: Type) => {
          const d = recOf(this.host.cx.tables.typing, t);
          return (
            d?.kind === "dyn" &&
            this.host.cx.tables.typing.promiseElement(d.of) !== undefined
          );
        };
        // A union that may hold a Promise drops it unpolled too.
        const boxed =
          made !== undefined &&
          (promised(made) ||
            (r?.kind === "union" && r.members.some((m) => promised(m))));
        if (
          s.expr.kind !== "assign" &&
          s.expr.kind !== "destructure" &&
          (r?.kind === "future" || boxed)
        ) {
          // `spawn` runs only an async function's call, and only inside an async function.
          const spawnable =
            this.host.f().async === true &&
            !pausing &&
            !boxed &&
            r?.kind === "future" &&
            !this.host.cx.tables.typing.leafOf.has(made as FutureType);
          throw catalogued(
            "E0302",
            spawnable ? "control.lazyPromiseSpawn" : "expr.lazyPromise",
            [],
            s.expr.start,
            s.expr.end,
          );
        }
        // Past an assertion its condition holds, as TypeScript's `asserts cond` says.
        if (s.expr.kind === "call" && this.host.cx.tables.asserts.has(s.expr))
          return this.host.proves(s.expr.args[0]!).yes;
        if (
          s.expr.kind === "call" &&
          this.host.predicate(s.expr)?.asserts === true
        )
          return this.host.proves(s.expr).yes;
        const now = this.host.cx.tables.rewrites.rewritten(s.expr);
        const assigned: Ref<Expr> = now !== undefined ? now : s.expr;
        return assigned.kind === "assign" &&
          (assigned.op === "=" || assigned.op === "??=")
          ? this.host.settles(assigned)
          : undefined;
      case "let": {
        if (s.threadLocal === true)
          throw catalogued("E1104", "parser.threadLocal", [], s.start, s.end);
        if (s.keyword === "var")
          throw catalogued("E0802", "control.var", [], s.start, s.start + 3);
        const first: Ref<Declarator> = s.declarations[0]!;
        const peeked = this.host.cx.tables.rewrites.rewrittenDeclarator(first);
        const d: Ref<Declarator> = peeked !== undefined ? peeked : first;
        if (isUsing(s.keyword)) this.host.usingDeclared(s, d);
        if (
          d.init?.kind === "arrow" &&
          d.target.kind === "ident" &&
          s.keyword === "const" &&
          (instantiated(d.init) || this.host.takesInterface(d.init.params))
        ) {
          const fn = arrowFunction(
            this.host.cx.tables.ids,
            d.target.name,
            { ...d.init },
            d,
          );
          return this.host.lift(s, d.target.name, fn, false);
        }
        if (d.target.kind === "array" || d.target.kind === "object")
          return this.host.destructured(s, d, d.target);
        if (this.host.cx.tables.loopParts.has(d))
          return this.host.loopPart(s, d);
        if (d.target.kind !== "ident")
          throw unsupported("unsupported.destructuringPatterns", d.target);
        if (d.init === undefined && s.keyword === "const")
          throw catalogued(
            "E0406",
            "control.constNeedsValue",
            [],
            d.start,
            d.end,
          );
        if (d.init === undefined)
          return this.host.unassigned(s, d, d.target.name);
        if (d.init.kind === "unary" && d.init.op === "await")
          this.awaiting(d.init);
        if (d.init.kind === "match") this.host.st.pausable.addId(d.init.id);
        if (d.init.kind === "yield")
          this.host.st.yieldable.add(cloneExpr(d.init));
        // A function type there makes the variable a stored callable.
        const declared = this.host.declaredType(s, d);
        // A generic function type describes the value, which keeps its own type, as an
        // interface's does.
        const named = recOf(this.host.cx.tables.typing, declared);
        const family =
          named?.kind === "function" && named.generic !== undefined
            ? declared
            : undefined;
        const annotated = family !== undefined ? undefined : declared;
        if (annotated !== undefined) this.exprs().expect(d.init, annotated);
        const type = this.exprs().value(d.init);
        if (s.keyword === "let") this.exprs().readOnlySubarray(d.init);
        if (annotated !== undefined)
          this.exprs().coerceAs(
            d.init,
            type,
            annotated,
            "expr.typeNotAssignable",
            [],
          );
        else this.host.relends(d.init, type);
        const closure = recOf(this.host.cx.tables.typing, type);
        if (
          family !== undefined &&
          !(closure?.kind === "closure" && closure.generic !== undefined)
        )
          throw catalogued(
            "E0101",
            "control.genericFunctionNotAssignable",
            [
              this.host.cx.tables.typing.show(type),
              this.host.cx.tables.typing.show(family),
            ],
            d.init.start,
            d.init.end,
          );
        // An interface describes the value, which keeps its own concrete type.
        // A `let` may later hold another member of an enum, so it holds the enum.
        const widened =
          s.keyword === "let" && annotated === undefined
            ? this.host.cx.tables.typing.widenLet(type)
            : type;
        if (widened !== type) this.exprs().coerce(d.init, type, widened, "");
        const array = recOf(this.host.cx.tables.typing, widened);
        if (
          annotated === undefined &&
          array?.kind === "array" &&
          array.element === "never"
        ) {
          throw catalogued(
            "E0104",
            "control.emptyArrayType",
            [d.target.name],
            d.init.start,
            d.init.end,
          );
        }
        // So does a regex given as a 'RegExp', which keeps its pattern's captures.
        const describes =
          annotated !== undefined &&
          (kindOf(this.host.cx.tables.typing, annotated) === "interface" ||
            (annotated === ANY_REGEX && s.keyword === "const"));
        // A `using` binding is lent as a `Mut` and changed through its methods, as a `let` is.
        this.host.declare(
          d.target.name,
          annotated !== undefined && !describes ? annotated : widened,
          s.keyword === "let" || isUsing(s.keyword),
          false,
          { ...s },
          s.keyword === "const" && s.declarations.length === 1
            ? s.start
            : undefined,
          undefined,
        );
        if (isUsing(s.keyword)) this.host.usingBound(s, d.target.name, d.init);
        const candidate = this.host.locals().get(s);
        // `const` would keep a literal's or a regex's own type, and an integer a later use demands a
        // narrower type of is retyped only in a `let`.
        if (
          s.keyword === "let" &&
          s.declarations.length === 1 &&
          widened === type &&
          annotated !== ANY_REGEX &&
          !this.host.cx.demands.has(d)
        )
          this.host.cx.tables.constable.add(candidate!);
        if (
          s.keyword === "let" &&
          annotated === undefined &&
          type === "i64" &&
          this.exprs().literalOnly(d.init, false)
        )
          this.host.cx.candidates.set(candidate!, cloneDeclarator(d));
        const number = s.keyword === "const" ? numberKey(d.init) : undefined;
        const numbered = this.host.locals().get(s);
        if (number !== undefined)
          this.host.cx.tables.numberKeys.set(numbered!, number);
        if (s.keyword === "const") {
          const symKey = this.exprs().symbolKeyOf(d.init);
          if (symKey !== undefined)
            this.host.cx.tables.symbolKeys.set(numbered!, symKey);
        }
        // A nested function's declaration, met as this `const` again when a body is checked anew.
        const declaredHere = this.host.locals().get(s);
        if (this.host.cx.tables.nestedFunctions.has(d.init))
          this.host.cx.tables.nestedBindings.add(declaredHere!);
        if (declaredHere !== undefined && d.init.kind === "call") {
          const mw = this.exprs().interop().classifyMiddleware(d.init);
          if (mw !== undefined)
            this.host.cx.tables.middlewareBindings.set(declaredHere!, mw);
        }
        return undefined;
      }
      case "if":
        return this.host.ifStatement(s);
      case "while": {
        let condFailed = false;
        try {
          this.exprs().condition(s.cond);
        } catch (e) {
          if (!(e instanceof CompileError)) throw e;
          if (!this.host.recordBodyError(e)) throw e;
          condFailed = true;
        }
        this.host.enterTarget({ stmt: standIn(s), kind: "loop" as const });
        const holds = condFailed
          ? new Map<string, Type>()
          : this.host.proves(s.cond).yes;
        this.host.scopedAssuming(holds, s.id, "body", s.body);
        this.host.leaveTarget();
        return undefined;
      }
      // A nested function is a closure under its name, lending what it uses per call.
      case "function": {
        if (s.weak === true)
          throw catalogued("E1104", "parser.weak", [], s.start, s.end);
        if (s.init === true)
          throw catalogued("E1104", "parser.init", [], s.start, s.end);
        if (s.body === undefined)
          throw unsupported("unsupported.nestedFunctionsWithoutBody", s);
        // Functions calling one another are lifted out of the body together.
        if (this.host.state.groups.has(s.id)) return this.host.liftGroup(s);
        // An overloaded nested function is made apart from the body around it, as a generic one
        // is, so its calls choose among its signatures' functions as a top-level one's do.
        if (s.overloadNames !== undefined)
          return this.host.lift(
            s,
            s.name,
            { ...s, body: s.body.slice() },
            true,
          );
        if (s.signature === true)
          return this.host.liftSignature(s, { ...s, body: s.body.slice() });
        // So is a generator, whose generator holds what it is lent for as long as it runs, one
        // taking a comptime parameter, made per value, and one taking an interface, instantiated
        // per concrete type.
        if (
          (instantiated(s) ||
            s.generator ||
            this.host.takesInterface(s.params)) &&
          !s.macro
        )
          return this.host.lift(
            s,
            s.name,
            { ...s, body: s.body.slice() },
            false,
          );
        if (s.typeParams.length > 0)
          throw unsupported("unsupported.genericNestedFunctions", s);
        if (s.macro) throw unsupported("unsupported.nestedMacros", s);
        const at = { start: s.start, end: s.end };
        // The arrow takes copies of the function's parts, as the statement is replaced.
        let params: Param[] = [];
        for (const p of s.params) params.push(cloneParam(p));
        let body: Stmt[] = [];
        for (const b of s.body) body.push(cloneStmt(b));
        const arrowId = nextId(this.host.cx.tables.ids);
        let lowered: Extract<Expr, { kind: "arrow" }> = {
          id: arrowId,
          kind: "arrow",
          move: false,
          async: s.async,
          typeParams: [],
          params,
          returnType:
            s.returnType === undefined
              ? undefined
              : cloneTypeNode(s.returnType),
          body,
          ...at,
        };
        if (s.throws !== undefined) lowered.throws = cloneTypeNode(s.throws);
        const arrow: Expr = lowered;
        this.host.cx.tables.nestedFunctions.set(cloneExpr(arrow), s.name);
        this.host.cx.tables.arrowNames.setId(arrowId, s.name);
        this.host.cx.tables.nestedMarks.set(arrowId, {
          blocking: s.blocking,
          noPanic: s.noPanic,
          constantTime: hasConstantTimeMark(s.marks)
            ? (true as const)
            : undefined,
          signalSafe: hasSignalSafeMark(s.marks)
            ? (true as const)
            : undefined,
          noAlloc: hasNoAllocMark(s.marks)
            ? (true as const)
            : undefined,
          contracts: extractContracts(this.host.cx.tables.ids, s.marks),
          hints: s.hints === undefined ? undefined : s.hints!.slice(),
          mustUse: markNote(s.marks, "mustUse"),
          budget: budgetMark(s.marks),
        });
        // The body is the arrow's now; the statement holds nothing else, or walks over it would find
        // the body twice, as an async function's frame did, taking the function's loops and awaits
        // for its own.
        const declaratorId = nextId(this.host.cx.tables.ids);
        const targetId = nextId(this.host.cx.tables.ids);
        const replaced = this.host.cx.tables.rewrites.replaceStmt(s, {
          id: 0,
          kind: "let",
          keyword: "const",
          declarations: [
            {
              id: declaratorId,
              target: {
                id: targetId,
                kind: "ident",
                name: s.name,
                start: s.start,
                end: s.end,
              },
              type: undefined,
              init: arrow,
              ...at,
            },
          ],
          ...at,
        });
        return this.host.statement(replaced);
      }
      // Checked as the code it is; it runs while compiling, where its locals are its own.
      case "comptime":
        this.host.state.comptimeDepth++;
        this.host.state.floors.push(this.host.state.targets.length);
        this.host.scoped(s.id, "body", s.body);
        this.host.state.floors.pop();
        this.host.state.comptimeDepth--;
        return undefined;
      case "block":
        this.host.scoped(s.id, "body", s.body);
        return undefined;
      case "unsafe":
        this.host.exprsState.unsafeDepth++;
        try {
          this.host.scoped(s.id, "body", s.body);
        } finally {
          this.host.exprsState.unsafeDepth--;
        }
        return undefined;
      case "debugger":
        return undefined;
      case "empty": {
        // A generic function lifted from here in an earlier check of this body.
        const lifted = this.host.cx.tables.liftedFunctions.get(s);
        if (lifted !== undefined) {
          this.host.declare(
            lifted.name,
            "void",
            false,
            false,
            { ...s },
            undefined,
            undefined,
          );
          const declared = this.host.locals().get(s)!;
          this.host.cx.tables.arenas.localMut(declared).generic =
            this.host.cx.byName.get(lifted.symbol)!;
        }
        return undefined;
      }
      case "for":
        if (
          s.init !== undefined &&
          s.init.kind === "let" &&
          isUsing(s.init.keyword)
        )
          throw usingInHead(s.init);
        // A name declared in the head is scoped to the loop.
        this.host.pushScope(new Map<string, LocalId>());
        if (s.init !== undefined) {
          try {
            this.host.statement(s.init);
          } catch (e) {
            if (!(e instanceof CompileError)) throw e;
            if (!this.host.recordBodyError(e)) throw e;
            this.host.bindFailed(s.init);
          }
        }
        if (s.test !== undefined) {
          try {
            this.exprs().condition(s.test);
          } catch (e) {
            if (!(e instanceof CompileError)) throw e;
            if (!this.host.recordBodyError(e)) throw e;
          }
        }
        if (s.update !== undefined) {
          try {
            if (s.update.kind === "sequence")
              for (const part of s.update.exprs) this.exprs().effect(part);
            else this.exprs().effect(s.update);
          } catch (e) {
            if (!(e instanceof CompileError)) throw e;
            if (!this.host.recordBodyError(e)) throw e;
          }
        }
        this.host.enterTarget({ stmt: standIn(s), kind: "loop" as const });
        this.host.scoped(s.id, "body", s.body);
        this.host.leaveTarget();
        this.host.popScope();
        return undefined;
      // `for (const k in o)` loops over what `Object.keys(o)` gives, each key a string.
      case "forIn": {
        if (s.await)
          throw catalogued("E0004", "control.forAwaitIn", [], s.start, s.end);
        const left: Ref<Stmt | Pattern> = s.left;
        if (left.kind !== "let" || left.keyword === "var")
          throw unsupported("unsupported.forInLoopsOverVariableDeclared", left);
        const d: Ref<Declarator> = left.declarations[0]!;
        if (left.declarations.length > 1 || d.target.kind !== "ident")
          throw catalogued(
            "E0004",
            "control.forInPattern",
            [],
            d.target.start,
            d.target.end,
          );
        if (d.type !== undefined)
          throw catalogued(
            "E0004",
            "control.forInAnnotation",
            [],
            d.type.start,
            d.type.end,
          );
        const at = { start: s.right.start, end: s.right.end };
        const keys: Expr = {
          id: nextId(this.host.cx.tables.ids),
          kind: "member",
          object: {
            id: nextId(this.host.cx.tables.ids),
            kind: "ident",
            name: "Object",
            ...at,
          },
          name: "keys",
          optional: false,
          ...at,
        };
        const right: Expr = {
          id: nextId(this.host.cx.tables.ids),
          kind: "call",
          callee: keys,
          args: [cloneExpr(s.right)],
          typeArgs: [],
          optional: false,
          ...at,
        };
        this.host.cx.tables.forInKeys.addId(right.id);
        const lowered = this.host.cx.tables.rewrites.replaceStmt(s, {
          id: 0,
          kind: "forOf",
          await: false,
          left: cloneStmt(left),
          right,
          body: s.body.slice(),
          start: s.start,
          end: s.end,
        });
        return this.host.statement(lowered);
      }
      // `for (const x of arr)` borrows each element, shared, or copies a Copy one.
      case "forOf": {
        if (s.await) {
          const fId = this.host.f().id;
          if (
            this.host.f().async !== true ||
            this.host.cx.tables.timerMains.hasId(fId)
          )
            throw catalogued(
              "E0301",
              "control.forAwaitOutsideAsync",
              [],
              s.start,
              s.end,
            );
          if (this.host.state.targets.some((t) => t.kind === "arm"))
            throw unsupported("unsupported.forAwaitLoopsInsideMatchArms", s);
          if (this.host.state.finalizing > 0) {
            const future = this.host.state.future;
            const generator = this.host.state.generatorType;
            if (future !== undefined) this.finalizes(future);
            else if (generator !== undefined) this.finalizes(generator);
          }
        }
        const left: Ref<Stmt | Pattern> = s.left;
        if (left.kind === "let" && isUsing(left.keyword))
          throw usingInHead(left);
        if (left.kind !== "let") {
          const lowered = this.outerLoop(s);
          return this.host.statement(lowered);
        }
        if (left.keyword === "var")
          throw unsupported(
            "unsupported.forLoopsOverVariableDeclaredOutside",
            left,
          );
        const d: Ref<Declarator> = left.declarations[0]!;
        if (
          left.declarations.length === 1 &&
          (d.target.kind === "array" || d.target.kind === "object")
        ) {
          const lowered = this.host.loopPattern(s, d, d.target);
          return this.host.statement(lowered);
        }
        if (left.declarations.length > 1 || d.target.kind !== "ident")
          throw unsupported("unsupported.destructuringPatterns", d.target);
        if (d.type !== undefined)
          throw catalogued(
            "E0004",
            "control.forOfAnnotation",
            [],
            d.type.start,
            d.type.end,
          );
        actsOnPlace(this.host.cx.tables, s.right);
        let through: Type;
        try {
          through = this.exprs().value(s.right);
        } catch (e) {
          if (!(e instanceof CompileError)) throw e;
          if (!this.host.recordBodyError(e)) throw e;
          through = this.host.cx.tables.typing.poisonType();
        }
        if (this.host.cx.tables.typing.isPoison(through)) {
          this.host.pushScope(new Map<string, LocalId>());
          this.host.declare(
            d.target.name,
            through,
            left.keyword === "let",
            false,
            { ...left },
            undefined,
            undefined,
          );
          this.host.enterTarget({ stmt: standIn(s), kind: "loop" as const });
          this.host.scoped(s.id, "body", s.body);
          this.host.leaveTarget();
          this.host.popScope();
          return undefined;
        }
        // A wrapper checking took off is off the loop's own source too, which is looked at below.
        const source = this.host.cx.tables.rewrites.rewritten(s.right);
        if (
          source !== undefined &&
          holdsWrapper(s.right) &&
          !holdsWrapper(source)
        ) {
          const plain = this.host.cx.tables.rewrites.replaceStmt(s, {
            ...s,
            right: source,
          });
          return this.host.statement(plain);
        }
        const referred = isRefType(this.host.cx.tables.typing, through)
          ? this.host.cx.tables.typing.rec(through).to
          : through;
        // An `Iterable<T>` parameter is looped over as what it stands for in an instance; at its
        // definition, it gives its `T`s.
        // Each pass would hold a second copy of a mutable reference the array keeps.
        const looped =
          typeof referred === "string"
            ? undefined
            : this.host.cx.tables.typing.rec(referred);
        if (
          looped !== undefined &&
          (looped.kind === "array" || looped.kind === "fixed") &&
          this.host.cx.tables.typing.holdsMut(looped.element)
        )
          throw unsupported(
            "unsupported.forLoopsOverArraysMutableReferences",
            s.right,
          );
        if (s.mutable === true) {
          if (looped?.kind !== "array" || s.await)
            throw catalogued(
              "E0119",
              "control.forOfMutArray",
              [this.host.cx.tables.typing.show(referred)],
              s.right.start,
              s.right.end,
            );
          if (
            this.host.cx.tables.typing.typedName(
              this.host.cx.tables.typing.unfold(referred),
            ) === "Float16Array"
          )
            throw new CompileError(
              "E0206",
              "cannot mutably iterate over 'Float16Array'; half-precision elements are converted on read and write",
              s.right.start,
              s.right.end,
            );
          if (
            soaElementClass(
              this.host.cx.tables.typing,
              this.host.cx.tables.typing.unfold(referred),
            ) !== undefined
          )
            throw catalogued(
              "E0206",
              "expr.soaMutForOf",
              [this.host.cx.tables.typing.show(referred)],
              s.right.start,
              s.right.end,
            );
          this.exprs().lendsElements(s.right);
        }
        const element = this.host.cx.tables.typing.iterableElement(referred);
        const object =
          element === undefined
            ? referred
            : this.host.cx.tables.typing.lower(referred);
        const call =
          element === undefined
            ? undefined
            : this.exprs().iteratorCall(s.right, object);
        if (call !== undefined) {
          this.host.recordIterator(s, cloneExpr(call));
          const made = this.exprs().value(call);
          const error = this.host.cx.tables.typing.generatorThrows(made);
          if (error !== undefined)
            this.host.raise(call, error, "this generator");
        }
        if (
          element !== undefined &&
          (object === referred || call !== undefined)
        ) {
          this.host.pushScope(new Map<string, LocalId>());
          const callType =
            call !== undefined ? this.host.types().get(call) : undefined;
          const yields =
            callType !== undefined
              ? this.host.cx.tables.typing.yieldsOf(callType)!
              : element;
          this.host.declare(
            d.target.name,
            yields,
            left.keyword === "let",
            false,
            { ...left },
            undefined,
            undefined,
          );
          this.host.enterTarget(this.looping(s, callType ?? object));
          this.host.scoped(s.id, "body", s.body);
          this.host.leaveTarget();
          this.host.popScope();
          return undefined;
        }
        const o = recOf(this.host.cx.tables.typing, object);
        // std's ServerWebSocket gives the messages its client sends, its WebSocket those the
        // server sends, and its EventSource the events a server streams.
        if (
          s.await &&
          o?.kind === "class" &&
          (o.name === "ServerWebSocket" ||
            o.name === "WebSocket" ||
            o.name === "EventSource") &&
          new Registry<X>(this.host.cx).nodeOf(object as ClassType).start >=
            STD_BASE
        ) {
          const at = { start: s.right.start, end: s.right.end };
          const callee: Expr = {
            id: nextId(this.host.cx.tables.ids),
            kind: "member",
            object: cloneExpr(s.right),
            name: o.name === "EventSource" ? "__sseEvents" : "__wsMessages",
            optional: false,
            ...at,
          };
          const callId = nextId(this.host.cx.tables.ids);
          const messages = this.host.cx.tables.rewrites.replaceStmt(s, {
            ...s,
            right: {
              id: callId,
              kind: "call",
              callee,
              typeArgs: [],
              args: [],
              optional: false,
              ...at,
            },
          });
          return this.host.statement(messages);
        }
        // std's ReadableStream gives its values through the generator it holds.
        // node:readline's Interface gives the lines of standard input.
        const declaredAt =
          o?.kind === "class"
            ? new Registry<X>(this.host.cx).nodeOf(object as ClassType).start
            : 0;
        if (
          s.await &&
          o?.kind === "class" &&
          o.name.replace(/-fsh\d+$/, "") === "Interface" &&
          stdModuleAt(this.host.cx.tables.files, declaredAt) === "std:readline"
        ) {
          const at = { start: s.right.start, end: s.right.end };
          const callee: Expr = {
            id: nextId(this.host.cx.tables.ids),
            kind: "member",
            object: cloneExpr(s.right),
            name: "__lines",
            optional: false,
            ...at,
          };
          const callId = nextId(this.host.cx.tables.ids);
          const lines = this.host.cx.tables.rewrites.replaceStmt(s, {
            ...s,
            right: {
              id: callId,
              kind: "call",
              callee,
              typeArgs: [],
              args: [],
              optional: false,
              ...at,
            },
          });
          return this.host.statement(lines);
        }
        if (
          s.await &&
          o?.kind === "class" &&
          (o.generic?.name ?? o.name) === "ReadableStream" &&
          new Registry<X>(this.host.cx).nodeOf(object as ClassType).start >=
            STD_BASE
        ) {
          const at = { start: s.right.start, end: s.right.end };
          const callee: Expr = {
            id: nextId(this.host.cx.tables.ids),
            kind: "member",
            object: cloneExpr(s.right),
            name: "__looped",
            optional: false,
            ...at,
          };
          const callId = nextId(this.host.cx.tables.ids);
          const values = this.host.cx.tables.rewrites.replaceStmt(s, {
            ...s,
            right: {
              id: callId,
              kind: "call",
              callee,
              typeArgs: [],
              args: [],
              optional: false,
              ...at,
            },
          });
          return this.host.statement(values);
        }
        if (s.await) {
          if (
            referred === through &&
            looped?.kind === "array" &&
            this.promises(looped.element)
          ) {
            const lowered = this.awaitEach(
              s,
              clonePattern(d.target),
              left.keyword === "let",
            );
            return this.host.statement(lowered);
          }
          // A class with a `[Symbol.asyncIterator]` method is looped over through what it gives.
          const asyncIterator = this.exprs().asyncIteratorCall(s.right, object);
          if (asyncIterator !== undefined) {
            const replaced = this.host.cx.tables.rewrites.replaceStmt(s, {
              ...s,
              right: asyncIterator,
            });
            return this.host.statement(replaced);
          }
          this.host.awaitLoop(
            s,
            d.target.name,
            left.keyword === "let",
            through,
            object,
          );
          return undefined;
        }
        // A class with a `[Symbol.iterator]` method is looped over through what it gives.
        const iterator =
          this.exprs().iteratorCall(s.right, object) ??
          this.exprs().embeddedIterated(s.right, object);
        if (iterator !== undefined) {
          const replaced = this.host.cx.tables.rewrites.replaceStmt(s, {
            ...s,
            right: iterator,
          });
          return this.host.statement(replaced);
        }
        // A loop borrows what it reads from as long as it runs, so it can't read a part of a
        // value made for the statement, which is gone before the first pass.
        // A reference reaches a value living elsewhere, wherever it came from.
        let root: Ref<Expr> = s.right;
        // A getter's result is made for the read, so the walk ends at it.
        while (
          !this.host.givesRef(root) &&
          ((root.kind === "member" && !this.host.calls().has(root)) ||
            root.kind === "index" ||
            root.kind === "nonNull")
        )
          root = root.kind === "nonNull" ? innerOf(root) : objectOf(root);
        if (
          root.id !== s.right.id &&
          !this.host.givesRef(root) &&
          root.kind !== "ident" &&
          root.kind !== "this" &&
          !stringLike(this.host.cx.tables.typing, object)
        ) {
          throw catalogued(
            "E0212",
            "control.loopTemporary",
            [],
            s.right.start,
            s.right.end,
          );
        }
        // A string gives each of its code points, as a string of its own.
        if (stringLike(this.host.cx.tables.typing, object)) {
          if (through !== "string")
            this.host.coercions().set(s.right, "string");
          this.host.pushScope(new Map<string, LocalId>());
          this.host.declare(
            d.target.name,
            "string",
            left.keyword === "let",
            false,
            { ...left },
            undefined,
            undefined,
          );
          this.host.enterTarget({ stmt: standIn(s), kind: "loop" as const });
          this.host.scoped(s.id, "body", s.body);
          this.host.leaveTarget();
          this.host.popScope();
          return undefined;
        }
        // A generator gives each value it yields, owned. Like JavaScript closing it when the
        // loop ends, the loop takes an owned generator over; one behind a `Mut` is lent.
        const yields = this.host.cx.tables.typing.yieldsOf(object);
        if (yields !== undefined) {
          if (
            isRefType(this.host.cx.tables.typing, through) &&
            !this.host.cx.tables.typing.rec(through).mutable
          )
            throw catalogued(
              "E0206",
              "control.forOfGeneratorRef",
              [],
              s.right.start,
              s.right.end,
            );
          // `yield*` passes on what `next(x)` sends this generator.
          const taken = this.host.cx.tables.typing.generatorSends(object);
          const sent = this.host.state.sends;
          if (
            d.target.name === "%" &&
            taken !== undefined &&
            (sent !== undefined
              ? !this.host.cx.tables.typing.fits(sent, taken)
              : this.host.cx.tables.typing.sentVoid(this.host.state.declared) &&
                !this.host.cx.tables.typing.hasUndefined(taken))
          )
            throw catalogued(
              "E0606",
              "control.yieldStarSends",
              [
                sent !== undefined
                  ? this.host.cx.tables.typing.show(sent)
                  : "void",
                this.host.cx.tables.typing.show(taken),
              ],
              s.right.start,
              s.right.end,
            );
          const error = this.host.cx.tables.typing.generatorThrows(object);
          if (error !== undefined)
            this.host.raise(s.right, error, "this generator");
          this.host.pushScope(new Map<string, LocalId>());
          this.host.declare(
            d.target.name,
            yields,
            left.keyword === "let",
            false,
            { ...left },
            undefined,
            undefined,
          );
          this.host.enterTarget(this.looping(s, object));
          this.host.scoped(s.id, "body", s.body);
          this.host.leaveTarget();
          this.host.popScope();
          return undefined;
        }
        // A fixed array's elements, as an array's: borrowed, or copies when they copy.
        if (o?.kind === "fixed") {
          this.host.pushScope(new Map<string, LocalId>());
          const elementType = o.element;
          const lentElement = this.host.lentElement(elementType);
          this.host.declare(
            d.target.name,
            lentElement,
            left.keyword === "let",
            false,
            { ...left },
            undefined,
            undefined,
          );
          this.host.enterTarget({ stmt: standIn(s), kind: "loop" as const });
          this.host.scoped(s.id, "body", s.body);
          this.host.leaveTarget();
          this.host.popScope();
          return undefined;
        }
        // A Map gives each entry as a `[key, value]` pair, and a Set each member, in insertion
        // order: each part borrowed, or a copy when it copies.
        if (o?.kind === "map" && o.dict === true)
          throw notIterable({ start: s.right.start, end: s.right.end });
        if (o?.kind === "map") {
          if (object !== through) this.host.coercions().set(s.right, object);
          const keyType = o.key;
          const valueType = o.value;
          const isSet = o.set === true;
          this.host.pushScope(new Map<string, LocalId>());
          const lentKey = this.host.lentElement(keyType);
          const lentValue = isSet ? lentKey : this.host.lentElement(valueType);
          const entry = isSet
            ? lentKey
            : this.host.cx.tables.typing.tupleType([lentKey, lentValue]);
          this.host.declare(
            d.target.name,
            entry,
            left.keyword === "let",
            false,
            { ...left },
            undefined,
            undefined,
          );
          this.host.enterTarget({ stmt: standIn(s), kind: "loop" as const });
          this.host.scoped(s.id, "body", s.body);
          this.host.leaveTarget();
          this.host.popScope();
          return undefined;
        }
        if (
          this.host.cx.tables.typing.isTuple(object) &&
          o?.kind === "object" &&
          o.match !== true
        ) {
          const lowered = this.host.tupleLoop(s, object as ObjectType);
          return this.host.statement(lowered);
        }
        if (this.host.cx.tables.typing.yieldsOf(object, true) !== undefined)
          throw catalogued(
            "E0119",
            "control.forOfAsyncGenerator",
            [],
            s.right.start,
            s.right.end,
          );
        if (o?.kind !== "array")
          throw catalogued(
            "E0119",
            "control.forOfIterable",
            [
              this.host.cx.tables.typing.show(object),
              declareAs(this.host.cx.tables.typing, object, s.right),
            ],
            s.right.start,
            s.right.end,
          );
        if (object !== through) this.host.coercions().set(s.right, object);
        this.host.pushScope(new Map<string, LocalId>());
        let elementType = o.element;
        if (s.mutable === true) {
          const kept = this.exprs().coercion().keptOrRead(s.right);
          const holder = this.host.cx.tables.typing.unfold(
            isRefType(this.host.cx.tables.typing, kept)
              ? this.host.cx.tables.typing.rec(kept).to
              : kept,
          );
          const kr = recOf(this.host.cx.tables.typing, holder);
          if (kr?.kind === "array") elementType = kr.element;
        }
        const soaInFrame =
          soaElementClass(this.host.cx.tables.typing, object) !== undefined &&
          (this.host.state.generatorType !== undefined ||
            this.host.f().async === true);
        const lentElement =
          s.mutable === true
            ? this.host.cx.tables.typing.refType(elementType, true)
            : soaInFrame
              ? elementType
              : this.host.lentElement(elementType);
        this.host.declare(
          d.target.name,
          lentElement,
          left.keyword === "let",
          false,
          { ...left },
          undefined,
          undefined,
        );
        this.host.enterTarget({ stmt: standIn(s), kind: "loop" as const });
        this.host.scoped(s.id, "body", s.body);
        this.host.leaveTarget();
        this.host.popScope();
        return undefined;
      }
      case "doWhile":
        this.host.enterTarget({ stmt: standIn(s), kind: "loop" as const });
        this.host.scoped(s.id, "body", s.body);
        this.host.leaveTarget();
        this.exprs().condition(s.cond);
        return undefined;
      case "switch": {
        let type: Type;
        try {
          type = this.exprs().read(s.discriminant);
        } catch (e) {
          if (!(e instanceof CompileError)) throw e;
          if (!this.host.recordBodyError(e)) throw e;
          type = this.host.cx.tables.typing.poisonType();
        }
        const poisonDisc = this.host.cx.tables.typing.isPoison(type);
        // Where a generic body itself is checked, `typeof` has every name it can give, so one it lacks
        // is wrong for each type argument.
        const named =
          s.discriminant.kind === "unary" &&
          s.discriminant.op === "typeof" &&
          !this.host.instance().concrete;
        const r = recOf(this.host.cx.tables.typing, type);
        const union = r?.kind === "union" ? (type as UnionType) : undefined;
        if (
          !poisonDisc &&
          r !== undefined &&
          union === undefined &&
          r.kind !== "literal" &&
          r.kind !== "brand"
        )
          throw unsupported("unsupported.comparisonsObjects", s.discriminant);
        const defaults = s.cases.filter((c) => c.test === undefined);
        if (defaults.length > 1)
          throw catalogued(
            "E0608",
            "control.switchDefaults",
            [],
            defaults[1]!.start,
            defaults[1]!.end,
          );
        if (!poisonDisc && s.jumpTable === true) {
          this.checkJumpTable(s, type);
        }
        // The case bodies share one scope, as in JavaScript, but any case may be entered
        // directly, skipping the bodies before it, so a binding one case declares is usable
        // only in that case.
        // A switch's cases share one scope, which no case's statements end.
        for (const c of s.cases) {
          const direct = c.body.find(
            (x) => x.kind === "let" && x.keyword === "await using",
          );
          if (direct !== undefined)
            throw catalogued(
              "E0411",
              "control.awaitUsingInCase",
              [],
              direct.start,
              direct.start + 11,
            );
        }
        this.host.pushScope(new Map<string, LocalId>());
        this.host.enterTarget({ stmt: standIn(s), kind: "switch" as const });
        // A case narrows a union for its body, and so do the cases that fall through into it.
        // `falling` is what holds for a body the previous one falls into, or null when it leaves.
        let falling: Facts | null = null;
        // What holds where every case before failed, which a `default` assumes, and the values
        // the cases list, which cover the discriminant's type when the switch is exhaustive.
        let rest: Facts | undefined = undefined;
        let keys = new Set<string>();
        for (const c of s.cases) {
          const before = new Set(this.host.innerLocals());
          let test: Type | undefined = undefined;
          let testFailed = false;
          if (c.test !== undefined) {
            try {
              test = this.exprs().value(c.test);
            } catch (e) {
              if (!(e instanceof CompileError)) throw e;
              if (!this.host.recordBodyError(e)) throw e;
              testFailed = true;
            }
          }
          const key =
            c.test !== undefined && !testFailed
              ? caseKey(this.host.cx.tables.typing, c.test, test)
              : undefined;
          if (key !== undefined) keys.add(key);
          // A literal case takes the discriminant's type, or its union's one number type.
          // A brand's cases are its base's values, as `===` compares them.
          const numbers =
            union !== undefined
              ? numberMembers(this.host.cx.tables.typing, union)
              : [this.host.cx.tables.typing.unbranded(type)];
          if (
            !poisonDisc &&
            test !== undefined &&
            test !== type &&
            numbers.length === 1 &&
            this.exprs().adapt(c.test!, numbers[0]!)
          )
            test = numbers[0]!;
          // A discriminant whose type is still open takes an integer case's.
          if (
            !poisonDisc &&
            test !== undefined &&
            test !== type &&
            isInteger(test) &&
            !this.exprs().literalOnly(s.discriminant, false) &&
            this.exprs().adapt(s.discriminant, test)
          )
            test = type;
          if (
            !poisonDisc &&
            test !== undefined &&
            !this.host.cx.tables.typing.isPoison(test) &&
            objectsMeet(this.host.cx.tables.typing, type, test)
          )
            throw unsupported("unsupported.comparisonsObjects", c.test!);
          if (
            !poisonDisc &&
            test !== undefined &&
            !this.host.cx.tables.typing.isPoison(test) &&
            test !== type
          ) {
            const loweredType = this.host.cx.tables.typing.lower(type);
            if (
              !comparable(this.host.cx.tables.typing, loweredType, test) &&
              (named ||
                (!this.host.ruledOut() &&
                  !argumentLiterals(
                    this.host.cx.tables,
                    this.host.state.instanceId,
                    loweredType,
                    test,
                  )))
            )
              throw catalogued(
                "E0112",
                "control.caseNotComparable",
                [
                  this.host.cx.tables.typing.show(test),
                  this.host.cx.tables.typing.show(type),
                ],
                c.test!.start,
                c.test!.end,
              );
          }
          let tested: Facts = new Map<string, Type>();
          if (c.test !== undefined && !poisonDisc && !testFailed) {
            const compared: Expr = {
              id: nextId(this.host.cx.tables.ids),
              kind: "binary",
              op: "===",
              left: cloneExpr(s.discriminant),
              right: cloneExpr(c.test),
              start: c.start,
              end: c.end,
            };
            const proven = this.host.proves(compared);
            tested = proven.yes;
            if (defaults.length > 0)
              rest =
                rest === undefined
                  ? proven.no
                  : meet(this.host.cx.tables.typing, rest, proven.no);
          } else if (rest !== undefined)
            tested = new Map<string, Type>([...rest]);
          const reaching: Facts =
            falling !== null
              ? either(this.host.cx.tables.typing, falling, tested)
              : tested;
          const mark = this.host.state.changed.length;
          this.host.assumeFacts(new Map<string, Type>([...reaching]));
          let ends: Facts;
          try {
            ends = this.host.statements(c.id, "body", c.body, false);
          } finally {
            this.host.forgetFacts();
          }
          for (const local of this.host.innerLocals())
            if (!before.has(local)) this.host.state.caseOnly.add(local);
          falling = this.host.leaves(c.body)
            ? null
            : this.host.fallingFacts(reaching, mark, ends);
        }
        if (
          defaults.length === 0 &&
          covered(this.host.cx.tables.typing, type, keys)
        )
          this.host.cx.exhaustive.add(standIn(s));
        const asksKind = s.cases.every((c) => {
          if (c.test === undefined) return true;
          const t = this.host.types().get(c.test);
          return t !== undefined && noNumber(this.host.cx.tables.typing, t);
        });
        if (asksKind) this.host.numberUnread(s.discriminant.id);
        this.host.leaveTarget();
        this.host.popScope();
        return undefined;
      }
      case "labeled": {
        if (this.host.state.targets.some((t) => t.label === s.label)) {
          throw catalogued(
            "E0402",
            "control.duplicateLabel",
            [s.label],
            s.start,
            s.start + s.label.length,
          );
        }
        let body: Ref<Stmt> = s.body;
        while (body.kind === "labeled") body = labeledOf(body);
        // A jump straight after a label is in no list, so nothing could be put before it.
        let lastAsync: string | undefined = undefined;
        for (let k = this.host.state.awaited.length; k > 0; k--) {
          const entry: Ref<Awaited> = this.host.state.awaited[k - 1]!;
          if (!this.syncDisposed.has(entry.local)) {
            lastAsync = entry.name;
            break;
          }
        }
        if (
          lastAsync !== undefined &&
          (body.kind === "return" ||
            body.kind === "break" ||
            body.kind === "continue")
        ) {
          throw catalogued(
            "E0412",
            "control.awaitUsingAfterLabel",
            [body.kind, lastAsync, s.label],
            body.start,
            body.end,
          );
        }
        const loop = ["while", "doWhile", "for", "forIn", "forOf"].includes(
          body.kind,
        )
          ? standIn(body)
          : undefined;
        this.host.enterTarget({
          stmt: standIn(s),
          kind: "label" as const,
          label: s.label,
          loop,
        });
        this.host.statement(s.body);
        this.host.leaveTarget();
        return undefined;
      }
      case "break":
      case "continue": {
        const target = this.host.jumpTarget(s);
        if (
          this.host.state.floors.length > 0 &&
          this.host.state.targets.findIndex((t) => t.stmt.id === target.id) <
            (this.host.state.floors.at(-1)! as i64)
        ) {
          throw catalogued(
            "E1102",
            "control.jumpOutOfComptime",
            [s.kind],
            s.start,
            s.end,
          );
        }
        this.host.jumps().setId(s.id, {
          id: target.id,
          start: target.start,
          end: target.end,
        });
        if (s.kind === "break") this.host.cx.broken.add(target);
        else this.host.cx.continued.add(target);
        return undefined;
      }
      case "throw":
        this.host.thrownAt(
          cloneStmt(s),
          { start: s.start, end: s.end },
          s.value,
        );
        return undefined;
      case "try": {
        // A destructured catch parameter is a variable named for its pattern, destructured at the
        // top of the handler as a declaration of it is.
        if (
          s.param !== undefined &&
          (s.param.kind === "array" || s.param.kind === "object") &&
          s.handler !== undefined
        ) {
          const held = patternText(s.param);
          const at = { start: s.param.start, end: s.param.end };
          const whole: Expr = {
            id: nextId(this.host.cx.tables.ids),
            kind: "ident",
            name: held,
            ...at,
          };
          const parts: Declarator = {
            id: nextId(this.host.cx.tables.ids),
            target: clonePattern(s.param),
            type: undefined,
            init: whole,
            ...at,
          };
          let handler: Stmt[] = [
            letOf(nextId(this.host.cx.tables.ids), "let", parts, at),
          ];
          for (const x of s.handler!) handler.push(cloneStmt(x));
          const lowered = this.host.cx.tables.rewrites.replaceStmt(s, {
            ...s,
            param: {
              id: nextId(this.host.cx.tables.ids),
              kind: "ident",
              name: held,
              ...at,
            },
            handler,
          });
          return this.host.statement(lowered);
        }
        // A loop in it may stop for other tasks with no `await`, and be cancelled there.
        const future = this.host.state.future;
        if (s.finalizer !== undefined && future !== undefined)
          this.finalizes(future);
        const yields = this.host.state.yields;
        // Without a catch, what the block raises goes on out, after the `finally`.
        if (s.handler === undefined) {
          this.host.state.finalizing++;
          this.host.scoped(s.id, "block", s.block);
          this.enterFinally(yields);
          this.host.scoped(s.id, "finalizer", s.finalizer!);
          this.host.state.finalizers.pop();
          this.host.state.finalizing--;
          return undefined;
        }
        if (s.finalizer !== undefined) this.host.state.finalizing++;
        if (
          s.paramType !== undefined &&
          !(
            s.paramType.kind === "ref" &&
            s.paramType.args.length === 0 &&
            (s.paramType.name === "unknown" || s.paramType.name === "any")
          )
        )
          throw catalogued(
            "E0004",
            "control.catchAnnotation",
            [],
            s.paramType.start,
            s.paramType.end,
          );
        // What the block raises goes to the catch, which takes the union of it.
        const blockErrorsBefore = this.host.cx.bodyErrors.length;
        this.host.state.handlers.push([]);
        this.host.scoped(s.id, "block", s.block);
        let sites = this.host.state.handlers.pop()!;
        const awaited =
          s.param !== undefined &&
          s.param.kind === "ident" &&
          s.param.name.startsWith(thrownName(""));
        // The try made around a route's handler or a doesNotThrow/doesNotReject assertion
        // catches whatever it throws, which may be nothing.
        const routed =
          s.param !== undefined &&
          s.param.kind === "ident" &&
          (s.param.name === "router error" ||
            s.param.name === "assert no throw");
        // A generic function parameterized by an error type (e.g. throws E where this instantiation
        // does not throw in this try block) needs no catch handler for this instantiation; leave
        // the shared AST intact so other instantiations still lower their catch handler.
        let hasNeverBinding = false;
        for (const t of this.host.instance().bindings.values())
          if (this.host.cx.tables.typing.isNever(t)) hasNeverBinding = true;
        if (
          sites.length === 0 &&
          this.host.instance().bindings.size > 0 &&
          (this.host.f().throws !== undefined || hasNeverBinding)
        ) {
          if (s.finalizer !== undefined) {
            this.enterFinally(yields);
            this.host.scoped(s.id, "finalizer", s.finalizer);
            this.host.state.finalizers.pop();
            this.host.state.finalizing--;
          }
          return undefined;
        }
        // The scope of an `await using` binding with nothing in it to throw needs no handler, and
        // is the block it would have been.
        if (sites.length === 0 && (awaited || routed)) {
          const tree = this.host.f().tree;
          const edited = this.host.cx.tables.rewrites.listIn(
            tree,
            s.id,
            "block",
          );
          this.host.cx.tables.rewrites.replaceStmt(s, {
            id: 0,
            kind: "block",
            body: s.block.map((x) => cloneStmt(x)),
            start: s.start,
            end: s.end,
          });
          if (edited !== undefined)
            this.host.cx.tables.rewrites.replaceList(
              tree,
              s.id,
              "body",
              edited.slice(),
            );
          return undefined;
        }
        let caughtFromError = false;
        if (sites.length === 0) {
          const never = catalogued(
            "E0603",
            "control.catchNeverRuns",
            [],
            s.start,
            s.start + 3,
          );
          if (this.host.cx.bodyErrors.length > blockErrorsBefore) {
            this.host.cx.bodyCauses.push([
              never.clone(),
              this.host.cx.bodyErrors[blockErrorsBefore]!.clone(),
            ]);
          } else {
            let callees: BodyId[] = [];
            const calls = this.host.instance().calls.clone();
            for (const at of calls.ids()) {
              const x = calls.spanById(at);
              if (x !== undefined && x.start >= s.start && x.end <= s.end)
                callees.push(
                  this.host.cx.tables.arenas.instanceOf(calls.getById(at)!)
                    .body,
                );
            }
            this.host.cx.tryCallees.push([never.clone(), callees]);
          }
          if (!this.host.recordBodyError(never)) throw never;
          caughtFromError = true;
        }
        // Such a scope only passes an error on, so where the function itself is what takes it, each
        // error is checked and converted where it is raised, as it would be with no scope there.
        const passing =
          awaited &&
          this.host.state.handlers.length === 0 &&
          this.host.state.inferring === undefined &&
          this.host.f().comptime === undefined &&
          this.host.state.comptimeDepth === 0;
        const errorType = this.host.state.errorType;
        const caught: Type = caughtFromError
          ? this.host.cx.tables.typing.poisonType()
          : passing && errorType !== undefined
            ? errorType
            : this.host.cx.tables.typing.unionType(sites.map(([, t]) => t));
        while (sites.length > 0) {
          const [at, from] = sites.shift()!;
          const span = { start: at.start, end: at.end };
          const throwing = at.kind === "throw";
          if (passing) this.host.raiseAt(at, span, from, "this", throwing);
          else this.host.raised(at, { from, to: caught }, true);
        }
        if (this.host.cx.tables.session.plain === true)
          this.host.instance().caught.setId(s.id, caught);
        else this.host.instance().caught.set(cloneStmt(s), caught);
        this.host.pushScope(new Map<string, LocalId>());
        if (s.param !== undefined) {
          if (s.param.kind !== "ident")
            throw unsupported("unsupported.destructuringPatterns", s.param);
          this.host.declare(
            s.param.name,
            caught,
            true,
            false,
            { ...s },
            undefined,
            s.param.start,
          );
        }
        this.host.statements(s.id, "handler", s.handler!, false);
        this.host.popScope();
        if (s.finalizer !== undefined) {
          this.enterFinally(yields);
          this.host.scoped(s.id, "finalizer", s.finalizer);
          this.host.state.finalizers.pop();
          this.host.state.finalizing--;
        }
        return undefined;
      }
      case "return": {
        // `return void f();` runs f, drops what it gives on purpose, and returns nothing.
        if (
          s.value !== undefined &&
          s.value.kind === "unary" &&
          s.value.op === "void"
        ) {
          const { start, end } = s.value;
          const run: Stmt = {
            id: nextId(this.host.cx.tables.ids),
            kind: "expr",
            expr: cloneExpr(s.value.operand),
            start,
            end,
          };
          this.host.cx.tables.discarded.addId(run.id);
          const declared = this.host.state.declared;
          const nothing: Expr | undefined =
            declared === undefined || declared === "void"
              ? undefined
              : {
                  id: nextId(this.host.cx.tables.ids),
                  kind: "ident",
                  name: "undefined",
                  start,
                  end,
                };
          const back: Stmt = {
            id: nextId(this.host.cx.tables.ids),
            kind: "return",
            value: nothing,
            start: s.start,
            end: s.end,
          };
          const block = this.host.cx.tables.rewrites.replaceStmt(s, {
            id: 0,
            kind: "block",
            body: [run, back],
            start: s.start,
            end: s.end,
          });
          return this.host.statement(block);
        }
        // A `return` in a match arm gives the arm its value, and never leaves the function.
        const armAt = this.host.state.targets.findLastIndex(
          (t) => t.kind === "arm",
        );
        if (s.musttail === true) {
          if (
            armAt >= 0 ||
            this.host.state.generatorType !== undefined ||
            this.host.f().async === true ||
            this.host.state.finalizing > 0
          )
            throw catalogued(
              "E0605",
              "control.musttailContext",
              [],
              s.start,
              s.end,
            );
          if (s.value === undefined || s.value.kind !== "call")
            throw catalogued(
              "E0605",
              "control.musttailNotCall",
              [],
              s.start,
              s.end,
            );
        }
        if (
          this.host.state.floors.length > 0 &&
          (armAt < 0 || armAt < (this.host.state.floors.at(-1)! as i64))
        ) {
          throw catalogued(
            "E1102",
            "control.returnOutOfComptime",
            [],
            s.start,
            s.end,
          );
        }
        if (armAt >= 0) {
          const wanted =
            this.host.state.targets[armAt as usize]!.wanted === true;
          const armId = this.host.state.targets[armAt as usize]!.stmt.id;
          const armStart = this.host.state.targets[armAt as usize]!.stmt.start;
          const armEnd = this.host.state.targets[armAt as usize]!.stmt.end;
          this.host
            .jumps()
            .setId(s.id, { id: armId, start: armStart, end: armEnd });
          if (wanted && s.value === undefined)
            throw catalogued(
              "E0605",
              "control.matchReturnNeedsValue",
              [],
              s.start,
              s.end,
            );
          // In TypeScript this would leave the function, which a return in an arm never does.
          if (!wanted && s.value !== undefined) {
            throw catalogued(
              "E0605",
              "control.matchReturnUnused",
              [],
              s.start,
              s.end,
            );
          }
          if (s.value !== undefined) {
            if (s.value.kind === "unary" && s.value.op === "await")
              this.awaiting(s.value);
            if (s.value.kind === "match")
              this.host.st.pausable.addId(s.value.id);
            const given = wanted
              ? this.exprs().value(s.value)
              : this.exprs().result(s.value);
            let target: Mut<Target> = this.host.state.targets[armAt as usize]!;
            if (target.gives !== undefined)
              target.gives.push([cloneExpr(s.value), given]);
          }
          return undefined;
        }
        if (this.host.state.generatorType !== undefined) {
          const returned = this.host.state.returned;
          const trait = this.host.state.returnedTrait;
          if (trait !== undefined && s.value !== undefined) {
            if (returned !== undefined) this.exprs().expect(s.value, returned);
            const t = this.exprs().value(s.value);
            const gives = this.givesTrait(
              s.value,
              t,
              trait,
              returned,
              "returns",
            );
            this.host.state.returned = gives;
            this.exprs().coerceAs(
              s.value,
              t,
              gives,
              "expr.returnNotAssignable",
              [],
            );
            return undefined;
          }
          // A type parameter standing for `void` returns nothing, once what gives it has run.
          if (
            s.value !== undefined &&
            returned === undefined &&
            trait === undefined &&
            this.exprs().voidStands()
          ) {
            const t = this.exprs().value(s.value);
            if (this.host.cx.tables.typing.lower(t) === "void")
              return undefined;
          }
          if (
            s.value !== undefined &&
            returned === undefined &&
            trait === undefined
          ) {
            const yielded = this.host.state.yielded;
            throw catalogued(
              "E0606",
              "control.generatorReturnType",
              [
                yielded !== undefined
                  ? this.host.cx.tables.typing.show(yielded)
                  : "T",
              ],
              s.value.start,
              s.value.end,
            );
          }
          const wanted = returned ?? trait;
          if (wanted === undefined) return undefined;
          if (s.value === undefined)
            throw catalogued(
              "E0101",
              "control.generatorReturnNeedsValue",
              [this.host.cx.tables.typing.show(wanted)],
              s.start,
              s.end,
            );
          this.exprs().expect(s.value, wanted);
          const t = this.exprs().value(s.value);
          this.exprs().coerceAs(
            s.value,
            t,
            wanted,
            "expr.returnNotAssignable",
            [],
          );
          return undefined;
        }
        if (
          s.value !== undefined &&
          s.value.kind === "call" &&
          s.value.callee.kind === "ident" &&
          s.value.callee.name === "promise settle" &&
          s.value.args.length === 1
        ) {
          const arg: Ref<Expr> = s.value.args[0]!;
          const t = this.exprs().result(arg);
          if (this.promises(t)) {
            const r = recOf(this.host.cx.tables.typing, t);
            const gives =
              r?.kind === "future" || r?.kind === "handle"
                ? r.gives
                : r?.kind === "dyn"
                  ? this.host.cx.tables.typing.promiseElement(r.of)
                  : undefined;
            this.host.exprsState.once.add(arg.id);
            const awaited: Expr = {
              id: this.nodeId(),
              kind: "unary",
              op: "await",
              operand: cloneExpr(arg),
              start: s.value.start,
              end: s.value.end,
            };
            if (gives === "void") {
              if (this.neverReturnsCall(arg)) {
                const exprStmt: Stmt = {
                  id: 0,
                  kind: "expr",
                  expr: awaited,
                  start: s.start,
                  end: s.end,
                };
                const made = this.host.cx.tables.rewrites.replaceStmt(
                  s,
                  exprStmt,
                );
                this.host.statement(made);
                this.host.cx.exhaustive.add(standIn(made));
                return undefined;
              }
              const block: Stmt = {
                id: 0,
                kind: "block",
                body: [
                  {
                    id: this.nodeId(),
                    kind: "expr",
                    expr: awaited,
                    start: s.start,
                    end: s.end,
                  },
                  {
                    id: this.nodeId(),
                    kind: "return",
                    value: undefined,
                    start: s.start,
                    end: s.end,
                  },
                ],
                start: s.start,
                end: s.end,
              };
              const made = this.host.cx.tables.rewrites.replaceStmt(s, block);
              return this.host.statement(made);
            }
            const made = this.host.cx.tables.rewrites.replaceStmt(s, {
              ...s,
              value: awaited,
            });
            return this.host.statement(made);
          }
          if (t === "void") {
            if (this.neverReturnsCall(arg)) {
              const exprStmt: Stmt = {
                id: 0,
                kind: "expr",
                expr: cloneExpr(arg),
                start: s.start,
                end: s.end,
              };
              const made = this.host.cx.tables.rewrites.replaceStmt(
                s,
                exprStmt,
              );
              this.exprs().receivers().dropped(arg);
              this.host.cx.exhaustive.add(standIn(made));
              return undefined;
            }
            const block: Stmt = {
              id: 0,
              kind: "block",
              body: [
                {
                  id: this.nodeId(),
                  kind: "expr",
                  expr: cloneExpr(arg),
                  start: s.start,
                  end: s.end,
                },
                {
                  id: this.nodeId(),
                  kind: "return",
                  value: undefined,
                  start: s.start,
                  end: s.end,
                },
              ],
              start: s.start,
              end: s.end,
            };
            const made = this.host.cx.tables.rewrites.replaceStmt(s, block);
            this.exprs().receivers().dropped(arg);
            if (made.kind === "block")
              return this.host.statement(made.body[1]!);
            return undefined;
          }
          this.host.exprsState.once.add(arg.id);
          const made = this.host.cx.tables.rewrites.replaceStmt(s, {
            ...s,
            value: cloneExpr(arg),
          });
          return this.host.statement(made);
        }
        if (
          s.value !== undefined &&
          s.value.kind === "unary" &&
          s.value.op === "await"
        )
          this.awaiting(s.value);
        if (s.value !== undefined && s.value.kind === "match")
          this.host.st.pausable.addId(s.value.id);
        if (this.host.f().self?.constructor === true && s.value !== undefined)
          throw catalogued(
            "E0605",
            "control.constructorReturnValue",
            [],
            s.start,
            s.end,
          );
        if (this.host.state.unset.size > 0)
          throw catalogued(
            "E0605",
            "control.constructorEarlyReturn",
            [],
            s.start,
            s.end,
          );
        const declared = this.host.state.declared;
        if (declared !== undefined && s.value !== undefined)
          this.exprs().expect(s.value, declared);
        // A field initializer's body is checked only for the type it gives, which the field holds
        // as the callable an arrow's signature describes.
        const fieldArrow =
          this.host.f().owner !== undefined &&
          this.host.f().name.endsWith(" initializer");
        // An arrow returned with no return type written is stored in the callable inferred below,
        // so it owns what it captures, as under a written function return type.
        if (
          declared === undefined &&
          s.value !== undefined &&
          s.value.kind === "arrow" &&
          !fieldArrow
        )
          this.host.exprsState.owning.add(s.value.id);
        // An arrow's expression body may be a call returning nothing.
        const type =
          s.value === undefined
            ? "void"
            : (s.musttail === true &&
                  s.value.kind === "call" &&
                  declared === "void") ||
                (s.value.id === this.host.f().closure?.value?.id &&
                  (s.value.kind === "call" || s.value.kind === "tagged"))
              ? this.exprs().result(s.value)
              : this.exprs().value(s.value);
        if (
          s.musttail === true &&
          s.value !== undefined &&
          s.value.kind === "call"
        ) {
          this.checkMusttail(s, s.value, type);
        }
        if (
          s.value !== undefined &&
          this.host.state.outerExprs !== undefined &&
          this.host.state.outerExprs!.ignored.has(s.value.id)
        )
          this.exprs().receivers().dropped(s.value);
        // A closure returned is boxed into the callable the function declares.
        // A generic function value is returned as it is, capturing nothing.
        const r = recOf(this.host.cx.tables.typing, type);
        // With no return type written, a closure returned makes the function give the stored
        // callable of its signature, as TypeScript infers the function type.
        let callable: Type | undefined = undefined;
        if (
          r?.kind === "closure" &&
          r.generic === undefined &&
          kindOf(this.host.cx.tables.typing, this.host.state.declared) !==
            "dyn" &&
          !fieldArrow
        ) {
          if (this.host.f().comptime === "const")
            throw catalogued(
              "E0801",
              "control.constFunctionArrow",
              [],
              s.value!.start,
              s.value!.end,
            );
          if (this.host.state.declared === undefined)
            callable = this.host.cx.tables.typing.heldArgument(type);
          if (
            callable === undefined ||
            kindOf(this.host.cx.tables.typing, callable) === "closure"
          )
            throw unsupported(
              "unsupported.functionsReturnedWithoutFunctionReturnType",
              s.value!,
            );
        }
        // A top-level const lives for the whole program, with no holder for the borrow checker
        // to follow what it borrows through.
        if (
          this.host.f().comptime === "const" &&
          s.value !== undefined &&
          r?.kind !== "ref" &&
          this.host.cx.tables.typing.holdsRef(type)
        )
          throw unsupported(
            "unsupported.topLevelConstsHoldingReferences",
            s.value,
          );
        const family = this.host.state.family;
        const trait = this.host.state.trait;
        if (
          this.host.state.declared === undefined &&
          family === undefined &&
          trait === undefined
        ) {
          this.host.state.returnSites.push({
            stmt: cloneStmt(s),
            value: s.value === undefined ? undefined : cloneExpr(s.value),
            type,
            callable,
          });
          return undefined;
        }
        // Returns of different regexes give any regex, as TypeScript infers 'RegExp'.
        if (
          this.host.state.declared === undefined &&
          kindOf(this.host.cx.tables.typing, this.host.state.inferred) ===
            "regex" &&
          r?.kind === "regex" &&
          this.host.state.inferred !== type
        )
          this.host.state.inferred = ANY_REGEX;
        const expected =
          this.host.state.declared ?? this.host.state.inferred ?? callable;
        // A subclass's copy of a member returning `this` must give back the subclass.
        const ownType = this.host.f().self?.type;
        const inherits =
          this.host.f().copyOf !== undefined && selfTyped(this.host.f());
        if (
          s.value?.kind === "this" &&
          expected !== undefined &&
          isClassType(this.host.cx.tables.typing, expected) &&
          isClassType(this.host.cx.tables.typing, type) &&
          this.host.cx.tables.typing.derives(type, expected)
        )
          throw catalogued(
            "E0704",
            "control.thisAsBase",
            [
              this.host.cx.tables.typing.show(type),
              this.host.cx.tables.typing.show(expected),
            ],
            s.value.start,
            s.value.end,
          );
        // An earlier return decided the type, so a later value it would take fields from is refused.
        if (
          this.host.state.declared === undefined &&
          this.host.state.inferred !== undefined &&
          s.value !== undefined &&
          !this.meetsReturn() &&
          this.host.cx.tables.typing.sheds(type, this.host.state.inferred!)
        )
          throw catalogued(
            "E0101",
            "control.returnLosesFields",
            [
              this.host.cx.tables.typing.show(type),
              this.host.cx.tables.typing.show(this.host.state.inferred!),
            ],
            s.value.start,
            s.value.end,
          );
        if (expected !== undefined && s.value !== undefined) {
          if (!inherits)
            this.exprs().coerceAs(
              s.value,
              type,
              expected,
              "expr.returnNotAssignable",
              [],
            );
          else
            this.exprs().coerceAs(
              s.value,
              type,
              expected,
              "expr.returnNotAssignableInherited",
              [this.host.cx.tables.typing.show(ownType!)],
            );
        } else if (expected !== undefined && type !== expected)
          throw catalogued(
            "E0101",
            inherits
              ? "expr.returnNotAssignableInherited"
              : "expr.returnNotAssignable",
            inherits
              ? [
                  this.host.cx.tables.typing.show(type),
                  this.host.cx.tables.typing.show(expected),
                  this.host.cx.tables.typing.show(ownType!),
                ]
              : [
                  this.host.cx.tables.typing.show(type),
                  this.host.cx.tables.typing.show(expected),
                ],
            s.start,
            s.end,
          );
        const bound =
          r?.kind === "param"
            ? recOf(this.host.cx.tables.typing, r.bound)
            : undefined;
        const passedOn =
          bound?.kind === "function" && bound.generic !== undefined;
        if (
          family !== undefined &&
          !passedOn &&
          !(r?.kind === "closure" && r.generic !== undefined)
        )
          throw catalogued(
            "E0101",
            "control.genericFunctionReturn",
            [
              this.host.cx.tables.typing.show(type),
              this.host.cx.tables.typing.show(family),
            ],
            s.value !== undefined ? s.value.start : s.start,
            s.value !== undefined ? s.value.end : s.end,
          );
        const reason =
          trait !== undefined
            ? unsatisfied(
                type,
                trait,
                this.host.members(),
                s.value !== undefined
                  ? { start: s.value.start, end: s.value.end }
                  : { start: s.start, end: s.end },
              )
            : undefined;
        if (reason !== undefined)
          throw catalogued(
            "E0101",
            "control.returnInterfaceReason",
            [
              this.host.cx.tables.typing.show(type),
              this.host.cx.tables.typing.rec(this.host.state.trait!).name,
              reason,
            ],
            s.value !== undefined ? s.value.start : s.start,
            s.value !== undefined ? s.value.end : s.end,
          );
        this.host.state.inferred = expected ?? type;
        return undefined;
      }
    }
    return undefined;
  }

  // Resolves the inferred return type of an unannotated function, arrow, or method across every
  // `return` statement in its body, computing their union when they differ and coercing each
  // returned expression into that unified type.
  /** @throws {CompileError} */
  resolveInferredReturn(this: Mut<this>): void {
    const sites: ReturnSite[] = this.host.state.returnSites.slice();
    if (sites.length === 0 || this.host.state.declared !== undefined) return;
    if (this.host.state.stopped) {
      this.host.state.inferred = sites[0]!.callable ?? sites[0]!.type;
      return;
    }
    if (sites.length === 1) {
      const site: Ref<ReturnSite> = sites[0]!;
      const target = site.callable ?? site.type;
      if (site.callable !== undefined && site.value !== undefined) {
        this.exprs().coerceAs(
          site.value,
          site.type,
          site.callable,
          "expr.returnNotAssignable",
          [],
        );
      }
      this.host.state.inferred = target;
      return;
    }
    let effective: Type[] = sites.map((s) => s.callable ?? s.type);
    let fromTypes: Type[] = sites.map((s) => s.type);
    if (effective.every((t) => t === "never")) {
      this.host.state.inferred = "never";
      return;
    }
    const first = effective.find((t) => t !== "never")!;
    if (effective.every((t) => t === "void" || t === "never")) {
      this.host.state.inferred = "void";
      return;
    }
    for (let i: usize = 0; i < effective.length; i++) {
      if (effective[i] === "never") continue;
      if ((effective[i]! === "void") !== (first === "void")) {
        const at: Span =
          sites[i]!.value !== undefined
            ? { start: sites[i]!.value!.start, end: sites[i]!.value!.end }
            : { start: sites[i]!.stmt.start, end: sites[i]!.stmt.end };
        throw catalogued(
          "E0101",
          "expr.returnNotAssignable",
          [
            this.host.cx.tables.typing.show(effective[i]!),
            this.host.cx.tables.typing.show(first),
          ],
          at.start,
          at.end,
        );
      }
    }
    if (
      effective.every(
        (t) => t === "never" || isText(this.host.cx.tables.typing, t),
      ) &&
      effective.some((t) => t !== "never" && t !== first)
    ) {
      for (let i: usize = 0; i < effective.length; i++)
        if (effective[i] !== "never") effective[i] = "string";
    } else {
      for (let i: usize = 0; i < effective.length; i++) {
        for (let j: usize = i + 1; j < effective.length; j++) {
          if (effective[i] === effective[j]) continue;
          if (!isNumeric(effective[i]!) || !isNumeric(effective[j]!)) continue;
          const ui = this.host.cx.tables.typing.unbranded(effective[i]!);
          const uj = this.host.cx.tables.typing.unbranded(effective[j]!);
          if (
            sites[j]!.callable === undefined &&
            sites[j]!.value !== undefined &&
            this.exprs().adapt(sites[j]!.value!, ui)
          ) {
            effective[j] = ui;
            fromTypes[j] = ui;
          } else if (
            sites[i]!.callable === undefined &&
            sites[i]!.value !== undefined &&
            this.exprs().adapt(sites[i]!.value!, uj)
          ) {
            effective[i] = uj;
            fromTypes[i] = uj;
          }
        }
      }
    }
    const hasRef = effective.some((t) =>
      isRefType(this.host.cx.tables.typing, t),
    );
    if (hasRef) {
      const hasNonNullOwned = effective.some(
        (t) =>
          t !== "null" &&
          t !== "never" &&
          !isRefType(this.host.cx.tables.typing, t),
      );
      if (hasNonNullOwned) {
        for (let i: usize = 0; i < effective.length; i++) {
          if (
            isRefType(this.host.cx.tables.typing, effective[i]!) &&
            sites[i]!.value !== undefined
          ) {
            const out = this.exprs()
              .coercion()
              .copiedOut(sites[i]!.value!, effective[i]!);
            effective[i] = out;
            fromTypes[i] = out;
          }
        }
      } else {
        let pointees: Type[] = [];
        let allMut = true;
        for (const t of effective) {
          if (!isRefType(this.host.cx.tables.typing, t)) continue;
          const r = this.host.cx.tables.typing.rec(t as RefType);
          pointees.push(r.to);
          if (!r.mutable) allMut = false;
        }
        const firstPointee = pointees[0]!;
        const samePointee = pointees.every(
          (p) =>
            this.host.cx.tables.typing.lower(p) ===
            this.host.cx.tables.typing.lower(firstPointee),
        );
        if (samePointee) {
          const shared = allMut
            ? effective.find((t) => isRefType(this.host.cx.tables.typing, t))!
            : this.host.cx.tables.typing.refType(firstPointee, false);
          for (let i: usize = 0; i < effective.length; i++) {
            if (isRefType(this.host.cx.tables.typing, effective[i]!))
              effective[i] = shared;
          }
        } else {
          const common = this.host.cx.tables.typing.unionType(pointees);
          const shared = this.host.cx.tables.typing.refType(common, false);
          for (let i: usize = 0; i < effective.length; i++) {
            if (isRefType(this.host.cx.tables.typing, effective[i]!))
              effective[i] = shared;
          }
        }
      }
    }
    const unified = effective.find((t) => t !== "never")!;
    let target: Type = unified;
    let metExpected = false;
    if (this.meetsReturn() && this.host.f().async !== true) {
      const expFn = this.host.f().closure!.expected!;
      const metReturns = this.host.cx.tables.typing.rec(expFn).returns;
      if (
        metReturns !== "void" &&
        effective.every(
          (t) =>
            t === "never" || this.host.cx.tables.typing.fits(t, metReturns),
        )
      ) {
        target = metReturns;
        metExpected = true;
      }
    }
    if (
      !metExpected &&
      !effective.every((t) => t === "never" || t === unified)
    ) {
      const hasNull = effective.includes("null");
      const openParam = (t: Type): boolean => {
        if (typeof t === "string") return false;
        const r = this.host.cx.tables.typing.rec(t);
        return (
          r.kind === "param" &&
          (r.bound === undefined ||
            this.host.cx.tables.typing.kindOf(r.bound) !== "object")
        );
      };
      for (let i: usize = 0; i < effective.length; i++) {
        const t = effective[i]!;
        if (t === "never") continue;
        const kind =
          typeof t === "string" ? t : this.host.cx.tables.typing.kindOf(t);
        const at: Span =
          sites[i]!.value !== undefined
            ? { start: sites[i]!.value!.start, end: sites[i]!.value!.end }
            : { start: sites[i]!.stmt.start, end: sites[i]!.stmt.end };
        if (kind === "closure")
          throw unsupported("unsupported.unionsHoldingFunctions", at);
        if (kind === "interface" || (openParam(t) && !hasNull)) {
          const other =
            effective.find((x) => x !== "never" && x !== t) ?? unified;
          throw catalogued(
            "E0101",
            "expr.returnNotAssignable",
            [
              this.host.cx.tables.typing.show(t),
              this.host.cx.tables.typing.show(other),
            ],
            at.start,
            at.end,
          );
        }
      }
      target = this.host.cx.tables.typing.unionType(effective);
    }
    const ownType = this.host.f().self?.type;
    const inherits =
      this.host.f().copyOf !== undefined && selfTyped(this.host.f());
    for (let i: usize = 0; i < sites.length; i++) {
      const site: Ref<ReturnSite> = sites[i]!;
      const from = fromTypes[i]!;
      if (
        site.value?.kind === "this" &&
        isClassType(this.host.cx.tables.typing, target) &&
        isClassType(this.host.cx.tables.typing, site.type) &&
        this.host.cx.tables.typing.derives(site.type, target)
      ) {
        throw catalogued(
          "E0704",
          "control.thisAsBase",
          [
            this.host.cx.tables.typing.show(site.type),
            this.host.cx.tables.typing.show(target),
          ],
          site.value.start,
          site.value.end,
        );
      }
      if (site.value !== undefined && from !== "never" && from !== target) {
        if (!inherits)
          this.exprs().coerceAs(
            site.value,
            from,
            target,
            "expr.returnNotAssignable",
            [],
          );
        else
          this.exprs().coerceAs(
            site.value,
            from,
            target,
            "expr.returnNotAssignableInherited",
            [this.host.cx.tables.typing.show(ownType!)],
          );
      }
    }
    this.host.state.inferred = target;
  }

  // Whether a call's callee always diverges (throws/panics/loops forever without returning),
  // used when a void-inferred callback in `.catch` / `.then` only throws.
  private neverReturnsCall(this: Mut<this>, arg: Ref<Expr>): boolean {
    const targetId = this.host.calls().get(arg);
    if (targetId === undefined) return false;
    const body = this.host.cx.tables.arenas.bodyOf(
      this.host.cx.tables.arenas.instanceOf(targetId).body,
    );
    return alwaysThrows(
      this.host.cx.tables.arenas.treeOf(body.tree),
      this.host.cx.broken,
      this.host.cx.continued,
      this.host.cx.exhaustive,
    );
  }

  // Whether an array's element is a stored `Promise<T>`, or the future one async function gives,
  // as an array literal of its calls holds.
  private promises(this: Mut<this>, element: Type): boolean {
    const r = recOf(this.host.cx.tables.typing, element);
    if (r?.kind === "future" || r?.kind === "handle") return true;
    return (
      r?.kind === "dyn" &&
      this.host.cx.tables.typing.promiseElement(r.of) !== undefined
    );
  }

  // `for await (const x of promises)` over an owned array awaits each element in order, as
  // `for (let % promises = promises; % promises.length > 0;) { const % promise = % promises.shift()!;
  // const x = await % promise; ... }` does. Awaiting takes each promise, so the loop takes the array.
  // ponytail: shift() makes the loop quadratic in the array's length; pop a reversed copy if long arrays matter.
  private awaitEach(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
    target: Pattern,
    mutable: boolean,
  ): Stmt {
    const at = { start: s.right.start, end: s.right.end };
    const length: Expr = {
      id: this.nodeId(),
      kind: "member",
      object: this.ident("% promises", at),
      name: "length",
      optional: false,
      ...at,
    };
    const test: Expr = {
      id: this.nodeId(),
      kind: "binary",
      op: ">",
      left: length,
      right: { id: this.nodeId(), kind: "int", value: 0n, ...at },
      ...at,
    };
    const shift: Expr = {
      id: this.nodeId(),
      kind: "member",
      object: this.ident("% promises", at),
      name: "shift",
      optional: false,
      ...at,
    };
    const next: Expr = {
      id: this.nodeId(),
      kind: "nonNull",
      expr: {
        id: this.nodeId(),
        kind: "call",
        callee: shift,
        typeArgs: [],
        args: [],
        optional: false,
        ...at,
      },
      redundant: false,
      ...at,
    };
    const awaited: Expr = {
      id: this.nodeId(),
      kind: "unary",
      op: "await",
      operand: this.ident("% promise", at),
      ...at,
    };
    const each: Pattern = {
      id: this.nodeId(),
      kind: "ident",
      name: "% promise",
      ...at,
    };
    let body: Stmt[] = [
      this.binding("const", each, next, at),
      this.binding(mutable ? "let" : "const", target, awaited, at),
    ];
    for (const b of s.body) body.push(cloneStmt(b));
    const all: Pattern = {
      id: this.nodeId(),
      kind: "ident",
      name: "% promises",
      ...at,
    };
    const init = this.binding("let", all, cloneExpr(s.right), at);
    return this.host.cx.tables.rewrites.replaceStmt(s, {
      id: 0,
      kind: "for",
      init,
      test,
      update: undefined,
      body,
      start: s.start,
      end: s.end,
    });
  }

  private nodeId(this: Mut<this>): usize {
    return nextId(this.host.cx.tables.ids);
  }

  private ident(this: Mut<this>, name: string, at: Ref<Span>): Expr {
    return {
      id: this.nodeId(),
      kind: "ident",
      name,
      start: at.start,
      end: at.end,
    };
  }

  private binding(
    this: Mut<this>,
    keyword: "let" | "const",
    target: Pattern,
    init: Expr,
    at: Ref<Span>,
  ): Stmt {
    const { start, end } = at;
    return {
      id: this.nodeId(),
      kind: "let",
      keyword,
      declarations: [
        { id: this.nodeId(), target, type: undefined, init, start, end },
      ],
      start,
      end,
    };
  }

  // `for await`: an async generator gives each value it yields, as a generator's loop does, and
  // a Channel each value it receives until it is closed and drained.
  /** @throws {CompileError} */
  awaitLoop(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
    name: string,
    mutable: boolean,
    through: Type,
    object: Type,
  ): void {
    const yields = this.host.cx.tables.typing.yieldsOf(object, true);
    const o = recOf(this.host.cx.tables.typing, object);
    const channel =
      o?.kind === "block" && o.which === "Channel"
        ? this.host.cx.tables.typing.lowerKeepingBrands(o.of, true)
        : undefined;
    if (yields === undefined && channel === undefined) {
      throw catalogued(
        "E0119",
        "control.forAwaitIterable",
        [this.host.cx.tables.typing.show(through)],
        s.right.start,
        s.right.end,
      );
    }
    if (
      yields !== undefined &&
      isRefType(this.host.cx.tables.typing, through) &&
      !this.host.cx.tables.typing.rec(through).mutable
    )
      throw catalogued(
        "E0206",
        "control.forAwaitGeneratorRef",
        [],
        s.right.start,
        s.right.end,
      );
    const error = this.host.cx.tables.typing.generatorThrows(object);
    if (error !== undefined) this.host.raise(s.right, error, "this generator");
    this.host.pushScope(new Map<string, LocalId>());
    this.host.declare(
      name,
      yields ?? channel!,
      mutable,
      false,
      cloneStmt(s.left as Stmt),
      undefined,
      undefined,
    );
    this.host.enterTarget({ stmt: standIn(s), kind: "loop" as const });
    this.host.scoped(s.id, "body", s.body);
    this.host.leaveTarget();
    this.host.popScope();
  }

  // Whether the function type a closure meets says what it returns, which is then declared.
  private meetsReturn(this: Mut<this>): boolean {
    const met = this.host.f().closure?.expected;
    if (met === undefined) return false;
    const returns = this.host.cx.tables.typing.rec(met).returns;
    // One of `void` may only mean that nothing says yet, as for an array method's callback.
    if (returns === "void")
      return !(
        this.host.cx.tables.typing.openThrows.has(met) ||
        this.host.cx.tables.typing.openReturns.has(met)
      );
    return this.host.cx.tables.typing.kindOf(returns) !== "param";
  }

  // The `this.x` a statement assigns, when it is a plain assignment to one of the class's
  // own fields. A setter is a method, which can't run until every field is set.
  // `yield v;`: the generator gives `v` and stops until `next()` is called again. It runs as
  // a statement of its own, or as all of a declaration's initializer or an assignment's value,
  // so nothing the statement made is pending across it. Its value is what `next(x)` sends.
  /** @throws {CompileError} */
  yielding(this: Mut<this>, e: Ref<Extract<Expr, { kind: "yield" }>>): Type {
    if (this.host.state.generatorType === undefined)
      throw catalogued(
        "E0606",
        "expr.yieldOutsideGenerator",
        [],
        e.start,
        e.end,
      );
    if (
      this.host.st.yieldable.has(e) &&
      this.host.state.sends === undefined &&
      !this.exprs().voidStands()
    ) {
      const sofar = this.host.state.yielded;
      throw catalogued(
        "E0606",
        "control.yieldSentType",
        [sofar !== undefined ? this.host.cx.tables.typing.show(sofar) : "T"],
        e.start,
        e.end,
      );
    }
    if (this.host.st.matching.some((ok) => !ok))
      throw catalogued(
        "E0801",
        "control.pausingMatch",
        ["yield"],
        e.start,
        e.end,
      );
    if (this.host.state.finalizers.length > 0)
      throw unsupported("unsupported.yieldStatementsInFinally", e);
    if (e.delegate) throw unsupported("unsupported.yieldStar", e);
    if (e.value === undefined)
      throw catalogued("E0606", "control.yieldNeedsValue", [], e.start, e.end);
    const yielded = this.host.state.yielded;
    if (yielded !== undefined) this.exprs().expect(e.value, yielded);
    const t = this.exprs().value(e.value);
    const now = this.host.state.yielded;
    const trait = this.host.state.yieldedTrait;
    const gives =
      trait !== undefined
        ? this.givesTrait(e.value, t, trait, now, "yields")
        : now !== undefined
          ? now
          : this.host.cx.tables.typing.widenLet(t);
    this.host.state.yielded = gives;
    // Each closure has a type of its own, which only a written return type joins.
    if (
      now !== undefined &&
      now !== t &&
      kindOf(this.host.cx.tables.typing, now) === "closure" &&
      kindOf(this.host.cx.tables.typing, t) === "closure"
    ) {
      const held = this.host.cx.tables.typing.heldArgument(now);
      const alike = held === this.host.cx.tables.typing.heldArgument(t);
      throw catalogued(
        "E0101",
        alike ? "control.yieldClosures" : "control.yieldClosuresApart",
        alike
          ? [
              this.host.state.generatorName,
              this.host.cx.tables.typing.show(held),
            ]
          : [
              this.host.cx.tables.typing.show(now),
              this.host.cx.tables.typing.show(t),
            ],
        e.value.start,
        e.value.end,
      );
    }
    if (
      this.host.f().async === true &&
      this.host.cx.tables.typing.holdsRef(gives)
    )
      throw unsupported("unsupported.generatorsYieldingReferences", e.value);
    this.host.state.yields++;
    // One stopped in a loop whose own generator may throw as it ends runs a `catch` around that too.
    if (
      this.host.state.finalizing > 0 ||
      this.host.state.targets.some((t) => t.ends === true)
    )
      this.finalizes(this.host.state.generatorType!);
    // An earlier `yield` decided the type, as an earlier return does.
    if (
      now !== undefined &&
      this.host.f().returnType === undefined &&
      this.host.cx.tables.typing.sheds(t, now)
    )
      throw catalogued(
        "E0101",
        "control.yieldLosesFields",
        [
          this.host.cx.tables.typing.show(t),
          this.host.cx.tables.typing.show(now),
        ],
        e.value.start,
        e.value.end,
      );
    const key = this.host.state.yieldsVoid
      ? "expr.generatorYieldsVoid"
      : "expr.generatorYields";
    this.exprs().coerceAs(e.value, t, gives, key, [
      this.host.state.generatorName,
    ]);
    // `throw(e)` raises its error here, where the generator stopped.
    const error = this.host.state.errorType;
    if (this.host.f().async !== true && error !== undefined)
      this.host.raise(e, error, "'throw()' into this generator");
    return this.host.state.sends ?? "void";
  }

  // The one type a generator declared to yield or return the interface `trait` gives: `had` when
  // an earlier `yield` or `return` decided it, and otherwise what this value is, which must have
  // the interface.
  /** @throws {CompileError} */
  private givesTrait(
    this: Mut<this>,
    e: Ref<Expr>,
    t: Type,
    trait: InterfaceType,
    had: Type | undefined,
    verb: string,
  ): Type {
    if (had !== undefined && this.host.cx.tables.typing.fits(t, had))
      return had;
    const gives = this.host.cx.tables.typing.widenLet(t);
    const name = this.host.cx.tables.typing.rec(trait).name;
    const reason = unsatisfied(gives, trait, this.host.members(), {
      start: e.start,
      end: e.end,
    });
    if (reason !== undefined)
      throw catalogued(
        "E0101",
        "control.generatorGivesReason",
        [this.host.cx.tables.typing.show(gives), name, verb, reason],
        e.start,
        e.end,
      );
    if (had === undefined) return gives;
    if (kindOf(this.host.cx.tables.typing, gives) === "generator")
      throw catalogued(
        "E0101",
        this.host.cx.tables.typing.yieldsOf(gives, true) !== undefined
          ? "control.oneAsyncGenerator"
          : "control.oneGenerator",
        [verb],
        e.start,
        e.end,
      );
    throw catalogued(
      "E0101",
      this.host.cx.tables.typing.generated(trait)
        ? "control.oneIterable"
        : "control.oneOfInterface",
      [
        name,
        verb,
        this.host.cx.tables.typing.show(had),
        this.host.cx.tables.typing.show(gives),
      ],
      e.start,
      e.end,
    );
  }

  // An `await` written as a statement of its own, or as all of a declaration's initializer,
  // an assignment's value or a return's: one the state machine can stop at with nothing else
  // of the statement pending.
  /** @throws {CompileError} */
  awaiting(this: Mut<this>, e: Ref<Expr>) {
    if (this.host.f().async !== true) return;
    if (this.host.st.matching.some((ok) => !ok))
      throw catalogued(
        "E0801",
        "control.pausingMatch",
        ["await"],
        e.start,
        e.end,
      );
    if (this.host.state.finalizing > 0) {
      const future = this.host.state.future;
      const generator = this.host.state.generatorType;
      if (future !== undefined) this.finalizes(future);
      else if (generator !== undefined) this.finalizes(generator);
    }
    this.host.st.awaitable.add(cloneExpr(e));
  }

  // Starts the `finally` of a `try` with `yields` checked before it.
  private enterFinally(this: Mut<this>, yields: usize): void {
    this.host.state.finalizers.push({
      targets: this.host.state.targets.length,
      handlers: this.host.state.handlers.length,
      yields: this.host.state.yields > yields,
    });
  }

  // A loop over a value of type `over`, as a jump's target.
  private looping(this: Ref<this>, s: Ref<Stmt>, over: Type): Target {
    return {
      stmt: standIn(s),
      kind: "loop",
      ends:
        (this.host.state.handlers.length > 0 || this.host.f().async === true) &&
        this.host.cx.tables.typing.generatorThrows(over) !== undefined,
    };
  }

  // Verifies `@jumpTable switch (...)` has an integer discriminant and dense constant integer cases.
  /** @throws {CompileError} */
  private checkJumpTable(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "switch" }>>,
    discType: Type,
  ): void {
    const loweredDisc = this.host.cx.tables.typing.lower(discType);
    if (!isInteger(loweredDisc))
      throw catalogued(
        "E0608",
        "control.jumpTableDiscriminant",
        [this.host.cx.tables.typing.show(discType)],
        s.discriminant.start,
        s.discriminant.end,
      );
    let seen = new Set<string>();
    let minVal: bigint = 0n;
    let maxVal: bigint = 0n;
    let count: usize = 0;
    for (const c of s.cases) {
      if (c.test === undefined) continue;
      const v = constIntCase(c.test);
      if (v === undefined)
        throw catalogued(
          "E0608",
          "control.jumpTableCase",
          [],
          c.test.start,
          c.test.end,
        );
      const key = `${v}`;
      if (seen.has(key)) continue;
      seen.add(key);
      if (count === 0) {
        minVal = v;
        maxVal = v;
      } else {
        if (v < minVal) minVal = v;
        if (v > maxVal) maxVal = v;
      }
      count++;
    }
    if (count < 2)
      throw catalogued("E0608", "control.jumpTableSparse", [], s.start, s.end);
    const span = maxVal - minVal + 1n;
    if (span <= 0n || span > 4096n || (span > BigInt(count) * 2n && span > 16n))
      throw catalogued("E0608", "control.jumpTableSparse", [], s.start, s.end);
  }

  private isTailScalar(this: Mut<this>, t: Type, allowVoid: boolean): boolean {
    if (isRefType(this.host.cx.tables.typing, t)) return true;
    const l = this.host.cx.tables.typing.lower(t);
    if (l === "void") return allowVoid;
    if (l === "boolean" || l === "f32" || l === "f64" || isInteger(l))
      return true;
    const rec = recOf(this.host.cx.tables.typing, l);
    return rec?.kind === "pointer";
  }

  private sameTailType(this: Mut<this>, a: Type, b: Type): boolean {
    const la = this.host.cx.tables.typing.lower(a);
    const lb = this.host.cx.tables.typing.lower(b);
    const aPtr =
      isRefType(this.host.cx.tables.typing, a) ||
      recOf(this.host.cx.tables.typing, la)?.kind === "pointer";
    const bPtr =
      isRefType(this.host.cx.tables.typing, b) ||
      recOf(this.host.cx.tables.typing, lb)?.kind === "pointer";
    if (aPtr && bPtr) return true;
    return la === lb;
  }

  private showTailSig(this: Mut<this>, ps: Ref<Type[]>, ret: Type): string {
    let parts: string[] = [];
    for (const p of ps) parts.push(this.host.cx.tables.typing.show(p));
    return `(${parts.join(", ")}) => ${this.host.cx.tables.typing.show(ret)}`;
  }

  // Verifies `@musttail return call(...)`: matching signature, scalar/ref ABI, no pending drops,
  // and no references to locals in the current frame.
  /** @throws {CompileError} */
  private checkMusttail(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "return" }>>,
    call: Ref<Extract<Expr, { kind: "call" }>>,
    callReturnType: Type,
  ): void {
    const callerThrows =
      this.host.f().throws !== undefined ||
      this.host.instance().throws !== undefined;
    if (callerThrows)
      throw catalogued(
        "E0605",
        "control.musttailThrows",
        [],
        s.start,
        s.end,
      );
    const callerIsMethod = this.host.f().self !== undefined;
    const callerIsClosure = this.host.f().closure !== undefined;
    const callerOwnedSelf = this.host.f().self?.owned === true;
    const callerSelfType = this.host.f().self?.type;
    if (
      callerOwnedSelf &&
      callerSelfType !== undefined &&
      needsDrop(this.host.cx.tables.typing, callerSelfType)
    )
      throw catalogued(
        "E0605",
        "control.musttailDrop",
        ["this"],
        s.start,
        s.end,
      );
    const isPlainFn = !callerIsClosure && !callerIsMethod;
    const callerHasEnv =
      callerIsClosure ||
      this.host.f().tailcall === true ||
      this.host.instance().tailEnv === true;
    this.host.instance().hasMusttail = true;

    let callerParams: Type[] = [];
    {
      const fInst = this.host.cx.tables.arenas.instanceOf(
        this.host.state.instanceId,
      );
      const fBody = this.host.cx.tables.arenas.bodyOf(fInst.body);
      for (const p of fBody.params) {
        if (p.comptime) continue;
        const lid = fInst.locals.get(p);
        if (lid !== undefined)
          callerParams.push(this.host.cx.tables.arenas.localOf(lid).type);
      }
    }
    const callerReturn = this.host.state.declared ?? callReturnType;

    for (const p of callerParams) {
      if (!this.isTailScalar(p, false))
        throw catalogued(
          "E0605",
          "control.musttailScalar",
          [this.host.cx.tables.typing.show(p)],
          s.start,
          s.end,
        );
    }
    if (!this.isTailScalar(callerReturn, true))
      throw catalogued(
        "E0605",
        "control.musttailScalar",
        [this.host.cx.tables.typing.show(callerReturn)],
        s.start,
        s.end,
      );

    let calleeParams: Type[] = [];
    let calleeReturn: Type;
    const target = this.host.instance().calls.get(call);
    if (target !== undefined) {
      const targetBody = this.host.cx.tables.arenas.bodyOf(
        this.host.cx.tables.arenas.instanceOf(target).body,
      );
      const targetInst = this.host.cx.tables.arenas.instanceOf(target);
      if (targetInst.throws !== undefined || targetBody.throws !== undefined)
        throw catalogued(
          "E0605",
          "control.musttailThrows",
          [],
          call.start,
          call.end,
        );
      if (
        targetBody.async === true ||
        targetBody.generator === true ||
        targetBody.foreign === true ||
        targetBody.variadic === true
      )
        throw catalogued(
          "E0605",
          "control.musttailNotCall",
          [],
          call.start,
          call.end,
        );
      const calleeIsMethod = targetBody.self !== undefined;
      const calleeIsClosure = targetBody.closure !== undefined;
      if (callerIsMethod !== calleeIsMethod)
        throw catalogued(
          "E0605",
          "control.musttailAbi",
          ["method vs non-method"],
          call.start,
          call.end,
        );
      const calleeHasEnv =
        calleeIsClosure ||
        targetBody.tailcall === true ||
        targetInst.tailEnv === true;
      if (callerHasEnv !== calleeHasEnv)
        throw catalogued(
          "E0605",
          "control.musttailAbi",
          ["mark both caller and callee with '@tailcall' or use matching handler functions"],
          call.start,
          call.end,
        );
      if (targetInst.signature !== undefined) {
        calleeParams = [...targetInst.signature!];
      } else {
        for (const p of targetBody.params) {
          if (p.comptime) continue;
          const lid = targetInst.locals.get(p);
          if (lid !== undefined)
            calleeParams.push(this.host.cx.tables.arenas.localOf(lid).type);
        }
      }
      calleeReturn =
        target === this.host.state.instanceId
          ? callReturnType
          : targetInst.returns;
    } else {
      if (callerIsMethod)
        throw catalogued(
          "E0605",
          "control.musttailAbi",
          ["indirect handler-table '@musttail' cannot be used inside a method"],
          call.start,
          call.end,
        );
      if (isPlainFn) this.host.instance().tailEnv = true;
      const calleeType = this.host.instance().types.get(call.callee);
      const r0 =
        calleeType !== undefined
          ? recOf(this.host.cx.tables.typing, calleeType)
          : undefined;
      const targetType =
        r0?.kind === "ref" ? r0.to : calleeType;
      const cr =
        targetType !== undefined
          ? recOf(this.host.cx.tables.typing, targetType)
          : undefined;
      if (cr?.kind === "dyn") {
        const iface = this.host.cx.tables.typing.rec(cr.of);
        if (iface.methods.length === 1 && iface.methods[0]!.name === "call") {
          if (iface.methods[0]!.throws !== undefined)
            throw catalogued(
              "E0605",
              "control.musttailThrows",
              [],
              call.start,
              call.end,
            );
          calleeParams = [...iface.methods[0]!.params];
          calleeReturn = iface.methods[0]!.returns;
        } else {
          throw catalogued(
            "E0605",
            "control.musttailNotCall",
            [],
            call.start,
            call.end,
          );
        }
      } else {
        throw catalogued(
          "E0605",
          "control.musttailNotCall",
          [],
          call.start,
          call.end,
        );
      }
    }

    let sigMatches =
      calleeParams.length === callerParams.length &&
      this.sameTailType(calleeReturn, callerReturn);
    if (sigMatches) {
      for (let i: usize = 0; i < callerParams.length; i++) {
        if (!this.sameTailType(calleeParams[i]!, callerParams[i]!)) {
          sigMatches = false;
          break;
        }
      }
    }
    if (!sigMatches)
      throw catalogued(
        "E0605",
        "control.musttailSignature",
        [
          this.showTailSig(calleeParams, calleeReturn),
          this.showTailSig(callerParams, callerReturn),
        ],
        call.start,
        call.end,
      );

    // Reject any local in active scopes owned by this function that still needs to be dropped.
    let activeLocals: LocalId[] = [];
    for (const sc of this.host.cx.resolverState.sights[this.host.state.sight]!
      .scopes) {
      for (const lid of sc.values()) activeLocals.push(lid);
    }
    for (const lid of activeLocals) {
      const fInst = this.host.cx.tables.arenas.instanceOf(
        this.host.state.instanceId,
      );
      if (fInst.captures !== undefined && fInst.captures!.has(lid)) continue;
      const loc = this.host.cx.tables.arenas.localOf(lid);
      if (isRefType(this.host.cx.tables.typing, loc.type)) continue;
      if (needsDrop(this.host.cx.tables.typing, loc.type))
        throw catalogued(
          "E0605",
          "control.musttailDrop",
          [loc.name],
          s.start,
          s.end,
        );
    }

    // Reject any reference argument pointing to a local variable in the current stack frame.
    for (
      let k: usize = 0;
      k < call.args.length && k < callerParams.length;
      k++
    ) {
      if (!isRefType(this.host.cx.tables.typing, callerParams[k]!)) continue;
      const root = rootIdent(call.args[k]!);
      if (root === undefined) continue;
      const fInst = this.host.cx.tables.arenas.instanceOf(
        this.host.state.instanceId,
      );
      const lid = fInst.locals.get(root);
      if (lid === undefined) continue;
      if (fInst.captures !== undefined && fInst.captures!.has(lid)) continue;
      const loc = this.host.cx.tables.arenas.localOf(lid);
      if (!isRefType(this.host.cx.tables.typing, loc.type))
        throw catalogued(
          "E0605",
          "control.musttailBorrow",
          [loc.name],
          call.args[k]!.start,
          call.args[k]!.end,
        );
    }
  }

  // Marks the generator or future being checked as one that can stop inside a `try` with a
  // `finally`, which then runs when it is dropped or cancelled there.
  finalizes(this: Mut<this>, t: GeneratorType | FutureType) {
    const r = this.host.cx.tables.typing.rec(t);
    if (r.kind === "generator" && r.finalizes !== true)
      this.host.cx.tables.typing.setRec(t as GeneratorType, {
        ...r,
        finalizes: true as const,
      });
    if (r.kind === "future" && r.finalizes !== true)
      this.host.cx.tables.typing.setRec(t as FutureType, {
        ...r,
        finalizes: true as const,
      });
  }

  // The assignments `Object.assign(this, ...)` lowers to, put in the statement's place, or
  // undefined for another statement.
  /** @throws {CompileError} */
  thisAssigns(this: Mut<this>, s: Ref<Stmt>): Stmt[] | undefined {
    if (s.kind !== "expr" || s.expr.kind !== "call") return undefined;
    if (s.expr.args.length === 0 || s.expr.args[0]!.kind !== "this")
      return undefined;
    if (!this.exprs().builtins().objectAssignCall(s.expr)) return undefined;
    const lowered = this.exprs().builtins().objectAssign(s.expr);
    const block = this.host.cx.tables.rewrites.replaceStmt(s, lowered);
    return block.kind === "block"
      ? block.body.map((x) => cloneStmt(x))
      : undefined;
  }

  /** @throws {CompileError} */
  fieldAssignment(
    this: Mut<this>,
    s: Ref<Stmt>,
  ): Extract<Expr, { kind: "member" }> | undefined {
    if (s.kind !== "expr" || s.expr.kind !== "assign" || s.expr.op !== "=")
      return undefined;
    // This runs before the statement is checked; a `!` here that can unwrap is refused there.
    const target = unwrapped(s.expr.target);
    if (
      target.kind === "index" &&
      !target.optional &&
      target.object.kind === "this"
    ) {
      let name = "";
      try {
        name = this.exprs().knownKey(target.index);
      } catch (_err) {
        return undefined;
      }
      const ownType = this.host.f().self!.type;
      const { base } = this.host.cx.tables.typing.rec(ownType);
      const inherited =
        !this.host.state.unset.has(SUPER) &&
        base !== undefined &&
        this.host.cx.tables.typing.field(base, name) !== undefined;
      return new Registry<X>(this.host.cx)
        .classOf(ownType)
        .fields.some((d) => d.name === name) || inherited
        ? {
            id: target.id,
            kind: "member",
            object: cloneExpr(target.object),
            name,
            optional: false,
            start: target.start,
            end: target.end,
          }
        : undefined;
    }
    if (target.kind !== "member" || target.object.kind !== "this")
      return undefined;
    // Once `super(...)` has run, the base's fields are set, and may be set again before the
    // class's own are.
    const ownType = this.host.f().self!.type;
    const { base } = this.host.cx.tables.typing.rec(ownType);
    const inherited =
      !this.host.state.unset.has(SUPER) &&
      base !== undefined &&
      this.host.cx.tables.typing.field(base, target.name) !== undefined;
    const name = target.name;
    const selfType = this.host.f().self!.type;
    return new Registry<X>(this.host.cx)
      .classOf(selfType)
      .fields.some((d) => d.name === name) || inherited
      ? { ...target }
      : undefined;
  }
}

// The `m.get(k)!` a statement changes: the receiver of the method it calls, or what holds the
// field or element it assigns or counts, reached through fields and elements.
function changedEntry(e: Ref<Expr>): Expr | undefined {
  if (
    e.kind === "call" &&
    !e.optional &&
    e.callee.kind === "member" &&
    !e.callee.optional
  )
    return entryBelow(e.callee.object);
  if (
    e.kind === "update" &&
    (e.operand.kind === "member" || e.operand.kind === "index")
  )
    return entryBelow(e.operand);
  if (
    e.kind === "assign" &&
    (e.target.kind === "member" || e.target.kind === "index")
  )
    return entryBelow(e.target);
  return undefined;
}

function entryBelow(at: Ref<Expr>): Expr | undefined {
  if ((at.kind === "member" || at.kind === "index") && !at.optional)
    return entryBelow(at.object);
  return isEntry(at) ? cloneExpr(at) : undefined;
}

// `m.get(k)!`, as written: one key, no type arguments, no optional links.
function isEntry(at: Ref<Expr>): boolean {
  if (
    at.kind !== "nonNull" ||
    at.expr.kind !== "call" ||
    at.expr.optional ||
    at.expr.typeArgs.length > 0 ||
    at.expr.args.length !== 1 ||
    at.expr.args[0]!.kind === "spread"
  )
    return false;
  return (
    at.expr.callee.kind === "member" &&
    !at.expr.callee.optional &&
    at.expr.callee.name === "get"
  );
}

// `e` with `by` in place of the node `entry` names, each node above it numbered afresh.
function withEntry(
  e: Ref<Expr>,
  entry: usize,
  by: Ref<Expr>,
  next: () => usize,
): Expr {
  if (e.id === entry) return cloneExpr(by);
  switch (e.kind) {
    case "member":
      return {
        id: next(),
        kind: "member",
        object: withEntry(e.object, entry, by, next),
        name: e.name,
        optional: e.optional,
        start: e.start,
        end: e.end,
      };
    case "index":
      return {
        id: next(),
        kind: "index",
        object: withEntry(e.object, entry, by, next),
        index: cloneExpr(e.index),
        optional: e.optional,
        start: e.start,
        end: e.end,
      };
    case "call":
      return {
        id: next(),
        kind: "call",
        callee: withEntry(e.callee, entry, by, next),
        typeArgs: e.typeArgs.map((t) => cloneTypeNode(t)),
        args: e.args.map((a) => cloneExpr(a)),
        optional: e.optional,
        start: e.start,
        end: e.end,
      };
    case "update":
      return {
        id: next(),
        kind: "update",
        op: e.op,
        prefix: e.prefix,
        operand: withEntry(e.operand, entry, by, next),
        start: e.start,
        end: e.end,
      };
    case "assign":
      return {
        id: next(),
        kind: "assign",
        op: e.op,
        target: withEntry(e.target, entry, by, next),
        value: cloneExpr(e.value),
        start: e.start,
        end: e.end,
      };
    default:
      return cloneExpr(e);
  }
}

function constIntCase(e: Ref<Expr>): bigint | undefined {
  if (e.kind === "int") return e.value;
  if (e.kind === "unary" && e.op === "-") {
    const v = constIntCase(e.operand);
    return v !== undefined ? -v : undefined;
  }
  if (e.kind === "unary" && e.op === "+") return constIntCase(e.operand);
  return undefined;
}

function rootIdent(
  e: Ref<Expr>,
): Ref<Extract<Expr, { kind: "ident" }>> | undefined {
  if (e.kind === "ident") return e;
  if (e.kind === "member") return rootIdent(e.object);
  if (e.kind === "index") return rootIdent(e.object);
  if (e.kind === "nonNull") return rootIdent(e.expr);
  return undefined;
}
