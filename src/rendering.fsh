import type { Expr } from "./parser.fsh";
import type { VersionInfo } from "./compilation.fsh";
import { ARRAY, DYN, Conversions } from "./layout.fsh";
import { soaElementClass, soaFields } from "./soa.fsh";
import { nullPointerMember } from "./sizes.fsh";
import { made } from "./match.fsh";
import { STD_BASE } from "./std.fsh";
import { sourceOf, type Source } from "./diag.fsh";
import {
  TypeSet,
  literalText,
  type ClassRecord,
  type FixedType,
  integerInfo,
  type ArrayType,
  type MapType,
  type DynType,
  type Field,
  isFloat,
  isInteger,
  type ClassType,
  type Integer,
  type ObjectType,
  type UnionType,
  type LiteralType,
  type VariantType,
  type BrandType,
  type ClosureType,
  type Refinement,
  refinementWants,
  type Type,
  type Typing,
  shortened,
} from "./typing.fsh";
import {
  type CodegenHost,
  FARG,
  FARG_KINDS,
  BUILT_IN,
  JsonField,
  floatConstant,
  keyAt,
  quoted,
  typeOwner,
} from "./emit.fsh";
import { Dynamic } from "./dynamic.fsh";
import { Arrays } from "./arrays.fsh";
import { Cells } from "./cells.fsh";
import { Invocation } from "./invocation.fsh";
import { Glue } from "./glue.fsh";

// Strips generic, lifted, and module-disambiguation suffixes from a class name for display.
function printedClassName(name: string): string {
  return name.replace(/[@<].*$/, "").replace(/-fsh\d+$/, "");
}

// The kinds of JSON value a type can start with, a bit each, as fsh_json_kind in the runtime gives
// them for a byte.
const JSON_OBJECT: usize = 1;
const JSON_ARRAY: usize = 2;
const JSON_STRING: usize = 4;
const JSON_NUMBER: usize = 8;
const JSON_BOOL: usize = 16;
const JSON_NULL: usize = 32;
// Added to a field's kinds when an object can't leave it out.
const JSON_NEEDED: usize = 64;
const JSON_OMIT: usize = 128;
const JSON_ABSENT: usize = 256;

// A number as the runtime's fsh_json_count reads it: six bits a character, the lowest first, with
// 64 added to each but the last.
function jsonCount(n: usize): string {
  let out = "";
  let left = n;
  while (left >= 64) {
    out += String.fromCharCode((64 + (left % 64)) as u16);
    left = left / 64;
  }
  return out + String.fromCharCode(left as u16);
}

function jsonNamed(text: string): string {
  return jsonCount(new TextEncoder().encode(text).length) + text;
}

// Values as text and back: printing and inspecting values, JS text, error trees, and reading
// JSON into a type.
export class Rendering<H extends CodegenHost> {
  host: Mut<H>;

  constructor(host: Mut<H>) {
    this.host = host;
  }

  dynamic(this: Mut<this>): Dynamic<H> {
    return new Dynamic(this.host);
  }

