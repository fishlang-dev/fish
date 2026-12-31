// gRPC over HTTP/2: messages as classes the @message macro gives protobuf encoders while
// compiling, services as interfaces @service gives a client and a server side.
declare function fsh_rt_bytes_copy(to: MutPtr<u8>, from: Ptr<u8>, n: i64): void;

// What a call's status says went wrong: its gRPC code, as GrpcStatus names them, its message,
// and any trailing metadata the server sent alongside the status.
export class GrpcError extends Error {
  code: i64;
  metadata: Map<string, string>;
  constructor(code: i64, message: string, metadata?: Map<string, string>) {
    super(message);
    this.name = "GrpcError";
    this.code = code;
    this.metadata =
      metadata !== undefined ? metadata : new Map<string, string>();
  }
}

// Metadata passed to a client or call: a record, Headers, or [name, value] pairs.
export type GrpcMetadataInit = Headers | [string, string][] | Record<string, string>;

// Options for a @service client constructor: default timeout in milliseconds and default metadata.
export type GrpcClientOptions = {
  timeout?: i64;
  metadata?: GrpcMetadataInit;
};

// Per-call options for a @service client method: timeout in milliseconds (overrides client default),
// cancellation signal, outgoing metadata, and optional callbacks for response headers and trailers.
export type GrpcCallOptions = {
  timeout?: i64;
  signal?: AbortSignal;
  metadata?: GrpcMetadataInit;
  onHeaders?: (headers: Map<string, string>) => void;
  onTrailers?: (trailers: Map<string, string>) => void;
};

function pbVarint(out: Mut<u8[]>, v: u64) {
  let left = v;
  while (left >= 128) {
    out.push(((left & 127) | 128) as u8);
    left = left >> 7;
  }
  out.push(left as u8);
}

function pbKey(out: Mut<u8[]>, field: i64, wire: i64) {
  pbVarint(out, ((field << 3) | wire) as u64);
}

// Each field's encoder writes nothing for proto3's default, unless always: an optional field
// holding one, or an element of a repeated field.
function pbInt(out: Mut<u8[]>, field: i64, v: i64, always: boolean) {
  if (v === 0 && !always) return;
  pbKey(out, field, 0);
  pbVarint(out, v as u64);
}

function pbUint(out: Mut<u8[]>, field: i64, v: u64, always: boolean) {
  if (v === 0 && !always) return;
  pbKey(out, field, 0);
  pbVarint(out, v);
}

function pbBool(out: Mut<u8[]>, field: i64, v: boolean, always: boolean) {
  if (!v && !always) return;
  pbKey(out, field, 0);
  out.push(v ? 1 : 0);
}

function pbDouble(out: Mut<u8[]>, field: i64, v: f64, always: boolean) {
  if (v === 0 && !always) return;
  pbKey(out, field, 1);
  let bits: u64 = 0;
  unsafe {
    fsh_rt_bytes_copy(mutPtrOf(bits) as MutPtr<u8>, ptrOf(v) as Ptr<u8>, 8);
  }
  for (let i: u64 = 0; i < 8; i++) out.push(((bits >> (i * 8)) & 255) as u8);
}

function pbFloat(out: Mut<u8[]>, field: i64, v: f32, always: boolean) {
  if (v === 0 && !always) return;
  pbKey(out, field, 5);
  let bits: u32 = 0;
  unsafe {
    fsh_rt_bytes_copy(mutPtrOf(bits) as MutPtr<u8>, ptrOf(v) as Ptr<u8>, 4);
  }
  for (let i: u32 = 0; i < 4; i++) out.push(((bits >> (i * 8)) & 255) as u8);
}

function pbBytes(out: Mut<u8[]>, field: i64, v: Ref<u8[]>, always: boolean) {
  if (v.length === 0 && !always) return;
  pbKey(out, field, 2);
  pbVarint(out, v.length as u64);
  for (const b of v) out.push(b);
}

function pbString(out: Mut<u8[]>, field: i64, v: string, always: boolean) {
  if (v.length === 0 && !always) return;
  const bytes = new TextEncoder().encode(v);
  pbBytes(out, field, bytes, true);
}

// Reads a message's fields in order, each a key, then its value as its wire type gives it.
class PbReader {
  bytes: u8[];
  at: usize = 0;

  constructor(bytes: u8[]) {
    this.bytes = bytes;
  }

  more(this: Ref<this>): boolean {
    return this.at < this.bytes.length;
  }

  varint(this: Mut<this>): u64 throws GrpcError {
    let v: u64 = 0;
    let shift: u64 = 0;
    while (true) {
      if (this.at >= this.bytes.length || shift > 63)
        throw new GrpcError(13, "a protobuf varint runs past the message");
      const b = this.bytes[this.at] as u64;
      this.at += 1;
      v = v | ((b & 127) << shift);
      shift += 7;
      if ((b & 128) === 0) return v;
    }
  }

  int64(this: Mut<this>): i64 throws GrpcError {
    return this.varint() as i64;
  }

  bool(this: Mut<this>): boolean throws GrpcError {
    return this.varint() !== 0;
  }

  fixed(this: Mut<this>, n: usize): u64 throws GrpcError {
    if (n > this.bytes.length - this.at)
      throw new GrpcError(
        13,
        "a protobuf fixed-width value runs past the message",
      );
    let v: u64 = 0;
    for (let i: usize = 0; i < n; i++)
      v = v | ((this.bytes[this.at + i] as u64) << ((i * 8) as u64));
    this.at += n;
    return v;
  }

  double(this: Mut<this>): f64 throws GrpcError {
    const bits = this.fixed(8);
    let x: f64 = 0;
    unsafe {
      fsh_rt_bytes_copy(mutPtrOf(x) as MutPtr<u8>, ptrOf(bits) as Ptr<u8>, 8);
    }
    return x;
  }

  float(this: Mut<this>): f32 throws GrpcError {
    const bits = this.fixed(4) as u32;
    let x: f32 = 0;
    unsafe {
      fsh_rt_bytes_copy(mutPtrOf(x) as MutPtr<u8>, ptrOf(bits) as Ptr<u8>, 4);
    }
    return x;
  }

  bytesField(this: Mut<this>): u8[] throws GrpcError {
    const n = this.varint() as usize;
    // Compared without adding: the length is the sender's and can be near the u64 maximum.
    if (n > this.bytes.length - this.at)
      throw new GrpcError(
        13,
        "a protobuf length-delimited value runs past the message",
      );
    const out = this.bytes.slice(this.at as i64, (this.at + n) as i64);
    this.at += n;
    return out;
  }

  string(this: Mut<this>): string throws GrpcError {
    return new TextDecoder().decode(this.bytesField());
  }

  pb_u64(this: Mut<this>): u64 throws GrpcError {
    return this.varint();
  }
  pb_u32(this: Mut<this>): u32 throws GrpcError {
    return this.varint() as u32;
  }
  pb_u16(this: Mut<this>): u16 throws GrpcError {
    return this.varint() as u16;
  }
  pb_u8(this: Mut<this>): u8 throws GrpcError {
    return this.varint() as u8;
  }
  pb_i64(this: Mut<this>): i64 throws GrpcError {
    return this.varint() as i64;
  }
  pb_i32(this: Mut<this>): i32 throws GrpcError {
    return this.varint() as i64 as i32;
  }
  pb_i16(this: Mut<this>): i16 throws GrpcError {
    return this.varint() as i64 as i16;
  }
  pb_i8(this: Mut<this>): i8 throws GrpcError {
    return this.varint() as i64 as i8;
  }
  pb_bool(this: Mut<this>): boolean throws GrpcError {
    return this.varint() !== 0;
  }
  pb_f64(this: Mut<this>): f64 throws GrpcError {
    return this.double();
  }
  pb_f32(this: Mut<this>): f32 throws GrpcError {
    return this.float();
  }
  pb_string(this: Mut<this>): string throws GrpcError {
    return this.string();
  }
  pb_bytesField(this: Mut<this>): u8[] throws GrpcError {
    return this.bytesField();
  }

