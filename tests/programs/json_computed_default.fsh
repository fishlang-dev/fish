// Computed defaults for missing JSON fields via `@json.default(<expr>)`.

// case: json_computed_default_basic
// expect: 1 42 abc true 0 1 1
// expect: 2 42 abc true 0 2 2
// expect: 99 7 xyz false 1 2 2
const counter = new Atomic(0);
function nextId(): i64 {
  return counter.add(1) + 1;
}

@derive(Json)
class Item {
  @json.default(nextId()) id: i64 = 0;
  @json.default(42) count: i64 = 0;
  @json.default("abc") tag: string = "";
  @json.default(true) active: boolean = false;
  @json.default([]) items: i64[] = [];
  @json.default(Date.now()) createdAt: i64 = 0;
  @json.default(crypto.randomUUID()) token: string = "";
}

function main(): void throws JsonError {
  const a = JSON.parse<Item>(`{}`);
  const b = JSON.parse<Item>(`{}`);
  const c = JSON.parse<Item>(`{"id":99,"count":7,"tag":"xyz","active":false,"items":[5],"createdAt":1000,"token":"fixed"}`);
  console.log(a.id, a.count, a.tag, a.active, a.items.length, a.createdAt > 0 ? 1 : 0, a.token.length === 36 && a.token !== b.token ? 1 : 0);
  console.log(b.id, b.count, b.tag, b.active, b.items.length, b.createdAt > 0 ? 2 : 0, counter.load());
  console.log(c.id, c.count, c.tag, c.active, c.items.length, c.createdAt === 1000 ? 2 : 0, counter.load());
}

// case: json_computed_default_fresh_array_and_skip
// expect: 1 10 2 20
// expect: 3 30 0
const seq = new Atomic(0);
function nextSeq(): i64 {
  return (seq.add(1) + 1) * 10;
}

@derive(Json)
class Batch {
  @json.default([nextSeq()]) nums: i64[] = [];
  @json.skip
  @json.default(nextSeq())
  internal: i64 = 0;
}

function main(): void throws JsonError {
  const a = JSON.parse<Batch>(`{}`);
  const b = JSON.parse<Batch>(`{"nums":[]}`);
  console.log(a.nums.length, a.nums[0], 2, a.internal);
  console.log(3, b.internal, b.nums.length);
}

// case: json_computed_default_type_mismatch
// error: is not assignable to return type 'i64'
@derive(Json)
class Bad {
  @json.default(crypto.randomUUID()) n: i64 = 0;
}
function main() {
  console.log(JSON.stringify(new Bad()));
}

// case: json_computed_default_throws
// error: throws
function fail(): i64 throws Error {
  throw new Error("boom");
}
@derive(Json)
class BadThrows {
  @json.default(fail()) n: i64 = 0;
}
function main() {
  console.log(JSON.stringify(new BadThrows()));
}
