import assert from "std:assert";
import {
  compile as compileRegex,
  parsePattern,
  type RegexSyntaxError,
} from "./regex.fsh";
import { CompileError } from "./diag.fsh";
import { memberOf } from "./comptime.fsh";
import type { Expr } from "./parser.fsh";
import { ARRAY } from "./layout.fsh";
import { nullPointerMember } from "./sizes.fsh";
import { made } from "./match.fsh";
import {
  ANY_REGEX,
  isLock,
  type ClosureType,
  type ArrayType,
  type MapType,
  isFloat,
  isInteger,
  type ObjectType,
  type RegexType,
  type UnionType,
  type Type,
} from "./typing.fsh";
import { partOf } from "./places.fsh";
import { type Value } from "./compilation.fsh";
import { regexStringType } from "./context.fsh";
import {
  type CodegenHost,
  Hooks,
  escaped,
  exprKey,
  floatConstant,
  plain,
} from "./emit.fsh";
import { Transfers } from "./transfers.fsh";
import { Futures } from "./futures.fsh";
import { Arrays } from "./arrays.fsh";
import { Cells } from "./cells.fsh";

// Values known while compiling: baked constants, regexes and their matches, and big integer
// constants.
export class Constants<H extends CodegenHost> {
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

  arrays(this: Mut<this>): Arrays<H> {
    return new Arrays(this.host);
  }

  cells(this: Mut<this>): Cells<H> {
    return new Cells(this.host);
  }

  // A number's, boolean's, string's or empty value's constant, or undefined for any other value. One
  // that isn't of `type` stops the build: written anyway, a number would be read as a pointer.
  private scalar(
    this: Mut<this>,
    v: Ref<Value>,
    type: Type,
  ): string | undefined {
    const kind = this.host.recOf(type)?.kind;
    // A literal type, or the empty value, takes no space.
    if (kind === "literal") return "zeroinitializer";
    const fits =
      v === null
        ? type !== "string" &&
          type !== "boolean" &&
          type !== "bigint" &&
          !isInteger(type) &&
          !isFloat(type) &&
          kind !== "array" &&
          kind !== "map"
        : typeof v === "string"
          ? type === "string" || kind === "pattern"
          : typeof v === "boolean"
            ? type === "boolean"
            : typeof v === "number"
              ? isFloat(type)
              : typeof v === "bigint"
                ? type === "bigint" || isInteger(type)
                : true;
    assert(
      fits,
      `internal error: a comptime value isn't the '${this.host.tables.typing.keyOf(type)}' it is written as`,
    );
    if (v === null) return "zeroinitializer";
    if (typeof v === "string") return this.host.text(v);
    if (typeof v === "boolean") return String(v);
    if (typeof v === "number") return floatConstant(v, type as "f32" | "f64");
    if (typeof v === "bigint")
      return type === "bigint" ? this.bigConstant(v) : String(v);
    return undefined;
  }

