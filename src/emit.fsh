import {
  bodyOf,
  type Arenas,
  type BodyId,
  type InstanceId,
  type LocalId,
  type Instance,
  type Local,
  type Body,
} from "./arenas.fsh";
import { type Checked } from "./check.fsh";
import {
  crossed as rustCrossing,
  rustInstanceSymbol,
  type Crossing,
} from "./rust.fsh";
import { CompileError, type Source } from "./diag.fsh";
import { isMember } from "./comptime.fsh";
import { RUNTIME, type PrintHost } from "./runtime.fsh";
import type {
  AssignOp,
  BinaryOp,
  Expr,
  ObjectProp,
  Param,
  Pattern,
  Span,
  Stmt,
} from "./parser.fsh";
import { ARRAY, atNamesIn, llvmOf, nameAt, returnOf } from "./layout.fsh";
import {
  idOf,
  jsonAttributes,
  type ArrayType,
  type RecordOf,
  type Typing,
  TypeMap,
  TypeSet,
  type FixedType,
  type MapType,
  type FutureType,
  type HandleType,
  type GeneratorType,
  type DynType,
  type Field,
  digest,
  type ClassType,
  type Numeric,
  type ObjectType,
  type UnionType,
  type Type,
  type TypeRecord,
  type LiteralType,
  literalText,
  integerInfo,
  isInteger,
  shortened,
  LONGEST_ARGUMENTS,
} from "./typing.fsh";
import { nullPointerMember, placedParts, sizeOf } from "./sizes.fsh";
import { NodeMap } from "./nodes.fsh";
import type { Hir } from "./hir.fsh";
import { PlaceFaults, Places } from "./places.fsh";
import { type Value } from "./compilation.fsh";

// What codegen and its parts share: the host they are views over, and codegen's helpers.

