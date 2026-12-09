import { shownName } from "./classes.fsh";
import { CompileError } from "./diag.fsh";
import { didYouMean } from "./suggest.fsh";
import { parseExpression, type Expr, type ObjectProp, type Pattern, type Span, type TypeNode } from "./parser.fsh";
import { made } from "./match.fsh";
import { fields, counted } from "./resolve.fsh";
import { integerInfo, isFloat, isInteger, isNumeric, range, typedSize, type TypedName, type Typing } from "./typing.fsh";
import type { ArrayType, LiteralType, Integer, ClosureType, Field, FutureType, ObjectType, RegexType, Type } from "./typing.fsh";
import { unsupported } from "./unsupported.fsh";
import { knownText, parsePattern } from "./regex.fsh";
import { BUFFER_ENCODINGS, BUFFER_REFUSED, BUFFER_STATICS, JSON_VALUE_NAME, STD_BASE } from "./std.fsh";
import { nextId, respanExpr } from "./nodes.fsh";
import { cloneExpr, cloneTypeNode, idOfExpr } from "./rebuild.fsh";
import { simdTypeNamed } from "./typing.fsh";
import { FIXED_METHODS, ARRAY_METHODS, BUFFER_METHODS, BUFFER_WIDTHS, BUFFER_WRITE_WIDTHS, BYTE_DECODERS, BYTE_METHODS, CALLBACK_METHODS, CHANGING_METHODS, COPYING_METHODS, type Call, type Context, type Elements, I64_MAX, ITERATORS, MATH_FLOAT, MUT_ARRAY_ALLOWED, NUMBER_PREDICATES, PREDICATES, READING_METHODS, REF_ARRAY_REFUSED, REGEX_FLAGS, REGEX_METHODS, SEARCHES, SUBARRAY_WRITES, arity, brandBase, writtenEmpty, bufferArity, callNode, cloneTypeNodes, constAssertion, holeText, integerMethod, isArray, isFixed, isRefType, keyText, kindOf, placeRoot, rawStrings, rawTemplate, recOf, regexStringType, stringLike, stringMethods, tuplePartsNow, typedElement, untypedMatches } from "./context.fsh";
import { Expecting } from "./expecting.fsh";
import { Receivers } from "./receivers.fsh";
import { Interop } from "./interop.fsh";
import { Builtins } from "./builtins.fsh";
import { Calls } from "./calls.fsh";
import { Coercion } from "./coercion.fsh";
import type { InstanceId } from "./arenas.fsh";

