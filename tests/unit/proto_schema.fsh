// `fishc schema proto`: proto3 generation from Fish gRPC services and messages, with stable
// field numbers and reserved ranges across schema changes.
import { commandNamed, flagsOf, usageOf } from "../../src/commands.fsh";
import {
  parsePreviousProto,
  protoSchemaFromFile,
  protoSchemaFromSource,
  type ProtoOptions,
} from "../../src/proto.fsh";
import { same } from "./support.fsh";

function expectProto(src: string, options?: ProtoOptions): string {
  const made = protoSchemaFromSource(src, options);
  assert(
    "proto" in made,
    `expected proto3 output, got problem: ${"problem" in made ? made.problem : ""}`,
  );
  return "proto" in made ? made.proto : "";
}

function expectProblem(src: string, options?: ProtoOptions): string {
  const made = protoSchemaFromSource(src, options);
  assert(
    "problem" in made,
    `expected refusal, got proto:\n${"proto" in made ? made.proto : ""}`,
  );
  return "problem" in made ? made.problem : "";
}

test("generates proto3 for unary and streaming RPCs, nested messages, enums, repeated, map, optional, and all scalar types", () => {
  const src = `
import { message, field, service, GrpcError } from "std:grpc";

/** User account status. */
enum Status {
  STATUS_UNSPECIFIED = 0,
  STATUS_ACTIVE = 1,
  STATUS_SUSPENDED = 2,
}

type Role = "admin" | "member";

@message class Address {
  city: string = "";
  zip?: string;
}

@message class User {
  id: i64 = 0;
  age: i32 = 0;
  flags: u32 = 0;
  seq: u64 = 0;
  ratio: f32 = 0;
  score: f64 = 0;
  rating: number = 0;
  active: boolean = false;
  avatar: Uint8Array = new Uint8Array(0);
  raw: Buffer = new Uint8Array(0);
  payload: u8[] = [];
  tags: string[] = [];
  labels: Map<string, i32> = new Map();
  nickname: string | null = null;
  status: Status = Status.STATUS_UNSPECIFIED;
  role: Role = "member";
  address: Address = new Address();
  meta: { source: string; version: i32 } = { source: "", version: 0 };
}

@message class GetUserRequest {
  id: i64 = 0;
}

@message class ChatChunk {
  text: string = "";
}

/** Greeter and user directory service. */
@service("acme.users.v1.UserService")
interface UserService {
  /** Fetch a single user by id. */
  getUser(req: GetUserRequest): Promise<User | GrpcError>;
  watchUser(req: GetUserRequest): AsyncGenerator<User | GrpcError>;
  uploadUsers(reqs: AsyncGenerator<User>): Promise<GetUserRequest>;
  chat(reqs: AsyncGenerator<ChatChunk>): AsyncGenerator<ChatChunk | GrpcError>;
}
`;

  const proto = expectProto(src);
  same(
    proto,
    `syntax = "proto3";

package acme.users.v1;

// Greeter and user directory service.
service UserService {
  // Fetch a single user by id.
  rpc GetUser (GetUserRequest) returns (User);
  rpc WatchUser (GetUserRequest) returns (stream User);
  rpc UploadUsers (stream User) returns (GetUserRequest);
  rpc Chat (stream ChatChunk) returns (stream ChatChunk);
}

// User account status.
enum Status {
  STATUS_UNSPECIFIED = 0;
  STATUS_ACTIVE = 1;
  STATUS_SUSPENDED = 2;
}

enum Role {
  ROLE_UNSPECIFIED = 0;
  ROLE_ADMIN = 1;
  ROLE_MEMBER = 2;
}

message GetUserRequest {
  int64 id = 1;
}

message User {
  message Meta {
    string source = 1;
    int32 version = 2;
  }
  int64 id = 1;
  int32 age = 2;
  uint32 flags = 3;
  uint64 seq = 4;
  float ratio = 5;
  double score = 6;
  double rating = 7;
  bool active = 8;
  bytes avatar = 9;
  bytes raw = 10;
  bytes payload = 11;
  repeated string tags = 12;
  map<string, int32> labels = 13;
  optional string nickname = 14;
  Status status = 15;
  Role role = 16;
  Address address = 17;
  Meta meta = 18;
}

message ChatChunk {
  string text = 1;
}

message Address {
  string city = 1;
  optional string zip = 2;
}
`,
    "full proto3 output",
  );
});