// What codegen's parts reach on the Codegen they are views over: its state, the helpers every
// part shares, and the methods a part re-enters a part above it through.
export interface CodegenHost extends PrintHost {
  src: string;
  file: string;
  targetArch: string;
  targetFeatures: Set<string>;
  panic: "unwind" | "abort";
  library: boolean;
  exportPanicHook: string | undefined;
  sources: Source[];
  newlines: Map<string, usize[]>;
  refusals: Map<string, usize>;
  harness: boolean;
  fuzz: boolean;
  leaks: boolean;
  ownership: boolean;
  profile: boolean;
  heapProfile: boolean;
  copies: boolean;
  keepsCheck: boolean;
  debug: boolean;
  failed: string[];
  collecting: boolean;
  fault: CompileError | undefined;
  placeFaults: PlaceFaults;
  instances: InstanceId[];
  names: Map<InstanceId, string>;
  unwinds: "uwtable" | "uwtable personality ptr @__gcc_personality_v0";
  framingOn: boolean;
  site: Span | undefined;
  debuggingOn: boolean;
  marked: Span | undefined;
  frames: boolean;
  globals: string[];
  regexes: Map<string, string>;
  out: string[];
  allocas: string[];
  body: string[];
  temps: usize;
  labels: usize;
  numbered: Map<LocalId, usize>;
  current: InstanceId;
  self: ClassType | undefined;
  captured: Map<LocalId, string>;
  known: NodeMap<Expr, string>;
  stackArrays: Set<usize>;
  // Where the Option an optional chain's link reads through lives, and what it is stored as.
  homes: Map<usize, [string, Type]>;
  // Pre-state `old(...)` slots captured at function entry for `@ensures(...)` runtime checks.
  contractOldSlots: Map<usize, [string, Type]>;
  emitContractExit(this: Mut<this>, returnedValue: string | undefined): void;
  // The operand of the `!` or narrowing `as` being evaluated as where its member lives.
  placing: usize | undefined;
  recording: Map<usize, Recording>;
  handlers: { label: string; slot: string; depth: usize; floor: usize }[];
  finallies: Region[];
  exits: NodeMap<Stmt, { exit: string; next?: string; depth: usize }>;
  pending: { v: string; type: Type; slot?: string; home?: boolean }[];
  floor: usize;
  reserved: NodeMap<Expr, string>;
  // How many statements have been started, and how many of the matches being lowered came after a
  // value a task that stops would lose.
  started: usize;
  behind: usize;
  resuming:
    | {
        type: GeneratorType | FutureType;
        frame: string;
        resumes: string[];
        start: string;
        done: string;
        held: Map<usize, string[]>;
      }
    | undefined;
  framed: Set<string>;
  pointed: Map<InstanceId, Pointers>;
  wanted: Set<InstanceId>;
  unsteady: Set<string>;
  lentMarks: boolean[];
  arms: NodeMap<Stmt, { slot: string; type: Type } | undefined>;
  scopes: Scope[];
  spills: { slot: string; type: Type; v: string }[];
  // Whether the code being emitted unwinds. Its slots, and those a `finally` reads, are used after
  // the temporaries of a paused match are dropped, so aren't kept in the block with them.
  leavingNow: boolean;
  padding: boolean;
  // Whether a helper is being emitted, with the function it is for set aside.
  aside: boolean;
  padSharing: boolean;
  sharedPad: string;
  sharedFrom: string[];
  pads: Map<string, Pad>;
  handing: { v: string; type: Type }[];
  fixed: NodeMap<Expr, string>;
  // The index expressions, by id, a counting loop's condition proves in bounds in the function
  // being compiled, which are read with no check.
  proven: Set<usize>;
  texts: Map<string, string>;
  bigConstants: Map<string, string>;
  cStrings: Map<string, string>;
  emittedTables: Set<string>;
  glue: { drop: TypeMap<Type, string>; copy: TypeMap<Type, string> };
  glueByShape: Map<string, string>;
  comparers: TypeMap<Type, string>;
  sameComparers: TypeMap<Type, string>;
  zeroComparers: TypeMap<Type, string>;
  jsonWriters: TypeMap<Type, string>;
  jsonReaders: TypeMap<Type, string>;
  inspectors: TypeMap<Type, string>;
  awaitsOf: Map<InstanceId, { state: usize; field: usize; type: Type }[]>;
  wheres: Map<InstanceId, Placed[]>;
  reads: Map<InstanceId, Set<InstanceId>>;
  ranComptime: Set<InstanceId>;
  startUpConsts: Set<InstanceId>;
  // Those the start-up code emitted so far has made, which the rest of it reads freely.
  startUpMade: Set<InstanceId>;
  filledConsts: Set<InstanceId>;
  computedDrops: Map<string, InstanceId>;
  rechecked: Set<InstanceId>;
  reemitted: usize;
  takenNames: string[];
  stale: Set<string>;
  programWide: string;
  combinePolls: TypeMap<FutureType, string>;
  // The poll made for each future no function of the program's makes.
  waitPolls: TypeMap<Type, string>;
  groupPolls: TypeMap<FutureType, string>;
  groupFails: Map<string, string>;
  cancelled: Set<InstanceId>;
  stringers: TypeMap<Type, string>;
  constantGlobals: Map<InstanceId, string>;
  runtimeConsts: Set<InstanceId>;
  uncopyable: Set<string>;
  settledOutput: boolean;
  elementDrops: TypeMap<Type, string>;
  callbacks: Map<string, string>;
  settlers: Map<string, [string, string]>;
  jsErrorTags: Map<string, string>;
  jsErrorDrops: Map<string, string>;
  jsSite: Span | undefined;
  // Where the package declaration a value being read out of JS came from, which a mismatch names.
  jsDeclared: string | undefined;
  vtables: Map<string, string>;
  // Each vtable's slots by its name, so a call through a Dyn whose vtable is known calls its slot.
  vtableSlots: Map<string, string[]>;
  fnIdentityGlobal(this: Mut<this>, bodyId: BodyId): string;
  // The value and vtable of the Dyn last boxed, and the vtable each `const` Dyn was declared with
  // a value boxed in place, in the function being compiled.
  boxed: { dyn: string; vtable: string } | undefined;
  knownTables: Map<LocalId, string>;
  orders: Map<string, string>;
  sorts: Set<string>;
  foreign: Set<string>;
  cStructs: TypeMap<Type, string>;
  cLines: string[];
  cShims: Map<string, string[]>;
  cCallers: Set<string>;
  cGlobals: Set<string>;
  threadLocalGlobal(this: Mut<this>, name: string): string;
  release: boolean;
  declaredRust: Set<string>;
  rustDrops: Set<string>;
  generatorOf: TypeMap<GeneratorType, InstanceId>;
  futureOf: TypeMap<FutureType, InstanceId>;
  taken: Map<string, string>;
  helperTypes: Map<string, string>;
  glued: TypeSet<FutureType | DynType>;
  shares: Map<InstanceId, Share>;
  pairs: Map<LocalId, string>;
  main: InstanceId;
  start: string[];
  filled: string[];
  // An instance by its id, and the one being emitted.
  inst(id: InstanceId): Ref<Instance>;
  bodyAt(id: InstanceId): Ref<Body>;
  statementsAt(id: InstanceId): Ref<Stmt[]>;
  cur(): Ref<Instance>;
  resumeAt(label: string): void;
  comptimeAt(
    instance: InstanceId,
    s: Ref<Extract<Stmt, { kind: "comptime" }>>,
  ): void throws CompileError;
  loc(id: LocalId): Ref<Local>;
  llvm(t: Type): string;
  // The type of the frame a generator or future runs in.
  frameType(t: Type): string;
  // Instances made while compiling, as comptime makes, are named once they are met.
  symbol(this: Mut<this>, i: InstanceId): string;
  // A function's symbol as code that reaches it other than by a direct call names it: the entry
  // taking every value as one, made for it when its body takes some through pointers.
  valueSymbol(this: Mut<this>, i: InstanceId): string;
  // The mutable global function-pointer slot for `i` when hot-patching is active, or undefined.
  hotPatchSlot(this: Mut<this>, i: InstanceId): string | undefined;
  // What of a function goes through pointers: nothing for C and Rust functions, generators and
  // futures, comptime parameters or closures a shared body is given as pairs.
  pointers(this: Mut<this>, i: InstanceId): Pointers;
  recOf<T extends Type>(
    t: T | undefined,
  ): RecordOf<Exclude<T, string>> | undefined;
  kindOf(t: Type | undefined): TypeRecord["kind"] | undefined;
  isRef(t: Type): boolean;
  // Whether indexing a value reads an element: an array's, or a fixed array's, through a
  // reference too.
  indexes(t: Type): boolean;
  relays(this: Mut<this>, from: Type, to: DynType): boolean;
  // What a reference points to, or the type itself.
  referent(t: Type): Type;
  // Whether a value of the type holds a Rust handle or an instance with a disposer, which only move.
  moveOnly(t: Type): boolean;
  // The typed tree of the function being emitted, and what the check recorded on its nodes.
  tree(): Ref<Hir>;
  hirFor(id: InstanceId): Hir;
  typeAt(e: Ref<Expr>): Type | undefined;
  typeById(id: usize): Type | undefined;
  typed(e: Ref<Expr>): boolean;
  coercionAt(e: Ref<Expr>): Type | undefined;
  coerced(e: Ref<Expr>): boolean;
  localAt(n: Ref<Expr | Stmt | Param | ObjectProp>): LocalId | undefined;
  localById(id: usize): LocalId | undefined;
  callOf(e: Ref<Expr>): InstanceId | undefined;
  callById(id: usize): InstanceId | undefined;
  called(e: Ref<Expr>): boolean;
  setterOf(e: Ref<Expr>): InstanceId | undefined;
  jumpAt(s: Ref<Stmt>): usize | undefined;
  // Sets the function being emitted aside and starts an empty one, which keeps no frame and
  // carries no debug marks.
  setAside(this: Mut<this>): Emission;
  // The slot a value a loop's choice makes is kept in while the loop runs, by its expression's id.
  loopHomes: Map<usize, string>;
  // Sets aside the instructions of the function being emitted, keeping what it has pending and
  // its scopes, while a helper with no values of its own is made.
  setAsideBody(this: Mut<this>): Emission;
  relocateHeld(
    this: Mut<this>,
    i: usize,
    whole: string,
    parts: Ref<{ type: Type; at: usize }[]>,
  ): void;
  takeUpBody(this: Mut<this>, saved: Emission): void;
  // Starts an empty function in place of the one being emitted.
  startFresh(this: Mut<this>): void;
  // Takes up again a function `setAside` set aside.
  takeUp(this: Mut<this>, saved: Emission): void;
  // The places of the function being emitted, as the move check read them.
  places(this: Mut<this>): Places<Instance>;
  // Says an expression is evaluated next only to be looked at.
  looksAt(this: Mut<this>, given: Ref<Expr>, finished: boolean): void;
  // Whether what `e` reads is done with when the statement ends, when `looksAt` said so.
  finishes(this: Mut<this>, e: Ref<Expr>): boolean;
  // Whether `looksAt` marked `e` as read only to look at, consuming the mark.
  wasLooked(this: Mut<this>, e: Ref<Expr>): boolean;
  // A field held as a `from`, as the `to` it is looked at as, when `looksAt` said so.
  lookedAt(
    this: Mut<this>,
    e: Ref<Expr>,
    v: string,
    from: Type,
    to: Type,
  ): string | undefined;
  // `v` as a `to` nothing will drop or keep, all the blocks made for it in the frame.
  framedAs(this: Mut<this>, v: string, from: Type, to: Type): string;
  // Where `at` is, as a generated name may say it: the function it is in, without a generic
  // instance's hash, and its offset from that function's start, so the name doesn't move when
  // code before the function does or another instance of it asks first.
  siteName(this: Mut<this>, at: Ref<Span>): string;
  // The part of a generated symbol telling `owner` apart in its family: all 64 bits of a hash of its
  // description rather than a count, so it is the same in every program making it, whatever order
  // its parts are made in. Owners described alike get numbered suffixes, in the order they come.
  stableId(
    this: Mut<this>,
    family: string,
    description: string,
    owner: string,
  ): string;
  // A top-level const holding an aggregate lives in a global, filled once before main runs (or
  // as a library loads) and only ever read; its arrays and strings are never freed.
  constantGlobal(this: Mut<this>, c: InstanceId): string;
  // Where a const made at start-up lives, the read panicking while it isn't made.
  startUpRead(this: Mut<this>, c: InstanceId, at: Ref<Span>): string;
  // Puts a const just made, in its `global`, first in line to be dropped, when its drop runs code.
  madeNow(this: Mut<this>, c: InstanceId, global: string): void;
  // Whether dropping a value of the type may run the program's own code.
  dropRuns(this: Mut<this>, t: Type): boolean;
  // Comptime gives what can be built into the program: numbers, booleans, strings, and arrays,
  // Maps, Sets, objects, instances, unions and enums of them; a top-level const may also hold an Atomic or
  // a Lock.
  bakeable(this: Mut<this>, type: Type, at: Ref<Span>, constant: boolean): void;
  deferred(this: Mut<this>, e: CompileError): void;
  // A union as one number type: whichever number it holds, converted. Whoever asks has ruled out
  // its members that aren't numbers.
  numberOf(this: Mut<this>, v: string, union: UnionType, to: Numeric): string;
  // A pipe's hidden topic is named `%`, which an LLVM name can't start with.
  // A loop's condition and update run again after its body, which may leave first: each C
  // string they make gets its slot in the loop's scope up front, so every way out drops it.
  reserveC(this: Mut<this>, e: Ref<Expr>): void;
  // A C string's buffer, owned by the enclosing block as an array of bytes it frees at its end;
  // a scope a match or a pipe opens isn't a block. A loop's condition makes one each time round,
  // so the slot drops what it holds first. C would read only up to a NUL inside, so a string
  // holding one can't cross, as Rust's `CString` refuses it.
  forC(this: Mut<this>, s: string, at: Ref<Expr>): string;
  // Notes that `e` is about to be evaluated, when a match in its statement runs after it.
  began(e: Ref<Expr>): void;
  // Whether what its statement evaluated before a match may be held outside the frame: anything
  // was emitted for it, so it isn't all constants.
  heldBefore(e: Ref<Expr>): boolean;
  // Checks that the argument a type predicate's call narrows holds what `answer` says it does.
  predicateCheck(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    answer: string,
  ): void;
  // A map's entry: its state, hash and key bits for the runtime, then its key and value.
  entryType(t: MapType): string;
  // Which parameters of the method, constructor or static a call takes are written with `?`.
  optionalAt(call: Ref<Expr>): boolean[];
  // The site whose calls the function being emitted is making now.
  siteNow(): Span | undefined;
  // A stored callable, which crosses into JS as a function.
  isCallback(t: Type): boolean;
  // A stored Promise, which crosses into JS as a promise.
  isPromised(t: Type): boolean;
  resolved(node: Ref<Expr | Stmt | Param | ObjectProp>): LocalId;
  // What a landing pad here drops: the statement's values `held`, then every scope's variables.
  liveKey(held: Ref<Kept[]>): string;
  // Whether a value of the type owns memory it gives back when dropped: a string, or anything
  // holding one by value.
  needsDrop(type: Type | undefined): boolean;
  // Where an instance with a disposer keeps the marker `new` sets, through any bases, or nothing
  // for a class without one.
  liveAt(c: ClassType): usize[] | undefined;
  // The parts of an aggregate value, each with its index: an instance's embedded base, then its
  // fields; an object's or a closure's fields.
  parts(type: Exclude<Type, string>): [Type, usize][];
  // The helper emptying the place at an address and dropping what it held.
  clearer(this: Mut<this>, type: Exclude<Type, string>): string;
  // Whether a drop, or a copy, of `type` takes it through the address of a slot holding it.
  byPointerGlue(type: Type): boolean;
  // The parts of a value with them: an array's elements, an object's fields by name, an
  // instance's fields as declared, a base's first, a union's member, an enum's member tagged by
  // its name as serde writes it.
  // A type parameter's type as written, or the type itself.
  asWritten(t: Type): Type;
  // The class `written` spells where `lowered` is a class, or `lowered` itself.
  classShape(written: Type, lowered: Exclude<Type, string>): ClassType;
  // The record of `written` where it has the same shape as `lowered`.
  writtenShape(
    written: Type,
    lowered: Exclude<Type, string>,
  ): Exclude<Type, string> | undefined;
  // A class's fields JSON writes, a base's first, each with where it sits in the instance.
  // An object's fields as JSON writes them, typed and marked optional as the object was written.
  objectJsonFields(object: ObjectType, as: Ref<Field[]>): JsonField[];
  // Read, a field keeps the refinements it was written with, so each is checked.
  jsonFields(c: ClassType, read: boolean, codec: boolean): JsonField[];
  printedType(a: Ref<Expr>): Type;
  // An object's fields in the order its written type spells them, when that type has as many.
  spelledFields(written: Type, object: ObjectType): Field[];
  // Whether converting a value moves some of it into a recursive type's block.
  boxes(this: Mut<this>, from: Type, to: Type): boolean;
  // Whether running an expression might change a place: it assigns, updates or calls.
  writes(e: Ref<Expr>): boolean;
  // The slot of a parameter taken as a closure's address and code that `e` names.
  pairOf(e: Ref<Expr>): string | undefined;
  // `file:line:col` of an expression, in the program or the std library.
  // `file:line:col` of `at`.
  placeOf(at: Ref<Span>): string;
  // A tuple's fixed elements in order, with where each is in its fields, and its rest array's.
  tupleOrder(
    t: ObjectType,
  ): [{ f: Field; i: usize }[], { f: Field; i: usize } | undefined];
  tupleTailOrder(t: ObjectType): { f: Field; i: usize }[];
  // Whether an expression is an Option a link of an optional chain reads through.
  unwraps(object: Ref<Expr>): boolean;
  throwing(returns: Type, throws: Type): string;
  // What polling a future gives: a tag, pending (0), ready (1) or failed (2), then the value it
  // gives and the error it throws, each `{}` when there is none.
  pollType(f: FutureType | HandleType): string;
  // An Error subclass built directly in codegen: sets name, message, cause and stack frames.
  errorStruct(
    this: Mut<this>,
    cls: Type,
    name: string,
    message: string,
  ): string;
  // A JsError from the box of what JS threw at `thrown`: named, its message read from the value,
  // which it keeps.
  jsError(this: Mut<this>, thrown: string, error: ClassType): string;
  // An IoError from the parts the runtime gave at `parts`: its message, code, system call and
  // path, the path empty where the runtime gave none.
  ioError(this: Mut<this>, parts: string, io: ClassType): string;
  // A task's name and user spawn site for the task inspector. Std spawns pass null as site so
  // the runtime inherits the enclosing user frame's site.
  taskName(this: Mut<this>, future: FutureType | DynType): string;
  taskSite(this: Mut<this>, at: Ref<Span>): string;
  // The size of an LLVM type in bytes, as a constant.
  sizeOf(type: string): string;
  // The explicit alignment an alloca or global of `t` needs beyond LLVM's natural alignment, or undefined.
  alignOf(t: Type): usize | undefined;
  // Allocates a stack slot for `t`, adding `, align N` when `t` is over-aligned.
  allocaOf(this: Mut<this>, t: Type): string;
  // What the runtime needs to run a future as a task, made once per future type: a poll that
  // writes the result into the task's output and says pending (0), ready (1), failed (2) or
  // panicked (3); a drop of the frame where it stopped; and a drop of the output it gave.
  taskGlue(
    this: Mut<this>,
    future: FutureType | DynType,
    abortable: boolean,
  ): [string, string, string];
  // A pointer to the base embedded in an instance of `from`, through as many bases as it
  // takes to reach `to`.
  upcast(this: Mut<this>, ptr: string, from: ClassType, to: ClassType): string;
  // Where a method's receiver lives. A temporary, such as a call's or a getter's result,
  // gets a slot. A method that `owns` its object drops it: one in place is left empty, and one
  // in a slot is a copy of its own.
  receiver(this: Mut<this>, object: Ref<Expr>, owns: boolean): string;
  receiverOf(
    this: Mut<this>,
    object: Ref<Expr>,
    owns: boolean,
    mutable: boolean,
  ): string;
  // A pointer to a value lent as a `to`, and where one that a copy would change apart from lives.
  borrowed(this: Mut<this>, e: Ref<Expr>, to: Type): string;
  borrowedAs(this: Mut<this>, e: Ref<Expr>, to: Type, mutable: boolean): string;
  placed(this: Mut<this>, e: Ref<Expr>): string | undefined;
  // A closure made for its call, as in `(() => f(xs))()`, moves into the slot the call runs on.
  // Its body may move a capture out of that slot, so what it leaves is dropped from the slot
  // once the call returns, not from the value as it was made.
  calledClosure(this: Mut<this>, callee: Ref<Expr>): string;
  // An expression's value, copied down to the declared type it meets when that is narrower.
  // A value the expression made is released when the statement ends, unless `consume` takes it.
  value(this: Mut<this>, e: Ref<Expr>, consume: boolean): string;
  // The calls an expression makes are made from its site, once its operands' own calls are done.
  evaluate(this: Mut<this>, e: Ref<Expr>): string;
  // Whether an 'as' widens to a type that isn't a number, rather than converting a number or
  // checking a union's tag.
  // Whether an `as` picks members out of a union, checking its tag.
  narrowedPlace(this: Mut<this>, at: string, whole: Type, want: Type): string;
  narrowsUnion(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "as" | "satisfies" }>>,
  ): boolean;
  takesOperand(this: Mut<this>, e: Ref<Expr>): boolean;
  castAs(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "as" | "satisfies" }>>,
    given: string,
    from: Type,
    to: Type,
    taken: boolean,
  ): string;
  // A SIMD constructor or method the checker recorded, by its operation.
  simdCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    op: string,
  ): string;
  // A new lock's word, free: 0, or in a debug build minus the id lock-order checking gives a
  // Lock or shared value made at `at`.
  lockWord(this: Mut<this>, checked: boolean, at: Ref<Span>): string;
  // Takes a lock word, panicking if this thread already holds it, which would wait forever, or
  // if a task panicked holding it, which leaves it held over a value it may have half changed.
  takeLock(this: Mut<this>, word: string, at: Ref<Span>, take: string): void;
  // Marks an Rc's value read or changed for a callback, panicking where the two would overlap.
  borrowRc(
    this: Mut<this>,
    word: string,
    at: Ref<Span>,
    reading: boolean,
  ): void;
  // A wait's frame given an AbortSignal, its last argument: a count on it goes in the frame.
  signalled(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    future: FutureType,
    frame: string,
  ): string;
  // A new `AbortError`, its message a literal.
  abortError(this: Mut<this>, type: Type): string;
  // `for...of` over a Map's entries or a Set's members, in insertion order. The table's pointer
  // and the entry reached live in slots, so a generator's loop may stop at a `yield`; the loop
  // owns the table only when it was made for it.
  mapLoop(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
    t: MapType,
  ): void;
  mapViewLoop(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
    right: Ref<Expr>,
    t: MapType,
    view: "keys" | "values" | "entries",
  ): void;
  // A method of a JS object called with it as `this`, its result read as `gives` says, or
  // dropped when the call's value goes unused.
  jsMethod(
    this: Mut<this>,
    object: string,
    name: string,
    args: Ref<Expr[]>,
    gives: Type | undefined,
    what: string,
    at: Ref<Expr>,
  ): string | undefined;
  // `v.call(...)` or `v.invoke("m", ...)` on the JsValue box `handle`, raising a JsError when JS
  // throws.
  jsInvoke(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    handle: string,
    invoking: boolean,
  ): string;
  // A JsValue read as the type its declaration gives it, checked, giving up its box: `what` says
  // what gave it, as "'f' from 'pkg' gave". A union takes the first member the JS value is.
  fromJs(
    this: Mut<this>,
    box: string,
    type: Type,
    what: string,
    at: Ref<Span>,
  ): string;
  // A Fish callback's error as the JS value JS throws for it, in a box of its own.
  thrownToJs(this: Mut<this>, v: string, type: Type): string;
  // JavaScript's String(x) of a value, a new string.
  jsText(this: Mut<this>, v: string, type: Type): string;
  // A value moved into a new Dyn's block, with the vtable of its type for the Dyn's interface.
  box(this: Mut<this>, v: string, type: Type, to: DynType): string;
  // A slot of a socket task's frame, and a name for what is read from it.
  taskField(
    this: Mut<this>,
    inner: Type,
    at: string,
    i: usize,
  ): [string, string];
  // A receiver whose method is known present or absent still runs, as JavaScript reads it, unless
  // it is a place, whose reading does nothing; a value it makes is dropped.
  ranFor(this: Mut<this>, object: Ref<Expr>): void;
  slot(this: Mut<this>, local: LocalId): string;
  statement(this: Mut<this>, s: Ref<Stmt>): void;
  effect(this: Mut<this>, e: Ref<Expr>): void;
  // A copy of a value, holding its own reference to each string in it.
  copied(this: Mut<this>, v: string, type: Type): string;
  // In a `--copies` build, counts `count` values of `type` a clone puts in a block of its own.
  cloned(this: Mut<this>, type: Type, count: string): void;
  // Gives up a value: releases a reference to everything it owns. Outside a landing pad, a
  // disposer or a Rust drop that panics in it unwinds through what is live here.
  dispose(this: Mut<this>, v: string, type: Type): void;
  // Empties a large place and drops what it held, giving whether it did; any other is left to its
  // caller.
  cleared(this: Mut<this>, at: string, type: Type): boolean;
  droppedAt(this: Mut<this>, at: string, v: string, type: Type): void;
  // Turns the bytes of a value at `at` into a copy of it there.
  copiedAt(this: Mut<this>, at: string, type: Type): void;
  // The function that drops what a value of an aggregate type owns, or returns a copy of it,
  // part by part, or for a union, in the member it holds. It is named before it is made, so a
  // type holding itself calls it.
  helper(
    this: Mut<this>,
    kind: "drop" | "copy",
    type: Exclude<Type, string>,
  ): string;
  // An argument's description: its kind and value, and for a value with parts its String(x) when
  // `need.text` and its inspect tree, cut at `need.depth`, when that isn't -1. A union is
  // described by its member.
  describe(
    this: Mut<this>,
    at: string,
    v: string,
    type: Type,
    need: Ref<{ text: boolean; depth: i64; json: boolean }>,
    start: string,
  ): void;
  // A value's tree for the runtime's layout, through the function made for its type when it
  // has parts. The type as written is kept beside the lowered one, for how fields were spelled.
  // `depth` is how deep in the printed value this one sits, as Node counts it.
  inspectTree(this: Mut<this>, v: string, type: Type, depth: string): string;
  // A string-keyed Map's live entries, in the order they went in, as an object's fields.
  jsonEntries(
    this: Mut<this>,
    w: string,
    map: string,
    t: MapType,
    written: Type,
  ): void;
  // A union's value, written as the member its tag says it holds.
  jsonMember(
    this: Mut<this>,
    w: string,
    v: string,
    t: UnionType,
    written: Ref<Type[]>,
  ): void;
  // `FixedArray.filled<T, N>(v)`: a copy of `v` in each slot but the last, which takes `v`
  // itself, filled in a loop so a large one stays small.
  fixedFilled(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    type: FixedType,
  ): string;
  fromFixed(this: Mut<this>, e: Ref<Extract<Expr, { kind: "call" }>>): string;
  fixedFrom(this: Mut<this>, e: Ref<Extract<Expr, { kind: "call" }>>): string;
  // Whether an expression makes a value of its own, rather than reading one that lives somewhere.
  // A conditional or `??` makes one from whichever side it gives.
  fresh(this: Mut<this>, eGiven: Ref<Expr>): boolean;
  // Each element of the array at `from` cloned onto the array at `out`; with `inner`, each element
  // is an array whose elements, of type `inner`, are cloned instead, as `flat` does.
  cloneAll(
    this: Mut<this>,
    out: string,
    from: string,
    element: Type,
    inner: Type[],
  ): void;
  // `String.fromCharCode` and `String.fromCodePoint` over their gathered array, a temporary the
  // statement releases.
  stringBuilt(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    kind: "units" | "points",
  ): string;
  run(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
  ): string | undefined;
  // The "panicked at" line for a panic the runtime raises at an expression.
  panicAt(this: Mut<this>, at: Ref<Span>): string;
  // Panics, as Rust's indexing does, unless a `usize` index is below a length. A rest tuple's
  // array is named as the tuple, its `before` fixed elements counted in.
  bounds(
    this: Mut<this>,
    length: string,
    index: string,
    at: Ref<Span>,
    before: i64,
  ): void;
  // The arguments `passed` gives the parameters a function's body borrows, with their types.
  lentArgs(
    this: Mut<this>,
    target: InstanceId,
    passed: Ref<string[]>,
    given: usize,
  ): [string, Type, usize][];
  // A call of a function's body taking its large values through pointers: each such argument
  // stored in a slot of its own, which the callee takes over, and a slot for its result. None when
  // the function takes every value as one, or when the arguments don't read as its parameters.
  byPointers(
    this: Mut<this>,
    target: InstanceId,
    passed: Ref<string[]>,
    given: usize,
  ): { call: string; sret: string | undefined } | undefined;
  // Whether `target` takes a leading `ptr %env` for uniform tail-dispatch calls.
  hasTailEnv(target: InstanceId): boolean;
  // A value loaded from a slot.
  loaded(this: Mut<this>, from: string, type: string): string;
  // An argument as it crosses to a Rust shim, noting in `given` what is given up once Rust has
  // made its own of it. `lent`: an array read from where it is spilled, as a lent one is.
  rustPass(
    this: Mut<this>,
    c: Ref<Crossing>,
    t: Type,
    v: string,
    given: Mut<RustGiven[]>,
    lent: boolean,
  ): string[];
  // What an argument gave Rust is given up once the shim returns: an owned string dropped, and
  // an owned array given up once Rust has its elements, which leaves only the buffer when they
  // are Rust values Rust took.
  rustGiveUp(this: Mut<this>, g: Ref<RustGiven>): void;
  // The IR type a function returns: its value, or for a throwing one, whether it failed, then
  // its value (`{}` for none) and its error.
  resultType(this: Mut<this>, i: InstanceId): string;
  lazyRead(this: Mut<this>, c: InstanceId, at: Ref<Span>): string;
  pureInitializer(c: InstanceId): boolean;
  stylesheet(this: Mut<this>): string;
  cParams(this: Mut<this>, i: InstanceId): string;
  answer(
    this: Mut<this>,
    v: string | undefined,
    yields: Type,
    returns?: Type,
    returned?: string,
  ): string;
  leaving(this: Mut<this>, generator: GeneratorType, slot: string): void;
  // An error raised by a `throw` or a failed call, which goes to the innermost catch, or else
  // leaves the function with it.
  raised(this: Mut<this>, at: Ref<Expr | Stmt>, error: string): void;
  // Writes a value to a place, giving the assignment's value: what was written, or, for a setter,
  // which keeps what it is given, a copy of its own released when the statement ends.
  store(
    this: Mut<this>,
    targetGiven: Ref<Expr>,
    result: string,
    at?: Expr,
  ): string;
  // Keeps a value being assigned pending while its target's path runs, which may panic. Gives
  // whether it waits, for `letGo`.
  holding(this: Mut<this>, v: string, type: Type): boolean;
  // Takes a value `holding` kept pending off again, once nothing before its write can panic.
  letGo(this: Mut<this>, v: string, held: boolean): void;
  // Where an assignment target lives: a variable's slot, or a field inside one.
  address(this: Mut<this>, targetGiven: Ref<Expr>, write?: boolean): string;
  // A field read a check narrowed to one member, whose place is inside its union's payload,
  // where it is stored as it is read.
  inPayload(this: Mut<this>, e: Ref<Expr>): boolean;
  // Whether an expression names somewhere a value lives: a variable, `this`, or a field of one,
  // but not a variable narrowed to part of a union, an enum's member or a union's shared field.
  // `unwrapping` counts what a `!` or a narrowing `as` reads out of such a place, as a reference
  // to it does; a move out of one empties the place it reads instead.
  lendable(this: Mut<this>, eGiven: Ref<Expr>, unwrapping: boolean): boolean;
  // Whether a field is read from its place, though its holder is read as a copy in new blocks.
  partOfRemade(this: Mut<this>, given: Ref<Expr>): boolean;
  // The type a place is stored as. Read through a type parameter's bound, a field may have a
  // wider type than the one it is stored with.
  stored(this: Mut<this>, eGiven: Ref<Expr>): Type;
  concat(this: Mut<this>, a: string, b: string): string;
  // A value as a string, written as JavaScript's `String(x)` would; a number's is a new string,
  // released when the statement ends.
  written(this: Mut<this>, v: string, type: Type): string;
}