  // A length-delimited value read as a message of its own.
  sub(this: Mut<this>): PbReader throws GrpcError {
    return new PbReader(this.bytesField());
  }

  // Passes over a field this side doesn't know, as protobuf's readers do.
  skip(this: Mut<this>, wire: i64) throws GrpcError {
    if (wire === 0) this.varint();
    else if (wire === 1) this.fixed(8);
    else if (wire === 2) this.bytesField();
    else if (wire === 5) this.fixed(4);
    else
      throw new GrpcError(
        13,
        "a protobuf field has wire type " +
          String(wire) +
          ", which proto3 doesn't use",
      );
  }
}

// How a field's type is sent: its scalar's reader method, or "message" with the class's name, and
// whether it repeats or is optional.
type PbShape = {
  kind: string;
  name: string;
  repeated: boolean;
  optional: boolean;
};

function pbScalar(name: string): boolean {
  return (
    name === "i64" ||
    name === "i32" ||
    name === "i16" ||
    name === "i8" ||
    name === "u64" ||
    name === "u32" ||
    name === "u16" ||
    name === "u8" ||
    name === "boolean" ||
    name === "f64" ||
    name === "number" ||
    name === "f32" ||
    name === "string"
  );
}

function pbShapeOf(t: Ref<AstType>, field: string): PbShape {
  if (t.kind === "union" && t.types.length === 2) {
    let inner: PbShape | null = null;
    let nulls = 0;
    for (const u of t.types) {
      if (pbIsNull(u)) nulls++;
      else inner = pbShapeOf(u, field);
    }
    if (nulls === 1 && inner !== null && !inner.repeated && !inner.optional)
      return {
        kind: inner.kind,
        name: inner.name,
        repeated: false,
        optional: true,
      };
  }
  if (t.kind === "array") {
    const e = t.element.clone();
    if (e.kind === "ref" && e.name === "u8")
      return { kind: "bytes", name: "", repeated: false, optional: false };
    const inner = pbShapeOf(e, field);
    if (!inner.repeated && !inner.optional)
      return {
        kind: inner.kind,
        name: inner.name,
        repeated: true,
        optional: false,
      };
  }
  if (t.kind === "ref" && t.args.length === 0) {
    if (pbScalar(t.name))
      return { kind: t.name, name: "", repeated: false, optional: false };
    return { kind: "message", name: t.name, repeated: false, optional: false };
  }
  assert(
    false,
    "'" +
      field +
      "' has a type protobuf can't carry: a message's fields are sized numbers, booleans, strings, u8[], other messages, arrays of these, or one of these or null",
  );
  return { kind: "", name: "", repeated: false, optional: false };
}

function pbIsNull(t: Ref<AstType>): boolean {
  if (t.kind === "ref") return t.name === "null" || t.name === "undefined";
  if (t.kind === "literal") return t.value.kind === "null";
  return false;
}

function pbNumber(n: i64): AstExpr {
  return { kind: "int", value: n, start: 0, end: 0 };
}

function pbFlag(b: boolean): AstExpr {
  return { kind: "bool", value: b, start: 0, end: 0 };
}

// The statement writing one value of a field.
function pbWriteOne(
  shape: Ref<PbShape>,
  n: i64,
  value: AstExpr,
  always: boolean,
): AstStmt {
  const num = pbNumber(n);
  const all = pbFlag(always);
  const k = shape.kind;
  if (k === "i64" || k === "i32" || k === "i16" || k === "i8")
    return quote`pbInt(${ident("pbOut")}, ${num}, ${value} as i64, ${all});`;
  if (k === "u64" || k === "u32" || k === "u16" || k === "u8")
    return quote`pbUint(${ident("pbOut")}, ${num}, ${value} as u64, ${all});`;
  if (k === "boolean")
    return quote`pbBool(${ident("pbOut")}, ${num}, ${value}, ${all});`;
  if (k === "f64" || k === "number")
    return quote`pbDouble(${ident("pbOut")}, ${num}, ${value} as f64, ${all});`;
  if (k === "f32")
    return quote`pbFloat(${ident("pbOut")}, ${num}, ${value}, ${all});`;
  if (k === "string")
    return quote`pbString(${ident("pbOut")}, ${num}, ${value}, ${all});`;
  if (k === "bytes")
    return quote`pbBytes(${ident("pbOut")}, ${num}, ${value}, ${all});`;
  return quote`{ let inner: u8[] = []; ${value}.__pbWrite(inner); pbBytes(${ident("pbOut")}, ${num}, inner, ${all}); }`;
}

// The expression reading one value of a field from reader r.
function pbReadOne(shape: Ref<PbShape>, r: string): AstExpr {
  const k = shape.kind;
  const reader = ident(r);
  if (k === "message")
    return quote`${ident(shape.name)}.__pbRead(${reader}.sub())`;
  const method =
    k === "boolean"
      ? "bool"
      : k === "number"
        ? "f64"
        : k === "bytes"
          ? "bytesField"
          : k === "string"
            ? "string"
            : k;
  return quote`${reader}.${ident("pb_" + method)}()`;
}

// @message: the class becomes a protobuf message, its fields numbered 1, 2, 3 in the order they
// are declared, or as an @field(n) on one says, with toBinary() and fromBinary(bytes).
export macro function message(input: AstStmt): AstStmt {
  let c = input;
  assert(
    c.kind === "class",
    "'@message' applies to a class, whose fields are the message's",
  );
  if (c.kind !== "class") return c;
  const className = c.name;
  assert(className !== null, "'@message' needs a named class");
  if (className === null) return c;
  // The numbers @field pinned, by field name.
  let pinnedNames: string[] = [];
  let pinnedNumbers: i64[] = [];
  let kept: AstClassMember[] = [];
  for (const m of c.members) {
    if (
      m.kind === "field" &&
      typeof m.name === "string" &&
      m.name.startsWith("__pbField_")
    ) {
      const v = m.init.clone();
      if (v !== null && v.kind === "int") {
        pinnedNames.push(m.name.slice(10));
        pinnedNumbers.push(v.value);
      }
      continue;
    }
    kept.push(m.clone());
  }
  let writes: AstStmt[] = [];
  let reads: AstStmt[] = [];
  let next: i64 = 1;
  let used: i64[] = [];
  for (const m of kept) {
    if (m.kind !== "field" || m.modifiers.length > 0) continue;
    if (typeof m.name !== "string") continue;
    const name = pbText(m.name);
    const t = m.type.clone();
    assert(
      t !== null,
      "'" + name + "' needs a written type for '@message' to encode it",
    );
    if (t === null) continue;
    assert(
      m.init !== null || m.optional,
      "'" +
        name +
        "' needs a default value, as 'fromBinary' starts each field at its default",
    );
    let n = next;
    for (let i: usize = 0; i < pinnedNames.length; i++)
      if (pinnedNames[i] === name) n = pinnedNumbers[i];
    assert(
      !pbHas(used, n),
      "two fields of '" + className + "' have the number " + String(n),
    );
    used.push(n);
    next = n + 1;
    const shape = pbShapeOf(t, name);
    const f = ident(name);
    const num = pbNumber(n);
    if (shape.repeated) {
      writes.push(
        quote`for (const ${ident("pbX")} of this.${f.clone()}) ${pbWriteOne(shape, n, ident("pbX"), true)}`,
      );
      const packable =
        shape.kind !== "string" &&
        shape.kind !== "bytes" &&
        shape.kind !== "message";
      if (packable)
        reads.push(
          quote`if (${ident("pbField")} === ${num.clone()} && ${ident("pbWire")} === 2) { let ${ident("pbPacked")} = ${ident("pbR")}.sub(); while (${ident("pbPacked")}.more()) ${ident("pbM")}.${f.clone()}.push(${pbReadOne(shape, "pbPacked")}); continue; }`,
        );
      reads.push(
        quote`if (${ident("pbField")} === ${num.clone()}) { ${ident("pbM")}.${f.clone()}.push(${pbReadOne(shape, "pbR")}); continue; }`,
      );
    } else if (shape.optional) {
      const one = pbWriteOne(shape, n, quote`this.${f.clone()}`, true);
      writes.push(quote`if (this.${f.clone()} !== null) ${one}`);
      reads.push(
        quote`if (${ident("pbField")} === ${num.clone()}) { ${ident("pbM")}.${f.clone()} = ${pbReadOne(shape, "pbR")}; continue; }`,
      );
    } else {
      writes.push(pbWriteOne(shape, n, quote`this.${f.clone()}`, false));
      reads.push(
        quote`if (${ident("pbField")} === ${num.clone()}) { ${ident("pbM")}.${f.clone()} = ${pbReadOne(shape, "pbR")}; continue; }`,
      );
    }
  }
  const self = ident(className);
  const selfType: AstType = {
    kind: "ref",
    name: className,
    args: [],
    start: 0,
    end: 0,
  };
  const k = quote`class X {
    __pbWrite(this: Ref<this>, ${ident("pbOut")}: Mut<u8[]>) {}
    static __pbRead(reader: PbReader): ${selfType.clone()} throws GrpcError {
      let ${ident("pbR")} = reader;
      let ${ident("pbM")} = new ${self.clone()}();
      while (${ident("pbR")}.more()) {
        const key = ${ident("pbR")}.pb_u64() as i64;
        const ${ident("pbField")} = key >> 3;
        const ${ident("pbWire")} = key & 7;
        ${ident("pbR")}.skip(${ident("pbWire")});
      }
      return ${ident("pbM")};
    }
    toBinary(this: Ref<this>): u8[] {
      let out: u8[] = [];
      this.__pbWrite(out);
      return out;
    }
    static fromBinary(bytes: u8[]): ${selfType.clone()} throws GrpcError {
      return ${self.clone()}.__pbRead(new PbReader(bytes));
    }
    static __pbTry(bytes: u8[]): ${selfType.clone()} | GrpcError {
      try {
        return ${self.clone()}.fromBinary(bytes);
      } catch (e) {
        return e;
      }
    }
  }`;
  if (k.kind === "class") {
    for (const member of k.members) {
      let made = member.clone();
      if (
        made.kind === "method" &&
        typeof made.name === "string" &&
        made.name === "__pbWrite"
      )
        made.body = writes.clone();
      if (
        made.kind === "method" &&
        typeof made.name === "string" &&
        made.name === "__pbRead" &&
        made.body !== null
      ) {
        let body = made.body.clone();
        let loop = body[2].clone();
        if (loop.kind === "while") {
          let inner: AstStmt[] = [
            loop.body[0].clone(),
            loop.body[1].clone(),
            loop.body[2].clone(),
          ];
          for (const s of reads) inner.push(s.clone());
          inner.push(loop.body[3].clone());
          loop.body = inner;
        }
        body[2] = loop;
        made.body = body;
      }
      kept.push(made);
    }
  }
  c.members = kept;
  return c;
}

