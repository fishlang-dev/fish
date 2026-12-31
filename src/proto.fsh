// `fishc schema proto`: proto3 definitions from Fish gRPC `@service` interfaces and `@message`
// classes, keeping field numbers stable across edits by reading an existing `.proto` file and
// reserving removed numbers.
import { dirname, join } from "std:path";
import type {
  ClassMember,
  ClassNode,
  EnumMember,
  Expr,
  Interface,
  Stmt,
  TypeAlias,
  TypeMember,
  TypeNode,
} from "./parser.fsh";
import { parse } from "./parser.fsh";
import type { Ids } from "./ids.fsh";

const PROTO_MIN_FIELD: i64 = 1;
const PROTO_MAX_FIELD: i64 = 536870911;
const PROTO_RESERVED_START: i64 = 19000;
const PROTO_RESERVED_END: i64 = 19999;

export type ProtoOptions = {
  packageName?: string;
  previous?: string;
};

export type ProtoResult = { proto: string } | { problem: string };

type EnumDecl = {
  name: string;
  members: EnumMember[];
  doc?: string;
};

type ExtractedRpc = {
  name: string;
  reqType: string;
  clientStream: boolean;
  resType: string;
  serverStream: boolean;
  doc?: string;
};

type ExtractedService = {
  name: string;
  fullName: string;
  pkg: string;
  methods: ExtractedRpc[];
  doc?: string;
};

type RawField = {
  name: string;
  type: TypeNode;
  optional: boolean;
  pinned?: i64;
  doc?: string;
};

type ResolvedField = {
  name: string;
  protoType: string;
  repeated: boolean;
  optional: boolean;
  isMap: boolean;
  pinned?: i64;
  doc?: string;
};

type AssignedField = {
  name: string;
  protoType: string;
  repeated: boolean;
  optional: boolean;
  isMap: boolean;
  number: i64;
  doc?: string;
};

type ProtoMessage = {
  name: string;
  qualifiedName: string;
  fields: AssignedField[];
  reserved: i64[];
  nested: ProtoMessage[];
  doc?: string;
};

type ProtoEnumValue = {
  name: string;
  number: i64;
  doc?: string;
};

type ProtoEnum = {
  name: string;
  values: ProtoEnumValue[];
  reserved: i64[];
  doc?: string;
};

type PrevMessage = {
  fields: Map<string, i64>;
  reserved: Set<i64>;
};

type PrevEnum = {
  values: Map<string, i64>;
  reserved: Set<i64>;
};

type ProtoSnapshot = {
  messages: Map<string, PrevMessage>;
  enums: Map<string, PrevEnum>;
};

type DeclIndex = {
  services: ExtractedService[];
  messageClasses: string[];
  classes: Map<string, ClassNode>;
  interfaces: Map<string, Interface>;
  typeAliases: Map<string, TypeAlias>;
  enums: Map<string, EnumDecl>;
};

function pascalCase(name: string): string {
  if (name === "") return "";
  return name.slice(0, 1).toUpperCase() + name.slice(1);
}

function upperSnake(name: string): string {
  let out = "";
  for (let i: usize = 0; i < name.length; i++) {
    const ch = name.charAt(i as i64);
    if (/[A-Za-z0-9]/.test(ch)) {
      if (
        i > 0 &&
        /[A-Z]/.test(ch) &&
        /[a-z0-9]/.test(name.charAt((i - 1) as i64)) &&
        !out.endsWith("_")
      )
        out += "_";
      out += ch.toUpperCase();
    } else if (out.length > 0 && !out.endsWith("_")) {
      out += "_";
    }
  }
  while (out.endsWith("_")) out = out.slice(0, (out.length - 1) as i64);
  if (out === "" || /^[0-9]/.test(out)) return `VALUE_${out}`;
  return out;
}

function validFieldNumber(n: i64): boolean {
  return (
    n >= PROTO_MIN_FIELD &&
    n <= PROTO_MAX_FIELD &&
    (n < PROTO_RESERVED_START || n > PROTO_RESERVED_END)
  );
}

function nextValidNumber(start: i64, used: Ref<Set<i64>>): i64 {
  let n = start < PROTO_MIN_FIELD ? PROTO_MIN_FIELD : start;
  while (true) {
    if (n >= PROTO_RESERVED_START && n <= PROTO_RESERVED_END) {
      n = PROTO_RESERVED_END + 1;
      continue;
    }
    if (!used.has(n)) return n;
    n += 1;
  }
}

function decoratorName(d: Ref<Expr>): string | undefined {
  if (d.kind === "ident") return d.name;
  if (d.kind === "member") return d.name;
  if (d.kind === "call") return decoratorName(d.callee);
  return undefined;
}

function intValueOf(e: Ref<Expr>): i64 | undefined {
  if (e.kind === "int") {
    const n = Number(String(e.value));
    if (n === undefined) return undefined;
    return n as i64;
  }
  if (e.kind === "unary" && e.op === "-" && e.operand.kind === "int") {
    const n = Number(String(e.operand.value));
    if (n === undefined) return undefined;
    return -(n as i64);
  }
  return undefined;
}

function serviceDecoratorArg(decorators: Ref<Expr[]>): string | undefined {
  for (const d of decorators) {
    const name = decoratorName(d);
    if (name !== "service") continue;
    if (d.kind === "call" && d.args.length >= 1) {
      const first = d.args[0]!.clone();
      if (first.kind === "string") return first.value;
    }
    return "";
  }
  return undefined;
}

function hasMessageDecorator(decorators: Ref<Expr[]>): boolean {
  for (const d of decorators) {
    if (decoratorName(d) === "message") return true;
  }
  return false;
}

function fieldNumberDecorator(
  decorators: Ref<Expr[]>,
): { value: i64 } | { invalid: string } | undefined {
  for (const d of decorators) {
    const name = decoratorName(d);
    if (name !== "field" && name !== "proto") continue;
    if (d.kind !== "call" || d.args.length !== 1)
      return { invalid: `'@${name!}' expects a single integer field number` };
    const n = intValueOf(d.args[0]!);
    if (n === undefined)
      return { invalid: `'@${name!}' expects an integer literal field number` };
    if (!validFieldNumber(n))
      return {
        invalid: `field number ${n} is out of range (must be 1..536870911, excluding 19000..19999)`,
      };
    return { value: n };
  }
  return undefined;
}

