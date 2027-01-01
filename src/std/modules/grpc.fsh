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
export type GrpcMetadataInit =
  Headers | [string, string][] | Record<string, string>;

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

// FieldDescriptorProto.Type values per google/protobuf/descriptor.proto.
export const ProtoFieldType = {
  DOUBLE: 1,
  FLOAT: 2,
  INT64: 3,
  UINT64: 4,
  INT32: 5,
  FIXED64: 6,
  FIXED32: 7,
  BOOL: 8,
  STRING: 9,
  GROUP: 10,
  MESSAGE: 11,
  BYTES: 12,
  UINT32: 13,
  ENUM: 14,
  SFIXED32: 15,
  SFIXED64: 16,
  SINT32: 17,
  SINT64: 18,
};

// FieldDescriptorProto.Label values per google/protobuf/descriptor.proto.
export const ProtoFieldLabel = {
  OPTIONAL: 1,
  REQUIRED: 2,
  REPEATED: 3,
};

export type GrpcFieldDescriptor = {
  name: string;
  number: i64;
  type: i64;
  label: i64;
  typeName: string;
  jsonName?: string;
};

export type GrpcEnumValueDescriptor = {
  name: string;
  number: i64;
};

export type GrpcEnumDescriptor = {
  name: string;
  values: GrpcEnumValueDescriptor[];
};

export type GrpcMessageDescriptor = {
  name: string;
  fields: GrpcFieldDescriptor[];
  nestedTypes?: GrpcMessageDescriptor[];
  enumTypes?: GrpcEnumDescriptor[];
};

export type GrpcMethodDescriptor = {
  name: string;
  inputType: string;
  outputType: string;
  clientStreaming?: boolean;
  serverStreaming?: boolean;
};

export type GrpcServiceDescriptor = {
  name: string;
  methods: GrpcMethodDescriptor[];
};

export type GrpcFileDescriptor = {
  name: string;
  packageName: string;
  dependencies?: string[];
  messages?: GrpcMessageDescriptor[];
  enums?: GrpcEnumDescriptor[];
  services?: GrpcServiceDescriptor[];
  syntax?: string;
};

function pbDescriptorType(kind: string): i64 {
  if (kind === "f64" || kind === "number") return 1;
  if (kind === "f32") return 2;
  if (kind === "i64") return 3;
  if (kind === "u64") return 4;
  if (kind === "i32" || kind === "i16" || kind === "i8") return 5;
  if (kind === "boolean") return 8;
  if (kind === "string") return 9;
  if (kind === "message") return 11;
  if (kind === "bytes") return 12;
  if (kind === "u32" || kind === "u16" || kind === "u8") return 13;
  return 9;
}

