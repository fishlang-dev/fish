// case: optional_chain_method_on_a_narrowed_field_of_this
// expect: 1
class L { v: i64[] = [1, 2]; clear(this: Mut<this>): void { this.v = [7]; } }
class H { c: L | string | null = new L(); go(this: Mut<this>): void { if (typeof this.c === "string") return; this.c?.clear(); } }
function main(): void { let h = new H(); h.go(); if (h.c instanceof L) console.log(h.c.v.length); }
// case: optional_chain_push_on_a_narrowed_field_in_a_loop
// expect: 22
type P = { j: string | string[] | null };
function go(v: Mut<P>): void { if (typeof v.j !== "string") for (let i = 0; i < 20; i++) v.j?.push("a"); }
function main(): void { let p: P = { j: ["x", "y"] }; go(p); const j = p.j; if (typeof j !== "string") console.log(j?.length); }
// case: optional_chain_method_on_a_narrowed_optional_field
// expect: 1
class L { v: i64[] = [1, 2]; clear(this: Mut<this>): void { this.v = [7]; } }
type P = { c?: L | string };
function main(): void { let p: P = { c: new L() }; if (typeof p.c !== "string") { p.c?.clear(); } if (p.c instanceof L) console.log(p.c.v.length); }
// case: optional_chain_method_on_a_field_narrowed_by_instanceof
// expect: 1
// expect: 1
class L { v: i64[] = [1, 2]; clear(this: Mut<this>): void { this.v = [7]; } }
class M { n: i64 = 0; }
class H { c: L | M | null = new L(); go(this: Mut<this>): void { if (this.c instanceof M) return; this.c?.clear(); } }
function main(): void { let h = new H(); h.go(); if (h.c instanceof L) console.log(h.c.v.length); if (h.c instanceof L) console.log(h.c.v[0] === 7 ? 1 : 0); }
// case: optional_chain_method_on_a_field_of_four_members
// expect: 3
class L { v: i64[] = [1, 2]; add(this: Mut<this>): void { this.v.push(9); } }
type O = { c: L | string | i64 | null };
function go(o: Mut<O>): void {
  if (typeof o.c === "string") return;
  if (typeof o.c === "number") return;
  for (let i = 0; i < 1; i++) o.c?.add();
}
function main(): void { let o: O = { c: new L() }; go(o); if (o.c instanceof L) console.log(o.c.v.length); }
// case: optional_chain_method_on_a_nested_narrowed_field
// expect: 4
class L { v: i64[] = [1]; add(this: Mut<this>): void { this.v.push(2); } }
type In = { c: L | string | null };
type Out = { i: In };
function go(o: Mut<Out>): void {
  for (let k = 0; k < 3; k++) {
    if (typeof o.i.c === "string") continue;
    o.i.c?.add();
  }
}
function main(): void { let o: Out = { i: { c: new L() } }; go(o); if (o.i.c instanceof L) console.log(o.i.c.v.length); }
// case: optional_chain_method_replacing_a_narrowed_field
// expect: 1
class L { v: string[] = ["a"]; reset(this: Mut<this>): void { this.v = ["b"]; } }
class H {
  c: L | string | null = new L();
  go(this: Mut<this>): void { if (typeof this.c === "string") return; this.c?.reset(); }
}
function main(): void { let h = new H(); for (let i = 0; i < 3; i++) h.go(); h.c = "s"; h.go(); h.c = null; h.go(); h.c = new L(); h.go(); if (h.c instanceof L) console.log(h.c.v.length); }
// case: optional_chain_method_on_a_narrowed_field_holding_itself
// expect: 2
class N { kids: N[] = []; tag: string = "a"; grow(this: Mut<this>): void { this.kids.push(new N()); } }
class H { c: N | string | null = new N(); go(this: Mut<this>): void { if (typeof this.c === "string") return; this.c?.grow(); } }
function main(): void { let h = new H(); h.go(); h.go(); if (h.c instanceof N) console.log(h.c.kids.length); }
// case: optional_chain_dyn_method_on_a_narrowed_field
// expect: 3
interface Bump { bump(this: Mut<this>): void; count(): i64; }
class A implements Bump { v: i64[] = [1]; bump(this: Mut<this>): void { this.v = [...this.v, 2]; } count(): i64 { return this.v.length as i64; } }
class H { d: Dyn<Bump> | string | null = new A(); go(this: Mut<this>): void { if (typeof this.d === "string") return; this.d?.bump(); } }
function main(): void { let h = new H(); h.go(); h.go(); const d = h.d; if (typeof d !== "string") console.log(d?.count() ?? 0); }
