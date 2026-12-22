// case: bound_pattern_field_layout
type Item = { names: string[]; n: i64 };
type Wide = { a: string; names: string[]; n: i64; z: string };

class Holder {
  d: Wide;
  constructor(n: i64) {
    this.d = wide(n);
  }
}

function wide(n: i64): Wide {
  return { a: "a", names: [`x${n}`, "y"], n, z: "z" };
}

function whole<T extends { d: Item }>(v: T): i64 {
  return match (v) {
    case { d } => d.n,
  };
}

function nested<T extends { d: Item }>(v: Ref<T>): string {
  if (
    v matches {
      d: { names, n: 8 },
    }
  ) {
    return names.join(",");
  }
  return "no";
}

function implicit(v: Ref<{ d: Item }>): string {
  return match (v) {
    case { d } if d.n > 7 => d.names.join("+"),
    case { d: q } => q.names.join("-"),
  };
}

function main() {
  const [seven, eight] = [
    { d: wide(7), t: 1 },
    { d: wide(8), t: 1 },
  ];
  // expect: x8,y
  console.log(nested(eight));
  // expect: no
  console.log(nested(seven));
  // expect: x8+y
  console.log(implicit(eight));
  // expect: x9+y
  console.log(implicit(new Holder(9)));
  // expect: 7
  console.log(whole(seven));
  // expect: 9
  console.log(whole(new Holder(9)));
}

// case: bound_pattern_option_field
type Item = { names: string[]; n: i64 };
type Wide = { a: string; names: string[]; n: i64; z: string };
type Row = { d: Wide | null; t: i64 };

function kept<T extends { d: Item | null }>(vs: Ref<T[]>): string {
  let found: Ref<string[]>[] = [];
  for (const v of vs) {
    if (v matches { d: Some({ names }) }) {
      found.push(names);
    }
  }
  return found.map((names) => names.join(",")).join(" ");
}

function sum<T extends { d: Item | null }>(vs: Ref<T[]>): i64 {
  let total = 0;
  for (const v of vs) {
    total += match (v) {
      case { d: Some(x) } => x.n,
      case _ => 100,
    };
  }
  return total;
}

function main() {
  const rows: Row[] = [
    { d: { a: "a", names: ["p", "q"], n: 1, z: "z" }, t: 1 },
    { d: null, t: 2 },
    { d: { a: "a", names: ["r"], n: 3, z: "z" }, t: 3 },
  ];
  // expect: p,q r
  console.log(kept(rows));
  // expect: 104
  console.log(sum(rows));
}

// case: bound_pattern_across_pauses
type Item = { names: string[]; n: i64 };

function* parts<T extends { d: Item }>(vs: Ref<T[]>): Generator<string> {
  for (const v of vs) {
    match (v) {
      case { d } => {
        yield d.names.join(",");
        yield d.n.toString();
      },
    };
  }
}

function main() {
  const vs = [
    { d: { a: "a", names: ["p", "q"], n: 1 }, t: 1 },
    { d: { a: "b", names: ["r"], n: 2 }, t: 2 },
  ];
  // expect: p,q
  // expect: 1
  // expect: r
  // expect: 2
  for (const part of parts(vs)) console.log(part);
}

// case: bound_pattern_gives_up_rest_once
class Res {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose]() {
    console.log(`drop ${this.name}`);
  }
}

class Whole {
  a: string;
  k: Res;
  constructor() {
    this.a = "a";
    this.k = new Res("inner");
  }
  [Symbol.dispose]() {
    console.log(`drop whole ${this.a} ${this.k.name}`);
  }
}

function run<T extends { d: { k: Res } }>(make: () => T): void {
  match (make()) {
    case { d } => {
      console.log(`arm ${d.k.name}`);
    },
  };
  console.log("after");
}

function main() {
  // expect: arm k
  // expect: drop k
  // expect: drop b
  // expect: drop z
  // expect: drop t
  // expect: after
  run(() => ({
    d: { b: new Res("b"), k: new Res("k"), z: new Res("z") },
    t: new Res("t"),
  }));
  // expect: arm inner
  // expect: drop whole a inner
  // expect: drop inner
  // expect: after
  run(() => ({ d: new Whole() }));
}

// case: bound_pattern_copy_kept
type Item = { names: string[]; n: i64 };

function kept<T extends { d: Item }>(vs: Ref<T[]>): void {
  let rs: Ref<Item>[] = [];
  for (const v of vs) {
    // error: 'rs' would keep a reference to the copy this reads
    match (v) {
      case { d } => {
        rs.push(d);
      },
    };
  }
  for (const r of rs) console.log(r.n);
}

function main() {
  kept([
    { d: { a: "a", names: ["p"], n: 1 } },
    { d: { a: "b", names: ["q"], n: 2 } },
  ]);
}

// case: union_pattern_field_in_place
type Item = { names: string[]; n: i64 };
type Row = { a: i64; d: Item } | { b: string; c: i64; d: Item } | { z: i64 };

function rows(): Row[] {
  return [
    { a: 1, d: { names: ["p"], n: 1 } },
    { b: "b", c: 2, d: { names: ["q"], n: 2 } },
    { z: 3 },
  ];
}