test("keeps field numbers stable across reordering, removals (reserved), additions, and nested message edits", () => {
  const v1 = `
import { message, service } from "std:grpc";

@message class Profile {
  id: i64 = 0;
  name: string = "";
  email: string = "";
  bio: string = "";
  meta: { region: string; tier: i32 } = { region: "", tier: 0 };
}

@service("app.Profiles")
interface Profiles {
  get(req: Profile): Promise<Profile>;
}
`;

  const proto1 = expectProto(v1);
  assert(proto1.includes("int64 id = 1;"), "v1 id = 1");
  assert(proto1.includes("string name = 2;"), "v1 name = 2");
  assert(proto1.includes("string email = 3;"), "v1 email = 3");
  assert(proto1.includes("string bio = 4;"), "v1 bio = 4");
  assert(proto1.includes("Meta meta = 5;"), "v1 meta = 5");

  // v2: reorder email before id, remove name (2) and bio (4), add phone and verified,
  // and in nested Meta: remove region (1), keep tier (2), add zone (3).
  const v2 = `
import { message, service } from "std:grpc";

@message class Profile {
  email: string = "";
  phone: string = "";
  id: i64 = 0;
  meta: { zone: string; tier: i32 } = { zone: "", tier: 0 };
  verified: boolean = false;
}

@service("app.Profiles")
interface Profiles {
  get(req: Profile): Promise<Profile>;
}
`;

  const proto2 = expectProto(v2, { previous: proto1 });
  same(
    proto2,
    `syntax = "proto3";

package app;

service Profiles {
  rpc Get (Profile) returns (Profile);
}

message Profile {
  reserved 2, 4;
  message Meta {
    reserved 1;
    string zone = 3;
    int32 tier = 2;
  }
  string email = 3;
  string phone = 6;
  int64 id = 1;
  Meta meta = 5;
  bool verified = 7;
}
`,
    "v2 preserves surviving numbers, reserves removed numbers, assigns fresh numbers",
  );

  // v3: remove email (3) and add handle -> reserved becomes 2 to 4, handle gets 8.
  const v3 = `
import { message, service } from "std:grpc";

@message class Profile {
  id: i64 = 0;
  phone: string = "";
  meta: { zone: string; tier: i32 } = { zone: "", tier: 0 };
  verified: boolean = false;
  handle: string = "";
}

@service("app.Profiles")
interface Profiles {
  get(req: Profile): Promise<Profile>;
}
`;

  const proto3 = expectProto(v3, { previous: proto2 });
  assert(
    proto3.includes("  reserved 2 to 4;\n"),
    `expected contiguous reserved 2 to 4, got:\n${proto3}`,
  );
  assert(proto3.includes("int64 id = 1;"), "v3 id stays 1");
  assert(proto3.includes("string phone = 6;"), "v3 phone stays 6");
  assert(proto3.includes("bool verified = 7;"), "v3 verified stays 7");
  assert(proto3.includes("string handle = 8;"), "v3 handle gets 8");
});

test("supports @field(n) and @proto(n) pins and skips protobuf reserved range 19000..19999", () => {
  const src = `
import { message, field } from "std:grpc";

@message class Packet {
  id: i64 = 0;
  @field(5) tags: string[] = [];
  score: f64 = 0;
  @proto(18999) boundary: i32 = 0;
  afterBoundary: string = "";
}
`;
  const proto = expectProto(src, { packageName: "net.v1" });
  same(
    proto,
    `syntax = "proto3";

package net.v1;

message Packet {
  int64 id = 1;
  repeated string tags = 5;
  double score = 6;
  int32 boundary = 18999;
  string afterBoundary = 20000;
}
`,
    "explicit @field/@proto pins and 19000..19999 skip",
  );

  // Evolving after 18999 when adding a new field also skips 19000..19999.
  const prev = `syntax = "proto3";
message Near {
  int32 a = 18999;
}
`;
  const next = expectProto(
    `@message class Near { a: i32 = 0; b: string = ""; }`,
    { previous: prev },
  );
  assert(
    next.includes("int32 a = 18999;") && next.includes("string b = 20000;"),
    `expected b = 20000 after 18999, got:\n${next}`,
  );
});

