import { collection } from "./typefns.fsh";
import { soaElementClass } from "./soa.fsh";
import { catalogued, CompileError } from "./diag.fsh";
import { didYouMean } from "./suggest.fsh";
import type {
  Expr,
  ObjectProp,
  Param,
  Pattern,
  PatternProp,
  Span,
  Stmt,
  TypeNode,
} from "./parser.fsh";
import { made } from "./match.fsh";
import { channel, fields, counted, interior } from "./resolve.fsh";
import {
  EMBEDDED,
  MAP_METHODS,
  SET_METHODS,
  SET_OPERATIONS,
  type InteriorRecord,
  isFloat,
  isInteger,
  isNumeric,
  redundantBang,
  type HandleType,
  type BlockType,
  type InteriorType,
  type Typing,
} from "./typing.fsh";
import type {
  ArrayType,
  UnionType,
  FixedType,
  MapType,
  PointerType,
  ClassType,
  ClosureType,
  Field,
  ObjectType,
  Type,
} from "./typing.fsh";
import { unsupported } from "./unsupported.fsh";
import { STD_BASE } from "./std.fsh";
import { stdModuleAt, textAt } from "./program.fsh";
import {
  comparable,
  declareAs,
  lookedAt,
  objectsMeet,
  testsDyns,
} from "./unions.fsh";
import { isError } from "./narrow.fsh";
import { nextId } from "./nodes.fsh";
import { cloneExpr, cloneTypeNode, idOfExpr, withIdExpr } from "./rebuild.fsh";
import {
  type Call,
  type Context,
  type Elements,
  isFixed,
  MAP_ARGUMENTS,
  ONABORT,
  MAP_CHANGES,
  UDP_OPTIONS,
  blockArity,
  callNode,
  isArray,
  isRefType,
  joinable,
  kindOf,
  lentType,
  namedPlace,
  notIterable,
  recOf,
  renumbered,
  spanned,
  stringLike,
  withArgs,
  TCP_OPTIONS,
  ATOMIC_UPDATES,
  validateAtomicOrder,
  validateAtomicFailureOrder,
} from "./context.fsh";
import { Expecting } from "./expecting.fsh";
import { Receivers } from "./receivers.fsh";
import { Interop } from "./interop.fsh";
import type { LinkField } from "./compilation.fsh";

// std's statics and the built-in collections: `Array` and `Object` statics, dictionaries, spreads,
// interior and counted values, cells, blocks, maps, handles, sockets and signals.
export class Builtins<C extends Context> {
  ctx: Mut<C>;

  constructor(ctx: Mut<C>) {
    this.ctx = ctx;
  }

  typing(): Ref<Typing> {
    return this.ctx.typing();
  }

  expecting(this: Mut<this>): Expecting<C> {
    return new Expecting(this.ctx);
  }

  receivers(this: Mut<this>): Receivers<C> {
    return new Receivers(this.ctx);
  }

  interop(this: Mut<this>): Interop<C> {
    return new Interop(this.ctx);
  }

  // A call of one of std's functions. Each argument meets that function's parameter, whatever it met
  // where it was written: a receiver read through a reference met what the reference points at.
  typedCall(
    this: Mut<this>,
    name: string,
    args: Expr[],
    at: Ref<Span>,
    typeArgs: TypeNode[] = [],
  ): Expr {
    for (const a of args) this.ctx.coercions().delete(a);
    return {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee: {
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name,
        start: at.start,
        end: at.end,
      },
      args,
      typeArgs,
      optional: false,
      start: at.start,
      end: at.end,
    };
  }

  // `includes`, `indexOf` or `lastIndexOf` on an array whose elements compare through `equals`,
  // searched for by std.
  /** @throws {CompileError} */
  private equalAt(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    element: Type,
  ): { type: Type; what: string } {
    const at = { start: e.start, end: e.end };
    const back = callee.name === "lastIndexOf";
    const from: Expr =
      e.args.length > 1
        ? cloneExpr(e.args[1]!)
        : {
            id: nextId(this.ctx.tables().ids),
            kind: "int",
            value: back ? 9223372036854775807n : 0n,
            ...at,
          };
    let args = [cloneExpr(callee.object), cloneExpr(e.args[0]!), from];
    const whether = callee.name === "includes";
    if (!whether)
      args.push({
        id: nextId(this.ctx.tables().ids),
        kind: "bool",
        value: back,
        ...at,
      });
    const helper = whether ? "array includes" : "array equal at";
    const typeArg = this.interop().presetNode(element, at);
    const found = this.typedCall(helper, args, at, [typeArg]);
    const made = this.expecting().become(e, found);
    return { type: this.ctx.value(made), what: `'${callee.name}'` };
  }

  // `Error.isError(v)`: whether v holds an Error, decided by its type or a union's tag, which
  // narrows a union to its Error members as `Array.isArray` does to its arrays.
  /** @throws {CompileError} */
  errorIsError(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } {
    if (callee.optional || e.optional)
      throw catalogued(
        "E0505",
        "expr.alwaysThere",
        ["Error.isError"],
        e.start,
        e.end,
      );
    if (
      e.typeArgs.length > 0 ||
      e.args.length !== 1 ||
      e.args[0]!.kind === "spread"
    )
      throw catalogued("E0504", "expr.errorIsErrorArgs", [], e.start, e.end);
    const v: Ref<Expr> = e.args[0]!;
    const found = this.ctx.read(v);
    const t = lookedAt(this.ctx, v, found);
    const held = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
    const r = recOf(this.typing(), held);
    if (r?.kind === "dyn" || this.typing().holdsPlainJs(held))
      throw catalogued(
        "E0109",
        "expr.errorIsErrorUnknown",
        [this.typing().show(held)],
        v.start,
        v.end,
      );
    if (held !== t && r?.kind === "union")
      throw unsupported("unsupported.errorIsErrorThroughReferences", v);
    testsDyns(this.ctx, held, "Error", "expr.errorIsErrorUnknown", {
      start: v.start,
      end: v.end,
    });
    this.ctx.tables().kindTests.setId(e.id, "Error");
    return { type: "boolean", what: "'Error.isError'" };
  }

