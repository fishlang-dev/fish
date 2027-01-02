import assert from "std:assert";
import { type InstanceId } from "./arenas.fsh";
import { STD_BASE } from "./std.fsh";
import { stdModuleAt } from "./program.fsh";
import { crossed as rustCrossing, rustClassOf } from "./rust.fsh";
import { catalogued } from "./diag.fsh";
import type { Expr, Span, Stmt } from "./parser.fsh";
import { Lowering } from "./arithmetic.fsh";
import { ARRAY, Conversions } from "./layout.fsh";
import { nullPointerMember } from "./sizes.fsh";
import { made } from "./match.fsh";
import {
  idOf,
  type FixedRecord,
  copyField,
  type FixedType,
  type DynType,
  type Field,
  readsFrom,
  redundantBang,
  bare,
  type ClassType,
  type ObjectType,
  type UnionType,
  type VariantType,
  integerInfo,
  type Integer,
  type BrandType,
  refinementWants,
  type Type,
} from "./typing.fsh";
import {
  DTRACE_REFERENCES,
  dtraceSymbols,
  probeKind,
  semaphore,
  stapsdtCall,
} from "./probes.fsh";
import {
  crossesBlock,
  innerOf,
  keepsAll,
  keepsPart,
  opened,
  unboxes,
  wrapped,
} from "./places.fsh";
import { isDyn } from "./context.fsh";
import {
  C_TYPES,
  type CodegenHost,
  UNWINDING,
  Hooks,
  type Kept,
  Pad,
  RustGiven,
  cStructOf,
  consumeChild,
  crossed,
  crossing,
  declared,
  exprKey,
  rustGiven,
  shimGives,
  shimmed,
  typeOwner,
  unwrappedConsume,
} from "./emit.fsh";

// Whether a place is a variable or a field below one, which nothing runs to find.
function plainPath(given: Ref<Expr>): boolean {
  const e = bare(given);
  if (e.kind === "member") return plainPath(e.object);
  return e.kind === "ident" || e.kind === "this";
}

// Ownership as emitted: what a value hands over or keeps, copies into places, moves out of
// temporaries, drops, and Rust shims.
export class Transfers<H extends CodegenHost> {
  host: Mut<H>;

  constructor(host: Mut<H>) {
    this.host = host;
  }

  // Emits a call that may panic, assigning its result to `result` when given. Unwinding, with
  // anything live here, it is an invoke whose landing pad drops the statement's values and every
  // scope's variables, runs `cleanup` for what the call itself held, and lets the unwind go on.
  // Variables not yet set, or already dropped, are empty, so dropping every scope is safe.
  unwinding(
    this: Mut<this>,
    call: string,
    result?: string,
    cleanup?: (cg: Mut<H>) => void,
  ) {
    const hooks = new Hooks<H>(cleanup, undefined);
    this.unwindingWith(call, result, hooks);
  }

  // A call that may panic, run with `hooks` in its landing pad.
  unwindingWith(
    this: Mut<this>,
    call: string,
    result: string | undefined,
    hooks: Ref<Hooks<H>>,
  ) {
    const assign = result !== undefined && result !== "" ? `${result} = ` : "";
    const live =
      this.host.pending.some((p) => this.host.needsDrop(p.type)) ||
      this.host.scopes.some((s) => s.held.length > 0);
    if (
      this.host.panic === "abort" ||
      (!live && hooks.after === undefined && hooks.unwound === undefined)
    ) {
      this.host.emit(assign + call);
      return;
    }
    // A landing pad reads the statement's values back from slots: at -O0 on AArch64, LLVM loses
    // the second register of a two-register value carried into one. Each call stores them
    // again, since a value may reach it along a path no earlier store was on.
    let held: Kept[] = [];
    for (let i: usize = 0; i < this.host.pending.length; i++) {
      const type = this.host.pending[i]!.type;
      if (!this.host.needsDrop(type)) continue;
      if (this.host.pending[i]!.slot === undefined) {
        const slot = this.host.alloca(this.host.llvm(type));
        this.host.pending[i]!.slot = slot;
      }
      if (this.host.pending[i]!.home !== true)
        this.host.emit(
          `store ${this.host.llvm(type)} ${this.host.pending[i]!.v}, ptr ${this.host.pending[i]!.slot!}`,
        );
      held.push({ slot: this.host.pending[i]!.slot!, type, at: i });
    }
    const [ok, pad, caught] = [
      this.host.label(),
      this.host.label(),
      this.host.temp(),
    ];
    this.host.emit(
      `${assign}invoke ${call.slice("call ".length as i64)} to label %${ok} unwind label %${pad}`,
    );
    this.host.startBlock(pad);
    this.host.emit(`${caught} = landingpad { ptr, i32 } cleanup`);
    // Inside `drop` every pad does the same, since what is dropped is emptied first: they share one.
    if (
      this.host.padSharing &&
      hooks.after === undefined &&
      hooks.unwound === undefined
    ) {
      if (this.host.sharedPad === "") this.host.sharedPad = this.host.label();
      this.host.sharedFrom.push(`[ ${caught}, %${pad} ]`);
      this.host.emit(`br label %${this.host.sharedPad}`);
      this.host.startBlock(ok);
      return;
    }
    // A pad with nothing of its own to run shares the cleanup of every other with the same values
    // live, whose work is the same: it reads them all from their slots.
    if (
      !this.host.padding &&
      hooks.after === undefined &&
      hooks.unwound === undefined
    ) {
      const key = this.host.liveKey(held);
      const found = this.host.pads.get(key);
      const fresh = found === undefined;
      const shared: Pad = found ?? {
        label: this.host.label(),
        caught: this.host.alloca("{ ptr, i32 }"),
      };
      this.host.emit(`store { ptr, i32 } ${caught}, ptr ${shared.caught}`);
      this.host.emit(`br label %${shared.label}`);
      if (fresh) {
        this.host.pads.set(key, { label: shared.label, caught: shared.caught });
        this.host.startBlock(shared.label);
        const again = this.host.temp();
        this.host.emit(`${again} = load { ptr, i32 }, ptr ${shared.caught}`);
        this.cleanup(again, held, hooks);
      }
      this.host.startBlock(ok);
      return;
    }
    this.cleanup(caught, held, hooks);
    this.host.startBlock(ok);
  }

  // Notes that the innermost scope's own value is made, from what is pending now if anything.
  olderThanScope(this: Mut<this>): void {
    this.host.scopes[this.host.scopes.length - 1]!.behind =
      this.host.pending.length;
  }

  // Drops what an unwind leaves, newest first: what the scopes from `depth` inward own and, by
  // `release`, which is given their range, the values pending from `kept` on.
  unwound(
    this: Mut<this>,
    depth: usize,
    kept: usize,
    release: (cg: Mut<H>, from: usize, to: usize) => void,
  ): void {
    let older: usize[] = [];
    for (const scope of this.host.scopes)
      older.push(scope.behind ?? older.at(-1) ?? 0);
    let end = this.host.scopes.length;
    let top = this.host.pending.length;
    for (let i = end; i > depth; i--) {
      const from = Math.max(kept, older[i - 1]!);
      if (from >= top) continue;
      this.drop(i, end);
      end = i;
      release(this.host, from, top);
      top = from;
    }
    this.drop(depth, end);
    if (top > kept) release(this.host, kept, top);
  }

  // A landing pad's work once it has caught the unwind: `hooks`, the statement's values `held`
  // in their slots and every scope's variables, newest first, then the unwind goes on.
  cleanup(
    this: Mut<this>,
    caught: string,
    held: Ref<Kept[]>,
    hooks: Ref<Hooks<H>>,
  ): void {
    const { padding, leavingNow } = this.host;
    this.host.padding = true;
    this.host.leavingNow = true;
    const machine = this.host.aside ? undefined : this.host.resuming?.type;
    const framed =
      machine !== undefined &&
      this.host.tables.typing.movingFrame(machine) &&
      this.host.moveOnly(machine);
    if (framed) this.host.emit(`store i32 ${UNWINDING}, ptr %state`);
    let thrown = caught;
    let kept = "";
    if (hooks.after !== undefined || hooks.unwound !== undefined) {
      // A cancel run here may catch a panic of its own, and a pad loses half of a pair carried in.
      kept = this.host.alloca("{ ptr, i32 }");
      this.host.emit(`store { ptr, i32 } ${caught}, ptr ${kept}`);
      // At -O0 on AArch64, LLVM reads a function's second argument in a pad from the register the
      // unwinder wrote over; in a block after it, from the stack.
      const work = this.host.label();
      this.host.emit(`br label %${work}`);
      this.host.startBlock(work);
    }
    hooks.after?.(this.host);
    hooks.unwound?.(this.host);
    this.unwound(0, 0, (cg, from, to) => {
      for (let i = held.length; i > 0; i--) {
        const { slot, type, at } = held[i - 1]!.clone();
        if (at < from || at >= to || cg.cleared(slot, type)) continue;
        const v = cg.temp();
        cg.emit(`${v} = load ${cg.llvm(type)}, ptr ${slot}`);
        cg.dispose(v, type);
      }
    });
    if (framed) this.host.emit(`store i32 -1, ptr %state`);
    this.host.padding = padding;
    this.host.leavingNow = leavingNow;
    if (kept !== "") {
      thrown = this.host.temp();
      this.host.emit(`${thrown} = load { ptr, i32 }, ptr ${kept}`);
    }
    this.host.emit(`resume { ptr, i32 } ${thrown}`);
  }

  // What `as`, `satisfies` and `unsafe` wrappers that convert nothing wrap.
  unwrapped<A extends Lifetime>(
    this: Mut<this>,
    eGiven: Ref<Expr, A>,
  ): Ref<Expr, A> {
    let e: Ref<Expr, A> = eGiven;
    while (this.host.places().wraps(e)) e = innerOf(e);
    return e;
  }