function unwrapRefWrapper(t: Ref<TypeNode>): TypeNode {
  if (
    t.kind === "ref" &&
    (t.name === "Ref" || t.name === "Mut" || t.name === "Readonly") &&
    t.args.length === 1
  )
    return unwrapRefWrapper(t.args[0]!);
  return t.clone();
}

function isStreamWrapper(name: string): boolean {
  return (
    name === "AsyncGenerator" ||
    name === "AsyncIterable" ||
    name === "Stream"
  );
}

function unwrapGrpcError(t: Ref<TypeNode>): TypeNode {
  const inner = unwrapRefWrapper(t);
  if (inner.kind === "union") {
    let kept: TypeNode[] = [];
    for (const u of inner.types) {
      const uu = unwrapRefWrapper(u);
      if (uu.kind === "ref" && uu.name === "GrpcError") continue;
      kept.push(uu);
    }
    if (kept.length === 1) return kept.pop()!;
  }
  return inner;
}

function extractService(
  iface: Ref<Interface>,
  fullNameArg: string,
): { service: ExtractedService } | { problem: string } {
  const fullName = fullNameArg !== "" ? fullNameArg : iface.name;
  const dot = fullName.lastIndexOf(".");
  const pkg = dot > 0 ? fullName.slice(0, dot) : "";
  const shortName = dot > 0 ? fullName.slice(dot + 1) : fullName;
  let methods: ExtractedRpc[] = [];
  for (const m of iface.members) {
    if (m.kind !== "method")
      return {
        problem: `service '${iface.name}' contains a non-method member; '@service' interfaces hold RPC methods only`,
      };
    if (typeof m.name !== "string")
      return {
        problem: `service '${iface.name}' has a computed method name`,
      };
    const mName = m.name;
    if (m.params.length < 1 || m.params.length > 2)
      return {
        problem: `RPC method '${iface.name}.${mName}' must take a request parameter and optional GrpcContext`,
      };
    if (m.params.length === 2) {
      const rawCtx = m.params[1]!.type.clone();
      const ctxNode =
        rawCtx !== undefined ? unwrapRefWrapper(rawCtx) : undefined;
      if (
        ctxNode === undefined ||
        ctxNode.kind !== "ref" ||
        ctxNode.name !== "GrpcContext" ||
        ctxNode.args.length > 0
      )
        return {
          problem: `RPC method '${iface.name}.${mName}' second parameter must be GrpcContext`,
        };
    }
    const rawReq = m.params[0]!.type.clone();
    if (rawReq === undefined)
      return {
        problem: `RPC method '${iface.name}.${mName}' is missing a request parameter type`,
      };
    let reqNode = unwrapRefWrapper(rawReq);
    let clientStream = false;
    if (
      reqNode.kind === "ref" &&
      isStreamWrapper(reqNode.name) &&
      reqNode.args.length === 1
    ) {
      clientStream = true;
      reqNode = unwrapRefWrapper(reqNode.args[0]!);
    }
    if (reqNode.kind !== "ref" || reqNode.args.length > 0)
      return {
        problem: `RPC method '${iface.name}.${mName}' request type must be a named message type`,
      };
    const rawRes = m.returns.clone();
    if (rawRes === undefined)
      return {
        problem: `RPC method '${iface.name}.${mName}' is missing a return type`,
      };
    let resNode = unwrapRefWrapper(rawRes);
    let serverStream = false;
    if (
      resNode.kind === "ref" &&
      resNode.name === "Promise" &&
      resNode.args.length === 1
    ) {
      resNode = unwrapGrpcError(resNode.args[0]!);
    } else if (
      resNode.kind === "ref" &&
      isStreamWrapper(resNode.name) &&
      resNode.args.length === 1
    ) {
      serverStream = true;
      resNode = unwrapGrpcError(resNode.args[0]!);
    } else {
      resNode = unwrapGrpcError(resNode);
    }
    if (resNode.kind !== "ref" || resNode.args.length > 0)
      return {
        problem: `RPC method '${iface.name}.${mName}' reply type must be a named message type`,
      };
    methods.push({
      name: pascalCase(mName),
      reqType: reqNode.name,
      clientStream,
      resType: resNode.name,
      serverStream,
      doc: m.doc,
    });
  }
  return {
    service: {
      name: shortName,
      fullName,
      pkg,
      methods,
      doc: iface.doc,
    },
  };
}

function unwrapExport(stmt: Ref<Stmt>): Stmt | undefined {
  if (stmt.kind === "export") return stmt.body.clone();
  if (stmt.kind === "exportDefault")
    return stmt.declaration === undefined ? undefined : stmt.declaration.clone();
  return stmt.clone();
}

function collectDecls(
  stmts: Ref<Stmt[]>,
  isEntry: boolean,
  index: Mut<DeclIndex>,
): string | undefined {
  for (const raw of stmts) {
    const stmt = unwrapExport(raw);
    if (stmt === undefined) continue;
    if (stmt.kind === "interface") {
      const svcArg =
        stmt.decorators !== undefined
          ? serviceDecoratorArg(stmt.decorators!)
          : undefined;
      if (svcArg !== undefined) {
        if (isEntry) {
          const made = extractService(stmt, svcArg);
          if ("problem" in made) return made.problem;
          index.services.push(made.service);
        }
      } else {
        if (!index.interfaces.has(stmt.name))
          index.interfaces.set(stmt.name, stmt.clone());
      }
    } else if (stmt.kind === "class") {
      if (stmt.name !== undefined) {
        if (!index.classes.has(stmt.name))
          index.classes.set(stmt.name, stmt.clone());
        if (
          isEntry &&
          hasMessageDecorator(stmt.decorators) &&
          !index.messageClasses.includes(stmt.name)
        )
          index.messageClasses.push(stmt.name);
      }
    } else if (stmt.kind === "typeAlias") {
      if (!index.typeAliases.has(stmt.name))
        index.typeAliases.set(stmt.name, stmt.clone());
    } else if (stmt.kind === "enum") {
      if (!index.enums.has(stmt.name))
        index.enums.set(stmt.name, {
          name: stmt.name,
          members: stmt.members.clone(),
          doc: stmt.doc,
        });
    }
  }
  return undefined;
}

