import assert from "std:assert";
import { loopOwns } from "./bodies.fsh";
import { Lowering } from "./arithmetic.fsh";
import type { Expr, Span, Stmt } from "./parser.fsh";
import { ARRAY, Conversions, literalOf } from "./layout.fsh";
import { made } from "./match.fsh";
import {
  isLock,
  type ClosureType,
  integerInfo,
  type ArrayType,
  type MapType,
  type FutureType,
  type InteriorType,
  type PointerType,
  type SharedType,
  type BlockType,
  isFloat,
  isInteger,
  type ObjectType,
  type Type,
  type UnionType,
} from "./typing.fsh";
import { simpleKey } from "./typefns.fsh";
import {
  atomicOrderAt,
  defaultFailureOrder,
  llvmOrdering,
} from "./context.fsh";
import {
  type CodegenHost,
  Hooks,
  NEWEST,
  exprKey,
  keyAt,
  stmtKey,
  typeOwner,
} from "./emit.fsh";
import { Transfers } from "./transfers.fsh";
import { Futures } from "./futures.fsh";
import { Dynamic } from "./dynamic.fsh";
import { Statements } from "./statements.fsh";
import { Arrays } from "./arrays.fsh";

// Values that live behind a word: raw pointers, atomics, locks, counted and interior values,
// signals, blocks, and maps with their entries.
export class Cells<H extends CodegenHost> {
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

  statements(this: Mut<this>): Statements<H> {
    return new Statements(this.host);
  }

  arrays(this: Mut<this>): Arrays<H> {
    return new Arrays(this.host);
  }