// Every instance to compile, as records.
export function compiledOf(checked: Ref<Checked>): Ref<Instance>[] {
  let out: Ref<Instance>[] = [];
  for (const i of checked.instances)
    out.push(checked.tables.arenas.instanceOf(i));
  return out;
}

export const HEX_DIGITS = "0123456789ABCDEF";

// A byte as two hexadecimal digits.
export const hexByte = (b: usize): string =>
  `${HEX_DIGITS[b >> 4]!}${HEX_DIGITS[b & 15]!}`;

export const COMPARISON = new Map<BinaryOp, string>([
  ["===", "eq"],
  ["!==", "ne"],
  ["<", "slt"],
  ["<=", "sle"],
  [">", "sgt"],
  [">=", "sge"],
]);

// Float comparisons are false for NaN, except `!==`, as in JavaScript.
export const FLOAT_COMPARISON = new Map<BinaryOp, string>([
  ["===", "oeq"],
  ["!==", "une"],
  ["<", "olt"],
  ["<=", "ole"],
  [">", "ogt"],
  [">=", "oge"],
]);

export function floatArithmetic(op: BinaryOp): string {
  return op === "+"
    ? "fadd"
    : op === "-"
      ? "fsub"
      : op === "*"
        ? "fmul"
        : op === "/"
          ? "fdiv"
          : "frem";
}