function kept(vs: Ref<Row[]>): Ref<Item>[] {
  let rs: Ref<Item>[] = [];
  for (const v of vs) {
    if (v matches { d }) {
      rs.push(d);
    }
  }
  return rs;
}

function* each(vs: Ref<Row[]>): Generator<Ref<string[]>> {
  for (const v of vs) {
    match (v) {
      case { d: { names } } => {
        yield names;
      },
      case _ => {},
    };
  }
}

function main() {
  const vs = rows();
  // expect: 1
  // expect: 2
  for (const r of kept(vs)) console.log(r.n);
  let all: Ref<string[]>[] = [];
  for (const names of each(vs)) all.push(names);
  // expect: p q
  console.log(all.map((names) => names.join(",")).join(" "));
}

// case: union_argument_pattern_field_in_place
type Item = { names: string[]; n: i64 };
type Row = { a: i64; d: Item } | { b: string; c: i64; d: Item };

function kept<T extends { d: Item }>(vs: Ref<T[]>): void {
  let rs: Ref<Item>[] = [];
  for (const v of vs) {
    match (v) {
      case { d } => {
        rs.push(d);
      },
    };
  }
  for (const r of rs) console.log(r.n);
}

function main() {
  const vs: Row[] = [
    { a: 1, d: { names: ["p"], n: 1 } },
    { b: "b", c: 2, d: { names: ["q"], n: 2 } },
  ];
  // expect: 1
  // expect: 2
  kept(vs);
}

// case: bound_pattern_rest_taken_once
class Res {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
  [Symbol.dispose]() {
    console.log(`drop ${this.name}`);
  }
}

type Pair = { n: Res; x: Res };
type Part = { n: i64; x: { r: Res } };

function run<T extends { d: Pair }>(make: () => T): void {
  match (make()) {
    case { d: { n, ...rest } } => {
      console.log(`arm ${n.name} ${rest.x.name}`);
    },
  };
}

function optional<T extends { d: Pair | null }>(make: () => T): void {
  match (make()) {
    case { d: Some({ n, ...rest }) } => {
      console.log(`some ${n.name} ${rest.x.name}`);
    },
    case _ => {},
  };
}

function inner<T extends { d: Part }>(make: () => T): void {
  match (make()) {
    case { d: { n, ...rest } } => {
      console.log(`inner ${n} ${rest.x.r.name}`);
    },
  };
}

function wide(): { d: { a: Res; n: Res; x: Res } | null } {
  return { d: { a: new Res("a"), n: new Res("n"), x: new Res("x") } };
}

function main() {
  // expect: arm n x
  // expect: drop x
  // expect: drop n
  // expect: drop a
  run(() => ({ d: { a: new Res("a"), n: new Res("n"), x: new Res("x") } }));
  // expect: some n x
  // expect: drop x
  // expect: drop n
  // expect: drop a
  optional(wide);
  // expect: inner 1 r
  // expect: drop r
  // expect: drop a
  inner(() => ({ d: { n: 1, x: { a: new Res("a"), r: new Res("r") } } }));
}

// case: bound_pattern_last_field_wider
type Inner = { n: i64; tags: string[] };
type Item = { id: i64; meta: Inner };

function kept<T extends { d: Item }>(vs: Ref<T[]>): Ref<Item>[] {
  let rs: Ref<Item>[] = [];
  for (const v of vs) {
    match (v) {
      case { d } => {
        rs.push(d);
      },
    };
  }
  return rs;
}

function last<T extends { t: [i64, { n: i8 }] }>(
  vs: Ref<T[]>,
): Ref<[i64, { n: i8 }]>[] {
  let rs: Ref<[i64, { n: i8 }]>[] = [];
  for (const v of vs) {
    if (v matches { t }) {
      rs.push(t);
    }
  }
  return rs;
}

function row(n: i64): {
  d: { id: i64; meta: { n: i64; tags: string[]; z: string } };
} {
  return { d: { id: n, meta: { n: n * 10, tags: [`t${n}`], z: "z" } } };
}

type Pair = { t: [i64, { n: i8; z: i8 }] };

function main() {
  const rows = [row(1), row(2)];
  // expect: 1 10 t1
  // expect: 2 20 t2
  for (const r of kept(rows)) {
    console.log(r.id, r.meta.n, r.meta.tags.join(","));
  }
  const pairs: Pair[] = [
    { t: [1, { n: 3, z: 9 }] },
    { t: [2, { n: 4, z: 9 }] },
  ];
  // expect: 1 3
  // expect: 2 4
  for (const p of last(pairs)) console.log(p[0], p[1].n);
}

// case: bound_pattern_last_field_moved_along
type Item = { a: i8; m: { b: i8 } };

function kept<T extends { d: Item }>(vs: Ref<T[]>): Ref<Item>[] {
  let rs: Ref<Item>[] = [];
  for (const v of vs) {
    // error: 'rs' would keep a reference to the copy this reads
    match (v) {
      case { d } => {
        rs.push(d);
      },
    };
  }
  return rs;
}

type Row = { d: { a: i8; m: { b: i8; c: i64 } } };

function main() {
  const rows: Row[] = [{ d: { a: 1, m: { b: 2, c: 3 } } }];
  for (const r of kept(rows)) console.log(r.m.b);
}
