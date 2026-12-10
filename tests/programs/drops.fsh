// case: drop_conditional_move
function take(s: string): i64 {
  return s.length as i64;
}

function main() {
  for (let i = 0; i < 4; i++) {
    const s = `value ${i}`;
    if (i % 2 === 0) console.log(take(s));
    else console.log(s);
  }
}
// expect: 7
// expect: value 1
// expect: 7
// expect: value 3
// case: drop_early_return
function find(xs: Ref<string[]>, want: string): i64 {
  const copy = xs.clone();
  let n = 0;
  for (const item of copy) {
    if (item === want) return n;
    if (item === "skip") continue;
    n++;
  }
  return -1;
}

function main() {
  const xs = ["a" + "", "skip", "b" + "", "c" + ""];
  console.log(find(xs, "b"), find(xs, "z"), xs.length);
}
// expect: 1 -1 4
// case: drop_rc_clones
function main() {
  const root = new Rc({ name: "root" + "" });
  let held: Rc<{ name: string }>[] = [];
  for (let i = 0; i < 5; i++) held.push(root.clone());
  held.pop();
  const last = held.pop()!;
  console.log(held.length, last.name, root.name);
}
// expect: 3 root root
// case: drop_closure_capture
function maker(prefix: string): (n: i64) => string {
  return move (n: i64) => `${prefix}${n}`;
}

function main() {
  const f = maker("item-" + "");
  let out: string[] = [];
  for (let i = 0; i < 3; i++) out.push(f(i));
  console.log(out.join(" "));
}
// expect: item-0 item-1 item-2
