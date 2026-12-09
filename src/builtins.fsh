import { collection } from "./typefns.fsh";
import { CompileError } from "./diag.fsh";
import { didYouMean } from "./suggest.fsh";
import type { Expr, ObjectProp, Param, Span } from "./parser.fsh";
import { made } from "./match.fsh";
import { channel, fields, counted, interior } from "./resolve.fsh";
import { EMBEDDED, MAP_METHODS, SET_METHODS, SET_OPERATIONS, type InteriorRecord, isFloat, isInteger, isNumeric, redundantBang, range, type HandleType, type BlockType, type InteriorType, type Typing } from "./typing.fsh";
import type { ArrayType, FixedType, MapType, PointerType, ClassType, ClosureType, Field, ObjectType, Type } from "./typing.fsh";
import { unsupported } from "./unsupported.fsh";
import { STD_BASE } from "./std.fsh";
import { comparable, objectsMeet } from "./unions.fsh";
import { nextId } from "./nodes.fsh";
import { cloneExpr, cloneTypeNode, idOfExpr, withIdExpr } from "./rebuild.fsh";
import { type Call, type Context, type Elements, isFixed, MAP_ARGUMENTS, ONABORT, MAP_CHANGES, UDP_OPTIONS, blockArity, callNode, isArray, isRefType, joinable, kindOf, lentType, namedPlace, newNode, notIterable, recOf, renumbered, spanned, stringLike, withArgs, TCP_OPTIONS, ATOMIC_UPDATES } from "./context.fsh";
import { Expecting } from "./expecting.fsh";
import { Receivers } from "./receivers.fsh";
import { Interop } from "./interop.fsh";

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

  typedCall(this: Mut<this>, name: string, args: Expr[], at: Ref<Span>): Expr {
    return { id: nextId(this.ctx.tables().ids), kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "ident", name, start: at.start, end: at.end }, args, typeArgs: [], optional: false, start: at.start, end: at.end };
  }

  /** @throws {CompileError} */
  arrayStatic(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    const at = { start: callee.start, end: callee.end };
    if (callee.name === "of") {
      if (e.typeArgs.length > 1) throw new CompileError("E0106", "'Array.of' takes one type argument, its element type", e.start, e.end);
      if (e.typeArgs.length > 0) this.ctx.tables().ofElements.setId(e.id, cloneTypeNode(e.typeArgs[0]!));
      let elements: Elements = [];
      for (const a of e.args) elements.push(cloneExpr(a));
      const tables = this.ctx.tables();
      const literal = tables.rewrites.replace(e, { id: 0, kind: "array", elements, start: e.start, end: e.end });
      return { type: this.ctx.value(literal), what: "'Array.of'" };
    }
    // `Array.isArray(v)`: whether v holds an array, which narrows a union to its array members.
    if (callee.name === "isArray") {
      if (e.typeArgs.length > 0 || e.args.length !== 1) throw new CompileError("E0504", "'Array.isArray' takes the value to test", e.start, e.end);
      this.ctx.read(e.args[0]!);
      this.ctx.tables().kindTests.setId(e.id, "Array");
      return { type: "boolean", what: "'Array.isArray'" };
    }
    if (callee.name !== "from") throw new CompileError("E0502", `'Array' has no '${callee.name}'; arrays are made with 'Array.of', 'Array.from' or 'new Array(n).fill(x)'`, callee.start, callee.end);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", "'Array.from' takes no type argument; its element type is what the source holds, or what the map function gives", e.start, e.end);
    if (e.args.length < 1 || e.args.length > 2) throw new CompileError("E0504", "'Array.from' takes what to make the array from, and an optional function mapping each value", e.start, e.end);
    const source: Ref<Expr> = e.args[0]!;
    const mapping = e.args.length > 1;
    let length: Expr | undefined = undefined;
    if (source.kind === "object" && source.props.length === 1) {
      const prop: Ref<ObjectProp> = source.props[0]!;
      if (prop.kind === "property" && prop.key === "length") length = this.arrayLength(prop.value, false);
      else if (prop.kind === "shorthand" && prop.name === "length" && prop.default === undefined) {
        const named: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: "length", start: prop.start, end: prop.end };
        length = this.arrayLength(named, false);
      }
    }
    let made: Expr;
    if (length !== undefined) {
      if (!mapping) throw new CompileError("E0504", "'Array.from({ length: n })' alone would hold n undefined values, which Fish has no way to make; give it a function, as in 'Array.from({ length: n }, (_, i) => i)'", e.start, e.end);
      made = this.typedCall("array range", [length], at);
    } else {
      const t = this.ctx.value(source);
      const held = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
      if (isFixed(this.typing(), held)) return this.fromFixed(e, held as FixedType, mapping);
      const inner = this.ctx.embeddedIterated(source, held);
      if (inner !== undefined) {
        const id = nextId(this.ctx.tables().ids);
        const calleeId = nextId(this.ctx.tables().ids);
        const listing = this.receivers().embeddedOf(held)!.embedded === "Set" ? "values" : "entries";
        const listed: Expr = { id, kind: "call", callee: { id: calleeId, kind: "member", object: inner, name: listing, optional: false, ...at }, args: [], typeArgs: [], optional: false, ...at };
        let args: Expr[] = [listed];
        for (let i: usize = 1; i < e.args.length; i++) args.push(cloneExpr(e.args[i]!));
        const replaced = this.ctx.tables().rewrites.replace(e, { ...e, args });
        return this.receivers().callMade(replaced);
      }
      if (this.typing().iterableElement(held) !== undefined) made = this.typedCall(isRefType(this.typing(), t) ? "array from iterable ref" : "array from iterable", [cloneExpr(source)], at);
      else if (isArray(this.typing(), held)) made = mapping ? cloneExpr(source) : { id: nextId(this.ctx.tables().ids), kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "member", object: cloneExpr(source), name: "slice", optional: false, ...at }, args: [], typeArgs: [], optional: false, ...at };
      else if (stringLike(this.ctx.tables().typing, held)) made = this.typedCall("array chars", [cloneExpr(source)], at);
      else if (this.typing().yieldsOf(held) !== undefined) made = this.typedCall("array collect", [cloneExpr(source)], at);
      // Asked twice, as the ids each asking makes are kept in step with the code before.
      else if (this.ctx.iteratorCall(source, held) !== undefined) {
        const iterated = this.ctx.iteratorCall(source, held)!;
        made = this.typedCall("array collect", [iterated], at);
      } else throw new CompileError("E0119", `'Array.from' makes an array from an array, a string, a generator, an iterable class or '{ length: n }', not '${this.typing().show(t)}'`, source.start, source.end);
    }
    if (mapping) {
      const id = nextId(this.ctx.tables().ids);
      const calleeId = nextId(this.ctx.tables().ids);
      const object = made;
      made = { id, kind: "call", callee: { id: calleeId, kind: "member", object, name: "map", optional: false, ...at }, args: [cloneExpr(e.args[1]!)], typeArgs: [], optional: false, ...at };
    }
    const madeId = idOfExpr(made);
    const replaced = this.ctx.tables().rewrites.replace(e, withIdExpr(made, madeId, 0, [e.start, e.end]));
    return this.receivers().callMade(replaced);
  }

  // `Array.from(fixed)` clones a fixed array's elements onto a new array; with a function, it is
  // that array mapped.
  /** @throws {CompileError} */
  fromFixed(this: Mut<this>, e: Ref<Call>, fixed: FixedType, mapping: boolean): { type: Type; what: string } {
    const element = this.typing().rec(fixed).element;
    if (!mapping) {
      this.receivers().clonable(element, { start: e.start, end: e.end }, "Array.from");
      this.ctx.tables().fixedArrays.addId(e.id);
      const array = this.ctx.tables().typing.arrayType(element);
      this.ctx.types().set(e, array);
      return { type: array, what: "'Array.from'" };
    }
    const arrayName: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: "Array", start: e.start, end: e.end };
    const fromCallee: Expr = { id: nextId(this.ctx.tables().ids), kind: "member", object: arrayName, name: "from", optional: false, start: e.start, end: e.end };
    const from: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: fromCallee, args: [cloneExpr(e.args[0]!)], typeArgs: [], optional: false, start: e.start, end: e.end };
    const mapCallee: Expr = { id: nextId(this.ctx.tables().ids), kind: "member", object: from, name: "map", optional: false, start: e.start, end: e.end };
    const made = this.ctx.tables().rewrites.replace(e, { id: 0, kind: "call", callee: mapCallee, args: [cloneExpr(e.args[1]!)], typeArgs: [], optional: false, start: e.start, end: e.end });
    return this.receivers().callMade(made);
  }

  // `Object.keys(o)`, `Object.values(o)` and `Object.entries(o)`: o's fields are known while
  // compiling, so each becomes an array literal reading them, the values cloned. A dictionary's
  // become calls of its Map's own, which give its entries in the order they were made.
  /** @throws {CompileError} */
  objectStatic(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    const name = callee.name;
    if (name === "groupBy") return this.groupBy(e, callee, "Object");
    if (name !== "keys" && name !== "values" && name !== "entries" && name !== "fromEntries" && name !== "is" && name !== "hasOwn") throw new CompileError("E0502", `'Object' has no '${name}' yet; it has 'keys', 'values', 'entries', 'fromEntries', 'is', 'hasOwn' and 'groupBy'`, callee.start, callee.end);
    if (callee.optional || e.optional) throw new CompileError("E0505", `'Object' is always there, so 'Object.${name}' is called without '?.'`, e.start, e.end);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `'Object.${name}' takes no type arguments`, e.start, e.end);
    if (name === "is") return this.objectIs(e);
    if (name === "hasOwn") return this.objectHasOwn(e);
    if (name === "fromEntries") return this.fromEntries(e);
    if (e.args.length !== 1 || e.args[0]!.kind === "spread") throw new CompileError("E0504", `'Object.${name}' takes the object to read`, e.start, e.end);
    const listed = this.enumListed(e, name, e.args[0]!);
    if (listed !== undefined) return listed;
    return this.objectStaticOf(e, name, e.args[0]!);
  }

  // `Object.fromEntries(pairs)`: an object literal when every key is a string written in place
  // and none is written twice, otherwise, or where a dictionary is expected, the dictionary the
  // pairs make, a repeated key keeping its first place and last value.
  /** @throws {CompileError} */
  private fromEntries(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    const what = "'Object.fromEntries'";
    const shape = `${what} takes an array of key and value pairs or a Map, as in 'Object.fromEntries([["a", 1]])'`;
    if (e.args.length !== 1 || e.args[0]!.kind === "spread") throw new CompileError("E0504", shape, e.start, e.end);
    const pairs: Ref<Expr> = e.args[0]!;
    const at = { start: e.start, end: e.end };
    let wanted = this.expecting().dictOf(this.ctx.exprsState.wanted.get(e) ?? "null");
    if (wanted === undefined) {
      const props = this.knownEntries(pairs);
      if (props !== undefined) {
        const object = this.ctx.tables().rewrites.replace(e, { id: 0, kind: "object", props, ...at });
        return { type: this.ctx.value(object), what };
      }
    }
    // The pairs are read once on their own to learn their types, as `new Map(pairs)` would.
    const probe = this.spannedCopy(pairs);
    if (probe.kind === "array") for (const x of probe.elements) if (x !== undefined && x.kind === "array" && x.elements.length === 2) this.ctx.tables().pairs.addId(x.id);
    const t = this.ctx.value(probe);
    const held = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
    const isMap = kindOf(this.typing(), held) === "map" && this.typing().rec(held as MapType).set !== true && this.typing().rec(held as MapType).dict === undefined;
    let pair: Type[] | undefined = undefined;
    if (isMap) pair = [this.typing().rec(held as MapType).key, this.typing().rec(held as MapType).value];
    else if (isArray(this.typing(), held)) {
      const element = this.ctx.tables().typing.lower(this.typing().rec(held as ArrayType).element);
      if (this.typing().isTuple(element)) {
        const r = this.typing().rec(element as ObjectType);
        if (r.fields.length === 2 && r.rest === undefined && r.required === undefined) pair = this.typing().elementsOf(element as ObjectType);
      }
    }
    if (pair === undefined) throw new CompileError("E0504", `${shape}, not '${this.typing().show(t)}'`, pairs.start, pairs.end);
    if (this.typing().widenLet(pair[0]!) !== "string") throw new CompileError("E0504", `${what} makes an object, whose keys are strings, not '${this.typing().show(pair[0]!)}'; make each key one with 'String(k)'`, pairs.start, pairs.end);
    if (wanted === undefined) wanted = this.ctx.tables().typing.mapType("string", this.typing().widenLet(pair[1]!), false, true);
    let source: Expr = cloneExpr(pairs);
    if (isMap) {
      const entries: Expr = { id: nextId(this.ctx.tables().ids), kind: "member", object: source, name: "entries", optional: false, ...at };
      source = this.callOf(entries, [], at);
    }
    const mapName: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: "Map", ...at };
    const map = this.ctx.tables().rewrites.replace(e, { id: 0, kind: "new", callee: mapName, args: [source], typeArgs: [], ...at });
    this.ctx.exprsState.wanted.setId(map.id, wanted);
    return { type: this.ctx.value(map), what };
  }

  // An object literal's properties for pairs written in place with string keys, none twice.
  private knownEntries(this: Mut<this>, pairs: Ref<Expr>): ObjectProp[] | undefined {
    if (pairs.kind !== "array") return undefined;
    let seen = new Set<string>();
    let props: ObjectProp[] = [];
    for (const x of pairs.elements) {
      if (x === undefined || x.kind !== "array" || x.elements.length !== 2) return undefined;
      const key: Ref<Expr | undefined> = x.elements[0];
      const value: Ref<Expr | undefined> = x.elements[1];
      if (key === undefined || value === undefined || key.kind !== "string" || value.kind === "spread" || seen.has(key.value)) return undefined;
      seen.add(key.value);
      props.push({ id: nextId(this.ctx.tables().ids), kind: "property", key: key.value, value: cloneExpr(value), start: x.start, end: x.end });
    }
    return props;
  }

  // `Object.keys(E)` and `Object.values(E)` over a C-like enum: its members' names, or its
  // members, in the order declared, known while compiling. Each member is listed once: the
  // entries TypeScript adds for a numeric enum's reverse mapping, its values as keys, are left out.
  /** @throws {CompileError} */
  private enumListed(this: Mut<this>, e: Ref<Call>, name: string, o: Ref<Expr>): { type: Type; what: string } | undefined {
    if (o.kind !== "ident" || this.ctx.lookup(o.name, undefined) !== undefined) return undefined;
    const info = this.ctx.enums().get(o.name);
    if (info === undefined || info.data !== undefined) return undefined;
    if (name !== "keys" && name !== "values") throw new CompileError("E0502", `'Object.${name}' doesn't read an enum; 'Object.keys' gives its members' names and 'Object.values' its members`, e.start, e.end);
    // An enum with computed members is settled first, so its members are all known.
    const members = this.ctx.enumMemberNames(o.name);
    const enumType = this.ctx.enums().get(o.name)!.type;
    const at = { start: e.start, end: e.end };
    let elements: Elements = [];
    for (const member of members) {
      if (name === "keys") elements.push({ id: nextId(this.ctx.tables().ids), kind: "string", value: member, ...at });
      else elements.push({ id: nextId(this.ctx.tables().ids), kind: "member", object: { id: nextId(this.ctx.tables().ids), kind: "ident", name: o.name, start: o.start, end: o.end }, name: member, optional: false, ...at });
    }
    const array = this.ctx.tables().rewrites.replace(e, { id: 0, kind: "array", elements, ...at });
    const listing = this.ctx.tables().typing.arrayType(name === "keys" ? "string" : enumType);
    this.ctx.expect(array, listing);
    return { type: this.ctx.value(array), what: `'Object.${name}'` };
  }

  // `Map.groupBy(xs, f)` and `Object.groupBy(xs, f)`: a call of the prelude's helper, which
  // borrows the array. What the helper can't do with the key is said at the call.
  /** @throws {CompileError} */
  groupBy(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, owner: "Map" | "Object"): { type: Type; what: string } {
    const what = `'${owner}.groupBy'`;
    if (callee.optional || e.optional) throw new CompileError("E0505", `'${owner}' is always there, so ${what} is called without '?.'`, e.start, e.end);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `${what} takes no type arguments`, e.start, e.end);
    if (e.args.length !== 2) throw new CompileError("E0504", `${what} takes an array and a function giving each element's key`, e.start, e.end);
    this.refuseSpread(e.args);
    const items: Ref<Expr> = e.args[0]!;
    const t = this.ctx.value(items);
    const held = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
    if (!isArray(this.typing(), held)) throw new CompileError("E0119", `${what} groups an array's elements, not '${this.typing().show(t)}'; make an array first, as with 'Array.from'`, items.start, items.end);
    this.ctx.exprsState.once.add(items.id);
    const tables = this.ctx.tables();
    const named: Expr = { id: nextId(tables.ids), kind: "ident", name: owner === "Map" ? "collection group by" : "collection group by object", start: callee.start, end: callee.end };
    const made = tables.rewrites.replace(e, { ...callNode(e), callee: named, args: [cloneExpr(items), cloneExpr(e.args[1]!)] });
    try {
      return this.receivers().callMade(made);
    } catch (err) {
      if (err instanceof CompileError && err.start >= STD_BASE) throw new CompileError(err.code, `${what} can't group by this key: ${err.message}`, e.args[1]!.start, e.args[1]!.end);
      throw err;
    }
  }

  // `BigInt.asIntN(bits, n)` and `BigInt.asUintN(bits, n)`: n wrapped to a signed or unsigned
  // integer of that many bits, still a bigint.
  /** @throws {CompileError} */
  bigWrap(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    const what = `'BigInt.${callee.name}'`;
    if (callee.optional || e.optional) throw new CompileError("E0505", `'BigInt' is always there, so ${what} is called without '?.'`, e.start, e.end);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `${what} takes no type arguments`, e.start, e.end);
    if (e.args.length !== 2) throw new CompileError("E0504", `${what} takes a bit count and a bigint`, e.start, e.end);
    this.refuseSpread(e.args);
    const bits = this.ctx.value(e.args[0]!);
    if (bits !== "i64" && !this.ctx.adapt(e.args[0]!, "i64")) throw new CompileError("E0504", `a bit count is an 'i64', not '${this.typing().show(bits)}'`, e.args[0]!.start, e.args[0]!.end);
    const n = this.ctx.operand(e.args[1]!);
    if (n !== "bigint") throw new CompileError("E0504", `${what} wraps a bigint, not '${this.typing().show(n)}'${isInteger(n) ? "; make one with 'BigInt(x)'" : ""}`, e.args[1]!.start, e.args[1]!.end);
    this.ctx.tables().bigWraps.addId(e.id);
    return { type: "bigint", what };
  }

  // `Object.is(a, b)`: the `===` Fish's values already have, but with floats compared as SameValue
  // does, NaN equal to NaN and -0 apart from 0. JavaScript's compares objects by identity, which
  // Fish values don't have, so they are refused rather than compared by value.
  /** @throws {CompileError} */
  private objectIs(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.args.length !== 2) throw new CompileError("E0504", "'Object.is' takes 2 arguments", e.start, e.end);
    this.refuseSpread(e.args);
    const compared: Expr = { id: 0, kind: "binary", op: "===", left: cloneExpr(e.args[0]!), right: cloneExpr(e.args[1]!), start: e.start, end: e.end };
    const equality = this.ctx.tables().rewrites.replace(e, compared);
    this.ctx.tables().sameValues.addId(equality.id);
    const type = this.ctx.value(equality);
    if (equality.kind === "binary") {
      this.identityless(equality.left);
      this.identityless(equality.right);
    }
    return { type, what: "'Object.is'" };
  }

  // `Object.hasOwn(o, key)` is `key in o`: a dictionary's `has`, or, on an object or a class
  // instance, the key known while compiling, an optional field having it when it holds a value.
  // Unlike `in`, a class's methods and accessors aren't its own.
  /** @throws {CompileError} */
  private objectHasOwn(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    if (e.args.length !== 2) throw new CompileError("E0504", "'Object.hasOwn' takes the object and the key to look for", e.start, e.end);
    this.refuseSpread(e.args);
    const test: Expr = { id: 0, kind: "binary", op: "in", left: cloneExpr(e.args[1]!), right: cloneExpr(e.args[0]!), start: e.start, end: e.end };
    const made = this.ctx.tables().rewrites.replace(e, test);
    this.ctx.tables().ownKeyTests.addId(made.id);
    return { type: this.ctx.value(made), what: "'Object.hasOwn'" };
  }

  /** @throws {CompileError} */
  private identityless(this: Mut<this>, side: Ref<Expr>): void {
    const t = this.ctx.tables().typing.lower(this.ctx.held().types.get(side) ?? "null");
    const kind = kindOf(this.typing(), t);
    if (kind === "object" || kind === "class" || kind === "array" || kind === "fixed" || kind === "recursive" || kind === "variant") {
      throw new CompileError("E0504", `'Object.is' compares by identity, which Fish's values don't have; compare '${this.typing().show(t)}' by value with '==='`, side.start, side.end);
    }
  }

  /** @throws {CompileError} */
  private objectStaticOf(this: Mut<this>, e: Ref<Call>, name: string, o: Ref<Expr>): { type: Type; what: string } {
    const probe = this.spannedCopy(o);
    const probed = this.ctx.value(probe);
    if (this.expecting().dictOf(probed) !== undefined) {
      const call = this.receivers().dictCall(e, o, name, []);
      return this.receivers().callMade(call);
    }
    const which: "keys" | "values" | "entries" = name === "keys" ? "keys" : name === "values" ? "values" : "entries";
    const fields = this.objectRead(which, o).fields;
    const at = { start: e.start, end: e.end };
    let elements: Elements = [];
    for (const f of fields) {
      if (name === "keys") elements.push(this.fieldKey(f, at));
      else if (name === "values") elements.push(this.fieldRead(o, f, at));
      else {
        const id = nextId(this.ctx.tables().ids);
        const key = this.fieldKey(f, at);
        const value = this.fieldRead(o, f, at);
        elements.push({ id, kind: "array", elements: [key, value], ...at });
      }
    }
    const array = this.ctx.tables().rewrites.replace(e, { id: 0, kind: "array", elements, ...at });
    this.ctx.tables().objectReads.setId(array.id, { name: which, object: cloneExpr(o) });
    return { type: this.ctx.value(array), what: `'Object.${name}'` };
  }

  // A copy of `e` with fresh ids, standing where `e` is.
  private spannedCopy(this: Mut<this>, e: Ref<Expr>): Expr {
    const copy = renumbered(cloneExpr(e), this.ctx.tables().ids);
    return spanned(copy, e);
  }

  // A field's name, as `Object.keys` gives it.
  private fieldKey(this: Mut<this>, f: Ref<Field>, at: Ref<Span>): Expr {
    return { id: nextId(this.ctx.tables().ids), kind: "string", value: f.name, start: at.start, end: at.end };
  }

  // A field of o read again, cloned unless it copies, as `Object.values` gives it.
  private fieldRead(this: Mut<this>, o: Ref<Expr>, f: Ref<Field>, at: Ref<Span>): Expr {
    const id = nextId(this.ctx.tables().ids);
    const object = this.spannedCopy(o);
    const member: Expr = { id, kind: "member", object, name: f.name, optional: false, start: at.start, end: at.end };
    if (this.typing().isCopy(f.type)) return member;
    return { id: nextId(this.ctx.tables().ids), kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "member", object: member, name: "clone", optional: false, start: at.start, end: at.end }, args: [], typeArgs: [], optional: false, start: at.start, end: at.end };
  }

  // The fields `Object.keys`, `values` or `entries` reads from o, and the array it gives. An
  // instance gives its public fields, bases' first, in declaration order; an object type has only
  // its sorted order, which printing and JSON use too. Values are typed as the union of the fields'.
  /** @throws {CompileError} */
  objectRead(this: Mut<this>, name: "keys" | "values" | "entries", o: Ref<Expr>): { fields: Field[]; type: ArrayType } {
    // The object is read once per field, so it has to be a place reading it again gives.
    const notPlace = `'Object.${name}' reads a variable or a field; store this value in a 'const' first`;
    if (!namedPlace(o)) throw new CompileError("E0504", notPlace, o.start, o.end);
    const probe = this.spannedCopy(o);
    const read = this.ctx.read(probe);
    const t = this.ctx.tables().typing.unfolded(read);
    if (!this.rooted(probe)) throw new CompileError("E0504", notPlace, o.start, o.end);
    const r = recOf(this.typing(), t);
    if (r?.kind === "map") {
      const which = r.set ? "Set" : "Map";
      throw new CompileError("E0504", `'Object.${name}' reads an object's fields, and a ${which} has none; use the ${which}'s own '${name}()'`, o.start, o.end);
    }
    // A parameter typed with an object type gives that type's fields, as TypeScript types them.
    const shape: Type = r?.kind === "param" && r.bound !== undefined && kindOf(this.typing(), r.bound) === "object" ? r.bound : t;
    const sr = recOf(this.typing(), shape);
    if (sr === undefined || !((sr.kind === "object" && !this.typing().isTuple(shape)) || sr.kind === "class")) throw new CompileError("E0504", `'Object.${name}' reads the fields of an object or a class instance, not '${this.typing().show(t)}'`, o.start, o.end);
    let all: Field[] = [];
    if (sr.kind === "class") all = this.typing().allFields(shape as ClassType);
    else if (sr.kind === "object") for (const f of sr.fields) all.push({ ...f });
    let fields: Field[] = [];
    for (const f of all) if ((f.access ?? "public") === "public") fields.push({ ...f });
    if (name !== "keys" && fields.length === 0) throw new CompileError("E0504", `'${this.typing().show(t)}' has no fields, so 'Object.${name}' would give an array of nothing`, o.start, o.end);
    let widened: Type[] = [];
    for (const f of fields) widened.push(this.typing().widenLet(f.type));
    const held = this.ctx.tables().typing.unionType(widened);
    const element = name === "keys" ? "string" : name === "values" ? held : this.ctx.tables().typing.tupleType(["string", held]);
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
          values.push({ id: nextId(this.ctx.tables().ids), kind: "member", object: this.spannedCopy(object), name: f.name, optional: false, start: a.start, end: a.end });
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
      if (names.indexOf(names[k]!) as usize !== k) continue;
      const value: Ref<Expr> = values[last]!;
      const named: Expr = { id: nextId(this.ctx.tables().ids), kind: "string", value: names[k]!, start: value.start, end: value.end };
      const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: "__htmlAttr", start: value.start, end: value.end };
      const call: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee, typeArgs: [], args: [named, cloneExpr(value)], optional: false, start: value.start, end: value.end };
      calls.push(call);
    }
    let out: Expr = calls.length === 0 ? { id: 0, kind: "string", value: "", start: e.start, end: e.end } : calls.pop()!;
    while (calls.length > 0) {
      const left: Expr = calls.pop()!;
      const right: Expr = out;
      out = { id: nextId(this.ctx.tables().ids), kind: "binary", op: "+", left, right, start: e.start, end: e.end };
    }
    const made = this.ctx.tables().rewrites.replace(e, out);
    return { type: this.ctx.value(made), what: "the element's attributes" };
  }

  // The public fields a spread on an HTML element writes as attributes, each a string, a number, a
  // boolean or null (an optional field holds null when it is left out).
  /** @throws {CompileError} */
  private spreadFields(this: Mut<this>, o: Ref<Expr>): Field[] {
    // The object is read once per field, so it has to be a place reading it again gives.
    const notPlace = "a spread on an HTML element reads a variable or a field; store this value in a 'const' first";
    if (!namedPlace(o)) throw new CompileError("E0504", notPlace, o.start, o.end);
    const probe = this.spannedCopy(o);
    const read = this.ctx.read(probe);
    const t = this.ctx.tables().typing.unfolded(read);
    if (!this.rooted(probe)) throw new CompileError("E0504", notPlace, o.start, o.end);
    const r = recOf(this.typing(), t);
    const shape: Type = r?.kind === "param" && r.bound !== undefined && kindOf(this.typing(), r.bound) === "object" ? r.bound : t;
    const sr = recOf(this.typing(), shape);
    if (sr === undefined || !((sr.kind === "object" && !this.typing().isTuple(shape)) || sr.kind === "class")) throw new CompileError("E0504", `a spread on an HTML element writes the fields of an object or a class instance as attributes, not '${this.typing().show(t)}'`, o.start, o.end);
    let all: Field[] = [];
    if (sr.kind === "class") all = this.typing().allFields(shape as ClassType);
    else if (sr.kind === "object") for (const f of sr.fields) all.push({ ...f });
    const allowed = this.ctx.tables().typing.unionType(["string", "i8", "i16", "i32", "i64", "isize", "u8", "u16", "u32", "u64", "usize", "f32", "f64", "boolean", "null"]);
    let fields: Field[] = [];
    for (const f of all) {
      if ((f.access ?? "public") !== "public") continue;
      if (!this.ctx.tables().typing.fits(f.type, allowed)) throw new CompileError("E0101", `the field '${f.name}' of '${this.typing().show(t)}' is a '${this.typing().show(f.type)}', which an HTML attribute can't be; an attribute is a string, a number, a boolean or null`, o.start, o.end);
      fields.push({ ...f });
    }
    return fields;
  }

  // `n` as the `i64` an array's length is made from, checked to be an i64 or a usize, and with
  // `panics` a negative one ending the program at n.
  arrayLength(this: Mut<this>, n: Ref<Expr>, panics: boolean): Expr {
    const checked: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "ident", name: "fill length", start: n.start, end: n.end }, args: [cloneExpr(n)], typeArgs: [], optional: false, start: n.start, end: n.end };
    if (panics) this.ctx.tables().lengthChecks.addId(checked.id);
    return checked;
  }

  // The element type of a spread, `...x`. An array spreads its elements, cloned unless it was made
  // for the spread; a string, a generator, a Map or a Set is first made into the array
  // `Array.from` would make of it.
  /** @throws {CompileError} */
  spreadElements(this: Mut<this>, x: Ref<Extract<Expr, { kind: "spread" }>>): Type {
    return this.spreadFrom(x, x.value);
  }

  /** @throws {CompileError} */
  private spreadFrom(this: Mut<this>, x: Ref<Extract<Expr, { kind: "spread" }>>, source: Ref<Expr>): Type {
    const t = this.ctx.value(source);
    const held = this.expecting().heldBy(t)!;
    const at = { start: source.start, end: source.end };
    let from: Expr | undefined = undefined;
    if ((this.expecting().dictOf(held) !== undefined)) throw notIterable(at);
    const inner = this.ctx.embeddedIterated(source, held);
    if (inner !== undefined) {
      const replaced = this.ctx.tables().rewrites.replace(x, { ...x, value: inner });
      if (replaced.kind === "spread") return this.spreadElements(replaced);
    }
    if (this.typing().iterableElement(held) !== undefined) {
      const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: isRefType(this.typing(), t) ? "array from iterable ref" : "array from iterable", ...at };
      from = this.callOf(callee, [cloneExpr(source)], at);
    } else if (stringLike(this.ctx.tables().typing, held)) {
      const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: "array chars", ...at };
      from = this.callOf(callee, [cloneExpr(source)], at);
    } else if (this.typing().yieldsOf(held) !== undefined) {
      const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: "array collect", ...at };
      from = this.callOf(callee, [cloneExpr(source)], at);
    }
    // Asked twice, as the ids each asking makes are kept in step with the code before.
    else if (this.ctx.iteratorCall(source, held) !== undefined) {
      const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "ident", name: "array collect", ...at };
      const iterated = this.ctx.iteratorCall(source, held)!;
      from = this.callOf(callee, [iterated], at);
    } else if (kindOf(this.typing(), held) === "map") {
      const callee: Expr = { id: nextId(this.ctx.tables().ids), kind: "member", object: cloneExpr(source), name: this.typing().rec(held as MapType).set ? "values" : "entries", optional: false, ...at };
      from = this.callOf(callee, [], at);
    }
    else if (!isArray(this.typing(), held)) throw new CompileError("E0119", `'...' spreads an array, a string, a generator, a Map, a Set or an iterable class, not '${this.typing().show(t)}'`, source.start, source.end);
    if (from !== undefined) {
      this.ctx.exprsState.once.add(source.id);
      const replaced = this.ctx.tables().rewrites.replace(x, { ...x, value: from });
      if (replaced.kind === "spread") {
        const array = this.ctx.value(replaced.value);
        return this.spreadTyped(replaced, array);
      }
    }
    return this.spreadTyped(x, t);
  }

  // The element type of a spread of an array, or of a reference to one, of type `array`.
  /** @throws {CompileError} */
  private spreadTyped(this: Mut<this>, x: Ref<Extract<Expr, { kind: "spread" }>>, array: Type): Type {
    const held = isRefType(this.typing(), array) ? this.typing().rec(array).to : array;
    const lowered = this.ctx.tables().typing.lowerKeepingBrands(held) as ArrayType;
    if (isRefType(this.typing(), array)) this.ctx.coercions().set(x.value, lowered);
    const element = this.typing().rec(lowered).element;
    this.receivers().clonable(element, { start: x.start, end: x.end }, "a spread");
    // Codegen converts each element from this type.
    this.ctx.types().set(x, element);
    return element;
  }

  // A call of `callee`, made after it so their ids come in that order.
  private callOf(this: Mut<this>, callee: Expr, args: Expr[], at: Ref<Span>): Expr {
    return { id: nextId(this.ctx.tables().ids), kind: "call", callee, args, typeArgs: [], optional: false, start: at.start, end: at.end };
  }

  // A call's arguments after the fixed parameters fill its rest parameter, as one array literal,
  // where a spread argument spreads as in any literal. Packed once, as a generic body is
  // checked again for each instance.
  /** @throws {CompileError} */
  packRest(this: Mut<this>, e: Ref<Extract<Expr, { kind: "call" | "new" }>>, list: Ref<Expr[]>, params: Ref<Param[]>): Expr | undefined {
    if (this.ctx.view().packed.has(e)) return undefined;
    const fixed: usize = params.length - 1;
    this.refuseSpread(list.slice(0, fixed as i64));
    if (list.length < fixed) return undefined;
    let args: Expr[] = [];
    let rest: Elements = [];
    for (let i: usize = 0; i < list.length; i++) {
      if (i < fixed) args.push(cloneExpr(list[i]!));
      else rest.push(cloneExpr(list[i]!));
    }
    const at = fixed < list.length ? { start: list[fixed]!.start, end: list[list.length - 1]!.end } : { start: e.end - 1, end: e.end - 1 };
    args.push({ id: nextId(this.ctx.tables().ids), kind: "array", elements: rest, ...at });
    const made = e.kind === "call" ? this.ctx.tables().rewrites.replace(e, { ...callNode(e), args }) : this.ctx.tables().rewrites.replace(e, { ...newNode(e), args });
    this.ctx.tables().packed.addId(made.id);
    return made;
  }

  // `f(...t)` over a tuple named by a variable passes its elements, as `f(t[0], t[1])` would,
  // a rest tuple's array spreading after them. Each element reads the variable again, so a
  // tuple made for the call has to be named first.
  /** @throws {CompileError} */
  spreadTuples(this: Mut<this>, e: Ref<Extract<Expr, { kind: "call" | "new" }>>): Expr | undefined {
    if (e.kind === "call") return this.spreadTuplesIn(e, e.args);
    if (e.args === undefined) return undefined;
    return this.spreadTuplesIn(e, e.args);
  }

  /** @throws {CompileError} */
  private spreadTuplesIn(this: Mut<this>, e: Ref<Extract<Expr, { kind: "call" | "new" }>>, args: Ref<Expr[]>): Expr | undefined {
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
    for (let i: usize = 0; i < list.length; i++) this.spreadParts(list[i]!, tuples[i], parts);
    return parts;
  }

  // An argument as `spreadTuples` passes it: itself, or a tuple's elements read from its variable.
  private spreadParts(this: Mut<this>, a: Ref<Expr>, t: ObjectType | undefined, parts: Mut<Expr[]>): void {
    if (t === undefined || a.kind !== "spread") {
      parts.push(cloneExpr(a));
      return;
    }
    const now = this.ctx.tables().rewrites.rewritten(a.value);
    const source = now !== undefined ? now : cloneExpr(a.value);
    const at = { start: a.start, end: a.end };
    const count = this.typing().elementsOf(t).length;
    for (let n: usize = 0; n < count; n++) parts.push(this.expecting().tupleElement(source, `${n}`, at));
    if (this.typing().rec(t).rest !== undefined) {
      const id = nextId(this.ctx.tables().ids);
      parts.push({ id, kind: "spread", value: this.expecting().tupleElement(source, "...", at), start: at.start, end: at.end });
    }
    const tail = this.typing().tailOf(t).length;
    for (let k: usize = tail; k > 0; k--) parts.push(this.expecting().tupleElement(source, `-${k}`, at));
  }

  // The tuple a spread argument's variable holds, if it holds one.
  /** @throws {CompileError} */
  private spreadTuple(this: Mut<this>, given: Ref<Expr>): ObjectType | undefined {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.spreadTupleNow(now) : this.spreadTupleNow(given);
  }

  /** @throws {CompileError} */
  private spreadTupleNow(this: Mut<this>, source: Ref<Expr>): ObjectType | undefined {
    if (source.kind !== "ident") return undefined;
    const t = this.ctx.value(source);
    this.ctx.exprsState.once.add(source.id);
    const held = this.expecting().heldBy(t)!;
    return this.typing().isTuple(held) && this.typing().rec(held as ObjectType).match !== true ? (held as ObjectType) : undefined;
  }

  // A spread argument fills only a rest parameter, since an array's length isn't known while compiling.
  /** @throws {CompileError} */
  refuseSpread(this: Mut<this>, list: Ref<Expr[]>) {
    const spread = list.find((a) => a.kind === "spread");
    if (spread?.kind !== "spread") return;
    // A tuple reached any other way than by a variable would be read again for each element.
    const t = this.ctx.value(spread.value);
    const held = this.expecting().heldBy(t)!;
    if (this.typing().isTuple(held)) throw new CompileError("E0408", "a tuple spreads into parameters from a variable, since each element reads it again; name it first, as in 'const t = pair(); f(...t)'", spread.start, spread.end);
    throw new CompileError("E0408", "a spread argument fills only a rest parameter, as in 'function f(...xs: T[])', since an array's length isn't known while compiling; a tuple spreads into parameters from a variable, as in 'const t = pair(); f(...t)'", spread.start, spread.end);
  }

  // `includes` and `indexOf` compare elements by value, as `===` does; `join` writes each as
  // `String(x)` would; `slice` gives clones of a range, its positions as JavaScript reads them.
  /** @throws {CompileError} */
  readingCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, array: ArrayType): { type: Type; what: string } {
    const name = callee.name;
    if (name === "concat") {
      // Each array given is read, as this one is, and its elements cloned.
      for (const a of e.args) {
        this.ctx.expect(a, array);
        const t = this.ctx.value(a);
        const given = isRefType(this.typing(), t) ? this.typing().rec(t).to : t;
        // A literal, `[]` and `[2]` among them, takes the element type as an annotated one does.
        if (!(a.kind === "array" && this.literalArray(a, t, array)) && !this.ctx.tables().typing.fits(given, array)) throw new CompileError("E0504", `'concat' joins arrays of the same element type, '${this.typing().show(array)}', not '${this.typing().show(t)}'; to add single values, push them`, a.start, a.end);
        const lent = this.ctx.tables().typing.refType(array, false);
        this.ctx.coercions().set(a, lent);
      }
      return { type: array, what: "'concat'" };
    }
    if (name === "flat") {
      if (e.args.length > 0) throw new CompileError("E0504", "'flat' flattens one level so far, so it takes no depth", e.args[0]!.start, e.args[0]!.end);
      const arg4463_1 = this.typing().rec(array).element;
      const inner = this.ctx.tables().typing.lower(arg4463_1);
      if (typeof inner === "string" || this.typing().kindOf(inner) !== "array") throw new CompileError("E0504", `'flat' flattens an array of arrays, not '${this.typing().show(array)}'`, callee.start, callee.end);
      return { type: inner, what: "'flat'" };
    }
    const finds = name === "includes" || name === "indexOf" || name === "lastIndexOf";
    const most: usize = name === "join" && !finds ? 1 : 2;
    const takes = finds ? "a value to look for and an optional position to start from" : name === "join" ? "an optional separator" : "an optional start and end";
    const least: usize = finds ? 1 : 0;
    if (e.args.length < least || e.args.length > most) throw new CompileError("E0504", `'${name}' takes ${takes}`, e.start, e.end);
    const element = this.typing().rec(array).element;
    if (name === "join") {
      const lowered = this.ctx.tables().typing.lower(element);
      if (!joinable(this.typing(), lowered)) {
        throw new CompileError("E0504", `'join' writes each element as 'String(x)' does, which works for numbers, booleans and strings, not '${this.typing().show(element)}'`, callee.start, callee.end);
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
    const t = this.ctx.value(sought);
    if (objectsMeet(this.ctx.tables().typing, element, t)) throw new CompileError("E0112", `'${name}' compares elements by value, which objects and instances can't do until they derive 'Eq'; use 'some' with a callback comparing a field`, callee.start, callee.end);
    // A value that fits the element type, a literal of a sized number too, is one.
    if (this.ctx.tables().typing.fits(t, element) || (isNumeric(this.typing().widenLet(t)) && isNumeric(element) && isFloat(this.typing().widenLet(t)) === isFloat(element))) {
      if (e.args.length > 1) this.argument(e.args[1]!, "i64");
      this.ctx.coerceAs(sought, t, element, "argument of type ", " is not assignable to parameter of type ", "");
      const gives: Type = name === "includes" ? "boolean" : "i64";
      return { type: gives, what: `'${name}'` };
    }
    if (objectsMeet(this.ctx.tables().typing, element, t)) throw new CompileError("E0112", `'${name}' compares elements by value, which objects and instances can't do until they derive 'Eq'; use 'some' with a callback comparing a field`, callee.start, callee.end);
    if (!comparable(this.ctx.tables().typing, element, t)) throw new CompileError("E0112", `'${name}' can never find a '${this.typing().show(this.typing().widenLet(t))}' among elements of type '${this.typing().show(element)}'`, sought.start, sought.end);
    if (e.args.length > 1) this.argument(e.args[1]!, "i64");
    const gives: Type = name === "includes" ? "boolean" : "i64";
    return { type: gives, what: `'${name}'` };
  }

  // An argument checked as a `want`, converted to it where it fits.
  /** @throws {CompileError} */
  argument(this: Mut<this>, a: Ref<Expr>, want: Type): void {
    this.ctx.expect(a, want);
    const t = this.ctx.value(a);
    this.ctx.coerceAs(a, t, want, "argument of type ", " is not assignable to parameter of type ", "");
  }

  // A raw pointer's methods, all inside `unsafe`: reading and writing what it points at, which
  // must be a plain value a raw write can't leave dangling, volatile for a device's registers,
  // moving along by elements, and telling whether it points anywhere.
  /** @throws {CompileError} */
  pointerCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, p: PointerType): { type: Type; what: string } {
    const reads = callee.name === "read" || callee.name === "readVolatile";
    const writes = callee.name === "write" || callee.name === "writeVolatile";
    const count: usize | undefined = reads || callee.name === "isNull" ? 0 : writes || callee.name === "offset" ? 1 : undefined;
    if (count === undefined) throw new CompileError("E1006", `raw pointers have no method '${callee.name}'; they have 'read', 'write', 'readVolatile', 'writeVolatile', 'offset' and 'isNull'`, callee.start, callee.end);
    this.expecting().needsUnsafe(`'${callee.name}' on a raw pointer`, { start: callee.start, end: callee.end });
    if (this.receivers().linked(callee)) throw unsupported("optional chains calling raw pointer methods", callee);
    const held = this.ctx.held().types.get(callee.object)!;
    if (isRefType(this.typing(), held)) this.ctx.coercions().set(callee.object, p);
    if (e.args.length !== count) throw new CompileError("E0504", `'${callee.name}' takes ${count === 1 ? "1 argument" : "no arguments"}`, e.start, e.end);
    const { to } = this.typing().rec(p);
    const plain = isNumeric(to) || to === "boolean" || kindOf(this.typing(), to) === "pointer";
    if ((reads || writes) && !plain) throw unsupported(`raw reads and writes of '${this.typing().show(to)}'`, callee);
    if (reads) return { type: to, what: `'${callee.name}'` };
    if (callee.name === "isNull") return { type: "boolean", what: "'isNull'" };
    const want = writes ? to : "i64";
    if (writes && !this.typing().rec(p).mutable) throw new CompileError("E1006", `'${callee.name}' needs a 'MutPtr'; a 'Ptr' only reads what it points at`, callee.start, callee.end);
    this.ctx.expect(e.args[0]!, want);
    const t = this.ctx.value(e.args[0]!);
    this.ctx.coerceAs(e.args[0]!, t, want, "argument of type ", " is not assignable to parameter of type ", "");
    return { type: writes ? "void" : p, what: `'${callee.name}'` };
  }

  // `new Atomic(v)`, `new Lock(v)`, `new Cell(v)`: one holding v, of its type argument, the type
  // expected of it, or else v's own type.
  /** @throws {CompileError} */
  interiorNew(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>, which: InteriorRecord["which"], list: Ref<Expr[]>): Type {
    if (list.length !== 1 || e.typeArgs.length > 1) throw new CompileError("E0504", `'${which}' takes the value it starts with, as in 'new ${which}(0)'`, e.start, e.end);
    const expected = this.ctx.exprsState.wanted.get(e);
    const r = recOf(this.typing(), expected);
    const offered = r?.kind === "interior" && r.which === which ? r.of : undefined;
    const given = this.heldGiven(e, offered);
    if (given !== undefined) this.ctx.expect(list[0]!, given);
    const t = this.ctx.value(list[0]!);
    const of = given !== undefined ? given : this.heldWidened(t);
    this.ctx.coerceAs(list[0]!, t, of, "argument of type ", " is not assignable to parameter of type ", "");
    return interior(this.ctx.tables().typing, which, of, e);
  }

  // What a `new` of a holder holds: its type argument, or else what was expected of it.
  /** @throws {CompileError} */
  private heldGiven(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>, offered: Type | undefined): Type | undefined {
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
  countedNew(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>, which: "Rc" | "Weak", list: Ref<Expr[]>): Type {
    const expected = this.ctx.exprsState.wanted.get(e);
    const r = recOf(this.typing(), expected);
    const offered = r?.kind === "shared" && r.which === which ? r.of : undefined;
    const given = this.heldGiven(e, offered);
    if (which === "Weak") {
      if (list.length !== 0 || e.typeArgs.length > 1 || given === undefined) throw new CompileError("E0504", "'new Weak<T>()' takes no value and reaches none; make a Weak that reaches one with 'rc.downgrade()'", e.start, e.end);
      return counted(this.ctx.tables().typing, given, which, e);
    }
    if (list.length !== 1 || e.typeArgs.length > 1) throw new CompileError("E0504", "'Rc' takes the value it starts with, as in 'new Rc(node)'", e.start, e.end);
    if (given !== undefined) this.ctx.expect(list[0]!, given);
    const t = this.ctx.value(list[0]!);
    const of = given !== undefined ? given : this.heldWidened(t);
    this.ctx.coerceAs(list[0]!, t, of, "argument of type ", " is not assignable to parameter of type ", "");
    return counted(this.ctx.tables().typing, of, which, e);
  }

  // An Atomic's methods, JavaScript's `Atomics` on one value: each changes it in one step, seen
  // the same by every thread, and gives what it held before, except `store`.
  /** @throws {CompileError} */
  interiorCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, t: InteriorType): { type: Type; what: string } {
    this.where(callee, t);
    if (this.typing().rec(t).which === "Cell") return this.cellCall(e, callee, t);
    if (this.typing().rec(t).which === "Lock" || this.typing().rec(t).which === "RwLock") return this.interop().lockCall(e, callee, t);
    if (this.typing().rec(t).which !== "Atomic") throw new CompileError("E0502", `'${this.typing().rec(t).which}' has no method '${callee.name}'`, callee.start, callee.end);
    const takes: usize | undefined = callee.name === "load" ? 0 : callee.name === "compareExchange" ? 2 : ATOMIC_UPDATES.has(callee.name) || callee.name === "store" || callee.name === "exchange" ? 1 : undefined;
    if (takes === undefined) throw new CompileError("E0502", `'Atomic' has no method '${callee.name}'; it has 'load', 'store', 'add', 'sub', 'max', 'min', 'and', 'or', 'xor', 'exchange' and 'compareExchange'`, callee.start, callee.end);
    if (this.receivers().linked(callee)) throw unsupported("optional chains calling 'Atomic' methods", callee);
    if (e.args.length !== takes) throw new CompileError("E0504", `'${callee.name}' takes ${takes === 1 ? "1 argument" : `${takes} arguments`}`, e.start, e.end);
    const arg4607_1 = this.typing().rec(t).of;
    const of = this.ctx.tables().typing.lowerKeepingBrands(arg4607_1);
    // 'and', 'or' and 'xor' are bitwise on an integer and logical on a boolean, as Rust's
    // fetch_and, fetch_or and fetch_xor are on AtomicBool.
    const bitwise = callee.name === "and" || callee.name === "or" || callee.name === "xor";
    if (ATOMIC_UPDATES.has(callee.name) && !isInteger(of) && !(bitwise && of === "boolean")) throw new CompileError("E0504", `'${callee.name}' needs an integer ${bitwise ? "or boolean " : ""}'Atomic', not '${this.typing().show(t)}'`, callee.start, callee.end);
    for (const a of e.args) {
      this.ctx.expect(a, of);
      const given = this.ctx.value(a);
      this.ctx.coerceAs(a, given, of, "argument of type ", " is not assignable to parameter of type ", "");
    }
    return { type: callee.name === "store" ? "void" : of, what: `'${callee.name}'` };
  }

  // An Atomic's, Cell's or Lock's method changes it where it lives, so it is called on a place,
  // a reference, or a value just made; anything else would change a copy.
  /** @throws {CompileError} */
  private where(this: Mut<this>, callee: Ref<Extract<Expr, { kind: "member" }>>, t: InteriorType) {
    if (this.changesInPlace(callee.object)) return;
    const hint = this.expecting().bare(callee.object).kind === "nonNull" ? "; narrow the Option with a check like 'if (x !== null)' instead of '!'" : "; narrow a union to one member first";
    throw new CompileError("E0212", `'${callee.name}' works on the '${this.typing().rec(t).which}' where it lives, so call it on a variable or a field${hint}`, callee.start, callee.end);
  }

  private changesInPlace(this: Mut<this>, given: Ref<Expr>): boolean {
    const now = this.ctx.tables().rewrites.rewritten(given);
    return now !== undefined ? this.changesInPlaceNow(now) : this.changesInPlaceNow(given);
  }

  private changesInPlaceNow(this: Mut<this>, e: Ref<Expr>): boolean {
    const type = this.ctx.held().types.get(e);
    if (kindOf(this.typing(), type) === "ref") return true;
    if (e.kind === "ident" || e.kind === "this" || e.kind === "call" || e.kind === "new") return true;
    if (e.kind === "member") {
      // A field shared by a union's members is read from a copy of the union.
      const arg4617_1 = this.ctx.held().types.get(e.object);
      const holder = recOf(this.typing(), arg4617_1);
      const held = holder?.kind === "ref" ? recOf(this.typing(), holder.to) : holder;
      const inside = held?.kind === "object" || held?.kind === "class" || held?.kind === "shared";
      return inside && !this.ctx.held().calls.has(e) && !this.ctx.copiesOut().has(e) && this.changesInPlace(e.object);
    }
    return e.kind === "index" && this.receivers().element(e) && this.changesInPlace(e.object);
  }

  // A Cell's methods, Rust's: `get` copies out what it holds, `set` puts a value in, dropping
  // the old one, and `replace` puts one in and gives the old one back.
  /** @throws {CompileError} */
  private cellCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, t: InteriorType): { type: Type; what: string } {
    const takes: usize | undefined = callee.name === "get" ? 0 : callee.name === "set" || callee.name === "replace" || callee.name === "update" || callee.name === "swap" ? 1 : undefined;
    if (takes === undefined) throw new CompileError("E0502", `'Cell' has no method '${callee.name}'; it has 'get', 'set', 'replace', 'update' and 'swap'`, callee.start, callee.end);
    if (this.receivers().linked(callee)) throw unsupported("optional chains calling 'Cell' methods", callee);
    if (e.args.length !== takes) throw new CompileError("E0504", `'${callee.name}' takes ${takes === 1 ? "1 argument" : "no arguments"}`, e.start, e.end);
    const arg4652_1 = this.typing().rec(t).of;
    const of = this.ctx.tables().typing.lowerKeepingBrands(arg4652_1);
    if (callee.name === "get" && !this.typing().isCopy(of)) throw new CompileError("E0504", `'get' copies what a Cell holds, which a '${this.typing().show(of)}' can't be; use 'replace' to take it out and put another in`, callee.start, callee.end);
    if (callee.name === "update") return this.cellUpdate(e, callee, of);
    // `swap(other)` exchanges what two Cells of one type hold, both only lent, so a Cell swapped
    // with itself is left as it was.
    if (callee.name === "swap") {
      const lent = this.ctx.tables().typing.refType(t, false);
      const given = this.ctx.value(e.args[0]!);
      const message = `'swap' takes another '${this.typing().show(t)}' to exchange values with, not '${this.typing().show(given)}'`;
      this.ctx.coerce(e.args[0]!, given, lent, message);
      return { type: "void", what: "'swap'" };
    }
    for (const a of e.args) {
      this.ctx.expect(a, of);
      const given = this.ctx.value(a);
      this.ctx.coerceAs(a, given, of, "argument of type ", " is not assignable to parameter of type ", "");
    }
    return { type: callee.name === "set" ? "void" : of, what: `'${callee.name}'` };
  }

  // `cell.update(f)`, for a Cell of a Copy type: written as `cell.set(__cellUpdate(cell.get(), f))`,
  // so f is checked as a callback taking and giving what the Cell holds. The receiver is read
  // twice, as a place.
  /** @throws {CompileError} */
  private cellUpdate(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, of: Type): { type: Type; what: string } {
    if (!this.typing().isCopy(of)) throw new CompileError("E0504", `'update' passes its callback a copy of what the Cell holds, which a '${this.typing().show(of)}' can't be; use 'replace' to take it out and put another in`, callee.start, callee.end);
    const at = { start: e.start, end: e.end };
    const read: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "member", object: cloneExpr(callee.object), name: "get", optional: false, ...at }, args: [], typeArgs: [], optional: false, ...at };
    const updated = this.typedCall("cell update", [read, cloneExpr(e.args[0]!)], at);
    const set: Expr = { id: nextId(this.ctx.tables().ids), kind: "call", callee: { id: nextId(this.ctx.tables().ids), kind: "member", object: cloneExpr(callee.object), name: "set", optional: false, ...at }, args: [updated], typeArgs: [], optional: false, ...at };
    const made = this.expecting().become(e, set);
    return this.receivers().callMade(made);
  }

  // `new Semaphore(n)` with n slots, and `new Channel<T>(capacity)`, of its type argument or the
  // type expected of it.
  /** @throws {CompileError} */
  blockNew(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>, which: "Semaphore" | "Channel", list: Ref<Expr[]>): Type {
    const what = which === "Semaphore" ? "the number of slots it hands out, as in 'new Semaphore(4)'" : "how many values it holds before 'send' waits, as in 'new Channel<string>(8)'";
    if (list.length !== 1 || e.typeArgs.length > (which === "Channel" ? 1 : 0)) throw new CompileError("E0504", `'${which}' takes ${what}`, e.start, e.end);
    this.ctx.expect(list[0]!, "i64");
    const t = this.ctx.value(list[0]!);
    this.ctx.coerceAs(list[0]!, t, "i64", "argument of type ", " is not assignable to parameter of type ", "");
    if (which === "Semaphore") return this.ctx.tables().typing.blockType("Semaphore");
    const expected = this.ctx.exprsState.wanted.get(e);
    const r = recOf(this.typing(), expected);
    const offered = r?.kind === "block" && r.which === "Channel" ? r.of : undefined;
    const of = e.typeArgs.length > 0 ? this.ctx.resolveType(e.typeArgs[0]!) : offered;
    if (of === undefined) throw new CompileError("E0104", "'Channel' needs the type it carries, as in 'new Channel<string>(8)'", e.start, e.end);
    return channel(this.ctx.tables().typing, of, e);
  }

  // A Map's and a Set's methods. Those changing it need it in a place that may change, or a
  // `Mut` borrow of it, which `set` and `add` give for chaining. What they give out are clones.
  /** @throws {CompileError} */
  mapCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, t: MapType): { type: Type; what: string } {
    const name = callee.name;
    const isSet = this.typing().rec(t).set;
    const kind = isSet ? "Set" : "Map";
    const operation = isSet ? SET_OPERATIONS[name] : undefined;
    if (operation !== undefined) return this.setOperation(e, callee, operation);
    if (isSet ? !SET_METHODS.has(name) : !MAP_METHODS.has(name)) throw new CompileError("E0502", `'${kind}' has no method '${name}' yet${didYouMean(name, isSet ? [...SET_METHODS] : [...MAP_METHODS])}`, callee.start, callee.end);
    if (this.receivers().linked(callee)) throw unsupported(`optional chains calling '${kind}' methods`, callee);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `'${name}' takes no type arguments`, e.start, e.end);
    const count = MAP_ARGUMENTS[name]!;
    if (e.args.length !== count) throw new CompileError("E0504", `'${name}' takes ${count === 0 ? "no arguments" : count === 1 ? "1 argument" : `${count} arguments`}`, e.start, e.end);
    const held = this.ctx.held().types.get(callee.object)!;
    if (isRefType(this.typing(), held)) this.ctx.coercions().set(callee.object, t);
    if (MAP_CHANGES.has(name)) {
      if (this.receivers().readCopy(callee.object)) throw new CompileError("E0211", `'${name}' changes its ${kind}, and this one is read through a Dyn, which gives a copy; change it through a method`, callee.start, callee.end);
      // A class extending Map or Set lends its collection where it is lent.
      const holder = callee.object.kind === "member" && callee.object.name === EMBEDDED ? this.ctx.held().types.get(callee.object.object) : undefined;
      const lent = (isRefType(this.typing(), held) && this.typing().rec(held).mutable) || (holder !== undefined && isRefType(this.typing(), holder) && this.typing().rec(holder).mutable);
      if (!this.ctx.place(callee.object) && !lent) throw new CompileError("E0212", `'${name}' changes its ${kind}, so call it on a variable or a field`, callee.start, callee.end);
      if (!lent) this.ctx.changeable(callee.object, name === "clear" ? "clear" : name === "delete" ? "delete from" : name === "update" ? "update" : "add to", false);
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
        return { type: this.ctx.tables().typing.refType(t, true), what: `'${name}'` };
      case "getOrInsert":
        this.interop().argumentTo(e.args[1]!, this.typing().rec(t).value);
        this.expecting().borrowsAt(e, [cloneExpr(callee.object)]);
        return { type: this.ctx.tables().typing.refType(this.typing().rec(t).value, true), what: "'getOrInsert'" };
      case "get":
        const arg4710_1 = this.typing().rec(t).value;
        this.receivers().clonable(arg4710_1, callee, undefined, true);
        return { type: this.ctx.tables().typing.unionType([this.typing().rec(t).value, "null"]), what: "'get'" };
      case "has":
      case "delete":
        return { type: "boolean", what: `'${name}'` };
      case "clear":
        return { type: "void", what: "'clear'" };
      case "keys":
        return { type: this.ctx.tables().typing.arrayType(this.typing().rec(t).key), what: "'keys'" };
      case "values":
        if (this.typing().rec(t).set) return { type: this.ctx.tables().typing.arrayType(this.typing().rec(t).key), what: "'values'" };
        this.receivers().clonable(this.typing().rec(t).value, callee, undefined, true);
        return { type: this.ctx.tables().typing.arrayType(this.typing().rec(t).value), what: "'values'" };
      case "entries":
        this.receivers().clonable(this.typing().rec(t).value, callee, undefined, true);
        const key = this.typing().rec(t).key;
        const value = this.typing().rec(t).value;
        const pair = this.ctx.tables().typing.tupleType(this.typing().rec(t).set ? [key, key] : [key, value]);
        return { type: this.ctx.tables().typing.arrayType(pair), what: "'entries'" };
    }
    // `update(k, f)`, `getOrInsertComputed(k, f)` and `forEach(f)` call an arrow written in place:
    // `update`'s gets the value to change, once, `getOrInsertComputed`'s the missing key, borrowed
    // or copied, and gives the value to insert, and `forEach`'s each value and its key in turn.
    const computed = name === "getOrInsertComputed";
    const given: Ref<Expr> = e.args[name === "forEach" ? 0 : 1]!;
    const made = this.interop().namedFunction(given);
    const callback: Ref<Expr> = made !== undefined ? made : given;
    if (callback.kind !== "arrow") throw new CompileError("E0506", `'${name}' takes an arrow function written in place, or a function by name`, callback.start, callback.end);
    // A Set's forEach passes each member twice, as JavaScript's does.
    const key = this.typing().rec(t).key;
    const entry = this.typing().rec(t).value;
    const set = this.typing().rec(t).set;
    let params: Type[] = [];
    if (name === "update") params.push(this.ctx.tables().typing.refType(entry, true));
    else if (computed) params.push(lentType(this.ctx.tables().typing, key));
    else {
      params.push(lentType(this.ctx.tables().typing, set ? key : entry));
      params.push(lentType(this.ctx.tables().typing, key));
    }
    const passes = name === "update" ? "the value to change" : computed ? "the missing key" : set ? "each member" : "each value and its key";
    let names: string[] = [];
    for (let i: usize = 0; i < params.length; i++) names.push(i === 0 && !computed ? "value" : "key");
    const signature = this.ctx.tables().typing.functionType(names, [...params], computed ? entry : "void");
    this.ctx.tables().typing.openThrows.add(signature);
    this.ctx.expect(callback, signature);
    const called = this.ctx.value(callback);
    const c = recOf(this.typing(), called);
    if (c?.kind !== "closure" || c.params.length > params.length) {
      throw new CompileError("E0506", `'${name}' passes its callback ${passes}${name === "forEach" ? "; JavaScript's last argument, the collection, isn't passed, since it is already borrowed" : ""}`, callback.start, callback.end);
    }
    if (name === "forEach") this.interop().runsOften(called as ClosureType, name, "its callback once per entry", callback);
    for (let i: usize = 0; i < c.params.length; i++) {
      if (i < callback.params.length) this.interop().passedExactly(name, params[i]!, c.params[i]!, callback.params[i]!, { start: callback.params[i]!.start, end: callback.params[i]!.end });
      else this.interop().passedExactly(name, params[i]!, c.params[i]!, undefined, { start: callback.start, end: callback.end });
    }
    if (this.expecting().holdsFuture(c.returns)) throw new CompileError("E0801", `'${name}' with a callback giving a Promise isn't supported yet`, callback.start, callback.end);
    if (computed && !this.ctx.tables().typing.fits(c.returns, entry)) throw new CompileError("E0506", `'getOrInsertComputed''s callback gives the value to insert, a '${this.typing().show(entry)}', not '${this.typing().show(c.returns)}'`, callback.start, callback.end);
    if (c.throws !== undefined) this.ctx.raise(e, c.throws, `'${name}'`);
    if (computed) {
      this.expecting().borrowsAt(e, [cloneExpr(callee.object)]);
      return { type: this.ctx.tables().typing.refType(entry, true), what: "'getOrInsertComputed'" };
    }
    const type: Type = name === "update" ? "boolean" : "void";
    return { type, what: `'${name}'` };
  }

  // `a.union(b)` and ES2025's other methods combining two Sets: a call of the prelude's helper,
  // which borrows both, so an argument of another type is refused as any argument is.
  /** @throws {CompileError} */
  private setOperation(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, helper: string): { type: Type; what: string } {
    if (this.receivers().linked(callee)) throw unsupported("optional chains calling 'Set' methods", callee);
    if (e.typeArgs.length > 0) throw new CompileError("E0106", `'${callee.name}' takes no type arguments`, e.start, e.end);
    if (e.args.length !== 1) throw new CompileError("E0504", `'${callee.name}' takes 1 argument, another Set of the same members`, e.start, e.end);
    const tables = this.ctx.tables();
    const named: Expr = { id: nextId(tables.ids), kind: "ident", name: helper, start: callee.start, end: callee.end };
    const made = tables.rewrites.replace(e, { ...callNode(e), callee: named, args: [cloneExpr(callee.object), cloneExpr(e.args[0]!)] });
    // The receiver was checked already; its check as the argument reads the type it gave.
    this.ctx.exprsState.once.add(callee.object.id);
    return this.receivers().callMade(made);
  }

  // `new Map<K, V>()` and `new Set<T>()`, their types written or taken from where they're expected.
  /** @throws {CompileError} */
  mapNew(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>, set: boolean, list: Ref<Expr[]>): Type {
    const name = set ? "Set" : "Map";
    const shape = set ? "an array of members, as in 'new Set([\"a\", \"b\"])'" : "an array of key and value pairs, as in 'new Map([[\"a\", 1]])'";
    if (list.length > 1) throw new CompileError("E0504", `'new ${name}' takes ${shape}, or nothing`, e.start, e.end);
    if (e.typeArgs.length > 0 && e.typeArgs.length !== (set ? 1 : 2)) throw new CompileError("E0116", set ? "'Set' takes the type of its members, like 'new Set<string>()'" : "'Map' takes its key and value types, like 'new Map<string, i64>()'", e.start, e.end);
    const expected = this.ctx.exprsState.wanted.get(e);
    let made: MapType | undefined = undefined;
    if (e.typeArgs.length > 0) {
      const key = this.ctx.resolveType(e.typeArgs[0]!);
      const value: Type = set ? "void" : this.ctx.resolveType(e.typeArgs[1]!);
      made = collection(this.ctx.tables().typing, key, value, set, e);
    } else if (kindOf(this.typing(), expected) === "map" && this.typing().rec(expected as MapType).set === set) made = expected as MapType;
    // The entries or members are moved in from an array, which gives the types when nothing else does.
    const entries = made !== undefined ? this.entriesOf(made, set) : undefined;
    if (list.length > 0) return this.mapNewFrom(e, set, list[0]!, made, entries);
    if (made !== undefined) return made;
    throw new CompileError("E0104", set ? "'new Set()' needs the type of its members, as in 'new Set<string>()'" : "'new Map()' needs its key and value types, as in 'new Map<string, i64>()'", e.start, e.end);
  }

  // `new Map(entries)` and `new Set(members)`, typed as written or expected when they were, or
  // else by the array's elements.
  /** @throws {CompileError} */
  private mapNewFrom(this: Mut<this>, e: Ref<Extract<Expr, { kind: "new" }>>, set: boolean, from: Ref<Expr>, made: MapType | undefined, entries: Type | undefined): Type {
    const name = set ? "Set" : "Map";
    const shape = set ? "an array of members, as in 'new Set([\"a\", \"b\"])'" : "an array of key and value pairs, as in 'new Map([[\"a\", 1]])'";
    if (entries !== undefined) {
      const wanted = this.ctx.tables().typing.arrayType(entries);
      this.ctx.expect(from, wanted);
    } else if (!set && from.kind === "array") for (const x of from.elements) if (x !== undefined && x.kind === "array" && x.elements.length === 2) this.ctx.tables().pairs.addId(x.id);
    const t = this.ctx.value(from);
    if (made !== undefined && entries !== undefined) {
      const wants = this.ctx.tables().typing.arrayType(entries);
      const arg4800_1 = `'new ${name}' takes ${shape}, not '${this.typing().show(t)}'`;
      this.ctx.coerce(from, t, wants, arg4800_1);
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
      const two = r.fields.length === 2 && r.rest === undefined && r.required === undefined;
      if (two) pair = this.typing().elementsOf(element as ObjectType);
    }
    if (element === undefined || (!set && pair === undefined)) throw new CompileError("E0504", `'new ${name}' takes ${shape}, not '${this.typing().show(t)}'`, from.start, from.end);
    // Each closure is its own type, so which callable type the values share must be written.
    const v = set ? undefined : this.ctx.tables().typing.lower(pair![1]!);
    const fn = recOf(this.typing(), v);
    if (fn?.kind === "closure") throw new CompileError("E0104", `a 'Map' of functions needs its types written, as in 'new Map<${this.typing().show(this.typing().widenLet(pair![0]!))}, ${fn.name}>(...)'`, e.start, e.end);
    const key = this.typing().widenLet(set ? element : pair![0]!);
    const value: Type = set ? "void" : this.typing().widenLet(pair![1]!);
    const result = collection(this.ctx.tables().typing, key, value, set, e);
    const listed = this.entriesOf(result, set);
    const wants = this.ctx.tables().typing.arrayType(listed);
    this.ctx.coerceAs(from, t, wants, "argument of type ", " is not assignable to parameter of type ", "");
    return result;
  }

  // What a Map's entries are, or a Set's members, as an array gives them.
  private entriesOf(this: Mut<this>, t: MapType, set: boolean): Type {
    const key = this.typing().rec(t).key;
    if (set) return key;
    const value = this.typing().rec(t).value;
    return this.ctx.tables().typing.tupleType([key, value]);
  }

  // `handle.join()`: the task's handle, awaited as giving its value or throwing a TaskPanic.
  // `handle.abort()` drops the task where it waits, through a borrow of the handle.
  /** @throws {CompileError} */
  handleCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, t: HandleType): { type: Type; what: string } {
    if (callee.name === "abort" && this.typing().rec(t).joined === undefined) {
      if (this.receivers().linked(callee)) throw unsupported("optional chains calling 'abort'", callee);
      if (e.args.length !== 0) throw new CompileError("E0305", "'abort' takes no arguments", e.start, e.end);
      const held = this.ctx.held().types.get(callee.object)!;
      const lent = recOf(this.typing(), held);
      if (lent?.kind === "ref") this.ctx.coercions().set(callee.object, lent.to);
      this.ctx.tables().abortCalls.addId(e.id);
      return { type: "void", what: "'abort'" };
    }
    if (callee.name !== "join") throw new CompileError("E0305", `'${this.typing().show(t)}' has no method '${callee.name}'; ${(this.typing().rec(t).joined !== undefined) ? "await it" : "it has 'join', 'abort' and 'isFinished', and awaiting it gives what the task gave"}`, callee.start, callee.end);
    if ((this.typing().rec(t).joined !== undefined)) throw new CompileError("E0305", "this is already the task's 'join()'; await it", callee.start, callee.end);
    if (this.receivers().linked(callee)) throw unsupported("optional chains calling 'join'", callee);
    if (e.args.length !== 0) throw new CompileError("E0305", "'join' takes no arguments", e.start, e.end);
    if (isRefType(this.typing(), this.ctx.held().types.get(callee.object)!)) throw new CompileError("E0305", "'join' takes the handle over, so it needs the handle itself, not a borrow of it", callee.object.start, callee.object.end);
    this.ctx.tables().joinCalls.addId(e.id);
    const panic = this.ctx.view().arenas.classOf(this.ctx.classes().get("TaskPanic")!).type;
    return { type: this.ctx.tables().typing.joinedType(t, panic), what: "'join'" };
  }

  // A Semaphore's `acquire()` and `available()`, and a Channel's `send(v)`, `receive()` and
  // `close()`. A Permit has no methods: dropping it gives its slot back.
  /** @throws {CompileError} */
  blockCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>, t: BlockType): { type: Type; what: string } {
    const which = this.typing().rec(t).which;
    if (which === "JsValue") return this.interop().jsMethodCall(e, callee, t);
    if (callee.name === "shutdown" && (which === "TcpStream" || which === "UnixStream")) return this.shutdownCall(e, callee);
    if ((callee.name === "localAddr" && (which === "TcpListener" || which === "TcpStream" || which === "UdpSocket")) || (callee.name === "peerAddr" && (which === "TcpStream" || which === "UdpSocket"))) return this.addressCall(e, callee);
    if (which === "UdpSocket") return this.udpCall(e, callee);
    if (which === "TcpStream" && TCP_OPTIONS.includes(callee.name)) return this.tcpOption(e, callee);
    if (which === "TaskGroup" && callee.name === "spawn") return this.interop().groupSpawn(e, callee);
    if (which === "AbortSignal" && (callee.name === "addEventListener" || callee.name === ONABORT)) return this.abortListener(e, callee);
    // A wait may also take an AbortSignal, as its last argument.
    const sockets = callee.name === "accept" || callee.name === "read" || callee.name === "write";
    const waits = callee.name === "acquire" || callee.name === "acquireMany" || callee.name === "send" || callee.name === "receive" || sockets;
    const count = blockArity(which, callee.name, e.start >= STD_BASE);
    if (count === undefined) {
      const has = which === "Semaphore" ? "it has 'acquire', 'acquireMany', 'tryAcquire', 'addPermits' and 'available'" : which === "Channel" ? "it has 'send', 'receive', 'trySend', 'tryReceive', 'close' and 'clone'"
        : which === "AbortController" ? "it has 'abort' and 'signal'" : which === "AbortSignal" ? "it has 'throwIfAborted', 'addEventListener', 'aborted', 'reason' and 'onabort'" : which === "TaskGroup" ? "it has 'spawn' and 'signal'"
        : which === "TcpListener" ? "it has 'accept', 'localAddr' and 'port'" : which === "UnixListener" ? "it has 'accept', and dropping it stops listening but leaves its socket file" : which === "TcpStream" || which === "UnixStream" ? "it has 'read', 'write', 'shutdown', 'clone'" + (which === "TcpStream" ? ", 'localAddr', 'peerAddr', 'setNoDelay', 'setKeepAlive', 'setReadTimeout' and 'setWriteTimeout'" : "") + ", and dropping it closes it" : "dropping it gives its slot back";
      throw new CompileError("E0502", `'${this.typing().show(t)}' has no method '${callee.name}'; ${has}`, callee.start, callee.end);
    }
    if (this.receivers().linked(callee)) throw unsupported(`optional chains calling '${which}' methods`, callee);
    const signalled = waits && e.args.length === count + 1;
    // `abort(reason?)`: the reason is a string, and may be left out.
    if (which === "AbortController" && callee.name === "abort" && e.args.length > 0) {
      if (e.args.length > 1) throw new CompileError("E0504", "'abort' takes at most a reason, as in 'controller.abort(\"timed out\")'", e.start, e.end);
      this.reasonArgument(e.args[0]!, "'abort'");
      return { type: "void", what: "'abort'" };
    }
    if (e.args.length !== count && !signalled) throw new CompileError("E0504", `'${callee.name}' takes ${count === 1 ? "1 argument" : "no arguments"}${waits ? ", and may take an AbortSignal" : ""}`, e.start, e.end);
    if (signalled) this.interop().signalArgument(e.args[e.args.length - 1]!, `'${callee.name}'`);
    // The std's own non-waiting send, which a promise's resolve and reject make.
    if (callee.name === "send" || callee.name === "trySend" || callee.name === "settle") {
      const held = this.typing().rec(t).of;
      const of = this.ctx.tables().typing.lowerKeepingBrands(held);
      this.ctx.expect(e.args[0]!, of);
      const given = this.ctx.value(e.args[0]!);
      this.ctx.coerceAs(e.args[0]!, given, of, "argument of type ", " is not assignable to parameter of type ", "");
    }
    if (callee.name === "available") return { type: "i64", what: "'available'" };
    // The tries never wait: 'tryAcquire' gives a Permit or null when no slot is free,
    // 'tryReceive' a value or null when none is waiting, and 'trySend' null once the value is in,
    // or the value back when the channel is full or closed, as Tokio's try_send gives it back.
    if (callee.name === "tryAcquire") {
      const permit = this.ctx.tables().typing.blockType("Permit");
      return { type: this.ctx.tables().typing.unionType([permit, "null"]), what: "'tryAcquire'" };
    }
    if (callee.name === "trySend" || callee.name === "tryReceive") {
      const of = this.ctx.tables().typing.lowerKeepingBrands(this.ctx.typing().rec(t).of);
      return { type: this.ctx.tables().typing.unionType([of, "null"]), what: `'${callee.name}'` };
    }
    // `acquireMany(slots)` waits for that many slots at once, under one Permit, and
    // `addPermits(slots)` adds slots.
    if (callee.name === "acquireMany" || callee.name === "addPermits") {
      this.ctx.expect(e.args[0]!, "i64");
      const given = this.ctx.value(e.args[0]!);
      const message = `'${callee.name}' takes a number of slots as an 'i64', not '${this.typing().show(given)}'`;
      this.ctx.coerce(e.args[0]!, given, "i64", message);
      if (callee.name === "addPermits") return { type: "void", what: "'addPermits'" };
    }
    // std's own TLS setup, `startTls(serverName, ca, alpn)` on a stream and `listenTls(cert, key)`
    // and `reloadTls(cert, key)` on a listener, giving why it failed, or an empty string;
    // `protocol()` gives what ALPN chose, and `tlsSession()` what the session agreed, as
    // `fsh_rt_tls_session` lays it out.
    if (callee.name === "protocol" || callee.name === "tlsSession") return { type: "string", what: `'${callee.name}'` };
    if (callee.name === "startTls" || callee.name === "listenTls" || callee.name === "reloadTls") {
      for (const arg of e.args) {
        this.ctx.expect(arg, "string");
        const given = this.ctx.value(arg);
        const arg4915_1 = `'${callee.name}' takes strings, not '${this.typing().show(given)}'`;
        this.ctx.coerce(arg, given, "string", arg4915_1);
      }
      return { type: "string", what: `'${callee.name}'` };
    }
    if (callee.name === "accept") {
      const gives: Type = which === "UnixListener" ? this.ctx.tables().typing.blockType("UnixStream") : "void";
      const error = this.interop().socketError(signalled);
      return { type: this.ctx.tables().typing.leafFuture("accept", gives, error, signalled), what: "'accept'" };
    }
    // `read(max)` gives at most max bytes, and `write(bytes)` takes its bytes to send them all.
    if (callee.name === "read" || callee.name === "write") {
      const want = callee.name === "read" ? "i64" : this.ctx.tables().typing.arrayType("u8");
      this.ctx.expect(e.args[0]!, want);
      const given = this.ctx.value(e.args[0]!);
      const arg4934_1 = callee.name === "read" ? `'read' takes the most bytes to read as an 'i64', not '${this.typing().show(given)}'` : `'write' takes the bytes to send as a 'u8[]', like 'new TextEncoder().encode(text)', not '${this.typing().show(given)}'`;
      this.ctx.coerce(e.args[0]!, given, want, arg4934_1);
      const error = this.interop().socketError(signalled);
      return { type: this.ctx.tables().typing.leafFuture(callee.name === "read" ? "read" : "write", "void", error, signalled), what: `'${callee.name}'` };
    }
    if (callee.name === "abort") return { type: "void", what: "'abort'" };
    if (callee.name === "throwIfAborted") {
      const error = this.interop().abortError();
      this.ctx.raise(e, error, "'throwIfAborted'");
      return { type: "void", what: "'throwIfAborted'" };
    }
    if (callee.name === "close" || callee.name === "settle") return { type: "void", what: `'${callee.name}'` };
    const waited: "acquire" | "send" | "receive" = callee.name === "acquire" || callee.name === "acquireMany" ? "acquire" : callee.name === "send" ? "send" : "receive";
    const held = this.typing().rec(t).of;
    const of = this.ctx.tables().typing.lowerKeepingBrands(held);
    const error = signalled ? this.interop().abortError() : undefined;
    return { type: this.ctx.tables().typing.leafFuture(waited, of, error, signalled), what: `'${callee.name}'` };
  }

  // A stream's `shutdown(how?)`: its "write" half by default, as Node's end() half-closes, or its
  // "read" half or "both", the stream itself staying open, as Rust's TcpStream::shutdown does. A
  // literal names a half or is refused here; any other string is checked when it runs.
  /** @throws {CompileError} */
  private shutdownCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    if (this.receivers().linked(callee)) throw unsupported("optional chains calling 'shutdown'", callee);
    if (e.args.length > 1) throw new CompileError("E0504", "'shutdown' takes which half to close, \"read\", \"write\" or \"both\", or nothing for \"write\"", e.start, e.end);
    if (e.args.length === 1) {
      const arg: Ref<Expr> = e.args[0]!;
      if (arg.kind === "string" && arg.value !== "read" && arg.value !== "write" && arg.value !== "both") throw new CompileError("E0504", `'shutdown' closes "read", "write" or "both", not "${arg.value}"`, arg.start, arg.end);
      this.ctx.expect(arg, "string");
      const given = this.ctx.value(arg);
      const said = `'shutdown' takes "read", "write" or "both", not '${this.typing().show(given)}'`;
      this.ctx.coerce(arg, given, "string", said);
    }
    return { type: "void", what: "'shutdown'" };
  }

  // `localAddr()` on a listener, a stream or a UDP socket, and `peerAddr()` on a stream or a
  // connected UDP socket: the address as `{ host, port }`, or an IoError when the system has
  // none to give, as Rust's local_addr and peer_addr give an Err.
  /** @throws {CompileError} */
  private addressCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    const what = `'${callee.name}'`;
    if (this.receivers().linked(callee)) throw unsupported(`optional chains calling ${what}`, callee);
    if (e.args.length !== 0) throw new CompileError("E0504", `${what} takes no arguments`, e.start, e.end);
    const error = this.interop().ioError();
    this.ctx.raise(e, error, what);
    return { type: this.ctx.tables().typing.address(), what };
  }

  // A UdpSocket's `sendTo(bytes, host, port)`, `receiveFrom()`, `connect(host, port)`, `send(bytes)`
  // and `receive()`. Each but connect, which never waits, may take an AbortSignal last.
  /** @throws {CompileError} */
  private udpCall(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    const name = callee.name;
    const what = `'${name}'`;
    if (UDP_OPTIONS.includes(name)) return this.udpOption(e, callee);
    const count: usize | undefined = name === "sendTo" ? 3 : name === "connect" ? 2 : name === "send" ? 1 : name === "receiveFrom" || name === "receive" ? 0 : undefined;
    if (count === undefined) throw new CompileError("E0502", `'UdpSocket' has no method '${name}'; it has 'sendTo', 'receiveFrom', 'connect', 'send', 'receive', 'setBroadcast', 'setMulticastTtl', 'setMulticastLoop', 'joinMulticast', 'leaveMulticast', 'clone', 'localAddr', 'peerAddr' and 'port', and dropping it closes it`, callee.start, callee.end);
    if (this.receivers().linked(callee)) throw unsupported("optional chains calling 'UdpSocket' methods", callee);
    const signalled = name !== "connect" && e.args.length === count + 1;
    const usage = name === "sendTo" ? "the bytes, a host address and a port, like 'sendTo(bytes, \"127.0.0.1\", 8080)'" : name === "connect" ? "a host address and a port, like 'connect(\"127.0.0.1\", 8080)'" : name === "send" ? "the bytes to send" : "no arguments";
    if (e.args.length !== count && !signalled) throw new CompileError("E0504", `${what} takes ${usage}${name === "connect" ? "" : ", and may take an AbortSignal"}`, e.start, e.end);
    if (signalled) this.interop().signalArgument(e.args[e.args.length - 1]!, what);
    const sends = name === "sendTo" || name === "send";
    if (sends) {
      const bytes = this.ctx.tables().typing.arrayType("u8");
      this.ctx.expect(e.args[0]!, bytes);
      const given = this.ctx.value(e.args[0]!);
      const arg4956_1 = `${what} takes the bytes to send as a 'u8[]', like 'new TextEncoder().encode(text)', not '${this.typing().show(given)}'`;
      this.ctx.coerce(e.args[0]!, given, bytes, arg4956_1);
    }
    if (name === "sendTo" || name === "connect") {
      const at: usize = name === "sendTo" ? 1 : 0;
      this.ctx.expect(e.args[at]!, "string");
      const host = this.ctx.value(e.args[at]!);
      const arg4972_1 = `the host is a 'string' like "127.0.0.1", not '${this.typing().show(host)}'`;
      this.ctx.coerce(e.args[at]!, host, "string", arg4972_1);
      this.ctx.expect(e.args[at + 1]!, "i64");
      const port = this.ctx.value(e.args[at + 1]!);
      const arg4981_1 = `the port is an 'i64', not '${this.typing().show(port)}'`;
      this.ctx.coerce(e.args[at + 1]!, port, "i64", arg4981_1);
    }
    const method: "sendTo" | "udpConnect" | "receiveFrom" = sends ? "sendTo" : name === "connect" ? "udpConnect" : "receiveFrom";
    const gives = name === "receive" ? this.ctx.tables().typing.arrayType("u8") : "void";
    const error = this.interop().socketError(signalled);
    return { type: this.ctx.tables().typing.leafFuture(method, gives, error, signalled), what };
  }

  // A UdpSocket's options, set at once, each throwing an IoError the system gives:
  // `setBroadcast(on)`, `setMulticastTtl(hops)`, `setMulticastLoop(on)`, and
  // `joinMulticast(group, iface?)` and `leaveMulticast(group, iface?)`.
  /** @throws {CompileError} */
  private udpOption(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    const name = callee.name;
    const what = `'${name}'`;
    if (this.receivers().linked(callee)) throw unsupported("optional chains calling 'UdpSocket' methods", callee);
    const group = name === "joinMulticast" || name === "leaveMulticast";
    const want: Type = group ? "string" : name === "setMulticastTtl" ? "i64" : "boolean";
    const usage = group ? `a multicast group's address and may take the interface to use, like '${name}("239.1.2.3")'` : name === "setMulticastTtl" ? "a TTL from 0 to 255 as an 'i64'" : "a 'boolean'";
    if (group ? e.args.length < 1 || e.args.length > 2 : e.args.length !== 1) throw new CompileError("E0504", `${what} takes ${usage}`, e.start, e.end);
    for (const arg of e.args) {
      this.ctx.expect(arg, want);
      const given = this.ctx.value(arg);
      const message = `${what} takes ${usage}, not '${this.typing().show(given)}'`;
      this.ctx.coerce(arg, given, want, message);
    }
    const error = this.interop().ioError();
    this.ctx.raise(e, error, what);
    return { type: "void", what };
  }

  // A TcpStream's option, set at once, as Node's net.Socket takes them: `setNoDelay(on = true)`,
  // `setKeepAlive(on = false, initialDelay = 0)` with the delay in milliseconds, and
  // `setReadTimeout(ms)` and `setWriteTimeout(ms)`, 0 for none, after which a read or write waiting
  // that long fails with an IoError, as Rust's set_read_timeout makes it. A failure raises an IoError.
  /** @throws {CompileError} */
  private tcpOption(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    const name = callee.name;
    const what = `'${name}'`;
    if (this.receivers().linked(callee)) throw unsupported("optional chains calling 'TcpStream' methods", callee);
    const timeout = name === "setReadTimeout" || name === "setWriteTimeout";
    const wants: Type[] = timeout ? ["i64"] : name === "setKeepAlive" ? ["boolean", "i64"] : ["boolean"];
    const usage = timeout ? "the milliseconds a wait may take as an 'i64', or 0 for no limit" : name === "setKeepAlive" ? "whether to send keepalive probes and may take the milliseconds before the first, like 'setKeepAlive(true, 60000)'" : "whether to send small writes at once, like 'setNoDelay(true)', or nothing for true";
    if (e.args.length > wants.length || (timeout && e.args.length === 0)) throw new CompileError("E0504", `${what} takes ${usage}`, e.start, e.end);
    for (let i: usize = 0; i < e.args.length; i++) {
      const arg: Ref<Expr> = e.args[i]!;
      const want = wants[i]!;
      this.ctx.expect(arg, want);
      const given = this.ctx.value(arg);
      const message = `${what} takes ${usage}, not '${this.ctx.typing().show(given)}'`;
      this.ctx.coerce(arg, given, want, message);
    }
    const error = this.interop().ioError();
    this.ctx.raise(e, error, what);
    return { type: "void", what };
  }

  // `AbortSignal.timeout(ms)`: a new signal that aborts itself after ms milliseconds. And
  // `AbortSignal.any(signals)`: one that aborts with the first of them, each lent to it.
  /** @throws {CompileError} */
  signalStatic(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    if (callee.name === "any") return this.signalAny(e);
    // `AbortSignal.abort(reason?)`: a signal aborted already.
    if (callee.name === "abort") {
      if (e.args.length > 1) throw new CompileError("E0504", "'AbortSignal.abort' takes at most a reason, as in 'AbortSignal.abort(\"cancelled\")'", e.start, e.end);
      if (e.args.length > 0) this.reasonArgument(e.args[0]!, "'AbortSignal.abort'");
      return { type: this.ctx.tables().typing.blockType("AbortSignal"), what: "'AbortSignal.abort'" };
    }
    if (callee.name !== "timeout") throw new CompileError("E0502", `'AbortSignal' has no static method '${callee.name}'; it has 'timeout', 'any' and 'abort'`, callee.start, callee.end);
    // The std library's own code, its modules included, is compiled whatever main is; a sync main
    // never reaches it.
    if (!this.ctx.st.runtime && !this.interop().fromStd(e.start)) throw new CompileError("E0301", "'AbortSignal.timeout' needs the async runtime's timer, which runs when 'main' is an async function", e.start, e.end);
    if (e.args.length !== 1) throw new CompileError("E0504", "'AbortSignal.timeout' takes how many milliseconds until it aborts, like 'AbortSignal.timeout(5000)'", e.start, e.end);
    this.ctx.expect(e.args[0]!, "i64");
    const t = this.ctx.value(e.args[0]!);
    const arg4962_1 = `'AbortSignal.timeout' takes milliseconds as an 'i64', not '${this.typing().show(t)}'`;
    this.ctx.coerce(e.args[0]!, t, "i64", arg4962_1);
    return { type: this.ctx.tables().typing.blockType("AbortSignal"), what: "'AbortSignal.timeout'" };
  }

  // `signal.addEventListener("abort", f)` and `signal.onabort = f`: f runs once as the signal
  // aborts, on whichever thread aborts it, so it owns everything it uses.
  /** @throws {CompileError} */
  private abortListener(this: Mut<this>, e: Ref<Call>, callee: Ref<Extract<Expr, { kind: "member" }>>): { type: Type; what: string } {
    const handler = callee.name === ONABORT;
    const what = handler ? "'onabort'" : "'addEventListener'";
    if (this.receivers().linked(callee)) throw unsupported("optional chains calling 'AbortSignal' methods", callee);
    if (!handler) {
      const usage = "'addEventListener' takes \"abort\" and the function to run, as in 'signal.addEventListener(\"abort\", () => cleanup())'";
      if (e.args.length !== 2) throw new CompileError("E0504", usage, e.start, e.end);
      const event: Ref<Expr> = e.args[0]!;
      if (event.kind !== "string" || event.value !== "abort") throw new CompileError("E0504", `an AbortSignal only sends "abort"; ${usage}`, event.start, event.end);
      this.ctx.value(event);
    }
    const listener: Ref<Expr> = e.args[e.args.length - 1]!;
    const signature = this.ctx.tables().typing.functionType([], [], "void");
    const fn = this.ctx.tables().typing.callableType(signature);
    this.ctx.expect(listener, fn);
    const given = this.ctx.value(listener);
    const blocker = this.interop().unsent(given);
    if (blocker !== undefined) throw new CompileError("E0303", `${what} runs its function on whichever thread aborts the signal, so it must own everything it uses; it holds a '${this.ctx.typing().show(blocker)}', which may not cross to another thread; pass an owned value, or a clone`, listener.start, listener.end);
    const message = `${what} takes a function of no arguments that gives nothing, not '${this.ctx.typing().show(given)}'`;
    this.ctx.coerce(listener, given, fn, message);
    return { type: "void", what };
  }

  // An abort's reason: a string.
  /** @throws {CompileError} */
  private reasonArgument(this: Mut<this>, x: Ref<Expr>, what: string): void {
    this.ctx.expect(x, "string");
    const given = this.ctx.value(x);
    const message = `${what} takes its reason as a 'string', not '${this.ctx.typing().show(given)}'`;
    this.ctx.coerce(x, given, "string", message);
  }

  // A literal list lends each signal, as a wait's is, so 'req.signal' stays the request's.
  /** @throws {CompileError} */
  private signalAny(this: Mut<this>, e: Ref<Call>): { type: Type; what: string } {
    const example = "like 'AbortSignal.any([a, b])'";
    if (e.args.length !== 1) throw new CompileError("E0504", `'AbortSignal.any' takes one list of signals, ${example}`, e.start, e.end);
    return this.signalsOf(e.args[0]!, example);
  }

  /** @throws {CompileError} */
  private signalsOf(this: Mut<this>, list: Ref<Expr>, example: string): { type: Type; what: string } {
    const signal = this.ctx.tables().typing.blockType("AbortSignal");
    if (list.kind === "array") {
      for (const x of list.elements) {
        if (x === undefined) throw new CompileError("E0504", `'AbortSignal.any' takes its signals listed one by one, ${example}`, list.start, list.end);
        if (x.kind === "spread") throw new CompileError("E0504", `'AbortSignal.any' takes its signals listed one by one, ${example}`, x.start, x.end);
        this.interop().signalArgument(x, "'AbortSignal.any'");
      }
    } else {
      const given = this.ctx.value(list);
      const signals = this.ctx.tables().typing.arrayType(signal);
      const wanted = this.ctx.tables().typing.refType(signals, false);
      const arg5009_1 = `'AbortSignal.any' takes a list of 'AbortSignal's, not '${this.typing().show(given)}'`;
      this.ctx.coerce(list, given, wanted, arg5009_1);
    }
    return { type: signal, what: "'AbortSignal.any'" };
  }

  // `TcpListener.bind(host, port)` and `TcpStream.connect(host, port)`, and the Unix ones taking a
  // socket path: futures the async runtime's reactor completes, throwing an `IoError` when the
  // system says no. std's own `TcpListener.unix(path)` and `TcpStream.unix(path)` give a socket on a
  // path typed as TCP's, so serve and fetch share their HTTP code.
  /** @throws {CompileError} */
  // A value read and coerced to `to`.
  /** @throws {CompileError} */
  coerceValue(this: Mut<this>, e: Ref<Expr>, to: Type, message: string): void {
    const given = this.ctx.value(e);
    this.ctx.coerce(e, given, to, message);
  }

  // An array literal takes a declared element type, each element meeting it.
  /** @throws {CompileError} */
  literalArray(this: Mut<this>, e: Ref<Expr>, type: Type, to: Type): boolean {
    // Meeting a union, it takes the union's one array member, and then joins the union.
    const tr = recOf(this.typing(), to);
    let members: Type[] = [];
    if (tr !== undefined && tr.kind === "union") for (const m of tr.members) if (isArray(this.typing(), m)) members.push(m);
    if (e.kind === "array" && isArray(this.typing(), type) && members.length === 1 && this.literalArray(e, type, members[0]!)) {
      this.ctx.coerce(e, members[0]!, to, "");
      return true;
    }
    if (e.kind !== "array" || !isArray(this.typing(), type) || !isArray(this.typing(), to) || type === to) return false;
    // Each element meets the declared type afresh, replacing how it met the literal's own.
    const element = this.typing().rec(to as ArrayType).element;
    for (const x of e.elements) {
      if (x === undefined) continue;
      this.ctx.coercions().delete(x);
      const arg8628_1 = this.ctx.held().types.get(x)!;
      const arg8628_2 = `type '${this.typing().show(this.ctx.held().types.get(x)!)}' is not assignable to type '${this.typing().show(element)}'`;
      this.ctx.coerce(x, arg8628_1, element, arg8628_2);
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
    if (e.kind === "member" && !this.ctx.held().calls.has(e)) return this.rootedNow(e.object);
    if (e.kind === "index" && this.receivers().element(e)) return this.rootedNow(e.object);
    return e.kind === "this" || (e.kind === "ident" && this.ctx.lookup(e.name, undefined) !== undefined);
  }
}