  arrays(this: Mut<this>): Arrays<H> {
    return new Arrays(this.host);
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

  // An argument's description: its kind and value, and for a value with parts its String(x) when
  // `need.text`, its inspect tree, cut at `need.depth`, when that isn't -1, and its JSON when
  // `need.json`. A union is
  // described by its member. `start`, when given, is the depth the tree starts at, worked out
  // while running.
  describe(
    this: Mut<this>,
    at: string,
    v: string,
    type: Type,
    need: Ref<{ text: boolean; depth: i64; json: boolean }>,
    start: string,
  ): void {
    const t = this.host.tables.typing.lower(type);
    const r = this.host.recOf(t);
    const put = (cg: Mut<H>, index: usize, of: string, x: string) => {
      const p = cg.temp();
      cg.emit(`${p} = getelementptr ${FARG}, ptr ${at}, i32 0, i32 ${index}`);
      cg.emit(`store ${of} ${x}, ptr ${p}`);
    };
    const whole = (cg: Mut<H>, kind: i32, x: string) => {
      put(cg, 0, "i32", String(kind));
      put(cg, 1, "i64", x);
    };
    if (r?.kind === "union") {
      const members = this.glueCode().writtenMembers(type, t as UnionType);
      const tag = new Conversions(this.host).unionTag(v, t as UnionType);
      const cases = r.members.map(() => this.host.label());
      const end = this.host.label();
      this.host.emit(
        `switch i32 ${tag}, label %${end} [ ${cases.map((c, i) => `i32 ${i}, label %${c}`).join(" ")} ]`,
      );
      let iAt: usize = 0;
      for (const m of r.members) {
        const i = iAt;
        iAt++;
        this.host.startBlock(cases[i as usize]!);
        const convert2 = this.host.convert(
          v,
          t,
          this.host.tables.typing.unboxed(m),
        );
        this.describe(at, convert2, members[i as usize]!, need, start);
        this.host.emit(`br label %${end}`);
      }
      this.host.startBlock(end);
      return;
    }
    if (r?.kind === "literal") {
      const x = r.value;
      if (typeof x === "string") {
        put(this.host, 0, "i32", String(FARG_KINDS.string));
        const text2 = this.host.text(x);
        put(this.host, 3, "ptr", text2);
      } else if (typeof x === "boolean")
        whole(this.host, FARG_KINDS.boolean, x ? "1" : "0");
      else whole(this.host, FARG_KINDS.int as i32, String(x));
      return;
    }
    if (t === "string") {
      put(this.host, 0, "i32", String(FARG_KINDS.string));
      put(this.host, 3, "ptr", v);
    } else if (t === "boolean") {
      const x = this.host.temp();
      this.host.emit(`${x} = zext i1 ${v} to i64`);
      whole(this.host, FARG_KINDS.boolean as i32, x);
    } else if (t === "null" || t === "void" || t === "never")
      put(this.host, 0, "i32", String(FARG_KINDS.null));
    else if (isFloat(t)) {
      let x = v;
      if (t === "f32") {
        x = this.host.temp();
        this.host.emit(`${x} = fpext float ${v} to double`);
      }
      whole(this.host, FARG_KINDS.float as i32, t === "f32" ? "1" : "0");
      put(this.host, 2, "double", x);
    } else if (t === "symbol") {
      put(this.host, 0, "i32", String(FARG_KINDS.digits));
      const text = this.host.temp();
      this.host.emit(`${text} = call ptr @fsh_rt_symbol_to_string(i64 ${v})`);
      put(this.host, 3, "ptr", text);
      put(this.host, 4, "ptr", "null");
    } else if (
      t === "bigint" ||
      (isInteger(t) && integerInfo(t).bits === 128)
    ) {
      put(
        this.host,
        0,
        "i32",
        String(t === "bigint" ? FARG_KINDS.bigint : FARG_KINDS.digits),
      );
      // Made inside a union member's block, the text is freed by the runtime once read, as a
      // value with parts' is.
      const digits = this.host.temp();
      if (t === "bigint")
        this.host.emit(
          `${digits} = call ptr @fsh_rt_big_text(ptr ${v}, i64 10)`,
        );
      else
        this.host.emit(
          `${digits} = call ptr @fsh_rt_str_from_${integerInfo(t as Integer).signed ? "i" : "u"}128(i128 ${v})`,
        );
      put(this.host, 3, "ptr", digits);
      put(this.host, 4, "ptr", "null");
    } else if (isInteger(t)) {
      const { bits, signed } = integerInfo(t);
      let x = v;
      if (bits < 64) {
        x = this.host.temp();
        this.host.emit(
          `${x} = ${signed ? "sext" : "zext"} i${bits} ${v} to i64`,
        );
      }
      whole(this.host, signed ? FARG_KINDS.int : FARG_KINDS.uint, x);
    } else {
      put(this.host, 0, "i32", String(FARG_KINDS.parts));
      const chosen = need.text ? this.jsText(v, type) : "null";
      put(this.host, 3, "ptr", chosen);
      const chosen2 =
        need.depth >= 0
          ? this.inspectTree(
              v,
              type,
              start !== "" ? start : String(2 - need.depth),
            )
          : "null";
      put(this.host, 4, "ptr", chosen2);
      const json = need.json ? this.glueCode().jsonText(v, type) : "null";
      put(this.host, 5, "ptr", json);
    }
  }

  // JavaScript's String(x) of a value with parts, a new string: an array's elements joined by
  // commas, an empty one's as nothing; an object or instance is `[object Object]`.
  jsText(this: Mut<this>, v: string, type: Type): string {
    const [b, s] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${b} = call ptr @fsh_rt_text_new()`);
    this.jsTextInto(b, v, type);
    this.host.emit(`${s} = call ptr @fsh_rt_text_done(ptr ${b})`);
    return s;
  }

  jsTextInto(this: Mut<this>, b: string, v: string, type: Type): void {
    const t = this.host.tables.typing.lower(type);
    const raw = (cg: Mut<H>, s: string) => {
      const line = `call void @fsh_rt_text_raw(ptr ${b}, ptr ${cg.cString(s)})`;
      cg.emit(line);
    };
    const literal = this.host.recOf(t);
    if (literal?.kind === "literal") {
      raw(this.host, literalText(literal.value));
      return;
    }
    if (t === "string") {
      this.host.emit(`call void @fsh_rt_text_add(ptr ${b}, ptr ${v})`);
      return;
    }
    if (t === "null" || t === "void" || t === "never") return;
    if (t === "boolean") {
      const word = this.host.temp();
      const line2 = `${word} = select i1 ${v}, ptr ${this.host.cString("true")}, ptr ${this.host.cString("false")}`;
      this.host.emit(line2);
      this.host.emit(`call void @fsh_rt_text_raw(ptr ${b}, ptr ${word})`);
      return;
    }
    if (isFloat(t)) {
      this.host.emit(
        `call void @fsh_rt_text_${t}(ptr ${b}, ${this.host.llvm(t)} ${v})`,
      );
      return;
    }
    if (t === "bigint") {
      const digits = this.host.temp();
      this.host.emit(`${digits} = call ptr @fsh_rt_big_text(ptr ${v}, i64 10)`);
      this.host.emit(`call void @fsh_rt_text_add(ptr ${b}, ptr ${digits})`);
      this.host.emit(`call void @fsh_rt_str_release(ptr ${digits})`);
      return;
    }
    if (t === "symbol") {
      const text = this.host.temp();
      this.host.emit(`${text} = call ptr @fsh_rt_symbol_to_string(i64 ${v})`);
      this.host.emit(`call void @fsh_rt_text_add(ptr ${b}, ptr ${text})`);
      this.host.emit(`call void @fsh_rt_str_release(ptr ${text})`);
      return;
    }
    if (isInteger(t)) {
      const { bits, signed } = integerInfo(t);
      if (bits === 128) {
        this.host.emit(
          `call void @fsh_rt_text_${signed ? "i" : "u"}128(ptr ${b}, i128 ${v})`,
        );
        return;
      }
      let x = v;
      if (bits < 64) {
        x = this.host.temp();
        this.host.emit(
          `${x} = ${signed ? "sext" : "zext"} i${bits} ${v} to i64`,
        );
      }
      this.host.emit(
        `call void @fsh_rt_text_${signed ? "i64" : "u64"}(ptr ${b}, i64 ${x})`,
      );
      return;
    }
    if (typeof t === "string") return;
    const r = this.host.tables.typing.rec(t);
    if (r.kind === "union") {
      const tag = new Conversions(this.host).unionTag(v, t as UnionType);
      const cases = r.members.map(() => this.host.label());
      const end = this.host.label();
      this.host.emit(
        `switch i32 ${tag}, label %${end} [ ${cases.map((c, i) => `i32 ${i}, label %${c}`).join(" ")} ]`,
      );
      let iAt: usize = 0;
      for (const m of r.members) {
        const i = iAt;
        iAt++;
        this.host.startBlock(cases[i as usize]!);
        const inner = this.host.tables.typing.unboxed(m);
        const convert2 = this.host.convert(v, t, inner);
        this.jsTextInto(b, convert2, inner);
        this.host.emit(`br label %${end}`);
      }
      this.host.startBlock(end);
      return;
    }
    if (r.kind === "map") {
      raw(
        this.host,
        r.set
          ? "[object Set]"
          : r.dict === true
            ? "[object Object]"
            : "[object Map]",
      );
      return;
    }
    if (r.kind === "regex") {
      if (r.any === true) {
        const [srcPtr, src, flgPtr, flg] = [
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
        ];
        this.host.emit(`${srcPtr} = getelementptr i8, ptr ${v}, i64 8`);
        this.host.emit(`${src} = load ptr, ptr ${srcPtr}`);
        this.host.emit(`${flgPtr} = getelementptr i8, ptr ${v}, i64 16`);
        this.host.emit(`${flg} = load ptr, ptr ${flgPtr}`);
        raw(this.host, "/");
        this.host.emit(`call void @fsh_rt_text_add(ptr ${b}, ptr ${src})`);
        raw(this.host, "/");
        this.host.emit(`call void @fsh_rt_text_add(ptr ${b}, ptr ${flg})`);
        return;
      }
      raw(this.host, `/${r.source}/${r.flags}`);
      return;
    }
    if (
      r.kind !== "array" &&
      r.kind !== "fixed" &&
      r.kind !== "ref" &&
      r.kind !== "recursive" &&
      !(r.kind === "object" && this.host.tables.typing.isTuple(t))
    ) {
      raw(this.host, "[object Object]");
      return;
    }
    let name = this.host.stringers.get(t);
    if (name === undefined || name === "") {
      const described2 = this.host.tables.typing.described(t);
      name = `@fsh.text.${this.host.stableId("text", described2, typeOwner(t))}`;
      this.host.stringers.set(t, name);
      const saved = this.host.setAside();
      this.jsTextParts("%b", "%v", t);
      this.host.emit("ret void");
      this.host.out.push(
        `define internal void ${name}(${this.host.llvm(t)} %v, ptr %b) {`,
      );
      this.host.out.push("entry:");
      for (const pushed of this.host.allocas) this.host.out.push(pushed);
      for (const pushed of this.host.body) this.host.out.push(pushed);
      this.host.out.push("}");
      this.host.out.push("");
      this.host.takeUp(saved);
    }
    this.host.emit(`call void ${name}(${this.host.llvm(t)} ${v}, ptr ${b})`);
  }

  // What an array, a tuple or a reference writes for String(x).
  jsTextParts(this: Mut<this>, b: string, v: string, t: Exclude<Type, string>) {
    const r = this.host.tables.typing.rec(t);
    if (r.kind === "ref" || r.kind === "recursive") {
      const to = r.kind === "ref" ? r.to : r.of;
      const held = this.host.temp();
      const lower2 = this.host.tables.typing.lower(to);
      const line = `${held} = load ${this.host.llvm(lower2)}, ptr ${v}`;
      this.host.emit(line);
      this.jsTextInto(b, held, to);
      return;
    }
    const comma = (cg: Mut<H>) => {
      const line2 = `call void @fsh_rt_text_raw(ptr ${b}, ptr ${cg.cString(",")})`;
      cg.emit(line2);
    };
    if (r.kind === "object") {
      const [order, rest] = this.host.tupleOrder(t as ObjectType);
      const length =
        r.required === undefined
          ? undefined
          : this.invocation().tupleLength(v, t as ObjectType);
      for (let n: usize = 0; n < order.length; n++) {
        const i = order[n]!.i;
        const part = order[n]!.f.type;
        this.invocation().present(length, n, (cg) => {
          if (n > 0) comma(cg);
          const x = cg.temp();
          cg.emit(
            `${x} = extractvalue ${cg.llvm(t)} ${v}, ${cg.tables.typing.fieldSlot(t as ObjectType, i)}`,
          );
          new Rendering(cg).jsTextInto(b, x, part);
        });
      }
      if (rest === undefined) return;
      const many = this.host.temp();
      this.host.emit(
        `${many} = extractvalue ${this.host.llvm(t)} ${v}, ${this.host.tables.typing.fieldSlot(t as ObjectType, rest.i)}`,
      );
      this.jsElements(b, many, rest.f.type as ArrayType, order.length > 0);
      const tail = this.host.tupleTailOrder(t as ObjectType);
      for (let k: usize = 0; k < tail.length; k++) {
        if (k === 0) this.invocation().afterRest(many, order.length, comma);
        else comma(this.host);
        const x = this.host.temp();
        this.host.emit(
          `${x} = extractvalue ${this.host.llvm(t)} ${v}, ${this.host.tables.typing.fieldSlot(t as ObjectType, tail[k]!.i)}`,
        );
        this.jsTextInto(b, x, tail[k]!.f.type);
      }
      return;
    }
    if (r.kind === "array" || r.kind === "fixed") {
      this.jsElements(b, v, t as ArrayType | FixedType, false);
      return;
    }
  }

  // An array's elements, each after a comma but the first unless `after` says one came before.
  jsElements(
    this: Mut<this>,
    b: string,
    v: string,
    t: ArrayType | FixedType,
    after: boolean,
  ) {
    const lower2 = this.host.tables.typing.lower(
      this.host.tables.typing.rec(t).element,
    );
    const soaCls = soaElementClass(this.host.tables.typing, t);
    if (soaCls !== undefined) {
      const soaTy = this.host.llvm(t);
      const clsLlvm = this.host.llvm(soaCls);
      const fields = soaFields(this.host.tables.typing, soaCls);
      const length = this.host.temp();
      this.host.emit(`${length} = extractvalue ${soaTy} ${v}, 0, 1`);
      const index = this.host.alloca("i64");
      this.host.emit(`store i64 0, ptr ${index}`);
      const [head, loop, separate, write, done] = [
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
      this.host.emit(`${more} = icmp slt i64 ${i}, ${length}`);
      this.host.emit(`br i1 ${more}, label %${loop}, label %${done}`);
      this.host.startBlock(loop);
      const first = this.host.temp();
      this.host.emit(`${first} = icmp eq i64 ${i}, 0`);
      this.host.emit(
        `br i1 ${after ? "false" : first}, label %${write}, label %${separate}`,
      );
      this.host.startBlock(separate);
      const line = `call void @fsh_rt_text_raw(ptr ${b}, ptr ${this.host.cString(",")})`;
      this.host.emit(line);
      this.host.emit(`br label %${write}`);
      this.host.startBlock(write);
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
        this.host.emit(`${colData} = extractvalue ${soaTy} ${v}, ${k}, 0`);
        this.host.emit(
          `${colSlot} = getelementptr ${fLlvm}, ptr ${colData}, i64 ${i}`,
        );
        this.host.emit(`${colVal} = load ${fLlvm}, ptr ${colSlot}`);
        const path = this.host.tables.typing
          .fieldPath(soaCls, f.name)
          .join(", ");
        this.host.emit(
          `${nextVal} = insertvalue ${clsLlvm} ${assembled}, ${fLlvm} ${colVal}, ${path}`,
        );
        assembled = nextVal;
      }
      this.jsTextInto(b, assembled, this.host.tables.typing.rec(t).element);
      const next = this.host.temp();
      this.host.emit(`${next} = add i64 ${i}, 1`);
      this.host.emit(`store i64 ${next}, ptr ${index}`);
      this.host.emit(`br label %${head}`);
      this.host.startBlock(done);
      return;
    }
    const element = this.host.llvm(lower2);
    const [length, data] = [this.host.temp(), this.host.temp()];
    if (this.host.tables.typing.kindOf(t) === "array") {
      this.host.emit(`${length} = extractvalue ${ARRAY} ${v}, 1`);
      this.host.emit(`${data} = extractvalue ${ARRAY} ${v}, 0`);
    } else {
      const slot = this.host.alloca(this.host.llvm(t));
      this.host.emit(`store ${this.host.llvm(t)} ${v}, ptr ${slot}`);
      this.host.emit(
        `${length} = add i64 0, ${this.host.tables.typing.rec(t as FixedType).size}`,
      );
      this.host.emit(
        `${data} = getelementptr ${this.host.llvm(t)}, ptr ${slot}, i32 0, i32 0`,
      );
    }
    const index = this.host.alloca("i64");
    this.host.emit(`store i64 0, ptr ${index}`);
    const [head, loop, separate, write, done] = [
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
    this.host.emit(`${more} = icmp slt i64 ${i}, ${length}`);
    this.host.emit(`br i1 ${more}, label %${loop}, label %${done}`);
    this.host.startBlock(loop);
    const first = this.host.temp();
    this.host.emit(`${first} = icmp eq i64 ${i}, 0`);
    this.host.emit(
      `br i1 ${after ? "false" : first}, label %${write}, label %${separate}`,
    );
    this.host.startBlock(separate);
    const line = `call void @fsh_rt_text_raw(ptr ${b}, ptr ${this.host.cString(",")})`;
    this.host.emit(line);
    this.host.emit(`br label %${write}`);
    this.host.startBlock(write);
    const [at, x, next] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${at} = getelementptr ${element}, ptr ${data}, i64 ${i}`);
    this.host.emit(`${x} = load ${element}, ptr ${at}`);
    this.jsTextInto(b, x, this.host.tables.typing.rec(t).element);
    this.host.emit(`${next} = add i64 ${i}, 1`);
    this.host.emit(`store i64 ${next}, ptr ${index}`);
    this.host.emit(`br label %${head}`);
    this.host.startBlock(done);
  }

  // A value's tree for the runtime's layout, through the function made for its type when it
  // has parts. The type as written is kept beside the lowered one, for how fields were spelled.
  // `depth` is how deep in the printed value this one sits, as Node counts it.
  inspectTree(
    this: Mut<this>,
    v: string,
    type: Type,
    depth: string = "0",
  ): string {
    const t = this.host.tables.typing.lower(type);
    if (
      typeof t === "string" ||
      this.host.tables.typing.kindOf(t) === "literal"
    )
      return this.inspectScalar(v, t);
    const written = this.host.asWritten(type);
    let name = this.host.inspectors.get(written);
    if (name === undefined || name === "") {
      const described2 = this.host.tables.typing.described(written);
      name = `@fsh.insp.${this.host.stableId("insp", described2, typeOwner(written))}`;
      this.host.inspectors.set(written, name);
      const saved = this.host.setAside();
      const line = `ret ptr ${this.inspectParts("%v", t, written)}`;
      this.host.emit(line);
      this.host.out.push(
        `define internal ptr ${name}(${this.host.llvm(t)} %v, i64 %d) {`,
      );
      this.host.out.push("entry:");
      for (const pushed of this.host.allocas) this.host.out.push(pushed);
      for (const pushed of this.host.body) this.host.out.push(pushed);
      this.host.out.push("}");
      this.host.out.push("");
      this.host.takeUp(saved);
    }
    const node = this.host.temp();
    this.host.emit(
      `${node} = call ptr ${name}(${this.host.llvm(t)} ${v}, i64 ${depth})`,
    );
    return node;
  }

  // A function's tree: its label in brackets, anonymous when it has none.
  functionTree(this: Mut<this>, label: string | undefined): string {
    const node = this.host.temp();
    const line = `${node} = call ptr @fsh_rt_insp_text(ptr ${this.host.cString(`[${label ?? "Function (anonymous)"}]`)})`;
    this.host.emit(line);
    return node;
  }

  inspectScalar(this: Mut<this>, v: string, t: Type): string {
    const node = this.host.temp();
    const literal = this.host.recOf(t);
    if (literal?.kind === "literal") {
      const { value } = literal;
      if (typeof value === "string") {
        const line = `${node} = call ptr @fsh_rt_insp_string(ptr ${this.host.text(value)})`;
        this.host.emit(line);
      } else if (typeof value === "bigint")
        this.host.emit(`${node} = call ptr @fsh_rt_insp_i64(i64 ${value})`);
      else {
        const line2 = `${node} = call ptr @fsh_rt_insp_text(ptr ${this.host.cString(String(value))})`;
        this.host.emit(line2);
      }
      return node;
    }
    if (t === "null" || t === "never" || t === "void") {
      const line3 = `${node} = call ptr @fsh_rt_insp_text(ptr ${this.host.cString("null")})`;
      this.host.emit(line3);
    } else if (t === "string")
      this.host.emit(`${node} = call ptr @fsh_rt_insp_string(ptr ${v})`);
    else if (t === "bigint")
      this.host.emit(`${node} = call ptr @fsh_rt_insp_bigint(ptr ${v})`);
    else if (t === "symbol") {
      const text = this.host.temp();
      this.host.emit(`${text} = call ptr @fsh_rt_symbol_to_string(i64 ${v})`);
      this.host.emit(`${node} = call ptr @fsh_rt_insp_raw(ptr ${text})`);
    } else if (t === "boolean") {
      const word = this.host.temp();
      const line4 = `${word} = select i1 ${v}, ptr ${this.host.cString("true")}, ptr ${this.host.cString("false")}`;
      this.host.emit(line4);
      this.host.emit(`${node} = call ptr @fsh_rt_insp_text(ptr ${word})`);
    } else if (isFloat(t)) {
      let wide = v;
      if (t === "f32") {
        wide = this.host.temp();
        this.host.emit(`${wide} = fpext float ${v} to double`);
      }
      this.host.emit(
        `${node} = call ptr @fsh_rt_insp_f64(double ${wide}, i32 ${t === "f32" ? 1 : 0})`,
      );
    } else {
      const { bits, signed } = integerInfo(t as Integer);
      let wide = v;
      if (bits < 64) {
        wide = this.host.temp();
        this.host.emit(
          `${wide} = ${signed ? "sext" : "zext"} i${bits} ${v} to i64`,
        );
      }
      if (bits === 128)
        this.host.emit(
          `${node} = call ptr @fsh_rt_insp_${signed ? "i" : "u"}128(i128 ${v})`,
        );
      else
        this.host.emit(
          `${node} = call ptr @fsh_rt_insp_${signed ? "i64" : "u64"}(i64 ${wide})`,
        );
    }
    return node;
  }

  // The tree of a value with parts: elements, members, entries, a member's values, an object's
  // fields by name or an instance's as declared, a base's first. An empty field spelled `x?: T`
  // is left out, as Node leaves out a field that isn't there.
  inspectParts(
    this: Mut<this>,
    v: string,
    t: Exclude<Type, string>,
    written: Type,
  ): string {
    const r = this.host.tables.typing.rec(t);
    if (r.kind === "ref" || r.kind === "recursive") {
      const to = r.kind === "ref" ? r.to : r.of;
      const held = this.host.temp();
      const lower2 = this.host.tables.typing.lower(to);
      const line = `${held} = load ${this.host.llvm(lower2)}, ptr ${v}`;
      this.host.emit(line);
      const part =
        this.glueCode().writtenPart(written, t, (cg, x) => {
          const held = cg.tables.typing.rec(x);
          return held.kind === "ref"
            ? held.to
            : held.kind === "recursive"
              ? held.of
              : undefined;
        }) ?? to;
      return this.inspectTree(held, part, "%d");
    }
    // A function prints as Node prints one, `[Function: f]`, at any depth; a stored callable as
    // the function its vtable's slot after its call inspects.
    if (r.kind === "closure")
      return this.functionTree(
        this.host.tables.typing.functionLabels.get(t as ClosureType),
      );
    if (r.kind === "dyn" && this.host.tables.typing.callableOf.has(r.of)) {
      const [data, table, node] = [
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      this.host.emit(`${data} = extractvalue ${DYN} ${v}, 0`);
      this.host.emit(`${table} = extractvalue ${DYN} ${v}, 1`);
      const line0 = `${node} = call ptr ${this.dynamic().vslot(table, 1)}(ptr ${data}, i64 %d)`;
      this.host.emit(line0);
      return node;
    }
    // A typed array prints as an array under its name, an ArrayBuffer and a Buffer as their bytes
    // in hex.
    const typed = this.host.tables.typing.typedName(written);
    if (typed === "ArrayBuffer" || typed === "Buffer") {
      const [length, data, node] = [
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      this.host.emit(`${length} = extractvalue ${ARRAY} ${v}, 1`);
      this.host.emit(`${data} = extractvalue ${ARRAY} ${v}, 0`);
      this.host.emit(
        `${node} = call ptr @fsh_rt_insp_${typed === "Buffer" ? "node_buffer" : "buffer"}(ptr ${data}, i64 ${length})`,
      );
      return node;
    }
    const named = (cg: Mut<H>, node: string) => {
      if (typed !== undefined) {
        const line2 = `call void @fsh_rt_insp_named(ptr ${node}, ptr ${cg.cString(typed)})`;
        cg.emit(line2);
      }
      return node;
    };
    // std's Date prints as its ISO string at any depth, as Node prints one, and a std class with
    // `__inspect` (Secret) as what that gives.
    const iso =
      r.kind === "class"
        ? this.host.instances.find((i) => {
            const at = this.host.bodyAt(i).start;
            return (
              (this.host.bodyAt(i).name ===
                `${shortened(r.name)}.toISOString` ||
                this.host.bodyAt(i).name ===
                  `${shortened(r.name)}.__inspect`) &&
              inStd(this.host.src, this.host.file, this.host.sources, at)
            );
          })
        : undefined;
    if (iso !== undefined) {
      const [self, text, node] = [
        this.host.alloca(this.host.llvm(t)),
        this.host.temp(),
        this.host.temp(),
      ];
      this.host.emit(`store ${this.host.llvm(t)} ${v}, ptr ${self}`);
      const line3 = `${text} = call ptr ${this.host.valueSymbol(iso)}(ptr ${self})`;
      this.host.emit(line3);
      this.host.emit(`${node} = call ptr @fsh_rt_insp_raw(ptr ${text})`);
      return node;
    }
    // Past depth 2 Node prints a value with parts as `[Object]`, or `{}` when it has none, so
    // only its size and keys are kept, which also bounds how deep this goes.
    if (r.kind !== "union" && r.kind !== "variant") {
      const [deep, shell, full] = [
        this.host.temp(),
        this.host.label(),
        this.host.label(),
      ];
      this.host.emit(`${deep} = icmp sgt i64 %d, 2`);
      this.host.emit(`br i1 ${deep}, label %${shell}, label %${full}`);
      this.host.startBlock(shell);
      const inspectShell2 = this.inspectShell(v, t, written);
      const line4 = `ret ptr ${named(this.host, inspectShell2)}`;
      this.host.emit(line4);
      this.host.startBlock(full);
    }
    const next = this.host.temp();
    this.host.emit(`${next} = add i64 %d, 1`);
    if (r.kind === "array" || r.kind === "fixed") {
      const part2 =
        this.glueCode().writtenPart(written, t, (cg, x) => {
          const held = cg.tables.typing.rec(x);
          return held.kind === "array" || held.kind === "fixed"
            ? held.element
            : undefined;
        }) ?? r.element;
      const inspectElements2 = this.inspectElements(
        v,
        t as ArrayType | FixedType,
        part2,
        next,
        typed === "Float32Array",
        typed === "Float16Array",
      );
      return named(this.host, inspectElements2);
    }
    if (r.kind === "map") {
      const part3 =
        this.glueCode().writtenPart(
          written,
          t,
          (cg, x) => cg.tables.typing.rec(x as MapType).value,
        ) ?? r.value;
      return this.inspectEntries(v, t as MapType, part3, next);
    }
    if (r.kind === "union") {
      const members = this.glueCode().writtenMembers(written, t as UnionType);
      const niche = nullPointerMember(this.host.tables.typing, t) !== undefined;
      const result = this.host.alloca("ptr");
      const tag = new Conversions(this.host).unionTag(v, t as UnionType);
      const done = this.host.label();
      const cases = r.members.map(() => this.host.label());
      this.host.emit(
        `switch i32 ${tag}, label %${done} [ ${cases.map((c, i) => `i32 ${i}, label %${c}`).join(" ")} ]`,
      );
      let iAt: usize = 0;
      for (const m of r.members) {
        const i = iAt;
        iAt++;
        this.host.startBlock(cases[i as usize]!);
        const member = this.host.tables.typing.lower(m);
        let x = "zeroinitializer";
        const inner = this.host.tables.typing.unboxed(m);
        if (inner !== m) x = this.host.convert(v, t, inner);
        else if (this.host.kindOf(member) !== "literal" && member !== "null") {
          if (niche) {
            x = v;
          } else {
            const slot = this.host.alloca(this.host.llvm(t));
            this.host.emit(`store ${this.host.llvm(t)} ${v}, ptr ${slot}`);
            const at = this.host.temp();
            x = this.host.temp();
            this.host.emit(
              `${at} = getelementptr ${this.host.llvm(t)}, ptr ${slot}, i32 0, i32 1`,
            );
            this.host.emit(
              `${x} = load ${this.host.llvm(member)}, ptr ${at}, align 8`,
            );
          }
        }
        const line5 = `store ptr ${this.inspectTree(x, members[i as usize]!, "%d")}, ptr ${result}`;
        this.host.emit(line5);
        this.host.emit(`br label %${done}`);
      }
      this.host.startBlock(done);
      const node = this.host.temp();
      this.host.emit(`${node} = load ptr, ptr ${result}`);
      return node;
    }
    if (r.kind === "variant") {
      const node = this.host.temp();
      const line6 = `${node} = call ptr @fsh_rt_insp_variant(ptr ${this.host.cString(r.member)})`;
      this.host.emit(line6);
      let iAt2: usize = 0;
      for (const f of r.fields) {
        const i = iAt2;
        iAt2++;
        const x = this.host.temp();
        this.host.emit(
          `${x} = extractvalue ${this.host.llvm(t)} ${v}, ${this.host.tables.typing.fieldSlot(t, i)}`,
        );
        const line7 = `call void @fsh_rt_insp_push(ptr ${node}, ptr ${this.inspectTree(x, f.type, "%d")})`;
        this.host.emit(line7);
      }
      return node;
    }
    const object = t as ObjectType;
    const as: Field[] =
      r.kind === "class" ? [] : this.host.spelledFields(written, object);
    if (r.kind === "object" && this.host.tables.typing.isTuple(object)) {
      const [order, rest] = this.host.tupleOrder(object);
      const length =
        this.host.tables.typing.rec(object).required === undefined
          ? undefined
          : this.invocation().tupleLength(v, object);
      const node = this.host.temp();
      // The elements after a rest are pushed, which counts nothing toward the size the list prints.
      const tailed = order.length + this.host.tupleTailOrder(object).length;
      this.host.emit(
        `${node} = call ptr @fsh_rt_insp_list(i32 3, i64 ${length !== undefined ? length : `${tailed}`})`,
      );
      let nAt: usize = 0;
      for (const { i } of order) {
        const n = nAt;
        nAt++;
        this.invocation().present(length, n as usize, (cg) => {
          const x = cg.temp();
          cg.emit(
            `${x} = extractvalue ${cg.llvm(t)} ${v}, ${cg.tables.typing.fieldSlot(object, i)}`,
          );
          const line8 = `call void @fsh_rt_insp_push(ptr ${node}, ptr ${cg.inspectTree(x, as[i]!.type, next)})`;
          cg.emit(line8);
        });
      }
      // A rest tuple's further elements join its own, as one array.
      if (rest !== undefined) {
        const x = this.host.temp();
        this.host.emit(
          `${x} = extractvalue ${this.host.llvm(t)} ${v}, ${this.host.tables.typing.fieldSlot(object, rest.i)}`,
        );
        const line9 = `call void @fsh_rt_insp_append(ptr ${node}, ptr ${this.inspectElements(x, rest.f.type as ArrayType, this.host.tables.typing.rec(as[rest.i]!.type as ArrayType).element, next)})`;
        this.host.emit(line9);
      }
      for (const { i } of this.host.tupleTailOrder(object)) {
        const x = this.host.temp();
        this.host.emit(
          `${x} = extractvalue ${this.host.llvm(t)} ${v}, ${this.host.tables.typing.fieldSlot(object, i)}`,
        );
        const pushed = `call void @fsh_rt_insp_push(ptr ${node}, ptr ${this.inspectTree(x, as[i]!.type, next)})`;
        this.host.emit(pushed);
      }
      return node;
    }
    const fields =
      r.kind === "class"
        ? this.host.jsonFields(this.host.classShape(written, t), false, false)
        : this.host.objectJsonFields(object, as);
    if (r.kind === "class" && this.errorClass(t as ClassType))
      return this.errorTree(v, t as ClassType, fields, next);
    const name = r.kind === "class" ? printedClassName(r.name) : "";
    const embedded =
      r.kind === "class"
        ? this.glueCode().embeddedField(t as ClassType)
        : undefined;
    let node = this.host.temp();
    if (embedded !== undefined) {
      const x = this.host.temp();
      this.host.emit(
        `${x} = extractvalue ${this.host.llvm(t)} ${v}, ${embedded.path.join(", ")}`,
      );
      node = this.inspectEntries(
        x,
        embedded.type,
        this.host.tables.typing.rec(embedded.type).value,
        next,
      );
      const line10 = `call void @fsh_rt_insp_named(ptr ${node}, ptr ${this.host.cString(name)})`;
      this.host.emit(line10);
    } else {
      const line11 = `${node} = call ptr @fsh_rt_insp_object(ptr ${this.host.cString(name)})`;
      this.host.emit(line11);
    }
    for (const f of fields) {
      const x = this.host.temp();
      this.host.emit(
        `${x} = extractvalue ${this.host.llvm(t)} ${v}, ${f.path.join(", ")}`,
      );
      const after = this.host.label();
      if (f.omit === true) {
        const present = new Conversions(this.host).present(x, f.type);
        const write = this.host.label();
        this.host.emit(`br i1 ${present}, label %${write}, label %${after}`);
        this.host.startBlock(write);
      }
      const line12 = `call void @fsh_rt_insp_field(ptr ${node}, ptr ${this.host.cString(f.name)}, ptr ${this.inspectTree(x, f.type, next)})`;
      this.host.emit(line12);
      this.host.emit(`br label %${after}`);
      this.host.startBlock(after);
    }
    return node;
  }

  // Whether a class is the prelude's Error, or extends it.
  errorClass(t: ClassType): boolean {
    let c: ClassType | undefined = t;
    while (c !== undefined) {
      const held: ClassRecord = this.host.tables.typing.rec(c);
      if (held.name === "Error" && held.generic === undefined) return true;
      c = held.base;
    }
    return false;
  }

  // An Error as Node prints one with its stack left out: its header, then the fields beyond
  // Error's own and its cause, read through what ErrorLike gives.
  // `shell`, past the depth, it keeps only whether it has more than its header to show.
  errorTree(
    this: Mut<this>,
    v: string,
    t: ClassType,
    fields: Ref<JsonField[]>,
    depth: string,
    shell = false,
  ): string {
    const blank = (cg: Mut<H>) => {
      const b = cg.temp();
      const line = `${b} = call ptr @fsh_rt_insp_text(ptr ${cg.cString("")})`;
      cg.emit(line);
      return b;
    };
    const all = this.host.jsonFields(t, false, false);
    const read = (cg: Mut<H>, name: string) => {
      const f = all.find((x) => x.name === name)!;
      const x = cg.temp();
      cg.emit(`${x} = extractvalue ${cg.llvm(t)} ${v}, ${f.path.join(", ")}`);
      return [x, f.type] as const;
    };
    const node = this.host.temp();
    const line2 = `${node} = call ptr @fsh_rt_insp_error(ptr ${this.host.cString(printedClassName(this.host.tables.typing.rec(t).name))}, ptr ${read(this.host, "name")[0]}, ptr ${read(this.host, "message")[0]})`;
    this.host.emit(line2);
    // A JsError's JS value is left out, as printing one isn't supported yet.
    const shown = fields.filter(
      (f) =>
        f.name !== "name" &&
        f.name !== "message" &&
        f.name !== "cause" &&
        !(
          this.host.tables.typing.rec(t).name === "JsError" &&
          f.name === "value"
        ),
    );
    for (const f of shown) {
      const x = this.host.temp();
      this.host.emit(
        `${x} = extractvalue ${this.host.llvm(t)} ${v}, ${f.path.join(", ")}`,
      );
      const after = this.host.label();
      if (f.omit === true) {
        const present = new Conversions(this.host).present(x, f.type);
        const write = this.host.label();
        this.host.emit(`br i1 ${present}, label %${write}, label %${after}`);
        this.host.startBlock(write);
      }
      // An AggregateError's errors are shown as Node shows them, apart from its own fields.
      const key =
        f.name === "errors" &&
        this.host.tables.typing.rec(t).generic?.name === "AggregateError"
          ? "[errors]"
          : f.name;
      const line3 = `call void @fsh_rt_insp_field(ptr ${node}, ptr ${this.host.cString(key)}, ptr ${shell ? blank(this.host) : this.inspectTree(x, f.type, depth)})`;
      this.host.emit(line3);
      this.host.emit(`br label %${after}`);
      this.host.startBlock(after);
    }
    if (fields.length === 0) return node;
    const [cause, held] = read(this.host, "cause");
    const option = this.host.tables.typing.lower(held) as UnionType;
    const dyn = this.host.tables.typing
      .rec(option)
      .members.find((m) => m !== "null") as DynType;
    const [yes, after] = [this.host.label(), this.host.label()];
    const causes: Type[] = [dyn];
    const line4 = `br i1 ${new Conversions(this.host).holds(cause, option, causes)}, label %${yes}, label %${after}`;
    this.host.emit(line4);
    this.host.startBlock(yes);
    let inner: string;
    if (shell) inner = blank(this.host);
    else {
      const d = this.host.convert(cause, option, dyn);
      const [data, table] = [this.host.temp(), this.host.temp()];
      inner = this.host.temp();
      this.host.emit(`${data} = extractvalue ${DYN} ${d}, 0`);
      this.host.emit(`${table} = extractvalue ${DYN} ${d}, 1`);
      // The slot after its fields' getters and setters prints the boxed value as its own type does.
      const line5 = `${inner} = call ptr ${this.dynamic().vslot(table, this.host.tables.typing.rec(this.host.tables.typing.rec(dyn).of).methods.length + 2 * this.host.tables.typing.rec(this.host.tables.typing.rec(dyn).of).fields.length)}(ptr ${data}, i64 ${depth})`;
      this.host.emit(line5);
    }
    const line6 = `call void @fsh_rt_insp_field(ptr ${node}, ptr ${this.host.cString("[cause]")}, ptr ${inner})`;
    this.host.emit(line6);
    this.host.emit(`br label %${after}`);
    this.host.startBlock(after);
    return node;
  }

  // A value past depth 2, as Node prints it there: its size, or its keys, with no parts inside.
  inspectShell(
    this: Mut<this>,
    v: string,
    t: Exclude<Type, string>,
    written: Type,
  ): string {
    const r = this.host.tables.typing.rec(t);
    const node = this.host.temp();
    if (r.kind === "array" || r.kind === "fixed") {
      let length = r.kind === "fixed" ? String(r.size) : "";
      if (r.kind === "array") {
        length = this.host.temp();
        if (soaElementClass(this.host.tables.typing, t) !== undefined) {
          this.host.emit(
            `${length} = extractvalue ${this.host.llvm(t)} ${v}, 0, 1`,
          );
        } else {
          this.host.emit(`${length} = extractvalue ${ARRAY} ${v}, 1`);
        }
      }
      this.host.emit(
        `${node} = call ptr @fsh_rt_insp_list(i32 3, i64 ${length})`,
      );
      return node;
    }
    if (r.kind === "map" && r.dict === true)
      return this.inspectEntries(v, t as MapType, t, "0", true);
    if (r.kind === "map") {
      const size = this.host.temp();
      this.host.emit(`${size} = call i64 @fsh_rt_map_size(ptr ${v})`);
      this.host.emit(
        `${node} = call ptr @fsh_rt_insp_list(i32 ${r.set ? 5 : 4}, i64 ${size})`,
      );
      return node;
    }
    const object = t as ObjectType;
    if (r.kind === "object" && this.host.tables.typing.isTuple(object)) {
      const line = `${node} = call ptr @fsh_rt_insp_list(i32 3, i64 ${this.host.tables.typing.rec(object).required === undefined && this.host.tables.typing.rec(object).rest === undefined ? `${this.host.tables.typing.rec(object).fields.length}` : this.invocation().tupleLength(v, object)})`;
      this.host.emit(line);
      return node;
    }
    const fields =
      r.kind === "class"
        ? this.host.jsonFields(this.host.classShape(written, t), false, false)
        : this.host.objectJsonFields(
            object,
            this.host.spelledFields(written, object),
          );
    // Past the depth, an Error is its header alone, or its class's name when it has more to show.
    if (r.kind === "class" && this.errorClass(t as ClassType))
      return this.errorTree(v, t as ClassType, fields, "0", true);
    const embedded =
      r.kind === "class"
        ? this.glueCode().embeddedField(t as ClassType)
        : undefined;
    if (embedded !== undefined) {
      const [x, size] = [this.host.temp(), this.host.temp()];
      this.host.emit(
        `${x} = extractvalue ${this.host.llvm(t)} ${v}, ${embedded.path.join(", ")}`,
      );
      this.host.emit(`${size} = call i64 @fsh_rt_map_size(ptr ${x})`);
      this.host.emit(
        `${node} = call ptr @fsh_rt_insp_list(i32 ${this.host.tables.typing.rec(embedded.type).set ? 5 : 4}, i64 ${size})`,
      );
      const line2 = `call void @fsh_rt_insp_named(ptr ${node}, ptr ${this.host.cString(printedClassName(this.host.tables.typing.rec(t as ClassType).name))})`;
      this.host.emit(line2);
    } else {
      const line3 = `${node} = call ptr @fsh_rt_insp_object(ptr ${this.host.cString(r.kind === "class" ? printedClassName(r.name) : "")})`;
      this.host.emit(line3);
    }
    for (const f of fields) {
      const after = this.host.label();
      if (f.omit === true) {
        const x = this.host.temp();
        this.host.emit(
          `${x} = extractvalue ${this.host.llvm(t)} ${v}, ${f.path.join(", ")}`,
        );
        const present = new Conversions(this.host).present(x, f.type);
        const write = this.host.label();
        this.host.emit(`br i1 ${present}, label %${write}, label %${after}`);
        this.host.startBlock(write);
      }
      const blank = this.host.temp();
      const line4 = `${blank} = call ptr @fsh_rt_insp_text(ptr ${this.host.cString("")})`;
      this.host.emit(line4);
      const line5 = `call void @fsh_rt_insp_field(ptr ${node}, ptr ${this.host.cString(f.name)}, ptr ${blank})`;
      this.host.emit(line5);
      this.host.emit(`br label %${after}`);
      this.host.startBlock(after);
    }
    return node;
  }

  // An array's first 100 elements, and how many it has.
  inspectElements(
    this: Mut<this>,
    v: string,
    t: ArrayType | FixedType,
    written: Type,
    depth: string,
    wide = false,
    half = false,
  ): string {
    const lower2 = this.host.tables.typing.lower(
      this.host.tables.typing.rec(t).element,
    );
    const soaCls = soaElementClass(this.host.tables.typing, t);
    if (soaCls !== undefined) {
      const soaTy = this.host.llvm(t);
      const clsLlvm = this.host.llvm(soaCls);
      const fields = soaFields(this.host.tables.typing, soaCls);
      const length = this.host.temp();
      this.host.emit(`${length} = extractvalue ${soaTy} ${v}, 0, 1`);
      const node = this.host.temp();
      this.host.emit(
        `${node} = call ptr @fsh_rt_insp_list(i32 3, i64 ${length})`,
      );
      const [cap, kept] = [this.host.temp(), this.host.temp()];
      this.host.emit(`${cap} = icmp slt i64 ${length}, 100`);
      this.host.emit(`${kept} = select i1 ${cap}, i64 ${length}, i64 100`);
      const index = this.host.alloca("i64");
      this.host.emit(`store i64 0, ptr ${index}`);
      const [head, loop, done] = [
        this.host.label(),
        this.host.label(),
        this.host.label(),
      ];
      this.host.emit(`br label %${head}`);
      this.host.startBlock(head);
      const [i, more] = [this.host.temp(), this.host.temp()];
      this.host.emit(`${i} = load i64, ptr ${index}`);
      this.host.emit(`${more} = icmp slt i64 ${i}, ${kept}`);
      this.host.emit(`br i1 ${more}, label %${loop}, label %${done}`);
      this.host.startBlock(loop);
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
        this.host.emit(`${colData} = extractvalue ${soaTy} ${v}, ${k}, 0`);
        this.host.emit(
          `${colSlot} = getelementptr ${fLlvm}, ptr ${colData}, i64 ${i}`,
        );
        this.host.emit(`${colVal} = load ${fLlvm}, ptr ${colSlot}`);
        const path = this.host.tables.typing
          .fieldPath(soaCls, f.name)
          .join(", ");
        this.host.emit(
          `${nextVal} = insertvalue ${clsLlvm} ${assembled}, ${fLlvm} ${colVal}, ${path}`,
        );
        assembled = nextVal;
      }
      const line = `call void @fsh_rt_insp_push(ptr ${node}, ptr ${this.inspectTree(assembled, written, depth)})`;
      this.host.emit(line);
      const next = this.host.temp();
      this.host.emit(`${next} = add i64 ${i}, 1`);
      this.host.emit(`store i64 ${next}, ptr ${index}`);
      this.host.emit(`br label %${head}`);
      this.host.startBlock(done);
      return node;
    }
    const element = half ? "half" : this.host.llvm(lower2);
    const [length, data] = [this.host.temp(), this.host.temp()];
    if (this.host.tables.typing.kindOf(t) === "array") {
      this.host.emit(`${length} = extractvalue ${ARRAY} ${v}, 1`);
      this.host.emit(`${data} = extractvalue ${ARRAY} ${v}, 0`);
    } else {
      const slot = this.host.alloca(this.host.llvm(t));
      this.host.emit(`store ${this.host.llvm(t)} ${v}, ptr ${slot}`);
      this.host.emit(
        `${length} = add i64 0, ${this.host.tables.typing.rec(t as FixedType).size}`,
      );
      this.host.emit(
        `${data} = getelementptr ${this.host.llvm(t)}, ptr ${slot}, i32 0, i32 0`,
      );
    }
    const node = this.host.temp();
    this.host.emit(
      `${node} = call ptr @fsh_rt_insp_list(i32 3, i64 ${length})`,
    );
    const [cap, kept] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${cap} = icmp slt i64 ${length}, 100`);
    this.host.emit(`${kept} = select i1 ${cap}, i64 ${length}, i64 100`);
    const index = this.host.alloca("i64");
    this.host.emit(`store i64 0, ptr ${index}`);
    const [head, loop, done] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br label %${head}`);
    this.host.startBlock(head);
    const [i, more] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${i} = load i64, ptr ${index}`);
    this.host.emit(`${more} = icmp slt i64 ${i}, ${kept}`);
    this.host.emit(`br i1 ${more}, label %${loop}, label %${done}`);
    this.host.startBlock(loop);
    const [at, x, next] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${at} = getelementptr ${element}, ptr ${data}, i64 ${i}`);
    this.host.emit(`${x} = load ${element}, ptr ${at}`);
    // A Float32Array's or Float16Array's elements print as the doubles JavaScript reads them as.
    let shown = x;
    if (half) {
      const bits = this.host.temp();
      shown = this.host.temp();
      this.host.emit(`${bits} = bitcast half ${x} to i16`);
      this.host.emit(`${shown} = call double @fsh_rt_f16_to_f64(i16 ${bits})`);
    } else if (wide) {
      shown = this.host.temp();
      this.host.emit(`${shown} = fpext float ${x} to double`);
    }
    const line = `call void @fsh_rt_insp_push(ptr ${node}, ptr ${this.inspectTree(shown, shown === x ? written : "f64", depth)})`;
    this.host.emit(line);
    this.host.emit(`${next} = add i64 ${i}, 1`);
    this.host.emit(`store i64 ${next}, ptr ${index}`);
    this.host.emit(`br label %${head}`);
    this.host.startBlock(done);
    return node;
  }

