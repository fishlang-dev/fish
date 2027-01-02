import { shownName } from "./classes.fsh";
import { SOA_ARRAY_METHODS, soaElementClass } from "./soa.fsh";
import { catalogued, CompileError } from "./diag.fsh";
import { didYouMean } from "./suggest.fsh";
import {
  parseExpression,
  type Expr,
  type ObjectProp,
  type Pattern,
  type Span,
  type Stmt,
  type TypeNode,
} from "./parser.fsh";
import { forEachChild, type AnyNode } from "./walk.fsh";
import { made } from "./match.fsh";
import { category, literalValue } from "./narrow.fsh";
import { fields } from "./resolve.fsh";
import {
  integerInfo,
  isFloat,
  isInteger,
  isNumeric,
  typedSize,
  type TypedName,
  type Typing,
} from "./typing.fsh";
import type {
  ArrayType,
  LiteralType,
  Integer,
  ClosureType,
  Field,
  FutureType,
  ObjectType,
  RegexType,
  Type,
} from "./typing.fsh";
import { unsupported } from "./unsupported.fsh";
import { knownText } from "./regex.fsh";
import {
  BUFFER_ENCODINGS,
  BUFFER_REFUSED,
  BUFFER_STATICS,
  JSON_OMIT_NAME,
  JSON_VALUE_NAME,
  STD_BASE,
} from "./std.fsh";
import { nextId, NodeMap, respanExpr } from "./nodes.fsh";
import {
  cloneExpr,
  cloneStmt,
  cloneTypeNode,
  idOfExpr,
} from "./rebuild.fsh";
import { simdTypeNamed } from "./typing.fsh";
import {
  FIXED_METHODS,
  ARRAY_METHODS,
  BUFFER_METHODS,
  BUFFER_WIDTHS,
  BUFFER_WRITE_WIDTHS,
  BYTE_DECODERS,
  BYTE_METHODS,
  CALLBACK_METHODS,
  CHANGING_METHODS,
  COPYING_METHODS,
  type Call,
  type Context,
  type Elements,
  I64_MAX,
  ITERATORS,
  MUT_ITERATORS,
  MATH_FLOAT,
  MUT_ARRAY_ALLOWED,
  NUMBER_PREDICATES,
  PREDICATES,
  READING_METHODS,
  REGEX_FLAGS,
  REGEX_METHODS,
  SEARCHES,
  SUBARRAY_WRITES,
  arity,
  brandBase,
  writtenEmpty,
  bufferArity,
  callNode,
  cloneTypeNodes,
  holeText,
  integerMethod,
  isArray,
  isFixed,
  isRefType,
  keyText,
  kindOf,
  placeRoot,
  rawStrings,
  rawTemplate,
  recOf,
  regexStringType,
  stringLike,
  stringMethods,
  tuplePartsNow,
  typedElement,
  voidStands,
} from "./context.fsh";
import { Expecting } from "./expecting.fsh";
import { isGetter, Receivers } from "./receivers.fsh";
import { Interop } from "./interop.fsh";
import { Builtins } from "./builtins.fsh";
import { Calls } from "./calls.fsh";
import { Coercion } from "./coercion.fsh";
import { lookedAt, testsDyns } from "./unions.fsh";
import type { Arenas, Instance, InstanceId, Narrowing } from "./arenas.fsh";

// What each explicit panic says before its message.
export const PANICS: Record<string, string> = {
  panic: "",
  todo: "not yet implemented",
  unreachable: "internal error: entered unreachable code",
};

// The methods that change an array where it is.
const CHANGES_ARRAY = new Set([
  "push",
  "pop",
  "sort",
  "shift",
  "unshift",
  "splice",
  "reverse",
  "fill",
  "copyWithin",
  "reserve",
  "shrinkToFit",
]);

// Methods of std's values: strings and regexes, arrays and their callbacks, tuples, numbers,
// JSON, `Math`, dates, typed arrays and buffers.
export class Library<C extends Context> {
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

  builtins(this: Mut<this>): Builtins<C> {
    return new Builtins(this.ctx);
  }

  calls(this: Mut<this>): Calls<C> {
    return new Calls(this.ctx);
  }

  coercion(this: Mut<this>): Coercion<C> {
    return new Coercion(this.ctx);
  }

