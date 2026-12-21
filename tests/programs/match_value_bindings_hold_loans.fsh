// case: match_value_name_of_a_call_holds_its_loans
// error: cannot change 'x' while 'whole' borrows 'x.d' and is used later
// A name bound to the whole of a call's result holds the references the result does, as a `const`
// given the call would.
class R { v: i64; constructor(v: i64) { this.v = v; } }
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
type V = { r: Ref<R>; n: i64 };
function view(r: Ref<R>, n: i64): V { return { r, n }; }
function main() {
  let x = mk(3);
  match (view(x.d, 1)) { case whole => { x = mk(9); console.log(whole.r.v); } };
}
// case: match_value_name_of_a_literal_holds_its_loans
// error: cannot change 'x' while 'whole' borrows 'x.d' and is used later
class R { v: i64; constructor(v: i64) { this.v = v; } }
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
function main() {
  let x = mk(3);
  const d: Ref<R> = x.d;
  match ({ r: d, own: mk(1) }) { case whole => { x = mk(9); console.log(whole.r.v); } };
}
// case: match_guarded_name_of_a_literal_holds_its_loans
// error: cannot change 'x' while 'whole' borrows 'x.d' and is used later
// A guarded arm's name points at the subject, and still holds what the subject borrows.
class R { v: i64; constructor(v: i64) { this.v = v; } }
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
function main() {
  let x = mk(3);
  const d: Ref<R> = x.d;
  match ({ r: d, own: new R(53) }) {
    case whole if whole.own.v > 50 => { x = mk(9); console.log(whole.r.v); },
    case _ => {},
  };
}
// case: match_part_names_of_a_literal_hold_its_loans
// error: cannot change 'x' while 'r' borrows 'x.d' and is used later
class R { v: i64; constructor(v: i64) { this.v = v; } }
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
function pick(r: Ref<R>): Ref<R> { return r; }
function main() {
  let x = mk(3);
  match ({ r: pick(x.d), n: 1 }) { case { r, n } => { x = mk(9); console.log(r.v + n); } };
}
// case: match_element_names_of_an_array_literal_hold_its_loans
// error: cannot change 'x' while 'a' and 'b' borrow 'x.d' and are used later
class R { v: i64; constructor(v: i64) { this.v = v; } }
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
function main() {
  let x = mk(3);
  const d: Ref<R> = x.d;
  match ([d, d]) { case [a, b] => { x = mk(9); console.log(a.v + b.v); }, case _ => {} };
}
// case: match_value_name_moved_out_holds_its_loans
// error: cannot change 'x' while 'outs' borrows 'x.d' and is used later
class R { v: i64; constructor(v: i64) { this.v = v; } }
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
type V = { r: Ref<R>; n: i64 };
function view(r: Ref<R>, n: i64): V { return { r, n }; }
function main() {
  let x = mk(3);
  let outs: V[] = [];
  match (view(x.d, 1)) { case whole => { outs.push(whole); } };
  x = mk(9);
  console.log(outs[0]!.r.v);
}
// case: match_value_name_in_a_closure_holds_its_loans
// error: cannot change 'x' while 'f' borrows 'x.d' and is used later
class R { v: i64; constructor(v: i64) { this.v = v; } }
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
type V = { r: Ref<R>; n: i64 };
function view(r: Ref<R>, n: i64): V { return { r, n }; }
function main() {
  let x = mk(3);
  match (view(x.d, 1)) { case whole => { const f = () => whole.r.v; x = mk(9); console.log(f()); } };
}
// case: match_value_name_kept_in_array_across_yield
// error: a reference into 'x.d' is still in use at this 'yield'
// The array's buffer stays where it is when the generator moves, so the reference in it would go on
// pointing at where the generator's variable was.
class R { v: i64; constructor(v: i64) { this.v = v; } }
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
type V = { r: Ref<R>; n: i64 };
function view(r: Ref<R>, n: i64): V { return { r, n }; }
function* go(k: i64): Generator<i64> {
  const x = mk(k);
  match (view(x.d, k)) { case whole => { const ws = [whole]; yield 0; yield ws[0]!.r.v; } };
}
function main() { for (const v of go(3)) console.log(v); }
// case: match_value_name_renamed_kept_in_array_across_yield
// error: a reference into 'x.d' is still in use at this 'yield'
class R { v: i64; constructor(v: i64) { this.v = v; } }
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
type V = { r: Ref<R>; n: i64 };
function view(r: Ref<R>, n: i64): V { return { r, n }; }
function* go(k: i64): Generator<i64> {
  const x = mk(k);
  match (view(x.d, k)) { case whole => { const w = whole; const ws = [w]; yield 0; yield ws[0]!.r.v; } };
}
function main() { for (const v of go(3)) console.log(v); }
// case: match_value_name_changed_under_across_await
// error: cannot change 'x' while 'whole' borrows 'x.d' and is used later
class R { v: i64; constructor(v: i64) { this.v = v; } }
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
type V = { r: Ref<R>; n: i64 };
function view(r: Ref<R>, n: i64): V { return { r, n }; }
async function go(k: i64): Promise<void> {
  let x = mk(k);
  match (view(x.d, k)) { case whole => { await sleep(1); x = mk(9); console.log(whole.r.v); } };
}
async function main() { await go(3); }
// case: match_literal_subject_borrows_a_temporary
// error: 'r' would keep borrowing this temporary
// A reference to a temporary in a subject the match makes is refused as it is in a `const`: the
// temporary is gone before a paused arm resumes.
class R { v: i64; constructor(v: i64) { this.v = v; } }
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
function pick(r: Ref<R>): Ref<R> { return r; }
function* go(k: i64): Generator<i64> {
  match ({ r: pick(new R(k + 100)), n: k }) { case { r, n } if n >= 0 => { yield 0; yield r.v; }, case _ => {} };
}
function main() { for (const v of go(3)) console.log(v); }
// case: match_array_literal_subject_borrows_temporaries
// error: 'a' would keep borrowing this temporary
class R { v: i64; constructor(v: i64) { this.v = v; } }
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
function pick(r: Ref<R>): Ref<R> { return r; }
function* go(k: i64): Generator<i64> {
  match ([pick(new R(k + 100)), pick(new R(k + 200))]) {
    case [a, b] if a.v > 0 => { yield 0; yield a.v + b.v; },
    case _ => { yield -1; },
  };
}
function main() { for (const v of go(3)) console.log(v); }
// case: match_literal_subject_whole_borrows_a_temporary
// error: 'w' would keep borrowing this temporary
class R { v: i64; constructor(v: i64) { this.v = v; } }
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
function pick(r: Ref<R>): Ref<R> { return r; }
async function go(k: i64): Promise<void> {
  match ({ r: pick(new R(k + 100)), n: k }) { case w => { await sleep(1); console.log(w.r.v + w.n); } };
}
async function main() { await go(3); }
// case: match_guarded_name_reference_copied_to_array_across_yield
// error: a reference into 'x.d' is still in use at this 'yield'
// The kept subject's own reference moves with the generator; a copy of it in an array doesn't.
class R { v: i64; constructor(v: i64) { this.v = v; } }
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
function* go(k: i64): Generator<i64> {
  const x = mk(k);
  const d: Ref<R> = x.d;
  match ({ r: d, own: new R(k + 50) }) {
    case whole if whole.own.v > 0 => { const rr: Ref<R> = whole.r; const rs = [rr]; yield 0; yield rs[0]!.v; },
    case _ => {},
  };
}
function main() { for (const v of go(3)) console.log(v); }
// case: match_guarded_name_lent_to_a_kept_generator
// error: a reference into 'x.d' is still in use at this 'yield'
// The inner generator may keep what it reaches through the pointer, which the outer one's move
// leaves behind.
class R { v: i64; constructor(v: i64) { this.v = v; } }
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
type VO = { r: Ref<R>; own: R };
function* inner(w: Ref<VO>): Generator<i64> { const r: Ref<R> = w.r; yield w.own.v; yield r.v; }
function* go(k: i64): Generator<i64> {
  const x = mk(k);
  const d: Ref<R> = x.d;
  match ({ r: d, own: new R(k + 50) }) {
    case whole if whole.own.v > 0 => { for (const v of inner(whole)) yield v; },
    case _ => {},
  };
}
function main() { for (const v of go(3)) console.log(v); }
// case: match_value_name_copied_out_of_a_match_that_does_not_pause
// error: a reference into 'x.d' is still in use at this 'yield'
// With no match in it pausing, the generator's frame doesn't move the references it holds into
// itself, so a copy of the name holds its loans as a `const` would.
class R { v: i64; constructor(v: i64) { this.v = v; } }
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
type V = { r: Ref<R>; n: i64 };
function view(r: Ref<R>, n: i64): V { return { r, n }; }
function* go(k: i64): Generator<i64> {
  const x = mk(k);
  let keep: V = view(x.d, 0);
  match (view(x.d, k)) { case whole => { keep = whole; } };
  yield 0;
  yield keep.r.v;
}
function main() { for (const v of go(3)) console.log(v); }
// case: match_literal_name_copied_out_of_a_match_that_does_not_pause
// error: a reference into 'x.d' is still in use at this 'yield'
class R { v: i64; constructor(v: i64) { this.v = v; } }
type B = { d: R; k: i64 };
function mk(k: i64): B { return { d: new R(k), k }; }
type VO = { r: Ref<R>; own: R };
function* go(k: i64): Generator<i64> {
  const x = mk(k);
  const d: Ref<R> = x.d;
  let keep: VO = { r: d, own: new R(1) };
  match ({ r: d, own: new R(k + 50) }) { case whole => { keep = whole; } };
  yield 0;
  yield keep.r.v;
}
function main() { for (const v of go(3)) console.log(v); }