  // An expression's value for a place to own: one it made, the value of a place it moves out
  // of, which is left empty, or else a copy holding another reference to what it owns. A
  // conversion that leaves part of a value behind copies the part it keeps.
  owned(this: Mut<this>, e: Ref<Expr>): string {
    this.host.began(e);
    // A wrapper converting nothing, and a `!` the types made redundant, owns what its operand
    // would: a move, a fresh value or a copy.
    const handed = this.host.places().handedOver(e);
    if (handed.id !== e.id) {
      const v = this.owned(handed);
      this.checkAlong(e, handed.id, v);
      return v;
    }
    // An assignment's value that is never copied is taken out of the place it was stored in, whole.
    const met = this.host.coercionAt(e);
    if (met !== undefined && this.host.moveOnly(this.host.typeAt(e)!)) {
      const type = this.host.typeAt(e)!;
      if (
        this.assignedTo(e) !== undefined &&
        !this.host.isRef(met) &&
        !this.convertsWhole(e, type, met)
      ) {
        this.host.deferred(
          catalogued(
            "E0801",
            "transfers.assignedConverted",
            [this.host.tables.typing.show(met)],
            e.start,
            e.end,
          ),
        );
        return "zeroinitializer";
      }
    }
    // A wrapper converted where it stands owns its operand, then a move-only one converted as the
    // wrapper is when the conversion keeps all of it.
    if (this.host.places().givesOperand(e)) {
      const to = this.host.coercionAt(e)!;
      const type = this.host.typeAt(e)!;
      if (this.host.moveOnly(type) && this.convertsWhole(e, type, to)) {
        const inner = this.owned(readsFrom(e));
        return this.host.convert(inner, type, to);
      }
    }
    // A shared callback has no slot to empty: its closure stays the caller's to drop.
    if (this.host.pairOf(e) !== undefined) return this.host.value(e, false);
    const to = this.host.coercionAt(e);
    if (to !== undefined && this.partOfMember(e, this.host.typeAt(e)!, to))
      return "zeroinitializer";
    // Nothing only moved is copied out of a reference.
    if (
      to !== undefined &&
      !this.host.isRef(to) &&
      this.host.isRef(this.host.typeAt(e)!) &&
      this.host.moveOnly(to) &&
      this.host.moveOnly(this.host.referent(this.host.typeAt(e)!))
    ) {
      this.host.deferred(
        catalogued("E0202", "expr.moveOutOfReference", [], e.start, e.end),
      );
      return "zeroinitializer";
    }
    // A value boxed into a Dyn: the block takes it, moved out of its place or made for it, or
    // else a copy of it. One boxed into a union's Dyn then goes into the union.
    // So is a stored callable held in one that throws more.
    const dyn =
      this.host.tree().boxedMemberOf(e.id) ??
      (to !== undefined &&
      isDyn(this.host.tables.typing, to) &&
      !this.host.unwraps(e)
        ? to
        : undefined);
    const given = this.host.typeAt(e);
    if (to !== undefined && this.rebuilds(given!, to))
      return this.host.value(e, true);
    if (
      to !== undefined &&
      dyn !== undefined &&
      (!isDyn(this.host.tables.typing, given!) || this.host.relays(given!, dyn))
    ) {
      const type = this.host.typeAt(e)!;
      let v = this.host.known.get(e) ?? this.host.evaluate(e);
      if (this.movesOut(e, e)) {
        const chosen = e.kind === "member" ? this.host.stored(e) : type;
        const line = `store ${this.host.llvm(chosen)} zeroinitializer, ptr ${this.host.address(e, true)}`;
        this.host.emit(line);
      } else if (!this.host.fresh(e)) v = this.host.copied(v, type);
      if (to === dyn) {
        return this.host.box(v, type, dyn);
      }
      const box2 = this.host.box(v, type, dyn);
      return this.host.convert(box2, dyn, to);
    }
    // A value read out of a recursive type's block, when it is given up, leaves the block to be
    // freed.
    if (
      to !== undefined &&
      !this.host.isRef(to) &&
      this.givesUpBlocks(this.host.typeAt(e)!, to)
    ) {
      const type = this.host.typeAt(e)!;
      const taken = this.host.fresh(e)
        ? undefined
        : this.takenFromTemporary(e, bare(e), true);
      const v = taken ?? this.host.known.get(e) ?? this.host.evaluate(e);
      const site = { start: e.start, end: e.end };
      if (taken !== undefined || this.host.fresh(e))
        return this.outOfBlocks(v, type, to, site);
      if (this.movesOut(e, e)) {
        // Emptied first, as a disposer run on what is left may panic.
        const placeType2 = this.placeType(e);
        const line2 = `store ${this.host.llvm(placeType2)} zeroinitializer, ptr ${this.host.address(e, true)}`;
        this.host.emit(line2);
        return this.outOfBlocks(v, type, to, site);
      }
      if (this.host.moveOnly(type) && this.emptied(bare(e), type))
        return this.outOfBlocks(v, type, to, site);
      const read = this.host.convert(v, type, to);
      return this.host.copied(read, to);
    }
    // A value moving into a recursive type's block is taken, or copied, first.
    if (to !== undefined && this.host.boxes(given!, to)) {
      const type = this.host.typeAt(e)!;
      let v = this.host.known.get(e) ?? this.host.evaluate(e);
      const whole = this.keepsAll(type, to);
      // One keeping only some of it, which can't give up the rest field by field, copies what it
      // keeps, and the value is released whole where it is.
      if (
        !whole &&
        !this.givesUp(type, to) &&
        !this.host.moveOnly(type) &&
        this.canCopyInto(type, to, new Set<string>())
      ) {
        if (this.host.fresh(e) && !this.host.known.has(e))
          this.host.pending.push({ v, type });
        return this.copyInto(v, type, to);
      }
      if (this.movesOut(e, e)) this.take(e);
      else if (!this.host.fresh(e)) v = this.host.copied(v, type);
      const out = this.host.convert(v, type, to);
      if (!whole && this.givesUp(type, to)) this.giveUpRest(v, type, to);
      return out;
    }
    const whole = to === undefined || this.keepsAll(this.host.typeAt(e)!, to);
    // A Rust handle is never copied: one made here, or moved out of its place, is taken whole.
    // So is an instance with a disposer, unless the conversion leaves it behind: then what it
    // keeps is a copy, and the instance is dropped whole where it is.
    const get2 = this.host.typeAt(e)!;
    const rust = this.host.moveOnly(get2) && (whole || this.host.moveOnly(to!));
    if ((whole || rust) && this.host.fresh(e)) return this.host.value(e, true);
    const fromType = this.host.referent(get2);
    if (
      !rust &&
      !this.host.needsDrop(fromType) &&
      this.host.moveOnly(this.host.valueType(e))
    )
      return this.host.value(e, false);
    // A value owning nothing meets a recursive type's blocks only as the blocks just made for it.
    if (
      to !== undefined &&
      !this.host.needsDrop(fromType) &&
      this.host.tables.typing.holdsPart(
        to,
        (t) => this.host.kindOf(t) === "recursive",
      )
    )
      return this.host.value(e, true);
    // An unconsumed copyable value widened or projected into a move-only type (such as `string`
    // into `Res | string`, `Plain` into closed `unknown`, or `{ a: string; extra: string }` into
    // `{ a: string; r?: Res } | Res`) is copied via `copyInto` at its non-move-only source parts
    // rather than calling `copied` on the move-only target. So is one keeping only some of its parts
    // in blocks: those the conversion made would be left behind by a copy of it.
    if (
      to !== undefined &&
      !this.host.isRef(to) &&
      ((!this.host.moveOnly(fromType) && this.host.moveOnly(to)) ||
        this.copiesBlocks(whole, fromType, to)) &&
      !((whole || rust) && this.movesOut(e, e))
    ) {
      let raw = this.host.known.get(e) ?? this.host.evaluate(e);
      if (get2 === "never") return "undef";
      if (this.host.fresh(e) && !this.host.known.has(e))
        this.host.pending.push({ v: raw, type: get2 });
      if (this.host.isRef(get2)) {
        const loaded = this.host.temp();
        this.host.emit(
          `${loaded} = load ${this.host.llvm(fromType)}, ptr ${raw}`,
        );
        raw = loaded;
      }
      return e.kind === "string"
        ? this.host.convert(raw, fromType, to)
        : this.copyInto(raw, fromType, to);
    }
    const at = bare(e);
    if (whole && rust) {
      const taken = this.takenFromTemporary(e, at, false);
      if (taken !== undefined) return taken;
    }
    // A move-only value moved into a type keeping only some of its fields gives up the rest.
    if (!whole && rust && this.givesUp(get2, to!)) {
      let raw = this.takenFromTemporary(e, at, true);
      // The place left empty is the one `e` is, or the one its `!` or narrowing `as` reads.
      const from = this.movedPlace(at);
      if (raw === undefined && from !== undefined && this.canEmpty(from)) {
        raw = this.host.known.get(e) ?? this.host.evaluate(e);
        if (this.emptiable(from)) this.take(from, get2);
        else this.emptied(from, get2);
      }
      if (raw !== undefined) {
        const out = this.host.convert(raw, get2, to!);
        this.giveUpRest(raw, get2, to!);
        return out;
      }
    }
    const valueType = this.host.valueType(e);
    const willCopy =
      !rust &&
      !((whole || rust) && this.movesOut(e, at)) &&
      e.kind !== "string" &&
      !this.host.isRef(valueType) &&
      this.host.tables.typing.optionRef(valueType) === undefined;
    if (willCopy && this.host.keeping === undefined && !this.host.known.has(e))
      this.host.looksAt(e, true);
    const v = this.host.value(e, false);
    // A move through a redundant `!` is recorded on its operand, the place it reads.
    if ((whole || rust) && this.movesOut(e, at)) {
      this.take(at);
      return v;
    }
    // A move-only value moved out of a variable, or out of the place `!` or a narrowing `as`
    // reads once its tag is checked, leaves the whole place empty.
    if (rust) {
      if (at.kind === "nonNull" && this.emptied(at.expr, get2)) return v;
      if (
        at.kind === "as" &&
        this.host.narrowsUnion(at) &&
        this.emptied(at.expr, get2)
      )
        return v;
      if (this.emptied(at, get2)) return v;
      // One held by a value read as a type with fewer fields, or as a union whose members keep it
      // apart, has no place found for it.
      if (at.kind === "member") {
        const holder = this.host.referent(this.host.typeAt(at.object)!);
        const whole = this.host.tables.typing.unfold(holder);
        if (
          this.host.tree().consumes(at.id) ||
          this.host.kindOf(whole) === "union"
        ) {
          this.host.deferred(
            catalogued(
              "E0801",
              this.host.kindOf(whole) === "union"
                ? "transfers.movedFromUnion"
                : "transfers.movedFromFewerFields",
              [at.name],
              e.start,
              e.end,
            ),
          );
          return v;
        }
      }
    }
    return e.kind === "string"
      ? v
      : this.host.copied(v, this.host.valueType(e));
  }

  // Checks an owned `v` against each refinement an `as` between `e` and the operand `handed` gives
  // it, the innermost first.
  private checkAlong(
    this: Mut<this>,
    e: Ref<Expr>,
    handed: usize,
    v: string,
  ): void {
    if (e.id === handed) return;
    this.checkAlong(readsFrom(e), handed, v);
    const refined = this.refinedAt(e);
    if (refined !== undefined) this.checkRefined(e, refined, v, true);
  }

  // Whether an `as` between `e` and the operand `handed` checks a refinement as the program runs.
  checksAlong(this: Mut<this>, e: Ref<Expr>, handed: usize): boolean {
    if (e.id === handed) return false;
    return (
      this.refinedAt(e) !== undefined || this.checksAlong(readsFrom(e), handed)
    );
  }

  // The refinement an `as` checks as the program runs, or undefined for any other expression.
  refinedAt(this: Mut<this>, e: Ref<Expr>): Type | undefined {
    return this.host.tree().isRefinedAs(e.id)
      ? this.host.tree().spelledOf(e.id)
      : undefined;
  }

  // Panics at the `as` `e` when `v`, made its base, doesn't hold to `refined`. One `owned` here is
  // dropped by the panic.
  checkRefined(
    this: Mut<this>,
    e: Ref<Expr>,
    refined: Type,
    v: string,
    owned: boolean,
  ): void {
    const b = this.host.tables.typing.rec(
      refined as Exclude<Type, string> as BrandType,
    );
    const held = owned && this.host.holding(v, b.base);
    const holds = this.host.refinementHolds(v, b.base, b.refine!);
    const fails = this.host.temp();
    this.host.emit(`${fails} = xor i1 ${holds}, true`);
    new Lowering(this.host).panicIf(
      fails,
      `'as ${this.host.tables.typing.show(refined)}' failed: the value is not ${refinementWants(b.refine!, b.base)}`,
      { start: e.start, end: e.end },
    );
    this.host.letGo(v, held);
  }

  private copiesBlocks(
    this: Mut<this>,
    whole: boolean,
    from: Type,
    to: Type,
  ): boolean {
    return (
      !whole &&
      this.allocatesBlock(from, to, new Set<string>()) &&
      this.canCopyInto(from, to, new Set<string>())
    );
  }

  // Whether converting `e`, a `type`, to `to` keeps all of it as it is, with nothing put in a block.
  private convertsWhole(
    this: Mut<this>,
    e: Ref<Expr>,
    type: Type,
    to: Type,
  ): boolean {
    return (
      !this.host.isRef(to) &&
      !isDyn(this.host.tables.typing, to) &&
      this.host.tree().boxedMemberOf(e.id) === undefined &&
      !this.host.boxes(type, to) &&
      this.keepsAll(type, to)
    );
  }

  // Whether handing over `e` moves its value out of the place `at`, a move the move check
  // recorded there. A value that is never copied moves out of anywhere it lives. Any other moves
  // only out of the place `movedOutOf` gives, which the move check asked before it took the place
  // to be left empty, and is copied out of every other.
  movesOut(this: Mut<this>, e: Ref<Expr>, at: Ref<Expr>): boolean {
    if (!this.host.tree().consumes(at.id)) return false;
    const given = this.host.typeAt(e);
    if (this.host.moveOnly(given!)) return this.emptiable(at);
    const from = this.host.places().movedOutOf(e);
    return from !== undefined && from.id === at.id;
  }

  // `e`'s value, converted unless `unconverted`, when it moves a field, directly or through `!` or a
  // narrowing `as`, out of a temporary, which the move check leaves alone as no place: the
  // temporary is made pending with that field left empty, so the rest of it drops once at the
  // statement's end. The path from the field to the temporary is followed as the move check
  // follows it, by `readsFrom`, and nothing is taken out of a value with a disposer, which the move
  // check refuses. Undefined when `at` reads no such field.
  takenFromTemporary<A extends Lifetime>(
    this: Mut<this>,
    e: Ref<Expr>,
    at: Ref<Expr, A>,
    unconverted: boolean,
  ): string | undefined {
    const place =
      at.kind === "nonNull" || (at.kind === "as" && this.host.narrowsUnion(at))
        ? bare(readsFrom(at))
        : at;
    if (place.kind !== "member") return undefined;
    let names: string[] = [];
    let root: Ref<Expr, A> = place;
    while (root.kind === "member") {
      const link = root;
      if (link.kind !== "member") break;
      // A getter's or a computed member's value is made where it is read, as a call's is.
      if (
        this.host.called(link) ||
        this.host.tree().copiesOut(link.id) ||
        this.host.tables.computed.has(link) ||
        this.host.tables.jsMembers.has(link) ||
        this.host.tables.jsStatics.has(link)
      )
        break;
      const object = this.host.typeAt(link.object);
      if (object === undefined) return undefined;
      const unfolded = this.host.tables.typing.unfold(object);
      if (this.host.tables.typing.disposable(unfolded)) return undefined;
      const kind = this.host.kindOf(unfolded);
      if (kind !== "object" && kind !== "class") return undefined;
      names.push(link.name);
      // A redundant `!` or a wrapper converting nothing reads the value its operand is, unless it
      // is itself the temporary.
      root = readsFrom(root);
      while (
        !this.host.coerced(root) &&
        !this.host.fresh(root) &&
        (redundantBang(root) || this.host.places().wraps(root)) &&
        this.host.typeAt(readsFrom(root)) === object
      )
        root = readsFrom(root);
      if (this.host.coerced(root)) return undefined;
    }
    if (names.length === 0 || this.host.known.has(root)) return undefined;
    const type = this.host.typeAt(root)!;
    // The links are read as a type parameter's bound has them, and the temporary holds them as the
    // type it stands for does, so the path is followed through what each holder is stored as.
    let path: usize[] = [];
    let steps: { holder: Type; path: usize[]; field: Type }[] = [];
    let crossed = false;
    let field: Type = this.host.tables.typing.lower(type);
    if (this.host.kindOf(field) === "recursive") {
      crossed = true;
      field = this.host.tables.typing.lower(
        this.host.tables.typing.unfold(field),
      );
    }
    while (names.length > 0) {
      const name = names.pop()!;
      if (this.host.kindOf(field) === "recursive") {
        crossed = true;
        field = this.host.tables.typing.lower(
          this.host.tables.typing.unfold(field),
        );
      }
      const kind = this.host.kindOf(field);
      if (
        (kind !== "object" && kind !== "class") ||
        this.host.tables.typing.disposable(field)
      )
        return undefined;
      const shape = field as ObjectType | ClassType;
      const found = this.host.tables.typing.field(shape, name);
      if (found === undefined) return undefined;
      const stepPath = this.host.tables.typing.fieldPath(shape, name);
      const nextField = this.host.tables.typing.lower(found.type);
      if (!crossed) {
        for (const i of stepPath) path.push(i);
      } else {
        steps.push({ holder: shape, path: stepPath, field: nextField });
      }
      field = nextField;
    }
    const placeType = this.host.typeAt(place)!;
    if (this.remakes(field, placeType)) return undefined;
    if (!this.givesUp(field, placeType)) {
      if (!this.host.moveOnly(placeType)) return undefined;
      this.refusePart(field, placeType, { start: e.start, end: e.end });
    }
    // A `!` or a narrowing `as` on the way takes what it gives out of the temporary first.
    const raw = this.host.fresh(root)
      ? this.host.evaluate(root)
      : this.takenFromTemporary(root, root, true);
    if (raw === undefined) return undefined;
    this.host.pending.push({ v: raw, type });
    this.host.known.set(exprKey(root), raw);
    // What a cast leaves out is given up once the field is out of the temporary.
    const cast =
      at.kind === "as" && !this.host.coerced(at.expr) ? at : undefined;
    const v =
      cast !== undefined
        ? this.host.evaluate(cast.expr)
        : unconverted
          ? this.host.evaluate(e)
          : this.host.value(e, false);
    this.host.known.delete(root);
    // A field held in a recursive type's block is read out of it, which leaves the block to free,
    // and one stored as a wider type leaves the parts the place isn't read with.
    if (crossed) {
      let atPtr = raw;
      if (path.length > 0) {
        atPtr = this.host.temp();
        this.host.emit(
          `${atPtr} = extractvalue ${this.host.llvm(type)} ${raw}, ${path.join(", ")}`,
        );
      }
      for (let s: usize = 0; s < steps.length; s++) {
        const next = this.host.temp();
        const gepPath = steps[s]!.path.map((i) => `i32 ${i}`).join(", ");
        this.host.emit(
          `${next} = getelementptr ${this.host.llvm(steps[s]!.holder)}, ptr ${atPtr}, i32 0, ${gepPath}`,
        );
        if (
          s + 1 < steps.length &&
          this.host.kindOf(steps[s]!.field) === "recursive"
        ) {
          const block = this.host.temp();
          this.host.emit(`${block} = load ptr, ptr ${next}`);
          atPtr = block;
        } else {
          atPtr = next;
        }
      }
      if (field !== this.host.tables.typing.lower(placeType)) {
        const held = this.host.temp();
        this.host.emit(`${held} = load ${this.host.llvm(field)}, ptr ${atPtr}`);
        this.host.emit(
          `store ${this.host.llvm(field)} zeroinitializer, ptr ${atPtr}`,
        );
        this.giveUpRest(held, field, placeType);
      } else {
        this.host.emit(
          `store ${this.host.llvm(field)} zeroinitializer, ptr ${atPtr}`,
        );
      }
    } else {
      if (field !== this.host.tables.typing.lower(placeType)) {
        const held = this.host.temp();
        this.host.emit(
          `${held} = extractvalue ${this.host.llvm(type)} ${raw}, ${path.join(", ")}`,
        );
        this.giveUpRest(held, field, placeType);
      }
      const left = this.host.temp();
      this.host.emit(
        `${left} = insertvalue ${this.host.llvm(type)} ${raw}, ${this.host.llvm(field)} zeroinitializer, ${path.join(", ")}`,
      );
      const held = this.host.pending.findIndex(
        (p) => p.v === raw && p.type === type,
      );
      if (held >= 0) this.host.pending[held as usize]!.v = left;
    }
    if (cast === undefined) return v;
    const to = this.host.typeAt(cast)!;
    const made = this.host.castAs(cast, v, placeType, to, true);
    const met = unconverted ? undefined : this.host.coercionAt(e);
    return met === undefined ? made : this.host.convert(made, to, met);
  }