// Strips `// ...` and `/* ... */` comments from proto3 text while preserving string literals.
function stripProtoComments(text: string): string {
  let out = "";
  let i: usize = 0;
  const n = text.length;
  while (i < n) {
    const ch = text.charAt(i as i64);
    if (ch === '"' || ch === "'") {
      const quote = ch;
      out += ch;
      i += 1;
      while (i < n) {
        const c = text.charAt(i as i64);
        out += c;
        i += 1;
        if (c === "\\" && i < n) {
          out += text.charAt(i as i64);
          i += 1;
        } else if (c === quote) {
          break;
        }
      }
      continue;
    }
    if (ch === "/" && i + 1 < n && text.charAt((i + 1) as i64) === "/") {
      i += 2;
      while (i < n && text.charAt(i as i64) !== "\n") i += 1;
      continue;
    }
    if (ch === "/" && i + 1 < n && text.charAt((i + 1) as i64) === "*") {
      i += 2;
      while (
        i + 1 < n &&
        !(text.charAt(i as i64) === "*" && text.charAt((i + 1) as i64) === "/")
      )
        i += 1;
      if (i + 1 < n) i += 2;
      out += " ";
      continue;
    }
    out += ch;
    i += 1;
  }
  return out;
}

function parseReservedNumbers(stmt: string, target: Mut<Set<i64>>): void {
  const body = stmt.slice(8).trim();
  for (const rawPart of body.split(",")) {
    const part = rawPart.trim();
    if (part === "" || part.startsWith('"') || part.startsWith("'")) continue;
    const rangeMatch = /^(\d+)\s+to\s+(\d+|max)$/.exec(part);
    if (rangeMatch !== null) {
      const start = (Number(rangeMatch[1]!) ?? 0) as i64;
      const end =
        rangeMatch[2]! === "max"
          ? PROTO_MAX_FIELD
          : ((Number(rangeMatch[2]!) ?? 0) as i64);
      // Cap very large ranges to avoid unbounded loops; individual numbers are what matter.
      const limit = end - start > 10000 ? start + 10000 : end;
      for (let v = start; v <= limit; v++) target.add(v);
      continue;
    }
    const single = /^(\d+)$/.exec(part);
    if (single !== null) target.add((Number(single[1]!) ?? 0) as i64);
  }
}

function parseProtoFieldStmt(stmt: string): { name: string; number: i64 } | undefined {
  // Strip trailing `[...]` field options before the semicolon.
  const bracket = stmt.indexOf("[");
  const clean = (bracket >= 0 ? stmt.slice(0, bracket) : stmt).trim();
  const eq = clean.lastIndexOf("=");
  if (eq < 0) return undefined;
  const rhs = clean.slice(eq + 1).trim();
  if (!/^\d+$/.test(rhs)) return undefined;
  const num = (Number(rhs) ?? 0) as i64;
  const lhs = clean.slice(0, eq).trim();
  const nameMatch = /([A-Za-z_][A-Za-z0-9_]*)$/.exec(lhs);
  if (nameMatch === null) return undefined;
  const name = nameMatch[1]!;
  // Ensure there is a type before the field name (so `option foo = 1` or enum values are handled by context).
  const before = lhs.slice(0, (lhs.length - name.length) as i64).trim();
  if (before === "" || before.startsWith("option ")) return undefined;
  return { name, number: num };
}

