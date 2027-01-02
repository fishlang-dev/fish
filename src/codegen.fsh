import { elided } from "./elide.fsh";
import { soaElementClass, soaFields } from "./soa.fsh";
import {
  FN_REACH_HOOK_ENABLED,
  FN_REACH_HOOK_RESET,
  FN_REACH_HOOK_TAKE,
  fnReachEntryStore,
  fnReachLabel,
  fnReachModuleIr,
} from "./fnreach.fsh";
import { hotPatchExportName, hotPatchSlotName } from "./hotpatch.fsh";
import { tailCalls, threadedTailCalls } from "./tails.fsh";
import assert from "std:assert";
import {
  madeConst,
  partTaken,
  callsOutside,
  readBeforeMade,
  runUnnamed,
  START_UP,
} from "./startup.fsh";
import {
  bodyOf,
  statementsOf,
  type BodyId,
  type InstanceId,
  type LocalId,
  emptyTables,
  type Instance,
  type Local,
  type Body,
  type Raise,
} from "./arenas.fsh";
import { Functions } from "./split.fsh";
import { selfOf, type Checked } from "./check.fsh";
import { crossed as rustCrossing, type Crossing } from "./rust.fsh";
import { Lowering } from "./arithmetic.fsh";
import {
  catalogued,
  CompileError,
  locate,
  sourceOf,
  startOf,
  type Source,
} from "./diag.fsh";
import { cloneExpr } from "./rebuild.fsh";
import {
  FILE_SPAN,
  fileAt,
  fileIndexAt,
  stdModuleAt,
  textAt,
  writtenAt,
} from "./program.fsh";
import {
  comptimeBlock,
  comptimeBody,
  ComptimeHost,
  comptimeParameter,
} from "./comptime.fsh";
import {
  Printer,
  RUNTIME,
  withAllocatorAttrs,
  type PrintHost,
} from "./runtime.fsh";
import type { Expr, ObjectProp, Param, Span, Stmt } from "./parser.fsh";
import {
  ARRAY,
  Conversions,
  frameOf,
  layoutOf,
  llvmOf,
  structNames,
  typeDefinitions,
  typeName,
  type Leaf,
} from "./layout.fsh";
import { made } from "./match.fsh";
import { programMade, STD_BASE } from "./std.fsh";
import {
  STD_GROUP,
  StreamUnits,
  stripQuotes,
  type EmittedUnit,
  type StreamResult,
  type UnitSink,
} from "./streamunits.fsh";
import {
  GIVEN_ERROR,
  GIVEN_RETURN,
  GIVEN_SENT,
  GIVEN_SENT_HAS,
  FRAME_AT,
  HELD_TEMPORARIES,
  KEPT_SUBJECT,
  LEFT_BY,
  LEFT_ERROR,
  LEFT_RETURN,
  LOOP_OWN,
  LIVE,
  type RecordOf,
  TypeMap,
  TypeSet,
  copyField,
  type FixedType,
  type RefType,
  type MapType,
  type FutureType,
  type HandleType,
  type GeneratorType,
  type DynType,
  type Field,
  fullDigest,
  type ClassType,
  type Numeric,
  type ObjectType,
  type UnionType,
  type LiteralType,
  isNumeric,
  type Refinement,
  type Type,
  type TypeRecord,
  readsFrom,
  bare,
  shortened,
} from "./typing.fsh";
import { NodeMap, NodeSet, walk, walkWhile } from "./nodes.fsh";
import { lowerInstance, type Hir } from "./hir.fsh";
import {
  boxes,
  choiceCopied,
  heldAsSeveral,
  membersOf,
  needsDrop,
  partsOf,
  PlaceFaults,
  Places,
  wrapped,
} from "./places.fsh";
import { assignedNames, closureAssigned } from "./flow.fsh";
import { callbacksOnlyCalled, type Uses } from "./callbacks.fsh";
import {
  fileEnd,
  fileStart,
  fnEnd,
  fnStart,
  partEnd,
  partStart,
  tookNotes,
  type FloatEquality,
  type SqlSchemaFile,
  type Started,
  type Tables,
  type Value,
} from "./compilation.fsh";
import { readStylesheet, shaken } from "./css.fsh";
import {
  allWords,
  boxMembers,
  byteSize,
  llvmAlignOf,
  nullPointerMember,
  sizeOf,
  unboxMembers,
} from "./sizes.fsh";
import { isWasm } from "./target.fsh";
import { dtraceSymbols, probeKind, semaphoreGlobal } from "./probes.fsh";
import { isDyn } from "./context.fsh";
import {
  BUILT_IN,
  BY_POINTER,
  DROP_BY_POINTER,
  type CodegenHost,
  DECLARED,
  Emission,
  Emitted,
  FRAME,
  Item,
  jsonFieldsOf,
  JsonField,
  Made,
  Options,
  PAIR,
  Pad,
  Placed,
  Pointers,
  QUIET,
  structStored,
  Recording,
  Region,
  RustGiven,
  STRIDE,
  Scope,
  Share,
  type StreamConfig,
  TYPED_HELPERS,
  UNWINDS,
  breadcrumbs,
  byName,
  cShimText,
  calleeOf,
  crossed,
  CLOSING,
  PINNED,
  ASKED,
  THROWING,
  declared,
  definesIn,
  escaped,
  lazyState,
  madeDrop,
  madeNode,
  exprKey,
  itemName,
  namesIn,
  newlinesOf,
  plain,
  type Kept,
  pointerSymbol,
  quoted,
  rustGiven,
  shimGives,
  shimParams,
  shimmed,
  symbolIn,
  symbolNames,
  wtf8,
} from "./emit.fsh";
import { Transfers } from "./transfers.fsh";
import { Futures } from "./futures.fsh";
import { Dynamic } from "./dynamic.fsh";
import { Numbers } from "./numbers.fsh";
import { type InPlace, Statements } from "./statements.fsh";
import { Arrays, collectStackArrays } from "./arrays.fsh";
import { JsValues } from "./jsvalues.fsh";
import { Cells } from "./cells.fsh";
import { Invocation } from "./invocation.fsh";
import { Glue } from "./glue.fsh";
import { Constants } from "./constants.fsh";
import { Rendering } from "./rendering.fsh";
import { StdCalls } from "./stdcalls.fsh";
import { Evaluation } from "./evaluation.fsh";

// What stops comptime that only the run can compute, beside its refusals and what it doesn't run yet:
// a value only the run knows, a disposer, and a run too long, deep or large to finish while building.
const RUN_TIME = new Set([
  "comptime.randomMath",
  "comptime.randomCrypto",
  "comptime.runtimeValue",
  "comptime.runtimeTarget",
  "comptime.disposable",
  "comptime.steps",
  "comptime.depth",
  "comptime.stack",
  "comptime.tooLarge",
  "comptime.longString",
  "comptime.stillChecking",
]);

// The expressions a const's initializer may hold and still only compute, as `pureInitializer` reads them.
const PURE_KINDS = new Set([
  "int",
  "float",
  "string",
  "bigint",
  "bool",
  "null",
  "regex",
  "ident",
  "member",
  "index",
  "unary",
  "binary",
  "conditional",
  "as",
  "nonNull",
  "array",
  "object",
  "spread",
  "template",
]);

// The functions of std's `process` and `Bun` a const may call and still only read: the arguments,
// the environment and what the process is, as `process.argv` and `process.env.HOME` call them.
const PURE_READS = new Set([
  "argv",
  "env",
  "platform",
  "arch",
  "execPath",
  "pid",
  "ppid",
  "version",
]);