  // A value computed while compiling, built as a value of its type: scalars and strings as
  // constants, aggregates assembled from their baked parts.
  bake(this: Mut<this>, tagged: Ref<Value>, type: Type): string {
    const r = this.host.recOf(type);
    // A regex comptime made is its flags and pattern, as the interpreter holds it.
    if (r?.kind === "regex") {
      const raw = plain(tagged);
      const held = typeof raw === "string" ? raw.slice(0) : "";
      const slash = held.indexOf("/");
      const [flags, pattern] = [held.slice(0, slash), held.slice(slash + 1)];
      try {
        const part2 = parsePattern(
          pattern,
          flags,
          this.host.tables.regex,
        ).captures;
        const regexType2 = this.host.tables.typing.regexType(
          pattern,
          flags,
          part2,
        );
        return this.regex(regexType2);
      } catch (err) {
        this.host.deferred(
          new CompileError("E0508", (err as RegexSyntaxError).message, 0, 0),
        );
        return "undef";
      }
    }
    if (r?.kind === "union") {
      const member = memberOf(
        this.host.tables.typing,
        tagged,
        type as UnionType,
      );
      const held = this.host.tables.typing.unboxed(member);
      const bake2 = this.bake(plain(tagged), held);
      return this.host.convert(bake2, held, type);
    }
    const v = plain(tagged);
    const scalar = this.scalar(v, type);
    if (scalar !== undefined) return scalar;
    if (
      typeof v === "object" &&
      v.kind === "pointer" &&
      r?.kind === "pointer" &&
      v.at.length === 1 &&
      v.at[0]!.to === undefined &&
      v.at[0]!.index === 0n
    )
      return "null";
    // An Atomic is its value; an atomic boolean a byte. A lock is its word, free, then its value.
    if (
      typeof v === "object" &&
      v.kind === "interior" &&
      r?.kind === "interior"
    ) {
      if (isLock(r)) {
        const made = this.host.temp();
        const line = `${made} = insertvalue ${this.host.llvm(type)} zeroinitializer, ${this.host.llvm(r.of)} ${this.bake(v.value, r.of)}, 1`;
        this.host.emit(line);
        return made;
      }
      return this.host.llvm(type) === "i8"
        ? v.value === true
          ? "1"
          : "0"
        : this.bake(v.value, r.of);
    }
    // A table is built at start-up, each entry inserted in the order comptime made it.
    if (typeof v === "object" && v.kind === "map" && r?.kind === "map") {
      const made = this.cells().emptyMap(type as MapType);
      for (const [k, x] of v.entries.values()) {
        const bake3 = this.bake(k, r.key);
        const chosen = r.set ? undefined : this.bake(x, r.value);
        this.cells().inserted(type as MapType, made, bake3, chosen);
      }
      return made;
    }
    if (typeof v === "object" && v.kind === "array" && r?.kind === "array") {
      const arrType = type as ArrayType;
      const half = this.arrays().isHalf(arrType);
      const n = String(v.items.length);
      if (!half && r.element === "u8") {
        if (v.items.length === 0) return "zeroinitializer";
        const table = this.byteTable(v.items);
        return `{ ptr ${table}, i64 ${n}, i64 -1 }`;
      }
      const [data, t] = [this.host.temp(), this.arrays().storageType(arrType)];
      const line2 = `${data} = call ptr @fsh_rt_array_alloc(i64 ${this.arrays().storageBytes(arrType, n)})`;
      this.host.emit(line2);
      // Numbers are copied from constant data, so a large table is one copy, not a store each.
      if (
        !half &&
        v.items.length > 0 &&
        (isInteger(r.element) || isFloat(r.element))
      ) {
        const element = r.element;
        let items: string[] = [];
        for (const x of v.items)
          items.push(`${t} ${this.scalar(plain(x), element)!}`);
        const contents = `[${n} x ${t}] [${items.join(", ")}]`;
        const table = `@.table.${this.host.stableId("table", contents, contents)}`;
        if (!this.host.emittedTables.has(table))
          this.host.globals.push(
            `${table} = private unnamed_addr constant ${contents}`,
          );
        this.host.emittedTables.add(table);
        this.host.intrinsics.add(
          "declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)",
        );
        const line3 = `call void @llvm.memcpy.p0.p0.i64(ptr ${data}, ptr ${table}, i64 ${this.arrays().bytes(element, n)}, i1 false)`;
        this.host.emit(line3);
        return this.arrays().built(data, n, n);
      }
      let iAt: usize = 0;
      for (const item of v.items) {
        const i = iAt;
        iAt++;
        const at = this.host.temp();
        this.host.emit(`${at} = getelementptr ${t}, ptr ${data}, i64 ${i}`);
        const baked = this.bake(item, r.element);
        if (half) this.arrays().storeHalf(baked, at);
        else this.host.emit(`store ${t} ${baked}, ptr ${at}`);
      }
      return this.arrays().built(data, n, n);
    }
    if (typeof v === "object" && v.kind === "array" && r?.kind === "fixed") {
      let made = "zeroinitializer";
      let slot: usize = 0;
      for (const item of v.items) {
        const next = this.host.temp();
        const baked = this.bake(item, r.element);
        this.host.emit(
          `${next} = insertvalue ${this.host.llvm(type)} ${made}, ${this.host.llvm(r.element)} ${baked}, ${slot}`,
        );
        made = next;
        slot++;
      }
      return made;
    }
    if (
      typeof v === "object" &&
      r !== undefined &&
      (r.kind === "object" || r.kind === "class" || r.kind === "variant")
    ) {
      let made = "zeroinitializer";
      if (r.kind === "class" && r.base !== undefined) {
        const next = this.host.temp();
        const line5 = `${next} = insertvalue ${this.host.llvm(type)} ${made}, ${this.host.llvm(r.base)} ${this.bake(v, r.base)}, 0`;
        this.host.emit(line5);
        made = next;
      }
      let i: usize = 0;
      for (const f of r.fields) {
        const next = this.host.temp();
        const baked = this.bake(
          v.kind === "variant"
            ? v.args[i]
            : v.kind === "record"
              ? v.fields.get(f.name)
              : undefined,
          f.type,
        );
        const line6 = `${next} = insertvalue ${this.host.llvm(type)} ${made}, ${this.host.llvm(f.type)} ${baked}, ${this.host.tables.typing.fieldSlot(type as Exclude<Type, string>, i)}`;
        this.host.emit(line6);
        made = next;
        i++;
      }
      return made;
    }
    assert(
      false,
      `internal error: no baked form for a comptime value of type ${this.host.tables.typing.keyOf(type)}`,
    );
    return "undef";
  }

