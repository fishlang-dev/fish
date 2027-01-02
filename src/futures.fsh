import { type InstanceId } from "./arenas.fsh";
import { Lowering } from "./arithmetic.fsh";
import type { Expr, Span, Stmt } from "./parser.fsh";
import { ARRAY, DYN, Conversions, returnOf } from "./layout.fsh";
import { made } from "./match.fsh";
import {
  cEnumMembers,
  SLEEP,
  YIELD_NOW,
  type ArrayType,
  type FutureType,
  type HandleType,
  type GeneratorType,
  type DynType,
  type ClassType,
  type ObjectType,
  type UnionType,
  type Type,
  shortened,
} from "./typing.fsh";
import {
  type CodegenHost,
  AWAITING,
  CLOSING,
  Resume,
  UNWINDS,
  cStructOf,
  crossed,
  crossing,
  enumValue,
  onPath,
  quoted,
  typeOwner,
} from "./emit.fsh";
import { Transfers } from "./transfers.fsh";
import { START_UP } from "./startup.fsh";
import { cloneParam } from "./rebuild.fsh";

// Which way a socket's wait goes, as the runtime's `writing` takes it.
function sending(method: string): string {
  return method === "write" || method === "sendTo" ? "1" : "0";
}

// Async code: polls and suspends, combined and grouped futures, cancellation, and each poll's
// step.
export class Futures<H extends CodegenHost> {
  host: Mut<H>;

  constructor(host: Mut<H>) {
    this.host = host;
  }

  transfers(this: Mut<this>): Transfers<H> {
    return new Transfers(this.host);
  }

  // The future an async function's poll, or an async generator's resume, answers as.
  pollOf(this: Mut<this>, i: InstanceId): FutureType {
    const future = this.host.inst(i).future;
    if (future !== undefined) return future;
    const generator = this.host.inst(i).generator!;
    return this.host.tables.typing.leafFuture("next", generator);
  }

  // What a generator gives back from a `yield` or its end: what `next()` gives, which an async
  // one's resume gives as ready.
  yieldedAs(this: Mut<this>, answer: string): string {
    const part = this.host.cur().generator;
    const g = this.host.recOf(part);
    if (g?.kind === "generator" && g.async === true) {
      const pollOf2 = this.pollOf(this.host.current);
      return this.polled(pollOf2, 1, answer);
    }
    if (g?.kind !== "generator" || g.throws === undefined) return answer;
    const made = this.host.temp();
    const resultType2 = this.resultType(this.host.current);
    const nextResult2 = this.host.tables.typing.nextResult(g.yields, g.returns);
    const line = `${made} = insertvalue ${resultType2} zeroinitializer, ${this.host.llvm(nextResult2)} ${answer}, 1`;
    this.host.emit(line);
    return made;
  }

  // The IR type a function returns: its value, or for a throwing one, whether it failed, then
  // its value (`{}` for none) and its error.
  resultType(this: Mut<this>, i: InstanceId): string {
    const part = this.host.inst(i).generator;
    if (this.host.recOf(part)?.async === true) {
      const pollOf2 = this.pollOf(i);
      return this.host.pollType(pollOf2);
    }
    if (this.host.inst(i).generator !== undefined) {
      const generator = this.host.inst(i).generator!;
      const g = this.host.tables.typing.rec(generator);
      if (g.throws !== undefined) {
        const nextResult2 = this.host.tables.typing.nextResult(
          g.yields,
          g.returns,
        );
        return this.host.throwing(nextResult2, g.throws);
      }
      const nextResult3 = this.host.tables.typing.nextResult(
        g.yields,
        g.returns,
      );
      return this.host.llvm(nextResult3);
    }
    if (this.host.inst(i).future !== undefined) {
      const part2 = this.host.inst(i).future!;
      return this.host.pollType(part2);
    }
    if (this.host.inst(i).throws === undefined) {
      const part3 = this.host.inst(i).returns;
      return returnOf(this.host.tables.typing, part3);
    }
    const part4 = this.host.inst(i).returns;
    const part5 = this.host.inst(i).throws!;
    return this.host.throwing(part4, part5);
  }

  // Opens the region of a `try` with a `finally`, the innermost until its `finally` is emitted. One
  // that pauses before it carries on keeps how it was left in the frame, at `chosen` and `slots`.
  enter(
    this: Mut<this>,
    chosen: string = this.host.alloca("i32"),
    slots: Map<string, { slot: string; type: Type }> = new Map(),
  ): void {
    const label = this.host.label();
    this.host.finallies.push({
      label,
      chosen,
      exits: [],
      start: this.host.labels,
      handlers: this.host.handlers.length,
      depth: this.host.scopes.length,
      floor: this.host.floor,
      slots,
    });
  }

  // Leaves a region the way `key` names, through its `finally`, which then resumes it.
  // The innermost region's way out named `key`, added the first time it is taken.
  exit(this: Mut<this>, key: string, resume: Resume) {
    const at = this.host.finallies.length - 1;
    let i = this.host.finallies[at]!.exits.findIndex((e) => e.key === key);
    if (i < 0) {
      this.host.finallies[at]!.exits.push({ key, resume });
      i = (this.host.finallies[at]!.exits.length - 1) as i64;
    }
    this.host.emit(`store i32 ${i}, ptr ${this.host.finallies[at]!.chosen}`);
    this.host.emit(`br label %${this.host.finallies[at]!.label}`);
  }

  // Carries on the way a region was left, once its `finally` has run.
  resumeExit(this: Mut<this>, r: Ref<Resume>): void {
    if (r.how === "branch") this.host.emit(`br label %${r.to}`);
    else if (r.how === "jump") this.jump(r.to, r.depth);
    else if (r.how === "return" || r.how === "cancel") {
      const kept = r.slot !== "" ? this.unstash(r.slot, r.type) : undefined;
      this.leave(kept, r.how === "cancel");
    } else {
      const error = this.unstash(r.slot, r.type);
      this.route(error, r.type);
    }
  }

  // A slot a region keeps a value in while its `finally` runs.
  stash(this: Mut<this>, key: string, type: Type, v: string): string {
    const at = this.host.finallies.length - 1;
    let slot = this.host.finallies[at]!.slots.get(key)?.slot;
    if (slot === undefined || slot === "") {
      const outer = this.host.leavingNow;
      this.host.leavingNow = true;
      slot = this.host.alloca(this.host.llvm(type));
      this.host.leavingNow = outer;
      this.host.finallies[at]!.slots.set(key, { slot, type });
    }
    this.host.emit(`store ${this.host.llvm(type)} ${v}, ptr ${slot}`);
    return slot;
  }

  // Takes a value back out of a region's slot, leaving it empty.
  unstash(this: Mut<this>, slot: string, type: Type): string {
    const v = this.host.temp();
    this.host.emit(`${v} = load ${this.host.llvm(type)}, ptr ${slot}`);
    this.host.emit(
      `store ${this.host.llvm(type)} zeroinitializer, ptr ${slot}`,
    );
    return v;
  }

  // Jumps to a label outside the scopes from `depth` inward, dropping what they own, through
  // each `finally` whose region it leaves.
  jump(this: Mut<this>, to: string, depth: usize): void {
    const inner = this.host.finallies.length > 0;
    if (
      inner &&
      (parseInt(to.slice(1))! as usize) <
        this.host.finallies[this.host.finallies.length - 1]!.start
    ) {
      this.transfers().drop(
        this.host.finallies[this.host.finallies.length - 1]!.depth,
      );
      this.exit(`jump ${to}`, {
        how: "jump",
        to,
        depth,
        slot: "",
        type: "void",
      });
      return;
    }
    this.transfers().drop(depth);
    this.host.emit(`br label %${to}`);
  }

  // What the function being emitted gives its `return`s: a future's result once awaited, what a
  // generator returns, or its own result.
  gives(this: Mut<this>): Type {
    const future = this.host.cur().future;
    const generator = this.host.cur().generator;
    if (future !== undefined) return this.host.tables.typing.rec(future).gives;
    if (generator !== undefined)
      return this.host.tables.typing.rec(generator).returns ?? "void";
    return this.host.cur().returns;
  }

  // An `asserts c` function returns only when c is true, which the narrowing after each of its
  // calls trusts, so every return checks the value c was given, as a type predicate's answer is.
  private assertionHeld(this: Mut<this>, name: string): void {
    const body = this.host.bodyAt(this.host.current);
    const whole = { start: body.start, end: body.end };
    const called = shortened(body.name);
    const param = cloneParam(
      body.params.find(
        (p) => p.pattern.kind === "ident" && p.pattern.name === name,
      )!,
    );
    const local = this.host.resolved(param);
    const holds = `%"${this.host.loc(local).name}.arg"`;
    const [fail, ok] = [this.host.label(), this.host.label()];
    this.host.emit(`br i1 ${holds}, label %${ok}, label %${fail}`);
    this.host.startBlock(fail);
    const site = this.host.siteNow();
    const at = site !== undefined ? site : whole;
    const said = `panicked at ${this.host.where(at)}:\nthe assertion function '${called}' returned, but '${name}' is false\n`;
    const line = `call void @fsh_rt_panic(ptr ${this.host.cString(said)})`;
    this.transfers().unwinding(line);
    this.host.emit("unreachable");
    this.host.startBlock(ok);
  }

  // Leaves the function being emitted with a value, or with none, through any `finally`; or when
  // `cancelled`, as its cancel does, which drops the generator of each loop it leaves.
  leave(
    this: Mut<this>,
    v: string | undefined,
    cancelled: boolean = false,
  ): void {
    const asserted = this.host.bodyAt(this.host.current).returnType === undefined ? undefined : this.host.bodyAt(this.host.current).returnType.clone();
    if (
      asserted?.kind === "predicate" &&
      asserted.asserts &&
      asserted.type === undefined
    )
      this.assertionHeld(asserted.name);
    const inner = this.host.finallies.length > 0;
    const gives = this.gives();
    // The value returned waits as pending, so a disposer panicking on the way out drops it too.
    const held = v !== undefined && this.host.holding(v, gives);
    this.transfers().drop(
      inner ? this.host.finallies[this.host.finallies.length - 1]!.depth : 0,
    );
    if (v !== undefined) this.host.letGo(v, held);
    if (inner) {
      const kept = v === undefined ? undefined : this.stash("return", gives, v);
      const how: Resume["how"] = cancelled ? "cancel" : "return";
      this.exit(how, {
        how,
        to: "",
        depth: 0,
        slot: kept !== undefined ? kept : "",
        type: gives,
      });
      return;
    }
    // A generator or a future that finishes stays finished; a future gives its value as it does.
    if (this.host.resuming !== undefined) {
      this.releaseCopies();
      this.host.emit("store i32 -1, ptr %state");
      if (this.host.cur().future !== undefined) {
        const resultType2 = this.resultType(this.host.current);
        const part = this.host.cur().future!;
        const line = `ret ${resultType2} ${this.polled(part, 1, v)}`;
        this.host.emit(line);
        return;
      }
      // A generator's returned value goes to the `next()` it finishes in.
      if (v !== undefined) {
        const generator = this.host.cur().generator!;
        const yields = this.host.tables.typing.rec(generator).yields;
        const returns = this.host.tables.typing.rec(generator).returns;
        const answer = this.host.answer(undefined, yields, returns, v);
        const [resultType3, finishing] = [
          this.resultType(this.host.current),
          this.yieldedAs(answer),
        ];
        this.host.emit(`ret ${resultType3} ${finishing}`);
        return;
      }
      this.host.emit(`br label %${this.host.resuming!.done}`);
      return;
    }
    if (this.host.cur().throws === undefined) {
      let chosen2: string;
      if (v === undefined) {
        chosen2 = "ret void";
      } else {
        const part2 = this.host.cur().returns;
        this.returned(this.host.llvm(part2), v);
        return;
      }
      this.host.emit(chosen2);
      return;
    }
    const type = this.resultType(this.host.current);
    let result = this.host.temp();
    this.host.emit(`${result} = insertvalue ${type} undef, i1 false, 0`);
    if (v !== undefined) {
      const next = this.host.temp();
      const part3 = this.host.cur().returns;
      const line2 = `${next} = insertvalue ${type} ${result}, ${this.host.llvm(part3)} ${v}, 1`;
      this.host.emit(line2);
      result = next;
    }
    this.returned(type, result);
  }

  // Returns a value from the function being emitted, or writes it where its caller's pointer says.
  returned(this: Mut<this>, type: string, v: string): void {
    if (this.host.pointers(this.host.current).result === undefined) {
      this.host.emit(`ret ${type} ${v}`);
      return;
    }
    this.host.emit(`store ${type} ${v}, ptr %sret`);
    this.host.emit("ret void");
  }

  // An error raised by a `throw` or a failed call, which goes to the innermost catch, or else
  // leaves the function with it.
  raised(this: Mut<this>, at: Ref<Expr | Stmt>, error: string): void {
    const raise = this.host.tree().raiseOf(at.id);
    if (raise === undefined) {
      this.host.emit("unreachable");
      return;
    }
    const { from, to, wrapper, param, via } = raise;
    const site = { start: at.start, end: at.end };
    if (via === undefined) {
      const kept = this.transfers().resultAs(error, from, to, site);
      this.route(kept, to, site);
      return;
    }
    // Wrapped by the error class's static `from` first.
    const list = [
      `${this.host.llvm(param!)} ${this.transfers().resultAs(error, from, param!, site)}`,
    ];
    const wrapped = this.transfers().invoke(via, undefined, list)!;
    const convert3 = this.host.convert(wrapped, wrapper!, to);
    this.route(convert3, to, site);
  }

  // Sends an error of type `to` to the innermost catch, through any `finally` in between, or
  // else leaves the function with it.
  // What the statement made so far, and what the scopes left own, are dropped on the way; in a
  // match arm's block, so are the values pending in the expressions it leaves. `site` is where it
  // was raised, when that is known.
  route(
    this: Mut<this>,
    error: string,
    to: Type,
    site: Span | undefined = undefined,
  ): void {
    const outer = this.host.leavingNow;
    this.host.leavingNow = true;
    this.leaves(error, to, site);
    this.host.leavingNow = outer;
  }

