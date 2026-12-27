// Execution of a validated operation. Fish refuses an async function awaiting itself, and object
// graphs are cyclic, so objects are resolved from a queue, breadth first, rather than by recursion:
// each resolved object field adds its objects to the queue with the node its fields fill. The
// queue is taken a level at a time, and the level's resolvers run together, so the loads they make
// through a DataLoader go in one batch. The response is a tree of nodes, turned into JSON at the
// end, where a null in a non-null place propagates to the nearest nullable parent.

// One value of the response: a leaf's JSON, an object node, a list, or a null left by an error.
class GqlSlot {
  kind: i64 = 0;
  json: Json = null;
  node: usize = 0;
  items: GqlSlot[] = [];
  nonNull: boolean = false;
}

const GQL_LEAF: i64 = 0;
const GQL_NODE: i64 = 1;
const GQL_LIST: i64 = 2;
const GQL_FAILED: i64 = 3;

class GqlNode {
  keys: string[] = [];
  vals: GqlSlot[] = [];
}

// An object, shared by the resolvers of its fields running together.
class GqlHeld {
  obj: Dyn<GqlObject>;
  constructor(obj: Dyn<GqlObject>) {
    this.obj = obj;
  }
}

// An object waiting to be resolved: its type, the selection sets merged for it as their place in the
// run's groups, the node its fields fill and its place in the response.
class GqlWork {
  obj: shared<GqlHeld>;
  type: string;
  sets: usize;
  node: usize;
  path: usize;
  constructor(
    obj: shared<GqlHeld>,
    type: string,
    sets: usize,
    node: usize,
    path: usize,
  ) {
    this.obj = obj;
    this.type = type;
    this.sets = sets;
    this.node = node;
    this.path = path;
  }
}

// A response key and the selections merged under it, as set index then item index.
class GqlCollected {
  key: string = "";
  refs: i64[] = [];
}

// One field of an object of a level: its object's work, the field, and what resolving it gave,
// or the place among the level's running resolvers of the one giving it.
class GqlTask {
  work: usize;
  c: GqlCollected;
  out: GqlOut = new GqlOut();
  running: i64 = -1;
  // __typename, or a field the type doesn't have.
  typename: boolean = false;
  skip: boolean = false;
  constructor(work: usize, c: GqlCollected) {
    this.work = work;
    this.c = c;
  }
}

// How much more a response may take, as SchemaOptions' maxFields counts it: a few fragments can ask
// for one that doubles at each level. The resolvers running together share it.
class GqlBudget {
  left: Atomic<i64>;
  constructor(left: i64) {
    this.left = new Atomic(left);
  }
}

// Resolves a field unless the response already takes too much, counting the items it gives at once,
// so a level of long lists stops at the first past the limit.
async function gqlResolveOn(
  held: shared<GqlHeld>,
  f: GqlField,
  budget: shared<GqlBudget>,
): Promise<GqlOut> {
  if (budget.left.load() < 0) return new GqlOut();
  const out = await held.obj.__gqlResolve(f);
  budget.left.add(-gqlItems(out));
  return out;
}

// How many list items a resolver gave.
function gqlItems(out: Ref<GqlOut>): i64 {
  return out.list ? (out.objs.length as i64) : gqlCount(out.leaf, false) - 1;
}

// A place in the response: a key or an index under another place, 0 being the response itself.
// Objects hold their place as a number, since a copy of the path for each would grow with depth.
class GqlPlace {
  up: usize;
  key: Json;
  depth: i64;
  // What writing out the path to it adds to what the response takes.
  size: i64;
  constructor(up: usize, key: Json, depth: i64, size: i64) {
    this.up = up;
    this.key = key;
    this.depth = depth;
    this.size = size;
  }
}

// How many values v holds, itself and each inside it, and with texts what its strings add.
function gqlCount(v: Ref<Json>, texts: boolean): i64 {
  let n: i64 = 1;
  if (typeof v === "string") return texts ? n + gqlTextCount(v) : n;
  if (Array.isArray(v)) for (const x of v) n += gqlCount(x, texts);
  else if (v instanceof Map) for (const [_, x] of v) n += gqlCount(x, texts);
  return n;
}

