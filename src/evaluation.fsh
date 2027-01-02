import assert from "std:assert";
import { type InstanceId, type LocalId } from "./arenas.fsh";
import { Lowering } from "./arithmetic.fsh";
import { floatEquality } from "./compilation.fsh";
import { catalogued, CompileError } from "./diag.fsh";
import {
  comptimeBody,
  comptimeFold,
  ComptimeHost,
  comptimeValue,
  toFloat,
} from "./comptime.fsh";
import type { Expr, ObjectProp } from "./parser.fsh";
import { ARRAY, Conversions, type Wanted } from "./layout.fsh";
import { soaElementClass, soaFields } from "./soa.fsh";
import { nullPointerMember } from "./sizes.fsh";
import { made } from "./match.fsh";
import { makingProven } from "./nopanic.fsh";
import {
  literalText,
  type Field,
  type FixedType,
  integerInfo,
  type ArrayType,
  type MapType,
  type InteriorType,
  type SharedType,
  type BlockType,
  isFloat,
  isInteger,
  redundantBang,
  takenFrom,
  bare,
  type ClassType,
  type Integer,
  type LiteralType,
  type Numeric,
  type ObjectType,
  type RegexType,
  type RefType,
  type UnionType,
  isNumeric,
  type Type,
} from "./typing.fsh";
import { heldAsSeveral, membersOf, partOf, sharedPlace } from "./places.fsh";
import {
  bodyWritten,
  isDyn,
  literalKey,
  MATH_CONSTANTS,
  REGEX_FLAGS,
} from "./context.fsh";
import {
  COMPARISON,
  type CodegenHost,
  Hooks,
  PAIR,
  consumeChild,
  declared,
  exprKey,
  floatConstant,
} from "./emit.fsh";
import { Transfers } from "./transfers.fsh";
import { Futures } from "./futures.fsh";
import { Dynamic } from "./dynamic.fsh";
import { Numbers } from "./numbers.fsh";
import { partTaken } from "./startup.fsh";
import { Statements } from "./statements.fsh";
import { Arrays } from "./arrays.fsh";
import { JsValues } from "./jsvalues.fsh";
import { Cells } from "./cells.fsh";
import { Invocation } from "./invocation.fsh";
import { Glue } from "./glue.fsh";
import { Constants } from "./constants.fsh";
import { StdCalls } from "./stdcalls.fsh";
import { STD_BASE } from "./std.fsh";

// Expressions as values: the evaluator, object spreads and properties, stores and the
// addresses of places.
export class Evaluation<H extends CodegenHost> {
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

  statements(this: Mut<this>): Statements<H> {
    return new Statements(this.host);
  }

  arrays(this: Mut<this>): Arrays<H> {
    return new Arrays(this.host);
  }

  jsValues(this: Mut<this>): JsValues<H> {
    return new JsValues(this.host);
  }

  cells(this: Mut<this>): Cells<H> {
    return new Cells(this.host);
  }

  invocation(this: Mut<this>): Invocation<H> {
    return new Invocation(this.host);
  }

  glueCode(this: Mut<this>): Glue<H> {
    return new Glue(this.host);
  }

  constants(this: Mut<this>): Constants<H> {
    return new Constants(this.host);
  }

  stdCalls(this: Mut<this>): StdCalls<H> {
    return new StdCalls(this.host);
  }

  // Refuses a `@noPanic` function's read of a const made as the program runs, unless making it is
  // proven and nothing drops it while the program's code can still run.
  private mayPanic(this: Mut<this>, read: InstanceId, e: Ref<Expr>): void {
    const whole = partTaken(this.host.tables.arenas, read)?.whole ?? read;
    const gives = this.host.inst(whole).returns;
    const startUp = this.host.startUpConsts.has(whole);
    const gone = startUp || this.host.dropRuns(gives);
    if (
      !gone &&
      this.host.pureInitializer(whole) &&
      makingProven(
        this.host.tables,
        read,
        this.host.runtimeConsts,
        this.host.startUpConsts,
      )
    )
      return;
    const by = bodyWritten(this.host.bodyAt(this.host.current));
    const name = e.kind === "ident" ? e.name : "";
    this.host.deferred(
      catalogued(
        "E0609",
        startUp ? "nopanic.startUp" : gone ? "nopanic.dropped" : "nopanic.lazy",
        [by, name],
        e.start,
        e.end,
      ),
    );
  }