  // A raw pointer's method: a load or a store of what it points at, volatile for a device's
  // registers, the address `n` elements along, or whether it is null.
  pointerCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): string | undefined {
    const p = this.host.valueType(callee.object) as PointerType;
    const at = this.host.value(callee.object, false);
    const result = this.host.temp();
    switch (callee.name) {
      case "read":
      case "readVolatile":
        this.host.emit(
          `${result} = load ${callee.name === "readVolatile" ? "volatile " : ""}${this.host.llvm(this.host.tables.typing.rec(p).to)}, ptr ${at}`,
        );
        return result;
      case "write":
      case "writeVolatile":
        const line = `store ${callee.name === "writeVolatile" ? "volatile " : ""}${this.host.llvm(this.host.tables.typing.rec(p).to)} ${this.host.value(e.args[0]!, false)}, ptr ${at}`;
        this.host.emit(line);
        return undefined;
      case "offset":
        const line2 = `${result} = getelementptr ${this.host.llvm(this.host.tables.typing.rec(p).to)}, ptr ${at}, i64 ${this.host.value(e.args[0]!, false)}`;
        this.host.emit(line2);
        return result;
      default:
        this.host.emit(`${result} = icmp eq ptr ${at}, null`);
        return result;
    }
  }

  // A new lock's word, free: 0, or in a debug build minus the id lock-order checking gives a
  // Lock or shared value made at `at`.
  lockWord(this: Mut<this>, checked: boolean, at: Ref<Span>): string {
    if (this.host.release || !checked) return "0";
    const word = this.host.temp();
    const site = this.host.panicAt(at);
    this.host.emit(`${word} = call i32 @fsh_rt_lock_new(ptr ${site})`);
    return word;
  }

  // A new Atomic, Cell, Lock or RwLock: what it holds, a boolean widened to a byte in an Atomic,
  // and a lock's word unlocked.
  interiorNew(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "new" }>>,
    t: InteriorType,
  ): string {
    const v = this.transfers().owned(e.args![0]!);
    const result = this.host.temp();
    if (isLock(this.host.tables.typing.rec(t))) {
      const word = this.lockWord(
        this.host.tables.typing.rec(t).which === "Lock",
        { start: e.start, end: e.end },
      );
      let free = `{ i32 0, ${this.host.llvm(this.host.tables.typing.rec(t).of)} poison }`;
      if (word !== "0") {
        free = this.host.temp();
        const line = `${free} = insertvalue ${this.host.llvm(t)} poison, i32 ${word}, 0`;
        this.host.emit(line);
      }
      const line2 = `${result} = insertvalue ${this.host.llvm(t)} ${free}, ${this.host.llvm(this.host.tables.typing.rec(t).of)} ${v}, 1`;
      this.host.emit(line2);
    } else if (
      this.host.llvm(t) !== this.host.llvm(this.host.tables.typing.rec(t).of)
    )
      this.host.emit(`${result} = zext i1 ${v} to i8`);
    else return v;
    return result;
  }

  // An Atomic's method, as one atomic instruction with the requested (or seq_cst) ordering.
  atomicCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): string | undefined {
    const t = this.host.referent(
      this.host.valueType(callee.object),
    ) as InteriorType;
    const at = this.host.receiver(callee.object, false);
    if (this.host.tables.typing.rec(t).which === "Cell") {
      const v = this.dynamic().cellCall(e, callee, t, at);
      const held = this.host.tables.typing.lowerKeepingBrands(
        this.host.tables.typing.rec(t).of,
      );
      return this.transfers().chained(e, v, held);
    }
    if (isLock(this.host.tables.typing.rec(t)))
      return this.dynamic().lockUpdate(e, t, at);
    const ty = this.host.llvm(t);
    const align = `align ${ty === "i8" ? 1 : ty === "i16" ? 2 : ty === "i32" ? 4 : 8}`;
    const byte = ty !== this.host.llvm(this.host.tables.typing.rec(t).of);
    const valueCount: usize =
      callee.name === "load" ? 0 : callee.name === "compareExchange" ? 2 : 1;
    let args: string[] = [];
    for (let i: usize = 0; i < valueCount; i++) {
      const v = this.host.value(e.args[i]!, false);
      if (!byte) {
        args.push(v);
      } else {
        const wide = this.host.temp();
        this.host.emit(`${wide} = zext i1 ${v} to i8`);
        args.push(wide);
      }
    }
    const result = this.host.temp();
    switch (callee.name) {
      case "load": {
        const ord = llvmOrdering(atomicOrderAt(e.args, 0, "seq_cst"));
        this.host.emit(
          `${result} = load atomic ${ty}, ptr ${at} ${ord}, ${align}`,
        );
        break;
      }
      case "store": {
        const ord = llvmOrdering(atomicOrderAt(e.args, 1, "seq_cst"));
        this.host.emit(
          `store atomic ${ty} ${args[0]!}, ptr ${at} ${ord}, ${align}`,
        );
        return undefined;
      }
      case "compareExchange": {
        const succRaw = atomicOrderAt(e.args, 2, "seq_cst");
        const failRaw = atomicOrderAt(e.args, 3, defaultFailureOrder(succRaw));
        const succ = llvmOrdering(succRaw);
        const fail = llvmOrdering(failRaw);
        const pair = this.host.temp();
        this.host.emit(
          `${pair} = cmpxchg ptr ${at}, ${ty} ${args[0]!}, ${ty} ${args[1]!} ${succ} ${fail}, ${align}`,
        );
        this.host.emit(`${result} = extractvalue { ${ty}, i1 } ${pair}, 0`);
        break;
      }
      default: {
        // An unsigned Atomic's max and min compare unsigned, as Rust's AtomicU64 does.
        const of = this.host.tables.typing.lower(
          this.host.tables.typing.rec(t).of,
        );
        const unsigned = typeof of === "string" && of.startsWith("u");
        const op =
          callee.name === "exchange"
            ? "xchg"
            : (callee.name === "max" || callee.name === "min") && unsigned
              ? `u${callee.name}`
              : callee.name;
        const ord = llvmOrdering(atomicOrderAt(e.args, 1, "seq_cst"));
        this.host.emit(
          `${result} = atomicrmw ${op} ptr ${at}, ${ty} ${args[0]!} ${ord}, ${align}`,
        );
      }
    }
    if (!byte) {
      const held = this.host.tables.typing.lowerKeepingBrands(
        this.host.tables.typing.rec(t).of,
      );
      return this.transfers().chained(e, result, held);
    }
    const narrow = this.host.temp();
    this.host.emit(`${narrow} = trunc i8 ${result} to i1`);
    return this.transfers().chained(e, narrow, "boolean");
  }

  // Gives up a shared value's count; the last drops the value and frees the block. An Rc's last
  // strong count gives up the strongs' weak count instead, which frees it once no Weak is left.
  dropShared(this: Mut<this>, t: SharedType): void {
    const which = this.host.tables.typing.rec(t).which;
    if (which === "Weak") {
      this.host.emit("call void @fsh_rt_weak_release(ptr %v)");
      return;
    }
    const [last, held, at, value] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    const [free, done] = [this.host.label(), this.host.label()];
    this.host.emit(
      `${last} = call i32 @fsh_rt_${which === "Rc" ? "rc" : "shared"}_release(ptr %v)`,
    );
    this.host.emit(`${held} = icmp ne i32 ${last}, 0`);
    this.host.emit(`br i1 ${held}, label %${free}, label %${done}`);
    this.host.startBlock(free);
    const line = `${at} = getelementptr ${this.dynamic().sharedBlock(t)}, ptr %v, i32 0, i32 1, i32 1`;
    this.host.emit(line);
    const of = this.host.tables.typing.rec(t).of;
    this.host.droppedAt(at, value, of);
    this.host.emit(
      which === "Rc"
        ? "call void @fsh_rt_weak_release(ptr %v)"
        : "call void @fsh_rt_free(ptr %v)",
    );
    this.host.emit(`br label %${done}`);
    this.host.startBlock(done);
  }

  // Takes a lock word, panicking if this thread already holds it, which would wait forever, or
  // if a task panicked holding it, which leaves it held over a value it may have half changed.
  takeLock(
    this: Mut<this>,
    word: string,
    at: Ref<Span>,
    take: string = "fsh_rt_lock",
  ): void {
    const [taken, held, poisoned] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    // A debug build checks the order a Lock is taken in against the program's other takings.
    if (take === "fsh_rt_lock" && !this.host.release) {
      const site = this.host.panicAt(at);
      this.host.emit(
        `${taken} = call i32 @fsh_rt_lock_at(ptr ${word}, ptr ${site})`,
      );
    } else this.host.emit(`${taken} = call i32 @${take}(ptr ${word})`);
    this.host.emit(`${held} = icmp eq i32 ${taken}, 1`);
    const holder =
      take === "fsh_rt_lock" ? "an `update`" : "a `read` or an `update`";
    new Lowering(this.host).panicIf(
      held,
      `this lock is already held by ${holder} running here; use the value its callback is given`,
      at,
    );
    this.host.emit(`${poisoned} = icmp eq i32 ${taken}, 2`);
    new Lowering(this.host).panicIf(
      poisoned,
      "a task panicked while holding this lock, so the value it guards may be half changed",
      at,
    );
  }

  // Marks an Rc's value read or changed for a callback, panicking where the two would overlap.
  borrowRc(
    this: Mut<this>,
    word: string,
    at: Ref<Span>,
    reading: boolean,
  ): void {
    const [taken, changing, read] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(
      `${taken} = call i32 @fsh_rt_rc_${reading ? "read" : "write"}(ptr ${word})`,
    );
    this.host.emit(`${changing} = icmp eq i32 ${taken}, 1`);
    new Lowering(this.host).panicIf(
      changing,
      reading
        ? "this Rc's value is being changed by an `update` running here, so it can't be read until that returns"
        : "this Rc's value is already being changed by an `update` running here; use the value its callback is given",
      at,
    );
    if (reading) return;
    this.host.emit(`${read} = icmp eq i32 ${taken}, 2`);
    new Lowering(this.host).panicIf(
      read,
      "this Rc's value is being read by a `read` or a method running here, so `update` can't change it until that returns",
      at,
    );
  }

  // 'AbortSignal.any's handles and their count: a literal's, lent one by one, in a stack array,
  // and otherwise the borrowed array's own buffer.
  signalList(this: Mut<this>, list: Ref<Expr>): string {
    if (list.kind !== "array") {
      const [array, whole, buffer, length] = [
        this.host.value(list, false),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      this.host.emit(`${whole} = load ${ARRAY}, ptr ${array}`);
      this.host.emit(`${buffer} = extractvalue ${ARRAY} ${whole}, 0`);
      this.host.emit(`${length} = extractvalue ${ARRAY} ${whole}, 1`);
      return `ptr ${buffer}, i64 ${length}`;
    }
    const n = list.elements.length;
    const handles = this.host.alloca(`[${Math.max(n, 1)} x ptr]`);
    let iAt: usize = 0;
    for (const x of list.elements) {
      const i = iAt;
      iAt++;
      const [handle, at] = [this.host.temp(), this.host.temp()];
      const line = `${handle} = load ptr, ptr ${this.host.value(x!, false)}`;
      this.host.emit(line);
      this.host.emit(
        `${at} = getelementptr [${Math.max(n, 1)} x ptr], ptr ${handles}, i32 0, i32 ${i}`,
      );
      this.host.emit(`store ptr ${handle}, ptr ${at}`);
    }
    return `ptr ${handles}, i64 ${n}`;
  }

  // A wait's frame given an AbortSignal, its last argument: a count on it goes in the frame.
  signalled(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    future: FutureType,
    frame: string,
  ): string {
    if (this.host.tables.typing.leafOf.get(future)?.signal !== true)
      return frame;
    const [handle, next] = [this.host.temp(), this.host.temp()];
    const line = `${handle} = load ptr, ptr ${this.host.value(e.args.at(-1)!, false)}`;
    this.host.emit(line);
    const blockType2 = this.host.tables.typing.blockType("AbortSignal");
    const line2 = `${next} = insertvalue ${this.host.llvm(future)} ${frame}, ptr ${this.host.copied(handle, blockType2)}, ${this.host.tables.typing.rec(future).frame.length - 2}`;
    this.host.emit(line2);
    return next;
  }

  // A new `AbortError`, its message a literal.
  abortError(this: Mut<this>, type: Type): string {
    const msg = this.host.text("This operation was aborted");
    return this.host.errorStruct(type, "AbortError", msg);
  }

  // `c.signal`, another handle to a controller's signal, `signal.aborted`, and a channel's
  // `length`, `capacity` and `isClosed`.
  blockProperty(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
  ): string {
    const holder = this.host.typeAt(e.object)!;
    const handle = this.host.isRef(holder)
      ? this.host.temp()
      : this.host.value(e.object, false);
    if (this.host.isRef(holder)) {
      const line = `${handle} = load ptr, ptr ${this.host.value(e.object, false)}`;
      this.host.emit(line);
    }
    // A group's signal is a block of its own, which the group hands out counted.
    if (
      e.name === "signal" &&
      this.host.tables.typing.rec(this.host.referent(holder) as BlockType)
        .which === "TaskGroup"
    ) {
      const made = this.host.temp();
      this.host.emit(`${made} = call ptr @fsh_rt_group_signal(ptr ${handle})`);
      return made;
    }
    if (e.name === "signal") {
      const get2 = this.host.typeAt(e)!;
      return this.host.copied(handle, get2);
    }
    if (e.name === "port") {
      const port = this.host.temp();
      this.host.emit(`${port} = call i64 @fsh_rt_tcp_port(ptr ${handle})`);
      return port;
    }
    if (e.name === "length" || e.name === "capacity" || e.name === "isClosed") {
      const got = this.host.temp();
      this.host.emit(
        `${got} = call i64 @fsh_rt_channel_inspect(ptr ${handle}, i32 ${["length", "capacity", "isClosed"].indexOf(e.name)})`,
      );
      if (e.name !== "isClosed") return got;
      const closed = this.host.temp();
      this.host.emit(`${closed} = icmp ne i64 ${got}, 0`);
      return closed;
    }
    if (e.name === "reason") {
      const [raw, none, made] = [
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      this.host.emit(`${raw} = call ptr @fsh_rt_signal_reason(ptr ${handle})`);
      this.host.emit(`${none} = icmp eq ptr ${raw}, null`);
      const option = this.host.tables.typing.unionType(["string", "null"]);
      const line = `${made} = select i1 ${none}, ${this.host.llvm(option)} ${this.host.convert("zeroinitializer", "null", option)}, ${this.host.llvm(option)} ${this.host.convert(raw, "string", option)}`;
      this.host.emit(line);
      return made;
    }
    const [aborted, yes] = [this.host.temp(), this.host.temp()];
    this.host.emit(
      `${aborted} = call i32 @fsh_rt_signal_aborted(ptr ${handle})`,
    );
    this.host.emit(`${yes} = icmp ne i32 ${aborted}, 0`);
    return yes;
  }

  // `new Semaphore(n)` and `new Channel<T>(capacity)`: a block in the runtime with one count.
  blockNew(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "new" }>>,
    t: BlockType,
  ): string {
    const made = this.host.temp();
    if (this.host.tables.typing.rec(t).which === "AbortController") {
      this.host.emit(`${made} = call ptr @fsh_rt_signal_new()`);
      return made;
    }
    // `new Channel<T>()` is unbounded, which the runtime takes a capacity of 0 for.
    if (e.args === undefined || e.args.length === 0) {
      const [end, size] = [this.host.temp(), this.host.temp()];
      this.host.emit(
        `${end} = getelementptr ${this.host.llvm(this.host.tables.typing.rec(t).of)}, ptr null, i64 1`,
      );
      this.host.emit(`${size} = ptrtoint ptr ${end} to i64`);
      const drop = this.dynamic().elementDrop(
        this.host.tables.typing.rec(t).of,
      );
      this.host.emit(
        `${made} = call ptr @fsh_rt_channel_new(i64 0, i64 ${size}, ptr ${drop})`,
      );
      return made;
    }
    const n = this.host.value(e.args![0]!, false);
    if (this.host.tables.typing.rec(t).which === "Semaphore") {
      const negative = this.host.temp();
      this.host.emit(`${negative} = icmp slt i64 ${n}, 0`);
      new Lowering(this.host).panicIf(
        negative,
        "a semaphore's number of slots can't be negative",
        { start: e.start, end: e.end },
      );
      this.host.emit(`${made} = call ptr @fsh_rt_semaphore_new(i64 ${n})`);
      return made;
    }
    const small = this.host.temp();
    this.host.emit(`${small} = icmp slt i64 ${n}, 1`);
    new Lowering(this.host).panicIf(
      small,
      "a channel's capacity must be at least 1",
      { start: e.start, end: e.end },
    );
    // The ring is allocated whole, so its size in bytes must fit.
    // ponytail: the ring is allocated up front, grow it on demand if large capacities matter
    const [end, size, wide, most, large] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(
      `${end} = getelementptr ${this.host.llvm(this.host.tables.typing.rec(t).of)}, ptr null, i64 1`,
    );
    this.host.emit(`${size} = ptrtoint ptr ${end} to i64`);
    this.host.emit(`${wide} = icmp eq i64 ${size}, 0`);
    this.host.emit(`${most} = select i1 ${wide}, i64 1, i64 ${size}`);
    const limit = this.host.temp();
    this.host.emit(`${limit} = udiv i64 ${(1n << 47n).toString()}, ${most}`);
    this.host.emit(`${large} = icmp sgt i64 ${n}, ${limit}`);
    new Lowering(this.host).panicIf(
      large,
      "a channel's capacity is too large to allocate",
      { start: e.start, end: e.end },
    );
    const line = `${made} = call ptr @fsh_rt_channel_new(i64 ${n}, i64 ${size}, ptr ${this.dynamic().elementDrop(this.host.tables.typing.rec(t).of)})`;
    this.host.emit(line);
    return made;
  }

  // The byte offset of part `i` of an LLVM struct type, or with no `i`, the type's size.
  offsetOf(this: Mut<this>, type: string, i?: usize): string {
    const [at, n] = [this.host.temp(), this.host.temp()];
    this.host.emit(
      i === undefined
        ? `${at} = getelementptr ${type}, ptr null, i64 1`
        : `${at} = getelementptr ${type}, ptr null, i64 0, i32 ${i}`,
    );
    this.host.emit(`${n} = ptrtoint ptr ${at} to i64`);
    return n;
  }

  // A float key as JavaScript's SameValueZero sees it: `-0` becomes `+0`, which adding `+0` does.
  sameValueZero(this: Mut<this>, v: string, key: Type): string {
    const k = this.host.tables.typing.lower(key);
    if (!isFloat(k)) return v;
    const zeroed = this.host.temp();
    this.host.emit(`${zeroed} = fadd ${this.host.llvm(k)} ${v}, 0.0`);
    return zeroed;
  }

  // A key as the runtime hashes and compares it: a string's pointer, an integer widened to 64
  // bits, a float's bits with every NaN one NaN, or the index of the first of a union's
  // members equal to its own.
  // A string or a bigint: a value whose copies are references counted on one block.
  counted(this: Mut<this>, t: Type): boolean {
    const k = this.host.tables.typing.lower(t);
    return k === "string" || k === "bigint";
  }

  keyBits(this: Mut<this>, v: string, key: Type): string {
    // A tuple, class or enum key is hashed and compared through its own functions, from its address.
    if (!simpleKey(this.host.tables.typing, key)) {
      const [slot, bits] = [
        this.host.alloca(this.host.llvm(key)),
        this.host.temp(),
      ];
      this.host.emit(`store ${this.host.llvm(key)} ${v}, ptr ${slot}`);
      this.host.emit(`${bits} = ptrtoint ptr ${slot} to i64`);
      return bits;
    }
    const k = this.host.tables.typing.lower(key);
    if (isFloat(k)) {
      const [wide, raw, nan, bits] = [
        k === "f64" ? this.sameValueZero(v, key) : this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      if (k === "f32") {
        const line = `${wide} = fpext float ${this.sameValueZero(v, key)} to double`;
        this.host.emit(line);
      }
      this.host.emit(`${raw} = bitcast double ${wide} to i64`);
      this.host.emit(`${nan} = fcmp uno double ${wide}, 0.0`);
      this.host.emit(
        `${bits} = select i1 ${nan}, i64 ${0x7ff8000000000000n}, i64 ${raw}`,
      );
      return bits;
    }
    if (k === "string") {
      const bits = this.host.temp();
      this.host.emit(`${bits} = ptrtoint ptr ${v} to i64`);
      return bits;
    }
    if (k === "symbol") return v;
    if (isInteger(k)) {
      if (integerInfo(k).bits === 64) return v;
      const bits = this.host.temp();
      this.host.emit(
        `${bits} = ${integerInfo(k).signed ? "sext" : "zext"} ${this.host.llvm(k)} ${v} to i64`,
      );
      return bits;
    }
    if (this.host.kindOf(k) === "union") {
      const [tag, bits] = [this.host.temp(), this.host.temp()];
      this.host.emit(`${tag} = extractvalue ${this.host.llvm(k)} ${v}, 0`);
      this.host.emit(`${bits} = zext i32 ${tag} to i64`);
      return this.firstEqual(bits, k as UnionType);
    }
    return "0";
  }

  // The index of the first member of `union`, all literals, holding the value the member at `index`
  // does, as two enums' members may: equal keys are one key.
  firstEqual(this: Mut<this>, index: string, union: UnionType): string {
    const members = this.host.tables.typing.rec(union).members.slice();
    let first = index;
    let seen = new Map<string, usize>();
    for (let i: usize = 0; i < members.length; i++) {
      const value = literalOf(this.host.tables.typing, members[i]!)!;
      const same = seen.get(value);
      if (same === undefined) {
        seen.set(value, i);
        continue;
      }
      const [is, next] = [this.host.temp(), this.host.temp()];
      this.host.emit(`${is} = icmp eq i64 ${index}, ${i}`);
      this.host.emit(`${next} = select i1 ${is}, i64 ${same}, i64 ${first}`);
      first = next;
    }
    return first;
  }

  // `new Map<K, V>()` and `new Set<T>()`: an empty table, told how to drop its keys and values.
  // With `from`, the array whose pairs or members it takes over, a later key replacing an earlier.
  mapNew(this: Mut<this>, t: MapType, from: Ref<Expr> | undefined): string {
    // The array runs first, so a panic in it has no table to leave behind.
    const whole = from !== undefined ? this.transfers().owned(from) : undefined;
    const made = this.emptyMap(t);
    if (from === undefined || whole === undefined || whole === "") return made;
    const fromType = this.host.coercionAt(from) ?? this.host.typeAt(from);
    const array = this.host.tables.typing.rec(fromType as ArrayType);
    const et = this.host.llvm(array.element);
    const [data, length] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${data} = extractvalue ${ARRAY} ${whole}, 0`);
    this.host.emit(`${length} = extractvalue ${ARRAY} ${whole}, 1`);
    this.arrays().elements(array.element, data, length, (cg, at, _i) => {
      const element = cg.temp();
      cg.emit(`${element} = load ${et}, ptr ${at}`);
      if (cg.tables.typing.rec(t).set) {
        new Cells(cg).inserted(t, made, element, undefined);
        return;
      }
      const [key, v] = [cg.temp(), cg.temp()];
      const pair = array.element as ObjectType;
      cg.emit(
        `${key} = extractvalue ${et} ${element}, ${cg.tables.typing.fieldPath(pair, "0").join(", ")}`,
      );
      cg.emit(
        `${v} = extractvalue ${et} ${element}, ${cg.tables.typing.fieldPath(pair, "1").join(", ")}`,
      );
      new Cells(cg).inserted(t, made, key, v);
    });
    this.arrays().freeBuffer(fromType as ArrayType, whole, data);
    return made;
  }

  emptyMap(this: Mut<this>, t: MapType): string {
    const entry = this.host.entryType(t);
    const [size, keyAt, valueAt] = [
      this.offsetOf(entry),
      this.offsetOf(entry, 3),
      this.offsetOf(entry, 4),
    ];
    const drop = (cg: Mut<H>, part: Type) =>
      cg.needsDrop(part) ? new Dynamic(cg).elementDrop(part) : "null";
    const made = this.host.temp();
    const chosen =
      this.host.tables.typing.lower(this.host.tables.typing.rec(t).key) ===
      "string"
        ? 1
        : 0;
    const part2 = this.host.tables.typing.rec(t).key;
    const drop2 = drop(this.host, part2);
    const value = this.host.tables.typing.rec(t).value;
    const drop3 = this.host.tables.typing.rec(t).set
      ? "null"
      : drop(this.host, value);
    const line = `${made} = call ptr @fsh_rt_map_new(i64 ${size}, i64 ${keyAt}, i64 ${valueAt}, i32 ${chosen}, ptr ${drop2}, ptr ${drop3})`;
    this.host.emit(line);
    if (!simpleKey(this.host.tables.typing, part2)) {
      const [hash, same] = this.keyFunctions(part2);
      this.host.emit(
        `call void @fsh_rt_map_keyed(ptr ${made}, ptr ${hash}, ptr ${same})`,
      );
    }
    return made;
  }

  // The hash and the comparison of a tuple, class or enum key: `@fsh.key.hash.*` takes a key's
  // address and the hash it adds the key to, `@fsh.key.same.*` a stored key's address and a
  // looked-up one's, and gives 1 when they are equal.
  keyFunctions(this: Mut<this>, key: Type): [string, string] {
    const t = this.host.llvm(key);
    const described = this.host.tables.typing.described(key);
    const shape = `key.hash ${typeOwner(key)}`;
    const known = this.host.glueByShape.get(shape);
    const id = known ?? this.host.stableId("key.hash", described, shape);
    const [hash, same] = [`@fsh.key.hash.${id}`, `@fsh.key.same.${id}`];
    if (known !== undefined) return [hash, same];
    this.host.glueByShape.set(shape, id);
    let saved = this.host.setAside();
    const k = this.host.temp();
    this.host.emit(`${k} = load ${t}, ptr %k`);
    this.hashed(k, key);
    this.host.emit("ret void");
    this.defined(`define internal void ${hash}(ptr %k, ptr %h) {`);
    this.host.takeUp(saved);
    saved = this.host.setAside();
    const [a, b, wide] = [this.host.temp(), this.host.temp(), this.host.temp()];
    this.host.emit(`${a} = load ${t}, ptr %a`);
    this.host.emit(`${b} = load ${t}, ptr %b`);
    const equal = new Conversions(this.host).equals(a, key, b, key);
    this.host.emit(`${wide} = zext i1 ${equal} to i32`);
    this.host.emit(`ret i32 ${wide}`);
    this.defined(`define internal i32 ${same}(ptr %a, ptr %b) {`);
    this.host.takeUp(saved);
    return [hash, same];
  }

  // Writes out the function set aside for, under `header`.
  defined(this: Mut<this>, header: string): void {
    this.host.out.push(header);
    this.host.out.push("entry:");
    for (const line of this.host.allocas) this.host.out.push(line);
    for (const line of this.host.body) this.host.out.push(line);
    this.host.out.push("}");
    this.host.out.push("");
  }

  // Adds each part of a value of `type` in turn to the hash at `%h`: a compound value through the
  // function made for its type, which a type holding itself calls again. A `loose` union's numbers
  // hash as the same numbers held as other kinds do.
  hashed(this: Mut<this>, v: string, type: Type, loose = false): void {
    const t = this.host.tables.typing.lower(type);
    if (t === "null") return;
    if (t === "string") {
      this.host.emit(`call void @fsh_rt_key_text(ptr %h, ptr ${v})`);
      return;
    }
    if (t === "boolean") {
      const x = this.host.temp();
      this.host.emit(`${x} = zext i1 ${v} to i64`);
      this.mixed(x);
      return;
    }
    if (t === "symbol") {
      this.mixed(v);
      return;
    }
    if (isInteger(t)) {
      const info = integerInfo(t);
      if (info.bits === 64) {
        this.mixed(v);
        return;
      }
      if (info.bits < 64) {
        const x = this.host.temp();
        this.host.emit(
          `${x} = ${info.signed ? "sext" : "zext"} ${this.host.llvm(t)} ${v} to i64`,
        );
        this.mixed(x);
        return;
      }
      const [low, shifted, high] = [
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      this.host.emit(`${low} = trunc i128 ${v} to i64`);
      this.host.emit(`${shifted} = lshr i128 ${v}, 64`);
      this.host.emit(`${high} = trunc i128 ${shifted} to i64`);
      this.mixed(low);
      this.mixed(high);
      return;
    }
    if (
      typeof t === "string" ||
      this.host.tables.typing.rec(t).kind === "literal"
    )
      return;
    const ll = this.host.llvm(t);
    const described = this.host.tables.typing.described(t);
    const shape = `hash${loose ? " loose" : ""} ${typeOwner(t)}`;
    let name = this.host.glueByShape.get(shape);
    if (name === undefined) {
      const made = `@fsh.hash.${this.host.stableId("hash", described, shape)}`;
      name = made;
      this.host.glueByShape.set(shape, made);
      const saved = this.host.setAside();
      this.hashParts("%v", t, loose);
      this.host.emit("ret void");
      this.defined(`define internal void ${made}(ptr %h, ${ll} %v) {`);
      this.host.takeUp(saved);
    }
    this.host.emit(`call void ${name}(ptr %h, ${ll} ${v})`);
  }

  // Adds a compound value's parts to the hash at `%h`: a union's member index then what it holds,
  // or an object's, an instance's or an enum member's fields, a base first.
  hashParts(
    this: Mut<this>,
    v: string,
    t: Exclude<Type, string>,
    loose: boolean,
  ): void {
    const r = this.host.tables.typing.rec(t);
    const ll = this.host.llvm(t);
    if (r.kind === "recursive") {
      const x = this.host.temp();
      this.host.emit(`${x} = load ${this.host.llvm(r.of)}, ptr ${v}`);
      this.hashed(x, r.of, loose);
      return;
    }
    if (r.kind === "union") {
      // Equal values hash alike, so where two members may hold one value it is hashed without the
      // member: a literal as the value it stands for, and every number as an i128.
      const apart = !loose && new Conversions(this.host).apart(t as UnionType);
      if (apart) {
        const [tag, wide] = [this.host.temp(), this.host.temp()];
        this.host.emit(`${tag} = extractvalue ${ll} ${v}, 0`);
        this.host.emit(`${wide} = zext i32 ${tag} to i64`);
        this.mixed(wide);
      }
      const u = new Conversions(this.host).branch(v, t as UnionType, "u64");
      for (let i: usize = 0; i < u.members.length; i++) {
        const m = u.members[i]!;
        const base = this.host.tables.typing.plainOf(m);
        if (!apart && typeof base === "string" && base !== "null") {
          const part = new Conversions(this.host).arm(u, i, v, t as UnionType);
          const x = new Conversions(this.host).convert(part, m, base);
          if (isInteger(base)) {
            const wide = new Conversions(this.host).wide(x, base);
            this.hashed(wide, "i128");
          } else this.hashed(x, base);
        } else if (
          this.host.kindOf(m) === "literal" ||
          this.host.llvm(m) === "{}"
        ) {
          this.host.startBlock(u.cases[i]!);
        } else {
          const part = new Conversions(this.host).arm(u, i, v, t as UnionType);
          this.hashed(part, m, !apart && this.host.kindOf(m) === "recursive");
        }
        this.host.emit(`br label %${u.end}`);
      }
      this.host.startBlock(u.end);
      return;
    }
    if (r.kind !== "object" && r.kind !== "class" && r.kind !== "variant") {
      assert(
        false,
        `internal error: a '${this.host.tables.typing.show(t)}' key has no hash`,
      );
      return;
    }
    for (const [part, i] of this.host.parts(t)) {
      const x = this.host.temp();
      this.host.emit(`${x} = extractvalue ${ll} ${v}, ${i}`);
      this.hashed(x, part);
    }
  }

  mixed(this: Mut<this>, x: string): void {
    this.host.emit(`call void @fsh_rt_key_word(ptr %h, i64 ${x})`);
  }

  // Puts an owned key, and for a Map its owned value, into the table: a key already there keeps
  // its first copy and its place in the order, as JavaScript's does, and its old value is dropped.
  // With `keep`, a key already there keeps its value and `v` is dropped. Gives the entry.
  inserted(
    this: Mut<this>,
    t: MapType,
    map: string,
    key: string,
    v: string | undefined,
    keep: boolean = false,
  ): string {
    const entry = this.host.entryType(t);
    const [kt, vt] = [
      this.host.llvm(this.host.tables.typing.rec(t).key),
      this.host.llvm(this.host.tables.typing.rec(t).value),
    ];
    const valueAt = (cg: Mut<H>, at: string) => {
      const slot = cg.temp();
      cg.emit(`${slot} = getelementptr ${entry}, ptr ${at}, i64 0, i32 4`);
      return slot;
    };
    const [found, at, was, there, replace, fresh, done] = [
      this.host.alloca("i32"),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    const line = `${at} = call ptr @fsh_rt_map_insert(ptr ${map}, i64 ${this.keyBits(key, this.host.tables.typing.rec(t).key)}, ptr ${found})`;
    this.host.emit(line);
    this.host.emit(`${was} = load i32, ptr ${found}`);
    this.host.emit(`${there} = icmp ne i32 ${was}, 0`);
    this.host.emit(`br i1 ${there}, label %${replace}, label %${fresh}`);
    this.host.startBlock(replace);
    this.host.dispose(key, this.host.tables.typing.rec(t).key);
    if (v !== undefined && keep)
      this.host.dispose(v, this.host.tables.typing.rec(t).value);
    else if (v !== undefined) {
      const [slot, old] = [valueAt(this.host, at), this.host.temp()];
      this.host.emit(`${old} = load ${vt}, ptr ${slot}`);
      this.host.emit(`store ${vt} ${v}, ptr ${slot}`);
      this.host.dispose(old, this.host.tables.typing.rec(t).value);
    }
    this.host.emit(`br label %${done}`);
    this.host.startBlock(fresh);
    const keySlot = this.host.temp();
    this.host.emit(
      `${keySlot} = getelementptr ${entry}, ptr ${at}, i64 0, i32 3`,
    );
    const line2 = `store ${kt} ${this.sameValueZero(key, this.host.tables.typing.rec(t).key)}, ptr ${keySlot}`;
    this.host.emit(line2);
    if (v !== undefined) {
      const line3 = `store ${vt} ${v}, ptr ${valueAt(this.host, at)}`;
      this.host.emit(line3);
    }
    this.host.emit(`br label %${done}`);
    this.host.startBlock(done);
    return at;
  }

  // A copy of the map in %v: the table copied whole, then each live entry's value and key copied
  // in place. A value's copy may panic, and the copy so far goes with it.
  copyMap(this: Mut<this>, t: MapType): string {
    const entry = this.host.entryType(t);
    const [copy, used, index] = [
      this.host.temp(),
      this.host.temp(),
      this.host.alloca("i64"),
    ];
    this.host.emit(`${copy} = call ptr @fsh_rt_map_copy(ptr %v)`);
    this.host.emit(`${used} = call i64 @fsh_rt_map_used(ptr ${copy})`);
    const first = this.host.temp();
    this.host.emit(`${first} = call i64 @fsh_rt_map_first(ptr ${copy})`);
    this.host.emit(`store i64 ${first}, ptr ${index}`);
    const [head, body, live, next, done] = [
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
    this.host.emit(`${more} = icmp ult i64 ${i}, ${used}`);
    this.host.emit(`br i1 ${more}, label %${body}, label %${done}`);
    this.host.startBlock(body);
    const [at, state, copying] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${at} = call ptr @fsh_rt_map_at(ptr ${copy}, i64 ${i})`);
    this.host.emit(`${state} = load i64, ptr ${at}`);
    this.host.emit(`${copying} = icmp eq i64 ${state}, 3`);
    this.host.emit(`br i1 ${copying}, label %${live}, label %${next}`);
    this.host.startBlock(live);
    if (
      !this.host.tables.typing.rec(t).set &&
      this.host.needsDrop(this.host.tables.typing.rec(t).value)
    ) {
      const [slot, v] = [this.host.temp(), this.host.temp()];
      const vt = this.host.llvm(this.host.tables.typing.rec(t).value);
      this.host.emit(
        `${slot} = getelementptr ${entry}, ptr ${at}, i64 0, i32 4`,
      );
      this.host.emit(`${v} = load ${vt}, ptr ${slot}`);
      const held = this.host.recOf(this.host.tables.typing.rec(t).value);
      if (
        held !== undefined &&
        held.kind !== "handle" &&
        held.kind !== "interior" &&
        held.kind !== "pattern" &&
        held.kind !== "brand"
      ) {
        const value = this.host.tables.typing.rec(t).value;
        const made = this.statements().copiedWhole(
          v,
          value as Exclude<Type, string>,
          (cg: Mut<H>) => cg.emit(`call void @fsh_rt_map_free(ptr ${copy})`),
        );
        this.host.emit(`store ${vt} ${made}, ptr ${slot}`);
      } else {
        const line2 = `store ${vt} ${this.host.copied(v, this.host.tables.typing.rec(t).value)}, ptr ${slot}`;
        this.host.emit(line2);
      }
    }
    const [keySlot, k] = [this.host.temp(), this.host.temp()];
    const kt = this.host.llvm(this.host.tables.typing.rec(t).key);
    this.host.emit(
      `${keySlot} = getelementptr ${entry}, ptr ${at}, i64 0, i32 3`,
    );
    this.host.emit(`${k} = load ${kt}, ptr ${keySlot}`);
    const key = this.host.copied(k, this.host.tables.typing.rec(t).key);
    this.host.emit(`store ${kt} ${key}, ptr ${keySlot}`);
    const line3 = `call void @fsh_rt_map_copied(ptr ${copy}, i64 ${i}, i64 ${this.keyBits(key, this.host.tables.typing.rec(t).key)})`;
    this.host.emit(line3);
    this.host.emit(`br label %${next}`);
    this.host.startBlock(next);
    const after = this.host.temp();
    this.host.emit(`${after} = add i64 ${i}, 1`);
    this.host.emit(`store i64 ${after}, ptr ${index}`);
    this.host.emit(`br label %${head}`);
    this.host.startBlock(done);
    return copy;
  }

  // A Map's or a Set's method on the table its receiver holds. `set` and `add` give the receiver
  // back, a `Mut` borrow of where the table lives.
  mapCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): string | undefined {
    const t = this.host.valueType(callee.object) as MapType;
    const entry = this.host.entryType(t);
    const at = this.host.receiver(callee.object, false);
    const map = this.host.temp();
    this.host.emit(`${map} = load ptr, ptr ${at}`);
    const [kt, vt] = [
      this.host.llvm(this.host.tables.typing.rec(t).key),
      this.host.tables.typing.rec(t).set
        ? "{}"
        : this.host.llvm(this.host.tables.typing.rec(t).value),
    ];
    const part = (cg: Mut<H>, e: string, i: 3 | 4) => {
      const slot = cg.temp();
      cg.emit(`${slot} = getelementptr ${entry}, ptr ${e}, i64 0, i32 ${i}`);
      return slot;
    };
    const load = (cg: Mut<H>, type: string, slot: string) => {
      const v = cg.temp();
      cg.emit(`${v} = load ${type}, ptr ${slot}`);
      return v;
    };
    const name = callee.name;
    if (name === "clear") {
      this.host.emit(`call void @fsh_rt_map_clear(ptr ${map})`);
      return undefined;
    }
    if (name === "keys" || name === "values" || name === "entries")
      return this.listed(e, name, t, map);
    if (name === "forEach") return this.eachEntry(e, t, map);
    // A string or bigint key only looked up is read where it is, since nothing runs between the
    // read and the lookup. Any other key is owned for the call: kept when it goes in, dropped once
    // it has been looked up. A panic in the value's argument drops the key made before it.
    const looked =
      e.args.length > 0 &&
      name !== "set" &&
      name !== "add" &&
      name !== "getOrInsert" &&
      name !== "getOrInsertComputed" &&
      !this.host.fresh(e.args[0]!) &&
      this.counted(this.host.valueType(e.args[0]!)) &&
      this.counted(this.host.tables.typing.rec(t).key);
    const pair: [string, string | undefined] = looked
      ? [this.host.value(e.args[0]!, false), undefined]
      : this.transfers().delivered<[string, string | undefined]>(
          (cg): [string, string | undefined] => {
            const owned2 = new Transfers(cg).owned(e.args[0]!);
            const hand2 = new Transfers(cg).hand(
              owned2,
              cg.tables.typing.rec(t).key,
            );
            if (name !== "set" && name !== "getOrInsert")
              return [hand2, undefined];
            const owned3 = new Transfers(cg).owned(e.args[1]!);
            return [
              hand2,
              new Transfers(cg).hand(owned3, cg.tables.typing.rec(t).value),
            ];
          },
        );
    const [key, given] = pair;
    if (name === "set" || name === "add") {
      this.inserted(t, map, key, given);
      return at;
    }
    // `getOrInsert(k, v)`: the entry's value, `v` going in only when `k` wasn't there.
    if (name === "getOrInsert") {
      const kept = this.inserted(t, map, key, given, true);
      return part(this.host, kept, 4);
    }
    if (name === "getOrInsertComputed") return this.computed(e, t, map, key);
    const bits = this.keyBits(key, this.host.tables.typing.rec(t).key);
    if (name === "delete") {
      const [gone, removed, drop, done] = [
        this.host.temp(),
        this.host.temp(),
        this.host.label(),
        this.host.label(),
      ];
      this.host.emit(
        `${gone} = call ptr @fsh_rt_map_remove(ptr ${map}, i64 ${bits})`,
      );
      if (!looked) this.host.dispose(key, this.host.tables.typing.rec(t).key);
      this.host.emit(`${removed} = icmp ne ptr ${gone}, null`);
      this.host.emit(`br i1 ${removed}, label %${drop}, label %${done}`);
      this.host.startBlock(drop);
      const part2 = part(this.host, gone, 3);
      const load2 = load(this.host, kt, part2);
      this.host.dispose(load2, this.host.tables.typing.rec(t).key);
      if (!this.host.tables.typing.rec(t).set) {
        const part3 = part(this.host, gone, 4);
        const load3 = load(this.host, vt, part3);
        this.host.dispose(load3, this.host.tables.typing.rec(t).value);
      }
      this.host.emit(`br label %${done}`);
      this.host.startBlock(done);
      return removed;
    }
    const [i, there] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${i} = call i64 @fsh_rt_map_find(ptr ${map}, i64 ${bits})`);
    if (!looked) this.host.dispose(key, this.host.tables.typing.rec(t).key);
    this.host.emit(`${there} = icmp sge i64 ${i}, 0`);
    if (name === "has") return there;
    const [hit, miss, done] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    // `update(k, f)`: the arrow called once with the value to change, when the key is there.
    if (name === "update") {
      const callback: Ref<Expr> = e.args[1]!;
      const closure = this.host.typeAt(callback) as ClosureType;
      const env = this.host.alloca(this.host.llvm(closure));
      const line = `store ${this.host.llvm(closure)} ${this.transfers().owned(callback)}, ptr ${env}`;
      this.host.emit(line);
      if (this.host.tables.entryUpdates.has(e)) {
        const gone = this.host.temp();
        this.host.emit(`${gone} = xor i1 ${there}, true`);
        new Lowering(this.host).panicIf(
          gone,
          "called `Option::unwrap()` on a `None` value",
          { start: e.start, end: e.end },
        );
      }
      this.host.emit(`br i1 ${there}, label %${hit}, label %${done}`);
      this.host.startBlock(hit);
      const found = this.host.temp();
      this.host.emit(
        `${found} = call ptr @fsh_rt_map_at(ptr ${map}, i64 ${i})`,
      );
      const target = this.host.callOf(callback)!;
      const slice2 = [`ptr ${part(this.host, found, 4)}`].slice(
        0,
        this.host.bodyAt(target).params.length as i64,
      );
      const part5 = new Hooks<H>(undefined, move (cg: Mut<H>) =>
        new Dynamic(cg).dropStashed(env, closure),
      );
      const gives = this.transfers().invoke(
        target,
        env,
        slice2,
        exprKey(e),
        part5,
      );
      if (
        gives !== undefined &&
        this.host.needsDrop(this.host.tables.typing.rec(closure).returns)
      )
        this.host.dispose(gives, this.host.tables.typing.rec(closure).returns);
      this.host.emit(`br label %${done}`);
      this.host.startBlock(done);
      this.dynamic().dropStashed(env, closure);
      return there;
    }
    // `get`: a clone of the value, or nothing.
    const option = this.host.tables.typing.unionType([
      this.host.tables.typing.rec(t).value,
      "null",
    ]);
    const out = this.host.alloca(this.host.llvm(option));
    this.host.emit(`br i1 ${there}, label %${hit}, label %${miss}`);
    this.host.startBlock(hit);
    const found = this.host.temp();
    this.host.emit(`${found} = call ptr @fsh_rt_map_at(ptr ${map}, i64 ${i})`);
    const part4 = part(this.host, found, 4);
    const load4 = load(this.host, vt, part4);
    const copied2 = this.host.copied(
      load4,
      this.host.tables.typing.rec(t).value,
    );
    const line2 = `store ${this.host.llvm(option)} ${this.host.convert(copied2, this.host.tables.typing.rec(t).value, option)}, ptr ${out}`;
    this.host.emit(line2);
    this.host.emit(`br label %${done}`);
    this.host.startBlock(miss);
    const line3 = `store ${this.host.llvm(option)} ${this.host.convert("zeroinitializer", "null", option)}, ptr ${out}`;
    this.host.emit(line3);
    this.host.emit(`br label %${done}`);
    this.host.startBlock(done);
    const llvm2 = this.host.llvm(option);
    const v = load(this.host, llvm2, out);
    if (!this.host.typed(e) && this.host.needsDrop(option))
      this.host.pending.push({ v, type: option });
    return v;
  }

  // `getOrInsertComputed(k, f)`: the entry's value, `f` called with the key only when it is
  // missing and what it gives inserted. A throw from `f` drops the key and the closure.
  private computed(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    t: MapType,
    map: string,
    key: string,
  ): string {
    const entry = this.host.entryType(t);
    const keyType = this.host.tables.typing.rec(t).key;
    const valueType = this.host.tables.typing.rec(t).value;
    const kt = this.host.llvm(keyType);
    const callback: Ref<Expr> = e.args[1]!;
    const closure = this.host.typeAt(callback) as ClosureType;
    const env = this.host.alloca(this.host.llvm(closure));
    const line = `store ${this.host.llvm(closure)} ${this.transfers().owned(callback)}, ptr ${env}`;
    this.host.emit(line);
    const [i, there, out] = [
      this.host.temp(),
      this.host.temp(),
      this.host.alloca("ptr"),
    ];
    const [hit, miss, done] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    const bits = this.keyBits(key, keyType);
    this.host.emit(`${i} = call i64 @fsh_rt_map_find(ptr ${map}, i64 ${bits})`);
    this.host.emit(`${there} = icmp sge i64 ${i}, 0`);
    this.host.emit(`br i1 ${there}, label %${hit}, label %${miss}`);
    this.host.startBlock(hit);
    this.host.dispose(key, keyType);
    const [found, slot] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${found} = call ptr @fsh_rt_map_at(ptr ${map}, i64 ${i})`);
    this.host.emit(
      `${slot} = getelementptr ${entry}, ptr ${found}, i64 0, i32 4`,
    );
    this.host.emit(`store ptr ${slot}, ptr ${out}`);
    this.host.emit(`br label %${done}`);
    this.host.startBlock(miss);
    const target = this.host.callOf(callback)!;
    const given = this.host.tables.typing.rec(closure).params;
    let passed: string[] = [];
    if (given.length > 0 && this.host.isRef(given[0]!)) {
      const held = this.host.alloca(kt);
      this.host.emit(`store ${kt} ${key}, ptr ${held}`);
      passed.push(`ptr ${held}`);
    } else if (given.length > 0) {
      // The callback drops the key it takes, and the map keeps this one.
      const copy = this.host.copied(key, keyType);
      passed.push(
        `${this.host.llvm(given[0]!)} ${this.host.convert(copy, keyType, given[0]!)}`,
      );
    }
    const hooks = new Hooks<H>(undefined, move (cg: Mut<H>) => {
      cg.dispose(key, keyType);
      new Dynamic(cg).dropStashed(env, closure);
    });
    const returns = this.host.tables.typing.rec(closure).returns;
    const args = passed.slice(0, this.host.bodyAt(target).params.length as i64);
    const gives = this.transfers().invoke(target, env, args, exprKey(e), hooks);
    // A callback giving nothing gives `undefined`.
    const made = gives ?? "zeroinitializer";
    const v = this.transfers().resultAs(made, returns, valueType, {
      start: callback.start,
      end: callback.end,
    });
    const fresh = this.inserted(t, map, key, v, true);
    const madeSlot = this.host.temp();
    this.host.emit(
      `${madeSlot} = getelementptr ${entry}, ptr ${fresh}, i64 0, i32 4`,
    );
    this.host.emit(`store ptr ${madeSlot}, ptr ${out}`);
    this.host.emit(`br label %${done}`);
    this.host.startBlock(done);
    this.dynamic().dropStashed(env, closure);
    const v2 = this.host.temp();
    this.host.emit(`${v2} = load ptr, ptr ${out}`);
    return v2;
  }

  // `r[k] ??= v` or `r.k ??= v` on a dictionary: looks up `k` once, evaluates and inserts `v`
  // only when the entry is missing or holds `null`, and returns a pointer to the entry's value
  // (or loads it when the expression gives a Copy value).
  dictNullishAssign(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "assign" }>>,
    target: Ref<Extract<Expr, { kind: "index" | "member" }>>,
    t: MapType,
    wantPtr: boolean,
  ): string {
    const entry = this.host.entryType(t);
    const keyType = this.host.tables.typing.rec(t).key;
    const valueType = this.host.tables.typing.rec(t).value;
    const exprType = this.host.typeAt(e)!;
    const isRef = this.host.isRef(exprType);
    const resultType = isRef ? this.host.referent(exprType) : exprType;
    const at = this.host.receiver(target.object, false);
    const map = this.host.temp();
    this.host.emit(`${map} = load ptr, ptr ${at}`);
    const key =
      target.kind === "index"
        ? this.transfers().delivered<string>((cg) => {
            const owned = new Transfers(cg).owned(target.index);
            return new Transfers(cg).hand(owned, keyType);
          })
        : this.host.text(target.name);
    const [i, there, out] = [
      this.host.temp(),
      this.host.temp(),
      this.host.alloca("ptr"),
    ];
    const [hit, miss, done] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    const bits = this.keyBits(key, keyType);
    this.host.emit(`${i} = call i64 @fsh_rt_map_find(ptr ${map}, i64 ${bits})`);
    this.host.emit(`${there} = icmp sge i64 ${i}, 0`);
    this.host.emit(`br i1 ${there}, label %${hit}, label %${miss}`);
    this.host.startBlock(hit);
    const [found, slot] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${found} = call ptr @fsh_rt_map_at(ptr ${map}, i64 ${i})`);
    this.host.emit(
      `${slot} = getelementptr ${entry}, ptr ${found}, i64 0, i32 4`,
    );
    const loweredValue = this.host.tables.typing.lower(valueType);
    if (this.host.tables.typing.isOption(loweredValue)) {
      const present = this.host.label();
      const cur = this.host.temp();
      this.host.emit(`${cur} = load ${this.host.llvm(valueType)}, ptr ${slot}`);
      const isNull = new Conversions(this.host).holds(
        cur,
        valueType as UnionType,
        ["null"],
      );
      this.host.emit(`br i1 ${isNull}, label %${miss}, label %${present}`);
      this.host.startBlock(present);
      this.host.dispose(key, keyType);
      this.host.emit(`store ptr ${slot}, ptr ${out}`);
      this.host.emit(`br label %${done}`);
    } else if (loweredValue === "null") {
      this.host.emit(`br label %${miss}`);
    } else {
      this.host.dispose(key, keyType);
      this.host.emit(`store ptr ${slot}, ptr ${out}`);
      this.host.emit(`br label %${done}`);
    }
    this.host.startBlock(miss);
    const mark = this.host.pending.length;
    const v = this.transfers().delivered<string>((cg) => {
      new Transfers(cg).hand(key, keyType);
      const owned = new Transfers(cg).owned(e.value);
      return new Transfers(cg).hand(owned, valueType);
    });
    const fresh = this.inserted(t, map, key, v, false);
    this.transfers().settle(mark);
    const madeSlot = this.host.temp();
    this.host.emit(
      `${madeSlot} = getelementptr ${entry}, ptr ${fresh}, i64 0, i32 4`,
    );
    this.host.emit(`store ptr ${madeSlot}, ptr ${out}`);
    this.host.emit(`br label %${done}`);
    this.host.startBlock(done);
    const slotPtr = this.host.temp();
    this.host.emit(`${slotPtr} = load ptr, ptr ${out}`);
    const payload = new Conversions(this.host).lend(
      slotPtr,
      valueType,
      resultType,
    );
    if (isRef || wantPtr) return payload;
    const loaded = this.host.temp();
    this.host.emit(
      `${loaded} = load ${this.host.llvm(resultType)}, ptr ${payload}`,
    );
    if (this.host.needsDrop(resultType)) {
      const copy = this.host.copied(loaded, resultType);
      this.host.pending.push({ v: copy, type: resultType });
      return copy;
    }
    return loaded;
  }

  // `for...of` over a Map's entries or a Set's members, in insertion order. The table's pointer
  // and the entry reached live in slots, so a generator's loop may stop at a `yield`; the loop
  // owns the table only when it was made for it.
  mapLoop(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
    t: MapType,
  ): void {
    this.mapLoopOver(s, s.right, t, undefined);
  }

  // `for...of` over `m.keys()`, `m.values()` or `m.entries()` using the same lazy cursor as
  // `for...of m`, when the loop body cannot mutate the Map or Set.
  mapViewLoop(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
    right: Ref<Expr>,
    t: MapType,
    view: "keys" | "values" | "entries",
  ): void {
    this.mapLoopOver(s, right, t, view);
  }

  private mapLoopOver(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
    right: Ref<Expr>,
    t: MapType,
    view: "keys" | "values" | "entries" | undefined,
  ): void {
    const local = this.host.resolved(s.left as Stmt);
    const entry = this.host.entryType(t);
    this.host.scopes.push({ transient: false, held: [] });
    const [held, counter] = [
      this.statements().loopSlot(s, 0, "ptr"),
      this.statements().loopSlot(s, 1, "i64"),
    ];
    const kept = this.statements().frameKept(s);
    const chosen = this.statements().loopChosen(s, right);
    if (chosen !== undefined) {
      const v = this.host.temp();
      this.host.emit(`${v} = load ptr, ptr ${chosen}`);
      this.host.emit(`store ptr ${v}, ptr ${held}`);
    } else if (
      kept !== undefined
        ? this.host.kindOf(kept) === "map"
        : loopOwns(this.host.tables, this.host.current, right)
    ) {
      this.transfers().own(held, t);
      const line = `store ptr ${this.transfers().owned(right)}, ptr ${held}`;
      this.host.emit(line);
    } else {
      const line2 = `store ptr ${this.host.value(right, false)}, ptr ${held}`;
      this.host.emit(line2);
    }
    this.transfers().settle();
    const firstMap = this.host.temp();
    const first = this.host.temp();
    this.host.emit(`${firstMap} = load ptr, ptr ${held}`);
    this.host.emit(`${first} = call i64 @fsh_rt_map_first(ptr ${firstMap})`);
    this.host.emit(`store i64 ${first}, ptr ${counter}`);
    const [test, live, loop, next, end] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br label %${test}`);
    this.host.startBlock(test);
    const [i, map, used, more] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${i} = load i64, ptr ${counter}`);
    this.host.emit(`${map} = load ptr, ptr ${held}`);
    this.host.emit(`${used} = call i64 @fsh_rt_map_used(ptr ${map})`);
    this.host.emit(`${more} = icmp slt i64 ${i}, ${used}`);
    this.host.emit(`br i1 ${more}, label %${live}, label %${end}`);
    this.host.startBlock(live);
    const [at, state, alive] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${at} = call ptr @fsh_rt_map_at(ptr ${map}, i64 ${i})`);
    this.host.emit(`${state} = load i64, ptr ${at}`);
    this.host.emit(`${alive} = icmp eq i64 ${state}, 1`);
    this.host.emit(`br i1 ${alive}, label %${loop}, label %${next}`);
    this.host.startBlock(loop);
    this.host.exits.set(stmtKey(s), {
      exit: end,
      next,
      depth: this.host.scopes.length,
    });
    this.host.scopes.push({ transient: false, held: [] });
    this.statements().reserve(local);
    const slot2 = this.host.slot(local);
    const localType = this.host.loc(local).type;
    this.transfers().own(slot2, localType);
    // Each part is a pointer into the entry, or a copy when it copies.
    const piece = (cg: Mut<H>, i: 3 | 4, type: Type, given: Type) => {
      const part = cg.temp();
      cg.emit(`${part} = getelementptr ${entry}, ptr ${at}, i64 0, i32 ${i}`);
      if (cg.isRef(given)) return part;
      const v = cg.temp();
      cg.emit(`${v} = load ${cg.llvm(type)}, ptr ${part}`);
      return cg.copied(v, type);
    };
    const isSet = this.host.tables.typing.rec(t).set === true;
    const keyType = this.host.tables.typing.rec(t).key;
    const valType = this.host.tables.typing.rec(t).value;
    if (
      view === "keys" ||
      (view === "values" && isSet) ||
      (view === undefined && isSet)
    ) {
      const line3 = `store ${this.host.llvm(localType)} ${piece(this.host, 3, keyType, localType)}, ptr ${slot2}`;
      this.host.emit(line3);
    } else if (view === "values") {
      const line3 = `store ${this.host.llvm(localType)} ${piece(this.host, 4, valType, localType)}, ptr ${slot2}`;
      this.host.emit(line3);
    } else {
      // `entries()` on a non-Copy pair binds `local` as `Ref<[K, V]>`, so materialize the pair
      // in an owned stack slot for this iteration and lend its address.
      const pairIsRef = this.host.isRef(localType);
      const pairType = (
        pairIsRef ? this.host.referent(localType) : localType
      ) as ObjectType;
      const [k, v] = this.host.tables.typing.elementsOf(pairType);
      const [firstVal, pair] = [this.host.temp(), this.host.temp()];
      const pairLlvm = this.host.llvm(pairType);
      const secondField: 3 | 4 = isSet ? 3 : 4;
      const secondType = isSet ? keyType : valType;
      const line5 = `${firstVal} = insertvalue ${pairLlvm} undef, ${this.host.llvm(k!)} ${piece(this.host, 3, keyType, k!)}, ${this.host.tables.typing.fieldPath(pairType, "0").join(", ")}`;
      this.host.emit(line5);
      const line6 = `${pair} = insertvalue ${pairLlvm} ${firstVal}, ${this.host.llvm(v!)} ${piece(this.host, secondField, secondType, v!)}, ${this.host.tables.typing.fieldPath(pairType, "1").join(", ")}`;
      this.host.emit(line6);
      if (pairIsRef) {
        const pairSlot = this.host.alloca(pairLlvm);
        this.transfers().own(pairSlot, pairType);
        this.host.emit(`store ${pairLlvm} ${pair}, ptr ${pairSlot}`);
        this.host.emit(`store ptr ${pairSlot}, ptr ${slot2}`);
      } else {
        this.host.emit(`store ${pairLlvm} ${pair}, ptr ${slot2}`);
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
  }

  // Runs the body for each live entry of a map, in insertion order, with a pointer to it.
  entriesLoop(
    this: Mut<this>,
    t: MapType,
    map: string,
    each: (cg: Mut<H>, entry: string, order: string | undefined) => void,
  ) {
    const [used, index] = [this.host.temp(), this.host.alloca("i64")];
    const order = this.dictOrder(t, map);
    this.host.emit(`${used} = call i64 @fsh_rt_map_used(ptr ${map})`);
    if (order === undefined) {
      const first = this.host.temp();
      this.host.emit(`${first} = call i64 @fsh_rt_map_first(ptr ${map})`);
      this.host.emit(`store i64 ${first}, ptr ${index}`);
    } else {
      this.host.emit(`store i64 0, ptr ${index}`);
    }
    const [head, body, live, next, done] = [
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
    this.host.emit(`${more} = icmp slt i64 ${i}, ${used}`);
    this.host.emit(`br i1 ${more}, label %${body}, label %${done}`);
    this.host.startBlock(body);
    const [at, state, alive] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    const entryPtr = this.entryAt(map, order, i);
    this.host.emit(`${at} = ${entryPtr}`);
    this.host.emit(`${state} = load i64, ptr ${at}`);
    this.host.emit(`${alive} = icmp eq i64 ${state}, 1`);
    this.host.emit(`br i1 ${alive}, label %${live}, label %${next}`);
    this.host.startBlock(live);
    each(this.host, at, order);
    this.host.emit(`br label %${next}`);
    this.host.startBlock(next);
    const after = this.host.temp();
    this.host.emit(`${after} = add i64 ${i}, 1`);
    this.host.emit(`store i64 ${after}, ptr ${index}`);
    this.host.emit(`br label %${head}`);
    this.host.startBlock(done);
    if (order !== undefined && order !== "")
      this.host.emit(`call void @fsh_rt_free(ptr ${order})`);
  }

  // Copies `v` as `type`, running `cleanup` if a Dyn copy panics partway through.
  private copyGuarded(
    this: Mut<this>,
    v: string,
    type: Type,
    cleanup?: (cg: Mut<H>) => void,
  ): string {
    const r = this.host.recOf(type);
    if (r?.kind === "interior" && !isLock(r))
      return this.copyGuarded(v, r.of, cleanup);
    if (r?.kind === "pattern") return this.copyGuarded(v, "string", cleanup);
    if (r?.kind === "brand") return this.copyGuarded(v, r.base, cleanup);
    if (
      !this.host.needsDrop(type) ||
      type === "string" ||
      type === "bigint" ||
      r?.kind === "handle"
    )
      return this.host.copied(v, type);
    return this.statements().copiedWhole(
      v,
      type as Exclude<Type, string>,
      cleanup,
    );
  }

  // A dictionary's entries are read in the order JavaScript gives an object's keys, which the
  // runtime works out for each read of them all; a Map's in the order they were made.
  dictOrder(this: Mut<this>, t: MapType, map: string): string | undefined {
    if (this.host.tables.typing.rec(t).dict !== true) return undefined;
    const order = this.host.temp();
    this.host.emit(`${order} = call ptr @fsh_rt_dict_order(ptr ${map})`);
    return order;
  }

  entryAt(map: string, order: string | undefined, i: string): string {
    return order !== undefined && order !== ""
      ? `call ptr @fsh_rt_dict_at(ptr ${map}, ptr ${order}, i64 ${i})`
      : `call ptr @fsh_rt_map_at(ptr ${map}, i64 ${i})`;
  }

  // `keys()`, `values()` and `entries()`: arrays of clones, in insertion order. A Set's values
  // are its members, and its entries pair each member with itself, as JavaScript's do.
  listed(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    name: string,
    t: MapType,
    map: string,
  ): string {
    const result = this.host.typeAt(e) as ArrayType;
    const out = this.host.alloca(ARRAY);
    this.host.emit(`store ${ARRAY} zeroinitializer, ptr ${out}`);
    this.host.scopes.push({ transient: true, behind: NEWEST, held: [] });
    this.transfers().own(out, result, false);
    const entry = this.host.entryType(t);
    const read = (
      cg: Mut<H>,
      at: string,
      i: 3 | 4,
      type: Type,
      cleanup?: (cg: Mut<H>) => void,
    ) => {
      const [slot, v] = [cg.temp(), cg.temp()];
      cg.emit(`${slot} = getelementptr ${entry}, ptr ${at}, i64 0, i32 ${i}`);
      cg.emit(`${v} = load ${cg.llvm(type)}, ptr ${slot}`);
      return new Cells(cg).copyGuarded(v, type, cleanup);
    };
    this.entriesLoop(t, map, (cg, at, order) => {
      const freeOrder =
        order !== undefined && order !== ""
          ? move (pad: Mut<H>) =>
              pad.emit(`call void @fsh_rt_free(ptr ${order})`)
          : undefined;
      if (
        name === "keys" ||
        (name === "values" && cg.tables.typing.rec(t).set)
      ) {
        const part = cg.tables.typing.rec(t).key;
        const read2 = read(cg, at, 3, part, freeOrder);
        new Arrays(cg).appended(out, cg.tables.typing.rec(t).key, read2);
        return;
      }
      if (name === "values") {
        const part2 = cg.tables.typing.rec(t).value;
        const read3 = read(cg, at, 4, part2, freeOrder);
        new Arrays(cg).appended(out, cg.tables.typing.rec(t).value, read3);
        return;
      }
      const pair = cg.tables.typing.rec(result).element;
      const key = cg.tables.typing.rec(t).key;
      const value = cg.tables.typing.rec(t).value;
      const k = read(cg, at, 3, key, freeOrder);
      let kSlot = "";
      if (cg.needsDrop(key)) {
        kSlot = cg.alloca(cg.llvm(key));
        cg.emit(`store ${cg.llvm(key)} ${k}, ptr ${kSlot}`);
      }
      const secondCleanup =
        kSlot !== "" || (order !== undefined && order !== "")
          ? move (pad: Mut<H>) => {
              if (kSlot !== "") {
                const kv = pad.temp();
                pad.emit(`${kv} = load ${pad.llvm(key)}, ptr ${kSlot}`);
                pad.dispose(kv, key);
              }
              if (order !== undefined && order !== "")
                pad.emit(`call void @fsh_rt_free(ptr ${order})`);
            }
          : undefined;
      const v = cg.tables.typing.rec(t).set
        ? read(cg, at, 3, key, secondCleanup)
        : read(cg, at, 4, value, secondCleanup);
      const [first, both] = [cg.temp(), cg.temp()];
      cg.emit(
        `${first} = insertvalue ${cg.llvm(pair)} undef, ${cg.llvm(key)} ${k}, ${cg.tables.typing.fieldPath(pair as ObjectType, "0").join(", ")}`,
      );
      cg.emit(
        `${both} = insertvalue ${cg.llvm(pair)} ${first}, ${cg.tables.typing.rec(t).set ? cg.llvm(key) : cg.llvm(value)} ${v}, ${cg.tables.typing.fieldPath(pair as ObjectType, "1").join(", ")}`,
      );
      new Arrays(cg).appended(out, pair, both);
    });
    this.host.scopes.pop();
    const v = this.host.temp();
    this.host.emit(`${v} = load ${ARRAY}, ptr ${out}`);
    if (!this.host.typed(e)) this.host.pending.push({ v, type: result });
    return v;
  }

  // `forEach(f)`: the arrow called with each value and its key, or each member, borrowed or copied.
  eachEntry(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    t: MapType,
    map: string,
  ): undefined {
    const entry = this.host.entryType(t);
    const callback: Ref<Expr> = e.args[0]!;
    const closure = this.host.typeAt(callback) as ClosureType;
    const target = this.host.callOf(callback)!;
    const env = this.host.alloca(this.host.llvm(closure));
    const line = `store ${this.host.llvm(closure)} ${this.transfers().owned(callback)}, ptr ${env}`;
    this.host.emit(line);
    const parts: [3 | 4, Type][] = this.host.tables.typing.rec(t).set
      ? [
          [3, this.host.tables.typing.rec(t).key],
          [3, this.host.tables.typing.rec(t).key],
        ]
      : [
          [4, this.host.tables.typing.rec(t).value],
          [3, this.host.tables.typing.rec(t).key],
        ];
    this.entriesLoop(t, map, (cg, at, order) => {
      const want = Math.min(
        cg.tables.typing.rec(closure).params.length,
        cg.bodyAt(target).params.length,
      );
      let passed: string[] = [];
      let copied: { slot: string; type: Type }[] = [];
      for (let n: usize = 0; n < (want as usize) && n < parts.length; n++) {
        const [i, type] = parts[n]!;
        const slot = cg.temp();
        cg.emit(`${slot} = getelementptr ${entry}, ptr ${at}, i64 0, i32 ${i}`);
        const given = cg.tables.typing.rec(closure).params[n]!;
        if (cg.isRef(given)) {
          passed.push(`ptr ${slot}`);
          continue;
        }
        const v = cg.temp();
        cg.emit(`${v} = load ${cg.llvm(type)}, ptr ${slot}`);
        const prior = copied.slice();
        const copied2 = new Cells(cg).copyGuarded(
          v,
          type,
          move (pad: Mut<H>) => {
            for (const c of prior) {
              const cv = pad.temp();
              pad.emit(`${cv} = load ${pad.llvm(c.type)}, ptr ${c.slot}`);
              pad.dispose(cv, c.type);
            }
            if (order !== undefined && order !== "")
              pad.emit(`call void @fsh_rt_free(ptr ${order})`);
            if (pad.needsDrop(closure)) {
              const unstash = new Futures(pad).unstash(env, closure);
              pad.dispose(unstash, closure);
            }
          },
        );
        const conv = cg.convert(copied2, type, given);
        if (cg.needsDrop(given)) {
          const spill = cg.alloca(cg.llvm(given));
          cg.emit(`store ${cg.llvm(given)} ${conv}, ptr ${spill}`);
          copied.push({ slot: spill, type: given });
        }
        passed.push(`${cg.llvm(given)} ${conv}`);
      }
      const part = new Hooks<H>(undefined, move (cg: Mut<H>) => {
        if (order !== undefined && order !== "")
          cg.emit(`call void @fsh_rt_free(ptr ${order})`);
        if (cg.needsDrop(closure)) {
          const unstash2 = new Futures(cg).unstash(env, closure);
          cg.dispose(unstash2, closure);
        }
      });
      const gives = new Transfers(cg).invoke(
        target,
        env,
        passed,
        exprKey(e),
        part,
      );
      if (
        gives !== undefined &&
        cg.needsDrop(cg.tables.typing.rec(closure).returns)
      )
        cg.dispose(gives, cg.tables.typing.rec(closure).returns);
    });
    if (this.host.needsDrop(closure)) {
      const unstash3 = this.futures().unstash(env, closure);
      this.host.dispose(unstash3, closure);
    }
    return undefined;
  }
}