function pbStringExpr(s: string): AstExpr {
  return { kind: "string", value: s, start: 0, end: 0 };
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
  let descFields: AstStmt[] = [];
  let descDeps: AstStmt[] = [];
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
    const fieldNameExpr = pbStringExpr(name);
    const fieldTypeNum = pbNumber(pbDescriptorType(shape.kind));
    const fieldLabelNum = pbNumber(shape.repeated ? 3 : 1);
    if (shape.kind === "message") {
      const depNameExpr = pbStringExpr(shape.name);
      descFields.push(
        quote`${ident("pbDescFields")}.push({ name: ${fieldNameExpr}, number: ${num.clone()}, type: ${fieldTypeNum}, label: ${fieldLabelNum}, typeName: ${ident("pbPkg")}.length > 0 ? "." + ${ident("pbPkg")} + "." + ${depNameExpr.clone()} : "." + ${depNameExpr} });`,
      );
      descDeps.push(
        quote`${ident(shape.name)}.__pbCollectDescriptors(${ident("pbDescOut")}, ${ident("pbDescSeen")}, ${ident("pbPkg")});`,
      );
    } else {
      descFields.push(
        quote`${ident("pbDescFields")}.push({ name: ${fieldNameExpr}, number: ${num.clone()}, type: ${fieldTypeNum}, label: ${fieldLabelNum}, typeName: "" });`,
      );
    }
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
  const classNameExpr = pbStringExpr(className);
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
    static __pbCollectDescriptors(
      ${ident("pbDescOut")}: Mut<GrpcMessageDescriptor[]>,
      ${ident("pbDescSeen")}: Mut<Set<string>>,
      ${ident("pbPkg")}: string,
    ): void {
      if (${ident("pbDescSeen")}.has(${classNameExpr.clone()})) return;
      ${ident("pbDescSeen")}.add(${classNameExpr.clone()});
      let ${ident("pbDescFields")}: GrpcFieldDescriptor[] = [];
      ${ident("pbDescOut")}.push({ name: ${classNameExpr}, fields: ${ident("pbDescFields")} });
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
      if (
        made.kind === "method" &&
        typeof made.name === "string" &&
        made.name === "__pbCollectDescriptors" &&
        made.body !== null
      ) {
        let body: AstStmt[] = [
          made.body[0].clone(),
          made.body[1].clone(),
          made.body[2].clone(),
        ];
        for (const s of descFields) body.push(s.clone());
        body.push(made.body[3].clone());
        for (const s of descDeps) body.push(s.clone());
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
export type GrpcStreamCall = (
  method: string,
  requests: Dyn<AsyncGenerator<u8[] | GrpcError>>,
  ctx: GrpcContext,
) => Dyn<AsyncGenerator<u8[] | GrpcError>>;
export type GrpcService = {
  name: string;
  call: GrpcCall;
  streamCall?: GrpcStreamCall;
  descriptor?: GrpcFileDescriptor;
};

type __GrpcStreamErrBox = shared<{ errs: Lock<GrpcError[]> }>;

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

function grpcUnwrapRequestStream(t: Ref<AstType>): AstType | null {
  if (
    t.kind === "ref" &&
    (t.name === "Ref" || t.name === "Mut" || t.name === "Dyn") &&
    t.args.length === 1
  )
    return grpcUnwrapRequestStream(t.args[0]);
  if (
    t.kind === "ref" &&
    (t.name === "AsyncGenerator" ||
      t.name === "AsyncIterable" ||
      t.name === "Stream") &&
    t.args.length === 1
  )
    return t.args[0].clone();
  return null;
}

function grpcIsContextType(t: Ref<AstType>): boolean {
  if (t.kind === "ref" && t.name === "GrpcContext" && t.args.length === 0)
    return true;
  if (t.kind === "ref" && t.name === "Ref" && t.args.length === 1)
    return grpcIsContextType(t.args[0]);
  return false;
}

// The class a method takes and returns, unwrapped from its stream/Promise wrappers, whether
// client and/or server stream, whether its reply may be a GrpcError, and whether it accepts a
// GrpcContext parameter.
type GrpcMethod = {
  name: string;
  request: AstType;
  reply: AstType;
  clientStreams: boolean;
  serverStreams: boolean;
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
    clientStreams: false,
    serverStreams: false,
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
      "' takes one request message (or stream of them) and an optional GrpcContext, as a gRPC method does",
  );
  const p = m.params[0].type.clone();
  assert(p !== null, "'" + name + "' needs its request's type written");
  if (p === null) return out;
  const streamedReq = grpcUnwrapRequestStream(p);
  const clientStreams = streamedReq !== null;
  const reqType = streamedReq !== null ? streamedReq : p;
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
    request: grpcTypeOf(reqType, "'" + name + "''s request"),
    reply: grpcTypeOf(reply, "'" + name + "''s reply"),
    clientStreams: clientStreams,
    serverStreams: r.name === "AsyncGenerator",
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
// or a stream of request messages (and an optional GrpcContext) and giving a Promise of a reply
// or an AsyncGenerator of replies. It adds <Name>Client, whose methods call a server at a URL
// with optional GrpcCallOptions, and <name>Service(impl), the service for a GrpcServer to run.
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
  const streamCallFn = ident("__grpcStreamCall" + name);
  const iface: AstType = {
    kind: "ref",
    name: name,
    args: [],
    start: 0,
    end: 0,
  };
  const full: AstExpr = { kind: "string", value: fullName, start: 0, end: 0 };
  const dotIdx = fullName.lastIndexOf(".");
  const pkgName = dotIdx > 0 ? fullName.slice(0, dotIdx) : "";
  const shortSvcName = dotIdx > 0 ? fullName.slice(dotIdx + 1) : fullName;
  const protoFileName =
    pkgName.length > 0
      ? pkgName.replaceAll(".", "/") +
        "/" +
        shortSvcName.toLowerCase() +
        ".proto"
      : shortSvcName.toLowerCase() + ".proto";
  const pkgPrefix = pkgName.length > 0 ? "." + pkgName + "." : ".";
  const descFn = ident("__grpcDesc" + name);
  let members: AstClassMember[] = [];
  let calls: AstStmt[] = [];
  let streamCalls: AstStmt[] = [];
  let helpers: Ast[] = [];
  let descStmts: AstStmt[] = [];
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
    const reqName = grpcTypeName(m.request);
    const replyName = grpcTypeName(m.reply);
    const replyClass = ident(replyName);
    const requestClass = ident(reqName);
    const inputTypeExpr = pbStringExpr(pkgPrefix + reqName);
    const outputTypeExpr = pbStringExpr(pkgPrefix + replyName);
    const clientStreamExpr = pbFlag(m.clientStreams);
    const serverStreamExpr = pbFlag(m.serverStreams);
    descStmts.push(
      quote`${requestClass.clone()}.__pbCollectDescriptors(${ident("grpcDescMsgs")}, ${ident("grpcDescSeen")}, ${ident("grpcDescPkg")});`,
    );
    descStmts.push(
      quote`${replyClass.clone()}.__pbCollectDescriptors(${ident("grpcDescMsgs")}, ${ident("grpcDescSeen")}, ${ident("grpcDescPkg")});`,
    );
    descStmts.push(
      quote`${ident("grpcDescMethods")}.push({ name: ${wire.clone()}, inputType: ${inputTypeExpr}, outputType: ${outputTypeExpr}, clientStreaming: ${clientStreamExpr}, serverStreaming: ${serverStreamExpr} });`,
    );
    let made: AstStmt = quote`class X {}`;
    let call: AstStmt = quote`{}`;
    let streamCall: AstStmt = quote`{}`;
    const invokeExpr = m.hasContext
      ? quote`${ident("grpcImpl")}.${method.clone()}(request, ${ident("grpcCtx")})`
      : quote`${ident("grpcImpl")}.${method.clone()}(request)`;
    if (m.clientStreams) {
      const encFn = ident("__grpcEnc_" + name + "_" + m.name);
      const decFn = ident("__grpcDec_" + name + "_" + m.name);
      helpers.push(
        quote`async function* ${encFn.clone()}(requests: Dyn<AsyncGenerator<${m.request.clone()}>>): AsyncGenerator<u8[]> {
          let g = requests;
          while (true) {
            const step = await g.next();
            if (step.done !== false) return;
            yield step.value.toBinary();
          }
        }`,
      );
      helpers.push(
        quote`async function* ${decFn.clone()}(raw: Dyn<AsyncGenerator<u8[] | GrpcError>>, errBox: __GrpcStreamErrBox): AsyncGenerator<${m.request.clone()}> {
          let g = raw;
          while (true) {
            const step = await g.next();
            if (step.done !== false) return;
            const val = step.value;
            if (val instanceof GrpcError) {
              errBox.errs.update((es) => {
                es.push(val);
              });
              return;
            }
            const parsed = ${requestClass.clone()}.__pbTry(val);
            if (parsed instanceof GrpcError) {
              errBox.errs.update((es) => {
                es.push(parsed);
              });
              return;
            }
            yield parsed;
          }
        }`,
      );
      if (m.serverStreams) {
        made = quote`class X {
          async *${method.clone()}(this: Ref<this>, requests: Dyn<AsyncGenerator<${m.request.clone()}>>, options?: GrpcCallOptions): AsyncGenerator<${m.reply.clone()}> throws GrpcError | IoError | AbortError {
            for await (const bytes of grpcBidiStream(this.url, ${path.clone()}, ${encFn.clone()}(requests), this.#state.clone(), options))
              yield ${replyClass.clone()}.fromBinary(bytes);
          }
        }`;
        streamCall = quote`if (${ident("grpcMethod")} === ${wire.clone()}) {
          const errBox: __GrpcStreamErrBox = shared({ errs: new Lock<GrpcError[]>([]) });
          const request = ${decFn.clone()}(${ident("grpcRequests")}, errBox.clone());
          let replies = ${invokeExpr.clone()};
          while (true) {
            const r = await replies.next();
            if (r.done !== false) break;
            const item: u8[] | GrpcError = ${grpcEncoded(m.failing, quote`r.value`)};
            const stop = item instanceof GrpcError;
            yield item;
            if (stop) return;
          }
          const streamErr = errBox.errs.update((es): GrpcError | null => es.pop());
          if (streamErr !== null) yield streamErr;
          return;
        }`;
      } else {
        made = quote`class X {
          async ${method.clone()}(this: Ref<this>, requests: Dyn<AsyncGenerator<${m.request.clone()}>>, options?: GrpcCallOptions): Promise<${m.reply.clone()}> throws GrpcError | IoError | AbortError {
            const bytes = await grpcClientStream(this.url, ${path.clone()}, ${encFn.clone()}(requests), this.#state.clone(), options);
            return ${replyClass.clone()}.fromBinary(bytes);
          }
        }`;
        streamCall = quote`if (${ident("grpcMethod")} === ${wire.clone()}) {
          const errBox: __GrpcStreamErrBox = shared({ errs: new Lock<GrpcError[]>([]) });
          const request = ${decFn.clone()}(${ident("grpcRequests")}, errBox.clone());
          const answered = await ${invokeExpr.clone()};
          const streamErr = errBox.errs.update((es): GrpcError | null => es.pop());
          if (streamErr !== null) {
            yield streamErr;
            return;
          }
          const reply: u8[] | GrpcError = ${grpcEncoded(m.failing, quote`answered`)};
          yield reply;
          return;
        }`;
      }
      call = quote`if (${ident("grpcMethod")} === ${wire.clone()}) {
        yield new GrpcError(12, ${wire.clone()} + " requires client streaming");
        return;
      }`;
    } else if (m.serverStreams) {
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
        let replies = ${invokeExpr.clone()};
        while (true) {
          const r = await replies.next();
          if (r.done !== false) return;
          const item: u8[] | GrpcError = ${grpcEncoded(m.failing, quote`r.value`)};
          const stop = item instanceof GrpcError;
          yield item;
          if (stop) return;
        }
      }`;
      streamCall = quote`if (${ident("grpcMethod")} === ${wire.clone()}) {
        const first = await ${ident("grpcRequests")}.next();
        if (first.done !== false) {
          yield new GrpcError(13, "a call takes one request message");
          return;
        }
        const raw = first.value;
        if (raw instanceof GrpcError) {
          yield raw;
          return;
        }
        const request = ${requestClass.clone()}.__pbTry(raw);
        if (request instanceof GrpcError) {
          yield request;
          return;
        }
        let replies = ${invokeExpr.clone()};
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
        const answered = await ${invokeExpr.clone()};
        const reply: u8[] | GrpcError = ${grpcEncoded(m.failing, quote`answered`)};
        yield reply;
        return;
      }`;
      streamCall = quote`if (${ident("grpcMethod")} === ${wire.clone()}) {
        const first = await ${ident("grpcRequests")}.next();
        if (first.done !== false) {
          yield new GrpcError(13, "a call takes one request message");
          return;
        }
        const raw = first.value;
        if (raw instanceof GrpcError) {
          yield raw;
          return;
        }
        const request = ${requestClass.clone()}.__pbTry(raw);
        if (request instanceof GrpcError) {
          yield request;
          return;
        }
        const answered = await ${invokeExpr.clone()};
        const reply: u8[] | GrpcError = ${grpcEncoded(m.failing, quote`answered`)};
        yield reply;
        return;
      }`;
    }
    if (made.kind === "class") members.push(made.members[0].clone());
    calls.push(call);
    streamCalls.push(streamCall);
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
    close(this: Ref<this>): void {
      this.#state.close();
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
    const implForStream = impl.clone();
    return {
      name: ${full},
      call: (method: string, body: u8[], ctx: GrpcContext): Dyn<AsyncGenerator<u8[] | GrpcError>> => ${callFn.clone()}(impl.clone(), method, body, ctx),
      streamCall: (method: string, requests: Dyn<AsyncGenerator<u8[] | GrpcError>>, ctx: GrpcContext): Dyn<AsyncGenerator<u8[] | GrpcError>> => ${streamCallFn.clone()}(implForStream.clone(), method, requests, ctx),
      descriptor: ${descFn.clone()}(),
    };
  }`;
  const protoFileExpr = pbStringExpr(protoFileName);
  const pkgExpr = pbStringExpr(pkgName);
  const shortSvcExpr = pbStringExpr(shortSvcName);
  let descDecl = quote`function ${descFn.clone()}(): GrpcFileDescriptor {
    const ${ident("grpcDescPkg")} = ${pkgExpr};
    let ${ident("grpcDescMsgs")}: GrpcMessageDescriptor[] = [];
    let ${ident("grpcDescSeen")} = new Set<string>();
    let ${ident("grpcDescMethods")}: GrpcMethodDescriptor[] = [];
    return {
      name: ${protoFileExpr},
      packageName: ${ident("grpcDescPkg")},
      messages: ${ident("grpcDescMsgs")},
      services: [{ name: ${shortSvcExpr}, methods: ${ident("grpcDescMethods")} }],
      syntax: "proto3",
    };
  }`;
  if (descDecl.kind === "function" && descDecl.body !== null) {
    let body: AstStmt[] = [
      descDecl.body[0].clone(),
      descDecl.body[1].clone(),
      descDecl.body[2].clone(),
      descDecl.body[3].clone(),
    ];
    for (const s of descStmts) body.push(s.clone());
    body.push(descDecl.body[4].clone());
    descDecl.body = body;
  }
  let callDecl = quote`async function* ${callFn.clone()}(${ident("grpcImpl")}: ${iface.clone()}, ${ident("grpcMethod")}: string, ${ident("grpcBody")}: u8[], ${ident("grpcCtx")}: GrpcContext): AsyncGenerator<u8[] | GrpcError> {
    yield new GrpcError(12, "the service has no method " + ${ident("grpcMethod")});
  }`;
  if (callDecl.kind === "function" && callDecl.body !== null) {
    let body: AstStmt[] = [];
    for (const s of calls) body.push(s.clone());
    for (const s of callDecl.body) body.push(s.clone());
    callDecl.body = body;
  }
  let streamCallDecl = quote`async function* ${streamCallFn.clone()}(${ident("grpcImpl")}: ${iface.clone()}, ${ident("grpcMethod")}: string, ${ident("grpcRequestsIn")}: Dyn<AsyncGenerator<u8[] | GrpcError>>, ${ident("grpcCtx")}: GrpcContext): AsyncGenerator<u8[] | GrpcError> {
    let ${ident("grpcRequests")} = ${ident("grpcRequestsIn")};
    yield new GrpcError(12, "the service has no method " + ${ident("grpcMethod")});
  }`;
  if (streamCallDecl.kind === "function" && streamCallDecl.body !== null) {
    let body: AstStmt[] = [streamCallDecl.body[0].clone()];
    for (const s of streamCalls) body.push(s.clone());
    body.push(streamCallDecl.body[1].clone());
    streamCallDecl.body = body;
  }
  let out: Ast[] = [
    input,
    clientClass,
    serviceDecl,
    descDecl,
    callDecl,
    streamCallDecl,
  ];
  for (const h of helpers) out.push(h.clone());
  return out;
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
    if ((n as i64) > __GRPC_H2_MAX_MESSAGE_BYTES)
      return new GrpcError(
        GrpcStatus.RESOURCE_EXHAUSTED,
        "gRPC message exceeds maximum size",
      );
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

// ---------------------------------------------------------------------------
// Multiplexed HTTP/2 client connection with per-stream flow control
// ---------------------------------------------------------------------------

const __GRPC_H2_INIT_STREAM_WIN: i64 = 65535;
const __GRPC_H2_CONN_WIN_TARGET: i64 = 1048576;
const __GRPC_H2_WIN_UPDATE_THRESHOLD: i64 = 32768;
const __GRPC_H2_MAX_MESSAGE_BYTES: i64 = 16777216;
const __GRPC_H2_MAX_CONCURRENT_STREAMS: i64 = 100;

type __GrpcH2Windows = {
  sizes: Map<i64, i64>;
  waiters: Map<i64, Channel<boolean>>;
};

// Event delivered from the connection reader to a per-stream queue.
// kind: 1 = initial response headers, 2 = DATA chunk, 3 = trailers,
//       4 = stream ended normally (END_STREAM), 5 = stream error / reset / disconnect.
type __GrpcH2Event = {
  kind: i64;
  status: i64;
  headers: Headers;
  data: u8[];
  frameLen: i64;
  error: string;
  code: i64;
};

type __GrpcH2StreamQueue = {
  events: __GrpcH2Event[];
  closed: boolean;
  recvRoom: i64;
  recvOwed: i64;
};

type __GrpcH2Stream = shared<{
  id: i64;
  queue: Lock<__GrpcH2StreamQueue>;
  wake: Channel<boolean>;
  ended: Atomic<i64>;
  headersReceived: Atomic<i64>;
}>;

type __GrpcH2Conn = shared<{
  url: string;
  conn: TcpStream;
  scheme: string;
  authority: string;
  outQueue: Lock<u8[][]>;
  outWake: Channel<boolean>;
  writerStop: Atomic<i64>;
  writerDone: Channel<boolean>;
  ready: Channel<boolean>;
  stopper: AbortController;
  readStopper: AbortController;
  closed: Atomic<i64>;
  goaway: Atomic<i64>;
  nextStreamId: Atomic<i64>;
  maxFrameSize: Atomic<i64>;
  initialWindow: Atomic<i64>;
  streams: Lock<Map<i64, __GrpcH2Stream>>;
  windows: Lock<__GrpcH2Windows>;
}>;

function __grpcH2Enqueue(conn: Ref<__GrpcH2Conn>, frame: u8[]): void {
  conn.outQueue.update((q) => {
    q.push(frame);
  });
  conn.outWake.trySend(true);
}

function __grpcH2WakeAllWindows(conn: Ref<__GrpcH2Conn>): void {
  const waiters = conn.windows.update((w): Channel<boolean>[] => {
    let out: Channel<boolean>[] = [];
    for (const ch of w.waiters.values()) out.push(ch.clone());
    w.waiters.clear();
    return out;
  });
  for (const ch of waiters) ch.close();
}

function __grpcH2WakeWindow(conn: Ref<__GrpcH2Conn>, id: i64): void {
  const ch = conn.windows.update((w): Channel<boolean> | null => {
    const found = w.waiters.get(id);
    if (found !== null) w.waiters.delete(id);
    return found;
  });
  if (ch !== null) ch.close();
}

function __grpcH2ForgetWindow(conn: Ref<__GrpcH2Conn>, id: i64): void {
  const ch = conn.windows.update((w): Channel<boolean> | null => {
    w.sizes.delete(id);
    const found = w.waiters.get(id);
    if (found !== null) w.waiters.delete(id);
    return found;
  });
  if (ch !== null) ch.close();
}

function __grpcH2PushEvent(st: Ref<__GrpcH2Stream>, ev: __GrpcH2Event): void {
  const wake = st.queue.update((q): boolean => {
    if (q.closed) return false;
    q.events.push(ev);
    return true;
  });
  if (wake) st.wake.trySend(true);
}

function __grpcH2FinishStream(st: Ref<__GrpcH2Stream>): void {
  st.ended.store(1);
  st.queue.update((q) => {
    if (!q.closed) {
      q.events.push({
        kind: 4,
        status: 0,
        headers: new Headers(),
        data: [],
        frameLen: 0,
        error: "",
        code: 0,
      });
      q.closed = true;
    }
  });
  st.wake.close();
}

function __grpcH2FailStream(
  st: Ref<__GrpcH2Stream>,
  code: i64,
  message: string,
): void {
  st.ended.store(1);
  st.queue.update((q) => {
    if (!q.closed) {
      q.events.push({
        kind: 5,
        status: 0,
        headers: new Headers(),
        data: [],
        frameLen: 0,
        error: message.clone(),
        code: code,
      });
      q.closed = true;
    }
  });
  st.wake.close();
}

function __grpcH2MaybeDrainClose(conn: Ref<__GrpcH2Conn>): void {
  if (conn.goaway.load() === 0 && conn.closed.load() === 0) return;
  const empty = conn.streams.update((m): boolean => m.size === 0);
  if (empty) conn.readStopper.abort();
}

function __grpcH2CancelStream(
  conn: Ref<__GrpcH2Conn>,
  st: Ref<__GrpcH2Stream>,
): void {
  const first = st.ended.exchange(1) === 0;
  if (!first) return;
  const removed = conn.streams.update((m): boolean => m.delete(st.id));
  __grpcH2ForgetWindow(conn, st.id);
  if (removed && conn.closed.load() === 0) {
    __grpcH2Enqueue(conn, Http2.reset(st.id, 8));
  }
  st.queue.update((q) => {
    q.closed = true;
  });
  st.wake.close();
  __grpcH2MaybeDrainClose(conn);
}

function __grpcH2CloseConn(conn: Ref<__GrpcH2Conn>): void {
  conn.goaway.store(1);
  const first = conn.closed.exchange(1) === 0;
  if (!first) return;
  conn.writerStop.store(1);
  conn.readStopper.abort();
  conn.stopper.abort();
  conn.outWake.close();
  conn.conn.shutdown("both");
}

function __grpcH2ResetCodeToStatus(errCode: i64): i64 {
  if (errCode === 7) return GrpcStatus.UNAVAILABLE;
  if (errCode === 8) return GrpcStatus.CANCELLED;
  if (errCode === 11) return GrpcStatus.RESOURCE_EXHAUSTED;
  if (errCode === 12) return GrpcStatus.PERMISSION_DENIED;
  return GrpcStatus.INTERNAL;
}

async function __grpcH2Writer(conn: __GrpcH2Conn): Promise<void> {
  let failed = false;
  while (true) {
    const batch = conn.outQueue.update((q): u8[][] => {
      if (q.length === 0) return [];
      return q.splice(0);
    });
    if (batch.length === 0) {
      if (conn.writerStop.load() !== 0 || failed) break;
      let gotWake = false;
      try {
        gotWake =
          (await conn.outWake.receive(conn.stopper.signal.clone())) !== null;
      } catch (_e) {}
      if (!gotWake) {
        if (failed || conn.closed.load() !== 0) break;
        const tail = conn.outQueue.update((q): u8[][] => q.splice(0));
        if (tail.length === 0) break;
        let combined: u8[] = [];
        for (const f of tail) Http1.append(combined, f);
        try {
          await conn.conn.write(combined);
        } catch (_e) {}
        break;
      }
      continue;
    }
    if (failed) continue;
    let combined: u8[] = [];
    for (const f of batch) {
      if (combined.length > 0 && combined.length + f.length > 32768) {
        const piece = combined.splice(0);
        try {
          await conn.conn.write(piece, conn.stopper.signal.clone());
        } catch (_e) {
          failed = true;
          conn.closed.store(1);
          conn.stopper.abort();
          conn.readStopper.abort();
          conn.conn.shutdown("both");
          break;
        }
      }
      Http1.append(combined, f);
    }
    if (!failed && combined.length > 0) {
      try {
        await conn.conn.write(combined, conn.stopper.signal.clone());
      } catch (_e) {
        failed = true;
        conn.closed.store(1);
        conn.stopper.abort();
        conn.readStopper.abort();
        conn.conn.shutdown("both");
      }
    }
  }
  conn.writerDone.close();
}

async function __grpcH2Fill(
  conn: Ref<TcpStream>,
  buffer: Mut<u8[]>,
  need: i64,
  signal: Ref<AbortSignal>,
): Promise<i64> {
  while ((buffer.length as i64) < need) {
    try {
      const got = await conn.read(65536, signal.clone());
      if (got.length === 0) return 0;
      for (const b of got) buffer.push(b);
    } catch (_e) {
      return -1;
    }
  }
  return 1;
}

function __grpcH2Fault(kind: i64, flags: i64, id: i64, length: i64): i64 {
  const single = kind === 4 || kind === 6 || kind === 7;
  if (single ? id !== 0 : id === 0 && (kind <= 3 || kind === 9)) return 1;
  if (kind === 2) return length === 5 ? 0 : 6;
  if (kind === 3 || kind === 8) return length === 4 ? 0 : 6;
  if (kind === 4) {
    const right = (flags & 1) !== 0 ? length === 0 : length % 6 === 0;
    return right ? 0 : 6;
  }
  if (kind === 6) return length === 8 ? 0 : 6;
  if (kind === 7) return length >= 8 ? 0 : 6;
  return 0;
}

async function __grpcH2Reader(conn: __GrpcH2Conn): Promise<void> {
  let buffer: u8[] = [];
  let hpack = new Http2Hpack(65536);
  let continuing: i64 = 0;
  let continuingEnds = false;
  let fragments: u8[] = [];
  let connOwed: i64 = 0;
  let lastStreamId: i64 = 0;
  let failReason = "gRPC HTTP/2 connection closed";

  const readSig = conn.readStopper.signal;
  while (true) {
    if (readSig.aborted) break;
    const head = await __grpcH2Fill(conn.conn, buffer, 9, readSig);
    if (head !== 1) {
      if (head === 0) failReason = "gRPC peer closed the HTTP/2 connection";
      break;
    }
    const length = Http2.frameLength(buffer);
    if (length > 16384) {
      failReason = "server sent an HTTP/2 frame larger than 16 KiB";
      break;
    }
    const whole = await __grpcH2Fill(conn.conn, buffer, 9 + length, readSig);
    if (whole !== 1) {
      if (whole === 0) failReason = "gRPC peer closed the HTTP/2 connection";
      break;
    }
    const f = Http2.take(buffer);
    if (continuing !== 0 && (f.kind !== 9 || f.id !== continuing)) {
      failReason = "protocol error: expected CONTINUATION frame";
      break;
    }
    if (continuing === 0 && f.kind === 9) {
      failReason = "protocol error: unexpected CONTINUATION frame";
      break;
    }
    if (__grpcH2Fault(f.kind, f.flags, f.id, length) !== 0 || f.kind === 5) {
      failReason = "protocol error: invalid HTTP/2 frame";
      break;
    }

    if (f.kind === 4) {
      // SETTINGS
      if ((f.flags & 1) !== 0) continue;
      let initial: i64 = -1;
      for (let i: usize = 0; i + 5 < f.payload.length; i += 6) {
        const key = ((f.payload[i] as i64) << 8) | (f.payload[i + 1] as i64);
        const value = Http2.u32(f.payload, i + 2);
        if (key === 4) {
          if (value > 2147483647) {
            failReason = "peer SETTINGS_INITIAL_WINDOW_SIZE overflow";
            initial = -2;
            break;
          }
          initial = value;
        } else if (key === 5 && value >= 16384 && value <= 16777215) {
          conn.maxFrameSize.store(value < 65536 ? value : 65536);
        }
      }
      if (initial === -2) break;
      if (initial >= 0) {
        const delta = initial - conn.initialWindow.exchange(initial);
        const winOverflow = conn.windows.update((w): boolean => {
          for (const k of w.sizes.keys()) {
            if (k !== 0) {
              const next = w.sizes.get(k)! + delta;
              if (next > 2147483647) return true;
              w.sizes.set(k, next);
            }
          }
          return false;
        });
        if (winOverflow) {
          failReason =
            "flow control error: SETTINGS_INITIAL_WINDOW_SIZE overflow";
          break;
        }
        if (delta > 0) __grpcH2WakeAllWindows(conn);
      }
      const ackPayload: u8[] = [];
      __grpcH2Enqueue(conn, Http2.frame(4, 1, 0, ackPayload));
      conn.ready.close();
    } else if (f.kind === 6) {
      // PING
      if ((f.flags & 1) === 0) {
        __grpcH2Enqueue(conn, Http2.frame(6, 1, 0, f.payload));
      }
    } else if (f.kind === 8) {
      // WINDOW_UPDATE
      const inc = Http2.u32(f.payload, 0) & 2147483647;
      if (inc === 0) {
        failReason = "protocol error: WINDOW_UPDATE increment of 0";
        break;
      }
      const id = f.id;
      const res = conn.windows.update(
        (w): { overflow: boolean; existed: boolean } => {
          const cur = w.sizes.get(id);
          if (cur === null) return { overflow: false, existed: false };
          const next = cur + inc;
          if (next > 2147483647) return { overflow: true, existed: true };
          w.sizes.set(id, next);
          return { overflow: false, existed: true };
        },
      );
      if (res.overflow) {
        failReason = "peer WINDOW_UPDATE overflow";
        break;
      }
      if (inc > 0 && res.existed) {
        if (id === 0) __grpcH2WakeAllWindows(conn);
        else __grpcH2WakeWindow(conn, id);
      }
    } else if (f.kind === 7) {
      // GOAWAY: mark connection draining so new calls open a fresh connection;
      // fail streams > lastStreamId with UNAVAILABLE, let <= lastStreamId finish.
      const lastStreamId = Http2.u32(f.payload, 0) & 2147483647;
      const errCode = Http2.u32(f.payload, 4);
      conn.goaway.store(1);
      const refused = conn.streams.update((m): __GrpcH2Stream[] => {
        let out: __GrpcH2Stream[] = [];
        let ids: i64[] = [];
        for (const [sid, st] of m.entries()) {
          if (sid > lastStreamId) {
            out.push(st.clone());
            ids.push(sid);
          }
        }
        for (const sid of ids) m.delete(sid);
        return out;
      });
      for (const st of refused) {
        __grpcH2ForgetWindow(conn, st.id);
        __grpcH2FailStream(
          st,
          GrpcStatus.UNAVAILABLE,
          "server sent GOAWAY (code " + String(errCode) + ")",
        );
      }
      const empty = conn.streams.update((m): boolean => m.size === 0);
      if (empty) break;
    } else if (f.kind === 3) {
      // RST_STREAM
      const errCode = Http2.u32(f.payload, 0);
      const st = conn.streams.update((m): __GrpcH2Stream | null => {
        const found = m.get(f.id);
        if (found !== null) m.delete(f.id);
        return found;
      });
      __grpcH2ForgetWindow(conn, f.id);
      if (st !== null) {
        __grpcH2FailStream(
          st,
          __grpcH2ResetCodeToStatus(errCode),
          "stream reset by server with HTTP/2 error " + String(errCode),
        );
      }
      __grpcH2MaybeDrainClose(conn);
    } else if (f.kind === 1 || f.kind === 9) {
      // HEADERS or CONTINUATION
      const opening = f.kind === 1;
      const frag = opening
        ? Http2.unpadded(f.payload, f.flags, true)
        : f.payload;
      if (frag === null) {
        failReason = "malformed HEADERS frame";
        break;
      }
      if (opening) {
        continuing = f.id;
        continuingEnds = (f.flags & 1) !== 0;
        fragments = [];
      }
      Http1.append(fragments, frag);
      if (fragments.length > 65536) {
        failReason = "response header block exceeded 64 KiB";
        break;
      }
      if ((f.flags & 4) === 0) continue;
      const sid = continuing;
      const ends = continuingEnds;
      continuing = 0;
      const decoded = hpack.decode(fragments.splice(0), 4096);
      if (decoded === null) {
        failReason = "invalid HPACK in response headers";
        break;
      }
      const st = conn.streams.update((m): __GrpcH2Stream | null => {
        const found = m.get(sid);
        return found !== null ? found.clone() : null;
      });
      if (st === null) continue;
      if (st.headersReceived.load() !== 0) {
        let trailers = new Headers();
        for (let i: usize = 0; i + 1 < decoded.length; i += 2) {
          if (!decoded[i].startsWith(":"))
            trailers.append(decoded[i], decoded[i + 1]);
        }
        __grpcH2PushEvent(st, {
          kind: 3,
          status: 0,
          headers: trailers,
          data: [],
          frameLen: 0,
          error: "",
          code: 0,
        });
      } else {
        let code: i64 = -1;
        let given = new Headers();
        for (let i: usize = 0; i + 1 < decoded.length; i += 2) {
          if (decoded[i] === ":status") code = Http1.digits(decoded[i + 1]);
          else if (!decoded[i].startsWith(":"))
            given.append(decoded[i], decoded[i + 1]);
        }
        if (code >= 200) {
          st.headersReceived.store(1);
          __grpcH2PushEvent(st, {
            kind: 1,
            status: code,
            headers: given,
            data: [],
            frameLen: 0,
            error: "",
            code: 0,
          });
        }
      }
      if (ends) {
        conn.streams.update((m) => {
          m.delete(sid);
        });
        __grpcH2ForgetWindow(conn, sid);
        if (st.headersReceived.load() === 0) {
          __grpcH2FailStream(
            st,
            GrpcStatus.INTERNAL,
            "HTTP/2 stream ended before response headers",
          );
        } else {
          __grpcH2FinishStream(st);
        }
        __grpcH2MaybeDrainClose(conn);
      }
    } else if (f.kind === 0) {
      // DATA
      const sid = f.id;
      const ends = (f.flags & 1) !== 0;
      const piece = Http2.unpadded(f.payload, f.flags, false);
      if (piece === null) {
        failReason = "malformed DATA frame";
        break;
      }
      // Replenish connection-level receive window as frames are demultiplexed so one
      // slow/backpressured stream cannot stall other streams on the same connection.
      connOwed += length;
      if (connOwed >= __GRPC_H2_WIN_UPDATE_THRESHOLD) {
        __grpcH2Enqueue(conn, Http2.windowUpdate(0, connOwed));
        connOwed = 0;
      }
      const st = conn.streams.update((m): __GrpcH2Stream | null => {
        const found = m.get(sid);
        return found !== null ? found.clone() : null;
      });
      if (st !== null) {
        if (st.headersReceived.load() === 0) {
          conn.streams.update((m) => {
            m.delete(sid);
          });
          __grpcH2ForgetWindow(conn, sid);
          __grpcH2Enqueue(conn, Http2.reset(sid, 1));
          __grpcH2FailStream(
            st,
            GrpcStatus.INTERNAL,
            "protocol error: DATA frame arrived before response headers",
          );
          __grpcH2MaybeDrainClose(conn);
        } else {
          const hasBytes = piece.length > 0;
          const pushed = st.queue.update(
            (q): { wake: boolean; flowErr: boolean } => {
              if (q.closed) return { wake: false, flowErr: false };
              q.recvRoom -= length;
              if (q.recvRoom < 0) {
                q.closed = true;
                return { wake: false, flowErr: true };
              }
              if (hasBytes || length > 0) {
                q.events.push({
                  kind: 2,
                  status: 0,
                  headers: new Headers(),
                  data: piece,
                  frameLen: length,
                  error: "",
                  code: 0,
                });
              }
              return { wake: hasBytes || length > 0, flowErr: false };
            },
          );
          if (pushed.flowErr) {
            conn.streams.update((m) => {
              m.delete(sid);
            });
            __grpcH2ForgetWindow(conn, sid);
            __grpcH2Enqueue(conn, Http2.reset(sid, 3));
            __grpcH2FailStream(
              st,
              GrpcStatus.INTERNAL,
              "server exceeded HTTP/2 stream flow-control window",
            );
            __grpcH2MaybeDrainClose(conn);
          } else if (ends) {
            conn.streams.update((m) => {
              m.delete(sid);
            });
            __grpcH2ForgetWindow(conn, sid);
            __grpcH2FinishStream(st);
            __grpcH2MaybeDrainClose(conn);
          } else if (pushed.wake) {
            st.wake.trySend(true);
          }
        }
      }
    }
  }

  conn.closed.store(1);
  conn.goaway.store(1);
  conn.ready.close();
  const leftover = conn.streams.update((m): __GrpcH2Stream[] => {
    let out: __GrpcH2Stream[] = [];
    for (const st of m.values()) out.push(st.clone());
    m.clear();
    return out;
  });
  for (const st of leftover) {
    __grpcH2ForgetWindow(conn, st.id);
    __grpcH2FailStream(st, GrpcStatus.UNAVAILABLE, failReason);
  }
  __grpcH2WakeAllWindows(conn);
  conn.writerStop.store(1);
  conn.outWake.close();
  conn.stopper.abort();
  await conn.writerDone.receive();
  conn.conn.shutdown("both");
}

async function __grpcH2SendData(
  conn: Ref<__GrpcH2Conn>,
  id: i64,
  payload: Ref<u8[]>,
  endStream: boolean,
  callSignal: Ref<AbortSignal>,
): Promise<boolean> throws AbortError {
  const n = payload.length as i64;
  if (n === 0) {
    if (!endStream) return true;
    __grpcH2Enqueue(conn, Http2.frame(0, 1, id, payload));
    return true;
  }
  let at: i64 = 0;
  while (at < n) {
    if (callSignal.aborted) throw new AbortError();
    if (conn.closed.load() !== 0 || conn.stopper.signal.aborted) return false;
    const most = conn.maxFrameSize.load();
    const left = n - at;
    const want = left < most ? left : most;
    const step = conn.windows.update(
      (w): { take: i64; wait: Channel<boolean> | null } => {
        const c = w.sizes.get(0);
        const s = w.sizes.get(id);
        if (c === null || s === null) return { take: -1, wait: null };
        let t = want;
        if (c < t) t = c;
        if (s < t) t = s;
        if (t > 0) {
          w.sizes.set(0, c - t);
          w.sizes.set(id, s - t);
          return { take: t, wait: null };
        }
        const ch = new Channel<boolean>(1);
        w.waiters.set(id, ch.clone());
        return { take: 0, wait: ch };
      },
    );
    if (step.take < 0) return false;
    if (step.take === 0) {
      const wait = step.wait!;
      const waitSig = AbortSignal.any([
        callSignal.clone(),
        conn.stopper.signal.clone(),
      ]);
      try {
        await wait.receive(waitSig);
      } catch (_e) {
        if (callSignal.aborted) throw new AbortError();
        return false;
      }
      continue;
    }
    let chunk: u8[] = [];
    chunk.reserve(step.take);
    for (let i = at; i < at + step.take; i++) chunk.push(payload[i as usize]);
    at += step.take;
    const flags = endStream && at === n ? 1 : 0;
    __grpcH2Enqueue(conn, Http2.frame(0, flags, id, chunk));
  }
  return true;
}

async function __grpcH2Connect(
  url: string,
  u: Ref<URL>,
  secure: boolean,
  signal: Ref<AbortSignal>,
): Promise<__GrpcH2Conn> throws GrpcError | IoError | AbortError {
  const host = u.hostname.startsWith("[")
    ? u.hostname.slice(1, (u.hostname.length as i64) - 1)
    : u.hostname;
  const port =
    u.port.length === 0 ? (secure ? 443 : 80) : (parseInt(u.port) ?? 80);
  const tcp = await TcpStream.connect(host, port, signal.clone());
  if (secure) {
    try {
      const chosen = await __tlsClientOffering(
        tcp,
        host,
        "",
        "h2",
        signal.clone(),
      );
      if (chosen !== "h2") {
        tcp.shutdown("both");
        throw new GrpcError(
          GrpcStatus.UNAVAILABLE,
          "the server at " +
            u.host +
            " didn't agree to HTTP/2, which gRPC needs",
        );
      }
    } catch (e) {
      tcp.shutdown("both");
      throw e;
    }
  }
  let sizes = new Map<i64, i64>();
  sizes.set(0, 65535);
  let opening = Http2.preface();
  const settingsPairs: i64[] = [2, 0, 6, 65536];
  for (const b of Http2.settings(settingsPairs)) opening.push(b);
  // Widen the connection-level receive window so a single backpressured stream
  // (bounded by its 65535-byte per-stream window) cannot stall other streams.
  const connWinBoost = __GRPC_H2_CONN_WIN_TARGET - 65535;
  for (const b of Http2.windowUpdate(0, connWinBoost)) opening.push(b);

  const state: __GrpcH2Conn = shared({
    url: url,
    conn: tcp,
    scheme: secure ? "https" : "http",
    authority: u.host,
    outQueue: new Lock<u8[][]>([opening]),
    outWake: new Channel<boolean>(1),
    writerStop: new Atomic(0),
    writerDone: new Channel<boolean>(1),
    ready: new Channel<boolean>(1),
    stopper: new AbortController(),
    readStopper: new AbortController(),
    closed: new Atomic(0),
    goaway: new Atomic(0),
    nextStreamId: new Atomic(1),
    maxFrameSize: new Atomic(16384),
    initialWindow: new Atomic(65535),
    streams: new Lock<Map<i64, __GrpcH2Stream>>(new Map()),
    windows: new Lock<__GrpcH2Windows>({
      sizes: sizes,
      waiters: new Map<i64, Channel<boolean>>(),
    }),
  });
  state.outWake.trySend(true);
  spawn(__grpcH2Writer(state.clone()));
  spawn(__grpcH2Reader(state.clone()));
  try {
    await state.ready.receive(signal.clone());
  } catch (e) {
    __grpcH2CloseConn(state);
    throw e;
  }
  if (state.closed.load() !== 0) {
    throw new GrpcError(
      GrpcStatus.UNAVAILABLE,
      "gRPC HTTP/2 connection closed during handshake",
    );
  }
  return state;
}

function __grpcH2NewStream(id: i64): __GrpcH2Stream {
  return shared({
    id: id,
    queue: new Lock<__GrpcH2StreamQueue>({
      events: [],
      closed: false,
      recvRoom: __GRPC_H2_INIT_STREAM_WIN,
      recvOwed: 0,
    }),
    wake: new Channel<boolean>(1),
    ended: new Atomic(0),
    headersReceived: new Atomic(0),
  });
}

function __grpcH2OpenStream(
  conn: Ref<__GrpcH2Conn>,
  path: string,
  headers: Ref<Headers>,
  bodyLen: i64,
): __GrpcH2Stream | null throws IoError {
  let block: u8[] = [];
  Http2.putField(block, ":method", "POST");
  Http2.putField(block, ":scheme", conn.scheme);
  Http2.putField(block, ":authority", conn.authority);
  Http2.putField(block, ":path", path);
  for (const [name, value] of headers.entries()) {
    if (!Http1.isToken(name) || Http1.hasBreak(value))
      throw new IoError(
        "can't send the request: header '" +
          name +
          "' holds a line break or isn't a header name",
      );
    const te = name === "te" && value !== "trailers";
    if (!Http2.connectionField(name) && name !== "content-length" && !te)
      Http2.putField(block, name, value);
  }
  if (!headers.has("accept")) Http2.putField(block, "accept", "*/*");
  if (!headers.has("user-agent")) Http2.putField(block, "user-agent", "fish");
  if (bodyLen >= 0) Http2.putField(block, "content-length", String(bodyLen));
  const endOnHeaders = bodyLen === 0;
  return conn.streams.update((m): __GrpcH2Stream | null => {
    if (conn.closed.load() !== 0 || conn.goaway.load() !== 0) return null;
    const id = conn.nextStreamId.add(2);
    if (id > 2147483645) {
      conn.goaway.store(1);
      if (m.size === 0) conn.readStopper.abort();
      return null;
    }
    const st = __grpcH2NewStream(id);
    m.set(id, st.clone());
    const initWin = conn.initialWindow.load();
    conn.windows.update((w) => {
      w.sizes.set(id, initWin);
    });
    const frame = Http2.headers(
      id,
      block,
      endOnHeaders,
      conn.maxFrameSize.load(),
    );
    __grpcH2Enqueue(conn, frame);
    return st;
  });
}

type __GrpcClientInner = {
  timeout: i64 | null;
  defaultMeta: Lock<Map<string, string>>;
  defaultMetaError: string | null;
  lastHeaders: Lock<Map<string, string>>;
  lastTrailers: Lock<Map<string, string>>;
  conn: Lock<__GrpcH2Conn[]>;
  connectGate: Semaphore;
};

// Shared per-client state for generated @service clients: default timeout, default metadata,
// pooled multiplexed HTTP/2 connection, and the most recent call's response headers and trailers.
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
    const noConns: __GrpcH2Conn[] = [];
    this.#inner = shared<__GrpcClientInner>({
      timeout: timeout,
      defaultMeta: new Lock(defaultMeta),
      defaultMetaError: defaultMetaError,
      lastHeaders: new Lock(new Map<string, string>()),
      lastTrailers: new Lock(new Map<string, string>()),
      conn: new Lock(noConns),
      connectGate: new Semaphore(1),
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

  getActiveConn(this: Ref<this>, url: string): __GrpcH2Conn | null {
    return this.#inner.conn.update((list): __GrpcH2Conn | null => {
      if (list.length === 0) return null;
      const c = list[0].clone();
      if (c.url === url && c.closed.load() === 0 && c.goaway.load() === 0) {
        return c;
      }
      list.pop();
      return null;
    });
  }

  async acquireConn(
    this: Ref<this>,
    url: string,
    u: Ref<URL>,
    secure: boolean,
    signal: Ref<AbortSignal>,
    forceFresh: boolean,
  ): Promise<{ conn: __GrpcH2Conn; reused: boolean }> throws
    GrpcError | IoError | AbortError {
    if (!forceFresh) {
      const existing = this.getActiveConn(url);
      if (existing !== null) return { conn: existing, reused: true };
    }
    const _permit = await this.#inner.connectGate.acquire();
    if (signal.aborted) throw new AbortError();
    if (!forceFresh) {
      const existing = this.getActiveConn(url);
      if (existing !== null) return { conn: existing, reused: true };
    }
    const fresh = await __grpcH2Connect(url, u, secure, signal);
    this.#inner.conn.update((list) => {
      list.splice(0);
      list.push(fresh.clone());
    });
    return { conn: fresh, reused: false };
  }

  close(this: Ref<this>): void {
    const c = this.#inner.conn.update((list): __GrpcH2Conn | null => {
      if (list.length === 0) return null;
      return list.pop();
    });
    if (c !== null) __grpcH2CloseConn(c);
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
  let replies: u8[][] = [];
  for await (const msg of grpcServerStream(
    url,
    path,
    message,
    state.clone(),
    options,
  )) {
    replies.push(msg);
  }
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