  private leaves(
    this: Mut<this>,
    error: string,
    to: Type,
    site: Span | undefined,
  ): void {
    // The innermost `finally`, when there is one; with none, `at` is never read.
    const at =
      this.host.finallies.length > 0 ? this.host.finallies.length - 1 : 0;
    const toRegion =
      this.host.finallies.length > 0 &&
      this.host.handlers.length <= this.host.finallies[at]!.handlers;
    const kept = toRegion
      ? this.host.finallies[at]!.floor
      : this.host.handlers.length > 0
        ? this.host.handlers[this.host.handlers.length - 1]!.floor
        : 0;
    const handler = this.host.handlers.at(-1);
    const depth = toRegion
      ? this.host.finallies[at]!.depth
      : (handler?.depth ?? 0);
    // Taken off as each is dropped, so a disposer that panics leaves it be, then put back for the
    // code this way out skips.
    const pending = this.host.pending.map((p) => ({ ...p }));
    this.transfers().unwound(depth, kept, (cg, from, _to) =>
      new Transfers(cg).settle(from),
    );
    this.host.pending = pending;
    if (toRegion) {
      const kept = this.stash("error", to, error);
      this.exit("error", {
        how: "error",
        to: "",
        depth: 0,
        slot: kept,
        type: to,
      });
      return;
    }
    if (handler !== undefined) {
      this.host.emit(
        `store ${this.host.llvm(to)} ${error}, ptr ${handler.slot}`,
      );
      this.host.emit(`br label %${handler.label}`);
      return;
    }
    // Nothing calls the start-up code to take its error, so it panics.
    const body = this.host.bodyAt(this.host.current);
    const starting = body.name === START_UP && body.closure === undefined;
    const place =
      site !== undefined ? site : { start: body.start, end: body.end };
    if (starting) {
      const prefix = this.host.text("uncaught error at start-up: ");
      const shown = this.host.inspect(error, to);
      const said = this.host.concat(prefix, shown);
      this.host.dispose(shown, "string");
      this.host.dispose(error, to);
      const line = `call void @fsh_rt_panic_assert(ptr ${this.host.panicAt(place)}, ptr ${said})`;
      this.transfers().unwinding(line);
      this.host.emit("unreachable");
      return;
    }
    if (this.host.cur().future !== undefined) {
      this.releaseCopies();
      this.host.emit("store i32 -1, ptr %state");
      const resultType3 = this.resultType(this.host.current);
      const part = this.host.cur().future!;
      const line = `ret ${resultType3} ${this.polled(part, 2, undefined, error)}`;
      this.host.emit(line);
      return;
    }
    // A generator that throws is finished, as in JavaScript.
    if (this.host.cur().generator !== undefined) {
      this.releaseCopies();
      this.host.emit("store i32 -1, ptr %state");
    }
    const part2 = this.host.cur().generator;
    if (this.host.recOf(part2)?.async === true) {
      const resultType2 = this.resultType(this.host.current);
      const pollOf2 = this.pollOf(this.host.current);
      const line2 = `ret ${resultType2} ${this.polled(pollOf2, 2, undefined, error)}`;
      this.host.emit(line2);
      return;
    }
    const type = this.resultType(this.host.current);
    const [a, b] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${a} = insertvalue ${type} undef, i1 true, 0`);
    this.host.emit(
      `${b} = insertvalue ${type} ${a}, ${this.host.llvm(to)} ${error}, 2`,
    );
    this.returned(type, b);
  }

  // A poll result with `tag`, and the value or the error it carries.
  polled(
    this: Mut<this>,
    f: FutureType | HandleType,
    tag: u8,
    v?: string,
    error?: string,
  ): string {
    let made = this.host.temp();
    this.host.emit(
      `${made} = insertvalue ${this.host.pollType(f)} zeroinitializer, i8 ${tag}, 0`,
    );
    const parts: (string | undefined)[] = [v, error];
    const ats: usize[] = [1, 2];
    const types: (Type | undefined)[] = [
      this.host.tables.typing.rec(f).gives,
      this.host.tables.typing.rec(f).throws,
    ];
    for (let k: usize = 0; k < parts.length; k++) {
      const part = parts[k];
      const at = ats[k]!;
      const type = types[k];
      if (part === undefined || type === undefined || type === "void") continue;
      const next = this.host.temp();
      this.host.emit(
        `${next} = insertvalue ${this.host.pollType(f)} ${made}, ${this.host.llvm(type)} ${part}, ${at}`,
      );
      made = next;
    }
    return made;
  }

  // Notes a state the function being emitted can be paused in, and so cancelled in: awaiting the
  // future in frame field `field`, or with `void`, stopped at a loop for other tasks to run.
  stoppedAt(this: Mut<this>, state: usize, field: usize, type: Type): void {
    const known = this.host.awaitsOf.get(this.host.current);
    let awaits: { state: usize; field: usize; type: Type }[] =
      known !== undefined ? [...known] : [];
    awaits.push({ state, field, type });
    this.host.awaitsOf.set(this.host.current, awaits);
  }

  // Has the next resume of the async generator with its frame at `frame` end it, as `return()` does.
  closing(this: Mut<this>, frame: string): void {
    const [was, now] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${was} = load i32, ptr ${frame}`);
    this.host.emit(`${now} = or i32 ${was}, ${CLOSING}`);
    this.host.emit(`store i32 ${now}, ptr ${frame}`);
  }

  // Leaves, resumed by its cancel, as a `return` would; else goes on to `go`.
  quitIfClosing(this: Mut<this>, go: string): void {
    const quit = this.host.label();
    this.host.emit(`br i1 %closing, label %${quit}, label %${go}`);
    this.host.startBlock(quit);
    const gives = this.gives();
    this.leave(
      gives === "void" || gives === "never" ? undefined : "zeroinitializer",
      true,
    );
  }

  // Polls the future in frame field `field`, at `at`, until it is done, this future or async
  // generator pending meanwhile; then it is finished and dropped, and gives its value, or its
  // error is raised at `e`, unless the slot `lost.chosen` holds `lost.thrown`: then it is
  // dropped, going on at `lost.go`.
  suspend(
    this: Mut<this>,
    inner: FutureType | HandleType | DynType,
    at: string,
    field: usize,
    e: Ref<Expr>,
    lost?: { chosen: string; thrown: i64; go: string },
  ): string | undefined {
    // A boxed future polls as a future giving and throwing what its Promise does.
    const shape = this.boxedShape(inner);
    const poll = this.host.label();
    this.host.resumeAt(poll);
    const resumed = this.host.resuming!.resumes.length;
    this.stoppedAt(resumed, field, inner);
    this.host.emit(`br label %${poll}`);
    this.host.startBlock(poll);
    // Resumed by its cancel, which has cancelled what it awaits, it leaves from here as a
    // `return` would, through each `finally` around it, dropping what is live. A future giving a
    // value gives an empty one, which its cancel drops with nothing to free.
    if (this.closesAtAwaits()) {
      const go = this.host.label();
      this.quitIfClosing(go);
      this.host.startBlock(go);
    }
    const step = this.pollStep(inner, at, { start: e.start, end: e.end });
    this.host.startBlock(step.waiting);
    // `yieldNow` asks to be polled again at once, behind whatever else is waiting.
    if (inner === YIELD_NOW) this.host.emit("call void @fsh_rt_wake(ptr %cx)");
    this.transfers().dropUnframed();
    const awaiting: usize =
      this.host.cur().generator !== undefined ? AWAITING : 0;
    this.host.emit(`store i32 ${resumed + awaiting}, ptr %state`);
    const resultType2 = this.resultType(this.host.current);
    const pollOf2 = this.pollOf(this.host.current);
    const line = `ret ${resultType2} ${this.polled(pollOf2, 0)}`;
    this.host.emit(line);
    const finish = (cg: Mut<H>) => {
      if (cg.cleared(at, inner)) return;
      const old = cg.temp();
      cg.emit(`${old} = load ${cg.llvm(inner)}, ptr ${at}`);
      cg.emit(`store ${cg.llvm(inner)} zeroinitializer, ptr ${at}`);
      cg.dispose(old, inner);
    };
    if (this.host.tables.typing.rec(shape).throws !== undefined) {
      this.host.startBlock(step.failed);
      const error = step.error(this.host);
      finish(this.host);
      if (lost !== undefined && lost.thrown >= 0) {
        const [by, same] = [this.host.temp(), this.host.temp()];
        const [drop, raise] = [this.host.label(), this.host.label()];
        this.host.emit(`${by} = load i32, ptr ${lost.chosen}`);
        this.host.emit(`${same} = icmp eq i32 ${by}, ${lost.thrown}`);
        this.host.emit(`br i1 ${same}, label %${drop}, label %${raise}`);
        this.host.startBlock(drop);
        const throws = this.host.tables.typing.rec(shape).throws!;
        if (this.host.needsDrop(throws)) this.host.dispose(error, throws);
        this.host.emit(`br label %${lost.go}`);
        this.host.startBlock(raise);
      }
      this.raised(e, error);
    } else if (inner !== YIELD_NOW && inner !== SLEEP) {
      this.host.startBlock(step.failed);
      this.host.emit("unreachable");
    }
    this.host.startBlock(step.ready);
    const v = step.value(this.host);
    finish(this.host);
    return v;
  }

  // A `next()` dropped before it finished, as the loser of a race is, cancels what its generator
  // awaits, and an async function that can stop inside a `try` with a `finally` leaves through it
  // then, finished, as if its drop came next. The generator keeps it, so a later `next()` polls it
  // once more: it panics there, where a function with no `finally` to run goes on.
  resumedClosed(this: Mut<this>, i: InstanceId): void {
    const [start, end] = [this.host.bodyAt(i).start, this.host.bodyAt(i).end];
    const place = this.host.where({ start, end });
    const line = `call void @fsh_rt_panic(ptr ${this.host.cString(`panicked at ${place}:\nasync function resumed after a cancel finished it: a 'next()' dropped before it finished cancels what its async generator awaits, and the generator can't go on from there; let each 'next()' finish before the next is called, or clean up with 'using', which a dropped 'next()' leaves alone\n`)})`;
    this.transfers().unwinding(line);
    this.host.emit("unreachable");
  }

  // A coroutine that finishes frees the buffers its pattern copies, and the copies it lent across
  // a pause, live in and leaves their fields empty: a task that ends is never dropped, and a frame
  // dropped later finds nothing.
  releaseCopies(this: Mut<this>): void {
    const frame = this.host.cur().frame === undefined ? undefined : this.host.cur().frame.clone();
    if (frame === undefined) return;
    const slots = [...frame.copies.values(), ...frame.lent.values()];
    for (const i of slots) {
      const [held, data] = [this.host.temp(), this.host.temp()];
      this.host.emit(`${held} = load ${ARRAY}, ptr %copy${i}`);
      this.host.emit(`${data} = extractvalue ${ARRAY} ${held}, 0`);
      this.host.emit(`call void @fsh_rt_free(ptr ${data})`);
      this.host.emit(`store ${ARRAY} zeroinitializer, ptr %copy${i}`);
    }
  }

  // A combined future's poll: each future not yet done is polled in turn, and one done keeps its
  // value, its outcome for `allSettled`, or its error for `any`. `race` is done with the first to
  // settle, `any` with the first success or the last error, `all` with the last or the first
  // error, `allSettled` with the last; then the ones still waiting are cancelled where they wait,
  // and the awaiter's drop of this frame drops them.
  combinePoll(this: Mut<this>, t: FutureType): string {
    const known = this.host.combinePolls.get(t);
    if (known !== undefined && known !== "") return known;
    // Named by where in its function the combining call is, which moves only with that function's body.
    const site = this.host.tables.typing.combinedOf.get(t)!.at;
    const line = `${this.host.tables.typing.described(t)} ${this.host.siteName({ start: site.start, end: site.end })}`;
    const name = `@fsh.combine.${this.host.stableId("combine", line, typeOwner(t))}`;
    this.host.combinePolls.set(t, name);
    const { kind, futures, at, array, signals } =
      this.host.tables.typing.combinedOf.get(t)!;
    if (array !== undefined)
      return this.combineArray(t, name, kind, array, {
        start: at.start,
        end: at.end,
      });
    const saved = this.host.setAside();
    const field = (cg: Mut<H>, i: usize) => {
      const p = cg.temp();
      cg.emit(
        `${p} = getelementptr ${cg.llvm(t)}, ptr %frame, i32 0, i32 ${i}`,
      );
      return p;
    };
    const valueOf = (
      cg: Mut<H>,
      f: FutureType | HandleType | DynType,
    ): Type => {
      const fr = cg.tables.typing.rec(f);
      const gives =
        fr.kind === "dyn" ? cg.tables.typing.promiseElement(fr.of)! : fr.gives;
      return gives === "void" ? "null" : gives;
    };
    // What each future's slot keeps: its value, its outcome, or for `any` its error.
    const kept = (cg: Mut<H>, i: usize) =>
      cg.tables.typing.rec(t).frame[2 + 3 * i]!.type;
    const finishWith = (cg: Mut<H>, tag: u8, v?: string, error?: string) => {
      const line2 = `ret ${cg.pollType(t)} ${new Futures(cg).polled(t, tag, v, error)}`;
      cg.emit(line2);
    };
    const finished = (cg: Mut<H>, at: string, f: Type) => {
      if (cg.cleared(at, f)) return;
      const old = cg.temp();
      cg.emit(`${old} = load ${cg.llvm(f)}, ptr ${at}`);
      cg.emit(`store ${cg.llvm(f)} zeroinitializer, ptr ${at}`);
      cg.dispose(old, f);
    };
    const cancelOthers = (cg: Mut<H>, except: usize) =>
      futures.forEach((f, j) => {
        if ((j as usize) !== except) {
          const field2 = field(cg, (3 + 3 * j) as usize);
          new Futures(cg).whileWaiting(field2, (cg) => {
            const field3 = field(cg, (1 + 3 * j) as usize);
            new Futures(cg).cancelAt(field3, f);
          });
        }
      });
    let iAt: usize = 0;
    for (const f of futures) {
      const i = iAt;
      iAt++;
      const [futureAt, valueAt, doneAt] = [
        field(this.host, 1 + 3 * i),
        field(this.host, 2 + 3 * i),
        field(this.host, 3 + 3 * i),
      ];
      const [d, over, skip, go] = [
        this.host.temp(),
        this.host.temp(),
        this.host.label(),
        this.host.label(),
      ];
      const thrown = this.host.tables.typing.thrownBy(f);
      const valueOf2 = valueOf(this.host, f);
      const outcome = this.host.tables.typing.settledParts(valueOf2, thrown);
      const keep = (cg: Mut<H>, v: string, from: Type) => {
        const kept2 = kept(cg, i);
        const llvm2 = cg.llvm(kept2);
        const kept3 = kept(cg, i);
        const line3 = `store ${llvm2} ${cg.convert(v, from, kept3)}, ptr ${valueAt}`;
        cg.emit(line3);
      };
      this.host.emit(`${d} = load i32, ptr ${doneAt}`);
      this.host.emit(`${over} = icmp eq i32 ${d}, 2`);
      this.host.emit(`br i1 ${over}, label %${skip}, label %${go}`);
      this.host.startBlock(go);
      // Marked waiting only once its poll says so: one that panics has nothing left to cancel.
      this.host.emit(`store i32 2, ptr ${doneAt}`);
      const step = this.pollStep(f, futureAt, { start: at.start, end: at.end });
      this.host.startBlock(step.waiting);
      this.host.emit(`store i32 1, ptr ${doneAt}`);
      // `yieldNow` asks to be polled again at once, behind whatever else is waiting.
      if (f === YIELD_NOW) this.host.emit("call void @fsh_rt_wake(ptr %cx)");
      this.host.emit(`br label %${skip}`);
      this.host.startBlock(step.ready);
      const v = step.value(this.host) ?? "zeroinitializer";
      finished(this.host, futureAt, f);
      this.host.emit(`store i32 2, ptr ${doneAt}`);
      if (signals !== undefined && signals[i] === true)
        this.host.emit("unreachable");
      else if (kind === "select") {
        // The winner's value, tagged with its place in the list.
        cancelOthers(this.host, i);
        const value = valueOf(this.host, f);
        const index = this.host.tables.typing.literalType(BigInt(i));
        const member = this.host.tables.typing.objectType([
          { name: "index", type: index },
          { name: "value", type: value },
        ]);
        // The index is a literal type, which holds nothing; the member it is in says it.
        const made = this.objectOf(member, "value", v);
        const picked = this.host.convert(
          made,
          member,
          this.host.tables.typing.rec(t).gives,
        );
        finishWith(this.host, 1, picked);
      } else if (kind === "race" || kind === "any") {
        cancelOthers(this.host, i);
        const valueOf3 = valueOf(this.host, f);
        const convert2 = this.host.convert(
          v,
          valueOf3,
          this.host.tables.typing.rec(t).gives,
        );
        finishWith(this.host, 1, convert2);
      } else {
        if (kind === "allSettled") {
          const objectOf2 = this.objectOf(outcome.fulfilled, "value", v);
          keep(this.host, objectOf2, outcome.fulfilled);
        } else {
          const valueOf4 = valueOf(this.host, f);
          keep(this.host, v, valueOf4);
        }
        this.host.emit(`br label %${skip}`);
      }
      this.host.startBlock(step.failed);
      if (thrown !== undefined) {
        const error = step.error(this.host);
        finished(this.host, futureAt, f);
        this.host.emit(`store i32 2, ptr ${doneAt}`);
        if (kind === "all" || kind === "race" || kind === "select") {
          cancelOthers(this.host, i);
          const convert3 = this.host.convert(
            error,
            thrown,
            this.host.tables.typing.rec(t).throws!,
          );
          finishWith(this.host, 2, undefined, convert3);
        } else {
          // An outcome, or for `any` an error kept for its AggregateError.
          if (kind === "allSettled") {
            const objectOf3 = this.objectOf(outcome.rejected!, "reason", error);
            keep(this.host, objectOf3, outcome.rejected!);
          } else keep(this.host, error, thrown);
          this.host.emit(`br label %${skip}`);
        }
      } else this.host.emit("unreachable");
      this.host.startBlock(skip);
    }
    if (kind === "race" || kind === "select") finishWith(this.host, 0);
    else {
      let all = "true";
      let iAt2: usize = 0;
      for (const _ of futures) {
        const i = iAt2;
        iAt2++;
        const [d, over, both] = [
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
        ];
        const line4 = `${d} = load i32, ptr ${field(this.host, 3 + 3 * i)}`;
        this.host.emit(line4);
        this.host.emit(`${over} = icmp eq i32 ${d}, 2`);
        this.host.emit(`${both} = and i1 ${all}, ${over}`);
        all = both;
      }
      const [waiting, ready] = [this.host.label(), this.host.label()];
      this.host.emit(`br i1 ${all}, label %${ready}, label %${waiting}`);
      this.host.startBlock(waiting);
      finishWith(this.host, 0);
      this.host.startBlock(ready);
      // What the slots keep moves out of the frame: into the tuple, or, for an `any` every one of
      // whose futures failed, into its AggregateError.
      const moved = futures.map((_, i) => {
        const [valueAt, v] = [
          field(this.host, (2 + 3 * i) as usize),
          this.host.temp(),
        ];
        const kept4 = kept(this.host, i as usize);
        const line5 = `${v} = load ${this.host.llvm(kept4)}, ptr ${valueAt}`;
        this.host.emit(line5);
        const kept5 = kept(this.host, i as usize);
        const line6 = `store ${this.host.llvm(kept5)} zeroinitializer, ptr ${valueAt}`;
        this.host.emit(line6);
        return v;
      });
      if (kind === "any") {
        if (this.host.tables.typing.rec(t).throws === undefined)
          this.host.emit("unreachable");
        else {
          const map2 = moved.map((v, i): readonly [string, Type] => [
            v,
            kept(this.host, i as usize),
          ]);
          const aggregated2 = this.aggregated(
            this.host.tables.typing.rec(t).throws as ClassType,
            map2,
          );
          finishWith(this.host, 2, undefined, aggregated2);
        }
      } else {
        const tuple = this.host.tables.typing.rec(t).gives as ObjectType;
        let made = "zeroinitializer";
        let iAt3: usize = 0;
        for (const v of moved) {
          const i = iAt3;
          iAt3++;
          const next = this.host.temp();
          const kept6 = kept(this.host, i);
          const line7 = `${next} = insertvalue ${this.host.llvm(tuple)} ${made}, ${this.host.llvm(kept6)} ${v}, ${this.host.tables.typing.fieldPath(tuple, String(i)).join(", ")}`;
          this.host.emit(line7);
          made = next;
        }
        finishWith(this.host, 1, made);
      }
    }
    this.host.out.push(
      `define internal ${this.host.pollType(t)} ${name}(ptr %frame, ptr %cx) ${this.host.unwinds} {`,
    );
    this.host.out.push("entry:");
    for (const pushed of this.host.allocas) this.host.out.push(pushed);
    for (const pushed of this.host.body) this.host.out.push(pushed);
    this.host.out.push("}");
    this.host.out.push("");
    this.host.takeUp(saved);
    return name;
  }

  // A group future's poll. While its closure runs, the closure's future is polled, and a task's
  // failure ends the group once every task is done, the closure cancelled where it waits and
  // dropped. Once the closure is done, what it gave or threw waits in the frame for the tasks;
  // then the group fails with the first error a task threw, or else gives or throws the
  // closure's own. A task that panicked panics the awaiter in the runtime's wait.
  groupPoll(this: Mut<this>, t: FutureType): string {
    const known = this.host.groupPolls.get(t);
    if (known !== undefined && known !== "") return known;
    const { body, at } = this.host.tables.typing.groupOf.get(t)!;
    // Named by where in its function the group's call is, as a combined future's poll is.
    const line = `${this.host.tables.typing.described(t)} ${this.host.siteName({ start: at.start, end: at.end })}`;
    const name = `@fsh.group.${this.host.stableId("group", line, typeOwner(t))}`;
    this.host.groupPolls.set(t, name);
    const gives = this.host.tables.typing.rec(t).gives;
    const thrown = this.host.tables.typing.rec(t).throws;
    const saved = this.host.setAside();
    const field = (cg: Mut<H>, i: usize) => {
      const p = cg.temp();
      cg.emit(
        `${p} = getelementptr ${cg.llvm(t)}, ptr %frame, i32 0, i32 ${i}`,
      );
      return p;
    };
    const kept = (cg: Mut<H>, i: usize) =>
      cg.tables.typing.rec(t).frame[i]!.type;
    const finishWith = (cg: Mut<H>, tag: u8, v?: string, error?: string) => {
      const line2 = `ret ${cg.pollType(t)} ${new Futures(cg).polled(t, tag, v, error)}`;
      cg.emit(line2);
    };
    // What a frame's slot holds moves out of it, leaving it empty for the frame's drop.
    const taken = (cg: Mut<H>, slot: string, type: Type): string => {
      const old = cg.temp();
      cg.emit(`${old} = load ${cg.llvm(type)}, ptr ${slot}`);
      cg.emit(`store ${cg.llvm(type)} zeroinitializer, ptr ${slot}`);
      return old;
    };
    const [stateAt, bodyAt, scopeAt, valueAt, errorAt] = [
      field(this.host, 0),
      field(this.host, 1),
      field(this.host, 2),
      field(this.host, 3),
      field(this.host, 4),
    ];
    const out =
      thrown !== undefined ? this.host.alloca(this.host.llvm(thrown)) : "null";
    const [group, state, running, run, wait] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`${group} = load ptr, ptr ${scopeAt}`);
    const waited = (cg: Mut<H>, closureRuns: boolean): string => {
      const outcome = cg.temp();
      const line3 = `call i32 @fsh_rt_group_wait(ptr ${group}, ptr %cx, ptr ${out}, ptr ${cg.panicAt({ start: at.start, end: at.end })}, i32 ${closureRuns ? 1 : 0})`;
      // A task's panic ends the closure where it waits too.
      new Transfers(cg).unwinding(
        line3,
        outcome,
        closureRuns
          ? (cg: Mut<H>) => new Futures(cg).cancelAt(bodyAt, body)
          : undefined,
      );
      return outcome;
    };
    // The first error a task threw, which the runtime's wait moved out of the group.
    const taskFailed = (cg: Mut<H>) => {
      if (thrown === undefined) {
        cg.emit("unreachable");
        return;
      }
      const error = cg.temp();
      cg.emit(`${error} = load ${cg.llvm(thrown)}, ptr ${out}`);
      finishWith(cg, 2, undefined, error);
    };
    this.host.emit(`${state} = load i32, ptr ${stateAt}`);
    this.host.emit(`${running} = icmp eq i32 ${state}, 0`);
    this.host.emit(`br i1 ${running}, label %${run}, label %${wait}`);
    this.host.startBlock(run);
    const step = this.pollStep(body, bodyAt, { start: at.start, end: at.end });
    this.host.startBlock(step.waiting);
    const [early, failedEarly, stop, pending] = [
      waited(this.host, true),
      this.host.temp(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`${failedEarly} = icmp eq i32 ${early}, 2`);
    this.host.emit(`br i1 ${failedEarly}, label %${stop}, label %${pending}`);
    this.host.startBlock(pending);
    finishWith(this.host, 0);
    this.host.startBlock(stop);
    this.cancelAt(bodyAt, body);
    const stopped = taken(this.host, bodyAt, body);
    this.host.dispose(stopped, body);
    taskFailed(this.host);
    this.host.startBlock(step.ready);
    const v = step.value(this.host);
    if (gives !== "void" && v !== undefined)
      this.host.emit(`store ${this.host.llvm(gives)} ${v}, ptr ${valueAt}`);
    const returned = taken(this.host, bodyAt, body);
    this.host.dispose(returned, body);
    this.host.emit(`store i32 1, ptr ${stateAt}`);
    this.host.emit(`br label %${wait}`);
    this.host.startBlock(step.failed);
    if (thrown !== undefined) {
      const error = step.error(this.host);
      this.host.emit(
        `store ${this.host.llvm(thrown)} ${error}, ptr ${errorAt}`,
      );
      const threw = taken(this.host, bodyAt, body);
      this.host.dispose(threw, body);
      this.host.emit(`store i32 2, ptr ${stateAt}`);
      this.host.emit(`call void @fsh_rt_group_abort(ptr ${group})`);
      this.host.emit(`br label %${wait}`);
    } else this.host.emit("unreachable");
    this.host.startBlock(wait);
    const [late, waiting, done, failed] = [
      waited(this.host, false),
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(
      `switch i32 ${late}, label %${waiting} [ i32 1, label %${done} i32 2, label %${failed} ]`,
    );
    this.host.startBlock(waiting);
    finishWith(this.host, 0);
    // A task's error comes first: what the closure gave or threw is dropped.
    this.host.startBlock(failed);
    const [valueKept, errorKept] = [kept(this.host, 3), kept(this.host, 4)];
    const unread = taken(this.host, valueAt, valueKept);
    this.host.dispose(unread, valueKept);
    const unthrown = taken(this.host, errorAt, errorKept);
    this.host.dispose(unthrown, errorKept);
    taskFailed(this.host);
    this.host.startBlock(done);
    const [ended, threwOwn, gave, threwAt] = [
      this.host.temp(),
      this.host.temp(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`${ended} = load i32, ptr ${stateAt}`);
    this.host.emit(`${threwOwn} = icmp eq i32 ${ended}, 2`);
    this.host.emit(`br i1 ${threwOwn}, label %${threwAt}, label %${gave}`);
    this.host.startBlock(gave);
    if (gives !== "void") {
      const value = taken(this.host, valueAt, gives);
      finishWith(this.host, 1, value);
    } else finishWith(this.host, 1);
    this.host.startBlock(threwAt);
    if (thrown !== undefined) {
      const own = taken(this.host, errorAt, thrown);
      finishWith(this.host, 2, undefined, own);
    } else this.host.emit("unreachable");
    this.host.out.push(
      `define internal ${this.host.pollType(t)} ${name}(ptr %frame, ptr %cx) ${this.host.unwinds} {`,
    );
    this.host.out.push("entry:");
    for (const pushed of this.host.allocas) this.host.out.push(pushed);
    for (const pushed of this.host.body) this.host.out.push(pushed);
    this.host.out.push("}");
    this.host.out.push("");
    this.host.takeUp(saved);
    return name;
  }

  // The glue a task of a group is spawned with: the error in its output moves into the group's
  // room for one, as the type the group's await throws.
  groupFail(
    this: Mut<this>,
    future: FutureType,
    from: Type,
    to: Type,
    at: Ref<Span>,
  ): string {
    const key = `${typeOwner(future)} ${typeOwner(to)}`;
    const made = this.host.groupFails.get(key);
    if (made !== undefined && made !== "") return made;
    const line = `${this.host.tables.typing.described(future)} ${this.host.tables.typing.described(to)}`;
    const name = `@fsh.group.fail.${this.host.stableId("group.fail", line, key)}`;
    this.host.groupFails.set(key, name);
    const saved = this.host.setAsideBody();
    const [result, error] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${result} = load ${this.host.pollType(future)}, ptr %out`);
    this.host.emit(
      `${error} = extractvalue ${this.host.pollType(future)} ${result}, 2`,
    );
    const line2 = `store ${this.host.llvm(to)} ${this.transfers().resultAs(error, from, to, at)}, ptr %into`;
    this.host.emit(line2);
    this.host.emit("ret void");
    this.host.out.push(
      `define internal void ${name}(ptr %out, ptr %into) ${this.host.unwinds} {`,
    );
    this.host.out.push("entry:");
    for (const pushed of this.host.allocas) this.host.out.push(pushed);
    for (const pushed of this.host.body) this.host.out.push(pushed);
    this.host.out.push("}");
    this.host.out.push("");
    this.host.takeUpBody(saved);
    return name;
  }

  // `combinePoll` over an array of `Promise<T>` values. Its first poll makes the values array and
  // a flag per future, every one zero.
  combineArray(
    this: Mut<this>,
    t: FutureType,
    name: string,
    kind: "all" | "race" | "allSettled" | "any" | "select",
    array: ArrayType,
    at: Ref<Span>,
  ): string {
    const saved = this.host.setAside();
    const dyn = this.host.tables.typing.rec(array).element as DynType;
    const given = this.host.tables.typing.promiseElement(
      this.host.tables.typing.rec(dyn).of,
    )!;
    const value = given === "void" ? "null" : given;
    // What the values array keeps: each value, or for `allSettled` its outcome.
    const keptType = this.host.tables.typing.rec(
      this.host.tables.typing.rec(t).frame[2]!.type as ArrayType,
    ).element;
    const element = this.host.llvm(keptType);
    const field = (cg: Mut<H>, i: usize) => {
      const p = cg.temp();
      cg.emit(
        `${p} = getelementptr ${cg.llvm(t)}, ptr %frame, i32 0, i32 ${i}`,
      );
      return p;
    };
    const [futuresAt, valuesAt, flagsAt] = [
      field(this.host, 1),
      field(this.host, 2),
      field(this.host, 3),
    ];
    const part = (cg: Mut<H>, at: string, i: usize) => {
      const p = cg.temp();
      cg.emit(`${p} = getelementptr ${ARRAY}, ptr ${at}, i32 0, i32 ${i}`);
      return p;
    };
    const [futures, n] = [this.host.temp(), this.host.temp()];
    const line3 = `${futures} = load ptr, ptr ${part(this.host, futuresAt, 0)}`;
    this.host.emit(line3);
    const line4 = `${n} = load i64, ptr ${part(this.host, futuresAt, 1)}`;
    this.host.emit(line4);
    const [state, fresh, first, go] = [
      this.host.temp(),
      this.host.temp(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`${state} = load i32, ptr %frame`);
    this.host.emit(`${fresh} = icmp eq i32 ${state}, 0`);
    this.host.emit(`br i1 ${fresh}, label %${first}, label %${go}`);
    this.host.startBlock(first);
    this.host.emit("store i32 1, ptr %frame");
    const [bytes, values, flags] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${bytes} = mul i64 ${n}, ${this.host.sizeOf(element)}`);
    this.host.emit(`${values} = call ptr @fsh_rt_array_zeroed(i64 ${bytes})`);
    this.host.emit(`${flags} = call ptr @fsh_rt_array_zeroed(i64 ${n})`);
    const slots: string[] = [valuesAt, flagsAt];
    const datas: string[] = [values, flags];
    for (let k: usize = 0; k < slots.length; k++) {
      const slot = slots[k]!;
      const data = datas[k]!;
      const line5 = `store ptr ${data}, ptr ${part(this.host, slot, 0)}`;
      this.host.emit(line5);
      const line6 = `store i64 ${n}, ptr ${part(this.host, slot, 1)}`;
      this.host.emit(line6);
      const line7 = `store i64 ${n}, ptr ${part(this.host, slot, 2)}`;
      this.host.emit(line7);
    }
    this.host.emit(`br label %${go}`);
    this.host.startBlock(go);
    const [valuesData, flagsData] = [this.host.temp(), this.host.temp()];
    const line8 = `${valuesData} = load ptr, ptr ${part(this.host, valuesAt, 0)}`;
    this.host.emit(line8);
    const line9 = `${flagsData} = load ptr, ptr ${part(this.host, flagsAt, 0)}`;
    this.host.emit(line9);
    const finishWith = (cg: Mut<H>, tag: u8, v?: string, error?: string) => {
      const line = `ret ${cg.pollType(t)} ${new Futures(cg).polled(t, tag, v, error)}`;
      cg.emit(line);
    };
    // Each index below `n`, in a loop of its own: the loop's head, its index and the block that
    // steps it, then its close.
    const opened = (cg: Mut<H>) => {
      const index = cg.alloca("i64");
      cg.emit(`store i64 0, ptr ${index}`);
      const [head, loop, next, done] = [
        cg.label(),
        cg.label(),
        cg.label(),
        cg.label(),
      ];
      cg.emit(`br label %${head}`);
      cg.startBlock(head);
      const [i, more] = [cg.temp(), cg.temp()];
      cg.emit(`${i} = load i64, ptr ${index}`);
      cg.emit(`${more} = icmp slt i64 ${i}, ${n}`);
      cg.emit(`br i1 ${more}, label %${loop}, label %${done}`);
      cg.startBlock(loop);
      return [i, next, done, head, index] as const;
    };
    const closed = (
      cg: Mut<H>,
      i: string,
      next: string,
      done: string,
      head: string,
      index: string,
    ) => {
      cg.startBlock(next);
      const step = cg.temp();
      cg.emit(`${step} = add i64 ${i}, 1`);
      cg.emit(`store i64 ${step}, ptr ${index}`);
      cg.emit(`br label %${head}`);
      cg.startBlock(done);
    };
    const flagOf = (cg: Mut<H>, i: string) => {
      const [p, f] = [cg.temp(), cg.temp()];
      cg.emit(`${p} = getelementptr i8, ptr ${flagsData}, i64 ${i}`);
      cg.emit(`${f} = load i8, ptr ${p}`);
      return [p, f] as const;
    };
    const futureOf_ = (cg: Mut<H>, i: string) => {
      const p = cg.temp();
      cg.emit(`${p} = getelementptr ${DYN}, ptr ${futures}, i64 ${i}`);
      return p;
    };
    const cancelOthers = (cg: Mut<H>, except: string) => {
      const [j, next, done, head, index] = opened(cg);
      const [, f] = flagOf(cg, j);
      const [waiting, other, both, yes] = [
        cg.temp(),
        cg.temp(),
        cg.temp(),
        cg.label(),
      ];
      cg.emit(`${waiting} = icmp eq i8 ${f}, 1`);
      cg.emit(`${other} = icmp ne i64 ${j}, ${except}`);
      cg.emit(`${both} = and i1 ${waiting}, ${other}`);
      cg.emit(`br i1 ${both}, label %${yes}, label %${next}`);
      cg.startBlock(yes);
      const futureOf_2 = futureOf_(cg, j);
      new Futures(cg).cancelAt(futureOf_2, dyn);
      cg.emit(`br label %${next}`);
      closed(cg, j, next, done, head, index);
    };
    {
      const [i, next, done, head, index] = opened(this.host);
      const [flagAt, f] = flagOf(this.host, i);
      const [over, poll] = [this.host.temp(), this.host.label()];
      this.host.emit(`${over} = icmp eq i8 ${f}, 2`);
      this.host.emit(`br i1 ${over}, label %${next}, label %${poll}`);
      this.host.startBlock(poll);
      this.host.emit(`store i8 2, ptr ${flagAt}`);
      const slot = futureOf_(this.host, i);
      const step = this.pollStep(dyn, slot, at);
      this.host.startBlock(step.waiting);
      this.host.emit(`store i8 1, ptr ${flagAt}`);
      this.host.emit(`br label %${next}`);
      this.host.startBlock(step.ready);
      const v = step.value(this.host) ?? "zeroinitializer";
      const old = this.host.temp();
      this.host.emit(`${old} = load ${DYN}, ptr ${slot}`);
      this.host.emit(`store ${DYN} zeroinitializer, ptr ${slot}`);
      this.host.dispose(old, dyn);
      this.host.emit(`store i8 2, ptr ${flagAt}`);
      if (kind === "race" || kind === "any") {
        cancelOthers(this.host, i);
        finishWith(this.host, 1, v);
      } else {
        const p = this.host.temp();
        const outcome = this.host.tables.typing.settledParts(
          value,
          undefined,
        ).fulfilled;
        this.host.emit(
          `${p} = getelementptr ${element}, ptr ${valuesData}, i64 ${i}`,
        );
        const line2 = `store ${element} ${kind === "allSettled" ? this.objectOf(outcome, "value", v) : v}, ptr ${p}`;
        this.host.emit(line2);
        this.host.emit(`br label %${next}`);
      }
      this.host.startBlock(step.failed);
      this.host.emit("unreachable");
      closed(this.host, i, next, done, head, index);
    }
    // A boxed future can't fail, so an `any` fails only over an empty array, as JavaScript rejects.
    if (kind === "race") finishWith(this.host, 0);
    else if (kind === "any") {
      const [empty, none, waiting] = [
        this.host.temp(),
        this.host.label(),
        this.host.label(),
      ];
      this.host.emit(`${empty} = icmp eq i64 ${n}, 0`);
      this.host.emit(`br i1 ${empty}, label %${none}, label %${waiting}`);
      this.host.startBlock(none);
      const aggregateOf2 = this.aggregateOf(
        this.host.tables.typing.rec(t).throws as ClassType,
        "null",
        "0",
      );
      finishWith(this.host, 2, undefined, aggregateOf2);
      this.host.startBlock(waiting);
      finishWith(this.host, 0);
    } else {
      const count = this.host.alloca("i64");
      this.host.emit(`store i64 0, ptr ${count}`);
      {
        const [i, next, done, head, index] = opened(this.host);
        const [, f] = flagOf(this.host, i);
        const [over, c, added] = [
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
        ];
        this.host.emit(`${over} = icmp eq i8 ${f}, 2`);
        this.host.emit(`${c} = load i64, ptr ${count}`);
        this.host.emit(`${added} = add i64 ${c}, 1`);
        const [yes] = [this.host.label()];
        this.host.emit(`br i1 ${over}, label %${yes}, label %${next}`);
        this.host.startBlock(yes);
        this.host.emit(`store i64 ${added}, ptr ${count}`);
        this.host.emit(`br label %${next}`);
        closed(this.host, i, next, done, head, index);
      }
      const [c, all, ready, waiting] = [
        this.host.temp(),
        this.host.temp(),
        this.host.label(),
        this.host.label(),
      ];
      this.host.emit(`${c} = load i64, ptr ${count}`);
      this.host.emit(`${all} = icmp eq i64 ${c}, ${n}`);
      this.host.emit(`br i1 ${all}, label %${ready}, label %${waiting}`);
      this.host.startBlock(waiting);
      finishWith(this.host, 0);
      this.host.startBlock(ready);
      // The values move out of the frame.
      const v = this.host.temp();
      this.host.emit(`${v} = load ${ARRAY}, ptr ${valuesAt}`);
      this.host.emit(`store ${ARRAY} zeroinitializer, ptr ${valuesAt}`);
      finishWith(this.host, 1, v);
    }
    this.host.out.push(
      `define internal ${this.host.pollType(t)} ${name}(ptr %frame, ptr %cx) ${this.host.unwinds} {`,
    );
    this.host.out.push("entry:");
    for (const pushed of this.host.allocas) this.host.out.push(pushed);
    for (const pushed of this.host.body) this.host.out.push(pushed);
    this.host.out.push("}");
    this.host.out.push("");
    this.host.takeUp(saved);
    return name;
  }

  // An object of `type` with the given fields, the rest, as a literal's, empty.
  objectOf(this: Mut<this>, type: ObjectType, name: string, v: string): string {
    const made = this.host.temp();
    this.host.emit(
      `${made} = insertvalue ${this.host.llvm(type)} zeroinitializer, ${this.host.llvm(this.host.tables.typing.field(type, name)!.type)} ${v}, ${this.host.tables.typing.fieldPath(type, name).join(", ")}`,
    );
    return made;
  }

  // An `any`'s AggregateError: JavaScript's message, and each error in the list's order.
  aggregated(
    this: Mut<this>,
    type: ClassType,
    errors: Ref<(readonly [string, Type])[]>,
  ): string {
    const list = this.host.tables.typing.field(type, "errors")!
      .type as ArrayType;
    const element = this.host.llvm(this.host.tables.typing.rec(list).element);
    const [bytes, data] = [this.host.temp(), this.host.temp()];
    this.host.emit(
      `${bytes} = mul i64 ${errors.length}, ${this.host.sizeOf(element)}`,
    );
    this.host.emit(`${data} = call ptr @fsh_rt_array_alloc(i64 ${bytes})`);
    let iAt: usize = 0;
    for (const [v, from] of errors) {
      const i = iAt;
      iAt++;
      const at = this.host.temp();
      this.host.emit(`${at} = getelementptr ${element}, ptr ${data}, i64 ${i}`);
      const line = `store ${element} ${this.host.convert(v, from, this.host.tables.typing.rec(list).element)}, ptr ${at}`;
      this.host.emit(line);
    }
    return this.aggregateOf(type, data, String(errors.length));
  }

  aggregateOf(
    this: Mut<this>,
    type: ClassType,
    data: string,
    n: string,
  ): string {
    const [a, b, c, made, done] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${a} = insertvalue ${ARRAY} undef, ptr ${data}, 0`);
    this.host.emit(`${b} = insertvalue ${ARRAY} ${a}, i64 ${n}, 1`);
    this.host.emit(`${c} = insertvalue ${ARRAY} ${b}, i64 ${n}, 2`);
    this.host.emit(
      `${made} = insertvalue ${this.host.llvm(type)} zeroinitializer, ${ARRAY} ${c}, ${this.host.tables.typing.fieldPath(type, "errors").join(", ")}`,
    );
    const [named] = [this.host.temp()];
    const line = `${done} = insertvalue ${this.host.llvm(type)} ${made}, ptr ${this.host.text("All promises were rejected")}, ${this.host.tables.typing.fieldPath(type, "message").join(", ")}`;
    this.host.emit(line);
    const line2 = `${named} = insertvalue ${this.host.llvm(type)} ${done}, ptr ${this.host.text("AggregateError")}, ${this.host.tables.typing.fieldPath(type, "name").join(", ")}`;
    this.host.emit(line2);
    return named;
  }

  // `then` where a combined future's flag at `doneAt` says its future is waiting.
  whileWaiting(this: Mut<this>, doneAt: string, then: (cg: Mut<H>) => void) {
    const [d, waiting, yes, after] = [
      this.host.temp(),
      this.host.temp(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`${d} = load i32, ptr ${doneAt}`);
    this.host.emit(`${waiting} = icmp eq i32 ${d}, 1`);
    this.host.emit(`br i1 ${waiting}, label %${yes}, label %${after}`);
    this.host.startBlock(yes);
    then(this.host);
    this.host.emit(`br label %${after}`);
    this.host.startBlock(after);
  }

  // Cancels the future of type `t` at `at`, paused where it waits: it leaves the waiters of what
  // it waits on, as an abort does, passing on a wake it was given, so nothing it waited on wakes
  // the task for it or loses a wake meant for another. Its drop comes after.
  //
  // A `finally` run by one cancel may panic, which skips none of its siblings' and leaves the reason
  // of the first panic, one already unwinding here included: `first`, given by a cancel around this
  // one, is the slot keeping that reason until all are done.
  cancelAt(this: Mut<this>, at: string, t: Type, first?: string): void {
    const several =
      this.host.recOf(t)?.kind === "future" &&
      (this.host.tables.typing.combinedOf.has(t as FutureType) ||
        this.host.tables.typing.groupOf.has(t as FutureType));
    if (
      first !== undefined ||
      this.host.panic === "abort" ||
      (!several && !this.host.padding)
    ) {
      this.cancelEach(at, t, first);
      return;
    }
    const kept = this.host.alloca("ptr");
    this.host.emit(`store ptr null, ptr ${kept}`);
    if (this.host.padding)
      this.host.emit(`call void @fsh_rt_cancel_failed(ptr ${kept})`);
    this.cancelEach(at, t, kept);
    const resumes = this.host.padding ? 1 : 0;
    this.host.emit(`call void @fsh_rt_cancel_end(ptr ${kept}, i32 ${resumes})`);
  }

  // A call that cancels, going on past a panic in it when `first` keeps the reason.
  cancelCall(this: Mut<this>, call: string, first?: string): void {
    if (first === undefined) {
      this.host.emit(`call ${call}`);
      return;
    }
    const [pad, after, caught] = [
      this.host.label(),
      this.host.label(),
      this.host.temp(),
    ];
    this.host.emit(`invoke ${call} to label %${after} unwind label %${pad}`);
    this.host.startBlock(pad);
    this.host.emit(`${caught} = landingpad { ptr, i32 } cleanup`);
    this.host.emit(`call void @fsh_rt_cancel_failed(ptr ${first})`);
    this.host.emit(`br label %${after}`);
    this.host.startBlock(after);
  }

  cancelEach(this: Mut<this>, at: string, t: Type, first?: string): void {
    const r = this.host.recOf(t);
    // A boxed future through its vtable: the slot after its poll.
    if (
      r?.kind === "dyn" &&
      this.host.tables.typing.promiseElement(r.of) !== undefined
    ) {
      const [dyn, data, table, slot, fn] = [
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      this.host.emit(`${dyn} = load ${DYN}, ptr ${at}`);
      this.host.emit(`${data} = extractvalue ${DYN} ${dyn}, 0`);
      this.host.emit(`${table} = extractvalue ${DYN} ${dyn}, 1`);
      this.host.emit(`${slot} = getelementptr ptr, ptr ${table}, i64 4`);
      this.host.emit(`${fn} = load ptr, ptr ${slot}`);
      this.cancelCall(`void ${fn}(ptr ${data}, ptr %cx)`, first);
      return;
    }
    if (r?.kind !== "future" || t === YIELD_NOW) return;
    const frame = r.frame;
    const load = (cg: Mut<H>, i: usize, of: string) => {
      const [p, v] = [cg.temp(), cg.temp()];
      cg.emit(`${p} = getelementptr ${cg.llvm(t)}, ptr ${at}, i32 0, i32 ${i}`);
      cg.emit(`${v} = load ${of}, ptr ${p}`);
      return [p, v] as const;
    };
    const leaf = this.host.tables.typing.leafOf.get(t as FutureType);
    if (t === SLEEP || leaf?.method === "sleep")
      this.host.emit(`call void @fsh_rt_sleep_cancel(ptr %cx, ptr ${at})`);
    else if (leaf?.method === "acquire") {
      const line3 = `call void @fsh_rt_semaphore_leave(ptr ${load(this.host, 1, "ptr")[1]}, ptr %cx, ptr ${at})`;
      this.host.emit(line3);
    } else if (leaf?.method === "send" || leaf?.method === "receive") {
      const line4 = `call void @fsh_rt_channel_leave(ptr ${load(this.host, 1, "ptr")[1]}, ptr %cx, ptr ${at})`;
      this.host.emit(line4);
    } else if (
      leaf !== undefined &&
      ["connect", "accept", "read", "write", "sendTo", "receiveFrom"].includes(
        leaf.method,
      )
    ) {
      const line5 = `call void @fsh_rt_socket_leave(ptr ${load(this.host, 1, "ptr")[1]}, ptr %cx, ptr ${at}, i32 ${sending(leaf.method)})`;
      this.host.emit(line5);
    } else if (leaf?.method === "next") {
      const instance = this.host.generatorOf.get(leaf.of as GeneratorType)!;
      this.host.cancelled.add(instance);
      const line = `void ${this.cancelSymbol(instance)}(ptr ${load(this.host, 1, "ptr")[1]}, ptr %cx)`;
      this.cancelCall(line, first);
    }
    if (leaf?.signal === true) {
      const [flag] = load(this.host, frame.length - 1, "i32");
      const line6 = `call void @fsh_rt_signal_leave(ptr ${load(this.host, frame.length - 2, "ptr")[1]}, ptr ${flag}, ptr %cx)`;
      this.host.emit(line6);
    }
    if (leaf !== undefined || t === SLEEP) return;
    const combined = this.host.tables.typing.combinedOf.get(t as FutureType);
    if (combined !== undefined && combined.array !== undefined) {
      this.combinedArrayCancel(at, t as FutureType, combined.array, first);
      return;
    }
    if (combined !== undefined) {
      let jAt: usize = 0;
      for (const f of combined.futures) {
        const j = jAt;
        jAt++;
        const [doneAt, futureAt] = [this.host.temp(), this.host.temp()];
        this.host.emit(
          `${doneAt} = getelementptr ${this.host.llvm(t)}, ptr ${at}, i32 0, i32 ${3 + 3 * j}`,
        );
        this.host.emit(
          `${futureAt} = getelementptr ${this.host.llvm(t)}, ptr ${at}, i32 0, i32 ${1 + 3 * j}`,
        );
        this.whileWaiting(doneAt, (cg) =>
          new Futures(cg).cancelAt(futureAt, f, first),
        );
      }
      return;
    }
    // A group's future: its closure where it waits, while it is still running, and then the
    // group stops waking this task for its tasks.
    const grouped = this.host.tables.typing.groupOf.get(t as FutureType);
    if (grouped !== undefined) {
      const [stateAt, bodyAt, scopeAt, state, running, group, yes, after] = [
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.label(),
        this.host.label(),
      ];
      this.host.emit(
        `${stateAt} = getelementptr ${this.host.llvm(t)}, ptr ${at}, i32 0, i32 0`,
      );
      this.host.emit(
        `${bodyAt} = getelementptr ${this.host.llvm(t)}, ptr ${at}, i32 0, i32 1`,
      );
      this.host.emit(
        `${scopeAt} = getelementptr ${this.host.llvm(t)}, ptr ${at}, i32 0, i32 2`,
      );
      this.host.emit(`${state} = load i32, ptr ${stateAt}`);
      this.host.emit(`${running} = icmp eq i32 ${state}, 0`);
      this.host.emit(`br i1 ${running}, label %${yes}, label %${after}`);
      this.host.startBlock(yes);
      this.cancelAt(bodyAt, grouped.body, first);
      this.host.emit(`br label %${after}`);
      this.host.startBlock(after);
      this.host.emit(`${group} = load ptr, ptr ${scopeAt}`);
      this.host.emit(`call void @fsh_rt_group_leave(ptr ${group})`);
      return;
    }
    const instance = this.host.futureOf.get(t as FutureType);
    if (instance === undefined) return;
    this.host.cancelled.add(instance);
    const line2 = `void ${this.cancelSymbol(instance)}(ptr ${at}, ptr %cx)`;
    this.cancelCall(line2, first);
  }

  // A combined future over an array cancels each future its flags say is waiting.
  combinedArrayCancel(
    this: Mut<this>,
    at: string,
    t: FutureType,
    array: ArrayType,
    first?: string,
  ) {
    const field = (cg: Mut<H>, i: usize, j: usize, of: string) => {
      const [p, q, v] = [cg.temp(), cg.temp(), cg.temp()];
      cg.emit(`${p} = getelementptr ${cg.llvm(t)}, ptr ${at}, i32 0, i32 ${i}`);
      cg.emit(`${q} = getelementptr ${ARRAY}, ptr ${p}, i32 0, i32 ${j}`);
      cg.emit(`${v} = load ${of}, ptr ${q}`);
      return v;
    };
    const [futures, flags, n] = [
      field(this.host, 1, 0, "ptr"),
      field(this.host, 3, 0, "ptr"),
      field(this.host, 3, 1, "i64"),
    ];
    const index = this.host.alloca("i64");
    this.host.emit(`store i64 0, ptr ${index}`);
    const [head, loop, yes, next, done] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br label %${head}`);
    this.host.startBlock(head);
    const [i, more] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${i} = load i64, ptr ${index}`);
    this.host.emit(`${more} = icmp slt i64 ${i}, ${n}`);
    this.host.emit(`br i1 ${more}, label %${loop}, label %${done}`);
    this.host.startBlock(loop);
    const [flagAt, f, waiting] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${flagAt} = getelementptr i8, ptr ${flags}, i64 ${i}`);
    this.host.emit(`${f} = load i8, ptr ${flagAt}`);
    this.host.emit(`${waiting} = icmp eq i8 ${f}, 1`);
    this.host.emit(`br i1 ${waiting}, label %${yes}, label %${next}`);
    this.host.startBlock(yes);
    const slot = this.host.temp();
    this.host.emit(`${slot} = getelementptr ${DYN}, ptr ${futures}, i64 ${i}`);
    this.cancelAt(slot, this.host.tables.typing.rec(array).element, first);
    this.host.emit(`br label %${next}`);
    this.host.startBlock(next);
    const step = this.host.temp();
    this.host.emit(`${step} = add i64 ${i}, 1`);
    this.host.emit(`store i64 ${step}, ptr ${index}`);
    this.host.emit(`br label %${head}`);
    this.host.startBlock(done);
  }

  cancelSymbol(this: Mut<this>, i: InstanceId): string {
    return this.host.symbol(i).replace(/^@"fsh\./, '@"fsh.cancel.');
  }

  // Drops the value or the error in a finished future's poll result `v`.
  dropPolled(this: Mut<this>, v: string, future: FutureType | HandleType) {
    const type = this.host.pollType(future);
    const { gives, throws } = this.host.tables.typing.rec(future);
    const [tag, ready, failed, end] = [
      this.host.temp(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`${tag} = extractvalue ${type} ${v}, 0`);
    this.host.emit(
      `switch i8 ${tag}, label %${end} [ i8 1, label %${ready} i8 2, label %${failed} ]`,
    );
    this.host.startBlock(ready);
    if (this.host.needsDrop(gives)) {
      const value = this.host.temp();
      this.host.emit(`${value} = extractvalue ${type} ${v}, 1`);
      this.host.dispose(value, gives);
    }
    this.host.emit(`br label %${end}`);
    this.host.startBlock(failed);
    if (throws !== undefined && this.host.needsDrop(throws)) {
      const error = this.host.temp();
      this.host.emit(`${error} = extractvalue ${type} ${v}, 2`);
      this.host.dispose(error, throws);
    }
    this.host.emit(`br label %${end}`);
    this.host.startBlock(end);
  }

  // Whether the async function being emitted can be cancelled inside a `try` with a `finally`,
  // which its cancel runs by resuming it with CLOSING at the `await` it stopped at.
  closesAtAwaits(this: Mut<this>): boolean {
    return (
      this.host.resuming !== undefined && this.finalizes(this.host.current)
    );
  }

  finalizes(this: Mut<this>, i: InstanceId): boolean {
    const future = this.host.inst(i).future;
    return (
      future !== undefined &&
      this.host.tables.typing.rec(future).finalizes === true
    );
  }

  // An async instance's cancel: the future it awaits in the state it is paused in is cancelled.
  // One that can stop inside a `try` with a `finally` is then resumed there to leave, through
  // its `finally` blocks, and what that gives is dropped.
  cancelFunction(this: Mut<this>, i: InstanceId) {
    const saved = this.host.setAside();
    let awaits: { state: usize; field: usize; type: Type }[] = [];
    const listed = this.host.awaitsOf.get(i);
    if (listed !== undefined)
      for (const a of listed)
        awaits.push({ state: a.state, field: a.field, type: a.type });
    const [state, done] = [this.host.temp(), this.host.label()];
    const cases = awaits.map(() => this.host.label());
    const awaiting: usize =
      this.host.inst(i).generator !== undefined ? AWAITING : 0;
    this.host.emit(`${state} = load i32, ptr %frame`);
    this.host.emit(
      `switch i32 ${state}, label %${done} [ ${awaits.map((a, n) => `i32 ${a.state + awaiting}, label %${cases[n as usize]!}`).join(" ")} ]`,
    );
    let nAt: usize = 0;
    for (const a of awaits) {
      const n = nAt;
      nAt++;
      this.host.startBlock(cases[n]!);
      const p = this.host.temp();
      const future = this.host.inst(i).future;
      const part: GeneratorType | FutureType =
        future !== undefined ? future : this.host.inst(i).generator!;
      const line2 = `${p} = getelementptr ${this.host.frameType(part)}, ptr %frame, i32 0, i32 ${a.field}`;
      this.host.emit(line2);
      this.cancelAt(p, a.type);
      if (this.finalizes(i)) {
        const r = this.host.temp();
        this.host.emit(`store i32 ${(a.state as i64) | CLOSING}, ptr %frame`);
        const [type, symbol] = [this.resultType(i), this.host.symbol(i)];
        this.host.emit(`${r} = call ${type} ${symbol}(ptr %frame, ptr %cx)`);
        const future = this.host.inst(i).future!;
        this.dropPolled(r, future);
      }
      this.host.emit(`br label %${done}`);
    }
    this.host.startBlock(done);
    if (
      !this.host.release &&
      this.host.inst(i).future !== undefined &&
      this.host.bodyAt(i).budget !== undefined
    )
      this.host.emit("call void @fsh_rt_alloc_budget_drop(ptr %frame)");
    this.host.emit("ret void");
    const line = `define internal void ${this.cancelSymbol(i)}(ptr %frame, ptr %cx) ${this.host.unwinds} {`;
    this.host.out.push(line);
    this.host.out.push("entry:");
    for (const pushed of this.host.allocas) this.host.out.push(pushed);
    for (const pushed of this.host.body) this.host.out.push(pushed);
    this.host.out.push("}");
    this.host.out.push("");
    this.host.takeUp(saved);
  }

  // What a future polls as: a boxed one as a handle giving and throwing what its Promise does.
  boxedShape(
    this: Mut<this>,
    inner: FutureType | HandleType | DynType,
  ): FutureType | HandleType {
    if (this.host.tables.typing.kindOf(inner) !== "dyn")
      return inner as FutureType | HandleType;
    const of = this.host.tables.typing.rec(inner as DynType).of;
    return this.host.tables.typing.handleType(
      this.host.tables.typing.promiseElement(of)!,
      this.host.tables.typing.promiseThrows(of),
    );
  }

  // One poll of the future in slot `at`: the blocks it goes on to, waiting, ready or failed,
  // and, called in those blocks, the value it gave and the error it threw. `e` places a panic.
  pollStep(
    this: Mut<this>,
    inner: FutureType | HandleType | DynType,
    at: string,
    e: Ref<Span>,
  ): {
    waiting: string;
    ready: string;
    failed: string;
    value: (cg: Mut<H>) => string | undefined;
    error: (cg: Mut<H>) => string;
  } {
    const shape = this.boxedShape(inner);
    const [result, tag, waiting, ready, failed] = [
      this.host.temp(),
      this.host.temp(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    const leaf =
      this.host.tables.typing.kindOf(inner) === "future"
        ? this.host.tables.typing.leafOf.get(inner as FutureType)
        : undefined;
    let given: string | undefined = undefined;
    // What is read only once it is ready, as reading it before would read nothing.
    let readied: string | undefined = undefined;
    const site = { start: e.start, end: e.end };
    let reason = "";
    // A joined task's panic reason, when it panicked.
    let why: string | undefined = undefined;
    // The poll result as the runtime gives it: a joined task's is its own, throwing no TaskPanic.
    const handle =
      this.host.tables.typing.kindOf(inner) === "handle"
        ? this.host.tables.typing.rec(inner as HandleType)
        : undefined;
    const polledAs =
      handle !== undefined && handle.joined !== undefined
        ? handle.joined.base
        : shape;
    if (leaf?.method === "next") {
      // An async generator's `next()`: its resume, run where the generator lives.
      const [slot, generator] = [this.host.temp(), this.host.temp()];
      this.host.emit(
        `${slot} = getelementptr ${this.host.llvm(inner)}, ptr ${at}, i32 0, i32 1`,
      );
      this.host.emit(`${generator} = load ptr, ptr ${slot}`);
      const target = this.host.generatorOf.get(leaf.of as GeneratorType)!;
      const line = `call ${this.host.pollType(shape)} ${this.host.symbol(target)}(ptr ${generator}, ptr %cx)`;
      this.transfers().unwinding(line, result);
      this.host.emit(
        `${tag} = extractvalue ${this.host.pollType(shape)} ${result}, 0`,
      );
      this.host.emit(
        `switch i8 ${tag}, label %${waiting} [ i8 1, label %${ready} i8 2, label %${failed} ]`,
      );
    } else if (leaf !== undefined) {
      // A semaphore's, channel's or socket's wait, or a sleep given a signal, polled by the
      // runtime, which wakes the task when it may go on. A send moves its value in, leaving its
      // slot empty.
      const [slot, handle, outcome] = [
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      // The timer task's wait holds nothing but its state.
      if (leaf.method !== "timerNext")
        this.host.emit(
          `${slot} = getelementptr ${this.host.llvm(inner)}, ptr ${at}, i32 0, i32 1`,
        );
      if (leaf.method !== "sleep" && leaf.method !== "timerNext")
        this.host.emit(`${handle} = load ptr, ptr ${slot}`);
      // A socket's poll gives its result through `made`, and on failure the system's reason
      // through `reason`, for the IoError its awaiter is thrown; an abort leaves it null.
      const socket = [
        "bind",
        "connect",
        "accept",
        "read",
        "write",
        "sendTo",
        "receiveFrom",
        "udpConnect",
      ].includes(leaf.method);
      const file = leaf.method === "readFile" || leaf.method === "writeFile";
      if (socket || file) {
        reason = this.host.alloca("[4 x ptr]");
        this.host.emit(`store [4 x ptr] zeroinitializer, ptr ${reason}`);
      }
      // One given a signal joins its waiters first, and stops if it has aborted, leaving the
      // waiters it joined; once done any other way, it leaves the signal's.
      let signal: [string, string] | undefined = undefined;
      if (leaf.signal) {
        const n = this.host.tables.typing.rec(inner as FutureType).frame.length;
        const [at1, sig, flag, aborted, yes, cancel, go] = [
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
          this.host.label(),
          this.host.label(),
        ];
        this.host.emit(
          `${at1} = getelementptr ${this.host.llvm(inner)}, ptr ${at}, i32 0, i32 ${n - 2}`,
        );
        this.host.emit(`${sig} = load ptr, ptr ${at1}`);
        this.host.emit(
          `${flag} = getelementptr ${this.host.llvm(inner)}, ptr ${at}, i32 0, i32 ${n - 1}`,
        );
        this.host.emit(
          `${aborted} = call i32 @fsh_rt_signal_enter(ptr ${sig}, ptr ${flag}, ptr %cx)`,
        );
        this.host.emit(`${yes} = icmp ne i32 ${aborted}, 0`);
        this.host.emit(`br i1 ${yes}, label %${cancel}, label %${go}`);
        this.host.startBlock(cancel);
        if (leaf.method === "acquire")
          this.host.emit(
            `call void @fsh_rt_semaphore_leave(ptr ${handle}, ptr %cx, ptr ${at})`,
          );
        if (leaf.method === "send" || leaf.method === "receive")
          this.host.emit(
            `call void @fsh_rt_channel_leave(ptr ${handle}, ptr %cx, ptr ${at})`,
          );
        if (leaf.method === "sleep")
          this.host.emit(`call void @fsh_rt_sleep_cancel(ptr %cx, ptr ${at})`);
        if (socket)
          this.host.emit(
            `call void @fsh_rt_socket_leave(ptr ${handle}, ptr %cx, ptr ${at}, i32 ${sending(leaf.method)})`,
          );
        this.host.emit(
          `call void @fsh_rt_signal_leave(ptr ${sig}, ptr ${flag}, ptr %cx)`,
        );
        this.host.emit(`br label %${failed}`);
        this.host.startBlock(go);
        signal = [sig, flag];
      }
      if (socket) {
        const made = this.host.alloca(
          leaf.method === "read" || leaf.method === "receiveFrom"
            ? ARRAY
            : "ptr",
        );
        if (leaf.method === "accept")
          this.host.emit(
            `${outcome} = call i32 @fsh_rt_tcp_accept(ptr ${handle}, ptr %cx, ptr ${made}, ptr ${reason})`,
          );
        else if (leaf.method === "sendTo" || leaf.method === "udpConnect") {
          const first = leaf.method === "sendTo" ? 3 : 2;
          const [hostAt, host] = this.host.taskField(inner, at, first as usize);
          const [portAt, port] = this.host.taskField(
            inner,
            at,
            (first + 1) as usize,
          );
          this.host.emit(`${host} = load ptr, ptr ${hostAt}`);
          this.host.emit(`${port} = load i64, ptr ${portAt}`);
          if (leaf.method === "udpConnect")
            this.host.emit(
              `${outcome} = call i32 @fsh_rt_udp_connect(ptr ${handle}, ptr ${host}, i64 ${port}, ptr ${reason})`,
            );
          else {
            const line5 = `${outcome} = call i32 @fsh_rt_udp_send(ptr ${handle}, ptr ${this.host.taskField(inner, at, 2)[0]}, ptr ${host}, i64 ${port}, ptr %cx, ptr ${reason})`;
            this.host.emit(line5);
          }
        } else if (leaf.method === "receiveFrom") {
          // `receive()` gives the bytes alone; `receiveFrom()` the sender's address with them.
          const from = leaf.of === "void";
          const [hostAt, portAt] = [
            this.host.alloca("ptr"),
            this.host.alloca("i64"),
          ];
          this.host.emit(
            `${outcome} = call i32 @fsh_rt_udp_receive(ptr ${handle}, ptr %cx, ptr ${made}, ptr ${from ? hostAt : "null"}, ptr ${portAt}, ptr ${reason})`,
          );
          const bytes = this.host.temp();
          this.host.emit(`${bytes} = load ${ARRAY}, ptr ${made}`);
          given = bytes;
          if (from) {
            const [host, port, withBytes, withHost, withPort] = [
              this.host.temp(),
              this.host.temp(),
              this.host.temp(),
              this.host.temp(),
              this.host.temp(),
            ];
            this.host.emit(`${host} = load ptr, ptr ${hostAt}`);
            this.host.emit(`${port} = load i64, ptr ${portAt}`);
            const gives = this.host.tables.typing.rec(shape)
              .gives as ObjectType;
            this.host.emit(
              `${withBytes} = insertvalue ${this.host.llvm(gives)} undef, ${ARRAY} ${bytes}, ${this.host.tables.typing.fieldPath(gives, "bytes").join(", ")}`,
            );
            this.host.emit(
              `${withHost} = insertvalue ${this.host.llvm(gives)} ${withBytes}, ptr ${host}, ${this.host.tables.typing.fieldPath(gives, "host").join(", ")}`,
            );
            this.host.emit(
              `${withPort} = insertvalue ${this.host.llvm(gives)} ${withHost}, i64 ${port}, ${this.host.tables.typing.fieldPath(gives, "port").join(", ")}`,
            );
            given = withPort;
          }
        } else if (leaf.method === "read") {
          const [maxAt, max] = this.host.taskField(inner, at, 2);
          this.host.emit(`${max} = load i64, ptr ${maxAt}`);
          this.host.emit(
            `${outcome} = call i32 @fsh_rt_tcp_read(ptr ${handle}, i64 ${max}, ptr %cx, ptr ${at}, ptr ${made}, ptr ${reason})`,
          );
        } else if (leaf.method === "write") {
          const [bytesAt] = this.host.taskField(inner, at, 2);
          const [writtenAt] = this.host.taskField(inner, at, 3);
          this.host.emit(
            `${outcome} = call i32 @fsh_rt_tcp_write(ptr ${handle}, ptr ${bytesAt}, ptr ${writtenAt}, ptr %cx, ptr ${at}, ptr ${reason})`,
          );
        } else {
          const first = leaf.method === "bind" ? 1 : 2;
          const [hostAt, host] = this.host.taskField(inner, at, first as usize);
          const [portAt, port] = this.host.taskField(
            inner,
            at,
            (first + 1) as usize,
          );
          this.host.emit(`${host} = load ptr, ptr ${hostAt}`);
          this.host.emit(`${port} = load i64, ptr ${portAt}`);
          if (
            leaf.method === "bind" &&
            leaf.of !== "void" &&
            !onPath(this.host.tables.typing, leaf.of)
          )
            this.host.emit(
              `${outcome} = call i32 @fsh_rt_udp_bind(ptr ${host}, i64 ${port}, ptr ${made}, ptr ${reason})`,
            );
          else if (
            leaf.method === "bind" &&
            onPath(this.host.tables.typing, leaf.of)
          )
            this.host.emit(
              `${outcome} = call i32 @fsh_rt_unix_bind(ptr ${host}, ptr ${made}, ptr ${reason})`,
            );
          else if (leaf.method === "bind")
            this.host.emit(
              `${outcome} = call i32 @fsh_rt_tcp_bind(ptr ${host}, i64 ${port}, ptr ${made}, ptr ${reason})`,
            );
          else if (leaf.of !== "void")
            this.host.emit(
              `${outcome} = call i32 @fsh_rt_unix_connect(ptr ${slot}, ptr ${host}, ptr %cx, ptr ${made}, ptr ${reason})`,
            );
          else
            this.host.emit(
              `${outcome} = call i32 @fsh_rt_tcp_connect(ptr ${slot}, ptr ${host}, i64 ${port}, ptr %cx, ptr ${made}, ptr ${reason})`,
            );
        }
        if (
          !["write", "sendTo", "udpConnect", "receiveFrom"].includes(
            leaf.method,
          )
        ) {
          given = this.host.temp();
          this.host.emit(
            `${given} = load ${leaf.method === "read" ? ARRAY : "ptr"}, ptr ${made}`,
          );
        }
      } else if (file) {
        // A file's job runs on the runtime's blocking pool, its frame the path, a write's bytes,
        // and the job once handed over.
        const reading = leaf.method === "readFile";
        const [made, jobAt] = [this.host.alloca(ARRAY), this.host.temp()];
        this.host.emit(`store ${ARRAY} zeroinitializer, ptr ${made}`);
        this.host.emit(
          `${jobAt} = getelementptr ${this.host.llvm(inner)}, ptr ${at}, i32 0, i32 ${reading ? 2 : 3}`,
        );
        let bytesAt = "null";
        if (!reading) {
          bytesAt = this.host.temp();
          this.host.emit(
            `${bytesAt} = getelementptr ${this.host.llvm(inner)}, ptr ${at}, i32 0, i32 2`,
          );
        }
        this.host.emit(
          `${outcome} = call i32 @fsh_rt_file_poll(ptr ${handle}, ptr ${bytesAt}, ptr ${jobAt}, i32 ${reading ? 0 : 1}, ptr %cx, ptr ${made}, ptr ${reason})`,
        );
        if (reading) {
          given = this.host.temp();
          this.host.emit(`${given} = load ${ARRAY}, ptr ${made}`);
        }
      } else if (leaf.method === "timerNext") {
        // The next timer's callable, or none once the program is done with timers.
        // Ended with nothing, it is ready all the same.
        const [made, raw, dyn, option, got, nothing] = [
          this.host.alloca("[2 x ptr]"),
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
        ];
        this.host.emit(
          `${raw} = call i32 @fsh_rt_timeout_next(ptr %cx, ptr ${made})`,
        );
        this.host.emit(`${dyn} = load ${DYN}, ptr ${made}`);
        this.host.emit(`${got} = icmp eq i32 ${raw}, 1`);
        this.host.emit(`${nothing} = icmp eq i32 ${raw}, 2`);
        const line2 = `${option} = select i1 ${got}, ${this.host.llvm(this.host.tables.typing.rec(shape).gives)} ${this.host.convert(dyn, leaf.of, this.host.tables.typing.rec(shape).gives)}, ${this.host.llvm(this.host.tables.typing.rec(shape).gives)} ${this.host.convert("zeroinitializer", "null", this.host.tables.typing.rec(shape).gives)}`;
        this.host.emit(line2);
        given = option;
        this.host.emit(`${outcome} = select i1 ${nothing}, i32 1, i32 ${raw}`);
      } else if (leaf.method === "jsAwait") {
        // A JS promise: what it settled with, read as its declaration says once it fulfilled,
        // or what it rejected with, for the JsError its awaiter is thrown.
        const [waitingAt, made] = [this.host.temp(), this.host.alloca("ptr")];
        this.host.emit(
          `${waitingAt} = getelementptr ${this.host.llvm(inner)}, ptr ${at}, i32 0, i32 2`,
        );
        this.host.emit(
          `${outcome} = call i32 @fsh_rt_js_await(ptr ${handle}, ptr ${waitingAt}, ptr %cx, ptr ${made})`,
        );
        reason = made;
        readied = made;
      } else if (leaf.method === "sleep") {
        this.host.emit(
          `${outcome} = call i32 @fsh_rt_sleep(ptr ${at}, ptr %cx)`,
        );
      } else if (leaf.method === "acquire") {
        const [permit, made] = [this.host.alloca("ptr"), this.host.temp()];
        const [slotsAt, slots] = this.host.taskField(inner, at, 2);
        this.host.emit(`${slots} = load i64, ptr ${slotsAt}`);
        this.host.emit(
          `${outcome} = call i32 @fsh_rt_semaphore_acquire(ptr ${handle}, i64 ${slots}, ptr %cx, ptr ${permit}, ptr ${at})`,
        );
        this.host.emit(`${made} = load ptr, ptr ${permit}`);
        given = made;
      } else if (leaf.method === "send") {
        const [moving, closed] = [this.host.temp(), this.host.temp()];
        this.host.emit(
          `${moving} = getelementptr ${this.host.llvm(inner)}, ptr ${at}, i32 0, i32 2`,
        );
        this.host.emit(
          `${outcome} = call i32 @fsh_rt_channel_send(ptr ${handle}, ptr ${moving}, ptr %cx, ptr ${at})`,
        );
        this.host.emit(`${closed} = icmp eq i32 ${outcome}, 3`);
        new Lowering(this.host).panicIf(closed, "send on a closed channel", e);
      } else {
        const buffer = this.host.alloca(this.host.llvm(leaf.of));
        this.host.emit(
          `${outcome} = call i32 @fsh_rt_channel_receive(ptr ${handle}, ptr ${buffer}, ptr %cx, ptr ${at})`,
        );
        // What it gives is an Option: the value, or empty once the channel is closed and drained.
        const [got, read] = [this.host.temp(), this.host.temp()];
        this.host.emit(`${got} = icmp eq i32 ${outcome}, 1`);
        this.host.emit(
          `${read} = load ${this.host.llvm(leaf.of)}, ptr ${buffer}`,
        );
        given = new Conversions(this.host).optionWhere(
          got,
          read,
          leaf.of,
          this.host.tables.typing.rec(shape).gives,
        );
      }
      this.host.emit(`${tag} = trunc i32 ${outcome} to i8`);
      if (signal === undefined)
        this.host.emit(
          `switch i8 ${tag}, label %${waiting} [ i8 1, label %${ready} i8 2, label %${ready} i8 5, label %${failed} ]`,
        );
      else {
        const [over, broke] = [this.host.label(), this.host.label()];
        this.host.emit(
          `switch i8 ${tag}, label %${waiting} [ i8 1, label %${over} i8 2, label %${over} i8 5, label %${broke} ]`,
        );
        this.host.startBlock(over);
        this.host.emit(
          `call void @fsh_rt_signal_leave(ptr ${signal[0]}, ptr ${signal[1]}, ptr %cx)`,
        );
        this.host.emit(`br label %${ready}`);
        this.host.startBlock(broke);
        this.host.emit(
          `call void @fsh_rt_signal_leave(ptr ${signal[0]}, ptr ${signal[1]}, ptr %cx)`,
        );
        this.host.emit(`br label %${failed}`);
      }
    } else if (inner === YIELD_NOW) {
      // Pending the first time it is polled, done the next.
      const [state, fresh] = [this.host.temp(), this.host.temp()];
      this.host.emit(`${state} = load i32, ptr ${at}`);
      this.host.emit(`store i32 1, ptr ${at}`);
      this.host.emit(`${fresh} = icmp eq i32 ${state}, 0`);
      this.host.emit(`br i1 ${fresh}, label %${waiting}, label %${ready}`);
    } else if (inner === SLEEP) {
      const done = this.host.temp();
      this.host.emit(`${done} = call i32 @fsh_rt_sleep(ptr ${at}, ptr %cx)`);
      this.host.emit(`${tag} = trunc i32 ${done} to i8`);
      this.host.emit(
        `switch i8 ${tag}, label %${waiting} [ i8 1, label %${ready} ]`,
      );
    } else if (this.host.tables.typing.kindOf(inner) === "handle") {
      // A spawned task: the runtime copies its result out once it is done.
      // Awaited plainly, a task that panicked panics its awaiter; joined, it fails with its reason.
      const base = handle!.joined?.base ?? (inner as HandleType);
      const [buffer, task, outcome] = [
        this.host.alloca(this.host.pollType(base)),
        this.host.temp(),
        this.host.temp(),
      ];
      this.host.emit(`${task} = load ptr, ptr ${at}`);
      if (handle!.joined !== undefined) {
        why = this.host.alloca("ptr");
        this.host.emit(
          `${outcome} = call i32 @fsh_rt_join(ptr ${task}, ptr %cx, ptr ${buffer}, ptr null, ptr ${why})`,
        );
      } else {
        const line4 = `call i32 @fsh_rt_join(ptr ${task}, ptr %cx, ptr ${buffer}, ptr ${this.host.panicAt(e)}, ptr null)`;
        this.transfers().unwinding(line4, outcome);
      }
      this.host.emit(
        `${result} = load ${this.host.pollType(base)}, ptr ${buffer}`,
      );
      this.host.emit(`${tag} = trunc i32 ${outcome} to i8`);
      this.host.emit(
        `switch i8 ${tag}, label %${waiting} [ i8 1, label %${ready} i8 2, label %${failed} i8 3, label %${failed} ]`,
      );
    } else if (this.host.tables.typing.kindOf(inner) === "dyn") {
      // Through its vtable: the slot after drop, copy and clone is the future's own poll.
      const [dyn, data, table, slot, fn] = [
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      this.host.emit(`${dyn} = load ${DYN}, ptr ${at}`);
      this.host.emit(`${data} = extractvalue ${DYN} ${dyn}, 0`);
      this.host.emit(`${table} = extractvalue ${DYN} ${dyn}, 1`);
      this.host.emit(`${slot} = getelementptr ptr, ptr ${table}, i64 3`);
      this.host.emit(`${fn} = load ptr, ptr ${slot}`);
      this.transfers().unwinding(
        `call ${this.host.pollType(shape)} ${fn}(ptr ${data}, ptr %cx)`,
        result,
      );
      this.host.emit(
        `${tag} = extractvalue ${this.host.pollType(shape)} ${result}, 0`,
      );
      const fails =
        this.host.tables.typing.rec(shape).throws !== undefined
          ? ` i8 2, label %${failed}`
          : "";
      this.host.emit(
        `switch i8 ${tag}, label %${waiting} [ i8 1, label %${ready}${fails} ]`,
      );
    } else {
      const combined = this.host.tables.typing.combinedOf.has(
        inner as FutureType,
      );
      const fn = combined
        ? this.combinePoll(inner as FutureType)
        : this.host.tables.typing.groupOf.has(inner as FutureType)
          ? this.groupPoll(inner as FutureType)
          : this.host.symbol(this.host.futureOf.get(inner as FutureType)!);
      this.transfers().unwinding(
        `call ${this.host.pollType(shape)} ${fn}(ptr ${at}, ptr %cx)`,
        result,
        // One of its futures panicked, so the others leave what they wait on, as a race's losers do.
        combined
          ? (cg: Mut<H>) => new Futures(cg).cancelAt(at, inner)
          : undefined,
      );
      this.host.emit(
        `${tag} = extractvalue ${this.host.pollType(shape)} ${result}, 0`,
      );
      this.host.emit(
        `switch i8 ${tag}, label %${waiting} [ i8 1, label %${ready} i8 2, label %${failed} ]`,
      );
    }
    // What the closures below read of the leaf, copied out so each can own its own.
    const method = leaf !== undefined ? leaf.method : "";
    const leafType: Type = leaf !== undefined ? leaf.of : "void";
    const signalled = leaf !== undefined && leaf.signal;
    return {
      waiting,
      ready,
      failed,
      value: (cg: Mut<H>) => {
        let v: string | undefined = given;
        if (readied !== undefined) {
          const box = cg.temp();
          cg.emit(`${box} = load ptr, ptr ${readied}`);
          if (leafType !== "void")
            v = cg.fromJs(
              box,
              leafType,
              "the awaited promise fulfilled with",
              site,
            );
          else cg.emit(`call void @fsh_rt_js_release(ptr ${box})`);
        }
        if (
          cg.tables.typing.rec(shape).gives !== "void" &&
          (method === "" || method === "next")
        ) {
          v = cg.temp();
          cg.emit(`${v} = extractvalue ${cg.pollType(polledAs)} ${result}, 1`);
        }
        return v;
      },
      error: (cg: Mut<H>) => {
        const thrown = cg.tables.typing.rec(shape).throws!;
        let error: string;
        if (method === "jsAwait") {
          error = cg.jsError(reason!, thrown as ClassType);
        } else if (method !== "" && reason !== "" && !signalled) {
          error = cg.ioError(reason, thrown as ClassType);
        } else if (method !== "" && reason !== "") {
          // Given a signal, it throws either: an AbortError when it was aborted, leaving no reason.
          const members = cg.tables.typing.rec(thrown as UnionType).members;
          const [io, aborted] = [
            members.find(
              (m) => cg.tables.typing.rec(m as ClassType).name === "IoError",
            )! as ClassType,
            members.find(
              (m) => cg.tables.typing.rec(m as ClassType).name === "AbortError",
            )! as ClassType,
          ];
          const [text, none, ioAt, abortAt, join, made] = [
            cg.temp(),
            cg.temp(),
            cg.label(),
            cg.label(),
            cg.label(),
            cg.temp(),
          ];
          cg.emit(`${text} = load ptr, ptr ${reason}`);
          cg.emit(`${none} = icmp eq ptr ${text}, null`);
          cg.emit(`br i1 ${none}, label %${abortAt}, label %${ioAt}`);
          cg.startBlock(ioAt);
          const ioError2 = cg.ioError(reason, io);
          const asIo = cg.convert(ioError2, io, thrown);
          const fromIo = cg.block;
          cg.emit(`br label %${join}`);
          cg.startBlock(abortAt);
          const abortError2 = cg.abortError(aborted);
          const asAbort = cg.convert(abortError2, aborted, thrown);
          const fromAbort = cg.block;
          cg.emit(`br label %${join}`);
          cg.startBlock(join);
          cg.emit(
            `${made} = phi ${cg.llvm(thrown)} [ ${asIo}, %${fromIo} ], [ ${asAbort}, %${fromAbort} ]`,
          );
          error = made;
        } else if (method !== "" && method !== "next")
          error = cg.abortError(thrown);
        else if (why !== undefined && why !== "")
          error = new Futures(cg).joinError(
            why,
            tag,
            result,
            cg.tables.typing.rec(inner as HandleType).joined!,
            thrown,
          );
        else {
          error = cg.temp();
          cg.emit(`${error} = extractvalue ${cg.pollType(shape)} ${result}, 2`);
        }
        return error;
      },
    };
  }

  // What a joined task's await throws: a TaskPanic holding the reason it panicked with, when its
  // outcome `tag` is 3, or else the error it threw itself.
  joinError(
    this: Mut<this>,
    why: string,
    tag: string,
    result: string,
    joined: Ref<{ base: HandleType; panic: Type }>,
    thrown: Type,
  ): string {
    const base = joined.base;
    const panicked = joined.panic as ClassType;
    const make = (cg: Mut<H>) => {
      const reason = cg.temp();
      cg.emit(`${reason} = load ptr, ptr ${why}`);
      const made = cg.errorStruct(panicked, "TaskPanic", reason);
      return cg.convert(made, panicked, thrown);
    };
    if (this.host.tables.typing.rec(base).throws === undefined)
      return make(this.host);
    const [isPanic, onPanic, onThrow, join, made] = [
      this.host.temp(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.temp(),
    ];
    this.host.emit(`${isPanic} = icmp eq i8 ${tag}, 3`);
    this.host.emit(`br i1 ${isPanic}, label %${onPanic}, label %${onThrow}`);
    this.host.startBlock(onPanic);
    const asPanic = make(this.host);
    const fromPanic = this.host.block;
    this.host.emit(`br label %${join}`);
    this.host.startBlock(onThrow);
    const own = this.host.temp();
    this.host.emit(
      `${own} = extractvalue ${this.host.pollType(base)} ${result}, 2`,
    );
    const asOwn = this.host.convert(
      own,
      this.host.tables.typing.rec(base).throws!,
      thrown,
    );
    const fromOwn = this.host.block;
    this.host.emit(`br label %${join}`);
    this.host.startBlock(join);
    this.host.emit(
      `${made} = phi ${this.host.llvm(thrown)} [ ${asPanic}, %${fromPanic} ], [ ${asOwn}, %${fromOwn} ]`,
    );
    return made;
  }

  // The state a StateRouter is given in `fishc dev`'s handlers: the one the host kept under the
  // state's shape from an earlier load, when there is one, else the one given, a copy of which the
  // host keeps for the next load. Each load is a library of its own, so a kept value's code stays
  // loaded; `fishc dev` restarts the host when a shape, read from the IR's `fsh.devstate` lines,
  // changes, so no load reads a block laid out for another.
  devKept(this: Mut<this>, e: Ref<Extract<Expr, { kind: "call" }>>): string {
    const type = this.host.typeAt(e)!;
    const ty = this.host.llvm(type);
    const shape = this.devShape(type, new Set<string>());
    this.host.globals.push(`; fsh.devstate ${shape}`);
    const key = this.host.cString(shape);
    const given = this.transfers().owned(e.args[0]!);
    const [slot, none, fresh, kept, done] = [
      this.host.temp(),
      this.host.temp(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`${slot} = call ptr @fishdev_state(ptr ${key})`);
    this.host.emit(`${none} = icmp eq ptr ${slot}, null`);
    this.host.emit(`br i1 ${none}, label %${fresh}, label %${kept}`);
    this.host.startBlock(fresh);
    const copy = this.host.copied(given, type);
    const block = this.host.temp();
    this.host.emit(
      `${block} = call ptr @fsh_rt_alloc(i64 ${this.host.sizeOf(ty)})`,
    );
    this.host.emit(`store ${ty} ${copy}, ptr ${block}`);
    this.host.emit(`call void @fishdev_keep(ptr ${key}, ptr ${block})`);
    const freshEnd = this.host.block;
    this.host.emit(`br label %${done}`);
    this.host.startBlock(kept);
    this.host.dispose(given, type);
    const held = this.host.temp();
    this.host.emit(`${held} = load ${ty}, ptr ${slot}`);
    const ours = this.host.copied(held, type);
    const keptEnd = this.host.block;
    this.host.emit(`br label %${done}`);
    this.host.startBlock(done);
    const result = this.host.temp();
    this.host.emit(
      `${result} = phi ${ty} [ ${given}, %${freshEnd} ], [ ${ours}, %${keptEnd} ]`,
    );
    return result;
  }

  // A type written out with everything it holds, so two loads agree on a shape only when they lay
  // it out alike.
  devShape(this: Mut<this>, t: Type, seen: Mut<Set<string>>): string {
    const shown = this.host.tables.typing.show(t);
    if (typeof t === "string" || seen.has(shown)) return shown;
    seen.add(shown);
    const r = this.host.recOf(t);
    let inner: Type[] = [];
    let names: string[] = [];
    if (r?.kind === "class") {
      if (r.base !== undefined) {
        names.push("extends");
        inner.push(r.base);
      }
      for (const f of r.fields) {
        names.push(f.name);
        inner.push(f.type);
      }
    } else if (r?.kind === "object") {
      for (const f of r.fields) {
        names.push(f.name);
        inner.push(f.type);
      }
    } else if (r?.kind === "array") inner.push(r.element);
    else if (r?.kind === "fixed") inner.push(r.element);
    else if (r?.kind === "map") {
      inner.push(r.key);
      inner.push(r.value);
    } else if (r?.kind === "interior") inner.push(r.of);
    else if (r?.kind === "shared") inner.push(r.of);
    else if (r?.kind === "block") inner.push(r.of);
    else if (r?.kind === "recursive") inner.push(r.of);
    else if (r?.kind === "union") for (const m of r.members) inner.push(m);
    else if (r?.kind === "ref") inner.push(r.to);
    else if (r?.kind === "pointer") inner.push(r.to);
    else if (r?.kind === "brand") inner.push(r.base);
    if (inner.length === 0) return shown;
    let parts: string[] = [];
    for (let i: usize = 0; i < inner.length; i++) {
      const held = this.devShape(inner[i]!, seen);
      parts.push(i < names.length ? `${names[i]!}: ${held}` : held);
    }
    return `${shown} { ${parts.join(", ")} }`;
  }

  // The C entry point. An error escaping Fish's `main` is printed to stderr, exiting with 1.
  // A C function under an export's name, calling it. A panic can't unwind into C, so one that
  // reaches here aborts, its message already printed. A C-like enum crosses as C's `int`, turned
  // into its member here, and a value no member has aborts. An export taking or giving a `@c`
  // struct is defined in C, as `fsh_cexport_<name>` passing structs by pointer, since how a
  // struct is passed by value is the target's C ABI, which clang knows and LLVM IR leaves to it.
  exported(this: Mut<this>, i: InstanceId): string[] {
    const name = this.host.bodyAt(i).name;
    const types = this.host
      .bodyAt(i)
      .params.map((p) => this.host.loc(this.host.inst(i).locals.get(p)!).type);
    const returns = this.host.inst(i).returns;
    const viaC =
      cStructOf(this.host.tables.typing, returns) ||
      types.some((t) => cStructOf(this.host.tables.typing, t));
    const outward = viaC && cStructOf(this.host.tables.typing, returns);
    let head: string[] = outward ? ["ptr %out"] : [];
    let lines: string[] = ["entry:"];
    let args: string[] = [];
    for (let n: usize = 0; n < types.length; n++) {
      const t = types[n]!;
      const members = cEnumMembers(this.host.tables.typing, t);
      if (viaC && cStructOf(this.host.tables.typing, t)) {
        head.push(`ptr %a${n}`);
        lines.push(`  %v${n} = load ${this.host.llvm(t)}, ptr %a${n}`);
        args.push(`${this.host.llvm(t)} %v${n}`);
      } else if (members !== undefined) {
        head.push(`i32 %a${n}`);
        let tag = "-1";
        for (let k: usize = 0; k < members.length; k++) {
          lines.push(
            `  %v${n}.is${k} = icmp eq i32 %a${n}, ${enumValue(this.host.tables.typing, members[k]!)}`,
          );
          lines.push(
            `  %v${n}.tag${k} = select i1 %v${n}.is${k}, i32 ${k}, i32 ${tag}`,
          );
          tag = `%v${n}.tag${k}`;
        }
        for (const l of [
          `  %v${n}.known = icmp sge i32 ${tag}, 0`,
          `  br i1 %v${n}.known, label %in${n}, label %bad`,
          `in${n}:`,
        ])
          lines.push(l);
        lines.push(
          `  %v${n} = insertvalue ${this.host.llvm(t)} zeroinitializer, i32 ${tag}, 0`,
        );
        args.push(`${this.host.llvm(t)} %v${n}`);
      } else {
        head.push(`${crossing(this.host.tables.typing, t)} %a${n}`);
        args.push(`${this.host.llvm(t)} %a${n}`);
      }
    }
    // A library's panics all unwind, the runtime's default, whichever way the build chose: the
    // abort happens here, before C sees the unwind.
    lines.push(
      `  ${returns === "void" ? "" : "%r = "}invoke ${returnOf(this.host.tables.typing, returns)} ${this.host.valueSymbol(i)}(${args.join(", ")}) to label %ok unwind label %pad`,
    );
    lines.push("ok:");
    const given = cEnumMembers(this.host.tables.typing, returns);
    let gives = crossed(this.host.tables.typing, returns);
    if (returns === "void") lines.push("  ret void");
    else if (outward) {
      gives = "void";
      lines.push(`  store ${this.host.llvm(returns)} %r, ptr %out`);
      lines.push("  ret void");
    } else if (given !== undefined) {
      gives = "i32";
      lines.push(`  %tag = extractvalue ${this.host.llvm(returns)} %r, 0`);
      let value = enumValue(this.host.tables.typing, given[0]!);
      for (let k: usize = 1; k < given.length; k++) {
        lines.push(`  %is${k} = icmp eq i32 %tag, ${k}`);
        lines.push(
          `  %value${k} = select i1 %is${k}, i32 ${enumValue(this.host.tables.typing, given[k]!)}, i32 ${value}`,
        );
        value = `%value${k}`;
      }
      lines.push(`  ret i32 ${value}`);
    } else lines.push(`  ret ${this.host.llvm(returns)} %r`);
    const panicCall =
      this.host.exportPanicHook !== undefined
        ? `  call void @"${this.host.exportPanicHook!}"()`
        : "  call void @abort()";
    for (const l of [
      "pad:",
      "  %caught = landingpad { ptr, i32 } cleanup",
      panicCall,
      "  unreachable",
    ])
      lines.push(l);
    if (
      types.some((t) => cEnumMembers(this.host.tables.typing, t) !== undefined)
    )
      for (const l of ["bad:", panicCall, "  unreachable"])
        lines.push(l);
    const weak = this.host.bodyAt(i).weak === true;
    if (viaC) this.exportShim(name, types, returns, weak);
    const linkage = weak ? "weak " : "";
    return [
      `define ${linkage}${gives} @"${viaC ? `fsh_cexport_${name}` : quoted(name)}"(${head.join(", ")}) ${UNWINDS} {`,
      ...lines,
      "}",
      "",
    ];
  }

  // A C-like enum crosses to C as its `int`.
  exportCType(this: Mut<this>, t: Type): string {
    return cEnumMembers(this.host.tables.typing, t) !== undefined
      ? "int32_t"
      : this.transfers().cType(t);
  }

  // The C defining an export that takes or gives a `@c` struct, calling `fsh_cexport_<name>`.
  exportShim(
    this: Mut<this>,
    name: string,
    types: Ref<Type[]>,
    returns: Type,
    weak: boolean,
  ): void {
    const outward = cStructOf(this.host.tables.typing, returns);
    const ret = returns === "void" ? "void" : this.exportCType(returns);
    let taken: string[] = outward ? [`${ret}* out`] : [];
    let params: string[] = [];
    let passed: string[] = outward ? ["&out"] : [];
    for (let n: usize = 0; n < types.length; n++) {
      const struct = cStructOf(this.host.tables.typing, types[n]!);
      const spelled = this.exportCType(types[n]!);
      taken.push(`${spelled}${struct ? "*" : ""} a${n}`);
      params.push(`${spelled} a${n}`);
      passed.push(`${struct ? "&" : ""}a${n}`);
    }
    const call = `fsh_cexport_${name}(${passed.join(", ")});`;
    const body = outward
      ? `${ret} out; ${call} return out;`
      : returns === "void"
        ? call
        : `return ${call}`;
    const weakAttr = weak ? "__attribute__((weak)) " : "";
    this.host.cShims.set(`fsh_cexport_${name}`, [
      `${outward ? "void" : ret} fsh_cexport_${name}(${taken.length === 0 ? "void" : taken.join(", ")});`,
      `${weakAttr}${ret} ${name}(${params.length === 0 ? "void" : params.join(", ")}) { ${body} }`,
    ]);
  }
}