// How many values an argument written as v takes, a variable in it as many as its value holds.
function gqlArgCount(v: Ref<GqlValue>, sizes: Ref<Map<string, i64>>): i64 {
  if (v.kind === "variable") return sizes.get(v.text) ?? 1;
  let n = 1 + gqlTextCount(v.text);
  for (const x of v.items) n += gqlArgCount(x, sizes);
  return n;
}

class GqlRun {
  // The schema, which introspection objects read.
  state: shared<GqlState>;
  doc: GqlDocument;
  types: GqlTypes;
  vars: Map<string, Json>;
  nodes: GqlNode[] = [new GqlNode()];
  queue: GqlWork[] = [];
  errors: Json[] = [];
  // How many values each variable holds.
  sizes: Map<string, i64>;
  budget: shared<GqlBudget>;
  // Whether a mutation's fields have begun to run.
  mutated: boolean = false;
  places: GqlPlace[] = [new GqlPlace(0, null, 0, 0)];
  // The lists of selection sets merged for objects, each kept once, and where each is.
  groups: i64[][] = [];
  grouped: Map<string, usize> = new Map<string, usize>();
  // The fields each type takes from each group, so a list's objects don't each walk its selections.
  fields: Map<string, GqlCollected[]> = new Map<string, GqlCollected[]>();

  constructor(
    state: shared<GqlState>,
    doc: GqlDocument,
    types: GqlTypes,
    vars: Map<string, Json>,
  ) {
    let sizes = new Map<string, i64>();
    // Each value the request itself holds is given once for free, however large the request.
    let left = state.maxFields + doc.values;
    for (const [name, v] of vars) {
      const n = gqlCount(v, true);
      sizes.set(name.clone(), n);
      left += n;
    }
    this.budget = shared(new GqlBudget(left));
    this.sizes = sizes;
    this.state = state;
    this.doc = doc;
    this.types = types;
    this.vars = vars;
  }

  over(this: Ref<this>): boolean {
    return this.budget.left.load() < 0;
  }

  place(this: Mut<this>, up: usize, key: Json): usize {
    const above: Ref<GqlPlace> = this.places[up];
    const size = above.size + gqlCount(key, true);
    const depth = above.depth + 1;
    this.places.push(new GqlPlace(up, key, depth, size));
    return this.places.length - 1;
  }

  group(this: Mut<this>, sets: i64[]): usize {
    const key = sets.join(",");
    const at = this.grouped.get(key) ?? this.groups.length;
    if (at === this.groups.length) {
      this.groups.push(sets);
      this.grouped.set(key, at);
    }
    return at;
  }

  error(this: Mut<this>, message: string, start: i64, path: usize) {
    // The path is written out in full, so each key in it counts.
    this.budget.left.add(-this.places[path].size);
    if (this.over()) return;
    let keys: Json[] = [];
    for (let at = path; at > 0; at = this.places[at].up)
      keys.push(this.places[at].key.clone());
    keys.reverse();
    let e = new Map<string, Json>();
    e.set("message", message);
    if (start >= 0) {
      const at: Json[] = [gqlLocation(this.doc.lines, start)];
      e.set("locations", at);
    }
    e.set("path", keys);
    this.errors.push(e);
  }

  // The spec's CollectFields: the fields of sets that apply to an object of type `type`, merged by
  // response key in order, through fragments and past @skip and @include.
  collect(this: Ref<this>, type: string, sets: Ref<i64[]>): GqlCollected[] {
    let out: GqlCollected[] = [];
    let places = new Map<string, usize>();
    let visited = new Set<string>();
    let order: i64[] = [];
    for (const s of sets) this.flatten(type, s, visited, order);
    for (let k: usize = 0; k + 1 < order.length; k += 2) {
      const sel: Ref<GqlSelection> =
        this.doc.sets[order[k] as usize][order[k + 1] as usize];
      const found = places.get(sel.key) ?? out.length;
      if (found === out.length) {
        let c = new GqlCollected();
        c.key = sel.key.clone();
        out.push(c);
        places.set(sel.key.clone(), found);
      }
      out[found].refs.push(order[k]);
      out[found].refs.push(order[k + 1]);
    }
    return out;
  }

