// case: awaited_spread_of_temporary
// A future outlives the statement's temporaries, however the call it came from was given one.
type F = { s: string };
class B {
  fs: F[] = [{ s: `a${1}` }, { s: `b${2}` }];
  first(): Ref<F> {
    return this.fs[0]!;
  }
  refs(): Ref<F>[] {
    return [this.fs[0]!, this.fs[1]!];
  }
  all(): Ref<F[]> {
    return this.fs;
  }
  maybe(): Ref<F> | undefined {
    return this.fs.length > 0 ? this.fs[0]! : undefined;
  }
}
async function many(fs: Ref<F>[]): Promise<string> {
  await sleep(1);
  return fs[0]!.s;
}
async function main(): Promise<void> {
  console.log(await many([...new B().refs()]));
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_spread_of_mapped_temporary
type F = { s: string };
class B {
  fs: F[] = [{ s: `a${1}` }, { s: `b${2}` }];
  first(): Ref<F> {
    return this.fs[0]!;
  }
  refs(): Ref<F>[] {
    return [this.fs[0]!, this.fs[1]!];
  }
  all(): Ref<F[]> {
    return this.fs;
  }
  maybe(): Ref<F> | undefined {
    return this.fs.length > 0 ? this.fs[0]! : undefined;
  }
}
async function many(fs: Ref<F>[]): Promise<string> {
  await sleep(1);
  return fs[0]!.s;
}
async function main(): Promise<void> {
  console.log(await many([...new B().fs.map((x) => x)]));
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_choice_of_futures
type F = { s: string };
class B {
  fs: F[] = [{ s: `a${1}` }, { s: `b${2}` }];
  first(): Ref<F> {
    return this.fs[0]!;
  }
  refs(): Ref<F>[] {
    return [this.fs[0]!, this.fs[1]!];
  }
  all(): Ref<F[]> {
    return this.fs;
  }
  maybe(): Ref<F> | undefined {
    return this.fs.length > 0 ? this.fs[0]! : undefined;
  }
}
async function work(f: Ref<F>): Promise<string> {
  await sleep(1);
  return f.s;
}
async function main(): Promise<void> {
  const b = new B();
  const c = b.fs.length > 1;
  console.log(await (c ? work(new B().first()) : work(b.first())));
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_choice_of_futures_in_a_combinator
type F = { s: string };
class B {
  fs: F[] = [{ s: `a${1}` }, { s: `b${2}` }];
  first(): Ref<F> {
    return this.fs[0]!;
  }
  refs(): Ref<F>[] {
    return [this.fs[0]!, this.fs[1]!];
  }
  all(): Ref<F[]> {
    return this.fs;
  }
  maybe(): Ref<F> | undefined {
    return this.fs.length > 0 ? this.fs[0]! : undefined;
  }
}
async function work(f: Ref<F>): Promise<string> {
  await sleep(1);
  return f.s;
}
async function main(): Promise<void> {
  const b = new B();
  const c = b.fs.length > 1;
  console.log(await Promise.all([c ? work(new B().first()) : work(b.first())]));
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_element_of_literal
type F = { s: string };
class B {
  fs: F[] = [{ s: `a${1}` }, { s: `b${2}` }];
  first(): Ref<F> {
    return this.fs[0]!;
  }
  refs(): Ref<F>[] {
    return [this.fs[0]!, this.fs[1]!];
  }
  all(): Ref<F[]> {
    return this.fs;
  }
  maybe(): Ref<F> | undefined {
    return this.fs.length > 0 ? this.fs[0]! : undefined;
  }
}
async function work(f: Ref<F>): Promise<string> {
  await sleep(1);
  return f.s;
}
async function main(): Promise<void> {
  console.log(await work([new B().first()][0]!));
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_element_of_literal_in_a_combinator
type F = { s: string };
class B {
  fs: F[] = [{ s: `a${1}` }, { s: `b${2}` }];
  first(): Ref<F> {
    return this.fs[0]!;
  }
  refs(): Ref<F>[] {
    return [this.fs[0]!, this.fs[1]!];
  }
  all(): Ref<F[]> {
    return this.fs;
  }
  maybe(): Ref<F> | undefined {
    return this.fs.length > 0 ? this.fs[0]! : undefined;
  }
}
async function work(f: Ref<F>): Promise<string> {
  await sleep(1);
  return f.s;
}
async function main(): Promise<void> {
  console.log(await Promise.all([work([new B().first()][0]!)]));
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_field_of_literal
type F = { s: string };
class B {
  fs: F[] = [{ s: `a${1}` }, { s: `b${2}` }];
  first(): Ref<F> {
    return this.fs[0]!;
  }
  refs(): Ref<F>[] {
    return [this.fs[0]!, this.fs[1]!];
  }
  all(): Ref<F[]> {
    return this.fs;
  }
  maybe(): Ref<F> | undefined {
    return this.fs.length > 0 ? this.fs[0]! : undefined;
  }
}
async function work(f: Ref<F>): Promise<string> {
  await sleep(1);
  return f.s;
}
async function main(): Promise<void> {
  console.log(await work({ f: new B().first() }.f));
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_nested_field_of_literal
type F = { s: string };
class B {
  fs: F[] = [{ s: `a${1}` }, { s: `b${2}` }];
  first(): Ref<F> {
    return this.fs[0]!;
  }
  refs(): Ref<F>[] {
    return [this.fs[0]!, this.fs[1]!];
  }
  all(): Ref<F[]> {
    return this.fs;
  }
  maybe(): Ref<F> | undefined {
    return this.fs.length > 0 ? this.fs[0]! : undefined;
  }
}
async function work(f: Ref<F>): Promise<string> {
  await sleep(1);
  return f.s;
}
async function main(): Promise<void> {
  console.log(await work({ h: { f: new B().first() } }.h.f));
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_option_field_of_literal
type F = { s: string };
class B {
  fs: F[] = [{ s: `a${1}` }, { s: `b${2}` }];
  first(): Ref<F> {
    return this.fs[0]!;
  }
  refs(): Ref<F>[] {
    return [this.fs[0]!, this.fs[1]!];
  }
  all(): Ref<F[]> {
    return this.fs;
  }
  maybe(): Ref<F> | undefined {
    return this.fs.length > 0 ? this.fs[0]! : undefined;
  }
}
async function workO(f: Ref<F> | undefined): Promise<string> {
  await sleep(1);
  return f === undefined ? "none" : f.s;
}
async function main(): Promise<void> {
  console.log(await workO({ v: new B().maybe() }.v));
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_option_field_unwrapped
type F = { s: string };
class B {
  fs: F[] = [{ s: `a${1}` }, { s: `b${2}` }];
  first(): Ref<F> {
    return this.fs[0]!;
  }
  refs(): Ref<F>[] {
    return [this.fs[0]!, this.fs[1]!];
  }
  all(): Ref<F[]> {
    return this.fs;
  }
  maybe(): Ref<F> | undefined {
    return this.fs.length > 0 ? this.fs[0]! : undefined;
  }
}
async function work(f: Ref<F>): Promise<string> {
  await sleep(1);
  return f.s;
}
async function main(): Promise<void> {
  console.log(await work({ v: new B().maybe() }.v!));
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_literal_through_satisfies
type F = { s: string };
type H = { f: Ref<F> };
class B {
  fs: F[] = [{ s: `a${1}` }, { s: `b${2}` }];
  first(): Ref<F> {
    return this.fs[0]!;
  }
  refs(): Ref<F>[] {
    return [this.fs[0]!, this.fs[1]!];
  }
  all(): Ref<F[]> {
    return this.fs;
  }
  maybe(): Ref<F> | undefined {
    return this.fs.length > 0 ? this.fs[0]! : undefined;
  }
}
async function workH(h: H): Promise<string> {
  await sleep(1);
  return h.f.s;
}
async function main(): Promise<void> {
  console.log(await workH({ f: new B().first() } satisfies H));
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_literal_through_as
type F = { s: string };
type H = { f: Ref<F> };
class B {
  fs: F[] = [{ s: `a${1}` }, { s: `b${2}` }];
  first(): Ref<F> {
    return this.fs[0]!;
  }
  refs(): Ref<F>[] {
    return [this.fs[0]!, this.fs[1]!];
  }
  all(): Ref<F[]> {
    return this.fs;
  }
  maybe(): Ref<F> | undefined {
    return this.fs.length > 0 ? this.fs[0]! : undefined;
  }
}
async function workH(h: H): Promise<string> {
  await sleep(1);
  return h.f.s;
}
async function main(): Promise<void> {
  console.log(await workH({ f: new B().first() } as H));
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_future_through_satisfies
type F = { s: string };
class B {
  fs: F[] = [{ s: `a${1}` }, { s: `b${2}` }];
  first(): Ref<F> {
    return this.fs[0]!;
  }
  refs(): Ref<F>[] {
    return [this.fs[0]!, this.fs[1]!];
  }
  all(): Ref<F[]> {
    return this.fs;
  }
  maybe(): Ref<F> | undefined {
    return this.fs.length > 0 ? this.fs[0]! : undefined;
  }
}
async function work(f: Ref<F>): Promise<string> {
  await sleep(1);
  return f.s;
}
async function main(): Promise<void> {
  console.log(await (work(new B().first()) satisfies Promise<string>));
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_future_field_of_literal
type F = { s: string };
class B {
  fs: F[] = [{ s: `a${1}` }, { s: `b${2}` }];
  first(): Ref<F> {
    return this.fs[0]!;
  }
  refs(): Ref<F>[] {
    return [this.fs[0]!, this.fs[1]!];
  }
  all(): Ref<F[]> {
    return this.fs;
  }
  maybe(): Ref<F> | undefined {
    return this.fs.length > 0 ? this.fs[0]! : undefined;
  }
}
async function work(f: Ref<F>): Promise<string> {
  await sleep(1);
  return f.s;
}
async function main(): Promise<void> {
  console.log(await { p: work(new B().first()) }.p);
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_array_method_on_temporary
type F = { s: string };
class B {
  fs: F[] = [{ s: `a${1}` }, { s: `b${2}` }];
  first(): Ref<F> {
    return this.fs[0]!;
  }
  refs(): Ref<F>[] {
    return [this.fs[0]!, this.fs[1]!];
  }
  all(): Ref<F[]> {
    return this.fs;
  }
  maybe(): Ref<F> | undefined {
    return this.fs.length > 0 ? this.fs[0]! : undefined;
  }
}
async function many(fs: Ref<F>[]): Promise<string> {
  await sleep(1);
  return fs[0]!.s;
}
async function main(): Promise<void> {
  console.log(await many(new B().refs().slice(0, 1)));
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_array_method_given_temporary
type F = { s: string };
class B {
  fs: F[] = [{ s: `a${1}` }, { s: `b${2}` }];
  first(): Ref<F> {
    return this.fs[0]!;
  }
  refs(): Ref<F>[] {
    return [this.fs[0]!, this.fs[1]!];
  }
  all(): Ref<F[]> {
    return this.fs;
  }
  maybe(): Ref<F> | undefined {
    return this.fs.length > 0 ? this.fs[0]! : undefined;
  }
}
async function many(fs: Ref<F>[]): Promise<string> {
  await sleep(1);
  return fs[0]!.s;
}
async function main(): Promise<void> {
  const b = new B();
  console.log(await many(b.refs().with(0, new B().first())));
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_callback_over_temporary
type F = { s: string };
class B {
  fs: F[] = [{ s: `a${1}` }, { s: `b${2}` }];
  first(): Ref<F> {
    return this.fs[0]!;
  }
  refs(): Ref<F>[] {
    return [this.fs[0]!, this.fs[1]!];
  }
  all(): Ref<F[]> {
    return this.fs;
  }
  maybe(): Ref<F> | undefined {
    return this.fs.length > 0 ? this.fs[0]! : undefined;
  }
}
async function many(fs: Ref<F>[]): Promise<string> {
  await sleep(1);
  return fs[0]!.s;
}
async function main(): Promise<void> {
  console.log(await many(new B().fs.map((x) => x)));
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_kept_by_places
type F = { s: string };
type H = { f: Ref<F> };
class B {
  fs: F[] = [{ s: `a${1}` }, { s: `b${2}` }];
  first(): Ref<F> {
    return this.fs[0]!;
  }
  refs(): Ref<F>[] {
    return [this.fs[0]!, this.fs[1]!];
  }
  all(): Ref<F[]> {
    return this.fs;
  }
  maybe(): Ref<F> | undefined {
    return this.fs.length > 0 ? this.fs[0]! : undefined;
  }
}
async function work(f: Ref<F>): Promise<string> {
  await sleep(1);
  return f.s;
}
async function workH(h: H): Promise<string> {
  await sleep(1);
  return h.f.s;
}
async function workO(f: Ref<F> | undefined): Promise<string> {
  await sleep(1);
  return f === undefined ? "none" : f.s;
}
async function many(fs: Ref<F>[]): Promise<string> {
  await sleep(1);
  return fs[0]!.s;
}
async function main(): Promise<void> {
  const b = new B();
  const c = b.fs.length > 1;
  console.log(
    await many([...b.refs()]),
    await many([...[b.first()], ...b.refs().slice(1)]),
  );
  console.log(await (c ? work(b.first()) : work(b.fs[1]!)));
  console.log(
    await work([b.first()][0]!),
    await work({ h: { f: b.first() } }.h.f),
  );
  console.log(await workO({ v: b.maybe() }.v), await work({ v: b.maybe() }.v!));
  console.log(
    await workH({ f: b.first() } satisfies H),
    await { p: work(b.first()) }.p,
  );
  console.log(
    await many(b.fs.map((x) => x)),
    await many(b.all().map((x) => x)),
  );
  console.log(await many(b.refs().with(0, b.fs[1]!)));
}
// expect: a1 a1
// expect: a1
// expect: a1 a1
// expect: a1 a1
// expect: a1 a1
// expect: a1 a1
// expect: b2
// case: awaited_kept_by_an_earlier_await
type F = { s: string };
class B {
  fs: F[] = [{ s: `a${1}` }, { s: `b${2}` }];
  first(): Ref<F> {
    return this.fs[0]!;
  }
  refs(): Ref<F>[] {
    return [this.fs[0]!, this.fs[1]!];
  }
  all(): Ref<F[]> {
    return this.fs;
  }
  maybe(): Ref<F> | undefined {
    return this.fs.length > 0 ? this.fs[0]! : undefined;
  }
}
async function work(f: Ref<F>): Promise<string> {
  await sleep(1);
  return f.s;
}
async function many(fs: Ref<F>[]): Promise<string> {
  await sleep(1);
  return fs[0]!.s;
}
async function mk(): Promise<B> {
  await sleep(1);
  return new B();
}
async function main(): Promise<void> {
  console.log(await many([...(await mk()).refs()]));
  console.log(
    await work([(await mk()).first()][0]!),
    await work({ f: (await mk()).first() }.f),
  );
  console.log(await many((await mk()).fs.map((x) => x)));
  console.log(await (work((await mk()).first()) satisfies Promise<string>));
}
// expect: a1
// expect: a1 a1
// expect: a1
// expect: a1
// case: awaited_owned_values_of_temporaries
type F = { s: string };
class B {
  fs: F[] = [{ s: `a${1}` }, { s: `b${2}` }];
  first(): Ref<F> {
    return this.fs[0]!;
  }
  refs(): Ref<F>[] {
    return [this.fs[0]!, this.fs[1]!];
  }
  all(): Ref<F[]> {
    return this.fs;
  }
  maybe(): Ref<F> | undefined {
    return this.fs.length > 0 ? this.fs[0]! : undefined;
  }
}
async function str(s: string): Promise<string> {
  await sleep(1);
  return s;
}
async function strs(xs: string[]): Promise<string> {
  await sleep(1);
  return xs[0]!;
}
async function main(): Promise<void> {
  const b = new B();
  const c = b.fs.length > 1;
  console.log(
    await str([new B().first().s][0]!),
    await str({ s: new B().first().s }.s),
  );
  console.log(await strs([...new B().fs.map((x) => x.s)]));
  console.log(await (c ? str(new B().first().s) : str("no")));
}
// expect: a1 a1
// expect: a1
// expect: a1
// case: awaited_concat_of_a_made_element
class Emp {
  id: string;
  name: string;
  boss: string;
  constructor(id: string, boss: string) {
    this.id = `${id}`;
    this.name = `name-${id}`;
    this.boss = `${boss}`;
  }
}
class Org {
  emps: Emp[] = [new Emp("a", "b"), new Emp("b", "b")];
  boss(): Ref<Emp> {
    return this.emps[1]!;
  }
  get(id: Ref<string>): Ref<Emp> {
    return this.emps[0]!.id === id ? this.emps[0]! : this.emps[1]!;
  }
}
async function mail(xs: Ref<Emp>[]): Promise<string> {
  await sleep(1);
  return xs.map((x) => x.name).join(",");
}
async function run(o: Ref<Org>): Promise<void> {
  console.log(await mail([o.boss()].concat(new Emp("t", "b"))));
}
async function main(): Promise<void> {
  const o = new Org();
  await run(o);
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_concat_of_a_made_element_read_back
class Emp {
  id: string;
  name: string;
  boss: string;
  constructor(id: string, boss: string) {
    this.id = `${id}`;
    this.name = `name-${id}`;
    this.boss = `${boss}`;
  }
}
class Org {
  emps: Emp[] = [new Emp("a", "b"), new Emp("b", "b")];
  boss(): Ref<Emp> {
    return this.emps[1]!;
  }
  get(id: Ref<string>): Ref<Emp> {
    return this.emps[0]!.id === id ? this.emps[0]! : this.emps[1]!;
  }
}
async function one(x: Ref<Emp>): Promise<string> {
  await sleep(1);
  return x.name;
}
async function run(o: Ref<Org>): Promise<void> {
  console.log(
    await one([o.boss()].concat(o.boss(), new Emp("t", "b")).at(-1)!),
  );
}
async function main(): Promise<void> {
  const o = new Org();
  await run(o);
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_concat_of_a_made_element_in_a_combinator
class Emp {
  id: string;
  name: string;
  boss: string;
  constructor(id: string, boss: string) {
    this.id = `${id}`;
    this.name = `name-${id}`;
    this.boss = `${boss}`;
  }
}
class Org {
  emps: Emp[] = [new Emp("a", "b"), new Emp("b", "b")];
  boss(): Ref<Emp> {
    return this.emps[1]!;
  }
  get(id: Ref<string>): Ref<Emp> {
    return this.emps[0]!.id === id ? this.emps[0]! : this.emps[1]!;
  }
}
async function mail(xs: Ref<Emp>[]): Promise<string> {
  await sleep(1);
  return xs.map((x) => x.name).join(",");
}
async function run(o: Ref<Org>): Promise<void> {
  console.log(
    await Promise.all([mail([...[o.boss()].concat(new Emp("t", "b"))])]),
  );
}
async function main(): Promise<void> {
  const o = new Org();
  await run(o);
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_callback_giving_its_element_or_another
class Emp {
  id: string;
  name: string;
  boss: string;
  constructor(id: string, boss: string) {
    this.id = `${id}`;
    this.name = `name-${id}`;
    this.boss = `${boss}`;
  }
}
class Org {
  emps: Emp[] = [new Emp("a", "b"), new Emp("b", "b")];
  boss(): Ref<Emp> {
    return this.emps[1]!;
  }
  get(id: Ref<string>): Ref<Emp> {
    return this.emps[0]!.id === id ? this.emps[0]! : this.emps[1]!;
  }
}
async function mail(xs: Ref<Emp>[]): Promise<string> {
  await sleep(1);
  return xs.map((x) => x.name).join(",");
}
async function run(o: Ref<Org>): Promise<void> {
  console.log(
    await mail(
      o.emps
        .filter((x) => x.id !== "z")
        .map((x) => (x.id === "a" ? x : o.boss())),
    ),
  );
}
async function main(): Promise<void> {
  const o = new Org();
  await run(o);
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_callback_giving_its_element_through_a_call
class Emp {
  id: string;
  name: string;
  boss: string;
  constructor(id: string, boss: string) {
    this.id = `${id}`;
    this.name = `name-${id}`;
    this.boss = `${boss}`;
  }
}
class Org {
  emps: Emp[] = [new Emp("a", "b"), new Emp("b", "b")];
  boss(): Ref<Emp> {
    return this.emps[1]!;
  }
  get(id: Ref<string>): Ref<Emp> {
    return this.emps[0]!.id === id ? this.emps[0]! : this.emps[1]!;
  }
}
function pick<A extends Lifetime>(a: Ref<Emp, A>, b: Ref<Emp, A>): Ref<Emp, A> {
  return a.id.length > 0 ? a : b;
}
async function mail(xs: Ref<Emp>[]): Promise<string> {
  await sleep(1);
  return xs.map((x) => x.name).join(",");
}
async function run(o: Ref<Org>): Promise<void> {
  console.log(
    await mail(
      o.emps
        .filter((x) => x.id !== "z")
        .map((x): Ref<Emp> => pick(x, o.boss())),
    ),
  );
}
async function main(): Promise<void> {
  const o = new Org();
  await run(o);
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_callback_giving_a_part_of_its_element
class Emp {
  id: string;
  name: string;
  boss: string;
  constructor(id: string, boss: string) {
    this.id = `${id}`;
    this.name = `name-${id}`;
    this.boss = `${boss}`;
  }
}
class Org {
  emps: Emp[] = [new Emp("a", "b"), new Emp("b", "b")];
  boss(): Ref<Emp> {
    return this.emps[1]!;
  }
  get(id: Ref<string>): Ref<Emp> {
    return this.emps[0]!.id === id ? this.emps[0]! : this.emps[1]!;
  }
}
async function strs(xs: Ref<string>[]): Promise<string> {
  await sleep(1);
  return xs.map((x) => `${x}`).join(",");
}
async function run(o: Ref<Org>): Promise<void> {
  console.log(
    await strs(
      o.emps.filter((x) => x.id !== "z").map((x): Ref<string> => x.boss),
    ),
  );
}
async function main(): Promise<void> {
  const o = new Org();
  await run(o);
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_callback_giving_its_element_in_a_literal
class Emp {
  id: string;
  name: string;
  boss: string;
  constructor(id: string, boss: string) {
    this.id = `${id}`;
    this.name = `name-${id}`;
    this.boss = `${boss}`;
  }
}
class Org {
  emps: Emp[] = [new Emp("a", "b"), new Emp("b", "b")];
  boss(): Ref<Emp> {
    return this.emps[1]!;
  }
  get(id: Ref<string>): Ref<Emp> {
    return this.emps[0]!.id === id ? this.emps[0]! : this.emps[1]!;
  }
}
async function one(x: Ref<Emp>): Promise<string> {
  await sleep(1);
  return x.name;
}
async function run(o: Ref<Org>): Promise<void> {
  console.log(
    await one(o.emps.filter((x) => x.id !== "z").map((x) => ({ e: x }))[0]!.e),
  );
}
async function main(): Promise<void> {
  const o = new Org();
  await run(o);
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_callback_giving_its_element_from_a_nested_one
class Emp {
  id: string;
  name: string;
  boss: string;
  constructor(id: string, boss: string) {
    this.id = `${id}`;
    this.name = `name-${id}`;
    this.boss = `${boss}`;
  }
}
class Org {
  emps: Emp[] = [new Emp("a", "b"), new Emp("b", "b")];
  boss(): Ref<Emp> {
    return this.emps[1]!;
  }
  get(id: Ref<string>): Ref<Emp> {
    return this.emps[0]!.id === id ? this.emps[0]! : this.emps[1]!;
  }
}
async function one(x: Ref<Emp>): Promise<string> {
  await sleep(1);
  return x.name;
}
async function run(o: Ref<Org>): Promise<void> {
  console.log(
    await one(
      o.emps
        .filter((x) => x.id !== "z")
        .map((x) => o.emps.reduce((a, y) => a, x))[0]!,
    ),
  );
}
async function main(): Promise<void> {
  const o = new Org();
  await run(o);
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_callback_giving_its_element_from_a_block
class Emp {
  id: string;
  name: string;
  boss: string;
  constructor(id: string, boss: string) {
    this.id = `${id}`;
    this.name = `name-${id}`;
    this.boss = `${boss}`;
  }
}
class Org {
  emps: Emp[] = [new Emp("a", "b"), new Emp("b", "b")];
  boss(): Ref<Emp> {
    return this.emps[1]!;
  }
  get(id: Ref<string>): Ref<Emp> {
    return this.emps[0]!.id === id ? this.emps[0]! : this.emps[1]!;
  }
}
async function mail(xs: Ref<Emp>[]): Promise<string> {
  await sleep(1);
  return xs.map((x) => x.name).join(",");
}
async function run(o: Ref<Org>): Promise<void> {
  console.log(
    await mail(
      o.emps
        .filter((x) => x.id !== "z")
        .map((x) => {
          const y = x;
          return y;
        }),
    ),
  );
}
async function main(): Promise<void> {
  const o = new Org();
  await run(o);
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_reduce_giving_an_element
class Emp {
  id: string;
  name: string;
  boss: string;
  constructor(id: string, boss: string) {
    this.id = `${id}`;
    this.name = `name-${id}`;
    this.boss = `${boss}`;
  }
}
class Org {
  emps: Emp[] = [new Emp("a", "b"), new Emp("b", "b")];
  boss(): Ref<Emp> {
    return this.emps[1]!;
  }
  get(id: Ref<string>): Ref<Emp> {
    return this.emps[0]!.id === id ? this.emps[0]! : this.emps[1]!;
  }
}
async function one(x: Ref<Emp>): Promise<string> {
  await sleep(1);
  return x.name;
}
async function run(o: Ref<Org>): Promise<void> {
  console.log(
    await one(
      o.emps
        .filter((x) => x.id !== "z")
        .reduce((a, x) => (x.id === "a" ? x : a), o.boss()),
    ),
  );
}
async function main(): Promise<void> {
  const o = new Org();
  await run(o);
}
// error: the awaited Promise would keep borrowing this temporary
// case: awaited_callback_giving_what_outlives_it
// The array is gone before the future is done, but nothing given refers into it.
class Emp {
  id: string;
  name: string;
  boss: string;
  constructor(id: string, boss: string) {
    this.id = `${id}`;
    this.name = `name-${id}`;
    this.boss = `${boss}`;
  }
}
class Org {
  emps: Emp[] = [new Emp("a", "b"), new Emp("b", "b")];
  boss(): Ref<Emp> {
    return this.emps[1]!;
  }
  get(id: Ref<string>): Ref<Emp> {
    return this.emps[0]!.id === id ? this.emps[0]! : this.emps[1]!;
  }
}
async function mail(xs: Ref<Emp>[]): Promise<string> {
  await sleep(1);
  return xs.map((x) => x.name).join(",");
}
async function one(x: Ref<Emp>): Promise<string> {
  await sleep(1);
  return x.name;
}
async function run(o: Ref<Org>): Promise<void> {
  console.log(
    await mail(o.emps.filter((x) => x.id !== "z").map((x) => o.boss())),
  );
  console.log(
    await mail(o.emps.filter((x) => x.id !== "z").map((x) => o.get(x.boss))),
  );
  console.log(
    await mail(
      o.emps
        .filter((x) => x.id !== "z")
        .map((x) => (x.id.startsWith("a") ? o.boss() : o.get("a"))),
    ),
  );
  console.log(
    await mail(
      o.emps
        .filter((x) => x.id !== "z")
        .map((x): Ref<Emp> => o.emps[x.boss === "b" ? 1 : 0]!),
    ),
  );
  console.log(
    await one(
      o.emps
        .filter((x) => x.id !== "z")
        .reduce((a, x) => (x.id === "b" ? o.get(x.boss) : a), o.boss()),
    ),
  );
}
async function main(): Promise<void> {
  const o = new Org();
  await run(o);
}
// expect: name-b,name-b
// expect: name-b,name-b
// expect: name-b,name-a
// expect: name-b,name-b
// expect: name-b
// case: awaited_concat_of_what_outlives_it
class Emp {
  id: string;
  name: string;
  boss: string;
  constructor(id: string, boss: string) {
    this.id = `${id}`;
    this.name = `name-${id}`;
    this.boss = `${boss}`;
  }
}
class Org {
  emps: Emp[] = [new Emp("a", "b"), new Emp("b", "b")];
  boss(): Ref<Emp> {
    return this.emps[1]!;
  }
  get(id: Ref<string>): Ref<Emp> {
    return this.emps[0]!.id === id ? this.emps[0]! : this.emps[1]!;
  }
}
async function mail(xs: Ref<Emp>[]): Promise<string> {
  await sleep(1);
  return xs.map((x) => x.name).join(",");
}
async function run(o: Ref<Org>): Promise<void> {
  console.log(await mail([o.boss()].concat(o.boss())));
  console.log(
    await mail(
      [o.boss()].concat(
        [o.boss()],
        o.emps.map((x) => x),
      ),
    ),
  );
}
async function main(): Promise<void> {
  const o = new Org();
  await run(o);
}
// expect: name-b,name-b
// expect: name-b,name-b,name-a,name-b