// @field(n) on a message's field: its number on the wire, which stays as fields are added around it.
export macro function field(input: AstStmt, member: usize, n: i64): AstStmt {
  let c = input;
  if (c.kind === "class") {
    const f = c.members[member].clone();
    if (f.kind === "field" && typeof f.name === "string") {
      assert(
        n >= 1 && n <= 536870911 && (n < 19000 || n > 19999),
        "a protobuf field number is 1 to 536870911, outside 19000 to 19999, not " +
          String(n),
      );
      const num = pbNumber(n);
      const k = quote`class X { static ${ident("__pbField_" + f.name)} = ${num}; }`;
      if (k.kind === "class") c.members.push(k.members[0].clone());
    }
  }
  return c;
}

function pbText(s: string): string {
  return s;
}

function pbHas(xs: Ref<i64[]>, n: i64): boolean {
  for (const x of xs) if (x === n) return true;
  return false;
}

// A service's methods as a server runs them: its full name, as "helloworld.Greeter", and a call
// giving each reply of a method, by its name, to a request's bytes and call context, or the error
// that ended it.
export type GrpcCall = (
  method: string,
  body: u8[],
  ctx: GrpcContext,
) => Dyn<AsyncGenerator<u8[] | GrpcError>>;
export type GrpcService = { name: string; call: GrpcCall };

function grpcPascal(name: string): string {
  return name.slice(0, 1).toUpperCase() + name.slice(1);
}

function grpcTypeOf(t: Ref<AstType>, what: string): AstType {
  assert(
    t.kind === "ref" && t.args.length === 0,
    what + " is a '@message' class, named",
  );
  return t.clone();
}

function grpcIsContextType(t: Ref<AstType>): boolean {
  if (t.kind === "ref" && t.name === "GrpcContext" && t.args.length === 0)
    return true;
  if (t.kind === "ref" && t.name === "Ref" && t.args.length === 1)
    return grpcIsContextType(t.args[0]);
  return false;
}

// The class a method returns from, unwrapped from its Promise or AsyncGenerator, whether it
// streams, whether its reply may be a GrpcError, and whether it accepts a GrpcContext parameter.
type GrpcMethod = {
  name: string;
  request: AstType;
  reply: AstType;
  streams: boolean;
  failing: boolean;
  hasContext: boolean;
};

function grpcMethodOf(m: Ref<AstTypeMember>, service: string): GrpcMethod {
  assert(
    m.kind === "method",
    "a '@service' interface holds methods only, and '" +
      service +
      "' holds something else",
  );
  let out: GrpcMethod = {
    name: "",
    request: { kind: "ref", name: "", args: [], start: 0, end: 0 },
    reply: { kind: "ref", name: "", args: [], start: 0, end: 0 },
    streams: false,
    failing: false,
    hasContext: false,
  };
  if (m.kind !== "method") return out;
  if (typeof m.name !== "string") return out;
  const name = pbText(m.name);
  assert(
    m.params.length === 1 || m.params.length === 2,
    "'" +
      name +
      "' takes one request message and an optional GrpcContext, as a gRPC method does",
  );
  const p = m.params[0].type.clone();
  assert(p !== null, "'" + name + "' needs its request's type written");
  if (p === null) return out;
  let hasContext = false;
  if (m.params.length === 2) {
    const p2 = m.params[1].type.clone();
    assert(
      p2 !== null && grpcIsContextType(p2),
      "'" + name + "''s second parameter must be GrpcContext",
    );
    hasContext = true;
  }
  const r = m.returns.clone();
  assert(
    r !== null &&
      r.kind === "ref" &&
      (r.name === "Promise" || r.name === "AsyncGenerator") &&
      r.args.length === 1,
    "'" +
      name +
      "' returns a Promise of its reply message, or an AsyncGenerator of them to stream",
  );
  const given = r.args[0].clone();
  let reply = given.clone();
  let failing = false;
  if (given.kind === "union" && given.types.length === 2) {
    for (const u of given.types) {
      if (u.kind === "ref" && u.name === "GrpcError") failing = true;
      else reply = u.clone();
    }
  }
  return {
    name: name,
    request: grpcTypeOf(p, "'" + name + "''s request"),
    reply: grpcTypeOf(reply, "'" + name + "''s reply"),
    streams: r.name === "AsyncGenerator",
    failing: failing,
    hasContext: hasContext,
  };
}

// A reply as the bytes sent, or the GrpcError it is when the method may give one.
function grpcEncoded(failing: boolean, value: AstExpr): AstExpr {
  if (failing)
    return quote`${value.clone()} instanceof GrpcError ? ${value.clone()} : ${value}.toBinary()`;
  return quote`${value}.toBinary()`;
}

function grpcTypeName(t: Ref<AstType>): string {
  if (t.kind === "ref") return pbText(t.name);
  return "";
}

