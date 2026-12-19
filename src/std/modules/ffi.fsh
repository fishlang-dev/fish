// std:ffi: ownership annotations on C declarations, giving safe wrappers that free on drop.
//
//   @frees(fclose) @c class FILE {}
//   @owns declare function fopen(path: Ptr<u8>, mode: Ptr<u8>): MutPtr<FILE>;
//   @borrows declare function fputs(s: Ptr<u8>, @borrows f: MutPtr<FILE>): i32;
//   @borrows declare function fclose(@owns f: MutPtr<FILE>): i32;
//
// `@frees(fn)` on a C type adds `Owned<Type>`, which owns a pointer to one and frees it with `fn`
// when dropped. A declared function annotated on its own, `@owns` when the pointer it returns is
// the caller's to free and `@borrows` otherwise, gets a safe wrapper named `safe` and its name in
// PascalCase (`safeFopen`), which takes the owned type for an `@owns` parameter, a borrow of it for
// a `@borrows` one, and returns the owned type, or null for a null pointer, from an `@owns`
// function. A parameter's annotation without its function's makes no wrapper.

// The marks a parameter's annotation leaves on its name, which the function's own annotation reads
// and takes off.
const FFI_OWNS = "__ffiOwns";
const FFI_BORROWS = "__ffiBorrows";

function ffiText(s: string): string {
  return s;
}

// The type a pointer type points at, by name, or "" for any other type.
function ffiPointee(t: Ref<AstType | null>): string {
  if (t === null || t.kind !== "ref" || t.args.length !== 1) return "";
  if (t.name !== "Ptr" && t.name !== "MutPtr") return "";
  const to = t.args[0].clone();
  if (to.kind !== "ref" || to.args.length > 0) return "";
  return ffiText(to.name);
}

function ffiIsMut(t: Ref<AstType | null>): boolean {
  return t !== null && t.kind === "ref" && t.name === "MutPtr";
}

function ffiRef(name: string, args: AstType[]): AstType {
  return { kind: "ref", name: name, args: args, start: 0, end: 0 };
}

function ffiParamName(p: Ref<AstParam>): string {
  if (p.pattern.kind === "ident") return ffiText(p.pattern.name);
  return "";
}

function ffiEnds(s: string, suffix: string): boolean {
  return (
    s.length >= suffix.length &&
    s.slice((s.length - suffix.length) as i64) === suffix
  );
}

function ffiSafeName(c: string): string {
  let out = "safe";
  let upper = true;
  for (let i: i64 = 0; i < (c.length as i64); i++) {
    const ch = c.slice(i, i + 1);
    if (ch === "_") {
      upper = true;
      continue;
    }
    out += upper ? ch.toUpperCase() : ch;
    upper = false;
  }
  return out;
}

// The declared function's parameter `param` marked as owned or borrowed.
function ffiMarked(
  input: AstStmt,
  param: i64,
  mark: string,
  what: string,
): AstStmt {
  let d = input;
  if (d.kind !== "declare") return d;
  let f = d.body.clone();
  if (f.kind !== "function") return d;
  let p = f.params[param as usize].clone();
  const name = ffiParamName(p);
  assert(
    name.length > 0,
    "'@" + what + "' marks a parameter written as a name",
  );
  assert(
    ffiPointee(p.type).length > 0,
    "'@" +
      what +
      "' marks a pointer to a C type, as 'MutPtr<FILE>', and '" +
      name +
      "' isn't one",
  );
  assert(
    !ffiEnds(name, FFI_OWNS) && !ffiEnds(name, FFI_BORROWS),
    "'" + name + "' is marked both '@owns' and '@borrows'",
  );
  if (p.pattern.kind === "ident") p.pattern.name = name + mark;
  f.params[param as usize] = p;
  d.body = f;
  return d;
}