// Streams reply messages as their gRPC frames complete over a multiplexed HTTP/2 connection,
// sending per-stream WINDOW_UPDATE frames as data is consumed, sending RST_STREAM(CANCEL) on
// deadline/abort, and replacing closed or GOAWAY connections automatically.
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
  const prepared = grpcPrepareCall(
    state,
    options !== undefined ? options : null,
  );
  const body = grpcFrame(message);

  let attempt: i64 = 0;
  let retryErr: GrpcError | null = null;
  while (attempt < 2) {
    let conn: __GrpcH2Conn;
    let reused = false;
    try {
      const got = await state.acquireConn(
        url,
        u,
        secure,
        prepared.callSignal,
        attempt > 0,
      );
      conn = got.conn;
      reused = got.reused;
    } catch (e) {
      if (e instanceof AbortError)
        throw grpcMapAbort(prepared.userSignal, prepared.deadlineSignal);
      if (retryErr !== null) throw retryErr;
      throw e;
    }

    const opened = __grpcH2OpenStream(
      conn,
      path,
      prepared.headers,
      body.length as i64,
    );
    if (opened === null) {
      attempt += 1;
      continue;
    }
    const st = opened;
    let resHeaders = new Headers();
    let trailers = new Headers();
    let pending: u8[] = [];
    let gotHeaders = false;
    let streamDone = false;
    let shouldRetry = false;

    try {
      if (body.length > 0) {
        const sentOk = await __grpcH2SendData(
          conn,
          st.id,
          body,
          true,
          prepared.callSignal,
        );
        if (!sentOk) {
          if (reused && attempt === 0 && !prepared.callSignal.aborted) {
            retryErr = new GrpcError(
              GrpcStatus.UNAVAILABLE,
              "gRPC HTTP/2 connection closed while sending request",
            );
            shouldRetry = true;
          } else {
            throw new GrpcError(
              GrpcStatus.UNAVAILABLE,
              "gRPC HTTP/2 connection closed while sending request",
            );
          }
        }
      }

      while (!shouldRetry && !streamDone) {
        const snap = st.queue.update(
          (q): { events: __GrpcH2Event[]; closed: boolean } => {
            const out = q.events.splice(0);
            return { events: out, closed: q.closed };
          },
        );
        if (snap.events.length === 0) {
          if (snap.closed) {
            streamDone = true;
            break;
          }
          await st.wake.receive(prepared.callSignal.clone());
          continue;
        }
        for (const ev of snap.events) {
          if (ev.kind === 1) {
            gotHeaders = true;
            if (ev.status !== 200)
              throw new GrpcError(
                ev.status === 404 ? 12 : 14,
                "the server answered " +
                  path +
                  " with HTTP status " +
                  String(ev.status),
              );
            resHeaders = ev.headers.clone();
            const resMeta = grpcExtractMetadata(resHeaders);
            state.setLastHeaders(resMeta.clone());
            if (options !== undefined && options.onHeaders !== undefined)
              options.onHeaders(resMeta);
          } else if (ev.kind === 2) {
            for (const b of ev.data) pending.push(b);
            // Validate the 5-byte gRPC frame prefix before issuing any WINDOW_UPDATE
            // so an oversized length prefix is rejected immediately without buffering.
            if (pending.length >= 5) {
              if (pending[0] !== 0)
                throw new GrpcError(
                  12,
                  "compressed gRPC messages aren't supported",
                );
              const declared =
                ((pending[1] as i64) << 24) |
                ((pending[2] as i64) << 16) |
                ((pending[3] as i64) << 8) |
                (pending[4] as i64);
              if (declared > __GRPC_H2_MAX_MESSAGE_BYTES)
                throw new GrpcError(
                  GrpcStatus.RESOURCE_EXHAUSTED,
                  "gRPC message exceeds maximum size",
                );
            }
            // Replenish per-stream receive window as data is consumed by this stream.
            if (ev.frameLen > 0) {
              const grant = st.queue.update((q): i64 => {
                if (q.closed) return 0;
                q.recvOwed += ev.frameLen;
                if (q.recvOwed >= __GRPC_H2_WIN_UPDATE_THRESHOLD) {
                  const g = q.recvOwed;
                  q.recvRoom += g;
                  q.recvOwed = 0;
                  return g;
                }
                return 0;
              });
              if (grant > 0 && st.ended.load() === 0) {
                __grpcH2Enqueue(conn, Http2.windowUpdate(st.id, grant));
              }
            }
            while (pending.length >= 5) {
              if (pending[0] !== 0)
                throw new GrpcError(
                  12,
                  "compressed gRPC messages aren't supported",
                );
              const msgLen =
                ((pending[1] as i64) << 24) |
                ((pending[2] as i64) << 16) |
                ((pending[3] as i64) << 8) |
                (pending[4] as i64);
              if (msgLen > __GRPC_H2_MAX_MESSAGE_BYTES)
                throw new GrpcError(
                  GrpcStatus.RESOURCE_EXHAUSTED,
                  "gRPC message exceeds maximum size",
                );
              const n = msgLen as usize;
              if (pending.length < 5 + n) break;
              const msg = pending.slice(5, (5 + n) as i64);
              pending = pending.splice((5 + n) as i64);
              yield msg;
            }
          } else if (ev.kind === 3) {
            trailers = ev.headers.clone();
          } else if (ev.kind === 4) {
            streamDone = true;
            break;
          } else if (ev.kind === 5) {
            if (
              reused &&
              !gotHeaders &&
              attempt === 0 &&
              ev.code === GrpcStatus.UNAVAILABLE &&
              !prepared.callSignal.aborted
            ) {
              retryErr = new GrpcError(ev.code, ev.error.clone());
              shouldRetry = true;
              break;
            }
            throw new GrpcError(ev.code, ev.error.clone());
          }
        }
      }
    } catch (e) {
      __grpcH2CancelStream(conn, st);
      if (e instanceof AbortError)
        throw grpcMapAbort(prepared.userSignal, prepared.deadlineSignal);
      throw e;
    } finally {
      if (!streamDone) __grpcH2CancelStream(conn, st);
    }

    if (shouldRetry) {
      attempt += 1;
      continue;
    }

    const trailerMeta = grpcExtractMetadata(trailers);
    state.setLastTrailers(trailerMeta.clone());
    if (options !== undefined && options.onTrailers !== undefined)
      options.onTrailers(trailerMeta.clone());
    if (pending.length > 0)
      throw new GrpcError(
        13,
        "a gRPC message's frame is cut short",
        trailerMeta,
      );
    const said = trailers.get("grpc-status") ?? resHeaders.get("grpc-status");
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
          trailers.get("grpc-message") ?? resHeaders.get("grpc-message") ?? "",
        ),
        trailerMeta,
      );
    return;
  }
  if (retryErr !== null) throw retryErr;
  throw new GrpcError(
    GrpcStatus.UNAVAILABLE,
    "gRPC HTTP/2 connection unavailable",
  );
}