// @service("helloworld.Greeter") on an interface of gRPC methods, each taking a request message
// (and an optional GrpcContext) and giving a Promise of a reply, or an AsyncGenerator of replies
// for a server stream. It adds <Name>Client, whose methods call a server at a URL with optional
// GrpcCallOptions, and <name>Service(impl), the service for a GrpcServer to run on impl.
export macro function service(input: AstStmt, fullName: string): Ast[] {
  assert(
    input.kind === "interface",
    "'@service' applies to an interface of the service's methods",
  );
  if (input.kind !== "interface") return [input];
  const name = pbText(input.name);
  let methods: GrpcMethod[] = [];
  for (const m of input.members) methods.push(grpcMethodOf(m, name));
  const client = ident(name + "Client");
  const serviceFn = ident(
    name.slice(0, 1).toLowerCase() + name.slice(1) + "Service",
  );
  const callFn = ident("__grpcCall" + name);
  const iface: AstType = {
    kind: "ref",
    name: name,
    args: [],
    start: 0,
    end: 0,
  };
  const full: AstExpr = { kind: "string", value: fullName, start: 0, end: 0 };
  let members: AstClassMember[] = [];
  let calls: AstStmt[] = [];
  for (const m of methods) {
    const path: AstExpr = {
      kind: "string",
      value: "/" + fullName + "/" + grpcPascal(m.name),
      start: 0,
      end: 0,
    };
    const wire: AstExpr = {
      kind: "string",
      value: grpcPascal(m.name),
      start: 0,
      end: 0,
    };
    const method = ident(m.name);
    const replyClass = ident(grpcTypeName(m.reply));
    const requestClass = ident(grpcTypeName(m.request));
    let made: AstStmt = quote`class X {}`;
    let call: AstStmt = quote`{}`;
    const invokeExpr = m.hasContext
      ? quote`${ident("grpcImpl")}.${method.clone()}(request, ${ident("grpcCtx")})`
      : quote`${ident("grpcImpl")}.${method.clone()}(request)`;
    if (m.streams) {
      made = quote`class X {
        async *${method.clone()}(this: Ref<this>, request: Ref<${m.request.clone()}>, options?: GrpcCallOptions): AsyncGenerator<${m.reply.clone()}> throws GrpcError | IoError | AbortError {
          for await (const bytes of grpcServerStream(this.url, ${path.clone()}, request.toBinary(), this.#state.clone(), options))
            yield ${replyClass.clone()}.fromBinary(bytes);
        }
      }`;
      call = quote`if (${ident("grpcMethod")} === ${wire.clone()}) {
        const request = ${requestClass.clone()}.__pbTry(${ident("grpcBody")});
        if (request instanceof GrpcError) {
          yield request;
          return;
        }
        let replies = ${invokeExpr};
        while (true) {
          const r = await replies.next();
          if (r.done !== false) return;
          const item: u8[] | GrpcError = ${grpcEncoded(m.failing, quote`r.value`)};
          const stop = item instanceof GrpcError;
          yield item;
          if (stop) return;
        }
      }`;
    } else {
      made = quote`class X {
        async ${method.clone()}(this: Ref<this>, request: Ref<${m.request.clone()}>, options?: GrpcCallOptions): Promise<${m.reply.clone()}> throws GrpcError | IoError | AbortError {
          const bytes = await grpcUnary(this.url, ${path.clone()}, request.toBinary(), this.#state, options);
          return ${replyClass.clone()}.fromBinary(bytes);
        }
      }`;
      call = quote`if (${ident("grpcMethod")} === ${wire.clone()}) {
        const request = ${requestClass.clone()}.__pbTry(${ident("grpcBody")});
        if (request instanceof GrpcError) {
          yield request;
          return;
        }
        const answered = await ${invokeExpr};
        const reply: u8[] | GrpcError = ${grpcEncoded(m.failing, quote`answered`)};
        yield reply;
        return;
      }`;
    }
    if (made.kind === "class") members.push(made.members[0].clone());
    calls.push(call);
  }
  let clientClass = quote`export class ${client.clone()} {
    url: string;
    timeout: i64 | null;
    #state: GrpcClientState;
    constructor(url: string, options?: GrpcClientOptions) {
      const state = new GrpcClientState(options);
      this.url = url;
      this.timeout = state.timeout();
      this.#state = state;
    }
    lastHeaders(this: Ref<this>): Map<string, string> {
      return this.#state.lastHeaders();
    }
    lastTrailers(this: Ref<this>): Map<string, string> {
      return this.#state.lastTrailers();
    }
  }`;
  if (clientClass.kind === "export") {
    let d = clientClass.body.clone();
    if (d.kind === "class") {
      for (const m of members) d.members.push(m.clone());
      clientClass.body = d;
    }
  }
  const serviceDecl = quote`export function ${serviceFn}(impl: ${iface.clone()}): GrpcService {
    return { name: ${full}, call: (method: string, body: u8[], ctx: GrpcContext): Dyn<AsyncGenerator<u8[] | GrpcError>> => ${callFn.clone()}(impl.clone(), method, body, ctx) };
  }`;
  let callDecl = quote`async function* ${callFn.clone()}(${ident("grpcImpl")}: ${iface.clone()}, ${ident("grpcMethod")}: string, ${ident("grpcBody")}: u8[], ${ident("grpcCtx")}: GrpcContext): AsyncGenerator<u8[] | GrpcError> {
    yield new GrpcError(12, "the service has no method " + ${ident("grpcMethod")});
  }`;
  if (callDecl.kind === "function" && callDecl.body !== null) {
    let body: AstStmt[] = [];
    for (const s of calls) body.push(s.clone());
    for (const s of callDecl.body) body.push(s.clone());
    callDecl.body = body;
  }
  return [input, clientClass, serviceDecl, callDecl];
}

// GrpcError's codes, as gRPC numbers them.
export const GrpcStatus = {
  OK: 0,
  CANCELLED: 1,
  UNKNOWN: 2,
  INVALID_ARGUMENT: 3,
  DEADLINE_EXCEEDED: 4,
  NOT_FOUND: 5,
  ALREADY_EXISTS: 6,
  PERMISSION_DENIED: 7,
  RESOURCE_EXHAUSTED: 8,
  FAILED_PRECONDITION: 9,
  ABORTED: 10,
  OUT_OF_RANGE: 11,
  UNIMPLEMENTED: 12,
  INTERNAL: 13,
  UNAVAILABLE: 14,
  DATA_LOSS: 15,
  UNAUTHENTICATED: 16,
};

// A message as gRPC frames it: uncompressed, its length, then its bytes.
function grpcFrame(message: Ref<u8[]>): u8[] {
  let out: u8[] = [0 as u8];
  const n = message.length as i64;
  out.push(((n >> 24) & 255) as u8);
  out.push(((n >> 16) & 255) as u8);
  out.push(((n >> 8) & 255) as u8);
  out.push((n & 255) as u8);
  for (const b of message) out.push(b);
  return out;
}

// The messages a body holds, or why it can't be read: compression isn't offered, so a
// compressed message is refused.
function grpcFrames(body: Ref<u8[]>): u8[][] | GrpcError {
  let out: u8[][] = [];
  let at: usize = 0;
  while (at < body.length) {
    if (at + 5 > body.length)
      return new GrpcError(13, "a gRPC message's frame is cut short");
    if (body[at] !== 0)
      return new GrpcError(12, "compressed gRPC messages aren't supported");
    const n = (((body[at + 1] as i64) << 24) |
      ((body[at + 2] as i64) << 16) |
      ((body[at + 3] as i64) << 8) |
      (body[at + 4] as i64)) as usize;
    if (at + 5 + n > body.length)
      return new GrpcError(13, "a gRPC message is cut short");
    out.push(body.slice((at + 5) as i64, (at + 5 + n) as i64));
    at += 5 + n;
  }
  return out;
}

// grpc-message's text, percent-decoded as gRPC sends it.
function grpcUnescape(text: string): string {
  const bytes = new TextEncoder().encode(text);
  let out: u8[] = [];
  let i: usize = 0;
  while (i < bytes.length) {
    if (bytes[i] === 37 && i + 2 < bytes.length) {
      const n = parseInt(
        new TextDecoder().decode(bytes.slice((i + 1) as i64, (i + 3) as i64)),
        16,
      );
      if (n !== null) {
        out.push(n as u8);
        i += 3;
        continue;
      }
    }
    out.push(bytes[i]);
    i += 1;
  }
  return new TextDecoder().decode(out);
}