  // `Error.captureStackTrace(e, fn?)`: records the current stack onto `e` (an Error or subclass),
  // omitting `fn` and all frames above it when `fn` is given. Rewritten to `e.__captureStack(skip)`
  // so mutability, subclass inheritance, and downstream passes work directly.
  /** @throws {CompileError} */
  errorCaptureStackTrace(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } {
    if (callee.optional || e.optional)
      throw catalogued(
        "E0505",
        "expr.alwaysThere",
        ["Error.captureStackTrace"],
        e.start,
        e.end,
      );
    if (e.typeArgs.length > 0)
      throw catalogued(
        "E0106",
        "expr.noTypeArgs",
        ["Error.captureStackTrace"],
        e.start,
        e.end,
      );
    if (
      e.args.length < 1 ||
      e.args.length > 2 ||
      e.args.some((a) => a.kind === "spread")
    )
      throw catalogued(
        "E0504",
        "expr.errorCaptureStackArgs",
        [],
        e.start,
        e.end,
      );
    const target: Ref<Expr> = e.args[0]!;
    let targetType: Type;
    if (target.kind === "this" && this.ctx.st.self !== undefined)
      targetType = this.ctx.st.self!.type;
    else {
      const probe = this.spannedCopy(target);
      targetType = this.ctx.read(probe);
    }
    const held = isRefType(this.typing(), targetType)
      ? this.typing().rec(targetType).to
      : targetType;
    const unfolded = this.ctx.tables().typing.unfolded(held);
    if (!isError(this.typing(), unfolded))
      throw catalogued(
        "E0504",
        "expr.errorCaptureStackTarget",
        [this.typing().show(held)],
        target.start,
        target.end,
      );
    const skip = e.args.length === 2 ? this.captureSkipName(e.args[1]!) : "";
    const at = { start: e.start, end: e.end };
    const call: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee: {
        id: nextId(this.ctx.tables().ids),
        kind: "member",
        object: cloneExpr(target),
        name: "__captureStack",
        optional: false,
        ...at,
      },
      args: [
        {
          id: nextId(this.ctx.tables().ids),
          kind: "string",
          value: skip,
          ...at,
        },
      ],
      typeArgs: [],
      optional: false,
      ...at,
    };
    const made = this.expecting().become(e, call);
    return this.receivers().callMade(made);
  }

  // The shadow-stack frame name to omit from `Error.captureStackTrace(e, fn)`: empty for
  // `undefined`, `Class.constructor` for a class, `fn` for a function, or `Class.method` for a
  // static or instance method.
  /** @throws {CompileError} */
  private captureSkipName(this: Mut<this>, fn: Ref<Expr>): string {
    if (fn.kind === "ident") {
      const local = this.ctx.lookup(fn.name, undefined);
      if (local === undefined && fn.name === "undefined") return "";
      if (local !== undefined) {
        const lt = this.ctx.tables().arenas.localOf(local).type;
        const lower = this.ctx.tables().typing.lower(lt);
        const r = recOf(this.typing(), lower);
        if (r?.kind === "closure") return fn.name;
        throw catalogued(
          "E0504",
          "expr.errorCaptureStackFn",
          [],
          fn.start,
          fn.end,
        );
      }
      const cid = this.ctx.classes().get(fn.name);
      if (cid !== undefined) {
        const clsType = this.ctx.tables().arenas.classOf(cid).type;
        const name = this.typing()
          .rec(clsType)
          .name.replace(/(?<=[\w$])-fsh\d+\b/g, "");
        return `${name}.constructor`;
      }
      const bid = this.ctx.byName().get(fn.name);
      if (bid !== undefined) {
        const body = this.ctx.tables().arenas.bodyOf(bid);
        return body.name.replace(/(?<=[\w$])-fsh\d+\b/g, "");
      }
      throw catalogued(
        "E0504",
        "expr.errorCaptureStackFn",
        [],
        fn.start,
        fn.end,
      );
    }
    if (fn.kind === "member" && !fn.optional) {
      if (
        fn.object.kind === "ident" &&
        this.ctx.lookup(fn.object.name, undefined) === undefined
      ) {
        const cid = this.ctx.classes().get(fn.object.name);
        if (cid !== undefined) {
          const clsType = this.ctx.tables().arenas.classOf(cid).type;
          const name = this.typing()
            .rec(clsType)
            .name.replace(/(?<=[\w$])-fsh\d+\b/g, "");
          return fn.name === "constructor"
            ? `${name}.constructor`
            : `${name}.static ${fn.name}`;
        }
      }
      if (fn.object.kind === "this" && this.ctx.st.self !== undefined) {
        const name = this.typing()
          .rec(this.ctx.st.self!.type)
          .name.replace(/(?<=[\w$])-fsh\d+\b/g, "");
        return `${name}.${fn.name}`;
      }
      if (fn.object.kind === "ident") {
        const local = this.ctx.lookup(fn.object.name, undefined);
        if (local !== undefined) {
          const lt = this.ctx.tables().arenas.localOf(local).type;
          const held = isRefType(this.typing(), lt)
            ? this.typing().rec(lt).to
            : lt;
          const unfolded = this.ctx.tables().typing.unfolded(held);
          const r = recOf(this.typing(), unfolded);
          if (r?.kind === "class")
            return `${r.name.replace(/(?<=[\w$])-fsh\d+\b/g, "")}.${fn.name}`;
        }
      }
    }
    throw catalogued("E0504", "expr.errorCaptureStackFn", [], fn.start, fn.end);
  }

  // `Iterator.from(xs)`: a generator over what `for...of` reads from xs. A named array is lent, as
  // its `values()` is; a reference is read through, each value cloned; anything else moves in.
  /** @throws {CompileError} */
  iteratorFrom(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } {
    if (callee.optional || e.optional)
      throw catalogued(
        "E0505",
        "expr.alwaysThere",
        ["Iterator.from"],
        e.start,
        e.end,
      );
    if (e.typeArgs.length > 0)
      throw catalogued(
        "E0106",
        "expr.noTypeArgs",
        ["Iterator.from"],
        e.start,
        e.end,
      );
    if (e.args.length !== 1 || e.args[0]!.kind === "spread")
      throw catalogued("E0504", "expr.iteratorFromArgs", [], e.start, e.end);
    const source: Ref<Expr> = e.args[0]!;
    const at = { start: e.start, end: e.end };
    const t = this.ctx.value(source);
    const held = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
    const ref = held !== t;
    if (
      this.ctx.tables().typing.iteratedBy(held) === undefined &&
      this.ctx.iteratorCall(source, held) === undefined
    )
      throw catalogued(
        "E0119",
        "expr.iteratorFromSource",
        [this.typing().show(t)],
        source.start,
        source.end,
      );
    let made: Expr;
    if (isArray(this.typing(), held) && namedPlace(source))
      made = {
        id: nextId(this.ctx.tables().ids),
        kind: "call",
        callee: {
          id: nextId(this.ctx.tables().ids),
          kind: "member",
          object: cloneExpr(source),
          name: "values",
          optional: false,
          ...at,
        },
        args: [],
        typeArgs: [],
        optional: false,
        ...at,
      };
    else
      made = this.interop().stdHelper(
        "Iterator.from",
        ref ? "iterator from ref" : "iterator from",
        [cloneExpr(source)],
        at,
      );
    const replaced = this.ctx.tables().rewrites.replace(e, made);
    return this.receivers().callMade(replaced);
  }

  /** @throws {CompileError} */
  arrayStatic(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } {
    const at = { start: callee.start, end: callee.end };
    if (callee.name === "of") {
      if (e.typeArgs.length > 1)
        throw catalogued("E0106", "expr.arrayOfTypeArgs", [], e.start, e.end);
      if (e.typeArgs.length > 0)
        this.ctx.tables().ofElements.setId(e.id, cloneTypeNode(e.typeArgs[0]!));
      let elements: Elements = [];
      for (const a of e.args) elements.push(cloneExpr(a));
      const tables = this.ctx.tables();
      const literal = tables.rewrites.replace(e, {
        id: 0,
        kind: "array",
        elements,
        start: e.start,
        end: e.end,
      });
      return { type: this.ctx.value(literal), what: "'Array.of'" };
    }
    // `Array.isArray(v)`: whether v holds an array, which narrows a union to its array members.
    if (callee.name === "isArray") {
      if (e.typeArgs.length > 0 || e.args.length !== 1)
        throw catalogued("E0504", "expr.arrayIsArrayArgs", [], e.start, e.end);
      const v: Ref<Expr> = e.args[0]!;
      const found = this.ctx.read(v);
      lookedAt(this.ctx, v, found);
      this.ctx.tables().kindTests.setId(e.id, "Array");
      return { type: "boolean", what: "'Array.isArray'" };
    }
    if (callee.name === "fromAsync") return this.fromAsync(e, at);
    if (callee.name !== "from")
      throw catalogued(
        "E0502",
        "expr.arrayNoStatic",
        [callee.name],
        callee.start,
        callee.end,
      );
    if (e.typeArgs.length > 0)
      throw catalogued("E0106", "expr.arrayFromTypeArgs", [], e.start, e.end);
    if (e.args.length < 1 || e.args.length > 2)
      throw catalogued("E0504", "expr.arrayFromArgs", [], e.start, e.end);
    const source: Ref<Expr> = e.args[0]!;
    const mapping = e.args.length > 1;
    let length: Expr | undefined = undefined;
    if (source.kind === "object" && source.props.length === 1) {
      const prop: Ref<ObjectProp> = source.props[0]!;
      if (prop.kind === "property" && prop.key === "length")
        length = this.arrayLength(prop.value, false);
      else if (
        prop.kind === "shorthand" &&
        prop.name === "length" &&
        prop.default === undefined
      ) {
        const named: Expr = {
          id: nextId(this.ctx.tables().ids),
          kind: "ident",
          name: "length",
          start: prop.start,
          end: prop.end,
        };
        length = this.arrayLength(named, false);
      }
    }
    let made: Expr;
    if (length !== undefined) {
      if (!mapping)
        throw catalogued("E0504", "expr.arrayFromLength", [], e.start, e.end);
      made = this.typedCall("array range", [length], at);
    } else {
      const t = this.ctx.value(source);
      const held = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
      if (isFixed(this.typing(), held))
        return this.fromFixed(e, held as FixedType, mapping);
      const inner = this.ctx.embeddedIterated(source, held);
      if (inner !== undefined) {
        const id = nextId(this.ctx.tables().ids);
        const calleeId = nextId(this.ctx.tables().ids);
        const listing =
          this.receivers().embeddedOf(held)!.embedded === "Set"
            ? "values"
            : "entries";
        const listed: Expr = {
          id,
          kind: "call",
          callee: {
            id: calleeId,
            kind: "member",
            object: inner,
            name: listing,
            optional: false,
            ...at,
          },
          args: [],
          typeArgs: [],
          optional: false,
          ...at,
        };
        let args: Expr[] = [listed];
        for (let i: usize = 1; i < e.args.length; i++)
          args.push(cloneExpr(e.args[i]!));
        const replaced = this.ctx.tables().rewrites.replace(e, { ...e, args });
        const wanted = this.ctx.exprsState.wanted.get(e);
        if (wanted !== undefined)
          this.ctx.exprsState.wanted.setId(replaced.id, wanted);
        return this.receivers().callMade(replaced);
      }
      if (this.typing().iterableElement(held) !== undefined)
        made = this.typedCall(
          isRefType(this.typing(), t)
            ? "array from iterable ref"
            : "array from iterable",
          [cloneExpr(source)],
          at,
        );
      else if (isArray(this.typing(), held))
        made = mapping
          ? cloneExpr(source)
          : {
              id: nextId(this.ctx.tables().ids),
              kind: "call",
              callee: {
                id: nextId(this.ctx.tables().ids),
                kind: "member",
                object: cloneExpr(source),
                name: "slice",
                optional: false,
                ...at,
              },
              args: [],
              typeArgs: [],
              optional: false,
              ...at,
            };
      else if (stringLike(this.ctx.tables().typing, held))
        made = this.typedCall("array chars", [cloneExpr(source)], at);
      else if (this.typing().yieldsOf(held) !== undefined)
        made = this.typedCall("array collect", [cloneExpr(source)], at);
      // Asked twice, as the ids each asking makes are kept in step with the code before.
      else if (this.ctx.iteratorCall(source, held) !== undefined) {
        const iterated = this.ctx.iteratorCall(source, held)!;
        made = this.typedCall("array collect", [iterated], at);
      } else
        throw catalogued(
          "E0119",
          "expr.arrayFromSource",
          [this.typing().show(t)],
          source.start,
          source.end,
        );
    }
    if (mapping) {
      const id = nextId(this.ctx.tables().ids);
      const calleeId = nextId(this.ctx.tables().ids);
      const object = made;
      made = {
        id,
        kind: "call",
        callee: {
          id: calleeId,
          kind: "member",
          object,
          name: "map",
          optional: false,
          ...at,
        },
        args: [cloneExpr(e.args[1]!)],
        typeArgs: [],
        optional: false,
        ...at,
      };
    }
    const madeId = idOfExpr(made);
    const replaced = this.ctx
      .tables()
      .rewrites.replace(e, withIdExpr(made, madeId, 0, [e.start, e.end]));
    const wanted = this.ctx.exprsState.wanted.get(e);
    if (wanted !== undefined)
      this.ctx.exprsState.wanted.setId(replaced.id, wanted);
    const given = this.receivers().callMade(replaced);
    this.collects(replaced, given.type, e);
    return given;
  }

  // Refuses a call of std's that gathers the mutable references a generator gives into an array.
  /** @throws {CompileError} */
  private collects(
    this: Ref<this>,
    call: Ref<Expr>,
    given: Type,
    at: Ref<Expr>,
  ): void {
    if (
      call.kind === "call" &&
      call.callee.kind === "ident" &&
      (call.callee.name === "array collect" ||
        call.callee.name === "array from iterable") &&
      this.typing().holdsMut(given)
    )
      throw catalogued("E0203", "moves.collectsMut", [], at.start, at.end);
  }

  // `Array.fromAsync(xs)`: an async generator collected in order by the prelude's helper, or an
  // array of promises, which already run, awaited together as `Promise.all` of it.
  /** @throws {CompileError} */
  private fromAsync(
    this: Mut<this>,
    e: Ref<Call>,
    at: Ref<Span>,
  ): { type: Type; what: string } {
    if (e.typeArgs.length > 0)
      throw catalogued(
        "E0106",
        "expr.noTypeArgs",
        ["Array.fromAsync"],
        e.start,
        e.end,
      );
    if (e.args.length !== 1 || e.args[0]!.kind === "spread")
      throw catalogued("E0504", "expr.arrayFromAsyncArgs", [], e.start, e.end);
    const source: Ref<Expr> = e.args[0]!;
    let promises = source.kind === "array";
    if (!promises) {
      const t = this.ctx.value(source);
      const held = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
      const r = recOf(this.typing(), held);
      const er = isArray(this.typing(), held)
        ? recOf(this.typing(), this.typing().rec(held as ArrayType).element)
        : undefined;
      promises =
        er !== undefined &&
        er.kind === "dyn" &&
        this.typing().promiseElement(er.of) !== undefined;
      if (
        !promises &&
        (r === undefined ||
          r.kind === "dyn" ||
          this.typing().yieldsOf(held, true) === undefined)
      )
        throw catalogued(
          "E0119",
          "expr.arrayFromAsyncSource",
          [this.typing().show(t)],
          source.start,
          source.end,
        );
    }
    let callee: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "ident",
      name: "array collect async",
      start: at.start,
      end: at.end,
    };
    if (promises) {
      if (!this.ctx.view().awaitedNow.has(e))
        throw catalogued(
          "E0305",
          "expr.arrayFromAsyncAwaited",
          [],
          e.start,
          e.end,
        );
      const promise: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: "Promise",
        start: at.start,
        end: at.end,
      };
      callee = {
        id: nextId(this.ctx.tables().ids),
        kind: "member",
        object: promise,
        name: "all",
        optional: false,
        start: at.start,
        end: at.end,
      };
    }
    const made = this.ctx.tables().rewrites.replace(e, {
      id: 0,
      kind: "call",
      callee,
      args: [cloneExpr(source)],
      typeArgs: [],
      optional: false,
      start: e.start,
      end: e.end,
    });
    return this.receivers().callMade(made);
  }

  // `Array.from(fixed)` clones a fixed array's elements onto a new array; with a function, it is
  // that array mapped.
  /** @throws {CompileError} */
  fromFixed(
    this: Mut<this>,
    e: Ref<Call>,
    fixed: FixedType,
    mapping: boolean,
  ): { type: Type; what: string } {
    const element = this.typing().rec(fixed).element;
    if (!mapping) {
      this.receivers().clonable(
        element,
        { start: e.start, end: e.end },
        "Array.from",
      );
      this.ctx.tables().fixedArrays.addId(e.id);
      const array = this.ctx.tables().typing.arrayType(element);
      this.ctx.types().set(e, array);
      return { type: array, what: "'Array.from'" };
    }
    const arrayName: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "ident",
      name: "Array",
      start: e.start,
      end: e.end,
    };
    const fromCallee: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "member",
      object: arrayName,
      name: "from",
      optional: false,
      start: e.start,
      end: e.end,
    };
    const from: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee: fromCallee,
      args: [cloneExpr(e.args[0]!)],
      typeArgs: [],
      optional: false,
      start: e.start,
      end: e.end,
    };
    const mapCallee: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "member",
      object: from,
      name: "map",
      optional: false,
      start: e.start,
      end: e.end,
    };
    const made = this.ctx.tables().rewrites.replace(e, {
      id: 0,
      kind: "call",
      callee: mapCallee,
      args: [cloneExpr(e.args[1]!)],
      typeArgs: [],
      optional: false,
      start: e.start,
      end: e.end,
    });
    const wanted = this.ctx.exprsState.wanted.get(e);
    if (wanted !== undefined) this.ctx.exprsState.wanted.setId(made.id, wanted);
    return this.receivers().callMade(made);
  }

  // `Object.keys(o)`, `Object.values(o)` and `Object.entries(o)`: o's fields are known while
  // compiling, so each becomes an array literal reading them, the values cloned. A dictionary's
  // become calls of its Map's own, which give its entries in the order they were made.
  /** @throws {CompileError} */
  objectStatic(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } {
    const name = callee.name;
    if (name === "groupBy") return this.groupBy(e, callee, "Object");
    if (name === "assign")
      throw catalogued("E0504", "expr.objectAssignValue", [], e.start, e.end);
    if (name === "seal" || name === "preventExtensions")
      throw catalogued(
        "E0502",
        "expr.objectFixedShape",
        [name],
        callee.start,
        callee.end,
      );
    if (
      name !== "keys" &&
      name !== "values" &&
      name !== "entries" &&
      name !== "fromEntries" &&
      name !== "is" &&
      name !== "hasOwn" &&
      name !== "freeze" &&
      name !== "isFrozen"
    )
      throw catalogued(
        "E0502",
        "expr.objectNoStatic",
        [name],
        callee.start,
        callee.end,
      );
    if (callee.optional || e.optional)
      throw catalogued(
        "E0505",
        "expr.staticAlwaysThere",
        ["Object", name],
        e.start,
        e.end,
      );
    if (e.typeArgs.length > 0)
      throw catalogued(
        "E0106",
        "expr.noTypeArgs",
        [`Object.${name}`],
        e.start,
        e.end,
      );
    if (name === "is") return this.objectIs(e);
    if (name === "hasOwn") return this.objectHasOwn(e);
    if (name === "fromEntries") return this.fromEntries(e);
    if (name === "freeze") return this.objectFreeze(e);
    if (name === "isFrozen") return this.objectIsFrozen(e);
    if (e.args.length !== 1 || e.args[0]!.kind === "spread")
      throw catalogued("E0504", "expr.objectReadArgs", [name], e.start, e.end);
    const listed = this.enumListed(e, name, e.args[0]!);
    if (listed !== undefined) return listed;
    return this.objectStaticOf(e, name, e.args[0]!);
  }

  // `Object.fromEntries(pairs)`: an object literal when every key is a string written in place
  // and none is written twice, otherwise, or where a dictionary is expected, the dictionary the
  // pairs make, a repeated key keeping its first place and last value.
  /** @throws {CompileError} */
  private fromEntries(
    this: Mut<this>,
    e: Ref<Call>,
  ): { type: Type; what: string } {
    const what = "'Object.fromEntries'";
    const shape = `${what} takes an array of key and value pairs or a Map, as in 'Object.fromEntries([["a", 1]])'`;
    if (e.args.length !== 1 || e.args[0]!.kind === "spread")
      throw new CompileError("E0504", shape, e.start, e.end);
    const pairs: Ref<Expr> = e.args[0]!;
    const at = { start: e.start, end: e.end };
    let wanted = this.expecting().dictOf(
      this.ctx.exprsState.wanted.get(e) ?? "null",
    );
    if (wanted === undefined) {
      const props = this.knownEntries(pairs);
      if (props !== undefined) {
        const object = this.ctx
          .tables()
          .rewrites.replace(e, { id: 0, kind: "object", props, ...at });
        return { type: this.ctx.value(object), what };
      }
    }
    // The pairs are read once on their own to learn their types, as `new Map(pairs)` would.
    const probe = this.spannedCopy(pairs);
    if (wanted !== undefined) {
      const entries = this.entriesOf(wanted, false);
      const expectedList = this.ctx.tables().typing.arrayType(entries);
      this.expectPairList(probe, expectedList);
    }
    this.markPairList(probe);
    const t = this.ctx.value(probe);
    const held = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
    const isMap =
      kindOf(this.typing(), held) === "map" &&
      this.typing().rec(held as MapType).set !== true &&
      this.typing().rec(held as MapType).dict === undefined;
    let pair: Type[] | undefined = undefined;
    if (isMap)
      pair = [
        this.typing().rec(held as MapType).key,
        this.typing().rec(held as MapType).value,
      ];
    else if (isArray(this.typing(), held)) {
      const element = this.ctx
        .tables()
        .typing.lower(this.typing().rec(held as ArrayType).element);
      if (this.typing().isTuple(element)) {
        const r = this.typing().rec(element as ObjectType);
        if (
          r.fields.length === 2 &&
          r.rest === undefined &&
          r.required === undefined
        )
          pair = this.typing().elementsOf(element as ObjectType);
      }
    }
    if (pair === undefined)
      throw new CompileError(
        "E0504",
        `${shape}, not '${this.typing().show(t)}'`,
        pairs.start,
        pairs.end,
      );
    if (this.typing().widenLet(pair[0]!) !== "string")
      throw new CompileError(
        "E0504",
        `${what} makes an object, whose keys are strings, not '${this.typing().show(pair[0]!)}'; make each key one with 'String(k)'`,
        pairs.start,
        pairs.end,
      );
    if (wanted === undefined)
      wanted = this.ctx
        .tables()
        .typing.mapType(
          "string",
          this.typing().widenLet(pair[1]!),
          false,
          true,
        );
    let source: Expr = cloneExpr(pairs);
    if (isMap) {
      const entries: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "member",
        object: source,
        name: "entries",
        optional: false,
        ...at,
      };
      source = this.callOf(entries, [], at);
    }
    const mapName: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "ident",
      name: "Map",
      ...at,
    };
    const map = this.ctx.tables().rewrites.replace(e, {
      id: 0,
      kind: "new",
      callee: mapName,
      args: [source],
      typeArgs: [],
      ...at,
    });
    this.ctx.exprsState.wanted.setId(map.id, wanted);
    return { type: this.ctx.value(map), what };
  }

  // An object literal's properties for pairs written in place with string keys, none twice.
  private knownEntries(
    this: Mut<this>,
    pairs: Ref<Expr>,
  ): ObjectProp[] | undefined {
    if (pairs.kind !== "array") return undefined;
    let seen = new Set<string>();
    let props: ObjectProp[] = [];
    for (const x of pairs.elements) {
      if (x === undefined || x.kind !== "array" || x.elements.length !== 2)
        return undefined;
      const key: Ref<Expr | undefined> = x.elements[0];
      const value: Ref<Expr | undefined> = x.elements[1];
      if (
        key === undefined ||
        value === undefined ||
        key.kind !== "string" ||
        value.kind === "spread" ||
        seen.has(key.value)
      )
        return undefined;
      seen.add(key.value);
      props.push({
        id: nextId(this.ctx.tables().ids),
        kind: "property",
        key: key.value,
        value: cloneExpr(value),
        start: x.start,
        end: x.end,
      });
    }
    return props;
  }

  // `Object.keys(E)` and `Object.values(E)` over a C-like enum: its members' names, or its
  // members, in the order declared, known while compiling. Each member is listed once: the
  // entries TypeScript adds for a numeric enum's reverse mapping, its values as keys, are left out.
  /** @throws {CompileError} */
  private enumListed(
    this: Mut<this>,
    e: Ref<Call>,
    name: string,
    o: Ref<Expr>,
  ): { type: Type; what: string } | undefined {
    if (o.kind !== "ident" || this.ctx.lookup(o.name, undefined) !== undefined)
      return undefined;
    const info = this.ctx.enums().get(o.name);
    if (info === undefined || info.data !== undefined) return undefined;
    if (name !== "keys" && name !== "values")
      throw catalogued("E0502", "expr.objectEnumRead", [name], e.start, e.end);
    // An enum with computed members is settled first, so its members are all known.
    const members = this.ctx.enumMemberNames(o.name);
    const enumType = this.ctx.enums().get(o.name)!.type;
    const at = { start: e.start, end: e.end };
    let elements: Elements = [];
    for (const member of members) {
      if (name === "keys")
        elements.push({
          id: nextId(this.ctx.tables().ids),
          kind: "string",
          value: member,
          ...at,
        });
      else
        elements.push({
          id: nextId(this.ctx.tables().ids),
          kind: "member",
          object: {
            id: nextId(this.ctx.tables().ids),
            kind: "ident",
            name: o.name,
            start: o.start,
            end: o.end,
          },
          name: member,
          optional: false,
          ...at,
        });
    }
    const array = this.ctx
      .tables()
      .rewrites.replace(e, { id: 0, kind: "array", elements, ...at });
    const listing = this.ctx
      .tables()
      .typing.arrayType(name === "keys" ? "string" : enumType);
    this.ctx.expect(array, listing);
    return { type: this.ctx.value(array), what: `'Object.${name}'` };
  }

  // `Map.groupBy(xs, f)` and `Object.groupBy(xs, f)`: a call of the prelude's helper, which
  // borrows the array. What the helper can't do with the key is said at the call.
  /** @throws {CompileError} */
  groupBy(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    owner: "Map" | "Object",
  ): { type: Type; what: string } {
    if (callee.optional || e.optional)
      throw catalogued(
        "E0505",
        "expr.staticAlwaysThere",
        [owner, "groupBy"],
        e.start,
        e.end,
      );
    if (e.typeArgs.length > 0)
      throw catalogued(
        "E0106",
        "expr.noTypeArgs",
        [`${owner}.groupBy`],
        e.start,
        e.end,
      );
    if (e.args.length !== 2)
      throw catalogued("E0504", "expr.groupByArgs", [owner], e.start, e.end);
    this.refuseSpread(e.args);
    const items: Ref<Expr> = e.args[0]!;
    const t = this.ctx.value(items);
    const held = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
    if (!isArray(this.typing(), held))
      throw catalogued(
        "E0119",
        "expr.groupByArray",
        [owner, this.typing().show(t)],
        items.start,
        items.end,
      );
    this.ctx.exprsState.once.add(items.id);
    const tables = this.ctx.tables();
    const named: Expr = {
      id: nextId(tables.ids),
      kind: "ident",
      name:
        owner === "Map" ? "collection group by" : "collection group by object",
      start: callee.start,
      end: callee.end,
    };
    const made = tables.rewrites.replace(e, {
      ...callNode(e),
      callee: named,
      args: [cloneExpr(items), cloneExpr(e.args[1]!)],
    });
    try {
      return this.receivers().callMade(made);
    } catch (err) {
      if (err instanceof CompileError && err.start >= STD_BASE)
        throw catalogued(
          err.code,
          "expr.groupByKey",
          [owner, err.message],
          e.args[1]!.start,
          e.args[1]!.end,
        );
      throw err;
    }
  }

  // `BigInt.asIntN(bits, n)` and `BigInt.asUintN(bits, n)`: n wrapped to a signed or unsigned
  // integer of that many bits, still a bigint.
  /** @throws {CompileError} */
  bigWrap(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } {
    const what = `'BigInt.${callee.name}'`;
    if (callee.optional || e.optional)
      throw catalogued(
        "E0505",
        "expr.staticAlwaysThere",
        ["BigInt", callee.name],
        e.start,
        e.end,
      );
    if (e.typeArgs.length > 0)
      throw catalogued(
        "E0106",
        "expr.noTypeArgs",
        [`BigInt.${callee.name}`],
        e.start,
        e.end,
      );
    if (e.args.length !== 2)
      throw catalogued(
        "E0504",
        "expr.bigWrapArgs",
        [callee.name],
        e.start,
        e.end,
      );
    this.refuseSpread(e.args);
    const bits = this.ctx.read(e.args[0]!);
    if (bits !== "i64" && !this.ctx.takesNumber(e.args[0]!, "i64"))
      throw catalogued(
        "E0504",
        "expr.bitCount",
        [this.typing().show(bits)],
        e.args[0]!.start,
        e.args[0]!.end,
      );
    const n = this.ctx.operand(e.args[1]!);
    if (n !== "bigint")
      throw catalogued(
        "E0504",
        isInteger(n) ? "expr.bigWrapInteger" : "expr.bigWrapValue",
        [callee.name, this.typing().show(n)],
        e.args[1]!.start,
        e.args[1]!.end,
      );
    this.ctx.tables().bigWraps.addId(e.id);
    return { type: "bigint", what };
  }

  // `Symbol.for(key)` and `Symbol.keyFor(sym)`.
  /** @throws {CompileError} */
  symbolStatic(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } {
    if (callee.name === "for") {
      if (e.args.length !== 1)
        throw catalogued("E0504", "expr.symbolForArgs", [], e.start, e.end);
      const key = this.ctx.value(e.args[0]!);
      if (!stringLike(this.ctx.tables().typing, key))
        throw catalogued(
          "E0504",
          "expr.symbolForKey",
          [this.typing().show(key)],
          e.args[0]!.start,
          e.args[0]!.end,
        );
      this.ctx.tables().symbolCalls.addId(e.id);
      return { type: "symbol", what: "'Symbol.for'" };
    }
    if (e.args.length !== 1)
      throw catalogued("E0504", "expr.symbolKeyForArgs", [], e.start, e.end);
    const sym = this.ctx.operand(e.args[0]!);
    if (sym !== "symbol")
      throw catalogued(
        "E0504",
        "expr.symbolKeyForSym",
        [this.typing().show(sym)],
        e.args[0]!.start,
        e.args[0]!.end,
      );
    this.ctx.tables().symbolCalls.addId(e.id);
    return {
      type: this.ctx.tables().typing.unionType(["string", "null"]),
      what: "'Symbol.keyFor'",
    };
  }

  // `Symbol(description?)`: a new unique symbol value.
  /** @throws {CompileError} */
  symbolNew(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.args.length > 1)
      throw catalogued("E0504", "expr.symbolArgs", [], e.start, e.end);
    if (e.args.length === 1) {
      const t = this.ctx.operand(e.args[0]!);
      if (stringLike(this.ctx.tables().typing, t)) {
        // Converted to `string` in codegen.
      } else if (t !== "null" && !isNumeric(t)) {
        const r = recOf(this.typing(), t);
        let optStr = r?.kind === "union";
        if (r?.kind === "union") {
          for (const m of r.members) {
            if (m !== "null" && !stringLike(this.ctx.tables().typing, m)) {
              optStr = false;
              break;
            }
          }
        }
        if (!optStr)
          throw catalogued(
            "E0504",
            "expr.symbolDesc",
            [this.typing().show(t)],
            e.args[0]!.start,
            e.args[0]!.end,
          );
      }
    }
    this.ctx.tables().symbolCalls.addId(e.id);
    return { type: "symbol", what: "'Symbol'" };
  }

  // `Object.is(a, b)`: the `===` Fish's values already have, but with floats compared as SameValue
  // does, NaN equal to NaN and -0 apart from 0. JavaScript's compares objects by identity, which
  // Fish values don't have, so they are refused rather than compared by value.
  /** @throws {CompileError} */
  private objectIs(
    this: Mut<this>,
    e: Ref<Call>,
  ): { type: Type; what: string } {
    if (e.args.length !== 2)
      throw catalogued(
        "E0504",
        "expr.takesArgs",
        ["Object.is", "2"],
        e.start,
        e.end,
      );
    this.refuseSpread(e.args);
    const compared: Expr = {
      id: 0,
      kind: "binary",
      op: "===",
      left: cloneExpr(e.args[0]!),
      right: cloneExpr(e.args[1]!),
      start: e.start,
      end: e.end,
    };
    const equality = this.ctx.tables().rewrites.replace(e, compared);
    this.ctx.tables().sameValues.addId(equality.id);
    const type = this.ctx.value(equality);
    if (equality.kind === "binary") {
      this.identityless(equality.left);
      this.identityless(equality.right);
    }
    return { type, what: "'Object.is'" };
  }

  // `Object.freeze(x)`: returns x unchanged at runtime, typed deeply read-only so any later
  // write is refused while compiling.
  /** @throws {CompileError} */
  private objectFreeze(
    this: Mut<this>,
    e: Ref<Call>,
  ): { type: Type; what: string } {
    if (e.args.length !== 1 || e.args[0]!.kind === "spread")
      throw catalogued(
        "E0504",
        "expr.oneArg",
        ["Object.freeze"],
        e.start,
        e.end,
      );
    const made = this.ctx.tables().rewrites.replace(e, cloneExpr(e.args[0]!));
    const wanted = this.ctx.exprsState.wanted.get(e);
    if (wanted !== undefined) this.ctx.exprsState.wanted.setId(made.id, wanted);
    const given = this.ctx.value(made);
    const frozen = this.ctx.tables().typing.deepReadonly(given);
    if (frozen !== given)
      this.ctx.coerceAs(made, given, frozen, "expr.typeNotAssignable", []);
    return { type: frozen, what: "'Object.freeze'" };
  }

  // `Object.isFrozen(x)`: statically answered from x's type while compiling.
  /** @throws {CompileError} */
  private objectIsFrozen(
    this: Mut<this>,
    e: Ref<Call>,
  ): { type: Type; what: string } {
    if (e.args.length !== 1 || e.args[0]!.kind === "spread")
      throw catalogued(
        "E0504",
        "expr.oneArg",
        ["Object.isFrozen"],
        e.start,
        e.end,
      );
    const arg: Ref<Expr> = e.args[0]!;
    const given = this.ctx.read(arg);
    lookedAt(this.ctx, arg, given);
    const frozen = this.ctx.tables().typing.isFrozenType(given);
    const made = this.ctx.tables().rewrites.replace(e, {
      id: 0,
      kind: "bool",
      value: frozen,
      start: e.start,
      end: e.end,
    });
    return { type: this.ctx.value(made), what: "'Object.isFrozen'" };
  }

  // `Object.hasOwn(o, key)` is `key in o`: a dictionary's `has`, or, on an object or a class
  // instance, the key known while compiling, an optional field having it when it holds a value.
  // Unlike `in`, a class's methods and accessors aren't its own.
  /** @throws {CompileError} */
  private objectHasOwn(
    this: Mut<this>,
    e: Ref<Call>,
  ): { type: Type; what: string } {
    if (e.args.length !== 2)
      throw catalogued("E0504", "expr.objectHasOwnArgs", [], e.start, e.end);
    this.refuseSpread(e.args);
    const test: Expr = {
      id: 0,
      kind: "binary",
      op: "in",
      left: cloneExpr(e.args[1]!),
      right: cloneExpr(e.args[0]!),
      start: e.start,
      end: e.end,
    };
    const made = this.ctx.tables().rewrites.replace(e, test);
    this.ctx.tables().ownKeyTests.addId(made.id);
    return { type: this.ctx.value(made), what: "'Object.hasOwn'" };
  }

  // Whether a call is `Object.assign(...)` with the global `Object` meant.
  objectAssignCall(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind !== "call") return false;
    const callee: Ref<Expr> = e.callee;
    if (callee.kind !== "member" || callee.name !== "assign") return false;
    const object: Ref<Expr> = callee.object;
    if (object.kind !== "ident" || object.name !== "Object") return false;
    return (
      this.ctx.lookup("Object", undefined) === undefined &&
      !this.ctx.classes().has("Object") &&
      !this.ctx.byName().has("Object") &&
      !this.ctx.byName().has("const Object") &&
      !this.ctx.enums().has("Object")
    );
  }

  // `Object.assign(target, ...sources)` as a statement: a block of one destructuring assignment
  // per source, as `({ a: target.a, b: target.b } = source)`, so each source is read once and its
  // fields written in order. The target keeps its shape: a field it lacks, or a value wider than
  // its field holds, is refused, since building an object up is what a spread does.
  /** @throws {CompileError} */
  objectAssign(this: Mut<this>, e: Ref<Call>): Stmt {
    const callee: Ref<Expr> = e.callee;
    if (e.optional || (callee.kind === "member" && callee.optional))
      throw catalogued(
        "E0505",
        "expr.staticAlwaysThere",
        ["Object", "assign"],
        e.start,
        e.end,
      );
    if (e.typeArgs.length > 0)
      throw catalogued(
        "E0106",
        "expr.noTypeArgs",
        ["Object.assign"],
        e.start,
        e.end,
      );
    if (e.args.length < 2)
      throw catalogued("E0504", "expr.objectAssignArgs", [], e.start, e.end);
    this.refuseSpread(e.args);
    const target: Ref<Expr> = e.args[0]!;
    const into = this.assignTarget(target);
    let body: Stmt[] = [];
    for (let i: usize = 1; i < e.args.length; i++) {
      const source: Ref<Expr> = e.args[i]!;
      const at = { start: source.start, end: source.end };
      const value =
        source.kind === "object"
          ? this.assignLiteral(source)
          : cloneExpr(source);
      let props: PatternProp[] = [];
      const plain = target.kind === "this" && source.kind === "object";
      const keys = this.assignedKeys(source);
      for (const key of keys.names) {
        const f = into.fields.find((x) => x.name === key);
        if (f === undefined)
          throw catalogued(
            "E0502",
            "expr.objectAssignAdds",
            [
              key,
              this.typing().show(into.type),
              didYouMean(
                key,
                into.fields.map((x) => x.name),
              ),
            ],
            source.start,
            source.end,
          );
        const from = keys.given.find((x) => x.name === key);
        if (
          from !== undefined &&
          !this.ctx.tables().typing.fits(from.type, f.type)
        )
          throw catalogued(
            "E0101",
            "expr.objectAssignWidens",
            [key, this.typing().show(from.type), this.typing().show(f.type)],
            source.start,
            source.end,
          );
        if (plain) continue;
        const write: Expr = {
          id: nextId(this.ctx.tables().ids),
          kind: "member",
          object: this.spannedCopy(target),
          name: key,
          optional: false,
          start: target.start,
          end: target.end,
        };
        const place: Pattern = {
          id: nextId(this.ctx.tables().ids),
          kind: "expr",
          expr: write,
          ...at,
        };
        props.push({
          id: nextId(this.ctx.tables().ids),
          key,
          value: place,
          ...at,
        });
      }
      // A literal's parts are each read once, in order, so on `this` they are written as
      // assignments, which a constructor counts as setting its fields.
      if (plain && value.kind === "object") {
        for (const part of value.props) {
          if (part.kind !== "property" || typeof part.key !== "string")
            continue;
          const write: Expr = {
            id: nextId(this.ctx.tables().ids),
            kind: "member",
            object: this.spannedCopy(target),
            name: part.key,
            optional: false,
            start: target.start,
            end: target.end,
          };
          const set: Expr = {
            id: nextId(this.ctx.tables().ids),
            kind: "assign",
            op: "=",
            target: write,
            value: cloneExpr(part.value),
            start: part.start,
            end: part.end,
          };
          body.push({
            id: nextId(this.ctx.tables().ids),
            kind: "expr",
            expr: set,
            start: part.start,
            end: part.end,
          });
        }
        continue;
      }
      const pattern: Pattern = {
        id: nextId(this.ctx.tables().ids),
        kind: "object",
        props,
        rest: undefined,
        ...at,
      };
      const assigned: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "destructure",
        pattern,
        value,
        ...at,
      };
      body.push({
        id: nextId(this.ctx.tables().ids),
        kind: "expr",
        expr: assigned,
        ...at,
      });
    }
    return { id: 0, kind: "block", body, start: e.start, end: e.end };
  }

  // The type `Object.assign` writes into and its fields. `this` in a constructor is typed as its
  // class without being read, since its fields may not all be assigned yet.
  /** @throws {CompileError} */
  private assignTarget(
    this: Mut<this>,
    target: Ref<Expr>,
  ): { type: Type; fields: Field[] } {
    if (!namedPlace(target))
      throw catalogued(
        "E0504",
        "expr.objectAssignTarget",
        [],
        target.start,
        target.end,
      );
    let t: Type;
    if (target.kind === "this" && this.ctx.st.self !== undefined)
      t = this.ctx.st.self!.type;
    else {
      const probe = this.spannedCopy(target);
      const read = this.ctx.read(probe);
      t = this.ctx.tables().typing.unfolded(read);
      if (!this.rooted(probe))
        throw catalogued(
          "E0504",
          "expr.objectAssignTarget",
          [],
          target.start,
          target.end,
        );
    }
    if (isRefType(this.typing(), t)) t = this.typing().rec(t).to;
    return {
      type: t,
      fields: this.assignFields(
        t,
        { start: target.start, end: target.end },
        false,
      ),
    };
  }

  // The fields of an object type or a class instance, only the public ones when `open`.
  /** @throws {CompileError} */
  private assignFields(
    this: Mut<this>,
    t: Type,
    at: Ref<Span>,
    open: boolean,
  ): Field[] {
    const r = recOf(this.typing(), t);
    const shape: Type =
      r?.kind === "param" &&
      r.bound !== undefined &&
      kindOf(this.typing(), r.bound) === "object"
        ? r.bound
        : t;
    const sr = recOf(this.typing(), shape);
    if (
      sr === undefined ||
      !(
        (sr.kind === "object" && !this.typing().isTuple(shape)) ||
        sr.kind === "class"
      )
    )
      throw catalogued(
        "E0504",
        "expr.objectAssignFields",
        [this.typing().show(t)],
        at.start,
        at.end,
      );
    let all: Field[] = [];
    if (sr.kind === "class") all = this.typing().allFields(shape as ClassType);
    else if (sr.kind === "object")
      for (const f of sr.fields) all.push({ ...f });
    let fields: Field[] = [];
    for (const f of all)
      if (!open || (f.access ?? "public") === "public") fields.push({ ...f });
    return fields;
  }

  // A literal source with each shorthand written out, so the destructuring takes it part by part,
  // each part typed as the field it goes to.
  /** @throws {CompileError} */
  private assignLiteral(
    this: Mut<this>,
    source: Ref<Extract<Expr, { kind: "object" }>>,
  ): Expr {
    let props: ObjectProp[] = [];
    for (const p of source.props) {
      if (p.kind === "property" && typeof p.key === "string")
        props.push({
          id: nextId(this.ctx.tables().ids),
          kind: "property",
          key: p.key,
          value: cloneExpr(p.value),
          start: p.start,
          end: p.end,
        });
      else if (p.kind === "shorthand" && p.default === undefined)
        props.push({
          id: nextId(this.ctx.tables().ids),
          kind: "property",
          key: p.name,
          value: {
            id: nextId(this.ctx.tables().ids),
            kind: "ident",
            name: p.name,
            start: p.start,
            end: p.end,
          },
          start: p.start,
          end: p.end,
        });
      else
        throw catalogued(
          "E0504",
          "expr.objectAssignLiteral",
          [],
          p.start,
          p.end,
        );
    }
    return {
      id: nextId(this.ctx.tables().ids),
      kind: "object",
      props,
      start: source.start,
      end: source.end,
    };
  }

  // The names a source gives `Object.assign`, each once, in order: a literal's as written, typed
  // as the fields they go to, or the public fields of a source's type, given with their types.
  /** @throws {CompileError} */
  private assignedKeys(
    this: Mut<this>,
    source: Ref<Expr>,
  ): { names: string[]; given: Field[] } {
    let keys: string[] = [];
    let given: Field[] = [];
    if (source.kind === "object") {
      for (const p of source.props) {
        const key =
          p.kind === "property" && typeof p.key === "string"
            ? p.key
            : p.kind === "shorthand"
              ? p.name
              : "";
        if (!keys.includes(key)) keys.push(key);
      }
    } else {
      const probe = this.spannedCopy(source);
      const read = this.ctx.value(probe);
      let t = this.ctx.tables().typing.unfolded(read);
      if (isRefType(this.typing(), t)) t = this.typing().rec(t).to;
      given = this.assignFields(
        t,
        { start: source.start, end: source.end },
        true,
      );
      for (const f of given) keys.push(f.name);
    }
    return { names: keys, given };
  }

  /** @throws {CompileError} */
  private identityless(this: Mut<this>, side: Ref<Expr>): void {
    const t = this.ctx
      .tables()
      .typing.lower(this.ctx.held().types.get(side) ?? "null");
    const kind = kindOf(this.typing(), t);
    if (
      kind === "object" ||
      kind === "class" ||
      kind === "array" ||
      kind === "fixed" ||
      kind === "recursive" ||
      kind === "variant"
    ) {
      throw catalogued(
        "E0504",
        "expr.objectIsIdentity",
        [this.typing().show(t)],
        side.start,
        side.end,
      );
    }
  }

  /** @throws {CompileError} */
  private objectStaticOf(
    this: Mut<this>,
    e: Ref<Call>,
    name: string,
    o: Ref<Expr>,
  ): { type: Type; what: string } {
    const probe = this.spannedCopy(o);
    const probed = this.ctx.value(probe);
    if (this.expecting().dictOf(probed) !== undefined) {
      const call = this.receivers().dictCall(e, o, name, []);
      return this.receivers().callMade(call);
    }
    const which: "keys" | "values" | "entries" =
      name === "keys" ? "keys" : name === "values" ? "values" : "entries";
    const fields = this.objectRead(which, o).fields;
    const forIn = which === "keys" && this.ctx.tables().forInKeys.has(e);
    let targetKeyArray: ArrayType | undefined = undefined;
    if (which === "keys") {
      if (forIn && fields.length > 0) {
        let keyTypes: Type[] = [];
        for (const f of fields)
          keyTypes.push(this.ctx.tables().typing.literalType(f.name));
        const keyUnion = this.ctx.tables().typing.unionType(keyTypes);
        targetKeyArray = this.ctx.tables().typing.arrayType(keyUnion);
      } else {
        const wanted = this.ctx.exprsState.wanted.get(e);
        const wr =
          wanted !== undefined ? recOf(this.typing(), wanted) : undefined;
        if (wr?.kind === "array") {
          let allFit = true;
          for (const f of fields) {
            const lit = this.ctx.tables().typing.literalType(f.name);
            if (!this.ctx.tables().typing.fits(lit, wr.element)) {
              allFit = false;
              break;
            }
          }
          if (allFit) targetKeyArray = wanted as ArrayType;
        }
      }
    }
    const at = { start: e.start, end: e.end };
    let elements: Elements = [];
    let spreadConditionals: Expr[] = [];
    for (const f of fields) {
      let item: Expr;
      if (name === "keys") item = this.fieldKey(f, at);
      else if (name === "values") item = this.fieldRead(o, f, at);
      else {
        const id = nextId(this.ctx.tables().ids);
        const key = this.fieldKey(f, at);
        const value = this.fieldRead(o, f, at);
        item = { id, kind: "array", elements: [key, value], ...at };
      }
      if (
        f.optional !== undefined &&
        f.optional !== "undefined" &&
        !this.typing().holdsMut(f.type)
      ) {
        const cond: Expr = {
          id: nextId(this.ctx.tables().ids),
          kind: "binary",
          op: "!==",
          left: {
            id: nextId(this.ctx.tables().ids),
            kind: "member",
            object: this.spannedCopy(o),
            name: f.name,
            optional: false,
            ...at,
          },
          right: { id: nextId(this.ctx.tables().ids), kind: "null", ...at },
          ...at,
        };
        const chosen: Expr = {
          id: nextId(this.ctx.tables().ids),
          kind: "conditional",
          cond,
          then: {
            id: nextId(this.ctx.tables().ids),
            kind: "array",
            elements: [item],
            ...at,
          },
          else: {
            id: nextId(this.ctx.tables().ids),
            kind: "array",
            elements: [],
            ...at,
          },
          ...at,
        };
        if (targetKeyArray !== undefined)
          spreadConditionals.push(cloneExpr(chosen));
        elements.push({
          id: nextId(this.ctx.tables().ids),
          kind: "spread",
          value: chosen,
          ...at,
        });
      } else {
        elements.push(item);
      }
    }
    const array = this.ctx
      .tables()
      .rewrites.replace(e, { id: 0, kind: "array", elements, ...at });
    this.ctx.tables().objectReads.setId(array.id, {
      name: which,
      object: cloneExpr(o),
      forIn,
    });
    if (targetKeyArray !== undefined) {
      this.ctx.expect(array, targetKeyArray);
      for (const sc of spreadConditionals) this.ctx.expect(sc, targetKeyArray);
    }
    return { type: this.ctx.value(array), what: `'Object.${name}'` };
  }

  // A copy of `e` with fresh ids, standing where `e` is.
  private spannedCopy(this: Mut<this>, e: Ref<Expr>): Expr {
    const copy = renumbered(cloneExpr(e), this.ctx.tables().ids);
    return spanned(copy, e);
  }

  // A field's name, as `Object.keys` gives it.
  private fieldKey(this: Mut<this>, f: Ref<Field>, at: Ref<Span>): Expr {
    return {
      id: nextId(this.ctx.tables().ids),
      kind: "string",
      value: f.name,
      start: at.start,
      end: at.end,
    };
  }

  // A field of o read again, cloned unless it copies, as `Object.values` gives it.
  private fieldRead(
    this: Mut<this>,
    o: Ref<Expr>,
    f: Ref<Field>,
    at: Ref<Span>,
  ): Expr {
    const id = nextId(this.ctx.tables().ids);
    const object = this.spannedCopy(o);
    const member: Expr = {
      id,
      kind: "member",
      object,
      name: f.name,
      optional: false,
      start: at.start,
      end: at.end,
    };
    if (this.typing().isCopy(f.type)) return member;
    return {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee: {
        id: nextId(this.ctx.tables().ids),
        kind: "member",
        object: member,
        name: "clone",
        optional: false,
        start: at.start,
        end: at.end,
      },
      args: [],
      typeArgs: [],
      optional: false,
      start: at.start,
      end: at.end,
    };
  }

  // The fields `Object.keys`, `values` or `entries` reads from o, and the array it gives. An
  // instance gives its public fields, bases' first, in declaration order; an object type has only
  // its sorted order, which printing and JSON use too. Values are typed as the union of the fields'.
  /** @throws {CompileError} */
  objectRead(
    this: Mut<this>,
    name: "keys" | "values" | "entries",
    o: Ref<Expr>,
  ): { fields: Field[]; type: ArrayType } {
    // The object is read once per field, so it has to be a place reading it again gives.
    if (!namedPlace(o))
      throw catalogued("E0504", "expr.objectReadPlace", [name], o.start, o.end);
    const probe = this.spannedCopy(o);
    const read = this.ctx.read(probe);
    const t = this.ctx.tables().typing.unfolded(read);
    if (!this.rooted(probe))
      throw catalogued("E0504", "expr.objectReadPlace", [name], o.start, o.end);
    const r = recOf(this.typing(), t);
    if (r?.kind === "map")
      throw catalogued(
        "E0504",
        r.set ? "expr.objectReadSet" : "expr.objectReadMap",
        [name],
        o.start,
        o.end,
      );
    // A parameter typed with an object type gives that type's fields, as TypeScript types them.
    const shape: Type =
      r?.kind === "param" &&
      r.bound !== undefined &&
      kindOf(this.typing(), r.bound) === "object"
        ? r.bound
        : t;
    const sr = recOf(this.typing(), shape);
    if (
      sr === undefined ||
      !(
        (sr.kind === "object" && !this.typing().isTuple(shape)) ||
        sr.kind === "class"
      )
    )
      throw catalogued(
        "E0504",
        "expr.objectReadFields",
        [
          name,
          this.typing().show(t),
          declareAs(this.ctx.tables().typing, t, o),
        ],
        o.start,
        o.end,
      );
    let all: Field[] = [];
    if (sr.kind === "class") all = this.typing().allFields(shape as ClassType);
    else if (sr.kind === "object")
      for (const f of sr.fields) all.push({ ...f });
    let fields: Field[] = [];
    for (const f of all)
      if ((f.access ?? "public") === "public") fields.push({ ...f });
    if (name !== "keys" && fields.length === 0)
      throw catalogued(
        "E0504",
        "expr.objectReadEmpty",
        [this.typing().show(t), name],
        o.start,
        o.end,
      );
    let widened: Type[] = [];
    for (const f of fields) widened.push(this.typing().widenLet(f.type));
    const held = this.ctx.tables().typing.unionType(widened);
    const element =
      name === "keys"
        ? "string"
        : name === "values"
          ? held
          : this.ctx.tables().typing.tupleType(["string", held]);
    return { fields, type: this.ctx.tables().typing.arrayType(element) };
  }

  // An HTML element's attributes once a spread is among them, as the JSX parser hands them over:
  // names and values in order, and spreads. Each name is one `__htmlAttr` call where it was first
  // written, with the value written last, as React's props object holds them; a value written over
  // is checked and never run.
  /** @throws {CompileError} */
  htmlAttrs(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    let names: string[] = [];
    let values: Expr[] = [];
    let i: usize = 0;
    while (i < e.args.length) {
      const a: Ref<Expr> = e.args[i]!;
      if (a.kind === "spread") {
        const object: Ref<Expr> = a.value;
        for (const f of this.spreadFields(object)) {
          names.push(f.name);
          values.push({
            id: nextId(this.ctx.tables().ids),
            kind: "member",
            object: this.spannedCopy(object),
            name: f.name,
            optional: false,
            start: a.start,
            end: a.end,
          });
        }
        i += 1;
        continue;
      }
      names.push(a.kind === "string" ? a.value : "");
      values.push(cloneExpr(e.args[i + 1]!));
      i += 2;
    }
    let calls: Expr[] = [];
    for (let k: usize = 0; k < names.length; k++) {
      const last = names.lastIndexOf(names[k]!) as usize;
      if (last !== k) {
        const over = this.spannedCopy(values[k]!);
        this.ctx.value(over);
      }
      if ((names.indexOf(names[k]!) as usize) !== k) continue;
      const value: Ref<Expr> = values[last]!;
      const named: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "string",
        value: names[k]!,
        start: value.start,
        end: value.end,
      };
      const callee: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: "__htmlAttr",
        start: value.start,
        end: value.end,
      };
      const call: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "call",
        callee,
        typeArgs: [],
        args: [named, cloneExpr(value)],
        optional: false,
        start: value.start,
        end: value.end,
      };
      calls.push(call);
    }
    let out: Expr =
      calls.length === 0
        ? { id: 0, kind: "string", value: "", start: e.start, end: e.end }
        : calls.pop()!;
    while (calls.length > 0) {
      const left: Expr = calls.pop()!;
      const right: Expr = out;
      out = {
        id: nextId(this.ctx.tables().ids),
        kind: "binary",
        op: "+",
        left,
        right,
        start: e.start,
        end: e.end,
      };
    }
    const made = this.ctx.tables().rewrites.replace(e, out);
    return { type: this.ctx.value(made), what: "the element's attributes" };
  }

  // A link the JSX parser marked, `__htmlRoute(path, method, complete, ...names, null, ...hidden)`:
  // recorded once, for the routes to be checked against once every body is, and replaced by its path.
  /** @throws {CompileError} */
  htmlRoute(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    const value: Ref<Expr> = e.args[0]!;
    if (!this.ctx.view().links.has(e.id)) {
      let path = "";
      if (value.kind === "string") path = value.value;
      else if (value.kind === "template") path = value.quasis.join("\0");
      const method: Ref<Expr> = e.args[1]!;
      const complete: Ref<Expr> = e.args[2]!;
      this.ctx.tables().links.set(e.id, {
        path,
        method: method.kind === "string" ? method.value : "",
        complete: complete.kind === "bool" && complete.value,
        names: linkFields(e.args, false),
        hidden: linkFields(e.args, true),
        start: value.start,
        end: value.end,
      });
    }
    const made = this.ctx.tables().rewrites.replace(e, cloneExpr(value));
    return { type: this.ctx.value(made), what: "the link's path" };
  }

  // The public fields a spread on an HTML element writes as attributes, each a string, a number, a
  // boolean or null (an optional field holds null when it is left out).
  /** @throws {CompileError} */
  private spreadFields(this: Mut<this>, o: Ref<Expr>): Field[] {
    // The object is read once per field, so it has to be a place reading it again gives.
    if (!namedPlace(o))
      throw catalogued(
        "E0504",
        "expr.spreadAttributesPlace",
        [],
        o.start,
        o.end,
      );
    const probe = this.spannedCopy(o);
    const read = this.ctx.read(probe);
    const t = this.ctx.tables().typing.unfolded(read);
    if (!this.rooted(probe))
      throw catalogued(
        "E0504",
        "expr.spreadAttributesPlace",
        [],
        o.start,
        o.end,
      );
    const r = recOf(this.typing(), t);
    const shape: Type =
      r?.kind === "param" &&
      r.bound !== undefined &&
      kindOf(this.typing(), r.bound) === "object"
        ? r.bound
        : t;
    const sr = recOf(this.typing(), shape);
    if (
      sr === undefined ||
      !(
        (sr.kind === "object" && !this.typing().isTuple(shape)) ||
        sr.kind === "class"
      )
    )
      throw catalogued(
        "E0504",
        "expr.spreadAttributesFields",
        [this.typing().show(t)],
        o.start,
        o.end,
      );
    let all: Field[] = [];
    if (sr.kind === "class") all = this.typing().allFields(shape as ClassType);
    else if (sr.kind === "object")
      for (const f of sr.fields) all.push({ ...f });
    const allowed = this.ctx
      .tables()
      .typing.unionType([
        "string",
        "i8",
        "i16",
        "i32",
        "i64",
        "isize",
        "u8",
        "u16",
        "u32",
        "u64",
        "usize",
        "f32",
        "f64",
        "boolean",
        "null",
      ]);
    let fields: Field[] = [];
    for (const f of all) {
      if ((f.access ?? "public") !== "public") continue;
      if (!this.ctx.tables().typing.fits(f.type, allowed))
        throw catalogued(
          "E0101",
          "expr.spreadAttributeType",
          [f.name, this.typing().show(t), this.typing().show(f.type)],
          o.start,
          o.end,
        );
      fields.push({ ...f });
    }
    return fields;
  }

  // `n` as the `i64` an array's length is made from, checked to be an i64 or a usize, and with
  // `panics` a negative one ending the program at n.
  arrayLength(this: Mut<this>, n: Ref<Expr>, panics: boolean): Expr {
    const checked: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee: {
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: "fill length",
        start: n.start,
        end: n.end,
      },
      args: [cloneExpr(n)],
      typeArgs: [],
      optional: false,
      start: n.start,
      end: n.end,
    };
    if (panics) this.ctx.tables().lengthChecks.addId(checked.id);
    return checked;
  }

  // The element type of a spread, `...x`. An array spreads its elements, cloned unless it was made
  // for the spread; a string, a generator, a Map or a Set is first made into the array
  // `Array.from` would make of it.
  /** @throws {CompileError} */
  spreadElements(
    this: Mut<this>,
    x: Ref<Extract<Expr, { kind: "spread" }>>,
  ): Type {
    return this.spreadFrom(x, x.value);
  }

  /** @throws {CompileError} */
  private spreadFrom(
    this: Mut<this>,
    x: Ref<Extract<Expr, { kind: "spread" }>>,
    source: Ref<Expr>,
  ): Type {
    const t = this.ctx.value(source);
    const held = this.expecting().heldBy(t)!;
    const at = { start: source.start, end: source.end };
    let from: Expr | undefined = undefined;
    if (this.expecting().dictOf(held) !== undefined) throw notIterable(at);
    const inner = this.ctx.embeddedIterated(source, held);
    if (inner !== undefined) {
      const replaced = this.ctx
        .tables()
        .rewrites.replace(x, { ...x, value: inner });
      if (replaced.kind === "spread") return this.spreadElements(replaced);
    }
    if (this.typing().iterableElement(held) !== undefined) {
      const callee: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: isRefType(this.typing(), t)
          ? "array from iterable ref"
          : "array from iterable",
        ...at,
      };
      from = this.callOf(callee, [cloneExpr(source)], at);
    } else if (stringLike(this.ctx.tables().typing, held)) {
      const callee: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: "array chars",
        ...at,
      };
      from = this.callOf(callee, [cloneExpr(source)], at);
    } else if (this.typing().yieldsOf(held) !== undefined) {
      const callee: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: "array collect",
        ...at,
      };
      from = this.callOf(callee, [cloneExpr(source)], at);
    }
    // Asked twice, as the ids each asking makes are kept in step with the code before.
    else if (this.ctx.iteratorCall(source, held) !== undefined) {
      const callee: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: "array collect",
        ...at,
      };
      const iterated = this.ctx.iteratorCall(source, held)!;
      from = this.callOf(callee, [iterated], at);
    } else if (kindOf(this.typing(), held) === "map") {
      const callee: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "member",
        object: cloneExpr(source),
        name: this.typing().rec(held as MapType).set ? "values" : "entries",
        optional: false,
        ...at,
      };
      from = this.callOf(callee, [], at);
    } else if (!isArray(this.typing(), held))
      throw catalogued(
        "E0119",
        "expr.spreadSource",
        [this.typing().show(t)],
        source.start,
        source.end,
      );
    if (from !== undefined) {
      this.ctx.exprsState.once.add(source.id);
      const replaced = this.ctx
        .tables()
        .rewrites.replace(x, { ...x, value: from });
      if (replaced.kind === "spread") {
        const array = this.ctx.value(replaced.value);
        return this.spreadTyped(replaced, array);
      }
    }
    return this.spreadTyped(x, t);
  }

  // The element type of a spread of an array, or of a reference to one, of type `array`.
  /** @throws {CompileError} */
  private spreadTyped(
    this: Mut<this>,
    x: Ref<Extract<Expr, { kind: "spread" }>>,
    array: Type,
  ): Type {
    const held = isRefType(this.typing(), array)
      ? this.typing().rec(array).to
      : array;
    if (soaElementClass(this.typing(), held) !== undefined)
      throw catalogued(
        "E0801",
        "expr.soaSpreadUnsupported",
        [this.typing().show(held)],
        x.start,
        x.end,
      );
    const lowered = this.ctx.tables().typing.lowerKeepingBrands(held);
    if (isRefType(this.typing(), array))
      this.ctx.coercions().set(x.value, lowered);
    // Arrays differing only in their elements' brands, as `string[] | Id[]`, lower to one array but
    // are still a union with the brands kept: its elements are any of theirs.
    const r = this.typing().rec(lowered as ArrayType | UnionType);
    const element =
      r.kind === "array"
        ? r.element
        : this.ctx
            .tables()
            .typing.unionType(
              r.members.map((m) => this.typing().rec(m as ArrayType).element),
            );
    this.collects(x.value, element, x.value);
    this.receivers().clonable(
      element,
      { start: x.start, end: x.end },
      "a spread",
    );
    // Codegen converts each element from this type.
    this.ctx.types().set(x, element);
    return element;
  }

  // A call of `callee`, made after it so their ids come in that order.
  private callOf(
    this: Mut<this>,
    callee: Expr,
    args: Expr[],
    at: Ref<Span>,
  ): Expr {
    return {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee,
      args,
      typeArgs: [],
      optional: false,
      start: at.start,
      end: at.end,
    };
  }

  // A call's arguments after the fixed parameters fill its rest parameter, as one array literal,
  // where a spread argument spreads as in any literal. Packed once, as a generic body is
  // checked again for each instance.
  /** @throws {CompileError} */
  packRest(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" | "new" }>>,
    list: Ref<Expr[]>,
    params: Ref<Param[]>,
  ): Expr | undefined {
    return this.expecting().packRestAfter(e, list, params.length - 1);
  }

  // `f(...t)` over a tuple named by a variable passes its elements, as `f(t[0], t[1])` would,
  // a rest tuple's array spreading after them. Each element reads the variable again, so a
  // tuple made for the call has to be named first.
  /** @throws {CompileError} */
  spreadTuples(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" | "new" }>>,
  ): Expr | undefined {
    if (e.kind === "call") return this.spreadTuplesIn(e, e.args);
    if (e.args === undefined) return undefined;
    return this.spreadTuplesIn(e, e.args);
  }

  /** @throws {CompileError} */
  private spreadTuplesIn(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" | "new" }>>,
    args: Ref<Expr[]>,
  ): Expr | undefined {
    const parts = this.tupleSpreadParts(args);
    if (parts === undefined) return undefined;
    return this.ctx.tables().rewrites.replace({ id: e.id }, withArgs(e, parts));
  }

  // A list of arguments or elements with each spread of a tuple named by a variable replaced by
  // the tuple's elements, or undefined when no spread reads a tuple.
  /** @throws {CompileError} */
  tupleSpreadParts(this: Mut<this>, list: Ref<Expr[]>): Expr[] | undefined {
    let tuples: (ObjectType | undefined)[] = [];
    let any = false;
    for (const a of list) {
      const t = a.kind === "spread" ? this.spreadTuple(a.value) : undefined;
      if (t !== undefined) any = true;
      tuples.push(t);
    }
    if (!any) return undefined;
    let parts: Expr[] = [];
    for (let i: usize = 0; i < list.length; i++)
      this.spreadParts(list[i]!, tuples[i], parts);
    return parts;
  }

  // An argument as `spreadTuples` passes it: itself, or a tuple's elements read from its variable.
  private spreadParts(
    this: Mut<this>,
    a: Ref<Expr>,
    t: ObjectType | undefined,
    parts: Mut<Expr[]>,
  ): void {
    if (t === undefined || a.kind !== "spread") {
      parts.push(cloneExpr(a));
      return;
    }
    const now = this.ctx.tables().rewrites.rewritten(a.value);
    const source = now !== undefined ? now : cloneExpr(a.value);
    const at = { start: a.start, end: a.end };
    const count = this.typing().elementsOf(t).length;
    for (let n: usize = 0; n < count; n++)
      parts.push(this.expecting().tupleElement(source, `${n}`, at));
    if (this.typing().rec(t).rest !== undefined) {
      const id = nextId(this.ctx.tables().ids);
      parts.push({
        id,
        kind: "spread",
        value: this.expecting().tupleElement(source, "...", at),
        start: at.start,
        end: at.end,
      });
    }
    const tail = this.typing().tailOf(t).length;
    for (let k: usize = tail; k > 0; k--)
      parts.push(this.expecting().tupleElement(source, `-${k}`, at));
  }

  // The tuple a spread argument's variable holds, if it holds one.
  /** @throws {CompileError} */
  private spreadTuple(
    this: Mut<this>,
    given: Ref<Expr>,
  ): ObjectType | undefined {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined
      ? this.spreadTupleNow(now)
      : this.spreadTupleNow(given);
  }

  /** @throws {CompileError} */
  private spreadTupleNow(
    this: Mut<this>,
    source: Ref<Expr>,
  ): ObjectType | undefined {
    if (source.kind !== "ident") return undefined;
    const t = this.ctx.value(source);
    this.ctx.exprsState.once.add(source.id);
    const held = this.expecting().heldBy(t)!;
    const r = recOf(this.typing(), held);
    if (
      r?.kind === "param" &&
      (r.concrete === undefined || r.within === true)
    ) {
      throw catalogued(
        "E0114",
        "typefns.typeParamNotYet",
        ["tuple spread", r.name],
        source.start,
        source.end,
      );
    }
    return this.typing().isTuple(held) &&
      this.typing().rec(held as ObjectType).match !== true
      ? (held as ObjectType)
      : undefined;
  }

  /** @throws {CompileError} */
  refuseSpread(this: Mut<this>, list: Ref<Expr[]>) {
    this.expecting().refuseSpread(list);
  }

  // `concat` gives an array of what this one holds, so what would lose fields as an element is refused
  // unless the result is declared as that array.
  /** @throws {CompileError} */
  private keepsFields(
    this: Mut<this>,
    e: Ref<Call>,
    a: Ref<Expr>,
    given: Type,
    array: ArrayType,
  ): void {
    if (this.ctx.exprsState.wanted.get(e) !== undefined) return;
    const element = this.typing().rec(array).element;
    const parts: Type[] = isArray(this.typing(), given)
      ? [this.typing().rec(given).element]
      : this.typing().isTuple(given)
        ? this.typing().elementsOf(given as ObjectType)
        : [given];
    for (const part of parts)
      if (this.ctx.tables().typing.sheds(part, element))
        throw catalogued(
          "E0504",
          "expr.concatLosesFields",
          [this.typing().show(part), this.typing().show(element)],
          a.start,
          a.end,
        );
  }

  /** @throws {CompileError} */
  private concatPart(this: Mut<this>, a: Ref<Expr>, t: Type, array: ArrayType) {
    const given = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
    // A literal, `[]` and `[2]` among them, takes the element type as an annotated one does.
    if (
      !(a.kind === "array" && this.literalArray(a, t, array)) &&
      !this.ctx.tables().typing.fits(given, array)
    )
      throw catalogued(
        "E0504",
        "expr.concatElement",
        [
          this.typing().show(this.typing().rec(array).element),
          this.typing().show(t),
        ],
        a.start,
        a.end,
      );
    const lent = this.ctx.tables().typing.refType(array, false);
    this.ctx.coercions().set(a, lent);
  }

  // A single value `concat` adds, fresh: a variable or a field is cloned, as JavaScript leaves it
  // where it was.
  private single(this: Mut<this>, a: Ref<Expr>, array: ArrayType): Expr {
    const value = renumbered(cloneExpr(a), this.ctx.tables().ids);
    if (
      this.typing().isCopy(this.typing().rec(array).element) ||
      (a.kind !== "ident" && a.kind !== "member" && a.kind !== "index")
    )
      return value;
    const at = { start: a.start, end: a.end };
    return {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee: {
        id: nextId(this.ctx.tables().ids),
        kind: "member",
        object: value,
        name: "clone",
        optional: false,
        ...at,
      },
      args: [],
      typeArgs: [],
      optional: false,
      ...at,
    };
  }

  // `includes` and `indexOf` compare elements by value, as `===` does; `join` writes each as
  // `String(x)` would; `slice` gives clones of a range, its positions as JavaScript reads them.
  /** @throws {CompileError} */
  readingCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    array: ArrayType,
  ): { type: Type; what: string } {
    const name = callee.name;
    if (name === "concat") {
      // Each array given is read, as this one is, and its elements cloned; a single value is
      // added as JavaScript adds it, written as an array of one.
      for (const a of e.args) {
        this.ctx.expect(a, array);
        const t = this.ctx.value(a);
        const given = this.ctx
          .tables()
          .typing.lower(
            isRefType(this.typing(), t) ? this.typing().rec(t).to : t,
          );
        this.keepsFields(e, a, given, array);
        if (
          a.kind === "spread" ||
          a.kind === "array" ||
          isArray(this.typing(), given) ||
          this.typing().isTuple(given)
        )
          this.concatPart(a, t, array);
        else {
          const value = this.single(a, array);
          const one = this.ctx.tables().rewrites.replaceAt(idOfExpr(a), {
            id: 0,
            kind: "array",
            elements: [value],
            start: a.start,
            end: a.end,
          });
          // The array keeps the value's id, but isn't the call the value was: its element is.
          this.ctx.borrowsFrom().delete(one);
          this.ctx.calls().delete(one);
          this.ctx.expect(one, array);
          const made = this.ctx.value(one);
          this.concatPart(one, made, array);
        }
      }
      return { type: array, what: "'concat'" };
    }
    if (name === "flat") return this.flatCall(e, callee, array);
    const finds =
      name === "includes" || name === "indexOf" || name === "lastIndexOf";
    const most: usize = name === "join" && !finds ? 1 : 2;
    const least: usize = finds ? 1 : 0;
    if (e.args.length < least || e.args.length > most)
      throw catalogued(
        "E0504",
        finds
          ? "expr.searchArgs"
          : name === "join"
            ? "expr.joinArgs"
            : "expr.sliceArgs",
        [name],
        e.start,
        e.end,
      );
    const element = this.typing().rec(array).element;
    if (name === "join") {
      const lowered = this.ctx.tables().typing.lower(element);
      if (!joinable(this.typing(), lowered)) {
        throw catalogued(
          "E0504",
          "expr.joinElement",
          [this.typing().show(element)],
          callee.start,
          callee.end,
        );
      }
      if (e.args.length > 0) this.argument(e.args[0]!, "string");
      return { type: "string", what: "'join'" };
    }
    if (name === "slice") {
      for (const a of e.args) this.argument(a, "i64");
      return { type: array, what: "'slice'" };
    }
    const sought: Ref<Expr> = e.args[0]!;
    this.ctx.expect(sought, element);
    const read = this.ctx.read(sought);
    const t =
      isNumeric(read) &&
      isNumeric(element) &&
      read !== element &&
      this.ctx.takesNumber(sought, element)
        ? element
        : read;
    if (objectsMeet(this.ctx.tables().typing, element, t)) {
      const given = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
      // Elements '===' compares are searched for by it, in std.
      if (
        !this.receivers().linked(callee) &&
        this.ctx.tables().typing.fits(given, element) &&
        this.receivers().unequalPart(element) === undefined
      )
        return this.equalAt(e, callee, element);
      throw catalogued(
        "E0112",
        "expr.compareNeedsEq",
        [name],
        callee.start,
        callee.end,
      );
    }
    // A value that fits the element type, a literal of a sized number too, is one.
    if (
      this.ctx.tables().typing.fits(t, element) ||
      (isNumeric(this.typing().widenLet(t)) &&
        isNumeric(element) &&
        isFloat(this.typing().widenLet(t)) === isFloat(element))
    ) {
      if (e.args.length > 1) this.argument(e.args[1]!, "i64");
      this.ctx.coerceAs(sought, t, element, "expr.argumentNotAssignable", []);
      const gives: Type = name === "includes" ? "boolean" : "i64";
      return { type: gives, what: `'${name}'` };
    }
    if (objectsMeet(this.ctx.tables().typing, element, t))
      throw catalogued(
        "E0112",
        "expr.compareNeedsEq",
        [name],
        callee.start,
        callee.end,
      );
    if (!comparable(this.ctx.tables().typing, element, t))
      throw catalogued(
        "E0112",
        "expr.neverFound",
        [
          name,
          this.typing().show(this.typing().widenLet(t)),
          this.typing().show(element),
        ],
        sought.start,
        sought.end,
      );
    if (e.args.length > 1) this.argument(e.args[1]!, "i64");
    const gives: Type = name === "includes" ? "boolean" : "i64";
    return { type: gives, what: `'${name}'` };
  }

  // `flat(depth)`: the depth, a whole number or `Infinity` as written, decides the result's type,
  // so it must be known while compiling. It flattens as many levels as it names and the arrays
  // hold, and is replaced by that count, which codegen reads.
  /** @throws {CompileError} */
  flatCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    array: ArrayType,
  ): { type: Type; what: string } {
    if (e.args.length > 1)
      throw catalogued(
        "E0504",
        "expr.flatDepth",
        [],
        e.args[1]!.start,
        e.args[1]!.end,
      );
    const given: Ref<Expr> | undefined =
      e.args.length > 0 ? e.args[0]! : undefined;
    let depth: bigint = 1n;
    if (given !== undefined) {
      if (given.kind === "int") depth = given.value;
      else if (
        given.kind === "ident" &&
        given.name === "Infinity" &&
        this.ctx.peek("Infinity") === undefined
      )
        depth = -1n;
      else
        throw catalogued("E0504", "expr.flatDepth", [], given.start, given.end);
    }
    let result = array;
    let levels: bigint = 0n;
    while (depth < 0n || levels < depth) {
      const element = this.typing().rec(result).element;
      // Lowering an array would lose the refinements of what it holds.
      const inner = isArray(this.typing(), element)
        ? element
        : this.ctx.tables().typing.lower(element);
      if (isArray(this.typing(), inner)) {
        result = inner as ArrayType;
        levels += 1n;
        continue;
      }
      // JavaScript flattens only the elements that are arrays, which a union can't tell apart
      // while compiling.
      let mixed = false;
      const members: Type[] =
        typeof inner !== "string" && this.typing().kindOf(inner) === "union"
          ? [...this.typing().rec(inner as UnionType).members]
          : [];
      for (const m of members) {
        const lowered = this.ctx.tables().typing.lower(m);
        if (isArray(this.typing(), lowered)) mixed = true;
      }
      if (levels === 0n || mixed)
        throw catalogued(
          "E0504",
          "expr.flatArrays",
          [this.typing().show(result)],
          callee.start,
          callee.end,
        );
      break;
    }
    this.receivers().clonable(
      this.typing().rec(result).element,
      callee,
      "flat",
    );
    if (given !== undefined) {
      const count = this.ctx.tables().rewrites.replaceAt(given.id, {
        id: given.id,
        kind: "int",
        value: levels,
        start: given.start,
        end: given.end,
      });
      this.argument(count, "i64");
    }
    return { type: result, what: "'flat'" };
  }

  // An argument checked as a `want`, converted to it where it fits.
  /** @throws {CompileError} */
  argument(this: Mut<this>, a: Ref<Expr>, want: Type): void {
    this.ctx.expect(a, want);
    const t = this.ctx.value(a);
    this.ctx.coerceAs(a, t, want, "expr.argumentNotAssignable", []);
  }

  // A raw pointer's methods, all inside `unsafe`: reading and writing what it points at, which
  // must be a plain value a raw write can't leave dangling, volatile for a device's registers,
  // moving along by elements, and telling whether it points anywhere.
  /** @throws {CompileError} */
  pointerCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    p: PointerType,
  ): { type: Type; what: string } {
    const reads = callee.name === "read" || callee.name === "readVolatile";
    const writes = callee.name === "write" || callee.name === "writeVolatile";
    const count: usize | undefined =
      reads || callee.name === "isNull"
        ? 0
        : writes || callee.name === "offset"
          ? 1
          : undefined;
    if (count === undefined)
      throw catalogued(
        "E1006",
        "expr.pointerNoMethod",
        [callee.name],
        callee.start,
        callee.end,
      );
    this.expecting().needsUnsafe(`'${callee.name}' on a raw pointer`, {
      start: callee.start,
      end: callee.end,
    });
    if (this.receivers().linked(callee))
      throw unsupported(
        "unsupported.optionalChainsCallingRawPointerMethods",
        callee,
      );
    const held = this.ctx.held().types.get(callee.object)!;
    if (isRefType(this.typing(), held))
      this.ctx.coercions().set(callee.object, p);
    if (e.args.length !== count)
      throw catalogued(
        "E0504",
        count === 1 ? "expr.oneArg" : "expr.noArgs",
        [callee.name],
        e.start,
        e.end,
      );
    const { to } = this.typing().rec(p);
    const plain =
      isNumeric(to) ||
      to === "boolean" ||
      kindOf(this.typing(), to) === "pointer";
    if ((reads || writes) && !plain)
      throw unsupported("unsupported.rawReadsAndWrites", callee, [
        this.typing().show(to),
      ]);
    if (reads) return { type: to, what: `'${callee.name}'` };
    if (callee.name === "isNull") return { type: "boolean", what: "'isNull'" };
    const want = writes ? to : "i64";
    if (writes && !this.typing().rec(p).mutable)
      throw catalogued(
        "E1006",
        "expr.pointerNeedsMut",
        [callee.name],
        callee.start,
        callee.end,
      );
    this.ctx.expect(e.args[0]!, want);
    const t = this.ctx.value(e.args[0]!);
    this.ctx.coerceAs(e.args[0]!, t, want, "expr.argumentNotAssignable", []);
    return { type: writes ? "void" : p, what: `'${callee.name}'` };
  }

  // `new Atomic(v)`, `new Lock(v)`, `new Cell(v)`: one holding v, of its type argument, the type
  // expected of it, or else v's own type.
  /** @throws {CompileError} */
  interiorNew(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "new" }>>,
    which: InteriorRecord["which"],
    list: Ref<Expr[]>,
  ): Type {
    if (list.length !== 1 || e.typeArgs.length > 1)
      throw catalogued(
        "E0504",
        "expr.interiorNewArgs",
        [which],
        e.start,
        e.end,
      );
    const expected = this.ctx.exprsState.wanted.get(e);
    const r = recOf(this.typing(), expected);
    const offered =
      r?.kind === "interior" && r.which === which ? r.of : undefined;
    const given = this.heldGiven(e, offered);
    if (given !== undefined) this.ctx.expect(list[0]!, given);
    const t = this.ctx.value(list[0]!);
    const of = given !== undefined ? given : this.heldWidened(t);
    this.ctx.coerceAs(list[0]!, t, of, "expr.argumentNotAssignable", []);
    return interior(this.ctx.tables().typing, which, of, e);
  }

  // What a `new` of a holder holds: its type argument, or else what was expected of it.
  /** @throws {CompileError} */
  private heldGiven(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "new" }>>,
    offered: Type | undefined,
  ): Type | undefined {
    if (e.typeArgs.length === 0) return offered;
    const written = this.ctx.resolveType(e.typeArgs[0]!);
    return this.ctx.tables().typing.heldArgument(written);
  }

  // What a holder made from a value of type t holds.
  private heldWidened(this: Mut<this>, t: Type): Type {
    const wide = this.typing().widenLet(t);
    return this.ctx.tables().typing.heldArgument(wide);
  }

  // `new Rc(v)`: v moved into a new block with one count. `new Weak<T>()` reaches no value, so it
  // never upgrades, for a back-reference made before what it points to.
  /** @throws {CompileError} */
  countedNew(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "new" }>>,
    which: "Rc" | "Weak",
    list: Ref<Expr[]>,
  ): Type {
    const expected = this.ctx.exprsState.wanted.get(e);
    const r = recOf(this.typing(), expected);
    const offered =
      r?.kind === "shared" && r.which === which ? r.of : undefined;
    const given = this.heldGiven(e, offered);
    if (which === "Weak") {
      if (list.length !== 0 || e.typeArgs.length > 1 || given === undefined)
        throw catalogued("E0504", "expr.weakNewArgs", [], e.start, e.end);
      return counted(this.ctx.tables().typing, given, which, e);
    }
    if (list.length !== 1 || e.typeArgs.length > 1)
      throw catalogued("E0504", "expr.rcNewArgs", [], e.start, e.end);
    if (given !== undefined) this.ctx.expect(list[0]!, given);
    const t = this.ctx.value(list[0]!);
    const of = given !== undefined ? given : this.heldWidened(t);
    this.ctx.coerceAs(list[0]!, t, of, "expr.argumentNotAssignable", []);
    return counted(this.ctx.tables().typing, of, which, e);
  }

  // An Atomic's methods, JavaScript's `Atomics` on one value: each changes it in one step, seen
  // the same by every thread, and gives what it held before, except `store`.
  /** @throws {CompileError} */
  interiorCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    t: InteriorType,
  ): { type: Type; what: string } {
    this.where(callee, t);
    if (this.receivers().linkedRef(callee))
      throw unsupported(
        "unsupported.optionalChainsCallingNamedMethodsThroughRef",
        callee,
        [this.typing().rec(t).which],
      );
    if (this.typing().rec(t).which === "Cell")
      return this.cellCall(e, callee, t);
    if (
      this.typing().rec(t).which === "Lock" ||
      this.typing().rec(t).which === "RwLock"
    )
      return this.interop().lockCall(e, callee, t);
    if (this.typing().rec(t).which !== "Atomic")
      throw catalogued(
        "E0502",
        "expr.noMethod",
        [this.typing().rec(t).which, callee.name, ""],
        callee.start,
        callee.end,
      );
    const takes: usize | undefined =
      callee.name === "load"
        ? 0
        : callee.name === "compareExchange"
          ? 2
          : ATOMIC_UPDATES.has(callee.name) ||
              callee.name === "store" ||
              callee.name === "exchange"
            ? 1
            : undefined;
    if (takes === undefined)
      throw catalogued(
        "E0502",
        "expr.atomicNoMethod",
        [callee.name],
        callee.start,
        callee.end,
      );
    const maxArgs: usize = callee.name === "compareExchange" ? 4 : takes + 1;
    if (e.args.length < takes || e.args.length > maxArgs)
      throw catalogued(
        "E0504",
        callee.name === "compareExchange"
          ? "expr.takesRange"
          : "expr.takesArgsOr",
        [callee.name, `${takes}`, `${maxArgs}`],
        e.start,
        e.end,
      );
    const arg4607_1 = this.typing().rec(t).of;
    const of = this.ctx.tables().typing.lowerKeepingBrands(arg4607_1);
    // 'and', 'or' and 'xor' are bitwise on an integer and logical on a boolean, as Rust's
    // fetch_and, fetch_or and fetch_xor are on AtomicBool.
    const bitwise =
      callee.name === "and" || callee.name === "or" || callee.name === "xor";
    if (
      ATOMIC_UPDATES.has(callee.name) &&
      !isInteger(of) &&
      !(bitwise && of === "boolean")
    )
      throw catalogued(
        "E0504",
        bitwise ? "expr.atomicIntegerOrBoolean" : "expr.atomicInteger",
        [callee.name, this.typing().show(t)],
        callee.start,
        callee.end,
      );
    for (let i: usize = 0; i < takes; i++) {
      const a: Ref<Expr> = e.args[i]!;
      this.ctx.expect(a, of);
      const given = this.ctx.value(a);
      this.ctx.coerceAs(a, given, of, "expr.argumentNotAssignable", []);
    }
    if (callee.name === "compareExchange") {
      let succ = "seq_cst";
      if (e.args.length >= 3) {
        const succArg: Ref<Expr> = e.args[2]!;
        this.ctx.value(succArg);
        succ = validateAtomicOrder(succArg, callee.name, "rmw");
      }
      if (e.args.length === 4) {
        const failArg: Ref<Expr> = e.args[3]!;
        this.ctx.value(failArg);
        validateAtomicFailureOrder(failArg, callee.name, succ);
      }
    } else if (e.args.length > takes) {
      const orderArg: Ref<Expr> = e.args[takes]!;
      this.ctx.value(orderArg);
      const mode: "load" | "store" | "rmw" =
        callee.name === "load"
          ? "load"
          : callee.name === "store"
            ? "store"
            : "rmw";
      validateAtomicOrder(orderArg, callee.name, mode);
    }
    return {
      type: callee.name === "store" ? "void" : of,
      what: `'${callee.name}'`,
    };
  }

  // An Atomic's, Cell's or Lock's method changes it where it lives, so it is called on a place,
  // a reference, or a value just made; anything else would change a copy.
  /** @throws {CompileError} */
  private where(
    this: Mut<this>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    t: InteriorType,
  ) {
    if (this.changesInPlace(callee.object)) return;
    const key =
      this.expecting().bare(callee.object).kind === "nonNull"
        ? "expr.inPlaceOption"
        : "expr.inPlaceUnion";
    throw catalogued(
      "E0212",
      key,
      [callee.name, this.typing().rec(t).which],
      callee.start,
      callee.end,
    );
  }

  private changesInPlace(this: Mut<this>, given: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined
      ? this.changesInPlaceNow(now)
      : this.changesInPlaceNow(given);
  }

  private changesInPlaceNow(this: Mut<this>, e: Ref<Expr>): boolean {
    const type = this.ctx.held().types.get(e);
    if (kindOf(this.typing(), type) === "ref") return true;
    if (
      e.kind === "ident" ||
      e.kind === "this" ||
      e.kind === "call" ||
      e.kind === "new"
    )
      return true;
    if (e.kind === "member") {
      // A field shared by a union's members is read from a copy of the union.
      const arg4617_1 = this.ctx.held().types.get(e.object);
      const holder = recOf(this.typing(), arg4617_1);
      const held =
        holder?.kind === "ref" ? recOf(this.typing(), holder.to) : holder;
      const inside =
        held?.kind === "object" ||
        held?.kind === "class" ||
        held?.kind === "shared";
      return (
        inside &&
        !this.ctx.held().calls.has(e) &&
        !this.ctx.copiesOut().has(e) &&
        this.changesInPlace(e.object)
      );
    }
    return (
      e.kind === "index" &&
      this.receivers().element(e) &&
      this.changesInPlace(e.object)
    );
  }

  // A Cell's methods, Rust's: `get` copies out what it holds, `set` puts a value in, dropping
  // the old one, and `replace` puts one in and gives the old one back.
  /** @throws {CompileError} */
  private cellCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    t: InteriorType,
  ): { type: Type; what: string } {
    const takes: usize | undefined =
      callee.name === "get"
        ? 0
        : callee.name === "set" ||
            callee.name === "replace" ||
            callee.name === "update" ||
            callee.name === "swap"
          ? 1
          : undefined;
    if (takes === undefined)
      throw catalogued(
        "E0502",
        "expr.cellNoMethod",
        [callee.name],
        callee.start,
        callee.end,
      );
    if (this.receivers().linked(callee) && callee.name === "update")
      throw unsupported("unsupported.optionalChainsCallingCellUpdate", callee);
    if (e.args.length !== takes)
      throw catalogued(
        "E0504",
        takes === 1 ? "expr.oneArg" : "expr.noArgs",
        [callee.name],
        e.start,
        e.end,
      );
    const arg4652_1 = this.typing().rec(t).of;
    const of = this.ctx.tables().typing.lowerKeepingBrands(arg4652_1);
    if (callee.name === "get" && !this.typing().isCopy(of))
      throw catalogued(
        "E0504",
        "expr.cellGetCopy",
        [this.typing().show(of)],
        callee.start,
        callee.end,
      );
    if (callee.name === "update") return this.cellUpdate(e, callee, of);
    // `swap(other)` exchanges what two Cells of one type hold, both only lent, so a Cell swapped
    // with itself is left as it was.
    if (callee.name === "swap") {
      const lent = this.ctx.tables().typing.refType(t, false);
      const given = this.ctx.value(e.args[0]!);
      this.ctx.coerceShown(e.args[0]!, given, lent, t, "expr.swapOther", []);
      return { type: "void", what: "'swap'" };
    }
    for (const a of e.args) {
      this.ctx.expect(a, of);
      const given = this.ctx.value(a);
      this.ctx.coerceAs(a, given, of, "expr.argumentNotAssignable", []);
    }
    return {
      type: callee.name === "set" ? "void" : of,
      what: `'${callee.name}'`,
    };
  }

  // `dbg(x)`: x given back once its place, its text and its value are written to stderr, as Rust's
  // `dbg!` writes them. A release build gives x alone, writing nothing.
  /** @throws {CompileError} */
  dbg(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.args.length !== 1 || e.args[0]!.kind === "spread")
      throw catalogued("E0504", "expr.dbgArgs", [], e.start, e.end);
    if (e.optional)
      throw catalogued("E0505", "expr.alwaysThere", ["dbg"], e.start, e.end);
    const value = cloneExpr(e.args[0]!);
    if (this.ctx.tables().session.build?.release === true) {
      const given = this.expecting().become(e, value);
      return this.receivers().callMade(given);
    }
    const at = { start: e.start, end: e.end };
    const header = this.typedCall("dbg at", [], at);
    const text = textAt(this.ctx.tables().files, {
      start: e.args[0]!.start,
      end: e.args[0]!.end,
    });
    this.ctx.tables().dbgTexts.setId(idOfExpr(header), text);
    const shown = this.typedCall("dbg show", [value, header], at);
    const made = this.expecting().become(e, shown);
    return this.receivers().callMade(made);
  }

  // `cell.update(f)`, for a Cell of a Copy type: written as `cell.set(__cellUpdate(cell.get(), f))`,
  // so f is checked as a callback taking and giving what the Cell holds. The receiver is read
  // twice, as a place.
  /** @throws {CompileError} */
  private cellUpdate(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    of: Type,
  ): { type: Type; what: string } {
    if (!this.typing().isCopy(of))
      throw catalogued(
        "E0504",
        "expr.cellUpdateCopy",
        [this.typing().show(of)],
        callee.start,
        callee.end,
      );
    const at = { start: e.start, end: e.end };
    const read: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee: {
        id: nextId(this.ctx.tables().ids),
        kind: "member",
        object: cloneExpr(callee.object),
        name: "get",
        optional: false,
        ...at,
      },
      args: [],
      typeArgs: [],
      optional: false,
      ...at,
    };
    const updated = this.typedCall(
      "cell update",
      [read, cloneExpr(e.args[0]!)],
      at,
    );
    const set: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee: {
        id: nextId(this.ctx.tables().ids),
        kind: "member",
        object: cloneExpr(callee.object),
        name: "set",
        optional: false,
        ...at,
      },
      args: [updated],
      typeArgs: [],
      optional: false,
      ...at,
    };
    const made = this.expecting().become(e, set);
    return this.receivers().callMade(made);
  }

  // `new Semaphore(n)` with n slots, and `new Channel<T>(capacity)`, of its type argument or the
  // type expected of it; with no capacity a channel is unbounded and its `send` never waits.
  /** @throws {CompileError} */
  blockNew(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "new" }>>,
    which: "Semaphore" | "Channel",
    list: Ref<Expr[]>,
  ): Type {
    if (
      list.length > 1 ||
      (list.length === 0 && which === "Semaphore") ||
      e.typeArgs.length > (which === "Channel" ? 1 : 0)
    )
      throw catalogued(
        "E0504",
        which === "Semaphore" ? "expr.semaphoreArgs" : "expr.channelArgs",
        [],
        e.start,
        e.end,
      );
    if (list.length === 1) {
      this.ctx.expect(list[0]!, "i64");
      const t = this.ctx.value(list[0]!);
      this.ctx.coerceAs(list[0]!, t, "i64", "expr.argumentNotAssignable", []);
    }
    if (which === "Semaphore")
      return this.ctx.tables().typing.blockType("Semaphore");
    const expected = this.ctx.exprsState.wanted.get(e);
    const r = recOf(this.typing(), expected);
    const offered =
      r?.kind === "block" && r.which === "Channel" ? r.of : undefined;
    const of =
      e.typeArgs.length > 0 ? this.ctx.resolveType(e.typeArgs[0]!) : offered;
    if (of === undefined)
      throw catalogued("E0104", "expr.channelType", [], e.start, e.end);
    return channel(this.ctx.tables().typing, of, e);
  }

  // A Map's and a Set's methods. Those changing it need it in a place that may change, or a
  // `Mut` borrow of it, which `set` and `add` give for chaining. What they give out are clones.
  /** @throws {CompileError} */
  mapCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    t: MapType,
  ): { type: Type; what: string } {
    const name = callee.name;
    const isSet = this.typing().rec(t).set;
    const kind = isSet ? "Set" : "Map";
    const operation = isSet ? SET_OPERATIONS[name] : undefined;
    if (operation !== undefined) return this.setOperation(e, callee, operation);
    if (isSet ? !SET_METHODS.has(name) : !MAP_METHODS.has(name))
      throw catalogued(
        "E0502",
        "expr.collectionNoMethod",
        [
          kind,
          name,
          didYouMean(name, isSet ? [...SET_METHODS] : [...MAP_METHODS]),
        ],
        callee.start,
        callee.end,
      );
    if (this.receivers().linked(callee))
      throw unsupported(
        "unsupported.optionalChainsCallingNamedMethods",
        callee,
        [kind],
      );
    if (e.typeArgs.length > 0)
      throw catalogued("E0106", "expr.noTypeArgs", [name], e.start, e.end);
    const count = MAP_ARGUMENTS[name]!;
    if (e.args.length !== count)
      throw catalogued(
        "E0504",
        count === 0
          ? "expr.noArgs"
          : count === 1
            ? "expr.oneArg"
            : "expr.takesArgs",
        [name, `${count}`],
        e.start,
        e.end,
      );
    const held = this.ctx.held().types.get(callee.object)!;
    if (isRefType(this.typing(), held))
      this.ctx.coercions().set(callee.object, t);
    if (MAP_CHANGES.has(name)) {
      if (this.receivers().readCopy(callee.object))
        throw catalogued(
          "E0211",
          "expr.collectionDynCopy",
          [name, kind],
          callee.start,
          callee.end,
        );
      // A class extending Map or Set lends its collection where it is lent.
      const holder =
        callee.object.kind === "member" && callee.object.name === EMBEDDED
          ? this.ctx.held().types.get(callee.object.object)
          : undefined;
      const lent =
        (isRefType(this.typing(), held) && this.typing().rec(held).mutable) ||
        (holder !== undefined &&
          isRefType(this.typing(), holder) &&
          this.typing().rec(holder).mutable);
      if (!this.ctx.place(callee.object) && !lent)
        throw catalogued(
          "E0212",
          "expr.collectionInPlace",
          [name, kind],
          callee.start,
          callee.end,
        );
      if (!lent)
        this.ctx.changeable(
          callee.object,
          name === "clear"
            ? "clear"
            : name === "delete"
              ? "delete from"
              : name === "update"
                ? "update"
                : "add to",
          false,
        );
    }
    if (count > 0 && name !== "forEach") {
      const key = this.typing().rec(t).key;
      this.interop().argumentTo(e.args[0]!, key);
    }
    switch (name) {
      case "set":
      case "add":
        if (name === "set") {
          const value = this.typing().rec(t).value;
          this.interop().argumentTo(e.args[1]!, value);
        }
        this.expecting().borrowsAt(e, [cloneExpr(callee.object)]);
        return {
          type: this.ctx.tables().typing.refType(t, true),
          what: `'${name}'`,
        };
      case "getOrInsert":
        this.interop().argumentTo(e.args[1]!, this.typing().rec(t).value);
        this.expecting().borrowsAt(e, [cloneExpr(callee.object)]);
        return {
          type: this.ctx
            .tables()
            .typing.refType(this.typing().rec(t).value, true),
          what: "'getOrInsert'",
        };
      case "get":
        const arg4710_1 = this.typing().rec(t).value;
        this.receivers().clonable(arg4710_1, callee, undefined, true);
        return {
          type: this.ctx
            .tables()
            .typing.unionType([this.typing().rec(t).value, "null"]),
          what: "'get'",
        };
      case "has":
      case "delete":
        return { type: "boolean", what: `'${name}'` };
      case "clear":
        return { type: "void", what: "'clear'" };
      case "keys":
        return {
          type: this.ctx.tables().typing.arrayType(this.typing().rec(t).key),
          what: "'keys'",
        };
      case "values":
        if (this.typing().rec(t).set)
          return {
            type: this.ctx.tables().typing.arrayType(this.typing().rec(t).key),
            what: "'values'",
          };
        this.receivers().clonable(
          this.typing().rec(t).value,
          callee,
          undefined,
          true,
        );
        return {
          type: this.ctx.tables().typing.arrayType(this.typing().rec(t).value),
          what: "'values'",
        };
      case "entries":
        this.receivers().clonable(
          this.typing().rec(t).value,
          callee,
          undefined,
          true,
        );
        const key = this.typing().rec(t).key;
        const value = this.typing().rec(t).value;
        const pair = this.ctx
          .tables()
          .typing.tupleType(
            this.typing().rec(t).set ? [key, key] : [key, value],
          );
        return {
          type: this.ctx.tables().typing.arrayType(pair),
          what: "'entries'",
        };
    }
    // `update(k, f)`, `getOrInsertComputed(k, f)` and `forEach(f)` call an arrow written in place:
    // `update`'s gets the value to change, once, `getOrInsertComputed`'s the missing key, borrowed
    // or copied, and gives the value to insert, and `forEach`'s each value and its key in turn.
    const computed = name === "getOrInsertComputed";
    const given: Ref<Expr> = e.args[name === "forEach" ? 0 : 1]!;
    const made = this.interop().namedFunction(given);
    const callback: Ref<Expr> = made !== undefined ? made : given;
    if (callback.kind !== "arrow")
      throw catalogued(
        "E0506",
        "expr.collectionCallback",
        [name],
        callback.start,
        callback.end,
      );
    // A Set's forEach passes each member twice, as JavaScript's does.
    const key = this.typing().rec(t).key;
    const entry = this.typing().rec(t).value;
    const set = this.typing().rec(t).set;
    let params: Type[] = [];
    if (name === "update") {
      let mutEntry = entry;
      const kept = this.ctx.keptOrRead(callee.object);
      const holder = isRefType(this.typing(), kept)
        ? this.typing().rec(kept).to
        : kept;
      const unfolded = this.typing().unfold(holder);
      const kr =
        typeof unfolded === "string"
          ? undefined
          : recOf(this.typing(), unfolded);
      if (kr?.kind === "map") mutEntry = kr.value;
      params.push(this.ctx.tables().typing.refType(mutEntry, true));
    } else if (computed) params.push(lentType(this.ctx.tables().typing, key));
    else {
      params.push(lentType(this.ctx.tables().typing, set ? key : entry));
      params.push(lentType(this.ctx.tables().typing, key));
    }
    let names: string[] = [];
    for (let i: usize = 0; i < params.length; i++)
      names.push(i === 0 && !computed ? "value" : "key");
    const signature = this.ctx
      .tables()
      .typing.functionType(names, [...params], computed ? entry : "void");
    this.ctx.tables().typing.openThrows.add(signature);
    this.ctx.expect(callback, signature);
    if (name === "forEach") this.expecting().ignoresResult(callback);
    const called = this.ctx.value(callback);
    const c = recOf(this.typing(), called);
    if (c?.kind !== "closure" || c.params.length > params.length) {
      throw catalogued(
        "E0506",
        name === "update"
          ? "expr.mapUpdatePasses"
          : computed
            ? "expr.mapComputedPasses"
            : set
              ? "expr.setForEachPasses"
              : "expr.mapForEachPasses",
        [name],
        callback.start,
        callback.end,
      );
    }
    if (name === "forEach")
      this.interop().runsOften(
        called as ClosureType,
        name,
        "its callback once per entry",
        callback,
      );
    for (let i: usize = 0; i < c.params.length; i++) {
      if (i < callback.params.length)
        this.interop().passedExactly(
          name,
          params[i]!,
          c.params[i]!,
          callback.params[i]!,
          { start: callback.params[i]!.start, end: callback.params[i]!.end },
        );
      else
        this.interop().passedExactly(
          name,
          params[i]!,
          c.params[i]!,
          undefined,
          { start: callback.start, end: callback.end },
        );
    }
    if (this.expecting().holdsFuture(c.returns))
      throw catalogued(
        "E0801",
        "expr.callbackPromise",
        [name],
        callback.start,
        callback.end,
      );
    if (computed && !this.ctx.tables().typing.fits(c.returns, entry))
      throw catalogued(
        "E0506",
        "expr.computedGives",
        [this.typing().show(entry), this.typing().show(c.returns)],
        callback.start,
        callback.end,
      );
    if (c.throws !== undefined) this.ctx.raise(e, c.throws, `'${name}'`);
    if (computed) {
      this.expecting().borrowsAt(e, [cloneExpr(callee.object)]);
      return {
        type: this.ctx.tables().typing.refType(entry, true),
        what: "'getOrInsertComputed'",
      };
    }
    const type: Type = name === "update" ? "boolean" : "void";
    return { type, what: `'${name}'` };
  }

  // `a.union(b)` and ES2025's other methods combining two Sets: a call of the prelude's helper,
  // which borrows both, so an argument of another type is refused as any argument is.
  /** @throws {CompileError} */
  private setOperation(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    helper: string,
  ): { type: Type; what: string } {
    if (this.receivers().linked(callee))
      throw unsupported("unsupported.optionalChainsCallingSetMethods", callee);
    if (e.typeArgs.length > 0)
      throw catalogued(
        "E0106",
        "expr.noTypeArgs",
        [callee.name],
        e.start,
        e.end,
      );
    if (e.args.length !== 1)
      throw catalogued(
        "E0504",
        "expr.setOperationArgs",
        [callee.name],
        e.start,
        e.end,
      );
    const tables = this.ctx.tables();
    const named: Expr = {
      id: nextId(tables.ids),
      kind: "ident",
      name: helper,
      start: callee.start,
      end: callee.end,
    };
    const made = tables.rewrites.replace(e, {
      ...callNode(e),
      callee: named,
      args: [cloneExpr(callee.object), cloneExpr(e.args[0]!)],
    });
    // The receiver was checked already; its check as the argument reads the type it gave.
    this.ctx.exprsState.once.add(callee.object.id);
    return this.receivers().callMade(made);
  }

  // `new Map<K, V>()` and `new Set<T>()`, their types written or taken from where they're expected.
  /** @throws {CompileError} */
  mapNew(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "new" }>>,
    set: boolean,
    list: Ref<Expr[]>,
  ): Type {
    if (list.length > 1)
      throw catalogued(
        "E0504",
        set ? "expr.newSetArgs" : "expr.newMapArgs",
        [],
        e.start,
        e.end,
      );
    if (e.typeArgs.length > 0 && e.typeArgs.length !== (set ? 1 : 2))
      throw catalogued(
        "E0116",
        set ? "expr.setTypeArgs" : "expr.mapTypeArgs",
        [],
        e.start,
        e.end,
      );
    const expected = this.ctx.exprsState.wanted.get(e);
    let made: MapType | undefined = undefined;
    if (e.typeArgs.length > 0) {
      const key = this.ctx.resolveType(e.typeArgs[0]!);
      const value: Type = set ? "void" : this.ctx.resolveType(e.typeArgs[1]!);
      made = collection(this.ctx.tables().typing, key, value, set, e);
    } else if (
      kindOf(this.typing(), expected) === "map" &&
      this.typing().rec(expected as MapType).set === set
    )
      made = expected as MapType;
    // The entries or members are moved in from an array, which gives the types when nothing else does.
    const entries = made !== undefined ? this.entriesOf(made, set) : undefined;
    if (list.length > 0)
      return this.mapNewFrom(e, set, list[0]!, made, entries);
    if (made !== undefined) return made;
    throw catalogued(
      "E0104",
      set ? "expr.newSetType" : "expr.newMapType",
      [],
      e.start,
      e.end,
    );
  }

  // `new Map(entries)` and `new Set(members)`, typed as written or expected when they were, or
  // else by the array's elements.
  /** @throws {CompileError} */
  private mapNewFrom(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "new" }>>,
    set: boolean,
    from: Ref<Expr>,
    made: MapType | undefined,
    entries: Type | undefined,
  ): Type {
    if (entries !== undefined) {
      const wanted = this.ctx.tables().typing.arrayType(entries);
      if (set) this.ctx.expect(from, wanted);
      else this.expectPairList(from, wanted);
    }
    if (!set) this.markPairList(from);
    const t = this.ctx.value(from);
    if (made !== undefined && entries !== undefined) {
      const wants = this.ctx.tables().typing.arrayType(entries);
      this.ctx.coerceAs(
        from,
        t,
        wants,
        set ? "expr.newSetFrom" : "expr.newMapFrom",
        [],
      );
      return made;
    }
    let element: Type | undefined = undefined;
    if (isArray(this.typing(), t)) {
      const inner = this.typing().rec(t).element;
      element = this.ctx.tables().typing.lower(inner);
    }
    let pair: Type[] | undefined = undefined;
    if (element !== undefined && this.typing().isTuple(element)) {
      const r = this.typing().rec(element as ObjectType);
      const two =
        r.fields.length === 2 &&
        r.rest === undefined &&
        r.required === undefined;
      if (two) pair = this.typing().elementsOf(element as ObjectType);
    }
    if (element === undefined || (!set && pair === undefined))
      throw catalogued(
        "E0504",
        set ? "expr.newSetFrom" : "expr.newMapFrom",
        [this.typing().show(t)],
        from.start,
        from.end,
      );
    // Each closure is its own type, so which callable type the values share must be written.
    const v = set ? undefined : this.ctx.tables().typing.lower(pair![1]!);
    const fn = recOf(this.typing(), v);
    if (fn?.kind === "closure")
      throw catalogued(
        "E0104",
        "expr.mapOfFunctions",
        [
          this.typing().show(this.typing().widenLet(pair![0]!)),
          this.typing().show(v!),
        ],
        e.start,
        e.end,
      );
    const key = this.typing().widenLet(set ? element : pair![0]!);
    const value: Type = set ? "void" : this.typing().widenLet(pair![1]!);
    const result = collection(this.ctx.tables().typing, key, value, set, e);
    const listed = this.entriesOf(result, set);
    const wants = this.ctx.tables().typing.arrayType(listed);
    this.ctx.coerceAs(from, t, wants, "expr.argumentNotAssignable", []);
    return result;
  }

  // What a Map's entries are, or a Set's members, as an array gives them.
  private entriesOf(this: Mut<this>, t: MapType, set: boolean): Type {
    const key = this.typing().rec(t).key;
    if (set) return key;
    const value = this.typing().rec(t).value;
    return this.ctx.tables().typing.tupleType([key, value]);
  }

  // Propagates an expected `[K, V][]` type into a pair-list expression, stepping through
  // chain-preserving array methods so `.map(...)` callbacks receive the element tuple type.
  /** @throws {CompileError} */
  private expectPairList(this: Mut<this>, e: Ref<Expr>, wanted: Type): void {
    this.ctx.expect(e, wanted);
    if (e.kind === "conditional") {
      this.expectPairList(e.then, wanted);
      this.expectPairList(e.else, wanted);
      return;
    }
    if (e.kind === "unsafe") {
      this.expectPairList(e.expr, wanted);
      return;
    }
    if (e.kind === "pipe") {
      this.expectPairList(e.body, wanted);
      return;
    }
    if (e.kind !== "call" || e.callee.kind !== "member" || e.optional) return;
    const name = e.callee.name;
    if (
      name === "filter" ||
      name === "slice" ||
      name === "toReversed" ||
      name === "toSorted"
    ) {
      this.expectPairList(e.callee.object, wanted);
      return;
    }
    if (name === "concat") {
      this.expectPairList(e.callee.object, wanted);
      for (const a of e.args) this.expectPairList(a, wanted);
    }
  }

  // Marks two-element array literals in a pair-list expression so they are typed as [K, V] tuples
  // when `new Map(...)` or `Object.fromEntries(...)` infers key and value types from them.
  private markPairList(this: Mut<this>, e: Ref<Expr>): void {
    if (e.kind === "array") {
      for (const x of e.elements) {
        if (x === undefined) continue;
        if (x.kind === "spread") this.markPairList(x.value);
        else this.markPairExpr(x);
      }
      return;
    }
    if (e.kind === "conditional") {
      this.markPairList(e.then);
      this.markPairList(e.else);
      return;
    }
    if (e.kind === "unsafe") {
      this.markPairList(e.expr);
      return;
    }
    if (e.kind === "pipe") {
      this.markPairList(e.body);
      return;
    }
    if (e.kind === "match") {
      for (const arm of e.arms) {
        if (arm.body.kind === "block")
          this.markPairReturns(arm.body.body, true);
        else this.markPairList(arm.body as Expr);
      }
      return;
    }
    if (e.kind !== "call" || e.callee.kind !== "member" || e.optional) return;
    const name = e.callee.name;
    if (name === "map" && e.args.length === 1) {
      const cb: Ref<Expr> = e.args[0]!;
      if (cb.kind === "arrow" && cb.returnType === undefined) {
        if (!Array.isArray(cb.body)) this.markPairExpr(cb.body as Expr);
        else this.markPairReturns(cb.body as Stmt[], false);
      }
      return;
    }
    if (name === "flatMap" && e.args.length === 1) {
      const cb: Ref<Expr> = e.args[0]!;
      if (cb.kind === "arrow" && cb.returnType === undefined) {
        if (!Array.isArray(cb.body)) this.markPairList(cb.body as Expr);
        else this.markPairReturns(cb.body as Stmt[], true);
      }
      return;
    }
    if (
      name === "filter" ||
      name === "slice" ||
      name === "toReversed" ||
      name === "toSorted"
    ) {
      this.markPairList(e.callee.object);
      return;
    }
    if (name === "concat") {
      this.markPairList(e.callee.object);
      for (const a of e.args) this.markPairList(a);
    }
  }

  // Marks a single pair expression (an element of a pair list or a `.map` callback's return).
  private markPairExpr(this: Mut<this>, e: Ref<Expr>): void {
    if (e.kind === "array") {
      if (
        e.elements.length === 2 &&
        e.elements[0] !== undefined &&
        e.elements[1] !== undefined &&
        e.elements[0]!.kind !== "spread" &&
        e.elements[1]!.kind !== "spread"
      )
        this.ctx.tables().pairs.addId(e.id);
      return;
    }
    if (e.kind === "conditional") {
      this.markPairExpr(e.then);
      this.markPairExpr(e.else);
      return;
    }
    if (e.kind === "binary" && e.op === "??") {
      this.markPairExpr(e.left);
      this.markPairExpr(e.right);
      return;
    }
    if (e.kind === "unsafe") {
      this.markPairExpr(e.expr);
      return;
    }
    if (e.kind === "pipe") {
      this.markPairExpr(e.body);
      return;
    }
    if (e.kind === "match") {
      for (const arm of e.arms) {
        if (arm.body.kind === "block")
          this.markPairReturns(arm.body.body, false);
        else this.markPairExpr(arm.body as Expr);
      }
    }
  }

  // Walks a callback's statements without descending into nested functions or classes, marking
  // each `return` value as a pair or pair list.
  private markPairReturns(
    this: Mut<this>,
    stmts: Ref<Stmt[]>,
    asList: boolean,
  ): void {
    for (const s of stmts) this.markPairReturnStmt(s, asList);
  }

  private markPairReturnStmt(
    this: Mut<this>,
    s: Ref<Stmt>,
    asList: boolean,
  ): void {
    if (s.kind === "return") {
      if (s.value !== undefined) {
        if (asList) this.markPairList(s.value);
        else this.markPairExpr(s.value);
      }
    } else if (s.kind === "if") {
      this.markPairReturns(s.then, asList);
      if (s.else !== undefined) this.markPairReturns(s.else, asList);
    } else if (
      s.kind === "while" ||
      s.kind === "doWhile" ||
      s.kind === "for" ||
      s.kind === "forIn" ||
      s.kind === "forOf" ||
      s.kind === "block" ||
      s.kind === "unsafe" ||
      s.kind === "comptime"
    ) {
      this.markPairReturns(s.body, asList);
    } else if (s.kind === "labeled") {
      this.markPairReturnStmt(s.body, asList);
    } else if (s.kind === "switch") {
      for (const c of s.cases) this.markPairReturns(c.body, asList);
    } else if (s.kind === "try") {
      this.markPairReturns(s.block, asList);
      if (s.handler !== undefined) this.markPairReturns(s.handler, asList);
      if (s.finalizer !== undefined) this.markPairReturns(s.finalizer, asList);
    }
  }

  // `handle.join()`: the task's handle, awaited as giving its value or throwing a TaskPanic.
  // `handle.abort()` cancels the task where it waits, through a borrow of the handle.
  /** @throws {CompileError} */
  handleCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    t: HandleType,
  ): { type: Type; what: string } {
    if (callee.name === "abort" && this.typing().rec(t).joined === undefined) {
      if (this.receivers().linked(callee))
        throw unsupported("unsupported.optionalChainsCallingAbort", callee);
      if (e.args.length !== 0)
        throw catalogued("E0305", "expr.noArgs", ["abort"], e.start, e.end);
      const held = this.ctx.held().types.get(callee.object)!;
      const lent = recOf(this.typing(), held);
      if (lent?.kind === "ref")
        this.ctx.coercions().set(callee.object, lent.to);
      this.ctx.tables().abortCalls.addId(e.id);
      return { type: "void", what: "'abort'" };
    }
    if (callee.name !== "join")
      throw catalogued(
        "E0305",
        this.typing().rec(t).joined !== undefined
          ? "expr.joinedNoMethod"
          : "expr.handleNoMethod",
        [this.typing().show(t), callee.name],
        callee.start,
        callee.end,
      );
    if (this.typing().rec(t).joined !== undefined)
      throw catalogued(
        "E0305",
        "expr.joinedJoin",
        [],
        callee.start,
        callee.end,
      );
    if (this.receivers().linked(callee))
      throw unsupported("unsupported.optionalChainsCallingJoin", callee);
    if (e.args.length !== 0)
      throw catalogued("E0305", "expr.noArgs", ["join"], e.start, e.end);
    if (isRefType(this.typing(), this.ctx.held().types.get(callee.object)!))
      throw catalogued(
        "E0305",
        "expr.joinBorrowed",
        [],
        callee.object.start,
        callee.object.end,
      );
    this.ctx.tables().joinCalls.addId(e.id);
    const panic = this.ctx
      .view()
      .arenas.classOf(this.ctx.classes().get("TaskPanic")!).type;
    return {
      type: this.ctx.tables().typing.joinedType(t, panic),
      what: "'join'",
    };
  }

  // A Semaphore's `acquire()` and `available()`, and a Channel's `send(v)`, `receive()` and
  // `close()`. A Permit has no methods: dropping it gives its slot back.
  /** @throws {CompileError} */
  blockCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    t: BlockType,
  ): { type: Type; what: string } {
    const which = this.typing().rec(t).which;
    if (which === "JsValue") return this.interop().jsMethodCall(e, callee, t);
    if (
      callee.name === "shutdown" &&
      (which === "TcpStream" || which === "UnixStream")
    )
      return this.shutdownCall(e, callee);
    if (
      (callee.name === "localAddr" &&
        (which === "TcpListener" ||
          which === "TcpStream" ||
          which === "UdpSocket")) ||
      (callee.name === "peerAddr" &&
        (which === "TcpStream" || which === "UdpSocket"))
    )
      return this.addressCall(e, callee);
    if (which === "UdpSocket") return this.udpCall(e, callee);
    if (which === "TcpStream" && TCP_OPTIONS.includes(callee.name))
      return this.tcpOption(e, callee);
    if (which === "TaskGroup" && callee.name === "spawn")
      return this.interop().groupSpawn(e, callee);
    if (
      which === "AbortSignal" &&
      (callee.name === "addEventListener" || callee.name === ONABORT)
    )
      return this.abortListener(e, callee);
    // A wait may also take an AbortSignal, as its last argument.
    const sockets =
      callee.name === "accept" ||
      callee.name === "read" ||
      callee.name === "write";
    const waits =
      callee.name === "acquire" ||
      callee.name === "acquireMany" ||
      callee.name === "send" ||
      callee.name === "receive" ||
      sockets;
    const inStd =
      e.start >= STD_BASE ||
      stdModuleAt(this.ctx.tables().files, e.start) !== undefined;
    const count = blockArity(which, callee.name, inStd);
    if (count === undefined) {
      const key =
        which === "Semaphore"
          ? "expr.semaphoreNoMethod"
          : which === "Channel"
            ? "expr.channelNoMethod"
            : which === "AbortController"
              ? "expr.abortControllerNoMethod"
              : which === "AbortSignal"
                ? "expr.abortSignalNoMethod"
                : which === "TaskGroup"
                  ? "expr.taskGroupNoMethod"
                  : which === "TcpListener"
                    ? "expr.tcpListenerNoMethod"
                    : which === "UnixListener"
                      ? "expr.unixListenerNoMethod"
                      : which === "TcpStream"
                        ? "expr.tcpStreamNoMethod"
                        : which === "UnixStream"
                          ? "expr.unixStreamNoMethod"
                          : "expr.permitNoMethod";
      throw catalogued(
        "E0502",
        key,
        [this.typing().show(t), callee.name],
        callee.start,
        callee.end,
      );
    }
    if (this.receivers().linked(callee))
      throw unsupported(
        "unsupported.optionalChainsCallingNamedMethods",
        callee,
        [which],
      );
    const signalled = waits && e.args.length === count + 1;
    // `abort(reason?)`: the reason is a string, and may be left out.
    if (
      which === "AbortController" &&
      callee.name === "abort" &&
      e.args.length > 0
    ) {
      if (e.args.length > 1)
        throw catalogued("E0504", "expr.abortReasonArgs", [], e.start, e.end);
      this.reasonArgument(e.args[0]!, "'abort'");
      return { type: "void", what: "'abort'" };
    }
    if (e.args.length !== count && !signalled)
      throw catalogued(
        "E0504",
        count === 1
          ? waits
            ? "expr.oneArgOrSignal"
            : "expr.oneArg"
          : waits
            ? "expr.noArgsOrSignal"
            : "expr.noArgs",
        [callee.name],
        e.start,
        e.end,
      );
    if (signalled)
      this.interop().signalArgument(
        e.args[e.args.length - 1]!,
        `'${callee.name}'`,
      );
    // The std's own non-waiting send, which a promise's resolve and reject make.
    if (
      callee.name === "send" ||
      callee.name === "trySend" ||
      callee.name === "settle"
    ) {
      const held = this.typing().rec(t).of;
      const of = this.ctx.tables().typing.lowerKeepingBrands(held, true);
      this.ctx.expect(e.args[0]!, of);
      const given = this.ctx.value(e.args[0]!);
      this.ctx.coerceAs(
        e.args[0]!,
        given,
        of,
        "expr.argumentNotAssignable",
        [],
      );
    }
    if (callee.name === "available")
      return { type: "i64", what: "'available'" };
    // The tries never wait: 'tryAcquire' gives a Permit or null when no slot is free,
    // 'tryReceive' a value or null when none is waiting, and 'trySend' null once the value is in,
    // or the value back when the channel is full or closed, as Tokio's try_send gives it back.
    if (callee.name === "tryAcquire") {
      const permit = this.ctx.tables().typing.blockType("Permit");
      return {
        type: this.ctx.tables().typing.unionType([permit, "null"]),
        what: "'tryAcquire'",
      };
    }
    if (callee.name === "trySend" || callee.name === "tryReceive") {
      const of = this.ctx
        .tables()
        .typing.lowerKeepingBrands(this.ctx.typing().rec(t).of, true);
      return {
        type: this.ctx.tables().typing.unionType([of, "null"]),
        what: `'${callee.name}'`,
      };
    }
    // `acquireMany(slots)` waits for that many slots at once, under one Permit, and
    // `addPermits(slots)` adds slots.
    if (callee.name === "acquireMany" || callee.name === "addPermits") {
      this.ctx.expect(e.args[0]!, "i64");
      const given = this.ctx.value(e.args[0]!);
      this.ctx.coerceAs(e.args[0]!, given, "i64", "expr.semaphoreSlots", [
        callee.name,
      ]);
      if (callee.name === "addPermits")
        return { type: "void", what: "'addPermits'" };
    }
    // std's own TLS setup, `startTls(serverName, ca, alpn)` on a stream and `listenTls(cert, key)`
    // and `reloadTls(cert, key)` on a listener, giving why it failed, or an empty string;
    // `protocol()` gives what ALPN chose, and `tlsSession()` what the session agreed, as
    // `fsh_rt_tls_session` lays it out.
    if (callee.name === "protocol" || callee.name === "tlsSession")
      return { type: "string", what: `'${callee.name}'` };
    if (callee.name === "isQuiet")
      return { type: "boolean", what: "'isQuiet'" };
    if (
      callee.name === "startTls" ||
      callee.name === "listenTls" ||
      callee.name === "reloadTls"
    ) {
      for (const arg of e.args) {
        this.ctx.expect(arg, "string");
        const given = this.ctx.value(arg);
        this.ctx.coerceAs(arg, given, "string", "expr.takesStrings", [
          callee.name,
        ]);
      }
      return { type: "string", what: `'${callee.name}'` };
    }
    if (callee.name === "accept") {
      const gives: Type =
        which === "UnixListener"
          ? this.ctx.tables().typing.blockType("UnixStream")
          : "void";
      const error = this.interop().socketError(signalled);
      return {
        type: this.ctx
          .tables()
          .typing.leafFuture("accept", gives, error, signalled),
        what: "'accept'",
      };
    }
    // `read(max)` gives at most max bytes, and `write(bytes)` takes its bytes to send them all.
    if (callee.name === "read" || callee.name === "write") {
      const want =
        callee.name === "read"
          ? "i64"
          : this.ctx.tables().typing.arrayType("u8");
      this.ctx.expect(e.args[0]!, want);
      const given = this.ctx.value(e.args[0]!);
      this.ctx.coerceAs(
        e.args[0]!,
        given,
        want,
        callee.name === "read" ? "expr.readTakesCount" : "expr.writeTakesBytes",
        [],
      );
      const error = this.interop().socketError(signalled);
      return {
        type: this.ctx
          .tables()
          .typing.leafFuture(
            callee.name === "read" ? "read" : "write",
            "void",
            error,
            signalled,
          ),
        what: `'${callee.name}'`,
      };
    }
    if (callee.name === "abort") return { type: "void", what: "'abort'" };
    if (callee.name === "throwIfAborted") {
      const error = this.interop().abortError();
      this.ctx.raise(e, error, "'throwIfAborted'");
      return { type: "void", what: "'throwIfAborted'" };
    }
    if (callee.name === "close" || callee.name === "settle")
      return { type: "void", what: `'${callee.name}'` };
    const waited: "acquire" | "send" | "receive" =
      callee.name === "acquire" || callee.name === "acquireMany"
        ? "acquire"
        : callee.name === "send"
          ? "send"
          : "receive";
    const held = this.typing().rec(t).of;
    const of = this.ctx.tables().typing.lowerKeepingBrands(held, true);
    const error = signalled ? this.interop().abortError() : undefined;
    return {
      type: this.ctx.tables().typing.leafFuture(waited, of, error, signalled),
      what: `'${callee.name}'`,
    };
  }

  // A stream's `shutdown(how?)`: its "write" half by default, as Node's end() half-closes, or its
  // "read" half or "both", the stream itself staying open, as Rust's TcpStream::shutdown does. A
  // literal names a half or is refused here; any other string is checked when it runs.
  /** @throws {CompileError} */
  private shutdownCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } {
    if (this.receivers().linked(callee))
      throw unsupported("unsupported.optionalChainsCallingShutdown", callee);
    if (e.args.length > 1)
      throw catalogued("E0504", "expr.shutdownArgs", [], e.start, e.end);
    if (e.args.length === 1) {
      const arg: Ref<Expr> = e.args[0]!;
      if (
        arg.kind === "string" &&
        arg.value !== "read" &&
        arg.value !== "write" &&
        arg.value !== "both"
      )
        throw catalogued(
          "E0504",
          "expr.shutdownHalf",
          [arg.value],
          arg.start,
          arg.end,
        );
      this.ctx.expect(arg, "string");
      const given = this.ctx.value(arg);
      this.ctx.coerceAs(arg, given, "string", "expr.shutdownHow", []);
    }
    return { type: "void", what: "'shutdown'" };
  }

  // `localAddr()` on a listener, a stream or a UDP socket, and `peerAddr()` on a stream or a
  // connected UDP socket: the address as `{ host, port }`, or an IoError when the system has
  // none to give, as Rust's local_addr and peer_addr give an Err.
  /** @throws {CompileError} */
  private addressCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } {
    const what = `'${callee.name}'`;
    if (this.receivers().linked(callee))
      throw unsupported("unsupported.optionalChainsCallingNamed", callee, [
        callee.name,
      ]);
    if (e.args.length !== 0)
      throw catalogued("E0504", "expr.noArgs", [callee.name], e.start, e.end);
    const error = this.interop().ioError();
    this.ctx.raise(e, error, what);
    return { type: this.ctx.tables().typing.address(), what };
  }

  // A UdpSocket's `sendTo(bytes, host, port)`, `receiveFrom()`, `connect(host, port)`, `send(bytes)`
  // and `receive()`. Each but connect, which never waits, may take an AbortSignal last.
  /** @throws {CompileError} */
  private udpCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } {
    const name = callee.name;
    const what = `'${name}'`;
    if (UDP_OPTIONS.includes(name)) return this.udpOption(e, callee);
    const count: usize | undefined =
      name === "sendTo"
        ? 3
        : name === "connect"
          ? 2
          : name === "send"
            ? 1
            : name === "receiveFrom" || name === "receive"
              ? 0
              : undefined;
    if (count === undefined)
      throw catalogued(
        "E0502",
        "expr.udpNoMethod",
        [name],
        callee.start,
        callee.end,
      );
    if (this.receivers().linked(callee))
      throw unsupported(
        "unsupported.optionalChainsCallingUdpSocketMethods",
        callee,
      );
    const signalled = name !== "connect" && e.args.length === count + 1;
    const key =
      name === "sendTo"
        ? "expr.udpSendToArgs"
        : name === "connect"
          ? "expr.udpConnectArgs"
          : name === "send"
            ? "expr.udpSendArgs"
            : "expr.noArgsOrSignal";
    if (e.args.length !== count && !signalled)
      throw catalogued("E0504", key, [name], e.start, e.end);
    if (signalled)
      this.interop().signalArgument(e.args[e.args.length - 1]!, what);
    const sends = name === "sendTo" || name === "send";
    if (sends) {
      const bytes = this.ctx.tables().typing.arrayType("u8");
      this.ctx.expect(e.args[0]!, bytes);
      const given = this.ctx.value(e.args[0]!);
      this.ctx.coerceAs(e.args[0]!, given, bytes, "expr.sendTakesBytes", [
        what,
      ]);
    }
    if (name === "sendTo" || name === "connect") {
      const at: usize = name === "sendTo" ? 1 : 0;
      this.ctx.expect(e.args[at]!, "string");
      const host = this.ctx.value(e.args[at]!);
      this.ctx.coerceAs(e.args[at]!, host, "string", "expr.hostString", []);
      this.ctx.expect(e.args[at + 1]!, "i64");
      const port = this.ctx.value(e.args[at + 1]!);
      this.ctx.coerceAs(e.args[at + 1]!, port, "i64", "expr.portI64", []);
    }
    const method: "sendTo" | "udpConnect" | "receiveFrom" = sends
      ? "sendTo"
      : name === "connect"
        ? "udpConnect"
        : "receiveFrom";
    const gives =
      name === "receive" ? this.ctx.tables().typing.arrayType("u8") : "void";
    const error = this.interop().socketError(signalled);
    return {
      type: this.ctx
        .tables()
        .typing.leafFuture(method, gives, error, signalled),
      what,
    };
  }

  // A UdpSocket's options, set at once, each throwing an IoError the system gives:
  // `setBroadcast(on)`, `setMulticastTtl(hops)`, `setMulticastLoop(on)`, and
  // `joinMulticast(group, iface?)` and `leaveMulticast(group, iface?)`.
  /** @throws {CompileError} */
  private udpOption(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } {
    const name = callee.name;
    const what = `'${name}'`;
    if (this.receivers().linked(callee))
      throw unsupported(
        "unsupported.optionalChainsCallingUdpSocketMethods",
        callee,
      );
    const group = name === "joinMulticast" || name === "leaveMulticast";
    const want: Type = group
      ? "string"
      : name === "setMulticastTtl"
        ? "i64"
        : "boolean";
    const usage = group
      ? "expr.udpGroupAddress"
      : name === "setMulticastTtl"
        ? "expr.udpTtl"
        : "expr.udpFlag";
    if (group ? e.args.length < 1 || e.args.length > 2 : e.args.length !== 1)
      throw catalogued(
        "E0504",
        group
          ? "expr.udpGroupArgs"
          : name === "setMulticastTtl"
            ? "expr.udpTtlArgs"
            : "expr.udpFlagArgs",
        [name],
        e.start,
        e.end,
      );
    for (const arg of e.args) {
      this.ctx.expect(arg, want);
      const given = this.ctx.value(arg);
      this.ctx.coerceAs(arg, given, want, usage, [name]);
    }
    const error = this.interop().ioError();
    this.ctx.raise(e, error, what);
    return { type: "void", what };
  }

  // A TcpStream's option, set at once, as Node's net.Socket takes them: `setNoDelay(on = true)`,
  // which every connection has on from the start, where Node's `net.Socket` has it off,
  // `setKeepAlive(on = false, initialDelay = 0)` with the delay in milliseconds, and
  // `setReadTimeout(ms)` and `setWriteTimeout(ms)`, 0 for none, after which a read or write waiting
  // that long fails with an IoError, as Rust's set_read_timeout makes it. A failure raises an IoError.
  /** @throws {CompileError} */
  private tcpOption(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } {
    const name = callee.name;
    const what = `'${name}'`;
    if (this.receivers().linked(callee))
      throw unsupported(
        "unsupported.optionalChainsCallingTcpStreamMethods",
        callee,
      );
    const timeout = name === "setReadTimeout" || name === "setWriteTimeout";
    const wants: Type[] = timeout
      ? ["i64"]
      : name === "setKeepAlive"
        ? ["boolean", "i64"]
        : ["boolean"];
    const usage = timeout
      ? "expr.tcpTimeout"
      : name === "setKeepAlive"
        ? "expr.tcpKeepAlive"
        : "expr.tcpNoDelay";
    if (e.args.length > wants.length || (timeout && e.args.length === 0))
      throw catalogued(
        "E0504",
        timeout
          ? "expr.tcpTimeoutArgs"
          : name === "setKeepAlive"
            ? "expr.tcpKeepAliveArgs"
            : "expr.tcpNoDelayArgs",
        [name],
        e.start,
        e.end,
      );
    for (let i: usize = 0; i < e.args.length; i++) {
      const arg: Ref<Expr> = e.args[i]!;
      const want = wants[i]!;
      this.ctx.expect(arg, want);
      const given = this.ctx.value(arg);
      this.ctx.coerceAs(arg, given, want, usage, [name]);
    }
    const error = this.interop().ioError();
    this.ctx.raise(e, error, what);
    return { type: "void", what };
  }

  // `AbortSignal.timeout(ms)`: a new signal that aborts itself after ms milliseconds. And
  // `AbortSignal.any(signals)`: one that aborts with the first of them, each lent to it.
  /** @throws {CompileError} */
  signalStatic(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } {
    if (callee.name === "any") return this.signalAny(e);
    // `AbortSignal.abort(reason?)`: a signal aborted already.
    if (callee.name === "abort") {
      if (e.args.length > 1)
        throw catalogued(
          "E0504",
          "expr.abortSignalAbortArgs",
          [],
          e.start,
          e.end,
        );
      if (e.args.length > 0)
        this.reasonArgument(e.args[0]!, "'AbortSignal.abort'");
      return {
        type: this.ctx.tables().typing.blockType("AbortSignal"),
        what: "'AbortSignal.abort'",
      };
    }
    if (callee.name !== "timeout")
      throw catalogued(
        "E0502",
        "expr.abortSignalNoStatic",
        [callee.name],
        callee.start,
        callee.end,
      );
    // The std library's own code, its modules included, is compiled whatever main is; a sync main
    // never reaches it.
    if (!this.ctx.st.runtime && !this.interop().fromStd(e.start))
      throw catalogued(
        "E0301",
        "expr.abortSignalTimeoutAsync",
        [],
        e.start,
        e.end,
      );
    if (e.args.length !== 1)
      throw catalogued(
        "E0504",
        "expr.abortSignalTimeoutArgs",
        [],
        e.start,
        e.end,
      );
    this.ctx.expect(e.args[0]!, "i64");
    const t = this.ctx.value(e.args[0]!);
    this.ctx.coerceAs(e.args[0]!, t, "i64", "expr.abortTimeoutMillis", []);
    return {
      type: this.ctx.tables().typing.blockType("AbortSignal"),
      what: "'AbortSignal.timeout'",
    };
  }

  // `signal.addEventListener("abort", f)` and `signal.onabort = f`: f runs once as the signal
  // aborts, on whichever thread aborts it, so it owns everything it uses.
  /** @throws {CompileError} */
  private abortListener(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } {
    const handler = callee.name === ONABORT;
    const what = handler ? "'onabort'" : "'addEventListener'";
    if (this.receivers().linked(callee))
      throw unsupported(
        "unsupported.optionalChainsCallingAbortSignalMethods",
        callee,
      );
    if (!handler) {
      if (e.args.length !== 2)
        throw catalogued("E0504", "expr.abortListenerArgs", [], e.start, e.end);
      const event: Ref<Expr> = e.args[0]!;
      if (event.kind !== "string" || event.value !== "abort")
        throw catalogued(
          "E0504",
          "expr.abortListenerEvent",
          [],
          event.start,
          event.end,
        );
      this.ctx.value(event);
    }
    const listener: Ref<Expr> = e.args[e.args.length - 1]!;
    const signature = this.ctx.tables().typing.functionType([], [], "void");
    const fn = this.ctx.tables().typing.callableType(signature);
    this.ctx.expect(listener, fn);
    const given = this.ctx.value(listener);
    const blocker = this.interop().unsent(given);
    if (blocker !== undefined)
      throw catalogued(
        "E0303",
        "expr.abortListenerSent",
        [
          handler ? "onabort" : "addEventListener",
          this.ctx.typing().show(blocker),
        ],
        listener.start,
        listener.end,
      );
    this.ctx.coerceAs(listener, given, fn, "expr.abortListenerType", [what]);
    return { type: "void", what };
  }

  // An abort's reason: a string.
  /** @throws {CompileError} */
  private reasonArgument(this: Mut<this>, x: Ref<Expr>, what: string): void {
    this.ctx.expect(x, "string");
    const given = this.ctx.value(x);
    this.ctx.coerceAs(x, given, "string", "expr.abortReason", [what]);
  }

  // A literal list lends each signal, as a wait's is, so 'req.signal' stays the request's.
  /** @throws {CompileError} */
  private signalAny(
    this: Mut<this>,
    e: Ref<Call>,
  ): { type: Type; what: string } {
    if (e.args.length !== 1)
      throw catalogued("E0504", "expr.signalAnyArgs", [], e.start, e.end);
    return this.signalsOf(e.args[0]!);
  }

  /** @throws {CompileError} */
  private signalsOf(
    this: Mut<this>,
    list: Ref<Expr>,
  ): { type: Type; what: string } {
    const signal = this.ctx.tables().typing.blockType("AbortSignal");
    if (list.kind === "array") {
      for (const x of list.elements) {
        if (x === undefined)
          throw catalogued(
            "E0504",
            "expr.signalAnyListed",
            [],
            list.start,
            list.end,
          );
        if (x.kind === "spread")
          throw catalogued("E0504", "expr.signalAnyListed", [], x.start, x.end);
        this.interop().signalArgument(x, "'AbortSignal.any'");
      }
    } else {
      const given = this.ctx.value(list);
      const signals = this.ctx.tables().typing.arrayType(signal);
      const wanted = this.ctx.tables().typing.refType(signals, false);
      this.ctx.coerceAs(list, given, wanted, "expr.abortAnySignals", []);
    }
    return { type: signal, what: "'AbortSignal.any'" };
  }

  // `TcpListener.bind(host, port)` and `TcpStream.connect(host, port)`, and the Unix ones taking a
  // socket path: futures the async runtime's reactor completes, throwing an `IoError` when the
  // system says no. std's own `TcpListener.unix(path)` and `TcpStream.unix(path)` give a socket on a
  // path typed as TCP's, so serve and fetch share their HTTP code.
  /** @throws {CompileError} */
  // A value read and coerced to `to`, the catalog's message `key` when it doesn't fit.
  /** @throws {CompileError} */
  coerceValue(this: Mut<this>, e: Ref<Expr>, to: Type, key: string): void {
    const given = this.ctx.value(e);
    this.ctx.coerceAs(e, given, to, key, []);
  }

  // An array literal takes a declared element type, each element meeting it.
  /** @throws {CompileError} */
  literalArray(this: Mut<this>, e: Ref<Expr>, type: Type, to: Type): boolean {
    // Meeting a union, it takes the union's one array member, and then joins the union.
    const tr = recOf(this.typing(), to);
    let members: Type[] = [];
    if (tr !== undefined && tr.kind === "union")
      for (const m of tr.members)
        if (isArray(this.typing(), m)) members.push(m);
    if (
      e.kind === "array" &&
      isArray(this.typing(), type) &&
      members.length === 1 &&
      this.literalArray(e, type, members[0]!)
    ) {
      this.ctx.coerce(e, members[0]!, to, "");
      return true;
    }
    if (
      e.kind !== "array" ||
      !isArray(this.typing(), type) ||
      !isArray(this.typing(), to) ||
      type === to
    )
      return false;
    // Each element meets the declared type afresh, replacing how it met the literal's own.
    const element = this.typing().rec(to as ArrayType).element;
    for (const x of e.elements) {
      if (x === undefined) continue;
      this.ctx.coercions().delete(x);
      this.ctx.coerceAs(
        x,
        this.ctx.held().types.get(x)!,
        element,
        "expr.typeNotAssignable",
        [],
      );
    }
    this.ctx.types().set(e, to);
    return true;
  }

  // Whether an expression reaches into a variable or `this`, rather than being a temporary.
  rooted(this: Mut<this>, given: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.rootedNow(now) : this.rootedNow(given);
  }

  private rootedNow(this: Mut<this>, e: Ref<Expr>): boolean {
    if (e.kind === "nonNull" && redundantBang(e)) return this.rooted(e.expr);
    if (e.kind === "member" && !this.ctx.held().calls.has(e))
      return this.rooted(e.object);
    if (e.kind === "index" && this.receivers().element(e))
      return this.rooted(e.object);
    return (
      e.kind === "this" ||
      (e.kind === "ident" && this.ctx.lookup(e.name, undefined) !== undefined)
    );
  }
}

// The names a JSX form's fields submit, as the parser's mark lists them after its first three
// arguments: a hidden input's after the null, the others before it.
function linkFields(args: Ref<Expr[]>, hidden: boolean): LinkField[] {
  let out: LinkField[] = [];
  let past = false;
  for (let i: usize = 3; i < args.length; i++) {
    const x: Ref<Expr> = args[i]!;
    if (x.kind === "null") past = true;
    else if (x.kind === "string" && past === hidden)
      out.push({ name: x.value, start: x.start, end: x.end });
  }
  return out;
}
