import assert from "std:assert";
import type { Expr } from "./parser.fsh";
import {
  ARRAY,
  DYN,
  compound,
  Conversions,
  literalOf,
  textOf,
} from "./layout.fsh";
import { nullPointerMember } from "./sizes.fsh";
import { made } from "./match.fsh";
import {
  EMBEDDED,
  literalText,
  literalBase,
  type FixedType,
  type GeneratorType,
  integerInfo,
  type ArrayType,
  type MapType,
  type SharedType,
  isFloat,
  isInteger,
  bare,
  type ClassType,
  type Integer,
  type ObjectType,
  type UnionType,
  type RecursiveType,
  type Type,
} from "./typing.fsh";
import { formatPlan, printStream } from "./context.fsh";
import { Printer, plain } from "./runtime.fsh";
import {
  AWAITING,
  PINNED,
  UNWINDING,
  type CodegenHost,
  FARG,
  FLOAT_COMPARISON,
  JsonField,
  RELEASES,
  sharedPrefix,
  typeOwner,
} from "./emit.fsh";
import { rustClassOf } from "./rust.fsh";
import { Transfers } from "./transfers.fsh";
import { Numbers } from "./numbers.fsh";
import { Statements } from "./statements.fsh";
import { Arrays } from "./arrays.fsh";
import { Cells } from "./cells.fsh";
import { Invocation } from "./invocation.fsh";

// Per-type helpers: drop and copy glue, comparisons, and writing values as JSON.
export class Glue<H extends CodegenHost> {
  host: Mut<H>;

  constructor(host: Mut<H>) {
    this.host = host;
  }