// grpc-message's text percent-encoded, past printable ASCII and '%'.
function grpcEscape(text: string): string {
  const digits = "0123456789ABCDEF";
  let out = "";
  for (const b of new TextEncoder().encode(text)) {
    if (b >= 32 && b <= 126 && b !== 37) out += String.fromCharCode(b as u16);
    else out += "%" + digits[(b >> 4) as usize] + digits[(b & 15) as usize];
  }
  return out;
}

// Maximum 8-digit positive integer allowed by the gRPC HTTP/2 grpc-timeout spec.
const GRPC_TIMEOUT_MAX_DIGITS: i64 = 99999999;
const GRPC_TIMEOUT_MAX_MS: i64 = GRPC_TIMEOUT_MAX_DIGITS * 3600000;

// Formats a timeout in milliseconds as a gRPC HTTP/2 grpc-timeout header value
// (at most 8 ASCII digits followed by H, M, S, m, u, or n).
export function grpcFormatTimeout(ms: i64): string {
  if (ms <= 0) return "0m";
  if (ms >= GRPC_TIMEOUT_MAX_MS) return "99999999H";
  if (ms <= GRPC_TIMEOUT_MAX_DIGITS) return String(ms) + "m";
  const secs = (ms + 999) / 1000;
  if (secs <= GRPC_TIMEOUT_MAX_DIGITS) return String(secs) + "S";
  const mins = (secs + 59) / 60;
  if (mins <= GRPC_TIMEOUT_MAX_DIGITS) return String(mins) + "M";
  let hrs = (mins + 59) / 60;
  if (hrs > GRPC_TIMEOUT_MAX_DIGITS) hrs = GRPC_TIMEOUT_MAX_DIGITS;
  return String(hrs) + "H";
}

// Parses a gRPC HTTP/2 grpc-timeout header value into milliseconds, or null if malformed.
// Enforces the spec's 1..8 digit bound so unit scaling cannot overflow i64.
export function grpcParseTimeout(value: string): i64 | null {
  const bytes = new TextEncoder().encode(value);
  if (bytes.length < 2 || bytes.length > 9) return null;
  const unit = bytes[bytes.length - 1];
  let n: i64 = 0;
  for (let i: usize = 0; i < bytes.length - 1; i++) {
    const b = bytes[i];
    if (b < 48 || b > 57) return null;
    n = n * 10 + ((b - 48) as i64);
  }
  // 'H' = 72, 'M' = 77, 'S' = 83, 'm' = 109, 'u' = 117, 'n' = 110
  if (unit === 72) return n * 3600000;
  if (unit === 77) return n * 60000;
  if (unit === 83) return n * 1000;
  if (unit === 109) return n;
  if (unit === 117) return n === 0 ? 0 : (n + 999) / 1000;
  if (unit === 110) return n === 0 ? 0 : (n + 999999) / 1000000;
  return null;
}

// Reserved transport and gRPC protocol headers that user metadata cannot overwrite.
function grpcIsReservedHeader(lower: string): boolean {
  return (
    lower.startsWith("grpc-") ||
    lower === "content-type" ||
    lower === "content-length" ||
    lower === "te" ||
    lower === "host" ||
    lower === "connection" ||
    lower === "transfer-encoding" ||
    lower === "keep-alive" ||
    lower === "upgrade"
  );
}

// Headers excluded when surfacing application metadata from HTTP/2 headers or trailers.
function grpcIsInternalHeader(lower: string): boolean {
  return (
    lower.startsWith(":") ||
    grpcIsReservedHeader(lower) ||
    lower === "user-agent" ||
    lower === "accept" ||
    lower === "date" ||
    lower === "server"
  );
}

// Validates a gRPC metadata header name (after lowercasing): non-empty, ASCII [a-z0-9._-],
// not starting with ':', and not a reserved transport/gRPC header.
export function grpcValidHeaderName(name: string): boolean {
  if (name.length === 0) return false;
  const lower = name.toLowerCase();
  if (grpcIsReservedHeader(lower)) return false;
  const bytes = new TextEncoder().encode(lower);
  for (const b of bytes) {
    const ok =
      (b >= 97 && b <= 122) ||
      (b >= 48 && b <= 57) ||
      b === 45 ||
      b === 95 ||
      b === 46;
    if (!ok) return false;
  }
  return true;
}

// Validates a gRPC ASCII metadata value: printable ASCII only (0x20..0x7E), blocking CRLF,
// NUL, and control characters against header injection.
export function grpcValidHeaderValue(value: string): boolean {
  const bytes = new TextEncoder().encode(value);
  for (const b of bytes) {
    if (b < 32 || b > 126) return false;
  }
  return true;
}

// Validates all entries of a metadata init object or Map, returning a GrpcError on the first
// invalid header name or value, or null when valid.
export function grpcValidateMetadata(
  meta: Ref<GrpcMetadataInit>,
): GrpcError | null {
  let tmp = new Map<string, string>();
  return grpcCopyMetadataInit(meta, tmp);
}

function grpcCopyMetadataInit(
  meta: Ref<GrpcMetadataInit>,
  out: Mut<Map<string, string>>,
): GrpcError | null {
  if (meta instanceof Headers) {
    for (const [k, v] of meta.entries()) {
      if (!grpcValidHeaderName(k))
        return new GrpcError(
          GrpcStatus.INVALID_ARGUMENT,
          "invalid gRPC metadata header name: " + k,
        );
      if (!grpcValidHeaderValue(v))
        return new GrpcError(
          GrpcStatus.INVALID_ARGUMENT,
          "invalid gRPC metadata header value for " + k,
        );
      out.set(k.toLowerCase(), v);
    }
  } else if (Array.isArray(meta)) {
    for (const [k, v] of meta) {
      if (!grpcValidHeaderName(k))
        return new GrpcError(
          GrpcStatus.INVALID_ARGUMENT,
          "invalid gRPC metadata header name: " + k,
        );
      if (!grpcValidHeaderValue(v))
        return new GrpcError(
          GrpcStatus.INVALID_ARGUMENT,
          "invalid gRPC metadata header value for " + k,
        );
      out.set(k.toLowerCase(), v);
    }
  } else {
    for (const [k, v] of Object.entries(meta)) {
      if (!grpcValidHeaderName(k))
        return new GrpcError(
          GrpcStatus.INVALID_ARGUMENT,
          "invalid gRPC metadata header name: " + k,
        );
      if (!grpcValidHeaderValue(v))
        return new GrpcError(
          GrpcStatus.INVALID_ARGUMENT,
          "invalid gRPC metadata header value for " + k,
        );
      out.set(k.toLowerCase(), v);
    }
  }
  return null;
}

function grpcExtractMetadata(headers: Ref<Headers>): Map<string, string> {
  let out = new Map<string, string>();
  for (const [name, value] of headers.entries()) {
    const lower = name.toLowerCase();
    if (grpcIsInternalHeader(lower)) continue;
    out.set(lower, value);
  }
  return out;
}

function grpcAbortedSignal(): AbortSignal {
  const c = new AbortController();
  c.abort();
  return c.signal;
}

type __GrpcContextMeta = {
  headers: Lock<Map<string, string>>;
  trailers: Lock<Map<string, string>>;
};

// Server-side call context passed to @service methods that declare a second GrpcContext parameter.
// Exposes incoming caller metadata, deadline and remaining time, cancellation signal, and methods
// to attach response headers and trailers.
export class GrpcContext {
  metadata: Map<string, string>;
  deadline: i64 | null;
  signal: AbortSignal;
  #deadlineMono: i64 | null;
  #deadlineSignal: AbortSignal | null;
  #meta: shared<__GrpcContextMeta>;

  constructor(
    metadata: Map<string, string>,
    deadline: i64 | null,
    deadlineMono: i64 | null,
    signal: AbortSignal,
    deadlineSignal: AbortSignal | null,
    meta: shared<__GrpcContextMeta>,
  ) {
    this.metadata = metadata;
    this.deadline = deadline;
    this.#deadlineMono = deadlineMono;
    this.signal = signal;
    this.#deadlineSignal = deadlineSignal;
    this.#meta = meta;
  }

