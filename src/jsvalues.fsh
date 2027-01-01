import assert from "std:assert";
import { type InstanceId } from "./arenas.fsh";
import { toFloat } from "./comptime.fsh";
import type { Expr, JsName, Span } from "./parser.fsh";
import { ARRAY, DYN, Conversions } from "./layout.fsh";
import { made } from "./match.fsh";
import {
  type ArrayRecord,
  type ClassType,
  type FixedRecord,
  type InterfaceType,
  type FixedType,
  integerInfo,
  type ArrayType,
  type BlockType,
  type DynType,
  isFloat,
  isInteger,
  type Integer,
  type ObjectType,
  type UnionType,
  type Type,
} from "./typing.fsh";
import { boxes } from "./places.fsh";
import { isArray } from "./context.fsh";
import { type CodegenHost, declared, floatConstant } from "./emit.fsh";
import { Transfers } from "./transfers.fsh";
import { Futures } from "./futures.fsh";
import { Dynamic } from "./dynamic.fsh";
import { Numbers } from "./numbers.fsh";
import { Arrays } from "./arrays.fsh";

// Values crossing to and from the vendored JS engine: calls into packages, callbacks and
// settled promises, and conversions in both directions.
export class JsValues<H extends CodegenHost> {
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

  arrays(this: Mut<this>): Arrays<H> {
    return new Arrays(this.host);
  }

  // An export of one of the program's packages, as a JsValue. The bundle is defined once the
  // packages the program reaches are bundled.
  jsExport(this: Mut<this>, name: Ref<JsName>, at: Ref<Span>): string {
    const box = this.host.temp();
    const line = `call ptr @fsh_rt_js_export(ptr @fsh.js.bundle, i64 ${name.package}, ptr ${this.host.cString(name.name)}, ptr ${this.host.panicAt(at)})`;
    this.transfers().unwinding(line, box);
    return box;
  }

