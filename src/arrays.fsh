import assert from "std:assert";
import type { Expr, Span, Stmt } from "./parser.fsh";
import type { Arenas, InstanceId, LocalId } from "./arenas.fsh";
import { statementsOf } from "./arenas.fsh";
import type { Hir } from "./hir.fsh";
import { ARRAY, Conversions } from "./layout.fsh";
import { byteSize, nullPointerMember } from "./sizes.fsh";
import { forEachChild, type AnyNode } from "./walk.fsh";
import { madeConst } from "./startup.fsh";
import { made } from "./match.fsh";
import { innerOf, membersOf, partOf } from "./places.fsh";
import {
  type ClassType,
  type ClosureType,
  type DynType,
  type Field,
  type FixedType,
  type FutureType,
  bare,
  integerInfo,
  type ArrayType,
  isFloat,
  isInteger,
  redundantBang,
  type UnionType,
  type RecursiveType,
  type Type,
  type Typing,
  isLock,
  readsFrom,
} from "./typing.fsh";
import { isDyn } from "./context.fsh";
import {
  brief,
  type CodegenHost,
  exprKey,
  unwrappedConsume,
  Hooks,
  NEWEST,
} from "./emit.fsh";
import { rustClassOf } from "./rust.fsh";
import {
  soaColumnType,
  soaElementClass,
  soaFieldIndex,
  soaFields,
} from "./soa.fsh";
import { Transfers } from "./transfers.fsh";
import { Futures } from "./futures.fsh";
import { Dynamic } from "./dynamic.fsh";
import { Statements } from "./statements.fsh";

// Arrays: element drops and copies, callbacks over elements, sorting, changes in place, and
// fixed arrays.
export class Arrays<H extends CodegenHost> {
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

  isHalf(this: Mut<this>, type: Type): boolean {
    return this.host.tables.typing.typedName(type) === "Float16Array";
  }

  storageType(this: Mut<this>, type: ArrayType): string {
    return this.isHalf(type)
      ? "half"
      : this.host.llvm(this.host.tables.typing.rec(type).element);
  }