  // Remaining time until the call's deadline in milliseconds, clamped at 0, or null if none.
  remainingMs(this: Ref<this>): i64 | null {
    if (this.#deadlineMono === null) return null;
    const left = this.#deadlineMono - (performance.now() as i64);
    return left > 0 ? left : 0;
  }

  // Whether the call has been cancelled by the caller or expired past its deadline.
  get cancelled(): boolean {
    return this.signal.aborted;
  }

  // Whether the call's deadline has expired.
  get deadlineExceeded(): boolean {
    if (this.#deadlineSignal !== null && this.#deadlineSignal.aborted)
      return true;
    if (
      this.#deadlineMono !== null &&
      (performance.now() as i64) >= this.#deadlineMono
    )
      return true;
    return false;
  }

  // Reads an incoming metadata value by case-insensitive header name.
  getMetadata(this: Ref<this>, name: string): string | null {
    return this.metadata.get(name.toLowerCase());
  }

  // Attaches a response initial metadata header. Returns false and ignores invalid names/values.
  setHeader(this: Ref<this>, name: string, value: string): boolean {
    if (!grpcValidHeaderName(name) || !grpcValidHeaderValue(value))
      return false;
    const key = name.toLowerCase();
    this.#meta.headers.update((m) => {
      m.set(key, value);
    });
    return true;
  }

  // Attaches a response trailing metadata header. Returns false and ignores invalid names/values.
  setTrailer(this: Ref<this>, name: string, value: string): boolean {
    if (!grpcValidHeaderName(name) || !grpcValidHeaderValue(value))
      return false;
    const key = name.toLowerCase();
    this.#meta.trailers.update((m) => {
      m.set(key, value);
    });
    return true;
  }

  // Attaches multiple response initial metadata headers. Returns false if any entry is invalid.
  setMetadata(this: Ref<this>, meta: Ref<GrpcMetadataInit>): boolean {
    let allOk = true;
    if (meta instanceof Headers) {
      for (const [k, v] of meta.entries()) {
        if (!this.setHeader(k, v)) allOk = false;
      }
    } else if (Array.isArray(meta)) {
      for (const [k, v] of meta) {
        if (!this.setHeader(k, v)) allOk = false;
      }
    } else {
      for (const [k, v] of Object.entries(meta)) {
        if (!this.setHeader(k, v)) allOk = false;
      }
    }
    return allOk;
  }
}

type __GrpcClientInner = {
  timeout: i64 | null;
  defaultMeta: Lock<Map<string, string>>;
  defaultMetaError: string | null;
  lastHeaders: Lock<Map<string, string>>;
  lastTrailers: Lock<Map<string, string>>;
};

// Shared per-client state for generated @service clients: default timeout, default metadata,
// and the most recent call's response headers and trailers.
export class GrpcClientState {
  #inner: shared<__GrpcClientInner>;

  constructor(options?: GrpcClientOptions) {
    const timeout: i64 | null =
      options !== undefined && options.timeout !== undefined
        ? options.timeout
        : null;
    let defaultMeta = new Map<string, string>();
    let defaultMetaError: string | null = null;
    if (options !== undefined && options.metadata !== undefined) {
      const err = grpcCopyMetadataInit(options.metadata, defaultMeta);
      if (err !== null) defaultMetaError = err.message;
    }
    this.#inner = shared<__GrpcClientInner>({
      timeout: timeout,
      defaultMeta: new Lock(defaultMeta),
      defaultMetaError: defaultMetaError,
      lastHeaders: new Lock(new Map<string, string>()),
      lastTrailers: new Lock(new Map<string, string>()),
    });
  }

  timeout(this: Ref<this>): i64 | null {
    return this.#inner.timeout;
  }

  defaultMetaError(this: Ref<this>): string | null {
    return this.#inner.defaultMetaError;
  }

  defaultMetadata(this: Ref<this>): Map<string, string> {
    return this.#inner.defaultMeta.update((m) => m.clone());
  }

  setLastHeaders(this: Ref<this>, headers: Map<string, string>) {
    this.#inner.lastHeaders.update((m) => {
      m.clear();
      for (const [k, v] of headers) m.set(k, v);
    });
  }

  setLastTrailers(this: Ref<this>, trailers: Map<string, string>) {
    this.#inner.lastTrailers.update((m) => {
      m.clear();
      for (const [k, v] of trailers) m.set(k, v);
    });
  }

  lastHeaders(this: Ref<this>): Map<string, string> {
    return this.#inner.lastHeaders.update((m) => m.clone());
  }

  lastTrailers(this: Ref<this>): Map<string, string> {
    return this.#inner.lastTrailers.update((m) => m.clone());
  }
}

type GrpcPreparedCall = {
  headers: Headers;
  callSignal: AbortSignal;
  userSignal: AbortSignal | null;
  deadlineSignal: AbortSignal | null;
};

function grpcPrepareCall(
  state: Ref<GrpcClientState>,
  options: Ref<GrpcCallOptions> | null,
): GrpcPreparedCall throws GrpcError {
  const defErr = state.defaultMetaError();
  if (defErr !== null) throw new GrpcError(GrpcStatus.INVALID_ARGUMENT, defErr);
  let meta = state.defaultMetadata();
  if (options !== null && options.metadata !== undefined) {
    const err = grpcCopyMetadataInit(options.metadata, meta);
    if (err !== null) throw err;
  }
  const userSignal: AbortSignal | null =
    options !== null && options.signal !== undefined
      ? options.signal.clone()
      : null;
  if (userSignal !== null && userSignal.aborted)
    throw new GrpcError(GrpcStatus.CANCELLED, "call cancelled");
  const timeoutMs: i64 | null =
    options !== null && options.timeout !== undefined
      ? options.timeout
      : state.timeout();
  if (timeoutMs !== null && timeoutMs <= 0)
    throw new GrpcError(GrpcStatus.DEADLINE_EXCEEDED, "deadline exceeded");
  let headers = new Headers();
  headers.set("content-type", "application/grpc");
  headers.set("te", "trailers");
  let deadlineSignal: AbortSignal | null = null;
  if (timeoutMs !== null) {
    headers.set("grpc-timeout", grpcFormatTimeout(timeoutMs));
    deadlineSignal = AbortSignal.timeout(timeoutMs);
  }
  for (const [k, v] of meta) headers.set(k, v);
  let callSignal = new AbortController().signal;
  if (userSignal !== null && deadlineSignal !== null)
    callSignal = AbortSignal.any([userSignal.clone(), deadlineSignal.clone()]);
  else if (userSignal !== null) callSignal = userSignal.clone();
  else if (deadlineSignal !== null) callSignal = deadlineSignal.clone();
  return {
    headers: headers,
    callSignal: callSignal,
    userSignal: userSignal,
    deadlineSignal: deadlineSignal,
  };
}

function grpcMapAbort(
  userSignal: Ref<AbortSignal | null>,
  deadlineSignal: Ref<AbortSignal | null>,
): GrpcError {
  if (userSignal !== null && userSignal.aborted)
    return new GrpcError(GrpcStatus.CANCELLED, "call cancelled");
  if (deadlineSignal !== null && deadlineSignal.aborted)
    return new GrpcError(GrpcStatus.DEADLINE_EXCEEDED, "deadline exceeded");
  return new GrpcError(GrpcStatus.CANCELLED, "call cancelled");
}

