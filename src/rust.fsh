import assert from "std:assert";
import type { ClassMember, ClassNode, Func } from "./parser.fsh";
import type { Type, Typing, RustClass } from "./typing.fsh";
import type { NodeMap } from "./nodes.fsh";

// A Rust function: its crate, its path from the crate's root, and the shim's C symbol for it.
export type RustName = { crate: string; path: string; symbol: string };

// A compilation's Rust declarations: the Rust function each function, constructor and method a
// Rust module declares names, and the Rust type of each class one declares, by its declaration;
// its type, once the checker has one, holds it too. They are kept off the AST, so a macro, which
// sees and makes AST, can't make a function or class Rust.
export type RustTables = {
  names: NodeMap<Func | ClassMember, RustName>;
  classNodes: NodeMap<ClassNode, RustClass>;
};

// The field a handle's class holds its boxed Rust value in.
export const HANDLE = "#handle";

// The Rust type a type is, when it is one.
export function rustClassOf(
  typing: Ref<Typing>,
  t: Type,
): RustClass | undefined {
  if (typeof t === "string") return undefined;
  const r = typing.recRef(t);
  return r.kind === "class" && r.rust !== undefined ? { ...r.rust } : undefined;
}

// Why a `@rust.local` value can't cross to another thread.
export const KEPT_LOCAL =
  "is a '@rust.local' Rust type, kept on the thread that made it; make it inside the task that uses it";

// The first part of a type that is a `@rust.local` Rust type.
export function localRustIn(typing: Ref<Typing>, t: Type): Type | undefined {
  for (const u of typing.partsOf(t))
    if (rustClassOf(typing, u)?.local === true) return u;
  return undefined;
}

export const RUST_NAME = /^[A-Za-z_][A-Za-z0-9_]*$/;

// A crate's name as Cargo takes it.
export const validCrate = (name: string) =>
  /^[A-Za-z_][A-Za-z0-9_-]{0,63}$/.test(name);

// A Rust function's shim symbol, from its crate and path, each part prefixed by its length so
// that no two functions share one, as `fsh_rust_4demo4util3mul` for `demo::util::mul`.
export const rustSymbol = (crate: string, path: string) =>
  `fsh_rust_${[crate.replace(/-/g, "_"), ...path.split("::")].map((p) => `${p.length}${p}`).join("")}`;

// A Rust name the shim or the IR is about to be written from, checked again there, since the
// tree it came through isn't trusted to hold only what the declarations gave.
export function trusted(name: Ref<RustName>): RustName {
  const { crate, path, symbol } = name;
  assert(
    validCrate(crate) &&
      path.split("::").every((p) => RUST_NAME.test(p)) &&
      symbol === rustSymbol(crate, path),
    `internal error: a Rust function's name isn't one a declaration gives: ${JSON.stringify(name)}`,
  );
  return { crate, path, symbol };
}

// The shim symbol of one instance of a Rust function, named `instance`: a generic one's, named
// `f#<digest>`, is its function's symbol with `_g` and the digest after it, which no plain
// function's symbol can be, since each part of those is spelled after its length.
export function rustInstanceSymbol(
  name: Ref<RustName>,
  instance: string,
): string {
  const own = trusted(name).symbol;
  const at = instance.indexOf("#");
  if (at < 0) return own;
  const suffix = instance.slice(at + 1).replace(/\./g, "_");
  assert(
    /^[A-Za-z0-9_]+$/.test(suffix),
    `internal error: a generic Rust function's instance has no digest: ${instance}`,
  );
  return `${own}_g${suffix}`;
}

// The symbol of the shim function that drops a Rust type's boxed value. No member's symbol ends
// so, since each of a symbol's parts is spelled after its length.
export const dropSymbol = (c: RustClass) =>
  `${trusted({ crate: c.crate, path: c.path, symbol: rustSymbol(c.crate, c.path) }).symbol}_drop`;