  transfers(this: Mut<this>): Transfers<H> {
    return new Transfers(this.host);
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

  cells(this: Mut<this>): Cells<H> {
    return new Cells(this.host);
  }

  invocation(this: Mut<this>): Invocation<H> {
    return new Invocation(this.host);
  }

  // The function that empties the place at an address, then drops what it held, so a disposer that
  // panics leaves nothing there to drop again. What may read the place as it is dropped, through a
  // frame's references into itself, is dropped first, and the place emptied then, a panic or not.
  clearer(this: Mut<this>, type: Exclude<Type, string>): string {
    const drop = this.helper("drop", type);
    const home = this.host.tables.typing.droppedAtHome(type);
    const shape = `clear ${home ? "after " : ""}${drop}`;
    const known = this.host.glueByShape.get(shape);
    if (known !== undefined) return known;
    const described = this.host.tables.typing.described(type);
    const name = `@fsh.clear.${this.host.stableId("clear", described, shape)}`;
    this.host.glueByShape.set(shape, name);
    const t = this.host.llvm(type);
    let body: string[];
    if (home) {
      const emptied = `  store ${t} zeroinitializer, ptr %at`;
      if (this.host.panic !== "abort")
        body = [
          `  invoke void ${drop}(ptr %at) to label %dropped unwind label %pad`,
          "pad:",
          "  %caught = landingpad { ptr, i32 } cleanup",
          emptied,
          "  resume { ptr, i32 } %caught",
          "dropped:",
          emptied,
        ];
      else body = [`  call void ${drop}(ptr %at)`, emptied];
    } else if (this.host.byPointerGlue(type)) {
      const size = `i64 ${this.host.sizeOf(t)}`;
      this.host.intrinsics.add(
        "declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)",
      );
      this.host.intrinsics.add(
        "declare void @llvm.memset.p0.i64(ptr, i8, i64, i1)",
      );
      body = [
        `  %v = alloca ${t}`,
        `  call void @llvm.memcpy.p0.p0.i64(ptr %v, ptr %at, ${size}, i1 false)`,
        `  call void @llvm.memset.p0.i64(ptr %at, i8 0, ${size}, i1 false)`,
        `  call void ${drop}(ptr %v)`,
      ];
    } else
      body = [
        `  %v = load ${t}, ptr %at`,
        `  store ${t} zeroinitializer, ptr %at`,
        `  call void ${drop}(${t} %v)`,
      ];
    this.host.out.push(
      `define internal void ${name}(ptr %at) unnamed_addr noinline ${this.host.unwinds} {`,
    );
    this.host.out.push("entry:");
    for (const line of body) this.host.out.push(line);
    for (const line of ["  ret void", "}", ""]) this.host.out.push(line);
    return name;
  }

  // The function that drops what a value of an aggregate type owns, or returns a copy of it,
  // part by part, or for a union, in the member it holds. It is named before it is made, so a
  // type holding itself calls it.
  helper(
    this: Mut<this>,
    kind: "drop" | "copy",
    type: Exclude<Type, string>,
  ): string {
    const r = this.host.tables.typing.rec(type);
    if (kind === "copy" && this.host.moveOnly(type))
      assert(
        false,
        `internal error: a '${this.host.tables.typing.show(type)}' holds a Rust handle or an instance with a disposer, which is moved, never copied`,
      );
    const made =
      kind === "copy"
        ? this.host.glue.copy.get(type)
        : this.host.glue.drop.get(type);
    if (made !== undefined && made !== "") return made;
    const described2 = this.host.tables.typing.described(type);
    const t = this.host.llvm(type);
    // A drop that closes a generator first resumes that generator.
    const closes =
      kind === "drop" &&
      r.kind === "generator" &&
      r.async !== true &&
      r.finalizes === true;
    const held = this.host.tables.typing.heldFrame(type)
      ? ` ${this.host.frameType(type)}`
      : "";
    // Named by what the type is, but made for the type itself: a program's `Json` and std's read
    // alike, and arrays of either are laid out alike, though what they hold isn't.
    const name = `@fsh.${kind}.${this.host.stableId(kind, described2, typeOwner(type))}`;
    if (kind === "copy") this.host.glue.copy.set(type, name);
    else this.host.glue.drop.set(type, name);
    // A copy keeps the parts it has made pending, so a panic part way drops them.
    const saved = this.host.setAside();
    const each = (cg: Mut<H>, v: string, part: Type, track = true) => {
      if (kind === "drop") {
        cg.dispose(v, part);
        return v;
      }
      const made = cg.copied(v, part);
      if (track) cg.pending.push({ v: made, type: part });
      return made;
    };
    const indirect = this.host.byPointerGlue(type);
    // Whether the parts are dropped where they are, with the whole value never read.
    let inPlace = false;
    let result = "%v";
    if (r.kind === "array") {
      result =
        kind === "drop"
          ? this.arrays().dropArray(type as ArrayType)
          : this.arrays().copyArray(type as ArrayType);
    } else if (r.kind === "map") {
      // A map moved out of its place left it empty, which the runtime's free skips.
      if (kind === "drop") this.host.emit("call void @fsh_rt_map_free(ptr %v)");
      else result = this.cells().copyMap(type as MapType);
    } else if (r.kind === "fixed") {
      // Element by element in a loop over the value held in a slot, each copy written back.
      inPlace = indirect && kind === "drop";
      const [slot, index] = [
        inPlace ? "%v.at" : this.host.alloca(t),
        this.host.alloca("i64"),
      ];
      if (!inPlace) this.host.emit(`store ${t} %v, ptr ${slot}`);
      // The elements copied go in a place of their own, empty at first, which a pad drops.
      const out = kind === "copy" ? this.host.alloca(t) : slot;
      if (kind === "copy") {
        this.host.emit(`store ${t} zeroinitializer, ptr ${out}`);
        this.host.pending.push({ v: out, type, slot: out, home: true });
      }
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
      this.host.emit(`${more} = icmp ult i64 ${i}, ${r.size}`);
      this.host.emit(`br i1 ${more}, label %${body}, label %${done}`);
      this.host.startBlock(body);
      const [at, v, after] = [
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      this.host.emit(
        `${at} = getelementptr ${t}, ptr ${slot}, i64 0, i64 ${i}`,
      );
      if (kind === "drop") {
        if (
          this.host.moveOnly(r.element) &&
          rustClassOf(this.host.tables.typing, r.element) === undefined
        ) {
          // An element whose disposer panics leaves the rest for its pad to drop.
          const element = r.element;
          const size = r.size;
          const glue = this.helper("drop", element as Exclude<Type, string>);
          const line = this.arrays().elementDrop(element, glue, at);
          this.transfers().unwinding(line, undefined, (cg: Mut<H>) => {
            const [next, rest, left] = [cg.temp(), cg.temp(), cg.temp()];
            cg.emit(`${next} = add i64 ${i}, 1`);
            cg.emit(
              `${rest} = getelementptr ${t}, ptr ${slot}, i64 0, i64 ${next}`,
            );
            cg.emit(`${left} = sub i64 ${size}, ${next}`);
            new Arrays(cg).elements(element, rest, left, (cg, at, _i) => {
              const line = new Arrays(cg).elementDrop(element, glue, at);
              cg.emit(line);
            });
          });
        } else this.statements().droppedAt(at, v, r.element);
      } else {
        this.host.emit(`${v} = load ${this.host.llvm(r.element)}, ptr ${at}`);
        const made = each(this.host, v, r.element, false);
        const to = this.host.temp();
        this.host.emit(
          `${to} = getelementptr ${t}, ptr ${out}, i64 0, i64 ${i}`,
        );
        this.host.emit(`store ${this.host.llvm(r.element)} ${made}, ptr ${to}`);
      }
      this.host.emit(`${after} = add i64 ${i}, 1`);
      this.host.emit(`store i64 ${after}, ptr ${index}`);
      this.host.emit(`br label %${head}`);
      this.host.startBlock(done);
      if (kind === "copy") {
        result = this.host.temp();
        this.host.emit(`${result} = load ${t}, ptr ${out}`);
        this.host.pending.pop();
      }
    } else if (held !== "") {
      if (kind === "drop") this.dropFrame(type as GeneratorType);
      else result = this.copyFrame(type as GeneratorType);
    } else if (r.kind === "recursive") {
      result =
        kind === "drop"
          ? this.arrays().dropBlock(type as RecursiveType)
          : this.arrays().copyBlock(type as RecursiveType);
    } else if (r.kind === "shared") {
      if (kind === "copy")
        this.host.emit(
          `call void @fsh_rt_${sharedPrefix(this.host.tables.typing.rec(type as SharedType).which)}_retain(ptr %v)`,
        );
      else this.cells().dropShared(type as SharedType);
    } else if (r.kind === "dyn") {
      // Through the vtable: its drop frees the block; its copy gives a new block. A Dyn moved
      // out of its place left it empty, with nothing to drop or copy.
      const [data, table, empty, at, fn, full, done] = [
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.label(),
        this.host.label(),
      ];
      this.host.emit(`${data} = extractvalue ${DYN} %v, 0`);
      this.host.emit(`${table} = extractvalue ${DYN} %v, 1`);
      this.host.emit(`${empty} = icmp eq ptr ${data}, null`);
      this.host.emit(`br i1 ${empty}, label %${done}, label %${full}`);
      this.host.startBlock(full);
      this.host.emit(
        `${at} = getelementptr ptr, ptr ${table}, i64 ${kind === "drop" ? 0 : 1}`,
      );
      this.host.emit(`${fn} = load ptr, ptr ${at}`);
      let copy: string | undefined = undefined;
      if (kind === "drop") this.host.emit(`call void ${fn}(ptr ${data})`);
      else {
        const made = this.host.temp();
        copy = this.host.temp();
        this.transfers().unwinding(`call ptr ${fn}(ptr ${data})`, made);
        this.host.emit(`${copy} = insertvalue ${DYN} %v, ptr ${made}, 0`);
      }
      const from = this.host.block;
      this.host.emit(`br label %${done}`);
      this.host.startBlock(done);
      if (copy !== undefined && copy !== "") {
        result = this.host.temp();
        this.host.emit(
          `${result} = phi ${DYN} [ %v, %entry ], [ ${copy}, %${from} ]`,
        );
      }
    } else if (r.kind === "block") {
      const release = RELEASES.get(r.which)!;
      this.host.emit(
        kind === "copy"
          ? "call void @fsh_rt_block_retain(ptr %v)"
          : `call void @${release}(ptr %v)`,
      );
    } else if (r.kind === "union") {
      const other = nullPointerMember(this.host.tables.typing, type);
      if (other !== undefined) {
        inPlace = indirect && kind === "drop";
        if (this.host.needsDrop(other)) {
          let p = "%v";
          if (inPlace) {
            p = this.host.temp();
            this.host.emit(`${p} = load ptr, ptr %v.at`);
          }
          const some = this.host.temp();
          const nonNull = this.host.label();
          const end = this.host.label();
          const entryBlock = this.host.block;
          this.host.emit(`${some} = icmp ne ptr ${p}, null`);
          this.host.emit(`br i1 ${some}, label %${nonNull}, label %${end}`);
          this.host.startBlock(nonNull);
          let part = "";
          if (inPlace) {
            const old = this.host.temp();
            this.statements().droppedAt("%v.at", old, other);
          } else {
            part = each(this.host, "%v", other, false);
          }
          const nonNullEnd = this.host.block;
          this.host.emit(`br label %${end}`);
          this.host.startBlock(end);
          if (kind === "copy") {
            result = this.host.temp();
            this.host.emit(
              `${result} = phi ptr [ null, %${entryBlock} ], [ ${part}, %${nonNullEnd} ]`,
            );
          }
        }
      } else {
        // The copy starts as the value itself, which is right for members owning nothing.
        const copy = kind === "copy" ? this.host.alloca(t) : "";
        if (copy !== "") this.host.emit(`store ${t} %v, ptr ${copy}`);
        const tag = this.host.temp();
        inPlace = indirect && kind === "drop";
        const held = inPlace ? this.host.temp() : "";
        if (inPlace) {
          this.host.emit(`${tag} = load i32, ptr %v.at`);
          this.host.emit(`${held} = getelementptr ${t}, ptr %v.at, i32 0, i32 1`);
        } else this.host.emit(`${tag} = extractvalue ${t} %v, 0`);
        const owners = r.members.filter((type) => this.host.needsDrop(type));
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
          if (inPlace) {
            const old = this.host.temp();
            this.statements().droppedAt(held, old, m);
            this.host.emit(`br label %${end}`);
            continue;
          }
          // One member's copy, made on its own path, so nothing else is pending beside it.
          const convert2 = this.host.convert("%v", type, m);
          const part = each(this.host, convert2, m, false);
          if (copy !== "") {
            const line = `store ${t} ${this.host.convert(part, m, type)}, ptr ${copy}`;
            this.host.emit(line);
          }
          this.host.emit(`br label %${end}`);
        }
        this.host.startBlock(end);
        if (copy !== "") {
          result = this.host.temp();
          this.host.emit(`${result} = load ${t}, ptr ${copy}`);
        }
      }
    } else {
      const whole =
        kind === "drop" && r.kind === "class"
          ? this.statements().disposed(type as ClassType, indirect)
          : closes
            ? this.statements().closeDropped(type as GeneratorType)
            : "%v";
      inPlace = indirect && whole === "%v";
      if (kind === "copy" && r.kind === "generator") {
        const state = this.host.temp();
        if (inPlace) this.host.emit(`${state} = load i32, ptr %v.at`);
        else this.host.emit(`${state} = extractvalue ${t} %v, 0`);
        this.refusePinned(state);
      }
      const unwinds = kind === "drop" && this.host.moveOnly(type);
      if (unwinds) this.dropEach(type, whole, inPlace);
      const parts =
        kind === "drop" ? this.dropped(type) : this.host.parts(type);
      for (const [part, i] of parts) {
        if (unwinds || !this.host.needsDrop(part)) continue;
        const v = this.host.temp();
        if (inPlace) {
          const at = this.host.temp();
          this.host.emit(
            `${at} = getelementptr ${t}, ptr %v.at, i32 0, i32 ${i}`,
          );
          if (kind === "drop") {
            this.statements().droppedAt(at, v, part);
            continue;
          }
          this.statements().copiedAt(at, part);
          // Its place is where a pad drops it from. Stored in a slot of its own before each later
          // part's copy, a large frame's parts took clang minutes.
          this.host.pending.push({ v: at, type: part, slot: at, home: true });
          continue;
        }
        this.host.emit(`${v} = extractvalue ${t} ${whole}, ${i}`);
        const made = each(this.host, v, part);
        if (kind === "drop") continue;
        const next = this.host.temp();
        this.host.emit(
          `${next} = insertvalue ${t} ${result}, ${this.host.llvm(part)} ${made}, ${i}`,
        );
        result = next;
      }
    }
    // A copy reached by pointer is left where the value was.
    if (kind === "copy" && indirect && !inPlace)
      this.host.emit(`store ${t} ${result}, ptr %v.at`);
    const gives = kind === "drop" || indirect ? "void" : t;
    this.host.emit(gives === "void" ? "ret void" : `ret ${t} ${result}`);
    const attrs =
      kind === "copy" && r.kind === "future"
        ? `noinline ${this.host.unwinds}`
        : this.host.unwinds;
    this.host.out.push(
      `define internal ${gives} ${name}(${indirect ? "ptr %v.at" : `${t} %v`}) unnamed_addr ${attrs} {`,
    );
    this.host.out.push("entry:");
    if (indirect && !inPlace) this.host.out.push(`  %v = load ${t}, ptr %v.at`);
    for (const pushed of this.host.allocas) this.host.out.push(pushed);
    for (const pushed of this.host.body) this.host.out.push(pushed);
    this.host.out.push("}");
    this.host.out.push("");
    this.host.takeUp(saved);
    return name;
  }

  // The parts of a value in the order a drop takes them: a frame's from the last, as leaving their
  // blocks drops the variables it holds, so none is dropped before what borrows it.
  private dropped(
    this: Mut<this>,
    type: Exclude<Type, string>,
  ): [Type, usize][] {
    let parts = this.host.parts(type);
    const kind = this.host.tables.typing.rec(type).kind;
    if (kind === "future" || kind === "generator") parts.reverse();
    return parts;
  }

  // Drops the async generator `%v`: what its frame holds where it is, since that may point into the
  // frame, then the frame's block, a panic or not. One moved out of its place left it null.
  private dropFrame(this: Mut<this>, type: GeneratorType): void {
    const [empty, full, done] = [
      this.host.temp(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`${empty} = icmp eq ptr %v, null`);
    this.host.emit(`br i1 ${empty}, label %${done}, label %${full}`);
    this.host.startBlock(full);
    this.pendBlock("%v");
    this.dropEach(type, "%v", true, "%v", this.host.frameType(type));
    this.host.pending.pop();
    this.host.emit("call void @fsh_rt_free(ptr %v)");
    this.host.emit(`br label %${done}`);
    this.host.startBlock(done);
  }

  // In a generator's copy: panics when it is paused where it holds a reference into what it owns,
  // which the copy's would still lead into the original.
  private refusePinned(this: Mut<this>, state: string): void {
    const pinned = this.host.temp();
    const [fail, go] = [this.host.label(), this.host.label()];
    this.host.emit(`${pinned} = icmp sge i32 ${state}, ${PINNED}`);
    this.host.emit(`br i1 ${pinned}, label %${fail}, label %${go}`);
    this.host.startBlock(fail);
    const line = `call void @fsh_rt_panic(ptr ${this.host.cString("panicked while copying a generator:\nit is paused at a 'yield' where it still uses a reference into an array, a Map or another value of its own, as inside a 'for...of' over one, so it can't be copied; move it instead, or copy it before it starts or once it is past that\n")})`;
    this.transfers().unwinding(line);
    this.host.emit("unreachable");
    this.host.startBlock(go);
  }

  // A copy of the async generator `%v`, in a frame of its own: its next resume moves the references
  // it holds into the frame it was copied from. One paused at an `await` holds the future it awaits,
  // which may point into that frame from anywhere, so it can't be copied.
  private copyFrame(this: Mut<this>, type: GeneratorType): string {
    const t = this.host.frameType(type);
    const [empty, state, awaits, block, result] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    const [full, fail, go, done] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`${empty} = icmp eq ptr %v, null`);
    this.host.emit(`br i1 ${empty}, label %${done}, label %${full}`);
    this.host.startBlock(full);
    this.host.emit(`${state} = load i32, ptr %v`);
    this.host.emit(`${awaits} = icmp sgt i32 ${state}, ${AWAITING}`);
    this.host.emit(`br i1 ${awaits}, label %${fail}, label %${go}`);
    this.host.startBlock(fail);
    const line = `call void @fsh_rt_panic(ptr ${this.host.cString("panicked while copying an async generator:\nit is paused at an 'await', by a 'next()' dropped before it finished, so it can't be copied; move it instead, or copy it once a 'next()' has finished\n")})`;
    this.transfers().unwinding(line);
    this.host.emit("unreachable");
    this.host.startBlock(go);
    this.refusePinned(state);
    const size = this.host.sizeOf(t);
    this.host.emit(`${block} = call ptr @fsh_rt_alloc(i64 ${size})`);
    this.host.intrinsics.add(
      "declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)",
    );
    this.host.emit(
      `call void @llvm.memcpy.p0.p0.i64(ptr ${block}, ptr %v, i64 ${size}, i1 false)`,
    );
    this.pendBlock(block);
    for (const [part, i] of this.host.parts(type)) {
      if (!this.host.needsDrop(part)) continue;
      const at = this.host.temp();
      this.host.emit(
        `${at} = getelementptr ${t}, ptr ${block}, i32 0, i32 ${i}`,
      );
      this.host.copiedAt(at, part);
      this.host.pending.push({ v: at, type: part, slot: at, home: true });
    }
    const from = this.host.block;
    this.host.emit(`br label %${done}`);
    this.host.startBlock(done);
    this.host.emit(
      `${result} = phi ptr [ null, %entry ], [ ${block}, %${from} ]`,
    );
    return result;
  }

  // Has a pad free `block`, held as the buffer of an array with nothing in it.
  private pendBlock(this: Mut<this>, block: string): void {
    const v = this.host.temp();
    this.host.emit(
      `${v} = insertvalue ${ARRAY} zeroinitializer, ptr ${block}, 0`,
    );
    const type = this.host.tables.typing.arrayType("u8");
    this.host.pending.push({ v, type });
  }

  // In a drop's helper, drops each part of `whole` that owns something, or where it is in place,
  // when one's disposer may panic: the parts after it are pending, so its pad drops them too.
  private dropEach(
    this: Mut<this>,
    type: Exclude<Type, string>,
    whole: string,
    inPlace: boolean,
    base: string = "%v.at",
    t: string = this.host.llvm(type),
  ): void {
    const framed = this.host.tables.typing.movingFrame(type);
    const done = framed ? this.host.label() : "";
    if (framed) {
      const [state, stuck, go] = [
        this.host.temp(),
        this.host.temp(),
        this.host.label(),
      ];
      this.host.emit(
        inPlace
          ? `${state} = load i32, ptr ${base}`
          : `${state} = extractvalue ${t} ${whole}, 0`,
      );
      this.host.emit(`${stuck} = icmp eq i32 ${state}, ${UNWINDING}`);
      this.host.emit(`br i1 ${stuck}, label %${done}, label %${go}`);
      this.host.startBlock(go);
    }
    let owed: { v: string; type: Type; slot?: string; home?: boolean }[] = [];
    for (const [part, i] of this.dropped(type)) {
      if (!this.host.needsDrop(part)) continue;
      const v = this.host.temp();
      if (inPlace) {
        this.host.emit(
          `${v} = getelementptr ${t}, ptr ${base}, i32 0, i32 ${i}`,
        );
        owed.push({ v, type: part, slot: v, home: true });
      } else {
        this.host.emit(`${v} = extractvalue ${t} ${whole}, ${i}`);
        owed.push({ v, type: part });
      }
    }
    // A pad drops what is pending from the last, so the first part goes on last.
    owed.reverse();
    const parts = owed.map((p) => ({ v: p.v, type: p.type }));
    for (const p of owed) this.host.pending.push(p.clone());
    for (let i = parts.length; i > 0; i--) {
      const v = parts[i - 1]!.v;
      const part = parts[i - 1]!.type;
      this.host.pending.pop();
      if (inPlace) {
        const read = this.host.temp();
        this.statements().droppedAt(v, read, part);
      } else this.host.dispose(v, part);
    }
    if (framed) {
      this.host.emit(`br label %${done}`);
      this.host.startBlock(done);
    }
  }

  // A binary operator's result from its operands' values: a comparison, or arithmetic.
  compareOperands(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "binary" }>>,
    condition: string | undefined,
    a: string,
    b: string,
  ): string {
    // A literal, as a literal type argument is, compares by value, and so do numbers of different
    // kinds, as an instance's argument and a value of its bound may be.
    const [lt, rt] = [
      this.host.tables.typing.lower(this.host.valueType(e.left)),
      this.host.tables.typing.lower(this.host.valueType(e.right)),
    ];
    if (
      (e.op === "===" || e.op === "!==") &&
      (lt !== rt || this.host.kindOf(lt) === "literal")
    ) {
      const same = new Conversions(this.host).equals(a, lt, b, rt);
      if (e.op === "===") return same;
      const differ = this.host.temp();
      this.host.emit(`${differ} = xor i1 ${same}, true`);
      return differ;
    }
    if (condition !== undefined && condition !== "") {
      const [la, ra] = [
        this.host.tables.typing.plainOf(lt),
        this.host.tables.typing.plainOf(rt),
      ];
      if (
        isInteger(la) &&
        isInteger(ra) &&
        (la !== ra || lt !== la || rt !== ra)
      )
        return new Conversions(this.host).compareIntegers(
          e.op,
          literalOf(this.host.tables.typing, lt) ?? a,
          la,
          literalOf(this.host.tables.typing, rt) ?? b,
          ra,
        );
    }
    // An operand keeps a literal type only when both are the same string literal.
    const type = this.host.coercionAt(e.left) ?? this.host.typeAt(e.left)!;
    if (condition === undefined || condition === "")
      return this.numbers().numeric(
        e.op,
        a,
        b,
        { start: e.start, end: e.end },
        type,
      );
    // Empty values are always equal.
    if (type === "null" || type === "void") return String(e.op === "===");
    // Raw pointers compare by address.
    if (this.host.kindOf(type) === "pointer") {
      const same = this.host.temp();
      this.host.emit(`${same} = icmp ${condition} ptr ${a}, ${b}`);
      return same;
    }
    // Values holding objects, arrays or instances compare part by part.
    if (compound(this.host.tables.typing, type)) {
      const same = this.deepEquals(a, b, type, type);
      if (e.op === "===") return same;
      const differ = this.host.temp();
      this.host.emit(`${differ} = xor i1 ${same}, true`);
      return differ;
    }
    const result = this.host.temp();
    if (
      isFloat(type) &&
      this.host.floats !== "eq" &&
      (e.op === "===" || e.op === "!==")
    ) {
      const same = new Conversions(this.host).equalFloats(a, b, type);
      if (e.op === "===") return same;
      this.host.emit(`${result} = xor i1 ${same}, true`);
      return result;
    }
    if (isFloat(type)) {
      this.host.emit(
        `${result} = fcmp ${FLOAT_COMPARISON.get(e.op)!} ${this.host.llvm(type)} ${a}, ${b}`,
      );
      return result;
    }
    // Strings and bigints compare by the runtime's order: below, equal or above zero.
    if (type === "string" || type === "bigint") {
      const order = this.host.temp();
      this.host.emit(
        `${order} = call i32 @fsh_rt_${type === "string" ? "str" : "big"}_compare(ptr ${a}, ptr ${b})`,
      );
      this.host.emit(`${result} = icmp ${condition} i32 ${order}, 0`);
      return result;
    }
    // An ordering of unsigned numbers compares them as unsigned.
    const unsigned =
      isInteger(type) && !integerInfo(type).signed && condition.startsWith("s");
    this.host.emit(
      `${result} = icmp ${unsigned ? `u${condition.slice(1)}` : condition} ${this.host.llvm(type)} ${a}, ${b}`,
    );
    return result;
  }