// One call to a server: the request message out, the reply messages back, and the status the
// trailers end it with, any but OK thrown. The URL is http:// for HTTP/2 by prior knowledge or
// https:// for TLS agreeing to h2. A connection per call.
// ponytail: a connection per call and a stream read whole before its first message is given; a
// pooled connection and replies handed over as their frames arrive would scale further.
async function grpcCall(
  url: string,
  path: string,
  message: u8[],
  state: Ref<GrpcClientState>,
  options?: GrpcCallOptions,
): Promise<GrpcReplies> throws GrpcError | IoError | AbortError {
  const u = grpcURL(url);
  if (u instanceof GrpcError) throw u;
  const secure = u.protocol === "https:";
  if (!secure && u.protocol !== "http:")
    throw new GrpcError(
      3,
      "a gRPC URL starts with http:// or https://, not " + u.protocol,
    );
  const host = u.hostname.startsWith("[")
    ? u.hostname.slice(1, (u.hostname.length as i64) - 1)
    : u.hostname;
  const port =
    u.port.length === 0 ? (secure ? 443 : 80) : (parseInt(u.port) ?? 80);
  const prepared = grpcPrepareCall(
    state,
    options !== undefined ? options : null,
  );
  const body = grpcFrame(message);
  try {
    const conn = await TcpStream.connect(host, port, prepared.callSignal.clone());
    if (secure) {
      const chosen = await __tlsClientOffering(
        conn,
        host,
        "",
        "h2",
        prepared.callSignal.clone(),
      );
      if (chosen !== "h2")
        throw new GrpcError(
          14,
          "the server at " + u.host + " didn't agree to HTTP/2, which gRPC needs",
        );
    }
    const got = await Http2.exchange(
      conn,
      secure ? "https" : "http",
      "POST",
      u.host,
      path,
      prepared.headers,
      body,
      prepared.callSignal.clone(),
    );
    const resMeta = grpcExtractMetadata(got.headers);
    const trailerMeta = grpcExtractMetadata(got.trailers);
    state.setLastHeaders(resMeta.clone());
    state.setLastTrailers(trailerMeta.clone());
    if (options !== undefined && options.onHeaders !== undefined)
      options.onHeaders(resMeta.clone());
    if (options !== undefined && options.onTrailers !== undefined)
      options.onTrailers(trailerMeta.clone());
    if (got.status !== 200)
      throw new GrpcError(
        got.status === 404 ? 12 : 14,
        "the server answered " +
          path +
          " with HTTP status " +
          String(got.status),
        trailerMeta,
      );
    const said =
      got.trailers.get("grpc-status") ?? got.headers.get("grpc-status");
    if (said === null)
      throw new GrpcError(
        13,
        "the server's reply to " + path + " has no grpc-status",
        trailerMeta,
      );
    const code = parseInt(said) ?? 2;
    const status =
      code === 0
        ? null
        : new GrpcError(
            code,
            grpcUnescape(
              got.trailers.get("grpc-message") ??
                got.headers.get("grpc-message") ??
                "",
            ),
            trailerMeta,
          );
    const frames = grpcFrames(got.body);
    if (frames instanceof GrpcError) throw frames;
    return { messages: frames, status: status };
  } catch (e) {
    if (e instanceof AbortError)
      throw grpcMapAbort(prepared.userSignal, prepared.deadlineSignal);
    throw e;
  }
}

// A call's replies, and the status it ended with when that isn't OK.
type GrpcReplies = { messages: u8[][]; status: GrpcError | null };

function grpcURL(url: string): URL | GrpcError {
  try {
    return new URL(url);
  } catch (e) {
    return new GrpcError(
      3,
      "the gRPC URL can't be read as a URL: " + e.message,
    );
  }
}

async function grpcUnary(
  url: string,
  path: string,
  message: u8[],
  state: Ref<GrpcClientState>,
  options?: GrpcCallOptions,
): Promise<u8[]> throws GrpcError | IoError | AbortError {
  const got = await grpcCall(url, path, message, state, options);
  const status = got.status;
  if (status !== null) throw status;
  let replies = got.messages;
  if (replies.length !== 1)
    throw new GrpcError(
      13,
      path +
        " gave " +
        String(replies.length as i64) +
        " replies to a call taking one",
    );
  const first = replies.pop();
  if (first === null) throw new GrpcError(13, path + " gave no reply");
  return first;
}

// Streams reply messages as their gRPC frames complete over HTTP/2, then checks grpc-status.
async function* grpcServerStream(
  url: string,
  path: string,
  message: u8[],
  state: GrpcClientState,
  options?: GrpcCallOptions,
): AsyncGenerator<u8[]> throws GrpcError | IoError | AbortError {
  const u = grpcURL(url);
  if (u instanceof GrpcError) throw u;
  const secure = u.protocol === "https:";
  if (!secure && u.protocol !== "http:")
    throw new GrpcError(
      3,
      "a gRPC URL starts with http:// or https://, not " + u.protocol,
    );
  const host = u.hostname.startsWith("[")
    ? u.hostname.slice(1, (u.hostname.length as i64) - 1)
    : u.hostname;
  const port =
    u.port.length === 0 ? (secure ? 443 : 80) : (parseInt(u.port) ?? 80);
  const prepared = grpcPrepareCall(
    state,
    options !== undefined ? options : null,
  );
  const body = grpcFrame(message);
  let resHeaders = new Headers();
  let trailers = new Headers();
  let pending: u8[] = [];
  try {
    const conn = await TcpStream.connect(host, port, prepared.callSignal.clone());
    if (secure) {
      const chosen = await __tlsClientOffering(
        conn,
        host,
        "",
        "h2",
        prepared.callSignal.clone(),
      );
      if (chosen !== "h2")
        throw new GrpcError(
          14,
          "the server at " + u.host + " didn't agree to HTTP/2, which gRPC needs",
        );
    }
    for await (const ev of __h2ExchangeStream(
      conn,
      secure ? "https" : "http",
      "POST",
      u.host,
      path.clone(),
      prepared.headers,
      body,
      prepared.callSignal.clone(),
    )) {
      if (ev.kind === 1) {
        if (ev.status !== 200)
          throw new GrpcError(
            ev.status === 404 ? 12 : 14,
            "the server answered " +
              path +
              " with HTTP status " +
              String(ev.status),
          );
        resHeaders = ev.headers;
        const resMeta = grpcExtractMetadata(resHeaders);
        state.setLastHeaders(resMeta.clone());
        if (options !== undefined && options.onHeaders !== undefined)
          options.onHeaders(resMeta);
      } else if (ev.kind === 2) {
        for (const b of ev.data) pending.push(b);
        while (pending.length >= 5) {
          if (pending[0] !== 0)
            throw new GrpcError(12, "compressed gRPC messages aren't supported");
          const n = (((pending[1] as i64) << 24) |
            ((pending[2] as i64) << 16) |
            ((pending[3] as i64) << 8) |
            (pending[4] as i64)) as usize;
          if (pending.length < 5 + n) break;
          const msg = pending.slice(5, (5 + n) as i64);
          pending = pending.splice((5 + n) as i64);
          yield msg;
        }
      } else if (ev.kind === 3) {
        trailers = ev.headers;
      }
    }
  } catch (e) {
    if (e instanceof AbortError)
      throw grpcMapAbort(prepared.userSignal, prepared.deadlineSignal);
    throw e;
  }
  const trailerMeta = grpcExtractMetadata(trailers);
  state.setLastTrailers(trailerMeta.clone());
  if (options !== undefined && options.onTrailers !== undefined)
    options.onTrailers(trailerMeta.clone());
  if (pending.length > 0)
    throw new GrpcError(13, "a gRPC message's frame is cut short", trailerMeta);
  const said =
    trailers.get("grpc-status") ?? resHeaders.get("grpc-status");
  if (said === null)
    throw new GrpcError(
      13,
      "the server's reply to " + path + " has no grpc-status",
      trailerMeta,
    );
  const code = parseInt(said) ?? 2;
  if (code !== 0)
    throw new GrpcError(
      code,
      grpcUnescape(
        trailers.get("grpc-message") ??
          resHeaders.get("grpc-message") ??
          "",
      ),
      trailerMeta,
    );
}

type GrpcTable = { services: Lock<GrpcService[]> };

// Services by their full names, served through a handler serve runs over HTTP/2. A call to a
// method a service doesn't have, or to a service not added, ends with UNIMPLEMENTED.
export class GrpcServer {
  #table: shared<GrpcTable>;

  constructor() {
    const none: GrpcService[] = [];
    this.#table = shared<GrpcTable>({ services: new Lock(none) });
  }