  // Appends the fields of set `index` in order, as set and item index pairs, walking into the
  // fragments that apply.
  flatten(
    this: Ref<this>,
    type: string,
    index: i64,
    visited: Mut<Set<string>>,
    order: Mut<i64[]>,
  ) {
    // Each entry is a set and the next item of it to look at.
    let stack: i64[] = [index, 0];
    while (stack.length > 0) {
      const item = stack.pop()!;
      const set = stack.pop()!;
      const list: Ref<GqlSelection[]> = this.doc.sets[set as usize];
      if (item >= (list.length as i64)) continue;
      stack.push(set);
      stack.push(item + 1);
      const s: Ref<GqlSelection> = list[item as usize];
      const included = gqlIncluded(s.directives, this.vars, this.types);
      // A field is counted for each object it is resolved on, anything else as it is walked.
      if (!included || s.kind !== "field") this.budget.left.add(-1);
      if (!included) continue;
      if (s.kind === "field") {
        order.push(set);
        order.push(item);
      } else if (s.kind === "inline") {
        if (s.on.length > 0 && !this.types.possible(s.on).includes(type))
          continue;
        stack.push(s.set);
        stack.push(0);
      } else {
        if (visited.has(s.name)) continue;
        visited.add(s.name.clone());
        for (const place of this.doc.named.get(s.name) ?? []) {
          const f: Ref<GqlFragment> = this.doc.fragments[place as usize];
          if (!this.types.possible(f.on).includes(type)) continue;
          stack.push(f.set);
          stack.push(0);
        }
      }
    }
  }

  // Starts resolving a field of an object of type `type`, or resolves it at once when no resolver
  // of the object's runs.
  start(
    this: Ref<this>,
    held: Ref<shared<GqlHeld>>,
    type: string,
    t: Mut<GqlTask>,
    running: Mut<Promise<GqlOut>[]>,
  ) {
    const sel: Ref<GqlSelection> =
      this.doc.sets[t.c.refs[0] as usize][t.c.refs[1] as usize];
    if (sel.name === "__typename") {
      t.typename = true;
      return;
    }
    const def = this.types.field(type, sel.name);
    if (def === null) {
      t.skip = true;
      return;
    }
    try {
      const args = gqlCoerceArgs(sel, def, this.vars, this.types);
      const f = new GqlField(sel.name.clone(), args);
      if (
        type === this.types.root &&
        (sel.name === "__schema" || sel.name === "__type")
      ) {
        t.out = gqlMetaRoot(this.state.clone(), this.types, f);
        this.budget.left.add(-gqlItems(t.out));
      } else {
        t.running = running.length as i64;
        running.push(gqlResolveOn(held.clone(), f, this.budget.clone()));
      }
    } catch (e) {
      t.out = gqlFail(e.message);
    }
  }

  // Puts what a field's resolver gave into its object's node, its objects queued.
  finish(this: Mut<this>, w: Ref<GqlWork>, t: Ref<GqlTask>, out: GqlOut) {
    const sel: Ref<GqlSelection> =
      this.doc.sets[t.c.refs[0] as usize][t.c.refs[1] as usize];
    if (t.skip) return;
    if (t.typename) {
      let slot = new GqlSlot();
      slot.json = w.type.clone();
      slot.nonNull = true;
      this.nodes[w.node].keys.push(t.c.key.clone());
      this.nodes[w.node].vals.push(slot);
      return;
    }
    const fieldType = this.types.field(w.type, sel.name)!.type.clone();
    const where = w.type + "." + sel.name;
    let sub: i64[] = [];
    for (let k: usize = 0; k + 1 < t.c.refs.length; k += 2) {
      const s: Ref<GqlSelection> =
        this.doc.sets[t.c.refs[k] as usize][t.c.refs[k + 1] as usize];
      if (s.set >= 0) sub.push(s.set);
    }
    const start = sel.start;
    const group = this.group(sub);
    const here = this.place(w.path, t.c.key.clone());
    const done = this.complete(out, fieldType, where, start, here, group);
    this.nodes[w.node].keys.push(t.c.key.clone());
    this.nodes[w.node].vals.push(done);
  }