  // A value computed while compiling as an LLVM constant, when every part of it is data: numbers,
  // booleans, strings, bigints, and arrays, objects and instances of them. An array's elements are a
  // private constant its buffer points at, so the value is never dropped. An Atomic outside an array
  // is its value, in the global the program changes. A Map or Set hashes with a seed each run picks,
  // and a union, regex or Lock is put together by instructions, so those give undefined and are
  // built before main instead.
  data(
    this: Mut<this>,
    tagged: Ref<Value>,
    type: Type,
    inArray = false,
  ): string | undefined {
    const r = this.host.recOf(type);
    if (
      r !== undefined &&
      (r.kind === "union" || r.kind === "regex" || r.kind === "map")
    )
      return undefined;
    const v = plain(tagged);
    const scalar = this.scalar(v, type);
    if (scalar !== undefined) return scalar;
    if (
      typeof v === "object" &&
      v.kind === "pointer" &&
      r?.kind === "pointer" &&
      v.at.length === 1 &&
      v.at[0]!.to === undefined &&
      v.at[0]!.index === 0n
    )
      return "null";
    if (
      typeof v === "object" &&
      v.kind === "interior" &&
      r?.kind === "interior"
    ) {
      if (inArray || isLock(r) || r.which === "Cell") return undefined;
      return this.host.llvm(type) === "i8"
        ? v.value === true
          ? "1"
          : "0"
        : this.data(v.value, r.of, inArray);
    }
    if (typeof v !== "object" || r === undefined) return undefined;
    if (
      v.kind === "array" &&
      (r.kind === "array" ||
        (r.kind === "fixed" && r.simd !== true && r.size === v.items.length))
    ) {
      if (r.kind === "array" && r.element === "u8") {
        if (v.items.length === 0) return "zeroinitializer";
        const table = this.byteTable(v.items);
        return `{ ptr ${table}, i64 ${v.items.length}, i64 -1 }`;
      }
      const t = this.host.llvm(r.element);
      let items: string[] = [];
      for (const item of v.items) {
        const d = this.data(item, r.element, true);
        if (d === undefined) return undefined;
        items.push(`${t} ${d}`);
      }
      if (items.length === 0) return "zeroinitializer";
      if (r.kind === "fixed") return `[${items.join(", ")}]`;
      const contents = `[${items.length} x ${t}] [${items.join(", ")}]`;
      const table = `@.data.${this.host.stableId("data", contents, contents)}`;
      if (!this.host.emittedTables.has(table))
        this.host.globals.push(
          `${table} = private unnamed_addr constant ${contents}`,
        );
      this.host.emittedTables.add(table);
      return `{ ptr ${table}, i64 ${items.length}, i64 ${items.length} }`;
    }
    if (r.kind !== "object" && r.kind !== "class" && r.kind !== "variant")
      return undefined;
    let parts: string[] = [];
    if (r.kind === "class" && r.base !== undefined) {
      const base = this.data(v, r.base, inArray);
      if (base === undefined) return undefined;
      parts.push(`${this.host.llvm(r.base)} ${base}`);
    }
    let i: usize = 0;
    for (const f of this.host.tables.typing.storedFields(
      type as Exclude<Type, string>,
    )) {
      const d =
        v.kind === "variant"
          ? this.data(v.args[i], f.type, inArray)
          : v.kind === "record"
            ? this.data(v.fields.get(f.name), f.type, inArray)
            : undefined;
      i++;
      if (d === undefined) return undefined;
      parts.push(`${this.host.llvm(f.type)} ${d}`);
    }
    return parts.length === 0 ? "zeroinitializer" : `{ ${parts.join(", ")} }`;
  }

  // A u8[]'s bytes as a read-only LLVM byte-string constant (`c"..."`), deduplicated across
  // top-level constants and comptime expressions.
  private byteTable(this: Mut<this>, items: Ref<Value[]>): string {
    let bytes: u8[] = [];
    for (const item of items) {
      const raw = plain(item);
      assert(
        typeof raw === "bigint",
        "internal error: a comptime u8[] element isn't an integer",
      );
      bytes.push(Number(raw.toString())! as u8);
    }
    const lit = escaped(bytes);
    const contents = `[${bytes.length} x i8] c"${lit}"`;
    const table = `@.data.${this.host.stableId("data", contents, contents)}`;
    if (!this.host.emittedTables.has(table))
      this.host.globals.push(
        `${table} = private unnamed_addr constant ${contents}`,
      );
    this.host.emittedTables.add(table);
    return table;
  }

  // A literal's string block: a count below zero, so it is never freed, its length, a pointer
  // to its bytes, no base, its UTF-16 length, and no breadcrumbs.
  // `re.exec(s)`: the runtime writes each group's start and end, and the match is built from
  // slices of s, with null for a group that took no part.
  regexExec(this: Mut<this>, e: Ref<Extract<Expr, { kind: "call" }>>): string {
    const object = partOf(e.callee);
    const regexT = this.host.tables.typing.lower(
      this.host.valueType(object),
    ) as RegexType;
    let option = this.host.typeAt(e) as UnionType | undefined;
    if (option === undefined) {
      const matched = this.host.tables.typing.matchType(regexT);
      option = this.host.tables.typing.unionType([
        matched,
        "null",
      ]) as UnionType;
    }
    const re = this.host.value(object, false);
    const operand = this.host.value(e.args[0]!, false);
    const from = e.args.length > 1 ? this.host.value(e.args[1]!, false) : "0";
    const result = this.execOf(regexT, option, re, operand, from);
    if (!this.host.typed(e))
      this.host.pending.push({ v: result, type: option });
    return result;
  }

