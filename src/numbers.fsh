import assert from "std:assert";
import { Lowering } from "./arithmetic.fsh";
import { CompileError } from "./diag.fsh";
import type { BinaryOp, Expr, Span } from "./parser.fsh";
import { Conversions } from "./layout.fsh";
import { made } from "./match.fsh";
import {
  integerInfo,
  range,
  isFloat,
  isInteger,
  type Integer,
  type Numeric,
  isNumeric,
  type BrandType,
  type ObjectType,
  type Type,
} from "./typing.fsh";
import { integerMethod, integerNamed, MATH_FLOAT } from "./context.fsh";
import {
  type CodegenHost,
  type Recording,
  MATH_INTRINSICS,
  floatArithmetic,
  floatConstant,
} from "./emit.fsh";
import { Transfers } from "./transfers.fsh";
import { BARE_METAL } from "./mcu.fsh";
import { UNIKERNEL_TARGETS } from "./unikernel.fsh";

// Numbers: casts and mixed arithmetic, big integers, `Math` and number formatting, and SIMD
// vectors.
export class Numbers<H extends CodegenHost> {
  host: Mut<H>;

  constructor(host: Mut<H>) {
    this.host = host;
  }

  transfers(this: Mut<this>): Transfers<H> {
    return new Transfers(this.host);
  }

  /** @throws {CompileError} */
  raise(this: Mut<this>) {
    if (
      this.host.fault === undefined &&
      this.host.placeFaults.first !== undefined
    ) {
      this.host.fault = this.host.placeFaults.first!.clone();
    }
    this.host.placeFaults.first = undefined;
    if (this.host.fault === undefined) return;
    const e = this.host.fault!.clone();
    this.host.fault = undefined;
    throw e;
  }

  // Rust's `as`: integers truncate or extend by the source's signedness, floats round toward
  // zero into integers, saturating with NaN as 0, and widen or narrow between themselves.
  cast(this: Mut<this>, v: string, from: Type, to: Numeric): string {
    return new Conversions(this.host).cast(v, from, to);
  }

  // A binary operator on numbers: floats never overflow, and integers are checked as Rust's are.
  numeric(
    this: Mut<this>,
    op: BinaryOp,
    a: string,
    b: string,
    at: Ref<Span>,
    type: Type,
  ): string {
    if (type === "bigint") return this.bigOperate(op, a, b, at);
    if (!isFloat(type))
      return new Lowering(this.host).operate(op, a, b, at, type as Integer);
    const result = this.host.temp();
    // `**` is `Math.pow`; an f32 one is worked in f64 and rounded back.
    if (op === "**") {
      this.host.intrinsics.add("declare double @fsh_math_pow(double, double)");
      if (type === "f64") {
        this.host.emit(
          `${result} = call double @fsh_math_pow(double ${a}, double ${b})`,
        );
        return result;
      }
      const [x, y, wide] = [
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      this.host.emit(`${x} = fpext float ${a} to double`);
      this.host.emit(`${y} = fpext float ${b} to double`);
      this.host.emit(
        `${wide} = call double @fsh_math_pow(double ${x}, double ${y})`,
      );
      this.host.emit(`${result} = fptrunc double ${wide} to float`);
      return result;
    }
    this.host.emit(
      `${result} = ${floatArithmetic(op)} ${this.host.llvm(type)} ${a}, ${b}`,
    );
    return result;
  }

  // A bigint as a number: an integer from its low bits, a float rounded to the nearest; another
  // bigint is another reference to it.
  bigTo(this: Mut<this>, v: string, to: Type): string {
    if (to === "bigint") return v;
    const result = this.host.temp();
    if (isFloat(to)) {
      this.host.emit(`${result} = call double @fsh_rt_big_f64(ptr ${v})`);
      if (to === "f64") return result;
      const narrow = this.host.temp();
      this.host.emit(`${narrow} = fptrunc double ${result} to float`);
      return narrow;
    }
    this.host.emit(`${result} = call i128 @fsh_rt_big_low(ptr ${v})`);
    const { bits } = integerInfo(to as Integer);
    if (bits === 128) return result;
    const narrow = this.host.temp();
    this.host.emit(`${narrow} = trunc i128 ${result} to i${bits}`);
    return narrow;
  }

  // Whether an 'as' widens to a type that isn't a number, rather than converting a number or
  // checking a union's tag.
  // Whether an `as` picks members out of a union, checking its tag.
  narrowsUnion(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "as" | "satisfies" }>>,
  ): boolean {
    if (this.widens(e) || this.host.tables.numericAs.has(e)) return false;
    const from = this.host.coercionAt(e.expr) ?? this.host.typeAt(e.expr)!;
    return (
      this.host.kindOf(from) === "union" &&
      (new Transfers(this.host).refinedAt(e) !== undefined ||
        !this.host.tables.typing.castConverts(from, this.host.typeAt(e)!))
    );
  }