// Added to a shared block's or an Rc's count of handles while what it holds is disposed where it is.
export const DISPOSING = String((1 as i64) << 62);

// Every function has unwind tables, and when panics unwind, the C personality, whose cleanups
// run a panic's drops.
export const UNWINDS = "uwtable personality ptr @__gcc_personality_v0";

// An argument described for the runtime's util.format routine: its kind, an integer's or a
// boolean's value, a float's, a string or String(x), an inspect tree, and JSON text.
export const FARG = "{ i32, i64, double, ptr, ptr, ptr }";

export const FARG_KINDS: {
  string: i32;
  int: i32;
  uint: i32;
  float: i32;
  boolean: i32;
  null: i32;
  parts: i32;
  digits: i32;
  bigint: i32;
} = {
  string: 0,
  int: 1,
  uint: 2,
  float: 3,
  boolean: 4,
  null: 5,
  parts: 6,
  digits: 7,
  bigint: 8,
};

// Whether a socket future's address is a path rather than a host and port: a Unix socket's, or
// std's own TCP-typed socket on a path, whose leaf gives the socket type where TCP's gives void.
export function onPath(typing: Ref<Typing>, of: Type): boolean {
  if (typeof of === "string") return false;
  const r = typing.rec(of);
  return r.kind === "block" && r.which !== "UdpSocket";
}

// A float constant as LLVM writes one exactly: the bits of the double holding it, which for
// an f32 must be a float's value.
export function floatConstant(value: f64, type: "f32" | "f64"): string {
  let view = new DataView(new ArrayBuffer(8));
  // An f32's value is the double nearest it, read back from the float's own four bytes.
  if (type === "f32") {
    view.setFloat32(0, value);
    value = view.getFloat32(0);
  }
  view.setFloat64(0, value);
  let out = "0x";
  for (let i: i64 = 0; i < 8; i++) out += hexByte(view.getUint8(i) as usize);
  return out;
}

