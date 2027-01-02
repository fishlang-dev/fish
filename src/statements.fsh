import assert from "std:assert";
import { type InstanceId, type LocalId } from "./arenas.fsh";
import type { Hir } from "./hir.fsh";
import { dropSymbol, rustClassOf } from "./rust.fsh";
import { loopOwns } from "./bodies.fsh";
import { CompileError } from "./diag.fsh";
import type { Expr, MatchArm, Pattern, Stmt, SwitchCase } from "./parser.fsh";
import { cloneExpr } from "./rebuild.fsh";
import { walk } from "./nodes.fsh";
import { ARRAY, DYN, Conversions } from "./layout.fsh";
import { soaElementClass, soaFields } from "./soa.fsh";
import { bindings, made, type PatternInfo } from "./match.fsh";
import { dispatchOf, HASHED_ARMS, i32Text, type Dispatch } from "./perfect.fsh";
import {
  GIVEN_ERROR,
  GIVEN_RETURN,
  GIVEN_SENT,
  GIVEN_SENT_HAS,
  type Field,
  HELD_TEMPORARIES,
  KEPT_SUBJECT,
  LEFT_BY,
  LEFT_ERROR,
  LEFT_RETURN,
  isLock,
  isInteger,
  integerInfo,
  bare,
  redundantBang,
  type Integer,
  type FixedType,
  type ArrayType,
  type MapType,
  type FutureType,
  type HandleType,
  type GeneratorType,
  type BlockType,
  type DynType,
  type ClassType,
  type SharedType,
  type ObjectType,
  type RegexType,
  type UnionType,
  type Type,
} from "./typing.fsh";
import {
  ASKED,
  BY_POINTER,
  CLOSING,
  DISPOSING,
  DROPPING,
  LEAVING,
  PINNED,
  DROP_BY_POINTER,
  THROWING,
  type CodegenHost,
  Hooks,
  type Region,
  debugType,
  exprKey,
  keyAt,
  lazyState,
  literalTexts,
  quoted,
  stmtKey,
} from "./emit.fsh";
import { byteSize, nullPointerMember, sizeOf, startsWith } from "./sizes.fsh";
import { madeConst } from "./startup.fsh";
import {
  hasFields,
  holdsAll,
  membersOf,
  sharedPlace,
  soleOf,
} from "./places.fsh";
import { Transfers } from "./transfers.fsh";
import { captured, counting, lending, proven } from "./bounds.fsh";
import { Futures } from "./futures.fsh";
import { Dynamic } from "./dynamic.fsh";
import { Numbers } from "./numbers.fsh";

// Where a match whose arms pause began evaluating its subject, or an `await` its future: its frame
// field for the temporaries made there, the line of the body to make their block at, and what was
// there before them.
type Holding = {
  field: usize;
  slot: string;
  at: usize;
  allocas: usize;
  pending: usize;
};

// A stack slot, but for one a landing pad keeps what it caught in, which other pads share.
const STACK_SLOT = /^  (%t\d+) = alloca (?!\{ ptr, i32 \}$)(.+?)(?:, align \d+)?$/;
const ZEROED_SLOT = /^  store .+ zeroinitializer, ptr (%t\d+)$/;

// What a pattern is tested against: its value, where that lives if it has a place, and what the
// place is stored as where that is a wider union.
type Subject = {
  v: string;
  at: string | undefined;
  whole: Type | undefined;
};

// A value kept between two resumes, and whether there is one.
type Slot = { at: string; has: string; type: Type };

// What a generator stopped in a `yield*` was resumed with, for the generator that runs, and where
// that is when it is only lent, so `return()` ends it as well.
type Passing = {
  sent: Slot | undefined;
  error: Slot | undefined;
  lent: Lent | undefined;
  close: string | undefined;
};

type Lent = { generator: GeneratorType; held: string; raising: Expr };

// A const whose disposers run where it is: its type, its global, and the blocks marked by then.
export type InPlace = { type: Type; name: string; marked: string[] };

// Statements: loops over every kind of source, generators' resumes, unwinding and cleanup,
// `match` and its bindings, and what goes out of scope.
export class Statements<H extends CodegenHost> {
  host: Mut<H>;

  constructor(host: Mut<H>) {
    this.host = host;
  }

  transfers(this: Mut<this>): Transfers<H> {
    return new Transfers(this.host);
  }

  futures(this: Mut<this>): Futures<H> {
    return new Futures(this.host);
  }

  dynamic(this: Mut<this>): Dynamic<H> {
    return new Dynamic(this.host);
  }

  numbers(this: Mut<this>): Numbers<H> {
    return new Numbers(this.host);
  }

  // Part `i` of a loop's state: an alloca, or in a generator, the frame's field for it.
  loopSlot(this: Mut<this>, s: Ref<Stmt>, i: usize, type: string): string {
    return this.host.resuming !== undefined
      ? `%loop${this.host.cur().frame!.loops.get(s)! + i}`
      : this.host.alloca(type);
  }

  // Where what a loop's choice gives lives, when a copy of it would change apart: in a place of its
  // own, or in a slot the loop owns until it ends.
  loopChosen(
    this: Mut<this>,
    s: Ref<Stmt>,
    right: Ref<Expr>,
  ): string | undefined {
    const given = this.host.places().given(right);
    if (given === undefined) return undefined;
    let i: usize = 2;
    for (const own of given.made) {
      const slot = this.loopSlot(s, i, this.host.llvm(own.type));
      this.transfers().own(slot, own.type);
      this.host.loopHomes.set(own.id, slot);
      i++;
    }
    const at = this.host.borrowed(right, this.host.typeAt(right)!);
    for (const own of given.made) this.host.loopHomes.delete(own.id);
    return at;
  }

  // Where a loop comes round in an async function, the task may stop for others to run, as at
  // an `await`, and go on from here at a later poll: the move check marked the loops where
  // nothing lent would be held over the stop. A loop in a match's arm may run with what the
  // match was given still to drop, which a stop would lose, so it runs on; a string written out,
  // named by its global, has nothing to drop.
  preempt(this: Mut<this>, s: Ref<Stmt>): void {
    if (
      this.host.resuming === undefined ||
      !this.host.tree().preempts(s.id) ||
      this.host.behind > 0 ||
      this.host.pending.some(
        (p) => !p.v.startsWith("@") && this.host.needsDrop(p.type),
      )
    )
      return;
    const [asked, stop] = [this.host.temp(), this.host.temp()];
    const [stopping, going] = [this.host.label(), this.host.label()];
    this.host.emit(`${asked} = call i32 @fsh_rt_preempt()`);
    this.host.emit(`${stop} = icmp ne i32 ${asked}, 0`);
    this.host.emit(`br i1 ${stop}, label %${stopping}, label %${going}`);
    this.host.startBlock(stopping);
    const closes = this.futures().closesAtAwaits();
    const back = closes ? this.host.label() : going;
    this.host.resumeAt(back);
    const resumed = this.host.resuming!.resumes.length;
    this.host.emit("call void @fsh_rt_wake(ptr %cx)");
    this.transfers().dropUnframed();
    this.host.emit(`store i32 ${resumed}, ptr %state`);
    const resultType = this.futures().resultType(this.host.current);
    const poll = this.futures().pollOf(this.host.current);
    const pending = this.futures().polled(poll, 0);
    this.host.emit(`ret ${resultType} ${pending}`);
    if (closes) {
      this.futures().stoppedAt(resumed, 0, "void");
      this.host.startBlock(back);
      this.futures().quitIfClosing(going);
    }
    this.host.startBlock(going);
  }