  // Resolves the fields of a level, every resolver running together, then completes them in order.
  async level(
    this: Mut<this>,
    works: Ref<GqlWork[]>,
    tasks: GqlTask[],
  ): Promise<void> {
    let ts = tasks;
    let running: Promise<GqlOut>[] = [];
    for (let i: usize = 0; i < ts.length; i++) {
      const w: Ref<GqlWork> = works[ts[i].work];
      this.start(w.obj, w.type, ts[i], running);
    }
    let outs: GqlOut[] = [];
    if (running.length > 0) outs = await Promise.all(running);
    if (this.over()) return;
    outs.reverse();
    ts.reverse();
    while (ts.length > 0) {
      let t = ts.pop()!;
      let out = new GqlOut();
      if (t.running >= 0) out = outs.pop()!;
      else out = t.out;
      t.out = new GqlOut();
      this.finish(works[t.work], t, out);
    }
  }

  // The fields of every object of a level, in order, or none once they are more than are left.
  tasksOf(this: Mut<this>, works: Ref<GqlWork[]>): GqlTask[] {
    let tasks: GqlTask[] = [];
    for (let i: usize = 0; i < works.length; i++) {
      const key = works[i].type + " " + String(works[i].sets);
      if (!this.fields.has(key)) {
        const sets: Ref<i64[]> = this.groups[works[i].sets];
        const fields = this.collect(works[i].type, sets);
        this.fields.set(key.clone(), fields);
      }
      for (const c of this.fields.get(key) ?? []) {
        let n = (c.refs.length as i64) / 2 + gqlTextCount(c.key);
        const sel: Ref<GqlSelection> =
          this.doc.sets[c.refs[0] as usize][c.refs[1] as usize];
        for (const a of sel.args) n += gqlArgCount(a.value, this.sizes);
        this.budget.left.add(-n);
        if (this.over()) return [];
        tasks.push(new GqlTask(i, c.clone()));
      }
    }
    return tasks;
  }

  // The spec's CompleteValue for what a resolver gave, the objects in it queued.
  complete(
    this: Mut<this>,
    out: GqlOut,
    type: string,
    where: string,
    start: i64,
    path: usize,
    sub: usize,
  ): GqlSlot {
    let slot = new GqlSlot();
    slot.nonNull = gqlNonNull(type);
    if (out.failed) {
      this.error(out.error, start, path);
      slot.kind = GQL_FAILED;
      return slot;
    }
    const named = gqlNamed(type);
    const kind = this.types.kindOf(named);
    if (kind === "SCALAR" || kind === "ENUM")
      return this.leaf(out.leaf, type, where, start, path);
    if (!out.list && out.objs.length === 0)
      return this.leaf(null, type, where, start, path);
    let objs = out.objs;
    objs.reverse();
    if (!out.list) {
      return this.enqueue(objs.pop()!, named, type, sub, path, start);
    }
    slot.kind = GQL_LIST;
    const item = gqlItem(type);
    let i: i64 = 0;
    while (objs.length > 0) {
      const p = this.place(path, i as number);
      slot.items.push(this.enqueue(objs.pop()!, named, item, sub, p, start));
      i++;
    }
    return slot;
  }

  // An object of an interface or a union is resolved as the object type it is.
  enqueue(
    this: Mut<this>,
    obj: Dyn<GqlObject>,
    named: string,
    type: string,
    sub: usize,
    path: usize,
    start: i64,
  ): GqlSlot {
    let slot = new GqlSlot();
    slot.nonNull = gqlNonNull(type);
    const concrete = obj.__gqlTypename();
    if (!this.types.possible(named).includes(concrete)) {
      this.error(
        'Runtime Object type "' +
          concrete +
          '" is not a possible type for "' +
          named +
          '".',
        start,
        path,
      );
      slot.kind = GQL_FAILED;
      return slot;
    }
    // Fragments spreading one another nest a response deeper than any one selection set.
    if (this.places[path].depth > GQL_MAX_DEPTH) {
      this.error(
        "The response nests over " + String(GQL_MAX_DEPTH) + " levels deep.",
        start,
        path,
      );
      slot.kind = GQL_FAILED;
      return slot;
    }
    slot.kind = GQL_NODE;
    slot.node = this.nodes.length;
    this.nodes.push(new GqlNode());
    this.queue.push(
      new GqlWork(shared(new GqlHeld(obj)), concrete, sub, slot.node, path),
    );
    return slot;
  }