  // A Map's or Set's live entries in order, its first 100, and how many it has.
  // A dictionary's entries are an object's fields, each value left blank past the depth as a
  // field's is, and are all printed, as an object's are.
  inspectEntries(
    this: Mut<this>,
    map: string,
    t: MapType,
    written: Type,
    depth: string,
    shell = false,
  ): string {
    const entry = this.host.entryType(t);
    const dict = this.host.tables.typing.rec(t).dict;
    const [size, node] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${size} = call i64 @fsh_rt_map_size(ptr ${map})`);
    if (dict === true) {
      const line = `${node} = call ptr @fsh_rt_insp_object(ptr ${this.host.cString("")})`;
      this.host.emit(line);
    } else
      this.host.emit(
        `${node} = call ptr @fsh_rt_insp_list(i32 ${this.host.tables.typing.rec(t).set ? 5 : 4}, i64 ${size})`,
      );
    const order = this.cells().dictOrder(t, map);
    const [counter, taken] = [this.host.alloca("i64"), this.host.alloca("i64")];
    this.host.emit(`store i64 0, ptr ${counter}`);
    this.host.emit(`store i64 0, ptr ${taken}`);
    const [test, live, loop, next, end] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br label %${test}`);
    this.host.startBlock(test);
    const [i, used, more] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${i} = load i64, ptr ${counter}`);
    this.host.emit(`${used} = call i64 @fsh_rt_map_used(ptr ${map})`);
    // Node prints the first 100 entries, so the rest aren't built.
    const [shown, room, going] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${shown} = load i64, ptr ${taken}`);
    this.host.emit(
      `${room} = icmp slt i64 ${shown}, ${dict === true ? "9223372036854775807" : "100"}`,
    );
    this.host.emit(`${more} = icmp slt i64 ${i}, ${used}`);
    this.host.emit(`${going} = and i1 ${more}, ${room}`);
    this.host.emit(`br i1 ${going}, label %${live}, label %${end}`);
    this.host.startBlock(live);
    const [at, state, alive] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    const entryPtr = this.cells().entryAt(map, order, i);
    this.host.emit(`${at} = ${entryPtr}`);
    this.host.emit(`${state} = load i64, ptr ${at}`);
    this.host.emit(`${alive} = icmp eq i64 ${state}, 1`);
    this.host.emit(`br i1 ${alive}, label %${loop}, label %${next}`);
    this.host.startBlock(loop);
    const counted = this.host.temp();
    this.host.emit(`${counted} = add i64 ${shown}, 1`);
    this.host.emit(`store i64 ${counted}, ptr ${taken}`);
    const [keyAt, key] = [this.host.temp(), this.host.temp()];
    this.host.emit(
      `${keyAt} = getelementptr ${entry}, ptr ${at}, i64 0, i32 3`,
    );
    const lower2 = this.host.tables.typing.lower(
      this.host.tables.typing.rec(t).key,
    );
    const line2 = `${key} = load ${this.host.llvm(lower2)}, ptr ${keyAt}`;
    this.host.emit(line2);
    if (dict === true) {
      const x = this.host.temp();
      if (shell) {
        const line3 = `${x} = call ptr @fsh_rt_insp_text(ptr ${this.host.cString("")})`;
        this.host.emit(line3);
      } else {
        const valueAt = this.host.temp();
        this.host.emit(
          `${valueAt} = getelementptr ${entry}, ptr ${at}, i64 0, i32 4`,
        );
        const lower3 = this.host.tables.typing.lower(
          this.host.tables.typing.rec(t).value,
        );
        const line4 = `${x} = load ${this.host.llvm(lower3)}, ptr ${valueAt}`;
        this.host.emit(line4);
      }
      const line5 = `call void @fsh_rt_insp_entry(ptr ${node}, ptr ${key}, ptr ${shell ? x : this.inspectTree(x, written, depth)})`;
      this.host.emit(line5);
    } else {
      const line6 = `call void @fsh_rt_insp_push(ptr ${node}, ptr ${this.inspectTree(key, this.host.tables.typing.rec(t).key, depth)})`;
      this.host.emit(line6);
    }
    if (!this.host.tables.typing.rec(t).set && dict !== true) {
      const [valueAt, x] = [this.host.temp(), this.host.temp()];
      this.host.emit(
        `${valueAt} = getelementptr ${entry}, ptr ${at}, i64 0, i32 4`,
      );
      const lower4 = this.host.tables.typing.lower(
        this.host.tables.typing.rec(t).value,
      );
      const line7 = `${x} = load ${this.host.llvm(lower4)}, ptr ${valueAt}`;
      this.host.emit(line7);
      const line8 = `call void @fsh_rt_insp_push(ptr ${node}, ptr ${this.inspectTree(x, written, depth)})`;
      this.host.emit(line8);
    }
    this.host.emit(`br label %${next}`);
    this.host.startBlock(next);
    const step = this.host.temp();
    this.host.emit(`${step} = add i64 ${i}, 1`);
    this.host.emit(`store i64 ${step}, ptr ${counter}`);
    this.host.emit(`br label %${test}`);
    this.host.startBlock(end);
    if (order !== undefined && order !== "")
      this.host.emit(`call void @fsh_rt_free(ptr ${order})`);
    return node;
  }

  // `JSON.parse<T>(s)`: s read as a T. A failure, or text left after the value, throws a
  // JsonError holding the reader's message.
  parseJsonCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
  ): string {
    const type = this.host.tree().spelledOf(e.id) ?? this.host.typeAt(e)!;
    const s = this.host.value(e.args[0]!, false);
    const r = this.host.temp();
    this.host.emit(`${r} = call ptr @fsh_rt_json_in(ptr ${s})`);
    const [ok, v] = this.jsonRead(r, type);
    const [check, extra, bad, good] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br i1 ${ok}, label %${check}, label %${bad}`);
    this.host.startBlock(check);
    const [ended, whole] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${ended} = call i32 @fsh_rt_json_end(ptr ${r})`);
    this.host.emit(`${whole} = icmp ne i32 ${ended}, 0`);
    this.host.emit(`br i1 ${whole}, label %${good}, label %${extra}`);
    this.host.startBlock(extra);
    this.dropRead(v, type);
    this.host.emit(`br label %${bad}`);
    this.host.startBlock(bad);
    const message = this.host.temp();
    this.host.emit(`${message} = call ptr @fsh_rt_json_close(ptr ${r})`);
    const failure = this.host.tree().raiseOf(e.id)!.from;
    const error = this.host.errorStruct(
      failure as ClassType,
      "JsonError",
      message,
    );
    this.host.raised(e, error);
    this.host.startBlock(good);
    const none = this.host.temp();
    this.host.emit(`${none} = call ptr @fsh_rt_json_close(ptr ${r})`);
    this.host.emit(`call void @fsh_rt_str_release(ptr ${none})`);
    return v;
  }

  // Drops a value read as `type`, which is held as its lowered type is laid out.
  dropRead(this: Mut<this>, v: string, type: Type): void {
    const low = this.host.tables.typing.lower(type);
    this.host.dispose(v, low);
  }

  // Reads a value of a type through the function made for it, which reports whether it could.
  jsonRead(this: Mut<this>, r: string, type: Type): [ok: string, v: string] {
    const low = this.host.tables.typing.lower(type);
    const t = jsonReadAs(this.host.tables.typing, type);
    let name = this.host.jsonReaders.get(t);
    if (name === undefined || name === "") {
      const described2 = this.host.tables.typing.described(t);
      name = `@fsh.json.read.${this.host.stableId("json.read", described2, typeOwner(t))}`;
      this.host.jsonReaders.set(t, name);
      const saved = this.host.setAside();
      const line = `store ${this.host.llvm(low)} ${this.readParts("%r", t)}, ptr %out`;
      this.host.emit(line);
      this.host.emit("ret i1 true");
      this.host.out.push(`define internal i1 ${name}(ptr %r, ptr %out) {`);
      this.host.out.push("entry:");
      for (const pushed of this.host.allocas) this.host.out.push(pushed);
      for (const pushed of this.host.body) this.host.out.push(pushed);
      this.host.out.push("}");
      this.host.out.push("");
      this.host.takeUp(saved);
    }
    const [slot, ok, v] = [
      this.host.alloca(this.host.llvm(low)),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${ok} = call i1 ${name}(ptr ${r}, ptr ${slot})`);
    this.host.emit(`${v} = load ${this.host.llvm(low)}, ptr ${slot}`);
    return [ok, v];
  }

  // A refinement's value: its base, read, then checked; the error names what it holds, where the
  // value starts.
  readRefined(this: Mut<this>, r: string, t: BrandType): string {
    const b = this.host.tables.typing.rec(t);
    if (b.refine === undefined) return this.readParts(r, b.base);
    const mark = this.host.alloca("[3 x i64]");
    this.host.emit(`call void @fsh_rt_json_save(ptr ${r}, ptr ${mark})`);
    const v = this.readParts(r, b.base);
    const holds = this.refinementHolds(v, b.base, b.refine);
    const what = refinementWants(b.refine, b.base);
    this.jsonGuard(holds, "i1", (cg) => {
      if (b.base === "string")
        cg.emit(`call void @fsh_rt_str_release(ptr ${v})`);
      cg.emit(`call void @fsh_rt_json_restore(ptr ${r}, ptr ${mark})`);
      const ignored = cg.temp();
      const text = cg.cString(what);
      cg.emit(
        `${ignored} = call i32 @fsh_rt_json_unlike(ptr ${r}, ptr ${text})`,
      );
    });
    return v;
  }

  // An i1 telling whether `v`, of a refinement's base, holds to it.
  refinementHolds(
    this: Mut<this>,
    v: string,
    base: Type,
    refine: Ref<Refinement>,
  ): string {
    let tests: string[] = [];
    const test = (cg: Mut<H>, line: string) => {
      const x = cg.temp();
      cg.emit(`${x} = ${line}`);
      tests.push(x);
    };
    if (refine.range !== undefined) {
      const type = this.host.llvm(base);
      if (isFloat(base)) {
        test(
          this.host,
          `fcmp oge ${type} ${v}, ${floatConstant(refine.range.min as f64, base as "f32" | "f64")}`,
        );
        test(
          this.host,
          `fcmp ole ${type} ${v}, ${floatConstant(refine.range.max as f64, base as "f32" | "f64")}`,
        );
      } else {
        const signed = integerInfo(base as Integer).signed;
        test(
          this.host,
          `icmp ${signed ? "sge" : "uge"} ${type} ${v}, ${refine.range.min}`,
        );
        test(
          this.host,
          `icmp ${signed ? "sle" : "ule"} ${type} ${v}, ${refine.range.max}`,
        );
      }
    }
    if (refine.minLength !== undefined || refine.maxLength !== undefined) {
      const n = this.host.temp();
      this.host.emit(`${n} = call i64 @fsh_rt_str_units(ptr ${v})`);
      if (refine.minLength !== undefined)
        test(this.host, `icmp sge i64 ${n}, ${refine.minLength}`);
      if (refine.maxLength !== undefined)
        test(this.host, `icmp sle i64 ${n}, ${refine.maxLength}`);
    }
    let holds = tests[0]!;
    for (const x of tests.slice(1)) {
      const both = this.host.temp();
      this.host.emit(`${both} = and i1 ${holds}, ${x}`);
      holds = both;
    }
    return holds;
  }

  // Goes on when a reading step succeeded, an i32 or i1 that isn't zero; otherwise the reading
  // function fails, after `undo` drops what it had made.
  jsonGuard(
    this: Mut<this>,
    ok: string,
    width: "i32" | "i1",
    undo: (cg: Mut<H>) => void,
  ) {
    const [bad, good] = [this.host.label(), this.host.label()];
    let test = ok;
    if (width === "i32") {
      test = this.host.temp();
      this.host.emit(`${test} = icmp ne i32 ${ok}, 0`);
    }
    this.host.emit(`br i1 ${test}, label %${good}, label %${bad}`);
    this.host.startBlock(bad);
    undo(this.host);
    this.host.emit("ret i1 false");
    this.host.startBlock(good);
  }

  // Fails the reading function with "expected <what>" at the reader's place.
  jsonExpected(
    this: Mut<this>,
    r: string,
    what: string,
    undo: (cg: Mut<H>) => void,
  ) {
    const ignored = this.host.temp();
    const line = `${ignored} = call i32 @fsh_rt_json_expected(ptr ${r}, ptr ${this.host.cString(what)})`;
    this.host.emit(line);
    undo(this.host);
    this.host.emit("ret i1 false");
    const label2 = this.host.label();
    this.host.startBlock(label2);
  }

  // A value of the type, read inside a reading function, which fails and returns where it can't.
  readParts(this: Mut<this>, r: string, t: Type): string {
    const literal = this.host.recOf(t);
    if (literal?.kind === "literal")
      return this.readLiteral(r, t as LiteralType);
    if (t === "null") {
      const ok = this.host.temp();
      this.host.emit(`${ok} = call i32 @fsh_rt_json_null(ptr ${r})`);
      this.jsonGuard(ok, "i32", (_cg: Mut<H>) => {});
      return "zeroinitializer";
    }
    if (t === "boolean") {
      const [slot, ok, v, b] = [
        this.host.alloca("i32"),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      this.host.emit(
        `${ok} = call i32 @fsh_rt_json_bool(ptr ${r}, ptr ${slot})`,
      );
      this.jsonGuard(ok, "i32", (_cg: Mut<H>) => {});
      this.host.emit(`${v} = load i32, ptr ${slot}`);
      this.host.emit(`${b} = trunc i32 ${v} to i1`);
      return b;
    }
    if (t === "string") {
      const [slot, ok, v] = [
        this.host.alloca("ptr"),
        this.host.temp(),
        this.host.temp(),
      ];
      const line = `${ok} = call i32 @fsh_rt_json_text(ptr ${r}, ptr ${slot}, ptr ${this.host.cString("string")})`;
      this.host.emit(line);
      this.jsonGuard(ok, "i32", (_cg: Mut<H>) => {});
      this.host.emit(`${v} = load ptr, ptr ${slot}`);
      return v;
    }
    if (isFloat(t)) {
      const [slot, ok, v] = [
        this.host.alloca("double"),
        this.host.temp(),
        this.host.temp(),
      ];
      const line2 = `${ok} = call i32 @fsh_rt_json_float(ptr ${r}, ptr ${slot}, ptr ${this.host.cString(t)})`;
      this.host.emit(line2);
      this.jsonGuard(ok, "i32", (_cg: Mut<H>) => {});
      this.host.emit(`${v} = load double, ptr ${slot}`);
      if (t === "f64") return v;
      const narrow = this.host.temp();
      this.host.emit(`${narrow} = fptrunc double ${v} to float`);
      return narrow;
    }
    if (typeof t === "string" && isInteger(t)) {
      const { bits, signed } = integerInfo(t as Integer);
      const [slot, ok, v] = [
        this.host.alloca("i128"),
        this.host.temp(),
        this.host.temp(),
      ];
      const line3 = `${ok} = call i32 @fsh_rt_json_int(ptr ${r}, ptr ${slot}, i32 ${bits}, i32 ${signed ? 1 : 0}, ptr ${this.host.cString(t)})`;
      this.host.emit(line3);
      this.jsonGuard(ok, "i32", (_cg: Mut<H>) => {});
      this.host.emit(`${v} = load i128, ptr ${slot}`);
      if (bits === 128) return v;
      const narrow = this.host.temp();
      this.host.emit(`${narrow} = trunc i128 ${v} to i${bits}`);
      return narrow;
    }
    const c = this.host.tables.typing.rec(t as Exclude<Type, string>);
    if (c.kind === "param" && c.concrete !== undefined)
      return this.readParts(r, c.concrete);
    if (c.kind === "brand")
      return this.readRefined(r, t as Exclude<Type, string> as BrandType);
    if (c.kind === "recursive") {
      const [ok, v] = this.jsonRead(r, c.of);
      this.jsonGuard(ok, "i1", (_cg: Mut<H>) => {});
      const [of, low] = [
        this.host.tables.typing.lower(c.of),
        this.host.tables.typing.lower(t),
      ];
      return this.host.convert(v, of, low);
    }
    if (c.kind === "array")
      return this.readElements(
        r,
        t as Exclude<Type, string> as ArrayType,
        false,
        0,
        (_cg: Mut<H>) => {},
      );
    if (c.kind === "map")
      return this.readEntries(r, t as Exclude<Type, string> as MapType);
    if (c.kind === "union") {
      const first =
        c.members.length > 0 ? this.host.recOf(c.members[0]!) : undefined;
      const oneEnum =
        first !== undefined &&
        first.kind === "variant" &&
        c.members.every((m) => {
          const mr = this.host.recOf(m);
          return (
            mr !== undefined && mr.kind === "variant" && mr.enum === first.enum
          );
        });
      return oneEnum
        ? this.readVariant(r, t as Exclude<Type, string> as UnionType)
        : this.readMember(r, t as Exclude<Type, string> as UnionType);
    }
    if (c.kind === "variant")
      return this.readVariant(r, t as Exclude<Type, string> as VariantType);
    if (c.kind === "fixed")
      return this.readFixed(r, t as Exclude<Type, string> as FixedType);
    if (c.kind === "object" && this.host.tables.typing.isTuple(t))
      return this.readTuple(r, t as Exclude<Type, string> as ObjectType);
    if (c.kind === "class" && c.date === true) {
      const [slot, ok, ms, boxed] = [
        this.host.alloca("i64"),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      this.host.emit(
        `${ok} = call i32 @fsh_rt_json_date_in(ptr ${r}, ptr ${slot})`,
      );
      this.jsonGuard(ok, "i32", (_cg: Mut<H>) => {});
      this.host.emit(`${ms} = load i64, ptr ${slot}`);
      this.host.emit(
        `${boxed} = insertvalue ${this.host.llvm(t)} undef, i64 ${ms}, ${this.host.tables.typing.fieldSlot(t as ClassType, 0)}`,
      );
      return boxed;
    }
    const ver = this.host.tables.versionedTypes.get(t);
    if (ver !== undefined)
      return this.readVersioned(r, t as Exclude<Type, string>, ver);
    return this.readRawObject(r, t as Exclude<Type, string>);
  }

  // Reads an object or class's own fields directly without version dispatch.
  readRawObject(this: Mut<this>, r: string, t: Exclude<Type, string>): string {
    const c = this.host.tables.typing.rec(t);
    let fields: JsonField[] = [];
    let strict = false;
    if (c.kind === "class") {
      strict = c.strict === true;
      fields = this.host.jsonFields(t as ClassType, true, true);
    } else {
      if (c.kind === "object" && c.strict === true) strict = true;
      const written = this.host.tables.typing.fieldsAsWritten(t as ObjectType);
      for (let i: usize = 0; i < written.length; i++)
        fields.push({
          name: written[i]!.name,
          type: written[i]!.type,
          path: [i],
          omit: written[i]!.optional !== undefined,
        });
    }
    return this.readObject(
      r,
      t,
      fields,
      strict,
      this.host.tables.versionedTypes.has(t),
    );
  }

  // Reads a `@version(n)` object or class: peeks `"__v"` (defaulting to 1 if absent), rejects
  // invalid or future versions, and upgrades older versions through the compile-time-verified
  // `migrate` chain `v -> v+1 -> ... -> n`.
  readVersioned(
    this: Mut<this>,
    r: string,
    t: Exclude<Type, string>,
    ver: VersionInfo,
  ): string {
    const targetLow = this.host.tables.typing.lower(t);
    const targetLlvm = this.host.llvm(targetLow);
    const resultSlot = this.host.alloca(targetLlvm);
    const got = this.host.temp();
    this.host.emit(`${got} = call i64 @fsh_rt_json_peek_version(ptr ${r})`);
    const [notObj, checkBounds, fallback, errBlock, dispatch, done] = [
      this.host.temp(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`${notObj} = icmp eq i64 ${got}, -1`);
    this.host.emit(
      `br i1 ${notObj}, label %${fallback}, label %${checkBounds}`,
    );
    this.host.startBlock(fallback);
    const rawFallback = this.readRawObject(r, t);
    this.host.emit(`store ${targetLlvm} ${rawFallback}, ptr ${resultSlot}`);
    this.host.emit(`br label %${done}`);
    this.host.startBlock(checkBounds);
    const [isInvalid, isTooNew, isBad] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${isInvalid} = icmp eq i64 ${got}, -2`);
    this.host.emit(`${isTooNew} = icmp sgt i64 ${got}, ${ver.version}`);
    this.host.emit(`${isBad} = or i1 ${isInvalid}, ${isTooNew}`);
    this.host.emit(`br i1 ${isBad}, label %${errBlock}, label %${dispatch}`);
    this.host.startBlock(errBlock);
    const ignored = this.host.temp();
    this.host.emit(
      `${ignored} = call i32 @fsh_rt_json_version_error(ptr ${r}, i64 ${got}, i64 ${ver.version})`,
    );
    this.host.emit("ret i1 false");
    this.host.startBlock(dispatch);
    const [isZero, eff] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${isZero} = icmp eq i64 ${got}, 0`);
    this.host.emit(`${eff} = select i1 ${isZero}, i64 1, i64 ${got}`);
    let caseLabels: string[] = [];
    for (let k: usize = 0; k < ver.steps.length; k++)
      caseLabels.push(this.host.label());
    let cases = "";
    for (let k: usize = 0; k < ver.steps.length; k++)
      cases += ` i64 ${ver.steps[k]!.version}, label %${caseLabels[k]!}`;
    this.host.emit(`switch i64 ${eff}, label %${errBlock} [${cases} ]`);
    for (let k: usize = 0; k < ver.steps.length; k++) {
      this.host.startBlock(caseLabels[k]!);
      const stepType = ver.steps[k]!.type as Exclude<Type, string>;
      let curVal = this.readRawObject(r, stepType);
      for (let s: usize = k; s + 1 < ver.steps.length; s++) {
        const curType = ver.steps[s]!.type;
        const curMig = ver.steps[s]!.migrate!;
        const curTakesRef = ver.steps[s]!.migrateTakesRef === true;
        const nextType = ver.steps[s + 1]!.type;
        const curLow = this.host.tables.typing.lower(curType);
        const curLlvm = this.host.llvm(curLow);
        const nextLow = this.host.tables.typing.lower(nextType);
        const nextLlvm = this.host.llvm(nextLow);
        const fnSym = this.host.valueSymbol(curMig);
        const nextVal = this.host.temp();
        if (curTakesRef) {
          const refSlot = this.host.alloca(curLlvm);
          this.host.emit(`store ${curLlvm} ${curVal}, ptr ${refSlot}`);
          this.host.emit(
            `${nextVal} = call ${nextLlvm} ${fnSym}(ptr ${refSlot})`,
          );
          this.dropRead(curVal, curType);
        } else {
          this.host.emit(
            `${nextVal} = call ${nextLlvm} ${fnSym}(${curLlvm} ${curVal})`,
          );
        }
        curVal = nextVal;
      }
      this.host.emit(`store ${targetLlvm} ${curVal}, ptr ${resultSlot}`);
      this.host.emit(`br label %${done}`);
    }
    this.host.startBlock(done);
    const out = this.host.temp();
    this.host.emit(`${out} = load ${targetLlvm}, ptr ${resultSlot}`);
    return out;
  }

  // A missing field's `@json.default`, read from its JSON text as the field's type, which the
  // checker made sure it fits; should a refinement still turn it down, the field reads as missing.
  readFallback(
    this: Mut<this>,
    r: string,
    f: Ref<JsonField>,
    slot: string,
    undo: (cg: Mut<H>) => void,
  ) {
    const [d, message] = [this.host.temp(), this.host.temp()];
    const text = this.host.text(f.fallback!);
    this.host.emit(`${d} = call ptr @fsh_rt_json_in(ptr ${text})`);
    const [ok, v] = this.jsonRead(d, f.type);
    this.host.emit(`${message} = call ptr @fsh_rt_json_close(ptr ${d})`);
    this.host.emit(`call void @fsh_rt_str_release(ptr ${message})`);
    const name = f.name;
    this.jsonGuard(ok, "i1", (cg: Mut<H>) => {
      const [ignored, text] = [cg.temp(), cg.cString(name)];
      cg.emit(
        `${ignored} = call i32 @fsh_rt_json_missing(ptr ${r}, ptr ${text})`,
      );
      undo(cg);
    });
    const lower = this.host.tables.typing.lower(f.type);
    const llvm = this.host.llvm(lower);
    this.host.emit(`store ${llvm} ${v}, ptr ${slot}`);
  }

  // A missing field's computed `@json.default`, calling its synthesized static method fresh each
  // time the field is absent.
  readComputedFallback(this: Mut<this>, f: Ref<JsonField>, slot: string) {
    const fn = f.defaultFn!;
    const retType = this.host.inst(fn).returns;
    const retLow = this.host.tables.typing.lower(retType);
    const retLlvm = this.host.llvm(retLow);
    const fnSym = this.host.valueSymbol(fn);
    const raw = this.host.temp();
    this.host.emit(`${raw} = call ${retLlvm} ${fnSym}()`);
    const targetLow = this.host.tables.typing.lower(f.type);
    const targetLlvm = this.host.llvm(targetLow);
    const val = this.host.convert(raw, retLow, targetLow);
    this.host.emit(`store ${targetLlvm} ${val}, ptr ${slot}`);
  }

  // A literal type's value, read as its base and checked; the error points at where it starts.
  readLiteral(this: Mut<this>, r: string, t: LiteralType): string {
    const [mark, start] = [this.host.alloca("[3 x i64]"), this.host.temp()];
    this.host.emit(`${start} = call i32 @fsh_rt_json_peek(ptr ${r})`);
    this.host.emit(`call void @fsh_rt_json_save(ptr ${r}, ptr ${mark})`);
    const literal = this.host.tables.typing.rec(t).value;
    const what =
      typeof literal === "string"
        ? JSON.stringify(literal)
        : literalText(literal);
    const base: Type =
      typeof literal === "string"
        ? "string"
        : typeof literal === "boolean"
          ? "boolean"
          : "i64";
    const v = this.readParts(r, base);
    const same = this.host.temp();
    if (base === "string") {
      const found = this.host.temp();
      const line = `${found} = call i32 @fsh_rt_json_same(ptr ${v}, ptr ${this.host.cString(this.host.tables.typing.rec(t).value as string)}, i64 ${new TextEncoder().encode(this.host.tables.typing.rec(t).value as string).length})`;
      this.host.emit(line);
      this.host.emit(`call void @fsh_rt_str_release(ptr ${v})`);
      this.host.emit(`${same} = icmp ne i32 ${found}, 0`);
    } else if (base === "boolean")
      this.host.emit(`${same} = icmp eq i1 ${v}, ${literalText(literal)}`);
    else this.host.emit(`${same} = icmp eq i64 ${v}, ${literalText(literal)}`);
    this.jsonGuard(same, "i1", (cg) => {
      cg.emit(`call void @fsh_rt_json_restore(ptr ${r}, ptr ${mark})`);
      const ignored = cg.temp();
      const line2 = `${ignored} = call i32 @fsh_rt_json_unlike(ptr ${r}, ptr ${cg.cString(what)})`;
      cg.emit(line2);
    });
    return "zeroinitializer";
  }

  // An array's elements, each pushed as it is read; a failure drops what was read. `after` reads
  // on from a rest tuple's fixed elements, `from` of them, which `undo` drops on a failure.
  // `opened`: a tuple's rest, read on from element `from` of an array already opened, with what
  // was read before it dropped by `earlier` if this part fails.
  readElements(
    this: Mut<this>,
    r: string,
    t: ArrayType,
    opened: boolean,
    from: usize,
    earlier: (cg: Mut<H>) => void,
  ): string {
    const array = this.host.alloca(ARRAY);
    this.host.emit(`store ${ARRAY} zeroinitializer, ptr ${array}`);
    const undo = (cg: Mut<H>) => {
      earlier(cg);
      const held = cg.temp();
      cg.emit(`${held} = load ${ARRAY}, ptr ${array}`);
      const low = cg.tables.typing.lower(t);
      cg.dispose(held, low);
    };
    if (!opened) {
      const started = this.host.temp();
      const line = `${started} = call i32 @fsh_rt_json_open(ptr ${r}, i32 91, ptr ${this.host.cString("array")})`;
      this.host.emit(line);
      this.jsonGuard(started, "i32", (_cg: Mut<H>) => {});
    }
    const index = this.host.alloca("i64");
    this.host.emit(`store i64 ${from}, ptr ${index}`);
    const hadError = this.host.alloca("i1");
    this.host.emit(`store i1 false, ptr ${hadError}`);
    const [head, item, done] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br label %${head}`);
    this.host.startBlock(head);
    const [i, first, more] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${i} = load i64, ptr ${index}`);
    this.host.emit(`${first} = icmp eq i64 ${i}, 0`);
    const wide = this.host.temp();
    this.host.emit(`${wide} = zext i1 ${first} to i32`);
    this.host.emit(
      `${more} = call i32 @fsh_rt_json_more(ptr ${r}, i32 93, i32 ${wide})`,
    );
    const [failed, ended] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${failed} = icmp slt i32 ${more}, 0`);
    const [bad, ok] = [this.host.label(), this.host.label()];
    this.host.emit(`br i1 ${failed}, label %${bad}, label %${ok}`);
    this.host.startBlock(bad);
    undo(this.host);
    this.host.emit("ret i1 false");
    this.host.startBlock(ok);
    this.host.emit(`${ended} = icmp eq i32 ${more}, 0`);
    this.host.emit(`br i1 ${ended}, label %${done}, label %${item}`);
    this.host.startBlock(item);
    const startAt = this.host.temp();
    this.host.emit(`${startAt} = call i64 @fsh_rt_json_pos(ptr ${r})`);
    const startDepth = this.host.temp();
    this.host.emit(`${startDepth} = call i64 @fsh_rt_json_depth(ptr ${r})`);
    const mark = this.host.temp();
    this.host.emit(
      `${mark} = call i64 @fsh_rt_json_index_path(ptr ${r}, i64 ${i})`,
    );
    const [read, v] = this.jsonRead(r, this.host.tables.typing.rec(t).element);
    const [itemOk, itemBad, tryRec, recOk, failItem] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br i1 ${read}, label %${itemOk}, label %${itemBad}`);
    this.host.startBlock(itemBad);
    this.host.emit(`call void @fsh_rt_json_back(ptr ${r}, i64 ${mark})`);
    const [collecting, isCollecting] = [this.host.temp(), this.host.temp()];
    this.host.emit(
      `${collecting} = call i32 @fsh_rt_json_collecting(ptr ${r})`,
    );
    this.host.emit(`${isCollecting} = icmp ne i32 ${collecting}, 0`);
    this.host.emit(
      `br i1 ${isCollecting}, label %${tryRec}, label %${failItem}`,
    );
    this.host.startBlock(tryRec);
    const [recovered, didRecover] = [this.host.temp(), this.host.temp()];
    this.host.emit(
      `${recovered} = call i32 @fsh_rt_json_recover(ptr ${r}, i64 ${startAt}, i64 ${startDepth}, i32 93)`,
    );
    this.host.emit(`${didRecover} = icmp ne i32 ${recovered}, 0`);
    this.host.emit(`br i1 ${didRecover}, label %${recOk}, label %${failItem}`);
    this.host.startBlock(recOk);
    this.host.emit(`store i1 true, ptr ${hadError}`);
    const nextBad = this.host.temp();
    this.host.emit(`${nextBad} = add i64 ${i}, 1`);
    this.host.emit(`store i64 ${nextBad}, ptr ${index}`);
    this.host.emit(`br label %${head}`);
    this.host.startBlock(failItem);
    undo(this.host);
    this.host.emit("ret i1 false");
    this.host.startBlock(itemOk);
    this.host.emit(`call void @fsh_rt_json_back(ptr ${r}, i64 ${mark})`);
    const element = this.host.tables.typing.lower(
      this.host.tables.typing.rec(t).element,
    );
    this.arrays().appended(array, element, v);
    const next = this.host.temp();
    this.host.emit(`${next} = add i64 ${i}, 1`);
    this.host.emit(`store i64 ${next}, ptr ${index}`);
    this.host.emit(`br label %${head}`);
    this.host.startBlock(done);
    const [anyErr, doneErr, doneOk] = [
      this.host.temp(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`${anyErr} = load i1, ptr ${hadError}`);
    this.host.emit(`br i1 ${anyErr}, label %${doneErr}, label %${doneOk}`);
    this.host.startBlock(doneErr);
    undo(this.host);
    this.host.emit("ret i1 false");
    this.host.startBlock(doneOk);
    const result = this.host.temp();
    this.host.emit(`${result} = load ${ARRAY}, ptr ${array}`);
    return result;
  }

  // A tuple's elements, exactly as many as it has, in order.
  readTuple(this: Mut<this>, r: string, t: ObjectType): string {
    let [order, rest] = this.host.tupleOrder(t);
    const written = this.host.tables.typing.fieldsAsWritten(t);
    for (let k: usize = 0; k < order.length; k++)
      order[k]!.f.type = written[order[k]!.i]!.type;
    if (rest !== undefined) rest.f.type = written[rest.i]!.type;
    const low = this.host.tables.typing.lower(t);
    const whole = this.host.llvm(low);
    const opened = this.host.temp();
    const line = `${opened} = call i32 @fsh_rt_json_open(ptr ${r}, i32 91, ptr ${this.host.cString("array")})`;
    this.host.emit(line);
    this.jsonGuard(opened, "i32", (_cg: Mut<H>) => {});
    let read: { v: string; type: Type; i: usize }[] = [];
    // Optional elements are read into slots, empty until read, since the array may end first.
    const required = this.host.tables.typing.rec(t).required ?? order.length;
    const slots = order.slice(required as i64).map(({ f, i }) => {
      const lower2 = this.host.tables.typing.lower(f.type);
      const llvm2 = this.host.llvm(lower2);
      const slot = this.host.alloca(llvm2);
      const lower3 = this.host.tables.typing.lower(f.type);
      const line2 = `store ${this.host.llvm(lower3)} ${this.host.convert("zeroinitializer", "null", lower3)}, ptr ${slot}`;
      this.host.emit(line2);
      return { slot, type: f.type, i };
    });
    const what =
      rest !== undefined
        ? `an array of at least ${order.length}`
        : required === order.length
          ? `an array of ${order.length}`
          : `an array of ${required} to ${order.length}`;
    const finish = this.host.label();
    let nAt: usize = 0;
    for (const { f, i } of order) {
      const n = nAt;
      nAt++;
      const right = this.tupleStep(r, n, 1, read, slots);
      const [bad, good] = [this.host.label(), this.host.label()];
      // Where an optional element would be, the array may end instead.
      this.host.emit(
        `br i1 ${right}, label %${good}, label %${(n as usize) < required ? bad : finish}`,
      );
      if ((n as usize) < required) {
        this.host.startBlock(bad);
        this.jsonExpected(r, what, (cg: Mut<H>) =>
          new Rendering(cg).undoRead(read, slots),
        );
        this.host.emit(`br label %${good}`);
      }
      this.host.startBlock(good);
      const mark = this.host.temp();
      this.host.emit(
        `${mark} = call i64 @fsh_rt_json_index_path(ptr ${r}, i64 ${n})`,
      );
      const [ok, v] = this.jsonRead(r, f.type);
      this.jsonGuard(ok, "i1", (cg: Mut<H>) =>
        new Rendering(cg).undoRead(read, slots),
      );
      this.host.emit(`call void @fsh_rt_json_back(ptr ${r}, i64 ${mark})`);
      if ((n as usize) < required) read.push({ v, type: f.type, i });
      else {
        const lower5 = this.host.tables.typing.lower(f.type);
        const line4 = `store ${this.host.llvm(lower5)} ${v}, ptr ${slots[n - required]!.slot}`;
        this.host.emit(line4);
      }
    }
    if (rest !== undefined) {
      // The fixed elements dominate the rest's reads, so its failures can drop them.
      read.push({
        v: this.readElements(
          r,
          rest.f.type as ArrayType,
          true,
          order.length,
          (cg: Mut<H>) => new Rendering(cg).undoRead(read, slots),
        ),
        type: rest.f.type,
        i: rest.i,
      });
    } else {
      const right = this.tupleStep(r, order.length, 0, read, slots);
      const [bad, good] = [this.host.label(), this.host.label()];
      this.host.emit(`br i1 ${right}, label %${good}, label %${bad}`);
      this.host.startBlock(bad);
      this.jsonExpected(r, what, (cg: Mut<H>) =>
        new Rendering(cg).undoRead(read, slots),
      );
      this.host.emit(`br label %${good}`);
      this.host.startBlock(good);
    }
    this.host.emit(`br label %${finish}`);
    this.host.startBlock(finish);
    let parts: { v: string; type: Type; i: usize }[] = [...read];
    for (const x of slots)
      parts.push({ v: this.loadedSlot(x.slot, x.type), type: x.type, i: x.i });
    let agg = "undef";
    for (const x of parts) {
      const next = this.host.temp();
      const lower6 = this.host.tables.typing.lower(x.type);
      const line5 = `${next} = insertvalue ${whole} ${agg}, ${this.host.llvm(lower6)} ${x.v}, ${this.host.tables.typing.fieldSlot(low as ObjectType, x.i)}`;
      this.host.emit(line5);
      agg = next;
    }
    return agg;
  }

  // A fixed array's elements, read in place; any other length fails as a tuple's does.
  readFixed(this: Mut<this>, r: string, t: FixedType): string {
    const element = this.host.tables.typing.rec(t).element;
    const size = this.host.tables.typing.rec(t).size;
    const lowered = this.host.tables.typing.lower(element);
    const low = this.host.tables.typing.lower(t);
    const [whole, item] = [this.host.llvm(low), this.host.llvm(lowered)];
    const [slot, count] = [this.host.alloca(whole), this.host.alloca("i64")];
    this.host.emit(`store i64 0, ptr ${count}`);
    const what = `an array of ${size}`;
    // Drops the elements read so far, in a loop of its own.
    const undo = (cg: Mut<H>) => {
      if (!cg.needsDrop(element)) return;
      const index = cg.alloca("i64");
      cg.emit(`store i64 0, ptr ${index}`);
      const [head, body, done] = [cg.label(), cg.label(), cg.label()];
      cg.emit(`br label %${head}`);
      cg.startBlock(head);
      const [i, n, more, at, v, next] = [
        cg.temp(),
        cg.temp(),
        cg.temp(),
        cg.temp(),
        cg.temp(),
        cg.temp(),
      ];
      cg.emit(`${i} = load i64, ptr ${index}`);
      cg.emit(`${n} = load i64, ptr ${count}`);
      cg.emit(`${more} = icmp ult i64 ${i}, ${n}`);
      cg.emit(`br i1 ${more}, label %${body}, label %${done}`);
      cg.startBlock(body);
      cg.emit(`${at} = getelementptr ${whole}, ptr ${slot}, i64 0, i64 ${i}`);
      cg.emit(`${v} = load ${item}, ptr ${at}`);
      new Rendering(cg).dropRead(v, element);
      cg.emit(`${next} = add i64 ${i}, 1`);
      cg.emit(`store i64 ${next}, ptr ${index}`);
      cg.emit(`br label %${head}`);
      cg.startBlock(done);
    };
    const opened = this.host.temp();
    const line = `${opened} = call i32 @fsh_rt_json_open(ptr ${r}, i32 91, ptr ${this.host.cString("array")})`;
    this.host.emit(line);
    this.jsonGuard(opened, "i32", (_cg: Mut<H>) => {});
    const [head, ended, next, short, long, done, read] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br label %${head}`);
    this.host.startBlock(head);
    const [i, first, wide, more, readable, end, full] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${i} = load i64, ptr ${count}`);
    this.host.emit(`${first} = icmp eq i64 ${i}, 0`);
    this.host.emit(`${wide} = zext i1 ${first} to i32`);
    this.host.emit(
      `${more} = call i32 @fsh_rt_json_more(ptr ${r}, i32 93, i32 ${wide})`,
    );
    this.host.emit(`${readable} = icmp sge i32 ${more}, 0`);
    this.jsonGuard(readable, "i1", undo);
    this.host.emit(`${end} = icmp eq i32 ${more}, 0`);
    this.host.emit(`${full} = icmp eq i64 ${i}, ${size}`);
    this.host.emit(`br i1 ${end}, label %${ended}, label %${next}`);
    this.host.startBlock(ended);
    this.host.emit(`br i1 ${full}, label %${done}, label %${short}`);
    this.host.startBlock(short);
    this.jsonExpected(r, what, undo);
    this.host.emit(`br label %${done}`);
    this.host.startBlock(next);
    this.host.emit(`br i1 ${full}, label %${long}, label %${read}`);
    this.host.startBlock(long);
    this.jsonExpected(r, what, undo);
    this.host.emit(`br label %${read}`);
    this.host.startBlock(read);
    const mark = this.host.temp();
    this.host.emit(
      `${mark} = call i64 @fsh_rt_json_index_path(ptr ${r}, i64 ${i})`,
    );
    const [ok, v] = this.jsonRead(r, element);
    this.jsonGuard(ok, "i1", undo);
    this.host.emit(`call void @fsh_rt_json_back(ptr ${r}, i64 ${mark})`);
    const [at, step] = [this.host.temp(), this.host.temp()];
    this.host.emit(
      `${at} = getelementptr ${whole}, ptr ${slot}, i64 0, i64 ${i}`,
    );
    this.host.emit(`store ${item} ${v}, ptr ${at}`);
    this.host.emit(`${step} = add i64 ${i}, 1`);
    this.host.emit(`store i64 ${step}, ptr ${count}`);
    this.host.emit(`br label %${head}`);
    this.host.startBlock(done);
    const result = this.host.temp();
    this.host.emit(`${result} = load ${whole}, ptr ${slot}`);
    return result;
  }

  // A value read out of a tuple element's slot.
  loadedSlot(this: Mut<this>, slot: string, type: Type): string {
    const v = this.host.temp();
    const lower4 = this.host.tables.typing.lower(type);
    const line3 = `${v} = load ${this.host.llvm(lower4)}, ptr ${slot}`;
    this.host.emit(line3);
    return v;
  }

  // Drops a tuple's elements read so far, when reading the rest fails.
  undoRead(
    this: Mut<this>,
    read: Ref<{ v: string; type: Type; i: usize }[]>,
    slots: Ref<{ slot: string; type: Type; i: usize }[]>,
  ): void {
    for (const x of read) this.dropRead(x.v, x.type);
    for (const x of slots) {
      const loaded2 = this.loadedSlot(x.slot, x.type);
      this.dropRead(loaded2, x.type);
    }
  }

  // Whether a tuple's element follows, or with `wanted` 0 its array ends, failing on bad text.
  tupleStep(
    this: Mut<this>,
    r: string,
    n: usize,
    wanted: 0 | 1,
    read: Ref<{ v: string; type: Type; i: usize }[]>,
    slots: Ref<{ slot: string; type: Type; i: usize }[]>,
  ): string {
    const [more, readable, right] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(
      `${more} = call i32 @fsh_rt_json_more(ptr ${r}, i32 93, i32 ${n === 0 ? 1 : 0})`,
    );
    this.host.emit(`${readable} = icmp sge i32 ${more}, 0`);
    this.jsonGuard(readable, "i1", (cg: Mut<H>) =>
      new Rendering(cg).undoRead(read, slots),
    );
    this.host.emit(`${right} = icmp eq i32 ${more}, ${wanted}`);
    return right;
  }

  // An object's fields by key, in any order, unknown keys passed over (or refused when `@json.strict`)
  // and a repeated key's last value kept, as JavaScript reads them; a missing field is an error
  // unless it may be empty. A failure drops the fields read so far.
  readObject(
    this: Mut<this>,
    r: string,
    t: Exclude<Type, string>,
    fields: Ref<JsonField[]>,
    strict = false,
    allowVersionTag = false,
  ) {
    const slots = fields.map((f) => {
      const lower2 = this.host.tables.typing.lower(f.type);
      const llvm2 = this.host.llvm(lower2);
      return {
        ...f,
        slot: this.host.alloca(llvm2),
        seen: this.host.alloca("i1"),
        present: this.host.alloca("i1"),
      };
    });
    for (const f of slots) {
      this.host.emit(`store i1 false, ptr ${f.seen}`);
      this.host.emit(`store i1 false, ptr ${f.present}`);
    }
    const hadError = this.host.alloca("i1");
    this.host.emit(`store i1 false, ptr ${hadError}`);
    const undo = (cg: Mut<H>) => {
      for (const f of slots.filter((f) => cg.needsDrop(f.type))) {
        const [was, drop, after, v] = [
          cg.temp(),
          cg.label(),
          cg.label(),
          cg.temp(),
        ];
        cg.emit(`${was} = load i1, ptr ${f.seen}`);
        cg.emit(`br i1 ${was}, label %${drop}, label %${after}`);
        cg.startBlock(drop);
        const lower3 = cg.tables.typing.lower(f.type);
        const line = `${v} = load ${cg.llvm(lower3)}, ptr ${f.slot}`;
        cg.emit(line);
        new Rendering(cg).dropRead(v, f.type);
        cg.emit(`br label %${after}`);
        cg.startBlock(after);
      }
    };
    const opened = this.host.temp();
    const line2 = `${opened} = call i32 @fsh_rt_json_open(ptr ${r}, i32 123, ptr ${this.host.cString("object")})`;
    this.host.emit(line2);
    this.jsonGuard(opened, "i32", (_cg: Mut<H>) => {});
    const first = this.host.alloca("i32");
    this.host.emit(`store i32 1, ptr ${first}`);
    const [head, entry, next, done] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br label %${head}`);
    this.host.startBlock(head);
    const [isFirst, more, failed, ended] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${isFirst} = load i32, ptr ${first}`);
    this.host.emit(`store i32 0, ptr ${first}`);
    this.host.emit(
      `${more} = call i32 @fsh_rt_json_more(ptr ${r}, i32 125, i32 ${isFirst})`,
    );
    this.host.emit(`${failed} = icmp sge i32 ${more}, 0`);
    this.jsonGuard(failed, "i1", undo);
    this.host.emit(`${ended} = icmp eq i32 ${more}, 0`);
    this.host.emit(`br i1 ${ended}, label %${done}, label %${entry}`);
    this.host.startBlock(entry);
    const [keySlot, gotKey, key] = [
      this.host.alloca("ptr"),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(
      `${gotKey} = call i32 @fsh_rt_json_key(ptr ${r}, ptr ${keySlot})`,
    );
    this.jsonGuard(gotKey, "i32", undo);
    this.host.emit(`${key} = load ptr, ptr ${keySlot}`);
    for (const f of slots) {
      if (f.skip === true) continue;
      const [found, match, skip] = [
        this.host.temp(),
        this.host.label(),
        this.host.label(),
      ];
      const same = this.host.temp();
      const line3 = `${found} = call i32 @fsh_rt_json_same(ptr ${key}, ptr ${this.host.cString(f.name)}, i64 ${new TextEncoder().encode(f.name).length})`;
      this.host.emit(line3);
      this.host.emit(`${same} = icmp ne i32 ${found}, 0`);
      this.host.emit(`br i1 ${same}, label %${match}, label %${skip}`);
      this.host.startBlock(match);
      const mark = this.host.temp();
      this.host.emit(
        `${mark} = call i64 @fsh_rt_json_field_path(ptr ${r}, ptr ${key})`,
      );
      this.host.emit(`call void @fsh_rt_str_release(ptr ${key})`);
      // A repeated key replaces the value read before.
      if (this.host.needsDrop(f.type)) {
        const [was, drop, after, old] = [
          this.host.temp(),
          this.host.label(),
          this.host.label(),
          this.host.temp(),
        ];
        this.host.emit(`${was} = load i1, ptr ${f.seen}`);
        this.host.emit(`store i1 false, ptr ${f.seen}`);
        this.host.emit(`br i1 ${was}, label %${drop}, label %${after}`);
        this.host.startBlock(drop);
        const lower4 = this.host.tables.typing.lower(f.type);
        const line4 = `${old} = load ${this.host.llvm(lower4)}, ptr ${f.slot}`;
        this.host.emit(line4);
        this.dropRead(old, f.type);
        this.host.emit(`br label %${after}`);
        this.host.startBlock(after);
      }
      if (f.omit === true)
        this.host.emit(`call void @fsh_rt_json_empty(ptr ${r}, i32 0)`);
      this.host.emit(`store i1 true, ptr ${f.present}`);
      const startAt = this.host.temp();
      this.host.emit(`${startAt} = call i64 @fsh_rt_json_pos(ptr ${r})`);
      const startDepth = this.host.temp();
      this.host.emit(`${startDepth} = call i64 @fsh_rt_json_depth(ptr ${r})`);
      const [ok, v] = this.jsonRead(r, f.type);
      const [fieldOk, fieldBad, tryRec, recOk, failField] = [
        this.host.label(),
        this.host.label(),
        this.host.label(),
        this.host.label(),
        this.host.label(),
      ];
      this.host.emit(`br i1 ${ok}, label %${fieldOk}, label %${fieldBad}`);
      this.host.startBlock(fieldBad);
      this.host.emit(`call void @fsh_rt_json_back(ptr ${r}, i64 ${mark})`);
      const [collecting, isCollecting] = [this.host.temp(), this.host.temp()];
      this.host.emit(
        `${collecting} = call i32 @fsh_rt_json_collecting(ptr ${r})`,
      );
      this.host.emit(`${isCollecting} = icmp ne i32 ${collecting}, 0`);
      this.host.emit(
        `br i1 ${isCollecting}, label %${tryRec}, label %${failField}`,
      );
      this.host.startBlock(tryRec);
      const [recovered, didRecover] = [this.host.temp(), this.host.temp()];
      this.host.emit(
        `${recovered} = call i32 @fsh_rt_json_recover(ptr ${r}, i64 ${startAt}, i64 ${startDepth}, i32 125)`,
      );
      this.host.emit(`${didRecover} = icmp ne i32 ${recovered}, 0`);
      this.host.emit(
        `br i1 ${didRecover}, label %${recOk}, label %${failField}`,
      );
      this.host.startBlock(recOk);
      this.host.emit(`store i1 true, ptr ${hadError}`);
      this.host.emit(`br label %${head}`);
      this.host.startBlock(failField);
      undo(this.host);
      this.host.emit("ret i1 false");
      this.host.startBlock(fieldOk);
      this.host.emit(`call void @fsh_rt_json_back(ptr ${r}, i64 ${mark})`);
      const lower5 = this.host.tables.typing.lower(f.type);
      const line5 = `store ${this.host.llvm(lower5)} ${v}, ptr ${f.slot}`;
      this.host.emit(line5);
      this.host.emit(`store i1 true, ptr ${f.seen}`);
      this.host.emit(`br label %${head}`);
      this.host.startBlock(skip);
    }
    if (strict) {
      if (allowVersionTag) {
        const [isVer, verSame, verSkip, badKey] = [
          this.host.temp(),
          this.host.temp(),
          this.host.label(),
          this.host.label(),
        ];
        const verKey = this.host.cString("__v");
        this.host.emit(
          `${isVer} = call i32 @fsh_rt_json_same(ptr ${key}, ptr ${verKey}, i64 3)`,
        );
        this.host.emit(`${verSame} = icmp ne i32 ${isVer}, 0`);
        this.host.emit(`br i1 ${verSame}, label %${verSkip}, label %${badKey}`);
        this.host.startBlock(verSkip);
        this.host.emit(`call void @fsh_rt_str_release(ptr ${key})`);
        const skippedVer = this.host.temp();
        this.host.emit(`${skippedVer} = call i32 @fsh_rt_json_skip(ptr ${r})`);
        this.jsonGuard(skippedVer, "i32", undo);
        this.host.emit(`br label %${head}`);
        this.host.startBlock(badKey);
      }
      let allowed: string[] = [];
      for (const f of slots) if (f.skip !== true) allowed.push(f.name);
      const ignored = this.host.temp();
      const namesPtr = this.host.cString(allowed.join("\0"));
      this.host.emit(
        `${ignored} = call i32 @fsh_rt_json_unexpected(ptr ${r}, ptr ${key}, ptr ${namesPtr}, i64 ${allowed.length})`,
      );
      this.host.emit(`call void @fsh_rt_str_release(ptr ${key})`);
      const [uColl, uIsColl, uSkip, uRec, uFail] = [
        this.host.temp(),
        this.host.temp(),
        this.host.label(),
        this.host.label(),
        this.host.label(),
      ];
      this.host.emit(`${uColl} = call i32 @fsh_rt_json_collecting(ptr ${r})`);
      this.host.emit(`${uIsColl} = icmp ne i32 ${uColl}, 0`);
      this.host.emit(`br i1 ${uIsColl}, label %${uSkip}, label %${uFail}`);
      this.host.startBlock(uSkip);
      const [uSkipped, uDidSkip] = [this.host.temp(), this.host.temp()];
      this.host.emit(`${uSkipped} = call i32 @fsh_rt_json_skip(ptr ${r})`);
      this.host.emit(`${uDidSkip} = icmp ne i32 ${uSkipped}, 0`);
      this.host.emit(`br i1 ${uDidSkip}, label %${uRec}, label %${uFail}`);
      this.host.startBlock(uRec);
      this.host.emit(`store i1 true, ptr ${hadError}`);
      this.host.emit(`br label %${head}`);
      this.host.startBlock(uFail);
      undo(this.host);
      this.host.emit("ret i1 false");
      this.host.startBlock(next);
      this.host.emit(`br label %${head}`);
    } else {
      this.host.emit(`call void @fsh_rt_str_release(ptr ${key})`);
      const skipped = this.host.temp();
      this.host.emit(`${skipped} = call i32 @fsh_rt_json_skip(ptr ${r})`);
      this.jsonGuard(skipped, "i32", undo);
      this.host.emit(`br label %${next}`);
      this.host.startBlock(next);
      this.host.emit(`br label %${head}`);
    }
    this.host.startBlock(done);
    for (const f of slots) {
      const [was, absent, join] = [
        this.host.temp(),
        this.host.label(),
        this.host.label(),
      ];
      this.host.emit(`${was} = load i1, ptr ${f.present}`);
      this.host.emit(`br i1 ${was}, label %${join}, label %${absent}`);
      this.host.startBlock(absent);
      const lower6 = this.host.tables.typing.lower(f.type);
      const empty =
        this.host.tables.typing.isOption(lower6) ||
        (f.omit === true && lower6 === "null");
      const hasDefault = f.fallback !== undefined || f.defaultFn !== undefined;
      if (f.skip !== true && (hasDefault || f.omit !== true))
        this.host.emit(`call void @fsh_rt_json_empty(ptr ${r}, i32 1)`);
      if (f.fallback !== undefined) {
        this.readFallback(r, f, f.slot, undo);
        this.host.emit(`store i1 true, ptr ${f.seen}`);
      } else if (f.defaultFn !== undefined) {
        this.readComputedFallback(f, f.slot);
        this.host.emit(`store i1 true, ptr ${f.seen}`);
      } else if (empty) {
        const lower7 = this.host.tables.typing.lower(f.type);
        const llvm3 = this.host.llvm(lower7);
        const lower8 = this.host.tables.typing.lower(f.type);
        const line6 = `store ${llvm3} ${this.host.convert("zeroinitializer", "null", lower8)}, ptr ${f.slot}`;
        this.host.emit(line6);
      } else {
        const ignored = this.host.temp();
        const expected = this.host.cString(
          this.host.tables.typing.show(f.type),
        );
        const line7 = `${ignored} = call i32 @fsh_rt_json_missing_as(ptr ${r}, ptr ${this.host.cString(f.name)}, ptr ${expected})`;
        this.host.emit(line7);
        const [mColl, mIsColl, mCont, mFail] = [
          this.host.temp(),
          this.host.temp(),
          this.host.label(),
          this.host.label(),
        ];
        this.host.emit(`${mColl} = call i32 @fsh_rt_json_collecting(ptr ${r})`);
        this.host.emit(`${mIsColl} = icmp ne i32 ${mColl}, 0`);
        this.host.emit(`br i1 ${mIsColl}, label %${mCont}, label %${mFail}`);
        this.host.startBlock(mFail);
        undo(this.host);
        this.host.emit("ret i1 false");
        this.host.startBlock(mCont);
        this.host.emit(`store i1 true, ptr ${hadError}`);
      }
      this.host.emit(`br label %${join}`);
      this.host.startBlock(join);
    }
    const [anyErr, objErr, objBuild] = [
      this.host.temp(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`${anyErr} = load i1, ptr ${hadError}`);
    this.host.emit(`br i1 ${anyErr}, label %${objErr}, label %${objBuild}`);
    this.host.startBlock(objErr);
    undo(this.host);
    this.host.emit("ret i1 false");
    this.host.startBlock(objBuild);
    let agg = "undef";
    for (const f of slots) {
      const v = this.host.temp();
      const lower9 = this.host.tables.typing.lower(f.type);
      const line8 = `${v} = load ${this.host.llvm(lower9)}, ptr ${f.slot}`;
      this.host.emit(line8);
      const made = this.host.temp();
      const lower10 = this.host.tables.typing.lower(f.type);
      const whole = this.host.tables.typing.lower(t);
      const line9 = `${made} = insertvalue ${this.host.llvm(whole)} ${agg}, ${this.host.llvm(lower10)} ${v}, ${f.path.join(", ")}`;
      this.host.emit(line9);
      agg = made;
    }
    return agg;
  }

  // The kinds of JSON value `t` is read from.
  jsonStarts(this: Mut<this>, t: Type): usize {
    const type = this.host.tables.typing.lower(t);
    if (type === "null") return JSON_NULL;
    if (type === "boolean") return JSON_BOOL;
    if (type === "string") return JSON_STRING;
    if (typeof type === "string") return JSON_NUMBER;
    const r = this.host.tables.typing.rec(type);
    if (r.kind === "literal")
      return typeof r.value === "string"
        ? JSON_STRING
        : typeof r.value === "boolean"
          ? JSON_BOOL
          : JSON_NUMBER;
    if (r.kind === "brand") return this.jsonStarts(r.base);
    if (r.kind === "recursive") return this.jsonStarts(r.of);
    if (r.kind === "variant") return JSON_STRING | JSON_OBJECT;
    if (r.kind === "union") {
      let kinds: usize = 0;
      for (const m of r.members) kinds = kinds | this.jsonStarts(m);
      return kinds;
    }
    if (r.kind === "class" && r.date === true) return JSON_STRING;
    if (
      r.kind === "array" ||
      r.kind === "fixed" ||
      (r.kind === "object" && this.host.tables.typing.isTuple(type))
    )
      return JSON_ARRAY;
    return JSON_OBJECT;
  }

  // The literals a value of `t` must be one of, each as its kind and text, or none when it may
  // be another value.
  jsonLiterals(this: Mut<this>, t: Type): string[] {
    const type = this.host.tables.typing.lower(t);
    if (type === "null") return [jsonCount(JSON_NULL) + jsonNamed("null")];
    if (typeof type === "string") return [];
    const r = this.host.tables.typing.rec(type);
    if (r.kind === "literal") {
      const text =
        typeof r.value === "string" ? `${r.value}` : literalText(r.value);
      return [jsonCount(this.jsonStarts(type)) + jsonNamed(text)];
    }
    let out: string[] = [];
    if (r.kind === "union")
      for (const m of r.members) {
        const of = this.jsonLiterals(m);
        if (of.length === 0) return [];
        out.push(...of);
      }
    return out;
  }

  // What the runtime needs to rule out members of a union before one is read, in the form its
  // fsh_json_look reads: the kinds of value each starts with and an object's fields. `id` is the
  // union's own, so that no two share a description's address.
  unionParts(this: Mut<this>, members: Ref<Type[]>, id: string): string {
    let out = jsonCount(members.length);
    for (const m of members) {
      let body = "";
      let count: usize = 0;
      for (const f of this.jsonFieldsRead(m)) {
        if (f.skip === true) continue;
        count++;
        const lower = this.host.tables.typing.lower(f.type);
        const optional =
          this.host.tables.typing.isOption(lower) ||
          (f.omit === true && lower === "null");
        const hasDefault =
          f.fallback !== undefined || f.defaultFn !== undefined;
        const needed = !hasDefault && !optional;
        const absent = !needed && (hasDefault || f.omit !== true);
        const literals = this.jsonLiterals(f.type);
        body +=
          jsonCount(
            this.jsonStarts(f.type) |
              (needed ? JSON_NEEDED : 0) |
              (f.omit === true ? JSON_OMIT : 0) |
              (absent ? JSON_ABSENT : 0),
          ) +
          jsonCount(literals.length) +
          jsonNamed(f.name) +
          literals.join("");
      }
      out += jsonCount(this.jsonStarts(m)) + jsonNamed(jsonCount(count) + body);
    }
    return out + id;
  }

  // The fields readObject reads `t` by, when that is how it is read.
  jsonFieldsRead(this: Mut<this>, t: Type): JsonField[] {
    if (typeof t === "string") return [];
    const raw = this.host.tables.typing.rec(t);
    if (raw.kind === "param" && raw.concrete !== undefined)
      return this.jsonFieldsRead(raw.concrete);
    if (raw.kind === "recursive") return this.jsonFieldsRead(raw.of);
    if (raw.kind === "class")
      return raw.date === true
        ? []
        : this.host.jsonFields(t as ClassType, true, true);
    if (raw.kind === "object" && !this.host.tables.typing.isTuple(t)) {
      const written = this.host.tables.typing.fieldsAsWritten(t as ObjectType);
      let fields: JsonField[] = [];
      for (let i: usize = 0; i < written.length; i++)
        fields.push({
          name: written[i]!.name,
          type: written[i]!.type,
          path: [i],
          omit: written[i]!.optional !== undefined,
        });
      return fields;
    }
    const type = this.host.tables.typing.lower(t);
    if (typeof type === "string") return [];
    const r = this.host.tables.typing.rec(type);
    if (r.kind === "recursive") return this.jsonFieldsRead(r.of);
    if (r.kind === "class")
      return r.date === true
        ? []
        : this.host.jsonFields(type as ClassType, true, true);
    let fields: JsonField[] = [];
    if (r.kind === "object" && !this.host.tables.typing.isTuple(type)) {
      const written = this.host.tables.typing.fieldsAsWritten(
        type as ObjectType,
      );
      for (let i: usize = 0; i < written.length; i++)
        fields.push({
          name: written[i]!.name,
          type: written[i]!.type,
          path: [i],
          omit: written[i]!.optional !== undefined,
        });
    }
    return fields;
  }

  // A union's value: each member that could be the one tried in turn from the same place, the one
  // that loses the least of the text winning, or of those that lose the same the first in the
  // order `membersRead` gives; when none reads, the error kept is from the one that read furthest.
  // The runtime picks the member to try, `next`. An enum's members are read together, tagged as
  // the enum is.
  readMember(this: Mut<this>, r: string, t: UnionType): string {
    const low = this.host.tables.typing.lower(t);
    const held = this.host.llvm(low);
    const result = this.host.alloca(held);
    // Each member in order, an enum's members together where its first one is.
    let groups = new Map<string, Type[]>();
    let parts: { member: Type; group: string }[] = [];
    const members2 = membersRead(this.host.tables.typing, t);
    for (const m of members2) {
      const variant = this.host.recOf(m);
      if (variant === undefined || variant.kind !== "variant") {
        parts.push({ member: m, group: "" });
        continue;
      }
      if (!groups.has(variant.enum)) {
        groups.set(variant.enum, []);
        parts.push({ member: m, group: variant.enum });
      }
      groups.set(variant.enum, [...groups.get(variant.enum)!, m]);
    }
    const members = parts.map((part) =>
      part.group === ""
        ? part.member
        : this.host.tables.typing.unionType([...groups.get(part.group)!]),
    );
    const described = this.host.tables.typing.described(t);
    const id = this.host.stableId("json.union", described, typeOwner(t));
    const parted = this.unionParts(members, id);
    const of = this.host.cString(parted);
    const what = this.host.cString(this.host.tables.typing.show(t));
    // The runtime's fsh_json_union: 120 bytes, then 8 for each member.
    const state = this.host.alloca(`[${15 + members.length} x i64]`);
    const next = this.host.alloca("i32");
    const [first, head, passed, lost, failed, done] = [
      this.host.temp(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(
      `${first} = call i32 @fsh_rt_json_union(ptr ${r}, ptr ${state}, ptr ${of}, ptr ${what})`,
    );
    this.host.emit(`store i32 ${first}, ptr ${next}`);
    this.host.emit(`br label %${head}`);
    this.host.startBlock(head);
    const reads = members.map(() => this.host.label());
    const at = this.host.temp();
    this.host.emit(`${at} = load i32, ptr ${next}`);
    this.host.emit(
      `switch i32 ${at}, label %${failed} [ ${reads.map((l, i) => `i32 ${i}, label %${l}`).join(" ")} i32 ${members.length}, label %${passed} ]`,
    );
    for (let i: usize = 0; i < members.length; i++) {
      const m = members[i]!;
      this.host.startBlock(reads[i]!);
      const [ok, v] = this.jsonRead(r, m);
      const [won, again, kept] = [
        this.host.label(),
        this.host.temp(),
        this.host.temp(),
      ];
      const [keep, drop] = [this.host.label(), this.host.label()];
      this.host.emit(`br i1 ${ok}, label %${won}, label %${lost}`);
      this.host.startBlock(won);
      this.host.emit(
        `${again} = call i32 @fsh_rt_json_won(ptr ${r}, ptr ${state}, ptr ${of})`,
      );
      this.host.emit(`${kept} = icmp slt i32 ${again}, 0`);
      this.host.emit(`br i1 ${kept}, label %${keep}, label %${drop}`);
      this.host.startBlock(drop);
      this.dropRead(v, m);
      this.host.emit(`store i32 ${again}, ptr ${next}`);
      this.host.emit(`br label %${head}`);
      this.host.startBlock(keep);
      const lowered = this.host.tables.typing.lower(m);
      const line = `store ${held} ${this.host.convert(v, lowered, low)}, ptr ${result}`;
      this.host.emit(line);
      this.host.emit(`br label %${done}`);
    }
    // A value a dry run passed over stands as a union holding no member, which dropping leaves
    // alone, or as an empty value where refinements of one base are laid out as that base.
    this.host.startBlock(passed);
    this.host.emit(`store ${held} zeroinitializer, ptr ${result}`);
    if (this.host.kindOf(low) === "union")
      this.host.emit(`store i32 -1, ptr ${result}`);
    this.host.emit(`br label %${done}`);
    this.host.startBlock(lost);
    const another = this.host.temp();
    this.host.emit(
      `${another} = call i32 @fsh_rt_json_lost(ptr ${r}, ptr ${state}, ptr ${of}, ptr ${what})`,
    );
    this.host.emit(`store i32 ${another}, ptr ${next}`);
    this.host.emit(`br label %${head}`);
    this.host.startBlock(failed);
    this.host.emit("ret i1 false");
    this.host.startBlock(done);
    const v = this.host.temp();
    this.host.emit(`${v} = load ${held}, ptr ${result}`);
    return v;
  }

  // A data enum's member, tagged as serde writes it: a bare name, or an object of one key, the
  // name, holding its value or an array of its values.
  readVariant(this: Mut<this>, r: string, t: UnionType | VariantType): string {
    const variants =
      this.host.tables.typing.kindOf(t) === "union"
        ? membersRead(this.host.tables.typing, t as UnionType).map(
            (m) => m as VariantType,
          )
        : [t as VariantType];
    const low = this.host.tables.typing.lower(t);
    const held = this.host.llvm(low);
    const result = this.host.alloca(held);
    const [named, keyed, done] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    const names = variants
      .map((v) => this.host.tables.typing.rec(v).member)
      .join(", ");
    const mark = this.host.alloca("[3 x i64]");
    this.host.emit(`call void @fsh_rt_json_save(ptr ${r}, ptr ${mark})`);
    const [c, quoted] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${c} = call i32 @fsh_rt_json_peek(ptr ${r})`);
    this.host.emit(`${quoted} = icmp eq i32 ${c}, 34`);
    this.host.emit(`br i1 ${quoted}, label %${named}, label %${keyed}`);
    // Pick the member a name says, or fail naming the ones there are.
    const pick = (
      cg: Mut<H>,
      name: string,
      units: boolean,
      then: (cg: Mut<H>, v: VariantType) => void,
    ) => {
      for (const v of variants.filter(
        (v) => (cg.tables.typing.rec(v).fields.length === 0) === units,
      )) {
        const [found, same, yes, no] = [
          cg.temp(),
          cg.temp(),
          cg.label(),
          cg.label(),
        ];
        const line = `${found} = call i32 @fsh_rt_json_same(ptr ${name}, ptr ${cg.cString(cg.tables.typing.rec(v).member)}, i64 ${new TextEncoder().encode(cg.tables.typing.rec(v).member).length})`;
        cg.emit(line);
        cg.emit(`${same} = icmp ne i32 ${found}, 0`);
        cg.emit(`br i1 ${same}, label %${yes}, label %${no}`);
        cg.startBlock(yes);
        cg.emit(`call void @fsh_rt_str_release(ptr ${name})`);
        then(cg, v);
        cg.emit(`br label %${done}`);
        cg.startBlock(no);
      }
      cg.emit(`call void @fsh_rt_str_release(ptr ${name})`);
      cg.emit(`call void @fsh_rt_json_restore(ptr ${r}, ptr ${mark})`);
      new Rendering(cg).jsonExpected(r, `one of ${names}`, (_cg: Mut<H>) => {});
      cg.emit(`br label %${done}`);
    };
    this.host.startBlock(named);
    const name = this.readParts(r, "string");
    pick(this.host, name, true, (cg, v) => {
      const member = cg.tables.typing.lower(v);
      const line2 = `store ${held} ${cg.convert("zeroinitializer", member, low)}, ptr ${result}`;
      cg.emit(line2);
    });
    this.host.startBlock(keyed);
    const opened = this.host.temp();
    const line3 = `${opened} = call i32 @fsh_rt_json_open(ptr ${r}, i32 123, ptr ${this.host.cString(`one of ${names}`)})`;
    this.host.emit(line3);
    this.jsonGuard(opened, "i32", (_cg: Mut<H>) => {});
    const [more, one] = [this.host.temp(), this.host.temp()];
    this.host.emit(
      `${more} = call i32 @fsh_rt_json_more(ptr ${r}, i32 125, i32 1)`,
    );
    this.host.emit(`${one} = icmp sgt i32 ${more}, 0`);
    this.jsonGuard(one, "i1", (cg) => {
      cg.emit(`call void @fsh_rt_json_restore(ptr ${r}, ptr ${mark})`);
      const ignored = cg.temp();
      const line4 = `${ignored} = call i32 @fsh_rt_json_expected(ptr ${r}, ptr ${cg.cString(`one of ${names}`)})`;
      cg.emit(line4);
    });
    const [keySlot, gotKey, key] = [
      this.host.alloca("ptr"),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(
      `${gotKey} = call i32 @fsh_rt_json_key(ptr ${r}, ptr ${keySlot})`,
    );
    this.jsonGuard(gotKey, "i32", (_cg: Mut<H>) => {});
    this.host.emit(`${key} = load ptr, ptr ${keySlot}`);
    const path = this.host.temp();
    this.host.emit(
      `${path} = call i64 @fsh_rt_json_field_path(ptr ${r}, ptr ${key})`,
    );
    pick(this.host, key, false, (cg, v) => {
      const member = cg.tables.typing.lower(v);
      const written = cg.tables.typing.fieldsAsWritten(v);
      let payload: string;
      if (written.length === 1) {
        const only = written[0]!.type;
        const read = jsonReadAs(cg.tables.typing, only);
        payload = new Rendering(cg).readParts(r, read);
      } else {
        const tupleType2 = cg.tables.typing.tupleType(
          written.map((f) => f.type),
        );
        payload = new Rendering(cg).readTuple(r, tupleType2);
      }
      const made =
        written.length === 1
          ? (() => {
              const one = cg.temp();
              const lower2 = cg.tables.typing.lower(written[0]!.type);
              const line5 = `${one} = insertvalue ${cg.llvm(member)} undef, ${cg.llvm(lower2)} ${payload}, ${cg.tables.typing.fieldSlot(member as VariantType, 0)}`;
              cg.emit(line5);
              return one;
            })()
          : written.reduce((agg, f, i) => {
              const [part, next] = [cg.temp(), cg.temp()];
              const tuple = cg.tables.typing.tupleType(
                written.map((f) => f.type),
              );
              const laid = cg.tables.typing.lower(tuple);
              cg.emit(
                `${part} = extractvalue ${cg.llvm(laid)} ${payload}, ${cg.tables.typing.fieldPath(laid as ObjectType, String(i)).join(", ")}`,
              );
              const lower3 = cg.tables.typing.lower(f.type);
              const line6 = `${next} = insertvalue ${cg.llvm(member)} ${agg}, ${cg.llvm(lower3)} ${part}, ${cg.tables.typing.fieldSlot(member as VariantType, i as usize)}`;
              cg.emit(line6);
              return next;
            }, "undef");
      const [closing, closed] = [cg.temp(), cg.temp()];
      cg.emit(
        `${closing} = call i32 @fsh_rt_json_more(ptr ${r}, i32 125, i32 0)`,
      );
      cg.emit(`${closed} = icmp eq i32 ${closing}, 0`);
      new Rendering(cg).jsonGuard(closed, "i1", (cg) => {
        cg.dispose(made, member);
        const ignored = cg.temp();
        const line7 = `${ignored} = call i32 @fsh_rt_json_expected(ptr ${r}, ptr ${cg.cString("an object of one key")})`;
        cg.emit(line7);
      });
      cg.emit(`call void @fsh_rt_json_back(ptr ${r}, i64 ${path})`);
      const line8 = `store ${held} ${cg.convert(made, member, low)}, ptr ${result}`;
      cg.emit(line8);
    });
    this.host.startBlock(done);
    const v = this.host.temp();
    this.host.emit(`${v} = load ${held}, ptr ${result}`);
    return v;
  }

  // An i1 telling whether a string is one a Map's key type takes, or undefined where any is.
  keyHolds(this: Mut<this>, key: string, type: Type): string | undefined {
    const r = this.host.recOf(type);
    if (r === undefined) return undefined;
    if (r.kind === "param" && r.concrete !== undefined)
      return this.keyHolds(key, r.concrete);
    if (r.kind === "brand")
      return r.refine === undefined
        ? this.keyHolds(key, r.base)
        : this.refinementHolds(key, "string", r.refine);
    if (r.kind === "literal") {
      const [found, same] = [this.host.temp(), this.host.temp()];
      const text =
        typeof r.value === "string" ? `${r.value}` : literalText(r.value);
      const line = `${found} = call i32 @fsh_rt_json_same(ptr ${key}, ptr ${this.host.cString(text)}, i64 ${new TextEncoder().encode(text).length})`;
      this.host.emit(line);
      this.host.emit(`${same} = icmp ne i32 ${found}, 0`);
      return same;
    }
    if (r.kind !== "union") return undefined;
    let holds: string | undefined = undefined;
    const members = this.host.tables.typing.membersAsWritten(type as UnionType);
    for (const m of members) {
      const one = this.keyHolds(key, m);
      if (one === undefined) return undefined;
      if (holds === undefined) holds = one;
      else {
        const either = this.host.temp();
        this.host.emit(`${either} = or i1 ${holds}, ${one}`);
        holds = either;
      }
    }
    return holds;
  }

  // A string-keyed Map's entries, each key's last value kept.
  readEntries(this: Mut<this>, r: string, t: MapType): string {
    const low = this.host.tables.typing.lower(t) as MapType;
    const map = this.cells().mapNew(low, undefined);
    const undo = (cg: Mut<H>) => cg.dispose(map, low);
    const opened = this.host.temp();
    const line = `${opened} = call i32 @fsh_rt_json_open(ptr ${r}, i32 123, ptr ${this.host.cString("object")})`;
    this.host.emit(line);
    this.jsonGuard(opened, "i32", undo);
    const first = this.host.alloca("i32");
    this.host.emit(`store i32 1, ptr ${first}`);
    const [head, entry, done] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br label %${head}`);
    this.host.startBlock(head);
    const [isFirst, more, failed, ended] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${isFirst} = load i32, ptr ${first}`);
    this.host.emit(`store i32 0, ptr ${first}`);
    this.host.emit(
      `${more} = call i32 @fsh_rt_json_more(ptr ${r}, i32 125, i32 ${isFirst})`,
    );
    this.host.emit(`${failed} = icmp sge i32 ${more}, 0`);
    this.jsonGuard(failed, "i1", undo);
    this.host.emit(`${ended} = icmp eq i32 ${more}, 0`);
    this.host.emit(`br i1 ${ended}, label %${done}, label %${entry}`);
    this.host.startBlock(entry);
    const [keySlot, gotKey, key, mark] = [
      this.host.alloca("ptr"),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(
      `${gotKey} = call i32 @fsh_rt_json_key(ptr ${r}, ptr ${keySlot})`,
    );
    this.jsonGuard(gotKey, "i32", undo);
    this.host.emit(`${key} = load ptr, ptr ${keySlot}`);
    this.host.emit(
      `${mark} = call i64 @fsh_rt_json_field_path(ptr ${r}, ptr ${key})`,
    );
    const keys = this.host.tables.typing.rec(t).key;
    const right = this.keyHolds(key, keys);
    if (right !== undefined) {
      const what = keyWants(this.host.tables.typing, keys);
      this.jsonGuard(right, "i1", (cg) => {
        cg.emit(`call void @fsh_rt_str_release(ptr ${key})`);
        const [ignored, text] = [cg.temp(), cg.cString(what)];
        cg.emit(
          `${ignored} = call i32 @fsh_rt_json_expected(ptr ${r}, ptr ${text})`,
        );
        undo(cg);
      });
    }
    const [ok, v] = this.jsonRead(r, this.host.tables.typing.rec(t).value);
    this.jsonGuard(ok, "i1", (cg) => {
      cg.emit(`call void @fsh_rt_str_release(ptr ${key})`);
      undo(cg);
    });
    this.host.emit(`call void @fsh_rt_json_back(ptr ${r}, i64 ${mark})`);
    this.cells().inserted(low, map, key, v);
    this.host.emit(`br label %${head}`);
    this.host.startBlock(done);
    return map;
  }

  // A string-keyed Map's live entries, in the order they went in, as an object's fields.
  jsonEntries(
    this: Mut<this>,
    w: string,
    map: string,
    t: MapType,
    written: Type,
  ): void {
    const entry = this.host.entryType(t);
    this.glueCode().jsonRaw(w, "{");
    const order = this.cells().dictOrder(t, map);
    const [counter, wrote] = [this.host.alloca("i64"), this.host.alloca("i1")];
    this.host.emit(`store i64 0, ptr ${counter}`);
    this.host.emit(`store i1 false, ptr ${wrote}`);
    const [test, live, loop, comma, item, next, end] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br label %${test}`);
    this.host.startBlock(test);
    const [i, used, more] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${i} = load i64, ptr ${counter}`);
    this.host.emit(`${used} = call i64 @fsh_rt_map_used(ptr ${map})`);
    this.host.emit(`${more} = icmp slt i64 ${i}, ${used}`);
    this.host.emit(`br i1 ${more}, label %${live}, label %${end}`);
    this.host.startBlock(live);
    const [at, state, alive] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    const entryPtr = this.cells().entryAt(map, order, i);
    this.host.emit(`${at} = ${entryPtr}`);
    this.host.emit(`${state} = load i64, ptr ${at}`);
    this.host.emit(`${alive} = icmp eq i64 ${state}, 1`);
    this.host.emit(`br i1 ${alive}, label %${loop}, label %${next}`);
    this.host.startBlock(loop);
    const after = this.host.temp();
    this.host.emit(`${after} = load i1, ptr ${wrote}`);
    this.host.emit(`br i1 ${after}, label %${comma}, label %${item}`);
    this.host.startBlock(comma);
    this.glueCode().jsonRaw(w, ",");
    this.host.emit(`br label %${item}`);
    this.host.startBlock(item);
    this.host.emit(`store i1 true, ptr ${wrote}`);
    const [keyAt, key, valueAt, x] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(
      `${keyAt} = getelementptr ${entry}, ptr ${at}, i64 0, i32 3`,
    );
    this.host.emit(`${key} = load ptr, ptr ${keyAt}`);
    this.host.emit(`call void @fsh_rt_json_string(ptr ${w}, ptr ${key})`);
    this.glueCode().jsonRaw(w, ":");
    this.host.emit(
      `${valueAt} = getelementptr ${entry}, ptr ${at}, i64 0, i32 4`,
    );
    const lower2 = this.host.tables.typing.lower(
      this.host.tables.typing.rec(t).value,
    );
    const line = `${x} = load ${this.host.llvm(lower2)}, ptr ${valueAt}`;
    this.host.emit(line);
    this.glueCode().jsonWrite(w, x, written);
    this.host.emit(`br label %${next}`);
    this.host.startBlock(next);
    const step = this.host.temp();
    this.host.emit(`${step} = add i64 ${i}, 1`);
    this.host.emit(`store i64 ${step}, ptr ${counter}`);
    this.host.emit(`br label %${test}`);
    this.host.startBlock(end);
    if (order !== undefined && order !== "")
      this.host.emit(`call void @fsh_rt_free(ptr ${order})`);
    this.glueCode().jsonRaw(w, "}");
  }

  // A union's value, written as the member its tag says it holds.
  jsonMember(
    this: Mut<this>,
    w: string,
    v: string,
    t: UnionType,
    written: Ref<Type[]>,
  ): void {
    const niche = nullPointerMember(this.host.tables.typing, t) !== undefined;
    const tag = new Conversions(this.host).unionTag(v, t);
    const done = this.host.label();
    const cases = this.host.tables.typing
      .rec(t)
      .members.map(() => this.host.label());
    this.host.emit(
      `switch i32 ${tag}, label %${done} [ ${cases.map((c, i) => `i32 ${i}, label %${c}`).join(" ")} ]`,
    );
    let iAt: usize = 0;
    const members2 = this.host.tables.typing.rec(t).members;
    for (const m of members2) {
      const i = iAt;
      iAt++;
      this.host.startBlock(cases[i as usize]!);
      const member = this.host.tables.typing.lower(m);
      if (
        typeof member === "string" &&
        (member === "null" || member === "never")
      )
        this.glueCode().jsonRaw(w, "null");
      else if (this.host.kindOf(member) === "literal")
        this.glueCode().jsonScalar(w, "", member);
      else if (this.host.tables.typing.unboxed(m) !== m) {
        const x = this.host.convert(v, t, this.host.tables.typing.unboxed(m));
        this.glueCode().jsonWrite(w, x, written[i as usize]!);
      } else if (niche) {
        this.glueCode().jsonWrite(w, v, written[i as usize]!);
      } else {
        const slot = this.host.alloca(this.host.llvm(t));
        this.host.emit(`store ${this.host.llvm(t)} ${v}, ptr ${slot}`);
        const [at, x] = [this.host.temp(), this.host.temp()];
        this.host.emit(
          `${at} = getelementptr ${this.host.llvm(t)}, ptr ${slot}, i32 0, i32 1`,
        );
        this.host.emit(
          `${x} = load ${this.host.llvm(member)}, ptr ${at}, align 8`,
        );
        this.glueCode().jsonWrite(w, x, written[i as usize]!);
      }
      this.host.emit(`br label %${done}`);
    }
    this.host.startBlock(done);
  }
}

