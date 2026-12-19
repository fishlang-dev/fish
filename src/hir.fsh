// The typed tree of one checked instance, which back ends read in place of the checker's tables.
// It has a node for each syntax node of the instance's parameters and body, in the order the walker
// gives them, keeping the node's id so tables it doesn't carry still find it. Each node carries what
// the check recorded for it in this instance: its value's type, the local it names, the instance it
// calls or reads through, the setter it runs, the type its value is coerced to and the statement a
// `break` or `continue` leaves. The syntax itself stays in the AST.
import {
  bodyOf,
  statementsOf,
  type Arenas,
  type InstanceId,
  type LocalId,
} from "./arenas.fsh";
import { forEachChild, nodeIdOf, type AnyNode } from "./nodes.fsh";
import type { Type } from "./typing.fsh";

export type HirNode = {
  // The syntax node's id, or 0 for a list of statements, which has none.
  id: usize;
  // Which of the parser's node types it is, as the walker tags it.
  of: string;
  type: Type | undefined;
  local: LocalId | undefined;
  call: InstanceId | undefined;
  setter: InstanceId | undefined;
  coercion: Type | undefined;
  // The id of the loop, switch or labeled statement jumped to.
  jump: usize | undefined;
  // The nodes it holds, by their place in `Hir.nodes`.
  kids: usize[];
};

export class Hir {
  instance: InstanceId;
  nodes: HirNode[] = [];
  // The parameters', then the body's statements' nodes.
  roots: usize[] = [];
  // Nodes made for a fact recorded on a node the walk never reached; kept so a read by id finds
  // every fact the check recorded.
  detached: usize[] = [];
  private at = new Map<usize, usize>();

  constructor(instance: InstanceId) {
    this.instance = instance;
  }

  // The node for the syntax node of id `id`.
  node(id: usize): Ref<HirNode> | undefined {
    const i = this.at.get(id);
    if (i === undefined) return undefined;
    return this.nodes[i!]!;
  }

  typeOf(id: usize): Type | undefined {
    const n = this.node(id);
    return n === undefined ? undefined : n!.type;
  }

  localOf(id: usize): LocalId | undefined {
    const n = this.node(id);
    return n === undefined ? undefined : n!.local;
  }

  callOf(id: usize): InstanceId | undefined {
    const n = this.node(id);
    return n === undefined ? undefined : n!.call;
  }

  setterOf(id: usize): InstanceId | undefined {
    const n = this.node(id);
    return n === undefined ? undefined : n!.setter;
  }

  coercionOf(id: usize): Type | undefined {
    const n = this.node(id);
    return n === undefined ? undefined : n!.coercion;
  }

  jumpOf(id: usize): usize | undefined {
    const n = this.node(id);
    return n === undefined ? undefined : n!.jump;
  }

  add(this: Mut<this>, of: string, id: usize): usize {
    const i = this.nodes.length;
    this.nodes.push({
      id,
      of,
      type: undefined,
      local: undefined,
      call: undefined,
      setter: undefined,
      coercion: undefined,
      jump: undefined,
      kids: [],
    });
    if (id !== 0 && !this.at.has(id)) this.at.set(id, i);
    return i;
  }

  // The place of the node of id `id`, made detached when the walk never reached one.
  placeOf(this: Mut<this>, id: usize): usize {
    const i = this.at.get(id);
    if (i !== undefined) return i!;
    const made = this.add("detached", id);
    // A list of statements' nodes take no place under id 0, so a fact a table holds under 0 still
    // reads back here.
    if (id === 0) this.at.set(0, made);
    this.detached.push(made);
    return made;
  }
}

// The instance's parameters and body lowered to its typed tree.
export function lowerInstance(arenas: Ref<Arenas>, id: InstanceId): Hir {
  let hir = new Hir(id);
  const instance = arenas.instanceOf(id)!;
  const body = bodyOf(arenas, instance);
  for (const p of body.params) {
    const at = lowerNode({ of: "param", node: p }, hir);
    hir.roots.push(at);
  }
  for (const s of statementsOf(arenas, instance)) {
    const at = lowerNode({ of: "stmt", node: s }, hir);
    hir.roots.push(at);
  }
  for (const n of instance.types.ids()) {
    const at = hir.placeOf(n);
    hir.nodes[at]!.type = instance.types.getById(n);
  }
  for (const n of instance.locals.ids()) {
    const at = hir.placeOf(n);
    hir.nodes[at]!.local = instance.locals.getById(n);
  }
  for (const n of instance.calls.ids()) {
    const at = hir.placeOf(n);
    hir.nodes[at]!.call = instance.calls.getById(n);
  }
  for (const n of instance.setters.ids()) {
    const at = hir.placeOf(n);
    hir.nodes[at]!.setter = instance.setters.getById(n);
  }
  for (const n of instance.coercions.ids()) {
    const at = hir.placeOf(n);
    hir.nodes[at]!.coercion = instance.coercions.getById(n);
  }
  for (const n of instance.jumps.ids()) {
    const target = instance.jumps.getById(n);
    const at = hir.placeOf(n);
    hir.nodes[at]!.jump = target === undefined ? undefined : target!.id;
  }
  return hir;
}

// One syntax node and those it holds, added to `hir`; gives the node's place.
function lowerNode(n: AnyNode, hir: Mut<Hir>): usize {
  const id = nodeIdOf(n);
  const at = hir.add(n.of, id < 0 ? 0 : (id as usize));
  let kids: usize[] = [];
  forEachChild(n, (c) => {
    kids.push(lowerNode(c, hir));
  });
  hir.nodes[at]!.kids = kids;
  return at;
}