  widens(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "as" | "satisfies" }>>,
  ): boolean {
    return this.host.places().widens(e);
  }

  // `x as B & Range<1, 100>` and the like: x made its base, then checked, panicking when it doesn't
  // hold to the refinement.
  refinedAs(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "as" | "satisfies" }>>,
    refined: Type,
  ): string {
    const b = this.host.tables.typing.rec(
      refined as Exclude<Type, string> as BrandType,
    );
    const from = this.host.coercionAt(e.expr) ?? this.host.typeAt(e.expr)!;
    let v: string;
    let taken = false;
    if (from === "bigint") {
      const big = this.host.value(e.expr, false);
      v = this.bigTo(big, b.base);
    } else if (isNumeric(from) && isNumeric(b.base)) {
      const n = this.host.value(e.expr, false);
      v = this.cast(n, from, b.base as Numeric);
    } else {
      taken = this.host.fresh(e.expr) && !this.host.known.has(e.expr);
      v = this.host.value(e.expr, true);
    }
    new Transfers(this.host).checkRefined(e, refined, v, taken);
    return v;
  }

  // A new bigint from an operator on two, made by the runtime.
  bigOperate(
    this: Mut<this>,
    op: BinaryOp,
    a: string,
    b: string,
    at: Ref<Span>,
  ): string {
    const result = this.host.temp();
    // Division, powers and shifts may panic, unwinding what the statement holds.
    const call = (cg: Mut<H>, line: string, panics = false) => {
      if (panics) new Transfers(cg).unwinding(`call ptr ${line}`, result);
      else cg.emit(`${result} = call ptr ${line}`);
    };
    switch (op) {
      case "+":
        call(this.host, `@fsh_rt_big_add(ptr ${a}, ptr ${b})`);
        break;
      case "-":
        call(this.host, `@fsh_rt_big_sub(ptr ${a}, ptr ${b})`);
        break;
      case "*":
        call(this.host, `@fsh_rt_big_mul(ptr ${a}, ptr ${b})`);
        break;
      case "/":
      case "%":
        const line2 = `@fsh_rt_big_div(ptr ${a}, ptr ${b}, i32 ${op === "%" ? 1 : 0}, ptr ${this.host.panicAt(at)})`;
        call(this.host, line2, true);
        break;
      case "**":
        const line3 = `@fsh_rt_big_pow(ptr ${a}, ptr ${b}, ptr ${this.host.panicAt(at)})`;
        call(this.host, line3, true);
        break;
      case "<<":
      case ">>":
        const line4 = `@fsh_rt_big_shift(ptr ${a}, ptr ${b}, i32 ${op === ">>" ? 1 : 0}, ptr ${this.host.panicAt(at)})`;
        call(this.host, line4, true);
        break;
      case "&":
      case "|":
      case "^":
        call(
          this.host,
          `@fsh_rt_big_bitwise(ptr ${a}, ptr ${b}, i32 ${["&", "|", "^"].indexOf(op)})`,
        );
        break;
      default:
        assert(false, `internal error: no bigint '${op}'`);
    }
    return result;
  }

  // `Math` on f64 lowers to LLVM's intrinsics or to the runtime's functions; `abs`, `sign`, `min`
  // and `max` keep their numeric type, a float `min` or `max` giving NaN for any NaN and telling
  // -0 from 0, as JavaScript does.
  mathCall(this: Mut<this>, e: Ref<Extract<Expr, { kind: "call" }>>): string {
    const name = (e.callee as Extract<Expr, { kind: "member" }>).name;
    const type = this.host.typeAt(e) as Numeric;
    const t = this.host.llvm(type);
    if (
      (name === "min" || name === "max") &&
      this.host.tables.spreadArgs.has(e.args[0]!)
    )
      return this.spreadMath(e, name, type);
    let args = e.args.map((a) => this.host.value(a, false));
    if (
      !isFloat(type) &&
      (name === "floor" ||
        name === "ceil" ||
        name === "round" ||
        name === "trunc")
    )
      return args[0]!;
    if (type === "f64" && name in MATH_FLOAT) {
      for (let i: usize = 0; i < e.args.length; i++) {
        const from = this.host.tables.typing.lower(
          this.host.referent(this.host.valueType(e.args[i]!)),
        );
        if (isInteger(from)) args[i] = this.cast(args[i]!, from, "f64");
      }
    }
    const r = (cg: Mut<H>) => cg.temp();
    const call = (cg: Mut<H>, fn: string, xs: string[], of: string = t) => {
      const result = r(cg);
      cg.intrinsics.add(`declare ${of} ${fn}(${xs.map(() => of).join(", ")})`);
      cg.emit(
        `${result} = call ${of} ${fn}(${xs.map((x) => `${of} ${x}`).join(", ")})`,
      );
      return result;
    };
    const op = (cg: Mut<H>, line: string) => {
      const result = r(cg);
      cg.emit(`${result} = ${line}`);
      return result;
    };
    if (MATH_INTRINSICS.has(name))
      return call(this.host, `@llvm.${name}.f64`, args);
    if (name === "fround") {
      const narrow = op(this.host, `fptrunc double ${args[0]!} to float`);
      return op(this.host, `fpext float ${narrow} to double`);
    }
    if (name === "f16round") return call(this.host, "@fsh_rt_f16round", args);
    if (name in MATH_FLOAT && name !== "round")
      return call(this.host, `@fsh_math_${name}`, args);
    const x = args[0]!;
    const float = isFloat(type);
    if (name === "imul" || name === "clz32")
      return this.thirtyTwo(name, type, args);
    const number = (n: f64) =>
      float ? floatConstant(n, type as "f32" | "f64") : `${n}`;
    if (name === "round") {
      const down = call(this.host, "@llvm.floor.f64", [x]);
      const line2 = `fcmp oge double ${op(this.host, `fsub double ${x}, ${down}`)}, ${floatConstant(0.5, "f64")}`;
      const up = op(this.host, line2);
      const line3 = `select i1 ${up}, double ${op(this.host, `fadd double ${down}, ${floatConstant(1, "f64")}`)}, double ${down}`;
      const rounded = op(this.host, line3);
      return call(this.host, "@llvm.copysign.f64", [rounded, x]);
    }
    const signed = !float && integerInfo(type as Integer).signed;
    const less = float ? "fcmp olt" : signed ? "icmp slt" : "icmp ult";
    const more = float ? "fcmp ogt" : signed ? "icmp sgt" : "icmp ugt";
    if (name === "abs") {
      if (float) return call(this.host, `@llvm.fabs.${type}`, [x]);
      if (!signed) return x;
      const negative = op(this.host, `icmp slt ${t} ${x}, 0`);
      const [neg, done, start] = [
        this.host.label(),
        this.host.label(),
        this.host.block,
      ];
      this.host.emit(`br i1 ${negative}, label %${neg}, label %${done}`);
      this.host.startBlock(neg);
      const negated = new Lowering(this.host).arithmetic(
        "-",
        "0",
        x,
        { start: e.start, end: e.end },
        type as Integer,
        "negate",
      );
      const from = this.host.block;
      this.host.emit(`br label %${done}`);
      this.host.startBlock(done);
      return op(
        this.host,
        `phi ${t} [ ${x}, %${start} ], [ ${negated}, %${from} ]`,
      );
    }
    if (name === "sign") {
      const zero = float ? x : "0";
      const line4 = `select i1 ${op(this.host, `${less} ${t} ${x}, ${number(0)}`)}, ${t} ${signed || float ? number(-1) : "0"}, ${t} ${zero}`;
      const below = op(this.host, line4);
      const line5 = `select i1 ${op(this.host, `${more} ${t} ${x}, ${number(0)}`)}, ${t} ${number(1)}, ${t} ${below}`;
      return op(this.host, line5);
    }
    return args.reduce((a, b) => this.picked(name, type, a, b));
  }

  // The smaller or larger of two numbers of `type`, as `Math.min` or `Math.max` picks it.
  private picked(
    this: Mut<this>,
    name: string,
    type: Numeric,
    a: string,
    b: string,
  ): string {
    const t = this.host.llvm(type);
    const float = isFloat(type);
    const signed = !float && integerInfo(type as Integer).signed;
    const op = (cg: Mut<H>, line: string) => {
      const result = cg.temp();
      cg.emit(`${result} = ${line}`);
      return result;
    };
    const better =
      name === "min"
        ? float
          ? "fcmp olt"
          : signed
            ? "icmp slt"
            : "icmp ult"
        : float
          ? "fcmp ogt"
          : signed
            ? "icmp sgt"
            : "icmp ugt";
    const line6 = `select i1 ${op(this.host, `${better} ${t} ${a}, ${b}`)}, ${t} ${a}, ${t} ${b}`;
    const pick = op(this.host, line6);
    if (!float) return pick;
    const bits = type === "f32" ? "i32" : "i64";
    const line7 = `${name === "min" ? "or" : "and"} ${bits} ${op(this.host, `bitcast ${t} ${a} to ${bits}`)}, ${op(this.host, `bitcast ${t} ${b} to ${bits}`)}`;
    const joined = op(this.host, line7);
    const line8 = `select i1 ${op(this.host, `fcmp oeq ${t} ${a}, ${b}`)}, ${t} ${op(this.host, `bitcast ${bits} ${joined} to ${t}`)}, ${t} ${pick}`;
    const zeros = op(this.host, line8);
    const line9 = `select i1 ${op(this.host, `fcmp uno ${t} ${a}, ${a}`)}, ${t} ${a}, ${t} ${zeros}`;
    return op(this.host, line9);
  }

  // `Math.min(...xs)` and `Math.max(...xs)` folded over the array their numbers were gathered
  // into. Over no numbers a float one gives Infinity or -Infinity, as JavaScript does; an integer
  // has neither, so it panics, as `reduce` with no initial value does.
  private spreadMath(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    name: string,
    type: Numeric,
  ): string {
    const t = this.host.llvm(type);
    const array = this.host.value(e.args[0]!, false);
    const [data, length] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${data} = extractvalue { ptr, i64, i64 } ${array}, 0`);
    this.host.emit(`${length} = extractvalue { ptr, i64, i64 } ${array}, 1`);
    const [best, index] = [this.host.alloca(t), this.host.alloca("i64")];
    if (isFloat(type)) {
      this.host.emit(
        `store ${t} ${floatConstant(name === "min" ? 1 / 0 : -1 / 0, type as "f32" | "f64")}, ptr ${best}`,
      );
      this.host.emit(`store i64 0, ptr ${index}`);
    } else {
      const [empty, fail, ok] = [
        this.host.temp(),
        this.host.label(),
        this.host.label(),
      ];
      this.host.emit(`${empty} = icmp eq i64 ${length}, 0`);
      this.host.emit(`br i1 ${empty}, label %${fail}, label %${ok}`);
      this.host.startBlock(fail);
      const place = this.host.where({ start: e.start, end: e.end });
      const line = `call void @fsh_rt_panic(ptr ${this.host.cString(`panicked at ${place}:\n'Math.${name}' of no numbers\n`)})`;
      this.transfers().unwinding(line);
      this.host.emit("unreachable");
      this.host.startBlock(ok);
      const first = this.host.temp();
      this.host.emit(`${first} = load ${t}, ptr ${data}`);
      this.host.emit(`store ${t} ${first}, ptr ${best}`);
      this.host.emit(`store i64 1, ptr ${index}`);
    }
    const [head, body, done] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br label %${head}`);
    this.host.startBlock(head);
    const [i, more] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${i} = load i64, ptr ${index}`);
    this.host.emit(`${more} = icmp slt i64 ${i}, ${length}`);
    this.host.emit(`br i1 ${more}, label %${body}, label %${done}`);
    this.host.startBlock(body);
    const [slot, x, so, next] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${slot} = getelementptr ${t}, ptr ${data}, i64 ${i}`);
    this.host.emit(`${x} = load ${t}, ptr ${slot}`);
    this.host.emit(`${so} = load ${t}, ptr ${best}`);
    const kept = this.picked(name, type, so, x);
    this.host.emit(`store ${t} ${kept}, ptr ${best}`);
    this.host.emit(`${next} = add i64 ${i}, 1`);
    this.host.emit(`store i64 ${next}, ptr ${index}`);
    this.host.emit(`br label %${head}`);
    this.host.startBlock(done);
    const result = this.host.temp();
    this.host.emit(`${result} = load ${t}, ptr ${best}`);
    return result;
  }

  // `Math.imul` and `Math.clz32` on each value's 32 bits as ToInt32 reads them: an integer's low
  // bits, a float truncated modulo 2^32 with NaN and the infinities as 0. The result is read back
  // in the arguments' type, signed unless that type is unsigned.
  thirtyTwo(
    this: Mut<this>,
    name: string,
    type: Numeric,
    args: string[],
  ): string {
    const t = this.host.llvm(type);
    const op = (cg: Mut<H>, line: string) => {
      const result = cg.temp();
      cg.emit(`${result} = ${line}`);
      return result;
    };
    const info = isFloat(type) ? undefined : integerInfo(type as Integer);
    let words: string[] = [];
    for (const v of args) {
      if (info === undefined) {
        const d =
          type === "f32" ? op(this.host, `fpext float ${v} to double`) : v;
        this.host.intrinsics.add(
          "declare i64 @llvm.fptosi.sat.i64.f64(double)",
        );
        const wrapped = op(
          this.host,
          `frem double ${d}, ${floatConstant(4294967296, "f64")}`,
        );
        const whole = op(
          this.host,
          `call i64 @llvm.fptosi.sat.i64.f64(double ${wrapped})`,
        );
        words.push(op(this.host, `trunc i64 ${whole} to i32`));
      } else if (info.bits === 32) words.push(v);
      else
        words.push(
          op(
            this.host,
            `${info.bits > 32 ? "trunc" : info.signed ? "sext" : "zext"} ${t} ${v} to i32`,
          ),
        );
    }
    let r: string;
    if (name === "imul")
      r = op(this.host, `mul i32 ${words[0]!}, ${words[1]!}`);
    else {
      this.host.intrinsics.add("declare i32 @llvm.ctlz.i32(i32, i1)");
      r = op(this.host, `call i32 @llvm.ctlz.i32(i32 ${words[0]!}, i1 false)`);
    }
    if (info === undefined) return op(this.host, `sitofp i32 ${r} to ${t}`);
    if (info.bits === 32) return r;
    return op(
      this.host,
      `${info.bits < 32 ? "trunc" : info.signed ? "sext" : "zext"} i32 ${r} to ${t}`,
    );
  }

  // `x.toFixed(digits)`: a float from its exact value, an integer exactly; digits past 100
  // panic, as JavaScript throws a RangeError.
  toFixed(this: Mut<this>, e: Ref<Extract<Expr, { kind: "call" }>>): string {
    const op = (cg: Mut<H>, line: string) => {
      const v = cg.temp();
      cg.emit(`${v} = ${line}`);
      return v;
    };
    const object: Ref<Expr> = (e.callee as Extract<Expr, { kind: "member" }>)
      .object;
    const type = this.host.tables.typing.lower(
      this.host.valueType(object),
    ) as Numeric;
    const x = this.host.value(object, false);
    const digits = e.args.length > 0 ? this.host.value(e.args[0]!, false) : "0";
    if (e.args.length > 0) {
      const op2 = op(this.host, `icmp ugt i64 ${digits}, 100`);
      new Lowering(this.host).panicIf(
        op2,
        "toFixed() digits argument must be between 0 and 100",
        { start: e.args[0]!.start, end: e.args[0]!.end },
      );
    }
    const result = this.host.temp();
    if (isFloat(type)) {
      const wide =
        type === "f32" ? op(this.host, `fpext float ${x} to double`) : x;
      this.host.emit(
        `${result} = call ptr @fsh_rt_to_fixed(double ${wide}, i64 ${digits})`,
      );
    } else {
      // Widened to 128 bits, so every integer prints exactly, a 128-bit one included.
      const { signed, bits } = integerInfo(type as Integer);
      let wide: string;
      if (bits === 128) {
        wide = x;
      } else {
        const line2 = `${signed ? "sext" : "zext"} ${this.host.llvm(type)} ${x} to i128`;
        wide = op(this.host, line2);
      }
      this.host.emit(
        `${result} = call ptr @fsh_rt_int_to_fixed(i128 ${wide}, i32 ${signed ? 1 : 0}, i64 ${digits})`,
      );
    }
    if (!this.host.typed(e))
      this.host.pending.push({ v: result, type: "string" });
    return result;
  }

  // `x.toPrecision(digits)` and `x.toExponential(digits)` on x as a double, as JavaScript holds
  // every number: digits out of range panic, as JavaScript throws a RangeError, but only for a
  // finite x, since NaN and the infinities print before the range is checked. No digits is 0 for
  // toPrecision, which prints String(x), and -1 for toExponential, the fewest that read back as x.
  precisionText(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    name: "toPrecision" | "toExponential",
  ): string {
    const object: Ref<Expr> = (e.callee as Extract<Expr, { kind: "member" }>)
      .object;
    const type = this.host.tables.typing.lower(
      this.host.valueType(object),
    ) as Numeric;
    const x = this.host.value(object, false);
    let wide = x;
    if (type !== "f64") {
      wide = this.host.temp();
      if (type === "f32")
        this.host.emit(`${wide} = fpext float ${x} to double`);
      else
        this.host.emit(
          `${wide} = ${integerInfo(type as Integer).signed ? "sitofp" : "uitofp"} ${this.host.llvm(type)} ${x} to double`,
        );
    }
    const precision = name === "toPrecision";
    let digits = precision ? "0" : "-1";
    if (e.args.length > 0) {
      digits = this.host.value(e.args[0]!, false);
      const low = precision ? 1 : 0;
      const [below, above] = [this.host.temp(), this.host.temp()];
      this.host.emit(`${below} = icmp slt i64 ${digits}, ${low}`);
      this.host.emit(`${above} = icmp sgt i64 ${digits}, 100`);
      const [outside, size, finite, bad] = [
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      this.host.emit(`${outside} = or i1 ${below}, ${above}`);
      this.host.intrinsics.add("declare double @llvm.fabs.f64(double)");
      this.host.emit(`${size} = call double @llvm.fabs.f64(double ${wide})`);
      this.host.emit(`${finite} = fcmp olt double ${size}, 0x7FF0000000000000`);
      this.host.emit(`${bad} = and i1 ${outside}, ${finite}`);
      new Lowering(this.host).panicIf(
        bad,
        `${name}() argument must be between ${low} and 100`,
        { start: e.args[0]!.start, end: e.args[0]!.end },
      );
    }
    const result = this.host.temp();
    this.host.emit(
      `${result} = call ptr @fsh_rt_to_${precision ? "precision" : "exponential"}(double ${wide}, i64 ${digits})`,
    );
    if (!this.host.typed(e))
      this.host.pending.push({ v: result, type: "string" });
    return result;
  }

  // `x.toString(radix?)`: String(x) with no radix, else the runtime's digits, an integer's
  // widened to 128 bits; a radix outside 2 to 36 panics, as JavaScript throws a RangeError.
  numberText(this: Mut<this>, e: Ref<Extract<Expr, { kind: "call" }>>): string {
    const object: Ref<Expr> = (e.callee as Extract<Expr, { kind: "member" }>)
      .object;
    const type = this.host.tables.typing.lower(
      this.host.valueType(object),
    ) as Numeric;
    const x = this.host.value(object, false);
    if (e.args.length === 0) {
      const v = this.host.written(x, type);
      const made =
        this.host.pending.at(-1)?.v === v ? this.host.pending.pop() : undefined;
      if (made !== undefined && !this.host.typed(e))
        this.host.pending.push(made);
      return v;
    }
    const radix = this.host.value(e.args[0]!, false);
    const shifted = this.host.temp();
    this.host.emit(`${shifted} = sub i64 ${radix}, 2`);
    const outside = this.host.temp();
    this.host.emit(`${outside} = icmp ugt i64 ${shifted}, 34`);
    new Lowering(this.host).panicIf(
      outside,
      "toString() radix argument must be between 2 and 36",
      { start: e.args[0]!.start, end: e.args[0]!.end },
    );
    const result = this.host.temp();
    if (isFloat(type)) {
      let wide = x;
      if (type === "f32") {
        wide = this.host.temp();
        this.host.emit(`${wide} = fpext float ${x} to double`);
      }
      this.host.emit(
        `${result} = call ptr @fsh_rt_float_radix(double ${wide}, i32 ${type === "f32" ? 1 : 0}, i64 ${radix})`,
      );
    } else {
      const { signed, bits } = integerInfo(type as Integer);
      let wide = x;
      if (bits < 128) {
        wide = this.host.temp();
        this.host.emit(
          `${wide} = ${signed ? "sext" : "zext"} i${bits} ${x} to i128`,
        );
      }
      this.host.emit(
        `${result} = call ptr @fsh_rt_int_radix(i128 ${wide}, i32 ${signed ? 1 : 0}, i64 ${radix})`,
      );
    }
    if (!this.host.typed(e))
      this.host.pending.push({ v: result, type: "string" });
    return result;
  }

  // `x.checkedAdd(y)` and its kin: checked gives null when the operation overflowed, and
  // overflowing pairs the wrapped value with whether it did, the intrinsic's own `{ iN, i1 }`.
  // A SIMD vector is held as its fixed array is, an LLVM array; its operators move it into an
  // LLVM vector lane by lane, which the optimizer folds away, and back.
  private simdShape(type: Type): {
    lane: string;
    size: usize;
    vector: string;
    array: string;
    float: boolean;
    signed: boolean;
    mask: boolean;
  } {
    const lanes = this.host.tables.typing.simd(type)!;
    const lane = this.host.llvm(lanes.element);
    const signed =
      isInteger(lanes.element) && integerInfo(lanes.element).signed;
    return {
      lane,
      size: lanes.size,
      vector: `<${lanes.size} x ${lane}>`,
      array: this.host.llvm(type),
      float: isFloat(lanes.element),
      signed,
      mask: lanes.element === "boolean",
    };
  }

  private toVector(
    this: Mut<this>,
    array: string,
    s: Ref<{ lane: string; size: usize; vector: string; array: string }>,
  ): string {
    let v = "undef";
    for (let k: usize = 0; k < s.size; k++) {
      const part = this.host.temp();
      this.host.emit(`${part} = extractvalue ${s.array} ${array}, ${k}`);
      const next = this.host.temp();
      this.host.emit(
        `${next} = insertelement ${s.vector} ${v}, ${s.lane} ${part}, i64 ${k}`,
      );
      v = next;
    }
    return v;
  }

  private fromVector(
    this: Mut<this>,
    vector: string,
    s: Ref<{ lane: string; size: usize; vector: string; array: string }>,
  ): string {
    let a = "undef";
    for (let k: usize = 0; k < s.size; k++) {
      const part = this.host.temp();
      this.host.emit(
        `${part} = extractelement ${s.vector} ${vector}, i64 ${k}`,
      );
      const next = this.host.temp();
      this.host.emit(
        `${next} = insertvalue ${s.array} ${a}, ${s.lane} ${part}, ${k}`,
      );
      a = next;
    }
    return a;
  }

  // `-v`, `~v` and `!m`, lane by lane.
  simdUnary(this: Mut<this>, op: string, operand: string, type: Type): string {
    const s = this.simdShape(type);
    const v = this.toVector(operand, s);
    const r = this.host.temp();
    if (op === "-" && s.float) this.host.emit(`${r} = fneg ${s.vector} ${v}`);
    else if (op === "-")
      this.host.emit(`${r} = sub ${s.vector} zeroinitializer, ${v}`);
    else {
      const ones = this.simdSplat(s, s.mask ? "true" : "-1");
      this.host.emit(`${r} = xor ${s.vector} ${v}, ${ones}`);
    }
    return this.fromVector(r, s);
  }

  private simdSplat(
    s: Ref<{ lane: string; size: usize }>,
    value: string,
  ): string {
    return `<${Array.from({ length: s.size }, () => `${s.lane} ${value}`).join(", ")}>`;
  }

  // A binary operator on two vectors of one type: lane-wise arithmetic, integer lanes wrapping, or
  // `===` and `!==` over every lane.
  simdBinary(
    this: Mut<this>,
    op: string,
    left: string,
    right: string,
    type: Type,
  ): string {
    const s = this.simdShape(type);
    const a = this.toVector(left, s);
    const b = this.toVector(right, s);
    const r = this.host.temp();
    if (op === "===" || op === "!==") {
      const lanes = this.host.temp();
      this.host.emit(
        `${lanes} = ${s.float ? "fcmp oeq" : "icmp eq"} ${s.vector} ${a}, ${b}`,
      );
      this.host.intrinsics.add(
        `declare i1 @llvm.vector.reduce.and.v${s.size}i1(<${s.size} x i1>)`,
      );
      this.host.emit(
        `${r} = call i1 @llvm.vector.reduce.and.v${s.size}i1(<${s.size} x i1> ${lanes})`,
      );
      if (op === "===") return r;
      const not = this.host.temp();
      this.host.emit(`${not} = xor i1 ${r}, true`);
      return not;
    }
    const float = new Map<string, string>([
      ["+", "fadd"],
      ["-", "fsub"],
      ["*", "fmul"],
      ["/", "fdiv"],
      ["%", "frem"],
    ]);
    const integer = new Map<string, string>([
      ["+", "add"],
      ["-", "sub"],
      ["*", "mul"],
      ["&", "and"],
      ["|", "or"],
      ["^", "xor"],
    ]);
    const instruction = (s.float ? float : integer).get(op)!;
    this.host.emit(`${r} = ${instruction} ${s.vector} ${a}, ${b}`);
    return this.fromVector(r, s);
  }

  // The intrinsic suffix of an LLVM vector type, as `v4f32`.
  private vectorSuffix(
    s: Ref<{ lane: string; size: usize; float: boolean }>,
  ): string {
    return `v${s.size}${s.lane === "float" ? "f32" : s.lane === "double" ? "f64" : s.lane}`;
  }

  // A SIMD constructor or method the checker recorded, by its operation.
  simdCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    op: string,
  ): string {
    const type = this.host.typeAt(e)!;
    if (op === "make" || op === "splat") {
      const s = this.simdShape(type);
      let lanes: string[] = [];
      for (const a of e.args) lanes.push(this.host.value(a, false));
      let made = "undef";
      for (let k: usize = 0; k < s.size; k++) {
        const next = this.host.temp();
        this.host.emit(
          `${next} = insertvalue ${s.array} ${made}, ${s.lane} ${lanes[op === "make" ? k : 0]!}, ${k}`,
        );
        made = next;
      }
      return made;
    }
    const callee: Ref<Expr> = e.callee;
    if (callee.kind !== "member") return "";
    const vectorType = this.host.tables.typing.lower(
      this.host.valueType(callee.object),
    );
    const s = this.simdShape(vectorType);
    const receiver = this.host.value(callee.object, false);
    // A fixed array of the same lanes is laid out alike.
    if (op === "toArray") return receiver;
    const v = this.toVector(receiver, s);
    const r = this.host.temp();
    const suffix = this.vectorSuffix(s);
    if (op === "any" || op === "all") {
      const name = `llvm.vector.reduce.${op === "any" ? "or" : "and"}.${suffix}`;
      this.host.intrinsics.add(`declare i1 @${name}(${s.vector})`);
      this.host.emit(`${r} = call i1 @${name}(${s.vector} ${v})`);
      return r;
    }
    if (op === "sum" || op === "min" || op === "max") {
      const which =
        op === "sum"
          ? s.float
            ? "fadd"
            : "add"
          : s.float
            ? op === "min"
              ? "fmin"
              : "fmax"
            : `${s.signed ? "s" : "u"}${op}`;
      const name = `llvm.vector.reduce.${which}.${suffix}`;
      if (op === "sum" && s.float) {
        this.host.intrinsics.add(
          `declare ${s.lane} @${name}(${s.lane}, ${s.vector})`,
        );
        this.host.emit(
          `${r} = call ${s.lane} @${name}(${s.lane} -0.0, ${s.vector} ${v})`,
        );
      } else {
        this.host.intrinsics.add(`declare ${s.lane} @${name}(${s.vector})`);
        this.host.emit(`${r} = call ${s.lane} @${name}(${s.vector} ${v})`);
      }
      return r;
    }
    if (op === "select") {
      const chosen = this.simdShape(type);
      const first = this.host.value(e.args[0]!, false);
      const second = this.host.value(e.args[1]!, false);
      const a = this.toVector(first, chosen);
      const b = this.toVector(second, chosen);
      this.host.emit(
        `${r} = select ${s.vector} ${v}, ${chosen.vector} ${a}, ${chosen.vector} ${b}`,
      );
      return this.fromVector(r, chosen);
    }
    const given = this.host.value(e.args[0]!, false);
    const other = this.toVector(given, s);
    const floats = new Map<string, string>([
      ["lt", "olt"],
      ["le", "ole"],
      ["gt", "ogt"],
      ["ge", "oge"],
      ["eq", "oeq"],
      ["ne", "une"],
    ]);
    const ints = new Map<string, string>([
      ["lt", "lt"],
      ["le", "le"],
      ["gt", "gt"],
      ["ge", "ge"],
    ]);
    const cond = s.float
      ? `fcmp ${floats.get(op)!}`
      : op === "eq" || op === "ne"
        ? `icmp ${op}`
        : `icmp ${s.signed ? "s" : "u"}${ints.get(op)!}`;
    this.host.emit(`${r} = ${cond} ${s.vector} ${v}, ${other}`);
    const mask = this.simdShape(type);
    return this.fromVector(r, mask);
  }

  integerMethodCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
  ): string {
    const callee: Ref<Expr> = e.callee;
    if (callee.kind !== "member") return "";
    const type = this.host.tables.typing.lower(
      this.host.valueType(callee.object),
    ) as Integer;
    const method = integerMethod(callee.name)!;
    const [family, operation] = method;
    const a = this.host.value(callee.object, false);
    const chosen = e.args.length > 0 ? this.host.value(e.args[0]!, false) : "";
    const [v, over] = new Lowering(this.host).method(
      family,
      operation,
      a,
      chosen,
      { start: e.start, end: e.end },
      type,
    );
    const t = this.host.llvm(type);
    const result = this.host.temp();
    if (family === "checked") {
      const option = this.host.tables.typing.unionType([type, "null"]);
      const line = `${result} = select i1 ${over!}, ${this.host.llvm(option)} ${this.host.convert("zeroinitializer", "null", option)}, ${this.host.llvm(option)} ${this.host.convert(v, type, option)}`;
      this.host.emit(line);
      return result;
    }
    if (family !== "overflowing") return v;
    const pair = this.host.temp();
    const pairType = this.host.valueType(e) as ObjectType;
    const tuple = this.host.llvm(pairType);
    this.host.emit(
      `${pair} = insertvalue ${tuple} undef, ${t} ${v}, ${this.host.tables.typing.fieldPath(pairType, "0").join(", ")}`,
    );
    this.host.emit(
      `${result} = insertvalue ${tuple} ${pair}, i1 ${over!}, ${this.host.tables.typing.fieldPath(pairType, "1").join(", ")}`,
    );
    return result;
  }

  // Bit operations on any integer width, each lowered to LLVM's intrinsic on x's own width: a
  // zero input counts the whole width, a rotation's amount is taken modulo the width by the
  // funnel shift, and an 8-bit byte swap is x itself. Handles both free-function calls and
  // integer method calls.
  bitCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    name: string,
  ): string {
    const rotate = name === "rotateLeft" || name === "rotateRight";
    const callee: Ref<Expr> = e.callee;
    const method =
      callee.kind === "member" && e.args.length === (rotate ? 1 : 0);
    const target: Ref<Expr> =
      callee.kind === "member" && e.args.length === (rotate ? 1 : 0)
        ? callee.object
        : e.args[0]!;
    const type = this.host.tables.typing.lower(
      this.host.valueType(target),
    ) as Integer;
    const { bits } = integerInfo(type);
    const ty = `i${bits}`;
    const x = this.host.value(target, false);
    const result = this.host.temp();
    if (rotate) {
      const by: Ref<Expr> = method ? e.args[0]! : e.args[1]!;
      const n = this.host.value(by, false);
      let amount = n;
      if (bits !== 32) {
        amount = this.host.temp();
        this.host.emit(
          `${amount} = ${bits < 32 ? "trunc" : "zext"} i32 ${n} to ${ty}`,
        );
      }
      const fn = name === "rotateLeft" ? "fshl" : "fshr";
      this.host.intrinsics.add(
        `declare ${ty} @llvm.${fn}.${ty}(${ty}, ${ty}, ${ty})`,
      );
      this.host.emit(
        `${result} = call ${ty} @llvm.${fn}.${ty}(${ty} ${x}, ${ty} ${x}, ${ty} ${amount})`,
      );
      return result;
    }
    if (name === "swapBytes") {
      if (bits === 8) return x;
      this.host.intrinsics.add(`declare ${ty} @llvm.bswap.${ty}(${ty})`);
      this.host.emit(`${result} = call ${ty} @llvm.bswap.${ty}(${ty} ${x})`);
      return result;
    }
    const count = this.host.temp();
    if (name === "countOnes") {
      this.host.intrinsics.add(`declare ${ty} @llvm.ctpop.${ty}(${ty})`);
      this.host.emit(`${count} = call ${ty} @llvm.ctpop.${ty}(${ty} ${x})`);
    } else {
      const fn = name === "leadingZeros" ? "ctlz" : "cttz";
      this.host.intrinsics.add(`declare ${ty} @llvm.${fn}.${ty}(${ty}, i1)`);
      this.host.emit(
        `${count} = call ${ty} @llvm.${fn}.${ty}(${ty} ${x}, i1 false)`,
      );
    }
    if (bits === 32) return count;
    this.host.emit(
      `${result} = ${bits < 32 ? "zext" : "trunc"} ${ty} ${count} to i32`,
    );
    return result;
  }

  // Branch-hint intrinsics: `likely(c)` -> `@llvm.expect.i1(c, true)`, `unlikely(c)` ->
  // `@llvm.expect.i1(c, false)`, and `assume(c)` -> `@llvm.assume(c)`.
  hintCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    name: string,
  ): string | undefined {
    const cond = this.host.value(e.args[0]!, false);
    if (name === "assume") {
      this.host.intrinsics.add("declare void @llvm.assume(i1)");
      this.host.emit(`call void @llvm.assume(i1 ${cond})`);
      return undefined;
    }
    this.host.intrinsics.add("declare i1 @llvm.expect.i1(i1, i1)");
    const result = this.host.temp();
    this.host.emit(
      `${result} = call i1 @llvm.expect.i1(i1 ${cond}, i1 ${name === "likely" ? "true" : "false"})`,
    );
    return result;
  }

  // Loop `invariant(cond)` runtime check (elided in release builds when statically proved).
  invariantCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
  ): undefined {
    if (
      this.host.release &&
      this.host.tables.verifiedContracts.has(this.host.current)
    )
      return undefined;
    const text = this.host.tables.loopInvariants.get(e)!;
    const holds = this.host.value(e.args[0]!, false);
    const [fail, ok] = [this.host.label(), this.host.label()];
    this.host.emit(`br i1 ${holds}, label %${ok}, label %${fail}`);
    this.host.startBlock(fail);
    const place = this.host.where({ start: e.start, end: e.end });
    const line = `call void @fsh_rt_panic(ptr ${this.host.cString(`panicked at ${place}:\ncontract failed (invariant): ${text}\n`)})`;
    this.transfers().unwinding(line);
    this.host.emit("unreachable");
    this.host.startBlock(ok);
    return undefined;
  }

  // Hardware crypto intrinsics (AES, carry-less multiply, SHA-256) and constant-time primitives
  // from std:crypto_intrinsics. Returns undefined when the current target has no hardware lowering
  // (or for non-scalar generic types), letting codegen fall back to the portable Fish body.
  cryptoCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    name: string,
  ): string | undefined {
    const ret = this.host.tables.typing.lower(this.host.typeAt(e)!);
    const arch = this.host.targetArch;
    if (name === "declassify") {
      if (isInteger(ret) || ret === "boolean")
        return this.host.value(e.args[0]!, false);
      return undefined;
    }
    if (name === "ctBarrier") {
      if (arch === "other") return undefined;
      if (ret === "boolean") {
        const v = this.host.value(e.args[0]!, false);
        const w = this.host.temp();
        const b = this.host.temp();
        const r = this.host.temp();
        this.host.emit(`${w} = zext i1 ${v} to i8`);
        this.host.emit(`${b} = call i8 asm "", "=r,0"(i8 ${w})`);
        this.host.emit(`${r} = trunc i8 ${b} to i1`);
        return r;
      }
      if (isInteger(ret)) {
        const { bits } = integerInfo(ret as Integer);
        if (bits > 64) return undefined;
        const ty = `i${bits}`;
        const v = this.host.value(e.args[0]!, false);
        const r = this.host.temp();
        this.host.emit(`${r} = call ${ty} asm "", "=r,0"(${ty} ${v})`);
        return r;
      }
      return undefined;
    }
    if (name === "ctSelect") {
      if (ret === "boolean") {
        const cond = this.host.value(e.args[0]!, false);
        const a = this.host.value(e.args[1]!, false);
        const b = this.host.value(e.args[2]!, false);
        const a8 = this.host.temp();
        const b8 = this.host.temp();
        const m0 = this.host.temp();
        this.host.emit(`${a8} = zext i1 ${a} to i8`);
        this.host.emit(`${b8} = zext i1 ${b} to i8`);
        this.host.emit(`${m0} = sext i1 ${cond} to i8`);
        let m = m0;
        if (arch !== "other") {
          m = this.host.temp();
          this.host.emit(`${m} = call i8 asm "", "=r,0"(i8 ${m0})`);
        }
        const nm = this.host.temp();
        const pa = this.host.temp();
        const pb = this.host.temp();
        const or8 = this.host.temp();
        const r = this.host.temp();
        this.host.emit(`${nm} = xor i8 ${m}, -1`);
        this.host.emit(`${pa} = and i8 ${a8}, ${m}`);
        this.host.emit(`${pb} = and i8 ${b8}, ${nm}`);
        this.host.emit(`${or8} = or i8 ${pa}, ${pb}`);
        this.host.emit(`${r} = trunc i8 ${or8} to i1`);
        return r;
      }
      if (isInteger(ret)) {
        const { bits } = integerInfo(ret as Integer);
        const cond = this.host.value(e.args[0]!, false);
        const a = this.host.value(e.args[1]!, false);
        const b = this.host.value(e.args[2]!, false);
        if (bits === 128) {
          const m64 = this.host.temp();
          this.host.emit(`${m64} = sext i1 ${cond} to i64`);
          let b64 = m64;
          if (arch !== "other") {
            b64 = this.host.temp();
            this.host.emit(`${b64} = call i64 asm "", "=r,0"(i64 ${m64})`);
          }
          const m = this.host.temp();
          const nm = this.host.temp();
          const pa = this.host.temp();
          const pb = this.host.temp();
          const r = this.host.temp();
          this.host.emit(`${m} = sext i64 ${b64} to i128`);
          this.host.emit(`${nm} = xor i128 ${m}, -1`);
          this.host.emit(`${pa} = and i128 ${a}, ${m}`);
          this.host.emit(`${pb} = and i128 ${b}, ${nm}`);
          this.host.emit(`${r} = or i128 ${pa}, ${pb}`);
          return r;
        }
        if (bits > 64) return undefined;
        const ty = `i${bits}`;
        const m0 = this.host.temp();
        this.host.emit(`${m0} = sext i1 ${cond} to ${ty}`);
        let m = m0;
        if (arch !== "other") {
          m = this.host.temp();
          this.host.emit(`${m} = call ${ty} asm "", "=r,0"(${ty} ${m0})`);
        }
        const nm = this.host.temp();
        const pa = this.host.temp();
        const pb = this.host.temp();
        const r = this.host.temp();
        this.host.emit(`${nm} = xor ${ty} ${m}, -1`);
        this.host.emit(`${pa} = and ${ty} ${a}, ${m}`);
        this.host.emit(`${pb} = and ${ty} ${b}, ${nm}`);
        this.host.emit(`${r} = or ${ty} ${pa}, ${pb}`);
        return r;
      }
      const lanes = this.host.tables.typing.simd(ret);
      if (lanes !== undefined && isInteger(lanes.element)) {
        const shape = this.simdShape(ret);
        const cond = this.host.value(e.args[0]!, false);
        const aVal = this.host.value(e.args[1]!, false);
        const a = this.toVector(aVal, shape);
        const bVal = this.host.value(e.args[2]!, false);
        const b = this.toVector(bVal, shape);
        const m0 = this.host.temp();
        this.host.emit(`${m0} = sext i1 ${cond} to ${shape.lane}`);
        let ms = m0;
        if (arch !== "other") {
          ms = this.host.temp();
          this.host.emit(
            `${ms} = call ${shape.lane} asm "", "=r,0"(${shape.lane} ${m0})`,
          );
        }
        const ins = this.host.temp();
        const vm = this.host.temp();
        const vnm = this.host.temp();
        const pa = this.host.temp();
        const pb = this.host.temp();
        const r = this.host.temp();
        this.host.emit(
          `${ins} = insertelement ${shape.vector} undef, ${shape.lane} ${ms}, i32 0`,
        );
        this.host.emit(
          `${vm} = shufflevector ${shape.vector} ${ins}, ${shape.vector} poison, <${shape.size} x i32> zeroinitializer`,
        );
        this.host.emit(
          `${vnm} = xor ${shape.vector} ${vm}, ${this.simdSplat(shape, "-1")}`,
        );
        this.host.emit(`${pa} = and ${shape.vector} ${a}, ${vm}`);
        this.host.emit(`${pb} = and ${shape.vector} ${b}, ${vnm}`);
        this.host.emit(`${r} = or ${shape.vector} ${pa}, ${pb}`);
        return this.fromVector(r, shape);
      }
      return undefined;
    }
    if (arch !== "aarch64" && arch !== "x86_64") return undefined;
    if (
      name === "aesEnc" ||
      name === "aesEncLast" ||
      name === "aesDec" ||
      name === "aesDecLast" ||
      name === "aesImc"
    ) {
      const shape = this.simdShape(ret);
      const stVal = this.host.value(e.args[0]!, false);
      const st = this.toVector(stVal, shape);
      this.host.targetFeatures.add("+aes");
      if (arch === "aarch64") {
        if (name === "aesImc") {
          this.host.intrinsics.add(
            "declare <16 x i8> @llvm.aarch64.crypto.aesimc(<16 x i8>)",
          );
          const r = this.host.temp();
          this.host.emit(
            `${r} = call <16 x i8> @llvm.aarch64.crypto.aesimc(<16 x i8> ${st})`,
          );
          return this.fromVector(r, shape);
        }
        const rkVal = this.host.value(e.args[1]!, false);
        const rk = this.toVector(rkVal, shape);
        const enc = name === "aesEnc" || name === "aesEncLast";
        const last = name === "aesEncLast" || name === "aesDecLast";
        const op1 = enc ? "aese" : "aesd";
        this.host.intrinsics.add(
          `declare <16 x i8> @llvm.aarch64.crypto.${op1}(<16 x i8>, <16 x i8>)`,
        );
        const t1 = this.host.temp();
        this.host.emit(
          `${t1} = call <16 x i8> @llvm.aarch64.crypto.${op1}(<16 x i8> ${st}, <16 x i8> zeroinitializer)`,
        );
        let t2 = t1;
        if (!last) {
          const op2 = enc ? "aesmc" : "aesimc";
          this.host.intrinsics.add(
            `declare <16 x i8> @llvm.aarch64.crypto.${op2}(<16 x i8>)`,
          );
          t2 = this.host.temp();
          this.host.emit(
            `${t2} = call <16 x i8> @llvm.aarch64.crypto.${op2}(<16 x i8> ${t1})`,
          );
        }
        const r = this.host.temp();
        this.host.emit(`${r} = xor <16 x i8> ${t2}, ${rk}`);
        return this.fromVector(r, shape);
      }
      // x86-64 AES-NI
      const s2 = this.host.temp();
      this.host.emit(`${s2} = bitcast <16 x i8> ${st} to <2 x i64>`);
      const r2 = this.host.temp();
      if (name === "aesImc") {
        this.host.intrinsics.add(
          "declare <2 x i64> @llvm.x86.aesni.aesimc(<2 x i64>)",
        );
        this.host.emit(
          `${r2} = call <2 x i64> @llvm.x86.aesni.aesimc(<2 x i64> ${s2})`,
        );
      } else {
        const rkVal = this.host.value(e.args[1]!, false);
        const rk = this.toVector(rkVal, shape);
        const k2 = this.host.temp();
        this.host.emit(`${k2} = bitcast <16 x i8> ${rk} to <2 x i64>`);
        const fn =
          name === "aesEnc"
            ? "aesenc"
            : name === "aesEncLast"
              ? "aesenclast"
              : name === "aesDec"
                ? "aesdec"
                : "aesdeclast";
        this.host.intrinsics.add(
          `declare <2 x i64> @llvm.x86.aesni.${fn}(<2 x i64>, <2 x i64>)`,
        );
        this.host.emit(
          `${r2} = call <2 x i64> @llvm.x86.aesni.${fn}(<2 x i64> ${s2}, <2 x i64> ${k2})`,
        );
      }
      const r = this.host.temp();
      this.host.emit(`${r} = bitcast <2 x i64> ${r2} to <16 x i8>`);
      return this.fromVector(r, shape);
    }
    if (name === "clmul64") {
      const shape = this.simdShape(ret);
      const a = this.host.value(e.args[0]!, false);
      const b = this.host.value(e.args[1]!, false);
      if (arch === "aarch64") {
        this.host.targetFeatures.add("+aes");
        this.host.intrinsics.add(
          "declare <16 x i8> @llvm.aarch64.neon.pmull64(i64, i64)",
        );
        const p = this.host.temp();
        const r = this.host.temp();
        this.host.emit(
          `${p} = call <16 x i8> @llvm.aarch64.neon.pmull64(i64 ${a}, i64 ${b})`,
        );
        this.host.emit(`${r} = bitcast <16 x i8> ${p} to <2 x i64>`);
        return this.fromVector(r, shape);
      }
      this.host.targetFeatures.add("+pclmul");
      this.host.intrinsics.add(
        "declare <2 x i64> @llvm.x86.pclmulqdq(<2 x i64>, <2 x i64>, i8)",
      );
      const va = this.host.temp();
      const vb = this.host.temp();
      const r = this.host.temp();
      this.host.emit(
        `${va} = insertelement <2 x i64> zeroinitializer, i64 ${a}, i32 0`,
      );
      this.host.emit(
        `${vb} = insertelement <2 x i64> zeroinitializer, i64 ${b}, i32 0`,
      );
      this.host.emit(
        `${r} = call <2 x i64> @llvm.x86.pclmulqdq(<2 x i64> ${va}, <2 x i64> ${vb}, i8 0)`,
      );
      return this.fromVector(r, shape);
    }
    if (
      name === "sha256Hash" ||
      name === "sha256Hash2" ||
      name === "sha256Schedule0" ||
      name === "sha256Schedule1"
    ) {
      const shape = this.simdShape(ret);
      if (arch === "aarch64") {
        this.host.targetFeatures.add("+sha2");
        if (name === "sha256Schedule0") {
          const w0Val = this.host.value(e.args[0]!, false);
          const w0 = this.toVector(w0Val, shape);
          const w1Val = this.host.value(e.args[1]!, false);
          const w1 = this.toVector(w1Val, shape);
          this.host.intrinsics.add(
            "declare <4 x i32> @llvm.aarch64.crypto.sha256su0(<4 x i32>, <4 x i32>)",
          );
          const r = this.host.temp();
          this.host.emit(
            `${r} = call <4 x i32> @llvm.aarch64.crypto.sha256su0(<4 x i32> ${w0}, <4 x i32> ${w1})`,
          );
          return this.fromVector(r, shape);
        }
        const a0Val = this.host.value(e.args[0]!, false);
        const a0 = this.toVector(a0Val, shape);
        const a1Val = this.host.value(e.args[1]!, false);
        const a1 = this.toVector(a1Val, shape);
        const a2Val = this.host.value(e.args[2]!, false);
        const a2 = this.toVector(a2Val, shape);
        const fn =
          name === "sha256Hash"
            ? "sha256h"
            : name === "sha256Hash2"
              ? "sha256h2"
              : "sha256su1";
        this.host.intrinsics.add(
          `declare <4 x i32> @llvm.aarch64.crypto.${fn}(<4 x i32>, <4 x i32>, <4 x i32>)`,
        );
        const r = this.host.temp();
        this.host.emit(
          `${r} = call <4 x i32> @llvm.aarch64.crypto.${fn}(<4 x i32> ${a0}, <4 x i32> ${a1}, <4 x i32> ${a2})`,
        );
        return this.fromVector(r, shape);
      }
      // x86-64 SHA-NI
      this.host.targetFeatures.add("+sha");
      this.host.targetFeatures.add("+sse4.1");
      if (name === "sha256Schedule0") {
        const w0Val = this.host.value(e.args[0]!, false);
        const w0 = this.toVector(w0Val, shape);
        const w1Val = this.host.value(e.args[1]!, false);
        const w1 = this.toVector(w1Val, shape);
        this.host.intrinsics.add(
          "declare <4 x i32> @llvm.x86.sha256msg1(<4 x i32>, <4 x i32>)",
        );
        const r = this.host.temp();
        this.host.emit(
          `${r} = call <4 x i32> @llvm.x86.sha256msg1(<4 x i32> ${w0}, <4 x i32> ${w1})`,
        );
        return this.fromVector(r, shape);
      }
      if (name === "sha256Schedule1") {
        const w0Val = this.host.value(e.args[0]!, false);
        const w0 = this.toVector(w0Val, shape);
        const w2Val = this.host.value(e.args[1]!, false);
        const w2 = this.toVector(w2Val, shape);
        const w3Val = this.host.value(e.args[2]!, false);
        const w3 = this.toVector(w3Val, shape);
        this.host.intrinsics.add(
          "declare <4 x i32> @llvm.x86.sha256msg2(<4 x i32>, <4 x i32>)",
        );
        const w9 = this.host.temp();
        const sum = this.host.temp();
        const r = this.host.temp();
        this.host.emit(
          `${w9} = shufflevector <4 x i32> ${w2}, <4 x i32> ${w3}, <4 x i32> <i32 1, i32 2, i32 3, i32 4>`,
        );
        this.host.emit(`${sum} = add <4 x i32> ${w0}, ${w9}`);
        this.host.emit(
          `${r} = call <4 x i32> @llvm.x86.sha256msg2(<4 x i32> ${sum}, <4 x i32> ${w3})`,
        );
        return this.fromVector(r, shape);
      }
      const a0Val = this.host.value(e.args[0]!, false);
      const a0 = this.toVector(a0Val, shape);
      const a1Val = this.host.value(e.args[1]!, false);
      const a1 = this.toVector(a1Val, shape);
      const wkVal = this.host.value(e.args[2]!, false);
      const wk = this.toVector(wkVal, shape);
      const abcd = name === "sha256Hash" ? a0 : a1;
      const efgh = name === "sha256Hash" ? a1 : a0;
      this.host.intrinsics.add(
        "declare <4 x i32> @llvm.x86.sha256rnds2(<4 x i32>, <4 x i32>, <4 x i32>)",
      );
      const abef = this.host.temp();
      const cdgh = this.host.temp();
      const s1 = this.host.temp();
      const wkHi = this.host.temp();
      const s2 = this.host.temp();
      const r = this.host.temp();
      this.host.emit(
        `${abef} = shufflevector <4 x i32> ${efgh}, <4 x i32> ${abcd}, <4 x i32> <i32 1, i32 0, i32 5, i32 4>`,
      );
      this.host.emit(
        `${cdgh} = shufflevector <4 x i32> ${efgh}, <4 x i32> ${abcd}, <4 x i32> <i32 3, i32 2, i32 7, i32 6>`,
      );
      this.host.emit(
        `${s1} = call <4 x i32> @llvm.x86.sha256rnds2(<4 x i32> ${cdgh}, <4 x i32> ${abef}, <4 x i32> ${wk})`,
      );
      this.host.emit(
        `${wkHi} = shufflevector <4 x i32> ${wk}, <4 x i32> zeroinitializer, <4 x i32> <i32 2, i32 3, i32 4, i32 5>`,
      );
      this.host.emit(
        `${s2} = call <4 x i32> @llvm.x86.sha256rnds2(<4 x i32> ${abef}, <4 x i32> ${s1}, <4 x i32> ${wkHi})`,
      );
      if (name === "sha256Hash") {
        this.host.emit(
          `${r} = shufflevector <4 x i32> ${s2}, <4 x i32> ${s1}, <4 x i32> <i32 3, i32 2, i32 7, i32 6>`,
        );
      } else {
        this.host.emit(
          `${r} = shufflevector <4 x i32> ${s2}, <4 x i32> ${s1}, <4 x i32> <i32 1, i32 0, i32 5, i32 4>`,
        );
      }
      return this.fromVector(r, shape);
    }
    return undefined;
  }

  // `u8.from(x)` and `u8.saturate(x)`: x fits when converting it there and back gives x again
  // and, between signednesses, neither side is negative; a value that doesn't fit is null, or the
  // bound on its side.
  integerConversion(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
  ): string {
    const callee: Ref<Expr> = e.callee;
    if (callee.kind !== "member") return "";
    const from = this.host.tables.typing.lower(
      this.host.valueType(e.args[0]!),
    ) as Integer;
    const to = integerNamed(
      callee.object.kind === "ident" ? callee.object.name : "",
    )!;
    const v = this.host.value(e.args[0]!, false);
    const r = this.cast(v, from, to);
    const back = this.cast(r, to, from);
    let fits = this.host.temp();
    this.host.emit(`${fits} = icmp eq ${this.host.llvm(from)} ${back}, ${v}`);
    const [x, y] = [integerInfo(from).signed, integerInfo(to).signed];
    if (x !== y) {
      const [sign, both] = [this.host.temp(), this.host.temp()];
      this.host.emit(
        x
          ? `${sign} = icmp sge ${this.host.llvm(from)} ${v}, 0`
          : `${sign} = icmp sge ${this.host.llvm(to)} ${r}, 0`,
      );
      this.host.emit(`${both} = and i1 ${fits}, ${sign}`);
      fits = both;
    }
    const result = this.host.temp();
    if (callee.name === "from") {
      const option = this.host.tables.typing.unionType([to, "null"]);
      const [some, none] = [
        this.host.convert(r, to, option),
        this.host.convert("zeroinitializer", "null", option),
      ];
      this.host.emit(
        `${result} = select i1 ${fits}, ${this.host.llvm(option)} ${some}, ${this.host.llvm(option)} ${none}`,
      );
      return result;
    }
    // Only a negative x can fall below the range.
    const [min, max] = range(to);
    let low = "false";
    if (x) {
      low = this.host.temp();
      this.host.emit(`${low} = icmp slt ${this.host.llvm(from)} ${v}, 0`);
    }
    const bound = this.host.temp();
    this.host.emit(
      `${bound} = select i1 ${low}, ${this.host.llvm(to)} ${min}, ${this.host.llvm(to)} ${y ? max : -1n}`,
    );
    this.host.emit(
      `${result} = select i1 ${fits}, ${this.host.llvm(to)} ${r}, ${this.host.llvm(to)} ${bound}`,
    );
    return result;
  }

  // `f64.toBits(x)`, `f64.fromBits(bits)`, `f32.toBits(x)` and `f32.fromBits(bits)`: raw IEEE 754
  // bitcasts between floats and unsigned integers of the same width.
  floatBits(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    op: "f64ToBits" | "f64FromBits" | "f32ToBits" | "f32FromBits",
  ): string {
    const v = this.host.value(e.args[0]!, false);
    const result = this.host.temp();
    const cast =
      op === "f64ToBits"
        ? `bitcast double ${v} to i64`
        : op === "f64FromBits"
          ? `bitcast i64 ${v} to double`
          : op === "f32ToBits"
            ? `bitcast float ${v} to i32`
            : `bitcast i32 ${v} to float`;
    this.host.emit(`${result} = ${cast}`);
    return result;
  }

  // An assertion: a panic at the call when it is false, giving its message, or else
  // `assertion failed: `, its condition as written and, as power-assert shows them, the values its
  // parts had. Each part's value is kept as it runs and laid out only on failure, as is the message,
  // as Rust's is.
  assertCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
  ): undefined {
    const text = this.host.tables.asserts.get(e)!;
    const kept: Kept[] =
      e.args.length > 1 ? [] : this.recorded(e.args[0]!, text);
    const holds = this.host.value(e.args[0]!, false);
    this.host.recording = new Map<usize, Recording>();
    const [fail, ok] = [this.host.label(), this.host.label()];
    this.host.emit(`br i1 ${holds}, label %${ok}, label %${fail}`);
    this.host.startBlock(fail);
    if (e.args.length > 1) {
      // The message is handed over owned, and what making it left pending released first.
      const mark = this.host.pending.length;
      const message = this.transfers().owned(e.args[1]!);
      this.transfers().settle(mark);
      const line = `call void @fsh_rt_panic_assert(ptr ${this.host.panicAt({ start: e.start, end: e.end })}, ptr ${message})`;
      this.transfers().unwinding(line);
    } else if (kept.length > 0) {
      this.powerPanic({ start: e.start, end: e.end }, text, kept);
    } else {
      const panicPlace = this.host.where({ start: e.start, end: e.end });
      const line2 = `call void @fsh_rt_panic(ptr ${this.host.cString(`panicked at ${panicPlace}:\nassertion failed: ${text}\n`)})`;
      this.transfers().unwinding(line2);
    }
    this.host.emit("unreachable");
    this.host.startBlock(ok);
    return undefined;
  }

  // The parts of an assertion's condition whose values its failure shows, in the order they sit,
  // each given a slot its value is kept in as it runs and a flag saying it ran. A part shown is a
  // number or a boolean, or a variable or its field that the condition only reads, which is still
  // whole when the assertion fails. None is shown for a condition written over several lines, one
  // that awaits, which the slots don't outlive, or on a microcontroller, which has no inspector.
  // A call's or an element's value with parts isn't shown, since what made it may have
  // dropped it by then; keeping it would need the condition's temporaries held to the panic.
  recorded(this: Mut<this>, cond: Ref<Expr>, text: string): Kept[] {
    if (
      text.includes("\n") ||
      BARE_METAL.includes(this.host.tables.session.build?.triple ?? "") ||
      UNIKERNEL_TARGETS.includes(this.host.tables.session.build?.triple ?? "")
    )
      return [];
    let parts: Parts = { shown: [], dirty: false, suspends: false };
    shownParts(cond, false, text, cond.start as i64, parts);
    if (parts.suspends) return [];
    let chosen: Kept[] = [];
    let taken = new Set<i64>();
    for (const p of parts.shown.toSorted((a, b) => a.at - b.at)) {
      const type = this.host.typeById(p.id);
      if (type === undefined || taken.has(p.at)) continue;
      const t = this.host.tables.typing.lower(type);
      const rec = this.host.recOf(t);
      const scalar = t === "boolean" || isNumeric(t) || rec?.kind === "literal";
      const whole =
        t === "string" ||
        rec?.kind === "array" ||
        rec?.kind === "object" ||
        (rec?.kind === "class" && rec.rust === undefined);
      if (
        !scalar &&
        !(
          whole &&
          p.place &&
          !parts.dirty &&
          this.host.callById(p.id) === undefined
        )
      )
        continue;
      taken.add(p.at);
      const slot = this.host.alloca(this.host.llvm(type));
      const ran = this.host.alloca("i1");
      this.host.emit(`store i1 false, ptr ${ran}`);
      this.host.recording.set(p.id, { slot, ran, type });
      chosen.push({
        at: columnOf(text, p.at - (cond.start as i64)),
        slot,
        ran,
        type,
      });
    }
    return chosen;
  }

  // The panic of a failing assertion with parts to show: each part that ran laid out by the
  // runtime under its column, those that didn't left out.
  powerPanic(this: Mut<this>, place: Span, text: string, kept: Kept[]): void {
    const n = kept.length;
    const columns = this.host.alloca(`[${n} x i64]`);
    const trees = this.host.alloca(`[${n} x ptr]`);
    for (let i: usize = 0; i < n; i++) {
      const at = kept[i]!.at;
      const slot = kept[i]!.slot;
      const ran = kept[i]!.ran;
      const type = kept[i]!.type;
      const [column, tree] = [this.host.temp(), this.host.temp()];
      this.host.emit(
        `${column} = getelementptr [${n} x i64], ptr ${columns}, i32 0, i32 ${i}`,
      );
      this.host.emit(`store i64 ${(PREFIX.length as i64) + at}, ptr ${column}`);
      this.host.emit(
        `${tree} = getelementptr [${n} x ptr], ptr ${trees}, i32 0, i32 ${i}`,
      );
      this.host.emit(`store ptr null, ptr ${tree}`);
      const flag = this.host.temp();
      this.host.emit(`${flag} = load i1, ptr ${ran}`);
      const [show, next] = [this.host.label(), this.host.label()];
      this.host.emit(`br i1 ${flag}, label %${show}, label %${next}`);
      this.host.startBlock(show);
      const v = this.host.temp();
      this.host.emit(`${v} = load ${this.host.llvm(type)}, ptr ${slot}`);
      const made = this.host.inspectTree(v, type, "0");
      this.host.emit(`store ptr ${made}, ptr ${tree}`);
      this.host.emit(`br label %${next}`);
      this.host.startBlock(next);
    }
    const header = this.host.cString(`${PREFIX}${text}`);
    const line = `call void @fsh_rt_panic_power(ptr ${this.host.panicAt(place)}, ptr ${header}, i64 ${n}, ptr ${columns}, ptr ${trees})`;
    this.transfers().unwinding(line);
  }

  // `panic`, `todo` or `unreachable`: a panic at the call, saying `said` and then the message,
  // which is made only now. Nothing runs after it, so it stands for any value.
  explicitPanic(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    said: string,
  ): string {
    if (e.args.length > 0) {
      const mark = this.host.pending.length;
      let message = this.transfers().owned(e.args[0]!);
      this.transfers().settle(mark);
      if (said !== "") {
        const prefix = this.host.text(`${said}: `);
        const joined = this.host.concat(prefix, message);
        this.host.emit(`call void @fsh_rt_str_release(ptr ${message})`);
        message = joined;
      }
      const line = `call void @fsh_rt_panic_assert(ptr ${this.host.panicAt({ start: e.start, end: e.end })}, ptr ${message})`;
      this.transfers().unwinding(line);
    } else {
      const panicPlace = this.host.where({ start: e.start, end: e.end });
      const line2 = `call void @fsh_rt_panic(ptr ${this.host.cString(`panicked at ${panicPlace}:\n${said === "" ? "explicit panic" : said}\n`)})`;
      this.transfers().unwinding(line2);
    }
    this.host.emit("unreachable");
    const after = this.host.label();
    this.host.startBlock(after);
    return "undef";
  }

  // A number parsed by the runtime, or null where JavaScript would give NaN.
  parseCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    name: "parseInt" | "parseFloat" | "Number",
  ): string {
    const number: Type = name === "parseInt" ? "i64" : "f64";
    const s = this.transfers().operand(e.args[0]!, e.args, 1);
    const radix = e.args.length > 1 ? this.host.value(e.args[1]!, false) : "0";
    const [out, ok, read, found] = [
      this.host.alloca(this.host.llvm(number)),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    const args =
      name === "parseInt"
        ? `ptr ${s}, i64 ${radix}, ptr ${out}`
        : `ptr ${s}, ptr ${out}`;
    this.host.emit(
      `${ok} = call i32 @fsh_rt_parse_${name === "Number" ? "number" : name === "parseInt" ? "int" : "float"}(${args})`,
    );
    this.host.emit(`${read} = load ${this.host.llvm(number)}, ptr ${out}`);
    this.host.emit(`${found} = icmp ne i32 ${ok}, 0`);
    const type =
      this.host.typeAt(e) ??
      this.host.tables.typing.unionType([number, "null"]);
    const result = this.host.temp();
    const line = `${result} = select i1 ${found}, ${this.host.llvm(type)} ${this.host.convert(read, number, type)}, ${this.host.llvm(type)} ${this.host.convert("zeroinitializer", "null", type)}`;
    this.host.emit(line);
    return result;
  }

  // A branch on `e`, a condition the program wrote. Marked in a `-g` build, so coverage counts
  // which way it went.
  branchOn(
    this: Mut<this>,
    e: Ref<Expr>,
    cond: string,
    yes: string,
    no: string,
  ): void {
    if (this.host.debuggingOn)
      this.host.body.push(`  ;fsh.br ${e.start} ${e.end}`);
    this.host.emit(`br i1 ${cond}, label %${yes}, label %${no}`);
  }
}

