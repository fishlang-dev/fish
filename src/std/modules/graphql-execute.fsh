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

// An object waiting to be resolved: its type, the selection sets merged for it, the node its
// fields fill and its path in the response.
class GqlWork {
  obj: shared<GqlHeld>;
  type: string;
  sets: i64[];
  node: usize;
  path: Json[];
  constructor(
    obj: shared<GqlHeld>,
    type: string,
    sets: i64[],
    node: usize,
    path: Json[],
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

async function gqlResolveOn(
  held: shared<GqlHeld>,
  f: GqlField,
): Promise<GqlOut> {
  const out = await held.obj.__gqlResolve(f);
  return out;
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

  constructor(
    state: shared<GqlState>,
    doc: GqlDocument,
    types: GqlTypes,
    vars: Map<string, Json>,
  ) {
    this.state = state;
    this.doc = doc;
    this.types = types;
    this.vars = vars;
  }

  error(this: Mut<this>, message: string, start: i64, path: Ref<Json[]>) {
    let e = new Map<string, Json>();
    e.set("message", message);
    if (start >= 0) {
      const at: Json[] = [gqlLocation(this.doc.lines, start)];
      e.set("locations", at);
    }
    e.set("path", path.clone());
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
      if (!gqlIncluded(s.directives, this.vars, this.types)) continue;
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
      )
        t.out = gqlMetaRoot(this.state.clone(), this.types, f);
      else {
        t.running = running.length as i64;
        running.push(gqlResolveOn(held.clone(), f));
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
    let here = w.path.clone();
    here.push(t.c.key.clone());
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
    const done = this.complete(out, fieldType, where, sel.start, here, sub);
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

  // The fields of every object of a level, in order.
  tasksOf(this: Ref<this>, works: Ref<GqlWork[]>): GqlTask[] {
    let tasks: GqlTask[] = [];
    for (let i: usize = 0; i < works.length; i++) {
      const fields = this.collect(works[i].type, works[i].sets);
      for (const c of fields) tasks.push(new GqlTask(i, c.clone()));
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
    path: Ref<Json[]>,
    sub: Ref<i64[]>,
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
      let p = path.clone();
      p.push(i as number);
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
    sub: Ref<i64[]>,
    path: Ref<Json[]>,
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
    if ((path.length as i64) > GQL_MAX_DEPTH) {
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
      new GqlWork(
        shared(new GqlHeld(obj)),
        concrete,
        sub.clone(),
        slot.node,
        path.clone(),
      ),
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
    path: Ref<Json[]>,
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
        let p = path.clone();
        p.push(i as number);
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
      await this.level(works, tasks);
    }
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
  const works: GqlWork[] = [new GqlWork(root, rootType, [op.set], 0, [])];
  let tasks = run.tasksOf(works);
  if (op.kind === "mutation") {
    tasks.reverse();
    while (tasks.length > 0) {
      const one: GqlTask[] = [tasks.pop()!];
      await run.level(works, one);
      await run.drain();
    }
  } else await run.level(works, tasks);
  await run.drain();
  let top = new GqlSlot();
  top.kind = GQL_NODE;
  const data = gqlEmit(run.nodes, top);
  return gqlResponse(run.errors, data.value, true);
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
  const works: GqlWork[] = [new GqlWork(root, rootType, [op.set], 0, [])];
  const tasks = run.tasksOf(works);
  if (tasks.length > 0) run.finish(works[0], tasks[0], event);
  await run.drain();
  let top = new GqlSlot();
  top.kind = GQL_NODE;
  const data = gqlEmit(run.nodes, top);
  return gqlResponse(run.errors, data.value, true);
}

// The response: errors first when there are any, then data unless the request never ran.
function gqlResponse(errors: Json[], data: Json, ran: boolean): Json {
  let m = new Map<string, Json>();
  if (errors.length > 0) m.set("errors", errors);
  if (ran) m.set("data", data);
  return m;
}