// Whether an offset is in std: its prelude, or one of its modules a program imported.
function inStd(
  src: string,
  file: string,
  sources: Ref<Source[]>,
  offset: usize,
): boolean {
  return (
    offset >= STD_BASE ||
    BUILT_IN.test(sourceOf(src, file, offset, sources).file)
  );
}

// The type JSON is read as for a `type`: as written where reading it checks a refinement, or tells an
// optional field from one that may be null, though the value is laid out lowered, and otherwise lowered.
export function jsonReadAs(typing: Mut<Typing>, type: Type): Type {
  return readsAsWritten(typing, type, new TypeSet<Type>())
    ? type
    : typing.lower(type);
}

// Whether reading `t` checks a refinement or an optional field: one it is, or one a value of it
// holds. A class's own fields are read as written however it is reached.
function readsAsWritten(
  typing: Ref<Typing>,
  t: Type,
  seen: Mut<TypeSet<Type>>,
): boolean {
  if (typeof t === "string" || seen.has(t)) return false;
  seen.add(t);
  const r = typing.rec(t);
  let parts: Type[] = [];
  if (r.kind === "brand") {
    if (r.refine !== undefined) return true;
    parts = [r.base];
  } else if (r.kind === "param") {
    if (r.concrete !== undefined) parts = [r.concrete];
  } else if (r.kind === "recursive") parts = [r.of];
  else if (r.kind === "array" || r.kind === "fixed") parts = [r.element];
  else if (r.kind === "map") parts = [r.key, r.value];
  else if (r.kind === "union") parts = typing.membersAsWritten(t as UnionType);
  else if (r.kind === "variant")
    parts = typing.fieldsAsWritten(t as VariantType).map((f) => f.type);
  else if (r.kind === "class")
    parts = r.generic !== undefined ? r.generic.args.slice() : [];
  else if (r.kind === "object" && r.match !== true) {
    if (r.version !== undefined || r.strict === true) return true;
    const fields = typing.fieldsAsWritten(t as ObjectType);
    if (fields.some((f) => f.optional !== undefined)) return true;
    parts = fields.map((f) => f.type);
  }
  return parts.some((p) => readsAsWritten(typing, p, seen));
}

