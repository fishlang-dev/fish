import assert from "std:assert";
import { type InstanceId } from "./arenas.fsh";
import type { Expr, Span } from "./parser.fsh";
import { placeName } from "./comptime.fsh";
import { ARRAY, DYN, Conversions, returnOf } from "./layout.fsh";
import { made } from "./match.fsh";
import { numbersOf, withNumbers } from "./narrow.fsh";
import { STD_BASE } from "./std.fsh";
import { docsPage } from "./apidocs.fsh";
import {
  fakeSchemaOf,
  infoOf,
  openapiOf,
  panicTestsPlace,
  toolSchemaOf,
} from "./openapi.fsh";
import { stdModuleAt } from "./program.fsh";
import {
  integerInfo,
  SLEEP,
  type ArrayType,
  type DynType,
  type FutureType,
  type GeneratorType,
  type SharedType,
  type ClassType,
  type Integer,
  type ObjectType,
  type PointerType,
  type UnionType,
  type VariantType,
  isFloat,
  isNumeric,
  type RefType,
  type Type,
  shortened,
} from "./typing.fsh";
import {
  RAW_ATOMIC_FETCH,
  RAW_ATOMIC_NAMES,
  atomicOrderAt,
  defaultFailureOrder,
  isArray,
  isDyn,
  llvmOrdering,
} from "./context.fsh";
import {
  type CodegenHost,
  Emitted,
  UNWINDS,
  Hooks,
  PAIR,
  brief,
  crossed,
  crossing,
  exprKey,
  onPath,
  namesIn,
  pointerSymbol,
  quoted,
} from "./emit.fsh";
import { sizeOf } from "./sizes.fsh";
import { Transfers } from "./transfers.fsh";
import { Futures } from "./futures.fsh";
import { Dynamic } from "./dynamic.fsh";
import { Numbers } from "./numbers.fsh";
import { Statements } from "./statements.fsh";
import { Arrays } from "./arrays.fsh";
import { JsValues } from "./jsvalues.fsh";
import { Cells } from "./cells.fsh";
import { Invocation } from "./invocation.fsh";
import { Glue } from "./glue.fsh";
import { Constants } from "./constants.fsh";
import { Rendering } from "./rendering.fsh";
import { simpleKey } from "./typefns.fsh";
import { escapeLlvmAsmString } from "./inlineasm.fsh";

const I64_MAX_TEXT = "9223372036854775807";

// std's calls: files and processes, the methods of std's values and strings, panics and bounds,
// and kept names.
export class StdCalls<H extends CodegenHost> {
  host: Mut<H>;

  constructor(host: Mut<H>) {
    this.host = host;
  }

  // A builtin's argument and its type, read through a reference.
  private read(this: Mut<this>, arg: Ref<Expr>): { v: string; key: Type } {
    const t = this.host.valueType(arg);
    const key = this.host.referent(t);
    const v = this.host.value(arg, false);
    if (key === t) return { v, key };
    const loaded = this.host.temp();
    this.host.emit(`${loaded} = load ${this.host.llvm(key)}, ptr ${v}`);
    return { v: loaded, key };
  }

  transfers(this: Mut<this>): Transfers<H> {
    return new Transfers(this.host);
  }

  futures(this: Mut<this>): Futures<H> {
    return new Futures(this.host);
  }

  // An AbortSignal in `select`'s list: a sleep that never ends on its own, holding a count on the
  // signal, so only its abort settles it.
  endlessSleep(this: Mut<this>, x: Ref<Expr>, future: FutureType): string {
    const [made, handle, next] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    const llvm = this.host.llvm(future);
    this.host.emit(
      `${made} = insertvalue ${llvm} zeroinitializer, i64 ${I64_MAX_TEXT}, 1`,
    );
    const lent = this.host.value(x, false);
    this.host.emit(`${handle} = load ptr, ptr ${lent}`);
    const signal = this.host.tables.typing.blockType("AbortSignal");
    const counted = this.host.copied(handle, signal);
    const at = this.host.tables.typing.rec(future).frame.length - 2;
    this.host.emit(
      `${next} = insertvalue ${llvm} ${made}, ptr ${counted}, ${at}`,
    );
    return next;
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

  rendering(this: Mut<this>): Rendering<H> {
    return new Rendering(this.host);
  }

  // std:fs's blocking calls: what each gives, or a failure raised as the IoError the runtime's
  // parts make.
  syncFile(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    name: string,
  ): string | undefined {
    const path = this.transfers().operand(e.args[0]!, e.args, 1);
    if (name === "pathExists") {
      const [found, result] = [this.host.temp(), this.host.temp()];
      this.host.emit(`${found} = call i32 @fsh_rt_fs_exists(ptr ${path})`);
      this.host.emit(`${result} = icmp ne i32 ${found}, 0`);
      return result;
    }
    const parts = this.host.alloca("[4 x ptr]");
    const status = this.host.temp();
    // What a call fills in, read once it has succeeded.
    // What a call fills in, read once it has succeeded.
    let read: { how: string; type: string; slots: string[] } | undefined =
      undefined;
    switch (name) {
      case "fileReadSync":
      case "dirRead": {
        const out = this.host.alloca(ARRAY);
        this.host.emit(
          `${status} = call i32 @fsh_rt_fs_${name === "dirRead" ? "readdir" : "read_sync"}(ptr ${path}, ptr ${out}, ptr ${parts})`,
        );
        read = { how: "load", type: ARRAY, slots: [out] };
        break;
      }
      case "fileWriteSync": {
        // The bytes are handed over, as to any call, and released once written.
        const [bytes, given] = [
          this.host.alloca(ARRAY),
          this.transfers().owned(e.args[1]!),
        ];
        this.host.emit(`store ${ARRAY} ${given}, ptr ${bytes}`);
        this.host.emit(
          `${status} = call i32 @fsh_rt_fs_write_sync(ptr ${path}, ptr ${bytes}, ptr ${parts})`,
        );
        const arrayType2 = this.host.tables.typing.arrayType("u8");
        this.host.dispose(given, arrayType2);
        break;
      }
      case "pathReal":
      case "pathRealNative":
      case "pathReadLink":
      case "dirTemp": {
        const out = this.host.alloca("ptr");
        const callee =
          name === "pathReal"
            ? "realpath"
            : name === "pathRealNative"
              ? "realpath_native"
              : name === "pathReadLink"
                ? "readlink"
                : "mkdtemp";
        this.host.emit(
          `${status} = call i32 @fsh_rt_fs_${callee}(ptr ${path}, ptr ${out}, ptr ${parts})`,
        );
        read = { how: "load", type: "ptr", slots: [out] };
        break;
      }
      case "pathStat": {
        const [numbers, mtime, follow] = [
          this.host.alloca("[3 x i64]"),
          this.host.alloca("double"),
          this.host.temp(),
        ];
        const line = `${follow} = zext i1 ${this.host.value(e.args[1]!, false)} to i32`;
        this.host.emit(line);
        this.host.emit(
          `${status} = call i32 @fsh_rt_fs_stat(ptr ${path}, i32 ${follow}, ptr ${numbers}, ptr ${mtime}, ptr ${parts})`,
        );
        read = { how: "stat", type: "", slots: [numbers, mtime] };
        break;
      }
      case "processSpawn": {
        const [args, input] = [
          this.host.alloca(ARRAY),
          this.host.alloca(ARRAY),
        ];
        const line2 = `store ${ARRAY} ${this.transfers().operand(e.args[1]!, e.args, 2)}, ptr ${args}`;
        this.host.emit(line2);
        const cwd = this.transfers().operand(e.args[2]!, e.args, 3);
        const line3 = `store ${ARRAY} ${this.transfers().operand(e.args[3]!, e.args, 4)}, ptr ${input}`;
        this.host.emit(line3);
        const flags = this.transfers().operand(e.args[4]!, e.args, 5);
        const env = this.host.alloca(ARRAY);
        const line4 = `store ${ARRAY} ${this.host.value(e.args[5]!, false)}, ptr ${env}`;
        this.host.emit(line4);
        const [numbers, out, err] = [
          this.host.alloca("[3 x i64]"),
          this.host.alloca(ARRAY),
          this.host.alloca(ARRAY),
        ];
        this.host.emit(
          `${status} = call i32 @fsh_rt_spawn_sync(ptr ${path}, ptr ${args}, ptr ${cwd}, ptr ${input}, i64 ${flags}, ptr ${env}, ptr ${numbers}, ptr ${out}, ptr ${err}, ptr ${parts})`,
        );
        read = { how: "spawn", type: "", slots: [numbers, out, err] };
        break;
      }
      case "processFinish": {
        const [numbers, out, err] = [
          this.host.alloca("[3 x i64]"),
          this.host.alloca(ARRAY),
          this.host.alloca(ARRAY),
        ];
        this.host.emit(
          `${status} = call i32 @fsh_rt_spawn_finish(i64 ${path}, ptr ${numbers}, ptr ${out}, ptr ${err}, ptr ${parts})`,
        );
        read = { how: "spawn", type: "", slots: [numbers, out, err] };
        break;
      }
      case "pathRemove": {
        const [recursive, force] = [this.host.temp(), this.host.temp()];
        const line5 = `${recursive} = zext i1 ${this.host.value(e.args[1]!, false)} to i32`;
        this.host.emit(line5);
        const line6 = `${force} = zext i1 ${this.host.value(e.args[2]!, false)} to i32`;
        this.host.emit(line6);
        this.host.emit(
          `${status} = call i32 @fsh_rt_fs_rm(ptr ${path}, i32 ${recursive}, i32 ${force}, ptr ${parts})`,
        );
        break;
      }
      case "pathRename":
      case "fileCopy": {
        const to = this.transfers().operand(e.args[1]!, e.args, 2);
        const flags =
          name === "fileCopy"
            ? `i64 ${this.host.value(e.args[2]!, false)}, `
            : "";
        this.host.emit(
          `${status} = call i32 @fsh_rt_fs_${name === "fileCopy" ? "copyfile" : "rename"}(ptr ${path}, ptr ${to}, ${flags}ptr ${parts})`,
        );
        break;
      }
      case "pathLink": {
        const [to, symbolic] = [
          this.transfers().operand(e.args[1]!, e.args, 2),
          this.host.temp(),
        ];
        const line7 = `${symbolic} = zext i1 ${this.host.value(e.args[2]!, false)} to i32`;
        this.host.emit(line7);
        this.host.emit(
          `${status} = call i32 @fsh_rt_fs_link(ptr ${path}, ptr ${to}, i32 ${symbolic}, ptr ${parts})`,
        );
        break;
      }
      case "pathUnlink":
        this.host.emit(
          `${status} = call i32 @fsh_rt_fs_unlink(ptr ${path}, ptr ${parts})`,
        );
        break;
      case "pathAccess":
      case "pathChmod":
        const line8 = `${status} = call i32 @fsh_rt_fs_${name === "pathAccess" ? "access" : "chmod"}(ptr ${path}, i64 ${this.host.value(e.args[1]!, false)}, ptr ${parts})`;
        this.host.emit(line8);
        break;
      case "pathUtimes": {
        const follow = this.host.temp();
        const line9 = `${follow} = zext i1 ${this.host.value(e.args[3]!, false)} to i32`;
        this.host.emit(line9);
        const line10 = `${status} = call i32 @fsh_rt_fs_utimes(ptr ${path}, double ${this.host.value(e.args[1]!, false)}, double ${this.host.value(e.args[2]!, false)}, i32 ${follow}, ptr ${parts})`;
        this.host.emit(line10);
        break;
      }
      case "dirMake": {
        const [recursive, out] = [this.host.temp(), this.host.alloca("ptr")];
        const line11 = `${recursive} = zext i1 ${this.host.value(e.args[1]!, false)} to i32`;
        this.host.emit(line11);
        const line12 = `${status} = call i32 @fsh_rt_fs_mkdir(ptr ${path}, i32 ${recursive}, i64 ${this.host.value(e.args[2]!, false)}, ptr ${out}, ptr ${parts})`;
        this.host.emit(line12);
        read = { how: "mkdir", type: "", slots: [out] };
        break;
      }
    }
    const [failed, bad, good] = [
      this.host.temp(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`${failed} = icmp ne i32 ${status}, 1`);
    this.host.emit(`br i1 ${failed}, label %${bad}, label %${good}`);
    this.host.startBlock(bad);
    const part = this.host.tree().raiseOf(e.id)!.from as ClassType;
    const ioError2 = this.host.ioError(parts, part);
    this.host.raised(e, ioError2);
    this.host.startBlock(good);
    if (read === undefined) return undefined;
    const result = this.syncRead(e, read);
    // Unused, as a statement, what a call gives is released when the statement ends.
    const list2: Type[] = [
      "i64",
      "i64",
      "i64",
      this.host.tables.typing.arrayType("u8"),
      this.host.tables.typing.arrayType("u8"),
    ];
    const spawned = this.host.tables.typing.tupleType(list2);
    const gives: Record<string, Type> = {
      processSpawn: spawned,
      processFinish: spawned,
      fileReadSync: this.host.tables.typing.arrayType("u8"),
      dirRead: this.host.tables.typing.arrayType("string"),
      pathReal: "string",
      pathRealNative: "string",
      pathReadLink: "string",
      dirTemp: "string",
      dirMake: this.host.tables.typing.unionType(["string", "null"]),
    };
    if (!this.host.typed(e) && gives[name] !== undefined)
      this.host.pending.push({ v: result, type: gives[name]! });
    return result;
  }

  // What a blocking call filled in, read once it succeeded.
  syncRead(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    read: Ref<{ how: string; type: string; slots: string[] }>,
  ): string {
    if (read.how === "load") {
      const v = this.host.temp();
      this.host.emit(`${v} = load ${read.type}, ptr ${read.slots[0]!}`);
      return v;
    }
    if (read.how === "stat") {
      const [numbers, mtime] = [read.slots[0]!, read.slots[1]!];
      const tuple = this.host.typeAt(e) as ObjectType;
      const number = (cg: Mut<H>, i: usize) => {
        const [at, v] = [cg.temp(), cg.temp()];
        cg.emit(
          `${at} = getelementptr [3 x i64], ptr ${numbers}, i32 0, i32 ${i}`,
        );
        cg.emit(`${v} = load i64, ptr ${at}`);
        return v;
      };
      const time = this.host.temp();
      this.host.emit(`${time} = load double, ptr ${mtime}`);
      let made = "zeroinitializer";
      const values = [
        number(this.host, 0),
        number(this.host, 1),
        time,
        number(this.host, 2),
      ];
      for (let at: usize = 0; at < values.length; at++) {
        const field = `${at}`;
        const next = this.host.temp();
        this.host.emit(
          `${next} = insertvalue ${this.host.llvm(tuple)} ${made}, ${this.host.llvm(field === "2" ? "f64" : "i64")} ${values[at]!}, ${this.host.tables.typing.fieldPath(tuple, field).join(", ")}`,
        );
        made = next;
      }
      return made;
    }
    if (read.how === "spawn") {
      const [numbers, out, err] = [
        read.slots[0]!,
        read.slots[1]!,
        read.slots[2]!,
      ];
      const list: Type[] = [
        "i64",
        "i64",
        "i64",
        this.host.tables.typing.arrayType("u8"),
        this.host.tables.typing.arrayType("u8"),
      ];
      const tuple = this.host.tables.typing.tupleType(list) as ObjectType;
      let made = "zeroinitializer";
      for (let i = 0; i < 5; i++) {
        const [at, v, next] = [
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
        ];
        if (i < 3)
          this.host.emit(
            `${at} = getelementptr [3 x i64], ptr ${numbers}, i32 0, i32 ${i}`,
          );
        this.host.emit(
          `${v} = load ${i < 3 ? "i64" : ARRAY}, ptr ${i < 3 ? at : i === 3 ? out : err}`,
        );
        this.host.emit(
          `${next} = insertvalue ${this.host.llvm(tuple)} ${made}, ${i < 3 ? "i64" : ARRAY} ${v}, ${this.host.tables.typing.fieldPath(tuple, String(i)).join(", ")}`,
        );
        made = next;
      }
      return made;
    }
    const out = read.slots[0]!;
    const option = this.host.tables.typing.unionType(["string", "null"]);
    const [made, none, held] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${made} = load ptr, ptr ${out}`);
    this.host.emit(`${none} = icmp eq ptr ${made}, null`);
    const line13 = `${held} = select i1 ${none}, ${this.host.llvm(option)} ${this.host.convert("zeroinitializer", "null", option)}, ${this.host.llvm(option)} ${this.host.convert(made, "string", option)}`;
    this.host.emit(line13);
    return held;
  }

  // Each element of the array at `from` cloned onto the array at `out`; with `inner`, each element
  // is an array whose elements, of type `inner[0]`, are cloned in turn the same way, one level of
  // nesting per entry, as `flat` does.
  cloneAll(
    this: Mut<this>,
    out: string,
    from: string,
    element: Type,
    inner: Type[],
  ): void {
    const [lengthAt, dataAt, length, data, index] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.alloca("i64"),
    ];
    this.host.emit(
      `${lengthAt} = getelementptr ${ARRAY}, ptr ${from}, i32 0, i32 1`,
    );
    this.host.emit(
      `${dataAt} = getelementptr ${ARRAY}, ptr ${from}, i32 0, i32 0`,
    );
    this.host.emit(`${length} = load i64, ptr ${lengthAt}`);
    this.host.emit(`${data} = load ptr, ptr ${dataAt}`);
    this.host.emit(`store i64 0, ptr ${index}`);
    const [head, body, done] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br label %${head}`);
    this.host.startBlock(head);
    const [i, more, slot, after] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${i} = load i64, ptr ${index}`);
    this.host.emit(`${more} = icmp slt i64 ${i}, ${length}`);
    this.host.emit(`br i1 ${more}, label %${body}, label %${done}`);
    this.host.startBlock(body);
    this.host.emit(
      `${slot} = getelementptr ${this.host.llvm(element)}, ptr ${data}, i64 ${i}`,
    );
    if (inner.length > 0) this.cloneAll(out, slot, inner[0]!, inner.slice(1));
    else {
      const t = this.host.llvm(element);
      // A struct put in the array is counted as it is stored.
      if (!t.startsWith("{") && !t.startsWith("["))
        this.host.cloned(element, "1");
      const v = this.host.temp();
      this.host.emit(`${v} = load ${this.host.llvm(element)}, ptr ${slot}`);
      const copied2 = this.host.copied(v, element);
      this.arrays().appended(out, element, copied2);
    }
    this.host.emit(`${after} = add i64 ${i}, 1`);
    this.host.emit(`store i64 ${after}, ptr ${index}`);
    this.host.emit(`br label %${head}`);
    this.host.startBlock(done);
  }

  // `String.fromCharCode` and `String.fromCodePoint` over their gathered array, a temporary the
  // statement releases.
  stringBuilt(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    kind: "units" | "points",
  ): string {
    const array = this.host.value(e.args[0]!, false);
    const [data, length, result] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${data} = extractvalue ${ARRAY} ${array}, 0`);
    this.host.emit(`${length} = extractvalue ${ARRAY} ${array}, 1`);
    if (kind === "units")
      this.host.emit(
        `${result} = call ptr @fsh_rt_str_from_units(ptr ${data}, i64 ${length})`,
      );
    else {
      const line = `call ptr @fsh_rt_str_from_points(ptr ${data}, i64 ${length}, ptr ${this.panicAt({ start: e.start, end: e.end })})`;
      this.transfers().unwinding(line, result);
    }
    if (!this.host.typed(e))
      this.host.pending.push({ v: result, type: "string" });
    return result;
  }