// The callee of a call or invoke line, as `/^(?:%\S+ = )?(?:call|invoke) [^@%]*([@%][^(]*)\(/`
// reads it. String tests, not a regex: it runs on every line a framed build emits.
// The type a line stores when it stores a struct or an array, which copies it, rather than empties
// the place it is in.
export function structStored(line: string): string | undefined {
  if (!line.startsWith("store {") && !line.startsWith("store ["))
    return undefined;
  let depth = 0;
  for (let i: usize = 6; i < line.length; i++) {
    const c = line.charCodeAt(i);
    if (c === 0x7b || c === 0x5b) depth++;
    else if ((c === 0x7d || c === 0x5d) && --depth === 0)
      return line.startsWith(" %", (i + 1) as i64)
        ? line.slice(6, (i + 1) as i64)
        : undefined;
  }
  return undefined;
}

export function calleeOf(line: string): string | undefined {
  let at: i64 = 0;
  if (line.startsWith("%")) {
    const space = line.indexOf(" ");
    if (space < 2 || !line.startsWith(" = ", space)) return undefined;
    at = space + 3;
  }
  if (line.startsWith("call ", at)) at += 5;
  else if (line.startsWith("invoke ", at)) at += 7;
  else return undefined;
  const [sign, percent] = [line.indexOf("@", at), line.indexOf("%", at)];
  const start =
    sign < 0 ? percent : percent < 0 || sign < percent ? sign : percent;
  if (start < 0) return undefined;
  const open = line.indexOf("(", start + 1);
  return open < 0 ? undefined : line.slice(start, open);
}

export const FRAME = "{ ptr, ptr, ptr }";

// The files of std's built-in modules, such as `std:path` and `std:engine`.
export const BUILT_IN = /^std:/;

// The callees a frame's site needn't be stored before, besides `@llvm.*` intrinsics: printing and
// reference counts, none of which panics or calls back into Fish.
export const QUIET = new Set<string>([
  "@printf",
  "@dprintf",
  "@fflush",
  "@fsh_rt_str_retain",
  "@fsh_rt_str_release",
  "@fsh_rt_preempt",
  "@fsh_rt_alloc_budget_enter",
  "@fsh_rt_alloc_budget_exit",
  "@fsh_rt_alloc_budget_resume",
  "@fsh_rt_alloc_budget_leave",
  "@fsh_rt_alloc_budget_drop",
]);

// The helper families made for one type, which `fishc demangle` names by that type.
export const TYPED_HELPERS = new Set<string>([
  "drop",
  "clear",
  "copy",
  "element.drop",
  "eq",
  "json",
  "json.read",
  "text",
  "insp",
  "sort.order",
  "hash",
  "key.hash",
]);

// A name inside LLVM's quotes. A generic class's instance is named by its type arguments, and a
// test or member by its name, which may hold quotes, backslashes, control bytes, or non-ASCII
// bytes, so every byte outside printable ASCII (plus `"` and `\`) is hex-escaped as LLVM spells it.
export function quoted(name: string): string {
  let clean = true;
  for (let i: usize = 0; i < name.length; i++) {
    const c = name.charCodeAt(i);
    if (c < 0x20 || c >= 0x7f || c === 0x22 || c === 0x5c) {
      clean = false;
      break;
    }
  }
  if (clean) return name;
  return escaped(wtf8(name));
}

// A type as DWARF describes it to a debugger, written inline: numbers and booleans as base types,
// objects and class instances as structures of their fields, `depth` deep, since a class may hold
// itself; anything else as a structure of its size and name alone.
export function debugType(typing: Ref<Typing>, t: Type, depth: usize): string {
  const [bytes, align] = sizeOf(typing, t);
  const name = `"${quoted(typing.show(t))}"`;
  // A scalar is a typedef of its base type: lldb names a C unit's base types by their encoding and
  // size, as `long` or `bool`, but shows a typedef's own name.
  if (isInteger(t))
    return `!DIDerivedType(tag: DW_TAG_typedef, name: ${name}, baseType: !DIBasicType(name: ${name}, size: ${bytes * 8}, encoding: ${integerInfo(t).signed ? "DW_ATE_signed" : "DW_ATE_unsigned"}))`;
  if (t === "f32" || t === "f64")
    return `!DIDerivedType(tag: DW_TAG_typedef, name: ${name}, baseType: !DIBasicType(name: ${name}, size: ${bytes * 8}, encoding: DW_ATE_float))`;
  if (t === "boolean")
    return `!DIDerivedType(tag: DW_TAG_typedef, name: ${name}, baseType: !DIBasicType(name: ${name}, size: 8, encoding: DW_ATE_boolean))`;
  const kind = typeof t === "string" ? undefined : typing.kindOf(t);
  let members: string[] = [];
  // A string's, an array's and a union's parts are named as no field can be: the lldb display
  // rules `fishc debug` loads, in src/runtime/fish_lldb.py, recognize them by those names.
  if (t === "string")
    members.push(
      debugMember(
        "(text)",
        `!DIBasicType(name: "u64", size: 64, encoding: DW_ATE_unsigned)`,
        8,
        0,
      ),
    );
  else if (kind === "array" && depth < 3) {
    const element = debugType(
      typing,
      typing.rec(t as ArrayType).element,
      depth + 1,
    );
    const count = `!DIBasicType(name: "usize", size: 64, encoding: DW_ATE_unsigned)`;
    members.push(
      debugMember(
        "(buffer)",
        `!DIDerivedType(tag: DW_TAG_pointer_type, baseType: ${element}, size: 64)`,
        8,
        0,
      ),
    );
    members.push(debugMember("(length)", count, 8, 8));
    members.push(debugMember("(capacity)", count, 8, 16));
  } else if (kind === "union" && depth < 3) {
    const other = nullPointerMember(typing, t);
    if (other !== undefined) {
      const inner = typing.unboxed(other);
      const type = debugType(typing, inner, depth + 1);
      members.push(
        debugMember(
          typing.show(other),
          inner === other
            ? type
            : `!DIDerivedType(tag: DW_TAG_pointer_type, baseType: ${type}, size: 64)`,
          8,
          0,
        ),
      );
    } else {
      // Each member sits at the payload's start, in the order its tag numbers it.
      let held: string[] = [];
      const holds = typing.rec(t as UnionType).members;
      for (const m of holds) {
        const inner = typing.unboxed(m);
        const type = debugType(typing, inner, depth + 1);
        held.push(
          debugMember(
            typing.show(m),
            inner === m
              ? type
              : `!DIDerivedType(tag: DW_TAG_pointer_type, baseType: ${type}, size: 64)`,
            sizeOf(typing, m)[0],
            0,
          ),
        );
      }
      members.push(
        debugMember(
          "(tag)",
          `!DIBasicType(name: "u32", size: 32, encoding: DW_ATE_unsigned)`,
          4,
          0,
        ),
      );
      members.push(
        debugMember(
          "(payload)",
          `!DICompositeType(tag: DW_TAG_union_type, size: ${(bytes - 8) * 8}, elements: !{${held.join(", ")}})`,
          bytes - 8,
          8,
        ),
      );
    }
  } else if ((kind === "object" || kind === "class") && depth < 3) {
    for (const p of placedParts(typing, t))
      members.push(
        debugMember(
          p.name,
          debugType(typing, p.type, depth + 1),
          p.size,
          p.offset,
        ),
      );
  }
  return `!DICompositeType(tag: DW_TAG_structure_type, name: ${name}, size: ${bytes * 8}, align: ${align * 8}, elements: !{${members.join(", ")}})`;
}

// A structure's part as DWARF describes it, with its size and offset in bytes.
function debugMember(
  name: string,
  type: string,
  bytes: usize,
  offset: usize,
): string {
  return `!DIDerivedType(tag: DW_TAG_member, name: "${quoted(name)}", baseType: ${type}, size: ${bytes * 8}, offset: ${offset * 8})`;
}

// Bytes as the inside of an LLVM `c"..."` string: printable ASCII as itself, the rest escaped.
// Gathered and joined once, since a literal can be the hundreds of KB of the runtime's source.
export function escaped(bytes: Ref<u8[]>): string {
  let parts: string[] = [];
  for (const b of bytes) {
    const plain = b >= 0x20 && b < 0x7f && b !== 0x22 && b !== 0x5c;
    parts.push(
      plain ? String.fromCharCode(b as u16) : "\\" + hexByte(b as usize),
    );
  }
  return parts.join("");
}

// A type as a panic message names it: shortened, then cut off past a line's worth.
export function brief(shown: string): string {
  const short = shortened(shown);
  return short.length <= 2 * LONGEST_ARGUMENTS
    ? short
    : `${short.slice(0, (2 * LONGEST_ARGUMENTS) as i64)}...`;
}

// Each instance's name in the IR: instances whose shortened symbols read alike, as two classes made
// from arguments shown the same way, are each told apart by a digest of the whole symbol, so a
// name doesn't depend on the order instances were made in. Whole symbols alike, as instances of
// one value shape spelled two ways, are numbered in the order of their type arguments' keys, last
// first, and in the order they were made only where those are alike too.
export function symbolNames(
  arenas: Ref<Arenas>,
  typing: Ref<Typing>,
): Map<InstanceId, string> {
  let alike = new Map<string, usize>();
  let whole = new Map<string, usize>();
  // Each live instance's shortened symbol, made once.
  let short: string[] = [""];
  for (let id: usize = 1; id <= arenas.instanceCount(); id++) {
    const x = arenas.instanceOf(id as InstanceId);
    if (x.retired === true) {
      short.push("");
      continue;
    }
    const name = shortened(x.symbol);
    short.push(name);
    alike.set(name, (alike.get(name) ?? 0) + 1);
    whole.set(x.symbol, (whole.get(x.symbol) ?? 0) + 1);
  }
  let order: { id: InstanceId; key: string }[] = [];
  for (let id: usize = 1; id <= arenas.instanceCount(); id++) {
    const x = arenas.instanceOf(id as InstanceId);
    if (x.retired === true) continue;
    order.push({
      id: x.id,
      key:
        (whole.get(x.symbol) ?? 0) > 1 ? argumentKeys(typing, x.bindings) : "",
    });
  }
  order.sort((a, b) =>
    a.key > b.key ? -1 : a.key < b.key ? 1 : a.id < b.id ? -1 : 1,
  );
  let known = new Map<InstanceId, string>();
  let taken = new Set<string>();
  for (const { id } of order) {
    const x = arenas.instanceOf(id);
    const name = short[id as usize]!;
    let chosen =
      (alike.get(name) ?? 0) > 1 ? `${name}~${digest(x.symbol)}` : name;
    for (let n: usize = 2; taken.has(chosen); n++)
      chosen = `${name}~${digest(x.symbol)}.${n}`;
    taken.add(chosen);
    known.set(x.id, chosen);
  }
  return known;
}

