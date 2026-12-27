// case: join_whose_separator_empties_the_option
// error: cannot mutably lend 'h' while 'h.a.xs' is lent to 'join' for this call
class Row {
  xs: string[] = ["x".repeat(30), "y".repeat(30)];
}
class Held {
  a: Row | null = new Row();
}
function swap(h: Mut<Held>): string {
  h.a = null;
  return "|";
}
function main(): void {
  let h = new Held();
  console.log(h.a?.xs.join(swap(h)) ?? "none");
}

// case: join_whose_separator_empties_a_choice
// error: cannot mutably lend 'h' while 'h.a' is lent to 'join' for this call
class Row {
  seen: Cell<i64> = new Cell(0);
  xs: string[] = ["x".repeat(30), "y".repeat(30)];
}
class Held {
  a: Row | null = new Row();
  b: Row | null = null;
}
function swap(h: Mut<Held>): string {
  h.a = null;
  return "|";
}
function main(): void {
  let h = new Held();
  const first = h.b === null;
  console.log((first ? h.a : h.b)?.xs.join(swap(h)) ?? "none");
}

// case: includes_after_a_fallback
// error: is lent to 'includes' for this call
class Row {
  seen: Cell<i64> = new Cell(0);
  xs: string[] = ["x".repeat(30), "y".repeat(30)];
}
class Held {
  a: Row | null = null;
  rows: (Row | null)[] = [new Row()];
}
function swap(h: Mut<Held>): string {
  h.rows = [];
  return "y";
}
function main(): void {
  let h = new Held();
  console.log((h.a ?? h.rows[0])?.xs.includes(swap(h)) ?? false);
}

// case: index_of_after_a_match
// error: is lent to 'indexOf' for this call
class Row {
  seen: Cell<i64> = new Cell(0);
  xs: string[] = ["x".repeat(30), "y".repeat(30)];
}
class Held {
  a: Row | null = new Row();
  b: Row | null = null;
  n: i64 = 1;
}
function swap(h: Mut<Held>): string {
  h.a = null;
  return "y";
}
function main(): void {
  let h = new Held();
  console.log(match (h.n) { case 1 => h.a, case _ => h.b }?.xs.indexOf(swap(h)) ?? 9);
}

// case: map_whose_callback_empties_the_option
// error: is lent to 'map' for this call
class Row {
  xs: string[] = ["x".repeat(30), "y".repeat(30)];
}
class Held {
  a: Row | null = new Row();
}
function main(): void {
  let h = new Held();
  const names = h.a?.xs.map((x) => {
    h.a = null;
    return x + "!";
  });
  console.log(names?.length ?? 0);
}

// case: join_of_an_array_two_options_down
// error: is lent to 'join' for this call
class Leaf {
  xs: string[] = ["x".repeat(30), "y".repeat(30)];
}
class Row {
  leaf: Leaf | null = new Leaf();
}
class Held {
  a: Row | null = new Row();
}
function swap(h: Mut<Held>): string {
  h.a = null;
  return "|";
}
function main(): void {
  let h = new Held();
  console.log(h.a?.leaf?.xs.join(swap(h)) ?? "none");
}

// case: some_of_an_optional_array
// error: is lent to 'some' for this call
function main(): void {
  let xs: string[] | null = ["x".repeat(30), "y".repeat(30)];
  const found = xs?.some((x) => {
    xs = null;
    return x === "no";
  });
  console.log(found ?? false);
}

// case: to_string_of_an_optional_bigint
// error: is lent to 'toString' for this call
class Row {
  n: bigint = 12345678901234567890123n * 7n;
}
class Held {
  a: Row | null = new Row();
}
function radix(h: Mut<Held>): i64 {
  h.a = null;
  return 16;
}
function main(): void {
  let h = new Held();
  console.log(h.a?.n.toString(radix(h)) ?? "none");
}

// case: arguments_that_leave_the_receiver_alone
// expect: x-y
// expect: x+y
// expect: x*y
// expect: x!y!
// expect: true 1
// expect: 3
// expect: 2
// expect: 2
class Row {
  seen: Cell<i64> = new Cell(0);
  xs: string[] = ["x", "y"];
  mark: string = "*";
}
class Held {
  a: Row | null = new Row();
  b: Row | null = null;
  other: string[] = ["-"];
}
function mark(h: Ref<Held>): string {
  return h.other[0] === "-" ? "+" : "-";
}
function next(names: Mut<string[]>): string {
  names.push("y");
  return names[names.length - 1];
}
function main(): void {
  let h = new Held();
  const first = h.b === null;
  console.log(h.a?.xs.join(h.other[0]) ?? "none");
  console.log((first ? h.a : h.b)?.xs.join(mark(h)) ?? "none");
  console.log(h.a?.xs.join(h.a?.mark ?? "none") ?? "none");
  console.log(h.a?.xs.map((x) => x + "!").join("") ?? "none");
  console.log(h.a?.xs.includes(next(h.other)) ?? false, (first ? h.a : h.b)?.xs.indexOf(next(h.other)) ?? 9);
  let count = 0;
  h.a?.xs.forEach((x) => {
    count += x.length;
  });
  console.log(count + (h.a?.xs.length ?? 0) - 1);
  console.log(h.other.length - 1);
  console.log(h.a?.xs.filter((x) => x !== mark(h)).length ?? 0);
}

// case: a_choice_that_copies_first_can_be_emptied_by_an_argument
// expect: x|y
// expect: x|y
// expect: x,y
// expect: 0
class Row {
  xs: string[] = ["x", "y"];
}
class Held {
  a: Row | null = new Row();
  b: Row | null = null;
  names: string[] = ["x", "y"];
  maybe: string[] | null = ["x", "y"];
}
function swap(h: Mut<Held>): string {
  h.a = null;
  h.names = [];
  h.maybe = null;
  return "|";
}
function main(): void {
  let h = new Held();
  const first = h.b === null;
  console.log((first ? h.a : h.b)?.xs.join(swap(h)) ?? "none");
  h = new Held();
  console.log((first ? h.names : ["z"]).join(swap(h)));
  h = new Held();
  const kept = (h.maybe ?? []).map((x) => {
    swap(h);
    return x;
  });
  console.log(kept.join());
  console.log(h.names.length);
}