  // A leaf's JSON as its type serializes it, or the error it raises.
  leaf(
    this: Mut<this>,
    v: Json,
    type: string,
    where: string,
    start: i64,
    path: usize,
  ): GqlSlot {
    let slot = new GqlSlot();
    slot.nonNull = gqlNonNull(type);
    if (v === null) {
      if (slot.nonNull) {
        this.error(
          "Cannot return null for non-nullable field " + where + ".",
          start,
          path,
        );
        slot.kind = GQL_FAILED;
      }
      return slot;
    }
    if (gqlIsList(type)) {
      if (!Array.isArray(v)) {
        this.error(
          'Expected Iterable, but did not find one for field "' + where + '".',
          start,
          path,
        );
        slot.kind = GQL_FAILED;
        return slot;
      }
      slot.kind = GQL_LIST;
      const item = gqlItem(type);
      let i: i64 = 0;
      for (const x of v) {
        const p = this.place(path, i as number);
        slot.items.push(this.leaf(x.clone(), item, where, start, p));
        i++;
      }
      return slot;
    }
    const named = gqlNamed(type);
    const s =
      this.types.kindOf(named) === "ENUM"
        ? gqlEnumValue(v, named, this.types)
        : gqlSerialize(v, named);
    if (!s.ok) {
      this.error(s.message, start, path);
      slot.kind = GQL_FAILED;
      return slot;
    }
    slot.json = s.value;
    return slot;
  }

  async drain(this: Mut<this>): Promise<void> {
    while (this.queue.length > 0) {
      const works = this.queue.splice(0);
      const tasks = this.tasksOf(works);
      if (this.over()) return;
      await this.level(works, tasks);
    }
  }

  // The response: what was resolved, or only an error when that is more than a response may take.
  response(this: Mut<this>): Json {
    if (this.over()) {
      let e = new Map<string, Json>();
      e.set(
        "message",
        "The response takes over " +
          String(this.state.maxFields) +
          " fields, list items and argument values, the most the schema's maxFields option allows." +
          (this.mutated
            ? " Fields of the mutation before that may already have run."
            : ""),
      );
      return gqlResponse([e], null, true);
    }
    let top = new GqlSlot();
    top.kind = GQL_NODE;
    const data = gqlEmit(this.nodes, top);
    return gqlResponse(this.errors.splice(0), data.value, true);
  }
}

// An enum's value, one of its names.
function gqlEnumValue(
  v: Ref<Json>,
  named: string,
  types: Ref<GqlTypes>,
): GqlCoerced {
  const at = types.at(named);
  if (
    typeof v === "string" &&
    at >= 0 &&
    types.types[at as usize].values.includes(v.clone())
  )
    return gqlGood(v.clone());
  return gqlBad(
    'Enum "' + named + '" cannot represent value: ' + JSON.stringify(v),
  );
}