// One step pulled from an outgoing client request stream, or an abort when the call/stream ends.
// kind: 0 = done, 1 = bytes, 2 = aborted
type __GrpcSendStep = {
  kind: i64;
  bytes: u8[];
};

async function __grpcPullReqStep(
  reqs: Mut<Dyn<AsyncGenerator<u8[]>>>,
): Promise<__GrpcSendStep> {
  const r = await reqs.next();
  if (r.done !== false) return { kind: 0, bytes: [] };
  return { kind: 1, bytes: r.value };
}

async function __grpcAbortReqStep(
  signal: Ref<AbortSignal>,
): Promise<__GrpcSendStep> {
  while (!signal.aborted) {
    try {
      await sleep(86400000, signal.clone());
    } catch (_e) {}
  }
  return { kind: 2, bytes: [] };
}

async function __grpcNextReqOrAbort(
  reqs: Mut<Dyn<AsyncGenerator<u8[]>>>,
  signal: Ref<AbortSignal>,
): Promise<__GrpcSendStep> {
  if (signal.aborted) return { kind: 2, bytes: [] };
  const done = new AbortController();
  const raceStop = AbortSignal.any([signal.clone(), done.signal]);
  const step = await Promise.race([
    __grpcPullReqStep(reqs),
    __grpcAbortReqStep(raceStop),
  ]);
  done.abort();
  return step;
}

async function grpcClientStream(
  url: string,
  path: string,
  requests: Dyn<AsyncGenerator<u8[]>>,
  state: GrpcClientState,
  options?: GrpcCallOptions,
): Promise<u8[]> throws GrpcError | IoError | AbortError {
  let replies: u8[][] = [];
  for await (const msg of grpcBidiStream(url, path, requests, state, options)) {
    replies.push(msg);
  }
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

// Runs a full-duplex bidirectional (or client-streaming) gRPC call over the shared multiplexed
// HTTP/2 connection. Outgoing request frames are sent concurrently with receiving live response
// frames, honoring send and receive flow-control windows, independent half-close in each
// direction, early server termination, and client cancellation / deadline / early break.
async function* grpcBidiStream(
  url: string,
  path: string,
  requests: Dyn<AsyncGenerator<u8[]>>,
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
  const prepared = grpcPrepareCall(
    state,
    options !== undefined ? options : null,
  );

  // Acquire an active HTTP/2 connection and open a stream with END_STREAM = false.
  // Retry once if the pooled connection was already draining/closed before we pull any request.
  let conn: __GrpcH2Conn | null = null;
  let st: __GrpcH2Stream | null = null;
  let attempt: i64 = 0;
  while (attempt < 2) {
    let candidate: __GrpcH2Conn;
    try {
      const got = await state.acquireConn(
        url,
        u,
        secure,
        prepared.callSignal,
        attempt > 0,
      );
      candidate = got.conn;
    } catch (e) {
      if (e instanceof AbortError)
        throw grpcMapAbort(prepared.userSignal, prepared.deadlineSignal);
      throw e;
    }
    const opened = __grpcH2OpenStream(candidate, path, prepared.headers, -1);
    if (opened !== null) {
      conn = candidate;
      st = opened;
      break;
    }
    attempt += 1;
  }
  if (conn === null || st === null)
    throw new GrpcError(
      GrpcStatus.UNAVAILABLE,
      "gRPC HTTP/2 connection unavailable",
    );

  const activeConn = conn;
  const activeSt = st;
  const sendStop = new AbortController();
  const sendSig = AbortSignal.any([
    prepared.callSignal.clone(),
    sendStop.signal,
  ]);
  const sendConn = activeConn.clone();
  const sendSt = activeSt.clone();
  const sendErrBox: __GrpcStreamErrBox = shared({
    errs: new Lock<GrpcError[]>([]),
  });
  const sendErrOut = sendErrBox.clone();
  const senderDone = new Channel<boolean>(1);
  const senderDoneOut = senderDone.clone();

  spawn(async () => {
    let reqs = requests;
    try {
      while (!sendSig.aborted && sendSt.ended.load() === 0) {
        const step = await __grpcNextReqOrAbort(reqs, sendSig);
        if (step.kind === 2 || sendSig.aborted || sendSt.ended.load() !== 0)
          break;
        if (step.kind === 0) {
          if (sendSt.ended.load() === 0 && !sendSig.aborted) {
            const empty: u8[] = [];
            await __grpcH2SendData(sendConn, sendSt.id, empty, true, sendSig);
          }
          break;
        }
        if ((step.bytes.length as i64) > __GRPC_H2_MAX_MESSAGE_BYTES) {
          sendErrOut.errs.update((es) => {
            es.push(
              new GrpcError(
                GrpcStatus.RESOURCE_EXHAUSTED,
                "gRPC request message exceeds maximum size",
              ),
            );
          });
          __grpcH2CancelStream(sendConn, sendSt);
          break;
        }
        const frame = grpcFrame(step.bytes);
        const ok = await __grpcH2SendData(
          sendConn,
          sendSt.id,
          frame,
          false,
          sendSig,
        );
        if (!ok) break;
      }
    } catch (_e) {}
    senderDoneOut.close();
  });

  let resHeaders = new Headers();
  let trailers = new Headers();
  let pending: u8[] = [];
  let streamDone = false;

  try {
    while (!streamDone) {
      const snap = activeSt.queue.update(
        (q): { events: __GrpcH2Event[]; closed: boolean } => {
          const out = q.events.splice(0);
          return { events: out, closed: q.closed };
        },
      );
      if (snap.events.length === 0) {
        if (snap.closed) {
          streamDone = true;
          break;
        }
        await activeSt.wake.receive(prepared.callSignal.clone());
        continue;
      }
      for (const ev of snap.events) {
        if (ev.kind === 1) {
          if (ev.status !== 200)
            throw new GrpcError(
              ev.status === 404 ? 12 : 14,
              "the server answered " +
                path +
                " with HTTP status " +
                String(ev.status),
            );
          resHeaders = ev.headers.clone();
          const resMeta = grpcExtractMetadata(resHeaders);
          state.setLastHeaders(resMeta.clone());
          if (options !== undefined && options.onHeaders !== undefined)
            options.onHeaders(resMeta);
        } else if (ev.kind === 2) {
          for (const b of ev.data) pending.push(b);
          if (pending.length >= 5) {
            if (pending[0] !== 0)
              throw new GrpcError(
                12,
                "compressed gRPC messages aren't supported",
              );
            const declared =
              ((pending[1] as i64) << 24) |
              ((pending[2] as i64) << 16) |
              ((pending[3] as i64) << 8) |
              (pending[4] as i64);
            if (declared > __GRPC_H2_MAX_MESSAGE_BYTES)
              throw new GrpcError(
                GrpcStatus.RESOURCE_EXHAUSTED,
                "gRPC message exceeds maximum size",
              );
          }
          if (ev.frameLen > 0) {
            const grant = activeSt.queue.update((q): i64 => {
              if (q.closed) return 0;
              q.recvOwed += ev.frameLen;
              if (q.recvOwed >= __GRPC_H2_WIN_UPDATE_THRESHOLD) {
                const g = q.recvOwed;
                q.recvRoom += g;
                q.recvOwed = 0;
                return g;
              }
              return 0;
            });
            if (grant > 0 && activeSt.ended.load() === 0) {
              __grpcH2Enqueue(
                activeConn,
                Http2.windowUpdate(activeSt.id, grant),
              );
            }
          }
          while (pending.length >= 5) {
            if (pending[0] !== 0)
              throw new GrpcError(
                12,
                "compressed gRPC messages aren't supported",
              );
            const msgLen =
              ((pending[1] as i64) << 24) |
              ((pending[2] as i64) << 16) |
              ((pending[3] as i64) << 8) |
              (pending[4] as i64);
            if (msgLen > __GRPC_H2_MAX_MESSAGE_BYTES)
              throw new GrpcError(
                GrpcStatus.RESOURCE_EXHAUSTED,
                "gRPC message exceeds maximum size",
              );
            const n = msgLen as usize;
            if (pending.length < 5 + n) break;
            const msg = pending.slice(5, (5 + n) as i64);
            pending = pending.splice((5 + n) as i64);
            yield msg;
          }
        } else if (ev.kind === 3) {
          trailers = ev.headers.clone();
        } else if (ev.kind === 4) {
          streamDone = true;
          break;
        } else if (ev.kind === 5) {
          throw new GrpcError(ev.code, ev.error.clone());
        }
      }
    }
  } catch (e) {
    sendStop.abort();
    __grpcH2CancelStream(activeConn, activeSt);
    await senderDone.receive();
    const sendErr = sendErrBox.errs.update((es): GrpcError | null => es.pop());
    if (sendErr !== null) throw sendErr;
    if (e instanceof AbortError)
      throw grpcMapAbort(prepared.userSignal, prepared.deadlineSignal);
    throw e;
  } finally {
    sendStop.abort();
    if (!streamDone) __grpcH2CancelStream(activeConn, activeSt);
  }
  await senderDone.receive();

  const sendErr = sendErrBox.errs.update((es): GrpcError | null => es.pop());
  if (sendErr !== null) throw sendErr;

  const trailerMeta = grpcExtractMetadata(trailers);
  state.setLastTrailers(trailerMeta.clone());
  if (options !== undefined && options.onTrailers !== undefined)
    options.onTrailers(trailerMeta.clone());
  if (pending.length > 0)
    throw new GrpcError(13, "a gRPC message's frame is cut short", trailerMeta);
  const said = trailers.get("grpc-status") ?? resHeaders.get("grpc-status");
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
        trailers.get("grpc-message") ?? resHeaders.get("grpc-message") ?? "",
      ),
      trailerMeta,
    );
}

// Standard grpc.health.v1.HealthCheckResponse.ServingStatus values.
export const ServingStatus = {
  UNKNOWN: 0,
  SERVING: 1,
  NOT_SERVING: 2,
  SERVICE_UNKNOWN: 3,
};

// Request message for grpc.health.v1.Health/Check and Watch (string service = 1).
export class HealthCheckRequest {
  service: string;

  constructor(service?: string) {
    this.service = service !== undefined ? service : "";
  }

  __pbWrite(this: Ref<this>, out: Mut<u8[]>) {
    pbString(out, 1, this.service, false);
  }

  static __pbRead(reader: PbReader): HealthCheckRequest throws GrpcError {
    let r = reader;
    let m = new HealthCheckRequest();
    while (r.more()) {
      const key = r.pb_u64() as i64;
      const field = key >> 3;
      const wire = key & 7;
      if (field === 1 && wire === 2) {
        m.service = r.string();
        continue;
      }
      r.skip(wire);
    }
    return m;
  }

  toBinary(this: Ref<this>): u8[] {
    let out: u8[] = [];
    this.__pbWrite(out);
    return out;
  }

  static fromBinary(bytes: u8[]): HealthCheckRequest throws GrpcError {
    return HealthCheckRequest.__pbRead(new PbReader(bytes));
  }

  static __pbTry(bytes: u8[]): HealthCheckRequest | GrpcError {
    try {
      return HealthCheckRequest.fromBinary(bytes);
    } catch (e) {
      return e;
    }
  }
}

// Response message for grpc.health.v1.Health/Check and Watch (ServingStatus status = 1).
export class HealthCheckResponse {
  status: i64;

  constructor(status?: i64) {
    this.status = status !== undefined ? status : ServingStatus.UNKNOWN;
  }

  __pbWrite(this: Ref<this>, out: Mut<u8[]>) {
    pbInt(out, 1, this.status, false);
  }

  static __pbRead(reader: PbReader): HealthCheckResponse throws GrpcError {
    let r = reader;
    let m = new HealthCheckResponse();
    while (r.more()) {
      const key = r.pb_u64() as i64;
      const field = key >> 3;
      const wire = key & 7;
      if (field === 1 && wire === 0) {
        m.status = r.int64();
        continue;
      }
      r.skip(wire);
    }
    return m;
  }

  toBinary(this: Ref<this>): u8[] {
    let out: u8[] = [];
    this.__pbWrite(out);
    return out;
  }

  static fromBinary(bytes: u8[]): HealthCheckResponse throws GrpcError {
    return HealthCheckResponse.__pbRead(new PbReader(bytes));
  }
}

type __GrpcHealthWatcher = {
  service: string;
  ch: Channel<i64>;
};

type __GrpcHealthInner = {
  statuses: Lock<Map<string, i64>>;
  watchers: Lock<Map<i64, __GrpcHealthWatcher>>;
  nextWatcherId: Atomic<i64>;
  shuttingDown: Atomic<i64>;
};

type __GrpcHealthRecv = {
  kind: i64;
  status: i64;
};

async function grpcHealthPull(
  ch: Ref<Channel<i64>>,
): Promise<__GrpcHealthRecv> {
  const v = await ch.receive();
  if (v === null) return { kind: 0, status: 0 };
  return { kind: 1, status: v };
}

async function grpcHealthAbort(
  signal: Ref<AbortSignal>,
): Promise<__GrpcHealthRecv> {
  while (!signal.aborted) {
    try {
      await sleep(86400000, signal.clone());
    } catch (e) {}
  }
  return { kind: 0, status: 0 };
}

async function grpcHealthRecvOrAbort(
  ch: Ref<Channel<i64>>,
  signal: Ref<AbortSignal>,
): Promise<__GrpcHealthRecv> {
  if (signal.aborted) return { kind: 0, status: 0 };
  const done = new AbortController();
  const raceStop = AbortSignal.any([signal.clone(), done.signal]);
  const step = await Promise.race([
    grpcHealthPull(ch),
    grpcHealthAbort(raceStop),
  ]);
  done.abort();
  return step;
}

// Standard grpc.health.v1.Health state and service implementation.
// Tracks per-service ServingStatus ("" is overall server health, defaulting to SERVING)
// and broadcasts changes to active Watch streams.
export class HealthService {
  #inner: shared<__GrpcHealthInner>;

  constructor() {
    let initial = new Map<string, i64>();
    initial.set("", ServingStatus.SERVING);
    this.#inner = shared<__GrpcHealthInner>({
      statuses: new Lock(initial),
      watchers: new Lock(new Map<i64, __GrpcHealthWatcher>()),
      nextWatcherId: new Atomic(1),
      shuttingDown: new Atomic(0),
    });
  }

  // Sets the serving status for a service name ("" for overall server health) and notifies watchers.
  setStatus(this: Ref<this>, service: string, status: i64): void {
    const changed = this.#inner.statuses.update((m) => {
      const prev = m.get(service);
      m.set(service, status);
      return prev === null || prev !== status;
    });
    if (changed) {
      this.#inner.watchers.update((ws) => {
        for (const [_id, w] of ws) {
          if (w.service === service) w.ch.trySend(status);
        }
      });
    }
  }

  // Registers a service with default SERVING (or NOT_SERVING if shutting down) only if not already set.
  registerDefault(this: Ref<this>, service: string): void {
    const status =
      this.#inner.shuttingDown.load() !== 0
        ? ServingStatus.NOT_SERVING
        : ServingStatus.SERVING;
    const inserted = this.#inner.statuses.update((m) => {
      if (m.has(service)) return false;
      m.set(service, status);
      return true;
    });
    if (inserted) {
      this.#inner.watchers.update((ws) => {
        for (const [_id, w] of ws) {
          if (w.service === service) w.ch.trySend(status);
        }
      });
    }
  }

  // Clears a service's health entry and notifies watchers with SERVICE_UNKNOWN.
  clearStatus(this: Ref<this>, service: string): void {
    const existed = this.#inner.statuses.update((m) => {
      if (!m.has(service)) return false;
      m.delete(service);
      return true;
    });
    if (existed) {
      this.#inner.watchers.update((ws) => {
        for (const [_id, w] of ws) {
          if (w.service === service)
            w.ch.trySend(ServingStatus.SERVICE_UNKNOWN);
        }
      });
    }
  }

  // Returns the current serving status for service, or null if unknown.
  getStatus(this: Ref<this>, service: string): i64 | null {
    return this.#inner.statuses.update((m) => m.get(service));
  }

  // Returns the number of active Watch stream subscribers.
  watcherCount(this: Ref<this>): i64 {
    return this.#inner.watchers.update((ws) => ws.size as i64);
  }

  // Marks the health service as shutting down and flips all tracked services to NOT_SERVING.
  shutdown(this: Ref<this>): void {
    this.#inner.shuttingDown.store(1);
    const flipped = this.#inner.statuses.update((m) => {
      let names: string[] = [];
      for (const [k, v] of m) {
        if (v !== ServingStatus.NOT_SERVING) names.push(k);
      }
      for (const k of names) m.set(k, ServingStatus.NOT_SERVING);
      return names;
    });
    if (flipped.length > 0) {
      let flippedSet = new Set<string>();
      for (const k of flipped) flippedSet.add(k);
      this.#inner.watchers.update((ws) => {
        for (const [_id, w] of ws) {
          if (flippedSet.has(w.service))
            w.ch.trySend(ServingStatus.NOT_SERVING);
        }
      });
    }
  }

  // Handles grpc.health.v1.Health/Check.
  check(this: Ref<this>, service: string): HealthCheckResponse | GrpcError {
    const status = this.getStatus(service);
    if (status === null)
      return new GrpcError(GrpcStatus.NOT_FOUND, "unknown service: " + service);
    return new HealthCheckResponse(status);
  }

  // Builds the GrpcService registration for grpc.health.v1.Health.
  service(this: Ref<this>): GrpcService {
    const inner = this.#inner.clone();
    return {
      name: "grpc.health.v1.Health",
      call: (
        method: string,
        body: u8[],
        ctx: GrpcContext,
      ): Dyn<AsyncGenerator<u8[] | GrpcError>> =>
        grpcHealthDispatch(inner.clone(), method, body, ctx),
      descriptor: grpcHealthFileDescriptor(),
    };
  }
}