  // Pointer to the 32-bit VM bytecode inside a `fsh_regex` object (after the 24-byte header).
  regexCode(this: Mut<this>, re: string): string {
    const code = this.host.temp();
    this.host.emit(`${code} = getelementptr i8, ptr ${re}, i64 24`);
    return code;
  }

  // Runtime `new RegExp(pattern, flags?)`: invokes the pure-Fish compiler helper, wraps its
  // source, flags, and bytecode in a refcounted `fsh_regex` object, and disposes the temporary.
  dynamicRegexNew(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    compiledT: ObjectType,
  ): string {
    const target = this.host.callOf(e)!;
    const args = this.transfers().delivered((cg) => {
      let tr = new Transfers(cg);
      return [`ptr ${tr.owned(e.args[0]!)}`, `ptr ${tr.owned(e.args[1]!)}`];
    });
    const compiled = this.transfers().invoke(
      target,
      undefined,
      args,
      exprKey(e),
    )!;
    const llvmT = this.host.llvm(compiledT);
    const [src, flg, codeArr, codePtr, codeLen, rx] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(
      `${src} = extractvalue ${llvmT} ${compiled}, ${this.host.tables.typing.fieldPath(compiledT, "source").join(", ")}`,
    );
    this.host.emit(
      `${flg} = extractvalue ${llvmT} ${compiled}, ${this.host.tables.typing.fieldPath(compiledT, "flags").join(", ")}`,
    );
    this.host.emit(
      `${codeArr} = extractvalue ${llvmT} ${compiled}, ${this.host.tables.typing.fieldPath(compiledT, "code").join(", ")}`,
    );
    this.host.emit(`${codePtr} = extractvalue ${ARRAY} ${codeArr}, 0`);
    this.host.emit(`${codeLen} = extractvalue ${ARRAY} ${codeArr}, 1`);
    this.host.emit(`call void @fsh_rt_str_retain(ptr ${src})`);
    this.host.emit(`call void @fsh_rt_str_retain(ptr ${flg})`);
    this.host.emit(
      `${rx} = call ptr @fsh_rt_regex_new(ptr ${src}, ptr ${flg}, ptr ${codePtr}, i64 ${codeLen})`,
    );
    this.host.dispose(compiled, compiledT);
    if (!this.host.typed(e))
      this.host.pending.push({ v: rx, type: ANY_REGEX });
    return rx;
  }