  // `v`, given up as a `to` read out of its recursive blocks: they are freed, and any fields `to`
  // has no place for are dropped.
  outOfBlocks(
    this: Mut<this>,
    v: string,
    from: Type,
    to: Type,
    at: Ref<Span>,
  ): string {
    if (!this.keepsAll(from, to)) return this.resultAs(v, from, to, at);
    const out = this.host.convert(v, from, to);
    if (this.leavesPart(from, to) && this.givesUp(from, to))
      this.giveUpRest(v, from, to);
    else this.freeBlocks(v, from, to);
    return out;
  }

  // `v`, what a call gave as the `from` its function returns, as the `to` the call is read as. The
  // function a type parameter stands for may give more than is declared, and the rest is dropped.
  resultAs(
    this: Mut<this>,
    v: string,
    from: Type,
    to: Type,
    at: Ref<Span>,
  ): string {
    if (
      isDyn(this.host.tables.typing, to) &&
      (!isDyn(this.host.tables.typing, from) ||
        this.host.relays(from, to as DynType))
    )
      return this.host.box(v, from, to as DynType);
    const kind = this.host.kindOf(from);
    const target = this.madeInto(from, to);
    if (
      this.host.needsDrop(from) &&
      this.host.tables.typing.hasBuiltinLength(from) &&
      this.host.kindOf(target) === "object" &&
      !this.host.tables.typing.isTuple(target)
    ) {
      const kept = this.host.convert(v, from, to);
      this.host.dispose(v, from);
      return kept;
    }
    // A union going into a wider one that holds its members as they are leaves nothing behind.
    if (
      !this.host.needsDrop(from) ||
      this.host.tables.typing.lower(from) ===
        this.host.tables.typing.lower(to) ||
      (typeof from !== "string" &&
        typeof to !== "string" &&
        this.host.tables.typing.takesWhole(from, to)) ||
      (kind !== "object" &&
        kind !== "class" &&
        kind !== "union" &&
        kind !== "recursive")
    )
      return this.host.convert(v, from, to);
    if (this.rebuilds(from, to)) {
      const made = this.copyInto(v, from, to);
      this.host.dispose(v, from);
      return made;
    }
    if (this.givesUp(from, to)) {
      const kept = this.host.convert(v, from, to);
      this.giveUpRest(v, from, to);
      return kept;
    }
    // What a disposer runs on is dropped whole, so what is kept of it is a copy.
    if (this.host.moveOnly(to)) {
      this.refusePart(from, to, at);
      return this.host.convert(v, from, to);
    }
    let kept: string;
    if (this.canCopyInto(from, to, new Set<string>()))
      kept = this.copyInto(v, from, to);
    else {
      const read = this.host.convert(v, from, to);
      kept = this.host.copied(read, to);
    }
    this.host.dispose(v, from);
    return kept;
  }

  // Whether all that converting a value from one type to another leaves behind can be given up:
  // the fields an object type has no place for, in whichever member a union holds, and the blocks
  // recursive types were read out of.
  givesUp(this: Mut<this>, from: Type, into: Type): boolean {
    let seen = new Set<string>();
    return this.givesUpSeen(from, into, seen);
  }

  private givesUpSeen(
    this: Mut<this>,
    from: Type,
    into: Type,
    seen: Mut<Set<string>>,
  ): boolean {
    if (this.rebuilds(from, into)) return false;
    const key = `${idOf(from)},${idOf(into)}`;
    if (seen.has(key)) return false;
    seen.add(key);
    const to = this.madeInto(from, into);
    const stands = this.host.tables.typing.unfolded(from);
    if (this.keepsAll(stands, to)) {
      seen.delete(key);
      return true;
    }
    const source = this.host.recOf(stands);
    if (source?.kind === "union") {
      const ok = source.members.every((m) => {
        const member = this.host.tables.typing.unboxed(m);
        return (
          !this.host.needsDrop(member) ||
          new Conversions(this.host).absent(member, to) ||
          !this.host.tables.typing.fits(member, to) ||
          this.givesUpSeen(member, to, seen)
        );
      });
      seen.delete(key);
      return ok;
    }
    const target = this.host.recOf(to);
    if (target === undefined || target.kind !== "object") {
      seen.delete(key);
      return false;
    }
    const fields = this.partFields(stands);
    const ok =
      fields !== undefined &&
      fields.every((f) => {
        const kept = this.host.tables.typing.field(to as ObjectType, f.name);
        return kept === undefined || this.givesUpSeen(f.type, kept.type, seen);
      });
    seen.delete(key);
    return ok;
  }

  // The members of a union that leave something behind when it is converted.
  private leaving(this: Mut<this>, from: Type, to: Type): Type[] {
    let seen = new Set<string>();
    return this.leavingSeen(from, to, seen);
  }

  private leavingSeen(
    this: Mut<this>,
    from: Type,
    to: Type,
    seen: Mut<Set<string>>,
  ): Type[] {
    const blocks = opened(this.host.tables.typing, from, to);
    const members = this.host.tables.typing.rec(from as UnionType).members;
    return members.filter((m) =>
      this.host.kindOf(m) === "recursive"
        ? blocks.includes(m)
        : this.host.needsDrop(m) &&
          !new Conversions(this.host).absent(m, to) &&
          this.host.tables.typing.fits(m, to) &&
          this.leavesPartSeen(m, to, seen),
    );
  }

  // Whether converting a value leaves a field to drop or a block to free.
  leavesPart(this: Mut<this>, from: Type, into: Type): boolean {
    let seen = new Set<string>();
    return this.leavesPartSeen(from, into, seen);
  }

  private leavesPartSeen(
    this: Mut<this>,
    from: Type,
    into: Type,
    seen: Mut<Set<string>>,
  ): boolean {
    if (
      typeof from === "string" ||
      typeof into === "string" ||
      from === into ||
      this.host.tables.typing.takesWhole(from, into)
    )
      return false;
    const to = this.madeInto(from, into);
    if (
      !this.host.needsDrop(from) ||
      this.host.kindOf(to) === "dyn" ||
      this.host.tables.typing.lower(from) === this.host.tables.typing.lower(to)
    )
      return false;
    const key = `${idOf(from)},${idOf(into)}`;
    if (seen.has(key)) return false;
    seen.add(key);
    const source = this.host.recOf(from);
    // A block `into` holds as it is was handed over whole.
    if (source?.kind === "recursive") {
      seen.delete(key);
      return this.unboxes(from, into);
    }
    if (source?.kind === "union") {
      const has = this.leavingSeen(from, to, seen).length > 0;
      seen.delete(key);
      return has;
    }
    const fields = this.partFields(from);
    if (this.host.recOf(to)?.kind !== "object" || fields === undefined) {
      seen.delete(key);
      return false;
    }
    const has = fields.some((f) => {
      const kept = this.host.tables.typing.field(to as ObjectType, f.name);
      return kept === undefined
        ? this.host.needsDrop(f.type)
        : this.leavesPartSeen(f.type, kept.type, seen);
    });
    seen.delete(key);
    return has;
  }

  // Gives up what converting `v` from one type to another left behind, as `givesUp` allows.
  giveUpRest(this: Mut<this>, v: string, from: Type, into: Type): void {
    if (!this.leavesPart(from, into)) return;
    const to = this.madeInto(from, into);
    const source = this.host.recOf(from);
    if (source?.kind === "recursive") {
      this.giveUpBlock(v, from, to);
      return;
    }
    if (source?.kind === "union") {
      const left = this.leaving(from, to);
      const members = source.members.slice();
      const tag = new Conversions(this.host).unionTag(v, from as UnionType);
      const cases = left.map(() => this.host.label());
      const end = this.host.label();
      this.host.emit(
        `switch i32 ${tag}, label %${end} [ ${left.map((m, i) => `i32 ${members.indexOf(m)}, label %${cases[i as usize]!}`).join(" ")} ]`,
      );
      for (let i: usize = 0; i < left.length; i++) {
        const m = left[i]!;
        this.host.startBlock(cases[i]!);
        const part = this.host.convert(v, from, m);
        if (this.host.kindOf(m) === "recursive") this.giveUpBlock(part, m, to);
        else this.giveUpRest(part, m, to);
        this.host.emit(`br label %${end}`);
      }
      this.host.startBlock(end);
      return;
    }
    const target = this.host.recOf(to);
    const fields = this.partFields(from);
    if (target?.kind !== "object" || fields === undefined) return;
    for (const f of fields) {
      if (!this.host.needsDrop(f.type)) continue;
      const kept = this.host.tables.typing.field(to as ObjectType, f.name);
      if (kept !== undefined && !this.leavesPart(f.type, kept.type)) continue;
      const part = this.host.temp();
      this.host.emit(
        `${part} = extractvalue ${this.host.llvm(from)} ${v}, ${this.host.tables.typing.fieldPath(from as ObjectType | ClassType, f.name).join(", ")}`,
      );
      if (kept === undefined) this.host.dispose(part, f.type);
      else this.giveUpRest(part, f.type, kept.type);
    }
  }

  // Gives up a recursive type's block that a `to` was read out of, and what it left in there.
  private giveUpBlock(this: Mut<this>, at: string, from: Type, to: Type): void {
    const stands = this.host.tables.typing.unfold(from);
    if (this.leavesPart(stands, to)) {
      const held = this.host.temp();
      this.host.emit(`${held} = load ${this.host.llvm(stands)}, ptr ${at}`);
      this.giveUpRest(held, stands, to);
    }
    this.host.emit(`call void @fsh_rt_free(ptr ${at})`);
  }

  // Empties the parts of a `from` at `at` that converting it to `into` takes, as `givesUp` allows,
  // and leaves the others in place for whatever drops it.
  emptyPart(this: Mut<this>, at: string, from: Type, into: Type): void {
    if (!this.host.needsDrop(from)) return;
    const to = this.madeInto(from, into);
    const source = this.host.recOf(from);
    const blocks = opened(this.host.tables.typing, from, into);
    if (source?.kind === "recursive" && blocks.length > 0) {
      const block = this.blockOf(at, from);
      const inner = this.host.tables.typing.unfold(from);
      this.emptyPart(block, inner, into);
      return;
    }
    const same =
      this.host.tables.typing.lower(from) === this.host.tables.typing.lower(to);
    if (source?.kind === "union" && !same) {
      const other = nullPointerMember(this.host.tables.typing, from);
      if (other !== undefined) {
        const held = this.host.tables.typing.unboxed(other);
        if (
          !new Conversions(this.host).absent(held, into) &&
          this.host.tables.typing.fits(held, into)
        ) {
          const [p, some] = [this.host.temp(), this.host.temp()];
          const [nonNull, end] = [this.host.label(), this.host.label()];
          this.host.emit(`${p} = load ptr, ptr ${at}`);
          this.host.emit(`${some} = icmp ne ptr ${p}, null`);
          this.host.emit(`br i1 ${some}, label %${nonNull}, label %${end}`);
          this.host.startBlock(nonNull);
          this.emptyPart(at, other, into);
          this.host.emit(`br label %${end}`);
          this.host.startBlock(end);
        }
        return;
      }
      const members = source.members.slice();
      const [tag, payload] = [this.host.temp(), this.host.temp()];
      this.host.emit(`${tag} = load i32, ptr ${at}`);
      this.host.emit(
        `${payload} = getelementptr ${this.host.llvm(from)}, ptr ${at}, i32 0, i32 1`,
      );
      const cases = members.map(() => this.host.label());
      const end = this.host.label();
      this.host.emit(
        `switch i32 ${tag}, label %${end} [ ${cases.map((c, i) => `i32 ${i}, label %${c}`).join(" ")} ]`,
      );
      for (let i: usize = 0; i < members.length; i++) {
        const m = members[i]!;
        const held = this.host.tables.typing.unboxed(m);
        this.host.startBlock(cases[i]!);
        if (
          !new Conversions(this.host).absent(held, into) &&
          this.host.tables.typing.fits(held, into)
        )
          this.emptyPart(payload, m, into);
        this.host.emit(`br label %${end}`);
      }
      this.host.startBlock(end);
      return;
    }
    const fields = same ? undefined : this.partFields(from);
    if (fields === undefined || this.host.recOf(to)?.kind !== "object") {
      this.host.emit(
        `store ${this.host.llvm(from)} zeroinitializer, ptr ${at}`,
      );
      return;
    }
    for (const f of fields) {
      const kept = this.host.tables.typing.field(to as ObjectType, f.name);
      if (kept === undefined || !this.host.needsDrop(f.type)) continue;
      const part = this.host.temp();
      this.host.emit(
        `${part} = getelementptr ${this.host.llvm(from)}, ptr ${at}, i32 0, ${this.host.tables.typing
          .fieldPath(from as ObjectType | ClassType, f.name)
          .map((i) => `i32 ${i}`)
          .join(", ")}`,
      );
      this.emptyPart(part, f.type, kept.type);
    }
  }

  // Refuses making a never-copied value into a type keeping only some of it, where nothing could
  // give up the rest.
  refusePart(this: Mut<this>, from: Type, to: Type, at: Ref<Span>): void {
    this.host.deferred(
      catalogued(
        "E0801",
        "transfers.partOfNeverCopied",
        [this.host.tables.typing.show(from), this.host.tables.typing.show(to)],
        at.start,
        at.end,
      ),
    );
  }

  // Whether converting an object, or an instance of a class with no disposer, into an object type
  // keeping only some of its fields leaves the rest to be given up field by field, with no union's
  // tag to read.
  leavesFields(this: Mut<this>, from: Type, into: Type): boolean {
    const to = this.madeInto(from, into);
    const target = this.host.recOf(to);
    if (target === undefined || target.kind !== "object") return false;
    const fields = this.partFields(from);
    return (
      fields !== undefined &&
      fields.every((f) => {
        const kept = this.host.tables.typing.field(to as ObjectType, f.name);
        return (
          kept === undefined ||
          this.keepsAll(f.type, kept.type) ||
          this.leavesFields(f.type, kept.type)
        );
      })
    );
  }

  // What a value is made into on its way to `to`: the member of a union it goes into, as `inject`
  // picks it, or else `to`, each as the block it is put in holds it.
  madeInto(this: Mut<this>, from: Type, to: Type): Type {
    let into = this.host.tables.typing.unfold(to);
    if (this.host.kindOf(from) === "union") return into;
    while (this.host.kindOf(into) === "union") {
      const members = this.host.tables.typing.membersFor(
        from,
        into as UnionType,
      );
      if (members.length === 0) break;
      into = this.host.tables.typing.unfold(members[0]!);
    }
    return into;
  }