const PREFIX = "assertion failed: ";

// A part of an assertion's condition its failure may show: the node, where in the source it is
// shown, and whether it is a variable or its field that only its parent reads, compared or looked
// into, so a value with parts is still whole when the assertion fails.
type Shown = { id: usize; at: i64; place: boolean };

// A part shown, its column in the condition as written, the slot its value is kept in, and the
// flag saying it ran.
type Kept = { at: i64; slot: string; ran: string; type: Type };

// What an assertion's condition holds to show. `dirty` marks one that may move or change a value it
// reads (an assignment, a closure, a form not looked into), and `suspends` one that awaits.
type Parts = { shown: Shown[]; dirty: boolean; suspends: boolean };

// The parts of a condition, placed as power-assert places them: a name where it starts, a field
// under its name, a call under what it calls, an operator under itself. `read` says the parent only
// reads the value, as a comparison or a field read does, and never takes it.
function shownParts(
  e: Ref<Expr>,
  read: boolean,
  text: Ref<string>,
  base: i64,
  parts: Mut<Parts>,
): void {
  switch (e.kind) {
    case "int":
    case "float":
    case "bigint":
    case "string":
    case "bool":
    case "null":
    case "regex":
      return;
    case "this":
      return;
    case "ident":
      parts.shown.push({ id: e.id, at: e.start as i64, place: read });
      return;
    case "member":
      parts.shown.push({
        id: e.id,
        at: (e.end - e.name.length) as i64,
        place: read && !e.optional && placeLike(e.object),
      });
      shownParts(e.object, true, text, base, parts);
      return;
    case "index":
      parts.shown.push({ id: e.id, at: e.object.end as i64, place: false });
      shownParts(e.object, true, text, base, parts);
      shownParts(e.index, true, text, base, parts);
      return;
    case "call": {
      const callee: Ref<Expr> = e.callee;
      if (callee.kind === "member") {
        parts.shown.push({
          id: e.id,
          at: (callee.end - callee.name.length) as i64,
          place: false,
        });
        shownParts(callee.object, false, text, base, parts);
      } else if (callee.kind === "ident")
        parts.shown.push({ id: e.id, at: callee.start as i64, place: false });
      else shownParts(callee, false, text, base, parts);
      for (const a of e.args) shownParts(a, false, text, base, parts);
      return;
    }
    case "binary": {
      const found = text.indexOf(e.op, (e.left.end as i64) - base);
      parts.shown.push({
        id: e.id,
        at: found >= 0 ? base + found : (e.left.end as i64),
        place: false,
      });
      shownParts(e.left, e.op !== "??", text, base, parts);
      shownParts(e.right, e.op !== "??", text, base, parts);
      return;
    }
    case "unary":
      if (e.op === "await") {
        parts.suspends = true;
        return;
      }
      if (e.op === "delete") parts.dirty = true;
      parts.shown.push({ id: e.id, at: e.start as i64, place: false });
      shownParts(e.operand, true, text, base, parts);
      return;
    case "conditional":
      shownParts(e.cond, false, text, base, parts);
      shownParts(e.then, false, text, base, parts);
      shownParts(e.else, false, text, base, parts);
      return;
    case "nonNull":
    case "as":
    case "satisfies":
      shownParts(e.expr, read, text, base, parts);
      return;
    case "template":
      for (const x of e.exprs) shownParts(x, true, text, base, parts);
      return;
    case "yield":
      parts.suspends = true;
      return;
    default:
      parts.dirty = true;
  }
}

// Whether a value is a variable's or a field of one, read in place rather than made.
function placeLike(e: Ref<Expr>): boolean {
  if (e.kind === "ident" || e.kind === "this") return true;
  return e.kind === "member" && !e.optional && placeLike(e.object);
}

// The column `offset` UTF-16 units into a line falls at, a character to a column.
function columnOf(text: Ref<string>, offset: i64): i64 {
  let column: i64 = 0;
  for (let i: usize = 0; (i as i64) < offset && i < text.length; i++) {
    const unit = text.charCodeAt(i);
    if (unit < 0xdc00 || unit > 0xdfff) column++;
  }
  return column;
}
