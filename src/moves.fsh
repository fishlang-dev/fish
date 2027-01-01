import { checkStack, type Tables } from "./compilation.fsh";
import assert from "std:assert";
import {
  bodyOf,
  type Arenas,
  type BodyId,
  type BorrowMarker,
  type BorrowMarkerKind,
  type DropKind,
  type DropPoint,
  type InstanceId,
  statementsOf,
  type LocalId,
  type Instance,
  type Local,
  type Body,
} from "./arenas.fsh";
import {
  catalogued,
  CompileError,
  copyFixes,
  copyNotes,
  noted,
  withFixes,
  type BorrowEvent,
  type Fix,
  type Note,
} from "./diag.fsh";
import { ENGLISH, message } from "./messages.fsh";
import { STD_BASE } from "./std.fsh";
import type {
  Declarator,
  Expr,
  ObjectProp,
  Param,
  Pattern,
  Span,
  Stmt,
  TypeNode,
} from "./parser.fsh";
import { walk } from "./nodes.fsh";
import { bindings } from "./match.fsh";
import { readsMade } from "./bodies.fsh";
import { rustClassOf } from "./rust.fsh";
import {
  ASYNC_DISPOSE,
  EMBEDDED,
  bare,
  isNumeric,
  readsFrom,
  redundantBang,
  type ClassType,
  type Field,
  type GeneratorType,
  type LateReads,
  type MapType,
  type ObjectType,
  type RefType,
  type Type,
  type Typing,
  type UnionType,
} from "./typing.fsh";
import { holdsNode, pausesHere, walkWhile, type AnyNode } from "./nodes.fsh";
import {
  choiceCopied,
  givesOne,
  hasFields,
  holdsAll,
  membersOf,
  needsDrop,
  PlaceFaults,
  Places,
  sharedPlace,
  soleOf,
  partOf,
  wrapped,
} from "./places.fsh";
import { startsWith } from "./sizes.fsh";
import type { Id } from "./ids.fsh";
import { indexText, MAP_CHANGES, PART, restSuffix } from "./context.fsh";

// Moves and borrows: a value that isn't Copy has one owner, so passing, assigning, storing or
// returning it hands it over, and the place it came from can't be used until it is assigned
// again. A place lent to a reference can't change or move while the reference may still be
// used, and one lent mutably can't be used at all. This walks a checked body in evaluation
// order, tracking which places have moved and which are lent.

// Where a place moved, the note explaining it, and the pass of each loop it moved on. A place
// is a local's id, or `this`, followed by a field path, like `3.inner.x`.
// A variable declared without a value is moved from the start, `unassigned`.
type MoveCall = { target: InstanceId; param: usize };
type MoveFix = {
  start: usize;
  end: usize;
  name: string;
  shorthand?: boolean;
  needsParens?: boolean;
  cloneable: boolean;
  call?: MoveCall;
};

type Move = {
  start: usize;
  end: usize;
  note: string;
  passes: Map<usize, usize>;
  unassigned?: boolean;
  // Whether another way here left the place where it was.
  maybe?: boolean;
  fix?: MoveFix;
  // Where the `finally` of a generator may throw as a loop over it is left, when only that leads
  // from the move to here.
  late?: Span;
};

/** @throws {CompileError} */
type MoveStep = () => void;

// A place lent to references: shared or mutable, where it was lent, and who holds it, the
// reference variables or, for an argument or receiver, the call it was lent to.
// A `for...of` loop lends its array for as long as it runs, as a call lends for its duration.
type Loan = {
  place: string;
  mutable: boolean;
  start: usize;
  end: usize;
  holders: Set<LocalId>;
  call?: string;
  callAt?: usize;
  loop?: boolean;
  guard?: boolean;
  // On a copy made for a loop or an await: the expression lent as it, whose copy codegen keeps in
  // the frame once a pause comes while the loan is live.
  keep?: usize;
  // On what a match's names hold of its own subject's loans where a paused frame moves the
  // reference with itself: in the subject the frame keeps, for names pointing into it, or in a
  // name bound by value.
  inSubject?: boolean;
  // On what a `yield` gave out, which its caller may keep for as long as it likes. No variable
  // holds it.
  yielded?: boolean;
  // On a `TEMPORARY` loan: holders that reached it through a field, call, container, or
  // non-element temporary, so reading a reference out of them keeps this loan.
  indirect?: Set<LocalId>;
};

// The places moved, and the loans made, on the way here, or null where control can't reach.
// Loans are keyed by where they were made.
type State = { moves: Map<string, Move>; loans: Map<f64, Loan> } | null;

// How a consuming use hands a value over: the catalog's key of the note saying so, then its
// arguments, each after ARG, with PLACE where the place goes, as it reads. A move keeps its note
// the same way, with the place filled in.
type Consumer = string;
const PLACE = "\u0001";
const ARG = "\u0003";

function consumer(key: string, args: string[]): Consumer {
  return [key, ...args].join(ARG);
}
// Begins and splits the key of a clone's shadow move: `fishc lint` asks whether the clone could
// have moved its variable instead, so a shadow stands where that move would, and a later use of
// the variable marks the clone as needed rather than failing.
const SHADOW = "\u0002";

// What names a place: a variable, `this`, a field, or a shorthand property naming a variable.
type Named = Expr | Extract<ObjectProp, { kind: "shorthand" }>;

// What an access does to a place.
type Access = "read" | "change" | "move" | "lend" | "lend mutably";

// What a nested function a call calls captures: lent for the call, and changed by it when
// `changes`, under its own key.
type CallCapture = { alias: LocalId; changes: boolean; key: f64 };
type CalleeLoan = { place: string; at: Spot; changes: boolean; key: f64 };

// Where a place is used, and how the source names it there, for a message about it.
// `node` is the expression used, by id.
type Spot = { start: usize; end: usize; shown: string; node?: usize };
// A place an expression lends a reference to, where, and whether mutably.
type Part = { place: string; at: Spot; mutable: boolean };
// A place a closure captures, where it first uses it, the variable, if not `this`, whether it
// changes it, and whether it holds it rather than borrowing it.
type Capture = {
  place: string;
  at: Spot;
  from?: LocalId;
  mutable: boolean;
  held: boolean;
};

// What keeps the references a target is given: `this`, or a variable holding references.
type Keeper = { self: boolean; owner?: LocalId };

// The array methods that change their array.
const ARRAY_CHANGES = new Set([
  "push",
  "pop",
  "sort",
  "shift",
  "unshift",
  "splice",
  "reverse",
  "fill",
  "copyWithin",
  "reserve",
  "shrinkToFit",
]);
// The array methods whose result, when it holds references, borrows what the array's elements
// point at, as an element read does.
// The first argument a copying array method puts in its result, past every argument when none.
function given(method: string): usize {
  return method === "concat"
    ? 0
    : method === "with"
      ? 1
      : method === "toSpliced"
        ? 2
        : 1 << 30;
}

// What a literal's elements, comparison operand, or switch discriminant are lent to while later
// operands or case tests run.
const NEW_OBJECT = "the new object";
const NEW_ARRAY = "the new array";
const COMPARING = "a comparison";
// What a place an assignment writes through is lent to while its value runs begins with this.
const ASSIGNING = "the assignment to ";
const SWITCHING = "a 'switch'";
const INDEXING = "the read of ";

// Returns a copy of `s` with temporary call loans for `callAt` removed.
function releaseCallFrom(s: Ref<State>, callAt: usize): State {
  let out = join(s, null);
  if (out === null) return null;
  let ended: f64[] = [];
  for (const [at, loan] of out.loans)
    if (
      loan.call !== undefined &&
      loan.callAt === callAt &&
      loan.holders.size === 0
    )
      ended.push(at);
  for (const at of ended) out.loans.delete(at);
  return out;
}

// Whether a closure may change what one of its captures is or points at.
function changesCaptured(of: Ref<Instance>, alias: LocalId): boolean {
  if (of.changed !== undefined && of.changed.has(alias)) return true;
  return of.lentOn !== undefined && of.lentOn.has(alias);
}

// The place an assignment used as a value leaves that value in, or the expression itself.
function storedIn(e: Ref<Expr>): Ref<Expr> {
  if (e.kind === "assign" && e.op === "=") return e.target;
  return e;
}

// Whether evaluating an expression may run more than reads: a call, a getter, a change or a pause.
function runs(instance: Ref<Instance>, e: Ref<Expr>): boolean {
  return holdsNode(
    { of: "expr", node: e },
    (n) =>
      pausesHere(n) ||
      (n.of === "expr" &&
        (n.node.kind === "call" ||
          n.node.kind === "new" ||
          n.node.kind === "assign" ||
          n.node.kind === "update" ||
          instance.calls.has(n.node))),
  );
}

// What an expression reads an element out of, through indexes, `!` and casts.
// The operand of a transparent wrapper (`!`, `as`, `satisfies`, `unsafe`), or undefined.
function unwrapTransparent<A extends Lifetime>(
  e: Ref<Named, A>,
): Ref<Expr, A> | undefined {
  if (e.kind === "nonNull") return e.expr;
  if (e.kind === "as") return e.expr;
  if (e.kind === "satisfies") return e.expr;
  if (e.kind === "unsafe") return e.expr;
  return undefined;
}

function isTransparent(e: Ref<Named>): boolean {
  return unwrapTransparent(e) !== undefined;
}

function readFrom<A extends Lifetime>(e: Ref<Expr, A>): Ref<Expr, A> {
  if (e.kind === "index") return readFrom(e.object);
  if (isTransparent(e)) return readFrom(readsFrom(e));
  return e;
}

// The array methods that store their arguments in the array.
const ARRAY_KEEPS = new Set(["push", "unshift", "fill", "splice"]);
const ARRAY_GIVES = new Set([
  "at",
  "find",
  "findLast",
  "shift",
  "filter",
  "slice",
  "concat",
  "toReversed",
  "toSorted",
  "toSpliced",
  "with",
  "splice",
  "flat",
  "clone",
  "map",
  "reduce",
  "reduceRight",
]);
// The array methods whose result may be what their callback gives back: a borrow of an element, or
// anything the callback captures.
const ARRAY_CALLBACKS = new Set(["map", "reduce", "reduceRight"]);
// Where the ids of the checker's own locals start: a loop's holder from here by where the loop
// starts, a holder gathering what it will hold from twice this by its own id, and `this`'s
// holder at three times this, above any variable's id. A holder of what a temporary borrows starts at
// five times this, by the expression that makes it.
const SYNTHETIC: usize = 1_000_000_000_000;
// Where the keys of the loans on what a choice gives begin, past those of a value's own parts.
const GIVEN: usize = 4096;
// A last use after every other, for what stays held to the end of the body.
const FOREVER: f64 = 1e300;
// The name of a temporary's holder, which no variable has.
const UNNAMED = "a temporary";
// The place a temporary or a copy stands for: a reference into one can't be returned.
const TEMPORARY = "temporary";
// Prefix for the slot a reference into a copy of what an Option or union holds points at, by
// where the copy is made.
const COPY = "copy ";
// The same for a copy made because the reference is to a wider type than the place is stored as.
const CONVERTED = "copy converted ";
// The same for the copy a name in a pattern points at, by the name's id: one for a part its value
// keeps nowhere as the type read.
const MATCHED = "copy matched ";
// Prefix for a fresh match subject's synthetic place: a borrowing binding of it can't outlive the match.
const MATCH_TEMP = "match ";
// Prefix for the place of a generator that gave out what may be a mutable reference: whoever holds that
// must let go of it before the generator is resumed.
const RESUMED = "resumed ";
// How far the key of a loan marked `inSubject` is from the key of the loan it was taken from: a
// fraction no other key's has.
const IN_SUBJECT: f64 = 1 / 32768;

// A `for...of` loop's span and its temporary iterable's, the key of the loan on it, and the
// loop's own variable, which goes with it.
type LoopTemp = {
  id: usize;
  key: f64;
  start: usize;
  end: usize;
  at: usize;
  to: usize;
  each: LocalId;
};

// A way out of a try that passes through its finally, and what the times it was taken had in
// common.
// A jump names its target by id and span.
type Exit = {
  kind: "raise" | "return" | "jump" | "cancel";
  target?: Site;
  which?: "break" | "continue";
  pause?: Pause;
  acc: State;
};
// An `await` or a `yield` a cancelled task or a dropped generator leaves from.
type Pause = { what: "await" | "yield"; start: usize; end: usize };
// A catch gathers the states raises reach it in; a finally, spanning its try, the ways out
// through it.
type Frame = {
  kind: "catch" | "finally";
  acc: State;
  start: usize;
  end: usize;
  exits: Exit[];
  // The variables a finally reads, or what runs after one that can jump out, as `goesOn` says.
  reads: Set<LocalId>;
  goesOn: boolean;
};
type Site = { id: usize; start: usize; end: usize };
type DropScope = {
  locals: LocalId[];
  start: usize;
  end: usize;
  jumpId?: usize;
  loopInit?: boolean;
};

// A loop over a generator whose `return()` may throw, at `late`, whether every way out runs it, as
// that of one owning the generator and of a `for await` does, and how many frames enclose it.
type Closing = {
  id: usize;
  start: usize;
  end: usize;
  owns: boolean;
  frames: usize;
  late: Span;
};

// What the checker logs is declared beside the error that carries a failed check's log out.
export type { BorrowEvent } from "./diag.fsh";

// Whether a parameter is written as a shared reference.
function sharedParam(p: Ref<Param>): boolean {
  return p.type !== undefined && p.type.kind === "ref" && p.type.name === "Ref";
}

/** @throws {CompileError} */
export function checkMoves<
  T extends Tables,
  B extends Body,
  I extends Instance,
>(
  tables: Mut<T>,
  f: Ref<B>,
  statements: Ref<Stmt[]>,
  instance: Ref<I>,
  origins: Origin[],
): {
  captures: Set<LocalId>;
  consumes: Set<usize>;
  keeps: boolean;
  preempts: Set<usize>;
  behind: Map<usize, usize>;
  moves: Set<usize>;
  drops: DropPoint[];
  borrows: BorrowMarker[];
  lentAcross: Set<usize>;
  pinned: Set<usize>;
  lasting: Set<usize>;
  lentOn: Set<string>;
  readsLate: LateReads | undefined;
} {
  let cx = new MoveCx<T, B, I>(tables, f, statements, instance);
  let checker = new MoveChecker<T, B, I>(cx, origins);
  checker.run(cx);
  if (checker.placeFaults.first !== undefined) throw checker.placeFaults.first;
  let drops: DropPoint[] = [];
  for (const d of checker.dropPoints.values())
    drops.push({ at: d.at, kind: d.kind, names: [...d.names] });
  let borrows: BorrowMarker[] = [];
  for (const [at, kind] of checker.borrowMarkers.entries())
    borrows.push({ at, kind });
  return {
    captures: checker.movedOut,
    consumes: checker.consumed,
    keeps: checker.keepsInThis,
    preempts: checker.preempts,
    behind: checker.behind,
    moves: checker.moveStarts,
    drops,
    borrows,
    lentAcross: checker.lentAcross,
    pinned: checker.pinned,
    lasting: checker.lasting,
    lentOn: checker.lentOn,
    readsLate: checker.readsLate,
  };
}

// Generic over its tables, body and instance, since a parameter of an object type stands for
// any type fitting it, and a field holding a mutable reference needs the exact type.
// What the move checker reads and lends from: the compilation's tables, and the body and
// instance it checks.
class MoveCx<T extends Tables, B extends Body, I extends Instance> {
  tables: Mut<T>;
  f: Ref<B>;
  // The body's statements, which the arena keeps apart from it.
  statements: Ref<Stmt[]>;
  instance: Ref<I>;

  constructor(
    tables: Mut<T>,
    f: Ref<B>,
    statements: Ref<Stmt[]>,
    instance: Ref<I>,
  ) {
    this.tables = tables;
    this.f = f;
    this.statements = statements;
    this.instance = instance;
  }
}

// The move checker's own state, kept apart from what it reads, which its methods are given, so a
// method can be passed a reference to one of its caller's values.
class MoveChecker<T extends Tables, B extends Body, I extends Instance> {
  origins: Origin[];
  // A place put into a `Ref<T> | null` is lent to the reference the Option holds.
  coercions: Map<usize, Type>;
  state: State = {
    moves: new Map<string, Move>(),
    loans: new Map<f64, Loan>(),
  };
  // The states `break` leaves to each statement, and `continue` takes back to each loop.
  exits = new Map<usize, State>();
  placeFaults = new PlaceFaults();
  // The catches and finallies enclosing the code being checked, innermost last: what the ways
  // into each had in common, and for a finally, its try and which ways out pass through it.
  frames: Frame[] = [];
  nexts = new Map<usize, State>();
  // The guards running now, by where each starts: a guard's loan lasts only while it runs, even
  // in a state an error carried out of it.
  guarding = new Set<usize>();
  // The bases of optional chains being walked, by node id, and the state each left behind: the
  // links after the base may not run.
  bases = new Set<usize>();
  afterBase = new Map<usize, State>();
  // What each `for...of` over an array reached through a reference holds while it runs.
  loopHolders = new Map<usize, LocalId>();
  // Where each `for...of` loop is, with the variables what it goes over is read from: each pass reads
  // on, though the loop names them once.
  loopReads = new Map<
    usize,
    { start: usize; end: usize; names: Set<LocalId> }
  >();
  // What each loop's holder loops over, as its type.
  loopsOver = new Map<LocalId, Type>();
  // While a pattern's names are gathered, whether its subject is read as a copy in new blocks.
  private remade = false;
  // How each match arm's block hands on what its `return`s give, as its match does.
  arms = new Map<usize, [Consumer | undefined, boolean]>();
  // The pass each enclosing loop is on.
  passes = new Map<usize, usize>();
  // Each loop checked so far, by id: its span and the keyword a message names it by.
  loopHeads = new Map<usize, { start: usize; end: usize; shown: string }>();
  last: Map<LocalId, f64>;
  // `last` leaving out a variable given a new value whole, which doesn't read what it held.
  reads: Map<LocalId, f64>;
  // Those read for more than a part of their own that holds no reference, found once a drop that
  // changes something asks: few bodies have one, and finding them asks about every member read.
  refsRead?: Set<LocalId>;
  byId = new Map<usize, LocalId>();
  // What `this` keeps stays held to the end of the body, and after it.
  kept: LocalId;
  // Stands for an `await` while what its future borrows is gathered, and whether that is under way:
  // the gathering is undone, and logs nothing.
  pausing: LocalId;
  gathering = false;
  // The expressions lent as copies to a future or a generator that runs across a pause, by node
  // id: a coroutine keeps each copy in its frame, as a paused one keeps no other slot.
  lentAcross = new Set<usize>();
  // The `yield`s something in use points into what the frame owns on the heap at.
  pinned = new Set<usize>();
  // In a coroutine, what each variable, loop or `await` was lent, by node id; and all that was lent
  // to one still used after a pause, or to what the body returns, yields or stores.
  lentTo = new Map<LocalId, Set<usize>>();
  lasting = new Set<usize>();
  // Of what an `await` or a generator's loop was lent, each expression that meets another type. The
  // frame has a buffer for it whether or not a copy turns out to be made, so codegen, which decides
  // that, always has one to put it in.
  meetsOther = new Set<usize>();
  leaving = false;
  // The last expression lent as a copy of what its wrappers read.
  copyOf: usize | undefined = undefined;
  // In a closure, each place lent mutably, a copied mutable reference's included.
  lentOn = new Set<string>();
  // The enclosing call argument currently being evaluated, for borrow-preferring diagnostics.
  callArg: { target: InstanceId; param: usize; argId: usize } | undefined =
    undefined;
  // The captures of this closure that a closure made in it moves into itself, and the places
  // whose values are moved out, by node id.
  movedOut = new Set<LocalId>();
  consumed = new Set<usize>();
  // Where each use that moves a value out of its place starts, copied or not.
  moveStarts = new Set<usize>();
  // Where live owned locals are dropped, keyed so loop re-checks update in place.
  dropPoints = new Map<string, DropPoint>();
  // How each non-Copy call argument is passed, keyed by argument start so loop re-checks update.
  borrowMarkers = new Map<usize, BorrowMarkerKind>();
  private dropScopes: DropScope[] = [];
  // What handing a value over does to each expression it is read through, by node id: the place
  // it leaves empty, and those it copies out of, which stay whole.
  emptying = new Set<usize>();
  copied = new Set<usize>();
  // Whether the body stores a value holding references into `this`.
  keepsInThis = false;
  // The places, below a variable, that hold a shared reference: what is reached through one lives
  // where it points, not in the variable, so it outlives the variable.
  sharedRefs = new Set<string>();
  // An async function's loops whose back-edges lend nothing, so a task may stop there.
  preempts = new Set<usize>();
  // Set when a `finally` a generator can be dropped inside reads what it borrows.
  readsLate: LateReads | undefined = undefined;
  // The matches, by id, in whose arms a loop may stop as far as their statement goes, with the first
  // value it gave before each, if any; and how many of the matches being checked are not, whose
  // statement has values under way that a stop would lose.
  leading = new Set<usize>();
  behind = new Map<usize, usize>();
  midway: usize = 0;
  // How many `finally` blocks enclose the statement being checked.
  finalizing: usize = 0;
  // Active fresh `match` expressions whose temporary subject is dropped when the match ends.
  matchTemps: {
    place: string;
    start: usize;
    end: usize;
    by: "match" | "if";
  }[] = [];
  // Where each such subject was dropped, and by which statement, once it has been checked.
  subjects = new Map<string, { end: usize; by: "match" | "if" }>();
  // Where each variable is declared, and those whose drop runs a disposer, or a `finally` a
  // generator stopped inside, that can read through the references they hold.
  born = new Map<LocalId, usize>();
  disposers = new Set<LocalId>();
  // Those of them whose drop may change what a `Mut` they hold refers to, and the holders of the
  // generators loops took whose drop may.
  changers = new Set<LocalId>();
  // The holders of what temporaries whose drop may read it borrow, by the expression making each,
  // and those of the temporaries made so far and not dropped yet, which go at their statement's end.
  temporaries = new Map<usize, LocalId>();
  undroppedTemporaries: LocalId[] = [];
  // The expression making each temporary and those written in it, by id: the offsets of the nodes a
  // macro made don't tell what is written in what.
  temporaryNodes: Map<LocalId, Set<usize>> = new Map<LocalId, Set<usize>>();
  // When each variable was last declared, once the statement declaring it has dropped its
  // temporaries, and when each temporary was made, counted up; drops run in the reverse order.
  declaredAt: Map<LocalId, usize> = new Map<LocalId, usize>();
  declaredSoFar: usize = 0;
  // The names patterns bind, by where.
  matched = new Map<LocalId, usize>();
  // The `await using` bindings that hold references, whose disposer is awaited at the end of their
  // scope, or before a jump out of it.
  awaitUsing = new Set<LocalId>();
  // The names pointing into a subject a paused match keeps, and what took a copy of one, with the
  // type they point at: the subject stays put, so a copy of such a pointer may go anywhere.
  pointers = new Map<LocalId, Type>();
  // Whether the body is a generator whose frame moves the references it holds into itself when
  // it resumes somewhere else, once `relocates` has looked.
  relocating: boolean | undefined = undefined;
  // Each `for...of` loop being checked, whose temporary iterable is dropped as control leaves it.
  loopTemps: LoopTemp[] = [];
  // Depth of `hold` calls passing through a call result, container, or loop iterable, where a
  // `TEMPORARY` loan is inherited indirectly rather than as a direct alias of a loop element.
  indirectHold: usize = 0;
  // The loops around the statement being checked over a generator whose `return()` may throw, which a
  // `break` runs, and any other way out of a loop that owns it or a `for await` one.
  closing: Closing[] = [];
  // Where each loan a closure takes by borrowing a variable starts: its environment points at the
  // variable itself, even one holding a reference.
  slotLoans = new Set<usize>();
  // Where each loan of a place lent whole, as a reference to the `Ref<T> | null` it keeps, starts.
  wholeLoans = new Set<usize>();
  // The holders of loops running a generator they own, which keeps what it borrows where no
  // resume of the frame reaches; true for a loop written as `yield*`.
  generatorLoops = new Map<LocalId, boolean>();
  // Whether a generator has given a variable what may be a mutable reference.
  givesMut = false;
  // Memoized inner-loop outcomes keyed by loop node id, for nested loops re-entered with the
  // same entry state.
  loopMemo = new Map<usize, { entry: State; left: State; quiet: boolean }>();
  loopActive: usize[] = [];
  loopEscaped = new Set<usize>();

  constructor(cx: Mut<MoveCx<T, B, I>>, origins: Origin[]) {
    const instance = cx.instance;
    let coercions = new Map<usize, Type>();
    for (const at of instance.coercions.ids()) {
      const to = instance.coercions.getById(at)!;
      const ref = cx.tables.typing.optionRef(to);
      const from = instance.types.getById(at);
      const fromRef =
        from !== undefined &&
        typeof from !== "string" &&
        cx.tables.typing.kindOf(from) === "ref";
      let given: Type = to;
      if (
        ref !== undefined &&
        from !== undefined &&
        from !== "null" &&
        cx.tables.typing.optionRef(from) === undefined &&
        !fromRef
      )
        given = ref;
      coercions.set(at, given);
    }
    const f = cx.f;
    const uses = lastUses(cx.tables, cx.statements, instance);
    let last = uses.last;
    this.reads = uses.reads;
    let born = uses.born;
    for (const p of f.params) {
      const param = instance.locals.getById(p.id);
      if (param !== undefined) born.set(param, p.start);
    }
    let disposers = new Set<LocalId>();
    for (const local of born.keys())
      if (
        uses.awaited.has(local) ||
        cx.tables.typing.readsWhenDropped(cx.tables.arenas.localOf(local).type)
      )
        disposers.add(local);
    let changers = new Set<LocalId>();
    for (const local of disposers)
      if (
        cx.tables.typing.changesWhenDropped(
          cx.tables.arenas.localOf(local).type,
        )
      )
        changers.add(local);
    this.changers = changers;
    this.born = born;
    this.disposers = disposers;
    this.matched = uses.matched;
    this.awaitUsing = uses.awaited;
    const kept = cx.tables.arenas.addLocal({
      name: "this",
      type: "void",
      mutable: false,
      param: false,
      id: SYNTHETIC * 3,
    }).localId;
    last.set(kept, FOREVER);
    this.pausing = cx.tables.arenas.addLocal({
      name: "await",
      type: "void",
      mutable: false,
      param: false,
      id: SYNTHETIC * 4,
    }).localId;
    this.origins = origins;
    this.coercions = coercions;
    this.last = last;
    this.kept = kept;
    for (const l of instance.locals.values()) {
      this.byId.set(cx.tables.arenas.localOf(l).id, l);
    }
  }

  /** @throws {CompileError} */
  run(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>): void {
    // A reference parameter holds a borrow its caller made, of something outside this function.
    const f = cx.f;
    this.pushDropScope(cx, f.start, f.end);
    for (let i: usize = 0; i < f.params.length; i++) {
      const p: Ref<Param> = f.params[i]!;
      const id = this.localAt(cx, p);
      if (id === undefined) continue;
      this.declare(id);
      this.addDropLocal(cx, id);
      const type = cx.tables.arenas.localOf(id).type;
      if (!cx.tables.typing.holdsRef(type) || this.state === null) continue;
      const mutable =
        this.isRef(cx, type) && cx.tables.typing.rec(type).mutable;
      this.state.loans.set(-1 - (i as f64), {
        place: `param ${i}`,
        mutable,
        start: p.start,
        end: p.end,
        holders: new Set([id]),
      });
    }
    const statements = cx.statements;
    this.statementsInScope(cx, statements);
    this.popDropScope(cx, f.end);
    this.mutParams(cx);
  }

  private isDroppableLocal(cx: Ref<MoveCx<T, B, I>>, l: LocalId): boolean {
    if (this.forTemporary(cx, l)) return false;
    const local = cx.tables.arenas.localOf(l);
    if (!/^[A-Za-z_$][\w$]*$/.test(local.name)) return false;
    const type = local.type;
    return !cx.tables.typing.isCopy(type) && needsDrop(cx.tables.typing, type);
  }

  private pushDropScope(
    this: Mut<this>,
    cx: Ref<MoveCx<T, B, I>>,
    start: usize,
    end: usize,
    jumpId?: usize,
    loopInit?: boolean,
  ): void {
    if (cx.tables.session.plain === true) return;
    this.dropScopes.push({ locals: [], start, end, jumpId, loopInit });
  }

  private addDropLocal(
    this: Mut<this>,
    cx: Ref<MoveCx<T, B, I>>,
    l: LocalId,
  ): void {
    if (cx.tables.session.plain === true || this.dropScopes.length === 0)
      return;
    const idx = this.dropScopes.length - 1;
    if (!this.dropScopes[idx]!.locals.includes(l))
      this.dropScopes[idx]!.locals.push(l);
  }

  private recordDropList(
    this: Mut<this>,
    cx: Ref<MoveCx<T, B, I>>,
    key: string,
    at: usize,
    kind: DropKind,
    locals: Ref<LocalId[]>,
  ): void {
    if (cx.tables.session.plain === true) return;
    let names: string[] = [];
    for (let i = locals.length; i > 0; i--) {
      const l = locals[i - 1]!;
      if (!this.isDroppableLocal(cx, l) || !this.undropped(cx, l)) continue;
      const name = cx.tables.arenas.localOf(l).name;
      if (!names.includes(name)) names.push(name);
    }
    if (names.length > 0) this.dropPoints.set(key, { at, kind, names });
    else this.dropPoints.delete(key);
  }

  private popDropScope(
    this: Mut<this>,
    cx: Ref<MoveCx<T, B, I>>,
    at: usize,
  ): void {
    if (cx.tables.session.plain === true || this.dropScopes.length === 0)
      return;
    const scope = this.dropScopes.pop()!;
    this.recordDropList(
      cx,
      `scope:${scope.start}:${scope.end}:${this.dropScopes.length}`,
      at,
      "scope",
      scope.locals,
    );
  }

  private recordExitDrops(
    this: Mut<this>,
    cx: Ref<MoveCx<T, B, I>>,
    at: usize,
    kind: DropKind,
    fromIndex: usize,
  ): void {
    if (cx.tables.session.plain === true) return;
    let locals: LocalId[] = [];
    for (let i = fromIndex; i < this.dropScopes.length; i++) {
      const scope: Ref<DropScope> = this.dropScopes[i]!;
      for (const l of scope.locals) locals.push(l);
    }
    this.recordDropList(cx, `exit:${at}:${kind}`, at, kind, locals);
  }

  private recordThrowDrops(
    this: Mut<this>,
    cx: Ref<MoveCx<T, B, I>>,
    at: usize,
  ): void {
    if (cx.tables.session.plain === true) return;
    let fromIndex: usize = 0;
    for (let i = this.frames.length; i > 0; i--) {
      const frame: Ref<Frame> = this.frames[i - 1]!;
      if (frame.kind !== "catch") continue;
      fromIndex = this.dropScopes.length;
      for (let j = this.dropScopes.length; j > 0; j--) {
        const scope: Ref<DropScope> = this.dropScopes[j - 1]!;
        if (scope.start >= frame.start && scope.end <= frame.end)
          fromIndex = j - 1;
        else break;
      }
      break;
    }
    this.recordExitDrops(cx, at, "throw", fromIndex);
  }

  private recordJumpDrops(
    this: Mut<this>,
    cx: Ref<MoveCx<T, B, I>>,
    at: usize,
    which: "break" | "continue",
    targetId: usize,
    kind: DropKind = which,
  ): void {
    if (cx.tables.session.plain === true) return;
    let fromIndex: usize = this.dropScopes.length;
    let matched = false;
    for (let i = this.dropScopes.length; i > 0; i--) {
      const scope: Ref<DropScope> = this.dropScopes[i - 1]!;
      if (scope.jumpId === targetId) {
        if (which === "continue" && scope.loopInit === true) break;
        matched = true;
        fromIndex = i - 1;
        if (which === "continue") break;
      } else if (matched) {
        break;
      } else {
        fromIndex = i - 1;
      }
    }
    if (matched) this.recordExitDrops(cx, at, kind, fromIndex);
  }

  // Each parameter written `Mut<T>`, for `fishc lint`, needed when the body changes through it.
  mutParams(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>): void {
    if (cx.tables.session.ownership === undefined) return;
    const f = cx.f;
    for (const p of f.params) {
      const written: Ref<TypeNode | undefined> = p.type;
      if (
        written === undefined ||
        written.kind !== "ref" ||
        written.name !== "Mut" ||
        p.start >= STD_BASE ||
        p.pattern.kind !== "ident"
      )
        continue;
      const id = this.localAt(cx, p);
      cx.tables.session.ownership.params.set(written.start, written.end);
      if (id === undefined || cx.tables.session.ownership.changed.has(id))
        cx.tables.session.ownership.needed.add(written.start);
    }
  }

  // The variable at the root of a place.
  rootLocal(cx: Mut<MoveCx<T, B, I>>, e: Ref<Named>): LocalId | undefined {
    // What `pop` took out of an array of references is rooted where the array is.
    if (
      e.kind === "nonNull" &&
      e.expr.kind === "call" &&
      e.expr.callee.kind === "member" &&
      this.popsRef(cx, e.expr)
    )
      return this.rootLocal(cx, e.expr.callee.object);
    if (e.kind === "call" && e.callee.kind === "member" && this.popsRef(cx, e))
      return this.rootLocal(cx, e.callee.object);
    const inner = unwrapTransparent(e);
    if (
      inner !== undefined &&
      projection(cx.tables.typing, cx.instance, this.coercions, e)
    )
      return this.rootLocal(cx, inner);
    if (e.kind === "member" || e.kind === "index")
      return this.rootLocal(cx, e.object);
    // An assignment read as a value is rooted where the owned place it stored into is, as `key` names it.
    if (e.kind === "assign" && e.op === "=" && !this.repointed(cx, e.target))
      return this.rootLocal(cx, e.target);
    return cx.instance.locals.getById(e.id);
  }

  // Whether `this` is at the root of a place.
  rootIsThis(cx: Mut<MoveCx<T, B, I>>, e: Ref<Named>): boolean {
    const inner = unwrapTransparent(e);
    if (
      inner !== undefined &&
      projection(cx.tables.typing, cx.instance, this.coercions, e)
    )
      return this.rootIsThis(cx, inner);
    if (e.kind === "member" || e.kind === "index")
      return this.rootIsThis(cx, e.object);
    if (e.kind === "assign" && e.op === "=" && !this.repointed(cx, e.target))
      return this.rootIsThis(cx, e.target);
    return e.kind === "this" || e.kind === "super";
  }

  // The place at the root of a place, and where it is named.
  rootPlace(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Named>,
  ): { place: string | undefined; at: Spot } {
    const inner = unwrapTransparent(e);
    if (
      inner !== undefined &&
      projection(cx.tables.typing, cx.instance, this.coercions, e)
    )
      return this.rootPlace(cx, inner);
    if (e.kind === "member" || e.kind === "index")
      return this.rootPlace(cx, e.object);
    return { place: this.key(cx, e), at: this.spot(cx, e) };
  }

  // Whether a value, through its projections, is one JS gives anew at each use.
  copiedOut(cx: Mut<MoveCx<T, B, I>>, e: Ref<Expr>): boolean {
    const inner = unwrapTransparent(e);
    if (
      inner !== undefined &&
      projection(cx.tables.typing, cx.instance, this.coercions, e)
    )
      return this.copiedOut(cx, inner);
    return cx.instance.copiesOut.has(e);
  }

  // `fromCall` of the place a value a call gave is read from, through its fields, elements and
  // projections, or whether a reference a value made in place holds is on the way; and `hold` and
  // `lentInto` of it.
  fromCallProjected(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
  ): boolean {
    const inner = unwrapTransparent(e);
    if (inner !== undefined && this.unwraps(cx, e))
      return this.fromCallProjected(cx, inner);
    if (
      (e.kind === "member" && !cx.instance.calls.has(e)) ||
      e.kind === "index"
    )
      return this.fromCallProjected(cx, e.object) || this.readsHeldRef(cx, e);
    if (e.kind === "nonNull" || e.kind === "as")
      return this.fromCallProjected(cx, e.expr);
    return this.fromCall(cx, e);
  }

  // Whether a field or element read out of a value with no place, as a literal has none, is or
  // holds a reference that value holds.
  private readsHeldRef(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Extract<Expr, { kind: "member" | "index" }>>,
  ): boolean {
    if (this.key(cx, e) !== undefined) return false;
    const whole = cx.instance.types.get(e.object);
    if (whole === undefined || !cx.tables.typing.holdsRef(whole)) return false;
    if (e.kind === "index" || e.optional) return true;
    const stored = this.storedType(cx, e);
    return stored !== undefined && cx.tables.typing.holdsRef(stored);
  }

  /** @throws {CompileError} */
  holdProjected(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    holder: LocalId,
    e: Ref<Expr>,
  ): void {
    const inner = unwrapTransparent(e);
    if (inner !== undefined && this.unwraps(cx, e)) {
      this.holdProjected(cx, holder, inner);
      return;
    }
    if (
      (e.kind === "member" && !cx.instance.calls.has(e)) ||
      e.kind === "index"
    ) {
      this.holdProjected(cx, holder, e.object);
      return;
    }
    if (e.kind === "nonNull" || e.kind === "as") {
      this.holdProjected(cx, holder, e.expr);
      return;
    }
    this.hold(cx, holder, e);
  }

  lentProjected(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    out: Mut<Part[]>,
  ): void {
    const inner = unwrapTransparent(e);
    if (inner !== undefined && this.unwraps(cx, e)) {
      this.lentProjected(cx, inner, out);
      return;
    }
    if (
      (e.kind === "member" && !cx.instance.calls.has(e)) ||
      e.kind === "index"
    ) {
      this.lentProjected(cx, e.object, out);
      return;
    }
    if (e.kind === "nonNull" || e.kind === "as") {
      this.lentProjected(cx, e.expr, out);
      return;
    }
    this.lentInto(cx, e, out);
  }

  // The local a name, declaration, parameter or shorthand property refers to.
  localAt(cx: Ref<MoveCx<T, B, I>>, n: Ref<Id>): LocalId | undefined {
    return cx.instance.locals.getById(n.id);
  }
  isRef(cx: Ref<MoveCx<T, B, I>>, t: Type): t is RefType {
    return typeof t !== "string" && cx.tables.typing.kindOf(t) === "ref";
  }
  isUnion(cx: Ref<MoveCx<T, B, I>>, t: Type): t is UnionType {
    return typeof t !== "string" && cx.tables.typing.kindOf(t) === "union";
  }
  // Whether a type is a union, or a type parameter this instance reads as one.
  readsUnion(cx: Mut<MoveCx<T, B, I>>, t: Type): boolean {
    const low = cx.tables.typing.lower(t);
    return this.isUnion(cx, low);
  }
  // What a reference refers to, or the type itself.
  deref(cx: Ref<MoveCx<T, B, I>>, t: Type): Type {
    return this.isRef(cx, t) ? cx.tables.typing.rec(t).to : t;
  }
  // The record of a type that isn't a primitive.
  record(cx: Ref<MoveCx<T, B, I>>, t: Type | undefined) {
    return t === undefined || typeof t === "string"
      ? undefined
      : cx.tables.typing.rec(t);
  }

  // The reference variables declared anywhere inside a statement.
  inside(cx: Ref<MoveCx<T, B, I>>, s: Ref<Stmt>): LocalId[] {
    let out: LocalId[] = [];
    this.declaredIn(cx, s, out, true);
    return out;
  }

  // The variables declared anywhere inside a statement, or only the reference ones, added to
  // `out`. A catch's parameter counts unless only references do.
  declaredIn(
    cx: Ref<MoveCx<T, B, I>>,
    s: Ref<Stmt>,
    out: Mut<LocalId[]>,
    refs: boolean,
  ): void {
    switch (s.kind) {
      case "let": {
        const id = this.localAt(cx, s)!;
        if (
          !refs ||
          cx.tables.typing.holdsRef(cx.tables.arenas.localOf(id).type)
        )
          out.push(id);
        return;
      }
      case "if":
        for (const x of s.then) this.declaredIn(cx, x, out, refs);
        if (s.else !== undefined)
          for (const x of s.else) this.declaredIn(cx, x, out, refs);
        return;
      case "block":
      case "comptime":
      case "unsafe":
      case "while":
      case "doWhile":
        for (const x of s.body) this.declaredIn(cx, x, out, refs);
        return;
      case "for":
        if (s.init !== undefined) this.declaredIn(cx, s.init, out, refs);
        for (const x of s.body) this.declaredIn(cx, x, out, refs);
        return;
      case "forOf": {
        const each = cx.instance.locals.getById(s.left.id)!;
        if (
          !refs ||
          cx.tables.typing.holdsRef(cx.tables.arenas.localOf(each).type)
        )
          out.push(each);
        for (const x of s.body) this.declaredIn(cx, x, out, refs);
        return;
      }
      case "labeled":
        this.declaredIn(cx, s.body, out, refs);
        return;
      case "switch":
        for (const c of s.cases)
          for (const x of c.body) this.declaredIn(cx, x, out, refs);
        return;
      case "try": {
        for (const x of s.block) this.declaredIn(cx, x, out, refs);
        const caught = s.param !== undefined ? this.localAt(cx, s) : undefined;
        if (
          caught !== undefined &&
          (!refs ||
            cx.tables.typing.holdsRef(cx.tables.arenas.localOf(caught).type))
        )
          out.push(caught);
        if (s.handler !== undefined)
          for (const x of s.handler) this.declaredIn(cx, x, out, refs);
        if (s.finalizer !== undefined)
          for (const x of s.finalizer) this.declaredIn(cx, x, out, refs);
        return;
      }
      default:
        return;
    }
  }

  // A reference declared in a list of statements lets go of what it holds as the list ends.
  /** @throws {CompileError} */
  statements(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    list: Ref<Stmt[]>,
    end?: usize,
  ): void {
    const scopeStart = list.length > 0 ? list[0]!.start : 0;
    const scopeEnd = end ?? (list.length > 0 ? list[list.length - 1]!.end : 0);
    this.pushDropScope(cx, scopeStart, scopeEnd);
    this.statementsInScope(cx, list);
    this.popDropScope(cx, scopeEnd);
  }

  /** @throws {CompileError} */
  private statementsInScope(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    list: Ref<Stmt[]>,
  ): void {
    for (let i: usize = 0; i < list.length; i++) {
      this.statement(cx, list[i]!);
    }
    this.ended(cx, list);
    for (const s of list) {
      if (s.kind !== "let") continue;
      const id = this.localAt(cx, s)!;
      if (cx.tables.typing.holdsRef(cx.tables.arenas.localOf(id).type))
        this.release(cx, id);
    }
  }

  // A list's own variables end with it, so a borrow of one still held by a variable from outside
  // the list, and used after it, would point at a dropped value.
  /** @throws {CompileError} */
  ended(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>, list: Ref<Stmt[]>): void {
    if (list.length === 0) return;
    let gone: LocalId[] = [];
    for (const s of list) if (s.kind === "let") gone.push(this.localAt(cx, s)!);
    this.dropped(cx, gone, list[list.length - 1]!.end);
  }

  // The names of a pattern that borrow a copy of a part rather than the part where it lives. `split`
  // is set where the value tested is some members of a wider union, whose members have their places
  // but which together have none, and `copied` inside a part that is a copy itself.
  private copiedNames(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    p: Ref<Pattern>,
    split: boolean,
    copied: boolean,
    out: Mut<LocalId[]>,
  ): void {
    const info = cx.instance.patterns.getById(p.id);
    if (info === undefined) return;
    switch (info.kind) {
      case "any": {
        const local = cx.instance.locals.getById(p.id);
        if (local === undefined || !(split || copied || this.remade)) return;
        // A part that is a reference is held as it is.
        const type = cx.tables.arenas.localOf(local).type;
        if (this.isRef(cx, type) && type !== info.type) out.push(local);
        return;
      }
      case "or":
        for (const alt of info.alternatives)
          this.copiedNames(cx, alt, split, copied, out);
        return;
      case "at":
        this.copiedNames(cx, info.pattern, split, copied, out);
        this.copiedNames(cx, info.target, split, copied, out);
        return;
      case "some": {
        const r = this.record(cx, info.type);
        const several = r?.kind === "union" && r.members.length !== 2;
        this.copiedNames(cx, info.arg, false, copied || several, out);
        return;
      }
      case "typed":
        if (info.inner === info.type)
          this.copiedNames(cx, info.arg, split, copied, out);
        else
          this.copiedNames(
            cx,
            info.arg,
            false,
            copied || info.held.length !== 1,
            out,
          );
        return;
      case "object": {
        // Several shapes have a place for a field they all store as one type, and a shape in a block
        // has its own. A type parameter's shape is known in each instance, which is checked again,
        // and may be a union.
        let within = copied || info.shapes.length !== 1;
        let holder: Type | undefined = undefined;
        if (info.shapes.length === 1) {
          const shape = cx.tables.typing.lower(info.shapes[0]!);
          const r = this.record(cx, shape);
          const of = r?.kind === "recursive" ? r.of : shape;
          const fields = hasFields(cx.tables.typing, of);
          if (r?.kind === "recursive") within = !fields;
          else if (r?.kind === "union") within = true;
          if (fields && !within) holder = of;
        }
        const shapes: Type[] = info.shapes.map((s) =>
          cx.tables.typing.lower(s),
        );
        const union = cx.tables.typing.unionType(shapes);
        for (const [key, sub, type] of info.fields) {
          const stored =
            holder !== undefined && typeof holder !== "string"
              ? cx.tables.typing.field(holder, key)?.type
              : copied
                ? undefined
                : sharedPlace(cx.tables.typing, union, key);
          if (stored !== undefined)
            this.storedNames(cx, sub, stored, type, out);
          else this.copiedNames(cx, sub, false, within, out);
        }
        if (info.rest !== undefined)
          this.copiedNames(cx, info.rest[0], false, true, out);
        return;
      }
      case "array":
        for (const item of info.items)
          this.copiedNames(cx, item, false, false, out);
        return;
      case "variant":
        for (const arg of info.args)
          this.copiedNames(cx, arg, false, split || copied, out);
        return;
      default:
        return;
    }
  }

  // The names that borrow a copy in a pattern meeting a part read as `type` in a place holding a
  // `held`, which a type argument may store with more in it. Codegen's `bindStored` finds the parts
  // stored as they are read in that place, and copies any other.
  private storedNames(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    p: Ref<Pattern>,
    held: Type,
    type: Type,
    out: Mut<LocalId[]>,
  ): void {
    const info = cx.instance.patterns.getById(p.id);
    if (info === undefined) return;
    const stored = cx.tables.typing.lower(held);
    const read = cx.tables.typing.lower(type);
    const matched = cx.tables.typing.lower(info.type);
    if (stored === read) {
      this.copiedNames(cx, p, false, false, out);
      return;
    }
    if (
      info.kind === "object" &&
      typeof stored !== "string" &&
      hasFields(cx.tables.typing, stored) &&
      hasFields(cx.tables.typing, read)
    ) {
      for (const [key, sub, part] of info.fields) {
        const field = cx.tables.typing.field(stored, key);
        if (field !== undefined)
          this.storedNames(cx, sub, field.type, part, out);
      }
      return;
    }
    if (
      info.kind === "some" &&
      soleOf(cx.tables.typing, matched) !== undefined
    ) {
      const sole = soleOf(cx.tables.typing, stored);
      if (sole !== undefined) {
        const inner = cx.tables.typing.unfold(sole);
        this.storedNames(cx, info.arg, inner, info.inner, out);
        return;
      }
    }
    const apart =
      info.kind !== "any" || !startsWith(cx.tables.typing, stored, read);
    this.copiedNames(cx, p, false, apart, out);
  }

  // Whether a value tested is read as several members of the wider union its place holds.
  private splitsUnion(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
  ): boolean {
    const read = cx.instance.types.get(e);
    if (read === undefined) return false;
    const held = this.deref(cx, read);
    if (!this.readsUnion(cx, held)) return false;
    if (e.kind === "nonNull" || e.kind === "as") return this.unwrapsCopy(cx, e);
    const local = e.kind === "ident" ? this.localAt(cx, e) : undefined;
    if (local === undefined) return !this.readAsStored(cx, e);
    const declared = cx.tables.arenas.localOf(local).type;
    const whole = cx.tables.typing.unfold(this.deref(cx, declared));
    const part = cx.tables.typing.unfold(this.deref(cx, read));
    return cx.tables.typing.lower(whole) !== cx.tables.typing.lower(part);
  }

  // Whether a value tested has no place at all: one read through `?.`, or as several members by an
  // `as`, by a `!` on such a read, or out of a holder that is itself one of several types.
  private readNowhere(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
  ): boolean {
    if (this.chained(e)) return true;
    const split = this.splitsUnion(cx, e);
    if (e.kind === "nonNull")
      return this.splitsUnion(cx, e.expr) || this.readNowhere(cx, e.expr);
    if (!split) return false;
    if (e.kind === "as") return true;
    // Codegen finds the members read where the whole union is only when it holds each of them
    // and no other read as one of them.
    const own = e.kind === "ident" ? this.localAt(cx, e) : undefined;
    const whole =
      own !== undefined
        ? cx.tables.arenas.localOf(own).type
        : this.storedType(cx, e);
    const read = cx.instance.types.get(e);
    if (whole !== undefined && read !== undefined) {
      const [held, given] = [this.deref(cx, whole), this.deref(cx, read)];
      if (!holdsAll(cx.tables.typing, held, given)) return true;
    }
    if (e.kind !== "member") return false;
    const local =
      e.object.kind === "ident" ? this.localAt(cx, e.object) : undefined;
    const within =
      local !== undefined
        ? cx.tables.arenas.localOf(local).type
        : (this.storedType(cx, e.object) ?? cx.instance.types.get(e.object));
    if (within === undefined) return true;
    const holder = cx.tables.typing.unfold(this.deref(cx, within));
    const kind = this.record(cx, holder)?.kind;
    // A type parameter's holder is known in each instance, which is checked again.
    return kind !== "object" && kind !== "class" && kind !== "param";
  }

  // Whether a path has a link read through `?.`.
  private chained(this: Ref<this>, e: Ref<Expr>): boolean {
    if (e.kind === "member" || e.kind === "index")
      return e.optional || this.chained(e.object);
    if (e.kind === "nonNull" || e.kind === "as") return this.chained(e.expr);
    return false;
  }

  // Each name of a pattern that points at a copy of a part of `e` holds a loan on that copy, which
  // the next run of the pattern fills again. What an array holds is reached through the copy where
  // it is, so a reference to that holds no such loan.
  /** @throws {CompileError} */
  private holdCopies(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    p: Ref<Pattern>,
    e: Ref<Expr>,
  ): void {
    let copied: LocalId[] = [];
    const split = this.splitsUnion(cx, e);
    const nowhere = this.readNowhere(cx, e);
    // A copy in new blocks holds every part, an array's elements too.
    this.remade = this.inRemade(cx, e);
    const into = this.remade ? CONVERTED : MATCHED;
    this.copiedNames(cx, p, split, nowhere, copied);
    this.remade = false;
    for (const name of copied) {
      if (this.state === null) return;
      const id = cx.tables.arenas.localOf(name).id;
      const key = -(id as f64) - 1_000_000.25;
      const had = this.state.loans.get(key);
      if (had !== undefined) {
        const other = this.keptBeside(had, name, e.start);
        if (other !== undefined)
          throw catalogued(
            "E0204",
            "moves.copyKeptAcrossRuns",
            [cx.tables.arenas.localOf(other).name],
            e.start,
            e.end,
          );
      }
      this.state.loans.set(key, {
        place: `${into}${id}`,
        mutable: false,
        start: e.start,
        end: e.end,
        holders: new Set<LocalId>([name]),
      });
    }
  }

  // A holder of a loan other than `name` that is used after `at`.
  private keptBeside(
    loan: Ref<Loan>,
    name: LocalId,
    at: usize,
  ): LocalId | undefined {
    for (const h of loan.holders)
      if (h !== name && (this.last.get(h) ?? -1) > (at as f64)) return h;
    return undefined;
  }

  // Whether what an array's elements lend is all in its buffer: an element holding a reference
  // lends what that points at too.
  private lendsBuffer(cx: Ref<MoveCx<T, B, I>>, array: Type): boolean {
    const r = this.record(cx, this.deref(cx, array));
    return r?.kind === "array" && !cx.tables.typing.holdsRef(r.element);
  }

  // A loop's variable holds a loan on the temporary the loop runs over.
  private lendTemporary(
    this: Mut<this>,
    cx: Ref<MoveCx<T, B, I>>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
    each: LocalId,
  ): void {
    if (this.state === null) return;
    const key = -(s.start as f64) - 1;
    let loan: Loan = {
      place: TEMPORARY,
      mutable: false,
      start: s.right.start,
      end: s.right.end,
      holders: new Set([each]),
    };
    if (!this.isRef(cx, cx.tables.arenas.localOf(each).type))
      loan.indirect = new Set<LocalId>([each]);
    this.state.loans.set(key, loan);
  }

  // Whether what a call gave is read with no reference on the way, so it is a value of its own.
  private madeByValue(cx: Ref<MoveCx<T, B, I>>, e: Ref<Expr>): boolean {
    const type = cx.instance.types.get(e);
    if (type === undefined || this.isRef(cx, type)) return false;
    if (
      (e.kind === "member" && !cx.instance.calls.has(e)) ||
      e.kind === "index"
    )
      return this.madeByValue(cx, e.object);
    const inner = unwrapTransparent(e);
    if (inner !== undefined) return this.madeByValue(cx, inner);
    return true;
  }

  // Whether a loop's variable is lent an element of an array held by value, rather than being a
  // copy of an element that is itself a reference. A Map or a Set holds no references.
  private lentElement(
    cx: Ref<MoveCx<T, B, I>>,
    each: LocalId,
    iterable: Type | undefined,
  ): boolean {
    const r = this.record(cx, iterable);
    if (r?.kind !== "array" && r?.kind !== "fixed") return false;
    const type = cx.tables.arenas.localOf(each).type;
    return this.isRef(cx, type) && type !== r.element;
  }

  // Whether a path reads an array's element, which lives in the array's buffer.
  private inBuffer(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Named>,
  ): boolean {
    if (e.kind === "index") {
      const object = cx.instance.types.get(e.object);
      if (object !== undefined && this.lendsBuffer(cx, object)) return true;
    }
    if (e.kind === "index" || e.kind === "member")
      return this.inBuffer(cx, e.object);
    const inner = unwrapTransparent(e);
    if (inner !== undefined) return this.inBuffer(cx, inner);
    return false;
  }

  // Lends mutably to each name a pattern binds to a copy of a `Mut` the part of the subject it is
  // in, wherever the subject may be, which every one of them must find free before any holds it.
  // Another name an `@` gives that part, or what it is in, reaches the same `Mut`, so the name is
  // lent the part through that one too.
  /** @throws {CompileError} */
  private lendMuts(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    p: Ref<Pattern>,
    subject: Ref<Expr>,
    places: Ref<string[]>,
  ): void {
    let named: [LocalId, string][] = [];
    this.mutNames(cx, p, "", named);
    let muts: [LocalId, string][] = [];
    for (const place of places)
      for (const [name, part] of named) muts.push([name, `${place}${part}`]);
    const spot = this.spot(cx, subject);
    for (const [, part] of muts) this.free(cx, part, spot, "lend mutably");
    this.namedTwice(cx, p, muts);
    let i: usize = 0;
    for (const [name, part] of muts) {
      if (this.state === null) return;
      if (cx.instance.captures !== undefined) this.lentOn.add(part);
      this.state.loans.set(this.patternKey(cx, name, i), {
        place: part,
        mutable: true,
        start: subject.start,
        end: subject.end,
        holders: new Set<LocalId>([name]),
      });
      i++;
    }
  }

  // The key of the i-th loan a pattern's name holds of its own on the subject, or on another name.
  private patternKey(cx: Ref<MoveCx<T, B, I>>, name: LocalId, i: usize): f64 {
    const id = cx.tables.arenas.localOf(name).id as f64;
    return -partKey(id as usize, i) - 1_000_000;
  }

  // Adds, for each `@` in a pattern, every `Mut` a name on one side copies, as the names on the
  // other side reach it.
  private namedTwice(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    p: Ref<Pattern>,
    out: Mut<[LocalId, string][]>,
  ): void {
    const info = cx.instance.patterns.getById(p.id);
    if (info === undefined) return;
    if (info.kind === "at") {
      let left: [LocalId, string][] = [];
      let right: [LocalId, string][] = [];
      this.mutNames(cx, info.pattern, "", left, true);
      this.mutNames(cx, info.target, "", right, true);
      for (const [a, at] of left)
        for (const [b, bt] of right) {
          const x = cx.tables.arenas.localOf(a);
          const y = cx.tables.arenas.localOf(b);
          if (bt.startsWith(at) && this.mutHeld(cx, y.type))
            out.push([b, `${x.id}${bt.slice(at.length as i64)}`]);
          if (at.startsWith(bt) && this.mutHeld(cx, x.type))
            out.push([a, `${y.id}${at.slice(bt.length as i64)}`]);
        }
      this.namedTwice(cx, info.pattern, out);
      this.namedTwice(cx, info.target, out);
    } else if (info.kind === "or")
      for (const alt of info.alternatives) this.namedTwice(cx, alt, out);
    else if (info.kind === "some" || info.kind === "typed")
      this.namedTwice(cx, info.arg, out);
    else if (info.kind === "object")
      for (const [, sub] of info.fields) this.namedTwice(cx, sub, out);
    else if (info.kind === "array")
      for (const item of info.items) this.namedTwice(cx, item, out);
    else if (info.kind === "variant")
      for (const arg of info.args) this.namedTwice(cx, arg, out);
  }

  // Whether a type is a `Mut`, or an Option of one.
  private mutHeld(cx: Ref<MoveCx<T, B, I>>, type: Type): boolean {
    return this.refMutability(cx, type) === true;
  }

  // The names of a pattern met at `place` that copy a `Mut` out of it, each with where it is; and
  // with `whole`, those lent a part that holds one.
  private mutNames(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    p: Ref<Pattern>,
    place: string,
    out: Mut<[LocalId, string][]>,
    whole = false,
  ): void {
    const info = cx.instance.patterns.getById(p.id);
    if (info === undefined) return;
    switch (info.kind) {
      case "any": {
        const local = cx.instance.locals.getById(p.id);
        if (local === undefined) return;
        const type = cx.tables.arenas.localOf(local).type;
        if (
          this.mutHeld(cx, type) ||
          (whole && cx.tables.typing.holdsMut(this.deref(cx, type)))
        )
          out.push([local, place]);
        return;
      }
      case "or":
        for (const alt of info.alternatives)
          this.mutNames(cx, alt, place, out, whole);
        return;
      case "at":
        this.mutNames(cx, info.pattern, place, out, whole);
        this.mutNames(cx, info.target, place, out, whole);
        return;
      case "some":
      case "typed":
        this.mutNames(cx, info.arg, place, out, whole);
        return;
      case "object":
        for (const [key, sub] of info.fields)
          this.mutNames(cx, sub, `${place}.${key}`, out, whole);
        return;
      case "array":
        for (const item of info.items)
          this.mutNames(cx, item, `${place}.[]`, out, whole);
        return;
      case "variant":
        for (const arg of info.args) this.mutNames(cx, arg, place, out, whole);
        return;
      default:
        return;
    }
  }

  // Whether an `if` keeps what it tests itself, as codegen does, having no place to borrow it from.
  private testsTemporary(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
  ): boolean {
    return (
      this.key(cx, e) === undefined &&
      this.places(cx).given(e) === undefined &&
      readsMade(
        cx.tables.typing,
        cx.instance,
        cx.tables.computed,
        cx.tables.jsMembers,
        cx.tables.jsStatics,
        cx.tables.jsExports,
        cx.tables.rewrites,
        e,
      )
    );
  }

  // The names a `matches` test binds, each new as a match arm's are, and each borrowing one
  // holding a loan of the place tested.
  /** @throws {CompileError} */
  testBound(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Extract<Expr, { kind: "matchesPattern" }>>,
  ): LocalId[] {
    const place = this.key(cx, e.expr);
    let bound: LocalId[] = [];
    let boundPatType = new Map<LocalId, Type>();
    for (const b of bindings(e.pattern)) {
      const local = cx.instance.locals.getById(b.id);
      if (local !== undefined) {
        bound.push(local);
        const pinfo = cx.instance.patterns.getById(b.id);
        if (pinfo !== undefined) boundPatType.set(local, pinfo.type);
      }
    }
    for (const local of bound)
      this.revive(cx, String(cx.tables.arenas.localOf(local).id));
    const places = this.givenPlaces(cx, e.expr);
    const lent =
      place ??
      (this.testsTemporary(cx, e.expr) ? `${MATCH_TEMP}${e.id}` : undefined);
    this.lendMuts(cx, e.pattern, e.expr, places);
    for (const holder of bound) {
      const type = cx.tables.arenas.localOf(holder).type;
      if (!cx.tables.typing.holdsRef(type)) continue;
      const key = -(cx.tables.arenas.localOf(holder).id as f64) - 1_000_000;
      if (
        this.isRef(cx, type) &&
        lent !== undefined &&
        this.state !== null &&
        !this.mutHeld(cx, type)
      )
        this.state.loans.set(key, {
          place: lent,
          mutable: false,
          start: e.expr.start,
          end: e.expr.end,
          holders: new Set([holder]),
        });
      const patType = boundPatType.get(holder);
      const copiedBinding = patType !== undefined && patType === type;
      this.inherit(cx, holder, e.expr, false, copiedBinding);
    }
    this.holdCopies(cx, e.pattern, e.expr);
    return bound;
  }

  // Checks that no borrow of a variable that has gone out of scope by `end` is still held by a
  // variable from outside, and used after. A variable that is itself a reference only copies a
  // pointer to what it borrows, whose own loans are checked where that ends.
  /** @throws {CompileError} */
  dropped(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    gone: Ref<LocalId[]>,
    end: usize,
  ): void {
    if (gone.length === 0) return;
    this.disposed(cx, gone, end);
    if (this.state === null) return;
    let byName = new Map<string, LocalId>();
    for (const l of gone) byName.set(String(cx.tables.arenas.localOf(l).id), l);
    // The first such loan, found before its message is built.
    let found:
      | {
          place: string;
          start: usize;
          end: usize;
          root: LocalId;
          outside: LocalId[];
        }
      | undefined = undefined;
    for (const loan of this.state.loans.values()) {
      const root = byName.get(loan.place.split(".")[0]!);
      if (
        root === undefined ||
        this.isRef(cx, cx.tables.arenas.localOf(root).type) ||
        this.throughSharedRef(loan.place)
      )
        continue;
      let outside: LocalId[] = [];
      for (const h of loan.holders)
        if (!gone.includes(h) && (this.last.get(h) ?? -1) > (end as f64))
          outside.push(h);
      if (outside.length === 0) continue;
      found = {
        place: loan.place,
        start: loan.start,
        end: loan.end,
        root,
        outside,
      };
      break;
    }
    if (found === undefined) return;
    const lent = this.pathOf(cx, found.place);
    const holders = this.named(cx, found.outside).join(" and ");
    let out = catalogued(
      "E0204",
      found.outside.length > 1
        ? "moves.outlivesBlockPlural"
        : "moves.outlivesBlock",
      [lent, holders],
      found.start,
      found.end,
    );
    out.notes.push(
      noted(
        "moves.droppedAtBlockEnd",
        [cx.tables.arenas.localOf(found.root).name, holders],
        end,
        end,
      ),
    );
    throw out;
  }

  // The holder of a loan that a disposer yet to run may read it through, and the variable whose
  // drop runs that: variables drop last declared first, so one declared before `made` outlives
  // what was made there, which `than` holds when a variable or a temporary does.
  private disposedLater(
    cx: Ref<MoveCx<T, B, I>>,
    loan: Ref<Loan>,
    made: usize,
    than?: LocalId,
  ): { holder: LocalId; by: LocalId } | undefined {
    if (this.state === null) return undefined;
    for (const holder of loan.holders) {
      let reached: LocalId[] = [holder];
      for (let i: usize = 0; i < reached.length; i++) {
        const h = reached[i]!;
        if (
          this.disposers.has(h) &&
          this.older(cx, h, made, than) &&
          this.undropped(cx, h)
        )
          return { holder, by: h };
        // What a variable holds is read through whatever refers to the variable.
        for (const outer of this.state.loans.values()) {
          if (this.rootOf(outer.place) !== h) continue;
          for (const o of outer.holders)
            if (
              !reached.includes(o) &&
              refersToHolder(cx.tables, cx.tables.arenas.localOf(o).type)
            )
              reached.push(o);
        }
      }
    }
    return undefined;
  }

  // Whether `l` was declared before what was made at `made` and `than` holds, so drops after it.
  private older(
    cx: Ref<MoveCx<T, B, I>>,
    l: LocalId,
    made: usize,
    than: LocalId | undefined,
  ): boolean {
    if (than !== undefined) {
      const at = this.declaredAt.get(l);
      const thanAt = this.declaredAt.get(than);
      if (at !== undefined && thanAt !== undefined) return at < thanAt;
      // A temporary goes before each variable its statement declares.
      if (this.forTemporary(cx, than)) return true;
    }
    return (this.born.get(l) ?? made) < made;
  }

  private declare(this: Mut<this>, l: LocalId): void {
    this.declaredSoFar++;
    this.declaredAt.set(l, this.declaredSoFar);
  }

  // The `await using` binding whose disposer a call runs.
  private awaitedDisposer(
    cx: Ref<MoveCx<T, B, I>>,
    e: Ref<Expr>,
  ): LocalId | undefined {
    if (
      e.kind !== "call" ||
      e.callee.kind !== "member" ||
      e.callee.name !== ASYNC_DISPOSE
    )
      return undefined;
    if (e.callee.object.kind !== "ident") return undefined;
    const local = this.localAt(cx, e.callee.object);
    return local !== undefined && this.awaitUsing.has(local)
      ? local
      : undefined;
  }

  // A generator `return()` ended has run its `finally`, so it reads nothing more, unless that jumped
  // out and went on.
  private finished(
    this: Mut<this>,
    cx: Ref<MoveCx<T, B, I>>,
    e: Ref<Expr>,
  ): void {
    if (e.kind !== "call" || e.callee.kind !== "member") return;
    if (e.callee.name !== "return" || e.callee.object.kind !== "ident") return;
    const local = cx.instance.locals.get(e.callee.object);
    if (local === undefined) return;
    const type = cx.tables.arenas.localOf(local).type;
    const r = cx.tables.typing.recOf(type);
    if (
      r?.kind === "generator" &&
      r.readsLate !== "goingOn" &&
      !cx.tables.typing.holdsMoveOnly(type)
    )
      this.release(cx, local);
  }

  // Whether what a variable's drop runs is a `[Symbol.dispose]`, not only a generator's `finally`.
  private disposes(cx: Ref<MoveCx<T, B, I>>, l: LocalId): boolean {
    return cx.tables.typing.holdsMoveOnly(cx.tables.arenas.localOf(l).type);
  }

  // Whether a variable may still hold its value, to drop at its end.
  private undropped(cx: Ref<MoveCx<T, B, I>>, l: LocalId): boolean {
    if (this.state === null) return false;
    if (this.forTemporary(cx, l)) return this.undroppedTemporaries.includes(l);
    const moved = this.state.moves.get(String(cx.tables.arenas.localOf(l).id));
    return moved === undefined || moved.maybe === true;
  }

  private forTemporary(cx: Ref<MoveCx<T, B, I>>, l: LocalId): boolean {
    return cx.tables.arenas.localOf(l).id >= SYNTHETIC * 5;
  }

  // Whether `e` leaves a value of its own to be dropped at its statement's end: one made only to be
  // read, or lent to whatever `consume` says takes it.
  private leavesTemporary(
    cx: Ref<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    consume: Consumer | undefined,
  ): boolean {
    const lentAs = this.coercions.get(e.id);
    const read =
      consume === undefined || (lentAs !== undefined && this.isRef(cx, lentAs));
    return read && this.makes(cx, e);
  }

  // A temporary whose drop may read what it borrows keeps that lent until then: what it would hold
  // is gathered as a variable given it would hold it, and kept under keys of its own, beside
  // whatever a call lends at the same spot.
  private keepTemporary(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
  ): void {
    if (this.gathering) return;
    const type = cx.instance.types.get(e);
    if (
      type === undefined ||
      this.isRef(cx, type) ||
      !cx.tables.typing.readsWhenDropped(type)
    )
      return;
    const holder = this.temporaryHolder(cx, SYNTHETIC * 5 + e.id, type);
    this.disposers.add(holder);
    if (cx.tables.typing.changesWhenDropped(type)) this.changers.add(holder);
    this.born.set(holder, e.start);
    let nodes = new Set<usize>();
    walkWhile({ of: "expr", node: e }, (n) => {
      if (n.of === "expr") nodes.add(n.node.id);
      return true;
    });
    this.temporaryNodes.set(holder, nodes);
    this.declare(holder);
    this.release(cx, holder);
    const gathered = this.lentBy(cx, holder, e, true);
    if (this.state === null) return;
    for (let i: usize = 0; i < gathered.length; i++) {
      let loan = copyLoan(gathered[i]!);
      loan.holders = new Set<LocalId>([holder]);
      loan.call = undefined;
      loan.callAt = undefined;
      // Only a match's subject is kept across a pause, where the frame moves what it finds in it.
      if (cx.tables.typing.shiftable(type)) loan.inSubject = true;
      this.state.loans.set((SYNTHETIC * 5 + e.id * GIVEN + i) as f64, loan);
    }
    this.undroppedTemporaries.push(holder);
  }

  // The holder with this id of what a value no variable holds borrows.
  private temporaryHolder(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    id: usize,
    type: Type,
  ): LocalId {
    const holder =
      this.temporaries.get(id) ??
      cx.tables.arenas.addLocal({
        name: UNNAMED,
        type,
        mutable: false,
        param: false,
        id,
      }).localId;
    this.temporaries.set(id, holder);
    return holder;
  }

  // The loans a variable given `e` would hold, or with `read` one given what is read out of it,
  // leaving the state as it is.
  private lentBy(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    holder: LocalId,
    e: Ref<Expr>,
    read: boolean,
  ): Loan[] {
    const before = join(this.state, null);
    this.gathering = true;
    try {
      if (read) this.holdArray(cx, holder, e);
      else this.hold(cx, holder, e);
    } catch (_e) {
      // Whatever stops the gathering is reported where the value is made.
    }
    this.gathering = false;
    let gathered: Loan[] = [];
    if (this.state !== null)
      for (const loan of this.state.loans.values())
        if (loan.holders.has(holder)) gathered.push(copyLoan(loan));
    this.state = before;
    return gathered;
  }

  // The places the drop of `d` may change: those its `Mut`s refer to, and those reached through
  // the `Mut`s of a variable it holds by `Mut`. When a class's disposer only mutates specific
  // fields on its `Mut` referent (such as a counter), project to those fields instead of the whole
  // referent so unrelated borrows remain valid.
  private changesOf(cx: Ref<MoveCx<T, B, I>>, d: LocalId): Set<string> {
    let places = new Set<string>();
    if (this.state === null) return places;
    let through: LocalId[] = [d];
    for (let i: usize = 0; i < through.length; i++) {
      const cur = through[i]!;
      const narrow = this.disposerFields(cx, cur);
      for (const loan of this.state.loans.values()) {
        if (!loan.mutable || !loan.holders.has(cur)) continue;
        if (narrow !== undefined) {
          if (narrow.size === 0) continue;
          for (const field of narrow) places.add(`${loan.place}.${field}`);
        } else {
          places.add(loan.place);
        }
        const root = this.rootOf(loan.place);
        if (root !== undefined && !through.includes(root)) through.push(root);
      }
    }
    // A place found through a parameter says more than what the parameter points at.
    for (let i: usize = 0; i < cx.f.params.length; i++) {
      const param = this.localAt(cx, cx.f.params[i]!);
      if (
        param !== undefined &&
        [...places].some((p) => this.rootOf(p) === param)
      ) {
        const prefix = `param ${i}`;
        for (const p of [...places]) {
          if (p === prefix || p.startsWith(`${prefix}.`)) places.delete(p);
        }
      }
    }
    return places;
  }

  // If `d` is a class whose disposers only touch named stored fields of its `Mut` referent
  // fields (e.g. `this.pool.active--`) and its own Copy fields, returns those referent field
  // names; otherwise returns undefined so the whole referent is treated as changed.
  private disposerFields(
    cx: Ref<MoveCx<T, B, I>>,
    d: LocalId,
  ): Set<string> | undefined {
    const dt = cx.tables.arenas.localOf(d).type;
    if (typeof dt === "string") return undefined;
    const r = cx.tables.typing.rec(dt);
    if (r.kind !== "class" || r.changesLate !== true) return undefined;
    let mutFields = new Map<string, Type>();
    for (const f of r.fields) {
      if (typeof f.type === "string") continue;
      const fr = cx.tables.typing.rec(f.type);
      if (fr.kind === "ref" && fr.mutable) mutFields.set(f.name, fr.to);
      else if (cx.tables.typing.changesWhenDropped(f.type)) return undefined;
    }
    if (mutFields.size === 0) return undefined;
    let bodyIds: BodyId[] = [];
    for (let i: usize = 1; i <= cx.tables.arenas.bodyCount(); i++) {
      const b = cx.tables.arenas.bodyOf(i as BodyId);
      if (
        b.self?.type === dt &&
        (b.name.endsWith(".[Symbol.dispose]") ||
          b.name.endsWith(".[Symbol.asyncDispose]"))
      ) {
        bodyIds.push(i as BodyId);
      }
    }
    if (bodyIds.length === 0) return undefined;
    let touched = new Set<string>();
    for (const bodyId of bodyIds) {
      const stmts = cx.tables.arenas.treeOf(
        cx.tables.arenas.bodyOf(bodyId).tree,
      );
      let allThis = new Set<usize>();
      let allowedThis = new Set<usize>();
      for (const s of stmts) {
        walk({ of: "stmt", node: s }, (n) => {
          if (n.of !== "expr") return;
          const e = n.node;
          if (e.kind === "this") {
            allThis.add(e.id);
          } else if (e.kind === "assign" || e.kind === "update") {
            const t: Ref<Expr> = e.kind === "assign" ? e.target : e.operand;
            if (
              t.kind === "member" &&
              t.object.kind === "member" &&
              t.object.object.kind === "this" &&
              mutFields.has(t.object.name)
            ) {
              const refType = mutFields.get(t.object.name)!;
              if (
                typeof refType !== "string" &&
                cx.tables.typing.field(refType, t.name) !== undefined
              ) {
                touched.add(t.name);
                allowedThis.add(t.object.object.id);
              }
            }
          } else if (e.kind === "member") {
            if (e.object.kind === "this" && !mutFields.has(e.name)) {
              const ownField = cx.tables.typing.field(dt, e.name);
              if (
                ownField !== undefined &&
                cx.tables.typing.isCopy(ownField.type)
              ) {
                allowedThis.add(e.object.id);
              }
            } else if (
              e.object.kind === "member" &&
              e.object.object.kind === "this" &&
              mutFields.has(e.object.name)
            ) {
              const refType = mutFields.get(e.object.name)!;
              const refField =
                typeof refType !== "string"
                  ? cx.tables.typing.field(refType, e.name)
                  : undefined;
              if (
                refField !== undefined &&
                cx.tables.typing.isCopy(refField.type)
              ) {
                touched.add(e.name);
                allowedThis.add(e.object.object.id);
              }
            }
          }
        });
      }
      for (const id of allThis) {
        if (!allowedThis.has(id)) return undefined;
      }
    }
    return touched;
  }

  // Whether a change to what `place` names may free what a value of `type` refers to through this
  // loan: a part of a value in it. The variable or field itself stays where it is.
  private freedBy(
    cx: Ref<MoveCx<T, B, I>>,
    place: string,
    loan: Ref<Loan>,
    type: Type,
  ): boolean {
    if (!overlaps(place, loan.place)) return false;
    if (
      loan.place
        .slice(place.length as i64)
        .split(".")
        .includes("[]")
    )
      return true;
    const narrower = place.startsWith(`${loan.place}.`);
    const whole = this.typeAt(cx, narrower ? place : loan.place);
    if (whole === undefined) return true;
    const allParts = cx.tables.typing.partsOf(whole);
    const parts = narrower ? allParts : allParts.slice(1);
    const hidden = parts.some((u) => this.hidesParts(cx, u));
    for (const u of cx.tables.typing.partsOf(type, true)) {
      if (!this.isRef(cx, u)) continue;
      const to = cx.tables.typing.rec(u).to;
      if (parts.includes(to) || (hidden && to !== whole)) return true;
    }
    return false;
  }

  // `freedBy` for what a loop over a value of type `over` goes on reading: the elements in it, which
  // go when the variable or field holding them is given another value too, unless they lie in it.
  private freesLooped(
    cx: Ref<MoveCx<T, B, I>>,
    place: string,
    loan: Ref<Loan>,
    over: Type,
  ): boolean {
    if (this.freedBy(cx, place, loan, "void")) return true;
    if (!overlaps(place, loan.place)) return false;
    const narrower = place.startsWith(`${loan.place}.`);
    const whole = this.typeAt(cx, narrower ? place : loan.place);
    if (whole === undefined) return true;
    if (whole === over)
      return (
        this.record(cx, over)?.kind !== "fixed" &&
        (narrower || loan.place.startsWith(place))
      );
    return cx.tables.typing
      .partsOf(whole)
      .some((u) => u === over || this.hidesParts(cx, u));
  }

  // Whether a type holds what isn't among its parts.
  private hidesParts(cx: Ref<MoveCx<T, B, I>>, u: Type): boolean {
    if (typeof u === "string") return false;
    const kind = cx.tables.typing.kindOf(u);
    return (
      kind === "pointer" ||
      kind === "block" ||
      kind === "shared" ||
      kind === "dyn" ||
      kind === "recursive"
    );
  }

  // Checks that nothing the drops of `gone` may change by a `Mut`, or without them the drops of all
  // the function has, is still borrowed by a variable used after `end`, or by one whose own drop
  // comes later and may read it.
  /** @throws {CompileError} */
  private changedByDrops(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    gone: Ref<LocalId[] | undefined>,
    end: usize,
  ): void {
    if (this.state === null || this.changers.size === 0) return;
    if (gone !== undefined && this.refsRead === undefined)
      this.refsRead = lastUses(
        cx.tables,
        cx.statements,
        cx.instance,
        true,
      ).refsRead;
    // The first such loan, found before its message is built.
    let found: { by: LocalId; loan: Loan; holder: LocalId } | undefined =
      undefined;
    for (const d of this.changers) {
      if (
        gone !== undefined &&
        !gone.includes(d) &&
        !(
          this.generatorLoops.has(d) &&
          (this.last.get(d) ?? FOREVER) <= (end as f64)
        )
      )
        continue;
      if (!this.undropped(cx, d)) continue;
      // A temporary goes before each variable its statement declares.
      const made = this.forTemporary(cx, d)
        ? end + 1
        : (this.born.get(d) ?? end + 1);
      for (const place of this.changesOf(cx, d))
        for (const loan of this.state.loans.values())
          for (const h of loan.holders) {
            if (found !== undefined || h === d) continue;
            const type =
              h === this.kept
                ? (cx.f.self?.type ?? "void")
                : cx.tables.arenas.localOf(h).type;
            if (!this.freedBy(cx, place, loan, type)) continue;
            let alone = copyLoan(loan);
            alone.holders = new Set<LocalId>([h]);
            if (
              h === this.kept ||
              (gone !== undefined &&
                !gone.includes(h) &&
                ((this.last.get(h) ?? -1) > (end as f64) ||
                  this.readFromNow(h, end))) ||
              this.disposedLater(cx, alone, made, d) !== undefined
            )
              found = { by: d, loan: alone, holder: h };
          }
    }
    if (found === undefined) return;
    const { by, loan, holder } = found;
    const lent = this.pathOf(cx, loan.place);
    let out = catalogued(
      "E0203",
      "moves.changedByDrop",
      [lent, this.named(cx, [holder]).join(" and ")],
      loan.start,
      loan.end,
    );
    out.notes.push(this.changedBy(cx, by, lent));
    const last = this.last.get(holder) ?? -1;
    if (last >= 1 && last !== FOREVER && last > (end as f64)) {
      const used = last as usize;
      const name = cx.tables.arenas.localOf(holder).name;
      if (!name.startsWith(PART))
        out.notes.push(
          noted("moves.stillUsedHere", [name, lent], used - 1, used),
        );
    }
    throw out;
  }

  // Whether the statement ending at `end` declares `l` and something reads a reference it holds: each
  // read follows the statement, though a pattern's names, which read its value, are written inside it.
  private readFromNow(l: LocalId, end: usize): boolean {
    return (
      this.refsRead !== undefined &&
      this.born.get(l) === end &&
      this.refsRead!.has(l)
    );
  }

  // Checks that `e`, a value given to code that goes on once what was made since `from` is dropped,
  // borrows nothing those drops may change.
  /** @throws {CompileError} */
  private givenPastDrops(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    from: usize,
  ): void {
    if (this.state === null || this.changers.size === 0) return;
    const type = this.coercions.get(e.id) ?? cx.instance.types.get(e);
    if (type === undefined || !cx.tables.typing.holdsRef(type)) return;
    const holder = this.temporaryHolder(cx, SYNTHETIC * 6 + e.id, type);
    const given = this.lentBy(cx, holder, e, false);
    let found: { by: LocalId; place: string } | undefined = undefined;
    for (const d of this.changers) {
      if ((this.born.get(d) ?? 0) < from || !this.undropped(cx, d)) continue;
      for (const place of this.changesOf(cx, d))
        for (const loan of given)
          if (this.freedBy(cx, place, loan, type))
            found ??= { by: d, place: loan.place };
    }
    if (found === undefined) return;
    const lent = this.pathOf(cx, found.place);
    let out = catalogued(
      "E0203",
      "moves.changedByDropGiven",
      [lent],
      e.start,
      e.end,
    );
    out.notes.push(this.changedBy(cx, found.by, lent));
    throw out;
  }

  // The temporaries made between `from` and `to`, which a way out of there drops.
  private temporariesIn(from: usize, to: usize): LocalId[] {
    let out: LocalId[] = [];
    for (const l of this.undroppedTemporaries) {
      const at = this.born.get(l) ?? 0;
      if (at >= from && at <= to) out.push(l);
    }
    return out;
  }

  // The note naming what may change `lent` as it is dropped.
  private changedBy(cx: Ref<MoveCx<T, B, I>>, by: LocalId, lent: string): Note {
    // A loop's holder is numbered by where the loop starts.
    const at = this.generatorLoops.has(by)
      ? cx.tables.arenas.localOf(by).id - SYNTHETIC
      : (this.born.get(by) ?? 0);
    const kind = this.generatorLoops.has(by)
      ? "moves.loopChanges"
      : this.forTemporary(cx, by)
        ? this.disposes(cx, by)
          ? "moves.temporaryDisposerChanges"
          : "moves.temporaryFinallyChanges"
        : this.awaitUsing.has(by)
          ? "moves.awaitedDisposerChanges"
          : this.disposes(cx, by)
            ? "moves.disposerChanges"
            : "moves.finallyChanges";
    const name = cx.tables.arenas.localOf(by).name;
    return noted(kind, [lent, name], at, at);
  }

  // Whether an expression makes the value it gives, rather than reading it out of another.
  private makes(cx: Ref<MoveCx<T, B, I>>, e: Ref<Expr>): boolean {
    switch (e.kind) {
      case "call":
      case "new":
      case "object":
      case "array":
      case "arrow":
      case "unary":
      case "yield":
        return true;
      case "member":
      case "index":
        return cx.instance.calls.has(e);
      case "conditional":
        return this.makes(cx, e.then) || this.makes(cx, e.else);
      case "binary":
        return this.makes(cx, e.left) || this.makes(cx, e.right);
      case "pipe":
        return this.makes(cx, e.body);
      case "match":
        return e.arms.some(
          (a) => a.body.kind === "block" || this.makes(cx, a.body),
        );
      default:
        return false;
    }
  }

  // Drops the temporaries made since there were `mark`, at `end`.
  /** @throws {CompileError} */
  private dropTemporaries(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    mark: usize,
    end: usize,
  ): void {
    while (this.undroppedTemporaries.length > mark) {
      const dropped =
        this.undroppedTemporaries[this.undroppedTemporaries.length - 1]!;
      this.changedByDrops(cx, [dropped], end);
      this.undroppedTemporaries.pop();
      this.release(cx, dropped);
    }
  }

  // Drops the temporaries one branch of `e` made, as codegen does where the branch ends, unless what
  // it gives may refer to them.
  /** @throws {CompileError} */
  private branchEnded(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    mark: usize,
  ): void {
    if (!cx.tables.typing.holdsRef(cx.instance.types.get(e) ?? "void"))
      this.dropTemporaries(cx, mark, e.end);
  }

  // Whether what a variable holds is reached through a reference, the object a method runs on
  // included.
  private reaches(cx: Ref<MoveCx<T, B, I>>, l: LocalId): boolean {
    if (l !== this.kept)
      return cx.tables.typing.holdsRef(cx.tables.arenas.localOf(l).type);
    if (cx.f.self === undefined) return false;
    return (
      cx.f.self.owned !== true || cx.tables.typing.holdsRef(cx.f.self.type)
    );
  }

  // The variable a place starts at.
  private rootOf(place: string): LocalId | undefined {
    const root = place.split(".")[0]!;
    return /^\d+$/.test(root)
      ? this.byId.get(Number(root)! as usize)
      : undefined;
  }

  // Checks that no disposer yet to run may read a borrow of what is dropped now: the variables
  // `gone`, or without them all the function has, with what its loops and matches made.
  /** @throws {CompileError} */
  private disposed(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    gone: Ref<LocalId[] | undefined>,
    end: usize,
  ): void {
    this.changedByDrops(cx, gone, end);
    if (this.state === null || this.disposers.size === 0) return;
    // The first such loan, found before its message is built.
    let found:
      | { loan: Loan; read: { holder: LocalId; by: LocalId }; root?: LocalId }
      | undefined = undefined;
    for (const [at, loan] of this.state.loans) {
      let made: usize | undefined = undefined;
      const root = this.rootOf(loan.place);
      if (root !== undefined) {
        if (
          (gone === undefined || gone.includes(root)) &&
          !this.isRef(cx, cx.tables.arenas.localOf(root).type) &&
          !this.throughSharedRef(loan.place)
        )
          made = this.born.get(root);
      } else if (
        gone === undefined &&
        (loan.place.startsWith(MATCH_TEMP) ||
          (loan.place === TEMPORARY &&
            this.loopTemps.some((t) => t.key === at)))
      )
        made = loan.start;
      if (made === undefined) continue;
      const read = this.disposedLater(cx, loan, made, root);
      if (read === undefined) continue;
      found = { loan: copyLoan(loan), read, root };
      break;
    }
    if (found === undefined) return;
    const { loan, read, root } = found;
    if (root === undefined && loan.place === TEMPORARY)
      throw this.temporaryRead(cx, loan.start, loan.end, read);
    if (root === undefined) throw this.subjectRead(cx, loan, read);
    const holders = this.named(cx, [read.holder]).join(" and ");
    let out = catalogued(
      "E0204",
      "moves.outlivesBlock",
      [this.pathOf(cx, loan.place), holders],
      loan.start,
      loan.end,
    );
    out.notes.push(
      noted(
        "moves.droppedAtBlockEnd",
        [cx.tables.arenas.localOf(root).name, holders],
        end,
        end,
      ),
    );
    throw this.readBy(cx, out, read.by);
  }

  // The error for what a loop goes over, from `start` to `end`, that a disposer may read later.
  private temporaryRead(
    cx: Ref<MoveCx<T, B, I>>,
    start: usize,
    end: usize,
    read: Ref<{ holder: LocalId; by: LocalId }>,
  ): CompileError {
    const out = catalogued(
      "E0204",
      "moves.outlivedTemporary",
      [cx.tables.arenas.localOf(read.holder).name],
      start,
      end,
    );
    return this.readBy(cx, out, read.by);
  }

  // The error for a match's or an `if`'s subject that a disposer may read once it is dropped.
  private subjectRead(
    cx: Ref<MoveCx<T, B, I>>,
    loan: Ref<Loan>,
    read: Ref<{ holder: LocalId; by: LocalId }>,
  ): CompileError {
    const { end, by } = this.subjects.get(loan.place)!;
    const out = this.matchedOutlived(
      "moves.matchedHeld",
      [this.named(cx, [read.holder]).join(" and "), by],
      loan.start,
      loan.end,
      end,
      by,
    );
    return this.readBy(cx, out, read.by);
  }

  // The error with a note naming the variable whose disposer may read what it says is gone.
  private readBy(
    cx: Ref<MoveCx<T, B, I>>,
    out: CompileError,
    by: LocalId,
  ): CompileError {
    const at = this.born.get(by)!;
    let noting = out;
    noting.notes.push(
      noted(
        this.awaitUsing.has(by)
          ? "moves.readByAwaitedDisposer"
          : this.disposes(cx, by)
            ? "moves.readByDisposer"
            : "moves.readByFinally",
        [cx.tables.arenas.localOf(by).name],
        at,
        at,
      ),
    );
    return noting;
  }

  // Every variable a statement declares, at any depth, which are gone once it has run, however
  // control left it: `let`s, a loop's own variables, a catch's parameter and a pattern's names.
  scoped(cx: Ref<MoveCx<T, B, I>>, s: Ref<Stmt>): LocalId[] {
    let out: LocalId[] = [];
    this.declaredIn(cx, s, out, false);
    for (const [local, at] of this.matched)
      if (at >= s.start && at <= s.end) out.push(local);
    return out;
  }

  // The reference variables a list of statements declares, at any depth.
  insideList(cx: Ref<MoveCx<T, B, I>>, list: Ref<Stmt[]>): LocalId[] {
    let out: LocalId[] = [];
    for (const s of list) this.declaredIn(cx, s, out, true);
    return out;
  }

  // Every variable a list of statements declares, at any depth, a pattern's names included.
  scopedList(cx: Ref<MoveCx<T, B, I>>, list: Ref<Stmt[]>): LocalId[] {
    let out: LocalId[] = [];
    for (const s of list) this.declaredIn(cx, s, out, false);
    if (list.length === 0) return out;
    const [from, to] = [list[0]!.start, list[list.length - 1]!.end];
    for (const [local, at] of this.matched)
      if (at >= from && at <= to) out.push(local);
    return out;
  }

  // Checks a statement, at whose end the temporaries it made are dropped.
  /** @throws {CompileError} */
  statement(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>, s: Ref<Stmt>): void {
    checkStack(cx.tables.checkFloor, s.start, s.end);
    const mark = this.undroppedTemporaries.length;
    this.statementIn(cx, s);
    this.dropTemporaries(cx, mark, s.end);
    if (s.kind === "let") this.declare(this.localAt(cx, s)!);
  }

  /** @throws {CompileError} */
  statementIn(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>, s: Ref<Stmt>): void {
    switch (s.kind) {
      case "expr": {
        this.leads(cx, s.expr);
        this.expr(cx, s.expr, undefined, true);
        // A read lent while a pause runs is made once it has, though it is written before it.
        const read: Ref<Expr> =
          s.expr.kind === "unary" ? s.expr.operand : s.expr;
        if (read.kind === "ident" && read.name.startsWith("lent "))
          this.release(cx, this.localAt(cx, read)!);
        this.finished(cx, s.expr);
        return;
      }
      case "let": {
        const d: Ref<Declarator> = s.declarations[0]!;
        const name = d.target.kind === "ident" ? d.target.name : "";
        const local = this.localAt(cx, s)!;
        const place = String(cx.tables.arenas.localOf(local).id);
        const holds = cx.tables.typing.holdsRef(
          cx.tables.arenas.localOf(local).type,
        );
        // A declaration run again by a loop makes a fresh variable, which holds nothing yet.
        this.release(cx, local);
        this.declaredAt.delete(local);
        this.addDropLocal(cx, local);
        if (d.init === undefined) {
          if (this.state !== null)
            this.state.moves.set(place, {
              start: d.start,
              end: d.end,
              note: consumer("moves.declaredWithoutValue", [name]),
              passes: copyPasses(this.passes),
              unassigned: true,
            });
          return;
        }
        this.leads(cx, d.init);
        this.expr(cx, d.init, consumer("moves.movedOwner", [PLACE, name]));
        this.revive(cx, place);
        if (holds) this.rehold(cx, local, d.init);
        return;
      }
      case "if": {
        this.leads(cx, s.cond);
        const mark = this.undroppedTemporaries.length;
        this.expr(cx, s.cond);
        const before = join(this.state, null);
        // A `matches` test's names borrow from the place it tests while the consequent runs.
        const bound: LocalId[] =
          s.cond.kind === "matchesPattern" ? this.testBound(cx, s.cond) : [];
        // A part of a value made for the test is dropped once the `if` ends, as a match's is.
        const subject = `${MATCH_TEMP}${s.cond.id}`;
        const temporary =
          s.cond.kind === "matchesPattern" &&
          bound.length > 0 &&
          this.testsTemporary(cx, s.cond.expr);
        // Any other the condition made is dropped before either branch runs.
        if (!temporary) this.dropTemporaries(cx, mark, s.cond.end);
        for (const local of bound) this.declare(local);
        if (temporary) this.subjects.set(subject, { end: s.end, by: "if" });
        if (temporary)
          this.matchTemps.push({
            place: subject,
            start: s.start,
            end: s.end,
            by: "if",
          });
        try {
          this.statements(cx, s.then);
        } finally {
          if (temporary) this.matchTemps.pop();
        }
        if (temporary) this.checkMatchTemp(cx, subject, s.end, true, "if");
        this.dropped(cx, bound, s.end);
        for (const holder of bound) this.release(cx, holder);
        const then = join(this.state, null);
        this.state = before;
        if (s.else !== undefined) this.statements(cx, s.else);
        this.state = join(then, this.state);
        return;
      }
      case "block":
      case "comptime":
      case "unsafe":
        this.statements(cx, s.body, s.end);
        return;
      // The catch runs from wherever the block raised, so from what all those points had in
      // common; after the try, either path may have run.
      case "try": {
        // A `finally` runs on every way out. It is checked from each way out's own state, once
        // per distinct state, and each way out then carries on from where it ends; the code
        // after the try carries on from the normal way out.
        const finalized = s.finalizer !== undefined;
        if (finalized) {
          const goesOn = this.jumpsOut(cx, s.finalizer!);
          let reads = this.readIn(cx, s.finalizer!);
          if (goesOn)
            this.readBeyond(cx, s.start, s.finalizer![0]!.start, reads);
          // A loop around it reads what it goes over on its next pass, or drops it as it ends.
          for (const [id, head] of this.loopReads) {
            if (head.start > s.start || head.end < s.end) continue;
            const holder = this.loopHolders.get(id);
            if (holder !== undefined) reads.add(holder);
            if (goesOn) for (const l of head.names) reads.add(l);
          }
          this.frames.push({
            kind: "finally",
            acc: null,
            start: s.start,
            end: s.end,
            exits: [],
            reads,
            goesOn,
          });
        }
        if (
          s.handler !== undefined &&
          cx.instance.caught.get(s) !== undefined
        ) {
          // The `try` made for an `await using` spans its declaration alone, before its block.
          const last =
            s.block.length > 0 ? s.block[s.block.length - 1]!.end : s.end;
          this.frames.push({
            kind: "catch",
            acc: null,
            start: s.start,
            end: last > s.end ? last : s.end,
            exits: [],
            reads: new Set<LocalId>(),
            goesOn: false,
          });
          this.statements(cx, s.block);
          const handler = this.frames.pop()!;
          const after = join(this.state, null);
          this.state = handler.acc;
          // A raise left the block wherever it was, its variables gone by the catch.
          const gone1 = this.scopedList(cx, s.block);
          this.dropped(
            cx,
            gone1,
            s.block.length > 0 ? s.block[s.block.length - 1]!.end : s.start,
          );
          const caught =
            s.param !== undefined ? this.localAt(cx, s) : undefined;
          const handlerEnd =
            s.handler.length > 0 ? s.handler[s.handler.length - 1]!.end : s.end;
          this.pushDropScope(
            cx,
            s.handler.length > 0 ? s.handler[0]!.start : s.start,
            handlerEnd,
          );
          if (caught !== undefined) {
            this.revive(cx, String(cx.tables.arenas.localOf(caught).id));
            this.addDropLocal(cx, caught);
          }
          this.statementsInScope(cx, s.handler);
          this.popDropScope(cx, handlerEnd);
          if (caught !== undefined)
            this.dropped(
              cx,
              [caught],
              s.handler.length > 0
                ? s.handler[s.handler.length - 1]!.end
                : s.start,
            );
          this.state = join(after, this.state);
        } else this.statements(cx, s.block);
        if (!finalized) return;
        const fin = this.frames.pop()!;
        const normal = join(this.state, null);
        // Ways out that reach the finally in the same state share one check of it, which keeps
        // nested finallies from multiplying the work.
        let ends: [State, State][] = [];
        let after: State = null;
        // What only a generator's `finally` throwing leads to is checked after the ordinary ways out,
        // whose errors don't blame it.
        for (const late of [false, true]) {
          for (const exit of fin.exits) {
            if (exit.kind === "cancel" || holdsLate(exit.acc) !== late)
              continue;
            this.state = this.finish(cx, s, exit.acc, ends);
            if (exit.kind === "raise") this.raising(cx);
            else if (exit.kind === "return") this.returning(cx);
            else this.jumping(cx, exit.target!, exit.which!);
          }
          if (!late) after = this.finish(cx, s, normal, ends);
        }
        // A cancel is checked last: an error another way out has too is told without it.
        // For an async function (not an async generator), dropping or cancelling a suspended
        // future is synchronous and cannot await an async `finally` block, so a pausing `finally`
        // is skipped on cancel while enclosing sync `finally` blocks and `Symbol.dispose`
        // destructors still run.
        const asyncFinallySkippedOnCancel =
          cx.f.async === true &&
          cx.f.generator !== true &&
          pauses({ of: "stmts", node: s.finalizer! });
        for (const exit of fin.exits) {
          if (exit.kind !== "cancel") continue;
          const pause = { ...exit.pause! };
          if (asyncFinallySkippedOnCancel) {
            this.state = join(exit.acc, null);
            let gone = this.scopedList(cx, s.block);
            const caught =
              s.param !== undefined ? this.localAt(cx, s) : undefined;
            if (caught !== undefined) gone.push(caught);
            if (s.handler !== undefined)
              for (const x of this.scopedList(cx, s.handler)) gone.push(x);
            const tail =
              s.handler !== undefined && s.handler.length > 0
                ? s.handler[s.handler.length - 1]!.end
                : s.block.length > 0
                  ? s.block[s.block.length - 1]!.end
                  : s.start;
            this.dropped(cx, gone, tail);
            this.canceling(cx, pause);
            continue;
          }
          try {
            this.state = this.finish(
              cx,
              s,
              this.reaching(exit.acc, fin.reads),
              ends,
            );
          } catch (e) {
            throw leftAt(e, pause);
          }
          this.canceling(cx, pause);
        }
        this.state = after;
        return;
      }
      case "while":
      case "doWhile":
        this.loop(cx, s);
        return;
      case "for":
        this.pushDropScope(cx, s.start, s.end, s.id, true);
        if (s.init !== undefined) this.statement(cx, s.init);
        this.loop(cx, s);
        this.popDropScope(cx, s.end);
        return;
      // The loop reads its array once and keeps it lent, shared, until it ends; its variable,
      // when it is a reference, borrows the array as well.
      case "forOf": {
        let names = new Set<LocalId>();
        this.readsOf(cx, { of: "expr", node: s.right }, names);
        this.loopReads.set(s.id, { start: s.start, end: s.end, names });
        this.leads(cx, s.right);
        const mark = this.undroppedTemporaries.length;
        // Like JavaScript closing a generator when its loop ends, the loop takes one it owns.
        const taken = cx.instance.types.get(s.right);
        if (
          taken !== undefined &&
          !this.isRef(cx, taken) &&
          (cx.tables.typing.yieldsOf(taken) ??
            cx.tables.typing.yieldsOf(taken, true)) !== undefined
        ) {
          this.overGenerator(cx, s, taken, mark);
          return;
        }
        this.cloneSite(cx, s.right, true);
        this.expr(cx, s.right);
        const changes = this.headRead(cx, s.right, mark);
        // A fixed array with no one place is copied for the loop, whose variable refers into that.
        const copied =
          cx.instance.concrete &&
          taken !== undefined &&
          this.record(cx, taken)?.kind === "fixed" &&
          !this.places(cx).loopsInPlace(s.right);
        const place = copied ? undefined : this.key(cx, s.right);
        const chosen = this.places(cx).given(s.right);
        if (chosen?.passing === true) throw choiceCopied(s.right);
        const each = cx.instance.locals.getById(s.left.id)!;
        const eachRef = cx.tables.typing.holdsRef(
          cx.tables.arenas.localOf(each).type,
        );
        // A string's loop holds a reference of its own, so its variable stays free to change.
        const text =
          (this.coercions.get(s.right.id) ?? cx.instance.types.get(s.right)) ===
          "string";
        // An `Iterable<T>` parameter's loop gives owned values, through the `[Symbol.iterator]()`
        // call it makes of a class, or at the definition, where nothing says what it stands for.
        const owning =
          text ||
          s.await ||
          (cx.instance.iterators !== undefined &&
            cx.instance.iterators.has(s)) ||
          (taken !== undefined &&
            cx.tables.typing.iterableElement(taken) !== undefined &&
            cx.tables.typing.lower(taken) === taken);
        if (place !== undefined && this.state !== null && !text) {
          const at2 = this.spot(cx, s.right);
          const mutable = s.mutable === true;
          this.free(cx, place, at2, mutable ? "lend mutably" : "lend");
          if (this.state !== null)
            this.state.loans.set(s.right.start as f64, {
              place,
              mutable,
              start: s.right.start,
              end: s.right.end,
              holders: new Set(),
              call: "the loop",
              loop: true,
            });
          if (cx.tables.session.borrows !== undefined) {
            const text = `'${this.pathOf(cx, place)}' is lent to the 'for...of' loop`;
            this.log(cx, {
              kind: "lend",
              start: s.right.start,
              end: s.right.end,
              text,
            });
          }
          if (eachRef && this.state !== null)
            this.state.loans.set(-(s.start as f64) - 1, {
              place: `${place}.[]`,
              mutable,
              start: s.right.start,
              end: s.right.end,
              holders: new Set([each]),
            });
          // An array reached through a reference keeps what that reference borrows lent until
          // the loop ends, and an element that is a reference holds it too.
          // One holder per loop, so passes over it reach the same state and the check settles.
          const holder = this.loopHolder(cx, s);
          this.inherit(cx, holder, s.right);
          if (eachRef) {
            const within = taken !== undefined && this.lendsBuffer(cx, taken);
            this.inherit(cx, each, s.right, within);
            // The elements of a copy in new blocks go with it, when the loop runs again.
            if (this.inRemade(cx, s.right))
              this.keptCopy(cx, each, s.right, undefined);
          }
        } else if (chosen !== undefined) {
          // The loop and its variable borrow each place the choice may give, and its variable
          // points into what the choice makes, which is dropped as the loop ends.
          const holder = this.loopHolder(cx, s);
          this.holdChosen(cx, s.right, holder, undefined);
          if (eachRef)
            this.holdChosen(cx, s.right, each, -(s.start as f64) - 1);
          if (eachRef && (chosen.made.length > 0 || this.inRemade(cx, s.right)))
            this.lendTemporary(cx, s, each);
        } else if (
          this.state !== null &&
          !text &&
          this.fromCallProjected(cx, s.right)
        ) {
          // Over a reference a call gave, or a field or element of one, the loop keeps what that
          // reference borrows lent until it ends.
          const holder = this.loopHolder(cx, s);
          this.indirectHold++;
          try {
            this.holdProjected(cx, holder, s.right);
            if (eachRef) this.holdProjected(cx, each, s.right);
          } finally {
            this.indirectHold--;
          }
          // A value the call made, or a copy in new blocks of a part of what it gave, is a
          // temporary, which a variable lent an element refers into.
          if (
            !owning &&
            this.lentElement(cx, each, taken) &&
            (this.madeByValue(cx, s.right) || this.inRemade(cx, s.right))
          )
            this.lendTemporary(cx, s, each);
        } else if (
          this.state !== null &&
          !text &&
          place === undefined &&
          cx.tables.typing.holdsRef(cx.instance.types.get(s.right) ?? "void")
        ) {
          // Over a temporary holding references, the loop and its variable hold what it did.
          const holder = this.loopHolder(cx, s);
          this.indirectHold++;
          try {
            this.hold(cx, holder, s.right);
            if (eachRef) this.hold(cx, each, s.right);
          } finally {
            this.indirectHold--;
          }
          // A variable lent an element refers into the temporary as well.
          if (!owning && this.lentElement(cx, each, taken))
            this.lendTemporary(cx, s, each);
        } else if (this.state !== null && !text && !owning && eachRef) {
          // Over a temporary, the variable refers into it, and it is dropped as the loop ends.
          this.lendTemporary(cx, s, each);
        }
        // Through a `Mut` in whichever holder a choice gives, the loop reads that holder's array.
        let read: usize = 0;
        if (place === undefined && !text)
          for (const given of this.givenPlaces(cx, s.right)) {
            const spot = this.spot(cx, s.right);
            this.free(cx, given, spot, "lend");
            const key = partKey(s.right.start, read);
            read += 1;
            if (this.state !== null)
              this.state.loans.set(key, {
                place: given,
                mutable: false,
                start: s.right.start,
                end: s.right.end,
                holders: new Set(),
                call: "the loop",
                loop: true,
              });
          }
        this.loopedPastDrops(cx, s, changes);
        // Each pass may end the loop, like a condition that may be false. Each pass gives a
        // string's variable a new string, and a Channel's the value it received, which it owns.
        const revived = owning
          ? String(cx.tables.arenas.localOf(each).id)
          : undefined;
        const temp = {
          id: s.id,
          key: -(s.start as f64) - 1,
          start: s.start,
          end: s.end,
          at: s.right.start,
          to: s.right.end,
          each,
        };
        this.loopTemps.push(temp.clone());
        try {
          this.loop(cx, s, revived);
        } finally {
          this.loopTemps.pop();
        }
        if (place === undefined) this.loopTempKept(cx, temp);
        // Only the loop's own loan ends with it: a receiver's loan sits at the same offset, and
        // stays for whatever the body kept once the loop and its variable let go of it.
        if (this.state !== null) {
          let own: f64[] = [];
          for (const [at, loan] of this.state.loans)
            if (loan.loop === true && Math.floor(at) === (s.right.start as f64))
              own.push(at);
          for (const at of own) this.state.loans.delete(at);
        }
        const done = this.loopHolders.get(s.id);
        if (done !== undefined) this.release(cx, done);
        this.release(cx, each);
        return;
      }
      case "labeled": {
        this.exits.set(s.id, null);
        this.pushDropScope(cx, s.start, s.end, s.id);
        this.statement(cx, s.body);
        this.popDropScope(cx, s.end);
        this.state = join(this.state, this.exits.get(s.id) ?? null);
        const gone3 = this.scoped(cx, s.body);
        this.dropped(cx, gone3, s.end);
        for (const local of this.inside(cx, s.body)) this.release(cx, local);
        return;
      }
      case "switch": {
        const mark = this.undroppedTemporaries.length;
        this.leads(cx, s.discriminant);
        this.expr(cx, s.discriminant);
        const discOwn = cx.instance.types.get(s.discriminant);
        const discCoerced = this.coercions.get(s.discriminant.id);
        const forceDisc =
          (discOwn !== undefined &&
            cx.tables.typing.holdsMoveOnly(this.deref(cx, discOwn))) ||
          (discCoerced !== undefined &&
            cx.tables.typing.holdsMoveOnly(this.deref(cx, discCoerced)));
        let loanIdx: { n: usize } = { n: 0 };
        this.lendReadPlaces(
          cx,
          s.discriminant,
          forceDisc,
          SWITCHING,
          s.id,
          s.start,
          loanIdx,
        );
        this.exits.set(s.id, null);
        let caseEntries: State[] = [];
        for (const c of s.cases) {
          if (c.test !== undefined) {
            this.expr(cx, c.test);
            caseEntries.push(releaseCallFrom(this.state, s.id));
          } else {
            caseEntries.push(null);
          }
        }
        this.releaseCallAt(s.id);
        this.dropTemporaries(cx, mark, s.discriminant.end);
        const afterTests = join(this.state, null);
        let falling: State = null;
        let caseIdx: usize = 0;
        this.pushDropScope(cx, s.start, s.end, s.id);
        for (const c of s.cases) {
          if (c.test !== undefined)
            this.state = join(caseEntries[caseIdx]!, falling);
          else this.state = join(afterTests, falling);
          caseIdx++;
          this.statements(cx, c.body);
          falling = join(this.state, null);
        }
        this.popDropScope(cx, s.end);
        this.state = join(
          join(falling, this.exits.get(s.id) ?? null),
          s.cases.some((c) => c.test === undefined) ? null : afterTests,
        );
        const gone4 = this.scoped(cx, s);
        this.dropped(cx, gone4, s.end);
        for (const local of this.inside(cx, s)) this.release(cx, local);
        return;
      }
      case "break":
      case "continue": {
        const target = cx.instance.jumps.get(s)!;
        this.recordJumpDrops(cx, s.end, s.kind, target.id);
        this.jumping(
          cx,
          { id: target.id, start: target.start, end: target.end },
          s.kind,
        );
        this.state = null;
        return;
      }
      // A thrown value leaves with the error, as a returned one does, or goes to a catch.
      case "throw":
        this.leads(cx, s.value);
        this.expr(cx, s.value, consumer("moves.movedThrow", [PLACE]));
        this.recordThrowDrops(cx, s.end);
        this.raising(cx);
        this.state = null;
        return;
      case "return":
        this.returns(cx, s);
        return;
    }
  }

  // Drops the temporaries a `for...of` head made since there were `mark`, once the loop has what it
  // goes over, giving the places their drops may change.
  /** @throws {CompileError} */
  private headRead(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    head: Ref<Expr>,
    mark: usize,
  ): { by: LocalId; place: string }[] {
    this.givenPastDrops(cx, head, head.start);
    let changes: { by: LocalId; place: string }[] = [];
    for (const by of this.undroppedTemporaries.slice(mark as i64))
      if (this.changers.has(by))
        for (const place of this.changesOf(cx, by)) changes.push({ by, place });
    this.dropTemporaries(cx, mark, head.end);
    return changes;
  }

  // Checks that a loop reading its array where it lives keeps nothing lent that `changes`, made as
  // its head's temporaries were dropped, may free.
  /** @throws {CompileError} */
  private loopedPastDrops(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
    changes: Ref<{ by: LocalId; place: string }[]>,
  ): void {
    const type = cx.instance.types.get(s.right);
    if (this.state === null || changes.length === 0 || type === undefined)
      return;
    const over = this.deref(cx, type);
    const holder = this.loopHolders.get(s.id);
    let found: { by: LocalId; loan: Loan } | undefined = undefined;
    for (const change of changes)
      for (const [at, loan] of this.state.loans)
        if (
          found === undefined &&
          ((loan.loop === true && Math.floor(at) === (s.right.start as f64)) ||
            (holder !== undefined && loan.holders.has(holder))) &&
          this.freesLooped(cx, change.place, loan, over)
        )
          found = { by: change.by, loan: copyLoan(loan) };
    if (found === undefined) return;
    const lent = this.pathOf(cx, found.loan.place);
    let out = catalogued(
      "E0203",
      "moves.changedByDrop",
      [lent, "a 'for...of' loop"],
      s.right.start,
      s.right.end,
    );
    out.notes.push(this.changedBy(cx, found.by, lent));
    throw out;
  }

  // A loop over a generator it owns, a value of type `taken`.
  /** @throws {CompileError} */
  private overGenerator(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
    taken: Type,
    mark: usize,
  ): void {
    this.expr(cx, s.right, consumer("moves.movedForOf", [PLACE]));
    this.headRead(cx, s.right, mark);
    // What the generator borrows stays lent until the loop ends.
    const holder = this.loopHolder(cx, s);
    const eachName = cx.tables.arenas.localOf(
      cx.instance.locals.getById(s.left.id)!,
    ).name;
    this.generatorLoops.set(holder, eachName === "%");
    if (this.key(cx, s.right) !== undefined) this.inherit(cx, holder, s.right);
    else this.hold(cx, holder, s.right);
    // Each pass of a `for await` loop pauses for the generator's next value.
    if (s.await) this.suspended(cx, s.right, "await");
    // A reference it yields borrows what the generator does, as long as the loop's holder.
    const eachLocal = cx.instance.locals.getById(s.left.id)!;
    if (cx.tables.typing.holdsRef(cx.tables.arenas.localOf(eachLocal).type))
      this.inheritFrom(cx, eachLocal, holder);
    // Each pass gives the variable a new value, which it owns.
    const each = String(cx.tables.arenas.localOf(eachLocal).id);
    if (
      s.await
        ? cx.tables.typing.changesWhenLeft(taken)
        : cx.tables.typing.changesWhenDropped(taken)
    )
      this.changers.add(holder);
    this.loop(cx, s, each);
    this.changedByDrops(cx, [holder], s.end);
    // The loop took the generator, which is gone with what it borrowed once the loop ends.
    this.release(cx, holder);
  }

  /** @throws {CompileError} */
  private returns(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    s: Ref<Extract<Stmt, { kind: "return" }>>,
  ): void {
    // A `return` in a match arm hands its value to the match and leaves the arm.
    if (cx.instance.jumps.has(s)) {
      const arm = cx.instance.jumps.get(s)!;
      const [consume, discarded] = this.arms.get(arm.id)!;
      if (s.value !== undefined) {
        const given = this.moveOnlyConsume(
          cx,
          s.value,
          s.value,
          consume,
          "this match",
          discarded,
        );
        this.leads(cx, s.value);
        this.expr(cx, s.value, given, discarded);
        this.rejectMatchTempReturn(cx, s.value, arm.start);
        this.givenPastDrops(cx, s.value, arm.start);
      }
      this.recordJumpDrops(cx, s.end, "break", arm.id, "return");
      this.jumping(cx, { id: arm.id, start: arm.start, end: arm.end }, "break");
      this.state = null;
      return;
    }
    if (s.value !== undefined) {
      this.leads(cx, s.value);
      this.expr(cx, s.value, consumer("moves.movedReturn", [PLACE]));
      // An arrow's expression body may be a call returning nothing.
      if (cx.instance.types.has(s.value)) {
        this.returned(cx, s.value);
        this.givenPastDrops(cx, s.value, 0);
      }
    }
    this.recordExitDrops(cx, s.end, "return", 0);
    this.returning(cx);
    this.state = null;
  }

  // A loop runs its body until nothing new has moved or been lent by the time it comes round
  // again, so a move late in the body is caught at a use early in it.
  /** @throws {CompileError} */
  // Checks a loop until a pass changes nothing: its condition, a `for...of` loop's variable
  // given its new value (`revived`, when it owns that value), the body and a `for` loop's update.
  /** @throws {CompileError} */
  loop(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    s: Ref<Stmt>,
    revived?: string,
  ): void {
    const closing = this.closingLoop(cx, s);
    if (closing === undefined) {
      this.looped(cx, s, revived);
      return;
    }
    this.closing.push(closing);
    try {
      this.looped(cx, s, revived);
    } finally {
      this.closing.pop();
    }
  }

  // A `for...of` loop over a generator whose `return()` may throw, or undefined for any other.
  private closingLoop(
    this: Ref<this>,
    cx: Ref<MoveCx<T, B, I>>,
    s: Ref<Stmt>,
  ): Closing | undefined {
    if (s.kind !== "forOf") return undefined;
    const via = cx.instance.iterators?.get(s);
    const over = cx.instance.types.get(via ?? s.right);
    if (over === undefined) return undefined;
    const generator = this.deref(cx, over);
    if (cx.tables.typing.kindOf(generator) !== "generator") return undefined;
    const late = cx.tables.typing.throwsWhenClosed(generator as GeneratorType, {
      start: s.start,
      end: s.end,
    });
    if (late === undefined) return undefined;
    return {
      id: s.id,
      start: s.start,
      end: s.end,
      owns: s.await || !this.isRef(cx, over),
      frames: this.frames.length,
      late,
    };
  }

  /** @throws {CompileError} */
  private looped(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    s: Ref<Stmt>,
    revived?: string,
  ): void {
    const bodyFirst = s.kind === "doWhile";
    const entry = join(this.state, null);
    if (
      this.frames.length === 0 &&
      !this.gathering &&
      !this.loopEscaped.has(s.id)
    ) {
      const cached = this.loopMemo.get(s.id);
      if (
        cached !== undefined &&
        same(cached.entry, entry) &&
        lateAlike(cached.entry, entry) &&
        movesAlike(cached.entry, entry)
      ) {
        if (cached.quiet) this.preempts.add(s.id);
        else this.preempts.delete(s.id);
        this.state = join(cached.left, null);
        return;
      }
    }
    let back: State = null;
    const shown =
      s.kind === "forOf"
        ? "for...of"
        : s.kind === "doWhile"
          ? "do...while"
          : s.kind === "while"
            ? "while"
            : "for";
    this.loopHeads.set(s.id, { start: s.start, end: s.end, shown });
    this.loopActive.push(s.id);
    try {
      for (let pass: usize = 0; ; pass++) {
        this.passes.set(s.id, pass);
        this.state = join(entry, back);
        this.exits.set(s.id, null);
        this.nexts.set(s.id, null);
        // Each pass of a `for await` loop waits for its next value.
        if (s.kind === "forOf" && s.await)
          this.canceling(cx, {
            what: "await",
            start: s.right.start,
            end: s.right.end,
          });
        // The loop ends when its condition is false, or by a `break`.
        let leaving: State = null;
        if (!bodyFirst) leaving = this.loopTest(cx, s);
        if (revived !== undefined) this.revive(cx, revived);
        if (
          s.kind === "while" ||
          s.kind === "doWhile" ||
          s.kind === "for" ||
          s.kind === "forOf"
        ) {
          this.pushDropScope(cx, s.start, s.end, s.id, false);
          if (s.kind === "forOf" && revived !== undefined)
            this.addDropLocal(cx, cx.instance.locals.getById(s.left.id)!);
          this.statementsInScope(cx, s.body);
          this.popDropScope(cx, s.end);
        }
        this.state = join(this.state, this.nexts.get(s.id) ?? null);
        // However a pass ended, `continue` included, its body's variables are gone, and a holder
        // used anywhere in the loop is used again on the next pass.
        const gone5 =
          s.kind === "for" ? this.scopedList(cx, s.body) : this.scoped(cx, s);
        this.dropped(cx, gone5, s.end - 1);
        // References declared in the body are gone by the time the loop comes round or ends,
        // however it left the body; a `for` loop's initializer outlives every pass.
        for (const local of s.kind === "for"
          ? this.insideList(cx, s.body)
          : this.inside(cx, s))
          this.release(cx, local);
        if (bodyFirst) leaving = this.loopTest(cx, s);
        else if (
          s.kind === "for" &&
          s.update !== undefined &&
          s.update.kind === "sequence"
        )
          for (const part of s.update.exprs) {
            const mark = this.undroppedTemporaries.length;
            this.leads(cx, part);
            this.expr(cx, part, undefined, true);
            this.dropTemporaries(cx, mark, part.end);
          }
        else if (s.kind === "for" && s.update !== undefined) {
          const mark = this.undroppedTemporaries.length;
          this.leads(cx, s.update);
          this.expr(cx, s.update, undefined, true);
          this.dropTemporaries(cx, mark, s.update.end);
        }
        leaving = join(leaving, this.exits.get(s.id) ?? null);
        const after = join(this.state, null);
        const quiet = this.preemptible(cx, s.end - 1);
        this.state = leaving;
        // However the loop ended, `break` included, its variables are gone.
        const gone6 = this.scoped(cx, s);
        this.dropped(cx, gone6, s.end);
        for (const local of this.inside(cx, s)) this.release(cx, local);
        const left = join(this.state, null);
        this.state = after;
        const next = join(back, this.state);
        if (same(next, back)) {
          this.passes.delete(s.id);
          // An enclosing loop's later pass may lend more here, and decides.
          if (quiet) this.preempts.add(s.id);
          else this.preempts.delete(s.id);
          if (
            this.frames.length === 0 &&
            !this.gathering &&
            !this.loopEscaped.has(s.id)
          )
            this.loopMemo.set(s.id, {
              entry: join(entry, null),
              left: join(left, null),
              quiet,
            });
          this.state = left;
          return;
        }
        back = next;
      }
    } finally {
      this.loopActive.pop();
    }
  }

  // Whether a task may stop at a loop's back-edge, at `at`, to let others run: in a written async
  // function, not a generator, with nothing lent that is used after. Not in a `finally`, which a
  // cancel runs to its end with no later poll to go on in, nor in a match partway through an
  // expression that has given values already.
  preemptible(cx: Ref<MoveCx<T, B, I>>, at: usize): boolean {
    if (
      this.state === null ||
      cx.f.async !== true ||
      cx.f.generator === true ||
      cx.f.start >= STD_BASE ||
      this.finalizing > 0 ||
      this.midway > 0
    )
      return false;
    for (const loan of this.state.loans.values())
      if (this.live(cx, loan, at)) return false;
    // A task cancelled there runs each `finally` around it, and the disposers of what it drops.
    for (const place of this.state.moves.keys()) {
      const moved = this.rootOf(place);
      if (moved !== undefined && this.frames.some((f) => f.reads.has(moved)))
        return false;
    }
    return true;
  }

  // Notes the matches in `e` a loop in one of whose arms may stop: those that run before their
  // statement has given a value, and those after `first`, the first value it gave, which may stop
  // where codegen finds that nothing since then is held, as after a constant.
  private leads(
    this: Mut<this>,
    cx: Ref<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    first?: usize,
  ): void {
    switch (e.kind) {
      case "match":
        this.leading.add(e.id);
        if (first === undefined) this.behind.delete(e.id);
        else this.behind.set(e.id, first);
        this.leads(cx, e.subject, first);
        return;
      case "assign":
        if (
          (e.op === "=" ||
            e.op === "&&=" ||
            e.op === "||=" ||
            e.op === "??=") &&
          fixedPlace(e.target)
        )
          this.leads(cx, e.value, first);
        return;
      case "binary":
        this.leads(cx, e.left, first);
        if (e.op === "&&" || e.op === "||" || e.op === "??")
          this.leads(cx, e.right, first);
        else this.leads(cx, e.right, first ?? e.left.id);
        return;
      case "conditional":
        this.leads(cx, e.cond, first);
        this.leads(cx, e.then, first);
        this.leads(cx, e.else, first);
        return;
      case "unary":
        this.leads(cx, e.operand, first);
        return;
      case "member":
        this.leads(cx, e.object, first);
        return;
      case "index":
        this.leads(cx, e.object, first);
        if (e.object.kind === "ident") this.leads(cx, e.index, first);
        return;
      case "nonNull":
      case "as":
      case "satisfies":
      case "unsafe":
        this.leads(cx, e.expr, first);
        return;
      case "pipe":
        this.leads(cx, e.value, first);
        return;
      case "sequence":
        for (const x of e.exprs) this.leads(cx, x, first);
        return;
      case "template":
        this.leadsEach(cx, e.exprs, first);
        return;
      case "call": {
        const callee: Ref<Expr> = e.callee;
        if (callee.kind === "ident") {
          if (!cx.instance.locals.has(callee))
            this.leadsEach(cx, e.args, first);
        } else if (callee.kind === "member") {
          // `Math` and `console` are names of no value.
          if (
            callee.object.kind === "ident" &&
            !cx.instance.types.has(callee.object)
          )
            this.leadsEach(cx, e.args, first);
          else {
            this.leads(cx, callee.object, first);
            this.leadsEach(cx, e.args, first ?? callee.object.id);
          }
        }
        return;
      }
      case "new":
        if (e.args !== undefined) this.leadsEach(cx, e.args, first);
        return;
      case "array": {
        let after = first;
        for (const x of e.elements) {
          if (x === undefined || x.kind === "spread") return;
          this.leads(cx, x, after);
          if (after === undefined) after = x.id;
        }
        return;
      }
      case "object": {
        let after = first;
        for (const p of e.props) {
          if (p.kind !== "property") return;
          this.leads(cx, p.value, after);
          if (after === undefined) after = p.value.id;
        }
        return;
      }
      default:
        return;
    }
  }

  // `leads` for values made in order.
  private leadsEach(
    this: Mut<this>,
    cx: Ref<MoveCx<T, B, I>>,
    list: Ref<Expr[]>,
    first?: usize,
  ): void {
    let after = first;
    for (const x of list) {
      if (x.kind === "spread") return;
      this.leads(cx, x, after);
      if (after === undefined) after = x.id;
    }
  }

  // Runs a loop's condition, giving the state the loop leaves in when it is false: none for a
  // loop with no condition, or `true`, which ends only by a `break`. Each pass of a `for...of`
  // loop may end it.
  /** @throws {CompileError} */
  loopTest(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>, s: Ref<Stmt>): State {
    if (s.kind === "forOf") {
      this.nextPass(cx, s);
      return join(this.state, null);
    }
    if (s.kind === "for")
      return s.test !== undefined ? this.condition(cx, s.test) : null;
    if (s.kind === "while" || s.kind === "doWhile")
      return this.condition(cx, s.cond);
    return null;
  }

  /** @throws {CompileError} */
  condition(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>, t: Ref<Expr>): State {
    const mark = this.undroppedTemporaries.length;
    this.leads(cx, t);
    this.expr(cx, t);
    this.dropTemporaries(cx, mark, t.end);
    return t.kind === "bool" && t.value ? null : join(this.state, null);
  }

  // The holder of what a `for...of` loop keeps lent while it runs: one per loop, so passes over
  // it reach the same state and the check settles.
  loopHolder(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>, s: Ref<Stmt>): LocalId {
    let holder = this.loopHolders.get(s.id);
    if (holder === undefined)
      holder = cx.tables.arenas.addLocal({
        name: "for...of",
        type: "void",
        mutable: false,
        param: false,
        id: SYNTHETIC + s.start,
      }).localId;
    this.loopHolders.set(s.id, holder);
    this.last.set(holder, s.end as f64);
    const over =
      s.kind === "forOf" ? cx.instance.types.get(s.right) : undefined;
    if (over !== undefined) this.loopsOver.set(holder, over);
    return holder;
  }

  // Evaluates an expression. `consume` says how its value is handed over, when it is; a
  // value that is only read, like a receiver or an operand, is borrowed. A statement's value
  // is discarded.
  /** @throws {CompileError} */
  expr(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    consume?: Consumer,
    discarded = false,
  ): void {
    checkStack(cx.tables.checkFloor, e.start, e.end);
    this.exprIn(cx, e, consume, discarded);
    if (this.leavesTemporary(cx, e, consume)) this.keepTemporary(cx, e);
    // A getter or a setter that throws raises where it is read or written.
    if (
      (e.kind === "member" || e.kind === "assign" || e.kind === "update") &&
      cx.instance.raises.has(e)
    )
      this.raising(cx);
    if (this.bases.has(e.id) && !this.afterBase.has(e.id))
      this.afterBase.set(e.id, join(this.state, null));
  }

  // Ends a chain whose base is node `base`: the links after the base may not have run, so what
  // the base left, or for a base read as a place, which changes nothing, the state from before
  // the chain, is joined in. The chain that began watching the base stops.
  chainEnd(
    this: Mut<this>,
    base: usize,
    before: Ref<State>,
    owns: boolean,
  ): void {
    const left = this.afterBase.has(base)
      ? join(this.afterBase.get(base)!, null)
      : join(before, null);
    this.state = join(left, this.state);
    if (!owns) return;
    this.bases.delete(base);
    this.afterBase.delete(base);
  }

  // Whether a resumed frame finds each reference a value of `type` holds, to move it with itself:
  // one in the value's own fields, to a value holding none.
  private refsInFields(cx: Ref<MoveCx<T, B, I>>, type: Type): boolean {
    if (!cx.tables.typing.holdsRef(type)) return true;
    const r = this.record(cx, type);
    if (r === undefined) return true;
    if (r.kind === "ref") return !cx.tables.typing.holdsRef(r.to);
    if (r.kind !== "object" && r.kind !== "class") return false;
    if (
      r.kind === "class" &&
      r.base !== undefined &&
      !this.refsInFields(cx, r.base)
    )
      return false;
    for (const f of r.fields) if (!this.refsInFields(cx, f.type)) return false;
    return true;
  }

  // Whether a resume finds this generator's frame wherever it moved and moves the references it
  // holds into itself, as codegen's `relocateFrame` does once the frame records its place: an
  // async generator's always, another's when a match in it pauses. Other reasons a frame records
  // its place aren't counted, so a loan is only ever treated as moved where it is.
  relocates(this: Mut<this>, cx: Ref<MoveCx<T, B, I>>): boolean {
    if (this.relocating !== undefined) return this.relocating;
    const found =
      cx.f.generator === true &&
      (cx.f.async === true || pausingMatch(cx.statements));
    this.relocating = found;
    return found;
  }

  // Whether every reference a value of `type` holds is a pointer to a value of `to`.
  private onlyPointsAt(
    cx: Ref<MoveCx<T, B, I>>,
    type: Type,
    to: Type,
  ): boolean {
    if (!cx.tables.typing.holdsRef(type)) return true;
    const r = this.record(cx, type);
    if (r === undefined) return true;
    if (r.kind === "ref") return r.to === to;
    if (r.kind === "array" || r.kind === "fixed")
      return this.onlyPointsAt(cx, r.element, to);
    if (r.kind === "union") {
      for (const m of r.members)
        if (!this.onlyPointsAt(cx, m, to)) return false;
      return true;
    }
    if (r.kind !== "object" && r.kind !== "class") return false;
    if (
      r.kind === "class" &&
      r.base !== undefined &&
      !this.onlyPointsAt(cx, r.base, to)
    )
      return false;
    for (const f of r.fields)
      if (!this.onlyPointsAt(cx, f.type, to)) return false;
    return true;
  }

  // The names of an arm that hold references hold what the subject their match made does, as a
  // `const` given the subject would, which refuses a reference to a temporary too. A paused frame
  // moves a reference in the subject it keeps, or in a name bound by value, with itself, so a
  // name of `pointing`, which points into the subject, and a name that is such a value hold their
  // loans apart from the others', marked. A name pointing at a part holding no reference holds none.
  /** @throws {CompileError} */
  private holdSubject(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    subject: Ref<Expr>,
    names: Ref<LocalId[]>,
    pointing: Ref<LocalId[]>,
  ): void {
    const shifts = this.relocates(cx);
    if (this.state === null) return;
    const first = cx.tables.arenas.localOf(names[0]!);
    const gathering = cx.tables.arenas.addLocal({
      name: first.name,
      type: first.type,
      mutable: false,
      param: false,
      id: SYNTHETIC * 2 + first.id,
    }).localId;
    // A name of a call's result that is a reference holds what it always did, a plain loan.
    const called = this.fromCallProjected(cx, subject);
    if (called) this.holdProjected(cx, gathering, subject);
    else this.hold(cx, gathering, subject);
    const type = this.coercionOf(cx, subject) ?? cx.instance.types.get(subject);
    if (this.state === null) return;
    const moved = shifts && type !== undefined && this.refsInFields(cx, type);
    let inside: LocalId[] = [];
    let copied: LocalId[] = [];
    for (const n of names) {
      const held = cx.tables.arenas.localOf(n).type;
      if (pointing.includes(n)) {
        if (!called && !cx.tables.typing.holdsRef(this.deref(cx, held)))
          continue;
        if (!called && moved) {
          this.pointers.set(n, this.deref(cx, held));
          inside.push(n);
        } else copied.push(n);
      } else if (
        shifts &&
        !(called && this.isRef(cx, held)) &&
        this.refsInFields(cx, held)
      ) {
        inside.push(n);
      } else copied.push(n);
    }
    let gathered: f64[] = [];
    for (const [at, loan] of this.state.loans)
      if (loan.holders.has(gathering)) gathered.push(at);
    for (const at of gathered) {
      let loan = copyLoan(this.state.loans.get(at)!);
      loan.holders.delete(gathering);
      if (loan.indirect !== undefined) loan.indirect.delete(gathering);
      const marked = loan.inSubject === true;
      for (const n of marked ? inside : copied) {
        loan.holders.add(n);
        if (loan.place === TEMPORARY) markIndirect(loan, n);
      }
      if (loan.holders.size === 0 && loan.call === undefined)
        this.state.loans.delete(at);
      else this.state.loans.set(at, copyLoan(loan));
      if (marked) heldBeside(this.state.loans, at, loan, copied, false);
      else heldBeside(this.state.loans, at, loan, inside, true);
    }
  }

  // A part read through a reference no variable holds, as a top-level const's or what a call or a
  // getter gives, is copied out. A change to a copy of an Atomic or a Lock would be lost, and a
  // copy of a `Mut` would change what a shared reference only lends to be read.
  /** @throws {CompileError} */
  private changesInCopy(cx: Ref<MoveCx<T, B, I>>, e: Ref<Expr>): void {
    const type = cx.instance.types.get(e);
    if (type === undefined || cx.instance.calls.has(e) || this.isRef(cx, type))
      return;
    const inner = cx.tables.typing.holdsInterior(type);
    if (
      inner === undefined &&
      cx.tables.typing.holdsMut(type) &&
      this.reachedShared(cx, e)
    )
      throw catalogued(
        "E0202",
        "moves.mutCopied",
        [this.text(cx, e), cx.tables.typing.show(type)],
        e.start,
        e.end,
      );
    if (inner === undefined) return;
    if (!this.partOfPointee(cx, e)) return;
    throw catalogued(
      "E0202",
      "moves.interiorCopied",
      [
        this.text(cx, e),
        cx.tables.typing.rec(inner).which,
        cx.tables.typing.show(type),
      ],
      e.start,
      e.end,
    );
  }

  // Whether `e` is, or a choice in it may give, what is only reached through a shared reference.
  private reachedShared(cx: Ref<MoveCx<T, B, I>>, e: Ref<Expr>): boolean {
    const type = cx.instance.types.get(e);
    const ref =
      type === undefined
        ? undefined
        : this.isRef(cx, type)
          ? type
          : cx.tables.typing.optionRef(type);
    if (ref !== undefined) return !cx.tables.typing.rec(ref).mutable;
    switch (e.kind) {
      case "member":
        return !cx.instance.calls.has(e) && this.reachedShared(cx, e.object);
      case "index":
        return this.reachedShared(cx, e.object);
      case "nonNull":
      case "as":
      case "satisfies":
      case "unsafe":
        return this.reachedShared(cx, e.expr);
      case "conditional":
        return this.reachedShared(cx, e.then) || this.reachedShared(cx, e.else);
      case "binary":
        return (
          e.op === "??" &&
          (this.reachedShared(cx, e.left) || this.reachedShared(cx, e.right))
        );
      case "match":
        return e.arms.some(
          (a) => a.body.kind !== "block" && this.reachedShared(cx, a.body),
        );
      case "this":
      case "super":
        return !(
          cx.f.self?.mutable === true ||
          cx.f.self?.owned === true ||
          cx.f.self?.constructor === true ||
          cx.f.self?.interior === true
        );
      default:
        return false;
    }
  }

  // Whether a path of fields and elements starts at what a reference points at.
  private partOfPointee(cx: Ref<MoveCx<T, B, I>>, e: Ref<Expr>): boolean {
    const holder = e.kind === "index" ? partOf(e) : readsFrom(e);
    if (holder.id === e.id || cx.instance.calls.has(e)) return false;
    // What a top-level pattern takes apart has no name to reach it by, so its parts are moved.
    if (holder.kind === "ident" && holder.name.startsWith("{")) return false;
    const read = cx.instance.types.get(holder);
    return (
      (read !== undefined && this.isRef(cx, read)) ||
      this.partOfPointee(cx, holder)
    );
  }

  // Refuses moving `e`, a field never copied read out of a value held in no variable, when it is
  // inside an array's element or what a reference points at: a top-level const, or what a call or
  // a getter lends.
  /** @throws {CompileError} */
  private outOfPointee(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    type: Type,
  ): void {
    if (cx.instance.copiesOut.has(e) || cx.tables.computed.has(e)) return;
    if (!this.partOfPointee(cx, e)) {
      if (this.insideElement(cx, e)) throw this.elementMove(cx, e, type);
      return;
    }
    const from = this.pointedFrom(cx, e);
    const read = cx.instance.calls.get(from);
    const body =
      read !== undefined && from.kind !== "call"
        ? cx.tables.arenas.bodyOf(cx.tables.arenas.instanceOf(read).body)
        : undefined;
    const kept =
      body !== undefined &&
      (body.comptime === "const" || body.name.startsWith("lazy "));
    const info = this.moveFixFor(cx, e, type);
    throw withFixes(
      catalogued(
        "E0202",
        this.hinted(cx, type, kept ? "moves.outOfConst" : "moves.outOfBorrow"),
        [this.text(cx, e), this.text(cx, from)],
        e.start,
        e.end,
      ),
      this.fixesForMove(cx, info),
    );
  }

  // Whether a path of fields goes through an array's element.
  private insideElement(cx: Ref<MoveCx<T, B, I>>, e: Ref<Expr>): boolean {
    if (
      cx.instance.calls.has(e) ||
      cx.instance.copiesOut.has(e) ||
      cx.tables.computed.has(e)
    )
      return false;
    const holder = readsFrom(e);
    return (
      this.element(cx, e) ||
      (holder.id !== e.id && this.insideElement(cx, holder))
    );
  }

  // The reference a path of fields and elements starts at.
  private pointedFrom<A extends Lifetime>(
    cx: Ref<MoveCx<T, B, I>>,
    e: Ref<Expr, A>,
  ): Ref<Expr, A> {
    const holder = e.kind === "index" ? partOf(e) : readsFrom(e);
    const read = cx.instance.types.get(holder);
    return holder.id === e.id || (read !== undefined && this.isRef(cx, read))
      ? holder
      : this.pointedFrom(cx, holder);
  }

  // A `match` expression, apart from `exprIn` so the stack each nested expression takes stays small.
  /** @throws {CompileError} */
  matchIn(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    consume: Consumer | undefined,
    discarded: boolean,
  ): void {
    if (e.kind !== "match") return;
    const partway = !this.leading.has(e.id);
    this.expr(cx, e.subject);
    if (partway) this.midway++;
    const place = this.key(cx, e.subject);
    const places = this.givenPlaces(cx, e.subject);
    const subjectType = cx.instance.types.get(e.subject);
    const chosen = this.places(cx).given(e.subject);
    // What a choice made is dropped once the match's statement ends, so no name outlives it.
    const freshSubject =
      place === undefined &&
      (chosen === undefined || chosen.passing || chosen.made.length > 0) &&
      (subjectType === undefined || !this.isRef(cx, subjectType));
    const subjectPlace = `${MATCH_TEMP}${e.id}`;
    let entry = join(this.state, null);
    let after: State = null;
    if (freshSubject)
      this.subjects.set(subjectPlace, { end: e.end, by: "match" });
    if (freshSubject)
      this.matchTemps.push({
        place: subjectPlace,
        start: e.start,
        end: e.end,
        by: "match",
      });
    try {
      for (const arm of e.arms) {
        this.state = join(entry, null);
        let bound: LocalId[] = [];
        let boundPatType = new Map<LocalId, Type>();
        for (const b of bindings(arm.pattern)) {
          const local = cx.instance.locals.getById(b.id);
          if (local !== undefined) {
            bound.push(local);
            const pinfo = cx.instance.patterns.getById(b.id);
            if (pinfo !== undefined) boundPatType.set(local, pinfo.type);
          }
        }
        // Each time an arm is entered, its bindings are new, as a loop's `let` is.
        for (const local of bound) {
          this.revive(cx, String(cx.tables.arenas.localOf(local).id));
          this.declare(local);
        }
        // A name holding a value with references in it borrows no place itself, and holds what
        // the subject does as one that is a reference does.
        let borrowing: LocalId[] = [];
        for (const l of bound)
          if (cx.tables.typing.holdsRef(cx.tables.arenas.localOf(l).type))
            borrowing.push(l);
        let pointing: LocalId[] = [];
        this.lendMuts(cx, arm.pattern, e.subject, places);
        for (const holderId of borrowing) {
          const byRef = this.isRef(cx, cx.tables.arenas.localOf(holderId).type);
          const key =
            -(cx.tables.arenas.localOf(holderId).id as f64) - 1_000_000;
          if (
            byRef &&
            place !== undefined &&
            this.state !== null &&
            !this.mutHeld(cx, cx.tables.arenas.localOf(holderId).type)
          )
            this.state.loans.set(key, {
              place,
              mutable: false,
              start: e.subject.start,
              end: e.subject.end,
              holders: new Set([holderId]),
            });
          if (chosen !== undefined)
            this.holdChosen(cx, e.subject, holderId, key, false);
          // Through a reference, the binding holds what that reference borrows, a reference a
          // call gave included.
          const items =
            cx.instance.patterns.getById(arm.pattern.id)?.kind === "array" &&
            subjectType !== undefined &&
            this.lendsBuffer(cx, subjectType);
          const localType = cx.tables.arenas.localOf(holderId).type;
          const patType = boundPatType.get(holderId);
          const copiedBinding = patType !== undefined && patType === localType;
          if (byRef || !freshSubject)
            this.inherit(cx, holderId, e.subject, items, copiedBinding);
          if (
            !freshSubject &&
            place === undefined &&
            this.fromCallProjected(cx, e.subject)
          )
            this.holdProjected(cx, holderId, e.subject);
          const borrowsSubject =
            byRef && (patType === undefined || patType !== localType);
          if (freshSubject && borrowsSubject) pointing.push(holderId);
          // A name lent part of a holder a choice gave reaches the `Mut` still in that holder.
          if (place === undefined && !this.mutHeld(cx, localType))
            for (let i: usize = 0; i < places.length; i++)
              if (this.state !== null)
                this.state.loans.set(this.patternKey(cx, holderId, i), {
                  place: places[i]!,
                  mutable: false,
                  start: e.subject.start,
                  end: e.subject.end,
                  holders: new Set([holderId]),
                });
          if (freshSubject && borrowsSubject && this.state !== null) {
            this.state.loans.set(key - 0.5, {
              place: subjectPlace,
              mutable: false,
              start: e.subject.start,
              end: e.subject.end,
              holders: new Set([holderId]),
            });
          }
        }
        if (freshSubject && borrowing.length > 0)
          this.holdSubject(cx, e.subject, borrowing, pointing);
        if (!freshSubject) this.holdCopies(cx, arm.pattern, e.subject);
        if (arm.guard !== undefined) {
          const at = -(arm.guard.start as f64) - 1;
          if (place !== undefined && this.state !== null)
            this.state.loans.set(at, {
              place,
              mutable: false,
              start: arm.guard.start,
              end: arm.guard.end,
              holders: new Set(),
              guard: true,
            });
          this.guarding.add(arm.guard.start);
          this.expr(cx, arm.guard);
          this.guarding.delete(arm.guard.start);
          if (this.state !== null) this.state.loans.delete(at);
          const passed = join(this.state, null);
          this.state = join(passed, null);
          for (const holder of borrowing) this.release(cx, holder);
          entry = join(entry, this.state);
          this.state = passed;
        }
        if (arm.body.kind === "block") {
          this.arms.set(arm.body.id, [consume, discarded]);
          this.exits.set(arm.body.id, null);
          this.pushDropScope(cx, arm.start, arm.body.end, arm.body.id);
          for (const b of bound) this.addDropLocal(cx, b);
          this.statementsInScope(cx, arm.body.body);
          this.popDropScope(cx, arm.body.end);
          this.state = join(this.state, this.exits.get(arm.body.id) ?? null);
          const gone9 = [...this.scoped(cx, arm.body), ...bound];
          this.dropped(cx, gone9, arm.body.end);
        } else {
          const given = this.moveOnlyConsume(
            cx,
            e,
            arm.body,
            consume,
            "this match",
            discarded,
          );
          if (!partway) this.leads(cx, arm.body);
          const mark = this.undroppedTemporaries.length;
          this.pushDropScope(cx, arm.start, arm.body.end);
          for (const b of bound) this.addDropLocal(cx, b);
          this.expr(cx, arm.body, given, discarded);
          this.branchEnded(cx, e, mark);
          this.popDropScope(cx, arm.body.end);
          if (freshSubject && !discarded)
            this.rejectMatchTempValue(cx, arm.body, subjectPlace, e.end);
          this.dropped(cx, bound, arm.body.end);
        }
        for (const holder of borrowing) this.release(cx, holder);
        after = join(after, this.state);
      }
    } finally {
      if (freshSubject) this.matchTemps.pop();
      if (partway) this.midway--;
    }
    this.state = after;
    if (freshSubject)
      this.checkMatchTemp(cx, subjectPlace, e.end, true, "match");
  }

  /** @throws {CompileError} */
  exprIn(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    consume?: Consumer,
    discarded = false,
  ): void {
    this.lendsMut(cx, e);
    // A value lent to a reference stays where it is.
    const lentAs = this.coercions.get(e.id);
    if (
      lentAs !== undefined &&
      this.isRef(cx, lentAs) &&
      !this.isRef(cx, cx.instance.types.get(e)!)
    )
      consume = undefined;
    if (consume !== undefined) {
      this.handing(cx, e);
      if (lentAs !== undefined || readsFrom(e).id !== e.id)
        this.keptWhole(cx, e, lentAs);
    }
    this.resultWhole(cx, e);
    // A chain of these nests as deep as it is long, so it goes past the frame of `exprAs`.
    if (e.kind === "conditional") this.conditional(cx, e, consume, discarded);
    else this.exprAs(cx, e, consume, discarded);
  }

  /** @throws {CompileError} */
  private yields(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Extract<Expr, { kind: "yield" }>>,
  ): void {
    if (e.value !== undefined)
      this.expr(cx, e.value, consumer("moves.movedYield", [PLACE]));
    if (e.value !== undefined) {
      this.yielded(cx, e.value);
      this.givenPastDrops(cx, e.value, 0);
    }
    this.suspended(cx, e, "yield");
    this.stillBorrowed(cx, e);
    this.pins(cx, e);
    this.canceling(cx, { what: "yield", start: e.start, end: e.end });
    if (cx.instance.raises.has(e)) this.raising(cx);
  }

  /** @throws {CompileError} */
  private conditional(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Extract<Expr, { kind: "conditional" }>>,
    consume: Consumer | undefined,
    discarded: boolean,
  ): void {
    this.expr(cx, e.cond);
    if (!cx.instance.types.has(e.then)) {
      const elseGiven = this.moveOnlyConsume(
        cx,
        e,
        e.else,
        consume,
        "this conditional",
      );
      this.expr(cx, e.else, elseGiven, discarded);
      return;
    }
    if (!cx.instance.types.has(e.else)) {
      const thenGiven = this.moveOnlyConsume(
        cx,
        e,
        e.then,
        consume,
        "this conditional",
      );
      this.expr(cx, e.then, thenGiven, discarded);
      return;
    }
    const thenGiven = this.moveOnlyConsume(
      cx,
      e,
      e.then,
      consume,
      "this conditional",
    );
    const elseGiven = this.moveOnlyConsume(
      cx,
      e,
      e.else,
      consume,
      "this conditional",
    );
    const before = join(this.state, null);
    const mark = this.undroppedTemporaries.length;
    this.expr(cx, e.then, thenGiven, discarded);
    this.branchEnded(cx, e, mark);
    const then = join(this.state, null);
    this.state = before;
    this.expr(cx, e.else, elseGiven, discarded);
    this.branchEnded(cx, e, mark);
    this.state = join(then, this.state);
  }

  // `exprIn` of anything but a conditional, by its kind.
  /** @throws {CompileError} */
  private exprAs(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    consume: Consumer | undefined,
    discarded: boolean,
  ): void {
    const lentAs = this.coercions.get(e.id);
    switch (e.kind) {
      case "int":
      case "bool":
      case "string":
        return;
      case "ident":
        if (cx.instance.envs !== undefined && cx.instance.envs.has(e)) {
          this.made(cx, e);
          return;
        }
        // A JsValue read out of JS gives a new value, leaving the JsValue as it was.
        if (cx.instance.locals.has(e)) {
          const given = cx.instance.copiesOut.has(e) ? undefined : consume;
          this.use(cx, e, given);
        }
        return;
      case "super":
      case "this":
        const at7 = this.spot(cx, e);
        this.free(cx, "this", at7, "read");
        if (cx.f.self?.owned === true) {
          this.use(cx, e, consume);
          return;
        }
        if (
          consume !== undefined &&
          this.state !== null &&
          !cx.tables.typing.isCopy(cx.instance.types.get(e)!)
        ) {
          const info = this.moveFixFor(cx, e, cx.instance.types.get(e)!);
          throw withFixes(
            catalogued(
              "E0202",
              this.hinted(cx, cx.instance.types.get(e)!, "moves.thisBorrowed"),
              [],
              e.start,
              e.end,
            ),
            this.fixesForMove(cx, info),
          );
        }
        return;
      case "member":
        if (!cx.instance.types.has(e.object)) return;
        // A field read through `?.` may be no field at all, so there is nothing a move leaves empty.
        if (
          consume !== undefined &&
          optionalBase(e) !== undefined &&
          cx.tables.typing.holdsMoveOnly(cx.instance.types.get(e)!) &&
          !(
            cx.instance.calls.has(e) ||
            cx.instance.copiesOut.has(e) ||
            cx.tables.computed.has(e)
          )
        ) {
          throw catalogued(
            "E0801",
            "moves.optionalChain",
            [this.text(cx, e)],
            e.start,
            e.end,
          );
        }
        if (this.key(cx, e) !== undefined) {
          this.assignedUnder(cx, e.object);
          // A tuple's length looks at its optional elements and its rest, so none may have moved.
          const held = cx.instance.types.get(e.object)!;
          const low = cx.tables.typing.lower(this.deref(cx, held));
          const tuple =
            typeof low === "string" ? undefined : cx.tables.typing.rec(low);
          if (
            e.name === "length" &&
            tuple?.kind === "object" &&
            tuple.tuple === true &&
            (tuple.required !== undefined || tuple.rest !== undefined)
          ) {
            const at8 = this.spot(cx, e.object);
            const place = this.key(cx, e.object)!;
            this.usable(cx, at8, place);
          }
          this.indexes(cx, e.object);
          this.use(cx, e, consume);
          if (consume !== undefined) this.changesInCopy(cx, e);
          return;
        }
        // A field that only moves may not leave a temporary whose disposer runs on the whole of it;
        // any other field is copied out of one.
        if (consume !== undefined) {
          const read = cx.instance.types.get(e)!;
          if (cx.tables.typing.holdsMoveOnly(read)) {
            this.outOfTemporary(cx, e, e, read);
            this.outOfPointee(cx, e, read);
          }
          this.changesInCopy(cx, e);
        }
        this.expr(cx, e.object);
        return;
      case "arrow":
        this.made(cx, e);
        return;
      case "object": {
        this.sharedFields(cx, e);
        // One value can't hold a mutable borrow of a place beside another borrow of it.
        let lends: Part[] = [];
        for (const p of e.props) {
          if (p.kind === "property") this.lentInto(cx, p.value, lends);
          else if (p.kind === "shorthand") this.shorthandLent(cx, p, e, lends);
        }
        for (let i: usize = 0; i < lends.length; i++) {
          const part: Ref<Part> = lends[i]!;
          for (let k: usize = 0; k < i; k++) {
            const other: Ref<Part> = lends[k]!;
            if (
              !overlaps(part.place, other.place) ||
              !(part.mutable || other.mutable)
            )
              continue;
            throw catalogued(
              "E0203",
              part.mutable && other.mutable
                ? "moves.borrowedMutablyTwice"
                : "moves.borrowedMutablyAndShared",
              [part.at.shown],
              part.at.start,
              part.at.end,
            );
          }
        }
        for (const p of e.props) {
          const into = consumer("moves.movedNewObject", [PLACE]);
          // What a property borrows stays lent while the later ones run, as a call's arguments do.
          if (p.kind === "property") {
            this.expr(cx, p.value, into);
            this.lendElement(cx, p.value, NEW_OBJECT, e);
          }
          // A spread of a place reads it, cloning its fields; one made for the literal is taken over.
          else if (p.kind === "spread") this.expr(cx, p.value);
          // A shorthand holds its variable as narrowed there.
          else if (p.kind === "shorthand") {
            const literal = cx.instance.types.get(e)!;
            const type =
              typeof literal !== "string"
                ? cx.tables.typing.field(literal, p.name)!.type
                : literal;
            this.use(cx, p, into, type);
            let parts: Part[] = [];
            this.shorthandLent(cx, p, e, parts);
            for (let i: usize = 0; i < parts.length; i++)
              this.lend(
                cx,
                parts[i]!.place,
                parts[i]!.mutable,
                parts[i]!.at,
                undefined,
                NEW_OBJECT,
                e.id,
                parts[i]!.at.start,
                partKey(parts[i]!.at.start, i),
              );
          }
        }
        this.callEnded(cx, e);
        return;
      }
      case "new": {
        const name =
          e.callee.kind === "ident"
            ? `'new ${e.callee.name}'`
            : "the constructor";
        if (e.args !== undefined) this.handOver(cx, e.args, name, e);
        this.callEnded(cx, e);
        return;
      }
      // What follows an optional link may not run, as the right side of `||` may not.
      case "call": {
        const base = optionalBase(e);
        // A chain inside another's base shares it.
        const owns = base !== undefined && !this.bases.has(base);
        if (owns) this.bases.add(base!);
        const before = base !== undefined ? join(this.state, null) : null;
        const shared =
          lentAs !== undefined &&
          this.isRef(cx, lentAs) &&
          !cx.tables.typing.rec(lentAs).mutable;
        const cloned =
          consume !== undefined || shared
            ? this.cloneSite(cx, e, false)
            : undefined;
        this.call(cx, e);
        if (
          cloned !== undefined &&
          consume !== undefined &&
          this.state !== null
        )
          this.state.moves.set(`${SHADOW}${e.start}${SHADOW}${cloned}`, {
            start: e.start,
            end: e.end,
            note: "",
            passes: copyPasses(this.passes),
          });
        if (base !== undefined) this.chainEnd(base!, before, owns);
        return;
      }
      // An awaited future is handed to the await, which runs it to completion.
      case "unary":
        if (e.op === "await") {
          // The future runs across suspensions, after this statement's temporaries are gone.
          this.awaited(cx, e.operand);
          this.copiesAwaited(cx, e.operand);
          this.suspended(cx, e, "await");
          this.expr(cx, e.operand, consumer("moves.movedAwait", [PLACE]));
          // An awaited async call raises what it throws here, where the await finishes it.
          this.canceling(cx, { what: "await", start: e.start, end: e.end });
          // Awaited, an `await using` binding's disposer reads nothing more. One whose class has a
          // disposer too runs that instead when this one throws.
          const done = this.awaitedDisposer(cx, e.operand);
          if (
            done !== undefined &&
            !cx.tables.typing.disposable(cx.tables.arenas.localOf(done).type)
          )
            this.release(cx, done);
          if (cx.instance.raises.has(e)) this.raising(cx);
          if (done !== undefined) this.release(cx, done);
          return;
        }
        if (e.op === "delete") {
          this.indexes(cx, e.operand);
          this.assign(cx, e.operand, e.end, false);
          return;
        }
        this.expr(cx, e.operand);
        return;
      case "template":
        for (const x of e.exprs) this.expr(cx, x);
        return;
      // A quote's splices move into the value it makes; other tags became calls.
      case "tagged":
        if (e.template.kind === "template")
          for (const x of e.template.exprs)
            this.expr(cx, x, consumer("moves.movedQuote", [PLACE]));
        return;
      case "index": {
        const base = optionalBase(e);
        // A chain inside another's base shares it.
        const owns = base !== undefined && !this.bases.has(base);
        if (owns) this.bases.add(base!);
        const before = base !== undefined ? join(this.state, null) : null;
        if (
          consume !== undefined &&
          this.element(cx, e) &&
          !cx.tables.typing.isCopy(cx.instance.types.get(e)!)
        )
          throw this.elementMove(cx, e, cx.instance.types.get(e)!);
        // An element read through '?.' is moved out only as a plain index moves one: by a clone.
        if (
          consume !== undefined &&
          base !== undefined &&
          !cx.tables.typing.isCopy(cx.instance.types.get(e)!)
        ) {
          throw catalogued(
            "E0801",
            "moves.optionalChainElement",
            [this.text(cx, e)],
            e.start,
            e.end,
          );
        }
        if (this.key(cx, e) === undefined) {
          if (consume !== undefined) this.changesInCopy(cx, e);
          this.expr(cx, e.object);
        } else {
          this.assignedUnder(cx, e.object);
          this.indexes(cx, e.object);
          this.use(cx, e, consume);
          if (consume !== undefined) this.changesInCopy(cx, e);
        }
        const called = this.key(cx, e) === undefined;
        this.indexIn(cx, e, called);
        if (base !== undefined) this.chainEnd(base!, before, owns);
        return;
      }
      case "update":
        this.expr(cx, e.operand);
        this.change(cx, e.operand);
        return;
      case "assign":
        this.assignment(cx, e, e.target, consume, discarded);
        return;
      // Each arm runs from the state after the subject and any guards before it that failed,
      // and the match ends in any of theirs. A binding borrowing from the matched place holds a
      // loan of it until its arm ends; a guard holds one while it runs, since later arms still
      // test the place.
      case "match":
        this.matchIn(cx, e, consume, discarded);
        return;
      case "binary": {
        // `a ?? b` hands over whichever it gives; a Rust or disposable value, which is never copied, always.
        const leftGiven =
          e.op === "??"
            ? this.moveOnlyConsume(cx, e, e.left, consume, "'??'")
            : undefined;
        const rightGiven =
          e.op === "??"
            ? this.moveOnlyConsume(cx, e, e.right, consume, "'??'")
            : undefined;
        if (e.op === "??") this.outOfBorrow(cx, e.left, e, leftGiven);
        this.expr(cx, e.left, leftGiven);
        const comparing = e.op === "===" || e.op === "!==";
        if (comparing) {
          let loanIdx: { n: usize } = { n: 0 };
          this.lendReadPlaces(
            cx,
            e.left,
            false,
            COMPARING,
            e.id,
            e.start,
            loanIdx,
          );
        }
        // The right side of `&&`, `||` and `??` may not run.
        const short = e.op === "&&" || e.op === "||" || e.op === "??";
        const before = short ? join(this.state, null) : null;
        const mark = this.undroppedTemporaries.length;
        this.expr(cx, e.right, rightGiven);
        if (short) this.branchEnded(cx, e, mark);
        if (comparing) this.releaseCallAt(e.id);
        if (short) this.state = join(before, this.state);
        return;
      }
      // `x!` is x's value, handed over or read as x is.
      case "nonNull":
        if (redundantBang(e)) {
          this.expr(cx, e.expr, consume, discarded);
          return;
        }
        this.outOfBorrow(cx, e.expr, e, consume);
        this.expr(cx, e.expr, consume);
        return;
      case "as":
        if (narrowsUnion(cx.tables.typing, cx.instance, this.coercions, e)) {
          this.outOfBorrow(cx, e.expr, e, consume);
          this.expr(cx, e.expr, consume);
          return;
        }
        // An `as` takes what its operand makes, handed on or not.
        if (
          consume === undefined &&
          this.coercions.has(e.expr.id) &&
          this.key(cx, e.expr) === undefined &&
          !projectsAway(cx.instance, e.expr)
        )
          this.keptWhole(cx, e.expr, this.coercions.get(e.expr.id)!);
        this.expr(cx, e.expr, consume, discarded);
        return;
      case "satisfies":
      case "unsafe":
        this.expr(cx, e.expr, consume, discarded);
        return;
      // A `matches` test reads its subject in place, as a match does; names it binds are taken by
      // the `if` it conditions.
      case "matchesPattern":
        this.expr(cx, e.expr);
        return;
      // Comptime code runs while compiling, so it moves and borrows nothing at run time.
      case "comptime":
        return;
      // A yielded value is handed to whoever called `next()`.
      case "yield":
        this.yields(cx, e);
        return;
      // A pipe over a value hands it to the topic, new each time the pipe runs.
      // Like a `let`, the topic holds what its value borrows, until the pipe ends.
      case "pipe": {
        const local = this.localAt(cx, e)!;
        const place = String(cx.tables.arenas.localOf(local).id);
        const holds = cx.tables.typing.holdsRef(
          cx.tables.arenas.localOf(local).type,
        );
        this.release(cx, local);
        this.expr(cx, e.value, consumer("moves.movedPipe", [PLACE]));
        this.revive(cx, place);
        if (holds) this.rehold(cx, local, e.value);
        const given = this.moveOnlyConsume(
          cx,
          e,
          e.body,
          consume,
          "this pipe",
          discarded,
        );
        // What was piped in is dropped as the pipe ends.
        const mark = this.undroppedTemporaries.length;
        this.keepTemporary(cx, e.value);
        this.expr(cx, e.body, given, discarded);
        this.branchEnded(cx, e, mark);
        this.release(cx, local);
        return;
      }
      // A spread of a place reads it, cloning its elements; one made for the spread is taken over.
      case "array":
        for (const x of e.elements) {
          if (x === undefined) continue;
          if (x.kind === "spread") {
            this.expr(cx, x.value);
            this.lendElement(cx, x.value, NEW_ARRAY, e);
          } else {
            this.expr(cx, x, consumer("moves.movedNewArray", [PLACE]));
            this.lendElement(cx, x, NEW_ARRAY, e);
          }
        }
        this.callEnded(cx, e);
        return;
      case "float":
      case "bigint":
      case "regex":
      case "null":
      case "meta":
        return;
      // A throw expression hands its value on, and nothing after it runs.
      case "throw":
        this.expr(cx, e.value, consumer("moves.movedThrow", [PLACE]));
        this.recordThrowDrops(cx, e.end);
        this.raising(cx);
        this.state = null;
        return;
      default:
        assert(
          false,
          `the move checker has no case for '${e.kind}' expressions`,
        );
    }
  }

  private isUnknownType(cx: Ref<MoveCx<T, B, I>>, u: Type): boolean {
    const r = cx.tables.typing.recOf(u);
    return (
      r !== undefined &&
      (r.kind === "unknown" || (r.kind === "union" && r.unknown === true))
    );
  }

  // Finds the move-only (or opaque `unknown`) type behind widening/pass-through wrappers on a
  // branch/operand (e.g. a disposable class boxed into a `Dyn` or `unknown` by `as` or coercion).
  // Does not unwrap union-narrowing or structural-projection `as` casts that leave a copyable result.
  private unwrappedMoveOnly(
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
  ): Type | undefined {
    const t = cx.instance.types.get(e);
    if (t !== undefined) {
      const deref = this.deref(cx, t);
      if (cx.tables.typing.holdsMoveOnly(deref)) return deref;
    }
    if (e.kind === "satisfies" || e.kind === "unsafe")
      return this.unwrappedMoveOnly(cx, e.expr);
    if (e.kind === "as") {
      if (narrowsUnion(cx.tables.typing, cx.instance, this.coercions, e))
        return undefined;
      if (
        t !== undefined &&
        cx.tables.typing.holdsPart(
          t,
          (u) =>
            cx.tables.typing.kindOf(u) === "dyn" || this.isUnknownType(cx, u),
        )
      ) {
        return this.unwrappedMoveOnly(cx, e.expr);
      }
      return undefined;
    }
    if (e.kind === "nonNull" && redundantBang(e))
      return this.unwrappedMoveOnly(cx, e.expr);
    if (t !== undefined) {
      const deref = this.deref(cx, t);
      if (
        cx.tables.typing.holdsPart(
          deref,
          (u) =>
            cx.tables.typing.kindOf(u) === "dyn" || this.isUnknownType(cx, u),
          false,
          true,
        )
      )
        return deref;
    }
    return undefined;
  }

  // Synthesizes a move reason for expression forms (`conditional`, `match`, `pipe`, `??`) whose
  // codegen always evaluates drop-requiring results via `owned()`, so move-only, `Dyn`, and
  // `unknown` branches move cleanly without over-consuming copyable branches in mixed unions.
  moveOnlyConsume(
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    branch: Ref<Expr>,
    consume: string | undefined,
    what: string,
    discarded: boolean = false,
  ): string | undefined {
    if (consume !== undefined) return consume;
    if (
      discarded ||
      !cx.instance.types.has(e) ||
      cx.instance.types.get(e) === "void"
    )
      return undefined;
    const t = this.unwrappedMoveOnly(cx, branch);
    if (t === undefined) return undefined;
    if (
      cx.tables.typing.holdsPart(
        t,
        (u) => rustClassOf(cx.tables.typing, u) !== undefined,
      )
    )
      return consumer("moves.movedRust", [PLACE, what]);
    if (cx.tables.typing.holdsMoveOnly(t))
      return consumer("moves.movedDisposable", [PLACE, what]);
    if (
      cx.tables.typing.holdsPart(
        t,
        (u) => cx.tables.typing.kindOf(u) === "dyn",
        false,
        true,
      )
    )
      return consumer("moves.movedDyn", [PLACE, what]);
    return consumer("moves.movedUnknown", [PLACE, what]);
  }

  // A value that may keep references given to it holds them: a holder variable, or `this`, which
  // may be given only what points into this function's parameters, since it outlives the call.
  /** @throws {CompileError} */
  keep(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    target: Ref<Expr>,
    values: Ref<Expr[]>,
    holdingOnly: boolean,
  ): void {
    let any = false;
    for (const v of values) if (!holdingOnly || this.holding(cx, v)) any = true;
    if (!any) return;
    const k = this.keeper(cx, target);
    for (const v of values)
      if (!holdingOnly || this.holding(cx, v)) this.keepValue(cx, k, v);
  }

  /** @throws {CompileError} */
  keepOne(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    target: Ref<Expr>,
    v: Ref<Expr>,
  ): void {
    const k = this.keeper(cx, target);
    this.keepValue(cx, k, v);
  }

  // Whether a value given on holds references, as given.
  holding(cx: Ref<MoveCx<T, B, I>>, v: Ref<Expr>): boolean {
    return cx.tables.typing.holdsRef(
      this.coercions.get(v.id) ?? cx.instance.types.get(v)!,
    );
  }

  // What keeps the references a target is given: `this`, through its holder, or the variable it
  // is in, when that holds references of its own.
  /** @throws {CompileError} */
  keeper(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>, target: Ref<Expr>): Keeper {
    // Keeping references in what a reference points to would need its owner to hold them.
    const through = this.refThrough(cx, target);
    if (through !== undefined) {
      throw catalogued(
        "E0801",
        "moves.keepThroughReference",
        [through],
        target.start,
        target.end,
      );
    }
    // What a closure captures outlives the call that keeps it, like what a reference points to.
    const capture = this.rootLocal(cx, target);
    if (
      capture !== undefined &&
      cx.instance.captures !== undefined &&
      cx.instance.captures.has(capture)
    ) {
      throw catalogued(
        "E0801",
        "moves.keepInCapture",
        [cx.tables.arenas.localOf(capture).name],
        target.start,
        target.end,
      );
    }
    if (this.rootIsThis(cx, target)) return { self: true };
    const owner = capture;
    if (owner === undefined) return { self: false };
    const type = cx.tables.arenas.localOf(owner).type;
    return cx.tables.typing.holdsRef(type) && !this.isRef(cx, type)
      ? { self: false, owner }
      : { self: false };
  }

  // How the target itself, or the object it reads a field or element of at any depth, reads,
  // when it is a reference or an optional reference.
  refThrough(cx: Ref<MoveCx<T, B, I>>, p: Ref<Expr>): string | undefined {
    const t = cx.instance.types.get(p);
    if (
      t !== undefined &&
      (this.isRef(cx, t) || cx.tables.typing.optionRef(t) !== undefined)
    )
      return this.text(cx, p);
    if (p.kind === "member" || p.kind === "index")
      return this.refThrough(cx, p.object);
    const inner = unwrapTransparent(p);
    if (inner !== undefined) return this.refThrough(cx, inner);
    if (p.kind === "conditional") {
      const thenRef = cx.instance.types.has(p.then)
        ? this.refThrough(cx, p.then)
        : undefined;
      return (
        thenRef ??
        (cx.instance.types.has(p.else)
          ? this.refThrough(cx, p.else)
          : undefined)
      );
    }
    if (p.kind === "binary" && p.op === "??")
      return this.refThrough(cx, p.left) ?? this.refThrough(cx, p.right);
    if (p.kind === "assign")
      return this.refThrough(cx, p.target) ?? this.refThrough(cx, p.value);
    return undefined;
  }

  /** @throws {CompileError} */
  keepValue(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    k: Ref<Keeper>,
    v: Ref<Expr>,
  ): void {
    if (k.self) {
      this.keepsInThis = true;
      this.stored(cx, v);
      if (cx.f.self !== undefined && cx.tables.typing.holdsRef(cx.f.self.type))
        this.hold(cx, this.kept, v);
    } else if (k.owner !== undefined) this.hold(cx, k.owner, v);
  }

  // A mutable reference put in a field the literal's met type declares shared can't be changed
  // through there, so it is lent shared, as an argument for a `Ref` parameter is. A literal in
  // a field meets that field's type.
  sharedFields(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Extract<Expr, { kind: "object" }>>,
  ): void {
    for (const p of e.props) {
      if (p.kind !== "property" || typeof p.key !== "string") continue;
      const field = this.metField(cx, e, p.key);
      if (field === undefined) continue;
      const own = cx.instance.types.get(p.value);
      const narrows =
        p.value.kind === "object"
          ? own !== undefined &&
            cx.tables.typing.holdsMut(own) &&
            !cx.tables.typing.holdsMut(field) &&
            this.coercionOf(cx, p.value) === undefined
          : this.mutableRef(cx, p.value) &&
            this.refMutability(cx, field) === false;
      if (narrows) this.coercions.set(p.value.id, field);
    }
  }

  // The type of a literal's field in the type the literal meets, or its own when it meets none or
  // a union whose members with that field can change what it refers to.
  metField(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    literal: Ref<Expr>,
    name: string,
  ): Type | undefined {
    const own = cx.instance.types.get(literal);
    if (own === undefined || typeof own === "string") return undefined;
    const kept = cx.tables.typing.field(own, name)?.type;
    const as = this.coercionOf(cx, literal) ?? own;
    const met = this.deref(cx, as);
    if (!this.isUnion(cx, met))
      return typeof met !== "string" && hasFields(cx.tables.typing, met)
        ? cx.tables.typing.field(met, name)?.type
        : kept;
    let shared: Type | undefined = undefined;
    const members: Type[] = [...cx.tables.typing.rec(met).members];
    for (const m of members) {
      const field =
        typeof m !== "string" && hasFields(cx.tables.typing, m)
          ? cx.tables.typing.field(m, name)?.type
          : undefined;
      if (field === undefined) continue;
      if (cx.tables.typing.holdsMut(field)) return kept;
      shared = field;
    }
    return shared ?? kept;
  }

  // What a shorthand property lends: its variable, when the field takes a reference to it, or
  // a mutable reference it passes on, as a written `name: name` would.
  shorthandLent(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    p: Ref<Extract<ObjectProp, { kind: "shorthand" }>>,
    literal: Ref<Expr>,
    out: Mut<Part[]>,
  ): void {
    const local = this.localAt(cx, p);
    const field = this.metField(cx, literal, p.name);
    if (local === undefined || field === undefined) return;
    const ref = this.refMutability(cx, field);
    const type = cx.tables.arenas.localOf(local).type;
    const held = this.refMutability(cx, type);
    const whole = this.optionWhole(cx, type, field);
    const place = this.key(cx, p);
    if (whole) this.wholeLoans.add(p.start);
    if (place === undefined || ref === undefined || (held === false && !whole))
      return;
    out.push({ place, at: this.spot(cx, p), mutable: ref });
  }

  // What one element of a literal borrows is lent until the literal is built.
  /** @throws {CompileError} */
  lendElement(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    x: Ref<Expr>,
    name: string,
    literal: Ref<Expr>,
  ): void {
    // A value that holds no reference once read borrows nothing afterwards.
    const read = this.coercionOf(cx, x) ?? cx.instance.types.get(x) ?? "void";
    if (!cx.tables.typing.holdsRef(read)) return;
    const parts = this.lent(cx, x);
    for (let i: usize = 0; i < parts.length; i++)
      this.lend(
        cx,
        parts[i]!.place,
        parts[i]!.mutable,
        parts[i]!.at,
        undefined,
        name,
        literal.id,
        parts[i]!.at.start,
        partKey(parts[i]!.at.start, i),
      );
  }

  // Arguments are handed over, or lent for the call, in order.
  /** @throws {CompileError} */
  handOver(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    args: Ref<Expr[]>,
    name: string,
    call: Ref<Expr>,
  ): void {
    let spreadSeen = false;
    for (let i: usize = 0; i < args.length; i++) {
      if (args[i]!.kind === "spread") spreadSeen = true;
      this.handOverOne(
        cx,
        args[i]!,
        name,
        call,
        i === 0,
        spreadSeen ? undefined : i,
      );
    }
  }

  /** @throws {CompileError} */
  handOverOne(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    a: Ref<Expr>,
    name: string,
    call: Ref<Expr>,
    first: boolean,
    index?: usize,
  ): void {
    // What crosses into JS is copied there, so it is only read here; a callback is kept by JS,
    // so it is handed over.
    if (cx.tables.jsCrossings.has(call)) {
      const kept = (t: Type) =>
        cx.tables.typing.holdsPart(t, (u) => cx.tables.typing.keptByJs(u));
      const keptByJs =
        kept(this.coercions.get(a.id) ?? "void") ||
        kept(cx.instance.types.get(a)!);
      this.expr(
        cx,
        a,
        keptByJs ? consumer("moves.movedJsKeeps", [PLACE]) : undefined,
      );
      return;
    }
    const helper = call.kind === "call" && call.shown !== undefined && first;
    const target =
      call.kind === "call" && index !== undefined
        ? cx.instance.calls.get(call)
        : undefined;
    const prev =
      this.callArg !== undefined
        ? {
            target: this.callArg!.target,
            param: this.callArg!.param,
            argId: this.callArg!.argId,
          }
        : undefined;
    this.callArg =
      target !== undefined && index !== undefined
        ? { target, param: index!, argId: a.id }
        : undefined;
    try {
      this.expr(
        cx,
        a,
        helper
          ? consumer("moves.movedGenerator", [PLACE, name])
          : consumer("moves.movedPassed", [PLACE, name]),
      );
    } finally {
      this.callArg = prev;
    }
    const parts = this.lent(cx, a);
    for (let i: usize = 0; i < parts.length; i++)
      this.lend(
        cx,
        parts[i]!.place,
        parts[i]!.mutable,
        parts[i]!.at,
        undefined,
        name,
        call.id,
        parts[i]!.at.start,
        partKey(parts[i]!.at.start, i),
      );
    if (!helper) this.recordBorrowMarker(cx, a);
  }

  private recordBorrowMarker(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    a: Ref<Expr>,
  ): void {
    if (cx.tables.session.plain === true || a.kind === "spread") return;
    const ownType = cx.instance.types.get(a);
    if (ownType === undefined) return;
    const lentAs = this.coercionOf(cx, a);
    const effective =
      lentAs !== undefined && this.isRef(cx, lentAs) ? lentAs : ownType;
    if (this.isRef(cx, effective)) {
      const rec = cx.tables.typing.rec(effective);
      if (cx.tables.typing.isCopy(rec.to)) return;
      this.borrowMarkers.set(a.start, rec.mutable ? "mut" : "read");
      return;
    }
    if (cx.tables.typing.isCopy(ownType)) return;
    if (this.moveStarts.has(a.start)) this.borrowMarkers.set(a.start, "move");
  }

  // The places an expression lends a reference to, and how: a place borrowed, a reference
  // passed on, which lends what it points to again, or either side of a `?:`.
  lent(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>, given: Ref<Expr>): Part[] {
    let out: Part[] = [];
    this.lentInto(cx, given, out);
    return out;
  }

  lentInto(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    given: Ref<Expr>,
    out: Mut<Part[]>,
  ): void {
    const lentAs = this.coercionOf(cx, given);
    this.lentFrom(cx, given, lentAs, out);
    if (lentAs !== undefined && this.isRef(cx, lentAs))
      this.choiceInto(cx, given, out);
  }

  // The places a choice may give, for one whose value is lent where it lives, as a value holding a
  // Cell, a Lock or an Atomic is.
  choiceInto(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    given: Ref<Expr>,
    out: Mut<Part[]>,
  ): void {
    const type = cx.instance.types.get(given);
    if (
      type === undefined ||
      this.isRef(cx, type) ||
      !cx.tables.typing.changesApart(type)
    )
      return;
    this.chosenInto(cx, given, false, out);
  }

  // `holder` borrows every place the choice `e` may give, or its elements for a loop's variable, and
  // holds what a reference it is reached through does. The loans are kept below `key`; without one,
  // they are the loop's own. They start at `GIVEN`, past those on a holder's `Mut`.
  /** @throws {CompileError} */
  private holdChosen(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    holder: LocalId,
    key: f64 | undefined,
    elements = true,
  ): void {
    let parts: Part[] = [];
    this.choiceInto(cx, e, parts);
    for (let i: usize = 0; i < parts.length; i++) {
      const place = parts[i]!.place;
      const start = parts[i]!.at.start;
      const end = parts[i]!.at.end;
      this.free(cx, place, parts[i]!.at, "lend");
      if (this.state === null) return;
      const part = partKey(0, i + GIVEN);
      this.state.loans.set(
        key !== undefined ? key - part : (e.start as f64) + part,
        {
          place: key !== undefined && elements ? `${place}.[]` : place,
          mutable: false,
          start,
          end,
          holders: new Set<LocalId>(key !== undefined ? [holder] : []),
          call: key !== undefined ? undefined : "the loop",
          loop: key === undefined,
        },
      );
      const root = this.rootOf(place);
      if (
        root !== undefined &&
        cx.tables.typing.holdsRef(cx.tables.arenas.localOf(root).type)
      )
        this.inheritFrom(cx, holder, root);
    }
  }

  // Whether `e` is read from a choice that gives a value of its own, taken before anything
  // after it runs, rather than one lent where it lives.
  choiceCopied(cx: Ref<MoveCx<T, B, I>>, e: Ref<Expr>): boolean {
    const inner = unwrapTransparent(e);
    if (inner !== undefined) return this.choiceCopied(cx, inner);
    if (e.kind === "member" || e.kind === "index")
      return this.choiceCopied(cx, e.object);
    const type = cx.instance.types.get(e);
    return (
      (e.kind === "conditional" || e.kind === "binary" || e.kind === "match") &&
      type !== undefined &&
      !cx.tables.typing.holdsRef(type) &&
      !cx.tables.typing.changesApart(type)
    );
  }

  // `choiceInto` of a value a choice may give, when `chosen`, or one read through to a choice.
  chosenInto(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    chosen: boolean,
    out: Mut<Part[]>,
  ): void {
    const place = this.key(cx, e);
    if (place !== undefined) {
      if (chosen) out.push({ place, at: this.spot(cx, e), mutable: false });
      return;
    }
    const inner = unwrapTransparent(e);
    if (inner !== undefined) this.chosenInto(cx, inner, chosen, out);
    else if (e.kind === "member" || e.kind === "index")
      this.chosenInto(cx, e.object, chosen, out);
    else if (e.kind === "conditional") {
      if (cx.instance.types.has(e.then)) this.chosenInto(cx, e.then, true, out);
      if (cx.instance.types.has(e.else)) this.chosenInto(cx, e.else, true, out);
    } else if (e.kind === "binary" && e.op === "??") {
      this.chosenInto(cx, e.left, true, out);
      this.chosenInto(cx, e.right, true, out);
    } else if (e.kind === "match") {
      for (const arm of e.arms) {
        if (arm.body.kind === "block") continue;
        // A name an arm binds points into the subject.
        if (
          givesOne(
            arm.body,
            bindings(arm.pattern).map((b) => b.name),
          )
        )
          this.chosenInto(cx, e.subject, true, out);
        this.chosenInto(cx, arm.body, true, out);
      }
    } else if (chosen) this.lentInto(cx, e, out);
  }

  // `lentInto` of a value taken out of its wrappers, which `lentAs` was met as.
  lentFrom(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    lentAs: Type | undefined,
    out: Mut<Part[]>,
  ): void {
    const inner = unwrapTransparent(e);
    if (inner !== undefined && this.unwraps(cx, e)) {
      this.lentFrom(cx, inner, lentAs, out);
      return;
    }
    // An assignment passed on is the place it stored into: a reference there lends what it
    // now points to, and an owned place is lent itself.
    if (e.kind === "assign") {
      this.lentFrom(cx, e.target, lentAs, out);
      return;
    }
    if (e.kind === "conditional") {
      if (cx.instance.types.has(e.then)) this.lentInto(cx, e.then, out);
      if (cx.instance.types.has(e.else)) this.lentInto(cx, e.else, out);
      const mutable = this.refMutability(cx, lentAs);
      this.givenInto(cx, e, mutable, out);
      return;
    }
    if (e.kind === "binary" && this.choosing(cx, e)) {
      this.lentInto(cx, e.left, out);
      this.lentInto(cx, e.right, out);
      const mutable = this.refMutability(cx, lentAs);
      this.givenInto(cx, e, mutable, out);
      return;
    }
    // A literal lends what each of its parts does, nested literals included.
    if (e.kind === "object") {
      for (const p of e.props) {
        if (p.kind === "property") this.lentInto(cx, p.value, out);
        else if (p.kind === "shorthand") this.shorthandLent(cx, p, e, out);
      }
      return;
    }
    if (e.kind === "array") {
      for (const x of e.elements)
        if (x !== undefined)
          this.lentInto(cx, x.kind === "spread" ? x.value : x, out);
      return;
    }
    // A closure made for a call lends what it captures for the call.
    if (
      e.kind === "arrow" ||
      (cx.instance.envs !== undefined && cx.instance.envs.has(e))
    ) {
      for (const c of this.captured(cx, e))
        if (!c.held || this.reborrows(cx, c.from!))
          out.push({
            place: c.place,
            at: copySpot(c.at),
            mutable: c.mutable || c.held,
          });
      return;
    }
    // A `Mut` read out of whichever holder a choice gives, or copied with what it is in, is still
    // there, so each holder lends its own.
    const read = cx.instance.types.get(e);
    const copied =
      this.refMutability(cx, lentAs ?? read) ??
      (read !== undefined && cx.tables.typing.holdsMut(read)
        ? true
        : undefined);
    this.givenInto(cx, e, copied, out);
    // A field, element or unwrapped Option of a returned reference reaches into what that
    // reference borrows, so it lends what the reference does.
    if (
      projectsAway(cx.instance, e) &&
      this.key(cx, e) === undefined &&
      this.fromCallProjected(cx, e)
    ) {
      this.lentProjected(cx, e, out);
      return;
    }
    // An array made with elements put in, or anything read out of it, lends what they do.
    const made = readFrom(e);
    if (
      made.kind === "call" &&
      made.callee.kind === "member" &&
      this.pops(cx, made)
    ) {
      this.lentInto(cx, made.callee.object, out);
      if (ARRAY_CALLBACKS.has(made.callee.name)) {
        const place = this.lendsElements(cx, made.callee.object)
          ? this.key(cx, made.callee.object)
          : undefined;
        if (place !== undefined)
          out.push({
            place,
            at: this.spot(cx, made.callee.object),
            mutable: false,
          });
        for (const a of made.args) this.lentInto(cx, a, out);
        return;
      }
      for (let i = given(made.callee.name); i < made.args.length; i++)
        if (made.args[i]!.kind !== "spread")
          this.lentInto(cx, made.args[i]!, out);
      return;
    }
    // A call's returned reference lends again what it borrows from, a receiver included; a
    // future lends it mutably when it holds a mutable reference.
    const from = cx.instance.borrowsFrom.get(e);
    if (from !== undefined) {
      const result = lentAs ?? cx.instance.types.get(e)!;
      const mutable = this.isRef(cx, result)
        ? cx.tables.typing.rec(result).mutable
        : cx.tables.typing.holdsMut(result);
      const direct = this.isRef(cx, result);
      for (const s of from) {
        const shared = direct && this.takenShared(cx, e, s);
        this.sourceInto(cx, s, mutable && !shared, out);
      }
      return;
    }
    const type = cx.instance.types.get(e);
    const place = this.key(cx, e);
    // A shared reference passed on is just another pointer, which needs nothing lent; a
    // mutable one lends itself, shared or mutably as it is passed on.
    // A mutable reference or nothing passed on lends itself as a mutable reference does.
    const ref = this.refMutability(cx, lentAs ?? type);
    const held = this.heldMutably(cx, e);
    const whole = this.lentWhole(cx, e, lentAs);
    if (whole) this.wholeLoans.add(e.start);
    if (place === undefined || ref === undefined || (held === false && !whole))
      return;
    out.push({ place, at: this.spot(cx, e), mutable: ref });
  }

  // Adds each place a choice may give, lent `mutable`, but none for a value that lends nothing.
  private givenInto(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    mutable: boolean | undefined,
    out: Mut<Part[]>,
  ): void {
    if (mutable === undefined || this.key(cx, e) !== undefined) return;
    for (const place of this.givenPlaces(cx, e))
      if (!out.some((p) => p.place === place))
        out.push({ place, at: this.spot(cx, e), mutable });
  }

  // `givenInto`, lent to a holder that doesn't hold the place yet.
  /** @throws {CompileError} */
  private lendGiven(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    holder: LocalId,
    e: Ref<Expr>,
    mutable: boolean | undefined,
  ): void {
    let parts: Part[] = [];
    this.givenInto(cx, e, mutable, parts);
    for (let i: usize = 0; i < parts.length; i++) {
      if (this.state === null) return;
      const p: Ref<Part> = parts[i]!;
      let held = false;
      for (const l of this.state.loans.values())
        if (l.place === p.place && l.holders.has(holder)) held = true;
      if (!held)
        this.lend(
          cx,
          p.place,
          p.mutable,
          p.at,
          holder,
          undefined,
          undefined,
          p.at.start,
          partKey(p.at.start, i + GIVEN),
        );
    }
  }

  // Whether the place `e` is lent whole, as `lentAs`.
  lentWhole(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    lentAs: Type | undefined,
  ): boolean {
    if (lentAs === undefined || !this.isRef(cx, lentAs)) return false;
    const at = this.places(cx).seenThrough(e);
    const local = at.kind === "ident" ? this.localAt(cx, at) : undefined;
    const kept =
      local !== undefined
        ? cx.tables.arenas.localOf(local).type
        : this.storedType(cx, at);
    return this.optionWhole(cx, kept, lentAs);
  }

  // Whether a place keeping a `Ref<T> | null` as `kept` is lent as a reference to that Option,
  // which borrows the place itself, not only what the reference in it points to.
  optionWhole(
    cx: Mut<MoveCx<T, B, I>>,
    kept: Type | undefined,
    lentAs: Type,
  ): boolean {
    if (kept === undefined || !this.isRef(cx, lentAs)) return false;
    const target = cx.tables.typing.lower(cx.tables.typing.rec(lentAs).to);
    const held = cx.tables.typing.lower(kept);
    return (
      cx.tables.typing.optionRef(target) !== undefined &&
      cx.tables.typing.optionRef(held) !== undefined
    );
  }

  // Whether a call takes a source its returned reference borrows from by shared reference: the
  // receiver of a method that doesn't change it, or an argument to a `Ref` parameter. A mutable
  // result then began in one of std's methods that change their object from within, and the
  // source stays lent read-only, so a second such call may run while the first's result lives.
  takenShared(cx: Ref<MoveCx<T, B, I>>, e: Ref<Expr>, s: Ref<Expr>): boolean {
    if (e.kind !== "call") return false;
    const target = cx.instance.calls.get(e);
    if (target === undefined) return false;
    const f = bodyOf(cx.tables.arenas, cx.tables.arenas.instanceOf(target));
    if (e.callee.kind === "member" && e.callee.object.id === s.id)
      return f.self !== undefined && !f.self.mutable && f.self.owned !== true;
    for (let i: usize = 0; i < e.args.length && i < f.params.length; i++) {
      if (e.args[i]!.id === s.id) return sharedParam(f.params[i]!);
    }
    return false;
  }

  // Whether an assignment to this target points a reference somewhere else. Any other
  // assignment stores into a place: an owned one, or what a mutable reference points to.
  repointed(cx: Ref<MoveCx<T, B, I>>, target: Ref<Expr>): boolean {
    const t = cx.instance.types.get(target);
    if (this.refMutability(cx, t) === undefined) return false;
    return !(
      t !== undefined &&
      this.isRef(cx, t) &&
      this.coercions.has(target.id)
    );
  }

  // Whether a reference, or an Option holding one, is mutable; undefined for any other type.
  refMutability(
    cx: Ref<MoveCx<T, B, I>>,
    t: Type | undefined,
  ): boolean | undefined {
    if (t === undefined) return undefined;
    const r = this.isRef(cx, t) ? t : cx.tables.typing.optionRef(t);
    return r === undefined ? undefined : cx.tables.typing.rec(r).mutable;
  }

  // `refMutability` of the reference the place `e` names holds. A mutable one narrowed to several
  // members is read as a shared one, to a copy whose contents are still the place's.
  heldMutably(
    this: Mut<this>,
    cx: Ref<MoveCx<T, B, I>>,
    e: Ref<Expr>,
  ): boolean | undefined {
    const read = this.refMutability(cx, cx.instance.types.get(e));
    if (read !== false) return read;
    const inner = unwrapTransparent(e);
    if (inner !== undefined) return this.heldMutably(cx, inner) ?? read;
    const local = e.kind === "ident" ? this.localAt(cx, e) : undefined;
    const declared =
      local !== undefined
        ? cx.tables.arenas.localOf(local).type
        : cx.instance.narrowedFields?.get(e);
    return this.refMutability(cx, declared) ?? read;
  }

  // Whether `e` is a mutable reference met as itself.
  mutableRef(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>, e: Ref<Expr>): boolean {
    const t = cx.instance.types.get(e);
    return (
      t !== undefined &&
      this.coercionOf(cx, e) === undefined &&
      this.isRef(cx, t) &&
      cx.tables.typing.rec(t).mutable
    );
  }

  // What a call's result borrows from one of its sources: what the source lends, or, for a
  // receiver that is a place, the place itself.
  sourceInto(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    s: Ref<Expr>,
    mutable: boolean,
    out: Mut<Part[]>,
  ): void {
    const place = this.key(cx, s);
    // A mutable reference is lent as a place is, shared when the call only reads through it.
    if (place !== undefined && this.mutableRef(cx, s)) {
      out.push({ place, at: this.spot(cx, s), mutable });
      return;
    }
    const before = out.length;
    this.lentInto(cx, s, out);
    if (!this.isRef(cx, cx.instance.types.get(s)!))
      this.givenInto(cx, s, mutable, out);
    let chosen: Part[] = [];
    this.choiceInto(cx, s, chosen);
    addUnlent(out, chosen);
    if (
      out.length > before ||
      place === undefined ||
      this.isRef(cx, cx.instance.types.get(s)!)
    )
      return;
    out.push({ place, at: this.spot(cx, s), mutable });
  }

  // A call: what a nested function it calls captures, its callee, its receiver lent to it, its
  // arguments handed over or lent, and what it may keep, held once its own loans have ended.
  /** @throws {CompileError} */
  call(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>, e: Ref<Expr>): void {
    if (e.kind !== "call") return;
    // Printing, `format`, `inspect`, `JSON.stringify`, `Array.isArray`, `assert`, std:math's bit
    // operations, the explicit panics, and the copies between fixed arrays and arrays read their
    // arguments.
    // An inspect's options are a literal the checker never typed as a whole: only their values are read.
    if (cx.tables.inspectCalls.has(e)) {
      this.expr(cx, e.args[0]!);
      const options: Ref<Expr> = e.args[e.args.length - 1]!;
      if (e.args.length > 1 && options.kind === "object")
        for (const p of options.props)
          if (p.kind === "property") this.expr(cx, p.value);
      return;
    }
    // Inline assembly's options object is not typed as a whole: read its inputs and assign its outputs.
    if (
      e.callee.kind === "ident" &&
      e.callee.name === "asm" &&
      cx.instance.calls.get(e) === undefined &&
      !cx.instance.types.has(e.callee)
    ) {
      if (e.args.length === 2) {
        const opts: Ref<Expr> = e.args[1]!;
        if (opts.kind === "object") {
          // Pass 1: evaluate all explicit input expressions before any output is written.
          for (const p of opts.props) {
            if (p.kind !== "property" || p.key !== "in" || p.value.kind !== "array")
              continue;
            for (const entry of p.value.elements) {
              if (
                entry !== undefined &&
                entry.kind === "array" &&
                entry.elements.length === 2 &&
                entry.elements[1] !== undefined
              )
                this.expr(cx, entry.elements[1]!);
            }
          }
          // Pass 2: read `+` output targets (and evaluate index expressions for `=` targets).
          for (const p of opts.props) {
            if (p.kind !== "property" || p.key !== "out" || p.value.kind !== "array")
              continue;
            for (const entry of p.value.elements) {
              if (
                entry !== undefined &&
                entry.kind === "array" &&
                entry.elements.length === 2 &&
                entry.elements[0] !== undefined &&
                entry.elements[1] !== undefined
              ) {
                const cExpr: Ref<Expr> = entry.elements[0]!;
                const tExpr: Ref<Expr> = entry.elements[1]!;
                const reads = cExpr.kind === "string" && cExpr.value.startsWith("+");
                if (reads) this.expr(cx, tExpr);
                else this.indexes(cx, tExpr);
              }
            }
          }
          // Pass 3: record assignments to all output targets.
          for (const p of opts.props) {
            if (p.kind !== "property" || p.key !== "out" || p.value.kind !== "array")
              continue;
            for (const entry of p.value.elements) {
              if (
                entry !== undefined &&
                entry.kind === "array" &&
                entry.elements.length === 2 &&
                entry.elements[0] !== undefined &&
                entry.elements[1] !== undefined
              ) {
                const cExpr: Ref<Expr> = entry.elements[0]!;
                const tExpr: Ref<Expr> = entry.elements[1]!;
                const reads = cExpr.kind === "string" && cExpr.value.startsWith("+");
                this.assign(cx, tExpr, e.end, reads);
              }
            }
          }
        }
      }
      return;
    }
    if (cx.tables.bitCalls.has(e)) {
      const name = cx.tables.bitCalls.get(e)!;
      const rotate = name === "rotateLeft" || name === "rotateRight";
      if (e.callee.kind === "member" && e.args.length === (rotate ? 1 : 0))
        this.expr(cx, e.callee.object);
      for (const a of e.args) this.expr(cx, a);
      return;
    }
    if (
      cx.tables.asserts.has(e) ||
      cx.tables.panics.has(e) ||
      cx.tables.printCalls.has(e) ||
      cx.tables.formatCalls.has(e) ||
      cx.tables.floatBits.has(e) ||
      cx.tables.hintCalls.has(e) ||
      cx.tables.jsonCalls.get(e) === "stringify" ||
      cx.tables.kindTests.has(e) ||
      cx.tables.fixedArrays.has(e) ||
      cx.tables.fixedFroms.has(e)
    ) {
      for (const a of e.args) this.expr(cx, a);
      return;
    }
    // `abort` reads its handle, which stays where it is to be awaited.
    if (cx.tables.abortCalls.has(e)) {
      if (e.callee.kind === "member") this.expr(cx, e.callee.object);
      return;
    }
    if (cx.tables.joinCalls.has(e)) {
      if (e.callee.kind === "member")
        this.expr(cx, e.callee.object, consumer("moves.movedJoin", [PLACE]));
      return;
    }
    // `Promise.all` and `Promise.race` take each future in their list as an argument, so what
    // one borrows is lent while the others are made, and two can't conflict.
    if (cx.tables.combinedCalls.has(e)) {
      const name = `'Promise.${e.callee.kind === "member" || e.callee.kind === "ident" ? e.callee.name : ""}'`;
      const list: Ref<Expr> = e.args[0]!;
      if (list.kind === "array") {
        for (const x of list.elements)
          if (x !== undefined) this.handOverOne(cx, x, name, e, false);
      } else this.handOverOne(cx, list, name, e, false);
      this.callEnded(cx, e);
      return;
    }
    // An iterator helper's call is named by the method written.
    const name =
      e.shown !== undefined
        ? `'${e.shown}'`
        : e.callee.kind === "member" || e.callee.kind === "ident"
          ? `'${e.callee.name}'`
          : e.callee.kind === "super"
            ? "'super'"
            : "the function";
    // What the call may keep is held once its own loans have ended.
    const keeps = this.callInside(cx, e, name);
    this.callEnded(cx, e);
    if (keeps) this.keepReceiver(cx, e);
    if (cx.instance.raises.has(e)) this.raising(cx);
  }

  // The part of a call checked while its own loans are live: whether what it lends may be kept.
  /** @throws {CompileError} */
  callInside(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    name: string,
  ): boolean {
    if (e.kind !== "call") return false;
    // A nested function called by name, itself included, uses what it captures for the
    // call: lent shared while its arguments run, so they may read it, then mutably for the
    // call where it changes it, so nothing borrowed from those may be live across it. Keys
    // below zero and between whole numbers, one per capture, so no other loan can replace
    // these.
    let captures: CallCapture[] = [];
    const callee: Span = { start: e.callee.start, end: e.callee.end };
    if (cx.tables.selfCalls.has(e)) {
      if (cx.instance.captures !== undefined)
        for (const alias of cx.instance.captures.keys())
          captures.push({
            alias,
            changes: changesCaptured(cx.instance, alias),
            key: 0,
          });
    } else {
      const built = cx.instance.envs?.get(e);
      if (built !== undefined) {
        const inner = cx.tables.arenas.instanceOf(built.of);
        let aliases: LocalId[] = [];
        for (const alias of inner.captures!.keys()) aliases.push(alias);
        for (let i: usize = 0; i < built.env.length; i++)
          captures.push({
            alias: built.env[i]!,
            changes: changesCaptured(inner, aliases[i]!),
            key: 0,
          });
      }
    }
    for (let i: usize = 0; i < captures.length; i++)
      captures[i]!.key = -((callee.start as f64) + ((i as f64) + 1) / 8192);
    for (const c of captures) {
      const alias = cx.tables.arenas.localOf(c.alias);
      const at: Spot = {
        start: callee.start,
        end: callee.end,
        shown: alias.name,
      };
      const place = String(alias.id);
      const aliasName = alias.name;
      try {
        this.usable(cx, at, place);
      } catch (err) {
        // The variable isn't written at the call, so the message says the function uses it.
        if (err instanceof CompileError && !cx.tables.selfCalls.has(e)) {
          let out = catalogued(
            err.code,
            "moves.usesCaptured",
            [name, aliasName, err.message],
            err.start,
            err.end,
          );
          out.notes = copyNotes(err.notes);
          throw withFixes(out, copyFixes(err.fixes));
        }
        throw err;
      }
      this.lend(cx, place, false, at, undefined, name, e.id, at.start, c.key);
    }
    // A closure is read to call it, or taken over when it can run only once.
    const run =
      e.callee.kind === "ident"
        ? cx.tables.typing.lower(cx.instance.types.get(e.callee) ?? "void")
        : undefined;
    if (e.callee.kind === "ident" && cx.instance.locals.has(e.callee)) {
      const r = this.record(cx, run);
      const once = r?.kind === "closure" && r.once !== undefined;
      this.expr(
        cx,
        e.callee,
        once ? consumer("moves.movedCalledOnce", [PLACE]) : undefined,
      );
    }
    // A method's receiver is lent to it for the call, mutably when the method changes it.
    // A mutable receiver is lent shared while the arguments run, so they may read it, and
    // mutably for the call itself.
    // A callee that is itself a value, like an arrow called at once, runs first.
    const dyn = cx.tables.dynCalls.get(e);
    const dynMutable = dyn !== undefined && (dyn.mutable || dyn.owned);
    const dynOwned = dyn !== undefined && dyn.owned;
    const dynCallable = dyn?.callable !== undefined;
    let calleeLoans: CalleeLoan[] = [];
    if (
      e.callee.kind !== "ident" &&
      e.callee.kind !== "member" &&
      e.callee.kind !== "super" &&
      !dynCallable
    ) {
      this.expr(cx, e.callee);
      // A closure value evaluated directly as the callee (such as an immediately-called arrow)
      // borrows what it captures across argument evaluation, upgrading mutable captures for the call.
      const calleeParts = this.lent(cx, e.callee);
      let ci: usize = 0;
      for (const p of calleeParts) {
        const k = -(
          (callee.start as f64) +
          (((captures.length + ci) as f64) + 1) / 8192
        );
        ci++;
        this.lend(
          cx,
          p.place,
          false,
          p.at,
          undefined,
          name,
          e.id,
          p.at.start,
          k,
        );
        if (p.mutable)
          calleeLoans.push({
            place: p.place,
            at: copySpot(p.at),
            changes: true,
            key: k,
          });
      }
    }
    // Through a Dyn, the receiver its interface declares; a stored callable called as a name,
    // an element or any other value is itself what is lent to the call.
    if (e.callee.kind === "member") {
      if (fieldCall(cx.tables, cx.instance, e))
        return this.callOn(cx, e, name, e.callee, captures, calleeLoans);
      return this.callOn(cx, e, name, e.callee.object, captures, calleeLoans);
    }
    if (dyn !== undefined && dyn.callable !== undefined)
      return this.callWithin(cx, e, name, e.callee, dyn.callable.id, captures);
    return this.callOn(cx, e, name, undefined, captures, calleeLoans);
  }

  // A stored callable a call's callee holds, found by id, which it calls on.
  /** @throws {CompileError} */
  callWithin(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    name: string,
    at: Ref<Expr>,
    id: usize,
    captures: Ref<CallCapture[]>,
  ): boolean {
    if (at.id === id) return this.callOn(cx, e, name, at, captures, []);
    const inner = unwrapTransparent(at);
    if (inner !== undefined)
      return this.callWithin(cx, e, name, inner, id, captures);
    if (at.kind === "member" || at.kind === "index")
      return this.callWithin(cx, e, name, at.object, id, captures);
    return this.callOn(cx, e, name, undefined, captures, []);
  }

  // The rest of a call, given what it lends as its receiver.
  /** @throws {CompileError} */
  callOn(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    name: string,
    object: Ref<Expr> | undefined,
    captures: Ref<CallCapture[]>,
    calleeLoans: Ref<CalleeLoan[]>,
  ): boolean {
    if (e.kind !== "call") return false;
    const callee: Span = { start: e.callee.start, end: e.callee.end };
    const dyn = cx.tables.dynCalls.get(e);
    const dynMutable = dyn !== undefined && (dyn.mutable || dyn.owned);
    const dynOwned = dyn !== undefined && dyn.owned;
    const place =
      object !== undefined ? this.key(cx, storedIn(object)) : undefined;
    const target = cx.instance.calls.get(e);
    const self =
      target !== undefined
        ? bodyOf(cx.tables.arenas, cx.tables.arenas.instanceOf(target)).self
        : undefined;
    const hasSelf = self !== undefined || dyn !== undefined;
    const selfMutable = self !== undefined ? self.mutable : dynMutable;
    const selfOwned = self !== undefined ? self.owned === true : dynOwned;
    // An owning method takes its receiver over, as an argument it is handed.
    if (object !== undefined && selfOwned) {
      this.expr(cx, object, consumer("moves.movedReceiver", [PLACE, name]));
      this.handOver(cx, e.args, name, e);
      return false;
    }
    if (object !== undefined) this.expr(cx, object);
    // An array's `push` and `pop`, and a generator's `next`, change it: it is lent shared
    // while the arguments run, as a mutating method's object is, then changed, which nothing
    // borrowing it may see.
    const method = e.callee.kind === "member" ? e.callee.name : "";
    const builtin =
      object !== undefined &&
      target === undefined &&
      e.callee.kind === "member" &&
      method !== "clone";
    const changes =
      builtin &&
      (this.generator(cx, object!) ||
        (this.array(cx, object!) && ARRAY_CHANGES.has(method)) ||
        (this.mapped(cx, object!) && MAP_CHANGES.has(method)));
    // Any other array, Map, Set or bigint method reads it, lent shared while its arguments and
    // its callback run, as a string is while a regex goes through it.
    // A shared value's, an Rc's or a lock's `update` and `read` hand their callback a pointer
    // into the value the receiver reaches, so the callback can't replace or drop the receiver.
    const reads =
      builtin &&
      !changes &&
      (this.array(cx, object!) ||
        this.mapped(cx, object!) ||
        this.received(cx, object!) === "bigint" ||
        cx.tables.regexStringCalls.has(e) ||
        (this.locking(cx, object!) &&
          (method === "update" || method === "read")));
    if (
      object !== undefined &&
      place !== undefined &&
      (hasSelf || changes || reads)
    ) {
      const at10 = this.spot(cx, object);
      this.lend(cx, place, false, at10, undefined, name, e.id);
    }
    // One found through a choice or an Option is lent as everything it is read through.
    let through: { n: usize } = { n: 0 };
    if (
      object !== undefined &&
      place === undefined &&
      (hasSelf || ((changes || reads) && !this.choiceCopied(cx, object)))
    )
      this.lendReadPlaces(cx, object, true, name, e.id, e.end, through);
    // A receiver that is a reference a call gave lends again what that reference borrows
    // from, for the whole call, so its callback can't replace what the reference reaches.
    let parts: Part[] = [];
    if (
      object !== undefined &&
      place === undefined &&
      (hasSelf || changes || reads)
    ) {
      parts = this.lent(cx, object);
      this.choiceInto(cx, object, parts);
    }
    if (object !== undefined && place === undefined) {
      let given: Part[] = [];
      for (const p of this.givenPlaces(cx, storedIn(object)))
        given.push({ place: p, at: this.spot(cx, object), mutable: true });
      addUnlent(parts, given);
    }
    for (let i: usize = 0; i < parts.length; i++)
      this.lend(
        cx,
        parts[i]!.place,
        false,
        parts[i]!.at,
        undefined,
        name,
        e.id,
        parts[i]!.at.start,
        partKey(parts[i]!.at.start, i),
      );
    this.handOver(cx, e.args, name, e);
    for (const c of captures) {
      if (!c.changes || this.state === null) continue;
      this.state.loans.delete(c.key);
      const at: Spot = {
        start: callee.start,
        end: callee.end,
        shown: cx.tables.arenas.localOf(c.alias).name,
      };
      const place = String(cx.tables.arenas.localOf(c.alias).id);
      // A call of itself lends on only what the rest of the function does.
      const lent = this.lentOn.has(place);
      this.lend(cx, place, true, at, undefined, name, e.id, e.end - 1, c.key);
      if (!lent && cx.tables.selfCalls.has(e)) this.lentOn.delete(place);
    }
    for (const c of calleeLoans) {
      if (!c.changes || this.state === null) continue;
      this.state.loans.delete(c.key);
      this.lend(
        cx,
        c.place,
        true,
        c.at,
        undefined,
        name,
        e.id,
        e.end - 1,
        c.key,
      );
    }
    if ((changes || selfMutable) && this.state !== null)
      for (let i: usize = 0; i < through.n; i++)
        this.state.loans.delete(partKey(e.end, i));
    if (object !== undefined && changes) {
      if (this.state !== null) {
        this.state.loans.delete(object.start as f64);
        for (let i: usize = 0; i < parts.length; i++)
          this.state.loans.delete(partKey(parts[i]!.at.start, i));
      }
      this.change(cx, object);
    }
    if (
      object !== undefined &&
      place !== undefined &&
      selfMutable &&
      this.state !== null
    ) {
      this.state.loans.delete(object.start as f64);
      const at11 = this.spot(cx, object);
      this.lend(cx, place, true, at11, undefined, name, e.id, e.end - 1);
    }
    if (hasSelf && selfMutable) {
      for (let i: usize = 0; i < parts.length; i++) {
        const key = partKey(parts[i]!.at.start, i);
        if (this.state !== null) this.state.loans.delete(key);
        this.lend(
          cx,
          parts[i]!.place,
          parts[i]!.mutable,
          parts[i]!.at,
          undefined,
          name,
          e.id,
          e.end - 1,
          key,
        );
      }
    }
    // A method that changes its object, or a base's constructor, may keep what is lent,
    // when the object has somewhere to keep a reference.
    // An array of references keeps the references stored in it.
    if (
      object !== undefined &&
      changes &&
      ARRAY_KEEPS.has(method) &&
      this.array(cx, object)
    ) {
      const pushedTo = cx.instance.types.get(object);
      return (
        pushedTo !== undefined &&
        cx.tables.typing.holdsRef(this.deref(cx, pushedTo))
      );
    }
    const keeper = object ?? (e.callee.kind === "super" ? e.callee : undefined);
    if (keeper === undefined) return false;
    const keeperType = cx.instance.types.get(keeper);
    const holder =
      keeperType === undefined ||
      cx.tables.typing.holdsRef(this.deref(cx, keeperType));
    if (!holder || !(selfMutable || e.callee.kind === "super")) return false;
    // A method whose body is known to store nothing holding references in `this` keeps none of
    // what it is given.
    return (
      target === undefined ||
      cx.tables.arenas.instanceOf(target).keeps !== false
    );
  }

  // A method that changes its object, or a base's constructor, may keep what it is given, held
  // by its receiver.
  /** @throws {CompileError} */
  keepReceiver(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>, e: Ref<Expr>): void {
    if (e.kind !== "call") return;
    if (e.callee.kind === "member") {
      if (fieldCall(cx.tables, cx.instance, e))
        this.keep(cx, e.callee, e.args, true);
      else this.keep(cx, e.callee.object, e.args, true);
      return;
    }
    const callable = cx.tables.dynCalls.get(e)?.callable;
    if (callable !== undefined)
      this.keepWithin(cx, e.callee, callable.id, e.args);
    else if (e.callee.kind === "super") this.keep(cx, e.callee, e.args, true);
  }

  /** @throws {CompileError} */
  keepWithin(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    at: Ref<Expr>,
    id: usize,
    args: Ref<Expr[]>,
  ): void {
    if (at.id === id) {
      this.keep(cx, at, args, true);
      return;
    }
    const inner = unwrapTransparent(at);
    if (inner !== undefined) {
      this.keepWithin(cx, inner, id, args);
      return;
    }
    if (at.kind === "member" || at.kind === "index") {
      this.keepWithin(cx, at.object, id, args);
      return;
    }
  }

  // Adds a shared temporary loan on `place` directly without running `free()`, used for
  // underlying places reached through an already-validated `Ref` or `Mut` so a live `Mut`'s
  // own mutable loan does not self-conflict while later operands or case tests still cannot
  // mutate or move the underlying place.
  lendBorrowDirect(
    this: Mut<this>,
    place: string,
    at: Ref<Spot>,
    callName: string,
    callAt: usize,
    ownerStart: usize,
    idx: Mut<{ n: usize }>,
  ): void {
    if (
      this.state === null ||
      place === TEMPORARY ||
      place.startsWith(MATCH_TEMP) ||
      place.startsWith(COPY) ||
      place.startsWith("param ")
    )
      return;
    const k = partKey(ownerStart, idx.n);
    idx.n++;
    this.state.loans.set(k, {
      place,
      mutable: false,
      start: at.start,
      end: at.end,
      holders: new Set<LocalId>(),
      call: callName,
      callAt,
    });
  }

  // Collects places reached through `pointsInto` on `e` and any enclosing member/index/wrapper
  // bases (for example `getBoxRef(r).g`, where `pointsInto` on the field is empty because the
  // field itself does not hold a reference).
  collectProjectedPoints(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    seen: Mut<string[]>,
  ): void {
    for (const p of this.pointsInto(cx, e)) if (!seen.includes(p)) seen.push(p);
    if (e.kind === "member" || e.kind === "index")
      this.collectProjectedPoints(cx, e.object, seen);
    else {
      const inner = unwrapTransparent(e);
      if (inner !== undefined) this.collectProjectedPoints(cx, inner, seen);
    }
  }

  // Walks statements inside a `match` arm block to lend any places returned as the arm's value
  // without descending into nested `match` expressions or closures.
  /** @throws {CompileError} */
  lendMatchStmt(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    s: Ref<Stmt>,
    force: boolean,
    callName: string,
    callAt: usize,
    ownerStart: usize,
    idx: Mut<{ n: usize }>,
  ): void {
    switch (s.kind) {
      case "return":
        if (s.value !== undefined && cx.instance.jumps.has(s))
          this.lendReadPlaces(
            cx,
            s.value,
            force,
            callName,
            callAt,
            ownerStart,
            idx,
          );
        break;
      case "if":
        this.lendMatchReturns(
          cx,
          s.then,
          force,
          callName,
          callAt,
          ownerStart,
          idx,
        );
        if (s.else !== undefined)
          this.lendMatchReturns(
            cx,
            s.else,
            force,
            callName,
            callAt,
            ownerStart,
            idx,
          );
        break;
      case "block":
      case "comptime":
      case "unsafe":
      case "while":
      case "doWhile":
      case "for":
      case "forOf":
        this.lendMatchReturns(
          cx,
          s.body,
          force,
          callName,
          callAt,
          ownerStart,
          idx,
        );
        break;
      case "labeled":
        this.lendMatchStmt(
          cx,
          s.body,
          force,
          callName,
          callAt,
          ownerStart,
          idx,
        );
        break;
      case "switch":
        for (const c of s.cases)
          this.lendMatchReturns(
            cx,
            c.body,
            force,
            callName,
            callAt,
            ownerStart,
            idx,
          );
        break;
      case "try":
        this.lendMatchReturns(
          cx,
          s.block,
          force,
          callName,
          callAt,
          ownerStart,
          idx,
        );
        if (s.handler !== undefined)
          this.lendMatchReturns(
            cx,
            s.handler,
            force,
            callName,
            callAt,
            ownerStart,
            idx,
          );
        if (s.finalizer !== undefined)
          this.lendMatchReturns(
            cx,
            s.finalizer,
            force,
            callName,
            callAt,
            ownerStart,
            idx,
          );
        break;
      default:
        break;
    }
  }

  /** @throws {CompileError} */
  lendMatchReturns(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    list: Ref<Stmt[]>,
    force: boolean,
    callName: string,
    callAt: usize,
    ownerStart: usize,
    idx: Mut<{ n: usize }>,
  ): void {
    for (const s of list)
      this.lendMatchStmt(cx, s, force, callName, callAt, ownerStart, idx);
  }

  // Lends places read by a comparison's LHS or a `switch` discriminant across later operands or
  // case tests when they hold a move-only value (or when `force` is set for a switch discriminant
  // coerced to a move-only type), including any places borrowed through held references.
  /** @throws {CompileError} */
  lendReadPlaces(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    force: boolean,
    callName: string,
    callAt: usize,
    ownerStart: usize,
    idx: Mut<{ n: usize }>,
  ): void {
    if (this.state === null) return;
    const inner = unwrapTransparent(e);
    if (inner !== undefined) {
      this.lendReadPlaces(cx, inner, force, callName, callAt, ownerStart, idx);
      return;
    }
    if (e.kind === "assign" && e.op === "=") {
      this.lendReadPlaces(
        cx,
        e.target,
        force,
        callName,
        callAt,
        ownerStart,
        idx,
      );
      return;
    }
    if (e.kind === "conditional") {
      if (cx.instance.types.has(e.then))
        this.lendReadPlaces(
          cx,
          e.then,
          force,
          callName,
          callAt,
          ownerStart,
          idx,
        );
      if (cx.instance.types.has(e.else))
        this.lendReadPlaces(
          cx,
          e.else,
          force,
          callName,
          callAt,
          ownerStart,
          idx,
        );
      return;
    }
    if (
      e.kind === "binary" &&
      (e.op === "??" || e.op === "||" || e.op === "&&")
    ) {
      this.lendReadPlaces(cx, e.left, force, callName, callAt, ownerStart, idx);
      this.lendReadPlaces(
        cx,
        e.right,
        force,
        callName,
        callAt,
        ownerStart,
        idx,
      );
      return;
    }
    if (e.kind === "match") {
      for (const arm of e.arms) {
        if (arm.body.kind === "block")
          this.lendMatchReturns(
            cx,
            arm.body.body,
            force,
            callName,
            callAt,
            ownerStart,
            idx,
          );
        else
          this.lendReadPlaces(
            cx,
            arm.body,
            force,
            callName,
            callAt,
            ownerStart,
            idx,
          );
      }
      return;
    }
    const ownType = cx.instance.types.get(e);
    const mustLend =
      force ||
      (ownType !== undefined &&
        cx.tables.typing.holdsMoveOnly(this.deref(cx, ownType)));
    if (!mustLend) return;
    const at = this.spot(cx, e);
    const place = this.key(cx, e);
    if (place !== undefined) {
      const k = partKey(ownerStart, idx.n);
      idx.n++;
      this.lend(cx, place, false, at, undefined, callName, callAt, at.start, k);
      const root = this.rootLocal(cx, e);
      if (
        root !== undefined &&
        cx.tables.typing.holdsRef(cx.tables.arenas.localOf(root).type) &&
        this.state !== null
      ) {
        let heldPlaces: string[] = [];
        for (const loan of this.state.loans.values()) {
          if (loan.holders.has(root) && !heldPlaces.includes(loan.place))
            heldPlaces.push(loan.place);
        }
        for (const hp of heldPlaces)
          this.lendBorrowDirect(hp, at, callName, callAt, ownerStart, idx);
      }
      return;
    }
    // A field or an element of what a choice gives, or of what an Option or a union holds, is read
    // through that too.
    if (
      (e.kind === "member" || e.kind === "index") &&
      !cx.instance.calls.has(e) &&
      !cx.instance.copiesOut.has(e) &&
      cx.instance.types.has(e.object)
    )
      this.lendReadPlaces(
        cx,
        e.object,
        true,
        callName,
        callAt,
        ownerStart,
        idx,
      );
    let seen: string[] = [];
    this.collectProjectedPoints(cx, e, seen);
    for (const part of this.lent(cx, e)) {
      if (!seen.includes(part.place)) seen.push(part.place);
      const n = parseInt(part.place.split(".")[0]!);
      const partRoot = n !== undefined ? this.byId.get(n as usize) : undefined;
      if (
        partRoot !== undefined &&
        cx.tables.typing.holdsRef(cx.tables.arenas.localOf(partRoot).type) &&
        this.state !== null
      ) {
        for (const loan of this.state.loans.values()) {
          if (loan.holders.has(partRoot) && !seen.includes(loan.place))
            seen.push(loan.place);
        }
      }
    }
    for (const hp of seen)
      this.lendBorrowDirect(hp, at, callName, callAt, ownerStart, idx);
  }

  // Releases temporary loans belonging to the call, comparison, or switch `callAt`.
  releaseCallAt(this: Mut<this>, callAt: usize): void {
    if (this.state === null) return;
    let ended: f64[] = [];
    for (const [at, loan] of this.state.loans)
      if (
        loan.call !== undefined &&
        loan.callAt === callAt &&
        loan.holders.size === 0
      )
        ended.push(at);
    for (const at of ended) this.state.loans.delete(at);
  }

  // Once a call returns, what was lent to it alone is free again.
  callEnded(this: Mut<this>, cx: Ref<MoveCx<T, B, I>>, call: Ref<Expr>): void {
    this.releaseCallAt(call.id);
  }

  // Reads or hands over a place, which must still hold its value and not be lent so as to
  // forbid it.
  /** @throws {CompileError} */
  use(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Named>,
    consume?: Consumer,
    type: Type = e.kind === "shorthand"
      ? cx.tables.arenas.localOf(this.localAt(cx, e)!).type
      : (cx.instance.types.get(e) ?? "void"),
  ): void {
    const place = this.key(cx, e)!;
    const at12 = this.spot(cx, e);
    this.usable(cx, at12, place);
    const moving = consume !== undefined && !cx.tables.typing.isCopy(type);
    if (moving && place.includes(".[]")) throw this.elementMove(cx, e, type);
    const at13 = this.spot(cx, e);
    this.free(cx, place, at13, moving ? "move" : "read");
    if (!moving || this.state === null) return;
    const rootId = this.rootLocal(cx, e);
    const root =
      rootId !== undefined ? cx.tables.arenas.localOf(rootId) : undefined;
    const moveInfo = this.moveFixFor(cx, e, type);
    // A `using` binding's value stays in its scope, whose end disposes it.
    if (
      root !== undefined &&
      root.using === true &&
      place === String(root.id)
    ) {
      const held = cx.tables.typing.show(root.type);
      throw withFixes(
        catalogued(
          "E0215",
          "moves.usingMoved",
          [root.name, held],
          e.start,
          e.end,
        ),
        this.fixesForMove(cx, moveInfo),
      );
    }
    if (
      root !== undefined &&
      (this.isRef(cx, root.type) ||
        cx.tables.typing.optionRef(root.type) !== undefined)
    ) {
      const name = root.name;
      throw withFixes(
        catalogued(
          "E0202",
          this.hinted(cx, type, "moves.outOfBorrow"),
          [this.text(cx, e), name],
          e.start,
          e.end,
        ),
        this.fixesForMove(cx, moveInfo),
      );
    }
    // Nor out of a reference a field holds, or a shared value every clone of it uses.
    const low = cx.tables.typing.lower(type);
    const copies =
      e.kind !== "shorthand" &&
      (this.copied.has(e.id) ||
        (!this.emptying.has(e.id) && !cx.tables.typing.holdsMoveOnly(low)));
    this.movedThrough(cx, e, e, type, copies);
    if (place.startsWith("this") && cx.f.self?.owned !== true) {
      throw withFixes(
        catalogued(
          "E0202",
          this.hinted(cx, type, "moves.outOfThis"),
          [this.text(cx, e)],
          e.start,
          e.end,
        ),
        this.fixesForMove(cx, moveInfo),
      );
    }
    // A closure moving out what it captures holds it, and can run only once.
    if (
      rootId !== undefined &&
      cx.instance.captures !== undefined &&
      cx.instance.captures.has(rootId)
    )
      this.movedOut.add(rootId);
    // Only a move recorded here empties a place: codegen copies what is read out of any other.
    if (!copies) this.consumed.add(e.id);
    const parts = consume!.replaceAll(PLACE, this.text(cx, e)).split(ARG);
    const note = consumer(this.hinted(cx, type, parts[0]!), parts.slice(1));
    if (cx.tables.session.borrows !== undefined)
      cx.tables.session.borrows.push({
        kind: "move",
        start: e.start,
        end: e.end,
        text: moveNote(note, e.start, e.end).message,
      });
    this.moveStarts.add(e.start);
    if (this.state !== null)
      this.state.moves.set(place, {
        start: e.start,
        end: e.end,
        note,
        passes: copyPasses(this.passes),
        fix: moveInfo,
      });
  }

  // Whether `type` can be cloned with `.clone()`.
  cloneable(cx: Ref<MoveCx<T, B, I>>, type: Type): boolean {
    const counted = cx.tables.typing.holdsPart(
      type,
      (u) => {
        const r = this.record(cx, u);
        return (
          (r?.kind === "block" &&
            (r.which === "Semaphore" || r.which === "Permit")) ||
          r?.kind === "future" ||
          r?.kind === "generator"
        );
      },
      true,
    );
    return !cx.tables.typing.holdsHandle(type, true) && !counted;
  }

  // Provenance recorded when an expression is moved, used to build borrow-first fixes.
  moveFixFor(cx: Ref<MoveCx<T, B, I>>, e: Ref<Named>, type: Type): MoveFix {
    const isShorthand = e.kind === "shorthand";
    const needsParens =
      !isShorthand &&
      (e.kind === "binary" ||
        e.kind === "conditional" ||
        e.kind === "as" ||
        e.kind === "satisfies" ||
        e.kind === "unary" ||
        e.kind === "assign" ||
        e.kind === "pipe" ||
        e.kind === "assertion" ||
        e.kind === "unsafe" ||
        e.kind === "comptime" ||
        e.kind === "yield" ||
        e.kind === "sequence" ||
        e.kind === "arrow" ||
        e.kind === "function" ||
        (e.kind === "new" && e.args === undefined));
    const call: MoveCall | undefined =
      this.callArg !== undefined && this.callArg!.argId === e.id
        ? { target: this.callArg!.target, param: this.callArg!.param }
        : undefined;
    let out: MoveFix = {
      start: e.start,
      end: e.end,
      name: this.text(cx, e),
      cloneable: this.cloneable(cx, type),
    };
    if (isShorthand) out.shorthand = true;
    if (needsParens) out.needsParens = true;
    if (call !== undefined) out.call = call;
    return out;
  }

  // Builds candidate fixes for a move/borrow error, preferring Ref/Mut borrows on user-defined
  // callees before falling back to `.clone()`.
  fixesForMove(cx: Ref<MoveCx<T, B, I>>, info: Ref<MoveFix>): Fix[] {
    let out: Fix[] = [];
    if (info.call !== undefined) {
      const body = bodyOf(
        cx.tables.arenas,
        cx.tables.arenas.instanceOf(info.call!.target),
      );
      const userOwned =
        body.start < STD_BASE &&
        body.foreign !== true &&
        body.rust === undefined &&
        body.js === undefined &&
        body.self?.constructor !== true &&
        body.generator !== true &&
        body.signature !== true &&
        body.async !== true &&
        !cx.tables.generated.has(body);
      if (userOwned) {
        let hasThis = false;
        if (body.params.length > 0) {
          const firstPat: Ref<Pattern> = body.params[0]!.pattern;
          if (firstPat.kind === "ident" && firstPat.name === "this")
            hasThis = true;
        }
        const idx = info.call!.param + (hasThis ? 1 : 0);
        if (idx < body.params.length) {
          const p: Ref<Param> = body.params[idx]!;
          if (
            !p.rest &&
            !p.optional &&
            p.default === undefined &&
            p.type !== undefined
          ) {
            const pt: Ref<TypeNode> = p.type!;
            const alreadyRef =
              pt.kind === "ref" && (pt.name === "Ref" || pt.name === "Mut");
            if (!alreadyRef && pt.start < STD_BASE) {
              const pName =
                p.pattern.kind === "ident" ? p.pattern.name : "parameter";
              out.push({
                kind: "borrow",
                message: `borrow parameter '${pName}' as 'Ref<...>'`,
                edits: [
                  { start: pt.start, end: pt.start, text: "Ref<" },
                  { start: pt.end, end: pt.end, text: ">" },
                ],
              });
              out.push({
                kind: "mut",
                message: `borrow parameter '${pName}' mutably as 'Mut<...>'`,
                edits: [
                  { start: pt.start, end: pt.start, text: "Mut<" },
                  { start: pt.end, end: pt.end, text: ">" },
                ],
              });
            }
          }
        }
      }
    }
    if (info.cloneable && info.start < STD_BASE) {
      if (info.shorthand === true) {
        out.push({
          kind: "clone",
          message: `clone '${info.name}' in shorthand property`,
          edits: [
            {
              start: info.start,
              end: info.end,
              text: `${info.name}: ${info.name}.clone()`,
            },
          ],
        });
      } else if (info.needsParens === true) {
        out.push({
          kind: "clone",
          message: `clone '${info.name}' before moving it`,
          edits: [
            { start: info.start, end: info.start, text: "(" },
            { start: info.end, end: info.end, text: ").clone()" },
          ],
        });
      } else {
        out.push({
          kind: "clone",
          message: `clone '${info.name}' before moving it`,
          edits: [{ start: info.end, end: info.end, text: ".clone()" }],
        });
      }
    }
    return out;
  }

  // A message without its advice to clone, for a value holding a JoinHandle, which can't be.
  // The catalog's key `key`, or its `Bare` form, without the advice to clone, when cloning `type`
  // wouldn't hand over a copy.
  hinted(cx: Ref<MoveCx<T, B, I>>, type: Type, key: string): string {
    // A Promise isn't cloned either: its future runs once.
    const counted = cx.tables.typing.holdsPart(
      type,
      (u) => {
        const r = this.record(cx, u);
        return (
          (r?.kind === "block" &&
            (r.which === "Semaphore" || r.which === "Permit")) ||
          r?.kind === "future"
        );
      },
      true,
    );
    return (cx.tables.typing.holdsHandle(type, true) || counted) &&
      ENGLISH[`${key}Bare`] !== undefined
      ? `${key}Bare`
      : key;
  }

  // A `.clone()` of a whole variable, or the loop head `inLoop` says it is, recorded for `fishc
  // lint`; gives the variable's place, for the shadow of the move that could have been made.
  cloneSite(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    inLoop: boolean,
  ): string | undefined {
    if (cx.tables.session.ownership === undefined || e.start >= STD_BASE)
      return undefined;
    if (
      e.kind !== "call" ||
      e.args.length > 0 ||
      e.optional ||
      e.callee.kind !== "member" ||
      e.callee.name !== "clone" ||
      e.callee.optional
    )
      return undefined;
    const object: Ref<Expr> = e.callee.object;
    if (object.kind !== "ident") return undefined;
    const id = cx.instance.locals.get(object);
    if (id === undefined) return undefined;
    const type = cx.tables.arenas.localOf(id).type;
    const whole = String(cx.tables.arenas.localOf(id).id);
    if (
      this.isRef(cx, type) ||
      cx.tables.typing.optionRef(type) !== undefined ||
      cx.tables.arenas.localOf(id).using === true
    )
      return undefined;
    // A closure moving out what it captures could run only once.
    if (cx.instance.captures !== undefined && cx.instance.captures.has(id))
      return undefined;
    const place = this.key(cx, object);
    if (place !== whole) return undefined;
    const site = { end: e.end, cut: object.end, name: object.name };
    if (cx.tables.session.ownership === undefined) return undefined;
    if (inLoop) cx.tables.session.ownership.loops.set(e.start, site);
    else cx.tables.session.ownership.clones.set(e.start, site);
    return place;
  }

  // Each clone whose shadow `place` overlaps, or with `inside`, lies strictly inside, is needed:
  // its variable is used after the move that would have replaced it.
  clonesNeeded(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    place: string,
    inside: boolean,
  ): void {
    if (this.state === null || cx.tables.session.ownership === undefined)
      return;
    for (const moved of this.state.moves.keys()) {
      if (!moved.startsWith(SHADOW)) continue;
      const split = moved.indexOf(SHADOW, 1);
      const shadowed = moved.slice(split + 1);
      if (
        inside ? !place.startsWith(`${shadowed}.`) : !overlaps(shadowed, place)
      )
        continue;
      cx.tables.session.ownership.needed.add(
        (parseInt(moved.slice(1, split)) ?? 0) as usize,
      );
    }
  }

  // A place can't be used once it, something it is inside, or something inside it moved.
  /** @throws {CompileError} */
  usable(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    use: Ref<Spot>,
    place: string,
  ): void {
    this.clonesNeeded(cx, place, false);
    if (this.state === null) return;
    // The first move of this place or a part of it, found before its message is built.
    let found: { moved: string; move: Move } | undefined = undefined;
    for (const [moved, move] of this.state.moves) {
      if (moved.startsWith(SHADOW) || !overlaps(moved, place)) continue;
      found = { moved, move: copyMove(move) };
      break;
    }
    if (found === undefined) return;
    const { moved, move } = found;
    const note = moveNote(move.note, move.start, move.end);
    if (move.unassigned === true) {
      const root = this.pathOf(cx, moved);
      let out = catalogued(
        "E0205",
        "moves.usedBeforeAssigned",
        [root],
        use.start,
        use.end,
      );
      out.notes.push(note);
      throw out;
    }
    const key =
      moved === place
        ? "moves.usedAfterMove"
        : place.startsWith(`${moved}.`)
          ? "moves.usedAfterPartMove"
          : "moves.wholeAfterPartMove";
    let earlier = "";
    for (const [loop, pass] of this.passes)
      if ((move.passes.get(loop) ?? pass) < pass) earlier = "Earlier";
    const fixes: Fix[] =
      move.fix !== undefined ? this.fixesForMove(cx, move.fix!) : [];
    let out = catalogued(
      "E0201",
      move.late !== undefined ? "moves.usedAfterLate" : key + earlier,
      moved === place && move.late === undefined
        ? [use.shown]
        : [use.shown, this.pathOf(cx, moved)],
      use.start,
      use.end,
    );
    out.notes.push(note);
    if (move.late !== undefined) out.notes.push(lateNote(move.late!));
    throw withFixes(out, fixes);
  }

  // A place can't be accessed in a way a live loan of it, of something inside it or of
  // something it is inside forbids: a mutable loan forbids everything, a shared one changes,
  // moves and mutable loans.
  // Holders as a message names them, each once.
  named(cx: Ref<MoveCx<T, B, I>>, holders: Ref<LocalId[]>): string[] {
    let out: string[] = [];
    for (const id of holders) {
      const name = cx.tables.arenas.localOf(id).name;
      const shown =
        name === "for...of"
          ? "a 'for...of' loop"
          : name === UNNAMED || name.startsWith(PART)
            ? UNNAMED
            : `'${name}'`;
      if (!out.includes(shown)) out.push(shown);
    }
    return out;
  }

  // Checks that a generator frees nothing a `yield` gave a reference into, by changing it or by
  // lending it to what may.
  /** @throws {CompileError} */
  private givenOut(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    place: string,
    use: Ref<Spot>,
    access: Access,
  ): void {
    if (this.state === null || cx.f.generator !== true || this.gathering)
      return;
    if (access === "read" || access === "lend") return;
    let found: Loan | undefined = undefined;
    for (const loan of this.state.loans.values()) {
      if (loan.yielded !== true || !overlaps(loan.place, place)) continue;
      found = copyLoan(loan);
      break;
    }
    if (found === undefined || this.changedInPlace(cx, place)) return;
    throw this.stillGivenOut(cx, found, use);
  }

  private stillGivenOut(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    loan: Ref<Loan>,
    use: Ref<Spot>,
  ): CompileError {
    const lent = this.pathOf(cx, loan.place);
    let out = catalogued(
      "E0203",
      "moves.changesYielded",
      [use.shown, lent],
      use.start,
      use.end,
    );
    out.notes.push(noted("moves.yieldedHere", [lent], loan.start, loan.end));
    return out;
  }

  // Checks that a generator isn't resumed, or lent or handed to what may resume it, while a mutable
  // reference it gave out may still be used: it may give out the same one again.
  /** @throws {CompileError} */
  private resuming(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    place: string,
    use: Ref<Spot>,
    access: Access,
    at: usize,
  ): void {
    if (!this.givesMut || this.state === null) return;
    if (access === "read" || access === "lend") return;
    let found: Loan | undefined = undefined;
    for (const loan of this.state.loans.values()) {
      if (!loan.place.startsWith(RESUMED)) continue;
      if (!overlaps(loan.place.slice(RESUMED.length as i64), place)) continue;
      // The caller may keep what a `yield` gave out for as long as it likes.
      if (loan.yielded !== true && !this.live(cx, loan, at)) continue;
      found = copyLoan(loan);
      break;
    }
    if (found === undefined) return;
    if (found.yielded === true)
      throw catalogued(
        "E0203",
        "moves.yieldedFromMut",
        [],
        found.start,
        found.end,
      );
    let holders: LocalId[] = [];
    for (const h of found.holders)
      if ((this.last.get(h) ?? -1) > (at as f64) || this.disposers.has(h))
        holders.push(h);
    const names =
      holders.length > 0
        ? this.named(cx, holders).join(" and ")
        : (found.call ?? UNNAMED);
    const loops = place.startsWith("loop");
    let out = catalogued(
      "E0203",
      loops ? "moves.loopResumes" : "moves.resumes",
      [use.shown, names],
      use.start,
      use.end,
    );
    if (!loops)
      out.notes.push(
        noted("moves.resumedGave", [use.shown], found.start, found.end),
      );
    throw out;
  }

  // Notes that `holder` has what a generator just gave out, when that may be a mutable reference,
  // until the generator, at `place`, is resumed.
  private gaveOut(
    this: Mut<this>,
    holder: LocalId,
    place: string,
    at: Ref<Span>,
    key: f64,
  ): void {
    if (this.state === null) return;
    this.givesMut = true;
    let holders = new Set<LocalId>([holder]);
    const had = this.state.loans.get(key);
    if (had !== undefined) for (const h of had.holders) holders.add(h);
    this.state.loans.set(key, {
      place: `${RESUMED}${place}`,
      mutable: false,
      start: at.start,
      end: at.end,
      holders,
    });
  }

  // A pass of a loop over a generator giving mutable references resumes it, which nothing the
  // passes before kept may outlast.
  /** @throws {CompileError} */
  private nextPass(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
  ): void {
    const each = cx.instance.locals.getById(s.left.id)!;
    if (
      !cx.tables.typing.holdsMut(cx.tables.arenas.localOf(each).type) ||
      this.array(cx, s.right) ||
      this.mapped(cx, s.right)
    )
      return;
    const place = `loop${s.id}`;
    const at = this.spot(cx, s.right);
    this.resuming(cx, place, at, "change", s.right.start);
    this.gaveOut(
      each,
      place,
      { start: s.right.start, end: s.right.end },
      -(s.id as f64) - 0.5,
    );
  }

  // Whether changing a place leaves whatever refers into it where it is: it holds nothing on the
  // heap, and no union, whose members share one slot.
  private changedInPlace(cx: Ref<MoveCx<T, B, I>>, place: string): boolean {
    const type = this.typeAt(cx, place);
    if (type === undefined) return false;
    for (const u of cx.tables.typing.partsOf(type)) {
      if (typeof u === "string") {
        if (u === "string" || u === "bigint") return false;
        continue;
      }
      const kind = cx.tables.typing.kindOf(u);
      if (kind !== "object" && kind !== "class" && kind !== "literal")
        return false;
    }
    return true;
  }

  /** @throws {CompileError} */
  free(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    place: string,
    use: Ref<Spot>,
    access: Access,
    at: usize = use.start,
  ): void {
    this.givenOut(cx, place, use, access);
    this.resuming(cx, place, use, access, at);
    if (this.state === null) return;
    // The first loan forbidding this access, found before its message is built.
    let found: Loan | undefined = undefined;
    for (const loan of this.state.loans.values()) {
      if (!overlaps(loan.place, place) || !this.live(cx, loan, at)) continue;
      if (!loan.mutable && (access === "read" || access === "lend")) continue;
      if (this.heldWhole(cx, loan, place, access, at)) continue;
      if (this.usedThrough(cx, loan, use, at)) continue;
      found = copyLoan(loan);
      break;
    }
    if (found === undefined) return;
    const loan = found;
    const lent = this.pathOf(cx, loan.place);
    const verb =
      access === "read"
        ? "use"
        : access === "lend mutably"
          ? "mutably lend"
          : access;
    let holders: LocalId[] = [];
    for (const h of loan.holders)
      if ((this.last.get(h) ?? -1) > (at as f64)) holders.push(h);
    // With no holder used by name after this, one read as it is dropped keeps the loan live.
    const dropped = holders.length === 0;
    if (dropped)
      for (const h of loan.holders)
        if (this.disposers.has(h) && this.undropped(cx, h)) holders.push(h);
    const names = this.named(cx, holders);
    const building =
      loan.call === NEW_OBJECT
        ? NEW_OBJECT
        : loan.call === NEW_ARRAY
          ? NEW_ARRAY
          : undefined;
    const mutably = loan.mutable ? "Mutably" : "";
    const holder =
      loan.loop === true
        ? loan.mutable
          ? "moves.conflictLoopChanging"
          : "moves.conflictLoopReading"
        : loan.guard === true
          ? "moves.conflictGuard"
          : loan.call === COMPARING
            ? "moves.conflictComparison"
            : loan.call === SWITCHING
              ? "moves.conflictSwitch"
              : building !== undefined
                ? `moves.conflict${building === NEW_OBJECT ? "NewObject" : "NewArray"}${mutably}`
                : loan.call !== undefined
                  ? loan.call!.startsWith(INDEXING) && access !== "move"
                    ? "moves.conflictIndex"
                    : `moves.conflictCall${mutably}`
                  : `moves.conflictHolder${names.length > 1 ? "s" : ""}${mutably}`;
    const until =
      loan.loop === true
        ? "Loop"
        : loan.guard === true
          ? "Guard"
          : loan.call === COMPARING
            ? "Comparison"
            : loan.call === SWITCHING
              ? "Switch"
              : building !== undefined
                ? "Built"
                : loan.call !== undefined
                  ? "Call"
                  : "LastUse";
    let again = false;
    for (const p of this.passes.values()) if (p > 0) again = true;
    const earlier = loan.start >= use.start && again ? "Earlier" : "";
    let out = catalogued(
      "E0203",
      holder,
      [
        verb,
        use.shown,
        lent,
        loan.call !== undefined ? loan.call! : names.join(" and "),
      ],
      use.start,
      use.end,
    );
    out.notes.push(
      noted(
        `moves.lent${mutably}${earlier}Until${until}`,
        [lent],
        loan.start,
        loan.end,
      ),
    );
    if (loan.call?.startsWith(ASSIGNING) === true)
      out.notes.push(noted("moves.valueFirst", [], use.start, use.end));
    // The holder whose later use keeps the loan live, at the last character of that use.
    if (until === "LastUse" && dropped)
      for (const h of holders) {
        const born = this.born.get(h) ?? loan.start;
        if (this.forTemporary(cx, h)) {
          out.notes.push(
            noted(
              this.disposes(cx, h)
                ? "moves.temporaryDisposerReads"
                : "moves.temporaryFinallyReads",
              [lent],
              born,
              born,
            ),
          );
          continue;
        }
        out.notes.push(
          noted(
            this.awaitUsing.has(h)
              ? "moves.awaitedDisposerReads"
              : this.disposes(cx, h)
                ? "moves.disposerReads"
                : "moves.finallyReads",
            [cx.tables.arenas.localOf(h).name, lent],
            born,
            born,
          ),
        );
      }
    if (until === "LastUse") {
      let keeper: { id: LocalId; at: f64 } | undefined = undefined;
      for (const h of holders) {
        const p = this.last.get(h) ?? -1;
        if (p !== FOREVER && p >= 1 && (keeper === undefined || p > keeper.at))
          keeper = { id: h, at: p };
      }
      if (keeper !== undefined) {
        const end = keeper.at as usize;
        const name = cx.tables.arenas.localOf(keeper.id).name;
        if (!name.startsWith(PART)) {
          out.notes.push(
            name.startsWith("lent ")
              ? noted("moves.readBeforePause", [lent], end - 1, end)
              : noted("moves.stillUsedHere", [name, lent], end - 1, end),
          );
          if (!name.startsWith("lent ")) {
            const keeperType = cx.tables.arenas.localOf(keeper.id).type;
            if (this.isRef(cx, keeperType)) {
              const target = cx.tables.typing.rec(keeperType).to;
              if (
                cx.tables.typing.isCopy(target) &&
                !cx.tables.typing.holdsMut(target)
              )
                out.notes.push(
                  noted(
                    "moves.copyReferenceHint",
                    [name, cx.tables.typing.show(target)],
                    loan.start,
                    loan.end,
                  ),
                );
            }
          }
        }
      }
    }
    // A loan made on an earlier pass names the innermost loop that brought it round again.
    if (earlier !== "") {
      let around: { start: usize; end: usize; shown: string } | undefined =
        undefined;
      for (const [id, p] of this.passes) {
        const head = this.loopHeads.get(id);
        if (
          p === 0 ||
          head === undefined ||
          head.start > loan.start ||
          head.end < loan.end ||
          head.start > use.start
        )
          continue;
        if (around === undefined || head.start > around.start)
          around = { start: head.start, end: head.end, shown: head.shown };
      }
      if (around !== undefined) {
        const keyword: usize =
          around.shown === "do...while" ? 2 : around.shown === "while" ? 5 : 3;
        out.notes.push(
          noted(
            "moves.lentIntoNextIteration",
            [around.shown, lent],
            around.start,
            around.start + keyword,
          ),
        );
      }
    }
    throw out;
  }

  // A loan's key for the `i`th place a value lends, apart from the others it lends at the same
  // spot, as a closure's variables are when its environment is made from a call's or a name's.
  // Other loans are keyed by whole numbers, or a temporary's by a half, so these keys and a
  // call's captures and an assignment's hold below take other fractions of an offset, which
  // never equal those.
  // Where a place is used and how the source names it there.
  spot(cx: Ref<MoveCx<T, B, I>>, e: Ref<Named>): Spot {
    return {
      start: e.start,
      end: e.end,
      shown: this.text(cx, e),
      node: e.id,
    };
  }

  // Lends a place, which must be free to lend so, to a reference variable or for a call.
  // A loan is keyed by where it starts, or by `key` for one no source offset may share.
  /** @throws {CompileError} */
  lend(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    place: string,
    mutable: boolean,
    use: Ref<Spot>,
    holder?: LocalId,
    call?: string,
    callAt?: usize,
    at: usize = use.start,
    key: f64 = use.start as f64,
  ): void {
    this.free(cx, place, use, mutable ? "lend mutably" : "lend", at);
    if (this.state === null) return;
    if (mutable && cx.instance.captures !== undefined) this.lentOn.add(place);
    let holders = new Set<LocalId>();
    if (holder !== undefined) holders.add(holder);
    // A call's receiver and the variable given its result hold one loan between them.
    const had = this.state.loans.get(key);
    if (had !== undefined && had.place === place)
      for (const h of had.holders) holders.add(h);
    let logged: LocalId[] = [];
    if (cx.tables.session.borrows !== undefined)
      for (const h of holders) logged.push(h);
    this.state.loans.set(key, {
      place,
      mutable,
      start: use.start,
      end: use.end,
      holders,
      call,
      callAt,
    });
    if (cx.tables.session.borrows !== undefined)
      this.logLoan(cx, place, mutable, use, logged, call);
  }

  // Adds to the session's log, when it keeps one. Nothing the check does reads it back.
  log(cx: Mut<MoveCx<T, B, I>>, event: BorrowEvent): void {
    if (cx.tables.session.borrows !== undefined && !this.gathering)
      cx.tables.session.borrows.push(event);
  }

  // Logs a loan: the place, whom it is lent to, and where the last of the variables holding it
  // is last used.
  logLoan(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    place: string,
    mutable: boolean,
    use: Ref<Spot>,
    holders: Ref<LocalId[]>,
    call: string | undefined,
  ): void {
    let last: f64 = -1;
    for (const h of holders) {
      // A variable given a new value gathers what it will hold under a stand-in nothing uses.
      const id = cx.tables.arenas.localOf(h).id;
      const holder =
        id >= SYNTHETIC * 2 && id < SYNTHETIC * 3
          ? (this.byId.get(id - SYNTHETIC * 2) ?? h)
          : h;
      last = Math.max(last, this.last.get(holder) ?? -1);
    }
    const to =
      holders.length > 0
        ? ` to ${this.named(cx, holders).join(" and ")}`
        : call === undefined
          ? ""
          : call === NEW_OBJECT || call === NEW_ARRAY
            ? ` to ${call} while it is built`
            : call === COMPARING
              ? " for a comparison"
              : call === SWITCHING
                ? " for a 'switch'"
                : ` to ${call} for this call`;
    let event: BorrowEvent = {
      kind: "lend",
      start: use.start,
      end: use.end,
      text: `'${this.pathOf(cx, place)}' is lent${mutable ? " mutably" : ""}${to}`,
    };
    // What `this` keeps is held past the body, which reads as its end.
    if (last > (use.start as f64))
      event.until = last === FOREVER ? cx.f.end : (last as usize);
    this.log(cx, event);
  }

  // A reference variable given a value holds what it borrows: a place lent to it, or what
  // the reference it copies, or the reference it borrows through, holds.
  /** @throws {CompileError} */
  hold(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    holder: LocalId,
    given: Ref<Expr>,
  ): void {
    if (this.state === null) return;
    const heldAs = this.coercionOf(cx, given);
    if (cx.f.async === true || cx.f.generator === true) {
      const handed = this.places(cx).handedOver(given).id;
      this.lentNow(holder, [given.id, handed]);
      if (
        (holder === this.pausing || this.generatorLoops.has(holder)) &&
        this.metAsOther(cx, given, heldAs)
      )
        this.meetsOther.add(handed);
    }
    this.holdFrom(cx, holder, given, given, heldAs);
    // Noted already where what is under its wrappers is itself such a copy.
    if (this.copyOf !== given.id && this.copiesRead(cx, given, heldAs))
      this.keptCopy(cx, holder, given, given);
  }

  // Whether `given`, or a value its wrappers give, is lent as something its own type isn't.
  private metAsOther(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    given: Ref<Expr>,
    as: Type | undefined,
  ): boolean {
    const inner = wrapped(given);
    if (
      inner.id !== given.id &&
      this.metAsOther(cx, inner, this.coercions.get(inner.id) ?? as)
    )
      return true;
    const type = cx.instance.types.get(given);
    if (as === undefined || type === undefined) return false;
    const to = cx.tables.typing.optionRef(as) ?? as;
    if (!this.isRef(cx, to)) return false;
    const from = cx.tables.typing.optionRef(type) ?? type;
    return (
      cx.tables.typing.lower(this.deref(cx, from)) !==
      cx.tables.typing.lower(this.deref(cx, to))
    );
  }

  // Notes that a pause runs while `holder` still has what it was lent.
  private lasts(this: Mut<this>, holder: LocalId): void {
    const lent = this.lentTo.get(holder);
    if (lent === undefined) return;
    for (const id of lent) {
      this.lasting.add(id);
      if (this.meetsOther.has(id)) this.lentAcross.add(id);
    }
  }

  private lentNow(this: Mut<this>, holder: LocalId, ids: Ref<usize[]>): void {
    let lent = new Set<usize>([...ids]);
    const had = this.lentTo.get(holder);
    if (had !== undefined) for (const id of had) lent.add(id);
    this.lentTo.set(holder, lent);
  }

  // Whether `given`, lent as `as`, is a copy converted to it, as far as its own type says: the
  // reference it is, whatever gives it, points at another type, or wrappers read it out of one as
  // another value. What `holdFrom` finds under the wrappers doesn't say so. A wrapper around a value
  // converted where it stands has the converted type, so each value under one is asked too.
  private copiesRead(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    given: Ref<Expr>,
    as: Type | undefined,
  ): boolean {
    const inner = wrapped(given);
    if (
      inner.id !== given.id &&
      this.copiesRead(cx, inner, this.coercions.get(inner.id))
    )
      return true;
    const type = cx.instance.types.get(given);
    if (as === undefined || type === undefined) return false;
    const option = cx.tables.typing.optionRef(as);
    const to = option ?? as;
    if (!this.isRef(cx, to)) return false;
    const met = to as RefType;
    const refers = this.isRef(cx, type);
    if (
      refers &&
      (this.inPlace(cx, given, met) || this.sameReferent(cx, given, met))
    )
      return false;
    // Read out through a reference to it, an Option of a reference is that reference all the same.
    const maybe = cx.tables.typing.optionRef(
      refers ? this.deref(cx, type) : type,
    );
    if (maybe !== undefined && option !== undefined) {
      const held = cx.tables.typing.lower(cx.tables.typing.rec(maybe).to);
      const want = cx.tables.typing.lower(cx.tables.typing.rec(met).to);
      return held !== want && !membersOf(cx.tables.typing, held).includes(want);
    }
    if (refers) return true;
    // An Option of a reference, lent whole, is where it is stored or in a slot of its own.
    if (maybe !== undefined) return !this.readsPlace(cx, this.unwrapped(given));
    let at: Ref<Expr> = given;
    let checked = false;
    while (
      !this.isRef(cx, cx.instance.types.get(at) ?? "void") &&
      wrapped(at).id !== at.id
    ) {
      if (at.kind === "nonNull") checked = true;
      at = wrapped(at);
    }
    if (!this.isRef(cx, cx.instance.types.get(at) ?? "void")) return false;
    const changed =
      at.id !== given.id && this.places(cx).readThrough(given) === undefined;
    if (checked && this.readsPlace(cx, at)) return false;
    return changed || !this.inPlace(cx, at, met);
  }

  // `e` with every wrapper taken off.
  private unwrapped<L extends Lifetime>(e: Ref<Expr, L>): Ref<Expr, L> {
    const inner = wrapped(e);
    return inner.id === e.id ? e : this.unwrapped(inner);
  }

  // Whether `e` reads a variable, a field or an element, rather than what a call or a choice gives.
  private readsPlace(cx: Ref<MoveCx<T, B, I>>, e: Ref<Expr>): boolean {
    return (
      e.kind === "ident" ||
      e.kind === "this" ||
      (e.kind === "member" && !e.optional && !cx.instance.calls.has(e)) ||
      (e.kind === "index" && !e.optional)
    );
  }

  // `hold` of a value taken out of its wrappers, given as `outer` and met as `heldAs`.
  /** @throws {CompileError} */
  holdFrom(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    holder: LocalId,
    outer: Ref<Expr>,
    e: Ref<Expr>,
    heldAs: Type | undefined,
  ): void {
    // An `as` that checks a refinement gives a value of its own, unless what it checks is a place.
    const checked =
      cx.instance.refinedAs?.has(e) === true && this.key(cx, e) === undefined;
    const inner = unwrapTransparent(e);
    if (!checked && inner !== undefined && this.unwraps(cx, e)) {
      this.holdFrom(cx, holder, outer, inner, heldAs);
      return;
    }
    // An assignment's value is the reference it stored, or the owned place it stored into,
    // which holds what the stored value does.
    if (e.kind === "assign" && e.op === "=") {
      const t = cx.instance.types.get(e.target);
      if (!this.repointed(cx, e.target))
        this.holdFrom(cx, holder, outer, e.target, heldAs);
      if (cx.tables.typing.holdsRef(t ?? "void"))
        this.hold(cx, holder, e.value);
      return;
    }
    if (e.kind === "conditional" && this.choiceLent(cx, e, heldAs)) {
      if (cx.instance.types.has(e.then)) this.hold(cx, holder, e.then);
      if (cx.instance.types.has(e.else)) this.hold(cx, holder, e.else);
      const mutable = this.refMutability(cx, heldAs);
      this.lendGiven(cx, holder, e, mutable);
      return;
    }
    if (e.kind === "binary" && this.choosing(cx, e)) {
      this.hold(cx, holder, e.left);
      this.hold(cx, holder, e.right);
      const mutable = this.refMutability(cx, heldAs);
      this.lendGiven(cx, holder, e, mutable);
      return;
    }
    // An older temporary outlives a newer one, which holds what it does.
    const made = this.forTemporary(cx, holder);
    if (made && this.lentTemporary(cx, outer)) {
      this.holdArray(cx, holder, outer, true);
      return;
    }
    if (this.lentTemporary(cx, outer))
      throw this.outlived(cx, e, cx.tables.arenas.localOf(holder).name);
    // What `pop` takes out of an array of references borrows what the array did, not the array.
    const popped: Ref<Expr> = readFrom(e);
    if (
      popped.kind === "call" &&
      popped.callee.kind === "member" &&
      this.pops(cx, popped)
    ) {
      this.holdGiven(cx, holder, popped);
      return;
    }
    // A call's returned reference holds what its sources do: a receiver where it lives.
    const instance = cx.instance;
    const from = instance.borrowsFrom.get(e);
    if (from !== undefined) {
      const result = heldAs ?? cx.instance.types.get(e)!;
      // A future holding a mutable reference, or a Dyn's async method declaring `Mut<this>`,
      // lends what it borrows mutably until it is done.
      const mutable = this.isRef(cx, result)
        ? cx.tables.typing.rec(result).mutable
        : cx.tables.typing.holdsMut(result) ||
          cx.tables.dynCalls.get(e)?.mutable === true;
      this.indirectHold++;
      try {
        for (const s of from) {
          const sHanded = this.places(cx).handedOver(s).id;
          this.lentNow(holder, [s.id, sHanded]);
          // What a generator yields borrows what the generator does, not the generator.
          if (
            e.kind === "call" &&
            e.callee.kind === "member" &&
            this.generator(cx, s)
          ) {
            this.inherit(cx, holder, s);
            const at = this.key(cx, s);
            if (at !== undefined && cx.tables.typing.holdsMut(result))
              this.gaveOut(
                holder,
                at,
                { start: e.start, end: e.end },
                -(s.id as f64) - 0.5,
              );
            continue;
          }
          if (this.sourceTemporary(cx, e, s)) {
            if (!made)
              throw this.outlived(cx, s, cx.tables.arenas.localOf(holder).name);
            this.holdArray(cx, holder, s, true);
            continue;
          }
          const met = this.coercionOf(cx, s);
          const t = this.metAs(cx, cx.instance.types.get(s)!, met);
          // A mutable reference the call is given is lent as a place is: shared when the call only
          // reads through it, so it can still be read while the result lives.
          if (this.key(cx, s) !== undefined && this.mutableRef(cx, s)) {
            const shared = this.isRef(cx, result) && this.takenShared(cx, e, s);
            const place = this.key(cx, s)!;
            const at = this.spot(cx, s);
            this.lend(cx, place, mutable && !shared, at, holder);
            this.inherit(cx, holder, s);
          } else if (
            cx.tables.typing.holdsRef(t) &&
            (this.isRef(cx, t) || this.key(cx, s) === undefined)
          ) {
            this.hold(cx, holder, s);
            const shared = this.isRef(cx, result) && this.takenShared(cx, e, s);
            if (!this.isRef(cx, t))
              this.lendGiven(cx, holder, s, mutable && !shared);
          } else if (this.key(cx, s) !== undefined) {
            const place = this.key(cx, s)!;
            const at = this.spot(cx, s);
            const shared = this.isRef(cx, result) && this.takenShared(cx, e, s);
            this.lend(cx, place, mutable && !shared, at, holder);
            this.inherit(cx, holder, s);
            if (this.throughUnion(cx, s))
              this.keptCopy(cx, holder, s, met !== undefined ? s : undefined);
          } else if (
            // A receiver read through a reference a call gives lives where that reference points,
            // so the holder holds what that call's result does.
            this.throughUnion(cx, s) ||
            !this.heldThrough(cx, holder, s, s)
          )
            this.temporary(cx, holder, s);
        }
      } finally {
        this.indirectHold--;
      }
      return;
    }
    const type = cx.instance.types.get(e)!;
    const to = this.metAs(cx, type, heldAs);
    // A closure holds what it captures.
    if (
      e.kind === "arrow" ||
      (cx.instance.envs !== undefined && cx.instance.envs.has(e))
    ) {
      const parts = this.captured(cx, e);
      for (let i: usize = 0; i < parts.length; i++) {
        const c: Ref<Capture> = parts[i]!;
        // A copy of a mutable reference lends it again.
        if (!c.held || this.reborrows(cx, c.from!))
          this.lend(
            cx,
            c.place,
            c.mutable || c.held,
            c.at,
            holder,
            undefined,
            undefined,
            c.at.start,
            partKey(c.at.start, i),
          );
        if (
          c.from !== undefined &&
          cx.tables.typing.holdsRef(cx.tables.arenas.localOf(c.from).type)
        )
          this.inheritFrom(cx, holder, c.from);
      }
      return;
    }
    if (!this.isRef(cx, to)) {
      // A value holding references holds what its parts do, or what the value it copies does.
      if (!cx.tables.typing.holdsRef(to)) return;
      if (e.kind === "object") {
        for (const p of e.props) {
          if (p.kind === "property") this.hold(cx, holder, p.value);
          else if (
            p.kind === "shorthand" &&
            this.localAt(cx, p) !== undefined
          ) {
            const localId = this.localAt(cx, p)!;
            const type = cx.tables.arenas.localOf(localId).type;
            const place = String(cx.tables.arenas.localOf(localId).id);
            // A shorthand lent to a reference field lends its variable; a mutable reference copied
            // lends itself mutably, as `{ m: m }` does, so only one of them is used at a time.
            // Meeting a union, the literal's own type is the member it went into.
            const shape = this.isUnion(cx, to) ? cx.instance.types.get(e)! : to;
            const field =
              typeof shape !== "string"
                ? cx.tables.typing.field(shape, p.name)
                : undefined;
            const at = this.spot(cx, p);
            if (
              field !== undefined &&
              this.isRef(cx, field.type) &&
              !this.isRef(cx, type)
            ) {
              if (this.optionWhole(cx, type, field.type))
                this.wholeLoans.add(at.start);
              this.lend(cx, place, false, at, holder);
              if (cx.tables.typing.holdsRef(type))
                this.inheritFrom(cx, holder, localId);
            } else if (cx.tables.typing.holdsRef(type)) {
              const met = this.metField(cx, e, p.name);
              const shared = this.refMutability(cx, met) === false;
              if (this.isRef(cx, type) && cx.tables.typing.rec(type).mutable)
                this.lend(cx, place, !shared, at, holder);
              this.inheritFrom(cx, holder, localId);
            }
          }
        }
      } else if (e.kind === "array") {
        for (const x of e.elements) {
          if (x === undefined) continue;
          // An array spread in brings what it held, not itself.
          if (x.kind !== "spread") this.hold(cx, holder, x);
          else if (
            !cx.tables.typing.holdsRef(cx.instance.types.get(x.value) ?? "void")
          )
            continue;
          else this.holdArray(cx, holder, x.value);
        }
      } else {
        this.lendTo(cx, holder, outer);
        // A holder copied out through a reference leaves its `Mut` in the one referred to.
        const place = this.key(cx, e);
        if (
          place !== undefined &&
          this.isRef(cx, type) &&
          cx.tables.typing.holdsMut(to)
        ) {
          const at = this.spot(cx, e);
          this.lend(cx, place, true, at, holder);
        }
        this.inherit(cx, holder, e);
      }
      return;
    }
    // A place borrowed, or a reference copied, is lent to the holder: a mutable reference
    // copied lends itself mutably, so only one of them is used at a time. A copy keeps its
    // source borrowed too, so it can't be told apart from the original while held.
    this.lendTo(cx, holder, outer);
    this.inherit(cx, holder, e);
    if (
      !this.inPlace(cx, e, to) &&
      !(this.sameReferent(cx, e, to) && this.heldThrough(cx, holder, outer, e))
    ) {
      this.keptCopy(cx, holder, e, outer);
      this.copyOf = outer.id;
    }
  }

  // A holder of a reference to a temporary or a copy holds that. A copy of what a place's
  // Option or union holds, or of a place converted to the type borrowed, lives in a slot each run
  // of its expression fills again, which a suspended frame doesn't keep: a reference into it is
  // held as a loan on that slot, which may not be made again, or cross an `await` or `yield`,
  // while the reference is still used. A `for...of` loop over such a copy holds it only while the
  // loop runs. A coroutine's loop, or an `await`, that pauses while it holds one has the frame
  // keep the copy, where codegen can: `lent` is the argument lent by reference as the copy.
  /** @throws {CompileError} */
  keptCopy(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    holder: LocalId,
    e: Ref<Expr>,
    lent: Ref<Expr> | undefined,
  ): void {
    const id = cx.tables.arenas.localOf(holder).id;
    // A reference a call or a choice gives is converted into a slot as a place is.
    const place = this.key(cx, e) !== undefined || this.readsReference(cx, e);
    const copy =
      place &&
      holder !== this.pausing &&
      !(id >= SYNTHETIC && id < SYNTHETIC * 2);
    const readAs = cx.instance.types.get(e)!;
    const read = this.throughUnion(cx, e) || this.opensBlock(cx, e, readAs);
    if (
      place &&
      (holder === this.pausing || this.generatorLoops.has(holder)) &&
      (cx.f.generator === true || cx.f.async === true)
    ) {
      let loan: Loan = {
        place: `${read ? COPY : CONVERTED}${e.start}`,
        mutable: false,
        start: e.start,
        end: e.end,
        holders: new Set<LocalId>([holder]),
      };
      // Codegen may read a wrapped argument as what its wrappers hand over, never as the wrapper.
      if (lent !== undefined && this.keepable(cx, lent))
        loan.keep = this.places(cx).handedOver(lent).id;
      if (this.state !== null)
        this.state.loans.set((e.start as f64) + 0.75, loan);
    }
    const same = this.refillsSame(cx, e);
    if (copy && this.state !== null) {
      const key = (e.start as f64) + 0.75;
      const had = this.state.loans.get(key);
      let holders = new Set<LocalId>([holder]);
      const again = had !== undefined && this.live(cx, had, e.start);
      if (had !== undefined && again && same)
        for (const h of had.holders) holders.add(h);
      else if (had !== undefined && again) {
        let name = cx.tables.arenas.localOf(holder).name;
        for (const h of had.holders)
          if ((this.last.get(h) ?? -1) > (e.start as f64))
            name = cx.tables.arenas.localOf(h).name;
        throw catalogued(
          "E0204",
          read ? "moves.copyKeptAcrossRuns" : "moves.convertedKeptAcrossRuns",
          [name],
          e.start,
          e.end,
        );
      }
      this.state.loans.set(key, {
        place: `${read ? COPY : CONVERTED}${e.start}`,
        mutable: false,
        start: e.start,
        end: e.end,
        holders,
      });
    }
    this.temporary(cx, holder, e);
  }

  // Whether each run copies the same value into the slot again: what a narrowed variable, or a
  // path of fields from a variable, holds, which can't change while the reference into the copy is
  // used, lent as the type it is read as, so no run makes blocks that the next one drops. A
  // variable that is itself a reference may refer elsewhere by then, unless it is a parameter.
  // A value with a Cell, a Lock or an Atomic in it changes through the references all the same.
  refillsSame(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
  ): boolean {
    const at = this.places(cx).seenThrough(e);
    const to = cx.instance.coercions.get(e);
    const read = cx.instance.types.get(at);
    if (to === undefined || read === undefined || this.isRef(cx, read))
      return false;
    const ref = this.isRef(cx, to) ? to : cx.tables.typing.optionRef(to);
    if (ref === undefined) return false;
    const target = cx.tables.typing.rec(ref).to;
    const held = cx.tables.typing.lower(read);
    if (cx.tables.typing.lower(target) !== held) return false;
    if (cx.tables.typing.interiorMutable(held)) return false;
    return this.staysPut(cx, at);
  }

  // Whether `e` is a variable, or a path of fields from one, that names one place for as long as
  // it can't change: no accessor and no reference that may be pointed elsewhere on the way.
  staysPut(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>, e: Ref<Expr>): boolean {
    const at = this.places(cx).seenThrough(e);
    if (at.kind === "ident") {
      const local = this.localAt(cx, at);
      if (local === undefined) return false;
      const root = cx.tables.arenas.localOf(local);
      return !this.isRef(cx, root.type) || (root.param && !root.mutable);
    }
    if (at.kind !== "member" || cx.instance.calls.has(at)) return false;
    const held = cx.instance.types.get(at);
    if (held === undefined || this.isRef(cx, held)) return false;
    return this.staysPut(cx, at.object);
  }

  // Whether `e` is a reference or an Option of one, or a value wrappers read out of either.
  private readsReference(cx: Ref<MoveCx<T, B, I>>, e: Ref<Expr>): boolean {
    const type = cx.instance.types.get(e);
    if (
      type !== undefined &&
      (this.isRef(cx, type) || cx.tables.typing.optionRef(type) !== undefined)
    )
      return true;
    const inner = wrapped(e);
    return inner.id !== e.id && this.readsReference(cx, inner);
  }

  // Whether codegen can keep the copy `e` is lent as in the frame: `e` is a reference, converted
  // once it is made, or a path of fields from a variable, so making the copy evaluates nothing else
  // that could take the frame's buffer.
  keepable(cx: Ref<MoveCx<T, B, I>>, e: Ref<Expr>): boolean {
    if (this.readsReference(cx, e)) return true;
    const inner = wrapped(e);
    if (inner.id !== e.id) return this.keepable(cx, inner);
    if (e.kind === "member")
      return !cx.instance.calls.has(e) && this.keepable(cx, e.object);
    return e.kind === "ident" || e.kind === "this";
  }

  // An awaited future runs across pauses, so each copy it borrows is kept in the frame, or else
  // refused: what the future would hold is gathered as a variable given it would hold it, and the
  // gathering undone.
  /** @throws {CompileError} */
  copiesAwaited(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>, e: Ref<Expr>): void {
    if (this.state === null || this.gathering) return;
    // A call that borrows nothing lends no copy.
    if (
      e.kind === "call" &&
      !cx.instance.borrowsFrom.has(e) &&
      !cx.tables.combinedCalls.has(e)
    )
      return;
    const before = copyState(this.state);
    this.gathering = true;
    try {
      this.gather(cx, e);
    } catch (_e) {
      // Whatever stops the gathering is reported where the operand itself is checked.
    }
    this.gathering = false;
    this.lasts(this.pausing);
    this.lentTo.delete(this.pausing);
    let unkept: CompileError | undefined = undefined;
    if (this.state !== null)
      for (const loan of this.state.loans.values()) {
        // A copy a pattern's name points at is already in the frame.
        if (
          !loan.place.startsWith(COPY) ||
          loan.place.startsWith(MATCHED) ||
          !loan.holders.has(this.pausing)
        )
          continue;
        if (loan.keep !== undefined) this.lentAcross.add(loan.keep!);
        else if (unkept === undefined)
          unkept = catalogued(
            "E0204",
            loan.place.startsWith(CONVERTED)
              ? "moves.convertedAfterSuspend"
              : "moves.copyAfterSuspend",
            ["await"],
            loan.start,
            loan.end,
          );
      }
    this.state = before;
    if (unkept !== undefined) throw unkept;
  }

  // Has the stand-in for an `await` hold what its future borrows: for a combinator's future, what
  // each future in its list does.
  /** @throws {CompileError} */
  gather(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>, e: Ref<Expr>): void {
    if (
      cx.tables.combinedCalls.has(e) &&
      e.kind === "call" &&
      e.args.length > 0
    ) {
      const list: Ref<Expr> = e.args[0]!;
      if (list.kind === "array") {
        for (const x of list.elements) if (x !== undefined) this.gather(cx, x);
        return;
      }
    }
    this.hold(cx, this.pausing, e);
  }

  // A suspended frame doesn't keep the slots copies are made in, so no reference into one may be
  // used after an `await` or a `yield`, but into one the frame is made to keep.
  /** @throws {CompileError} */
  suspended(
    this: Mut<this>,
    cx: Ref<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    what: string,
  ): void {
    if (this.state === null) return;
    let lasting: LocalId[] = [];
    for (const holder of this.lentTo.keys())
      if (
        (this.last.get(holder) ?? -1) > (e.end as f64) ||
        this.disposers.has(holder) ||
        this.generatorLoops.has(holder)
      )
        lasting.push(holder);
    for (const holder of lasting) this.lasts(holder);
    if (this.state === null) return;
    for (const loan of this.state.loans.values()) {
      // A copy a pattern's name points at is in the frame, until the pattern runs again.
      if (!loan.place.startsWith(COPY) || loan.place.startsWith(MATCHED))
        continue;
      // A loop over a generator holds what it lent through a pause that ends where the loop
      // does, as the one `yield*` makes does.
      let held = this.live(cx, loan, e.end);
      for (const h of loan.holders)
        if (this.generatorLoops.has(h) && this.last.get(h) === (e.end as f64))
          held = true;
      if (!held) continue;
      if (loan.keep !== undefined) {
        this.lentAcross.add(loan.keep!);
        continue;
      }
      throw catalogued(
        "E0204",
        loan.place.startsWith(CONVERTED)
          ? "moves.convertedAfterSuspend"
          : "moves.copyAfterSuspend",
        [what],
        loan.start,
        loan.end,
      );
    }
  }

  // A holder of a field or element read through a reference a call gives holds what that call's
  // reference does; whether `e` reads through one.
  /** @throws {CompileError} */
  heldThrough(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    holder: LocalId,
    outer: Ref<Expr>,
    e: Ref<Expr>,
  ): boolean {
    if (e.kind === "call") {
      if (!this.isRef(cx, cx.instance.types.get(e)!)) return false;
      this.holdFrom(cx, holder, outer, e, undefined);
      return true;
    }
    if (e.kind === "ident") return this.constInPlace(cx, e);
    if (e.kind === "member")
      return (
        !e.optional &&
        !cx.instance.calls.has(e) &&
        this.heldThrough(cx, holder, outer, e.object)
      );
    if (e.kind === "index")
      return !e.optional && this.heldThrough(cx, holder, outer, e.object);
    if (e.kind === "nonNull")
      return this.heldThrough(cx, holder, outer, e.expr);
    return false;
  }

  // Whether `e` reads a top-level const holding a value that changes in place, whose parts are lent
  // where the const lives, for as long as the program runs.
  private constInPlace(cx: Ref<MoveCx<T, B, I>>, e: Ref<Expr>): boolean {
    if (e.kind !== "ident" || cx.instance.locals.has(e)) return false;
    const type = cx.instance.types.get(e);
    return (
      type !== undefined &&
      this.isRef(cx, type) &&
      cx.tables.typing.interiorMutable(this.deref(cx, type))
    );
  }

  // Whether a field or element read through a reference a call gives, or of a const, is read in place.
  readsReturned(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
  ): boolean {
    if (e.kind === "call") return this.isRef(cx, cx.instance.types.get(e)!);
    if (e.kind === "ident") return this.constInPlace(cx, e);
    if (e.kind === "member")
      return (
        !e.optional &&
        !cx.instance.calls.has(e) &&
        this.readsReturned(cx, e.object)
      );
    if (e.kind === "index")
      return !e.optional && this.readsReturned(cx, e.object);
    if (e.kind === "nonNull") return this.readsReturned(cx, e.expr);
    return false;
  }

  // Whether a reference made from `e` refers to `e` itself, not to a copy of it as another type.
  sameReferent(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    to: RefType,
  ): boolean {
    if (e.kind !== "member" && e.kind !== "index" && e.kind !== "nonNull")
      return false;
    const target = cx.tables.typing.rec(to).to;
    if (this.throughUnion(cx, e) || this.opensBlock(cx, e, target))
      return false;
    const type = cx.instance.types.get(e)!;
    return (
      cx.tables.typing.lower(type) === cx.tables.typing.lower(target) ||
      cx.tables.typing.partOfItself(type, target)
    );
  }

  // What a value lends, lent to a holder.
  /** @throws {CompileError} */
  lendTo(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    holder: LocalId,
    e: Ref<Expr>,
  ): void {
    const parts = this.lent(cx, e);
    for (let i: usize = 0; i < parts.length; i++)
      this.lend(
        cx,
        parts[i]!.place,
        parts[i]!.mutable,
        parts[i]!.at,
        holder,
        undefined,
        undefined,
        parts[i]!.at.start,
        partKey(parts[i]!.at.start, i),
      );
  }

  // What an array read from held: a place's holdings, or whatever a temporary was made from.
  /** @throws {CompileError} */
  holdArray(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    holder: LocalId,
    e: Ref<Expr>,
    kept = false,
  ): void {
    // An `unsafe` is lent as its operand is, which holds the coercion.
    if (e.kind === "unsafe") {
      this.holdArray(cx, holder, e.expr, kept);
      return;
    }
    if (this.key(cx, e) !== undefined) {
      this.indirectHold++;
      try {
        this.inherit(cx, holder, e);
      } finally {
        this.indirectHold--;
      }
    } else if (this.pops(cx, e)) this.holdGiven(cx, holder, e);
    else {
      // The array is lent only while its elements are copied out of it, so one made for the
      // statement isn't itself held, only what the elements it is read as holding refer to.
      const lentAs = this.coercions.get(e.id);
      const own = cx.instance.types.get(e);
      const had = this.lentTo.get(holder);
      const noted =
        had !== undefined ? new Set<usize>([...had]) : new Set<usize>();
      const handed = this.places(cx).handedOver(e).id;
      if (lentAs !== undefined && own !== undefined && !this.isRef(cx, own))
        this.coercions.set(e.id, this.deref(cx, lentAs));
      this.indirectHold++;
      try {
        this.hold(cx, holder, e);
      } finally {
        this.indirectHold--;
        if (lentAs !== undefined) this.coercions.set(e.id, lentAs);
        if (!kept) this.notLent(holder, [e.id, handed], noted);
      }
    }
  }

  // Takes back that `holder` was lent `ids`, but those in `noted` already.
  private notLent(
    this: Mut<this>,
    holder: LocalId,
    ids: Ref<usize[]>,
    noted: Ref<Set<usize>>,
  ): void {
    const lent = this.lentTo.get(holder);
    if (lent === undefined) return;
    let left = new Set<usize>();
    for (const id of lent) if (!ids.includes(id) || noted.has(id)) left.add(id);
    this.lentTo.set(holder, left);
  }

  // Whether an array's callbacks are handed a borrow of each element, not a copy.
  lendsElements(cx: Ref<MoveCx<T, B, I>>, array: Ref<Expr>): boolean {
    const t = cx.instance.types.get(array);
    const r = t !== undefined ? this.record(cx, this.deref(cx, t)) : undefined;
    return (
      r !== undefined &&
      (r.kind === "array" || r.kind === "fixed") &&
      !cx.tables.typing.isCopy(r.element)
    );
  }

  // What an array's own method gives holds what the array did, what an array joined on did, and
  // each element put in.
  /** @throws {CompileError} */
  holdGiven(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    holder: LocalId,
    e: Ref<Expr>,
  ): void {
    if (e.kind !== "call" || e.callee.kind !== "member") return;
    this.holdArray(cx, holder, e.callee.object);
    if (ARRAY_CALLBACKS.has(e.callee.name)) {
      // A callback handed a borrow of each element may give it back, so the array stays lent.
      if (this.lendsElements(cx, e.callee.object)) {
        const place = this.key(cx, e.callee.object);
        if (place !== undefined) {
          const at = this.spot(cx, e.callee.object);
          this.lend(cx, place, false, at, holder);
        } else if (!this.forTemporary(cx, holder))
          throw this.outlived(
            cx,
            e.callee.object,
            cx.tables.arenas.localOf(holder).name,
          );
      }
      for (const a of e.args)
        if (
          a.kind === "arrow" ||
          cx.tables.typing.holdsRef(cx.instance.types.get(a) ?? "void")
        )
          this.hold(cx, holder, a);
      return;
    }
    for (let i = given(e.callee.name); i < e.args.length; i++) {
      const a: Ref<Expr> = e.args[i]!;
      if (a.kind === "spread") continue;
      if (e.callee.name === "concat") this.holdArray(cx, holder, a);
      else this.hold(cx, holder, a);
    }
  }

  // Through a reference, or a value holding references, what it holds stays held.
  /** @throws {CompileError} */
  inherit(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    holder: LocalId,
    e: Ref<Expr>,
    elements = false,
    copiedBinding = false,
  ): void {
    const root = this.rootLocal(cx, e);
    if (
      root !== undefined &&
      cx.tables.typing.holdsRef(cx.tables.arenas.localOf(root).type)
    ) {
      const within = elements || this.inBuffer(cx, e);
      const apart = this.loopLoanApart(cx, e, root, copiedBinding);
      this.inheritFrom(cx, holder, root, within, apart);
    } else if (root === undefined) this.inheritTemporary(cx, holder, e, false);
  }

  // A value read out of a temporary, anything that isn't a place, holds what the temporary did.
  /** @throws {CompileError} */
  inheritTemporary(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    holder: LocalId,
    e: Ref<Expr>,
    inside: boolean,
  ): void {
    const inner = unwrapTransparent(e);
    if (
      (e.kind === "member" && !cx.instance.calls.has(e)) ||
      e.kind === "index"
    )
      this.inheritTemporary(cx, holder, e.object, true);
    else if (inner !== undefined)
      this.inheritTemporary(cx, holder, inner, true);
    else if (
      inside &&
      e.kind !== "ident" &&
      e.kind !== "this" &&
      e.kind !== "super" &&
      cx.tables.typing.holdsRef(cx.instance.types.get(e) ?? "void")
    )
      this.hold(cx, holder, e);
  }

  // Where a value read out of a temporary points: wherever the temporary did.
  pointsTemporary(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    inside: boolean,
  ): string[] {
    if (
      (e.kind === "member" && !cx.instance.calls.has(e)) ||
      e.kind === "index"
    )
      return this.pointsTemporary(cx, e.object, true);
    const inner = unwrapTransparent(e);
    if (inner !== undefined) return this.pointsTemporary(cx, inner, true);
    return inside &&
      e.kind !== "ident" &&
      e.kind !== "this" &&
      e.kind !== "super" &&
      cx.tables.typing.holdsRef(cx.instance.types.get(e) ?? "void")
      ? this.pointsInto(cx, e)
      : [];
  }

  inheritFrom(
    this: Mut<this>,
    cx: Ref<MoveCx<T, B, I>>,
    holder: LocalId,
    root: LocalId,
    elements = false,
    apart: f64 | undefined = undefined,
  ): void {
    if (root === holder) return;
    const lent = this.lentTo.get(root);
    if (lent !== undefined) this.lentNow(holder, [...lent]);
    if (this.state === null) return;
    let held: f64[] = [];
    for (const [at, loan] of this.state.loans)
      if (
        at !== apart &&
        loan.holders.has(root) &&
        !(elements && loan.place.startsWith(MATCHED))
      )
        held.push(at);
    const holderIsRef = this.isRef(cx, cx.tables.arenas.localOf(holder).type);
    const rootIsRef = this.isRef(cx, cx.tables.arenas.localOf(root).type);
    for (const at of held) {
      let loan = copyLoan(this.state.loans.get(at)!);
      const to = cx.tables.arenas.localOf(holder);
      const pointee = this.pointers.get(root);
      // A copy of a pointer into the kept subject points where it does. A variable of the frame is
      // moved with it, with the references in its own fields, or the one it is, which points where
      // the value it came from does; anything else holds a copy the frame doesn't move. A
      // generator given the pointer may keep what it reaches through it, so it is such a copy.
      const typed = cx.tables.typing.holdsRef(to.type);
      if (
        loan.inSubject === true &&
        typed &&
        pointee !== undefined &&
        this.onlyPointsAt(cx, to.type, pointee)
      )
        this.pointers.set(holder, pointee);
      else if (
        loan.inSubject === true &&
        (!typed ||
          to.param ||
          to.name === "this" ||
          !(this.isRef(cx, to.type) || this.refsInFields(cx, to.type)))
      ) {
        heldBeside(this.state.loans, at, loan, [holder], false);
        continue;
      }
      loan.holders.add(holder);
      if (loan.place === TEMPORARY) {
        const rootIndirect =
          loan.indirect !== undefined && loan.indirect.has(root);
        const direct =
          this.indirectHold === 0 &&
          holderIsRef &&
          apart === undefined &&
          rootIsRef &&
          !rootIndirect;
        if (!direct) markIndirect(loan, holder);
      }
      this.state.loans.set(at, loan);
    }
  }

  // Whether an argument lends a value made for the statement, rather than a place or a
  // reference it already is.
  // `x!` is lent where `x` holds it. A string literal lives for the whole program, so only a
  // body that can stop, losing the slot its pointer is kept in, can't hold one. One lent mutably
  // is in a slot of the statement's own, for the string that may replace it.
  lentTemporary(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    s: Ref<Expr>,
    across = false,
  ): boolean {
    // What an `unsafe` gives is lent as its operand is, which holds the coercion.
    if (s.kind === "unsafe") return this.lentTemporary(cx, s.expr, across);
    const lent = this.coercionOf(cx, s);
    if (
      s.kind === "string" &&
      this.refMutability(cx, lent) !== true &&
      !across &&
      cx.f.generator !== true &&
      cx.f.async !== true
    )
      return false;
    // A JsValue read out of JS is made for the statement, though it names a variable.
    if (
      lent === undefined ||
      !this.isRef(cx, lent) ||
      this.isRef(cx, cx.instance.types.get(s)!)
    )
      return false;
    if (this.key(cx, s) !== undefined) return this.copiedOut(cx, s);
    // What a reference a call gives refers to lives where that reference points.
    return !(this.readsReturned(cx, s) && !this.throughUnion(cx, s));
  }

  // Whether a source the result of `e` borrows from is a value made for the statement: a lent
  // argument, or a receiver that isn't a place, which `this` borrows with no coercion recorded.
  sourceTemporary(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    s: Ref<Expr>,
    across = false,
  ): boolean {
    if (this.lentTemporary(cx, s, across)) return true;
    if (
      s.kind === "string" &&
      !across &&
      cx.f.generator !== true &&
      cx.f.async !== true
    )
      return false;
    if (this.key(cx, s) !== undefined) return false;
    if (this.readsReturned(cx, s) && !this.throughUnion(cx, s)) return false;
    const type = this.coercionOf(cx, s) ?? cx.instance.types.get(s)!;
    return !cx.tables.typing.holdsRef(type) || this.receiverLent(cx, e, s);
  }

  // Whether `s`, a value holding references, is the receiver a method or getter `e` runs borrows
  // as `this`, and what `e` gives may refer to `s` or a part of it, which a reference `s` holds
  // doesn't keep alive. A reference to a type no part of `s` has came through one `s` holds, as
  // what a view over another value gives does, and is good for as long as that one is.
  receiverLent(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    s: Ref<Expr>,
  ): boolean {
    const receiver: Ref<Expr> | undefined =
      e.kind === "call" && e.callee.kind === "member"
        ? e.callee.object
        : e.kind === "member"
          ? e.object
          : undefined;
    if (receiver === undefined || receiver.id !== s.id) return false;
    const type = cx.instance.types.get(s)!;
    if (this.isRef(cx, type)) return false;
    const target = cx.instance.calls.get(e);
    if (target === undefined) return false;
    const self = bodyOf(
      cx.tables.arenas,
      cx.tables.arenas.instanceOf(target),
    ).self;
    if (self === undefined || self.owned === true) return false;
    const given = cx.instance.types.get(e);
    return given === undefined || this.mayReferInto(cx, given, type);
  }

  // Whether a reference in a value of type `given` may refer to a value of type `type` or a part
  // of it.
  mayReferInto(cx: Mut<MoveCx<T, B, I>>, given: Type, type: Type): boolean {
    const own = cx.tables.typing.partsOf(type);
    for (const part of cx.tables.typing.partsOf(given)) {
      if (typeof part === "string") continue;
      if (this.opaque(cx, part) && cx.tables.typing.holdsRef(part)) return true;
      if (!this.isRef(cx, part)) continue;
      const to = cx.tables.typing.rec(part).to;
      if (typeof to !== "string" && this.opaque(cx, to)) return true;
      for (const held of own) {
        if (held === to) return true;
        if (typeof held !== "string" && this.opaque(cx, held)) return true;
        // A part stored as another type may still be what is referred to: a union's member, a
        // literal as its base. No number is another, and no reference is what it refers to.
        if (
          (typeof held !== "string" || typeof to !== "string") &&
          this.isRef(cx, held) === this.isRef(cx, to) &&
          (cx.tables.typing.fits(held, to) || cx.tables.typing.fits(to, held))
        )
          return true;
      }
    }
    return false;
  }

  // Whether nothing says what a value of this type is made of: a Dyn's object, or a type
  // parameter or interface no instance has made concrete.
  opaque(cx: Ref<MoveCx<T, B, I>>, t: Exclude<Type, string>): boolean {
    const r = cx.tables.typing.rec(t);
    return (
      r.kind === "dyn" ||
      r.kind === "interface" ||
      (r.kind === "param" && r.concrete === undefined)
    );
  }

  // Nothing an awaited future borrows from may be a temporary: a combinator's future borrows
  // what each future in its list does.
  /** @throws {CompileError} */
  awaited(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>, e: Ref<Expr>): void {
    if (
      cx.tables.combinedCalls.has(e) &&
      e.kind === "call" &&
      e.args.length > 0
    ) {
      const list: Ref<Expr> = e.args[0]!;
      if (list.kind === "array") {
        for (const x of list.elements) if (x !== undefined) this.awaited(cx, x);
        return;
      }
    }
    const instance = cx.instance;
    const from = instance.borrowsFrom.get(e);
    if (from === undefined) {
      this.awaitedMaker(cx, e, false);
      return;
    }
    for (const s of from) this.awaitedSource(cx, e, s, false);
  }

  // `awaited` for one source of `e`, and for each value it may be, or is made of. `nested` is set
  // for a source of a call the future borrows through, where what an `await` gave is kept by the
  // frame until the statement ends.
  /** @throws {CompileError} */
  awaitedSource(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    s: Ref<Expr>,
    nested: boolean,
  ): void {
    if (nested && this.awaitedValue(cx, s)) return;
    if (this.sourceTemporary(cx, e, s, true))
      throw this.outlived(cx, s, undefined);
    // Under a wrapper, each side of a choice may be what is lent.
    const inner = wrapped(s);
    if (inner.id !== s.id && this.unwraps(cx, s)) {
      this.awaitedSource(cx, e, inner, nested);
      return;
    }
    if (s.kind === "conditional") {
      if (cx.instance.types.has(s.then))
        this.awaitedSource(cx, e, s.then, nested);
      if (cx.instance.types.has(s.else))
        this.awaitedSource(cx, e, s.else, nested);
    } else if (s.kind === "binary" && this.choosing(cx, s)) {
      this.awaitedSource(cx, e, s.left, nested);
      this.awaitedSource(cx, e, s.right, nested);
    } else this.awaitedMaker(cx, s, nested);
  }

  // Whether a part of a literal holds a reference, as it is met: one that holds none is moved
  // into the literal and borrows nothing.
  borrowing(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>, x: Ref<Expr>): boolean {
    const t = this.coercionOf(cx, x) ?? cx.instance.types.get(x);
    return t !== undefined && cx.tables.typing.holdsRef(t);
  }

  // `awaited` for the call whose result `s` is, or is read out of, and for what a literal `s` is,
  // or is read out of, was made from.
  /** @throws {CompileError} */
  awaitedMaker(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    s: Ref<Expr>,
    nested: boolean,
  ): void {
    const instance = cx.instance;
    const from = instance.borrowsFrom.get(s);
    if (from !== undefined) {
      for (const x of from) this.awaitedSource(cx, s, x, true);
      return;
    }
    if (s.kind === "conditional") {
      if (cx.instance.types.has(s.then)) this.awaitedMaker(cx, s.then, nested);
      if (cx.instance.types.has(s.else)) this.awaitedMaker(cx, s.else, nested);
    } else if (s.kind === "binary" && this.choosing(cx, s)) {
      this.awaitedMaker(cx, s.left, nested);
      this.awaitedMaker(cx, s.right, nested);
    } else if (s.kind === "object") {
      for (const p of s.props)
        if (p.kind === "property" && this.borrowing(cx, p.value))
          this.awaitedSource(cx, s, p.value, nested);
    } else if (s.kind === "array") {
      for (const x of s.elements) {
        if (x === undefined) continue;
        // An array spread in brings what it held, not itself.
        if (x.kind === "spread") {
          if (this.borrowing(cx, x.value))
            this.awaitedMaker(cx, x.value, nested);
        } else if (this.borrowing(cx, x)) this.awaitedSource(cx, s, x, nested);
      }
    } else if (s.kind === "call" && this.pops(cx, s))
      this.awaitedGiven(cx, s, nested);
    // A copy out of a union or an Option holds the references the value it was read from did.
    else if (this.throughUnion(cx, s) && !this.borrowing(cx, s)) return;
    else if (s.kind === "member" || s.kind === "index") {
      if (!s.optional || this.borrowing(cx, s))
        this.awaitedMaker(cx, s.object, nested);
    } else {
      const inner = unwrapTransparent(s);
      if (inner !== undefined) this.awaitedMaker(cx, inner, nested);
    }
  }

  // `awaited` for what an array's own method gives, which holds what the array did and each
  // element put in, as `holdGiven` has it. A callback handed a borrow of each element may give it
  // back, so an array made for the statement can't lend its elements to one that could.
  /** @throws {CompileError} */
  awaitedGiven(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    nested: boolean,
  ): void {
    if (e.kind !== "call" || e.callee.kind !== "member") return;
    const array: Ref<Expr> = e.callee.object;
    const calls = ARRAY_CALLBACKS.has(e.callee.name);
    const type = cx.instance.types.get(e)!;
    const over = cx.instance.types.get(array)!;
    if (
      calls &&
      this.lendsElements(cx, array) &&
      this.key(cx, array) === undefined &&
      !this.awaitedValue(cx, array) &&
      (!this.readsReturned(cx, array) || this.throughUnion(cx, array)) &&
      this.mayReferInto(cx, type, over) &&
      !this.givesApart(cx, e, type)
    )
      throw this.outlived(cx, array, undefined);
    this.awaitedMaker(cx, array, nested);
    for (let i = calls ? 0 : given(e.callee.name); i < e.args.length; i++) {
      const a: Ref<Expr> = e.args[i]!;
      if (a.kind === "spread" || !this.borrowing(cx, a)) continue;
      // The callback runs before the statement ends, and an array joined on brings what it held.
      if (e.callee.name === "concat") {
        // A single value joined on was checked as an array of one, which `e` may not show.
        const one = cx.tables.rewrites.rewritten(a);
        if (one !== undefined) this.awaitedMaker(cx, one, nested);
        else this.awaitedMaker(cx, a, nested);
      } else if (calls && i === 0) this.awaitedMaker(cx, a, nested);
      else this.awaitedSource(cx, e, a, nested);
    }
  }

  // Whether an array's `map` or `reduce` is given an arrow, of one expression, whose result can't
  // refer into an element: nothing the arrow is lent, but for the value `reduce` has so far, is
  // used but as a value of its own, or lent as a type nothing in `result` can refer to.
  givesApart(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    result: Type,
  ): boolean {
    if (e.callee.kind !== "member" || e.args.length === 0) return false;
    const reduces = e.callee.name !== "map";
    // Without a first value, `reduce` starts from an element.
    if (reduces && e.args.length < 2) return false;
    const arrow: Ref<Expr> = e.args[0]!;
    if (arrow.kind !== "arrow" || arrow.async) return false;
    let lent = new Set<string>();
    for (let i: usize = 0; i < arrow.params.length; i++) {
      const p: Ref<Param> = arrow.params[i]!;
      if (p.pattern.kind !== "ident" || p.default !== undefined || p.rest)
        return false;
      if (!reduces || i > 0) lent.add(p.pattern.name);
    }
    // One name for both would hide which is meant.
    if (reduces && arrow.params.length > 0) {
      const first: Ref<Param> = arrow.params[0]!;
      if (first.pattern.kind === "ident" && lent.has(first.pattern.name))
        return false;
    }
    const closure = cx.instance.calls.get(arrow);
    return closure !== undefined && this.bodyApart(cx, closure, lent, result);
  }

  // `givesApart` for the closure `of`, its own result included: either one `return` or a block
  // of `const` declarations followed by one `return`.
  bodyApart(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    of: InstanceId,
    lent: Ref<Set<string>>,
    result: Type,
  ): boolean {
    const body = statementsOf(
      cx.tables.arenas,
      cx.tables.arenas.instanceOf(of),
    ).clone();
    if (body.length === 0) return false;
    const last: Ref<Stmt> = body[body.length - 1]!;
    if (last.kind !== "return" || last.value === undefined) return false;
    let localLent = lent.clone();
    for (let i: usize = 0; i < body.length - 1; i++) {
      const st: Ref<Stmt> = body[i]!;
      if (st.kind !== "let" || st.keyword !== "const") return false;
      for (const d of st.declarations) {
        if (d.target.kind !== "ident" || d.init === undefined) return false;
        const init: Ref<Expr> = d.init!;
        const initType = cx.tables.arenas.instanceOf(of).types.get(init);
        const met = cx.tables.arenas.instanceOf(of).coercions.get(init);
        if (this.readsLent(localLent, init)) {
          if (!this.partApart(cx, of, localLent, result, init)) return false;
          if (
            typeof initType !== "string" ||
            (met !== undefined && cx.tables.typing.holdsRef(met))
          )
            localLent.add(d.target.name);
        } else if (!this.exprApart(cx, of, localLent, result, init)) {
          return false;
        }
      }
    }
    const value: Ref<Expr> = last.value!;
    return (
      !this.readsLent(localLent, value) &&
      this.exprApart(cx, of, localLent, result, value)
    );
  }

  // Whether `e` is a variable in `lent`, or a part of one, or may be one of those.
  readsLent(lent: Ref<Set<string>>, e: Ref<Expr>): boolean {
    if (e.kind === "ident") return lent.has(e.name);
    if (e.kind === "member" || e.kind === "index")
      return this.readsLent(lent, e.object);
    const inner = unwrapTransparent(e);
    if (inner !== undefined) return this.readsLent(lent, inner);
    if (e.kind === "conditional")
      return this.readsLent(lent, e.then) || this.readsLent(lent, e.else);
    if (e.kind === "binary")
      return (
        e.op === "??" &&
        (this.readsLent(lent, e.left) || this.readsLent(lent, e.right))
      );
    return false;
  }

  // Whether `e`, in the closure `of`, hands on no reference `result` could hold to what `lent`
  // names. Any form not listed might, so it isn't followed.
  exprApart(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    of: InstanceId,
    lent: Ref<Set<string>>,
    result: Type,
    e: Ref<Expr>,
  ): boolean {
    const type = cx.tables.arenas.instanceOf(of).types.get(e);
    const met = cx.tables.arenas.instanceOf(of).coercions.get(e);
    const reads = this.readsLent(lent, e);
    if (reads) {
      if (type === undefined || cx.tables.typing.holdsRef(type)) return false;
      if (
        met !== undefined &&
        cx.tables.typing.holdsRef(met) &&
        this.mayReferInto(cx, result, type)
      )
        return false;
    }
    switch (e.kind) {
      case "int":
      case "float":
      case "bigint":
      case "bool":
      case "string":
      case "null":
      case "this":
      case "ident":
        return true;
      case "nonNull":
      case "as":
      case "satisfies":
        return this.partApart(cx, of, lent, result, e.expr);
      case "member":
        return this.partApart(cx, of, lent, result, e.object);
      case "index":
        return (
          this.exprApart(cx, of, lent, result, e.index) &&
          this.partApart(cx, of, lent, result, e.object)
        );
      case "conditional":
        return (
          this.exprApart(cx, of, lent, result, e.cond) &&
          this.exprApart(cx, of, lent, result, e.then) &&
          this.exprApart(cx, of, lent, result, e.else)
        );
      case "binary":
        return (
          this.exprApart(cx, of, lent, result, e.left) &&
          this.exprApart(cx, of, lent, result, e.right)
        );
      case "unary":
        return (
          (e.op === "!" || e.op === "-" || e.op === "+") &&
          this.exprApart(cx, of, lent, result, e.operand)
        );
      case "template":
        for (const x of e.exprs)
          if (!this.exprApart(cx, of, lent, result, x)) return false;
        return true;
      case "array":
        for (const x of e.elements)
          if (
            x === undefined ||
            x.kind === "spread" ||
            !this.exprApart(cx, of, lent, result, x)
          )
            return false;
        return true;
      case "object":
        for (const p of e.props)
          if (
            p.kind !== "property" ||
            !this.exprApart(cx, of, lent, result, p.value)
          )
            return false;
        return true;
      case "new":
        if (e.args !== undefined)
          for (const a of e.args!)
            if (!this.exprApart(cx, of, lent, result, a)) return false;
        return e.callee.kind === "ident";
      case "call":
        return this.callApart(cx, of, lent, result, e);
      default:
        return false;
    }
  }

  // `exprApart` for what `e` reads a part of: a path from a name in `lent` is judged by where it ends.
  partApart(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    of: InstanceId,
    lent: Ref<Set<string>>,
    result: Type,
    e: Ref<Expr>,
  ): boolean {
    if (!this.readsLent(lent, e))
      return this.exprApart(cx, of, lent, result, e);
    if (e.kind === "ident") return true;
    if (e.kind === "member")
      return this.partApart(cx, of, lent, result, e.object);
    if (e.kind === "index")
      return (
        this.exprApart(cx, of, lent, result, e.index) &&
        this.partApart(cx, of, lent, result, e.object)
      );
    if (e.kind === "nonNull")
      return this.partApart(cx, of, lent, result, e.expr);
    return false;
  }

  // `exprApart` for a call. A method lent what `lent` names as `this` may give it back or keep it in
  // another argument, so it takes and gives only primitives (or a nested arrow on an array's own
  // method). A call giving a primitive may take an element when no other argument could store it.
  callApart(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    of: InstanceId,
    lent: Ref<Set<string>>,
    result: Type,
    e: Ref<Extract<Expr, { kind: "call" }>>,
  ): boolean {
    let own = false;
    let taken = false;
    if (e.callee.kind === "member") {
      const from: Ref<Expr> = e.callee.object;
      taken = this.readsLent(lent, from);
      if (!this.partApart(cx, of, lent, result, from)) return false;
      const over = cx.tables.arenas.instanceOf(of).types.get(from);
      const kind =
        over !== undefined
          ? this.record(cx, this.deref(cx, over))?.kind
          : undefined;
      own =
        kind === "array" &&
        cx.tables.arenas.instanceOf(of).calls.get(e) === undefined;
    } else if (e.callee.kind !== "ident" || lent.has(e.callee.name))
      return false;
    const gives = cx.tables.arenas.instanceOf(of).types.get(e);
    if (taken && typeof gives !== "string") return false;
    // A call returning a primitive can't return a reference to an element; it is safe to pass an
    // element when no other non-primitive argument (or non-lent receiver) could keep a reference.
    let primCall =
      typeof gives === "string" && (e.callee.kind === "ident" || taken);
    if (primCall) {
      for (const a of e.args) {
        if (a.kind === "arrow" && own) continue;
        if (this.readsLent(lent, a)) continue;
        const given = cx.tables.arenas.instanceOf(of).types.get(a);
        if (
          a.kind !== "string" &&
          a.kind !== "int" &&
          typeof given !== "string"
        ) {
          primCall = false;
          break;
        }
      }
    }
    for (const a of e.args) {
      if (a.kind === "arrow") {
        const inner = cx.tables.arenas.instanceOf(of).calls.get(a);
        if (!own || a.async || inner === undefined) return false;
        let innerLent = lent.clone();
        for (const p of a.params) {
          if (p.pattern.kind !== "ident" || p.default !== undefined || p.rest)
            return false;
          innerLent.add(p.pattern.name);
        }
        if (!this.bodyApart(cx, inner, innerLent, result)) return false;
        continue;
      }
      if (taken) {
        const given = cx.tables.arenas.instanceOf(of).types.get(a);
        if (
          a.kind !== "string" &&
          a.kind !== "int" &&
          typeof given !== "string"
        )
          return false;
      }
      if (primCall && this.readsLent(lent, a)) {
        if (!this.partApart(cx, of, lent, result, a)) return false;
        continue;
      }
      if (!this.exprApart(cx, of, lent, result, a)) return false;
    }
    return true;
  }

  // Whether `s` is what an `await` gave, or a part of it read in place.
  awaitedValue(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    s: Ref<Expr>,
  ): boolean {
    if (s.kind === "unary") return s.op === "await";
    if (this.throughUnion(cx, s)) return false;
    if (s.kind === "member")
      return (
        !s.optional &&
        !cx.instance.calls.has(s) &&
        this.awaitedValue(cx, s.object)
      );
    if (s.kind === "index")
      return !s.optional && this.awaitedValue(cx, s.object);
    if (s.kind === "nonNull") return this.awaitedValue(cx, s.expr);
    return false;
  }

  // A borrow kept past its statement can't point at a temporary, which is gone once the
  // statement ends. `holder` names the variable keeping it, or none for an awaited Promise.
  outlived(
    cx: Ref<MoveCx<T, B, I>>,
    s: Ref<Expr>,
    holder: string | undefined,
  ): CompileError {
    if (cx.instance.copiesOut.has(s) && s.kind === "ident")
      return holder === undefined
        ? catalogued(
            "E1005",
            "moves.outlivedJsAwaited",
            [s.name],
            s.start,
            s.end,
          )
        : catalogued(
            "E1005",
            "moves.outlivedJs",
            [holder!, s.name],
            s.start,
            s.end,
          );
    return holder === undefined
      ? catalogued(
          "E0204",
          "moves.outlivedTemporaryAwaited",
          [],
          s.start,
          s.end,
        )
      : catalogued(
          "E0204",
          "moves.outlivedTemporary",
          [holder!],
          s.start,
          s.end,
        );
  }

  // A reference to a temporary or a copy holds that, so it is never returned.
  temporary(
    this: Mut<this>,
    cx: Ref<MoveCx<T, B, I>>,
    holder: LocalId,
    e: Ref<Expr>,
  ): void {
    // Keyed beside any loan made at the same place, which it must not replace.
    if (this.state !== null)
      this.state.loans.set((e.start as f64) + 0.5, {
        place: TEMPORARY,
        mutable: false,
        start: e.start,
        end: e.end,
        holders: new Set<LocalId>([holder]),
        indirect: new Set<LocalId>([holder]),
      });
  }

  // Whether a reference made from `e` points where `e` lives, rather than at a copy: a place
  // of exactly the type borrowed, reached through real fields of known layout, or a reference
  // to the same type or to one member of a union.
  inPlace(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    to: RefType,
  ): boolean {
    const type = cx.instance.types.get(e)!;
    // A `!` or an `as` that changes nothing reads what a check narrowed as the check left it.
    const root = this.places(cx).seenThrough(e);
    const read = cx.instance.types.get(root) ?? type;
    const local = root.kind === "ident" ? this.localAt(cx, root) : undefined;
    // A variable read as narrowed holds its declared union, not the member it was narrowed to.
    const narrowedLocal =
      local !== undefined && cx.tables.arenas.localOf(local).type !== read;
    const target = cx.tables.typing.rec(to).to;
    // A number lent out of an unknown to be changed is converted where it is held.
    if (!cx.tables.typing.rec(to).mutable && this.readsNumber(cx, e, target))
      return false;
    if (this.isRef(cx, type)) {
      const held = cx.tables.typing.rec(type).to;
      // Read at the type it was declared with, it is the reference it holds.
      const declared =
        local !== undefined
          ? cx.tables.arenas.localOf(local).type
          : root.kind === "member"
            ? this.storedType(cx, root)
            : undefined;
      // A field holding a reference is narrowed as a variable is.
      const narrowed =
        narrowedLocal ||
        (root.kind === "member" &&
          declared !== undefined &&
          cx.tables.typing.lower(declared) !== cx.tables.typing.lower(read));
      const declaredRef =
        declared === undefined
          ? undefined
          : this.isRef(cx, declared)
            ? declared
            : cx.tables.typing.optionRef(declared);
      if (
        narrowed &&
        declaredRef !== undefined &&
        cx.tables.typing.lower(cx.tables.typing.rec(declaredRef).to) ===
          cx.tables.typing.lower(target)
      )
        return true;
      // An instance may read a type parameter as a union, which `T | undefined` flattens into.
      const heldAs = cx.tables.typing.lower(held);
      if (narrowed && this.isUnion(cx, heldAs)) return false;
      const from = cx.tables.typing.lower(held);
      const want = cx.tables.typing.lower(target);
      return (
        from === want ||
        (this.isUnion(cx, from) &&
          cx.tables.typing.rec(from).members.includes(want))
      );
    }
    if (
      this.key(cx, e) === undefined ||
      this.throughUnion(cx, e) ||
      (narrowedLocal && this.isUnion(cx, read)) ||
      this.opensBlock(cx, e, target)
    )
      return false;
    // An instance may read a type parameter as a union, which `T | undefined` flattens into.
    if (
      local !== undefined &&
      this.readsUnion(cx, read) &&
      cx.tables.typing.lower(cx.tables.arenas.localOf(local).type) !==
        cx.tables.typing.lower(read)
    )
      return false;
    if (cx.tables.typing.partOfItself(type, target)) return true;
    const typeAs = cx.tables.typing.lower(type);
    const targetAs = cx.tables.typing.lower(target);
    return this.sameOpened(cx, typeAs, targetAs);
  }

  // Whether `e`, under any wrappers, is a place declared `unknown` or a union of numbers, or a
  // reference to one, lent as the number `to` it is read as, which is then a converted copy.
  private readsNumber(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    to: Type,
  ): boolean {
    const read = cx.tables.typing.lower(to);
    if (!isNumeric(read)) return false;
    const inner = unwrapTransparent(e);
    if (inner !== undefined) return this.readsNumber(cx, inner, to);
    const local = e.kind === "ident" ? this.localAt(cx, e) : undefined;
    const declared =
      local !== undefined
        ? cx.tables.arenas.localOf(local).type
        : e.kind === "member"
          ? this.storedType(cx, e)
          : undefined;
    if (declared === undefined) return false;
    const ref = cx.tables.typing.optionRef(declared) ?? declared;
    return cx.tables.typing.readsNumber(this.deref(cx, ref), read);
  }

  // Whether a union read as `to` keeps a member in a block that `to` holds in itself, as a field
  // `next: L | null` of `L` does: no place holds the union as `to` lays it out, so a reference to
  // it points at a copy.
  opensBlock(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    to: Type,
  ): boolean {
    const stored = this.storedType(cx, e);
    if (stored === undefined || !this.readsUnion(cx, to)) return false;
    const held = cx.tables.typing.lower(stored);
    return (
      this.isUnion(cx, held) &&
      cx.tables.typing.unfolded(held) !== held &&
      held !== cx.tables.typing.lower(to)
    );
  }

  // Whether two types are one, with a member that holds itself opened up in one and not the
  // other, as a union holding itself is read: checked without making the opened types.
  sameOpened(cx: Ref<MoveCx<T, B, I>>, a: Type, b: Type): boolean {
    const typing: Ref<Typing> = cx.tables.typing;
    const x = typing.unfold(a);
    const y = typing.unfold(b);
    if (x === y) return true;
    const rx = this.record(cx, x);
    const ry = this.record(cx, y);
    if (
      rx?.kind !== "union" ||
      ry?.kind !== "union" ||
      rx.members.length !== ry.members.length
    )
      return false;
    for (const m of rx.members) {
      const opened = typing.unfold(m);
      if (!ry.members.some((n) => typing.unfold(n) === opened)) return false;
    }
    return true;
  }

  // Whether a field path passes through a union, or ends where a type parameter's concrete type
  // stores the field as another type, so the field is read as a copy. At a definition, where
  // nothing is concrete, each instance decides.
  throughUnion(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
  ): boolean {
    if (this.unionOnPath(cx, e)) return true;
    // A `!` on a field a check narrowed is that field, read as narrowed.
    const value = this.bangOnValue(cx, e);
    const stored = this.storedType(
      cx,
      value && e.kind === "nonNull" ? e.expr : e,
    );
    if (stored === undefined) return false;
    const storedAs = cx.tables.typing.lower(stored);
    const readAs = cx.tables.typing.lower(cx.instance.types.get(e)!);
    if (this.sameOpened(cx, storedAs, readAs)) return false;
    // A field a check narrowed to one member is read where its union's payload holds it.
    const field =
      (value && e.kind === "nonNull" ? e.expr : e).kind === "member";
    const read = cx.instance.types.get(e)!;
    return !field || !this.holdsMember(cx, stored, read);
  }

  // Whether an object a field path reads through is a union, or a `!` or `as` copies what an
  // Option or union holds out of it.
  unionOnPath(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
  ): boolean {
    const inner = unwrapTransparent(e);
    if (inner !== undefined)
      return this.unwrapsCopy(cx, e) || this.unionOnPath(cx, inner);
    // A fixed array keeps its elements in itself, so one read out of a copy of the array is in
    // the copy; a growable array's stay in its buffer, wherever the array itself is read from,
    // unless that is a copy in new blocks, which has a buffer of its own.
    if (e.kind === "index") {
      const indexed = cx.instance.types.get(e.object);
      return (
        (indexed !== undefined &&
          this.record(cx, indexed)?.kind === "fixed" &&
          this.unionOnPath(cx, e.object)) ||
        this.inRemade(cx, e.object)
      );
    }
    if (e.kind !== "member") return false;
    // What a narrowed reference field points at is read out of a copy, where that is what the
    // field read as narrowed points at.
    const through = bare(e.object);
    if (
      cx.instance.narrowedFields?.has(through) === true &&
      this.places(cx).narrowedPointer(through) === false
    )
      return true;
    if (this.inRemade(cx, e)) return true;
    // One read from its own place, though its holder is read as a copy, is lent there.
    if (this.partOfRemade(cx, e)) return false;
    const holder = cx.instance.types.get(e.object);
    // A field every member holds in the payload is read where the member the union holds keeps it.
    const union =
      holder !== undefined
        ? cx.tables.typing.lower(this.deref(cx, holder))
        : undefined;
    if (
      union !== undefined &&
      this.record(cx, union)?.kind === "union" &&
      (!this.sharedPlace(cx, union, e.name) ||
        (!this.readAsStored(cx, e.object) &&
          this.places(cx).nullable(e.object) === undefined))
    )
      return true;
    return this.unionOnPath(cx, e.object);
  }

  // Whether every member of a union is an object or an instance holding a field as one type.
  sharedPlace(cx: Mut<MoveCx<T, B, I>>, union: Type, name: string): boolean {
    const r = this.record(cx, union);
    if (r?.kind !== "union") return false;
    const members: Type[] = [...r.members];
    let found: Type | undefined = undefined;
    for (const m of members) {
      if (
        typeof m === "string" ||
        (cx.tables.typing.kindOf(m) !== "object" &&
          cx.tables.typing.kindOf(m) !== "class")
      )
        return false;
      const f = cx.tables.typing.field(m, name);
      if (f === undefined || (found !== undefined && f.type !== found))
        return false;
      found = f.type;
    }
    return found !== undefined;
  }

  // Whether a place is read as the type it is stored as, rather than narrowed to some members of
  // its union, which reads a copy laid out as the narrower union.
  readAsStored(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
  ): boolean {
    const local = e.kind === "ident" ? this.localAt(cx, e) : undefined;
    const stored =
      local !== undefined
        ? cx.tables.arenas.localOf(local).type
        : this.storedType(cx, e);
    const read = cx.instance.types.get(e);
    if (stored === undefined || read === undefined) return false;
    // A reference narrowed to some members still points at the whole union, as codegen reads it.
    const held = this.deref(cx, read);
    if (
      !this.readsUnion(cx, held) ||
      (local !== undefined && this.isRef(cx, stored))
    )
      return true;
    const readAs = cx.tables.typing.lower(
      cx.tables.typing.unfold(this.deref(cx, read)),
    );
    return (
      readAs ===
      cx.tables.typing.lower(cx.tables.typing.unfold(this.deref(cx, stored)))
    );
  }

  // Whether a `!` that isn't redundant, or an `as` narrowing a union, copies what it gives out
  // of the place it reads, as a wrapper converting its operand always does. An unwrap reads in
  // place one member of a place that isn't converted or narrowed to several members, as codegen
  // lays the member out in the union's payload.
  unwrapsCopy(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
  ): boolean {
    if (e.kind === "nonNull" && !this.bangOnValue(cx, e))
      return this.unwrapCopies(cx, e, e.expr);
    if (
      e.kind === "as" &&
      narrowsUnion(cx.tables.typing, cx.instance, this.coercions, e)
    )
      return this.unwrapCopies(cx, e, e.expr);
    if (e.kind !== "as" && e.kind !== "satisfies") return false;
    const given = cx.instance.types.get(e);
    if (given === undefined || this.isRef(cx, given)) return false;
    return !this.places(cx).unchanged(e);
  }
  unwrapCopies(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    from: Ref<Expr>,
  ): boolean {
    const given = cx.instance.types.get(e);
    if (given === undefined || this.isRef(cx, given)) return false;
    const operand = this.places(cx).seenThrough(from);
    const read = cx.instance.types.get(operand);
    const local =
      operand.kind === "ident" ? this.localAt(cx, operand) : undefined;
    const stored =
      local !== undefined
        ? cx.tables.arenas.localOf(local).type
        : this.storedType(cx, operand);
    if (
      this.coercions.get(from.id) !== undefined ||
      read === undefined ||
      stored === undefined
    )
      return true;
    const whole = cx.tables.typing.lower(
      cx.tables.typing.unfold(this.deref(cx, stored)),
    );
    const seen = this.deref(cx, read);
    if (
      this.readsUnion(cx, seen) &&
      cx.tables.typing.lower(this.deref(cx, read)) !== whole
    )
      return true;
    const held = this.deref(cx, stored);
    return (
      !this.holdsMember(cx, held, given) ||
      (e.kind === "as" && cx.tables.typing.othersFit(held, given))
    );
  }

  // Whether a place stored as a `whole` union keeps a `given` as one of its members, where
  // codegen finds it in the payload or in a member's block.
  holdsMember(cx: Mut<MoveCx<T, B, I>>, whole: Type, given: Type): boolean {
    const lowered = cx.tables.typing.lower(cx.tables.typing.unfold(whole));
    const r = this.record(cx, lowered);
    if (r?.kind !== "union" || this.isUnion(cx, given)) return false;
    const want = cx.tables.typing.lower(cx.tables.typing.unfold(given));
    const members: Type[] = [...r.members];
    for (const m of members) {
      const opened = cx.tables.typing.lower(cx.tables.typing.unfold(m));
      if (opened === want) return true;
      const of = this.record(cx, opened);
      if (of?.kind === "union" && of.members.some((n) => n === want))
        return true;
    }
    return false;
  }

  // Whether a `!` meets a value that can't be empty, so it is that value: read from the types,
  // since a statement checked as a copy may not carry the checker's redundant mark.
  bangOnValue(cx: Ref<MoveCx<T, B, I>>, e: Ref<Expr>): boolean {
    if (e.kind !== "nonNull") return false;
    if (redundantBang(e)) return true;
    const given = cx.instance.types.get(e.expr);
    return (
      given === undefined || !cx.tables.typing.isOption(this.deref(cx, given))
    );
  }

  // The type a place is stored as, where an instance knows it: a field read through a type
  // parameter has its concrete type's field type, as codegen lays it out.
  storedType(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
  ): Type | undefined {
    if (e.kind !== "member") return cx.instance.types.get(e);
    const holder = this.storedType(cx, e.object);
    if (holder === undefined) return cx.instance.types.get(e);
    const held = this.deref(cx, holder);
    if (typeof held === "string") return cx.instance.types.get(e);
    const concrete = cx.tables.typing.lower(held);
    if (typeof concrete === "string") return cx.instance.types.get(e);
    const kind = cx.tables.typing.kindOf(concrete);
    if (kind === "param") return cx.instance.types.get(e);
    // A field holding a union, narrowed to one member, keeps the member's field as that member
    // declares it, as a narrowed variable does.
    const member = kind === "union" ? this.memberRead(cx, e.object) : concrete;
    if (member === undefined || typeof member === "string")
      return cx.instance.types.get(e);
    return (
      cx.tables.typing.field(member, e.name)?.type ?? cx.instance.types.get(e)
    );
  }

  // The object or class a place holding a union is read as, once a check narrowed it to that.
  memberRead(cx: Mut<MoveCx<T, B, I>>, e: Ref<Expr>): Type | undefined {
    const read = cx.instance.types.get(e);
    if (read === undefined) return undefined;
    const member = cx.tables.typing.lower(this.deref(cx, read));
    if (typeof member === "string") return undefined;
    const kind = cx.tables.typing.kindOf(member);
    return kind === "object" || kind === "class" ? member : undefined;
  }

  // The type a path's value has in this instance. A field, or a tuple's element, read through a
  // type parameter has its bound's type, and what the parameter stands for may hold a wider value
  // there, or an instance of a class; so does everything read out of that in turn.
  actual(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
  ): Type | undefined {
    const read = cx.instance.types.get(e);
    const unwrapped = unwrapTransparent(e);
    if (unwrapped !== undefined) {
      const given = cx.instance.types.get(unwrapped);
      const inner = this.actual(cx, unwrapped);
      // A conversion makes a value of the type read.
      if (
        inner === undefined ||
        read === undefined ||
        this.coercions.has(unwrapped.id)
      )
        return read;
      // Anything else names the type of the same value again, or the one of several it holds.
      if (inner !== given) return this.narrowedTo(cx, inner, read);
      return given !== read && this.isParam(cx, this.deref(cx, inner))
        ? inner
        : read;
    }
    if (e.kind !== "member") return read;
    const given = cx.instance.types.get(e.object);
    const holder = this.actual(cx, e.object);
    if (holder === undefined || given === undefined) return read;
    const through = this.deref(cx, given);
    // Only a type parameter, or what was read out of one, differs from what is written.
    if (holder === given && !this.isParam(cx, through)) return read;
    const held = this.deref(cx, holder);
    const concrete =
      typeof held === "string" ? held : cx.tables.typing.lower(held);
    const kind = this.record(cx, concrete)?.kind;
    const found =
      kind === "object" || kind === "class"
        ? cx.tables.typing.field(concrete as ObjectType, e.name)?.type
        : undefined;
    if (found === undefined || read === undefined) return read;
    // A check that saw the type the field is stored as left the one member it is read as.
    if (this.places(cx).inPayload(e)) return read;
    return this.narrowedTo(cx, found, read);
  }

  isParam(cx: Ref<MoveCx<T, B, I>>, t: Type): boolean {
    return typeof t !== "string" && cx.tables.typing.kindOf(t) === "param";
  }

  // What a place holding one of several types holds where a check, a `!` or an `as` narrowed its
  // read to `read`: the member that fits it, and of several that do, one with a disposer.
  narrowedTo(cx: Mut<MoveCx<T, B, I>>, found: Type, read: Type): Type {
    const low = cx.tables.typing.lower(found);
    const want = cx.tables.typing.lower(read);
    if (!this.isUnion(cx, low) || this.isUnion(cx, want)) return found;
    const members: Type[] = [...cx.tables.typing.rec(low as UnionType).members];
    let held: Type | undefined = undefined;
    for (const m of members) {
      if (m === "null" || !cx.tables.typing.fits(m, want)) continue;
      if (held === undefined || cx.tables.typing.disposable(m)) held = m;
    }
    return held ?? found;
  }

  // A returned reference may point only into what its lifetime ties it to: a parameter's
  // borrow, or `this`, never this function's own values.
  /** @throws {CompileError} */
  returned(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>, e: Ref<Expr>): void {
    let origins: Origin[] = [];
    for (const o of this.origins) origins.push(o);
    this.outlives(cx, e, origins, true);
  }

  // A yielded reference outlives the `yield`, kept by the caller while the generator moves on, so
  // it may point only into what the generator borrows: its reference parameters, or `this`.
  /** @throws {CompileError} */
  yielded(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>, e: Ref<Expr>): void {
    let origins: Origin[] = [];
    for (const o of this.origins) origins.push(o);
    this.outlives(cx, e, origins, true, true);
    this.giveOut(cx, e);
  }

  // The caller may keep a yielded shared reference past the next resume, so what it points into stays
  // lent for the rest of the body. It lets go of a mutable one first, as `resuming` checks, but may
  // change what that refers to until then, so nothing used after the `yield` may borrow it.
  /** @throws {CompileError} */
  private giveOut(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
  ): void {
    const type = this.coercions.get(e.id) ?? cx.instance.types.get(e)!;
    if (this.state === null || !cx.tables.typing.holdsRef(type)) return;
    const holder = this.temporaryHolder(cx, SYNTHETIC * 6 + e.id, type);
    if (cx.tables.typing.holdsMut(type)) {
      const before = join(this.state, null);
      this.gathering = true;
      try {
        this.hold(cx, holder, e);
      } finally {
        this.gathering = false;
      }
      this.state = before;
      return;
    }
    const given = this.lentBy(cx, holder, e, false);
    if (this.state === null) return;
    let i: usize = 0;
    for (const lent of given) {
      if (lent.place.startsWith("param ")) continue;
      this.state.loans.set(-((SYNTHETIC + e.id * GIVEN + i) as f64), {
        place: lent.place,
        mutable: false,
        start: e.start,
        end: e.end,
        holders: new Set<LocalId>(),
        yielded: true,
      });
      i++;
    }
  }

  // What a body stores into `this` outlives the call, so it may point only into parameters.
  /** @throws {CompileError} */
  stored(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>, e: Ref<Expr>): void {
    let params: Origin[] = [];
    for (let i: usize = 0; i < cx.f.params.length; i++) params.push(i);
    this.outlives(cx, e, params, false);
    this.givenPastDrops(cx, e, 0);
  }

  // A value leaving the body, returned or else stored in `this`, may point only into what
  // `allowed` says outlives it.
  /** @throws {CompileError} */
  outlives(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    allowed: Origin[],
    returning: boolean,
    yielding = false,
  ): void {
    const type = this.coercions.get(e.id) ?? cx.instance.types.get(e)!;
    if (!cx.tables.typing.holdsRef(type)) return;
    this.leaving = true;
    const places = this.pointsInto(cx, e);
    this.leaving = false;
    for (const place of places) {
      if (
        place === TEMPORARY ||
        place.startsWith(MATCH_TEMP) ||
        place.startsWith(COPY)
      ) {
        throw catalogued(
          "E0204",
          yielding
            ? "moves.yieldTemporary"
            : returning
              ? "moves.returnTemporary"
              : "moves.storeTemporary",
          [],
          e.start,
          e.end,
        );
      }
      let param: usize | undefined = undefined;
      if (place.startsWith("param ")) {
        const n = parseInt(place.slice(6));
        if (n !== undefined) param = n as usize;
      }
      if (
        param !== undefined
          ? allowed.includes(param)
          : place.startsWith("this") && allowed.includes("this")
      )
        continue;
      let shown: string[] = [];
      for (const o of allowed)
        shown.push(o === "this" ? "'this'" : `'${this.paramName(cx, o)}'`);
      const what =
        param !== undefined
          ? this.paramName(cx, param)
          : place.startsWith("this")
            ? this.pathOf(cx, place)
            : undefined;
      if (what === undefined)
        throw catalogued(
          "E0209",
          yielding
            ? "moves.yieldLocal"
            : returning
              ? "moves.returnLocal"
              : "moves.storeLocal",
          [this.pathOf(cx, place)],
          e.start,
          e.end,
        );
      const key = `${yielding ? "moves.yieldedPointsInto" : returning ? "moves.returnedPointsInto" : "moves.storedPointsInto"}${shown.length > 0 ? "" : "Nothing"}`;
      throw catalogued(
        "E0209",
        key,
        [what!, shown.join(" or ")],
        e.start,
        e.end,
      );
    }
  }

  // The type a value of `type` is checked as where it meets `as`: a reference met as an Option of
  // one is that reference, so a copy kept in the Option is still found.
  metAs(cx: Ref<MoveCx<T, B, I>>, type: Type, as: Type | undefined): Type {
    const option =
      as !== undefined && this.isRef(cx, type)
        ? cx.tables.typing.optionRef(as)
        : undefined;
    return option ?? as ?? type;
  }

  // The places a reference value points into: places it borrows where they live, what the
  // reference variables it reads through hold, what calls' results borrow, or a temporary.
  pointsInto(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    given: Ref<Expr>,
    kept = true,
  ): string[] {
    let pointsAs = this.coercionOf(cx, given);
    // An array only read for its elements, not `kept`, is done with by then: they are what is lent.
    const own = cx.instance.types.get(given);
    if (
      !kept &&
      pointsAs !== undefined &&
      own !== undefined &&
      !this.isRef(cx, own)
    )
      pointsAs = this.deref(cx, pointsAs);
    // Codegen may read a wrapped value as what its wrappers hand over, never as the wrapper.
    if (this.leaving && kept) {
      const handed = this.places(cx).handedOver(given).id;
      this.lasting.add(given.id);
      this.lasting.add(handed);
    }
    let out = this.pointsFrom(cx, given, pointsAs);
    if (this.copiesRead(cx, given, pointsAs)) out.push(TEMPORARY);
    return out;
  }

  // `pointsInto` of a value taken out of its wrappers, which `pointsAs` was met as.
  pointsFrom(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    pointsAs: Type | undefined,
  ): string[] {
    const inner = unwrapTransparent(e);
    if (inner !== undefined && this.unwraps(cx, e))
      return this.pointsFrom(cx, inner, pointsAs);
    if (e.kind === "assign" && e.op === "=") {
      const t = cx.instance.types.get(e.target);
      let out: string[] = !this.repointed(cx, e.target)
        ? this.pointsFrom(cx, e.target, pointsAs)
        : [];
      if (cx.tables.typing.holdsRef(t ?? "void"))
        for (const p of this.pointsInto(cx, e.value)) out.push(p);
      return out;
    }
    if (e.kind === "conditional") {
      let out: string[] = this.choiceLent(cx, e, pointsAs) ? [] : [TEMPORARY];
      if (cx.instance.types.has(e.then))
        for (const p of this.pointsInto(cx, e.then)) out.push(p);
      if (cx.instance.types.has(e.else))
        for (const p of this.pointsInto(cx, e.else)) out.push(p);
      return out;
    }
    if (e.kind === "binary" && this.choosing(cx, e)) {
      let out = this.pointsInto(cx, e.left);
      for (const p of this.pointsInto(cx, e.right)) out.push(p);
      return out;
    }
    // A closure points at what it borrows, and wherever what it holds points.
    if (
      e.kind === "arrow" ||
      (cx.instance.envs !== undefined && cx.instance.envs.has(e))
    ) {
      let out: string[] = [];
      for (const c of this.captured(cx, e)) {
        if (!c.held) out.push(c.place);
        else if (
          c.from !== undefined &&
          cx.tables.typing.holdsRef(cx.tables.arenas.localOf(c.from).type)
        )
          for (const p of this.heldBy(cx, c.from)) out.push(p);
      }
      return out;
    }
    const popped: Ref<Expr> = readFrom(e);
    if (
      popped.kind === "call" &&
      popped.callee.kind === "member" &&
      this.pops(cx, popped)
    ) {
      const root = this.rootLocal(cx, popped.callee.object);
      let out: string[] =
        this.key(cx, popped.callee.object) === undefined
          ? this.pointsInto(cx, popped.callee.object, false)
          : root !== undefined &&
              cx.tables.typing.holdsRef(cx.tables.arenas.localOf(root).type)
            ? this.heldBy(cx, root)
            : [];
      if (ARRAY_CALLBACKS.has(popped.callee.name)) {
        if (this.lendsElements(cx, popped.callee.object)) {
          if (this.key(cx, popped.callee.object) === undefined)
            out.push(TEMPORARY);
          else
            for (const q of this.within(cx, popped.callee.object)) out.push(q);
        }
        for (const a of popped.args)
          if (
            a.kind === "arrow" ||
            cx.tables.typing.holdsRef(cx.instance.types.get(a) ?? "void")
          )
            for (const q of this.pointsInto(cx, a)) out.push(q);
        return out;
      }
      for (let i = given(popped.callee.name); i < popped.args.length; i++)
        if (popped.args[i]!.kind !== "spread")
          for (const q of this.pointsInto(
            cx,
            popped.args[i]!,
            popped.callee.name !== "concat",
          ))
            out.push(q);
      return out;
    }
    // A copy of a value points where the value does: a reference's copy is the reference itself.
    if (
      e.kind === "call" &&
      e.callee.kind === "member" &&
      e.callee.name === "clone" &&
      e.args.length === 0 &&
      !cx.instance.calls.has(e) &&
      cx.instance.types.get(e) === cx.instance.types.get(e.callee.object)
    )
      return this.pointsInto(cx, e.callee.object);
    const instance = cx.instance;
    const from = instance.borrowsFrom.get(e);
    if (from !== undefined) {
      let out: string[] = [];
      for (const s of from) {
        if (this.leaving) {
          const sHanded = this.places(cx).handedOver(s).id;
          this.lasting.add(s.id);
          this.lasting.add(sHanded);
        }
        const met = this.coercionOf(cx, s);
        const t = this.metAs(cx, cx.instance.types.get(s)!, met);
        if (
          this.isRef(cx, t) ||
          (cx.tables.typing.holdsRef(t) && this.key(cx, s) === undefined)
        ) {
          for (const p of this.pointsInto(cx, s)) out.push(p);
          if (!this.isRef(cx, t) && this.sourceTemporary(cx, e, s))
            out.push(TEMPORARY);
        } else if (this.key(cx, s) !== undefined && !this.throughUnion(cx, s))
          for (const p of this.within(cx, s)) out.push(p);
        else {
          // A receiver read through a reference a call gives is lent where that reference points.
          const returned = this.throughUnion(cx, s)
            ? undefined
            : this.returnedBase(cx, s);
          if (returned !== undefined) for (const p of returned) out.push(p);
          else out.push(TEMPORARY);
        }
      }
      return out;
    }
    const type = cx.instance.types.get(e)!;
    const to = this.metAs(cx, type, pointsAs);
    if (!this.isRef(cx, to)) {
      // A value holding references points wherever its parts, or the value it copies, do.
      if (!cx.tables.typing.holdsRef(to)) return [];
      if (e.kind === "object") {
        let out: string[] = [];
        for (const p of e.props) {
          if (p.kind === "property")
            for (const q of this.pointsInto(cx, p.value)) out.push(q);
          if (p.kind !== "shorthand") continue;
          const local = cx.instance.locals.getById(p.id);
          if (local === undefined) continue;
          const type = cx.tables.arenas.localOf(local).type;
          // Meeting a union, the literal's own type is the member it went into.
          const shape = this.isUnion(cx, to) ? cx.instance.types.get(e)! : to;
          const field =
            typeof shape !== "string"
              ? cx.tables.typing.field(shape, p.name)
              : undefined;
          if (
            field !== undefined &&
            this.isRef(cx, field.type) &&
            !this.isRef(cx, type)
          )
            out.push(String(cx.tables.arenas.localOf(local).id));
          for (const q of this.heldBy(cx, local)) out.push(q);
        }
        return out;
      }
      if (e.kind === "array") {
        let out: string[] = [];
        for (const x of e.elements)
          if (x !== undefined)
            for (const q of this.pointsInto(
              cx,
              x.kind === "spread" ? x.value : x,
              x.kind !== "spread",
            ))
              out.push(q);
        return out;
      }
      const root = this.rootLocal(cx, e);
      if (root === undefined) return this.pointsTemporary(cx, e, false);
      if (!cx.tables.typing.holdsRef(cx.tables.arenas.localOf(root).type))
        return [];
      if (this.leaving) this.lasts(root);
      return this.heldBy(cx, root);
    }
    if (!this.inPlace(cx, e, to)) {
      const returned = this.throughReturned(cx, e, to);
      return returned !== undefined ? returned : [TEMPORARY];
    }
    let out = this.within(cx, e);
    // `within` gives what a variable keeping a reference holds, not the variable.
    const at = this.places(cx).seenThrough(e);
    if (at.kind === "ident" && this.lentWhole(cx, at, to)) {
      const place = this.key(cx, at);
      if (place !== undefined) out.push(place);
    }
    return out;
  }

  // Where a field or element read through a reference a call gives lives: where that reference
  // points, as Rust has it. A read through a union, or one met as another type, is a copy, and a
  // field of a value a call gives owned is a temporary.
  throughReturned(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    to: RefType,
  ): string[] | undefined {
    return this.sameReferent(cx, e, to) ? this.returnedBase(cx, e) : undefined;
  }

  // The places a reference a call gives points into, reached from a read of a field or an
  // element of what it refers to.
  returnedBase(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
  ): string[] | undefined {
    if (e.kind === "call")
      return this.isRef(cx, cx.instance.types.get(e)!)
        ? this.pointsInto(cx, e)
        : undefined;
    if (e.kind === "ident") return this.constInPlace(cx, e) ? [] : undefined;
    if (e.kind === "member")
      return e.optional || cx.instance.calls.has(e)
        ? undefined
        : this.returnedBase(cx, e.object);
    if (e.kind === "index")
      return e.optional ? undefined : this.returnedBase(cx, e.object);
    if (e.kind === "nonNull") return this.returnedBase(cx, e.expr);
    return undefined;
  }

  // The places a holder's loans are on, leaving out those inside other holders, whose own
  // loans are held too.
  heldBy(
    cx: Ref<MoveCx<T, B, I>>,
    root: LocalId,
    apart: f64 | undefined = undefined,
  ): string[] {
    let refs = new Set<string>();
    for (const l of cx.instance.locals.values()) {
      const local = cx.tables.arenas.localOf(l);
      if (
        this.isRef(cx, local.type) ||
        cx.tables.typing.optionRef(local.type) !== undefined
      )
        refs.add(String(local.id));
    }
    let out: string[] = [];
    if (this.state === null) return out;
    for (const [at, l] of this.state.loans)
      if (
        at !== apart &&
        l.holders.has(root) &&
        !l.place.startsWith(RESUMED) &&
        (!refs.has(l.place.split(".")[0]!) || this.wholeLoans.has(l.start))
      )
        out.push(l.place);
    return out;
  }

  // The loan a loop's variable holds on its temporary iterable, where `e` reads a reference kept
  // in a field or an element of the loop's element as the reference it is, or reads through one.
  // No value holds a reference into itself, so that one points where the element's others do,
  // not into the iterable.
  private loopLoanApart(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    root: LocalId,
    copiedBinding = false,
  ): f64 | undefined {
    // A variable that is a value of its own, as a Map's entry is, holds what its fields do.
    if (
      !this.isRef(cx, cx.tables.arenas.localOf(root).type) ||
      this.state === null
    )
      return undefined;
    let key: f64 | undefined = undefined;
    for (const [at, loan] of this.state.loans) {
      if (loan.place !== TEMPORARY || !loan.holders.has(root)) continue;
      if (loan.indirect !== undefined && loan.indirect.has(root)) continue;
      if (key !== undefined) return undefined;
      key = at;
    }
    if (key === undefined) return undefined;
    if (copiedBinding) return key;
    if (this.throughKept(cx, e)) return key;
    const kept = this.keptRef(cx, e);
    if (kept === undefined) return undefined;
    // Met as a reference to something holding references, it would be lent where it is kept.
    const met = this.coercionOf(cx, e);
    const copied =
      met === undefined ||
      met === kept ||
      !this.isRef(cx, met) ||
      !cx.tables.typing.holdsRef(this.deref(cx, met));
    return copied ? key : undefined;
  }

  // The reference a field or an element is kept as, where `e` reads one.
  private keptRef(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
  ): Type | undefined {
    if (e.kind === "nonNull") return this.keptRef(cx, e.expr);
    if (e.kind !== "member" && e.kind !== "index") return undefined;
    if (e.optional || cx.instance.calls.has(e)) return undefined;
    const within = cx.instance.types.get(e.object);
    if (within === undefined) return undefined;
    const holder = cx.tables.typing.lower(this.deref(cx, within));
    if (typeof holder === "string") return undefined;
    const r = cx.tables.typing.rec(holder);
    let kept: Type | undefined = undefined;
    if (e.kind === "index") {
      if (r.kind === "array" || r.kind === "fixed") kept = r.element;
    } else if (r.kind === "object" || r.kind === "class")
      kept = cx.tables.typing.field(holder, e.name)?.type;
    return kept !== undefined && this.isRef(cx, kept) ? kept : undefined;
  }

  // Whether a path reads on from a reference a field or an element is kept as.
  private throughKept(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
  ): boolean {
    if (e.kind === "nonNull") return this.throughKept(cx, e.expr);
    if (e.kind !== "member" && e.kind !== "index") return false;
    if (cx.instance.calls.has(e)) return false;
    const kept = this.keptRef(cx, e.object);
    return kept !== undefined || this.throughKept(cx, e.object);
  }

  // Where a place lives: itself, or, reached through a reference variable, what that holds; a
  // reference read out of a value holding references points where that value's loans are.
  within(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>, e: Ref<Expr>): string[] {
    const root = this.rootLocal(cx, e);
    if (root === undefined) {
      const key = this.key(cx, e);
      if (key !== undefined) return [key];
      // Read out of a temporary, it points where the temporary did, or at the temporary itself.
      const through = this.pointsTemporary(cx, e, false);
      return through.length > 0 ? through : [TEMPORARY];
    }
    const type = cx.tables.arenas.localOf(root).type;
    if (!(
      this.isRef(cx, type) ||
      cx.tables.typing.optionRef(type) !== undefined ||
      (this.isRef(cx, cx.instance.types.get(e)!) &&
        cx.tables.typing.holdsRef(type))
    ))
      return [this.key(cx, e)!];
    if (this.leaving) this.lasts(root);
    const apart = this.loopLoanApart(cx, e, root);
    const held = this.heldBy(cx, root, apart);
    return this.inBuffer(cx, e)
      ? held.filter((p) => !p.startsWith(MATCHED))
      : held;
  }

  paramName(cx: Ref<MoveCx<T, B, I>>, i: usize): string {
    return cx.f.params[i]!.pattern.kind === "ident"
      ? identName(cx.f.params[i]!.pattern)
      : `parameter ${i + 1}`;
  }

  // A holder given a new value lets go of what it held and holds what the value does, which
  // may be read from the holder itself, so the new holds are gathered first.
  /** @throws {CompileError} */
  rehold(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    local: LocalId,
    e: Ref<Expr>,
  ): void {
    if (this.state === null) return;
    const was = cx.tables.arenas.localOf(local);
    const id = was.id;
    const gathering = cx.tables.arenas.addLocal({
      name: was.name,
      type: was.type,
      mutable: was.mutable,
      param: was.param,
      id: SYNTHETIC * 2 + id,
    }).localId;
    this.hold(cx, gathering, e);
    this.release(cx, local);
    const lent = this.lentTo.get(gathering);
    if (lent !== undefined) this.lentNow(local, [...lent]);
    const pointee = this.pointers.get(gathering);
    if (pointee !== undefined) this.pointers.set(local, pointee);
    if (this.state === null) return;
    let gathered: f64[] = [];
    for (const [at, loan] of this.state.loans)
      if (loan.holders.has(gathering)) gathered.push(at);
    for (const at of gathered) {
      let loan = copyLoan(this.state.loans.get(at)!);
      loan.holders.delete(gathering);
      const wasIndirect =
        loan.indirect !== undefined && loan.indirect.has(gathering);
      if (loan.indirect !== undefined) loan.indirect.delete(gathering);
      // Nothing holds a loan of itself.
      if (loan.place.split(".")[0] === String(id) && loan.holders.size === 0)
        this.state.loans.delete(at);
      else {
        loan.holders.add(local);
        if (wasIndirect) markIndirect(loan, local);
        this.state.loans.set(at, loan);
      }
    }
  }

  // A reference pointed elsewhere, or declared again, lets go of what it held.
  release(this: Mut<this>, cx: Ref<MoveCx<T, B, I>>, holder: LocalId): void {
    if (this.state === null) return;
    let held: f64[] = [];
    for (const [at, loan] of this.state.loans)
      if (loan.holders.has(holder)) held.push(at);
    for (const at of held) {
      let loan = copyLoan(this.state.loans.get(at)!);
      loan.holders.delete(holder);
      if (loan.indirect !== undefined) loan.indirect.delete(holder);
      if (loan.holders.size === 0 && loan.call === undefined)
        this.state.loans.delete(at);
      else this.state.loans.set(at, loan);
    }
  }

  // A loan lasts while one of its holders may still be used, or for its call.
  live(cx: Ref<MoveCx<T, B, I>>, loan: Ref<Loan>, at: usize): boolean {
    if (loan.guard === true) return this.guarding.has(loan.start);
    if (loan.call !== undefined) return true;
    for (const h of loan.holders) {
      if ((this.last.get(h) ?? -1) > (at as f64)) return true;
      if (this.disposers.has(h) && this.undropped(cx, h)) return true;
    }
    return false;
  }

  // Whether only temporaries keep a loan live, each made by an expression this use is written in. That
  // has run, so the use is of what it gave, borrowed when nothing the temporary held forbade it.
  private usedThrough(
    cx: Ref<MoveCx<T, B, I>>,
    loan: Ref<Loan>,
    use: Ref<Spot>,
    at: usize,
  ): boolean {
    if (loan.guard === true || loan.call !== undefined) return false;
    for (const h of loan.holders) {
      if ((this.last.get(h) ?? -1) > (at as f64)) return false;
      if (!this.disposers.has(h) || !this.undropped(cx, h)) continue;
      if (use.node === undefined) return false;
      const nodes = this.temporaryNodes.get(h);
      if (nodes === undefined || !nodes.has(use.node)) return false;
    }
    return true;
  }

  // Whether a loan only what its holders' drops read keeps live allows a use of its place, or of a
  // part of it: they refer to a whole variable or field, which stays where it is as it changes, and
  // not to a part of it that the change may drop.
  private heldWhole(
    cx: Ref<MoveCx<T, B, I>>,
    loan: Ref<Loan>,
    place: string,
    access: Access,
    at: usize,
  ): boolean {
    if (this.disposers.size === 0 || access === "move") return false;
    if (loan.guard === true || loan.call !== undefined) return false;
    if (place !== loan.place && !place.startsWith(`${loan.place}.`))
      return false;
    for (const h of loan.holders)
      if ((this.last.get(h) ?? -1) > (at as f64)) return false;
    // A field changed by itself leaves the rest where it is; an element's array may be copied first.
    const apart =
      !place.slice(loan.place.length as i64).includes("[]") &&
      this.typeAt(cx, place) !== undefined;
    const whole = this.typeAt(cx, apart ? place : loan.place);
    if (whole === undefined) return false;
    const parts = cx.tables.typing.partsOf(whole).slice(1);
    for (const u of parts) {
      if (typeof u === "string") continue;
      const kind = cx.tables.typing.kindOf(u);
      // What one of these holds isn't among the parts.
      if (
        kind === "pointer" ||
        kind === "block" ||
        kind === "shared" ||
        kind === "dyn"
      )
        return false;
    }
    // Reading a place changes nothing the holders refer to.
    if (access === "read" || access === "lend") return true;
    for (const d of this.disposers) {
      // A disposer that changes the place runs before those declared earlier, which must not
      // refer to a part of it either.
      if (
        !loan.holders.has(d) &&
        !(loan.mutable && this.olderThanAll(cx, d, loan.holders))
      )
        continue;
      if (!this.undropped(cx, d)) continue;
      const type = cx.tables.arenas.localOf(d).type;
      for (const u of cx.tables.typing.partsOf(type))
        if (this.isRef(cx, u) && parts.includes(cx.tables.typing.rec(u).to))
          return false;
    }
    return true;
  }

  // Whether `l` was declared before each of `holders` whose drop reads what it holds.
  private olderThanAll(
    cx: Ref<MoveCx<T, B, I>>,
    l: LocalId,
    holders: Ref<Set<LocalId>>,
  ): boolean {
    for (const h of holders)
      if (this.disposers.has(h) && !this.older(cx, l, this.born.get(h) ?? 0, h))
        return false;
    return true;
  }

  // The type of what a place names, when its path is of fields and elements.
  private typeAt(cx: Ref<MoveCx<T, B, I>>, place: string): Type | undefined {
    const root = this.rootOf(place);
    let type: Type | undefined =
      root !== undefined
        ? cx.tables.arenas.localOf(root).type
        : place.startsWith("this.")
          ? cx.f.self?.type
          : undefined;
    for (const part of place.split(".").slice(1)) {
      if (type === undefined) return undefined;
      const held = this.deref(cx, type);
      const r = this.record(cx, held);
      type =
        part === "[]" && r?.kind === "array"
          ? r.element
          : typeof held === "string"
            ? undefined
            : cx.tables.typing.field(held, part)?.type;
    }
    return type === undefined ? undefined : this.deref(cx, type);
  }

  // A value can't be moved out of a field read through a reference, or a shared value every
  // clone of it uses, anywhere along the path `p` reads it through, which `readsFrom` follows past
  // a `!` or a wrapper to the field it reads. A read that `copies` leaves its place whole, so it
  // is held only to what the body's own types say of the fields it is read through.
  /** @throws {CompileError} */
  movedThrough(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Named>,
    p: Ref<Named>,
    type: Type,
    copies: boolean,
  ): void {
    if (p.kind === "shorthand") return;
    if (p.kind !== "member") {
      const from = readsFrom(p);
      if (!copies && from.id !== p.id)
        this.movedThrough(cx, e, from, type, copies);
      return;
    }
    const read = cx.instance.types.get(p.object);
    const holder = this.record(cx, read);
    if (
      holder?.kind === "shared" ||
      (holder?.kind === "ref" && this.record(cx, holder.to)?.kind === "shared")
    ) {
      throw catalogued(
        "E0202",
        "moves.outOfShared",
        [this.text(cx, e), this.text(cx, p.object)],
        e.start,
        e.end,
      );
    }
    if (p.id !== e.id && this.isRef(cx, cx.instance.types.get(p)!)) {
      const info = this.moveFixFor(cx, e, type);
      throw withFixes(
        catalogued(
          "E0202",
          this.hinted(cx, type, "moves.outOfBorrow"),
          [this.text(cx, e), this.text(cx, p)],
          e.start,
          e.end,
        ),
        this.fixesForMove(cx, info),
      );
    }
    // Nor out of an instance with a disposer, which runs on the whole of it.
    const at = copies ? read : this.actual(cx, p.object);
    const written = at !== undefined ? this.deref(cx, at) : undefined;
    const whole =
      written === undefined || copies
        ? written
        : cx.tables.typing.lower(written);
    if (whole !== undefined && cx.tables.typing.disposable(whole)) {
      const name = cx.tables.typing.show(whole);
      const info = this.moveFixFor(cx, e, type);
      const [key, standing] = this.standingFor(
        cx,
        written!,
        at !== read,
        p.object,
      );
      throw withFixes(
        catalogued(
          "E0214",
          `moves.outOfDisposable${key}`,
          [this.text(cx, e), this.text(cx, p.object), name, ...standing],
          e.start,
          e.end,
        ),
        this.fixesForMove(cx, info),
      );
    }
    this.movedThrough(cx, e, p.object, type, copies);
  }

  // What a refusal adds when the type it names is one only this instance has there: what a type
  // parameter stands for, or what a place read through one holds, and the function called, since
  // the body is fine for a type with no disposer. `below` is whether the place is read through one.
  // Gives the suffix of the refusal's key and the arguments it adds.
  standingFor(
    cx: Mut<MoveCx<T, B, I>>,
    written: Type,
    below: boolean,
    place: Ref<Expr>,
  ): [string, string[]] {
    if (this.isParam(cx, written))
      return ["Param", [cx.tables.typing.show(written), cx.f.name]];
    return below || this.replaced(cx, written)
      ? ["Place", [this.text(cx, place), cx.f.name]]
      : ["", []];
  }

  // Whether a type is written with a type parameter an instance reads as another type: a generic
  // class keeps its name whatever its own parameters stand for.
  replaced(cx: Mut<MoveCx<T, B, I>>, t: Type): boolean {
    if (
      !cx.tables.typing.holdsPart(
        t,
        (u) => cx.tables.typing.kindOf(u) === "param",
      )
    )
      return false;
    const here = cx.tables.typing.lower(t);
    return cx.tables.typing.show(t) !== cx.tables.typing.show(here);
  }

  // The instance with a disposer that converting a value to a type holding something never copied
  // would take apart: its fields would be kept in place of it, so nothing would drop the whole of
  // it, which is what its disposer runs on.
  apart(cx: Mut<MoveCx<T, B, I>>, from: Type, to: Type): Type | undefined {
    if (from === to) return undefined;
    const source = this.record(cx, from)?.kind;
    const target = this.record(cx, to)?.kind;
    // A union's member goes to the member of the other union it is, or to one it fits.
    if (source === "union") {
      const members: Type[] = [
        ...cx.tables.typing.rec(from as UnionType).members,
      ];
      for (const m of members) {
        const found = this.apart(cx, m, to);
        if (found !== undefined) return found;
      }
      return undefined;
    }
    if (target === "union") {
      const into = cx.tables.typing.membersFor(from, to as UnionType);
      for (const t of into) {
        const found = this.apart(cx, from, t);
        if (found !== undefined) return found;
      }
      return undefined;
    }
    if (target !== "object" || (source !== "object" && source !== "class"))
      return undefined;
    if (cx.tables.typing.disposable(from)) return from;
    const fields: Field[] = [...cx.tables.typing.rec(to as ObjectType).fields];
    for (const f of fields) {
      const held = cx.tables.typing.field(from as ObjectType, f.name)?.type;
      const found =
        held !== undefined ? this.apart(cx, held, f.type) : undefined;
      if (found !== undefined) return found;
    }
    return undefined;
  }

  // Refuses converting `e` to a type that keeps fields of an instance with a disposer in place of
  // the instance, which its disposer runs on the whole of. Reading it as the type it has here is
  // such a conversion where a type parameter stands for a type holding more, and `to`, when there
  // is one, is the type it is converted to after that.
  /** @throws {CompileError} */
  keptWhole(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    to: Type | undefined,
  ): void {
    const read = cx.instance.types.get(e);
    if (read === undefined) return;
    const written = this.actual(cx, e) ?? read;
    // A read that copies leaves the value it is read from whole. One that moves empties a place,
    // and takes what is never copied out of a value held in no variable, the rest of which is then
    // dropped without it. Anything else read out of such a value is a copy of part of it.
    const low = cx.tables.typing.lower(read);
    const moves =
      !cx.tables.typing.isCopy(read) &&
      (this.emptying.has(e.id) ||
        (!this.copied.has(e.id) && cx.tables.typing.holdsMoveOnly(low)));
    if (written !== read && moves) {
      this.takenApart(cx, e, written, read);
      const from = cx.tables.typing.lower(written);
      const into = cx.tables.typing.lower(read);
      const left = this.leftBehind(cx, from, into);
      if (left !== undefined) {
        throw catalogued(
          "E0801",
          "moves.leftBehind",
          [
            this.text(cx, e),
            cx.tables.typing.show(from),
            cx.f.name,
            cx.tables.typing.show(read),
            left!,
          ],
          e.start,
          e.end,
        );
      }
    }
    // A type that copies takes copies, and the value it is read from is dropped whole. So is one
    // a copy of part of it goes into.
    if (
      to !== undefined &&
      cx.tables.typing.holdsMoveOnly(to) &&
      (moves || written === read)
    )
      this.takenApart(cx, e, written, to);
  }

  // Refuses a call or getter read as a type that keeps fields of an instance with a disposer out of
  // what the function called gives, as `keptWhole` refuses converting one: through a type parameter
  // standing for a callback or a class, that may be more than the call is declared to give.
  /** @throws {CompileError} */
  resultWhole(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>, e: Ref<Expr>): void {
    if (e.kind !== "call" && e.kind !== "member") return;
    const target = cx.instance.calls.get(e);
    const read = cx.instance.types.get(e);
    if (target === undefined || read === undefined) return;
    const gives = cx.tables.arenas.instanceOf(target).returns;
    if (gives === read) return;
    const low = cx.tables.typing.lower(read);
    if (cx.tables.typing.holdsMoveOnly(low))
      this.takenApart(cx, e, gives, read);
  }

  // Whether what is read out of `e` is in a copy codegen makes in new blocks. A field with no one
  // place is no fault of the program's here: whatever needs the place reports it.
  private inRemade(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
  ): boolean {
    let faults = new PlaceFaults();
    return new Places(
      cx.tables.typing,
      cx.tables.arenas,
      cx.instance,
      false,
      faults,
    ).inRemade(e);
  }

  // Whether a field is lent from its own place, though its holder is read as such a copy.
  private partOfRemade(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
  ): boolean {
    let faults = new PlaceFaults();
    const at = new Places(
      cx.tables.typing,
      cx.tables.arenas,
      cx.instance,
      false,
      faults,
    ).partOfRemade(e, false);
    return at === true;
  }

  // This body's places, read as codegen reads them once the instance's types are lowered.
  places(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>): Places<I> {
    return new Places(
      cx.tables.typing,
      cx.tables.arenas,
      cx.instance,
      false,
      this.placeFaults,
    );
  }

  // Records what handing `e` over does to each expression its value is read through, down to the
  // place it names. A value that is never copied moves out of them all. Any other moves only out
  // of the place `movedOutOf` gives, which codegen asks too before it empties one, and is a copy
  // of what every other holds: of what a `!` or a narrowing `as` unwraps, of a field a check
  // narrowed that is stored as another type than the check saw, and of what is converted to a
  // type keeping only part of it. The expressions under `e` are marked here, so each is asked
  // about once, as part of what it is handed over in.
  handing(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>, e: Ref<Expr>): void {
    if (this.copied.has(e.id) || this.emptying.has(e.id)) return;
    const read = cx.instance.types.get(e);
    if (read === undefined) return;
    const wrapper = isTransparent(e);
    // A value copied bit for bit moves nothing, unless it is read out of something that would.
    if (cx.tables.typing.isCopy(read) && !wrapper) return;
    const low = cx.tables.typing.lower(read);
    if (cx.tables.typing.holdsMoveOnly(low)) return;
    const found = cx.tables.typing.isCopy(read)
      ? undefined
      : this.places(cx).movedOutOf(e);
    // Only a place this check follows has a move recorded on it.
    const from =
      found !== undefined && this.key(cx, found) !== undefined
        ? found.id
        : undefined;
    let at: Ref<Expr> = e;
    while (true) {
      if (at.id === from) this.emptying.add(at.id);
      else this.copied.add(at.id);
      if (!isTransparent(at)) return;
      at = readsFrom(at);
    }
  }

  // The field converting a value to a type with fewer fields leaves out, where it holds something
  // never copied, which the conversion would leave with nothing to drop it. Plain data left
  // behind is dropped where the value was. It follows the conversion as `apart` does.
  leftBehind(
    cx: Mut<MoveCx<T, B, I>>,
    from: Type,
    to: Type,
  ): string | undefined {
    if (from === to) return undefined;
    const source = this.record(cx, from);
    const target = this.record(cx, to);
    if (source?.kind === "union") {
      const members: Type[] = [...source.members];
      for (const m of members) {
        const found = this.leftBehind(cx, m, to);
        if (found !== undefined) return found;
      }
      return undefined;
    }
    if (target?.kind === "union") {
      const into = cx.tables.typing.membersFor(from, to as UnionType);
      return into.length > 0 ? this.leftBehind(cx, from, into[0]!) : undefined;
    }
    if (
      target?.kind !== "object" ||
      (source?.kind !== "object" && source?.kind !== "class")
    )
      return undefined;
    const fields: Field[] =
      source.kind === "class"
        ? cx.tables.typing.allFields(from as ClassType)
        : [...source.fields];
    for (const f of fields) {
      const kept = cx.tables.typing.field(to as ObjectType, f.name)?.type;
      if (kept === undefined && cx.tables.typing.holdsMoveOnly(f.type))
        return f.name;
      const found =
        kept !== undefined ? this.leftBehind(cx, f.type, kept) : undefined;
      if (found !== undefined) return found;
    }
    return undefined;
  }

  /** @throws {CompileError} */
  takenApart(
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    written: Type,
    to: Type,
  ): void {
    // In a generic body's instance, both are read as what the type parameters stand for.
    const from = cx.tables.typing.lower(written);
    const into = cx.tables.typing.lower(to);
    const whole = this.apart(cx, from, into);
    if (whole === undefined) return;
    const name = cx.tables.typing.show(whole);
    const here =
      written !== cx.instance.types.get(e) || this.replaced(cx, written);
    const args = [this.text(cx, e), cx.tables.typing.show(to), name];
    throw here
      ? catalogued(
          "E0214",
          "moves.takenApartIn",
          [...args, cx.tables.typing.show(from), cx.f.name],
          e.start,
          e.end,
        )
      : catalogued("E0214", "moves.takenApart", args, e.start, e.end);
  }

  // Refuses moving `e`, a field read out of a value held in no variable, when a value along the
  // path it is read through has a disposer, which runs on the whole of it. `p` is how far along
  // the path, which `readsFrom` follows link by link, the search has come.
  /** @throws {CompileError} */
  outOfTemporary(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Named>,
    p: Ref<Expr>,
    type: Type,
  ): void {
    // A getter's, a method's or a computed member's value is made where it is read.
    if (
      p.kind === "member" &&
      (cx.instance.calls.has(p) ||
        cx.instance.copiesOut.has(p) ||
        cx.tables.computed.has(p))
    )
      return;
    const from = readsFrom(p);
    if (from.id === p.id) return;
    const written = this.actual(cx, from);
    const whole =
      written !== undefined ? cx.tables.typing.lower(written) : undefined;
    if (whole !== undefined && cx.tables.typing.disposable(whole)) {
      const name = cx.tables.typing.show(whole);
      const below = written !== cx.instance.types.get(from);
      const info = this.moveFixFor(cx, e, type);
      const [key, standing] = this.standingFor(cx, written!, below, from);
      throw withFixes(
        catalogued(
          "E0214",
          `moves.outOfDisposable${key}`,
          [this.text(cx, e), this.text(cx, from), name, ...standing],
          e.start,
          e.end,
        ),
        this.fixesForMove(cx, info),
      );
    }
    this.outOfTemporary(cx, e, from, type);
  }

  // An assignment to `target`, its written target with any redundant `!` taken off.
  /** @throws {CompileError} */
  assignment(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    target: Ref<Expr>,
    consume: Consumer | undefined,
    discarded: boolean,
  ): void {
    if (target.kind === "nonNull" && redundantBang(target)) {
      this.assignment(cx, e, target.expr, consume, discarded);
      return;
    }
    if (e.kind !== "assign") return;
    // The value of `&&=`, `||=` and `??=`, and so the assignment, may not run.
    const short = e.op === "&&=" || e.op === "||=" || e.op === "??=";
    // A dictionary entry `r[k] ??= v` or `r.k ??= v` mutates the backing Map and borrows from it.
    if (e.op === "??=") {
      const bareTarget = bare(target);
      if (
        (bareTarget.kind === "index" || bareTarget.kind === "member") &&
        !bareTarget.optional
      ) {
        const objType = cx.instance.types.get(bareTarget.object);
        const heldObj =
          objType !== undefined && this.isRef(cx, objType)
            ? cx.tables.typing.rec(objType).to
            : objType;
        if (
          heldObj !== undefined &&
          typeof heldObj !== "string" &&
          cx.tables.typing.kindOf(heldObj) === "map" &&
          cx.tables.typing.rec(heldObj as MapType).dict !== undefined
        ) {
          const shownDict = this.text(cx, target);
          const dictAction = `${ASSIGNING}'${shownDict}'`;
          this.expr(cx, bareTarget.object);
          const dictPlace = this.key(cx, bareTarget.object);
          if (bareTarget.kind === "index") {
            if (dictPlace !== undefined) {
              const dictSpot = this.spot(cx, bareTarget.object);
              this.lend(
                cx,
                dictPlace,
                true,
                dictSpot,
                undefined,
                dictAction,
                e.id,
              );
            }
            this.lendCalled(cx, bareTarget.object, dictAction, e.id);
            this.lendReached(cx, bareTarget.object, true, dictAction, e.id);
            this.expr(
              cx,
              bareTarget.index,
              consumer("moves.movedInto", [PLACE, shownDict]),
            );
            this.releaseCallAt(e.id);
          }
          const beforeDict = join(this.state, null);
          if (dictPlace !== undefined) {
            const dictSpot = this.spot(cx, bareTarget.object);
            this.lend(
              cx,
              dictPlace,
              true,
              dictSpot,
              undefined,
              dictAction,
              e.id,
            );
          }
          this.lendCalled(cx, bareTarget.object, dictAction, e.id);
          this.lendReached(cx, bareTarget.object, true, dictAction, e.id);
          this.expr(
            cx,
            e.value,
            consumer("moves.movedInto", [PLACE, shownDict]),
          );
          this.releaseCallAt(e.id);
          this.change(cx, bareTarget.object, e.end);
          if (
            cx.tables.typing.holdsRef(
              this.coercions.get(e.value.id) ?? cx.instance.types.get(e.value)!,
            )
          )
            this.keepOne(cx, bareTarget.object, e.value);
          this.state = join(beforeDict, this.state);
          return;
        }
      }
    }
    // A whole value written through a mutable reference changes everything it points to,
    // and can't keep references there, nor be handed on as well.
    if (
      this.isRef(cx, cx.instance.types.get(target)!) &&
      this.coercions.has(target.id)
    ) {
      this.expr(cx, target);
      const before1 = short ? join(this.state, null) : undefined;
      const shown1 = this.text(cx, target);
      if (e.op !== "=")
        this.lendCalled(cx, target, `${ASSIGNING}'${shown1}'`, e.id);
      this.lendReached(cx, target, true, `${ASSIGNING}'${shown1}'`, e.id);
      this.expr(
        cx,
        e.value,
        consumer("moves.movedIntoPointee", [PLACE, shown1]),
      );
      this.releaseCallAt(e.id);
      this.change(cx, target, e.end);
      if (
        cx.tables.typing.holdsRef(
          this.coercions.get(e.value.id) ?? cx.instance.types.get(e.value)!,
        )
      )
        this.keepOne(cx, target, e.value);
      if (
        e.op !== "??=" &&
        consume !== undefined &&
        !cx.tables.typing.isCopy(cx.instance.types.get(e)!)
      ) {
        throw catalogued(
          "E0201",
          "moves.assignedIntoPointee",
          [this.text(cx, target)],
          e.start,
          e.end,
        );
      }
      if (before1 !== undefined) this.state = join(before1, this.state);
      return;
    }
    const shown3 = this.text(cx, target);
    // A target's indexes run before the value, as in JavaScript.
    if (e.op === "=") this.indexes(cx, target);
    else this.expr(cx, target);
    const before = short ? join(this.state, null) : undefined;
    if (e.op !== "=")
      this.lendCalled(cx, target, `${ASSIGNING}'${shown3}'`, e.id);
    // A place inside a variable is found before the value runs, so a nested function the
    // value calls can't replace the variable from under it.
    const nested =
      cx.instance.envs !== undefined &&
      holdsNode(
        { of: "expr", node: e.value },
        (n) => n.of === "expr" && cx.instance.envs!.has(n.node),
      );
    const root =
      nested && (target.kind === "member" || target.kind === "index")
        ? this.rootPlace(cx, target)
        : undefined;
    const held = root !== undefined ? root.place : undefined;
    const hold = -((target.start as f64) + 0.75);
    if (held !== undefined) {
      const shown2 = this.text(cx, target);
      this.lend(
        cx,
        held,
        false,
        root!.at,
        undefined,
        `${ASSIGNING}'${shown2}'`,
        e.id,
        root!.at.start,
        hold,
      );
    }
    this.lendReached(cx, target, false, `${ASSIGNING}'${shown3}'`, e.id);
    this.expr(cx, e.value, consumer("moves.movedInto", [PLACE, shown3]));
    this.releaseCallAt(e.id);
    // The target changes once the value is ready, after the value's reads.
    this.assign(cx, target, e.end, e.op !== "=");
    const local =
      target.kind === "ident" ? this.localAt(cx, target) : undefined;
    // Pointing a reference elsewhere lets go of what it held; a value holding references
    // given another one to hold adds it.
    if (
      local !== undefined &&
      cx.instance.captures !== undefined &&
      cx.instance.captures.has(local) &&
      this.holding(cx, e.value)
    )
      this.keepOne(cx, target, e.value);
    if (
      local !== undefined &&
      cx.tables.typing.holdsRef(cx.tables.arenas.localOf(local).type)
    )
      this.rehold(cx, local, e.value);
    if (
      e.op === "=" &&
      target.kind === "member" &&
      e.value.kind === "array" &&
      e.value.elements.length === 0
    )
      this.emptied(cx, target.object, target.name);
    // A value given a reference to keep, through a field or a setter, holds it; `this` may
    // only be given what outlives the call.
    if (
      target.kind === "member" &&
      cx.tables.typing.holdsRef(
        this.coercions.get(e.value.id) ?? cx.instance.types.get(e.value)!,
      )
    )
      this.keepOne(cx, target.object, e.value);
    // So does an array given an element to keep, when its elements hold references.
    if (
      target.kind === "index" &&
      cx.tables.typing.holdsRef(cx.instance.types.get(target)!)
    )
      this.keepOne(cx, target.object, e.value);
    // An assignment used as a value hands over what it just stored. A setter keeps what it
    // was given, with nothing left to read or hand on.
    if (
      !discarded &&
      this.state !== null &&
      !cx.tables.typing.isCopy(cx.instance.types.get(e)!) &&
      cx.instance.setters.has(target)
    ) {
      throw catalogued(
        "E0201",
        "moves.setterKeeps",
        [this.text(cx, target)],
        e.start,
        e.end,
      );
    }
    if (
      e.op !== "??=" &&
      consume !== undefined &&
      !cx.tables.typing.isCopy(cx.instance.types.get(e)!) &&
      this.key(cx, target) !== undefined
    )
      this.use(cx, target, consume);
    if (before !== undefined) this.state = join(before, this.state);
    return;
  }

  // A variable whose one field that holds references is emptied holds none.
  private emptied(
    this: Mut<this>,
    cx: Ref<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    name: string,
  ): void {
    if (e.kind !== "ident") return;
    const local = this.localAt(cx, e);
    if (local === undefined) return;
    const type = cx.tables.arenas.localOf(local).type;
    if (typeof type === "string") return;
    if (cx.tables.typing.kindOf(type) !== "class") return;
    const r = this.record(cx, type);
    if (
      r?.kind === "class" &&
      r.base !== undefined &&
      cx.tables.typing.holdsRef(r.base)
    )
      return;
    let kept = false;
    for (const f of cx.tables.typing.fieldsOf(type)) {
      const holds = cx.tables.typing.holdsRef(f.type);
      if (f.name === name) kept = holds && !this.isRef(cx, f.type);
      else if (holds) return;
    }
    if (kept) this.release(cx, local);
  }

  // Lends what the call a place `e` starts at points into, until `releaseCallAt(by)`: an assignment
  // that reads its target first calls it once, and writes there after the value has run.
  /** @throws {CompileError} */
  lendCalled(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    name: string,
    by: usize,
  ): void {
    if (e.kind !== "member" && e.kind !== "index") return;
    const called = startOf(e);
    if (called.kind !== "call") return;
    const at = this.spot(cx, called);
    let idx: { n: usize } = { n: 0 };
    const parts = this.lent(cx, called);
    for (const p of parts) {
      this.free(cx, p.place, p.at, "lend");
      this.lendBorrowDirect(p.place, p.at, name, by, e.end, idx);
    }
    let places: string[] = [];
    this.collectProjectedPoints(cx, e.object, places);
    for (const p of places) this.lendBorrowDirect(p, at, name, by, e.end, idx);
  }

  // Lends what the references a place `e` is found through point at, until `releaseCallAt(by)`:
  // they are followed only once what runs before the place is used is over. `followed` says `e`
  // is itself read through.
  lendReached(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    followed: boolean,
    name: string,
    by: usize,
  ): void {
    const inner = unwrapTransparent(e);
    if (inner !== undefined) {
      this.lendReached(cx, inner, followed, name, by);
      return;
    }
    if (e.kind === "member" || e.kind === "index") {
      const type = cx.instance.types.get(e.object);
      const through =
        type !== undefined &&
        (this.isRef(cx, type) ||
          cx.tables.typing.optionRef(type) !== undefined);
      const read = followed || through || cx.instance.calls.has(e);
      this.lendReached(cx, e.object, read, name, by);
      return;
    }
    let roots: LocalId[] = [];
    if (e.kind === "call")
      // A call in the place runs then too, with whatever it is given.
      walkWhile({ of: "expr", node: e }, (n) => {
        const id =
          n.of === "expr" && n.node.kind === "ident"
            ? cx.instance.locals.getById(n.node.id)
            : undefined;
        if (id !== undefined) roots.push(id);
        return true;
      });
    else if (e.kind === "ident" && followed) {
      const id = this.localAt(cx, e);
      if (id !== undefined) roots.push(id);
    }
    if (roots.length === 0 || this.state === null) return;
    let places: string[] = [];
    for (const loan of this.state.loans.values())
      if (
        !places.includes(loan.place) &&
        roots.some((root) => loan.holders.has(root))
      )
        places.push(loan.place);
    const at = this.spot(cx, e);
    let idx: { n: usize } = { n: 0 };
    for (const p of places)
      this.lendBorrowDirect(p, at, name, by, e.start, idx);
  }

  // An index runs once the array it is into is found, so it may not replace or move it. `called`
  // says a call finding it ran first, as in a read; a plain assignment's calls run after its indexes.
  /** @throws {CompileError} */
  indexIn(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Extract<Expr, { kind: "index" }>>,
    called: boolean,
  ): void {
    if (!runs(cx.instance, e.index)) {
      this.expr(cx, e.index);
      return;
    }
    const name = `${INDEXING}'${this.text(cx, e)}'`;
    this.lendReached(cx, e, false, name, e.id);
    let idx: { n: usize } = { n: 0 };
    // An optional chain reads its array out of an Option.
    const whole = cx.instance.types.get(e.object)!;
    const read = cx.tables.typing.withoutNull(whole);
    const kind = this.record(cx, this.deref(cx, read))?.kind;
    const place = this.key(cx, e);
    const first =
      place === undefined
        ? called
        : this.places(cx).pathStart(e.object) !== undefined;
    if (kind === "array" || kind === "fixed") {
      // The array of a path from a variable is read once the index has run, so only the Option or
      // union the path opens has to stay as it is. Any other path is found before the index, so
      // everything it is read through does.
      const opened =
        this.key(cx, e.object) !== undefined
          ? this.openedOn(cx, e.object)
          : undefined;
      const held = opened ?? (first ? e.object : undefined);
      if (held !== undefined)
        this.lendReadPlaces(cx, held, true, name, e.id, e.end, idx);
    } else if (first) {
      let places: string[] = [];
      this.collectProjectedPoints(cx, e.object, places);
      const at = this.spot(cx, e.object);
      for (const p of places)
        this.lendBorrowDirect(p, at, name, e.id, e.end, idx);
    }
    this.expr(cx, e.index);
    this.releaseCallAt(e.id);
    // The index may have moved the array it is into.
    const at = this.spot(cx, e);
    if (place !== undefined) this.usable(cx, at, place);
  }

  // The first place on a path from a variable that holds an Option or a union the rest of the path
  // reads a member of.
  private openedOn<A extends Lifetime>(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    given: Ref<Expr, A>,
  ): Ref<Expr, A> | undefined {
    const e: Ref<Expr, A> = bare(given);
    if (isTransparent(e)) return this.openedOn(cx, readsFrom(e));
    if (e.kind === "member" || e.kind === "index") {
      const before = this.openedOn(cx, partOf(e));
      if (before !== undefined) return before;
    }
    const local = e.kind === "ident" ? this.localAt(cx, e) : undefined;
    const held =
      local !== undefined
        ? cx.tables.arenas.localOf(local).type
        : (this.storedType(cx, e) ?? cx.instance.types.get(e));
    if (held === undefined) return undefined;
    const whole = this.deref(cx, held);
    return this.readsUnion(cx, whole) ? given : undefined;
  }

  // Changing a place needs it free of loans; a setter changes the object it is called on.
  /** @throws {CompileError} */
  change(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    target: Ref<Expr>,
    at: usize = target.start,
  ): void {
    if (cx.instance.setters.has(target) && target.kind === "member") {
      this.changePlace(cx, target.object, at);
      return;
    }
    this.changePlace(cx, target, at);
  }

  /** @throws {CompileError} */
  changePlace(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    changed: Ref<Expr>,
    at: usize,
  ): void {
    const at2 = this.spot(cx, changed);
    for (const place of this.givenPlaces(cx, changed))
      this.free(cx, place, at2, "change", at);
  }

  // Assigning a place gives it a value again, along with everything inside it, but nothing
  // can be assigned inside a value that has moved, nor while it is lent.
  /** @throws {CompileError} */
  assign(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    target: Ref<Expr>,
    at: usize,
    ran: boolean,
  ): void {
    const place = this.key(cx, target);
    if (place === undefined || cx.instance.setters.has(target)) {
      // One read first, as `+=` reads it, has run what it is found through.
      if (target.kind === "member" && !ran) this.expr(cx, target.object);
      this.change(cx, target, at);
      return;
    }
    this.change(cx, target, at);
    this.clonesNeeded(cx, place, true);
    if (this.state === null) return;
    // The first move of something this place is inside, found before its message is built.
    let found: { moved: string; move: Move } | undefined = undefined;
    for (const [moved, move] of this.state.moves)
      if (found === undefined && place.startsWith(`${moved}.`))
        found = { moved, move: copyMove(move) };
    if (found !== undefined) {
      const { moved, move } = found;
      const note = moveNote(move.note, move.start, move.end);
      const path = this.pathOf(cx, moved);
      let out =
        move.unassigned === true
          ? catalogued(
              "E0205",
              "moves.setBeforeAssigned",
              [path, this.text(cx, target)],
              target.start,
              target.end,
            )
          : catalogued(
              "E0201",
              "moves.assignAfterMove",
              [this.text(cx, target), path],
              target.start,
              target.end,
            );
      out.notes.push(note);
      if (move.unassigned === true) throw out;
      if (move.late !== undefined) out.notes.push(lateNote(move.late!));
      const fixes: Fix[] =
        move.fix !== undefined ? this.fixesForMove(cx, move.fix!) : [];
      throw withFixes(out, fixes);
    }
    if (cx.tables.session.plain !== true && target.kind === "ident") {
      const local = this.localAt(cx, target);
      if (local !== undefined)
        this.recordDropList(cx, `overwrite:${at}`, at, "overwrite", [local]);
    }
    this.revive(cx, place);
  }

  // A way out of a try through its finally, from the state it left in: whichever way control
  // left the try and its catch, their variables are gone. Ways out leaving in a state one
  // already did share that one's check.
  /** @throws {CompileError} */
  finish(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    s: Ref<Stmt>,
    from: Ref<State>,
    ends: Mut<[State, State][]>,
  ): State {
    for (const [start, end] of ends)
      if (same(start, from) && lateAlike(start, from)) return join(end, null);
    if (s.kind !== "try") return join(from, null);
    this.state = join(from, null);
    let gone = this.scopedList(cx, s.block);
    const caught = s.param !== undefined ? this.localAt(cx, s) : undefined;
    if (caught !== undefined) gone.push(caught);
    if (s.handler !== undefined)
      for (const x of this.scopedList(cx, s.handler)) gone.push(x);
    const tail =
      s.handler !== undefined && s.handler.length > 0
        ? s.handler[s.handler.length - 1]!.end
        : s.block.length > 0
          ? s.block[s.block.length - 1]!.end
          : s.start;
    this.dropped(cx, gone, tail);
    this.subjectsRead(cx, s.finalizer!, s.start, tail);
    this.finalizing++;
    this.statements(cx, s.finalizer!);
    this.finalizing--;
    ends.push([join(from, null), join(this.state, null)]);
    return join(this.state, null);
  }

  // Checks that a `finally` reads no borrow of the subject of a match or an `if` between `from` and
  // `to`, which a `return` left and dropped on the way.
  /** @throws {CompileError} */
  private subjectsRead(
    this: Ref<this>,
    cx: Ref<MoveCx<T, B, I>>,
    finalizer: Ref<Stmt[]>,
    from: usize,
    to: usize,
  ): void {
    if (this.state === null) return;
    const within = (l: Ref<Loan>) =>
      l.place.startsWith(MATCH_TEMP) && l.start >= from && l.start < to;
    if (![...this.state.loans.values()].some((l) => within(l))) return;
    const uses = lastUses(cx.tables, finalizer, cx.instance).last;
    for (const loan of this.state.loans.values()) {
      if (!within(loan)) continue;
      const holders = [...loan.holders].filter((h) => uses.has(h));
      if (holders.length === 0) continue;
      const { end, by } = this.subjects.get(loan.place)!;
      throw this.matchedOutlived(
        holders.length > 1 ? "moves.matchedHeldPlural" : "moves.matchedHeld",
        [this.named(cx, holders).join(" and "), by],
        loan.start,
        loan.end,
        end,
        by,
      );
    }
  }

  // A borrow of a fresh match subject, from `start` to `end`, outliving it: the catalog's `key`
  // with `args`, noting where the subject is `dropped`, at the end of the statement `by` names.
  private matchedOutlived(
    key: string,
    args: string[],
    start: usize,
    end: usize,
    dropped: usize,
    by: string,
  ): CompileError {
    let out = catalogued("E0204", key, args, start, end);
    out.notes.push(noted("moves.matchedDropped", [by], dropped, dropped));
    return out;
  }

  // Rejects an arm value whose reference points into a fresh match subject that drops at match end.
  /** @throws {CompileError} */
  private rejectMatchTempValue(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    val: Ref<Expr>,
    subjectPlace: string,
    end: usize,
  ): void {
    const t = this.coercions.get(val.id) ?? cx.instance.types.get(val);
    if (t === undefined || !cx.tables.typing.holdsRef(t)) return;
    if (this.pointsInto(cx, val).includes(subjectPlace)) {
      throw this.matchedOutlived(
        "moves.matchedReturned",
        [],
        val.start,
        val.end,
        end,
        "match",
      );
    }
  }

  /** @throws {CompileError} */
  private rejectMatchTempReturn(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    val: Ref<Expr>,
    armStart: usize,
  ): void {
    if (this.matchTemps.length === 0) return;
    const t = this.coercions.get(val.id) ?? cx.instance.types.get(val);
    if (t === undefined || !cx.tables.typing.holdsRef(t)) return;
    const places = this.pointsInto(cx, val);
    for (let i = this.matchTemps.length; i > 0; i--) {
      // What an `if` around the whole match tests outlives the arm.
      const around: Ref<{ start: usize; by: "match" | "if" }> =
        this.matchTemps[i - 1]!;
      if (around.by === "if" && around.start < armStart) continue;
      const mtPlace = this.matchTemps[i - 1]!.place;
      const mtEnd = this.matchTemps[i - 1]!.end;
      if (places.includes(mtPlace)) {
        throw this.matchedOutlived(
          "moves.matchedReturned",
          [],
          val.start,
          val.end,
          mtEnd,
          this.matchTemps[i - 1]!.by,
        );
      }
    }
  }

  // Ensures no outer holder retains a borrow of a fresh match subject once control leaves the match.
  /** @throws {CompileError} */
  private checkMatchTemp(
    this: Mut<this>,
    cx: Ref<MoveCx<T, B, I>>,
    subjectPlace: string,
    end: usize,
    prune: boolean,
    by: string,
  ): void {
    if (this.state === null) return;
    let deadKeys: f64[] = [];
    for (const [k, loan] of this.state.loans) {
      if (loan.place !== subjectPlace) continue;
      if (this.disposers.size > 0) {
        const read = this.disposedLater(cx, loan, loan.start);
        if (read !== undefined) throw this.subjectRead(cx, loan, read);
      }
      let outside: LocalId[] = [];
      for (const h of loan.holders)
        if ((this.last.get(h) ?? -1) > (end as f64)) outside.push(h);
      if (outside.length > 0) {
        const holders = this.named(cx, outside).join(" and ");
        throw this.matchedOutlived(
          outside.length > 1 ? "moves.matchedHeldPlural" : "moves.matchedHeld",
          [holders, by],
          loan.start,
          loan.end,
          end,
          by,
        );
      }
      if (prune) deadKeys.push(k);
    }
    for (const k of deadKeys) this.state.loans.delete(k);
  }

  // No holder of a reference into a loop's temporary iterable is read once control leaves the
  // loop, by its end, a jump or an error.
  /** @throws {CompileError} */
  loopTempKept(cx: Ref<MoveCx<T, B, I>>, t: Ref<LoopTemp>): void {
    if (this.state === null) return;
    const loan = this.state.loans.get(t.key);
    if (loan === undefined) return;
    if (loan.place !== TEMPORARY) return;
    if (this.disposers.size > 0) {
      const read = this.disposedLater(cx, loan, t.start);
      if (read !== undefined) throw this.temporaryRead(cx, t.at, t.to, read);
    }
    for (const h of loan.holders)
      if (h !== t.each && (this.reads.get(h) ?? -1) >= (t.end as f64))
        throw catalogued(
          "E0204",
          "moves.outlivedTemporary",
          [cx.tables.arenas.localOf(h).name],
          t.at,
          t.to,
        );
  }

  // An error raised here goes to the innermost catch, which runs from this state too, and any
  // `finally` it leaves through.
  // From inside the outermost `within` frames alone, when it is raised on the way out of the others.
  /** @throws {CompileError} */
  raising(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    within: usize = this.frames.length,
  ): void {
    if (within === 0) {
      const end = cx.f.end;
      this.disposed(cx, undefined, end);
      return;
    }
    // A literal being built, a call, an assignment or a `for...of` loop inside the `try` is
    // abandoned by the error, so what it borrowed is free where the error is caught. One the
    // `try` sits inside is still running.
    const i = within - 1;
    const from = this.frames[i]!.start;
    const to = this.frames[i]!.end;
    for (let m = this.matchTemps.length; m > 0; m--) {
      const mtStart = this.matchTemps[m - 1]!.start;
      const mtEnd = this.matchTemps[m - 1]!.end;
      const mtPlace = this.matchTemps[m - 1]!.place;
      const mtBy = this.matchTemps[m - 1]!.by;
      if (mtStart >= from && mtEnd <= to)
        this.checkMatchTemp(cx, mtPlace, mtEnd, false, mtBy);
    }
    for (const t of this.loopTemps)
      if (t.start >= from && t.end <= to) this.loopTempKept(cx, t);
    this.changedByDrops(cx, this.temporariesIn(from, to), to);
    const abandoned = this.abandon(from, to);
    let exitedLoops: LoopTemp[] = [];
    for (const t of this.loopTemps)
      if (t.start >= from && t.end <= to) exitedLoops.push(t.clone());
    const abandonedLoops = this.abandonExitedLoops(exitedLoops);
    if (this.frames[i]!.kind === "catch") {
      const acc = join(this.frames[i]!.acc, this.state);
      this.frames[i]!.acc = acc;
    } else this.note(cx, i, { kind: "raise", acc: null });
    this.takeBack(abandonedLoops);
    this.takeBack(abandoned);
  }

  // Takes out loans held by `for...of` loops that control exits, and puts them back once noted.
  abandonExitedLoops(this: Mut<this>, exited: Ref<LoopTemp[]>): [f64, Loan][] {
    let out: [f64, Loan][] = [];
    if (this.state === null || exited.length === 0) return out;
    let saved = new Set<f64>();
    let dropped: f64[] = [];
    for (const t of exited) {
      for (const [at, loan] of this.state.loans) {
        if (loan.loop === true && Math.floor(at) === (t.at as f64)) {
          if (!saved.has(at)) {
            saved.add(at);
            out.push([at, copyLoan(loan)]);
          }
          dropped.push(at);
        }
      }
    }
    for (const at of dropped) this.state.loans.delete(at);
    let holders = new Set<LocalId>();
    for (const t of exited) {
      const holder = this.loopHolders.get(t.id);
      if (holder !== undefined) holders.add(holder);
    }
    if (holders.size > 0) {
      let remove: f64[] = [];
      let updates: [f64, Loan][] = [];
      for (const [at, loan] of this.state.loans) {
        let changed = false;
        for (const h of holders) if (loan.holders.has(h)) changed = true;
        if (!changed) continue;
        if (!saved.has(at)) {
          saved.add(at);
          out.push([at, copyLoan(loan)]);
        }
        let next = copyLoan(loan);
        for (const h of holders) next.holders.delete(h);
        if (
          next.holders.size === 0 &&
          next.call === undefined &&
          next.yielded !== true
        )
          remove.push(at);
        else updates.push([at, next]);
      }
      for (const at of remove) this.state.loans.delete(at);
      for (const [at, loan] of updates)
        this.state.loans.set(at, copyLoan(loan));
    }
    return out;
  }

  // Takes out what the calls and literals running between `from` and `to` were lent, for a way out
  // that abandons them, and puts it back once that is noted.
  abandon(this: Mut<this>, from: usize, to: usize): [f64, Loan][] {
    let out: [f64, Loan][] = [];
    if (this.state === null) return out;
    for (const [at, loan] of this.state.loans) {
      if (loan.call === undefined || loan.holders.size > 0) continue;
      if (loan.start < from || loan.end > to) continue;
      out.push([at, copyLoan(loan)]);
    }
    for (const [at, _loan] of out) this.state.loans.delete(at);
    return out;
  }

  takeBack(this: Mut<this>, loans: Ref<[f64, Loan][]>): void {
    if (this.state === null) return;
    for (const [at, loan] of loans) this.state.loans.set(at, copyLoan(loan));
  }

  // A task cancelled at an `await`, or a generator dropped at a `yield`, goes no further: it drops
  // what it holds and runs each `finally` around the pause, as a `return` there would, but gives
  // nothing and is never caught. An async generator runs no `finally` then, but at a `yield` it may
  // be ended by the `for await` loop over it, which runs them.
  /** @throws {CompileError} */
  canceling(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    pause: Ref<Pause>,
  ): void {
    if (this.state === null) return;
    let i = this.frames.length;
    if (
      cx.f.async === true &&
      cx.f.generator === true &&
      pause.what !== "yield"
    )
      i = 0;
    // What a `yield` leaves for ends each generator a loop around it owns, which may throw to a
    // `catch` in between.
    const ends = pause.what === "yield" && i > 0;
    while (i > 0 && this.frames[i - 1]!.kind !== "finally") {
      if (ends) this.closed(cx, i);
      i--;
    }
    if (ends && i > 0) this.closed(cx, i);
    if (i === 0) {
      try {
        this.disposed(cx, undefined, pause.end);
      } catch (e) {
        throw leftAt(e, pause);
      }
      return;
    }
    for (const f of this.frames.slice(0, i as i64))
      if ([...f.reads].some((l) => this.reaches(cx, l)))
        this.readsLate =
          f.goesOn || this.readsLate === "goingOn" ? "goingOn" : "ending";
    const from = this.frames[i - 1]!.start;
    const to = this.frames[i - 1]!.end;
    // A value a match or a loop made to read from is dropped too.
    for (const t of this.matchTemps)
      if (t.start >= from && t.end <= to)
        this.temporaryLost(cx, t.place, i - 1, pause);
    for (const t of this.loopTemps)
      if (t.start >= from && t.end <= to)
        this.temporaryLost(cx, TEMPORARY, i - 1, pause, t.key);
    try {
      this.changedByDrops(cx, this.temporariesIn(from, to), to);
    } catch (e) {
      throw leftAt(e, pause);
    }
    const abandoned = this.abandon(from, to);
    this.note(cx, i - 1, { kind: "cancel", pause: { ...pause }, acc: null });
    this.takeBack(abandoned);
  }

  // Refuses a `finally` around a pause, the one at frame `top` or one around that, or a disposer yet
  // to run, reading a borrow of a temporary at `place`, under `key` when given, dropped first.
  /** @throws {CompileError} */
  private temporaryLost(
    cx: Ref<MoveCx<T, B, I>>,
    place: string,
    top: usize,
    pause: Ref<Pause>,
    key?: f64,
  ): void {
    if (this.state === null) return;
    let first = new Set<LocalId>();
    for (let i: usize = 0; i <= top; i++)
      for (const l of this.frames[i]!.reads) first.add(l);
    const read = this.readThrough(this.state, first);
    for (const [at, loan] of this.state.loans) {
      if (loan.place !== place || (key !== undefined && at !== key)) continue;
      const later = this.disposedLater(cx, loan, loan.start);
      if (later !== undefined)
        throw leftAt(
          this.temporaryRead(cx, loan.start, loan.end, later),
          pause,
        );
      for (const h of loan.holders)
        if (read.has(h))
          throw leftAt(
            catalogued(
              "E0204",
              "moves.outlivedTemporary",
              [cx.tables.arenas.localOf(h).name],
              loan.start,
              loan.end,
            ),
            pause,
          );
    }
  }

  // These variables and those they refer to, which are read through them.
  private readThrough(
    from: Ref<NonNullable<State>>,
    first: Ref<Set<LocalId>>,
  ): Set<LocalId> {
    let out = new Set<LocalId>([...first]);
    let size: usize = 0;
    while (size < out.size) {
      size = out.size;
      for (const loan of from.loans.values()) {
        const root = this.rootOf(loan.place);
        if (root !== undefined && [...loan.holders].some((h) => out.has(h)))
          out.add(root);
      }
    }
    return out;
  }

  // The state a cancel leaves in, with what is borrowed only by variables nothing it still runs
  // reads let go: neither a finally, the one reading `reads` or one around it, nor a disposer.
  private reaching(from: Ref<State>, reads: Ref<Set<LocalId>>): State {
    if (from === null) return null;
    let out = copyState(from);
    let first = new Set<LocalId>([...reads, ...this.disposers, this.kept]);
    for (const f of this.frames) for (const l of f.reads) first.add(l);
    const read = this.readThrough(from, first);
    for (const [at, loan] of from.loans) {
      let kept = copyLoan(loan);
      for (const h of loan.holders) if (!read.has(h)) kept.holders.delete(h);
      if (kept.holders.size === loan.holders.size) continue;
      if (kept.holders.size === 0 && kept.call === undefined)
        out.loans.delete(at);
      else out.loans.set(at, kept);
    }
    return out;
  }

  // Whether a `finally` can leave for more of the function's code: by a jump to somewhere outside it,
  // or by an error a `catch` around it takes. A `return` runs only what the ones around it do.
  private jumpsOut(cx: Ref<MoveCx<T, B, I>>, list: Ref<Stmt[]>): boolean {
    if (list.length === 0) return false;
    const [start, end] = [list[0]!.start, list[list.length - 1]!.end];
    const catching = this.frames.some((f) => f.kind === "catch");
    let caught: [usize, usize][] = [];
    let out = false;
    const instance = cx.instance;
    walkWhile({ of: "stmts", node: list }, (n) => {
      if (out || written(n)) return false;
      if (n.of !== "stmt" && n.of !== "expr") return true;
      const at: Site =
        n.of === "stmt"
          ? { id: n.node.id, start: n.node.start, end: n.node.end }
          : { id: n.node.id, start: n.node.start, end: n.node.end };
      if (n.of === "stmt") {
        const to = instance.jumps.get(n.node);
        if (to !== undefined && (to.start < start || to.end > end)) out = true;
        if (n.node.kind === "try" && n.node.handler !== undefined)
          for (const b of n.node.block) caught.push([b.start, b.end]);
      }
      if (
        catching &&
        instance.raises.getById(at.id) !== undefined &&
        !caught.some(([from, to]) => at.start >= from && at.end <= to)
      )
        out = true;
      return !out;
    });
    return out;
  }

  // Adds the variables that code a finally jumps out to may read: those declared before its try, at
  // `from`, but the references last used before the finally, at `to`.
  private readBeyond(
    cx: Ref<MoveCx<T, B, I>>,
    from: usize,
    to: usize,
    out: Mut<Set<LocalId>>,
  ): void {
    out.add(this.kept);
    for (const l of cx.instance.locals.values())
      if (
        (this.born.get(l) ?? 0) < from &&
        (this.last.get(l) ?? FOREVER) > (to as f64)
      )
        out.add(l);
  }

  // The variables these statements read, in closures made there too: all but those only assigned,
  // or given a value first.
  private readIn(cx: Ref<MoveCx<T, B, I>>, list: Ref<Stmt[]>): Set<LocalId> {
    let out = new Set<LocalId>();
    let given = new Set<LocalId>();
    for (const s of list) {
      let read = new Set<LocalId>();
      this.readsOf(cx, { of: "stmt", node: s }, read);
      for (const l of read) if (!given.has(l)) out.add(l);
      if (s.kind !== "expr" || s.expr.kind !== "assign" || s.expr.op !== "=")
        continue;
      const target = cx.instance.locals.get(s.expr.target);
      if (s.expr.target.kind === "ident" && target !== undefined)
        given.add(target);
    }
    return out;
  }

  private readsOf(
    cx: Ref<MoveCx<T, B, I>>,
    from: AnyNode,
    out: Mut<Set<LocalId>>,
  ): void {
    let assigned = new Set<usize>();
    const instance = cx.instance;
    walkWhile(from, (n) => {
      if (n.of !== "expr") return true;
      const e = n.node;
      if (e.kind === "assign" && e.op === "=" && e.target.kind === "ident")
        assigned.add(e.target.id);
      if (assigned.has(e.id)) return false;
      const env = instance.envs?.get(e)?.env;
      if (env !== undefined) for (const l of env) out.add(l);
      if (e.kind === "arrow") {
        const made = instance.calls.get(e);
        const captures =
          made !== undefined
            ? cx.tables.arenas.instanceOf(made).captures
            : undefined;
        if (captures !== undefined)
          for (const from of captures.values())
            out.add(from === "this" ? this.kept : from);
        const held = instance.made?.get(e);
        if (held !== undefined)
          for (const { env } of held) for (const l of env) out.add(l);
        return false;
      }
      if (e.kind === "this" || e.kind === "super") out.add(this.kept);
      const local = instance.locals.getById(e.id);
      if (local !== undefined) out.add(local);
      if (e.kind === "object")
        for (const p of e.props)
          if (p.kind === "shorthand") {
            const named = instance.locals.getById(p.id);
            if (named !== undefined) out.add(named);
          }
      return true;
    });
  }

  // A way out ends the generator of each loop it leaves, which may throw there. Raises that for the
  // loops just inside the outermost `within` frames, those a jump to `target` leaves when it is one.
  /** @throws {CompileError} */
  private closed(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    within: usize,
    target?: Site,
    which?: "break" | "continue",
  ): void {
    const left = this.closing.find(
      (c) =>
        c.frames === within &&
        (c.id === target?.id
          ? which === "break"
          : c.owns &&
            (target === undefined ||
              (c.start >= target.start && c.end <= target.end))),
    );
    if (left === undefined || this.state === null) return;
    const goesOn = join(this.state, null);
    let thrown = copyState(this.state);
    for (const [k, v] of this.state.moves) {
      if (v.late !== undefined) continue;
      let moved = copyMove(v);
      moved.late = { start: left.late.start, end: left.late.end };
      thrown.moves.set(k, moved);
    }
    this.state = thrown;
    this.raising(cx, within);
    this.state = goesOn;
  }

  // A `break` or `continue` reaches its target, or first the innermost finally between them.
  /** @throws {CompileError} */
  jumping(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    target: Ref<Site>,
    which: "break" | "continue",
  ): void {
    for (let m = this.matchTemps.length; m > 0; m--) {
      const mtStart = this.matchTemps[m - 1]!.start;
      const mtEnd = this.matchTemps[m - 1]!.end;
      const mtPlace = this.matchTemps[m - 1]!.place;
      const mtBy = this.matchTemps[m - 1]!.by;
      if (target.start < mtStart || target.end > mtEnd)
        this.checkMatchTemp(cx, mtPlace, mtEnd, false, mtBy);
    }
    for (const t of this.loopTemps)
      if (target.start < t.start || target.end > t.end)
        this.loopTempKept(cx, t);
    const to: Site = { id: target.id, start: target.start, end: target.end };
    for (let i = this.frames.length; i > 0; i--) {
      this.closed(cx, i, { ...to }, which);
      const frame: Ref<Frame> = this.frames[i - 1]!;
      if (frame.kind === "catch") continue;
      if (target.start >= frame.start && target.end <= frame.end) break;
      let frameExited: LoopTemp[] = [];
      for (const t of this.loopTemps)
        if (t.start >= frame.start && t.end <= frame.end)
          frameExited.push(t.clone());
      const frameAbandoned = this.abandonExitedLoops(frameExited);
      this.note(cx, i - 1, {
        kind: "jump",
        target: { id: target.id, start: target.start, end: target.end },
        which,
        acc: null,
      });
      this.takeBack(frameAbandoned);
      return;
    }
    for (let i = this.loopActive.length; i > 0; i--) {
      const id = this.loopActive[i - 1]!;
      if (id === target.id) break;
      this.loopEscaped.add(id);
    }
    this.closed(cx, 0, { ...to }, which);
    let jumpExited: LoopTemp[] = [];
    for (const t of this.loopTemps) {
      const leaves =
        t.id === target.id
          ? which === "break"
          : t.start >= target.start && t.end <= target.end;
      if (leaves) jumpExited.push(t.clone());
    }
    const jumpAbandoned = this.abandonExitedLoops(jumpExited);
    if (which === "break")
      this.exits.set(
        target.id,
        join(this.exits.get(target.id) ?? null, this.state),
      );
    else
      this.nexts.set(
        target.id,
        join(this.nexts.get(target.id) ?? null, this.state),
      );
    this.takeBack(jumpAbandoned);
  }

  // A `return` passes first through the innermost finally, if any.
  /** @throws {CompileError} */
  returning(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>): void {
    for (let i = this.frames.length; i > 0; i--) {
      this.closed(cx, i);
      if (this.frames[i - 1]!.kind !== "finally") continue;
      this.note(cx, i - 1, { kind: "return", acc: null });
      return;
    }
    this.closed(cx, 0);
    const end = cx.f.end;
    this.disposed(cx, undefined, end);
  }

  // Records a way out through the finally at frame `i`, joining this state into the times it
  // was taken.
  note(this: Mut<this>, cx: Ref<MoveCx<T, B, I>>, i: usize, exit: Exit): void {
    const acc = join(null, this.state);
    for (let k: usize = 0; k < this.frames[i]!.exits.length; k++) {
      const e: Ref<Exit> = this.frames[i]!.exits[k]!;
      if (
        e.kind !== exit.kind ||
        (e.kind === "cancel" && e.pause!.start !== exit.pause!.start) ||
        (e.kind === "jump" &&
          (e.target!.id !== exit.target!.id || e.which !== exit.which))
      )
        continue;
      const joined = join(e.acc, acc);
      this.frames[i]!.exits[k]!.acc = joined;
      return;
    }
    this.frames[i]!.exits.push({
      kind: exit.kind,
      target: exit.target,
      which: exit.which,
      pause: exit.pause !== undefined ? { ...exit.pause! } : undefined,
      acc,
    });
  }

  revive(this: Mut<this>, cx: Ref<MoveCx<T, B, I>>, place: string): void {
    if (this.state === null) return;
    for (const moved of [...this.state.moves.keys()]) {
      const shadowed = moved.startsWith(SHADOW)
        ? moved.slice(moved.indexOf(SHADOW, 1) + 1)
        : moved;
      if (shadowed === place || shadowed.startsWith(`${place}.`))
        this.state.moves.delete(moved);
    }
  }

  // An assignment that a place is read through runs before the read: `key` names the place
  // it stored into, so the walk of that place would otherwise pass it by.
  /** @throws {CompileError} */
  assignedUnder(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>, e: Ref<Expr>): void {
    if (e.kind === "assign") this.expr(cx, e);
    else if (e.kind === "member") this.assignedUnder(cx, e.object);
    else if (e.kind === "index") this.assignedUnder(cx, e.object);
    else {
      const inner = unwrapTransparent(e);
      if (inner !== undefined) this.assignedUnder(cx, inner);
    }
  }

  // The place an expression names: a variable or `this`, then fields, but not through a getter.
  key(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Named>,
  ): string | undefined {
    // `x!` is what `x` holds, so it is borrowed and changed as `x` is, as is `x as T`.
    const inner = unwrapTransparent(e);
    if (
      inner !== undefined &&
      projection(cx.tables.typing, cx.instance, this.coercions, e)
    )
      return this.key(cx, inner);
    if (e.kind === "shorthand" || e.kind === "ident") {
      const local = cx.instance.locals.getById(e.id);
      return local !== undefined
        ? String(cx.tables.arenas.localOf(local).id)
        : undefined;
    }
    if (e.kind === "this" || e.kind === "super") return "this";
    // An assignment read as a value is the owned place it stored into.
    if (e.kind === "assign" && e.op === "=" && !this.repointed(cx, e.target))
      return this.key(cx, e.target);
    // Every element of an array is one place inside it: borrowing any borrows the array.
    if (e.kind === "index") {
      const object =
        e.kind === "index" && this.element(cx, e)
          ? this.key(cx, e.object)
          : undefined;
      return object === undefined
        ? undefined
        : this.placeOf(cx, e, `${object}.[]`);
    }
    if (
      e.kind !== "member" ||
      cx.instance.calls.has(e) ||
      cx.instance.copiesOut.has(e) ||
      cx.tables.computed.has(e) ||
      !cx.instance.types.has(e.object)
    )
      return undefined;
    const object = this.key(cx, e.object);
    return object === undefined
      ? undefined
      : this.placeOf(cx, e, `${object}.${e.name}`);
  }

  // Every place `e` may name: its own, or, through a choice between holders of a `Mut`, the one in
  // each holder, since a copy of a holder reaches what the `Mut` still in it does.
  givenPlaces(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
  ): string[] {
    const own = this.key(cx, e);
    let out: string[] = [];
    if (own !== undefined) out.push(own);
    else this.choicePlaces(cx, e, "", out);
    return out;
  }

  private choicePlaces(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    path: string,
    out: Mut<string[]>,
  ): void {
    const type = cx.instance.types.get(e);
    if (type === undefined) return;
    const own = this.key(cx, e);
    if (own !== undefined) {
      const place = `${own}${path}`;
      if (
        (cx.tables.typing.holdsMut(type) ||
          cx.tables.typing.holdsMut(this.deref(cx, type))) &&
        !out.includes(place)
      )
        out.push(place);
    } else if (unwrapTransparent(e) !== undefined)
      this.choicePlaces(cx, unwrapTransparent(e)!, path, out);
    else if (e.kind === "conditional") {
      this.choicePlaces(cx, e.then, path, out);
      this.choicePlaces(cx, e.else, path, out);
    } else if (
      e.kind === "binary" &&
      (e.op === "??" || e.op === "||" || e.op === "&&")
    ) {
      this.choicePlaces(cx, e.left, path, out);
      this.choicePlaces(cx, e.right, path, out);
    } else if (e.kind === "assign") this.choicePlaces(cx, e.target, path, out);
    else if (e.kind === "member" && !cx.instance.calls.has(e))
      this.choicePlaces(cx, e.object, `.${e.name}${path}`, out);
    else if (e.kind === "index" && this.element(cx, e))
      this.choicePlaces(cx, e.object, `.[]${path}`, out);
  }

  // `place`, the key of field or element `e`, noted when it holds a shared reference.
  placeOf(
    this: Mut<this>,
    cx: Ref<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    place: string,
  ): string {
    const t = cx.instance.types.get(e);
    if (
      t !== undefined &&
      this.isRef(cx, t) &&
      !cx.tables.typing.rec(t).mutable
    )
      this.sharedRefs.add(place);
    return place;
  }

  // Whether `place` is, or is reached through, a shared reference held below its variable.
  throughSharedRef(place: string): boolean {
    let at = place.indexOf(".");
    while (at >= 0) {
      at = place.indexOf(".", at + 1);
      if (this.sharedRefs.has(at < 0 ? place : place.slice(0, at))) return true;
    }
    return false;
  }

  // Whether a closure holding a copy of this variable holds a mutable reference it lends again.
  reborrows(cx: Ref<MoveCx<T, B, I>>, from: LocalId): boolean {
    return (
      cx.tables.typing.isCopy(cx.tables.arenas.localOf(from).type) &&
      cx.tables.typing.holdsMut(cx.tables.arenas.localOf(from).type)
    );
  }

  // What `x!` or `x ?? d` gives, handed over, can't come out of an Option that `x` only borrows.
  /** @throws {CompileError} */
  outOfBorrow(
    cx: Ref<MoveCx<T, B, I>>,
    option: Ref<Expr>,
    e: Ref<Expr>,
    consume?: Consumer,
  ): void {
    const t = cx.instance.types.get(option);
    if (
      consume !== undefined &&
      this.state !== null &&
      t !== undefined &&
      this.isRef(cx, t) &&
      !cx.tables.typing.isCopy(cx.instance.types.get(e)!)
    ) {
      const info = this.moveFixFor(cx, e, cx.instance.types.get(e)!);
      throw withFixes(
        catalogued(
          "E0202",
          this.hinted(cx, cx.instance.types.get(e)!, "expr.moveOutOfReference"),
          [],
          e.start,
          e.end,
        ),
        this.fixesForMove(cx, info),
      );
    }
  }

  // A closure made here: what it borrows must be free to lend, and what it moves in leaves.
  /** @throws {CompileError} */
  made(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>, e: Ref<Expr>): void {
    const parts = this.captured(cx, e);
    for (const c of parts)
      if (!c.held && c.from !== undefined) this.slotLoans.add(c.at.start);
    // A closure has its own checker, so what it stores through `this` is counted here.
    const closure = e.kind === "arrow" ? cx.instance.calls.get(e) : undefined;
    if (
      closure !== undefined &&
      cx.tables.arenas.instanceOf(closure).keeps === true
    )
      this.keepsInThis = true;
    // A copy the closure holds of a variable that a nested function it calls changes wouldn't
    // see the change, as JavaScript's closure would.
    for (const c of parts) {
      if (
        !c.held ||
        !cx.tables.typing.isCopy(cx.tables.arenas.localOf(c.from!).type)
      )
        continue;
      let changed = false;
      for (const q of parts)
        if (q.place === c.place && q.mutable && !q.held) changed = true;
      if (!changed) continue;
      const name = cx.tables.arenas.localOf(c.from!).name;
      throw catalogued(
        "E0210",
        "moves.closureCopy",
        [name],
        c.at.start,
        c.at.end,
      );
    }
    for (const c of parts) {
      this.usable(cx, c.at, c.place);
      const copied =
        c.from !== undefined &&
        cx.tables.typing.isCopy(cx.tables.arenas.localOf(c.from).type);
      if (!c.held || copied) {
        const mutably = c.mutable || (c.held && this.reborrows(cx, c.from!));
        this.free(cx, c.place, c.at, mutably ? "lend mutably" : "read");
        if (mutably && cx.instance.captures !== undefined)
          this.lentOn.add(c.place);
      } else {
        this.free(cx, c.place, c.at, "move");
        const name = cx.tables.arenas.localOf(c.from!).name;
        const note = consumer("moves.movedIntoClosure", [name]);
        if (cx.tables.session.borrows !== undefined)
          cx.tables.session.borrows.push({
            kind: "move",
            start: c.at.start,
            end: c.at.end,
            text: message("moves.movedIntoClosure", [name]),
          });
        this.moveStarts.add(c.at.start);
        if (this.state !== null)
          this.state.moves.set(c.place, {
            start: c.at.start,
            end: c.at.end,
            note,
            passes: copyPasses(this.passes),
          });
        // A closure moving one of this closure's captures into itself moves it out of this one.
        if (
          cx.instance.captures !== undefined &&
          cx.instance.captures.has(c.from!)
        )
          this.movedOut.add(c.from!);
      }
    }
  }

  // The places a closure captures, where it first uses each, the variable, if not `this`,
  // whether it changes it, and whether it holds it rather than borrowing it.
  captured(cx: Ref<MoveCx<T, B, I>>, e: Ref<Expr>): Capture[] {
    let out: Capture[] = [];
    // A nested function's declaration makes nothing; each use as a value makes its closure, from
    // this body's bindings for what it uses.
    const built = e.kind === "ident" ? cx.instance.envs?.get(e) : undefined;
    if (built !== undefined) {
      this.envCaptures(
        cx,
        built.of,
        built.env,
        { start: e.start, end: e.end },
        out,
      );
      return out;
    }
    if (e.kind !== "arrow" || (cx.tables.nestedFunctions.has(e) && !e.async))
      return out;
    const inner = cx.tables.arenas.instanceOf(cx.instance.calls.get(e)!);
    const fields = cx.tables.typing.rec(inner.closure!).fields;
    let i: usize = 0;
    for (const [alias, from] of inner.captures!) {
      const use = inner.captureUses!.get(alias);
      const mutable = changesCaptured(inner, alias);
      const held = !this.isRef(cx, fields[i]!.type);
      i++;
      if (use === undefined) continue;
      if (from === "this")
        out.push({
          place: "this",
          at: this.spot(cx, use as Named),
          mutable,
          held: false,
        });
      else
        out.push({
          place: String(cx.tables.arenas.localOf(from).id),
          at: this.spot(cx, use as Named),
          from,
          mutable,
          held,
        });
    }
    // A closure owning what it captures holds the nested functions it uses as made here, so it
    // borrows what they use.
    const made = cx.instance.made?.get(e);
    if (made !== undefined)
      for (const m of made) this.envCaptures(cx, m.of, m.env, e, out);
    return out;
  }

  // What a nested function's closure made at `at` captures, from the bindings in `env`.
  envCaptures(
    cx: Ref<MoveCx<T, B, I>>,
    of: InstanceId,
    env: Ref<LocalId[]>,
    at: Ref<Span>,
    out: Mut<Capture[]>,
  ): void {
    const inner = cx.tables.arenas.instanceOf(of);
    let aliases: LocalId[] = [];
    for (const alias of inner.captures!.keys()) aliases.push(alias);
    for (let i: usize = 0; i < env.length; i++) {
      const id = env[i]!;
      const name = cx.tables.arenas.localOf(id).name;
      out.push({
        place: String(cx.tables.arenas.localOf(id).id),
        at: { start: at.start, end: at.end, shown: name },
        from: id,
        mutable: changesCaptured(inner, aliases[i]!),
        held: false,
      });
    }
  }

  // `a ?? b` holding a reference gives the one either side holds.
  choosing(cx: Ref<MoveCx<T, B, I>>, e: Ref<Named>): boolean {
    return (
      e.kind === "binary" &&
      e.op === "??" &&
      cx.tables.typing.holdsRef(cx.instance.types.get(e)!)
    );
  }

  // Whether an expression is a reference a call gave, or a choice between such references.
  fromCall(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    given: Ref<Expr>,
  ): boolean {
    const e = given;
    const inner = unwrapTransparent(e);
    if (inner !== undefined && this.unwraps(cx, e))
      return this.fromCall(cx, inner);
    if (e.kind === "conditional") {
      if (cx.instance.types.has(e.then) && this.fromCallProjected(cx, e.then))
        return true;
      return (
        cx.instance.types.has(e.else) && this.fromCallProjected(cx, e.else)
      );
    }
    if (e.kind === "binary" && this.choosing(cx, e)) {
      if (this.fromCallProjected(cx, e.left)) return true;
      return this.fromCallProjected(cx, e.right);
    }
    return cx.instance.borrowsFrom.has(e);
  }

  // Whether a wrapper is taken off a value to read it: one whose operand gives the value where it
  // is, `x!` when `x` is an Option holding a reference, an `as` narrowing a union to a member
  // holding references, or one converting a number.
  private unwraps(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
  ): boolean {
    if (wrapped(e).id === e.id) return false;
    if (this.places(cx).givesOperand(e)) return true;
    if (e.kind === "nonNull")
      return (
        cx.tables.typing.optionRef(cx.instance.types.get(e.expr)) !== undefined
      );
    return (
      e.kind === "as" &&
      (!narrowsUnion(cx.tables.typing, cx.instance, this.coercions, e) ||
        cx.tables.typing.holdsRef(cx.instance.types.get(e)!))
    );
  }

  // Refuses to lend `e` mutably when it is neither a place nor a value made for the statement.
  /** @throws {CompileError} */
  private lendsMut(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
  ): void {
    const type = cx.instance.types.get(e);
    const lentAs = this.coercions.get(e.id);
    // A `?:` lent as a reference has the reference's type, its sides being lent one by one.
    const chooses = e.kind === "conditional";
    const met = chooses ? (lentAs ?? type) : lentAs;
    if (
      type === undefined ||
      type === "null" ||
      this.refMutability(cx, met) !== true ||
      (!chooses && this.refMutability(cx, type) !== undefined)
    )
      return;
    if (this.places(cx).lentMut(e, met) !== "none") return;
    const at = this.unwrapped(e).kind;
    const choice = at === "conditional" || at === "binary" || at === "match";
    throw catalogued(
      "E0206",
      choice ? "expr.lendUnnamedChoice" : "expr.lendUnnamed",
      [],
      e.start,
      e.end,
    );
  }

  // Whether what the `?:` `e` chooses is lent, as `lentAs`, where it is. Any other is copied for the
  // statement, so a borrower would keep the copy.
  private choiceLent(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
    lentAs: Type | undefined,
  ): boolean {
    const type = cx.instance.types.get(e);
    if (
      lentAs === undefined ||
      type === undefined ||
      this.refMutability(cx, type) !== undefined
    )
      return true;
    const to = cx.tables.typing.optionRef(lentAs) ?? lentAs;
    if (!this.isRef(cx, to)) return true;
    return cx.tables.typing.rec(to).mutable
      ? this.places(cx).lentMut(e, lentAs) === "place"
      : cx.tables.typing.changesApart(type);
  }

  // The coercion a value meets, which the checker records on the outermost of its wrappers, so
  // it is read before its wrappers are taken off.
  coercionOf(
    this: Mut<this>,
    cx: Mut<MoveCx<T, B, I>>,
    e: Ref<Expr>,
  ): Type | undefined {
    const c = this.coercions.get(e.id);
    if (c !== undefined) return c;
    const inner = unwrapTransparent(e);
    if (inner !== undefined && this.unwraps(cx, e))
      return this.coercionOf(cx, inner);
    return undefined;
  }

  // The indexes into arrays along a place's path, outermost first.
  /** @throws {CompileError} */
  indexes(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>, e: Ref<Expr>): void {
    const inner = unwrapTransparent(e);
    if (
      inner !== undefined &&
      ((e.kind === "nonNull" && redundantBang(e)) ||
        projection(cx.tables.typing, cx.instance, this.coercions, e))
    ) {
      this.indexes(cx, inner);
      return;
    }
    if (e.kind !== "member" && e.kind !== "index") return;
    this.indexes(cx, e.object);
    if (e.kind === "index" && this.element(cx, e)) this.indexIn(cx, e, false);
  }

  // Whether an expression is an index into an array, and not one an Option holds.
  element(cx: Ref<MoveCx<T, B, I>>, e: Ref<Named>): boolean {
    if (e.kind !== "index" || !this.array(cx, e.object)) return false;
    const t = cx.instance.types.get(e.object);
    return t !== undefined && !this.isUnion(cx, this.deref(cx, t));
  }

  // Whether an expression's value is an array, or a reference to one.
  // A generator's variables live in the generator itself, which may move between `next()`
  // calls, or be copied if it is async, so no reference into one may still be in use at a `yield`,
  // but one an async generator holds only for a disposer. What a reference
  // parameter points to, and an array's elements, live elsewhere; a closure borrowing the
  // parameter points at the parameter.
  /** @throws {CompileError} */
  stillBorrowed(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>, e: Ref<Expr>): void {
    if (this.state === null) return;
    // The first such loan, found before its message is built.
    let found: Loan | undefined = undefined;
    for (const loan of this.state.loans.values()) {
      if (
        found !== undefined ||
        loan.loop === true ||
        loan.guard === true ||
        loan.inSubject === true ||
        !(this.live(cx, loan, e.end) || this.heldAt(loan, e.end).length > 0) ||
        (cx.f.async === true && this.heldToDrop(cx, loan, e.end))
      )
        continue;
      const parts = loan.place.split(".");
      const n = parseInt(parts[0]!);
      const local = n !== undefined ? this.byId.get(n as usize) : undefined;
      // The object a generator method owns as `this` lies in the frame whole, where a resume
      // moves the references it finds into it.
      if (parts[0]! === "this" && cx.f.self?.owned === true) {
        const self = cx.f.self.type;
        if (!this.elsewhere(cx, self, true, parts, loan, e.end))
          found = copyLoan(loan);
        continue;
      }
      if (
        local === undefined ||
        (this.isRef(cx, cx.tables.arenas.localOf(local).type) &&
          !this.slotLoans.has(loan.start)) ||
        this.elsewhere(
          cx,
          cx.tables.arenas.localOf(local).type,
          false,
          parts,
          loan,
          e.end,
        )
      )
        continue;
      found = copyLoan(loan);
    }
    if (found === undefined) return;
    const lent = this.pathOf(cx, found.place);
    let delegated = false;
    for (const h of found.holders)
      if (this.generatorLoops.get(h) === true) delegated = true;
    let out = catalogued(
      "E0203",
      !delegated
        ? "moves.referenceAtYield"
        : this.slotLoans.has(found.start)
          ? "moves.closureAtYieldStar"
          : "moves.referenceAtYieldStar",
      [lent],
      e.start,
      e.end,
    );
    out.notes.push(noted("moves.borrowedHere", [lent], found.start, found.end));
    throw out;
  }

  // Marks a `yield` where something still in use points into what the frame owns on the heap. A
  // resume moves only the references into the frame itself, so a copy's would point into what the
  // generator it was copied from owns.
  private pins(this: Mut<this>, cx: Ref<MoveCx<T, B, I>>, e: Ref<Expr>): void {
    if (this.state === null || this.pinned.has(e.id)) return;
    for (const loan of this.state.loans.values())
      if (
        (this.live(cx, loan, e.end) || this.heldAt(loan, e.end).length > 0) &&
        this.reachesHeap(cx, loan)
      ) {
        this.pinned.add(e.id);
        return;
      }
  }

  // Whether what a loan lends may be on the heap, owned by the frame. What a reference points to
  // is outside the frame, or lent by a loan of its own. A temporary's or a copy's place isn't said.
  private reachesHeap(cx: Ref<MoveCx<T, B, I>>, loan: Ref<Loan>): boolean {
    const parts = loan.place.split(".");
    let type: Type;
    if (parts[0]! === "this") {
      if (cx.f.self?.owned !== true) return false;
      type = cx.f.self.type;
    } else {
      const n = parseInt(parts[0]!);
      const local = n !== undefined ? this.byId.get(n as usize) : undefined;
      if (local === undefined) return !loan.place.startsWith("param ");
      type = cx.tables.arenas.localOf(local).type;
    }
    let at: Type[] = [type];
    for (let i: usize = 1; i <= parts.length; i++) {
      let held: Type[] = [];
      while (at.length > 0) {
        const t = at.pop()!;
        const r = this.record(cx, t);
        if (r?.kind === "recursive") return true;
        if (r?.kind === "union") for (const m of r.members) at.push(m);
        else if (r?.kind !== "ref") held.push(t);
      }
      if (i === parts.length) {
        // A loop walks an array's elements or a Map's entries. A reference to the whole of what the
        // place holds is one into the frame.
        for (const t of held) {
          const kind = this.record(cx, t)?.kind;
          if (
            loan.loop === true
              ? kind === "array" || kind === "map"
              : cx.tables.typing.ownsBuffer(t) && !this.wholly(cx, loan, t)
          )
            return true;
        }
        return false;
      }
      for (const t of held) {
        const r = this.record(cx, t);
        if (r?.kind === "fixed") at.push(r.element);
        else if (parts[i]! === "[]" && r !== undefined) return true;
        else if (typeof t !== "string") {
          const f = cx.tables.typing.field(t, parts[i]!);
          if (f !== undefined) at.push(f.type);
        }
      }
    }
    return false;
  }

  // Whether each holder of a loan is a reference to a whole `t`, or holds only those.
  private wholly(cx: Ref<MoveCx<T, B, I>>, loan: Ref<Loan>, t: Type): boolean {
    if (loan.call !== undefined) return false;
    for (const h of loan.holders) {
      const type = cx.tables.arenas.localOf(h).type;
      if (!cx.tables.typing.holdsRef(type) || !this.onlyPointsAt(cx, type, t))
        return false;
    }
    return true;
  }

  // Whether only values with a `[Symbol.dispose]` still to run keep a loan after `at`. An async
  // generator's variables stay put as it moves, and one holding such a value is never copied.
  private heldToDrop(
    this: Ref<this>,
    cx: Ref<MoveCx<T, B, I>>,
    loan: Ref<Loan>,
    at: usize,
  ): boolean {
    if (loan.call !== undefined || this.heldAt(loan, at).length > 0)
      return false;
    for (const h of loan.holders)
      if (this.disposers.has(h) && !this.disposes(cx, h)) return false;
    return true;
  }

  // A loan's holders that may be used after `at`. A loop over a generator uses it through its
  // last `yield`, which a `yield*` ends with.
  heldAt(loan: Ref<Loan>, at: usize): LocalId[] {
    let out: LocalId[] = [];
    for (const h of loan.holders) {
      const last = this.last.get(h) ?? -1;
      if (
        last > (at as f64) ||
        (this.generatorLoops.has(h) && last === (at as f64))
      )
        out.push(h);
    }
    return out;
  }

  // Whether a place below a variable lives outside it, as the elements of a growable array, a
  // Map and a Set do. A fixed array's lie in the variable, also when a union or an optional
  // field holds the array: a resume moves the references into the frame that it finds, and no
  // other holder's.
  elsewhere(
    cx: Ref<MoveCx<T, B, I>>,
    root: Type,
    whole: boolean,
    parts: Ref<string[]>,
    loan: Ref<Loan>,
    at: usize,
  ): boolean {
    let types: Type[] = [root];
    let inline = whole;
    for (let i: usize = 1; i < parts.length; i++) {
      // A step beyond a `Ref` (such as a Map entry's reference to its fixed-array value) reads
      // where that reference points, not inside this frame's variable.
      if (this.allThroughRef(cx, types)) return true;
      let next: Type[] = [];
      // Whether every collection this step may read keeps its elements on the heap, and
      // whether it may read one at all.
      let heap = true;
      let read = false;
      for (const t of this.alternatives(cx, types)) {
        if (typeof t === "string") continue;
        const r = cx.tables.typing.rec(t);
        if (parts[i]! !== "[]") {
          const f = cx.tables.typing.field(t, parts[i]!);
          if (f !== undefined) next.push(f.type);
        } else if (r.kind === "map") read = true;
        else if (r.kind === "array" || r.kind === "fixed") {
          if (r.kind === "fixed") heap = false;
          else read = true;
          next.push(r.element);
        }
      }
      if (parts[i]! === "[]") {
        if (heap && read) return true;
        inline = true;
      }
      types = next;
    }
    if (!inline || (loan.call !== undefined && !whole)) return false;
    // A holder in use that is the pointer itself is moved where the frame keeps it. Any other
    // reads the pointer out of what it refers to or loops over, which some holder keeps, perhaps
    // one not used again: then each must keep it where the resume finds it.
    const used = this.heldAt(loan, at);
    let direct = true;
    for (const h of used) if (!this.shifted(cx, h, false)) direct = false;
    if (direct) return true;
    for (const h of loan.holders) {
      // Nothing loops over a closure or a generator no longer used, or points into one.
      const kind = cx.tables.typing.kindOf(cx.tables.arenas.localOf(h).type);
      const sealed =
        kind === "closure" || kind === "generator" || kind === "future";
      if (sealed && !used.includes(h)) continue;
      if (!this.shifted(cx, h, true)) return false;
    }
    return true;
  }

  // Whether a resume moves the pointer a holder was given into the frame: a reference variable
  // and an array loop keep one themselves. With `within`, also one that a value the holder keeps
  // or refers to has where the resume's walk reaches it.
  shifted(cx: Ref<MoveCx<T, B, I>>, h: LocalId, within: boolean): boolean {
    const holder = cx.tables.arenas.localOf(h);
    if (this.generatorLoops.has(h) || holder.id >= SYNTHETIC * 3) return false;
    const loop = holder.id >= SYNTHETIC && holder.id < SYNTHETIC * 2;
    const type = loop ? this.loopsOver.get(h) : holder.type;
    if (type === undefined) return false;
    const held = this.deref(cx, type);
    if (!cx.tables.typing.holdsRef(held)) return loop || this.isRef(cx, type);
    return within && cx.tables.typing.shiftable(held);
  }

  // Whether every non-primitive alternative in `types` (unfolding unions without dereferencing)
  // is a `Ref`, so any step beyond it reads where that reference points, not inside the frame.
  private allThroughRef(cx: Ref<MoveCx<T, B, I>>, types: Ref<Type[]>): boolean {
    let todo: Type[] = [...types];
    let seen: Type[] = [];
    let anyRef = false;
    while (todo.length > 0) {
      const t = cx.tables.typing.unfold(todo.pop()!);
      if (seen.includes(t)) continue;
      seen.push(t);
      if (typeof t === "string") continue;
      const r = cx.tables.typing.rec(t);
      if (r.kind === "union") {
        for (const m of r.members) todo.push(m);
      } else if (r.kind === "ref") {
        anyRef = true;
      } else {
        return false;
      }
    }
    return anyRef;
  }

  // What a value of one of these types may be: each member of a union, and what a reference
  // refers to.
  alternatives(cx: Ref<MoveCx<T, B, I>>, types: Ref<Type[]>): Type[] {
    let out: Type[] = [];
    let todo: Type[] = [...types];
    let seen: Type[] = [];
    while (todo.length > 0) {
      const t = this.deref(cx, cx.tables.typing.unfold(todo.pop()!));
      if (seen.includes(t)) continue;
      seen.push(t);
      if (this.isUnion(cx, t)) {
        const union = cx.tables.typing.rec(t);
        for (const m of union.members) todo.push(m);
      } else out.push(t);
    }
    return out;
  }

  // What a method called on `e` gets: in an optional chain, what `e`'s Option holds.
  received(cx: Ref<MoveCx<T, B, I>>, e: Ref<Expr>): Type | undefined {
    const t = cx.instance.types.get(e);
    if (t === undefined) return undefined;
    const held = this.deref(cx, t);
    const r = this.record(cx, held);
    if (r?.kind !== "union") return held;
    const some = r.members.filter((m) => m !== "null");
    return some.length === 1 ? this.deref(cx, some[0]!) : held;
  }

  generator(cx: Ref<MoveCx<T, B, I>>, e: Ref<Expr>): boolean {
    const held = this.received(cx, e);
    return (
      held !== undefined &&
      (cx.tables.typing.yieldsOf(held) !== undefined ||
        cx.tables.typing.yieldsOf(held, true) !== undefined)
    );
  }

  locking(cx: Ref<MoveCx<T, B, I>>, e: Ref<Expr>): boolean {
    const r = this.record(cx, this.received(cx, e));
    return (
      r?.kind === "shared" ||
      (r?.kind === "interior" && (r.which === "Lock" || r.which === "RwLock"))
    );
  }

  mapped(cx: Ref<MoveCx<T, B, I>>, e: Ref<Expr>): boolean {
    return this.record(cx, this.received(cx, e))?.kind === "map";
  }

  array(cx: Ref<MoveCx<T, B, I>>, e: Ref<Expr>): boolean {
    const kind = this.record(cx, this.received(cx, e))?.kind;
    return kind === "array" || kind === "fixed";
  }

  // Whether a call pops a value holding references out of an array.
  popsRef(cx: Mut<MoveCx<T, B, I>>, e: Ref<Expr>): boolean {
    return (
      this.pops(cx, e) &&
      cx.tables.typing.holdsRef(cx.instance.types.get(e) ?? "void")
    );
  }

  // Whether a call is an array's own `pop`.
  pops(cx: Ref<MoveCx<T, B, I>>, e: Ref<Expr>): boolean {
    if (
      e.kind !== "call" ||
      e.callee.kind !== "member" ||
      cx.instance.calls.get(e) !== undefined ||
      !this.array(cx, e.callee.object)
    )
      return false;
    return (
      e.callee.name === "pop" ||
      (ARRAY_GIVES.has(e.callee.name) &&
        cx.tables.typing.holdsRef(cx.instance.types.get(e) ?? "void"))
    );
  }

  // Moving a value out of an array by index would leave a hole in it, as in Rust.
  elementMove(
    cx: Ref<MoveCx<T, B, I>>,
    e: Ref<Named>,
    type: Type,
  ): CompileError {
    const advice = cx.tables.typing.holdsHandle(type, true) ? "" : "Clone";
    const t = e.kind === "index" ? cx.instance.types.get(e.object) : undefined;
    const inline =
      t !== undefined && this.record(cx, this.deref(cx, t))?.kind === "fixed";
    const info = this.moveFixFor(cx, e, type);
    const fixes = this.fixesForMove(cx, info);
    return withFixes(
      catalogued(
        "E0202",
        `moves.outOf${inline ? "FixedArray" : "Array"}${advice}`,
        [this.text(cx, e)],
        e.start,
        e.end,
      ),
      fixes,
    );
  }

  // How a place reads in a message.
  text(cx: Ref<MoveCx<T, B, I>>, e: Ref<Named>): string {
    // A tuple's element reads as it is written, `t[0]`.
    if (e.kind !== "shorthand") {
      if (
        e.kind === "index" &&
        e.index.kind === "int" &&
        cx.tables.restStarts.has(e.object) &&
        e.object.kind === "member"
      )
        return `${this.text(cx, e.object.object)}${restSuffix(cx.tables.restStarts, e)}`;
      if (e.kind === "member" && cx.tables.restStarts.has(e))
        return `${this.text(cx, e.object)}${restSuffix(cx.tables.restStarts, e)}`;
    }
    if (e.kind === "member" && e.name === EMBEDDED)
      return this.text(cx, e.object);
    if (e.kind === "member")
      return /^\d+$/.test(e.name)
        ? `${this.text(cx, e.object)}[${e.name}]`
        : `${this.text(cx, e.object)}.${e.name}`;
    if (e.kind === "index")
      return `${this.text(cx, e.object)}[${indexText(e.index)}]`;
    if (e.kind === "nonNull") return `${this.text(cx, e.expr)}!`;
    return e.kind === "ident" || e.kind === "shorthand"
      ? e.name
      : e.kind === "this" || e.kind === "super"
        ? "this"
        : "(...)";
  }

  // A place's path as written, from the variable's name.
  pathOf(this: Mut<this>, cx: Mut<MoveCx<T, B, I>>, place: string): string {
    // The rest field's name is dots too, so it is split out before the path is.
    const [id, ...fields] = place
      .replaceAll("....", ".\0")
      .split(".")
      .map((part) => (part === "\0" ? "..." : part));
    let local: LocalId | undefined = undefined;
    for (const l of cx.instance.locals.values())
      if (local === undefined && String(cx.tables.arenas.localOf(l).id) === id)
        local = l;
    const name =
      local !== undefined ? cx.tables.arenas.localOf(local).name : id;
    // A rest tuple's array is its elements from where its fixed ones end, as `t[1...]`.
    const lowered =
      local !== undefined
        ? cx.tables.typing.lower(cx.tables.arenas.localOf(local).type)
        : undefined;
    const held = this.record(cx, lowered);
    const start =
      held?.kind === "object" && held.rest !== undefined
        ? held.fields.filter((f) => /^\d+$/.test(f.name)).length
        : undefined;
    // The collection a class extending Map or Set embeds reads as the object itself.
    const named = fields
      .filter((part) => part !== EMBEDDED)
      .map((part, i) =>
        part === "..."
          ? i === 0 && start !== undefined
            ? `[${start}...]`
            : "[...]"
          : part === "[]"
            ? "[...]"
            : part,
      );
    return [name, ...named]
      .join(".")
      .replaceAll(".[", "[")
      .replace(/\.(\d+)(?=\.|\[|$)/g, "[$1]");
  }
}

// Following a value through its wrappers to the place it reads. These take what they read
// rather than the move checker, since a reference a method returns can't point into its
// arguments.
type Coercions = Map<usize, Type>;

function narrowsUnion(
  typing: Mut<Typing>,
  instance: Ref<Instance>,
  coercions: Ref<Coercions>,
  e: Ref<Named>,
): boolean {
  if (e.kind !== "as") return false;
  const from = coercions.get(e.expr.id) ?? instance.types.get(e.expr);
  const to = instance.types.get(e);
  if (from === undefined || to === undefined) return false;
  const lowered = typing.lower(from);
  if (typeof lowered === "string" || typing.kindOf(lowered) !== "union")
    return false;
  const target = typing.lower(to);
  return (
    lowered !== target &&
    !typing.fits(lowered, target) &&
    (instance.refinedAs?.hasId(e.id) === true ||
      !typing.castConverts(lowered, target))
  );
}

function transparent(
  typing: Mut<Typing>,
  instance: Ref<Instance>,
  coercions: Ref<Coercions>,
  e: Ref<Named>,
): boolean {
  return (
    (e.kind === "as" && !narrowsUnion(typing, instance, coercions, e)) ||
    e.kind === "satisfies" ||
    e.kind === "unsafe"
  );
}

// Forms that read the place their operand names: `x!`, whatever the Option holds, and the
// transparent ones. `unwrapped` follows fewer, since it reads a value's own type and coercion.
function projection(
  typing: Mut<Typing>,
  instance: Ref<Instance>,
  coercions: Ref<Coercions>,
  e: Ref<Named>,
): boolean {
  return (
    e.kind === "nonNull" ||
    e.kind === "as" ||
    transparent(typing, instance, coercions, e)
  );
}

// Whether a value a call gave is read from somewhere else: through a wrapper, a field, an element
// or a projection.
function projectsAway(instance: Ref<Instance>, e: Ref<Expr>): boolean {
  return (
    (e.kind === "member" && !instance.calls.has(e)) ||
    e.kind === "index" ||
    isTransparent(e)
  );
}

// A function held in a field is what its call lends, not the object holding it.
function fieldCall(
  tables: Mut<Tables>,
  instance: Ref<Instance>,
  e: Ref<Expr>,
): boolean {
  if (e.kind !== "call" || e.callee.kind !== "member") return false;
  const held = tables.typing.lower(instance.types.get(e.callee) ?? "void");
  if (typeof held === "string") return false;
  const h = tables.typing.rec(held);
  return (
    h.kind === "closure" ||
    (h.kind === "dyn" && tables.typing.callableOf.has(h.of))
  );
}

// A loan's key for the `i`th place a value lends, apart from the others it lends at the same
// spot, as a closure's variables are when its environment is made from a call's or a name's.
// Other loans are keyed by whole numbers, or a temporary's by a half, so these keys and a
// call's captures and an assignment's hold take other fractions of an offset, which never
// equal those.
function partKey(start: usize, i: usize): f64 {
  return (start as f64) + ((i as f64) + 1) / 8192;
}

// Adds to `out` each of `parts` whose place it doesn't hold yet. A place either lends mutably is
// lent mutably.
function addUnlent(out: Mut<Part[]>, parts: Part[]): void {
  while (parts.length > 0) {
    const part = parts.shift()!;
    const at = out.findIndex((p) => p.place === part.place);
    if (at < 0) out.push(part);
    else if (part.mutable) out[at as usize]!.mutable = true;
  }
}

function copyPasses(passes: Ref<Map<usize, usize>>): Map<usize, usize> {
  let out = new Map<usize, usize>();
  for (const [loop, pass] of passes) out.set(loop, pass);
  return out;
}

function copySpot(at: Ref<Spot>): Spot {
  return { start: at.start, end: at.end, shown: at.shown, node: at.node };
}

// Whether two places are one, or one is inside the other.
function overlaps(a: string, b: string): boolean {
  return a === b || a.startsWith(`${b}.`) || b.startsWith(`${a}.`);
}

// Whether a value of the type refers to something that holds references itself.
function refersToHolder(tables: Ref<Tables>, t: Type): boolean {
  return tables.typing.holdsPart(t, (u) => {
    if (typeof u === "string") return false;
    const r = tables.typing.rec(u);
    return r.kind === "ref" && tables.typing.holdsRef(r.to);
  });
}

// Whether a value is written out, so nothing is held for it while a later one is made.
function isLiteral(e: Ref<Expr>): boolean {
  return (
    e.kind === "int" ||
    e.kind === "float" ||
    e.kind === "bool" ||
    e.kind === "string" ||
    e.kind === "null"
  );
}

// Whether an assignment to a place reads nothing on the way that would be held while its value
// is made: a variable, or its fields and elements at a written index.
function fixedPlace(e: Ref<Expr>): boolean {
  if (e.kind === "ident" || e.kind === "this") return true;
  if (e.kind === "member") return fixedPlace(e.object);
  return e.kind === "index" && isLiteral(e.index) && fixedPlace(e.object);
}

// Where each reference variable is used last: a use as an argument or receiver, or in an
// expression making one, lasts until the call ends, and a use inside a loop the variable was declared outside of lasts until the
// loop ends, since the loop may come round to an earlier use. `refs` asks for `refsRead` too.
function lastUses(
  tables: Ref<Tables>,
  body: Ref<Stmt[]>,
  instance: Ref<Instance>,
  refs = false,
): LastUseState {
  let st: LastUseState = {
    last: new Map<LocalId, f64>(),
    reads: new Map<LocalId, f64>(),
    refs,
    refsRead: new Set<LocalId>(),
    loops: [],
    declared: new Map<LocalId, usize[]>(),
    born: new Map<LocalId, usize>(),
    matched: new Map<LocalId, usize>(),
    awaited: new Set<LocalId>(),
    paused: 0,
  };
  for (const x of body) stmtUses(tables, instance, st, x);
  return st;
}

// The last use of each reference variable so far, and, when `refs` asks for them, those read for
// more than a part of their own that holds no reference; the loops around the statement being read,
// innermost last, each by its id and end; the loops each variable was declared inside; where each
// is declared, past its value, and again those a pattern names; the `await using` bindings holding
// references; and just past the last pause moved out ahead of its statement.
type LastUseState = {
  last: Map<LocalId, f64>;
  reads: Map<LocalId, f64>;
  refs: boolean;
  refsRead: Set<LocalId>;
  loops: { id: usize; end: usize }[];
  declared: Map<LocalId, usize[]>;
  born: Map<LocalId, usize>;
  matched: Map<LocalId, usize>;
  awaited: Set<LocalId>;
  paused: usize;
};

// An argument lent to the call, as a reference or a value holding references, is in use
// until the call ends.
function lentTo(
  tables: Ref<Tables>,
  instance: Ref<Instance>,
  a: Ref<Expr>,
): boolean {
  const t = instance.coercions.get(a) ?? instance.types.get(a);
  return t !== undefined && tables.typing.holdsRef(t);
}

function markUsed(
  tables: Ref<Tables>,
  st: Mut<LastUseState>,
  id: LocalId | undefined,
  at: usize,
  read = true,
): void {
  if (
    id === undefined ||
    !tables.typing.holdsRef(tables.arenas.localOf(id).type)
  )
    return;
  const inside = st.declared.get(id);
  // What is written before a pause that was moved out ahead of it is used once the pause is over.
  let outer = Math.max(at, st.paused);
  for (const l of st.loops) {
    if (inside !== undefined && inside.includes(l.id)) continue;
    outer = l.end;
    break;
  }
  const use = Math.max(at as f64, outer as f64);
  if (st.refs) st.refsRead.add(id);
  st.last.set(id, Math.max(st.last.get(id) ?? -1, use));
  if (read) st.reads.set(id, Math.max(st.reads.get(id) ?? -1, use));
}

function stmtUses(
  tables: Ref<Tables>,
  instance: Ref<Instance>,
  st: Mut<LastUseState>,
  s: Ref<Stmt>,
): void {
  switch (s.kind) {
    case "expr":
      exprUses(tables, instance, st, s.expr);
      return;
    case "let": {
      st.declared.set(instance.locals.get(s)!, loopIds(st.loops));
      const declared = instance.locals.get(s)!;
      st.born.set(declared, s.end);
      if (
        s.keyword === "await using" &&
        tables.typing.holdsRef(tables.arenas.localOf(declared).type)
      )
        st.awaited.add(declared);
      const d: Ref<Declarator> = s.declarations[0]!;
      if (d.init !== undefined) exprUses(tables, instance, st, d.init);
      if (
        d.target.kind === "ident" &&
        /^(awaited|yielded) /.test(d.target.name)
      )
        st.paused = Math.max(st.paused, s.end + 1);
      return;
    }
    case "if":
      exprUses(tables, instance, st, s.cond);
      if (s.cond.kind === "matchesPattern")
        declaresNames(instance, st, s.cond.pattern);
      for (const x of s.then) stmtUses(tables, instance, st, x);
      if (s.else !== undefined)
        for (const x of s.else) stmtUses(tables, instance, st, x);
      return;
    case "try":
      for (const x of s.block) stmtUses(tables, instance, st, x);
      if (s.handler !== undefined && instance.caught.get(s) !== undefined) {
        const caught = instance.locals.getById(s.id);
        if (caught !== undefined)
          st.born.set(
            caught,
            s.handler.length > 0 ? s.handler[0]!.start : s.end,
          );
        for (const x of s.handler) stmtUses(tables, instance, st, x);
      }
      if (s.finalizer !== undefined)
        for (const x of s.finalizer) stmtUses(tables, instance, st, x);
      return;
    case "block":
    case "comptime":
    case "unsafe": {
      for (const x of s.body) stmtUses(tables, instance, st, x);
      return;
    }
    case "while":
    case "doWhile":
      st.loops.push({ id: s.id, end: s.end });
      exprUses(tables, instance, st, s.cond);
      for (const x of s.body) stmtUses(tables, instance, st, x);
      st.loops.pop();
      return;
    case "for":
      if (s.init !== undefined) stmtUses(tables, instance, st, s.init);
      st.loops.push({ id: s.id, end: s.end });
      if (s.test !== undefined) exprUses(tables, instance, st, s.test);
      if (s.update !== undefined && s.update.kind === "sequence")
        for (const part of s.update.exprs) exprUses(tables, instance, st, part);
      else if (s.update !== undefined) exprUses(tables, instance, st, s.update);
      for (const x of s.body) stmtUses(tables, instance, st, x);
      st.loops.pop();
      return;
    case "forOf":
      exprUses(tables, instance, st, s.right);
      st.loops.push({ id: s.id, end: s.end });
      const each = instance.locals.getById(s.left.id);
      if (each !== undefined) {
        st.declared.set(each, loopIds(st.loops));
        st.born.set(each, s.right.end);
      }
      for (const x of s.body) stmtUses(tables, instance, st, x);
      st.loops.pop();
      return;
    case "labeled":
      stmtUses(tables, instance, st, s.body);
      return;
    case "switch":
      exprUses(tables, instance, st, s.discriminant);
      for (const c of s.cases) {
        if (c.test !== undefined) exprUses(tables, instance, st, c.test);
        for (const x of c.body) stmtUses(tables, instance, st, x);
      }
      return;
    case "return":
      if (s.value !== undefined) exprUses(tables, instance, st, s.value);
      return;
    case "throw":
      exprUses(tables, instance, st, s.value);
      return;
  }
}

// The variable `e` reads a part of, one holding no reference and reached through none.
function ownPartOf(
  tables: Ref<Tables>,
  instance: Ref<Instance>,
  e: Ref<Expr>,
): LocalId | undefined {
  const type = instance.types.get(e);
  return type === undefined || tables.typing.holdsRef(type)
    ? undefined
    : ownPath(tables, instance, e);
}

// The variable a path of fields starts at, when each is read out of a value and not a reference.
function ownPath(
  tables: Ref<Tables>,
  instance: Ref<Instance>,
  e: Ref<Expr>,
): LocalId | undefined {
  if (e.kind === "ident") return instance.locals.get(e);
  if (e.kind !== "member" || e.optional || instance.calls.has(e))
    return undefined;
  const from = instance.types.get(e.object);
  if (from === undefined || typeof from === "string") return undefined;
  if (tables.typing.kindOf(from) === "ref") return undefined;
  return ownPath(tables, instance, e.object);
}

function exprUses(
  tables: Ref<Tables>,
  instance: Ref<Instance>,
  st: Mut<LastUseState>,
  e: Ref<Expr>,
  call?: usize,
): void {
  switch (e.kind) {
    // A nested function used as a value uses what its closure lends from here.
    case "ident": {
      const env = instance.envs?.get(e)?.env;
      if (env !== undefined)
        for (const l of env) markUsed(tables, st, l, call ?? e.end);
      markUsed(
        tables,
        st,
        instance.locals.get(e),
        Math.max(call ?? e.end, tables.heldUntil.get(e) ?? 0),
      );
      return;
    }
    case "member": {
      if (!st.refs) {
        exprUses(tables, instance, st, e.object, call);
        return;
      }
      const root = ownPartOf(tables, instance, e);
      const known = root === undefined || st.refsRead.has(root);
      exprUses(tables, instance, st, e.object, call);
      if (!known) st.refsRead.delete(root!);
      return;
    }
    // A reference put in a literal, not one only read for a copy, is in use until the
    // literal is built, so a later part can't move or change what it points to.
    case "object":
      for (const p of e.props) {
        if (p.kind === "property" || p.kind === "spread")
          exprUses(
            tables,
            instance,
            st,
            p.value,
            lentTo(tables, instance, p.value) ? (call ?? e.end) : undefined,
          );
        else if (p.kind === "shorthand")
          markUsed(tables, st, instance.locals.get(p), call ?? e.end);
      }
      return;
    case "new": {
      if (e.args !== undefined)
        for (const a of e.args)
          exprUses(
            tables,
            instance,
            st,
            a,
            lentTo(tables, instance, a) ? (call ?? e.end) : undefined,
          );
      return;
    }
    case "call": {
      if (e.callee.kind === "member")
        exprUses(tables, instance, st, e.callee.object, call ?? e.end);
      // A closure called through a variable or expression is in use until the call ends, as is
      // what a nested function called by name uses.
      else exprUses(tables, instance, st, e.callee, call ?? e.end);
      const env = instance.envs?.get(e)?.env;
      if (env !== undefined)
        for (const l of env) markUsed(tables, st, l, call ?? e.end);
      for (const a of e.args)
        exprUses(
          tables,
          instance,
          st,
          a,
          lentTo(tables, instance, a) ? (call ?? e.end) : undefined,
        );
      return;
    }
    case "unary":
    case "update":
      exprUses(tables, instance, st, e.operand);
      return;
    case "template":
      for (const x of e.exprs) exprUses(tables, instance, st, x);
      return;
    case "tagged":
      if (e.template.kind === "template")
        for (const x of e.template.exprs) exprUses(tables, instance, st, x);
      return;
    case "index":
      exprUses(tables, instance, st, e.object, call);
      exprUses(tables, instance, st, e.index);
      return;
    case "assign":
      if (
        e.op === "=" &&
        e.target.kind === "ident" &&
        instance.envs?.get(e.target) === undefined
      ) {
        const target = instance.locals.get(e.target);
        markUsed(
          tables,
          st,
          target,
          Math.max(call ?? e.target.end, tables.heldUntil.get(e.target) ?? 0),
          false,
        );
        exprUses(tables, instance, st, e.value, call);
        return;
      }
      exprUses(tables, instance, st, e.target, call);
      exprUses(tables, instance, st, e.value, call);
      return;
    case "conditional":
      exprUses(tables, instance, st, e.cond);
      if (instance.types.has(e.then))
        exprUses(tables, instance, st, e.then, call);
      if (instance.types.has(e.else))
        exprUses(tables, instance, st, e.else, call);
      return;
    case "match":
      exprUses(tables, instance, st, e.subject);
      for (const arm of e.arms) {
        declaresNames(instance, st, arm.pattern);
        if (arm.guard !== undefined) exprUses(tables, instance, st, arm.guard);
        if (arm.body.kind === "block") stmtUses(tables, instance, st, arm.body);
        else exprUses(tables, instance, st, arm.body, call);
      }
      return;
    // A closure uses what it captures where it is made; whatever holds it holds that after.
    case "arrow": {
      const callee = instance.calls.get(e);
      if (callee !== undefined) {
        for (const from of tables.arenas.instanceOf(callee).captures!.values())
          if (from !== "this") markUsed(tables, st, from, call ?? e.end);
      }
      const held = instance.made?.get(e);
      if (held !== undefined)
        for (const { env } of held)
          for (const l of env) markUsed(tables, st, l, call ?? e.end);
      return;
    }
    case "throw":
      exprUses(tables, instance, st, e.value);
      return;
    case "comptime":
      return;
    case "nonNull":
    case "as":
    case "satisfies":
    case "unsafe":
    case "matchesPattern":
      exprUses(tables, instance, st, e.expr, call);
      return;
    case "binary":
      exprUses(tables, instance, st, e.left, call);
      exprUses(tables, instance, st, e.right, call);
      return;
    case "array":
      for (const x of e.elements) {
        if (x === undefined) continue;
        const value: Ref<Expr> = x.kind === "spread" ? x.value : x;
        exprUses(
          tables,
          instance,
          st,
          value,
          lentTo(tables, instance, value) ? (call ?? e.end) : undefined,
        );
      }
      return;
    case "yield":
      if (e.value !== undefined) exprUses(tables, instance, st, e.value);
      return;
    // A pipe's topic is declared where the pipe runs, as a `let` is.
    case "pipe":
      exprUses(tables, instance, st, e.value);
      if (instance.locals.has(e))
        st.declared.set(instance.locals.get(e)!, loopIds(st.loops));
      exprUses(tables, instance, st, e.body, call);
      return;
    case "int":
    case "float":
    case "bigint":
    case "regex":
    case "bool":
    case "string":
    case "null":
    case "this":
    case "super":
    case "meta":
      return;
    default:
      assert(
        false,
        `the last-use walk has no case for '${e.kind}' expressions`,
      );
  }
}

function loopIds(loops: Ref<{ id: usize; end: usize }[]>): usize[] {
  let out: usize[] = [];
  for (const l of loops) out.push(l.id);
  return out;
}

// The names a pattern binds are declared where it is tested, as a `let` is.
function declaresNames(
  instance: Ref<Instance>,
  st: Mut<LastUseState>,
  p: Ref<Pattern>,
): void {
  for (const b of bindings(p)) {
    const local = instance.locals.getById(b.id);
    if (local === undefined) continue;
    st.declared.set(local, loopIds(st.loops));
    st.born.set(local, p.end);
    st.matched.set(local, p.end);
  }
}

// The local an id names, or nothing without one.
function localRecord<A extends Lifetime>(
  arenas: Ref<Arenas, A>,
  id: LocalId | undefined,
): Ref<Local, A> | undefined {
  return id !== undefined ? arenas.localOf(id) : undefined;
}

// The node id of what the first optional link of the chain `e` ends, itself included, reads
// through: everything after it may not run.
function optionalBase(e: Ref<Expr>): usize | undefined {
  switch (e.kind) {
    case "member":
    case "index": {
      const inner = optionalBase(e.object);
      return inner !== undefined ? inner : e.optional ? e.object.id : undefined;
    }
    case "call": {
      const inner = optionalBase(e.callee);
      return inner !== undefined ? inner : e.optional ? e.callee.id : undefined;
    }
    case "nonNull":
      return optionalBase(e.expr);
    default:
      return undefined;
  }
}

// What has moved, and what is lent, on either of two ways here. Moves and loans are never changed
// where they are, only replaced, so each state gets copies of its own.
function join(a: Ref<State>, b: Ref<State>): State {
  if (a === null) return b === null ? null : copyState(b);
  if (b === null) return copyState(a);
  let joined = copyState(a);
  for (const k of a.moves.keys())
    if (!b.moves.has(k)) {
      let moved = copyMove(a.moves.get(k)!);
      moved.maybe = true;
      joined.moves.set(k, moved);
    }
  for (const [k, v] of b.moves) {
    const mine = joined.moves.get(k);
    const late = mine?.late !== undefined && v.late === undefined;
    if (mine !== undefined && v.maybe !== true && !late) continue;
    let moved = copyMove(late ? v : (mine ?? v));
    if (mine === undefined || mine.maybe === true || v.maybe === true)
      moved.maybe = true;
    joined.moves.set(k, moved);
  }
  for (const [k, v] of b.loans) {
    const mine = joined.loans.get(k);
    if (mine === undefined) {
      joined.loans.set(k, copyLoan(v));
      continue;
    }
    let both = copyLoan(mine);
    for (const h of v.holders) both.holders.add(h);
    if (v.indirect !== undefined) {
      for (const h of v.indirect) markIndirect(both, h);
    }
    joined.loans.set(k, both);
  }
  return joined;
}

function copyState(s: Ref<NonNullable<State>>): NonNullable<State> {
  let moves = new Map<string, Move>();
  for (const [k, v] of s.moves) moves.set(k, copyMove(v));
  let loans = new Map<f64, Loan>();
  for (const [k, v] of s.loans) loans.set(k, copyLoan(v));
  return { moves, loans };
}

// An error in what runs when a pause is left for good, noting the pause.
function leftAt(e: CompileError, pause: Ref<Pause>): CompileError {
  let out = e;
  out.notes.push(
    noted(
      pause.what === "await" ? "moves.cancelledAt" : "moves.droppedAt",
      [],
      pause.start,
      pause.end,
    ),
  );
  return out;
}

// The note a move's `note` says, from `start` to `end`.
function moveNote(note: string, start: usize, end: usize): Note {
  const parts = note.split(ARG);
  return noted(parts[0]!, parts.slice(1), start, end);
}

function lateNote(at: Ref<Span>): Note {
  return noted("moves.finallyThrows", [], at.start, at.end);
}

function copyMove(m: Ref<Move>): Move {
  let passes = new Map<usize, usize>();
  for (const [loop, pass] of m.passes) passes.set(loop, pass);
  let out: Move = { start: m.start, end: m.end, note: m.note, passes };
  if (m.unassigned !== undefined) out.unassigned = m.unassigned;
  if (m.maybe !== undefined) out.maybe = m.maybe;
  if (m.late !== undefined)
    out.late = { start: m.late!.start, end: m.late!.end };
  if (m.fix !== undefined) {
    const f: Ref<MoveFix> = m.fix!;
    let copied: MoveFix = {
      start: f.start,
      end: f.end,
      name: f.name,
      cloneable: f.cloneable,
    };
    if (f.shorthand !== undefined) copied.shorthand = f.shorthand;
    if (f.needsParens !== undefined) copied.needsParens = f.needsParens;
    if (f.call !== undefined)
      copied.call = { target: f.call!.target, param: f.call!.param };
    out.fix = copied;
  }
  return out;
}

// Whether a match among these statements pauses, outside the functions written in them.
function pausingMatch(statements: Ref<Stmt[]>): boolean {
  let found: boolean[] = [];
  walkWhile({ of: "stmts", node: statements }, (n) => {
    if (found.length > 0 || written(n)) return false;
    if (
      n.of === "expr" &&
      n.node.kind === "match" &&
      pauses({ of: "expr", node: { ...n.node } })
    )
      found.push(true);
    return found.length === 0;
  });
  return found.length > 0;
}

// Whether a node pauses, outside the functions written in it.
function pauses(at: AnyNode): boolean {
  let found: boolean[] = [];
  walkWhile(at, (n) => {
    if (found.length > 0 || written(n)) return false;
    if (pausesHere(n)) found.push(true);
    return found.length === 0;
  });
  return found.length > 0;
}

// What a path of fields and elements starts at.
function startOf(e: Ref<Expr>): Ref<Expr> {
  const from = readFrom(e);
  return from.kind === "member" ? startOf(from.object) : from;
}

// Whether a node is a function written inside the body, which pauses on its own.
function written(n: Ref<AnyNode>): boolean {
  return (
    (n.of === "expr" &&
      (n.node.kind === "arrow" || n.node.kind === "function")) ||
    (n.of === "stmt" && n.node.kind === "function")
  );
}

// Has `names` hold the loan `like`, kept at `at`, under a key of their own: `marked` as held where
// a paused frame moves the reference, or as any other loan beside a marked one.
function heldBeside(
  loans: Mut<Map<f64, Loan>>,
  at: f64,
  like: Ref<Loan>,
  names: Ref<LocalId[]>,
  marked: boolean,
): void {
  if (names.length === 0) return;
  let key = marked ? at + IN_SUBJECT : at - IN_SUBJECT;
  let had = loans.get(key);
  // A key some other place's loan took is left to it.
  if (had !== undefined && had.place !== like.place) {
    key = marked ? key + IN_SUBJECT / 2 : key - IN_SUBJECT / 2;
    had = loans.get(key);
  }
  let twin: Loan =
    had !== undefined && had.place === like.place
      ? copyLoan(had)
      : {
          place: like.place,
          mutable: like.mutable,
          start: like.start,
          end: like.end,
          holders: new Set<LocalId>(),
        };
  for (const n of names) {
    twin.holders.add(n);
    if (like.place === TEMPORARY) markIndirect(twin, n);
  }
  if (marked) twin.inSubject = true;
  loans.set(key, twin);
}

function markIndirect(loan: Mut<Loan>, id: LocalId): void {
  if (loan.indirect !== undefined) loan.indirect.add(id);
  else loan.indirect = new Set<LocalId>([id]);
}

function copyLoan(l: Ref<Loan>): Loan {
  let holders = new Set<LocalId>();
  for (const h of l.holders) holders.add(h);
  let out: Loan = {
    place: l.place,
    mutable: l.mutable,
    start: l.start,
    end: l.end,
    holders,
  };
  if (l.call !== undefined) out.call = l.call;
  if (l.callAt !== undefined) out.callAt = l.callAt;
  if (l.loop !== undefined) out.loop = l.loop;
  if (l.guard !== undefined) out.guard = l.guard;
  if (l.keep !== undefined) out.keep = l.keep;
  if (l.inSubject !== undefined) out.inSubject = l.inSubject;
  if (l.yielded !== undefined) out.yielded = l.yielded;
  if (l.indirect !== undefined) {
    let indirect = new Set<LocalId>();
    for (const h of l.indirect) indirect.add(h);
    out.indirect = indirect;
  }
  return out;
}

function same(a: Ref<State>, b: Ref<State>): boolean {
  if (a === null || b === null) return a === null && b === null;
  if (a.moves.size !== b.moves.size) return false;
  for (const k of a.moves.keys()) if (!b.moves.has(k)) return false;
  return loansKey(a) === loansKey(b);
}

function holdsLate(s: Ref<State>): boolean {
  return s !== null && [...s.moves.values()].some((m) => m.late !== undefined);
}

// Whether what leads from each move to here, in two states with the same moves, is alike.
function lateAlike(a: Ref<State>, b: Ref<State>): boolean {
  if (a === null || b === null) return true;
  for (const [k, v] of a.moves)
    if ((v.late === undefined) !== (b.moves.get(k)?.late === undefined))
      return false;
  return true;
}

// Whether each move in two states with the same move keys has the same `maybe` and
// `unassigned` flags.
function movesAlike(a: Ref<State>, b: Ref<State>): boolean {
  if (a === null || b === null) return true;
  for (const [k, v] of a.moves) {
    const other = b.moves.get(k);
    if (
      (v.maybe === true) !== (other?.maybe === true) ||
      (v.unassigned === true) !== (other?.unassigned === true)
    )
      return false;
  }
  return true;
}

function loansKey(s: Ref<NonNullable<State>>): string {
  let parts: string[] = [];
  for (const [k, l] of s.loans) {
    let holders: string[] = [];
    for (const h of l.holders) holders.push(`${h}`);
    holders.sort();
    if (l.indirect !== undefined && l.indirect.size > 0) {
      let indirect: string[] = [];
      for (const h of l.indirect) indirect.push(`${h}`);
      indirect.sort();
      parts.push(`${k}:${holders.join(",")}/${indirect.join(",")}`);
    } else {
      parts.push(`${k}:${holders.join(",")}`);
    }
  }
  parts.sort();
  return parts.join(";");
}

function identName(p: Ref<Pattern>): string {
  return p.kind === "ident" ? p.name : "";
}

// What a returned reference borrows from: a parameter, by index, or `this`.
export type Origin = usize | "this";