test("resolves local imports in protoSchemaFromFile and allows --package override", () => {
  const typesSrc = `
@message export class Item {
  sku: string = "";
  price: f64 = 0;
}
`;
  const entrySrc = `
import { service } from "std:grpc";
import { Item } from "./types.fsh";

@message class ListReply {
  items: Item[] = [];
}

@message class Empty {}

@service("shop.Catalog")
interface Catalog {
  list(req: Empty): Promise<ListReply>;
}
`;
  const made = protoSchemaFromFile(
    "/proj/service.fsh",
    entrySrc,
    (p: string): string | undefined => (p === "/proj/types.fsh" ? typesSrc : undefined),
    { packageName: "custom.catalog.v2" },
  );
  assert("proto" in made, "multi-file proto generation succeeds");
  const proto = "proto" in made ? made.proto : "";
  assert(proto.includes("package custom.catalog.v2;"), "package override applied");
  assert(proto.includes("message Item {"), "imported message emitted");
  assert(proto.includes("repeated Item items = 1;"), "imported message referenced");
});

test("refuses reusing reserved field numbers, invalid @field numbers, and empty files", () => {
  const prev = `syntax = "proto3";
message Foo {
  reserved 2;
  string a = 1;
}
`;
  const reuseErr = expectProblem(
    `@message class Foo { a: string = ""; @field(2) b: string = ""; }`,
    { previous: prev },
  );
  assert(
    reuseErr.includes("reserved field number 2"),
    `expected reserved collision error, got: ${reuseErr}`,
  );

  const rangeErr = expectProblem(
    `@message class Bad { @field(19500) x: i32 = 0; }`,
  );
  assert(
    rangeErr.includes("out of range"),
    `expected range error, got: ${rangeErr}`,
  );

  const emptyErr = expectProblem(`export function helper(): i32 { return 1; }`);
  assert(
    emptyErr.includes("no '@service'"),
    `expected empty file error, got: ${emptyErr}`,
  );
});

test("parsePreviousProto handles comments, options, maps, and reserved ranges", () => {
  const text = `
syntax = "proto3";
// Top-level comment
message Order {
  reserved 2, 4 to 6, "legacy";
  /* block comment */
  string id = 1 [deprecated = true];
  map<string, int64> counts = 7;
  optional string note = 8;
}
`;
  const snap = parsePreviousProto(text);
  const order = snap.messages.get("Order");
  assert(order !== undefined, "Order parsed");
  assert(order!.fields.get("id") === 1, "id = 1");
  assert(order!.fields.get("counts") === 7, "counts = 7");
  assert(order!.fields.get("note") === 8, "note = 8");
  assert(order!.reserved.has(2), "reserved 2");
  assert(order!.reserved.has(4), "reserved 4");
  assert(order!.reserved.has(5), "reserved 5");
  assert(order!.reserved.has(6), "reserved 6");
  assert(!order!.reserved.has(3), "3 not reserved");
});