// How a Fish value crosses the Rust boundary: a number or boolean as itself, a Rust type as the
// pointer to its box, owned or lent, a string as a pointer to Fish's string, an Option as one of
// those that may be empty, and an array as its elements, owned or lent.
export type Crossing =
  | { kind: "plain"; type: Type }
  | { kind: "handle"; of: RustClass }
  | { kind: "lent"; of: RustClass; mutable: boolean }
  | { kind: "string" }
  | { kind: "option"; of: Crossing; inner: Type }
  | { kind: "array"; element: Crossing; elementType: Type; lent: boolean };

// How a type crosses as a parameter, or as what a function gives, or why it can't yet.
export function crossingOf(
  typing: Ref<Typing>,
  t: Type,
  giving: boolean,
): Crossing | string {
  if (
    t === "boolean" ||
    (typeof t === "string" &&
      t !== "void" &&
      t !== "string" &&
      t !== "null" &&
      t !== "never")
  )
    return { kind: "plain", type: t };
  if (t === "string") return { kind: "string" };
  if (typeof t === "string") return `a '${t}' can't cross the Rust boundary`;
  const rust = rustClassOf(typing, t);
  if (rust !== undefined) return { kind: "handle", of: rust };
  const r = typing.rec(t);
  // A type parameter of an instance crosses as what it stands for.
  if (r.kind === "param" && r.concrete !== undefined)
    return crossingOf(typing, r.concrete, giving);
  if (r.kind === "ref") {
    if (giving)
      return "a borrow's lifetime can't cross from Rust yet; give the value itself";
    const lent = rustClassOf(typing, r.to);
    if (lent !== undefined)
      return { kind: "lent", of: lent, mutable: r.mutable };
    const to = typeof r.to !== "string" ? typing.rec(r.to) : undefined;
    if (to?.kind === "array") {
      if (r.mutable)
        return "'Mut<T[]>' would be '&mut [T]', which can't cross yet; pass the array, which moves it";
      return arrayCrossing(typing, to.element, true);
    }
    return "only Rust types and arrays can be lent to Rust";
  }
  if (r.kind === "union") {
    const others = r.members.filter((m) => m !== "null");
    if (!r.members.includes("null") || others.length !== 1)
      return "unions other than 'T | null' can't cross the Rust boundary yet; Rust enums other than Option and Result aren't supported";
    const of = crossingOf(typing, others[0]!, giving);
    if (typeof of === "string") return of;
    if (of.kind === "lent" || of.kind === "option")
      return "an Option can't hold a borrow or another Option across the Rust boundary yet";
    return { kind: "option", of, inner: others[0]! };
  }
  if (r.kind === "array") return arrayCrossing(typing, r.element, false);
  if (r.kind === "object" && r.tuple === true)
    return "tuples can't cross the Rust boundary yet";
  if (r.kind === "map") return "maps can't cross the Rust boundary yet";
  return "it can't cross the Rust boundary yet; Rust functions take and give numbers, booleans, strings, arrays, Options of those and Rust types";
}

function arrayCrossing(
  typing: Ref<Typing>,
  element: Type,
  lent: boolean,
): Crossing | string {
  const of = crossingOf(typing, element, false);
  if (typeof of === "string") return of;
  if (of.kind === "array")
    return "arrays of arrays can't cross the Rust boundary yet";
  if (of.kind !== "plain" && of.kind !== "string" && of.kind !== "handle")
    return "an array crossing the Rust boundary holds numbers, booleans, strings or Rust types";
  if (lent && of.kind === "handle")
    return "a slice of Rust values can't be lent, since Fish holds each in its own box; pass the array, which moves them";
  return { kind: "array", element: of, elementType: element, lent };
}

// A crossing the checker allowed, which code generation trusts.
export function crossed(
  typing: Ref<Typing>,
  t: Type,
  giving = false,
): Crossing {
  const c = crossingOf(typing, t, giving);
  assert(
    typeof c !== "string",
    `internal error: a '${typing.keyOf(t)}' reached the Rust boundary: ${typeof c === "string" ? c : ""}`,
  );
  return c;
}