async function* grpcHealthDispatch(
  inner: shared<__GrpcHealthInner>,
  method: string,
  body: u8[],
  ctx: GrpcContext,
): AsyncGenerator<u8[] | GrpcError> {
  if (method === "Check") {
    const req = HealthCheckRequest.__pbTry(body);
    if (req instanceof GrpcError) {
      yield req;
      return;
    }
    const status = inner.statuses.update((m) => m.get(req.service));
    if (status === null) {
      yield new GrpcError(
        GrpcStatus.NOT_FOUND,
        "unknown service: " + req.service,
      );
      return;
    }
    yield new HealthCheckResponse(status).toBinary();
    return;
  }
  if (method === "Watch") {
    const req = HealthCheckRequest.__pbTry(body);
    if (req instanceof GrpcError) {
      yield req;
      return;
    }
    const ch = new Channel<i64>(16);
    const id = inner.nextWatcherId.add(1);
    const target = req.service;
    inner.watchers.update((ws) => {
      ws.set(id, { service: target, ch: ch.clone() });
    });
    const done = new AbortController();
    const cleanupSig = AbortSignal.any([ctx.signal.clone(), done.signal]);
    const cleanupInner = inner.clone();
    const cleanupCh = ch.clone();
    spawn(async () => {
      while (!cleanupSig.aborted) {
        try {
          await sleep(86400000, cleanupSig.clone());
        } catch (e) {}
      }
      cleanupInner.watchers.update((ws) => {
        ws.delete(id);
      });
      cleanupCh.close();
    });
    const initial = inner.statuses.update((m) => m.get(target));
    let lastStatus = initial !== null ? initial : ServingStatus.SERVICE_UNKNOWN;
    yield new HealthCheckResponse(lastStatus).toBinary();
    while (!ctx.signal.aborted) {
      const step = await grpcHealthRecvOrAbort(ch, ctx.signal);
      if (step.kind === 0) break;
      if (step.status !== lastStatus) {
        lastStatus = step.status;
        yield new HealthCheckResponse(lastStatus).toBinary();
      }
    }
    done.abort();
    inner.watchers.update((ws) => {
      ws.delete(id);
    });
    ch.close();
    return;
  }
  yield new GrpcError(
    GrpcStatus.UNIMPLEMENTED,
    "the service has no method " + method,
  );
}

// Client for the standard grpc.health.v1.Health service.
export class HealthClient {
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

  close(this: Ref<this>): void {
    this.#state.close();
  }

  async check(
    this: Ref<this>,
    request: HealthCheckRequest,
    options?: GrpcCallOptions,
  ): Promise<HealthCheckResponse> throws GrpcError | IoError | AbortError {
    const bytes = await grpcUnary(
      this.url,
      "/grpc.health.v1.Health/Check",
      request.toBinary(),
      this.#state,
      options,
    );
    return HealthCheckResponse.fromBinary(bytes);
  }

  async *watch(
    this: Ref<this>,
    request: HealthCheckRequest,
    options?: GrpcCallOptions,
  ): AsyncGenerator<HealthCheckResponse> throws
    GrpcError | IoError | AbortError {
    for await (const bytes of grpcServerStream(
      this.url,
      "/grpc.health.v1.Health/Watch",
      request.toBinary(),
      this.#state.clone(),
      options,
    ))
      yield HealthCheckResponse.fromBinary(bytes);
  }
}

// Serializes a GrpcFileDescriptor to google.protobuf.FileDescriptorProto wire format.
export function encodeFileDescriptorProto(fd: GrpcFileDescriptor): u8[] {
  let out: u8[] = [];
  pbString(out, 1, fd.name, false);
  pbString(out, 2, fd.packageName, false);
  if (fd.dependencies !== undefined) {
    for (const dep of fd.dependencies) pbString(out, 3, dep, true);
  }
  if (fd.messages !== undefined) {
    for (const msg of fd.messages) {
      const inner = pbEncodeDescriptorProto(msg);
      pbBytes(out, 4, inner, true);
    }
  }
  if (fd.enums !== undefined) {
    for (const en of fd.enums) {
      const inner = pbEncodeEnumDescriptorProto(en);
      pbBytes(out, 5, inner, true);
    }
  }
  if (fd.services !== undefined) {
    for (const svc of fd.services) {
      const inner = pbEncodeServiceDescriptorProto(svc);
      pbBytes(out, 6, inner, true);
    }
  }
  const syntax = fd.syntax !== undefined ? fd.syntax : "proto3";
  pbString(out, 12, syntax, false);
  return out;
}

function pbEncodeFieldDescriptorProto(f: Ref<GrpcFieldDescriptor>): u8[] {
  let out: u8[] = [];
  pbString(out, 1, f.name, false);
  pbInt(out, 3, f.number, false);
  pbInt(out, 4, f.label, false);
  pbInt(out, 5, f.type, false);
  pbString(out, 6, f.typeName, false);
  if (f.jsonName !== undefined) pbString(out, 10, f.jsonName, false);
  return out;
}

function pbEncodeEnumDescriptorProto(en: Ref<GrpcEnumDescriptor>): u8[] {
  let out: u8[] = [];
  pbString(out, 1, en.name, false);
  for (const v of en.values) {
    let valOut: u8[] = [];
    pbString(valOut, 1, v.name, false);
    pbInt(valOut, 2, v.number, false);
    pbBytes(out, 2, valOut, true);
  }
  return out;
}

function pbEncodeDescriptorProto(msg: Ref<GrpcMessageDescriptor>): u8[] {
  let out: u8[] = [];
  pbString(out, 1, msg.name, false);
  for (const f of msg.fields) {
    const inner = pbEncodeFieldDescriptorProto(f);
    pbBytes(out, 2, inner, true);
  }
  if (msg.nestedTypes !== undefined) {
    for (const nested of msg.nestedTypes) {
      const inner = pbEncodeDescriptorProto(nested);
      pbBytes(out, 3, inner, true);
    }
  }
  if (msg.enumTypes !== undefined) {
    for (const en of msg.enumTypes) {
      const inner = pbEncodeEnumDescriptorProto(en);
      pbBytes(out, 4, inner, true);
    }
  }
  return out;
}

function pbEncodeServiceDescriptorProto(svc: Ref<GrpcServiceDescriptor>): u8[] {
  let out: u8[] = [];
  pbString(out, 1, svc.name, false);
  for (const m of svc.methods) {
    let mOut: u8[] = [];
    pbString(mOut, 1, m.name, false);
    pbString(mOut, 2, m.inputType, false);
    pbString(mOut, 3, m.outputType, false);
    if (m.clientStreaming === true) pbBool(mOut, 5, true, false);
    if (m.serverStreaming === true) pbBool(mOut, 6, true, false);
    pbBytes(out, 2, mOut, true);
  }
  return out;
}

function pbDecodeFieldDescriptorProto(
  reader: PbReader,
): GrpcFieldDescriptor throws GrpcError {
  let r = reader;
  let name = "";
  let number: i64 = 0;
  let label: i64 = ProtoFieldLabel.OPTIONAL;
  let type: i64 = ProtoFieldType.STRING;
  let typeName = "";
  let jsonName = "";
  while (r.more()) {
    const key = r.pb_u64() as i64;
    const field = key >> 3;
    const wire = key & 7;
    if (field === 1 && wire === 2) {
      name = r.string();
      continue;
    }
    if (field === 3 && wire === 0) {
      number = r.int64();
      continue;
    }
    if (field === 4 && wire === 0) {
      label = r.int64();
      continue;
    }
    if (field === 5 && wire === 0) {
      type = r.int64();
      continue;
    }
    if (field === 6 && wire === 2) {
      typeName = r.string();
      continue;
    }
    if (field === 10 && wire === 2) {
      jsonName = r.string();
      continue;
    }
    r.skip(wire);
  }
  if (jsonName.length > 0)
    return {
      name: name,
      number: number,
      type: type,
      label: label,
      typeName: typeName,
      jsonName: jsonName,
    };
  return {
    name: name,
    number: number,
    type: type,
    label: label,
    typeName: typeName,
  };
}

function pbDecodeEnumDescriptorProto(
  reader: PbReader,
): GrpcEnumDescriptor throws GrpcError {
  let r = reader;
  let name = "";
  let values: GrpcEnumValueDescriptor[] = [];
  while (r.more()) {
    const key = r.pb_u64() as i64;
    const field = key >> 3;
    const wire = key & 7;
    if (field === 1 && wire === 2) {
      name = r.string();
      continue;
    }
    if (field === 2 && wire === 2) {
      let vr = r.sub();
      let vName = "";
      let vNum: i64 = 0;
      while (vr.more()) {
        const vk = vr.pb_u64() as i64;
        const vf = vk >> 3;
        const vw = vk & 7;
        if (vf === 1 && vw === 2) {
          vName = vr.string();
          continue;
        }
        if (vf === 2 && vw === 0) {
          vNum = vr.int64();
          continue;
        }
        vr.skip(vw);
      }
      values.push({ name: vName, number: vNum });
      continue;
    }
    r.skip(wire);
  }
  return { name: name, values: values };
}

function pbDecodeDescriptorProto(
  reader: PbReader,
): GrpcMessageDescriptor throws GrpcError {
  let r = reader;
  let name = "";
  let fields: GrpcFieldDescriptor[] = [];
  let nestedTypes: GrpcMessageDescriptor[] = [];
  let enumTypes: GrpcEnumDescriptor[] = [];
  while (r.more()) {
    const key = r.pb_u64() as i64;
    const field = key >> 3;
    const wire = key & 7;
    if (field === 1 && wire === 2) {
      name = r.string();
      continue;
    }
    if (field === 2 && wire === 2) {
      fields.push(pbDecodeFieldDescriptorProto(r.sub()));
      continue;
    }
    if (field === 3 && wire === 2) {
      nestedTypes.push(pbDecodeDescriptorProto(r.sub()));
      continue;
    }
    if (field === 4 && wire === 2) {
      enumTypes.push(pbDecodeEnumDescriptorProto(r.sub()));
      continue;
    }
    r.skip(wire);
  }
  return {
    name: name,
    fields: fields,
    nestedTypes: nestedTypes,
    enumTypes: enumTypes,
  };
}

function pbDecodeServiceDescriptorProto(
  reader: PbReader,
): GrpcServiceDescriptor throws GrpcError {
  let r = reader;
  let name = "";
  let methods: GrpcMethodDescriptor[] = [];
  while (r.more()) {
    const key = r.pb_u64() as i64;
    const field = key >> 3;
    const wire = key & 7;
    if (field === 1 && wire === 2) {
      name = r.string();
      continue;
    }
    if (field === 2 && wire === 2) {
      let mr = r.sub();
      let mName = "";
      let inputType = "";
      let outputType = "";
      let clientStreaming = false;
      let serverStreaming = false;
      while (mr.more()) {
        const mk = mr.pb_u64() as i64;
        const mf = mk >> 3;
        const mw = mk & 7;
        if (mf === 1 && mw === 2) {
          mName = mr.string();
          continue;
        }
        if (mf === 2 && mw === 2) {
          inputType = mr.string();
          continue;
        }
        if (mf === 3 && mw === 2) {
          outputType = mr.string();
          continue;
        }
        if (mf === 5 && mw === 0) {
          clientStreaming = mr.bool();
          continue;
        }
        if (mf === 6 && mw === 0) {
          serverStreaming = mr.bool();
          continue;
        }
        mr.skip(mw);
      }
      methods.push({
        name: mName,
        inputType: inputType,
        outputType: outputType,
        clientStreaming: clientStreaming,
        serverStreaming: serverStreaming,
      });
      continue;
    }
    r.skip(wire);
  }
  return { name: name, methods: methods };
}

// Decodes a google.protobuf.FileDescriptorProto wire buffer into a GrpcFileDescriptor.
export function decodeFileDescriptorProto(
  bytes: Ref<u8[]>,
): GrpcFileDescriptor throws GrpcError {
  let r = new PbReader(bytes.clone());
  let name = "";
  let packageName = "";
  let dependencies: string[] = [];
  let messages: GrpcMessageDescriptor[] = [];
  let enums: GrpcEnumDescriptor[] = [];
  let services: GrpcServiceDescriptor[] = [];
  let syntax = "";
  while (r.more()) {
    const key = r.pb_u64() as i64;
    const field = key >> 3;
    const wire = key & 7;
    if (field === 1 && wire === 2) {
      name = r.string();
      continue;
    }
    if (field === 2 && wire === 2) {
      packageName = r.string();
      continue;
    }
    if (field === 3 && wire === 2) {
      dependencies.push(r.string());
      continue;
    }
    if (field === 4 && wire === 2) {
      messages.push(pbDecodeDescriptorProto(r.sub()));
      continue;
    }
    if (field === 5 && wire === 2) {
      enums.push(pbDecodeEnumDescriptorProto(r.sub()));
      continue;
    }
    if (field === 6 && wire === 2) {
      services.push(pbDecodeServiceDescriptorProto(r.sub()));
      continue;
    }
    if (field === 12 && wire === 2) {
      syntax = r.string();
      continue;
    }
    r.skip(wire);
  }
  return {
    name: name,
    packageName: packageName,
    dependencies: dependencies,
    messages: messages,
    enums: enums,
    services: services,
    syntax: syntax.length > 0 ? syntax : "proto3",
  };
}

// Built-in FileDescriptorProto for grpc.health.v1.Health.
export function grpcHealthFileDescriptor(): GrpcFileDescriptor {
  return {
    name: "grpc/health/v1/health.proto",
    packageName: "grpc.health.v1",
    syntax: "proto3",
    messages: [
      {
        name: "HealthCheckRequest",
        fields: [
          {
            name: "service",
            number: 1,
            type: ProtoFieldType.STRING,
            label: ProtoFieldLabel.OPTIONAL,
            typeName: "",
          },
        ],
      },
      {
        name: "HealthCheckResponse",
        fields: [
          {
            name: "status",
            number: 1,
            type: ProtoFieldType.ENUM,
            label: ProtoFieldLabel.OPTIONAL,
            typeName: ".grpc.health.v1.HealthCheckResponse.ServingStatus",
          },
        ],
        enumTypes: [
          {
            name: "ServingStatus",
            values: [
              { name: "UNKNOWN", number: 0 },
              { name: "SERVING", number: 1 },
              { name: "NOT_SERVING", number: 2 },
              { name: "SERVICE_UNKNOWN", number: 3 },
            ],
          },
        ],
      },
    ],
    services: [
      {
        name: "Health",
        methods: [
          {
            name: "Check",
            inputType: ".grpc.health.v1.HealthCheckRequest",
            outputType: ".grpc.health.v1.HealthCheckResponse",
            clientStreaming: false,
            serverStreaming: false,
          },
          {
            name: "Watch",
            inputType: ".grpc.health.v1.HealthCheckRequest",
            outputType: ".grpc.health.v1.HealthCheckResponse",
            clientStreaming: false,
            serverStreaming: true,
          },
        ],
      },
    ],
  };
}

