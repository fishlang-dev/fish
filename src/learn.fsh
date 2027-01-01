// `fishc learn`: exercises that fail to compile until the problem in them is fixed, each with
// the error it starts with, a hint, and a solution the unit tests check it against.

// An exercise: the file it is written to, what it teaches, the error code it fails with as given,
// a hint, its code as given, and a version that compiles.
export type Exercise = {
  file: string;
  title: string;
  why: string;
  error: string;
  hint: string;
  code: string;
  solved: string;
};

// The folder `fishc learn` writes the exercises to, in the directory it runs in.
export const FOLDER = "fish-learn";

export const EXERCISES: Exercise[] = [
  {
    file: "01_moves.fsh",
    title: "moves",
    why: "Passing an owned array to a function moves it there: `total` owns it now, and `scores` can't be used after the call.",
    error: "E0201",
    hint: "Have `total` borrow the array instead: take `xs: Ref<i64[]>`, and the caller keeps `scores`.",
    code: "export function total(xs: i64[]): i64 {\n  let t = 0;\n  for (const x of xs) t += x;\n  return t;\n}\n\nfunction main() {\n  const scores = [3, 4, 5];\n  console.log(total(scores));\n  console.log(scores.length);\n}\n",
    solved:
      "export function total(xs: Ref<i64[]>): i64 {\n  let t = 0;\n  for (const x of xs) t += x;\n  return t;\n}\n\nfunction main() {\n  const scores = [3, 4, 5];\n  console.log(total(scores));\n  console.log(scores.length);\n}\n",
  },
  {
    file: "02_clones.fsh",
    title: "clones",
    why: "`let kept = names` moves the array to `kept`, so `names` no longer holds one.",
    error: "E0201",
    hint: "Give `kept` a copy of its own with `names.clone()`; the two then change apart.",
    code: 'function main() {\n  let names = ["ana", "bo"];\n  let kept = names;\n  names.push("cy");\n  console.log(kept.length, names.length);\n}\n',
    solved:
      'function main() {\n  let names = ["ana", "bo"];\n  let kept = names.clone();\n  names.push("cy");\n  console.log(kept.length, names.length);\n}\n',
  },
  {
    file: "03_mutable_borrows.fsh",
    title: "mutable borrows",
    why: "A `Ref<T>` only reads. A function that changes what it borrows says so in its parameter's type.",
    error: "E0206",
    hint: "Take `list: Mut<string[]>`, a borrow that may change the array.",
    code: 'function addGuest(list: Ref<string[]>, name: string) {\n  list.push(name);\n}\n\nfunction main() {\n  let guests = ["ana"];\n  addGuest(guests, "bo");\n  console.log(guests.join(", "));\n}\n',
    solved:
      'function addGuest(list: Mut<string[]>, name: string) {\n  list.push(name);\n}\n\nfunction main() {\n  let guests = ["ana"];\n  addGuest(guests, "bo");\n  console.log(guests.join(", "));\n}\n',
  },
  {
    file: "04_borrows_in_loops.fsh",
    title: "borrows in loops",
    why: "A `for...of` loop borrows the array it reads, so nothing may change the array inside the loop.",
    error: "E0203",
    hint: "Loop over a copy: `for (const x of xs.clone())`.",
    code: "function main() {\n  let xs = [1, 2, 3];\n  for (const x of xs) {\n    if (x % 2 === 1) xs.push(x * 10);\n  }\n  console.log(xs.length);\n}\n",
    solved:
      "function main() {\n  let xs = [1, 2, 3];\n  for (const x of xs.clone()) {\n    if (x % 2 === 1) xs.push(x * 10);\n  }\n  console.log(xs.length);\n}\n",
  },
  {
    file: "05_constants.fsh",
    title: "constants",
    why: "`const` is deep: no field of a constant can be written.",
    error: "E0207",
    hint: "Declare `point` with `let`.",
    code: "function main() {\n  const point = { x: 1, y: 2 };\n  point.x = 5;\n  console.log(point.x + point.y);\n}\n",
    solved:
      "function main() {\n  let point = { x: 1, y: 2 };\n  point.x = 5;\n  console.log(point.x + point.y);\n}\n",
  },
  {
    file: "06_lifetimes.fsh",
    title: "lifetimes",
    why: "A function that returns one of several references has to say which of them the result may point into.",
    error: "E0209",
    hint: "Declare `<A extends Lifetime>` and write `Ref<string, A>` on both parameters and on the return type.",
    code: 'function longest(a: Ref<string>, b: Ref<string>): Ref<string> {\n  return a.length >= b.length ? a : b;\n}\n\nfunction main() {\n  const first = "fish";\n  const second = "lang!";\n  console.log(longest(first, second));\n}\n',
    solved:
      'function longest<A extends Lifetime>(a: Ref<string, A>, b: Ref<string, A>): Ref<string, A> {\n  return a.length >= b.length ? a : b;\n}\n\nfunction main() {\n  const first = "fish";\n  const second = "lang!";\n  console.log(longest(first, second));\n}\n',
  },
  {
    file: "07_option.fsh",
    title: "option",
    why: "`find` gives `string | null`. There is no truthiness to skip past the null: the type says it may be missing.",
    error: "E0502",
    hint: "Check `if (long !== null)` before calling a method on it.",
    code: 'function main() {\n  const words = ["sea", "salt", "shell"];\n  const long = words.find((w) => w.length > 4);\n  console.log(long.toUpperCase());\n}\n',
    solved:
      'function main() {\n  const words = ["sea", "salt", "shell"];\n  const long = words.find((w) => w.length > 4);\n  if (long !== null) console.log(long.toUpperCase());\n}\n',
  },
  {
    file: "08_fallbacks.fsh",
    title: "fallbacks",
    why: "`Map.get` gives `V | null`, since the key may be missing, and a `string` can't hold null.",
    error: "E0101",
    hint: "Fall back to a value with `??`: `names.get(who) ?? who`.",
    code: 'function nickname(names: Ref<Map<string, string>>, who: string): string {\n  return names.get(who);\n}\n\nfunction main() {\n  let names = new Map<string, string>();\n  names.set("robert", "bob");\n  console.log(nickname(names, "robert"), nickname(names, "alice"));\n}\n',
    solved:
      'function nickname(names: Ref<Map<string, string>>, who: string): string {\n  return names.get(who) ?? who;\n}\n\nfunction main() {\n  let names = new Map<string, string>();\n  names.set("robert", "bob");\n  console.log(nickname(names, "robert"), nickname(names, "alice"));\n}\n',
  },
  {
    file: "09_throws.fsh",
    title: "throws",
    why: "Errors are values. A function that throws says so in its type, and each caller handles the error or passes it on.",
    error: "E0602",
    hint: "Add `throws TooCold` after `main()`, or catch the error with try/catch.",
    code: 'class TooCold extends Error {}\n\nfunction brew(degrees: i64): string throws TooCold {\n  if (degrees < 90) throw new TooCold(`${degrees} is too cold`);\n  return "tea";\n}\n\nfunction main() {\n  console.log(brew(95));\n}\n',
    solved:
      'class TooCold extends Error {}\n\nfunction brew(degrees: i64): string throws TooCold {\n  if (degrees < 90) throw new TooCold(`${degrees} is too cold`);\n  return "tea";\n}\n\nfunction main() throws TooCold {\n  console.log(brew(95));\n}\n',
  },
  {
    file: "10_booleans.fsh",
    title: "booleans",
    why: "A condition must be a boolean: a number is never true or false by itself.",
    error: "E0102",
    hint: "Compare it: `queue.length > 0`.",
    code: 'function main() {\n  const queue: string[] = [];\n  if (queue.length) console.log("busy");\n  else console.log("empty");\n}\n',
    solved:
      'function main() {\n  const queue: string[] = [];\n  if (queue.length > 0) console.log("busy");\n  else console.log("empty");\n}\n',
  },
  {
    file: "11_numbers.fsh",
    title: "numbers",
    why: "Numbers have sizes, and two different ones never mix without saying so.",
    error: "E0111",
    hint: "Convert one side: `(items as f64) * price`.",
    code: "function main() {\n  const items: i64 = 3;\n  const price: f64 = 2.5;\n  console.log(items * price);\n}\n",
    solved:
      "function main() {\n  const items: i64 = 3;\n  const price: f64 = 2.5;\n  console.log((items as f64) * price);\n}\n",
  },
  {
    file: "12_methods.fsh",
    title: "methods",
    why: "A method borrows `this` read-only unless its signature says it changes it.",
    error: "E0206",
    hint: "Declare it as `bump(this: Mut<this>)`.",
    code: "class Counter {\n  count: i64 = 0;\n  bump() {\n    this.count += 1;\n  }\n}\n\nfunction main() {\n  let c = new Counter();\n  c.bump();\n  c.bump();\n  console.log(c.count);\n}\n",
    solved:
      "class Counter {\n  count: i64 = 0;\n  bump(this: Mut<this>) {\n    this.count += 1;\n  }\n}\n\nfunction main() {\n  let c = new Counter();\n  c.bump();\n  c.bump();\n  console.log(c.count);\n}\n",
  },
  {
    file: "13_match.fsh",
    title: "match",
    why: "A `match` has to cover every value it can be given.",
    error: "E0607",
    hint: "Add `case Light.Amber => Light.Red`.",
    code: "enum Light { Red, Amber, Green }\n\nfunction next(l: Light): Light {\n  return match (l) {\n    case Light.Red => Light.Green,\n    case Light.Green => Light.Amber,\n  };\n}\n\nfunction main() {\n  console.log(next(Light.Red) === Light.Green);\n}\n",
    solved:
      "enum Light { Red, Amber, Green }\n\nfunction next(l: Light): Light {\n  return match (l) {\n    case Light.Red => Light.Green,\n    case Light.Green => Light.Amber,\n    case Light.Amber => Light.Red,\n  };\n}\n\nfunction main() {\n  console.log(next(Light.Red) === Light.Green);\n}\n",
  },
  {
    file: "14_shared_state.fsh",
    title: "shared state",
    why: "A spawned task works on its own copy of what it captures, so a change it makes would be lost.",
    error: "E0210",
    hint: "Keep the count in an `Atomic` inside `shared({ count: new Atomic(0) })`, give each task its own `hits.clone()`, and read it with `.count.load()`.",
    code: "async function main(): Promise<void> {\n  let hits = 0;\n  let tasks: JoinHandle<void>[] = [];\n  for (let i = 0; i < 4; i++) tasks.push(spawn(async () => { hits += 1; }));\n  while (tasks.length > 0) {\n    const t = tasks.pop()!;\n    await t;\n  }\n  console.log(hits);\n}\n",
    solved:
      "async function main(): Promise<void> {\n  const hits = shared({ count: new Atomic(0) });\n  let tasks: JoinHandle<void>[] = [];\n  for (let i = 0; i < 4; i++) {\n    const mine = hits.clone();\n    tasks.push(spawn(async () => { mine.count.add(1); }));\n  }\n  while (tasks.length > 0) {\n    const t = tasks.pop()!;\n    await t;\n  }\n  console.log(hits.count.load());\n}\n",
  },
  {
    file: "15_arrays_own_their_elements.fsh",
    title: "arrays own their elements",
    why: "An array owns its elements. Taking an object out by index would leave a hole, so it can't be moved out.",
    error: "E0202",
    hint: "Borrow it, `const first: Ref<Point> = points[0];`, or take a copy with `.clone()`.",
    code: "type Point = { x: i64; y: i64 };\n\nfunction main() {\n  let points: Point[] = [{ x: 1, y: 2 }, { x: 3, y: 4 }];\n  const first = points[0];\n  console.log(first.x, points.length);\n}\n",
    solved:
      "type Point = { x: i64; y: i64 };\n\nfunction main() {\n  let points: Point[] = [{ x: 1, y: 2 }, { x: 3, y: 4 }];\n  const first: Ref<Point> = points[0];\n  console.log(first.x, points.length);\n}\n",
  },
  {
    file: "16_async_tasks.fsh",
    title: "async and tasks",
    why: "`spawn` runs async work concurrently and `Promise.all` waits for every task to finish, so it must be awaited where it is called.",
    error: "E0305",
    hint: "Put `await` before `Promise.all([...])`.",
    code: "async function doubleSoon(n: i64): Promise<i64> {\n  return n * 2;\n}\n\nasync function main(): Promise<void> {\n  const [a, b] = Promise.all([\n    spawn(doubleSoon(10)),\n    spawn(doubleSoon(11)),\n  ]);\n  console.log(a + b);\n}\n",
    solved:
      "async function doubleSoon(n: i64): Promise<i64> {\n  return n * 2;\n}\n\nasync function main(): Promise<void> {\n  const [a, b] = await Promise.all([\n    spawn(doubleSoon(10)),\n    spawn(doubleSoon(11)),\n  ]);\n  console.log(a + b);\n}\n",
  },
  {
    file: "17_generics.fsh",
    title: "generics",
    why: "A generic type parameter `T` has no methods of its own until a bound says what interface it satisfies.",
    error: "E0502",
    hint: "Constrain the type parameter: `function showAll<T extends Labelled>(items: Ref<T[]>): string`.",
    code: 'interface Labelled {\n  label(): string;\n}\n\nclass Tag {\n  name: string;\n  constructor(name: string) {\n    this.name = name;\n  }\n  label(): string {\n    return this.name;\n  }\n}\n\nfunction showAll<T>(items: Ref<T[]>): string {\n  let out: string[] = [];\n  for (const item of items) out.push(item.label());\n  return out.join(", ");\n}\n\nfunction main() {\n  const tags = [new Tag("a"), new Tag("b")];\n  console.log(showAll(tags));\n}\n',
    solved:
      'interface Labelled {\n  label(): string;\n}\n\nclass Tag {\n  name: string;\n  constructor(name: string) {\n    this.name = name;\n  }\n  label(): string {\n    return this.name;\n  }\n}\n\nfunction showAll<T extends Labelled>(items: Ref<T[]>): string {\n  let out: string[] = [];\n  for (const item of items) out.push(item.label());\n  return out.join(", ");\n}\n\nfunction main() {\n  const tags = [new Tag("a"), new Tag("b")];\n  console.log(showAll(tags));\n}\n',
  },
  {
    file: "18_interfaces.fsh",
    title: "interfaces",
    why: "Classes satisfy interfaces structurally, but an array of mixed concrete types needs `Dyn<Shape>` so each element is boxed behind the interface.",
    error: "E0115",
    hint: "Change `Shape[]` to `Dyn<Shape>[]`.",
    code: "interface Shape {\n  area(): i64;\n}\n\nclass Square {\n  side: i64;\n  constructor(side: i64) {\n    this.side = side;\n  }\n  area(): i64 {\n    return this.side * this.side;\n  }\n}\n\nclass Rect {\n  w: i64;\n  h: i64;\n  constructor(w: i64, h: i64) {\n    this.w = w;\n    this.h = h;\n  }\n  area(): i64 {\n    return this.w * this.h;\n  }\n}\n\nfunction main() {\n  const shapes: Shape[] = [new Square(3), new Rect(2, 5)];\n  let total: i64 = 0;\n  for (const s of shapes) total += s.area();\n  console.log(total);\n}\n",
    solved:
      "interface Shape {\n  area(): i64;\n}\n\nclass Square {\n  side: i64;\n  constructor(side: i64) {\n    this.side = side;\n  }\n  area(): i64 {\n    return this.side * this.side;\n  }\n}\n\nclass Rect {\n  w: i64;\n  h: i64;\n  constructor(w: i64, h: i64) {\n    this.w = w;\n    this.h = h;\n  }\n  area(): i64 {\n    return this.w * this.h;\n  }\n}\n\nfunction main() {\n  const shapes: Dyn<Shape>[] = [new Square(3), new Rect(2, 5)];\n  let total: i64 = 0;\n  for (const s of shapes) total += s.area();\n  console.log(total);\n}\n",
  },
  {
    file: "19_closures.fsh",
    title: "closures",
    why: "A closure that moves an owned value out can only run once, so it can't be passed to a callback that may call it more than once.",
    error: "E0210",
    hint: "Read `prefix.length as i64` directly (or clone `prefix`) so the closure borrows instead of moving.",
    code: 'function applyTwice(f: () => i64): i64 {\n  return f() + f();\n}\n\nfunction main() {\n  const prefix = ["fish", "lang"];\n  const count = () => {\n    const moved = prefix;\n    return moved.length as i64;\n  };\n  console.log(applyTwice(count));\n}\n',
    solved:
      'function applyTwice(f: () => i64): i64 {\n  return f() + f();\n}\n\nfunction main() {\n  const prefix = ["fish", "lang"];\n  const count = () => prefix.length as i64;\n  console.log(applyTwice(count));\n}\n',
  },
  {
    file: "20_handler_errors.fsh",
    title: "errors in handlers",
    why: "A helper marked `@throws {NotFound}` can fail with `NotFound`, so a route handler must catch it and map it to an HTTP response.",
    error: "E0602",
    hint: "Wrap `lookup(...)` in `try { ... } catch (e) { return new Response(e.message, { status: 404 }); }`.",
    code: 'class NotFound extends Error {}\n\n/** @throws {NotFound} */\nfunction lookup(id: string): string {\n  if (id === "1") return "cod";\n  throw new NotFound("no item " + id);\n}\n\nasync function getItem(req: Request): Promise<Response> {\n  const name = lookup(req.param("id"));\n  return new Response(name);\n}\n\nasync function main(): Promise<void> {\n  let app = new Router();\n  app.get("/items/:id", getItem);\n  const res = await app.handle(new Request("http://h/items/9"));\n  console.log(res.status, await res.text());\n}\n',
    solved:
      'class NotFound extends Error {}\n\n/** @throws {NotFound} */\nfunction lookup(id: string): string {\n  if (id === "1") return "cod";\n  throw new NotFound("no item " + id);\n}\n\nasync function getItem(req: Request): Promise<Response> {\n  try {\n    const name = lookup(req.param("id"));\n    return new Response(name);\n  } catch (e) {\n    return new Response(e.message, { status: 404 });\n  }\n}\n\nasync function main(): Promise<void> {\n  let app = new Router();\n  app.get("/items/:id", getItem);\n  const res = await app.handle(new Request("http://h/items/9"));\n  console.log(res.status, await res.text());\n}\n',
  },
  {
    file: "21_api_router.fsh",
    title: "http api: router and json",
    why: "A `Router` handler that returns a class as JSON needs `@derive(Json)` on that class so the compiler knows how to serialize it.",
    error: "E0509",
    hint: "Add `@derive(Json)` above `class Item`.",
    code: 'class Item {\n  id: i64;\n  name: string;\n  constructor(id: i64, name: string) {\n    this.id = id;\n    this.name = name;\n  }\n}\n\nasync function main(): Promise<void> {\n  let app = new Router();\n  app.get("/items", async (_req): Promise<Item[]> => [new Item(1, "cod")]);\n  const res = await app.handle(new Request("http://h/items"));\n  console.log(res.status, await res.text());\n}\n',
    solved:
      '@derive(Json)\nclass Item {\n  id: i64;\n  name: string;\n  constructor(id: i64, name: string) {\n    this.id = id;\n    this.name = name;\n  }\n}\n\nasync function main(): Promise<void> {\n  let app = new Router();\n  app.get("/items", async (_req): Promise<Item[]> => [new Item(1, "cod")]);\n  const res = await app.handle(new Request("http://h/items"));\n  console.log(res.status, await res.text());\n}\n',
  },
  {
    file: "22_api_params_body.fsh",
    title: "http api: params and body",
    why: "A `POST` route's second parameter is decoded from the JSON request body, so its type must be written explicitly.",
    error: "E0511",
    hint: "Annotate the body parameter: `async (_req, body: NewItem): Promise<Item>`.",
    code: 'type NewItem = { name: string };\ntype Item = { id: i64; name: string };\n\nclass BadInput extends Error implements IntoResponse {\n  intoResponse(): Response {\n    return new Response(this.message, { status: 400 });\n  }\n}\n\nasync function main(): Promise<void> {\n  let app = new Router();\n  app.get("/items/:id", async (req): Promise<Item> => ({\n    id: 1,\n    name: req.param("id"),\n  }));\n  app.post("/items", async (_req, body): Promise<Item> => {\n    if (body.name.trim().length === 0) throw new BadInput("name is required");\n    return { id: 2, name: body.name };\n  });\n  const res = await app.handle(\n    new Request("http://h/items", {\n      method: "POST",\n      body: \'{"name":"trout"}\',\n    }),\n  );\n  console.log(res.status, await res.text());\n}\n',
    solved:
      'type NewItem = { name: string };\ntype Item = { id: i64; name: string };\n\nclass BadInput extends Error implements IntoResponse {\n  intoResponse(): Response {\n    return new Response(this.message, { status: 400 });\n  }\n}\n\nasync function main(): Promise<void> {\n  let app = new Router();\n  app.get("/items/:id", async (req): Promise<Item> => ({\n    id: 1,\n    name: req.param("id"),\n  }));\n  app.post("/items", async (_req, body: NewItem): Promise<Item> => {\n    if (body.name.trim().length === 0) throw new BadInput("name is required");\n    return { id: 2, name: body.name };\n  });\n  const res = await app.handle(\n    new Request("http://h/items", {\n      method: "POST",\n      body: \'{"name":"trout"}\',\n    }),\n  );\n  console.log(res.status, await res.text());\n}\n',
  },
  {
    file: "23_api_state.fsh",
    title: "http api: shared state",
    why: "`StateRouter` clones shared state into every request, so a plain field can't be mutated directly across concurrent handlers.",
    error: "E0304",
    hint: "Store `nextId` as `Atomic<i64>` (`new Atomic(0)`) and increment it with `state.nextId.add(1) + 1`.",
    code: 'type NewItem = { name: string };\ntype Item = { id: i64; name: string };\ntype AppState = shared<{ nextId: i64 }>;\n\nclass BadInput extends Error implements IntoResponse {\n  intoResponse(): Response {\n    return new Response(this.message, { status: 400 });\n  }\n}\n\nasync function create(\n  _req: Request,\n  state: AppState,\n  body: NewItem,\n): Promise<Item> throws BadInput {\n  if (body.name.trim().length === 0) throw new BadInput("name is required");\n  state.nextId += 1;\n  return { id: state.nextId, name: body.name };\n}\n\nasync function main(): Promise<void> {\n  const initial: AppState = shared({ nextId: 0 });\n  let app = new Router().state(initial);\n  app.post("/items", create);\n  const res = await app.handle(\n    new Request("http://h/items", {\n      method: "POST",\n      body: \'{"name":"salmon"}\',\n    }),\n  );\n  console.log(res.status, await res.text());\n}\n',
    solved:
      'type NewItem = { name: string };\ntype Item = { id: i64; name: string };\ntype AppState = shared<{ nextId: Atomic<i64> }>;\n\nclass BadInput extends Error implements IntoResponse {\n  intoResponse(): Response {\n    return new Response(this.message, { status: 400 });\n  }\n}\n\nasync function create(\n  _req: Request,\n  state: AppState,\n  body: NewItem,\n): Promise<Item> throws BadInput {\n  if (body.name.trim().length === 0) throw new BadInput("name is required");\n  return { id: state.nextId.add(1) + 1, name: body.name };\n}\n\nasync function main(): Promise<void> {\n  const initial: AppState = shared({ nextId: new Atomic(0) });\n  let app = new Router().state(initial);\n  app.post("/items", create);\n  const res = await app.handle(\n    new Request("http://h/items", {\n      method: "POST",\n      body: \'{"name":"salmon"}\',\n    }),\n  );\n  console.log(res.status, await res.text());\n}\n',
  },
  {
    file: "24_api_testclient.fsh",
    title: "http api: test client",
    why: "`testClient(app)` takes ownership of the router so it can dispatch in-process requests without a socket; send further requests through the client.",
    error: "E0201",
    hint: 'Replace `app.handle(new Request(...))` with `client.get("/items/trout")`.',
    code: 'import { testClient } from "std:testclient";\n\ntype Item = { id: i64; name: string };\n\nasync function main(): Promise<void> {\n  let app = new Router();\n  app.get("/items/:id", async (req): Promise<Item> => ({\n    id: 1,\n    name: req.param("id"),\n  }));\n  const client = testClient(app);\n  const first = await client.get("/items/cod");\n  const second = await app.handle(new Request("http://h/items/trout"));\n  console.log(first.status, await first.text());\n  console.log(second.status, await second.text());\n}\n',
    solved:
      'import { testClient } from "std:testclient";\n\ntype Item = { id: i64; name: string };\n\nasync function main(): Promise<void> {\n  let app = new Router();\n  app.get("/items/:id", async (req): Promise<Item> => ({\n    id: 1,\n    name: req.param("id"),\n  }));\n  const client = testClient(app);\n  const first = await client.get("/items/cod");\n  const second = await client.get("/items/trout");\n  console.log(first.status, await first.text());\n  console.log(second.status, await second.text());\n}\n',
  },
];

// An exercise's file as written to the folder: what it teaches and how to go on, then its code.
export function exerciseText(n: usize, e: Ref<Exercise>): string {
  return `// Exercise ${n + 1} of ${EXERCISES.length}: ${e.title}\n//\n// ${e.why}\n//\n// Make it compile, keeping what it prints. Stuck? Run 'fishc learn hint'.\n\n${e.code}`;
}
