// Inferred type predicates on array filter, find, findLast, and every callbacks.

// case: inferred_filter_nullish
function main(): void {
  const xs: (string | null)[] = ["alpha", null, "beta", null, "gamma"];
  const a: string[] = xs.filter((e) => e !== null);
  const b: string[] = xs.filter((e) => e !== undefined);
  const d: string[] = xs.filter((e) => {
    return e !== null;
  });
  const f: string[] = xs.filter((e, i) => e !== null && i > 0);
  console.log(a.join(","));
  console.log(b.length, d.length);
  console.log(f.join(","));
}
// expect: alpha,beta,gamma
// expect: 3 3
// expect: beta,gamma

// case: inferred_filter_typeof
function main(): void {
  const mixed: (string | i64 | boolean)[] = ["hi", 10, true, "world", 25, false];
  const strs: string[] = mixed.filter((e) => typeof e === "string");
  const nums: i64[] = mixed.filter((e) => typeof e === "number");
  const bools: boolean[] = mixed.filter((e) => typeof e === "boolean");
  const noBool: (string | i64)[] = mixed.filter((e) => typeof e !== "boolean");
  console.log(strs.join("-"));
  let sum = 0;
  for (const n of nums) sum += n;
  console.log(sum, bools.length, noBool.length);
}
// expect: hi-world
// expect: 35 2 4

// case: inferred_filter_instanceof
class Dog {
  name: string;
  constructor(name: string) {
    this.name = name;
  }
}
class Cat {
  lives: i64;
  constructor(lives: i64) {
    this.lives = lives;
  }
}
function main(): void {
  const pets: (Dog | Cat | string)[] = [new Dog("rex"), new Cat(9), "stray", new Dog("luna")];
  const dogs: Dog[] = pets.filter((e) => e instanceof Dog);
  const notDogs: (Cat | string)[] = pets.filter((e) => !(e instanceof Dog));
  console.log(dogs.map((d) => d.name).join(","));
  console.log(notDogs.length);
}
// expect: rex,luna
// expect: 2

// case: inferred_filter_discriminated
type Item =
  | { kind: "a"; text: string }
  | { kind: "b"; count: i64 }
  | { kind: "c"; flag: boolean };

type Res = { ok: true; value: string } | { ok: false; err: string };

function main(): void {
  const items: Item[] = [
    { kind: "a", text: "one" },
    { kind: "b", count: 2 },
    { kind: "a", text: "two" },
    { kind: "c", flag: true },
  ];
  const onlyA = items.filter((e) => e.kind === "a");
  console.log(onlyA.map((x) => x.text).join(","));
  const notB = items.filter((e) => e.kind !== "b");
  console.log(notB.length);

  const results: Res[] = [
    { ok: true, value: "yes" },
    { ok: false, err: "no" },
    { ok: true, value: "ok" },
  ];
  const oks = results.filter((r) => r.ok);
  console.log(oks.map((r) => r.value).join(","));
}
// expect: one,two
// expect: 3
// expect: yes,ok

// case: inferred_filter_compound
function main(): void {
  const xs: (string | null)[] = ["", null, "fish", "go", null];
  const nonEmpty: string[] = xs.filter((e) => e !== null && e.length > 0);
  const deMorgan: string[] = xs.filter((e) => !(e === null || e.length === 0));
  console.log(nonEmpty.join(","));
  console.log(deMorgan.join(","));

  const mixed: (string | i64 | boolean)[] = ["a", 1, true, "b", 2];
  const strOrNum: (string | i64)[] = mixed.filter(
    (e) => typeof e === "string" || typeof e === "number",
  );
  console.log(strOrNum.length);
}
// expect: fish,go
// expect: fish,go
// expect: 4

// case: inferred_find_and_findlast
class Box {
  label: string;
  constructor(label: string) {
    this.label = label;
  }
}
type Entry = { kind: "a"; text: string } | { kind: "b"; count: i64 };

function main(): void {
  const mixed: (string | i64)[] = [1, "first", 2, "second", 3];
  const firstStr: string | null = mixed.find((e) => typeof e === "string");
  const lastStr: string | null = mixed.findLast((e) => typeof e === "string");
  const lastNum: i64 | null = mixed.findLast((e) => typeof e === "number");
  if (firstStr !== null) console.log(firstStr.length);
  if (lastStr !== null) console.log(lastStr);
  if (lastNum !== null) console.log(lastNum + 10);

  const entries: Entry[] = [
    { kind: "b", count: 1 },
    { kind: "a", text: "alpha" },
    { kind: "a", text: "omega" },
  ];
  const fa = entries.find((e) => e.kind === "a");
  const la = entries.findLast((e) => e.kind === "a");
  if (fa !== null) console.log(fa.text);
  if (la !== null) console.log(la.text);

  const boxed: (Box | i64)[] = [1, new Box("b1"), new Box("b2")];
  const fb = boxed.find((e) => e instanceof Box);
  const lb = boxed.findLast((e) => e instanceof Box);
  if (fb !== null) console.log(fb.label);
  if (lb !== null) console.log(lb.label);
}
// expect: 5
// expect: second
// expect: 13
// expect: alpha
// expect: omega
// expect: b1
// expect: b2

// case: inferred_every_narrows
type Tag = { kind: "a"; text: string } | { kind: "b"; count: i64 };

function joinAll(xs: Ref<string[]>): string {
  return xs.join(":");
}

function checkEarlyReturn(xs: (string | null)[]): string {
  if (!xs.every((e) => e !== null)) return "had-null";
  return xs.map((s) => s.toUpperCase()).join("-");
}

function main(): void {
  const xs: (string | null)[] = ["one", "two", "three"];
  if (xs.every((e) => e !== null)) {
    const narrow: string[] = xs;
    console.log(narrow[0].length, joinAll(xs));
    let total: usize = 0;
    for (const s of xs) total += s.length;
    console.log(total);
  }
  console.log(xs.length);

  const tags: Tag[] = [
    { kind: "a", text: "x" },
    { kind: "a", text: "y" },
  ];
  if (tags.every((e) => e.kind === "a")) {
    console.log(tags.map((t) => t.text).join(","));
  }

  console.log(checkEarlyReturn(["a", "b"]));
  console.log(checkEarlyReturn(["a", null]));
}
// expect: 3 one:two:three
// expect: 11
// expect: 3
// expect: x,y
// expect: A-B
// expect: had-null

// case: inferred_or_with_non_narrowing_keeps_wide
function main(): void {
  const xs: (string | null)[] = ["a", null];
  const flag = true;
  const kept: string[] = xs.filter((e) => e !== null || flag);
  console.log(kept.length);
}
// error: type '(null | string)[]' is not assignable to type 'string[]'

// case: inferred_every_else_does_not_narrow
function main(): void {
  const xs: (string | null)[] = ["a", null];
  if (xs.every((e) => e !== null)) {
    console.log(xs.length);
  } else {
    const bad: string[] = xs;
    console.log(bad.length);
  }
}
// error: type '(null | string)[]' is not assignable to type 'string[]'