  // The fields a value can give up one by one: an object's, or those of an instance whose class
  // and bases have no disposer to run on the whole of it.
  partFields(this: Mut<this>, from: Type): Field[] | undefined {
    const source = this.host.recOf(from);
    if (source === undefined) return undefined;
    if (source.kind === "object") return source.fields;
    return source.kind === "class" && !this.host.tables.typing.disposable(from)
      ? this.host.tables.typing.allFields(from as ClassType)
      : undefined;
  }

  // Whether a conversion `leavesFields` allows leaves anything to give up.
  leavesAny(this: Mut<this>, from: Type, into: Type): boolean {
    const to = this.madeInto(from, into);
    const fields = this.partFields(from);
    return (
      fields !== undefined &&
      fields.some((f) => {
        const kept = this.host.tables.typing.field(to as ObjectType, f.name);
        return kept === undefined
          ? this.host.needsDrop(f.type)
          : !this.keepsAll(f.type, kept.type) &&
              this.leavesAny(f.type, kept.type);
      })
    );
  }

  // Refuses handing over `e` when converting it takes a union, its own or one a field holds, to a
  // type keeping only some fields of a member that is never copied: what the member leaves is
  // reached only by the union's tag.
  partOfMember(this: Mut<this>, e: Ref<Expr>, from: Type, into: Type): boolean {
    const to = this.madeInto(from, into);
    if (from === to || this.host.isRef(to)) return false;
    const target = this.host.recOf(to);
    const union = this.host.recOf(from);
    if (union === undefined || union.kind !== "union") {
      if (target === undefined || target.kind !== "object") return false;
      const fields = this.partFields(from);
      if (fields === undefined) return false;
      for (const f of fields) {
        const kept = this.host.tables.typing.field(to as ObjectType, f.name);
        if (kept !== undefined && this.partOfMember(e, f.type, kept.type))
          return true;
      }
      return false;
    }
    const targets =
      target !== undefined && target.kind === "union"
        ? target.members.map((t) => this.host.tables.typing.unboxed(t))
        : [to];
    for (const held of union.members) {
      const m = this.host.tables.typing.unboxed(held);
      const whole = this.host.tables.typing.unfold(m);
      if (
        targets.some((t) => t === m || this.host.tables.typing.twinned(m, t)) ||
        !this.host.moveOnly(whole)
      )
        continue;
      for (const t of targets) {
        if (!this.host.moveOnly(t) || !this.host.tables.typing.fits(whole, t))
          continue;
        if (this.leavesFields(whole, t) && this.leavesAny(whole, t)) {
          this.host.deferred(
            catalogued(
              "E0801",
              "transfers.partOfNeverCopied",
              [
                this.host.tables.typing.show(from),
                this.host.tables.typing.show(to),
              ],
              e.start,
              e.end,
            ),
          );
          return true;
        }
        if (this.partOfMember(e, whole, t)) return true;
      }
    }
    return false;
  }

  // The place an assignment under `e`'s wrappers stored its value in, when the move check recorded
  // that the value moved out of it.
  assignedTo<A extends Lifetime>(
    this: Mut<this>,
    given: Ref<Expr, A>,
  ): Ref<Expr, A> | undefined {
    const inner = wrapped(given);
    if (inner.id !== given.id) return this.assignedTo(inner);
    if (given.kind !== "assign") return undefined;
    const target = bare(given.target);
    return this.host.tree().consumes(target.id) ? target : undefined;
  }

  // Whether `e`, which the move check recorded a move out of, names a place to leave empty. A field
  // that is never copied is one too where a `!` or a narrowing `as` gives what holds it, since no
  // copy of it could be handed over instead.
  private emptiable(this: Mut<this>, e: Ref<Expr>): boolean {
    return (
      this.host.lendable(e, false) ||
      (e.kind === "member" &&
        this.host.moveOnly(this.host.typeAt(e)!) &&
        this.host.lendable(e, true))
    );
  }

  private canEmpty(this: Mut<this>, e: Ref<Expr>): boolean {
    return (
      this.emptiable(e) ||
      (e.kind === "member" &&
        this.host.tree().narrowedFieldOf(e.id) !== undefined &&
        this.host.lendable(e.object, false)) ||
      (e.kind === "ident" && this.host.localAt(e) !== undefined)
    );
  }

  // The consumed place `given` reads its value out of, looking through assignments, `!`,
  // narrowing `as`, and wrappers that convert nothing.
  movedPlace<A extends Lifetime>(
    this: Mut<this>,
    given: Ref<Expr, A>,
  ): Ref<Expr, A> | undefined {
    const stored = this.assignedTo(given);
    if (stored !== undefined) return stored;
    if (this.host.tree().consumes(given.id)) return given;
    if (
      given.kind === "nonNull" &&
      given.narrows === undefined &&
      !this.host.coerced(given.expr)
    )
      return this.movedPlace(given.expr);
    if (
      given.kind === "as" &&
      this.host.narrowsUnion(given) &&
      !this.host.coerced(given.expr)
    )
      return this.movedPlace(given.expr);
    if (this.host.places().wraps(given) && !this.host.coerced(innerOf(given)))
      return this.movedPlace(innerOf(given));
    return undefined;
  }

  // Empties a place a move-only value was moved out of, if the move is recorded on it; whether
  // it did. A variable narrowed to part of its union is emptied at the type it is declared with.
  emptied(this: Mut<this>, e: Ref<Expr>, read: Type): boolean {
    const place = this.movedPlace(e);
    if (place === undefined) return false;
    if (place.id !== e.id) return this.emptied(place, read);
    if (this.emptiable(e)) {
      this.take(e, read);
      return true;
    }
    // So is a field narrowed to part of its union, in a place the field's own type is stored in.
    if (
      e.kind === "member" &&
      this.host.tree().narrowedFieldOf(e.id) !== undefined &&
      this.host.lendable(e.object, false)
    ) {
      const field = this.host.stored(e);
      const at = this.host.address(e, true);
      this.emptyBlocks(at, field, read);
      const line = `store ${this.host.llvm(field)} zeroinitializer, ptr ${at}`;
      this.host.emit(line);
      return true;
    }
    const local = e.kind === "ident" ? this.host.localAt(e) : undefined;
    if (local === undefined) return false;
    const declared = this.host.loc(local).type;
    const slot = this.host.slot(local);
    this.emptyBlocks(slot, declared, read);
    const line = `store ${this.host.llvm(declared)} zeroinitializer, ptr ${slot}`;
    this.host.emit(line);
    return true;
  }

  // Leaves a place empty once its value is moved out, as a `given` when narrowing read it as that.
  // A value read out of a recursive type's block leaves the block behind, which is freed.
  take(this: Mut<this>, e: Ref<Expr>, given?: Type) {
    const at = this.host.address(e, true);
    const place = this.placeType(e);
    const empty = `store ${this.host.llvm(place)} zeroinitializer, ptr ${at}`;
    if (place === this.host.typeAt(e)) {
      if (given !== undefined) this.emptyBlocks(at, place, given);
      this.host.emit(empty);
    } else {
      const held = this.host.temp();
      this.host.emit(`${held} = load ${this.host.llvm(place)}, ptr ${at}`);
      this.host.emit(empty);
      // A field read through a type parameter has its bound's type, which may have no field for
      // some of what the place holds: that part stays behind, and is dropped here.
      const read = given ?? this.host.typeAt(e)!;
      if (!this.keepsAll(place, read) && this.givesUp(place, read))
        this.giveUpRest(held, place, read);
      else this.freeBlocks(held, place, read);
    }
  }

  // Where a place's value lives: in the place, or in the block a recursive type's place holds.
  blockOf(this: Mut<this>, at: string, place: Type): string {
    if (this.host.kindOf(place) !== "recursive") return at;
    const block = this.host.temp();
    this.host.emit(`${block} = load ptr, ptr ${at}`);
    return block;
  }

  // The type a place holds its value as: a field's or an element's own, or the variable's.
  placeType(this: Mut<this>, e: Ref<Expr>): Type {
    return this.host.places().placeType(e);
  }

  // Frees the blocks of a place at `at` holding a `place`, about to be emptied, whose value was
  // read out of them as a `read`.
  emptyBlocks(this: Mut<this>, at: string, place: Type, read: Type): void {
    if (!this.unboxes(place, read)) return;
    const held = this.host.temp();
    this.host.emit(`${held} = load ${this.host.llvm(place)}, ptr ${at}`);
    this.freeBlocks(held, place, read);
  }

  // Frees a value's own recursive block, or the one its union holds, without what is in it, once
  // it was read as a `read`, which may hold some of its blocks still.
  freeBlocks(this: Mut<this>, v: string, type: Type, read: Type) {
    const r = this.host.recOf(type);
    if (r?.kind === "recursive") {
      this.host.emit(`call void @fsh_rt_free(ptr ${v})`);
      return;
    }
    if (r?.kind !== "union") return;
    const blocks = opened(this.host.tables.typing, type, read);
    if (blocks.length === 0) return;
    const tag = new Conversions(this.host).unionTag(v, type as UnionType);
    const cases = blocks.map(() => this.host.label());
    const end = this.host.label();
    this.host.emit(
      `switch i32 ${tag}, label %${end} [ ${blocks.map((m, i) => `i32 ${r.members.indexOf(m)}, label %${cases[i as usize]!}`).join(" ")} ]`,
    );
    let iAt: usize = 0;
    for (const m of blocks) {
      const i = iAt;
      iAt++;
      this.host.startBlock(cases[i as usize]!);
      const line = `call void @fsh_rt_free(ptr ${this.host.convert(v, type, m)})`;
      this.host.emit(line);
      this.host.emit(`br label %${end}`);
    }
    this.host.startBlock(end);
  }

  // Whether converting a value reads some of it out of a recursive type's block.
  unboxes(this: Mut<this>, from: Type, to: Type): boolean {
    return unboxes(this.host.tables.typing, from, to);
  }

  // Whether a value given up to that conversion leaves only its blocks to be freed. One that
  // also leaves fields in a block codegen made is dropped whole instead, what is kept being a copy,
  // as it would be with the member in place. One lent as a `Ref<T> | null` gives up nothing.
  givesUpBlocks(this: Mut<this>, from: Type, to: Type): boolean {
    return (
      this.host.tables.typing.optionRef(to) === undefined &&
      ((this.unboxes(from, to) &&
        (this.keepsAll(from, to) ||
          crossesBlock(this.host.tables.typing, from, to, false))) ||
        (this.keepsAll(from, to) &&
          this.leavesPart(from, to) &&
          this.givesUp(from, to)))
    );
  }

  // Whether converting a value from one type to another keeps all it owns: putting it in a
  // union, taking a union's member out, or moving it to a union holding all its members.
  keepsAll(this: Mut<this>, from: Type, to: Type): boolean {
    return keepsAll(this.host.tables.typing, from, to);
  }

  // Whether a member converts to another keeping all it owns: moved into a recursive type's
  // block, or an object whose fields each do.
  keepsPart(this: Mut<this>, from: Type, to: Type): boolean {
    return keepsPart(this.host.tables.typing, from, to);
  }

  // A C function taking or giving a `@c` struct, declared as its shim: a struct it gives is
  // written to a slot passed first, and one it takes is passed by a pointer to a copy.
  declareShim(this: Mut<this>, instance: InstanceId): void {
    const name = this.host.bodyAt(instance).name;
    const signature = this.host.inst(instance).signature!.clone();
    const returns = this.host.inst(instance).returns;
    let params: string[] = cStructOf(this.host.tables.typing, returns)
      ? ["ptr"]
      : [];
    for (const t of signature)
      params.push(
        cStructOf(this.host.tables.typing, t)
          ? "ptr"
          : crossing(this.host.tables.typing, t),
      );
    this.host.out.push(
      `declare ${cStructOf(this.host.tables.typing, returns) ? "void" : crossed(this.host.tables.typing, returns)} @"fsh_cshim_${name}"(${params.join(", ")})`,
    );
    this.host.out.push("");
    if (this.host.bodyAt(instance).weak === true) {
      const sym = this.host.symbol(instance);
      this.host.out.push(`declare extern_weak void ${sym}()`);
      this.host.out.push("");
    }
    if (this.host.cShims.has(name)) return;
    const ret = returns === "void" ? "void" : this.cType(returns);
    let types: string[] = [];
    for (const t of signature) types.push(this.cType(t));
    let taken: string[] = cStructOf(this.host.tables.typing, returns)
      ? [`${ret}* out`]
      : [];
    let passed: string[] = [];
    for (let i: usize = 0; i < signature.length; i++) {
      const struct = cStructOf(this.host.tables.typing, signature[i]!);
      taken.push(`${types[i]!}${struct ? "*" : ""} a${i}`);
      passed.push(`${struct ? "*" : ""}a${i}`);
    }
    const call = `${name}(${passed.join(", ")})`;
    const body = cStructOf(this.host.tables.typing, returns)
      ? `*out = ${call};`
      : returns === "void"
        ? `${call};`
        : `return ${call};`;
    const weakAttr =
      this.host.bodyAt(instance).weak === true ? "__attribute__((weak)) " : "";
    this.host.cShims.set(name, [
      `${weakAttr}${ret} ${name}(${types.length === 0 ? "void" : types.join(", ")});`,
      `${cStructOf(this.host.tables.typing, returns) ? "void" : ret} fsh_cshim_${name}(${taken.length === 0 ? "void" : taken.join(", ")}) { ${body} }`,
    ]);
  }

  // How C spells a type crossing to it, a `@c` struct by the name its definition gives it.
  cType(this: Mut<this>, t: Type): string {
    if (typeof t === "string") return C_TYPES.get(t)!;
    const r = this.host.tables.typing.rec(t);
    if (r.kind === "pointer") return "void*";
    assert(
      r.kind === "class" && r.c === true,
      `internal error: a '${this.host.tables.typing.keyOf(t)}' crossed to C`,
    );
    const known = this.host.cStructs.get(t);
    if (known !== undefined) return known;
    let fields: string[] = [];
    for (let i: usize = 0; i < r.fields.length; i++) {
      let held = r.fields[i]!.type;
      let dims = "";
      while (
        typeof held !== "string" &&
        this.host.tables.typing.rec(held).kind === "fixed"
      ) {
        const fixed = this.host.tables.typing.rec(held) as FixedRecord;
        dims += `[${fixed.size}]`;
        held = fixed.element;
      }
      const fAlign =
        r.fields[i]!.align !== undefined
          ? `_Alignas(${r.fields[i]!.align!}) `
          : "";
      fields.push(`${fAlign}${this.cType(held)} f${i}${dims};`);
    }
    const name = `fsh_s${this.host.cStructs.size}`;
    this.host.cStructs.set(t, name);
    const kind = r.cUnion === true ? "union" : "struct";
    const tAlign =
      r.align !== undefined ? `__attribute__((aligned(${r.align}))) ` : "";
    this.host.cLines.push(
      `typedef ${kind} ${tAlign}${name} { ${fields.length === 0 ? "char f0;" : fields.join(" ")} } ${name};`,
    );
    return name;
  }