// A line that leaves nothing in a register or a slot: a comment, the site calls are made from, and a
// count taken of a string or a bigint in the binary, which is never freed.
const HOLDS_NOTHING =
  /^  (?:;|store ptr @\S+, ptr %fsh\.site$|call void @fsh_rt_(?:str|big)_retain\(ptr @)/;

// Lowers a checked program to LLVM IR text. The module names no target triple, so clang uses the host's.
// User functions live under `fsh.` so the C entry point `main` can wrap Fish's `main()`.
// Release builds wrap on overflow; debug builds panic.
class Codegen implements PrintHost, CodegenHost {
  src: string;
  file: string;
  targetArch: string;
  targetFeatures: Set<string>;
  release: boolean;
  overflowWraps: boolean;
  panic: "unwind" | "abort";
  library: boolean;
  exportPanicHook: string | undefined;
  sources: Source[];
  // Where each line of each file starts, by the file, so a place is found without rescanning it.
  newlines: Map<string, usize[]>;
  // Why a function's last define wasn't taken, with how many times each.
  refusals: Map<string, usize>;
  harness: boolean;
  fuzz: boolean;
  leaks: boolean;
  ownership: boolean;
  profile: boolean;
  heapProfile: boolean;
  copies: boolean;
  // Whether the check is kept for the next build, as `fishc watch` keeps it.
  keepsCheck: boolean;
  // Each function packed, as the split reads it, by its key, when `records` asks for them.
  records: boolean;
  defines: Functions;
  debug: boolean;
  failed: string[];
  // Whether an instance that fails is recorded in `failed` and the rest still compiled.
  collecting: boolean;
  // The first error found while lowering an instance, raised once the instance is lowered, so
  // nothing between it and the error's source has to be able to throw.
  fault: CompileError | undefined;
  placeFaults: PlaceFaults;
  tables: Tables;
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
  block: string;
  current: InstanceId;
  // The typed tree of the instance `enter` last entered, which every fact codegen reads about a
  // node of the function being emitted comes from.
  facts: Hir;
  self: ClassType | undefined;
  captured: Map<LocalId, string>;
  known: NodeMap<Expr, string>;
  stackArrays: Set<usize>;
  homes: Map<usize, [string, Type]>;
  placing: usize | undefined = undefined;
  recording: Map<usize, Recording>;
  // Where the code of each value a match runs after begins, or none when it was made earlier, and
  // which statement it was last evaluated in.
  begun = new Map<usize, { at?: usize; started: usize }>();
  started: usize = 0;
  behind: usize = 0;
  handlers: { label: string; slot: string; depth: usize; floor: usize }[];
  finallies: Region[];
  exits: NodeMap<Stmt, { exit: string; next?: string; depth: usize }>;
  pending: { v: string; type: Type; slot?: string; home?: boolean }[];
  floor: usize;
  reserved: NodeMap<Expr, string>;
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
  // The functions taking large values through pointers whose entry taking them as values the IR names.
  wanted: Set<InstanceId>;
  // The variables of the function being lowered that something other than its own statements
  // may change while a call runs: lent as `Mut`, or assigned by a closure or nested function.
  unsteady: Set<string>;
  // Which arguments the last `argValues` lent, by place among the values it gave.
  lentMarks: boolean[];
  arms: NodeMap<Stmt, { slot: string; type: Type } | undefined>;
  scopes: Scope[];
  spills: { slot: string; type: Type; v: string }[];
  // Whether a landing pad is being emitted, where a drop that panics doesn't unwind again.
  padding: boolean;
  aside: boolean;
  leavingNow: boolean;
  // While `drop` runs (`padSharing`), the one landing pad its drops branch to, once one needs it, and
  // each pad that reaches it.
  padSharing: boolean;
  sharedPad: string;
  sharedFrom: string[];
  // The function's shared cleanup blocks, keyed by the values live where they're reached.
  pads: Map<string, Pad>;
  handing: { v: string; type: Type }[];
  // What an assignment ran of its target before the value, by node: read again, it isn't run again.
  fixed: NodeMap<Expr, string>;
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
  // How the comparison being emitted takes floats: other than as `===` does only once its operands
  // are evaluated, since code they emit may compare too.
  floats: FloatEquality;
  lending = false;
  framing = false;
  // Fields read only to look at, whose value nothing will drop or keep.
  private looked = new Set<usize>();
  // Cached needsDrop results for compound types, avoiding repeated partsOf allocations.
  private dropCache: Cell<TypeMap<Exclude<Type, string>, boolean> | undefined> =
    new Cell(undefined);
  // Those of them whose value nothing keeps past the statement.
  private finished = new Set<usize>();
  reading = false;
  // While an expression lent as a copy across a pause is evaluated: the frame field of the buffer
  // that keeps the copy, what has taken it, the words it holds, and the last copy made from the
  // one it holds, with its type.
  keeping: usize | undefined = undefined;
  keepingTaken: "" | "borrowed" | "converted" | "placed" = "";
  keepingWords: usize = 0;
  keepingLast: string = "";
  keepingLastType: Type = "void";
  keepingSlot: string = "";
  keepingUsed: usize = 0;
  keepingAllocAt: usize = 0;
  keepingFillAt: usize = 0;
  keepingMade: string = "";
  keepingFilled: string = "";
  // While an expression lent to what outlives this run of the body is evaluated.
  lasting = false;
  // The slot a value a loop's choice makes is kept in while the loop runs, by its expression's id.
  loopHomes: Map<usize, string> = new Map<usize, string>();
  // Pre-state `old(...)` slots captured at function entry for `@ensures(...)` runtime checks.
  contractOldSlots: Map<usize, [string, Type]> = new Map<usize, [string, Type]>();
  jsonWriters: TypeMap<Type, string>;
  jsonReaders: TypeMap<Type, string>;
  inspectors: TypeMap<Type, string>;
  awaitsOf: Map<InstanceId, { state: usize; field: usize; type: Type }[]>;
  // Each place a function's code names as `file:line:col`, by the function, which a later build
  // compares to tell a function whose lines moved.
  wheres: Map<InstanceId, Placed[]>;
  // O(1) dedup set for places already noted in `notedFor`, avoiding linear rescans of `wheres`.
  private notedFor: InstanceId = 0 as InstanceId;
  private notedSet: Set<string> = new Set<string>();
  // Cached site string for consecutive calls at the same span in the same instance.
  private lastSiteFor: InstanceId = 0 as InstanceId;
  private lastSiteStart: usize = 0;
  private lastSiteEnd: usize = 0;
  private lastSiteText: string = "";
  // The top-level consts each function reads, and the functions that ran comptime while emitted.
  reads: Map<InstanceId, Set<InstanceId>>;
  ranComptime: Set<InstanceId>;
  // The top-level consts comptime refused, which the start-up code makes and stores in their globals.
  startUpConsts: Set<InstanceId>;
  startUpMade: Set<InstanceId>;
  // The functions code no call names may run, while the start-up code makes those.
  private unnamed: Set<InstanceId>;
  rechecked: Set<InstanceId>;
  // How many functions were emitted again rather than taken from the last build, and the defines
  // taken, whose names the module must still define.
  reemitted: usize;
  takenNames: string[];
  // The last build's defines that name a function whose face changed, was renamed or is gone, and
  // so are emitted again rather than taken.
  stale: Set<string>;
  combinePolls: TypeMap<FutureType, string>;
  waitPolls: TypeMap<Type, string>;
  groupPolls: TypeMap<FutureType, string>;
  groupFails: Map<string, string>;
  cancelled: Set<InstanceId>;
  stringers: TypeMap<Type, string>;
  leaves: TypeMap<Type, Leaf[]>;
  constantGlobals: Map<InstanceId, string>;
  // The consts whose global the binary holds already filled, and those comptime refused to run,
  // made on their first read instead, as a `lazy` const is.
  dataConsts: Set<InstanceId>;
  // Those computed while compiling whose drop runs code, as what a Lock was given later may.
  filledConsts: Set<InstanceId>;
  // What the program stores as each Dyn, once asked for.
  private inDyns: TypeMap<Type, Type[]> | undefined;
  // What any function's code may read of the whole program, as one text, for a build that keeps
  // its code.
  programWide: string;
  // The consts computed while compiling of a type whose drop runs code, by their bodies' names.
  computedDrops: Map<string, InstanceId>;
  runtimeConsts: Set<InstanceId>;
  uncopyable: Set<string>;
  settledOutput: boolean;
  elementDrops: TypeMap<Type, string>;
  callbacks: Map<string, string>;
  settlers: Map<string, [string, string]>;
  jsErrorTags: Map<string, string>;
  jsErrorDrops: Map<string, string>;
  jsSite: Span | undefined;
  jsDeclared: string | undefined;
  vtables: Map<string, string>;
  vtableSlots: Map<string, string[]>;
  fnIdGlobals: Map<BodyId, string>;
  boxed: { dyn: string; vtable: string } | undefined;
  knownTables: Map<LocalId, string>;
  orders: Map<string, string>;
  sorts: Set<string>;
  intrinsics: Set<string>;
  foreign: Set<string>;
  // The C functions made for Fish functions given to C as function pointers, by their names.
  cCallers: Set<string>;
  // The C globals the program reads or writes, declared once each.
  cGlobals: Set<string>;
  // The `@threadLocal` globals emitted so far, by variable name to LLVM symbol.
  threadLocalGlobals: Map<string, string>;
  // The C a `@c` struct crosses to C through, which a build compiles beside the runtime: each
  // struct's definition by its type, then each C function's shim by its name.
  cStructs: TypeMap<Type, string>;
  cLines: string[];
  cShims: Map<string, string[]>;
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
  hotPatch: boolean;
  hotPatchSlots: Map<string, string>;
  fnReach: boolean;
  fnReachEntries: string[];
  fnReachIndex: Map<string, usize>;
  streamConfig: StreamConfig | undefined;
  streamResult: StreamResult | undefined;

  constructor(checked: Checked, options: Options) {
    const first = checked.instances[0]!;
    const facts = lowerInstance(checked.tables.arenas, first);
    let resumes = new TypeMap<GeneratorType, InstanceId>();
    let polls = new TypeMap<FutureType, InstanceId>();
    for (const i of checked.instances) {
      const made = checked.tables.arenas.instanceOf(i)!;
      if (made.generator !== undefined) resumes.set(made.generator, i);
      if (made.future !== undefined) polls.set(made.future, i);
    }
    this.names = symbolNames(checked.tables.arenas, checked.tables.typing);
    this.src = options.src;
    this.file = options.file;
    this.targetArch = resolveTargetArch(
      options.target ?? checked.tables.session.build?.triple,
    );
    this.targetFeatures = new Set<string>();
    this.release = options.release;
    this.panic = options.panic;
    this.library = options.library ?? false;
    this.exportPanicHook = options.exportPanicHook;
    this.hotPatch = options.hotPatch === true && !(options.library ?? false);
    this.hotPatchSlots = new Map<string, string>();
    this.fnReach = options.fnReach === true && !(options.library ?? false);
    this.fnReachEntries = [];
    this.fnReachIndex = new Map<string, usize>();
    this.streamConfig = options.stream;
    this.streamResult = undefined;
    this.sources = options.sources !== undefined ? options.sources : [];
    this.newlines = new Map<string, usize[]>();
    this.refusals = new Map<string, usize>();
    this.harness = options.harness ?? false;
    this.fuzz = options.fuzz ?? false;
    this.leaks = options.leaks ?? false;
    this.ownership = options.ownership ?? false;
    this.profile = options.profile === true;
    this.heapProfile = options.profile === "heap";
    this.copies = options.profile === "copies";
    this.keepsCheck = options.keep === true;
    this.records = options.records === true;
    this.defines = new Functions(options.holds ?? 0);
    this.debug = (options.debug ?? false) || (options.sampleProfile ?? false);
    this.collecting = options.failed !== undefined;
    const none: string[] = [];
    this.failed = options.failed ?? none;
    this.fault = undefined;
    this.placeFaults = new PlaceFaults();

    this.instances = checked.instances;

    const checks = checked.tables.session.build?.overflowChecks;
    this.overflowWraps =
      checks === false || (options.release && checks !== true);
    this.tables = checked.tables;

    this.unwinds = options.panic === "abort" ? "uwtable" : UNWINDS;

    // In a debug or `--leaks` build each of the program's own functions keeps a frame on the
    // runtime's shadow stack, `{ site, name, prev }`, for a panic's backtrace and a leak's site:
    // `framing` is the body of the one being emitted, and `site` the expression or statement whose
    // calls it is making.

    // In a `-g` build, the body of the program's own function being emitted, and the site last marked in it.

    this.frames = false;

    this.resuming = undefined;

    this.site = undefined;

    this.marked = undefined;

    this.globals = [];

    this.regexes = new Map<string, string>();

    this.out = [];

    // Allocas go in the entry block, where mem2reg promotes them and loops don't grow the stack.
    this.allocas = [];

    this.body = [];

    this.temps = 0;

    this.labels = 0;

    // Each variable's number in the function being emitted, which tells apart two of one name.
    // Counted per function, so a function's IR doesn't change with the program around it.
    this.numbered = new Map<LocalId, usize>();

    // The label of the block being emitted into, which a phi names as its predecessor.
    this.block = "entry";

    // The instance being emitted, and the tables its checking produced.
    this.current = first;
    this.facts = facts;

    // The class of the constructor or method being emitted, whose instance `%this` points to.

    // In a closure, where each variable it captures lives, loaded from its environment.
    this.captured = new Map<LocalId, string>();

    // The value of an Option an optional chain's link has already evaluated, to read through.
    this.known = new NodeMap<Expr, string>();
    this.stackArrays = new Set<usize>();
    this.homes = new Map<usize, [string, Type]>();

    // The parts of an assertion's condition being emitted whose values its failure shows.
    this.recording = new Map<usize, Recording>();

    // The catch blocks enclosing the code being emitted, innermost last: where each starts, and
    // the slot its error goes in.
    this.handlers = [];

    // The `finally` regions enclosing the code being emitted, innermost last.
    this.finallies = [];

    // Where a `break` and a `continue` go for each statement they can name.
    this.exits = new NodeMap<
      Stmt,
      { exit: string; next?: string; depth: usize }
    >();

    // Values the statement being emitted made and nothing took over, released when it ends.
    // Each keeps a slot it is stored in across a call that may panic, for its landing pad.
    this.pending = [];

    // Where the statement being lowered starts in `pending`: a statement in a match arm's block
    // runs inside an expression whose own values are pending below it.
    this.floor = 0;

    // The scopes matches and pipes open for themselves.

    // The slot each C string in a loop's condition or update was given when the loop began.
    this.reserved = new NodeMap<Expr, string>();

    // The generator being emitted: its type, its frame's LLVM type, the block each `yield`
    // resumes at in order, where it starts, and where it gives that it has finished.

    // Slots that are fields of a generator's frame: they outlive one `next()` and start empty.
    this.framed = new Set<string>();
    this.pointed = new Map<InstanceId, Pointers>();
    this.wanted = new Set<InstanceId>();
    this.unsteady = new Set<string>();
    this.lentMarks = [];

    // Where a `return` in each match arm's block puts the value it gives, when the match gives one.
    this.arms = new NodeMap<Stmt, { slot: string; type: Type } | undefined>();

    // What each enclosing scope owns, outermost first, dropped as it ends or is left.
    this.scopes = [];

    // Receivers copied into slots for owning methods, whose leftovers drop after the call.
    this.spills = [];
    this.leavingNow = false;
    this.padding = false;
    this.aside = false;
    this.padSharing = false;
    this.sharedPad = "";
    this.sharedFrom = [];
    this.pads = new Map();

    // What `hand` handed over inside each `delivered` that hasn't returned yet, innermost last.
    this.handing = [];

    // The index values an assignment ran ahead of its value, by index expression.
    this.fixed = new NodeMap<Expr, string>();
    this.proven = new Set<usize>();

    // Each literal's string block, made once.
    this.texts = new Map<string, string>();

    this.bigConstants = new Map<string, string>();

    this.cStrings = new Map<string, string>();

    this.emittedTables = new Set<string>();

    // The function dropping, or copying, what a value of each type owns, made once.
    this.glue = {
      drop: new TypeMap<Type, string>(),
      copy: new TypeMap<Type, string>(),
    };
    this.glueByShape = new Map<string, string>();

    // The function comparing two values of each compound type, made once.
    this.comparers = new TypeMap<Type, string>();
    this.sameComparers = new TypeMap<Type, string>();
    this.zeroComparers = new TypeMap<Type, string>();
    this.floats = "eq";

    this.jsonWriters = new TypeMap<Type, string>();

    this.jsonReaders = new TypeMap<Type, string>();

    this.inspectors = new TypeMap<Type, string>();

    // Each async instance's awaits, by the state it is paused in at each: the frame field the
    // awaited future is in, and its type, for cancelling it there.
    this.awaitsOf = new Map<
      InstanceId,
      { state: usize; field: usize; type: Type }[]
    >();
    this.wheres = new Map<InstanceId, Placed[]>();
    this.reads = new Map<InstanceId, Set<InstanceId>>();
    this.ranComptime = new Set<InstanceId>();
    this.startUpConsts = new Set<InstanceId>();
    this.startUpMade = new Set<InstanceId>();
    this.unnamed = new Set<InstanceId>();
    this.rechecked = options.rechecked ?? new Set<InstanceId>();
    this.reemitted = 0;
    this.takenNames = [];
    this.stale = new Set<string>();

    // The poll functions of `Promise.all` and `Promise.race` futures, and the async instances a
    // cancel function is wanted for.
    this.combinePolls = new TypeMap<FutureType, string>();
    this.waitPolls = new TypeMap<Type, string>();
    // The poll functions of `taskGroup` futures, and the glue each kind of task of a group is
    // spawned with, by its future and the error type it gives the group.
    this.groupPolls = new TypeMap<FutureType, string>();
    this.groupFails = new Map<string, string>();

    this.cancelled = new Set<InstanceId>();

    // The functions writing String(x) of a value with parts, by its type.
    this.stringers = new TypeMap<Type, string>();
    this.leaves = new TypeMap<Type, Leaf[]>();

    // The global each top-level const holding an aggregate lives in.
    this.constantGlobals = new Map<InstanceId, string>();
    this.dataConsts = new Set<InstanceId>();
    this.filledConsts = new Set<InstanceId>();
    this.computedDrops = new Map<string, InstanceId>();
    this.inDyns = undefined;
    this.programWide = "";
    this.runtimeConsts = new Set<InstanceId>();

    // The thunks copying a Dyn that can't be copied that are made, by the Rust type they name or
    // "" for the general one, and whether the one dropping a settled JS promise's output is.
    this.uncopyable = new Set<string>();

    this.settledOutput = false;

    this.elementDrops = new TypeMap<Type, string>();

    // The functions JS calls a Fish callback through, by its type and where it was given, and the
    // tasks settling the JS promises Fish futures are given to JS as.
    this.callbacks = new Map<string, string>();

    this.settlers = new Map<string, [string, string]>();
    this.jsErrorTags = new Map<string, string>();
    this.jsErrorDrops = new Map<string, string>();

    // Where a value going to JS is given, for a callback's panics to name.

    this.vtables = new Map<string, string>();
    this.vtableSlots = new Map<string, string[]>();
    this.fnIdGlobals = new Map<BodyId, string>();
    this.boxed = undefined;
    this.knownTables = new Map<LocalId, string>();

    // The functions `sort` compares through: one per comparator, and one per element type for the
    // default order.
    this.orders = new Map<string, string>();
    // The merge sorts, one per function compared through, which it calls directly so LLVM can
    // inline the comparison.
    this.sorts = new Set<string>();

    this.intrinsics = new Set<string>();

    // The C functions the program declares itself, which the libm functions Math uses may be.
    this.foreign = new Set<string>();
    this.cCallers = new Set<string>();
    this.cGlobals = new Set<string>();
    this.threadLocalGlobals = new Map<string, string>();
    this.cStructs = new TypeMap<Type, string>();
    this.cLines = [];
    this.cShims = new Map<string, string[]>();

    // The shim functions declared, each once however many declarations name its Rust function,
    // and the drop functions of the Rust types the program drops.
    this.declaredRust = new Set<string>();

    this.rustDrops = new Set<string>();

    // The instance each generator type resumes, and each future type polls.
    this.generatorOf = resumes;

    this.futureOf = polls;

    // Each generated name in each family and what it stands for, so two things described alike
    // are never given one name.
    this.taken = new Map<string, string>();
    // Each helper made for a type, by its symbol, and the type, which `fishc demangle` names it by.
    this.helperTypes = new Map<string, string>();

    // The future types whose task glue is made.
    this.glued = new TypeSet<FutureType | DynType>();

    this.framingOn = false;
    this.debuggingOn = false;
    this.shares = new Map<InstanceId, Share>();
    this.pairs = new Map<LocalId, string>();
    this.main = first;
    this.start = [];
    this.filled = [];
    this.self = undefined;

    this.jsSite = undefined;
    this.jsDeclared = undefined;
  }

  // An instance by its id, and the one being emitted.
  inst(id: InstanceId): Ref<Instance> {
    return this.tables.arenas.instanceOf(id)!;
  }

  bodyAt(id: InstanceId): Ref<Body> {
    return bodyOf(this.tables.arenas, this.tables.arenas.instanceOf(id)!);
  }

  statementsAt(id: InstanceId): Ref<Stmt[]> {
    return statementsOf(this.tables.arenas, this.tables.arenas.instanceOf(id)!);
  }

  // A comptime block, run while compiling.
  comptimeAt(
    this: Mut<this>,
    instance: InstanceId,
    s: Ref<Extract<Stmt, { kind: "comptime" }>>,
  ): void throws CompileError {
    let host = new ComptimeHost(this.tables);
    comptimeBlock(host, instance, s);
  }

  // A state a generator or future resumes at, when the function is one.
  resumeAt(this: Mut<this>, label: string): void {
    if (this.resuming !== undefined) this.resuming.resumes.push(label);
  }

  cur(): Ref<Instance> {
    return this.tables.arenas.instanceOf(this.current)!;
  }

  // Emits every instance and gives the module's IR in pieces, whose text joined by newlines is the
  // module's: joined, the text would be held twice while the pieces are dropped, and the split into
  // units reads the pieces anyway.
  /** @throws {CompileError} */
  // `prior` is what the last build's codegen made, when a function nothing changed may take its define.
  module(
    this: Mut<this>,
    prior: Ref<Emitted> | undefined,
    sink: Mut<Dyn<UnitSink>>,
  ): string[] {
    let timer = partStart(this.tables.session);
    this.newlines.set(this.file, newlinesOf(this.src));
    for (const s of this.sources) this.newlines.set(s.file, newlinesOf(s.src));
    // Top-level consts and comptime blocks run while compiling, every one of them, so one that
    // fails is reported even when nothing reads it; none is compiled. A const comptime refuses
    // whose initializer may do more than compute is made by the start-up code, when that holds its
    // making, its value given by the initializer there. One that only computes is made on its first
    // read, and a destructuring one by the read its making does, in the same place.
    // The parts a pattern takes come after the const holding them all, which says how each is made.
    const making = this.makings();
    const parts = this.instances.filter((i) => this.partOf(i) !== undefined);
    const wholes = this.instances.filter((i) => this.partOf(i) === undefined);
    for (const instance of [...wholes, ...parts]) {
      if (
        this.bodyAt(instance).comptime === undefined ||
        this.bodyAt(instance).name.startsWith("tls ") ||
        !this.inst(instance).concrete
      )
        continue;
      if (
        this.bodyAt(instance).comptime === "const" &&
        this.bodyAt(instance).owner === undefined &&
        making.has(this.bodyAt(instance).name) &&
        // One that awaits is always made there; its waits are statements of their own by now.
        (this.bodyAt(instance).async === true ||
          (this.statementsAt(instance).length === 1 &&
            !this.pureInitializer(instance))) &&
        this.refused(instance)
      ) {
        this.startUpConsts.add(instance);
        continue;
      }
      // A part of one made as the program runs is read where the whole keeps it.
      const whole = this.partOf(instance)?.whole;
      if (
        whole !== undefined &&
        (this.startUpConsts.has(whole) || this.runtimeConsts.has(whole))
      ) {
        this.ranComptime.add(instance);
        this.runtimeConsts.add(instance);
        continue;
      }
      // What a pattern takes apart is judged by its parts, each a const of its own.
      const name = this.bodyAt(instance).name;
      if (
        this.bodyAt(instance).comptime === "const" &&
        !name.startsWith("const {")
      ) {
        const written = this.bodyAt(instance);
        const part = this.inst(instance).returns;
        this.bakeable(part, { start: written.start, end: written.end }, true);
        this.numbers().raise();
      }
      this.ranComptime.add(instance);
      try {
        let host = new ComptimeHost(this.tables);
        comptimeBody(host, instance);
        const gives = this.inst(instance).returns;
        if (this.dropRuns(gives)) this.computedDrops.set(name, instance);
      } catch (e) {
        if (!this.madeAtRunTime(instance, e as CompileError)) throw e;
        // Only start-up code can wait, and a library has none.
        const { async, start, end } = this.bodyAt(instance);
        if (async === true)
          throw catalogued("E0801", "startup.wait", [], start, end);
        this.runtimeConsts.add(instance);
      }
    }
    this.madeInOrder();
    for (const name of [...this.tables.threadLocals.keys()])
      this.threadLocalGlobal(name);

    partEnd(this.tables.session, "codegen comptime", timer);
    timer = partStart(this.tables.session);
    this.shares = this.sharing();
    if (this.keepsCheck) this.programWide = this.readByAny();
    if (prior !== undefined) this.stale = this.stdCalls().staleNames(prior!);
    if (prior !== undefined)
      for (const [k, v] of prior!.helpers) this.helperTypes.set(k, v);
    partEnd(this.tables.session, "codegen sharing", timer);
    timer = partStart(this.tables.session);

    // The current function's parameters taken as a closure's address and code, by their slots.
    this.pairs = new Map<LocalId, string>();

    // Streaming mode: emit instances grouped by unit (std, then each source file, then program)
    // and flush each completed unit immediately so clang can compile it while codegen continues.
    let streamer: StreamUnits | undefined = undefined;
    let workList: { group: string; instance: InstanceId }[] = [];
    let activeGroup: string | undefined = undefined;
    let globalsCursor: usize = 0;
    let intrinsicsSeen = new Set<string>();
    let rustDropsSeen = new Set<string>();
    let structTypesByName = new Map<string, Type>();

    if (this.streamConfig !== undefined && prior === undefined) {
      const cfg = this.streamConfig!.clone();
      for (const t of this.tables.typing.typeIds()) {
        if (this.tables.typing.collapsed.has(t as UnionType)) continue;
        const n =
          this.tables.typing.structNames.get(t) ??
          typeName(this.tables.typing, t);
        if (n !== undefined && !structTypesByName.has(n))
          structTypesByName.set(n, t);
      }
      let stdKeys = new Set<string>();
      let ownKeys = new Set<string>();
      let foreignItems: InstanceId[] = [];
      let stdItems: [string, InstanceId][] = [];
      let fileGroups = new Map<string, [string, InstanceId][]>();
      let programItems: [string, InstanceId][] = [];
      let concreteInstances: InstanceId[] = [];

      for (const inst of [...this.instances]) {
        const bComptime = this.bodyAt(inst).comptime !== undefined;
        const bForeign = this.bodyAt(inst).foreign === true;
        const bStart = this.bodyAt(inst).start;
        const bName = this.bodyAt(inst).name.clone();
        if (
          bComptime &&
          (!this.runtimeConsts.has(inst) || this.partOf(inst) !== undefined)
        )
          continue;
        if (this.shares.has(inst) && this.shares.get(inst)!.template !== inst)
          continue;
        if (bForeign) {
          foreignItems.push(inst);
          continue;
        }
        concreteInstances.push(inst);
        const sym = this.symbol(inst);
        const symKey = stripQuotes(sym.slice(1));
        const ptrSym = pointerSymbol(sym);
        const ptrKey = stripQuotes(ptrSym.slice(1));
        if (bStart >= STD_BASE && !programMade(bName)) {
          stdKeys.add(symKey);
          stdKeys.add(ptrKey);
          stdItems.push([sym, inst]);
        } else {
          ownKeys.add(symKey);
          ownKeys.add(ptrKey);
          if (cfg.forceSplit && bName === "main") {
            programItems.push([sym, inst]);
          } else {
            const file = fileAt(this.tables.files, bStart);
            const had = fileGroups.get(file);
            if (had === undefined) fileGroups.set(file, [[sym, inst]]);
            else {
              let list = had;
              list.push([sym, inst]);
              fileGroups.set(file, list);
            }
          }
        }
      }

      for (const inst of foreignItems)
        workList.push({ group: "__foreign__", instance: inst });
      stdItems.sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0));
      for (const [_s, inst] of stdItems)
        workList.push({ group: STD_GROUP, instance: inst });
      const sortedFiles = [...fileGroups.keys()].toSorted();
      for (const f of sortedFiles) {
        let items = fileGroups.get(f)!;
        items.sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0));
        for (const [_s, inst] of items)
          workList.push({ group: f, instance: inst });
      }
      programItems.sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0));
      for (const [_s, inst] of programItems)
        workList.push({ group: "", instance: inst });

      let su = new StreamUnits({
        stdKeys,
        ownKeys,
        externalKeys: cfg.external,
        limit: cfg.limit,
        unwind: cfg.unwind,
        fold: cfg.fold,
        deferUntilBytes: cfg.deferUntilBytes,
      });

      for (const [n, t] of structTypesByName)
        su.addType(n, `${n} = type ${layoutOf(this.tables.typing, t)}`);
      for (const inst of concreteInstances) {
        su.addDeclare(this.declarationForInstance(inst, "value"));
        const isMachine =
          this.inst(inst).future !== undefined ||
          this.inst(inst).generator !== undefined;
        if (isMachine) {
          su.addDeclare(this.declarationForInstance(inst, "cancel"));
        } else if (this.pointers(inst).any) {
          su.addDeclare(this.declarationForInstance(inst, "pointer"));
        }
      }

      const baseDecls =
        this.release && !this.leaks && !this.heapProfile && !this.ownership
          ? withAllocatorAttrs(RUNTIME)
          : RUNTIME;
      for (const line of baseDecls) su.addDeclare(line);
      if (this.exportPanicHook !== undefined)
        su.addDeclare(`declare void @"${this.exportPanicHook!}"() noreturn`);
      su.addDeclare("@fsh_rt_frames = external thread_local global ptr");
      su.addDeclare("@fsh_panic_abort = external constant i32");
      for (const g of this.globals) su.addInitialGlobal(g);
      globalsCursor = this.globals.length;
      streamer = su;
    }

    // Where the lines of the function being emitted begin.
    let mark = this.out.length;

    // Each instance's turn, timed until the next one's begins, as the share of the file holding it.
    let turn: Started = {
      timing: false,
      outer: 0,
      start: 0,
      cpuOuter: 0,
      cpuStart: 0,
    };
    let turnAt: usize = 0;
    let fnTurn: Started = {
      timing: false,
      outer: 0,
      start: 0,
      cpuOuter: 0,
      cpuStart: 0,
    };
    let fnTurnName = "";
    // The instance emitted last, whose tables only its own emission reads go as the next is entered.
    // The last of all keeps them until every table goes: it is still the current instance while
    // what follows the functions is made.
    let entered: InstanceId | undefined = undefined;
    const totalCount: usize =
      streamer !== undefined ? workList.length : this.instances.length;
    const plainList: InstanceId[] =
      streamer !== undefined ? [] : [...this.instances];
    for (let idx: usize = 0; idx < totalCount; idx++) {
      const instance: InstanceId =
        streamer !== undefined ? workList[idx]!.instance : plainList[idx]!;
      const nextGroup: string | undefined =
        streamer !== undefined ? workList[idx]!.group : undefined;
      fileEnd(this.tables.session, turnAt, "codegen", turn, true);
      if (fnTurn.timing)
        fnEnd(this.tables.session, turnAt, fnTurnName, "codegen", fnTurn);
      turn = fileStart(this.tables.session);
      fnTurn = fnStart(this.tables.session);
      if (turn.timing || fnTurn.timing) {
        const b = this.bodyAt(instance);
        turnAt = b.start;
        if (fnTurn.timing) fnTurnName = b.name.clone();
      }
      if (streamer !== undefined) {
        const spliced = this.out.splice(mark as i64);
        const drained = this.packLines(spliced);
        const newGlobals = this.globals.slice(globalsCursor as i64);
        globalsCursor = this.globals.length;
        let newIntrinsics: string[] = [];
        for (const line of this.intrinsics) {
          if (intrinsicsSeen.has(line)) continue;
          intrinsicsSeen.add(line);
          const m = /@([\w.]+)\(/.exec(line);
          if (m === null || !this.foreign.has(m[1]!)) newIntrinsics.push(line);
        }
        let newRustDrops: string[] = [];
        for (const name of this.rustDrops) {
          if (rustDropsSeen.has(name)) continue;
          rustDropsSeen.add(name);
          newRustDrops.push(name);
        }
        if (activeGroup === "__foreign__") {
          for (const p of drained)
            for (const l of p.split("\n")) streamer.addDeclare(l);
          for (const g of newGlobals) streamer.addDeclare(g);
        } else if (activeGroup !== undefined) {
          streamer.addInstanceOutput(
            drained,
            newGlobals,
            newIntrinsics,
            newRustDrops,
          );
          { let ready = streamer.takeReady(); while (ready.length > 0) sink.onUnit(ready.shift()!); }
        }
        mark = this.out.length;
        if (nextGroup !== activeGroup) {
          if (
            activeGroup !== undefined &&
            activeGroup !== "__foreign__" &&
            activeGroup !== ""
          ) {
            streamer.finishGroup();
            { let ready = streamer.takeReady(); while (ready.length > 0) sink.onUnit(ready.shift()!); }
          }
          if (nextGroup !== undefined && nextGroup !== "__foreign__")
            streamer.beginGroup(nextGroup);
          activeGroup = nextGroup;
        }
      } else if (prior === undefined) {
        this.pack(mark);
        mark = this.out.length;
      }
      if (
        this.bodyAt(instance).comptime !== undefined &&
        (!this.runtimeConsts.has(instance) ||
          this.partOf(instance) !== undefined)
      )
        continue;
      try {
        // A copy compiled as another instance of its function has no code of its own.
        if (
          this.shares.has(instance) &&
          this.shares.get(instance)!.template !== instance
        )
          continue;
        // A C function is declared under its own name, unless the runtime already declares it.
        if (this.bodyAt(instance).foreign === true) {
          const declared = this.bodyAt(instance).name;
          this.foreign.add(declared);
          if (this.bodyAt(instance).rust !== undefined) {
            // A Rust function's shim takes its handle first when it is a method, then its parameters
            // as they cross, the slot for the rest of what it gives, and where it puts a panic's message.
            const rust = this.symbol(instance);
            if (this.declaredRust.has(rust)) continue;
            this.declaredRust.add(rust);
            const self: string[] =
              this.bodyAt(instance).self !== undefined &&
              !this.bodyAt(instance).self!.constructor
                ? ["ptr"]
                : [];
            const gives = shimGives(
              this.tables.typing,
              rustGiven(
                this.tables.typing,
                this.tables.arenas,
                this.inst(instance),
              ),
            );
            let params: string[] = [...self];
            const signature = this.inst(instance).signature!.clone();
            for (const t of signature)
              for (const p of shimParams(
                this.tables.typing,
                rustCrossing(this.tables.typing, t),
              ))
                params.push(p);
            if (gives.out !== undefined && gives.out !== "") params.push("ptr");
            if (this.inst(instance).throws !== undefined) params.push("ptr");
            params.push("ptr");
            this.out.push(
              `declare ${gives.returns} ${rust}(${params.join(", ")})`,
            );
            this.out.push("");
            continue;
          }
          if (this.bodyAt(instance).probe === true) {
            this.declareProbe(instance);
            continue;
          }
          if (shimmed(this.tables.typing, this.inst(instance))) {
            this.transfers().declareShim(instance);
            continue;
          }
          if (!DECLARED.has(this.bodyAt(instance).name)) {
            const linkage =
              this.bodyAt(instance).weak === true ? "extern_weak " : "";
            const line2 = `declare ${linkage}${crossed(this.tables.typing, this.inst(instance).returns)} ${this.symbol(instance)}(${this.stdCalls().cParams(instance)})`;
            this.out.push(line2);
            this.out.push("");
          }
          continue;
        }
        if (
          prior !== undefined &&
          !this.unnamed.has(instance) &&
          this.stdCalls().reused(prior!, instance)
        )
          continue;
        this.reemitted++;
        if (entered !== undefined && prior === undefined && !this.keepsCheck)
          this.releaseEmitted(entered!);
        this.enter(instance);
        entered = instance;
        this.self = this.bodyAt(instance).self?.type;
        this.allocas = [];
        this.body = [];
        this.targetFeatures = new Set<string>();
        this.temps = 0;
        this.labels = 0;
        this.numbered = new Map();
        this.block = "entry";
        this.pending = [];
        this.looked.clear();
        this.finished.clear();
        this.floor = 0;
        this.reserved.clear();
        this.scopes = [{ transient: false, held: [] }];
        this.pads = new Map();
        const type = this.inst(instance).returns;
        this.framed = new Set();
        // std's functions, its built-in modules' included, keep no frame, as Rust's short backtrace
        // hides std's internals; nor do the arrows the checker wraps around a callback.
        const from = sourceOf(
          this.src,
          this.file,
          this.bodyAt(instance).start,
          this.sources,
        ).file;
        const ours =
          this.bodyAt(instance).start < STD_BASE &&
          !BUILT_IN.test(from) &&
          !(this.harness && from === this.file) &&
          this.bodyAt(instance).closure?.made !== true;
        this.framingOn =
          (!this.release ||
            this.leaks ||
            this.profile ||
            this.heapProfile ||
            this.fuzz) &&
          (!this.library || this.fuzz) &&
          ours &&
          this.bodyAt(instance).signalSafe !== true;
        this.site = undefined;
        this.debuggingOn =
          this.debug &&
          this.bodyAt(instance).start < STD_BASE &&
          !BUILT_IN.test(from);
        this.marked = undefined;
        if (this.debuggingOn)
          this.allocas.push(
            `  ;fsh.fn ${this.bodyAt(instance).start} ${this.bodyAt(instance).end}`,
          );
        const generator = this.inst(instance).generator;
        const machine: GeneratorType | FutureType | undefined =
          generator !== undefined ? generator : this.inst(instance).future;
        this.keeping = undefined;
        this.keepingSlot = "";
        this.lasting = false;
        this.resuming =
          machine !== undefined
            ? {
                type: machine,
                frame: this.frameType(machine),
                resumes: [],
                start: this.label(),
                done: this.label(),
                held: new Map(),
              }
            : undefined;
        // A generator's variables, and its loops' state, are fields of the frame each `next()` is
        // given, which already holds its parameters.
        if (this.resuming !== undefined) {
          const field = (cg: Mut<Codegen>, at: string, i: usize) => {
            cg.allocas.push(
              `  ${at} = getelementptr ${cg.resuming!.frame}, ptr %frame, i32 0, i32 ${i}`,
            );
            cg.framed.add(at);
          };
          field(this, "%state", 0);
          // An async arrow's captures are its frame's copy of the closure; an async method's object is
          // borrowed through its frame, or held in it under `Own<this>`.
          if (this.bodyAt(instance).closure !== undefined) {
            field(this, "%env", 1);
            // Its copy of the captures is the future's own, dropped once the body is done.
            const part2 = this.inst(instance).closure!;
            this.transfers().own("%env", part2);
          }
          if (
            this.bodyAt(instance).self !== undefined &&
            !this.bodyAt(instance).self!.constructor
          ) {
            if (this.bodyAt(instance).self!.owned === true)
              field(this, "%this", 1);
            else {
              this.allocas.push(
                `  %this.at = getelementptr ${this.resuming!.frame}, ptr %frame, i32 0, i32 1`,
              );
              this.allocas.push("  %this = load ptr, ptr %this.at");
            }
          }
          const locals2 = this.inst(instance).frame!.locals.clone();
          for (const [local, i] of locals2) {
            const slot3 = this.statements().slot(local);
            field(this, slot3, i);
          }
          const frameFields = this.tables.typing.rec(machine!).frame;
          for (let i: usize = 0; i < frameFields.length; i++)
            if (
              [LOOP_OWN, LEFT_BY, LEFT_RETURN, LEFT_ERROR].includes(
                frameFields[i]!.name,
              )
            )
              field(this, `%loop${i}`, i);
          // A `for await` loop's third field is the future it awaits.
          const loops2 = this.inst(instance).frame!.loops.clone();
          for (const [s, i] of loops2) {
            const more: usize[] =
              (s as { await?: boolean }).await === true ? [i + 2] : [];
            for (const j of [i, i + 1, ...more]) field(this, `%loop${j}`, j);
          }
          const awaits2 = this.inst(instance).frame!.awaits.clone();
          for (const i of awaits2.values()) {
            field(this, `%await${i}`, i);
            if (frameFields[i - 1]!.name === HELD_TEMPORARIES)
              field(this, `%match${i - 1}`, i - 1);
          }
          const matches2 = this.inst(instance).frame!.matches.clone();
          for (const [e, i] of matches2) {
            field(this, `%match${i}`, i);
            if (frameFields[i - 1]!.name === HELD_TEMPORARIES)
              field(this, `%match${i - 1}`, i - 1);
            if (e.kind !== "match") continue;
            const gives = this.typeAt(e);
            if (gives !== undefined && gives !== "void" && gives !== "never")
              field(this, `%match${i + 1}`, i + 1);
          }
          const copies2 = this.inst(instance).frame!.copies.clone();
          for (const i of copies2.values()) field(this, `%copy${i}`, i);
          const lent2 = this.inst(instance).frame!.lent.clone();
          for (const i of lent2.values()) field(this, `%copy${i}`, i);
          for (let i: usize = 0; i < frameFields.length; i++) {
            if (frameFields[i]!.name === GIVEN_RETURN)
              field(this, "%given.return", i);
            if (frameFields[i]!.name === GIVEN_ERROR)
              field(this, "%given.error", i);
            if (frameFields[i]!.name === GIVEN_SENT)
              field(this, "%given.sent", i);
            if (frameFields[i]!.name === GIVEN_SENT_HAS)
              field(this, "%given.sent.has", i);
          }
          this.startBlock(this.resuming!.start);
          // The first `next`'s value has no `yield` to go to.
          this.statements().dropSent();
        }
        // Parameters are copied into slots like any other binding. One taken as a closure's address
        // and code is the caller's to drop.
        this.pairs = new Map();
        this.proven = new Set();
        this.boxed = undefined;
        this.knownTables = new Map();
        const shared = this.shares.get(instance);
        // What each parameter is, read before anything is emitted, which changes the generator.
        if (this.bodyAt(instance).params.some((p) => p.comptime))
          this.ranComptime.add(instance);
        const written = this.bodyAt(instance).params.map((p) => ({
          local: this.resolved(p),
          comptime: p.comptime,
          value: p.comptime
            ? comptimeParameter(this.tables, this.inst(instance), p)
            : null,
        }));
        const none: Pointers = {
          params: [],
          result: undefined,
          any: false,
          lent: [],
        };
        const pointers: Pointers =
          this.resuming === undefined ? this.pointers(instance) : none;
        let params = written.flatMap((p, k) => {
          const local = p.local;
          if (shared !== undefined && shared.code.has(k as usize)) {
            // Named by the parameter's place, not the program's count of locals, so it reads the
            // same however many locals the rest of the program declares.
            const at = `%"${this.loc(local).name}.pair.${k}"`;
            this.allocas.push(`  ${at} = alloca ${PAIR}`);
            const line9 = `store ${PAIR} %"${this.loc(local).name}.arg", ptr ${at}`;
            this.emit(line9);
            this.pairs.set(local, at);
            return [`${PAIR} %"${this.loc(local).name}.arg"`];
          }
          // A large one is the caller's copy, where it already is.
          const pointed =
            pointers.params.length > 0 ? pointers.params[k as usize]! : "";
          if (pointed !== "") {
            const slot = this.statements().slot(local);
            this.framed.add(slot);
            this.statements().declareVariable(local, (k as usize) + 1);
          }
          this.statements().reserve(local, (k as usize) + 1);
          const slot2 = this.statements().slot(local);
          const part3 = this.loc(local).type;
          // A lent one is the caller's to release.
          if (pointers.lent.length === 0 || !pointers.lent[k as usize]!)
            this.transfers().own(slot2, part3);
          // A comptime parameter isn't passed: its instance knows its value, and a generator's or
          // future's stores it in its frame as it starts.
          if (p.comptime) {
            const part4 = this.loc(local).type;
            const part5 = this.loc(local).type;
            const line3 = `store ${this.llvm(part5)} ${this.constants().bake(p.value, part4)}, ptr ${this.statements().slot(local)}`;
            this.emit(line3);
            return this.resuming !== undefined ? [""] : [];
          }
          if (this.resuming !== undefined) return [""];
          if (pointed !== "") {
            return [`ptr noalias ${slot2}`];
          }
          const part6 = this.loc(local).type;
          const line4 = `store ${this.llvm(part6)} %"${this.loc(local).name}.arg", ptr ${this.statements().slot(local)}`;
          this.emit(line4);
          const part7 = this.loc(local).type;
          return [`${this.llvm(part7)} %"${this.loc(local).name}.arg"`];
        });
        // A constructor or method works on its instance through a pointer, and a closure on what
        // it captured.
        if (this.bodyAt(instance).self !== undefined)
          params.unshift("ptr %this");
        if (
          this.bodyAt(instance).closure !== undefined ||
          this.hasTailEnv(instance)
        )
          params.unshift("ptr %env");
        if (pointers.result !== undefined) params.unshift("ptr noalias %sret");
        // A method owning its object drops it, unless the object moves out first.
        if (this.bodyAt(instance).self?.owned === true) {
          const owner = this.bodyAt(instance).self!.type;
          this.transfers().own("%this", owner, false);
        }
        this.captured = new Map();
        // A capture the closure holds lives in its environment; a borrowed one, where it points.
        const captures = [
          ...(this.inst(instance).captures ??
            new Map<LocalId, LocalId | "this">()),
        ];
        for (let i: usize = 0; i < captures.length; i++) {
          const [alias, from] = captures[i]!;
          const at = this.temp();
          // In a future the entry block is the only one every poll passes through.
          const part8 = this.inst(instance).closure!;
          const line = `${at} = getelementptr ${this.llvm(part8)}, ptr %env, i32 0, i32 ${this.tables.typing.fieldSlot(part8, i)}`;
          if (this.resuming !== undefined) this.allocas.push(`  ${line}`);
          else this.emit(line);
          const part9 = this.tables.typing.rec(this.inst(instance).closure!)
            .fields[i]!.type;
          if (!this.isRef(part9)) {
            this.captured.set(alias, at);
            continue;
          }
          const pointer = from === "this" ? "%this" : this.temp();
          const load = `${pointer} = load ptr, ptr ${at}`;
          if (this.resuming !== undefined) this.allocas.push(`  ${load}`);
          else this.emit(load);
          this.captured.set(alias, pointer);
        }
        if (this.bodyAt(instance).closure !== undefined)
          this.self = selfOf(this.tables.arenas, this.bodyAt(instance))?.type;
        // The statements are taken out of the body while they are lowered, so reading them doesn't
        // hold the generator they change.
        const tree = this.bodyAt(instance).tree;
        let unsteady = this.mutLent(instance, this.statementsAt(instance));
        for (const name of closureAssigned(this.statementsAt(instance)))
          unsteady.add(name);
        this.unsteady = unsteady;
        const statements = this.tables.arenas.takeTree(tree);
        try {
          this.statements().closedHere();
          this.emitContractEntry(instance);
          for (const each of statements) this.statements().statement(each);
        } finally {
          this.tables.arenas.setTree(tree, statements);
        }
        this.numbers().raise();
        // Falling off the end drops what the body holds there, at its closing brace.
        this.site = {
          start: this.bodyAt(instance).end - 1,
          end: this.bodyAt(instance).end,
        };
        // The last block is unreachable when every path returned; the checker guarantees it for values.
        if (type === "void" || this.resuming !== undefined) {
          if (this.resuming === undefined) this.emitContractExit(undefined);
          this.futures().leave(undefined);
        } else this.emit("unreachable");
        if (this.resuming !== undefined) {
          // Each `next()` or poll goes on from where the last stopped: the start, a `yield` or an
          // `await`, or the end. A finished future is never polled again.
          // Advancing a generator already finished drops what was sent; one finishing in this very
          // call has dropped or taken it already, and comes to `done` directly.
          const sent = this.recOf(this.resuming!.type);
          const finished =
            sent?.kind === "generator" &&
            sent.sends !== undefined &&
            this.needsDrop(sent.sends)
              ? this.label()
              : this.resuming!.done;
          if (finished !== this.resuming!.done) {
            this.startBlock(finished);
            this.statements().dropSent();
            this.emit(`br label %${this.resuming!.done}`);
          }
          this.startBlock(this.resuming!.done);
          const resumed = this.tables.typing.rec(this.resuming!.type);
          if (resumed.kind === "generator" && resumed.returns !== undefined) {
            // Its return value went to the `next()` that finished it, and there is no other, as in
            // Rust, where a coroutine resumed after it completed panics.
            const [bodyStart, bodyEnd] = [
              this.bodyAt(instance).start,
              this.bodyAt(instance).end,
            ];
            const panicPlace = this.where({ start: bodyStart, end: bodyEnd });
            const line8 = `call void @fsh_rt_panic(ptr ${this.cString(`panicked at ${panicPlace}:\ngenerator resumed after it finished\n`)})`;
            this.transfers().unwinding(line8);
            this.emit("unreachable");
          } else if (resumed.kind === "generator") {
            const resultType2 = this.futures().resultType(instance);
            const answer2 = this.statements().answer(undefined, resumed.yields);
            const line5 = `ret ${resultType2} ${this.futures().yieldedAs(answer2)}`;
            this.emit(line5);
          } else if (this.futures().finalizes(instance))
            this.futures().resumedClosed(instance);
          else this.emit("unreachable");
          const resumes = [this.resuming!.start, ...this.resuming!.resumes]
            .map((at, i) => `i32 ${i}, label %${at}`)
            .join(" ");
          const frame = this.pushFrame(instance);
          for (const pushed of frame) this.allocas.push(pushed);
          // A generator `return()` or `throw()` resumes carries CLOSING or THROWING in its state,
          // which it goes on from as from any other: the state is read without them.
          if (this.statements().closable()) {
            this.allocas.push("  %resumed.raw = load i32, ptr %state");
            this.allocas.push(
              `  %closing = icmp sge i32 %resumed.raw, ${CLOSING}`,
            );
            if (this.statements().throwable()) {
              this.allocas.push(
                `  %throwing.bit = and i32 %resumed.raw, ${THROWING}`,
              );
              this.allocas.push("  %throwing = icmp ne i32 %throwing.bit, 0");
            }
            this.allocas.push(
              `  %resumed = and i32 %resumed.raw, ${ASKED - 1}`,
            );
          } else if (this.futures().closesAtAwaits()) {
            // A cancel at an `await` inside a `try` with a `finally` resumes it with CLOSING, to leave.
            this.allocas.push("  %resumed.raw = load i32, ptr %state");
            this.allocas.push(
              `  %closing = icmp sge i32 %resumed.raw, ${CLOSING}`,
            );
            this.allocas.push(
              `  %resumed = and i32 %resumed.raw, ${CLOSING - 1}`,
            );
          } else if (this.tables.typing.heldFrame(this.resuming!.type)) {
            this.allocas.push("  %resumed.raw = load i32, ptr %state");
            this.allocas.push(
              `  %resumed = and i32 %resumed.raw, ${PINNED - 1}`,
            );
          } else this.allocas.push("  %resumed = load i32, ptr %state");
          this.relocateFrame();
          // A run that panics leaves its generator finished, since a next() may still come to one
          // held where the panic didn't drop it; a run that pauses says where it goes on from.
          if (resumed.kind === "generator")
            this.allocas.push("  store i32 -1, ptr %state");
          const asyncBudget =
            !this.release &&
            resumed.kind === "future" &&
            this.bodyAt(instance).budget !== undefined;
          if (asyncBudget) {
            const bName = this.cString(this.frameName(instance));
            const bLimit = this.bodyAt(instance).budget!;
            this.allocas.push(
              `  call void @fsh_rt_alloc_budget_resume(ptr %frame, ptr ${bName}, i64 ${bLimit}, i32 %resumed)`,
            );
          }
          this.allocas.push(
            `  switch i32 %resumed, label %${finished} [ ${resumes} ]`,
          );
          // A generator taking values through `next(x)` is given one, and whether it was.
          const sends =
            resumed.kind === "generator" ? resumed.sends : undefined;
          const takes =
            resumed.kind === "future" || resumed.async === true
              ? "ptr %frame, ptr %cx"
              : sends !== undefined
                ? `ptr %frame, ${this.llvm(sends)} %sent, i1 %sent.has`
                : "ptr %frame";
          const pollType = this.futures().resultType(instance);
          const linkage =
            this.bodyAt(instance).weak === true ? "weak" : "internal";
          const addr =
            linkage === "internal" &&
            (this.release || this.inst(instance).bindings.size > 0)
              ? "unnamed_addr "
              : "";
          const line6 = `define ${linkage} ${pollType} ${this.symbol(instance)}(${takes}) ${addr}${this.hinted(instance)}${this.featureAttrs()}${this.unwinds} {`;
          const reachStore = this.fnReachStoreFor(instance, from);
          this.out.push(line6);
          this.out.push("entry:");
          for (const pushed of this.allocas) this.out.push(pushed);
          for (const pushed of reachStore) this.out.push(pushed);
          const more = asyncBudget
            ? this.popFrame(this.popBudgetAsync(pollType, this.body))
            : this.popFrame(this.body);
          for (const pushed of more) this.out.push(pushed);
          this.out.push("}");
          this.out.push("");
          continue;
        }
        // Fish's own functions stay inside this module, so two libraries never clash over them.
        const named = pointers.any
          ? pointerSymbol(this.symbol(instance))
          : this.symbol(instance);
        const gives =
          pointers.result !== undefined
            ? "void"
            : this.futures().resultType(instance);
        const linkage =
          this.bodyAt(instance).weak === true ? "weak" : "internal";
        const reachHookBody = this.fnReachHook(instance, gives, params.length);
        if (reachHookBody !== undefined) {
          this.out.push(
            `define ${linkage} ${gives} ${named}(${params.join(", ")}) noinline ${this.unwinds} {`,
          );
          this.out.push("entry:");
          for (const pushed of reachHookBody!) this.out.push(pushed);
          this.out.push("}");
          this.out.push("");
          continue;
        }
        const patchable = this.isHotPatchable(instance);
        if (patchable) this.hotPatchSlot(instance);
        const addr =
          !patchable &&
          linkage === "internal" &&
          (this.release || this.inst(instance).bindings.size > 0)
            ? "unnamed_addr "
            : "";
        const rawHinted = this.hinted(instance);
        const hinted = patchable
          ? rawHinted.replace("alwaysinline ", "")
          : rawHinted;
        const noinlineAttr =
          patchable && !hinted.includes("noinline") ? "noinline " : "";
        const line7 = `define ${linkage} ${gives} ${named}(${params.join(", ")}) ${addr}${hinted}${noinlineAttr}${this.featureAttrs()}${this.unwinds} {`;
        const reachStore = this.fnReachStoreFor(instance, from);
        const frame = this.pushFrame(instance);
        const budget = this.pushBudget(instance);
        this.out.push(line7);
        this.out.push("entry:");
        const budgeted = this.popBudget(budget.length > 0, this.body);
        const allowPtr =
          this.inst(instance).hasMusttail === true ||
          this.bodyAt(instance).closure?.made === true;
        const unlinked = this.popFrame(budgeted);
        const more2 = allowPtr
          ? threadedTailCalls(unlinked, params, gives, this.allocas)
          : tailCalls(unlinked, params, gives);
        // Only a body with a retain has pairs to leave out, so the others aren't copied for it.
        if (more2.some((l) => l.includes("_retain(ptr %"))) {
          for (const pushed of elided([
            ...this.allocas,
            ...reachStore,
            ...frame,
            ...budget,
            ...more2,
          ]))
            this.out.push(pushed);
        } else {
          for (const pushed of this.allocas) this.out.push(pushed);
          for (const pushed of reachStore) this.out.push(pushed);
          for (const pushed of frame) this.out.push(pushed);
          for (const pushed of budget) this.out.push(pushed);
          for (const pushed of more2) this.out.push(pushed);
        }
        this.out.push("}");
        this.out.push("");
      } catch (e) {
        const message = `${this.inst(instance).symbol}: ${(e as CompileError).message}`;
        if (this.collecting) this.failed.push(message);
        else throw e;
        const line8 = `declare void ${this.symbol(instance)}()`;
        this.out.push(line8);
        this.out.push("");
      }
    }

    fileEnd(this.tables.session, turnAt, "codegen", turn, true);
    if (fnTurn.timing)
      fnEnd(this.tables.session, turnAt, fnTurnName, "codegen", fnTurn);
    if (streamer !== undefined) {
      const spliced = this.out.splice(mark as i64);
        const drained = this.packLines(spliced);
      const newGlobals = this.globals.slice(globalsCursor as i64);
      globalsCursor = this.globals.length;
      let newIntrinsics: string[] = [];
      for (const line of this.intrinsics) {
        if (intrinsicsSeen.has(line)) continue;
        intrinsicsSeen.add(line);
        const m = /@([\w.]+)\(/.exec(line);
        if (m === null || !this.foreign.has(m[1]!)) newIntrinsics.push(line);
      }
      let newRustDrops: string[] = [];
      for (const name of this.rustDrops) {
        if (rustDropsSeen.has(name)) continue;
        rustDropsSeen.add(name);
        newRustDrops.push(name);
      }
      if (activeGroup === "__foreign__") {
        for (const p of drained)
          for (const l of p.split("\n")) streamer.addDeclare(l);
        for (const g of newGlobals) streamer.addDeclare(g);
      } else if (activeGroup !== undefined) {
        streamer.addInstanceOutput(
          drained,
          newGlobals,
          newIntrinsics,
          newRustDrops,
        );
        { let ready = streamer.takeReady(); while (ready.length > 0) sink.onUnit(ready.shift()!); }
      }
      if (
        activeGroup !== undefined &&
        activeGroup !== "__foreign__" &&
        activeGroup !== ""
      ) {
        streamer.finishGroup();
        { let ready = streamer.takeReady(); while (ready.length > 0) sink.onUnit(ready.shift()!); }
      }
    } else if (prior === undefined) {
      this.pack(mark);
    }
    partEnd(this.tables.session, "codegen functions", timer);
    timer = partStart(this.tables.session);
    this.framingOn = false;

    this.debuggingOn = false;

    if (this.frames)
      this.globals.push("@fsh_rt_frames = external thread_local global ptr");

    if (prior !== undefined) this.keptCancels(prior!);
    // A cancel function wanted while making one may want another.
    for (let done = new Set<InstanceId>(); done.size < this.cancelled.size;) {
      for (const i of [...this.cancelled]) {
        if (done.has(i)) continue;
        done.add(i);
        this.futures().cancelFunction(i);
      }
    }

    // A library has no main, and keeps the instance it was given, which only a program's entry reads.

    this.main =
      this.instances.find((i) => this.inst(i).symbol === "main") ?? this.main;

    const hotPatchReg = this.emitHotPatchRegistration();
    const fnReachFns = this.emitFnReachModule();

    // Built before the module is put together, since its message adds a global.
    this.start = this.library
      ? this.instances
          .filter((i) => this.bodyAt(i).exported === true)
          .flatMap((i) => this.futures().exported(i))
      : [...hotPatchReg, ...fnReachFns, ...this.entry()];

    this.filled = this.fillConstants();
    const entries = this.out.length;
    for (const i of [...this.wanted].toSorted(
      (a, b) => (a as i64) - (b as i64),
    ))
      this.valueEntry(i);
    if (prior === undefined) this.pack(entries);
    // Last, so what the entry and the fillers made is not taken from the last build as well.
    if (prior !== undefined) this.pullKept(prior!);
    partEnd(this.tables.session, "codegen tail", timer);

    if (streamer !== undefined) {
      timer = partStart(this.tables.session);
      const abort: string[] =
        this.library && !this.fuzz
          ? []
          : [
              `@fsh_panic_abort = constant i32 ${this.panic === "abort" || this.fuzz ? 1 : 0}`,
            ];
      const splicedTail = this.out.splice(0);
      const tailOut = this.packLines(splicedTail);
      const startPacked = this.packLines([...this.start]);
      const filledPacked = this.packLines([...this.filled]);
      let tailPieces: string[] = [...tailOut, ...startPacked, ...filledPacked];
      let tailGlobals: string[] = [
        ...this.globals.slice(globalsCursor as i64),
        ...abort,
      ];
      let tailIntrinsics: string[] = [];
      for (const line of this.intrinsics) {
        if (intrinsicsSeen.has(line)) continue;
        intrinsicsSeen.add(line);
        const m = /@([\w.]+)\(/.exec(line);
        if (m === null || !this.foreign.has(m[1]!)) tailIntrinsics.push(line);
      }
      let tailRustDrops: string[] = [];
      for (const name of this.rustDrops) {
        if (rustDropsSeen.has(name)) continue;
        rustDropsSeen.add(name);
        tailRustDrops.push(name);
      }
      const shims = cShimText(this.cLines, this.cShims);
      this.streamResult = streamer.finishProgram(
        tailPieces,
        tailGlobals,
        tailIntrinsics,
        tailRustDrops,
        shims,
      );
      { let ready = streamer.takeReady(); while (ready.length > 0) sink.onUnit(ready.shift()!); }
      this.out = [];
      if (!this.keepsCheck) this.releaseTables();
      partEnd(this.tables.session, "codegen assembly", timer);
      return [];
    }

    // Every function is emitted, so nothing reads what the check recorded of each expression again,
    // and putting the module together below is where codegen holds the most. They can't go one
    // instance at a time: the comptime interpreter walks an emitted function's body by them when a
    // later function reads a constant or runs a `comptime` block.
    if (prior === undefined && !this.keepsCheck) this.releaseTables();
    timer = partStart(this.tables.session);

    // Definitions in order of their names, rather than of when they were made, so a function
    // has the same place among them whatever the program around it.
    // The runtime reads which way a panic goes. A library leaves it to the runtime's default, so
    // two libraries in one program don't both define it; its exports abort on a panic anyway.
    const abort: string[] =
      this.library && !this.fuzz
        ? []
        : [
            `@fsh_panic_abort = constant i32 ${this.panic === "abort" || this.fuzz ? 1 : 0}`,
          ];
    // Omit runtime `declare` lines for symbols this module itself exports, so a Fish runtime unit
    // object defining `@fsh_uni_*` or `@fsh_rt_*` does not duplicate its own declaration.
    let definedByStart = new Set<string>();
    for (const line of this.start) {
      const m = /^define [^@]*@"?([\w.]+)"?\(/.exec(line);
      if (m !== null) definedByStart.add(m[1]!);
    }
    const baseRuntimeDecls =
      definedByStart.size === 0
        ? RUNTIME
        : RUNTIME.filter((line) => {
            const m = /^declare [^@]*@"?([\w.]+)"?\(/.exec(line);
            return m === null || !definedByStart.has(m[1]!);
          });
    const runtimeDecls =
      this.release && !this.leaks && !this.heapProfile && !this.ownership
        ? withAllocatorAttrs(baseRuntimeDecls)
        : baseRuntimeDecls;
    const panicHookDecl: string[] =
      this.exportPanicHook !== undefined &&
      !definedByStart.has(this.exportPanicHook!)
        ? [`declare void @"${this.exportPanicHook!}"() noreturn`]
        : [];
    const module = [
      ...this.globals.toSorted(),
      ...abort,
      ...cShimText(this.cLines, this.cShims),
      "",
      ...runtimeDecls,
      ...panicHookDecl,
      ...[...this.intrinsics]
        .filter((line) => !this.foreign.has(/@([\w.]+)\(/.exec(line)![1]!))
        .toSorted(),
      ...[...this.rustDrops]
        .toSorted()
        .map((name) => `declare void ${name}(ptr, ptr)`),
      "",
      ...byName(this.out),
      ...this.start,
      ...this.filled,
      "",
    ];
    // Each named struct the module uses, defined once ahead of everything.
    const whole = [
      ...typeDefinitions(this.tables.typing, [
        ...module,
        ...this.defines.types.keys(),
      ]),
      ...module,
    ];
    this.out = [];
    partEnd(this.tables.session, "codegen assembly", timer);
    return whole;
  }

  // Joins `lines` into one string for each function among them, from its `define` line to its
  // closing brace, leaving other lines as-is.
  packLines(lines: string[]): string[] {
    let out: string[] = [];
    let chunk: string[] = [];
    for (const line of lines) {
      if (chunk.length === 0 && !line.startsWith("define ")) {
        out.push(line);
        continue;
      }
      chunk.push(line);
      if (line === "}") {
        out.push(chunk.join("\n"));
        chunk = [];
      }
    }
    if (chunk.length > 0) out.push(chunk.join("\n"));
    return out;
  }

  // Computes the LLVM `declare` line for an instance before its body is emitted, so units
  // flushed earlier can declare forward references to functions emitted in later units.
  declarationForInstance(
    this: Mut<this>,
    i: InstanceId,
    kind: "value" | "pointer" | "cancel",
  ): string {
    if (kind === "cancel")
      return `declare void ${this.futures().cancelSymbol(i)}(ptr, ptr)`;
    const generator = this.inst(i).generator;
    const future = this.inst(i).future;
    const machine: GeneratorType | FutureType | undefined =
      generator !== undefined ? generator : future;
    if (machine !== undefined) {
      const resumed = this.tables.typing.rec(machine);
      const sends = resumed.kind === "generator" ? resumed.sends : undefined;
      const takes =
        resumed.kind === "future" || resumed.async === true
          ? "ptr, ptr"
          : sends !== undefined
            ? `ptr, ${this.llvm(sends)}, i1`
            : "ptr";
      const retType = this.futures().resultType(i);
      const sym = this.symbol(i);
      return `declare ${retType} ${sym}(${takes})`;
    }
    const pointers = this.pointers(i);
    const hasClosure =
      this.bodyAt(i).closure !== undefined || this.hasTailEnv(i);
    const hasSelf = this.bodyAt(i).self !== undefined;
    const paramCount = this.bodyAt(i).params.length;
    let params: string[] = [];
    if (kind === "pointer" && pointers.result !== undefined)
      params.push("ptr noalias");
    if (hasClosure) params.push("ptr");
    if (hasSelf) params.push("ptr");
    for (let k: usize = 0; k < paramCount; k++) {
      const p: Ref<Param> = this.bodyAt(i).params[k]!;
      if (p.comptime) continue;
      const share = this.shares.get(i);
      if (share !== undefined && share.code.has(k)) {
        params.push(PAIR);
      } else if (
        kind === "pointer" &&
        pointers.params.length > 0 &&
        pointers.params[k]! !== ""
      ) {
        params.push("ptr noalias");
      } else {
        const localType = this.loc(this.inst(i).locals.get(p)!).type;
        params.push(this.llvm(localType));
      }
    }
    const gives =
      kind === "pointer" && pointers.result !== undefined
        ? "void"
        : this.futures().resultType(i);
    const baseSym = this.symbol(i);
    const sym = kind === "pointer" ? pointerSymbol(baseSym) : baseSym;
    return `declare ${gives} ${sym}(${params.join(", ")})`;
  }

  // Joins the lines emitted since `from` into one string for each function among them, from its
  // `define` line to its closing brace, so the split into units takes a function's text as it is.
  // A module's text is millions of lines, and each held as a string of its own takes about as much
  // again as the text.
  pack(this: Mut<this>, from: usize): void {
    const lines = this.out.splice(from as i64);
    let chunk: string[] = [];
    for (const line of lines) {
      if (chunk.length === 0 && !line.startsWith("define ")) {
        this.out.push(line);
        continue;
      }
      chunk.push(line);
      if (line === "}") {
        const text = chunk.join("\n");
        this.out.push(this.records ? this.defines.add(text) : text);
        chunk = [];
      }
    }
    if (chunk.length > 0) this.out.push(chunk.join("\n"));
  }

  // Empties the tables of an emitted instance that only its own emission reads, which the comptime
  // interpreter never does, so they go once its function is written rather than with the rest. It
  // does read the raises of a function wrapping an error in one, to wrap it too, so those stay.
  releaseEmitted(this: Mut<this>, i: InstanceId) {
    let x = this.tables.arenas.instanceMut(i);
    let wraps = false;
    for (const r of x.raises.values()) if (r.via !== undefined) wraps = true;
    x.borrowsFrom = new NodeMap<Expr, Expr[]>();
    if (!wraps) x.raises = new NodeMap<Expr | Stmt, Raise>();
    x.caught = new NodeMap<Stmt, Type>();
    x.consumes = new Set<usize>();
    x.copiesOut = new NodeSet<Expr>();
  }

  // Empties each instance's tables of expressions, and its statements but for a constant's or the
  // start-up code's, which putting the module together reads. `locals` stays: a library's header
  // reads its exports' parameters from it after codegen. A build that keeps its check keeps them all.
  releaseTables(this: Mut<this>) {
    for (let i: usize = 1; i <= this.tables.arenas.instanceCount(); i++) {
      const written = this.bodyAt(i as InstanceId);
      const read = written.comptime !== undefined || written.name === START_UP;
      const tree = written.tree;
      if (!read) this.tables.arenas.setTree(tree, []);
      let fresh = emptyTables(this.tables.session.plain === true);
      let x = this.tables.arenas.instanceMut(i as InstanceId);
      x.types = fresh.types;
      x.calls = fresh.calls;
      x.setters = fresh.setters;
      x.coercions = fresh.coercions;
      x.jumps = fresh.jumps;
      x.borrowsFrom = fresh.borrowsFrom;
      x.raises = fresh.raises;
      x.caught = fresh.caught;
      x.consumes = fresh.consumes;
      x.patterns = fresh.patterns;
      x.copiesOut = fresh.copiesOut;
    }
  }

  loc(id: LocalId): Ref<Local> {
    return this.tables.arenas.localOf(id)!;
  }

  llvm(t: Type): string {
    return llvmOf(this.tables.typing, t);
  }

  frameType(t: Type): string {
    return frameOf(this.tables.typing, t);
  }

  // The attributes an instance's `@inline` and `@cold` marks ask for, each followed by a space.
  hinted(this: Mut<this>, i: InstanceId): string {
    const hints = this.bodyAt(i).hints === undefined ? undefined : this.bodyAt(i).hints.clone();
    return hints === undefined ? "" : hints.map((h) => `${h} `).join("");
  }

  // Target CPU features required by hardware intrinsics emitted in the current function.
  featureAttrs(): string {
    if (this.targetFeatures.size === 0) return "";
    let features: string[] = [];
    for (const f of this.targetFeatures) features.push(f);
    features.sort();
    return `"target-features"="${features.join(",")}" `;
  }

  // Instances made while compiling, as comptime makes, are named once they are met.
  symbol(this: Mut<this>, i: InstanceId): string {
    if (!this.names.has(i))
      this.names = symbolNames(this.tables.arenas, this.tables.typing);
    return symbolIn(this.tables.arenas, this.inst(i), this.names);
  }

  // The entry of a function taking its large values through pointers that takes every value as
  // one, under its symbol: a callable reaching it through a pointer, a vtable and an export call it.
  valueEntry(this: Mut<this>, i: InstanceId): void {
    const pointers = this.pointers(i);
    const share = this.shares.get(i);
    const result = this.futures().resultType(i);
    let taken: string[] = [];
    let given: string[] = [];
    let lines: string[] = [];
    if (pointers.result !== undefined) {
      const rAlign = this.alignOf(this.inst(i).returns);
      lines.push(
        rAlign !== undefined
          ? `  %sret = alloca ${result}, align ${rAlign}`
          : `  %sret = alloca ${result}`,
      );
      given.push("ptr %sret");
    }
    if (this.bodyAt(i).closure !== undefined || this.hasTailEnv(i))
      taken.push("ptr %env");
    if (this.bodyAt(i).self !== undefined) taken.push("ptr %this");
    for (const t of taken) given.push(t);
    let k: usize = 0;
    // What the body only borrows, this entry owns, and releases once the body is done.
    let lent: string[] = [];
    for (let p: usize = 0; p < this.bodyAt(i).params.length; p++) {
      if (this.bodyAt(i).params[p]!.comptime) continue;
      k++;
      const local = this.loc(
        this.inst(i).locals.get(this.bodyAt(i).params[p]!)!,
      );
      const value = `${share !== undefined && share.code.has(p) ? PAIR : this.llvm(local.type)} %"${local.name}.arg"`;
      taken.push(value);
      if (pointers.lent[p]!)
        lent.push(
          `  call void @fsh_rt_${local.type === "bigint" ? "big" : "str"}_release(ptr %"${local.name}.arg")`,
        );
      const pointed = pointers.params[p]!;
      if (pointed === "") {
        given.push(value);
        continue;
      }
      const at = `%"arg.${k}"`;
      const pAlign = this.alignOf(local.type);
      lines.push(
        pAlign !== undefined
          ? `  ${at} = alloca ${pointed}, align ${pAlign}`
          : `  ${at} = alloca ${pointed}`,
      );
      lines.push(`  store ${value}, ptr ${at}`);
      given.push(`ptr ${at}`);
    }
    const hpSlot = this.hotPatchSlot(i);
    if (hpSlot !== undefined)
      lines.push(`  %hp.fn = load atomic ptr, ptr ${hpSlot} acquire, align 8`);
    const callee =
      hpSlot !== undefined ? "%hp.fn" : pointerSymbol(this.symbol(i));
    const call = `${callee}(${given.join(", ")})`;
    const symbol = this.symbol(i);
    const hinted = this.hinted(i);
    const linkage = this.bodyAt(i).weak === true ? "weak" : "internal";
    const addr =
      linkage === "internal" && (this.release || this.inst(i).bindings.size > 0)
        ? "unnamed_addr "
        : "";
    this.out.push(
      `define ${linkage} ${result} ${symbol}(${taken.join(", ")}) ${addr}${hinted}${this.unwinds} {`,
    );
    this.out.push("entry:");
    for (const line of lines) this.out.push(line);
    if (lent.length > 0) {
      const shape = pointers.result !== undefined ? "void" : result;
      const assign = shape === "void" ? "" : "%r = ";
      if (this.panic === "abort")
        this.out.push(`  ${assign}call ${shape} ${call}`);
      else {
        this.out.push(
          `  ${assign}invoke ${shape} ${call} to label %done unwind label %pad`,
        );
        this.out.push("pad:");
        this.out.push("  %caught = landingpad { ptr, i32 } cleanup");
        for (const line of lent) this.out.push(line);
        this.out.push("  resume { ptr, i32 } %caught");
        this.out.push("done:");
      }
      for (const line of lent) this.out.push(line);
      if (pointers.result !== undefined) {
        this.out.push(`  %r = load ${result}, ptr %sret`);
        this.out.push(`  ret ${result} %r`);
      } else
        this.out.push(shape === "void" ? "  ret void" : `  ret ${result} %r`);
    } else if (pointers.result !== undefined) {
      this.out.push(`  call void ${call}`);
      this.out.push(`  %r = load ${result}, ptr %sret`);
      this.out.push(`  ret ${result} %r`);
    } else if (result === "void") {
      this.out.push(`  call void ${call}`);
      this.out.push("  ret void");
    } else {
      this.out.push(`  %r = call ${result} ${call}`);
      this.out.push(`  ret ${result} %r`);
    }
    this.out.push("}");
    this.out.push("");
  }

  // A function's symbol as code that reaches it other than by a direct call names it: the entry
  // taking every value as one, made for it when its body takes some through pointers.
  valueSymbol(this: Mut<this>, i: InstanceId): string {
    const share = this.shares.get(i);
    if (
      share !== undefined &&
      share.template !== i &&
      share.code.size === 0
    )
      return this.valueSymbol(share.template);
    if (this.pointers(i).any) this.wanted.add(i);
    return this.symbol(i);
  }

  // Whether `i` is a user function eligible for live hot-patching through an atomic slot.
  isHotPatchable(i: InstanceId): boolean {
    if (!this.hotPatch) return false;
    const x = this.inst(i);
    if (x.symbol === "main") return false;
    if (x.future !== undefined || x.generator !== undefined) return false;
    const b = this.bodyAt(i);
    if (b.name === "main" || b.start >= STD_BASE) return false;
    if (b.foreign === true || b.rust !== undefined || b.probe === true)
      return false;
    if (b.comptime !== undefined || b.init === true) return false;
    if (b.closure !== undefined) return false;
    if (this.shares.has(i) && this.shares.get(i)!.template !== i) return false;
    return true;
  }

  // The mutable global slot holding the active function pointer for `i`, or undefined.
  hotPatchSlot(this: Mut<this>, i: InstanceId): string | undefined {
    if (!this.isHotPatchable(i)) return undefined;
    const actualSym = this.pointers(i).any
      ? pointerSymbol(this.symbol(i))
      : this.symbol(i);
    const slot = hotPatchSlotName(actualSym);
    if (!this.hotPatchSlots.has(slot)) this.hotPatchSlots.set(slot, actualSym);
    return slot;
  }

  // Emits the dispatch slots and startup registration function for hot-patchable binaries.
  private emitHotPatchRegistration(this: Mut<this>): string[] {
    if (!this.hotPatch) return [];
    const instances = [...this.instances];
    for (const inst of instances) {
      if (this.isHotPatchable(inst)) this.hotPatchSlot(inst);
    }
    const entries = [...this.hotPatchSlots];
    let body: string[] = [];
    for (const [slot, actualSym] of entries) {
      this.globals.push(`${slot} = global ptr ${actualSym}, align 8`);
      const nameStr = this.cString(hotPatchExportName(actualSym));
      body.push(
        `  call void @fsh_rt_hotpatch_register(ptr ${nameStr}, ptr ${slot})`,
      );
    }
    body.push("  call void @fsh_rt_hotpatch_init()");
    body.push("  ret void");
    return [
      `define internal void @"fsh.hotpatch.register"() ${this.unwinds} {`,
      "entry:",
      ...body,
      "}",
      "",
    ];
  }

  // Lowers the pure-Fish fn-reach hook stubs when `--fn-reach` is active.
  private fnReachHook(
    i: InstanceId,
    gives: string,
    paramCount: usize,
  ): string[] | undefined {
    if (!this.fnReach || paramCount !== 0) return undefined;
    const name = this.bodyAt(i).name;
    if (name === FN_REACH_HOOK_RESET && gives === "void")
      return ['  call void @"fsh.fnreach.reset"()', "  ret void"];
    if (name === FN_REACH_HOOK_TAKE && gives === "ptr")
      return ['  %r = call ptr @"fsh.fnreach.take"()', "  ret ptr %r"];
    if (name === FN_REACH_HOOK_ENABLED && gives === "i1")
      return ["  ret i1 true"];
    return undefined;
  }

  // Assigns a stable sequential reachability index to user functions and returns the entry store.
  private fnReachStoreFor(
    this: Mut<this>,
    i: InstanceId,
    from: string,
  ): string[] {
    if (!this.fnReach) return [];
    const b = this.bodyAt(i);
    if (
      b.start >= STD_BASE ||
      BUILT_IN.test(from) ||
      b.closure?.made === true ||
      b.name === START_UP ||
      b.name === FN_REACH_HOOK_RESET ||
      b.name === FN_REACH_HOOK_TAKE ||
      b.name === FN_REACH_HOOK_ENABLED
    )
      return [];
    const label = fnReachLabel(from, this.frameName(i));
    let id = this.fnReachIndex.get(label);
    if (id === undefined) {
      id = this.fnReachEntries.length;
      this.fnReachEntries.push(label.clone());
      this.fnReachIndex.set(label, id);
    }
    return [fnReachEntryStore(id!)];
  }

  // Emits the reachability globals, declarations, and runtime helpers for `--fn-reach`.
  private emitFnReachModule(this: Mut<this>): string[] {
    if (!this.fnReach) return [];
    const ir = fnReachModuleIr(this.fnReachEntries);
    for (const g of ir.globals) this.globals.push(g);
    for (const d of ir.declarations) this.intrinsics.add(d);
    return [...ir.functions, ""];
  }

  // What of a function goes through pointers: nothing for C and Rust functions, generators and
  // futures, comptime parameters or closures a shared body is given as pairs.
  pointers(this: Mut<this>, i: InstanceId): Pointers {
    if (!this.pointed.has(i)) {
      const x = this.inst(i);
      const b = this.bodyAt(i);
      const plain =
        b.foreign !== true &&
        b.comptime === undefined &&
        x.generator === undefined &&
        x.future === undefined;
      const share = this.shares.get(i);
      const lent = this.lentParams(
        i,
        plain && share === undefined && b.rust === undefined,
      );
      const big = (t: Type): boolean =>
        t !== "void" && byteSize(this.tables.typing, t) > BY_POINTER;
      const params = b.params.map((p, k): string => {
        if (
          !plain ||
          p.comptime ||
          (share !== undefined && share.code.has(k as usize))
        )
          return "";
        const t = this.loc(x.locals.get(p)!).type;
        return big(t) ? this.llvm(t) : "";
      });
      const bytes =
        (x.returns === "void" ? 0 : byteSize(this.tables.typing, x.returns)) +
        (x.throws !== undefined
          ? 8 + byteSize(this.tables.typing, x.throws)
          : 0);
      const result =
        plain && bytes > BY_POINTER ? this.futures().resultType(i) : undefined;
      this.pointed.set(i, {
        result,
        any:
          result !== undefined ||
          params.some((p) => p !== "") ||
          lent.some((l) => l),
        params,
        lent,
      });
    }
    return this.pointed.get(i)!.clone();
  }

  // What a probe's call sites refer to: DTrace's two symbols, or the semaphore stapsdt reads.
  declareProbe(this: Mut<this>, instance: InstanceId): void {
    const name = this.bodyAt(instance).name;
    const params = this.inst(instance).signature!.clone();
    const kind = probeKind(
      this.tables.session.build?.triple ?? "",
      process.platform,
    );
    if (kind === "dtrace") {
      const symbols = dtraceSymbols(name, params);
      this.out.push(
        `declare void ${symbols.probe}(${params.map((t) => (t === "string" ? "ptr" : "i64")).join(", ")})`,
      );
      this.out.push(`declare i32 ${symbols.enabled}()`);
      this.out.push("");
    } else if (kind === "stapsdt") this.globals.push(semaphoreGlobal(name));
  }

  // The parameters a body borrows from its caller: a string or bigint it never assigns, by name
  // anywhere in it, nested functions included, and never lends as `Mut`, there or in a closure,
  // which the check noted on the parameter itself. Releasing one is the caller's, which already
  // holds it for as long as the call runs, so the pair of a retain for the call and the body's
  // release at each of its exits cancels.
  lentParams(i: InstanceId, may: boolean): boolean[] {
    const b = this.bodyAt(i);
    const x = this.inst(i);
    if (!may) return b.params.map(() => false);
    const assigned = assignedNames(this.statementsAt(i));
    return b.params.map((p) => {
      if (p.comptime || p.rest || p.pattern.kind !== "ident") return false;
      const local = this.loc(x.locals.get(p)!);
      return (
        (local.type === "string" || local.type === "bigint") &&
        !assigned.has(local.name) &&
        !this.tables.changed.has(local.localId)
      );
    });
  }

  // The names a body lends as `Mut` in its own statements, or that a closure in it changes. What a
  // closure lends is in its own instance's tables, not this one's.
  mutLent(i: InstanceId, statements: Ref<Stmt[]>): Set<string> {
    let names = new Set<string>();
    const hir = this.hirFor(i);
    const x = this.inst(i);
    walk({ of: "stmts", node: statements }, (n) => {
      if (n.of !== "expr") return;
      const r = this.recOf(hir.coercionOf(n.node.id));
      if (r?.kind !== "ref" || !r.mutable) return;
      let e: Ref<Expr> = n.node;
      while (
        e.kind === "nonNull" ||
        e.kind === "as" ||
        e.kind === "satisfies" ||
        e.kind === "unsafe"
      )
        e = readsFrom(e);
      const read: Ref<Expr> = e;
      if (read.kind === "ident") names.add(read.name);
    });
    for (const c of x.inner ?? []) {
      const inner = this.inst(c);
      // One the last build's body wrote, or a check thrown away did, isn't in this one.
      if (inner.retired === true) continue;
      if (inner.captures === undefined || inner.changed === undefined) continue;
      for (const [alias, from] of inner.captures)
        if (from !== "this" && inner.changed.has(alias))
          names.add(this.loc(from).name);
    }
    return names;
  }

  recOf<T extends Type>(
    t: T | undefined,
  ): RecordOf<Exclude<T, string>> | undefined {
    return t === undefined || typeof t === "string"
      ? undefined
      : this.tables.typing.rec(t as Exclude<T, string>);
  }

  kindOf(t: Type | undefined): TypeRecord["kind"] | undefined {
    return this.tables.typing.kindOf(t);
  }

  isRef(t: Type): boolean {
    return this.kindOf(t) === "ref";
  }

  // Whether indexing a value reads an element: an array's, or a fixed array's, through a
  // reference too.
  indexes(t: Type): boolean {
    const held = this.referent(t);
    const kind = this.kindOf(held);
    return kind === "array" || kind === "fixed";
  }

  relays(this: Mut<this>, from: Type, to: DynType): boolean {
    return this.places().relays(from, to);
  }

  // What a reference points to, or the type itself.
  referent(t: Type): Type {
    if (typeof t === "string") return t;
    const r = this.tables.typing.rec(t);
    return r.kind === "ref" ? r.to : t;
  }

  // Whether a value of the type holds a Rust handle or an instance with a disposer, which only move.
  moveOnly(t: Type): boolean {
    return this.tables.typing.holdsMoveOnly(t);
  }

  // Makes `id` the instance being emitted, lowering its typed tree.
  enter(this: Mut<this>, id: InstanceId): void {
    this.current = id;
    if (this.facts.instance !== id) {
      this.facts = lowerInstance(this.tables.arenas, id);
      const b = this.bodyAt(id);
      const skip =
        b.async === true || b.generator === true || b.comptime !== undefined;
      this.stackArrays = skip
        ? new Set<usize>()
        : collectStackArrays(
            this.tables.arenas,
            id,
            this.facts,
            this.tables.typing,
          );
    }
  }

  // The tree of the instance being emitted. A reused define sets `current` without entering, as
  // it reads no facts; one read there would read another function's, so it stops instead.
  tree(): Ref<Hir> {
    const entered: Ref<Hir> | undefined =
      this.facts.instance === this.current ? this.facts : undefined;
    return entered!;
  }

  hirFor(id: InstanceId): Hir {
    return lowerInstance(this.tables.arenas, id);
  }

  typeAt(e: Ref<Expr>): Type | undefined {
    return this.tree().typeOf(e.id);
  }

  typeById(id: usize): Type | undefined {
    return this.tree().typeOf(id);
  }

  typed(e: Ref<Expr>): boolean {
    return this.tree().typeOf(e.id) !== undefined;
  }

  coercionAt(e: Ref<Expr>): Type | undefined {
    return this.tree().coercionOf(e.id);
  }

  coerced(e: Ref<Expr>): boolean {
    return this.tree().coercionOf(e.id) !== undefined;
  }

  localAt(n: Ref<Expr | Stmt | Param | ObjectProp>): LocalId | undefined {
    return this.tree().localOf(n.id);
  }

  localById(id: usize): LocalId | undefined {
    return this.tree().localOf(id);
  }

  callOf(e: Ref<Expr>): InstanceId | undefined {
    return this.tree().callOf(e.id);
  }

  callById(id: usize): InstanceId | undefined {
    return this.tree().callOf(id);
  }

  called(e: Ref<Expr>): boolean {
    return this.tree().callOf(e.id) !== undefined;
  }

  setterOf(e: Ref<Expr>): InstanceId | undefined {
    return this.tree().setterOf(e.id);
  }

  // The id of the loop, switch or labeled statement a `break` or `continue` leaves, or of the
  // arm a `return` inside a match arm gives its value to.
  jumpAt(s: Ref<Stmt>): usize | undefined {
    return this.tree().jumpOf(s.id);
  }

  // The integer operators, lowered into the function being emitted.
  lowering(this: Mut<this>): Lowering<Codegen> {
    return new Lowering(this);
  }

  // Sets the function being emitted aside and starts an empty one, which keeps no frame and
  // carries no debug marks.
  setAside(this: Mut<this>): Emission {
    const saved: Emission = {
      allocas: this.allocas.splice(0, this.allocas.length as i64),
      body: this.body.splice(0, this.body.length as i64),
      temps: this.temps,
      labels: this.labels,
      block: this.block,
      pending: this.pending.splice(0, this.pending.length as i64),
      scopes: this.scopes.splice(0, this.scopes.length as i64),
      framingOn: this.framingOn,
      debuggingOn: this.debuggingOn,
      padding: this.padding,
      leavingNow: this.leavingNow,
      padSharing: this.padSharing,
      sharedPad: this.sharedPad,
      sharedFrom: this.sharedFrom.splice(0, this.sharedFrom.length as i64),
      aside: this.aside,
      pads: this.pads.clone(),
      keeping: this.keeping,
      keepingSlot: this.keepingSlot,
      lending: this.lending,
      framing: this.framing,
      targetFeatures: this.targetFeatures.clone(),
    };
    this.startFresh();
    this.framingOn = false;
    this.debuggingOn = false;
    // A helper made while a pad is emitted isn't in it: a drop in it that panics still unwinds.
    this.padding = false;
    this.leavingNow = false;
    this.padSharing = false;
    this.aside = true;
    this.keeping = undefined;
    this.keepingSlot = "";
    this.lending = false;
    this.framing = false;
    return saved;
  }

  // Sets aside the instructions of the function being emitted, keeping what it has pending and
  // its scopes, while a helper with no values of its own is made.
  setAsideBody(this: Mut<this>): Emission {
    const saved: Emission = {
      allocas: this.allocas.splice(0, this.allocas.length as i64),
      body: this.body.splice(0, this.body.length as i64),
      temps: this.temps,
      labels: this.labels,
      block: this.block,
      pending: [],
      scopes: [],
      framingOn: this.framingOn,
      debuggingOn: this.debuggingOn,
      padding: this.padding,
      leavingNow: this.leavingNow,
      padSharing: this.padSharing,
      sharedPad: this.sharedPad,
      sharedFrom: this.sharedFrom.splice(0, this.sharedFrom.length as i64),
      aside: this.aside,
      pads: this.pads.clone(),
      keeping: this.keeping,
      keepingSlot: this.keepingSlot,
      lending: this.lending,
      framing: this.framing,
      targetFeatures: this.targetFeatures.clone(),
    };
    this.temps = 0;
    this.labels = 0;
    this.block = "entry";
    this.pads = new Map();
    this.framingOn = false;
    this.debuggingOn = false;
    // Its drops are plain calls: an unwind's pad would reach the scopes it keeps, which aren't its own.
    this.padding = true;
    this.leavingNow = false;
    this.padSharing = false;
    this.aside = true;
    this.keeping = undefined;
    this.keepingSlot = "";
    this.lending = false;
    this.framing = false;
    return saved;
  }

  takeUpBody(this: Mut<this>, saved: Emission): void {
    this.padding = saved.padding;
    this.leavingNow = saved.leavingNow;
    this.padSharing = saved.padSharing;
    this.sharedPad = saved.sharedPad;
    this.sharedFrom = saved.sharedFrom;
    this.aside = saved.aside;
    this.pads = saved.pads;
    this.allocas = saved.allocas;
    this.body = saved.body;
    this.temps = saved.temps;
    this.labels = saved.labels;
    this.block = saved.block;
    this.framingOn = saved.framingOn;
    this.debuggingOn = saved.debuggingOn;
    this.keeping = saved.keeping;
    this.keepingSlot = saved.keepingSlot;
    this.lending = saved.lending;
    this.framing = saved.framing;
    this.targetFeatures = saved.targetFeatures;
  }

  // Starts an empty function in place of the one being emitted.
  startFresh(this: Mut<this>): void {
    this.allocas = [];
    this.body = [];
    this.targetFeatures = new Set<string>();
    this.temps = 0;
    this.labels = 0;
    this.block = "entry";
    this.pending = [];
    this.scopes = [];
    this.pads = new Map();
  }

  // Takes up again a function `setAside` set aside.
  takeUp(this: Mut<this>, saved: Emission): void {
    this.allocas = saved.allocas;
    this.body = saved.body;
    this.temps = saved.temps;
    this.labels = saved.labels;
    this.block = saved.block;
    this.pending = saved.pending;
    this.scopes = saved.scopes;
    this.pads = saved.pads;
    this.framingOn = saved.framingOn;
    this.debuggingOn = saved.debuggingOn;
    this.padding = saved.padding;
    this.leavingNow = saved.leavingNow;
    this.padSharing = saved.padSharing;
    this.sharedPad = saved.sharedPad;
    this.sharedFrom = saved.sharedFrom;
    this.aside = saved.aside;
    this.keeping = saved.keeping;
    this.keepingSlot = saved.keepingSlot;
    this.lending = saved.lending;
    this.framing = saved.framing;
    this.targetFeatures = saved.targetFeatures;
  }

  mayPanic(this: Mut<this>, call: string): void {
    this.transfers().unwinding(call);
  }

  // Conversions between the ways two types hold one value, and tests of which a union holds.
  conversions(this: Mut<this>): Conversions<Codegen> {
    return new Conversions(this);
  }

  // The places of the function being emitted, as the move check read them.
  places(this: Mut<this>): Places<Instance> {
    return new Places(
      this.tables.typing,
      this.tables.arenas,
      this.tables.arenas.instanceOf(this.current)!,
      true,
      this.placeFaults,
    );
  }

  printer(this: Mut<this>, stream: 1 | 2): Printer<Codegen> {
    const held = this.tables.grouped;
    return new Printer(this, stream, held);
  }

  convert(this: Mut<this>, v: string, from: Type, to: Type): string {
    return this.conversions().convert(v, from, to);
  }

  // The value of `x`, an operand of the test `e`; a guarded test keeps its left operand from
  // what its right one may do.
  operandOf(
    this: Mut<this>,
    x: Ref<Expr>,
    e: Ref<Expr>,
    guarded: boolean,
  ): string {
    if (guarded && e.kind === "binary" && x.id === e.left.id) {
      if (!this.writes(e.right)) this.looksAt(x, true);
      return this.transfers().operandBefore(x, e.right);
    }
    this.looksAt(x, true);
    return this.value(x, false);
  }

  deep(
    this: Mut<this>,
    a: string,
    aType: Type,
    b: string,
    bType: Type,
  ): string {
    return this.glueCode().deepEquals(a, b, aType, bType);
  }

  insideHolds(this: Mut<this>, v: string, held: Type, part: Type): string {
    return this.glueCode().insideHolds(v, held, part);
  }

  inspect(this: Mut<this>, v: string, type: Type): string {
    return this.glueCode().inspected(v, type);
  }

  // A frame that moved since it last ran moves each reference it holds into itself by as much.
  // Only a reference into the frame's old place changes, and none is bound before the first run.
  // One that stayed where it was, as nearly every resume finds it, only compares the two places.
  relocateFrame(this: Mut<this>): void {
    const fields = this.tables.typing.rec(this.resuming!.type).frame;
    const at = fields.findIndex((f) => f.name === FRAME_AT);
    if (at < 0) return;
    const frame = this.resuming!.frame;
    const shift = this.label();
    const kept = this.label();
    let lines = [
      `  %frame.at = getelementptr ${frame}, ptr %frame, i32 0, i32 ${at}`,
      "  %frame.was = load i64, ptr %frame.at",
      "  %frame.now = ptrtoint ptr %frame to i64",
      "  %frame.moved = icmp ne i64 %frame.now, %frame.was",
      `  br i1 %frame.moved, label %${shift}, label %${kept}`,
      `${shift}:`,
      "  %frame.by = sub i64 %frame.now, %frame.was",
      `  %frame.end = getelementptr ${frame}, ptr null, i32 1`,
      "  %frame.size = ptrtoint ptr %frame.end to i64",
      "  %frame.ran = icmp ne i32 %resumed, 0",
    ];
    // What a caller hands in points outside the frame, even to where the frame was.
    const given = [GIVEN_SENT, GIVEN_RETURN, GIVEN_ERROR];
    let within: Type[] = [];
    for (let i: usize = 0; i < fields.length; i++) {
      const type = fields[i]!.type;
      if (given.includes(fields[i]!.name) || typeof type === "string") continue;
      if (fields[i]!.name === HELD_TEMPORARIES) {
        const moves = this.resuming!.held.get(i);
        if (moves !== undefined) for (const line of moves) lines.push(line);
        continue;
      }
      if (fields[i]!.name !== KEPT_SUBJECT) {
        this.shiftIn(type, frame, "%frame", `i32 0, i32 ${i}`, lines, within);
        continue;
      }
      // A subject kept outside the frame didn't move, and a reference it holds into the frame did.
      const held = this.tables.typing.rec(type);
      if (held.kind !== "array" || !this.tables.typing.holdsRef(held.element))
        continue;
      const subject = `%frame.kept${i}`;
      const [some, none] = [this.label(), this.label()];
      lines.push(
        `  ${subject}.at = getelementptr ${frame}, ptr %frame, i32 0, i32 ${i}, i32 0`,
      );
      lines.push(`  ${subject} = load ptr, ptr ${subject}.at`);
      lines.push(`  ${subject}.made = icmp ne ptr ${subject}, null`);
      lines.push(`  br i1 ${subject}.made, label %${some}, label %${none}`);
      lines.push(`${some}:`);
      const of = this.llvm(held.element);
      this.shiftIn(held.element, of, subject, "i32 0", lines, within);
      lines.push(`  br label %${none}`);
      lines.push(`${none}:`);
    }
    lines.push("  store i64 %frame.now, ptr %frame.at");
    lines.push(`  br label %${kept}`);
    lines.push(`${kept}:`);
    for (const line of lines) this.allocas.push(line);
  }

  // The temporaries the frame's field `i` holds are each a `type` in the field `at` of a block of
  // type `whole`: leaves `relocateFrame` the lines moving the references their disposers may read.
  relocateHeld(
    this: Mut<this>,
    i: usize,
    whole: string,
    parts: Ref<{ type: Type; at: usize }[]>,
  ): void {
    const late = parts.filter((p) =>
      this.tables.typing.readsWhenDropped(p.type),
    );
    if (late.length === 0) return;
    const block = `%frame.temporaries${i}`;
    const [some, none] = [this.label(), this.label()];
    let lines = [
      `  ${block}.at = getelementptr ${this.resuming!.frame}, ptr %frame, i32 0, i32 ${i}`,
      `  ${block} = load ptr, ptr ${block}.at`,
      `  ${block}.made = icmp ne ptr ${block}, null`,
      `  br i1 ${block}.made, label %${some}, label %${none}`,
      `${some}:`,
    ];
    let within: Type[] = [];
    for (const { type, at } of late)
      this.shiftIn(type, whole, block, `i32 0, i32 ${at}`, lines, within);
    lines.push(`  br label %${none}`);
    lines.push(`${none}:`);
    if (this.resuming !== undefined) this.resuming.held.set(i, lines);
  }

  // Moves the reference at `path` in the `of` at `base` by as much as the frame moved, when it
  // points into the frame's old place.
  shiftRef(
    r: string,
    of: string,
    base: string,
    path: string,
    lines: Mut<string[]>,
  ): void {
    for (const line of [
      `  ${r}.at = getelementptr ${of}, ptr ${base}, ${path}`,
      `  ${r} = load ptr, ptr ${r}.at`,
      `  ${r}.int = ptrtoint ptr ${r} to i64`,
      `  ${r}.off = sub i64 ${r}.int, %frame.was`,
      `  ${r}.inside = icmp ult i64 ${r}.off, %frame.size`,
      `  ${r}.moves = and i1 ${r}.inside, %frame.ran`,
      `  ${r}.to = getelementptr i8, ptr ${r}, i64 %frame.by`,
      `  ${r}.now = select i1 ${r}.moves, ptr ${r}.to, ptr ${r}`,
      `  store ptr ${r}.now, ptr ${r}.at`,
    ])
      lines.push(line);
  }

  // Moves each reference the `type` at `path` in the `of` at `base` holds, wherever the typing's
  // `shiftable` finds one: in its fields, in the member a union holds and in an array's elements.
  // A place dropped or not yet made is all zeros, as the frame's own drop needs it: no array to
  // walk, and a member whose references are null.
  shiftIn(
    this: Mut<this>,
    type: Type,
    of: string,
    base: string,
    path: string,
    lines: Mut<string[]>,
    within: Mut<Type[]>,
  ): void {
    if (
      typeof type === "string" ||
      within.includes(type) ||
      !this.tables.typing.holdsRef(type)
    )
      return;
    const r = this.tables.typing.rec(type);
    if (r.kind === "ref") {
      const held = `%frame.ref${this.temps++}`;
      if (this.llvm(type) === "ptr") this.shiftRef(held, of, base, path, lines);
      return;
    }
    within.push(type);
    if (r.kind === "object" || r.kind === "class" || r.kind === "variant") {
      for (const [part, i] of this.parts(type))
        this.shiftIn(part, of, base, `${path}, i32 ${i}`, lines, within);
    } else if (r.kind === "fixed") {
      const each = this.shiftEach(`${r.size}`, lines);
      const at = `${path}, i64 ${each.i}`;
      this.shiftIn(r.element, of, base, at, lines, within);
      for (const line of each.after) lines.push(line);
    } else if (r.kind === "array") {
      const soa = soaElementClass(this.tables.typing, type);
      if (soa !== undefined) {
        const fields = soaFields(this.tables.typing, soa);
        for (let k: usize = 0; k < fields.length; k++) {
          const f: Ref<Field> = fields[k]!;
          if (!this.tables.typing.holdsRef(f.type)) continue;
          const held = `%frame.held${this.temps++}`;
          lines.push(
            `  ${held}.at = getelementptr ${of}, ptr ${base}, ${path}, i32 ${k}, i32 0`,
          );
          lines.push(`  ${held} = load ptr, ptr ${held}.at`);
          lines.push(
            `  ${held}.count = getelementptr ${of}, ptr ${base}, ${path}, i32 ${k}, i32 1`,
          );
          lines.push(`  ${held}.length = load i64, ptr ${held}.count`);
          const each = this.shiftEach(`${held}.length`, lines);
          const element = this.llvm(f.type);
          this.shiftIn(f.type, element, held, `i64 ${each.i}`, lines, within);
          for (const line of each.after) lines.push(line);
        }
      } else {
        const held = `%frame.held${this.temps++}`;
        lines.push(
          `  ${held}.at = getelementptr ${of}, ptr ${base}, ${path}, i32 0`,
        );
        lines.push(`  ${held} = load ptr, ptr ${held}.at`);
        lines.push(
          `  ${held}.count = getelementptr ${of}, ptr ${base}, ${path}, i32 1`,
        );
        lines.push(`  ${held}.length = load i64, ptr ${held}.count`);
        const each = this.shiftEach(`${held}.length`, lines);
        const element = this.llvm(r.element);
        this.shiftIn(r.element, element, held, `i64 ${each.i}`, lines, within);
        for (const line of each.after) lines.push(line);
      }
    } else if (r.kind === "union") {
      const held = `%frame.union${this.temps++}`;
      const end = this.label();
      const other = nullPointerMember(this.tables.typing, type);
      if (other !== undefined) {
        let body: string[] = [];
        this.shiftIn(other, this.llvm(other), held, "i32 0", body, within);
        if (body.length > 0) {
          const at = this.label();
          lines.push(`  ${held} = getelementptr ${of}, ptr ${base}, ${path}`);
          lines.push(`  ${held}.val = load ptr, ptr ${held}`);
          lines.push(`  ${held}.some = icmp ne ptr ${held}.val, null`);
          lines.push(`  br i1 ${held}.some, label %${at}, label %${end}`);
          lines.push(`${at}:`);
          for (const line of body) lines.push(line);
          lines.push(`  br label %${end}`);
          lines.push(`${end}:`);
        }
      } else {
        let cases: string[] = [];
        let bodies: string[] = [];
        for (let k: usize = 0; k < r.members.length; k++) {
          const member = r.members[k]!;
          let body: string[] = [];
          this.shiftIn(member, this.llvm(member), held, "i32 0", body, within);
          if (body.length === 0) continue;
          const at = this.label();
          cases.push(`i32 ${k}, label %${at}`);
          bodies.push(`${at}:`);
          for (const line of body) bodies.push(line);
          bodies.push(`  br label %${end}`);
        }
        if (cases.length > 0) {
          lines.push(
            `  ${held}.at = getelementptr ${of}, ptr ${base}, ${path}, i32 0`,
          );
          lines.push(`  ${held}.tag = load i32, ptr ${held}.at`);
          lines.push(
            `  ${held} = getelementptr ${of}, ptr ${base}, ${path}, i32 1`,
          );
          lines.push(
            `  switch i32 ${held}.tag, label %${end} [ ${cases.join(" ")} ]`,
          );
          for (const line of bodies) lines.push(line);
          lines.push(`${end}:`);
        }
      }
    }
    within.pop();
  }

  // Opens a loop over `count` places: the index's name, and the lines that close the loop.
  shiftEach(
    this: Mut<this>,
    count: string,
    lines: Mut<string[]>,
  ): { i: string; after: string[] } {
    const i = `%frame.i${this.temps++}`;
    const [before, head, body, next, done] = [
      this.label(),
      this.label(),
      this.label(),
      this.label(),
      this.label(),
    ];
    for (const line of [
      `  br label %${before}`,
      `${before}:`,
      `  br label %${head}`,
      `${head}:`,
      `  ${i} = phi i64 [ 0, %${before} ], [ ${i}.next, %${next} ]`,
      `  ${i}.more = icmp ult i64 ${i}, ${count}`,
      `  br i1 ${i}.more, label %${body}, label %${done}`,
      `${body}:`,
    ])
      lines.push(line);
    return {
      i,
      after: [
        `  br label %${next}`,
        `${next}:`,
        `  ${i}.next = add i64 ${i}, 1`,
        `  br label %${head}`,
        `${done}:`,
      ],
    };
  }

  // A framed function's entry pushes its frame: a generator or future's on each resume, since it
  // pops at every suspend, so an `await` chain or a generator's resumer is the stack below it.
  // The record is `{ site, name, prev }`, the site first so each call's store is to the slot
  // itself; nothing else outlives the entry block, so unoptimized code spills nothing more.
  pushFrame(this: Mut<this>, i: InstanceId): string[] {
    if (!this.framingOn) return [];
    this.frames = true;
    const closure = this.bodyAt(i).closure === undefined ? undefined : this.bodyAt(i).closure.clone();
    if (closure !== undefined && closure.self === undefined) {
      const written = this.bodyAt(i);
      const start = written.start;
      const place = this.placeOf({ start, end: written.end });
      this.notePlace(start, place);
    }
    const name = this.cString(this.frameName(i));
    if (this.profile) {
      return [
        `  %fsh.site = alloca ${FRAME}`,
        `  %fsh.name = getelementptr ${FRAME}, ptr %fsh.site, i32 0, i32 1`,
        `  %fsh.link = getelementptr ${FRAME}, ptr %fsh.site, i32 0, i32 2`,
        '  %fsh.prev = load atomic ptr, ptr @fsh_rt_frames syncscope("singlethread") monotonic, align 8',
        "  store volatile ptr null, ptr %fsh.site",
        `  store volatile ptr ${name}, ptr %fsh.name`,
        "  store volatile ptr %fsh.prev, ptr %fsh.link",
        // A fence and a monotonic store, not a release store: unoptimized, clang 18 for ARM64
        // Linux stores a release to a thread-local at its offset rather than its address.
        '  fence syncscope("singlethread") release',
        '  store atomic ptr %fsh.site, ptr @fsh_rt_frames syncscope("singlethread") monotonic, align 8',
      ];
    }
    return [
      `  %fsh.site = alloca ${FRAME}`,
      `  %fsh.name = getelementptr ${FRAME}, ptr %fsh.site, i32 0, i32 1`,
      `  %fsh.link = getelementptr ${FRAME}, ptr %fsh.site, i32 0, i32 2`,
      "  %fsh.prev = load ptr, ptr @fsh_rt_frames",
      "  store ptr null, ptr %fsh.site",
      `  store ptr ${name}, ptr %fsh.name`,
      "  store ptr %fsh.prev, ptr %fsh.link",
      "  store ptr %fsh.site, ptr @fsh_rt_frames",
    ];
  }

  // Every return pops it; an unwinding panic leaves it, for the runtime to reset.
  popFrame(lines: Ref<string[]>): string[] {
    if (!this.framingOn) return [...lines];
    let n = 0;
    const profiled = this.profile;
    return lines.flatMap((line) => {
      if (!line.startsWith("  ret ")) return [line];
      const [link, prev] = [`%fsh.link${n}`, `%fsh.prev${n++}`];
      if (profiled) {
        return [
          `  ${link} = getelementptr ${FRAME}, ptr %fsh.site, i32 0, i32 2`,
          `  ${prev} = load volatile ptr, ptr ${link}`,
          '  fence syncscope("singlethread") seq_cst',
          `  store atomic ptr ${prev}, ptr @fsh_rt_frames syncscope("singlethread") monotonic, align 8`,
          line,
        ];
      }
      return [
        `  ${link} = getelementptr ${FRAME}, ptr %fsh.site, i32 0, i32 2`,
        `  ${prev} = load ptr, ptr ${link}`,
        `  store ptr ${prev}, ptr @fsh_rt_frames`,
        line,
      ];
    });
  }

  // Enters a debug-build `@budget({ bytes })` frame on a sync function's stack.
  pushBudget(this: Mut<this>, i: InstanceId): string[] {
    if (this.release) return [];
    const limit = this.bodyAt(i).budget;
    if (limit === undefined) return [];
    const name = this.cString(this.frameName(i));
    return [
      "  %fsh.ab = alloca { ptr, i64, i64, i64, ptr }",
      `  call void @fsh_rt_alloc_budget_enter(ptr %fsh.ab, ptr ${name}, i64 ${limit})`,
    ];
  }

  // Exits a sync function's `@budget` frame before every return.
  popBudget(active: boolean, lines: Ref<string[]>): string[] {
    if (!active) return [...lines];
    return lines.flatMap((line) =>
      line.startsWith("  ret ")
        ? ["  call void @fsh_rt_alloc_budget_exit(ptr %fsh.ab)", line]
        : [line],
    );
  }

  // Leaves an async function's `@budget` frame before every poll return, keeping its accounting
  // alive across Pending (tag 0) suspends and finalizing on Ready (tag != 0).
  popBudgetAsync(pollType: string, lines: Ref<string[]>): string[] {
    const prefix = `  ret ${pollType} `;
    let n = 0;
    return lines.flatMap((line) => {
      if (!line.startsWith(prefix)) return [line];
      const val = line.slice(prefix.length as i64);
      const tag = `%fsh.ab.tag${n++}`;
      return [
        `  ${tag} = extractvalue ${pollType} ${val}, 0`,
        `  call void @fsh_rt_alloc_budget_leave(ptr %frame, i8 ${tag})`,
        line,
      ];
    });
  }

  // A frame's name: the function as written, a generic one's instance without its number, a
  // nested function by its name and an arrow by where it starts.
  // Instances of one function that differ only in the closures given to parameters it only calls,
  // or hands on to functions that do the same, are compiled once: each such parameter is passed as
  // the closure's address and its body's code, and the caller drops the closure once the call
  // returns. A walker given a different closure by every caller is otherwise copied for each.
  sharing(): Map<InstanceId, Share> {
    let groups = new Map<string, InstanceId[]>();
    let found = new Map<InstanceId, Map<usize, InstanceId | undefined>>();
    let handed = new Map<InstanceId, InstanceId[]>();
    let known = new Map<string, Uses>();
    for (const i of this.instances) {
      const only = callbacksOnlyCalled(
        this.tables.arenas,
        this.tables.typing,
        i,
        (_) => true,
        known,
      );
      if (only.at.size === 0) continue;
      found.set(i, only.code.clone());
      let to: InstanceId[] = [];
      for (const ts of only.to.values()) for (const t of ts) to.push(t);
      handed.set(i, to);
      const at = only.at;
      const b = this.bodyAt(i);
      let parts = [
        `${b.name}@${b.start}`,
        this.tables.typing.keyId(this.inst(i).returns),
        this.inst(i).throws === undefined
          ? ""
          : this.tables.typing.keyId(this.inst(i).throws!),
      ];
      let kAt: usize = 0;
      for (const p of b.params) {
        const k = kAt;
        kAt++;
        const get2 = this.inst(i).locals.get(p)!;
        const local = this.loc(get2);
        if (!at.has(k as usize)) {
          parts.push(this.tables.typing.keyId(local.type));
          continue;
        }
        // What calling it gives and takes, which every instance sharing the code must agree on: as
        // types, since one IR shape can hold values that are dropped or dispatched differently.
        const target = only.code.get(k);
        parts.push(
          target === undefined
            ? "*"
            : `*${this.inst(target).throws === undefined ? "" : this.tables.typing.keyId(this.inst(target).throws!)}*${this.tables.typing.keyId(this.inst(target).returns)}(${this.bodyAt(
                target,
              )
                .params.map((q) =>
                  this.tables.typing.keyId(
                    this.loc(this.inst(target).locals.get(q)!).type,
                  ),
                )
                .join(",")})`,
        );
      }
      let bound = [...this.inst(i).bindings];
      bound.sort(([a], [b]) => (a < b ? -1 : 1));
      for (const [name, t] of bound) {
        if (name.startsWith("#") && at.has(parseInt(name.slice(1))! as usize))
          continue;
        parts.push(`${name}=${this.tables.typing.keyId(t)}`);
      }
      const key = parts.join("|");
      groups.getOrInsert(key, []).push(i);
    }
    let out = new Map<InstanceId, Share>();
    for (const group of groups.values()) {
      if (group.length < 2) continue;
      let template = group[0]!;
      for (const id of group)
        if (this.inst(id).symbol < this.inst(template).symbol) template = id;
      for (const id of group)
        out.set(id, {
          template,
          code: found.get(id)!,
        });
    }
    // A shared instance hands on the closures it takes as it was given them, so a function it
    // hands them to takes them the same way, with no other instance to share its code or not.
    let todo = [...out.keys()];
    while (todo.length > 0) {
      const id = todo.pop()!;
      const next: InstanceId[] = handed.has(id) ? [...handed.get(id)!] : [];
      for (const t of next) {
        if (out.has(t) || !found.has(t)) continue;
        out.set(t, {
          template: t,
          code: found.get(t)!,
        });
        todo.push(t);
      }
    }
    // Generic instances of the same non-std function whose bound type parameters are scalar
    // non-dropping types with identical LLVM representation and identical calls/locals share one
    // body ahead of time so streaming units never need retroactive rewrites across units.
    let scalarGroups = new Map<string, InstanceId[]>();
    for (const i of this.instances) {
      if (out.has(i)) continue;
      const b = this.bodyAt(i);
      const x = this.inst(i);
      if (
        b.start >= STD_BASE ||
        programMade(b.name) ||
        !x.symbol.includes("#") ||
        b.foreign === true ||
        b.comptime !== undefined ||
        b.exported === true ||
        b.weak === true ||
        b.closure !== undefined ||
        b.self !== undefined ||
        x.generator !== undefined ||
        x.future !== undefined ||
        x.tailEnv === true ||
        x.unreached !== undefined ||
        x.unrun !== undefined ||
        x.absent !== undefined ||
        x.raises.size > 0 ||
        x.caught.size > 0 ||
        x.patterns.size > 0 ||
        x.spelled !== undefined ||
        x.coercions.size > 0 ||
        x.setters.size > 0 ||
        b.params.some((p) => p.comptime)
      )
        continue;
      let eligible = x.bindings.size > 0;
      if (eligible) {
        for (const t of x.bindings.values()) {
          if (
            needsDrop(this.tables.typing, t) ||
            !(
              isNumeric(t) ||
              t === "boolean" ||
              t === "void" ||
              t === "null" ||
              t === "never"
            )
          ) {
            eligible = false;
            break;
          }
        }
      }
      if (!eligible) continue;
      const scalarTag = (t: Type): string => this.tables.typing.keyId(t);
      let parts: string[] = [
        `${b.name}@${b.start}`,
        scalarTag(x.returns),
        x.throws === undefined ? "" : this.tables.typing.keyId(x.throws!),
      ];
      for (const p of b.params) {
        const lt = this.loc(x.locals.get(p)!).type;
        parts.push(scalarTag(lt));
      }
      let localKeys: string[] = [];
      for (const [node, localId] of x.locals) {
        const loc = this.loc(localId);
        localKeys.push(
          `${node.start}:${node.end}:${loc.name}=${scalarTag(loc.type)}`,
        );
      }
      localKeys.sort();
      parts.push(`locals=${localKeys.join(",")}`);
      let callKeys: string[] = [];
      for (const [node, target] of x.calls) {
        const resolved =
          target === i
            ? "self"
            : `${out.has(target) ? out.get(target)!.template : target}`;
        callKeys.push(`${node.start}:${node.end}=${resolved}`);
      }
      callKeys.sort();
      parts.push(`calls=${callKeys.join(",")}`);
      let exprKeys: string[] = [];
      for (const [node, t] of x.types) {
        exprKeys.push(`${node.start}:${node.end}=${scalarTag(t)}`);
      }
      exprKeys.sort();
      parts.push(`exprs=${exprKeys.join(",")}`);
      const skey = parts.join("|");
      scalarGroups.getOrInsert(skey, []).push(i);
    }
    for (const group of scalarGroups.values()) {
      if (group.length < 2) continue;
      let template = group[0]!;
      for (const id of group)
        if (this.inst(id).symbol < this.inst(template).symbol) template = id;
      for (const id of group)
        out.set(id, {
          template,
          code: new Map<usize, InstanceId | undefined>(),
        });
    }
    return out;
  }

  // Where `at` is, as a generated name may say it: the function it is in, without a generic
  // instance's hash, and its offset from that function's start, so the name doesn't move when
  // code before the function does or another instance of it asks first.
  siteName(this: Mut<this>, at: Ref<Span>): string {
    const family = shortened(this.inst(this.current).symbol).replace(
      /(?<![.\s])#\w+$/,
      "",
    );
    // Read in the file as it is now, as a rebuild gives an edited body offsets of their own.
    const from = sourceOf(
      this.src,
      this.file,
      this.bodyAt(this.current).start,
      this.sources,
    );
    const to = sourceOf(this.src, this.file, at.start, this.sources);
    return `${family}+${(to.offset as i64) - (from.offset as i64)}`;
  }

  // Without the suffix a top-level name takes to tell it apart from another file's, as messages show it.
  frameName(i: InstanceId): string {
    return this.writtenFrameName(i).replace(/(?<=[\w$])-fsh\d+\b/g, "");
  }

  // An instance's symbol, a class's copy of a base's member named as the member copied is.
  private writtenSymbol(i: InstanceId): string {
    const { symbol } = this.inst(i);
    const { name, copyOf } = this.bodyAt(i);
    let from = copyOf;
    let written = name;
    while (from !== undefined) {
      const body = this.tables.arenas.bodyOf(from);
      written = body.name;
      from = body.copyOf;
    }
    return symbol.startsWith(name)
      ? `${written}${symbol.slice(name.length as i64)}`
      : symbol;
  }

  private writtenFrameName(i: InstanceId): string {
    const closure = this.bodyAt(i).closure === undefined ? undefined : this.bodyAt(i).closure.clone();
    if (closure !== undefined) {
      if (closure.self !== undefined) return closure.self;
      const written = this.bodyAt(i);
      return `<arrow ${this.placeOf({ start: written.start, end: written.end }).split(":").slice(-2).join(":")}>`;
    }
    // A generic instance ends in `#<id>`, or `#<id>.<n>` when others are described alike, which no
    // frame shows; a private name is `#name` after a dot or space, renamed `#name@Class` when a base
    // declares one too.
    return shortened(this.writtenSymbol(i))
      .replace(/(?<![.\s])#\w+(\.\d+)?$/, "")
      .replace(/(#\w+)@[^.#\s]+/g, "$1");
  }

  // The part of a generated symbol telling `owner` apart in its family: all 64 bits of a hash of its
  // description rather than a count, so it is the same in every program making it, whatever order
  // its parts are made in. Owners described alike get numbered suffixes, in the order they come.
  stableId(
    this: Mut<this>,
    family: string,
    description: string,
    owner: string,
  ): string {
    const stem = fullDigest(description);
    let id = stem;
    for (
      let n = 1;
      this.taken.has(`${family} ${id}`) &&
      this.taken.get(`${family} ${id}`) !== owner;
      n++
    )
      id = `${stem}.${n}`;
    this.taken.set(`${family} ${id}`, owner);
    if (TYPED_HELPERS.has(family))
      this.helperTypes.set(`fsh.${family}.${id}`, `${family} ${description}`);
    return id;
  }

  // Whether comptime refused the const `c`; any other failure is reported as before, when it is
  // run again.
  refused(this: Mut<this>, c: InstanceId): boolean {
    try {
      let host = new ComptimeHost(this.tables);
      comptimeBody(host, c);
      return false;
    } catch (err) {
      return (
        err instanceof CompileError &&
        (refusal(err.key) ||
          (this.bodyAt(c).async === true && RUN_TIME.has(err.key)))
      );
    }
  }

  // The start-up code's function, when the program has one.
  startUpInstance(this: Mut<this>): InstanceId | undefined {
    for (const i of this.instances) {
      const b = this.bodyAt(i);
      if (
        b.name === START_UP &&
        b.closure === undefined &&
        b.self === undefined
      )
        return i;
    }
    return undefined;
  }

  // The consts the start-up code holds a making of, by their bodies' names.
  makings(this: Mut<this>): Set<string> {
    let out = new Set<string>();
    const at = this.startUpInstance();
    if (at === undefined) return out;
    for (const s of this.statementsAt(at!)) {
      const name = madeConst(s);
      if (name !== undefined) out.add(name);
    }
    return out;
  }

  // A const made at start-up that start-up code reads before making it, whatever path it takes, is
  // an error.
  madeInOrder(this: Mut<this>): void {
    if (this.startUpConsts.size === 0) return;
    let made = new Map<string, InstanceId>();
    for (const c of this.startUpConsts) made.set(this.bodyAt(c).name, c);
    const at = this.startUpInstance()!;
    this.unnamed = runUnnamed(this.tables, at);
    const early = readBeforeMade(
      this.tables,
      at,
      made,
      this.runtimeConsts,
      this.instances,
    );
    if (early !== undefined) this.deferred(early!);
  }

  // Where a const made at start-up lives, for a read of it at `at`, which panics where start-up code
  // gets here before making it, or a const's disposer does as the program ends, once this one is gone.
  startUpRead(this: Mut<this>, c: InstanceId, at: Ref<Span>): string {
    return this.startUpReadAs(c, at, c);
  }

  // Whether the start-up code itself is being emitted, not a closure in it, which goes by its name.
  private inStartUp(): boolean {
    const b = this.bodyAt(this.current);
    return b.name === START_UP && b.closure === undefined;
  }

  // `startUpRead`, with `named` the const the program wrote there, a part of `c` or `c` itself.
  private startUpReadAs(
    this: Mut<this>,
    c: InstanceId,
    at: Ref<Span>,
    named: InstanceId,
  ): string {
    const global = this.constantGlobal(c);
    const filled = this.filledConsts.has(c);
    if (
      (!filled && !this.startUpConsts.has(c)) ||
      ((filled || this.startUpMade.has(c)) && this.inStartUp())
    )
      return global;
    const [state, unmade] = [this.temp(), this.temp()];
    // Only what may run beside the start-up code, on another task, takes care to see the value too:
    // the rest reads the state as cheaply as it can.
    const order = this.unnamed.has(this.current) ? "acquire" : "unordered";
    this.emit(
      `${state} = load atomic i32, ptr ${lazyState(global)} ${order}, align 4`,
    );
    this.emit(`${unmade} = icmp ne i32 ${state}, 2`);
    this.lowering().panicIf(
      unmade,
      filled
        ? `'${this.constName(named)}' is read after the program's end drops it`
        : `'${this.constName(named)}' is read before the start-up code makes it, or after the program's end drops it`,
      at,
    );
    return global;
  }

  // A top-level const holding an aggregate lives in a global, filled once before main runs (or
  // as a library loads) and only ever read; its arrays and strings are never freed.
  constantGlobal(this: Mut<this>, c: InstanceId): string {
    this.reads.getOrInsert(this.current, new Set<InstanceId>()).add(c);
    const made = this.constantGlobals.get(c);
    if (made !== undefined && made !== "") return made;
    // A lazy const's global has a state beside it: 0 unmade, below 0 being made, 2 ready, 3
    // dropped; one made at start-up is never below 0.
    const lazily =
      this.bodyAt(c).comptime === undefined || this.runtimeConsts.has(c);
    const written = this.bodyAt(c).name;
    const named = quoted(written.slice((written.indexOf(" ") + 1) as i64));
    const name =
      lazily || this.startUpConsts.has(c)
        ? `@"fsh.lazy.${named}"`
        : `@"fsh.const.${named}"`;
    this.constantGlobals.set(c, name);
    const part = this.inst(c).returns;
    const data =
      lazily || this.startUpConsts.has(c) ? undefined : this.constantData(c);
    if (data !== undefined) this.dataConsts.add(c);
    const gAlign = this.alignOf(part);
    const gLinkage = this.hotPatch ? "" : "internal ";
    this.globals.push(
      `${name} = ${gLinkage}global ${this.llvm(part)} ${data ?? "zeroinitializer"}${gAlign !== undefined ? `, align ${gAlign}` : ""}`,
    );
    const inTurn = data === undefined && this.dropRuns(part);
    if (inTurn) {
      this.globals.push(
        `${madeNode(name)} = ${gLinkage}global { ptr, ptr } { ptr null, ptr ${madeDrop(name)} }`,
      );
      if (this.streamConfig !== undefined)
        this.intrinsics.add(`declare void ${madeDrop(name)}()`);
    }
    // One filled before main is ready from the start, and has a state only to tell once it is gone.
    if (lazily || this.startUpConsts.has(c))
      this.globals.push(`${lazyState(name)} = ${gLinkage}global i32 0`);
    else if (inTurn) {
      this.filledConsts.add(c);
      this.globals.push(`${lazyState(name)} = ${gLinkage}global i32 2`);
    }
    return name;
  }

  // A `@threadLocal let` global, emitted once as `thread_local global` with its static initializer.
  threadLocalGlobal(this: Mut<this>, name: string): string {
    const existing = this.threadLocalGlobals.get(name);
    if (existing !== undefined) return existing;
    const info = this.tables.threadLocals.get(name)!;
    const symbol = info.exported
      ? `@"${quoted(name)}"`
      : `@"fsh.tls.${quoted(name)}"`;
    this.threadLocalGlobals.set(name, symbol);
    const inst = info.instance!;
    const type = info.type!;
    let data: string | undefined;
    try {
      let host = new ComptimeHost(this.tables);
      const value = comptimeBody(host, inst);
      data = this.constants().data(value, type);
    } catch (_e) {
      data = undefined;
    }
    const linkage = info.exported || this.hotPatch ? "" : "internal ";
    const tAlign = this.alignOf(type);
    this.globals.push(
      `${symbol} = ${linkage}thread_local global ${this.llvm(type)} ${data ?? "zeroinitializer"}${tAlign !== undefined ? `, align ${tAlign}` : ""}`,
    );
    return symbol;
  }

  // Whether a const comptime stopped is made on its first read instead, as a `lazy` const is: only
  // when what stopped it is something only the run can do, or comptime doesn't do yet, and its body
  // raises no error, which the read would have nowhere to send. A panic or a throw would fail every
  // run, so it fails the build, as does one written `comptime`, which asks for its value now.
  private madeAtRunTime(c: InstanceId, e: Ref<CompileError>): boolean {
    if (
      this.bodyAt(c).comptime !== "const" ||
      this.inst(c).raisedAt !== undefined
    )
      return false;
    const given = this.statementsAt(c).at(0);
    if (
      given !== undefined &&
      given.kind === "return" &&
      given.value !== undefined &&
      given.value.kind === "comptime"
    )
      return false;
    return (
      RUN_TIME.has(e.key) ||
      e.key.startsWith("comptime.refused") ||
      e.key.startsWith("comptime.unsupported")
    );
  }

  // Whether a const's initializer only reads and computes: literals, names and other consts,
  // fields and elements read through no getter, operators, std's reads of the process, and arrays,
  // objects and templates of those. Anything else, another call included, may have an effect.
  pureInitializer(c: InstanceId): boolean {
    const body = this.statementsAt(c);
    const given = body.at(0);
    if (
      body.length !== 1 ||
      given === undefined ||
      given.kind !== "return" ||
      given.value === undefined
    )
      return false;
    const hir = this.hirFor(c);
    let pure = true;
    walkWhile({ of: "expr", node: given.value }, (n) => {
      if (!pure || n.of === "typeNode") return false;
      if (n.of !== "expr") pure = false;
      else if (n.node.kind === "call")
        pure = this.readsProcess(hir.callOf(n.node.id));
      else if (hir.callOf(n.node.id) !== undefined)
        pure =
          n.node.kind === "ident" &&
          (this.bodyAt(hir.callOf(n.node.id)!).comptime === "const" ||
            this.readsProcess(hir.callOf(n.node.id)));
      else if (
        !PURE_KINDS.has(n.node.kind) ||
        (n.node.kind === "unary" &&
          (n.node.op === "await" || n.node.op === "delete"))
      )
        pure = false;
      return pure;
    });
    return pure;
  }

  private readsProcess(callee: InstanceId | undefined): boolean {
    if (callee === undefined) return false;
    const body = this.bodyAt(callee);
    const module = stdModuleAt(this.tables.files, body.start);
    return (
      (module === "std:process" || module === "std:Bun") &&
      PURE_READS.has(body.name.replace(/-fsh\d+$/, ""))
    );
  }

  // A const's value as data the global starts with, when all of it can be; computing it again
  // gives the value comptime kept, and a failure is reported where the filler computes it.
  private constantData(this: Mut<this>, c: InstanceId): string | undefined {
    try {
      let host = new ComptimeHost(this.tables);
      const value = comptimeBody(host, c);
      const returns = this.inst(c).returns;
      return this.constants().data(value, returns);
    } catch (_e) {
      return undefined;
    }
  }

  cParams(this: Mut<this>, i: InstanceId): string {
    return this.stdCalls().cParams(i);
  }

  answer(
    this: Mut<this>,
    v: string | undefined,
    yields: Type,
    returns?: Type,
    returned?: string,
  ): string {
    return this.statements().answer(v, yields, returns, returned);
  }

  leaving(this: Mut<this>, generator: GeneratorType, slot: string): void {
    this.statements().leaving(generator, slot);
  }

  // A lazy const read: the first read makes its value, once however many threads read it at once;
  // every read gives where the value lives.
  lazyRead(this: Mut<this>, c: InstanceId, at: Ref<Span>): string {
    return this.lazyReadAs(c, at, c);
  }

  // `lazyRead`, with `named` the const the program wrote there, a part of `c` or `c` itself.
  private lazyReadAs(
    this: Mut<this>,
    c: InstanceId,
    at: Ref<Span>,
    named: InstanceId,
  ): string {
    const part = this.partOf(c);
    if (part !== undefined) return this.partRead(part.whole, part.name, c, at);
    const global = this.constantGlobal(c);
    const state = lazyState(global);
    const [now, ready] = [this.temp(), this.temp()];
    this.emit(`${now} = load atomic i32, ptr ${state} acquire, align 4`);
    this.emit(`${ready} = icmp eq i32 ${now}, 2`);
    const [slow, make, done] = [this.label(), this.label(), this.label()];
    this.emit(`br i1 ${ready}, label %${done}, label %${slow}`);
    this.startBlock(slow);
    const [begun, never, mine] = [this.temp(), this.temp(), this.temp()];
    this.emit(`${begun} = call i32 @fsh_rt_once_begin(ptr ${state})`);
    this.emit(`${never} = icmp eq i32 ${begun}, 2`);
    this.lowering().panicIf(
      never,
      `'${this.constName(named)}' is read while its value is being made, after making it panicked, or after the program's end drops it`,
      at,
    );
    this.emit(`${mine} = icmp eq i32 ${begun}, 1`);
    this.emit(`br i1 ${mine}, label %${make}, label %${done}`);
    this.startBlock(make);
    const gives = this.inst(c).returns;
    // A large value comes back through a slot, as the function's body gives it.
    const pointed = this.byPointers(c, [], 0);
    const v = this.temp();
    if (pointed === undefined) {
      const [shape, entry] = [this.resultType(c), this.symbol(c)];
      this.transfers().unwinding(`call ${shape} ${entry}()`, v);
    } else {
      this.transfers().unwinding(pointed.call);
      this.emit(`${v} = load ${this.llvm(gives)}, ptr ${pointed.sret!}`);
    }
    this.emit(`store ${this.llvm(gives)} ${v}, ptr ${global}`);
    this.madeNow(c, global);
    this.emit(`call void @fsh_rt_once_end(ptr ${state})`);
    this.emit(`br label %${done}`);
    this.startBlock(done);
    return global;
  }

  // The const holding every part a top-level pattern takes and the field of it, when `c` is the
  // const naming one of them.
  private partOf(
    c: InstanceId,
  ): { whole: InstanceId; name: string } | undefined {
    return partTaken(this.tables.arenas, c);
  }

  // Where a part of what a top-level pattern took apart lives: in the const holding them all, which
  // owns it, so the part is never copied and is dropped once.
  private partRead(
    this: Mut<this>,
    whole: InstanceId,
    name: string,
    part: InstanceId,
    read: Ref<Span>,
  ): string {
    const at = this.startUpConsts.has(whole)
      ? this.startUpReadAs(whole, read, part)
      : this.lazyReadAs(whole, read, part);
    const holder = this.inst(whole).returns as ObjectType;
    const path = this.tables.typing
      .fieldPath(holder, name)
      .map((i) => `i32 ${i}`)
      .join(", ");
    const field = this.temp();
    this.emit(
      `${field} = getelementptr ${this.llvm(holder)}, ptr ${at}, i32 0, ${path}`,
    );
    return field;
  }

  private constName(c: InstanceId): string {
    return this.bodyAt(c).name.replace(/^\w+ |-fsh\d+/g, "");
  }

  madeNow(this: Mut<this>, c: InstanceId, global: string): void {
    const gives = this.inst(c).returns;
    if (this.dropRuns(gives))
      this.emit(`call void @fsh_rt_made(ptr ${madeNode(global)})`);
  }

  // The function dropping a const whose drop runs code, in its turn as the program ends. One whose
  // disposers have all run where it is stays there to be read, and is freed after the last of them,
  // unless a pointer or a handle in it may lead to what its disposer let go of outside Fish. The
  // runtime calls it again when a disposer may have added to an emptied one.
  private dropInTurn(this: Mut<this>, c: InstanceId, name: string): string[] {
    const saved = this.setAside();
    let whole: InPlace = { type: this.inst(c).returns, name, marked: [] };
    const [now, ready] = [this.temp(), this.temp()];
    const [here, gone] = [this.label(), this.label()];
    this.emit(
      `${now} = load atomic i32, ptr ${lazyState(name)} acquire, align 4`,
    );
    this.emit(`${ready} = icmp eq i32 ${now}, 2`);
    this.emit(`br i1 ${ready}, label %${here}, label %${gone}`);
    this.startBlock(gone);
    this.emit("ret void");
    this.startBlock(here);
    if (
      !this.statements().disposedInPlace(whole.type, name, whole, [], "") ||
      this.holdsOutside(whole.type)
    )
      this.statements().dropRest(whole);
    return this.helperLines(madeDrop(name), saved, ` ${this.unwinds}`);
  }

  // Whether what stays of a const once its disposers have run may hold such a pointer or handle.
  // What an array, a Map or a union with `null` held in a Lock or a
  // `shared` went with it.
  private holdsOutside(this: Mut<this>, t: Type): boolean {
    let seen = new TypeSet<Type>();
    let seenHeld = new TypeSet<Type>();
    let left: { part: Type; held: boolean }[] = [{ part: t, held: false }];
    while (left.length > 0) {
      const { part: u, held } = left.pop()!;
      if (typeof u === "string" || seen.has(u) || (held && seenHeld.has(u)))
        continue;
      if (held) seenHeld.add(u);
      else seen.add(u);
      const r = this.tables.typing.rec(u);
      if (r.kind === "pointer") return true;
      if (r.kind === "class") {
        const own = this.tables.disposers.get(u as ClassType);
        if (own !== undefined && callsOutside(this.tables, own)) return true;
      }
      if (r.kind === "block") left.push({ part: r.of, held: false });
      else if (r.kind === "interior" || r.kind === "shared")
        left.push({ part: r.of, held: true });
      else if (r.kind === "class" || r.kind === "object")
        for (const [part] of this.parts(u)) left.push({ part, held });
      else if (
        !held ||
        (r.kind !== "array" &&
          r.kind !== "map" &&
          !(r.kind === "union" && r.members.includes("null"))) ||
        !this.dropRuns(u)
      )
        for (const part of this.tables.typing.partsOf(u))
          left.push({ part, held: false });
    }
    return false;
  }

  // Drops a const made on its first read or at start-up, which owns its value only once it was made,
  // when dropping it runs no more of the program's code.
  private dropMade(this: Mut<this>, c: InstanceId, name: string): void {
    const gives = this.inst(c).returns;
    if (!this.needsDrop(gives)) return;
    const [now, ready] = [this.temp(), this.temp()];
    const [drop, on] = [this.label(), this.label()];
    this.emit(
      `${now} = load atomic i32, ptr ${lazyState(name)} acquire, align 4`,
    );
    this.emit(`${ready} = icmp eq i32 ${now}, 2`);
    this.emit(`br i1 ${ready}, label %${drop}, label %${on}`);
    this.startBlock(drop);
    this.statements().dropRest({ type: gives, name, marked: [] });
    this.emit(`br label %${on}`);
    this.startBlock(on);
  }

  // Whether dropping a value of the type may run the program's own code: a disposer, or a `finally`
  // a generator or a future stopped inside.
  dropRuns(this: Mut<this>, t: Type): boolean {
    let seen = new TypeSet<Type>();
    let left: Type[] = [t];
    while (left.length > 0) {
      for (const u of this.tables.typing.partsOf(left.pop()!)) {
        if (typeof u === "string" || seen.has(u)) continue;
        seen.add(u);
        const r = this.tables.typing.recRef(u);
        if (r.kind === "class" && this.tables.disposers.has(u as ClassType))
          return true;
        if (
          (r.kind === "generator" || r.kind === "future") &&
          r.finalizes === true
        )
          return true;
        if (r.kind === "handle") left.push(r.gives);
        if (r.kind === "shared" || r.kind === "block") left.push(r.of);
        if (this.kindOf(u) !== "dyn") continue;
        const held = this.storedAs(u as DynType);
        if (held === undefined) return true;
        left.push(...held);
      }
    }
    return false;
  }

  // The Dyns whose drop may run the program's own code, by what is stored in them; what an
  // `unknown` holds, which lays it out; and whether prints indent.
  private readByAny(this: Mut<this>): string {
    let running: string[] = [];
    for (const t of [...this.held().keys()])
      if (this.dropRuns(t)) running.push(this.tables.typing.keyId(t));
    return `${running.toSorted().join(" ")} ${this.tables.typing.unknownHolds()} ${this.tables.grouped}`;
  }

  // The types of the values the program stores as this Dyn, or undefined when none is known.
  private storedAs(this: Mut<this>, t: DynType): Type[] | undefined {
    return this.held().get(t)?.slice();
  }

  // Each Dyn the program stores values in, with their types.
  private held(this: Mut<this>): Ref<TypeMap<Type, Type[]>> {
    if (this.inDyns === undefined) {
      const lowered = this.tables.typing.loweredTypes();
      const byKey = this.tables.typing.typesByKey();
      let stored = new TypeMap<Type, Type[]>();
      for (const table of this.tables.dynMembers.keys()) {
        const [heldKey, dynKey] = table.split(" ");
        const dyn = byKey.get(dynKey!);
        if (dyn === undefined) continue;
        const to = lowered.get(dyn) ?? dyn;
        const held = byKey.get(heldKey!) ?? "never";
        let all = stored.get(to) ?? [];
        all.push(lowered.get(held) ?? held);
        stored.set(to, all);
      }
      this.inDyns = stored;
    }
    return this.inDyns!;
  }

  // The globals are filled before main; the runtime drops them at exit, before its leak check.
  /** @throws {CompileError} */
  fillConstants(this: Mut<this>): string[] {
    if (this.constantGlobals.size === 0) {
      const initDefs = this.initLines();
      if (this.library && initDefs.length > 0)
        return [
          ...initDefs,
          '@llvm.global_ctors = appending global [1 x { i32, ptr, ptr }] [{ i32, ptr, ptr } { i32 65535, ptr @"fsh.init", ptr null }]',
        ];
      return initDefs;
    }
    // Each constant's value, computed while compiling, before the filler that stores it.
    // In the order of their globals' names, whichever function asked for each first.
    const sorted = [...this.constantGlobals].toSorted((a, b) =>
      a[1] < b[1] ? -1 : a[1] > b[1] ? 1 : 0,
    );
    const globals = sorted.filter(
      ([c]) =>
        this.bodyAt(c).comptime !== undefined &&
        !this.runtimeConsts.has(c) &&
        !this.dataConsts.has(c) &&
        !this.startUpConsts.has(c),
    );
    const lazies = sorted.filter(
      ([c]) =>
        this.bodyAt(c).comptime === undefined ||
        this.runtimeConsts.has(c) ||
        this.startUpConsts.has(c) ||
        this.filledConsts.has(c),
    );
    let computed: Value[] = [];
    for (const [c, _name] of globals) {
      let host = new ComptimeHost(this.tables);
      computed.push(comptimeBody(host, c));
    }
    // The helpers are written out in turn, as each closes the function before it.
    // Those whose drop runs code go first, as that code may read any: the runtime drops them, the
    // last made first.
    let inTurn: string[] = [];
    for (const [c, name] of lazies) {
      const gives = this.inst(c).returns;
      if (this.dropRuns(gives)) inTurn.push(...this.dropInTurn(c, name));
    }
    let saved = this.setAside();
    const plain = globals.filter(([c]) => !this.filledConsts.has(c));
    for (const [c, name] of plain) {
      const v = this.temp();
      const gives = this.inst(c).returns;
      this.emit(`${v} = load ${this.llvm(gives)}, ptr ${name}`);
      this.statements().dispose(v, gives);
    }
    for (const [c, name] of lazies) this.dropMade(c, name);
    const owns = this.body.length > plain.length;
    const dropper = this.helperLines('@"fsh.constants.drop"', saved, "");
    // A global starts zeroed, so a zero needs no store; when nothing is stored and nothing owned,
    // there is no constructor, which keeps the runtime out of a program such as a bare-metal one.
    saved = this.setAside();
    for (let at: usize = 0; at < globals.length; at++) {
      const [c, name] = globals[at]!;
      const gives = this.inst(c).returns;
      const value = this.constants().bake(computed[at]!, gives);
      if (value !== "0" && value !== "zeroinitializer")
        this.emit(`store ${this.llvm(gives)} ${value}, ptr ${name}`);
      if (this.filledConsts.has(c)) this.madeNow(c, name);
    }
    if (this.body.length === 0 && !owns) {
      this.helperLines('@"fsh.constants"', saved, "");
      const initDefs = this.initLines();
      if (this.library && initDefs.length > 0)
        return [
          ...inTurn,
          ...initDefs,
          '@llvm.global_ctors = appending global [1 x { i32, ptr, ptr }] [{ i32, ptr, ptr } { i32 65535, ptr @"fsh.init", ptr null }]',
        ];
      return [...inTurn, ...initDefs];
    }
    this.emit('call void @fsh_rt_constants(ptr @"fsh.constants.drop")');
    const filler = this.helperLines('@"fsh.constants"', saved, "");
    const initDefs = this.initLines();
    const ctors =
      this.library && initDefs.length > 0
        ? '@llvm.global_ctors = appending global [2 x { i32, ptr, ptr }] [{ i32, ptr, ptr } { i32 65534, ptr @"fsh.constants", ptr null }, { i32, ptr, ptr } { i32 65535, ptr @"fsh.init", ptr null }]'
        : '@llvm.global_ctors = appending global [1 x { i32, ptr, ptr }] [{ i32, ptr, ptr } { i32 65535, ptr @"fsh.constants", ptr null }]';
    return [...inTurn, ...filler, ...dropper, ...initDefs, ctors];
  }

  // Emits `@"fsh.init"` calling every `@init` function in import-graph then source order.
  private initLines(this: Mut<this>): string[] {
    const inits = [...this.tables.inits];
    if (inits.length === 0) return [];
    let lines: string[] = [
      `define internal void @"fsh.init"() ${this.unwinds} {`,
      "entry:",
    ];
    for (const i of inits) {
      const sym = this.symbol(i);
      lines.push(`  call void ${sym}()`);
    }
    lines.push("  ret void");
    lines.push("}");
    lines.push("");
    return lines;
  }

  // The helper emitted since `saved` was set aside, as the lines defining `name`, with the function
  // set aside taken up again.
  helperLines(
    this: Mut<this>,
    name: string,
    saved: Emission,
    unwinds: string,
  ): string[] {
    this.emit("ret void");
    const attrs = this.featureAttrs();
    const lines = [
      `define internal void ${name}()${attrs !== "" ? ` ${attrs.trimEnd()}` : ""}${unwinds} {`,
      "entry:",
      ...this.allocas,
      ...this.body,
      "}",
      "",
    ];
    this.takeUp(saved);
    return lines;
  }

  // Comptime gives what can be built into the program: numbers, booleans, strings, and arrays,
  // Maps, Sets, objects, instances, unions and enums of them; a top-level const may also hold an Atomic or
  // a Lock.
  bakeable(
    this: Mut<this>,
    type: Type,
    at: Ref<Span>,
    constant: boolean,
  ): void {
    // The first part of a type comptime can't make, or undefined. A class may hold itself, as in an
    // array of its own kind, so each type is looked into once.
    function fault(
      cg: Mut<Codegen>,
      t: Type,
      seen: Mut<TypeSet<Type>>,
    ): Type | undefined {
      if (typeof t === "string") return t === "void" ? t : undefined;
      if (seen.has(t)) return undefined;
      seen.add(t);
      const r = cg.tables.typing.rec(t);
      if (r.kind === "literal" || r.kind === "regex") return undefined;
      // A type holding itself isn't built into the program.
      if (cg.tables.typing.tiedBy(t) !== undefined) return t;
      let parts: Type[] = [];
      if (r.kind === "union")
        parts = r.members.map((m) => cg.tables.typing.unboxed(m));
      else if (r.kind === "array" || r.kind === "fixed") parts = [r.element];
      else if (r.kind === "object" || r.kind === "variant")
        parts = r.fields.map((f) => f.type);
      else if (r.kind === "class") {
        if (r.base !== undefined) parts.push(r.base);
        for (const f of r.fields) parts.push(f.type);
      } else if (r.kind === "map") parts = r.set ? [r.key] : [r.key, r.value];
      else if (r.kind === "interior" && constant && r.which !== "Cell")
        parts = [r.of];
      else return t;
      for (const p of parts) {
        const found = fault(cg, p, seen);
        if (found !== undefined) return found;
      }
      return undefined;
    }
    let seen = new TypeSet<Type>();
    const part = fault(this, type, seen);
    if (part === undefined) return;
    const named = this.tables.typing.show(part);
    const e = this.isRef(type)
      ? catalogued("E1102", "codegen.comptimeConst", [], at.start, at.end)
      : part === type
        ? catalogued(
            "E1102",
            "codegen.notComputable",
            [named],
            at.start,
            at.end,
          )
        : catalogued(
            "E1102",
            "codegen.notComputableIn",
            [named, this.tables.typing.show(type)],
            at.start,
            at.end,
          );
    this.deferred(e);
  }

  deferred(this: Mut<this>, e: CompileError): void {
    if (this.fault === undefined) this.fault = e;
  }

  emit(this: Mut<this>, line: string): void {
    if (
      this.debuggingOn &&
      this.site !== undefined &&
      (this.marked === undefined ||
        this.site.start !== this.marked.start ||
        this.site.end !== this.marked.end)
    ) {
      this.body.push(`  ;fsh.at ${this.site.start} ${this.site.end}`);
      this.marked = { start: this.site.start, end: this.site.end };
    }
    if (this.copies && this.framingOn) {
      const type = structStored(line);
      if (type !== undefined) {
        this.intrinsics.add("declare void @fsh_rt_copied(i64)");
        this.emit(
          `call void @fsh_rt_copied(i64 ptrtoint (ptr getelementptr (${type}, ptr null, i64 1) to i64))`,
        );
      }
    }
    const called =
      this.framingOn && this.site !== undefined ? calleeOf(line) : undefined;
    if (
      called !== undefined &&
      !called.startsWith("@llvm.") &&
      !QUIET.has(called)
    ) {
      let start: usize = 0;
      let end: usize = 0;
      if (this.site !== undefined) {
        start = this.site.start;
        end = this.site.end;
      }
      let text: string;
      if (
        this.lastSiteFor === this.current &&
        this.lastSiteStart === start &&
        this.lastSiteEnd === end &&
        this.lastSiteText !== ""
      ) {
        text = this.lastSiteText;
      } else {
        const at = this.where({ start, end });
        text = this.cString(at);
        this.lastSiteFor = this.current;
        this.lastSiteStart = start;
        this.lastSiteEnd = end;
        this.lastSiteText = text;
      }
      this.body.push(`  store ptr ${text}, ptr %fsh.site`);
    }
    this.body.push(`  ${line}`);
  }

  alignOf(t: Type): usize | undefined {
    const [, align] = sizeOf(this.tables.typing, t);
    return align > llvmAlignOf(this.tables.typing, t) ? align : undefined;
  }

  alloca(this: Mut<this>, type: string): string {
    const slot = this.leavingNow ? `${this.temp()}.left` : this.temp();
    this.allocas.push(`  ${slot} = alloca ${type}`);
    return slot;
  }

  allocaAligned(this: Mut<this>, type: string, align: usize): string {
    const slot = this.leavingNow ? `${this.temp()}.left` : this.temp();
    this.allocas.push(
      align > 1
        ? `  ${slot} = alloca ${type}, align ${align}`
        : `  ${slot} = alloca ${type}`,
    );
    return slot;
  }

  allocaOf(this: Mut<this>, t: Type): string {
    const align = this.alignOf(t);
    return align !== undefined
      ? this.allocaAligned(this.llvm(t), align)
      : this.alloca(this.llvm(t));
  }

  temp(this: Mut<this>): string {
    return `%t${this.temps++}`;
  }

  label(this: Mut<this>): string {
    return `L${this.labels++}`;
  }

  // The number type a member of a union of numbers is held as: its own, or an integer literal's
  // and an enum member's `i64`.
  numberBase(this: Mut<this>, t: Type): Numeric | undefined {
    if (isNumeric(t)) return t as Numeric;
    if (
      typeof t !== "string" &&
      this.tables.typing.kindOf(t) === "literal" &&
      this.tables.typing.baseOf(t as LiteralType) === "i64"
    )
      return "i64";
    return undefined;
  }

  // A union as one number type: whichever number it holds, converted. Whoever asks has ruled out
  // its members that aren't numbers.
  numberOf(this: Mut<this>, v: string, union: UnionType, to: Numeric): string {
    const members = this.tables.typing.rec(union).members.slice();
    const tag = this.conversions().unionTag(v, union);
    const done = this.label();
    let arms: string[] = [];
    for (let i: usize = 0; i < members.length; i++) {
      if (!this.tables.typing.castsTo(members[i]!, to)) continue;
      const [here, next, is] = [this.label(), this.label(), this.temp()];
      this.emit(`${is} = icmp eq i32 ${tag}, ${i}`);
      this.emit(`br i1 ${is}, label %${here}, label %${next}`);
      this.startBlock(here);
      const m = members[i]!;
      const base = this.numberBase(m);
      // A literal's value is in its type alone, not in the union.
      const literal = this.tables.typing.recOf(m);
      const value = literal?.kind === "literal" ? literal.value : undefined;
      const held =
        typeof value === "bigint" ? `${value}` : this.convert(v, union, m);
      const n =
        base === undefined
          ? this.numbers().bigTo(held, to)
          : this.numbers().cast(held, base, to);
      arms.push(`[ ${n}, %${this.block} ]`);
      this.emit(`br label %${done}`);
      this.startBlock(next);
    }
    this.emit("unreachable");
    this.startBlock(done);
    const result = this.temp();
    this.emit(`${result} = phi ${this.llvm(to)} ${arms.join(", ")}`);
    return result;
  }

  startBlock(this: Mut<this>, name: string) {
    this.body.push(`${name}:`);
    this.block = name;
  }

  // A pipe's hidden topic is named `%`, which an LLVM name can't start with.
  // A loop's condition and update run again after its body, which may leave first: each C
  // string they make gets its slot in the loop's scope up front, so every way out drops it.
  reserveC(this: Mut<this>, e: Ref<Expr>): void {
    if (this.resuming !== undefined) return;
    walkWhile({ of: "expr", node: e }, (n) => {
      if (n.of !== "expr") return true;
      const call = n.node;
      if (call.kind === "arrow") return false;
      if (
        call.kind === "call" &&
        call.callee.kind === "ident" &&
        call.callee.name === "cString" &&
        !this.called(call) &&
        !this.reserved.has(call)
      ) {
        const held = this.alloca(ARRAY);
        this.allocas.push(`  store ${ARRAY} zeroinitializer, ptr ${held}`);
        const part = { slot: held, type: this.tables.typing.arrayType("u8") };
        this.scopes[this.scopes.length - 1]!.held.push(part);
        this.reserved.set(exprKey(call), held);
      }
      return true;
    });
  }

  // A C string's buffer, owned by the enclosing block as an array of bytes it frees at its end;
  // a scope a match or a pipe opens isn't a block. A loop's condition makes one each time round,
  // so the slot drops what it holds first. C would read only up to a NUL inside, so a string
  // holding one can't cross, as Rust's `CString` refuses it. In an async function or a generator
  // the buffer is a temporary of its statement, settled before the statement pauses, so it never
  // needs a place in the frame.
  forC(this: Mut<this>, s: string, at: Ref<Expr>): string {
    const [made, old, refused] = [this.temp(), this.temp(), this.temp()];
    this.transfers().unwinding(`call ptr @fsh_rt_str_cstring(ptr ${s})`, made);
    this.emit(`${refused} = icmp eq ptr ${made}, null`);
    this.lowering().panicIf(
      refused,
      "a string holding NUL can't cross to C, which would read only up to it",
      { start: at.start, end: at.end },
    );
    if (this.resuming !== undefined) {
      const buffer = this.temp();
      this.emit(
        `${buffer} = insertvalue ${ARRAY} zeroinitializer, ptr ${made}, 0`,
      );
      this.pending.push({
        v: buffer,
        type: this.tables.typing.arrayType("u8"),
      });
      return made;
    }
    let held = this.reserved.get(at);
    if (held === undefined || held === "") {
      held = this.alloca(ARRAY);
      this.allocas.push(`  store ${ARRAY} zeroinitializer, ptr ${held}`);
      const kept = this.scopes.findLastIndex((scope) => !scope.transient);
      this.scopes[kept as usize]!.held.push({
        slot: held,
        type: this.tables.typing.arrayType("u8"),
      });
    }
    this.emit(`${old} = load ${ARRAY}, ptr ${held}`);
    const arrayType2 = this.tables.typing.arrayType("u8");
    this.statements().dispose(old, arrayType2);
    const array = this.temp();
    this.emit(
      `${array} = insertvalue ${ARRAY} zeroinitializer, ptr ${made}, 0`,
    );
    this.emit(`store ${ARRAY} ${array}, ptr ${held}`);
    return made;
  }

  // A map's entry: its state, hash and key bits for the runtime, then its key and value.
  entryType(t: MapType): string {
    return `{ i64, i64, i64, ${this.llvm(this.tables.typing.rec(t).key)}, ${this.tables.typing.rec(t).set ? "{}" : this.llvm(this.tables.typing.rec(t).value)} }`;
  }

  // Which parameters of the method, constructor or static a call takes are written with `?`.
  optionalAt(call: Ref<Expr>): boolean[] {
    const optional = this.tables.jsOptionalOf.get(call);
    return optional === undefined ? [] : [...optional];
  }

  // The site whose calls the function being emitted is making now.
  siteNow(): Span | undefined {
    return this.site === undefined
      ? undefined
      : { start: this.site.start, end: this.site.end };
  }

  // Unique, non-mergeable identity global for a top-level function body.
  // Omits `unnamed_addr` so neither LLVM nor linker ICF can merge two distinct functions.
  fnIdentityGlobal(this: Mut<this>, bodyId: BodyId): string {
    const made = this.fnIdGlobals.get(bodyId);
    if (made !== undefined) return made;
    const body = this.tables.arenas.bodyOf(bodyId);
    const at = writtenAt(this.tables.files, body.start);
    const fi = fileIndexAt(this.tables.files, at);
    const localOffset =
      fi >= 0 &&
      at - this.tables.files[fi as usize]!.base < (FILE_SPAN as usize)
        ? at - this.tables.files[fi as usize]!.base
        : at;
    const key = `fnid:${body.name}@${localOffset}`;
    const owner = `fnid:${body.start}`;
    const n = this.stableId("fnid", key, owner);
    const name = `@fsh.fnid.${n}`;
    this.fnIdGlobals.set(bodyId, name);
    this.globals.push(`${name} = internal constant i8 0, align 2`);
    return name;
  }

  // A stored callable, which crosses into JS as a function.
  isCallback(t: Type): boolean {
    if (typeof t === "string") return false;
    const r = this.tables.typing.rec(t);
    return r.kind === "dyn" && this.tables.typing.callableOf.has(r.of);
  }

  // A stored Promise, which crosses into JS as a promise.
  isPromised(t: Type): boolean {
    if (typeof t === "string") return false;
    const r = this.tables.typing.rec(t);
    return (
      r.kind === "dyn" && this.tables.typing.promiseElement(r.of) !== undefined
    );
  }

  resolved(node: Ref<Expr | Stmt | Param | ObjectProp>): LocalId {
    const local = this.localAt(node);
    assert(local !== undefined, "internal error: unresolved name");
    return local!;
  }

  // What a landing pad here drops: the statement's values `held`, then every scope's variables.
  liveKey(held: Ref<Kept[]>): string {
    let parts: string[] = [];
    for (const h of held)
      parts.push(`${h.slot} ${this.tables.typing.keyId(h.type)} ${h.at}`);
    for (const scope of this.scopes) {
      const behind = scope.behind;
      parts.push(behind === undefined ? "|" : `|${behind}`);
      for (const h of scope.held)
        parts.push(`${h.slot} ${this.tables.typing.keyId(h.type)}`);
    }
    return parts.join(",");
  }

  // Whether a value of the type owns memory it gives back when dropped: a string, or anything
  // holding one by value.
  needsDrop(type: Type | undefined): boolean {
    if (type === undefined) return false;
    if (typeof type === "string") return needsDrop(this.tables.typing, type);
    let known =
      this.dropCache.replace(undefined) ??
      new TypeMap<Exclude<Type, string>, boolean>();
    const was = known.get(type);
    if (was !== undefined) {
      this.dropCache.set(known);
      return was;
    }
    this.dropCache.set(known);
    const found = needsDrop(this.tables.typing, type);
    let after =
      this.dropCache.replace(undefined) ??
      new TypeMap<Exclude<Type, string>, boolean>();
    after.set(type, found);
    this.dropCache.set(after);
    return found;
  }

  // Where an instance with a disposer keeps the marker `new` sets, through any bases, or nothing
  // for a class without one.
  liveAt(c: ClassType): usize[] | undefined {
    return this.tables.typing.disposable(c)
      ? this.tables.typing.fieldPath(c, LIVE)
      : undefined;
  }

  // The parts of an aggregate value, each with its index: an instance's embedded base, then its
  // fields; an object's or a closure's fields.
  parts(type: Exclude<Type, string>): [Type, usize][] {
    return partsOf(this.tables.typing, type);
  }

  // Clang and WebAssembly split an aggregate argument into one per scalar, which for an async
  // function's frame can be thousands: clang takes minutes and gigabytes over them, and wasmtime
  // refuses a function taking more than 1000. A copy's result is split the same way, so a copy of
  // one this large is made in the slot its caller gives. A value that disposers in it may change
  // while it is dropped goes by pointer whatever its size, since a copy would miss the change.
  byPointerGlue(type: Type): boolean {
    if (this.tables.typing.droppedAtHome(type)) return true;
    const size = byteSize(this.tables.typing, type);
    return isWasm(this.tables.session.build?.triple ?? "")
      ? size > BY_POINTER
      : size > DROP_BY_POINTER;
  }

  // The parts of a value with them: an array's elements, an object's fields by name, an
  // instance's fields as declared, a base's first, a union's member, an enum's member tagged by
  // its name as serde writes it.
  // A type parameter's type as written, or the type itself.
  asWritten(t: Type): Type {
    const r = this.recOf(t);
    return r?.kind === "param" && r.concrete !== undefined
      ? this.asWritten(r.concrete)
      : t;
  }

  // The class `written` spells where `lowered` is a class, or `lowered` itself.
  classShape(written: Type, lowered: Exclude<Type, string>): ClassType {
    const shaped = this.writtenShape(written, lowered);
    return (shaped !== undefined ? shaped : lowered) as ClassType;
  }

  // The record of `written` where it has the same shape as `lowered`.
  writtenShape(
    written: Type,
    lowered: Exclude<Type, string>,
  ): Exclude<Type, string> | undefined {
    const r = this.recOf(written);
    return r?.kind === this.tables.typing.kindOf(lowered)
      ? (written as Exclude<Type, string>)
      : undefined;
  }

  // An object's fields as JSON writes them, typed and marked optional as the object was written.
  objectJsonFields(object: ObjectType, as: Ref<Field[]>): JsonField[] {
    let out: JsonField[] = [];
    // Any record with fields may be printed this way, not only an object's.
    const fields = this.recOf<Type>(object)!.fields;
    for (let i: usize = 0; i < fields.length; i++)
      out.push({
        name: fields[i]!.name,
        type: as[i]!.type,
        path: [this.tables.typing.fieldSlot(object, i)],
        omit: as[i]!.optional !== undefined,
      });
    return out;
  }

  jsonFields(c: ClassType, read: boolean, codec: boolean): JsonField[] {
    return jsonFieldsOf(
      this.tables.typing,
      c,
      read,
      codec,
      this.tables.jsonDefaults,
    );
  }

  printedType(a: Ref<Expr>): Type {
    return a.kind === "string"
      ? "string"
      : (this.tree().spelledOf(a.id) ?? this.valueType(a));
  }

  // An object's fields in the order its written type spells them, when that type has as many.
  spelledFields(written: Type, object: ObjectType): Field[] {
    const spelled = this.writtenShape(written, object) as
      ObjectType | undefined;
    // Any record with fields may be printed this way, not only an object's.
    const fields = this.recOf<Type>(object)!.fields;
    // A recursive type's own record is laid out in place, so its fields are read as written.
    const as = this.tables.typing.fieldsAsWritten(spelled ?? object);
    return as.length === fields.length ? as : fields.slice();
  }

  // Whether converting a value moves some of it into a recursive type's block.
  boxes(this: Mut<this>, from: Type, to: Type): boolean {
    return boxes(this.tables.typing, from, to);
  }

  // Whether running an expression might change a place: it assigns, updates or calls.
  writes(e: Ref<Expr>): boolean {
    let found = false;
    walkWhile({ of: "expr", node: e }, (n) => {
      if (found) return false;
      // A call signature in a type, as in `as { (): T }`, counts too.
      if (n.of === "typeMember" && n.node.kind === "call") found = true;
      if (n.of !== "expr") return true;
      const x = n.node;
      if (x.kind === "arrow") return false;
      if (
        x.kind === "assign" ||
        x.kind === "update" ||
        x.kind === "call" ||
        x.kind === "new"
      )
        found = true;
      if (x.kind === "member" && this.called(x)) found = true;
      return true;
    });
    return found;
  }

  // The slot of a parameter taken as a closure's address and code that `e` names.
  pairOf(e: Ref<Expr>): string | undefined {
    if (this.pairs.size === 0 || e.kind !== "ident") return undefined;
    const local = this.localAt(e);
    return local === undefined ? undefined : this.pairs.get(local);
  }

  // `file:line:col` of an expression, in the program or the std library.
  // `file:line:col` of `at`.
  placeOf(at: Ref<Span>): string {
    const start = startOf(this.sources, at.start, at.end);
    const place = sourceOf(this.src, this.file, start, this.sources);
    const newlines = this.newlines.get(place.file);
    if (newlines === undefined) {
      const { line, col } = locate(place.src, place.offset);
      return `${place.file}:${line}:${col}`;
    }
    // How many lines end before the place, found by halving.
    let low: usize = 0;
    let high: usize = newlines.length;
    while (low < high) {
      const mid = low + ((high - low) >> 1);
      if (newlines[mid]! < place.offset) low = mid + 1;
      else high = mid;
    }
    const lineStart = low === 0 ? 0 : newlines[low - 1]! + 1;
    return `${place.file}:${low + 1}:${place.offset - lineStart + 1}`;
  }

  // Records `(at, shown)` in `wheres` for the current instance in O(1) amortized time.
  private notePlace(this: Mut<this>, at: usize, shown: string): void {
    if (this.notedFor !== this.current) {
      this.notedFor = this.current;
      this.notedSet.clear();
      const existing = this.wheres.get(this.current);
      if (existing !== undefined) {
        for (const p of existing) this.notedSet.add(`${p.at}\0${p.shown}`);
      }
    }
    const key = `${at}\0${shown}`;
    if (this.notedSet.has(key)) return;
    this.notedSet.add(key);
    this.wheres.getOrInsert(this.current, []).push({ at, shown });
  }

  // Where `at` is in its file, recorded under the instance being emitted, whose define reads it.
  where(this: Mut<this>, at: Ref<Span>): string {
    const shown = this.placeOf(at);
    this.notePlace(at.start, shown);
    return shown;
  }

  // A tuple's fixed elements in order, with where each is in its fields, and its rest array's.
  tupleOrder(
    t: ObjectType,
  ): [{ f: Field; i: usize }[], { f: Field; i: usize } | undefined] {
    let fixed: { f: Field; i: usize }[] = [];
    let rest: { f: Field; i: usize } | undefined = undefined;
    const fields = this.tables.typing.rec(t).fields;
    for (let i: usize = 0; i < fields.length; i++) {
      const f = copyField(fields[i]!);
      if (f.name === "...") {
        if (rest === undefined) rest = { f, i };
      } else if (!f.name.startsWith("-")) fixed.push({ f, i });
    }
    fixed.sort((a, b) => parseInt(a.f.name)! - parseInt(b.f.name)!);
    return [fixed, rest];
  }

  // The elements after a tuple's rest, in order, with where each is in its fields.
  tupleTailOrder(t: ObjectType): { f: Field; i: usize }[] {
    let tail: { f: Field; i: usize }[] = [];
    const fields = this.tables.typing.rec(t).fields;
    for (let i: usize = 0; i < fields.length; i++)
      if (fields[i]!.name.startsWith("-"))
        tail.push({ f: copyField(fields[i]!), i });
    tail.sort((a, b) => parseInt(a.f.name)! - parseInt(b.f.name)!);
    return tail;
  }

  // Whether an expression is an Option a link of an optional chain reads through.
  unwraps(object: Ref<Expr>): boolean {
    const option = this.typeAt(object);
    return (
      option !== undefined &&
      this.tables.typing.isOption(option) &&
      this.coerced(object)
    );
  }

  throwing(returns: Type, throws: Type): string {
    return `{ i1, ${returns === "void" ? "{}" : this.llvm(returns)}, ${this.llvm(throws)} }`;
  }

  // What polling a future gives: a tag, pending (0), ready (1) or failed (2), then the value it
  // gives and the error it throws, each `{}` when there is none.
  pollType(f: FutureType | HandleType): string {
    const gives = this.tables.typing.rec(f).gives;
    const throws = this.tables.typing.rec(f).throws;
    return `{ i8, ${gives === "void" ? "{}" : this.llvm(gives)}, ${throws !== undefined ? this.llvm(throws) : "{}"} }`;
  }

  // wasi-libc's start calls a `main` taking arguments as `__main_argc_argv`, the name clang's C
  // front end gives it; a newer LLVM no longer renames an IR `@main`, so the module names it so.
  mainHead(): string {
    const symbol = isWasm(this.tables.session.build?.triple ?? "")
      ? "__main_argc_argv"
      : "main";
    return `define i32 @${symbol}(i32 %argc, ptr %argv) ${this.unwinds} {`;
  }

  entry(this: Mut<this>): string[] {
    if (this.inst(this.main).future !== undefined) {
      const part = this.inst(this.main).future!;
      return this.driver(part);
    }
    // The runtime keeps the program's arguments for `process.argv`.
    // A `main` giving an i32 gives the process's exit code; otherwise it is `process.exitCode`'s.
    // Either way the exit listeners run first and may change it.
    const coded = this.inst(this.main).returns === "i32";
    if (this.inst(this.main).throws === undefined) {
      const call = coded
        ? [
            '  %given = call i32 @"fsh.main"()',
            "  %code = call i32 @fsh_rt_exiting(i32 1, i32 %given)",
            "  ret i32 %code",
          ]
        : [
            '  call void @"fsh.main"()',
            "  %code = call i32 @fsh_rt_exiting(i32 0, i32 0)",
            "  ret i32 %code",
          ];
      const hpCall: string[] = this.hotPatch
        ? ['  call void @"fsh.hotpatch.register"()']
        : [];
      const reachCall: string[] = this.fnReach
        ? ['  call void @"fsh.fnreach.register"()']
        : [];
      const initCall: string[] =
        this.tables.inits.length > 0 ? ['  call void @"fsh.init"()'] : [];
      return [
        this.mainHead(),
        "  call void @fsh_rt_args(i32 %argc, ptr %argv)",
        ...hpCall,
        ...reachCall,
        ...initCall,
        ...call,
        "}",
      ];
    }
    this.enter(this.main);
    [this.allocas, this.body, this.temps, this.labels, this.block] = [
      [],
      [],
      0,
      0,
      "entry",
    ];
    const type = this.futures().resultType(this.main);
    const [result, failed, bad, ok, error] = [
      this.temp(),
      this.temp(),
      this.label(),
      this.label(),
      this.temp(),
    ];
    this.emit("call void @fsh_rt_args(i32 %argc, ptr %argv)");
    if (this.hotPatch) this.emit('call void @"fsh.hotpatch.register"()');
    if (this.fnReach) this.emit('call void @"fsh.fnreach.register"()');
    if (this.tables.inits.length > 0) this.emit('call void @"fsh.init"()');
    const main = this.valueSymbol(this.main);
    this.emit(`${result} = call ${type} ${main}()`);
    this.emit(`${failed} = extractvalue ${type} ${result}, 0`);
    this.emit(`br i1 ${failed}, label %${bad}, label %${ok}`);
    this.startBlock(ok);
    if (coded) {
      const code = this.temp();
      this.emit(`${code} = extractvalue ${type} ${result}, 1`);
      this.exitWithCode(code);
    } else this.exitWithCode();
    this.startBlock(bad);
    this.emit(`${error} = extractvalue ${type} ${result}, 2`);
    // Output printed before the error stays ahead of it, as a panic's does.
    this.emit("call i32 @fflush(ptr null)");
    const thrownBy = this.inst(this.main).throws!;
    this.printMainError(error, thrownBy);
    const part2 = this.inst(this.main).throws!;
    this.statements().dispose(error, part2);
    this.emit("ret i32 1");
    return [this.mainHead(), "entry:", ...this.allocas, ...this.body, "}"];
  }

  private isIoError(type: Type): boolean {
    const r = this.recOf(type);
    return (
      r?.kind === "class" && r.name === "IoError" && r.generic === undefined
    );
  }

  // Prints an uncaught error that ended main. An IoError prints its message as one line instead of
  // an inspected object dump.
  private printMainError(this: Mut<this>, error: string, thrownBy: Type): void {
    const t = this.tables.typing.lower(thrownBy);
    if (this.isIoError(t)) {
      const io = t as ClassType;
      const msg = this.temp();
      this.emit(
        `${msg} = extractvalue ${this.llvm(io)} ${error}, ${this.tables.typing.fieldPath(io, "message").join(", ")}`,
      );
      const msgPiece: [string, Type] = [msg, "string"];
      this.printer(2).write(["Error:", msgPiece]);
      return;
    }
    const r = this.recOf(t);
    if (r?.kind === "union") {
      let ioIdx: i64 = -1;
      for (let i: usize = 0; i < r.members.length; i++) {
        const m = this.tables.typing.lower(
          this.tables.typing.unboxed(r.members[i]!),
        );
        if (this.isIoError(m)) {
          ioIdx = i as i64;
          break;
        }
      }
      if (ioIdx >= 0) {
        const tag = this.conversions().unionTag(error, t as UnionType);
        const isIo = this.temp();
        this.emit(`${isIo} = icmp eq i32 ${tag}, ${ioIdx}`);
        const [yes, no, done] = [this.label(), this.label(), this.label()];
        this.emit(`br i1 ${isIo}, label %${yes}, label %${no}`);
        this.startBlock(yes);
        const member = this.tables.typing.unboxed(r.members[ioIdx as usize]!);
        const ioVal = this.convert(error, t, member);
        const io = this.tables.typing.lower(member) as ClassType;
        const msg = this.temp();
        this.emit(
          `${msg} = extractvalue ${this.llvm(io)} ${ioVal}, ${this.tables.typing.fieldPath(io, "message").join(", ")}`,
        );
        const msgPiece: [string, Type] = [msg, "string"];
        this.printer(2).write(["Error:", msgPiece]);
        this.emit(`br label %${done}`);
        this.startBlock(no);
        const piece: [string, Type] = [error, thrownBy];
        this.printer(2).write(["Error:", piece]);
        this.emit(`br label %${done}`);
        this.startBlock(done);
        return;
      }
    }
    const piece: [string, Type] = [error, thrownBy];
    this.printer(2).write(["Error:", piece]);
  }

  // A normal end of `main`: the exit listeners run, then the process ends with the code `main`
  // gave, or else `process.exitCode`'s, 0 when unset, either as a listener left it.
  exitWithCode(this: Mut<this>, given?: string): void {
    const code = this.temp();
    this.emit(
      `${code} = call i32 @fsh_rt_exiting(i32 ${given !== undefined ? 1 : 0}, i32 ${given ?? "0"})`,
    );
    this.emit(`ret i32 ${code}`);
  }

  // An async `main`, run by the runtime as its first task; an error it gives is reported as a
  // throwing `main`'s is.
  driver(this: Mut<this>, future: FutureType): string[] {
    // Nothing holds main's handle, so it is never aborted.
    const [poll, drop, dropOutput] = this.taskGlue(future, false);
    this.enter(this.main);
    [this.allocas, this.body, this.temps, this.labels, this.block] = [
      [],
      [],
      0,
      0,
      "entry",
    ];
    const type = this.pollType(future);
    const [frame, out, outcome, result, failed, ok, bad] = [
      this.temp(),
      this.temp(),
      this.temp(),
      this.temp(),
      this.temp(),
      this.label(),
      this.label(),
    ];
    this.allocas.push(`  ${frame} = alloca ${this.llvm(future)}`);
    this.allocas.push(
      `  store ${this.llvm(future)} zeroinitializer, ptr ${frame}`,
    );
    this.allocas.push(`  ${out} = alloca ${type}`);
    this.emit("call void @fsh_rt_args(i32 %argc, ptr %argv)");
    if (this.hotPatch) this.emit('call void @"fsh.hotpatch.register"()');
    if (this.fnReach) this.emit('call void @"fsh.fnreach.register"()');
    if (this.tables.inits.length > 0) this.emit('call void @"fsh.init"()');
    const mainName = this.taskName(future);
    if (this.tables.typing.rec(future).gives === "i32")
      this.emit(
        `call void @fsh_rt_main_code_at(i64 ptrtoint (ptr getelementptr (${type}, ptr null, i32 0, i32 1) to i64))`,
      );
    this.emit(
      `${outcome} = call i32 @fsh_rt_run(ptr ${poll}, ptr ${drop}, ptr ${dropOutput}, ptr ${frame}, i64 ${this.sizeOf(this.llvm(future))}, i64 ${this.sizeOf(type)}, ptr ${out}, ptr ${mainName}, ptr null)`,
    );
    this.emit(`${failed} = icmp eq i32 ${outcome}, 2`);
    this.emit(`br i1 ${failed}, label %${bad}, label %${ok}`);
    this.startBlock(ok);
    if (this.tables.typing.rec(future).gives === "i32") {
      const [given, code] = [this.temp(), this.temp()];
      this.emit(`${given} = load ${type}, ptr ${out}`);
      this.emit(`${code} = extractvalue ${type} ${given}, 1`);
      this.exitWithCode(code);
    } else this.exitWithCode();
    this.startBlock(bad);
    this.emit(`${result} = load ${type}, ptr ${out}`);
    if (this.tables.typing.rec(future).throws !== undefined) {
      const error = this.temp();
      this.emit(`${error} = extractvalue ${type} ${result}, 2`);
      this.emit("call i32 @fflush(ptr null)");
      const thrownBy = this.tables.typing.rec(future).throws!;
      this.printMainError(error, thrownBy);
      this.statements().dispose(error, this.tables.typing.rec(future).throws!);
      this.emit("ret i32 1");
    } else this.emit("unreachable");
    return [this.mainHead(), "entry:", ...this.allocas, ...this.body, "}"];
  }

  // Captures the current stack frames for an Error built directly in codegen, matching
  // `__stackCapture` in std's prelude. Release builds keep no frames.
  private stackFrames(this: Mut<this>): string {
    if (this.release) return "zeroinitializer";
    this.intrinsics.add("declare i64 @fsh_rt_stack_depth()");
    this.intrinsics.add("declare void @fsh_rt_stack_fill(ptr, i64)");
    const [count, has] = [this.temp(), this.temp()];
    this.emit(`${count} = call i64 @fsh_rt_stack_depth()`);
    this.emit(`${has} = icmp sgt i64 ${count}, 0`);
    const [fill, skip, done] = [this.label(), this.label(), this.label()];
    this.emit(`br i1 ${has}, label %${fill}, label %${skip}`);
    this.startBlock(fill);
    const [len, bytes, data, a0, a1, arr] = [
      this.temp(),
      this.temp(),
      this.temp(),
      this.temp(),
      this.temp(),
      this.temp(),
    ];
    this.emit(`${len} = shl i64 ${count}, 1`);
    this.emit(`${bytes} = shl i64 ${count}, 4`);
    this.emit(`${data} = call ptr @fsh_rt_array_alloc(i64 ${bytes})`);
    this.emit(`call void @fsh_rt_stack_fill(ptr ${data}, i64 ${count})`);
    this.emit(`${a0} = insertvalue ${ARRAY} undef, ptr ${data}, 0`);
    this.emit(`${a1} = insertvalue ${ARRAY} ${a0}, i64 ${len}, 1`);
    this.emit(`${arr} = insertvalue ${ARRAY} ${a1}, i64 ${len}, 2`);
    this.emit(`br label %${done}`);
    this.startBlock(skip);
    this.emit(`br label %${done}`);
    this.startBlock(done);
    const out = this.temp();
    this.emit(
      `${out} = phi ${ARRAY} [ ${arr}, %${fill} ], [ zeroinitializer, %${skip} ]`,
    );
    return out;
  }

  // An Error subclass built directly in codegen: sets name, message, null cause, and stack frames.
  errorStruct(
    this: Mut<this>,
    cls: Type,
    name: string,
    message: string,
  ): string {
    const c = cls as ClassType;
    let made = "zeroinitializer";
    const put = (cg: Mut<Codegen>, field: string, v: string) => {
      const next = cg.temp();
      cg.emit(
        `${next} = insertvalue ${cg.llvm(c)} ${made}, ${cg.llvm(cg.tables.typing.field(c, field)!.type)} ${v}, ${cg.tables.typing.fieldPath(c, field).join(", ")}`,
      );
      made = next;
    };
    const text2 = this.text(name);
    put(this, "name", text2);
    put(this, "message", message);
    const convert2 = this.convert(
      "zeroinitializer",
      "null",
      this.tables.typing.field(c, "cause")!.type,
    );
    put(this, "cause", convert2);
    if (this.tables.typing.field(c, "#frames") !== undefined) {
      const frames = this.stackFrames();
      put(this, "#frames", frames);
    }
    return made;
  }

  // A JsError from the box of what JS threw at `thrown`: named, its message read from the value,
  // which it keeps.
  jsError(this: Mut<this>, thrown: string, error: ClassType): string {
    const [box, message] = [this.temp(), this.temp()];
    this.emit(`${box} = load ptr, ptr ${thrown}`);
    this.emit(`${message} = call ptr @fsh_rt_js_message(ptr ${box})`);
    let made = "zeroinitializer";
    const put = (cg: Mut<Codegen>, name: string, v: string) => {
      const next = cg.temp();
      cg.emit(
        `${next} = insertvalue ${cg.llvm(error)} ${made}, ${cg.llvm(cg.tables.typing.field(error, name)!.type)} ${v}, ${cg.tables.typing.fieldPath(error, name).join(", ")}`,
      );
      made = next;
    };
    const text2 = this.text("JsError");
    put(this, "name", text2);
    put(this, "message", message);
    const convert2 = this.convert(
      "zeroinitializer",
      "null",
      this.tables.typing.field(error, "cause")!.type,
    );
    put(this, "cause", convert2);
    put(this, "value", box);
    return made;
  }

  // An IoError from the parts the runtime gave at `parts`: its message, code, system call and
  // path, the path empty where the runtime gave none.
  ioError(this: Mut<this>, parts: string, io: ClassType): string {
    const part = (cg: Mut<Codegen>, i: usize) => {
      const [at, v] = [cg.temp(), cg.temp()];
      cg.emit(`${at} = getelementptr [4 x ptr], ptr ${parts}, i32 0, i32 ${i}`);
      cg.emit(`${v} = load ptr, ptr ${at}`);
      return v;
    };
    const [message, code, syscall, path] = [
      part(this, 0),
      part(this, 1),
      part(this, 2),
      part(this, 3),
    ];
    // A part the runtime left out is an empty string, or for the path, no path.
    const orEmpty = (cg: Mut<Codegen>, v: string) => {
      const [none, given] = [cg.temp(), cg.temp()];
      cg.emit(`${none} = icmp eq ptr ${v}, null`);
      const line = `${given} = select i1 ${none}, ptr ${cg.text("")}, ptr ${v}`;
      cg.emit(line);
      return given;
    };
    const option = this.tables.typing.field(io, "path")!.type;
    const [none, held] = [this.temp(), this.temp()];
    this.emit(`${none} = icmp eq ptr ${path}, null`);
    const line2 = `${held} = select i1 ${none}, ${this.llvm(option)} ${this.convert("zeroinitializer", "null", option)}, ${this.llvm(option)} ${this.convert(path, "string", option)}`;
    this.emit(line2);
    const msg = orEmpty(this, message);
    let made = this.errorStruct(io, "IoError", msg);
    const names: string[] = ["code", "syscall", "path"];
    const vs: string[] = [orEmpty(this, code), orEmpty(this, syscall), held];
    for (let k: usize = 0; k < names.length; k++) {
      const name = names[k]!;
      const v = vs[k]!;
      const next = this.temp();
      this.emit(
        `${next} = insertvalue ${this.llvm(io)} ${made}, ${this.llvm(this.tables.typing.field(io, name)!.type)} ${v}, ${this.tables.typing.fieldPath(io, name).join(", ")}`,
      );
      made = next;
    }
    return made;
  }

  // A task's name and user spawn site for the task inspector. Std spawns pass null as site so
  // the runtime inherits the enclosing user frame's site.
  taskName(this: Mut<this>, future: FutureType | DynType): string {
    const inst = this.futureOf.get(future as FutureType);
    if (inst === undefined)
      return this.cString(this.tables.typing.show(future));
    const written = this.bodyAt(inst);
    if (written.closure !== undefined && written.closure.self === undefined) {
      const start = written.start;
      const place = this.placeOf({ start, end: written.end });
      this.notePlace(start, place);
    }
    return this.cString(this.frameName(inst));
  }

  taskSite(this: Mut<this>, at: Ref<Span>): string {
    if (at.start >= STD_BASE) return "null";
    const from = sourceOf(this.src, this.file, at.start, this.sources).file;
    if (BUILT_IN.test(from)) return "null";
    const place = this.where(at);
    return this.cString(place);
  }

  // The size of an LLVM type in bytes, as a constant.
  sizeOf(type: string): string {
    return `ptrtoint (ptr getelementptr (${type}, ptr null, i32 1) to i64)`;
  }

  // What the runtime needs to run a future as a task, made once per future type: a poll that
  // writes the result into the task's output and says pending (0), ready (1), failed (2),
  // panicked (3) or aborted (4); a drop of the frame where it stopped; and a drop of the output it
  // gave. `abortable` is whether anything holds a handle to the task.
  taskGlue(
    this: Mut<this>,
    future: FutureType | DynType,
    abortable: boolean,
  ): [string, string, string] {
    const instance = this.futureOf.get(future as FutureType);
    const [polls, cancels] = this.dynamic().polling(future);
    const name = (kind: string) => polls.replace(/^@"fsh\./, `@"task.${kind}.`);
    if (!this.glued.has(future)) {
      this.glued.add(future);
      const shape = this.futures().boxedShape(future);
      const [frame, type] = [this.llvm(future), this.pollType(shape)];
      const output = `getelementptr i8, ptr %frame, i64 ${this.sizeOf(frame)}`;
      const caught: string[] =
        this.panic === "abort"
          ? []
          : [
              "pad:",
              "  %caught = landingpad { ptr, i32 } cleanup",
              "  ret i32 3",
            ];
      // An aborted task leaves what it waits on as a race's loser does, running each `finally` it
      // stopped inside, so a wake it was given goes to the next in line.
      if (abortable && instance !== undefined) this.cancelled.add(instance);
      const call =
        this.panic === "abort"
          ? `  %r = call ${type} ${polls}(ptr %frame, ptr %task)`
          : `  %r = invoke ${type} ${polls}(ptr %frame, ptr %task) to label %polled unwind label %pad`;
      const dropFrame = this.helperBody((cg, v) =>
        cg.statements().droppedAt("%frame", v, future),
      );
      const dropOutput = this.outputDrop(shape);
      const line = `define internal i32 ${name("poll")}(ptr %task, ptr %frame, i32 %aborted) ${this.unwinds} {`;
      const line2 = `define internal void ${name("drop")}(ptr %frame) ${this.unwinds} {`;
      const line3 = `define internal void ${name("output")}(ptr %out) ${this.unwinds} {`;
      this.out.push(line);
      this.out.push("entry:");
      if (abortable) {
        const cancel = `void ${cancels}(ptr %frame, ptr %task)`;
        this.out.push("  %stopping = icmp ne i32 %aborted, 0");
        this.out.push("  br i1 %stopping, label %stop, label %go");
        this.out.push("stop:");
        if (this.panic === "abort") this.out.push(`  call ${cancel}`);
        else {
          this.out.push(`  invoke ${cancel} to label %left unwind label %pad`);
          this.out.push("left:");
        }
        this.out.push("  ret i32 4");
        this.out.push("go:");
      }
      this.out.push(call);
      if (this.panic !== "abort") this.out.push("polled:");
      this.out.push("  %tag = extractvalue " + type + " %r, 0");
      this.out.push("  %done = icmp ne i8 %tag, 0");
      this.out.push("  br i1 %done, label %finished, label %waiting");
      this.out.push("waiting:");
      this.out.push("  ret i32 0");
      this.out.push("finished:");
      this.out.push(`  %out = ${output}`);
      this.out.push(`  store ${type} %r, ptr %out`);
      this.out.push("  %outcome = zext i8 %tag to i32");
      this.out.push("  ret i32 %outcome");
      for (const pushed of caught) this.out.push(pushed);
      this.out.push("}");
      this.out.push("");
      this.out.push(line2);
      this.out.push("entry:");
      for (const pushed of dropFrame) this.out.push(pushed);
      this.out.push("  ret void");
      this.out.push("}");
      this.out.push("");
      this.out.push(line3);
      this.out.push("entry:");
      this.out.push(`  %v = load ${type}, ptr %out`);
      for (const pushed of dropOutput) this.out.push(pushed);
      this.out.push("  ret void");
      this.out.push("}");
      this.out.push("");
    }
    return [name("poll"), name("drop"), name("output")];
  }

  // The instructions dropping `%v` of `type`, as a helper's body.
  helperBody(
    this: Mut<this>,
    drop: (cg: Mut<Codegen>, v: string) => void,
  ): string[] {
    const saved = this.setAsideBody();
    drop(this, "%v");
    const lines = [...this.allocas, ...this.body];
    this.takeUpBody(saved);
    return lines;
  }

  // Drops the value or the error in a finished future's poll result.
  outputDrop(this: Mut<this>, future: FutureType | HandleType): string[] {
    return this.helperBody((cg, v) => cg.futures().dropPolled(v, future));
  }

  // A pointer to the base embedded in an instance of `from`, through as many bases as it
  // takes to reach `to`.
  upcast(this: Mut<this>, ptr: string, from: ClassType, to: ClassType): string {
    // A base is named as written, and the class a method is in as lowered.
    const goal = this.tables.typing.lower(to);
    for (
      let t = from;
      this.tables.typing.lower(t) !== goal;
      t = this.tables.typing.rec(t).base!
    ) {
      const next = this.temp();
      this.emit(
        `${next} = getelementptr ${this.llvm(t)}, ptr ${ptr}, i32 0, i32 0`,
      );
      ptr = next;
    }
    return ptr;
  }

  // Where a method's receiver lives. A temporary, such as a call's or a getter's result,
  // gets a slot. A method that `owns` its object drops it: one in place is left empty, and one
  // in a slot is a copy of its own, as one whose type copies always is.
  receiver(this: Mut<this>, object: Ref<Expr>, owns: boolean): string {
    return this.receiverOf(object, owns, false);
  }

  // `receiver` for a method that may change it when `mutable`.
  receiverOf(
    this: Mut<this>,
    object: Ref<Expr>,
    owns: boolean,
    mutable: boolean,
  ): string {
    if (object.kind === "super") {
      const get2 = this.typeAt(object) as ClassType;
      const base = this.upcast("%this", this.self!, get2);
      if (!owns || !this.tables.typing.isCopy(get2)) return base;
      const whole = this.llvm(get2);
      const read = this.loaded(base, whole);
      return this.ownCopy(read, get2);
    }
    // A reference already points where the receiver lives, or at the block it lives in.
    const get4 = this.typeAt(object)!;
    if (this.isRef(get4)) {
      const evaluate2 = this.evaluate(object);
      const part = this.tables.typing.rec(this.typeAt(object) as RefType).to;
      return this.transfers().blockOf(evaluate2, part);
    }
    // In an optional chain, what the Option holds: in place when its place is stored as one that
    // has it as a member, or as that member alone, as a caller's value may be.
    if (this.unwraps(object)) {
      const held = this.coercionAt(object)!;
      // A reference in it points where the receiver lives.
      const option = this.typeAt(object)!;
      const inside = this.tables.typing.optionRef(option);
      const lent: RefType | undefined =
        inside !== undefined && this.isRef(held) ? (held as RefType) : inside;
      if (lent !== undefined) {
        const raw = this.known.get(object) ?? this.evaluate(object);
        const pointer = this.convert(raw, option, lent);
        const part = this.tables.typing.rec(lent).to;
        const block = this.transfers().blockOf(pointer, part);
        if (!owns || !this.tables.typing.isCopy(part)) return block;
        const whole = this.llvm(part);
        const read = this.loaded(block, whole);
        return this.ownCopy(read, part);
      }
      if (owns && this.tables.typing.isCopy(held)) {
        const read = this.value(object, false);
        return this.ownCopy(read, held);
      }
      const home = this.homes.get(object.id);
      if (home !== undefined && this.evaluation().holdsMember(home[1], held))
        return this.evaluation().narrowedPlace(home[0], home[1], held);
      if (
        home !== undefined &&
        this.tables.typing.lower(home[1]) === this.tables.typing.lower(held)
      )
        return this.transfers().blockOf(home[0], home[1]);
      const found = this.known.get(object);
      if (found !== undefined && !owns && this.tables.typing.splits(held)) {
        const from = this.typeAt(object)!;
        const at = this.alloca(this.llvm(from));
        this.emit(`store ${this.llvm(from)} ${found}, ptr ${at}`);
        return this.conversions().lend(at, from, held);
      }
      if (
        this.evaluation().lendable(object, true) ||
        this.partOfRemade(object)
      ) {
        const stored = this.evaluation().stored(object);
        if (
          this.tables.typing.lower(stored) === this.tables.typing.lower(held)
        ) {
          const at = this.evaluation().address(object, mutable);
          return this.transfers().blockOf(at, stored);
        }
        if (this.evaluation().holdsMember(stored, held)) {
          const at = this.evaluation().address(object, mutable);
          return this.evaluation().narrowedPlace(at, stored, held);
        }
      }
      // A field narrowed to several members is read as a copy laid out as the narrower union, but
      // still holds its value in its declared union's payload, which is where a call changes it.
      if (
        object.kind === "member" &&
        this.tree().narrowedFieldOf(object.id) !== undefined &&
        this.evaluation().lendable(object.object, true)
      ) {
        const field = this.evaluation().stored(object);
        if (this.evaluation().holdsMember(field, held)) {
          const at = this.evaluation().address(object, mutable);
          return this.evaluation().narrowedPlace(at, field, held);
        }
      }
      // A variable narrowed to fewer members still holds its value in its own union's payload.
      const local = object.kind === "ident" ? this.localAt(object) : undefined;
      const whole = local !== undefined ? this.loc(local).type : undefined;
      if (
        local !== undefined &&
        whole !== undefined &&
        this.evaluation().holdsMember(whole, held)
      ) {
        const at = this.statements().slot(local);
        return this.evaluation().narrowedPlace(at, whole, held);
      }
      // A temporary Option moves into a slot, where a method changes it or takes it over and what
      // is left is released from.
      const given = this.known.get(object);
      const made = this.pending.findLastIndex((p) => p.v === given);
      if (made >= 0 && this.evaluation().holdsMember(option, held)) {
        const at = made as usize;
        const slot = this.alloca(this.llvm(option));
        this.allocas.push(
          `  store ${this.llvm(option)} zeroinitializer, ptr ${slot}`,
        );
        this.emit(`store ${this.llvm(option)} ${given!}, ptr ${slot}`);
        this.pending[at]!.slot = slot;
        this.pending[at]!.home = true;
        return this.evaluation().narrowedPlace(slot, option, held);
      }
      this.sharesCopy(object, held);
      const read = this.value(object, false);
      if (owns) return this.ownCopy(read, held);
      if (
        !this.arrays().madeFresh(object) &&
        (this.lasting || this.isLasting(object)) &&
        !this.inDeadBranch(object)
      )
        this.unkept();
      const copy = this.alloca(this.llvm(held));
      this.emit(`store ${this.llvm(held)} ${read}, ptr ${copy}`);
      return copy;
    }
    if (owns && this.tables.typing.isCopy(get4)) {
      const read = this.value(object, false);
      return this.ownCopy(read, get4);
    }
    if (this.evaluation().lendable(object, true)) {
      const address2 = this.evaluation().address(object, mutable);
      const stored2 = this.evaluation().stored(object);
      return this.transfers().blockOf(address2, stored2);
    }
    const get5 = this.typeAt(object)!;
    const at = owns ? undefined : this.placedAs(object, mutable);
    if (at !== undefined) return at;
    if (!owns) {
      const orig = this.receiverInOriginal(object, get5);
      if (orig !== undefined) return orig;
      if (
        !this.arrays().madeFresh(object) &&
        (this.lasting || this.isLasting(object)) &&
        !this.inDeadBranch(object)
      )
        this.unkept();
    }
    this.sharesCopy(object, get5);
    const type = this.llvm(get5);
    const spilled = this.alloca(type);
    // One only ever moved, a Rust handle or an instance with a disposer, is made for the call.
    const moves = owns && this.moveOnly(get5);
    if (moves && !this.arrays().fresh(object))
      assert(
        false,
        "internal error: a Rust handle taken over by a method is read from a place nothing empties",
      );
    const read = this.value(object, false);
    const v =
      owns && !moves ? this.transfers().spill(spilled, get5, read) : read;
    this.emit(`store ${type} ${v}, ptr ${spilled}`);
    // A temporary borrowed for the call lives on in its slot, where a `Mut<this>` method changes
    // it, so it is released from there rather than as it was read. One that moves into the call is
    // too: the call leaves the slot empty, or never runs when an argument throws.
    const made =
      owns && !moves ? -1 : this.pending.findLastIndex((p) => p.v === read);
    if (made >= 0) {
      const at = made as usize;
      this.allocas.push(`  store ${type} zeroinitializer, ptr ${spilled}`);
      this.pending[at]!.slot = spilled;
      this.pending[at]!.home = true;
    }
    return spilled;
  }

  // A receiver copied into a slot for a method that owns it, which the call takes.
  ownCopy(this: Mut<this>, read: string, held: Type): string {
    const slot = this.alloca(this.llvm(held));
    const v = this.transfers().spill(slot, held, read);
    this.emit(`store ${this.llvm(held)} ${v}, ptr ${slot}`);
    return slot;
  }

  // Where a non-owning receiver lives in its original storage when an ancestor field was narrowed
  // to another layout than it is stored with. Returns undefined without emitting IR if it cannot
  // be addressed in place as `want`.
  private receiverInOriginal(
    this: Mut<this>,
    object: Ref<Expr>,
    want: Type,
  ): string | undefined {
    const stored = this.storedTypeOf(object);
    if (stored === undefined) return undefined;
    const target = this.tables.typing.unfold(want);
    const same =
      this.tables.typing.lower(stored) === this.tables.typing.lower(target);
    const sub =
      !same &&
      this.kindOf(stored) === "class" &&
      this.kindOf(target) === "class" &&
      this.tables.typing.isSubclass(stored, target);
    if (!same && !sub) return undefined;
    const [ptr] = this.storedPlace(object);
    return sub
      ? this.upcast(ptr, stored as ClassType, target as ClassType)
      : ptr;
  }

  // Pure check of the unfolded type stored in original storage for `given`, or undefined.
  private storedTypeOf(this: Mut<this>, given: Ref<Expr>): Type | undefined {
    const e = this.places().seenThrough(given);
    if (this.known.has(e) || !this.typed(e)) return undefined;
    if (this.evaluation().lendable(e, true)) {
      const stored = this.evaluation().stored(e);
      return this.tables.typing.unfold(this.referent(stored));
    }
    if (
      e.kind !== "member" ||
      this.called(e) ||
      this.arrays().madeFresh(e) ||
      this.unwraps(e.object) ||
      !this.typed(e.object)
    )
      return undefined;
    const objType = this.storedTypeOf(e.object);
    if (objType === undefined) return undefined;
    return this.storedFieldType(objType, e);
  }

  private storedFieldType(
    this: Mut<this>,
    objType: Type,
    e: Ref<Extract<Expr, { kind: "member" }>>,
  ): Type | undefined {
    const kind = this.kindOf(objType);
    if (kind === "object" || kind === "class") {
      const field = this.tables.typing.field(
        objType as ObjectType | ClassType,
        e.name,
      );
      return field === undefined
        ? undefined
        : this.tables.typing.unfold(this.referent(field.type));
    }
    if (kind !== "union") return undefined;
    const read = this.tables.typing.unfold(
      this.referent(this.valueType(e.object)),
    );
    const matching = membersOf(this.tables.typing, objType).filter((m) =>
      this.memberFitsRead(m, read),
    );
    if (matching.length === 0) return undefined;
    if (matching.length === 1)
      return this.storedFieldType(this.tables.typing.unfold(matching[0]!), e);
    const sub = this.tables.typing.unionType(matching);
    const kept = this.evaluation().sharedPlace(sub, e.name);
    return kept === undefined
      ? undefined
      : this.tables.typing.unfold(this.referent(kept));
  }

  // Emits the address and unfolded stored type of `given` after `storedTypeOf` succeeded.
  private storedPlace(this: Mut<this>, given: Ref<Expr>): [string, Type] {
    const e = this.places().seenThrough(given);
    if (this.evaluation().lendable(e, true)) {
      const stored = this.evaluation().stored(e);
      const at = this.evaluation().address(e);
      if (this.isRef(stored)) {
        const ptr = this.temp();
        this.emit(`${ptr} = load ptr, ptr ${at}`);
        const part = this.referent(stored);
        return [
          this.transfers().blockOf(ptr, part),
          this.tables.typing.unfold(part),
        ];
      }
      return [
        this.transfers().blockOf(at, stored),
        this.tables.typing.unfold(stored),
      ];
    }
    if (e.kind === "member") {
      const [objPtr, objType] = this.storedPlace(e.object);
      return this.storedFieldPlace(objPtr, objType, e);
    }
    assert(false, "internal error: storedPlace expected a member expression");
    return ["null", "void"];
  }

  private isLasting(this: Ref<this>, object: Ref<Expr>): boolean {
    return this.tree().isLasting(object.id);
  }

  private inDeadBranch(this: Mut<this>, given: Ref<Expr>): boolean {
    const e = this.places().seenThrough(given);
    if (this.places().neverHeld(e)) return true;
    if (e.kind !== "member" || this.called(e)) return false;
    return this.inDeadBranch(e.object);
  }

  private memberFitsRead(this: Mut<this>, m: Type, read: Type): boolean {
    if (this.tables.typing.fits(this.tables.typing.unboxed(m), read))
      return true;
    const inner = this.tables.typing.unfold(m);
    return (
      this.kindOf(inner) === "union" &&
      membersOf(this.tables.typing, inner).some((n) =>
        this.tables.typing.fits(this.tables.typing.unboxed(n), read),
      )
    );
  }

  private storedFieldPlace(
    this: Mut<this>,
    objPtr: string,
    objType: Type,
    e: Ref<Extract<Expr, { kind: "member" }>>,
  ): [string, Type] {
    const kind = this.kindOf(objType);
    if (kind === "object" || kind === "class") {
      const field = this.tables.typing.field(
        objType as ObjectType | ClassType,
        e.name,
      )!;
      const isCUnion =
        kind === "class" &&
        this.tables.typing.rec(objType as ClassType).cUnion === true;
      let ptr = objPtr;
      if (!isCUnion) {
        ptr = this.temp();
        const path = this.tables.typing
          .fieldPath(objType as ObjectType | ClassType, e.name)
          .map((i) => `i32 ${i}`)
          .join(", ");
        this.emit(
          `${ptr} = getelementptr ${this.llvm(objType)}, ptr ${objPtr}, i32 0, ${path}`,
        );
      }
      if (this.isRef(field.type)) {
        const loaded = this.temp();
        this.emit(`${loaded} = load ptr, ptr ${ptr}`);
        const part = this.referent(field.type);
        return [
          this.transfers().blockOf(loaded, part),
          this.tables.typing.unfold(part),
        ];
      }
      return [
        this.transfers().blockOf(ptr, field.type),
        this.tables.typing.unfold(field.type),
      ];
    }
    const read = this.tables.typing.unfold(
      this.referent(this.valueType(e.object)),
    );
    const matching = membersOf(this.tables.typing, objType).filter((m) =>
      this.memberFitsRead(m, read),
    );
    if (matching.length === 1) {
      const m = matching[0]!;
      const narrowed = this.evaluation().narrowedPlace(objPtr, objType, m);
      const mPtr = this.transfers().blockOf(narrowed, m);
      return this.storedFieldPlace(mPtr, this.tables.typing.unfold(m), e);
    }
    const sub = this.tables.typing.unionType(matching);
    const kept = this.evaluation().sharedPlace(sub, e.name)!;
    const ptr = this.statements().sharedAddress(objPtr, objType, sub, e.name);
    if (this.isRef(kept)) {
      const loaded = this.temp();
      this.emit(`${loaded} = load ptr, ptr ${ptr}`);
      const part = this.referent(kept);
      return [
        this.transfers().blockOf(loaded, part),
        this.tables.typing.unfold(part),
      ];
    }
    return [
      this.transfers().blockOf(ptr, kept),
      this.tables.typing.unfold(kept),
    ];
  }

  // A closure made for its call, as in `(() => f(xs))()`, moves into the slot the call runs on.
  // Its body may move a capture out of that slot, so what it leaves is dropped from the slot
  // once the call returns, not from the value as it was made.
  calledClosure(this: Mut<this>, callee: Ref<Expr>): string {
    const type = this.valueType(callee);
    const slot = this.alloca(this.llvm(type));
    const copy = this.value(callee, true);
    this.emit(`store ${this.llvm(type)} ${copy}, ptr ${slot}`);
    this.pending.push({ v: copy, type });
    this.spills.push({ slot, type, v: copy });
    return slot;
  }

  // An expression's value, copied down to the declared type it meets when that is narrower.
  // A value the expression made is released when the statement ends, unless `consume` takes it.
  value(this: Mut<this>, e: Ref<Expr>, consume: boolean): string {
    this.began(e);
    const field =
      this.resuming !== undefined
        ? this.cur().frame!.lent.get(e.id)
        : undefined;
    const lasted = this.lasting;
    if (this.tree().isLasting(e.id)) this.lasting = true;
    if (field === undefined) {
      const v = this.converted(e, consume);
      this.lasting = lasted;
      return v;
    }
    // Lent as a copy across a pause, apart from any other being made around it.
    const outer = this.keeping;
    const taken = this.keepingTaken;
    const last = this.keepingLast;
    const lastType = this.keepingLastType;
    const words = this.keepingWords;
    const slot = this.keepingSlot;
    const used = this.keepingUsed;
    const allocAt = this.keepingAllocAt;
    const fillAt = this.keepingFillAt;
    const made = this.keepingMade;
    const filled = this.keepingFilled;
    const to = this.coercionAt(e);
    const lent = to !== undefined ? this.recOf(to) : undefined;
    this.keeping = field;
    this.keepingTaken = "";
    this.keepingLast = "";
    this.keepingWords = lent?.kind === "ref" ? this.wordsOf(lent.to) : 0;
    this.keepingSlot = "";
    this.keepingUsed = 0;
    this.keepingAllocAt = 0;
    this.keepingFillAt = 0;
    this.keepingMade = "";
    this.keepingFilled = "";
    const v = this.converted(e, consume);
    // A reference it reads without copying, an optional one included, points where that one does.
    const read = this.typeAt(e)!;
    if (
      !this.known.has(e) &&
      (this.isRef(read) || this.tables.typing.optionRef(read) !== undefined)
    )
      this.placedNow();
    const kept = this.keepingLast !== "" ? this.rekept(field, v) : v;
    this.finishKeptSlot();
    this.keeping = outer;
    this.keepingTaken = taken;
    this.keepingLast = last;
    this.keepingLastType = lastType;
    this.keepingWords = words;
    this.keepingSlot = slot;
    this.keepingUsed = used;
    this.keepingAllocAt = allocAt;
    this.keepingFillAt = fillAt;
    this.keepingMade = made;
    this.keepingFilled = filled;
    this.lasting = lasted;
    return kept;
  }

  // Whether what `e` evaluates may be where its value is, as the object a field is read from is.
  // What a call or a choice evaluates is lent apart from what it gives.
  private follows(this: Ref<this>, e: Ref<Expr>): boolean {
    return (
      wrapped(e).id !== e.id ||
      e.kind === "ident" ||
      e.kind === "this" ||
      e.kind === "super" ||
      (e.kind === "member" && !this.called(e))
    );
  }

  began(this: Mut<this>, e: Ref<Expr>): void {
    if (this.resuming === undefined) return;
    if (!this.tree().isBehindFirst(e.id)) return;
    if (this.begun.get(e.id)?.started === this.started) return;
    const made = this.known.get(e) ?? this.fixed.get(e);
    this.begun.set(e.id, {
      at: made?.startsWith("%") === true ? undefined : this.body.length,
      started: this.started,
    });
  }

  heldBefore(e: Ref<Expr>): boolean {
    if (this.resuming === undefined) return false;
    const first = this.tree().behindOfMatch(e.id);
    if (first === undefined) return false;
    const at = this.begun.get(first)?.at;
    if (at === undefined) return true;
    for (let i = at; i < this.body.length; i++)
      if (!HOLDS_NOTHING.test(this.body[i]!)) return true;
    return false;
  }

  wordsOf(type: Type): usize {
    return Math.max(
      1,
      Math.ceil((byteSize(this.tables.typing, type) as f64) / 8),
    ) as usize;
  }

  lentSlot(this: Mut<this>, type: Type): string {
    return this.copySlot(type, false);
  }

  // The slot a copy lent to a reference is made in: the stack's, or for a copy lent across a
  // pause, which leaves the stack behind, the buffer the frame keeps for it. `whole` says the
  // copy is `borrowed`'s, the one lent, made from values that are only read. Any other is the
  // one lent unless another is made from it, which `rekept` then puts in its place.
  copySlot(this: Mut<this>, type: Type, whole: boolean): string {
    const field = this.keeping;
    // The move check found no copy here, so none has a buffer: one that would dangle is refused.
    if (field === undefined && this.lasting) this.unkept();
    if (field === undefined || this.keepingTaken === "borrowed")
      return this.alloca(this.llvm(type));
    if (this.keepingTaken === "converted") {
      this.keepingLast = this.alloca(this.llvm(type));
      this.keepingLastType = type;
      return this.keepingLast;
    }
    this.keepingTaken = whole ? "borrowed" : "converted";
    this.keepingWords = Math.max(this.keepingWords, this.wordsOf(type));
    if (!whole)
      return this.statements().keptCopy(
        `%copy${field}`,
        type,
        this.keepingWords,
      );
    const buf = this.statements().keptBuffer(
      `%copy${field}`,
      type,
      this.keepingWords,
    );
    this.keepingSlot = buf.at;
    this.keepingUsed = this.keepingWords;
    this.keepingAllocAt = buf.allocAt;
    this.keepingFillAt = buf.fillAt;
    this.keepingMade = buf.made;
    this.keepingFilled = buf.filled;
    return buf.at;
  }

  private finishKeptSlot(this: Mut<this>): void {
    if (this.keepingSlot !== "" && this.keepingUsed > this.keepingWords) {
      this.body[this.keepingAllocAt] =
        `  ${this.keepingMade} = call ptr @fsh_rt_alloc(i64 ${this.keepingUsed * 8})`;
      this.body[this.keepingFillAt] =
        `  ${this.keepingFilled} = insertvalue ${ARRAY} { ptr null, i64 ${this.keepingUsed}, i64 ${this.keepingUsed} }, ptr ${this.keepingMade}, 0`;
    }
    this.keepingSlot = "";
  }

  keptBlock(this: Mut<this>, type: Type): string | undefined {
    if (this.keepingSlot === "") return undefined;
    const [, align] = sizeOf(this.tables.typing, type);
    const alignWords = Math.max(1, Math.ceil((align as f64) / 8)) as usize;
    const rem = this.keepingUsed % alignWords;
    if (rem !== 0) this.keepingUsed += alignWords - rem;
    const offset = this.keepingUsed * 8;
    this.keepingUsed += this.wordsOf(type);
    const at = this.temp();
    this.emit(
      `${at} = getelementptr i8, ptr ${this.keepingSlot}, i64 ${offset}`,
    );
    return at;
  }

  // Notes that what is lent across a pause is lent where it lives, with no copy to keep.
  placedNow(this: Mut<this>): void {
    if (this.keeping !== undefined && this.keepingTaken === "")
      this.keepingTaken = "placed";
  }

  // Moves the last copy made from the kept one into the frame's buffer, when `v` points at it.
  rekept(this: Mut<this>, field: usize, v: string): string {
    const type = this.keepingLastType;
    if (v !== this.keepingLast || this.wordsOf(type) > this.keepingWords) {
      this.unkept();
      return v;
    }
    const [made, at] = [this.temp(), this.temp()];
    this.emit(`${made} = load ${this.llvm(type)}, ptr ${v}`);
    this.emit(`${at} = load ptr, ptr %copy${field}`);
    this.emit(`store ${this.llvm(type)} ${made}, ptr ${at}`);
    return at;
  }

  // Refuses a copy lent across a pause that the frame's one buffer for it can't keep, or one lent to
  // what a body returns.
  unkept(this: Mut<this>): void {
    const at = this.siteNow();
    if (this.resuming === undefined) {
      this.deferred(
        catalogued(
          "E0204",
          "moves.returnTemporary",
          [],
          at === undefined ? 0 : at.start,
          at === undefined ? 0 : at.end,
        ),
      );
      return;
    }
    const generator = this.recOf(this.resuming!.type);
    this.deferred(
      catalogued(
        "E0204",
        "moves.convertedAfterSuspend",
        [
          generator?.kind === "generator" && generator.async !== true
            ? "yield"
            : "await",
        ],
        at === undefined ? 0 : at.start,
        at === undefined ? 0 : at.end,
      ),
    );
  }

  private isNever(e: Ref<Expr>): boolean {
    return this.typed(e) && this.typeAt(e) === "never";
  }

  converted(this: Mut<this>, e: Ref<Expr>, consume: boolean): string {
    const to = this.coercionAt(e);
    const type = this.typeAt(e)!;
    const ref = this.recOf(to);
    const given = this.recOf(type);
    if (ref?.kind === "ref" && given?.kind !== "ref")
      return this.borrowedAs(e, ref.to, ref.mutable);
    // A narrowed reference read at the type it was declared with is the pointer it holds.
    if (
      ref?.kind === "ref" &&
      given?.kind === "ref" &&
      e.kind === "ident" &&
      !this.known.has(e)
    ) {
      const local = this.localAt(e);
      const declared = local !== undefined ? this.loc(local).type : undefined;
      // Compared by what each points at, as a lifetime the declaration names is no part of it.
      const declaredRec =
        declared !== undefined ? this.recOf(declared) : undefined;
      const pointsAt =
        declaredRec !== undefined && declaredRec.kind === "ref"
          ? this.tables.typing.lower(declaredRec.to)
          : undefined;
      if (
        local !== undefined &&
        declared !== type &&
        pointsAt !== undefined &&
        pointsAt === this.tables.typing.lower(ref.to)
      ) {
        const held = this.temp();
        const line = `${held} = load ptr, ptr ${this.statements().slot(local)}`;
        this.emit(line);
        return held;
      }
    }
    const lent = this.tables.typing.optionRef(to);
    if (
      lent !== undefined &&
      type !== "null" &&
      this.tables.typing.optionRef(type) === undefined &&
      given?.kind !== "ref"
    ) {
      const borrowed2 = this.borrowedAs(
        e,
        this.tables.typing.rec(lent).to,
        this.tables.typing.rec(lent).mutable,
      );
      return this.convert(borrowed2, lent, to!);
    }
    // What reads a value of `never`, as a closure made where a check leaves nothing does, never runs.
    if (!this.known.has(e)) {
      if (e.kind === "member" && this.isNever(e.object)) {
        this.value(e.object, false);
        return "undef";
      }
      if (
        e.kind === "binary" &&
        e.op !== "&&" &&
        e.op !== "||" &&
        e.op !== "??" &&
        (this.isNever(e.left) || this.isNever(e.right))
      ) {
        if (this.typed(e.left)) this.value(e.left, false);
        if (this.typed(e.right)) this.value(e.right, false);
        return "undef";
      }
    }
    // Copied into another recursive type's blocks, a value stays whole where it is, and a
    // temporary is dropped as it was made.
    if (to !== undefined && this.transfers().rebuilds(type, to)) {
      const from = this.known.get(e) ?? this.evaluate(e);
      if (this.arrays().fresh(e) && !this.known.has(e))
        this.pending.push({ v: from, type });
      const made = this.transfers().rebuiltAs(from, type, to);
      if (!consume) this.transfers().keepMade(e, made, to);
      return made;
    }
    // Read as a union that keeps it behind a pointer, a value a place holds is pointed at there.
    const box =
      to !== undefined && !consume
        ? this.conversions().linkedAs(type, to)
        : undefined;
    const place = box !== undefined ? this.placed(e) : undefined;
    if (place !== undefined) return this.convert(place, box!, to!);
    const result = this.known.get(e) ?? this.evaluate(e);
    // Nothing runs after a value of `never`, so it stands for any value at all.
    if (type === "never") return "undef";
    // A value meeting a Dyn, or a recursive type, moves into its block; a temporary then drops
    // as what it became.
    if (to !== undefined && this.boxes(type, to)) {
      const boxed = this.convert(result, type, to);
      if (
        !consume &&
        !this.known.has(e) &&
        (this.arrays().fresh(e) ||
          (this.tables.typing.splits(type) && this.arrays().madeFresh(e)))
      )
        this.pending.push({ v: boxed, type: to });
      return boxed;
    }
    const dyn =
      this.tree().boxedMemberOf(e.id) ??
      (to !== undefined && isDyn(this.tables.typing, to) && !this.unwraps(e)
        ? to
        : undefined);
    if (
      to !== undefined &&
      dyn !== undefined &&
      isDyn(this.tables.typing, dyn) &&
      !isDyn(this.tables.typing, type)
    ) {
      const same = to === dyn;
      let boxed: string;
      if (same) {
        boxed = this.dynamic().box(result, type, dyn);
      } else {
        const box2 = this.dynamic().box(result, type, dyn);
        boxed = this.convert(box2, dyn, to);
      }
      if (!consume && this.arrays().fresh(e) && !this.known.has(e))
        this.pending.push({ v: boxed, type: to });
      return boxed;
    }
    // A temporary taken out of a recursive type's block leaves the block to be freed.
    if (
      consume &&
      to !== undefined &&
      !this.isRef(to) &&
      this.transfers().givesUpBlocks(type, to) &&
      this.arrays().fresh(e) &&
      !this.known.has(e)
    )
      return this.transfers().outOfBlocks(result, type, to, {
        start: e.start,
        end: e.end,
      });
    if (!consume && this.arrays().fresh(e) && !this.known.has(e))
      this.pending.push({ v: result, type });
    // A temporary taken into a type keeping only some of its fields gives up the rest.
    if (
      consume &&
      to !== undefined &&
      this.arrays().fresh(e) &&
      !this.known.has(e)
    ) {
      this.transfers().partOfMember(e, type, to);
      if (
        !this.isRef(to) &&
        this.transfers().leavesPart(type, to) &&
        this.transfers().givesUp(type, to)
      ) {
        const out = this.convert(result, type, to);
        this.transfers().giveUpRest(result, type, to);
        return out;
      }
      // One taken into a type that copies, when it can't give up the rest field by field, is
      // dropped whole, and what is kept is a copy.
      if (
        this.moveOnly(type) &&
        !this.moveOnly(to) &&
        !this.isRef(to) &&
        !this.transfers().keepsAll(type, to)
      ) {
        this.pending.push({ v: result, type });
        if (this.transfers().canCopyInto(type, to, new Set<string>()))
          return this.transfers().copyInto(result, type, to);
        const kept = this.convert(result, type, to);
        return this.statements().copied(kept, to);
      }
    }
    return to !== undefined ? this.convert(result, type, to) : result;
  }

  // The type of what `value` gives for an expression: its own, or what it is converted to.
  valueType(e: Ref<Expr>): Type {
    return this.coercionAt(e) ?? this.typeAt(e)!;
  }

  // Refuses to lend a copy of a value that changes while it is shared, as one holding a `Cell` does,
  // where the original is behind a reference: the change would be lost with the copy.
  private sharesCopy(this: Mut<this>, e: Ref<Expr>, type: Type): void {
    if (this.places().given(e) !== undefined) this.deferred(choiceCopied(e));
    if (!this.tables.typing.interiorMutable(type)) return;
    const at = this.places().seenThrough(e);
    if (at.kind === "member" && this.places().copiesPointee(at))
      this.deferred(heldAsSeveral(at.name, at));
  }

  // Refuses to lend a `to` made from part of a `from` that holds a Cell, a Lock or an Atomic.
  refusesCopy(this: Mut<this>, from: Type, to: Type): void {
    const held =
      this.tables.typing.holdsInterior(to) ??
      this.tables.typing.holdsInterior(from);
    const which =
      held !== undefined ? this.tables.typing.rec(held).which : "Cell";
    const kept =
      which === "Cell"
        ? "an 'Rc<{ n: Cell<i64> }>'"
        : `a 'shared<{ n: ${which}<i64> }>'`;
    const at = this.siteNow();
    this.deferred(
      catalogued(
        "E0801",
        "places.partLentAsCopy",
        [
          this.tables.typing.show(from),
          this.tables.typing.show(to),
          which,
          kept,
        ],
        at === undefined ? 0 : at.start,
        at === undefined ? 0 : at.end,
      ),
    );
  }

  placed(this: Mut<this>, e: Ref<Expr>): string | undefined {
    return this.placedAs(e, false);
  }

  // Where what `e` gives lives, when it holds a Cell, a Lock or an Atomic a copy would keep apart:
  // in its place, in the member a `!` or an `as` reads, or in whichever a choice gives. Undefined
  // for a value made here, or one a copy loses nothing of. Lent as `mutable`, a part of a value made
  // here lives inside it too, since the value still releases what the part holds.
  private placedAs(
    this: Mut<this>,
    given: Ref<Expr>,
    mutable: boolean,
  ): string | undefined {
    const e = bare(given);
    const type = this.typeAt(e);
    if (
      type === undefined ||
      this.isRef(type) ||
      this.known.has(e) ||
      !(mutable || this.tables.typing.changesApart(type))
    )
      return undefined;
    if (this.evaluation().lendable(e, true)) {
      const at = this.evaluation().address(e, mutable);
      const stored = this.evaluation().stored(e);
      return this.conversions().lend(at, stored, type);
    }
    // What a wrapper gives is its operand, as far as it is where the operand is.
    const through = (cg: Mut<Codegen>, x: Ref<Expr>): string | undefined => {
      if (cg.isRef(cg.typeAt(x)!)) return cg.borrowed(x, type);
      const at = cg.placedAs(x, mutable);
      const from = cg.typeAt(x)!;
      return at === undefined
        ? undefined
        : cg.conversions().lend(at, from, type);
    };
    // An `as` that checks a refinement gives the value it checked.
    if (this.places().givesOperand(e))
      return this.tree().isRefinedAs(e.id)
        ? undefined
        : through(this, readsFrom(e));
    // A choice that may be changed is lent where it is only when all it may give are places.
    if (
      mutable &&
      (e.kind === "conditional" || e.kind === "binary" || e.kind === "match")
    ) {
      const way = this.places().lentMut(e, this.coercionAt(e));
      if (
        way === "made" ||
        (way === "none" && !this.tables.typing.changesApart(type))
      )
        return undefined;
    }
    switch (e.kind) {
      case "ident":
        return this.constPlaced(e, type);
      case "as":
        return this.narrowsUnion(e)
          ? this.memberPlaced(e, e.expr, mutable)
          : undefined;
      case "nonNull":
        return this.memberPlaced(e, e.expr, mutable);
      case "assign":
        if (e.op === "??=") {
          if (this.invocation().isDictAssign(e))
            return this.invocation().nullishAssign(e, true);
          return this.arrays().fixing(e.target, true, (cg) =>
            cg.invocation().nullishAssign(e, true),
          );
        }
        return this.arrays().fixing(e.target, e.op !== "=", (cg) => {
          cg.invocation().assign(e);
          return cg.borrowed(e.target, type);
        });
      case "member":
        return this.fieldPlaced(e, type, mutable);
      case "conditional": {
        if (!this.typed(e.then) || !this.typed(e.else)) return undefined;
        const cond = this.value(e.cond, false);
        const [then, otherwise] = [this.label(), this.label()];
        this.numbers().branchOn(e.cond, cond, then, otherwise);
        return this.chosen(
          then,
          (cg) => cg.borrowed(e.then, type),
          otherwise,
          (cg) => cg.borrowed(e.else, type),
        );
      }
      case "binary": {
        if (e.op !== "??") return undefined;
        const option = this.valueType(e.left);
        const lowered = this.tables.typing.lower(option);
        if (!this.tables.typing.isOption(lowered)) return through(this, e.left);
        const at = this.borrowed(e.left, option);
        const v = this.temp();
        this.emit(`${v} = load ${this.llvm(option)}, ptr ${at}`);
        const none = this.conversions().holds(v, option as UnionType, ["null"]);
        const [some, empty] = [this.label(), this.label()];
        this.emit(`br i1 ${none}, label %${empty}, label %${some}`);
        const held = this.tables.typing.unionType(
          this.tables.typing
            .rec(option as UnionType)
            .members.filter((m) => m !== "null"),
        );
        const to = this.tables.typing.recOf(held);
        return this.chosen(
          some,
          (cg) => {
            const inner = cg.conversions().lend(at, option, held);
            if (to?.kind !== "ref")
              return cg.conversions().lend(inner, held, type);
            const pointer = cg.temp();
            cg.emit(`${pointer} = load ptr, ptr ${inner}`);
            return cg.conversions().lend(pointer, to.to, type);
          },
          empty,
          (cg) => cg.borrowed(e.right, type),
        );
      }
      case "match":
        // One whose arms pause keeps what they give in the frame.
        return (this.resuming !== undefined &&
          this.cur().frame!.matches.get(e) !== undefined) ||
          e.arms.some((a) => this.places().givesBound(e.subject, a))
          ? undefined
          : this.statements().lowerMatch(e, true, type);
      default:
        return undefined;
    }
  }

  // Where a top-level const lives: its global.
  private constPlaced(
    this: Mut<this>,
    e: Ref<Expr>,
    type: Type,
  ): string | undefined {
    const read = this.localAt(e) === undefined ? this.callOf(e) : undefined;
    if (read === undefined) return undefined;
    const body = this.bodyAt(read);
    const lazily =
      (body.comptime === undefined && body.name.startsWith("lazy ")) ||
      this.runtimeConsts.has(read);
    if (!lazily && body.comptime !== "const") return undefined;
    if (body.comptime === "const" && body.start < STD_BASE)
      this.ranComptime.add(this.current);
    const held = this.inst(read).returns;
    const at: Span = { start: e.start, end: e.end };
    const place = lazily ? this.lazyRead(read, at) : this.startUpRead(read, at);
    return this.conversions().lend(place, held, type);
  }

  // Where the member a `!` or a narrowing `as` checks for lives, its operand having no place that
  // keeps it: in the block the operand's value points to.
  private memberPlaced(
    this: Mut<this>,
    e: Ref<Expr>,
    operand: Ref<Expr>,
    mutable: boolean,
  ): string | undefined {
    const at = this.coerced(operand)
      ? undefined
      : this.placedAs(operand, mutable);
    if (at !== undefined) {
      const v = this.temp();
      this.emit(`${v} = load ${this.llvm(this.typeAt(operand)!)}, ptr ${at}`);
      this.known.set(exprKey(operand), v);
    } else if (this.arrays().madeFresh(operand)) return undefined;
    const outer = this.placing;
    this.placing = operand.id;
    const found = this.evaluation().evaluated(e);
    this.placing = outer;
    if (at === undefined) return found;
    this.known.delete(operand);
    const held = this.typeAt(e)!;
    return this.tables.typing.changesApart(held)
      ? found
      : this.conversions().lend(at, this.typeAt(operand)!, held);
  }

  // Where a field of what has no place itself lives: in the slot a temporary is lent from, or
  // where a choice or a `!` finds the object.
  private fieldPlaced(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "member" }>>,
    type: Type,
    mutable: boolean,
  ): string | undefined {
    if (
      this.arrays().madeFresh(e) ||
      this.unwraps(e.object) ||
      !this.typed(e.object) ||
      this.places().neverHeld(e)
    )
      return undefined;
    let holder = this.tables.typing.unfold(
      this.referent(this.valueType(e.object)),
    );
    // A field a check narrowed may be stored as another type that fits what it is read as, which
    // keeps the part somewhere of its own.
    let own: string | undefined = undefined;
    const from = this.places().seenThrough(e.object);
    if (
      from.kind === "member" &&
      this.tree().narrowedFieldOf(from.id) !== undefined &&
      this.evaluation().lendable(from.object, true)
    ) {
      const stored = this.evaluation().stored(from);
      const within = this.tables.typing.unfold(stored);
      const held = this.kindOf(within);
      if (
        (held === "object" || held === "class") &&
        this.tables.typing.field(within as ObjectType | ClassType, e.name) !==
          undefined
      ) {
        holder = within;
        const at = this.evaluation().address(from);
        own = this.transfers().blockOf(at, stored);
      }
    }
    const kind = this.kindOf(holder);
    if (kind === "union") {
      const kept = this.evaluation().sharedPlace(holder, e.name);
      if (kept === undefined) return undefined;
      const at = this.borrowedAs(e.object, holder, mutable);
      const field = this.statements().sharedAddress(at, holder, holder, e.name);
      return this.conversions().lend(field, kept, type);
    }
    if (kind !== "object" && kind !== "class") return undefined;
    const kept = this.tables.typing.field(
      holder as ObjectType | ClassType,
      e.name,
    )?.type;
    // An optional field left out has no place: a check keeps the code lending it from running.
    if (kept === undefined) return undefined;
    const at = own ?? this.borrowedAs(e.object, holder, mutable);
    if (
      kind === "class" &&
      this.tables.typing.rec(holder as ClassType).cUnion === true
    )
      return this.conversions().lend(at, kept, type);
    const field = this.temp();
    const path = this.tables.typing
      .fieldPath(holder as ObjectType | ClassType, e.name)
      .map((i) => `i32 ${i}`)
      .join(", ");
    this.emit(
      `${field} = getelementptr ${this.llvm(holder)}, ptr ${at}, i32 0, ${path}`,
    );
    return this.conversions().lend(field, kept, type);
  }

  // Whichever of two addresses the branch taken gives. What a side makes lasts the statement.
  private chosen(
    this: Mut<this>,
    first: string,
    one: (cg: Mut<Codegen>) => string,
    second: string,
    other: (cg: Mut<Codegen>) => string,
  ): string {
    let kept: { slot: string; type: Type }[] = [];
    const end = this.label();
    const mark = this.pending.length;
    this.startBlock(first);
    const a = one(this);
    this.transfers().hoistPending(mark, kept);
    const aEnd = this.block;
    this.emit(`br label %${end}`);
    this.startBlock(second);
    const b = other(this);
    this.transfers().hoistPending(mark, kept);
    const bEnd = this.block;
    this.emit(`br label %${end}`);
    this.startBlock(end);
    const at = this.temp();
    this.emit(`${at} = phi ptr [ ${a}, %${aEnd} ], [ ${b}, %${bEnd} ]`);
    this.transfers().repushPending(kept);
    return at;
  }

  // A pointer to a value lent to a reference: where a place holding exactly that type lives,
  // or else a slot holding a copy converted to it.
  borrowed(this: Mut<this>, e: Ref<Expr>, to: Type): string {
    return this.borrowedAs(e, to, false);
  }

  // `borrowed` for a reference that may change it when `mutable`.
  borrowedAs(
    this: Mut<this>,
    e: Ref<Expr>,
    to: Type,
    mutable: boolean,
  ): string {
    const given = this.typeAt(e)!;
    if (this.isRef(given)) {
      const pointer = this.evaluate(e);
      return this.conversions().lend(pointer, this.referent(given), to);
    }
    let direct = false;
    // A field of a holder read as a copy in new blocks is lent from its own place, not the copy.
    if (this.evaluation().lendable(e, true) || this.partOfRemade(e)) {
      const held = this.evaluation().stored(e);
      direct =
        held === to ||
        this.tables.typing.unfold(held) === to ||
        this.tables.typing.lower(held) === this.tables.typing.lower(to);
    }
    if (direct) {
      const address2 = this.evaluation().address(e, mutable);
      const stored2 = this.evaluation().stored(e);
      this.placedNow();
      return this.transfers().blockOf(address2, stored2);
    }
    const get2 = this.typeAt(e)!;
    if (mutable && isNumeric(to) && get2 === to) {
      const place = this.evaluation().unknownNumber(e);
      if (place !== undefined) {
        this.placedNow();
        return place;
      }
    }
    const shares =
      this.tables.typing.changesApart(get2) || this.tables.typing.splits(to);
    const at = shares || mutable ? this.placedAs(e, mutable) : undefined;
    if (at !== undefined) {
      const lent = this.conversions().lend(at, get2, to);
      this.placedNow();
      return lent;
    }
    // A value wrappers read through a reference is lent where that points, once they have checked it.
    const through = this.places().readThrough(e);
    if (through !== undefined && !this.known.has(e)) {
      const from = this.referent(this.typeAt(through)!);
      const same =
        this.tables.typing.lower(from) === this.tables.typing.lower(get2);
      if (
        same ||
        (this.kindOf(from) === "union" &&
          this.conversions().lendsPayload(from as UnionType, get2))
      ) {
        const pointer = this.known.get(through) ?? this.evaluate(through);
        const had = this.known.has(through);
        this.known.set(exprKey(through), pointer);
        this.evaluate(e);
        if (!had) this.known.delete(through);
        this.placedNow();
        if (this.tables.typing.lower(from) === this.tables.typing.lower(to))
          return pointer;
        const read = this.conversions().lend(pointer, from, get2);
        return this.conversions().lend(read, get2, to);
      }
    }
    const home = this.loopHomes.get(e.id);
    if (home !== undefined) {
      const kept = this.transfers().owned(e);
      this.emit(`store ${this.llvm(to)} ${kept}, ptr ${home}`);
      return home;
    }
    // A temporary that `to` keeps only some of, or one member of it, is lent from its own slot.
    if (
      this.tables.typing.lower(get2) !== this.tables.typing.lower(to) &&
      (this.tables.typing.splits(get2) || this.tables.typing.splits(to)) &&
      !this.transfers().keepsAll(get2, to)
    ) {
      const whole = this.borrowed(e, get2);
      return this.conversions().lend(whole, get2, to);
    }
    // A large member of `to`, lent from where it lives, is the pointer `to` keeps it as.
    if (
      this.kindOf(get2) === "object" &&
      this.kindOf(to) === "union" &&
      this.evaluation().lendable(e, true) &&
      this.evaluation().stored(e) === get2
    ) {
      if (this.conversions().boxHolding(to as UnionType, get2) !== undefined) {
        const place = this.evaluation().address(e, mutable);
        this.placedNow();
        return this.conversions().lend(place, get2, to);
      }
    }
    this.sharesCopy(e, to);
    const slot = this.copySlot(to, true);
    // A field read through a parameter's bound as another recursive type is lent as a copy the
    // whole body owns, since a name bound to it outlives the statement.
    if (this.evaluation().lendable(e, true)) {
      const stored = this.evaluation().stored(e);
      if (this.transfers().remakes(stored, get2)) {
        const place = this.evaluation().address(e, mutable);
        const v = this.temp();
        this.emit(`${v} = load ${this.llvm(stored)}, ptr ${place}`);
        const copy = this.lentCopy(v, stored, to, slot);
        this.emit(`store ${this.llvm(to)} ${copy}, ptr ${slot}`);
        if (this.keepingSlot === slot) this.finishKeptSlot();
        return slot;
      }
    }
    if (!mutable) this.looksAt(e, false);
    let made = this.evaluate(e);
    let fresh =
      this.arrays().fresh(e) || (shares && this.arrays().madeFresh(e));
    // A narrowed field (or a part below one) the checker let be changed without a place is in a
    // branch that never runs.
    if (
      mutable &&
      !fresh &&
      this.tree().narrowedFieldOf(bare(e).id) === undefined &&
      !this.places().neverHeld(e) &&
      this.places().lentMut(e, this.coercionAt(e)) === "place"
    ) {
      const met = this.recOf(this.coercionAt(e));
      if (met?.kind === "ref" && met.mutable) this.deferred(choiceCopied(e));
    }
    // What is lent mutably may be changed for a value its slot has to release, so the slot owns
    // what it starts with, a literal included.
    if (mutable && !fresh && !this.moveOnly(get2)) {
      made = this.copied(made, get2);
      fresh = true;
    }
    // Released as what it was made as, a temporary leaves the blocks this makes to the frame. One
    // that changes apart from a copy moves instead, and so does one a borrower may put another
    // value in place of, as in a `Mut<D | null>` lent a new `D`.
    const rebuilt = fresh && this.transfers().rebuilds(get2, to);
    const whole =
      fresh &&
      (this.tables.typing.holdsRecursive(to) ||
        ((shares || mutable) && get2 !== to)) &&
      this.transfers().keepsAll(get2, to);
    const converted = !fresh
      ? this.lentCopy(made, get2, to, slot)
      : rebuilt
        ? this.transfers().copyInto(made, get2, to)
        : whole
          ? this.convert(made, get2, to)
          : this.lentConvert(made, get2, to);
    // A temporary lent as it is lives on in its slot, where a `Mut` borrower may change it, as
    // by taking its elements out, so it is released from there rather than as it was made.
    if (fresh) {
      if (converted === made && this.needsDrop(get2)) {
        this.allocas.push(
          `  store ${this.llvm(to)} zeroinitializer, ptr ${slot}`,
        );
        this.pending.push({ v: made, type: get2, slot, home: true });
      } else if (whole || rebuilt) {
        // Converted whole into a type with a recursive type's block inside, as `{ parent: Up }`
        // lent as `{ parent: Up | undefined }`, it may have moved parts into blocks made for them,
        // so it is released as what it became, those blocks with it, from its slot as above.
        this.allocas.push(
          `  store ${this.llvm(to)} zeroinitializer, ptr ${slot}`,
        );
        this.pending.push({ v: converted, type: to, slot, home: true });
        if (rebuilt) this.pending.push({ v: made, type: get2 });
      } else this.pending.push({ v: made, type: get2 });
    }
    const line = `store ${this.llvm(to)} ${converted}, ptr ${slot}`;
    this.emit(line);
    if (this.keepingSlot === slot) this.finishKeptSlot();
    return slot;
  }

  // `v`, a `from` some place holds, as the `to` that `slot` is about to lend it as. When that makes
  // blocks for a type written as recursive, as for an element lent as `vs[i]!`, they hold copies of
  // what `to` keeps. A reference kept by a variable of an outer block reads them after this one
  // ends, so the whole body owns them, and lending again drops the last ones.
  lentCopy(
    this: Mut<this>,
    v: string,
    from: Type,
    to: Type,
    slot: string,
  ): string {
    if (
      this.scopes.length === 0 ||
      (this.moveOnly(from) && !this.transfers().rebuilds(from, to)) ||
      !this.transfers().allocatesBlock(from, to, new Set<string>(), true)
    )
      return this.lentConvert(v, from, to);
    // The body drops these blocks through a slot of its own, which a kept copy isn't in.
    if (this.keeping !== undefined) this.unkept();
    const converted = this.transfers().copyInto(v, from, to);
    this.transfers().own(slot, to, true, 0);
    const last = this.temp();
    this.emit(`${last} = load ${this.llvm(to)}, ptr ${slot}`);
    this.dispose(last, to);
    return converted;
  }

  // `v` as a `to` nothing will drop, so the blocks codegen alone makes for it are in the frame.
  lentConvert(this: Mut<this>, v: string, from: Type, to: Type): string {
    const lending = this.lending;
    this.lending = true;
    const lent = this.convert(v, from, to);
    this.lending = lending;
    return lent;
  }

  // Says `given` is evaluated next only to be looked at. Where a field of it is read as a type that
  // puts it in new blocks, and `remakes` makes no copy to drop, they go in the frame, since nothing
  // would free them. `finished` says nothing keeps any of it past the statement, so a copy made for
  // it goes then.
  looksAt(this: Mut<this>, given: Ref<Expr>, finished: boolean): void {
    if (this.keeping !== undefined && this.keepingSlot === "") return;
    let read: Ref<Expr> = bare(given);
    while (
      (read.kind === "nonNull" || read.kind === "as") &&
      !this.coerced(readsFrom(read))
    )
      read = bare(readsFrom(read));
    const e: Ref<Expr> = read;
    if (e.kind !== "member" || this.called(e) || !this.typed(e)) return;
    const type = this.typeAt(e)!;
    if (!this.tables.typing.holdsRecursive(type)) return;
    this.looked.add(e.id);
    if (finished) this.finished.add(e.id);
    // So is what it is read out of, which a chain of links reads as a copy too.
    this.looksAt(e.object, false);
  }

  // Whether what `e` reads is done with when the statement ends, when `looksAt` said so.
  finishes(this: Mut<this>, e: Ref<Expr>): boolean {
    this.looked.delete(e.id);
    return this.finished.delete(e.id);
  }

  // Whether `looksAt` marked `e` as read only to look at, consuming the mark.
  wasLooked(this: Mut<this>, e: Ref<Expr>): boolean {
    this.finished.delete(e.id);
    return this.looked.delete(e.id);
  }

  // `v`, a field held as a `from`, as the `to` it is looked at as, when `looksAt` said so.
  lookedAt(
    this: Mut<this>,
    e: Ref<Expr>,
    v: string,
    from: Type,
    to: Type,
  ): string | undefined {
    if (
      !this.looked.delete(e.id) ||
      !this.tables.typing.makesBlocks(from, to, false)
    )
      return undefined;
    return this.framedAs(v, from, to);
  }

  // `v` as a `to` nothing will drop or keep, all the blocks made for it in the frame.
  framedAs(this: Mut<this>, v: string, from: Type, to: Type): string {
    this.framing = true;
    const lent = this.lentConvert(v, from, to);
    this.framing = false;
    return lent;
  }

  // The calls an expression makes are made from its site, once its operands' own calls are done.
  evaluate(this: Mut<this>, e: Ref<Expr>): string {
    this.began(e);
    const ran = this.fixed.get(e);
    if (ran !== undefined) return ran;
    const outer = this.siteNow();
    this.site = { start: e.start, end: e.end };
    const keeping = this.keeping;
    const lasting = this.lasting;
    if ((keeping !== undefined || lasting) && !this.follows(e)) {
      this.keeping = undefined;
      this.lasting = false;
    }
    const v = this.evaluation().evaluated(e);
    this.keeping = keeping;
    this.lasting = lasting;
    this.site = outer;
    const kept = this.recording.get(e.id);
    if (kept !== undefined && v !== "undef") {
      this.emit(`store ${this.llvm(kept.type)} ${v}, ptr ${kept.slot}`);
      this.emit(`store i1 true, ptr ${kept.ran}`);
    }
    return v;
  }

  // The stylesheet fish.toml names under [jsx], keeping the rules the program's JSX classes reach,
  // or nothing when it names none.
  // A stylesheet no class was checked against, so never read, and that can't be read is kept whole.
  stylesheet(this: Mut<this>): string {
    const file: Ref<SqlSchemaFile | undefined> = this.tables.css;
    if (file === undefined || file!.text === undefined) return "";
    try {
      return shaken(
        readStylesheet(file!.text!, file!.written, { start: 0, end: 0 }),
        this.tables.cssUsed,
      );
    } catch (_e) {
      return file!.text!;
    }
  }

  text(this: Mut<this>, value: string): string {
    const made = this.texts.get(value);
    if (made !== undefined && made !== "") return made;
    const bytes = wtf8(value);
    const lit = escaped(bytes);
    const name = `@.text.${this.stableId("text constant", lit, value)}`;
    this.texts.set(value, name);
    this.globals.push(
      `${name}.bytes = private unnamed_addr constant [${bytes.length} x i8] c"${lit}"`,
    );
    // Non-ASCII text longer than one breadcrumb's stride gets its breadcrumbs, as the runtime
    // would make them.
    const crumbs =
      bytes.length !== value.length && value.length > STRIDE
        ? breadcrumbs(value)
        : undefined;
    if (crumbs !== undefined)
      this.globals.push(
        `${name}.crumbs = private unnamed_addr constant [${crumbs.length} x i64] [${crumbs.map((c) => `i64 ${c}`).join(", ")}]`,
      );
    this.globals.push(
      `${name} = private unnamed_addr constant { i64, i64, ptr, ptr, i64, ptr, i64 } { i64 -1, i64 ${bytes.length}, ptr ${name}.bytes, ptr null, i64 ${value.length}, ptr ${crumbs !== undefined ? `${name}.crumbs` : "null"}, i64 0 }`,
    );
    return name;
  }

  cString(this: Mut<this>, s: string): string {
    const bytes = new TextEncoder().encode(s + "\0");
    const lit = escaped(bytes);
    // Keyed by its bytes, which two strings with lone surrogates may share.
    const made = this.cStrings.get(lit);
    if (made !== undefined && made !== "") return made;
    const name = `@.str.${this.stableId("str", lit, lit)}`;
    this.cStrings.set(lit, name);
    this.globals.push(
      `${name} = private unnamed_addr constant [${bytes.length} x i8] c"${lit}"`,
    );
    return name;
  }

  transfers(this: Mut<this>): Transfers<Codegen> {
    return new Transfers(this);
  }

  futures(this: Mut<this>): Futures<Codegen> {
    return new Futures(this);
  }

  dynamic(this: Mut<this>): Dynamic<Codegen> {
    return new Dynamic(this);
  }

  numbers(this: Mut<this>): Numbers<Codegen> {
    return new Numbers(this);
  }

  statements(this: Mut<this>): Statements<Codegen> {
    return new Statements(this);
  }

  arrays(this: Mut<this>): Arrays<Codegen> {
    return new Arrays(this);
  }

  jsValues(this: Mut<this>): JsValues<Codegen> {
    return new JsValues(this);
  }

  cells(this: Mut<this>): Cells<Codegen> {
    return new Cells(this);
  }

  invocation(this: Mut<this>): Invocation<Codegen> {
    return new Invocation(this);
  }

  glueCode(this: Mut<this>): Glue<Codegen> {
    return new Glue(this);
  }

  constants(this: Mut<this>): Constants<Codegen> {
    return new Constants(this);
  }

  // The cancel functions the taken defines reach are made again rather than taken: one the last
  // build made names the awaits its function had then.
  keptCancels(this: Mut<this>, prior: Ref<Emitted>): void {
    if (this.takenNames.length === 0) return;
    let cancels = new Map<string, InstanceId>();
    for (const i of [...this.instances]) {
      if (this.inst(i).retired === true) continue;
      const symbol = this.futures().cancelSymbol(i);
      if (prior.defines.has(symbol)) cancels.set(symbol, i);
    }
    if (cancels.size === 0) return;
    // What this build made says which it wants itself.
    let seen = new Set<string>();
    for (const line of this.out) {
      const name = itemName(line);
      if (name !== undefined) seen.add(name);
    }
    let queue = [...this.takenNames];
    while (queue.length > 0) {
      const from = queue.pop()!;
      const uses = prior.uses.get(from);
      const item = prior.items.get(from);
      const used: string[] =
        uses !== undefined
          ? [...uses]
          : item !== undefined
            ? namesIn(item.line)
            : [];
      for (const name of used) {
        if (seen.has(name) || this.stale.has(name)) continue;
        seen.add(name);
        const cancel = cancels.get(name);
        if (cancel !== undefined) this.cancelled.add(cancel);
        else queue.push(name);
      }
    }
  }

  // What the taken defines name that this build made nothing for, taken from the last build's
  // module where it was: a helper's define, a global, or a declaration.
  pullKept(this: Mut<this>, prior: Ref<Emitted>): void {
    if (this.takenNames.length === 0) return;
    let defined = new Set<string>();
    for (const line of [
      ...this.out,
      ...this.globals,
      ...this.intrinsics,
      ...RUNTIME,
      ...this.start,
      ...this.filled,
    ]) {
      const name = itemName(line);
      if (name !== undefined) defined.add(name);
    }
    for (const name of this.rustDrops) defined.add(name);
    if (this.frames) defined.add("@fsh_rt_frames");
    let queue = [...this.takenNames];
    while (queue.length > 0) {
      const from = queue.pop()!;
      const item = prior.items.get(from);
      let used: string[] = [];
      const uses = prior.uses.get(from);
      if (uses !== undefined) used = [...uses];
      else if (item !== undefined) used = namesIn(item.line);
      for (const name of used) {
        if (defined.has(name) || this.stale.has(name)) continue;
        defined.add(name);
        const define = prior.defines.get(name);
        if (define !== undefined) {
          this.out.push(define);
          this.out.push("");
          queue.push(name);
          continue;
        }
        const pulled = prior.items.get(name);
        if (pulled === undefined) continue;
        if (pulled.place === "global") this.globals.push(pulled.line);
        else if (pulled.place === "intrinsic") this.intrinsics.add(pulled.line);
        else if (pulled.place === "rust") this.rustDrops.add(name);
        else {
          this.foreign.add(name.slice(1));
          this.out.push(pulled.line);
          this.out.push("");
        }
        queue.push(name);
      }
    }
  }

  rendering(this: Mut<this>): Rendering<Codegen> {
    return new Rendering(this);
  }

  stdCalls(this: Mut<this>): StdCalls<Codegen> {
    return new StdCalls(this);
  }

  predicateCheck(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    answer: string,
  ): void {
    this.stdCalls().predicateCheck(e, answer);
  }

  evaluation(this: Mut<this>): Evaluation<Codegen> {
    return new Evaluation(this);
  }

  // Methods a part reaches in a part above it, through the host it is a view over.
  narrowedPlace(this: Mut<this>, at: string, whole: Type, want: Type): string {
    return this.evaluation().narrowedPlace(at, whole, want);
  }

  narrowsUnion(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "as" | "satisfies" }>>,
  ): boolean {
    return this.numbers().narrowsUnion(e);
  }

  takesOperand(this: Mut<this>, e: Ref<Expr>): boolean {
    return this.evaluation().takesOperand(e);
  }

  castAs(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "as" | "satisfies" }>>,
    given: string,
    from: Type,
    to: Type,
    taken: boolean,
  ): string {
    return this.evaluation().castAs(e, given, from, to, taken);
  }

  simdCall(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    op: string,
  ): string {
    return this.numbers().simdCall(e, op);
  }

  lockWord(this: Mut<this>, checked: boolean, at: Ref<Span>): string {
    return this.cells().lockWord(checked, at);
  }

  takeLock(this: Mut<this>, word: string, at: Ref<Span>, take: string): void {
    this.cells().takeLock(word, at, take);
  }

  borrowRc(
    this: Mut<this>,
    word: string,
    at: Ref<Span>,
    reading: boolean,
  ): void {
    this.cells().borrowRc(word, at, reading);
  }

  signalled(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    future: FutureType,
    frame: string,
  ): string {
    return this.cells().signalled(e, future, frame);
  }

  abortError(this: Mut<this>, type: Type): string {
    return this.cells().abortError(type);
  }

  mapLoop(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
    t: MapType,
  ): void {
    this.cells().mapLoop(s, t);
  }

  mapViewLoop(
    this: Mut<this>,
    s: Ref<Extract<Stmt, { kind: "forIn" | "forOf" }>>,
    right: Ref<Expr>,
    t: MapType,
    view: "keys" | "values" | "entries",
  ): void {
    this.cells().mapViewLoop(s, right, t, view);
  }

  jsMethod(
    this: Mut<this>,
    object: string,
    name: string,
    args: Ref<Expr[]>,
    gives: Type | undefined,
    what: string,
    at: Ref<Expr>,
  ): string | undefined {
    return this.jsValues().jsMethod(object, name, args, gives, what, at);
  }

  jsInvoke(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    handle: string,
    invoking: boolean,
  ): string {
    return this.jsValues().jsInvoke(e, handle, invoking);
  }

  fromJs(
    this: Mut<this>,
    box: string,
    type: Type,
    what: string,
    at: Ref<Span>,
  ): string {
    return this.jsValues().fromJs(box, type, what, at);
  }

  thrownToJs(this: Mut<this>, v: string, type: Type): string {
    return this.jsValues().thrownToJs(v, type);
  }

  jsText(this: Mut<this>, v: string, type: Type): string {
    return this.rendering().jsText(v, type);
  }

  box(this: Mut<this>, v: string, type: Type, to: DynType): string {
    return this.dynamic().box(v, type, to);
  }

  taskField(
    this: Mut<this>,
    inner: Type,
    at: string,
    i: usize,
  ): [string, string] {
    return this.dynamic().taskField(inner, at, i);
  }

  ranFor(this: Mut<this>, object: Ref<Expr>): void {
    this.dynamic().ranFor(object);
  }

  slot(this: Mut<this>, local: LocalId): string {
    return this.statements().slot(local);
  }

  // Emits `@requires(...)` runtime checks and captures `old(...)` pre-state slots at function entry.
  // `@requires(...)` is always enforced at runtime (callers may be uncontracted); `@ensures(...)`
  // and `@invariant(...)` checks are elided in release builds when statically proved.
  emitContractEntry(this: Mut<this>, instance: InstanceId): void {
    this.contractOldSlots.clear();
    const count =
      this.bodyAt(instance).contracts === undefined
        ? (0 as usize)
        : this.bodyAt(instance).contracts!.length;
    if (count === 0) return;
    const elidePost =
      this.release && this.tables.verifiedContracts.has(instance);
    const resLocal = this.inst(instance).resultLocal;
    const isMethod =
      this.bodyAt(instance).self !== undefined &&
      !this.bodyAt(instance).self!.constructor;
    if (!elidePost && resLocal !== undefined) {
      const resType = this.loc(resLocal).type;
      const resSlot = this.slot(resLocal);
      this.allocas.push(`  ${resSlot} = alloca ${this.llvm(resType)}`);
    }
    // Pass 1: enforce all `@requires` (always) and method-entry `@invariant` (unless proved in release)
    // before evaluating any `old(...)` expressions.
    for (let i: usize = 0; i < count; i++) {
      const clKind = this.bodyAt(instance).contracts![i]!.kind;
      const clStart = this.bodyAt(instance).contracts![i]!.start;
      const clEnd = this.bodyAt(instance).contracts![i]!.end;
      if (clKind === "requires" || (clKind === "invariant" && isMethod && !elidePost)) {
        const expr = cloneExpr(this.bodyAt(instance).contracts![i]!.expr);
        this.emitContractCheck(clKind, expr, { start: clStart, end: clEnd });
      }
    }
    // Pass 2: capture `old(...)` pre-state slots for `@ensures` runtime checks.
    if (!elidePost) {
      for (let i: usize = 0; i < count; i++) {
        const clKind = this.bodyAt(instance).contracts![i]!.kind;
        if (clKind === "ensures") {
          const expr = cloneExpr(this.bodyAt(instance).contracts![i]!.expr);
          walk({ of: "expr", node: expr }, (n) => {
            if (
              n.of === "expr" &&
              n.node.kind === "call" &&
              this.tables.contractOlds.has(n.node) &&
              n.node.args.length === 1
            ) {
              const inner = cloneExpr(n.node.args[0]!);
              const val = this.value(inner, false);
              const t = this.valueType(inner);
              const slot = this.temp();
              this.allocas.push(`  ${slot} = alloca ${this.llvm(t)}`);
              this.emit(`store ${this.llvm(t)} ${val}, ptr ${slot}`);
              this.contractOldSlots.set(n.node.id, [slot, t]);
            }
          });
        }
      }
    }
  }

  // Emits `@ensures(...)` and class `@invariant(...)` runtime checks before returning.
  emitContractExit(this: Mut<this>, returnedValue: string | undefined): void {
    const instance = this.current;
    const count =
      this.bodyAt(instance).contracts === undefined
        ? (0 as usize)
        : this.bodyAt(instance).contracts!.length;
    if (count === 0) return;
    if (this.release && this.tables.verifiedContracts.has(instance)) return;
    const resLocal = this.inst(instance).resultLocal;
    if (returnedValue !== undefined && resLocal !== undefined) {
      const resType = this.loc(resLocal).type;
      const resSlot = this.slot(resLocal);
      this.emit(`store ${this.llvm(resType)} ${returnedValue}, ptr ${resSlot}`);
    }
    for (let i: usize = 0; i < count; i++) {
      const clKind = this.bodyAt(instance).contracts![i]!.kind;
      const clStart = this.bodyAt(instance).contracts![i]!.start;
      const clEnd = this.bodyAt(instance).contracts![i]!.end;
      if (clKind === "ensures" || clKind === "invariant") {
        const expr = cloneExpr(this.bodyAt(instance).contracts![i]!.expr);
        this.emitContractCheck(clKind, expr, { start: clStart, end: clEnd });
      }
    }
  }

  private emitContractCheck(
    this: Mut<this>,
    kind: string,
    expr: Ref<Expr>,
    at: Span,
  ): void {
    const holds = this.value(expr, false);
    const [fail, ok] = [this.label(), this.label()];
    this.emit(`br i1 ${holds}, label %${ok}, label %${fail}`);
    this.startBlock(fail);
    const place = this.where(at);
    const text = textAt(this.tables.files, { start: expr.start, end: expr.end });
    const line = `call void @fsh_rt_panic(ptr ${this.cString(`panicked at ${place}:\ncontract failed (${kind}): ${text}\n`)})`;
    this.transfers().unwinding(line);
    this.emit("unreachable");
    this.startBlock(ok);
  }

  statement(this: Mut<this>, s: Ref<Stmt>): void {
    this.statements().statement(s);
  }

  effect(this: Mut<this>, e: Ref<Expr>): void {
    this.statements().effect(e);
  }

  copied(this: Mut<this>, v: string, type: Type): string {
    return this.statements().copied(v, type);
  }

  rebuilt(this: Mut<this>, v: string, from: Type, to: Type): string {
    return this.transfers().rebuilt(v, from, to);
  }

  cloned(this: Mut<this>, type: Type, count: string): void {
    if (!this.copies) return;
    this.intrinsics.add("declare void @fsh_rt_cloned(i64)");
    const bytes = this.arrays().bytes(type, count);
    this.emit(`call void @fsh_rt_cloned(i64 ${bytes})`);
  }

  dispose(this: Mut<this>, v: string, type: Type): void {
    this.statements().dispose(v, type);
  }

  cleared(this: Mut<this>, at: string, type: Type): boolean {
    return this.statements().cleared(at, type);
  }

  droppedAt(this: Mut<this>, at: string, v: string, type: Type): void {
    this.statements().droppedAt(at, v, type);
  }

  copiedAt(this: Mut<this>, at: string, type: Type): void {
    this.statements().copiedAt(at, type);
  }

  helper(
    this: Mut<this>,
    kind: "drop" | "copy",
    type: Exclude<Type, string>,
  ): string {
    return this.glueCode().helper(kind, type);
  }

  clearer(this: Mut<this>, type: Exclude<Type, string>): string {
    return this.glueCode().clearer(type);
  }

  describe(
    this: Mut<this>,
    at: string,
    v: string,
    type: Type,
    need: Ref<{ text: boolean; depth: i64; json: boolean }>,
    start: string,
  ): void {
    this.rendering().describe(at, v, type, need, start);
  }

  inspectTree(this: Mut<this>, v: string, type: Type, depth: string): string {
    return this.rendering().inspectTree(v, type, depth);
  }

  refinementHolds(
    this: Mut<this>,
    v: string,
    base: Type,
    refine: Ref<Refinement>,
  ): string {
    return this.rendering().refinementHolds(v, base, refine);
  }

  jsonEntries(
    this: Mut<this>,
    w: string,
    map: string,
    t: MapType,
    written: Type,
  ): void {
    this.rendering().jsonEntries(w, map, t, written);
  }

  jsonMember(
    this: Mut<this>,
    w: string,
    v: string,
    t: UnionType,
    written: Ref<Type[]>,
  ): void {
    this.rendering().jsonMember(w, v, t, written);
  }

  fixedFilled(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    type: FixedType,
  ): string {
    return this.arrays().fixedFilled(e, type);
  }

  fromFixed(this: Mut<this>, e: Ref<Extract<Expr, { kind: "call" }>>): string {
    return this.arrays().fromFixed(e);
  }

  fixedFrom(this: Mut<this>, e: Ref<Extract<Expr, { kind: "call" }>>): string {
    return this.arrays().fixedFrom(e);
  }

  fresh(this: Mut<this>, eGiven: Ref<Expr>): boolean {
    return this.arrays().fresh(eGiven);
  }

  cloneAll(
    this: Mut<this>,
    out: string,
    from: string,
    element: Type,
    inner: Type[],
  ): void {
    this.stdCalls().cloneAll(out, from, element, inner);
  }

  stringBuilt(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
    kind: "units" | "points",
  ): string {
    return this.stdCalls().stringBuilt(e, kind);
  }

  run(
    this: Mut<this>,
    e: Ref<Extract<Expr, { kind: "call" }>>,
  ): string | undefined {
    return this.stdCalls().run(e);
  }

  panicAt(this: Mut<this>, at: Ref<Span>): string {
    return this.stdCalls().panicAt(at);
  }

  units(this: Mut<this>, s: string): string {
    return this.stdCalls().units(s);
  }

  bounds(
    this: Mut<this>,
    length: string,
    index: string,
    at: Ref<Span>,
    before: i64,
  ): void {
    this.stdCalls().bounds(length, index, at, before);
  }

  lentArgs(
    this: Mut<this>,
    target: InstanceId,
    passed: Ref<string[]>,
    given: usize,
  ): [string, Type, usize][] {
    return this.invocation().lentArgs(target, passed, given);
  }

  byPointers(
    this: Mut<this>,
    target: InstanceId,
    passed: Ref<string[]>,
    given: usize,
  ): { call: string; sret: string | undefined } | undefined {
    return this.invocation().byPointers(target, passed, given);
  }

  hasTailEnv(i: InstanceId): boolean {
    return (
      this.inst(i).tailEnv === true &&
      this.bodyAt(i).closure === undefined &&
      this.bodyAt(i).self === undefined
    );
  }

  loaded(this: Mut<this>, from: string, type: string): string {
    return this.invocation().loaded(from, type);
  }

  rustPass(
    this: Mut<this>,
    c: Ref<Crossing>,
    t: Type,
    v: string,
    given: Mut<RustGiven[]>,
    lent: boolean,
  ): string[] {
    return this.invocation().rustPass(c, t, v, given, lent);
  }

  rustGiveUp(this: Mut<this>, g: Ref<RustGiven>): void {
    this.invocation().rustGiveUp(g);
  }

  resultType(this: Mut<this>, i: InstanceId): string {
    return this.futures().resultType(i);
  }

  raised(this: Mut<this>, at: Ref<Expr | Stmt>, error: string): void {
    this.futures().raised(at, error);
  }

  store(
    this: Mut<this>,
    targetGiven: Ref<Expr>,
    result: string,
    at?: Expr,
  ): string {
    return this.evaluation().store(targetGiven, result, at);
  }

  holding(this: Mut<this>, v: string, type: Type): boolean {
    return this.evaluation().holding(v, type);
  }

  letGo(this: Mut<this>, v: string, held: boolean): void {
    this.evaluation().letGo(v, held);
  }

  address(this: Mut<this>, targetGiven: Ref<Expr>, write?: boolean): string {
    return this.evaluation().address(targetGiven, write ?? true);
  }

  inPayload(this: Mut<this>, e: Ref<Expr>): boolean {
    return this.evaluation().inPayload(e);
  }

  partOfRemade(this: Mut<this>, given: Ref<Expr>): boolean {
    return this.evaluation().partOfRemade(given);
  }

  lendable(this: Mut<this>, eGiven: Ref<Expr>, unwrapping: boolean): boolean {
    return this.evaluation().lendable(eGiven, unwrapping);
  }

  stored(this: Mut<this>, eGiven: Ref<Expr>): Type {
    return this.evaluation().stored(eGiven);
  }

  concat(this: Mut<this>, a: string, b: string): string {
    return this.evaluation().concat(a, b);
  }

  written(this: Mut<this>, v: string, type: Type): string {
    return this.evaluation().written(v, type);
  }
}

// Whether comptime failed on code that needs the running program, rather than on a panic, a
// limit or a const needing its own value: such a const is made at start-up.
function refusal(k: string): boolean {
  return (
    k.startsWith("comptime.refused") ||
    k.startsWith("comptime.unsupported") ||
    k.startsWith("comptime.random") ||
    [
      "comptime.threw",
      "comptime.runtimeValue",
      "comptime.runtimeTarget",
      "comptime.disposable",
      "comptime.keptGenerator",
    ].includes(k)
  );
}

// Maps an optional target triple (or the host architecture when omitted) to the backend arch
// used to choose hardware crypto intrinsics.
function resolveTargetArch(triple: string | undefined): string {
  if (triple !== undefined && triple !== "") {
    if (
      triple.startsWith("aarch64") ||
      triple.startsWith("arm64") ||
      triple === "lambda-arm64"
    )
      return "aarch64";
    if (triple.startsWith("x86_64") || triple === "lambda") return "x86_64";
    return "other";
  }
  return process.arch === "arm64"
    ? "aarch64"
    : process.arch === "x64"
      ? "x86_64"
      : "other";
}

// The LLVM IR of a checked program.
/** @throws {CompileError} */
export function codegen(checked: Checked, options: Options): string {
  boxMembers(checked.tables.typing);
  const named = structNames(checked.tables.typing);
  checked.tables.typing.structNames = named.names;
  checked.tables.typing.structColors = named.colors;
  checked.tables.typing.structSignatures = named.signatures;
  let sink: Dyn<UnitSink> = new NullUnitSink();
  return new Codegen(checked, options).module(undefined, sink).join("\n");
}

class NullUnitSink implements UnitSink {
  onUnit(this: Mut<this>, _unit: EmittedUnit): void {}
}

// The module's globals and declarations by name, and where each goes.
function itemsOf(generator: Ref<Codegen>): Map<string, Item> {
  let items = new Map<string, Item>();
  for (const line of generator.globals) {
    const name = itemName(line);
    if (name !== undefined) items.set(name, { line, place: "global" });
  }
  for (const line of generator.intrinsics) {
    const name = itemName(line);
    if (name !== undefined) items.set(name, { line, place: "intrinsic" });
  }
  for (const name of generator.rustDrops)
    items.set(name, { line: `declare void ${name}(ptr, ptr)`, place: "rust" });
  for (const line of generator.out) {
    if (!line.startsWith("declare ")) continue;
    const name = itemName(line);
    if (name !== undefined) items.set(name, { line, place: "declared" });
  }
  return items;
}

// `codegen`, giving back the checked program, which what is built from the IR reads after it.
/** @throws {CompileError} */
export function codegenChecked(
  checked: Checked,
  options: Options,
): {
  ir: string[];
  checked: Checked;
  emitted: Emitted | undefined;
  helpers: Map<string, string>;
  defines: Functions;
  streamed?: StreamResult;
} {
  let sink: Dyn<UnitSink> = new NullUnitSink();
  return codegenCheckedWithSink(checked, options, sink);
}

// `codegenChecked` delivering completed units to `sink` as codegen emits them.
/** @throws {CompileError} */
export function codegenCheckedWithSink(
  checked: Checked,
  options: Options,
  sink: Mut<Dyn<UnitSink>>,
): {
  ir: string[];
  checked: Checked;
  emitted: Emitted | undefined;
  helpers: Map<string, string>;
  defines: Functions;
  streamed?: StreamResult;
} {
  let { instances, tables, warnings } = checked;
  const naming = partStart(tables.session);
  boxMembers(tables.typing);
  const measured = allWords(tables.typing);
  tables.typing.unionWords = measured;
  const named = structNames(tables.typing);
  tables.typing.structNames = named.names;
  tables.typing.structColors = named.colors;
  tables.typing.structSignatures = named.signatures;
  partEnd(tables.session, "codegen names", naming);
  let prior = options.prior;
  options.prior = undefined;
  const keep = options.keep === true;
  const setup = partStart(tables.session);
  let generator = new Codegen({ instances, tables, warnings: [] }, options);
  partEnd(generator.tables.session, "codegen setup", setup);
  const ir =
    prior !== undefined
      ? generator.module(prior!, sink)
      : generator.module(undefined, sink);
  tookNotes(generator.tables, warnings);
  unboxMembers(generator.tables.typing);
  if (!keep)
    return {
      ir,
      checked: {
        instances: generator.instances,
        tables: generator.tables,
        warnings,
      },
      emitted: undefined,
      helpers: generator.helperTypes,
      defines: generator.defines,
      streamed: generator.streamResult,
    };
  const keeping = partStart(generator.tables.session);
  let made = new Map<InstanceId, Made>();
  for (const id of [...generator.instances]) {
    if (
      generator.bodyAt(id).comptime !== undefined ||
      generator.bodyAt(id).foreign === true
    )
      continue;
    if (generator.inst(id).retired === true) continue;
    const places: Placed[] = generator.wheres.has(id)
      ? [...generator.wheres.get(id)!]
      : [];
    const reads: InstanceId[] = generator.reads.has(id)
      ? [...generator.reads.get(id)!]
      : [];
    const awaits: { state: usize; field: usize; type: Type }[] =
      generator.awaitsOf.has(id) ? [...generator.awaitsOf.get(id)!] : [];
    made.set(id, {
      symbol: generator.symbol(id),
      face: generator.stdCalls().face(id),
      places,
      reads,
      comptime: generator.ranComptime.has(id),
      shared: generator.stdCalls().sharedKey(id),
      awaits,
    });
  }
  let lines: string[] = [];
  for (const piece of ir)
    for (const line of piece.split("\n")) lines.push(line);
  const defines = definesIn(lines);
  // What each define names, read again only from a define whose text this build changed. The last
  // build's lists are taken over in place rather than copied, then dropped with the rest of it.
  let uses = new Map<string, string[]>();
  let was = new Map<string, string>();
  if (prior !== undefined) {
    let { defines: d, uses: u } = prior;
    was = d;
    uses = u;
  }
  for (const [name, text] of defines)
    if (was.get(name) !== text || !uses.has(name))
      uses.set(name, namesIn(text));
  for (const name of [...uses.keys()])
    if (!defines.has(name)) uses.delete(name);
  const emitted: Emitted = {
    defines,
    uses,
    items: itemsOf(generator),
    made,
    count: generator.tables.arenas.instanceCount() as usize,
    reemitted: generator.reemitted,
    refusals: new Map<string, usize>([...generator.refusals]),
    helpers: new Map<string, string>([...generator.helperTypes]),
    programWide: generator.programWide,
  };
  partEnd(generator.tables.session, "codegen kept", keeping);
  return {
    ir,
    checked: {
      instances: generator.instances,
      tables: generator.tables,
      warnings,
    },
    emitted,
    helpers: generator.helperTypes,
    defines: generator.defines,
  };
}
