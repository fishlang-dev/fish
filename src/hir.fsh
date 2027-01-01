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
  type Narrowing,
  type Raise,
} from "./arenas.fsh";
import type { PatternInfo } from "./match.fsh";
import { forEachChild, nodeIdOf, type AnyNode } from "./nodes.fsh";
import type { Expr } from "./parser.fsh";
import type { DynType, Type, UnionType } from "./typing.fsh";

const FLAG_CONSUMES: u32 = 1;
const FLAG_COPIES_OUT: u32 = 2;
const FLAG_ABSENT: u32 = 4;
const FLAG_LASTING: u32 = 8;
const FLAG_REFINED_AS: u32 = 16;
const FLAG_PREEMPTS: u32 = 32;
const FLAG_PINNED: u32 = 64;
const FLAG_UNREACHED: u32 = 128;
const FLAG_UNRUN: u32 = 256;
const FLAG_JSON_ARG: u32 = 512;
const FLAG_BEHIND_FIRST: u32 = 1024;

export type HirEnv = { of: InstanceId; env: LocalId[] };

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
  // Per-node boolean facts packed into a bitmask.
  flags: u32;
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
  hasSetters: boolean = false;
  private at = new Map<usize, usize>();
  private narrowedFields: Map<usize, Type> | undefined = undefined;
  private raises: Map<usize, Raise> | undefined = undefined;
  private spelled: Map<usize, Type> | undefined = undefined;
  private boxedMembers: Map<usize, DynType> | undefined = undefined;
  private patterns: Map<usize, PatternInfo> | undefined = undefined;
  private envs: Map<usize, HirEnv> | undefined = undefined;
  private predicates: Map<usize, Narrowing> | undefined = undefined;
  private caught: Map<usize, Type> | undefined = undefined;
  private newTargets: Map<usize, boolean | string> | undefined = undefined;
  private optionalCallables: Map<usize, UnionType> | undefined = undefined;
  private iterators: Map<usize, Expr> | undefined = undefined;
  private jsEmptyTests: Map<usize, [Expr, "null" | "undefined"]> | undefined =
    undefined;
  private keptBy: Map<usize, Narrowing> | undefined = undefined;
  private everyNarrows: Map<usize, Type> | undefined = undefined;
  private behindOf: Map<usize, usize> | undefined = undefined;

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

  private hasFlag(id: usize, flag: u32): boolean {
    const n = this.node(id);
    return n !== undefined && (n!.flags & flag) !== 0;
  }

  consumes(id: usize): boolean {
    return this.hasFlag(id, FLAG_CONSUMES);
  }

  copiesOut(id: usize): boolean {
    return this.hasFlag(id, FLAG_COPIES_OUT);
  }

  isAbsent(id: usize): boolean {
    return this.hasFlag(id, FLAG_ABSENT);
  }

  isLasting(id: usize): boolean {
    return this.hasFlag(id, FLAG_LASTING);
  }

  isRefinedAs(id: usize): boolean {
    return this.hasFlag(id, FLAG_REFINED_AS);
  }

  preempts(id: usize): boolean {
    return this.hasFlag(id, FLAG_PREEMPTS);
  }

  isPinned(id: usize): boolean {
    return this.hasFlag(id, FLAG_PINNED);
  }

  isUnreached(id: usize): boolean {
    return this.hasFlag(id, FLAG_UNREACHED);
  }

  isUnrun(id: usize): boolean {
    return this.hasFlag(id, FLAG_UNRUN);
  }

  isJsonArg(id: usize): boolean {
    return this.hasFlag(id, FLAG_JSON_ARG);
  }

  isBehindFirst(id: usize): boolean {
    return this.hasFlag(id, FLAG_BEHIND_FIRST);
  }

  narrowedFieldOf(id: usize): Type | undefined {
    return this.narrowedFields === undefined
      ? undefined
      : this.narrowedFields.get(id);
  }

  raiseOf(id: usize): Raise | undefined {
    return this.raises === undefined ? undefined : this.raises.get(id);
  }

  spelledOf(id: usize): Type | undefined {
    return this.spelled === undefined ? undefined : this.spelled.get(id);
  }

  boxedMemberOf(id: usize): DynType | undefined {
    return this.boxedMembers === undefined
      ? undefined
      : this.boxedMembers.get(id);
  }

  patternOf(id: usize): PatternInfo | undefined {
    return this.patterns === undefined ? undefined : this.patterns.get(id);
  }

  envOf(id: usize): HirEnv | undefined {
    return this.envs === undefined ? undefined : this.envs.get(id);
  }

  predicateOf(id: usize): Narrowing | undefined {
    return this.predicates === undefined ? undefined : this.predicates.get(id);
  }

  caughtOf(id: usize): Type | undefined {
    return this.caught === undefined ? undefined : this.caught.get(id);
  }

  newTargetOf(id: usize): boolean | string | undefined {
    return this.newTargets === undefined ? undefined : this.newTargets.get(id);
  }

  optionalCallableOf(id: usize): UnionType | undefined {
    return this.optionalCallables === undefined
      ? undefined
      : this.optionalCallables.get(id);
  }

  iteratorOf(id: usize): Expr | undefined {
    return this.iterators === undefined ? undefined : this.iterators.get(id);
  }

  jsEmptyTestOf(id: usize): [Expr, "null" | "undefined"] | undefined {
    return this.jsEmptyTests === undefined
      ? undefined
      : this.jsEmptyTests.get(id);
  }

  keptByOf(id: usize): Narrowing | undefined {
    return this.keptBy === undefined ? undefined : this.keptBy.get(id);
  }

  everyNarrowOf(id: usize): Type | undefined {
    return this.everyNarrows === undefined
      ? undefined
      : this.everyNarrows.get(id);
  }

  behindOfMatch(id: usize): usize | undefined {
    return this.behindOf === undefined ? undefined : this.behindOf.get(id);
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
      flags: 0,
      kids: [],
    });
    if (id !== 0 && !this.at.has(id)) this.at.set(id, i);
    return i;
  }

  setFlag(this: Mut<this>, id: usize, flag: u32): void {
    const at = this.placeOf(id);
    this.nodes[at]!.flags = this.nodes[at]!.flags | flag;
  }

  setNarrowedFields(this: Mut<this>, m: Map<usize, Type>): void {
    this.narrowedFields = m;
  }

  setRaises(this: Mut<this>, m: Map<usize, Raise>): void {
    this.raises = m;
  }

  setSpelled(this: Mut<this>, m: Map<usize, Type>): void {
    this.spelled = m;
  }

  setBoxedMembers(this: Mut<this>, m: Map<usize, DynType>): void {
    this.boxedMembers = m;
  }

  setPatterns(this: Mut<this>, m: Map<usize, PatternInfo>): void {
    this.patterns = m;
  }

  setEnvs(this: Mut<this>, m: Map<usize, HirEnv>): void {
    this.envs = m;
  }

  setPredicates(this: Mut<this>, m: Map<usize, Narrowing>): void {
    this.predicates = m;
  }

  setCaught(this: Mut<this>, m: Map<usize, Type>): void {
    this.caught = m;
  }

  setNewTargets(this: Mut<this>, m: Map<usize, boolean | string>): void {
    this.newTargets = m;
  }

  setOptionalCallables(this: Mut<this>, m: Map<usize, UnionType>): void {
    this.optionalCallables = m;
  }

  setIterators(this: Mut<this>, m: Map<usize, Expr>): void {
    this.iterators = m;
  }

  setJsEmptyTests(
    this: Mut<this>,
    m: Map<usize, [Expr, "null" | "undefined"]>,
  ): void {
    this.jsEmptyTests = m;
  }

  setKeptBy(this: Mut<this>, m: Map<usize, Narrowing>): void {
    this.keptBy = m;
  }

  setEveryNarrows(this: Mut<this>, m: Map<usize, Type>): void {
    this.everyNarrows = m;
  }

  setBehindOf(this: Mut<this>, m: Map<usize, usize>): void {
    this.behindOf = m;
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
  const setterIds = instance.setters.ids();
  hir.hasSetters = setterIds.length > 0;
  for (const n of setterIds) {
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
  for (const n of instance.consumes) hir.setFlag(n, FLAG_CONSUMES);
  for (const n of instance.copiesOut.ids()) hir.setFlag(n, FLAG_COPIES_OUT);
  if (instance.absent !== undefined)
    for (const n of instance.absent.ids()) hir.setFlag(n, FLAG_ABSENT);
  if (instance.lasting !== undefined)
    for (const n of instance.lasting) hir.setFlag(n, FLAG_LASTING);
  if (instance.refinedAs !== undefined)
    for (const n of instance.refinedAs.ids()) hir.setFlag(n, FLAG_REFINED_AS);
  if (instance.preempts !== undefined)
    for (const n of instance.preempts) hir.setFlag(n, FLAG_PREEMPTS);
  if (instance.pinned !== undefined)
    for (const n of instance.pinned) hir.setFlag(n, FLAG_PINNED);
  if (instance.unreached !== undefined)
    for (const n of instance.unreached.ids()) hir.setFlag(n, FLAG_UNREACHED);
  if (instance.unrun !== undefined)
    for (const n of instance.unrun.ids()) hir.setFlag(n, FLAG_UNRUN);
  if (instance.jsonArgs !== undefined)
    for (const n of instance.jsonArgs.ids()) hir.setFlag(n, FLAG_JSON_ARG);
  if (instance.behind !== undefined) {
    for (const n of instance.behind.firsts) hir.setFlag(n, FLAG_BEHIND_FIRST);
    if (instance.behind.of.size > 0) {
      let m = new Map<usize, usize>();
      for (const [k, v] of instance.behind.of) m.set(k, v);
      hir.setBehindOf(m);
    }
  }
  if (instance.narrowedFields !== undefined) {
    const ids = instance.narrowedFields.ids();
    if (ids.length > 0) {
      let m = new Map<usize, Type>();
      for (const n of ids) m.set(n, instance.narrowedFields.getById(n)!);
      hir.setNarrowedFields(m);
    }
  }
  const raiseIds = instance.raises.ids();
  if (raiseIds.length > 0) {
    let m = new Map<usize, Raise>();
    for (const n of raiseIds) m.set(n, instance.raises.getById(n)!);
    hir.setRaises(m);
  }
  if (instance.spelled !== undefined) {
    const ids = instance.spelled.ids();
    if (ids.length > 0) {
      let m = new Map<usize, Type>();
      for (const n of ids) m.set(n, instance.spelled.getById(n)!);
      hir.setSpelled(m);
    }
  }
  if (instance.boxedMembers !== undefined) {
    const ids = instance.boxedMembers.ids();
    if (ids.length > 0) {
      let m = new Map<usize, DynType>();
      for (const n of ids) m.set(n, instance.boxedMembers.getById(n)!);
      hir.setBoxedMembers(m);
    }
  }
  const patternIds = instance.patterns.ids();
  if (patternIds.length > 0) {
    let m = new Map<usize, PatternInfo>();
    for (const n of patternIds) m.set(n, instance.patterns.getById(n)!);
    hir.setPatterns(m);
  }
  if (instance.envs !== undefined) {
    const ids = instance.envs.ids();
    if (ids.length > 0) {
      let m = new Map<usize, HirEnv>();
      for (const n of ids) m.set(n, instance.envs.getById(n)!);
      hir.setEnvs(m);
    }
  }
  if (instance.predicates !== undefined) {
    const ids = instance.predicates.ids();
    if (ids.length > 0) {
      let m = new Map<usize, Narrowing>();
      for (const n of ids) m.set(n, instance.predicates.getById(n)!);
      hir.setPredicates(m);
    }
  }
  const caughtIds = instance.caught.ids();
  if (caughtIds.length > 0) {
    let m = new Map<usize, Type>();
    for (const n of caughtIds) m.set(n, instance.caught.getById(n)!);
    hir.setCaught(m);
  }
  if (instance.newTargets !== undefined) {
    const ids = instance.newTargets.ids();
    if (ids.length > 0) {
      let m = new Map<usize, boolean | string>();
      for (const n of ids) m.set(n, instance.newTargets.getById(n)!);
      hir.setNewTargets(m);
    }
  }
  if (instance.optionalCallables !== undefined) {
    const ids = instance.optionalCallables.ids();
    if (ids.length > 0) {
      let m = new Map<usize, UnionType>();
      for (const n of ids) m.set(n, instance.optionalCallables.getById(n)!);
      hir.setOptionalCallables(m);
    }
  }
  if (instance.iterators !== undefined) {
    const ids = instance.iterators.ids();
    if (ids.length > 0) {
      let m = new Map<usize, Expr>();
      for (const n of ids) m.set(n, instance.iterators.getById(n)!);
      hir.setIterators(m);
    }
  }
  if (instance.jsEmptyTests !== undefined) {
    const ids = instance.jsEmptyTests.ids();
    if (ids.length > 0) {
      let m = new Map<usize, [Expr, "null" | "undefined"]>();
      for (const n of ids) m.set(n, instance.jsEmptyTests.getById(n)!);
      hir.setJsEmptyTests(m);
    }
  }
  if (instance.keptBy !== undefined) {
    const ids = instance.keptBy.ids();
    if (ids.length > 0) {
      let m = new Map<usize, Narrowing>();
      for (const n of ids) m.set(n, instance.keptBy.getById(n)!);
      hir.setKeptBy(m);
    }
  }
  if (instance.everyNarrows !== undefined) {
    const ids = instance.everyNarrows.ids();
    if (ids.length > 0) {
      let m = new Map<usize, Type>();
      for (const n of ids) m.set(n, instance.everyNarrows.getById(n)!);
      hir.setEveryNarrows(m);
    }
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