  // Whether two values of compound types are equal, part by part, through the function made for
  // the types, which a type holding itself calls again.
  deepEquals(
    this: Mut<this>,
    a: string,
    b: string,
    type: Type,
    other: Type,
  ): string {
    const kind = this.host.floats;
    const [t, u] = [this.host.llvm(type), this.host.llvm(other)];
    let described2 = this.host.tables.typing.described(type);
    let owner = typeOwner(type);
    // Two types' function is kept by what they are.
    let across = "";
    if (other !== type) {
      described2 += ` and ${this.host.tables.typing.described(other)}`;
      owner += ` and ${typeOwner(other)}`;
      across = `${kind} ${owner}`;
    }
    let name =
      across !== ""
        ? this.host.glueByShape.get(across)
        : kind === "same"
          ? this.host.sameComparers.get(type)
          : kind === "zero"
            ? this.host.zeroComparers.get(type)
            : this.host.comparers.get(type);
    if (name === undefined || name === "") {
      name = `@fsh.${kind}.${this.host.stableId(kind, described2, owner)}`;
      if (across !== "") this.host.glueByShape.set(across, name);
      else if (kind === "same") this.host.sameComparers.set(type, name);
      else if (kind === "zero") this.host.zeroComparers.set(type, name);
      else this.host.comparers.set(type, name);
      const saved = this.host.setAside();
      const same =
        other === type
          ? this.compareParts("%a", "%b", type as Exclude<Type, string>)
          : this.compareAcross(
              type as Exclude<Type, string>,
              other as Exclude<Type, string>,
            );
      this.host.emit(`ret i1 ${same}`);
      this.host.out.push(`define internal i1 ${name}(${t} %a, ${u} %b) unnamed_addr {`);
      this.host.out.push("entry:");
      for (const pushed of this.host.allocas) this.host.out.push(pushed);
      for (const pushed of this.host.body) this.host.out.push(pushed);
      this.host.out.push("}");
      this.host.out.push("");
      this.host.takeUp(saved);
    }
    const result = this.host.temp();
    this.host.emit(`${result} = call i1 ${name}(${t} ${a}, ${u} ${b})`);
    return result;
  }