// An instance's type arguments as their keys, which are the same exactly when the arguments are.
export function argumentKeys(
  typing: Ref<Typing>,
  bindings: Ref<Map<string, Type>>,
): string {
  let parts: string[] = [];
  for (const [k, t] of bindings) parts.push(`${k}=${typing.keyOf(t)}`);
  parts.sort();
  return parts.join(";");
}

// An instance's name in the IR, from the names `symbolNames` gave the compilation's instances.
export const symbolIn = (
  arenas: Ref<Arenas>,
  i: Ref<Instance>,
  names: Ref<Map<InstanceId, string>>,
) => {
  const b = bodyOf(arenas, i);
  return b.rust !== undefined
    ? `@"${rustInstanceSymbol(b.rust, i.symbol)}"`
    : b.foreign === true
      ? `@"${quoted(b.name)}"`
      : `@"fsh.${quoted(names.get(i.id) ?? shortened(i.symbol))}"`;
};

// A field as JSON reads and writes it: where it sits, and whether an empty one is left out.
// `skip`: read as `fallback` or `defaultFn`, or empty, whatever the JSON holds. `fallback`: the
// JSON text a missing constant default reads as. `defaultFn`: the static method a missing computed
// default calls. `prop`: a class's field by its own name, where `name` is its key.
export type JsonField = {
  name: string;
  prop?: string;
  type: Type;
  path: usize[];
  omit?: boolean;
  skip?: boolean;
  fallback?: string;
  defaultFn?: InstanceId;
};

// A class's fields as JSON has them, a base's first, each with where it sits in the instance. Each
// keeps the type it was written with, so its refinements are checked and its empty optional fields
// left off. `codec` has them as JSON writes and reads them but printing doesn't: the class's `@json`
// attributes apply, a renamed field under its key, a skipped one left out of what is written and
// only defaulted when read.
export function jsonFieldsOf(
  typing: Ref<Typing>,
  c: ClassType,
  read: boolean,
  codec: boolean,
  defaults:
    Ref<TypeMap<ClassType, Map<string, InstanceId>>> | undefined = undefined,
): JsonField[] {
  const base = typing.rec(c).base;
  let out: JsonField[] = [];
  if (base !== undefined)
    for (const f of jsonFieldsOf(typing, base, read, codec, defaults))
      out.push({ ...f, path: [0, ...f.path] });
  const fields = typing.fieldsAsWritten(c);
  const classDefaults =
    read && codec && defaults !== undefined ? defaults.get(c) : undefined;
  for (let i: usize = 0; i < fields.length; i++) {
    const f: Ref<Field> = fields[i]!;
    if (f.name.startsWith("#")) continue;
    let field: JsonField = {
      name: f.name,
      prop: f.name,
      type: f.type,
      path: [typing.fieldSlot(c, i)],
      omit: f.optional !== undefined,
    };
    const a = codec ? jsonAttributes(typing.rec(c), f.name) : undefined;
    if (a !== undefined) {
      if (a.skip === true && !read) continue;
      if (a.key !== undefined) field.name = a.key;
      if (a.skip === true) field.skip = true;
      if (a.fallback !== undefined) field.fallback = a.fallback;
      if (a.computed !== undefined && classDefaults !== undefined) {
        const fn = classDefaults.get(f.name);
        if (fn !== undefined) field.defaultFn = fn;
      }
    }
    out.push(field);
  }
  return out;
}

// A node standing for another as a key of a table, which reads only its id.

export function consumeChild<A extends Lifetime>(
  e: Ref<Expr, A>,
): Ref<Expr, A> {
  if (e.kind === "as") return e.expr;
  if (e.kind === "satisfies") return e.expr;
  if (e.kind === "unsafe") return e.expr;
  if (e.kind === "nonNull") return e.expr;
  return e;
}

export function unwrappedConsume<A extends Lifetime>(
  e: Ref<Expr, A>,
): Ref<Expr, A> {
  if (e.kind === "as") return unwrappedConsume(e.expr);
  if (e.kind === "satisfies") return unwrappedConsume(e.expr);
  if (e.kind === "unsafe") return unwrappedConsume(e.expr);
  if (e.kind === "nonNull") return unwrappedConsume(e.expr);
  return e;
}

// The runtime function releasing each kind of handle block.
export const RELEASES = new Map<string, string>([
  ["Semaphore", "fsh_rt_semaphore_release"],
  ["Permit", "fsh_rt_permit_drop"],
  ["Channel", "fsh_rt_channel_release"],
  ["AbortController", "fsh_rt_signal_release"],
  ["AbortSignal", "fsh_rt_signal_release"],
  ["TcpListener", "fsh_rt_socket_release"],
  ["TcpStream", "fsh_rt_socket_release"],
  ["UnixListener", "fsh_rt_socket_release"],
  ["UnixStream", "fsh_rt_socket_release"],
  ["UdpSocket", "fsh_rt_socket_release"],
  ["FileJob", "fsh_rt_file_job_release"],
  ["JsValue", "fsh_rt_js_release"],
  ["FileDescriptor", "fsh_rt_fd_release"],
  ["TaskGroup", "fsh_rt_group_release"],
  ["TaskScope", "fsh_rt_group_drop"],
  ["Held", "fsh_rt_held_release"],
]);

// What a Rust call's argument leaves to give up once the call returns: an owned value dropped,
// an owned array given up, or an Option's array given up when there is one.
export type RustGiven = {
  kind: "dispose" | "array" | "optionArray";
  v: string;
  t: Type;
  handles: boolean;
  none: string;
  inner: string;
  innerType: Type;
};

// What runs around a call: `after` once it is over, however it ended, and `unwound` only when it
// panicked or raised.
export class Hooks<H> {
  after: ((cg: Mut<H>) => void) | undefined;
  unwound: ((cg: Mut<H>) => void) | undefined;

  constructor(
    after: ((cg: Mut<H>) => void) | undefined,
    unwound: ((cg: Mut<H>) => void) | undefined,
  ) {
    this.after = after;
    this.unwound = unwound;
  }
}

// The operator an assignment applies, or `=` for a plain one.
export function assignedWith(op: AssignOp): BinaryOp | "=" {
  switch (op) {
    case "+=":
      return "+";
    case "-=":
      return "-";
    case "*=":
      return "*";
    case "/=":
      return "/";
    case "%=":
      return "%";
    case "&=":
      return "&";
    case "|=":
      return "|";
    case "^=":
      return "^";
    case "<<=":
      return "<<";
    case ">>=":
      return ">>";
    case ">>>=":
      return ">>>";
    case "&&=":
      return "&&";
    case "||=":
      return "||";
    case "??=":
      return "??";
    case "**=":
      return "**";
    default:
      return "=";
  }
}

// The object a member or index expression reads from.
// A comptime value without the union member it was made as.
export function plain<A extends Lifetime>(v: Ref<Value, A>): Ref<Value, A> {
  return isMember(v) ? plain(v.value) : v;
}

export function sharedPrefix(which: string): string {
  return which === "shared" ? "shared" : which === "Rc" ? "rc" : "weak";
}

export function stmtKey(s: Ref<Stmt>): Stmt {
  return { id: s.id, kind: "empty", start: s.start, end: s.end };
}

export function exprKey(e: Ref<Expr>): Expr {
  return { id: e.id, kind: "this", start: e.start, end: e.end };
}

export function keyAt(id: usize, start: usize, end: usize): Expr {
  return { id, kind: "this", start, end };
}

// Whether an expression names a place: a variable, `this`, or a field read off one.
export function isPlace(x: Ref<Expr>): boolean {
  return (
    x.kind === "ident" ||
    x.kind === "this" ||
    (x.kind === "member" && !x.optional && isPlace(x.object))
  );
}

// Function definitions and declarations, each with the lines after it, in order of the symbols
// they name.
export function byName(lines: Ref<string[]>): string[] {
  let chunks: string[][] = [];
  for (const line of lines) {
    if (line.startsWith("define ") || line.startsWith("declare "))
      chunks.push([line]);
    else chunks[chunks.length - 1]!.push(line);
  }
  let names: string[] = [];
  let order: usize[] = [];
  for (let i: usize = 0; i < chunks.length; i++) {
    // A packed function is one string: only its first line is read.
    const first = chunks[i]![0]!;
    const end = first.indexOf("\n");
    names.push(
      /@("[^"]*"|[\w.$-]+)\(/.exec(end < 0 ? first : first.slice(0, end))![1]!,
    );
    order.push(i);
  }
  const sorted = order.toSorted((a, b) =>
    names[a]! < names[b]! ? -1 : names[a]! > names[b]! ? 1 : 0,
  );
  let out: string[] = [];
  for (const i of sorted) for (const line of chunks[i]!) out.push(line);
  return out;
}