// Built-in FileDescriptorProto for grpc.reflection.v1 and grpc.reflection.v1alpha.
export function grpcReflectionFileDescriptor(
  packageName: string,
  fileName: string,
): GrpcFileDescriptor {
  const p = "." + packageName + ".";
  return {
    name: fileName,
    packageName: packageName,
    syntax: "proto3",
    messages: [
      {
        name: "ServerReflectionRequest",
        fields: [
          {
            name: "host",
            number: 1,
            type: ProtoFieldType.STRING,
            label: ProtoFieldLabel.OPTIONAL,
            typeName: "",
          },
          {
            name: "file_by_filename",
            number: 3,
            type: ProtoFieldType.STRING,
            label: ProtoFieldLabel.OPTIONAL,
            typeName: "",
          },
          {
            name: "file_containing_symbol",
            number: 4,
            type: ProtoFieldType.STRING,
            label: ProtoFieldLabel.OPTIONAL,
            typeName: "",
          },
          {
            name: "all_extension_numbers_of_type",
            number: 6,
            type: ProtoFieldType.STRING,
            label: ProtoFieldLabel.OPTIONAL,
            typeName: "",
          },
          {
            name: "list_services",
            number: 7,
            type: ProtoFieldType.STRING,
            label: ProtoFieldLabel.OPTIONAL,
            typeName: "",
          },
        ],
      },
      {
        name: "FileDescriptorResponse",
        fields: [
          {
            name: "file_descriptor_proto",
            number: 1,
            type: ProtoFieldType.BYTES,
            label: ProtoFieldLabel.REPEATED,
            typeName: "",
          },
        ],
      },
      {
        name: "ServiceResponse",
        fields: [
          {
            name: "name",
            number: 1,
            type: ProtoFieldType.STRING,
            label: ProtoFieldLabel.OPTIONAL,
            typeName: "",
          },
        ],
      },
      {
        name: "ListServiceResponse",
        fields: [
          {
            name: "service",
            number: 1,
            type: ProtoFieldType.MESSAGE,
            label: ProtoFieldLabel.REPEATED,
            typeName: p + "ServiceResponse",
          },
        ],
      },
      {
        name: "ErrorResponse",
        fields: [
          {
            name: "error_code",
            number: 1,
            type: ProtoFieldType.INT32,
            label: ProtoFieldLabel.OPTIONAL,
            typeName: "",
          },
          {
            name: "error_message",
            number: 2,
            type: ProtoFieldType.STRING,
            label: ProtoFieldLabel.OPTIONAL,
            typeName: "",
          },
        ],
      },
      {
        name: "ServerReflectionResponse",
        fields: [
          {
            name: "valid_host",
            number: 1,
            type: ProtoFieldType.STRING,
            label: ProtoFieldLabel.OPTIONAL,
            typeName: "",
          },
          {
            name: "original_request",
            number: 2,
            type: ProtoFieldType.MESSAGE,
            label: ProtoFieldLabel.OPTIONAL,
            typeName: p + "ServerReflectionRequest",
          },
          {
            name: "file_descriptor_response",
            number: 4,
            type: ProtoFieldType.MESSAGE,
            label: ProtoFieldLabel.OPTIONAL,
            typeName: p + "FileDescriptorResponse",
          },
          {
            name: "list_services_response",
            number: 6,
            type: ProtoFieldType.MESSAGE,
            label: ProtoFieldLabel.OPTIONAL,
            typeName: p + "ListServiceResponse",
          },
          {
            name: "error_response",
            number: 7,
            type: ProtoFieldType.MESSAGE,
            label: ProtoFieldLabel.OPTIONAL,
            typeName: p + "ErrorResponse",
          },
        ],
      },
    ],
    services: [
      {
        name: "ServerReflection",
        methods: [
          {
            name: "ServerReflectionInfo",
            inputType: p + "ServerReflectionRequest",
            outputType: p + "ServerReflectionResponse",
            clientStreaming: true,
            serverStreaming: true,
          },
        ],
      },
    ],
  };
}

// gRPC Server Reflection request message (wire-compatible for both v1 and v1alpha).
export class ServerReflectionRequest {
  host: string = "";
  fileByFilename: string | null = null;
  fileContainingSymbol: string | null = null;
  allExtensionNumbersOfType: string | null = null;
  listServices: string | null = null;

  constructor() {}

  static forListServices(host?: string): ServerReflectionRequest {
    let r = new ServerReflectionRequest();
    if (host !== undefined) r.host = host;
    r.listServices = "";
    return r;
  }

  static forFileByFilename(
    filename: string,
    host?: string,
  ): ServerReflectionRequest {
    let r = new ServerReflectionRequest();
    if (host !== undefined) r.host = host;
    r.fileByFilename = filename;
    return r;
  }

  static forFileContainingSymbol(
    symbol: string,
    host?: string,
  ): ServerReflectionRequest {
    let r = new ServerReflectionRequest();
    if (host !== undefined) r.host = host;
    r.fileContainingSymbol = symbol;
    return r;
  }

  __pbWrite(this: Ref<this>, out: Mut<u8[]>) {
    pbString(out, 1, this.host, false);
    if (this.fileByFilename !== null)
      pbString(out, 3, this.fileByFilename, true);
    else if (this.fileContainingSymbol !== null)
      pbString(out, 4, this.fileContainingSymbol, true);
    else if (this.allExtensionNumbersOfType !== null)
      pbString(out, 6, this.allExtensionNumbersOfType, true);
    else if (this.listServices !== null)
      pbString(out, 7, this.listServices, true);
  }

  static __pbRead(reader: PbReader): ServerReflectionRequest throws GrpcError {
    let r = reader;
    let m = new ServerReflectionRequest();
    while (r.more()) {
      const key = r.pb_u64() as i64;
      const field = key >> 3;
      const wire = key & 7;
      if (field === 1 && wire === 2) {
        m.host = r.string();
        continue;
      }
      if (field === 3 && wire === 2) {
        m.fileByFilename = r.string();
        continue;
      }
      if (field === 4 && wire === 2) {
        m.fileContainingSymbol = r.string();
        continue;
      }
      if (field === 6 && wire === 2) {
        m.allExtensionNumbersOfType = r.string();
        continue;
      }
      if (field === 7 && wire === 2) {
        m.listServices = r.string();
        continue;
      }
      r.skip(wire);
    }
    return m;
  }

  toBinary(this: Ref<this>): u8[] {
    let out: u8[] = [];
    this.__pbWrite(out);
    return out;
  }

  static fromBinary(bytes: u8[]): ServerReflectionRequest throws GrpcError {
    return ServerReflectionRequest.__pbRead(new PbReader(bytes));
  }

  static __pbTry(bytes: u8[]): ServerReflectionRequest | GrpcError {
    try {
      return ServerReflectionRequest.fromBinary(bytes);
    } catch (e) {
      return e;
    }
  }
}

export type ReflectionErrorResponse = {
  errorCode: i64;
  errorMessage: string;
};

// gRPC Server Reflection response message (wire-compatible for both v1 and v1alpha).
export class ServerReflectionResponse {
  validHost: string = "";
  originalRequest: ServerReflectionRequest | null = null;
  fileDescriptorProtos: u8[][] | null = null;
  services: string[] | null = null;
  errorResponse: ReflectionErrorResponse | null = null;

  constructor() {}

  __pbWrite(this: Ref<this>, out: Mut<u8[]>) {
    pbString(out, 1, this.validHost, false);
    if (this.originalRequest !== null) {
      let inner: u8[] = [];
      this.originalRequest.__pbWrite(inner);
      pbBytes(out, 2, inner, true);
    }
    if (this.fileDescriptorProtos !== null) {
      let inner: u8[] = [];
      for (const fd of this.fileDescriptorProtos) pbBytes(inner, 1, fd, true);
      pbBytes(out, 4, inner, true);
    } else if (this.services !== null) {
      let inner: u8[] = [];
      for (const name of this.services) {
        let svcOut: u8[] = [];
        pbString(svcOut, 1, name, false);
        pbBytes(inner, 1, svcOut, true);
      }
      pbBytes(out, 6, inner, true);
    } else if (this.errorResponse !== null) {
      let inner: u8[] = [];
      pbInt(inner, 1, this.errorResponse.errorCode, false);
      pbString(inner, 2, this.errorResponse.errorMessage, false);
      pbBytes(out, 7, inner, true);
    }
  }

  static __pbRead(reader: PbReader): ServerReflectionResponse throws GrpcError {
    let r = reader;
    let m = new ServerReflectionResponse();
    while (r.more()) {
      const key = r.pb_u64() as i64;
      const field = key >> 3;
      const wire = key & 7;
      if (field === 1 && wire === 2) {
        m.validHost = r.string();
        continue;
      }
      if (field === 2 && wire === 2) {
        m.originalRequest = ServerReflectionRequest.__pbRead(r.sub());
        continue;
      }
      if (field === 4 && wire === 2) {
        let fr = r.sub();
        let fds: u8[][] = [];
        while (fr.more()) {
          const fk = fr.pb_u64() as i64;
          const ff = fk >> 3;
          const fw = fk & 7;
          if (ff === 1 && fw === 2) {
            fds.push(fr.bytesField());
            continue;
          }
          fr.skip(fw);
        }
        m.fileDescriptorProtos = fds;
        continue;
      }
      if (field === 6 && wire === 2) {
        let lr = r.sub();
        let svcs: string[] = [];
        while (lr.more()) {
          const lk = lr.pb_u64() as i64;
          const lf = lk >> 3;
          const lw = lk & 7;
          if (lf === 1 && lw === 2) {
            let sr = lr.sub();
            let sName = "";
            while (sr.more()) {
              const sk = sr.pb_u64() as i64;
              const sf = sk >> 3;
              const sw = sk & 7;
              if (sf === 1 && sw === 2) {
                sName = sr.string();
                continue;
              }
              sr.skip(sw);
            }
            svcs.push(sName);
            continue;
          }
          lr.skip(lw);
        }
        m.services = svcs;
        continue;
      }
      if (field === 7 && wire === 2) {
        let er = r.sub();
        let code: i64 = 0;
        let msg = "";
        while (er.more()) {
          const ek = er.pb_u64() as i64;
          const ef = ek >> 3;
          const ew = ek & 7;
          if (ef === 1 && ew === 0) {
            code = er.int64();
            continue;
          }
          if (ef === 2 && ew === 2) {
            msg = er.string();
            continue;
          }
          er.skip(ew);
        }
        m.errorResponse = { errorCode: code, errorMessage: msg };
        continue;
      }
      r.skip(wire);
    }
    return m;
  }

  toBinary(this: Ref<this>): u8[] {
    let out: u8[] = [];
    this.__pbWrite(out);
    return out;
  }

  static fromBinary(bytes: u8[]): ServerReflectionResponse throws GrpcError {
    return ServerReflectionResponse.__pbRead(new PbReader(bytes));
  }
}

export type ServerReflectionClientOptions = {
  timeout?: i64;
  metadata?: GrpcMetadataInit;
  v1alpha?: boolean;
};

// Client for grpc.reflection.v1.ServerReflection (or grpc.reflection.v1alpha.ServerReflection).
export class ServerReflectionClient {
  url: string;
  timeout: i64 | null;
  #path: string;
  #state: GrpcClientState;

  constructor(url: string, options?: ServerReflectionClientOptions) {
    const isV1Alpha = options !== undefined && options.v1alpha === true;
    let clientOpts: GrpcClientOptions = {};
    if (options !== undefined) {
      if (options.timeout !== undefined) clientOpts.timeout = options.timeout;
      if (options.metadata !== undefined)
        clientOpts.metadata = options.metadata;
    }
    const state = new GrpcClientState(clientOpts);
    this.url = url;
    this.timeout = state.timeout();
    this.#path = isV1Alpha
      ? "/grpc.reflection.v1alpha.ServerReflection/ServerReflectionInfo"
      : "/grpc.reflection.v1.ServerReflection/ServerReflectionInfo";
    this.#state = state;
  }

  lastHeaders(this: Ref<this>): Map<string, string> {
    return this.#state.lastHeaders();
  }

  lastTrailers(this: Ref<this>): Map<string, string> {
    return this.#state.lastTrailers();
  }

  close(this: Ref<this>): void {
    this.#state.close();
  }

  async serverReflectionInfo(
    this: Ref<this>,
    request: ServerReflectionRequest,
    options?: GrpcCallOptions,
  ): Promise<ServerReflectionResponse> throws GrpcError | IoError | AbortError {
    const bytes = await grpcUnary(
      this.url,
      this.#path,
      request.toBinary(),
      this.#state,
      options,
    );
    return ServerReflectionResponse.fromBinary(bytes);
  }

  async listServices(
    this: Ref<this>,
    options?: GrpcCallOptions,
  ): Promise<string[]> throws GrpcError | IoError | AbortError {
    const req = ServerReflectionRequest.forListServices();
    const res = await this.serverReflectionInfo(req, options);
    if (res.errorResponse !== null)
      throw new GrpcError(
        res.errorResponse.errorCode,
        res.errorResponse.errorMessage,
      );
    return res.services !== null ? res.services : [];
  }

  async fileByFilename(
    this: Ref<this>,
    filename: string,
    options?: GrpcCallOptions,
  ): Promise<u8[][]> throws GrpcError | IoError | AbortError {
    const req = ServerReflectionRequest.forFileByFilename(filename);
    const res = await this.serverReflectionInfo(req, options);
    if (res.errorResponse !== null)
      throw new GrpcError(
        res.errorResponse.errorCode,
        res.errorResponse.errorMessage,
      );
    return res.fileDescriptorProtos !== null ? res.fileDescriptorProtos : [];
  }

  async fileContainingSymbol(
    this: Ref<this>,
    symbol: string,
    options?: GrpcCallOptions,
  ): Promise<u8[][]> throws GrpcError | IoError | AbortError {
    const req = ServerReflectionRequest.forFileContainingSymbol(symbol);
    const res = await this.serverReflectionInfo(req, options);
    if (res.errorResponse !== null)
      throw new GrpcError(
        res.errorResponse.errorCode,
        res.errorResponse.errorMessage,
      );
    return res.fileDescriptorProtos !== null ? res.fileDescriptorProtos : [];
  }
}

type __GrpcReflectionEntry = {
  name: string;
  bytes: u8[];
  dependencies: string[];
};

type __GrpcReflectionInner = {
  files: Lock<Map<string, __GrpcReflectionEntry>>;
  symbols: Lock<Map<string, string>>;
  serviceNames: Lock<string[]>;
  enabled: Atomic<i64>;
};

function grpcQualifySymbol(prefix: string, name: string): string {
  return prefix.length > 0 ? prefix + "." + name : name;
}

function grpcIndexMessageSymbols(
  prefix: string,
  msg: Ref<GrpcMessageDescriptor>,
  fileName: string,
  symbols: Mut<Map<string, string>>,
): void {
  const full = grpcQualifySymbol(prefix, msg.name);
  symbols.set(full, fileName);
  for (const f of msg.fields) symbols.set(full + "." + f.name, fileName);
  if (msg.enumTypes !== undefined) {
    for (const en of msg.enumTypes) {
      const enFull = full + "." + en.name;
      symbols.set(enFull, fileName);
      for (const v of en.values) symbols.set(enFull + "." + v.name, fileName);
    }
  }
  if (msg.nestedTypes !== undefined) {
    for (const nested of msg.nestedTypes)
      grpcIndexMessageSymbols(full, nested, fileName, symbols);
  }
}

function grpcRegisterDescriptorEntry(
  inner: Ref<shared<__GrpcReflectionInner>>,
  fd: Ref<GrpcFileDescriptor>,
  bytes: u8[],
): void {
  if (fd.name.length === 0) return;
  let deps: string[] = [];
  if (fd.dependencies !== undefined) {
    for (const d of fd.dependencies) deps.push(d);
  }
  inner.files.update((fs) => {
    fs.set(fd.name, { name: fd.name, bytes: bytes, dependencies: deps });
  });
  inner.symbols.update((syms) => {
    const pkg = fd.packageName;
    if (fd.services !== undefined) {
      for (const svc of fd.services) {
        const svcFull = grpcQualifySymbol(pkg, svc.name);
        syms.set(svcFull, fd.name);
        for (const m of svc.methods) syms.set(svcFull + "." + m.name, fd.name);
      }
    }
    if (fd.enums !== undefined) {
      for (const en of fd.enums) {
        const enFull = grpcQualifySymbol(pkg, en.name);
        syms.set(enFull, fd.name);
        for (const v of en.values) syms.set(enFull + "." + v.name, fd.name);
      }
    }
    if (fd.messages !== undefined) {
      for (const msg of fd.messages)
        grpcIndexMessageSymbols(pkg, msg, fd.name, syms);
    }
  });
}

function grpcCollectFileWithDeps(
  inner: Ref<shared<__GrpcReflectionInner>>,
  fileName: string,
): u8[][] | null {
  return inner.files.update((fs) => {
    const first = fs.get(fileName);
    if (first === null) return null;
    let out: u8[][] = [];
    let seen = new Set<string>();
    let queue: string[] = [fileName];
    let at: usize = 0;
    while (at < queue.length) {
      const name = queue[at];
      at += 1;
      if (seen.has(name)) continue;
      seen.add(name);
      const entry = fs.get(name);
      if (entry === null) continue;
      out.push(entry.bytes.clone());
      for (const dep of entry.dependencies) {
        if (!seen.has(dep)) queue.push(dep);
      }
    }
    return out;
  });
}

async function* grpcReflectionDispatch(
  inner: shared<__GrpcReflectionInner>,
  method: string,
  body: u8[],
  _ctx: GrpcContext,
): AsyncGenerator<u8[] | GrpcError> {
  if (method !== "ServerReflectionInfo") {
    yield new GrpcError(
      GrpcStatus.UNIMPLEMENTED,
      "the service has no method " + method,
    );
    return;
  }
  const req = ServerReflectionRequest.__pbTry(body);
  if (req instanceof GrpcError) {
    yield req;
    return;
  }
  let res = new ServerReflectionResponse();
  res.validHost = req.host;
  res.originalRequest = req.clone();
  if (req.listServices !== null) {
    res.services = inner.serviceNames.update((names) => names.clone());
    yield res.toBinary();
    return;
  }
  if (req.fileByFilename !== null) {
    const got = grpcCollectFileWithDeps(inner, req.fileByFilename);
    if (got === null) {
      res.errorResponse = {
        errorCode: GrpcStatus.NOT_FOUND,
        errorMessage: "file not found: " + req.fileByFilename,
      };
    } else {
      res.fileDescriptorProtos = got;
    }
    yield res.toBinary();
    return;
  }
  if (req.fileContainingSymbol !== null) {
    const rawSym = req.fileContainingSymbol;
    const sym = rawSym.startsWith(".") ? rawSym.slice(1) : rawSym;
    const fileName = inner.symbols.update((syms) => syms.get(sym));
    if (fileName === null) {
      res.errorResponse = {
        errorCode: GrpcStatus.NOT_FOUND,
        errorMessage: "symbol not found: " + rawSym,
      };
    } else {
      const got = grpcCollectFileWithDeps(inner, fileName);
      if (got === null) {
        res.errorResponse = {
          errorCode: GrpcStatus.NOT_FOUND,
          errorMessage: "symbol not found: " + rawSym,
        };
      } else {
        res.fileDescriptorProtos = got;
      }
    }
    yield res.toBinary();
    return;
  }
  res.errorResponse = {
    errorCode: GrpcStatus.UNIMPLEMENTED,
    errorMessage: "reflection request type not supported",
  };
  yield res.toBinary();
}

export type GrpcServerOptions = {
  health?: boolean;
  reflection?: boolean;
};

