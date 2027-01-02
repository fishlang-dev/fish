import { type InstanceId, type LocalId } from "./arenas.fsh";
import { type Crossing } from "./rust.fsh";
import type { Expr, Span } from "./parser.fsh";
import { ARRAY, Conversions, literalOf } from "./layout.fsh";
import { soaElementClass, soaFieldIndex } from "./soa.fsh";
import {
  type SharedType,
  bare,
  type ClassType,
  type MapType,
  type ObjectType,
  type UnionType,
  type Type,
} from "./typing.fsh";
import { walk } from "./nodes.fsh";
import { partOf } from "./places.fsh";
import { isDyn } from "./context.fsh";
import {
  type CodegenHost,
  RustGiven,
  assignedWith,
  crossing,
  declared,
  exprKey,
  pointerSymbol,
} from "./emit.fsh";
import { Transfers } from "./transfers.fsh";
import { Dynamic } from "./dynamic.fsh";
import { Numbers } from "./numbers.fsh";
import { JsValues } from "./jsvalues.fsh";
import { Cells } from "./cells.fsh";

// Calls as emitted: assignments and members, arguments lent or passed by pointer, invoking
// Fish and Rust functions, and Rust's errors and panics.
export class Invocation<H extends CodegenHost> {
  host: Mut<H>;

  constructor(host: Mut<H>) {
    this.host = host;
  }

  transfers(this: Mut<this>): Transfers<H> {
    return new Transfers(this.host);
  }

  dynamic(this: Mut<this>): Dynamic<H> {
    return new Dynamic(this.host);
  }

  numbers(this: Mut<this>): Numbers<H> {
    return new Numbers(this.host);
  }

  jsValues(this: Mut<this>): JsValues<H> {
    return new JsValues(this.host);
  }

  cells(this: Mut<this>): Cells<H> {
    return new Cells(this.host);
  }