  // `for...of` over a fixed array: each element where it lives, as an array's loop gives them;
  // a temporary is held in a slot of the loop's own.
  fixedLoop(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
    type: FixedType,
  ) {
    const local = this.host.resolved(s.left as Stmt);
    this.host.scopes.push({ transient: false, held: [] });
    // Where the array lives is kept in the loop's slot, and read again each pass, as a
    // generator's or an async function's loop may be resumed in a later call.
    // In a resumable body the frame decides: its slot is a pointer exactly when the source is a
    // place to point at.
    const kept = this.frameKept(s);
    const lent =
      kept !== undefined
        ? this.host.isRef(kept)
        : this.host.places().loopsInPlace(s.right) ||
          this.host.places().given(s.right) !== undefined;
    const held = this.loopSlot(s, 0, lent ? "ptr" : this.host.llvm(type));
    if (lent) {
      const get3 = this.host.typeAt(s.right)!;
      const line = `store ptr ${this.host.isRef(get3) ? this.host.evaluate(s.right) : (this.loopChosen(s, s.right) ?? this.host.address(s.right, true))}, ptr ${held}`;
      this.host.emit(line);
    } else {
      this.transfers().own(held, type);
      const line2 = `store ${this.host.llvm(type)} ${this.transfers().owned(s.right)}, ptr ${held}`;
      this.host.emit(line2);
    }
    this.transfers().settle();
    const counter = this.loopSlot(s, 1, "i64");
    this.host.emit(`store i64 0, ptr ${counter}`);
    const [test, loop, next, end] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br label %${test}`);
    this.host.startBlock(test);
    const [i, more] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${i} = load i64, ptr ${counter}`);
    this.host.emit(
      `${more} = icmp ult i64 ${i}, ${this.host.tables.typing.rec(type).size}`,
    );
    this.host.emit(`br i1 ${more}, label %${loop}, label %${end}`);
    this.host.startBlock(loop);
    this.host.exits.set(stmtKey(s), {
      exit: end,
      next,
      depth: this.host.scopes.length,
    });
    this.host.scopes.push({ transient: false, held: [] });
    this.reserve(local);
    const slot2 = this.slot(local);
    const part = this.host.loc(local).type;
    this.transfers().own(slot2, part);
    let base = held;
    if (lent) {
      base = this.host.temp();
      this.host.emit(`${base} = load ptr, ptr ${held}`);
    }
    const at = this.host.temp();
    this.host.emit(
      `${at} = getelementptr ${this.host.llvm(type)}, ptr ${base}, i64 0, i64 ${i}`,
    );
    const part2 = this.host.loc(local).type;
    // An element that is a reference is what the loop's reference holds; any other is lent where it lives.
    if (
      this.host.isRef(part2) &&
      !this.host.isRef(this.host.tables.typing.rec(type).element)
    ) {
      const line3 = `store ptr ${at}, ptr ${this.slot(local)}`;
      this.host.emit(line3);
    } else {
      const v = this.host.temp();
      this.host.emit(
        `${v} = load ${this.host.llvm(this.host.tables.typing.rec(type).element)}, ptr ${at}`,
      );
      const part3 = this.host.loc(local).type;
      const line4 = `store ${this.host.llvm(part3)} ${this.copied(v, this.host.tables.typing.rec(type).element)}, ptr ${this.slot(local)}`;
      this.host.emit(line4);
    }
    for (const each of s.body) this.host.statement(each);
    this.transfers().drop(this.host.scopes.length - 1);
    this.host.scopes.pop();
    this.host.emit(`br label %${next}`);
    this.host.startBlock(next);
    const [now, after] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${now} = load i64, ptr ${counter}`);
    this.host.emit(`${after} = add i64 ${now}, 1`);
    this.host.emit(`store i64 ${after}, ptr ${counter}`);
    this.host.emit(`br label %${test}`);
    this.host.startBlock(end);
    this.transfers().drop(this.host.scopes.length - 1);
    this.host.scopes.pop();
  }

  // `for...of` over a string: each code point as a new string, until the runtime gives none. The
  // loop holds a reference to the string, so changing the variable it came from changes nothing.
  stringLoop(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
  ) {
    const local = this.host.resolved(s.left as Stmt);
    this.host.scopes.push({ transient: false, held: [] });
    const [held, offset] = [
      this.loopSlot(s, 0, "ptr"),
      this.loopSlot(s, 1, "i64"),
    ];
    let text: string;
    if (this.host.fresh(s.right)) {
      text = this.transfers().owned(s.right);
    } else {
      const operand = this.host.value(s.right, false);
      text = this.copied(operand, "string");
    }
    this.transfers().own(held, "string");
    this.host.emit(`store ptr ${text}, ptr ${held}`);
    this.transfers().settle();
    this.host.emit(`store i64 0, ptr ${offset}`);
    const [test, loop, next, end] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br label %${test}`);
    this.host.startBlock(test);
    const [string, point, done] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${string} = load ptr, ptr ${held}`);
    this.host.emit(
      `${point} = call ptr @fsh_rt_str_next(ptr ${string}, ptr ${offset})`,
    );
    this.host.emit(`${done} = icmp eq ptr ${point}, null`);
    this.host.emit(`br i1 ${done}, label %${end}, label %${loop}`);
    this.host.startBlock(loop);
    this.host.exits.set(stmtKey(s), {
      exit: end,
      next,
      depth: this.host.scopes.length,
    });
    this.host.scopes.push({ transient: false, held: [] });
    this.reserve(local);
    const slot2 = this.slot(local);
    this.transfers().own(slot2, "string");
    const line = `store ptr ${point}, ptr ${this.slot(local)}`;
    this.host.emit(line);
    for (const each of s.body) this.host.statement(each);
    this.transfers().drop(this.host.scopes.length - 1);
    this.host.scopes.pop();
    this.host.emit(`br label %${next}`);
    this.host.startBlock(next);
    this.host.emit(`br label %${test}`);
    this.host.startBlock(end);
    this.transfers().drop(this.host.scopes.length - 1);
    this.host.scopes.pop();
  }

  // `for...of` over a generator: each `next()` gives the variable its value, until it finishes.
  // The loop owns a generator it was given, and drops it once the loop ends however it ends; one
  // it borrows through a `Mut` stays with its owner.
  generatorLoop(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
    iterated: Type,
    right: Ref<Expr>,
  ) {
    const local = this.host.resolved(s.left as Stmt);
    const generator = this.host.referent(iterated) as GeneratorType;
    this.host.scopes.push({ transient: false, held: [] });
    const held = this.loopSlot(s, 0, this.host.llvm(iterated));
    if (this.host.isRef(iterated)) {
      const line = `store ptr ${this.host.value(right, false)}, ptr ${held}`;
      this.host.emit(line);
    } else {
      this.transfers().own(held, generator);
      this.host.scopes[this.host.scopes.length - 1]!.loops = generator;
      const line2 = `store ${this.host.llvm(generator)} ${this.transfers().owned(right)}, ptr ${held}`;
      this.host.emit(line2);
    }
    this.transfers().settle();
    const passing =
      this.host.loc(local).name === "%"
        ? this.passingOn(
            generator,
            held,
            cloneExpr(right),
            this.host.isRef(iterated),
          )
        : undefined;
    const [test, loop, end] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br label %${test}`);
    this.host.startBlock(test);
    let at = held;
    if (this.host.isRef(iterated)) {
      at = this.host.temp();
      this.host.emit(`${at} = load ptr, ptr ${held}`);
    }
    const result =
      passing === undefined
        ? this.resume(generator, at, right)
        : this.passedOn(generator, at, right, passing.clone());
    const returns = this.host.tables.typing.rec(generator).returns;
    const [finished, more] = this.nextShapes(
      this.host.tables.typing.rec(generator).yields,
      returns,
    );
    const nextResult2 = this.host.tables.typing.nextResult(
      this.host.tables.typing.rec(generator).yields,
      returns,
    ) as UnionType;
    const done: Type[] = [finished];
    // What the generator returned is dropped on a block of its own: a `break` leaves for `end`
    // holding no finished result.
    const dropsReturned = returns !== undefined && this.host.needsDrop(returns);
    const ended = dropsReturned ? this.host.label() : end;
    const line3 = `br i1 ${new Conversions(this.host).holds(result, nextResult2, done)}, label %${ended}, label %${loop}`;
    this.host.emit(line3);
    if (dropsReturned) {
      this.host.startBlock(ended);
      const [shapedDone, gave] = [
        this.host.convert(result, nextResult2, finished),
        this.host.temp(),
      ];
      this.host.emit(
        `${gave} = extractvalue ${this.host.llvm(finished)} ${shapedDone}, ${this.host.tables.typing.fieldPath(finished, "value").join(", ")}`,
      );
      this.transfers().freeBlocks(result, nextResult2, finished);
      this.dispose(gave, returns!);
      this.host.emit(`br label %${end}`);
    }
    this.host.startBlock(loop);
    // A `break` ends an owned non-throwing generator through `return()`, so its `finally` blocks
    // run. Where a generator is borrowed or may throw when closed, every way out of a synchronous
    // loop uses a region that ends it on the way (for an owned generator, an error leaves closing
    // to its drop so the body's error wins).
    const g = this.host.tables.typing.rec(generator);
    const borrowed = this.host.isRef(iterated);
    const throws =
      !borrowed &&
      this.host.tables.typing.throwsWhenClosed(generator, {
        start: s.start,
        end: s.end,
      }) !== undefined;
    const regionCloses = throws || (borrowed && g.async !== true);
    const closes = !regionCloses && g.async !== true && g.returns === undefined;
    const broken = closes ? this.host.label() : end;
    if (regionCloses) this.futures().enter();
    const next = regionCloses ? this.host.label() : test;
    this.host.exits.set(stmtKey(s), {
      exit: broken,
      next,
      depth: this.host.scopes.length,
    });
    this.host.scopes.push({ transient: false, held: [] });
    this.reserve(local);
    const slot2 = this.slot(local);
    const part = this.host.loc(local).type;
    this.transfers().own(slot2, part);
    const nextResult3 = this.host.tables.typing.nextResult(
      this.host.tables.typing.rec(generator).yields,
      returns,
    );
    const [shaped, v] = [
      this.host.convert(result, nextResult3, more),
      this.host.temp(),
    ];
    this.host.emit(
      `${v} = extractvalue ${this.host.llvm(more)} ${shaped}, ${this.host.tables.typing.fieldPath(more, "value").join(", ")}`,
    );
    this.transfers().freeBlocks(result, nextResult3, more);
    const part2 = this.host.loc(local).type;
    const line4 = `store ${this.host.llvm(part2)} ${v}, ptr ${this.slot(local)}`;
    this.host.emit(line4);
    for (const each of s.body) {
      if (
        passing !== undefined &&
        each.kind === "expr" &&
        each.expr.kind === "yield"
      )
        this.yielded(each.expr, false, passing.clone());
      else this.host.statement(each);
    }
    this.transfers().drop(this.host.scopes.length - 1);
    this.host.scopes.pop();
    this.host.emit(`br label %${next}`);
    if (regionCloses) {
      this.host.startBlock(next);
      this.host.emit(`br label %${test}`);
      const region = this.host.finallies.pop()!;
      if (region.exits.length > 0) {
        this.host.startBlock(region.label);
        this.host.scopes.push({ transient: false, held: [] });
        for (const { slot, type } of region.slots.values())
          this.transfers().own(slot, type);
        this.leftBy(
          region,
          { generator, held, raising: cloneExpr(right) },
          borrowed,
        );
        this.host.scopes.pop();
      }
    }
    if (closes) {
      this.host.startBlock(broken);
      this.closeLeft(generator, held, right, false);
      this.host.emit(`br label %${end}`);
    }
    this.host.startBlock(end);
    this.transfers().drop(this.host.scopes.length - 1);
    this.host.scopes.pop();
  }

  // Carries on each way a region was left. Each but an error or a cancel first ends the generator of
  // the loop whose region it was. Those leave it to its drop, which runs its `finally` blocks and
  // throws nothing: the body's error wins over theirs, and what a cancel leaves is never caught.
  private leftBy(
    this: Mut<this>,
    region: Ref<Region>,
    ends?: Lent,
    borrowed: boolean = false,
  ): void {
    const chosen = this.host.temp();
    this.host.emit(`${chosen} = load i32, ptr ${region.chosen}`);
    const targets = region.exits.map(() => this.host.label());
    this.host.emit(
      `switch i32 ${chosen}, label %${targets[0]!} [ ${targets.map((t, i) => `i32 ${i}, label %${t}`).join(" ")} ]`,
    );
    let at: usize = 0;
    for (const e of region.exits) {
      this.host.startBlock(targets[at]!);
      at++;
      const how = e.resume.how;
      if (
        ends !== undefined &&
        how !== "cancel" &&
        (borrowed || how !== "error")
      )
        this.closeLeft(ends.generator, ends.held, ends.raising, borrowed);
      this.futures().resumeExit(e.resume);
    }
  }

  // Ends the generator at `held` (or the pointer stored in `held` when `borrowed`), whose loop
  // was left, through `return()`, dropping what that gives. Not where the drop of the generator
  // the loop is in is what leaves it, with either borrowing something: code that runs then may
  // read what is gone.
  private closeLeft(
    this: Mut<this>,
    generator: GeneratorType,
    held: string,
    raising: Ref<Expr>,
    borrowed: boolean = false,
  ): void {
    const go = this.host.label();
    const own = this.host.cur().generator;
    const borrows =
      this.host.tables.typing.holdsRef(generator) ||
      (own !== undefined && this.host.tables.typing.holdsRef(own));
    if ((borrowed || borrows) && this.closable()) {
      const close = this.host.label();
      const dropped = this.onlyDropped();
      this.host.emit(`br i1 ${dropped}, label %${go}, label %${close}`);
      this.host.startBlock(close);
    }
    let at = held;
    if (borrowed) {
      at = this.host.temp();
      this.host.emit(`${at} = load ptr, ptr ${held}`);
    }
    const g = this.host.tables.typing.rec(generator);
    const gave = this.closeGenerator(generator, at, raising);
    const type = this.host.tables.typing.nextResult(g.yields, g.returns);
    if (this.host.needsDrop(type)) this.host.dispose(gave, type);
    this.host.emit(`br label %${go}`);
    this.host.startBlock(go);
  }

  // Where `yield*` keeps what its own generator is resumed with until it resumes `inner` with it,
  // or undefined when there is nothing to pass on. Nothing pauses in between, so the slots needn't
  // be in the frame.
  private passingOn(
    this: Mut<this>,
    inner: GeneratorType,
    held: string,
    raising: Expr,
    borrowed: boolean,
  ): Passing | undefined {
    const outer = this.host.cur().generator;
    if (outer === undefined) return undefined;
    const { sends, throws } = this.host.tables.typing.rec(inner);
    const own = this.host.tables.typing.rec(outer);
    const sent =
      sends !== undefined && own.sends !== undefined
        ? this.emptySlot(sends)
        : undefined;
    const error =
      this.throwable() && throws !== undefined && throws === own.throws
        ? this.emptySlot(throws)
        : undefined;
    const lent =
      borrowed &&
      this.host.tables.typing.rec(inner).async === true &&
      this.closable()
        ? { generator: inner, held, raising }
        : undefined;
    const close = this.closable() ? this.emptyFlag() : undefined;
    return sent === undefined &&
      error === undefined &&
      lent === undefined &&
      close === undefined
      ? undefined
      : { sent, error, lent, close };
  }

  private emptyFlag(this: Mut<this>): string {
    const flag = this.host.alloca("i1");
    this.host.emit(`store i1 false, ptr ${flag}`);
    return flag;
  }

  private emptySlot(this: Mut<this>, type: Type): Slot {
    const [at, has] = [
      this.host.alloca(this.host.llvm(type)),
      this.host.alloca("i1"),
    ];
    const slot = { at, has, type };
    this.emptied(slot);
    return slot;
  }

  private emptied(this: Mut<this>, slot: Ref<Slot>) {
    this.host.emit(
      `store ${this.host.llvm(slot.type)} zeroinitializer, ptr ${slot.at}`,
    );
    this.host.emit(`store i1 false, ptr ${slot.has}`);
  }

  // Resumes the generator `yield*` runs with what `passing` holds: raising an error in it, or
  // sending it a value or nothing.
  private passedOn(
    this: Mut<this>,
    generator: GeneratorType,
    at: string,
    raising: Ref<Expr>,
    passing: Passing,
  ): string {
    const close = passing.close.clone();
    const error = passing.error.clone();
    const g = this.host.tables.typing.rec(generator);
    const type = this.host.tables.typing.nextResult(
      g.yields,
      g.returns,
    ) as UnionType;
    const [doClose, afterClose, raise, go, join] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    let closedVal = "";
    let closedEnd = "";
    if (close !== undefined) {
      const closing = this.taken(close, "boolean");
      this.host.emit(
        `br i1 ${closing}, label %${doClose}, label %${afterClose}`,
      );
      this.host.startBlock(doClose);
      const outer = this.host.cur().generator!;
      const outerReturns = this.host.tables.typing.rec(outer).returns;
      const v =
        outerReturns === undefined
          ? undefined
          : this.taken("%given.return", outerReturns);
      const savedPending = this.host.pending.length;
      if (v !== undefined && this.host.needsDrop(outerReturns!))
        this.host.pending.push({ v, type: outerReturns! });
      closedVal = this.closeGenerator(generator, at, raising);
      const [finished, _more] = this.nextShapes(g.yields, g.returns);
      const doneArr: Type[] = [finished];
      const done = new Conversions(this.host).holds(closedVal, type, doneArr);
      const [doneBlock, yieldedBlock] = [this.host.label(), this.host.label()];
      this.host.emit(
        `br i1 ${done}, label %${doneBlock}, label %${yieldedBlock}`,
      );
      this.host.startBlock(doneBlock);
      this.host.pending.length = savedPending as i64;
      if (this.host.needsDrop(type)) this.host.dispose(closedVal, type);
      this.futures().leave(v);
      this.host.startBlock(yieldedBlock);
      this.host.pending.length = savedPending as i64;
      if (v !== undefined && this.host.needsDrop(outerReturns!))
        this.host.dispose(v, outerReturns!);
      closedEnd = this.host.block;
      this.host.emit(`br label %${join}`);
      this.host.startBlock(afterClose);
    }
    let threw = "";
    let threwEnd = "";
    if (error !== undefined) {
      const has = this.taken(error.has, "boolean");
      this.host.emit(`br i1 ${has}, label %${raise}, label %${go}`);
      this.host.startBlock(raise);
      const e = this.taken(error.at, error.type);
      threw = this.throwGenerator(generator, at, raising, e);
      threwEnd = this.host.block;
      this.host.emit(`br label %${join}`);
      this.host.startBlock(go);
    }
    const sent = passing.sent.clone();
    let result: string;
    if (sent === undefined) result = this.resume(generator, at, raising);
    else {
      const has = this.taken(sent.has, "boolean");
      const v = this.taken(sent.at, sent.type);
      result = this.resume(generator, at, raising, v, has);
    }
    if (error === undefined && close === undefined) return result;
    const end = this.host.block;
    this.host.emit(`br label %${join}`);
    this.host.startBlock(join);
    const either = this.host.temp();
    let arms: string[] = [];
    if (close !== undefined) arms.push(`[ ${closedVal}, %${closedEnd} ]`);
    if (error !== undefined) arms.push(`[ ${threw}, %${threwEnd} ]`);
    arms.push(`[ ${result}, %${end} ]`);
    this.host.emit(
      `${either} = phi ${this.host.llvm(type)} ${arms.join(", ")}`,
    );
    return either;
  }

  // `for await`: each pass awaits the next value in the loop's await slot, an async generator's
  // `next()` or a Channel's `receive()`, until the generator finishes or the channel is closed
  // and drained. The loop owns a generator it was given, as a generator's loop does, and a count
  // on its channel.
  awaitLoop(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
    iterated: Type,
  ) {
    const local = this.host.resolved(s.left as Stmt);
    const base = this.host.cur().frame!.loops.get(s)!;
    const [held, at] = [`%loop${base}`, `%loop${base + 2}`];
    const kept = this.host.tables.typing.rec(this.host.resuming!.type).frame[
      base
    ]!.type;
    const awaited = this.host.tables.typing.rec(this.host.resuming!.type).frame[
      base + 2
    ]!.type as FutureType | DynType;
    const boxed =
      this.host.tables.typing.kindOf(awaited) === "dyn" ? awaited : undefined;
    const future = awaited as FutureType;
    const keptRec = this.host.recOf(kept);
    const channel = keptRec?.kind === "block" ? (kept as BlockType) : undefined;
    this.host.scopes.push({ transient: false, held: [] });
    if (channel !== undefined) {
      let handle = this.host.value(s.right, false);
      if (this.host.isRef(iterated)) {
        const reference = handle;
        handle = this.host.temp();
        this.host.emit(`${handle} = load ptr, ptr ${reference}`);
      }
      this.transfers().own(held, channel);
      const line2 = `store ptr ${this.copied(handle, channel)}, ptr ${held}`;
      this.host.emit(line2);
    } else if (this.host.isRef(kept)) {
      const line3 = `store ptr ${this.host.value(s.right, false)}, ptr ${held}`;
      this.host.emit(line3);
    } else {
      this.transfers().own(held, kept);
      const line4 = `store ${this.host.llvm(kept)} ${this.transfers().owned(s.right)}, ptr ${held}`;
      this.host.emit(line4);
    }
    this.transfers().settle();
    this.host.scopes[this.host.scopes.length - 1]!.held.push({
      slot: at,
      type: awaited,
    });
    const [test, loop, end] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br label %${test}`);
    this.host.startBlock(test);
    let source = held;
    if (channel !== undefined || this.host.isRef(kept)) {
      source = this.host.temp();
      this.host.emit(`${source} = load ptr, ptr ${held}`);
    }
    if (boxed !== undefined) this.boxedNext(source, at);
    else {
      const [of, frame] = [this.host.temp(), this.host.temp()];
      if (channel === undefined)
        this.host.emit(`${of} = load ptr, ptr ${source}`);
      const line6 = `${frame} = insertvalue ${this.host.llvm(future)} zeroinitializer, ptr ${channel !== undefined ? this.copied(source, channel) : of}, 1`;
      this.host.emit(line6);
      this.host.emit(`store ${this.host.llvm(future)} ${frame}, ptr ${at}`);
    }
    const result = this.futures().suspend(awaited, at, base + 2, s.right)!;
    const gives = (
      boxed !== undefined
        ? this.host.tables.typing.promiseElement(
            this.host.tables.typing.rec(boxed as DynType).of,
          )!
        : this.host.tables.typing.rec(future).gives
    ) as UnionType;
    let v: string;
    if (channel !== undefined) {
      const absent2: Type[] = ["null"];
      const line7 = `br i1 ${new Conversions(this.host).holds(result, gives, absent2)}, label %${end}, label %${loop}`;
      this.host.emit(line7);
      this.host.startBlock(loop);
      const part = this.host.loc(local).type;
      v = this.host.convert(result, gives, part);
      this.transfers().freeBlocks(result, gives, part);
    } else {
      const part2 = this.host.loc(local).type;
      const [finished, more] = this.nextShapes(part2);
      const line8 = `br i1 ${new Conversions(this.host).holds(result, gives, [finished])}, label %${end}, label %${loop}`;
      this.host.emit(line8);
      this.host.startBlock(loop);
      v = this.host.temp();
      const line9 = `${v} = extractvalue ${this.host.llvm(more)} ${this.host.convert(result, gives, more)}, ${this.host.tables.typing.fieldPath(more, "value").join(", ")}`;
      this.host.emit(line9);
      this.transfers().freeBlocks(result, gives, more);
    }
    // Leaving the loop early ends a generator with a `finally` to run, and waits for it: the body is
    // a region that does so on every way out.
    const ends = this.leftSlots(base + 3);
    if (ends !== undefined)
      this.futures().enter(`%loop${base + 3}`, ends.clone());
    const next = ends !== undefined ? this.host.label() : test;
    this.host.exits.set(stmtKey(s), {
      exit: end,
      next,
      depth: this.host.scopes.length,
    });
    this.host.scopes.push({ transient: false, held: [] });
    this.reserve(local);
    const slot2 = this.slot(local);
    const part3 = this.host.loc(local).type;
    this.transfers().own(slot2, part3);
    const part4 = this.host.loc(local).type;
    const line10 = `store ${this.host.llvm(part4)} ${v}, ptr ${this.slot(local)}`;
    this.host.emit(line10);
    for (const each of s.body) this.host.statement(each);
    this.transfers().drop(this.host.scopes.length - 1);
    this.host.scopes.pop();
    this.host.emit(`br label %${next}`);
    if (ends !== undefined) {
      this.host.startBlock(next);
      this.host.emit(`br label %${test}`);
      const region = this.host.finallies.pop()!;
      if (region.exits.length > 0) {
        this.host.startBlock(region.label);
        this.host.scopes.push({ transient: false, held: [] });
        for (const { slot, type } of region.slots.values())
          this.transfers().own(slot, type);
        const thrown = region.exits.findIndex((e) => e.resume.how === "error");
        const chosen = region.chosen;
        this.endAwaited(chosen, thrown, awaited, [held, at], base + 2, s.right);
        this.leftBy(region);
        this.host.scopes.pop();
      }
    }
    this.host.startBlock(end);
    this.transfers().drop(this.host.scopes.length - 1);
    this.host.scopes.pop();
  }

  // The frame's slots for the value or the error a `for await` loop is left with, those after its
  // field `at`, or undefined for one with nothing to wait for as it is left.
  private leftSlots(
    this: Mut<this>,
    at: usize,
  ): Map<string, { slot: string; type: Type }> | undefined {
    const fields = this.host.tables.typing.rec(this.host.resuming!.type).frame;
    if (at >= fields.length || fields[at]!.name !== LEFT_BY) return undefined;
    let slots = new Map<string, { slot: string; type: Type }>();
    for (let i = at + 1; i < fields.length; i++) {
      const name = fields[i]!.name;
      if (name !== LEFT_RETURN && name !== LEFT_ERROR) break;
      slots.set(name === LEFT_RETURN ? "return" : "error", {
        slot: `%loop${i}`,
        type: fields[i]!.type,
      });
    }
    return slots;
  }

  // Ends the generator of a `for await` loop that was left, through `return()`, awaiting it in the
  // loop's own await slot. What that gives is dropped, and so is an error it throws where the way out
  // in `chosen` is `thrown`, the one an error left the loop by. A task being cancelled goes no
  // further, so it ends none.
  private endAwaited(
    this: Mut<this>,
    chosen: string,
    thrown: i64,
    awaited: FutureType | DynType,
    [held, at]: [string, string],
    field: usize,
    raising: Ref<Expr>,
  ): void {
    const go = this.host.label();
    if (this.futures().closesAtAwaits()) {
      const end = this.host.label();
      this.host.emit(`br i1 %closing, label %${go}, label %${end}`);
      this.host.startBlock(end);
    }
    const kept = this.host.tables.typing.rec(this.host.resuming!.type).frame[
      field - 2
    ]!.type;
    let source = held;
    if (this.host.isRef(kept)) {
      source = this.host.temp();
      this.host.emit(`${source} = load ptr, ptr ${held}`);
    }
    const boxed = this.host.tables.typing.kindOf(awaited) === "dyn";
    if (boxed) {
      const { data, table } = this.boxedParts(source);
      const ends = this.dynamic().vslot(table, 1);
      const [none, some] = [this.host.temp(), this.host.label()];
      this.host.emit(`${none} = icmp eq ptr ${ends}, null`);
      this.host.emit(`br i1 ${none}, label %${go}, label %${some}`);
      this.host.startBlock(some);
      this.host.emit(`call void ${ends}(ptr ${data})`);
      this.boxedNext(source, at);
    } else {
      const [of, future] = [this.host.temp(), this.host.temp()];
      this.host.emit(`${of} = load ptr, ptr ${source}`);
      this.futures().closing(of);
      const t = this.host.llvm(awaited);
      this.host.emit(
        `${future} = insertvalue ${t} zeroinitializer, ptr ${of}, 1`,
      );
      this.host.emit(`store ${t} ${future}, ptr ${at}`);
    }
    const gave = this.futures().suspend(awaited, at, field, raising, {
      chosen,
      thrown,
      go,
    });
    const shape = this.futures().boxedShape(awaited);
    const gives = this.host.tables.typing.rec(shape).gives;
    if (gave !== undefined && this.host.needsDrop(gives))
      this.host.dispose(gave, gives);
    this.host.emit(`br label %${go}`);
    this.host.startBlock(go);
  }

  private boxedParts(
    this: Mut<this>,
    source: string,
  ): { data: string; table: string } {
    const [dyn, data, table] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${dyn} = load ${DYN}, ptr ${source}`);
    this.host.emit(`${data} = extractvalue ${DYN} ${dyn}, 0`);
    this.host.emit(`${table} = extractvalue ${DYN} ${dyn}, 1`);
    return { data, table };
  }

  // Puts in `at` what the `next()` of the boxed generator at `source` gives, its vtable's first slot
  // after drop, copy and clone.
  private boxedNext(this: Mut<this>, source: string, at: string): void {
    const { data, table } = this.boxedParts(source);
    const made = this.host.temp();
    const line = `call ${DYN} ${this.dynamic().vslot(table, 0)}(ptr ${data})`;
    this.transfers().unwinding(line, made);
    this.host.emit(`store ${DYN} ${made}, ptr ${at}`);
  }

  // The two shapes `next()` gives: finished, and holding a value.
  nextShapes(
    this: Mut<this>,
    yields: Type,
    returns?: Type,
  ): [ObjectType, ObjectType] {
    const nextResult2 = this.host.tables.typing.nextResult(
      yields,
      returns,
    ) as UnionType;
    const members = this.host.tables.typing
      .rec(nextResult2)
      .members.map((m) => this.host.tables.typing.unboxed(m) as ObjectType);
    const trueType = this.host.tables.typing.literalType(true);
    const finished = members.find((m) =>
      this.host.tables.typing
        .rec(m)
        .fields.some((f) => f.name === "done" && f.type === trueType),
    )!;
    return [finished, members.find((m) => m !== finished)!];
  }

  // What `next()` gives: `v`, or that the generator has finished, with `returned` when it gives
  // one. `done` is a literal, which takes no room: the union's tag tells the two apart.
  answer(
    this: Mut<this>,
    v: string | undefined,
    yields: Type,
    returns?: Type,
    returned?: string,
  ): string {
    const [finished, more] = this.nextShapes(yields, returns);
    const nextResult2 = this.host.tables.typing.nextResult(yields, returns);
    if (v === undefined) {
      if (returned === undefined)
        return this.host.convert("zeroinitializer", finished, nextResult2);
      const gave = this.host.temp();
      this.host.emit(
        `${gave} = insertvalue ${this.host.llvm(finished)} zeroinitializer, ${this.host.llvm(returns!)} ${returned}, ${this.host.tables.typing.fieldPath(finished, "value").join(", ")}`,
      );
      return this.host.convert(gave, finished, nextResult2);
    }
    const made = this.host.temp();
    this.host.emit(
      `${made} = insertvalue ${this.host.llvm(more)} zeroinitializer, ${this.host.llvm(yields)} ${v}, ${this.host.tables.typing.fieldPath(more, "value").join(", ")}`,
    );
    return this.host.convert(made, more, nextResult2);
  }

  // Runs a generator to its next `yield`, through a pointer to it. An error it throws is
  // raised at `raising`.
  // `sent` is the value `next(x)` gives it, for one taking values.
  resume(
    this: Mut<this>,
    generator: GeneratorType,
    at: string,
    raising: Ref<Expr>,
    sent?: string,
    has: string = `${sent !== undefined}`,
  ): string {
    const target = this.host.generatorOf.get(generator)!;
    const result = this.host.temp();
    const g = this.host.tables.typing.rec(generator);
    const given =
      g.sends !== undefined
        ? `, ${this.host.llvm(g.sends)} ${sent ?? "zeroinitializer"}, i1 ${has}`
        : "";
    const line = `call ${this.host.resultType(target)} ${this.host.symbol(target)}(ptr ${at}${given})`;
    this.transfers().unwinding(line, result);
    if (g.throws !== undefined) {
      const resultType2 = this.host.resultType(target);
      const nextResult2 = this.host.tables.typing.nextResult(
        g.yields,
        g.returns,
      );
      return this.transfers().unpacked(
        resultType2,
        result,
        nextResult2,
        raising,
        new Hooks<H>(undefined, undefined),
        true,
      )!;
    }
    return result;
  }

  // `yield v`: the value goes back to `next()`'s caller, and the next call goes on from here.
  // As a statement, it drops what `next(x)` sent; as a value, it gives it.
  yielded(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "yield" }>>,
    used = false,
    passing?: Passing,
  ): string {
    const v = this.transfers().owned(e.value!);
    this.transfers().settle();
    const resumedBy = this.host.tables.typing.rec(
      this.host.resuming!.type as GeneratorType,
    );
    const result = this.answer(v, resumedBy.yields, resumedBy.returns);
    this.transfers().dropUnframed();
    const at = this.host.label();
    this.host.resumeAt(at);
    const pinned = this.host.tree().isPinned(e.id) ? PINNED : 0;
    this.host.emit(
      `store i32 ${this.host.resuming!.resumes.length + pinned}, ptr %state`,
    );
    const line = `ret ${this.host.resultType(this.host.current)} ${this.futures().yieldedAs(result)}`;
    this.host.emit(line);
    this.host.startBlock(at);
    const into = passing?.sent;
    const error = passing?.error;
    const close = passing?.close;
    // A resume enters the function anew, so what the slots held is gone.
    if (into !== undefined) this.emptied(into);
    if (error !== undefined) this.emptied(error);
    if (close !== undefined) this.host.emit(`store i1 false, ptr ${close}`);
    const lent = passing?.lent;
    this.closedHere(lent.clone(), close);
    this.thrownHere(e, error.clone(), lent);
    if (into !== undefined) {
      const [sent, has] = this.sentValue();
      const [keep, on] = [this.host.label(), this.host.label()];
      this.host.emit(`br i1 ${has}, label %${keep}, label %${on}`);
      this.host.startBlock(keep);
      const v = this.host.convert(sent, resumedBy.sends!, into.type);
      this.host.emit(`store ${this.host.llvm(into.type)} ${v}, ptr ${into.at}`);
      this.host.emit(`store i1 true, ptr ${into.has}`);
      this.host.emit(`br label %${on}`);
      this.host.startBlock(on);
      return "";
    }
    if (!used) {
      this.dropSent();
      return "";
    }
    // A type parameter standing for `void` is sent nothing, and has one value.
    const sends = resumedBy.sends;
    if (sends === undefined) return "zeroinitializer";
    const [sent, has] = this.sentValue();
    // JavaScript gives `undefined` when nothing was sent, as this does where the type has it.
    if (
      sends === "null" ||
      (this.host.kindOf(sends) === "union" &&
        this.host.tables.typing
          .rec(sends as UnionType)
          .members.includes("null"))
    ) {
      const none = this.host.convert("zeroinitializer", "null", sends);
      const given = this.host.temp();
      const shape = this.host.llvm(sends);
      this.host.emit(
        `${given} = select i1 ${has}, ${shape} ${sent}, ${shape} ${none}`,
      );
      return given;
    }
    const [fail, ok] = [this.host.label(), this.host.label()];
    this.host.emit(`br i1 ${has}, label %${ok}, label %${fail}`);
    this.host.startBlock(fail);
    const panicPlace = this.host.where({ start: e.start, end: e.end });
    const line2 = `call void @fsh_rt_panic(ptr ${this.host.cString(`panicked at ${panicPlace}:\ngenerator resumed without a value\n`)})`;
    this.transfers().unwinding(line2);
    this.host.emit("unreachable");
    this.host.startBlock(ok);
    return sent;
  }

  // Whether the generator being emitted can be ended early by `return()`: a synchronous one, or an
  // async one with a `finally` to run, whose `for await` loop ends it when it is left.
  closable(this: Mut<this>): boolean {
    const g = this.host.cur().generator;
    if (this.host.resuming === undefined || g === undefined) return false;
    const r = this.host.tables.typing.rec(g);
    return r.async !== true || r.finalizes === true;
  }

  // Whether `throw()` can raise an error in it: a synchronous one declaring what it throws.
  throwable(this: Mut<this>): boolean {
    if (!this.closable()) return false;
    const g = this.host.cur().generator!;
    const r = this.host.tables.typing.rec(g);
    return r.async !== true && r.throws !== undefined;
  }

  // Where a generator goes on, `return()` leaves instead, as a `return` there would: through
  // every `finally` around it, dropping what is live, with the value `return(v)` gave.
  closedHere(this: Mut<this>, lent?: Lent, close?: string) {
    if (!this.closable()) return;
    const [quit, go] = [this.host.label(), this.host.label()];
    this.host.emit(`br i1 %closing, label %${quit}, label %${go}`);
    this.host.startBlock(quit);
    if (close !== undefined) {
      const [bits, isDropping] = [this.host.temp(), this.host.temp()];
      this.host.emit(`${bits} = and i32 %resumed.raw, ${DROPPING}`);
      this.host.emit(`${isDropping} = icmp ne i32 ${bits}, 0`);
      const [passClose, dropping] = [this.host.label(), this.host.label()];
      this.host.emit(
        `br i1 ${isDropping}, label %${dropping}, label %${passClose}`,
      );
      this.host.startBlock(passClose);
      this.host.emit(`store i1 true, ptr ${close}`);
      this.host.emit(`br label %${go}`);
      this.host.startBlock(dropping);
    }
    if (lent !== undefined) {
      // One being dropped leaves what it borrows to its owner, as JavaScript does one it collects.
      const dropped = this.onlyDropped();
      const [closeBlk, leave] = [this.host.label(), this.host.label()];
      this.host.emit(`br i1 ${dropped}, label %${leave}, label %${closeBlk}`);
      this.host.startBlock(closeBlk);
      this.closeLent(lent);
      this.host.emit(`br label %${leave}`);
      this.host.startBlock(leave);
    }
    const g = this.host.cur().generator!;
    const returns = this.host.tables.typing.rec(g).returns;
    const v =
      returns === undefined ? undefined : this.taken("%given.return", returns);
    this.futures().leave(v);
    this.host.startBlock(go);
  }

  // Whether what resumed the generator is its drop, and not that of a loop left early.
  onlyDropped(this: Mut<this>): string {
    const [bits, dropped] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${bits} = and i32 %resumed.raw, ${DROPPING + LEAVING}`);
    this.host.emit(`${dropped} = icmp eq i32 ${bits}, ${DROPPING}`);
    return dropped;
  }

  // A `for...of` left early ends its generator as `return()` does, so what drops it says so to one
  // holding something borrowed, which a drop alone leaves be. One that finished, or that never
  // started, stays as it is.
  leaving(this: Mut<this>, generator: GeneratorType, slot: string) {
    const g = this.host.tables.typing.rec(generator);
    if (
      g.async === true ||
      g.finalizes !== true ||
      !this.host.tables.typing.holdsRef(generator)
    )
      return;
    const [state, was, suspended, left, now] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(
      `${state} = getelementptr ${this.host.llvm(generator)}, ptr ${slot}, i32 0, i32 0`,
    );
    this.host.emit(`${was} = load i32, ptr ${state}`);
    this.host.emit(`${suspended} = icmp sgt i32 ${was}, 0`);
    // The loop's own generator being dropped is no way out of the loop.
    let leaves = suspended;
    if (this.closable()) {
      const dropped = this.onlyDropped();
      leaves = this.host.temp();
      this.host.emit(
        `${leaves} = select i1 ${dropped}, i1 false, i1 ${suspended}`,
      );
    }
    this.host.emit(`${left} = or i32 ${was}, ${LEAVING}`);
    this.host.emit(`${now} = select i1 ${leaves}, i32 ${left}, i32 ${was}`);
    this.host.emit(`store i32 ${now}, ptr ${state}`);
  }

  // Where a generator goes on after a `yield`, `throw()` raises its error instead.
  // The error goes to the generator a `yield*` here runs when `into` is where it takes one.
  thrownHere(this: Mut<this>, e: Ref<Expr>, into?: Slot, lent?: Lent) {
    if (!this.throwable()) return;
    const [raise, go] = [this.host.label(), this.host.label()];
    this.host.emit(`br i1 %throwing, label %${raise}, label %${go}`);
    this.host.startBlock(raise);
    const g = this.host.cur().generator!;
    const error = this.host.tables.typing.rec(g).throws!;
    const v = this.taken("%given.error", error);
    if (into !== undefined) {
      this.host.emit(`store ${this.host.llvm(error)} ${v}, ptr ${into.at}`);
      this.host.emit(`store i1 true, ptr ${into.has}`);
      this.host.emit(`br label %${go}`);
      this.host.startBlock(go);
      return;
    }
    if (lent !== undefined) this.closeLent(lent);
    // The raise is looked up by the node's id, so a copy of it finds the same one.
    this.futures().raised(cloneExpr(e), v);
    this.host.startBlock(go);
  }

  private closeLent(this: Mut<this>, lent: Lent) {
    const at = this.host.temp();
    this.host.emit(`${at} = load ptr, ptr ${lent.held}`);
    const gave = this.closeGenerator(lent.generator, at, lent.raising);
    const g = this.host.tables.typing.rec(lent.generator);
    const type = this.host.tables.typing.nextResult(g.yields, g.returns);
    if (this.host.needsDrop(type)) this.host.dispose(gave, type);
  }

  // Moves what a frame field holds out, leaving zero, which dropping the generator skips.
  taken(this: Mut<this>, field: string, type: Type): string {
    const v = this.host.temp();
    this.host.emit(`${v} = load ${this.host.llvm(type)}, ptr ${field}`);
    this.host.emit(
      `store ${this.host.llvm(type)} zeroinitializer, ptr ${field}`,
    );
    return v;
  }

  // The address of the field of `generator` named `name`, in its frame at `at`.
  givenField(
    this: Mut<this>,
    generator: GeneratorType,
    at: string,
    name: string,
  ): string {
    const i = this.host.tables.typing
      .rec(generator)
      .frame.findIndex((f) => f.name === name);
    const field = this.host.temp();
    this.host.emit(
      `${field} = getelementptr ${this.host.frameType(generator)}, ptr ${at}, i32 0, i32 ${i}`,
    );
    return field;
  }

  // `g.return()`, or `g.return(v)` on one returning a value: a generator suspended at a `yield`,
  // or not started, resumes there to leave; one finished stays so. Either way it gives
  // `{ done: true }`, with `v` for one returning a value.
  closeGenerator(
    this: Mut<this>,
    generator: GeneratorType,
    at: string,
    raising: Ref<Expr>,
    given?: string,
  ): string {
    const g = this.host.tables.typing.rec(generator);
    const [state, was, live] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(
      `${state} = getelementptr ${this.host.llvm(generator)}, ptr ${at}, i32 0, i32 0`,
    );
    this.host.emit(`${was} = load i32, ptr ${state}`);
    this.host.emit(`${live} = icmp sge i32 ${was}, 0`);
    const [resume, skip, join] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br i1 ${live}, label %${resume}, label %${skip}`);
    this.host.startBlock(resume);
    if (given !== undefined) {
      const field = this.givenField(generator, at, GIVEN_RETURN);
      this.host.emit(
        `store ${this.host.llvm(g.returns!)} ${given}, ptr ${field}`,
      );
    }
    const closing = this.host.temp();
    this.host.emit(`${closing} = or i32 ${was}, ${CLOSING}`);
    this.host.emit(`store i32 ${closing}, ptr ${state}`);
    const ran = this.resume(generator, at, raising);
    // One that went on to another `yield` was still asked to end, so its drop asks no more.
    const [now, paused, asked, kept] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${now} = load i32, ptr ${state}`);
    this.host.emit(`${paused} = icmp sgt i32 ${now}, 0`);
    this.host.emit(`${asked} = or i32 ${now}, ${ASKED}`);
    this.host.emit(`${kept} = select i1 ${paused}, i32 ${asked}, i32 ${now}`);
    this.host.emit(`store i32 ${kept}, ptr ${state}`);
    const ranEnd = this.host.block;
    this.host.emit(`br label %${join}`);
    this.host.startBlock(skip);
    const finished = this.answer(undefined, g.yields, g.returns, given);
    const skipEnd = this.host.block;
    this.host.emit(`br label %${join}`);
    this.host.startBlock(join);
    const result = this.host.temp();
    const type = this.host.tables.typing.nextResult(g.yields, g.returns);
    this.host.emit(
      `${result} = phi ${this.host.llvm(type)} [ ${ran}, %${ranEnd} ], [ ${finished}, %${skipEnd} ]`,
    );
    return result;
  }

  // In a generator's drop: one stopped at a `yield` inside a `try` with a `finally` resumes there
  // to leave, as `return()` makes it, running its `finally` blocks, and what that gives is
  // dropped. Gives the frame `%v` as that left it, for the drop to free what it still holds.
  closeDropped(this: Mut<this>, generator: GeneratorType): string {
    const g = this.host.tables.typing.rec(generator);
    const t = this.host.llvm(generator);
    const slot = this.host.alloca(t);
    this.host.emit(`store ${t} %v, ptr ${slot}`);
    const [state, was, paused, asked, unasked, suspended] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    const [closing, result, left] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    const [close, after] = [this.host.label(), this.host.label()];
    this.host.emit(`${state} = getelementptr ${t}, ptr ${slot}, i32 0, i32 0`);
    this.host.emit(`${was} = load i32, ptr ${state}`);
    this.host.emit(`${paused} = icmp sgt i32 ${was}, 0`);
    this.host.emit(`${asked} = and i32 ${was}, ${ASKED}`);
    this.host.emit(`${unasked} = icmp eq i32 ${asked}, 0`);
    this.host.emit(`${suspended} = and i1 ${paused}, ${unasked}`);
    this.host.emit(`br i1 ${suspended}, label %${close}, label %${after}`);
    this.host.startBlock(close);
    this.host.emit(`${closing} = or i32 ${was}, ${CLOSING + DROPPING}`);
    this.host.emit(`store i32 ${closing}, ptr ${state}`);
    const target = this.host.generatorOf.get(generator)!;
    const given =
      g.sends !== undefined
        ? `, ${this.host.llvm(g.sends)} zeroinitializer, i1 false`
        : "";
    const [resultType, symbol] = [
      this.host.resultType(target),
      this.host.symbol(target),
    ];
    this.host.emit(
      `${result} = call ${resultType} ${symbol}(ptr ${slot}${given})`,
    );
    const next = this.host.tables.typing.nextResult(g.yields, g.returns);
    if (g.throws === undefined) this.host.dispose(result, next);
    else {
      // A `finally` that throws leaves the error where the answer would be.
      const [failed, gave, bit, answer, error] = [
        this.host.label(),
        this.host.label(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      this.host.emit(`${bit} = extractvalue ${resultType} ${result}, 0`);
      this.host.emit(`br i1 ${bit}, label %${failed}, label %${gave}`);
      this.host.startBlock(gave);
      this.host.emit(`${answer} = extractvalue ${resultType} ${result}, 1`);
      this.host.dispose(answer, next);
      this.host.emit(`br label %${after}`);
      this.host.startBlock(failed);
      this.host.emit(`${error} = extractvalue ${resultType} ${result}, 2`);
      this.host.dispose(error, g.throws);
    }
    this.host.emit(`br label %${after}`);
    this.host.startBlock(after);
    this.host.emit(`${left} = load ${t}, ptr ${slot}`);
    return left;
  }

  // `g.throw(e)`: a generator suspended at a `yield` resumes there with `e` raised, and gives
  // what it does next; one not started or finished is finished, and `e` comes straight back out.
  throwGenerator(
    this: Mut<this>,
    generator: GeneratorType,
    at: string,
    raising: Ref<Expr>,
    error: string,
  ): string {
    const g = this.host.tables.typing.rec(generator);
    const [state, was, suspended] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(
      `${state} = getelementptr ${this.host.llvm(generator)}, ptr ${at}, i32 0, i32 0`,
    );
    this.host.emit(`${was} = load i32, ptr ${state}`);
    this.host.emit(`${suspended} = icmp sgt i32 ${was}, 0`);
    const [resume, fail] = [this.host.label(), this.host.label()];
    this.host.emit(`br i1 ${suspended}, label %${resume}, label %${fail}`);
    this.host.startBlock(fail);
    this.host.emit(`store i32 -1, ptr ${state}`);
    this.host.raised(raising, error);
    this.host.startBlock(resume);
    const field = this.givenField(generator, at, GIVEN_ERROR);
    this.host.emit(`store ${this.host.llvm(g.throws!)} ${error}, ptr ${field}`);
    const throwing = this.host.temp();
    this.host.emit(`${throwing} = or i32 ${was}, ${THROWING}`);
    this.host.emit(`store i32 ${throwing}, ptr ${state}`);
    return this.resume(generator, at, raising);
  }

  // Drops a value `next(x)` sent that nothing takes.
  dropSent(this: Mut<this>) {
    const generator = this.host.cur().generator;
    const sends =
      generator === undefined
        ? undefined
        : this.host.tables.typing.rec(generator).sends;
    if (sends === undefined) return;
    // An async generator's is taken out of its frame even when it needs no drop, so a later
    // resume finds none.
    const [sent, has] = this.sentValue();
    if (!this.host.needsDrop(sends)) return;
    this.droppedIf(has, sent, sends);
  }

  // Drops `v` when `has` holds.
  private droppedIf(this: Mut<this>, has: string, v: string, type: Type) {
    const [drop, on] = [this.host.label(), this.host.label()];
    this.host.emit(`br i1 ${has}, label %${drop}, label %${on}`);
    this.host.startBlock(drop);
    this.dispose(v, type);
    this.host.emit(`br label %${on}`);
    this.host.startBlock(on);
  }

  // What `next(x)` sent the generator being emitted, and whether it sent one: a synchronous
  // one's resume is given them, and an async one's are moved out of its frame.
  sentValue(this: Mut<this>): [string, string] {
    const generator = this.host.cur().generator!;
    const g = this.host.tables.typing.rec(generator);
    if (g.async !== true) return ["%sent", "%sent.has"];
    const has = this.taken("%given.sent.has", "boolean");
    return [this.taken("%given.sent", g.sends!), has];
  }

  // An async generator's `next(x)`, or `next()`, leaves what it sends in the frame at `at` for
  // the resume reaching its `yield`. One a cancelled `next` left there, the generator having gone
  // on from an `await` rather than a `yield`, drops first.
  sendInto(
    this: Mut<this>,
    generator: GeneratorType,
    at: string,
    sent?: string,
  ) {
    const sends = this.host.tables.typing.rec(generator).sends!;
    const [value, has] = [
      this.givenField(generator, at, GIVEN_SENT),
      this.givenField(generator, at, GIVEN_SENT_HAS),
    ];
    if (this.host.needsDrop(sends)) {
      const [was, old] = [this.host.temp(), this.host.temp()];
      this.host.emit(`${was} = load i1, ptr ${has}`);
      this.host.emit(`${old} = load ${this.host.llvm(sends)}, ptr ${value}`);
      this.droppedIf(was, old, sends);
    }
    this.host.emit(
      `store ${this.host.llvm(sends)} ${sent ?? "zeroinitializer"}, ptr ${value}`,
    );
    this.host.emit(`store i1 ${sent !== undefined}, ptr ${has}`);
  }

  // A variable's slot: an alloca, or in a generator, the frame's field, reached on entry.
  reserve(this: Mut<this>, local: LocalId, arg: usize = 0): void {
    const slot2 = this.slot(local);
    if (!this.host.framed.has(slot2)) {
      const slot3 = this.slot(local);
      const part = this.host.loc(local).type;
      const align = this.host.alignOf(part);
      const line =
        align !== undefined
          ? `  ${slot3} = alloca ${this.host.llvm(part)}, align ${align}`
          : `  ${slot3} = alloca ${this.host.llvm(part)}`;
      this.host.allocas.push(line);
      this.declareVariable(local, arg);
    }
  }

  // In a `-g` build, the mark `withDebugInfo` turns into a variable a debugger can show: where it
  // is declared, or `-` for the function's start, its parameter number or 0, its slot, its name
  // and its type.
  declareVariable(this: Mut<this>, local: LocalId, arg: usize) {
    if (!this.host.debuggingOn) return;
    const name =
      this.host.loc(local).name === "%" ? "topic" : this.host.loc(local).name;
    const type = this.host.loc(local).type;
    // One of no size has nothing to show, and Apple's clang 21 crashes on it under ASan.
    if (sizeOf(this.host.tables.typing, type)[0] === 0) return;
    const shown = debugType(this.host.tables.typing, type, 0);
    const mark = `  ;fsh.var ${this.host.site === undefined ? "-" : `${this.host.site!.start}`} ${arg} ${this.slot(local)} "${quoted(name)}" ${shown}`;
    this.host.allocas.push(mark);
  }

  slot(this: Mut<this>, local: LocalId): string {
    const at = this.host.captured.get(local);
    if (at !== undefined && at !== "") return at;
    let n = this.host.numbered.get(local);
    if (n === undefined) {
      n = this.host.numbered.size;
      this.host.numbered.set(local, n);
    }
    // Its number follows a dot, as no other name in a function's IR puts one. Quoted unless
    // plain, so any name a variable may have, `café` or a pattern's `[a, b]`, is a valid one.
    const written = this.host.loc(local).name;
    // A variable kept for an await or a yield is named by a node's id, which a rebuild numbers anew.
    const plain =
      written === "%"
        ? "topic"
        : written.replace(/^(awaited|yielded|early|copied|lent) \d+$/, "$1");
    const name = `${plain}.${n}`;
    return /^[-\w$.]+$/.test(name) ? `%${name}` : `%"${name}"`;
  }

  statement(this: Mut<this>, s: Ref<Stmt>): void {
    if (this.host.tree().isUnreached(s.id)) return;
    const outer = this.host.siteNow();
    this.host.site = { start: s.start, end: s.end };
    this.host.started++;
    this.lowerStatement(s);
    this.host.site = outer;
  }

  lowerStatement(this: Mut<this>, s: Ref<Stmt>) {
    switch (s.kind) {
      case "expr":
        if (s.expr.kind === "yield") {
          this.yielded(s.expr);
          return;
        }
        this.host.effect(s.expr);
        this.transfers().settle();
        return;
      case "block":
      case "unsafe":
        this.transfers().scoped(s.body);
        return;
      // A trap a debugger stops at and can continue past; a release build leaves it out.
      case "debugger":
        if (this.host.release) return;
        this.host.intrinsics.add("declare void @llvm.debugtrap()");
        this.host.emit("call void @llvm.debugtrap()");
        return;
      // A comptime block runs while compiling and leaves nothing to run.
      case "comptime":
        const part = this.host.current;
        try {
          this.host.ranComptime.add(this.host.current);
          this.host.comptimeAt(part, s);
        } catch (err) {
          this.host.deferred(err as CompileError);
        }
        return;
      case "if": {
        if (
          s.cond.kind === "matchesPattern" &&
          bindings(s.cond.pattern).length > 0
        ) {
          this.ifMatches(s);
          return;
        }
        const cond = this.host.value(s.cond, false);
        this.transfers().settle();
        const then = this.host.label();
        const otherwise = s.else !== undefined ? this.host.label() : undefined;
        const end = this.host.label();
        this.numbers().branchOn(s.cond, cond, then, otherwise ?? end);
        this.host.startBlock(then);
        this.transfers().scoped(s.then);
        this.host.emit(`br label %${end}`);
        if (
          s.else !== undefined &&
          otherwise !== undefined &&
          otherwise !== ""
        ) {
          this.host.startBlock(otherwise);
          this.transfers().scoped(s.else);
          this.host.emit(`br label %${end}`);
        }
        this.host.startBlock(end);
        return;
      }
      case "while": {
        this.host.reserveC(s.cond);
        const test = this.host.label();
        const loop = this.host.label();
        const end = this.host.label();
        this.host.emit(`br label %${test}`);
        this.host.startBlock(test);
        this.preempt(s);
        const cond = this.host.value(s.cond, false);
        this.transfers().settle();
        this.numbers().branchOn(s.cond, cond, loop, end);
        this.host.startBlock(loop);
        this.host.exits.set(stmtKey(s), {
          exit: end,
          next: test,
          depth: this.host.scopes.length,
        });
        this.transfers().scoped(s.body);
        this.host.emit(`br label %${test}`);
        this.host.startBlock(end);
        return;
      }
      case "for": {
        // The initializer's variables last for the whole loop.
        this.host.scopes.push({ transient: false, held: [] });
        if (s.init !== undefined) this.host.statement(s.init);
        if (s.test !== undefined) this.host.reserveC(s.test);
        if (s.update !== undefined) this.host.reserveC(s.update);
        const [test, loop, next, end] = [
          this.host.label(),
          this.host.label(),
          this.host.label(),
          this.host.label(),
        ];
        this.host.emit(`br label %${test}`);
        this.host.startBlock(test);
        this.preempt(s);
        const cond =
          s.test !== undefined ? this.host.value(s.test, false) : undefined;
        this.transfers().settle();
        if (s.test !== undefined && cond !== undefined && cond !== "")
          this.numbers().branchOn(s.test, cond, loop, end);
        else this.host.emit(`br label %${loop}`);
        this.host.startBlock(loop);
        this.host.exits.set(stmtKey(s), {
          exit: end,
          next,
          depth: this.host.scopes.length,
        });
        this.proveIndexes(s);
        this.transfers().scoped(s.body);
        this.host.emit(`br label %${next}`);
        this.host.startBlock(next);
        if (s.update !== undefined && s.update.kind === "sequence") {
          for (const part of s.update.exprs) {
            this.host.effect(part);
            this.transfers().settle();
          }
        } else if (s.update !== undefined) this.host.effect(s.update);
        this.transfers().settle();
        this.host.emit(`br label %${test}`);
        this.host.startBlock(end);
        this.transfers().drop(this.host.scopes.length - 1);
        this.host.scopes.pop();
        return;
      }
      // The array is read once; one the loop made itself is owned by the loop until it ends.
      // Each pass gives the variable a pointer to its element, or a copy of a Copy one.
      case "forOf": {
        const via = this.host.tree().iteratorOf(s.id);
        if (via !== undefined) {
          const get2 = this.host.typeAt(via)!;
          this.generatorLoop(s, get2, via);
          return;
        }
        const iterated = this.host.typeAt(s.right)!;
        if (s.await) {
          this.awaitLoop(s, iterated);
          return;
        }
        const yielding = this.host.referent(iterated);
        if (this.host.kindOf(yielding) === "generator") {
          this.generatorLoop(s, iterated, s.right);
          return;
        }
        if (
          this.host.tables.typing.lower(this.host.valueType(s.right)) ===
          "string"
        ) {
          this.stringLoop(s);
          return;
        }
        const get4 = this.host.typeAt(s.right)!;
        const inline = this.host.referent(get4);
        const ir = this.host.recOf(inline);
        if (ir?.kind === "fixed") {
          this.fixedLoop(s, inline as FixedType);
          return;
        }
        if (ir?.kind === "map") {
          this.host.mapLoop(s, inline as MapType);
          return;
        }
        if (
          this.host.resuming === undefined &&
          s.mutable !== true &&
          s.right.kind === "call" &&
          s.right.args.length === 0 &&
          s.right.optional !== true &&
          s.right.callee.kind === "member" &&
          s.right.callee.optional !== true &&
          (s.right.callee.name === "keys" ||
            s.right.callee.name === "values" ||
            s.right.callee.name === "entries")
        ) {
          const target: Ref<Expr> = s.right.callee.object;
          const targetType = this.host.typeAt(target);
          if (targetType !== undefined) {
            const mapInline = this.host.referent(targetType);
            const mr = this.host.recOf(mapInline);
            if (
              mr?.kind === "map" &&
              mr.dict !== true &&
              this.mapViewUnchanged(s.body, target, targetType)
            ) {
              const viewName = s.right.callee.name;
              const view: "keys" | "values" | "entries" =
                viewName === "keys"
                  ? "keys"
                  : viewName === "values"
                    ? "values"
                    : "entries";
              this.host.mapViewLoop(s, target, mapInline as MapType, view);
              return;
            }
          }
        }
        const type = this.host.valueType(s.right) as ArrayType;
        const soaLoop = soaElementClass(this.host.tables.typing, type);
        const arrLlvm = soaLoop !== undefined ? this.host.llvm(type) : ARRAY;
        const local = this.host.resolved(s.left as Stmt);
        this.host.scopes.push({ transient: false, held: [] });
        // The array, and the position reached, live in slots: a generator's loop may stop at a
        // `yield` and go on in a later call.
        const [held, counter] = [
          this.loopSlot(s, 0, arrLlvm),
          this.loopSlot(s, 1, "i64"),
        ];
        // In a generator, the frame says whether the loop owns its array.
        const kept = this.frameKept(s);
        const chosen = this.loopChosen(s, s.right);
        if (chosen !== undefined) {
          const v = this.host.temp();
          this.host.emit(`${v} = load ${arrLlvm}, ptr ${chosen}`);
          this.host.emit(`store ${arrLlvm} ${v}, ptr ${held}`);
        } else if (
          kept !== undefined
            ? this.host.kindOf(kept) === "array"
            : loopOwns(this.host.tables, this.host.current, s.right)
        ) {
          this.transfers().own(held, type);
          const line = `store ${arrLlvm} ${this.transfers().owned(s.right)}, ptr ${held}`;
          this.host.emit(line);
        } else {
          const line2 = `store ${arrLlvm} ${this.host.value(s.right, false)}, ptr ${held}`;
          this.host.emit(line2);
        }
        this.transfers().settle();
        this.host.emit(`store i64 0, ptr ${counter}`);
        const [test, loop, next, end] = [
          this.host.label(),
          this.host.label(),
          this.host.label(),
          this.host.label(),
        ];
        this.host.emit(`br label %${test}`);
        this.host.startBlock(test);
        this.preempt(s);
        const [i, more, array, length, data] = [
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
        ];
        this.host.emit(`${i} = load i64, ptr ${counter}`);
        this.host.emit(`${array} = load ${arrLlvm}, ptr ${held}`);
        if (soaLoop !== undefined) {
          this.host.emit(`${length} = extractvalue ${arrLlvm} ${array}, 0, 1`);
        } else {
          this.host.emit(`${length} = extractvalue ${ARRAY} ${array}, 1`);
        }
        this.host.emit(`${more} = icmp ult i64 ${i}, ${length}`);
        this.host.emit(`br i1 ${more}, label %${loop}, label %${end}`);
        this.host.startBlock(loop);
        this.host.exits.set(stmtKey(s), {
          exit: end,
          next,
          depth: this.host.scopes.length,
        });
        this.host.scopes.push({ transient: false, held: [] });
        this.reserve(local);
        const slot2 = this.slot(local);
        const part2 = this.host.loc(local).type;
        this.transfers().own(slot2, part2);
        const part6 = this.host.loc(local).type;
        if (soaLoop !== undefined) {
          const clsLlvm = this.host.llvm(soaLoop);
          const fields = soaFields(this.host.tables.typing, soaLoop);
          let assembled = "undef";
          for (let k: usize = 0; k < fields.length; k++) {
            const f: Ref<Field> = fields[k]!;
            const fLlvm = this.host.llvm(f.type);
            const [colData, colSlot, colVal, nextVal] = [
              this.host.temp(),
              this.host.temp(),
              this.host.temp(),
              this.host.temp(),
            ];
            this.host.emit(
              `${colData} = extractvalue ${arrLlvm} ${array}, ${k}, 0`,
            );
            this.host.emit(
              `${colSlot} = getelementptr ${fLlvm}, ptr ${colData}, i64 ${i}`,
            );
            this.host.emit(`${colVal} = load ${fLlvm}, ptr ${colSlot}`);
            const path = this.host.tables.typing
              .fieldPath(soaLoop, f.name)
              .join(", ");
            this.host.emit(
              `${nextVal} = insertvalue ${clsLlvm} ${assembled}, ${fLlvm} ${colVal}, ${path}`,
            );
            assembled = nextVal;
          }
          if (
            this.host.isRef(part6) &&
            !this.host.isRef(this.host.tables.typing.rec(type).element)
          ) {
            const tmp = this.host.alloca(clsLlvm);
            this.host.emit(`store ${clsLlvm} ${assembled}, ptr ${tmp}`);
            const localSlot = this.slot(local);
            this.host.emit(`store ptr ${tmp}, ptr ${localSlot}`);
          } else {
            const line4 = `store ${this.host.llvm(part6)} ${this.copied(assembled, this.host.tables.typing.rec(type).element)}, ptr ${this.slot(local)}`;
            this.host.emit(line4);
          }
        } else {
          const at = this.host.temp();
          this.host.emit(`${data} = extractvalue ${ARRAY} ${array}, 0`);
          const halfLoop =
            this.host.tables.typing.typedName(type) === "Float16Array";
          this.host.emit(
            `${at} = getelementptr ${halfLoop ? "half" : this.host.llvm(this.host.tables.typing.rec(type).element)}, ptr ${data}, i64 ${i}`,
          );
          // A reference element is itself the loop's value; any other reference borrows the slot.
          if (
            this.host.isRef(part6) &&
            !this.host.isRef(this.host.tables.typing.rec(type).element)
          ) {
            if (halfLoop) {
              const [h, bits, v] = [
                this.host.temp(),
                this.host.temp(),
                this.host.temp(),
              ];
              const tmp = this.host.alloca("double");
              this.host.emit(`${h} = load half, ptr ${at}`);
              this.host.emit(`${bits} = bitcast half ${h} to i16`);
              this.host.emit(
                `${v} = call double @fsh_rt_f16_to_f64(i16 ${bits})`,
              );
              this.host.emit(`store double ${v}, ptr ${tmp}`);
              const localSlot = this.slot(local);
              this.host.emit(`store ptr ${tmp}, ptr ${localSlot}`);
            } else {
              const line3 = `store ptr ${at}, ptr ${this.slot(local)}`;
              this.host.emit(line3);
            }
          } else {
            let v: string;
            if (halfLoop) {
              const [h, bits] = [this.host.temp(), this.host.temp()];
              v = this.host.temp();
              this.host.emit(`${h} = load half, ptr ${at}`);
              this.host.emit(`${bits} = bitcast half ${h} to i16`);
              this.host.emit(
                `${v} = call double @fsh_rt_f16_to_f64(i16 ${bits})`,
              );
            } else {
              v = this.host.temp();
              this.host.emit(
                `${v} = load ${this.host.llvm(this.host.tables.typing.rec(type).element)}, ptr ${at}`,
              );
            }
            const part7 = this.host.loc(local).type;
            const line4 = `store ${this.host.llvm(part7)} ${this.copied(v, this.host.tables.typing.rec(type).element)}, ptr ${this.slot(local)}`;
            this.host.emit(line4);
          }
        }
        for (const each of s.body) this.host.statement(each);
        this.transfers().drop(this.host.scopes.length - 1);
        this.host.scopes.pop();
        this.host.emit(`br label %${next}`);
        this.host.startBlock(next);
        const [now, after] = [this.host.temp(), this.host.temp()];
        this.host.emit(`${now} = load i64, ptr ${counter}`);
        this.host.emit(`${after} = add i64 ${now}, 1`);
        this.host.emit(`store i64 ${after}, ptr ${counter}`);
        this.host.emit(`br label %${test}`);
        this.host.startBlock(end);
        this.transfers().drop(this.host.scopes.length - 1);
        this.host.scopes.pop();
        return;
      }
      case "doWhile": {
        this.host.reserveC(s.cond);
        const [loop, test, end] = [
          this.host.label(),
          this.host.label(),
          this.host.label(),
        ];
        this.host.emit(`br label %${loop}`);
        this.host.startBlock(loop);
        this.host.exits.set(stmtKey(s), {
          exit: end,
          next: test,
          depth: this.host.scopes.length,
        });
        this.transfers().scoped(s.body);
        this.host.emit(`br label %${test}`);
        this.host.startBlock(test);
        this.preempt(s);
        const cond = this.host.value(s.cond, false);
        this.transfers().settle();
        this.numbers().branchOn(s.cond, cond, loop, end);
        this.host.startBlock(end);
        return;
      }
      case "switch": {
        let written = false;
        for (const c of s.cases)
          if (c.test !== undefined && this.host.writes(c.test)) written = true;
        if (!written) this.host.looksAt(s.discriminant, true);
        const tested = this.host.value(s.discriminant, false);
        const subject = this.transfers().kept(s.discriminant, tested, written);
        // A subject the switch made is released on the way into the body that runs, and stays
        // pending through the tests, so an error raised in one drops it too.
        const held = this.host.pending.slice(this.host.floor as i64);
        let entries: [string, string][] = [];
        const subjectType = this.host.valueType(s.discriminant);
        const bodies = s.cases.map(() => this.host.label());
        const end = this.host.label();
        this.host.exits.set(stmtKey(s), {
          exit: end,
          depth: this.host.scopes.length,
        });
        // The cases share one scope.
        this.host.scopes.push({ transient: false, held: [] });
        // The tests run in order; when none matches, control goes to `default`, wherever it sits.
        // Many string literals are told apart by their hash instead, each tested once.
        // Constant integer cases lower directly to an LLVM `switch` for jump-table dispatch.
        const fallback = s.cases.findIndex((c) => c.test === undefined);
        const intSwitch = this.intSwitchCases(subjectType, s.cases);
        if (intSwitch !== undefined) {
          const intTy = this.host.llvm(subjectType);
          const defaultTarget = this.dynamic().enterCase(
            held.length > 0,
            entries,
            fallback < 0 ? end : bodies[fallback as usize]!,
          );
          let arms: string[] = [];
          for (const [val, at] of intSwitch) {
            const target = this.dynamic().enterCase(
              held.length > 0,
              entries,
              bodies[at]!,
            );
            arms.push(`${intTy} ${val}, label %${target}`);
          }
          this.host.emit(
            `switch ${intTy} ${subject}, label %${defaultTarget} [ ${arms.join(" ")} ]`,
          );
        } else {
          const dispatch =
            subjectType === "string" ? this.caseDispatch(s.cases) : undefined;
          if (dispatch !== undefined) {
            const rest = this.host.label();
            const candidates = dispatch.keys.map(() => this.host.label());
            this.hashSwitch(subject, dispatch, candidates, rest);
            for (let k: usize = 0; k < candidates.length; k++) {
              this.host.startBlock(candidates[k]!);
              const at = dispatch.keys[k]!.at;
              const test: Ref<Expr> = s.cases[at]!.test!;
              const candidate = this.host.value(test, false);
              const candidateType = this.host.valueType(test);
              const equal = new Conversions(this.host).equals(
                subject,
                subjectType,
                candidate,
                candidateType,
              );
              this.transfers().settle(this.host.floor + held.length);
              const into = this.dynamic().enterCase(
                held.length > 0,
                entries,
                bodies[at]!,
              );
              this.host.emit(`br i1 ${equal}, label %${into}, label %${rest}`);
            }
            this.host.startBlock(rest);
          }
          let iAt: usize = 0;
          for (const c of s.cases) {
            if (dispatch !== undefined) break;
            const i = iAt;
            iAt++;
            if (c.test === undefined) continue;
            const test = this.host.value(c.test, false);
            const equal = new Conversions(this.host).equals(
              subject,
              subjectType,
              test,
              this.host.valueType(c.test),
            );
            this.transfers().settle(this.host.floor + held.length);
            const next = this.host.label();
            const line7 = `br i1 ${equal}, label %${this.dynamic().enterCase(held.length > 0, entries, bodies[i]!)}, label %${next}`;
            this.host.emit(line7);
            this.host.startBlock(next);
          }
          const line8 = `br label %${this.dynamic().enterCase(held.length > 0, entries, fallback < 0 ? end : bodies[fallback as usize]!)}`;
          this.host.emit(line8);
        }
        this.host.pending.splice(this.host.floor as i64);
        for (const [via, body] of entries) {
          this.host.startBlock(via);
          for (const p of held) this.host.pending.push({ ...p });
          this.transfers().settle();
          this.host.emit(`br label %${body}`);
        }
        let iAt2: usize = 0;
        for (const c of s.cases) {
          const i = iAt2;
          iAt2++;
          this.host.startBlock(bodies[i]!);
          c.body.forEach((s) => this.host.statement(s));
          this.host.emit(
            `br label %${i + 1 < bodies.length ? bodies[i + 1]! : end}`,
          );
        }
        this.host.startBlock(end);
        this.transfers().drop(this.host.scopes.length - 1);
        this.host.scopes.pop();
        return;
      }
      case "labeled": {
        const end = this.host.label();
        this.host.exits.set(stmtKey(s), {
          exit: end,
          depth: this.host.scopes.length,
        });
        this.host.statement(s.body);
        this.host.emit(`br label %${end}`);
        this.host.startBlock(end);
        return;
      }
      case "break":
      case "continue": {
        const target = this.host.exits.getById(this.host.jumpAt(s)!)!;
        this.futures().jump(
          s.kind === "break" ? target.exit : target.next!,
          target.depth,
        );
        const label2 = this.host.label();
        this.host.startBlock(label2);
        return;
      }
      case "return":
        if (this.host.jumpAt(s) !== undefined) {
          this.given(s, this.host.jumpAt(s)!);
        } else if (s.value !== undefined && this.givesNothing()) {
          // An arrow's expression body may be a call returning nothing.
          this.host.effect(s.value);
          if (this.host.resuming === undefined)
            this.host.emitContractExit(undefined);
          this.transfers().settle();
          this.futures().leave(undefined);
        } else {
          // A future's inferred result is widened from what its returns give, as a `let` is.
          let v: string | undefined;
          if (s.value !== undefined) {
            v = this.transfers().owned(s.value);
            if (
              this.host.cur().future !== undefined ||
              this.host.cur().generator !== undefined
            ) {
              const [from, to] = [
                this.host.valueType(s.value),
                this.futures().gives(),
              ];
              v = this.host.convert(v, from, to);
            }
          } else {
            v = undefined;
          }
          if (this.host.resuming === undefined)
            this.host.emitContractExit(v);
          this.transfers().settle();
          this.futures().leave(v);
        }
        // Anything after a return goes in a fresh block that nothing branches to.
        const label3 = this.host.label();
        this.host.startBlock(label3);
        return;
      case "throw":
        const owned2 = this.transfers().owned(s.value);
        this.host.raised(s, owned2);
        this.host.pending.splice(this.host.floor as i64);
        const label4 = this.host.label();
        this.host.startBlock(label4);
        return;
      // An error raised in the block is stored where the catch reads it, and the catch runs.
      // A `finally` runs however the two are left, then carries on the way they were left.
      case "try": {
        const finishes = s.finalizer !== undefined;
        const pausing =
          finishes && this.host.resuming !== undefined
            ? this.host.cur().frame!.finallies.get(s)
            : undefined;
        if (pausing !== undefined) {
          const slots = this.leftSlots(pausing)!.clone();
          this.futures().enter(`%loop${pausing}`, slots);
        } else if (finishes) this.futures().enter();
        const after = this.host.label();
        const done = (cg: Mut<H>) => {
          if (finishes)
            new Futures(cg).exit("normal", {
              how: "branch",
              to: after,
              depth: 0,
              slot: "",
              type: "void",
            });
          else cg.emit(`br label %${after}`);
        };
        const caught = this.host.tree().caughtOf(s.id);
        if (s.handler === undefined || caught === undefined) {
          this.transfers().scoped(s.block);
          done(this.host);
        } else {
          const local =
            s.param !== undefined ? this.host.resolved(s) : undefined;
          const type = caught;
          const [label, slot] = [
            this.host.label(),
            this.host.alloca(this.host.llvm(type)),
          ];
          const handler = {
            label,
            slot,
            depth: this.host.scopes.length,
            floor: this.host.floor,
          };
          this.host.handlers.push(handler);
          this.transfers().scoped(s.block);
          this.host.handlers.pop();
          done(this.host);
          this.host.startBlock(label);
          this.host.scopes.push({ transient: false, held: [] });
          const caught = this.host.temp();
          this.host.emit(
            `${caught} = load ${this.host.llvm(type)}, ptr ${slot}`,
          );
          // The catch's variable owns the error; with none, the error is dropped here.
          if (local !== undefined) {
            this.reserve(local);
            const slot3 = this.slot(local);
            const part4 = this.host.loc(local).type;
            this.transfers().own(slot3, part4);
            const line5 = `store ${this.host.llvm(type)} ${caught}, ptr ${this.slot(local)}`;
            this.host.emit(line5);
          } else this.dispose(caught, type);
          s.handler.forEach((s) => this.host.statement(s));
          this.transfers().drop(this.host.scopes.length - 1);
          this.host.scopes.pop();
          done(this.host);
        }
        if (finishes) {
          const region = this.host.finallies.pop()!;
          this.host.startBlock(region.label);
          // What a way out keeps while the finally runs is dropped if the finally leaves its own way.
          this.host.scopes.push({ transient: false, held: [] });
          for (const { slot, type } of region.slots.values())
            this.transfers().own(slot, type);
          if (pausing !== undefined && this.futures().closesAtAwaits()) {
            // Rule for a future dropped or cancelled while suspended: dropping an unpolled or
            // suspended future drops its frame synchronously and cannot await async `finally`
            // blocks (just as Rust cannot run async drop on drop). The async `finally` runs on
            // all polled completion paths (normal fallthrough, return, break/continue, throw),
            // while synchronous `finally` blocks and `Symbol.dispose` destructors still run on
            // cancel/drop.
            const runFinally = this.host.label();
            const skipFinally = this.host.label();
            this.host.emit(
              `br i1 %closing, label %${skipFinally}, label %${runFinally}`,
            );
            this.host.startBlock(runFinally);
            this.transfers().scoped(s.finalizer!);
            this.host.emit(`br label %${skipFinally}`);
            this.host.startBlock(skipFinally);
          } else {
            this.transfers().scoped(s.finalizer!);
          }
          this.leftBy(region);
          this.host.scopes.pop();
        }
        this.host.startBlock(after);
        return;
      }
      case "let": {
        if (madeConst(s) !== undefined) {
          this.makeConst(s);
          return;
        }
        const local = this.host.resolved(s);
        this.reserve(local);
        const slot4 = this.slot(local);
        const part5 = this.host.loc(local).type;
        this.transfers().own(slot4, part5);
        // A variable declared without a value starts empty, as a moved-out one is.
        const init: Ref<Expr | undefined> = s.declarations[0]!.init;
        const part8 = this.host.loc(local).type;
        this.host.boxed = undefined;
        const given =
          init !== undefined ? this.transfers().owned(init) : "zeroinitializer";
        const boxed = this.host.boxed.clone();
        if (s.keyword === "const" && boxed !== undefined && boxed.dyn === given)
          this.host.knownTables.set(local, boxed.vtable);
        const line6 = `store ${this.host.llvm(part8)} ${given}, ptr ${this.slot(local)}`;
        this.host.emit(line6);
        this.transfers().settle();
        return;
      }
    }
  }

  // A top-level const's making at start-up: its value stored in its global, when comptime refused
  // to compute it; its first read, when one made on its first read may do more than compute;
  // nothing, when comptime computed it.
  makeConst(this: Mut<this>, s: Ref<Extract<Stmt, { kind: "let" }>>) {
    const name = madeConst(s);
    // How each is made, and whether its drop runs code, may change from one build to the next.
    this.host.ranComptime.add(this.host.current);
    let c: InstanceId | undefined = undefined;
    for (const made of this.host.startUpConsts)
      if (this.host.bodyAt(made).name === name) c = made;
    if (c === undefined) {
      let forced: InstanceId | undefined = undefined;
      for (const read of this.host.runtimeConsts)
        if (
          this.host.bodyAt(read).name === name &&
          !this.host.pureInitializer(read)
        )
          forced = read;
      if (forced !== undefined)
        this.host.lazyRead(forced!, { start: s.start, end: s.end });
      // One computed while compiling whose drop runs code takes its turn from where it is declared.
      const computed = this.host.computedDrops.get(name ?? "");
      if (computed !== undefined) {
        const global = this.host.constantGlobal(computed);
        if (this.host.filledConsts.has(computed))
          this.host.madeNow(computed, global);
      }
      return;
    }
    const local = this.host.resolved(s);
    const given = this.host.loc(local).type;
    const gives = this.host.inst(c!).returns;
    const init: Ref<Expr> = s.declarations[0]!.init!;
    let kept: string;
    // Another const's value, read where it lives, is copied out.
    if (this.host.isRef(given)) {
      const at = this.host.value(init, false);
      const loaded = this.host.temp();
      const shape = this.host.llvm(gives);
      this.host.emit(`${loaded} = load ${shape}, ptr ${at}`);
      kept = this.copied(loaded, gives);
    } else {
      const v = this.transfers().owned(init);
      kept = given === gives ? v : this.host.convert(v, given, gives);
    }
    const global = this.host.constantGlobal(c!);
    const shape = this.host.llvm(gives);
    this.host.emit(`store ${shape} ${kept}, ptr ${global}`);
    this.host.madeNow(c!, global);
    this.host.emit(
      `store atomic i32 2, ptr ${lazyState(global)} release, align 4`,
    );
    this.host.startUpMade.add(c!);
    this.transfers().settle();
  }

  // Notes the indexes a counting loop's condition proves in bounds. Its counter can't be negative:
  // a usize, or an i64 counted up from a literal 0 or more, which reaches the length long before it
  // could overflow.
  proveIndexes(this: Mut<this>, s: Ref<Stmt>): void {
    const loop = counting(s, this.host.tree());
    if (loop === undefined) return;
    const type = this.host.loc(loop.i).type;
    const natural =
      type === "usize" ||
      (type === "i64" && loop.from !== undefined && loop.from! >= 0n);
    const array = this.host.loc(loop.xs).type;
    const held = this.host.referent(array);
    if (!natural || this.host.recOf(held)?.kind !== "array") return;
    const at = this.host.current;
    if (captured(this.host.tables.arenas, at, loop.xs)) return;
    const lent = lending(this.host.tables.arenas, at, loop.xs);
    const found = proven(s, this.host.tree(), loop, lent);
    for (const id of found) this.host.proven.add(id);
  }

  // Constant integer case values for an integer switch, or undefined if any case is non-constant
  // or out of range for `subjectType`.
  intSwitchCases(
    this: Mut<this>,
    subjectType: Type,
    cases: Ref<SwitchCase[]>,
  ): [string, usize][] | undefined {
    const lowered = this.host.tables.typing.lower(subjectType);
    if (!isInteger(lowered)) return undefined;
    const info = integerInfo(lowered as Integer);
    const minVal = info.signed ? -(1n << BigInt(info.bits - 1)) : 0n;
    const maxVal = info.signed
      ? (1n << BigInt(info.bits - 1)) - 1n
      : (1n << BigInt(info.bits)) - 1n;
    const readInt = (e: Ref<Expr>): bigint | undefined => {
      if (e.kind === "int") return e.value;
      if (e.kind === "unary" && e.op === "-") {
        const v = readInt(e.operand);
        return v !== undefined ? -v : undefined;
      }
      if (e.kind === "unary" && e.op === "+") return readInt(e.operand);
      return undefined;
    };
    let seen = new Set<string>();
    let out: [string, usize][] = [];
    for (let i: usize = 0; i < cases.length; i++) {
      if (cases[i]!.test === undefined) continue;
      const v = readInt(cases[i]!.test!);
      if (v === undefined) return undefined;
      if (v < minVal || v > maxVal) return undefined;
      const key = `${v}`;
      if (seen.has(key)) continue;
      seen.add(key);
      out.push([key, i]);
    }
    if (out.length < 2) return undefined;
    return out;
  }

  // The hash dispatch of a switch whose every case tests a string literal.
  caseDispatch(cases: Ref<SwitchCase[]>): Dispatch | undefined {
    let tests: { text: string; at: usize }[] = [];
    for (let i: usize = 0; i < cases.length; i++) {
      if (cases[i]!.test === undefined) continue;
      const t: Ref<Expr> = cases[i]!.test!;
      if (t.kind !== "string") return undefined;
      tests.push({ text: t.value, at: i });
    }
    return dispatchOf(tests, HASHED_ARMS);
  }

  // The hash dispatch of a match's arms of string literals before its first arm of anything else.
  armDispatch(arms: Ref<MatchArm[]>): Dispatch | undefined {
    let tests: { text: string; at: usize }[] = [];
    for (let i: usize = 0; i < arms.length; i++) {
      const texts = literalTexts(arms[i]!.pattern);
      if (texts === undefined) return dispatchOf(tests, HASHED_ARMS);
      for (const text of texts) tests.push({ text, at: i });
    }
    return undefined;
  }

  // Branches on a string's hash: to each key's label, and to `otherwise` for any other hash.
  hashSwitch(
    this: Mut<this>,
    subject: string,
    d: Ref<Dispatch>,
    labels: Ref<string[]>,
    otherwise: string,
  ): void {
    const h = this.host.temp();
    this.host.emit(
      `${h} = call i32 @fsh_rt_str_hash(ptr ${subject}, i32 ${d.seed})`,
    );
    let cases: string[] = [];
    for (let k: usize = 0; k < d.keys.length; k++)
      cases.push(`i32 ${i32Text(d.keys[k]!.hash)}, label %${labels[k]!}`);
    this.host.emit(
      `switch i32 ${h}, label %${otherwise} [ ${cases.join(" ")} ]`,
    );
  }

  // A match: the subject is read once, then each arm's pattern is tested in order; a match binds
  // its names and runs its guard, and a failing guard drops what it bound and tries the next arm.
  // The checker made sure some arm matches. As a value, each arm gives one of its own. A value
  // the match made is its own, in a slot its bindings move parts out of, dropped with what is
  // left once the match ends; a place is read where it lives, and bindings point into it. A
  // coroutine's own subject that a paused arm's names point into is kept on the heap, where they
  // still find it after the frame moved.
  lowerMatch(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "match" }>>,
    wanted: boolean,
    lent?: Type,
  ): string | undefined {
    const behind: usize = this.host.heldBefore(e) ? 1 : 0;
    this.host.behind += behind;
    const v = this.loweredMatch(e, wanted, lent);
    this.host.behind -= behind;
    return v;
  }

  private loweredMatch(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "match" }>>,
    wanted: boolean,
    lent?: Type,
  ): string | undefined {
    const type = this.host.valueType(e.subject);
    let lasting: { slot: string; type: Type }[] = [];
    this.host.scopes.push({ transient: true, held: [] });
    let subject: string;
    let at: string | undefined;
    let whole: Type | undefined = undefined;
    const owning =
      this.host.fresh(e.subject) &&
      this.host.places().given(e.subject) === undefined;
    // A match whose arms pause keeps what lives across the pause in the frame.
    const kept =
      this.host.resuming !== undefined
        ? this.host.cur().frame!.matches.get(e)
        : undefined;
    const outside =
      kept !== undefined &&
      this.host.tables.typing.rec(this.host.resuming!.type).frame[kept]!
        .name === KEPT_SUBJECT;
    const holding = kept !== undefined ? this.startHolding(kept) : undefined;
    if (outside) {
      const read = this.keptSubject(e.subject, kept!, holding);
      subject = read.v;
      at = read.at;
    } else if (owning) {
      subject = this.host.value(e.subject, true);
      if (kept !== undefined) this.holdTemporaries(holding);
      at =
        kept !== undefined
          ? `%match${kept}`
          : this.host.alloca(this.host.llvm(type));
      this.transfers().own(at, type);
      this.host.emit(`store ${this.host.llvm(type)} ${subject}, ptr ${at}`);
    } else {
      let names: usize[] = [];
      for (const arm of e.arms)
        for (const b of bindings(arm.pattern)) names.push(b.id);
      const read = this.subjectRead(e.subject, names);
      if (kept !== undefined) this.holdTemporaries(holding);
      subject = read.v;
      at = read.at;
      whole = read.whole;
    }
    this.transfers().olderThanScope();
    const result = wanted ? this.host.typeAt(e) : undefined;
    const keptSlot =
      kept !== undefined &&
      result !== undefined &&
      result !== "void" &&
      result !== "never"
        ? `%match${kept + 1}`
        : undefined;
    const slot =
      result !== undefined
        ? (keptSlot ??
          this.host.alloca(lent !== undefined ? "ptr" : this.host.llvm(result)))
        : undefined;
    const end = this.host.label();
    // Many arms of string literals before any other are entered by the subject's hash, at the
    // first arm testing its string; any other hash goes to the first arm that isn't one.
    const dispatch = type === "string" ? this.armDispatch(e.arms) : undefined;
    let entered: string[] = [];
    if (dispatch !== undefined) {
      for (let k: usize = 0; k < e.arms.length; k++)
        entered.push(this.host.label());
      const other = e.arms.findIndex(
        (a) => literalTexts(a.pattern) === undefined,
      );
      let targets: string[] = [];
      for (const k of dispatch.keys) targets.push(entered[k.at]!);
      this.hashSwitch(subject, dispatch, targets, entered[other as usize]!);
      this.host.startBlock(entered[0]!);
    }
    for (let armAt: usize = 0; armAt < e.arms.length; armAt++) {
      const arm: Ref<MatchArm> = e.arms[armAt]!;
      const next =
        armAt + 1 < entered.length ? entered[armAt + 1]! : this.host.label();
      this.tested(arm.pattern, subject, next);
      this.host.scopes.push({ transient: true, held: [] });
      // A guarded arm copies what it binds, since a failing guard moves on to arms that may bind
      // the same parts.
      this.bindAll(
        arm.pattern,
        subject,
        at,
        owning && arm.guard === undefined,
        false,
        whole,
      );
      if (arm.guard !== undefined) {
        const mark = this.host.pending.length;
        const ok = this.host.value(arm.guard, false);
        this.transfers().settle(mark);
        const [body, failed] = [this.host.label(), this.host.label()];
        this.host.emit(`br i1 ${ok}, label %${body}, label %${failed}`);
        this.host.startBlock(failed);
        this.transfers().drop(this.host.scopes.length - 1);
        this.host.emit(`br label %${next}`);
        this.host.startBlock(body);
      }
      const mark = this.host.pending.length;
      if (arm.body.kind === "block") {
        const given = this.host.label();
        this.host.exits.set(stmtKey(arm.body), {
          exit: given,
          depth: this.host.scopes.length,
        });
        // Lent, what a block gives is a value of its own, which lasts the statement, or the loop
        // it is made for.
        const home = this.host.loopHomes.get(arm.body.id);
        const own =
          home ??
          (lent !== undefined
            ? this.host.alloca(this.host.llvm(lent))
            : undefined);
        if (own !== undefined && home === undefined) {
          this.host.allocas.push(
            `  store ${this.host.llvm(lent!)} zeroinitializer, ptr ${own}`,
          );
          lasting.push({ slot: own, type: lent! });
        }
        this.host.arms.set(
          stmtKey(arm.body),
          result !== undefined && slot !== undefined && slot !== ""
            ? { slot: own ?? slot, type: result }
            : undefined,
        );
        const outer = this.host.floor;
        this.host.floor = mark;
        this.host.statement(arm.body);
        this.host.floor = outer;
        this.host.emit(`br label %${given}`);
        this.host.startBlock(given);
        if (own !== undefined) this.host.emit(`store ptr ${own}, ptr ${slot!}`);
      } else if (lent !== undefined) {
        const at = this.host.borrowed(arm.body, lent);
        this.host.emit(`store ptr ${at}, ptr ${slot!}`);
        this.transfers().hoistPending(mark, lasting);
      } else {
        if (result !== undefined && slot !== undefined && slot !== "") {
          const line = `store ${this.host.llvm(result)} ${this.host.needsDrop(result) ? this.transfers().owned(arm.body) : this.host.value(arm.body, false)}, ptr ${slot}`;
          this.host.emit(line);
        } else this.host.effect(arm.body);
        this.transfers().settle(mark);
      }
      this.transfers().drop(this.host.scopes.length - 1);
      this.host.scopes.pop();
      this.host.emit(`br label %${end}`);
      this.host.startBlock(next);
    }
    this.host.emit("unreachable");
    this.host.startBlock(end);
    this.transfers().drop(this.host.scopes.length - 1);
    this.host.scopes.pop();
    if (result === undefined || slot === undefined || slot === "")
      return undefined;
    const v = this.host.temp();
    if (lent !== undefined) {
      this.host.emit(`${v} = load ptr, ptr ${slot}`);
      this.transfers().repushPending(lasting);
      return v;
    }
    this.host.emit(`${v} = load ${this.host.llvm(result)}, ptr ${slot}`);
    // Taken out, so a drop of the frame doesn't drop it again.
    if (slot === keptSlot)
      this.host.emit(
        `store ${this.host.llvm(result)} zeroinitializer, ptr ${slot}`,
      );
    return v;
  }

  // `x matches P` as a value: whether the pattern matches. A value just made is owned while it
  // is tested, and dropped after.
  lowerMatches(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "matchesPattern" }>>,
  ): string {
    this.host.scopes.push({ transient: true, held: [] });
    const type = this.host.valueType(e.expr);
    let subject: string;
    if (this.host.fresh(e.expr)) {
      subject = this.host.value(e.expr, true);
      const at = this.host.alloca(this.host.llvm(type));
      this.transfers().own(at, type);
      this.host.emit(`store ${this.host.llvm(type)} ${subject}, ptr ${at}`);
    } else subject = this.host.value(e.expr, false);
    this.transfers().olderThanScope();
    const [slot, done, result] = [
      this.host.alloca("i1"),
      this.host.label(),
      this.host.temp(),
    ];
    this.host.emit(`store i1 false, ptr ${slot}`);
    this.tested(e.pattern, subject, done);
    this.host.emit(`store i1 true, ptr ${slot}`);
    this.host.emit(`br label %${done}`);
    this.host.startBlock(done);
    this.host.emit(`${result} = load i1, ptr ${slot}`);
    this.transfers().drop(this.host.scopes.length - 1);
    this.host.scopes.pop();
    return result;
  }

  // A value a pattern is tested against, read once, and where it lives if it has a place: what a
  // reference points to, or the part of one a `!` or a check leaves. `whole` is what the place is
  // stored as where that is a union with more members than the type tested.
  private subjectRead(this: Mut<this>, e: Ref<Expr>, names: usize[]): Subject {
    const type = this.host.valueType(e);
    const read = this.host.typeAt(e)!;
    if (this.host.known.has(e)) return this.unplaced(e);
    if (this.host.isRef(read) && !this.host.isRef(type)) {
      const pointer = this.host.evaluate(e);
      this.host.known.set(exprKey(e), pointer);
      const v = this.host.value(e, false);
      this.host.known.delete(e);
      // One narrowed to several members is evaluated as a copy of them, and still points at the
      // whole union.
      const local = e.kind === "ident" ? this.host.localAt(e) : undefined;
      const declared =
        local !== undefined ? this.host.loc(local).type : undefined;
      if (
        local !== undefined &&
        declared !== undefined &&
        this.host.isRef(declared) &&
        this.host.kindOf(type) === "union"
      ) {
        const at = this.host.temp();
        const slot = this.slot(local);
        this.host.emit(`${at} = load ptr, ptr ${slot}`);
        return this.placed(v, at, this.host.referent(declared), type);
      }
      // So is a field holding a reference, which is read from the field as the pointer it is.
      if (
        e.kind === "member" &&
        this.host.tree().narrowedFieldOf(e.id) !== undefined &&
        this.host.kindOf(type) === "union"
      ) {
        const kept = this.host.stored(e);
        if (!this.host.isRef(kept) || !this.host.lendable(e.object, true))
          return { v, at: undefined, whole: undefined };
        const field = this.host.address(e, true);
        const at = this.host.temp();
        this.host.emit(`${at} = load ptr, ptr ${field}`);
        return this.placed(v, at, this.host.referent(kept), type);
      }
      return this.placed(v, pointer, this.host.referent(read), type);
    }
    if (this.host.coerced(e)) return this.unplaced(e);
    if (
      bare(e).kind === "member" &&
      this.host.tables.typing.holdsRecursive(type) &&
      this.host.lendable(e, true)
    ) {
      const stored = this.host.stored(e);
      if (this.transfers().remakes(stored, type)) {
        const place = this.host.address(e, true);
        const v = this.host.temp();
        this.host.emit(`${v} = load ${this.host.llvm(stored)}, ptr ${place}`);
        const lent = this.anyLent(names);
        return this.ownedCopy(v, stored, type, lent);
      }
      if (names.length === 0 || this.anyLent(names))
        this.host.looksAt(e, false);
    }
    if (this.host.lendable(e, true) && this.host.stored(e) === type) {
      const at = this.host.address(e, true);
      const v = this.host.temp();
      this.host.emit(`${v} = load ${this.host.llvm(type)}, ptr ${at}`);
      return { v, at, whole: undefined };
    }
    // A field holding its own type keeps its value in a block, and a union its members that do
    // in theirs: the value is read from there, and its parts are found there.
    if (bare(e).kind === "member" && this.host.lendable(e, true)) {
      const stored = this.host.stored(e);
      if (
        !this.host.isRef(stored) &&
        this.host.tables.typing.unfolded(stored) !== stored
      ) {
        const place = this.host.address(e, true);
        const at = this.transfers().blockOf(place, stored);
        const held = this.host.tables.typing.unfold(stored);
        const loaded = this.host.temp();
        this.host.emit(`${loaded} = load ${this.host.llvm(held)}, ptr ${at}`);
        const v = this.host.convert(loaded, held, type);
        return this.placed(v, at, held, type);
      }
    }
    // A variable narrowed to several members still holds its whole union.
    const owned = e.kind === "ident" ? this.host.localAt(e) : undefined;
    if (owned !== undefined && this.host.kindOf(type) === "union") {
      const declared = this.host.loc(owned).type;
      if (!this.host.isRef(declared) && this.holdsAll(declared, type)) {
        const v = this.host.value(e, false);
        const slot = this.slot(owned);
        return this.placed(v, slot, declared, type);
      }
    }
    // A `!` on an Option read through a reference, or leaving several members, leaves them where
    // the Option is.
    if (
      e.kind === "nonNull" &&
      e.narrows === undefined &&
      !redundantBang(e) &&
      !this.host.known.has(e.expr)
    ) {
      const option = this.host.valueType(e.expr);
      const given = this.host.typeAt(e.expr)!;
      const through = this.host.isRef(given) && !this.host.isRef(option);
      if (
        through
          ? this.host.tables.typing.lower(this.host.referent(given)) ===
            this.host.tables.typing.lower(option)
          : !this.host.coerced(e.expr) &&
            this.host.lendable(e.expr, true) &&
            this.host.stored(e.expr) === option
      ) {
        const at = through
          ? this.host.evaluate(e.expr)
          : this.host.address(e.expr, true);
        let held = at;
        if (!through) {
          held = this.host.temp();
          this.host.emit(`${held} = load ${this.host.llvm(option)}, ptr ${at}`);
        }
        this.host.known.set(exprKey(e.expr), held);
        const v = this.host.value(e, false);
        this.host.known.delete(e.expr);
        return this.placed(v, at, option, type);
      }
    }
    // A field narrowed to several members is still stored as its whole union.
    if (
      e.kind === "member" &&
      this.host.tree().narrowedFieldOf(e.id) !== undefined &&
      this.host.kindOf(type) === "union" &&
      this.host.lendable(e.object, true)
    ) {
      const within = this.host.stored(e.object);
      const holder = this.host.referent(within);
      const kind = this.host.kindOf(this.host.tables.typing.unfold(holder));
      const stored = this.host.stored(e);
      if (
        (kind === "object" || kind === "class") &&
        !this.host.isRef(stored) &&
        this.holdsAll(stored, type)
      ) {
        const at = this.host.address(e, true);
        const loaded = this.host.temp();
        this.host.emit(`${loaded} = load ${this.host.llvm(stored)}, ptr ${at}`);
        const v = this.host.convert(loaded, stored, type);
        return this.placed(v, at, stored, type);
      }
    }
    return this.unplaced(e);
  }

  // A subject kept for as long as names may point into it, and dropped with the scope it is tested
  // in: in the buffer the frame owns at `field` where a branch pauses, or else in a slot.
  private keptSubject(
    this: Mut<this>,
    e: Ref<Expr>,
    field: usize | undefined,
    holding?: Holding,
  ): Subject {
    const type = this.host.valueType(e);
    const v = this.transfers().owned(e);
    if (holding !== undefined) this.holdTemporaries(holding);
    let at: string;
    if (field !== undefined) {
      const held = this.host.tables.typing.arrayType(type);
      this.transfers().own(`%match${field}`, held);
      at = this.keptCopy(`%match${field}`, type, 0, 1);
    } else {
      at = this.host.alloca(this.host.llvm(type));
      this.transfers().own(at, type);
    }
    this.host.emit(`store ${this.host.llvm(type)} ${v}, ptr ${at}`);
    this.transfers().settle();
    return { v, at, whole: undefined };
  }

  // Before a match whose arms pause evaluates its subject, or an `await` its future, kept in the
  // frame field `kept`: marks where the block keeping its temporaries would be made, and has the
  // scope drop it after that field.
  private startHolding(this: Mut<this>, kept: usize): Holding | undefined {
    const frame = this.host.tables.typing.rec(this.host.resuming!.type).frame;
    const field: Ref<Field> = frame[kept - 1]!;
    if (field.name !== HELD_TEMPORARIES) return undefined;
    const slot = `%match${kept - 1}`;
    this.transfers().own(slot, field.type);
    this.host.body.push("  ;");
    return {
      field: kept - 1,
      slot,
      at: this.host.body.length - 1,
      allocas: this.host.allocas.length,
      pending: this.host.pending.length,
    };
  }

  // Moves the temporaries a subject or a future was made from into a block its frame keeps, since a
  // pause leaves the stack behind. The stack slots they were made with move there too: a temporary
  // or the subject may point at one.
  private holdTemporaries(this: Mut<this>, from: Holding | undefined): void {
    if (from === undefined) {
      this.transfers().settle();
      return;
    }
    const made = this.host.pending
      .splice(from.pending as i64)
      .filter((p) => this.host.needsDrop(p.type));
    if (made.length === 0) return;
    let slots: string[] = [];
    for (const p of made) {
      const type = this.host.llvm(p.type);
      // An unwind may have given it a slot that stays on the stack.
      const slot = p.home === true ? p.slot! : this.host.alloca(type);
      if (p.home !== true) this.host.emit(`store ${type} ${p.v}, ptr ${slot}`);
      slots.push(slot);
    }
    const block = this.host.temp();
    let stays = new Set<string>();
    for (const scope of this.host.scopes)
      for (const h of scope.held) stays.add(h.slot);
    let fields = ["i64", "ptr"];
    let places = new Map<string, usize>();
    let moved: string[] = [];
    let left: string[] = [];
    for (const line of this.host.allocas.splice(from.allocas as i64)) {
      const slot = STACK_SLOT.exec(line);
      const zeroed = ZEROED_SLOT.exec(line);
      if (slot !== null && !stays.has(slot[1]!)) {
        places.set(slot[1]!, fields.length);
        fields.push(slot[2]!);
      } else if (zeroed !== null && places.has(zeroed[1]!)) moved.push(line);
      else left.push(line);
    }
    for (const line of left) this.host.allocas.push(line);
    const whole = `{ ${fields.join(", ")} }`;
    let lines = [
      `  ${block} = call ptr @fsh_rt_alloc(i64 ${this.host.sizeOf(whole)})`,
      `  store { i64, ptr } { i64 1, ptr null }, ptr ${block}`,
      `  store ptr ${block}, ptr ${from.slot}`,
    ];
    for (const [slot, i] of places)
      lines.push(
        `  ${slot} = getelementptr ${whole}, ptr ${block}, i32 0, i32 ${i}`,
      );
    this.host.body[from.at] = [...lines, ...moved].join("\n");
    const parts = made.map((p, i) => ({
      type: p.type,
      at: places.get(slots[i as usize]!)!,
    }));
    this.host.relocateHeld(from.field, whole, parts);
    const described = parts
      .map((p) => `${p.at} ${this.host.tables.typing.described(p.type)}`)
      .join(", ");
    const owner = `${whole} ${parts.map((p) => `${p.at} ${this.host.tables.typing.keyId(p.type)}`).join(", ")}`;
    const known = this.host.glueByShape.get(`held ${owner}`);
    const name =
      known ?? `@fsh.held.${this.host.stableId("held", described, owner)}`;
    if (known === undefined) {
      this.host.glueByShape.set(`held ${owner}`, name);
      const dropping = `@fsh.held.${this.host.stableId("held", `parts ${described}`, `parts ${owner}`)}`;
      this.dynamic().thunk(dropping, "void", (cg) => {
        for (const { type, at } of parts) {
          const slot = cg.temp();
          cg.emit(`${slot} = getelementptr ${whole}, ptr %p, i32 0, i32 ${at}`);
          cg.pending.push({ v: slot, type, slot, home: true });
        }
        new Transfers(cg).settle(0);
        cg.emit("ret void");
      });
      // The runtime frees the block after this, which a disposer that panics never comes back to.
      this.dynamic().thunk(name, "void", (cg) => {
        new Transfers(cg).unwinding(
          `call void ${dropping}(ptr %p)`,
          undefined,
          (pad: Mut<H>) => pad.emit("call void @fsh_rt_free(ptr %p)"),
        );
        cg.emit("ret void");
      });
    }
    const drop = this.host.temp();
    this.host.emit(
      `${drop} = getelementptr { i64, ptr }, ptr ${block}, i32 0, i32 1`,
    );
    this.host.emit(`store ptr ${name}, ptr ${drop}`);
  }

  // A value tested where it has no place of its own.
  private unplaced(this: Mut<this>, e: Ref<Expr>): Subject {
    const type = this.host.valueType(e);
    if (!this.host.known.has(e) && this.host.tables.typing.changesApart(type)) {
      const at = this.host.borrowed(e, type);
      const v = this.host.temp();
      this.host.emit(`${v} = load ${this.host.llvm(type)}, ptr ${at}`);
      return { v, at, whole: undefined };
    }
    return { v: this.host.value(e, false), at: undefined, whole: undefined };
  }

  // `v`, a `type` read from a place at `at` holding a `stored`, with that place when a pattern
  // can find its parts there.
  private placed(
    this: Mut<this>,
    v: string,
    at: string,
    stored: Type,
    type: Type,
  ): Subject {
    if (
      this.host.tables.typing.lower(stored) ===
      this.host.tables.typing.lower(type)
    )
      return { v, at, whole: undefined };
    if (!this.holdsAll(stored, type))
      return { v, at: undefined, whole: undefined };
    return this.host.kindOf(type) === "union"
      ? { v, at, whole: stored }
      : {
          v,
          at: this.host.narrowedPlace(at, stored, type),
          whole: undefined,
        };
  }

  private holdsAll(this: Mut<this>, whole: Type, read: Type): boolean {
    return holdsAll(this.host.tables.typing, whole, read);
  }

  // `if (x matches P) A else B` with names in P: the place is tested where it lives, and the
  // names point into it while A runs, as a match arm's do. A part of a value made for the test,
  // which the first statement of A would drop, is kept until either branch ends.
  ifMatches(this: Mut<this>, s: Ref<Extract<Stmt, { kind: "if" }>>): void {
    const e: Ref<Expr> = s.cond;
    if (e.kind !== "matchesPattern") return;
    const kept =
      this.host.resuming !== undefined
        ? this.host.cur().frame!.matches.get(e)
        : undefined;
    const keeps =
      kept !== undefined ||
      (loopOwns(this.host.tables, this.host.current, e.expr) &&
        this.host.places().given(e.expr) === undefined);
    this.host.scopes.push({ transient: true, held: [] });
    const {
      v: subject,
      at,
      whole,
    } = keeps
      ? this.keptSubject(e.expr, kept)
      : this.subjectRead(
          e.expr,
          bindings(e.pattern).map((b) => b.id),
        );
    const [then, end] = [this.host.label(), this.host.label()];
    const otherwise = s.else !== undefined ? this.host.label() : end;
    this.tested(e.pattern, subject, otherwise);
    this.host.emit(`br label %${then}`);
    this.host.startBlock(then);
    this.host.scopes.push({ transient: true, held: [] });
    this.bindAll(e.pattern, subject, at, false, false, whole);
    this.transfers().scoped(s.then);
    this.transfers().drop(this.host.scopes.length - 1);
    this.host.scopes.pop();
    this.host.emit(`br label %${end}`);
    if (s.else !== undefined) {
      this.host.startBlock(otherwise);
      this.transfers().scoped(s.else);
      this.host.emit(`br label %${end}`);
    }
    this.host.startBlock(end);
    this.transfers().drop(this.host.scopes.length - 1);
    this.host.scopes.pop();
  }

  // A pipe over a value: the value lives in the topic's slot while the right side runs, and is
  // dropped after it unless the right side moved it out.
  lowerPipe(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "pipe" }>>,
    wanted: boolean,
  ): string | undefined {
    const local = this.host.localAt(e)!;
    this.host.scopes.push({ transient: true, held: [] });
    this.reserve(local);
    const slot2 = this.slot(local);
    const part = this.host.loc(local).type;
    this.transfers().own(slot2, part);
    const part2 = this.host.loc(local).type;
    const line = `store ${this.host.llvm(part2)} ${this.transfers().owned(e.value)}, ptr ${this.slot(local)}`;
    this.host.emit(line);
    this.transfers().olderThanScope();
    const mark = this.host.pending.length;
    const type = this.host.typeAt(e);
    let v: string | undefined = undefined;
    if (wanted && type !== undefined)
      v = this.host.needsDrop(type)
        ? this.transfers().owned(e.body)
        : this.host.value(e.body, false);
    else this.host.effect(e.body);
    this.transfers().settle(mark);
    this.transfers().drop(this.host.scopes.length - 1);
    this.host.scopes.pop();
    return v;
  }

  // A `return` in a match arm's block: its value goes where the match keeps what it gives, and
  // control leaves the arm, dropping what the scopes inside it own.
  given(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "return" }>>,
    arm: usize,
  ) {
    const into = this.host.arms.getById(arm);
    if (s.value !== undefined && into !== undefined) {
      const line = `store ${this.host.llvm(into.type)} ${this.host.needsDrop(into.type) ? this.transfers().owned(s.value) : this.host.value(s.value, false)}, ptr ${into.slot}`;
      this.host.emit(line);
    } else if (s.value !== undefined) this.host.effect(s.value);
    this.transfers().settle();
    const target = this.host.exits.getById(arm)!;
    this.futures().jump(target.exit, target.depth);
  }

  // Tests a value against a pattern, going on when it matches and to `no` when it doesn't. A
  // payload is only read once its member's tag is known.
  tested(this: Mut<this>, p: Ref<Pattern>, v: string, no: string): void {
    const info = this.host.tree().patternOf(p.id)!;
    const pass = (cg: Mut<H>, condition: string) => {
      const ok = cg.label();
      cg.emit(`br i1 ${condition}, label %${ok}, label %${no}`);
      cg.startBlock(ok);
    };
    const matched =
      typeof info.type === "string"
        ? undefined
        : this.host.tables.typing.rec(info.type as Exclude<Type, string>);
    const union =
      matched?.kind === "union" ? (info.type as UnionType) : undefined;
    switch (info.kind) {
      case "any":
        return;
      case "literal":
        let chosen = "false";
        if (info.member !== undefined) {
          chosen = new Conversions(this.host).equals(
            v,
            info.type,
            "zeroinitializer",
            info.member,
          );
        } else {
          assert(
            p.kind === "literal",
            "internal error: a literal test without its literal",
          );
          if (p.kind === "literal") {
            const operand = this.host.value(p.value, false);
            chosen = new Conversions(this.host).equals(
              v,
              info.type,
              operand,
              this.host.valueType(p.value),
            );
          }
        }
        pass(this.host, chosen);
        return;
      case "none":
        const absent: Type[] = ["null"];
        const chosen2 =
          union !== undefined
            ? new Conversions(this.host).holds(v, union, absent)
            : "true";
        pass(this.host, chosen2);
        return;
      case "some": {
        const empty = this.host.temp();
        const line = `${empty} = xor i1 ${new Conversions(this.host).holds(v, union!, ["null"])}, true`;
        this.host.emit(line);
        pass(this.host, empty);
        const convert2 = this.host.convert(v, info.type, info.inner);
        this.tested(info.arg, convert2, no);
        return;
      }
      case "variant": {
        if (union !== undefined) {
          const holds2 = new Conversions(this.host).holds(v, union, [
            info.variant,
          ]);
          pass(this.host, holds2);
        }
        const payload =
          union !== undefined
            ? this.host.convert(v, info.type, info.variant)
            : v;
        let iAt: usize = 0;
        for (const arg of info.args) {
          const i = iAt;
          iAt++;
          const field = this.host.temp();
          this.host.emit(
            `${field} = extractvalue ${this.host.llvm(info.variant)} ${payload}, ${this.host.tables.typing.fieldSlot(info.variant, i)}`,
          );
          this.tested(arg, field, no);
        }
        return;
      }
      case "object": {
        // Below a type parameter the shape can be the whole union, which any member of it has.
        if (union !== undefined && !info.shapes.includes(union)) {
          const holds3 = new Conversions(this.host).holds(
            v,
            union,
            info.shapes,
          );
          pass(this.host, holds3);
        }
        const holder = this.shapeOf(info);
        const held =
          union !== undefined ? this.host.convert(v, info.type, holder) : v;
        for (const [key, sub, type] of info.fields) {
          const fieldOf2 = this.fieldOf(held, holder, key, type);
          this.tested(sub, fieldOf2, no);
        }
        return;
      }
      case "range": {
        if (union !== undefined) {
          const member: Type[] = [info.member];
          const holds4 = new Conversions(this.host).holds(v, union, member);
          pass(this.host, holds4);
        }
        const x =
          union !== undefined
            ? this.host.convert(v, info.type, info.member)
            : v;
        let width = "i64";
        let signed = true;
        let point = x;
        if (info.member === "string") {
          // One character: a code point, in as many UTF-16 units as it takes.
          const [units, wide, want, one] = [
            this.host.temp(),
            this.host.temp(),
            this.host.temp(),
            this.host.temp(),
          ];
          point = this.host.temp();
          this.host.emit(
            `${point} = call i64 @fsh_rt_str_code_point_at(ptr ${x}, i64 0)`,
          );
          this.host.emit(`${units} = call i64 @fsh_rt_str_units(ptr ${x})`);
          this.host.emit(`${wide} = icmp sgt i64 ${point}, 65535`);
          this.host.emit(`${want} = select i1 ${wide}, i64 2, i64 1`);
          this.host.emit(`${one} = icmp eq i64 ${units}, ${want}`);
          pass(this.host, one);
        } else {
          width = this.host.llvm(info.member);
          signed = integerInfo(info.member as Integer).signed;
        }
        const [above, below, within] = [
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
        ];
        this.host.emit(
          `${above} = icmp ${signed ? "sge" : "uge"} ${width} ${point}, ${info.low}`,
        );
        this.host.emit(
          `${below} = icmp ${signed ? "sle" : "ule"} ${width} ${point}, ${info.high}`,
        );
        this.host.emit(`${within} = and i1 ${above}, ${below}`);
        pass(this.host, within);
        return;
      }
      case "at":
        this.tested(info.pattern, v, no);
        return;
      case "typed": {
        if (info.inner === info.type) return;
        const holds6 = new Conversions(this.host).holds(v, union!, info.held);
        pass(this.host, holds6);
        return;
      }
      case "template": {
        if (union !== undefined) {
          const strings: Type[] = ["string"];
          const holds5 = new Conversions(this.host).holds(v, union, strings);
          pass(this.host, holds5);
        }
        const text =
          union !== undefined ? this.host.convert(v, info.type, "string") : v;
        this.templateScan(text, info.quasis, no);
        return;
      }
      case "regex":
        this.regexTested(p, v, no);
        return;
      case "array": {
        const [length, data, same] = [
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
        ];
        this.host.emit(`${length} = extractvalue ${ARRAY} ${v}, 1`);
        this.host.emit(`${same} = icmp eq i64 ${length}, ${info.items.length}`);
        pass(this.host, same);
        this.host.emit(`${data} = extractvalue ${ARRAY} ${v}, 0`);
        const halfArray =
          this.host.tables.typing.typedName(this.host.referent(info.type)) ===
          "Float16Array";
        let iAt2: usize = 0;
        for (const item of info.items) {
          const i = iAt2;
          iAt2++;
          const part = this.loadElement(
            data,
            info.element,
            i as usize,
            halfArray,
          ).v;
          this.tested(item, part, no);
        }
        return;
      }
      case "or": {
        const yes = this.host.label();
        let iAt3: usize = 0;
        for (const alt of info.alternatives) {
          const i = iAt3;
          iAt3++;
          const next =
            (i as usize) < info.alternatives.length - 1
              ? this.host.label()
              : no;
          this.tested(alt, v, next);
          this.host.emit(`br label %${yes}`);
          if (next !== no) this.host.startBlock(next);
        }
        this.host.startBlock(yes);
        return;
      }
    }
  }

  // Binds the names a pattern gives, in the arm's scope: a pointer into where the value lives,
  // for a borrowing binding; otherwise the value, moved out of a temporary the match owns, or a
  // copy. A part with no place of its own to point at is pointed at in a copy of its bits.
  // `whole` is what `given` is stored as where that isn't the type matched: one member of it, or a
  // field, is found there, and all of it together is not.
  bindAll(
    this: Mut<this>,
    p: Ref<Pattern>,
    v: string,
    given: string | undefined,
    move: boolean,
    again = false,
    whole: Type | undefined = undefined,
  ): void {
    const info = this.host.tree().patternOf(p.id)!;
    const at =
      whole === undefined ||
      info.kind === "object" ||
      info.kind === "or" ||
      info.kind === "at" ||
      info.kind === "typed" ||
      info.kind === "some"
        ? given
        : undefined;
    if (info.kind === "any" && p.kind === "ident") {
      const local = this.host.resolved(keyAt(p.id, p.start, p.end));
      // A later alternative's name is the first's binding, whose slot is already reserved.
      if (!again) this.reserve(local);
      // A binding borrowing the part points where it lives; one of a part that is itself a
      // reference, like a `Mut` field, holds that reference.
      const part2 = this.host.loc(local).type;
      if (this.host.isRef(part2) && this.host.loc(local).type !== info.type) {
        let pointer = at;
        if (pointer === undefined || pointer === "") {
          const copy =
            this.host.resuming !== undefined
              ? this.host.cur().frame!.copies.get(local)
              : undefined;
          pointer =
            copy !== undefined
              ? this.keptCopy(`%copy${copy}`, info.type)
              : this.host.alloca(this.host.llvm(info.type));
          this.host.emit(
            `store ${this.host.llvm(info.type)} ${v}, ptr ${pointer}`,
          );
        }
        const line = `store ptr ${pointer}, ptr ${this.slot(local)}`;
        this.host.emit(line);
        return;
      }
      const slot2 = this.slot(local);
      const part = this.host.loc(local).type;
      if (!again) this.transfers().own(slot2, part);
      const taken =
        move && at !== undefined && at !== "" && this.host.needsDrop(info.type);
      if (taken)
        this.host.emit(
          `store ${this.host.llvm(info.type)} zeroinitializer, ptr ${at!}`,
        );
      const part3 = this.host.loc(local).type;
      const line2 = `store ${this.host.llvm(part3)} ${taken ? v : this.copied(v, info.type)}, ptr ${this.slot(local)}`;
      this.host.emit(line2);
      return;
    }
    // Which alternative matched is tested again, and its parts bound to the names every
    // alternative shares.
    if (info.kind === "or") {
      if (bindings(p).length === 0) return;
      const done = this.host.label();
      for (let i: usize = 0; i < info.alternatives.length; i++) {
        const alt: Ref<Pattern> = info.alternatives[i]!;
        const last = i + 1 === info.alternatives.length;
        const next = last ? done : this.host.label();
        if (!last) this.tested(alt, v, next);
        this.bindAll(alt, v, at, move, again || i > 0, whole);
        this.host.emit(`br label %${done}`);
        if (!last) this.host.startBlock(next);
      }
      this.host.startBlock(done);
      return;
    }
    if (info.kind === "variant") {
      const inUnion = info.type !== info.variant;
      let boxed: Type | undefined = undefined;
      const unionRec =
        inUnion && !move ? this.host.recOf(info.type) : undefined;
      if (unionRec?.kind === "union") {
        const members = unionRec.members.slice();
        for (const m of members) {
          const r = this.host.recOf(m);
          if (r?.kind === "recursive" && r.of === info.variant) {
            boxed = m;
            break;
          }
        }
      }
      const blockPtr =
        boxed !== undefined
          ? this.host.convert(v, info.type, boxed)
          : undefined;
      const payload =
        blockPtr !== undefined
          ? this.host.loaded(blockPtr, this.host.llvm(info.variant))
          : inUnion
            ? this.host.convert(v, info.type, info.variant)
            : v;
      const payloadAt =
        blockPtr !== undefined
          ? blockPtr
          : at !== undefined && at !== "" && inUnion
            ? this.host.narrowedPlace(at, info.type, info.variant)
            : at;
      let iAt: usize = 0;
      for (const arg of info.args) {
        const i = iAt;
        iAt++;
        const slot = this.host.tables.typing.fieldSlot(info.variant, i);
        const field = this.host.temp();
        this.host.emit(
          `${field} = extractvalue ${this.host.llvm(info.variant)} ${payload}, ${slot}`,
        );
        const chosen =
          payloadAt !== undefined
            ? this.partAt(this.host.llvm(info.variant), payloadAt, slot)
            : undefined;
        this.bindAll(arg, field, chosen, move, again);
      }
      return;
    }
    if (info.kind === "object") {
      // One shape has its fields in place, as several do a field they all store as one type.
      const holder = this.shapeOf(info);
      const union = info.type !== holder;
      const held = union ? this.host.convert(v, info.type, holder) : v;
      const shape = this.host.recOf(holder);
      // A shape in a block of its own has its fields there.
      const block =
        shape?.kind === "recursive" && !move
          ? this.host.recOf(shape.of)
          : undefined;
      // Below a type parameter the shape may be stored as an object or instance with more fields.
      const wider =
        whole !== undefined && hasFields(this.host.tables.typing, whole)
          ? (whole as ObjectType | ClassType)
          : undefined;
      const single =
        wider ??
        (shape?.kind === "object" ||
        (shape?.kind === "class" &&
          (!move || !this.host.tables.typing.disposable(holder)))
          ? (holder as ObjectType | ClassType)
          : (block?.kind === "object" || block?.kind === "class") &&
              shape?.kind === "recursive"
            ? (shape.of as ObjectType | ClassType)
            : undefined);
      const holderAt =
        block !== undefined && single !== undefined
          ? held
          : at !== undefined && at !== "" && single !== undefined
            ? wider !== undefined
              ? at
              : this.host.narrowedPlace(at, whole ?? info.type, holder)
            : undefined;
      for (const [key, sub, type] of info.fields) {
        const lent = this.anyLent(bindings(sub).map((b) => b.id));
        // A field that several shapes store alike lives in whichever the value is.
        const shared =
          shape?.kind === "union" && !move && at !== undefined && at !== ""
            ? sharedPlace(this.host.tables.typing, holder, key)
            : undefined;
        if (shared !== undefined) {
          const read = this.fieldOf(held, holder, key, type, lent);
          const sharedAt = this.sharedAddress(
            at!,
            whole ?? info.type,
            holder,
            key,
          );
          this.bindStored(sub, read, sharedAt, shared, type, false, again);
          continue;
        }
        let fieldAt: string | undefined = undefined;
        if (
          holderAt !== undefined &&
          holderAt !== "" &&
          single !== undefined &&
          this.host.tables.typing.field(single, key) !== undefined
        ) {
          const isCUnion =
            this.host.tables.typing.kindOf(single) === "class" &&
            this.host.tables.typing.rec(single as ClassType).cUnion === true;
          if (isCUnion) {
            fieldAt = holderAt;
          } else {
            fieldAt = this.host.temp();
            this.host.emit(
              `${fieldAt} = getelementptr ${this.host.llvm(single)}, ptr ${holderAt}, i32 0, ${this.host.tables.typing
                .fieldPath(single, key)
                .map((i) => `i32 ${i}`)
                .join(", ")}`,
            );
          }
        }
        const fieldOf2 = this.fieldOf(held, holder, key, type, lent);
        if (fieldAt !== undefined && single !== undefined)
          this.bindStored(
            sub,
            fieldOf2,
            fieldAt,
            this.host.tables.typing.field(single, key)!.type,
            type,
            move,
            again,
          );
        else this.bindAll(sub, fieldOf2, undefined, false, again);
      }
      if (info.rest !== undefined)
        this.bindRest(
          info.rest[0],
          info.rest[1],
          held,
          holder,
          single,
          single !== undefined ? holderAt : undefined,
          move,
          again,
        );
      return;
    }
    if (info.kind === "at") {
      this.bindAll(info.pattern, v, at, move, again, whole);
      this.bindAll(info.target, v, at, move, again, whole);
      return;
    }
    if (info.kind === "typed") {
      if (info.inner === info.type) {
        this.bindAll(info.arg, v, at, move, again, whole);
        return;
      }
      const converted = this.host.convert(v, info.type, info.inner);
      // One member keeps its place as the union's payload; several are moved into a slot of
      // their own, as a multi-member Option's are.
      if (info.held.length === 1) {
        const innerAt =
          at !== undefined && at !== ""
            ? this.host.narrowedPlace(at, whole ?? info.type, info.inner)
            : undefined;
        this.bindAll(
          info.arg,
          converted,
          innerAt,
          move && innerAt !== undefined,
          again,
        );
      } else if (
        move &&
        at !== undefined &&
        at !== "" &&
        this.host.needsDrop(info.inner)
      ) {
        const innerAt = this.host.alloca(this.host.llvm(info.inner));
        this.transfers().own(innerAt, info.inner);
        this.host.emit(
          `store ${this.host.llvm(info.inner)} ${converted}, ptr ${innerAt}`,
        );
        this.transfers().emptyBlocks(at, info.type, info.inner);
        this.host.emit(
          `store ${this.host.llvm(info.type)} zeroinitializer, ptr ${at}`,
        );
        this.bindAll(info.arg, converted, innerAt, true, again);
      } else {
        this.bindAll(info.arg, converted, undefined, false, again);
      }
      return;
    }
    if (info.kind === "template") {
      const text =
        info.type !== "string" ? this.host.convert(v, info.type, "string") : v;
      const bounds = this.templateScan(text, info.quasis, undefined);
      for (let k: usize = 0; k < info.holes.length; k++) {
        const hole: Ref<Pattern> = info.holes[k]!;
        if (hole.kind !== "ident") continue;
        // The text is a string of its own, which the binding takes.
        const [part, slot] = [this.host.temp(), this.host.alloca("ptr")];
        this.host.emit(
          `${part} = call ptr @fsh_rt_str_slice(ptr ${text}, i64 ${bounds[k]![0]}, i64 ${bounds[k]![1]}, i32 1)`,
        );
        this.host.emit(`store ptr ${part}, ptr ${slot}`);
        this.bindAll(hole, part, slot, true, again);
      }
      return;
    }
    if (info.kind === "regex") {
      this.regexBound(p, v, again);
      return;
    }
    if (info.kind === "array") {
      const halfArray =
        this.host.tables.typing.typedName(this.host.referent(info.type)) ===
        "Float16Array";
      const data = this.host.temp();
      this.host.emit(`${data} = extractvalue ${ARRAY} ${v}, 0`);
      let iAt2: usize = 0;
      for (const item of info.items) {
        const i = iAt2;
        iAt2++;
        const { v: element, at: elementAt } = this.loadElement(
          data,
          info.element,
          i as usize,
          halfArray,
        );
        this.bindAll(item, element, elementAt, move, again);
      }
      return;
    }
    if (info.kind === "some") {
      // Only an Option of one member keeps that member in place as its payload; a multi-member
      // Option moved out of an owned subject transfers ownership into an arm-scoped slot.
      const alone =
        this.host.tables.typing.rec(info.type as UnionType).members.length ===
        2;
      const convert2 = this.host.convert(v, info.type, info.inner);
      if (alone) {
        const innerAt =
          at !== undefined && at !== ""
            ? this.host.narrowedPlace(at, whole ?? info.type, info.inner)
            : undefined;
        this.bindAll(
          info.arg,
          convert2,
          innerAt,
          move && innerAt !== undefined,
          again,
        );
      } else if (
        move &&
        at !== undefined &&
        at !== "" &&
        this.host.needsDrop(info.inner)
      ) {
        const innerAt = this.host.alloca(this.host.llvm(info.inner));
        this.transfers().own(innerAt, info.inner);
        this.host.emit(
          `store ${this.host.llvm(info.inner)} ${convert2}, ptr ${innerAt}`,
        );
        this.transfers().emptyBlocks(at, info.type, info.inner);
        this.host.emit(
          `store ${this.host.llvm(info.type)} zeroinitializer, ptr ${at}`,
        );
        this.bindAll(info.arg, convert2, innerAt, true, again);
      } else {
        this.bindAll(info.arg, convert2, undefined, false, again);
      }
    }
  }

  // Binds a pattern to `v`, a `type` read from the place `at`, which below a type parameter may be
  // stored as a type with more in it. A part stored as it is read is found in that place. Any other
  // is copied, or, when it is never copied, taken out of the place, which keeps the rest until the
  // match drops it.
  private bindStored(
    this: Mut<this>,
    p: Ref<Pattern>,
    v: string,
    at: string,
    held: Type,
    type: Type,
    move: boolean,
    again: boolean,
  ): void {
    const stored = this.host.tables.typing.lower(held);
    if (stored === this.host.tables.typing.lower(type)) {
      this.bindAll(p, v, at, move, again);
      return;
    }
    const names = bindings(p);
    if (names.length === 0) return;
    const info = this.host.tree().patternOf(p.id)!;
    let taken = false;
    let borrows = false;
    for (const b of names) {
      const local = this.host.localById(b.id);
      if (local === undefined) continue;
      const bound = this.host.loc(local).type;
      if (this.host.isRef(bound)) borrows = true;
      else if (move && this.host.moveOnly(bound)) taken = true;
    }
    // A match that owns its subject may keep it in a frame that moves, so where none of the
    // subject is taken the names copy what they read.
    if (move && !taken) {
      this.bindAll(p, v, undefined, false, again);
      return;
    }
    if (
      info.kind === "object" &&
      hasFields(this.host.tables.typing, stored) &&
      hasFields(this.host.tables.typing, type) &&
      !(move && this.host.tables.typing.disposable(stored))
    ) {
      this.bindAll(p, v, at, move, again, stored);
      return;
    }
    const sole =
      info.kind === "some" &&
      soleOf(this.host.tables.typing, info.type) !== undefined
        ? soleOf(this.host.tables.typing, stored)
        : undefined;
    if (info.kind === "some" && sole !== undefined) {
      const inner = this.host.convert(v, info.type, info.inner);
      const innerAt =
        this.host.kindOf(stored) === "union"
          ? this.host.narrowedPlace(
              at,
              stored,
              this.host.tables.typing.unfold(sole),
            )
          : this.transfers().blockOf(at, stored);
      this.bindStored(
        info.arg,
        inner,
        innerAt,
        this.host.tables.typing.unfold(sole),
        info.inner,
        move,
        again,
      );
      return;
    }
    if (!taken) {
      const inPlace =
        info.kind === "any" &&
        borrows &&
        startsWith(this.host.tables.typing, stored, type);
      this.bindAll(p, v, inPlace ? at : undefined, false, again);
      return;
    }
    if (this.transfers().givesUp(stored, type))
      this.transfers().emptyPart(at, stored, type);
    else
      this.transfers().refusePart(stored, type, { start: p.start, end: p.end });
    const slot = this.host.alloca(this.host.llvm(type));
    // A name takes all of it; any other pattern may leave some for the slot to drop.
    if (info.kind !== "any") this.transfers().own(slot, type);
    this.host.emit(`store ${this.host.llvm(type)} ${v}, ptr ${slot}`);
    this.bindAll(p, v, slot, true, again);
  }

  // Where a coroutine keeps the copy a binding points at across a pause: a buffer made the first
  // time the name is bound, which the frame owns as the array at `field` and frees with itself.
  // The frame moves with its generator between `next()` calls, and the buffer doesn't. It holds
  // `least` words where that is more than the type takes. A match's own subject is kept the same
  // way, as an array of the one `type`, `length` 1, which drops it too.
  keptBuffer(
    this: Mut<this>,
    field: string,
    type: Type,
    least: usize = 0,
    length?: usize,
  ): {
    at: string;
    allocAt: usize;
    fillAt: usize;
    made: string;
    filled: string;
  } {
    const [had, none, made, filled, at] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    const [make, have] = [this.host.label(), this.host.label()];
    const words = Math.max(
      least,
      Math.max(
        1,
        Math.ceil((byteSize(this.host.tables.typing, type) as f64) / 8),
      ) as usize,
    );
    this.host.emit(`${had} = load ptr, ptr ${field}`);
    this.host.emit(`${none} = icmp eq ptr ${had}, null`);
    this.host.emit(`br i1 ${none}, label %${make}, label %${have}`);
    this.host.startBlock(make);
    this.host.emit(`${made} = call ptr @fsh_rt_alloc(i64 ${words * 8})`);
    const allocAt = this.host.body.length - 1;
    this.host.emit(
      `${filled} = insertvalue ${ARRAY} { ptr null, i64 ${length ?? words}, i64 ${length ?? words} }, ptr ${made}, 0`,
    );
    const fillAt = this.host.body.length - 1;
    this.host.emit(`store ${ARRAY} ${filled}, ptr ${field}`);
    this.host.emit(`br label %${have}`);
    this.host.startBlock(have);
    this.host.emit(`${at} = load ptr, ptr ${field}`);
    return { at, allocAt, fillAt, made, filled };
  }

  keptCopy(
    this: Mut<this>,
    field: string,
    type: Type,
    least: usize = 0,
    length?: usize,
  ): string {
    return this.keptBuffer(field, type, least, length).at;
  }

  // Binds an object pattern's `...rest` to an object of the fields it names. A moving match takes
  // them out of the subject, where `holderAt` is its one shape's place, holding a `stored`,
  // which may have more in it than `holder`; otherwise the object is a copy, which a borrowing
  // binding points at.
  bindRest(
    this: Mut<this>,
    named: Ref<Pattern>,
    restType: Type,
    held: string,
    holder: Type,
    stored: ObjectType | ClassType | undefined,
    holderAt: string | undefined,
    move: boolean,
    again: boolean,
  ): void {
    const shape = this.host.tables.typing.rec(restType as ObjectType);
    const t = this.host.llvm(restType);
    let value = "zeroinitializer";
    const lent = this.anyLent([named.id]);
    for (const f of shape.fields) {
      const part = this.fieldOf(held, holder, f.name, f.type, lent);
      const next = this.host.temp();
      this.host.emit(
        `${next} = insertvalue ${t} ${value}, ${this.host.llvm(f.type)} ${part}, ${this.host.tables.typing.fieldPath(restType as ObjectType, f.name).join(", ")}`,
      );
      value = next;
    }
    // A name that borrows the rest leaves its parts with the subject, which drops them.
    let borrows = false;
    const local = this.host.localById(named.id);
    if (local !== undefined) {
      const bound = this.host.loc(local).type;
      borrows = this.host.isRef(bound);
    }
    if (
      !move ||
      borrows ||
      stored === undefined ||
      holderAt === undefined ||
      holderAt === ""
    ) {
      this.bindAll(named, value, undefined, false, again);
      return;
    }
    for (const f of shape.fields) {
      if (!this.host.needsDrop(f.type)) continue;
      const from = this.host.tables.typing.field(stored, f.name)!.type;
      const isCUnion =
        this.host.tables.typing.kindOf(stored) === "class" &&
        this.host.tables.typing.rec(stored as ClassType).cUnion === true;
      let fieldAt = holderAt;
      if (!isCUnion) {
        fieldAt = this.host.temp();
        this.host.emit(
          `${fieldAt} = getelementptr ${this.host.llvm(stored)}, ptr ${holderAt}, i32 0, ${this.host.tables.typing
            .fieldPath(stored, f.name)
            .map((i) => `i32 ${i}`)
            .join(", ")}`,
        );
      }
      const same =
        this.host.tables.typing.lower(from) ===
        this.host.tables.typing.lower(f.type);
      if (same || this.transfers().givesUp(from, f.type))
        this.transfers().emptyPart(fieldAt, from, f.type);
      else
        this.transfers().refusePart(from, f.type, {
          start: named.start,
          end: named.end,
        });
    }
    const restAt = this.host.alloca(t);
    this.host.emit(`store ${t} ${value}, ptr ${restAt}`);
    this.bindAll(named, value, restAt, true, again);
  }

  // Tests a string, or a union holding one, against a regex pattern, going on when the regex
  // finds a match and to `no` when it doesn't.
  regexTested(this: Mut<this>, p: Ref<Pattern>, v: string, no: string): void {
    const info = this.host.tree().patternOf(p.id)!;
    if (info.kind !== "regex" || p.kind !== "regex") return;
    let text = v;
    if (info.type !== "string") {
      const strings: Type[] = ["string"];
      const held = new Conversions(this.host).holds(
        v,
        info.type as UnionType,
        strings,
      );
      this.branch(held, no);
      text = this.host.convert(v, info.type, "string");
    }
    const slots = this.regexSlots(info.regex);
    const re = this.host.value(p.value, false);
    const found = this.regexFound(re, text, slots);
    this.branch(found, no);
  }

  // Binds a regex pattern's named groups. The regex is run again, its match known, for the
  // groups' starts and ends; each group's text is a string of its own, which the binding takes.
  regexBound(
    this: Mut<this>,
    p: Ref<Pattern>,
    v: string,
    again: boolean,
  ): void {
    const info = this.host.tree().patternOf(p.id)!;
    if (info.kind !== "regex" || p.kind !== "regex") return;
    const text =
      info.type !== "string" ? this.host.convert(v, info.type, "string") : v;
    const slots = this.regexSlots(info.regex);
    const re = this.host.value(p.value, false);
    this.regexFound(re, text, slots);
    const captures = this.host.tables.typing
      .rec(info.regex)
      .captures.map((c) => c.name);
    for (const hole of info.holes) {
      if (hole.kind !== "ident") continue;
      let indexes: usize[] = [];
      for (let k: usize = 0; k < captures.length; k++)
        if (captures[k] === hole.name) indexes.push(k + 1);
      const type = this.host.tree().patternOf(hole.id)!.type;
      const part = this.groupPart(text, slots, indexes, type);
      const slot = this.host.alloca(this.host.llvm(type));
      this.host.emit(`store ${this.host.llvm(type)} ${part}, ptr ${slot}`);
      this.bindAll(hole, part, slot, true, again);
    }
  }

  // Goes on when `condition` holds, and to `no` when it doesn't.
  branch(this: Mut<this>, condition: string, no: string): void {
    const ok = this.host.label();
    this.host.emit(`br i1 ${condition}, label %${ok}, label %${no}`);
    this.host.startBlock(ok);
  }

  // A named group's text from the starts and ends at `slots`: a string, or, where it may take no
  // part, `string | null` from whichever of its `indexes` took part. Mirrors how a match's
  // `groups` is built in `constants.fsh`, which this module can't import without disturbing the
  // order stage 0 checks the back end's modules in.
  groupPart(
    this: Mut<this>,
    text: string,
    slots: string,
    indexes: Ref<usize[]>,
    type: Type,
  ): string {
    const at = (cg: Mut<H>, k: usize) => {
      const [p, v] = [cg.temp(), cg.temp()];
      cg.emit(`${p} = getelementptr i64, ptr ${slots}, i64 ${k}`);
      cg.emit(`${v} = load i64, ptr ${p}`);
      return v;
    };
    const piece = (cg: Mut<H>, i: usize, start: string) => {
      const [end, v] = [at(cg, i * 2 + 1), cg.temp()];
      cg.emit(
        `${v} = call ptr @fsh_rt_str_slice(ptr ${text}, i64 ${start}, i64 ${end}, i32 1)`,
      );
      return v;
    };
    if (type === "string") {
      const first = at(this.host, indexes[0]! * 2);
      return piece(this.host, indexes[0]!, first);
    }
    let result = this.host.convert("zeroinitializer", "null", type);
    for (const i of indexes) {
      const start = at(this.host, i * 2);
      const [took, yes, next, from] = [
        this.host.temp(),
        this.host.label(),
        this.host.label(),
        this.host.block,
      ];
      this.host.emit(`${took} = icmp sge i64 ${start}, 0`);
      this.host.emit(`br i1 ${took}, label %${yes}, label %${next}`);
      this.host.startBlock(yes);
      const taken = piece(this.host, i, start);
      const some = this.host.convert(taken, "string", type);
      const filled = this.host.block;
      this.host.emit(`br label %${next}`);
      this.host.startBlock(next);
      const merged = this.host.temp();
      this.host.emit(
        `${merged} = phi ${this.host.llvm(type)} [ ${result}, %${from} ], [ ${some}, %${filled} ]`,
      );
      result = merged;
    }
    return result;
  }

  // Where the runtime writes each group's start and end when a regex runs.
  regexSlots(this: Mut<this>, regex: RegexType): string {
    return this.host.alloca(
      `[${(this.host.tables.typing.rec(regex).captures.length + 1) * 2} x i64]`,
    );
  }

  // Runs the regex `re` on `text`, writing the groups to `slots`: whether it found a match.
  regexFound(this: Mut<this>, re: string, text: string, slots: string): string {
    const [code, found, yes] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${code} = getelementptr i8, ptr ${re}, i64 24`);
    this.host.emit(
      `${found} = call i32 @fsh_rt_regex_match(ptr ${code}, ptr ${text}, ptr ${slots})`,
    );
    this.host.emit(`${yes} = icmp ne i32 ${found}, 0`);
    return yes;
  }

  // Where each hole of a template pattern starts and ends in `text`, as `templateBounds` finds
  // them; with `no`, each test that fails goes there.
  templateScan(
    this: Mut<this>,
    text: string,
    quasis: Ref<string[]>,
    no: string | undefined,
  ): [string, string][] {
    const check = (cg: Mut<H>, condition: string) => {
      if (no === undefined) return;
      const ok = cg.label();
      cg.emit(`br i1 ${condition}, label %${ok}, label %${no}`);
      cg.startBlock(ok);
    };
    const flag = (cg: Mut<H>, call: string) => {
      const [raw, set] = [cg.temp(), cg.temp()];
      cg.emit(`${raw} = call i32 ${call}`);
      cg.emit(`${set} = icmp ne i32 ${raw}, 0`);
      return set;
    };
    const length = this.host.units(text);
    const first = quasis[0]!;
    if (first !== "") {
      const call = `@fsh_rt_str_starts_with(ptr ${text}, ptr ${this.host.text(first)}, i64 0)`;
      const starts = flag(this.host, call);
      check(this.host, starts);
    }
    const holes = quasis.length - 1;
    let out: [string, string][] = [];
    if (holes === 0) {
      const same = this.host.temp();
      this.host.emit(`${same} = icmp eq i64 ${length}, ${first.length}`);
      check(this.host, same);
      return out;
    }
    let at = `${first.length}`;
    for (let k: usize = 0; k < holes; k++) {
      const next = quasis[k + 1]!;
      if (k + 1 === holes) {
        const [end, after] = [this.host.temp(), this.host.temp()];
        this.host.emit(`${end} = sub i64 ${length}, ${next.length}`);
        this.host.emit(`${after} = icmp sge i64 ${end}, ${at}`);
        check(this.host, after);
        if (next !== "") {
          const call = `@fsh_rt_str_ends_with(ptr ${text}, ptr ${this.host.text(next)}, i64 ${length})`;
          const ends = flag(this.host, call);
          check(this.host, ends);
        }
        out.push([at, end]);
      } else {
        const [found, seen, past] = [
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
        ];
        const piece = this.host.text(next);
        this.host.emit(
          `${found} = call i64 @fsh_rt_str_index_of(ptr ${text}, ptr ${piece}, i64 ${at})`,
        );
        this.host.emit(`${seen} = icmp sge i64 ${found}, 0`);
        check(this.host, seen);
        this.host.emit(`${past} = add i64 ${found}, ${next.length}`);
        out.push([at, found]);
        at = past;
      }
    }
    return out;
  }
  // What an object pattern meets once its member is known: its one shape, or the union of them.
  shapeOf(
    this: Mut<this>,
    info: Ref<Extract<PatternInfo, { kind: "object" }>>,
  ): Type {
    return info.shapes.length === 1
      ? info.shapes[0]!
      : this.host.tables.typing.unionType([...info.shapes]);
  }

  // A field of a value, read as `type`: from an object or instance, or a union's members.
  fieldOf(
    this: Mut<this>,
    v: string,
    holder: Type,
    key: string,
    type: Type,
    lent = false,
  ): string {
    const held = this.host.tables.typing.rec(holder as Exclude<Type, string>);
    if (held.kind === "union")
      return new Conversions(this.host).unionField(
        v,
        holder as Exclude<Type, string> as UnionType,
        key,
        type,
        lent,
      );
    if (held.kind === "recursive") {
      const loaded = this.host.temp();
      this.host.emit(`${loaded} = load ${this.host.llvm(held.of)}, ptr ${v}`);
      return this.fieldOf(loaded, held.of, key, type, lent);
    }
    const shape = holder as ObjectType | ClassType;
    if (this.host.tables.typing.field(shape, key) === undefined)
      return new Conversions(this.host).noField(type);
    const stored = this.host.tables.typing.field(shape, key)!.type;
    const read = this.host.temp();
    if (
      this.host.tables.typing.kindOf(shape) === "class" &&
      this.host.tables.typing.rec(shape as ClassType).cUnion === true
    ) {
      const slot = this.host.allocaOf(shape);
      this.host.emit(`store ${this.host.llvm(shape)} ${v}, ptr ${slot}`);
      this.host.emit(`${read} = load ${this.host.llvm(stored)}, ptr ${slot}`);
    } else {
      this.host.emit(
        `${read} = extractvalue ${this.host.llvm(shape)} ${v}, ${this.host.tables.typing.fieldPath(shape, key).join(", ")}`,
      );
    }
    if (!this.transfers().remakes(stored, type))
      return lent && this.host.tables.typing.makesBlocks(stored, type)
        ? this.host.framedAs(read, stored, type)
        : this.host.convert(read, stored, type);
    return this.ownedCopy(read, stored, type, lent).v;
  }

  // `v`, a `from`, copied into the blocks of another recursive type, for as long as the names bound
  // to it last. `lent` says one of them points into it.
  private ownedCopy(
    this: Mut<this>,
    v: string,
    from: Type,
    to: Type,
    lent: boolean,
  ): Subject {
    const copy = this.transfers().rebuiltAs(v, from, to);
    const llvm = this.host.llvm(to);
    const at = this.host.alloca(llvm);
    this.transfers().own(at, to);
    if (lent && this.host.needsDrop(to)) {
      const scope = this.host.scopes.length - 1;
      const last = this.host.scopes[scope]!.held.length - 1;
      this.host.scopes[scope]!.held[last]!.lent = this.host.siteNow();
    }
    this.host.emit(`store ${llvm} ${copy}, ptr ${at}`);
    return { v: copy, at, whole: undefined };
  }

  // Whether any of a pattern's names, by its node, is bound to a reference.
  private anyLent(this: Mut<this>, names: usize[]): boolean {
    for (const id of names) {
      const local = this.host.localById(id);
      if (local === undefined) continue;
      const bound = this.host.loc(local).type;
      if (this.host.isRef(bound)) return true;
    }
    return false;
  }

  // Where a field every member of `read` holds lives, in a union at `at` holding a `whole` that
  // `read` is some members of: in the member its tag names.
  sharedAddress(
    this: Mut<this>,
    at: string,
    whole: Type,
    read: Type,
    name: string,
  ): string {
    const members = membersOf(this.host.tables.typing, read);
    return this.sharedIn(at, whole, members, name);
  }

  // `sharedAddress` for the members `read`. A member of `whole` that holds itself keeps what it
  // stands for in a block, where some of them, or all, may be.
  private sharedIn(
    this: Mut<this>,
    at: string,
    whole: Type,
    read: Ref<Type[]>,
    name: string,
  ): string {
    const stands = this.host.recOf(whole);
    if (stands?.kind === "recursive") {
      const block = this.transfers().blockOf(at, whole);
      return this.sharedIn(block, stands.of, read, name);
    }
    if (stands?.kind !== "union")
      return this.fieldAt(at, whole as ObjectType | ClassType, name);
    const other = nullPointerMember(this.host.tables.typing, whole);
    if (other !== undefined) return this.sharedIn(at, other, read, name);
    const all = membersOf(this.host.tables.typing, whole);
    const held = all.map((m) => this.host.tables.typing.unboxed(m));
    const tag = this.host.temp();
    this.host.emit(`${tag} = load i32, ptr ${at}`);
    const payload = this.partAt(this.host.llvm(whole), at, 1);
    const rest = read.filter((m) => this.indexIn(held, m) < 0);
    if (rest.length > 0)
      for (let i: usize = 0; i < held.length; i++) {
        const block = this.host.recOf(held[i]!);
        if (block?.kind !== "recursive") continue;
        const inside = membersOf(this.host.tables.typing, block.of).map((m) =>
          this.host.tables.typing.unboxed(m),
        );
        const within = rest.filter((m) => this.indexIn(inside, m) >= 0);
        if (within.length === 0) continue;
        const others = read.filter((m) => !within.includes(m));
        if (others.length === 0)
          return this.sharedIn(payload, held[i]!, within, name);
        // The payload is a pointer only where the tag says so, so only there is it followed.
        const [yes, no, end] = [
          this.host.label(),
          this.host.label(),
          this.host.label(),
        ];
        const is = this.host.temp();
        this.host.emit(`${is} = icmp eq i32 ${tag}, ${i}`);
        this.host.emit(`br i1 ${is}, label %${yes}, label %${no}`);
        this.host.startBlock(yes);
        const one = this.sharedIn(payload, held[i]!, within, name);
        const oneEnd = this.host.block;
        this.host.emit(`br label %${end}`);
        this.host.startBlock(no);
        const other = this.sharedIn(at, whole, others, name);
        const otherEnd = this.host.block;
        this.host.emit(`br label %${end}`);
        this.host.startBlock(end);
        const place = this.host.temp();
        this.host.emit(
          `${place} = phi ptr [ ${one}, %${oneEnd} ], [ ${other}, %${otherEnd} ]`,
        );
        return place;
      }
    let result = "";
    for (const member of read) {
      const index = this.indexIn(held, member);
      assert(
        index >= 0,
        "internal error: a narrowed union's member isn't in the union it was narrowed from",
      );
      const m = held[index as usize]!;
      // A member kept behind a pointer is in the block that points to. It is read whichever member
      // the union holds, as only the address its tag chooses is used.
      const base =
        all[index as usize]! === m
          ? payload
          : this.transfers().blockOf(payload, all[index as usize]!);
      const p = this.fieldAt(base, m as ObjectType | ClassType, name);
      if (result === "") {
        result = p;
        continue;
      }
      const is = this.host.temp();
      this.host.emit(`${is} = icmp eq i32 ${tag}, ${index}`);
      const chosen = this.host.temp();
      this.host.emit(`${chosen} = select i1 ${is}, ptr ${p}, ptr ${result}`);
      result = chosen;
    }
    return result;
  }

  // Where the field `name` of an object or an instance at `at` lives.
  private fieldAt(
    this: Mut<this>,
    at: string,
    holder: ObjectType | ClassType,
    name: string,
  ): string {
    const path = this.host.tables.typing
      .fieldPath(holder, name)
      .map((n) => `i32 ${n}`)
      .join(", ");
    const p = this.host.temp();
    this.host.emit(
      `${p} = getelementptr ${this.host.llvm(holder)}, ptr ${at}, i32 0, ${path}`,
    );
    return p;
  }

  // Which of `held` the member `m`, as a check read it, is kept as, or -1.
  private indexIn(this: Mut<this>, held: Ref<Type[]>, m: Type): i64 {
    const own = this.host.tables.typing.unboxed(m);
    const at = held.indexOf(own);
    return at >= 0
      ? at
      : held.findIndex((h) => new Conversions(this.host).laidAlike(h, own));
  }

  // An array's element `i`, and where it lives.
  loadElement(
    this: Mut<this>,
    data: string,
    element: Type,
    i: usize,
    half = false,
  ): { v: string; at: string } {
    if (half) {
      const [at, h, bits, v] = [
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      this.host.emit(`${at} = getelementptr half, ptr ${data}, i64 ${i}`);
      this.host.emit(`${h} = load half, ptr ${at}`);
      this.host.emit(`${bits} = bitcast half ${h} to i16`);
      this.host.emit(`${v} = call double @fsh_rt_f16_to_f64(i16 ${bits})`);
      return { v, at: "" };
    }
    const [at, v] = [this.host.temp(), this.host.temp()];
    this.host.emit(
      `${at} = getelementptr ${this.host.llvm(element)}, ptr ${data}, i64 ${i}`,
    );
    this.host.emit(`${v} = load ${this.host.llvm(element)}, ptr ${at}`);
    return { v, at };
  }

  // A pointer to part `i` of an aggregate in memory.
  partAt(this: Mut<this>, type: string, at: string, i: usize): string {
    const part = this.host.temp();
    this.host.emit(
      `${part} = getelementptr ${type}, ptr ${at}, i32 0, i32 ${i}`,
    );
    return part;
  }

  // In a resumable body, what the frame keeps for a loop's array, which says whether it is a
  // pointer to its source.
  frameKept(this: Mut<this>, s: Ref<Stmt>): Type | undefined {
    if (this.host.resuming === undefined) return undefined;
    const at = this.host.cur().frame!.loops.get(s)!;
    return this.host.tables.typing.rec(this.host.resuming!.type).frame[at]!
      .type;
  }

  // Whether this function, or the future it makes, gives nothing back.
  givesNothing(this: Mut<this>): boolean {
    return this.futures().gives() === "void";
  }

  // An expression run for its effect, dropping any value it makes.
  effect(this: Mut<this>, e: Ref<Expr>) {
    // Under a wrapper that only hands it on, a match gives nothing either, so an arm that reads a
    // value that is only moved copies none.
    // One a cast checks is made, or the check would never run.
    const bare = this.host.places().handedOver(e);
    if (bare.kind === "match" && !this.transfers().checksAlong(e, bare.id)) {
      this.lowerMatch(bare, false);
      return;
    }
    if (e.kind === "pipe") {
      this.lowerPipe(e, false);
      return;
    }
    if (e.kind === "unary" && e.op === "await") {
      const v = this.awaitFuture(e);
      const gives = this.awaitedGives(this.host.valueType(e.operand));
      if (v !== undefined && this.host.needsDrop(gives)) this.dispose(v, gives);
      return;
    }
    if (e.kind !== "call") {
      this.host.value(e, false);
      return;
    }
    const result = this.transfers().call(e);
    // An assertion of `x is T` narrows what follows, so x is checked to be a T, as a type
    // predicate's answer "true" is.
    if (this.host.tree().predicateOf(e.id) !== undefined)
      this.host.predicateCheck(e, "true");
    // A call whose value goes unused has no type of its own recorded.
    const called = this.host.callOf(e);
    const type =
      this.host.typeAt(e) ??
      (called !== undefined ? this.host.inst(called).returns : undefined);
    if (result !== undefined && type !== undefined) this.dispose(result, type);
  }

  // `await p`: the future moves into its slot in the frame, and is polled there, here and at
  // each later poll of this one until it is done. While it is pending, so is this future. Its
  // value comes out, or its error is raised; either way it is finished, and dropped.
  awaitFuture(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "unary" }>>,
  ): string | undefined {
    const inner = this.host.valueType(e.operand) as
      FutureType | HandleType | DynType;
    const field = this.host.cur().frame!.awaits.get(e)!;
    const at = `%await${field}`;
    const scope = this.host.scopes.length - 1;
    const holding = this.startHolding(field);
    const line = `store ${this.host.llvm(inner)} ${this.transfers().owned(e.operand)}, ptr ${at}`;
    this.host.emit(line);
    if (holding !== undefined) this.holdTemporaries(holding.clone());
    this.transfers().settle();
    this.host.scopes[scope]!.held.push({
      slot: at,
      type: inner,
    });
    const v = this.futures().suspend(inner, at, field, e);
    // `suspend` already zeroed and dropped `at`; remove it so later unwind pads do not re-drop it.
    this.releaseSlot(scope, at);
    if (holding !== undefined) {
      this.dropHeld(holding, v, inner);
      this.releaseSlot(scope, holding.slot);
    }
    return v;
  }

  private releaseSlot(this: Mut<this>, scope: usize, slot: string): void {
    const length = this.host.scopes[scope]!.held.length;
    for (let i: i64 = (length as i64) - 1; i >= 0; i--) {
      if (this.host.scopes[scope]!.held[i as usize]!.slot === slot) {
        this.host.scopes[scope]!.held.splice(i, 1);
        return;
      }
    }
  }

  // Drops the temporaries kept for an awaited call now it is done, with `v`, what it gave, dropped
  // too if a disposer panics.
  private dropHeld(
    this: Mut<this>,
    holding: Ref<Holding>,
    v: string | undefined,
    inner: Type,
  ): void {
    const gives = this.awaitedGives(inner);
    const owned = v !== undefined && this.host.needsDrop(gives);
    if (owned) this.host.pending.push({ v: v!, type: gives });
    const frame = this.host.tables.typing.rec(this.host.resuming!.type).frame;
    const type = frame[holding.field]!.type;
    if (!this.host.cleared(holding.slot, type)) {
      const old = this.host.temp();
      this.host.emit(
        `${old} = load ${this.host.llvm(type)}, ptr ${holding.slot}`,
      );
      this.host.emit(
        `store ${this.host.llvm(type)} zeroinitializer, ptr ${holding.slot}`,
      );
      this.host.dispose(old, type);
    }
    if (owned) this.transfers().unpend(v!, gives);
  }

  // What awaiting a value of `t` gives: a future's value or a task handle's, or what a boxed
  // future's Promise holds.
  awaitedGives(t: Type): Type {
    const r = this.host.tables.typing.rec(
      t as FutureType | HandleType | DynType,
    );
    if (r.kind === "future" || r.kind === "handle") return r.gives;
    if (r.kind === "dyn")
      return this.host.tables.typing.promiseElement(r.of) ?? "void";
    return "void";
  }

  // A copy of a value, holding its own reference to each string in it.
  copied(this: Mut<this>, v: string, type: Type): string {
    const r = this.host.recOf(type);
    if (r?.kind === "interior" && !isLock(r)) return this.copied(v, r.of);
    if (r?.kind === "pattern") return this.copied(v, "string");
    if (r?.kind === "brand") return this.copied(v, r.base);
    if (!this.host.needsDrop(type)) return v;
    if (this.host.moveOnly(type))
      assert(
        false,
        `internal error: a '${this.host.tables.typing.show(type)}' holds a Rust handle or an instance with a disposer, which is moved, never copied`,
      );
    if (type === "string") {
      this.host.emit(`call void @fsh_rt_str_retain(ptr ${v})`);
      return v;
    }
    if (type === "bigint") {
      this.host.emit(`call void @fsh_rt_big_retain(ptr ${v})`);
      return v;
    }
    if (r?.kind === "handle") {
      this.host.emit(`call void @fsh_rt_handle_retain(ptr ${v})`);
      return v;
    }
    if (r?.kind === "regex") {
      this.host.emit(`call void @fsh_rt_regex_retain(ptr ${v})`);
      return v;
    }
    // A copy may panic part way, on a Dyn whose value can't be copied.
    return this.copiedWhole(v, type as Exclude<Type, string>);
  }

  // A copy of `v` made by its type's helper, `cleanup` run too when it panics part way.
  copiedWhole(
    this: Mut<this>,
    v: string,
    type: Exclude<Type, string>,
    cleanup?: (cg: Mut<H>) => void,
  ): string {
    const t = this.host.llvm(type);
    const copy = this.host.helper("copy", type);
    const given = this.glueArgument(type, v);
    const result = this.host.temp();
    if (this.host.byPointerGlue(type)) {
      this.transfers().unwinding(
        `call void ${copy}(${given})`,
        undefined,
        cleanup,
      );
      this.host.emit(`${result} = load ${t}, ${given}`);
    } else
      this.transfers().unwinding(
        `call ${t} ${copy}(${given})`,
        result,
        cleanup,
      );
    return result;
  }

  // Turns the bytes of a value at `at` into a copy of it there. A panic part way leaves nothing there
  // to drop.
  copiedAt(this: Mut<this>, at: string, type: Type): void {
    if (this.host.needsDrop(type) && this.host.byPointerGlue(type)) {
      const copy = this.host.helper("copy", this.glued(type));
      this.transfers().unwinding(`call void ${copy}(ptr ${at})`);
      return;
    }
    const [t, v] = [this.host.llvm(type), this.host.temp()];
    this.host.emit(`${v} = load ${t}, ptr ${at}`);
    const made = this.host.copied(v, type);
    this.host.emit(`store ${t} ${made}, ptr ${at}`);
  }

  // Gives up a value: releases a reference to everything it owns. Outside a landing pad, a
  // disposer or a Rust drop that panics in it unwinds through what is live here.
  dispose(this: Mut<this>, v: string, type: Type): void {
    const r = this.host.recOf(type);
    if (r?.kind === "interior" && !isLock(r)) {
      this.dispose(v, r.of);
      return;
    }
    if (r?.kind === "pattern") {
      this.dispose(v, "string");
      return;
    }
    if (r?.kind === "brand") {
      this.dispose(v, r.base);
      return;
    }
    if (!this.host.needsDrop(type)) return;
    if (type === "string") {
      this.host.emit(`call void @fsh_rt_str_release(ptr ${v})`);
      return;
    }
    if (type === "bigint") {
      this.host.emit(`call void @fsh_rt_big_release(ptr ${v})`);
      return;
    }
    if (r?.kind === "handle") {
      this.host.emit(`call void @fsh_rt_handle_drop(ptr ${v})`);
      return;
    }
    if (r?.kind === "regex") {
      this.host.emit(`call void @fsh_rt_regex_release(ptr ${v})`);
      return;
    }
    const rust = rustClassOf(this.host.tables.typing, type);
    if (rust !== undefined) {
      // Rust's drop runs in the shim, which hands back a panic in it for the runtime to raise.
      const dropped = rust.name;
      const [name, caught] = [
        `@"${dropSymbol(rust)}"`,
        this.host.alloca("ptr"),
      ];
      this.host.rustDrops.add(name);
      this.host.emit(`store ptr null, ptr ${caught}`);
      this.host.emit(`call void ${name}(ptr ${v}, ptr ${caught})`);
      const line = `call void @fsh_rt_rust_dropped(ptr ${caught}, ptr ${this.host.cString(`panicked while dropping a Rust '${dropped}':\n`)})`;
      this.disposing(line, v);
      return;
    }
    const line2 = `call void ${this.host.helper("drop", type as Exclude<Type, string>)}(${this.glueArgument(type, v)})`;
    if (this.host.moveOnly(type)) this.disposing(line2, v);
    else this.host.emit(line2);
  }

  // Empties a large place and drops what it held through a helper made once for the type, giving
  // whether it did. Every way out of a function drops each place it holds, and clang takes a large
  // value read, emptied and dropped apart a scalar at a time: at the 1,600 exits of one async
  // function that was 16 GB and 22 minutes. A place on the stack that isn't so large is left to
  // the optimizer, which finds most of them empty. One whose drop may read the place goes through
  // the helper whatever its size.
  cleared(this: Mut<this>, at: string, type: Type): boolean {
    if (!this.host.needsDrop(type)) return false;
    const size = byteSize(this.host.tables.typing, type);
    if (
      size <= (this.host.framed.has(at) ? BY_POINTER : DROP_BY_POINTER) &&
      !this.host.tables.typing.droppedAtHome(type)
    )
      return false;
    const held = this.glued(type);
    const line = `call void ${this.host.clearer(held)}(ptr ${at})`;
    if (this.host.moveOnly(type)) this.disposing(line, "");
    else this.host.emit(line);
    return true;
  }

  // Drops the part of a value at `at`, read into `v` when its drop takes it as a value.
  droppedAt(this: Mut<this>, at: string, v: string, type: Type): void {
    if (!this.host.needsDrop(type) || !this.host.byPointerGlue(type)) {
      this.host.emit(`${v} = load ${this.host.llvm(type)}, ptr ${at}`);
      this.dispose(v, type);
      return;
    }
    const line = `call void ${this.host.helper("drop", this.glued(type))}(ptr ${at})`;
    if (this.host.moveOnly(type)) this.disposing(line, "");
    else this.host.emit(line);
  }

  // The type whose drop helper drops a large `type`: what a cell holds, for one.
  glued(type: Type): Exclude<Type, string> {
    const r = this.host.recOf(type);
    return r?.kind === "interior" && !isLock(r)
      ? this.glued(r.of)
      : (type as Exclude<Type, string>);
  }

  // A drop of `v` that may panic: outside a pad it unwinds, and a pad never drops `v` again.
  disposing(this: Mut<this>, line: string, v: string) {
    if (this.host.padding) {
      this.host.emit(line);
      return;
    }
    if (!this.host.pending.some((p) => p.v === v)) {
      this.transfers().unwinding(line);
      return;
    }
    const all = this.host.pending.splice(0);
    this.host.pending = all.filter((p) => p.v !== v);
    this.transfers().unwinding(line);
    this.host.pending = all;
  }

  // In a drop's helper, runs the disposers of the instance `%v`, when `new` finished making it and
  // nothing has disposed it: its class's own, then each base's, each on the part it belongs to.
  // Gives the instance as they left it, whose fields the drop goes on to free. The marker is
  // cleared first, so a disposer that panics isn't run again, and its panic still runs the bases'
  // disposers and frees the fields. One the drop is given by pointer, `indirect`, is left there.
  disposed(this: Mut<this>, type: ClassType, indirect: boolean): string {
    if (this.host.liveAt(type) === undefined) return "%v";
    if (indirect) {
      this.runDisposers(type, "%v.at", undefined);
      return "%v";
    }
    const t = this.host.llvm(type);
    const [slot, left] = [this.host.alloca(t), this.host.temp()];
    this.host.emit(`store ${t} %v, ptr ${slot}`);
    this.runDisposers(type, slot, undefined);
    this.host.emit(`${left} = load ${t}, ptr ${slot}`);
    return left;
  }

  // Runs the disposers of the instance at `slot`: a value its drop took, or with `whole` one where
  // that const holds it. One that may change its own value runs with the const marked as gone, since
  // reading it by name then would lend what is being changed.
  private runDisposers(
    this: Mut<this>,
    type: ClassType,
    slot: string,
    whole: InPlace | undefined,
  ): void {
    const live = this.host.liveAt(type);
    if (live === undefined) return;
    const t = this.host.llvm(type);
    const [marker, set, run, done] = [
      this.host.temp(),
      this.host.temp(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(
      `${marker} = getelementptr ${t}, ptr ${slot}, i32 0, ${live.map((i) => `i32 ${i}`).join(", ")}`,
    );
    this.host.emit(`${set} = load i1, ptr ${marker}`);
    this.host.emit(`br i1 ${set}, label %${run}, label %${done}`);
    this.host.startBlock(run);
    this.host.emit(`store i1 false, ptr ${marker}`);
    // Each disposer with the part it runs on, found before any runs, so a panic's pad can reach them.
    let chain: { own: InstanceId; part: string }[] = [];
    let part = slot;
    let c: ClassType | undefined = type;
    while (c !== undefined) {
      const own = this.host.tables.disposers.get(c);
      if (own !== undefined) chain.push({ own, part });
      const base = this.host.tables.typing.rec(c).base;
      if (base !== undefined) part = this.host.upcast(part, c, base);
      c = base;
    }
    const none: string[] = [];
    let hidden = false;
    for (const d of chain)
      if (whole !== undefined && this.host.bodyAt(d.own).self?.mutable === true)
        hidden = true;
    if (hidden) this.setState(whole!.name, 3);
    for (let i: usize = 0; i < chain.length; i++) {
      const own = chain[i]!.own;
      const part = chain[i]!.part;
      const rest = chain.slice((i + 1) as i64);
      const kept: InPlace | undefined = whole.clone();
      const hooks = new Hooks<H>(undefined, move (cg: Mut<H>) => {
        const nothing: string[] = [];
        for (const r of rest) new Transfers(cg).invoke(r.own, r.part, nothing);
        if (kept !== undefined) {
          new Statements(cg).dropRest(kept);
          return;
        }
        new Statements(cg).dropParts(slot, type);
      });
      this.transfers().invoke(own, part, none, undefined, hooks);
    }
    if (hidden) this.setState(whole!.name, 2);
    this.host.emit(`br label %${done}`);
    this.host.startBlock(done);
  }

  private setState(this: Mut<this>, name: string, state: i64): void {
    this.host.emit(
      `store atomic i32 ${state}, ptr ${lazyState(name)} release, align 4`,
    );
  }

  // Whether a value of the type, short of what a `shared` or an Rc in it holds, has a disposer
  // declared with `this: Mut<this>`.
  private changedByDisposer(this: Mut<this>, type: Type): boolean {
    return this.host.tables.typing.partsOf(type).some((u) => {
      if (this.host.recOf(u)?.kind !== "class") return false;
      const own = this.host.tables.disposers.get(u as ClassType);
      return own !== undefined && this.host.bodyAt(own).self?.mutable === true;
    });
  }

  // Runs the disposers in the part at `at` of a const, `whole`, each on its value where the const
  // holds it, and frees nothing, so the const can still be read by name. Stops before the first it
  // can't reach that way, giving false; one that ran isn't run again by the drop. It is emitted in
  // the const's own drop function, which it leaves early where another handle shares the value.
  // `held` says what holds the part that a disposer could change it through as it runs: "lock" for a
  // Lock or a Cell, the block of a `shared` or an Rc, or "" for nothing. An array, a Map or a union
  // with `null` is emptied first there and what it held dropped, so the disposer finds it whole, and
  // the runtime comes back for what one adds. What else a block holds is marked as it runs, so that
  // reading it stays right and an `update` that could replace what is being read panics.
  // ponytail: one in a Dyn, a Map's key or a type that holds itself isn't reached, nor what a Lock
  // has no empty value for, so reading such a const once its drop has begun panics; walk those here
  // too if that matters.
  disposedInPlace(
    this: Mut<this>,
    type: Type,
    at: string,
    whole: Mut<InPlace>,
    within: Ref<Type[]>,
    held: string,
  ): boolean {
    if (typeof type === "string" || !this.host.dropRuns(type)) return true;
    const r = this.host.tables.typing.rec(type);
    if (r.kind === "interior") {
      let value = at;
      if (isLock(r)) {
        value = this.host.temp();
        this.host.emit(
          `${value} = getelementptr ${this.host.llvm(type)}, ptr ${at}, i32 0, i32 1`,
        );
      }
      return this.disposedInPlace(r.of, value, whole, within, "lock");
    }
    if (held !== "") {
      if (
        r.kind === "array" ||
        r.kind === "map" ||
        (r.kind === "union" && r.members.includes("null"))
      ) {
        this.emptiedInPlace(type, at, whole);
        return true;
      }
      if (
        held === "lock" &&
        (r.kind === "shared" ||
          r.kind === "union" ||
          (r.kind === "class" &&
            this.host.liveAt(type as ClassType) !== undefined))
      )
        return false;
      if (r.kind === "shared" || r.kind === "union") {
        this.mark(whole, held);
        const reached = this.disposedInPlace(type, at, whole, within, "");
        this.unmark(held);
        whole.marked.pop();
        return reached;
      }
    }
    if (r.kind === "union")
      return this.memberInPlace(type as UnionType, at, whole, within);
    if (
      r.kind === "array" ||
      r.kind === "fixed" ||
      (r.kind === "map" && !r.set && !this.host.dropRuns(r.key))
    )
      return this.elementsInPlace(type, at, whole, within, held);
    if (r.kind === "shared") {
      if (r.which === "Weak") return true;
      if (within.includes(type) || this.changedByDisposer(r.of)) return false;
      const [block, count, last, value] = [
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      const [run, kept] = [this.host.label(), this.host.label()];
      this.host.emit(`${block} = load ptr, ptr ${at}`);
      this.host.emit(
        `${count} = load atomic i64, ptr ${block} acquire, align 8`,
      );
      this.host.emit(`${last} = icmp eq i64 ${count}, 1`);
      this.host.emit(`br i1 ${last}, label %${run}, label %${kept}`);
      // Another handle keeps the value, and may let go of it any time after this one has.
      this.host.startBlock(kept);
      this.dropRest(whole);
      this.host.emit("ret void");
      this.host.startBlock(run);
      const shape = new Dynamic(this.host).sharedBlock(type as SharedType);
      this.host.emit(
        `${value} = getelementptr ${shape}, ptr ${block}, i32 0, i32 1, i32 1`,
      );
      const inside = [...within, type];
      return this.disposedInPlace(r.of, value, whole, inside, block);
    }
    if (r.kind !== "class" && r.kind !== "object") return false;
    if (
      r.kind === "class" &&
      this.host.liveAt(type as ClassType) !== undefined
    ) {
      const needsMark =
        held !== "" && this.disposersBorrowThis(type as ClassType);
      if (needsMark) this.mark(whole, held);
      this.runDisposers(type as ClassType, at, whole.clone());
      if (needsMark) {
        this.unmark(held);
        whole.marked.pop();
      }
    }
    const t = this.host.llvm(type);
    for (const [part, i] of this.host.parts(type)) {
      if (!this.host.dropRuns(part)) continue;
      const v = this.host.temp();
      this.host.emit(`${v} = getelementptr ${t}, ptr ${at}, i32 0, i32 ${i}`);
      if (!this.disposedInPlace(part, v, whole, within, held)) return false;
    }
    return true;
  }

  // Whether any disposer in `type`'s chain borrows `this` or a non-plain field of `this`,
  // which could be freed if a `shared.update` ran while the disposer was active.
  private disposersBorrowThis(this: Mut<this>, type: ClassType): boolean {
    let c: ClassType | undefined = type;
    while (c !== undefined) {
      const own = this.host.tables.disposers.get(c);
      if (own !== undefined && this.disposerBorrowsThis(own)) return true;
      c = this.host.tables.typing.rec(c).base;
    }
    return false;
  }

  private disposerBorrowsThis(this: Mut<this>, target: InstanceId): boolean {
    const hir = this.host.hirFor(target);
    if (hir.hasSetters) return true;
    let others = 0;
    const body = this.host.statementsAt(target).slice();
    walk({ of: "stmts", node: body }, (n) => {
      if (n.of !== "expr") return;
      const x: Ref<Expr> = n.node;
      if (x.kind === "this") others++;
      if (this.plainThisField(hir, x)) others--;
      if (x.kind === "call" && this.plainThisField(hir, x.callee)) others++;
    });
    return others !== 0;
  }

  private plainThisField(
    this: Mut<this>,
    hir: Ref<Hir>,
    x: Ref<Expr>,
  ): boolean {
    if (x.kind !== "member" || !this.fieldOfThis(hir, x)) return false;
    const plain = (e: Ref<Expr>): boolean => {
      const t = hir.typeOf(e.id);
      return (
        t === "string" ||
        t === "bigint" ||
        (t !== undefined && !this.host.needsDrop(t))
      );
    };
    return plain(x) && (x.object.kind === "this" || !plain(x.object));
  }

  private fieldOfThis(
    this: Mut<this>,
    hir: Ref<Hir>,
    x: Ref<Expr>,
  ): boolean {
    if (x.kind === "this") return true;
    if (x.kind !== "member") return false;
    if (hir.callOf(x.id) !== undefined) return false;
    return this.fieldOfThis(hir, x.object);
  }

  // Marks a `shared`'s or an Rc's block, in its count of handles, as holding what is being disposed
  // where it is, until `unmark`.
  private mark(this: Mut<this>, whole: Mut<InPlace>, block: string): void {
    const was = this.host.temp();
    this.host.emit(
      `${was} = atomicrmw add ptr ${block}, i64 ${DISPOSING} acq_rel, align 8`,
    );
    whole.marked.push(block.clone());
  }

  private unmark(this: Mut<this>, block: string): void {
    const was = this.host.temp();
    this.host.emit(
      `${was} = atomicrmw sub ptr ${block}, i64 ${DISPOSING} acq_rel, align 8`,
    );
  }

  // `disposedInPlace` for the member the union at `at` holds.
  private memberInPlace(
    this: Mut<this>,
    type: UnionType,
    at: string,
    whole: Mut<InPlace>,
    within: Ref<Type[]>,
  ): boolean {
    const other = nullPointerMember(this.host.tables.typing, type);
    if (other !== undefined) {
      if (!this.host.dropRuns(other)) return true;
      const [p, some] = [this.host.temp(), this.host.temp()];
      const [nonNull, done] = [this.host.label(), this.host.label()];
      this.host.emit(`${p} = load ptr, ptr ${at}`);
      this.host.emit(`${some} = icmp ne ptr ${p}, null`);
      this.host.emit(`br i1 ${some}, label %${nonNull}, label %${done}`);
      this.host.startBlock(nonNull);
      const reached = this.disposedInPlace(other, at, whole, within, "");
      this.host.emit(`br label %${done}`);
      this.host.startBlock(done);
      return reached;
    }
    const t = this.host.llvm(type);
    const [tagAt, tag, value] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    const done = this.host.label();
    this.host.emit(`${tagAt} = getelementptr ${t}, ptr ${at}, i32 0, i32 0`);
    this.host.emit(`${tag} = load i32, ptr ${tagAt}`);
    this.host.emit(`${value} = getelementptr ${t}, ptr ${at}, i32 0, i32 1`);
    let owners: { member: Type; from: string }[] = [];
    let cases = "";
    const members = this.host.tables.typing.rec(type).members.slice();
    for (let i: usize = 0; i < members.length; i++) {
      const member = members[i]!;
      if (!this.host.dropRuns(member)) continue;
      const from = this.host.label();
      cases += ` i32 ${i}, label %${from}`;
      owners.push({ member, from });
    }
    this.host.emit(`switch i32 ${tag}, label %${done} [${cases} ]`);
    let reached = true;
    for (const { member, from } of owners) {
      this.host.startBlock(from);
      if (!this.disposedInPlace(member, value, whole, within, ""))
        reached = false;
      this.host.emit(`br label %${done}`);
    }
    this.host.startBlock(done);
    return reached;
  }

  private exprGivesRef(this: Mut<this>, e: Ref<Expr>): boolean {
    const t = this.host.typeAt(e);
    return t !== undefined && this.host.isRef(t);
  }

  private loopRoot<A extends Lifetime>(
    this: Mut<this>,
    e: Ref<Expr, A>,
  ): Ref<Expr, A> {
    const b = bare(e);
    if (this.exprGivesRef(b)) return b;
    if (b.kind === "member" && !this.host.called(b))
      return this.loopRoot(b.object);
    if (b.kind === "index") return this.loopRoot(b.object);
    if (b.kind === "nonNull") return this.loopRoot(b.expr);
    return b;
  }

  // Whether the body of `for...of m.keys()/values()/entries()` cannot mutate `target`, so a lazy
  // cursor over `target` has the same semantics as `listed()` without copying the whole Map.
  private mapViewUnchanged(
    this: Mut<this>,
    body: Ref<Stmt[]>,
    target: Ref<Expr>,
    targetType: Type,
  ): boolean {
    const targetBare = bare(target);
    const cur = this.loopRoot(targetBare);
    const curGivesRef = this.exprGivesRef(cur);
    if (
      cur.id !== targetBare.id &&
      !curGivesRef &&
      cur.kind !== "ident" &&
      cur.kind !== "this"
    )
      return false;
    if (loopOwns(this.host.tables, this.host.current, target)) return true;
    const tr = this.host.recOf(targetType);
    if (tr?.kind === "ref" && !tr.mutable) return true;
    let rootLocal: LocalId | undefined = undefined;
    let rootThis = false;
    if (cur.kind === "ident") {
      rootLocal = this.host.localAt(cur);
      if (
        cur.id === targetBare.id &&
        rootLocal !== undefined &&
        !this.host.loc(rootLocal).mutable
      ) {
        const localType = this.host.loc(rootLocal).type;
        const lt = this.host.recOf(localType);
        if (lt?.kind !== "ref" || !lt.mutable) return true;
      }
    } else if (cur.kind === "this") {
      rootThis = true;
    }
    let unsteady = false;
    if (rootLocal !== undefined) {
      const rootName = this.host.loc(rootLocal).name;
      unsteady =
        this.host.unsteady.has(rootName) || this.host.captured.has(rootLocal);
    } else if (rootThis) {
      const inners = this.host.cur().inner?.slice() ?? [];
      for (const c of inners) {
        const inner = this.host.inst(c);
        if (inner.retired === true) continue;
        if (inner.captures === undefined || inner.changed === undefined)
          continue;
        for (const [alias, from] of inner.captures)
          if (from === "this" && inner.changed.has(alias)) unsteady = true;
      }
    }
    let mutates = false;
    walk({ of: "stmts", node: body }, (n) => {
      if (mutates || n.of !== "expr") return;
      const x: Ref<Expr> = n.node;
      if (rootThis && x.kind === "this") {
        mutates = true;
        return;
      }
      if (
        rootLocal !== undefined &&
        x.kind === "ident" &&
        this.host.localAt(x) === rootLocal
      ) {
        mutates = true;
        return;
      }
      if (unsteady || (!rootThis && rootLocal === undefined)) {
        if (
          x.kind === "call" ||
          x.kind === "new" ||
          x.kind === "assign" ||
          x.kind === "update" ||
          (x.kind === "member" && this.host.called(x))
        )
          mutates = true;
      }
    });
    return !mutates;
  }

  // `disposedInPlace` for each element of the array, or value of the Map, at `at`.
  private elementsInPlace(
    this: Mut<this>,
    type: Exclude<Type, string>,
    at: string,
    whole: Mut<InPlace>,
    within: Ref<Type[]>,
    held: string,
  ): boolean {
    const t = this.host.llvm(type);
    const r = this.host.tables.typing.rec(type);
    let element: Type = "never";
    let data = at;
    let count: string;
    if (r.kind === "fixed") {
      element = r.element;
      count = String(r.size);
    } else {
      const found = this.host.temp();
      count = this.host.temp();
      this.host.emit(`${found} = load ${t}, ptr ${at}`);
      if (r.kind === "map") {
        element = r.value;
        data = found;
        this.host.emit(`${count} = call i64 @fsh_rt_map_used(ptr ${found})`);
      } else if (r.kind === "array") {
        element = r.element;
        data = this.host.temp();
        this.host.emit(`${data} = extractvalue ${t} ${found}, 0`);
        this.host.emit(`${count} = extractvalue ${t} ${found}, 1`);
      }
    }
    const counter = this.host.alloca("i64");
    const [test, loop, next, done] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    const [i, more, after] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    if (r.kind === "map") {
      const first = this.host.temp();
      this.host.emit(`${first} = call i64 @fsh_rt_map_first(ptr ${data})`);
      this.host.emit(`store i64 ${first}, ptr ${counter}`);
    } else this.host.emit(`store i64 0, ptr ${counter}`);
    this.host.emit(`br label %${test}`);
    this.host.startBlock(test);
    this.host.emit(`${i} = load i64, ptr ${counter}`);
    this.host.emit(`${more} = icmp ult i64 ${i}, ${count}`);
    this.host.emit(`br i1 ${more}, label %${loop}, label %${done}`);
    this.host.startBlock(loop);
    const spot = this.host.temp();
    if (r.kind === "map") {
      const [entry, state, live] = [
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      const full = this.host.label();
      this.host.emit(
        `${entry} = call ptr @fsh_rt_map_at(ptr ${data}, i64 ${i})`,
      );
      this.host.emit(`${state} = load i64, ptr ${entry}`);
      this.host.emit(`${live} = icmp eq i64 ${state}, 1`);
      this.host.emit(`br i1 ${live}, label %${full}, label %${next}`);
      this.host.startBlock(full);
      this.host.emit(
        `${spot} = getelementptr ${this.host.entryType(type as MapType)}, ptr ${entry}, i64 0, i32 4`,
      );
    } else
      this.host.emit(
        `${spot} = getelementptr ${this.host.llvm(element)}, ptr ${data}, i64 ${i}`,
      );
    // Stopping at the first element not reached whole keeps the order for the drop of the rest.
    const reached = this.disposedInPlace(element, spot, whole, within, held);
    this.host.emit(`br label %${reached ? next : done}`);
    this.host.startBlock(next);
    this.host.emit(`${after} = add i64 ${i}, 1`);
    this.host.emit(`store i64 ${after}, ptr ${counter}`);
    this.host.emit(`br label %${test}`);
    this.host.startBlock(done);
    return reached;
  }

  // Leaves the array, Map or union with `null` at `at` in a const empty, and drops what it held.
  private emptiedInPlace(
    this: Mut<this>,
    type: Exclude<Type, string>,
    at: string,
    whole: Mut<InPlace>,
  ): void {
    const t = this.host.llvm(type);
    const r = this.host.tables.typing.rec(type);
    const [found, size, holds, asked, may] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    const [ask, take, left, done] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`${found} = load ${t}, ptr ${at}`);
    if (r.kind === "union") {
      const other = nullPointerMember(this.host.tables.typing, type);
      if (other !== undefined) {
        if (this.host.dropRuns(other)) {
          this.host.emit(`${holds} = icmp ne ptr ${found}, null`);
          this.host.emit(`br i1 ${holds}, label %${ask}, label %${done}`);
        } else {
          this.host.emit(`br label %${done}`);
        }
      } else {
        let owners = "";
        for (let i: usize = 0; i < r.members.length; i++)
          if (this.host.dropRuns(r.members[i]!))
            owners += ` i32 ${i}, label %${ask}`;
        this.host.emit(`${size} = extractvalue ${t} ${found}, 0`);
        this.host.emit(`switch i32 ${size}, label %${done} [${owners} ]`);
      }
    } else {
      this.host.emit(
        r.kind === "map"
          ? `${size} = call i64 @fsh_rt_map_size(ptr ${found})`
          : `${size} = extractvalue ${t} ${found}, 1`,
      );
      this.host.emit(`${holds} = icmp ne i64 ${size}, 0`);
      this.host.emit(`br i1 ${holds}, label %${ask}, label %${done}`);
    }
    this.host.startBlock(ask);
    this.host.emit(`${asked} = call i32 @fsh_rt_emptied()`);
    this.host.emit(`${may} = icmp ne i32 ${asked}, 0`);
    this.host.emit(`br i1 ${may}, label %${take}, label %${left}`);
    this.host.startBlock(left);
    this.host.emit("ret void");
    this.host.startBlock(take);
    let v = found;
    if (r.kind === "map") {
      v = this.host.temp();
      this.host.emit(`${v} = call ptr @fsh_rt_map_take(ptr ${found})`);
    } else {
      const empty =
        r.kind === "union"
          ? this.host.convert("zeroinitializer", "null", type)
          : "zeroinitializer";
      this.host.emit(`store ${t} ${empty}, ptr ${at}`);
    }
    const line = `call void ${this.host.helper("drop", type)}(${this.glueArgument(type, v)})`;
    const kept: InPlace = whole.clone();
    this.transfers().unwinding(line, undefined, move (cg: Mut<H>) => {
      new Statements(cg).dropRest(kept);
    });
    this.host.emit(`br label %${done}`);
    this.host.startBlock(done);
  }

  // Drops what is left of a const, gone from here on.
  dropRest(this: Mut<this>, whole: Ref<InPlace>): void {
    const v = this.host.temp();
    this.setState(whole.name, 3);
    for (const block of whole.marked) this.unmark(block);
    this.host.emit(
      `${v} = load ${this.host.llvm(whole.type)}, ptr ${whole.name}`,
    );
    this.dispose(v, whole.type);
  }

  // Drops each part that owns something of the aggregate at an address, where it is.
  dropParts(this: Mut<this>, at: string, type: Exclude<Type, string>): void {
    const t = this.host.llvm(type);
    for (const [part, i] of this.host.parts(type)) {
      if (!this.host.needsDrop(part)) continue;
      const [slot, v] = [this.host.temp(), this.host.temp()];
      this.host.emit(
        `${slot} = getelementptr ${t}, ptr ${at}, i32 0, i32 ${i}`,
      );
      this.droppedAt(slot, v, part);
    }
  }

  // The argument a drop or copy helper takes `v` of `type` as.
  glueArgument(this: Mut<this>, type: Type, v: string): string {
    const t = this.host.llvm(type);
    if (!this.host.byPointerGlue(type)) return `${t} ${v}`;
    const slot = this.host.alloca(t);
    this.host.emit(`store ${t} ${v}, ptr ${slot}`);
    return `ptr ${slot}`;
  }
}