export type GrpcServeOptions = {
  port?: i64;
  hostname?: string;
  signal?: AbortSignal;
  onListen?: (info: ServeInfo) => void;
};

type GrpcTable = { services: Lock<GrpcService[]> };

// Services by their full names, served through a handler serve runs over HTTP/2. A call to a
// method a service doesn't have, or to a service not added, ends with UNIMPLEMENTED.
// Serves grpc.health.v1.Health by default (unless options.health is false); server reflection
// (grpc.reflection.v1 and v1alpha) is disabled by default unless opted in via options.reflection
// or enableReflection().
export class GrpcServer {
  #table: shared<GrpcTable>;
  #health: HealthService;
  #reflection: shared<__GrpcReflectionInner>;

  constructor(options?: GrpcServerOptions) {
    const none: GrpcService[] = [];
    this.#table = shared<GrpcTable>({ services: new Lock(none) });
    this.#health = new HealthService();
    const noNames: string[] = [];
    this.#reflection = shared<__GrpcReflectionInner>({
      files: new Lock(new Map<string, __GrpcReflectionEntry>()),
      symbols: new Lock(new Map<string, string>()),
      serviceNames: new Lock(noNames),
      enabled: new Atomic(0),
    });
    const healthEnabled = options === undefined || options.health !== false;
    if (healthEnabled) {
      const healthSvc = this.#health.service();
      this.add(healthSvc);
    }
    if (options !== undefined && options.reflection === true) {
      this.enableReflection();
    }
  }

  // The server's HealthService instance for direct status management.
  get health(): HealthService {
    return this.#health.clone();
  }

  // Sets the serving status for serviceName ("" for overall server health).
  setHealth(this: Ref<this>, serviceName: string, status: i64): void {
    this.#health.setStatus(serviceName, status);
  }

  // Returns the current serving status for serviceName, or null if unknown.
  getHealth(this: Ref<this>, serviceName: string): i64 | null {
    return this.#health.getStatus(serviceName);
  }

  // Registers a service, its FileDescriptorProto (when present), and default SERVING health status.
  add(this: Ref<this>, service: GrpcService) {
    const svcName = service.name;
    if (service.descriptor !== undefined) {
      this.registerFileDescriptor(service.descriptor.clone());
    }
    this.#table.services.update((s) => {
      s.push(service);
    });
    this.#reflection.serviceNames.update((names) => {
      if (!names.includes(svcName)) names.push(svcName);
    });
    this.#health.registerDefault(svcName);
  }

  // Registers a FileDescriptorProto from a structured GrpcFileDescriptor for server reflection.
  registerFileDescriptor(this: Ref<this>, fd: GrpcFileDescriptor): void {
    const bytes = encodeFileDescriptorProto(fd.clone());
    grpcRegisterDescriptorEntry(this.#reflection, fd, bytes);
  }

  // Registers raw serialized google.protobuf.FileDescriptorProto bytes for server reflection.
  registerFileDescriptorProto(
    this: Ref<this>,
    bytes: u8[],
  ): void throws GrpcError {
    const fd = decodeFileDescriptorProto(bytes.clone());
    grpcRegisterDescriptorEntry(this.#reflection, fd, bytes);
  }

  // Opts in to gRPC Server Reflection (both grpc.reflection.v1 and grpc.reflection.v1alpha).
  enableReflection(this: Ref<this>): void {
    if (this.#reflection.enabled.exchange(1) !== 0) return;
    const refl = this.#reflection.clone();
    const v1Fd = grpcReflectionFileDescriptor(
      "grpc.reflection.v1",
      "grpc/reflection/v1/reflection.proto",
    );
    const v1alphaFd = grpcReflectionFileDescriptor(
      "grpc.reflection.v1alpha",
      "grpc/reflection/v1alpha/reflection.proto",
    );
    const r1 = refl.clone();
    this.add({
      name: "grpc.reflection.v1.ServerReflection",
      call: (
        method: string,
        body: u8[],
        ctx: GrpcContext,
      ): Dyn<AsyncGenerator<u8[] | GrpcError>> =>
        grpcReflectionDispatch(r1.clone(), method, body, ctx),
      descriptor: v1Fd,
    });
    this.add({
      name: "grpc.reflection.v1alpha.ServerReflection",
      call: (
        method: string,
        body: u8[],
        ctx: GrpcContext,
      ): Dyn<AsyncGenerator<u8[] | GrpcError>> =>
        grpcReflectionDispatch(refl.clone(), method, body, ctx),
      descriptor: v1alphaFd,
    });
  }

  // Begins graceful shutdown: flips all health statuses to NOT_SERVING so load balancers drain traffic.
  shutdown(this: Ref<this>): void {
    this.#health.shutdown();
  }

  // Alias for shutdown(), flipping all health statuses to NOT_SERVING for graceful drain.
  close(this: Ref<this>): void {
    this.shutdown();
  }

  // The handler for serve, sharing this server's services.
  handler(this: Ref<this>): ServeHandler {
    const table = this.#table.clone();
    return async (req: Request) => {
      const res = await grpcHandle(table.clone(), req);
      return res;
    };
  }

  // Runs a full-duplex multiplexed HTTP/2 gRPC server directly on TCP, supporting unary,
  // server-streaming, client-streaming, and bidirectional-streaming RPCs with independent
  // half-close and per-stream flow control in both directions.
  async serve(
    this: Own<this>,
    options?: GrpcServeOptions,
  ): Promise<void> throws IoError {
    await __grpcH2Serve(this.#table.clone(), options);
  }
}

async function __grpcH2Serve(
  table: shared<GrpcTable>,
  options?: GrpcServeOptions,
): Promise<void> throws IoError {
  const hostname =
    options !== undefined && options.hostname !== undefined
      ? options.hostname
      : "127.0.0.1";
  const port: i64 =
    options !== undefined && options.port !== undefined ? options.port : 50051;
  const stop =
    options !== undefined && options.signal !== undefined
      ? options.signal.clone()
      : new AbortController().signal;
  const listener = await TcpListener.bind(hostname, port);
  if (options !== undefined && options.onListen !== undefined) {
    options.onListen({ hostname: hostname, port: listener.port });
  }
  const active = shared({ n: new Atomic(0) });
  while (!stop.aborted) {
    try {
      const conn = await listener.accept(stop.clone());
      const t = table.clone();
      const s = stop.clone();
      const a = active.clone();
      a.n.add(1);
      spawn(async () => {
        await __grpcH2ServeConn(conn, t, s);
        a.n.sub(1);
      });
    } catch (_e) {
      break;
    }
  }
  while (active.n.load() > 0) await sleep(5);
}

type __GrpcDispatch = {
  call: GrpcCall;
  streamCall: GrpcStreamCall | null;
};

function grpcFindService(
  services: Ref<GrpcService[]>,
  name: string,
): __GrpcDispatch | null {
  for (const s of services) {
    if (s.name === name) {
      return {
        call: s.call.clone(),
        streamCall: s.streamCall !== undefined ? s.streamCall.clone() : null,
      };
    }
  }
  return null;
}

function __grpcDispatchStream(
  svc: Ref<__GrpcDispatch>,
  method: string,
  reqFrames: Dyn<AsyncGenerator<u8[] | GrpcError>>,
  ctx: GrpcContext,
): Dyn<AsyncGenerator<u8[] | GrpcError>> {
  if (svc.streamCall !== null) return svc.streamCall(method, reqFrames, ctx);
  return __grpcLegacyStreamAdapter(svc.call.clone(), method, reqFrames, ctx);
}

async function* __grpcFixedRequestFrames(
  frames: u8[][],
): AsyncGenerator<u8[] | GrpcError> {
  for (const f of frames) yield f.clone();
}

async function* __grpcLegacyStreamAdapter(
  call: GrpcCall,
  method: string,
  requestsIn: Dyn<AsyncGenerator<u8[] | GrpcError>>,
  ctx: GrpcContext,
): AsyncGenerator<u8[] | GrpcError> {
  let requests = requestsIn;
  const first = await requests.next();
  if (first.done !== false) {
    yield new GrpcError(
      GrpcStatus.UNIMPLEMENTED,
      "a call takes one request message",
    );
    return;
  }
  const raw = first.value;
  if (raw instanceof GrpcError) {
    yield raw;
    return;
  }
  let replies = call(method, raw, ctx);
  while (true) {
    const r = await replies.next();
    if (r.done !== false) return;
    yield r.value;
  }
}

// ---------------------------------------------------------------------------
// Full-duplex multiplexed HTTP/2 gRPC server
// ---------------------------------------------------------------------------

type __GrpcH2SrvReqChunk = {
  data: u8[];
  frameLen: i64;
};

type __GrpcH2SrvReqQueue = {
  chunks: __GrpcH2SrvReqChunk[];
  ended: boolean;
  aborted: boolean;
  recvRoom: i64;
  recvOwed: i64;
};

type __GrpcH2SrvStream = shared<{
  id: i64;
  reqQueue: Lock<__GrpcH2SrvReqQueue>;
  reqWake: Channel<boolean>;
  reqDone: Atomic<i64>;
  cancel: AbortController;
}>;

type __GrpcH2SrvConn = shared<{
  conn: TcpStream;
  outQueue: Lock<u8[][]>;
  outWake: Channel<boolean>;
  writerStop: Atomic<i64>;
  writerDone: Channel<boolean>;
  stopper: AbortController;
  closed: Atomic<i64>;
  maxFrameSize: Atomic<i64>;
  initialWindow: Atomic<i64>;
  streams: Lock<Map<i64, __GrpcH2SrvStream>>;
  windows: Lock<__GrpcH2Windows>;
  activeHandlers: Atomic<i64>;
}>;

function __grpcH2SrvEnqueue(conn: Ref<__GrpcH2SrvConn>, frame: u8[]): void {
  conn.outQueue.update((q) => {
    q.push(frame);
  });
  conn.outWake.trySend(true);
}

function __grpcH2SrvWakeAllWindows(conn: Ref<__GrpcH2SrvConn>): void {
  const waiters = conn.windows.update((w): Channel<boolean>[] => {
    let out: Channel<boolean>[] = [];
    for (const ch of w.waiters.values()) out.push(ch.clone());
    w.waiters.clear();
    return out;
  });
  for (const ch of waiters) ch.close();
}

function __grpcH2SrvWakeWindow(conn: Ref<__GrpcH2SrvConn>, id: i64): void {
  const ch = conn.windows.update((w): Channel<boolean> | null => {
    const found = w.waiters.get(id);
    if (found !== null) w.waiters.delete(id);
    return found;
  });
  if (ch !== null) ch.close();
}

function __grpcH2SrvForgetWindow(conn: Ref<__GrpcH2SrvConn>, id: i64): void {
  const ch = conn.windows.update((w): Channel<boolean> | null => {
    w.sizes.delete(id);
    const found = w.waiters.get(id);
    if (found !== null) w.waiters.delete(id);
    return found;
  });
  if (ch !== null) ch.close();
}

async function __grpcH2SrvWriter(conn: __GrpcH2SrvConn): Promise<void> {
  let failed = false;
  while (true) {
    const batch = conn.outQueue.update((q): u8[][] => {
      if (q.length === 0) return [];
      return q.splice(0);
    });
    if (batch.length === 0) {
      if (conn.writerStop.load() !== 0 || failed) break;
      let gotWake = false;
      try {
        gotWake =
          (await conn.outWake.receive(conn.stopper.signal.clone())) !== null;
      } catch (_e) {}
      if (!gotWake) {
        if (failed || conn.closed.load() !== 0) break;
        const tail = conn.outQueue.update((q): u8[][] => q.splice(0));
        if (tail.length === 0) break;
        let combined: u8[] = [];
        for (const f of tail) Http1.append(combined, f);
        try {
          await conn.conn.write(combined);
        } catch (_e) {}
        break;
      }
      continue;
    }
    if (failed) continue;
    let combined: u8[] = [];
    for (const f of batch) {
      if (combined.length > 0 && combined.length + f.length > 32768) {
        const piece = combined.splice(0);
        try {
          await conn.conn.write(piece, conn.stopper.signal.clone());
        } catch (_e) {
          failed = true;
          conn.closed.store(1);
          conn.stopper.abort();
          conn.conn.shutdown("both");
          break;
        }
      }
      Http1.append(combined, f);
    }
    if (!failed && combined.length > 0) {
      try {
        await conn.conn.write(combined, conn.stopper.signal.clone());
      } catch (_e) {
        failed = true;
        conn.closed.store(1);
        conn.stopper.abort();
        conn.conn.shutdown("both");
      }
    }
  }
  conn.writerDone.close();
}

async function __grpcH2SrvSendData(
  conn: Ref<__GrpcH2SrvConn>,
  id: i64,
  payload: Ref<u8[]>,
  endStream: boolean,
  signal: Ref<AbortSignal>,
): Promise<boolean> {
  const n = payload.length as i64;
  if (n === 0) {
    if (!endStream) return true;
    __grpcH2SrvEnqueue(conn, Http2.frame(0, 1, id, payload));
    return true;
  }
  let at: i64 = 0;
  while (at < n) {
    if (
      signal.aborted ||
      conn.closed.load() !== 0 ||
      conn.stopper.signal.aborted
    )
      return false;
    const most = conn.maxFrameSize.load();
    const left = n - at;
    const want = left < most ? left : most;
    const step = conn.windows.update(
      (w): { take: i64; wait: Channel<boolean> | null } => {
        const c = w.sizes.get(0);
        const s = w.sizes.get(id);
        if (c === null || s === null) return { take: -1, wait: null };
        let t = want;
        if (c < t) t = c;
        if (s < t) t = s;
        if (t > 0) {
          w.sizes.set(0, c - t);
          w.sizes.set(id, s - t);
          return { take: t, wait: null };
        }
        const ch = new Channel<boolean>(1);
        w.waiters.set(id, ch.clone());
        return { take: 0, wait: ch };
      },
    );
    if (step.take < 0) return false;
    if (step.take === 0) {
      const wait = step.wait!;
      const waitSig = AbortSignal.any([
        signal.clone(),
        conn.stopper.signal.clone(),
      ]);
      try {
        await wait.receive(waitSig);
      } catch (_e) {
        return false;
      }
      continue;
    }
    let chunk: u8[] = [];
    chunk.reserve(step.take);
    for (let i = at; i < at + step.take; i++) chunk.push(payload[i as usize]);
    at += step.take;
    const flags = endStream && at === n ? 1 : 0;
    __grpcH2SrvEnqueue(conn, Http2.frame(0, flags, id, chunk));
  }
  return true;
}

function __grpcH2SrvSendStatus(
  conn: Ref<__GrpcH2SrvConn>,
  id: i64,
  httpStatus: i64,
): void {
  let block: u8[] = [];
  Http2.putStatus(block, httpStatus);
  __grpcH2SrvEnqueue(
    conn,
    Http2.headers(id, block, true, conn.maxFrameSize.load()),
  );
}

function __grpcH2SrvSendGrpcError(
  conn: Ref<__GrpcH2SrvConn>,
  st: Ref<__GrpcH2SrvStream>,
  code: i64,
  message: string,
): void {
  let hblock: u8[] = [];
  Http2.putStatus(hblock, 200);
  Http2.putField(hblock, "content-type", "application/grpc");
  __grpcH2SrvEnqueue(
    conn,
    Http2.headers(st.id, hblock, false, conn.maxFrameSize.load()),
  );
  let tblock: u8[] = [];
  Http2.putField(tblock, "grpc-status", String(code));
  if (message.length > 0)
    Http2.putField(tblock, "grpc-message", grpcEscape(message));
  __grpcH2SrvEnqueue(
    conn,
    Http2.headers(st.id, tblock, true, conn.maxFrameSize.load()),
  );
  if (st.reqDone.load() === 0) {
    __grpcH2SrvEnqueue(conn, Http2.reset(st.id, 0));
  }
}

// Incrementally decodes length-prefixed gRPC request frames from an open HTTP/2 stream,
// issuing per-stream WINDOW_UPDATEs as bytes are consumed and rejecting oversized frames
// immediately with RESOURCE_EXHAUSTED.
async function* __grpcH2SrvRequestFrames(
  conn: __GrpcH2SrvConn,
  st: __GrpcH2SrvStream,
  signal: AbortSignal,
): AsyncGenerator<u8[] | GrpcError> {
  let pending: u8[] = [];
  while (true) {
    const snap = st.reqQueue.update(
      (
        q,
      ): {
        chunks: __GrpcH2SrvReqChunk[];
        ended: boolean;
        aborted: boolean;
      } => {
        const out = q.chunks.splice(0);
        return { chunks: out, ended: q.ended, aborted: q.aborted };
      },
    );
    if (snap.chunks.length === 0) {
      if (snap.aborted || signal.aborted) return;
      if (snap.ended) {
        if (pending.length > 0)
          yield new GrpcError(
            GrpcStatus.INTERNAL,
            "a gRPC message's frame is cut short",
          );
        return;
      }
      try {
        await st.reqWake.receive(signal.clone());
      } catch (_e) {
        return;
      }
      continue;
    }
    for (const ch of snap.chunks) {
      for (const b of ch.data) pending.push(b);
      if (pending.length >= 5) {
        if (pending[0] !== 0) {
          yield new GrpcError(
            GrpcStatus.UNIMPLEMENTED,
            "compressed gRPC messages aren't supported",
          );
          return;
        }
        const declared =
          ((pending[1] as i64) << 24) |
          ((pending[2] as i64) << 16) |
          ((pending[3] as i64) << 8) |
          (pending[4] as i64);
        if (declared > __GRPC_H2_MAX_MESSAGE_BYTES) {
          yield new GrpcError(
            GrpcStatus.RESOURCE_EXHAUSTED,
            "gRPC message exceeds maximum size",
          );
          return;
        }
      }
      if (ch.frameLen > 0) {
        const grant = st.reqQueue.update((q): i64 => {
          if (q.ended || q.aborted) return 0;
          q.recvOwed += ch.frameLen;
          if (q.recvOwed >= __GRPC_H2_WIN_UPDATE_THRESHOLD) {
            const g = q.recvOwed;
            q.recvRoom += g;
            q.recvOwed = 0;
            return g;
          }
          return 0;
        });
        if (grant > 0 && st.reqDone.load() === 0 && conn.closed.load() === 0) {
          __grpcH2SrvEnqueue(conn, Http2.windowUpdate(st.id, grant));
        }
      }
      while (pending.length >= 5) {
        if (pending[0] !== 0) {
          yield new GrpcError(
            GrpcStatus.UNIMPLEMENTED,
            "compressed gRPC messages aren't supported",
          );
          return;
        }
        const msgLen =
          ((pending[1] as i64) << 24) |
          ((pending[2] as i64) << 16) |
          ((pending[3] as i64) << 8) |
          (pending[4] as i64);
        if (msgLen > __GRPC_H2_MAX_MESSAGE_BYTES) {
          yield new GrpcError(
            GrpcStatus.RESOURCE_EXHAUSTED,
            "gRPC message exceeds maximum size",
          );
          return;
        }
        const n = msgLen as usize;
        if (pending.length < 5 + n) break;
        const msg = pending.slice(5, (5 + n) as i64);
        pending = pending.splice((5 + n) as i64);
        yield msg;
      }
    }
    if (snap.aborted || signal.aborted) return;
    if (snap.ended) {
      if (pending.length > 0)
        yield new GrpcError(
          GrpcStatus.INTERNAL,
          "a gRPC message's frame is cut short",
        );
      return;
    }
  }
}

async function __grpcH2SrvHandleStream(
  srvConn: __GrpcH2SrvConn,
  table: shared<GrpcTable>,
  st: __GrpcH2SrvStream,
  method: string,
  path: string,
  reqHeaders: Headers,
): Promise<void> {
  try {
    const parts = path.split("/");
    if (method !== "POST" || parts.length !== 3) {
      __grpcH2SrvSendStatus(srvConn, st.id, 404);
      return;
    }
    const kind = reqHeaders.get("content-type") ?? "";
    if (!kind.startsWith("application/grpc")) {
      __grpcH2SrvSendStatus(srvConn, st.id, 415);
      return;
    }
    const rawTimeout = reqHeaders.get("grpc-timeout");
    let deadline: i64 | null = null;
    let deadlineMono: i64 | null = null;
    let deadlineSignal: AbortSignal | null = null;
    if (rawTimeout !== null) {
      const parsed = grpcParseTimeout(rawTimeout);
      if (parsed === null) {
        __grpcH2SrvSendGrpcError(
          srvConn,
          st,
          GrpcStatus.INVALID_ARGUMENT,
          "invalid grpc-timeout header: " + rawTimeout,
        );
        return;
      }
      deadline = Date.now() + parsed;
      deadlineMono = (performance.now() as i64) + parsed;
      deadlineSignal =
        parsed <= 0 ? grpcAbortedSignal() : AbortSignal.timeout(parsed);
    }
    if (deadlineSignal !== null && deadlineSignal.aborted) {
      __grpcH2SrvSendGrpcError(
        srvConn,
        st,
        GrpcStatus.DEADLINE_EXCEEDED,
        "deadline exceeded",
      );
      return;
    }
    if (st.cancel.signal.aborted) return;

    const svcName = parts[1];
    const svc = table.services.update((s) => grpcFindService(s, svcName));
    if (svc === null) {
      __grpcH2SrvSendGrpcError(
        srvConn,
        st,
        GrpcStatus.UNIMPLEMENTED,
        "the server has no service " + svcName,
      );
      return;
    }

    let ctxSignal = AbortSignal.any([
      st.cancel.signal.clone(),
      srvConn.stopper.signal.clone(),
    ]);
    if (deadlineSignal !== null) {
      ctxSignal = AbortSignal.any([ctxSignal, deadlineSignal.clone()]);
    }
    const incomingMeta = grpcExtractMetadata(reqHeaders);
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
    const reqFrames = __grpcH2SrvRequestFrames(
      srvConn.clone(),
      st.clone(),
      ctxSignal.clone(),
    );
    let replies = __grpcDispatchStream(svc, parts[2], reqFrames, ctx.clone());

    const first = await grpcNextOrAbort(replies, ctxSignal);
    if (st.cancel.signal.aborted || srvConn.closed.load() !== 0) return;

    let hblock: u8[] = [];
    Http2.putStatus(hblock, 200);
    Http2.putField(hblock, "content-type", "application/grpc");
    const initialMeta = metaBox.headers.update((m) => m.clone());
    for (const [k, v] of initialMeta) Http2.putField(hblock, k, v);
    __grpcH2SrvEnqueue(
      srvConn,
      Http2.headers(st.id, hblock, false, srvConn.maxFrameSize.load()),
    );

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
      const firstFrame = grpcFrame(first.bytes);
      const sentFirst = await __grpcH2SrvSendData(
        srvConn,
        st.id,
        firstFrame,
        false,
        ctxSignal,
      );
      if (!sentFirst) {
        if (ctx.deadlineExceeded) {
          code = GrpcStatus.DEADLINE_EXCEEDED;
          message = "deadline exceeded";
        }
      } else {
        while (true) {
          const step = await grpcNextOrAbort(replies, ctxSignal);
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
          const frame = grpcFrame(step.bytes);
          const sent = await __grpcH2SrvSendData(
            srvConn,
            st.id,
            frame,
            false,
            ctxSignal,
          );
          if (!sent) {
            if (ctx.deadlineExceeded) {
              code = GrpcStatus.DEADLINE_EXCEEDED;
              message = "deadline exceeded";
            }
            break;
          }
        }
      }
    }

    if (!st.cancel.signal.aborted && srvConn.closed.load() === 0) {
      let tblock: u8[] = [];
      const trailingMeta = metaBox.trailers.update((m) => m.clone());
      for (const [k, v] of trailingMeta) Http2.putField(tblock, k, v);
      Http2.putField(tblock, "grpc-status", String(code));
      if (message.length > 0)
        Http2.putField(tblock, "grpc-message", grpcEscape(message));
      __grpcH2SrvEnqueue(
        srvConn,
        Http2.headers(st.id, tblock, true, srvConn.maxFrameSize.load()),
      );
      if (st.reqDone.load() === 0) {
        __grpcH2SrvEnqueue(srvConn, Http2.reset(st.id, 0));
      }
    }
  } finally {
    srvConn.streams.update((m) => {
      m.delete(st.id);
    });
    __grpcH2SrvForgetWindow(srvConn, st.id);
    st.reqQueue.update((q) => {
      q.aborted = true;
    });
    st.reqWake.close();
    srvConn.activeHandlers.sub(1);
  }
}

async function __grpcH2ServeConn(
  tcp: TcpStream,
  table: shared<GrpcTable>,
  stop: AbortSignal,
): Promise<void> {
  let buffer: u8[] = [];
  const pref = await __grpcH2Fill(tcp, buffer, 24, stop);
  if (pref !== 1) {
    tcp.shutdown("both");
    return;
  }
  const wantPreface = Http2.preface();
  for (let i: usize = 0; i < 24; i++) {
    if (buffer[i] !== wantPreface[i]) {
      tcp.shutdown("both");
      return;
    }
  }
  buffer = buffer.splice(24);

  let sizes = new Map<i64, i64>();
  sizes.set(0, 65535);
  let opening: u8[] = [];
  const settingsPairs: i64[] = [3, __GRPC_H2_MAX_CONCURRENT_STREAMS, 6, 65536];
  for (const b of Http2.settings(settingsPairs)) opening.push(b);
  const connWinBoost = __GRPC_H2_CONN_WIN_TARGET - 65535;
  for (const b of Http2.windowUpdate(0, connWinBoost)) opening.push(b);

  const srvConn: __GrpcH2SrvConn = shared({
    conn: tcp,
    outQueue: new Lock<u8[][]>([opening]),
    outWake: new Channel<boolean>(1),
    writerStop: new Atomic(0),
    writerDone: new Channel<boolean>(1),
    stopper: new AbortController(),
    closed: new Atomic(0),
    maxFrameSize: new Atomic(16384),
    initialWindow: new Atomic(65535),
    streams: new Lock<Map<i64, __GrpcH2SrvStream>>(new Map()),
    windows: new Lock<__GrpcH2Windows>({
      sizes: sizes,
      waiters: new Map<i64, Channel<boolean>>(),
    }),
    activeHandlers: new Atomic(0),
  });
  srvConn.outWake.trySend(true);
  spawn(__grpcH2SrvWriter(srvConn.clone()));

  const readSig = AbortSignal.any([
    stop.clone(),
    srvConn.stopper.signal.clone(),
  ]);
  let hpack = new Http2Hpack(65536);
  let continuing: i64 = 0;
  let continuingEnds = false;
  let fragments: u8[] = [];
  let connOwed: i64 = 0;
  let lastStreamId: i64 = 0;

  while (true) {
    if (readSig.aborted) break;
    const head = await __grpcH2Fill(srvConn.conn, buffer, 9, readSig);
    if (head !== 1) break;
    const length = Http2.frameLength(buffer);
    if (length > 16384) break;
    const whole = await __grpcH2Fill(srvConn.conn, buffer, 9 + length, readSig);
    if (whole !== 1) break;
    const f = Http2.take(buffer);
    if (continuing !== 0 && (f.kind !== 9 || f.id !== continuing)) break;
    if (continuing === 0 && f.kind === 9) break;
    if (__grpcH2Fault(f.kind, f.flags, f.id, length) !== 0 || f.kind === 5)
      break;

    if (f.kind === 4) {
      // SETTINGS
      if ((f.flags & 1) !== 0) continue;
      let initial: i64 = -1;
      for (let i: usize = 0; i + 5 < f.payload.length; i += 6) {
        const key = ((f.payload[i] as i64) << 8) | (f.payload[i + 1] as i64);
        const value = Http2.u32(f.payload, i + 2);
        if (key === 4) {
          if (value > 2147483647) {
            initial = -2;
            break;
          }
          initial = value;
        } else if (key === 5 && value >= 16384 && value <= 16777215) {
          srvConn.maxFrameSize.store(value < 65536 ? value : 65536);
        }
      }
      if (initial === -2) break;
      if (initial >= 0) {
        const delta = initial - srvConn.initialWindow.exchange(initial);
        const winOverflow = srvConn.windows.update((w): boolean => {
          for (const k of w.sizes.keys()) {
            if (k !== 0) {
              const next = w.sizes.get(k)! + delta;
              if (next > 2147483647) return true;
              w.sizes.set(k, next);
            }
          }
          return false;
        });
        if (winOverflow) break;
        if (delta > 0) __grpcH2SrvWakeAllWindows(srvConn);
      }
      const emptyAck: u8[] = [];
      __grpcH2SrvEnqueue(srvConn, Http2.frame(4, 1, 0, emptyAck));
    } else if (f.kind === 6) {
      // PING
      if ((f.flags & 1) === 0) {
        __grpcH2SrvEnqueue(srvConn, Http2.frame(6, 1, 0, f.payload));
      }
    } else if (f.kind === 8) {
      // WINDOW_UPDATE
      const inc = Http2.u32(f.payload, 0) & 2147483647;
      if (inc === 0) break;
      const id = f.id;
      const res = srvConn.windows.update(
        (w): { overflow: boolean; existed: boolean } => {
          const cur = w.sizes.get(id);
          if (cur === null) return { overflow: false, existed: false };
          const next = cur + inc;
          if (next > 2147483647) return { overflow: true, existed: true };
          w.sizes.set(id, next);
          return { overflow: false, existed: true };
        },
      );
      if (res.overflow) break;
      if (inc > 0 && res.existed) {
        if (id === 0) __grpcH2SrvWakeAllWindows(srvConn);
        else __grpcH2SrvWakeWindow(srvConn, id);
      }
    } else if (f.kind === 7) {
      // GOAWAY from client
      break;
    } else if (f.kind === 3) {
      // RST_STREAM from client
      const st = srvConn.streams.update((m): __GrpcH2SrvStream | null => {
        const found = m.get(f.id);
        if (found !== null) m.delete(f.id);
        return found;
      });
      __grpcH2SrvForgetWindow(srvConn, f.id);
      if (st !== null) {
        st.reqDone.store(1);
        st.reqQueue.update((q) => {
          q.aborted = true;
        });
        st.reqWake.close();
        st.cancel.abort();
      }
    } else if (f.kind === 1 || f.kind === 9) {
      // HEADERS / CONTINUATION
      const opening = f.kind === 1;
      const frag = opening
        ? Http2.unpadded(f.payload, f.flags, true)
        : f.payload;
      if (frag === null) break;
      if (opening) {
        continuing = f.id;
        continuingEnds = (f.flags & 1) !== 0;
        fragments = [];
      }
      Http1.append(fragments, frag);
      if (fragments.length > 65536) break;
      if ((f.flags & 4) === 0) continue;
      const sid = continuing;
      const ends = continuingEnds;
      continuing = 0;
      const decoded = hpack.decode(fragments.splice(0), 4096);
      if (decoded === null) break;

      const existing = srvConn.streams.update((m): __GrpcH2SrvStream | null => {
        const found = m.get(sid);
        return found !== null ? found.clone() : null;
      });
      if (existing !== null) {
        // Request trailers end the request stream.
        if (ends) {
          existing.reqDone.store(1);
          existing.reqQueue.update((q) => {
            q.ended = true;
          });
          existing.reqWake.close();
        }
        continue;
      }

      if ((sid & 1) === 0 || sid <= lastStreamId) break;
      lastStreamId = sid;

      let method = "";
      let path = "";
      let reqHeaders = new Headers();
      for (let i: usize = 0; i + 1 < decoded.length; i += 2) {
        if (decoded[i] === ":method") method = decoded[i + 1];
        else if (decoded[i] === ":path") path = decoded[i + 1];
        else if (!decoded[i].startsWith(":"))
          reqHeaders.append(decoded[i], decoded[i + 1]);
      }

      const st: __GrpcH2SrvStream = shared({
        id: sid,
        reqQueue: new Lock<__GrpcH2SrvReqQueue>({
          chunks: [],
          ended: ends,
          aborted: false,
          recvRoom: __GRPC_H2_INIT_STREAM_WIN,
          recvOwed: 0,
        }),
        reqWake: new Channel<boolean>(1),
        reqDone: new Atomic(ends ? 1 : 0),
        cancel: new AbortController(),
      });
      if (ends) st.reqWake.close();
      const admitted = srvConn.streams.update((m): boolean => {
        if ((m.size as i64) >= __GRPC_H2_MAX_CONCURRENT_STREAMS) return false;
        m.set(sid, st.clone());
        return true;
      });
      if (!admitted) {
        __grpcH2SrvEnqueue(srvConn, Http2.reset(sid, 7));
        continue;
      }
      const initWin = srvConn.initialWindow.load();
      srvConn.windows.update((w) => {
        w.sizes.set(sid, initWin);
      });
      srvConn.activeHandlers.add(1);
      spawn(
        __grpcH2SrvHandleStream(
          srvConn.clone(),
          table.clone(),
          st,
          method,
          path,
          reqHeaders,
        ),
      );
    } else if (f.kind === 0) {
      // DATA
      const sid = f.id;
      const ends = (f.flags & 1) !== 0;
      const piece = Http2.unpadded(f.payload, f.flags, false);
      if (piece === null) break;
      const st = srvConn.streams.update((m): __GrpcH2SrvStream | null => {
        const found = m.get(sid);
        return found !== null ? found.clone() : null;
      });
      if (st === null) {
        if ((sid & 1) === 0 || sid > lastStreamId) break;
        connOwed += length;
        if (connOwed >= __GRPC_H2_WIN_UPDATE_THRESHOLD) {
          __grpcH2SrvEnqueue(srvConn, Http2.windowUpdate(0, connOwed));
          connOwed = 0;
        }
        continue;
      }
      connOwed += length;
      if (connOwed >= __GRPC_H2_WIN_UPDATE_THRESHOLD) {
        __grpcH2SrvEnqueue(srvConn, Http2.windowUpdate(0, connOwed));
        connOwed = 0;
      }
      const hasBytes = piece.length > 0;
      const pushed = st.reqQueue.update(
        (q): { wake: boolean; flowErr: boolean } => {
          if (q.ended || q.aborted) return { wake: false, flowErr: false };
          q.recvRoom -= length;
          if (q.recvRoom < 0) {
            q.aborted = true;
            return { wake: false, flowErr: true };
          }
          if (hasBytes || length > 0) {
            q.chunks.push({ data: piece, frameLen: length });
          }
          if (ends) q.ended = true;
          return { wake: hasBytes || length > 0, flowErr: false };
        },
      );
      if (pushed.flowErr) {
        srvConn.streams.update((m) => {
          m.delete(sid);
        });
        __grpcH2SrvForgetWindow(srvConn, sid);
        st.reqDone.store(1);
        st.reqWake.close();
        st.cancel.abort();
        __grpcH2SrvEnqueue(srvConn, Http2.reset(sid, 3));
      } else if (ends) {
        st.reqDone.store(1);
        st.reqWake.close();
      } else if (pushed.wake) {
        st.reqWake.trySend(true);
      }
    }
  }

  srvConn.closed.store(1);
  srvConn.stopper.abort();
  const leftover = srvConn.streams.update((m): __GrpcH2SrvStream[] => {
    let out: __GrpcH2SrvStream[] = [];
    for (const st of m.values()) out.push(st.clone());
    m.clear();
    return out;
  });
  for (const st of leftover) {
    __grpcH2SrvForgetWindow(srvConn, st.id);
    st.reqDone.store(1);
    st.reqQueue.update((q) => {
      q.aborted = true;
    });
    st.reqWake.close();
    st.cancel.abort();
  }
  __grpcH2SrvWakeAllWindows(srvConn);
  while (srvConn.activeHandlers.load() > 0) await sleep(5);
  srvConn.writerStop.store(1);
  srvConn.outWake.close();
  await srvConn.writerDone.receive();
  srvConn.conn.shutdown("both");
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
  const svc = table.services.update((s) => grpcFindService(s, name));
  const body = await req.bytes();
  const frames = grpcFrames(body);
  if (svc === null)
    return grpcErrorResponse(
      GrpcStatus.UNIMPLEMENTED,
      "the server has no service " + name,
    );
  if (frames instanceof GrpcError)
    return grpcErrorResponse(frames.code, frames.message);
  if (svc.streamCall === null && frames.length !== 1)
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
  let replies =
    svc.streamCall !== null
      ? svc.streamCall(parts[2], __grpcFixedRequestFrames(frames), ctx.clone())
      : svc.call(parts[2], frames[0].clone(), ctx.clone());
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