  // A call to a C function through its shim.
  shimInvoke(
    this: Mut<this>,
    target: InstanceId,
    args: Ref<string[]>,
    hooks: Ref<Hooks<H>>,
  ): string | undefined {
    const signature = this.host.inst(target).signature!.clone();
    const type = this.host.inst(target).returns;
    const out = cStructOf(this.host.tables.typing, type)
      ? this.host.allocaOf(type)
      : undefined;
    let passed: string[] = out !== undefined ? [`ptr ${out}`] : [];
    for (let i: usize = 0; i < args.length; i++) {
      const t = signature[i]!;
      if (cStructOf(this.host.tables.typing, t)) {
        const slot = this.host.allocaOf(t);
        this.host.emit(`store ${args[i]!}, ptr ${slot}`);
        passed.push(`ptr ${slot}`);
      } else
        passed.push(
          args[i]!.replace(/^\S+ /, `${crossing(this.host.tables.typing, t)} `),
        );
    }
    const call = `call ${out !== undefined ? "void" : crossed(this.host.tables.typing, type)} @"fsh_cshim_${this.host.bodyAt(target).name}"(${passed.join(", ")})`;
    if (out === undefined && type !== "void") {
      const result = this.host.temp();
      this.unwindingWith(call, result, hooks);
      this.errnoKept(target);
      hooks.after?.(this.host);
      return result;
    }
    this.unwindingWith(call, undefined, hooks);
    this.errnoKept(target);
    hooks.after?.(this.host);
    if (out === undefined) return undefined;
    const result = this.host.temp();
    this.host.emit(`${result} = load ${this.host.llvm(type)}, ptr ${out}`);
    return result;
  }

  // A receiver copied into a slot for an owning method: the copy is its own, pending until the
  // call takes it.
  spill(this: Mut<this>, slot: string, type: Type, v: string): string {
    const copy = this.host.copied(v, type);
    this.host.pending.push({ v: copy, type });
    this.host.spills.push({ slot, type, v: copy });
    return copy;
  }

  // A value read for an operand. One read from a place takes a reference of its own while a
  // later operand that might change the place runs, released when the statement ends.
  operand(
    this: Mut<this>,
    e: Ref<Expr>,
    later: Ref<Expr[]>,
    from: usize,
  ): string {
    let written = false;
    for (let i = from; i < later.length; i++)
      if (this.host.writes(later[i]!)) written = true;
    return this.readOperand(e, written);
  }

  // An operand evaluated before `later`, which may write what it reads.
  operandBefore(this: Mut<this>, e: Ref<Expr>, later: Ref<Expr>): string {
    return this.readOperand(e, this.host.writes(later));
  }

  // Whether converting a value of `from` to `to` allocates any recursive type block.
  allocatesBlock(
    this: Mut<this>,
    from: Type,
    to: Type,
    seen: Mut<Set<string>>,
    written = false,
  ): boolean {
    return this.host.tables.typing.allocatesBlock(from, to, seen, written);
  }

  // Whether evaluating `e` down to `stop` allocates any Dyn box or recursive type block.
  allocatesAlong(this: Mut<this>, e: Ref<Expr>, stop: Ref<Expr>): boolean {
    let cur: Ref<Expr> = e;
    while (true) {
      if (this.host.tree().boxedMemberOf(cur.id) !== undefined) return true;
      const to = this.host.coercionAt(cur);
      const from = this.host.typeAt(cur);
      if (to !== undefined && from !== undefined) {
        if (
          isDyn(this.host.tables.typing, to) &&
          (!isDyn(this.host.tables.typing, from) ||
            this.host.relays(from, to as DynType))
        )
          return true;
        if (this.allocatesBlock(from, to, new Set<string>())) return true;
      }
      const prevId = cur.id;
      if (prevId === stop.id) return false;
      cur = consumeChild(cur);
      if (cur.id === prevId) return false;
    }
  }

  // Whether evaluating `e` itself (ignoring any outer coercion on `e`) allocates any Dyn box
  // or recursive type block inside `e`'s wrapper chain.
  allocatesInside(this: Mut<this>, e: Ref<Expr>): boolean {
    if (!this.host.places().wraps(e)) return false;
    return this.allocatesAlong(innerOf(e), unwrappedConsume(e));
  }

  // Whether evaluating `e` down to `stop` performs any Dyn boxing or Dyn relaying.
  boxesDynAlong(this: Mut<this>, e: Ref<Expr>, stop: Ref<Expr>): boolean {
    let cur: Ref<Expr> = e;
    while (true) {
      if (this.host.tree().boxedMemberOf(cur.id) !== undefined) return true;
      const to = this.host.coercionAt(cur);
      const from = this.host.typeAt(cur);
      if (
        to !== undefined &&
        from !== undefined &&
        isDyn(this.host.tables.typing, to) &&
        (!isDyn(this.host.tables.typing, from) ||
          this.host.relays(from, to as DynType))
      )
        return true;
      const prevId = cur.id;
      if (prevId === stop.id) return false;
      cur = consumeChild(cur);
      if (cur.id === prevId) return false;
    }
  }

  // Whether every coercion along `e` down to `stop` preserves all owned parts of `stop`.
  keepsAlong(this: Mut<this>, e: Ref<Expr>, stop: Ref<Expr>): boolean {
    let cur: Ref<Expr> = e;
    while (true) {
      const to = this.host.coercionAt(cur);
      const from = this.host.typeAt(cur);
      if (to !== undefined && from !== undefined && !this.keepsAll(from, to))
        return false;
      const prevId = cur.id;
      if (prevId === stop.id) return true;
      cur = consumeChild(cur);
      if (cur.id === prevId) return true;
    }
  }

  // Whether converting a value builds new blocks for a pair of recursive types, which only a copy
  // does: the value itself stays whole, to be dropped where it is.
  rebuilds(this: Mut<this>, from: Type, to: Type): boolean {
    return this.host.tables.typing.rebuilds(this.host.referent(from), to);
  }

  // `v`, a `from` or a reference to one, copied into the new blocks of a `to`.
  rebuiltAs(this: Mut<this>, v: string, from: Type, to: Type): string {
    const whole = this.host.referent(from);
    if (whole === from) return this.copyInto(v, from, to);
    const loaded = this.host.temp();
    this.host.emit(`${loaded} = load ${this.host.llvm(whole)}, ptr ${v}`);
    return this.copyInto(loaded, whole, to);
  }

  // Whether a place holding a `from` is read as a `to` by a copy in new blocks.
  remakes(this: Mut<this>, from: Type, to: Type): boolean {
    return this.host.tables.typing.remakes(from, to);
  }

  // `v`, read as a `to` from a place holding a `from`, as a field read through a parameter's bound
  // is, when that copies it into new blocks. The place keeps its own value, so the copy is dropped
  // as `keepMade` says.
  readRebuilt(
    this: Mut<this>,
    e: Ref<Expr>,
    v: string,
    from: Type,
    to: Type,
  ): string | undefined {
    if (!this.remakes(from, to)) return undefined;
    const made = this.rebuiltAs(v, from, to);
    this.keepMade(e, made, to);
    return made;
  }

  // Gives `made`, the copy `e` was read as, something to drop it. A reference may be kept to it or
  // to a part of it, so it is the whole body's, which drops the last one when `e` runs again. Only
  // one that `looksAt` says is finished with goes when the statement ends.
  keepMade(this: Mut<this>, e: Ref<Expr>, made: string, type: Type): void {
    if (this.host.finishes(e) || this.host.scopes.length === 0) {
      this.host.pending.push({ v: made, type });
      return;
    }
    // The body drops it at a pause, which what is lent across one would outlive.
    if (this.host.keeping !== undefined) this.host.unkept();
    const slot = this.host.alloca(this.host.llvm(type));
    this.own(slot, type, true, 0);
    const last = this.host.temp();
    this.host.emit(`${last} = load ${this.host.llvm(type)}, ptr ${slot}`);
    this.host.dispose(last, type);
    this.host.emit(`store ${this.host.llvm(type)} ${made}, ptr ${slot}`);
  }

  // A copy of `v`, a `from`, as the `to` it is read as.
  copiedAs(this: Mut<this>, v: string, from: Type, to: Type): string {
    if (this.rebuilds(from, to)) return this.rebuiltAs(v, from, to);
    const made = this.host.convert(v, from, to);
    return this.host.copied(made, to);
  }

  // `v`, a `from`, copied into a `to` that `rebuilds` says needs new blocks, by the function made for
  // the two, which calls itself for what a block leads back to.
  rebuilt(this: Mut<this>, v: string, from: Type, to: Type): string {
    const [t, u] = [this.host.llvm(from), this.host.llvm(to)];
    const described = `${this.host.tables.typing.described(from)} into ${this.host.tables.typing.described(to)}`;
    const owner = `${typeOwner(from)} into ${typeOwner(to)}`;
    let name = this.host.glueByShape.get(`rebuild ${owner}`);
    if (name === undefined) {
      name = `@fsh.rebuild.${this.host.stableId("rebuild", described, owner)}`;
      this.host.glueByShape.set(`rebuild ${owner}`, name);
      const saved = this.host.setAside();
      const made = this.copyParts("%v", from, to);
      this.host.emit(`ret ${u} ${made}`);
      this.host.out.push(
        `define internal ${u} ${name}(${t} %v) ${this.host.unwinds} {`,
      );
      this.host.out.push("entry:");
      for (const pushed of this.host.allocas) this.host.out.push(pushed);
      for (const pushed of this.host.body) this.host.out.push(pushed);
      this.host.out.push("}");
      this.host.out.push("");
      this.host.takeUp(saved);
    }
    const result = this.host.temp();
    this.unwinding(`call ${u} ${name}(${t} ${v})`, result);
    return result;
  }

  // Whether `copyInto(v, from, to)` can build an owned `to` without copying a move-only target or
  // bypassing Dyn boxing/relaying.
  canCopyInto(
    this: Mut<this>,
    from: Type,
    to: Type,
    seen: Mut<Set<string>>,
  ): boolean {
    if (!this.host.needsDrop(to)) return true;
    if (this.host.moveOnly(to)) return false;
    const lowFrom = this.host.tables.typing.lower(from);
    const lowTo = this.host.tables.typing.lower(to);
    if (from === to || lowFrom === lowTo) return true;
    if (this.host.tables.typing.twinned(from, to)) return true;
    if (
      isDyn(this.host.tables.typing, to) &&
      (!isDyn(this.host.tables.typing, from) ||
        this.host.relays(from, to as DynType))
    )
      return false;
    if (this.host.kindOf(from) === "union") {
      if (this.host.tables.typing.rec(from as UnionType).unknown === true)
        return !this.allocatesBlock(from, to, new Set<string>());
      const members = this.host.tables.typing
        .rec(from as UnionType)
        .members.slice();
      for (const m of members) {
        if (!this.canCopyInto(m, to, seen)) return false;
      }
      return true;
    }
    if (this.host.kindOf(to) === "union") {
      const into = this.host.tables.typing.membersFor(from, to as UnionType);
      if (into.length === 1) return this.canCopyInto(from, into[0]!, seen);
      if (into.length === 0 && this.host.kindOf(from) === "recursive") {
        const key = `f:${idOf(from)},${idOf(to)}`;
        if (seen.has(key)) return this.rebuilds(from, to);
        seen.add(key);
        const ok = this.canCopyInto(
          this.host.tables.typing.unfold(from),
          to,
          seen,
        );
        seen.delete(key);
        return ok;
      }
      return false;
    }
    if (this.host.kindOf(from) === "recursive") {
      const key = `f:${idOf(from)},${idOf(to)}`;
      if (seen.has(key)) return this.rebuilds(from, to);
      seen.add(key);
      const ok = this.canCopyInto(
        this.host.tables.typing.unfold(from),
        to,
        seen,
      );
      seen.delete(key);
      return ok;
    }
    if (this.host.kindOf(to) === "recursive") {
      const key = `t:${idOf(from)},${idOf(to)}`;
      if (seen.has(key)) return this.rebuilds(from, to);
      seen.add(key);
      const ok = this.canCopyInto(
        from,
        this.host.tables.typing.unfold(to),
        seen,
      );
      seen.delete(key);
      return ok;
    }
    const fk = this.host.kindOf(from);
    const tk = this.host.kindOf(to);
    if (
      this.host.tables.typing.hasBuiltinLength(from) &&
      tk === "object" &&
      !this.host.tables.typing.isTuple(to)
    )
      return true;
    if (
      ((fk === "object" || fk === "class") &&
        (tk === "object" || tk === "class")) ||
      (fk === "variant" && tk === "variant")
    ) {
      const tr = this.host.tables.typing.rec(
        to as ObjectType | ClassType | VariantType,
      );
      const base = tr.kind === "class" ? tr.base : undefined;
      let fields: [string, Type][] = [];
      for (const f of tr.fields) fields.push([f.name, f.type]);
      if (base !== undefined && !this.canCopyInto(from, base, seen))
        return false;
      for (let i: usize = 0; i < fields.length; i++) {
        const name = fields[i]![0];
        const ftype = fields[i]![1];
        const given = this.host.tables.typing.field(
          from as ObjectType | ClassType,
          name,
        );
        const givenType = given !== undefined ? given.type : "null";
        if (!this.canCopyInto(givenType, ftype, seen)) return false;
      }
      return true;
    }
    return true;
  }

  // Builds a freshly owned copy of `v` (of type `from`) converted to copyable type `to`,
  // splitting union sources first so tag checks are never skipped and allocating recursive
  // blocks directly on owned copies so no throwaway shell block is ever leaked or live block freed.
  copyInto(this: Mut<this>, v: string, from: Type, to: Type): string {
    const lowFrom = this.host.tables.typing.lower(from);
    const lowTo = this.host.tables.typing.lower(to);
    if (from === to || lowFrom === lowTo)
      return this.host.needsDrop(to) ? this.host.copied(v, to) : v;
    if (!this.host.needsDrop(to)) return this.host.convert(v, from, to);
    if (this.host.tables.typing.twinned(from, to))
      return this.host.copied(v, from);
    if (
      (this.host.kindOf(from) === "recursive" ||
        this.host.kindOf(to) === "recursive") &&
      this.rebuilds(from, to)
    )
      return this.rebuilt(v, from, to);
    return this.copyParts(v, from, to);
  }

