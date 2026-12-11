// std:crdt: replicas edited at random and merged in shuffled orders, repeated, all reach one value.
import { LWWMap, PNCounter, Text } from "../../src/std/modules/crdt.fsh";
import { Random } from "../../src/std/modules/random.fsh";

const NAMES = ["a", "b", "c"];

// Each replica makes a few random edits, then every replica merges every other's state in a
// shuffled order, twice over; afterwards all hold the same text, map and count.
function round(seed: i64): boolean {
  let rng = new Random(seed);
  let texts: Text[] = [];
  let maps: LWWMap<i64>[] = [];
  let counters: PNCounter[] = [];
  for (const n of NAMES) {
    texts.push(new Text(n));
    maps.push(new LWWMap<i64>(n));
    counters.push(new PNCounter(n));
  }
  for (let r = 0; r < 4; r++) {
    for (let i: usize = 0; i < texts.length; i++) {
      for (let e = 0; e < 3; e++) {
        const len = texts[i].length as i64;
        try {
          if (len > 0 && rng.randomInt(0, 2) === 0)
            texts[i].delete(rng.randomInt(0, len) as usize, 1);
          else
            texts[i].insert(
              rng.randomInt(0, len + 1) as usize,
              "xyz".charAt(rng.randomInt(0, 3)),
            );
        } catch (err) {
          assert(false, err.message);
        }
        const k = "k" + `${rng.randomInt(0, 4)}`;
        if (rng.randomInt(0, 4) === 0) maps[i].delete(k);
        else maps[i].set(k, rng.randomInt(0, 100));
        counters[i].increment(rng.randomInt(-5, 6));
      }
    }
    let order: usize[] = [];
    for (let i: usize = 0; i < texts.length; i++)
      for (let j: usize = 0; j < texts.length; j++)
        if (i !== j) order.push(i * 10 + j);
    rng.shuffle(order);
    for (let pass = 0; pass < 2; pass++) {
      for (const p of order) {
        const from = p % 10;
        const to = p / 10;
        const t = texts[from].clone();
        texts[to].merge(t);
        const m = maps[from].clone();
        maps[to].merge(m);
        const c = counters[from].clone();
        counters[to].merge(c);
      }
    }
  }
  for (let i: usize = 1; i < texts.length; i++) {
    if (texts[i].toString() !== texts[0].toString()) return false;
    if (counters[i].value !== counters[0].value) return false;
    for (const k of ["k0", "k1", "k2", "k3"])
      if (maps[i].get(k) !== maps[0].get(k)) return false;
  }
  return true;
}

test("replicas edited at random and merged in shuffled orders converge", () => {
  for (let s = 1; s <= 200; s++)
    assert(round(s), `replicas diverged for seed ${s}`);
});