  evaluated(this: Mut<this>, e: Ref<Expr>): string {
    const pair = this.host.pairOf(e);
    if (pair !== undefined) {
      const v = this.host.temp();
      this.host.emit(`${v} = load ${PAIR}, ptr ${pair}`);
      return v;
    }
    switch (e.kind) {
      case "int": {
        const type = this.host.typeAt(e)!;
        return isFloat(type)
          ? floatConstant(toFloat(e.value), type as "f32" | "f64")
          : literalText(e.value);
      }
      case "float":
        return floatConstant(e.value, this.host.typeAt(e) as "f32" | "f64");
      case "bigint":
        return this.constants().bigConstant(e.value);
      case "regex":
        const get2 = this.host.typeAt(e) as RegexType;
        return this.constants().regex(get2);
      // The operand's value, which whoever asked for the wrapper's drops when it is fresh.
      case "satisfies":
        return this.host.value(e.expr, true);
      case "as": {
        const [from, to] = [
          this.host.coercionAt(e.expr) ?? this.host.typeAt(e.expr)!,
          this.host.typeAt(e)!,
        ];
        // The member a union holds is taken out below, then checked.
        const refined = this.transfers().refinedAt(e);
        if (refined !== undefined && this.host.kindOf(from) !== "union")
          return this.numbers().refinedAs(e, refined);
        // A widening 'as' is its operand, converted by the coercion the checker gave it.
        if (this.numbers().widens(e)) return this.host.value(e.expr, true);
        if (
          refined === undefined &&
          this.host.kindOf(from) === "union" &&
          this.host.tables.typing.castConverts(from, to)
        ) {
          const union = from as UnionType;
          const held = this.host.value(e.expr, false);
          const others = this.host.tables.typing
            .rec(union)
            .members.filter((m) => !this.host.tables.typing.castsTo(m, to));
          if (others.length > 0) {
            const other = new Conversions(this.host).holds(held, union, others);
            new Lowering(this.host).panicIf(
              other,
              `'as ${this.host.tables.typing.show(to)}' failed: union held another member`,
              { start: e.start, end: e.end },
            );
          }
          return this.host.numberOf(held, union, to as Numeric);
        }
        if (
          this.host.kindOf(from) === "union" ||
          new Conversions(this.host).toldByValue(from, to)
        ) {
          // One moving its operand out of a place takes it as a temporary's is.
          if (this.takesOperand(e)) {
            const held = this.host.value(e.expr, false);
            this.transfers().emptied(e.expr, from);
            return this.castAs(e, held, from, to, true);
          }
          const taken = this.host.fresh(e.expr) && !this.host.known.has(e.expr);
          const given = this.host.value(e.expr, taken);
          return this.castAs(e, given, from, to, taken);
        }
        if (from === "bigint") {
          const operand2 = this.host.value(e.expr, false);
          return this.numbers().bigTo(operand2, to);
        }
        const pointer = (cg: Mut<H>, t: Type) => cg.kindOf(t) === "pointer";
        if (!pointer(this.host, from) && !pointer(this.host, to)) {
          const operand3 = this.host.value(e.expr, false);
          return this.numbers().cast(operand3, from, to as Numeric);
        }
        // A raw pointer is an address: another pointer is the same one, and an integer is its
        // number.
        if (pointer(this.host, from) && pointer(this.host, to))
          return this.host.value(e.expr, false);
        // An integer becomes an address as a `usize` would, sign-extending a narrower signed one.
        const converted = this.host.temp();
        if (pointer(this.host, to)) {
          const operand4 = this.host.value(e.expr, false);
          const line = `${converted} = inttoptr i64 ${this.numbers().cast(operand4, from, "usize")} to ptr`;
          this.host.emit(line);
        } else {
          const line2 = `${converted} = ptrtoint ptr ${this.host.value(e.expr, false)} to ${this.host.llvm(to)}`;
          this.host.emit(line2);
        }
        return converted;
      }
      case "bool":
        return String(e.value);
      case "comptime":
        const get3 = this.host.typeAt(e)!;
        this.host.bakeable(get3, { start: e.start, end: e.end }, false);
        if (this.host.fault !== undefined) return "undef";
        const part2 = this.host.current;
        try {
          this.host.ranComptime.add(this.host.current);
          let host = new ComptimeHost(this.host.tables);
          const comptimeValue2 = comptimeValue(host, part2, e);
          const get4 = this.host.typeAt(e)!;
          return this.constants().bake(comptimeValue2, get4);
        } catch (err) {
          this.host.deferred(err as CompileError);
          return "undef";
        }
      // A string literal on its own has only its literal type, which takes no space.
      case "string":
        return "zeroinitializer";
      case "null":
        return "zeroinitializer";
      // Nothing after a throw expression runs, so the value it stands for is never read.
      case "throw":
        const owned2 = this.transfers().owned(e.value);
        this.host.raised(e, owned2);
        const label2 = this.host.label();
        this.host.startBlock(label2);
        return "undef";
      case "index": {
        if (this.host.unwraps(e.object))
          return this.transfers().link(e, e.object, (cg) =>
            new Evaluation(cg).indexed(e),
          )!;
        return this.indexed(e);
      }
      // The elements run first, then fill a buffer just long enough.
      case "array": {
        const made = this.host.typeAt(e)!;
        const fixed = this.host.recOf(made);
        // A fixed array's literal is its elements in place.
        if (fixed?.kind === "fixed") {
          const values = this.transfers().delivered((cg) =>
            e.elements.map((x) => {
              const owned3 = new Transfers(cg).owned(x!);
              return new Transfers(cg).hand(owned3, fixed.element);
            }),
          );
          return values.reduce((whole, v, i) => {
            const next = this.host.temp();
            this.host.emit(
              `${next} = insertvalue ${this.host.llvm(made)} ${whole}, ${this.host.llvm(fixed.element)} ${v}, ${i}`,
            );
            return next;
          }, "undef");
        }
        const type = made as ArrayType;
        const soa = soaElementClass(this.host.tables.typing, type);
        if (soa !== undefined)
          return this.arrays().soaArrayLiteral(e, type, soa);
        const half = this.arrays().isHalf(type);
        const t = this.arrays().storageType(type);
        if (e.elements.some((x) => x !== undefined && x.kind === "spread"))
          return this.arrays().spreadArray(e, type);
        if (e.elements.length === 0) return "zeroinitializer";
        const values = this.transfers().delivered((cg) =>
          e.elements.map((x) => {
            const owned4 = new Transfers(cg).owned(x!);
            return new Transfers(cg).hand(
              owned4,
              cg.tables.typing.rec(type).element,
            );
          }),
        );
        const n = String(values.length);
        const stacked = this.host.stackArrays.has(e.id);
        let data: string;
        if (stacked) {
          data = this.host.alloca(`[${n} x ${t}]`);
        } else {
          data = this.host.temp();
          const line4 = `${data} = call ptr @fsh_rt_array_alloc(i64 ${this.arrays().storageBytes(type, n)})`;
          this.host.emit(line4);
        }
        let iAt: usize = 0;
        for (const v of values) {
          const i = iAt;
          iAt++;
          const at = this.host.temp();
          this.host.emit(`${at} = getelementptr ${t}, ptr ${data}, i64 ${i}`);
          if (half) this.arrays().storeHalf(v, at);
          else this.host.emit(`store ${t} ${v}, ptr ${at}`);
        }
        return this.arrays().built(data, n, stacked ? "-1" : n);
      }
      case "template": {
        // Text alone is a literal, which takes no space.
        if (e.exprs.length === 0) return "zeroinitializer";
        let parts: string[] = [];
        let iAt2: usize = 0;
        for (const q of e.quasis) {
          const i = iAt2;
          iAt2++;
          if (q !== "") parts.push(this.host.text(q));
          if (i < e.exprs.length) {
            const x: Ref<Expr> = e.exprs[i]!;
            const operand5 = this.transfers().operand(x, e.exprs, i + 1);
            parts.push(this.written(operand5, this.host.valueType(x)));
          }
        }
        const array = this.host.alloca(`[${parts.length} x ptr]`);
        let iAt3: usize = 0;
        for (const part of parts) {
          const i = iAt3;
          iAt3++;
          const at = this.host.temp();
          this.host.emit(
            `${at} = getelementptr [${parts.length} x ptr], ptr ${array}, i32 0, i32 ${i}`,
          );
          this.host.emit(`store ptr ${part}, ptr ${at}`);
        }
        const result = this.host.temp();
        this.host.emit(
          `${result} = call ptr @fsh_rt_str_join(ptr ${array}, i64 ${parts.length})`,
        );
        return result;
      }
      case "nonNull": {
        // An overload's body narrows the implementation's value to the signature's return type.
        if (e.narrows !== undefined) {
          const [from, to] = [
            this.host.valueType(e.expr),
            this.host.typeAt(e)!,
          ];
          const taken = this.host.fresh(e.expr) && !this.host.known.has(e.expr);
          const v = this.host.value(e.expr, taken);
          if (from === to) return v;
          const held = taken && this.holding(v, from);
          const declared = this.host.recOf(to);
          const kept = declared?.kind === "union" ? declared.members : [to];
          const union = from as UnionType;
          const holds3 = new Conversions(this.host).holds(
            v,
            union,
            this.host.tables.typing
              .rec(union)
              .members.filter(
                (m) =>
                  !kept.includes(m) &&
                  !kept.includes(this.host.tables.typing.unboxed(m)),
              ),
          );
          new Lowering(this.host).panicIf(
            holds3,
            "the implementation returned a value this overload signature doesn't declare",
            { start: e.start, end: e.end },
          );
          this.letGo(v, held);
          return this.narrowed(e.expr, v, union, to);
        }
        const raw = this.host.valueType(e.expr);
        const unwrapped = this.host.isRef(raw)
          ? this.host.tables.typing.rec(raw as RefType).to
          : raw;
        const lowered = this.host.tables.typing.lower(unwrapped);
        if (
          redundantBang(e) ||
          (takenFrom(e) === undefined &&
            unwrapped !== "null" &&
            !this.host.tables.typing.isOption(lowered))
        )
          return this.host.value(e.expr, true);
        const array = takenFrom(e);
        const element = this.host.tables.typing.lower(this.host.typeAt(e)!);
        // An element that may be null can't say by being null that there was none.
        if (
          array !== undefined &&
          (element === "null" ||
            element === "void" ||
            this.host.tables.typing.isOption(element))
        ) {
          const at = this.address(array);
          const [lengthAt, length, none] = [
            this.host.temp(),
            this.host.temp(),
            this.host.temp(),
          ];
          const arrObjType = this.host.referent(this.host.valueType(array));
          if (soaElementClass(this.host.tables.typing, arrObjType) !== undefined) {
            this.host.emit(
              `${lengthAt} = getelementptr ${this.host.llvm(arrObjType)}, ptr ${at}, i32 0, i32 0, i32 1`,
            );
          } else {
            this.host.emit(
              `${lengthAt} = getelementptr ${ARRAY}, ptr ${at}, i32 0, i32 1`,
            );
          }
          this.host.emit(`${length} = load i64, ptr ${lengthAt}`);
          this.host.emit(`${none} = icmp eq i64 ${length}, 0`);
          new Lowering(this.host).panicIf(none, e.reason!, {
            start: e.start,
            end: e.end,
          });
          const fresh = this.host.fresh(e.expr);
          const v = this.host.value(e.expr, fresh);
          const [from, to] = [
            this.host.valueType(e.expr),
            this.host.typeAt(e)!,
          ];
          const out = this.host.convert(v, from, to);
          if (fresh) this.transfers().freeBlocks(v, from, to);
          return out;
        }
        // An optional interface parameter a call left out is only ever empty.
        if (this.host.valueType(e.expr) === "null") {
          this.host.value(e.expr, false);
          if (this.host.typeAt(e) === "void") return "zeroinitializer";
          new Lowering(this.host).panicIf(
            "true",
            e.reason ?? "called `Option::unwrap()` on a `None` value",
            { start: e.start, end: e.end },
          );
          return "undef";
        }
        // Through a reference, the Option it points to.
        const option = this.host.valueType(e.expr) as UnionType;
        const taken = this.host.fresh(e.expr);
        const v = this.host.value(e.expr, taken);
        // The checker's own unwraps, as of an iterator helper's count, say why they panic.
        const none: Type[] = ["null"];
        const holds4 = new Conversions(this.host).holds(v, option, none);
        new Lowering(this.host).panicIf(
          holds4,
          e.reason ?? "called `Option::unwrap()` on a `None` value",
          { start: e.start, end: e.end },
        );
        const get6 = this.host.typeAt(e)!;
        return this.narrowed(e.expr, v, option, get6);
      }
      case "ident": {
        // A top-level const: a scalar or string baked where it is read, an aggregate read through
        // a pointer to its global.
        const read = this.host.callOf(e);
        // A const comptime couldn't compute is read as a lazy one, its value lent as any name's is.
        // Whether a const is made then or while building may change from one build to the next,
        // so a function reading one is never taken from the last build; std's consts are fixed in
        // the compiler, so how each is made can't change.
        const constant =
          read !== undefined && this.host.bodyAt(read).comptime === "const";
        if (constant && this.host.bodyAt(read!).start < STD_BASE)
          this.host.ranComptime.add(this.host.current);
        if (
          read !== undefined &&
          ((this.host.bodyAt(read).name.startsWith("lazy ") &&
            this.host.bodyAt(read).comptime === undefined) ||
            this.host.runtimeConsts.has(read))
        ) {
          if (
            this.host.bodyAt(this.host.current).noPanic === true &&
            this.host.runtimeConsts.has(read)
          )
            this.mayPanic(read, e);
          if (
            this.host.bodyAt(this.host.current).signalSafe === true &&
            this.host.runtimeConsts.has(read)
          ) {
            const by = bodyWritten(this.host.bodyAt(this.host.current));
            const name = e.kind === "ident" ? e.name : "";
            this.host.deferred(
              catalogued("E0611", "ss.lazy", [by, name], e.start, e.end),
            );
          }
          const at = this.host.lazyRead(read, e);
          const get18 = this.host.typeAt(e)!;
          if (this.host.isRef(get18)) return at;
          const v = this.host.temp();
          this.host.emit(`${v} = load ${this.host.llvm(get18)}, ptr ${at}`);
          return v;
        }
        if (read !== undefined && constant) {
          const get17 = this.host.typeAt(e)!;
          const at = this.host.isRef(get17)
            ? this.host.startUpRead(read, e)
            : undefined;
          if (
            this.host.bodyAt(this.host.current).noPanic === true &&
            (this.host.startUpConsts.has(read) ||
              this.host.filledConsts.has(read))
          )
            this.mayPanic(read, e);
          if (at !== undefined) return at;
          // Made at start-up: read from its global, as a local is, the global keeping it.
          if (this.host.startUpConsts.has(read)) {
            const held = this.host.temp();
            const global = this.host.startUpRead(read, e);
            const shape = this.host.llvm(get17);
            this.host.emit(`${held} = load ${shape}, ptr ${global}`);
            return held;
          }
          try {
            let host = new ComptimeHost(this.host.tables);
            const baked = comptimeBody(host, read);
            const get7 = this.host.typeAt(e)!;
            return this.constants().bake(baked, get7);
          } catch (err) {
            this.host.deferred(err as CompileError);
            return "undef";
          }
        }
        // A nested function used as a value is its closure, made here.
        const built = this.host.tree().envOf(e.id);
        if (built !== undefined) {
          const froms: (LocalId | "this")[] = [...built.env];
          const inner = this.host.tables.arenas.instanceOf(built.of).id;
          const bodyId = this.host.tables.arenas.instanceOf(built.of).body;
          const fnId = this.host.temp();
          if (froms.length === 0) {
            const sym = this.host.fnIdentityGlobal(bodyId);
            this.host.emit(`${fnId} = ptrtoint ptr ${sym} to i64`);
          } else {
            this.host.emit(`${fnId} = call i64 @fsh_rt_fn_next_id()`);
          }
          return this.invocation().environment(inner, froms, fnId);
        }
        if (this.host.tables.cGlobalUses.has(e)) {
          const loaded = this.host.temp();
          const global = this.stdCalls().cGlobal(
            e.name,
            this.host.valueType(e),
          );
          const line = `${loaded} = load volatile ${this.host.llvm(this.host.valueType(e))}, ptr ${global}`;
          this.host.emit(line);
          return loaded;
        }
        if (this.host.tables.threadLocalUses.has(e)) {
          const loaded = this.host.temp();
          const global = this.host.threadLocalGlobal(e.name);
          const line = `${loaded} = load ${this.host.llvm(this.host.valueType(e))}, ptr ${global}`;
          this.host.emit(line);
          return loaded;
        }
        const exported = this.host.tables.jsExports.get(e);
        if (exported !== undefined) {
          const jsExport2 = this.jsValues().jsExport(exported, {
            start: e.start,
            end: e.end,
          });
          const get8 = this.host.typeAt(e)!;
          this.host.jsDeclared = exported.declared;
          const read = this.host.fromJs(
            jsExport2,
            get8,
            `'${exported.name}' from '${exported.module}' is`,
            { start: e.start, end: e.end },
          );
          this.host.jsDeclared = undefined;
          return read;
        }
        // `undefined` is the empty value, unless a variable takes the name.
        if (this.host.localAt(e) === undefined) return "zeroinitializer";
        const local = this.host.resolved(e);
        const t = this.host.temp();
        const part4 = this.host.loc(local).type;
        const line5 = `${t} = load ${this.host.llvm(part4)}, ptr ${this.host.slot(local)}`;
        this.host.emit(line5);
        if (this.host.tree().copiesOut(e.id)) {
          // The box, through a reference and out of a union holding it.
          let held = t;
          let type: Type = this.host.loc(local).type;
          if (this.host.isRef(type)) {
            const through = this.host.temp();
            this.host.emit(
              `${through} = load ${this.host.llvm(this.host.referent(type))}, ptr ${held}`,
            );
            [held, type] = [through, this.host.referent(type)];
          }
          const get9 = this.host.typeAt(e)!;
          if (
            this.host.kindOf(type) === "array" &&
            this.host.kindOf(get9) === "array"
          )
            return this.arrays().narrowedArray(
              held,
              type as ArrayType,
              get9 as ArrayType,
            );
          const union = this.host.recOf(type);
          if (union?.kind === "union")
            held = this.host.convert(
              held,
              type,
              union.members.find((t) => this.host.tables.typing.isPlainJs(t))!,
            );
          return this.jsValues().jsRead(held, get9);
        }
        // Where a check narrowed the variable, its value comes out of the union.
        const part3 = this.host.loc(local).type;
        const get10 = this.host.typeAt(e)!;
        return this.host.convert(t, part3, get10);
      }
      case "member": {
        const newTarget = this.host.tree().newTargetOf(e.id);
        if (typeof newTarget === "string") return this.host.text(newTarget);
        if (this.host.tables.maths.has(e))
          return floatConstant(MATH_CONSTANTS[e.name]!, "f64");
        if (this.host.tables.finishedReads.has(e)) {
          const [task, done, finished] = [
            this.host.value(e.object, false),
            this.host.temp(),
            this.host.temp(),
          ];
          this.host.emit(
            `${done} = call i32 @fsh_rt_task_finished(ptr ${task})`,
          );
          this.host.emit(`${finished} = icmp ne i32 ${done}, 0`);
          return finished;
        }
        const held = this.host.typed(e.object)
          ? this.host.tables.typing.lower(this.host.valueType(e.object))
          : undefined;
        if (
          e.name === "description" &&
          this.host.typed(e.object) &&
          this.host.referent(this.host.valueType(e.object)) === "symbol"
        ) {
          const emitDesc = (cg: Mut<H>): string => {
            let sym = cg.value(e.object, false);
            if (cg.isRef(cg.valueType(e.object))) {
              const at = sym;
              sym = cg.temp();
              cg.emit(`${sym} = load i64, ptr ${at}`);
            }
            const [raw, none, result] = [cg.temp(), cg.temp(), cg.temp()];
            cg.emit(`${raw} = call ptr @fsh_rt_symbol_description(i64 ${sym})`);
            cg.emit(`${none} = icmp eq ptr ${raw}, null`);
            const option = cg.tables.typing.unionType(["string", "null"]);
            const line = `${result} = select i1 ${none}, ${cg.llvm(option)} ${cg.convert("zeroinitializer", "null", option)}, ${cg.llvm(option)} ${cg.convert(raw, "string", option)}`;
            cg.emit(line);
            if (!cg.typed(e)) cg.pending.push({ v: result, type: option });
            return result;
          };
          return this.host.unwraps(e.object)
            ? this.transfers().link(e, e.object, emitDesc)!
            : emitDesc(this.host);
        }
        const pattern = this.host.recOf(held);
        if (pattern?.kind === "regex") {
          const t = pattern;
          const emitRegexMember = (cg: Mut<H>): string => {
            let raw: string;
            let rawType: Type;
            if (t.any === true) {
              const re = cg.value(e.object, false);
              if (e.name === "source" || e.name === "flags") {
                const [fieldPtr, strVal] = [cg.temp(), cg.temp()];
                cg.emit(
                  `${fieldPtr} = getelementptr i8, ptr ${re}, i64 ${e.name === "source" ? 8 : 16}`,
                );
                cg.emit(`${strVal} = load ptr, ptr ${fieldPtr}`);
                raw = strVal;
                rawType = "string";
              } else {
                const bit =
                  e.name === "hasIndices"
                    ? 512
                    : e.name === "global"
                      ? 32
                      : e.name === "ignoreCase"
                        ? 64
                        : e.name === "multiline"
                          ? 128
                          : e.name === "dotAll"
                            ? 256
                            : e.name === "unicode"
                              ? 2048
                              : e.name === "unicodeSets"
                                ? 1024
                                : 2;
                const [flagsPtr, bits, masked, yes] = [
                  cg.temp(),
                  cg.temp(),
                  cg.temp(),
                  cg.temp(),
                ];
                cg.emit(`${flagsPtr} = getelementptr i8, ptr ${re}, i64 32`);
                cg.emit(`${bits} = load i32, ptr ${flagsPtr}`);
                cg.emit(`${masked} = and i32 ${bits}, ${bit}`);
                cg.emit(`${yes} = icmp ne i32 ${masked}, 0`);
                raw = yes;
                rawType = "boolean";
              }
            } else if (e.name === "source") {
              raw = cg.text(t.source);
              rawType = "string";
            } else if (e.name === "flags") {
              raw = cg.text(
                [..."dgimsuvy"].filter((f) => t.flags.includes(f)).join(""),
              );
              rawType = "string";
            } else {
              raw = t.flags.includes(REGEX_FLAGS[e.name]!) ? "1" : "0";
              rawType = "boolean";
            }
            const dest = cg.typeAt(e);
            return dest !== undefined && dest !== rawType
              ? cg.convert(raw, rawType, dest)
              : raw;
          };
          return this.host.unwraps(e.object)
            ? this.transfers().link(e, e.object, emitRegexMember)!
            : emitRegexMember(this.host);
        }
        return this.host.unwraps(e.object)
          ? this.transfers().link(e, e.object, (cg) =>
              new Invocation(cg).member(e),
            )!
          : this.invocation().member(e);
      }
      // A closure's value is each variable it holds, and a pointer to each it borrows, or to `this`.
      case "arrow": {
        const inner = this.host.callOf(e)!;
        const list = [...this.host.inst(inner).captures!.values()];
        const fnBody = this.host.tables.fnValueBodies.get(e.id);
        const fnId = this.host.temp();
        if (fnBody !== undefined) {
          const sym = this.host.fnIdentityGlobal(fnBody);
          this.host.emit(`${fnId} = ptrtoint ptr ${sym} to i64`);
        } else {
          this.host.emit(`${fnId} = call i64 @fsh_rt_fn_next_id()`);
        }
        return this.invocation().environment(inner, list, fnId);
      }
      case "object": {
        const type = this.host.typeAt(e) as ObjectType;
        if (e.props.some((p) => p.kind === "spread"))
          return this.spreadObject(e, type);
        // Properties run in source order, then fill the fields in their sorted order.
        const values = this.transfers().delivered(
          (cg) =>
            new Map(
              e.props.map((p): [string, string] => {
                const [name, v] = new Evaluation(cg).property(p, type);
                return [
                  name,
                  new Transfers(cg).hand(
                    v,
                    cg.tables.typing.field(type, name)!.type,
                  ),
                ];
              }),
            ),
        );
        let result = "undef";
        let iAt4: usize = 0;
        const fields2 = this.host.tables.typing.rec(type).fields;
        for (const f of fields2) {
          const i = iAt4;
          iAt4++;
          const next = this.host.temp();
          this.host.emit(
            `${next} = insertvalue ${this.host.llvm(type)} ${result}, ${this.host.llvm(f.type)} ${values.get(f.name)!}, ${this.host.tables.typing.fieldSlot(type, i)}`,
          );
          result = next;
        }
        return result;
      }
      case "this": {
        const result = this.host.temp();
        const get18 = this.host.typeAt(e)!;
        const line9 = `${result} = load ${this.host.llvm(get18)}, ptr %this`;
        this.host.emit(line9);
        return result;
      }
      case "new": {
        if (this.host.tables.regexNews.has(e)) {
          const get11 = this.host.typeAt(e) as RegexType;
          return this.constants().regex(get11);
        }
        const made = this.host.tables.jsNews.get(e);
        if (made !== undefined) {
          const c = this.jsValues().jsExport(made, {
            start: e.start,
            end: e.end,
          });
          this.jsValues().jsCallable(c, made, "a class", {
            start: e.start,
            end: e.end,
          });
          const none: Expr[] = [];
          const [argv, box] = [
            this.jsValues().jsArgv(
              e.args !== undefined ? e.args : none,
              this.host.optionalAt(e),
              0,
            ),
            this.host.temp(),
          ];
          const line6 = `call ptr @fsh_rt_js_new(ptr ${c}, i64 ${e.args !== undefined ? e.args.length : 0}, ptr ${argv}, ptr ${this.host.panicAt({ start: e.start, end: e.end })})`;
          this.transfers().unwinding(line6, box);
          const get12 = this.host.typeAt(e)!;
          this.host.jsDeclared = made.declared;
          const read = this.host.fromJs(
            box,
            get12,
            `'new ${made.name}' from '${made.module}' gave`,
            { start: e.start, end: e.end },
          );
          this.host.jsDeclared = undefined;
          return read;
        }
        const get19 = this.host.typeAt(e);
        const newed = this.host.recOf(get19);
        if (newed?.kind === "interior") {
          const get13 = this.host.typeAt(e) as InteriorType;
          return this.cells().interiorNew(e, get13);
        }
        if (newed?.kind === "block") {
          const get14 = this.host.typeAt(e) as BlockType;
          return this.cells().blockNew(e, get14);
        }
        if (newed?.kind === "map") {
          const get15 = this.host.typeAt(e) as MapType;
          return this.cells().mapNew(
            get15,
            e.args !== undefined && e.args.length > 0 ? e.args[0] : undefined,
          );
        }
        if (newed?.kind === "shared") {
          const get16 = this.host.typeAt(e) as SharedType;
          return this.dynamic().sharedNew(e, get16);
        }
        // A Rust type's constructor gives the handle to the value it boxed.
        if (this.host.bodyAt(this.host.callOf(e)!).rust !== undefined) {
          const none: Expr[] = [];
          const argValues2 = this.stdCalls().argValues(
            e.args !== undefined ? e.args : none,
            this.host.callOf(e)!,
          );
          return this.transfers().invoke(
            this.host.callOf(e)!,
            undefined,
            argValues2,
            exprKey(e),
          )!;
        }
        // The constructor fills in a slot, which then holds the new instance. The slot starts
        // empty, so a field's first assignment has nothing to drop.
        const type = this.host.typeAt(e) as ClassType;
        const instance = this.host.allocaOf(type);
        // A panic in the constructor drops the fields it has set. One that throws has set none.
        const none: Expr[] = [];
        const argValues3 = this.stdCalls().argValues(
          e.args !== undefined ? e.args : none,
          this.host.callOf(e)!,
          (e.args !== undefined ? e.args : none).length,
          true,
        );
        const lends = this.host.lentMarks.splice(0);
        // Not before the arguments: a loop in one may stop the task, which loses the slot.
        this.host.emit(
          `store ${this.host.llvm(type)} zeroinitializer, ptr ${instance}`,
        );
        const part5 = new Hooks<H>(undefined, move (cg: Mut<H>) => {
          const unstash2 = new Futures(cg).unstash(instance, type);
          cg.dispose(unstash2, type);
        });
        this.transfers().invoke(
          this.host.callOf(e)!,
          instance,
          argValues3,
          exprKey(e),
          part5,
          undefined,
          lends,
        );
        // Only an instance whose constructor returned is one its disposer may run for.
        const live = this.host.liveAt(type);
        if (live !== undefined) {
          const marker = this.host.temp();
          this.host.emit(
            `${marker} = getelementptr ${this.host.llvm(type)}, ptr ${instance}, i32 0, ${live.map((i) => `i32 ${i}`).join(", ")}`,
          );
          this.host.emit(`store i1 true, ptr ${marker}`);
        }
        const result = this.host.temp();
        this.host.emit(
          `${result} = load ${this.host.llvm(type)}, ptr ${instance}`,
        );
        return result;
      }
      case "call": {
        const folded = this.folded(e);
        if (folded !== undefined) return folded;
        const result = this.transfers().call(e);
        if (result === undefined && this.host.typeAt(e) === "void")
          return "zeroinitializer";
        if (result === undefined || result === "") {
          assert(false, "internal error: void call used as a value");
          return "undef";
        }
        if (this.host.tree().predicateOf(e.id) !== undefined)
          this.stdCalls().predicateCheck(e, result);
        return result;
      }
      case "unary": {
        if (e.op === "await")
          return this.statements().awaitFuture(e) ?? "zeroinitializer";
        if (e.op === "delete") {
          return this.arrays().fixing(e.operand, false, (cg) => {
            const target = bare(e.operand);
            const targetType = cg.typeAt(target)!;
            const empty = cg.convert("zeroinitializer", "null", targetType);
            cg.store(target, empty, exprKey(e));
            return "true";
          });
        }
        const type = this.host.typeAt(e)!;
        // A negative literal is a constant, which may be the type's minimum.
        if (
          e.op === "-" &&
          (e.operand.kind === "int" || e.operand.kind === "float")
        ) {
          const written = e.operand.value;
          return isFloat(type)
            ? floatConstant(
                -(typeof written === "number" ? written : toFloat(written)),
                type,
              )
            : typeof written === "number"
              ? String(-written)
              : String(-written);
        }
        const operand = this.host.value(e.operand, false);
        if (e.op === "+") return operand;
        if (this.host.tables.typing.simd(type) !== undefined)
          return this.numbers().simdUnary(e.op, operand, type);
        if (type === "bigint") {
          const result = this.host.temp();
          this.host.emit(
            `${result} = call ptr @fsh_rt_big_${e.op === "-" ? "neg" : "not"}(ptr ${operand})`,
          );
          return result;
        }
        if (e.op === "-" && isFloat(type)) {
          const result = this.host.temp();
          this.host.emit(`${result} = fneg ${this.host.llvm(type)} ${operand}`);
          return result;
        }
        if (e.op === "-")
          return new Lowering(this.host).arithmetic(
            "-",
            "0",
            operand,
            { start: e.start, end: e.end },
            type as Integer,
            "negate",
          );
        const result = this.host.temp();
        this.host.emit(
          `${result} = xor ${this.host.llvm(type)} ${operand}, ${e.op === "~" ? "-1" : "true"}`,
        );
        return result;
      }
      case "assign":
        if (e.op === "??=" && this.invocation().isDictAssign(e))
          return this.invocation().nullishAssign(e, false);
        return this.arrays().fixing(e.target, e.op !== "=", (cg) =>
          e.op === "??="
            ? new Invocation(cg).nullishAssign(e, false)
            : new Invocation(cg).assign(e),
        );
      case "yield":
        return this.statements().yielded(e, true);
      case "match":
        return this.statements().lowerMatch(e, true)!;
      case "matchesPattern":
        return this.statements().lowerMatches(e);
      case "unsafe":
        return this.host.value(e.expr, true);
      case "pipe":
        return this.statements().lowerPipe(e, true)!;
      case "update": {
        const operand = bare(e.operand);
        // A handle's property is read from JS and the new value written back.
        if (
          operand.kind === "member" &&
          this.host.tables.jsMembers.has(operand)
        ) {
          const [handle, old] = this.invocation().jsRead(operand);
          const type = this.host.typeAt(e)!;
          const one =
            type === "bigint"
              ? new Constants(this.host).bigConstant(1n)
              : isFloat(type)
                ? floatConstant(1, type)
                : "1";
          const result = this.numbers().numeric(
            e.op === "++" ? "+" : "-",
            old,
            one,
            { start: e.start, end: e.end },
            type,
          );
          if (this.host.needsDrop(type))
            this.host.pending.push({ v: result, type });
          this.invocation().jsWrite(handle, operand, result, type, {
            start: e.start,
            end: e.end,
          });
          return e.prefix ? result : old;
        }
        return this.arrays().fixing(e.operand, true, (cg) => {
          const old = cg.value(e.operand, false);
          const type = cg.typeAt(e)!;
          if (type === "bigint") {
            const bigConstant2 = new Constants(cg).bigConstant(1n);
            const result = new Numbers(cg).bigOperate(
              e.op === "++" ? "+" : "-",
              old,
              bigConstant2,
              { start: e.start, end: e.end },
            );
            if (e.prefix) return cg.store(e.operand, result, exprKey(e));
            // The old value outlives the store that releases the place's hold on it.
            const kept = cg.copied(old, type);
            cg.pending.push({ v: kept, type });
            cg.store(e.operand, result, exprKey(e));
            return kept;
          }
          const result = new Numbers(cg).numeric(
            e.op === "++" ? "+" : "-",
            old,
            isFloat(type) ? floatConstant(1, type) : "1",
            { start: e.start, end: e.end },
            type,
          );
          cg.store(e.operand, result, exprKey(e));
          return e.prefix ? result : old;
        });
      }
      case "conditional": {
        const cond = this.host.value(e.cond, false);
        const get20 = this.host.typeAt(e)!;
        const lent = this.host.tables.typing.holdsRef(get20);
        if (!this.host.typed(e.then) || !this.host.typed(e.else)) {
          const live: Ref<Expr> = this.host.typed(e.then) ? e.then : e.else;
          const mark = this.host.pending.length;
          const v = this.host.needsDrop(get20)
            ? this.transfers().owned(live)
            : this.host.value(live, false);
          if (!lent) this.transfers().settle(mark);
          return v;
        }
        let kept: { slot: string; type: Type }[] = [];
        // Each side gives a value of its own when the result owns memory.
        const side = (cg: Mut<H>, x: Ref<Expr>) => {
          const mark = cg.pending.length;
          const get21 = cg.typeAt(e);
          const v = cg.needsDrop(get21)
            ? new Transfers(cg).owned(x)
            : cg.value(x, false);
          // A side lent out of the conditional lends what it made, which lasts the statement.
          if (lent) new Transfers(cg).hoistPending(mark, kept);
          else new Transfers(cg).settle(mark);
          return v;
        };
        const [then, otherwise, end] = [
          this.host.label(),
          this.host.label(),
          this.host.label(),
        ];
        this.numbers().branchOn(e.cond, cond, then, otherwise);
        this.host.startBlock(then);
        const a = side(this.host, e.then);
        const thenEnd = this.host.block;
        this.host.emit(`br label %${end}`);
        this.host.startBlock(otherwise);
        const b = side(this.host, e.else);
        const otherwiseEnd = this.host.block;
        this.host.emit(`br label %${end}`);
        this.host.startBlock(end);
        const result = this.host.temp();
        const get22 = this.host.typeAt(e)!;
        const line10 = `${result} = phi ${this.host.llvm(get22)} [ ${a}, %${thenEnd} ], [ ${b}, %${otherwiseEnd} ]`;
        this.host.emit(line10);
        // Only the side that ran filled its slot; the other's reads as nothing to drop. Each is
        // dropped from its slot when the statement ends, as the result may lend the slot itself.
        this.transfers().repushPending(kept);
        return result;
      }
      case "binary": {
        const newTarget = this.host.tree().newTargetOf(e.id);
        if (typeof newTarget === "boolean") return newTarget ? "1" : "0";
        if (this.host.tables.presenceTests.has(e))
          return this.dynamic().presence(e);
        const weakTest = this.host.tables.weakTests.get(e.id);
        if (weakTest !== undefined) {
          const out = this.host.temp();
          const sym = this.host.symbol(weakTest.instance);
          this.host.emit(
            `${out} = icmp ${weakTest.when ? "ne" : "eq"} ptr ${sym}, null`,
          );
          return out;
        }
        if (e.op === "&&" || e.op === "||") {
          const operand6 = this.host.value(e.left, false);
          if (this.host.tree().isUnrun(e.right.id)) return operand6;
          return this.invocation().logical(
            e.op,
            operand6,
            (cg) => cg.value(e.right, false),
            { start: e.left.start, end: e.left.end },
          );
        }
        if (e.op === "??") {
          const lowered = this.host.tables.typing.lower(
            this.host.valueType(e.left),
          );
          // One that can only be absent, as a type parameter standing for `void` leaves it.
          if (lowered === "null" || lowered === "void") {
            this.host.value(e.left, false);
            return this.host.needsDrop(this.host.typeAt(e)!)
              ? this.transfers().owned(e.right)
              : this.host.value(e.right, false);
          }
          if (!this.host.tables.typing.isOption(lowered))
            return this.transfers().owned(e.left);
        }
        if (e.op === "??") return this.orElse(e);
        if (e.op === "+" && this.host.typeAt(e) === "string") {
          const operand7 = this.transfers().operandBefore(e.left, e.right);
          const written2 = this.written(operand7, this.host.valueType(e.left));
          const operand8 = this.host.value(e.right, false);
          const written3 = this.written(operand8, this.host.valueType(e.right));
          return this.concat(written2, written3);
        }
        // Some operands, as `in`'s key, have no type of their own.
        const vectorType =
          this.host.coercionAt(e.left) ?? this.host.typeAt(e.left);
        if (
          vectorType !== undefined &&
          this.host.tables.typing.simd(vectorType) !== undefined
        ) {
          const a = this.transfers().operandBefore(e.left, e.right);
          const b = this.host.value(e.right, false);
          return this.numbers().simdBinary(e.op, a, b, vectorType!);
        }
        const empty = this.host.tree().jsEmptyTestOf(e.id);
        if (empty !== undefined) {
          const [found, same] = [this.host.temp(), this.host.temp()];
          let box = this.host.value(empty[0], false);
          if (this.host.isRef(this.host.valueType(empty[0]))) {
            const loaded = this.host.temp();
            this.host.emit(`${loaded} = load ptr, ptr ${box}`);
            box = loaded;
          }
          const line7 = `${found} = call i32 @fsh_rt_js_typeof(ptr ${box}, ptr ${this.host.text(empty[1])})`;
          this.host.emit(line7);
          this.host.emit(
            `${same} = icmp ${e.op === "===" ? "ne" : "eq"} i32 ${found}, 0`,
          );
          return same;
        }
        const first = (cg: Mut<H>, x: Ref<Expr>) =>
          x.id === e.left.id
            ? new Transfers(cg).operandBefore(x, e.right)
            : cg.value(x, false);
        const tested = new Conversions(this.host).test(e, true);
        if (tested !== undefined && tested !== "") return tested;
        const condition = COMPARISON.get(e.op);
        const [a, b] = [
          first(this.host, e.left),
          this.host.value(e.right, false),
        ];
        this.host.floats = floatEquality(this.host.tables, e);
        const same = this.glueCode().compareOperands(e, condition, a, b);
        this.host.floats = "eq";
        return same;
      }
      // A quote is made only while compiling; one reached when the program runs panics.
      case "tagged": {
        const panicPlace = this.host.where({ start: e.start, end: e.end });
        const line8 = `call void @fsh_rt_panic(ptr ${this.host.cString(`panicked at ${panicPlace}:\na quote builds syntax while compiling, so it can't run in the program\n`)})`;
        this.transfers().unwinding(line8);
        this.host.emit("unreachable");
        const label3 = this.host.label();
        this.host.startBlock(label3);
        return "undef";
      }
      default:
        assert(false, `internal error: no lowering for ${e.kind}`);
        return "undef";
    }
  }