  // `copyInto` for two types that differ, one step in.
  private copyParts(this: Mut<this>, v: string, from: Type, to: Type): string {
    if (this.host.kindOf(from) === "union") {
      if (this.host.tables.typing.rec(from as UnionType).unknown === true) {
        const proj = this.host.convert(v, from, to);
        return this.host.copied(proj, to);
      }
      const members = this.host.tables.typing
        .rec(from as UnionType)
        .members.slice();
      const llTo = this.host.llvm(to);
      const slot = this.host.alloca(llTo);
      const done = this.host.label();
      const again = this.rebuilds(from, to);
      for (let i: usize = 0; i < members.length; i++) {
        const m = members[i]!;
        const [yes, no] = [this.host.label(), this.host.label()];
        const last = i === members.length - 1;
        if (!last) {
          const held = new Conversions(this.host).holds(v, from as UnionType, [
            m,
          ]);
          this.host.emit(`br i1 ${held}, label %${yes}, label %${no}`);
        } else this.host.emit(`br label %${yes}`);
        this.host.startBlock(yes);
        // A member `to` has no place for was ruled out before, as `null` is by a `??`.
        if (new Conversions(this.host).ruledOut(m, from as UnionType, to))
          this.host.emit("unreachable");
        else {
          const part = again
            ? new Conversions(this.host).payload(v, from as UnionType, m)
            : this.host.convert(v, from, m);
          const made = this.copyInto(part, m, to);
          this.host.emit(`store ${llTo} ${made}, ptr ${slot}`);
          this.host.emit(`br label %${done}`);
        }
        this.host.startBlock(no);
        if (last) this.host.emit("unreachable");
      }
      this.host.startBlock(done);
      const out = this.host.temp();
      this.host.emit(`${out} = load ${llTo}, ptr ${slot}`);
      return out;
    }
    if (this.host.kindOf(to) === "union") {
      const into = this.host.tables.typing.membersFor(from, to as UnionType);
      if (into.length === 1 || (into.length > 1 && this.rebuilds(from, to))) {
        const t = into[0]!;
        const made = this.copyInto(v, from, t);
        return this.host.convert(made, t, to);
      }
      if (this.host.kindOf(from) === "recursive") {
        const unfolded = this.host.tables.typing.unfold(from);
        const loaded = this.host.convert(v, from, unfolded);
        return this.copyInto(loaded, unfolded, to);
      }
    }
    if (this.host.kindOf(from) === "recursive") {
      const unfolded = this.host.tables.typing.unfold(from);
      const loaded = this.host.convert(v, from, unfolded);
      return this.copyInto(loaded, unfolded, to);
    }
    if (this.host.kindOf(to) === "recursive") {
      const toBlock = this.host.tables.typing.unfold(to);
      const inner = this.copyInto(v, from, toBlock);
      return this.host.convert(inner, toBlock, to);
    }
    if (
      !this.host.moveOnly(from) &&
      !this.rebuilds(from, to) &&
      this.keepsAll(from, to)
    ) {
      const copy = this.host.copied(v, from);
      return this.host.convert(copy, from, to);
    }
    const fk = this.host.kindOf(from);
    const tk = this.host.kindOf(to);
    if (
      this.host.tables.typing.hasBuiltinLength(from) &&
      tk === "object" &&
      !this.host.tables.typing.isTuple(to)
    )
      return this.host.convert(v, from, to);
    if (
      ((fk === "object" || fk === "class") &&
        (tk === "object" || tk === "class")) ||
      (fk === "variant" && tk === "variant")
    ) {
      const tr = this.host.tables.typing.rec(
        to as ObjectType | ClassType | VariantType,
      );
      const embeds = tr.kind === "class" ? tr.base : undefined;
      let fields: [string, Type][] = [];
      for (const f of tr.fields) fields.push([f.name, f.type]);
      const llFrom = this.host.llvm(from);
      const llTo = this.host.llvm(to);
      let result = "undef";
      if (embeds !== undefined) {
        const base = this.copyInto(v, from, embeds);
        const llBase = this.host.llvm(embeds);
        const next = this.host.temp();
        this.host.emit(
          `${next} = insertvalue ${llTo} ${result}, ${llBase} ${base}, 0`,
        );
        result = next;
      }
      for (let i: usize = 0; i < fields.length; i++) {
        const name = fields[i]![0];
        const ftype = fields[i]![1];
        const at = this.host.tables.typing.fieldSlot(
          to as ObjectType | ClassType,
          i,
        );
        const llFtype = this.host.llvm(ftype);
        const given = this.host.tables.typing.field(
          from as ObjectType | ClassType,
          name,
        );
        if (given === undefined) {
          const empty = this.host.convert("zeroinitializer", "null", ftype);
          const next = this.host.temp();
          this.host.emit(
            `${next} = insertvalue ${llTo} ${result}, ${llFtype} ${empty}, ${at}`,
          );
          result = next;
          continue;
        }
        const givenType = given.type;
        const path = this.host.tables.typing
          .fieldPath(from as ObjectType | ClassType, name)
          .join(", ");
        const part = this.host.temp();
        this.host.emit(`${part} = extractvalue ${llFrom} ${v}, ${path}`);
        const made = this.copyInto(part, givenType, ftype);
        const next = this.host.temp();
        this.host.emit(
          `${next} = insertvalue ${llTo} ${result}, ${llFtype} ${made}, ${at}`,
        );
        result = next;
      }
      return result;
    }
    const proj = this.host.convert(v, from, to);
    return this.host.copied(proj, to);
  }

  // Maps `from` into the target subtype of `union`, rejecting move-only targets unless
  // `allowMoveOnly` is set (for intermediate steps projected before a copyable final target).
  copyableUnionTarget(
    this: Mut<this>,
    from: Type,
    union: UnionType,
    allowMoveOnly: boolean,
  ): Type | undefined {
    const srcMembers: Type[] =
      this.host.kindOf(from) === "union"
        ? this.host.tables.typing.rec(from as UnionType).members.slice()
        : [from];
    let targets: Type[] = [];
    for (const m of srcMembers) {
      const into = this.host.tables.typing.membersFor(m, union);
      if (into.length === 1) {
        const t = into[0]!;
        if (!allowMoveOnly && this.host.moveOnly(t)) return undefined;
        if (!targets.includes(t)) targets.push(t);
        continue;
      }
      if (into.length === 0 && this.host.kindOf(m) === "recursive") {
        const unfolded = this.host.tables.typing.unfold(m);
        const uMembers: Type[] =
          this.host.kindOf(unfolded) === "union"
            ? this.host.tables.typing.rec(unfolded as UnionType).members.slice()
            : [unfolded];
        for (const um of uMembers) {
          const uinto = this.host.tables.typing.membersFor(um, union);
          if (uinto.length !== 1) return undefined;
          const ut = uinto[0]!;
          if (!allowMoveOnly && this.host.moveOnly(ut)) return undefined;
          if (!targets.includes(ut)) targets.push(ut);
        }
        continue;
      }
      return undefined;
    }
    if (targets.length === 0) return undefined;
    return targets.length === 1
      ? targets[0]!
      : this.host.tables.typing.unionType(targets);
  }

  // Projects a move-only intermediate type `from` guided by a copyable downstream type `want`,
  // preserving every field of `from` that `want` can observe (including move-only classes/objects
  // structurally satisfying optional fields) while omitting fields that `from` already stripped.
  projectFor(
    this: Mut<this>,
    from: Type,
    want: Type,
    seen: Mut<Set<string>>,
  ): Type | undefined {
    if (!this.host.moveOnly(from)) return from;
    if (this.host.moveOnly(want)) return undefined;
    if (typeof from === "string" || typeof want === "string") return undefined;
    const key = `${idOf(from)},${idOf(want)}`;
    if (seen.has(key)) return undefined;
    seen.add(key);
    const fk = this.host.kindOf(from);
    const wk = this.host.kindOf(want);
    let out: Type | undefined = undefined;
    if (fk === "recursive") {
      const unfolded = this.host.tables.typing.unfold(from);
      out = this.projectFor(unfolded, want, seen);
    } else if (wk === "recursive") {
      const unfolded = this.host.tables.typing.unfold(want);
      out = this.projectFor(from, unfolded, seen);
    } else if (fk === "union") {
      const members = this.host.tables.typing
        .rec(from as UnionType)
        .members.slice();
      let kept: Type[] = [];
      let allOk = true;
      for (const m of members) {
        const proj = this.projectFor(m, want, seen);
        if (proj === undefined) {
          allOk = false;
          break;
        }
        if (!kept.includes(proj)) kept.push(proj);
      }
      if (allOk && kept.length > 0)
        out =
          kept.length === 1
            ? kept[0]!
            : this.host.tables.typing.unionType(kept);
    } else if (wk === "union") {
      const into = this.host.tables.typing.membersFor(from, want as UnionType);
      if (into.length === 1) out = this.projectFor(from, into[0]!, seen);
    } else if ((fk === "object" || fk === "class") && wk === "object") {
      const fromTuple =
        fk === "object" &&
        this.host.tables.typing.rec(from as ObjectType).tuple === true;
      const wr = this.host.tables.typing.rec(want as ObjectType);
      const wantTuple = wr.tuple === true;
      if (!fromTuple && !wantTuple) {
        const wfields = wr.fields.map((f) => copyField(f));
        let kept: Field[] = [];
        let allOk = true;
        for (const wf of wfields) {
          const ff = this.host.tables.typing.field(
            from as ObjectType | ClassType,
            wf.name,
          );
          if (ff === undefined) continue;
          const ffCopy = copyField(ff);
          const proj = this.projectFor(ffCopy.type, wf.type, seen);
          if (proj === undefined) {
            allOk = false;
            break;
          }
          let nf = copyField(ffCopy);
          nf.type = proj;
          kept.push(nf);
        }
        if (allOk) {
          const obj = this.host.tables.typing.objectType(kept);
          out = this.host.tables.typing.lower(obj);
        }
      }
    }
    seen.delete(key);
    return out;
  }

  // Resolves recorded intermediate `as` steps forward using the unprojected semantic type `semCur`
  // so downstream unions match the exact semantic type, then projects any move-only steps backward
  // guided by the copyable `finalTarget`.
  resolveSemanticSteps(
    this: Mut<this>,
    src: Type,
    revSteps: Ref<Type[]>,
  ): { semSteps: Type[]; semCur: Type } | undefined {
    let semSteps: Type[] = [];
    let semCur = src;
    for (let i: usize = revSteps.length; i > 0; i--) {
      const rawStep = revSteps[i - 1]!;
      let step = rawStep;
      if (this.host.moveOnly(step) && this.host.kindOf(step) === "union") {
        const matched = this.copyableUnionTarget(
          semCur,
          step as UnionType,
          true,
        );
        if (matched === undefined) return undefined;
        step = this.host.tables.typing.lower(matched);
      }
      semSteps.push(step);
      semCur = step;
    }
    return { semSteps, semCur };
  }

  projectStepsFor(
    this: Mut<this>,
    semSteps: Ref<Type[]>,
    finalTarget: Type,
  ): Type[] | undefined {
    let revOut: Type[] = [];
    let want = finalTarget;
    for (let i: usize = semSteps.length; i > 0; i--) {
      const s = semSteps[i - 1]!;
      const proj = this.host.moveOnly(s)
        ? this.projectFor(s, want, new Set<string>())
        : s;
      if (proj === undefined) return undefined;
      const lowered = this.host.tables.typing.lower(proj);
      revOut.push(lowered);
      want = lowered;
    }
    let out: Type[] = [];
    for (let i: usize = revOut.length; i > 0; i--) out.push(revOut[i - 1]!);
    return out;
  }

  canCopyChain(
    this: Mut<this>,
    src: Type,
    steps: Ref<Type[]>,
    finalTarget: Type,
  ): boolean {
    let cur = src;
    for (let i: usize = 0; i < steps.length; i++) {
      const next = steps[i]!;
      if (!this.canCopyInto(cur, next, new Set<string>())) return false;
      cur = next;
    }
    return this.canCopyInto(cur, finalTarget, new Set<string>());
  }

  copyChain(
    this: Mut<this>,
    val: string,
    src: Type,
    steps: Ref<Type[]>,
    finalTarget: Type,
  ): string {
    let curVal = val;
    let curType = src;
    let owned = false;
    for (let i: usize = 0; i < steps.length; i++) {
      const next = steps[i]!;
      if (
        curType === next ||
        this.host.tables.typing.lower(curType) ===
          this.host.tables.typing.lower(next)
      )
        continue;
      curVal = this.copyInto(curVal, curType, next);
      if (this.host.needsDrop(next))
        this.host.pending.push({ v: curVal, type: next });
      curType = next;
      owned = true;
    }
    if (
      owned &&
      (curType === finalTarget ||
        this.host.tables.typing.lower(curType) ===
          this.host.tables.typing.lower(finalTarget))
    )
      return curVal;
    const out = this.copyInto(curVal, curType, finalTarget);
    if (this.host.needsDrop(finalTarget))
      this.host.pending.push({ v: out, type: finalTarget });
    return out;
  }

  readOperand(this: Mut<this>, e: Ref<Expr>, written: boolean): string {
    const type = this.host.valueType(e);
    const stop = unwrappedConsume(e);
    const wrapStop = this.unwrapped(e);
    const allocWrap = this.allocatesAlong(e, wrapStop);
    if (
      written &&
      !this.host.fresh(e) &&
      this.host.needsDrop(type) &&
      !this.boxesDynAlong(e, stop) &&
      (e.kind !== "string" || allocWrap)
    ) {
      const moveUnion =
        this.host.moveOnly(type) && this.host.kindOf(type) === "union";
      const allocCopy =
        !moveUnion &&
        !this.host.moveOnly(type) &&
        !isDyn(this.host.tables.typing, type) &&
        allocWrap;
      if (moveUnion || allocCopy) {
        // Unwrap only while an intermediate `as` either matches `type`, allocates inside, or is
        // a move-only union; track the exact unprojected semantic type for downstream unions and
        // project move-only steps backward guided by the copyable final target.
        let inner: Ref<Expr> = e;
        let revSteps: Type[] = [];
        while (this.host.places().wraps(inner)) {
          if (inner.kind === "as") {
            if (this.refinedAt(inner) !== undefined) break;
            const curType = this.host.typeAt(inner);
            if (curType !== undefined && curType !== type) {
              const curMoveUnion =
                this.host.moveOnly(curType) &&
                this.host.kindOf(curType) === "union";
              if (!curMoveUnion && !this.allocatesInside(inner)) break;
              revSteps.push(this.host.tables.typing.lower(curType));
            }
          }
          inner = innerOf(inner);
        }
        const rawSrc = this.host.typeAt(inner);
        if (rawSrc !== undefined) {
          const refType = this.host.referent(rawSrc);
          const src = this.host.tables.typing.lower(refType);
          const resolved = this.resolveSemanticSteps(src, revSteps);
          if (resolved !== undefined) {
            if (moveUnion) {
              if (resolved.semCur !== type) {
                const union = type as UnionType;
                const target = this.copyableUnionTarget(
                  resolved.semCur,
                  union,
                  false,
                );
                if (
                  target !== undefined &&
                  (this.host.needsDrop(target) || allocWrap)
                ) {
                  const steps = this.projectStepsFor(resolved.semSteps, target);
                  if (
                    steps !== undefined &&
                    this.canCopyChain(src, steps, target)
                  ) {
                    const evaled =
                      this.host.known.get(inner) ?? this.host.evaluate(inner);
                    const val = this.host.isRef(rawSrc)
                      ? this.host.convert(evaled, rawSrc, refType)
                      : evaled;
                    const ownedTarget = this.copyChain(val, src, steps, target);
                    return this.host.convert(ownedTarget, target, union);
                  }
                }
              }
            } else {
              const steps = this.projectStepsFor(resolved.semSteps, type);
              if (steps !== undefined && this.canCopyChain(src, steps, type)) {
                const evaled =
                  this.host.known.get(inner) ?? this.host.evaluate(inner);
                const val = this.host.isRef(rawSrc)
                  ? this.host.convert(evaled, rawSrc, refType)
                  : evaled;
                return this.copyChain(val, src, steps, type);
              }
            }
          }
        }
      }
    }
    const v = this.host.value(e, false);
    return this.kept(e, v, written);
  }