  // Whether `e`'s target is a dictionary entry (`r[k]` or `r.k`).
  isDictAssign(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "assign" }>>,
  ): boolean {
    const target = bare(e.target);
    if (
      (target.kind !== "index" && target.kind !== "member") ||
      target.optional
    )
      return false;
    const objType = this.host.typeAt(target.object);
    if (objType === undefined) return false;
    const held = this.host.referent(objType);
    return (
      this.host.kindOf(held) === "map" &&
      this.host.tables.typing.rec(held as MapType).dict !== undefined
    );
  }

  // `target ??= value`: evaluates target once, stores value only when target is nullish, and
  // returns a pointer to the non-null payload (when borrowed or `wantPtr`) or loads the Copy value.
  nullishAssign(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "assign" }>>,
    wantPtr: boolean,
  ): string {
    const target = bare(e.target);
    if (
      (target.kind === "index" || target.kind === "member") &&
      !target.optional
    ) {
      const objType = this.host.typeAt(target.object);
      if (objType !== undefined) {
        const held = this.host.referent(objType);
        if (
          this.host.kindOf(held) === "map" &&
          this.host.tables.typing.rec(held as MapType).dict !== undefined
        )
          return this.cells().dictNullishAssign(
            e,
            target,
            held as MapType,
            wantPtr,
          );
      }
    }
    const exprType = this.host.typeAt(e)!;
    const isRef = this.host.isRef(exprType);
    const resultType = isRef ? this.host.referent(exprType) : exprType;
    const targetType = this.host.valueType(target);
    const lowered = this.host.tables.typing.lower(targetType);
    const skipValue = isRef || !this.host.tables.typing.isCopy(resultType);
    if (this.host.tables.jsMembers.has(target) && target.kind === "member") {
      const [handle, cur] = this.jsRead(target);
      const span = { start: e.start, end: e.end };
      if (!this.host.tables.typing.isOption(lowered) && lowered !== "null") {
        if (skipValue) return "zeroinitializer";
        if (this.host.needsDrop(resultType)) {
          const copy = this.host.copied(cur, resultType);
          this.host.pending.push({ v: copy, type: resultType });
          return copy;
        }
        return cur;
      }
      const out = skipValue ? "" : this.host.alloca(this.host.llvm(resultType));
      const [empty, present, done] = [
        this.host.label(),
        this.host.label(),
        this.host.label(),
      ];
      if (lowered === "null") {
        this.host.emit(`br label %${empty}`);
      } else {
        const isNull = new Conversions(this.host).holds(
          cur,
          targetType as UnionType,
          ["null"],
        );
        this.host.emit(`br i1 ${isNull}, label %${empty}, label %${present}`);
        this.host.startBlock(present);
        if (!skipValue) {
          const val = this.host.convert(cur, targetType, resultType);
          const kept = this.host.needsDrop(resultType)
            ? this.host.copied(val, resultType)
            : val;
          this.host.emit(
            `store ${this.host.llvm(resultType)} ${kept}, ptr ${out}`,
          );
        }
        this.host.emit(`br label %${done}`);
      }
      this.host.startBlock(empty);
      const mark = this.host.pending.length;
      const v = this.jsValues().jsOperand(e.value);
      const valType = this.host.typeAt(e.value)!;
      let keptForResult = "";
      if (!skipValue) {
        const val = this.host.convert(v, valType, resultType);
        keptForResult = this.host.needsDrop(resultType)
          ? this.host.copied(val, resultType)
          : val;
        if (this.host.needsDrop(resultType))
          this.host.pending.push({ v: keptForResult, type: resultType });
      }
      this.jsWrite(handle, target, v, valType, span);
      if (!skipValue) {
        if (this.host.needsDrop(resultType))
          this.transfers().unpend(keptForResult, resultType);
        this.host.emit(
          `store ${this.host.llvm(resultType)} ${keptForResult}, ptr ${out}`,
        );
      }
      this.transfers().settle(mark);
      this.host.emit(`br label %${done}`);
      this.host.startBlock(done);
      if (skipValue) return "zeroinitializer";
      const loaded = this.host.temp();
      this.host.emit(
        `${loaded} = load ${this.host.llvm(resultType)}, ptr ${out}`,
      );
      if (this.host.needsDrop(resultType))
        this.host.pending.push({ v: loaded, type: resultType });
      return loaded;
    }
    const isDynMember =
      target.kind === "member" &&
      isDyn(
        this.host.tables.typing,
        this.host.referent(this.host.valueType(target.object)),
      );
    if (this.host.setterOf(target) !== undefined || isDynMember) {
      const cur = this.host.value(target, false);
      if (!this.host.tables.typing.isOption(lowered) && lowered !== "null") {
        if (skipValue) return "zeroinitializer";
        if (this.host.needsDrop(resultType)) {
          const copy = this.host.copied(cur, resultType);
          this.host.pending.push({ v: copy, type: resultType });
          return copy;
        }
        return cur;
      }
      const out = skipValue ? "" : this.host.alloca(this.host.llvm(resultType));
      const [empty, present, done] = [
        this.host.label(),
        this.host.label(),
        this.host.label(),
      ];
      if (lowered === "null") {
        this.host.emit(`br label %${empty}`);
      } else {
        const isNull = new Conversions(this.host).holds(
          cur,
          targetType as UnionType,
          ["null"],
        );
        this.host.emit(`br i1 ${isNull}, label %${empty}, label %${present}`);
        this.host.startBlock(present);
        if (!skipValue) {
          const val = this.host.convert(cur, targetType, resultType);
          const kept = this.host.needsDrop(resultType)
            ? this.host.copied(val, resultType)
            : val;
          this.host.emit(
            `store ${this.host.llvm(resultType)} ${kept}, ptr ${out}`,
          );
        }
        this.host.emit(`br label %${done}`);
      }
      this.host.startBlock(empty);
      const mark = this.host.pending.length;
      const chosen = this.transfers().owned(e.value);
      const chosenType = this.host.valueType(e.value);
      let keptForResult = "";
      if (!skipValue) {
        const val = this.host.convert(chosen, chosenType, resultType);
        keptForResult = this.host.needsDrop(resultType)
          ? this.host.copied(val, resultType)
          : val;
        if (this.host.needsDrop(resultType))
          this.host.pending.push({ v: keptForResult, type: resultType });
      }
      this.host.store(target, chosen, exprKey(e));
      if (!skipValue) {
        if (this.host.needsDrop(resultType))
          this.transfers().unpend(keptForResult, resultType);
        this.host.emit(
          `store ${this.host.llvm(resultType)} ${keptForResult}, ptr ${out}`,
        );
      }
      this.transfers().settle(mark);
      this.host.emit(`br label %${done}`);
      this.host.startBlock(done);
      if (skipValue) return "zeroinitializer";
      const loaded = this.host.temp();
      this.host.emit(
        `${loaded} = load ${this.host.llvm(resultType)}, ptr ${out}`,
      );
      if (this.host.needsDrop(resultType))
        this.host.pending.push({ v: loaded, type: resultType });
      return loaded;
    }
    if (lowered === "null") {
      const chosen = this.transfers().owned(e.value);
      this.host.store(target, chosen, exprKey(e));
      if (isRef || wantPtr) return this.host.borrowed(target, resultType);
      return "zeroinitializer";
    }
    if (this.host.tables.typing.isOption(lowered)) {
      const at = this.host.borrowed(target, targetType);
      const cur = this.host.temp();
      this.host.emit(`${cur} = load ${this.host.llvm(targetType)}, ptr ${at}`);
      const isNull = new Conversions(this.host).holds(
        cur,
        targetType as UnionType,
        ["null"],
      );
      const [empty, done] = [this.host.label(), this.host.label()];
      this.host.emit(`br i1 ${isNull}, label %${empty}, label %${done}`);
      this.host.startBlock(empty);
      const mark = this.host.pending.length;
      const chosen = this.transfers().owned(e.value);
      this.host.store(target, chosen, exprKey(e));
      this.transfers().settle(mark);
      this.host.emit(`br label %${done}`);
      this.host.startBlock(done);
    }
    const finalAt = this.host.borrowed(target, targetType);
    const payload = new Conversions(this.host).lend(
      finalAt,
      targetType,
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

  assign(this: Mut<this>, e: Ref<Extract<Expr, { kind: "assign" }>>): string {
    const target = bare(e.target);
    if (
      this.host.tables.jsMembers.has(target) &&
      target.kind === "member" &&
      e.op !== "="
    )
      return this.jsCompound(e, target);
    // A handle's property is written in JS, with a new JS value of what is assigned; the
    // assignment's own value is what the property holds, a handle as the new JS value.
    if (this.host.tables.jsMembers.has(target) && target.kind === "member") {
      const object = this.jsValues().jsHandle(target.object);
      const shape = this.host.tables.typing.jsShape(
        this.host.referent(this.host.valueType(target.object)),
      );
      const name = target.name;
      const declared =
        shape !== undefined
          ? this.host.tables.typing
              .rec(shape)
              .fields.find((f) => f.name === name)
          : undefined;
      const empty: "undefined" | "null" =
        declared?.optional !== undefined ? "undefined" : "null";
      // A value holding a callback or a future is handed over as an argument is.
      const type = this.host.typeAt(e)!;
      this.host.jsSite = { start: e.value.start, end: e.value.end };
      const handed = this.jsValues().handedOver(e.value, empty);
      const kept = handed !== undefined;
      const v = kept ? "" : this.jsValues().jsOperand(e.value);
      const box =
        handed ?? this.jsValues().toJs(v, this.host.typeAt(e.value)!, empty);
      const handle = !kept && this.host.kindOf(type) === "block";
      if (handle) {
        this.host.emit(`call void @fsh_rt_block_retain(ptr ${box})`);
        this.host.pending.push({ v: box, type });
      }
      const line = `call void @fsh_rt_js_set(ptr ${object}, ptr ${this.host.text(target.name)}, ptr ${box}, ptr ${this.host.panicAt({ start: e.start, end: e.end })})`;
      this.transfers().unwinding(line);
      // A callback or a Promise is only written as a statement, whose value nothing reads.
      if (kept) return "zeroinitializer";
      if (handle) {
        return box;
      }
      const get2 = this.host.typeAt(e.value)!;
      return this.host.convert(v, get2, type);
    }
    const op = assignedWith(e.op);
    // `&&=` and `||=` skip the right side as `&&` and `||` do, and assign only when they
    // run it, which matters when the target is a setter.
    if (op === "&&" || op === "||") {
      const operand2 = this.host.value(target, false);
      return this.logical(op, operand2, (cg) => {
        const operand3 = cg.value(e.value, false);
        return cg.store(target, operand3, exprKey(e));
      });
    }
    // The target is read before the right-hand side runs, as in JavaScript.
    const type = this.host.typeAt(e)!;
    if (op === "+" && type === "string") {
      if (this.appendable(target)) return this.append(target, e.value);
      const operand4 = this.transfers().operandBefore(target, e.value);
      const operand5 = this.host.value(e.value, false);
      const written2 = this.host.written(
        operand5,
        this.host.valueType(e.value),
      );
      const concat2 = this.host.concat(operand4, written2);
      return this.host.store(target, concat2, exprKey(e));
    }
    let chosen: string;
    if (op === "=") {
      chosen = this.transfers().owned(e.value);
    } else {
      const operand6 = this.transfers().operandBefore(target, e.value);
      const operand7 = this.host.value(e.value, false);
      chosen = this.numbers().numeric(
        op,
        operand6,
        operand7,
        { start: e.start, end: e.end },
        type,
      );
    }
    return this.host.store(target, chosen, exprKey(e));
  }

  // `+=` and the other compound forms on a handle's property, as JavaScript runs them: the
  // object once, the property read, the right side, then the result written back.
  jsCompound(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "assign" }>>,
    target: Ref<Extract<Expr, { kind: "member" }>>,
  ): string {
    const op = assignedWith(e.op);
    const [handle, old] = this.jsRead(target);
    const span = { start: e.start, end: e.end };
    // `&&=` and `||=` write only when they run the right side.
    if (op === "&&" || op === "||") {
      return this.logical(op, old, (cg) => {
        const v = cg.value(e.value, false);
        new Invocation(cg).jsWrite(handle, target, v, "boolean", span);
        return v;
      });
    }
    const type = this.host.typeAt(e)!;
    const operand = this.host.value(e.value, false);
    let result = operand;
    if (op === "+" && type === "string") {
      const text = this.host.written(operand, this.host.valueType(e.value));
      result = this.host.concat(old, text);
    } else if (op !== "=")
      result = this.numbers().numeric(op, old, operand, span, type);
    if (this.host.needsDrop(type)) this.host.pending.push({ v: result, type });
    this.jsWrite(handle, target, result, type, span);
    return result;
  }

  // A handle's property as read before it is changed: the handle, and the property's value,
  // which lasts the statement.
  jsRead(
    this: Mut<this>,
    target: Ref<Extract<Expr, { kind: "member" }>>,
  ): [string, string] {
    const handle = this.jsValues().jsHandle(target.object);
    const type = this.host.typeAt(target)!;
    const old = this.jsValues().jsGet(
      handle,
      target.name,
      type,
      `property '${target.name}' of '${this.host.tables.typing.show(this.host.referent(this.host.valueType(target.object)))}' is`,
      { start: target.start, end: target.end },
    );
    if (this.host.needsDrop(type)) this.host.pending.push({ v: old, type });
    return [handle, old];
  }

  // A changed value written back to a handle's property, as a new JS value.
  jsWrite(
    this: Mut<this>,
    handle: string,
    target: Ref<Extract<Expr, { kind: "member" }>>,
    v: string,
    type: Type,
    at: Ref<Span>,
  ): void {
    const box = this.jsValues().toJs(v, type, "null");
    const line = `call void @fsh_rt_js_set(ptr ${handle}, ptr ${this.host.text(target.name)}, ptr ${box}, ptr ${this.host.panicAt(at)})`;
    this.transfers().unwinding(line);
  }

  // Whether `+=` can append to a string where it is stored: a variable, field or element that
  // holds a string as such, written with no setter.
  appendable(this: Mut<this>, target: Ref<Expr>): boolean {
    if (this.host.typeAt(target) !== "string") return false;
    if (target.kind === "ident") {
      return (
        !this.host.tables.cGlobalUses.has(target) &&
        !this.host.tables.threadLocalUses.has(target) &&
        this.host.loc(this.host.resolved(target)).type === "string"
      );
    }
    if (target.kind === "index")
      return (
        this.host.indexes(this.host.valueType(target.object)) &&
        this.transfers().placeType(target) === "string"
      );
    if (
      target.kind !== "member" ||
      this.host.setterOf(target) !== undefined ||
      this.transfers().placeType(target) !== "string"
    )
      return false;
    return !isDyn(
      this.host.tables.typing,
      this.host.referent(this.host.valueType(target.object)),
    );
  }

  // `s += x` appending in place when the string is the target's alone. The target is read before
  // the right side runs, as in JavaScript, only when that side might change it: the runtime then
  // appends to the value read.
  append(this: Mut<this>, target: Ref<Expr>, value: Ref<Expr>): string {
    let read = "null";
    if (this.host.writes(value)) {
      const current = this.host.value(target, false);
      read = this.host.copied(current, "string");
      this.host.pending.push({ v: read, type: "string" });
    }
    const operand = this.host.value(value, false);
    const text = this.host.written(operand, this.host.valueType(value));
    const address = this.host.address(target, true);
    if (read !== "null") this.host.letGo(read, true);
    this.host.emit(
      `call void @fsh_rt_str_append(ptr ${address}, ptr ${read}, ptr ${text})`,
    );
    const result = this.host.temp();
    this.host.emit(`${result} = load ptr, ptr ${address}`);
    return result;
  }

  // A field read, or a getter's result.
  member(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>): string {
    const statics = this.host.tables.jsStatics.get(e);
    if (statics !== undefined) return this.jsValues().jsStatic(e, statics)!;
    if (this.host.tables.jsMembers.has(e)) {
      const jsHandle2 = this.jsValues().jsHandle(e.object);
      const get2 = this.host.typeAt(e)!;
      return this.jsValues().jsGet(
        jsHandle2,
        e.name,
        get2,
        `property '${e.name}' of '${this.host.tables.typing.show(this.host.referent(this.host.valueType(e.object)))}' is`,
        { start: e.start, end: e.end },
      );
    }
    if (this.host.tree().copiesOut(e.id)) return this.copyOut(e);
    if (this.host.tables.computed.has(e)) {
      const get12 = this.host.typeAt(e.object)!;
      const referent2 = this.host.referent(get12);
      return isDyn(this.host.tables.typing, referent2)
        ? this.dynamic().dynField(e)
        : this.cells().blockProperty(e);
    }
    const getter = this.host.callOf(e);
    if (getter !== undefined) {
      const thisPointer2 = this.thisPointer(getter, e.object);
      // One giving nothing gives what a type parameter standing for `void` does.
      const noArgs: string[] = [];
      const invoke2 =
        this.transfers().invoke(getter, thisPointer2, noArgs, exprKey(e)) ??
        "zeroinitializer";
      const part = this.host.inst(getter).returns;
      const get3 = this.host.typeAt(e)!;
      return this.transfers().resultAs(invoke2, part, get3, {
        start: e.start,
        end: e.end,
      });
    }
    // An enum member's value is known, and the enum's name is no value to evaluate.
    if (!this.host.typed(e.object)) return "zeroinitializer";
    // Inside a shared value's block only this field is read: its neighbours change unlocked.
    if (this.inBlock(e)) {
      const read = this.host.temp();
      const stored2 = this.host.stored(e);
      const line = `${read} = load ${this.host.llvm(stored2)}, ptr ${this.host.address(e, false)}`;
      this.host.emit(line);
      const stored3 = this.host.stored(e);
      const get4 = this.host.typeAt(e)!;
      return this.host.convert(read, stored3, get4);
    }
    // Through a reference, the value it points to.
    let shared = this.host.coercionAt(e.object) ?? this.host.typeAt(e.object)!;
    while (typeof shared !== "string") {
      const r = this.host.tables.typing.rec(shared);
      if (r.kind !== "brand") break;
      shared = r.base;
    }
    const whole = (cg: Mut<H>) => {
      if (!new Invocation(cg).inBlock(e.object))
        return cg.value(e.object, false);
      const read = cg.temp();
      const stored4 = cg.stored(e.object);
      const line2 = `${read} = load ${cg.llvm(stored4)}, ptr ${cg.address(e.object, false)}`;
      cg.emit(line2);
      return read;
    };
    if (shared === "string" || this.host.recOf(shared)?.kind === "pattern") {
      const whole2 = whole(this.host);
      const units2 = this.host.units(whole2);
      const get5 = this.host.typeAt(e)!;
      return this.host.convert(units2, "usize", get5);
    }
    const literal = literalOf(this.host.tables.typing, shared);
    if (
      literal !== undefined &&
      this.host.tables.typing.plainOf(shared) === "string" &&
      e.name === "length"
    ) {
      whole(this.host);
      const text = this.host.text(literal);
      const units2 = this.host.units(text);
      const get5 = this.host.typeAt(e)!;
      return this.host.convert(units2, "usize", get5);
    }
    // A fixed array's length is known while compiling; what it is read from still runs, and an
    // index into it is still checked.
    const sharedRec = this.host.recOf(shared);
    if (sharedRec?.kind === "fixed") {
      if (e.object.kind !== "ident" && e.object.kind !== "this")
        whole(this.host);
      const get6 = this.host.typeAt(e)!;
      return this.host.convert(String(sharedRec.size), "usize", get6);
    }
    if (sharedRec?.kind === "map") {
      const size = this.host.temp();
      const line4 = `${size} = call i64 @fsh_rt_map_size(ptr ${whole(this.host)})`;
      this.host.emit(line4);
      const get7 = this.host.typeAt(e)!;
      return this.host.convert(size, "usize", get7);
    }
    if (sharedRec?.kind === "array") {
      const soa = soaElementClass(this.host.tables.typing, shared);
      if (soa !== undefined) {
        const soaTy = this.host.llvm(shared);
        if (e.name === "capacity") {
          const arr = whole(this.host);
          const cap = this.host.temp();
          this.host.emit(`${cap} = extractvalue ${soaTy} ${arr}, 0, 2`);
          const get8 = this.host.typeAt(e)!;
          return this.host.convert(cap, "usize", get8);
        }
        if (e.name === "length") {
          const arr = whole(this.host);
          const length = this.host.temp();
          this.host.emit(`${length} = extractvalue ${soaTy} ${arr}, 0, 1`);
          const get8 = this.host.typeAt(e)!;
          return this.host.convert(length, "usize", get8);
        }
        const colIdx = soaFieldIndex(this.host.tables.typing, soa, e.name)!;
        const at = this.host.receiver(e.object, false);
        const colPtr = this.host.temp();
        this.host.emit(
          `${colPtr} = getelementptr ${soaTy}, ptr ${at}, i32 0, i32 ${colIdx}`,
        );
        return colPtr;
      }
      const arr = whole(this.host);
      if (e.name === "capacity") {
        const [cap, len, isStatic, effective] = [
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
        ];
        this.host.emit(`${cap} = extractvalue ${ARRAY} ${arr}, 2`);
        this.host.emit(`${len} = extractvalue ${ARRAY} ${arr}, 1`);
        this.host.emit(`${isStatic} = icmp slt i64 ${cap}, 0`);
        this.host.emit(
          `${effective} = select i1 ${isStatic}, i64 ${len}, i64 ${cap}`,
        );
        const get8 = this.host.typeAt(e)!;
        return this.host.convert(effective, "usize", get8);
      }
      const length = this.host.temp();
      const line5 = `${length} = extractvalue ${ARRAY} ${arr}, 1`;
      this.host.emit(line5);
      const get8 = this.host.typeAt(e)!;
      return this.host.convert(length, "usize", get8);
    }
    if (sharedRec?.kind === "union") {
      if (this.host.partOfRemade(e)) return this.partInPlace(e);
      const readType = this.host.typeAt(e)!;
      if (
        !this.host.needsDrop(readType) &&
        this.host.keeping === undefined &&
        !this.host.known.has(e.object)
      )
        this.host.looksAt(e.object, true);
      const whole3 = whole(this.host);
      const framed = this.host.wasLooked(e);
      return new Conversions(this.host).unionField(
        whole3,
        shared as UnionType,
        e.name,
        readType,
        framed,
      );
    }
    if (this.host.tables.typing.isTuple(shared) && e.name === "length") {
      const whole4 = whole(this.host);
      const tupleLength2 = this.tupleLength(whole4, shared as ObjectType);
      const get9 = this.host.typeAt(e)!;
      return this.host.convert(tupleLength2, "usize", get9);
    }
    const object = shared as ObjectType | ClassType;
    // An optional field of a type parameter's bound, left out by the type it stands for, is empty.
    if (this.host.tables.typing.field(object, e.name) === undefined) {
      this.host.effect(e.object);
      const seen = this.host.typeAt(e)!;
      const written = this.host.tree().narrowedFieldOf(e.id) ?? seen;
      const empty = new Conversions(this.host).noField(written);
      return this.host.convert(empty, written, seen);
    }
    // In an optional chain, a field whose bytes can't be copied is given where it lives.
    const own = this.host.tables.typing.field(object, e.name)!.type;
    const box = new Conversions(this.host).linkedAs(own, this.host.typeAt(e)!);
    if (box !== undefined) {
      const base = this.host.receiver(e.object, false);
      const isCUnion =
        this.host.tables.typing.kindOf(object) === "class" &&
        this.host.tables.typing.rec(object as ClassType).cUnion === true;
      let at = base;
      if (!isCUnion) {
        at = this.host.temp();
        const path = this.host.tables.typing
          .fieldPath(object, e.name)
          .map((i) => `i32 ${i}`)
          .join(", ");
        this.host.emit(
          `${at} = getelementptr ${this.host.llvm(object)}, ptr ${base}, i32 0, ${path}`,
        );
      }
      return this.host.convert(at, box, this.host.typeAt(e)!);
    }
    let result = this.host.temp();
    // A field of somewhere a value lives is read from there, without loading the rest of it.
    const storedObject =
      this.host.lendable(e, false) && this.ownPlace(e)
        ? this.host.stored(e.object)
        : undefined;
    const holder =
      storedObject !== undefined ? this.host.referent(storedObject) : undefined;
    if (
      holder !== undefined &&
      this.host.tables.typing.lower(this.host.tables.typing.unfold(holder)) ===
        this.host.tables.typing.lower(object)
    ) {
      const place = this.host.address(e, true);
      const held = this.host.stored(e);
      this.host.emit(`${result} = load ${this.host.llvm(held)}, ptr ${place}`);
      if (this.host.inPayload(e)) {
        const type = this.host.typeAt(e)!;
        const copy =
          this.transfers().readRebuilt(e, result, held, type) ??
          this.host.lookedAt(e, result, held, type);
        return copy ?? this.host.convert(result, held, type);
      }
    } else if (this.host.partOfRemade(e)) {
      return this.partInPlace(e);
    } else if (
      this.host.tables.typing.kindOf(object) === "class" &&
      this.host.tables.typing.rec(object as ClassType).cUnion === true
    ) {
      const heldVal = this.holderOf(e);
      const slot = this.host.allocaOf(object);
      this.host.emit(`store ${this.host.llvm(object)} ${heldVal}, ptr ${slot}`);
      this.host.emit(`${result} = load ${this.host.llvm(own)}, ptr ${slot}`);
    } else {
      const line3 = `${result} = extractvalue ${this.host.llvm(object)} ${this.holderOf(e)}, ${this.host.tables.typing.fieldPath(object, e.name).join(", ")}`;
      this.host.emit(line3);
    }
    // A field read through an interface or object parameter takes the type its bound declares. A
    // class's field keeps its type as written, `?` markers included, which lowering drops. One a
    // check narrowed is read as declared first.
    const field = this.host.tables.typing.lower(
      this.host.tables.typing.field(object, e.name)!.type,
    );
    const declared = this.host.tree().narrowedFieldOf(e.id);
    const get10 = this.host.typeAt(e)!;
    const copy =
      this.transfers().readRebuilt(e, result, field, declared ?? get10) ??
      this.host.lookedAt(e, result, field, declared ?? get10);
    const convert2 =
      copy ??
      new Conversions(this.host).readAs(result, field, declared ?? get10);
    if (declared === undefined) return convert2;
    return this.host.convert(convert2, declared, get10);
  }

  // A field whose holder is read as a copy in new blocks, read from the place it lives in instead: a
  // move out of the field empties that place, and what it keeps outlives the copy.
  private partInPlace(this: Mut<this>, e: Ref<Expr>): string {
    const result = this.host.temp();
    const place = this.host.address(e, true);
    const held = this.host.stored(e);
    this.host.emit(`${result} = load ${this.host.llvm(held)}, ptr ${place}`);
    const type = this.host.typeAt(e)!;
    const read = this.host.inPayload(e)
      ? type
      : (this.host.tree().narrowedFieldOf(e.id) ?? type);
    const part =
      this.transfers().readRebuilt(e, result, held, read) ??
      this.host.lookedAt(e, result, held, read) ??
      new Conversions(this.host).readAs(result, held, read);
    return read === type ? part : this.host.convert(part, read, type);
  }

  // The value a field is read out of. A field with nothing to drop is a value of its own, so the
  // holder is finished with once it is read.
  private holderOf(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
  ): string {
    const type = this.host.typeAt(e)!;
    if (!this.host.tables.typing.holdsRecursive(type))
      this.host.looksAt(e.object, !this.host.needsDrop(type));
    return this.host.value(e.object, false);
  }

  // Whether an expression names a variable, or a field of one reached with no reference on the
  // way, so its place holds it as the variable's type lays it out. A reference may point at a
  // union a check narrowed, whose member sits in the payload rather than where it points.
  ownPlace(this: Mut<this>, eGiven: Ref<Expr>): boolean {
    const e = bare(eGiven);
    // A value worked out ahead, as a guarded test's left operand is, may no longer be what its
    // place holds.
    if (this.host.known.has(e)) return false;
    if (e.kind === "member") {
      if (
        this.host.tree().narrowedFieldOf(e.id) !== undefined ||
        !this.host.typed(e.object)
      )
        return false;
      const held = this.host.stored(e.object);
      const seen = this.host.typeAt(e.object)!;
      if (
        this.host.isRef(held) ||
        this.host.isRef(seen) ||
        this.host.kindOf(this.host.referent(held)) === "recursive"
      )
        return false;
      return this.ownPlace(e.object);
    }
    if (e.kind !== "ident") return false;
    const local = this.host.localAt(e);
    if (local === undefined) return false;
    const type = this.host.loc(local).type;
    return !this.host.isRef(type) && this.host.kindOf(type) !== "recursive";
  }

  // A nested function's environment built for one call, in a slot of its own.
  envFor(this: Mut<this>, target: InstanceId, env: Ref<LocalId[]>): string {
    const part = this.host.inst(target).closure!;
    const llvm2 = this.host.llvm(part);
    const at = this.host.alloca(llvm2);
    const part2 = this.host.inst(target).closure!;
    const froms: (LocalId | "this")[] = [...env];
    const line = `store ${this.host.llvm(part2)} ${this.environment(target, froms)}, ptr ${at}`;
    this.host.emit(line);
    return at;
  }

  // A closure's environment, from the bindings standing here for what it captures, in order:
  // where each lives, or a copy, or the value moved in, followed by its identity word.
  environment(
    this: Mut<this>,
    inner: InstanceId,
    froms: Ref<(LocalId | "this")[]>,
    fnId: string = "0",
  ): string {
    const closure = this.host.inst(inner).closure!;
    const ll = this.host.llvm(closure);
    let result = "undef";
    let iAt: usize = 0;
    for (const id of froms) {
      const i = iAt;
      iAt++;
      const type =
        this.host.tables.typing.rec(closure).fields[i as usize]!.type;
      let part = id === "this" ? "%this" : this.host.slot(id);
      // A closure holding a variable's value holds a copy, or moves it in, emptying it.
      if (!this.host.isRef(type)) {
        part = this.host.temp();
        const line = `${part} = load ${this.host.llvm(type)}, ptr ${this.host.slot(id as LocalId)}`;
        this.host.emit(line);
        if (this.host.tables.typing.isCopy(type))
          part = this.host.copied(part, type);
        else {
          const line2 = `store ${this.host.llvm(type)} zeroinitializer, ptr ${this.host.slot(id as LocalId)}`;
          this.host.emit(line2);
        }
      }
      const next = this.host.temp();
      const line3 = `${next} = insertvalue ${ll} ${result}, ${this.host.llvm(type)} ${part}, ${this.host.tables.typing.fieldSlot(closure, i as usize)}`;
      this.host.emit(line3);
      result = next;
    }
    const withId = this.host.temp();
    this.host.emit(
      `${withId} = insertvalue ${ll} ${result}, i64 ${fnId}, ${froms.length}`,
    );
    return withId;
  }

  // `write`, before a tuple's first element after its rest, only when an element came before it:
  // one of its `fixed` elements, or one in its rest array `many`.
  afterRest(
    this: Mut<this>,
    many: string,
    fixed: usize,
    write: (cg: Mut<H>) => void,
  ) {
    if (fixed > 0) {
      write(this.host);
      return;
    }
    const [count, some, yes, after] = [
      this.host.temp(),
      this.host.temp(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`${count} = extractvalue ${ARRAY} ${many}, 1`);
    this.host.emit(`${some} = icmp sgt i64 ${count}, 0`);
    this.host.emit(`br i1 ${some}, label %${yes}, label %${after}`);
    this.host.startBlock(yes);
    write(this.host);
    this.host.emit(`br label %${after}`);
    this.host.startBlock(after);
  }

  // `write`, for a tuple's element `n`, only when it is within `length`, when one is known.
  present(
    this: Mut<this>,
    length: string | undefined,
    n: usize,
    write: (cg: Mut<H>) => void,
  ) {
    if (length === undefined) {
      write(this.host);
      return;
    }
    const [within, yes, after] = [
      this.host.temp(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`${within} = icmp ult i64 ${n}, ${length}`);
    this.host.emit(`br i1 ${within}, label %${yes}, label %${after}`);
    this.host.startBlock(yes);
    write(this.host);
    this.host.emit(`br label %${after}`);
    this.host.startBlock(after);
  }

  // A tuple's length: its required elements, then up to the last optional one there.
  tupleLength(this: Mut<this>, v: string, t: ObjectType): string {
    const count = this.host.tables.typing.elementsOf(t).length;
    let length = String(this.host.tables.typing.rec(t).required ?? count);
    for (
      let i = this.host.tables.typing.rec(t).required ?? count;
      i < count;
      i++
    ) {
      const [x, next] = [this.host.temp(), this.host.temp()];
      this.host.emit(
        `${x} = extractvalue ${this.host.llvm(t)} ${v}, ${this.host.tables.typing.fieldPath(t, String(i)).join(", ")}`,
      );
      const union = this.host.tables.typing.field(t, String(i))!
        .type as UnionType;
      const line = `${next} = select i1 ${new Conversions(this.host).holds(
        x,
        union,
        this.host.tables.typing.rec(union).members.filter((m) => m !== "null"),
      )}, i64 ${i + 1}, i64 ${length}`;
      this.host.emit(line);
      length = next;
    }
    if (this.host.tables.typing.rec(t).rest !== undefined) {
      const [many, more, sum] = [
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      this.host.emit(
        `${many} = extractvalue ${this.host.llvm(t)} ${v}, ${this.host.tables.typing.fieldPath(t, "...").join(", ")}`,
      );
      this.host.emit(`${more} = extractvalue ${ARRAY} ${many}, 1`);
      this.host.emit(`${sum} = add i64 ${length}, ${more}`);
      length = sum;
    }
    const tail = this.host.tables.typing.tailOf(t).length;
    if (tail > 0) {
      const sum = this.host.temp();
      this.host.emit(`${sum} = add i64 ${length}, ${tail}`);
      length = sum;
    }
    return length;
  }

  // Whether a field read reaches into a shared value's block through its interior-mutable
  // fields, where it is read in place.
  inBlock(eGiven: Ref<Expr>): boolean {
    let walk: Ref<Expr> = eGiven;
    while (walk.kind === "member" && !this.host.called(walk)) {
      const e = walk;
      if (e.kind !== "member") return false;
      walk = partOf(walk);
      const get2 = this.host.typeAt(e.object)!;
      const holder = this.host.referent(get2);
      const kind = this.host.kindOf(holder);
      if (kind === "shared") return !this.host.tree().copiesOut(e.id);
      if (kind !== "object" && kind !== "class") return false;
    }
    return false;
  }

  // A shared value's block, and a pointer to one of its value's fields.
  sharedField(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
  ): [string, SharedType, string] {
    const holder = this.host.typeAt(e.object)!;
    const t = this.host.referent(holder) as SharedType;
    const block = this.host.isRef(holder)
      ? this.host.temp()
      : this.host.value(e.object, false);
    if (this.host.isRef(holder)) {
      const line = `${block} = load ptr, ptr ${this.host.value(e.object, false)}`;
      this.host.emit(line);
    }
    const at = this.host.temp();
    const path = this.host.tables.typing
      .fieldPath(
        this.host.tables.typing.rec(t).of as ObjectType | ClassType,
        e.name,
      )
      .map((i) => `i32 ${i}`)
      .join(", ");
    const line2 = `${at} = getelementptr ${this.dynamic().sharedBlock(t)}, ptr ${block}, i32 0, i32 1, i32 1, ${path}`;
    this.host.emit(line2);
    return [block, t, at];
  }

  // A shared value's plain field, copied out while its lock is held.
  // An Rc's field is copied without its word: only this thread reaches it, and between two of its
  // steps an `update` running here has left the value whole.
  copyOut(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>): string {
    const [block, t, at] = this.sharedField(e);
    const type = this.host.typeAt(e)!;
    if (this.host.tables.typing.rec(t).which === "Rc") {
      const read = this.host.temp();
      this.host.emit(`${read} = load ${this.host.llvm(type)}, ptr ${at}`);
      return this.host.copied(read, type);
    }
    const lock = this.host.temp();
    const line = `${lock} = getelementptr ${this.dynamic().sharedBlock(t)}, ptr ${block}, i32 0, i32 1`;
    this.host.emit(line);
    this.host.takeLock(lock, { start: e.start, end: e.end }, "fsh_rt_lock");
    const read = this.host.temp();
    this.host.emit(`${read} = load ${this.host.llvm(type)}, ptr ${at}`);
    const copy = this.host.copied(read, type);
    this.host.emit(`call void @fsh_rt_unlock(ptr ${lock})`);
    return copy;
  }

  // A pointer to the instance a method works on: its receiver, or the base embedded in it
  // that declares the method.
  thisPointer(this: Mut<this>, target: InstanceId, object: Ref<Expr>): string {
    let held: Type;
    if (this.host.unwraps(object)) {
      const to = this.host.coercionAt(object)!;
      held = this.host.tables.typing.unfold(this.host.referent(to));
    } else {
      const get2 = this.host.typeAt(object)!;
      held = this.host.tables.typing.unfold(this.host.referent(get2));
    }
    const self = this.host.bodyAt(target).self === undefined ? undefined : this.host.bodyAt(target).self.clone();
    const receiver2 = this.host.receiverOf(
      object,
      self?.owned === true,
      self?.mutable === true,
    );
    const part2 = this.host.bodyAt(target).owner!;
    return this.host.upcast(receiver2, held as ClassType, part2);
  }

  // The arguments `passed` gives the parameters a function's body borrows, with their types.
  lentArgs(
    this: Mut<this>,
    target: InstanceId,
    passed: Ref<string[]>,
    given: usize,
  ): [string, Type, usize][] {
    const pointers = this.host.pointers(target);
    let out: [string, Type, usize][] = [];
    if (!pointers.lent.some((l) => l)) return out;
    const params = this.host.bodyAt(target).params.clone();
    const first = passed.length - given;
    let k: usize = 0;
    for (let p: usize = 0; p < params.length; p++) {
      if (params[p]!.comptime) continue;
      if (pointers.lent[p]! && first + k < passed.length) {
        const param = this.host.inst(target).locals.get(params[p]!)!;
        const type = this.host.loc(param).type;
        out.push([
          passed[first + k]!.slice((this.host.llvm(type).length + 1) as i64),
          type,
          k,
        ]);
      }
      k++;
    }
    return out;
  }

  // A call of a function's body taking its large values through pointers: each such argument
  // stored in a slot of its own, which the callee takes over, and a slot for its result. None when
  // the function takes every value as one, or when the arguments don't read as its parameters.
  byPointers(
    this: Mut<this>,
    target: InstanceId,
    passed: Ref<string[]>,
    given: usize,
  ): { call: string; sret: string | undefined } | undefined {
    const pointers = this.host.pointers(target);
    if (!pointers.any) return undefined;
    const params = this.host.bodyAt(target).params.clone();
    const first = passed.length - given;
    // Each argument's place among those passed, with what its parameter takes through a pointer.
    let at: [usize, string][] = [];
    let k: usize = 0;
    for (let p: usize = 0; p < params.length; p++) {
      if (params[p]!.comptime) continue;
      const pointed = pointers.params[p]!;
      if (pointed !== "") {
        if (
          first + k >= passed.length ||
          !passed[first + k]!.startsWith(`${pointed} `)
        )
          return undefined;
        at.push([first + k, pointed]);
      }
      k++;
    }
    if (k !== given) return undefined;
    let sent = [...passed];
    for (const [i, pointed] of at) {
      const slot = this.host.alloca(pointed);
      const line = `store ${passed[i]!}, ptr ${slot}`;
      this.host.emit(line);
      sent[i] = `ptr ${slot}`;
    }
    const sret =
      pointers.result !== undefined
        ? this.host.alloca(pointers.result)
        : undefined;
    if (sret !== undefined) sent.unshift(`ptr ${sret}`);
    const hpSlot = this.host.hotPatchSlot(target);
    let callee = pointerSymbol(this.host.symbol(target));
    if (hpSlot !== undefined) {
      callee = this.host.temp();
      this.host.emit(
        `${callee} = load atomic ptr, ptr ${hpSlot} acquire, align 8`,
      );
    }
    return {
      call: `call ${sret !== undefined ? "void" : this.host.resultType(target)} ${callee}(${sent.join(", ")})`,
      sret,
    };
  }

  // A value loaded from a slot.
  loaded(this: Mut<this>, from: string, type: string): string {
    const v = this.host.temp();
    this.host.emit(`${v} = load ${type}, ptr ${from}`);
    return v;
  }

  // A part of an array's value: its data, then its length.
  arrayPart(this: Mut<this>, whole: string, i: usize): string {
    const v = this.host.temp();
    this.host.emit(`${v} = extractvalue ${ARRAY} ${whole}, ${i}`);
    return v;
  }

  // An argument as it crosses to a Rust shim, noting in `given` what is given up once Rust has
  // made its own of it. `lent`: an array read from where it is spilled, as a lent one is.
  rustPass(
    this: Mut<this>,
    c: Ref<Crossing>,
    t: Type,
    v: string,
    given: Mut<RustGiven[]>,
    lent: boolean,
  ): string[] {
    if (c.kind === "plain")
      return [`${crossing(this.host.tables.typing, t)} ${v}`];
    if (c.kind === "handle") return [`ptr ${v}`];
    if (c.kind === "string") {
      given.push({
        kind: "dispose",
        v,
        t,
        handles: false,
        none: "",
        inner: "",
        innerType: t,
      });
      return [`ptr ${v}`];
    }
    if (c.kind === "lent") return [`ptr ${this.loaded(v, "ptr")}`];
    if (c.kind === "array") {
      const isLent = c.lent || lent;
      const whole = isLent ? this.loaded(v, ARRAY) : v;
      if (!isLent)
        given.push({
          kind: "array",
          v,
          t,
          handles: c.element.kind === "handle",
          none: "",
          inner: "",
          innerType: t,
        });
      const data = this.arrayPart(whole, 0);
      const length = this.arrayPart(whole, 1);
      return [`ptr ${data}`, `i64 ${length}`];
    }
    const absent: Type[] = ["null"];
    const none = new Conversions(this.host).holds(v, t as UnionType, absent);
    const inner = this.host.convert(v, t, c.inner);
    if (c.of.kind === "string")
      given.push({
        kind: "dispose",
        v,
        t,
        handles: false,
        none: "",
        inner: "",
        innerType: t,
      });
    if (c.of.kind === "array" && !c.of.lent)
      given.push({
        kind: "optionArray",
        v,
        t,
        handles: c.of.element.kind === "handle",
        none,
        inner,
        innerType: c.inner,
      });
    if (c.of.kind === "plain" || c.of.kind === "array") {
      const some = this.host.temp();
      this.host.emit(`${some} = xor i1 ${none}, true`);
      let chosen = inner;
      if (c.of.kind === "array") {
        chosen = this.host.alloca(ARRAY);
        this.host.emit(`store ${ARRAY} ${inner}, ptr ${chosen}`);
      }
      const more = this.rustPass(
        c.of,
        c.inner,
        chosen,
        given,
        c.of.kind === "array",
      );
      return [`i1 zeroext ${some}`, ...more];
    }
    const p = this.host.temp();
    this.host.emit(`${p} = select i1 ${none}, ptr null, ptr ${inner}`);
    return [`ptr ${p}`];
  }

  // What an argument gave Rust is given up once the shim returns: an owned string dropped, and
  // an owned array given up once Rust has its elements, which leaves only the buffer when they
  // are Rust values Rust took.
  rustGiveUp(this: Mut<this>, g: Ref<RustGiven>): void {
    if (g.kind === "dispose") {
      this.host.dispose(g.v, g.t);
      return;
    }
    if (g.kind === "array") {
      this.giveUpArray(g.v, g.handles, g.t);
      return;
    }
    const [some, done] = [this.host.label(), this.host.label()];
    this.host.emit(`br i1 ${g.none}, label %${done}, label %${some}`);
    this.host.startBlock(some);
    this.giveUpArray(g.inner, g.handles, g.innerType);
    this.host.emit(`br label %${done}`);
    this.host.startBlock(done);
  }

  giveUpArray(this: Mut<this>, v: string, handles: boolean, t: Type): void {
    if (!handles) {
      this.host.dispose(v, t);
      return;
    }
    const emptied = this.host.temp();
    this.host.emit(`${emptied} = insertvalue ${ARRAY} ${v}, i64 0, 1`);
    this.host.dispose(emptied, t);
  }

  // `left`, when given, is the condition the program wrote, marked as `branchOn` marks one.
  logical(
    this: Mut<this>,
    op: "&&" | "||",
    a: string,
    right: (cg: Mut<H>) => string,
    left?: Span,
  ): string {
    const from = this.host.block;
    const rhs = this.host.label();
    const end = this.host.label();
    if (left !== undefined && this.host.debuggingOn)
      this.host.body.push(`  ;fsh.br ${left!.start} ${left!.end}`);
    this.host.emit(
      op === "&&"
        ? `br i1 ${a}, label %${rhs}, label %${end}`
        : `br i1 ${a}, label %${end}, label %${rhs}`,
    );
    this.host.startBlock(rhs);
    const mark = this.host.pending.length;
    const b = right(this.host);
    this.transfers().settle(mark);
    const rhsEnd = this.host.block;
    this.host.emit(`br label %${end}`);
    this.host.startBlock(end);
    const result = this.host.temp();
    this.host.emit(
      `${result} = phi i1 [ ${op === "||"}, %${from} ], [ ${b}, %${rhsEnd} ]`,
    );
    return result;
  }
}
