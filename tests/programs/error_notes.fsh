// An error with several notes renders each under it, in order, with its own line and caret: a
// borrow conflict names the conflicting use, where the loan was made and the later use keeping it live.
// Each `// note:` names the line its note points at.
// case: notes_change_while_borrowed
// error: notes_change_while_borrowed.fsh:8:3: error[E0203]: cannot change 'b' while 'r' borrows 'b' and is used later
// note: 7: 'b' is lent here, so it can't change or move until the borrow's last use
// note: 9: 'r' is still used here, so the borrow of 'b' is live until then
class P { n: i64; constructor(n: i64) { this.n = n; } }
function main() {
  let b = new P(2);
  const r: Ref<P> = b;
  b = new P(3);
  console.log(r.n);
}
// case: notes_move_while_borrowed
// error: notes_move_while_borrowed.fsh:8:13: error[E0203]: cannot move 'b' while 'r' borrows 'b' and is used later
// note: 7: 'b' is lent here, so it can't change or move until the borrow's last use
// note: 10: 'r' is still used here, so the borrow of 'b' is live until then
class P { n: i64; constructor(n: i64) { this.n = n; } }
function main() {
  let b = new P(2);
  const r: Ref<P> = b;
  const c = b;
  console.log(c.n);
  console.log(r.n);
}
// case: notes_borrow_into_next_iteration
// error: notes_borrow_into_next_iteration.fsh:10:5: error[E0203]: cannot change 'b' while 'r' borrows 'b' and is used later
// note: 12: 'b' is lent here on an earlier pass through this loop, so it can't change or move until the borrow's last use
// note: 9: this 'for...of' loop comes round again while 'b' is still lent, so the borrow lasts into its next iteration
class P { n: i64; constructor(n: i64) { this.n = n; } }
function main() {
  let a = new P(0);
  let b = new P(1);
  let r: Ref<P> = a;
  for (const i of [1, 2, 3]) {
    b = new P(i);
    console.log(r.n);
    r = b;
  }
}
