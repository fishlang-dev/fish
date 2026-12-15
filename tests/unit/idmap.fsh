// The compact id-keyed table behind the per-node tables, checked against `Map`.
import { IdMap } from "../../src/idmap.fsh";

test("an id map agrees with Map through sets, replacements and deletes", () => {
  let mine = new IdMap<i64>();
  let map = new Map<usize, i64>();
  let x: i64 = 7;
  for (let i = 0; i < 20000; i++) {
    x = (x * 1103515245 + 12345) % 2147483648;
    const id = (((x >> 8) % 900) + 1) as usize;
    if (x % 5 === 0) assert(mine.delete(id) === map.delete(id));
    else {
      mine.set(id, x);
      map.set(id, x);
    }
    assert(mine.get(id) === map.get(id) && mine.has(id) === map.has(id));
    assert(mine.size === map.size);
  }
  assert([...mine.keys()].join() === [...map.keys()].join());
  assert([...mine.values()].join() === [...map.values()].join());
  assert(mine.ids().join() === [...map.keys()].join());
});

test("an id map holds values that own memory, and few entries without an index", () => {
  let m = new IdMap<string[]>();
  for (let i: usize = 1; i <= 8; i++) m.set(i * 1000, [`v${i}`]);
  m.set(3000, ["again"]);
  assert(m.get(3000)![0] === "again");
  assert(m.get(3) === undefined);
  assert(m.delete(1000) && !m.delete(1000));
  assert(m.ids()[0] === 2000);
  for (let i: usize = 9; i <= 40; i++) m.set(i * 1000, [`v${i}`]);
  assert(m.get(40000)![0] === "v40");
  assert(m.get(8000)![0] === "v8");
  assert(m.size === 39);
});