test("enum evolution preserves surviving values, reserves removed values, and keeps 0 first", () => {
  const prev = `syntax = "proto3";

enum State {
  reserved 4;
  STATE_UNSPECIFIED = 0;
  STATE_PENDING = 1;
  STATE_ACTIVE = 2;
  STATE_CLOSED = 3;
}

message Job {
  State state = 1;
}
`;
  // Remove STATE_PENDING (1), reorder STATE_CLOSED before STATE_ACTIVE,
  // and add new uninitialized STATE_ARCHIVED and STATE_FAILED.
  // Neither may reuse reserved 1 or 4 or collide with surviving 2 or 3.
  const evolved = expectProto(
    `
enum State {
  STATE_CLOSED,
  STATE_ARCHIVED,
  STATE_UNSPECIFIED,
  STATE_ACTIVE,
  STATE_FAILED,
}

@message class Job {
  state: State = State.STATE_UNSPECIFIED;
}
`,
    { previous: prev },
  );
  same(
    evolved,
    `syntax = "proto3";

enum State {
  reserved 1, 4;
  STATE_UNSPECIFIED = 0;
  STATE_CLOSED = 3;
  STATE_ARCHIVED = 5;
  STATE_ACTIVE = 2;
  STATE_FAILED = 6;
}

message Job {
  State state = 1;
}
`,
    "evolved enum keeps 0 first, reserves removed/old numbers, and assigns fresh numbers",
  );

  // Fresh enum where 0 is declared after non-zero values still emits 0 first.
  const nonZeroFirst = expectProto(`
enum Code {
  CODE_OK = 1,
  CODE_UNKNOWN = 0,
  CODE_ERR = 2,
}

@message class Reply {
  code: Code = Code.CODE_UNKNOWN;
}
`);
  same(
    nonZeroFirst,
    `syntax = "proto3";

enum Code {
  CODE_UNKNOWN = 0;
  CODE_OK = 1;
  CODE_ERR = 2;
}

message Reply {
  Code code = 1;
}
`,
    "non-zero-first enum moves 0 value to first position",
  );

  // Idempotent re-run on an enum without a 0 member must not emit `reserved 0;`.
  const noZeroSrc = `
enum Status {
  OK = 1,
  ERR = 2,
}

@message class CheckReply {
  status: Status = Status.OK;
}
`;
  const run1 = expectProto(noZeroSrc);
  const run2 = expectProto(noZeroSrc, { previous: run1 });
  assert(
    !run2.includes("reserved 0"),
    `idempotent re-run must not reserve 0, got:\n${run2}`,
  );
  same(run2, run1, "idempotent re-run of enum without 0 member");
});

test("refuses swapping or conflicting @field re-pins in the same edit", () => {
  const prev = `syntax = "proto3";

message Pair {
  string a = 1;
  string b = 2;
}
`;
  // Swapping a (1 -> 2) and b (2 -> 1) in one edit must be refused rather than emitting
  // a number as both assigned and reserved.
  const swapErr = expectProblem(
    `
@message class Pair {
  @field(2) a: string = "";
  @field(1) b: string = "";
}
`,
    { previous: prev },
  );
  assert(
    swapErr.includes("reserved field number 2"),
    `expected swap re-pin refusal, got: ${swapErr}`,
  );

  // Re-pinning b (2 -> 1) while a still owns 1 must also be refused.
  const stealErr = expectProblem(
    `
@message class Pair {
  a: string = "";
  @field(1) b: string = "";
}
`,
    { previous: prev },
  );
  assert(
    stealErr.includes("conflicts with field number 1"),
    `expected re-pin conflict refusal, got: ${stealErr}`,
  );

  // Re-pinning a (1 -> 5) while b stays 2 is valid and reserves 1 cleanly.
  const validRepin = expectProto(
    `
@message class Pair {
  @field(5) a: string = "";
  b: string = "";
}
`,
    { previous: prev },
  );
  same(
    validRepin,
    `syntax = "proto3";

message Pair {
  reserved 1;
  string a = 5;
  string b = 2;
}
`,
    "valid re-pin reserves old number without conflict",
  );
});

test("commands.fsh advertises fishc schema proto usage and flags", () => {
  const cmd = commandNamed("schema");
  assert(cmd !== undefined, "schema command exists");
  const usage = usageOf("schema");
  assert(
    usage.includes(
      "fishc schema proto <file.fsh> [-o <out.proto>] [--package <pkg>] [--previous <old.proto>]",
    ),
    `expected schema proto usage, got:\n${usage}`,
  );
  const flags = flagsOf("schema");
  assert(flags.includes("--package"), "schema flags include --package");
  assert(flags.includes("--previous"), "schema flags include --previous");
});