  // Whether `%a` and `%b`, objects, tuples or arrays of two types, hold equal parts, a field only
  // one has being empty.
  private compareAcross(
    this: Mut<this>,
    type: Exclude<Type, string>,
    other: Exclude<Type, string>,
  ): string {
    const [ra, rb] = [
      this.host.tables.typing.rec(type),
      this.host.tables.typing.rec(other),
    ];
    if (
      (ra.kind === "array" || ra.kind === "fixed") &&
      (rb.kind === "array" || rb.kind === "fixed")
    )
      return this.compareItems("%a", type, ra.element, "%b", other, rb.element);
    if (
      (ra.kind === "array" || ra.kind === "fixed") &&
      rb.kind === "object" &&
      rb.tuple === true &&
      rb.rest === undefined
    )
      return this.compareArrayTuple("%a", type, ra.element, "%b", other);
    if (
      ra.kind === "object" &&
      ra.tuple === true &&
      ra.rest === undefined &&
      (rb.kind === "array" || rb.kind === "fixed")
    )
      return this.compareArrayTuple("%b", other, rb.element, "%a", type);
    let names: string[] = [];
    for (const f of [...ra.fields, ...rb.fields])
      if (!names.includes(f.name)) names.push(f.name);
    let all = "true";
    for (const name of names) {
      const [x, t] = this.fieldOrEmpty("%a", type, name);
      const [y, u] = this.fieldOrEmpty("%b", other, name);
      const same = new Conversions(this.host).equals(x, t, y, u);
      const next = this.host.temp();
      this.host.emit(`${next} = and i1 ${all}, ${same}`);
      all = next;
    }
    return all;
  }

  // Whether an array (or fixed array) and a tuple hold equal elements: checks length first before
  // loading any elements from the array's buffer.
  private compareArrayTuple(
    this: Mut<this>,
    arrVal: string,
    arrType: Exclude<Type, string>,
    arrElem: Type,
    tupVal: string,
    tupType: Exclude<Type, string>,
  ): string {
    const fields = this.host.tables.typing.rec(tupType).fields.slice();
    const [data, length] = this.items(arrVal, arrType);
    const sameLen = this.host.temp();
    this.host.emit(`${sameLen} = icmp eq i64 ${length}, ${fields.length}`);
    if (fields.length === 0) return sameLen;
    const result = this.host.alloca("i1");
    this.host.emit(`store i1 false, ptr ${result}`);
    const body = this.host.label();
    const done = this.host.label();
    this.host.emit(`br i1 ${sameLen}, label %${body}, label %${done}`);
    this.host.startBlock(body);
    const elemLlvm = this.host.llvm(arrElem);
    let all = "true";
    for (let i: usize = 0; i < fields.length; i++) {
      const name = String(i);
      const slot = this.host.temp();
      const x = this.host.temp();
      this.host.emit(
        `${slot} = getelementptr ${elemLlvm}, ptr ${data}, i64 ${i}`,
      );
      this.host.emit(`${x} = load ${elemLlvm}, ptr ${slot}`);
      const [y, u] = this.fieldOrEmpty(tupVal, tupType, name);
      const same = new Conversions(this.host).equals(x, arrElem, y, u);
      const next = this.host.temp();
      this.host.emit(`${next} = and i1 ${all}, ${same}`);
      all = next;
    }
    this.host.emit(`store i1 ${all}, ptr ${result}`);
    this.host.emit(`br label %${done}`);
    this.host.startBlock(done);
    const out = this.host.temp();
    this.host.emit(`${out} = load i1, ptr ${result}`);
    return out;
  }

  // An object's field and its type, or an empty value where the type has none of that name.
  private fieldOrEmpty(
    this: Mut<this>,
    v: string,
    type: Exclude<Type, string>,
    name: string,
  ): [string, Type] {
    const field = this.host.tables.typing.field(type, name);
    if (field === undefined) return ["null", "null"];
    const path = this.host.tables.typing.fieldPath(type as ObjectType, name);
    const read = this.host.temp();
    this.host.emit(
      `${read} = extractvalue ${this.host.llvm(type)} ${v}, ${path.join(", ")}`,
    );
    return [read, field.type];
  }

  // Where an array's elements are and how many it has.
  private items(
    this: Mut<this>,
    v: string,
    type: Exclude<Type, string>,
  ): [string, string] {
    const r = this.host.tables.typing.rec(type);
    const [data, length] = [this.host.temp(), this.host.temp()];
    if (r.kind !== "fixed") {
      this.host.emit(`${length} = extractvalue ${ARRAY} ${v}, 1`);
      this.host.emit(`${data} = extractvalue ${ARRAY} ${v}, 0`);
      return [data, length];
    }
    const t = this.host.llvm(type);
    const slot = this.host.alloca(t);
    this.host.emit(`store ${t} ${v}, ptr ${slot}`);
    this.host.emit(`${length} = add i64 0, ${r.size}`);
    this.host.emit(`${data} = getelementptr ${t}, ptr ${slot}, i32 0, i32 0`);
    return [data, length];
  }