  // The first match of a regex in s from the code unit `from` on, or null.
  execOf(
    this: Mut<this>,
    regexT: RegexType,
    option: UnionType,
    re: string,
    s: string,
    from: string = "0",
  ): string {
    const match = this.host.tables.typing
      .rec(option)
      .members.find((m) => m !== "null") as ObjectType;
    const isAny = this.host.tables.typing.rec(regexT).any === true;
    const code = this.regexCode(re);
    let out: string;
    let dynamicGroups = "";
    if (isAny) {
      const [g32, g64, bytes] = [
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      this.host.emit(`${g32} = load i32, ptr ${code}`);
      this.host.emit(`${g64} = zext i32 ${g32} to i64`);
      this.host.emit(`${bytes} = mul i64 ${g64}, 16`);
      out = this.host.temp();
      this.host.emit(`${out} = call ptr @fsh_rt_alloc(i64 ${bytes})`);
      dynamicGroups = g32;
    } else {
      const groups = this.host.tables.typing.rec(regexT).captures.length + 1;
      out = this.host.alloca(`[${groups * 2} x i64]`);
    }
    const [found, yes] = [this.host.temp(), this.host.temp()];
    this.host.emit(
      from === "0"
        ? `${found} = call i32 @fsh_rt_regex_match(ptr ${code}, ptr ${s}, ptr ${out})`
        : `${found} = call i32 @fsh_rt_regex_match_at(ptr ${code}, ptr ${s}, i64 ${from}, ptr ${out})`,
    );
    this.host.emit(`${yes} = icmp ne i32 ${found}, 0`);
    const [made, none, done] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br i1 ${yes}, label %${made}, label %${none}`);
    this.host.startBlock(made);
    const matchValue2 = this.matchValue(
      regexT,
      match,
      s,
      out,
      "string",
      dynamicGroups,
    );
    if (isAny) this.host.emit(`call void @fsh_rt_free(ptr ${out})`);
    const some = this.host.convert(matchValue2, match, option);
    const filled = this.host.block;
    this.host.emit(`br label %${done}`);
    this.host.startBlock(none);
    if (isAny) this.host.emit(`call void @fsh_rt_free(ptr ${out})`);
    const nothing = this.host.convert("zeroinitializer", "null", option);
    this.host.emit(`br label %${done}`);
    this.host.startBlock(done);
    const result = this.host.temp();
    this.host.emit(
      `${result} = phi ${this.host.llvm(option)} [ ${some}, %${filled} ], [ ${nothing}, %${none} ]`,
    );
    return result;
  }

  // A match built from the starts and ends the runtime wrote at `slots`: slices of s, with null
  // for a group that took no part. Its `indices` is built the same way with each part a
  // `[start, end]` pair.
  matchValue(
    this: Mut<this>,
    regexT: RegexType,
    match: ObjectType,
    s: string,
    slots: string,
    part: Type = "string",
    dynamicGroups: string = "",
  ): string {
    const at = (cg: Mut<H>, k: usize) => {
      const [p, v] = [cg.temp(), cg.temp()];
      cg.emit(`${p} = getelementptr i64, ptr ${slots}, i64 ${k}`);
      cg.emit(`${v} = load i64, ptr ${p}`);
      return v;
    };
    // A group's text, or its start and end as a pair.
    const piece = (cg: Mut<H>, i: usize, start: string) => {
      const end = at(cg, i * 2 + 1);
      if (part !== "string") {
        const [first, pair] = [cg.temp(), cg.temp()];
        const pairType = part as ObjectType;
        cg.emit(
          `${first} = insertvalue ${cg.llvm(part)} undef, i64 ${start}, ${cg.tables.typing.fieldPath(pairType, "0").join(", ")}`,
        );
        cg.emit(
          `${pair} = insertvalue ${cg.llvm(part)} ${first}, i64 ${end}, ${cg.tables.typing.fieldPath(pairType, "1").join(", ")}`,
        );
        return pair;
      }
      const v = cg.temp();
      cg.emit(
        `${v} = call ptr @fsh_rt_str_slice(ptr ${s}, i64 ${start}, i64 ${end}, i32 2)`,
      );
      return v;
    };
    // A group's part, or null when it took no part; one of a name's groups that took part.
    const capture = (cg: Mut<H>, indexes: usize[], type: Type) => {
      if (type === part) {
        const start = at(cg, indexes[0]! * 2);
        return piece(cg, indexes[0]!, start);
      }
      let result = cg.convert("zeroinitializer", "null", type);
      for (const i of indexes) {
        const start = at(cg, i * 2);
        const [took, yes, next, from] = [
          cg.temp(),
          cg.label(),
          cg.label(),
          cg.block,
        ];
        cg.emit(`${took} = icmp sge i64 ${start}, 0`);
        cg.emit(`br i1 ${took}, label %${yes}, label %${next}`);
        cg.startBlock(yes);
        const text = piece(cg, i, start);
        const some = cg.convert(text, part, type);
        const filled = cg.block;
        cg.emit(`br label %${next}`);
        cg.startBlock(next);
        const merged = cg.temp();
        cg.emit(
          `${merged} = phi ${cg.llvm(type)} [ ${result}, %${from} ], [ ${some}, %${filled} ]`,
        );
        result = merged;
      }
      return result;
    };
    let built = "undef";
    let iAt: usize = 0;
    const fields2 = this.host.tables.typing.rec(match).fields;
    for (const f of fields2) {
      const i = iAt;
      iAt++;
      let v: string;
      if (/^\d+$/.test(f.name))
        v = capture(this.host, [parseInt(f.name)! as usize], f.type);
      else if (f.name === "...") {
        const outArr = this.host.alloca(ARRAY);
        const elementType = this.host.tables.typing.rec(
          f.type as ArrayType,
        ).element;
        const element = this.host.recOf(elementType);
        const tagged =
          element?.kind === "union" &&
          nullPointerMember(this.host.tables.typing, elementType) === undefined;
        const tags =
          tagged && element !== undefined && element.kind === "union"
            ? [
                element.members.indexOf("null"),
                element.members.indexOf("string"),
              ]
            : [0, 0];
        this.host.emit(
          `call void @fsh_rt_regex_captures(ptr ${outArr}, ptr ${s}, ptr ${slots}, i32 ${dynamicGroups}, i32 ${tagged ? 1 : 0}, i32 ${tags[0]!}, i32 ${tags[1]!})`,
        );
        v = this.host.temp();
        this.host.emit(`${v} = load ${ARRAY}, ptr ${outArr}`);
      } else if (f.name === "index") v = at(this.host, 0);
      else if (f.name === "input") v = this.host.copied(s, "string");
      else if (f.name === "indices") {
        const pair = this.host.tables.typing.tupleType(["i64", "i64"]);
        v = this.matchValue(regexT, f.type as ObjectType, s, slots, pair);
      } else {
        const named = f.type as ObjectType;
        let inner = "undef";
        let jAt: usize = 0;
        const fields3 = this.host.tables.typing.rec(named).fields;
        for (const g of fields3) {
          const j = jAt;
          jAt++;
          let indexes: usize[] = [];
          const captures = this.host.tables.typing.rec(regexT).captures;
          for (let k: usize = 0; k < captures.length; k++)
            if (captures[k]!.name === g.name) indexes.push(k + 1);
          const next = this.host.temp();
          const line3 = `${next} = insertvalue ${this.host.llvm(named)} ${inner}, ${this.host.llvm(g.type)} ${capture(this.host, indexes, g.type)}, ${this.host.tables.typing.fieldSlot(named, j)}`;
          this.host.emit(line3);
          inner = next;
        }
        v = inner;
      }
      const next = this.host.temp();
      this.host.emit(
        `${next} = insertvalue ${this.host.llvm(match)} ${built}, ${this.host.llvm(f.type)} ${v}, ${this.host.tables.typing.fieldSlot(match, i)}`,
      );
      built = next;
    }
    return built;
  }

  // A string method given a regex: search, match, matchAll, split, replace and replaceAll.
  regexString(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    name: string,
  ): string {
    const callee: Ref<Expr> = e.callee;
    if (callee.kind !== "member") return "";
    const regexT = this.host.tables.typing.lower(
      this.host.valueType(e.args[0]!),
    ) as RegexType;
    const s = this.transfers().operand(callee.object, e.args, 0);
    const re = this.host.value(e.args[0]!, false);
    // A call used as a statement has no type of its own; what it makes, from this instance's
    // regex, is dropped at its end.
    const any = this.host.tables.typing.rec(regexT).any === true;
    // In an optional chain the call's type is the chain's Option, which what it makes becomes.
    const type = regexStringType(this.host.tables.typing, name, regexT, any);
    const recorded = this.host.typeAt(e);
    const call = (cg: Mut<H>, line: string) => {
      const v = cg.temp();
      cg.emit(`${v} = call ${line}`);
      return v;
    };
    let result: string;
    if (name === "search") {
      const code = this.regexCode(re);
      result = call(
        this.host,
        `i64 @fsh_rt_regex_search(ptr ${code}, ptr ${s})`,
      );
    } else if (name === "match" && any) {
      const code = this.regexCode(re);
      const out = this.host.alloca(ARRAY);
      const maybeStr = this.host.tables.typing.unionType(["string", "null"]);
      const arrType = this.host.tables.typing.arrayType(maybeStr);
      const elementType = this.host.tables.typing.rec(arrType).element;
      const element = this.host.recOf(elementType);
      const tagged =
        element?.kind === "union" &&
        nullPointerMember(this.host.tables.typing, elementType) === undefined;
      const tags =
        tagged && element !== undefined && element.kind === "union"
          ? [element.members.indexOf("null"), element.members.indexOf("string")]
          : [0, 0];
      const found = call(
        this.host,
        `i32 @fsh_rt_regex_match_any(ptr ${out}, ptr ${code}, ptr ${s}, i32 ${tagged ? 1 : 0}, i32 ${tags[0]!}, i32 ${tags[1]!})`,
      );
      const [yes, list] = [this.host.temp(), this.host.temp()];
      this.host.emit(`${yes} = icmp ne i32 ${found}, 0`);
      this.host.emit(`${list} = load ${ARRAY}, ptr ${out}`);
      const v = this.host.temp();
      const line2 = `${v} = select i1 ${yes}, ${this.host.llvm(type)} ${this.host.convert(list, arrType, type)}, ${this.host.llvm(type)} ${this.host.convert("zeroinitializer", "null", type)}`;
      this.host.emit(line2);
      result = v;
    } else if (
      name === "match" &&
      !this.host.tables.typing.rec(regexT).flags.includes("g")
    )
      result = this.execOf(regexT, type as UnionType, re, s);
    else if (name === "match") {
      const code = this.regexCode(re);
      const out = this.host.alloca(ARRAY);
      const found = call(
        this.host,
        `i32 @fsh_rt_regex_match_all(ptr ${out}, ptr ${code}, ptr ${s})`,
      );
      const [yes, list] = [this.host.temp(), this.host.temp()];
      this.host.emit(`${yes} = icmp ne i32 ${found}, 0`);
      this.host.emit(`${list} = load ${ARRAY}, ptr ${out}`);
      const v = this.host.temp();
      const arrayType2 = this.host.tables.typing.arrayType("string");
      const line2 = `${v} = select i1 ${yes}, ${this.host.llvm(type)} ${this.host.convert(list, arrayType2, type)}, ${this.host.llvm(type)} ${this.host.convert("zeroinitializer", "null", type)}`;
      this.host.emit(line2);
      result = v;
    } else if (name === "split") {
      const code = this.regexCode(re);
      const out = this.host.alloca(ARRAY);
      const elementType = this.host.tables.typing.rec(type as ArrayType).element;
      const element = this.host.recOf(elementType);
      const tagged =
        element?.kind === "union" &&
        nullPointerMember(this.host.tables.typing, elementType) === undefined;
      const tags =
        tagged && element !== undefined && element.kind === "union"
          ? [element.members.indexOf("null"), element.members.indexOf("string")]
          : [0, 0];
      const limit =
        e.args.length > 1 ? this.host.value(e.args[1]!, false) : "-1";
      this.host.emit(
        `call void @fsh_rt_regex_split(ptr ${out}, ptr ${code}, ptr ${s}, i64 ${limit}, i32 ${tagged ? 1 : 0}, i32 ${tags[0]!}, i32 ${tags[1]!})`,
      );
      result = this.host.temp();
      this.host.emit(`${result} = load ${ARRAY}, ptr ${out}`);
    } else result = this.regexLoop(e, name, regexT, re, s, type);
    if (recorded === undefined) {
      if (this.host.needsDrop(type))
        this.host.pending.push({ v: result, type });
      return result;
    }
    return recorded !== type
      ? this.host.convert(result, type, recorded)
      : result;
  }

  // matchAll and replace, which go through the matches one at a time: matchAll builds each
  // into an array, replace puts what replaces each, from a pattern or a function, between the
  // text around them.
  regexLoop(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    name: string,
    regexT: RegexType,
    re: string,
    s: string,
    type: Type,
  ): string {
    // A regex whose flags aren't known here says in its program whether it is global.
    const isAny = this.host.tables.typing.rec(regexT).any === true;
    const global =
      name === "matchAll" ||
      name === "replaceAll" ||
      this.host.tables.typing.rec(regexT).flags.includes("g")
        ? 1
        : isAny
          ? -1
          : 0;
    const called = e.args.length > 1 && e.args[1]!.kind === "arrow";
    const closure = called
      ? (this.host.typeAt(e.args[1]!) as ClosureType)
      : undefined;
    const env = called ? this.host.alloca(this.host.llvm(closure!)) : "";
    if (called) {
      const line = `store ${this.host.llvm(closure!)} ${this.transfers().owned(e.args[1]!)}, ptr ${env}`;
      this.host.emit(line);
    }
    const pattern =
      name.startsWith("replace") && !called
        ? this.host.value(e.args[1]!, false)
        : undefined;
    const code = this.regexCode(re);
    let dynamicGroups = "";
    if (isAny) {
      dynamicGroups = this.host.temp();
      this.host.emit(`${dynamicGroups} = load i32, ptr ${code}`);
    }
    const it = this.host.temp();
    this.host.emit(
      `${it} = call ptr @fsh_rt_regex_iter(ptr ${code}, ptr ${s}, i32 ${global})`,
    );
    const list = name === "matchAll" ? this.host.alloca(ARRAY) : undefined;
    if (list !== undefined && list !== "")
      this.host.emit(`store ${ARRAY} zeroinitializer, ptr ${list}`);
    const [head, body, done] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br label %${head}`);
    this.host.startBlock(head);
    const more = this.host.temp();
    this.host.emit(`${more} = call i32 @fsh_rt_regex_next(ptr ${it})`);
    const yes = this.host.temp();
    this.host.emit(`${yes} = icmp ne i32 ${more}, 0`);
    this.host.emit(`br i1 ${yes}, label %${body}, label %${done}`);
    this.host.startBlock(body);
    const slots = this.host.temp();
    this.host.emit(`${slots} = call ptr @fsh_rt_regex_slots(ptr ${it})`);
    if (list !== undefined && list !== "") {
      const matchValue2 = this.matchValue(
        regexT,
        this.host.tables.typing.rec(type as ArrayType).element as ObjectType,
        s,
        slots,
        "string",
        dynamicGroups,
      );
      this.arrays().appended(
        list,
        this.host.tables.typing.rec(type as ArrayType).element,
        matchValue2,
      );
    } else if (pattern !== undefined && pattern !== "")
      this.host.emit(
        `call void @fsh_rt_regex_put_pattern(ptr ${it}, ptr ${pattern})`,
      );
    else {
      const target = this.host.callOf(e.args[1]!)!;
      const match = this.host.tables.typing.matchType(regexT);
      const whole = this.matchValue(
        regexT,
        match,
        s,
        slots,
        "string",
        dynamicGroups,
      );
      const parts = this.host.tables.typing.elementsOf(match);
      const groups = this.host.tables.typing.field(match, "groups");
      const kept =
        groups !== undefined
          ? this.host.alloca(this.host.llvm(groups.type))
          : undefined;
      const passed = this.host.tables.typing
        .rec(closure!)
        .params.map((p, i) => {
          if ((i as usize) < parts.length) {
            const part = this.host.temp();
            this.host.emit(
              `${part} = extractvalue ${this.host.llvm(match)} ${whole}, ${this.host.tables.typing.fieldPath(match, String(i)).join(", ")}`,
            );
            const copied2 = this.host.copied(part, parts[i as usize]!);
            return `${this.host.llvm(p)} ${this.host.convert(copied2, parts[i as usize]!, p)}`;
          }
          if ((i as usize) === parts.length) {
            const index = this.host.temp();
            this.host.emit(
              `${index} = extractvalue ${this.host.llvm(match)} ${whole}, ${this.host.tables.typing.fieldPath(match, "index").join(", ")}`,
            );
            return `i64 ${index}`;
          }
          if ((i as usize) === parts.length + 1)
            return `ptr ${this.host.copied(s, "string")}`;
          const g = this.host.temp();
          this.host.emit(
            `${g} = extractvalue ${this.host.llvm(match)} ${whole}, ${this.host.tables.typing.fieldPath(match, "groups").join(", ")}`,
          );
          this.host.emit(
            `store ${this.host.llvm(groups!.type)} ${g}, ptr ${kept!}`,
          );
          return `ptr ${kept!}`;
        });
      // The match is read back from a slot in the landing pad: at -O0 a value carried in
      // registers into one may be lost.
      const stash = this.host.alloca(this.host.llvm(match));
      this.host.emit(`store ${this.host.llvm(match)} ${whole}, ptr ${stash}`);
      const slice2 = passed.slice(
        0,
        this.host.bodyAt(target).params.length as i64,
      );
      const part = new Hooks<H>(undefined, move (cg: Mut<H>) => {
        const held = cg.temp();
        cg.emit(`${held} = load ${cg.llvm(match)}, ptr ${stash}`);
        cg.dispose(held, match);
        cg.emit(`call void @fsh_rt_regex_close(ptr ${it})`);
        if (cg.needsDrop(closure!)) {
          const unstash2 = new Futures(cg).unstash(env, closure!);
          cg.dispose(unstash2, closure!);
        }
      });
      const gives = this.transfers().invoke(
        target,
        env,
        slice2,
        exprKey(e),
        part,
      )!;
      const text = this.host.convert(
        gives,
        this.host.tables.typing.rec(closure!).returns,
        "string",
      );
      this.host.emit(`call void @fsh_rt_regex_put(ptr ${it}, ptr ${text})`);
      this.host.dispose(text, "string");
      this.host.dispose(whole, match);
    }
    this.host.emit(`br label %${head}`);
    this.host.startBlock(done);
    if (called && this.host.needsDrop(closure!)) {
      const unstash3 = this.futures().unstash(env, closure!);
      this.host.dispose(unstash3, closure!);
    }
    if (list !== undefined && list !== "") {
      this.host.emit(`call void @fsh_rt_regex_close(ptr ${it})`);
      const v = this.host.temp();
      this.host.emit(`${v} = load ${ARRAY}, ptr ${list}`);
      return v;
    }
    const made = this.host.temp();
    this.host.emit(`${made} = call ptr @fsh_rt_regex_finish(ptr ${it})`);
    return made;
  }