  // std:mem's `take` and `replace`, which put their second argument in the place the first lends
  // and give what was there, and `swap`, which exchanges what two places hold. Nothing is copied
  // or dropped: each value only moves.
  memCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    swapping: boolean,
  ): string | undefined {
    const lent: Ref<Expr> = e.args[0]!;
    const lentType = this.host.coercionAt(lent) ?? this.host.typeAt(lent)!;
    const held = this.host.llvm(
      this.host.tables.typing.rec(lentType as RefType).to,
    );
    const mark = this.host.pending.length;
    const place = this.host.value(lent, false);
    const given = swapping
      ? this.host.value(e.args[1]!, false)
      : this.transfers().owned(e.args[1]!);
    this.transfers().settle(mark);
    const old = this.host.temp();
    this.host.emit(`${old} = load ${held}, ptr ${place}`);
    if (!swapping) {
      this.host.emit(`store ${held} ${given}, ptr ${place}`);
      return old;
    }
    const other = this.host.temp();
    this.host.emit(`${other} = load ${held}, ptr ${given}`);
    this.host.emit(`store ${held} ${other}, ptr ${place}`);
    this.host.emit(`store ${held} ${old}, ptr ${given}`);
    return undefined;
  }

  run(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    into?: string,
  ): string | undefined {
    // std's __devKeep is a function the checker resolves like any other, so this comes first.
    if (
      e.callee.kind === "ident" &&
      e.callee.name === "__devKeep" &&
      this.host.tables.session.build?.dev === true
    )
      return this.futures().devKept(e);
    if (this.host.tables.memCalls.has(e))
      return this.memCall(e, this.host.tables.memCalls.get(e)! === "swap");
    if (this.host.tables.bitCalls.has(e))
      return this.numbers().bitCall(e, this.host.tables.bitCalls.get(e)!);
    if (this.host.tables.hintCalls.has(e))
      return this.numbers().hintCall(e, this.host.tables.hintCalls.get(e)!);
    if (this.host.tables.loopInvariants.has(e))
      return this.numbers().invariantCall(e);
    if (this.host.tables.contractOlds.has(e)) {
      const saved = this.host.contractOldSlots.get(e.id);
      if (saved !== undefined) {
        const out = this.host.temp();
        this.host.emit(
          `${out} = load ${this.host.llvm(saved[1])}, ptr ${saved[0]}`,
        );
        return out;
      }
      return this.host.value(e.args[0]!, false);
    }
    const dynamicRegex = this.host.tables.dynamicRegexCalls.get(e);
    if (dynamicRegex !== undefined)
      return this.constants().dynamicRegexNew(e, dynamicRegex);
    if (
      e.callee.kind === "ident" &&
      e.callee.name === "__openapiText" &&
      e.start >= STD_BASE
    ) {
      const info = infoOf(this.host.file);
      return this.host.text(
        openapiOf(this.host.tables, info.title, info.version).document,
      );
    }
    if (
      e.callee.kind === "ident" &&
      e.callee.name === "__panicTestsText" &&
      e.start >= STD_BASE
    ) {
      const entry = this.host.tables.files.find((f) => f.base === 0);
      return this.host.text(
        this.host.release || entry === undefined
          ? ""
          : panicTestsPlace(this.host.file, entry.src),
      );
    }
    if (
      e.callee.kind === "ident" &&
      e.callee.name === "__docsText" &&
      e.start >= STD_BASE
    ) {
      const info = infoOf(this.host.file);
      return this.host.text(
        docsPage(
          openapiOf(this.host.tables, info.title, info.version).document,
        ),
      );
    }
    const target = this.host.callOf(e);
    // std:mcp's, std:llm's, and std:test's schemas: the JSON Schema of the type argument, written while compiling.
    const calledAt =
      target !== undefined ? this.host.bodyAt(target).start : undefined;
    if (
      calledAt !== undefined &&
      stdModuleAt(this.host.tables.files, calledAt) === "std:crypto_intrinsics"
    ) {
      const cryptoName = this.host
        .bodyAt(target!)
        .name.replace(/-fsh\d+$/, "");
      const lowered = this.numbers().cryptoCall(e, cryptoName);
      if (lowered !== undefined) return lowered;
    }
    if (
      calledAt !== undefined &&
      ((stdModuleAt(this.host.tables.files, calledAt) === "std:mcp" &&
        this.host.bodyAt(target!).name.replace(/-fsh\d+$/, "") ===
          "__mcpSchema") ||
        (stdModuleAt(this.host.tables.files, calledAt) === "std:llm" &&
          this.host.bodyAt(target!).name.replace(/-fsh\d+$/, "") ===
            "__llmSchema"))
    )
      return this.host.text(
        toolSchemaOf(
          this.host.tables.typing,
          this.host.inst(target!).bindings.get("T")!,
        ),
      );
    if (
      calledAt !== undefined &&
      stdModuleAt(this.host.tables.files, calledAt) === "std:test" &&
      this.host.bodyAt(target!).name.replace(/-fsh\d+$/, "") === "__fakeSchema"
    )
      return this.host.text(
        fakeSchemaOf(
          this.host.tables.typing,
          this.host.inst(target!).bindings.get("T")!,
        ),
      );
    const pair = target !== undefined ? this.host.pairOf(e.callee) : undefined;
    if (pair !== undefined && target !== undefined) {
      const [both, env, code] = [
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      this.host.emit(`${both} = load ${PAIR}, ptr ${pair}`);
      this.host.emit(`${env} = extractvalue ${PAIR} ${both}, 0`);
      this.host.emit(`${code} = extractvalue ${PAIR} ${both}, 1`);
      const part4 = this.host.bodyAt(target).params.length;
      const values = this.argValues(e.args, target, part4);
      const result = this.transfers().invoke(
        target,
        env,
        values,
        exprKey(e),
        undefined,
        code,
      );
      if (result !== undefined && result !== "" && this.host.typed(e)) {
        const part5 = this.host.inst(target).returns;
        const get2 = this.host.typeAt(e)!;
        return this.transfers().resultAs(result!, part5, get2, {
          start: e.start,
          end: e.end,
        });
      }
      return result;
    }
    const js = this.host.tables.jsCalls.get(e);
    if (js !== undefined && target !== undefined)
      return this.jsValues().jsCall(e, js, target);
    const statics = this.host.tables.jsStatics.get(e);
    if (statics !== undefined) return this.jsValues().jsStatic(e, statics);
    if (target === undefined) {
      if (this.host.tables.formatCalls.has(e))
        return this.glueCode().formatted(e);
      if (this.host.tables.inspectCalls.has(e))
        return this.glueCode().inspectCall(e);
      if (this.host.tables.printCalls.has(e)) {
        this.glueCode().printing(e);
        return undefined;
      }
      const consoleCall = this.host.tables.consoleCalls.get(e);
      if (consoleCall !== undefined) {
        this.glueCode().consoleCall(e, consoleCall);
        return undefined;
      }
      // `Shape.Circle(1.5)`: a variant built from its payload, each value handed to it. Used as a
      // statement, it is dropped after it.
      const get7 = this.host.typeAt(e.callee);
      const built = this.host.recOf(get7);
      if (built?.kind === "variant") {
        const values = this.transfers().delivered((cg) =>
          e.args.map((a, i) => {
            const owned2 = new Transfers(cg).owned(a);
            return new Transfers(cg).hand(
              owned2,
              built.fields[i as usize]!.type,
            );
          }),
        );
        let result = "zeroinitializer";
        let iAt: usize = 0;
        for (const v of values) {
          const i = iAt;
          iAt++;
          const next = this.host.temp();
          const get8 = this.host.typeAt(e.callee) as VariantType;
          const line25 = `${next} = insertvalue ${this.host.llvm(get8)} ${result === "zeroinitializer" ? "undef" : result}, ${this.host.llvm(built.fields[i]!.type)} ${v}, ${this.host.tables.typing.fieldSlot(get8, i)}`;
          this.host.emit(line25);
          result = next;
        }
        if (!this.host.typed(e))
          this.host.pending.push({
            v: result,
            type: this.host.typeAt(e.callee)!,
          });
        return result;
      }
      // `ptrOf(r)` and `mutPtrOf(m)`: the address its argument is lent at.
      if (
        e.callee.kind === "ident" &&
        (e.callee.name === "ptrOf" ||
          e.callee.name === "mutPtrOf" ||
          (e.callee.name === "__blackBoxAddress" && e.start >= STD_BASE))
      )
        return this.host.value(e.args[0]!, false);
      // `dataPtr(arr)` and `mutDataPtr(arr)`: backing buffer pointer of an array.
      if (
        e.callee.kind === "ident" &&
        (e.callee.name === "dataPtr" || e.callee.name === "mutDataPtr") &&
        this.host.callOf(e) === undefined &&
        !this.host.typed(e.callee)
      ) {
        const at = this.host.value(e.args[0]!, false);
        if (e.callee.name === "mutDataPtr") {
          const arrType = this.host.tables.typing.unfold(
            this.host.referent(this.host.valueType(e.args[0]!)),
          ) as ArrayType;
          this.arrays().detach(at, arrType);
        }
        const [dataAt, data] = [this.host.temp(), this.host.temp()];
        this.host.emit(
          `${dataAt} = getelementptr ${ARRAY}, ptr ${at}, i32 0, i32 0`,
        );
        this.host.emit(`${data} = load ptr, ptr ${dataAt}`);
        return data;
      }
      // std's `__fnId(f)`: the u64 identity of a closure or stored callable.
      if (
        e.callee.kind === "ident" &&
        e.callee.name === "__fnId" &&
        (e.start >= STD_BASE ||
          stdModuleAt(this.host.tables.files, e.start) !== undefined) &&
        e.args.length === 1
      ) {
        const ptr = this.host.value(e.args[0]!, false);
        const key = this.host.referent(this.host.valueType(e.args[0]!));
        const r =
          typeof key === "string"
            ? undefined
            : this.host.tables.typing.rec(key);
        if (r?.kind === "closure") {
          const [at, id] = [this.host.temp(), this.host.temp()];
          this.host.emit(
            `${at} = getelementptr ${this.host.llvm(key)}, ptr ${ptr}, i32 0, i32 ${r.fields.length}`,
          );
          this.host.emit(`${id} = load i64, ptr ${at}`);
          return id;
        }
        if (r?.kind === "dyn" && this.host.tables.typing.callableOf.has(r.of)) {
          const [dyn, data, table, id] = [
            this.host.temp(),
            this.host.temp(),
            this.host.temp(),
            this.host.temp(),
          ];
          this.host.emit(`${dyn} = load ${DYN}, ptr ${ptr}`);
          this.host.emit(`${data} = extractvalue ${DYN} ${dyn}, 0`);
          this.host.emit(`${table} = extractvalue ${DYN} ${dyn}, 1`);
          const fn = this.dynamic().vslot(table, 2);
          this.host.emit(`${id} = call i64 ${fn}(ptr ${data})`);
          return id;
        }
        assert(
          false,
          `internal error: __fnId on non-callable type '${this.host.tables.typing.show(key)}'`,
        );
      }
      if (e.callee.kind === "ident" && e.callee.name === "nullPtr")
        return "null";
      if (
        e.callee.kind === "ident" &&
        e.callee.name === "uninitialized" &&
        this.host.callOf(e) === undefined &&
        !this.host.typed(e.callee)
      )
        return "undef";
      if (
        e.callee.kind === "ident" &&
        e.callee.name === "uninitializedArray" &&
        this.host.callOf(e) === undefined &&
        !this.host.typed(e.callee)
      ) {
        const array = this.host.tables.typing.unfold(
          this.host.valueType(e),
        ) as ArrayType;
        const cap = this.host.value(e.args[0]!, false);
        this.host.intrinsics.add(
          "declare { i64, i1 } @llvm.smul.with.overflow.i64(i64, i64)",
        );
        const elemSize = this.arrays().storageBytes(array, "1");
        const [neg, mulPair, bytes, ovf, bad, fail, ok] = [
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
          this.host.label(),
          this.host.label(),
        ];
        this.host.emit(`${neg} = icmp slt i64 ${cap}, 0`);
        this.host.emit(
          `${mulPair} = call { i64, i1 } @llvm.smul.with.overflow.i64(i64 ${cap}, i64 ${elemSize})`,
        );
        this.host.emit(`${bytes} = extractvalue { i64, i1 } ${mulPair}, 0`);
        this.host.emit(`${ovf} = extractvalue { i64, i1 } ${mulPair}, 1`);
        this.host.emit(`${bad} = or i1 ${neg}, ${ovf}`);
        this.host.emit(`br i1 ${bad}, label %${fail}, label %${ok}`);
        this.host.startBlock(fail);
        const panicPlace = this.host.where({ start: e.start, end: e.end });
        const line = `call void @fsh_rt_panic(ptr ${this.host.cString(`panicked at ${panicPlace}:\ninvalid uninitializedArray capacity\n`)})`;
        this.transfers().unwinding(line);
        this.host.emit("unreachable");
        this.host.startBlock(ok);
        const data = this.host.temp();
        this.host.emit(`${data} = call ptr @fsh_rt_array_alloc(i64 ${bytes})`);
        const made = this.arrays().built(data, "0", cap);
        if (!this.host.typed(e))
          this.host.pending.push({ v: made, type: array });
        return made;
      }
      if (
        e.callee.kind === "ident" &&
        e.callee.name === "assumeInitialized" &&
        this.host.callOf(e) === undefined &&
        !this.host.typed(e.callee)
      ) {
        const at = this.host.value(e.args[0]!, false);
        const count = this.host.value(e.args[1]!, false);
        const [capAt, cap, neg, over, bad, fail, ok, lenAt] = [
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
          this.host.label(),
          this.host.label(),
          this.host.temp(),
        ];
        this.host.emit(
          `${capAt} = getelementptr ${ARRAY}, ptr ${at}, i32 0, i32 2`,
        );
        this.host.emit(`${cap} = load i64, ptr ${capAt}`);
        this.host.emit(`${neg} = icmp slt i64 ${count}, 0`);
        this.host.emit(`${over} = icmp sgt i64 ${count}, ${cap}`);
        this.host.emit(`${bad} = or i1 ${neg}, ${over}`);
        this.host.emit(`br i1 ${bad}, label %${fail}, label %${ok}`);
        this.host.startBlock(fail);
        const panicPlace = this.host.where({ start: e.start, end: e.end });
        const line = `call void @fsh_rt_panic(ptr ${this.host.cString(`panicked at ${panicPlace}:\nassumeInitialized length out of capacity bounds\n`)})`;
        this.transfers().unwinding(line);
        this.host.emit("unreachable");
        this.host.startBlock(ok);
        this.host.emit(
          `${lenAt} = getelementptr ${ARRAY}, ptr ${at}, i32 0, i32 1`,
        );
        this.host.emit(`store i64 ${count}, ptr ${lenAt}`);
        return undefined;
      }
      if (
        e.callee.kind === "ident" &&
        (e.callee.name === "volatileRead" ||
          e.callee.name === "volatileWrite") &&
        this.host.callOf(e) === undefined &&
        !this.host.typed(e.callee)
      ) {
        const p = this.host.tables.typing.unfold(
          this.host.valueType(e.args[0]!),
        ) as PointerType;
        const at = this.host.value(e.args[0]!, false);
        const llvmTy = this.host.llvm(this.host.tables.typing.rec(p).to);
        if (e.callee.name === "volatileRead") {
          const result = this.host.temp();
          this.host.emit(`${result} = load volatile ${llvmTy}, ptr ${at}`);
          return result;
        }
        const val = this.host.value(e.args[1]!, false);
        this.host.emit(`store volatile ${llvmTy} ${val}, ptr ${at}`);
        return undefined;
      }
      if (
        e.callee.kind === "ident" &&
        e.callee.name === "atomicFence" &&
        this.host.callOf(e) === undefined &&
        !this.host.typed(e.callee)
      ) {
        const ord = llvmOrdering(atomicOrderAt(e.args, 0, "seq_cst"));
        this.host.emit(`fence ${ord}`);
        return undefined;
      }
      if (
        e.callee.kind === "ident" &&
        RAW_ATOMIC_NAMES.has(e.callee.name) &&
        this.host.callOf(e) === undefined &&
        !this.host.typed(e.callee)
      ) {
        const name = e.callee.name;
        const p = this.host.tables.typing.unfold(
          this.host.valueType(e.args[0]!),
        ) as PointerType;
        const at = this.host.value(e.args[0]!, false);
        const pointee = this.host.tables.typing.rec(p).to;
        const lowered = this.host.tables.typing.lower(pointee);
        const isBool = lowered === "boolean";
        const ty = isBool ? "i8" : this.host.llvm(pointee);
        const align = `align ${ty === "i8" ? 1 : ty === "i16" ? 2 : ty === "i32" ? 4 : 8}`;
        const result = this.host.temp();
        if (name === "atomicLoad") {
          const ord = llvmOrdering(atomicOrderAt(e.args, 1, "seq_cst"));
          this.host.emit(
            `${result} = load atomic ${ty}, ptr ${at} ${ord}, ${align}`,
          );
        } else if (name === "atomicStore") {
          let val = this.host.value(e.args[1]!, false);
          if (isBool) {
            const wide = this.host.temp();
            this.host.emit(`${wide} = zext i1 ${val} to i8`);
            val = wide;
          }
          const ord = llvmOrdering(atomicOrderAt(e.args, 2, "seq_cst"));
          this.host.emit(
            `store atomic ${ty} ${val}, ptr ${at} ${ord}, ${align}`,
          );
          return undefined;
        } else if (name === "atomicCompareExchange") {
          let exp = this.host.value(e.args[1]!, false);
          if (isBool) {
            const wide = this.host.temp();
            this.host.emit(`${wide} = zext i1 ${exp} to i8`);
            exp = wide;
          }
          let des = this.host.value(e.args[2]!, false);
          if (isBool) {
            const wide = this.host.temp();
            this.host.emit(`${wide} = zext i1 ${des} to i8`);
            des = wide;
          }
          const succRaw = atomicOrderAt(e.args, 3, "seq_cst");
          const failRaw = atomicOrderAt(
            e.args,
            4,
            defaultFailureOrder(succRaw),
          );
          const succ = llvmOrdering(succRaw);
          const fail = llvmOrdering(failRaw);
          const pair = this.host.temp();
          this.host.emit(
            `${pair} = cmpxchg ptr ${at}, ${ty} ${exp}, ${ty} ${des} ${succ} ${fail}, ${align}`,
          );
          this.host.emit(`${result} = extractvalue { ${ty}, i1 } ${pair}, 0`);
        } else {
          let val = this.host.value(e.args[1]!, false);
          if (isBool) {
            const wide = this.host.temp();
            this.host.emit(`${wide} = zext i1 ${val} to i8`);
            val = wide;
          }
          const ord = llvmOrdering(atomicOrderAt(e.args, 2, "seq_cst"));
          const rmwOp = RAW_ATOMIC_FETCH.get(name) ?? "xchg";
          this.host.emit(
            `${result} = atomicrmw ${rmwOp} ptr ${at}, ${ty} ${val} ${ord}, ${align}`,
          );
        }
        if (!isBool) return result;
        const narrow = this.host.temp();
        this.host.emit(`${narrow} = trunc i8 ${result} to i1`);
        return narrow;
      }
      if (
        e.callee.kind === "ident" &&
        e.callee.name === "asm" &&
        this.host.callOf(e) === undefined &&
        !this.host.typed(e.callee)
      ) {
        const tplArg: Ref<Expr> = e.args[0]!;
        const tpl =
          tplArg.kind === "string" ? escapeLlvmAsmString(tplArg.value) : "";
        const isDirect = e.typeArgs.length === 1;
        let isVolatile = true;
        let outConstraints: string[] = [];
        let outIsBool: boolean[] = [];
        let outLlvmTypes: string[] = [];
        let outTargetIndices: usize[] = [];
        let tiedIndices: usize[] = [];
        let tiedOutNums: usize[] = [];
        let inConstraints: string[] = [];
        let inArgs: string[] = [];
        let clobberConstraints: string[] = [];
        if (e.args.length === 2) {
          const opts: Ref<Expr> = e.args[1]!;
          if (opts.kind === "object") {
            for (const prop of opts.props) {
              if (prop.kind !== "property" || typeof prop.key !== "string")
                continue;
              if (prop.key === "volatile" && prop.value.kind === "bool") {
                isVolatile = prop.value.value;
              } else if (prop.key === "out") {
                if (isDirect && prop.value.kind === "string") {
                  const retType = this.host.valueType(e);
                  const retLow = this.host.tables.typing.lower(retType);
                  const isBool = retLow === "boolean";
                  outConstraints.push(prop.value.value);
                  outIsBool.push(isBool);
                  outLlvmTypes.push(isBool ? "i8" : this.host.llvm(retType));
                } else if (prop.value.kind === "array") {
                  let oi: usize = 0;
                  for (const entry of prop.value.elements) {
                    const idx = oi;
                    oi++;
                    if (
                      entry === undefined ||
                      entry.kind !== "array" ||
                      entry.elements.length !== 2 ||
                      entry.elements[0] === undefined ||
                      entry.elements[1] === undefined
                    )
                      continue;
                    const cExpr: Ref<Expr> = entry.elements[0]!;
                    const tExpr: Ref<Expr> = entry.elements[1]!;
                    if (cExpr.kind !== "string") continue;
                    const tType = this.host.valueType(tExpr);
                    const tLow = this.host.tables.typing.lower(tType);
                    const isBool = tLow === "boolean";
                    const rawC = cExpr.value;
                    const outNum = outConstraints.length;
                    if (rawC.startsWith("+")) {
                      outConstraints.push(`=${rawC.slice(1)}`);
                      tiedIndices.push(idx);
                      tiedOutNums.push(outNum);
                    } else {
                      outConstraints.push(rawC);
                    }
                    outIsBool.push(isBool);
                    outLlvmTypes.push(isBool ? "i8" : this.host.llvm(tType));
                    outTargetIndices.push(idx);
                  }
                }
              } else if (prop.key === "in" && prop.value.kind === "array") {
                for (const entry of prop.value.elements) {
                  if (
                    entry === undefined ||
                    entry.kind !== "array" ||
                    entry.elements.length !== 2 ||
                    entry.elements[0] === undefined ||
                    entry.elements[1] === undefined
                  )
                    continue;
                  const cExpr: Ref<Expr> = entry.elements[0]!;
                  const vExpr: Ref<Expr> = entry.elements[1]!;
                  if (cExpr.kind !== "string") continue;
                  const vType = this.host.valueType(vExpr);
                  const vLow = this.host.tables.typing.lower(vType);
                  const isBool = vLow === "boolean";
                  let val = this.host.value(vExpr, false);
                  if (isBool) {
                    const wide = this.host.temp();
                    this.host.emit(`${wide} = zext i1 ${val} to i8`);
                    val = wide;
                  }
                  const ty = isBool ? "i8" : this.host.llvm(vType);
                  inConstraints.push(cExpr.value);
                  inArgs.push(`${ty} ${val}`);
                }
              } else if (
                prop.key === "clobbers" &&
                prop.value.kind === "array"
              ) {
                for (const entry of prop.value.elements) {
                  if (entry !== undefined && entry.kind === "string")
                    clobberConstraints.push(`~{${entry.value}}`);
                }
              }
            }
            // Evaluate tied input values for `+` output constraints after explicit inputs.
            if (tiedIndices.length > 0) {
              for (const prop of opts.props) {
                if (
                  prop.kind !== "property" ||
                  prop.key !== "out" ||
                  prop.value.kind !== "array"
                )
                  continue;
                let oi: usize = 0;
                for (const entry of prop.value.elements) {
                  const idx = oi;
                  oi++;
                  let tiedPos: i64 = -1;
                  for (let ti: usize = 0; ti < tiedIndices.length; ti++) {
                    if (tiedIndices[ti]! === idx) {
                      tiedPos = ti as i64;
                      break;
                    }
                  }
                  if (tiedPos < 0) continue;
                  if (
                    entry === undefined ||
                    entry.kind !== "array" ||
                    entry.elements.length !== 2 ||
                    entry.elements[1] === undefined
                  )
                    continue;
                  const outNum = tiedOutNums[tiedPos as usize]!;
                  const tExpr: Ref<Expr> = entry.elements[1]!;
                  const tType = this.host.valueType(tExpr);
                  const tLow = this.host.tables.typing.lower(tType);
                  const isBool = tLow === "boolean";
                  let val = this.host.value(tExpr, false);
                  if (isBool) {
                    const wide = this.host.temp();
                    this.host.emit(`${wide} = zext i1 ${val} to i8`);
                    val = wide;
                  }
                  const ty = isBool ? "i8" : this.host.llvm(tType);
                  inConstraints.push(`${outNum}`);
                  inArgs.push(`${ty} ${val}`);
                }
              }
            }
          }
        }
        let allC: string[] = [];
        for (const c of outConstraints) allC.push(c);
        for (const c of inConstraints) allC.push(c);
        for (const c of clobberConstraints) allC.push(c);
        const conStr = escapeLlvmAsmString(allC.join(","));
        const side = isVolatile ? " sideeffect" : "";
        const argsStr = inArgs.join(", ");
        if (outLlvmTypes.length === 0) {
          this.host.emit(
            `call void asm${side} "${tpl}", "${conStr}"(${argsStr})`,
          );
          return undefined;
        }
        const retLlvm =
          outLlvmTypes.length === 1
            ? outLlvmTypes[0]!
            : `{ ${outLlvmTypes.join(", ")} }`;
        const res = this.host.temp();
        this.host.emit(
          `${res} = call ${retLlvm} asm${side} "${tpl}", "${conStr}"(${argsStr})`,
        );
        if (isDirect) {
          if (!outIsBool[0]!) return res;
          const narrow = this.host.temp();
          this.host.emit(`${narrow} = trunc i8 ${res} to i1`);
          return narrow;
        }
        if (e.args.length === 2 && outTargetIndices.length > 0) {
          const opts: Ref<Expr> = e.args[1]!;
          if (opts.kind === "object") {
            for (const prop of opts.props) {
              if (
                prop.kind !== "property" ||
                prop.key !== "out" ||
                prop.value.kind !== "array"
              )
                continue;
              let outSlot: usize = 0;
              for (const entry of prop.value.elements) {
                if (
                  entry === undefined ||
                  entry.kind !== "array" ||
                  entry.elements.length !== 2 ||
                  entry.elements[1] === undefined
                )
                  continue;
                const tExpr: Ref<Expr> = entry.elements[1]!;
                let v = res;
                if (outLlvmTypes.length > 1) {
                  const ex = this.host.temp();
                  this.host.emit(
                    `${ex} = extractvalue ${retLlvm} ${res}, ${outSlot}`,
                  );
                  v = ex;
                }
                if (outIsBool[outSlot]!) {
                  const narrow = this.host.temp();
                  this.host.emit(`${narrow} = trunc i8 ${v} to i1`);
                  v = narrow;
                }
                this.host.store(tExpr, v, undefined);
                outSlot++;
              }
            }
          }
        }
        return undefined;
      }
      if (
        e.callee.kind === "ident" &&
        (e.callee.name === "sizeOf" || e.callee.name === "alignOf") &&
        this.host.callOf(e) === undefined &&
        this.host.typed(e.callee)
      ) {
        const measured = this.host.tables.typing.lower(
          this.host.typeAt(e.callee)!,
        );
        const [size, align] = sizeOf(this.host.tables.typing, measured);
        return `${e.callee.name === "sizeOf" ? size : align}`;
      }
      if (this.host.tables.maths.has(e)) return this.numbers().mathCall(e);
      if (this.host.tables.kindTests.has(e))
        return new Conversions(this.host).test(e, false)!;
      if (this.host.tables.syncFileCalls.has(e))
        return this.syncFile(e, this.host.tables.syncFileCalls.get(e)!);
      // `Promise.all` and `Promise.race`: their futures moved into the combined one's frame.
      if (this.host.tables.combinedCalls.has(e)) {
        const t = this.host.typeAt(e) as FutureType;
        if (e.args[0]!.kind !== "array") {
          const made = this.host.temp();
          const line2 = `${made} = insertvalue ${this.host.llvm(t)} zeroinitializer, ${ARRAY} ${this.transfers().owned(e.args[0]!)}, 1`;
          this.host.emit(line2);
          return made;
        }
        const list = (
          (e.args.length > 0 ? e.args[0]! : undefined) as Extract<
            Expr,
            { kind: "array" }
          >
        ).elements;
        const { futures, signals } = this.host.tables.typing.combinedOf.get(t)!;
        const given = list.map((x, i) =>
          signals !== undefined && signals[i as usize] === true
            ? this.endlessSleep(x!, futures[i as usize] as FutureType)
            : this.transfers().owned(x!),
        );
        let frame = "zeroinitializer";
        let iAt2: usize = 0;
        for (const v of given) {
          const i = iAt2;
          iAt2++;
          const next = this.host.temp();
          this.host.emit(
            `${next} = insertvalue ${this.host.llvm(t)} ${frame}, ${this.host.llvm(signals !== undefined && signals[i] === true ? futures[i]! : this.host.valueType(list[i]!))} ${v}, ${1 + 3 * i}`,
          );
          frame = next;
        }
        return frame;
      }
      if (this.host.tables.jsEvaluations.has(e)) {
        const made = this.host.temp();
        const line3 = `call ptr @fsh_rt_js_evaluate(ptr ${this.host.value(e.args[0]!, false)}, ptr ${this.panicAt({ start: e.start, end: e.end })})`;
        this.transfers().unwinding(line3, made);
        return made;
      }
      if (this.host.tables.exitHooks.has(e)) {
        const callable = this.transfers().owned(e.args[0]!);
        const before = this.host.value(e.args[1]!, false);
        const [block, table, kind] = [
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
        ];
        this.host.emit(`${block} = extractvalue ${DYN} ${callable}, 0`);
        this.host.emit(`${table} = extractvalue ${DYN} ${callable}, 1`);
        this.host.emit(`${kind} = zext i1 ${before} to i32`);
        this.host.emit(
          `call void @fsh_rt_exit_hook(ptr ${block}, ptr ${table}, i32 ${kind})`,
        );
        return undefined;
      }
      // The std's timers. A timer's callable goes to the runtime, the timer task started with
      // the first; the next one due is waited for as a leaf future holding only its state.
      const timer = this.host.tables.timerCalls.get(e);
      if (timer === "timerNext") {
        const frame = this.host.temp();
        const get9 = this.host.typeAt(e)!;
        const line26 = `${frame} = insertvalue ${this.host.llvm(get9)} zeroinitializer, i32 0, 0`;
        this.host.emit(line26);
        return frame;
      }
      if (timer === "timerClear") {
        const line4 = `call void @fsh_rt_timeout_clear(i64 ${this.host.value(e.args[0]!, false)})`;
        this.host.emit(line4);
        return undefined;
      }
      if (timer === "timerSet") {
        const callable = this.transfers().owned(e.args[0]!);
        const [ms, kind] = [
          this.host.value(e.args[1]!, false),
          this.host.value(e.args[2]!, false),
        ];
        const loop = this.host.valueType(e.args[3]!) as FutureType;
        const held = this.transfers().owned(e.args[3]!);
        const [block, table, narrow, claimed, id, start, skip, done] = [
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
          this.host.label(),
          this.host.label(),
          this.host.label(),
        ];
        this.host.emit(`${claimed} = call i32 @fsh_rt_timeouts_claim()`);
        const first = this.host.temp();
        this.host.emit(`${first} = icmp ne i32 ${claimed}, 0`);
        this.host.emit(`br i1 ${first}, label %${start}, label %${skip}`);
        this.host.startBlock(start);
        const [poll, drop, dropOutput] = this.host.taskGlue(loop, true);
        const [frame, task] = [
          this.host.alloca(this.host.llvm(loop)),
          this.host.temp(),
        ];
        this.host.emit(`store ${this.host.llvm(loop)} ${held}, ptr ${frame}`);
        const loopTask = this.host.cString("__timerLoop");
        this.transfers().unwinding(
          `call ptr @fsh_rt_spawn(ptr ${poll}, ptr ${drop}, ptr ${dropOutput}, ptr ${frame}, i64 ${this.host.sizeOf(this.host.llvm(loop))}, i64 ${this.host.sizeOf(this.host.pollType(loop))}, ptr ${loopTask}, ptr null)`,
          task,
        );
        this.host.emit(`call void @fsh_rt_timeouts_task(ptr ${task})`);
        this.host.emit(`br label %${done}`);
        this.host.startBlock(skip);
        this.host.dispose(held, loop);
        this.host.emit(`br label %${done}`);
        this.host.startBlock(done);
        this.host.emit(`${block} = extractvalue ${DYN} ${callable}, 0`);
        this.host.emit(`${table} = extractvalue ${DYN} ${callable}, 1`);
        this.host.emit(`${narrow} = trunc i64 ${kind} to i32`);
        this.host.emit(
          `${id} = call i64 @fsh_rt_timeout_set(ptr ${block}, ptr ${table}, i64 ${ms}, i32 ${narrow})`,
        );
        return id;
      }
      // A file's future: the path, and a write's bytes, in its frame for the pool to take.
      if (this.host.tables.fileCalls.has(e)) {
        const future = this.host.typeAt(e) as FutureType;
        let frame = this.host.temp();
        const line5 = `${frame} = insertvalue ${this.host.llvm(future)} zeroinitializer, ptr ${this.transfers().owned(e.args[0]!)}, 1`;
        this.host.emit(line5);
        if (e.args.length > 1) {
          const next = this.host.temp();
          const line6 = `${next} = insertvalue ${this.host.llvm(future)} ${frame}, ${ARRAY} ${this.transfers().owned(e.args[1]!)}, 2`;
          this.host.emit(line6);
          frame = next;
        }
        return frame;
      }
      if (this.host.tables.clocks.has(e)) {
        const now = this.host.temp();
        const clock = this.host.tables.clocks.get(e);
        this.host.emit(
          clock === "Date.now"
            ? `${now} = call i64 @fsh_rt_date_now()`
            : `${now} = call double @fsh_rt_${clock === "Math.random" ? "math_random" : "performance_now"}()`,
        );
        return now;
      }
      if (this.host.tables.jsonCalls.get(e) === "stringify")
        return this.glueCode().stringifyCall(e);
      if (this.host.tables.jsonCalls.get(e) === "parse")
        return this.rendering().parseJsonCall(e);
      if (this.host.tables.parses.has(e))
        return this.numbers().parseCall(e, this.host.tables.parses.get(e)!);
      if (this.host.tables.asserts.has(e)) return this.numbers().assertCall(e);
      if (this.host.tables.panics.has(e))
        return this.numbers().explicitPanic(e, this.host.tables.panics.get(e)!);
      if (this.host.tables.fixedPrints.has(e)) {
        const text = this.numbers().toFixed(e);
        return this.transfers().chained(e, text, "string");
      }
      if (this.host.tables.precisionPrints.has(e)) {
        const name = this.host.tables.precisionPrints.get(e)!;
        const text = this.numbers().precisionText(e, name);
        return this.transfers().chained(e, text, "string");
      }
      if (this.host.tables.integerCalls.has(e))
        return this.numbers().integerMethodCall(e);
      if (this.host.tables.integerConversions.has(e))
        return this.numbers().integerConversion(e);
      if (this.host.tables.floatBits.has(e))
        return this.numbers().floatBits(e, this.host.tables.floatBits.get(e)!);
      if (
        this.host.tables.regexCalls.get(e) === "exec" ||
        this.host.tables.regexCalls.get(e) === "execAt"
      )
        return this.constants().regexExec(e);
      if (this.host.tables.regexStringCalls.has(e))
        return this.constants().regexString(
          e,
          this.host.tables.regexStringCalls.get(e)!,
        );
      if (
        this.host.tables.regexCalls.get(e) === "test" ||
        this.host.tables.regexCalls.get(e) === "testAt"
      ) {
        const re = this.host.value(
          (e.callee as Extract<Expr, { kind: "member" }>).object,
          false,
        );
        const code = this.constants().regexCode(re);
        const [found, yes] = [this.host.temp(), this.host.temp()];
        const text = this.host.value(e.args[0]!, false);
        const line7 =
          e.args.length > 1
            ? `${found} = call i32 @fsh_rt_regex_test_at(ptr ${code}, ptr ${text}, i64 ${this.host.value(e.args[1]!, false)})`
            : `${found} = call i32 @fsh_rt_regex_test(ptr ${code}, ptr ${text})`;
        this.host.emit(line7);
        this.host.emit(`${yes} = icmp ne i32 ${found}, 0`);
        return this.transfers().chained(e, yes, "boolean");
      }
      if (e.callee.kind === "ident" && e.callee.name === "fill length") {
        const n = this.host.value(e.args[0]!, false);
        if (!this.host.tables.lengthChecks.has(e)) return n;
        const [negative, fail, ok] = [
          this.host.temp(),
          this.host.label(),
          this.host.label(),
        ];
        this.host.emit(`${negative} = icmp slt i64 ${n}, 0`);
        this.host.emit(`br i1 ${negative}, label %${fail}, label %${ok}`);
        this.host.startBlock(fail);
        const panicPlace = this.host.where({ start: e.start, end: e.end });
        const line8 = `call void @fsh_rt_panic(ptr ${this.host.cString(`panicked at ${panicPlace}:\ninvalid array length\n`)})`;
        this.transfers().unwinding(line8);
        this.host.emit("unreachable");
        this.host.startBlock(ok);
        return n;
      }
      // A debug build's `dbg(x)` header: its place, then x as written.
      if (e.callee.kind === "ident" && e.callee.name === "dbg at") {
        const place = this.host.where({ start: e.start, end: e.end });
        const header = `[${place}] ${this.host.tables.dbgTexts.get(e) ?? ""} =`;
        return this.host.text(header);
      }
      // The group a `taskGroup` call hands its closure.
      if (e.callee.kind === "ident" && e.callee.name === "task group") {
        const made = this.host.temp();
        if (e.args.length === 0) {
          this.host.emit(`${made} = call ptr @fsh_rt_group_new(i64 0)`);
          return made;
        }
        const n = this.host.value(e.args[0]!, false);
        const [small, fail, ok] = [
          this.host.temp(),
          this.host.label(),
          this.host.label(),
        ];
        this.host.emit(`${small} = icmp slt i64 ${n}, 1`);
        this.host.emit(`br i1 ${small}, label %${fail}, label %${ok}`);
        this.host.startBlock(fail);
        const at = this.host.where({
          start: e.args[0]!.start,
          end: e.args[0]!.end,
        });
        const reason = this.host.cString(
          `panicked at ${at}:\nmaxConcurrent must be at least 1\n`,
        );
        this.transfers().unwinding(`call void @fsh_rt_panic(ptr ${reason})`);
        this.host.emit("unreachable");
        this.host.startBlock(ok);
        this.host.emit(`${made} = call ptr @fsh_rt_group_new(i64 ${n})`);
        return made;
      }
      // `taskGroup(...)`: its closure's future moves into the group's, with the awaiter's handle
      // to the group the closure was called with, which its frame holds first after its captures.
      if (this.host.tables.groupCalls.has(e)) {
        const t = this.host.typeAt(e) as FutureType;
        const body = this.host.tables.typing.groupOf.get(t)!.body;
        const thrown = this.host.tables.typing.rec(t).throws;
        const held = this.transfers().owned(e.args[0]!);
        const [group, moved, made] = [
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
        ];
        this.host.emit(
          `${group} = extractvalue ${this.host.llvm(body)} ${held}, 2`,
        );
        const room =
          thrown !== undefined
            ? this.host.sizeOf(this.host.llvm(thrown))
            : "-1";
        const dropError =
          thrown !== undefined && this.host.needsDrop(thrown)
            ? this.dynamic().elementDrop(thrown)
            : "null";
        this.host.emit(
          `call void @fsh_rt_group_scope(ptr ${group}, i64 ${room}, ptr ${dropError})`,
        );
        this.host.emit(
          `${moved} = insertvalue ${this.host.llvm(t)} zeroinitializer, ${this.host.llvm(body)} ${held}, 1`,
        );
        this.host.emit(
          `${made} = insertvalue ${this.host.llvm(t)} ${moved}, ptr ${group}, 2`,
        );
        return made;
      }
      // `spawn(p)`: the future's frame moves into a new task, whose handle this gives.
      if (
        e.callee.kind === "ident" &&
        (e.callee.name === "spawn" ||
          e.callee.name === "timer spawn" ||
          e.callee.name === "blocking spawn")
      ) {
        const future = this.host.valueType(e.args[0]!) as FutureType;
        const [poll, drop, dropOutput] = this.host.taskGlue(future, true);
        const [frame, task] = [
          this.host.alloca(this.host.llvm(future)),
          this.host.temp(),
        ];
        this.spawnInto(e.args[0]!, future, frame);
        const how = e.callee.name;
        const spawning =
          how === "spawn"
            ? "fsh_rt_spawn"
            : how === "timer spawn"
              ? "fsh_rt_spawn_now"
              : how === "blocking spawn"
                ? "fsh_rt_spawn_blocking"
                : undefined;
        const [taskName, taskSite] = [
          this.host.taskName(future),
          this.host.taskSite({ start: e.start, end: e.end }),
        ];
        this.transfers().unwinding(
          `call ptr @${spawning!}(ptr ${poll}, ptr ${drop}, ptr ${dropOutput}, ptr ${frame}, i64 ${this.host.sizeOf(this.host.llvm(future))}, i64 ${this.host.sizeOf(this.host.pollType(future))}, ptr ${taskName}, ptr ${taskSite})`,
          task,
        );
        if (!this.host.typed(e)) {
          const part = {
            v: task,
            type: this.host.tables.typing.handleType(
              this.host.tables.typing.rec(future).gives,
              this.host.tables.typing.rec(future).throws,
            ),
          };
          this.host.pending.push(part);
        }
        return task;
      }
      // `sleep(ms)`'s future holds the delay until its first poll makes it a deadline.
      if (e.callee.kind === "ident" && e.callee.name === "sleep") {
        const future = (this.host.typeAt(e) ?? SLEEP) as FutureType;
        const made = this.host.temp();
        const line10 = `${made} = insertvalue ${this.host.llvm(future)} zeroinitializer, i64 ${this.host.value(e.args[0]!, false)}, 1`;
        this.host.emit(line10);
        return this.host.signalled(e, future, made);
      }
      // `yieldNow()`'s future is its one state, not yet polled.
      if (e.callee.kind === "ident" && e.callee.name === "yieldNow")
        return "zeroinitializer";
      if (e.callee.kind === "ident" && e.callee.name === "cString") {
        const operand2 = this.host.value(e.args[0]!, false);
        return this.host.forC(operand2, e);
      }
      if (
        e.callee.kind === "ident" &&
        (e.callee.name === "copyFrom" || e.callee.name === "viewFrom")
      )
        return this.fromPointer(e, e.callee.name === "viewFrom");
      if (
        e.callee.kind === "ident" &&
        e.callee.name === "shared" &&
        this.host.localAt(e.callee) === undefined
      ) {
        // Made as its own type, which the caller converts to a wider one, as a union with null.
        // Nothing reads the value of a statement, so its type isn't kept.
        const own = this.host.typeAt(e) as SharedType | undefined;
        if (own !== undefined) return this.dynamic().sharedNew(e, own);
        const holds = this.host.tables.typing.lower(
          this.host.valueType(e.args[0]!),
        );
        const type = this.host.tables.typing.sharedType(holds);
        const made = this.dynamic().sharedNew(e, type);
        this.host.pending.push({ v: made, type });
        return made;
      }
      // `TcpListener.bind` and `TcpStream.connect` make a future holding the address, and the Unix
      // ones the path in the host's place; connect's frame also keeps the socket while it connects.
      if (
        e.callee.kind === "member" &&
        e.callee.object.kind === "ident" &&
        [
          "TcpListener",
          "TcpStream",
          "UnixListener",
          "UnixStream",
          "UdpSocket",
        ].includes(e.callee.object.name) &&
        !this.host.typed(e.callee.object)
      ) {
        const future = this.host.typeAt(e) as FutureType;
        const first =
          this.host.tables.typing.leafOf.get(future)!.method === "connect"
            ? 2
            : 1;
        const [host, made] = [
          this.transfers().owned(e.args[0]!),
          this.host.temp(),
        ];
        this.host.emit(
          `${made} = insertvalue ${this.host.llvm(future)} zeroinitializer, ptr ${host}, ${first}`,
        );
        if (
          onPath(
            this.host.tables.typing,
            this.host.tables.typing.leafOf.get(future)!.of,
          )
        )
          return this.host.signalled(e, future, made);
        const [port, frame] = [
          this.host.value(e.args[1]!, false),
          this.host.temp(),
        ];
        this.host.emit(
          `${frame} = insertvalue ${this.host.llvm(future)} ${made}, i64 ${port}, ${first + 1}`,
        );
        return this.host.signalled(e, future, frame);
      }
      if (
        e.callee.kind === "member" &&
        e.callee.object.kind === "ident" &&
        e.callee.object.name === "JsValue" &&
        e.callee.name === "from" &&
        !this.host.typed(e.callee.object)
      )
        return this.jsValues().jsFrom(e);
      if (
        e.callee.kind === "member" &&
        e.callee.object.kind === "ident" &&
        e.callee.object.name === "AbortSignal" &&
        !this.host.typed(e.callee.object)
      ) {
        const made = this.host.temp();
        if (e.callee.name === "any") {
          const line11 = `${made} = call ptr @fsh_rt_signal_any(${this.cells().signalList(e.args[0]!)})`;
          this.host.emit(line11);
        } else if (e.callee.name === "abort") {
          const reason =
            e.args.length > 0 ? this.host.value(e.args[0]!, false) : "null";
          this.host.emit(
            `${made} = call ptr @fsh_rt_signal_aborted_new(ptr ${reason})`,
          );
        } else {
          const line12 = `${made} = call ptr @fsh_rt_signal_timeout(i64 ${this.host.value(e.args[0]!, false)})`;
          this.host.emit(line12);
        }
        if (!this.host.typed(e)) {
          const part2 = {
            v: made,
            type: this.host.tables.typing.blockType("AbortSignal"),
          };
          this.host.pending.push(part2);
        }
        return made;
      }
      if (
        e.callee.kind === "ident" &&
        e.callee.name === "__holdsFloat" &&
        !this.host.called(e)
      ) {
        const { v, key: held } = this.read(e.args[0]!);
        const union = held as UnionType;
        const tag = new Conversions(this.host).unionTag(v, union);
        const members = this.host.tables.typing.rec(union).members.slice();
        let found = "false";
        for (let i: usize = 0; i < members.length; i++) {
          if (!isFloat(this.host.tables.typing.plainOf(members[i]!))) continue;
          const [is, either] = [this.host.temp(), this.host.temp()];
          this.host.emit(`${is} = icmp eq i32 ${tag}, ${i}`);
          this.host.emit(`${either} = or i1 ${found}, ${is}`);
          found = either;
        }
        return found;
      }
      if (
        e.callee.kind === "ident" &&
        e.callee.name === "__keyHash" &&
        !this.host.called(e)
      ) {
        const { v, key } = this.read(e.args[0]!);
        const bits = this.cells().keyBits(v, key);
        const strings = this.host.tables.typing.lower(key) === "string" ? 1 : 0;
        const made = this.host.temp();
        if (simpleKey(this.host.tables.typing, key))
          this.host.emit(
            `${made} = call i64 @fsh_rt_key_hash(i64 ${bits}, i32 ${strings})`,
          );
        else {
          const [hash] = this.cells().keyFunctions(key);
          this.host.emit(
            `${made} = call i64 @fsh_rt_key_hash_by(i64 ${bits}, ptr ${hash})`,
          );
        }
        return made;
      }
      if (
        e.callee.kind === "ident" &&
        e.callee.name === "nowMs" &&
        !this.host.called(e)
      ) {
        const made = this.host.temp();
        this.host.emit(`${made} = call i64 @fsh_rt_now_ms()`);
        return made;
      }
      if (
        e.callee.kind === "ident" &&
        e.callee.name === "shutdownSignal" &&
        !this.host.called(e)
      ) {
        const made = this.host.temp();
        this.host.emit(`${made} = call ptr @fsh_rt_signal_shutdown()`);
        if (!this.host.typed(e)) {
          const part3 = {
            v: made,
            type: this.host.tables.typing.blockType("AbortSignal"),
          };
          this.host.pending.push(part3);
        }
        return made;
      }
      if (
        e.callee.kind === "ident" &&
        e.callee.name === "__htmlStylesheet" &&
        !this.host.called(e)
      ) {
        const sheet = this.host.stylesheet();
        return this.host.text(sheet);
      }
      if (
        e.callee.kind === "ident" &&
        e.callee.name === "__budgetSignal" &&
        !this.host.called(e)
      ) {
        const budget = this.host.value(e.args[0]!, false);
        const made = this.host.temp();
        this.host.emit(
          `${made} = call ptr @fsh_rt_budget_signal(i64 ${budget})`,
        );
        if (!this.host.typed(e))
          this.host.pending.push({
            v: made,
            type: this.host.tables.typing.blockType("AbortSignal"),
          });
        return made;
      }
      if (
        e.callee.kind === "ident" &&
        e.callee.name === "unixUnlink" &&
        !this.host.called(e)
      ) {
        const line13 = `call void @fsh_rt_unix_unlink(ptr ${this.host.value(e.args[0]!, false)})`;
        this.host.emit(line13);
        return undefined;
      }
      if (
        e.callee.kind === "ident" &&
        e.callee.name === "httpDate" &&
        !this.host.called(e)
      ) {
        const made = this.host.temp();
        this.host.emit(`${made} = call ptr @fsh_rt_http_date()`);
        if (!this.host.typed(e))
          this.host.pending.push({ v: made, type: "string" });
        return made;
      }
      if (
        e.callee.kind === "ident" &&
        e.callee.name === "utf8Encode" &&
        !this.host.called(e)
      ) {
        const [bytes, made] = [this.host.alloca(ARRAY), this.host.temp()];
        const line14 = `call void @fsh_rt_utf8_encode(ptr ${bytes}, ptr ${this.host.value(e.args[0]!, false)})`;
        this.host.emit(line14);
        this.host.emit(`${made} = load ${ARRAY}, ptr ${bytes}`);
        return made;
      }
      if (
        e.callee.kind === "ident" &&
        e.callee.name === "utf8Decode" &&
        !this.host.called(e)
      ) {
        const made = this.host.temp();
        const line15 = `${made} = call ptr @fsh_rt_utf8_decode(ptr ${this.host.value(e.args[0]!, false)})`;
        this.host.emit(line15);
        return made;
      }
      if (e.callee.kind === "ident" && e.callee.name === "fromCString") {
        const made = this.host.temp();
        const line16 = `call ptr @fsh_rt_str_from_cstring(ptr ${this.host.value(e.args[0]!, false)})`;
        this.transfers().unwinding(line16, made);
        if (!this.host.typed(e))
          this.host.pending.push({ v: made, type: "string" });
        return made;
      }
      // `Rc.ptrEq(a, b)` is given each Rc borrowed, a pointer to its handle.
      if (
        e.callee.kind === "member" &&
        e.callee.object.kind === "ident" &&
        e.callee.object.name === "Rc" &&
        !this.host.typed(e.callee.object)
      ) {
        const [a, b, result] = [
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
        ];
        const line17 = `${a} = load ptr, ptr ${this.host.value(e.args[0]!, false)}`;
        this.host.emit(line17);
        const line18 = `${b} = load ptr, ptr ${this.host.value(e.args[1]!, false)}`;
        this.host.emit(line18);
        this.host.emit(`${result} = icmp eq ptr ${a}, ${b}`);
        return result;
      }
      if (e.callee.kind === "member" && this.host.tables.bigWraps.has(e)) {
        const bits = this.host.value(e.args[0]!, false);
        let big = this.host.value(e.args[1]!, false);
        if (this.host.isRef(this.host.valueType(e.args[1]!))) {
          const at = big;
          big = this.host.temp();
          this.host.emit(`${big} = load ptr, ptr ${at}`);
        }
        const made = this.host.temp();
        const line = `call ptr @fsh_rt_big_as_n(ptr ${big}, i64 ${bits}, i32 ${e.callee.name === "asIntN" ? 1 : 0}, ptr ${this.panicAt({ start: e.start, end: e.end })})`;
        this.transfers().unwinding(line, made);
        if (!this.host.typed(e))
          this.host.pending.push({ v: made, type: "bigint" });
        return made;
      }
      if (e.callee.kind === "member" && this.host.tables.symbolCalls.has(e)) {
        if (e.callee.name === "for") {
          const rawKey = this.host.value(e.args[0]!, false);
          const key = this.host.convert(
            rawKey,
            this.host.valueType(e.args[0]!),
            "string",
          );
          const made = this.host.temp();
          this.host.emit(`${made} = call i64 @fsh_rt_symbol_for(ptr ${key})`);
          return made;
        }
        let sym = this.host.value(e.args[0]!, false);
        if (this.host.isRef(this.host.valueType(e.args[0]!))) {
          const at = sym;
          sym = this.host.temp();
          this.host.emit(`${sym} = load i64, ptr ${at}`);
        }
        const [raw, none, result] = [
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
        ];
        this.host.emit(`${raw} = call ptr @fsh_rt_symbol_key_for(i64 ${sym})`);
        this.host.emit(`${none} = icmp eq ptr ${raw}, null`);
        const option = this.host.tables.typing.unionType(["string", "null"]);
        const line = `${result} = select i1 ${none}, ${this.host.llvm(option)} ${this.host.convert("zeroinitializer", "null", option)}, ${this.host.llvm(option)} ${this.host.convert(raw, "string", option)}`;
        this.host.emit(line);
        if (!this.host.typed(e))
          this.host.pending.push({ v: result, type: option });
        return result;
      }
      if (e.callee.kind === "ident" && this.host.tables.symbolCalls.has(e)) {
        const made = this.host.temp();
        if (e.args.length === 0) {
          this.host.emit(
            `${made} = call i64 @fsh_rt_symbol_new(i32 0, ptr null)`,
          );
          return made;
        }
        const arg: Ref<Expr> = e.args[0]!;
        const argType = this.host.tables.typing.lower(this.host.valueType(arg));
        if (argType === "null") {
          this.host.value(arg, false);
          this.host.emit(
            `${made} = call i64 @fsh_rt_symbol_new(i32 0, ptr null)`,
          );
          return made;
        }
        const v = this.host.value(arg, false);
        if (
          argType === "string" ||
          (typeof argType !== "string" &&
            (this.host.tables.typing.rec(argType).kind === "literal" ||
              this.host.tables.typing.rec(argType).kind === "pattern"))
        ) {
          const text = this.host.convert(v, this.host.valueType(arg), "string");
          this.host.emit(
            `${made} = call i64 @fsh_rt_symbol_new(i32 1, ptr ${text})`,
          );
          return made;
        }
        if (isNumeric(argType)) {
          const text = this.host.written(v, argType);
          this.host.emit(
            `${made} = call i64 @fsh_rt_symbol_new(i32 1, ptr ${text})`,
          );
          return made;
        }
        let u = new Conversions(this.host).branch(
          v,
          argType as UnionType,
          "symbol",
        );
        for (let i: usize = 0; i < u.members.length; i++) {
          const m = u.members[i]!;
          if (m === "null") {
            this.host.startBlock(u.cases[i]!);
            const id = this.host.temp();
            this.host.emit(
              `${id} = call i64 @fsh_rt_symbol_new(i32 0, ptr null)`,
            );
            new Conversions(this.host).armDone(u, "symbol", id);
          } else {
            const part = new Conversions(this.host).arm(
              u,
              i,
              v,
              argType as UnionType,
            );
            const text = this.host.convert(part, m, "string");
            const id = this.host.temp();
            this.host.emit(
              `${id} = call i64 @fsh_rt_symbol_new(i32 1, ptr ${text})`,
            );
            new Conversions(this.host).armDone(u, "symbol", id);
          }
        }
        return new Conversions(this.host).joined(u, "symbol");
      }
      if (
        e.callee.kind === "member" &&
        (e.callee.name === "toString" || e.callee.name === "valueOf") &&
        this.host.referent(this.host.valueType(e.callee.object)) === "symbol"
      ) {
        let sym = this.host.value(e.callee.object, false);
        if (this.host.isRef(this.host.valueType(e.callee.object))) {
          const at = sym;
          sym = this.host.temp();
          this.host.emit(`${sym} = load i64, ptr ${at}`);
        }
        if (e.callee.name === "valueOf")
          return this.transfers().chained(e, sym, "symbol");
        const made = this.host.temp();
        this.host.emit(
          `${made} = call ptr @fsh_rt_symbol_to_string(i64 ${sym})`,
        );
        if (!this.host.typed(e))
          this.host.pending.push({ v: made, type: "string" });
        return this.transfers().chained(e, made, "string");
      }
      if (
        e.callee.kind === "member" &&
        this.host.kindOf(this.host.valueType(e.callee.object)) === "pointer"
      )
        return this.cells().pointerCall(e, e.callee);
      if (
        e.callee.kind === "member" &&
        this.host.kindOf(
          this.host.referent(this.host.valueType(e.callee.object)),
        ) === "interior"
      )
        return this.cells().atomicCall(e, e.callee);
      if (
        e.callee.kind === "member" &&
        (e.callee.name === "set" || e.callee.name === "setAt") &&
        this.host.tables.jsAccessors.has(e)
      )
        return this.jsValues().jsWrite(e, e.callee);
      if (
        e.callee.kind === "member" &&
        e.callee.name !== "clone" &&
        this.host.kindOf(
          this.host.referent(this.host.valueType(e.callee.object)),
        ) === "block"
      )
        return this.dynamic().blockCall(e, e.callee);
      if (this.host.tables.dynCalls.has(e))
        return this.dynamic().dynCall(e, e.callee);
      if (
        e.callee.kind === "member" &&
        (e.callee.name === "downgrade" || e.callee.name === "upgrade") &&
        this.host.kindOf(
          this.host.referent(this.host.valueType(e.callee.object)),
        ) === "shared"
      )
        return this.dynamic().countedCall(e, e.callee);
      if (
        e.callee.kind === "member" &&
        (e.callee.name === "update" || e.callee.name === "read") &&
        this.host.kindOf(
          this.host.referent(this.host.valueType(e.callee.object)),
        ) === "shared"
      ) {
        const t = this.host.referent(
          this.host.valueType(e.callee.object),
        ) as SharedType;
        const block = this.host.temp();
        const line19 = `${block} = load ptr, ptr ${this.host.receiver(e.callee.object, false)}`;
        this.host.emit(line19);
        this.dynamic().notDisposing(e, t, block);
        const lock = this.host.temp();
        const line20 = `${lock} = getelementptr ${this.dynamic().sharedBlock(t)}, ptr ${block}, i32 0, i32 1`;
        this.host.emit(line20);
        const interiorType2 = this.host.tables.typing.interiorType(
          "Lock",
          this.host.tables.typing.rec(t).of,
        );
        return this.dynamic().lockUpdate(
          e,
          interiorType2,
          lock,
          this.host.tables.typing.rec(t).which === "Rc",
        );
      }
      // `BigInt(x)`: a new bigint of an integer, extended to 128 bits by its sign.
      if (
        e.callee.kind === "ident" &&
        e.callee.name === "BigInt" &&
        !this.host.called(e)
      ) {
        const from = this.host.valueType(e.args[0]!);
        const v = this.host.value(e.args[0]!, false);
        if (from === "bigint") return this.host.copied(v, from);
        const { bits, signed } = integerInfo(from as Integer);
        let wide = v;
        if (bits < 128) {
          wide = this.host.temp();
          this.host.emit(
            `${wide} = ${signed ? "sext" : "zext"} i${bits} ${v} to i128`,
          );
        }
        const made = this.host.temp();
        this.host.emit(
          signed
            ? `${made} = call ptr @fsh_rt_big_from_i128(i128 ${wide})`
            : `${made} = call ptr @fsh_rt_big_from_u128(i128 ${wide}, i32 0)`,
        );
        if (!this.host.typed(e))
          this.host.pending.push({ v: made, type: "bigint" });
        return made;
      }
      if (
        e.callee.kind === "member" &&
        e.callee.name === "toString" &&
        isNumeric(
          this.host.tables.typing.lower(this.host.valueType(e.callee.object)),
        )
      ) {
        const text = this.numbers().numberText(e);
        return this.transfers().chained(e, text, "string");
      }
      if (
        e.callee.kind === "member" &&
        e.callee.name === "toString" &&
        this.host.referent(this.host.valueType(e.callee.object)) === "bigint"
      ) {
        const radix =
          e.args.length > 0 ? this.host.value(e.args[0]!, false) : "10";
        const made = this.host.temp();
        let big = this.host.value(e.callee.object, false);
        if (this.host.isRef(this.host.valueType(e.callee.object))) {
          const at = big;
          big = this.host.temp();
          this.host.emit(`${big} = load ptr, ptr ${at}`);
        }
        const line21 = `call ptr @fsh_rt_big_to_string(ptr ${big}, i64 ${radix}, ptr ${this.panicAt({ start: e.start, end: e.end })})`;
        this.transfers().unwinding(line21, made);
        if (!this.host.typed(e))
          this.host.pending.push({ v: made, type: "string" });
        return this.transfers().chained(e, made, "string");
      }
      // `String(x)`: a number's new string, or another reference to a string. Used as a
      // statement, the call has no type of its own, and the string drops after it.
      if (e.callee.kind === "ident" && e.callee.name === "String") {
        const operand3 = this.host.value(e.args[0]!, false);
        const v = this.host.written(operand3, this.host.valueType(e.args[0]!));
        const made =
          this.host.pending.at(-1)?.v === v
            ? this.host.pending.pop()
            : undefined;
        const result = made !== undefined ? v : this.host.copied(v, "string");
        if (!this.host.typed(e))
          this.host.pending.push({ v: result, type: "string" });
        return result;
      }
      if (
        e.callee.kind === "member" &&
        e.callee.name !== "clone" &&
        this.host.valueType(e.callee.object) === "string"
      )
        return this.stringCall(e, e.callee);
      if (
        e.callee.kind === "member" &&
        e.callee.name !== "clone" &&
        isArray(this.host.tables.typing, this.host.valueType(e.callee.object))
      )
        return this.arrays().arrayCall(e, e.callee);
      if (
        e.callee.kind === "member" &&
        e.callee.name !== "clone" &&
        this.host.kindOf(this.host.valueType(e.callee.object)) === "map"
      )
        return this.cells().mapCall(e, e.callee);
      const receiver =
        e.callee.kind === "member"
          ? this.host.recOf(this.host.valueType(e.callee.object))
          : undefined;
      if (
        e.callee.kind === "member" &&
        receiver !== undefined &&
        receiver.kind === "generator" &&
        receiver.async === true
      ) {
        const made = this.host.temp();
        const get10 = this.host.typeAt(e)!;
        const sent =
          receiver.sends !== undefined && e.args.length > 0
            ? this.transfers().owned(e.args[0]!)
            : undefined;
        const held = this.host.receiver(e.callee.object, false);
        const frame = this.host.temp();
        this.host.emit(`${frame} = load ptr, ptr ${held}`);
        if (receiver.sends !== undefined)
          this.statements().sendInto(
            this.host.valueType(e.callee.object) as GeneratorType,
            frame,
            sent,
          );
        const line22 = `${made} = insertvalue ${this.host.llvm(get10)} zeroinitializer, ptr ${frame}, 1`;
        this.host.emit(line22);
        return made;
      }
      const generator =
        e.callee.kind === "member"
          ? this.host.recOf(this.host.valueType(e.callee.object))
          : undefined;
      if (e.callee.kind === "member" && generator?.kind === "generator") {
        const sent =
          e.args.length > 0 ? this.transfers().owned(e.args[0]!) : undefined;
        const receiver2 = this.host.receiver(e.callee.object, false);
        const resumed = this.host.valueType(e.callee.object) as GeneratorType;
        const result =
          e.callee.name === "return"
            ? this.statements().closeGenerator(resumed, receiver2, e, sent)
            : e.callee.name === "throw"
              ? this.statements().throwGenerator(resumed, receiver2, e, sent!)
              : this.statements().resume(resumed, receiver2, e, sent);
        const type = this.host.tables.typing.nextResult(
          generator.yields,
          generator.returns,
        );
        if (!this.host.typed(e) && this.host.needsDrop(type))
          this.host.pending.push({ v: result, type });
        return this.transfers().chained(e, result, type);
      }
      // The compiler's `clone()`: a copy holding another reference to what the value owns.
      const object: Ref<Expr> = (e.callee as Extract<Expr, { kind: "member" }>)
        .object;
      // A link of an optional chain has already read what the Option holds.
      const from = this.host.unwraps(object)
        ? this.host.valueType(object)
        : this.host.typeAt(object)!;
      const held = this.host.isRef(from)
        ? this.host.tables.typing.rec(from as RefType).to
        : from;
      const dyn = isDyn(this.host.tables.typing, held);
      const type = this.host.typed(e) && !dyn ? this.host.typeAt(e)! : held;
      let copy: string;
      if (dyn)
        copy = this.dynamic().dynCloned({ start: e.start, end: e.end }, object);
      else {
        const operand = this.host.value(object, false);
        copy = this.transfers().copiedAs(operand, from, type);
      }
      if (!this.host.typed(e) && this.host.needsDrop(type))
        this.host.pending.push({ v: copy, type });
      return dyn ? this.transfers().chained(e, copy, type) : copy;
    }
    const before = this.host.spills.length;
    // A nested function calling itself runs with the captures it was called with.
    let pointer: string | undefined;
    if (this.host.bodyAt(target).closure !== undefined) {
      pointer = this.host.tables.selfCalls.has(e)
        ? "%env"
        : this.host.tree().envOf(e.id) !== undefined
          ? this.invocation().envFor(target, this.host.tree().envOf(e.id)!.env)
          : this.host.inst(target).generator === undefined &&
              this.host.inst(target).future === undefined &&
              this.host.fresh(e.callee) &&
              !this.host.unwraps(e.callee)
            ? this.host.calledClosure(e.callee)
            : this.host.receiver(e.callee, false);
    } else {
      const method = this.host.bodyAt(target).self !== undefined;
      pointer =
        method && e.callee.kind === "member"
          ? this.invocation().thisPointer(target, e.callee.object)
          : method && e.callee.kind === "super"
            ? this.invocation().thisPointer(target, e.callee)
            : undefined;
    }
    const mine = this.host.spills.splice(before as i64);
    // A closure may take fewer parameters than the function type it was given as.
    const chosen3 =
      this.host.bodyAt(target).closure !== undefined
        ? this.host.bodyAt(target).params.length
        : e.args.length;
    let values = this.argValues(
      e.args,
      target,
      chosen3,
      !this.host.shares.has(target),
    );
    const lends = this.host.lentMarks.splice(0);
    // Calling a generator or async function makes its frame, holding the arguments, ready to start.
    const generator = this.host.inst(target).generator;
    const machine: GeneratorType | FutureType | undefined =
      generator !== undefined ? generator : this.host.inst(target).future;
    if (machine !== undefined) {
      const shape = this.host.frameType(machine);
      let frame = "zeroinitializer";
      // An async arrow's frame starts with its own copy of the closure, and an async method's
      // with its object, then the arguments.
      const method =
        this.host.bodyAt(target).self !== undefined &&
        !this.host.bodyAt(target).self!.constructor;
      const first =
        this.host.bodyAt(target).closure !== undefined || method === true
          ? 2
          : 1;
      // The frame takes the call's spilled receiver, which then drops nothing of its own.
      for (const m of mine) this.transfers().unpend(m.v, m.type);
      const inPlace =
        into !== undefined || this.host.tables.typing.heldFrame(machine);
      let selfVal = "";
      let selfLlvm = "";
      if (method === true) {
        const owns = this.host.bodyAt(target).self!.owned;
        let self: string;
        if (owns === true) {
          const part6 = this.host.bodyAt(target).self!.type;
          self = this.futures().unstash(pointer!, part6);
          // A base's method leaves the fields a class extending it adds.
          for (const { slot, type } of mine) {
            if (type === part6) continue;
            const rest = this.futures().unstash(slot, type);
            this.host.dispose(rest, type);
          }
        } else {
          self = pointer!;
        }
        const selfType =
          owns === true ? this.host.bodyAt(target).self!.type : undefined;
        selfLlvm = selfType !== undefined ? this.host.llvm(selfType) : "ptr";
        selfVal = self;
        if (!inPlace) {
          const next = this.host.temp();
          const line27 = `${next} = insertvalue ${shape} ${frame}, ${selfLlvm} ${selfVal}, 1`;
          this.host.emit(line27);
          frame = next;
        }
      }
      let envVal = "";
      let envLlvm = "";
      if (this.host.bodyAt(target).closure !== undefined) {
        const env = this.host.temp();
        const part9 = this.host.inst(target).closure!;
        const line28 = `${env} = load ${this.host.llvm(part9)}, ptr ${pointer!}`;
        this.host.emit(line28);
        const part7 = this.host.inst(target).closure!;
        const part10 = this.host.inst(target).closure!;
        // One that runs once moves what it holds into its frame, leaving the closure empty.
        const moves =
          this.host.tables.typing.rec(part7).once !== undefined &&
          (this.host.fresh(e.callee) ||
            this.host.tree().consumes(e.callee.id));
        if (moves)
          this.host.emit(
            `store ${this.host.llvm(part7)} zeroinitializer, ptr ${pointer!}`,
          );
        // Copy before memset/GEP stores so nothing between memset and the final store can unwind.
        envVal = moves ? env : this.host.copied(env, part7);
        envLlvm = this.host.llvm(part10);
        if (!inPlace) {
          const next = this.host.temp();
          const line23 = `${next} = insertvalue ${shape} ${frame}, ${envLlvm} ${envVal}, 1`;
          this.host.emit(line23);
          frame = next;
        }
      }
      if (inPlace) {
        let dest: string;
        if (into !== undefined) {
          dest = into;
        } else {
          dest = this.host.temp();
          this.host.emit(
            `${dest} = call ptr @fsh_rt_alloc(i64 ${this.host.sizeOf(shape)})`,
          );
        }
        this.host.intrinsics.add(
          "declare void @llvm.memset.p0.i64(ptr, i8, i64, i1)",
        );
        this.host.emit(
          `call void @llvm.memset.p0.i64(ptr ${dest}, i8 0, i64 ${this.host.sizeOf(shape)}, i1 false)`,
        );
        if (method === true) {
          const slot = this.host.temp();
          this.host.emit(
            `${slot} = getelementptr ${shape}, ptr ${dest}, i32 0, i32 1`,
          );
          this.host.emit(`store ${selfLlvm} ${selfVal}, ptr ${slot}`);
        }
        if (this.host.bodyAt(target).closure !== undefined) {
          const slot = this.host.temp();
          this.host.emit(
            `${slot} = getelementptr ${shape}, ptr ${dest}, i32 0, i32 1`,
          );
          this.host.emit(`store ${envLlvm} ${envVal}, ptr ${slot}`);
        }
        // A comptime parameter's field is left for the body, which knows its value, to fill.
        let field: usize = 0;
        for (const v of values) {
          while (
            field < this.host.bodyAt(target).params.length &&
            this.host.bodyAt(target).params[field]!.comptime
          )
            field++;
          const slot = this.host.temp();
          this.host.emit(
            `${slot} = getelementptr ${shape}, ptr ${dest}, i32 0, i32 ${field + (first as usize)}`,
          );
          this.host.emit(`store ${v}, ptr ${slot}`);
          field++;
        }
        if (into !== undefined) return dest;
        frame = dest;
      } else {
        // A comptime parameter's field is left for the body, which knows its value, to fill.
        let field: usize = 0;
        for (const v of values) {
          while (
            field < this.host.bodyAt(target).params.length &&
            this.host.bodyAt(target).params[field]!.comptime
          )
            field++;
          const next = this.host.temp();
          this.host.emit(
            `${next} = insertvalue ${shape} ${frame}, ${v}, ${field + (first as usize)}`,
          );
          frame = next;
          field++;
        }
      }
      // An async nested function calling itself gives its new frame boxed, as the checker typed it.
      if (this.host.tables.selfCalls.has(e) && generator === undefined)
        return this.dynamic().box(
          frame,
          machine,
          this.host.typeAt(e)! as DynType,
        );
      if (!this.host.typed(e))
        this.host.pending.push({ v: frame, type: machine });
      return this.transfers().chained(e, frame, machine);
    }
    // The call takes the copy; what it leaves, the parts of a derived instance its base's
    // method doesn't drop, is dropped once it returns or raises.
    for (const m of mine) this.transfers().unpend(m.v, m.type);
    // A function compiled once for every closure it is given takes each as its address and its
    // body's code, and leaves dropping it to the caller.
    const share = this.host.shares.get(target);
    let lent: { slot: string; type: Type }[] = [];
    if (share !== undefined)
      for (const [k, code] of share.code) {
        const a: Ref<Expr> = e.args[k]!;
        if (this.host.pairOf(a) !== undefined) {
          values[k] = values[k]!.replace(/^.*? (%\S+)$/, `${PAIR} $1`);
          continue;
        }
        const type = this.host.valueType(a);
        const v = values[k]!.slice((this.host.llvm(type).length + 1) as i64);
        const slot = this.host.alloca(this.host.llvm(type));
        this.host.emit(`store ${this.host.llvm(type)} ${v}, ptr ${slot}`);
        const [half, both] = [this.host.temp(), this.host.temp()];
        this.host.emit(`${half} = insertvalue ${PAIR} undef, ptr ${slot}, 0`);
        const named =
          code === undefined
            ? undefined
            : this.host.tables.arenas.instanceOf(code).id;
        const line24 = `${both} = insertvalue ${PAIR} ${half}, ptr ${named === undefined ? "null" : this.host.valueSymbol(named)}, 1`;
        this.host.emit(line24);
        values[k] = `${PAIR} ${both}`;
        lent.push({ slot, type });
      }
    const leftovers =
      mine.length === 0 && lent.length === 0
        ? undefined
        : (cg: Mut<H>) => {
            for (const { slot, type } of mine) {
              const unstash2 = new Futures(cg).unstash(slot, type);
              cg.dispose(unstash2, type);
            }
            for (const { slot, type } of lent) {
              const unstash3 = new Futures(cg).unstash(slot, type);
              cg.dispose(unstash3, type);
            }
          };
    if (this.host.bodyAt(target).variadic === true) {
      const fixed = this.host.inst(target).signature!.length;
      for (let k = fixed; k < values.length; k++)
        values[k] = this.promoted(values[k]!, this.host.valueType(e.args[k]!));
    }
    const chosen2 =
      share !== undefined ? this.host.valueSymbol(share.template) : undefined;
    const result = this.transfers().invoke(
      target,
      pointer,
      values,
      exprKey(e),
      new Hooks<H>(leftovers, undefined),
      chosen2,
      lends,
    );
    // A call through a type parameter returns what its bound's method declares.
    if (result !== undefined && result !== "" && this.host.typed(e)) {
      const part8 = this.host.inst(target).returns;
      const get6 = this.host.typeAt(e)!;
      return this.transfers().resultAs(result, part8, get6, {
        start: e.start,
        end: e.end,
      });
    }
    return result;
  }

  // The C function C calls through a pointer to a Fish function, made once: it takes its
  // arguments as C passes them and calls the function. A panic can't unwind into C, so one that
  // reaches it aborts, its message already printed.
  // Populates a spawned future's frame directly in-place when `arg` is a direct async call,
  // avoiding building and storing a large SSA frame aggregate by value.
  spawnInto(
    this: Mut<this>,
    arg: Ref<Expr>,
    future: FutureType,
    frame: string,
  ): void {
    if (
      arg.kind === "call" &&
      !this.host.tables.typing.heldFrame(future) &&
      !this.host.tables.selfCalls.has(arg) &&
      !this.host.coerced(arg) &&
      !this.host.known.has(arg) &&
      this.host.pairOf(arg.callee) === undefined &&
      !this.host.tree().isAbsent(arg.id) &&
      !(arg.callee.kind === "member" && this.host.unwraps(arg.callee.object))
    ) {
      const callee = this.host.callOf(arg);
      if (callee !== undefined && this.host.inst(callee).future === future) {
        this.host.began(arg);
        this.run(arg, frame);
        return;
      }
    }
    const line9 = `store ${this.host.llvm(future)} ${this.transfers().owned(arg)}, ptr ${frame}`;
    this.host.emit(line9);
  }

  cCaller(this: Mut<this>, i: InstanceId): string {
    const name = this.host.symbol(i).replace('@"fsh.', '@"fsh.c.');
    if (this.host.cCallers.has(name)) return name;
    this.host.cCallers.add(name);
    const params = this.host
      .bodyAt(i)
      .params.map(
        (p, n) =>
          [
            this.host.loc(this.host.inst(i).locals.get(p)!).type,
            `%a${n}`,
          ] as const,
      );
    const returns = this.host.inst(i).returns;
    const taken = params
      .map(([t, a]) => `${this.host.llvm(t)} ${a}`)
      .join(", ");
    const signalSafe = this.host.bodyAt(i).signalSafe === true;
    const attrs = signalSafe ? "nounwind" : this.host.unwinds;
    const head = `define internal ${crossed(this.host.tables.typing, returns)} ${name}(${params.map(([t, a]) => `${crossing(this.host.tables.typing, t)} ${a}`).join(", ")}) ${attrs} {`;
    const result = returns === "void" ? "" : "%r = ";
    const done =
      returns === "void" ? "  ret void" : `  ret ${this.host.llvm(returns)} %r`;
    if (signalSafe || this.host.unwinds !== UNWINDS) {
      for (const line of [
        head,
        "entry:",
        `  ${result}call ${returnOf(this.host.tables.typing, returns)} ${this.host.valueSymbol(i)}(${taken})`,
        done,
        "}",
        "",
      ])
        this.host.out.push(line);
      return name;
    }
    for (const line of [
      head,
      "entry:",
      `  ${result}invoke ${returnOf(this.host.tables.typing, returns)} ${this.host.valueSymbol(i)}(${taken}) to label %ok unwind label %pad`,
      "ok:",
      done,
      "pad:",
      "  %caught = landingpad { ptr, i32 } cleanup",
      "  call void @abort()",
      "  unreachable",
      "}",
      "",
    ])
      this.host.out.push(line);
    return name;
  }

  // `copyFrom(p, n)`: a new buffer holding the `n` elements at `p`, copied byte for byte. `viewFrom(p,
  // n)`: a reference to an array of those elements where they are, in a slot of the function's
  // own, which nothing drops.
  fromPointer(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    view: boolean,
  ): string {
    const from = this.host.value(e.args[0]!, false);
    const n = this.host.value(e.args[1]!, false);
    const array = (
      view ? this.host.referent(this.host.valueType(e)) : this.host.valueType(e)
    ) as ArrayType;
    const element = this.host.tables.typing.rec(array).element;
    if (view) {
      const slot = this.host.alloca(ARRAY);
      const whole = this.arrays().built(from, n, n);
      this.host.emit(`store ${ARRAY} ${whole}, ptr ${slot}`);
      return slot;
    }
    const size = this.arrays().bytes(element, n);
    const data = this.host.temp();
    this.host.emit(`${data} = call ptr @fsh_rt_array_alloc(i64 ${size})`);
    this.host.intrinsics.add(
      "declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)",
    );
    this.host.emit(
      `call void @llvm.memcpy.p0.p0.i64(ptr ${data}, ptr ${from}, i64 ${size}, i1 false)`,
    );
    const made = this.arrays().built(data, n, n);
    if (!this.host.typed(e)) this.host.pending.push({ v: made, type: array });
    return made;
  }

  // A C global, declared where the module's globals are the first time it is used.
  cGlobal(this: Mut<this>, name: string, type: Type): string {
    const symbol = `@"${quoted(name)}"`;
    if (!this.host.cGlobals.has(name)) {
      this.host.cGlobals.add(name);
      this.host.globals.push(
        `${symbol} = external global ${this.host.llvm(type)}`,
      );
    }
    return symbol;
  }

  // A C function's parameters as its declaration and a variadic call's type spell them.
  cParams(this: Mut<this>, i: InstanceId): string {
    let params = this.host
      .inst(i)
      .signature!.map((t) => crossing(this.host.tables.typing, t));
    if (this.host.bodyAt(i).variadic === true) params.push("...");
    return params.join(", ");
  }

  // An argument past a variadic C function's fixed ones, as C's default argument promotions pass
  // it: a narrower integer or a boolean as an `int`, a `float` as a `double`.
  promoted(this: Mut<this>, given: string, type: Type): string {
    const t = this.host.tables.typing.widenLet(type);
    const into =
      t === "i8" || t === "i16"
        ? "sext"
        : t === "u8" || t === "u16" || t === "boolean"
          ? "zext"
          : t === "f32"
            ? "fpext"
            : "";
    if (into === "") return given;
    const v = this.host.temp();
    const wide = into === "fpext" ? "double" : "i32";
    this.host.emit(`${v} = ${into} ${given} to ${wide}`);
    return `${wide} ${v}`;
  }

  // A call's arguments, typed, then an empty value for each optional parameter it leaves out.
  // Arguments past `taken` run for their effects only.
  // With `lend`, a variable read for a parameter the body borrows is lent as it is, where nothing
  // during the call can change it, and `lentMarks` marks its place among the values.
  argValues(
    this: Mut<this>,
    args: Ref<Expr[]>,
    target: InstanceId,
    taken: usize = args.length,
    lend = false,
  ): string[] {
    // A comptime parameter's argument was computed while compiling, and isn't passed.
    const passed = (cg: Mut<H>, i: usize) =>
      i >= cg.bodyAt(target).params.length ||
      cg.bodyAt(target).params[i]!.comptime !== true;
    const borrows: boolean[] = lend ? this.host.pointers(target).lent : [];
    let marks: boolean[] = [];
    let values = this.transfers().delivered((cg) => {
      let given: string[] = [];
      for (let i: usize = 0; i < args.length; i++) {
        const a: Ref<Expr> = args[i]!;
        if (!passed(cg, i)) continue;
        const pointed = cg.tables.cCallbacks.get(a);
        if (pointed !== undefined) {
          marks.push(false);
          given.push(`ptr ${new StdCalls(cg).cCaller(pointed)}`);
          continue;
        }
        if (i >= taken) {
          cg.value(a, false);
          continue;
        }
        let v: string;
        const lent =
          i < borrows.length &&
          borrows[i]! &&
          new StdCalls(cg).steady(a, args, i);
        marks.push(lent);
        if (lent) {
          v = cg.value(a, false);
        } else if (cg.pairOf(a) !== undefined) {
          v = new Transfers(cg).owned(a);
        } else {
          const owned2 = new Transfers(cg).owned(a);
          v = new Transfers(cg).hand(owned2, cg.valueType(a));
        }
        given.push(`${cg.llvm(cg.valueType(a))} ${v}`);
      }
      return given;
    });
    this.host.lentMarks = marks;
    // A left-out optional parameter is empty, and a left-out rest parameter an empty array.
    for (const p of this.host.bodyAt(target).params.slice(args.length as i64)) {
      const get2 = this.host.inst(target).locals.get(p)!;
      const type = this.host.loc(get2).type;
      values.push(
        `${this.host.llvm(type)} ${p.rest ? "zeroinitializer" : this.host.convert("zeroinitializer", "null", type)}`,
      );
    }
    return values;
  }

  // Whether a variable read as `args[i]` keeps its value until the call it is an argument of
  // returns: a local of this function's own, not lent as `Mut` or assigned by a closure or nested
  // function anywhere in it, which no later argument may write.
  steady(this: Mut<this>, a: Ref<Expr>, args: Ref<Expr[]>, i: usize): boolean {
    if (
      a.kind !== "ident" ||
      this.host.localAt(a) === undefined ||
      this.host.callOf(a) !== undefined ||
      this.host.known.has(a) ||
      this.host.tree().copiesOut(a.id) ||
      this.host.tables.jsExports.has(a) ||
      this.host.tree().envOf(a.id) !== undefined ||
      this.host.pairOf(a) !== undefined
    )
      return false;
    const local = this.host.localAt(a)!;
    const name = this.host.loc(local).name;
    const type = this.host.loc(local).type;
    if (
      this.host.captured.has(local) ||
      this.host.isRef(type) ||
      this.host.unsteady.has(name)
    )
      return false;
    if (!this.cells().counted(this.host.valueType(a))) return false;
    for (let j = i + 1; j < args.length; j++)
      if (this.host.writes(args[j]!)) return false;
    return true;
  }

  // A string method's call. The string is read before its arguments run, as in JavaScript. In
  // an optional chain, the result is the chain's Option.
  stringCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): string {
    const s = this.transfers().operand(callee.object, e.args, 0);
    const args = e.args.map((a, i) =>
      this.transfers().operand(a, e.args, (i + 1) as usize),
    );
    const result = this.host.temp();
    // A call used as a statement has no type of its own; a string it makes is released when the
    // statement ends.
    const given = (cg: Mut<H>, v: string, type: Type) => {
      if (cg.typed(e)) {
        const get2 = cg.typeAt(e)!;
        return cg.convert(v, type, get2);
      }
      if (cg.needsDrop(type)) cg.pending.push({ v, type });
      return v;
    };
    switch (callee.name) {
      case "charCodeAt":
        this.inBounds(s, args[0]!, { start: e.start, end: e.end });
        this.host.emit(
          `${result} = call i16 @fsh_rt_str_unit(ptr ${s}, i64 ${args[0]!})`,
        );
        return given(this.host, result, "u16");
      case "slice":
      case "substring":
        this.host.emit(
          `${result} = call ptr @fsh_rt_str_${callee.name}(ptr ${s}, i64 ${args[0]!}, i64 ${args.length > 1 ? args[1]! : "0"}, i32 ${args.length - 1})`,
        );
        return given(this.host, result, "string");
      // Past either end, an Option's empty value: the runtime says so with NULL or -1.
      case "at": {
        const [raw, none] = [this.host.temp(), this.host.temp()];
        this.host.emit(
          `${raw} = call ptr @fsh_rt_str_at_or_null(ptr ${s}, i64 ${args[0]!})`,
        );
        this.host.emit(`${none} = icmp eq ptr ${raw}, null`);
        const option = this.host.tables.typing.unionType(["string", "null"]);
        const line = `${result} = select i1 ${none}, ${this.host.llvm(option)} ${this.host.convert("zeroinitializer", "null", option)}, ${this.host.llvm(option)} ${this.host.convert(raw, "string", option)}`;
        this.host.emit(line);
        return given(this.host, result, option);
      }
      case "codePointAt": {
        const [raw, none, point] = [
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
        ];
        this.host.emit(
          `${raw} = call i64 @fsh_rt_str_code_point_at(ptr ${s}, i64 ${args[0]!})`,
        );
        this.host.emit(`${none} = icmp slt i64 ${raw}, 0`);
        this.host.emit(`${point} = trunc i64 ${raw} to i32`);
        const option = this.host.tables.typing.unionType(["u32", "null"]);
        const line2 = `${result} = select i1 ${none}, ${this.host.llvm(option)} ${this.host.convert("zeroinitializer", "null", option)}, ${this.host.llvm(option)} ${this.host.convert(point, "u32", option)}`;
        this.host.emit(line2);
        return given(this.host, result, option);
      }
      case "charAt":
        this.host.emit(
          `${result} = call ptr @fsh_rt_str_char_at(ptr ${s}, i64 ${args[0]!})`,
        );
        return given(this.host, result, "string");
      // A missing position is the end, which the runtime clamps to.
      case "lastIndexOf":
        this.host.emit(
          `${result} = call i64 @fsh_rt_str_last_index_of(ptr ${s}, ptr ${args[0]!}, i64 ${(args.length > 1 ? args[1]! : undefined) ?? "9223372036854775807"})`,
        );
        return given(this.host, result, "i64");
      // A missing position is the start, or for endsWith, the end, which the runtime clamps to.
      case "indexOf":
        this.host.emit(
          `${result} = call i64 @fsh_rt_str_index_of(ptr ${s}, ptr ${args[0]!}, i64 ${args.length > 1 ? args[1]! : "0"})`,
        );
        return given(this.host, result, "i64");
      case "includes": {
        const found = this.host.temp();
        this.host.emit(
          `${found} = call i64 @fsh_rt_str_index_of(ptr ${s}, ptr ${args[0]!}, i64 ${args.length > 1 ? args[1]! : "0"})`,
        );
        this.host.emit(`${result} = icmp sge i64 ${found}, 0`);
        return given(this.host, result, "boolean");
      }
      // An array comes back through memory, as C and LLVM return aggregates differently.
      case "split": {
        const out = this.host.alloca(ARRAY);
        this.host.emit(
          `call void @fsh_rt_str_split(ptr ${out}, ptr ${s}, ptr ${(args.length > 0 ? args[0]! : undefined) ?? "null"}, i64 ${(args.length > 1 ? args[1]! : undefined) ?? "4294967295"})`,
        );
        this.host.emit(`${result} = load ${ARRAY}, ptr ${out}`);
        const arrayType2 = this.host.tables.typing.arrayType("string");
        return given(this.host, result, arrayType2);
      }
      case "replace":
      case "replaceAll":
        this.host.emit(
          `${result} = call ptr @fsh_rt_str_${callee.name === "replace" ? "replace" : "replace_all"}(ptr ${s}, ptr ${args[0]!}, ptr ${args[1]!})`,
        );
        return given(this.host, result, "string");
      // Each join makes a new string, the one before it released.
      case "concat": {
        if (args.length === 0) {
          this.host.emit(`call void @fsh_rt_str_retain(ptr ${s})`);
          return given(this.host, s, "string");
        }
        let joined = this.host.concat(s, args[0]!);
        for (const a of args.slice(1)) {
          const next = this.host.concat(joined, a);
          this.host.emit(`call void @fsh_rt_str_release(ptr ${joined})`);
          joined = next;
        }
        return given(this.host, joined, "string");
      }
      case "padStart":
      case "padEnd":
        // These two may panic, so a panic in them drops what is live here.
        const line3 = `call ptr @fsh_rt_str_pad(ptr ${s}, i64 ${args[0]!}, ptr ${(args.length > 1 ? args[1]! : undefined) ?? "null"}, i32 ${callee.name === "padStart" ? 1 : 0}, ptr ${this.panicAt({ start: e.start, end: e.end })})`;
        this.transfers().unwinding(line3, result);
        return given(this.host, result, "string");
      case "repeat":
        const line4 = `call ptr @fsh_rt_str_repeat(ptr ${s}, i64 ${args[0]!}, ptr ${this.panicAt({ start: e.start, end: e.end })})`;
        this.transfers().unwinding(line4, result);
        return given(this.host, result, "string");
      case "toUpperCase":
      case "toLowerCase":
        this.host.emit(
          `${result} = call ptr @fsh_rt_str_case(ptr ${s}, i32 ${callee.name === "toUpperCase" ? 1 : 0})`,
        );
        return given(this.host, result, "string");
      // The form is read first, so a wrong one panics before anything is made.
      case "normalize": {
        const form = this.host.temp();
        const line = `call i32 @fsh_rt_str_form(ptr ${(args.length > 0 ? args[0]! : undefined) ?? "null"}, ptr ${this.host.panicAt({ start: e.start, end: e.end })})`;
        this.transfers().unwinding(line, form);
        this.host.emit(
          `${result} = call ptr @fsh_uni_normalize(ptr ${s}, i32 ${form})`,
        );
        return given(this.host, result, "string");
      }
      case "isWellFormed": {
        const yes = this.host.temp();
        this.host.emit(`${yes} = call i32 @fsh_rt_str_well_formed(ptr ${s})`);
        this.host.emit(`${result} = icmp ne i32 ${yes}, 0`);
        return given(this.host, result, "boolean");
      }
      // Its clusters as UAX #29 extends them, so an emoji with its modifiers is one.
      case "graphemes": {
        const out = this.host.alloca(ARRAY);
        this.host.emit(`call void @fsh_uni_graphemes(ptr ${out}, ptr ${s})`);
        this.host.emit(`${result} = load ${ARRAY}, ptr ${out}`);
        const clusters = this.host.tables.typing.arrayType("string");
        return given(this.host, result, clusters);
      }
      // Fish has no collation tables, so this orders by UTF-16 code units, as '<' does, the
      // same in every locale.
      case "localeCompare": {
        const order = this.host.temp();
        this.host.emit(
          `${order} = call i32 @fsh_rt_str_compare(ptr ${s}, ptr ${args[0]!})`,
        );
        this.host.emit(`${result} = sext i32 ${order} to i64`);
        return given(this.host, result, "i64");
      }
      case "toWellFormed":
        this.host.emit(
          `${result} = call ptr @fsh_rt_str_to_well_formed(ptr ${s})`,
        );
        return given(this.host, result, "string");
      case "trim":
      case "trimStart":
      case "trimEnd":
        this.host.emit(
          `${result} = call ptr @fsh_rt_str_trim(ptr ${s}, i32 ${callee.name === "trimStart" ? 1 : callee.name === "trimEnd" ? 2 : 3})`,
        );
        return given(this.host, result, "string");
      case "startsWith":
      case "endsWith": {
        const yes = this.host.temp();
        const name = callee.name === "startsWith" ? "starts_with" : "ends_with";
        this.host.emit(
          `${yes} = call i32 @fsh_rt_str_${name}(ptr ${s}, ptr ${args[0]!}, i64 ${args.length > 1 ? args[1]! : callee.name === "startsWith" ? "0" : "9223372036854775807"})`,
        );
        this.host.emit(`${result} = icmp ne i32 ${yes}, 0`);
        return given(this.host, result, "boolean");
      }
    }
    assert(
      false,
      `internal error: no lowering for the string method ${callee.name}`,
    );
    return "undef";
  }

  // The "panicked at" line for a panic the runtime raises at an expression.
  panicAt(this: Mut<this>, at: Ref<Span>): string {
    const panicPlace = this.host.where(at);
    return this.host.cString(`panicked at ${panicPlace}:\n`);
  }

  // A `this is T` method called in one arm of a union call: the arm's member is a T or it isn't,
  // so only one answer can be wrong, and only if the condition narrows on it.
  private receiverCheck(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    answer: string,
    type: Type,
    receiver: Ref<{ holds: boolean; place: string; held: string }>,
    yes: boolean,
    no: boolean,
  ) {
    if (receiver.holds ? !no : !yes) return;
    const bad = this.host.temp();
    this.host.emit(
      `${bad} = icmp eq i1 ${answer}, ${receiver.holds ? "false" : "true"}`,
    );
    const [fail, ok] = [this.host.label(), this.host.label()];
    this.host.emit(`br i1 ${bad}, label %${fail}, label %${ok}`);
    this.host.startBlock(fail);
    const name = shortened(this.host.bodyAt(this.host.callOf(e)!).name);
    const is = receiver.holds ? "is not" : "is";
    const panicPlace = this.host.where({ start: e.start, end: e.end });
    const line = `call void @fsh_rt_panic(ptr ${this.host.cString(`panicked at ${panicPlace}:\nthe type predicate '${name}' said '${receiver.place}' ${is} '${brief(this.host.tables.typing.show(type))}', but it holds a '${brief(receiver.held)}'\n`)})`;
    this.transfers().unwinding(line);
    this.host.emit("unreachable");
    this.host.startBlock(ok);
  }

  // A type predicate's answer narrows its argument, and a wrong one would have the narrowed code
  // read the union's payload as a member it doesn't hold, so its tag is checked against the
  // answer in every build, as an index is against the length.
  predicateCheck(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    answer: string,
  ) {
    const predicate = this.host.tree().predicateOf(e.id)!;
    const { index, type, yes, no } = predicate;
    const written = predicate.said;
    if (predicate.receiver !== undefined) {
      this.receiverCheck(e, answer, type, predicate.receiver, yes, no);
      return;
    }
    // Only a variable or a field is narrowed by a predicate's answer, so only one needs its answer
    // checked. A field is read again, which runs nothing: a field read through a getter isn't one
    // a check narrows. One moved into the call is gone, and nothing reads it after.
    const arg: Ref<Expr> | undefined =
      index < e.args.length ? e.args[index]! : undefined;
    if (arg === undefined || (arg.kind !== "ident" && arg.kind !== "member"))
      return;
    if (this.host.tree().consumes(arg.id)) return;
    let v: string, whole: Type;
    let changed = false;
    // Read as it is held, not as the `unknown` the call was lent, nor as what a check before left.
    if (
      arg.kind === "member" &&
      this.host.tree().narrowedFieldOf(arg.id) !== undefined &&
      this.host.lendable(arg.object, true)
    ) {
      const at = this.host.address(arg, true);
      [v, whole] = [this.host.temp(), this.host.stored(arg)];
      this.host.emit(`${v} = load ${this.host.llvm(whole)}, ptr ${at}`);
    } else if (arg.kind === "member")
      [v, whole] = [this.host.evaluate(arg), this.host.typeAt(arg)!];
    else {
      const local = this.host.resolved(arg);
      [v, whole] = [this.host.temp(), this.host.loc(local).type];
      const line = `${v} = load ${this.host.llvm(whole)}, ptr ${this.host.slot(local)}`;
      this.host.emit(line);
    }
    while (
      this.host.kindOf(whole) === "ref" ||
      this.host.kindOf(whole) === "recursive"
    ) {
      const held = this.host.recOf(whole)!;
      if (held.kind === "ref" && held.mutable) changed = true;
      const inner = this.host.temp();
      const next =
        held.kind === "ref"
          ? held.to
          : held.kind === "recursive"
            ? held.of
            : whole;
      this.host.emit(`${inner} = load ${this.host.llvm(next)}, ptr ${v}`);
      [v, whole] = [inner, next];
    }
    const record = this.host.recOf(whole);
    const union = record?.kind === "union" ? record : undefined;
    // A brand beside literals of its base is held as that base, told from them by its value, and
    // what an array or an object holds may tell of it.
    if (
      union === undefined &&
      !isNumeric(whole) &&
      whole !== "string" &&
      (predicate.proves ?? []).length === 0 &&
      predicate.leaves === undefined
    )
      return;
    const unknown = union?.unknown === true;
    const wanted = new Conversions(this.host).pointedAt(type);
    // An `unknown` holding any number holds JavaScript's `number`, read as an f64, and each other
    // kind that has exactly that number. One behind a `Mut` is changed where it is, as it is held.
    const converts =
      predicate.converts === true || (unknown && !changed)
        ? "exact"
        : undefined;
    const doubles = unknown && predicate.exact === true;
    const held = new Conversions(this.host).holdsWhere(v, whole, {
      by: "gives",
      type: wanted,
      unknown,
      converts,
      doubles,
    });
    // What a value is read as after a yes may be less than the type, by what checks before left or
    // for one told by its value, or more, by the numbers the type has only as a `number`.
    let read = held;
    if (predicate.wider === true && predicate.found !== undefined) {
      const found = new Conversions(this.host).pointedAt(predicate.found!);
      const asked = withNumbers(this.host.tables.typing, wanted, found);
      if (asked !== wanted)
        read = new Conversions(this.host).holdsWhere(v, whole, {
          by: "gives",
          type: asked,
          unknown,
        });
    }
    if (predicate.found !== undefined) {
      const found = new Conversions(this.host).pointedAt(predicate.found!);
      if (found !== wanted) {
        let among = new Conversions(this.host).holdsWhere(v, whole, {
          by: "gives",
          type: found,
          unknown,
          converts,
          doubles,
        });
        if (!unknown && predicate.also !== undefined) {
          const also = new Conversions(this.host).pointedAt(predicate.also!);
          const other = new Conversions(this.host).holdsWhere(v, whole, {
            by: "gives",
            type: also,
            unknown,
          });
          const either = this.host.temp();
          this.host.emit(`${either} = or i1 ${among}, ${other}`);
          among = either;
        }
        if (
          !unknown &&
          predicate.also === undefined &&
          numbersOf(this.host.tables.typing, wanted, found)
        )
          read = among;
        else {
          const both = this.host.temp();
          this.host.emit(`${both} = and i1 ${read}, ${among}`);
          read = both;
        }
      }
    }
    // A number of another kind is still in what a no leaves, unless an answer before converted it.
    const converted = predicate.converted === true ? "exact" : undefined;
    let gone = "false";
    if (union !== undefined)
      gone =
        converts === undefined
          ? held
          : new Conversions(this.host).holdsWhere(v, whole, {
              by: "gives",
              type: wanted,
              unknown,
            });
    // A guard may say no to a value of its type, as one for "lo" and "hi" that takes only "hi", so
    // for an `unknown` a no is wrong only where the value can't be read as what is left.
    if (
      predicate.left !== undefined &&
      (unknown ||
        union === undefined ||
        predicate.forgets === true ||
        converted !== undefined)
    ) {
      const rest = new Conversions(this.host).pointedAt(predicate.left!);
      const left = new Conversions(this.host).holdsWhere(
        v,
        whole,
        unknown || converted !== undefined
          ? { by: "gives", type: rest, unknown, converts: converted }
          : { by: "left", type: rest },
      );
      gone = "false";
      if (left !== "true") {
        gone = this.host.temp();
        this.host.emit(`${gone} = xor i1 ${left}, true`);
      }
    }
    let says: Type[][][] = [[], []];
    for (const parts of predicate.proves ?? []) says[0]!.push(parts.slice());
    if (predicate.leaves !== undefined)
      says[1]!.push(predicate.leaves!.slice());
    const lies = this.untrue(v, whole, answer, says);
    // One read as its base either way can't be read as what it isn't.
    if (read === "true" && gone === "false" && lies === undefined) return;
    const notHeld = this.host.temp();
    this.host.emit(`${notHeld} = xor i1 ${read}, true`);
    let bad = this.host.temp();
    this.host.emit(
      `${bad} = select i1 ${answer}, i1 ${yes ? notHeld : "false"}, i1 ${no ? gone : "false"}`,
    );
    if (lies !== undefined) {
      const either = this.host.temp();
      this.host.emit(`${either} = or i1 ${bad}, ${lies}`);
      bad = either;
    }
    const [fail, ok] = [this.host.label(), this.host.label()];
    this.host.emit(`br i1 ${bad}, label %${fail}, label %${ok}`);
    this.host.startBlock(fail);
    const [said, saidNot] = [this.host.label(), this.host.label()];
    this.host.emit(`br i1 ${answer}, label %${said}, label %${saidNot}`);
    // A name spelling a long type argument list is shortened as symbols are.
    const name = shortened(this.host.bodyAt(this.host.callOf(e)!).name);
    const ats: string[] = [said, saidNot];
    const iss: string[] = ["is", "is not"];
    for (let k: usize = 0; k < ats.length; k++) {
      const at = ats[k]!;
      const is = iss[k]!;
      this.host.startBlock(at);
      if (k === 0 && (predicate.converts === true || doubles))
        this.inexact(v, whole, wanted, held, name, placeName(arg), e);
      this.arrays().panicHeld(
        v,
        whole,
        `the type predicate '${name}' said '${placeName(arg)}' ${is} '${brief(written ?? this.host.tables.typing.show(type))}', but it holds a`,
        { start: e.start, end: e.end },
      );
    }
    this.host.startBlock(ok);
  }

  // An i1 set where `v` isn't one of each type a predicate's yes says, or its no, as `says` lists
  // their parts. A brand and a template literal type are held as their base, so only the value
  // tells, and only what the answer given says is asked. Undefined where neither says anything.
  private untrue(
    this: Mut<this>,
    v: string,
    whole: Type,
    answer: string,
    says: Type[][][],
  ): string | undefined {
    if (says.every((lists) => lists.length === 0)) return undefined;
    const join = this.host.label();
    const labels: string[] = [this.host.label(), this.host.label()];
    this.host.emit(
      `br i1 ${answer}, label %${labels[0]!}, label %${labels[1]!}`,
    );
    let incoming: string[] = [];
    for (const [k, lists] of says.entries()) {
      this.host.startBlock(labels[k as usize]!);
      let all = "true";
      for (const list of lists) {
        const is = new Conversions(this.host).holdsWhere(v, whole, {
          by: "traits",
          parts: list.slice(),
        });
        const both = this.host.temp();
        this.host.emit(`${both} = and i1 ${all}, ${is}`);
        all = both;
      }
      incoming.push(`[ ${all}, %${this.host.block} ]`);
      this.host.emit(`br label %${join}`);
    }
    this.host.startBlock(join);
    const [fits, lies] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${fits} = phi i1 ${incoming.join(", ")}`);
    this.host.emit(`${lies} = xor i1 ${fits}, true`);
    return lies;
  }

  // Panics where a predicate rightly said `v` is a `type`, but no such number is exactly what it
  // holds: `exact` says whether one is.
  private inexact(
    this: Mut<this>,
    v: string,
    whole: Type,
    type: Type,
    exact: string,
    name: string,
    place: string,
    at: Ref<Span>,
  ): void {
    const number = new Conversions(this.host).holdsWhere(v, whole, {
      by: "gives",
      type,
      unknown: false,
      converts: "any",
    });
    const [lossy, not] = [this.host.label(), this.host.label()];
    const [none, only] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${none} = xor i1 ${exact}, true`);
    this.host.emit(`${only} = and i1 ${number}, ${none}`);
    this.host.emit(`br i1 ${only}, label %${lossy}, label %${not}`);
    this.host.startBlock(lossy);
    const shown = brief(this.host.tables.typing.show(type));
    this.arrays().panicHeld(
      v,
      whole,
      `the type predicate '${name}' said '${place}' is '${shown}', but the number it holds has no exact '${shown}', as it is a`,
      { start: at.start, end: at.end },
    );
    this.host.startBlock(not);
  }

  refused(this: Mut<this>, why: string): boolean {
    this.host.refusals.set(why, (this.host.refusals.get(why) ?? 0) + 1);
    return false;
  }

  // What a function's callers' code reads of it beyond its symbol: the LLVM types it gives, the
  // frame its future or generator keeps, and whose code it runs with which closures passed as an
  // address and code, which an edit to any function calling it can change. The instance is named
  // too, as another may be given its symbol.
  face(this: Mut<this>, i: InstanceId): string {
    // A caller passes a parameter the body borrows differently from one it owns.
    const lent =
      this.host.bodyAt(i).comptime !== undefined ||
      this.host.bodyAt(i).foreign === true
        ? ""
        : this.host
            .pointers(i)
            .lent.map((l) => (l ? "b" : "o"))
            .join("");
    const x = this.host.inst(i);
    const machine: Type | undefined =
      x.generator !== undefined ? x.generator : x.future;
    const returns = x.returns;
    return `${i} ${this.host.llvm(returns)} ${machine !== undefined ? this.host.frameType(machine!) : ""} ${lent} ${this.sharedKey(i)}`;
  }

  // Every name in the last build's module whose define can't be taken: a function's whose face
  // changed or which no function compiled now has, then every define naming one, and through
  // helpers, every define naming those.
  staleNames(this: Mut<this>, prior: Ref<Emitted>): Set<string> {
    // Each function compiled now by its symbol, with its face.
    let faces = new Map<string, string>();
    for (const i of [...this.host.instances]) {
      if (
        this.host.bodyAt(i).comptime !== undefined ||
        this.host.bodyAt(i).foreign === true
      )
        continue;
      faces.set(this.host.symbol(i), this.face(i));
    }
    let functions = new Set<string>();
    for (const made of prior.made.values()) {
      functions.add(made.symbol);
      functions.add(pointerSymbol(made.symbol));
    }
    let stale = new Set<string>();
    let queue: string[] = [];
    for (const made of prior.made.values()) {
      if (faces.get(made.symbol) === made.face || stale.has(made.symbol))
        continue;
      // Its callers may name its body taking large values through pointers instead.
      for (const name of [made.symbol, pointerSymbol(made.symbol)]) {
        queue.push(name);
        stale.add(name);
      }
    }
    if (queue.length === 0) return stale;
    let users = new Map<string, string[]>();
    for (const [name, uses] of prior.uses) {
      for (const used of uses) {
        if (used === name) continue;
        let list: string[] = users.has(used) ? users.get(used)! : [];
        list.push(name);
        users.set(used, list);
      }
    }
    for (const [name, item] of prior.items) {
      if (item.place !== "global") continue;
      for (const used of namesIn(item.line)) {
        if (used === name) continue;
        let list: string[] = users.has(used) ? users.get(used)! : [];
        list.push(name);
        users.set(used, list);
      }
    }
    while (queue.length > 0) {
      const name = queue.pop()!;
      const by = users.get(name);
      if (by === undefined) continue;
      for (const user of by) {
        if (stale.has(user)) continue;
        stale.add(user);
        // A function's define emitted again keeps its face, so what names it still reads right;
        // a helper's is only made again when something asks for it, so its users are stale too.
        if (!functions.has(user)) queue.push(user);
      }
    }
    return stale;
  }

  // How an instance shares its code with others, as one text to compare across builds.
  sharedKey(i: InstanceId): string {
    const share = this.host.shares.get(i);
    if (share === undefined) return "";
    const code = [...share.code]
      .toSorted(([a], [b]) => (a as i64) - (b as i64))
      .map(([k, v]) => `${k}=${v === undefined ? "" : `${v}`}`)
      .join(",");
    return `${share.template} ${code}`;
  }

  // The instance a closure is written in, through every closure around it.
  outermostOf(i: InstanceId): InstanceId {
    let at = i;
    for (;;) {
      const closure = this.host.bodyAt(at).closure === undefined ? undefined : this.host.bodyAt(at).closure.clone();
      if (closure === undefined) return at;
      at = closure.parent;
    }
  }

  // Whether the last build's define of `instance` stands for this one's, and if so it is taken, with
  // the consts, awaits and places it asked for: when nothing it was checked from changed, it ran no
  // comptime, it shares code as it did, and every place it names reads as it did.
  reused(this: Mut<this>, prior: Ref<Emitted>, instance: InstanceId): boolean {
    const made = prior.made.get(instance);
    if (made === undefined || (instance as usize) > prior.count)
      return this.refused("new");
    if (made.comptime) return this.refused("comptime");
    if (this.host.rechecked.has(instance)) return this.refused("rechecked");
    const outermost = this.outermostOf(instance);
    if (this.host.rechecked.has(outermost)) return this.refused("rechecked");
    if (prior.programWide !== this.host.programWide)
      return this.refused("program-wide");
    const symbol = this.host.symbol(instance);
    if (symbol !== made.symbol) return this.refused("renamed");
    if (made.shared !== this.sharedKey(instance)) return this.refused("shared");
    if (
      this.host.stale.has(symbol) ||
      this.host.stale.has(pointerSymbol(symbol))
    )
      return this.refused("stale");
    // A function taking large values through pointers is its body; its entry taking them as values
    // is made again or taken as what names it asks.
    const named = prior.defines.has(pointerSymbol(symbol))
      ? pointerSymbol(symbol)
      : symbol;
    const define = prior.defines.get(named);
    if (define === undefined) return this.refused("no define");
    for (const p of made.places)
      if (this.host.placeOf({ start: p.at, end: p.at }) !== p.shown)
        return this.refused("moved");
    this.host.current = instance;
    this.host.out.push(define);
    this.host.out.push("");
    this.host.takenNames.push(named);
    this.host.wheres.set(instance, [...made.places]);
    for (const c of made.reads) this.host.constantGlobal(c);
    if (made.awaits.length > 0)
      this.host.awaitsOf.set(instance, [...made.awaits]);
    if (define.includes("@fsh_rt_frames")) this.host.frames = true;
    return true;
  }

  noted(this: Mut<this>, at: usize, shown: string): void {
    const named = this.host.wheres.getOrInsert(this.host.current, []);
    if (named.some((p) => p.at === at && p.shown === shown)) return;
    named.push({ at, shown });
  }

  units(this: Mut<this>, s: string): string {
    const result = this.host.temp();
    this.host.emit(`${result} = call i64 @fsh_rt_str_units(ptr ${s})`);
    return result;
  }

  // Panics, as Rust's indexing does, unless a `usize` index is below the string's UTF-16 length.
  inBounds(this: Mut<this>, s: string, index: string, at: Ref<Span>) {
    const units2 = this.units(s);
    this.bounds(units2, index, at);
  }

  // Panics, as Rust's indexing does, unless a `usize` index is below a length. A rest tuple's
  // array is named as the tuple, its `before` fixed elements counted in.
  bounds(
    this: Mut<this>,
    length: string,
    index: string,
    at: Ref<Span>,
    before: i64 = 0,
  ): void {
    const [outside, fail, ok] = [
      this.host.temp(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`${outside} = icmp uge i64 ${index}, ${length}`);
    this.host.emit(`br i1 ${outside}, label %${fail}, label %${ok}`);
    this.host.startBlock(fail);
    const [told, asked] =
      before === 0 ? [length, index] : [this.host.temp(), this.host.temp()];
    if (before !== 0) {
      this.host.emit(`${told} = add i64 ${length}, ${before}`);
      this.host.emit(`${asked} = add i64 ${index}, ${before}`);
    }
    const panicPlace = this.host.where(at);
    const line = `call void @fsh_rt_panic_bounds(ptr ${this.host.cString(`panicked at ${panicPlace}:\n`)}, i64 ${told}, i64 ${asked})`;
    this.transfers().unwinding(line);
    this.host.emit("unreachable");
    this.host.startBlock(ok);
  }
}
