// case: mut_param_chain_then_change
// error: cannot mutably lend 'o' while 'f' borrows 'o'
// A reference read through what a method on a mutable reference gives keeps that reference lent.
type F = { s: string };
class In {
  fs: F[] = [{ s: `a${1}` }];
  first(): Ref<F> { return this.fs[0]!; }
}
class Out {
  ins: In[] = [new In()];
  all(): Ref<In[]> { return this.ins; }
  clear(this: Mut<this>): void { this.ins = []; }
}
function g(o: Mut<Out>): void {
  const f = o.all()[0]!.first();
  o.clear();
  console.log(f.s);
}
function main(): void { let o = new Out(); g(o); }

// case: mut_field_chain_then_change
// error: cannot mutably lend 'this' while 'f' borrows 'this.ctx'
type F = { s: string };
class In {
  fs: F[] = [{ s: `a${1}` }];
  first(): Ref<F> { return this.fs[0]!; }
}
class Out {
  ins: In[] = [new In()];
  all(): Ref<In[]> { return this.ins; }
  clear(this: Mut<this>): void { this.ins = []; }
}
class Vw {
  ctx: Mut<Out>;
  constructor(ctx: Mut<Out>) { this.ctx = ctx; }
  wipe(this: Mut<this>): void { this.ctx.clear(); }
  run(this: Mut<this>): string {
    const f = this.ctx.all()[0]!.first();
    this.wipe();
    return f.s;
  }
}
function main(): void { let o = new Out(); let v = new Vw(o); console.log(v.run()); }

// case: mut_alias_chain_then_change
// error: cannot mutably lend 'm' while 'f' borrows 'm'
type F = { s: string };
class In {
  fs: F[] = [{ s: `a${1}` }];
  first(): Ref<F> { return this.fs[0]!; }
}
class Out {
  ins: In[] = [new In()];
  all(): Ref<In[]> { return this.ins; }
  clear(this: Mut<this>): void { this.ins = []; }
}
function main(): void {
  let o = new Out();
  const m: Mut<Out> = o;
  const f = m.all()[0]!.first();
  m.clear();
  console.log(f.s);
}

// case: mut_generic_chain_then_change
// error: cannot mutably lend 'o' while 'f' borrows 'o'
type F = { s: string };
interface Holds { all(): Ref<F[]>; clear(this: Mut<this>): void; }
class Out implements Holds {
  fs: F[] = [{ s: `a${1}` }];
  all(): Ref<F[]> { return this.fs; }
  clear(this: Mut<this>): void { this.fs = []; }
}
function g<X extends Holds>(o: Mut<X>): void {
  const f: Ref<F> = o.all()[0]!;
  o.clear();
  console.log(f.s);
}
function main(): void { let o = new Out(); g(o); }

// case: mut_chain_read_while_held
// expect: 1
// expect: 1
// expect: a1
// expect: a1
// expect: a1
// expect: 0
// A shared method's result keeps a mutable reference lent read-only: it can still be read.
type F = { s: string };
class In {
  fs: F[] = [{ s: `a${1}` }];
  first(): Ref<F> { return this.fs[0]!; }
}
class Out {
  ins: In[] = [new In()];
  all(): Ref<In[]> { return this.ins; }
  count(): i64 { return this.ins.length as i64; }
  clear(this: Mut<this>): void { this.ins = []; }
}
class Vw {
  ctx: Mut<Out>;
  constructor(ctx: Mut<Out>) { this.ctx = ctx; }
  run(this: Mut<this>): void {
    const f = this.ctx.all()[0]!.first();
    console.log(this.ctx.all()[0]!.first().s);
    console.log(f.s);
    this.ctx.clear();
  }
}
function g(o: Mut<Out>): void {
  const a = o.all();
  console.log(o.count());
  console.log(a.length);
  const f = o.all()[0]!.first();
  console.log(f.s);
  let v = new Vw(o);
  v.run();
}
function main(): void { let o = new Out(); g(o); console.log(o.count()); }
