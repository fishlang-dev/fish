import {
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "std:fs";
import { tmpdir } from "std:os";
import { join } from "std:path";
import { RESERVED, type Bound } from "./bindc.fsh";
import type { RustDependency } from "./manifest.fsh";
import { RUST_NAME } from "./rust.fsh";
import { manifest } from "./rustshim.fsh";

// `fishc bind rust <crate>`: a Rust crate's public functions and types as the
// `declare module "rust:<crate>"` file the shim calls them through, read from rustdoc's JSON.
// Its structs and enums become handle classes with their inherent methods; what the shim can't
// carry yet is listed with the reason.

// The oldest rustdoc JSON format read: the first with the field names below, and integer ids.
export const OLDEST_FORMAT = 42;

// The parts of rustdoc's JSON read here; the rest of each item is left out as it is parsed.
type RArgs = { angle_bracketed?: { args: { type?: RType }[] } };
type RPath = { path: string; id: i64; args: RArgs | null };
type RType = {
  primitive?: string;
  resolved_path?: RPath;
  borrowed_ref?: { is_mutable: boolean; type: RType };
  slice?: RType;
  generic?: string;
  tuple?: RType[];
};
type RGenerics = { params: { name: string }[]; where_predicates: Json[] };
type RFunction = {
  sig: { inputs: [string, RType][]; output: RType | null };
  generics: RGenerics;
  header: { is_async: boolean; is_unsafe: boolean };
};
type RTypeDecl = { generics: RGenerics; impls: i64[] };
type RImpl = {
  trait: RPath | null;
  is_negative: boolean;
  is_synthetic: boolean;
  blanket_impl: Json;
  items: i64[];
};
type RInner = {
  function?: RFunction;
  struct?: RTypeDecl;
  enum?: RTypeDecl;
  impl?: RImpl;
  module?: { items: i64[] };
  use?: { name: string; id?: i64 | null; is_glob: boolean };
  // The kinds of item only named when they are left out.
  trait?: Json;
  trait_alias?: Json;
  type_alias?: Json;
  constant?: Json;
  static?: Json;
  union?: Json;
  macro?: Json;
  proc_macro?: Json;
};
type RItem = {
  crate_id: i64;
  name?: string | null;
  visibility: Json;
  inner: RInner;
};
type RDoc = {
  root: i64;
  crate_version: string | null;
  index: Map<string, RItem>;
};

// A public item found walking the crate's modules: its id, its Fish name and its Rust path.
type Found = { id: i64; name: string; path: string };

// A Rust type bound as a class.
type Class = { id: i64; name: string; path: string };

// A function's signature as Fish writes it.
type Sig = {
  receiver: "none" | "ref" | "mut" | "own";
  params: string[];
  returns: string;
  throws: string;
};

const NUMBERS = new Set<string>([
  "i8",
  "i16",
  "i32",
  "i64",
  "u8",
  "u16",
  "u32",
  "u64",
  "isize",
  "usize",
  "f32",
  "f64",
]);

class Binder {
  index: Map<string, RItem>;
  classes: Map<i64, Class>;
  names: Set<string>;
  skipped: string[];

  constructor(index: Map<string, RItem>) {
    this.index = index;
    this.classes = new Map<i64, Class>();
    this.names = new Set<string>();
    this.skipped = [];
  }

  skip(this: Mut<this>, name: string, why: string): void {
    this.skipped.push(`${name}: ${why}`);
  }

  // The crate's public functions and types, from its root module and each public module in it,
  // nearest the root first; a `pub use` of an item of the crate finds it under the use's name.
  walk(
    this: Mut<this>,
    root: i64,
    fns: Mut<Found[]>,
    types: Mut<Found[]>,
  ): void {
    let queue: Found[] = [{ id: root, name: "", path: "" }];
    let seen = new Set<i64>([root]);
    for (let q: usize = 0; q < queue.length; q++) {
      const prefix = queue[q]!.path === "" ? "" : `${queue[q]!.path}::`;
      const m = innerOf(this.index, queue[q]!.id);
      if (m === undefined || m.module === undefined) continue;
      for (const id of m.module!.items) {
        const it = this.index.get(String(id));
        if (it === undefined || it.visibility !== "public") continue;
        let target = id;
        let name = it.name ?? "";
        const own = innerOf(this.index, id);
        if (own !== undefined && own.use !== undefined) {
          const u = own.use!;
          if (u.is_glob) {
            this.skip(
              `${prefix}${u.name}::*`,
              "glob re-exports aren't followed yet",
            );
            continue;
          }
          name = u.name;
          target = u.id ?? -1;
        }
        const t = this.index.get(String(target));
        const inner = innerOf(this.index, target);
        if (t === undefined || inner === undefined || t.crate_id !== 0) {
          this.skip(
            `${prefix}${name}`,
            "it re-exports another crate's item, which isn't bound yet",
          );
          continue;
        }
        const path = `${prefix}${name}`;
        if (inner.module !== undefined) {
          if (!seen.has(target)) queue.push({ id: target, name, path });
          seen.add(target);
        } else if (inner.struct !== undefined || inner.enum !== undefined)
          types.push({ id: target, name, path });
        else if (inner.function !== undefined)
          fns.push({ id: target, name, path });
        else
          this.skip(
            path,
            `it is a Rust ${kindOf(inner)}, which the shim doesn't carry yet`,
          );
      }
    }
  }

  // Whether a Fish declaration can take `name`, noting it taken; listing why not otherwise.
  claim(this: Mut<this>, path: string, name: string): boolean {
    if (!RUST_NAME.test(name) || RESERVED.has(name)) {
      this.skip(path, `'${name}' is a word Fish reserves`);
      return false;
    }
    if (this.names.has(name)) {
      this.skip(path, `the module already declares a '${name}'`);
      return false;
    }
    this.names.add(name);
    return true;
  }

  // A struct or enum as a handle class, when it is one Rust type Fish can move between threads.
  type(this: Mut<this>, f: Ref<Found>): void {
    const inner = innerOf(this.index, f.id)!;
    const decl = inner.struct ?? inner.enum!;
    if (decl.generics.params.length > 0) {
      this.skip(
        f.path,
        "it is generic or holds a borrow, so it has no one Rust type to box",
      );
      return;
    }
    for (const i of decl.impls) {
      const impl = innerOf(this.index, i)?.impl;
      if (
        impl !== undefined &&
        impl.is_negative &&
        impl.trait !== null &&
        lastOf(impl.trait!.path) === "Send"
      ) {
        this.skip(
          f.path,
          "it isn't Send, and Fish moves values between threads",
        );
        return;
      }
    }
    if (this.claim(f.path, f.name))
      this.classes.set(f.id, { id: f.id, name: f.name, path: f.path });
  }

  // A bound type's declaration: its inherent public methods as its constructor, statics and methods.
  classLines(this: Mut<this>, c: Ref<Class>): string[] {
    const inner = innerOf(this.index, c.id)!;
    const decl = inner.struct ?? inner.enum!;
    let members: string[] = [];
    let taken = new Set<string>();
    let constructed = false;
    for (const i of decl.impls) {
      const impl = innerOf(this.index, i)?.impl;
      if (
        impl === undefined ||
        impl.is_synthetic ||
        impl.trait !== null ||
        impl.blanket_impl !== null
      )
        continue;
      for (const m of impl.items) {
        const it = this.index.get(String(m));
        const f = innerOf(this.index, m)?.function;
        if (it === undefined || f === undefined || it.visibility !== "public")
          continue;
        const name = it.name ?? "";
        const where = `${c.name}.${name}`;
        if (
          !RUST_NAME.test(name) ||
          name === "constructor" ||
          taken.has(name)
        ) {
          this.skip(where, `'${name}' can't name a member`);
          continue;
        }
        const sig = this.signature(f, c.name);
        if (typeof sig === "string") {
          this.skip(where, sig);
          continue;
        }
        taken.add(name);
        const throws = sig.throws === "" ? "" : ` throws ${sig.throws}`;
        if (
          name === "new" &&
          !constructed &&
          sig.receiver === "none" &&
          sig.returns === c.name
        ) {
          constructed = true;
          members.push(`    constructor(${sig.params.join(", ")})${throws};`);
          continue;
        }
        let params: string[] = [];
        if (sig.receiver === "mut") params.push("this: Mut<this>");
        if (sig.receiver === "own") params.push("this: Own<this>");
        for (const p of sig.params) params.push(p);
        const head = sig.receiver === "none" ? "static " : "";
        members.push(
          `    ${head}${name}(${params.join(", ")}): ${sig.returns}${throws};`,
        );
      }
    }
    const at = c.path === c.name ? "" : `@rust(${JSON.stringify(c.path)}) `;
    return [`  ${at}export class ${c.name} {`, ...members, "  }"];
  }

  functionLine(this: Mut<this>, f: Ref<Found>): string | undefined {
    const sig = this.signature(innerOf(this.index, f.id)!.function!, "");
    if (typeof sig === "string") {
      this.skip(f.path, sig);
      return undefined;
    }
    if (!this.claim(f.path, f.name)) return undefined;
    const at = f.path === f.name ? "" : `@rust(${JSON.stringify(f.path)}) `;
    const throws = sig.throws === "" ? "" : ` throws ${sig.throws}`;
    return `  ${at}export function ${f.name}(${sig.params.join(", ")}): ${sig.returns}${throws};`;
  }

  // A function's signature in Fish, or why it can't cross; `self` names the type whose method it
  // is, or is empty.
  signature(f: Ref<RFunction>, self: string): Sig | string {
    if (f.header.is_async) return "it is async, which the shim can't call yet";
    if (f.header.is_unsafe)
      return "it is unsafe, so its caller has a contract Fish can't keep";
    if (
      f.generics.params.some((p) => !p.name.startsWith("'")) ||
      f.generics.where_predicates.length > 0
    )
      return "it is generic, so it has no one Rust function to call";
    let receiver: "none" | "ref" | "mut" | "own" = "none";
    let params: string[] = [];
    for (let k: usize = 0; k < f.sig.inputs.length; k++) {
      const name = f.sig.inputs[k]![0];
      const t: Ref<RType> = f.sig.inputs[k]![1];
      if (k === 0 && name === "self" && self !== "") {
        const r: Ref<{ is_mutable: boolean; type: RType } | undefined> =
          t.borrowed_ref;
        if (t.generic === "Self") receiver = "own";
        else if (r !== undefined && r!.type.generic === "Self")
          receiver = r!.is_mutable ? "mut" : "ref";
        else return "its receiver isn't 'self', '&self' or '&mut self'";
        continue;
      }
      const fish = this.fishType(t, false, self);
      if (fish.startsWith("!"))
        return `its parameter '${name}' is ${fish.slice(1)}`;
      const plain = RUST_NAME.test(name) && !RESERVED.has(name) && name !== "_";
      params.push(`${plain ? name : `a${params.length}`}: ${fish}`);
    }
    if (f.sig.output === null)
      return { receiver, params, returns: "void", throws: "" };
    const given: Ref<RType> = f.sig.output!;
    if (given.tuple !== undefined && given.tuple!.length === 0)
      return { receiver, params, returns: "void", throws: "" };
    const p: Ref<RPath | undefined> = given.resolved_path;
    if (
      p !== undefined &&
      lastOf(p!.path) === "Result" &&
      !this.classes.has(p!.id)
    ) {
      const args = argsOf(p!);
      if (args.length !== 2)
        return "it gives a 'Result' without its two type arguments";
      const ok: Ref<RType> = args[0]!;
      const returns =
        ok.tuple !== undefined && ok.tuple!.length === 0
          ? "void"
          : this.fishType(ok, true, self);
      if (returns.startsWith("!")) return `it gives ${returns.slice(1)}`;
      // Any other error crosses as an Error made from its Display text, but the crate's own
      // unbound types are left out, since being unbound they likely borrow.
      const err: Ref<RType> = args[1]!;
      const thrown = this.boundName(err, self);
      if (thrown !== undefined)
        return { receiver, params, returns, throws: thrown };
      const unbound =
        err.resolved_path !== undefined
          ? this.index.get(String(err.resolved_path!.id))
          : undefined;
      if (unbound !== undefined && unbound.crate_id === 0)
        return `its error '${err.resolved_path!.path}' isn't bound`;
      return { receiver, params, returns, throws: "Error" };
    }
    const returns = this.fishType(given, true, self);
    if (returns.startsWith("!")) return `it gives ${returns.slice(1)}`;
    return { receiver, params, returns, throws: "" };
  }

  // The class a type names, when it is a bound type.
  boundName(t: Ref<RType>, self: string): string | undefined {
    if (t.generic === "Self" && self !== "") return self;
    const p: Ref<RPath | undefined> = t.resolved_path;
    if (p === undefined) return undefined;
    const c = this.classes.get(p!.id);
    return c !== undefined ? c.name : undefined;
  }

  // A Rust type as the Fish type crossing as it, or why it can't cross prefixed with `!`;
  // `giving` when Rust gives it rather than takes it.
  fishType(t: Ref<RType>, giving: boolean, self: string): string {
    const bound = this.boundName(t, self);
    if (bound !== undefined) return bound;
    if (t.primitive !== undefined) {
      const p = t.primitive!;
      if (NUMBERS.has(p)) return p;
      if (p === "bool") return "boolean";
      return `!a Rust '${p}', which can't cross yet`;
    }
    if (t.generic !== undefined) return `!the type parameter '${t.generic!}'`;
    const r: Ref<{ is_mutable: boolean; type: RType } | undefined> =
      t.borrowed_ref;
    if (r !== undefined)
      return this.borrowed(r!.type, r!.is_mutable, giving, self);
    if (t.resolved_path !== undefined)
      return this.named(t.resolved_path!, giving, self);
    if (t.tuple !== undefined) return "!a tuple, which can't cross yet";
    return "!a type the shim doesn't carry, such as a pointer, a closure or a trait object";
  }

  // A type a path names that isn't bound: one of std's the shim converts.
  named(p: Ref<RPath>, giving: boolean, self: string): string {
    const it = this.index.get(String(p.id));
    if (it !== undefined && it.crate_id === 0)
      return `!'${p.path}', which isn't bound`;
    const args = argsOf(p);
    const name = lastOf(p.path);
    if (name === "String" && args.length === 0) return "string";
    if (name === "Option" && args.length === 1) {
      const inner = this.fishType(args[0]!, giving, self);
      if (inner.startsWith("!")) return inner;
      if (
        inner.endsWith(" | null") ||
        inner.startsWith("Ref<") ||
        inner.startsWith("Mut<")
      )
        return "!an Option of an Option or of a borrow, which can't cross yet";
      return `${inner} | null`;
    }
    if (name === "Vec" && args.length === 1)
      return this.array(args[0]!, giving, self);
    if (name === "Box" && args.length === 1) {
      const boxed: Ref<RType> = args[0]!;
      if (boxed.slice !== undefined)
        return this.array(boxed.slice!, giving, self);
      if (boxed.primitive === "str" && giving) return "string";
    }
    if (name === "Cow" && giving && args.some((a) => a.primitive === "str"))
      return "string";
    if (name === "Result")
      return "!a 'Result' anywhere but what a function gives";
    return `!'${p.path}', which the shim doesn't carry`;
  }

  // A borrow: of text, of a bound type, or of a slice of numbers, booleans or strings.
  borrowed(
    to: Ref<RType>,
    mutable: boolean,
    giving: boolean,
    self: string,
  ): string {
    const bound = this.boundName(to, self);
    if (bound !== undefined) {
      if (giving)
        return "!a borrow of a Rust type, which can't cross from Rust yet";
      return `${mutable ? "Mut" : "Ref"}<${bound}>`;
    }
    if (mutable)
      return "!a '&mut' borrow of anything but a Rust type, which can't cross yet";
    const p: Ref<RPath | undefined> = to.resolved_path;
    if (to.primitive === "str") return "string";
    if (p !== undefined && lastOf(p!.path) === "String") return "string";
    if (giving) return "!a borrow, which can't cross from Rust yet";
    if (to.slice !== undefined) return this.lent(to.slice!, self);
    if (p !== undefined && lastOf(p!.path) === "Vec") {
      const args = argsOf(p!);
      if (args.length === 1) return this.lent(args[0]!, self);
    }
    return "!a borrow of a type the shim doesn't carry";
  }

  // A sequence as a Fish array of numbers, booleans, strings or bound types.
  array(element: Ref<RType>, giving: boolean, self: string): string {
    if (!giving && element.borrowed_ref !== undefined)
      return "!a sequence of borrows, which Fish can't lend";
    const e = this.fishType(element, giving, self);
    if (e.startsWith("!")) return e;
    if (e.includes("[") || e.includes("|") || e.includes("<"))
      return "!a sequence of arrays, Options or borrows, which can't cross yet";
    return `${e}[]`;
  }

  // A slice lent to Rust: numbers, booleans or strings, never Rust values, which Fish boxes each.
  lent(element: Ref<RType>, self: string): string {
    if (element.borrowed_ref !== undefined)
      return "!a slice of borrows, which Fish can't lend";
    const e = this.fishType(element, false, self);
    if (e.startsWith("!")) return e;
    if (e !== "string" && e !== "boolean" && !NUMBERS.has(e))
      return "!a slice of anything but numbers, booleans or strings, which Fish can't lend";
    return `Ref<${e}[]>`;
  }
}

// An item's kind as rustdoc names it, for saying why it is left out.
function kindOf(inner: Ref<RInner>): string {
  if (inner.trait !== undefined || inner.trait_alias !== undefined)
    return "trait";
  if (inner.type_alias !== undefined) return "type alias";
  if (inner.constant !== undefined) return "constant";
  if (inner.static !== undefined) return "static";
  if (inner.union !== undefined) return "union";
  if (inner.macro !== undefined || inner.proc_macro !== undefined)
    return "macro";
  return "item";
}

// What an item is, by its id.
function innerOf(index: Ref<Map<string, RItem>>, id: i64): RInner | undefined {
  const it = index.get(String(id));
  return it !== undefined ? { ...it.inner } : undefined;
}

// A path's last name, as `String` for `std::string::String`.
function lastOf(path: string): string {
  const at = path.lastIndexOf("::");
  return at < 0 ? path : path.slice(at + 2);
}

// A path's type arguments, lifetimes left out.
function argsOf(p: Ref<RPath>): RType[] {
  let out: RType[] = [];
  if (p.args === null || p.args!.angle_bracketed === undefined) return out;
  for (const a of p.args!.angle_bracketed!.args)
    if (a.type !== undefined) out.push({ ...a.type! });
  return out;
}

// The bindings for the crate `crate`, from rustdoc's JSON of it.
/** @throws {Error | JsonError} */
export function rustBindings(json: string, crate: string): Bound {
  const format = JSON.parse<{ format_version: i64 }>(json).format_version;
  if (format < OLDEST_FORMAT)
    throw new Error(
      `rustdoc wrote its JSON in format ${format}, older than the ${OLDEST_FORMAT} fishc reads; update Rust with 'rustup update'`,
    );
  const doc = JSON.parse<RDoc>(json);
  let binder = new Binder(doc.index);
  let fns: Found[] = [];
  let types: Found[] = [];
  binder.walk(doc.root, fns, types);
  for (const t of types) binder.type(t);
  let lines: string[] = [];
  for (const t of types) {
    const c = binder.classes.get(t.id);
    if (c !== undefined && c.path === t.path)
      for (const line of binder.classLines(c)) lines.push(line);
  }
  for (const f of fns) {
    const line = binder.functionLine(f);
    if (line !== undefined) lines.push(line);
  }
  const version = doc.crate_version !== null ? ` ${doc.crate_version!}` : "";
  const source = [
    `// Generated by 'fishc bind rust' from ${crate}${version}; generate it again rather than editing it.`,
    "",
    `declare module ${JSON.stringify(`rust:${crate}`)} {`,
    ...lines,
    "}",
    "",
  ].join("\n");
  return { source, skipped: [...binder.skipped] };
}

// Documents the crate a package lists as `dependency`, from the package in `dir`, with cargo, and
// gives its bindings. rustdoc's JSON is unstable, so cargo runs with RUSTC_BOOTSTRAP=1 on the
// toolchain that builds the shim rather than needing a nightly one.
/** @throws {Error | IoError | JsonError} */
export function bindCrate(dependency: Ref<RustDependency>, dir: string): Bound {
  const cargo = Bun.which("cargo");
  if (cargo === null)
    throw new Error(
      "documenting a Rust crate needs cargo, which isn't on PATH; install Rust with rustup, from https://rustup.rs",
    );
  const temp = mkdtempSync(join(tmpdir(), "fishc-bindrust-"));
  try {
    mkdirSync(join(temp, "src"));
    writeFileSync(
      join(temp, "Cargo.toml"),
      manifest([{ dependency: { ...dependency }, dir }]),
    );
    writeFileSync(join(temp, "src", "lib.rs"), "");
    let env: { [name: string]: string } = {};
    for (const [k, v] of Object.entries(process.env) as [string, string][])
      env[k] = v;
    env.RUSTC_BOOTSTRAP = "1";
    const target = join(temp, "target");
    const run = Bun.spawnSync(
      [
        cargo,
        "rustdoc",
        "-q",
        "--lib",
        "-p",
        dependency.package ?? dependency.name,
        "--manifest-path",
        join(temp, "Cargo.toml"),
        "--target-dir",
        target,
        "--",
        "-Z",
        "unstable-options",
        "--output-format",
        "json",
      ],
      { stdout: "pipe", stderr: "pipe", env },
    );
    if (run.exitCode !== 0)
      throw new Error(
        `cargo couldn't document '${dependency.name}':\n${new TextDecoder().decode(run.stderr)}`,
      );
    const written = readdirSync(join(target, "doc")).filter((f) =>
      f.endsWith(".json"),
    );
    if (written.length !== 1)
      throw new Error(
        `cargo documented '${dependency.name}' but didn't write its JSON`,
      );
    return rustBindings(
      readFileSync(join(target, "doc", written[0]!), "utf8"),
      dependency.name,
    );
  } finally {
    rmSync(temp, { recursive: true, force: true });
  }
}