// The `Math` functions LLVM's intrinsics compute exactly. The rest call the runtime's
// correctly rounded ones, since libm's differ by platform and LLVM folds constants with the
// libm of the machine compiling.
export const MATH_INTRINSICS = new Set([
  "floor",
  "ceil",
  "trunc",
  "sqrt",
  "fma",
]);
// The array methods that are another walking from the last element back.

// The C functions the runtime prelude already declares, which a `declare function` reuses.
export function declared(): Set<string> {
  let out = new Set<string>();
  // Read without a regex, since this runs while a compiler built by Fish is compiled.
  for (const line of RUNTIME) {
    if (!line.startsWith("declare ")) continue;
    const at = line.indexOf("@");
    const open = line.indexOf("(", at);
    if (at < 0 || open < 0) continue;
    const name = line.slice(at + 1, open);
    if (name.length > 0 && !name.includes(" ") && !name.includes('"'))
      out.add(name);
  }
  return out;
}

export const DECLARED = declared();

// The state beside a lazy const's global `name`.
export function lazyState(name: string): string {
  return `${name.slice(0, -1)}.state"`;
}

// The runtime's link for a const whose drop runs code, and the function dropping it.
export function madeNode(name: string): string {
  return `${name.slice(0, -1)}.made"`;
}

export function madeDrop(name: string): string {
  return `${name.slice(0, -1)}.drop"`;
}

// How a narrow value crosses to C, which expects it widened by its caller: a boolean, a byte
// holding 0 or 1, and unsigned integers zero-extended, signed ones sign-extended.
export const extension = (type: Type) =>
  type === "boolean" || type === "u8" || type === "u16"
    ? "zeroext"
    : type === "i8" || type === "i16"
      ? "signext"
      : "";

// A C function pointer crosses as the address of the C function made for what it names.
export const cLlvm = (typing: Ref<Typing>, type: Type) =>
  typing.kindOf(type) === "function" ? "ptr" : llvmOf(typing, type);

export const crossing = (typing: Ref<Typing>, type: Type) =>
  extension(type) === ""
    ? cLlvm(typing, type)
    : `${cLlvm(typing, type)} ${extension(type)}`;

export const crossed = (typing: Ref<Typing>, type: Type) =>
  extension(type) === ""
    ? returnOf(typing, type)
    : `${extension(type)} ${llvmOf(typing, type)}`;

// A C-like enum member's value, as IR writes it.
export function enumValue(typing: Ref<Typing>, m: LiteralType): string {
  const r = typing.rec(m);
  return r.kind === "literal" ? literalText(r.value) : "0";
}

// Whether a type is a `@c` struct, which crosses to C by value.
export function cStructOf(typing: Ref<Typing>, t: Type): boolean {
  if (typeof t === "string") return false;
  const r = typing.rec(t);
  return r.kind === "class" && r.c === true;
}

// Whether a C function takes or gives a `@c` struct, so it is called through a shim in C: how a
// struct is passed by value is the target's C ABI, which clang knows and LLVM IR leaves to it.
export function shimmed(typing: Ref<Typing>, i: Ref<Instance>): boolean {
  return (
    cStructOf(typing, i.returns) ||
    i.signature!.some((t) => cStructOf(typing, t))
  );
}

// How C spells each number and boolean crossing to it.
export const C_TYPES = new Map<string, string>([
  ["i8", "int8_t"],
  ["i16", "int16_t"],
  ["i32", "int32_t"],
  ["i64", "int64_t"],
  ["i128", "__int128"],
  ["u8", "uint8_t"],
  ["u16", "uint16_t"],
  ["u32", "uint32_t"],
  ["u64", "uint64_t"],
  ["u128", "unsigned __int128"],
  ["isize", "intptr_t"],
  ["usize", "size_t"],
  ["f32", "float"],
  ["f64", "double"],
  ["boolean", "_Bool"],
]);

// The shims' C, carried in the module as comments a build gathers into a unit of its own: the
// structs first, as they were defined, then each function's shim by its name.
export function cShimText(
  structs: Ref<string[]>,
  shims: Ref<Map<string, string[]>>,
): string[] {
  let out: string[] = [];
  for (const line of structs) out.push(`; fsh.c ${line}`);
  const names = [...shims.keys()].toSorted();
  for (const name of names) {
    const lines = shims.get(name)!;
    for (const line of lines) out.push(`; fsh.c ${line}`);
  }
  return out;
}

// The C parameters a value crossing to a Rust shim is passed as: a pointer for a Rust type, a
// string or an Option of either, which is null when empty; an array's buffer and length; and a
// flag first for an Option of a number, a boolean or an array.
export function shimParams(typing: Ref<Typing>, c: Ref<Crossing>): string[] {
  if (c.kind === "plain") return [crossing(typing, c.type)];
  if (c.kind === "array") return ["ptr", "i64"];
  if (c.kind === "option" && (c.of.kind === "plain" || c.of.kind === "array"))
    return ["i1 zeroext", ...shimParams(typing, c.of)];
  return ["ptr"];
}

// What a Rust shim returns for what its function gives, and the type of the slot it writes the
// rest of it into: an array, or what an Option of a number, a boolean or an array holds.
export function shimGives(
  typing: Ref<Typing>,
  c: Ref<Crossing | undefined>,
): { returns: string; out?: string } {
  if (c === undefined) return { returns: "void" };
  if (c.kind === "plain") return { returns: crossed(typing, c.type) };
  if (c.kind === "array") return { returns: "void", out: ARRAY };
  if (c.kind === "option" && c.of.kind === "plain")
    return { returns: "zeroext i1", out: llvmOf(typing, c.inner) };
  if (c.kind === "option" && c.of.kind === "array")
    return { returns: "zeroext i1", out: ARRAY };
  return { returns: "ptr" };
}

// What a Rust function gives, as it crosses: a constructor gives its handle.
export const rustGiven = (
  typing: Ref<Typing>,
  arenas: Ref<Arenas>,
  i: Ref<Instance>,
): Crossing | undefined =>
  bodyOf(arenas, i).self?.constructor === true
    ? rustCrossing(typing, bodyOf(arenas, i).owner!, true)
    : i.returns === "void"
      ? undefined
      : rustCrossing(typing, i.returns, true);

// A library has no C `main`; each export gets a C function under its own name instead.
// `sources` holds the program's files other than the entry, for panic locations.
// `harness`: the entry file is `fishc test`'s generated harness, whose functions keep no frame.
// `leaks`: a `--leaks` build, whose frames name each allocation's site, so it keeps them in release.
// `debug`: a `-g` build, whose own functions carry the marks `withDebugInfo` turns into line tables,
// or with `coverage`, the marks `withCoverage` turns into counters, outside codegen.
// A group of instances compiled as one: `template`'s code, the parameters it takes as a closure's
// address and code, and the closure body each of this instance's calls of them runs.
export type Share = {
  template: InstanceId;
  code: Map<usize, InstanceId | undefined>;
};

export const PAIR = "{ ptr, ptr }";

// Values larger than this many bytes go between Fish functions through pointers: a parameter as
// the address of the caller's copy, which the callee owns and uses as its slot, and a result
// written where the caller's pointer says. Measured on src against 16, 32 and 64: each cut clang's
// -O2 time by about a tenth and left -O0 and the compiled code's speed as they were, and 128 grew
// the binary least, since passing fewer values by pointer leaves LLVM's inlining most as it was.
export const BY_POINTER: usize = 128;
// The size in bytes over which a value reaches its drop by pointer.
export const DROP_BY_POINTER: usize = 1024;

// Which parameters of a function, by place among its body's, and whether its result, go through
// pointers, as the LLVM types they have as values; "" for a parameter passed as a value. `lent`:
// the parameters the body borrows rather than owns, by the same places.
export type Pointers = {
  params: string[];
  result: string | undefined;
  any: boolean;
  lent: boolean[];
};

// The name of a function's body taking its large values through pointers; its symbol names the
// entry taking them as values, for callers reaching it through a pointer.
export const pointerSymbol = (symbol: string): string =>
  `${symbol.slice(0, -1)}:ptr"`;

// `prior` is what the last build's codegen made, and `rechecked` the instances checked again since,
// which `fishc watch` gives so a function nothing changed takes its last define; `keep` asks for
// what this build made, for the next; `records` for the split's item of each function emitted.
// `holds`: how much of the functions' text `records` keeps in memory, the rest going to a file, or 0 for all of it.
export type Options = {
  src: string;
  file: string;
  release: boolean;
  panic: "unwind" | "abort";
  library?: boolean;
  exportPanicHook?: string;
  fuzz?: boolean;
  sources?: Source[];
  harness?: boolean;
  leaks?: boolean;
  ownership?: boolean;
  profile?: boolean | "heap" | "trace" | "copies";
  debug?: boolean;
  sampleProfile?: boolean;
  coverage?: boolean;
  failed?: string[];
  prior?: Emitted;
  rechecked?: Set<InstanceId>;
  keep?: boolean;
  records?: boolean;
  holds?: usize;
  target?: string;
  hotPatch?: boolean;
  fnReach?: boolean;
  stream?: StreamConfig;
};

export type StreamConfig = {
  limit: usize;
  unwind: boolean;
  fold: boolean;
  forceSplit: boolean;
  deferUntilBytes: usize;
  external?: Set<string>;
};

// The owner a generated symbol is made for, when that is a type.
export const typeOwner = (t: Type): string => `type ${idOf(t)}`;