  // `String.fromCharCode(...units)` and `String.fromCodePoint(...points)`: the arguments, spreads
  // of arrays among them, become one array of `u16` or `u32`.
  /** @throws {CompileError} */
  stringStatic(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } {
    if (callee.name === "raw") return this.rawCall(e);
    if (callee.name !== "fromCharCode" && callee.name !== "fromCodePoint")
      throw catalogued(
        "E0502",
        "expr.stringStaticNoMember",
        [callee.name],
        callee.start,
        callee.end,
      );
    if (e.typeArgs.length > 0)
      throw catalogued(
        "E0106",
        "expr.noTypeArgs",
        [`String.${callee.name}`],
        e.start,
        e.end,
      );
    if (e.args.length === 1 && this.ctx.view().stringBuilds.has(e))
      return this.stringBuilt(e, callee.name, e.args[0]!);
    const at =
      e.args.length > 0
        ? { start: e.args[0]!.start, end: e.args[e.args.length - 1]!.end }
        : { start: e.end, end: e.end };
    let elements: Elements = [];
    for (const a of e.args) elements.push(cloneExpr(a));
    const gathered: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "array",
      elements,
      start: at.start,
      end: at.end,
    };
    return this.stringBuilt(e, callee.name, gathered);
  }

  // `String.fromCharCode` and `fromCodePoint` over the array of units or points they gather.
  /** @throws {CompileError} */
  private stringBuilt(
    this: Mut<this>,
    e: Ref<Call>,
    name: string,
    gathered: Ref<Expr>,
  ): { type: Type; what: string } {
    const each: Type = name === "fromCharCode" ? "u16" : "u32";
    const many = this.ctx.tables().typing.arrayType(each);
    this.ctx.expect(gathered, many);
    const t = this.ctx.value(gathered);
    this.ctx.coerceAs(
      gathered,
      t,
      many,
      name === "fromCharCode" ? "expr.stringFromU16" : "expr.stringFromU32",
      [name],
    );
    const tables = this.ctx.tables();
    const made = tables.rewrites.replace(e, {
      ...e,
      args: [cloneExpr(gathered)],
    });
    this.ctx
      .tables()
      .stringBuilds.setId(
        made.id,
        name === "fromCharCode" ? "units" : "points",
      );
    return { type: "string", what: `'String.${name}'` };
  }

  // `String.raw({ raw: ["a", "b"] }, x)`: the strings with the values between them, as the tag
  // gives them, missing values empty as in JavaScript.
  /** @throws {CompileError} */
  private rawCall(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.typeArgs.length > 0)
      throw catalogued("E0106", "expr.stringRawTypeArgs", [], e.start, e.end);
    const strings = e.args.length > 0 ? rawStrings(e.args[0]!) : undefined;
    if (strings === undefined) {
      const at =
        e.args.length > 0
          ? { start: e.args[0]!.start, end: e.args[0]!.end }
          : { start: e.start, end: e.end };
      throw catalogued("E0504", "expr.stringRawCalled", [], at.start, at.end);
    }
    // JavaScript evaluates the values it drops, so a value past the last string is refused rather than left out.
    const allowed = strings.length > 0 ? strings.length - 1 : 0;
    if (e.args.length - 1 > allowed)
      throw catalogued(
        "E0504",
        "expr.stringRawValues",
        [`${strings.length}`, `${allowed}`],
        e.args[allowed + 1]!.start,
        e.args[e.args.length - 1]!.end,
      );
    let values: Expr[] = [];
    for (let i: usize = 1; i < e.args.length; i++) {
      if (e.args[i]!.kind === "spread")
        throw catalogued(
          "E0504",
          "expr.stringRawSpread",
          [],
          e.args[i]!.start,
          e.args[i]!.end,
        );
      values.push(cloneExpr(e.args[i]!));
    }
    const made = this.ctx
      .tables()
      .rewrites.replace(
        e,
        rawTemplate(strings, values, { start: e.start, end: e.end }),
      );
    return { type: this.ctx.typeOf(made), what: "'String.raw'" };
  }

  // A call of one of a string's methods, which takes its arguments as the method's parameters.
  /** @throws {CompileError} */
  stringCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    receiver: Type,
  ): { type: Type; what: string } {
    const linked = this.receivers().linked(callee);
    this.receivers().text(callee.object, receiver, linked);
    // A method that may take a regex looks at its first argument to see which it was given.
    let first: Type | undefined = undefined;
    if (REGEX_METHODS.has(callee.name) && e.args.length > 0) {
      const source = this.stringPattern(callee.name, e.args[0]!);
      if (source === undefined) first = this.ctx.value(e.args[0]!);
      else {
        const regex = this.ctx
          .tables()
          .rewrites.replaceAt(idOfExpr(e.args[0]!), {
            id: idOfExpr(e.args[0]!),
            kind: "regex",
            pattern: source,
            flags: callee.name === "matchAll" ? "g" : "",
            start: e.args[0]!.start,
            end: e.args[0]!.end,
          });
        first = this.ctx.value(regex);
      }
    }
    const rx = first === undefined ? undefined : this.asRegex(first);
    if (rx !== undefined) {
      const other = this.ctx.tables().typing.lower(first!) !== rx;
      return this.regexStringCall(e, callee, rx, other);
    }
    if (
      first !== undefined &&
      stringMethods(this.ctx.tables().typing)[callee.name] === undefined
    )
      throw catalogued(
        "E0508",
        "expr.regexFromString",
        [callee.name, callee.name === "matchAll" ? "g" : ""],
        e.args[0]!.start,
        e.args[0]!.end,
      );
    // `concat` takes any number of strings, as `+` joins them.
    if (callee.name === "concat") {
      for (const a of e.args) {
        if (a.kind === "spread")
          throw catalogued("E0801", "expr.concatSpread", [], a.start, a.end);
        const t = this.ctx.value(a);
        const lowered = this.ctx.tables().typing.lower(t);
        if (!stringLike(this.ctx.tables().typing, lowered))
          throw catalogued(
            "E0504",
            "expr.concatTakesStrings",
            [this.typing().show(t)],
            a.start,
            a.end,
          );
        this.ctx.coerce(a, t, "string", "");
      }
      return { type: "string", what: "'concat'" };
    }
    const method = stringMethods(this.ctx.tables().typing)[callee.name];
    if (method === undefined)
      throw catalogued(
        "E0502",
        "expr.stringNoMethod",
        [
          callee.name,
          didYouMean(
            callee.name,
            Object.keys(stringMethods(this.ctx.tables().typing)),
          ),
        ],
        callee.start,
        callee.end,
      );
    const [params, returns, required] = method;
    if (callee.name === "localeCompare" && e.args.length > 1)
      throw new CompileError(
        "E0504",
        "'localeCompare' takes 1 argument: Fish orders strings by UTF-16 code units in every locale, so it takes no locales or options",
        e.start,
        e.end,
      );
    if (e.args.length < required || e.args.length > params.length) {
      const one = params.length === 1;
      const key =
        required === params.length
          ? one
            ? "expr.takesArg"
            : "expr.takesArgs"
          : one
            ? "expr.takesArgOr"
            : "expr.takesArgsOr";
      throw catalogued(
        "E0504",
        key,
        [callee.name, `${required}`, `${params.length}`],
        e.start,
        e.end,
      );
    }
    for (let i: usize = 0; i < e.args.length; i++) {
      const t =
        i === 0 && first !== undefined ? first : this.ctx.value(e.args[i]!);
      this.ctx.coerceAs(
        e.args[i]!,
        t,
        params[i]!,
        "expr.argumentNotAssignable",
        [],
      );
    }
    return { type: returns, what: `'${callee.name}'` };
  }

  // `match`, `matchAll` and `search` read a string literal as a regex's source, as JavaScript's
  // `new RegExp(s)` would, with `g` for `matchAll`; the caller replaces the literal by that regex.
  private stringPattern(
    this: Ref<this>,
    name: string,
    arg: Ref<Expr>,
  ): string | undefined {
    if (name !== "match" && name !== "matchAll" && name !== "search")
      return undefined;
    return arg.kind === "string"
      ? arg.value
      : arg.kind === "template" && arg.exprs.length === 0
        ? arg.quasis[0]!
        : undefined;
  }

  // A string method taking a regex: `g` decides whether \`replace\`, \`match\` and \`split\` use
  // every match or the first, and \`matchAll\` and \`replaceAll\` need it, as JavaScript requires.
  /** @throws {CompileError} */
  private regexStringCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    rx: RegexType,
    generic: boolean,
  ): { type: Type; what: string } {
    const name = callee.name;
    const what = `'${name}'`;
    const global = this.typing().rec(rx).flags.includes("g");
    const typed = this.typing().rec(rx).any === undefined || generic;
    if (e.optional || callee.optional)
      throw catalogued(
        "E0508",
        "expr.regexCallOptional",
        [what],
        e.start,
        e.end,
      );
    const most: usize =
      name === "search" || name === "match" || name === "matchAll" ? 1 : 2;
    if (
      e.args.length > most ||
      (name.startsWith("replace") && e.args.length < 2)
    ) {
      throw catalogued(
        "E0508",
        name.startsWith("replace")
          ? "expr.regexReplaceArgs"
          : name === "split"
            ? "expr.regexSplitArgs"
            : "expr.regexOneArg",
        [what],
        e.start,
        e.end,
      );
    }
    if (typed && (name === "matchAll" || name === "replaceAll") && !global)
      throw catalogued(
        "E0508",
        "expr.regexNeedsGlobal",
        [what],
        e.args[0]!.start,
        e.args[0]!.end,
      );
    if (name === "split" && e.args.length > 1) {
      const t = this.ctx.read(e.args[1]!);
      if (
        t !== "i64" &&
        t !== "usize" &&
        !this.ctx.takesNumber(e.args[1]!, "i64")
      )
        throw catalogued(
          "E0504",
          "expr.limitI64",
          [this.typing().show(t)],
          e.args[1]!.start,
          e.args[1]!.end,
        );
    }
    if (name.startsWith("replace")) this.replacement(e, rx, typed, what);
    this.ctx.tables().regexStringCalls.setId(e.id, name);
    return {
      type: regexStringType(this.ctx.tables().typing, name, rx, !typed),
      what,
    };
  }

  // What replaces each match: a string with $ patterns, or an arrow function given the match,
  // each capture, the offset, the string and, when the pattern names them, the groups.
  /** @throws {CompileError} */
  private replacement(
    this: Mut<this>,
    e: Ref<Call>,
    rx: RegexType,
    typed: boolean,
    what: string,
  ): Type {
    return this.replacementBy(e.args[1]!, rx, typed, what, e);
  }

  /** @throws {CompileError} */
  private replacementBy(
    this: Mut<this>,
    given: Ref<Expr>,
    rx: RegexType,
    _typed: boolean,
    _what: string,
    _call: Ref<Call>,
  ): Type {
    if (given.kind !== "arrow") {
      const t = this.ctx.read(given);
      if (!stringLike(this.ctx.tables().typing, t))
        throw catalogued(
          "E0508",
          "expr.replacementKind",
          [this.typing().show(t)],
          given.start,
          given.end,
        );
      // With named groups, $<name> must name one, as JavaScript's early check would if it had one.
      let names = new Set<string>();
      const captures = this.typing().rec(rx).captures;
      for (const c of captures) if (c.name !== undefined) names.add(c.name);
      if (given.kind === "string" && names.size > 0) {
        for (const m of given.value.matchAll(/\$\$|\$<([^>]*)>/g)) {
          const group = m[1];
          if (group !== undefined && !names.has(group))
            throw catalogued(
              "E0508",
              "expr.regexNoGroup",
              [`${group}`, `${m[0]}`, didYouMean(group, names)],
              given.start,
              given.end,
            );
        }
      }
      if (t !== "string") this.ctx.coerce(given, t, "string", "");
      return "string";
    }
    const match = this.ctx.tables().typing.matchType(rx);
    const groups = this.typing().field(match, "groups")?.type;
    let params: Type[] = ["string"];
    const elements = this.typing().elementsOf(match);
    for (let i: usize = 1; i < elements.length; i++) params.push(elements[i]!);
    params.push("i64");
    params.push("string");
    if (groups !== undefined)
      params.push(this.ctx.tables().typing.refType(groups, false));
    let names: string[] = ["match"];
    const count = this.typing().rec(rx).captures.length;
    for (let i: usize = 0; i < count; i++) names.push(`p${i + 1}`);
    names.push("offset");
    names.push("string");
    if (groups !== undefined) names.push("groups");
    if (given.params.length > params.length)
      throw catalogued(
        "E0508",
        "expr.replacerGiven",
        [names.join(", ")],
        given.params[params.length]!.start,
        given.params[params.length]!.end,
      );
    const fn = this.ctx
      .tables()
      .typing.functionType(names.slice(), params.slice(), "string");
    this.ctx.expect(given, fn);
    const called = this.ctx.value(given);
    const c = recOf(this.typing(), called);
    if (c?.kind !== "closure")
      throw catalogued(
        "E0508",
        "expr.replacementKindOnly",
        [],
        given.start,
        given.end,
      );
    const takes = c.params.slice();
    const returns = c.returns;
    this.interop().runsOften(
      called as ClosureType,
      "replace",
      "its function once per match",
      given,
    );
    for (let i: usize = 0; i < takes.length; i++) {
      if (i < given.params.length)
        this.interop().passedExactly(
          "replace",
          params[i]!,
          takes[i]!,
          given.params[i]!,
          given.params[i]!,
        );
      else
        this.interop().passedExactly(
          "replace",
          params[i]!,
          takes[i]!,
          undefined,
          given,
        );
    }
    if (!this.ctx.tables().typing.fits(returns, "string"))
      throw catalogued(
        "E0508",
        "expr.replacerGives",
        [this.typing().show(returns)],
        given.start,
        given.end,
      );
    return "string";
  }

  // An array's method: `push` moves a value in at the end; `pop` takes the last one out, or
  // gives an empty Option. Both change the array.
  /** @throws {CompileError} */
  arrayCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    array: ArrayType,
  ): { type: Type; what: string } {
    const typed = this.ctx.tables().typing.typedName(array);
    if (
      typed !== undefined &&
      (callee.name === "subarray" || callee.name === "set")
    )
      this.ctx.exprsState.once.add(callee.object.id);
    // `subarray` is a copy, as `slice` is: a typed array owns its elements, so a write to it
    // doesn't reach the array it came from.
    // Its positions, like set's offset, may be an `i64` or a `usize`, as JavaScript code holding
    // positions in either ports as written.
    if (typed !== undefined && callee.name === "subarray") {
      const id = nextId(this.ctx.tables().ids);
      let args: Expr[] = [];
      for (const a of e.args) args.push(this.builtins().arrayLength(a, false));
      const slice: Expr = { ...callee, id, name: "slice" };
      const made = this.expecting().become(e, { ...e, callee: slice, args });
      const from = this.receivers().placeText(callee.object);
      this.ctx.exprsState.subarrays.setId(made.id, from);
      return this.receivers().callMade(made);
    }
    if (
      typed === "Buffer" &&
      (BUFFER_METHODS.has(callee.name) ||
        BUFFER_WIDTHS.has(callee.name) ||
        BUFFER_WRITE_WIDTHS.has(callee.name) ||
        this.bufferSearch(e, callee))
    )
      return this.bufferCall(e, callee);
    if (typed === "Buffer" && BUFFER_REFUSED.has(callee.name))
      throw catalogued(
        "E0801",
        "expr.bufferMethodUnsupported",
        [callee.name],
        callee.start,
        callee.end,
      );
    if (SUBARRAY_WRITES.has(callee.name))
      this.ctx.readOnlySubarray(callee.object);
    // `set(source, offset?)` copies the source's elements in at the offset. The source comes
    // first, so one made from the target, as in `a.set(a.subarray(0, 3), 1)`, is made before the
    // target is borrowed to change; the target itself as the source is copied first.
    if (typed !== undefined && callee.name === "set") {
      if (e.args.length < 1 || e.args.length > 2)
        throw catalogued("E0504", "expr.typedSetArgs", [], e.start, e.end);
      const at = { start: e.start, end: e.end };
      const written: Ref<Expr> = e.args[0]!;
      const root = placeRoot(written);
      const same = root !== undefined && root === placeRoot(callee.object);
      const source: Expr = same
        ? {
            id: nextId(this.ctx.tables().ids),
            kind: "call",
            callee: {
              id: nextId(this.ctx.tables().ids),
              kind: "member",
              object: cloneExpr(written),
              name: "slice",
              optional: false,
              ...at,
            },
            args: [],
            typeArgs: [],
            optional: false,
            ...at,
          }
        : cloneExpr(written);
      this.ctx.expect(source, array);
      const helper =
        typed === "Float16Array"
          ? "array typed set f16"
          : `array typed set ${typedElement(this.typing(), this.typing().rec(array).element)}`;
      const offset =
        e.args.length > 1
          ? this.builtins().arrayLength(e.args[1]!, false)
          : this.coercion().intAt(0n, at);
      const bytes = this.coercion().intAt(BigInt(typedSize(typed)), at);
      const call = this.builtins().typedCall(
        helper,
        [source, cloneExpr(callee.object), offset, bytes],
        at,
      );
      const made = this.expecting().become(e, call);
      return this.receivers().callMade(made);
    }
    // `toString()` is `join()`: the elements joined with commas, as JavaScript writes an array.
    if (callee.name === "toString" && typed !== "Buffer") {
      if (e.args.length > 0)
        throw catalogued("E0504", "expr.noArgs", [callee.name], e.start, e.end);
      const join: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "member",
        object: cloneExpr(callee.object),
        name: "join",
        optional: false,
        start: callee.start,
        end: callee.end,
      };
      const none: Expr[] = [];
      const joined: Expr = { ...e, callee: join, args: none };
      const made = this.ctx.tables().rewrites.replace(e, joined);
      return this.receivers().callMade(made);
    }
    const soaCls = soaElementClass(this.typing(), array);
    if (soaCls !== undefined) {
      if (callee.name === "col") {
        if (e.args.length !== 1)
          throw catalogued(
            "E0504",
            "expr.soaColArg",
            [this.typing().show(soaCls)],
            e.start,
            e.end,
          );
        const arg0: Ref<Expr> = e.args[0]!;
        if (arg0.kind !== "string")
          throw catalogued(
            "E0504",
            "expr.soaColArg",
            [this.typing().show(soaCls)],
            e.start,
            e.end,
          );
        const fieldName = arg0.value;
        const field = this.typing().field(soaCls, fieldName);
        if (field === undefined) {
          const names = this.typing()
            .storedFields(soaCls)
            .map((f) => f.name);
          throw catalogued(
            "E0502",
            "expr.noProperty",
            [
              fieldName,
              this.typing().show(soaCls),
              didYouMean(fieldName, names),
            ],
            e.args[0]!.start,
            e.args[0]!.end,
          );
        }
        const colArr = this.ctx.tables().typing.arrayType(field.type);
        this.expecting().borrowsAt(e, [cloneExpr(callee.object)]);
        return {
          type: this.ctx.tables().typing.refType(colArr, false),
          what: "'col'",
        };
      }
      if (!SOA_ARRAY_METHODS.has(callee.name)) {
        if (!ARRAY_METHODS.has(callee.name))
          throw catalogued(
            "E0502",
            "expr.arrayNoMethod",
            [callee.name, didYouMean(callee.name, [...SOA_ARRAY_METHODS])],
            callee.start,
            callee.end,
          );
        throw catalogued(
          "E0801",
          "expr.soaMethodUnsupported",
          [callee.name, this.typing().show(array)],
          callee.start,
          callee.end,
        );
      }
    }
    if (!ARRAY_METHODS.has(callee.name))
      throw catalogued(
        "E0502",
        "expr.arrayNoMethod",
        [callee.name, didYouMean(callee.name, [...ARRAY_METHODS])],
        callee.start,
        callee.end,
      );
    // `entries()` and `values()` over `Mut<T>[]` lend each element on, borrowing the array.
    const each = this.typing().rec(array).element;
    const lends =
      MUT_ITERATORS[callee.name] !== undefined &&
      isRefType(this.typing(), each) &&
      this.typing().rec(each).mutable;
    // Any other method would hand out a second copy of a mutable reference the array keeps.
    if (
      !MUT_ARRAY_ALLOWED.has(callee.name) &&
      !lends &&
      this.typing().holdsMut(this.typing().rec(array).element)
    )
      throw unsupported(
        "unsupported.callsOnArraysOfMutableReferences",
        callee,
        [callee.name],
      );
    // A method written as a call of the prelude's helpers takes the array as an argument, which
    // a link can't hand it.
    const helped =
      typed !== undefined ||
      ITERATORS[callee.name] !== undefined ||
      BYTE_METHODS[callee.name] !== undefined ||
      SEARCHES[callee.name] !== undefined;
    if (this.receivers().linked(callee) && helped)
      throw unsupported(
        typed !== undefined
          ? "unsupported.optionalChainsCallingNamedOnTypedArrays"
          : "unsupported.optionalChainsCallingNamedOnArrays",
        callee,
        [callee.name],
      );
    if (this.receivers().linkedRef(callee))
      throw unsupported(
        "unsupported.optionalChainsCallingArrayMethodsThroughRef",
        callee,
      );
    if (e.typeArgs.length > 0)
      throw catalogued(
        "E0106",
        "expr.noTypeArgs",
        [callee.name],
        e.start,
        e.end,
      );
    // Methods giving clones of the elements refuse elements that can't be cloned.
    if (
      !lends &&
      ([
        "at",
        "find",
        "findLast",
        "filter",
        "slice",
        "concat",
        "fill",
        "entries",
        "values",
        "copyWithin",
        ...COPYING_METHODS,
      ].includes(callee.name) ||
        ((callee.name === "reduce" || callee.name === "reduceRight") &&
          e.args.length === 1))
    )
      this.receivers().clonable(
        this.typing().rec(array).element,
        callee,
        callee.name,
      );
    // `entries()`, `keys()` and `values()` call the prelude's generators, which borrow the array
    // while they live and give `[i, element]` pairs, indexes and elements, each element a clone:
    // over an array of references, the reference itself, borrowing what the array does; over an
    // array of mutable references, the reference lent on, borrowing the array mutably.
    if (Object.keys(ITERATORS).includes(callee.name)) {
      if (e.args.length > 0)
        throw catalogued("E0504", "expr.noArgs", [callee.name], e.start, e.end);
      const helper: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: lends ? MUT_ITERATORS[callee.name]! : ITERATORS[callee.name]!,
        start: callee.start,
        end: callee.end,
      };
      const none: TypeNode[] = [];
      const by: Expr = {
        ...e,
        callee: helper,
        args: [cloneExpr(callee.object)],
        typeArgs: none,
      };
      const inner = this.ctx.tables().rewrites.replace(e, by);
      return this.receivers().callMade(inner);
    }
    // `toBase64(options?)` and `toHex()` on bytes call the prelude's encoders, which borrow them,
    // and `setFromBase64(s, options?)` and `setFromHex(s)` its decoders, which change them.
    if (Object.keys(BYTE_METHODS).includes(callee.name)) {
      const bytes = this.typing().rec(array).element;
      if (this.ctx.tables().typing.lower(bytes) !== "u8")
        throw catalogued(
          "E0504",
          "expr.bytesEncode",
          [callee.name, this.typing().show(array)],
          callee.start,
          callee.end,
        );
      const most: usize =
        callee.name === "toBase64" || callee.name === "setFromHex"
          ? 1
          : callee.name === "setFromBase64"
            ? 2
            : 0;
      const least: usize = callee.name.startsWith("set") ? 1 : 0;
      if (e.args.length > most || e.args.length < least) {
        const usage =
          callee.name === "toBase64"
            ? "expr.toBase64Args"
            : callee.name === "setFromBase64"
              ? "expr.setFromBase64Args"
              : callee.name === "setFromHex"
                ? "expr.setFromHexArgs"
                : "expr.noArgs";
        throw catalogued("E0504", usage, [callee.name], e.start, e.end);
      }
      const helper: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: BYTE_METHODS[callee.name]!,
        start: callee.start,
        end: callee.end,
      };
      const none: TypeNode[] = [];
      let args: Expr[] = [cloneExpr(callee.object)];
      for (const a of e.args) args.push(cloneExpr(a));
      const by: Expr = { ...e, callee: helper, args, typeArgs: none };
      const inner = this.ctx.tables().rewrites.replace(e, by);
      return this.receivers().callMade(inner);
    }
    if (SEARCHES[callee.name] !== undefined)
      return this.searchCall(e, callee, array);
    if (
      this.receivers().readCopy(callee.object) &&
      CHANGES_ARRAY.has(callee.name)
    ) {
      throw catalogued(
        "E0211",
        "expr.arrayChangeDynCopy",
        [callee.name],
        callee.start,
        callee.end,
      );
    }
    const held = this.ctx.held().types.get(callee.object)!;
    if (isRefType(this.typing(), held))
      this.ctx.coercions().set(callee.object, array);
    // A change to a copy of what is held elsewhere would be lost, even where the result is used. A
    // getter's array is its own, so sorting one for the result loses nothing.
    const copy =
      CHANGES_ARRAY.has(callee.name) &&
      !isRefType(this.typing(), held) &&
      !this.ctx.place(callee.object)
        ? this.receivers().copied(callee.object)
        : undefined;
    // `sort` and `reverse` on a value made for the call, as in `[...xs].sort()`, change that
    // value and give it back: the copying form, whose codegen takes a temporary over uncopied.
    const copyOf =
      callee.name === "sort"
        ? "toSorted"
        : callee.name === "reverse"
          ? "toReversed"
          : undefined;
    if (copy !== undefined && (copyOf === undefined || !isGetter(copy)))
      throw this.receivers().lostChange(callee.object, callee.name, copy);
    if (
      copyOf !== undefined &&
      !isRefType(this.typing(), held) &&
      !this.ctx.place(callee.object)
    ) {
      if (soaElementClass(this.typing(), array) !== undefined)
        throw catalogued(
          "E0212",
          "expr.arrayChangePlace",
          [callee.name],
          callee.start,
          callee.end,
        );
      // So would sorting what a check left some members of, which is read as a copy.
      if (copy === undefined && namedPath(callee.object))
        this.expecting().throughUnion(
          callee.object,
          `call '${callee.name}' on`,
        );
      // Sorting a copy would leave the place under a wrapper, or the one just assigned, unsorted.
      this.receivers().wrappedPlace(callee.object, `call '${callee.name}' on`);
      const bareReceiver = this.expecting().bare(callee.object);
      if (
        this.ctx.copiesOut().has(bareReceiver) ||
        this.receivers().wrapsPlace(callee.object) ||
        this.receivers().assigned(callee.object, false) ||
        (copy === undefined && this.receivers().linked(callee))
      )
        throw catalogued(
          "E0212",
          "expr.arrayChangePlace",
          [callee.name],
          callee.start,
          callee.end,
        );
      // In `box.list.sort().reverse()` the getter's array is changed twice.
      const through =
        copy ?? this.ctx.exprsState.changedCopies.get(callee.object.id);
      if (through !== undefined)
        this.ctx.exprsState.changedCopies.set(e.id, through);
      if (copy !== undefined)
        this.receivers().changesGetters(callee.object, callee.name, copy);
      const inner = this.ctx
        .tables()
        .rewrites.replace(e, { ...e, callee: { ...callee, name: copyOf } });
      if (inner.kind === "call" && inner.callee.kind === "member") {
        return copyOf === "toSorted"
          ? this.sortCall(inner, inner.callee, array)
          : this.copyingCall(inner, inner.callee, array);
      }
    }
    if (CALLBACK_METHODS.has(callee.name))
      return this.callbackCall(e, callee, array);
    if (READING_METHODS.has(callee.name))
      return this.builtins().readingCall(e, callee, array);
    if (callee.name === "sort" || callee.name === "toSorted")
      return this.sortCall(e, callee, array);
    if (COPYING_METHODS.has(callee.name))
      return this.copyingCall(e, callee, array);
    // `at(i)`: a clone of the element at a position counted from either end, or nothing.
    if (callee.name === "at") {
      if (e.args.length !== 1)
        throw catalogued("E0504", "expr.atArgs", [], e.start, e.end);
      const i: Ref<Expr> = e.args[0]!;
      this.ctx.expect(i, "i64");
      const t = this.ctx.value(i);
      this.ctx.coerceAs(i, t, "i64", "expr.argumentNotAssignable", []);
      const element = this.typing().rec(array).element;
      return {
        type: this.ctx.tables().typing.unionType([element, "null"]),
        what: "'at'",
      };
    }
    if (
      (callee.name === "push" || callee.name === "unshift") &&
      this.spreading(e)
    ) {
      if (soaElementClass(this.typing(), array) !== undefined)
        throw catalogued(
          "E0801",
          "expr.soaSpreadUnsupported",
          [this.typing().show(array)],
          e.start,
          e.end,
        );
      return this.spreadInto(e, callee, array);
    }
    if (CHANGING_METHODS.has(callee.name))
      return this.changingCall(e, callee, array);
    const count: usize = callee.name === "push" ? 1 : 0;
    if (e.args.length !== count)
      throw catalogued(
        "E0504",
        count === 1 ? "expr.oneArg" : "expr.noArgs",
        [callee.name],
        e.start,
        e.end,
      );
    // A call lending its array mutably, as Map's getOrInsert does, changes it where it lives.
    const place = this.ctx.place(callee.object);
    const lent =
      !place &&
      isRefType(this.typing(), held) &&
      this.typing().rec(held).mutable;
    if (!place && !lent)
      throw catalogued(
        "E0212",
        "expr.arrayChangePlace",
        [callee.name],
        callee.start,
        callee.end,
      );
    if (!lent)
      this.ctx.changeable(
        callee.object,
        callee.name === "push" ? "push to" : "pop from",
        false,
      );
    const element = this.typing().rec(array).element;
    if (callee.name === "pop")
      return {
        type: this.ctx.tables().typing.unionType([element, "null"]),
        what: "'pop'",
      };
    this.ctx.expect(e.args[0]!, element);
    const t = this.ctx.value(e.args[0]!);
    this.ctx.coerceAs(e.args[0]!, t, element, "expr.argumentNotAssignable", []);
    return { type: "void", what: "'push'" };
  }

  // Whether a call's arguments hold a spread, or were already gathered from ones that did.
  spreading(this: Mut<this>, e: Ref<Call>): boolean {
    if (e.args.length === 1 && this.ctx.view().spreadArgs.has(e.args[0]!))
      return true;
    return e.args.some((a) => a.kind === "spread");
  }

  // A call's arguments, spreads among them, gathered into one array literal that becomes its
  // only argument, of type `many` when given. Gives the array's type.
  /** @throws {CompileError} */
  private gather(
    this: Mut<this>,
    e: Ref<Call>,
    many: Type | undefined,
    what: string,
  ): Type {
    const again =
      e.args.length === 1 && this.ctx.view().spreadArgs.has(e.args[0]!);
    let gathered: Expr;
    if (again) gathered = cloneExpr(e.args[0]!);
    else {
      let elements: Elements = [];
      for (const a of e.args) elements.push(cloneExpr(a));
      gathered = {
        id: nextId(this.ctx.tables().ids),
        kind: "array",
        elements,
        start: e.args[0]!.start,
        end: e.args[e.args.length - 1]!.end,
      };
    }
    if (many !== undefined) this.ctx.expect(gathered, many);
    const t = this.ctx.value(gathered);
    if (many !== undefined)
      this.ctx.coerce(
        gathered,
        t,
        many,
        `${what} takes '${this.typing().show(this.typing().rec(many as ArrayType).element)}' values, and these are '${this.typing().show(t)}'`,
      );
    if (!again) {
      this.ctx.tables().spreadArgs.addId(gathered.id);
      this.ctx
        .tables()
        .rewrites.replace(e, { ...e, args: [cloneExpr(gathered)] });
    }
    return t;
  }

  // `xs.push(...ys)` and `xs.unshift(...ys)`: the values, spreads among them, gathered into one
  // array whose elements move in at the end or the front.
  /** @throws {CompileError} */
  private spreadInto(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    array: ArrayType,
  ): { type: Type; what: string } {
    const name = callee.name;
    if (!this.ctx.place(callee.object))
      throw new CompileError(
        "E0212",
        `'${name}' changes its array, so call it on a variable or a field`,
        callee.start,
        callee.end,
      );
    this.ctx.changeable(
      callee.object,
      name === "push" ? "push to" : name,
      false,
    );
    const element = this.typing().rec(array).element;
    const many =
      this.ctx.tables().typing.typedName(array) === "Float16Array"
        ? this.ctx.tables().typing.arrayType(element, "Float16Array")
        : this.ctx.tables().typing.arrayType(element);
    this.gather(e, many, `'${name}'`);
    return { type: "void", what: `'${name}'` };
  }

  // `map`, `filter`, `find`, `some`, `every` and `reduce` run the callback on each element in
  // turn, given it as a shared borrow, or a copy when it copies, and its index. `filter` and
  // `find` give clones of what they keep, and `reduce` without an initial value starts from a
  // clone of the first element.
  /** @throws {CompileError} */
  private callbackCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    array: ArrayType,
  ): { type: Type; what: string } {
    const name = callee.name;
    const reducing = name === "reduce" || name === "reduceRight";
    if (
      reducing ? e.args.length < 1 || e.args.length > 2 : e.args.length !== 1
    ) {
      throw catalogued(
        "E0506",
        reducing ? "expr.reduceArgs" : "expr.helperCallback",
        [name],
        e.start,
        e.end,
      );
    }
    const made = this.interop().namedFunction(e.args[0]!);
    if (made !== undefined) return this.callbackWith(e, callee, array, made);
    return this.callbackWith(e, callee, array, e.args[0]!);
  }

  /** @throws {CompileError} */
  private callbackWith(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    array: ArrayType,
    callback: Ref<Expr>,
  ): { type: Type; what: string } {
    const name = callee.name;
    const reducing = name === "reduce" || name === "reduceRight";
    if (callback.kind !== "arrow")
      throw catalogued(
        "E0506",
        "expr.collectionCallback",
        [name],
        callback.start,
        callback.end,
      );
    const demandedAcc =
      reducing && e.args.length > 1
        ? this.ctx.reduceDemand(e.args[1]!)
        : undefined;
    if (demandedAcc !== undefined) this.ctx.expect(e.args[1]!, demandedAcc);
    const init = e.args.length > 1 ? this.ctx.value(e.args[1]!) : undefined;
    const arg3102_1 = this.typing().rec(array).element;
    const reduceInitId =
      reducing &&
      e.args.length > 1 &&
      demandedAcc === undefined &&
      init === "i64" &&
      isFloat(arg3102_1) &&
      this.ctx.literalOnly(e.args[1]!, true) &&
      (callback.params.length === 0 || callback.params[0]!.type === undefined)
        ? e.args[1]!.id
        : undefined;
    // An async callback's future outlives the call making it, so it takes each element as a copy of its own.
    const owns = name === "map" && callback.async;
    const element =
      owns || this.typing().isCopy(this.typing().rec(array).element)
        ? this.typing().rec(array).element
        : this.ctx.tables().typing.refType(arg3102_1, false);
    const acc = !reducing
      ? undefined
      : init !== undefined
        ? this.typing().widenLet(init)
        : this.typing().rec(array).element;
    const params: Type[] =
      acc !== undefined ? [acc, element, "i64"] : [element, "i64"];
    if (callback.params.length > params.length) {
      throw catalogued(
        "E0506",
        acc !== undefined
          ? "expr.arrayCallbackPassesAcc"
          : "expr.arrayCallbackPasses",
        [name],
        callback.params[params.length]!.start,
        callback.params[params.length]!.end,
      );
    }
    // An object or array the callback is known to give is what each of its returns is made.
    const wanted =
      name === "map" || name === "flatMap"
        ? this.ctx.exprsState.wanted.get(e)
        : undefined;
    const known =
      wanted !== undefined && isArray(this.typing(), wanted)
        ? name === "flatMap"
          ? wanted
          : this.typing().rec(wanted).element
        : acc;
    const expectedReturn = PREDICATES.has(name)
      ? "boolean"
      : known !== undefined &&
          (kindOf(this.typing(), known) === "object" ||
            known === "string" ||
            known === "boolean" ||
            (name === "flatMap" && isArray(this.typing(), known)))
        ? known
        : "void";
    const signature = this.ctx
      .tables()
      .typing.functionType(
        acc !== undefined
          ? ["accumulator", "value", "index"]
          : ["value", "index"],
        params.slice(),
        expectedReturn,
      );
    this.ctx.tables().typing.openThrows.add(signature);
    if (name === "map" || reducing)
      this.ctx.tables().elementArrows.addId(callback.id);
    this.ctx.expect(callback, signature);
    if (name === "forEach") this.expecting().ignoresResult(callback);
    const prevReduce =
      reduceInitId !== undefined
        ? this.ctx.tables().typing.reduceCallbacks.get(signature)
        : undefined;
    if (reduceInitId !== undefined)
      this.ctx.tables().typing.reduceCallbacks.set(signature, reduceInitId);
    let called: Type = "void";
    try {
      called = this.ctx.value(callback);
    } finally {
      if (reduceInitId !== undefined) {
        if (prevReduce !== undefined)
          this.ctx.tables().typing.reduceCallbacks.set(signature, prevReduce);
        else this.ctx.tables().typing.reduceCallbacks.delete(signature);
      }
    }
    const c = recOf(this.typing(), called);
    if (c?.kind !== "closure")
      throw catalogued(
        "E0506",
        "expr.helperCallbackKind",
        [name],
        callback.start,
        callback.end,
      );
    if (c.params.length > params.length) {
      throw catalogued(
        "E0506",
        acc !== undefined
          ? "expr.arrayCallbackPassesAcc"
          : "expr.arrayCallbackPasses",
        [name],
        callback.start,
        callback.end,
      );
    }
    this.interop().runsOften(
      called as ClosureType,
      name,
      "its callback once per element",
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
          i + 1 !== params.length,
        );
      else
        this.interop().passedExactly(
          name,
          params[i]!,
          c.params[i]!,
          undefined,
          { start: callback.start, end: callback.end },
          i + 1 !== params.length,
        );
    }
    // `map`'s callback giving a future gives a `Promise<T>[]`, each future boxed as it is made,
    // for `Promise.all` and the others to await together.
    if (name === "map" && recOf(this.typing(), c.returns)?.kind === "future") {
      const settled = this.typing().rec(c.returns as FutureType).gives;
      const promise = this.ctx.tables().typing.promiseInterface(settled);
      const promised = this.ctx.tables().typing.dynType(promise);
      this.coercion().storedFuture(
        c.returns,
        promised,
        `'map''s callback gives a '${this.typing().show(c.returns)}', which can't be kept as a '${this.typing().show(promised)}'`,
        { start: callback.start, end: callback.end },
      );
      if (c.throws !== undefined) this.ctx.raise(e, c.throws, `'${name}'`);
      return {
        type: this.ctx.tables().typing.arrayType(promised),
        what: "'map'",
      };
    }
    const gives = c.returns;
    if (this.expecting().holdsFuture(gives))
      throw catalogued(
        "E0801",
        "expr.arrayCallbackPromise",
        [name],
        callback.start,
        callback.end,
      );
    if (PREDICATES.has(name) && !this.ctx.tables().typing.fits(gives, "boolean")) {
      throw catalogued(
        "E0506",
        "expr.helperPredicate",
        [name, this.typing().show(gives)],
        callback.start,
        callback.end,
      );
    }
    if (acc !== undefined && !this.ctx.tables().typing.fits(gives, acc)) {
      if (
        reduceInitId !== undefined &&
        isFloat(gives) &&
        this.ctx.demandReduce(reduceInitId, gives)
      )
        return { type: gives, what: `'${name}'` };
      throw catalogued(
        "E0506",
        "expr.helperAccumulator",
        [name, this.typing().show(acc), this.typing().show(gives)],
        callback.start,
        callback.end,
      );
    }
    if (name === "map" && gives === "void" && !voidStands(this.ctx))
      throw catalogued(
        "E0506",
        "expr.mapCallbackValue",
        [this.typing().show(gives)],
        callback.start,
        callback.end,
      );
    const many = this.ctx.tables().typing.lowerKeepingBrands(gives, true);
    if (
      name === "flatMap" &&
      (typeof many === "string" || this.typing().kindOf(many) !== "array")
    ) {
      throw catalogued(
        "E0506",
        "expr.arrayFlatMapCallback",
        [this.typing().show(gives)],
        callback.start,
        callback.end,
      );
    }
    // A callback's `x is S` (explicit or inferred) keeps only S's elements, as TypeScript's
    // `filter<S>`, `find<S>`, `findLast<S>`, and `every<S>` do. Arrays are invariant, so where the
    // narrowed result wouldn't fit what is expected of it, as a wider declared return type, the
    // element type is kept whole.
    const element0 = this.typing().rec(array).element;
    let kept =
      name === "filter" ||
      name === "find" ||
      name === "findLast" ||
      name === "every"
        ? this.keptBy(
            called as ClosureType,
            element0,
            {
              start: callback.start,
              end: callback.end,
            },
            true,
          )
        : element0;
    const expected = this.ctx.exprsState.wanted.get(e);
    if (name !== "every" && kept !== element0 && expected !== undefined) {
      const expRec = recOf(this.typing(), expected);
      const wantedType =
        expRec?.kind === "ref" ? expRec.to : expected;
      const narrow =
        name === "filter"
          ? this.ctx.tables().typing.arrayType(kept)
          : this.ctx.tables().typing.unionType([kept, "null"]);
      const whole =
        name === "filter"
          ? array
          : this.ctx.tables().typing.unionType([element0, "null"]);
      if (
        !this.ctx.tables().typing.fits(narrow, wantedType) &&
        this.ctx.tables().typing.fits(whole, wantedType)
      )
        kept = element0;
    }
    if (kept !== element0) {
      if (name === "every" && this.typing().rec(array).typed === undefined) {
        const narrowArray = this.ctx.tables().typing.arrayType(kept);
        let instance = this.ctx.instance();
        if (instance.everyNarrows === undefined)
          instance.everyNarrows = new NodeMap<Expr, Type>();
        instance.everyNarrows?.setId(e.id, narrowArray);
      }
      const parts = this.ctx.tables().typing.toldApart(element0, kept);
      if (parts !== undefined) {
        const narrowing: Narrowing = {
          index: 0,
          type: kept,
          yes: true,
          no: false,
          proves: [parts],
        };
        let instance = this.ctx.instance();
        if (instance.keptBy === undefined)
          instance.keptBy = new NodeMap<Expr, Narrowing>();
        instance.keptBy?.setId(e.id, narrowing);
      }
    }
    const type =
      name === "map"
        ? this.ctx.tables().typing.arrayType(gives)
        : name === "flatMap"
          ? many
          : name === "filter"
            ? kept === this.typing().rec(array).element
              ? array
              : this.ctx.tables().typing.arrayType(kept)
            : name === "find" || name === "findLast"
              ? this.ctx.tables().typing.unionType([kept, "null"])
              : name === "findIndex" || name === "findLastIndex"
                ? "i64"
                : name === "forEach"
                  ? "void"
                  : (acc ?? "boolean");
    if (c.throws !== undefined) this.ctx.raise(e, c.throws, `'${name}'`);
    return { type, what: `'${name}'` };
  }

  // What a callback's type predicate on its element keeps of `element`: the type it names, some
  // of the element's union members, or `element` itself when it names none. Fish lays a member
  // out apart from the union holding it, so only members can be kept, each converted as it is.
  /** @throws {CompileError} */
  private keptBy(
    this: Mut<this>,
    called: ClosureType,
    element: Type,
    at: Span,
    infer: boolean,
  ): Type {
    const innerId = this.ctx.closureBody(called);
    const named = this.elementPredicate(innerId);
    if (named === undefined)
      return infer ? this.inferredPredicate(innerId, element) : element;
    const narrowed = this.ctx.resolveWith(named.type, named.scope);
    if (narrowed === element) return element;
    if (!this.ctx.tables().typing.fits(narrowed, element)) {
      throw catalogued(
        "E0101",
        "generics.predicateType",
        [this.typing().show(narrowed), this.typing().show(element)],
        at.start,
        at.end,
      );
    }
    const whole = recOf(this.typing(), element);
    const members: Type[] =
      whole?.kind === "union" ? whole.members.slice() : [];
    const r = recOf(this.typing(), narrowed);
    const keeps: Type[] = r?.kind === "union" ? r.members.slice() : [narrowed];
    if (keeps.some((m) => !members.includes(m))) {
      throw unsupported("unsupported.predicateKeepsNonMembers", at, [
        this.typing().show(narrowed),
        this.typing().show(element),
      ]);
    }
    return narrowed;
  }

  // The `x is T` an element callback answers for its first parameter, and the type arguments it
  // is read with: the arrow's own, or, for an arrow made from a function's name, the function's.
  private elementPredicate(
    this: Mut<this>,
    innerId: InstanceId,
  ): { type: TypeNode; scope: Map<string, Type> } | undefined {
    const arenas: Ref<Arenas> = this.ctx.view().arenas;
    const inner = arenas.instanceOf(innerId);
    const body = arenas.bodyOf(inner.body);
    if (body.params.length === 0) return undefined;
    const pattern: Ref<Pattern> = body.params[0]!.pattern;
    if (pattern.kind !== "ident") return undefined;
    const first = pattern.name;
    if (body.returnType !== undefined) {
      const p = cloneTypeNode(body.returnType!);
      if (
        p.kind !== "predicate" ||
        p.type === undefined ||
        p.asserts ||
        p.name !== first
      )
        return undefined;
      return {
        type: p.type!,
        scope: new Map<string, Type>([...inner.bindings]),
      };
    }
    const value =
      body.closure?.value === undefined
        ? undefined
        : cloneExpr(body.closure!.value!);
    if (value === undefined || value.kind !== "call") return undefined;
    const targetId = inner.calls.get(value);
    if (targetId === undefined) return undefined;
    const target = arenas.instanceOf(targetId);
    const f = arenas.bodyOf(target.body);
    if (f.returnType === undefined) return undefined;
    const p = cloneTypeNode(f.returnType!);
    if (p.kind !== "predicate" || p.type === undefined || p.asserts)
      return undefined;
    const index = f.params.findIndex(
      (x) => x.pattern.kind === "ident" && x.pattern.name === p.name,
    );
    if (index < 0 || index >= (value.args.length as i64)) return undefined;
    const arg: Ref<Expr> = value.args[index as usize]!;
    if (arg.kind !== "ident" || arg.name !== first) return undefined;
    return {
      type: p.type!,
      scope: new Map<string, Type>([...target.bindings]),
    };
  }

  // Infers a narrowed element type from a callback without an explicit `x is T`, when its body is
  // a single return expression (arrow expression or single-return block) that narrows its first
  // parameter without mutating or reassigning it.
  private inferredPredicate(
    this: Mut<this>,
    innerId: InstanceId,
    element: Type,
  ): Type {
    if (this.typing().holdsRef(element)) return element;
    const whole = recOf(this.typing(), element);
    if (whole?.kind !== "union") return element;
    const members: Type[] = whole.members.slice();
    const arenas: Ref<Arenas> = this.ctx.view().arenas;
    const inner = arenas.instanceOf(innerId);
    const body = arenas.bodyOf(inner.body);
    if (body.returnType !== undefined || body.params.length === 0)
      return element;
    const pattern: Ref<Pattern> = body.params[0]!.pattern;
    if (pattern.kind !== "ident") return element;
    const first = pattern.name;
    let test: Expr | undefined =
      body.closure?.value !== undefined
        ? cloneExpr(body.closure!.value!)
        : undefined;
    if (test === undefined) {
      const tree = arenas.treeOf(body.tree);
      if (tree.length === 1) {
        const stmt: Ref<Stmt> = tree[0]!;
        if (stmt.kind === "return" && stmt.value !== undefined)
          test = cloneExpr(stmt.value!);
      }
    }
    if (test === undefined) return element;
    if (this.mutatesParam(test, first)) return element;
    const view = this.ctx.view();
    const kept = inferredMembers(
      view.typing,
      view.arenas.instanceOf(innerId),
      test,
      first,
      members,
      true,
    );
    if (
      kept === undefined ||
      kept.length === 0 ||
      kept.length === members.length
    )
      return element;
    const narrowed =
      kept.length === 1
        ? kept[0]!
        : this.ctx.tables().typing.unionType(kept);
    if (this.ctx.tables().typing.toldApart(element, narrowed) !== undefined)
      return element;
    return narrowed;
  }

  private mutatesParam(this: Ref<this>, e: Ref<Expr>, param: string): boolean {
    return this.visitMutatesParam({ of: "expr", node: e }, param);
  }

  private targetsParam(this: Ref<this>, target: Ref<Expr>, param: string): boolean {
    if (target.kind === "ident") return target.name === param;
    if (target.kind === "member" || target.kind === "index")
      return this.targetsParam(target.object, param);
    if (target.kind === "nonNull" || target.kind === "as")
      return this.targetsParam(target.expr, param);
    return false;
  }

  private visitMutatesParam(
    this: Ref<this>,
    node: AnyNode,
    param: string,
  ): boolean {
    if (node.of === "expr") {
      const x: Ref<Expr> = node.node;
      if (x.kind === "assign" && this.targetsParam(x.target, param))
        return true;
      if (x.kind === "update" && this.targetsParam(x.operand, param))
        return true;
      if (
        (x.kind === "arrow" || x.kind === "function") &&
        x.params.some(
          (p) => p.pattern.kind === "ident" && p.pattern.name === param,
        )
      )
        return false;
    }
    let mutated = false;
    forEachChild(node, (child) => {
      if (!mutated && this.visitMutatesParam(child, param)) mutated = true;
    });
    return mutated;
  }


  // `sort()` orders numbers numerically, strings by UTF-16 code units, and tuples and instances as `<`
  // does; `sort(compare)` by the sign of what the comparator gives for two elements. Stable, and in
  // place, so it gives nothing.
  // `toSorted` checks as `sort` does, and gives the sorted copy.
  /** @throws {CompileError} */
  private sortCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    array: ArrayType,
  ): { type: Type; what: string } {
    const name = callee.name;
    const copying = name === "toSorted";
    if (e.args.length > 1)
      throw catalogued(
        "E0506",
        "expr.comparatorOptional",
        [name],
        e.start,
        e.end,
      );
    if (!copying && !this.ctx.place(callee.object))
      throw catalogued("E0212", "expr.sortPlace", [], callee.start, callee.end);
    if (!copying) this.ctx.changeable(callee.object, "sort", false);
    const gives: { type: Type; what: string } = {
      type: copying ? array : "void",
      what: copying ? "'toSorted'" : "'sort', which sorts its array in place,",
    };
    if (e.args.length === 0) {
      const arg3152_1 = this.typing().rec(array).element;
      const element = this.ctx.tables().typing.lower(arg3152_1);
      // Instances ordered by their `compare`, and tuples, sort as `<` orders them.
      if (
        this.expecting().orders(element) ||
        (this.typing().isTuple(element) &&
          this.typing().tailOf(element as ObjectType).length === 0)
      ) {
        const compare = respanExpr(
          parseExpression(
            "(a, b) => a < b ? -1 : b < a ? 1 : 0",
            this.ctx.tables().ids,
          ),
          e,
        );
        const inner = this.ctx.tables().rewrites.replace(e, {
          ...e,
          callee: cloneExpr(callee),
          args: [compare],
        });
        if (inner.kind === "call")
          return this.sortWith(name, array, inner.args[0]!, gives);
      }
      if (!isNumeric(element) && element !== "string") {
        throw catalogued(
          "E0506",
          "expr.sortNeedsComparator",
          [name, this.typing().show(this.typing().rec(array).element)],
          callee.start,
          callee.end,
        );
      }
      return gives;
    }
    const made = this.interop().namedFunction(e.args[0]!);
    if (made !== undefined) return this.sortWith(name, array, made, gives);
    return this.sortWith(name, array, e.args[0]!, gives);
  }

  // `binarySearch(x, compare?)` and `partitionPoint(f)` call the prelude's searches, which borrow
  // the array. With no comparator, numbers and strings compare by '<', as 'sort()' orders them.
  /** @throws {CompileError} */
  private searchCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    array: ArrayType,
  ): { type: Type; what: string } {
    const search = callee.name === "binarySearch";
    if (search ? e.args.length < 1 || e.args.length > 2 : e.args.length !== 1) {
      throw catalogued(
        "E0504",
        search ? "expr.binarySearchArgs" : "expr.partitionPointArgs",
        [],
        e.start,
        e.end,
      );
    }
    let args: Expr[] = [cloneExpr(callee.object)];
    for (const a of e.args) args.push(cloneExpr(a));
    if (search && e.args.length === 1) {
      const element = this.ctx
        .tables()
        .typing.lower(this.typing().rec(array).element);
      if (!isNumeric(element) && element !== "string")
        throw catalogued(
          "E0506",
          "expr.binarySearchNeedsComparator",
          [this.typing().show(this.typing().rec(array).element)],
          callee.start,
          callee.end,
        );
      args.push(
        respanExpr(
          parseExpression(
            "(a, b) => a < b ? -1 : a > b ? 1 : 0",
            this.ctx.tables().ids,
          ),
          e,
        ),
      );
    }
    const helper: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "ident",
      name: SEARCHES[callee.name]!,
      start: callee.start,
      end: callee.end,
    };
    const none: TypeNode[] = [];
    const inner = this.ctx
      .tables()
      .rewrites.replace(e, { ...e, callee: helper, args, typeArgs: none });
    return this.receivers().callMade(inner);
  }

  /** @throws {CompileError} */
  private sortWith(
    this: Mut<this>,
    name: string,
    array: ArrayType,
    compare: Ref<Expr>,
    gives: { type: Type; what: string },
  ): { type: Type; what: string } {
    if (compare.kind !== "arrow")
      throw catalogued(
        "E0506",
        "expr.comparatorKind",
        [name],
        compare.start,
        compare.end,
      );
    if (compare.params.length > 2)
      throw catalogued(
        "E0506",
        "expr.comparatorPasses",
        [name],
        compare.params[2]!.start,
        compare.params[2]!.end,
      );
    const held = this.typing().rec(array).element;
    const element = this.typing().isCopy(held)
      ? held
      : this.ctx.tables().typing.refType(held, false);
    const comparator = this.ctx
      .tables()
      .typing.functionType(["a", "b"], [element, element], "void");
    this.ctx.expect(compare, comparator);
    const called = this.ctx.value(compare);
    const c = recOf(this.typing(), called);
    if (c?.kind !== "closure")
      throw catalogued(
        "E0506",
        "expr.comparatorKindOnly",
        [name],
        compare.start,
        compare.end,
      );
    this.interop().runsOften(
      called as ClosureType,
      name,
      "its comparator many times",
      compare,
    );
    for (let i: usize = 0; i < c.params.length; i++) {
      if (i < compare.params.length)
        this.interop().passedExactly(
          name,
          element,
          c.params[i]!,
          compare.params[i]!,
          { start: compare.start, end: compare.end },
        );
      else
        this.interop().passedExactly(name, element, c.params[i]!, undefined, {
          start: compare.start,
          end: compare.end,
        });
    }
    const order = this.ctx.tables().typing.lower(c.returns);
    if (isInteger(order) && !integerInfo(order).signed) {
      throw catalogued(
        "E0506",
        "expr.comparatorSigned",
        [this.typing().show(c.returns)],
        compare.start,
        compare.end,
      );
    }
    if (!isNumeric(order)) {
      throw catalogued(
        "E0506",
        "expr.comparatorGives",
        [this.typing().show(c.returns)],
        compare.start,
        compare.end,
      );
    }
    return gives;
  }

  // `toReversed()`, `toSpliced(start?, count?, ...items)` and `with(i, v)` give a copy of the
  // array changed as `reverse`, `splice` and a write at `i` change theirs; values given move in.
  /** @throws {CompileError} */
  private copyingCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    array: ArrayType,
  ): { type: Type; what: string } {
    const name = callee.name;
    const element = this.typing().rec(array).element;
    const wrong =
      name === "toReversed"
        ? e.args.length !== 0
        : name === "with"
          ? e.args.length !== 2
          : false;
    const takes =
      name === "toReversed"
        ? "expr.noArgs"
        : name === "toSpliced"
          ? "expr.toSplicedArgs"
          : "expr.withArgs";
    if (wrong) throw catalogued("E0504", takes, [name], e.start, e.end);
    for (let i: usize = 0; i < e.args.length; i++) {
      const target: Type =
        i === 0 || (i === 1 && name === "toSpliced") ? "i64" : element;
      this.ctx.expect(e.args[i]!, target);
      const given = this.ctx.value(e.args[i]!);
      this.ctx.coerceAs(
        e.args[i]!,
        given,
        target,
        "expr.argumentNotAssignable",
        [],
      );
    }
    return { type: array, what: `'${name}'` };
  }

  // `shift` moves the first element out; `unshift` moves values in at the front; `splice`
  // moves a run out and values in where it was; `reverse`, `fill` and `copyWithin` change the
  // array in place.
  // What they give, JavaScript's new length for `unshift` and the array itself for `reverse`
  // and `fill`, they don't.
  /** @throws {CompileError} */
  private changingCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    array: ArrayType,
  ): { type: Type; what: string } {
    const name = callee.name;
    if (!this.ctx.place(callee.object))
      throw catalogued(
        "E0212",
        "expr.arrayChangePlace",
        [name],
        callee.start,
        callee.end,
      );
    this.ctx.changeable(callee.object, name, false);
    const element = this.typing().rec(array).element;
    // `unshift` and `splice` take any number of values after their positions.
    const bounded = name !== "unshift" && name !== "splice";
    let least: usize = 0;
    let most: usize = 0;
    let takes = "expr.noArgs";
    if (name === "unshift") takes = "expr.unshiftArgs";
    else if (name === "splice") {
      least = 1;
      takes = "expr.spliceArgs";
    } else if (name === "fill") {
      least = 1;
      most = 3;
      takes = "expr.arrayFillArgs";
    } else if (name === "copyWithin") {
      least = 2;
      most = 3;
      takes = "expr.copyWithinArgs";
    } else if (name === "reserve") {
      least = 1;
      most = 1;
      takes = "expr.reserveArgs";
    }
    if (e.args.length < least || (bounded && e.args.length > most))
      throw catalogued("E0504", takes, [name], e.start, e.end);
    for (let i: usize = 0; i < e.args.length; i++) {
      if (
        name === "unshift" ||
        (name === "splice" && i >= 2) ||
        (name === "fill" && i === 0)
      )
        this.builtins().argument(e.args[i]!, element);
      else if (
        name === "splice" ||
        name === "fill" ||
        name === "reserve" ||
        name === "copyWithin"
      )
        this.builtins().argument(e.args[i]!, "i64");
    }
    const what = `'${name}', which changes its array in place,`;
    if (name === "shift")
      return {
        type: this.ctx.tables().typing.unionType([element, "null"]),
        what: "'shift'",
      };
    if (name === "splice") return { type: array, what: "'splice'" };
    return { type: "void", what };
  }

  // `x as const`: a literal checked as its literal type, deeply, as TypeScript gives it.
  /** @throws {CompileError} */
  constAssertion(this: Mut<this>, given: Ref<Expr>): Type {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined && !this.ctx.view().tupleLiterals.has(now)
      ? this.constAssertionNow(now)
      : this.constAssertionNow(given);
  }

  /** @throws {CompileError} */
  private constAssertionNow(this: Mut<this>, x: Ref<Expr>): Type {
    if (!this.constable(x))
      throw catalogued("E0111", "expr.constAssertion", [], x.start, x.end);
    const t = this.constType(x);
    this.ctx.expect(x, t);
    const given = this.ctx.value(x);
    this.ctx.coerceAs(x, given, t, "expr.typeNotAssignable", []);
    return t;
  }

  // Whether `as const` applies to an expression: an enum member, or a literal.
  private constable(this: Mut<this>, x: Ref<Expr>): boolean {
    const enumMember =
      x.kind === "member" &&
      x.object.kind === "ident" &&
      this.ctx.lookup(x.object.name, undefined) === undefined &&
      this.ctx.enums().has(x.object.name);
    return (
      x.kind === "string" ||
      x.kind === "template" ||
      x.kind === "int" ||
      x.kind === "float" ||
      x.kind === "bool" ||
      x.kind === "array" ||
      x.kind === "object" ||
      (x.kind === "unary" &&
        x.op === "-" &&
        (x.operand.kind === "int" || x.operand.kind === "float")) ||
      enumMember
    );
  }

  // An argument for a parameter typed with a `const` type parameter: checked as if written
  // `as const`, so the parameter is inferred as its literal type, as TypeScript 5 does.
  /** @throws {CompileError} */
  constArg(this: Mut<this>, given: Ref<Expr>): Type {
    const now = this.ctx.tables().rewrites.rewritten(given);
    const literal =
      now !== undefined ? this.constable(now) : this.constable(given);
    return literal ? this.constAssertion(given) : this.ctx.value(given);
  }

  // The type `as const` gives an expression: a literal's own, an array of strings the array of
  // their union, a mixed array a tuple, and an object's fields readonly. Anything else is
  // checked here, once, and keeps its type.
  /** @throws {CompileError} */
  private constType(this: Mut<this>, given: Ref<Expr>): Type {
    const now = this.ctx.tables().rewrites.rewritten(given);
    // A tuple literal checked before was rewritten into the object it is laid out as; a body
    // checked again types it as the array written.
    return now !== undefined && !this.ctx.view().tupleLiterals.has(now)
      ? this.ctx.constKeyed(now)
      : this.ctx.constKeyed(given);
  }

  /** @throws {CompileError} */
  constTypeNow(this: Mut<this>, x: Ref<Expr>): Type {
    if (x.kind === "string")
      return this.ctx.tables().typing.literalType(x.value);
    if (x.kind === "template" && x.exprs.length === 0)
      return this.ctx.tables().typing.literalType(x.quasis[0]!);
    if (x.kind === "int" && x.value <= I64_MAX)
      return this.ctx.tables().typing.literalType(x.value);
    if (
      x.kind === "unary" &&
      x.op === "-" &&
      x.operand.kind === "int" &&
      x.operand.value <= I64_MAX
    )
      return this.ctx.tables().typing.literalType(-x.operand.value);
    if (x.kind === "bool") return this.ctx.tables().typing.literalType(x.value);
    if (x.kind === "array" && x.elements.length === 0)
      return this.ctx.tables().typing.tupleType([]);
    const expanded = this.tupleSpreads(x);
    if (expanded !== undefined) return this.constTypeNow(expanded);
    if (x.kind === "array") {
      let plain = true;
      for (const y of x.elements)
        if (y === undefined || y.kind === "spread") plain = false;
      if (plain) {
        let parts: Type[] = [];
        for (const y of x.elements) parts.push(this.constType(y!));
        const first = this.constWide(parts[0]!);
        let same = true;
        for (const p of parts) if (this.constWide(p) !== first) same = false;
        if (same) {
          const joined = this.constJoin(parts);
          return this.ctx.tables().typing.arrayType(joined);
        }
        const count = parts.length;
        return this.ctx
          .tables()
          .typing.tupleType(parts, count, undefined, true);
      }
    }
    if (x.kind === "object") {
      let plain = true;
      for (const p of x.props)
        if (p.kind !== "property" || typeof p.key !== "string") plain = false;
      if (plain) {
        let fields: Field[] = [];
        for (const p of x.props)
          if (p.kind === "property")
            fields.push({
              name: keyText(p.key),
              type: this.constType(p.value),
              readonly: true,
            });
        return this.ctx.tables().typing.objectType(fields);
      }
    }
    const t = this.ctx.value(x);
    this.ctx.exprsState.once.add(x.id);
    return t;
  }

  // A const type with its literals widened to their base types, so parts that agree on it join.
  private constWide(this: Mut<this>, t: Type): Type {
    const r = recOf(this.typing(), t);
    if (r?.kind === "literal" && r.owner === undefined)
      return this.typing().baseOf(t as LiteralType);
    if (r?.kind === "object" && r.tuple !== undefined) {
      let parts: Type[] = [];
      for (const p of this.typing().elementsOf(t as ObjectType))
        parts.push(this.constWide(p));
      return this.ctx.tables().typing.tupleType(parts);
    }
    if (r?.kind === "object") {
      const given = r.fields.slice();
      let fields: Field[] = [];
      for (const f of given)
        fields.push({ ...f, type: this.constWide(f.type) });
      return this.ctx.tables().typing.objectType(fields);
    }
    return t;
  }

  // One type holding each of parts, which widen alike: the union of their literals or objects, as
  // TypeScript gives, so an object's fields stay linked; tuples are joined position by position,
  // since a union of tuples can't be destructured.
  private constJoin(this: Mut<this>, parts: Ref<Type[]>): Type {
    const r = recOf(this.typing(), parts[0]!);
    if (r?.kind === "object" && r.tuple !== undefined) {
      const count = this.typing().elementsOf(parts[0] as ObjectType).length;
      let joined: Type[] = [];
      for (let i: usize = 0; i < count; i++) {
        let column: Type[] = [];
        for (const p of parts)
          column.push(this.typing().elementsOf(p as ObjectType)[i]!);
        joined.push(this.constJoin(column));
      }
      return this.ctx.tables().typing.tupleType(joined);
    }
    return this.ctx.tables().typing.unionType(parts.slice());
  }

  // `[a, b]` written where a tuple is expected: each element checked against its own type, then
  // the literal becomes the object of fields `0`, `1` and on that the tuple is laid out as.
  /** @throws {CompileError} */
  tupleLiteral(this: Mut<this>, e: Ref<Expr>, tuple: ObjectType): Type {
    // `[...t, x]` spreads a tuple's elements where it is written, each read from its variable.
    const expanded = this.tupleSpreads(e);
    if (expanded !== undefined) return this.tupleLiteral(expanded, tuple);
    const elements = this.typing().elementsOf(tuple);
    // Once a literal became an object, its rest elements are its field `...`, checked again.
    let parts: Expr[] = [];
    let given = this.tupleParts(e);
    while (given.length > 0) {
      const x = given.shift();
      if (x !== undefined && x !== null) parts.push(x);
    }
    // The elements after a rest are the literal's last ones, in either form.
    const tail = this.typing().tailOf(tuple);
    const least0 =
      (this.typing().rec(tuple).required ?? elements.length) + tail.length;
    if (parts.length < least0 && tail.length > 0)
      throw catalogued(
        "E0117",
        "expr.tupleAtLeast",
        [this.typing().show(tuple), `${least0}`, `${parts.length}`],
        e.start,
        e.end,
      );
    let ending: Expr[] = [];
    for (let k: usize = 0; k < tail.length; k++) ending.unshift(parts.pop()!);
    for (const x of ending) if (x.kind === "spread") throw fixedSpread(x);
    const restLast =
      this.typing().rec(tuple).rest !== undefined && e.kind === "object";
    let last: Expr[] = [];
    if (restLast && parts.length > 0) last.push(parts.pop()!);
    let fixed: Expr[] = [];
    let beyond: Elements = [];
    const count = parts.length;
    while (parts.length > 0) {
      const x = parts.shift()!;
      if (fixed.length < elements.length) fixed.push(x);
      else beyond.push(x);
    }
    const least = this.typing().rec(tuple).required ?? elements.length;
    for (const x of fixed) if (x.kind === "spread") throw fixedSpread(x);
    if (
      count < least ||
      (count > elements.length && this.typing().rec(tuple).rest === undefined)
    ) {
      const one = elements.length === 1;
      const key =
        this.typing().rec(tuple).rest !== undefined
          ? one
            ? "expr.tupleAtLeastElement"
            : "expr.tupleAtLeastElements"
          : least === elements.length
            ? one
              ? "expr.tupleElement"
              : "expr.tupleElements"
            : one
              ? "expr.tupleRangeElement"
              : "expr.tupleRangeElements";
      throw catalogued(
        "E0117",
        key,
        [
          this.typing().show(tuple),
          `${least}`,
          `${elements.length}`,
          `${count}`,
        ],
        e.start,
        e.end,
      );
    }
    // Optional elements left out are empty.
    for (let i = fixed.length; i < elements.length; i++)
      fixed.push({
        id: nextId(this.ctx.tables().ids),
        kind: "null",
        start: e.end,
        end: e.end,
      });
    for (let i: usize = 0; i < fixed.length; i++) {
      const t = this.ctx.value(fixed[i]!);
      this.ctx.coerceAs(
        fixed[i]!,
        t,
        elements[i]!,
        "expr.typeNotAssignable",
        [],
      );
    }
    // A rest tuple's further elements are an array literal of its rest type, spreads allowed.
    if (this.typing().rec(tuple).rest !== undefined) {
      const arg3400_1 = this.typing().rec(tuple).rest!;
      const rest = this.ctx.tables().typing.arrayType(arg3400_1);
      const extra: Expr =
        last.length > 0
          ? last.pop()!
          : {
              id: nextId(this.ctx.tables().ids),
              kind: "array",
              elements: beyond,
              start: e.start,
              end: e.end,
            };
      this.ctx.expect(extra, rest);
      const t = this.ctx.value(extra);
      this.ctx.coerceAs(extra, t, rest, "expr.typeNotAssignable", []);
      fixed.push(extra);
    }
    for (let k: usize = 0; k < ending.length; k++) {
      const t = this.ctx.value(ending[k]!);
      this.ctx.coerceAs(ending[k]!, t, tail[k]!, "expr.typeNotAssignable", []);
    }
    if (e.kind === "array") {
      let props: ObjectProp[] = [];
      let i: usize = 0;
      while (fixed.length > 0) {
        const value = fixed.shift()!;
        const id = nextId(this.ctx.tables().ids);
        props.push({
          id,
          kind: "property",
          key: i < elements.length ? `${i}` : "...",
          start: value.start,
          end: value.end,
          value,
        });
        i++;
      }
      while (ending.length > 0) {
        const key = `-${ending.length}`;
        const value = ending.shift()!;
        props.push({
          id: nextId(this.ctx.tables().ids),
          kind: "property",
          key,
          start: value.start,
          end: value.end,
          value,
        });
      }
      const tables = this.ctx.tables();
      const made = tables.rewrites.replace(e, {
        id: 0,
        kind: "object",
        props,
        start: e.start,
        end: e.end,
      });
      this.ctx.tables().tupleLiterals.addId(made.id);
    }
    return tuple;
  }

  // An array literal with its spreads of tuples named by variables replaced by their elements.
  /** @throws {CompileError} */
  private tupleSpreads(this: Mut<this>, given: Ref<Expr>): Expr | undefined {
    const now = this.ctx.tables().rewrites.rewritten(given);
    const e = now !== undefined ? cloneExpr(now) : cloneExpr(given);
    if (
      e.kind !== "array" ||
      !e.elements.some((x) => x !== undefined && x.kind === "spread")
    )
      return undefined;
    let list: Expr[] = [];
    for (const x of e.elements) {
      if (x === undefined) return undefined;
      list.push(cloneExpr(x));
    }
    let parts = this.builtins().tupleSpreadParts(list);
    if (parts === undefined) return undefined;
    let elements: Elements = [];
    while (parts.length > 0) elements.push(parts.shift()!);
    return this.ctx.tables().rewrites.replace(e, {
      id: e.id,
      kind: "array",
      elements,
      start: e.start,
      end: e.end,
    });
  }

  // A literal that is a tuple of what it holds, as an array pattern or a `Map` reads it.
  /** @throws {CompileError} */
  pairLiteral(this: Mut<this>, e: Ref<Expr>): Type {
    const pair = this.pairType([cloneExpr(e)]);
    return this.tupleLiteral(e, pair);
  }

  // The tuple type of literals taken apart alike: each position joins what they hold there, the
  // literals nested in them position by position too.
  /** @throws {CompileError} */
  pairType(this: Mut<this>, rows: Ref<Expr[]>): ObjectType {
    let columns: Expr[][] = [];
    for (const row of rows) {
      let i: usize = 0;
      for (const x of this.tupleParts(row)) {
        if (i === columns.length) columns.push([]);
        if (x !== undefined) columns[i]!.push(cloneExpr(x));
        i++;
      }
    }
    let parts: Type[] = [];
    for (const cells of columns) {
      if (cells.every((x) => this.ctx.view().pairs.has(x))) {
        parts.push(this.pairType(cells));
        continue;
      }
      let types: Type[] = [];
      let empty: Expr[] = [];
      for (const x of cells) {
        if (this.ctx.view().emptyRests.has(x)) {
          empty.push(cloneExpr(x));
          continue;
        }
        const read = this.ctx.value(x);
        this.ctx.exprsState.once.add(x.id);
        types.push(this.typing().widenLet(read));
      }
      if (types.length === 0) {
        const before = this.ctx.tables().typing.unionType(parts.slice());
        types.push(this.ctx.tables().typing.arrayType(before));
      }
      const joined = this.ctx.tables().typing.unionType(types);
      for (const x of empty) this.ctx.expect(x, joined);
      parts.push(joined);
    }
    return this.ctx.tables().typing.tupleType(parts);
  }

  // The types a tuple literal's parts have, widened as a `let` widens them.
  /** @throws {CompileError} */
  partTypes(this: Mut<this>, e: Ref<Expr>): Type[] {
    let out: Type[] = [];
    for (const x of this.tupleParts(e)) {
      const t = this.ctx.value(x!);
      out.push(this.typing().widenLet(t));
    }
    return out;
  }

  // The tuple a literal of these parts' types is where a generic function takes one: its parts in
  // order, or in the shape its parameter writes, an optional element left out being empty and the
  // parts past the fixed ones its rest.
  shapedTuple(this: Mut<this>, e: Ref<Expr>, parts: Type[]): ObjectType {
    const node = this.ctx.exprsState.shapedBy.get(e);
    if (node === undefined) return this.ctx.tables().typing.tupleType(parts);
    // Checked once already, the literal's last part is its rest's array.
    let rests = false;
    for (const n of node.elements) if (n.rest) rests = true;
    const again = e.kind === "object" && rests;
    const given = again ? parts.slice(0, -1) : parts.slice();
    let optional: boolean[] = [];
    for (const n of node.elements) if (!n.rest) optional.push(n.optional);
    let required = -1;
    for (let i: usize = 0; i < optional.length; i++)
      if (required < 0 && optional[i]!) required = i as i64;
    let elements: Type[] = [];
    for (let i: usize = 0; i < optional.length; i++)
      elements.push(
        i >= given.length
          ? "null"
          : optional[i]!
            ? this.ctx.tables().typing.unionType([given[i]!, "null"])
            : given[i]!,
      );
    if (!rests) {
      if (given.length > optional.length)
        return this.ctx.tables().typing.tupleType(given);
      const count: usize = required < 0 ? elements.length : (required as usize);
      return this.ctx.tables().typing.tupleType(elements, count);
    }
    const fixed = optional;
    // No parts past the fixed ones say nothing about the rest, as an empty array literal doesn't.
    const extra = given.slice(fixed.length as i64);
    const rest = again
      ? this.typing().rec(parts.at(-1) as ArrayType).element
      : extra.length === 0
        ? "never"
        : this.ctx.tables().typing.unionType(extra);
    const count = elements.length;
    return this.ctx.tables().typing.tupleType(elements, count, rest);
  }

  // A tuple literal's elements, as written or once it became an object.
  private tupleParts(this: Mut<this>, given: Ref<Expr>): (Expr | undefined)[] {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? tuplePartsNow(now) : tuplePartsNow(given);
  }

  // `parsePattern<T>(s)`: `s` as a T when it is one of a template literal type's strings, and
  // null when it isn't. A call of std's parser, whose `string | null` is held as a `T | null` is.
  /** @throws {CompileError} */
  parsePattern(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.typeArgs.length !== 1 || e.args.length !== 1)
      throw catalogued("E0504", "expr.parsePatternArgs", [], e.start, e.end);
    const wanted = this.ctx.resolveType(e.typeArgs[0]!);
    const made = this.patternCall(
      e,
      e.args[0]!,
      e.typeArgs[0]!,
      wanted,
      "__patternParse",
    );
    if (made.kind === "call") this.calls().callNamed(made);
    return {
      type: this.ctx.tables().typing.unionType([wanted, "null"]),
      what: "'parsePattern'",
    };
  }

  // A call of std's `helper` with `subject` and the strings `wanted` takes, each alternative written
  // as its pieces in `quasis` and its holes in `holes`, ended by an empty one. A hole is `string`,
  // `number` for a float, or an integer type's least and greatest values.
  /** @throws {CompileError} */
  patternCall(
    this: Mut<this>,
    e: Ref<Expr>,
    subject: Ref<Expr>,
    written: Ref<TypeNode>,
    wanted: Type,
    helper: string,
  ): Expr {
    let alternatives: Type[] = [];
    const r = this.typing().recOf(wanted);
    if (r !== undefined && r.kind === "union")
      for (const m of r.members) alternatives.push(m);
    else alternatives.push(wanted);
    let quasis: string[] = [];
    let holes: string[] = [];
    for (const m of alternatives) {
      const a = this.typing().recOf(m);
      if (
        a !== undefined &&
        a.kind === "literal" &&
        typeof a.value === "string" &&
        a.owner === undefined
      )
        quasis.push(a.value);
      else if (a !== undefined && a.kind === "pattern") {
        for (const q of a.quasis) quasis.push(q);
        for (const h of a.holes) holes.push(holeText(h));
      } else
        throw catalogued(
          "E0101",
          "expr.matchesPattern",
          [this.typing().show(wanted)],
          written.start,
          written.end,
        );
      holes.push("");
    }
    let tables = this.ctx.tables();
    let quasiArray: Extract<Expr, { kind: "array" }> = {
      id: nextId(tables.ids),
      kind: "array",
      elements: [],
      start: written.start,
      end: written.end,
    };
    for (const q of quasis)
      quasiArray.elements.push({
        id: nextId(tables.ids),
        kind: "string",
        value: q,
        start: written.start,
        end: written.end,
      });
    let holeArray: Extract<Expr, { kind: "array" }> = {
      id: nextId(tables.ids),
      kind: "array",
      elements: [],
      start: written.start,
      end: written.end,
    };
    for (const h of holes)
      holeArray.elements.push({
        id: nextId(tables.ids),
        kind: "string",
        value: h,
        start: written.start,
        end: written.end,
      });
    const callee: Expr = {
      id: nextId(tables.ids),
      kind: "ident",
      name: helper,
      start: e.start,
      end: e.end,
    };
    const args: Expr[] = [cloneExpr(subject), quasiArray, holeArray];
    return tables.rewrites.replace(
      { id: idOfExpr(e) },
      {
        id: idOfExpr(e),
        kind: "call",
        callee,
        typeArgs: [],
        args,
        optional: false,
        start: e.start,
        end: e.end,
      },
    );
  }

  // A SIMD type's constructor, `f32x4(a, b, c, d)`, and its statics `splat(x)` and `load(a, i)`;
  // `load` is std's helper, which borrows the array as any function does.
  /** @throws {CompileError} */
  simdStatic(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Expr>,
    name: string,
  ): { type: Type; what: string } {
    const type = simdTypeNamed(this.ctx.tables().typing, name)!;
    const lanes = this.typing().simd(type)!;
    if (e.typeArgs.length > 0)
      throw catalogued(
        "E0106",
        "expr.callNoTypeArg",
        [`'${name}'`],
        e.start,
        e.end,
      );
    const op = callee.kind === "member" ? callee.name : "make";
    const mask = lanes.element === "boolean";
    if (op === "load" && !mask) {
      const tables = this.ctx.tables();
      const helper: Expr = {
        id: nextId(tables.ids),
        kind: "ident",
        name: `__simd_${name}_load`,
        start: callee.start,
        end: callee.end,
      };
      let args: Expr[] = [];
      for (const a of e.args) args.push(cloneExpr(a));
      const made = tables.rewrites.replace(e, {
        ...callNode(e),
        callee: helper,
        args,
      });
      if (made.kind === "call") return this.calls().callNamed(made);
    }
    if (op !== "make" && op !== "splat")
      throw catalogued(
        "E0502",
        mask ? "expr.simdMaskNoOp" : "expr.simdNoOp",
        [name, op, `${lanes.size}`],
        callee.start,
        callee.end,
      );
    const count: usize = op === "make" ? lanes.size : 1;
    if (e.args.length !== count)
      throw catalogued(
        "E0504",
        op === "make" ? "expr.simdMakeArgs" : "expr.simdSplatArgs",
        [name, `${lanes.size}`, this.typing().show(lanes.element)],
        e.start,
        e.end,
      );
    for (const a of e.args) this.simdLane(a, lanes.element, `'${name}'`);
    this.ctx.tables().simdCalls.setId(e.id, op);
    return { type, what: `'${name}'` };
  }

  // An argument giving one lane's value, its literal taking the lane's type.
  /** @throws {CompileError} */
  private simdLane(this: Mut<this>, a: Ref<Expr>, lane: Type, what: string) {
    this.ctx.expect(a, lane);
    const t = this.ctx.read(a);
    if (t !== lane && !this.ctx.adapt(a, lane))
      throw catalogued(
        "E0111",
        "expr.simdLaneType",
        [what, this.typing().show(lane), this.typing().show(t)],
        a.start,
        a.end,
      );
  }

  // A SIMD vector's or mask's methods, lane by lane: reductions, comparisons giving a mask, a
  // mask's select, any and all, and `store`, std's helper, which borrows the array mutably.
  /** @throws {CompileError} */
  simdMethod(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    type: Type,
    lanes: { element: Type; size: usize },
  ): { type: Type; what: string } {
    const name = this.typing().show(type);
    const what = `'${name}.${callee.name}'`;
    if (callee.optional || this.receivers().linked(callee))
      throw catalogued(
        "E0801",
        "expr.optionalChainCall",
        [what],
        callee.start,
        callee.end,
      );
    if (e.typeArgs.length > 0)
      throw catalogued("E0106", "expr.callNoTypeArg", [what], e.start, e.end);
    const mask = lanes.element === "boolean";
    const methods = mask
      ? ["any", "all", "select", "toArray"]
      : [
          "sum",
          "min",
          "max",
          "lt",
          "le",
          "gt",
          "ge",
          "eq",
          "ne",
          "store",
          "toArray",
        ];
    if (!methods.includes(callee.name))
      throw catalogued(
        "E0502",
        "expr.noMethodHas",
        [
          name,
          callee.name,
          didYouMean(callee.name, methods.clone()),
          methods.map((m) => `'${m}'`).join(", "),
        ],
        callee.start,
        callee.end,
      );
    if (callee.name === "store") {
      const tables = this.ctx.tables();
      const helper: Expr = {
        id: nextId(tables.ids),
        kind: "ident",
        name: `__simd_${name}_store`,
        start: callee.start,
        end: callee.end,
      };
      let args: Expr[] = [cloneExpr(callee.object)];
      for (const a of e.args) args.push(cloneExpr(a));
      const made = tables.rewrites.replace(e, {
        ...callNode(e),
        callee: helper,
        args,
      });
      if (made.kind === "call") return this.calls().callNamed(made);
    }
    const arg3568_1 = this.ctx.held().types.get(callee.object)!;
    this.coercion().loaded(callee.object, arg3568_1);
    let result: Type;
    if (
      callee.name === "sum" ||
      callee.name === "min" ||
      callee.name === "max" ||
      callee.name === "any" ||
      callee.name === "all" ||
      callee.name === "toArray"
    ) {
      if (e.args.length !== 0)
        throw catalogued("E0504", "expr.callNoArg", [what], e.start, e.end);
      result =
        callee.name === "toArray"
          ? this.ctx.tables().typing.fixedType(lanes.element, lanes.size)
          : callee.name === "any" || callee.name === "all"
            ? "boolean"
            : lanes.element;
    } else if (callee.name === "select") {
      if (e.args.length !== 2)
        throw catalogued(
          "E0504",
          "expr.simdSelectArgs",
          [what],
          e.start,
          e.end,
        );
      const a = this.ctx.read(e.args[0]!);
      const b = this.ctx.read(e.args[1]!);
      const chosen = this.typing().simd(a);
      if (
        chosen === undefined ||
        chosen.element === "boolean" ||
        chosen.size !== lanes.size ||
        a !== b
      )
        throw catalogued(
          "E0111",
          "expr.simdSelectTypes",
          [what, `${lanes.size}`, this.typing().show(a), this.typing().show(b)],
          e.start,
          e.end,
        );
      result = a;
    } else {
      if (e.args.length !== 1)
        throw catalogued(
          "E0504",
          "expr.simdCompareArgs",
          [what, name],
          e.start,
          e.end,
        );
      this.ctx.expect(e.args[0]!, type);
      const other = this.ctx.read(e.args[0]!);
      if (other !== type)
        throw catalogued(
          "E0111",
          "expr.simdCompareType",
          [what, name, this.typing().show(other)],
          e.args[0]!.start,
          e.args[0]!.end,
        );
      result = this.ctx.tables().typing.fixedType("boolean", lanes.size, true);
    }
    this.ctx.tables().simdCalls.setId(e.id, callee.name);
    return { type: result, what };
  }

  // `FixedArray.filled<T, N>(v)`: N copies of `v`, its type written or the one expected.
  /** @throws {CompileError} */
  filled(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } {
    if (callee.name !== "filled" && callee.name !== "from")
      throw catalogued(
        "E0502",
        "expr.fixedArrayStatic",
        [callee.name],
        callee.start,
        callee.end,
      );
    let written: Type | undefined;
    if (e.typeArgs.length > 0) {
      const refId = nextId(this.ctx.tables().ids);
      written = this.ctx.resolveType({
        id: refId,
        kind: "ref",
        name: "FixedArray",
        args: cloneTypeNodes(e.typeArgs),
        start: e.start,
        end: e.end,
      });
    } else written = this.ctx.exprsState.wanted.get(e);
    const wantedRec =
      written === undefined ? undefined : recOf(this.typing(), written);
    if (callee.name === "from" && wantedRec?.kind === "union")
      written = wantedRec.members.find((m) => isFixed(this.typing(), m));
    if (callee.name === "from") return this.fixedFrom(e, written);
    if (written === undefined || !isFixed(this.typing(), written))
      throw catalogued("E0104", "expr.fixedArrayFillWhich", [], e.start, e.end);
    if (e.args.length !== 1)
      throw catalogued("E0504", "expr.fixedArrayFillArgs", [], e.start, e.end);
    this.receivers().clonable(
      this.typing().rec(written).element,
      { start: e.start, end: e.end },
      "FixedArray.filled",
    );
    this.ctx.expect(e.args[0]!, this.typing().rec(written).element);
    const t = this.ctx.value(e.args[0]!);
    this.ctx.coerceAs(
      e.args[0]!,
      t,
      this.typing().rec(written).element,
      "expr.argumentNotAssignable",
      [],
    );
    // Each instance's own type, as a generic body's differ, and a statement keeps it too.
    this.ctx.tables().fixedFills.addId(e.id);
    this.ctx.types().set(e, written);
    return { type: written, what: "'FixedArray.filled'" };
  }

  // `FixedArray.from<T, N>(xs)`: clones of xs's elements as a fixed array, or null when xs doesn't
  // hold exactly N, so the length is checked where it can't be known while compiling.
  /** @throws {CompileError} */
  fixedFrom(
    this: Mut<this>,
    e: Ref<Call>,
    written: Type | undefined,
  ): { type: Type; what: string } {
    if (written === undefined || !isFixed(this.typing(), written))
      throw catalogued("E0104", "expr.fixedArrayFromWhich", [], e.start, e.end);
    if (e.args.length !== 1 || e.args[0]!.kind === "spread")
      throw catalogued("E0504", "expr.fixedArrayFromArgs", [], e.start, e.end);
    const element = this.typing().rec(written).element;
    this.receivers().clonable(
      element,
      { start: e.start, end: e.end },
      "FixedArray.from",
    );
    const array = this.ctx.tables().typing.arrayType(element);
    this.ctx.expect(e.args[0]!, array);
    const t = this.ctx.value(e.args[0]!);
    const held = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
    if (
      !isArray(this.typing(), held) ||
      this.typing().rec(held).element !== element
    ) {
      throw catalogued(
        "E0101",
        "expr.argumentNotAssignable",
        [this.typing().show(t), this.typing().show(array)],
        e.args[0]!.start,
        e.args[0]!.end,
      );
    }
    this.ctx.tables().fixedFroms.addId(e.id);
    const result = this.ctx.tables().typing.unionType([written, "null"]);
    this.ctx.types().set(e, result);
    return { type: result, what: "'FixedArray.from'" };
  }

  // A FixedArray's array methods: `a.m(...)` is `Array.from(a).m(...)`, an array of clones of its
  // elements, so what changes the array in place is refused rather than lost on the copy.
  // ponytail: clones every element first; a method that only reads could read the fixed array in place.
  /** @throws {CompileError} */
  fixedMethod(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } {
    if (
      CHANGING_METHODS.has(callee.name) ||
      callee.name === "push" ||
      callee.name === "pop" ||
      callee.name === "sort"
    ) {
      throw catalogued(
        "E0502",
        "expr.fixedArrayInPlace",
        [],
        callee.start,
        callee.end,
      );
    }
    if (!FIXED_METHODS.has(callee.name))
      throw catalogued(
        "E0502",
        "expr.fixedArrayNoMethod",
        [callee.name],
        callee.start,
        callee.end,
      );
    const [start, end] = [callee.start, callee.end];
    const arrayName: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "ident",
      name: "Array",
      start,
      end,
    };
    const fromCallee: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "member",
      object: arrayName,
      name: "from",
      optional: false,
      start,
      end,
    };
    const from: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee: fromCallee,
      args: [cloneExpr(callee.object)],
      typeArgs: [],
      optional: false,
      start,
      end,
    };
    const method: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "member",
      object: from,
      name: callee.name,
      optional: false,
      start,
      end,
    };
    const args: Expr[] = e.args.map((a) => cloneExpr(a));
    const made = this.ctx.tables().rewrites.replace(e, {
      id: 0,
      kind: "call",
      callee: method,
      args,
      typeArgs: cloneTypeNodes(e.typeArgs),
      optional: false,
      start: e.start,
      end: e.end,
    });
    return this.receivers().callMade(made);
  }

  // `Array.of(a, b)` is the array literal `[a, b]`; `Array.from(x, f?)` is the array of what x
  // holds, clones of an array's elements, a string's code points or a generator's values, or of
  // `0` to `n - 1` from `{ length: n }`, mapped by f when there is one.
  // `x.toFixed(digits)` prints a number with that many digits after the point, as JavaScript does.
  /** @throws {CompileError} */
  toFixed(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.args.length > 1)
      throw catalogued("E0504", "expr.toFixedArgs", [], e.start, e.end);
    if (e.callee.kind === "member")
      this.coercion().loaded(
        e.callee.object,
        this.ctx.held().types.get(e.callee.object)!,
      );
    this.ctx.tables().fixedPrints.addId(e.id);
    if (e.args.length === 0) return { type: "string", what: "'toFixed'" };
    const t = this.ctx.read(e.args[0]!);
    if (t !== "i64" && !this.ctx.takesNumber(e.args[0]!, "i64"))
      throw catalogued(
        "E0504",
        "expr.toFixedDigits",
        [this.typing().show(t)],
        e.args[0]!.start,
        e.args[0]!.end,
      );
    return { type: "string", what: "'toFixed'" };
  }

  // `x.toPrecision(digits)` and `x.toExponential(digits)` print a number as JavaScript does: that
  // many significant digits, or digits after an exponent's point.
  /** @throws {CompileError} */
  toPrecision(
    this: Mut<this>,
    e: Ref<Call>,
    name: "toPrecision" | "toExponential",
  ): { type: Type; what: string } {
    const what = `'${name}'`;
    if (e.args.length > 1)
      throw catalogued(
        "E0504",
        name === "toPrecision"
          ? "expr.toPrecisionArgs"
          : "expr.toExponentialArgs",
        [],
        e.start,
        e.end,
      );
    if (e.callee.kind === "member")
      this.coercion().loaded(
        e.callee.object,
        this.ctx.held().types.get(e.callee.object)!,
      );
    this.ctx.tables().precisionPrints.setId(e.id, name);
    if (e.args.length === 0) return { type: "string", what };
    const t = this.ctx.read(e.args[0]!);
    if (t !== "i64" && !this.ctx.takesNumber(e.args[0]!, "i64"))
      throw catalogued(
        "E0504",
        "expr.digitsI64",
        [name, this.typing().show(t)],
        e.args[0]!.start,
        e.args[0]!.end,
      );
    return { type: "string", what };
  }

  // `x.toLocaleString(locales?, options?)` formats a number through `Intl.NumberFormat`:
  // no locale means English ("en-US"), and any other locale is refused as `Intl.NumberFormat`
  // refuses it.
  /** @throws {CompileError} */
  toLocaleString(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } {
    const what = "'toLocaleString'";
    if (callee.optional || this.receivers().linked(callee))
      throw catalogued(
        "E0801",
        "expr.optionalChainCall",
        [what],
        callee.start,
        callee.end,
      );
    if (e.typeArgs.length > 0)
      throw catalogued("E0106", "expr.callNoTypeArg", [what], e.start, e.end);
    if (e.args.length > 2)
      throw catalogued("E0504", "expr.toLocaleStringArgs", [], e.start, e.end);
    this.builtins().refuseSpread(e.args);
    this.coercion().loaded(
      callee.object,
      this.ctx.held().types.get(callee.object)!,
    );
    let args: Expr[] = [this.numberAs(callee.object, "f64")];
    for (const a of e.args) args.push(cloneExpr(a));
    const by = this.interop().stdHelper(
      "toLocaleString",
      "number to locale string",
      args,
      e,
    );
    const made = this.ctx.tables().rewrites.replace(e, by);
    return this.receivers().callMade(made);
  }

  // `x.toString(radix?)`: String(x), or its digits in the radix given, as JavaScript prints them.
  /** @throws {CompileError} */
  numberText(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.args.length > 1)
      throw catalogued("E0504", "expr.bigintToStringArgs", [], e.start, e.end);
    if (e.callee.kind === "member")
      this.coercion().loaded(
        e.callee.object,
        this.ctx.held().types.get(e.callee.object)!,
      );
    if (e.args.length > 0) {
      const radix = this.ctx.value(e.args[0]!);
      this.ctx.coerceAs(e.args[0]!, radix, "i64", "expr.radixI64", []);
    }
    return { type: "string", what: "'toString'" };
  }

  // `x.checkedAdd(y)` and its kin: the other operand is x's type, or a `u32` for a shift or a
  // power; checked gives an Option, overflowing a tuple with whether it overflowed.
  /** @throws {CompileError} */
  integerCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    type: Integer,
  ): { type: Type; what: string } {
    const named = integerMethod(callee.name)!;
    const family = named[0];
    const operation = named[1];
    const what = `'${callee.name}'`;
    if (callee.optional || this.receivers().linked(callee))
      throw catalogued(
        "E0801",
        "expr.optionalChainCall",
        [what],
        callee.start,
        callee.end,
      );
    if (
      operation === "Neg" &&
      family === "saturating" &&
      !integerInfo(type).signed
    )
      throw catalogued(
        "E0502",
        "expr.saturatingNegUnsigned",
        [this.typing().show(type), what],
        callee.start,
        callee.end,
      );
    if (e.typeArgs.length > 0)
      throw catalogued("E0106", "expr.callNoTypeArg", [what], e.start, e.end);
    const arg3568_1 = this.ctx.held().types.get(callee.object)!;
    this.coercion().loaded(callee.object, arg3568_1);
    const other: Integer =
      operation === "Shl" || operation === "Shr" || operation === "Pow"
        ? "u32"
        : type;
    const arity: usize = operation === "Neg" ? 0 : 1;
    if (e.args.length !== arity)
      throw catalogued(
        "E0504",
        arity === 0 ? "expr.callNoArg" : "expr.integerOpArg",
        [what, this.typing().show(other)],
        e.start,
        e.end,
      );
    for (const a of e.args) {
      const t = this.ctx.read(a);
      if (t !== other && !this.ctx.adapt(a, other))
        throw catalogued(
          "E0111",
          "expr.integerOpType",
          [
            what,
            this.typing().show(type),
            this.typing().show(other),
            this.typing().show(t),
          ],
          a.start,
          a.end,
        );
    }
    this.ctx.tables().integerCalls.addId(e.id);
    const result =
      family === "checked"
        ? this.ctx.tables().typing.unionType([type, "null"])
        : family === "overflowing"
          ? this.ctx.tables().typing.tupleType([type, "boolean"])
          : type;
    return { type: result, what };
  }

  // `x.clz()`, `x.ctz()`, `x.popcount()`, `x.bswap()`, `x.rotl(n)` and `x.rotr(n)` on any
  // integer width, lowered through the same LLVM intrinsics as the free-function forms.
  /** @throws {CompileError} */
  integerBitCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    type: Integer,
    canonical: string,
  ): { type: Type; what: string } {
    const what = `'${callee.name}'`;
    if (callee.optional || this.receivers().linked(callee))
      throw catalogued(
        "E0801",
        "expr.optionalChainCall",
        [what],
        callee.start,
        callee.end,
      );
    if (e.optional)
      throw catalogued(
        "E0505",
        "expr.alwaysThere",
        [callee.name],
        e.start,
        e.end,
      );
    if (e.typeArgs.length > 0)
      throw catalogued("E0106", "expr.callNoTypeArg", [what], e.start, e.end);
    const objType = this.ctx.held().types.get(callee.object)!;
    this.coercion().loaded(callee.object, objType);
    const rotate = canonical === "rotateLeft" || canonical === "rotateRight";
    const expected: usize = rotate ? 1 : 0;
    if (
      e.args.length !== expected ||
      (rotate && e.args[0]!.kind === "spread")
    )
      throw catalogued(
        "E0504",
        rotate ? "expr.integerOpArg" : "expr.callNoArg",
        rotate ? [what, "u32"] : [what],
        e.start,
        e.end,
      );
    if (rotate) {
      const by: Ref<Expr> = e.args[0]!;
      const n = this.ctx.read(by);
      if (n !== "u32" && !this.ctx.takesNumber(by, "u32"))
        throw catalogued(
          "E0111",
          "expr.bitRotateBy",
          [callee.name, this.typing().show(n)],
          by.start,
          by.end,
        );
    }
    this.ctx.tables().bitCalls.setId(e.id, canonical);
    return {
      type: rotate || canonical === "swapBytes" ? type : "u32",
      what,
    };
  }

  // `u8.from(x)`, x when it fits in a `u8` and null when it doesn't, and `u8.saturate(x)`, x
  // clamped to the range, where `x as u8` keeps the low bits.
  /** @throws {CompileError} */
  integerConversion(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    target: Integer,
  ): { type: Type; what: string } {
    const what = `'${target}.${callee.name}'`;
    if (e.optional || callee.optional)
      throw catalogued(
        "E0505",
        "expr.alwaysThereCall",
        [target, what],
        e.start,
        e.end,
      );
    if (e.typeArgs.length > 0)
      throw catalogued("E0106", "expr.callNoTypeArg", [what], e.start, e.end);
    if (e.args.length !== 1)
      throw catalogued("E0504", "expr.callOneInteger", [what], e.start, e.end);
    const read = this.ctx.read(e.args[0]!);
    const t = this.ctx.tables().typing.lower(read);
    if (!isInteger(t))
      throw catalogued(
        "E0111",
        "expr.callIntegerType",
        [what, this.ctx.typing().show(t)],
        e.args[0]!.start,
        e.args[0]!.end,
      );
    this.ctx.tables().integerConversions.addId(e.id);
    const type: Type =
      callee.name === "from"
        ? this.ctx.tables().typing.unionType([target, "null"])
        : target;
    return { type, what };
  }

  // `f64.toBits(x)`, `f64.fromBits(bits)`, `f32.toBits(x)` and `f32.fromBits(bits)`: raw IEEE 754
  // bit reinterpretations between floats and unsigned integers of the same width.
  /** @throws {CompileError} */
  floatBits(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    target: "f64" | "f32",
  ): { type: Type; what: string } {
    const what = `'${target}.${callee.name}'`;
    if (e.optional || callee.optional)
      throw catalogued(
        "E0505",
        "expr.alwaysThereCall",
        [target, what],
        e.start,
        e.end,
      );
    if (e.typeArgs.length > 0)
      throw catalogued("E0106", "expr.callNoTypeArg", [what], e.start, e.end);
    const toBits = callee.name === "toBits";
    const expected: "f64" | "f32" | "u64" | "u32" = toBits
      ? target
      : target === "f64"
        ? "u64"
        : "u32";
    const result: "f64" | "f32" | "u64" | "u32" = toBits
      ? target === "f64"
        ? "u64"
        : "u32"
      : target;
    if (e.args.length !== 1 || e.args[0]!.kind === "spread")
      throw catalogued(
        "E0504",
        toBits ? "expr.callOneNumber" : "expr.callOneInteger",
        [what],
        e.start,
        e.end,
      );
    const arg: Ref<Expr> = e.args[0]!;
    this.ctx.expect(arg, expected);
    const read = this.ctx.read(arg);
    const t = brandBase(this.typing(), read);
    if (t !== expected && !this.ctx.adapt(arg, expected))
      throw catalogued(
        "E0111",
        "expr.floatBitsType",
        [what, this.typing().show(expected), this.typing().show(t)],
        arg.start,
        arg.end,
      );
    const kind: "f64ToBits" | "f64FromBits" | "f32ToBits" | "f32FromBits" =
      toBits
        ? target === "f64"
          ? "f64ToBits"
          : "f32ToBits"
        : target === "f64"
          ? "f64FromBits"
          : "f32FromBits";
    this.ctx.tables().floatBits.setId(e.id, kind);
    return { type: result, what };
  }

  // The global `parseInt`, `parseFloat`, `Number` and `Number.parse...` a call makes, unless a
  // name of the program's hides it.
  parserOf(
    this: Mut<this>,
    callee: Ref<Expr>,
  ): "parseInt" | "parseFloat" | "Number" | undefined {
    if (callee.kind === "ident" && this.unhidden(callee.name)) {
      if (callee.name === "parseInt") return "parseInt";
      if (callee.name === "parseFloat") return "parseFloat";
      if (callee.name === "Number") return "Number";
    }
    if (
      callee.kind === "member" &&
      callee.object.kind === "ident" &&
      callee.object.name === "Number" &&
      this.unhidden("Number")
    ) {
      if (callee.name === "parseInt") return "parseInt";
      if (callee.name === "parseFloat") return "parseFloat";
    }
    return undefined;
  }

  // `panic(message?)`, `todo(message?)` and `unreachable(message?)`, Rust's: a panic at the call,
  // typed `never`.
  /** @throws {CompileError} */
  explicitPanic(
    this: Mut<this>,
    e: Ref<Call>,
    name: string,
  ): { type: Type; what: string } {
    if (e.typeArgs.length > 0 || e.args.length > 1)
      throw catalogued("E0504", "expr.panicArgs", [name], e.start, e.end);
    if (e.args.length > 0) {
      const t = this.ctx.read(e.args[0]!);
      if (t !== "never" && !stringLike(this.ctx.tables().typing, t))
        throw catalogued(
          "E0504",
          "expr.panicMessage",
          [this.ctx.typing().show(t)],
          e.args[0]!.start,
          e.args[0]!.end,
        );
      if (t !== "string" && t !== "never")
        this.ctx.coerce(e.args[0]!, t, "string", "");
    }
    this.ctx.tables().panics.setId(e.id, PANICS[name]!);
    return { type: "never", what: `'${name}'` };
  }

  // Whether a global's name is the global's: no name of the program's hides it.
  unhidden(this: Mut<this>, name: string): boolean {
    return (
      this.ctx.lookup(name, undefined) === undefined &&
      !this.ctx.classes().has(name) &&
      !this.ctx.byName().has(name) &&
      !this.ctx.byName().has(`const ${name}`) &&
      !this.ctx.enums().has(name)
    );
  }

  // Parsing a number gives an Option where JavaScript would give NaN.
  /** @throws {CompileError} */
  parse(
    this: Mut<this>,
    e: Ref<Call>,
    name: "parseInt" | "parseFloat" | "Number",
  ): { type: Type; what: string } {
    const what = `'${name}'`;
    const most: usize = name === "parseInt" ? 2 : 1;
    if (e.typeArgs.length > 0)
      throw catalogued("E0106", "expr.callNoTypeArg", [what], e.start, e.end);
    if (e.args.length < 1 || e.args.length > most)
      throw catalogued(
        "E0504",
        name === "parseInt" ? "expr.parseIntArgs" : "expr.callOneString",
        [what],
        e.start,
        e.end,
      );
    const t = this.ctx.read(e.args[0]!);
    if (!stringLike(this.ctx.tables().typing, t)) {
      const key =
        name === "Number" && isNumeric(t)
          ? "expr.parseNumberString"
          : "expr.parseString";
      throw catalogued(
        "E0504",
        key,
        [what, this.typing().show(t)],
        e.args[0]!.start,
        e.args[0]!.end,
      );
    }
    if (t !== "string") this.ctx.coerce(e.args[0]!, t, "string", "");
    if (e.args.length > 1) {
      const r = this.ctx.read(e.args[1]!);
      if (r !== "i64" && !this.ctx.takesNumber(e.args[1]!, "i64"))
        throw catalogued(
          "E0504",
          "expr.radixNotI64",
          [this.typing().show(r)],
          e.args[1]!.start,
          e.args[1]!.end,
        );
    }
    this.ctx.tables().parses.setId(e.id, name);
    return {
      type: this.ctx
        .tables()
        .typing.unionType([name === "parseInt" ? "i64" : "f64", "null"]),
      what,
    };
  }

  // `re.test(s)` and `re.exec(s)`. A regex keeps no `lastIndex`, so on a `g` or `y` regex they
  // would loop forever where JavaScript moves on; `matchAll` goes through every match instead.
  // `re.testAt(s, i)` and `re.execAt(s, i)` match from i as JavaScript's do from `lastIndex`,
  // anchored there under `y`, with the position passed in rather than kept.
  /** @throws {CompileError} */
  regexCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    t: RegexType,
    _generic: boolean,
  ): { type: Type; what: string } {
    const what = `'${callee.name}'`;
    const at = callee.name === "testAt" || callee.name === "execAt";
    if (callee.name !== "test" && callee.name !== "exec" && !at)
      throw catalogued(
        "E0508",
        "expr.regExpNoMethod",
        [callee.name],
        callee.start,
        callee.end,
      );
    if (callee.optional || e.optional)
      throw catalogued(
        "E0505",
        "expr.regexAlwaysThere",
        [what],
        e.start,
        e.end,
      );
    const flags = this.typing().rec(t).flags;
    if (at && flags.includes("g"))
      throw catalogued("E0508", "expr.regexAtGlobal", [what], e.start, e.end);
    if (!at && /[gy]/.test(flags)) {
      throw catalogued(
        "E0508",
        callee.name === "exec"
          ? flags.includes("g")
            ? "expr.regexLastIndexExec"
            : "expr.regexLastIndexExecSticky"
          : flags.includes("g")
            ? "expr.regexLastIndexTest"
            : "expr.regexLastIndexTestSticky",
        [what, callee.name],
        e.start,
        e.end,
      );
    }
    if (e.args.length !== (at ? 2 : 1))
      throw catalogued(
        "E0504",
        at ? "expr.regexAtArgs" : "expr.regexMatchArgs",
        [what],
        e.start,
        e.end,
      );
    const s = this.ctx.read(e.args[0]!);
    if (!stringLike(this.ctx.tables().typing, s))
      throw catalogued(
        "E0504",
        "expr.regexMatchesString",
        [what, this.typing().show(s)],
        e.args[0]!.start,
        e.args[0]!.end,
      );
    if (s !== "string") this.ctx.coerce(e.args[0]!, s, "string", "");
    if (at) {
      const i = this.ctx.read(e.args[1]!);
      if (i !== "i64" && !this.ctx.takesNumber(e.args[1]!, "i64"))
        throw catalogued(
          "E0504",
          "expr.positionI64",
          [this.typing().show(i)],
          e.args[1]!.start,
          e.args[1]!.end,
        );
    }
    const arg3675_1 = this.ctx.held().types.get(callee.object)!;
    this.coercion().loaded(callee.object, arg3675_1);
    const exec = callee.name === "exec" || callee.name === "execAt";
    this.ctx
      .tables()
      .regexCalls.setId(
        e.id,
        callee.name === "testAt"
          ? "testAt"
          : callee.name === "execAt"
            ? "execAt"
            : callee.name === "test"
              ? "test"
              : "exec",
      );
    if (!exec) return { type: "boolean", what };
    const match = this.ctx.tables().typing.matchType(t);
    return { type: this.ctx.tables().typing.unionType([match, "null"]), what };
  }

  // The regex a value is: its own type, or, for a `RegExp` parameter in a generic body's
  // definition, any regex.
  asRegex(this: Mut<this>, t: Type): RegexType | undefined {
    const held = this.ctx.tables().typing.lower(t);
    if (typeof held === "string") return undefined;
    const r = this.typing().rec(held);
    if (r.kind === "regex") return held as RegexType;
    return r.kind === "param" && kindOf(this.typing(), r.bound) === "regex"
      ? (r.bound as RegexType)
      : undefined;
  }

  // `re.source`, `re.flags` and the flag properties, known from its type or read from a runtime regex.
  /** @throws {CompileError} */
  regexMember(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
    t: RegexType,
    _generic: boolean,
  ): Type {
    if (e.name === "source" || e.name === "flags") return "string";
    if (e.name in REGEX_FLAGS) return "boolean";
    if (e.name === "lastIndex")
      throw catalogued("E0508", "expr.regexNoLastIndex", [], e.start, e.end);
    throw catalogued(
      "E0502",
      "expr.noProperty",
      [shownName(e.name), this.typing().show(t), ""],
      e.start,
      e.end,
    );
  }

  // `Date.now()` and `performance.now()`, unless a name of the program's hides `Date` or
  // `performance`; Date's other members, but `Date.UTC`, aren't there yet. std's Date class, under its own name or
  // the one it takes beside a program's own Date, and std's performance, are the clock's owners rather than hiding names.
  /** @throws {CompileError} */
  clockOf(
    this: Mut<this>,
    callee: Ref<Expr>,
  ): "Date.now" | "performance.now" | undefined {
    if (callee.kind !== "member" || callee.object.kind !== "ident")
      return undefined;
    const std = callee.object.name === "std Date" && callee.start >= STD_BASE;
    const owner = std ? "Date" : callee.object.name;
    const declared = this.ctx.classes().get(owner);
    const hidden =
      declared !== undefined &&
      !(
        owner === "Date" &&
        this.ctx.view().arenas.classNodeOf(declared).start >= STD_BASE
      );
    const constant = this.ctx.byName().get(`const ${owner}`);
    const ownConstant =
      constant !== undefined &&
      !(
        owner === "performance" &&
        this.ctx.view().arenas.bodyOf(constant).start >= STD_BASE
      );
    if (
      (owner !== "Date" && owner !== "performance") ||
      (!std &&
        (this.ctx.lookup(owner, undefined) !== undefined ||
          hidden ||
          this.ctx.byName().has(owner) ||
          ownConstant ||
          this.ctx.enums().has(owner)))
    )
      return undefined;
    // std's Date has UTC and parse as static methods of its own, and std's performance its marks and measures.
    if (
      (owner === "Date" &&
        (callee.name === "UTC" || callee.name === "parse")) ||
      (owner === "performance" && callee.name !== "now")
    )
      return undefined;
    if (callee.name !== "now")
      throw catalogued(
        "E0801",
        "expr.clockUnsupported",
        [owner, callee.name],
        callee.start,
        callee.end,
      );
    return owner === "Date" ? "Date.now" : "performance.now";
  }

  // `JSON.stringify`, `JSON.parse`, `JSON.rawJSON` and `JSON.isRawJSON`, unless a name of the
  // program's hides `JSON`.
  jsonOf(
    this: Mut<this>,
    callee: Ref<Expr>,
  ): "stringify" | "parse" | "rawJSON" | "isRawJSON" | undefined {
    if (
      callee.kind !== "member" ||
      callee.object.kind !== "ident" ||
      callee.object.name !== "JSON"
    )
      return undefined;
    if (
      this.ctx.lookup("JSON", undefined) !== undefined ||
      this.ctx.classes().has("JSON") ||
      this.ctx.byName().has("JSON") ||
      this.ctx.byName().has("const JSON") ||
      this.ctx.enums().has("JSON")
    )
      return undefined;
    const name = callee.name;
    return name === "stringify"
      ? "stringify"
      : name === "parse"
        ? "parse"
        : name === "rawJSON"
          ? "rawJSON"
          : name === "isRawJSON"
            ? "isRawJSON"
            : undefined;
  }

  // `JSON.rawJSON(text)`: std's RawJSON holding text, which must be one JSON primitive.
  /** @throws {CompileError} */
  rawJson(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.typeArgs.length > 0)
      throw catalogued(
        "E0106",
        "expr.noTypeArgs",
        ["JSON.rawJSON"],
        e.start,
        e.end,
      );
    if (e.args.length !== 1 || e.args[0]!.kind === "spread")
      throw catalogued("E0504", "expr.jsonRawArgs", [], e.start, e.end);
    const by = this.interop().stdHelper(
      "JSON.rawJSON",
      "json raw json",
      [cloneExpr(e.args[0]!)],
      e,
    );
    const made = this.ctx.tables().rewrites.replace(e, by);
    return this.receivers().callMade(made);
  }

  // `JSON.isRawJSON(x)`: whether x is a RawJSON, tested as `Error.isError` tests for an error.
  /** @throws {CompileError} */
  isRawJson(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (
      e.typeArgs.length > 0 ||
      e.args.length !== 1 ||
      e.args[0]!.kind === "spread"
    )
      throw catalogued("E0504", "expr.jsonIsRawArgs", [], e.start, e.end);
    const v: Ref<Expr> = e.args[0]!;
    const found = this.ctx.read(v);
    const t = lookedAt(this.ctx, v, found);
    const held = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
    const r = recOf(this.typing(), held);
    if (r?.kind === "dyn" || this.typing().holdsPlainJs(held))
      throw catalogued(
        "E0109",
        "expr.jsonIsRawUnknown",
        [this.typing().show(held)],
        v.start,
        v.end,
      );
    if (held !== t && r?.kind === "union")
      throw unsupported("unsupported.isRawJsonThroughReferences", v);
    testsDyns(this.ctx, held, "RawJSON", "expr.jsonIsRawUnknown", {
      start: v.start,
      end: v.end,
    });
    this.ctx.tables().kindTests.setId(e.id, "RawJSON");
    return { type: "boolean", what: "'JSON.isRawJSON'" };
  }

  // `JSON.stringify(x, replacer?, indent?)`: x written as JSON text, which its type decides,
  // keeping only the keys a list names, in its order, or transforming each value top down through
  // a replacer function, and indented by a number of spaces or a string.
  /** @throws {CompileError} */
  stringify(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.typeArgs.length > 0)
      throw catalogued(
        "E0106",
        "expr.jsonStringifyTypeArgs",
        [],
        e.start,
        e.end,
      );
    if (e.args.length === 0)
      throw catalogued("E0509", "expr.jsonStringifyArgs", [], e.start, e.end);
    if (e.args.length > 3)
      throw catalogued(
        "E0504",
        "expr.jsonStringifyArgsMany",
        [],
        e.args[3]!.start,
        e.args[3]!.end,
      );
    if (e.args.length > 1) {
      const list: Ref<Expr> = e.args[1]!;
      if (list.kind === "arrow" || list.kind === "function")
        return this.stringifyReplaced(e);
    }
    const read = this.ctx.read(e.args[0]!);
    this.interop().jsonable(
      read,
      { start: e.args[0]!.start, end: e.args[0]!.end },
      "written as",
    );
    if (e.args.length > 1) {
      const list: Ref<Expr> = e.args[1]!;
      const keys = this.ctx.tables().typing.arrayType("string");
      if (!writtenEmpty(list, this.ctx.locals())) this.ctx.expect(list, keys);
      const t = this.ctx.read(list);
      if (t !== "null") {
        const lr = recOf(this.typing(), t);
        if (lr !== undefined && (lr.kind === "function" || lr.kind === "closure"))
          return this.stringifyReplaced(e);
        this.ctx.coerceAs(list, t, keys, "expr.jsonStringifyKeys", []);
      }
    }
    if (e.args.length > 2) {
      const indent: Ref<Expr> = e.args[2]!;
      const t = this.ctx.read(indent);
      const r = typeof t === "string" ? undefined : this.typing().rec(t);
      const literal =
        r !== undefined &&
        r.kind === "literal" &&
        r.owner === undefined &&
        typeof r.value !== "boolean";
      if (t !== "null" && t !== "string" && !isNumeric(t) && !literal)
        throw catalogued(
          "E0509",
          "expr.jsonStringifyIndent",
          [this.typing().show(t)],
          indent.start,
          indent.end,
        );
    }
    this.ctx.tables().jsonCalls.set(cloneExpr(e), "stringify");
    return { type: "string", what: "'JSON.stringify'" };
  }

  // `JSON.stringify(x, replacer, indent?)`: x serialized to JSON text, walked top down by std's
  // replacer helper over `Json` values, and formatted with any indent argument.
  /** @throws {CompileError} */
  private stringifyReplaced(
    this: Mut<this>,
    e: Ref<Call>,
  ): { type: Type; what: string } {
    const at = { start: e.start, end: e.end };
    const named: TypeNode = {
      id: nextId(this.ctx.tables().ids),
      kind: "ref",
      name: JSON_VALUE_NAME,
      args: [],
      ...at,
    };
    const omitNode: TypeNode = {
      id: nextId(this.ctx.tables().ids),
      kind: "ref",
      name: JSON_OMIT_NAME,
      args: [],
      ...at,
    };
    const json = this.ctx.resolveType(named);
    const omit = this.ctx.resolveType(omitNode);
    const replaced = this.ctx.tables().typing.unionType([json, omit]);
    let replacer =
      e.args[1]!.kind === "arrow" || e.args[1]!.kind === "function"
        ? this.rewriteReplacerUndefined(e.args[1]!)
        : cloneExpr(e.args[1]!);
    const fn = this.ctx
      .tables()
      .typing.functionType(["key", "value"], ["string", json], replaced);
    this.ctx.expect(replacer, fn);
    const stringified: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee: cloneExpr(e.callee),
      args: [cloneExpr(e.args[0]!)],
      typeArgs: [],
      optional: false,
      ...at,
    };
    let helper = "json stringify replace";
    let args: Expr[] = [stringified, replacer];
    if (e.args.length > 2) {
      const indent: Ref<Expr> = e.args[2]!;
      const t = this.ctx.read(indent);
      const r = typeof t === "string" ? undefined : this.typing().rec(t);
      const literal =
        r !== undefined &&
        r.kind === "literal" &&
        r.owner === undefined &&
        typeof r.value !== "boolean";
      if (t !== "null" && t !== "string" && !isNumeric(t) && !literal)
        throw catalogued(
          "E0509",
          "expr.jsonStringifyIndent",
          [this.typing().show(t)],
          indent.start,
          indent.end,
        );
      if (
        t === "string" ||
        (r !== undefined && r.kind === "literal" && typeof r.value === "string")
      ) {
        helper = "json stringify replace gap";
        args.push(cloneExpr(indent));
      } else if (t !== "null") {
        helper = "json stringify replace spaces";
        const spaces: Expr =
          t === "f64"
            ? cloneExpr(indent)
            : {
                id: nextId(this.ctx.tables().ids),
                kind: "as",
                expr: cloneExpr(indent),
                type: {
                  id: nextId(this.ctx.tables().ids),
                  kind: "ref",
                  name: "f64",
                  args: [],
                  start: indent.start,
                  end: indent.end,
                },
                start: indent.start,
                end: indent.end,
              };
        args.push(spaces);
      }
    }
    const by = this.interop().stdHelper("'JSON.stringify'", helper, args, e);
    const made = this.ctx.tables().rewrites.replace(e, by);
    return this.receivers().callMade(made);
  }

  // Rewrites `undefined` (and bare `return;`) in return positions of an inline `JSON.stringify`
  // replacer to the omit sentinel, so returning `undefined` is distinct from returning `null`.
  private rewriteReplacerUndefined(this: Mut<this>, fn: Ref<Expr>): Expr {
    if (fn.kind !== "arrow" && fn.kind !== "function") return cloneExpr(fn);
    for (const p of fn.params)
      if (p.pattern.kind === "ident" && p.pattern.name === "undefined")
        return cloneExpr(fn);
    let copy = cloneExpr(fn);
    if (fn.kind === "arrow" && copy.kind === "arrow") {
      const span = { start: fn.start, end: fn.end };
      if (Array.isArray(fn.body)) {
        const res = this.rewriteReplacerStmts(fn.body);
        copy.body = res.stmts;
        copy.returnType = this.widenReplacerReturn(
          res.changed,
          fn.returnType,
          span,
        );
      } else {
        const res = this.rewriteReplacerExpr(fn.body);
        copy.body = res.expr;
        copy.returnType = this.widenReplacerReturn(
          res.changed,
          fn.returnType,
          span,
        );
      }
      return copy;
    }
    if (fn.kind === "function" && copy.kind === "function") {
      const res = this.rewriteReplacerStmts(fn.body);
      copy.body = res.stmts;
      copy.returnType = this.widenReplacerReturn(res.changed, fn.returnType, {
        start: fn.start,
        end: fn.end,
      });
    }
    return copy;
  }

  private widenReplacerReturn(
    this: Mut<this>,
    changed: boolean,
    rt: Ref<TypeNode | undefined>,
    at: Span,
  ): TypeNode | undefined {
    if (rt === undefined) {
      return {
        id: nextId(this.ctx.tables().ids),
        kind: "union",
        types: [
          {
            id: nextId(this.ctx.tables().ids),
            kind: "ref",
            name: JSON_VALUE_NAME,
            args: [],
            start: at.start,
            end: at.end,
          },
          {
            id: nextId(this.ctx.tables().ids),
            kind: "ref",
            name: JSON_OMIT_NAME,
            args: [],
            start: at.start,
            end: at.end,
          },
        ],
        start: at.start,
        end: at.end,
      };
    }
    if (!changed || !this.replacerWidensReturn(rt)) return cloneTypeNode(rt);
    return {
      id: nextId(this.ctx.tables().ids),
      kind: "union",
      types: [
        cloneTypeNode(rt),
        {
          id: nextId(this.ctx.tables().ids),
          kind: "ref",
          name: JSON_OMIT_NAME,
          args: [],
          start: rt.start,
          end: rt.end,
        },
      ],
      start: rt.start,
      end: rt.end,
    };
  }

  private replacerWidensReturn(t: Ref<TypeNode>): boolean {
    if (t.kind === "ref")
      return (
        t.name === "undefined" ||
        t.name === "Json" ||
        t.name === JSON_VALUE_NAME
      );
    if (t.kind === "union")
      return t.types.some((m) => this.replacerWidensReturn(m));
    return false;
  }

  private rewriteReplacerExpr(
    this: Mut<this>,
    expr: Ref<Expr>,
  ): { expr: Expr; changed: boolean } {
    if (
      expr.kind === "ident" &&
      expr.name === "undefined" &&
      !this.ctx.locals().has(expr)
    ) {
      return {
        expr: this.interop().stdHelper(
          "'JSON.stringify'",
          "json omitted",
          [],
          expr,
        ),
        changed: true,
      };
    }
    if (expr.kind === "conditional") {
      const t = this.rewriteReplacerExpr(expr.then);
      const f = this.rewriteReplacerExpr(expr.else);
      if (!t.changed && !f.changed)
        return { expr: cloneExpr(expr), changed: false };
      let copy = cloneExpr(expr);
      if (copy.kind === "conditional") {
        copy.then = t.expr;
        copy.else = f.expr;
      }
      return { expr: copy, changed: true };
    }
    if (expr.kind === "match") {
      let anyChanged = false;
      let copy = cloneExpr(expr);
      if (copy.kind === "match") {
        for (let i: usize = 0; i < expr.arms.length; i++) {
          const armBody: Ref<Expr | Extract<Stmt, { kind: "block" }>> =
            expr.arms[i]!.body;
          if (armBody.kind === "block") {
            const res = this.rewriteReplacerStmts(armBody.body);
            if (res.changed) {
              anyChanged = true;
              copy.arms[i]!.body = {
                id: armBody.id,
                kind: "block",
                body: res.stmts,
                start: armBody.start,
                end: armBody.end,
              };
            }
          } else {
            const res = this.rewriteReplacerExpr(armBody);
            if (res.changed) {
              anyChanged = true;
              copy.arms[i]!.body = res.expr;
            }
          }
        }
      }
      return { expr: copy, changed: anyChanged };
    }
    return { expr: cloneExpr(expr), changed: false };
  }

  private rewriteReplacerStmt(
    this: Mut<this>,
    s: Ref<Stmt>,
  ): { stmt: Stmt; changed: boolean } {
    let copy = cloneStmt(s);
    if (s.kind === "return" && copy.kind === "return") {
      if (s.value === undefined) {
        copy.value = this.interop().stdHelper(
          "'JSON.stringify'",
          "json omitted",
          [],
          { start: copy.start, end: copy.end },
        );
        return { stmt: copy, changed: true };
      }
      const res = this.rewriteReplacerExpr(s.value);
      if (res.changed) copy.value = res.expr;
      return { stmt: copy, changed: res.changed };
    }
    if (s.kind === "block" && copy.kind === "block") {
      const res = this.rewriteReplacerStmts(s.body);
      if (res.changed) copy.body = res.stmts;
      return { stmt: copy, changed: res.changed };
    }
    if (s.kind === "while" && copy.kind === "while") {
      const res = this.rewriteReplacerStmts(s.body);
      if (res.changed) copy.body = res.stmts;
      return { stmt: copy, changed: res.changed };
    }
    if (s.kind === "doWhile" && copy.kind === "doWhile") {
      const res = this.rewriteReplacerStmts(s.body);
      if (res.changed) copy.body = res.stmts;
      return { stmt: copy, changed: res.changed };
    }
    if (s.kind === "for" && copy.kind === "for") {
      const res = this.rewriteReplacerStmts(s.body);
      if (res.changed) copy.body = res.stmts;
      return { stmt: copy, changed: res.changed };
    }
    if (
      (s.kind === "forIn" || s.kind === "forOf") &&
      (copy.kind === "forIn" || copy.kind === "forOf")
    ) {
      const res = this.rewriteReplacerStmts(s.body);
      if (res.changed) copy.body = res.stmts;
      return { stmt: copy, changed: res.changed };
    }
    if (s.kind === "if" && copy.kind === "if") {
      const t = this.rewriteReplacerStmts(s.then);
      if (t.changed) copy.then = t.stmts;
      let changed = t.changed;
      if (s.else !== undefined) {
        const f = this.rewriteReplacerStmts(s.else);
        if (f.changed) {
          copy.else = f.stmts;
          changed = true;
        }
      }
      return { stmt: copy, changed };
    }
    if (s.kind === "labeled" && copy.kind === "labeled") {
      const res = this.rewriteReplacerStmt(s.body);
      if (res.changed) copy.body = res.stmt;
      return { stmt: copy, changed: res.changed };
    }
    if (s.kind === "switch" && copy.kind === "switch") {
      let changed = false;
      for (let i: usize = 0; i < s.cases.length; i++) {
        const res = this.rewriteReplacerStmts(s.cases[i]!.body);
        if (res.changed) {
          copy.cases[i]!.body = res.stmts;
          changed = true;
        }
      }
      return { stmt: copy, changed };
    }
    if (s.kind === "try" && copy.kind === "try") {
      const b = this.rewriteReplacerStmts(s.block);
      if (b.changed) copy.block = b.stmts;
      let changed = b.changed;
      if (s.handler !== undefined) {
        const h = this.rewriteReplacerStmts(s.handler);
        if (h.changed) {
          copy.handler = h.stmts;
          changed = true;
        }
      }
      if (s.finalizer !== undefined) {
        const f = this.rewriteReplacerStmts(s.finalizer);
        if (f.changed) {
          copy.finalizer = f.stmts;
          changed = true;
        }
      }
      return { stmt: copy, changed };
    }
    return { stmt: copy, changed: false };
  }

  private rewriteReplacerStmts(
    this: Mut<this>,
    stmts: Ref<Stmt[]>,
  ): { stmts: Stmt[]; changed: boolean } {
    let out: Stmt[] = [];
    let changed = false;
    for (const s of stmts) {
      const res = this.rewriteReplacerStmt(s);
      if (res.changed) changed = true;
      out.push(res.stmt);
    }
    return { stmts: out, changed };
  }

  // `JSON.parse<T>(s)`: s read as a T, throwing a JsonError when it isn't one.
  /** @throws {CompileError} */
  jsonParse(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    // Without a type it reads the dynamic `Json` value, as TypeScript's gives `any`.
    if (e.typeArgs.length > 1)
      throw catalogued("E0106", "expr.jsonParseTypeArgs", [], e.start, e.end);
    if (e.args.length > 2)
      throw new CompileError(
        "E0504",
        "'JSON.parse' takes the text to read and a reviver",
        e.args[2]!.start,
        e.args[2]!.end,
      );
    if (e.args.length === 2) return this.revived(e);
    if (e.args.length === 0)
      throw catalogued("E0509", "expr.jsonParseArgs", [], e.start, e.end);
    const written: TypeNode =
      e.typeArgs.length > 0
        ? cloneTypeNode(e.typeArgs[0]!)
        : {
            id: nextId(this.ctx.tables().ids),
            kind: "ref",
            name: JSON_VALUE_NAME,
            args: [],
            start: e.start,
            end: e.end,
          };
    const t = this.ctx.resolveType(written);
    this.interop().jsonable(
      t,
      { start: written.start, end: written.end },
      "read from",
    );
    if (this.typing().holdsRef(t))
      throw catalogued(
        "E0509",
        "expr.jsonParseRefs",
        [this.typing().show(t)],
        written.start,
        written.end,
      );
    if (this.ctx.tables().typing.holdsPattern(t))
      throw unsupported(
        "unsupported.templateLiteralPatternTypesInJson",
        written,
      );
    if (
      this.typing().holdsPart(
        t,
        (u) =>
          this.typing().isTuple(u) &&
          this.typing().tailOf(u as ObjectType).length > 0,
      )
    )
      throw unsupported(
        "unsupported.tuplesWithElementsAfterRestInJsonParse",
        written,
      );
    // Reading builds an instance without its constructor, so nothing would say it is one to dispose.
    if (this.typing().holdsPart(t, (u) => this.typing().disposable(u)))
      throw catalogued(
        "E0509",
        "expr.jsonParseDisposable",
        [],
        written.start,
        written.end,
      );
    if (
      this.typing().holdsPart(t, (u) => {
        const r = recOf(this.typing(), u);
        return r !== undefined && r.kind === "class" && r.raw === true;
      })
    )
      throw catalogued(
        "E0509",
        "expr.jsonParseRaw",
        [],
        written.start,
        written.end,
      );
    const hidden = this.typing().holdsPart(t, (u) => {
      const r = recOf(this.typing(), u);
      return (
        r !== undefined &&
        r.kind === "class" &&
        r.date !== true &&
        r.fields.some((f) => f.name.startsWith("#"))
      );
    });
    if (hidden)
      throw catalogued(
        "E0509",
        "expr.jsonParsePrivate",
        [],
        written.start,
        written.end,
      );
    const s = this.ctx.read(e.args[0]!);
    if (!stringLike(this.ctx.tables().typing, s))
      throw catalogued(
        "E0509",
        "expr.jsonParseString",
        [this.typing().show(s)],
        e.args[0]!.start,
        e.args[0]!.end,
      );
    if (s !== "string") this.ctx.coerce(e.args[0]!, s, "string", "");
    const error = this.ctx
      .view()
      .arenas.classOf(this.ctx.classes().get("JsonError")!).type;
    this.ctx.raise(e, error, "'JSON.parse'");
    this.ctx.tables().jsonCalls.set(cloneExpr(e), "parse");
    return { type: t, what: "'JSON.parse'" };
  }

  // `JSON.parse(text, reviver)`: the text read as a Json value, then each value handed to the
  // reviver bottom up by std's walk. With a type argument the revived value is written out and
  // read back as that type, so the typed reader checks it.
  /** @throws {CompileError} */
  private revived(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    const at = { start: e.start, end: e.end };
    const named: TypeNode = {
      id: nextId(this.ctx.tables().ids),
      kind: "ref",
      name: JSON_VALUE_NAME,
      args: [],
      ...at,
    };
    const json = this.ctx.resolveType(named);
    const reviver = cloneExpr(e.args[1]!);
    const fn = this.ctx
      .tables()
      .typing.functionType(["key", "value"], ["string", json], json);
    this.ctx.expect(reviver, fn);
    const parsed: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee: cloneExpr(e.callee),
      args: [cloneExpr(e.args[0]!)],
      typeArgs: [],
      optional: false,
      ...at,
    };
    let by = this.interop().stdHelper(
      "'JSON.parse'",
      "json revive",
      [parsed, reviver],
      e,
    );
    if (e.typeArgs.length > 0) {
      const object: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "ident",
        name: "JSON",
        ...at,
      };
      const stringify: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "member",
        object,
        name: "stringify",
        optional: false,
        ...at,
      };
      const written: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "call",
        callee: stringify,
        args: [by],
        typeArgs: [],
        optional: false,
        ...at,
      };
      by = {
        id: nextId(this.ctx.tables().ids),
        kind: "call",
        callee: cloneExpr(e.callee),
        args: [written],
        typeArgs: e.typeArgs.map((t) => cloneTypeNode(t)),
        optional: false,
        ...at,
      };
    }
    const made = this.ctx.tables().rewrites.replace(e, by);
    return this.receivers().callMade(made);
  }

  // `v.a` on a dynamic `Json`: its field `a`, or null where v is no object or has none, so a path
  // `v.a.b` reads as far as it goes.
  /** @throws {CompileError} */
  jsonField(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>): Type {
    const at = { start: e.start, end: e.end };
    const key: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "string",
      value: e.name,
      ...at,
    };
    const helper: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "ident",
      name: "json field",
      ...at,
    };
    const none: TypeNode[] = [];
    const call: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "call",
      callee: helper,
      args: [cloneExpr(e.object), key],
      typeArgs: none,
      optional: false,
      ...at,
    };
    const made = this.expecting().become(e, call);
    return this.ctx.typeOf(made);
  }

  // `v.at(pointer)` on a dynamic `Json`: the value a JSON Pointer names, like '/items/0/name', or
  // null where it names nothing.
  /** @throws {CompileError} */
  jsonAt(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } {
    if (e.args.length !== 1)
      throw new CompileError(
        "E0504",
        "'at' on a 'Json' value takes a JSON Pointer, like 'v.at(\"/items/0/name\")'",
        e.start,
        e.end,
      );
    const pointer: Ref<Expr> = e.args[0]!;
    if (
      pointer.kind === "string" &&
      pointer.value !== "" &&
      !pointer.value.startsWith("/")
    )
      throw new CompileError(
        "E0504",
        `a JSON Pointer is empty or starts with '/', like '/${pointer.value}'`,
        pointer.start,
        pointer.end,
      );
    const helper: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "ident",
      name: "json at",
      start: callee.start,
      end: callee.end,
    };
    const none: TypeNode[] = [];
    const by: Expr = {
      ...e,
      callee: helper,
      args: [cloneExpr(callee.object), cloneExpr(pointer)],
      typeArgs: none,
    };
    const made = this.ctx.tables().rewrites.replace(e, by);
    return this.receivers().callMade(made);
  }

  // `structuredClone(x)`: a deep copy, which is `x.clone()`. JavaScript's can't copy a function,
  // so this refuses one too, though a closure can be cloned.
  /** @throws {CompileError} */
  structuredClone(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.optional)
      throw catalogued(
        "E0505",
        "expr.alwaysThere",
        ["structuredClone"],
        e.start,
        e.end,
      );
    if (e.typeArgs.length > 0)
      throw catalogued(
        "E0106",
        "expr.structuredCloneTypeArgs",
        [],
        e.start,
        e.end,
      );
    if (e.args.length === 0)
      throw catalogued("E0504", "expr.structuredCloneArgs", [], e.start, e.end);
    if (e.args.length > 1)
      throw unsupported("unsupported.structuredCloneOptions", e.args[1]!);
    const x: Ref<Expr> = e.args[0]!;
    if (x.kind === "spread")
      throw catalogued(
        "E0504",
        "expr.structuredCloneSpread",
        [],
        x.start,
        x.end,
      );
    const at = { start: e.start, end: e.end };
    const callee: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "member",
      object: cloneExpr(x),
      name: "clone",
      optional: false,
      ...at,
    };
    const made = this.ctx.tables().rewrites.replace(e, {
      id: 0,
      kind: "call",
      callee,
      args: [],
      typeArgs: [],
      optional: false,
      ...at,
    });
    let result: { type: Type; what: string } | undefined;
    try {
      result = this.receivers().callMade(made);
    } catch (err) {
      if (err instanceof CompileError && err.code === "E0213")
        throw catalogued(
          "E0213",
          "expr.structuredCloneAsClone",
          [err.message],
          x.start,
          x.end,
        );
      throw err;
    }
    const stored = this.ctx.tables().typing.lower(result!.type);
    for (const u of this.typing().partsOf(stored)) {
      const kind = typeof u === "string" ? undefined : this.typing().kindOf(u);
      if (kind !== "closure" && kind !== "function") continue;
      throw u === stored
        ? catalogued(
            "E0213",
            "expr.structuredCloneFunction",
            [],
            x.start,
            x.end,
          )
        : catalogued(
            "E0213",
            "expr.structuredCloneHoldsFunction",
            [this.typing().show(u)],
            x.start,
            x.end,
          );
    }
    return { type: result!.type, what: "'structuredClone'" };
  }

  // The global `Number`, unless a name of the program's hides it.
  isNumberGlobal(this: Mut<this>, e: Ref<Expr>): boolean {
    return e.kind === "ident" && e.name === "Number" && this.unhidden("Number");
  }

  // `Number.isNaN(x)` and the other predicates call the prelude's on the number as an 'f64', which
  // every sized integer converts to.
  /** @throws {CompileError} */
  numberPredicate(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } {
    const what = `'Number.${callee.name}'`;
    if (callee.optional || e.optional)
      throw catalogued("E0505", "expr.numberAlwaysThere", [], e.start, e.end);
    if (e.typeArgs.length > 0)
      throw catalogued("E0106", "expr.callNoTypeArg", [what], e.start, e.end);
    if (e.args.length !== 1)
      throw catalogued("E0504", "expr.callOneNumber", [what], e.start, e.end);
    const a: Ref<Expr> = e.args[0]!;
    const f64: TypeNode = {
      id: nextId(this.ctx.tables().ids),
      kind: "ref",
      name: "f64",
      args: [],
      start: a.start,
      end: a.end,
    };
    const arg: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "as",
      expr: cloneExpr(a),
      type: f64,
      start: a.start,
      end: a.end,
    };
    this.ctx.tables().numericAs.addId(arg.id);
    const by = this.interop().stdHelper(
      `Number.${callee.name}`,
      NUMBER_PREDICATES[callee.name]!,
      [arg],
      e,
    );
    const made = this.ctx.tables().rewrites.replace(e, by);
    return this.receivers().callMade(made);
  }

  // `RegExp.escape(s)`: escaped while compiling when its text is known there, as a literal's is,
  // and by the prelude's function otherwise.
  /** @throws {CompileError} */
  regexEscape(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.optional)
      throw new CompileError(
        "E0505",
        "'RegExp' is always there, so 'RegExp.escape' is called without '?.'",
        e.start,
        e.end,
      );
    if (e.typeArgs.length > 0)
      throw new CompileError(
        "E0106",
        "'RegExp.escape' takes no type argument",
        e.start,
        e.end,
      );
    if (e.args.length !== 1 || e.args[0]!.kind === "spread")
      throw new CompileError(
        "E0504",
        "'RegExp.escape' takes one string",
        e.start,
        e.end,
      );
    const known = knownText(e);
    if (known === undefined) {
      const by = this.interop().stdHelper(
        "RegExp.escape",
        "regexp escape",
        [cloneExpr(e.args[0]!)],
        e,
      );
      const made = this.ctx.tables().rewrites.replace(e, by);
      return this.receivers().callMade(made);
    }
    const folded = this.ctx.tables().rewrites.replace(e, {
      id: 0,
      kind: "string",
      value: known,
      start: e.start,
      end: e.end,
    });
    return { type: this.ctx.value(folded), what: "'RegExp.escape'" };
  }

  // The global `Math`, unless a name of the program's hides it.
  isMath(this: Mut<this>, e: Ref<Expr>): boolean {
    return (
      e.kind === "ident" &&
      e.name === "Math" &&
      this.ctx.lookup("Math", undefined) === undefined &&
      !this.ctx.classes().has("Math") &&
      !this.ctx.byName().has("Math") &&
      !this.ctx.byName().has("const Math") &&
      !this.ctx.enums().has("Math")
    );
  }

  // `Math.abs`, `sign`, `min`, `max`, `imul` and `clz32` keep the numeric type they are given, a
  // literal taking the type of the numbers beside it as with an operator; `floor`, `trunc`,
  // `round` and `ceil` keep an integer in its own type (refusing `ceil` and `round` straight over
  // integer division, whose decimals were already dropped); the rest take `f64` or an integer as
  // `f64` and give `f64`.
  /** @throws {CompileError} */
  mathCall(
    this: Mut<this>,
    e: Ref<Call>,
    name: string,
  ): { type: Type; what: string } {
    const what = `'Math.${name}'`;
    if (e.typeArgs.length > 0)
      throw catalogued("E0106", "expr.callNoTypeArg", [what], e.start, e.end);
    if (name === "random") {
      if (e.args.length > 0)
        throw catalogued(
          "E0504",
          "expr.noArgs",
          ["Math.random"],
          e.start,
          e.end,
        );
      this.ctx.tables().clocks.setId(e.id, "Math.random");
      return { type: "f64", what };
    }
    // `Math.sumPrecise(xs)` sums f64s as Math's other functions take them, so an array literal's
    // integers are f64 too.
    if (name === "sumPrecise") {
      if (e.args.length !== 1 || e.args[0]!.kind === "spread")
        throw catalogued("E0504", "expr.sumPreciseArgs", [], e.start, e.end);
      const xs: Ref<Expr> = e.args[0]!;
      if (xs.kind === "array") {
        const numbers = this.ctx.tables().typing.arrayType("f64");
        this.ctx.expect(xs, numbers);
      }
      const arg = cloneExpr(xs);
      // The helper takes an Iterable, which gives a literal, maybe empty, no element type, so the
      // literal is typed as `Array.of<f64>` types its own.
      const f64: TypeNode = {
        id: nextId(this.ctx.tables().ids),
        kind: "ref",
        name: "f64",
        args: [],
        start: xs.start,
        end: xs.end,
      };
      if (arg.kind === "array") this.ctx.tables().ofElements.setId(arg.id, f64);
      const by = this.interop().stdHelper(
        "Math.sumPrecise",
        "math sum precise",
        [arg],
        e,
      );
      const made = this.ctx.tables().rewrites.replace(e, by);
      return this.receivers().callMade(made);
    }
    const arity = MATH_FLOAT[name];
    if (arity !== undefined) {
      if (e.args.length !== arity)
        throw catalogued(
          "E0504",
          arity === 1
            ? "expr.callOneNumber"
            : arity === 2
              ? "expr.callTwoNumbers"
              : "expr.callThreeNumbers",
          [what],
          e.start,
          e.end,
        );
      if (
        name === "floor" ||
        name === "trunc" ||
        name === "round" ||
        name === "ceil"
      ) {
        const a: Ref<Expr> = e.args[0]!;
        const read = this.ctx.read(a);
        const t = brandBase(this.typing(), read);
        if (
          t === "f64" ||
          (this.ctx.literalOnly(a, true) && this.ctx.adapt(a, "f64"))
        ) {
          this.ctx.tables().maths.addId(e.id);
          return { type: "f64", what };
        }
        if (isInteger(t)) {
          if ((name === "ceil" || name === "round") && isIntDivision(a))
            throw catalogued(
              "E0111",
              "expr.mathIntDivision",
              [what, this.typing().show(t), `Math.${name}`],
              a.start,
              a.end,
            );
          this.ctx.tables().maths.addId(e.id);
          return { type: t, what };
        }
        throw isNumeric(t)
          ? catalogued(
              "E0111",
              "expr.mathTakesF64",
              [what, this.typing().show("f64"), this.typing().show(t)],
              a.start,
              a.end,
            )
          : catalogued(
              "E0111",
              "expr.callTakesNumber",
              [what, this.typing().show(t)],
              a.start,
              a.end,
            );
      }
      for (const a of e.args) {
        const read = this.ctx.read(a);
        const t = brandBase(this.typing(), read);
        if (
          t === "f64" ||
          (this.ctx.literalOnly(a, true) && this.ctx.adapt(a, "f64")) ||
          isInteger(t)
        )
          continue;
        throw isNumeric(t)
          ? catalogued(
              "E0111",
              "expr.mathTakesF64",
              [what, this.typing().show("f64"), this.typing().show(t)],
              a.start,
              a.end,
            )
          : catalogued(
              "E0111",
              "expr.callTakesNumber",
              [what, this.typing().show(t)],
              a.start,
              a.end,
            );
      }
      this.ctx.tables().maths.addId(e.id);
      return { type: "f64", what };
    }
    if (!["abs", "sign", "min", "max", "imul", "clz32"].includes(name))
      throw catalogued("E0801", "expr.mathNoFunction", [name], e.start, e.end);
    const many = name === "min" || name === "max";
    // `Math.max(...xs)`: the numbers gathered into one array, folded while running.
    if (many && this.spreading(e)) {
      const gathered = this.gather(e, undefined, what);
      const element = isArray(this.typing(), gathered)
        ? brandBase(
            this.typing(),
            this.typing().rec(gathered as ArrayType).element,
          )
        : gathered;
      if (!isNumeric(element))
        throw catalogued(
          "E0504",
          "expr.callTakesNumbers",
          [what, this.typing().show(element)],
          e.start,
          e.end,
        );
      this.ctx.tables().maths.addId(e.id);
      return { type: element, what };
    }
    const count: usize = name === "imul" ? 2 : 1;
    if (many ? e.args.length === 0 : e.args.length !== count)
      throw catalogued(
        "E0504",
        many
          ? "expr.callNumbers"
          : count === 2
            ? "expr.callTwoNumbers"
            : "expr.callOneNumber",
        [what],
        e.start,
        e.end,
      );
    let given: Type[] = [];
    for (const a of e.args) {
      const read = this.ctx.read(a);
      given.push(brandBase(this.typing(), read));
    }
    for (let i: usize = 0; i < given.length; i++) {
      if (!isNumeric(given[i]!))
        throw catalogued(
          "E0504",
          "expr.callTakesNumbers",
          [what, this.typing().show(given[i]!)],
          e.args[i]!.start,
          e.args[i]!.end,
        );
    }
    let to: Type = "i64";
    let chosen = false;
    for (let i: usize = 0; i < e.args.length; i++) {
      if (
        !this.ctx.literalOnly(e.args[i]!, true) &&
        !this.ctx.isCandidate(e.args[i]!)
      ) {
        to = given[i]!;
        chosen = true;
        break;
      }
    }
    if (!chosen) {
      for (let i: usize = 0; i < e.args.length; i++) {
        if (!this.ctx.literalOnly(e.args[i]!, true)) {
          to = given[i]!;
          chosen = true;
          break;
        }
      }
    }
    if (!chosen) for (const g of given) if (isFloat(g)) to = "f64";
    for (let i: usize = 0; i < e.args.length; i++) {
      if (given[i] !== to && !this.ctx.adapt(e.args[i]!, to))
        throw catalogued(
          "E0111",
          "expr.callNumbersOneType",
          [what, this.typing().show(to), this.typing().show(given[i]!)],
          e.args[i]!.start,
          e.args[i]!.end,
        );
    }
    this.ctx.tables().maths.addId(e.id);
    return { type: to, what };
  }

  // A typed array's byte length, byte offset, element size and buffer. It owns its elements from
  // the start of its own buffer, so its offset is 0 and its buffer is a copy of its bytes.
  /** @throws {CompileError} */
  typedMember(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
    name: TypedName,
  ): Type {
    const at = { start: e.start, end: e.end };
    const size = typedSize(name);
    if (this.receivers().linked(e))
      throw unsupported(
        "unsupported.optionalChainsReadingTypedArrayProperties",
        e,
      );
    this.ctx.exprsState.once.add(e.object.id);
    let to: Expr;
    if (e.name === "BYTES_PER_ELEMENT")
      to = this.coercion().intAt(BigInt(size), at);
    else if (e.name === "byteOffset") {
      const id = nextId(this.ctx.tables().ids);
      const zero = this.coercion().intAt(0n, at);
      const usize: TypeNode = {
        id: nextId(this.ctx.tables().ids),
        kind: "ref",
        name: "usize",
        args: [],
        ...at,
      };
      to = { id, kind: "as", expr: zero, type: usize, ...at };
    } else if (e.name === "buffer") {
      const typed = this.ctx.tables().typing.typedArray(name);
      const element = this.typing().rec(typed).element;
      const helper =
        name === "Float16Array"
          ? "array typed buffer f16"
          : `array typed buffer ${typedElement(this.typing(), element)}`;
      const bytes = this.coercion().intAt(BigInt(size), at);
      to = this.builtins().typedCall(helper, [cloneExpr(e.object), bytes], at);
    } else {
      const length: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "member",
        object: cloneExpr(e.object),
        name: "length",
        optional: false,
        ...at,
      };
      if (size === 1) to = length;
      else {
        const id = nextId(this.ctx.tables().ids);
        to = {
          id,
          kind: "binary",
          op: "*",
          left: length,
          right: this.coercion().intAt(BigInt(size), at),
          ...at,
        };
      }
    }
    const made = this.expecting().become(e, to);
    return this.ctx.typeOf(made);
  }

  // `Uint8Array.from(xs, f?)` and `Uint8Array.of(...)`: a typed array of the elements given, or of
  // what f makes of each; `Uint8Array.BYTES_PER_ELEMENT` is its element's size.
  /** @throws {CompileError} */
  typedStatic(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
    name: TypedName,
  ): { type: Type; what: string } {
    const typed = this.ctx.tables().typing.typedArray(name);
    const at = { start: e.start, end: e.end };
    if (e.typeArgs.length > 0)
      throw catalogued(
        "E0106",
        "expr.noTypeArgs",
        [`${name}.${callee.name}`],
        e.start,
        e.end,
      );
    // `Uint8Array.fromBase64(s, options?)` and `Uint8Array.fromHex(s)`, as `u8`'s are, giving a
    // Uint8Array.
    if (name === "Uint8Array" && BYTE_DECODERS[callee.name] !== undefined) {
      const most: usize = callee.name === "fromBase64" ? 2 : 1;
      if (e.args.length < 1 || e.args.length > most)
        throw catalogued(
          "E0504",
          most === 1 ? "expr.uint8FromHexArgs" : "expr.uint8FromBase64Args",
          [],
          e.start,
          e.end,
        );
      this.builtins().refuseSpread(e.args);
      let args: Expr[] = [];
      for (const a of e.args) args.push(cloneExpr(a));
      const call = this.builtins().typedCall(
        BYTE_DECODERS[callee.name]!,
        args,
        at,
      );
      return {
        type: this.coercion().typedAs(e, call, typed),
        what: `'Uint8Array.${callee.name}'`,
      };
    }
    if (
      name === "ArrayBuffer" ||
      (callee.name !== "from" && callee.name !== "of")
    )
      throw catalogued(
        "E0502",
        name === "ArrayBuffer"
          ? "expr.typedNoStatic"
          : "expr.typedNoStaticMake",
        [name, callee.name],
        callee.start,
        callee.end,
      );
    this.builtins().refuseSpread(e.args);
    if (callee.name === "of") {
      let elements: Elements = [];
      for (const a of e.args) elements.push(cloneExpr(a));
      const made: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "array",
        elements,
        ...at,
      };
      return {
        type: this.coercion().typedAs(e, made, typed),
        what: `'${name}.of'`,
      };
    }
    if (e.args.length < 1 || e.args.length > 2)
      throw catalogued("E0504", "expr.typedFromArgs", [name], e.start, e.end);
    if (e.args.length > 1) {
      const mapped: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "call",
        callee: {
          id: nextId(this.ctx.tables().ids),
          kind: "member",
          object: cloneExpr(e.args[0]!),
          name: "map",
          optional: false,
          ...at,
        },
        args: [cloneExpr(e.args[1]!)],
        typeArgs: [],
        optional: false,
        ...at,
      };
      const wrapped =
        name === "Float16Array"
          ? this.builtins().typedCall("array typed copy f16", [mapped], at)
          : mapped;
      return {
        type: this.coercion().typedAs(e, wrapped, typed, true),
        what: `'${name}.from'`,
      };
    }
    const made: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "new",
      callee: { id: nextId(this.ctx.tables().ids), kind: "ident", name, ...at },
      args: [cloneExpr(e.args[0]!)],
      typeArgs: [],
      ...at,
    };
    return {
      type: this.coercion().typedAs(e, made, typed),
      what: `'${name}.from'`,
    };
  }

  // Node's Buffer statics, through std's Buffer helpers: `from` text in an encoding or bytes to
  // copy, `alloc` zeros or a fill, `concat`, `byteLength` of text in UTF-8, and `compare`.
  /** @throws {CompileError} */
  bufferStatic(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } {
    const typed = this.ctx.tables().typing.typedArray("Buffer");
    const at = { start: e.start, end: e.end };
    const what = `'Buffer.${callee.name}'`;
    const args: Ref<Expr[]> = e.args;
    if (e.typeArgs.length > 0)
      throw catalogued("E0106", "expr.callNoTypeArgs", [what], e.start, e.end);
    this.builtins().refuseSpread(args);
    if (callee.name === "from") {
      bufferArity(e, 1, 2, "expr.bufferFromArgs");
      const source: Ref<Expr> = args[0]!;
      const t = this.ctx.value(source);
      this.ctx.exprsState.once.add(source.id);
      const held = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
      if (stringLike(this.ctx.tables().typing, held)) {
        const encoding = this.bufferEncoding(
          args.length > 1 ? args[1]! : undefined,
          at,
        );
        const call = this.builtins().typedCall(
          "array buffer from",
          [cloneExpr(source), encoding],
          at,
        );
        return { type: this.coercion().typedAs(e, call, typed), what };
      }
      if (args.length > 1)
        throw catalogued(
          "E0504",
          "expr.bufferFromEncoding",
          [],
          args[1]!.start,
          args[1]!.end,
        );
      const made: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "new",
        callee: {
          id: nextId(this.ctx.tables().ids),
          kind: "ident",
          name: "Buffer",
          ...at,
        },
        args: [cloneExpr(source)],
        typeArgs: [],
        ...at,
      };
      return { type: this.coercion().typedAs(e, made, typed), what };
    }
    if (callee.name === "alloc" || callee.name === "allocUnsafe") {
      bufferArity(e, 1, 2, "expr.bufferAllocArgs", [callee.name]);
      const fill =
        args.length > 1
          ? this.builtins().arrayLength(args[1]!, false)
          : this.coercion().intAt(0n, at);
      const size = this.builtins().arrayLength(args[0]!, true);
      const call = this.builtins().typedCall(
        "array buffer alloc",
        [size, fill],
        at,
      );
      return { type: this.coercion().typedAs(e, call, typed), what };
    }
    if (callee.name === "concat") {
      bufferArity(e, 1, 2, "expr.bufferConcatArgs");
      const total =
        args.length > 1
          ? this.builtins().arrayLength(args[1]!, false)
          : this.coercion().intAt(-1n, at);
      const call = this.builtins().typedCall(
        "array buffer concat",
        [cloneExpr(args[0]!), total],
        at,
      );
      return { type: this.coercion().typedAs(e, call, typed), what };
    }
    let call: Expr;
    if (callee.name === "byteLength") {
      bufferArity(e, 1, 2, "expr.bufferByteLengthArgs");
      const source: Ref<Expr> = args[0]!;
      const t = this.ctx.value(source);
      this.ctx.exprsState.once.add(source.id);
      const held = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
      const encoding: Ref<Expr> | undefined =
        args.length > 1 ? args[1]! : undefined;
      if (
        encoding !== undefined &&
        !(
          encoding.kind === "string" &&
          (encoding.value === "utf8" || encoding.value === "utf-8")
        )
      )
        throw catalogued(
          "E0504",
          "expr.bufferByteLengthEncoding",
          [],
          encoding.start,
          encoding.end,
        );
      call = isArray(this.typing(), held)
        ? {
            id: nextId(this.ctx.tables().ids),
            kind: "member",
            object: cloneExpr(source),
            name: "length",
            optional: false,
            ...at,
          }
        : this.builtins().typedCall(
            "array buffer byte length",
            [cloneExpr(source)],
            at,
          );
    } else if (callee.name === "compare") {
      bufferArity(e, 2, 2, "expr.bufferCompareArgs");
      call = this.builtins().typedCall(
        "array buffer compare",
        [cloneExpr(args[0]!), cloneExpr(args[1]!)],
        at,
      );
    } else
      throw catalogued(
        "E0801",
        "expr.bufferStaticUnsupported",
        [what, BUFFER_STATICS.join(", ")],
        callee.start,
        callee.end,
      );
    const made = this.expecting().become(e, call);
    return this.receivers().callMade(made);
  }

  // A Buffer's own methods, through std's Buffer helpers, which borrow it.
  /** @throws {CompileError} */
  private bufferCall(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): { type: Type; what: string } {
    const at = { start: e.start, end: e.end };
    const args: Ref<Expr[]> = e.args;
    if (this.receivers().linked(callee))
      throw unsupported(
        "unsupported.optionalChainsCallingBufferMethods",
        callee,
      );
    if (e.typeArgs.length > 0)
      throw catalogued(
        "E0106",
        "expr.noTypeArgs",
        [callee.name],
        e.start,
        e.end,
      );
    this.builtins().refuseSpread(args);
    const object = cloneExpr(callee.object);
    let call: Expr;
    const read = BUFFER_WIDTHS.get(callee.name);
    if (read !== undefined) {
      if (args.length > 1)
        throw catalogued(
          "E0504",
          "expr.optionalOffset",
          [callee.name],
          e.start,
          e.end,
        );
      const offset =
        args.length > 0
          ? this.builtins().arrayLength(args[0]!, false)
          : this.coercion().intAt(0n, at);
      const little: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "bool",
        value: callee.name.endsWith("LE"),
        ...at,
      };
      call = this.builtins().typedCall(
        `array buffer read ${read}`,
        [object, offset, little],
        at,
      );
    } else if (BUFFER_WRITE_WIDTHS.get(callee.name) !== undefined) {
      const width = BUFFER_WRITE_WIDTHS.get(callee.name)!;
      if (args.length < 1 || args.length > 2)
        throw catalogued(
          "E0504",
          "expr.bufferWriteValueArgs",
          [callee.name],
          e.start,
          e.end,
        );
      const offset =
        args.length > 1
          ? this.builtins().arrayLength(args[1]!, false)
          : this.coercion().intAt(0n, at);
      const little: Expr = {
        id: nextId(this.ctx.tables().ids),
        kind: "bool",
        value: callee.name.endsWith("LE"),
        ...at,
      };
      // A 64-bit write takes a bigint as Node's does; the others any number, made the helper's.
      const value =
        width === "u64" || width === "i64"
          ? cloneExpr(args[0]!)
          : this.numberAs(
              args[0]!,
              width === "f32" || width === "f64" ? "f64" : "i64",
            );
      call = this.builtins().typedCall(
        `array buffer write ${width}`,
        [object, value, offset, little],
        at,
      );
    } else if (callee.name === "write") {
      call = this.bufferWrite(e, object, at);
    } else if (callee.name === "copy") {
      if (args.length < 1 || args.length > 4)
        throw catalogued("E0504", "expr.bufferCopyArgs", [], e.start, e.end);
      const targetStart =
        args.length > 1
          ? this.builtins().arrayLength(args[1]!, false)
          : this.coercion().intAt(0n, at);
      const sourceStart =
        args.length > 2
          ? this.builtins().arrayLength(args[2]!, false)
          : this.coercion().intAt(0n, at);
      const sourceEnd =
        args.length > 3
          ? this.builtins().arrayLength(args[3]!, false)
          : this.coercion().intAt(9223372036854775807n, at);
      call = this.builtins().typedCall(
        "array buffer copy",
        [object, cloneExpr(args[0]!), targetStart, sourceStart, sourceEnd],
        at,
      );
    } else if (
      callee.name === "swap16" ||
      callee.name === "swap32" ||
      callee.name === "swap64"
    ) {
      if (args.length > 0)
        throw catalogued("E0504", "expr.noArgs", [callee.name], e.start, e.end);
      call = this.builtins().typedCall(
        `array buffer ${callee.name}`,
        [object],
        at,
      );
    } else if (callee.name === "indexOf" || callee.name === "includes") {
      if (args.length > 2)
        throw catalogued(
          "E0504",
          "expr.bufferSearchArgs",
          [callee.name],
          e.start,
          e.end,
        );
      const from =
        args.length > 1
          ? this.builtins().arrayLength(args[1]!, false)
          : this.coercion().intAt(0n, at);
      call = this.builtins().typedCall(
        `array buffer ${callee.name === "indexOf" ? "index of" : "includes"}`,
        [object, cloneExpr(args[0]!), from],
        at,
      );
    } else if (callee.name === "toString") {
      if (args.length > 3)
        throw catalogued(
          "E0504",
          "expr.bufferToStringArgs",
          [],
          e.start,
          e.end,
        );
      const start =
        args.length > 1
          ? this.builtins().arrayLength(args[1]!, false)
          : this.coercion().intAt(0n, at);
      const end =
        args.length > 2
          ? this.builtins().arrayLength(args[2]!, false)
          : this.coercion().intAt(9223372036854775807n, at);
      const encoding = this.bufferEncoding(
        args.length > 0 ? args[0]! : undefined,
        at,
      );
      call = this.builtins().typedCall(
        "array buffer text",
        [object, encoding, start, end],
        at,
      );
    } else {
      if (args.length !== 1)
        throw catalogued(
          "E0504",
          "expr.bufferCompareWith",
          [callee.name],
          e.start,
          e.end,
        );
      call = this.builtins().typedCall(
        callee.name === "equals"
          ? "array buffer equals"
          : "array buffer compare",
        [object, cloneExpr(args[0]!)],
        at,
      );
    }
    const made = this.expecting().become(e, call);
    return this.receivers().callMade(made);
  }

  // A number given to std as an 'i64' or an 'f64', which every sized number converts to.
  private numberAs(this: Mut<this>, a: Ref<Expr>, to: "i64" | "f64"): Expr {
    const type: TypeNode = {
      id: nextId(this.ctx.tables().ids),
      kind: "ref",
      name: to,
      args: [],
      start: a.start,
      end: a.end,
    };
    const made: Expr = {
      id: nextId(this.ctx.tables().ids),
      kind: "as",
      expr: cloneExpr(a),
      type,
      start: a.start,
      end: a.end,
    };
    this.ctx.tables().numericAs.addId(made.id);
    return made;
  }

  // `buf.write(s, offset?, length?, encoding?)`, the encoding also taken second or third as Node
  // takes it, told apart by being a string.
  /** @throws {CompileError} */
  private bufferWrite(
    this: Mut<this>,
    e: Ref<Call>,
    object: Expr,
    at: Ref<Span>,
  ): Expr {
    const args: Ref<Expr[]> = e.args;
    if (args.length < 1 || args.length > 4)
      throw catalogued("E0504", "expr.bufferWriteArgs", [], e.start, e.end);
    let numbers: Expr[] = [];
    let encodingAt: usize = 0;
    for (let i: usize = 1; i < args.length; i++) {
      const t = this.ctx.value(args[i]!);
      this.ctx.exprsState.once.add(args[i]!.id);
      const held = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
      if (stringLike(this.ctx.tables().typing, held) || i === 3) {
        if (i + 1 !== args.length)
          throw catalogued(
            "E0504",
            "expr.bufferWriteArgs",
            [],
            args[i]!.start,
            args[i]!.end,
          );
        encodingAt = i;
      } else numbers.push(this.builtins().arrayLength(args[i]!, false));
    }
    const offset =
      numbers.length > 0
        ? cloneExpr(numbers[0]!)
        : this.coercion().intAt(0n, at);
    const length =
      numbers.length > 1
        ? cloneExpr(numbers[1]!)
        : this.coercion().intAt(-1n, at);
    const encoding = this.bufferEncoding(
      encodingAt > 0 ? args[encodingAt]! : undefined,
      at,
    );
    return this.builtins().typedCall(
      "array buffer write text",
      [object, cloneExpr(args[0]!), offset, length, encoding],
      at,
    );
  }

  // Whether a Buffer's `indexOf` or `includes` looks for text, as Node's do, rather than a byte.
  /** @throws {CompileError} */
  private bufferSearch(
    this: Mut<this>,
    e: Ref<Call>,
    callee: Ref<Extract<Expr, { kind: "member" }>>,
  ): boolean {
    if (
      (callee.name !== "indexOf" && callee.name !== "includes") ||
      e.args.length === 0 ||
      e.args[0]!.kind === "spread"
    )
      return false;
    const t = this.ctx.value(e.args[0]!);
    this.ctx.exprsState.once.add(e.args[0]!.id);
    const held = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
    return stringLike(this.ctx.tables().typing, held);
  }

  // A Buffer method's encoding, utf8 when left out; a literal one Buffer lacks is refused here,
  // and any other is checked against BufferEncoding.
  /** @throws {CompileError} */
  private bufferEncoding(
    this: Mut<this>,
    given: Ref<Expr> | undefined,
    at: Ref<Span>,
  ): Expr {
    if (given === undefined)
      return {
        id: nextId(this.ctx.tables().ids),
        kind: "string",
        value: "utf8",
        start: at.start,
        end: at.end,
      };
    if (given.kind === "string" && !BUFFER_ENCODINGS.includes(given.value))
      throw catalogued(
        "E0504",
        "expr.bufferNoEncoding",
        [given.value, BUFFER_ENCODINGS.map((n) => `'${n}'`).join(", ")],
        given.start,
        given.end,
      );
    return cloneExpr(given);
  }
}