// The declared function without its parameters' marks, and its safe wrapper.
function ffiWrapped(input: AstStmt, owned: boolean): Ast[] {
  let d = input;
  if (d.kind !== "declare") return [d];
  let f = d.body.clone();
  if (f.kind !== "function") return [d];
  const cName = ffiText(f.name);
  let params: AstParam[] = [];
  let args: AstExpr[] = [];
  let cleaned: AstParam[] = [];
  for (const written of f.params) {
    let p = written.clone();
    assert(
      !p.rest,
      "'" + cName + "' takes C varargs, which a safe wrapper can't pass on",
    );
    let name = ffiParamName(p);
    const t = p.type.clone();
    const pointee = ffiPointee(t);
    let kind = "";
    if (ffiEnds(name, FFI_OWNS)) {
      kind = "owns";
      name = name.slice(0, (name.length - FFI_OWNS.length) as i64);
    } else if (ffiEnds(name, FFI_BORROWS)) {
      kind = "borrows";
      name = name.slice(0, (name.length - FFI_BORROWS.length) as i64);
    }
    if (p.pattern.kind === "ident") p.pattern.name = ffiText(name);
    cleaned.push(p.clone());
    assert(
      name.length > 0,
      "'" +
        cName +
        "' has a parameter that isn't a name, which a safe wrapper can't pass on",
    );
    const v = ident(name);
    let wrapped = p.clone();
    if (kind === "") {
      const cString =
        t !== null && t.kind === "ref" && t.name === "Ptr" && pointee === "u8";
      assert(
        pointee.length === 0 || cString,
        "'" +
          name +
          "' of '" +
          cName +
          "' is a pointer; mark it '@borrows' or '@owns' so the wrapper knows who frees it",
      );
      args.push(v);
    } else {
      const owner = ffiRef("Owned" + pointee, []);
      const raw = kind === "owns" ? quote`${v}.release()` : quote`${v}.raw()`;
      args.push(
        ffiIsMut(t) || t === null ? raw : quote`${raw} as ${t.clone()}`,
      );
      wrapped.type = kind === "owns" ? owner : ffiRef("Ref", [owner]);
    }
    params.push(wrapped);
  }
  f.params = cleaned;
  d.body = f.clone();
  const call: AstExpr = {
    kind: "call",
    callee: ident(cName),
    typeArgs: [],
    args: args,
    optional: false,
    start: 0,
    end: 0,
  };
  const returns = f.returnType.clone();
  const pointee = ffiPointee(returns);
  const wrapperName = ident(ffiSafeName(cName));
  let wrapper: AstStmt = quote`function ${wrapperName.clone()}() {
    unsafe { ${call.clone()}; }
  }`;
  if (owned) {
    assert(
      pointee.length > 0,
      "'@owns' on '" +
        cName +
        "' says the pointer it returns is the caller's to free, but it doesn't return a pointer to a C type",
    );
    const owner = ffiRef("Owned" + pointee, []);
    const made = ffiIsMut(returns)
      ? ident("r")
      : quote`unsafe { ${ident("r")} as ${ffiRef("MutPtr", [ffiRef(pointee, [])])} }`;
    wrapper = quote`function ${wrapperName.clone()}(): ${owner.clone()} | null {
      const ${ident("r")} = unsafe { ${call.clone()} };
      if (unsafe { ${ident("r")}.isNull() }) return null;
      return new ${ident("Owned" + pointee)}(${made});
    }`;
  } else if (
    returns !== null &&
    !(returns.kind === "ref" && returns.name === "void")
  ) {
    wrapper = quote`function ${wrapperName.clone()}(): ${returns.clone()} {
      return unsafe { ${call} };
    }`;
  }
  if (wrapper.kind === "function") wrapper.params = params;
  return [d, wrapper];
}

// @frees(fn) on a C type's class: Owned<Type>, a pointer to one that `fn` frees when it is
// dropped. `raw()` lends the pointer, valid while the owner lives; `release()` hands it over,
// leaving nothing to free.
export macro function frees(input: AstStmt, free: AstExpr): Ast[] {
  assert(
    input.kind === "class",
    "'@frees' applies to the class of a C type, as '@frees(fclose) @c class FILE {}'",
  );
  if (input.kind !== "class") return [input];
  const name = input.name;
  assert(name !== null, "'@frees' needs a named class");
  if (name === null) return [input];
  const t = ffiRef(name, []);
  return [
    input,
    quote`class ${ident("Owned" + name)} {
    private ptr: MutPtr<${t.clone()}>;
    constructor(ptr: MutPtr<${t.clone()}>) {
      this.ptr = ptr;
    }
    raw(this: Ref<this>): MutPtr<${t.clone()}> {
      return this.ptr;
    }
    release(this: Mut<this>): MutPtr<${t.clone()}> {
      const p = this.ptr;
      this.ptr = unsafe { nullPtr<${t.clone()}>() };
      return p;
    }
    [Symbol.dispose]() {
      if (!unsafe { this.ptr.isNull() }) unsafe { ${free}(this.ptr); }
    }
  }`,
  ];
}

// @owns on a declared C function: the pointer it returns is the caller's, freed on drop through
// the type's Owned class. On a parameter: the function takes the pointer over, so the wrapper
// takes the owner and hands the pointer to C.
export macro function owns(input: AstStmt, param: i64 = -1): Ast[] {
  assert(
    input.kind === "declare" && input.body.kind === "function",
    "'@owns' applies to a C function written with 'declare function', or to one of its parameters",
  );
  if (param >= 0) return [ffiMarked(input, param, FFI_OWNS, "owns")];
  return ffiWrapped(input, true);
}

// @borrows on a declared C function: it gives nothing for the caller to free, and gets a safe
// wrapper. On a parameter: the function only uses the pointer, so the wrapper borrows the owner.
export macro function borrows(input: AstStmt, param: i64 = -1): Ast[] {
  assert(
    input.kind === "declare" && input.body.kind === "function",
    "'@borrows' applies to a C function written with 'declare function', or to one of its parameters",
  );
  if (param >= 0) return [ffiMarked(input, param, FFI_BORROWS, "borrows")];
  return ffiWrapped(input, false);
}