function parseProtoEnumValueStmt(
  stmt: string,
): { name: string; number: i64 } | undefined {
  const bracket = stmt.indexOf("[");
  const clean = (bracket >= 0 ? stmt.slice(0, bracket) : stmt).trim();
  if (clean.startsWith("option ")) return undefined;
  const m = /^([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(-?\d+)$/.exec(clean);
  if (m === null) return undefined;
  return { name: m[1]!, number: (Number(m[2]!) ?? 0) as i64 };
}

type ProtoScope = {
  kind: "message" | "enum" | "service" | "oneof" | "other";
  name: string;
};

function currentMessageKey(scopes: Ref<ProtoScope[]>): string | undefined {
  for (let i = (scopes.length as i64) - 1; i >= 0; i--) {
    const s = scopes[i as usize]!.clone();
    if (s.kind === "message") return s.name;
    if (s.kind === "enum" || s.kind === "service") return undefined;
  }
  return undefined;
}

function currentEnumKey(scopes: Ref<ProtoScope[]>): string | undefined {
  if (scopes.length === 0) return undefined;
  const top = scopes[scopes.length - 1]!.clone();
  if (top.kind === "enum") return top.name;
  return undefined;
}

function messagePrefix(scopes: Ref<ProtoScope[]>): string {
  let parts: string[] = [];
  for (const s of scopes) {
    if (s.kind === "message") {
      const segs = s.name.split(".");
      parts.push(segs[segs.length - 1]!);
    }
  }
  return parts.join(".");
}

// Parses an existing `.proto` file to recover field numbers and reserved ranges for every
// message (including nested messages as `Outer.Inner`) and enum.
export function parsePreviousProto(text: string): ProtoSnapshot {
  let messages = new Map<string, PrevMessage>();
  let enums = new Map<string, PrevEnum>();
  const stripped = stripProtoComments(text);
  let scopes: ProtoScope[] = [];
  let buf = "";

  for (let i: usize = 0; i < stripped.length; i++) {
    const ch = stripped.charAt(i as i64);
    if (ch === "{") {
      const header = buf.trim();
      buf = "";
      const msgMatch = /^message\s+([A-Za-z_][A-Za-z0-9_]*)$/.exec(header);
      if (msgMatch !== null) {
        const prefix = messagePrefix(scopes);
        const qname = prefix === "" ? msgMatch[1]! : `${prefix}.${msgMatch[1]!}`;
        if (!messages.has(qname))
          messages.set(qname, { fields: new Map(), reserved: new Set() });
        scopes.push({ kind: "message", name: qname });
        continue;
      }
      const enumMatch = /^enum\s+([A-Za-z_][A-Za-z0-9_]*)$/.exec(header);
      if (enumMatch !== null) {
        const prefix = messagePrefix(scopes);
        const qname = prefix === "" ? enumMatch[1]! : `${prefix}.${enumMatch[1]!}`;
        if (!enums.has(qname))
          enums.set(qname, { values: new Map(), reserved: new Set() });
        scopes.push({ kind: "enum", name: qname });
        continue;
      }
      if (/^service\s+/.test(header)) {
        scopes.push({ kind: "service", name: "" });
        continue;
      }
      if (/^oneof\s+/.test(header)) {
        scopes.push({ kind: "oneof", name: "" });
        continue;
      }
      scopes.push({ kind: "other", name: "" });
      continue;
    }
    if (ch === "}") {
      buf = "";
      if (scopes.length > 0) scopes.pop();
      continue;
    }
    if (ch === ";") {
      const stmt = buf.trim();
      buf = "";
      if (stmt === "") continue;
      const enKey = currentEnumKey(scopes);
      if (enKey !== undefined) {
        let en = enums.get(enKey)!;
        if (stmt.startsWith("reserved ")) {
          parseReservedNumbers(stmt, en.reserved);
        } else {
          const ev = parseProtoEnumValueStmt(stmt);
          if (ev !== undefined) en.values.set(ev.name, ev.number);
        }
        enums.set(enKey, en);
        continue;
      }
      const msgKey = currentMessageKey(scopes);
      if (msgKey !== undefined) {
        let msg = messages.get(msgKey)!;
        if (stmt.startsWith("reserved ")) {
          parseReservedNumbers(stmt, msg.reserved);
        } else {
          const field = parseProtoFieldStmt(stmt);
          if (field !== undefined) msg.fields.set(field.name, field.number);
        }
        messages.set(msgKey, msg);
      }
      continue;
    }
    buf += ch;
  }

  return { messages, enums };
}

function scalarProtoType(name: string): string | undefined {
  if (name === "string") return "string";
  if (name === "i32" || name === "i16" || name === "i8") return "int32";
  if (name === "i64" || name === "isize") return "int64";
  if (name === "u32" || name === "u16" || name === "u8") return "uint32";
  if (name === "u64" || name === "usize") return "uint64";
  if (name === "f32") return "float";
  if (name === "f64" || name === "number") return "double";
  if (name === "boolean" || name === "bool") return "bool";
  if (name === "Uint8Array" || name === "Buffer") return "bytes";
  return undefined;
}

function validMapKey(protoType: string): boolean {
  return (
    protoType === "int32" ||
    protoType === "int64" ||
    protoType === "uint32" ||
    protoType === "uint64" ||
    protoType === "sint32" ||
    protoType === "sint64" ||
    protoType === "fixed32" ||
    protoType === "fixed64" ||
    protoType === "sfixed32" ||
    protoType === "sfixed64" ||
    protoType === "bool" ||
    protoType === "string"
  );
}

function isNullishType(t: Ref<TypeNode>): boolean {
  if (t.kind === "ref") return t.name === "null" || t.name === "undefined";
  if (t.kind === "literal") return t.value.kind === "null";
  return false;
}

function isStringLiteralUnion(t: Ref<TypeNode>): string[] | undefined {
  if (t.kind !== "union" || t.types.length === 0) return undefined;
  let out: string[] = [];
  for (const u of t.types) {
    if (u.kind !== "literal" || u.value.kind !== "string") return undefined;
    out.push(u.value.value);
  }
  return out;
}

function assignFieldNumbers(
  qualifiedName: string,
  fields: Ref<ResolvedField[]>,
  prev: PrevMessage | undefined,
): { assigned: AssignedField[]; reserved: i64[] } | { problem: string } {
  let reserved = new Set<i64>();
  let currentNames = new Set<string>();
  for (const f of fields) currentNames.add(f.name);

  if (prev !== undefined) {
    for (const r of prev.reserved) reserved.add(r);
    for (const [oldName, oldNum] of prev.fields) {
      if (!currentNames.has(oldName)) reserved.add(oldNum);
    }
    // Pre-collect old numbers of fields being re-pinned to a different number so
    // swapping or re-pinning in the same edit cannot both assign and reserve a number.
    for (const f of fields) {
      if (f.pinned !== undefined) {
        const oldNum = prev.fields.get(f.name);
        if (oldNum !== undefined && oldNum !== f.pinned!) reserved.add(oldNum);
      }
    }
  }

  // First pass: validate explicit @field(n) / @proto(n) pins and collect all pinned numbers.
  let pinnedByField = new Map<string, i64>();
  let used = new Set<i64>();
  for (const r of reserved) used.add(r);

  for (const f of fields) {
    if (f.pinned !== undefined) {
      const n = f.pinned!;
      if (reserved.has(n))
        return {
          problem: `field '${qualifiedName}.${f.name}' pins reserved field number ${n}`,
        };
      if (used.has(n))
        return {
          problem: `two fields of '${qualifiedName}' have the field number ${n}`,
        };
      pinnedByField.set(f.name, n);
      used.add(n);
    }
  }

  if (prev !== undefined) {
    // Keep every surviving field's previous number (even if reordered).
    for (const f of fields) {
      if (pinnedByField.has(f.name)) continue;
      const oldNum = prev.fields.get(f.name);
      if (oldNum !== undefined) {
        if (used.has(oldNum))
          return {
            problem: `field '${qualifiedName}.${f.name}' conflicts with field number ${oldNum}`,
          };
        pinnedByField.set(f.name, oldNum);
        used.add(oldNum);
      }
    }
    // New fields start after the highest previously used or reserved number.
    let maxSeen: i64 = 0;
    for (const n of used) if (n > maxSeen) maxSeen = n;
    let next = maxSeen + 1;
    let assigned: AssignedField[] = [];
    for (const f of fields) {
      let num = pinnedByField.get(f.name);
      if (num === undefined) {
        num = nextValidNumber(next, used);
        used.add(num);
        next = num + 1;
      }
      assigned.push({
        name: f.name,
        protoType: f.protoType,
        repeated: f.repeated,
        optional: f.optional,
        isMap: f.isMap,
        number: num,
        doc: f.doc,
      });
    }
    let reservedList: i64[] = [];
    for (const r of reserved) reservedList.push(r);
    reservedList.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
    return { assigned, reserved: reservedList };
  }

  // Fresh message (no previous `.proto`): match std:grpc's `@message` numbering (1, 2, 3...,
  // and after `@field(n)`, continue from `n + 1`).
  let next: i64 = 1;
  let assigned: AssignedField[] = [];
  for (const f of fields) {
    let num = pinnedByField.get(f.name);
    if (num === undefined) {
      num = nextValidNumber(next, used);
      used.add(num);
    }
    next = num + 1;
    assigned.push({
      name: f.name,
      protoType: f.protoType,
      repeated: f.repeated,
      optional: f.optional,
      isMap: f.isMap,
      number: num,
      doc: f.doc,
    });
  }
  return { assigned, reserved: [] };
}

function formatReserved(nums: Ref<i64[]>): string {
  if (nums.length === 0) return "";
  let parts: string[] = [];
  let i: usize = 0;
  while (i < nums.length) {
    const start = nums[i]!;
    let end = start;
    while (i + 1 < nums.length && nums[i + 1]! === end + 1) {
      i += 1;
      end = nums[i]!;
    }
    if (end - start >= 2) parts.push(`${start} to ${end}`);
    else if (end === start + 1) {
      parts.push(String(start));
      parts.push(String(end));
    } else parts.push(String(start));
    i += 1;
  }
  return `reserved ${parts.join(", ")};`;
}

function emitDoc(doc: string | undefined, indent: string): string {
  if (doc === undefined || doc.trim() === "") return "";
  let out = "";
  for (const line of doc.trim().split("\n")) {
    const trimmed = line.trim();
    out += trimmed === "" ? `${indent}//\n` : `${indent}// ${trimmed}\n`;
  }
  return out;
}

function renderMessage(msg: Ref<ProtoMessage>, indent: string): string {
  let out = emitDoc(msg.doc, indent);
  out += `${indent}message ${msg.name} {\n`;
  const inner = `${indent}  `;
  if (msg.reserved.length > 0) out += `${inner}${formatReserved(msg.reserved)}\n`;
  for (const nested of msg.nested) out += renderMessage(nested, inner);
  for (const f of msg.fields) {
    out += emitDoc(f.doc, inner);
    if (f.isMap) {
      out += `${inner}${f.protoType} ${f.name} = ${f.number};\n`;
    } else if (f.repeated) {
      out += `${inner}repeated ${f.protoType} ${f.name} = ${f.number};\n`;
    } else if (f.optional) {
      out += `${inner}optional ${f.protoType} ${f.name} = ${f.number};\n`;
    } else {
      out += `${inner}${f.protoType} ${f.name} = ${f.number};\n`;
    }
  }
  out += `${indent}}\n`;
  return out;
}

function renderEnum(en: Ref<ProtoEnum>, indent: string): string {
  let out = emitDoc(en.doc, indent);
  out += `${indent}enum ${en.name} {\n`;
  const inner = `${indent}  `;
  if (en.reserved.length > 0) out += `${inner}${formatReserved(en.reserved)}\n`;
  for (const v of en.values) {
    out += emitDoc(v.doc, inner);
    out += `${inner}${v.name} = ${v.number};\n`;
  }
  out += `${indent}}\n`;
  return out;
}

function renderService(svc: Ref<ExtractedService>): string {
  let out = emitDoc(svc.doc, "");
  out += `service ${svc.name} {\n`;
  for (const m of svc.methods) {
    out += emitDoc(m.doc, "  ");
    const req = m.clientStream ? `stream ${m.reqType}` : m.reqType;
    const res = m.serverStream ? `stream ${m.resType}` : m.resType;
    out += `  rpc ${m.name} (${req}) returns (${res});\n`;
  }
  out += `}\n`;
  return out;
}

class ProtoBuilder {
  index: DeclIndex;
  snapshot: ProtoSnapshot;
  queue: string[] = [];
  queued: Set<string> = new Set();
  emittedMessages: ProtoMessage[] = [];
  emittedEnums: ProtoEnum[] = [];

  constructor(index: DeclIndex, snapshot: ProtoSnapshot) {
    this.index = index;
    this.snapshot = snapshot;
  }

  enqueue(this: Mut<this>, name: string): void {
    if (this.queued.has(name)) return;
    this.queued.add(name);
    this.queue.push(name);
  }

  resolveAlias(this: Mut<this>, t: Ref<TypeNode>, depth: i64): TypeNode {
    const inner = unwrapRefWrapper(t);
    if (depth > 16 || inner.kind !== "ref" || inner.args.length > 0)
      return inner;
    const alias = this.index.typeAliases.get(inner.name);
    if (alias === undefined) return inner;
    const rhs = unwrapRefWrapper(alias.type);
    // Keep object types and string-literal unions as named messages/enums.
    if (rhs.kind === "object" || isStringLiteralUnion(rhs) !== undefined)
      return inner;
    return this.resolveAlias(rhs, depth + 1);
  }

  resolveFieldType(
    this: Mut<this>,
    parentQualified: string,
    fieldName: string,
    rawType: Ref<TypeNode>,
    optionalFlag: boolean,
    nestedOut: Mut<ProtoMessage[]>,
    pinned: i64 | undefined,
    doc: string | undefined,
  ): { field: ResolvedField } | { problem: string } {
    let t = this.resolveAlias(rawType, 0);
    let optional = optionalFlag;

    // Unwrap `T | null` / `T | undefined`.
    if (t.kind === "union") {
      let nonNull: TypeNode[] = [];
      let sawNull = false;
      for (const u of t.types) {
        if (isNullishType(u)) sawNull = true;
        else nonNull.push(u.clone());
      }
      if (sawNull && nonNull.length === 1) {
        optional = true;
        t = this.resolveAlias(nonNull[0]!, 0);
      }
    }

    // `u8[]` / `Array<u8>` / `ReadonlyArray<u8>` -> `bytes`
    if (t.kind === "array") {
      const elem = this.resolveAlias(t.element, 0);
      if (elem.kind === "ref" && elem.name === "u8" && elem.args.length === 0) {
        return {
          field: {
            name: fieldName,
            protoType: "bytes",
            repeated: false,
            optional,
            isMap: false,
            pinned,
            doc,
          },
        };
      }
      const elemProto = this.resolveElementType(
        parentQualified,
        fieldName,
        elem,
        nestedOut,
      );
      if ("problem" in elemProto) return elemProto;
      return {
        field: {
          name: fieldName,
          protoType: elemProto.protoType,
          repeated: true,
          optional: false,
          isMap: false,
          pinned,
          doc,
        },
      };
    }

    if (
      t.kind === "ref" &&
      (t.name === "Array" || t.name === "ReadonlyArray") &&
      t.args.length === 1
    ) {
      const elem = this.resolveAlias(t.args[0]!, 0);
      if (elem.kind === "ref" && elem.name === "u8" && elem.args.length === 0) {
        return {
          field: {
            name: fieldName,
            protoType: "bytes",
            repeated: false,
            optional,
            isMap: false,
            pinned,
            doc,
          },
        };
      }
      const elemProto = this.resolveElementType(
        parentQualified,
        fieldName,
        elem,
        nestedOut,
      );
      if ("problem" in elemProto) return elemProto;
      return {
        field: {
          name: fieldName,
          protoType: elemProto.protoType,
          repeated: true,
          optional: false,
          isMap: false,
          pinned,
          doc,
        },
      };
    }

    // `Map<K, V>` / `Record<K, V>` -> `map<K, V>`
    if (
      t.kind === "ref" &&
      (t.name === "Map" || t.name === "Record") &&
      t.args.length === 2
    ) {
      const kNode = this.resolveAlias(t.args[0]!, 0);
      const kProto =
        kNode.kind === "ref" && kNode.args.length === 0
          ? scalarProtoType(kNode.name)
          : undefined;
      if (kProto === undefined || !validMapKey(kProto))
        return {
          problem: `field '${parentQualified}.${fieldName}' has a map key type that proto3 does not allow (keys must be integral, bool, or string)`,
        };
      const vNode = this.resolveAlias(t.args[1]!, 0);
      const vProto = this.resolveElementType(
        parentQualified,
        fieldName,
        vNode,
        nestedOut,
      );
      if ("problem" in vProto) return vProto;
      return {
        field: {
          name: fieldName,
          protoType: `map<${kProto}, ${vProto.protoType}>`,
          repeated: false,
          optional: false,
          isMap: true,
          pinned,
          doc,
        },
      };
    }

    const elemProto = this.resolveElementType(
      parentQualified,
      fieldName,
      t,
      nestedOut,
    );
    if ("problem" in elemProto) return elemProto;
    return {
      field: {
        name: fieldName,
        protoType: elemProto.protoType,
        repeated: false,
        optional,
        isMap: false,
        pinned,
        doc,
      },
    };
  }

  resolveElementType(
    this: Mut<this>,
    parentQualified: string,
    fieldName: string,
    t: Ref<TypeNode>,
    nestedOut: Mut<ProtoMessage[]>,
  ): { protoType: string } | { problem: string } {
    if (t.kind === "object") {
      const nestedName = pascalCase(fieldName);
      const nestedQualified = `${parentQualified}.${nestedName}`;
      const rawFields = extractTypeMemberFields(nestedQualified, t.members);
      if ("problem" in rawFields) return rawFields;
      const built = this.buildMessage(
        nestedName,
        nestedQualified,
        rawFields.fields,
        undefined,
      );
      if ("problem" in built) return built;
      nestedOut.push(built.message);
      return { protoType: nestedName };
    }
    if (t.kind === "ref" && t.args.length === 0) {
      const scalar = scalarProtoType(t.name);
      if (scalar !== undefined) return { protoType: scalar };
      if (
        this.index.classes.has(t.name) ||
        this.index.interfaces.has(t.name) ||
        this.index.typeAliases.has(t.name) ||
        this.index.enums.has(t.name)
      ) {
        this.enqueue(t.name);
        return { protoType: t.name };
      }
      return {
        problem: `field '${parentQualified}.${fieldName}' references unknown type '${t.name}'`,
      };
    }
    return {
      problem: `field '${parentQualified}.${fieldName}' has a type that cannot be represented in proto3`,
    };
  }

  buildMessage(
    this: Mut<this>,
    name: string,
    qualifiedName: string,
    rawFields: Ref<RawField[]>,
    doc: string | undefined,
  ): { message: ProtoMessage } | { problem: string } {
    let resolved: ResolvedField[] = [];
    let nested: ProtoMessage[] = [];
    for (const f of rawFields) {
      const made = this.resolveFieldType(
        qualifiedName,
        f.name,
        f.type,
        f.optional,
        nested,
        f.pinned,
        f.doc,
      );
      if ("problem" in made) return made;
      resolved.push(made.field);
    }
    const prev = this.snapshot.messages.get(qualifiedName);
    const assigned = assignFieldNumbers(qualifiedName, resolved, prev);
    if ("problem" in assigned) return assigned;
    return {
      message: {
        name,
        qualifiedName,
        fields: assigned.assigned,
        reserved: assigned.reserved,
        nested,
        doc,
      },
    };
  }

  buildEnum(this: Mut<this>, decl: Ref<EnumDecl>): { protoEnum: ProtoEnum } | { problem: string } {
    const prev = this.snapshot.enums.get(decl.name);
    let reserved = new Set<i64>();
    let used = new Set<i64>();
    let currentNames = new Set<string>();
    for (const m of decl.members) currentNames.add(m.name);

    if (prev !== undefined) {
      for (const r of prev.reserved) if (r !== 0) reserved.add(r);
      for (const [oldName, oldNum] of prev.values) {
        if (!currentNames.has(oldName) && oldNum !== 0) reserved.add(oldNum);
      }
      for (const m of decl.members) {
        if (m.init !== undefined) {
          const iv = intValueOf(m.init);
          if (iv !== undefined) {
            const oldNum = prev.values.get(m.name);
            if (oldNum !== undefined && oldNum !== iv && oldNum !== 0)
              reserved.add(oldNum);
          }
        }
      }
    }
    for (const r of reserved) used.add(r);

    // First pass: explicit numeric initializers.
    let pinnedByMember = new Map<string, i64>();
    for (const m of decl.members) {
      if (m.init !== undefined) {
        const iv = intValueOf(m.init);
        if (iv !== undefined) {
          if (reserved.has(iv))
            return {
              problem: `enum value '${decl.name}.${m.name}' uses reserved number ${iv}`,
            };
          if (used.has(iv))
            return {
              problem: `two values of enum '${decl.name}' have the number ${iv}`,
            };
          pinnedByMember.set(m.name, iv);
          used.add(iv);
        }
      }
    }

    // Second pass: surviving uninitialized members keep their previous numbers.
    if (prev !== undefined) {
      for (const m of decl.members) {
        if (pinnedByMember.has(m.name)) continue;
        const oldNum = prev.values.get(m.name);
        if (oldNum !== undefined) {
          if (used.has(oldNum))
            return {
              problem: `enum value '${decl.name}.${m.name}' conflicts with number ${oldNum}`,
            };
          pinnedByMember.set(m.name, oldNum);
          used.add(oldNum);
        }
      }
    }

    let next: i64 = 0;
    if (prev !== undefined) {
      let hasUsed = false;
      let maxSeen: i64 = 0;
      for (const n of used) {
        if (!hasUsed || n > maxSeen) {
          maxSeen = n;
          hasUsed = true;
        }
      }
      next = hasUsed ? maxSeen + 1 : 0;
    }

    let values: ProtoEnumValue[] = [];
    for (const m of decl.members) {
      let num = pinnedByMember.get(m.name);
      if (num === undefined) {
        while (used.has(next)) next += 1;
        num = next;
        used.add(num);
        next += 1;
      } else if (prev === undefined) {
        next = num + 1;
      }
      values.push({ name: m.name, number: num, doc: m.doc });
    }

    // Proto3 requires the first enum value to be 0.
    let zeroIdx: i64 = -1;
    for (let i: usize = 0; i < values.length; i++) {
      if (values[i]!.number === 0) {
        zeroIdx = i as i64;
        break;
      }
    }
    if (zeroIdx < 0) {
      const zeroName = `${upperSnake(decl.name)}_UNSPECIFIED`;
      let withZero: ProtoEnumValue[] = [{ name: zeroName, number: 0 }];
      values = withZero.concat(values);
    } else if (zeroIdx > 0) {
      let reordered: ProtoEnumValue[] = [values[zeroIdx as usize]!.clone()];
      for (let i: usize = 0; i < values.length; i++) {
        if ((i as i64) !== zeroIdx) reordered.push(values[i]!.clone());
      }
      values = reordered;
    }

    let reservedList: i64[] = [];
    for (const r of reserved) reservedList.push(r);
    reservedList.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
    return {
      protoEnum: {
        name: decl.name,
        values,
        reserved: reservedList,
        doc: decl.doc,
      },
    };
  }

  buildStringUnionEnum(
    this: Mut<this>,
    name: string,
    variants: Ref<string[]>,
    doc: string | undefined,
  ): ProtoEnum {
    const prev = this.snapshot.enums.get(name);
    const prefix = upperSnake(name);
    let reserved = new Set<i64>();
    let used = new Set<i64>();
    let values: ProtoEnumValue[] = [];
    const unspec = `${prefix}_UNSPECIFIED`;
    values.push({ name: unspec, number: 0 });
    used.add(0);

    let currentNames = new Set<string>();
    currentNames.add(unspec);
    let entryNames: string[] = [];
    for (const v of variants) {
      const evName = `${prefix}_${upperSnake(v)}`;
      entryNames.push(evName);
      currentNames.add(evName);
    }

    if (prev !== undefined) {
      for (const r of prev.reserved) {
        reserved.add(r);
        used.add(r);
      }
      for (const [oldName, oldNum] of prev.values) {
        if (!currentNames.has(oldName) && oldNum !== 0) {
          reserved.add(oldNum);
          used.add(oldNum);
        }
      }
    }

    let pinned = new Map<string, i64>();
    if (prev !== undefined) {
      for (const evName of entryNames) {
        const oldNum = prev.values.get(evName);
        if (oldNum !== undefined && oldNum !== 0) {
          pinned.set(evName, oldNum);
          used.add(oldNum);
        }
      }
    }

    let maxSeen: i64 = 0;
    for (const n of used) if (n > maxSeen) maxSeen = n;
    let next: i64 = prev !== undefined ? maxSeen + 1 : 1;

    for (const evName of entryNames) {
      let num = pinned.get(evName);
      if (num === undefined) {
        while (used.has(next)) next += 1;
        num = next;
        used.add(num);
        next += 1;
      }
      values.push({ name: evName, number: num });
    }

    let reservedList: i64[] = [];
    for (const r of reserved) reservedList.push(r);
    reservedList.sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
    return { name, values, reserved: reservedList, doc };
  }

  drain(this: Mut<this>): string | undefined {
    let i: usize = 0;
    while (i < this.queue.length) {
      const name = this.queue[i]!;
      i += 1;
      const cls = this.index.classes.get(name);
      if (cls !== undefined) {
        const rawFields = extractClassFields(name, cls.members);
        if ("problem" in rawFields) return rawFields.problem;
        const made = this.buildMessage(name, name, rawFields.fields, cls.doc);
        if ("problem" in made) return made.problem;
        this.emittedMessages.push(made.message);
        continue;
      }
      const en = this.index.enums.get(name);
      if (en !== undefined) {
        const made = this.buildEnum(en);
        if ("problem" in made) return made.problem;
        this.emittedEnums.push(made.protoEnum);
        continue;
      }
      const alias = this.index.typeAliases.get(name);
      if (alias !== undefined) {
        const rhs = unwrapRefWrapper(alias.type);
        const variants = isStringLiteralUnion(rhs);
        if (variants !== undefined) {
          const builtEnum = this.buildStringUnionEnum(name, variants, alias.doc);
          this.emittedEnums.push(builtEnum);
          continue;
        }
        if (rhs.kind === "object") {
          const rawFields = extractTypeMemberFields(name, rhs.members);
          if ("problem" in rawFields) return rawFields.problem;
          const made = this.buildMessage(name, name, rawFields.fields, alias.doc);
          if ("problem" in made) return made.problem;
          this.emittedMessages.push(made.message);
          continue;
        }
        return `type '${name}' is not a message or enum`;
      }
      const iface = this.index.interfaces.get(name);
      if (iface !== undefined) {
        const rawFields = extractTypeMemberFields(name, iface.members);
        if ("problem" in rawFields) return rawFields.problem;
        const made = this.buildMessage(name, name, rawFields.fields, iface.doc);
        if ("problem" in made) return made.problem;
        this.emittedMessages.push(made.message);
        continue;
      }
      return `referenced type '${name}' is not defined in the file or its local imports`;
    }
    return undefined;
  }
}

function extractClassFields(
  className: string,
  members: Ref<ClassMember[]>,
): { fields: RawField[] } | { problem: string } {
  let out: RawField[] = [];
  for (const m of members) {
    if (m.kind !== "field") continue;
    if (m.modifiers.includes("static")) continue;
    if (typeof m.name !== "string") continue;
    if (m.name.startsWith("__pbField_")) continue;
    if (m.type === undefined)
      return {
        problem: `field '${className}.${m.name}' needs an explicit type annotation`,
      };
    const pin = fieldNumberDecorator(m.decorators);
    if (pin !== undefined && "invalid" in pin)
      return { problem: `field '${className}.${m.name}': ${pin.invalid}` };
    out.push({
      name: m.name,
      type: m.type.clone(),
      optional: m.optional,
      pinned: pin !== undefined ? pin.value : undefined,
      doc: m.doc,
    });
  }
  return { fields: out };
}

function extractTypeMemberFields(
  typeName: string,
  members: Ref<TypeMember[]>,
): { fields: RawField[] } | { problem: string } {
  let out: RawField[] = [];
  for (const m of members) {
    if (m.kind !== "property") continue;
    if (typeof m.name !== "string") continue;
    if (m.type === undefined)
      return {
        problem: `field '${typeName}.${m.name}' needs an explicit type annotation`,
      };
    out.push({
      name: m.name,
      type: m.type.clone(),
      optional: m.optional,
      pinned: undefined,
      doc: m.doc,
    });
  }
  return { fields: out };
}

function generateFromIndex(
  index: DeclIndex,
  options: ProtoOptions | undefined,
): ProtoResult {
  if (index.services.length === 0 && index.messageClasses.length === 0)
    return {
      problem:
        "contains no '@service' interface or '@message' class to emit a .proto file from",
    };

  const snapshot =
    options !== undefined && options!.previous !== undefined
      ? parsePreviousProto(options!.previous!)
      : { messages: new Map<string, PrevMessage>(), enums: new Map<string, PrevEnum>() };

  let pkg = options?.packageName ?? "";
  if (pkg === "") {
    for (const s of index.services) {
      if (s.pkg !== "") {
        pkg = s.pkg;
        break;
      }
    }
  }

  let initial: string[] = [];
  for (const s of index.services) {
    for (const m of s.methods) {
      initial.push(m.reqType);
      initial.push(m.resType);
    }
  }
  for (const name of index.messageClasses) initial.push(name);

  let builder = new ProtoBuilder(index, snapshot);
  for (const name of initial) builder.enqueue(name);

  const err = builder.drain();
  if (err !== undefined) return { problem: err };

  let out = `syntax = "proto3";\n`;
  if (pkg !== "") out += `\npackage ${pkg};\n`;
  for (const s of builder.index.services) out += `\n${renderService(s)}`;
  for (const e of builder.emittedEnums) out += `\n${renderEnum(e, "")}`;
  for (const m of builder.emittedMessages) out += `\n${renderMessage(m, "")}`;
  return { proto: out };
}

// Generates a proto3 document from a single Fish source string.
export function protoSchemaFromSource(
  src: string,
  options?: ProtoOptions,
): ProtoResult {
  let ids: Ids = { last: 0 };
  let stmts: Stmt[] = [];
  try {
    stmts = parse(src, ids);
  } catch (e) {
    return { problem: `failed to parse: ${(e as { message: string }).message}` };
  }
  let index: DeclIndex = {
    services: [],
    messageClasses: [],
    classes: new Map(),
    interfaces: new Map(),
    typeAliases: new Map(),
    enums: new Map(),
  };
  const err = collectDecls(stmts, true, index);
  if (err !== undefined) return { problem: err };
  return generateFromIndex(index, options);
}

// Generates a proto3 document from a Fish file and any relative `.fsh` files it imports.
export function protoSchemaFromFile(
  filePath: string,
  src: string,
  readLocal: (path: string) => string | undefined,
  options?: ProtoOptions,
): ProtoResult {
  let ids: Ids = { last: 0 };
  let visited = new Set<string>();
  let index: DeclIndex = {
    services: [],
    messageClasses: [],
    classes: new Map(),
    interfaces: new Map(),
    typeAliases: new Map(),
    enums: new Map(),
  };

  let pending: { path: string; source: string; isEntry: boolean }[] = [
    { path: filePath, source: src, isEntry: true },
  ];
  visited.add(filePath);

  let at: usize = 0;
  while (at < pending.length) {
    const item = pending[at]!.clone();
    at += 1;
    let stmts: Stmt[] = [];
    try {
      stmts = parse(item.source, ids);
    } catch (e) {
      return {
        problem: `failed to parse '${item.path}': ${(e as { message: string }).message}`,
      };
    }
    const err = collectDecls(stmts, item.isEntry, index);
    if (err !== undefined) return { problem: err };

    const dir = dirname(item.path);
    for (const s of stmts) {
      if (
        s.kind === "import" &&
        (s.module.startsWith("./") || s.module.startsWith("../"))
      ) {
        const target = join(dir, s.module);
        if (visited.has(target)) continue;
        visited.add(target);
        const imported = readLocal(target);
        if (imported !== undefined)
          pending.push({ path: target, source: imported, isEntry: false });
      }
    }
  }

  return generateFromIndex(index, options);
}