  // Whether two arrays are equal, element by element in a loop once their lengths agree.
  private compareItems(
    this: Mut<this>,
    a: string,
    type: Exclude<Type, string>,
    held: Type,
    b: string,
    other: Exclude<Type, string>,
    otherHeld: Type,
  ): string {
    const halfA = this.arrays().isHalf(type);
    const halfB = this.arrays().isHalf(other);
    const [element, otherElement] = [
      halfA ? "half" : this.host.llvm(held),
      halfB ? "half" : this.host.llvm(otherHeld),
    ];
    const result = this.host.alloca("i1");
    this.host.emit(`store i1 true, ptr ${result}`);
    const [data, length] = this.items(a, type);
    const [otherData, otherLength] = this.items(b, other);
    const same = this.host.temp();
    this.host.emit(`${same} = icmp eq i64 ${length}, ${otherLength}`);
    const index = this.host.alloca("i64");
    this.host.emit(`store i64 0, ptr ${index}`);
    const [head, loop, differ, done] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`br i1 ${same}, label %${head}, label %${differ}`);
    this.host.startBlock(head);
    const [i, more] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${i} = load i64, ptr ${index}`);
    this.host.emit(`${more} = icmp ult i64 ${i}, ${length}`);
    this.host.emit(`br i1 ${more}, label %${loop}, label %${done}`);
    this.host.startBlock(loop);
    const [at, bt, next] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${at} = getelementptr ${element}, ptr ${data}, i64 ${i}`);
    this.host.emit(
      `${bt} = getelementptr ${otherElement}, ptr ${otherData}, i64 ${i}`,
    );
    let x: string;
    if (halfA) {
      x = this.arrays().loadHalf(at);
    } else {
      x = this.host.temp();
      this.host.emit(`${x} = load ${element}, ptr ${at}`);
    }
    let y: string;
    if (halfB) {
      y = this.arrays().loadHalf(bt);
    } else {
      y = this.host.temp();
      this.host.emit(`${y} = load ${otherElement}, ptr ${bt}`);
    }
    const equal = new Conversions(this.host).equals(x, held, y, otherHeld);
    this.host.emit(`${next} = add i64 ${i}, 1`);
    this.host.emit(`store i64 ${next}, ptr ${index}`);
    this.host.emit(`br i1 ${equal}, label %${head}, label %${differ}`);
    this.host.startBlock(differ);
    this.host.emit(`store i1 false, ptr ${result}`);
    this.host.emit(`br label %${done}`);
    this.host.startBlock(done);
    const out = this.host.temp();
    this.host.emit(`${out} = load i1, ptr ${result}`);
    return out;
  }

  // Whether everything in `v`, an array, a Map, a Set, a tuple or an object held as `held`, is what
  // a `part` holds, told by its value: through a function made for the types, which a type holding
  // itself calls again.
  insideHolds(this: Mut<this>, v: string, held: Type, part: Type): string {
    const t = this.host.llvm(held);
    const key = `inside ${typeOwner(held)} ${typeOwner(part)}`;
    let name = this.host.glueByShape.get(key);
    if (name === undefined) {
      const described = `${this.host.tables.typing.described(held)} as ${this.host.tables.typing.show(part)}`;
      name = `@fsh.inside.${this.host.stableId("inside", described, key)}`;
      this.host.glueByShape.set(key, name);
      const saved = this.host.setAside();
      const holds = this.eachInside(held, part);
      this.host.emit(`ret i1 ${holds}`);
      this.host.out.push(`define internal i1 ${name}(${t} %v) unnamed_addr {`);
      this.host.out.push("entry:");
      for (const pushed of this.host.allocas) this.host.out.push(pushed);
      for (const pushed of this.host.body) this.host.out.push(pushed);
      this.host.out.push("}");
      this.host.out.push("");
      this.host.takeUp(saved);
    }
    const result = this.host.temp();
    this.host.emit(`${result} = call i1 ${name}(${t} ${v})`);
    return result;
  }

  // The body of `insideHolds`: a Map's entries or an array's elements in a loop left at the first
  // that isn't one, or an object's fields.
  private eachInside(this: Mut<this>, held: Type, part: Type): string {
    const h = this.host.recOf(held)!;
    const p = this.host.recOf(part)!;
    const is = (cg: Mut<H>, x: string, type: Type, wants: Type) => {
      const parts = cg.tables.typing.heldParts(wants);
      return new Conversions(cg).holdsWhere(x, type, { by: "traits", parts });
    };
    if (h.kind === "object") {
      let all = "true";
      for (const f of p.fields) {
        const own = this.host.tables.typing.field(held as ObjectType, f.name);
        if (own === undefined || !this.host.tables.typing.toldByValue(f.type))
          continue;
        const path = this.host.tables.typing.fieldPath(
          held as ObjectType,
          f.name,
        );
        const [x, both] = [this.host.temp(), this.host.temp()];
        this.host.emit(
          `${x} = extractvalue ${this.host.llvm(held)} %v, ${path.join(", ")}`,
        );
        const one = is(this.host, x, own.type, f.type);
        this.host.emit(`${both} = and i1 ${all}, ${one}`);
        all = both;
      }
      return all;
    }
    const map = h.kind === "map";
    let data = "";
    let length: string;
    if (map) {
      length = this.host.temp();
      this.host.emit(`${length} = call i64 @fsh_rt_map_used(ptr %v)`);
    } else [data, length] = this.items("%v", held as Exclude<Type, string>);
    const index = this.host.alloca("i64");
    this.host.emit(`store i64 0, ptr ${index}`);
    const [head, body, next, done] = [
      this.host.label(),
      this.host.label(),
      this.host.label(),
      this.host.label(),
    ];
    const result = this.host.alloca("i1");
    this.host.emit(`store i1 true, ptr ${result}`);
    this.host.emit(`br label %${head}`);
    this.host.startBlock(head);
    const [i, more] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${i} = load i64, ptr ${index}`);
    this.host.emit(`${more} = icmp ult i64 ${i}, ${length}`);
    this.host.emit(`br i1 ${more}, label %${body}, label %${done}`);
    this.host.startBlock(body);
    let all = "true";
    if (h.kind === "map" && p.kind === "map") {
      const entry = this.host.entryType(held as MapType);
      const [at, state, live, there] = [
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.label(),
      ];
      this.host.emit(`${at} = call ptr @fsh_rt_map_at(ptr %v, i64 ${i})`);
      this.host.emit(`${state} = load i64, ptr ${at}`);
      this.host.emit(`${live} = icmp eq i64 ${state}, 1`);
      this.host.emit(`br i1 ${live}, label %${there}, label %${next}`);
      this.host.startBlock(there);
      let kept: [Type, Type, i64][] = [[h.key, p.key, 3]];
      if (!h.set) kept.push([h.value, p.value, 4]);
      for (const [own, wants, k] of kept) {
        if (!this.host.tables.typing.toldByValue(wants)) continue;
        const [slot, x, both] = [
          this.host.temp(),
          this.host.temp(),
          this.host.temp(),
        ];
        this.host.emit(
          `${slot} = getelementptr ${entry}, ptr ${at}, i64 0, i32 ${k}`,
        );
        this.host.emit(`${x} = load ${this.host.llvm(own)}, ptr ${slot}`);
        const one = is(this.host, x, own, wants);
        this.host.emit(`${both} = and i1 ${all}, ${one}`);
        all = both;
      }
    } else if (
      (h.kind === "array" || h.kind === "fixed") &&
      (p.kind === "array" || p.kind === "fixed")
    ) {
      const element = this.host.llvm(h.element);
      const [at, x] = [this.host.temp(), this.host.temp()];
      this.host.emit(`${at} = getelementptr ${element}, ptr ${data}, i64 ${i}`);
      this.host.emit(`${x} = load ${element}, ptr ${at}`);
      all = is(this.host, x, h.element, p.element);
    }
    this.host.emit(`store i1 ${all}, ptr ${result}`);
    this.host.emit(`br i1 ${all}, label %${next}, label %${done}`);
    this.host.startBlock(next);
    const after = this.host.temp();
    this.host.emit(`${after} = add i64 ${i}, 1`);
    this.host.emit(`store i64 ${after}, ptr ${index}`);
    this.host.emit(`br label %${head}`);
    this.host.startBlock(done);
    const out = this.host.temp();
    this.host.emit(`${out} = load i1, ptr ${result}`);
    return out;
  }

  // Whether every part of two values of a compound type is equal.
  compareParts(
    this: Mut<this>,
    a: string,
    b: string,
    type: Exclude<Type, string>,
  ): string {
    const r = this.host.tables.typing.rec(type);
    const both = (cg: Mut<H>, x: string, y: string, t: Type) =>
      new Conversions(cg).equals(x, t, y, t);
    const all = (cg: Mut<H>, results: string[]) =>
      results.reduce((acc, r) => {
        if (acc === "true") return r;
        const next = cg.temp();
        cg.emit(`${next} = and i1 ${acc}, ${r}`);
        return next;
      }, "true");
    if (r.kind === "recursive") {
      const [x, y] = [this.host.temp(), this.host.temp()];
      this.host.emit(`${x} = load ${this.host.llvm(r.of)}, ptr ${a}`);
      this.host.emit(`${y} = load ${this.host.llvm(r.of)}, ptr ${b}`);
      return both(this.host, x, y, r.of);
    }
    if (r.kind === "array" || r.kind === "fixed")
      return this.compareItems(a, type, r.element, b, type, r.element);
    // An instance compares through its class's `equals`, which takes the other by reference.
    const own =
      r.kind === "class"
        ? this.host.tables.equalities.get(type as ClassType)
        : undefined;
    if (own !== undefined) {
      const [x, y] = [
        this.host.alloca(this.host.llvm(type)),
        this.host.alloca(this.host.llvm(type)),
      ];
      this.host.emit(`store ${this.host.llvm(type)} ${a}, ptr ${x}`);
      this.host.emit(`store ${this.host.llvm(type)} ${b}, ptr ${y}`);
      const part = this.host.bodyAt(own).owner!;
      const upcast2 = this.host.upcast(x, type as ClassType, part);
      const part2 = this.host.bodyAt(own).owner!;
      const list = [`ptr ${this.host.upcast(y, type as ClassType, part2)}`];
      return this.transfers().invoke(own, upcast2, list)!;
    }
    // An object, an instance or an enum's member: its fields, a base first.
    const map2 = this.host.parts(type).map(([t, i]) => {
      const [x, y] = [this.host.temp(), this.host.temp()];
      this.host.emit(`${x} = extractvalue ${this.host.llvm(type)} ${a}, ${i}`);
      this.host.emit(`${y} = extractvalue ${this.host.llvm(type)} ${b}, ${i}`);
      return both(this.host, x, y, t);
    });
    return all(this.host, map2);
  }

  // `JSON.stringify(x)`: x written into a new writer, whose text becomes the string.
  stringifyCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
  ): string {
    const x: Ref<Expr> = e.args[0]!;
    const v = this.host.value(x, false);
    const w = this.host.temp();
    this.host.emit(`${w} = call ptr @fsh_rt_json_new()`);
    const part =
      this.host.tree().spelledOf(x.id) ??
      this.host.coercionAt(x) ??
      this.host.typeAt(x)!;
    this.jsonWrite(w, v, part);
    const result = this.host.temp();
    if (e.args.length === 1)
      this.host.emit(`${result} = call ptr @fsh_rt_json_done(ptr ${w})`);
    else {
      const shaped = this.jsonShape(
        e.args[1]!,
        e.args.length > 2 ? e.args[2]! : undefined,
        w,
      );
      this.host.emit(`${result} = call ptr ${shaped}`);
    }
    if (!this.host.typed(e))
      this.host.pending.push({ v: result, type: "string" });
    return result;
  }

  // A value's JSON text, a new string, as `JSON.stringify(v)` gives it.
  jsonText(this: Mut<this>, v: string, type: Type): string {
    const [w, s] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${w} = call ptr @fsh_rt_json_new()`);
    this.jsonWrite(w, v, type);
    this.host.emit(`${s} = call ptr @fsh_rt_json_done(ptr ${w})`);
    return s;
  }

  // `JSON.stringify`'s list of keys and indent: the runtime function shaping the text w holds,
  // with its arguments. A literal indent has no value at run time, so its gap is written here.
  jsonShape(
    this: Mut<this>,
    list: Ref<Expr>,
    indent: Ref<Expr> | undefined,
    w: string,
  ): string {
    let keys = "ptr null, i64 0, i64 0";
    if (this.host.typeAt(list) !== "null") {
      const array = this.host.value(list, false);
      const [p, n] = [this.host.temp(), this.host.temp()];
      this.host.emit(`${p} = extractvalue ${ARRAY} ${array}, 0`);
      this.host.emit(`${n} = extractvalue ${ARRAY} ${array}, 1`);
      keys = `ptr ${p}, i64 ${n}, i64 1`;
    }
    const type = indent !== undefined ? this.host.typeAt(indent)! : "null";
    const literal = this.host.recOf(type);
    if (type === "null" || literal?.kind === "literal") {
      const value = literal?.kind === "literal" ? literal.value : "";
      let gap = typeof value === "string" ? value : "";
      if (typeof value === "bigint")
        for (let i = 0n; i < value && i < 10n; i++) gap += " ";
      const bytes = new TextEncoder().encode(gap).length;
      return `@fsh_rt_json_shape(ptr ${w}, ${keys}, ptr ${bytes === 0 ? "null" : this.host.cString(gap)}, i64 ${bytes})`;
    }
    const v = this.host.value(indent!, false);
    if (type === "string")
      return `@fsh_rt_json_shape_gap(ptr ${w}, ${keys}, ptr ${v})`;
    let wide = v;
    if (type === "f32") {
      wide = this.host.temp();
      this.host.emit(`${wide} = fpext float ${v} to double`);
    } else if (isInteger(type)) {
      const { bits, signed } = integerInfo(type);
      wide = this.host.temp();
      this.host.emit(
        `${wide} = ${signed ? "sitofp" : "uitofp"} i${bits} ${v} to double`,
      );
    }
    return `@fsh_rt_json_shape_spaces(ptr ${w}, ${keys}, double ${wide})`;
  }

  // Writes a value as JSON, through the function made for its type when it has parts.
  // The type as written is kept beside the lowered one, which forgets how a field was
  // spelled: an empty `x?: T` is left out, as JavaScript leaves out an undefined field.
  jsonWrite(this: Mut<this>, w: string, v: string, type: Type): void {
    const t = this.host.tables.typing.lower(type);
    if (
      typeof t === "string" ||
      this.host.tables.typing.kindOf(t) === "literal"
    ) {
      this.jsonScalar(w, v, t);
      return;
    }
    const written = this.host.asWritten(type);
    let name = this.host.jsonWriters.get(written);
    if (name === undefined || name === "") {
      const described2 = this.host.tables.typing.described(written);
      name = `@fsh.json.${this.host.stableId("json", described2, typeOwner(written))}`;
      this.host.jsonWriters.set(written, name);
      const saved = this.host.setAside();
      this.jsonParts("%w", "%v", t, written);
      this.host.emit("ret void");
      this.host.out.push(
        `define internal void ${name}(ptr %w, ${this.host.llvm(t)} %v) unnamed_addr {`,
      );
      this.host.out.push("entry:");
      for (const pushed of this.host.allocas) this.host.out.push(pushed);
      for (const pushed of this.host.body) this.host.out.push(pushed);
      this.host.out.push("}");
      this.host.out.push("");
      this.host.takeUp(saved);
    }
    this.host.emit(`call void ${name}(ptr ${w}, ${this.host.llvm(t)} ${v})`);
  }

  jsonRaw(this: Mut<this>, w: string, s: string) {
    const line = `call void @fsh_rt_json_raw(ptr ${w}, ptr ${this.host.cString(s)}, i64 ${new TextEncoder().encode(s).length})`;
    this.host.emit(line);
  }

  jsonScalar(this: Mut<this>, w: string, v: string, t: Type) {
    const literal = this.host.recOf(t);
    if (literal?.kind === "literal") {
      this.jsonRaw(
        w,
        typeof literal.value === "string"
          ? JSON.stringify(literal.value)
          : literalText(literal.value),
      );
      return;
    }
    if (t === "null" || t === "never") {
      this.jsonRaw(w, "null");
      return;
    }
    if (t === "string") {
      this.host.emit(`call void @fsh_rt_json_string(ptr ${w}, ptr ${v})`);
      return;
    }
    if (t === "boolean") {
      const [yes, no, done] = [
        this.host.label(),
        this.host.label(),
        this.host.label(),
      ];
      this.host.emit(`br i1 ${v}, label %${yes}, label %${no}`);
      this.host.startBlock(yes);
      this.jsonRaw(w, "true");
      this.host.emit(`br label %${done}`);
      this.host.startBlock(no);
      this.jsonRaw(w, "false");
      this.host.emit(`br label %${done}`);
      this.host.startBlock(done);
      return;
    }
    if (isFloat(t)) {
      let wide = v;
      if (t === "f32") {
        wide = this.host.temp();
        this.host.emit(`${wide} = fpext float ${v} to double`);
      }
      this.host.emit(
        `call void @fsh_rt_json_f64(ptr ${w}, double ${wide}, i32 ${t === "f32" ? 1 : 0})`,
      );
      return;
    }
    const { bits, signed } = integerInfo(t as Integer);
    if (bits === 128) {
      this.host.emit(
        `call void @fsh_rt_json_${signed ? "i" : "u"}128(ptr ${w}, i128 ${v})`,
      );
      return;
    }
    let wide = v;
    if (bits < 64) {
      wide = this.host.temp();
      this.host.emit(
        `${wide} = ${signed ? "sext" : "zext"} i${bits} ${v} to i64`,
      );
    }
    this.host.emit(
      `call void @fsh_rt_json_${signed ? "i64" : "u64"}(ptr ${w}, i64 ${wide})`,
    );
  }

  // A part of `written` where `lowered` has the same shape, so its spelling can be read.
  writtenPart(
    this: Mut<this>,
    written: Type,
    lowered: Exclude<Type, string>,
    part: (cg: Mut<H>, t: Exclude<Type, string>) => Type | undefined,
  ): Type | undefined {
    return typeof written !== "string" &&
      this.host.tables.typing.kindOf(written) ===
        this.host.tables.typing.kindOf(lowered)
      ? part(this.host, written)
      : undefined;
  }

  // A union's members as written, each beside the lowered member it lowers to: members sort by
  // their keys, which spelling changes, so a written member may sit at another index.
  writtenMembers(this: Mut<this>, written: Type, t: UnionType): Type[] {
    const spelled = this.host.writtenShape(written, t) as UnionType | undefined;
    let as: Type[] = [];
    if (spelled !== undefined) {
      const written2 = this.host.tables.typing.membersAsWritten(spelled);
      for (const s of written2) as.push(s);
    }
    let out: Type[] = [];
    const lowered = this.host.tables.typing
      .rec(t)
      .members.map((m) => this.host.tables.typing.unboxed(m));
    for (const m of lowered) {
      let found: Type | undefined = undefined;
      for (const s of as)
        if (found === undefined && this.host.tables.typing.lower(s) === m)
          found = s;
      out.push(found !== undefined ? found : m);
    }
    return out;
  }

  jsonParts(
    this: Mut<this>,
    w: string,
    v: string,
    t: Exclude<Type, string>,
    written: Type = t,
  ) {
    const r = this.host.tables.typing.rec(t);
    if (r.kind === "ref" || r.kind === "recursive") {
      const to = r.kind === "ref" ? r.to : r.of;
      const held = this.host.temp();
      const lower2 = this.host.tables.typing.lower(to);
      const line = `${held} = load ${this.host.llvm(lower2)}, ptr ${v}`;
      this.host.emit(line);
      const part =
        this.writtenPart(written, t, (cg, x) => {
          const held = cg.tables.typing.rec(x);
          return held.kind === "ref"
            ? held.to
            : held.kind === "recursive"
              ? held.of
              : undefined;
        }) ?? to;
      this.jsonWrite(w, held, part);
      return;
    }
    if (r.kind === "array" || r.kind === "fixed") {
      const part2 =
        this.writtenPart(written, t, (cg, x) => {
          const held = cg.tables.typing.rec(x);
          return held.kind === "array" || held.kind === "fixed"
            ? held.element
            : undefined;
        }) ?? r.element;
      this.jsonElements(w, v, t as ArrayType | FixedType, part2);
      return;
    }
    if (r.kind === "map") {
      const part3 =
        this.writtenPart(
          written,
          t,
          (cg, x) => cg.tables.typing.rec(x as MapType).value,
        ) ?? r.value;
      this.host.jsonEntries(w, v, t as MapType, part3);
      return;
    }
    if (r.kind === "union") {
      const writtenMembers2 = this.writtenMembers(written, t as UnionType);
      this.host.jsonMember(w, v, t as UnionType, writtenMembers2);
      return;
    }
    if (r.kind === "variant") {
      if (r.fields.length === 0) {
        this.jsonRaw(w, JSON.stringify(r.member));
        return;
      }
      this.jsonRaw(w, `{${JSON.stringify(r.member)}:`);
      if (r.fields.length > 1) this.jsonRaw(w, "[");
      let iAt: usize = 0;
      for (const f of r.fields) {
        const i = iAt;
        iAt++;
        if (i > 0) this.jsonRaw(w, ",");
        const x = this.host.temp();
        this.host.emit(
          `${x} = extractvalue ${this.host.llvm(t)} ${v}, ${this.host.tables.typing.fieldSlot(t, i)}`,
        );
        this.jsonWrite(w, x, f.type);
      }
      this.jsonRaw(w, r.fields.length > 1 ? "]}" : "}");
      return;
    }
    if (r.kind === "class" && r.raw === true) {
      const text = this.host.temp();
      this.host.emit(
        `${text} = extractvalue ${this.host.llvm(t)} ${v}, ${this.host.tables.typing.fieldSlot(t, 0)}`,
      );
      this.host.emit(`call void @fsh_rt_json_write_raw(ptr ${w}, ptr ${text})`);
      return;
    }
    if (r.kind === "class" && r.date === true) {
      const ms = this.host.temp();
      this.host.emit(
        `${ms} = extractvalue ${this.host.llvm(t)} ${v}, ${this.host.tables.typing.fieldSlot(t, 0)}`,
      );
      this.host.emit(`call void @fsh_rt_json_date(ptr ${w}, i64 ${ms})`);
      return;
    }
    if (r.kind === "class") {
      const toJson = this.host.tables.toJsons.get(t as ClassType);
      if (toJson !== undefined) {
        const toJsonId = toJson.id;
        const toJsonReturns = toJson.returns;
        const slot = this.host.alloca(this.host.llvm(t));
        this.host.emit(`store ${this.host.llvm(t)} ${v}, ptr ${slot}`);
        const owner = this.host.bodyAt(toJsonId).owner!;
        const selfPtr = this.host.upcast(slot, t as ClassType, owner);
        let paramSpecs: { type: Type; rest: boolean }[] = [];
        const inst = this.host.tables.arenas.instanceOf(toJsonId);
        const body = this.host.tables.arenas.bodyOf(inst.body);
        for (const p of body.params) {
          const local = inst.locals.get(p)!;
          paramSpecs.push({
            type: this.host.tables.arenas.localOf(local).type,
            rest: p.rest,
          });
        }
        let args: string[] = [];
        for (const ps of paramSpecs) {
          const llvmType = this.host.llvm(ps.type);
          const val = ps.rest
            ? "zeroinitializer"
            : this.host.convert("zeroinitializer", "null", ps.type);
          args.push(`${llvmType} ${val}`);
        }
        const res = this.transfers().invoke(toJsonId, selfPtr, args);
        if (res !== undefined) {
          this.jsonWrite(w, res, toJsonReturns);
          const loweredRet = this.host.tables.typing.lower(toJsonReturns);
          this.host.dispose(res, loweredRet);
        }
        return;
      }
      const ver = this.host.tables.versionedTypes.get(written)?.version;
      this.jsonObject(
        w,
        v,
        t as ClassType,
        this.host.jsonFields(this.host.classShape(written, t), false, true),
        ver,
      );
      return;
    }
    const object = t as ObjectType;
    const as = this.host.spelledFields(written, object);
    if (this.host.tables.typing.isTuple(object)) {
      const [order, rest] = this.host.tupleOrder(object);
      const length =
        this.host.tables.typing.rec(object).required === undefined
          ? undefined
          : this.invocation().tupleLength(v, object);
      const many = (cg: Mut<H>) => {
        const x = cg.temp();
        cg.emit(
          `${x} = extractvalue ${cg.llvm(t)} ${v}, ${cg.tables.typing.fieldSlot(object, rest!.i)}`,
        );
        return x;
      };
      const tail = this.host.tupleTailOrder(object);
      if (rest !== undefined && order.length === 0 && tail.length === 0) {
        const many2 = many(this.host);
        this.jsonElements(
          w,
          many2,
          rest.f.type as ArrayType,
          this.host.tables.typing.rec(as[rest.i]!.type as ArrayType).element,
        );
        return;
      }
      this.jsonRaw(w, "[");
      let nAt: usize = 0;
      for (const { i } of order) {
        const n = nAt;
        nAt++;
        this.invocation().present(length, n as usize, (cg) => {
          if (n > 0) new Glue(cg).jsonRaw(w, ",");
          const x = cg.temp();
          cg.emit(
            `${x} = extractvalue ${cg.llvm(t)} ${v}, ${cg.tables.typing.fieldSlot(object, i)}`,
          );
          new Glue(cg).jsonWrite(w, x, as[i]!.type);
        });
      }
      if (rest !== undefined) {
        const many3 = many(this.host);
        this.jsonElements(
          w,
          many3,
          rest.f.type as ArrayType,
          this.host.tables.typing.rec(as[rest.i]!.type as ArrayType).element,
          true,
          order.length > 0,
        );
        for (let k: usize = 0; k < tail.length; k++) {
          if (k === 0)
            this.invocation().afterRest(many3, order.length, (cg) =>
              new Glue(cg).jsonRaw(w, ","),
            );
          else this.jsonRaw(w, ",");
          const x = this.host.temp();
          this.host.emit(
            `${x} = extractvalue ${this.host.llvm(t)} ${v}, ${this.host.tables.typing.fieldSlot(object, tail[k]!.i)}`,
          );
          this.jsonWrite(w, x, as[tail[k]!.i]!.type);
        }
      }
      this.jsonRaw(w, "]");
      return;
    }
    // Keys go in the order the type declares them, though the object is laid out sorted by name.
    const order =
      this.host.tables.typing.declaredOrder(written) ??
      this.host.tables.typing.declaredOrder(object);
    const fields = this.host.objectJsonFields(object, as);
    const ver = this.host.tables.versionedTypes.get(written)?.version;
    this.jsonObject(
      w,
      v,
      t,
      order === undefined
        ? fields
        : fields.toSorted(
            (a, b) => order.indexOf(a.name) - order.indexOf(b.name),
          ),
      ver,
    );
  }

  // Where an instance of a class extending Map or Set, itself or through its bases, holds the
  // collection, which it prints as.
  embeddedField(
    this: Mut<this>,
    c: ClassType,
  ): { path: usize[]; type: MapType } | undefined {
    const r = this.host.tables.typing.rec(c);
    const i = r.fields.findIndex((f) => f.name === EMBEDDED);
    if (i >= 0)
      return {
        path: [this.host.tables.typing.fieldSlot(c, i as usize)],
        type: this.host.tables.typing.lower(
          r.fields[i as usize]!.type,
        ) as MapType,
      };
    const inner = r.base !== undefined ? this.embeddedField(r.base) : undefined;
    return inner !== undefined
      ? { ...inner, path: [0, ...inner.path] }
      : undefined;
  }

  // An object's fields; one spelled `x?: T` is left out while empty, so whether a comma is
  // needed is known only as the fields are written.
  jsonObject(
    this: Mut<this>,
    w: string,
    v: string,
    t: Type,
    fields: Ref<JsonField[]>,
    version?: i64,
  ) {
    this.jsonRaw(w, version !== undefined ? `{"__v":${version}` : "{");
    const dynamic = fields.some((f) => f.omit === true);
    const wrote = dynamic ? this.host.alloca("i1") : "";
    if (dynamic)
      this.host.emit(
        `store i1 ${version !== undefined ? "true" : "false"}, ptr ${wrote}`,
      );
    let nAt: usize = 0;
    for (const f of fields) {
      const n = nAt;
      nAt++;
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
      const key = `${JSON.stringify(f.name)}:`;
      if (!dynamic)
        this.jsonRaw(w, `${n > 0 || version !== undefined ? "," : ""}${key}`);
      else {
        const [was, comma, bare] = [
          this.host.temp(),
          this.host.label(),
          this.host.label(),
        ];
        this.host.emit(`${was} = load i1, ptr ${wrote}`);
        this.host.emit(`br i1 ${was}, label %${comma}, label %${bare}`);
        this.host.startBlock(comma);
        this.jsonRaw(w, ",");
        this.host.emit(`br label %${bare}`);
        this.host.startBlock(bare);
        this.jsonRaw(w, key);
        this.host.emit(`store i1 true, ptr ${wrote}`);
      }
      this.jsonWrite(w, x, f.type);
      this.host.emit(`br label %${after}`);
      this.host.startBlock(after);
    }
    this.jsonRaw(w, "}");
  }

  // `bare` writes the elements alone, each after a comma, as a rest tuple's follow its fixed ones.
  // `bare` writes the elements without brackets, each after a comma unless `leading` is false,
  // when the first has none.
  jsonElements(
    this: Mut<this>,
    w: string,
    v: string,
    t: ArrayType | FixedType,
    written: Type,
    bare = false,
    leading = true,
  ) {
    const lower2 = this.host.tables.typing.lower(
      this.host.tables.typing.rec(t).element,
    );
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
    if (!bare) this.jsonRaw(w, "[");
    const index = this.host.alloca("i64");
    this.host.emit(`store i64 0, ptr ${index}`);
    const [head, loop, comma, item, done] = [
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
    const first = bare && leading ? "false" : this.host.temp();
    if (!(bare && leading)) this.host.emit(`${first} = icmp eq i64 ${i}, 0`);
    this.host.emit(`br i1 ${first}, label %${item}, label %${comma}`);
    this.host.startBlock(comma);
    this.jsonRaw(w, ",");
    this.host.emit(`br label %${item}`);
    this.host.startBlock(item);
    const [at, x, next] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(`${at} = getelementptr ${element}, ptr ${data}, i64 ${i}`);
    this.host.emit(`${x} = load ${element}, ptr ${at}`);
    this.jsonWrite(w, x, written);
    this.host.emit(`${next} = add i64 ${i}, 1`);
    this.host.emit(`store i64 ${next}, ptr ${index}`);
    this.host.emit(`br label %${head}`);
    this.host.startBlock(done);
    if (!bare) this.jsonRaw(w, "]");
  }

  // The string `console.table` prints for a value: its tree, laid out by the runtime as a table.
  tabled(this: Mut<this>, v: string, type: Type): string {
    const tree = this.host.inspectTree(v, type, "0");
    const text = this.host.temp();
    this.host.emit(`${text} = call ptr @fsh_rt_console_table(ptr ${tree})`);
    return text;
  }

  // The string `console.log` prints for a value: its tree, laid out by the runtime.
  inspected(this: Mut<this>, v: string, type: Type): string {
    const tree = this.host.inspectTree(v, type, "0");
    const text = this.host.temp();
    this.host.emit(`${text} = call ptr @fsh_rt_insp_done(ptr ${tree})`);
    return text;
  }

  // util.format's call: each argument described for the runtime's routine, which formats them.
  formatted(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    from: usize = 0,
  ): string {
    const n = e.args.length - from;
    const slots = this.host.alloca(`[${n} x ${FARG}]`);
    const needs = this.formatNeeds(e.args, from);
    for (let i: usize = 0; i < n; i++) {
      const a: Ref<Expr> = e.args[from + i]!;
      const v =
        a.kind === "string"
          ? this.host.text(a.value)
          : this.transfers().operand(a, e.args, from + i + 1);
      const at = this.host.temp();
      this.host.emit(
        `${at} = getelementptr [${n} x ${FARG}], ptr ${slots}, i32 0, i32 ${i}`,
      );
      this.host.describe(at, v, this.host.printedType(a), needs[i]!, "");
    }
    const result = this.host.temp();
    const line = `call ptr @fsh_rt_format(ptr ${slots}, i64 ${n}, ptr ${this.host.panicAt({ start: e.start, end: e.end })})`;
    this.transfers().unwinding(line, result);
    if (!this.host.typed(e))
      this.host.pending.push({ v: result, type: "string" });
    return result;
  }

  // Whether a first argument may be a format, a string with more arguments after it, as Node
  // formats one: a literal holding a percent sign, or a string known only at run time.
  formats(this: Mut<this>, args: Ref<Expr[]>, from: usize = 0): boolean {
    if (args.length < from + 2) return false;
    const first: Ref<Expr> = args[from]!;
    if (first.kind === "string") return first.value.includes("%");
    const t = this.host.tables.typing.lower(this.host.printedType(first));
    const text = (cg: Mut<H>, m: Type) => {
      const r = cg.recOf(m);
      return (
        m === "string" || (r?.kind === "literal" && typeof r.value === "string")
      );
    };
    const r = this.host.recOf(t);
    return (
      text(this.host, t) ||
      (r?.kind === "union" && r.members.some((m) => text(this.host, m)))
    );
  }

  // What each argument's description needs: a literal format says which specifier takes each,
  // so only that is built; one read at run time may ask anything of any.
  formatNeeds(
    this: Mut<this>,
    args: Ref<Expr[]>,
    from: usize = 0,
  ): { text: boolean; depth: i64; json: boolean }[] {
    const n = args.length - from;
    const format =
      n >= 2 && args[from]!.kind === "string" ? textOf(args[from]!) : undefined;
    let needs: { text: boolean; depth: i64; json: boolean }[] = [];
    if (format === undefined) {
      const inspected = !this.formats(args, from);
      for (let i: usize = 0; i < n; i++)
        needs.push(
          inspected
            ? { text: false, depth: 2, json: false }
            : {
                text: true,
                depth: 4,
                json: this.host.tree().isJsonArg(args[from + i]!.id),
              },
        );
      return needs;
    }
    const { specs, rest } = formatPlan(format, n);
    const DEPTHS: Record<string, i64> = { s: 0, O: 2, o: 4 };
    for (let i: usize = 0; i < n; i++) {
      if (i === 0 || i >= rest)
        needs.push({ text: false, depth: 2, json: false });
      else {
        const spec = specs[i - 1]!;
        needs.push({
          text: "dif".includes(spec),
          depth: DEPTHS[spec] ?? -1,
          json: spec === "j",
        });
      }
    }
    return needs;
  }

  // A print: `console.log` and its kin, and `print`. Every argument runs before anything prints,
  // as in JavaScript, and a first argument that may be a format prints what format gives.
  // `console.assert` prints, as Node's does, only when its condition fails, and `console.trace`
  // ends with the call's place.
  printing(this: Mut<this>, e: Ref<Extract<Expr, { kind: "call" }>>): void {
    const name = e.callee.kind === "member" ? e.callee.name : "log";
    const from: usize = name === "assert" ? 1 : 0;
    const condition = from > 0 ? this.host.value(e.args[0]!, false) : "";
    let pieces: (string | [string, Type])[] = [];
    // console.table's text, which the statement releases once printed.
    let table = "";
    let spreads = new Set<string>();
    // With a spread among them, the arguments print one by one and no format is read.
    const spreading = e.args.some((a) => this.host.tables.spreadArgs.has(a));
    if (!spreading && this.formats(e.args, from)) {
      // The statement releases the line, as it does a format call's value it drops.
      const piece: [string, Type] = [this.formatted(e, from), "string"];
      pieces.push(piece);
    } else {
      const evaluated = e.args.map((a, i) => {
        // A literal is written into the format, with no value to lower.
        if (a.kind === "string") this.host.began(a);
        return (i as usize) < from || a.kind === "string"
          ? ""
          : this.transfers().operand(a, e.args, (i as usize) + 1);
      });
      for (let i = from; i < e.args.length; i++) {
        const a: Ref<Expr> = e.args[i]!;
        if (a.kind === "string") pieces.push(a.value);
        else if (this.host.tables.spreadArgs.has(a)) {
          spreads.add(evaluated[i]!);
          const piece: [string, Type] = [evaluated[i]!, this.host.valueType(a)];
          pieces.push(piece);
        } else {
          const type =
            this.host.tree().spelledOf(a.id) ?? this.host.valueType(a);
          if (name === "table" && !plain(this.host.tables.typing, type))
            table = this.tabled(evaluated[i]!, type);
          const piece: [string, Type] =
            table !== "" ? [table, "string"] : [evaluated[i]!, type];
          pieces.push(piece);
        }
      }
    }
    const said = e.args.length > from;
    // Node joins its prefix to a message that is a string, and puts it before any other.
    const text = (cg: Mut<H>, a: Ref<Expr>) => {
      const t = cg.tables.typing.lower(cg.printedType(a));
      const r = cg.recOf(t);
      return (
        t === "string" || (r?.kind === "literal" && typeof r.value === "string")
      );
    };
    if (name === "assert")
      pieces.unshift(
        said && text(this.host, e.args[from]!)
          ? "Assertion failed:"
          : "Assertion failed",
      );
    if (name === "trace") pieces.unshift(said ? "Trace:" : "Trace");
    let done = "";
    if (name === "assert") {
      const fail = this.host.label();
      done = this.host.label();
      this.host.emit(`br i1 ${condition}, label %${done}, label %${fail}`);
      this.host.startBlock(fail);
    }
    const suffix =
      name === "trace"
        ? `\n    at ${this.host.where({ start: e.start, end: e.end })}`
        : "";
    // Node's group prints a line only when given something to print.
    const grouped = this.host.tables.grouped;
    if (name !== "group" || said)
      new Printer(this.host, printStream(e.callee), grouped).write(
        pieces,
        suffix,
        spreads,
      );
    if (table !== "")
      this.host.emit(`call void @fsh_rt_str_release(ptr ${table})`);
    if (done !== "") {
      this.host.emit(`br label %${done}`);
      this.host.startBlock(done);
    }
    if (name === "group")
      this.host.emit("call void @fsh_rt_console_group(i32 1)");
  }

  // `util.inspect(x, options)`, and `console.dir`, which prints what it gives to stdout. Each
  // option is read after the value, as JavaScript reads them: `depth` into the depth the tree
  // starts at, `compact` and `breakLength` into the layout's.
  inspectCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
  ): string | undefined {
    const a: Ref<Expr> = e.args[0]!;
    const [slot, result] = [this.host.alloca(FARG), this.host.temp()];
    const chosen =
      a.kind === "string" ? this.host.text(a.value) : this.host.value(a, false);
    let [start, compact, whole, width] = ["0", "3.0", "0", "80.0"];
    const options: Ref<Expr> = e.args[e.args.length - 1]!;
    if (e.args.length > 1 && options.kind === "object") {
      for (const p of options.props) {
        if (p.kind !== "property") continue;
        const key = typeof p.key === "string" ? p.key : "";
        const lowered = this.host.tables.typing.lower(
          this.host.valueType(p.value),
        );
        const t = literalBase(this.host.tables.typing, lowered);
        const v = t === "null" ? "" : this.host.value(p.value, false);
        if (t === "boolean") {
          whole = this.host.temp();
          this.host.emit(`${whole} = zext i1 ${v} to i32`);
          compact = "0.0";
          continue;
        }
        // null is no depth limit, as Infinity is.
        const x =
          t === "null"
            ? "0x7FF0000000000000"
            : this.numbers().cast(v, t, "f64");
        if (key === "depth") {
          start = this.host.temp();
          this.host.emit(`${start} = call i64 @fsh_rt_insp_start(double ${x})`);
        } else if (key === "compact") [compact, whole] = [x, "0"];
        else width = x;
      }
    }
    this.host.describe(
      slot,
      chosen,
      this.host.printedType(a),
      { text: false, depth: 2, json: false },
      start,
    );
    this.host.emit(
      `${result} = call ptr @fsh_rt_inspect_with(ptr ${slot}, i64 ${start}, double ${compact}, i32 ${whole}, double ${width})`,
    );
    if (e.callee.kind !== "member" || e.callee.name !== "dir") {
      if (!this.host.typed(e))
        this.host.pending.push({ v: result, type: "string" });
      return result;
    }
    const piece: [string, Type] = [result, "string"];
    const grouped = this.host.tables.grouped;
    new Printer(this.host, 1, grouped).write([piece]);
    this.host.emit(`call void @fsh_rt_str_release(ptr ${result})`);
    return undefined;
  }

  // `console.time`, `timeEnd`, `count` and `groupEnd`, which the runtime keeps and prints.
  consoleCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    name: string,
  ): void {
    if (name === "groupEnd") {
      this.host.emit("call void @fsh_rt_console_group(i32 -1)");
      return;
    }
    const label =
      e.args.length > 0
        ? this.transfers().operand(e.args[0]!, e.args, 1)
        : this.host.text("default");
    this.host.emit(
      `call void @fsh_rt_console_${name === "timeEnd" ? "time_end" : name}(ptr ${label})`,
    );
  }
}
