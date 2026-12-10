// An error with several notes renders each under it, in order, with its own line and caret: a
// borrow conflict names the conflicting use, where the loan was made and the later use keeping it live.
// case: notes_change_while_borrowed
// error: notes_change_while_borrowed.fsh:9:3: error[E0203]: cannot change 'b' while 'r' borrows 'b' and is used later
// error: notes_change_while_borrowed.fsh:8:21: note: 'b' is lent here, so it can't change or move until the borrow's last use
// error: notes_change_while_borrowed.fsh:10:
// error: note: 'r' is still used here, so the borrow of 'b' is live until then
class P { n: i64; constructor(n: i64) { this.n = n; } }
function main() {
  let b = new P(2);
  const r: Ref<P> = b;
  b = new P(3);
  console.log(r.n);
}
// case: notes_move_while_borrowed
// error: notes_move_while_borrowed.fsh:9:13: error[E0203]: cannot move 'b' while 'r' borrows 'b' and is used later
// error: notes_move_while_borrowed.fsh:8:21: note: 'b' is lent here, so it can't change or move until the borrow's last use
// error: notes_move_while_borrowed.fsh:11:
// error: note: 'r' is still used here, so the borrow of 'b' is live until then
class P { n: i64; constructor(n: i64) { this.n = n; } }
function main() {
  let b = new P(2);
  const r: Ref<P> = b;
  const c = b;
  console.log(c.n);
  console.log(r.n);
}
