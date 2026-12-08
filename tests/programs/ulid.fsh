// case: ulid_shape
// expect: 26 true true true
// expect: true 10000
// A ULID is 26 characters of Crockford's base32 whose time is now; ones made in a row, mostly in
// the same millisecond, are strictly increasing and distinct.
import { decodeTime, ulid, UlidError } from "std:ulid";
async function main(): Promise<void> throws UlidError {
  const before = Date.now();
  const id = ulid();
  const after = Date.now();
  const t = decodeTime(id);
  console.log(id.length, /^[0-9A-HJKMNP-TV-Z]{26}$/.test(id), t >= before && t <= after, id[0] === "0");
  let ids: string[] = [];
  for (let i = 0; i < 10000; i++) ids.push(ulid());
  let increasing = true;
  for (let i: usize = 1; i < ids.length; i++) if (!(ids[i - 1] < ids[i])) increasing = false;
  console.log(increasing, new Set(ids).size);
}
// case: ulid_decode_time
// expect: 1469922850259 1469922850259 281474976710655
// The spec's example, in either case, and the largest time a ULID holds.
import { decodeTime, UlidError } from "std:ulid";
function main(): void throws UlidError {
  console.log(decodeTime("01ARZ3NDEKTSV4RRFFQ69G5FAV"), decodeTime("01arz3ndektsv4rrffq69g5fav"), decodeTime("7ZZZZZZZZZZZZZZZZZZZZZZZZZ"));
}
// case: ulid_decode_errors
// expect: UlidError a ULID is 26 characters, not 5: "short"
// expect: UlidError "U" isn't a ULID character, in "01ARZ3NDEKTSV4RRFFQ69G5FAU"
// expect: UlidError "81ARZ3NDEKTSV4RRFFQ69G5FAV" has a time past the largest a ULID holds, 7ZZZZZZZZZ
import { decodeTime } from "std:ulid";
function main() {
  for (const bad of ["short", "01ARZ3NDEKTSV4RRFFQ69G5FAU", "81ARZ3NDEKTSV4RRFFQ69G5FAV"]) {
    try {
      decodeTime(bad);
    } catch (e) {
      console.log(e.name, e.message);
    }
  }
}
// case: ulid_tasks
// expect: true true 20000
// Tasks on several threads share one sequence: each task's ULIDs increase, and none repeats.
import { ulid } from "std:ulid";
async function make(n: i64): Promise<string[]> {
  let out: string[] = [];
  for (let i = 0; i < n; i++) out.push(ulid());
  return out;
}
function increasing(ids: Ref<string[]>): boolean {
  for (let i: usize = 1; i < ids.length; i++) if (!(ids[i - 1] < ids[i])) return false;
  return true;
}
async function main(): Promise<void> {
  const a = spawn(make(10000));
  const b = spawn(make(10000));
  const ra = await a;
  const rb = await b;
  let all = new Set<string>();
  for (const id of ra) all.add(id);
  for (const id of rb) all.add(id);
  console.log(increasing(ra), increasing(rb), all.size);
}