  // A property's name and value.
  // A shorthand's variable may be narrowed, or an enum member the field widens, so its value
  // is converted to the field's type.
  // An object literal with spreads, built in order: each part's fields go in as it runs, a named
  // source cloned then and there, before a later part could change or move it, and a source made
  // for the literal taken apart. A field a later part replaces isn't cloned, since its type may be
  // one that is only moved, and is dropped when it was made for the literal; until the object is
  // made, every value gathered is dropped if a later part panics. A spread gives an instance's
  // public fields only.
  spreadObject(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "object" }>>,
    type: ObjectType,
  ): string {
    let got = new Map<string, { v: string; type: Type }>();
    const put = (
      cg: Mut<H>,
      fields: Mut<Map<string, { v: string; type: Type }>>,
      name: string,
      v: string,
      t: Type,
    ) => {
      const old = fields.get(name);
      if (old !== undefined) {
        new Transfers(cg).unpend(old.v, old.type);
        cg.dispose(old.v, old.type);
      }
      cg.pending.push({ v, type: t });
      fields.set(name, { v, type: t });
    };
    // Track the index of the last unconditional provider of each field so earlier spreads can
    // skip dead copies. An optional field in a later spread does not unconditionally replace an
    // earlier value, because it preserves the earlier value when empty.
    let lastRequired = new Map<string, usize>();
    for (let pi: usize = 0; pi < e.props.length; pi++) {
      const p: Ref<ObjectProp> = e.props[pi]!;
      if (p.kind === "spread") {
        const spelled =
          this.host.tree().spelledOf(p.value.id) ?? this.host.typeAt(p.value)!;
        const source = this.spreadSource(p.value);
        for (const f of this.spreadFields(source)) {
          if ((f.access ?? "public") !== "public") continue;
          if (!this.host.tables.typing.isOptionalField(spelled, f.name))
            lastRequired.set(f.name, pi);
        }
      } else if (p.kind === "shorthand") lastRequired.set(p.name, pi);
      else if (p.kind === "property" && typeof p.key === "string")
        lastRequired.set(p.key, pi);
    }
    for (let pi: usize = 0; pi < e.props.length; pi++) {
      const p: Ref<ObjectProp> = e.props[pi]!;
      if (p.kind === "property") {
        const owned2 = this.transfers().owned(p.value);
        const valueType2 = this.host.valueType(p.value);
        const key = typeof p.key === "string" ? p.key : "";
        put(this.host, got, key, owned2, valueType2);
        continue;
      }
      if (p.kind === "shorthand") {
        if (lastRequired.get(p.name) === pi) {
          const [, v] = this.property(p, type);
          const to = this.host.tables.typing.field(type, p.name)!.type;
          put(this.host, got, p.name, v, to);
        } else {
          const local = this.host.resolved(p);
          const shorthand2 = this.shorthand(p, local);
          const part2 = this.host.loc(local).type;
          put(this.host, got, p.name, shorthand2, part2);
        }
        continue;
      }
      if (p.kind !== "spread") {
        assert(false, "internal error: unchecked property");
        continue;
      }
      const held = this.host.typeAt(p.value)!;
      const spelled = this.host.tree().spelledOf(p.value.id) ?? held;
      const source = this.spreadSource(p.value);
      const taken = this.host.fresh(p.value);
      let whole = taken
        ? this.transfers().owned(p.value)
        : this.host.value(p.value, false);
      if (this.host.isRef(held)) {
        const read = this.host.temp();
        this.host.emit(
          `${read} = load ${this.host.llvm(source)}, ptr ${whole}`,
        );
        whole = read;
      }
      const isCUnion =
        this.host.tables.typing.kindOf(source) === "class" &&
        this.host.tables.typing.rec(source as ClassType).cUnion === true;
      let unionSlot: string | undefined = undefined;
      if (isCUnion) {
        unionSlot = this.host.allocaOf(source);
        this.host.emit(
          `store ${this.host.llvm(source)} ${whole}, ptr ${unionSlot}`,
        );
      }
      for (const f of this.spreadFields(source)) {
        const dead = lastRequired.has(f.name) && lastRequired.get(f.name)! > pi;
        if (!taken && dead) continue;
        const v = this.host.temp();
        if (unionSlot !== undefined) {
          this.host.emit(
            `${v} = load ${this.host.llvm(f.type)}, ptr ${unionSlot}`,
          );
        } else {
          this.host.emit(
            `${v} = extractvalue ${this.host.llvm(source)} ${whole}, ${this.host.tables.typing.fieldPath(source, f.name).join(", ")}`,
          );
        }
        const shown =
          this.host.tables.typing.kindOf(source) !== "class" ||
          (f.access ?? "public") === "public";
        if (!shown || dead) {
          if (taken) this.host.dispose(v, f.type);
          continue;
        }
        const isOpt = this.host.tables.typing.isOptionalField(spelled, f.name);
        const old = got.get(f.name);
        if (old !== undefined && isOpt) {
          if (f.type === "null") continue;
          if (this.host.tables.typing.isOption(f.type)) {
            const option = f.type as UnionType;
            const present = this.host.tables.typing.withoutNull(option);
            const mergedType = this.host.tables.typing.unionType([
              old.type,
              present,
            ]);
            this.transfers().unpend(old.v, old.type);
            const [some, none, end] = [
              this.host.label(),
              this.host.label(),
              this.host.label(),
            ];
            const isNull = new Conversions(this.host).holds(v, option, [
              "null",
            ]);
            this.host.emit(`br i1 ${isNull}, label %${none}, label %${some}`);
            this.host.startBlock(some);
            this.host.dispose(old.v, old.type);
            const inner = this.host.convert(v, option, present);
            let fromSome: string;
            if (taken) {
              this.transfers().freeBlocks(v, option, present);
              fromSome = this.host.convert(inner, present, mergedType);
            } else {
              const copiedInner = this.host.copied(inner, present);
              fromSome = this.host.convert(copiedInner, present, mergedType);
            }
            const someEnd = this.host.block;
            this.host.emit(`br label %${end}`);
            this.host.startBlock(none);
            const fromNone = this.host.convert(old.v, old.type, mergedType);
            const noneEnd = this.host.block;
            this.host.emit(`br label %${end}`);
            this.host.startBlock(end);
            const merged = this.host.temp();
            this.host.emit(
              `${merged} = phi ${this.host.llvm(mergedType)} [ ${fromSome}, %${someEnd} ], [ ${fromNone}, %${noneEnd} ]`,
            );
            this.host.pending.push({ v: merged, type: mergedType });
            got.set(f.name, { v: merged, type: mergedType });
            continue;
          }
        }
        const chosen = taken ? v : this.host.copied(v, f.type);
        put(this.host, got, f.name, chosen, f.type);
      }
    }
    let result = "undef";
    let iAt: usize = 0;
    const fields2 = this.host.tables.typing.rec(type).fields;
    for (const f of fields2) {
      const i = iAt;
      iAt++;
      const part = got.get(f.name)!;
      const next = this.host.temp();
      const line = `${next} = insertvalue ${this.host.llvm(type)} ${result}, ${this.host.llvm(f.type)} ${this.host.convert(part.v, part.type, f.type)}, ${this.host.tables.typing.fieldSlot(type, i)}`;
      this.host.emit(line);
      result = next;
    }
    for (const made of got.values()) this.transfers().unpend(made.v, made.type);
    return result;
  }

  // A spread's own type in this instance, its fields laid out as this instance has them.
  private spreadSource(
    this: Mut<this>,
    value: Ref<Expr>,
  ): ObjectType | ClassType {
    return this.host.tables.typing.lower(
      this.host.referent(this.host.typeAt(value)!),
    ) as ObjectType | ClassType;
  }

  private spreadFields(
    this: Mut<this>,
    source: ObjectType | ClassType,
  ): Field[] {
    return this.host.tables.typing.kindOf(source) === "class"
      ? this.host.tables.typing.allFields(source as ClassType)
      : this.host.tables.typing.rec(source).fields;
  }

  property(
    this: Mut<this>,
    p: Ref<ObjectProp>,
    object: ObjectType,
  ): [string, string] {
    if (p.kind === "property")
      return [
        typeof p.key === "string" ? p.key.slice(0) : "",
        this.transfers().owned(p.value),
      ];
    assert(p.kind === "shorthand", "internal error: unchecked property");
    const local = this.host.resolved(p);
    const to = this.host.tables.typing.field(
      object,
      p.kind === "shorthand" ? p.name : "",
    )!.type;
    const held = this.host.loc(local).type;
    // A shorthand lent to a reference field points at its variable.
    if (this.host.isRef(to) && !this.host.isRef(held))
      return [p.name, this.host.slot(local)];
    const part3 = this.host.loc(local).type;
    if (
      !this.transfers().rebuilds(part3, to) &&
      (this.host.moveOnly(part3) ||
        (this.host.tree().consumes(p.id) &&
          this.transfers().keepsAll(part3, to)))
    ) {
      const shorthand2 = this.shorthand(p, local);
      const part = this.host.loc(local).type;
      return [
        p.name,
        !this.host.isRef(to) && this.transfers().givesUpBlocks(part, to)
          ? this.transfers().outOfBlocks(shorthand2, part, to, {
              start: p.start,
              end: p.end,
            })
          : this.host.convert(shorthand2, part, to),
      ];
    }
    const result = this.host.temp();
    const part4 = this.host.loc(local).type;
    const line = `${result} = load ${this.host.llvm(part4)}, ptr ${this.host.slot(local)}`;
    this.host.emit(line);
    const part2 = this.host.loc(local).type;
    return [p.name, this.transfers().copiedAs(result, part2, to)];
  }

  // A shorthand property's value: its variable's, moved out of it where the property written out
  // would move it, which a value that can't be copied needs, and otherwise copied.
  shorthand(
    this: Mut<this>,
    p: Ref<Extract<ObjectProp, { kind: "shorthand" }>>,
    local: LocalId,
  ): string {
    const read = this.host.temp();
    const part2 = this.host.loc(local).type;
    const line = `${read} = load ${this.host.llvm(part2)}, ptr ${this.host.slot(local)}`;
    this.host.emit(line);
    const part3 = this.host.loc(local).type;
    if (!this.host.tree().consumes(p.id)) {
      if (this.host.moveOnly(part3))
        assert(
          false,
          "internal error: a Rust value in a shorthand property isn't moved",
        );
      return this.host.copied(read, part3);
    }
    const part4 = this.host.loc(local).type;
    const line2 = `store ${this.host.llvm(part4)} zeroinitializer, ptr ${this.host.slot(local)}`;
    this.host.emit(line2);
    return read;
  }

  // Writes a value to a place, giving the assignment's value: what was written, or, for a setter,
  // which keeps what it is given, a copy of its own released when the statement ends. `at` is the
  // assignment or update, where a setter that throws raises its error.
  store(
    this: Mut<this>,
    targetGiven: Ref<Expr>,
    result: string,
    at?: Expr,
  ): string {
    const target = bare(targetGiven);
    if (
      target.kind === "member" &&
      isDyn(
        this.host.tables.typing,
        this.host.referent(this.host.valueType(target.object)),
      )
    ) {
      this.dynamic().dynSet(target, result);
      return result;
    }
    if (target.kind === "ident" && this.host.tables.cGlobalUses.has(target)) {
      const type = this.host.typeAt(target)!;
      const global = this.stdCalls().cGlobal(target.name, type);
      const line = `store volatile ${this.host.llvm(type)} ${result}, ptr ${global}`;
      this.host.emit(line);
      return result;
    }
    if (
      target.kind === "ident" &&
      this.host.tables.threadLocalUses.has(target)
    ) {
      const type = this.host.typeAt(target)!;
      const global = this.host.threadLocalGlobal(target.name);
      const line = `store ${this.host.llvm(type)} ${result}, ptr ${global}`;
      this.host.emit(line);
      return result;
    }
    const setter = this.host.setterOf(target);
    if (setter !== undefined && target.kind === "member") {
      const type = this.host.typeAt(target)!;
      // A Rust value goes to the setter alone: the checker refuses such an assignment's value.
      if (this.host.moveOnly(type)) {
        const held = this.holding(result, type);
        const thisPointer2 = this.invocation().thisPointer(
          setter,
          target.object,
        );
        this.letGo(result, held);
        this.transfers().invoke(
          setter,
          thisPointer2,
          [`${this.host.llvm(type)} ${result}`],
          at,
        );
        return result;
      }
      const held2 = this.holding(result, type);
      const kept = this.host.copied(result, type);
      if (this.host.needsDrop(type)) this.host.pending.push({ v: kept, type });
      const thisPointer3 = this.invocation().thisPointer(setter, target.object);
      this.letGo(result, held2);
      this.transfers().invoke(
        setter,
        thisPointer3,
        [`${this.host.llvm(type)} ${result}`],
        at,
      );
      return kept;
    }
    // A whole value written through a mutable reference goes where it points.
    const type = this.host.typeAt(target)!;
    if (this.host.isRef(type) && this.host.coerced(target)) {
      // Through the reference as stored, unless an update keeps the member it was narrowed to.
      const whole =
        target.kind === "ident" &&
        type === this.host.loc(this.host.resolved(target)).type;
      const held3 = this.holding(result, this.host.referent(type));
      const pointer = whole ? this.host.temp() : this.host.evaluate(target);
      if (whole) {
        const line = `${pointer} = load ptr, ptr ${this.host.slot(this.host.resolved(target))}`;
        this.host.emit(line);
      }
      this.letGo(result, held3);
      this.replace(pointer, this.host.referent(type), result);
      return result;
    }
    // A narrowed target the caller's value never holds is only reached in dead code.
    if (this.host.places().neverHeld(target)) {
      const nowhere = this.host.alloca(this.host.llvm(type));
      this.host.emit(`store ${this.host.llvm(type)} ${result}, ptr ${nowhere}`);
      return result;
    }
    // An element or a field kept in a recursive type's block takes the value into a new block.
    if (target.kind === "index") {
      const objType = this.host.referent(this.host.valueType(target.object));
      if (this.arrays().isHalf(objType)) {
        const heldHalf = this.holding(result, type);
        const addressHalf = this.arrays().element(target);
        this.letGo(result, heldHalf);
        this.arrays().storeHalf(result, addressHalf);
        return result;
      }
      const soa = soaElementClass(this.host.tables.typing, objType);
      if (soa !== undefined) {
        const heldSoa = this.holding(result, type);
        const soaArrType = objType as ArrayType;
        const soaTy = this.host.llvm(soaArrType);
        let index = this.host.fixed.get(target.index);
        if (index === undefined) index = this.host.value(target.index, false);
        const arrVal = this.host.value(target.object, false);
        const length = this.host.temp();
        this.host.emit(`${length} = extractvalue ${soaTy} ${arrVal}, 0, 1`);
        if (!this.host.proven.has(target.id))
          this.host.bounds(
            length,
            index,
            { start: target.start, end: target.end },
            (this.host.tables.restStarts.get(target.object) ?? 0) as i64,
          );
        this.letGo(result, heldSoa);
        const clsLlvm = this.host.llvm(soa);
        const fields = soaFields(this.host.tables.typing, soa);
        for (let k: usize = 0; k < fields.length; k++) {
          const f: Ref<Field> = fields[k]!;
          const fLlvm = this.host.llvm(f.type);
          const path = this.host.tables.typing
            .fieldPath(soa, f.name)
            .join(", ");
          const [fv, data, slot] = [
            this.host.temp(),
            this.host.temp(),
            this.host.temp(),
          ];
          this.host.emit(`${fv} = extractvalue ${clsLlvm} ${result}, ${path}`);
          this.host.emit(`${data} = extractvalue ${soaTy} ${arrVal}, ${k}, 0`);
          this.host.emit(
            `${slot} = getelementptr ${fLlvm}, ptr ${data}, i64 ${index}`,
          );
          this.replace(slot, f.type, fv);
        }
        return result;
      }
    }
    const place = this.transfers().placeType(target);
    const held4 = this.holding(result, type);
    const address2 = this.address(target);
    this.letGo(result, held4);
    // A place may hold a number as another kind, so one written there goes in with its tag.
    const chosen =
      place !== type &&
      (this.host.boxes(type, place) ||
        this.host.tables.typing.isUnknown(place) ||
        this.host.tables.typing.readsNumber(place, type))
        ? this.host.convert(result, type, place)
        : result;
    this.replace(address2, place, chosen);
    return result;
  }

  // Keeps a value being assigned pending while its target's path runs, which may panic. Gives
  // whether it waits, for `letGo`.
  holding(this: Mut<this>, v: string, type: Type): boolean {
    if (!this.host.needsDrop(type)) return false;
    this.host.pending.push({ v, type });
    return true;
  }

  // Takes a value `holding` kept pending off again, once nothing before its write can panic.
  letGo(this: Mut<this>, v: string, held: boolean): void {
    if (!held) return;
    let at = this.host.pending.length;
    while (at > 0 && this.host.pending[at - 1]!.v !== v) at--;
    assert(
      at > 0,
      `internal error: '${v}', held for an assignment, left pending before its write`,
    );
    this.host.pending.splice((at - 1) as i64, 1);
  }

  // Writes a value into a place, dropping the one it held.
  replace(this: Mut<this>, at: string, type: Type, v: string) {
    const old = this.host.temp();
    if (this.host.needsDrop(type))
      this.host.emit(`${old} = load ${this.host.llvm(type)}, ptr ${at}`);
    this.host.emit(`store ${this.host.llvm(type)} ${v}, ptr ${at}`);
    if (this.host.needsDrop(type)) this.host.dispose(old, type);
  }

  // Where a number read out of an `unknown`, or a union holding another kind, is lent to be changed:
  // in its payload, once it is held there as the kind it is read as. Undefined when `given` is no
  // such place.
  unknownNumber(this: Mut<this>, given: Ref<Expr>): string | undefined {
    const e = this.host.places().seenThrough(given);
    if (
      !this.host.places().unknownNumber(e) &&
      (e.kind !== "member" ||
        this.host.tree().narrowedFieldOf(e.id) === undefined ||
        !this.lendable(e.object, true))
    )
      return undefined;
    const whole = this.transfers().placeType(e);
    const kind = this.host.typeAt(e)!;
    if (
      !this.host.tables.typing.isUnknown(whole) &&
      !this.host.tables.typing.readsNumber(whole, kind)
    )
      return undefined;
    const at = this.address(e);
    const held = this.host.temp();
    this.host.emit(`${held} = load ${this.host.llvm(whole)}, ptr ${at}`);
    const read = this.host.convert(held, whole, kind);
    const made = this.host.convert(read, kind, whole);
    this.host.emit(`store ${this.host.llvm(whole)} ${made}, ptr ${at}`);
    return this.narrowedPlace(at, whole, kind);
  }

  // Where a value of `want` lives inside a place holding a `whole`: a union narrowed to one
  // member keeps it in place as its payload, and one narrowed into a member that holds itself
  // keeps it in that member's block.
  narrowedPlace(this: Mut<this>, at: string, whole: Type, want: Type): string {
    if (whole === want || typeof whole === "string") return at;
    const r = this.host.tables.typing.rec(whole);
    if (r.kind === "recursive") {
      const block = this.host.temp();
      this.host.emit(`${block} = load ptr, ptr ${at}`);
      return this.narrowedPlace(block, r.of, want);
    }
    if (r.kind !== "union") return at;
    let payload = at;
    if (nullPointerMember(this.host.tables.typing, whole) === undefined) {
      payload = this.host.temp();
      this.host.emit(
        `${payload} = getelementptr ${this.host.llvm(whole)}, ptr ${at}, i32 0, i32 1`,
      );
    }
    if (r.members.includes(want)) return payload;
    for (const m of r.members)
      if (this.host.kindOf(m) !== "recursive" && this.laidAlike(m, want))
        return payload;
    const holder = this.blockHolding(r.members, want);
    return holder !== undefined
      ? this.narrowedPlace(payload, holder, want)
      : payload;
  }

  // The member of a union keeping a `want` in its block rather than in the payload.
  blockHolding(
    this: Mut<this>,
    members: Ref<Type[]>,
    want: Type,
  ): Type | undefined {
    // A member holding itself keeps its value in a block, which a field of a class points to.
    const holder = members.find((m) => {
      const block = this.host.recOf(m);
      if (block?.kind !== "recursive") return false;
      const of = this.host.recOf(block.of);
      return (
        block.of === want ||
        (of?.kind === "union" &&
          of.members.some((m) => this.host.tables.typing.unboxed(m) === want))
      );
    });
    if (holder !== undefined) return holder;
    // A narrowed read is typed by records lowered afresh, laid out as the block, or a member of
    // the union in it, is and not the same records: the value is in that block all the same, not
    // in the payload, which holds the pointer to it.
    for (const m of members) {
      const block = this.host.recOf(m);
      if (block?.kind !== "recursive") continue;
      if (this.laidAlike(block.of, want)) return m;
      for (const h of membersOf(this.host.tables.typing, block.of))
        if (this.laidAlike(this.host.tables.typing.unboxed(h), want)) return m;
    }
    return undefined;
  }

  private laidAlike(this: Mut<this>, a: Type, b: Type): boolean {
    return new Conversions(this.host).laidAlike(a, b);
  }

  // Whether a place holding a `whole` keeps a `want` as one of its members, where
  // `narrowedPlace` finds it.
  holdsMember(this: Mut<this>, whole: Type, want: Type): boolean {
    const r = this.host.recOf(whole);
    if (r?.kind === "recursive") return this.holdsMember(r.of, want);
    if (r?.kind !== "union" || this.host.kindOf(want) === "union") return false;
    return (
      r.members.includes(want) ||
      this.blockHolding(r.members, want) !== undefined
    );
  }

  // The type a field every member of a union holds is stored as, when each member is an object
  // or an instance keeping it in the payload as the same type: then whichever member the union
  // holds, the field has a place there.
  sharedPlace(this: Mut<this>, union: Type, name: string): Type | undefined {
    return sharedPlace(this.host.tables.typing, union, name);
  }

  // Whether every member of a union is an object or an instance with the field.
  allHold(this: Mut<this>, union: Type, name: string): boolean {
    return membersOf(this.host.tables.typing, union).every((member) => {
      const m = this.host.tables.typing.unboxed(member);
      const kind = this.host.kindOf(m);
      return (
        (kind === "object" || kind === "class") &&
        this.host.tables.typing.field(m as ObjectType | ClassType, name) !==
          undefined
      );
    });
  }

  // An array's element or a string's one-unit string, as the index expression's type, which in
  // an optional chain is its Option.
  // In a release build, a plain function's call with only literal arguments, run by the comptime
  // interpreter and baked when it gives a number, boolean or string within FOLD_STEPS.
  folded(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
  ): string | undefined {
    if (
      !this.host.release ||
      e.callee.kind !== "ident" ||
      e.args.length === 0 ||
      !e.args.every(literal)
    )
      return undefined;
    // A closure parameter of code several instances share runs a different closure for each.
    if (this.host.pairOf(e.callee) !== undefined) return undefined;
    const target = this.host.callOf(e);
    if (target === undefined) return undefined;
    const b = this.host.bodyAt(target);
    if (
      b.foreign === true ||
      b.comptime !== undefined ||
      b.async === true ||
      b.generator === true ||
      (b.contracts !== undefined && b.contracts!.length > 0)
    )
      return undefined;
    const type = this.host.typeAt(e);
    if (
      type === undefined ||
      !(isNumeric(type) || type === "boolean" || type === "string")
    )
      return undefined;
    // What the call gives now depends on the callee's body, as a comptime expression's does.
    const here = this.host.current;
    this.host.ranComptime.add(here);
    let host = new ComptimeHost(this.host.tables);
    const v = comptimeFold(host, here, e, FOLD_STEPS);
    return v === undefined ? undefined : this.constants().bake(v, type);
  }

  indexed(this: Mut<this>, e: Ref<Extract<Expr, { kind: "index" }>>): string {
    const object = this.host.valueType(e.object);
    const type = this.host.typeAt(e);
    if (this.host.indexes(object)) {
      const held = this.host.referent(object) as ArrayType | FixedType;
      const element = this.host.tables.typing.rec(held).element;
      const soa = soaElementClass(this.host.tables.typing, held);
      if (soa !== undefined) {
        const v = this.arrays().soaIndexLoad(e, held as ArrayType, soa);
        const copy = this.transfers().readRebuilt(e, v, element, type!);
        return copy ?? this.host.convert(v, element, type!);
      }
      const typeRec = type !== undefined ? this.host.recOf(type) : undefined;
      const write = typeRec?.kind === "ref" && typeRec.mutable;
      const at = this.arrays().element(e, write);
      if (this.arrays().isHalf(held)) {
        const v = this.arrays().loadHalf(at);
        const copy = this.transfers().readRebuilt(e, v, element, type!);
        return copy ?? this.host.convert(v, element, type!);
      }
      const box = new Conversions(this.host).linkedAs(element, type!);
      if (box !== undefined) return this.host.convert(at, box, type!);
      const v = this.host.temp();
      this.host.emit(`${v} = load ${this.host.llvm(element)}, ptr ${at}`);
      const copy = this.transfers().readRebuilt(e, v, element, type!);
      return copy ?? this.host.convert(v, element, type!);
    }
    const heldTuple = this.host.referent(object);
    if (this.host.tables.typing.isTuple(heldTuple) && e.index.kind === "int") {
      const tuple = heldTuple as ObjectType;
      const name = String(e.index.value);
      const fieldInfo = this.host.tables.typing.field(tuple, name);
      if (fieldInfo !== undefined) {
        if (!this.host.tables.typing.holdsRecursive(type!))
          this.host.looksAt(e.object, !this.host.needsDrop(type!));
        let whole = this.host.value(e.object, false);
        if (this.host.isRef(object)) {
          const read = this.host.temp();
          this.host.emit(
            `${read} = load ${this.host.llvm(tuple)}, ptr ${whole}`,
          );
          whole = read;
        }
        const result = this.host.temp();
        this.host.emit(
          `${result} = extractvalue ${this.host.llvm(tuple)} ${whole}, ${this.host.tables.typing.fieldPath(tuple, name).join(", ")}`,
        );
        const field = this.host.tables.typing.lower(fieldInfo.type);
        const copy =
          this.transfers().readRebuilt(e, result, field, type!) ??
          this.host.lookedAt(e, result, field, type!);
        return copy ?? new Conversions(this.host).readAs(result, field, type!);
      }
    }
    const keyType = this.host.referent(this.host.valueType(e.index));
    const keyRec = this.host.recOf(keyType);
    const heldKind = this.host.kindOf(heldTuple);
    const isObjLike =
      heldKind === "object" ||
      heldKind === "class" ||
      (heldKind === "union" &&
        this.host.tables.typing
          .rec(heldTuple as UnionType)
          .members.every((m) => {
            const k = this.host.kindOf(this.host.tables.typing.unboxed(m));
            return k === "object" || k === "class";
          }));
    if (
      isObjLike &&
      keyRec?.kind === "union" &&
      keyRec.members.length >= 2 &&
      keyRec.members.every((m) => this.host.kindOf(m) === "literal")
    ) {
      return this.keyUnionIndexed(e, heldTuple, keyType as UnionType, type!);
    }
    const s = this.transfers().operandBefore(e.object, e.index);
    const index = this.host.value(e.index, false);
    this.stdCalls().inBounds(s, index, { start: e.start, end: e.end });
    const result = this.host.temp();
    this.host.emit(
      `${result} = call ptr @fsh_rt_str_at(ptr ${s}, i64 ${index})`,
    );
    return type === undefined
      ? result
      : this.host.convert(result, "string", type);
  }

  // Indexing an object or class by a finite union of literal keys: switches on the key union's
  // tag and loads or borrows the corresponding field, converting each arm to `resultType`.
  private keyUnionIndexed(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "index" }>>,
    heldObj: Type,
    keyUnion: UnionType,
    resultType: Type,
  ): string {
    const objPtr = this.host.receiver(e.object, false);
    let keyVal = this.host.value(e.index, false);
    if (this.host.isRef(this.host.valueType(e.index))) {
      const loaded = this.host.temp();
      this.host.emit(
        `${loaded} = load ${this.host.llvm(keyUnion)}, ptr ${keyVal}`,
      );
      keyVal = loaded;
    }
    const members = new Conversions(this.host).membersOf(keyUnion);
    const tag = this.host.temp();
    this.host.emit(
      `${tag} = extractvalue ${this.host.llvm(keyUnion)} ${keyVal}, 0`,
    );
    let labels: string[] = [];
    for (let i: usize = 0; i < members.length; i++)
      labels.push(this.host.label());
    const done = this.host.label();
    const last = members.length - 1;
    let cases = "";
    for (let i: usize = 0; i < last; i++) {
      cases += ` i32 ${i}, label %${labels[i]!}`;
    }
    this.host.emit(`switch i32 ${tag}, label %${labels[last]!} [${cases} ]`);
    let incoming: string[] = [];
    for (let i: usize = 0; i < members.length; i++) {
      this.host.startBlock(labels[i]!);
      const mr = this.host.tables.typing.rec(members[i]! as LiteralType);
      const name = literalKey(mr.value);
      const armVal = this.readKeyUnionField(objPtr, heldObj, name, resultType);
      const armEnd = this.host.block;
      this.host.emit(`br label %${done}`);
      incoming.push(`[ ${armVal}, %${armEnd} ]`);
    }
    this.host.startBlock(done);
    const result = this.host.temp();
    this.host.emit(
      `${result} = phi ${this.host.llvm(resultType)} ${incoming.join(", ")}`,
    );
    return result;
  }

  // Loads or borrows field `name` from `objPtr` (pointing to `heldObj`) and converts it to
  // `resultType`.
  private readKeyUnionField(
    this: Mut<this>,
    objPtr: string,
    heldObj: Type,
    name: string,
    resultType: Type,
  ): string {
    const unwrapped = this.host.tables.typing.unfold(heldObj);
    const kind = this.host.kindOf(unwrapped);
    if (kind === "union") {
      const union = unwrapped as UnionType;
      const objVal = this.host.temp();
      this.host.emit(
        `${objVal} = load ${this.host.llvm(union)}, ptr ${objPtr}`,
      );
      const members = new Conversions(this.host).membersOf(union);
      const tag = new Conversions(this.host).unionTag(objVal, union);
      let labels: string[] = [];
      for (let i: usize = 0; i < members.length; i++)
        labels.push(this.host.label());
      const done = this.host.label();
      const last = members.length - 1;
      let cases = "";
      for (let i: usize = 0; i < last; i++) {
        cases += ` i32 ${i}, label %${labels[i]!}`;
      }
      this.host.emit(`switch i32 ${tag}, label %${labels[last]!} [${cases} ]`);
      let incoming: string[] = [];
      for (let i: usize = 0; i < members.length; i++) {
        this.host.startBlock(labels[i]!);
        const m = members[i]!;
        let mPtr = this.narrowedPlace(objPtr, union, m);
        mPtr = this.transfers().blockOf(mPtr, m);
        const armVal = this.readKeyUnionField(mPtr, m, name, resultType);
        const armEnd = this.host.block;
        this.host.emit(`br label %${done}`);
        incoming.push(`[ ${armVal}, %${armEnd} ]`);
      }
      this.host.startBlock(done);
      const result = this.host.temp();
      this.host.emit(
        `${result} = phi ${this.host.llvm(resultType)} ${incoming.join(", ")}`,
      );
      return result;
    }
    const objType = unwrapped as ObjectType | ClassType;
    const fieldInfo = this.host.tables.typing.field(objType, name)!;
    const fieldType = this.host.tables.typing.unfold(fieldInfo.type);
    const isCUnion =
      this.host.kindOf(objType) === "class" &&
      this.host.tables.typing.rec(objType as ClassType).cUnion === true;
    let fieldPtr = objPtr;
    if (!isCUnion) {
      const path = this.host.tables.typing
        .fieldPath(objType, name)
        .map((j) => `i32 ${j}`)
        .join(", ");
      fieldPtr = this.host.temp();
      this.host.emit(
        `${fieldPtr} = getelementptr ${this.host.llvm(objType)}, ptr ${objPtr}, i32 0, ${path}`,
      );
    }
    if (this.host.isRef(fieldType)) {
      const val = this.host.temp();
      this.host.emit(`${val} = load ptr, ptr ${fieldPtr}`);
      return this.host.convert(val, fieldType, resultType);
    }
    if (
      this.host.tables.typing.isCopy(fieldType) ||
      !this.host.tables.typing.holdsRef(resultType)
    ) {
      let val = this.host.temp();
      this.host.emit(
        `${val} = load ${this.host.llvm(fieldType)}, ptr ${fieldPtr}`,
      );
      if (
        this.host.tables.typing.isCopy(fieldType) &&
        this.host.needsDrop(fieldType)
      )
        val = this.host.copied(val, fieldType);
      return this.host.convert(val, fieldType, resultType);
    }
    if (
      this.host.tables.typing.isOption(fieldType) &&
      this.host.tables.typing.rec(fieldType as UnionType).members.length === 2
    ) {
      const optUnion = fieldType as UnionType;
      const inner = this.host.tables.typing
        .rec(optUnion)
        .members.find((x) => x !== "null")!;
      const optVal = this.host.temp();
      this.host.emit(
        `${optVal} = load ${this.host.llvm(optUnion)}, ptr ${fieldPtr}`,
      );
      const isNull = new Conversions(this.host).holds(optVal, optUnion, [
        "null",
      ]);
      const [noneLabel, someLabel, doneLabel] = [
        this.host.label(),
        this.host.label(),
        this.host.label(),
      ];
      this.host.emit(
        `br i1 ${isNull}, label %${noneLabel}, label %${someLabel}`,
      );
      this.host.startBlock(noneLabel);
      const noneVal = this.host.convert("zeroinitializer", "null", resultType);
      const noneEnd = this.host.block;
      this.host.emit(`br label %${doneLabel}`);
      this.host.startBlock(someLabel);
      let innerPtr = this.narrowedPlace(fieldPtr, optUnion, inner);
      innerPtr = this.transfers().blockOf(innerPtr, inner);
      const innerUnfolded = this.host.tables.typing.unfolded(inner);
      const refInner = this.host.tables.typing.refType(innerUnfolded, false);
      const someVal = this.host.convert(innerPtr, refInner, resultType);
      const someEnd = this.host.block;
      this.host.emit(`br label %${doneLabel}`);
      this.host.startBlock(doneLabel);
      const merged = this.host.temp();
      this.host.emit(
        `${merged} = phi ${this.host.llvm(resultType)} [ ${noneVal}, %${noneEnd} ], [ ${someVal}, %${someEnd} ]`,
      );
      return merged;
    }
    const targetPtr = this.transfers().blockOf(fieldPtr, fieldInfo.type);
    const refType = this.host.tables.typing.refType(fieldType, false);
    return this.host.convert(targetPtr, refType, resultType);
  }

  // Whether a `!` or a narrowing `as` gives one member of a place where it lives in the place,
  // rather than a copy.
  unwrapsInPlace(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind === "nonNull") {
      if (redundantBang(e) || e.narrows !== undefined) return false;
    } else if (e.kind !== "as" || !this.host.narrowsUnion(e)) return false;
    const operand = consumeChild(e);
    if (this.host.coerced(operand) || !this.lendable(operand, true))
      return false;
    const held = this.stored(operand);
    const whole = this.host.referent(held);
    const want = this.host.typeAt(e)!;
    return (
      this.holdsMember(whole, want) &&
      !(e.kind === "as" && this.host.tables.typing.othersFit(whole, want)) &&
      !new Conversions(this.host).toldByValue(whole, want)
    );
  }

  // A union cast to one with a single number type, any other number it holds made that one first.
  private renumbered(
    this: Mut<this>,
    v: string,
    union: UnionType,
    to: Type,
  ): string {
    const number = this.host.tables.typing.numberIn(to);
    const members = this.host.tables.typing.rec(union).members.slice();
    if (number === undefined || !members.includes(number)) return v;
    const others = members.filter(
      (m) => this.host.tables.typing.castsTo(m, number) && !this.kept(m, to),
    );
    if (others.length === 0) return v;
    const other = new Conversions(this.host).holds(v, union, others);
    const [convert, done] = [this.host.label(), this.host.label()];
    const before = this.host.block;
    this.host.emit(`br i1 ${other}, label %${convert}, label %${done}`);
    this.host.startBlock(convert);
    const n = this.host.numberOf(v, union, number as Numeric);
    const made = this.host.convert(n, number, union);
    const after = this.host.block;
    this.host.emit(`br label %${done}`);
    this.host.startBlock(done);
    const result = this.host.temp();
    this.host.emit(
      `${result} = phi ${this.host.llvm(union)} [ ${v}, %${before} ], [ ${made}, %${after} ]`,
    );
    return result;
  }

  private kept(m: Type, to: Type): boolean {
    const members = membersOf(this.host.tables.typing, to);
    return (
      members.includes(m) || members.includes(this.host.tables.typing.unfold(m))
    );
  }

  // Checks the base value at `at` against the refinement `e` makes of it.
  private checkPlace(
    this: Mut<this>,
    e: Ref<Expr>,
    refined: Type,
    at: string,
    base: Type,
    owned: boolean,
  ): void {
    const v = this.host.temp();
    this.host.emit(`${v} = load ${this.host.llvm(base)}, ptr ${at}`);
    this.transfers().checkRefined(e, refined, v, owned);
  }

  // Where the member a `!` or a narrowing `as` reads lives inside its place, once the tag says
  // the place holds it, and any refinement the `as` makes of it holds.
  unwrappedPlace(this: Mut<this>, e: Ref<Expr>): string {
    const operand = consumeChild(e);
    const held = this.stored(operand);
    let at = this.host.isRef(held)
      ? this.host.evaluate(operand)
      : this.address(operand);
    let whole = this.host.referent(held);
    const r = this.host.recOf(whole);
    if (r?.kind === "recursive") {
      const block = this.host.temp();
      this.host.emit(`${block} = load ptr, ptr ${at}`);
      at = block;
      whole = r.of;
    }
    const union = whole as UnionType;
    const want = this.host.typeAt(e)!;
    const v = this.host.temp();
    this.host.emit(`${v} = load ${this.host.llvm(union)}, ptr ${at}`);
    const span = { start: e.start, end: e.end };
    const refined = this.transfers().refinedAt(e);
    if (e.kind === "nonNull") {
      const none: Type[] = ["null"];
      const empty = new Conversions(this.host).holds(v, union, none);
      new Lowering(this.host).panicIf(
        empty,
        e.reason ?? "called `Option::unwrap()` on a `None` value",
        span,
      );
    } else {
      const members = [...this.host.tables.typing.rec(union).members];
      const kept = members.includes(want)
        ? want
        : this.blockHolding(members, want);
      const rejected = members.filter((m) => m !== kept);
      const other = new Conversions(this.host).holds(v, union, rejected);
      const shown = this.host.tables.typing.show(refined ?? want);
      new Lowering(this.host).panicIf(
        other,
        `'as ${shown}' failed: union held another member`,
        span,
      );
    }
    const place = this.narrowedPlace(at, union, want);
    if (refined !== undefined) this.checkPlace(e, refined, place, want, false);
    return place;
  }

  // Address of a field on an object or class indexed by a finite union of literal keys:
  // switches on the key union's tag and yields the matching field's pointer.
  private keyUnionAddress(
    this: Mut<this>,
    target: Ref<Extract<Expr, { kind: "index" }>>,
    objType: ObjectType | ClassType,
    keyUnion: UnionType,
    write = true,
  ): string {
    const holder = this.stored(target.object);
    let base = this.host.isRef(holder)
      ? this.host.evaluate(target.object)
      : this.address(target.object, write);
    if (this.host.kindOf(this.host.referent(holder)) === "recursive") {
      const block = this.host.temp();
      this.host.emit(`${block} = load ptr, ptr ${base}`);
      base = block;
    }
    let keyVal = this.host.value(target.index, false);
    if (this.host.isRef(this.host.valueType(target.index))) {
      const loaded = this.host.temp();
      this.host.emit(
        `${loaded} = load ${this.host.llvm(keyUnion)}, ptr ${keyVal}`,
      );
      keyVal = loaded;
    }
    const members = new Conversions(this.host).membersOf(keyUnion);
    const tag = this.host.temp();
    this.host.emit(
      `${tag} = extractvalue ${this.host.llvm(keyUnion)} ${keyVal}, 0`,
    );
    let labels: string[] = [];
    for (let i: usize = 0; i < members.length; i++)
      labels.push(this.host.label());
    const done = this.host.label();
    const last = members.length - 1;
    let cases = "";
    for (let i: usize = 0; i < last; i++) {
      cases += ` i32 ${i}, label %${labels[i]!}`;
    }
    this.host.emit(`switch i32 ${tag}, label %${labels[last]!} [${cases} ]`);
    let incoming: string[] = [];
    const unfolded = this.host.tables.typing.unfold(objType) as
      ObjectType | ClassType;
    for (let i: usize = 0; i < members.length; i++) {
      this.host.startBlock(labels[i]!);
      const mr = this.host.tables.typing.rec(members[i]! as LiteralType);
      const name = literalKey(mr.value);
      const isCUnion =
        this.host.kindOf(unfolded) === "class" &&
        this.host.tables.typing.rec(unfolded as ClassType).cUnion === true;
      let fieldPtr = base;
      if (!isCUnion) {
        const path = this.host.tables.typing
          .fieldPath(unfolded, name)
          .map((j) => `i32 ${j}`)
          .join(", ");
        fieldPtr = this.host.temp();
        this.host.emit(
          `${fieldPtr} = getelementptr ${this.host.llvm(unfolded)}, ptr ${base}, i32 0, ${path}`,
        );
      }
      const armEnd = this.host.block;
      this.host.emit(`br label %${done}`);
      incoming.push(`[ ${fieldPtr}, %${armEnd} ]`);
    }
    this.host.startBlock(done);
    const result = this.host.temp();
    this.host.emit(`${result} = phi ptr ${incoming.join(", ")}`);
    return result;
  }

  // Where an assignment target lives: a variable's slot, or a field inside one.
  address(this: Mut<this>, targetGiven: Ref<Expr>, write = true): string {
    const target = this.host.places().seenThrough(targetGiven);
    if (target.kind === "this") return "%this";
    if (this.unwrapsInPlace(target)) return this.unwrappedPlace(target);
    if (target.kind === "index") {
      const heldObj = this.host.tables.typing.unfold(
        this.host.referent(this.host.valueType(target.object)),
      );
      const keyType = this.host.referent(this.host.valueType(target.index));
      const keyRec = this.host.recOf(keyType);
      const heldKind = this.host.kindOf(heldObj);
      if (
        (heldKind === "object" || heldKind === "class") &&
        keyRec?.kind === "union" &&
        keyRec.members.length >= 2 &&
        keyRec.members.every((m) => this.host.kindOf(m) === "literal")
      ) {
        return this.keyUnionAddress(
          target,
          heldObj as ObjectType | ClassType,
          keyType as UnionType,
          write,
        );
      }
      return this.arrays().element(target, write);
    }
    if (target.kind !== "member") {
      if (
        target.kind === "ident" &&
        this.host.tables.threadLocalUses.has(target)
      )
        return this.host.threadLocalGlobal(target.name);
      const local = this.host.resolved(target);
      const slot2 = this.host.slot(local);
      if (this.host.places().unknownNumber(target)) return slot2;
      const part = this.host.loc(local).type;
      const get2 = this.host.typeAt(target)!;
      return this.narrowedPlace(slot2, part, get2);
    }
    // A field below a holder the caller's value never holds is only reached in dead code.
    if (this.host.places().neverHeld(target.object)) {
      const read = this.host.typeAt(target)!;
      const empty = new Conversions(this.host).noField(read);
      const nowhere = this.host.alloca(this.host.llvm(read));
      this.host.emit(`store ${this.host.llvm(read)} ${empty}, ptr ${nowhere}`);
      return nowhere;
    }
    // A field of an indexed `@soa` array element lives directly in that field's column buffer.
    const openedSoa = this.host.places().seenThrough(target.object);
    if (openedSoa.kind === "index") {
      const soaObj = this.host.referent(this.host.valueType(openedSoa.object));
      if (soaElementClass(this.host.tables.typing, soaObj) !== undefined)
        return this.arrays().soaFieldPtr(openedSoa, target.name, write);
    }
    const get4 = this.host.typeAt(target.object)!;
    const referent2 = this.host.referent(get4);
    if (this.host.kindOf(referent2) === "shared")
      return this.invocation().sharedField(target)[2];
    // A union a check left only `null` out of is where it was, told by the tag it is stored with.
    const opened = this.host.places().seenThrough(target.object);
    const whole = this.host.places().nullable(opened);
    if (whole !== undefined) {
      const at =
        opened.kind === "ident"
          ? this.host.slot(this.host.resolved(opened))
          : this.address(opened, write);
      const read = this.host.tables.typing.unfold(this.host.typeAt(opened)!);
      return this.statements().sharedAddress(at, whole, read, target.name);
    }
    const holder = this.stored(target.object);
    const inside = this.host.tables.typing.unfold(this.host.referent(holder));
    // The checker refused a change to a field the caller's value leaves out wherever it can run, so
    // code with one here never does, and any place will do.
    const lacking = this.host.kindOf(inside);
    if (
      (lacking === "object" || lacking === "class") &&
      this.host.tables.typing.field(
        inside as ObjectType | ClassType,
        target.name,
      ) === undefined
    ) {
      const read = this.host.typeAt(target)!;
      const empty = new Conversions(this.host).noField(read);
      const nowhere = this.host.alloca(this.host.llvm(read));
      this.host.emit(`store ${this.host.llvm(read)} ${empty}, ptr ${nowhere}`);
      return nowhere;
    }
    // A union's members may not all have the field: a check rules out what the caller stores.
    if (
      typeof inside === "string" ||
      (this.host.kindOf(inside) === "union"
        ? !this.allHold(inside, target.name)
        : this.host.tables.typing.field(inside, target.name) === undefined)
    ) {
      this.host.deferred(heldAsSeveral(target.name, target));
      return "null";
    }
    const object = inside as ObjectType | ClassType;
    // A reference narrowed to some members of its union still points at the whole union.
    const source = this.host.places().seenThrough(target.object);
    const local =
      source.kind === "ident" ? this.host.localAt(source) : undefined;
    const declared =
      local !== undefined ? this.host.loc(local).type : undefined;
    if (
      local !== undefined &&
      declared !== undefined &&
      this.host.isRef(declared) &&
      this.host.kindOf(object) === "union"
    ) {
      const at = this.host.temp();
      const slot = this.host.slot(local);
      this.host.emit(`${at} = load ptr, ptr ${slot}`);
      const pointed = this.host.referent(declared);
      // A reference to a recursive member points at the place holding its block.
      return this.statements().sharedAddress(at, pointed, object, target.name);
    }
    // Through a reference, the field is inside what it points to, and in a recursive type's
    // block, inside the block. A reference to a recursive member, as a narrowed `Mut` gives,
    // points at the place holding the block, not at the block.
    let base = this.host.isRef(holder)
      ? this.host.evaluate(target.object)
      : this.address(target.object, write);
    if (this.host.kindOf(this.host.referent(holder)) === "recursive") {
      const block = this.host.temp();
      this.host.emit(`${block} = load ptr, ptr ${base}`);
      base = block;
    }
    if (this.host.kindOf(object) === "union")
      return this.statements().sharedAddress(base, object, object, target.name);
    const isCUnion =
      this.host.kindOf(object) === "class" &&
      this.host.tables.typing.rec(object as ClassType).cUnion === true;
    let result = base;
    if (!isCUnion) {
      result = this.host.temp();
      const path = this.host.tables.typing
        .fieldPath(object, target.name)
        .map((i) => `i32 ${i}`)
        .join(", ");
      this.host.emit(
        `${result} = getelementptr ${this.host.llvm(object)}, ptr ${base}, i32 0, ${path}`,
      );
    }
    if (this.inPayload(target)) {
      const get3 = this.host.typeAt(target)!;
      return this.narrowedPlace(
        result,
        this.host.tables.typing.field(object, target.name)!.type,
        get3,
      );
    }
    return result;
  }

  // A field read a check narrowed to one member, whose place is inside its union's payload,
  // where it is stored as it is read.
  inPayload(this: Mut<this>, e: Ref<Expr>): boolean {
    return this.host.places().inPayload(e);
  }

  // Whether an expression names somewhere a value lives: a variable, `this`, or a field of one,
  // but not a variable narrowed to part of a union, an enum's member or a union's shared field.
  // `unwrapping` counts what a `!` or a narrowing `as` reads out of such a place, as a reference
  // to it does; a move out of one empties the place it reads instead.
  lendable(
    this: Mut<this>,
    eGiven: Ref<Expr>,
    unwrapping: boolean = false,
  ): boolean {
    const root = this.host.places().root(eGiven, unwrapping);
    if (root.kind === "ident" && this.host.tables.threadLocalUses.has(root))
      return true;
    const unwraps = unwrapping && this.unwrapsInPlace(root);
    return this.host.places().lendable(eGiven, unwrapping, unwraps);
  }

  // Whether a field is read from its place, though its holder is read as a copy in new blocks. What
  // was worked out ahead may no longer be what the place holds.
  partOfRemade(this: Mut<this>, given: Ref<Expr>): boolean {
    let e: Ref<Expr> = this.host.places().seenThrough(given);
    while (e.kind === "member" && !this.host.known.has(e))
      e = this.host.places().seenThrough(partOf(e));
    if (this.host.known.has(e)) return false;
    const unwraps = this.unwrapsInPlace(e);
    return this.host.places().partOfRemade(given, unwraps) === true;
  }

  // The type a place is stored as. Read through a type parameter's bound, a field may have a
  // wider type than the one it is stored with.
  stored(this: Mut<this>, eGiven: Ref<Expr>): Type {
    return this.host.places().stored(eGiven);
  }

  // `given`, a `from`, as the `to` the cast `e` makes of it once it is found to hold a member that
  // fits one, which a brand beside literals of its base is told to by its value. One `taken` is the
  // cast's own, to hand on or drop.
  castAs(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "as" | "satisfies" }>>,
    given: string,
    from: Type,
    to: Type,
    taken: boolean,
  ): string {
    const refined = this.transfers().refinedAt(e);
    const v =
      this.host.kindOf(from) === "union" && this.host.kindOf(to) === "union"
        ? this.renumbered(given, from as UnionType, to)
        : given;
    const held = taken && this.holding(v, from);
    const other = this.leftOut(v, from, to, refined !== undefined);
    new Lowering(this.host).panicIf(
      other,
      `'as ${this.host.tables.typing.show(refined ?? to)}' failed: union held another member`,
      { start: e.start, end: e.end },
    );
    this.letGo(v, held);
    const placing = this.host.placing === e.expr.id;
    const part = placing
      ? this.narrowed(e.expr, v, from as UnionType, to)
      : taken && this.host.needsDrop(from)
        ? this.handedAs(e, v, from, to)
        : this.host.convert(v, from, to);
    if (refined !== undefined && placing)
      this.checkPlace(e, refined, part, to, taken);
    else if (refined !== undefined)
      this.transfers().checkRefined(e, refined, part, taken);
    return part;
  }

  // Whether `v` holds what doesn't fit a `to`. A refinement's base takes only that base, as a member
  // converted to it first could pass a check its own value fails.
  private leftOut(
    this: Mut<this>,
    v: string,
    from: Type,
    to: Type,
    refining: boolean,
  ): string {
    const wanted: Wanted = { by: "gives", type: to, unknown: false };
    const members = membersOf(this.host.tables.typing, from).filter(
      (m) => !this.kept(m, to),
    );
    if (
      !refining &&
      (new Conversions(this.host).toldByValue(from, to) ||
        members.some((m) => new Conversions(this.host).mixed(m, wanted)))
    ) {
      const is = new Conversions(this.host).holdsWhere(v, from, wanted);
      const other = this.host.temp();
      this.host.emit(`${other} = xor i1 ${is}, true`);
      return other;
    }
    const others = members.filter(
      (m) => refining || !this.host.tables.typing.fits(m, to),
    );
    return new Conversions(this.host).holds(v, from as UnionType, others);
  }

  // Whether a cast moves a never-copied value out of the place its operand names and leaves some of
  // it out, which is given up as a temporary's is.
  takesOperand(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind !== "as" || this.host.known.has(e.expr)) return false;
    const to = this.host.typeAt(e)!;
    if (!this.host.moveOnly(to) || this.host.coerced(e.expr)) return false;
    if (this.host.fresh(e.expr)) return false;
    const from = this.host.typeAt(e.expr)!;
    const place = this.transfers().movedPlace(e.expr);
    return (
      place !== undefined &&
      !this.host.known.has(place) &&
      this.host.narrowsUnion(e) &&
      this.leavesOut(from, to)
    );
  }

  // Whether a cast handing over a `from` as a `to` drops some of what it holds.
  leavesOut(this: Mut<this>, from: Type, to: Type): boolean {
    return (
      this.transfers().leavesPart(from, to) ||
      this.copiedFrom(from, to).length > 0
    );
  }

  // The members of `from` that `to` keeps only a copy of: text read as a literal, or an instance
  // with a disposer read as fewer fields.
  private copiedFrom(this: Mut<this>, from: Type, to: Type): Type[] {
    return membersOf(this.host.tables.typing, from).filter(
      (m) =>
        this.host.needsDrop(m) &&
        !this.kept(m, to) &&
        (new Conversions(this.host).toldByValue(m, to) ||
          (this.host.tables.typing.fits(m, to) &&
            !this.transfers().givesUp(m, to))),
    );
  }

  // `v`, a value of the cast's own, as a `to`: its member is moved, and what `to` has no place for is
  // dropped. One `to` keeps only a copy of is dropped whole.
  private handedAs(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "as" | "satisfies" }>>,
    v: string,
    from: Type,
    to: Type,
  ): string {
    if (
      this.host.kindOf(from) !== "union" ||
      this.transfers().rebuilds(from, to)
    ) {
      const kept = this.transfers().copyInto(v, from, to);
      this.host.dispose(v, from);
      return kept;
    }
    const copied = this.copiedFrom(from, to);
    if (copied.length === 0) {
      const out = this.host.convert(v, from, to);
      this.transfers().giveUpRest(v, from, to);
      return out;
    }
    const slot = this.host.alloca(this.host.llvm(to));
    const end = this.host.label();
    for (const m of copied) {
      const told = new Conversions(this.host).toldByValue(m, to);
      const into = this.transfers().madeInto(m, to);
      if (!told && !this.transfers().canCopyInto(m, into, new Set<string>())) {
        this.transfers().refusePart(m, into, { start: e.start, end: e.end });
        return "undef";
      }
      const is = new Conversions(this.host).holds(v, from as UnionType, [m]);
      const [yes, no] = [this.host.label(), this.host.label()];
      this.host.emit(`br i1 ${is}, label %${yes}, label %${no}`);
      this.host.startBlock(yes);
      const part = this.host.convert(v, from, m);
      const made = told
        ? this.host.convert(part, m, to)
        : this.transfers().copyInto(part, m, to);
      this.host.emit(`store ${this.host.llvm(to)} ${made}, ptr ${slot}`);
      this.host.dispose(part, m);
      this.host.emit(`br label %${end}`);
      this.host.startBlock(no);
    }
    const moved = this.host.convert(v, from, to);
    this.transfers().giveUpRest(v, from, to);
    this.host.emit(`store ${this.host.llvm(to)} ${moved}, ptr ${slot}`);
    this.host.emit(`br label %${end}`);
    this.host.startBlock(end);
    const out = this.host.temp();
    this.host.emit(`${out} = load ${this.host.llvm(to)}, ptr ${slot}`);
    return out;
  }

  // `v`, what `e` gives, as a `to` some of its union's members make. A temporary's value is taken
  // out of the block its member is kept in, which is freed.
  narrowed(
    this: Mut<this>,
    e: Ref<Expr>,
    v: string,
    from: UnionType,
    to: Type,
  ): string {
    if (this.host.placing === e.id) {
      const at = this.host.alloca(this.host.llvm(from));
      this.host.emit(`store ${this.host.llvm(from)} ${v}, ptr ${at}`);
      return new Conversions(this.host).lend(at, from, to);
    }
    const out = this.host.convert(v, from, to);
    if (this.host.fresh(e) && !this.host.known.has(e))
      this.transfers().freeBlocks(v, from, to);
    return out;
  }

  // The right side runs only when the left side does not already decide the result.
  // What the left Option holds, or the right side, run only when the left is empty.
  orElse(this: Mut<this>, e: Ref<Extract<Expr, { kind: "binary" }>>): string {
    const option = this.host.valueType(e.left) as UnionType;
    const type = this.host.typeAt(e)!;
    const nonNullMembers = this.host.tables.typing
      .rec(option)
      .members.filter((m) => m !== "null");
    const nonNullType =
      nonNullMembers.length === 1
        ? nonNullMembers[0]!
        : this.host.tables.typing.unionType(nonNullMembers);
    // Taking ownership of `e.left` via `owned` handles moves, `Dyn`/union widening, structural
    // projections, literals, and `Copy` values uniformly. On the `none` branch `v` holds `null`
    // (nothing to drop); on the `some` branch ownership transfers straight into `type`.
    const ownedLeft =
      this.host.needsDrop(option) &&
      this.transfers().keepsAll(nonNullType, type);
    const v = ownedLeft
      ? this.transfers().owned(e.left)
      : this.host.value(e.left, false);
    const lent = this.host.tables.typing.holdsRef(type);
    let hoisted: { slot: string; type: Type }[] = [];
    const [some, none, end] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    const line = `br i1 ${new Conversions(this.host).holds(v, option, ["null"])}, label %${none}, label %${some}`;
    this.host.emit(line);
    this.host.startBlock(some);
    // The result is a value of its own, like a conditional's.
    let kept: string;
    if (ownedLeft) {
      kept = this.host.convert(v, option, type);
      this.transfers().freeBlocks(v, option, type);
    } else {
      const inner = this.host.convert(v, option, nonNullType);
      // A reference beside a fallback of another type gives the value it points to.
      const pointee =
        !lent && this.host.kindOf(nonNullType) === "ref"
          ? this.host.tables.typing.rec(nonNullType as RefType).to
          : undefined;
      const read =
        pointee !== undefined
          ? this.host.convert(inner, nonNullType, pointee)
          : inner;
      kept = this.transfers().copyInto(read, pointee ?? nonNullType, type);
    }
    const someEnd = this.host.block;
    this.host.emit(`br label %${end}`);
    this.host.startBlock(none);
    const mark = this.host.pending.length;
    const fallback = this.host.needsDrop(type)
      ? this.transfers().owned(e.right)
      : this.host.value(e.right, false);
    if (lent) this.transfers().hoistPending(mark, hoisted);
    else this.transfers().settle(mark);
    const noneEnd = this.host.block;
    this.host.emit(`br label %${end}`);
    this.host.startBlock(end);
    const result = this.host.temp();
    this.host.emit(
      `${result} = phi ${this.host.llvm(type)} [ ${kept}, %${someEnd} ], [ ${fallback}, %${noneEnd} ]`,
    );
    this.transfers().repushPending(hoisted);
    return result;
  }

  concat(this: Mut<this>, a: string, b: string): string {
    const result = this.host.temp();
    this.host.emit(
      `${result} = call ptr @fsh_rt_str_concat(ptr ${a}, ptr ${b})`,
    );
    return result;
  }

  // A union of strings, numbers and booleans as the string its member writes, which is released
  // when the statement ends.
  private writtenHeld(this: Mut<this>, v: string, union: UnionType): string {
    let b = new Conversions(this.host).branch(v, union, "string");
    for (let i: usize = 0; i < b.members.length; i++) {
      const member = b.members[i]!;
      const plain = this.host.tables.typing.plainOf(member);
      const part = new Conversions(this.host).arm(b, i, v, union);
      const held = this.host.convert(part, member, plain);
      const before = this.host.pending.length;
      const text = this.written(held, plain);
      // The arm's own string is given up where the arms join, and one it only reads is kept for it.
      if (this.host.pending.length > before) this.host.pending.pop();
      else this.host.copied(text, "string");
      new Conversions(this.host).armDone(b, "string", text);
    }
    const result = new Conversions(this.host).joined(b, "string");
    this.host.pending.push({ v: result, type: "string" });
    return result;
  }

  // A value as a string, written as JavaScript's `String(x)` would; a number's is a new string,
  // released when the statement ends.
  written(this: Mut<this>, v: string, type: Type): string {
    if (type === "string") return v;
    if (this.host.kindOf(type) === "union")
      return this.writtenHeld(v, type as UnionType);
    if (type === "bigint") {
      const digits = this.host.temp();
      this.host.emit(`${digits} = call ptr @fsh_rt_big_text(ptr ${v}, i64 10)`);
      this.host.pending.push({ v: digits, type: "string" });
      return digits;
    }
    if (type === "symbol") {
      const text = this.host.temp();
      this.host.emit(`${text} = call ptr @fsh_rt_symbol_to_string(i64 ${v})`);
      this.host.pending.push({ v: text, type: "string" });
      return text;
    }
    if (type === "boolean") {
      const result = this.host.temp();
      const line = `${result} = select i1 ${v}, ptr ${this.host.text("true")}, ptr ${this.host.text("false")}`;
      this.host.emit(line);
      return result;
    }
    let from: "f32" | "f64" | "i64" | "u64" = isFloat(type) ? type : "i64";
    let wide = v;
    if (isInteger(type)) {
      const { bits, signed } = integerInfo(type);
      if (!signed) from = "u64";
      if (bits === 128) {
        const result = this.host.temp();
        this.host.emit(
          `${result} = call ptr @fsh_rt_str_from_${signed ? "i" : "u"}128(i128 ${v})`,
        );
        this.host.pending.push({ v: result, type: "string" });
        return result;
      }
      if (bits < 64) {
        wide = this.host.temp();
        this.host.emit(
          `${wide} = ${signed ? "sext" : "zext"} i${bits} ${v} to i64`,
        );
      }
    }
    const result = this.host.temp();
    this.host.emit(
      `${result} = call ptr @fsh_rt_str_from_${from}(${from === "f32" ? "float" : from === "f64" ? "double" : "i64"} ${wide})`,
    );
    this.host.pending.push({ v: result, type: "string" });
    return result;
  }
}

// The most steps a release build's interpreter spends folding one call.
const FOLD_STEPS: i64 = 100_000;

// A number, string or boolean written as itself, or a negated number.
function literal(a: Ref<Expr>): boolean {
  if (a.kind === "unary")
    return (
      (a.op === "-" || a.op === "+") &&
      (a.operand.kind === "int" || a.operand.kind === "float")
    );
  return (
    a.kind === "int" ||
    a.kind === "float" ||
    a.kind === "string" ||
    a.kind === "bool"
  );
}