  kept(this: Mut<this>, e: Ref<Expr>, v: string, written: boolean): string {
    const type = this.host.valueType(e);
    if (
      !this.host.needsDrop(type) ||
      this.host.fresh(e) ||
      e.kind === "string" ||
      !written ||
      this.host.moveOnly(type)
    )
      return v;
    const copy = this.host.copied(v, type);
    this.host.pending.push({ v: copy, type });
    return copy;
  }

  // Owned values handed to something not yet called or built: dropped if an error leaves before
  // it takes them.
  delivered<T>(this: Mut<this>, make: (cg: Mut<H>) => T): T {
    const mark = this.host.handing.length;
    const result = make(this.host);
    const handed = this.host.handing.splice(mark as i64);
    for (const h of handed) this.unpend(h.v, h.type);
    return result;
  }

  // Takes one value something else now owns off those pending. Only one entry goes: a copy of a
  // string has the name of the string it counts again, whose own entry waits for its release.
  unpend(this: Mut<this>, v: string, type: Type): void {
    const at = this.host.pending.findLastIndex(
      (p) => p.v === v && p.type === type,
    );
    if (at >= 0) this.host.pending.splice(at, 1);
  }

  // A value handed over inside `delivered`: pending until whatever takes it is called.
  hand(this: Mut<this>, v: string, type: Type): string {
    this.host.pending.push({ v, type });
    this.host.handing.push({ v, type });
    return v;
  }

  // Releases the values made since `mark` that nothing took over, newest first.
  // Each stays pending until its turn, so a disposer that panics still drops the older ones.
  settle(this: Mut<this>, mark: usize = this.host.floor) {
    while (this.host.pending.length > mark) {
      const p = this.host.pending.pop()!;
      if (p.home === true && this.host.cleared(p.slot!, p.type)) continue;
      const v = this.released(p);
      this.host.dispose(v, p.type);
    }
  }

  // A pending value as it is now: one whose slot is its home may have been changed there.
  // Clears the slot so a later loop iteration that skips the branch cannot double-free it.
  released(
    this: Mut<this>,
    p: Ref<{ v: string; type: Type; slot?: string; home?: boolean }>,
  ): string {
    if (p.home !== true) return p.v;
    const v = this.host.temp();
    this.host.emit(`${v} = load ${this.host.llvm(p.type)}, ptr ${p.slot!}`);
    this.host.emit(
      `store ${this.host.llvm(p.type)} zeroinitializer, ptr ${p.slot!}`,
    );
    return v;
  }

  // Hoists pending temporaries created since `mark` into zero-initialized stack slots so a
  // branch's result that borrows them can outlive the branch and settle cleanly at statement end.
  hoistPending(
    this: Mut<this>,
    mark: usize,
    kept: Mut<{ slot: string; type: Type }[]>,
  ): void {
    for (const made of this.host.pending.splice(mark as i64)) {
      if (made.home === true) {
        kept.push({ slot: made.slot!, type: made.type });
        continue;
      }
      const slot = this.host.alloca(this.host.llvm(made.type));
      this.host.allocas.push(
        `  store ${this.host.llvm(made.type)} zeroinitializer, ptr ${slot}`,
      );
      this.host.emit(
        `store ${this.host.llvm(made.type)} ${made.v}, ptr ${slot}`,
      );
      kept.push({ slot, type: made.type });
    }
  }

  // Registers hoisted branch slots back onto `pending` after a join block's `phi`.
  repushPending(
    this: Mut<this>,
    kept: Ref<{ slot: string; type: Type }[]>,
  ): void {
    for (const { slot, type } of kept) {
      const v = this.host.temp();
      this.host.emit(`${v} = load ${this.host.llvm(type)}, ptr ${slot}`);
      this.host.pending.push({ v, type, slot, home: true });
    }
  }

  // A variable the innermost scope owns, or the one at `depth`. Its slot starts empty, so dropping
  // it before it is set, or again after, does nothing.
  own(
    this: Mut<this>,
    at: string,
    type: Type,
    empty = true,
    depth: usize = this.host.scopes.length - 1,
  ) {
    if (!this.host.needsDrop(type)) return;
    if (empty && !this.host.framed.has(at))
      this.host.allocas.push(
        `  store ${this.host.llvm(type)} zeroinitializer, ptr ${at}`,
      );
    this.host.scopes[depth]!.held.push({ slot: at, type });
  }

  // Drops what a generator or future about to stop owns outside its frame, which the stop doesn't
  // keep: the move check lets nothing refer to it afterwards.
  dropUnframed(this: Mut<this>): void {
    let lost: { slot: string; type: Type }[] = [];
    let copied: Span | undefined = undefined;
    for (const scope of this.host.scopes)
      for (const h of scope.held)
        if (!this.host.framed.has(h.slot)) {
          lost.push({ slot: h.slot, type: h.type });
          if (h.lent !== undefined)
            copied = { start: h.lent.start, end: h.lent.end };
        }
    // An arm that pauses may use its names after, which the move check can't tell are of a copy.
    if (copied !== undefined) {
      const site = this.host.siteNow();
      this.host.site = copied;
      this.host.unkept();
      this.host.site = site;
    }
    lost.reverse();
    for (const { slot, type } of lost) {
      const v = this.host.temp();
      this.host.emit(`${v} = load ${this.host.llvm(type)}, ptr ${slot}`);
      this.host.emit(
        `store ${this.host.llvm(type)} zeroinitializer, ptr ${slot}`,
      );
      this.host.dispose(v, type);
    }
  }

  // Drops what the scopes from `depth` inward, short of `end`, own, innermost and newest first,
  // emptying each.
  drop(
    this: Mut<this>,
    depth: usize,
    end: usize = this.host.scopes.length,
  ): void {
    if (depth >= end) return;
    const sharing = !this.host.padSharing && !this.host.padding;
    if (sharing) {
      this.host.padSharing = true;
      this.host.sharedPad = "";
      this.host.sharedFrom = [];
    }
    let reversed = this.host.scopes.slice(depth as i64, end as i64);
    reversed.reverse();
    for (const scope of reversed) {
      let held = [...scope.held];
      held.reverse();
      for (const { slot, type } of held) {
        if (this.host.cleared(slot, type)) continue;
        if (scope.loops === type && !this.host.padding)
          this.host.leaving(scope.loops!, slot);
        const v = this.host.temp();
        this.host.emit(`${v} = load ${this.host.llvm(type)}, ptr ${slot}`);
        this.host.emit(
          `store ${this.host.llvm(type)} zeroinitializer, ptr ${slot}`,
        );
        this.host.dispose(v, type);
      }
    }
    if (!sharing) return;
    this.host.padSharing = false;
    if (this.host.sharedPad === "") return;
    const go = this.host.label();
    this.host.emit(`br label %${go}`);
    this.host.startBlock(this.host.sharedPad);
    const caught = this.host.temp();
    this.host.emit(
      `${caught} = phi { ptr, i32 } ${this.host.sharedFrom.join(", ")}`,
    );
    let kept: Kept[] = [];
    for (let at: usize = 0; at < this.host.pending.length; at++) {
      const type = this.host.pending[at]!.type;
      if (this.host.needsDrop(type))
        kept.push({ slot: this.host.pending[at]!.slot!, type, at });
    }
    const none = new Hooks<H>(undefined, undefined);
    this.cleanup(caught, kept, none);
    this.host.startBlock(go);
  }

  scoped(this: Mut<this>, body: Ref<Stmt[]>) {
    this.host.scopes.push({ transient: false, held: [] });
    for (const each of body) this.host.statement(each);
    this.drop(this.host.scopes.length - 1);
    this.host.scopes.pop();
  }

  // Returns the call's result, or undefined for a call that returns nothing.
  // A method's receiver runs before its arguments, as in JavaScript. A method called in an
  // optional chain runs only when the chain isn't empty.
  call(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
  ): string | undefined {
    if (this.host.tables.fixedFills.has(e)) {
      const get2 = this.host.typeAt(e) as FixedType;
      return this.host.fixedFilled(e, get2);
    }
    if (this.host.tables.fixedArrays.has(e)) return this.host.fromFixed(e);
    if (this.host.tables.fixedFroms.has(e)) return this.host.fixedFrom(e);
    const simd = this.host.tables.simdCalls.get(e);
    if (simd !== undefined) return this.host.simdCall(e, simd);
    if (this.host.tables.stringBuilds.has(e))
      return this.host.stringBuilt(e, this.host.tables.stringBuilds.get(e)!);
    // A joined handle is the same task's pointer.
    if (this.host.tables.joinCalls.has(e))
      return this.owned((e.callee as Extract<Expr, { kind: "member" }>).object);
    if (this.host.tables.abortCalls.has(e)) {
      const task = this.host.value(
        (e.callee as Extract<Expr, { kind: "member" }>).object,
        false,
      );
      this.host.emit(`call void @fsh_rt_task_abort(ptr ${task})`);
      return undefined;
    }
    if (this.host.tree().isAbsent(e.id)) return this.absentCall(e);
    if (
      e.callee.kind === "member" &&
      this.host.unwraps(e.callee.object) &&
      this.host.tree().optionalCallableOf(e.id) === undefined
    )
      return this.link(e, e.callee.object, (cg) => cg.run(e));
    return this.host.run(e);
  }