  storageBytes(this: Mut<this>, type: ArrayType, count: string): string {
    const st = this.storageType(type);
    const [end, size] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${end} = getelementptr ${st}, ptr null, i64 ${count}`);
    this.host.emit(`${size} = ptrtoint ptr ${end} to i64`);
    return size;
  }

  loadHalf(this: Mut<this>, at: string): string {
    const [h, bits, v] = [this.host.temp(), this.host.temp(), this.host.temp()];
    this.host.emit(`${h} = load half, ptr ${at}`);
    this.host.emit(`${bits} = bitcast half ${h} to i16`);
    this.host.emit(`${v} = call double @fsh_rt_f16_to_f64(i16 ${bits})`);
    return v;
  }

  storeHalf(this: Mut<this>, value: string, at: string): void {
    const [bits, h] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${bits} = call i16 @fsh_rt_f64_to_f16(double ${value})`);
    this.host.emit(`${h} = bitcast i16 ${bits} to half`);
    this.host.emit(`store half ${h}, ptr ${at}`);
  }

  loadSlot(this: Mut<this>, type: ArrayType, at: string): string {
    if (this.isHalf(type)) return this.loadHalf(at);
    const v = this.host.temp();
    this.host.emit(
      `${v} = load ${this.host.llvm(this.host.tables.typing.rec(type).element)}, ptr ${at}`,
    );
    return v;
  }

  storeSlot(this: Mut<this>, type: ArrayType, value: string, at: string): void {
    if (this.isHalf(type)) {
      this.storeHalf(value, at);
      return;
    }
    this.host.emit(
      `store ${this.host.llvm(this.host.tables.typing.rec(type).element)} ${value}, ptr ${at}`,
    );
  }

  // In an array's drop function: drops each element, then frees the buffer.
  // A recursive type's block, or a copy of it holding copies of what it owns. A block moved out
  // of its place left it empty, with nothing to drop or copy.
  dropBlock(this: Mut<this>, type: RecursiveType): string {
    const of = this.host.tables.typing.rec(type).of;
    if (
      !this.host.moveOnly(of) &&
      !this.host.tables.typing.droppedAtHome(of) &&
      this.hasTailSelf(of, type, 0)
    ) {
      const curSlot = this.host.alloca("ptr");
      const [loop, held, done] = [
        this.host.label(),
        this.host.label(),
        this.host.label(),
      ];
      const [cur, empty] = [this.host.temp(), this.host.temp()];
      this.host.emit(`store ptr %v, ptr ${curSlot}`);
      this.host.emit(`br label %${loop}`);
      this.host.startBlock(loop);
      this.host.emit(`${cur} = load ptr, ptr ${curSlot}`);
      this.host.emit(`${empty} = icmp eq ptr ${cur}, null`);
      this.host.emit(`br i1 ${empty}, label %${done}, label %${held}`);
      this.host.startBlock(held);
      this.host.emit(`store ptr null, ptr ${curSlot}`);
      this.dropTailAt(cur, of, type, curSlot, 0);
      this.host.emit(`call void @fsh_rt_free(ptr ${cur})`);
      this.host.emit(`br label %${loop}`);
      this.host.startBlock(done);
      return "%v";
    }
    const [held, done] = [this.host.label(), this.host.label()];
    const empty = this.host.temp();
    this.host.emit(`${empty} = icmp eq ptr %v, null`);
    this.host.emit(`br i1 ${empty}, label %${done}, label %${held}`);
    this.host.startBlock(held);
    const old = this.host.temp();
    this.host.droppedAt("%v", old, of);
    this.host.emit("call void @fsh_rt_free(ptr %v)");
    this.host.emit(`br label %${done}`);
    this.host.startBlock(done);
    return "%v";
  }

  // Whether dropping `t` reaches a `target` pointer in tail position so `dropBlock` can loop on it.
  private hasTailSelf(
    this: Mut<this>,
    t: Type,
    target: RecursiveType,
    depth: usize,
  ): boolean {
    if (depth > 4) return false;
    if (t === target) return true;
    if (typeof t === "string") return false;
    const r = this.host.tables.typing.rec(t);
    if (r.kind === "union") {
      for (const m of r.members) {
        if (this.hasTailSelf(m, target, depth + 1)) return true;
      }
      return false;
    }
    if (r.kind === "recursive") {
      if (
        this.host.moveOnly(r.of) ||
        this.host.tables.typing.droppedAtHome(r.of)
      )
        return false;
      return this.hasTailSelf(r.of, target, depth + 1);
    }
    if (r.kind === "object" || r.kind === "variant" || r.kind === "class") {
      if (this.host.moveOnly(t)) return false;
      for (const [part] of this.host.parts(t)) {
        if (this.hasTailSelf(part, target, depth + 1)) return true;
      }
      return false;
    }
    return false;
  }

  // Drops the value of `t` at `at`, storing at most one tail `target` pointer in `nextSlot`
  // instead of recursing into its drop helper.
  private dropTailAt(
    this: Mut<this>,
    at: string,
    t: Type,
    target: RecursiveType,
    nextSlot: string,
    depth: usize,
  ): void {
    if (t === target) {
      const next = this.host.temp();
      this.host.emit(`${next} = load ptr, ptr ${at}`);
      this.host.emit(`store ptr ${next}, ptr ${nextSlot}`);
      return;
    }
    if (depth > 4 || typeof t === "string") {
      const old = this.host.temp();
      this.host.droppedAt(at, old, t);
      return;
    }
    const r = this.host.tables.typing.rec(t);
    if (r.kind === "union") {
      const other = nullPointerMember(this.host.tables.typing, t);
      if (other !== undefined) {
        if (this.host.needsDrop(other)) {
          const [p, some] = [this.host.temp(), this.host.temp()];
          const [nonNull, end] = [this.host.label(), this.host.label()];
          this.host.emit(`${p} = load ptr, ptr ${at}`);
          this.host.emit(`${some} = icmp ne ptr ${p}, null`);
          this.host.emit(`br i1 ${some}, label %${nonNull}, label %${end}`);
          this.host.startBlock(nonNull);
          if (this.hasTailSelf(other, target, depth + 1)) {
            this.dropTailAt(at, other, target, nextSlot, depth + 1);
          } else {
            const old = this.host.temp();
            this.host.droppedAt(at, old, other);
          }
          this.host.emit(`br label %${end}`);
          this.host.startBlock(end);
        }
        return;
      }
      const ll = this.host.llvm(t);
      const [tag, held] = [this.host.temp(), this.host.temp()];
      this.host.emit(`${tag} = load i32, ptr ${at}`);
      this.host.emit(`${held} = getelementptr ${ll}, ptr ${at}, i32 0, i32 1`);
      const owners = r.members.filter((m) => this.host.needsDrop(m));
      const cases = owners.map(() => this.host.label());
      const end = this.host.label();
      this.host.emit(
        `switch i32 ${tag}, label %${end} [ ${owners.map((m, i) => `i32 ${r.members.indexOf(m)}, label %${cases[i as usize]!}`).join(" ")} ]`,
      );
      let iAt: usize = 0;
      for (const m of owners) {
        const i = iAt;
        iAt++;
        this.host.startBlock(cases[i as usize]!);
        if (this.hasTailSelf(m, target, depth + 1)) {
          this.dropTailAt(held, m, target, nextSlot, depth + 1);
        } else {
          const old = this.host.temp();
          this.host.droppedAt(held, old, m);
        }
        this.host.emit(`br label %${end}`);
      }
      this.host.startBlock(end);
      return;
    }
    if (r.kind === "recursive") {
      const [box, empty] = [this.host.temp(), this.host.temp()];
      const [held, done] = [this.host.label(), this.host.label()];
      this.host.emit(`${box} = load ptr, ptr ${at}`);
      this.host.emit(`${empty} = icmp eq ptr ${box}, null`);
      this.host.emit(`br i1 ${empty}, label %${done}, label %${held}`);
      this.host.startBlock(held);
      this.dropTailAt(box, r.of, target, nextSlot, depth + 1);
      this.host.emit(`call void @fsh_rt_free(ptr ${box})`);
      this.host.emit(`br label %${done}`);
      this.host.startBlock(done);
      return;
    }
    if (r.kind === "object" || r.kind === "variant" || r.kind === "class") {
      const parts = this.host.parts(t);
      const ll = this.host.llvm(t);
      let tailPos: i64 = -1;
      for (let i: usize = 0; i < parts.length; i++) {
        const part = parts[i]![0];
        if (
          this.host.needsDrop(part) &&
          this.hasTailSelf(part, target, depth + 1)
        )
          tailPos = i as i64;
      }
      for (let i: usize = 0; i < parts.length; i++) {
        if ((i as i64) === tailPos) continue;
        const [part, idx] = parts[i]!;
        if (!this.host.needsDrop(part)) continue;
        const [slot, old] = [this.host.temp(), this.host.temp()];
        this.host.emit(
          `${slot} = getelementptr ${ll}, ptr ${at}, i32 0, i32 ${idx}`,
        );
        this.host.droppedAt(slot, old, part);
      }
      if (tailPos >= 0) {
        const [part, idx] = parts[tailPos as usize]!;
        const slot = this.host.temp();
        this.host.emit(
          `${slot} = getelementptr ${ll}, ptr ${at}, i32 0, i32 ${idx}`,
        );
        this.dropTailAt(slot, part, target, nextSlot, depth + 1);
      }
      return;
    }
    const old = this.host.temp();
    this.host.droppedAt(at, old, t);
  }

  copyBlock(this: Mut<this>, type: RecursiveType): string {
    const [held, done] = [this.host.label(), this.host.label()];
    const empty = this.host.temp();
    this.host.emit(`${empty} = icmp eq ptr %v, null`);
    this.host.emit(`br i1 ${empty}, label %${done}, label %${held}`);
    this.host.startBlock(held);
    const v = this.host.temp();
    this.host.emit(
      `${v} = load ${this.host.llvm(this.host.tables.typing.rec(type).of)}, ptr %v`,
    );
    this.host.cloned(this.host.tables.typing.rec(type).of, "1");
    const copied2 = this.host.copied(v, this.host.tables.typing.rec(type).of);
    const copy = this.host.convert(
      copied2,
      this.host.tables.typing.rec(type).of,
      type,
    );
    const from = this.host.block;
    this.host.emit(`br label %${done}`);
    this.host.startBlock(done);
    const result = this.host.temp();
    this.host.emit(
      `${result} = phi ptr [ null, %entry ], [ ${copy}, %${from} ]`,
    );
    return result;
  }

  dropArray(this: Mut<this>, type: ArrayType): string {
    const soa = soaElementClass(this.host.tables.typing, type);
    if (soa !== undefined) {
      const soaTy = this.host.llvm(type);
      const fields = soaFields(this.host.tables.typing, soa);
      for (let k: usize = 0; k < fields.length; k++) {
        const col = this.host.temp();
        this.host.emit(`${col} = extractvalue ${soaTy} %v, ${k}`);
        const colType = soaColumnType(this.host.tables.typing, soa, k);
        this.host.dispose(col, colType);
      }
      return "%v";
    }
    const [data, length] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${data} = extractvalue ${ARRAY} %v, 0`);
    this.host.emit(`${length} = extractvalue ${ARRAY} %v, 1`);
    const element = this.host.tables.typing.rec(type).element;
    if (
      this.host.moveOnly(element) &&
      rustClassOf(this.host.tables.typing, element) === undefined
    ) {
      // An element whose disposer panics leaves the rest, and the buffer, for its pad to drop.
      const t = this.host.llvm(element);
      const glue = this.host.helper("drop", element as Exclude<Type, string>);
      this.elements(element, data, length, (cg, at, i) => {
        const line = new Arrays(cg).elementDrop(element, glue, at);
        new Transfers(cg).unwinding(line, undefined, (cg: Mut<H>) => {
          const [next, rest, left] = [cg.temp(), cg.temp(), cg.temp()];
          cg.emit(`${next} = add i64 ${i}, 1`);
          cg.emit(`${rest} = getelementptr ${t}, ptr ${data}, i64 ${next}`);
          cg.emit(`${left} = sub i64 ${length}, ${next}`);
          new Arrays(cg).elements(element, rest, left, (cg, at, _i) => {
            const line = new Arrays(cg).elementDrop(element, glue, at);
            cg.emit(line);
          });
          new Arrays(cg).freeBuffer(type, "%v", data);
        });
      });
    } else if (this.host.needsDrop(element)) {
      this.elements(element, data, length, (cg, at, _i) => {
        const old = cg.temp();
        cg.droppedAt(at, old, element);
      });
    }
    this.freeBuffer(type, "%v", data);
    return "%v";
  }

  // Frees an array's buffer, skipping non-owned buffers (static u8[] or stack-backed, cap < 0).
  freeBuffer(
    this: Mut<this>,
    _type: ArrayType,
    whole: string,
    data: string,
  ): void {
    const cap = this.host.temp();
    this.host.emit(`${cap} = extractvalue ${ARRAY} ${whole}, 2`);
    this.freeIfOwned(data, cap);
  }

  // Frees an array's buffer unless it points to static read-only data (capacity < 0).
  private freeIfOwned(this: Mut<this>, data: string, cap: string): void {
    const isStatic = this.host.temp();
    const [freeBlock, doneBlock] = [this.host.label(), this.host.label()];
    this.host.emit(`${isStatic} = icmp slt i64 ${cap}, 0`);
    this.host.emit(
      `br i1 ${isStatic}, label %${doneBlock}, label %${freeBlock}`,
    );
    this.host.startBlock(freeBlock);
    this.host.emit(`call void @fsh_rt_free(ptr ${data})`);
    this.host.emit(`br label %${doneBlock}`);
    this.host.startBlock(doneBlock);
  }

  // Ensures a u8[] array's buffer is heap-allocated and writable before in-place mutation.
  detach(this: Mut<this>, at: string, type: ArrayType): void {
    if (this.host.tables.typing.rec(type).element !== "u8" || this.isHalf(type))
      return;
    const [capAt, cap, isStatic] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    const [doDetach, ready] = [this.host.label(), this.host.label()];
    this.host.emit(
      `${capAt} = getelementptr ${ARRAY}, ptr ${at}, i32 0, i32 2`,
    );
    this.host.emit(`${cap} = load i64, ptr ${capAt}`);
    this.host.emit(`${isStatic} = icmp slt i64 ${cap}, 0`);
    this.host.emit(`br i1 ${isStatic}, label %${doDetach}, label %${ready}`);
    this.host.startBlock(doDetach);
    const size = this.storageBytes(type, "1");
    this.host.emit(`call void @fsh_rt_array_detach(ptr ${at}, i64 ${size})`);
    this.host.emit(`br label %${ready}`);
    this.host.startBlock(ready);
  }

  // The call dropping the element at an address through its type's drop helper.
  elementDrop(
    this: Mut<this>,
    element: Type,
    glue: string,
    at: string,
  ): string {
    if (this.host.byPointerGlue(element)) return `call void ${glue}(ptr ${at})`;
    const v = this.host.temp();
    this.host.emit(`${v} = load ${this.host.llvm(element)}, ptr ${at}`);
    return `call void ${glue}(${new Statements(this.host).glueArgument(element, v)})`;
  }

  // In an array's copy function: a new buffer just long enough, holding a copy of each element.
  copyArray(this: Mut<this>, type: ArrayType): string {
    const soa = soaElementClass(this.host.tables.typing, type);
    if (soa !== undefined) {
      const soaTy = this.host.llvm(type);
      const fields = soaFields(this.host.tables.typing, soa);
      let out = "undef";
      let madeCols: { v: string; type: Type }[] = [];
      for (let k: usize = 0; k < fields.length; k++) {
        const col = this.host.temp();
        this.host.emit(`${col} = extractvalue ${soaTy} %v, ${k}`);
        const colType = soaColumnType(this.host.tables.typing, soa, k);
        const copied = this.host.copied(col, colType);
        this.host.pending.push({ v: copied, type: colType });
        madeCols.push({ v: copied, type: colType });
        const next = this.host.temp();
        this.host.emit(
          `${next} = insertvalue ${soaTy} ${out}, ${ARRAY} ${copied}, ${k}`,
        );
        out = next;
      }
      for (const m of madeCols) this.transfers().unpend(m.v, m.type);
      return out;
    }
    const [data, length, copy] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${data} = extractvalue ${ARRAY} %v, 0`);
    this.host.emit(`${length} = extractvalue ${ARRAY} %v, 1`);
    const half = this.isHalf(type);
    const line = `${copy} = call ptr @fsh_rt_array_alloc(i64 ${this.storageBytes(type, length)})`;
    this.host.emit(line);
    this.host.cloned(this.host.tables.typing.rec(type).element, length);
    const t = this.storageType(type);
    const element = this.host.tables.typing.rec(type).element;
    const held = this.host.recOf(element);
    const glued =
      !half &&
      held !== undefined &&
      held.kind !== "handle" &&
      held.kind !== "interior" &&
      held.kind !== "pattern" &&
      held.kind !== "brand" &&
      this.host.needsDrop(element);
    this.elements(
      element,
      data,
      length,
      (cg, at, i) => {
        const [v, to] = [cg.temp(), cg.temp()];
        cg.emit(`${v} = load ${t}, ptr ${at}`);
        cg.emit(`${to} = getelementptr ${t}, ptr ${copy}, i64 ${i}`);
        if (half) {
          cg.emit(`store half ${v}, ptr ${to}`);
          return;
        }
        if (!glued) {
          const line2 = `store ${t} ${cg.copied(v, element)}, ptr ${to}`;
          cg.emit(line2);
          return;
        }
        // An element's copy may panic: the elements copied so far, and the buffer, go with it.
        const made = new Statements(cg).copiedWhole(
          v,
          element as Exclude<Type, string>,
          (cg: Mut<H>) => {
            const built2 = new Arrays(cg).built(copy, i, i);
            cg.dispose(built2, type);
          },
        );
        cg.emit(`store ${t} ${made}, ptr ${to}`);
      },
      half,
    );
    return this.built(copy, length, length);
  }

  // An array literal with spreads, built in order: each part goes in as it runs, a spread array
  // made for it giving up its elements and others giving clones then and there, before a later
  // part could change or move it. The array being built is owned by a scope of its own, so a
  // panic part way drops it.
  spreadArray(
    this: Mut<this>,
    written: Ref<Extract<Expr, { kind: "array" }>>,
    type: ArrayType,
  ): string {
    const out = this.host.alloca(ARRAY);
    this.host.scopes.push({ transient: false, behind: NEWEST, held: [] });
    this.transfers().own(out, type);
    this.host.emit(`store ${ARRAY} zeroinitializer, ptr ${out}`);
    const half = this.isHalf(type);
    for (const x of written.elements) {
      if (x === undefined) continue;
      if (x.kind !== "spread") {
        const owned2 = this.transfers().owned(x);
        this.appended(
          out,
          this.host.tables.typing.rec(type).element,
          owned2,
          half,
        );
        continue;
      }
      const taken = this.fresh(x.value);
      const from = this.host.typeAt(x)!;
      const fromHalf = this.isHalf(this.host.valueType(x.value));
      const whole = taken
        ? this.transfers().owned(x.value)
        : this.host.value(x.value, false);
      const [data, length] = [this.host.temp(), this.host.temp()];
      this.host.emit(`${data} = extractvalue ${ARRAY} ${whole}, 0`);
      this.host.emit(`${length} = extractvalue ${ARRAY} ${whole}, 1`);
      this.elements(
        from,
        data,
        length,
        (cg, at, _i) => {
          let v: string;
          if (fromHalf) {
            v = new Arrays(cg).loadHalf(at);
          } else {
            v = cg.temp();
            cg.emit(`${v} = load ${cg.llvm(from)}, ptr ${at}`);
          }
          const chosen = taken ? v : cg.copied(v, from);
          const convert2 = cg.convert(
            chosen,
            from,
            cg.tables.typing.rec(type).element,
          );
          new Arrays(cg).appended(
            out,
            cg.tables.typing.rec(type).element,
            convert2,
            half,
          );
        },
        fromHalf,
      );
      if (taken) {
        const cap = this.host.temp();
        this.host.emit(`${cap} = extractvalue ${ARRAY} ${whole}, 2`);
        this.freeIfOwned(data, cap);
      }
    }
    const v = this.host.temp();
    this.host.emit(`${v} = load ${ARRAY}, ptr ${out}`);
    this.host.emit(`store ${ARRAY} zeroinitializer, ptr ${out}`);
    this.host.scopes.pop();
    return v;
  }

  // An async callback's call: its future's frame, holding its own copy of the closure, then the
  // arguments, ready to start.
  private started(
    this: Mut<this>,
    target: InstanceId,
    env: string,
    args: Ref<string[]>,
    machine: FutureType,
  ): string {
    const closure = this.host.inst(target).closure!;
    const held = this.host.temp();
    this.host.emit(`${held} = load ${this.host.llvm(closure)}, ptr ${env}`);
    let frame = this.host.temp();
    const copy = this.host.copied(held, closure);
    this.host.emit(
      `${frame} = insertvalue ${this.host.llvm(machine)} zeroinitializer, ${this.host.llvm(closure)} ${copy}, 1`,
    );
    for (let i: usize = 0; i < args.length; i++) {
      const next = this.host.temp();
      this.host.emit(
        `${next} = insertvalue ${this.host.llvm(machine)} ${frame}, ${args[i]!}, ${i + 2}`,
      );
      frame = next;
    }
    return frame;
  }

  // Puts `v` at the end of the array at `at`, growing it when it is full.
  appended(
    this: Mut<this>,
    at: string,
    element: Type,
    v: string,
    half = false,
  ) {
    const t = half ? "half" : this.host.llvm(element);
    const size = half ? "2" : this.bytes(element, "1");
    const line = `call void @fsh_rt_array_reserve(ptr ${at}, i64 ${size})`;
    this.host.emit(line);
    const [lengthAt, dataAt, length, data, slot, more] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(
      `${lengthAt} = getelementptr ${ARRAY}, ptr ${at}, i32 0, i32 1`,
    );
    this.host.emit(
      `${dataAt} = getelementptr ${ARRAY}, ptr ${at}, i32 0, i32 0`,
    );
    this.host.emit(`${length} = load i64, ptr ${lengthAt}`);
    this.host.emit(`${data} = load ptr, ptr ${dataAt}`);
    this.host.emit(`${slot} = getelementptr ${t}, ptr ${data}, i64 ${length}`);
    if (half) this.storeHalf(v, slot);
    else this.host.emit(`store ${t} ${v}, ptr ${slot}`);
    this.host.emit(`${more} = add i64 ${length}, 1`);
    this.host.emit(`store i64 ${more}, ptr ${lengthAt}`);
  }

  // A callback's type predicate keeps some of a union's members, and a wrong answer would have
  // the result read a member's payload as another's, so the element's member is checked against
  // what is kept in every build, as a type predicate's argument is.
  private keptCheck(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    method: string,
    v: string,
    element: Type,
    kept: Type,
  ): void {
    const told = this.host.tree().keptByOf(e.id);
    if (told !== undefined) {
      const is = new Conversions(this.host).holdsWhere(v, element, {
        by: "traits",
        parts: told.proves![0]!.slice(),
      });
      this.keptOnly(e, method, v, element, told.type, is);
    }
    const typing: Ref<Typing> = this.host.tables.typing;
    const union = this.host.kindOf(element) === "union";
    const keeps = membersOf(typing, kept).map((m) => typing.unboxed(m));
    const lost = (
      union ? membersOf(typing, element) : [typing.unboxed(element)]
    ).filter((m) => !keeps.includes(typing.unboxed(m)));
    if (lost.length === 0) return;
    // `find` keeps what the predicate names, or null.
    const named =
      method === "filter" || method === "every"
        ? kept
        : this.host.tables.typing.unionType(keeps.filter((m) => m !== "null"));
    // A brand beside literals of its base may hold one of them, told by its value.
    if (new Conversions(this.host).toldByValue(element, kept)) {
      const held = new Conversions(this.host).holdsWhere(v, element, {
        by: "gives",
        type: kept,
        unknown: false,
      });
      this.keptOnly(e, method, v, element, named, held);
    } else if (union) {
      const bad = new Conversions(this.host).holds(
        v,
        element as UnionType,
        lost,
      );
      const held = this.host.temp();
      this.host.emit(`${held} = xor i1 ${bad}, true`);
      this.keptOnly(e, method, v, element, named, held);
    }
  }

  // Panics where `held` says that `v`, an element the callback's type predicate said is a `named`,
  // isn't one.
  private keptOnly(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    method: string,
    v: string,
    element: Type,
    named: Type,
    held: string,
  ): void {
    const [fail, ok] = [this.host.label(), this.host.label()];
    this.host.emit(`br i1 ${held}, label %${ok}, label %${fail}`);
    this.host.startBlock(fail);
    const shown = this.host.tables.typing.show(named);
    this.panicHeld(
      v,
      element,
      `the type predicate given to '${method}' said an element is a '${shown}', but it is a`,
      { start: e.start, end: e.end },
    );
    this.host.startBlock(ok);
  }

  // Panics with `said`, then the type `v` is held as: the member its tag names where `whole` is a
  // union.
  panicHeld(
    this: Mut<this>,
    v: string,
    whole: Type,
    said: string,
    at: Span,
  ): void {
    const record = this.host.recOf(whole);
    const members = record?.kind === "union" ? record.members.slice() : [whole];
    const cases = members.map(() => this.host.label());
    if (record?.kind !== "union") this.host.emit(`br label %${cases[0]!}`);
    else {
      const tag = new Conversions(this.host).unionTag(v, whole as UnionType);
      this.host.emit(
        `switch i32 ${tag}, label %${cases[0]!} [ ${cases.map((c, i) => `i32 ${i}, label %${c}`).join(" ")} ]`,
      );
    }
    const place = this.host.where({ start: at.start, end: at.end });
    for (let i: usize = 0; i < members.length; i++) {
      this.host.startBlock(cases[i]!);
      const line = `call void @fsh_rt_panic(ptr ${this.host.cString(`panicked at ${place}:\n${said} '${brief(this.host.tables.typing.show(members[i]!))}'\n`)})`;
      this.transfers().unwinding(line);
      this.host.emit("unreachable");
    }
  }

  // An element a check found to be a `kept`, as one of its own. One told by its value may leave a
  // string behind, so only what is kept is copied.
  private keptAs(
    this: Mut<this>,
    v: string,
    element: Type,
    kept: Type,
  ): string {
    if (new Conversions(this.host).toldByValue(element, kept))
      return this.transfers().copyInto(v, element, kept);
    const copied = this.host.copied(v, element);
    const made = this.host.convert(copied, element, kept);
    this.transfers().freeBlocks(copied, element, kept);
    return made;
  }

  // Copies an array whose elements are all known (via `every`) to belong to a narrower element
  // type into a fresh array of that narrower type.
  narrowedArray(
    this: Mut<this>,
    held: string,
    fromArray: ArrayType,
    toArray: ArrayType,
  ): string {
    const fromElem = this.host.tables.typing.rec(fromArray).element;
    const toElem = this.host.tables.typing.rec(toArray).element;
    const fromHalf = this.isHalf(fromArray);
    const toHalf = this.isHalf(toArray);
    const fromT = this.storageType(fromArray);
    const src = this.host.alloca(ARRAY);
    this.host.emit(`store ${ARRAY} ${held}, ptr ${src}`);
    this.host.scopes.push({ transient: false, behind: NEWEST, held: [] });
    const out = this.host.alloca(ARRAY);
    this.transfers().own(out, toArray);
    this.host.emit(`store ${ARRAY} zeroinitializer, ptr ${out}`);
    const [lengthAt, dataAt, length, data, index] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.alloca("i64"),
    ];
    this.host.emit(
      `${lengthAt} = getelementptr ${ARRAY}, ptr ${src}, i32 0, i32 1`,
    );
    this.host.emit(
      `${dataAt} = getelementptr ${ARRAY}, ptr ${src}, i32 0, i32 0`,
    );
    this.host.emit(`${length} = load i64, ptr ${lengthAt}`);
    this.host.emit(`${data} = load ptr, ptr ${dataAt}`);
    this.host.emit(`store i64 0, ptr ${index}`);
    const [head, body, next, done] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br label %${head}`);
    this.host.startBlock(head);
    const [k, more] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${k} = load i64, ptr ${index}`);
    this.host.emit(`${more} = icmp slt i64 ${k}, ${length}`);
    this.host.emit(`br i1 ${more}, label %${body}, label %${done}`);
    this.host.startBlock(body);
    const slot = this.host.temp();
    this.host.emit(`${slot} = getelementptr ${fromT}, ptr ${data}, i64 ${k}`);
    let loaded: string;
    if (fromHalf) loaded = this.loadHalf(slot);
    else {
      loaded = this.host.temp();
      this.host.emit(`${loaded} = load ${fromT}, ptr ${slot}`);
    }
    const made = this.keptAs(loaded, fromElem, toElem);
    this.appended(out, toElem, made, toHalf);
    this.host.emit(`br label %${next}`);
    this.host.startBlock(next);
    const after = this.host.temp();
    this.host.emit(`${after} = add i64 ${k}, 1`);
    this.host.emit(`store i64 ${after}, ptr ${index}`);
    this.host.emit(`br label %${head}`);
    this.host.startBlock(done);
    const res = this.futures().unstash(out, toArray);
    this.host.scopes.pop();
    return res;
  }

  // `map`, `filter`, `find`, `some`, `every` and `reduce`: a loop calling the callback with each
  // element, a copy when it copies and otherwise a pointer to it, and its index. The array is
  // only read, so its length and data are read once. `some`, `every` and `find` stop at the
  // first element that decides them.
  callbackLoop(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    written: string,
    array: ArrayType,
    at: string,
  ): string | undefined {
    const backward =
      written === "findLast" ||
      written === "findLastIndex" ||
      written === "reduceRight";
    const method =
      written === "findLast"
        ? "find"
        : written === "findLastIndex"
          ? "findIndex"
          : written === "reduceRight"
            ? "reduce"
            : written;
    const callback: Ref<Expr> = e.args[0]!;
    const init: Ref<Expr> | undefined =
      e.args.length > 1 ? e.args[1]! : undefined;
    const element = this.host.tables.typing.rec(array).element;
    const half = this.isHalf(array);
    const t = this.storageType(array);
    const closure = this.host.typeAt(callback) as ClosureType;
    const target = this.host.callOf(callback)!;
    // The callback and what the loop builds are owned by a scope of their own, so a panic part
    // way drops them.
    this.host.scopes.push({ transient: false, behind: NEWEST, held: [] });
    const env = this.host.alloca(this.host.llvm(closure));
    this.transfers().own(env, closure);
    const line = `store ${this.host.llvm(closure)} ${this.transfers().owned(callback)}, ptr ${env}`;
    this.host.emit(line);
    const takesAcc = this.host.tables.typing.rec(closure).params.length > 0;
    const initType = init !== undefined ? this.host.typeAt(init) : undefined;
    const accumulator = takesAcc
      ? this.host.tables.typing.rec(closure).params[0]!
      : initType !== undefined
        ? this.host.tables.typing.widenLet(initType)
        : element;
    const result =
      method === "forEach"
        ? "void"
        : ((this.transfers().linkedCall(e) ? undefined : this.host.typeAt(e)) ??
          (method === "map"
            ? this.host.tables.typing.arrayType(
                this.host.tables.typing.rec(closure).returns,
              )
            : method === "flatMap"
              ? this.host.tables.typing.lower(
                  this.host.tables.typing.rec(closure).returns,
                )
              : method === "filter"
                ? array
                : method === "find"
                  ? this.host.tables.typing.unionType([element, "null"])
                  : method === "findIndex"
                    ? "i64"
                    : method === "reduce"
                      ? accumulator
                      : "boolean"));
    const building =
      method === "map" || method === "filter" || method === "flatMap";
    const out =
      method === "forEach" ? "" : this.host.alloca(this.host.llvm(result));
    if (out !== "") this.transfers().own(out, result);
    const [lengthAt, dataAt, length, data, index] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.alloca("i64"),
    ];
    this.host.emit(
      `${lengthAt} = getelementptr ${ARRAY}, ptr ${at}, i32 0, i32 1`,
    );
    this.host.emit(
      `${dataAt} = getelementptr ${ARRAY}, ptr ${at}, i32 0, i32 0`,
    );
    this.host.emit(`${length} = load i64, ptr ${lengthAt}`);
    this.host.emit(`${data} = load ptr, ptr ${dataAt}`);
    const elementAt = (cg: Mut<H>, i: string) => {
      const slot = cg.temp();
      cg.emit(`${slot} = getelementptr ${t}, ptr ${data}, i64 ${i}`);
      return slot;
    };
    const load = (cg: Mut<H>, slot: string) => {
      if (half) return new Arrays(cg).loadHalf(slot);
      const v = cg.temp();
      cg.emit(`${v} = load ${t}, ptr ${slot}`);
      return v;
    };
    const reducing = method === "reduce";
    let first = "0";
    if (building) this.host.emit(`store ${ARRAY} zeroinitializer, ptr ${out}`);
    if (method === "findIndex") this.host.emit(`store i64 -1, ptr ${out}`);
    if (method === "find") {
      const line2 = `store ${this.host.llvm(result)} ${this.host.convert("zeroinitializer", "null", result)}, ptr ${out}`;
      this.host.emit(line2);
    }
    if (method === "some" || method === "every")
      this.host.emit(`store i1 ${method === "every"}, ptr ${out}`);
    if (reducing && init !== undefined) {
      const owned2 = this.transfers().owned(init);
      const get2 = this.host.typeAt(init)!;
      const line3 = `store ${this.host.llvm(result)} ${this.host.convert(owned2, get2, result)}, ptr ${out}`;
      this.host.emit(line3);
    }
    if (reducing && init === undefined) {
      // Without an initial value the first element starts, and an empty array has none.
      const [empty, fail, ok] = [
        this.host.temp(),
        this.host.label(),
        this.host.label(),
      ];
      this.host.emit(`${empty} = icmp eq i64 ${length}, 0`);
      this.host.emit(`br i1 ${empty}, label %${fail}, label %${ok}`);
      this.host.startBlock(fail);
      const panicPlace = this.host.where({ start: e.start, end: e.end });
      const line4 = `call void @fsh_rt_panic(ptr ${this.host.cString(`panicked at ${panicPlace}:\nreduce of empty array with no initial value\n`)})`;
      this.transfers().unwinding(line4);
      this.host.emit("unreachable");
      this.host.startBlock(ok);
      let start = "0";
      if (backward) {
        start = this.host.temp();
        this.host.emit(`${start} = sub i64 ${length}, 1`);
      }
      const elementAt2 = elementAt(this.host, start);
      const load2 = load(this.host, elementAt2);
      const copied2 = this.host.copied(load2, element);
      const line5 = `store ${this.host.llvm(result)} ${this.host.convert(copied2, element, result)}, ptr ${out}`;
      this.host.emit(line5);
      first = "1";
    }
    this.host.emit(`store i64 ${first}, ptr ${index}`);
    const [head, body, next, done] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br label %${head}`);
    this.host.startBlock(head);
    const [k, more] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${k} = load i64, ptr ${index}`);
    this.host.emit(`${more} = icmp slt i64 ${k}, ${length}`);
    this.host.emit(`br i1 ${more}, label %${body}, label %${done}`);
    this.host.startBlock(body);
    let i = k;
    if (backward) {
      const last = this.host.temp();
      i = this.host.temp();
      this.host.emit(`${last} = sub i64 ${length}, 1`);
      this.host.emit(`${i} = sub i64 ${last}, ${k}`);
    }
    const slot = elementAt(this.host, i);
    const takes = this.host.tables.typing.rec(closure).params;
    const given =
      takes.length > (reducing ? 1 : 0) ? takes[reducing ? 1 : 0]! : undefined;
    let passed: string[];
    if (given === undefined) {
      passed = [];
    } else {
      if (this.host.isRef(given) && !this.host.isRef(element)) {
        if (half) {
          const loaded = load(this.host, slot);
          const tmp = this.host.alloca("double");
          this.host.emit(`store double ${loaded}, ptr ${tmp}`);
          passed = [`ptr ${tmp}`];
        } else passed = [`ptr ${slot}`];
      } else {
        const loaded = load(this.host, slot);
        const copy = this.host.copied(loaded, element);
        passed = [
          `${this.host.llvm(given)} ${this.host.convert(copy, element, given)}`,
        ];
      }
    }
    if (this.host.tables.typing.rec(closure).params.length > (reducing ? 2 : 1))
      passed.push(`i64 ${i}`);
    // The accumulator moves into a callback that takes it, and otherwise stays until it is replaced.
    if (reducing && takesAcc) {
      const acc = this.futures().unstash(out, result);
      passed.unshift(
        `${this.host.llvm(accumulator)} ${this.host.convert(acc, result, accumulator)}`,
      );
    }
    const slice2 = passed.slice(
      0,
      this.host.bodyAt(target).params.length as i64,
    );
    const machine = this.host.inst(target).future;
    const ran =
      machine !== undefined
        ? this.started(target, env, slice2, machine)
        : this.transfers().invoke(
            target,
            env,
            slice2,
            exprKey(e),
            new Hooks<H>(undefined, undefined),
          );
    // One giving what a type parameter standing for `void` does gives the empty value.
    const gives =
      ran === undefined && method !== "forEach" ? "zeroinitializer" : ran;
    if (method === "map") {
      // A future is boxed as the `Promise<T>` the array holds.
      const kept = this.host.tables.typing.rec(result as ArrayType).element;
      const returns = this.host.tables.typing.rec(closure).returns;
      const v =
        this.host.kindOf(returns) === "future" &&
        isDyn(this.host.tables.typing, kept)
          ? this.host.box(gives!, returns, kept as DynType)
          : gives!;
      const resultHalf = this.isHalf(result);
      this.appended(out, kept, v, resultHalf);
    } else if (method === "forEach") {
      // What the callback gives is dropped; JavaScript's forEach ignores it.
      if (
        gives !== undefined &&
        this.host.needsDrop(this.host.tables.typing.rec(closure).returns)
      )
        this.host.dispose(gives, this.host.tables.typing.rec(closure).returns);
    } else if (method === "flatMap") {
      const many = this.host.alloca(ARRAY);
      const line6 = `store ${ARRAY} ${this.host.convert(gives!, this.host.tables.typing.rec(closure).returns, result)}, ptr ${many}`;
      this.host.emit(line6);
      const line7 = `call void @fsh_rt_array_extend(ptr ${out}, ptr ${many}, i64 ${this.storageBytes(result as ArrayType, "1")})`;
      this.host.emit(line7);
    } else if (reducing) {
      if (!takesAcc && this.host.needsDrop(result)) {
        const held = this.host.holding(
          gives!,
          this.host.tables.typing.rec(closure).returns,
        );
        const unstash2 = this.futures().unstash(out, result);
        this.host.dispose(unstash2, result);
        this.host.letGo(gives!, held);
      }
      const returns = this.host.tables.typing.rec(closure).returns;
      const kept = this.transfers().resultAs(gives!, returns, result, {
        start: e.start,
        end: e.end,
      });
      const line8 = `store ${this.host.llvm(result)} ${kept}, ptr ${out}`;
      this.host.emit(line8);
    } else {
      const everyNarrow =
        method === "every" ? this.host.tree().everyNarrowOf(e.id) : undefined;
      const [hit, miss] = [
        this.host.label(),
        everyNarrow !== undefined ? this.host.label() : next,
      ];
      const returns = this.host.tables.typing.rec(closure).returns;
      const cond =
        returns === "boolean"
          ? gives!
          : this.host.convert(gives!, returns, "boolean");
      // `every` stops at the first element its callback rejects; the others at one it accepts.
      if (method === "every")
        this.host.emit(`br i1 ${cond}, label %${miss}, label %${hit}`);
      else this.host.emit(`br i1 ${cond}, label %${hit}, label %${miss}`);
      if (everyNarrow !== undefined) {
        this.host.startBlock(miss);
        const loadEvery = load(this.host, slot);
        const keptEvery = this.host.tables.typing.rec(
          everyNarrow as ArrayType,
        ).element;
        this.keptCheck(e, written, loadEvery, element, keptEvery);
        this.host.emit(`br label %${next}`);
      }
      this.host.startBlock(hit);
      if (method === "filter") {
        const load3 = load(this.host, slot);
        const kept = this.host.tables.typing.rec(result as ArrayType).element;
        this.keptCheck(e, written, load3, element, kept);
        const made3 = this.keptAs(load3, element, kept);
        const resultHalf = this.isHalf(result);
        this.appended(out, kept, made3, resultHalf);
        this.host.emit(`br label %${next}`);
      } else {
        if (method === "find") {
          const load4 = load(this.host, slot);
          this.keptCheck(e, written, load4, element, result);
          const line9 = `store ${this.host.llvm(result)} ${this.keptAs(load4, element, result)}, ptr ${out}`;
          this.host.emit(line9);
        } else if (method === "findIndex")
          this.host.emit(`store i64 ${i}, ptr ${out}`);
        else this.host.emit(`store i1 ${method === "some"}, ptr ${out}`);
        this.host.emit(`br label %${done}`);
      }
    }
    if (
      method === "map" ||
      method === "flatMap" ||
      method === "forEach" ||
      reducing
    )
      this.host.emit(`br label %${next}`);
    this.host.startBlock(next);
    const after = this.host.temp();
    this.host.emit(`${after} = add i64 ${k}, 1`);
    this.host.emit(`store i64 ${after}, ptr ${index}`);
    this.host.emit(`br label %${head}`);
    this.host.startBlock(done);
    // What the callback left of its captures drops once, after the last call.
    if (this.host.needsDrop(closure)) {
      const unstash3 = this.futures().unstash(env, closure);
      this.host.dispose(unstash3, closure);
    }
    if (method === "forEach") {
      this.host.scopes.pop();
      return undefined;
    }
    const v = this.futures().unstash(out, result);
    this.host.scopes.pop();
    if (!this.host.typed(e) && this.host.needsDrop(result))
      this.host.pending.push({ v, type: result });
    return this.transfers().chained(e, v, result);
  }

  // `at(i)`: a clone of the element `i` names, counting back from the end when it is negative,
  // or nothing outside the array.
  elementAt(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    array: ArrayType,
    at: string,
  ): string {
    const element = this.host.tables.typing.rec(array).element;
    const option = this.host.tables.typing.unionType([element, "null"]);
    const i = this.host.value(e.args[0]!, false);
    const [lengthAt, length, negative, fromEnd, k, low, high, outside] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(
      `${lengthAt} = getelementptr ${ARRAY}, ptr ${at}, i32 0, i32 1`,
    );
    this.host.emit(`${length} = load i64, ptr ${lengthAt}`);
    this.host.emit(`${negative} = icmp slt i64 ${i}, 0`);
    this.host.emit(`${fromEnd} = add i64 ${length}, ${i}`);
    this.host.emit(`${k} = select i1 ${negative}, i64 ${fromEnd}, i64 ${i}`);
    this.host.emit(`${low} = icmp slt i64 ${k}, 0`);
    this.host.emit(`${high} = icmp sge i64 ${k}, ${length}`);
    this.host.emit(`${outside} = or i1 ${low}, ${high}`);
    const [some, none, end] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br i1 ${outside}, label %${none}, label %${some}`);
    this.host.startBlock(some);
    const [dataAt, data, slot] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(
      `${dataAt} = getelementptr ${ARRAY}, ptr ${at}, i32 0, i32 0`,
    );
    const st = this.storageType(array);
    this.host.emit(`${data} = load ptr, ptr ${dataAt}`);
    this.host.emit(`${slot} = getelementptr ${st}, ptr ${data}, i64 ${k}`);
    const v = this.loadSlot(array, slot);
    const copied2 = this.host.copied(v, element);
    const held = this.host.convert(copied2, element, option);
    const someEnd = this.host.block;
    this.host.emit(`br label %${end}`);
    this.host.startBlock(none);
    const nothing = this.host.convert("zeroinitializer", "null", option);
    const noneEnd = this.host.block;
    this.host.emit(`br label %${end}`);
    this.host.startBlock(end);
    const result = this.host.temp();
    this.host.emit(
      `${result} = phi ${this.host.llvm(option)} [ ${held}, %${someEnd} ], [ ${nothing}, %${noneEnd} ]`,
    );
    if (this.host.typed(e)) {
      const get2 = this.host.typeAt(e)!;
      return this.host.convert(result, option, get2);
    }
    this.host.pending.push({ v: result, type: option });
    return result;
  }

  // `sort`: a merge sort emitted for the function it compares through, which calls the comparator
  // with the two elements, or orders numbers and strings when there is none.
  sorted(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    array: ArrayType,
    at: string,
  ): undefined {
    const element = this.host.tables.typing.rec(array).element;
    const half = this.isHalf(array);
    const compare: Ref<Expr> | undefined =
      e.args.length > 0 ? e.args[0]! : undefined;
    const closure =
      compare !== undefined
        ? (this.host.typeAt(compare) as ClosureType)
        : undefined;
    let env = "null";
    let through: string;
    if (compare !== undefined && closure !== undefined) {
      const target = this.host.callOf(compare)!;
      env = this.host.alloca(this.host.llvm(closure));
      const line = `store ${this.host.llvm(closure)} ${this.transfers().owned(compare)}, ptr ${env}`;
      this.host.emit(line);
      // Its own owner, since code emitted twice, as a `finally` is, makes two: the instance and the
      // labels made in it so far, which no other function's code changes.
      const owner = `${this.host.symbol(this.host.current)} ${this.host.labels}`;
      const line3 = `${this.host.siteName({ start: compare.start, end: compare.end })} ${owner}`;
      through = `@fsh.sort.compare.${this.host.stableId("sort.compare", line3, owner)}`;
      this.dynamic().thunk(
        through,
        "i32",
        (cg) => {
          const copyGuarded = (
            cg: Mut<H>,
            v: string,
            type: Type,
            cleanup?: (cg: Mut<H>) => void,
          ): string => {
            const r = cg.recOf(type);
            if (r?.kind === "interior" && !isLock(r))
              return copyGuarded(cg, v, r.of, cleanup);
            if (r?.kind === "pattern")
              return copyGuarded(cg, v, "string", cleanup);
            if (r?.kind === "brand") return copyGuarded(cg, v, r.base, cleanup);
            if (
              !cg.needsDrop(type) ||
              type === "string" ||
              type === "bigint" ||
              r?.kind === "handle"
            )
              return cg.copied(v, type);
            return new Statements(cg).copiedWhole(
              v,
              type as Exclude<Type, string>,
              cleanup,
            );
          };
          const loadArg = (
            cg: Mut<H>,
            p: string,
            given: Type,
            cleanup?: (cg: Mut<H>) => void,
          ): { arg: string; copied?: string; type?: Type } => {
            if (cg.isRef(given) && !cg.isRef(element)) {
              if (half) {
                const v = new Arrays(cg).loadHalf(p);
                const tmp = cg.alloca("double");
                cg.emit(`store double ${v}, ptr ${tmp}`);
                return { arg: `ptr ${tmp}` };
              }
              return { arg: `ptr ${p}` };
            }
            let v: string;
            if (half) {
              v = new Arrays(cg).loadHalf(p);
            } else {
              v = cg.temp();
              cg.emit(`${v} = load ${cg.llvm(element)}, ptr ${p}`);
            }
            const copied2 = copyGuarded(cg, v, element, cleanup);
            const conv = cg.convert(copied2, element, given);
            return {
              arg: `${cg.llvm(given)} ${conv}`,
              copied: conv,
              type: given,
            };
          };
          const takes = cg.tables.typing.rec(closure).params;
          const want = Math.min(
            2,
            Math.min(takes.length, cg.bodyAt(target).params.length),
          );
          let args: string[] = [];
          let firstCopy: string | undefined = undefined;
          let firstType: Type | undefined = undefined;
          if (want > 0) {
            const r0 = loadArg(cg, "%a", takes[0]!);
            args.push(r0.arg);
            firstCopy = r0.copied;
            firstType = r0.type;
          }
          if (want > 1) {
            const aCopy = firstCopy;
            const aType = firstType;
            let aSlot = "";
            if (
              aCopy !== undefined &&
              aType !== undefined &&
              cg.needsDrop(aType)
            ) {
              aSlot = cg.alloca(cg.llvm(aType));
              cg.emit(`store ${cg.llvm(aType)} ${aCopy}, ptr ${aSlot}`);
            }
            const r1 = loadArg(
              cg,
              "%b",
              takes[1]!,
              aSlot !== ""
                ? move (pad: Mut<H>) => {
                    const av = pad.temp();
                    pad.emit(`${av} = load ${pad.llvm(aType!)}, ptr ${aSlot}`);
                    pad.dispose(av, aType!);
                  }
                : undefined,
            );
            args.push(r1.arg);
          }
          const invoke2 = new Transfers(cg).invoke(target, "%p", args)!;
          const line2 = `ret i32 ${new Arrays(cg).sign(invoke2, cg.tables.typing.rec(closure).returns)}`;
          cg.emit(line2);
        },
        ["ptr %a", "ptr %b"],
      );
    } else through = this.order(element, half);
    this.detach(at, array);
    const [lengthAt, dataAt, length, data] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(
      `${lengthAt} = getelementptr ${ARRAY}, ptr ${at}, i32 0, i32 1`,
    );
    this.host.emit(
      `${dataAt} = getelementptr ${ARRAY}, ptr ${at}, i32 0, i32 0`,
    );
    this.host.emit(`${length} = load i64, ptr ${lengthAt}`);
    this.host.emit(`${data} = load ptr, ptr ${dataAt}`);
    // The scratch buffer is codegen's, so a comparator's panic frees it too.
    const [size, room, buffer] = [
      this.storageBytes(array, "1"),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${room} = mul i64 ${length}, ${size}`);
    this.host.emit(`${buffer} = call ptr @fsh_rt_array_alloc(i64 ${room})`);
    const comparing: Type | undefined = closure;
    const sorting = this.sortThrough(through, element, half);
    this.transfers().unwinding(
      `call void ${sorting}(ptr ${data}, i64 ${length}, ptr ${env}, ptr ${buffer})`,
      undefined,
      (cg: Mut<H>) => {
        cg.emit(`call void @fsh_rt_free(ptr ${buffer})`);
        if (comparing !== undefined)
          new Dynamic(cg).dropStashed(env, comparing);
      },
    );
    this.host.emit(`call void @fsh_rt_free(ptr ${buffer})`);
    if (comparing !== undefined) this.dynamic().dropStashed(env, comparing);
    return undefined;
  }

  // A stable merge sort of an array's elements through a comparing function, using a buffer as
  // long as the array: runs of 16 sorted by swapping neighbours, then merged in pairs into the
  // buffer and copied back, a pair already in order left as it is. The array holds every element
  // exactly once whenever the comparator runs, so a panic in it leaves the array whole for its
  // drop. The right element goes first only when it orders strictly before, keeping equal ones in
  // their order.
  sortThrough(
    this: Mut<this>,
    through: string,
    element: Type,
    half = false,
  ): string {
    const name = `${through}.sort`;
    if (this.host.sorts.has(name)) return name;
    this.host.sorts.add(name);
    this.host.intrinsics.add(
      "declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)",
    );
    const t = half ? "half" : this.host.llvm(element);
    const cmp = (r: string, x: string, y: string) =>
      `  ${r} = call i32 ${through}(ptr %env, ptr ${x}, ptr ${y})`;
    const lines = [
      `define internal void ${name}(ptr %data, i64 %n, ptr %env, ptr %buf) ${this.host.unwinds} {`,
      "entry:",
      "  %lo.s = alloca i64",
      "  %i.s = alloca i64",
      "  %j.s = alloca i64",
      "  %w.s = alloca i64",
      "  %a.s = alloca i64",
      "  %b.s = alloca i64",
      "  %k.s = alloca i64",
      `  %one = getelementptr ${t}, ptr null, i64 1`,
      "  %size = ptrtoint ptr %one to i64",
      "  store i64 0, ptr %lo.s",
      "  br label %run",
      "run:",
      "  %lo = load i64, ptr %lo.s",
      "  %runs = icmp slt i64 %lo, %n",
      "  br i1 %runs, label %run.start, label %pass.first",
      "run.start:",
      "  %end = add i64 %lo, 16",
      "  %short = icmp slt i64 %end, %n",
      "  %hi = select i1 %short, i64 %end, i64 %n",
      "  %next = add i64 %lo, 1",
      "  store i64 %next, ptr %i.s",
      "  br label %insert",
      "insert:",
      "  %i = load i64, ptr %i.s",
      "  %inserting = icmp slt i64 %i, %hi",
      "  br i1 %inserting, label %insert.body, label %run.next",
      "insert.body:",
      "  store i64 %i, ptr %j.s",
      "  br label %sink",
      "sink:",
      "  %j = load i64, ptr %j.s",
      "  %above = icmp sgt i64 %j, %lo",
      "  br i1 %above, label %sink.compare, label %insert.next",
      "sink.compare:",
      "  %before = sub i64 %j, 1",
      `  %pj = getelementptr ${t}, ptr %data, i64 %j`,
      `  %pb = getelementptr ${t}, ptr %data, i64 %before`,
      cmp("%c", "%pj", "%pb"),
      "  %less = icmp slt i32 %c, 0",
      "  br i1 %less, label %sink.swap, label %insert.next",
      "sink.swap:",
      `  %vj = load ${t}, ptr %pj`,
      `  %vb = load ${t}, ptr %pb`,
      `  store ${t} %vb, ptr %pj`,
      `  store ${t} %vj, ptr %pb`,
      "  store i64 %before, ptr %j.s",
      "  br label %sink",
      "insert.next:",
      "  %i1 = add i64 %i, 1",
      "  store i64 %i1, ptr %i.s",
      "  br label %insert",
      "run.next:",
      "  store i64 %hi, ptr %lo.s",
      "  br label %run",
      "pass.first:",
      "  store i64 16, ptr %w.s",
      "  br label %pass",
      "pass:",
      "  %w = load i64, ptr %w.s",
      "  %passing = icmp slt i64 %w, %n",
      "  br i1 %passing, label %pass.start, label %done",
      "pass.start:",
      "  store i64 0, ptr %lo.s",
      "  br label %pair",
      "pair:",
      "  %plo = load i64, ptr %lo.s",
      "  %mid = add i64 %plo, %w",
      "  %paired = icmp slt i64 %mid, %n",
      "  br i1 %paired, label %pair.check, label %pass.next",
      "pair.check:",
      "  %w2 = shl i64 %w, 1",
      "  %far = add i64 %plo, %w2",
      "  %inside = icmp slt i64 %far, %n",
      "  %high = select i1 %inside, i64 %far, i64 %n",
      "  %last = sub i64 %mid, 1",
      `  %pmid = getelementptr ${t}, ptr %data, i64 %mid`,
      `  %plast = getelementptr ${t}, ptr %data, i64 %last`,
      cmp("%c0", "%pmid", "%plast"),
      "  %unordered = icmp slt i32 %c0, 0",
      "  br i1 %unordered, label %merge, label %pair.next",
      "merge:",
      "  store i64 %plo, ptr %a.s",
      "  store i64 %mid, ptr %b.s",
      "  store i64 %plo, ptr %k.s",
      "  br label %step",
      "step:",
      "  %a = load i64, ptr %a.s",
      "  %b = load i64, ptr %b.s",
      "  %k = load i64, ptr %k.s",
      "  %lefts = icmp slt i64 %a, %mid",
      "  %rights = icmp slt i64 %b, %high",
      "  %both = and i1 %lefts, %rights",
      "  br i1 %both, label %step.compare, label %rest",
      "step.compare:",
      `  %pa = getelementptr ${t}, ptr %data, i64 %a`,
      `  %pr = getelementptr ${t}, ptr %data, i64 %b`,
      cmp("%c1", "%pr", "%pa"),
      "  %right = icmp slt i32 %c1, 0",
      `  %pk = getelementptr ${t}, ptr %buf, i64 %k`,
      "  %k1 = add i64 %k, 1",
      "  store i64 %k1, ptr %k.s",
      // Chosen without a branch, which on unordered input is mispredicted half the time.
      "  %pick = select i1 %right, ptr %pr, ptr %pa",
      `  %v = load ${t}, ptr %pick`,
      `  store ${t} %v, ptr %pk`,
      "  %rightStep = zext i1 %right to i64",
      "  %leftStep = sub i64 1, %rightStep",
      "  %b1 = add i64 %b, %rightStep",
      "  store i64 %b1, ptr %b.s",
      "  %a1 = add i64 %a, %leftStep",
      "  store i64 %a1, ptr %a.s",
      "  br label %step",
      // What is left of the left run follows in the buffer; what is left of the right run is
      // already where it belongs, so only the buffer's part is copied back.
      "rest:",
      "  %left = sub i64 %mid, %a",
      "  %leftBytes = mul i64 %left, %size",
      `  %from = getelementptr ${t}, ptr %data, i64 %a`,
      `  %to = getelementptr ${t}, ptr %buf, i64 %k`,
      "  call void @llvm.memcpy.p0.p0.i64(ptr %to, ptr %from, i64 %leftBytes, i1 false)",
      "  %kend = add i64 %k, %left",
      "  %merged = sub i64 %kend, %plo",
      "  %mergedBytes = mul i64 %merged, %size",
      `  %back = getelementptr ${t}, ptr %data, i64 %plo`,
      `  %out = getelementptr ${t}, ptr %buf, i64 %plo`,
      "  call void @llvm.memcpy.p0.p0.i64(ptr %back, ptr %out, i64 %mergedBytes, i1 false)",
      "  br label %pair.next",
      "pair.next:",
      "  %plo2 = add i64 %plo, %w2",
      "  store i64 %plo2, ptr %lo.s",
      "  br label %pair",
      "pass.next:",
      "  %wn = shl i64 %w, 1",
      "  store i64 %wn, ptr %w.s",
      "  br label %pass",
      "done:",
      "  ret void",
      "}",
      "",
    ];
    for (const line of lines) this.host.out.push(line);
    return name;
  }

  // -1, 0 or 1 for a comparator's number, as its sign; NaN is 0, keeping the order.
  sign(this: Mut<this>, v: string, type: Type): string {
    const t = this.host.tables.typing.lower(type);
    const [less, more, some, result] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    const ty = this.host.llvm(t);
    if (isFloat(t)) {
      this.host.emit(`${less} = fcmp olt ${ty} ${v}, 0.0`);
      this.host.emit(`${more} = fcmp ogt ${ty} ${v}, 0.0`);
    } else {
      const signed = isInteger(t) && integerInfo(t).signed;
      this.host.emit(`${less} = icmp ${signed ? "slt" : "ult"} ${ty} ${v}, 0`);
      this.host.emit(`${more} = icmp ${signed ? "sgt" : "ugt"} ${ty} ${v}, 0`);
    }
    this.host.emit(`${some} = select i1 ${more}, i32 1, i32 0`);
    this.host.emit(`${result} = select i1 ${less}, i32 -1, i32 ${some}`);
    return result;
  }

  // The default order for an element type: numbers by value, strings by UTF-16 code units.
  order(this: Mut<this>, element: Type, half = false): string {
    const t = this.host.tables.typing.lower(element);
    const key = half ? "f16" : this.host.tables.typing.keyId(t);
    const known = this.host.orders.get(key);
    if (known !== undefined && known !== "") return known;
    const described2 = half ? "f16" : this.host.tables.typing.described(t);
    const name = `@fsh.sort.order.${this.host.stableId("sort.order", described2, key)}`;
    this.host.orders.set(key, name);
    this.dynamic().thunk(
      name,
      "i32",
      (cg) => {
        let a: string;
        let b: string;
        if (half) {
          a = new Arrays(cg).loadHalf("%a");
          b = new Arrays(cg).loadHalf("%b");
        } else {
          a = cg.temp();
          b = cg.temp();
          cg.emit(`${a} = load ${cg.llvm(t)}, ptr %a`);
          cg.emit(`${b} = load ${cg.llvm(t)}, ptr %b`);
        }
        if (t === "string") {
          const result = cg.temp();
          cg.emit(
            `${result} = call i32 @fsh_rt_str_compare(ptr ${a}, ptr ${b})`,
          );
          cg.emit(`ret i32 ${result}`);
          return;
        }
        // A subtraction could overflow, so the two are compared instead.
        const [less, more, some, result] = [
          cg.temp(),
          cg.temp(),
          cg.temp(),
          cg.temp(),
        ];
        if (isFloat(t)) {
          cg.emit(`${less} = fcmp olt ${cg.llvm(t)} ${a}, ${b}`);
          cg.emit(`${more} = fcmp ogt ${cg.llvm(t)} ${a}, ${b}`);
        } else {
          const signed = isInteger(t) && integerInfo(t).signed;
          cg.emit(
            `${less} = icmp ${signed ? "slt" : "ult"} ${cg.llvm(t)} ${a}, ${b}`,
          );
          cg.emit(
            `${more} = icmp ${signed ? "sgt" : "ugt"} ${cg.llvm(t)} ${a}, ${b}`,
          );
        }
        cg.emit(`${some} = select i1 ${more}, i32 1, i32 0`);
        cg.emit(`${result} = select i1 ${less}, i32 -1, i32 ${some}`);
        cg.emit(`ret i32 ${result}`);
      },
      ["ptr %a", "ptr %b"],
    );
    return name;
  }

  // `toReversed`, `toSorted`, `toSpliced` and `with`: a clone of the array, changed as `reverse`,
  // `sort`, `splice` and a write change theirs. The clone is held as a statement value until the
  // arguments and a comparator have run, so their panics drop it; until then it is unchanged, or
  // only permuted in its own buffer.
  copying(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    method: string,
    array: ArrayType,
    at: string,
  ): string {
    const element = this.host.tables.typing.rec(array).element;
    const half = this.isHalf(array);
    const t = this.storageType(array);
    const [lengthAt, length] = [this.host.temp(), this.host.temp()];
    this.host.emit(
      `${lengthAt} = getelementptr ${ARRAY}, ptr ${at}, i32 0, i32 1`,
    );
    this.host.emit(`${length} = load i64, ptr ${lengthAt}`);
    // `with` checks its position, then writes over the clone's element, dropping the old one.
    let index: string | undefined = undefined;
    let given: string | undefined = undefined;
    const placed =
      method !== "with"
        ? undefined
        : this.transfers().delivered<[string, string]>(
            (cg): [string, string] => {
              const operand = cg.value(e.args[0]!, false);
              const owned2 = new Transfers(cg).owned(e.args[1]!);
              const [i, v] = [operand, new Transfers(cg).hand(owned2, element)];
              const [negative, fromEnd, k, outside, fail, ok] = [
                cg.temp(),
                cg.temp(),
                cg.temp(),
                cg.temp(),
                cg.label(),
                cg.label(),
              ];
              cg.emit(`${negative} = icmp slt i64 ${i}, 0`);
              cg.emit(`${fromEnd} = add i64 ${length}, ${i}`);
              cg.emit(`${k} = select i1 ${negative}, i64 ${fromEnd}, i64 ${i}`);
              cg.emit(`${outside} = icmp uge i64 ${k}, ${length}`);
              cg.emit(`br i1 ${outside}, label %${fail}, label %${ok}`);
              cg.startBlock(fail);
              const panicPlace = cg.where({ start: e.start, end: e.end });
              const line = `call void @fsh_rt_panic_index(ptr ${cg.cString(`panicked at ${panicPlace}:\n`)}, i64 ${length}, i64 ${i})`;
              new Transfers(cg).unwinding(line);
              cg.emit("unreachable");
              cg.startBlock(ok);
              return [k, v];
            },
          );
    if (placed !== undefined) [index, given] = placed;
    const whole = this.host.temp();
    this.host.emit(`${whole} = load ${ARRAY}, ptr ${at}`);
    const copy = this.host.alloca(ARRAY);
    if (given !== undefined)
      this.host.pending.push({ v: given, type: element });
    // A temporary spilled for the call is taken over rather than copied: its slot no longer drops it.
    const made = this.host.pending.findIndex(
      (p) => p.slot === at && p.home === true,
    );
    if (made >= 0) this.host.pending.splice(made, 1);
    const held: { v: string; type: Type } = {
      v: made >= 0 ? whole : this.host.copied(whole, array),
      type: array,
    };
    this.host.emit(`store ${ARRAY} ${held.v}, ptr ${copy}`);
    this.host.pending.push({ v: held.v, type: held.type });
    if (method === "toReversed") this.changed(e, "reverse", array, copy);
    if (method === "toSorted") this.sorted(e, array, copy);
    if (method === "toSpliced" && e.args.length > 0) {
      const removed = this.changed(e, "splice", array, copy)!;
      if (this.host.typed(e)) this.host.dispose(removed, array);
    }
    this.transfers().unpend(held.v, held.type);
    if (given !== undefined) this.transfers().unpend(given, element);
    if (index !== undefined) {
      this.detach(copy, array);
      const [dataAt, data, slot, old] = [
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      this.host.emit(
        `${dataAt} = getelementptr ${ARRAY}, ptr ${copy}, i32 0, i32 0`,
      );
      this.host.emit(`${data} = load ptr, ptr ${dataAt}`);
      this.host.emit(`${slot} = getelementptr ${t}, ptr ${data}, i64 ${index}`);
      if (half) {
        this.storeHalf(given!, slot);
      } else {
        this.host.emit(`${old} = load ${t}, ptr ${slot}`);
        this.host.emit(`store ${t} ${given!}, ptr ${slot}`);
        this.host.dispose(old, element);
      }
    }
    const v = this.host.temp();
    this.host.emit(`${v} = load ${ARRAY}, ptr ${copy}`);
    if (!this.host.typed(e)) this.host.pending.push({ v, type: array });
    return v;
  }

  // `shift`, `unshift`, `splice`, `reverse`, `fill` and `copyWithin`. Elements move in and out
  // bitwise, through the runtime's gap and take helpers; only `fill` and `copyWithin` make copies,
  // each stored before the element it replaces is dropped.
  changed(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    method: string,
    array: ArrayType,
    at: string,
  ): string | undefined {
    const element = this.host.tables.typing.rec(array).element;
    const half = this.isHalf(array);
    const t = this.storageType(array);
    const size = this.storageBytes(array, "1");
    // What the call takes over is dropped if a later argument panics before the call.
    const args = this.transfers().delivered((cg) => {
      let given: string[] = [];
      for (let i: usize = 0; i < e.args.length; i++) {
        const a: Ref<Expr> = e.args[i]!;
        if (
          (method === "splice" && i >= 2) ||
          method === "unshift" ||
          (method === "fill" && i === 0)
        ) {
          const owned3 = new Transfers(cg).owned(a);
          given.push(new Transfers(cg).hand(owned3, element));
        } else given.push(cg.value(a, false));
      }
      return given;
    });
    const [lengthAt, length] = [this.host.temp(), this.host.temp()];
    this.host.emit(
      `${lengthAt} = getelementptr ${ARRAY}, ptr ${at}, i32 0, i32 1`,
    );
    this.host.emit(`${length} = load i64, ptr ${lengthAt}`);
    // The values given, stored from index `from` on.
    const placed = (cg: Mut<H>, values: string[], from: string) => {
      const [dataAt, data] = [cg.temp(), cg.temp()];
      cg.emit(`${dataAt} = getelementptr ${ARRAY}, ptr ${at}, i32 0, i32 0`);
      cg.emit(`${data} = load ptr, ptr ${dataAt}`);
      let iAt: usize = 0;
      for (const v of values) {
        const i = iAt;
        iAt++;
        const [index, slot] = [cg.temp(), cg.temp()];
        cg.emit(`${index} = add i64 ${from}, ${i}`);
        cg.emit(`${slot} = getelementptr ${t}, ptr ${data}, i64 ${index}`);
        if (half) new Arrays(cg).storeHalf(v, slot);
        else cg.emit(`store ${t} ${v}, ptr ${slot}`);
      }
    };
    if (method === "reverse") {
      this.host.emit(`call void @fsh_rt_array_reverse(ptr ${at}, i64 ${size})`);
      return undefined;
    }
    if (method === "unshift") {
      if (args.length === 0) return undefined;
      this.host.emit(
        `call void @fsh_rt_array_open(ptr ${at}, i64 0, i64 ${args.length}, i64 ${size})`,
      );
      placed(this.host, args, "0");
      return undefined;
    }
    if (method === "shift") {
      const option = this.host.tables.typing.unionType([element, "null"]);
      const [empty, some, none, end] = [
        this.host.temp(),
        this.host.label(),
        this.host.label(),
        this.host.label(),
      ];
      this.host.emit(`${empty} = icmp eq i64 ${length}, 0`);
      this.host.emit(`br i1 ${empty}, label %${none}, label %${some}`);
      this.host.startBlock(some);
      const taken = this.host.alloca(ARRAY);
      this.host.emit(
        `call void @fsh_rt_array_take(ptr ${at}, i64 0, i64 1, i64 ${size}, ptr ${taken})`,
      );
      const [dataAt, data] = [this.host.temp(), this.host.temp()];
      this.host.emit(
        `${dataAt} = getelementptr ${ARRAY}, ptr ${taken}, i32 0, i32 0`,
      );
      this.host.emit(`${data} = load ptr, ptr ${dataAt}`);
      const v = this.loadSlot(array, data);
      this.host.emit(`call void @fsh_rt_free(ptr ${data})`);
      const held = this.host.convert(v, element, option);
      const someEnd = this.host.block;
      this.host.emit(`br label %${end}`);
      this.host.startBlock(none);
      const nothing = this.host.convert("zeroinitializer", "null", option);
      const noneEnd = this.host.block;
      this.host.emit(`br label %${end}`);
      this.host.startBlock(end);
      const result = this.host.temp();
      this.host.emit(
        `${result} = phi ${this.host.llvm(option)} [ ${held}, %${someEnd} ], [ ${nothing}, %${noneEnd} ]`,
      );
      if (this.host.typed(e)) {
        const get2 = this.host.typeAt(e)!;
        return this.host.convert(result, option, get2);
      }
      this.host.pending.push({ v: result, type: option });
      return result;
    }
    if (method === "splice") {
      const start = this.position(args[0]!, length);
      const room = this.host.temp();
      this.host.emit(`${room} = sub i64 ${length}, ${start}`);
      let count = room;
      if (args.length > 1) {
        // A count below zero removes nothing, and one past the end removes what is there.
        const [negative, atLeast, over, kept] = [
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
        ];
        this.host.emit(`${negative} = icmp slt i64 ${args[1]!}, 0`);
        this.host.emit(
          `${atLeast} = select i1 ${negative}, i64 0, i64 ${args[1]!}`,
        );
        this.host.emit(`${over} = icmp sgt i64 ${atLeast}, ${room}`);
        this.host.emit(
          `${kept} = select i1 ${over}, i64 ${room}, i64 ${atLeast}`,
        );
        count = kept;
      }
      const removed = this.host.alloca(ARRAY);
      const items = args.slice(2);
      if (items.length > 0) {
        this.host.emit(
          `call void @fsh_rt_array_splice(ptr ${at}, i64 ${start}, i64 ${count}, i64 ${items.length}, i64 ${size}, ptr ${removed})`,
        );
        placed(this.host, items, start);
      } else
        this.host.emit(
          `call void @fsh_rt_array_take(ptr ${at}, i64 ${start}, i64 ${count}, i64 ${size}, ptr ${removed})`,
        );
      const v = this.host.temp();
      this.host.emit(`${v} = load ${ARRAY}, ptr ${removed}`);
      if (!this.host.typed(e)) this.host.pending.push({ v, type: array });
      return v;
    }
    if (method === "copyWithin") {
      this.detach(at, array);
      this.copiedWithin(args, element, length, at, half);
      return undefined;
    }
    // `fill`: a copy of the value in each slot of the range, then the value itself dropped.
    this.detach(at, array);
    const given = args[0]!;
    this.host.pending.push({ v: given, type: element });
    const from = args.length > 1 ? this.position(args[1]!, length) : "0";
    const to = args.length > 2 ? this.position(args[2]!, length) : length;
    const index = this.host.alloca("i64");
    this.host.emit(`store i64 ${from}, ptr ${index}`);
    const [head, body, done] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br label %${head}`);
    this.host.startBlock(head);
    const [i, more, dataAt, data, slot, old, after] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${i} = load i64, ptr ${index}`);
    this.host.emit(`${more} = icmp slt i64 ${i}, ${to}`);
    this.host.emit(`br i1 ${more}, label %${body}, label %${done}`);
    this.host.startBlock(body);
    const copy = this.host.copied(given, element);
    this.host.emit(
      `${dataAt} = getelementptr ${ARRAY}, ptr ${at}, i32 0, i32 0`,
    );
    this.host.emit(`${data} = load ptr, ptr ${dataAt}`);
    this.host.emit(`${slot} = getelementptr ${t}, ptr ${data}, i64 ${i}`);
    if (half) {
      this.storeHalf(copy, slot);
    } else {
      this.host.emit(`${old} = load ${t}, ptr ${slot}`);
      this.host.emit(`store ${t} ${copy}, ptr ${slot}`);
      this.host.dispose(old, element);
    }
    this.host.emit(`${after} = add i64 ${i}, 1`);
    this.host.emit(`store i64 ${after}, ptr ${index}`);
    this.host.emit(`br label %${head}`);
    this.host.startBlock(done);
    this.transfers().unpend(given, element);
    this.host.dispose(given, element);
    return undefined;
  }

  // `copyWithin(target, start, end?)`: a clone of each element of the range written over the
  // element `target - start` on, which drops. Copying back to front when the range runs over its
  // destination reads each element before it is written, as through a buffer.
  copiedWithin(
    this: Mut<this>,
    args: Ref<string[]>,
    element: Type,
    length: string,
    at: string,
    half = false,
  ) {
    const t = half ? "half" : this.host.llvm(element);
    const to = this.position(args[0]!, length);
    const from = this.position(args[1]!, length);
    const end = args.length > 2 ? this.position(args[2]!, length) : length;
    const [span, room, shorter, count, after, ahead, overlaps, backward, last] =
      [
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
    this.host.emit(`${span} = sub i64 ${end}, ${from}`);
    this.host.emit(`${room} = sub i64 ${length}, ${to}`);
    this.host.emit(`${shorter} = icmp slt i64 ${span}, ${room}`);
    this.host.emit(`${count} = select i1 ${shorter}, i64 ${span}, i64 ${room}`);
    this.host.emit(`${after} = add i64 ${from}, ${count}`);
    this.host.emit(`${ahead} = icmp slt i64 ${from}, ${to}`);
    this.host.emit(`${overlaps} = icmp slt i64 ${to}, ${after}`);
    this.host.emit(`${backward} = and i1 ${ahead}, ${overlaps}`);
    this.host.emit(`${last} = sub i64 ${count}, 1`);
    const index = this.host.alloca("i64");
    this.host.emit(`store i64 0, ptr ${index}`);
    const [head, body, done] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br label %${head}`);
    this.host.startBlock(head);
    const [k, more, back, j, dataAt, data, source, target, v, old, next] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${k} = load i64, ptr ${index}`);
    this.host.emit(`${more} = icmp slt i64 ${k}, ${count}`);
    this.host.emit(`br i1 ${more}, label %${body}, label %${done}`);
    this.host.startBlock(body);
    this.host.emit(`${back} = sub i64 ${last}, ${k}`);
    this.host.emit(`${j} = select i1 ${backward}, i64 ${back}, i64 ${k}`);
    this.host.emit(
      `${dataAt} = getelementptr ${ARRAY}, ptr ${at}, i32 0, i32 0`,
    );
    this.host.emit(`${data} = load ptr, ptr ${dataAt}`);
    const [i, o] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${i} = add i64 ${from}, ${j}`);
    this.host.emit(`${o} = add i64 ${to}, ${j}`);
    this.host.emit(`${source} = getelementptr ${t}, ptr ${data}, i64 ${i}`);
    this.host.emit(`${target} = getelementptr ${t}, ptr ${data}, i64 ${o}`);
    this.host.emit(`${v} = load ${t}, ptr ${source}`);
    if (half) {
      this.host.emit(`store half ${v}, ptr ${target}`);
    } else {
      const copy = this.host.copied(v, element);
      this.host.emit(`${old} = load ${t}, ptr ${target}`);
      this.host.emit(`store ${t} ${copy}, ptr ${target}`);
      this.host.dispose(old, element);
    }
    this.host.emit(`${next} = add i64 ${k}, 1`);
    this.host.emit(`store i64 ${next}, ptr ${index}`);
    this.host.emit(`br label %${head}`);
    this.host.startBlock(done);
  }

  // Where `lastIndexOf` searches back from, as an end past it: a negative position counts from
  // the end, and one past the last element starts at the last.
  lastFrom(this: Mut<this>, v: string, length: string): string {
    const [negative, fromEnd, k, last, past, kept, end] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${negative} = icmp slt i64 ${v}, 0`);
    this.host.emit(`${fromEnd} = add i64 ${length}, ${v}`);
    this.host.emit(`${k} = select i1 ${negative}, i64 ${fromEnd}, i64 ${v}`);
    this.host.emit(`${last} = sub i64 ${length}, 1`);
    this.host.emit(`${past} = icmp sgt i64 ${k}, ${last}`);
    this.host.emit(`${kept} = select i1 ${past}, i64 ${last}, i64 ${k}`);
    this.host.emit(`${end} = add i64 ${kept}, 1`);
    return end;
  }

  // `concat` and `flat`: a new array of clones, of this array's elements then each argument's,
  // or of the elements of each array this one holds.
  gathered(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    method: string,
    array: ArrayType,
    at: string,
  ): string {
    const result =
      (this.transfers().linkedCall(e) ? undefined : this.host.typeAt(e)) ??
      (method === "concat"
        ? array
        : this.host.tables.typing.lower(
            this.host.tables.typing.rec(array).element,
          ));
    const out = this.host.alloca(ARRAY);
    this.host.emit(`store ${ARRAY} zeroinitializer, ptr ${out}`);
    // Each element of the array at `from`, cloned onto the end of the result.
    if (method === "flat") {
      // The checker replaced the depth with the number of levels it flattens.
      let levels = 1n;
      for (const a of e.args) if (a.kind === "int") levels = a.value;
      let chain: Type[] = [this.host.tables.typing.rec(array).element];
      for (let i = 0n; i < levels; i += 1n) {
        const nested = this.host.tables.typing.lower(
          chain[chain.length - 1]!,
        ) as ArrayType;
        chain.push(this.host.tables.typing.rec(nested).element);
      }
      this.host.cloneAll(out, at, chain[0]!, chain.slice(1));
    } else {
      // The arguments run first, as in JavaScript, before anything is cloned. Snapshot the
      // receiver and any earlier argument when a later argument may mutate them.
      let baseAt = at;
      if (e.args.some((a) => this.host.writes(a))) {
        const loaded = this.host.temp();
        this.host.emit(`${loaded} = load ${ARRAY}, ptr ${at}`);
        const copy = this.host.copied(loaded, array);
        const snap = this.host.alloca(ARRAY);
        this.host.emit(`store ${ARRAY} ${copy}, ptr ${snap}`);
        this.host.pending.push({ v: copy, type: array });
        baseAt = snap;
      }
      const sources = e.args.map((a, i) => {
        const from = this.host.value(a, false);
        let laterWrites = false;
        for (let j: usize = (i + 1) as usize; j < e.args.length; j++)
          if (this.host.writes(e.args[j]!)) laterWrites = true;
        if (!laterWrites) return from;
        const loaded = this.host.temp();
        this.host.emit(`${loaded} = load ${ARRAY}, ptr ${from}`);
        const copy = this.host.copied(loaded, array);
        const snap = this.host.alloca(ARRAY);
        this.host.emit(`store ${ARRAY} ${copy}, ptr ${snap}`);
        this.host.pending.push({ v: copy, type: array });
        return snap;
      });
      const part3 = this.host.tables.typing.rec(array).element;
      if (this.isHalf(array)) {
        const copyHalf = (fromAt: string) => {
          const [lenAt, dAt, len, d] = [
            this.host.temp(),
            this.host.temp(),
            this.host.temp(),
            this.host.temp(),
          ];
          this.host.emit(
            `${lenAt} = getelementptr ${ARRAY}, ptr ${fromAt}, i32 0, i32 1`,
          );
          this.host.emit(
            `${dAt} = getelementptr ${ARRAY}, ptr ${fromAt}, i32 0, i32 0`,
          );
          this.host.emit(`${len} = load i64, ptr ${lenAt}`);
          this.host.emit(`${d} = load ptr, ptr ${dAt}`);
          this.elements(
            part3,
            d,
            len,
            (cg, slot, _i) => {
              const v = new Arrays(cg).loadHalf(slot);
              new Arrays(cg).appended(out, part3, v, true);
            },
            true,
          );
        };
        copyHalf(baseAt);
        for (const from of sources) copyHalf(from);
      } else {
        this.host.cloneAll(out, baseAt, part3, []);
        for (const from of sources) {
          const part4 = this.host.tables.typing.rec(array).element;
          this.host.cloneAll(out, from, part4, []);
        }
      }
    }
    const v = this.host.temp();
    this.host.emit(`${v} = load ${ARRAY}, ptr ${out}`);
    if (!this.host.typed(e)) this.host.pending.push({ v, type: result });
    return this.transfers().chained(e, v, result)!;
  }

  // A position as JavaScript reads one against a length: a negative one counts from the end,
  // and either is kept between 0 and the length.
  position(this: Mut<this>, v: string, length: string): string {
    const [negative, fromEnd, low, high, past, kept, result] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${negative} = icmp slt i64 ${v}, 0`);
    this.host.emit(`${fromEnd} = add i64 ${length}, ${v}`);
    this.host.emit(`${low} = icmp slt i64 ${fromEnd}, 0`);
    this.host.emit(`${high} = select i1 ${low}, i64 0, i64 ${fromEnd}`);
    this.host.emit(`${past} = icmp sgt i64 ${v}, ${length}`);
    this.host.emit(`${kept} = select i1 ${past}, i64 ${length}, i64 ${v}`);
    this.host.emit(
      `${result} = select i1 ${negative}, i64 ${high}, i64 ${kept}`,
    );
    return result;
  }

  // `includes`, `indexOf`, `join` and `slice`: one loop over the elements from a start
  // position, reading each where it lives.
  readingLoop(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    method: string,
    array: ArrayType,
    at: string,
  ): string | undefined {
    const element = this.host.tables.typing.rec(array).element;
    const half = this.isHalf(array);
    const t = this.storageType(array);
    const searching =
      method === "includes" || method === "indexOf" || method === "lastIndexOf";
    const args = e.args.map((a, i) => {
      if (i === 0 && searching) {
        const inner = unwrappedConsume(a);
        if (
          this.host.tree().consumes(inner.id) &&
          this.host.lendable(inner, false)
        ) {
          const atype = this.host.valueType(a);
          const innerType = this.host.typeAt(inner)!;
          const keeps = this.transfers().keepsAlong(a, inner);
          if (this.handedOn(a).id === inner.id && keeps) {
            const v = this.transfers().owned(a);
            if (this.host.needsDrop(atype))
              this.host.pending.push({ v, type: atype });
            return v;
          }
          if (!this.transfers().allocatesAlong(a, inner)) {
            // `value(a)` borrows from `inner` without allocating any Dyn or recursive box.
            // Move `inner`'s whole place into `pending` after `value(a)` succeeds so discarded
            // fields and disposers still drop once and any panic in `as`/`!` leaves `inner` intact.
            const v = this.host.value(a, false);
            const addr = this.host.address(inner, true);
            const place = this.transfers().placeType(inner);
            const llPlace = this.host.llvm(place);
            const held = this.host.temp();
            this.host.emit(`${held} = load ${llPlace}, ptr ${addr}`);
            this.host.emit(`store ${llPlace} zeroinitializer, ptr ${addr}`);
            if (this.host.needsDrop(place))
              this.host.pending.push({ v: held, type: place });
            return v;
          }
          if (keeps) {
            const v = this.host.value(a, false);
            if (
              this.transfers().placeType(inner) === innerType &&
              this.transfers().unboxes(innerType, atype)
            ) {
              const addr = this.host.address(inner, true);
              const llInner = this.host.llvm(innerType);
              const held = this.host.temp();
              this.host.emit(`${held} = load ${llInner}, ptr ${addr}`);
              this.transfers().freeBlocks(held, innerType, atype);
            }
            this.transfers().take(inner);
            if (this.host.needsDrop(atype))
              this.host.pending.push({ v, type: atype });
            return v;
          }
          // When a wrapper projects away owned fields before boxing into Dyn, `owned(a)` copies
          // the kept projection into the Dyn box and leaves `inner` intact to drop its own fields.
          const handed = this.handedOn(a);
          const topDyn =
            this.host.tree().boxedMemberOf(handed.id) !== undefined ||
            isDyn(this.host.tables.typing, atype);
          if (topDyn && handed.id !== inner.id) {
            const v = this.transfers().owned(a);
            if (this.host.needsDrop(atype))
              this.host.pending.push({ v, type: atype });
            return v;
          }
          return this.transfers().readOperand(a, true);
        }
      }
      return this.transfers().operand(a, e.args, (i + 1) as usize);
    });
    const [lengthAt, dataAt, length, data] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(
      `${lengthAt} = getelementptr ${ARRAY}, ptr ${at}, i32 0, i32 1`,
    );
    this.host.emit(
      `${dataAt} = getelementptr ${ARRAY}, ptr ${at}, i32 0, i32 0`,
    );
    this.host.emit(`${length} = load i64, ptr ${lengthAt}`);
    this.host.emit(`${data} = load ptr, ptr ${dataAt}`);
    const from =
      method === "slice"
        ? args.length > 0
          ? args[0]!
          : undefined
        : args.length > 1
          ? args[1]!
          : undefined;
    const start =
      method !== "join" &&
      method !== "lastIndexOf" &&
      from !== undefined &&
      from !== ""
        ? this.position(from, length)
        : "0";
    // `lastIndexOf` looks at every element up to where it starts searching back from, and keeps
    // the last it finds.
    const end =
      method === "slice" && args.length > 1
        ? this.position(args[1]!, length)
        : method === "lastIndexOf" && from !== undefined && from !== ""
          ? this.lastFrom(from, length)
          : length;
    const result: Type = searching
      ? method === "includes"
        ? "boolean"
        : "i64"
      : method === "join"
        ? "string"
        : array;
    const out = this.host.alloca(this.host.llvm(result));
    if (searching)
      this.host.emit(
        `store ${this.host.llvm(result)} ${method === "includes" ? "false" : "-1"}, ptr ${out}`,
      );
    else if (method === "join") {
      const joining = this.host.temp();
      this.host.emit(`${joining} = call ptr @fsh_rt_join_start()`);
      this.host.emit(`store ptr ${joining}, ptr ${out}`);
    } else this.host.emit(`store ${ARRAY} zeroinitializer, ptr ${out}`);
    const index = this.host.alloca("i64");
    this.host.emit(`store i64 ${start}, ptr ${index}`);
    const [head, body, next, done] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br label %${head}`);
    this.host.startBlock(head);
    const [i, more] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${i} = load i64, ptr ${index}`);
    this.host.emit(`${more} = icmp slt i64 ${i}, ${end}`);
    this.host.emit(`br i1 ${more}, label %${body}, label %${done}`);
    this.host.startBlock(body);
    const slot = this.host.temp();
    this.host.emit(`${slot} = getelementptr ${t}, ptr ${data}, i64 ${i}`);
    const v = this.loadSlot(array, slot);
    if (searching) {
      const hit = this.host.label();
      // `includes` finds NaN, as JavaScript's SameValueZero does; `indexOf` never does.
      const same = new Conversions(this.host).equalsAs(
        method === "includes" ? "zero" : "eq",
        v,
        element,
        args[0]!,
        this.host.valueType(e.args[0]!),
      );
      this.host.emit(`br i1 ${same}, label %${hit}, label %${next}`);
      this.host.startBlock(hit);
      this.host.emit(
        `store ${this.host.llvm(result)} ${method === "includes" ? "true" : i}, ptr ${out}`,
      );
      this.host.emit(`br label %${method === "lastIndexOf" ? next : done}`);
    } else if (method === "join") {
      // The pieces are gathered and joined once at the end, so the join is linear in its length.
      const joining = this.host.temp();
      this.host.emit(`${joining} = load ptr, ptr ${out}`);
      const [first, separated, joined] = [
        this.host.temp(),
        this.host.label(),
        this.host.label(),
      ];
      this.host.emit(`${first} = icmp eq i64 ${i}, 0`);
      this.host.emit(`br i1 ${first}, label %${joined}, label %${separated}`);
      this.host.startBlock(separated);
      const part =
        (args.length > 0 ? args[0]! : undefined) ?? this.host.text(",");
      this.host.emit(
        `call void @fsh_rt_join_push(ptr ${joining}, ptr ${part})`,
      );
      this.host.emit(`br label %${joined}`);
      this.host.startBlock(joined);
      const mark = this.host.pending.length;
      const piece = this.joinPiece(v, element);
      const made = this.host.pending.splice(mark as i64);
      this.host.emit(
        `call void @fsh_rt_join_push(ptr ${joining}, ptr ${piece})`,
      );
      for (const p of made) {
        const v = this.transfers().released(p);
        this.host.dispose(v, p.type);
      }
      this.host.emit(`br label %${next}`);
    } else {
      const copied2 = this.host.copied(v, element);
      this.appended(out, element, copied2, half);
      this.host.emit(`br label %${next}`);
    }
    this.host.startBlock(next);
    const after = this.host.temp();
    this.host.emit(`${after} = add i64 ${i}, 1`);
    this.host.emit(`store i64 ${after}, ptr ${index}`);
    this.host.emit(`br label %${head}`);
    this.host.startBlock(done);
    const r = this.host.temp();
    this.host.emit(`${r} = load ${this.host.llvm(result)}, ptr ${out}`);
    if (method === "join") {
      const joined = this.host.temp();
      this.host.emit(`${joined} = call ptr @fsh_rt_join_end(ptr ${r})`);
      if (!this.host.typed(e) && this.host.needsDrop(result))
        this.host.pending.push({ v: joined, type: result });
      return this.transfers().chained(e, joined, result);
    }
    if (!this.host.typed(e) && this.host.needsDrop(result))
      this.host.pending.push({ v: r, type: result });
    return this.transfers().chained(e, r, result);
  }

  // The text `join` writes for one element, as `String(x)` gives it: a number's, a boolean's, a
  // string's or a literal's, or for a union whichever of those it holds. A union's text is its own,
  // pending like a written number's.
  joinPiece(this: Mut<this>, v: string, type: Type): string {
    const r = this.host.recOf(type);
    if (r?.kind !== "union") {
      const base = this.host.tables.typing.lower(type);
      if (isInteger(base) || isFloat(base) || base === "boolean")
        return this.host.written(v, base);
      const convert2 = this.host.convert(v, type, "string");
      return this.host.written(convert2, "string");
    }
    const union = type as UnionType;
    const members = r.members.slice();
    const slot = this.host.alloca("ptr");
    const done = this.host.label();
    for (let i: usize = 0; i < members.length; i++) {
      const m = members[i]!;
      const [yes, no] = [this.host.label(), this.host.label()];
      const last = i === members.length - 1;
      if (!last) {
        const held = new Conversions(this.host).holds(v, union, [m]);
        this.host.emit(`br i1 ${held}, label %${yes}, label %${no}`);
      } else this.host.emit(`br label %${yes}`);
      this.host.startBlock(yes);
      const mark = this.host.pending.length;
      const member = this.host.convert(v, union, m);
      const inner = this.joinPiece(member, m);
      const made = this.host.pending.splice(mark as i64);
      // Each side's text is owned, so the one the union held is released once after the join.
      const owned = made.some((p) => p.v === inner)
        ? inner
        : this.host.copied(inner, "string");
      for (const p of made) {
        if (p.v === inner) continue;
        const left = this.transfers().released(p);
        this.host.dispose(left, p.type);
      }
      this.host.emit(`store ptr ${owned}, ptr ${slot}`);
      this.host.emit(`br label %${done}`);
      this.host.startBlock(no);
      if (last) this.host.emit("unreachable");
    }
    this.host.startBlock(done);
    const result = this.host.temp();
    this.host.emit(`${result} = load ptr, ptr ${slot}`);
    this.host.pending.push({ v: result, type: "string" });
    return result;
  }

  // The size in bytes of `count` elements, as LLVM lays them out.
  bytes(this: Mut<this>, element: Type, count: string): string {
    const [end, size] = [this.host.temp(), this.host.temp()];
    this.host.emit(
      `${end} = getelementptr ${this.host.llvm(element)}, ptr null, i64 ${count}`,
    );
    this.host.emit(`${size} = ptrtoint ptr ${end} to i64`);
    return size;
  }

  // An array value from its buffer, length and capacity.
  built(
    this: Mut<this>,
    data: string,
    length: string,
    capacity: string,
  ): string {
    const [a, b, c] = [this.host.temp(), this.host.temp(), this.host.temp()];
    this.host.emit(`${a} = insertvalue ${ARRAY} undef, ptr ${data}, 0`);
    this.host.emit(`${b} = insertvalue ${ARRAY} ${a}, i64 ${length}, 1`);
    this.host.emit(`${c} = insertvalue ${ARRAY} ${b}, i64 ${capacity}, 2`);
    return c;
  }

  // Runs `each` with a pointer to each of the first `length` elements of a buffer, and its index.
  elements(
    this: Mut<this>,
    element: Type,
    data: string,
    length: string,
    each: (cg: Mut<H>, at: string, i: string) => void,
    half = false,
  ) {
    const counter = this.host.alloca("i64");
    this.host.emit(`store i64 0, ptr ${counter}`);
    const [test, loop, end] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br label %${test}`);
    this.host.startBlock(test);
    const [i, more] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${i} = load i64, ptr ${counter}`);
    this.host.emit(`${more} = icmp ult i64 ${i}, ${length}`);
    this.host.emit(`br i1 ${more}, label %${loop}, label %${end}`);
    this.host.startBlock(loop);
    const at = this.host.temp();
    this.host.emit(
      `${at} = getelementptr ${half ? "half" : this.host.llvm(element)}, ptr ${data}, i64 ${i}`,
    );
    each(this.host, at, i);
    const next = this.host.temp();
    this.host.emit(`${next} = add i64 ${i}, 1`);
    this.host.emit(`store i64 ${next}, ptr ${counter}`);
    this.host.emit(`br label %${test}`);
    this.host.startBlock(end);
  }

  // `push` and `unshift` given spreads: the elements of the array they were gathered into move
  // in bitwise, at the end or the front, and its buffer is freed.
  private spreadIn(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    front: boolean,
    element: Type,
    at: string,
    half = false,
  ): undefined {
    const gathered = this.transfers().owned(e.args[0]!);
    const [data, length] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${data} = extractvalue ${ARRAY} ${gathered}, 0`);
    this.host.emit(`${length} = extractvalue ${ARRAY} ${gathered}, 1`);
    let from = "0";
    if (!front) {
      const lengthAt = this.host.temp();
      from = this.host.temp();
      this.host.emit(
        `${lengthAt} = getelementptr ${ARRAY}, ptr ${at}, i32 0, i32 1`,
      );
      this.host.emit(`${from} = load i64, ptr ${lengthAt}`);
    }
    const t = half ? "half" : this.host.llvm(element);
    const size = half ? "2" : this.bytes(element, "1");
    this.host.emit(
      `call void @fsh_rt_array_open(ptr ${at}, i64 ${from}, i64 ${length}, i64 ${size})`,
    );
    const [dataAt, buffer, to] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(
      `${dataAt} = getelementptr ${ARRAY}, ptr ${at}, i32 0, i32 0`,
    );
    this.host.emit(`${buffer} = load ptr, ptr ${dataAt}`);
    this.host.emit(`${to} = getelementptr ${t}, ptr ${buffer}, i64 ${from}`);
    const srcHalf = this.isHalf(this.host.valueType(e.args[0]!));
    if (half !== srcHalf) {
      this.elements(
        element,
        data,
        length,
        (cg, srcAt, i) => {
          const dstAt = cg.temp();
          cg.emit(`${dstAt} = getelementptr ${t}, ptr ${to}, i64 ${i}`);
          if (half) {
            const v = cg.temp();
            cg.emit(`${v} = load double, ptr ${srcAt}`);
            new Arrays(cg).storeHalf(v, dstAt);
          } else {
            const v = new Arrays(cg).loadHalf(srcAt);
            cg.emit(`store double ${v}, ptr ${dstAt}`);
          }
        },
        srcHalf,
      );
    } else {
      this.host.intrinsics.add(
        "declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)",
      );
      let moved: string;
      if (half) {
        moved = this.host.temp();
        this.host.emit(`${moved} = mul i64 ${length}, 2`);
      } else moved = this.bytes(element, length);
      this.host.emit(
        `call void @llvm.memcpy.p0.p0.i64(ptr ${to}, ptr ${data}, i64 ${moved}, i1 false)`,
      );
    }
    const cap = this.host.temp();
    this.host.emit(`${cap} = extractvalue ${ARRAY} ${gathered}, 2`);
    this.freeIfOwned(data, cap);
    return undefined;
  }

  // `push` moves its argument in at the end, growing the buffer when full; `pop` takes the last
  // element out as an Option, empty when there is none. Both work on the array where it lives.
  // Evaluates a `@soa` array expression and its index, bounds-checking against column 0's length.
  private soaEvaluatedIndex(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "index" }>>,
    type: ArrayType,
  ): { arr: string; index: string; soaTy: string } {
    const soaTy = this.host.llvm(type);
    let index = this.host.fixed.get(e.index);
    let arr: string;
    if (index === undefined && !this.host.lendable(e.object, false)) {
      arr = this.host.value(e.object, false);
      index = this.host.value(e.index, false);
    } else {
      if (index === undefined) index = this.host.value(e.index, false);
      arr = this.host.value(e.object, false);
    }
    const length = this.host.temp();
    this.host.emit(`${length} = extractvalue ${soaTy} ${arr}, 0, 1`);
    if (!this.host.proven.has(e.id))
      this.host.bounds(
        length,
        index,
        { start: e.start, end: e.end },
        (this.host.tables.restStarts.get(e.object) ?? 0) as i64,
      );
    return { arr, index, soaTy };
  }

  // Assembles a `@soa` class instance value by gathering field `k` from column `k` at `index`.
  soaLoadElement(
    this: Mut<this>,
    soaTy: string,
    cls: ClassType,
    arrVal: string,
    indexVal: string,
  ): string {
    const clsLlvm = this.host.llvm(cls);
    const fields = soaFields(this.host.tables.typing, cls);
    let whole = "undef";
    for (let k: usize = 0; k < fields.length; k++) {
      const f: Ref<Field> = fields[k]!;
      const fLlvm = this.host.llvm(f.type);
      const [data, slot, val, next] = [
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      this.host.emit(`${data} = extractvalue ${soaTy} ${arrVal}, ${k}, 0`);
      this.host.emit(
        `${slot} = getelementptr ${fLlvm}, ptr ${data}, i64 ${indexVal}`,
      );
      this.host.emit(`${val} = load ${fLlvm}, ptr ${slot}`);
      const path = this.host.tables.typing.fieldPath(cls, f.name).join(", ");
      this.host.emit(
        `${next} = insertvalue ${clsLlvm} ${whole}, ${fLlvm} ${val}, ${path}`,
      );
      whole = next;
    }
    return whole;
  }

  // Evaluates `arr[i]` on a `@soa` array, bounds-checking `i` and assembling the element value.
  soaIndexLoad(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "index" }>>,
    type: ArrayType,
    cls: ClassType,
  ): string {
    const { arr, index, soaTy } = this.soaEvaluatedIndex(e, type);
    return this.soaLoadElement(soaTy, cls, arr, index);
  }

  // Address of `arr[i].fieldName` inside column `k` of a `@soa` array, after bounds-checking `i`.
  soaFieldPtr(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "index" }>>,
    fieldName: string,
    _write: boolean,
  ): string {
    const type = this.host.valueType(e.object) as ArrayType;
    const cls = soaElementClass(this.host.tables.typing, type)!;
    const colIdx = soaFieldIndex(this.host.tables.typing, cls, fieldName)!;
    const fields = soaFields(this.host.tables.typing, cls);
    const fLlvm = this.host.llvm(fields[colIdx]!.type);
    const { arr, index, soaTy } = this.soaEvaluatedIndex(e, type);
    const [data, slot] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${data} = extractvalue ${soaTy} ${arr}, ${colIdx}, 0`);
    this.host.emit(
      `${slot} = getelementptr ${fLlvm}, ptr ${data}, i64 ${index}`,
    );
    return slot;
  }

  // Builds a `@soa` array literal by scattering each element's fields into its column arrays.
  soaArrayLiteral(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "array" }>>,
    type: ArrayType,
    cls: ClassType,
  ): string {
    if (e.elements.length === 0) return "zeroinitializer";
    const soaTy = this.host.llvm(type);
    const clsLlvm = this.host.llvm(cls);
    const fields = soaFields(this.host.tables.typing, cls);
    const values = this.transfers().delivered((cg) =>
      e.elements.map((x) => {
        const owned = new Transfers(cg).owned(x!);
        return new Transfers(cg).hand(owned, cls);
      }),
    );
    const out = this.host.alloca(soaTy);
    this.host.emit(`store ${soaTy} zeroinitializer, ptr ${out}`);
    for (const v of values) {
      for (let k: usize = 0; k < fields.length; k++) {
        const f: Ref<Field> = fields[k]!;
        const path = this.host.tables.typing.fieldPath(cls, f.name).join(", ");
        const [fv, colAt] = [this.host.temp(), this.host.temp()];
        this.host.emit(`${fv} = extractvalue ${clsLlvm} ${v}, ${path}`);
        this.host.emit(
          `${colAt} = getelementptr ${soaTy}, ptr ${out}, i32 0, i32 ${k}`,
        );
        this.appended(colAt, f.type, fv, false);
      }
    }
    const res = this.host.temp();
    this.host.emit(`${res} = load ${soaTy}, ptr ${out}`);
    return res;
  }

  // Method calls on a `@soa` array: `col`, `push`, `pop`, `reserve`, `shrinkToFit`, `reverse`, `at`.
  private soaArrayCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    type: ArrayType,
    cls: ClassType,
    at: string,
  ): string | undefined {
    const soaTy = this.host.llvm(type);
    const clsLlvm = this.host.llvm(cls);
    const fields = soaFields(this.host.tables.typing, cls);
    if (callee.name === "col") {
      const arg: Ref<Expr> = e.args[0]!;
      const fieldName = arg.kind === "string" ? arg.value : "";
      const colIdx = soaFieldIndex(this.host.tables.typing, cls, fieldName)!;
      const colPtr = this.host.temp();
      this.host.emit(
        `${colPtr} = getelementptr ${soaTy}, ptr ${at}, i32 0, i32 ${colIdx}`,
      );
      return colPtr;
    }
    if (callee.name === "push") {
      const owned = this.transfers().owned(e.args[0]!);
      for (let k: usize = 0; k < fields.length; k++) {
        const f: Ref<Field> = fields[k]!;
        const path = this.host.tables.typing.fieldPath(cls, f.name).join(", ");
        const [fv, colAt] = [this.host.temp(), this.host.temp()];
        this.host.emit(`${fv} = extractvalue ${clsLlvm} ${owned}, ${path}`);
        this.host.emit(
          `${colAt} = getelementptr ${soaTy}, ptr ${at}, i32 0, i32 ${k}`,
        );
        this.appended(colAt, f.type, fv, false);
      }
      return undefined;
    }
    if (callee.name === "reserve") {
      const count = this.host.value(e.args[0]!, false);
      const panicLoc = this.host.panicAt({ start: e.start, end: e.end });
      for (let k: usize = 0; k < fields.length; k++) {
        const f: Ref<Field> = fields[k]!;
        const colAt = this.host.temp();
        this.host.emit(
          `${colAt} = getelementptr ${soaTy}, ptr ${at}, i32 0, i32 ${k}`,
        );
        const line = `call void @fsh_rt_array_grow(ptr ${colAt}, i64 ${count}, i64 ${this.bytes(f.type, "1")}, ptr ${panicLoc})`;
        this.transfers().unwinding(line);
      }
      return undefined;
    }
    if (callee.name === "shrinkToFit") {
      for (let k: usize = 0; k < fields.length; k++) {
        const f: Ref<Field> = fields[k]!;
        const colAt = this.host.temp();
        this.host.emit(
          `${colAt} = getelementptr ${soaTy}, ptr ${at}, i32 0, i32 ${k}`,
        );
        const sz = this.bytes(f.type, "1");
        this.host.emit(
          `call void @fsh_rt_array_shrink(ptr ${colAt}, i64 ${sz})`,
        );
      }
      return undefined;
    }
    if (callee.name === "reverse") {
      for (let k: usize = 0; k < fields.length; k++) {
        const f: Ref<Field> = fields[k]!;
        const colAt = this.host.temp();
        this.host.emit(
          `${colAt} = getelementptr ${soaTy}, ptr ${at}, i32 0, i32 ${k}`,
        );
        const sz = this.bytes(f.type, "1");
        this.host.emit(
          `call void @fsh_rt_array_reverse(ptr ${colAt}, i64 ${sz})`,
        );
      }
      return undefined;
    }
    if (callee.name === "at") {
      const option = this.host.tables.typing.unionType([cls, "null"]);
      const i = this.host.value(e.args[0]!, false);
      const [lenAt, length, negative, fromEnd, kIdx, low, high, outside] = [
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      this.host.emit(
        `${lenAt} = getelementptr ${soaTy}, ptr ${at}, i32 0, i32 0, i32 1`,
      );
      this.host.emit(`${length} = load i64, ptr ${lenAt}`);
      this.host.emit(`${negative} = icmp slt i64 ${i}, 0`);
      this.host.emit(`${fromEnd} = add i64 ${length}, ${i}`);
      this.host.emit(
        `${kIdx} = select i1 ${negative}, i64 ${fromEnd}, i64 ${i}`,
      );
      this.host.emit(`${low} = icmp slt i64 ${kIdx}, 0`);
      this.host.emit(`${high} = icmp sge i64 ${kIdx}, ${length}`);
      this.host.emit(`${outside} = or i1 ${low}, ${high}`);
      const [some, none, end] = [
        this.host.label(),
        this.host.label(),
        this.host.label(),
      ];
      this.host.emit(`br i1 ${outside}, label %${none}, label %${some}`);
      this.host.startBlock(some);
      const arrVal = this.host.temp();
      this.host.emit(`${arrVal} = load ${soaTy}, ptr ${at}`);
      const v = this.soaLoadElement(soaTy, cls, arrVal, kIdx);
      const copied = this.host.copied(v, cls);
      const held = this.host.convert(copied, cls, option);
      const someEnd = this.host.block;
      this.host.emit(`br label %${end}`);
      this.host.startBlock(none);
      const nothing = this.host.convert("zeroinitializer", "null", option);
      const noneEnd = this.host.block;
      this.host.emit(`br label %${end}`);
      this.host.startBlock(end);
      const result = this.host.temp();
      this.host.emit(
        `${result} = phi ${this.host.llvm(option)} [ ${held}, %${someEnd} ], [ ${nothing}, %${noneEnd} ]`,
      );
      if (this.host.typed(e)) {
        const get2 = this.host.typeAt(e)!;
        return this.host.convert(result, option, get2);
      }
      this.host.pending.push({ v: result, type: option });
      return result;
    }
    // `pop`: decrement every column's length and assemble the popped element.
    if (callee.name !== "pop") {
      assert(
        false,
        `internal error: unsupported @soa array method '${callee.name}'`,
      );
      return undefined;
    }
    const option = this.host.tables.typing.unionType([cls, "null"]);
    const lenAt0 = this.host.temp();
    this.host.emit(
      `${lenAt0} = getelementptr ${soaTy}, ptr ${at}, i32 0, i32 0, i32 1`,
    );
    const [length, empty, some, none, end] = [
      this.host.temp(),
      this.host.temp(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`${length} = load i64, ptr ${lenAt0}`);
    this.host.emit(`${empty} = icmp eq i64 ${length}, 0`);
    this.host.emit(`br i1 ${empty}, label %${none}, label %${some}`);
    this.host.startBlock(some);
    const last = this.host.temp();
    this.host.emit(`${last} = sub i64 ${length}, 1`);
    let whole = "undef";
    for (let k: usize = 0; k < fields.length; k++) {
      const f: Ref<Field> = fields[k]!;
      const fLlvm = this.host.llvm(f.type);
      const [colLenAt, colDataAt, data, slot, val, next] = [
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      this.host.emit(
        `${colLenAt} = getelementptr ${soaTy}, ptr ${at}, i32 0, i32 ${k}, i32 1`,
      );
      this.host.emit(`store i64 ${last}, ptr ${colLenAt}`);
      this.host.emit(
        `${colDataAt} = getelementptr ${soaTy}, ptr ${at}, i32 0, i32 ${k}, i32 0`,
      );
      this.host.emit(`${data} = load ptr, ptr ${colDataAt}`);
      this.host.emit(
        `${slot} = getelementptr ${fLlvm}, ptr ${data}, i64 ${last}`,
      );
      this.host.emit(`${val} = load ${fLlvm}, ptr ${slot}`);
      const path = this.host.tables.typing.fieldPath(cls, f.name).join(", ");
      this.host.emit(
        `${next} = insertvalue ${clsLlvm} ${whole}, ${fLlvm} ${val}, ${path}`,
      );
      whole = next;
    }
    const held = this.host.convert(whole, cls, option);
    const someEnd = this.host.block;
    this.host.emit(`br label %${end}`);
    this.host.startBlock(none);
    const nothing = this.host.convert("zeroinitializer", "null", option);
    const noneEnd = this.host.block;
    this.host.emit(`br label %${end}`);
    this.host.startBlock(end);
    const result = this.host.temp();
    this.host.emit(
      `${result} = phi ${this.host.llvm(option)} [ ${held}, %${someEnd} ], [ ${nothing}, %${noneEnd} ]`,
    );
    if (this.host.typed(e)) {
      const get2 = this.host.typeAt(e)!;
      return this.host.convert(result, option, get2);
    }
    this.host.pending.push({ v: result, type: option });
    return result;
  }

  arrayCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): string | undefined {
    const type = this.host.valueType(callee.object) as ArrayType;
    const soa = soaElementClass(this.host.tables.typing, type);
    if (soa !== undefined) {
      const at = this.host.receiver(callee.object, false);
      return this.soaArrayCall(e, callee, type, soa, at);
    }
    const half = this.isHalf(type);
    const t = this.storageType(type);
    const at = this.host.receiver(callee.object, false);
    const [lengthAt, dataAt] = [this.host.temp(), this.host.temp()];
    const field = (cg: Mut<H>, to: string, i: usize) =>
      cg.emit(`${to} = getelementptr ${ARRAY}, ptr ${at}, i32 0, i32 ${i}`);
    if (
      (callee.name === "push" || callee.name === "unshift") &&
      this.host.tables.spreadArgs.has(e.args[0]!)
    )
      return this.spreadIn(
        e,
        callee.name === "unshift",
        this.host.tables.typing.rec(type).element,
        at,
        half,
      );
    if (callee.name === "push") {
      const owned2 = this.transfers().owned(e.args[0]!);
      this.appended(
        at,
        this.host.tables.typing.rec(type).element,
        owned2,
        half,
      );
      return undefined;
    }
    if (callee.name === "sort") return this.sorted(e, type, at);
    if (["toReversed", "toSorted", "toSpliced", "with"].includes(callee.name)) {
      const copy = this.copying(e, callee.name, type, at);
      return this.transfers().chained(e, copy, type);
    }
    if (callee.name === "at") return this.elementAt(e, type, at);
    if (callee.name === "reserve") {
      // A count below zero panics, which drops what is live here.
      const line = `call void @fsh_rt_array_grow(ptr ${at}, i64 ${this.host.value(e.args[0]!, false)}, i64 ${this.storageBytes(type, "1")}, ptr ${this.host.panicAt({ start: e.start, end: e.end })})`;
      this.transfers().unwinding(line);
      return undefined;
    }
    if (callee.name === "shrinkToFit") {
      const line2 = `call void @fsh_rt_array_shrink(ptr ${at}, i64 ${this.storageBytes(type, "1")})`;
      this.host.emit(line2);
      return undefined;
    }
    if (callee.name === "concat" || callee.name === "flat")
      return this.gathered(e, callee.name, type, at);
    // `splice` gives what it took out; `shift` already gives the call's Option.
    if (callee.name === "splice") {
      const removed = this.changed(e, callee.name, type, at);
      return this.transfers().chained(e, removed, type);
    }
    if (
      ["shift", "unshift", "reverse", "fill", "copyWithin"].includes(
        callee.name,
      )
    )
      return this.changed(e, callee.name, type, at);
    if (
      ["includes", "indexOf", "lastIndexOf", "join", "slice"].includes(
        callee.name,
      )
    )
      return this.readingLoop(e, callee.name, type, at);
    if (callee.name !== "pop")
      return this.callbackLoop(e, callee.name, type, at);
    const option = this.host.tables.typing.unionType([
      this.host.tables.typing.rec(type).element,
      "null",
    ]);
    field(this.host, lengthAt, 1);
    const [length, empty, some, none, end] = [
      this.host.temp(),
      this.host.temp(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`${length} = load i64, ptr ${lengthAt}`);
    this.host.emit(`${empty} = icmp eq i64 ${length}, 0`);
    this.host.emit(`br i1 ${empty}, label %${none}, label %${some}`);
    this.host.startBlock(some);
    const [last, data, slot] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${last} = sub i64 ${length}, 1`);
    this.host.emit(`store i64 ${last}, ptr ${lengthAt}`);
    field(this.host, dataAt, 0);
    this.host.emit(`${data} = load ptr, ptr ${dataAt}`);
    this.host.emit(`${slot} = getelementptr ${t}, ptr ${data}, i64 ${last}`);
    const v = this.loadSlot(type, slot);
    const held = this.host.convert(
      v,
      this.host.tables.typing.rec(type).element,
      option,
    );
    const someEnd = this.host.block;
    this.host.emit(`br label %${end}`);
    this.host.startBlock(none);
    const nothing = this.host.convert("zeroinitializer", "null", option);
    const noneEnd = this.host.block;
    this.host.emit(`br label %${end}`);
    this.host.startBlock(end);
    const result = this.host.temp();
    this.host.emit(
      `${result} = phi ${this.host.llvm(option)} [ ${held}, %${someEnd} ], [ ${nothing}, %${noneEnd} ]`,
    );
    // Used as a statement, the call has no type of its own; what it took out drops after it.
    if (this.host.typed(e)) {
      const get2 = this.host.typeAt(e)!;
      return this.host.convert(result, option, get2);
    }
    this.host.pending.push({ v: result, type: option });
    return result;
  }

  // Runs an assignment to a target, having first run the indexes into arrays along its path,
  // outermost first, so each runs once and before the value, as in JavaScript. One that `reads`
  // its target first runs the call its path starts at too, before the indexes.
  fixing(
    this: Mut<this>,
    target: Ref<Expr>,
    reads: boolean,
    run: (cg: Mut<H>) => string,
  ): string {
    const [nodes, called] = this.indexesOf(target, reads);
    for (let i: usize = 0; i < nodes.length; i++) {
      const node: Ref<Expr> = nodes[i]!;
      // The call's reference is kept as it is, for each read and write to go through.
      const operand =
        called && i === 0
          ? this.host.evaluate(node)
          : this.host.value(node, false);
      this.host.fixed.set(exprKey(node), operand);
    }
    const result = run(this.host);
    for (const node of nodes) this.host.fixed.delete(node);
    return result;
  }

  // The indexes into arrays along a path, outermost first, up to what an optional chain or a check
  // has read already. With `calls`, the call giving a reference the path goes through ends it and
  // comes first, and the boolean says there is one.
  private indexesOf<A extends Lifetime>(
    this: Mut<this>,
    target: Ref<Expr, A>,
    calls: boolean,
  ): [Ref<Expr, A>[], boolean] {
    let nodes: Ref<Expr, A>[] = [];
    let walk: Ref<Expr, A> = bare(target);
    while (!this.host.known.has(walk)) {
      const e = walk;
      if (e.kind === "index") {
        const held = this.host.valueType(e.object);
        const heldKind = this.host.kindOf(
          this.host.tables.typing.unfold(this.host.referent(held)),
        );
        if (
          this.host.indexes(held) ||
          heldKind === "object" ||
          heldKind === "class"
        )
          nodes.unshift(e.index);
      }
      if (e.kind === "member" || e.kind === "index") walk = bare(partOf(walk));
      else if (
        e.kind === "nonNull" ||
        e.kind === "as" ||
        e.kind === "satisfies" ||
        e.kind === "unsafe"
      )
        walk = bare(readsFrom(walk));
      else break;
      if (calls && this.pointed(walk)) {
        nodes.unshift(walk);
        return [nodes, true];
      }
    }
    return [nodes, false];
  }

  // Whether `e` is a call giving a reference. One through a Dyn or a closure has no instance, which
  // only a getter is known by.
  private pointed(this: Mut<this>, e: Ref<Expr>): boolean {
    const type = this.host.typeAt(e);
    return (
      (e.kind === "call" || this.host.called(e)) &&
      type !== undefined &&
      this.host.isRef(type)
    );
  }

  // Where an element lives. The indexes of a path from a variable run first, outermost first, as in
  // JavaScript. `elementPlace` runs what any other path starts at before its indexes; the move
  // check keeps that where it is until the last index has run.
  element(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "index" }>>,
    write = false,
  ): string {
    if (
      this.host.fixed.has(e.index) ||
      this.host.places().pathStart(e.object) !== undefined ||
      this.indexesOf(e.object, false)[0].length === 0
    )
      return this.elementPlace(e, write);
    return this.fixing(e, false, (cg) => new Arrays(cg).elementPlace(e, write));
  }

  // An element's address, after the bounds check. An index already run is reused, with the bounds
  // checked again. An array that is a place is read after the index, which may change it.
  private elementPlace(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "index" }>>,
    write = false,
  ): string {
    const held = this.host.typeAt(e.object)!;
    const inline = this.host.recOf(this.host.referent(held));
    if (inline?.kind === "fixed")
      return this.fixedElement(e, this.host.referent(held) as FixedType);
    const type = this.host.valueType(e.object) as ArrayType;
    let index = this.host.fixed.get(e.index);
    let array: string;
    // What a path not from a variable starts at runs before the index, which may still change the
    // array it finds, so that is read after.
    const first =
      index === undefined &&
      this.host.places().pathStart(e.object) !== undefined;
    let home: string | undefined = undefined;
    if (!this.host.lendable(e.object, false)) home = this.host.placed(e.object);
    else if (first && !this.host.known.has(e.object)) {
      const at = this.host.address(e.object, write);
      const stored = this.host.stored(e.object);
      home = new Conversions(this.host).lend(at, stored, type);
    }
    if (
      write &&
      this.host.tables.typing.rec(type).element === "u8" &&
      !this.isHalf(type)
    ) {
      if (index === undefined) index = this.host.value(e.index, false);
      if (home === undefined) home = this.host.receiver(e.object, false);
      this.detach(home, type);
      array = this.host.temp();
      this.host.emit(`${array} = load ${ARRAY}, ptr ${home}`);
    } else if (home !== undefined) {
      if (index === undefined) index = this.host.value(e.index, false);
      array = this.host.temp();
      this.host.emit(`${array} = load ${ARRAY}, ptr ${home}`);
    } else if (index === undefined && !this.host.lendable(e.object, false)) {
      array = this.host.value(e.object, false);
      index = this.host.value(e.index, false);
    } else {
      if (index === undefined) index = this.host.value(e.index, false);
      array = this.host.value(e.object, false);
    }
    const [data, length, at] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${length} = extractvalue ${ARRAY} ${array}, 1`);
    if (!this.host.proven.has(e.id))
      this.host.bounds(
        length,
        index,
        { start: e.start, end: e.end },
        (this.host.tables.restStarts.get(e.object) ?? 0) as i64,
      );
    this.host.emit(`${data} = extractvalue ${ARRAY} ${array}, 0`);
    const st = this.storageType(type);
    this.host.emit(`${at} = getelementptr ${st}, ptr ${data}, i64 ${index}`);
    return at;
  }

  // `FixedArray.filled<T, N>(v)`: a copy of `v` in each slot but the last, which takes `v`
  // itself, filled in a loop so a large one stays small.
  fixedFilled(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    type: FixedType,
  ): string {
    const element = this.host.tables.typing.rec(type).element;
    const v = this.transfers().owned(e.args[0]!);
    if (this.host.tables.typing.rec(type).size === 0) {
      this.host.dispose(v, element);
      return "undef";
    }
    const at = this.host.alloca(this.host.llvm(type));
    const index = this.host.alloca("i64");
    this.host.emit(`store i64 0, ptr ${index}`);
    const [head, body, done] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br label %${head}`);
    this.host.startBlock(head);
    const [i, more] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${i} = load i64, ptr ${index}`);
    this.host.emit(
      `${more} = icmp ult i64 ${i}, ${this.host.tables.typing.rec(type).size - 1}`,
    );
    this.host.emit(`br i1 ${more}, label %${body}, label %${done}`);
    this.host.startBlock(body);
    const [slot, after] = [this.host.temp(), this.host.temp()];
    this.host.emit(
      `${slot} = getelementptr ${this.host.llvm(type)}, ptr ${at}, i64 0, i64 ${i}`,
    );
    const line = `store ${this.host.llvm(element)} ${this.host.copied(v, element)}, ptr ${slot}`;
    this.host.emit(line);
    this.host.emit(`${after} = add i64 ${i}, 1`);
    this.host.emit(`store i64 ${after}, ptr ${index}`);
    this.host.emit(`br label %${head}`);
    this.host.startBlock(done);
    const last = this.host.temp();
    this.host.emit(
      `${last} = getelementptr ${this.host.llvm(type)}, ptr ${at}, i64 0, i64 ${this.host.tables.typing.rec(type).size - 1}`,
    );
    this.host.emit(`store ${this.host.llvm(element)} ${v}, ptr ${last}`);
    const result = this.host.temp();
    this.host.emit(`${result} = load ${this.host.llvm(type)}, ptr ${at}`);
    if (!this.host.typed(e) && this.host.needsDrop(type))
      this.host.pending.push({ v: result, type });
    return result;
  }

  // `Array.from(fixed)`: clones of a fixed array's elements, read where it is, onto a new array.
  fromFixed(this: Mut<this>, e: Ref<Extract<Expr, { kind: "call" }>>): string {
    const source: Ref<Expr> = e.args[0]!;
    const held = this.host.typeAt(source)!;
    const type = this.host.referent(held) as FixedType;
    let data: string;
    if (this.host.isRef(held)) data = this.host.evaluate(source);
    else if (this.host.lendable(source, false))
      data = this.host.address(source, true);
    else {
      const v = this.host.value(source, false);
      data = this.host.alloca(this.host.llvm(type));
      this.host.emit(`store ${this.host.llvm(type)} ${v}, ptr ${data}`);
    }
    // The fixed array seen as an array of its length, which owns nothing, to clone from.
    const [p, n, view] = [
      this.host.temp(),
      this.host.temp(),
      this.host.alloca(ARRAY),
    ];
    this.host.emit(`${p} = insertvalue ${ARRAY} undef, ptr ${data}, 0`);
    this.host.emit(
      `${n} = insertvalue ${ARRAY} ${p}, i64 ${this.host.tables.typing.rec(type).size}, 1`,
    );
    this.host.emit(`store ${ARRAY} ${n}, ptr ${view}`);
    const out = this.host.alloca(ARRAY);
    this.host.emit(`store ${ARRAY} zeroinitializer, ptr ${out}`);
    this.host.cloneAll(
      out,
      view,
      this.host.tables.typing.rec(type).element,
      [],
    );
    const result = this.host.temp();
    this.host.emit(`${result} = load ${ARRAY}, ptr ${out}`);
    if (!this.host.typed(e))
      this.host.pending.push({
        v: result,
        type: this.host.tables.typing.arrayType(
          this.host.tables.typing.rec(type).element,
        ),
      });
    return result;
  }

  // `FixedArray.from(xs)`: clones of an array's elements as a fixed array when it holds exactly
  // as many as the fixed array does, and empty when it doesn't.
  fixedFrom(this: Mut<this>, e: Ref<Extract<Expr, { kind: "call" }>>): string {
    const result = this.host.typeAt(e)!;
    const type = this.host.tables.typing
      .rec(result as UnionType)
      .members.find((m) => m !== "null") as FixedType;
    const element = this.host.tables.typing.rec(type).element;
    const size = this.host.tables.typing.rec(type).size;
    const given = this.host.typeAt(e.args[0]!)!;
    let array: string;
    if (this.host.isRef(given)) {
      const at = this.host.evaluate(e.args[0]!);
      array = this.host.temp();
      this.host.emit(`${array} = load ${ARRAY}, ptr ${at}`);
    } else array = this.host.value(e.args[0]!, false);
    const [length, data, same] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${length} = extractvalue ${ARRAY} ${array}, 1`);
    this.host.emit(`${data} = extractvalue ${ARRAY} ${array}, 0`);
    this.host.emit(`${same} = icmp eq i64 ${length}, ${size}`);
    const slot = this.host.alloca(this.host.llvm(result));
    const [yes, no, done] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br i1 ${same}, label %${yes}, label %${no}`);
    this.host.startBlock(yes);
    const at = this.host.alloca(this.host.llvm(type));
    const index = this.host.alloca("i64");
    this.host.emit(`store i64 0, ptr ${index}`);
    const [head, body, filled] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br label %${head}`);
    this.host.startBlock(head);
    const [i, more] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${i} = load i64, ptr ${index}`);
    this.host.emit(`${more} = icmp ult i64 ${i}, ${size}`);
    this.host.emit(`br i1 ${more}, label %${body}, label %${filled}`);
    this.host.startBlock(body);
    const [from, x, to, after] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(
      `${from} = getelementptr ${this.host.llvm(element)}, ptr ${data}, i64 ${i}`,
    );
    this.host.emit(`${x} = load ${this.host.llvm(element)}, ptr ${from}`);
    this.host.emit(
      `${to} = getelementptr ${this.host.llvm(type)}, ptr ${at}, i64 0, i64 ${i}`,
    );
    const copied = this.host.copied(x, element);
    this.host.emit(`store ${this.host.llvm(element)} ${copied}, ptr ${to}`);
    this.host.emit(`${after} = add i64 ${i}, 1`);
    this.host.emit(`store i64 ${after}, ptr ${index}`);
    this.host.emit(`br label %${head}`);
    this.host.startBlock(filled);
    const made = this.host.temp();
    this.host.emit(`${made} = load ${this.host.llvm(type)}, ptr ${at}`);
    const some = this.host.convert(made, type, result);
    this.host.emit(`store ${this.host.llvm(result)} ${some}, ptr ${slot}`);
    this.host.emit(`br label %${done}`);
    this.host.startBlock(no);
    const none = this.host.convert("zeroinitializer", "null", result);
    this.host.emit(`store ${this.host.llvm(result)} ${none}, ptr ${slot}`);
    this.host.emit(`br label %${done}`);
    this.host.startBlock(done);
    const out = this.host.temp();
    this.host.emit(`${out} = load ${this.host.llvm(result)}, ptr ${slot}`);
    if (!this.host.typed(e) && this.host.needsDrop(result))
      this.host.pending.push({ v: out, type: result });
    return out;
  }

  // A pointer to a fixed array's element, after the bounds check against its known length: the
  // array is where it lives, through a reference, or a temporary spilled to a slot.
  fixedElement(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "index" }>>,
    type: FixedType,
  ): string {
    const held = this.host.typeAt(e.object)!;
    let index = this.host.fixed.get(e.index);
    let base: string;
    // An array read through a `!`, a narrowing `as` or a field every member of a union holds
    // lives in the place read, where a reference to it would point. Its element is there too,
    // as the move check takes it, and not in a copy this function owns.
    let lent = false;
    if (this.host.lendable(e.object, true)) {
      const kept = this.host.stored(e.object);
      lent =
        this.host.tables.typing.lower(kept) ===
        this.host.tables.typing.lower(type);
    }
    if (this.host.isRef(held)) {
      base = this.host.evaluate(e.object);
      if (index === undefined) index = this.host.value(e.index, false);
    } else if (lent || this.host.lendable(e.object, false)) {
      if (
        index === undefined &&
        this.host.places().pathStart(e.object) === undefined
      )
        index = this.host.value(e.index, false);
      base = this.host.address(e.object, true);
      if (index === undefined) index = this.host.value(e.index, false);
    } else {
      base = this.host.borrowedAs(e.object, type, true);
      if (index === undefined) index = this.host.value(e.index, false);
    }
    this.host.bounds(
      String(this.host.tables.typing.rec(type).size),
      index,
      { start: e.start, end: e.end },
      0,
    );
    const at = this.host.temp();
    this.host.emit(
      `${at} = getelementptr ${this.host.llvm(type)}, ptr ${base}, i64 0, i64 ${index}`,
    );
    return at;
  }

  // Whether an expression makes a value of its own, rather than reading one that lives somewhere.
  // A conditional or `??` makes one from whichever side it gives.
  fresh(this: Mut<this>, eGiven: Ref<Expr>): boolean {
    const e = this.transfers().unwrapped(eGiven);
    const get2 = this.host.typeAt(e);
    if (get2 === undefined || this.host.isRef(get2)) return false;
    const givenType = this.host.typeAt(eGiven);
    if (!this.host.needsDrop(get2) && !this.host.needsDrop(givenType))
      return false;
    return this.madeFresh(eGiven);
  }

  // Whether a widening wrapper gives one recursive type as another, which is a copy.
  private widensRebuilt(this: Mut<this>, e: Ref<Expr>): boolean {
    if (!this.host.places().wraps(e)) return false;
    const inner = innerOf(e);
    const to = this.host.coercionAt(inner);
    return to !== undefined
      ? this.transfers().rebuilds(this.host.typeAt(inner)!, to)
      : this.widensRebuilt(inner);
  }

  // Structural half of `fresh`, without the top-level `needsDrop` gate so `nonNull` inside a
  // widening wrapper preserves the outer drop-requiring type.
  madeFresh(this: Mut<this>, eGiven: Ref<Expr>): boolean {
    if (this.widensRebuilt(eGiven)) return true;
    const e = this.transfers().unwrapped(eGiven);
    const get2 = this.host.typeAt(e);
    if (get2 === undefined || this.host.isRef(get2)) return false;
    switch (e.kind) {
      case "call":
      case "new":
      case "object":
      case "arrow":
      case "comptime":
      case "template":
      case "conditional":
      case "array":
      case "match":
      case "pipe":
      case "yield":
        return true;
      // An awaited future gives its value over.
      // Every operator on a bigint makes a new one; a literal is a constant.
      case "unary":
        return e.op === "await" || this.host.typeAt(e) === "bigint";
      case "binary":
        return (
          e.op === "+" || e.op === "??" || this.host.typeAt(e) === "bigint"
        );
      case "member":
        return (
          this.host.called(e) ||
          this.host.tree().copiesOut(e.id) ||
          this.host.tables.computed.has(e) ||
          this.host.tables.jsMembers.has(e) ||
          this.host.tables.jsStatics.has(e)
        );
      // A JsValue read out of JS as a string, or a package's const.
      case "ident":
        return (
          this.host.tree().copiesOut(e.id) || this.host.tables.jsExports.has(e)
        );
      // A string's index makes a string; an array's reads an element.
      case "index":
        return !this.host.indexes(this.host.valueType(e.object));
      // Unwrapping an Option made here takes what it holds.
      case "nonNull":
        if (e.narrows !== undefined) return this.madeFresh(e.expr);
        return (
          (redundantBang(e) || this.host.valueType(e.expr) !== "null") &&
          this.madeFresh(e.expr)
        );
      // Narrowing a union made here takes the member it holds.
      case "as":
        return (
          (this.host.narrowsUnion(e) && this.madeFresh(e.expr)) ||
          this.host.takesOperand(e)
        );
      default:
        return false;
    }
  }

  // What a wrapper with no conversion of its own hands on, so it owns what its operand owns.
  handedOn<A extends Lifetime>(
    this: Mut<this>,
    eGiven: Ref<Expr, A>,
  ): Ref<Expr, A> {
    return this.host.places().handedOn(eGiven);
  }
}

const STACK_ARRAY_MAX_BYTES: usize = 1024;

// Eager read-only array methods that finish before the call returns and never mutate or retain
// the receiver's buffer pointer.
const READONLY_ARRAY_METHODS = new Set<string>([
  "includes",
  "indexOf",
  "lastIndexOf",
  "some",
  "every",
  "find",
  "findIndex",
  "findLast",
  "findLastIndex",
  "forEach",
  "join",
  "map",
  "filter",
  "flatMap",
  "reduce",
  "reduceRight",
  "slice",
  "concat",
  "at",
]);

function eligibleStackArray(
  e: Ref<Expr>,
  hir: Ref<Hir>,
  typing: Mut<Typing>,
  allowRefCoercion: boolean,
): boolean {
  if (e.kind !== "array") return false;
  if (e.elements.length === 0) return false;
  if (e.elements.some((x) => x === undefined || x.kind === "spread"))
    return false;
  const t = hir.typeOf(e.id);
  if (t === undefined) return false;
  const r = typing.recOf(t);
  if (r?.kind !== "array") return false;
  if (soaElementClass(typing, t) !== undefined) return false;
  const coerced = hir.coercionOf(e.id);
  if (coerced !== undefined && coerced !== t) {
    if (!allowRefCoercion) return false;
    const cr = typing.recOf(coerced);
    if (cr?.kind !== "ref" || cr.mutable || cr.to !== t) return false;
  }
  const elemBytes: usize =
    typing.typedName(t as ArrayType) === "Float16Array"
      ? 2
      : byteSize(typing, r.element);
  if (elemBytes === 0) return false;
  if (e.elements.length * elemBytes > STACK_ARRAY_MAX_BYTES) return false;
  return true;
}

type StackArrayScan = {
  inlinePromoted: Set<usize>;
  localCandidates: Map<LocalId, usize>;
  escapedLocals: Set<LocalId>;
  safeExprIds: Set<usize>;
  mutatedTargets: Set<usize>;
};

function scanStackArrays(
  n: AnyNode,
  inNested: boolean,
  hir: Ref<Hir>,
  typing: Mut<Typing>,
  scan: Mut<StackArrayScan>,
): void {
  const entersNested =
    (n.of === "expr" &&
      (n.node.kind === "arrow" ||
        n.node.kind === "function" ||
        n.node.kind === "class")) ||
    (n.of === "stmt" &&
      (n.node.kind === "function" || n.node.kind === "class"));
  if (entersNested) {
    forEachChild(n, (c) => scanStackArrays(c, true, hir, typing, scan));
    return;
  }
  if (inNested) {
    if (n.of === "expr" && n.node.kind === "ident") {
      const local = hir.localOf(n.node.id);
      if (local !== undefined) scan.escapedLocals.add(local);
    }
    forEachChild(n, (c) => scanStackArrays(c, true, hir, typing, scan));
    return;
  }
  if (n.of === "stmt") {
    const s = n.node;
    if (s.kind === "let") {
      if (
        madeConst(s) === undefined &&
        s.threadLocal !== true &&
        s.keyword !== "using" &&
        s.keyword !== "await using" &&
        s.declarations.length === 1
      ) {
        if (
          s.declarations[0]!.target.kind === "ident" &&
          s.declarations[0]!.init !== undefined
        ) {
          const local = hir.localOf(s.id);
          if (
            local !== undefined &&
            eligibleStackArray(s.declarations[0]!.init!, hir, typing, false)
          ) {
            scan.localCandidates.set(local, s.declarations[0]!.init!.id);
          }
        }
      }
    } else if (
      s.kind === "forOf" &&
      s.mutable !== true &&
      !s.await &&
      hir.iteratorOf(s.id) === undefined
    ) {
      scan.safeExprIds.add(s.right.id);
    }
  } else if (n.of === "expr") {
    const e = n.node;
    if (e.kind === "assign") {
      scan.mutatedTargets.add(e.target.id);
    } else if (e.kind === "update") {
      scan.mutatedTargets.add(e.operand.id);
    } else if (e.kind === "call") {
      if (
        !e.optional &&
        e.callee.kind === "member" &&
        !e.callee.optional &&
        READONLY_ARRAY_METHODS.has(e.callee.name)
      ) {
        scan.safeExprIds.add(e.callee.object.id);
      }
      const ret = hir.typeOf(e.id);
      const rr = ret !== undefined ? typing.recOf(ret) : undefined;
      if (rr?.kind !== "future" && rr?.kind !== "generator") {
        for (const a of e.args) {
          const coerced = hir.coercionOf(a.id);
          if (coerced !== undefined) {
            const cr = typing.recOf(coerced);
            if (cr?.kind === "ref" && !cr.mutable) scan.safeExprIds.add(a.id);
          }
        }
      }
    } else if (e.kind === "member") {
      if (!e.optional && (e.name === "length" || e.name === "capacity")) {
        scan.safeExprIds.add(e.object.id);
      }
    } else if (e.kind === "index") {
      if (!e.optional && !scan.mutatedTargets.has(e.id)) {
        const idxCoerced = hir.coercionOf(e.id);
        const ir =
          idxCoerced !== undefined ? typing.recOf(idxCoerced) : undefined;
        if (ir?.kind !== "ref" || !ir.mutable) {
          scan.safeExprIds.add(e.object.id);
        }
      }
    } else if (e.kind === "array") {
      if (
        scan.safeExprIds.has(e.id) &&
        eligibleStackArray(e, hir, typing, true)
      ) {
        scan.inlinePromoted.add(e.id);
      }
    } else if (e.kind === "ident") {
      const local = hir.localOf(e.id);
      if (
        local !== undefined &&
        !scan.escapedLocals.has(local) &&
        !scan.safeExprIds.has(e.id)
      ) {
        scan.escapedLocals.add(local);
      }
    }
  }
  forEachChild(n, (c) => scanStackArrays(c, false, hir, typing, scan));
}

// Finds fixed-size, non-empty, non-escaping, non-mutated `T[]` literals in a synchronous function
// body whose backing buffer can live on the stack (`alloca [N x T]`, `cap = -1`).
export function collectStackArrays(
  arenas: Ref<Arenas>,
  id: InstanceId,
  hir: Ref<Hir>,
  typing: Mut<Typing>,
): Set<usize> {
  const inst = arenas.instanceOf(id)!;
  let scan: StackArrayScan = {
    inlinePromoted: new Set<usize>(),
    localCandidates: new Map<LocalId, usize>(),
    escapedLocals: new Set<LocalId>(),
    safeExprIds: new Set<usize>(),
    mutatedTargets: new Set<usize>(),
  };
  if (inst.inner !== undefined) {
    for (const cid of inst.inner!) {
      const child = arenas.instanceOf(cid);
      if (child.captures !== undefined) {
        for (const outer of child.captures!.values()) {
          if (outer !== "this") scan.escapedLocals.add(outer);
        }
      }
    }
  }
  if (inst.envs !== undefined) {
    for (const entry of inst.envs!.values()) {
      for (const local of entry.env) scan.escapedLocals.add(local);
    }
  }
  if (inst.made !== undefined) {
    for (const list of inst.made!.values()) {
      for (const entry of list) {
        for (const local of entry.env) scan.escapedLocals.add(local);
      }
    }
  }
  scanStackArrays(
    { of: "stmts", node: statementsOf(arenas, inst) },
    false,
    hir,
    typing,
    scan,
  );
  for (const [local, initId] of scan.localCandidates) {
    if (!scan.escapedLocals.has(local)) scan.inlinePromoted.add(initId);
  }
  return scan.inlinePromoted;
}