  // A regex is a pointer to its compiled program, one constant per pattern and flags.
  regex(this: Mut<this>, t: RegexType): string {
    const key = `${this.host.tables.typing.rec(t).flags}/${this.host.tables.typing.rec(t).pattern}`;
    const made = this.host.regexes.get(key);
    if (made !== undefined && made !== "") return made;
    let program: u32[] = [];
    try {
      program = compileRegex(
        parsePattern(
          this.host.tables.typing.rec(t).pattern,
          this.host.tables.typing.rec(t).flags,
          this.host.tables.regex,
        ),
        this.host.tables.regex,
      );
    } catch (err) {
      this.host.deferred(
        new CompileError("E0508", (err as RegexSyntaxError).message, 0, 0),
      );
    }
    const rec = this.host.tables.typing.rec(t);
    const srcPtr = this.host.text(rec.source);
    const sortedFlags = [..."dgimsuvy"]
      .filter((f) => rec.flags.includes(f))
      .join("");
    const flagsPtr = this.host.text(sortedFlags);
    const name = `@.regex.${this.host.stableId("regex", key, key)}`;
    this.host.globals.push(
      `${name} = private unnamed_addr constant { i64, ptr, ptr, [${program.length} x i32] } { i64 -1, ptr ${srcPtr}, ptr ${flagsPtr}, [${program.length} x i32] [${program.map((w) => `i32 ${w | 0}`).join(", ")}] }`,
    );
    this.host.regexes.set(key, name);
    return name;
  }

  // A bigint known while compiling, as a constant the runtime never counts or frees.
  bigConstant(this: Mut<this>, value: bigint): string {
    const key = String(value);
    const made = this.host.bigConstants.get(`${value}`);
    if (made !== undefined && made !== "") return made;
    let limbs: bigint[] = [];
    for (let m = value < 0n ? -value : value; m > 0n; m >>= 32n)
      limbs.push(m & 0xffffffffn);
    const name = `@.bigint.${this.host.stableId("bigint constant", key, key)}`;
    this.host.bigConstants.set(`${value}`, name);
    const words =
      limbs.length === 0
        ? "i32 0"
        : limbs
            .map((l) => `i32 ${l >= 2147483648n ? l - 4294967296n : l}`)
            .join(", ");
    this.host.globals.push(
      `${name} = private unnamed_addr constant { i64, i32, i64, [${Math.max(limbs.length, 1)} x i32] } { i64 -1, i32 ${value < 0n ? 1 : 0}, i64 ${limbs.length}, [${Math.max(limbs.length, 1)} x i32] [${words}] }`,
    );
    return name;
  }
}