// The function being emitted, set aside while another is emitted inside it.
export type Emission = {
  allocas: string[];
  body: string[];
  temps: usize;
  labels: usize;
  block: string;
  pending: { v: string; type: Type; slot?: string; home?: boolean }[];
  scopes: Scope[];
  framingOn: boolean;
  debuggingOn: boolean;
  padding: boolean;
  leavingNow: boolean;
  padSharing: boolean;
  sharedPad: string;
  sharedFrom: string[];
  aside: boolean;
  pads: Map<string, Pad>;
  keeping: usize | undefined;
  keepingSlot: string;
  lending: boolean;
  framing: boolean;
  targetFeatures: Set<string>;
};

// What a block owns and drops at its end. A scope a match or a pipe opens for itself, which
// ends with the expression, is transient: a C string's buffer goes to the block around it.
// `loops` is the generator a `for...of` scope owns. `behind` is how many of the values pending are
// older than what it owns, so are dropped after it on an unwind; a block's are its outer scope's.
export type Scope = {
  transient: boolean;
  behind?: usize;
  loops?: GeneratorType;
  // `lent` is where a pattern's names came to point into the value.
  held: { slot: string; type: Type; lent?: Span }[];
};

// A pending value a landing pad reads from its slot, and its place in `pending`.
export type Kept = { slot: string; type: Type; at: usize };

// The `behind` of a scope for what an expression is building, which may refer to anything pending.
export const NEWEST: usize = 4294967295;

// A cleanup block landing pads share, and the slot each stores what it caught to.
// Where a part of an assertion's condition keeps its value for the assertion's failure, and the
// flag saying it ran.
export type Recording = { slot: string; ran: string; type: Type };

export type Pad = { label: string; caught: string };

// A `finally` region being emitted: the block its `finally` starts, the slot naming the way
// control left, each way out with how to resume it, the labels made before the region, and
// how many catches and scopes enclosed it.
// How a way out of a `finally` region carries on once the `finally` has run: on to a label, as
// a jump out through more scopes, as a return of what `slot` keeps, or as a raise of it.
// The bit a generator's state carries while `return()` resumes it, above every resume point.
export const CLOSING = 536870912;
// The bit it carries while `throw()` resumes it, below CLOSING and above every resume point.
export const THROWING = 268435456;
// The bit it carries beside CLOSING while its drop resumes it.
export const DROPPING = 1073741824;
// The bit it carries into its drop when a loop over it is left early, below THROWING.
export const LEAVING = 134217728;
// The bit an async generator's carries while it is paused at an `await`, below LEAVING.
export const AWAITING: usize = 67108864;
// The bit a generator's carries while it is paused at a `yield` it can't be copied at, below
// AWAITING and above ASKED.
export const PINNED: usize = 33554432;
// The bit a synchronous generator's carries while it is paused at a `yield` that `return()` brought it
// to, below PINNED and above every resume point: its drop runs no more of its `finally` blocks.
export const ASKED: usize = 16777216;
// The state of a synchronous generator while a panic drops what it holds. One left with it had a
// disposer panic part way: what is still in it may point to where the generator was before it
// moved, so none of it is dropped.
export const UNWINDING = -2;
export type Resume = {
  how: "branch" | "jump" | "return" | "cancel" | "error";
  to: string;
  depth: usize;
  slot: string;
  type: Type;
};

export type Region = {
  label: string;
  chosen: string;
  exits: { key: string; resume: Resume }[];
  start: usize;
  handlers: usize;
  depth: usize;
  floor: usize;
  slots: Map<string, { slot: string; type: Type }>;
};

// A place a function's code names: its offset, and how it read.
export type Placed = { at: usize; shown: string };

// What emitting one instance asked of the module, besides its define: what a later build needs to
// take the define instead of emitting it again.
export type Made = {
  symbol: string;
  face: string;
  places: Placed[];
  reads: InstanceId[];
  comptime: boolean;
  shared: string;
  awaits: { state: usize; field: usize; type: Type }[];
};

// What a build's codegen made, kept for `fishc watch`'s next build: each define by its symbol, the
// module's globals and declarations by name, what each instance asked for, how many instances
// there were, and the Dyns whose drop could run the program's own code.
export type Emitted = {
  defines: Map<string, string>;
  uses: Map<string, string[]>;
  items: Map<string, Item>;
  made: Map<InstanceId, Made>;
  count: usize;
  reemitted: usize;
  refusals: Map<string, usize>;
  helpers: Map<string, string>;
  programWide: string;
};

// A global or a declaration, and which part of the module it goes in.
export type Item = {
  line: string;
  place: "global" | "intrinsic" | "rust" | "declared";
};

// The offsets of a text's newlines, in order.
export function newlinesOf(text: string): usize[] {
  let out: usize[] = [];
  for (let at = text.indexOf("\n"); at >= 0; at = text.indexOf("\n", at + 1))
    out.push(at as usize);
  return out;
}

// The `@` names IR text uses, leaving out what its string constants hold, which are written
// `[N x i8] c"..."`; a quoted name may end in `c` too.
export function namesIn(text: string): string[] {
  let names: string[] = [];
  for (const name of atNamesIn(text)) names.push(`@${name}`);
  return names;
}

// The name a global, define or declaration line gives, if it gives one.
export function itemName(line: string): string | undefined {
  if (line.startsWith("@")) {
    const name = nameAt(line, 0);
    return name !== undefined && line.startsWith(" =", (1 + name.length) as i64)
      ? `@${name}`
      : undefined;
  }
  if (!line.startsWith("define ") && !line.startsWith("declare "))
    return undefined;
  // A function's name is the first `@` name followed by its parameters.
  for (
    let sign = line.indexOf("@");
    sign >= 0;
    sign = line.indexOf("@", sign + 1)
  ) {
    const name = nameAt(line, sign);
    const after = sign + 1 + (name !== undefined ? (name.length as i64) : 0);
    if (
      name !== undefined &&
      after < (line.length as i64) &&
      line.charCodeAt(after as usize) === 40
    )
      return `@${name}`;
  }
  return undefined;
}

// Each function's define in `lines`, from its `define` line to its closing brace, by its symbol.
export function definesIn(lines: Ref<string[]>): Map<string, string> {
  let out = new Map<string, string>();
  let at: usize = 0;
  while (at < lines.length) {
    const line = lines[at]!;
    if (!line.startsWith("define ")) {
      at++;
      continue;
    }
    const name = /@("(?:[^"\\]|\\.)*"|[\w.$-]+)\(/.exec(line);
    let end = at;
    while (end < lines.length && lines[end]! !== "}") end++;
    if (name !== null)
      out.set(
        `@${name[1]!}`,
        lines.slice(at as i64, (end + 1) as i64).join("\n"),
      );
    at = end + 1;
  }
  return out;
}

// The runtime's breadcrumb stride, in UTF-16 units.
export const STRIDE: usize = 64;

// Where every STRIDE-th UTF-16 unit of a string is: its character's byte offset times two,
// plus one when the unit is a pair's second half.
export function breadcrumbs(text: string): usize[] {
  let crumbs: usize[] = [];
  let at = 0;
  for (let unit = 0; unit < text.length; unit++) {
    const c = text.charCodeAt(unit);
    const second =
      c >= 0xdc00 &&
      c < 0xe000 &&
      unit > 0 &&
      text.charCodeAt(unit - 1) >= 0xd800 &&
      text.charCodeAt(unit - 1) < 0xdc00;
    if (unit % STRIDE === 0) crumbs.push((at * 2 + (second ? 1 : 0)) as usize);
    const paired =
      c >= 0xd800 &&
      c < 0xdc00 &&
      unit + 1 < text.length &&
      text.charCodeAt(unit + 1) >= 0xdc00 &&
      text.charCodeAt(unit + 1) < 0xe000;
    if (!paired) at += second ? 4 : c < 0x80 ? 1 : c < 0x800 ? 2 : 3;
  }
  return crumbs;
}

// A string's WTF-8 bytes: UTF-8, with a lone surrogate in its 3-byte form.
export function wtf8(text: string): u8[] {
  let out: u8[] = [];
  for (let i = 0; i < text.length; i++) {
    let c = text.charCodeAt(i) as u32;
    // Past the end there is no unit, as JavaScript's NaN compares as none.
    const next = i + 1 < text.length ? text.charCodeAt(i + 1) : 0;
    if (c >= 0xd800 && c < 0xdc00 && next >= 0xdc00 && next < 0xe000) {
      c = 0x10000 + ((c - 0xd800) << 10) + ((next as u32) - 0xdc00);
      i++;
    }
    if (c < 0x80) out.push(c as u8);
    else if (c < 0x800) {
      out.push((0xc0 | (c >> 6)) as u8);
      out.push((0x80 | (c & 63)) as u8);
    } else if (c < 0x10000) {
      out.push((0xe0 | (c >> 12)) as u8);
      out.push((0x80 | ((c >> 6) & 63)) as u8);
      out.push((0x80 | (c & 63)) as u8);
    } else {
      out.push((0xf0 | (c >> 18)) as u8);
      out.push((0x80 | ((c >> 12) & 63)) as u8);
      out.push((0x80 | ((c >> 6) & 63)) as u8);
      out.push((0x80 | (c & 63)) as u8);
    }
  }
  return out;
}

// The strings a pattern of string literals tests, or undefined for any other pattern.
export function literalTexts(p: Ref<Pattern>): string[] | undefined {
  if (p.kind === "literal")
    return p.value.kind === "string" ? [p.value.value] : undefined;
  if (p.kind !== "or") return undefined;
  let out: string[] = [];
  for (const q of p.patterns) {
    const texts = literalTexts(q);
    if (texts === undefined) return undefined;
    out = out.concat(texts);
  }
  return out;
}