// What each explicit panic says before its message.
export const PANICS: Record<string, string> = { panic: "", todo: "not yet implemented", unreachable: "internal error: entered unreachable code" };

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
  stringStatic(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    if (callee.name === "raw") return this.rawCall(e);
    if (callee.name !== "fromCharCode" && callee.name !== "fromCodePoint") throw new CompileError("E0502", `'String' has no '${callee.name}' yet; it has 'fromCharCode', 'fromCodePoint' and 'raw'`, callee.start, callee.end);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `'String.${callee.name}' takes no type arguments`, e.start, e.end);
    if (e.args.length === 1 && this.ctx.view().stringBuilds.has(e)) return this.stringBuilt(e, callee.name, e.args[0]!);
    const at = e.args.length > 0 ? { start: e.args[0]!.start, end: e.args[e.args.length - 1]!.end } : { start: e.end, end: e.end };
    let elements: Elements = [];
    for (const a of e.args) elements.push(cloneExpr(a));
    const gathered: Expr = { id: nextId(this.ctx.tables().ids), kind: "array", elements, start: at.start, end: at.end };
    return this.stringBuilt(e, callee.name, gathered);
  }

  // `String.fromCharCode` and `fromCodePoint` over the array of units or points they gather.
  /** @throws {CompileError} */
  private stringBuilt(this: Mut<this>, e: Ref<Call>, name: string, gathered: Ref<Expr>): { type: Type; what: string } {
    const each: Type = name === "fromCharCode" ? "u16" : "u32";
    const many = this.ctx.tables().typing.arrayType(each);
    this.ctx.expect(gathered, many);
    const t = this.ctx.value(gathered);
    const arg2811_1 = `'String.${name}' takes ${name === "fromCharCode" ? "u16" : "u32"} values, and these are '${this.typing().show(t)}'`;
    this.ctx.coerce(gathered, t, many, arg2811_1);
    const tables = this.ctx.tables();
    const made = tables.rewrites.replace(e, { ...e, args: [cloneExpr(gathered)] });
    this.ctx.tables().stringBuilds.setId(made.id, name === "fromCharCode" ? "units" : "points");
    return { type: "string", what: `'String.${name}'` };
  }

  // `String.raw({ raw: ["a", "b"] }, x)`: the strings with the values between them, as the tag
  // gives them, missing values empty as in JavaScript.
  /** @throws {CompileError} */
  private rawCall(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.typeArgs.length > 0) throw new CompileError("E0106", "'String.raw' takes no type arguments", e.start, e.end);
    const strings = e.args.length > 0 ? rawStrings(e.args[0]!) : undefined;
    if (strings === undefined) {
      const at = e.args.length > 0 ? { start: e.args[0]!.start, end: e.args[0]!.end } : { start: e.start, end: e.end };
      throw new CompileError("E0504", "'String.raw' called as a function takes '{ raw: [...] }' holding an array of string literals first, so its text is known while compiling", at.start, at.end);
    }
    // JavaScript evaluates the values it drops, so a value past the last string is refused rather than left out.
    const allowed = strings.length > 0 ? strings.length - 1 : 0;
    if (e.args.length - 1 > allowed) throw new CompileError("E0504", `'String.raw' has ${strings.length} string(s) here, so it takes at most ${allowed} value(s) after them`, e.args[allowed + 1]!.start, e.args[e.args.length - 1]!.end);
    let values: Expr[] = [];
    for (let i: usize = 1; i < e.args.length; i++) {
      if (e.args[i]!.kind === "spread") throw new CompileError("E0504", "'String.raw' takes its values one by one, not spread", e.args[i]!.start, e.args[i]!.end);
      values.push(cloneExpr(e.args[i]!));
    }
    const made = this.ctx.tables().rewrites.replace(e, rawTemplate(strings, values, { start: e.start, end: e.end }));
    return { type: this.ctx.typeOf(made), what: "'String.raw'" };
  }

  // A call of one of a string's methods, which takes its arguments as the method's parameters.
  /** @throws {CompileError} */
  stringCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, receiver: Type): { type: Type; what: string } {
    const linked = this.receivers().linked(callee);
    this.receivers().text(callee.object, receiver, linked);
    // A method that may take a regex looks at its first argument to see which it was given.
    let first: Type | undefined = undefined;
    if (REGEX_METHODS.has(callee.name) && e.args.length > 0) {
      const source = this.stringPattern(callee.name, e.args[0]!);
      if (source === undefined) first = this.ctx.value(e.args[0]!);
      else {
        const regex = this.ctx.tables().rewrites.replaceAt(idOfExpr(e.args[0]!), { id: idOfExpr(e.args[0]!), kind: "regex", pattern: source, flags: callee.name === "matchAll" ? "g" : "", start: e.args[0]!.start, end: e.args[0]!.end });
        first = this.ctx.value(regex);
      }
    }
    const rx = first === undefined ? undefined : this.asRegex(first);
    if (rx !== undefined) {
      const other = this.ctx.tables().typing.lower(first!) !== rx;
      return this.regexStringCall(e, callee, rx, other);
    }
    if (first !== undefined && stringMethods(this.ctx.tables().typing)[callee.name] === undefined) throw new CompileError("E0508", `'${callee.name}' takes a regex, like '${callee.name}(/x/${callee.name === "matchAll" ? "g" : ""})', or a string literal read as one; a regex is compiled while compiling, so Fish doesn't turn a string known only at run time into one`, e.args[0]!.start, e.args[0]!.end);
    // `concat` takes any number of strings, as `+` joins them.
    if (callee.name === "concat") {
      for (const a of e.args) {
        if (a.kind === "spread") throw new CompileError("E0801", "a spread into 'concat' isn't supported yet; join the array instead, as in 's + parts.join(\"\")'", a.start, a.end);
        const t = this.ctx.value(a);
        const lowered = this.ctx.tables().typing.lower(t);
        if (!stringLike(this.ctx.tables().typing, lowered)) throw new CompileError("E0504", `'concat' takes strings, and this is '${this.typing().show(t)}'; convert it with 'String(x)'`, a.start, a.end);
        this.ctx.coerce(a, t, "string", "");
      }
      return { type: "string", what: "'concat'" };
    }
    const method = stringMethods(this.ctx.tables().typing)[callee.name];
    if (method === undefined) throw new CompileError("E0502", `strings have no method '${callee.name}' yet${didYouMean(callee.name, Object.keys(stringMethods(this.ctx.tables().typing)))}`, callee.start, callee.end);
    const [params, returns, required] = method;
    if (callee.name === "localeCompare" && e.args.length > 1) throw new CompileError("E0504", "'localeCompare' takes 1 argument: Fish orders strings by UTF-16 code units in every locale, so it takes no locales or options", e.start, e.end);
    if (e.args.length < required || e.args.length > params.length) {
      const count = required === params.length ? `${required}` : `${required} or ${params.length}`;
      throw new CompileError("E0504", `'${callee.name}' takes ${count} argument${params.length === 1 ? "" : "s"}`, e.start, e.end);
    }
    for (let i: usize = 0; i < e.args.length; i++) {
      const t = i === 0 && first !== undefined ? first : this.ctx.value(e.args[i]!);
      this.ctx.coerceAs(e.args[i]!, t, params[i]!, "argument of type ", " is not assignable to parameter of type ", "");
    }
    return { type: returns, what: `'${callee.name}'` };
  }

  // `match`, `matchAll` and `search` read a string literal as a regex's source, as JavaScript's
  // `new RegExp(s)` would, with `g` for `matchAll`; the caller replaces the literal by that regex.
  private stringPattern(this: Ref<this>, name: string, arg: Ref<Expr>): string | undefined {
    if (name !== "match" && name !== "matchAll" && name !== "search") return undefined;
    return arg.kind === "string" ? arg.value : arg.kind === "template" && arg.exprs.length === 0 ? arg.quasis[0]! : undefined;
  }

  // A string method taking a regex: `g` decides whether \`replace\`, \`match\` and \`split\` use
  // every match or the first, and \`matchAll\` and \`replaceAll\` need it, as JavaScript requires.
  /** @throws {CompileError} */
  private regexStringCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, rx: RegexType, generic: boolean): { type: Type; what: string } {
    const name = callee.name;
    const what = `'${name}'`;
    const global = this.typing().rec(rx).flags.includes("g");
    const typed = (this.typing().rec(rx).any === undefined) || generic;
    if (e.optional || callee.optional) throw new CompileError("E0508", `${what} with a regex is called without '?.'`, e.start, e.end);
    const most: usize = name === "search" || name === "match" || name === "matchAll" ? 1 : 2;
    if (e.args.length > most || (name.startsWith("replace") && e.args.length < 2)) {
      throw new CompileError("E0508", name.startsWith("replace") ? `${what} takes a regex and what replaces each match: a string, or an arrow function` : name === "split" ? "'split' takes a regex and an optional limit" : `${what} takes one regex`, e.start, e.end);
    }
    // What these give, or whether they may run, depends on the flags, which a 'RegExp' kept here
    // doesn't show.
    if (!typed && (name === "match" || name === "matchAll" || name === "replaceAll")) throw untypedMatches(what, e);
    if ((name === "matchAll" || name === "replaceAll") && !global) throw new CompileError("E0508", `${what} needs a regex with the 'g' flag, as JavaScript requires`, e.args[0]!.start, e.args[0]!.end);
    if (name === "matchAll" && !typed) throw untypedMatches(what, e);
    if (name === "split" && e.args.length > 1) {
      const t = this.ctx.value(e.args[1]!);
      if (t !== "i64" && t !== "usize" && !this.ctx.adapt(e.args[1]!, "i64")) throw new CompileError("E0504", `a limit is an 'i64', not '${this.typing().show(t)}'`, e.args[1]!.start, e.args[1]!.end);
    }
    if (name.startsWith("replace")) this.replacement(e, rx, typed, what);
    this.ctx.tables().regexStringCalls.setId(e.id, name);
    return { type: regexStringType(this.ctx.tables().typing, name, rx, !typed), what };
  }

  // What replaces each match: a string with $ patterns, or an arrow function given the match,
  // each capture, the offset, the string and, when the pattern names them, the groups.
  /** @throws {CompileError} */
  private replacement(this: Mut<this>, e: Ref<Call>, rx: RegexType, typed: boolean, what: string): Type {
    return this.replacementBy(e.args[1]!, rx, typed, what, e);
  }

  /** @throws {CompileError} */
  private replacementBy(this: Mut<this>, given: Ref<Expr>, rx: RegexType, typed: boolean, what: string, call: Ref<Call>): Type {
    if (given.kind !== "arrow") {
      const t = this.ctx.read(given);
      if (!stringLike(this.ctx.tables().typing, t)) throw new CompileError("E0508", `what replaces each match is a string or an arrow function, not '${this.typing().show(t)}'`, given.start, given.end);
      // With named groups, $<name> must name one, as JavaScript's early check would if it had one.
      let names = new Set<string>();
      const captures = this.typing().rec(rx).captures;
      for (const c of captures) if (c.name !== undefined) names.add(c.name);
      if (given.kind === "string" && names.size > 0) {
        for (const m of given.value.matchAll(/\$\$|\$<([^>]*)>/g)) {
          const group = m[1];
          if (group !== undefined && !names.has(group)) throw new CompileError("E0508", `the regex has no group named '${group}' for '${m[0]}'${didYouMean(group, names)}`, given.start, given.end);
        }
      }
      if (t !== "string") this.ctx.coerce(given, t, "string", "");
      return "string";
    }
    if (!typed) throw untypedMatches(what, call);
    const match = this.ctx.tables().typing.matchType(rx);
    const groups = this.typing().field(match, "groups")?.type;
    let params: Type[] = ["string"];
    const elements = this.typing().elementsOf(match);
    for (let i: usize = 1; i < elements.length; i++) params.push(elements[i]!);
    params.push("i64");
    params.push("string");
    if (groups !== undefined) params.push(this.ctx.tables().typing.refType(groups, false));
    let names: string[] = ["match"];
    const count = this.typing().rec(rx).captures.length;
    for (let i: usize = 0; i < count; i++) names.push(`p${i + 1}`);
    names.push("offset");
    names.push("string");
    if (groups !== undefined) names.push("groups");
    if (given.params.length > params.length) throw new CompileError("E0508", `the replacing function is given ${names.join(", ")}`, given.params[params.length]!.start, given.params[params.length]!.end);
    const fn = this.ctx.tables().typing.functionType(names.slice(), params.slice(), "string");
    this.ctx.expect(given, fn);
    const called = this.ctx.value(given);
    const c = recOf(this.typing(), called);
    if (c?.kind !== "closure") throw new CompileError("E0508", "what replaces each match is a string or an arrow function", given.start, given.end);
    const takes = c.params.slice();
    const returns = c.returns;
    this.interop().runsOften(called as ClosureType, "replace", "its function once per match", given);
    for (let i: usize = 0; i < takes.length; i++) {
      if (i < given.params.length) this.interop().passedExactly("replace", params[i]!, takes[i]!, given.params[i]!, given.params[i]!);
      else this.interop().passedExactly("replace", params[i]!, takes[i]!, undefined, given);
    }
    if (!this.ctx.tables().typing.fits(returns, "string")) throw new CompileError("E0508", `the replacing function gives the string each match becomes, not '${this.typing().show(returns)}'`, given.start, given.end);
    return "string";
  }

  // An array's method: `push` moves a value in at the end; `pop` takes the last one out, or
  // gives an empty Option. Both change the array.
  /** @throws {CompileError} */
  arrayCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, array: ArrayType): { type: Type; what: string } {
    const typed = this.ctx.tables().typing.typedName(array);
    if ((typed !== undefined) && (callee.name === "subarray" || callee.name === "set")) this.ctx.exprsState.once.add(callee.object.id);
    // `subarray` is a copy, as `slice` is: a typed array owns its elements, so a write to it
    // doesn't reach the array it came from.
    // Its positions, like set's offset, may be an `i64` or a `usize`, as JavaScript code holding
    // positions in either ports as written.
    if ((typed !== undefined) && callee.name === "subarray") {
      const id = nextId(this.ctx.tables().ids);
      let args: Expr[] = [];
      for (const a of e.args) args.push(this.builtins().arrayLength(a, false));
      const slice: Expr = { ...callee, id, name: "slice" };
      const made = this.expecting().become(e, { ...e, callee: slice, args });
      const from = this.receivers().placeText(callee.object);
      this.ctx.exprsState.subarrays.setId(made.id, from);
      return this.receivers().callMade(made);
    }
    if (typed === "Buffer" && (BUFFER_METHODS.has(callee.name) || BUFFER_WIDTHS.has(callee.name) || BUFFER_WRITE_WIDTHS.has(callee.name) || this.bufferSearch(e, callee))) return this.bufferCall(e, callee);
    if (typed === "Buffer" && BUFFER_REFUSED.has(callee.name)) throw new CompileError("E0801", `'buf.${callee.name}' isn't supported yet; a Buffer has toString, equals, compare, write, copy, the swaps and the read and write methods, and the methods of a Uint8Array`, callee.start, callee.end);
    if (SUBARRAY_WRITES.has(callee.name)) this.ctx.readOnlySubarray(callee.object);
    // `set(source, offset?)` copies the source's elements in at the offset. The source comes
    // first, so one made from the target, as in `a.set(a.subarray(0, 3), 1)`, is made before the
    // target is borrowed to change; the target itself as the source is copied first.
    if (typed !== undefined && callee.name === "set") {
      if (e.args.length < 1 || e.args.length > 2) throw new CompileError("E0504", "'set' takes the array to copy in, and an optional offset", e.start, e.end);
      const at = { start: e.start, end: e.end };
      const written: Ref<Expr> = e.args[0]!;
      const root = placeRoot(written);
      const same = root !== undefined && root === placeRoot(callee.object);
      const source: Expr = same ? { id: nextId(this.ctx.tables().ids), kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "member", object: cloneExpr(written), name: "slice", optional: false, ...at }, args: [], typeArgs: [], optional: false, ...at } : cloneExpr(written);
      this.ctx.expect(source, array);
      const helper = `array typed set ${typedElement(this.typing(), this.typing().rec(array).element)}`;
      const offset = e.args.length > 1 ? this.builtins().arrayLength(e.args[1]!, false) : this.coercion().intAt(0n, at);
      const bytes = this.coercion().intAt(BigInt(typedSize(typed)), at);
      const call = this.builtins().typedCall(helper, [source, cloneExpr(callee.object), offset, bytes], at);
      const made = this.expecting().become(e, call);
      return this.receivers().callMade(made);
    }
    if (!ARRAY_METHODS.has(callee.name)) throw new CompileError("E0502", `arrays have no method '${callee.name}' yet${didYouMean(callee.name, [...ARRAY_METHODS])}`, callee.start, callee.end);
    if (REF_ARRAY_REFUSED.has(callee.name) && this.typing().holdsRef(this.typing().rec(array).element)) throw unsupported(`calls to '${callee.name}' on arrays of references`, callee);
    // Any other method would hand out a second copy of a mutable reference the array keeps.
    if (!MUT_ARRAY_ALLOWED.has(callee.name) && this.typing().holdsMut(this.typing().rec(array).element)) throw unsupported(`calls to '${callee.name}' on arrays of mutable references`, callee);
    if (this.receivers().linked(callee)) throw unsupported("optional chains calling array methods", callee);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `'${callee.name}' takes no type arguments`, e.start, e.end);
    // Methods giving clones of the elements refuse elements that can't be cloned.
    if (["at", "find", "findLast", "filter", "slice", "concat", "fill", "entries", "values", "copyWithin", ...COPYING_METHODS].includes(callee.name) || ((callee.name === "reduce" || callee.name === "reduceRight") && e.args.length === 1)) this.receivers().clonable(this.typing().rec(array).element, callee, callee.name);
    if (callee.name === "flat") {
      const nested = this.ctx.tables().typing.lower(this.typing().rec(array).element);
      if (isArray(this.typing(), nested)) {
        const element = this.typing().rec(nested as ArrayType).element;
        this.receivers().clonable(element, { start: callee.start, end: callee.end }, "flat");
      }
    }
    // `entries()`, `keys()` and `values()` call the prelude's generators, which borrow the array
    // while they live and give `[i, element]` pairs, indexes and elements, each element a clone.
    if (Object.keys(ITERATORS).includes(callee.name)) {
      if (e.args.length > 0) throw new CompileError("E0504", `'${callee.name}' takes no arguments`, e.start, e.end);
      const helper: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: ITERATORS[callee.name]!, start: callee.start, end: callee.end };
      const none: TypeNode[] = [];
      const by: Expr = { ...e, callee: helper, args: [cloneExpr(callee.object)], typeArgs: none };
      const inner = this.ctx.tables().rewrites.replace(e, by);
      return this.receivers().callMade(inner);
    }
    // `toBase64(options?)` and `toHex()` on bytes call the prelude's encoders, which borrow them,
    // and `setFromBase64(s, options?)` and `setFromHex(s)` its decoders, which change them.
    if (Object.keys(BYTE_METHODS).includes(callee.name)) {
      const bytes = this.typing().rec(array).element;
      if (this.ctx.tables().typing.lower(bytes) !== "u8") throw new CompileError("E0504", `'${callee.name}' encodes bytes, a 'u8[]', not '${this.typing().show(array)}'`, callee.start, callee.end);
      const most: usize = callee.name === "toBase64" || callee.name === "setFromHex" ? 1 : callee.name === "setFromBase64" ? 2 : 0;
      const least: usize = callee.name.startsWith("set") ? 1 : 0;
      if (e.args.length > most || e.args.length < least) {
        const usage = callee.name === "toBase64" ? "'toBase64' takes an optional options object, as in '{ alphabet: \"base64url\", omitPadding: true }'"
          : callee.name === "setFromBase64" ? "'setFromBase64' takes a string and an optional options object, as in '{ alphabet: \"base64url\" }'"
          : callee.name === "setFromHex" ? "'setFromHex' takes one string of hex digits" : `'${callee.name}' takes no arguments`;
        throw new CompileError("E0504", usage, e.start, e.end);
      }
      const helper: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: BYTE_METHODS[callee.name]!, start: callee.start, end: callee.end };
      const none: TypeNode[] = [];
      let args: Expr[] = [cloneExpr(callee.object)];
      for (const a of e.args) args.push(cloneExpr(a));
      const by: Expr = { ...e, callee: helper, args, typeArgs: none };
      const inner = this.ctx.tables().rewrites.replace(e, by);
      return this.receivers().callMade(inner);
    }
    if (SEARCHES[callee.name] !== undefined) return this.searchCall(e, callee, array);
    if (this.receivers().readCopy(callee.object) && ["push", "pop", "sort", "shift", "unshift", "splice", "reverse", "fill", "copyWithin", "reserve", "shrinkToFit"].includes(callee.name)) {
      throw new CompileError("E0211", `'${callee.name}' changes its array, and this one is read through a Dyn, which gives a copy; change it through a method`, callee.start, callee.end);
    }
    const held = this.ctx.held().types.get(callee.object)!;
    if (isRefType(this.typing(), held)) this.ctx.coercions().set(callee.object, array);
    if (CALLBACK_METHODS.has(callee.name)) return this.callbackCall(e, callee, array);
    if (READING_METHODS.has(callee.name)) return this.builtins().readingCall(e, callee, array);
    if (callee.name === "sort" || callee.name === "toSorted") return this.sortCall(e, callee, array);
    if (COPYING_METHODS.has(callee.name)) return this.copyingCall(e, callee, array);
    // `at(i)`: a clone of the element at a position counted from either end, or nothing.
    if (callee.name === "at") {
      if (e.args.length !== 1) throw new CompileError("E0504", "'at' takes a position, like 'at(-1)' for the last element", e.start, e.end);
      const i: Ref<Expr> = e.args[0]!;
      this.ctx.expect(i, "i64");
      const t = this.ctx.value(i);
      this.ctx.coerceAs(i, t, "i64", "argument of type ", " is not assignable to parameter of type ", "");
      const element = this.typing().rec(array).element;
      return { type: this.ctx.tables().typing.unionType([element, "null"]), what: "'at'" };
    }
    if (CHANGING_METHODS.has(callee.name)) return this.changingCall(e, callee, array);
    const count: usize = callee.name === "push" ? 1 : 0;
    if (e.args.length !== count) throw new CompileError("E0504", `'${callee.name}' takes ${count === 1 ? "1 argument" : "no arguments"}`, e.start, e.end);
    // A call lending its array mutably, as Map's getOrInsert does, changes it where it lives.
    const place = this.ctx.place(callee.object);
    const lent = !place && isRefType(this.typing(), held) && this.typing().rec(held).mutable;
    if (!place && !lent) throw new CompileError("E0212", `'${callee.name}' changes its array, so call it on a variable or a field`, callee.start, callee.end);
    if (!lent) this.ctx.changeable(callee.object, callee.name === "push" ? "push to" : "pop from", false);
    const element = this.typing().rec(array).element;
    if (callee.name === "pop") return { type: this.ctx.tables().typing.unionType([element, "null"]), what: "'pop'" };
    this.ctx.expect(e.args[0]!, element);
    const t = this.ctx.value(e.args[0]!);
    this.ctx.coerceAs(e.args[0]!, t, element, "argument of type ", " is not assignable to parameter of type ", "");
    return { type: "void", what: "'push'" };
  }

  // `map`, `filter`, `find`, `some`, `every` and `reduce` run the callback on each element in
  // turn, given it as a shared borrow, or a copy when it copies, and its index. `filter` and
  // `find` give clones of what they keep, and `reduce` without an initial value starts from a
  // clone of the first element.
  /** @throws {CompileError} */
  private callbackCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, array: ArrayType): { type: Type; what: string } {
    const name = callee.name;
    const reducing = name === "reduce" || name === "reduceRight";
    if (reducing ? e.args.length < 1 || e.args.length > 2 : e.args.length !== 1) {
      throw new CompileError("E0506", `'${name}' takes ${reducing ? "a callback and an optional initial value" : "1 argument, a callback like 'x => ...'"}`, e.start, e.end);
    }
    const made = this.interop().namedFunction(e.args[0]!);
    if (made !== undefined) return this.callbackWith(e, callee, array, made);
    return this.callbackWith(e, callee, array, e.args[0]!);
  }

  /** @throws {CompileError} */
  private callbackWith(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, array: ArrayType, callback: Ref<Expr>): { type: Type; what: string } {
    const name = callee.name;
    const reducing = name === "reduce" || name === "reduceRight";
    if (callback.kind !== "arrow") throw new CompileError("E0506", `'${name}' takes an arrow function written in place, or a function by name`, callback.start, callback.end);
    const init = e.args.length > 1 ? this.ctx.value(e.args[1]!) : undefined;
    const arg3102_1 = this.typing().rec(array).element;
    // An async callback's future outlives the call making it, so it takes each element as a copy of its own.
    const owns = name === "map" && callback.async;
    const element = owns || this.typing().isCopy(this.typing().rec(array).element) ? this.typing().rec(array).element : this.ctx.tables().typing.refType(arg3102_1, false);
    const acc = !reducing ? undefined : init !== undefined ? this.typing().widenLet(init) : this.typing().rec(array).element;
    const params: Type[] = acc !== undefined ? [acc, element, "i64"] : [element, "i64"];
    if (callback.params.length > params.length) {
      throw new CompileError("E0506", `'${name}' passes its callback ${acc !== undefined ? "the accumulator, " : ""}the element and its index; JavaScript's last argument, the array, isn't passed, since the array is already borrowed`, callback.params[params.length]!.start, callback.params[params.length]!.end);
    }
    const signature = this.ctx.tables().typing.functionType(acc !== undefined ? ["accumulator", "value", "index"] : ["value", "index"], params.slice(), "void");
    this.ctx.tables().typing.openThrows.add(signature);
    if (name === "map" || reducing) this.ctx.tables().elementArrows.addId(callback.id);
    this.ctx.expect(callback, signature);
    const called = this.ctx.value(callback);
    const c = recOf(this.typing(), called);
    if (c?.kind !== "closure") throw new CompileError("E0506", `'${name}' takes a callback like 'x => ...'`, callback.start, callback.end);
    if (c.params.length > params.length) {
      throw new CompileError("E0506", `'${name}' passes its callback ${acc !== undefined ? "the accumulator, " : ""}the element and its index; JavaScript's last argument, the array, isn't passed, since the array is already borrowed`, callback.start, callback.end);
    }
    this.interop().runsOften(called as ClosureType, name, "its callback once per element", callback);
    for (let i: usize = 0; i < c.params.length; i++) {
      if (i < callback.params.length) this.interop().passedExactly(name, params[i]!, c.params[i]!, callback.params[i]!, { start: callback.params[i]!.start, end: callback.params[i]!.end }, i + 1 !== params.length);
      else this.interop().passedExactly(name, params[i]!, c.params[i]!, undefined, { start: callback.start, end: callback.end }, i + 1 !== params.length);
    }
    // `map`'s callback giving a future gives a `Promise<T>[]`, each future boxed as it is made,
    // for `Promise.all` and the others to await together.
    if (name === "map" && recOf(this.typing(), c.returns)?.kind === "future") {
      const settled = this.typing().rec(c.returns as FutureType).gives;
      const promise = this.ctx.tables().typing.promiseInterface(settled);
      const promised = this.ctx.tables().typing.dynType(promise);
      this.coercion().storedFuture(c.returns, promised, `'map''s callback gives a '${this.typing().show(c.returns)}', which can't be kept as a '${this.typing().show(promised)}'`, { start: callback.start, end: callback.end });
      if (c.throws !== undefined) this.ctx.raise(e, c.throws, `'${name}'`);
      return { type: this.ctx.tables().typing.arrayType(promised), what: "'map'" };
    }
    const gives = c.returns;
    if (this.expecting().holdsFuture(gives)) throw new CompileError("E0801", `'${name}' with a callback giving a Promise isn't supported yet; await each value in a 'for...of' loop instead`, callback.start, callback.end);
    if (PREDICATES.has(name) && gives !== "boolean") {
      throw new CompileError("E0506", `'${name}''s callback has to give a 'boolean', since Fish has no truthiness; this one gives '${this.typing().show(gives)}'`, callback.start, callback.end);
    }
    if (acc !== undefined && !this.ctx.tables().typing.fits(gives, acc)) throw new CompileError("E0506", `'${name}''s callback gives the next accumulator, a '${this.typing().show(acc)}', but this one gives '${this.typing().show(gives)}'`, callback.start, callback.end);
    if (name === "map" && gives === "void") throw new CompileError("E0506", `'map''s callback has to give a value to keep, not '${this.typing().show(gives)}'`, callback.start, callback.end);
    const many = this.ctx.tables().typing.lower(gives);
    if (name === "flatMap" && (typeof many === "string" || this.typing().kindOf(many) !== "array")) {
      throw new CompileError("E0506", `'flatMap''s callback gives an array for each element, whose elements make up the result; this one gives '${this.typing().show(gives)}'`, callback.start, callback.end);
    }
    // A callback's `x is S` keeps only S's elements, as TypeScript's `filter<S>` and `find<S>` do.
    // Arrays are invariant, so where the narrowed result wouldn't fit what is expected of it, as a
    // wider declared return type, the element type is kept whole.
    const element0 = this.typing().rec(array).element;
    let kept = name === "filter" || name === "find" || name === "findLast" ? this.keptBy(called as ClosureType, element0, { start: callback.start, end: callback.end }) : element0;
    const expected = this.ctx.exprsState.wanted.get(e);
    if (kept !== element0 && expected !== undefined) {
      const narrow = name === "filter" ? this.ctx.tables().typing.arrayType(kept) : this.ctx.tables().typing.unionType([kept, "null"]);
      const whole = name === "filter" ? array : this.ctx.tables().typing.unionType([element0, "null"]);
      if (!this.ctx.tables().typing.fits(narrow, expected) && this.ctx.tables().typing.fits(whole, expected)) kept = element0;
    }
    const type = name === "map" ? this.ctx.tables().typing.arrayType(gives) : name === "flatMap" ? many : name === "filter" ? (kept === this.typing().rec(array).element ? array : this.ctx.tables().typing.arrayType(kept)) : name === "find" || name === "findLast" ? this.ctx.tables().typing.unionType([kept, "null"])
      : name === "findIndex" || name === "findLastIndex" ? "i64" : name === "forEach" ? "void" : acc ?? "boolean";
    if (c.throws !== undefined) this.ctx.raise(e, c.throws, `'${name}'`);
    return { type, what: `'${name}'` };
  }

  // What a callback's type predicate on its element keeps of `element`: the type it names, some
  // of the element's union members, or `element` itself when it names none. Fish lays a member
  // out apart from the union holding it, so only members can be kept, each converted as it is.
  /** @throws {CompileError} */
  private keptBy(this: Mut<this>, called: ClosureType, element: Type, at: Span): Type {
    const innerId = this.ctx.closureBody(called);
    const named = this.elementPredicate(innerId);
    if (named === undefined) return element;
    const narrowed = this.ctx.resolveWith(named.type, named.scope);
    if (narrowed === element) return element;
    if (!this.ctx.tables().typing.fits(narrowed, element)) {
      throw new CompileError("E0101", `a type predicate's type must be assignable to its parameter's type, and '${this.typing().show(narrowed)}' isn't a '${this.typing().show(element)}'`, at.start, at.end);
    }
    const whole = recOf(this.typing(), element);
    const members: Type[] = whole?.kind === "union" ? whole.members.slice() : [];
    const r = recOf(this.typing(), narrowed);
    const keeps: Type[] = r?.kind === "union" ? r.members.slice() : [narrowed];
    if (keeps.some((m) => !members.includes(m))) {
      throw unsupported(`type predicates on a callback keeping elements other than some of the members of their union, as '${this.typing().show(narrowed)}' is of '${this.typing().show(element)}',`, at);
    }
    return narrowed;
  }

  // The `x is T` an element callback answers for its first parameter, and the type arguments it
  // is read with: the arrow's own, or, for an arrow made from a function's name, the function's.
  private elementPredicate(this: Mut<this>, innerId: InstanceId): { type: TypeNode; scope: Map<string, Type> } | undefined {
    const arenas = this.ctx.view().arenas;
    const inner = arenas.instanceOf(innerId);
    const body = arenas.bodyOf(inner.body);
    if (body.params.length === 0) return undefined;
    const pattern: Ref<Pattern> = body.params[0]!.pattern;
    if (pattern.kind !== "ident") return undefined;
    const first = pattern.name;
    if (body.returnType !== undefined) {
      const p = cloneTypeNode(body.returnType!);
      if (p.kind !== "predicate" || p.type === undefined || p.asserts || p.name !== first) return undefined;
      return { type: p.type!, scope: new Map<string, Type>([...inner.bindings]) };
    }
    const value = body.closure?.value === undefined ? undefined : cloneExpr(body.closure!.value!);
    if (value === undefined || value.kind !== "call") return undefined;
    const targetId = inner.calls.get(value);
    if (targetId === undefined) return undefined;
    const target = arenas.instanceOf(targetId);
    const f = arenas.bodyOf(target.body);
    if (f.returnType === undefined) return undefined;
    const p = cloneTypeNode(f.returnType!);
    if (p.kind !== "predicate" || p.type === undefined || p.asserts) return undefined;
    const index = f.params.findIndex((x) => x.pattern.kind === "ident" && x.pattern.name === p.name);
    if (index < 0 || index >= (value.args.length as i64)) return undefined;
    const arg: Ref<Expr> = value.args[index as usize]!;
    if (arg.kind !== "ident" || arg.name !== first) return undefined;
    return { type: p.type!, scope: new Map<string, Type>([...target.bindings]) };
  }

  // `sort()` orders numbers numerically and strings by UTF-16 code units; `sort(compare)` by
  // the sign of what the comparator gives for two elements. Stable, and in place, so it gives
  // nothing.
  // `toSorted` checks as `sort` does, and gives the sorted copy.
  /** @throws {CompileError} */
  private sortCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, array: ArrayType): { type: Type; what: string } {
    const name = callee.name;
    const copying = name === "toSorted";
    if (e.args.length > 1) throw new CompileError("E0506", `'${name}' takes an optional comparator like '(a, b) => a - b'`, e.start, e.end);
    if (!copying && !this.ctx.place(callee.object)) throw new CompileError("E0212", "'sort' sorts its array in place, so call it on a variable or a field", callee.start, callee.end);
    if (!copying) this.ctx.changeable(callee.object, "sort", false);
    const gives: { type: Type; what: string } = { type: copying ? array : "void", what: copying ? "'toSorted'" : "'sort', which sorts its array in place," };
    if (e.args.length === 0) {
      const arg3152_1 = this.typing().rec(array).element;
      const element = this.ctx.tables().typing.lower(arg3152_1);
      if (!isNumeric(element) && element !== "string") {
        throw new CompileError("E0506", `'${name}()' without a comparator orders numbers and strings, not '${this.typing().show(this.typing().rec(array).element)}'; give a comparator like '(a, b) => a.n - b.n'`, callee.start, callee.end);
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
  private searchCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, array: ArrayType): { type: Type; what: string } {
    const search = callee.name === "binarySearch";
    if (search ? e.args.length < 1 || e.args.length > 2 : e.args.length !== 1) {
      throw new CompileError("E0504", search ? "'binarySearch' takes the value to find and an optional comparator like '(a, b) => a - b'" : "'partitionPoint' takes a function telling whether an element comes before the point, like '(x) => x < 10'", e.start, e.end);
    }
    let args: Expr[] = [cloneExpr(callee.object)];
    for (const a of e.args) args.push(cloneExpr(a));
    if (search && e.args.length === 1) {
      const element = this.ctx.tables().typing.lower(this.typing().rec(array).element);
      if (!isNumeric(element) && element !== "string") throw new CompileError("E0506", `'binarySearch(x)' without a comparator compares numbers and strings, not '${this.typing().show(this.typing().rec(array).element)}'; give a comparator like '(a, b) => a.n - b.n'`, callee.start, callee.end);
      args.push(respanExpr(parseExpression("(a, b) => a < b ? -1 : a > b ? 1 : 0", this.ctx.tables().ids), e));
    }
    const helper: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: SEARCHES[callee.name]!, start: callee.start, end: callee.end };
    const none: TypeNode[] = [];
    const inner = this.ctx.tables().rewrites.replace(e, { ...e, callee: helper, args, typeArgs: none });
    return this.receivers().callMade(inner);
  }

  /** @throws {CompileError} */
  private sortWith(this: Mut<this>, name: string, array: ArrayType, compare: Ref<Expr>, gives: { type: Type; what: string }): { type: Type; what: string } {
    if (compare.kind !== "arrow") throw new CompileError("E0506", `'${name}' takes a comparator written in place, like '(a, b) => a - b', or a function by name`, compare.start, compare.end);
    if (compare.params.length > 2) throw new CompileError("E0506", `'${name}' passes its comparator two elements`, compare.params[2]!.start, compare.params[2]!.end);
    const held = this.typing().rec(array).element;
    const element = this.typing().isCopy(held) ? held : this.ctx.tables().typing.refType(held, false);
    const comparator = this.ctx.tables().typing.functionType(["a", "b"], [element, element], "void");
    this.ctx.expect(compare, comparator);
    const called = this.ctx.value(compare);
    const c = recOf(this.typing(), called);
    if (c?.kind !== "closure") throw new CompileError("E0506", `'${name}' takes a comparator like '(a, b) => a - b'`, compare.start, compare.end);
    this.interop().runsOften(called as ClosureType, name, "its comparator many times", compare);
    for (let i: usize = 0; i < c.params.length; i++) {
      if (i < compare.params.length) this.interop().passedExactly(name, element, c.params[i]!, compare.params[i]!, { start: compare.start, end: compare.end });
      else this.interop().passedExactly(name, element, c.params[i]!, undefined, { start: compare.start, end: compare.end });
    }
    const order = this.ctx.tables().typing.lower(c.returns);
    if (isInteger(order) && !integerInfo(order).signed) {
      throw new CompileError("E0506", `a comparator's number has to be able to be negative, and '${this.typing().show(c.returns)}' can't; convert with 'as i64', or compare: 'a < b ? -1 : a > b ? 1 : 0'`, compare.start, compare.end);
    }
    if (!isNumeric(order)) {
      throw new CompileError("E0506", `a comparator gives a number: negative when 'a' comes first, positive when 'b' does, zero to keep their order; this one gives '${this.typing().show(c.returns)}'`, compare.start, compare.end);
    }
    return gives;
  }

  // `toReversed()`, `toSpliced(start?, count?, ...items)` and `with(i, v)` give a copy of the
  // array changed as `reverse`, `splice` and a write at `i` change theirs; values given move in.
  /** @throws {CompileError} */
  private copyingCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, array: ArrayType): { type: Type; what: string } {
    const name = callee.name;
    const element = this.typing().rec(array).element;
    const wrong = name === "toReversed" ? e.args.length !== 0 : name === "with" ? e.args.length !== 2 : false;
    const takes = name === "toReversed" ? "no arguments" : name === "toSpliced" ? "an optional start, an optional count to remove and the values to put in their place" : "a position, like 'with(-1, x)' for the last element, and the value to put there";
    if (wrong) throw new CompileError("E0504", `'${name}' takes ${takes}`, e.start, e.end);
    for (let i: usize = 0; i < e.args.length; i++) {
      const target: Type = i === 0 || (i === 1 && name === "toSpliced") ? "i64" : element;
      this.ctx.expect(e.args[i]!, target);
      const given = this.ctx.value(e.args[i]!);
      this.ctx.coerceAs(e.args[i]!, given, target, "argument of type ", " is not assignable to parameter of type ", "");
    }
    return { type: array, what: `'${name}'` };
  }

  // `shift` moves the first element out; `unshift` moves values in at the front; `splice`
  // moves a run out and values in where it was; `reverse`, `fill` and `copyWithin` change the
  // array in place.
  // What they give, JavaScript's new length for `unshift` and the array itself for `reverse`
  // and `fill`, they don't.
  /** @throws {CompileError} */
  private changingCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, array: ArrayType): { type: Type; what: string } {
    const name = callee.name;
    if (!this.ctx.place(callee.object)) throw new CompileError("E0212", `'${name}' changes its array, so call it on a variable or a field`, callee.start, callee.end);
    this.ctx.changeable(callee.object, name, false);
    const element = this.typing().rec(array).element;
    // `unshift` and `splice` take any number of values after their positions.
    const bounded = name !== "unshift" && name !== "splice";
    let least: usize = 0;
    let most: usize = 0;
    let takes = "no arguments";
    if (name === "unshift") takes = "the values to put at the front";
    else if (name === "splice") {
      least = 1;
      takes = "a start, an optional count to remove and the values to put in their place";
    } else if (name === "fill") {
      least = 1;
      most = 3;
      takes = "a value and an optional start and end";
    } else if (name === "copyWithin") {
      least = 2;
      most = 3;
      takes = "a position to copy to, a start and an optional end";
    } else if (name === "reserve") {
      least = 1;
      most = 1;
      takes = "a count of elements to make room for";
    }
    if (e.args.length < least || (bounded && e.args.length > most)) throw new CompileError("E0504", `'${name}' takes ${takes}`, e.start, e.end);
    for (let i: usize = 0; i < e.args.length; i++) {
      if (name === "unshift" || (name === "splice" && i >= 2) || (name === "fill" && i === 0)) this.builtins().argument(e.args[i]!, element);
      else if (name === "splice" || name === "fill" || name === "reserve" || name === "copyWithin") this.builtins().argument(e.args[i]!, "i64");
    }
    const what = `'${name}', which changes its array in place,`;
    if (name === "shift") return { type: this.ctx.tables().typing.unionType([element, "null"]), what: "'shift'" };
    if (name === "splice") return { type: array, what: "'splice'" };
    return { type: "void", what };
  }

  // `x as const`: a literal checked as its literal type, deeply, as TypeScript gives it.
  /** @throws {CompileError} */
  constAssertion(this: Mut<this>, given: Ref<Expr>): Type {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.constAssertionNow(now) : this.constAssertionNow(given);
  }

  /** @throws {CompileError} */
  private constAssertionNow(this: Mut<this>, x: Ref<Expr>): Type {
    if (!this.constable(x)) throw new CompileError("E0111", "a 'const' assertion can only be applied to an enum member, or a string, number, boolean, array or object literal", x.start, x.end);
    const t = this.constType(x);
    this.ctx.expect(x, t);
    const given = this.ctx.value(x);
    const arg3257_1 = `type '${this.typing().show(this.ctx.held().types.get(x) ?? t)}' is not assignable to type '${this.typing().show(t)}'`;
    this.ctx.coerce(x, given, t, arg3257_1);
    return t;
  }

  // Whether `as const` applies to an expression: an enum member, or a literal.
  private constable(this: Mut<this>, x: Ref<Expr>): boolean {
    const enumMember = x.kind === "member" && x.object.kind === "ident" && (this.ctx.lookup(x.object.name, undefined) === undefined) && this.ctx.enums().has(x.object.name);
    return x.kind === "string" || x.kind === "template" || x.kind === "int" || x.kind === "float" || x.kind === "bool" || x.kind === "array" || x.kind === "object" || (x.kind === "unary" && x.op === "-" && (x.operand.kind === "int" || x.operand.kind === "float")) || enumMember;
  }

  // An argument for a parameter typed with a `const` type parameter: checked as if written
  // `as const`, so the parameter is inferred as its literal type, as TypeScript 5 does.
  /** @throws {CompileError} */
  constArg(this: Mut<this>, given: Ref<Expr>): Type {
    const now = this.ctx.tables().rewrites.rewritten(given);
    const literal = now !== undefined ? this.constable(now) : this.constable(given);
    return literal ? this.constAssertion(given) : this.ctx.value(given);
  }

  // The type `as const` gives an expression: a literal's own, an array of strings the array of
  // their union, a mixed array a tuple, and an object's fields readonly. Anything else is
  // checked here, once, and keeps its type.
  /** @throws {CompileError} */
  private constType(this: Mut<this>, given: Ref<Expr>): Type {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.ctx.constKeyed(now) : this.ctx.constKeyed(given);
  }

  /** @throws {CompileError} */
  constTypeNow(this: Mut<this>, x: Ref<Expr>): Type {
    if (x.kind === "string") return this.ctx.tables().typing.literalType(x.value);
    if (x.kind === "template" && x.exprs.length === 0) return this.ctx.tables().typing.literalType(x.quasis[0]!);
    if (x.kind === "int" && x.value <= I64_MAX) return this.ctx.tables().typing.literalType(x.value);
    if (x.kind === "unary" && x.op === "-" && x.operand.kind === "int" && x.operand.value <= I64_MAX) return this.ctx.tables().typing.literalType(-x.operand.value);
    if (x.kind === "bool") return this.ctx.tables().typing.literalType(x.value);
    if (x.kind === "array" && x.elements.length === 0) return this.ctx.tables().typing.tupleType([]);
    const expanded = this.tupleSpreads(x);
    if (expanded !== undefined) return this.constTypeNow(expanded);
    if (x.kind === "array") {
      let plain = true;
      for (const y of x.elements) if (y === undefined || y.kind === "spread") plain = false;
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
        return this.ctx.tables().typing.tupleType(parts, count, undefined, true);
      }
    }
    if (x.kind === "object") {
      let plain = true;
      for (const p of x.props) if (p.kind !== "property" || typeof p.key !== "string") plain = false;
      if (plain) {
        let fields: Field[] = [];
        for (const p of x.props) if (p.kind === "property") fields.push({ name: keyText(p.key), type: this.constType(p.value), readonly: true });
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
    if (r?.kind === "literal" && (r.owner === undefined)) return this.typing().baseOf(t as LiteralType);
    if (r?.kind === "object" && (r.tuple !== undefined)) {
      let parts: Type[] = [];
      for (const p of this.typing().elementsOf(t as ObjectType)) parts.push(this.constWide(p));
      return this.ctx.tables().typing.tupleType(parts);
    }
    if (r?.kind === "object") {
      const given = r.fields.slice();
      let fields: Field[] = [];
      for (const f of given) fields.push({ ...f, type: this.constWide(f.type) });
      return this.ctx.tables().typing.objectType(fields);
    }
    return t;
  }

  // One type holding each of parts, which widen alike: the union of their literals or objects, as
  // TypeScript gives, so an object's fields stay linked; tuples are joined position by position,
  // since a union of tuples can't be destructured.
  private constJoin(this: Mut<this>, parts: Ref<Type[]>): Type {
    const r = recOf(this.typing(), parts[0]!);
    if (r?.kind === "object" && (r.tuple !== undefined)) {
      const count = this.typing().elementsOf(parts[0] as ObjectType).length;
      let joined: Type[] = [];
      for (let i: usize = 0; i < count; i++) {
        let column: Type[] = [];
        for (const p of parts) column.push(this.typing().elementsOf(p as ObjectType)[i]!);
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
    const least0 = (this.typing().rec(tuple).required ?? elements.length) + tail.length;
    if (parts.length < least0 && tail.length > 0) throw new CompileError("E0117", `type '${this.typing().show(tuple)}' has at least ${least0} elements, but this literal has ${parts.length}`, e.start, e.end);
    let ending: Expr[] = [];
    for (let k: usize = 0; k < tail.length; k++) ending.unshift(parts.pop()!);
    for (const x of ending) if (x.kind === "spread") throw fixedSpread(x);
    const restLast = this.typing().rec(tuple).rest !== undefined && e.kind === "object";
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
    if (count < least || (count > elements.length && this.typing().rec(tuple).rest === undefined)) {
      const counted = this.typing().rec(tuple).rest !== undefined ? `at least ${least}` : least === elements.length ? `${least}` : `${least} to ${elements.length}`;
      throw new CompileError("E0117", `type '${this.typing().show(tuple)}' has ${counted} element${elements.length === 1 ? "" : "s"}, but this literal has ${count}`, e.start, e.end);
    }
    // Optional elements left out are empty.
    for (let i = fixed.length; i < elements.length; i++) fixed.push({ id: nextId(this.ctx.tables().ids), kind: "null", start: e.end, end: e.end });
    for (let i: usize = 0; i < fixed.length; i++) {
      const t = this.ctx.value(fixed[i]!);
      this.ctx.coerceAs(fixed[i]!, t, elements[i]!, "type ", " is not assignable to type ", "");
    }
    // A rest tuple's further elements are an array literal of its rest type, spreads allowed.
    if (this.typing().rec(tuple).rest !== undefined) {
      const arg3400_1 = this.typing().rec(tuple).rest!;
      const rest = this.ctx.tables().typing.arrayType(arg3400_1);
      const extra: Expr = last.length > 0 ? last.pop()! : { id: nextId(this.ctx.tables().ids), kind: "array", elements: beyond, start: e.start, end: e.end };
      this.ctx.expect(extra, rest);
      const t = this.ctx.value(extra);
      this.ctx.coerceAs(extra, t, rest, "type ", " is not assignable to type ", "");
      fixed.push(extra);
    }
    for (let k: usize = 0; k < ending.length; k++) {
      const t = this.ctx.value(ending[k]!);
      this.ctx.coerceAs(ending[k]!, t, tail[k]!, "type ", " is not assignable to type ", "");
    }
    if (e.kind === "array") {
      let props: ObjectProp[] = [];
      let i: usize = 0;
      while (fixed.length > 0) {
        const value = fixed.shift()!;
        const id = nextId(this.ctx.tables().ids);
        props.push({ id, kind: "property", key: i < elements.length ? `${i}` : "...", start: value.start, end: value.end, value });
        i++;
      }
      while (ending.length > 0) {
        const key = `-${ending.length}`;
        const value = ending.shift()!;
        props.push({ id: nextId(this.ctx.tables().ids), kind: "property", key, start: value.start, end: value.end, value });
      }
      const tables = this.ctx.tables();
      const made = tables.rewrites.replace(e, { id: 0, kind: "object", props, start: e.start, end: e.end });
      this.ctx.tables().tupleLiterals.addId(made.id);
    }
    return tuple;
  }

  // An array literal with its spreads of tuples named by variables replaced by their elements.
  /** @throws {CompileError} */
  private tupleSpreads(this: Mut<this>, given: Ref<Expr>): Expr | undefined {
    const now = this.ctx.tables().rewrites.rewritten(given);
    const e = now !== undefined ? cloneExpr(now) : cloneExpr(given);
    if (e.kind !== "array" || !e.elements.some((x) => x !== undefined && x.kind === "spread")) return undefined;
    let list: Expr[] = [];
    for (const x of e.elements) {
      if (x === undefined) return undefined;
      list.push(cloneExpr(x));
    }
    let parts = this.builtins().tupleSpreadParts(list);
    if (parts === undefined) return undefined;
    let elements: Elements = [];
    while (parts.length > 0) elements.push(parts.shift()!);
    return this.ctx.tables().rewrites.replace(e, { id: e.id, kind: "array", elements, start: e.start, end: e.end });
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
    if ((node === undefined)) return this.ctx.tables().typing.tupleType(parts);
    // Checked once already, the literal's last part is its rest's array.
    let rests = false;
    for (const n of node.elements) if (n.rest) rests = true;
    const again = e.kind === "object" && rests;
    const given = again ? parts.slice(0, -1) : parts.slice();
    let optional: boolean[] = [];
    for (const n of node.elements) if (!n.rest) optional.push(n.optional);
    let required = -1;
    for (let i: usize = 0; i < optional.length; i++) if (required < 0 && optional[i]!) required = i as i64;
    let elements: Type[] = [];
    for (let i: usize = 0; i < optional.length; i++) elements.push(i >= given.length ? "null" : optional[i]! ? this.ctx.tables().typing.unionType([given[i]!, "null"]) : given[i]!);
    if (!rests) {
      if (given.length > optional.length) return this.ctx.tables().typing.tupleType(given);
      const count: usize = required < 0 ? elements.length : required as usize;
      return this.ctx.tables().typing.tupleType(elements, count);
    }
    const fixed = optional;
    // No parts past the fixed ones say nothing about the rest, as an empty array literal doesn't.
    const extra = given.slice(fixed.length as i64);
    const rest = again ? this.typing().rec(parts.at(-1) as ArrayType).element : extra.length === 0 ? "never" : this.ctx.tables().typing.unionType(extra);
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
    if (e.typeArgs.length !== 1 || e.args.length !== 1) throw new CompileError("E0504", "'parsePattern' takes the type to parse as and the string, as in 'parsePattern<`${number}px`>(s)'", e.start, e.end);
    const wanted = this.ctx.resolveType(e.typeArgs[0]!);
    const made = this.patternCall(e, e.args[0]!, e.typeArgs[0]!, wanted, "__patternParse");
    if (made.kind === "call") this.calls().callNamed(made);
    return { type: this.ctx.tables().typing.unionType([wanted, "null"]), what: "'parsePattern'" };
  }

  // A call of std's `helper` with `subject` and the strings `wanted` takes, each alternative written
  // as its pieces in `quasis` and its holes in `holes`, ended by an empty one. A hole is `string`,
  // `number` for a float, or an integer type's least and greatest values.
  /** @throws {CompileError} */
  patternCall(this: Mut<this>, e: Ref<Expr>, subject: Ref<Expr>, written: Ref<TypeNode>, wanted: Type, helper: string): Expr {
    let alternatives: Type[] = [];
    const r = this.typing().recOf(wanted);
    if (r !== undefined && r.kind === "union") for (const m of r.members) alternatives.push(m);
    else alternatives.push(wanted);
    let quasis: string[] = [];
    let holes: string[] = [];
    for (const m of alternatives) {
      const a = this.typing().recOf(m);
      if (a !== undefined && a.kind === "literal" && typeof a.value === "string" && a.owner === undefined) quasis.push(a.value);
      else if (a !== undefined && a.kind === "pattern") {
        for (const q of a.quasis) quasis.push(q);
        for (const h of a.holes) holes.push(holeText(h));
      } else throw new CompileError("E0101", `'matches' and 'parsePattern' test a string against a template literal type like \`\${number}px\` or string literals, not '${this.typing().show(wanted)}'`, written.start, written.end);
      holes.push("");
    }
    let tables = this.ctx.tables();
    let quasiArray: Extract<Expr, { kind: "array" }> = { id: nextId(tables.ids), kind: "array", elements: [], start: written.start, end: written.end };
    for (const q of quasis) quasiArray.elements.push({ id: nextId(tables.ids), kind: "string", value: q, start: written.start, end: written.end });
    let holeArray: Extract<Expr, { kind: "array" }> = { id: nextId(tables.ids), kind: "array", elements: [], start: written.start, end: written.end };
    for (const h of holes) holeArray.elements.push({ id: nextId(tables.ids), kind: "string", value: h, start: written.start, end: written.end });
    const callee: Expr = { id: nextId(tables.ids), kind: "ident", name: helper, start: e.start, end: e.end };
    const args: Expr[] = [cloneExpr(subject), quasiArray, holeArray];
    return tables.rewrites.replace({ id: idOfExpr(e) }, { id: idOfExpr(e), kind: "call", callee, typeArgs: [], args, optional: false, start: e.start, end: e.end });
  }

  // A SIMD type's constructor, `f32x4(a, b, c, d)`, and its statics `splat(x)` and `load(a, i)`;
  // `load` is std's helper, which borrows the array as any function does.
  /** @throws {CompileError} */
  simdStatic(this: Mut<this>, e: Ref<Call>, callee: Ref<Expr>, name: string): { type: Type; what: string } {
    const type = simdTypeNamed(this.ctx.tables().typing, name)!;
    const lanes = this.typing().simd(type)!;
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `'${name}' takes no type argument`, e.start, e.end);
    const op = callee.kind === "member" ? callee.name : "make";
    const mask = lanes.element === "boolean";
    if (op === "load" && !mask) {
      const tables = this.ctx.tables();
      const helper: Expr = { id: nextId(tables.ids), kind: "ident", name: `__simd_${name}_load`, start: callee.start, end: callee.end };
      let args: Expr[] = [];
      for (const a of e.args) args.push(cloneExpr(a));
      const made = tables.rewrites.replace(e, { ...callNode(e), callee: helper, args });
      if (made.kind === "call") return this.calls().callNamed(made);
    }
    if (op !== "make" && op !== "splat") throw new CompileError("E0502", `'${name}' has no '${op}'; make one with '${name}(...)' with its ${lanes.size} lanes, '${name}.splat(x)'${mask ? "" : ` or '${name}.load(array, index)'`}`, callee.start, callee.end);
    const count: usize = op === "make" ? lanes.size : 1;
    if (e.args.length !== count) throw new CompileError("E0504", op === "make" ? `'${name}' takes its ${lanes.size} lanes, each a '${this.typing().show(lanes.element)}'` : `'${name}.splat' takes the '${this.typing().show(lanes.element)}' every lane holds`, e.start, e.end);
    for (const a of e.args) this.simdLane(a, lanes.element, `'${name}'`);
    this.ctx.tables().simdCalls.setId(e.id, op);
    return { type, what: `'${name}'` };
  }

  // An argument giving one lane's value, its literal taking the lane's type.
  /** @throws {CompileError} */
  private simdLane(this: Mut<this>, a: Ref<Expr>, lane: Type, what: string) {
    this.ctx.expect(a, lane);
    const t = this.ctx.read(a);
    if (t !== lane && !this.ctx.adapt(a, lane)) throw new CompileError("E0111", `${what} takes a '${this.typing().show(lane)}' here, not '${this.typing().show(t)}'; convert it with 'as', as in 'x as ${this.typing().show(lane)}'`, a.start, a.end);
  }

  // A SIMD vector's or mask's methods, lane by lane: reductions, comparisons giving a mask, a
  // mask's select, any and all, and `store`, std's helper, which borrows the array mutably.
  /** @throws {CompileError} */
  simdMethod(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, type: Type, lanes: { element: Type; size: usize }): { type: Type; what: string } {
    const name = this.typing().show(type);
    const what = `'${name}.${callee.name}'`;
    if (callee.optional || this.receivers().linked(callee)) throw new CompileError("E0801", `${what} can't be called through an optional chain yet; check for null first`, callee.start, callee.end);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `${what} takes no type argument`, e.start, e.end);
    const mask = lanes.element === "boolean";
    const methods = mask ? ["any", "all", "select", "toArray"] : ["sum", "min", "max", "lt", "le", "gt", "ge", "eq", "ne", "store", "toArray"];
    if (!methods.includes(callee.name)) throw new CompileError("E0502", `'${name}' has no method '${callee.name}'${didYouMean(callee.name, methods.clone())}; it has ${methods.map((m) => `'${m}'`).join(", ")}`, callee.start, callee.end);
    if (callee.name === "store") {
      const tables = this.ctx.tables();
      const helper: Expr = { id: nextId(tables.ids), kind: "ident", name: `__simd_${name}_store`, start: callee.start, end: callee.end };
      let args: Expr[] = [cloneExpr(callee.object)];
      for (const a of e.args) args.push(cloneExpr(a));
      const made = tables.rewrites.replace(e, { ...callNode(e), callee: helper, args });
      if (made.kind === "call") return this.calls().callNamed(made);
    }
    const arg3568_1 = this.ctx.held().types.get(callee.object)!;
    this.coercion().loaded(callee.object, arg3568_1);
    let result: Type = type;
    if (callee.name === "sum" || callee.name === "min" || callee.name === "max" || callee.name === "any" || callee.name === "all" || callee.name === "toArray") {
      if (e.args.length !== 0) throw new CompileError("E0504", `${what} takes no argument`, e.start, e.end);
      result = callee.name === "toArray" ? this.ctx.tables().typing.fixedType(lanes.element, lanes.size) : callee.name === "any" || callee.name === "all" ? "boolean" : lanes.element;
    } else if (callee.name === "select") {
      if (e.args.length !== 2) throw new CompileError("E0504", `${what} takes the vector whose lanes it takes where the mask is true, then the one for where it is false`, e.start, e.end);
      const a = this.ctx.read(e.args[0]!);
      const b = this.ctx.read(e.args[1]!);
      const chosen = this.typing().simd(a);
      if (chosen === undefined || chosen.element === "boolean" || chosen.size !== lanes.size || a !== b) throw new CompileError("E0111", `${what} takes two vectors of one type with ${lanes.size} lanes, not '${this.typing().show(a)}' and '${this.typing().show(b)}'`, e.start, e.end);
      result = a;
    } else {
      if (e.args.length !== 1) throw new CompileError("E0504", `${what} takes the '${name}' to compare with`, e.start, e.end);
      this.ctx.expect(e.args[0]!, type);
      const other = this.ctx.read(e.args[0]!);
      if (other !== type) throw new CompileError("E0111", `${what} compares with another '${name}', not '${this.typing().show(other)}'`, e.args[0]!.start, e.args[0]!.end);
      result = this.ctx.tables().typing.fixedType("boolean", lanes.size, true);
    }
    this.ctx.tables().simdCalls.setId(e.id, callee.name);
    return { type: result, what };
  }

  // `FixedArray.filled<T, N>(v)`: N copies of `v`, its type written or the one expected.
  /** @throws {CompileError} */
  filled(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    if (callee.name !== "filled" && callee.name !== "from") throw new CompileError("E0502", `'FixedArray' has no '${callee.name}'; make one with 'FixedArray.filled<T, N>(value)', 'FixedArray.from<T, N>(array)' or a literal`, callee.start, callee.end);
    let written: Type | undefined;
    if (e.typeArgs.length > 0) {
      const refId = nextId(this.ctx.tables().ids);
      written = this.ctx.resolveType({ id: refId, kind: "ref", name: "FixedArray", args: cloneTypeNodes(e.typeArgs), start: e.start, end: e.end });
    } else written = this.ctx.exprsState.wanted.get(e);
    const wantedRec = written === undefined ? undefined : recOf(this.typing(), written);
    if (callee.name === "from" && wantedRec?.kind === "union") written = wantedRec.members.find((m) => isFixed(this.typing(), m));
    if (callee.name === "from") return this.fixedFrom(e, written);
    if ((written === undefined) || !isFixed(this.typing(), written)) throw new CompileError("E0104", "say which fixed array to fill, as in 'FixedArray.filled<i64, 4>(0)'", e.start, e.end);
    if (e.args.length !== 1) throw new CompileError("E0504", "'FixedArray.filled' takes the value to fill it with", e.start, e.end);
    this.receivers().clonable(this.typing().rec(written).element, { start: e.start, end: e.end }, "FixedArray.filled");
    this.ctx.expect(e.args[0]!, this.typing().rec(written).element);
    const t = this.ctx.value(e.args[0]!);
    this.ctx.coerceAs(e.args[0]!, t, this.typing().rec(written).element, "argument of type ", " is not assignable to parameter of type ", "");
    // Each instance's own type, as a generic body's differ, and a statement keeps it too.
    this.ctx.tables().fixedFills.addId(e.id);
    this.ctx.types().set(e, written);
    return { type: written, what: "'FixedArray.filled'" };
  }

  // `FixedArray.from<T, N>(xs)`: clones of xs's elements as a fixed array, or null when xs doesn't
  // hold exactly N, so the length is checked where it can't be known while compiling.
  /** @throws {CompileError} */
  fixedFrom(this: Mut<this>, e: Ref<Call>, written: Type | undefined): { type: Type; what: string } {
    if ((written === undefined) || !isFixed(this.typing(), written)) throw new CompileError("E0104", "say which fixed array to make, as in 'FixedArray.from<i64, 4>(xs)'", e.start, e.end);
    if (e.args.length !== 1 || e.args[0]!.kind === "spread") throw new CompileError("E0504", "'FixedArray.from' takes the array to copy", e.start, e.end);
    const element = this.typing().rec(written).element;
    this.receivers().clonable(element, { start: e.start, end: e.end }, "FixedArray.from");
    const array = this.ctx.tables().typing.arrayType(element);
    this.ctx.expect(e.args[0]!, array);
    const t = this.ctx.value(e.args[0]!);
    const held = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
    if (!isArray(this.typing(), held) || this.typing().rec(held).element !== element) {
      throw new CompileError("E0101", `argument of type '${this.typing().show(t)}' is not assignable to parameter of type '${this.typing().show(array)}'`, e.args[0]!.start, e.args[0]!.end);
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
  fixedMethod(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    if (CHANGING_METHODS.has(callee.name) || callee.name === "push" || callee.name === "pop" || callee.name === "sort") {
      throw new CompileError("E0502", `a FixedArray keeps its length and order; use 'toSorted', 'toReversed' or 'with' for a changed copy, or 'Array.from' for an array to change`, callee.start, callee.end);
    }
    if (!FIXED_METHODS.has(callee.name)) throw new CompileError("E0502", `a FixedArray has no method '${callee.name}'; loop over it with 'for...of', read 'length', or make an array with 'Array.from'`, callee.start, callee.end);
    const [start, end] = [callee.start, callee.end];
    const arrayName: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: "Array", start, end };
    const fromCallee: Expr = { id: nextId(this.ctx.tables().ids), kind: "member", object: arrayName, name: "from", optional: false, start, end };
    const from: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: fromCallee, args: [cloneExpr(callee.object)], typeArgs: [], optional: false, start, end };
    const method: Expr = { id: nextId(this.ctx.tables().ids), kind: "member", object: from, name: callee.name, optional: false, start, end };
    const args: Expr[] = e.args.map((a) => cloneExpr(a));
    const made = this.ctx.tables().rewrites.replace(e, { id: 0, kind: "call", callee: method, args, typeArgs: cloneTypeNodes(e.typeArgs), optional: false, start: e.start, end: e.end });
    return this.receivers().callMade(made);
  }

  // `Array.of(a, b)` is the array literal `[a, b]`; `Array.from(x, f?)` is the array of what x
  // holds, clones of an array's elements, a string's code points or a generator's values, or of
  // `0` to `n - 1` from `{ length: n }`, mapped by f when there is one.
  // `x.toFixed(digits)` prints a number with that many digits after the point, as JavaScript does.
  /** @throws {CompileError} */
  toFixed(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.args.length > 1) throw new CompileError("E0504", "'toFixed' takes how many digits to print after the point, 0 when not given", e.start, e.end);
    if (e.callee.kind === "member") this.coercion().loaded(e.callee.object, this.ctx.held().types.get(e.callee.object)!);
    this.ctx.tables().fixedPrints.addId(e.id);
    if (e.args.length === 0) return { type: "string", what: "'toFixed'" };
    const t = this.ctx.value(e.args[0]!);
    if (t !== "i64" && !this.ctx.adapt(e.args[0]!, "i64")) throw new CompileError("E0504", `'toFixed' takes its digits as an 'i64', not '${this.typing().show(t)}'`, e.args[0]!.start, e.args[0]!.end);
    return { type: "string", what: "'toFixed'" };
  }

  // `x.toPrecision(digits)` and `x.toExponential(digits)` print a number as JavaScript does: that
  // many significant digits, or digits after an exponent's point.
  /** @throws {CompileError} */
  toPrecision(this: Mut<this>, e: Ref<Call>, name: "toPrecision" | "toExponential"): { type: Type; what: string } {
    const what = `'${name}'`;
    if (e.args.length > 1) throw new CompileError("E0504", name === "toPrecision" ? "'toPrecision' takes how many significant digits to print, or none to print as String(x) does" : "'toExponential' takes how many digits to print after the point, or none for as many as the number needs", e.start, e.end);
    if (e.callee.kind === "member") this.coercion().loaded(e.callee.object, this.ctx.held().types.get(e.callee.object)!);
    this.ctx.tables().precisionPrints.setId(e.id, name);
    if (e.args.length === 0) return { type: "string", what };
    const t = this.ctx.value(e.args[0]!);
    if (t !== "i64" && !this.ctx.adapt(e.args[0]!, "i64")) throw new CompileError("E0504", `${what} takes its digits as an 'i64', not '${this.typing().show(t)}'`, e.args[0]!.start, e.args[0]!.end);
    return { type: "string", what };
  }

  // `x.toString(radix?)`: String(x), or its digits in the radix given, as JavaScript prints them.
  /** @throws {CompileError} */
  numberText(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.args.length > 1) throw new CompileError("E0504", "'toString' takes at most a radix", e.start, e.end);
    if (e.callee.kind === "member") this.coercion().loaded(e.callee.object, this.ctx.held().types.get(e.callee.object)!);
    if (e.args.length > 0) {
      const radix = this.ctx.value(e.args[0]!);
      this.ctx.coerce(e.args[0]!, radix, "i64", "a radix is an 'i64' from 2 to 36");
    }
    return { type: "string", what: "'toString'" };
  }

  // `x.checkedAdd(y)` and its kin: the other operand is x's type, or a `u32` for a shift or a
  // power; checked gives an Option, overflowing a tuple with whether it overflowed.
  /** @throws {CompileError} */
  integerCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, type: Integer): { type: Type; what: string } {
    const named = integerMethod(callee.name)!;
    const family = named[0];
    const operation = named[1];
    const what = `'${callee.name}'`;
    if (callee.optional || this.receivers().linked(callee)) throw new CompileError("E0801", `${what} can't be called through an optional chain yet; check for null first`, callee.start, callee.end);
    if (operation === "Neg" && family === "saturating" && !integerInfo(type).signed) throw new CompileError("E0502", `'${this.typing().show(type)}' has no method ${what}: an unsigned number is never negated past its range; use 'checkedNeg' or 'wrappingNeg'`, callee.start, callee.end);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `${what} takes no type argument`, e.start, e.end);
    const arg3568_1 = this.ctx.held().types.get(callee.object)!;
    this.coercion().loaded(callee.object, arg3568_1);
    const other: Integer = operation === "Shl" || operation === "Shr" || operation === "Pow" ? "u32" : type;
    const arity: usize = operation === "Neg" ? 0 : 1;
    if (e.args.length !== arity) throw new CompileError("E0504", arity === 0 ? `${what} takes no argument` : `${what} takes one '${this.typing().show(other)}'`, e.start, e.end);
    for (const a of e.args) {
      const t = this.ctx.read(a);
      if (t !== other && !this.ctx.adapt(a, other)) throw new CompileError("E0111", `${what} on '${this.typing().show(type)}' takes a '${this.typing().show(other)}', not '${this.typing().show(t)}'; convert it with 'as', as in 'n as ${this.typing().show(other)}'`, a.start, a.end);
    }
    this.ctx.tables().integerCalls.addId(e.id);
    const result = family === "checked" ? this.ctx.tables().typing.unionType([type, "null"]) : family === "overflowing" ? this.ctx.tables().typing.tupleType([type, "boolean"]) : type;
    return { type: result, what };
  }

  // `u8.from(x)`, x when it fits in a `u8` and null when it doesn't, and `u8.saturate(x)`, x
  // clamped to the range, where `x as u8` keeps the low bits.
  /** @throws {CompileError} */
  integerConversion(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, target: Integer): { type: Type; what: string } {
    const what = `'${target}.${callee.name}'`;
    if (e.optional || callee.optional) throw new CompileError("E0505", `'${target}' is always there, so ${what} is called without '?.'`, e.start, e.end);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `${what} takes no type argument`, e.start, e.end);
    if (e.args.length !== 1) throw new CompileError("E0504", `${what} takes one integer`, e.start, e.end);
    const read = this.ctx.read(e.args[0]!);
    const t = this.ctx.tables().typing.lower(read);
    if (!isInteger(t)) throw new CompileError("E0111", `${what} takes an integer, not '${this.ctx.typing().show(t)}'; a float converts with 'as', which rounds toward zero and saturates`, e.args[0]!.start, e.args[0]!.end);
    this.ctx.tables().integerConversions.addId(e.id);
    const type: Type = callee.name === "from" ? this.ctx.tables().typing.unionType([target, "null"]) : target;
    return { type, what };
  }

  // The global `parseInt`, `parseFloat`, `Number` and `Number.parse...` a call makes, unless a
  // name of the program's hides it.
  parserOf(this: Mut<this>, callee: Ref<Expr>): "parseInt" | "parseFloat" | "Number" | undefined {
    if (callee.kind === "ident" && this.unhidden(callee.name)) {
      if (callee.name === "parseInt") return "parseInt";
      if (callee.name === "parseFloat") return "parseFloat";
      if (callee.name === "Number") return "Number";
    }
    if (callee.kind === "member" && callee.object.kind === "ident" && callee.object.name === "Number" && this.unhidden("Number")) {
      if (callee.name === "parseInt") return "parseInt";
      if (callee.name === "parseFloat") return "parseFloat";
    }
    return undefined;
  }

  // `panic(message?)`, `todo(message?)` and `unreachable(message?)`, Rust's: a panic at the call,
  // typed `never`.
  /** @throws {CompileError} */
  explicitPanic(this: Mut<this>, e: Ref<Call>, name: string): { type: Type; what: string } {
    if (e.typeArgs.length > 0 || e.args.length > 1) throw new CompileError("E0504", `'${name}' takes an optional message, as in '${name}("why")'`, e.start, e.end);
    if (e.args.length > 0) {
      const t = this.ctx.read(e.args[0]!);
      if (t !== "never" && !stringLike(this.ctx.tables().typing, t)) throw new CompileError("E0504", `a panic's message is a string, not '${this.ctx.typing().show(t)}'`, e.args[0]!.start, e.args[0]!.end);
      if (t !== "string" && t !== "never") this.ctx.coerce(e.args[0]!, t, "string", "");
    }
    this.ctx.tables().panics.setId(e.id, PANICS[name]!);
    return { type: "never", what: `'${name}'` };
  }

  // Whether a global's name is the global's: no name of the program's hides it.
  unhidden(this: Mut<this>, name: string): boolean {
    return this.ctx.lookup(name, undefined) === undefined && !this.ctx.classes().has(name) && !this.ctx.byName().has(name) && !this.ctx.byName().has(`const ${name}`) && !this.ctx.enums().has(name);
  }

  // Parsing a number gives an Option where JavaScript would give NaN.
  /** @throws {CompileError} */
  parse(this: Mut<this>, e: Ref<Call>, name: "parseInt" | "parseFloat" | "Number"): { type: Type; what: string } {
    const what = `'${name}'`;
    const most: usize = name === "parseInt" ? 2 : 1;
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `${what} takes no type argument`, e.start, e.end);
    if (e.args.length < 1 || e.args.length > most) throw new CompileError("E0504", name === "parseInt" ? "'parseInt' takes a string and an optional radix" : `${what} takes one string`, e.start, e.end);
    const t = this.ctx.read(e.args[0]!);
    if (!stringLike(this.ctx.tables().typing, t)) {
      const hint = name === "Number" && isNumeric(t) ? "; to convert a number, write 'x as f64'" : "";
      throw new CompileError("E0504", `${what} parses a string, not '${this.typing().show(t)}'${hint}`, e.args[0]!.start, e.args[0]!.end);
    }
    if (t !== "string") this.ctx.coerce(e.args[0]!, t, "string", "");
    if (e.args.length > 1) {
      const r = this.ctx.value(e.args[1]!);
      if (r !== "i64" && !this.ctx.adapt(e.args[1]!, "i64")) throw new CompileError("E0504", `a radix is an 'i64', not '${this.typing().show(r)}'`, e.args[1]!.start, e.args[1]!.end);
    }
    this.ctx.tables().parses.setId(e.id, name);
    return { type: this.ctx.tables().typing.unionType([name === "parseInt" ? "i64" : "f64", "null"]), what };
  }

  // `re.test(s)` and `re.exec(s)`. A regex keeps no `lastIndex`, so on a `g` or `y` regex they
  // would loop forever where JavaScript moves on; `matchAll` goes through every match instead.
  // `re.testAt(s, i)` and `re.execAt(s, i)` match from i as JavaScript's do from `lastIndex`,
  // anchored there under `y`, with the position passed in rather than kept.
  /** @throws {CompileError} */
  regexCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, t: RegexType, generic: boolean): { type: Type; what: string } {
    const what = `'${callee.name}'`;
    const at = callee.name === "testAt" || callee.name === "execAt";
    if (callee.name !== "test" && callee.name !== "exec" && !at) throw new CompileError("E0508", `'RegExp' has no method '${callee.name}' in Fish; it has 'test', 'exec', 'testAt' and 'execAt', and strings take regexes in 'replace', 'split', 'match' and 'matchAll'`, callee.start, callee.end);
    if (callee.optional || e.optional) throw new CompileError("E0505", `a regex is always there, so ${what} is called without '?.'`, e.start, e.end);
    const flags = this.typing().rec(t).flags;
    if (at && flags.includes("g")) throw new CompileError("E0508", `${what} matches once from the position it is given, so it takes a regex without the 'g' flag; use 'matchAll' to go through every match`, e.start, e.end);
    if (!at && /[gy]/.test(flags)) {
      throw new CompileError("E0508", `a Fish regex keeps no 'lastIndex', so ${what} on a regex with the '${flags.includes("g") ? "g" : "y"}' flag would start at 0 every time; ${callee.name === "exec" ? "use 'matchAll' to go through every match, or" : ""} drop the flag${flags.includes("g") ? "" : `, or call '${callee.name}At' with the position to match at`}`, e.start, e.end);
    }
    if (e.args.length !== (at ? 2 : 1)) throw new CompileError("E0504", at ? `${what} takes the string to match and the position to match from` : `${what} takes the string to match`, e.start, e.end);
    const s = this.ctx.read(e.args[0]!);
    if (!stringLike(this.ctx.tables().typing, s)) throw new CompileError("E0504", `${what} matches a string, not '${this.typing().show(s)}'`, e.args[0]!.start, e.args[0]!.end);
    if (s !== "string") this.ctx.coerce(e.args[0]!, s, "string", "");
    if (at) {
      const i = this.ctx.value(e.args[1]!);
      if (i !== "i64" && !this.ctx.adapt(e.args[1]!, "i64")) throw new CompileError("E0504", `a position is an 'i64', not '${this.typing().show(i)}'`, e.args[1]!.start, e.args[1]!.end);
    }
    const arg3675_1 = this.ctx.held().types.get(callee.object)!;
    this.coercion().loaded(callee.object, arg3675_1);
    const exec = callee.name === "exec" || callee.name === "execAt";
    if (exec && (this.typing().rec(t).any !== undefined) && !generic) {
      throw new CompileError("E0508", `${what} types its match from the regex's pattern, which isn't known for a 'RegExp' kept here; call it where the regex is written, or pass the regex as a parameter`, e.start, e.end);
    }
    this.ctx.tables().regexCalls.setId(e.id, callee.name === "testAt" ? "testAt" : callee.name === "execAt" ? "execAt" : callee.name === "test" ? "test" : "exec");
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
    return r.kind === "param" && kindOf(this.typing(), r.bound) === "regex" ? r.bound as RegexType : undefined;
  }

  // `re.source`, `re.flags` and the flag properties, known from its type.
  /** @throws {CompileError} */
  regexMember(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>, t: RegexType, generic: boolean): Type {
    if ((this.typing().rec(t).any !== undefined) && !generic && (e.name === "source" || e.name === "flags" || e.name in REGEX_FLAGS)) {
      throw new CompileError("E0508", `'${e.name}' is known from a regex's pattern, which isn't known for a 'RegExp' kept here; read it where the regex is written, or pass the regex as a parameter`, e.start, e.end);
    }
    if (e.name === "source" || e.name === "flags") return "string";
    if (e.name in REGEX_FLAGS) return "boolean";
    if (e.name === "lastIndex") throw new CompileError("E0508", "a Fish regex keeps no state, so it has no 'lastIndex'; use 'matchAll' to go through every match", e.start, e.end);
    throw new CompileError("E0502", `property '${shownName(e.name)}' does not exist on type '${this.typing().show(t)}'`, e.start, e.end);
  }

  // `Date.now()` and `performance.now()`, unless a name of the program's hides `Date` or
  // `performance`; Date's other members, but `Date.UTC`, aren't there yet. std's Date class, under its own name or
  // the one it takes beside a program's own Date, and std's performance, are the clock's owners rather than hiding names.
  /** @throws {CompileError} */
  clockOf(this: Mut<this>, callee: Ref<Expr>): "Date.now" | "performance.now" | undefined {
    if (callee.kind !== "member" || callee.object.kind !== "ident") return undefined;
    const std = callee.object.name === "std Date" && callee.start >= STD_BASE;
    const owner = std ? "Date" : callee.object.name;
    const declared = this.ctx.classes().get(owner);
    const hidden = declared !== undefined && !(owner === "Date" && this.ctx.view().arenas.classOf(declared).node.start >= STD_BASE);
    const constant = this.ctx.byName().get(`const ${owner}`);
    const ownConstant = constant !== undefined && !(owner === "performance" && this.ctx.view().arenas.bodyOf(constant).start >= STD_BASE);
    if ((owner !== "Date" && owner !== "performance") || (!std && ((this.ctx.lookup(owner, undefined) !== undefined) || hidden || this.ctx.byName().has(owner) || ownConstant || this.ctx.enums().has(owner)))) return undefined;
    // std's Date has UTC and parse as static methods of its own, and std's performance its marks and measures.
    if ((owner === "Date" && (callee.name === "UTC" || callee.name === "parse")) || (owner === "performance" && callee.name !== "now")) return undefined;
    if (callee.name !== "now") throw new CompileError("E0801", `'${owner}.${callee.name}' isn't supported yet; '${owner}.now()' is`, callee.start, callee.end);
    return owner === "Date" ? "Date.now" : "performance.now";
  }

  // `JSON.stringify` and `JSON.parse`, unless a name of the program's hides `JSON`.
  jsonOf(this: Mut<this>, callee: Ref<Expr>): "stringify" | "parse" | undefined {
    if (callee.kind !== "member" || callee.object.kind !== "ident" || callee.object.name !== "JSON") return undefined;
    if ((this.ctx.lookup("JSON", undefined) !== undefined) || this.ctx.classes().has("JSON") || this.ctx.byName().has("JSON") || this.ctx.byName().has("const JSON") || this.ctx.enums().has("JSON")) return undefined;
    return callee.name === "stringify" ? "stringify" : callee.name === "parse" ? "parse" : undefined;
  }

  // `JSON.stringify(x, keys?, indent?)`: x written as JSON text, which its type decides, keeping
  // only the keys a list names, in its order, and indented by a number of spaces or a string.
  /** @throws {CompileError} */
  stringify(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.typeArgs.length > 0) throw new CompileError("E0106", "'JSON.stringify' takes no type argument; the value's type decides how it is written", e.start, e.end);
    if (e.args.length === 0) throw new CompileError("E0509", "'JSON.stringify' takes the value to write", e.start, e.end);
    if (e.args.length > 3) throw new CompileError("E0504", "'JSON.stringify' takes the value, a list of keys and an indent", e.args[3]!.start, e.args[3]!.end);
    const read = this.ctx.read(e.args[0]!);
    this.interop().jsonable(read, { start: e.args[0]!.start, end: e.args[0]!.end }, "written as");
    if (e.args.length > 1) {
      const list: Ref<Expr> = e.args[1]!;
      if (list.kind === "arrow" || list.kind === "function") throw unsupported("'JSON.stringify' replacer functions", list);
      const keys = this.ctx.tables().typing.arrayType("string");
      if (!writtenEmpty(list, this.ctx.locals())) this.ctx.expect(list, keys);
      const t = this.ctx.read(list);
      if (t !== "null") this.ctx.coerceAs(list, t, keys, "'JSON.stringify' takes a list of keys, so ", " is not assignable to ", "");
    }
    if (e.args.length > 2) {
      const indent: Ref<Expr> = e.args[2]!;
      const t = this.ctx.read(indent);
      const r = typeof t === "string" ? undefined : this.typing().rec(t);
      const literal = r !== undefined && r.kind === "literal" && r.owner === undefined && typeof r.value !== "boolean";
      if (t !== "null" && t !== "string" && !isNumeric(t) && !literal) throw new CompileError("E0509", `'JSON.stringify' indents by a number of spaces or a string, not '${this.typing().show(t)}'`, indent.start, indent.end);
    }
    this.ctx.tables().jsonCalls.set(cloneExpr(e), "stringify");
    return { type: "string", what: "'JSON.stringify'" };
  }

  // `JSON.parse<T>(s)`: s read as a T, throwing a JsonError when it isn't one.
  /** @throws {CompileError} */
  jsonParse(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    // Without a type it reads the dynamic `Json` value, as TypeScript's gives `any`.
    if (e.typeArgs.length > 1) throw new CompileError("E0106", "'JSON.parse' takes one type argument, the type to read", e.start, e.end);
    if (e.args.length > 2) throw new CompileError("E0504", "'JSON.parse' takes the text to read and a reviver", e.args[2]!.start, e.args[2]!.end);
    if (e.args.length === 2) return this.revived(e);
    if (e.args.length === 0) throw new CompileError("E0509", "'JSON.parse' takes the text to read", e.start, e.end);
    const written: TypeNode = e.typeArgs.length > 0 ? cloneTypeNode(e.typeArgs[0]!) : { id: nextId(this.ctx.tables().ids), kind: "ref", name: JSON_VALUE_NAME, args: [], start: e.start, end: e.end };
    const t = this.ctx.resolveType(written);
    this.interop().jsonable(t, { start: written.start, end: written.end }, "read from");
    if (this.typing().holdsRef(t)) throw new CompileError("E0509", `'JSON.parse' makes owned values, so '${this.typing().show(t)}' can't hold references`, written.start, written.end);
    if (this.ctx.tables().typing.holdsPattern(t)) throw unsupported("template literal pattern types in 'JSON.parse'", written);
    if (this.typing().holdsPart(t, (u) => typeof u !== "string" && this.typing().kindOf(u) === "fixed")) throw unsupported("fixed-size arrays in 'JSON.parse'", written);
    if (this.typing().holdsPart(t, (u) => this.typing().isTuple(u) && this.typing().tailOf(u as ObjectType).length > 0)) throw unsupported("tuples with elements after a rest element in 'JSON.parse'", written);
    // Reading builds an instance without its constructor, so nothing would say it is one to dispose.
    if (this.typing().holdsPart(t, (u) => this.typing().disposable(u))) throw new CompileError("E0509", "a class with a '[Symbol.dispose]' method can't be read from JSON, which would make one without running its constructor; read its fields and make it with 'new'", written.start, written.end);
    const hidden = this.typing().holdsPart(t, (u) => typeof u !== "string" && this.typing().kindOf(u) === "class" && this.typing().rec(u).fields.some((f) => f.name.startsWith("#")));
    if (hidden) throw new CompileError("E0509", "a class with '#private' fields can't be read from JSON, since JSON doesn't hold them", written.start, written.end);
    const s = this.ctx.read(e.args[0]!);
    if (!stringLike(this.ctx.tables().typing, s)) throw new CompileError("E0509", `'JSON.parse' reads a string, not '${this.typing().show(s)}'`, e.args[0]!.start, e.args[0]!.end);
    if (s !== "string") this.ctx.coerce(e.args[0]!, s, "string", "");
    const error = this.ctx.view().arenas.classOf(this.ctx.classes().get("JsonError")!).type;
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
    const named: TypeNode = { id: nextId(this.ctx.tables().ids), kind: "ref", name: JSON_VALUE_NAME, args: [], ...at };
    const json = this.ctx.resolveType(named);
    const reviver = cloneExpr(e.args[1]!);
    const fn = this.ctx.tables().typing.functionType(["key", "value"], ["string", json], json);
    this.ctx.expect(reviver, fn);
    const parsed: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: cloneExpr(e.callee), args: [cloneExpr(e.args[0]!)], typeArgs: [], optional: false, ...at };
    let by = this.interop().stdHelper("'JSON.parse'", "json revive", [parsed, reviver], e);
    if (e.typeArgs.length > 0) {
      const object: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: "JSON", ...at };
      const stringify: Expr = { id: nextId(this.ctx.tables().ids), kind: "member", object, name: "stringify", optional: false, ...at };
      const written: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: stringify, args: [by], typeArgs: [], optional: false, ...at };
      by = { id: nextId(this.ctx.tables().ids), kind: "call", callee: cloneExpr(e.callee), args: [written], typeArgs: e.typeArgs.map((t) => cloneTypeNode(t)), optional: false, ...at };
    }
    const made = this.ctx.tables().rewrites.replace(e, by);
    return this.receivers().callMade(made);
  }

  // `structuredClone(x)`: a deep copy, which is `x.clone()`. JavaScript's can't copy a function,
  // so this refuses one too, though a closure can be cloned.
  /** @throws {CompileError} */
  structuredClone(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.optional) throw new CompileError("E0505", "'structuredClone' is always there, so it is called without '?.'", e.start, e.end);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", "'structuredClone' takes no type argument; the copy has the value's type", e.start, e.end);
    if (e.args.length === 0) throw new CompileError("E0504", "'structuredClone' takes the value to copy", e.start, e.end);
    if (e.args.length > 1) throw unsupported("'structuredClone' options", e.args[1]!);
    const x: Ref<Expr> = e.args[0]!;
    if (x.kind === "spread") throw new CompileError("E0504", "'structuredClone' takes one value, not a spread", x.start, x.end);
    const at = { start: e.start, end: e.end };
    const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "member", object: cloneExpr(x), name: "clone", optional: false, ...at };
    const made = this.ctx.tables().rewrites.replace(e, { id: 0, kind: "call", callee, args: [], typeArgs: [], optional: false, ...at });
    let result: { type: Type; what: string } | undefined = undefined;
    try {
      result = this.receivers().callMade(made);
    } catch (err) {
      if (err instanceof CompileError && err.code === "E0213") throw new CompileError("E0213", `'structuredClone' copies as 'clone()' does: ${err.message}`, x.start, x.end);
      throw err;
    }
    const stored = this.ctx.tables().typing.lower(result!.type);
    for (const u of this.typing().partsOf(stored)) {
      const kind = typeof u === "string" ? undefined : this.typing().kindOf(u);
      if (kind !== "closure" && kind !== "function") continue;
      const holder = u === stored ? "it is one" : `it holds one, '${this.typing().show(u)}'`;
      throw new CompileError("E0213", `'structuredClone' can't copy a function, as JavaScript's can't, and ${holder}; copy the data beside it instead`, x.start, x.end);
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
  numberPredicate(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    const what = `'Number.${callee.name}'`;
    if (callee.optional || e.optional) throw new CompileError("E0505", "'Number' is always there, so its functions are called without '?.'", e.start, e.end);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `${what} takes no type argument`, e.start, e.end);
    if (e.args.length !== 1) throw new CompileError("E0504", `${what} takes one number`, e.start, e.end);
    const a: Ref<Expr> = e.args[0]!;
    const f64: TypeNode = { id: nextId(this.ctx.tables().ids), kind: "ref", name: "f64", args: [], start: a.start, end: a.end };
    const arg: Expr = { id: nextId(this.ctx.tables().ids), kind: "as", expr: cloneExpr(a), type: f64, start: a.start, end: a.end };
    this.ctx.tables().numericAs.addId(arg.id);
    const by = this.interop().stdHelper(`Number.${callee.name}`, NUMBER_PREDICATES[callee.name]!, [arg], e);
    const made = this.ctx.tables().rewrites.replace(e, by);
    return this.receivers().callMade(made);
  }

  // `RegExp.escape(s)`: escaped while compiling when its text is known there, as a literal's is,
  // and by the prelude's function otherwise.
  /** @throws {CompileError} */
  regexEscape(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.optional) throw new CompileError("E0505", "'RegExp' is always there, so 'RegExp.escape' is called without '?.'", e.start, e.end);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", "'RegExp.escape' takes no type argument", e.start, e.end);
    if (e.args.length !== 1 || e.args[0]!.kind === "spread") throw new CompileError("E0504", "'RegExp.escape' takes one string", e.start, e.end);
    const known = knownText(e);
    if (known === undefined) {
      const by = this.interop().stdHelper("RegExp.escape", "regexp escape", [cloneExpr(e.args[0]!)], e);
      const made = this.ctx.tables().rewrites.replace(e, by);
      return this.receivers().callMade(made);
    }
    const folded = this.ctx.tables().rewrites.replace(e, { id: 0, kind: "string", value: known, start: e.start, end: e.end });
    return { type: this.ctx.value(folded), what: "'RegExp.escape'" };
  }

  // The global `Math`, unless a name of the program's hides it.
  isMath(this: Mut<this>, e: Ref<Expr>): boolean {
    return e.kind === "ident" && e.name === "Math" && (this.ctx.lookup("Math", undefined) === undefined) && !this.ctx.classes().has("Math") && !this.ctx.byName().has("Math") && !this.ctx.byName().has("const Math") && !this.ctx.enums().has("Math");
  }

  // `Math.abs`, `sign`, `min`, `max`, `imul` and `clz32` keep the numeric type they are given, a
  // literal taking the type of the numbers beside it as with an operator; the rest take and give
  // `f64`.
  /** @throws {CompileError} */
  mathCall(this: Mut<this>, e: Ref<Call>, name: string): { type: Type; what: string } {
    const what = `'Math.${name}'`;
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `${what} takes no type argument`, e.start, e.end);
    if (name === "random") {
      if (e.args.length > 0) throw new CompileError("E0504", "'Math.random' takes no arguments", e.start, e.end);
      this.ctx.tables().clocks.setId(e.id, "Math.random");
      return { type: "f64", what };
    }
    const arity = MATH_FLOAT[name];
    if (arity !== undefined) {
      if (e.args.length !== arity) throw new CompileError("E0504", `${what} takes ${arity === 1 ? "one number" : "two numbers"}`, e.start, e.end);
      for (const a of e.args) {
        const read = this.ctx.read(a);
        const t = brandBase(this.typing(), read);
        if (t === "f64" || this.ctx.adapt(a, "f64")) continue;
        throw new CompileError("E0111", isNumeric(t) ? `${what} takes a '${this.typing().show("f64")}', an f64, not '${this.typing().show(t)}'; convert it with 'as', as in 'n as f64'` : `${what} takes a number, not '${this.typing().show(t)}'`, a.start, a.end);
      }
      this.ctx.tables().maths.addId(e.id);
      return { type: "f64", what };
    }
    if (!["abs", "sign", "min", "max", "imul", "clz32"].includes(name)) throw new CompileError("E0801", `'Math' has no '${name}' in Fish yet`, e.start, e.end);
    const many = name === "min" || name === "max";
    const count: usize = name === "imul" ? 2 : 1;
    if (many ? e.args.length === 0 : e.args.length !== count) throw new CompileError("E0504", many ? `${what} takes one or more numbers` : `${what} takes ${count === 2 ? "two numbers" : "one number"}`, e.start, e.end);
    let given: Type[] = [];
    for (const a of e.args) {
      const read = this.ctx.read(a);
      given.push(brandBase(this.typing(), read));
    }
    for (let i: usize = 0; i < given.length; i++) {
      if (!isNumeric(given[i]!)) throw new CompileError("E0504", `${what} takes numbers, not '${this.typing().show(given[i]!)}'`, e.args[i]!.start, e.args[i]!.end);
    }
    let to: Type = "i64";
    let chosen = false;
    for (let i: usize = 0; i < e.args.length; i++) {
      if (!this.ctx.literalOnly(e.args[i]!, true)) {
        to = given[i]!;
        chosen = true;
        break;
      }
    }
    if (!chosen) for (const g of given) if (isFloat(g)) to = "f64";
    for (let i: usize = 0; i < e.args.length; i++) {
      if (given[i] !== to && !this.ctx.adapt(e.args[i]!, to)) throw new CompileError("E0111", `${what} takes numbers of one type, but got '${this.typing().show(to)}' and '${this.typing().show(given[i]!)}'; convert one with 'as'`, e.args[i]!.start, e.args[i]!.end);
    }
    this.ctx.tables().maths.addId(e.id);
    return { type: to, what };
  }

  // A typed array's byte length, byte offset, element size and buffer. It owns its elements from
  // the start of its own buffer, so its offset is 0 and its buffer is a copy of its bytes.
  /** @throws {CompileError} */
  typedMember(this: Mut<this>, e: Ref<Extract<Expr, { kind: "member" }>>, name: TypedName): Type {
    const at = { start: e.start, end: e.end };
    const size = typedSize(name);
    if (this.receivers().linked(e)) throw unsupported("optional chains reading a typed array's properties", e);
    this.ctx.exprsState.once.add(e.object.id);
    let to: Expr;
    if (e.name === "BYTES_PER_ELEMENT") to = this.coercion().intAt(BigInt(size), at);
    else if (e.name === "byteOffset") {
      const id = nextId(this.ctx.tables().ids);
      const zero = this.coercion().intAt(0n, at);
      const usize: TypeNode = { id: nextId(this.ctx.tables().ids), kind: "ref", name: "usize", args: [], ...at };
      to = { id, kind: "as", expr: zero, type: usize, ...at };
    } else if (e.name === "buffer") {
      const typed = this.ctx.tables().typing.typedArray(name);
      const element = this.typing().rec(typed).element;
      const helper = `array typed buffer ${typedElement(this.typing(), element)}`;
      const bytes = this.coercion().intAt(BigInt(size), at);
      to = this.builtins().typedCall(helper, [cloneExpr(e.object), bytes], at);
    } else {
      const length: Expr = { id: nextId(this.ctx.tables().ids), kind: "member", object: cloneExpr(e.object), name: "length", optional: false, ...at };
      if (size === 1) to = length;
      else {
        const id = nextId(this.ctx.tables().ids);
        to = { id, kind: "binary", op: "*", left: length, right: this.coercion().intAt(BigInt(size), at), ...at };
      }
    }
    const made = this.expecting().become(e, to);
    return this.ctx.typeOf(made);
  }

  // `Uint8Array.from(xs, f?)` and `Uint8Array.of(...)`: a typed array of the elements given, or of
  // what f makes of each; `Uint8Array.BYTES_PER_ELEMENT` is its element's size.
  /** @throws {CompileError} */
  typedStatic(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, name: TypedName): { type: Type; what: string } {
    const typed = this.ctx.tables().typing.typedArray(name);
    const at = { start: e.start, end: e.end };
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `'${name}.${callee.name}' takes no type arguments`, e.start, e.end);
    // `Uint8Array.fromBase64(s, options?)` and `Uint8Array.fromHex(s)`, as `u8`'s are, giving a
    // Uint8Array.
    if (name === "Uint8Array" && BYTE_DECODERS[callee.name] !== undefined) {
      const most: usize = callee.name === "fromBase64" ? 2 : 1;
      if (e.args.length < 1 || e.args.length > most) throw new CompileError("E0504", most === 1 ? "'Uint8Array.fromHex' takes one string of hex digits" : "'Uint8Array.fromBase64' takes a string and an optional options object, as in '{ alphabet: \"base64url\" }'", e.start, e.end);
      this.builtins().refuseSpread(e.args);
      let args: Expr[] = [];
      for (const a of e.args) args.push(cloneExpr(a));
      const call = this.builtins().typedCall(BYTE_DECODERS[callee.name]!, args, at);
      return { type: this.coercion().typedAs(e, call, typed), what: `'Uint8Array.${callee.name}'` };
    }
    if (name === "ArrayBuffer" || (callee.name !== "from" && callee.name !== "of")) throw new CompileError("E0502", `'${name}' has no static '${callee.name}'${name === "ArrayBuffer" ? "" : `; make one with 'new ${name}(...)', '${name}.from(xs)' or '${name}.of(...)'`}`, callee.start, callee.end);
    this.builtins().refuseSpread(e.args);
    if (callee.name === "of") {
      let elements: Elements = [];
      for (const a of e.args) elements.push(cloneExpr(a));
      const made: Expr = { id: nextId(this.ctx.tables().ids), kind: "array", elements, ...at };
      return { type: this.coercion().typedAs(e, made, typed), what: `'${name}.of'` };
    }
    if (e.args.length < 1 || e.args.length > 2) throw new CompileError("E0504", `'${name}.from' takes the array to copy, and an optional function mapping each value`, e.start, e.end);
    if (e.args.length > 1) {
      const mapped: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "member", object: cloneExpr(e.args[0]!), name: "map", optional: false, ...at }, args: [cloneExpr(e.args[1]!)], typeArgs: [], optional: false, ...at };
      return { type: this.coercion().typedAs(e, mapped, typed, true), what: `'${name}.from'` };
    }
    const made: Expr = { id: nextId(this.ctx.tables().ids), kind: "new", callee: { id: nextId(this.ctx.tables().ids), kind: "ident", name, ...at }, args: [cloneExpr(e.args[0]!)], typeArgs: [], ...at };
    return { type: this.coercion().typedAs(e, made, typed), what: `'${name}.from'` };
  }

  // Node's Buffer statics, through std's Buffer helpers: `from` text in an encoding or bytes to
  // copy, `alloc` zeros or a fill, `concat`, `byteLength` of text in UTF-8, and `compare`.
  /** @throws {CompileError} */
  bufferStatic(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    const typed = this.ctx.tables().typing.typedArray("Buffer");
    const at = { start: e.start, end: e.end };
    const what = `'Buffer.${callee.name}'`;
    const args: Ref<Expr[]> = e.args;
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `${what} takes no type arguments`, e.start, e.end);
    this.builtins().refuseSpread(args);
    if (callee.name === "from") {
      bufferArity(e, 1, 2, "'Buffer.from' takes a string and an optional encoding, or the bytes to copy");
      const source: Ref<Expr> = args[0]!;
      const t = this.ctx.value(source);
      this.ctx.exprsState.once.add(source.id);
      const held = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
      if (stringLike(this.ctx.tables().typing, held)) {
        const encoding = this.bufferEncoding(args.length > 1 ? args[1]! : undefined, at);
        const call = this.builtins().typedCall("array buffer from", [cloneExpr(source), encoding], at);
        return { type: this.coercion().typedAs(e, call, typed), what };
      }
      if (args.length > 1) throw new CompileError("E0504", "'Buffer.from' takes an encoding only with a string; bytes are copied as they are", args[1]!.start, args[1]!.end);
      const made: Expr = { id: nextId(this.ctx.tables().ids), kind: "new", callee: { id: nextId(this.ctx.tables().ids), kind: "ident", name: "Buffer", ...at }, args: [cloneExpr(source)], typeArgs: [], ...at };
      return { type: this.coercion().typedAs(e, made, typed), what };
    }
    if (callee.name === "alloc" || callee.name === "allocUnsafe") {
      bufferArity(e, 1, 2, `${what} takes a size and an optional number to fill it with`);
      const fill = args.length > 1 ? this.builtins().arrayLength(args[1]!, false) : this.coercion().intAt(0n, at);
      const size = this.builtins().arrayLength(args[0]!, true);
      const call = this.builtins().typedCall("array buffer alloc", [size, fill], at);
      return { type: this.coercion().typedAs(e, call, typed), what };
    }
    if (callee.name === "concat") {
      bufferArity(e, 1, 2, "'Buffer.concat' takes an array of Buffers and an optional total length");
      const total = args.length > 1 ? this.builtins().arrayLength(args[1]!, false) : this.coercion().intAt(-1n, at);
      const call = this.builtins().typedCall("array buffer concat", [cloneExpr(args[0]!), total], at);
      return { type: this.coercion().typedAs(e, call, typed), what };
    }
    let call: Expr;
    if (callee.name === "byteLength") {
      bufferArity(e, 1, 2, "'Buffer.byteLength' takes a string, and an optional encoding");
      const source: Ref<Expr> = args[0]!;
      const t = this.ctx.value(source);
      this.ctx.exprsState.once.add(source.id);
      const held = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
      const encoding: Ref<Expr> | undefined = args.length > 1 ? args[1]! : undefined;
      if (encoding !== undefined && !(encoding.kind === "string" && (encoding.value === "utf8" || encoding.value === "utf-8"))) throw new CompileError("E0504", "'Buffer.byteLength' counts UTF-8 here; leave the encoding out, or take the length of 'Buffer.from(s, encoding)'", encoding.start, encoding.end);
      call = isArray(this.typing(), held) ? { id: nextId(this.ctx.tables().ids), kind: "member", object: cloneExpr(source), name: "length", optional: false, ...at } : this.builtins().typedCall("array buffer byte length", [cloneExpr(source)], at);
    } else if (callee.name === "compare") {
      bufferArity(e, 2, 2, "'Buffer.compare' takes the two Buffers to compare");
      call = this.builtins().typedCall("array buffer compare", [cloneExpr(args[0]!), cloneExpr(args[1]!)], at);
    } else throw new CompileError("E0801", `${what} isn't supported yet; Buffer has ${BUFFER_STATICS.join(", ")}`, callee.start, callee.end);
    const made = this.expecting().become(e, call);
    return this.receivers().callMade(made);
  }

  // A Buffer's own methods, through std's Buffer helpers, which borrow it.
  /** @throws {CompileError} */
  private bufferCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    const at = { start: e.start, end: e.end };
    const args: Ref<Expr[]> = e.args;
    if (this.receivers().linked(callee)) throw unsupported("optional chains calling Buffer methods", callee);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `'${callee.name}' takes no type arguments`, e.start, e.end);
    this.builtins().refuseSpread(args);
    const object = cloneExpr(callee.object);
    let call: Expr;
    const read = BUFFER_WIDTHS.get(callee.name);
    if (read !== undefined) {
      if (args.length > 1) throw new CompileError("E0504", `'${callee.name}' takes an optional offset`, e.start, e.end);
      const offset = args.length > 0 ? this.builtins().arrayLength(args[0]!, false) : this.coercion().intAt(0n, at);
      const little: Expr = { id: nextId(this.ctx.tables().ids), kind: "bool", value: callee.name.endsWith("LE"), ...at };
      call = this.builtins().typedCall(`array buffer read ${read}`, [object, offset, little], at);
    } else if (BUFFER_WRITE_WIDTHS.get(callee.name) !== undefined) {
      const width = BUFFER_WRITE_WIDTHS.get(callee.name)!;
      if (args.length < 1 || args.length > 2) throw new CompileError("E0504", `'${callee.name}' takes the value to write and an optional offset`, e.start, e.end);
      const offset = args.length > 1 ? this.builtins().arrayLength(args[1]!, false) : this.coercion().intAt(0n, at);
      const little: Expr = { id: nextId(this.ctx.tables().ids), kind: "bool", value: callee.name.endsWith("LE"), ...at };
      // A 64-bit write takes a bigint as Node's does; the others any number, made the helper's.
      const value = width === "u64" || width === "i64" ? cloneExpr(args[0]!) : this.numberAs(args[0]!, width === "f32" || width === "f64" ? "f64" : "i64");
      call = this.builtins().typedCall(`array buffer write ${width}`, [object, value, offset, little], at);
    } else if (callee.name === "write") {
      call = this.bufferWrite(e, object, at);
    } else if (callee.name === "copy") {
      if (args.length < 1 || args.length > 4) throw new CompileError("E0504", "'copy' takes the Buffer to copy into, and an optional target start, source start and source end", e.start, e.end);
      const targetStart = args.length > 1 ? this.builtins().arrayLength(args[1]!, false) : this.coercion().intAt(0n, at);
      const sourceStart = args.length > 2 ? this.builtins().arrayLength(args[2]!, false) : this.coercion().intAt(0n, at);
      const sourceEnd = args.length > 3 ? this.builtins().arrayLength(args[3]!, false) : this.coercion().intAt(9223372036854775807n, at);
      call = this.builtins().typedCall("array buffer copy", [object, cloneExpr(args[0]!), targetStart, sourceStart, sourceEnd], at);
    } else if (callee.name === "swap16" || callee.name === "swap32" || callee.name === "swap64") {
      if (args.length > 0) throw new CompileError("E0504", `'${callee.name}' takes no arguments`, e.start, e.end);
      call = this.builtins().typedCall(`array buffer ${callee.name}`, [object], at);
    } else if (callee.name === "indexOf" || callee.name === "includes") {
      if (args.length > 2) throw new CompileError("E0504", `'${callee.name}' takes the text to find and an optional offset`, e.start, e.end);
      const from = args.length > 1 ? this.builtins().arrayLength(args[1]!, false) : this.coercion().intAt(0n, at);
      call = this.builtins().typedCall(`array buffer ${callee.name === "indexOf" ? "index of" : "includes"}`, [object, cloneExpr(args[0]!), from], at);
    } else if (callee.name === "toString") {
      if (args.length > 3) throw new CompileError("E0504", "'toString' takes an optional encoding, start and end", e.start, e.end);
      const start = args.length > 1 ? this.builtins().arrayLength(args[1]!, false) : this.coercion().intAt(0n, at);
      const end = args.length > 2 ? this.builtins().arrayLength(args[2]!, false) : this.coercion().intAt(9223372036854775807n, at);
      const encoding = this.bufferEncoding(args.length > 0 ? args[0]! : undefined, at);
      call = this.builtins().typedCall("array buffer text", [object, encoding, start, end], at);
    } else {
      if (args.length !== 1) throw new CompileError("E0504", `'${callee.name}' takes the Buffer to compare with`, e.start, e.end);
      call = this.builtins().typedCall(callee.name === "equals" ? "array buffer equals" : "array buffer compare", [object, cloneExpr(args[0]!)], at);
    }
    const made = this.expecting().become(e, call);
    return this.receivers().callMade(made);
  }

  // A number given to std as an 'i64' or an 'f64', which every sized number converts to.
  private numberAs(this: Mut<this>, a: Ref<Expr>, to: "i64" | "f64"): Expr {
    const type: TypeNode = { id: nextId(this.ctx.tables().ids), kind: "ref", name: to, args: [], start: a.start, end: a.end };
    const made: Expr = { id: nextId(this.ctx.tables().ids), kind: "as", expr: cloneExpr(a), type, start: a.start, end: a.end };
    this.ctx.tables().numericAs.addId(made.id);
    return made;
  }

  // `buf.write(s, offset?, length?, encoding?)`, the encoding also taken second or third as Node
  // takes it, told apart by being a string.
  /** @throws {CompileError} */
  private bufferWrite(this: Mut<this>, e: Ref<Call>, object: Expr, at: Ref<Span>): Expr {
    const args: Ref<Expr[]> = e.args;
    const usage = "'write' takes a string, then an optional offset, length and encoding";
    if (args.length < 1 || args.length > 4) throw new CompileError("E0504", usage, e.start, e.end);
    let numbers: Expr[] = [];
    let encodingAt: usize = 0;
    for (let i: usize = 1; i < args.length; i++) {
      const t = this.ctx.value(args[i]!);
      this.ctx.exprsState.once.add(args[i]!.id);
      const held = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
      if (stringLike(this.ctx.tables().typing, held) || i === 3) {
        if (i + 1 !== args.length) throw new CompileError("E0504", usage, args[i]!.start, args[i]!.end);
        encodingAt = i;
      } else numbers.push(this.builtins().arrayLength(args[i]!, false));
    }
    const offset = numbers.length > 0 ? cloneExpr(numbers[0]!) : this.coercion().intAt(0n, at);
    const length = numbers.length > 1 ? cloneExpr(numbers[1]!) : this.coercion().intAt(-1n, at);
    const encoding = this.bufferEncoding(encodingAt > 0 ? args[encodingAt]! : undefined, at);
    return this.builtins().typedCall("array buffer write text", [object, cloneExpr(args[0]!), offset, length, encoding], at);
  }

  // Whether a Buffer's `indexOf` or `includes` looks for text, as Node's do, rather than a byte.
  /** @throws {CompileError} */
  private bufferSearch(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): boolean {
    if ((callee.name !== "indexOf" && callee.name !== "includes") || e.args.length === 0 || e.args[0]!.kind === "spread") return false;
    const t = this.ctx.value(e.args[0]!);
    this.ctx.exprsState.once.add(e.args[0]!.id);
    const held = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
    return stringLike(this.ctx.tables().typing, held);
  }

  // A Buffer method's encoding, utf8 when left out; a literal one Buffer lacks is refused here,
  // and any other is checked against BufferEncoding.
  /** @throws {CompileError} */
  private bufferEncoding(this: Mut<this>, given: Ref<Expr> | undefined, at: Ref<Span>): Expr {
    if (given === undefined) return { id: nextId(this.ctx.tables().ids), kind: "string", value: "utf8", start: at.start, end: at.end };
    if (given.kind === "string" && !BUFFER_ENCODINGS.includes(given.value)) throw new CompileError("E0504", `Buffer has no encoding '${given.value}' here; use one of ${BUFFER_ENCODINGS.map((n) => `'${n}'`).join(", ")}`, given.start, given.end);
    return cloneExpr(given);
  }
}

// A spread where a tuple's element of its own is expected: only a tuple of known length named by
// a variable spreads there, its elements read one by one.
function fixedSpread(x: Ref<Expr>): CompileError {
  return new CompileError("E0117", "a tuple literal's elements before its rest are known while compiling, so a spread there reads a tuple of known length from a variable, as in 'const t = pair(); [...t, x]'", x.start, x.end);
}