  // A call of an optional method this instance's type leaves out: `?.()` gives the empty Option
  // without running its arguments, and a plain call, which only a check that is false here
  // guards, is never reached.
  absentCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
  ): string | undefined {
    const type = this.host.typeAt(e);
    if (this.host.tables.optionalCalls.has(e)) {
      this.host.ranFor((e.callee as Extract<Expr, { kind: "member" }>).object);
      return type !== undefined
        ? this.host.convert("zeroinitializer", "null", type)
        : undefined;
    }
    this.host.emit("unreachable");
    const label2 = this.host.label();
    this.host.startBlock(label2);
    return type !== undefined ? "undef" : undefined;
  }

  // Whether a method call is a link of an optional chain, reading its receiver through an Option.
  linkedCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
  ): boolean {
    return e.callee.kind === "member" && this.host.unwraps(e.callee.object);
  }

  // What a builtin's call made, `v` of `type`, as the call's own type: in an optional chain, the
  // chain's Option of it, which `link` gives when the receiver is there.
  chained(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    v: string | undefined,
    type: Type,
  ): string | undefined {
    if (
      v === undefined ||
      v === "" ||
      !this.linkedCall(e) ||
      !this.host.typed(e)
    )
      return v;
    return this.host.convert(v, type, this.host.typeAt(e)!);
  }

  // The Option a link of an optional chain reads through. One in a place that running code finds,
  // as an element's or a field of what a call gives, is found once, for what reads it and for the
  // receiver a method changes there.
  private chainBase(
    this: Mut<this>,
    object: Ref<Expr>,
    option: UnionType,
  ): string {
    const pure = plainPath(object);
    let at: string | undefined = undefined;
    let stored: Type = option;
    if (!pure && !this.host.known.has(object)) {
      if (this.host.lendable(object, true)) {
        at = this.host.address(object, true);
        stored = this.host.stored(object);
      } else at = this.host.placed(object);
    }
    if (at !== undefined) {
      this.host.homes.set(object.id, [at, stored]);
      const held = this.host.temp();
      this.host.emit(`${held} = load ${this.host.llvm(stored)}, ptr ${at}`);
      return this.host.convert(held, stored, option);
    }
    const raw = this.host.evaluate(object);
    if (this.host.fresh(object))
      this.host.pending.push({ v: raw, type: option });
    return raw;
  }

  // A link of an optional chain: empty when the Option it reads through is, and otherwise
  // `compute`, which reads what the Option holds. Its result is already the link's Option.
  link(
    this: Mut<this>,
    e: Ref<Expr>,
    object: Ref<Expr>,
    compute: (cg: Mut<H>) => string | undefined,
  ): string | undefined {
    const option = this.host.typeAt(object) as UnionType;
    const type = this.host.typeAt(e);
    if (
      e.kind !== "call" &&
      type !== undefined &&
      !this.host.tables.typing.holdsRecursive(type)
    )
      this.host.looksAt(object, !this.host.needsDrop(type));
    const raw = this.chainBase(object, option);
    this.host.known.set(exprKey(object), raw);
    const lent = type !== undefined && this.host.tables.typing.holdsRef(type);
    let kept: { slot: string; type: Type }[] = [];
    const [some, none, end] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    const nulls: Type[] = ["null"];
    const line = `br i1 ${new Conversions(this.host).holds(raw, option, nulls)}, label %${none}, label %${some}`;
    this.host.emit(line);
    this.host.startBlock(some);
    const mark = this.host.pending.length;
    const got = compute(this.host);
    // A call run as a statement has no type recorded, so nothing after the chain drops what it gave.
    const called =
      got !== undefined && type === undefined ? this.host.callOf(e) : undefined;
    if (called !== undefined) {
      const gives = this.host.inst(called).returns;
      this.host.dispose(got!, gives);
    }
    if (lent) this.hoistPending(mark, kept);
    else this.settle(mark);
    const someEnd = this.host.block;
    this.host.emit(`br label %${end}`);
    this.host.startBlock(none);
    const empty =
      got !== undefined && type !== undefined
        ? this.host.convert("zeroinitializer", "null", type)
        : undefined;
    const noneEnd = this.host.block;
    this.host.emit(`br label %${end}`);
    this.host.startBlock(end);
    this.host.known.delete(object);
    this.host.homes.delete(object.id);
    let result: string | undefined = undefined;
    if (got !== undefined && type !== undefined && empty !== undefined) {
      result = this.host.temp();
      this.host.emit(
        `${result} = phi ${this.host.llvm(type)} [ ${got}, %${someEnd} ], [ ${empty}, %${noneEnd} ]`,
      );
    }
    this.repushPending(kept);
    // A link that gives nothing is empty either way where its value is used.
    if (result === undefined && type !== undefined) return "zeroinitializer";
    return result;
  }

  // Calls a function with its arguments' values, after the instance when it is a method.
  // `after` runs once the call returns, and before an error it raises goes on.
  // `after` runs once the call is over, however it ended; `unwound` only when it panicked.
  // `lending`: by place in `args`, the arguments for parameters the body borrows that the caller
  // lends and releases itself. Any other is owned, and the call releases it once it is done, as
  // the body would have.
  invoke(
    this: Mut<this>,
    target: InstanceId,
    pointer: string | undefined,
    args: Ref<string[]>,
    at?: Expr,
    given?: Hooks<H>,
    via?: string,
    lending: boolean[] = [],
  ): string | undefined {
    let hooks =
      given !== undefined ? given : new Hooks<H>(undefined, undefined);
    const type = this.host.inst(target).returns;
    if (this.host.bodyAt(target).rust !== undefined) {
      if (at !== undefined)
        return this.rustInvoke(target, pointer, args, at, hooks);
      return this.rustInvoke(target, pointer, args, undefined, hooks);
    }
    if (this.host.bodyAt(target).probe === true) {
      this.probe(target, args);
      hooks.after?.(this.host);
      return undefined;
    }
    if (
      this.host.bodyAt(target).foreign === true &&
      shimmed(
        this.host.tables.typing,
        this.host.tables.arenas.instanceOf(target)!,
      )
    )
      return this.shimInvoke(target, args, hooks);
    const values =
      pointer !== undefined && pointer !== ""
        ? [`ptr ${pointer}`, ...args]
        : this.host.hasTailEnv(target)
          ? ["ptr null", ...args]
          : args;
    // A narrow value crosses to C widened, both ways.
    const signature: Type[] =
      this.host.bodyAt(target).foreign === true
        ? [...this.host.inst(target).signature!]
        : [];
    const fixed = signature.length;
    const passed =
      this.host.bodyAt(target).foreign === true
        ? values.map((v, i) =>
            (i as usize) >= fixed
              ? v
              : v.replace(
                  /^\S+ /,
                  `${crossing(this.host.tables.typing, signature[i as usize]!)} `,
                ),
          )
        : values;
    const pointed =
      via === undefined
        ? this.host.byPointers(target, passed, args.length)
        : undefined;
    const lent = this.host.lentArgs(target, passed, args.length);
    // The entry taking every value as one owns them all, so a lent argument gets a reference of
    // its own for it.
    const isLent = (k: usize) => k < lending.length && lending[k]!;
    if (pointed === undefined) {
      for (const [v, t, k] of lent) if (isLent(k)) this.host.copied(v, t);
    } else {
      const owned = lent.filter(([_v, _t, k]) => !isLent(k));
      if (owned.length > 0) {
        const before = hooks.after;
        const unwound = hooks.unwound;
        hooks = new Hooks<H>(move (cg: Mut<H>) => {
          before?.(cg);
          for (const [v, t] of owned) cg.dispose(v, t);
        }, unwound);
      }
    }
    // A variadic C function is called through its type, which tells LLVM where the fixed
    // arguments end.
    const variadic =
      this.host.bodyAt(target).variadic === true
        ? ` (${this.host.cParams(target)})`
        : "";
    const hpSlot =
      via === undefined &&
      pointed === undefined &&
      !this.host.pointers(target).any
        ? this.host.hotPatchSlot(target)
        : undefined;
    let callee = via ?? this.host.valueSymbol(target);
    if (hpSlot !== undefined) {
      callee = this.host.temp();
      this.host.emit(
        `${callee} = load atomic ptr, ptr ${hpSlot} acquire, align 8`,
      );
    }
    const call =
      pointed !== undefined
        ? pointed.call
        : `call ${this.host.bodyAt(target).foreign === true ? crossed(this.host.tables.typing, type) : this.host.resultType(target)}${variadic} ${callee}(${passed.join(", ")})`;
    if (type === "void" && this.host.inst(target).throws === undefined) {
      this.unwindingWith(call, undefined, hooks);
      this.errnoKept(target);
      hooks.after?.(this.host);
      return undefined;
    }
    let result = this.host.temp();
    const sret = pointed === undefined ? undefined : pointed.sret;
    if (sret !== undefined) {
      this.unwindingWith(call, undefined, hooks);
      this.errnoKept(target);
      const shape = this.host.resultType(target);
      this.host.emit(`${result} = load ${shape}, ptr ${sret}`);
    } else {
      this.unwindingWith(call, result, hooks);
      this.errnoKept(target);
    }
    if (this.host.inst(target).throws === undefined) {
      hooks.after?.(this.host);
      return result;
    }
    const resultType2 = this.host.resultType(target);
    const part = this.host.bodyAt(target).self?.constructor !== true;
    return this.unpacked(resultType2, result, type, at!, hooks, part);
  }

  // A probe's call: when a tracer has it enabled, its arguments as words and C strings handed to
  // the tracepoint. The program's strings are given up after, as a call taking them would.
  probe(this: Mut<this>, target: InstanceId, args: Ref<string[]>): void {
    const name = this.host.bodyAt(target).name;
    const params = this.host.inst(target).signature!.clone();
    let values: string[] = [];
    // Every probe argument is a word, a boolean or a pointer, whose LLVM type has no space.
    for (let i: usize = 0; i < params.length; i++)
      values.push(args[i]!.slice(args[i]!.indexOf(" ") + 1));
    const kind = probeKind(
      this.host.tables.session.build?.triple ?? "",
      process.platform,
    );
    if (kind !== undefined) {
      const on = this.host.temp();
      let fire = "";
      if (kind === "dtrace") {
        for (const line of DTRACE_REFERENCES) this.host.emit(line);
        const symbols = dtraceSymbols(name, params);
        const enabled = this.host.temp();
        this.host.emit(`${enabled} = call i32 ${symbols.enabled}()`);
        this.host.emit(`${on} = icmp ne i32 ${enabled}, 0`);
        fire = symbols.probe;
      } else {
        const count = this.host.temp();
        this.host.emit(
          `${count} = load volatile i16, ptr @${semaphore(name)}, align 2`,
        );
        this.host.emit(`${on} = icmp ne i16 ${count}, 0`);
      }
      const [enabledBlock, done] = [this.host.label(), this.host.label()];
      this.host.emit(`br i1 ${on}, label %${enabledBlock}, label %${done}`);
      this.host.startBlock(enabledBlock);
      let passed: string[] = [];
      let strings: string[] = [];
      let signed: boolean[] = [];
      for (let i: usize = 0; i < params.length; i++) {
        const t = params[i]!;
        const v = values[i]!;
        if (t === "string") {
          const c = this.host.temp();
          this.unwinding(`call ptr @fsh_rt_str_cstring(ptr ${v})`, c);
          strings.push(c);
          passed.push(`ptr ${c}`);
          signed.push(false);
          continue;
        }
        const wide =
          t === "boolean" || !integerInfo(t as Integer).signed
            ? "zext"
            : "sext";
        const llvm = this.host.llvm(t);
        let word = v;
        if (llvm !== "i64") {
          word = this.host.temp();
          this.host.emit(`${word} = ${wide} ${llvm} ${v} to i64`);
        }
        passed.push(`i64 ${word}`);
        signed.push(wide === "sext");
      }
      if (kind === "dtrace")
        this.host.emit(`call void ${fire}(${passed.join(", ")})`);
      else this.host.emit(stapsdtCall(name, params, signed, passed));
      for (const c of strings)
        this.host.emit(`call void @fsh_rt_free(ptr ${c})`);
      this.host.emit(`br label %${done}`);
      this.host.startBlock(done);
    }
    for (let i: usize = 0; i < params.length; i++)
      if (params[i]! === "string") this.host.dispose(values[i]!, "string");
  }

  // After a C function the program declared returns, its errno is kept for lastError(); std's
  // own C calls and `@signalSafe` bodies leave it alone.
  errnoKept(this: Mut<this>, target: InstanceId): void {
    if (this.host.bodyAt(this.host.current).signalSafe === true) return;
    const foreign = this.host.bodyAt(target).foreign === true;
    const start = this.host.bodyAt(target).start;
    if (
      foreign &&
      start < STD_BASE &&
      stdModuleAt(this.host.tables.files, start) === undefined
    )
      this.host.emit("call void @fsh_rt_errno_keep()");
  }

  // A throwing call's result: a call that failed raises its error where this function sends
  // it; one that didn't gives its value.
  // `unwinds`: whether `hooks.unwound` runs when the call raises.
  unpacked(
    this: Mut<this>,
    shape: string,
    result: string,
    type: Type,
    at: Ref<Expr>,
    hooks: Ref<Hooks<H>>,
    unwinds: boolean,
  ): string | undefined {
    const [failed, bad, ok] = [
      this.host.temp(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`${failed} = extractvalue ${shape} ${result}, 0`);
    this.host.emit(`br i1 ${failed}, label %${bad}, label %${ok}`);
    this.host.startBlock(bad);
    const error = this.host.temp();
    this.host.emit(`${error} = extractvalue ${shape} ${result}, 2`);
    hooks.after?.(this.host);
    if (unwinds) hooks.unwound?.(this.host);
    this.host.raised(at, error);
    this.host.startBlock(ok);
    hooks.after?.(this.host);
    if (type === "void") return undefined;
    const got = this.host.temp();
    this.host.emit(`${got} = extractvalue ${shape} ${result}, 1`);
    return got;
  }

  // A call of a Rust function's shim: the handle a method works on, read from where it is held,
  // then each argument as it crosses, owned strings and arrays given up once Rust has made its
  // own of them; what it gives made into a Fish value; and a panic in it raised at the call.
  // With no call, as from a Dyn's slot, a panic is placed at the method's declaration.
  rustInvoke(
    this: Mut<this>,
    target: InstanceId,
    pointer: string | undefined,
    args: Ref<string[]>,
    at: Ref<Expr> | undefined,
    hooks: Ref<Hooks<H>>,
  ): string | undefined {
    let passed: string[] = [];
    let given: RustGiven[] = [];
    if (
      pointer !== undefined &&
      pointer !== "" &&
      this.host.bodyAt(target).self !== undefined &&
      !this.host.bodyAt(target).self!.constructor
    ) {
      passed.push(`ptr ${this.host.loaded(pointer, "ptr")}`);
      // A method taking its object over leaves the place it was in empty, as one in Fish does.
      if (this.host.bodyAt(target).self!.owned === true)
        this.host.emit(`store ptr null, ptr ${pointer}`);
    }
    for (let i: usize = 0; i < args.length; i++) {
      const a = args[i]!;
      const part2 = this.host.inst(target).signature![i]!;
      const rustCrossing2 = rustCrossing(this.host.tables.typing, part2);
      // The value follows its type, and a constant one, such as a union's, has spaces of its own.
      const llvm = this.host.llvm(part2);
      assert(
        a.startsWith(`${llvm} `),
        `internal error: a Rust argument '${a}' isn't a '${llvm}'`,
      );
      const crossed2 = this.host.rustPass(
        rustCrossing2,
        part2,
        a.slice((llvm.length + 1) as i64),
        given,
        false,
      );
      for (const x of crossed2) passed.push(x);
    }
    const instance = this.host.tables.arenas.instanceOf(target)!;
    const gives = rustGiven(
      this.host.tables.typing,
      this.host.tables.arenas,
      instance,
    );
    const shim = shimGives(this.host.tables.typing, gives);
    const out =
      shim.out !== undefined && shim.out !== ""
        ? this.host.alloca(shim.out)
        : undefined;
    if (out !== undefined && out !== "") passed.push(`ptr ${out}`);
    const err =
      this.host.inst(target).throws !== undefined
        ? this.host.alloca("ptr")
        : undefined;
    if (err !== undefined && err !== "") {
      this.host.emit(`store ptr null, ptr ${err}`);
      passed.push(`ptr ${err}`);
    }
    const caught = this.host.alloca("ptr");
    this.host.emit(`store ptr null, ptr ${caught}`);
    passed.push(`ptr ${caught}`);
    const call = `call ${shim.returns} ${this.host.symbol(target)}(${passed.join(", ")})`;
    const result = shim.returns === "void" ? undefined : this.host.temp();
    this.unwindingWith(call, result, hooks);
    for (const g of given) this.host.rustGiveUp(g);
    const declaredStart = this.host.bodyAt(target).start;
    const declaredEnd = this.host.bodyAt(target).end;
    const where =
      at !== undefined
        ? { start: at.start, end: at.end }
        : { start: declaredStart, end: declaredEnd };
    this.rustPanic(caught, where, hooks);
    hooks.after?.(this.host);
    if (err !== undefined && err !== "") {
      const part3 = this.host.inst(target).throws!;
      this.rustErr(err, part3, at!, hooks);
    }
    if (gives === undefined) return undefined;
    const type =
      this.host.bodyAt(target).self?.constructor === true
        ? this.host.bodyAt(target).owner!
        : this.host.inst(target).returns;
    if (gives.kind !== "option")
      return gives.kind === "array" ? this.host.loaded(out!, ARRAY) : result;
    const some =
      gives.of.kind === "plain" || gives.of.kind === "array"
        ? result!
        : this.host.temp();
    if (some !== result)
      this.host.emit(`${some} = icmp ne ptr ${result!}, null`);
    let inner: string;
    if (gives.of.kind === "plain") {
      const llvm2 = this.host.llvm(gives.inner);
      inner = this.host.loaded(out!, llvm2);
    } else {
      inner =
        gives.of.kind === "array" ? this.host.loaded(out!, ARRAY) : result!;
    }
    const made = this.host.temp();
    const line = `${made} = select i1 ${some}, ${this.host.llvm(type)} ${this.host.convert(inner, gives.inner, type)}, ${this.host.llvm(type)} ${this.host.convert("zeroinitializer", "null", type)}`;
    this.host.emit(line);
    return made;
  }

  // A Rust `Err` the shim handed back, raised at the call: the Rust value itself, or Fish's
  // `Error` with the Rust error's text as its message and no frames.
  rustErr(
    this: Mut<this>,
    err: string,
    thrown: Type,
    at: Ref<Expr>,
    hooks: Ref<Hooks<H>>,
  ) {
    const [error, failed, bad, ok] = [
      this.host.temp(),
      this.host.temp(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`${error} = load ptr, ptr ${err}`);
    this.host.emit(`${failed} = icmp ne ptr ${error}, null`);
    this.host.emit(`br i1 ${failed}, label %${bad}, label %${ok}`);
    this.host.startBlock(bad);
    hooks.unwound?.(this.host);
    if (rustClassOf(this.host.tables.typing, thrown) !== undefined)
      this.host.raised(at, error);
    else {
      const fields = this.host.tables.typing
        .rec(thrown as ClassType)
        .fields.map((f) => copyField(f));
      let made = "undef";
      for (let i: usize = 0; i < fields.length; i++) {
        const f: Ref<Field> = fields[i]!;
        const v =
          f.name === "name"
            ? this.host.text("Error")
            : f.name === "message"
              ? error
              : f.name === "cause"
                ? this.host.convert("zeroinitializer", "null", f.type)
                : f.name === "#frames"
                  ? "zeroinitializer"
                  : undefined;
        assert(
          v !== undefined,
          `internal error: Error has a field '${f.name}' a Rust error doesn't fill`,
        );
        const next = this.host.temp();
        this.host.emit(
          `${next} = insertvalue ${this.host.llvm(thrown)} ${made}, ${this.host.llvm(f.type)} ${v!}, ${this.host.tables.typing.fieldSlot(thrown as ClassType, i)}`,
        );
        made = next;
      }
      this.host.raised(at, made);
    }
    this.host.startBlock(ok);
  }

  // A panic a Rust function's shim caught, raised as a Fish panic at the call, with the call's
  // `hooks` in its landing pad.
  rustPanic(
    this: Mut<this>,
    caught: string,
    at: Ref<Span>,
    hooks: Ref<Hooks<H>>,
  ) {
    const [message, failed, bad, ok] = [
      this.host.temp(),
      this.host.temp(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`${message} = load ptr, ptr ${caught}`);
    this.host.emit(`${failed} = icmp ne ptr ${message}, null`);
    this.host.emit(`br i1 ${failed}, label %${bad}, label %${ok}`);
    this.host.startBlock(bad);
    const line = `call void @fsh_rt_panic_rust(ptr ${this.host.panicAt(at)}, ptr ${message})`;
    this.unwindingWith(line, undefined, hooks);
    this.host.emit("unreachable");
    this.host.startBlock(ok);
  }
}
