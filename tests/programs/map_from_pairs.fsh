// case: map_from_pairs_inferred
// expect: 2 10 20
// expect: 2 10 20
// expect: 2 10 20
// expect: 2 2 1
type Point = { id: i64; score: i64 };
type User = { id: string; score: i64 };

function main() {
  const ids: i64[] = [1, 2];
  const im = new Map(ids.map((id) => [id, id * 10]));
  console.log(im.size, im.get(1), im.get(2));

  const pts: Point[] = [
    { id: 1, score: 10 },
    { id: 2, score: 20 },
  ];
  const pm = new Map(pts.map((p) => [p.id, p.clone()]));
  console.log(pm.size, pm.get(1)!.score, pm.get(2)!.score);

  const users: User[] = [
    { id: "alpha-long-key-for-heap", score: 10 },
    { id: "beta-long-key-for-heap", score: 20 },
  ];
  const um = new Map(users.map((u) => [u.id, u.clone()]));
  console.log(
    um.size,
    um.get("alpha-long-key-for-heap")!.score,
    um.get("beta-long-key-for-heap")!.score,
  );

  const bm = new Map(
    users.map((u) => {
      const nums = [u.score, u.score + 1];
      return [u.id, nums];
    }),
  );
  console.log(
    bm.size,
    bm.get("alpha-long-key-for-heap")!.length,
    bm.get("beta-long-key-for-heap")![0] === 20 ? 1 : 0,
  );
}

// case: map_from_pairs_explicit
// expect: 2 10 20
// expect: 2 10 0
// expect: 2 1 1
type User = { id: string; score: i64 };

function main() {
  const users: User[] = [
    { id: "alpha-long-key-for-heap", score: 10 },
    { id: "beta-long-key-for-heap", score: 20 },
  ];
  const m1 = new Map<string, User>(users.map((u) => [u.id, u.clone()]));
  console.log(
    m1.size,
    m1.get("alpha-long-key-for-heap")!.score,
    m1.get("beta-long-key-for-heap")!.score,
  );

  const m2 = new Map<string, i64>(
    users.map((u) => {
      if (u.score < 15) return [u.id, u.score];
      return [u.id, 0];
    }),
  );
  console.log(
    m2.size,
    m2.get("alpha-long-key-for-heap"),
    m2.get("beta-long-key-for-heap"),
  );

  const m3: Map<string, f64> = new Map(users.map((u) => [u.id, 1]));
  console.log(
    m3.size,
    m3.get("alpha-long-key-for-heap"),
    m3.get("beta-long-key-for-heap"),
  );
}

// case: object_from_entries_pairs
// expect: 10 20
// expect: 10 20
// expect: 1 2
// expect: 3 4
type Entry = { name: string; val: i64 };

function main() {
  const xs: Entry[] = [
    { name: "first-entry-name", val: 10 },
    { name: "second-entry-name", val: 20 },
  ];
  const o1 = Object.fromEntries(xs.map((x) => [x.name, x.val]));
  console.log(o1["first-entry-name"], o1["second-entry-name"]);

  const o2 = Object.fromEntries(
    xs.map((x) => {
      return [x.name, x.val];
    }),
  );
  console.log(o2["first-entry-name"], o2["second-entry-name"]);

  const o3 = Object.fromEntries([
    ["a", 1],
    ["b", 2],
  ]);
  console.log(o3.a, o3.b);

  const k = "dynamic-key-name";
  const o4 = Object.fromEntries([
    [k, 3],
    ["other-key-name", 4],
  ]);
  console.log(o4[k], o4["other-key-name"]);
}

// case: chained_pair_lists
// expect: 2 10 20
// expect: 2 10 20
// expect: 2 10 20
// expect: 10 20
// expect: 10 20
type Entry = { name: string; val: i64 };

function main() {
  const xs: Entry[] = [
    { name: "first-entry-name", val: 0 },
    { name: "second-entry-name", val: 10 },
    { name: "third-entry-name", val: 20 },
  ];

  const mFiltered = new Map(
    xs.map((x) => [x.name, x.val]).filter((p) => p[1] > 0),
  );
  console.log(
    mFiltered.size,
    mFiltered.get("second-entry-name"),
    mFiltered.get("third-entry-name"),
  );

  const mSliced = new Map<string, i64>(
    xs.map((x) => [x.name, x.val]).slice(1, 3),
  );
  console.log(
    mSliced.size,
    mSliced.get("second-entry-name"),
    mSliced.get("third-entry-name"),
  );

  const mFlat = new Map<string, i64>(
    xs.flatMap((x) => (x.val > 0 ? [[x.name, x.val]] : [])),
  );
  console.log(
    mFlat.size,
    mFlat.get("second-entry-name"),
    mFlat.get("third-entry-name"),
  );

  const oFiltered = Object.fromEntries(
    xs.map((x) => [x.name, x.val]).filter((p) => p[1] > 0),
  );
  console.log(oFiltered["second-entry-name"], oFiltered["third-entry-name"]);

  const dFiltered: Record<string, i64> = Object.fromEntries(
    xs.map((x) => [x.name, x.val]).filter((p) => p[1] > 0),
  );
  console.log(dFiltered["second-entry-name"], dFiltered["third-entry-name"]);
}

// case: array_literals_outside_pair_context_unchanged
// expect: 3 3
type Entry = { name: string; val: i64 };

function main() {
  const x: Entry = { name: "a", val: 1 };
  let plain = [x.name, x.val];
  plain.push("extra");

  const xs: Entry[] = [{ name: "a", val: 1 }];
  let mapped = xs.map((item) => [item.name, item.val]);
  mapped[0]!.push(2);
  console.log(plain.length, mapped[0]!.length);
}