// A union's members in the order JSON tries them, the one its lowered type's members have, so a
// refinement changes only which values a member takes.
export function membersRead(typing: Mut<Typing>, t: UnionType): Type[] {
  const members = typing.membersAsWritten(t);
  const low = typing.lower(t);
  const into =
    typing.kindOf(low) === "union"
      ? typing
          .rec(low as UnionType)
          .members.map((m) => typing.lower(typing.unboxed(m)))
      : [low];
  const placed = members.map((m) => {
    const as = typing.lower(m);
    const at = into.indexOf(as);
    return at < 0 && typing.kindOf(as) === "literal"
      ? into.indexOf(typing.baseOf(as as LiteralType))
      : at;
  });
  let out: Type[] = [];
  for (let k: i64 = -1; k < (into.length as i64); k++)
    for (const [i, m] of members.entries())
      if (placed[i as usize]! === k) out.push(m);
  // A Date is read from a JSON string, so try it before plain `string` in a union like
  // `Date | string`; otherwise `string` would match every ISO 8601 string first.
  if (out.some((m) => typing.lower(m) === "string")) {
    let dates: Type[] = [];
    let rest: Type[] = [];
    for (const m of out) {
      const lm = typing.lower(m);
      const r = typing.recOf(lm);
      if (r !== undefined && r.kind === "class" && r.date === true)
        dates.push(m);
      else rest.push(m);
    }
    if (dates.length > 0) {
      const pos = rest.findIndex((m) => typing.lower(m) === "string");
      out = [...rest.slice(0, pos as i64), ...dates, ...rest.slice(pos as i64)];
    }
  }
  return out;
}

// What a Map's key must be, as an error names it.
export function keyWants(typing: Ref<Typing>, key: Type): string {
  const r = typing.recOf(key);
  if (r?.kind === "brand" && r.refine !== undefined)
    return `a key that is ${refinementWants(r.refine, r.base)}`;
  if (r?.kind === "brand") return keyWants(typing, r.base);
  if (r?.kind === "param" && r.concrete !== undefined)
    return keyWants(typing, r.concrete);
  return `a key that is ${typing.show(key)}`;
}