// A spread where a tuple's element of its own is expected: only a tuple of known length named by
// a variable spreads there, its elements read one by one.
function fixedSpread(x: Ref<Expr>): CompileError {
  return new CompileError(
    "E0117",
    "a tuple literal's elements before its rest are known while compiling, so a spread there reads a tuple of known length from a variable, as in 'const t = pair(); [...t, x]'",
    x.start,
    x.end,
  );
}

// Whether an expression reads a variable or `this`, or a field or an element of one.
function namedPath(e: Ref<Expr>): boolean {
  if (e.kind === "member" || e.kind === "index") return namedPath(e.object);
  if (
    e.kind === "nonNull" ||
    e.kind === "as" ||
    e.kind === "satisfies" ||
    e.kind === "assertion"
  )
    return namedPath(e.expr);
  return e.kind === "ident" || e.kind === "this";
}

// Whether an expression is straight over a division, looking through unary signs and blockless
// wrappers.
function isIntDivision(e: Ref<Expr>): boolean {
  if (e.kind === "unsafe" || e.kind === "comptime")
    return isIntDivision(e.expr);
  if (e.kind === "unary" && (e.op === "+" || e.op === "-"))
    return isIntDivision(e.operand);
  return e.kind === "binary" && e.op === "/";
}

function inferredMembers(
  typing: Ref<Typing>,
  inner: Ref<Instance>,
  e: Ref<Expr>,
  param: string,
  members: Ref<Type[]>,
  positive: boolean,
): Type[] | undefined {
    const isNullish = (x: Ref<Expr>): boolean =>
      x.kind === "null" ||
      (x.kind === "ident" &&
        x.name === "undefined" &&
        inner.locals.get(x) === undefined);
    const isParam = (x: Ref<Expr>): boolean =>
      x.kind === "ident" && x.name === param;
    const narrowField = (
      discName: string,
      lit: string | bigint | boolean,
      wantEq: boolean,
    ): Type[] | undefined => {
      const kept = members.filter((m) => {
        if (m === "null") return !wantEq;
        const held = typing.unfold(m);
        const f =
          typeof held === "string"
            ? undefined
            : typing
                .fieldsOf(held)
                .find((x) => x.name === discName);
        if (f === undefined) return true;
        const r = recOf(typing, f.type);
        if (r?.kind === "literal") {
          const same = r.value === lit;
          return wantEq ? same : !same;
        }
        if (
          r?.kind === "union" &&
          r.members.every((k) => recOf(typing, k)?.kind === "literal")
        ) {
          const hasLit = r.members.some((k) => {
            const kr = recOf(typing, k);
            return kr?.kind === "literal" && kr.value === lit;
          });
          return wantEq ? hasLit : true;
        }
        return true;
      });
      return kept.length < members.length ? kept : undefined;
    };
    if (isParam(e)) {
      if (!positive) return undefined;
      const kept = members.filter((m) => m !== "null");
      return kept.length < members.length ? kept : undefined;
    }
    if (e.kind === "unary" && e.op === "!")
      return inferredMembers(typing, inner, e.operand, param, members, !positive);
    if (e.kind === "member" && isParam(e.object)) {
      const t = inner.types.get(e);
      const isBool = (x: Type): boolean => {
        if (x === "boolean") return true;
        const r = recOf(typing, x);
        if (r?.kind === "literal") return typeof r.value === "boolean";
        if (r?.kind === "union")
          return r.members.every((m) => {
            if (m === "boolean") return true;
            const mr = recOf(typing, m);
            return mr?.kind === "literal" && typeof mr.value === "boolean";
          });
        return false;
      };
      if (t !== undefined && isBool(t))
        return narrowField(e.name, true, positive);
      return undefined;
    }
    if (e.kind === "call" && e.args.length === 1 && isParam(e.args[0]!)) {
      if (e.callee.kind === "ident" && e.callee.name === "Boolean") {
        if (!positive) return undefined;
        const kept = members.filter((m) => m !== "null");
        return kept.length < members.length ? kept : undefined;
      }
      if (
        e.callee.kind === "member" &&
        e.callee.object.kind === "ident" &&
        e.callee.object.name === "Array" &&
        e.callee.name === "isArray"
      )
        return members.filter((m) => {
          const isArr = recOf(typing, m)?.kind === "array";
          return positive ? isArr : !isArr;
        });
    }
    if (e.kind !== "binary") return undefined;
    if (e.op === "&&" || e.op === "||") {
      const intersect = (e.op === "&&") === positive;
      const left = inferredMembers(
        typing,
        inner,
        e.left,
        param,
        members,
        positive,
      );
      const right = inferredMembers(
        typing,
        inner,
        e.right,
        param,
        members,
        positive,
      );
      if (intersect) {
        if (left === undefined) return right;
        if (right === undefined) return left;
        return left.filter((m) => right.includes(m));
      }
      if (left === undefined || right === undefined) return undefined;
      return members.filter((m) => left.includes(m) || right.includes(m));
    }
    if (e.op === "instanceof" && isParam(e.left)) {
      const target = inner.types.get(e.right);
      if (target === undefined) return undefined;
      const kept = members.filter((m) => {
        const sub = typing.isSubclass(typing.unfold(m), target);
        return positive ? sub : !sub;
      });
      return kept.length < members.length ? kept : undefined;
    }
    const eq = e.op === "===" || e.op === "==";
    const neq = e.op === "!==" || e.op === "!=";
    if (!eq && !neq) return undefined;
    const wantEq = positive ? eq : !eq;
    if (
      (isParam(e.left) && isNullish(e.right)) ||
      (isParam(e.right) && isNullish(e.left))
    )
      return members.filter((m) => (wantEq ? m === "null" : m !== "null"));
    const typeofOf = (a: Ref<Expr>, b: Ref<Expr>): string | undefined =>
      a.kind === "unary" &&
      a.op === "typeof" &&
      isParam(a.operand) &&
      b.kind === "string"
        ? b.value
        : undefined;
    const kind = typeofOf(e.left, e.right) ?? typeofOf(e.right, e.left);
    if (kind !== undefined)
      return members.filter((m) => {
        const cat = category(typing, m);
        return wantEq ? cat === kind : cat !== kind;
      });
    let discName: string | undefined = undefined;
    let lit: string | bigint | boolean | undefined = undefined;
    if (e.left.kind === "member" && isParam(e.left.object)) {
      discName = e.left.name;
      lit = literalValue(e.right);
    } else if (e.right.kind === "member" && isParam(e.right.object)) {
      discName = e.right.name;
      lit = literalValue(e.left);
    }
    if (discName !== undefined && lit !== undefined)
      return narrowField(discName, lit, wantEq);
    return undefined;
  }