  add(this: Ref<this>, service: GrpcService) {
    this.#table.services.update((s) => {
      s.push(service);
    });
  }

  // The handler for serve, sharing this server's services.
  handler(this: Ref<this>): ServeHandler {
    const table = this.#table.clone();
    return async (req: Request) => {
      const res = await grpcHandle(table.clone(), req);
      return res;
    };
  }
}

function grpcFind(services: Ref<GrpcService[]>, name: string): GrpcCall | null {
  for (const s of services) if (s.name === name) return s.call.clone();
  return null;
}

// One step pulled from a server handler generator, or an abort if the deadline or caller ended.
// kind: 0 = done, 1 = bytes, 2 = GrpcError, 3 = aborted
type GrpcStep = {
  kind: i64;
  bytes: u8[];
  error: GrpcError | null;
};

async function grpcPullStep(
  replies: Mut<Dyn<AsyncGenerator<u8[] | GrpcError>>>,
): Promise<GrpcStep> {
  const r = await replies.next();
  if (r.done !== false) return { kind: 0, bytes: [], error: null };
  const val = r.value;
  if (val instanceof GrpcError) return { kind: 2, bytes: [], error: val };
  return { kind: 1, bytes: val, error: null };
}

async function grpcAbortStep(signal: Ref<AbortSignal>): Promise<GrpcStep> {
  while (!signal.aborted) {
    try {
      await sleep(86400000, signal.clone());
    } catch (e) {}
  }
  return { kind: 3, bytes: [], error: null };
}

// Pulls the next item from replies unless signal aborts first. Aborts a local stop controller
// immediately afterward so the sleeping abort branch exits promptly without leaking.
async function grpcNextOrAbort(
  replies: Mut<Dyn<AsyncGenerator<u8[] | GrpcError>>>,
  signal: Ref<AbortSignal>,
): Promise<GrpcStep> {
  if (signal.aborted) return { kind: 3, bytes: [], error: null };
  const done = new AbortController();
  const raceStop = AbortSignal.any([signal.clone(), done.signal]);
  const step = await Promise.race([
    grpcPullStep(replies),
    grpcAbortStep(raceStop),
  ]);
  done.abort();
  return step;
}

function grpcErrorResponse(code: i64, message: string): Response {
  const none: Headers[] = [];
  const box = shared<__trailerBox>({ fields: new Lock(none) });
  let headers = new Headers();
  headers.set("content-type", "application/grpc");
  let res = new Response(
    ReadableStream.from(grpcStatusOnly(code, message, box.clone())),
    { status: 200, headers: headers },
  );
  res.__trailersFrom(box);
  return res;
}

async function* grpcStatusOnly(
  code: i64,
  message: string,
  box: shared<__trailerBox>,
): AsyncGenerator<u8[]> {
  let trailers = new Headers();
  trailers.set("grpc-status", String(code));
  if (message.length > 0) trailers.set("grpc-message", grpcEscape(message));
  box.fields.update((f) => {
    f.push(trailers);
  });
}

async function grpcHandle(
  table: shared<GrpcTable>,
  req: Request,
): Promise<Response> {
  const parts = req.path.split("/");
  if (req.method !== "POST" || parts.length !== 3)
    return new Response("Not Found\n", { status: 404 });
  const kind = req.headers.get("content-type") ?? "";
  if (!kind.startsWith("application/grpc"))
    return new Response("Unsupported Media Type\n", { status: 415 });
  const rawTimeout = req.headers.get("grpc-timeout");
  let deadline: i64 | null = null;
  let deadlineMono: i64 | null = null;
  let deadlineSignal: AbortSignal | null = null;
  if (rawTimeout !== null) {
    const parsed = grpcParseTimeout(rawTimeout);
    if (parsed === null)
      return grpcErrorResponse(
        GrpcStatus.INVALID_ARGUMENT,
        "invalid grpc-timeout header: " + rawTimeout,
      );
    deadline = Date.now() + parsed;
    deadlineMono = (performance.now() as i64) + parsed;
    deadlineSignal =
      parsed <= 0 ? grpcAbortedSignal() : AbortSignal.timeout(parsed);
  }
  if (deadlineSignal !== null && deadlineSignal.aborted)
    return grpcErrorResponse(GrpcStatus.DEADLINE_EXCEEDED, "deadline exceeded");
  if (req.signal.aborted)
    return grpcErrorResponse(GrpcStatus.CANCELLED, "call cancelled");
  const name = parts[1];
  const call = table.services.update((s) => grpcFind(s, name));
  const body = await req.bytes();
  const frames = grpcFrames(body);
  if (call === null)
    return grpcErrorResponse(
      GrpcStatus.UNIMPLEMENTED,
      "the server has no service " + name,
    );
  if (frames instanceof GrpcError)
    return grpcErrorResponse(frames.code, frames.message);
  if (frames.length !== 1)
    return grpcErrorResponse(
      GrpcStatus.UNIMPLEMENTED,
      "a call takes one request message, as client streaming isn't supported",
    );
  const ctxSignal =
    deadlineSignal !== null
      ? AbortSignal.any([req.signal.clone(), deadlineSignal.clone()])
      : req.signal.clone();
  const incomingMeta = grpcExtractMetadata(req.headers);
  const metaBox = shared<__GrpcContextMeta>({
    headers: new Lock(new Map<string, string>()),
    trailers: new Lock(new Map<string, string>()),
  });
  const ctx = new GrpcContext(
    incomingMeta,
    deadline,
    deadlineMono,
    ctxSignal.clone(),
    deadlineSignal,
    metaBox.clone(),
  );
  let replies = call(parts[2], frames[0].clone(), ctx.clone());
  const first = await grpcNextOrAbort(replies, ctxSignal);
  let headers = new Headers();
  headers.set("content-type", "application/grpc");
  const initialMeta = metaBox.headers.update((m) => m.clone());
  for (const [k, v] of initialMeta) headers.set(k, v);
  const none: Headers[] = [];
  const box = shared<__trailerBox>({ fields: new Lock(none) });
  let res = new Response(
    ReadableStream.from(
      grpcReplies(first, replies, ctx, metaBox.clone(), box.clone()),
    ),
    { status: 200, headers: headers },
  );
  res.__trailersFrom(box);
  return res;
}

// A call's replies as frames, then its status and trailing metadata in the trailers.
async function* grpcReplies(
  first: GrpcStep,
  repliesIn: Dyn<AsyncGenerator<u8[] | GrpcError>>,
  ctx: GrpcContext,
  metaBox: shared<__GrpcContextMeta>,
  box: shared<__trailerBox>,
): AsyncGenerator<u8[]> {
  let replies = repliesIn;
  let code: i64 = 0;
  let message = "";
  if (first.kind === 3) {
    if (ctx.deadlineExceeded) {
      code = GrpcStatus.DEADLINE_EXCEEDED;
      message = "deadline exceeded";
    } else {
      code = GrpcStatus.CANCELLED;
      message = "call cancelled";
    }
  } else if (first.kind === 2) {
    const err = first.error!;
    code = err.code;
    message = err.message;
  } else if (first.kind === 1) {
    yield grpcFrame(first.bytes);
    while (true) {
      const step = await grpcNextOrAbort(replies, ctx.signal);
      if (step.kind === 0) break;
      if (step.kind === 3) {
        if (ctx.deadlineExceeded) {
          code = GrpcStatus.DEADLINE_EXCEEDED;
          message = "deadline exceeded";
        } else {
          code = GrpcStatus.CANCELLED;
          message = "call cancelled";
        }
        break;
      }
      if (step.kind === 2) {
        const err = step.error!;
        code = err.code;
        message = err.message;
        break;
      }
      yield grpcFrame(step.bytes);
    }
  }
  let trailers = new Headers();
  const trailingMeta = metaBox.trailers.update((m) => m.clone());
  for (const [k, v] of trailingMeta) trailers.set(k, v);
  trailers.set("grpc-status", String(code));
  if (message.length > 0) trailers.set("grpc-message", grpcEscape(message));
  box.fields.update((f) => {
    f.push(trailers);
  });
}
