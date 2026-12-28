// A function a recursive type holds takes and gives the type itself, however it is written.
// case: recursive_handler_field
type Handler = (e: Event) => void;
type Event = { name: string; next: Event | null; on: Handler | null };

function show(e: Event): void {
  console.log("show", e.name);
}

function main() {
  const h = (e: Event): void => {
    console.log(e.name);
  };
  const e: Event = { name: "a", next: null, on: h };
  const f = e.on;
  if (f !== null) f({ name: "b", next: null, on: show });
}
// expect: b
// case: recursive_state_machine
type Step = (s: State) => State;
type State = { n: i64; step: Step | null; last: i64 };

function down(s: State): State {
  return { n: s.n - 1, step: s.n > 1 ? down : null, last: s.n };
}

function main() {
  let s: State = { n: 2, step: down, last: 0 };
  for (;;) {
    const step = s.step;
    if (step === null) break;
    s = step({ n: s.n, step: null, last: 0 });
    console.log(s.n, s.last);
  }
}
// expect: 1 2
// expect: 0 1
// case: recursive_handler_inline
type Event = {
  name: string;
  next: Event | null;
  on: ((e: Event) => string) | null;
  edit: ((e: Mut<Event>) => void) | null;
};

function show(e: Event): string {
  return `show ${e.name}`;
}
function rename(e: Mut<Event>): void {
  e.name = "new";
}

function main() {
  const e: Event = { name: "a", next: null, on: show, edit: rename };
  const { on, edit } = e;
  let other: Event = { name: "b", next: null, on: null, edit: null };
  if (edit !== null) edit(other);
  if (on !== null) console.log(on(other));
}
// expect: show new
// case: recursive_handlers_mutual
type Left = { n: i64; other: Right | null; call: OnRight | null };
type Right = { s: string; other: Left | null; call: OnLeft | null };
type OnRight = (r: Right) => string;
type OnLeft = (l: Left) => i64;

function onRight(r: Right): string {
  return r.s;
}
function onLeft(l: Left): i64 {
  return l.n;
}

function main() {
  const l: Left = { n: 1, other: null, call: onRight };
  const r: Right = { s: "r", other: null, call: onLeft };
  const f = l.call;
  const g = r.call;
  if (f !== null) console.log(f({ s: "given", other: null, call: null }));
  if (g !== null) console.log(g({ n: 7, other: null, call: null }));
}
// expect: given
// expect: 7