  // A call of a package's function: each argument converted into a new JS value, and the result
  // read back as its declaration says.
  jsCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    name: Ref<JsName>,
    target: InstanceId,
  ): string | undefined {
    const fn = this.jsExport(name, { start: e.start, end: e.end });
    this.jsCallable(fn, name, "a function", { start: e.start, end: e.end });
    const map2 = this.host.bodyAt(target).params.map((p) => p.optional);
    const argv = this.jsArgv(e.args, map2, 0);
    const result = this.host.temp();
    const thrown = this.jsThrows(e) ? this.host.alloca("ptr") : undefined;
    const line = `call ptr @fsh_rt_js_${thrown !== undefined ? "try_" : ""}call(ptr ${fn}, ptr null, i64 ${e.args.length}, ptr ${argv}, ptr ${this.host.panicAt({ start: e.start, end: e.end })}${thrown !== undefined ? `, ptr ${thrown}` : ""})`;
    this.transfers().unwinding(line, result);
    if (thrown !== undefined) this.jsRaised(e, result, thrown);
    const gives =
      this.host.typeAt(e) ??
      (this.host.inst(target).returns === "void"
        ? undefined
        : this.host.inst(target).returns);
    if (gives === undefined) {
      this.host.emit(`call void @fsh_rt_js_release(ptr ${result})`);
      return undefined;
    }
    this.host.jsDeclared = name.declared;
    const v = this.fromJs(
      result,
      gives,
      `'${name.name}' from '${name.module}' gave`,
      { start: e.start, end: e.end },
    );
    this.host.jsDeclared = undefined;
    return v;
  }

  // A debug build's check that an export its declaration says is a function or a class is one,
  // before it is called, so a declaration that lied is named rather than failing in the engine.
  jsCallable(
    this: Mut<this>,
    fn: string,
    name: Ref<JsName>,
    kind: string,
    at: Ref<Span>,
  ): void {
    if (this.host.release) return;
    const says = `${declaration(this.host.release, name.declared)} it is ${kind}`;
    const line = `call void @fsh_rt_js_callable(ptr ${fn}, ptr ${this.host.cString(`'${name.name}' from '${name.module}' is`)}, ptr ${this.host.cString(says)}, ptr ${this.host.panicAt(at)})`;
    this.transfers().unwinding(line);
  }

  // Whether a call into JS raises an error, as one given a callback that throws does.
  jsThrows(at: Ref<Expr>): boolean {
    return this.host.tree().raiseOf(at.id) !== undefined;
  }

  // A call given a callback that throws: what JS let out of it, given back at `thrown` when the
  // call gave no result, is checked for a carried Fish error of one of the call's error types
  // before falling back to a JsError.
  jsRaised(
    this: Mut<this>,
    at: Ref<Expr>,
    result: string,
    thrown: string,
  ): void {
    const [failed, bad, ok] = [
      this.host.temp(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`${failed} = icmp eq ptr ${result}, null`);
    this.host.emit(`br i1 ${failed}, label %${bad}, label %${ok}`);
    this.host.startBlock(bad);
    const from = this.host.tree().raiseOf(at.id)?.from;
    if (from === undefined) {
      this.host.emit("unreachable");
      this.host.startBlock(ok);
      return;
    }
    const jsErr = this.host.tables.typing.jsErrorType()! as ClassType;
    const r = this.host.recOf(from);
    if (r?.kind !== "union") {
      const error = this.host.jsError(thrown, from as ClassType);
      this.host.raised(at, error);
      this.host.startBlock(ok);
      return;
    }
    const members = r.members.map((m) => this.host.tables.typing.unboxed(m));
    const box = this.host.temp();
    this.host.emit(`${box} = load ptr, ptr ${thrown}`);
    const slot = this.host.alloca(this.host.llvm(from));
    const done = this.host.label();
    for (const m of members) {
      if (m === jsErr) continue;
      const tag = this.jsErrorTag(m);
      const [taken, hit, matched, next] = [
        this.host.temp(),
        this.host.temp(),
        this.host.label(),
        this.host.label(),
      ];
      this.host.emit(
        `${taken} = call ptr @fsh_rt_js_take_error(ptr ${box}, ptr ${tag})`,
      );
      this.host.emit(`${hit} = icmp ne ptr ${taken}, null`);
      this.host.emit(`br i1 ${hit}, label %${matched}, label %${next}`);
      this.host.startBlock(matched);
      const llvmM = this.host.llvm(m);
      let val = "zeroinitializer";
      if (llvmM !== "{}") {
        val = this.host.temp();
        this.host.emit(`${val} = load ${llvmM}, ptr ${taken}`);
      }
      this.host.emit(`call void @fsh_rt_free(ptr ${taken})`);
      this.host.emit(`call void @fsh_rt_js_release(ptr ${box})`);
      const conv = this.host.convert(val, m, from);
      this.host.emit(`store ${this.host.llvm(from)} ${conv}, ptr ${slot}`);
      this.host.emit(`br label %${done}`);
      this.host.startBlock(next);
    }
    const fallback = this.host.jsError(thrown, jsErr);
    const convFallback = this.host.convert(fallback, jsErr, from);
    this.host.emit(
      `store ${this.host.llvm(from)} ${convFallback}, ptr ${slot}`,
    );
    this.host.emit(`br label %${done}`);
    this.host.startBlock(done);
    const out = this.host.temp();
    this.host.emit(`${out} = load ${this.host.llvm(from)}, ptr ${slot}`);
    this.host.raised(at, out);
    this.host.startBlock(ok);
  }

  // `v.call(...)` or `v.invoke("m", ...)` on the JsValue box `handle`, which it only lends: each
  // argument a new JS value, and what JS throws the JsError raised here.
  jsInvoke(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    handle: string,
    invoking: boolean,
  ): string {
    const key = invoking ? this.host.value(e.args[0]!, false) : "";
    const first: usize = invoking ? 1 : 0;
    const none: boolean[] = [];
    const argv = this.jsArgv(e.args, none, first);
    const count = e.args.length - first;
    const [thrown, result] = [this.host.alloca("ptr"), this.host.temp()];
    const where = this.host.panicAt({ start: e.start, end: e.end });
    const line = invoking
      ? `call ptr @fsh_rt_js_invoke(ptr ${handle}, ptr ${key}, i64 ${count}, ptr ${argv}, ptr ${thrown}, ptr ${where})`
      : `call ptr @fsh_rt_js_apply(ptr ${handle}, i64 ${count}, ptr ${argv}, ptr ${thrown}, ptr ${where})`;
    this.transfers().unwinding(line, result);
    this.jsRaised(e, result, thrown);
    return result;
  }

  // Arguments going to JS, each a new JS value in a buffer of boxes the call gives up; `optional`
  // says which parameters JS may leave out, so an empty value is undefined there. Those before
  // `first` aren't arguments.
  jsArgv(
    this: Mut<this>,
    args: Ref<Expr[]>,
    optional: Ref<boolean[]>,
    first: usize,
  ): string {
    let boxes: string[] = [];
    for (let i = first; i < args.length; i++)
      boxes.push(
        this.jsArgBox(
          args[i]!,
          i - first < optional.length && optional[i - first]!,
        ),
      );
    const argv = this.host.alloca(`[${Math.max(boxes.length, 1)} x ptr]`);
    let iAt: usize = 0;
    for (const box of boxes) {
      const i = iAt;
      iAt++;
      const at = this.host.temp();
      this.host.emit(
        `${at} = getelementptr [${boxes.length} x ptr], ptr ${argv}, i32 0, i32 ${i}`,
      );
      this.host.emit(`store ptr ${box}, ptr ${at}`);
    }
    return argv;
  }

  // Whether a value holds a callback or a Promise, which JS keeps once it is given.
  holdsKept(t: Type): boolean {
    return this.host.tables.typing.holdsPart(
      t,
      (u) => this.host.isCallback(u) || this.host.isPromised(u),
    );
  }

  // A value going to JS that holds a callback or a Promise, as a new JS value, or undefined for
  // one holding neither. A callback is handed over to JS, which keeps it, as the stored callable
  // it meets, and a future as the stored Promise, which a task awaits; the value is given owned,
  // one read from a place moving out of it, and the rest of it is dropped once it is converted.
  handedOver(
    this: Mut<this>,
    a: Ref<Expr>,
    empty: "undefined" | "null",
  ): string | undefined {
    const to = this.host.coercionAt(a);
    const type = this.host.typeAt(a)!;
    if (to === undefined || this.holdsKept(to)) {
      const held = to ?? type;
      if (!this.holdsKept(held)) return undefined;
      const v = this.transfers().owned(a);
      const box = this.toJs(v, held, empty);
      this.leftover(v, held);
      return box;
    }
    // A Fish object meeting a JS object's shape is converted as its own type.
    if (!this.holdsKept(type)) return undefined;
    let v = this.host.known.get(a) ?? this.host.evaluate(a);
    if (this.transfers().movesOut(a, a)) this.transfers().take(a);
    else if (!this.host.fresh(a)) v = this.host.copied(v, type);
    const box = this.toJs(v, type, empty, to);
    this.leftover(v, type);
    return box;
  }

  // Drops what a value given to JS owns but for its callbacks and Promises, which converting it
  // handed over to JS.
  leftover(this: Mut<this>, v: string, type: Type): void {
    if (this.host.isCallback(type) || this.host.isPromised(type)) return;
    if (!this.holdsKept(type)) {
      this.host.dispose(v, type);
      return;
    }
    const r = this.host.recOf(type)!;
    if (r.kind === "param") this.leftover(v, r.concrete!);
    else if (r.kind === "recursive" && r.boxed === true) {
      const held = this.host.temp();
      this.host.emit(`${held} = load ${this.host.llvm(r.of)}, ptr ${v}`);
      this.leftover(held, r.of);
      this.host.emit(`call void @fsh_rt_free(ptr ${v})`);
    } else if (r.kind === "union") {
      let b = new Conversions(this.host).branch(
        v,
        type as UnionType,
        "boolean",
      );
      for (let i: usize = 0; i < b.members.length; i++) {
        const part = new Conversions(this.host).arm(b, i, v, type as UnionType);
        this.leftover(part, b.members[i]!);
        new Conversions(this.host).armDone(b, "boolean", "false");
      }
      new Conversions(this.host).joined(b, "boolean");
    } else if (r.kind === "array") {
      const [data, length] = [this.host.temp(), this.host.temp()];
      this.host.emit(`${data} = extractvalue ${ARRAY} ${v}, 0`);
      this.host.emit(`${length} = extractvalue ${ARRAY} ${v}, 1`);
      this.arrays().elements(r.element, data, length, (cg, at, _i) => {
        const part = cg.temp();
        cg.emit(`${part} = load ${cg.llvm(r.element)}, ptr ${at}`);
        new JsValues(cg).leftover(part, r.element);
      });
      this.host.emit(`call void @fsh_rt_free(ptr ${data})`);
    } else if (r.kind === "fixed" || r.kind === "object") {
      const parts =
        r.kind === "fixed"
          ? Array.from({ length: r.size }, () => r.element)
          : r.tuple === true
            ? this.host.tables.typing.elementsOf(type as ObjectType)
            : r.fields.map((f) => f.type);
      let iAt: usize = 0;
      for (const t of parts) {
        const i = iAt;
        iAt++;
        const path =
          r.kind === "fixed"
            ? `${i}`
            : this.host.tables.typing
                .fieldPath(
                  type as ObjectType,
                  r.tuple === true ? String(i) : r.fields[i]!.name,
                )
                .join(", ");
        const part = this.host.temp();
        this.host.emit(
          `${part} = extractvalue ${this.host.llvm(type)} ${v}, ${path}`,
        );
        this.leftover(part, t);
      }
    } else this.host.dispose(v, type);
  }

  // One argument going to JS as a new JS value; an empty one is undefined when it is `optional`.
  jsArgBox(this: Mut<this>, a: Ref<Expr>, optional: boolean): string {
    this.host.jsSite = { start: a.start, end: a.end };
    const empty: "undefined" | "null" = optional ? "undefined" : "null";
    const handed = this.handedOver(a, empty);
    if (handed !== undefined) return handed;
    const jsOperand2 = this.jsOperand(a);
    const get2 = this.host.typeAt(a)!;
    const get3 = this.host.coercionAt(a);
    return this.toJs(jsOperand2, get2, empty, get3);
  }

  // `v.set(key, value)` or `v.setAt(i, value)` on a JsValue, which it only lends; the value's new
  // JS value is given up to the property or element.
  jsWrite(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): string | undefined {
    const handle = this.host.temp();
    const slot = this.host.receiver(callee.object, false);
    this.host.emit(`${handle} = load ptr, ptr ${slot}`);
    const element = callee.name === "setAt";
    const key = `${element ? "i64" : "ptr"} ${this.host.value(e.args[0]!, false)}`;
    const box = this.jsArgBox(e.args[1]!, false);
    const where = this.host.panicAt({ start: e.start, end: e.end });
    this.transfers().unwinding(
      `call void @fsh_rt_js_${element ? "set_at" : "set"}(ptr ${handle}, ${key}, ptr ${box}, ptr ${where})`,
    );
    return undefined;
  }

  // `JsValue.from(value)`: the value's new JS value.
  jsFrom(this: Mut<this>, e: Ref<Extract<Expr, { kind: "call" }>>): string {
    const box = this.jsArgBox(e.args[0]!, false);
    if (!this.host.typed(e))
      this.host.pending.push({
        v: box,
        type: this.host.tables.typing.blockType("JsValue"),
      });
    return box;
  }

  // A value going to JS, as its own type rather than one it meets, as JS takes any; one made
  // for the statement is dropped once it ends.
  jsOperand(this: Mut<this>, a: Ref<Expr>): string {
    const v = this.host.known.get(a) ?? this.host.evaluate(a);
    if (this.host.fresh(a) && !this.host.known.has(a))
      this.host.pending.push({ v, type: this.host.typeAt(a)! });
    return v;
  }

  // A handle's box, read through a reference to it.
  jsHandle(this: Mut<this>, object: Ref<Expr>): string {
    const v = this.host.value(object, false);
    if (!this.host.isRef(this.host.valueType(object))) return v;
    const box = this.host.temp();
    this.host.emit(`${box} = load ptr, ptr ${v}`);
    return box;
  }

  // Where the value going to JS now was written, for the callbacks and settlers made for it.
  jsSiteNow(): Span | undefined {
    return this.host.jsSite === undefined
      ? undefined
      : { start: this.host.jsSite!.start, end: this.host.jsSite!.end };
  }

  // A property of a JS object read as its declaration says: a handle's, or a class's static.
  jsGet(
    this: Mut<this>,
    object: string,
    name: string,
    type: Type,
    what: string,
    at: Ref<Span>,
  ): string {
    const box = this.host.temp();
    const line = `call ptr @fsh_rt_js_get(ptr ${object}, ptr ${this.host.text(name)}, ptr ${this.host.panicAt(at)})`;
    this.transfers().unwinding(line, box);
    return this.fromJs(box, type, what, at);
  }

  // A method of a JS object called with it as `this`, its result read as `gives` says, or
  // dropped when the call's value goes unused.
  jsMethod(
    this: Mut<this>,
    object: string,
    name: string,
    args: Ref<Expr[]>,
    gives: Type | undefined,
    what: string,
    at: Ref<Expr>,
  ): string | undefined {
    const fn = this.host.temp();
    const line = `call ptr @fsh_rt_js_get(ptr ${object}, ptr ${this.host.text(name)}, ptr ${this.host.panicAt({ start: at.start, end: at.end })})`;
    this.transfers().unwinding(line, fn);
    this.host.emit(`call void @fsh_rt_block_retain(ptr ${object})`);
    const argv = this.jsArgv(args, this.host.optionalAt(at), 0);
    const result = this.host.temp();
    const thrown = this.jsThrows(at) ? this.host.alloca("ptr") : undefined;
    const line2 = `call ptr @fsh_rt_js_${thrown !== undefined ? "try_" : ""}call(ptr ${fn}, ptr ${object}, i64 ${args.length}, ptr ${argv}, ptr ${this.host.panicAt({ start: at.start, end: at.end })}${thrown !== undefined ? `, ptr ${thrown}` : ""})`;
    this.transfers().unwinding(line2, result);
    if (thrown !== undefined) this.jsRaised(at, result, thrown);
    if (gives === undefined || gives === "void") {
      this.host.emit(`call void @fsh_rt_js_release(ptr ${result})`);
      return undefined;
    }
    return this.fromJs(result, gives, what, { start: at.start, end: at.end });
  }

  // A package's class's static member, read or called on the class itself.
  jsStatic(
    this: Mut<this>,
    e: Ref<Expr>,
    name: Ref<JsName>,
  ): string | undefined {
    const c = this.jsExport(name, { start: e.start, end: e.end });
    this.jsCallable(c, name, "a class", { start: e.start, end: e.end });
    let result: string | undefined = undefined;
    if (e.kind === "member") {
      const get2 = this.host.typeAt(e)!;
      this.host.jsDeclared = name.declared;
      result = this.jsGet(c, e.name, get2, `'${name.name}.${e.name}' is`, {
        start: e.start,
        end: e.end,
      });
      this.host.jsDeclared = undefined;
    } else if (e.kind === "call" && e.callee.kind === "member") {
      const method = e.callee.name;
      const get3 = this.host.typeAt(e);
      result = this.jsMethod(
        c,
        method,
        e.args,
        get3,
        `'${name.name}.${method}' gave`,
        e,
      );
    }
    this.host.emit(`call void @fsh_rt_js_release(ptr ${c})`);
    return result;
  }

  // The task settling a JS promise with what a stored Promise gives, given at `at`: its poll,
  // awaiting the Promise and resolving the JS promise with its value made a JS value, and the
  // drop of a frame never finished. The frame holds the Promise and the settling functions.
  jsSettler(this: Mut<this>, type: DynType, at: Ref<Span>): [string, string] {
    const key = `${this.host.tables.typing.keyId(type)} ${at.start}`;
    const made = this.host.settlers.get(key);
    if (made !== undefined) return made;
    const line = `${this.host.tables.typing.described(type)} ${this.host.siteName(at)}`;
    const n = this.host.stableId("js.settle", line, key);
    const names: [string, string] = [
      `@fsh.js.settle.${n}`,
      `@fsh.js.settle.drop.${n}`,
    ];
    this.host.settlers.set(key, names);
    const frame = `{ ${DYN}, ptr }`;
    const saved = this.host.setAside();
    const site = this.jsSiteNow();
    const [innerAt, settleAt, settle] = [
      this.host.temp(),
      this.host.temp(),
      this.host.temp(),
    ];
    this.host.emit(
      `${innerAt} = getelementptr ${frame}, ptr %frame, i32 0, i32 0`,
    );
    this.host.emit(
      `${settleAt} = getelementptr ${frame}, ptr %frame, i32 0, i32 1`,
    );
    this.host.emit(`${settle} = load ptr, ptr ${settleAt}`);
    const step = this.futures().pollStep(type, innerAt, {
      start: at.start,
      end: at.end,
    });
    this.host.startBlock(step.waiting);
    this.host.emit("ret i32 0");
    this.host.startBlock(step.failed);
    this.host.emit("unreachable");
    this.host.startBlock(step.ready);
    const gives = this.host.tables.typing.promiseElement(
      this.host.tables.typing.rec(type).of,
    )!;
    const v = step.value(this.host);
    this.host.jsSite = { start: at.start, end: at.end };
    const box =
      gives === "void" || v === undefined
        ? this.host.temp()
        : this.toJs(v, gives, "null");
    if (gives === "void" || v === undefined)
      this.host.emit(`${box} = call ptr @fsh_rt_js_of_empty(i32 1)`);
    this.host.emit(`call void @fsh_rt_js_settle(ptr ${settle}, ptr ${box})`);
    if (v !== undefined && gives !== "void") this.host.dispose(v, gives);
    const old = this.host.temp();
    this.host.emit(`${old} = load ${DYN}, ptr ${innerAt}`);
    this.host.dispose(old, type);
    this.host.emit("ret i32 1");
    this.host.out.push(
      `define internal i32 ${names[0]}(ptr %cx, ptr %frame, i32 %aborted) ${this.host.unwinds} {`,
    );
    this.host.out.push("entry:");
    for (const pushed of this.host.allocas) this.host.out.push(pushed);
    for (const pushed of this.host.body) this.host.out.push(pushed);
    this.host.out.push("}");
    this.host.out.push("");
    this.host.startFresh();
    const [promise, held] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${promise} = load ${DYN}, ptr %frame`);
    this.host.dispose(promise, type);
    const at1 = this.host.temp();
    this.host.emit(`${at1} = getelementptr ${frame}, ptr %frame, i32 0, i32 1`);
    this.host.emit(`${held} = load ptr, ptr ${at1}`);
    this.host.emit(`call void @fsh_rt_js_release(ptr ${held})`);
    this.host.emit("ret void");
    this.host.out.push(
      `define internal void ${names[1]}(ptr %frame) ${this.host.unwinds} {`,
    );
    this.host.out.push("entry:");
    for (const pushed of this.host.allocas) this.host.out.push(pushed);
    for (const pushed of this.host.body) this.host.out.push(pushed);
    this.host.out.push("}");
    this.host.out.push("");
    if (!this.host.settledOutput) {
      this.host.settledOutput = true;
      this.host.out.push(
        `define internal void @"fsh.js.settled.output"(ptr %out) {`,
      );
      this.host.out.push("entry:");
      this.host.out.push("  ret void");
      this.host.out.push("}");
      this.host.out.push("");
    }
    this.host.takeUp(saved);
    this.host.jsSite = site;
    return names;
  }

  // The function JS calls a callback of this type through, given at `at`: what JS gives it read
  // as its parameters say, the callable called, and what it gives made a JS value. Called with a
  // count below zero, as JS's garbage collector drops the function, it drops the callable.
  jsCallback(this: Mut<this>, type: DynType, at: Ref<Span>): string {
    const key = `${this.host.tables.typing.keyId(type)} ${at.start}`;
    const made = this.host.callbacks.get(key);
    if (made !== undefined && made !== "") return made;
    const line = `${this.host.tables.typing.described(type)} ${this.host.siteName(at)}`;
    const name = `@fsh.js.callback.${this.host.stableId("js.callback", line, key)}`;
    this.host.callbacks.set(key, name);
    const saved = this.host.setAside();
    const site = this.jsSiteNow();
    const fn = this.host.tables.typing.callableOf.get(
      this.host.tables.typing.rec(type).of,
    )!;
    const [dropping, drop, call] = [
      this.host.temp(),
      this.host.label(),
      this.host.label(),
    ];
    this.host.emit(`${dropping} = icmp slt i64 %argc, 0`);
    this.host.emit(`br i1 ${dropping}, label %${drop}, label %${call}`);
    this.host.startBlock(drop);
    const [half, whole] = [this.host.temp(), this.host.temp()];
    this.host.emit(`${half} = insertvalue ${DYN} undef, ptr %data, 0`);
    this.host.emit(`${whole} = insertvalue ${DYN} ${half}, ptr %table, 1`);
    this.host.dispose(whole, type);
    this.host.emit("ret ptr null");
    this.host.startBlock(call);
    const args = this.host.tables.typing.rec(fn).params.map((p, i) => {
      const [slot, box] = [this.host.temp(), this.host.temp()];
      this.host.emit(`${slot} = getelementptr ptr, ptr %argv, i64 ${i}`);
      this.host.emit(`${box} = load ptr, ptr ${slot}`);
      return `, ${this.host.llvm(p)} ${this.fromJs(box, p, `a callback was given`, { start: at.start, end: at.end })}`;
    });
    const callee = this.dynamic().vslot("%table", 0);
    const result =
      this.host.tables.typing.rec(fn).returns === "void"
        ? undefined
        : this.host.temp();
    this.transfers().unwinding(
      `call ${this.host.tables.typing.rec(fn).returns === "void" ? "void" : this.host.llvm(this.host.tables.typing.rec(fn).returns)} ${callee}(ptr %data${args.join("")})`,
      result,
    );
    if (result === undefined) this.host.emit("ret ptr null");
    else {
      // A callback that threw gave nothing to convert: JS throws its error instead.
      const [raising, threw, gave] = [
        this.host.temp(),
        this.host.label(),
        this.host.label(),
      ];
      this.host.emit(`${raising} = call i32 @fsh_rt_js_raising()`);
      const raised = this.host.temp();
      this.host.emit(`${raised} = icmp ne i32 ${raising}, 0`);
      this.host.emit(`br i1 ${raised}, label %${threw}, label %${gave}`);
      this.host.startBlock(threw);
      this.host.emit("ret ptr null");
      this.host.startBlock(gave);
      this.host.jsSite = { start: at.start, end: at.end };
      const box = this.toJs(
        result,
        this.host.tables.typing.rec(fn).returns,
        "null",
      );
      this.host.dispose(result, this.host.tables.typing.rec(fn).returns);
      this.host.emit(`ret ptr ${box}`);
    }
    this.host.out.push(
      `define internal ptr ${name}(ptr %data, ptr %table, i64 %argc, ptr %argv) ${this.host.unwinds} {`,
    );
    this.host.out.push("entry:");
    for (const pushed of this.host.allocas) this.host.out.push(pushed);
    for (const pushed of this.host.body) this.host.out.push(pushed);
    this.host.out.push("}");
    this.host.out.push("");
    this.host.takeUp(saved);
    this.host.jsSite = site;
    return name;
  }

  // A unique global symbol address identifying `type` when a Fish error is carried through JS.
  jsErrorTag(this: Mut<this>, type: Type): string {
    const r = this.host.recOf(type);
    if (r?.kind === "param") return this.jsErrorTag(r.concrete!);
    if (r?.kind === "recursive" && r.boxed === true)
      return this.jsErrorTag(r.of);
    const key = this.host.tables.typing.keyId(type);
    const made = this.host.jsErrorTags.get(key);
    if (made !== undefined) return made;
    const desc = this.host.tables.typing.described(type);
    const name = `@fsh.js.errtag.${this.host.stableId("js.errtag", desc, key)}`;
    this.host.jsErrorTags.set(key, name);
    this.host.globals.push(`${name} = internal constant i8 0`);
    return name;
  }

  // A drop helper for a heap-boxed Fish error carried through JS, called by the JS finalizer if
  // JS catches and discards the exception.
  jsErrorDrop(this: Mut<this>, type: Type): string {
    const r = this.host.recOf(type);
    if (r?.kind === "param") return this.jsErrorDrop(r.concrete!);
    if (r?.kind === "recursive" && r.boxed === true)
      return this.jsErrorDrop(r.of);
    if (!this.host.needsDrop(type)) return "null";
    const key = this.host.tables.typing.keyId(type);
    const made = this.host.jsErrorDrops.get(key);
    if (made !== undefined) return made;
    const desc = this.host.tables.typing.described(type);
    const name = `@fsh.js.errdrop.${this.host.stableId("js.errdrop", desc, key)}`;
    this.host.jsErrorDrops.set(key, name);
    const saved = this.host.setAside();
    const v = this.host.temp();
    this.host.emit(`${v} = load ${this.host.llvm(type)}, ptr %p`);
    this.host.dispose(v, type);
    this.host.emit("ret void");
    this.host.out.push(
      `define internal void ${name}(ptr %p) ${this.host.unwinds} {`,
    );
    this.host.out.push("entry:");
    for (const pushed of this.host.allocas) this.host.out.push(pushed);
    for (const pushed of this.host.body) this.host.out.push(pushed);
    this.host.out.push("}");
    this.host.out.push("");
    this.host.takeUp(saved);
    return name;
  }

  // A Fish callback's error as the JS value JS throws: an error class's instance as a JS Error of
  // its name and message, a value with a JS form as that value, and anything else as an Error of
  // its String(x). Takes ownership of `v` and attaches it to the JS exception so Fish can recover
  // its original type if it escapes JS.
  thrownToJs(this: Mut<this>, v: string, type: Type): string {
    const r = this.host.recOf(type);
    if (r?.kind === "param") return this.thrownToJs(v, r.concrete!);
    if (r?.kind === "recursive" && r.boxed === true) {
      const held = this.host.temp();
      this.host.emit(`${held} = load ${this.host.llvm(r.of)}, ptr ${v}`);
      this.host.emit(`call void @fsh_rt_free(ptr ${v})`);
      return this.thrownToJs(held, r.of);
    }
    if (r?.kind === "union") {
      const box = this.host.tables.typing.blockType("JsValue");
      let b = new Conversions(this.host).branch(v, type as UnionType, box);
      for (let i: usize = 0; i < b.members.length; i++) {
        const part = new Conversions(this.host).arm(b, i, v, type as UnionType);
        const made = this.thrownToJs(part, b.members[i]!);
        new Conversions(this.host).armDone(b, box, made);
      }
      return new Conversions(this.host).joined(b, box);
    }
    let box: string;
    if (
      r?.kind === "class" &&
      this.host.tables.typing.field(type as ClassType, "name")?.type ===
        "string" &&
      this.host.tables.typing.field(type as ClassType, "message")?.type ===
        "string"
    ) {
      box = this.host.temp();
      const [name, message] = [this.host.temp(), this.host.temp()];
      const namePath = this.host.tables.typing
        .fieldPath(type as ClassType, "name")
        .join(", ");
      const messagePath = this.host.tables.typing
        .fieldPath(type as ClassType, "message")
        .join(", ");
      this.host.emit(
        `${name} = extractvalue ${this.host.llvm(type)} ${v}, ${namePath}`,
      );
      this.host.emit(
        `${message} = extractvalue ${this.host.llvm(type)} ${v}, ${messagePath}`,
      );
      this.host.emit(
        `${box} = call ptr @fsh_rt_js_error(ptr ${name}, ptr ${message})`,
      );
    } else if (
      this.host.tables.typing.jsConverts(type) &&
      !this.holdsKept(type)
    ) {
      box = this.toJs(v, type, "null");
    } else {
      box = this.host.temp();
      const text = this.host.jsText(v, type);
      const named = this.host.text("Error");
      this.host.emit(
        `${box} = call ptr @fsh_rt_js_error(ptr ${named}, ptr ${text})`,
      );
      this.host.dispose(text, "string");
    }
    const jsErr = this.host.tables.typing.jsErrorType();
    if (type === jsErr) {
      this.host.dispose(v, type);
      return box;
    }
    const llvmType = this.host.llvm(type);
    const heap = this.host.temp();
    if (llvmType === "{}") {
      this.host.emit(`${heap} = call ptr @fsh_rt_alloc(i64 1)`);
    } else {
      this.host.emit(
        `${heap} = call ptr @fsh_rt_alloc(i64 ${this.host.sizeOf(llvmType)})`,
      );
      this.host.emit(`store ${llvmType} ${v}, ptr ${heap}`);
    }
    const tag = this.jsErrorTag(type);
    const drop = this.jsErrorDrop(type);
    this.host.emit(
      `call void @fsh_rt_js_attach_error(ptr ${box}, ptr ${tag}, ptr ${heap}, ptr ${drop})`,
    );
    return box;
  }

  // The shape an object is given as: a package's, or an object type, through an Option.
  jsShapeOf(t: Type): ObjectType | InterfaceType | undefined {
    if (typeof t === "string") return undefined;
    const r = this.host.tables.typing.rec(t);
    if (r.kind === "union")
      return r.members
        .map((t) => this.jsShapeOf(this.host.tables.typing.unboxed(t)))
        .find((s) => s !== undefined);
    return (
      this.host.tables.typing.jsShape(t) ??
      (r.kind === "object" ? (t as ObjectType) : undefined)
    );
  }

  // A Fish value as a new JS value, in a box of its own; empty is `undefined` for a parameter
  // written with `?`, which JS may leave out, and `null` otherwise. A field an object leaves out
  // isn't there in JS either.
  toJs(
    this: Mut<this>,
    v: string,
    type: Type,
    empty: "undefined" | "null",
    declared?: Type,
  ): string {
    const r = this.host.recOf(type);
    if (r?.kind === "param") return this.toJs(v, r.concrete!, empty, declared);
    if (r?.kind === "recursive" && r.boxed === true) {
      const held = this.host.temp();
      this.host.emit(`${held} = load ${this.host.llvm(r.of)}, ptr ${v}`);
      return this.toJs(held, r.of, empty, declared);
    }
    const box = this.host.temp();
    if (this.host.isRef(type)) {
      const loaded = this.host.temp();
      this.host.emit(
        `${loaded} = load ${this.host.llvm(this.host.referent(type))}, ptr ${v}`,
      );
      return this.toJs(loaded, this.host.referent(type), empty);
    }
    if (r?.kind === "block") {
      this.host.emit(`call void @fsh_rt_block_retain(ptr ${v})`);
      return v;
    }
    if (r?.kind === "union") {
      const box = this.host.tables.typing.blockType("JsValue");
      let b = new Conversions(this.host).branch(v, type as UnionType, box);
      for (let i: usize = 0; i < b.members.length; i++) {
        const part = new Conversions(this.host).arm(b, i, v, type as UnionType);
        const member = b.members[i]!;
        const made = this.toJs(part, member, empty, declared);
        new Conversions(this.host).armDone(b, box, made);
      }
      return new Conversions(this.host).joined(b, box);
    }
    // A Fish future as a JS promise, settled by a task that awaits it, spawned now.
    if (this.host.isPromised(type)) {
      const [settleAt, frame] = [
        this.host.alloca("ptr"),
        this.host.alloca(`{ ${DYN}, ptr }`),
      ];
      this.host.emit(`${box} = call ptr @fsh_rt_js_promise(ptr ${settleAt})`);
      const [settle, innerAt, heldAt, task] = [
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      this.host.emit(`${settle} = load ptr, ptr ${settleAt}`);
      this.host.emit(
        `${innerAt} = getelementptr { ${DYN}, ptr }, ptr ${frame}, i32 0, i32 0`,
      );
      this.host.emit(`store ${DYN} ${v}, ptr ${innerAt}`);
      this.host.emit(
        `${heldAt} = getelementptr { ${DYN}, ptr }, ptr ${frame}, i32 0, i32 1`,
      );
      this.host.emit(`store ptr ${settle}, ptr ${heldAt}`);
      const [poll, drop] = this.jsSettler(type as DynType, this.jsSiteNow()!);
      const jsTask = this.host.cString("js.promise");
      this.transfers().unwinding(
        `call ptr @fsh_rt_spawn(ptr ${poll}, ptr ${drop}, ptr @"fsh.js.settled.output", ptr ${frame}, i64 ${this.host.sizeOf(`{ ${DYN}, ptr }`)}, i64 8, ptr ${jsTask}, ptr null)`,
        task,
      );
      this.host.emit(`call void @fsh_rt_handle_drop(ptr ${task})`);
      return box;
    }
    // A callback as a JS function that owns it.
    if (this.host.isCallback(type)) {
      const [data, table] = [this.host.temp(), this.host.temp()];
      this.host.emit(`${data} = extractvalue ${DYN} ${v}, 0`);
      this.host.emit(`${table} = extractvalue ${DYN} ${v}, 1`);
      const line = `${box} = call ptr @fsh_rt_js_function(ptr ${data}, ptr ${table}, ptr ${this.jsCallback(type as DynType, this.jsSiteNow()!)}, i32 ${this.host.tables.typing.rec(this.host.tables.typing.callableOf.get(this.host.tables.typing.rec(type as DynType).of)!).params.length})`;
      this.host.emit(line);
      return box;
    }
    // An array or a tuple as a new JS array, and an object as a new JS object, each part
    // converted in turn.
    if (
      r?.kind === "array" ||
      r?.kind === "fixed" ||
      (r?.kind === "object" && r.tuple === true)
    ) {
      this.host.emit(`${box} = call ptr @fsh_rt_js_array()`);
      const push = (cg: Mut<H>, part: string, t: Type) => {
        const line2 = `call void @fsh_rt_js_push(ptr ${box}, ptr ${new JsValues(cg).toJs(part, t, "null")})`;
        cg.emit(line2);
      };
      if (r.kind === "array" && r.element === "never") return box;
      if (r.kind === "array") {
        const [data, length] = [this.host.temp(), this.host.temp()];
        this.host.emit(`${data} = extractvalue ${ARRAY} ${v}, 0`);
        this.host.emit(`${length} = extractvalue ${ARRAY} ${v}, 1`);
        this.arrays().elements(r.element, data, length, (cg, at, _i) => {
          const part = cg.temp();
          cg.emit(`${part} = load ${cg.llvm(r.element)}, ptr ${at}`);
          push(cg, part, r.element);
        });
      } else {
        const parts =
          r.kind === "fixed"
            ? Array.from({ length: r.size }, () => r.element)
            : this.host.tables.typing.elementsOf(type as ObjectType);
        let iAt: usize = 0;
        for (const t of parts) {
          const i = iAt;
          iAt++;
          const part = this.host.temp();
          this.host.emit(
            `${part} = extractvalue ${this.host.llvm(type)} ${v}, ${r.kind === "fixed" ? `${i}` : this.host.tables.typing.fieldPath(type as ObjectType, String(i)).join(", ")}`,
          );
          push(this.host, part, t);
        }
      }
      return box;
    }
    if (r?.kind === "object") {
      this.host.emit(`${box} = call ptr @fsh_rt_js_object()`);
      // The shape the object is given as says which properties are written with `?`.
      const shape =
        declared === undefined
          ? undefined
          : this.jsShapeOf(this.host.referent(declared));
      for (const f of r.fields) {
        const part = this.host.temp();
        const into =
          shape !== undefined
            ? this.host.tables.typing
                .rec(shape)
                .fields.find((g) => g.name === f.name)
            : undefined;
        this.host.emit(
          `${part} = extractvalue ${this.host.llvm(type)} ${v}, ${this.host.tables.typing.fieldPath(type as ObjectType, f.name).join(", ")}`,
        );
        const line3 = `call void @fsh_rt_js_put(ptr ${box}, ptr ${this.host.cString(f.name)}, ptr ${this.toJs(part, f.type, into?.optional !== undefined ? "undefined" : "null", into?.type)})`;
        this.host.emit(line3);
      }
      return box;
    }
    if (r?.kind === "literal") {
      const value = r.value;
      if (typeof value === "string") {
        const line4 = `${box} = call ptr @fsh_rt_js_of_string(ptr ${this.host.text(value)})`;
        this.host.emit(line4);
      } else if (typeof value === "boolean")
        this.host.emit(
          `${box} = call ptr @fsh_rt_js_of_boolean(i32 ${value ? 1 : 0})`,
        );
      else
        this.host.emit(
          `${box} = call ptr @fsh_rt_js_of_number(double ${floatConstant(toFloat(value as bigint), "f64")})`,
        );
      return box;
    }
    if (type === "string")
      this.host.emit(`${box} = call ptr @fsh_rt_js_of_string(ptr ${v})`);
    else if (type === "boolean") {
      const word = this.host.temp();
      this.host.emit(`${word} = zext i1 ${v} to i32`);
      this.host.emit(`${box} = call ptr @fsh_rt_js_of_boolean(i32 ${word})`);
    } else if (type === "null")
      this.host.emit(
        `${box} = call ptr @fsh_rt_js_of_empty(i32 ${empty === "undefined" ? 1 : 0})`,
      );
    else {
      const line5 = `${box} = call ptr @fsh_rt_js_of_number(double ${type === "f64" ? v : this.numbers().cast(v, type, "f64")})`;
      this.host.emit(line5);
    }
    return box;
  }

  // A JsValue read as the type its declaration gives it, checked, giving up its box: `what` says
  // what gave it, as "'f' from 'pkg' gave". A union takes the first member the JS value is.
  fromJs(
    this: Mut<this>,
    box: string,
    type: Type,
    what: string,
    at: Ref<Span>,
  ): string {
    const r = this.host.recOf(type);
    if (r?.kind === "param") return this.fromJs(box, r.concrete!, what, at);
    if (this.host.tables.typing.isPlainJs(type)) return box;
    const checked = (cg: Mut<H>, call: string) =>
      `${call}(ptr ${box}, ptr ${cg.cString(what)}, ptr ${cg.cString(promised(cg.release, cg.jsDeclared, cg.tables.typing.show(type)))}, ptr ${cg.panicAt(at)})`;
    // Panics unless the JS value is what the declaration says, by the test `jsMatches` makes.
    const expect = (cg: Mut<H>, test: string) => {
      const [yes, no] = [cg.label(), cg.label()];
      cg.emit(`br i1 ${test}, label %${yes}, label %${no}`);
      cg.startBlock(no);
      const line4 = `call void ${checked(cg, "@fsh_rt_js_mismatch")}`;
      new Transfers(cg).unwinding(line4);
      cg.emit("unreachable");
      cg.startBlock(yes);
    };
    if (r?.kind === "union")
      return this.jsUnion(box, type as UnionType, what, at);
    // A promise is awaited as a future holding it, which reads what it settles with then.
    if (r?.kind === "future") {
      const frame = this.host.temp();
      this.host.emit(
        `${frame} = insertvalue ${this.host.llvm(type)} zeroinitializer, ptr ${box}, 1`,
      );
      return frame;
    }
    // A handle of a declared shape holds an object.
    if (r?.kind === "block") {
      const line5 = `call void ${checked(this.host, "@fsh_rt_js_object_is")}`;
      this.transfers().unwinding(line5);
      return box;
    }
    if (type === "string" || type === "f64" || type === "boolean") {
      const [result, read] =
        type === "string"
          ? ["ptr", "string"]
          : type === "f64"
            ? ["double", "number"]
            : ["i32", "boolean"];
      const v = this.host.temp();
      const line6 = `call ${result} ${checked(this.host, `@fsh_rt_js_as_${read}`)}`;
      this.transfers().unwinding(line6, v);
      if (type !== "boolean") return v;
      const yes = this.host.temp();
      this.host.emit(`${yes} = icmp ne i32 ${v}, 0`);
      return yes;
    }
    // Another number type takes a JS number it holds exactly.
    if (isFloat(type) || isInteger(type)) {
      const [d, v] = [this.host.temp(), this.host.temp()];
      if (isFloat(type)) {
        const line7 = `call double ${checked(this.host, "@fsh_rt_js_as_number")}`;
        this.transfers().unwinding(line7, d);
        this.host.emit(`${v} = fptrunc double ${d} to float`);
        return v;
      }
      const { bits, signed } = integerInfo(type as Integer);
      // The bound past the largest value, which a double holds exactly where the largest isn't.
      const half = Math.pow(2, (bits - 1) as f64);
      const min = signed ? -half : 0;
      const past = signed ? half : half * 2;
      const line = `call double @fsh_rt_js_as_integer(ptr ${box}, double ${floatConstant(min, "f64")}, double ${floatConstant(past, "f64")}, ptr ${this.host.cString(what)}, ptr ${this.host.cString(promised(this.host.release, this.host.jsDeclared, this.host.tables.typing.show(type)))}, ptr ${this.host.panicAt(at)})`;
      this.transfers().unwinding(line, d);
      this.host.emit(
        `${v} = ${signed ? "fptosi" : "fptoui"} double ${d} to ${this.host.llvm(type)}`,
      );
      return v;
    }
    // Empty, and a literal, hold nothing once they are known to be what the declaration says.
    if (type === "null" || r?.kind === "literal") {
      const jsMatches2 = this.jsMatches(box, type);
      expect(this.host, jsMatches2);
      this.host.emit(`call void @fsh_rt_js_release(ptr ${box})`);
      return "zeroinitializer";
    }
    assert(
      r !== undefined,
      `internal error: no reading of a '${this.host.tables.typing.show(type)}' out of JS`,
    );
    // A JS array as a new Fish array, each element read as the declaration says; a fixed array
    // takes exactly its length, and a tuple its elements by their places.
    if (
      r.kind === "array" ||
      r.kind === "fixed" ||
      (r.kind === "object" && r.tuple === true)
    ) {
      const length = this.host.temp();
      const line8 = `call i64 ${checked(this.host, "@fsh_rt_js_length")}`;
      this.transfers().unwinding(line8, length);
      // ponytail: an element that isn't what its declaration says panics leaving the elements read
      // so far, and the array's box, unfreed; free them on the way out if a panic stops being final
      const read = (cg: Mut<H>, i: string, element: Type) => {
        const part = cg.temp();
        const line2 = `call ptr @fsh_rt_js_at(ptr ${box}, i64 ${i}, ptr ${cg.panicAt(at)})`;
        new Transfers(cg).unwinding(line2, part);
        return cg.fromJs(part, element, `${what} an array holding`, at);
      };
      if (r.kind === "array") {
        const data = this.host.temp();
        const line3 = `call ptr @fsh_rt_js_array_alloc(i64 ${length}, i64 ${this.arrays().bytes(r.element, "1")}, ptr ${this.host.panicAt(at)})`;
        this.transfers().unwinding(line3, data);
        this.arrays().elements(r.element, data, length, (cg, slot, i) => {
          const line9 = `store ${cg.llvm(r.element)} ${read(cg, i, r.element)}, ptr ${slot}`;
          cg.emit(line9);
        });
        this.host.emit(`call void @fsh_rt_js_release(ptr ${box})`);
        return this.arrays().built(data, length, length);
      }
      const parts =
        r.kind === "fixed"
          ? Array.from({ length: r.size }, () => r.element)
          : this.host.tables.typing.elementsOf(type as ObjectType);
      const enough = this.host.temp();
      this.host.emit(
        `${enough} = icmp ${r.kind === "fixed" ? "eq" : "sge"} i64 ${length}, ${parts.filter((p) => r.kind === "fixed" || !this.host.tables.typing.isOption(p)).length}`,
      );
      expect(this.host, enough);
      let made = "zeroinitializer";
      let iAt: usize = 0;
      for (const element of parts) {
        const i = iAt;
        iAt++;
        const next = this.host.temp();
        const line10 = `${next} = insertvalue ${this.host.llvm(type)} ${made}, ${this.host.llvm(element)} ${read(this.host, String(i), element)}, ${r.kind === "fixed" ? `${i}` : this.host.tables.typing.fieldPath(type as ObjectType, String(i)).join(", ")}`;
        this.host.emit(line10);
        made = next;
      }
      this.host.emit(`call void @fsh_rt_js_release(ptr ${box})`);
      return made;
    }
    // A JS object as a new Fish object of its declared shape, each property read in turn.
    if (r.kind === "object") {
      const jsMatches3 = this.jsMatches(box, type);
      expect(this.host, jsMatches3);
      let made = "zeroinitializer";
      for (const f of r.fields) {
        const next = this.host.temp();
        const v = this.jsGet(
          box,
          f.name,
          f.type,
          `${what} an object whose '${f.name}' is`,
          at,
        );
        this.host.emit(
          `${next} = insertvalue ${this.host.llvm(type)} ${made}, ${this.host.llvm(f.type)} ${v}, ${this.host.tables.typing.fieldPath(type as ObjectType, f.name).join(", ")}`,
        );
        made = next;
      }
      this.host.emit(`call void @fsh_rt_js_release(ptr ${box})`);
      return made;
    }
    assert(
      false,
      `internal error: no reading of a '${this.host.tables.typing.show(type)}' out of JS`,
    );
    return "undef";
  }

  // A JS value read as the first member of a union it is: literals tried first, then the rest,
  // a plain JsValue last as it takes anything.
  jsUnion(
    this: Mut<this>,
    box: string,
    type: UnionType,
    what: string,
    at: Ref<Span>,
  ): string {
    const rank = (cg: Mut<H>, m: Type) =>
      cg.kindOf(m) === "literal" ? 0 : cg.tables.typing.isPlainJs(m) ? 2 : 1;
    let order = this.host.tables.typing
      .rec(type)
      .members.map((m) => this.host.tables.typing.unboxed(m));
    order.sort((a, b) => rank(this.host, a) - rank(this.host, b));
    const [slot, done] = [
      this.host.alloca(this.host.llvm(type)),
      this.host.label(),
    ];
    for (const m of order) {
      const [yes, no] = [this.host.label(), this.host.label()];
      const line = `br i1 ${this.jsMatches(box, m)}, label %${yes}, label %${no}`;
      this.host.emit(line);
      this.host.startBlock(yes);
      const fromJs2 = this.fromJs(box, m, what, at);
      const line2 = `store ${this.host.llvm(type)} ${this.host.convert(fromJs2, m, type)}, ptr ${slot}`;
      this.host.emit(line2);
      this.host.emit(`br label %${done}`);
      this.host.startBlock(no);
    }
    const line3 = `call void @fsh_rt_js_mismatch(ptr ${box}, ptr ${this.host.cString(what)}, ptr ${this.host.cString(promised(this.host.release, this.host.jsDeclared, this.host.tables.typing.show(type)))}, ptr ${this.host.panicAt(at)})`;
    this.transfers().unwinding(line3);
    this.host.emit("unreachable");
    this.host.startBlock(done);
    const out = this.host.temp();
    this.host.emit(`${out} = load ${this.host.llvm(type)}, ptr ${slot}`);
    return out;
  }

  // Whether a JS value is of a declared type, as an `i1`: a literal by its value, an array or a
  // tuple by each element, an object by each property, and a handle's shape by having each
  // property it can't leave out, its literal properties matching. Nothing it reads throws.
  jsMatches(this: Mut<this>, box: string, m: Type): string {
    const is = (cg: Mut<H>, kind: i32, s = "null", d = "0.0") => {
      const [r, b] = [cg.temp(), cg.temp()];
      cg.emit(
        `${r} = call i32 @fsh_rt_js_is(ptr ${box}, i32 ${kind}, ptr ${s}, double ${d})`,
      );
      cg.emit(`${b} = icmp ne i32 ${r}, 0`);
      return b;
    };
    if (this.host.tables.typing.isPlainJs(m)) return "true";
    if (m === "null") return is(this.host, 1);
    if (m === "string") return is(this.host, 2);
    if (m === "boolean") return is(this.host, 4);
    if (isFloat(m) || isInteger(m)) return is(this.host, 3);
    if (typeof m === "string") return "false";
    const r = this.host.tables.typing.rec(m);
    if (r.kind === "literal") {
      const literal = this.jsLiteral(r.value);
      return is(this.host, literal[0], literal[1], literal[2]);
    }
    if (r.kind === "param") return this.jsMatches(box, r.concrete!);
    if (r.kind === "union") {
      // Any member, the rest tried only while none has matched.
      const members = r.members.map((m) => this.host.tables.typing.unboxed(m));
      let any = this.jsMatches(box, members[0]!);
      for (let i: usize = 1; i < members.length; i++) {
        const member = members[i]!;
        const none = this.host.temp();
        this.host.emit(`${none} = xor i1 ${any}, true`);
        const later = this.both(none, (cg) =>
          new JsValues(cg).jsMatches(box, member),
        );
        const v = this.host.temp();
        this.host.emit(`${v} = or i1 ${any}, ${later}`);
        any = v;
      }
      return any;
    }
    if (
      r.kind === "array" ||
      r.kind === "fixed" ||
      (r.kind === "object" && r.tuple === true)
    ) {
      const is2 = is(this.host, 10);
      return this.jsArrayMatches(
        box,
        m as ArrayType | FixedType | ObjectType,
        is2,
      );
    }
    if (r.kind === "object") {
      let all = is(this.host, 9);
      for (const f of r.fields)
        all = this.both(all, (cg) => {
          const cString2 = cg.cString(f.name);
          return new JsValues(cg).jsPart(box, cString2, "-1", (cg, part) =>
            new JsValues(cg).jsMatches(part, f.type),
          );
        });
      return all;
    }
    const shape =
      r.kind === "block"
        ? this.host.tables.typing.jsShape(m as BlockType)
        : undefined;
    let all = is(this.host, 9);
    let shaped: { name: string; type: Type }[] = [];
    if (shape !== undefined) {
      const written = this.host.tables.typing.rec(shape).fields;
      for (const f of written) shaped.push({ name: f.name, type: f.type });
    }
    for (const f of shaped) {
      if (this.host.tables.typing.isOption(f.type)) continue;
      const ft =
        typeof f.type === "string"
          ? undefined
          : this.host.tables.typing.rec(f.type);
      const [kind, s, d]: [i32, string, string] =
        ft?.kind === "literal" ? this.jsLiteral(ft.value) : [11, "null", "0.0"];
      const [r, b, both] = [
        this.host.temp(),
        this.host.temp(),
        this.host.temp(),
      ];
      const line = `${r} = call i32 @fsh_rt_js_field_is(ptr ${box}, ptr ${this.host.cString(f.name)}, i32 ${kind}, ptr ${s}, double ${d})`;
      this.host.emit(line);
      this.host.emit(`${b} = icmp ne i32 ${r}, 0`);
      this.host.emit(`${both} = and i1 ${all}, ${b}`);
      all = both;
    }
    return all;
  }

  // `first`, and then, only where it holds, what `then` tests, as an `i1`.
  both(this: Mut<this>, first: string, then: (cg: Mut<H>) => string): string {
    const [more, done, from] = [
      this.host.label(),
      this.host.label(),
      this.host.block,
    ];
    this.host.emit(`br i1 ${first}, label %${more}, label %${done}`);
    this.host.startBlock(more);
    const second = then(this.host);
    const after = this.host.block;
    this.host.emit(`br label %${done}`);
    this.host.startBlock(done);
    const v = this.host.temp();
    this.host.emit(
      `${v} = phi i1 [ false, %${from} ], [ ${second}, %${after} ]`,
    );
    return v;
  }

  // What `test` says of a property, by name, or an element, by index, of a JS value, read
  // without throwing: one that throws as it is read is undefined.
  jsPart(
    this: Mut<this>,
    box: string,
    name: string,
    index: string,
    test: (cg: Mut<H>, part: string) => string,
  ): string {
    const part = this.host.temp();
    this.host.emit(
      `${part} = call ptr @fsh_rt_js_peek(ptr ${box}, ptr ${name === "null" ? "null" : name}, i64 ${index})`,
    );
    const v = test(this.host, part);
    this.host.emit(`call void @fsh_rt_js_release(ptr ${part})`);
    return v;
  }

  // Whether a JS array holds what an array, fixed array or tuple type says, every element of it.
  jsArrayMatches(
    this: Mut<this>,
    box: string,
    m: Type,
    isArray: string,
  ): string {
    if (typeof m === "string") return "false";
    const r = this.host.tables.typing.rec(m);
    return this.both(isArray, (cg) => {
      const length = cg.temp();
      cg.emit(`${length} = call i64 @fsh_rt_js_count(ptr ${box})`);
      if (r.kind === "object") {
        const parts = cg.tables.typing.elementsOf(m as ObjectType);
        const enough = cg.temp();
        cg.emit(
          `${enough} = icmp sge i64 ${length}, ${parts.filter((p) => !cg.tables.typing.isOption(p)).length}`,
        );
        return parts.reduce(
          (all, element, i) =>
            new JsValues(cg).both(all, (cg) =>
              new JsValues(cg).jsPart(box, "null", String(i), (cg, part) =>
                new JsValues(cg).jsMatches(part, element),
              ),
            ),
          enough,
        );
      }
      const element = (r as ArrayRecord | FixedRecord).element;
      const fits = r.kind === "fixed" ? cg.temp() : "true";
      if (r.kind === "fixed")
        cg.emit(`${fits} = icmp eq i64 ${length}, ${r.size}`);
      return new JsValues(cg).both(fits, (cg) => {
        // Each element in turn, until one doesn't match.
        const [i, ok] = [cg.alloca("i64"), cg.alloca("i1")];
        cg.emit(`store i64 0, ptr ${i}`);
        cg.emit(`store i1 true, ptr ${ok}`);
        const [test, body, next, end] = [
          cg.label(),
          cg.label(),
          cg.label(),
          cg.label(),
        ];
        cg.emit(`br label %${test}`);
        cg.startBlock(test);
        const [at, more] = [cg.temp(), cg.temp()];
        cg.emit(`${at} = load i64, ptr ${i}`);
        cg.emit(`${more} = icmp slt i64 ${at}, ${length}`);
        cg.emit(`br i1 ${more}, label %${body}, label %${end}`);
        cg.startBlock(body);
        const matched = new JsValues(cg).jsPart(box, "null", at, (cg, part) =>
          new JsValues(cg).jsMatches(part, element),
        );
        cg.emit(`br i1 ${matched}, label %${next}, label %${end}`);
        cg.startBlock(next);
        const step = cg.temp();
        cg.emit(`${step} = add i64 ${at}, 1`);
        cg.emit(`store i64 ${step}, ptr ${i}`);
        cg.emit(`br label %${test}`);
        cg.startBlock(end);
        const [reached, all] = [cg.temp(), cg.temp()];
        cg.emit(`${reached} = load i64, ptr ${i}`);
        cg.emit(`${all} = icmp eq i64 ${reached}, ${length}`);
        return all;
      });
    });
  }

  // What `fsh_rt_js_is` takes to test for a literal: its kind, and its text or number.
  jsLiteral(
    this: Mut<this>,
    value: string | bigint | boolean,
  ): [i32, string, string] {
    if (typeof value === "string") return [5, this.host.text(value), "0.0"];
    if (typeof value === "boolean") return [value ? 7 : 6, "null", "0.0"];
    return [8, "null", floatConstant(toFloat(value), "f64")];
  }

  // A JsValue narrowed to a string, number or boolean, read out of JS.
  jsRead(this: Mut<this>, box: string, as: Type): string {
    const [read, v] = [this.host.temp(), this.host.temp()];
    if (as === "string") {
      this.host.emit(`${read} = call ptr @fsh_rt_js_string(ptr ${box})`);
      return read;
    }
    if (as === "f64") {
      this.host.emit(`${read} = call double @fsh_rt_js_number(ptr ${box})`);
      return read;
    }
    this.host.emit(`${read} = call i32 @fsh_rt_js_boolean(ptr ${box})`);
    this.host.emit(`${v} = icmp ne i32 ${read}, 0`);
    return v;
  }
}

// How a panic names the declaration a JS value didn't match, `its declaration says`, with where
// it is in a debug build.
function declaration(release: boolean, at: string | undefined): string {
  return at !== undefined && !release
    ? `its declaration at ${at} says`
    : "its declaration says";
}

// What a panic says the declaration promised, as `its declaration says 'string'`.
function promised(
  release: boolean,
  at: string | undefined,
  type: string,
): string {
  return `${declaration(release, at)} '${type}'`;
}