// A leaf value as its scalar type serializes it.
function gqlSerialize(v: Ref<Json>, named: string): GqlCoerced {
  const shown = JSON.stringify(v);
  if (named === "Int") {
    if (typeof v === "boolean") return gqlGood(v ? 1 : 0);
    if (typeof v === "number" && Number.isInteger(v)) {
      if (v > GQL_INT_MAX || v < GQL_INT_MIN)
        return gqlBad(
          "Int cannot represent non 32-bit signed integer value: " + shown,
        );
      return gqlGood(v);
    }
    return gqlBad("Int cannot represent non-integer value: " + shown);
  }
  if (named === "Float") {
    if (typeof v === "boolean") return gqlGood(v ? 1 : 0);
    if (typeof v === "number" && Number.isFinite(v)) return gqlGood(v);
    return gqlBad("Float cannot represent non numeric value: " + shown);
  }
  if (named === "String") {
    if (typeof v === "string") return gqlGood(v.clone());
    if (typeof v === "number" || typeof v === "boolean") return gqlGood(shown);
    return gqlBad("String cannot represent value: " + shown);
  }
  if (named === "Boolean") {
    if (typeof v === "boolean") return gqlGood(v);
    if (typeof v === "number" && Number.isFinite(v)) return gqlGood(v !== 0);
    return gqlBad("Boolean cannot represent a non boolean value: " + shown);
  }
  if (typeof v === "string") return gqlGood(v.clone());
  if (typeof v === "number" && Number.isInteger(v)) return gqlGood(shown);
  return gqlBad("ID cannot represent value: " + shown);
}

// A slot as JSON, or invalid when a null reached a non-null place inside it.
class GqlEmitted {
  ok: boolean = true;
  value: Json = null;
}

function gqlEmit(nodes: Ref<GqlNode[]>, slot: Ref<GqlSlot>): GqlEmitted {
  let out = new GqlEmitted();
  if (slot.kind === GQL_FAILED) {
    out.ok = !slot.nonNull;
    return out;
  }
  if (slot.kind === GQL_LEAF) {
    out.value = slot.json.clone();
    return out;
  }
  let valid = true;
  if (slot.kind === GQL_LIST) {
    let items: Json[] = [];
    for (const s of slot.items) {
      const e = gqlEmit(nodes, s);
      if (!e.ok) valid = false;
      items.push(e.value);
    }
    if (valid) out.value = items;
  } else {
    const node: Ref<GqlNode> = nodes[slot.node];
    let m = new Map<string, Json>();
    for (let i: usize = 0; i < node.keys.length; i++) {
      const e = gqlEmit(nodes, node.vals[i]);
      if (!e.ok) valid = false;
      m.set(node.keys[i].clone(), e.value);
    }
    if (valid) out.value = m;
  }
  if (!valid) out.ok = !slot.nonNull;
  return out;
}

// Runs a validated operation against its root object, mutation root fields one at a time, each
// with everything below it, before the next.
async function gqlExecute(
  state: shared<GqlState>,
  root: shared<GqlHeld>,
  rootType: string,
  op: GqlOperation,
  doc: GqlDocument,
  types: GqlTypes,
  vars: Map<string, Json>,
): Promise<Json> {
  let run = new GqlRun(state, doc, types, vars);
  const group = run.group([op.set]);
  const works: GqlWork[] = [new GqlWork(root, rootType, group, 0, 0)];
  let tasks = run.tasksOf(works);
  if (op.kind === "mutation") {
    tasks.reverse();
    while (tasks.length > 0 && !run.over()) {
      const one: GqlTask[] = [tasks.pop()!];
      run.mutated = true;
      await run.level(works, one);
      await run.drain();
    }
  } else await run.level(works, tasks);
  await run.drain();
  return run.response();
}

// Runs a subscription's operation for one event: its one root field's value is the event, completed
// and resolved below as a query's field would be.
async function gqlExecuteEvent(
  state: shared<GqlState>,
  root: shared<GqlHeld>,
  rootType: string,
  op: GqlOperation,
  doc: GqlDocument,
  types: GqlTypes,
  vars: Map<string, Json>,
  event: GqlOut,
): Promise<Json> {
  let run = new GqlRun(state, doc, types, vars);
  const group = run.group([op.set]);
  const works: GqlWork[] = [new GqlWork(root, rootType, group, 0, 0)];
  const tasks = run.tasksOf(works);
  run.budget.left.add(-gqlItems(event));
  if (tasks.length > 0 && !run.over()) run.finish(works[0], tasks[0], event);
  await run.drain();
  return run.response();
}

// The response: errors first when there are any, then data unless the request never ran.
function gqlResponse(errors: Json[], data: Json, ran: boolean): Json {
  let m = new Map<string, Json>();
  if (errors.length > 0) m.set("errors", errors);
  if (ran) m.set("data", data);
  return m;
}
